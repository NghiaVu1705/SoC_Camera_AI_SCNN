"""Training-time RepConv + BatchNorm wrapper that folds algebraically into exact frozen FPGA Conv2d graphs.

Key properties:
- Zero extra operators at export / QAT / FPGA runtime.
- Exact mathematical equivalence: max |RepGraphModel(x) - FoldedDevGraphModel(x)| < 1e-5 in eval mode.
- Uses BN eps=1e-3 to keep folded S32 biases bounded and prevent INT8 bias clamping.
- Smart objectness/size bias initialization for raw detection heads.
"""
from __future__ import annotations

import copy
import math
from typing import Any

import torch
from torch import Tensor, nn
from torch.nn import functional as F

from software.ml.model import AlignAddFP32, FixedMeanFP32, LearnedP4LIF
from software.public_data.coarse_graphs import build_graph_model

HEAD_PRIOR_BIAS = -2.5       # sigmoid(-2.5) ~= 0.076 initial objectness prior
LOG_SIZE_INIT = math.log(4.0)  # 32 px for stride-8 vehicles, 16 px for stride-4 riders/heads
BN_EPS = 1e-3


def _fuse_conv_bn_f64(
    weight: Tensor, bn: nn.BatchNorm2d
) -> tuple[Tensor, Tensor]:
    """Fuse Conv2d(bias=False) weight + BatchNorm2d into (W, b) in float64."""
    w = weight.detach().to(torch.float64)
    gamma = bn.weight.detach().to(torch.float64)
    beta = bn.bias.detach().to(torch.float64)
    mean = bn.running_mean.detach().to(torch.float64)
    var = bn.running_var.detach().to(torch.float64)
    std = torch.sqrt(var + float(bn.eps))
    scale = gamma / std
    w_fused = w * scale.view(-1, 1, 1, 1)
    b_fused = beta - mean * scale
    return w_fused, b_fused


def _fuse_identity_bn_f64(
    channels: int, groups: int, kh: int, kw: int, bn: nn.BatchNorm2d
) -> tuple[Tensor, Tensor]:
    """Convert an Identity + BatchNorm2d branch into an equivalent (W, b) conv kernel in float64."""
    cin_per_group = channels // groups
    w = torch.zeros((channels, cin_per_group, kh, kw), dtype=torch.float64, device=bn.weight.device)
    cy, cx = kh // 2, kw // 2
    if groups == channels:
        w[:, 0, cy, cx] = 1.0
    elif groups == 1:
        for i in range(channels):
            w[i, i, cy, cx] = 1.0
    else:
        raise ValueError(f"Unsupported groups={groups} for identity branch on channels={channels}")
    return _fuse_conv_bn_f64(w, bn)


class RepConvActivation(nn.Module):
    """Multi-branch RepVGG/MobileOne conv + BN block that folds cleanly into one frozen Conv2d."""

    def __init__(
        self,
        node: dict[str, Any],
        *,
        use_rep_branches: bool = True,
        residual_last: bool = False,
    ) -> None:
        super().__init__()
        self.node = node
        self.name = node["name"]
        self.op = node["op"]
        self.ci = int(node["input_shape_chw"][0])
        self.co = int(node["output_shape_chw"][0])
        self.kh, self.kw = int(node["kernel_hw"][0]), int(node["kernel_hw"][1])
        self.sh, self.sw = int(node["stride_hw"][0]), int(node["stride_hw"][1])
        pt, pb, pl, pr = [int(v) for v in node["padding_tblr"]]
        if pt != pb or pl != pr:
            raise ValueError(f"{self.name}: asymmetric padding unsupported")
        self.pad = (pt, pl)
        self.groups = int(node["groups"])
        self.activation = node["activation"]
        self.is_raw_head = not bool(node.get("requant", True))

        if self.is_raw_head:
            # Raw S32 heads: single conv with bias (no BN), smart prior bias init
            self.conv = nn.Conv2d(
                self.ci, self.co, (self.kh, self.kw), (self.sh, self.sw),
                self.pad, groups=self.groups, bias=True,
            )
            nn.init.normal_(self.conv.weight, mean=0.0, std=0.01)
            nn.init.zeros_(self.conv.bias)
            self._init_head_biases()
            self.has_bn = False
            return

        self.has_bn = True
        self.main_conv = nn.Conv2d(
            self.ci, self.co, (self.kh, self.kw), (self.sh, self.sw),
            self.pad, groups=self.groups, bias=False,
        )
        nn.init.kaiming_normal_(
            self.main_conv.weight,
            mode="fan_out",
            nonlinearity="relu" if self.activation == "relu" else "linear",
        )
        self.main_bn = nn.BatchNorm2d(self.co, eps=BN_EPS)

        # Optional re-parameterizable parallel branches (exact algebraic fold!)
        self.branch_1x1_conv: nn.Conv2d | None = None
        self.branch_1x1_bn: nn.BatchNorm2d | None = None
        self.branch_1x3_conv: nn.Conv2d | None = None
        self.branch_1x3_bn: nn.BatchNorm2d | None = None
        self.branch_id_bn: nn.BatchNorm2d | None = None

        if use_rep_branches:
            # 1x1 parallel branch for any 3x3 conv (stride 1 or 2, pad 1) or 1x5 conv (pad 0,2)
            # Note: (3x3, pad=1, stride=s) center tap (1,1) aligns identically with (1x1, pad=0, stride=s)
            if (self.kh, self.kw) == (3, 3) and self.pad == (1, 1):
                self.branch_1x1_conv = nn.Conv2d(
                    self.ci, self.co, (1, 1), (self.sh, self.sw), (0, 0),
                    groups=self.groups, bias=False,
                )
                nn.init.kaiming_normal_(self.branch_1x1_conv.weight, mode="fan_out", nonlinearity="linear")
                self.branch_1x1_bn = nn.BatchNorm2d(self.co, eps=BN_EPS)
            elif (self.kh, self.kw) == (1, 5) and self.pad == (0, 2) and (self.sh, self.sw) == (1, 1):
                self.branch_1x3_conv = nn.Conv2d(
                    self.ci, self.co, (1, 3), (1, 1), (0, 1), groups=self.groups, bias=False
                )
                nn.init.kaiming_normal_(self.branch_1x3_conv.weight, mode="fan_out", nonlinearity="linear")
                self.branch_1x3_bn = nn.BatchNorm2d(self.co, eps=BN_EPS)
                self.branch_1x1_conv = nn.Conv2d(
                    self.ci, self.co, (1, 1), (1, 1), (0, 0), groups=self.groups, bias=False
                )
                nn.init.kaiming_normal_(self.branch_1x1_conv.weight, mode="fan_out", nonlinearity="linear")
                self.branch_1x1_bn = nn.BatchNorm2d(self.co, eps=BN_EPS)

            # Identity + BN branch when geometry matches (ci == co, stride == (1,1), not spike_accumulate)
            if (
                self.ci == self.co
                and (self.sh, self.sw) == (1, 1)
                and self.op == "conv2d"
                and self.groups in (1, self.co)
                and (self.kh % 2 == 1 and self.kw % 2 == 1)
            ):
                self.branch_id_bn = nn.BatchNorm2d(self.co, eps=BN_EPS)

        if residual_last:
            # Start residual branch near-identity to stabilize deep training without harming gradient flow
            nn.init.constant_(self.main_bn.weight, 0.1)
            if self.branch_1x1_bn is not None:
                nn.init.constant_(self.branch_1x1_bn.weight, 0.1)
            if self.branch_id_bn is not None:
                nn.init.constant_(self.branch_id_bn.weight, 0.1)

    def _init_head_biases(self) -> None:
        with torch.no_grad():
            if self.name == "vehicle_head" and self.co == 8:
                self.conv.bias[0] = HEAD_PRIOR_BIAS
                self.conv.bias[1] = -1.5  # motorcycle prior ~18%
                self.conv.bias[2] = LOG_SIZE_INIT
                self.conv.bias[3] = LOG_SIZE_INIT
            elif self.name == "rider_head" and self.co == 13:
                self.conv.bias[0] = HEAD_PRIOR_BIAS
                self.conv.bias[1] = LOG_SIZE_INIT
                self.conv.bias[2] = LOG_SIZE_INIT
                self.conv.bias[5] = HEAD_PRIOR_BIAS
                self.conv.bias[6] = math.log(2.5)
                self.conv.bias[7] = math.log(2.5)
            elif self.name == "corners" and self.co == 10:
                self.conv.bias[0] = HEAD_PRIOR_BIAS

    def forward(self, x: Tensor) -> Tensor:
        if not self.has_bn:
            y = self.conv(x)
            return F.relu(y) if self.activation == "relu" else y

        y = self.main_bn(self.main_conv(x))
        if self.branch_1x3_conv is not None and self.branch_1x3_bn is not None:
            y = y + self.branch_1x3_bn(self.branch_1x3_conv(x))
        if self.branch_1x1_conv is not None and self.branch_1x1_bn is not None:
            y = y + self.branch_1x1_bn(self.branch_1x1_conv(x))
        if self.branch_id_bn is not None:
            y = y + self.branch_id_bn(x)
        return F.relu(y) if self.activation == "relu" else y

    @torch.no_grad()
    def fold_to_weight_bias(self) -> tuple[Tensor, Tensor]:
        """Algebraically fold all parallel conv+BN+identity branches into one exact (W, b) FP32 pair."""
        if not self.has_bn:
            return self.conv.weight.detach().clone(), self.conv.bias.detach().clone()

        w_tot, b_tot = _fuse_conv_bn_f64(self.main_conv.weight, self.main_bn)
        cy, cx = self.kh // 2, self.kw // 2

        if self.branch_1x3_conv is not None and self.branch_1x3_bn is not None:
            w3, b3 = _fuse_conv_bn_f64(self.branch_1x3_conv.weight, self.branch_1x3_bn)
            w_tot[:, :, cy:cy + 1, cx - 1:cx + 2] += w3
            b_tot += b3

        if self.branch_1x1_conv is not None and self.branch_1x1_bn is not None:
            w1, b1 = _fuse_conv_bn_f64(self.branch_1x1_conv.weight, self.branch_1x1_bn)
            w_tot[:, :, cy:cy + 1, cx:cx + 1] += w1
            b_tot += b1

        if self.branch_id_bn is not None:
            wid, bid = _fuse_identity_bn_f64(self.co, self.groups, self.kh, self.kw, self.branch_id_bn)
            w_tot += wid
            b_tot += bid

        return w_tot.to(torch.float32), b_tot.to(torch.float32)


class RepGraphModel(nn.Module):
    """Training-time RepBN version of ANY frozen EITS DevGraphModel."""

    def __init__(
        self,
        graph_id: str,
        *,
        use_rep_branches: bool = True,
        dropout_p: float = 0.0,
    ) -> None:
        super().__init__()
        base = build_graph_model(graph_id)
        self.graph = copy.deepcopy(base.graph)
        self.graph_id = base.graph_id
        self.semantic_task_id = base.semantic_task_id
        self.has_state = base.has_state
        self.dropout_p = float(dropout_p)
        self.dropout = nn.Dropout(p=self.dropout_p) if self.dropout_p > 0 else nn.Identity()

        # Identify nodes that feed the second (residual) branch of an ADD node
        residual_last_names = set()
        for node in self.graph["layers"]:
            if node["op"] == "add_requant_align" and len(node["inputs"]) == 2:
                if node["name"].startswith("s5_b") or node["name"].startswith("s4_"):
                    residual_last_names.add(node["inputs"][1])

        self.nodes = nn.ModuleDict()
        for node in self.graph["layers"]:
            op = node["op"]
            if op in {"conv2d", "conv2d_spike_accumulate"}:
                module: nn.Module = RepConvActivation(
                    node,
                    use_rep_branches=use_rep_branches,
                    residual_last=(node["name"] in residual_last_names),
                )
            elif op == "recurrent_lif":
                module = LearnedP4LIF()
            elif op == "add_requant_align":
                module = AlignAddFP32()
            elif op in {"mean_fixed_6x6", "height_mean_fixed2"}:
                module = FixedMeanFP32(op)
            else:
                module = nn.Upsample(scale_factor=2, mode="nearest")
            self.nodes[node["name"]] = module

    def forward(self, x: Tensor, *, return_features: bool = False) -> dict[str, Tensor]:
        """Batched forward (cold-start old=0 for coarse LIF)."""
        values = {self.graph["input"]["id"]: x}
        for node in self.graph["layers"]:
            args = [values[src] for src in node["inputs"]]
            mod = self.nodes[node["name"]]
            if node["op"] == "recurrent_lif":
                spikes, _mem, _int = mod(args[0], args[0].new_zeros(args[0].shape))
                out = spikes
            else:
                inp = args[0]
                if self.dropout_p > 0 and self.training and node["name"] in ("logits", "ctc_head"):
                    inp = self.dropout(inp)
                    out = mod(inp)
                else:
                    out = mod(*args)
            values[node["output"]] = out

        outputs = {out_spec["id"]: values[out_spec["id"]] for out_spec in self.graph["outputs"]}
        if self.semantic_task_id == "ocr_line32x160":
            outputs["ctc_logits_tnc"] = outputs["ctc_head"].squeeze(2).permute(2, 0, 1)
        if return_features:
            for feat_name in ("p3_refine_pw", "p2_refine_pw", "gap6", "context_1x5"):
                if feat_name in values:
                    outputs[f"_feat_{feat_name}"] = values[feat_name]
        return outputs

    @torch.no_grad()
    def export_to_dev_model(self, *, verify_tol: float = 1e-3) -> nn.Module:
        """Fold all RepConv+BN blocks into an exact frozen DevGraphModel and verify equivalence."""
        was_training = self.training
        self.eval()
        dev_model = build_graph_model(self.graph_id)
        dev_model.eval()
        device = next(self.parameters()).device
        dev_model.to(device)

        for node in self.graph["layers"]:
            name, op = node["name"], node["op"]
            if op in {"conv2d", "conv2d_spike_accumulate"}:
                rep_mod: RepConvActivation = self.nodes[name]  # type: ignore[assignment]
                w, b = rep_mod.fold_to_weight_bias()
                target_conv: nn.Conv2d = dev_model.nodes[name].conv
                target_conv.weight.copy_(w)
                target_conv.bias.copy_(b)
            elif op == "recurrent_lif":
                dev_model.nodes[name].load_state_dict(self.nodes[name].state_dict())

        # Numerical equivalence check on random valid input in [-1, 1]
        if verify_tol > 0:
            shape = (2, *self.graph["input"]["shape_chw"])
            test_x = torch.randn(shape, device=device).clamp(-1.0, 1.0)
            rep_out = self.forward(test_x)
            # Run dev_model cold_forward directly
            vals = {dev_model.graph["input"]["id"]: test_x}
            for node in dev_model.graph["layers"]:
                args = [vals[s] for s in node["inputs"]]
                m = dev_model.nodes[node["name"]]
                if node["op"] == "recurrent_lif":
                    vals[node["output"]] = m(args[0], args[0].new_zeros(args[0].shape))[0]
                else:
                    vals[node["output"]] = m(*args)
            for out_spec in self.graph["outputs"]:
                oid = out_spec["id"]
                diff = float((rep_out[oid] - vals[oid]).abs().max().item())
                if diff > verify_tol:
                    raise RuntimeError(
                        f"RepBN folding mismatch on {self.graph_id}/{oid}: max_abs_diff={diff:.6e} > {verify_tol}"
                    )

        if was_training:
            self.train()
        return dev_model


class ModelEMA:
    """Exponential Moving Average over parameters and BN buffers (with ramp-up)."""

    def __init__(self, model: nn.Module, decay: float = 0.999) -> None:
        self.ema = copy.deepcopy(model).eval()
        for p in self.ema.parameters():
            p.requires_grad_(False)
        self.decay = decay
        self.updates = 0

    @torch.no_grad()
    def update(self, model: nn.Module) -> None:
        self.updates += 1
        d = self.decay * (1.0 - math.exp(-self.updates / 2000.0))
        msd = model.state_dict()
        for k, v in self.ema.state_dict().items():
            src = msd[k].detach()
            if v.dtype.is_floating_point:
                v.mul_(d).add_(src, alpha=1.0 - d)
            else:
                v.copy_(src)
