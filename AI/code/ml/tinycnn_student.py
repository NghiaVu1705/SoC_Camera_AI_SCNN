"""Isolated P2/P3 student proposed by the 2026-10-13 research budget.

Input is FP32 NCHW RGB at 384x640. Each output has nine raw channels:
four independent class logits (motorcycle/car/truck/person), four signed
left/top/right/bottom edge distances in feature-stride units, and one quality
logit. Geometry is unconstrained: no sigmoid, exp, clamp or ReLU is applied
to either head. Assignment, decoding, supervision and preprocessing are
separate contracts; this module does not infer that unknown pixels are empty.

Training uses Conv-BN-ReLU except for the linear heads. ``fused_copy`` uses
stored BN statistics and returns an independent eval model with Conv-ReLU
blocks. This is FP32 execution, not a claim of integer execution, accuracy,
native FPGA fit, SCNN equivalence or admission of any real training data.
"""
from __future__ import annotations

from collections import OrderedDict
import copy
import math

import torch
from torch import Tensor, nn
from torch.nn.utils.fusion import fuse_conv_bn_eval


CLASSES = ("motorcycle", "car", "truck", "person")
INPUT_SHAPE = (3, 384, 640)
OUTPUT_CHANNELS = 9
OUTPUT_STRIDES = (4, 8)
CLASS_INITIAL_PRIOR = 0.01
QUALITY_INITIAL_PRIOR = 0.01
GEOMETRY_INITIAL_BIAS = 1.0
ARCHITECTURE_IDS = {
    "dense": "tiny_fcos_style_d_p2p3_4class_signed_edges_v1",
    "depthwise": "tiny_fcos_style_dw_p2p3_4class_signed_edges_v1",
}


def _validate_variant(variant: str) -> None:
    if not isinstance(variant, str) or variant not in ARCHITECTURE_IDS:
        raise ValueError("variant must be 'dense' or 'depthwise'")


def graph_spec(variant: str = "dense", input_hw: tuple[int, int] = (384, 640)) -> list[dict]:
    """Return fresh topologically ordered inference rows, without model state.

    A conv row is Conv-(folded BN)-ReLU, except head2/head3 (linear Conv).
    ``module_name`` locates the top-level module; ``parameter_prefix`` locates
    its Conv weights/bias in a fused state_dict; ``weight_module`` resolves to
    the actual nn.Conv2d through get_submodule. Conv padding is symmetric.
    Add is a plain elementwise sum without a subsequent activation. Shapes
    omit batch. Integer scales/requantization are deliberately not inferred.
    Names and order follow ``tinh_ngan_sach.py``; no research artifact is loaded
    or executed when constructing the model. Optional input_hw permits static
    synthetic-reference shapes divisible by 16; the actual forward contract
    remains fixed at 384x640.
    """
    _validate_variant(variant)
    if (not isinstance(input_hw, (tuple, list)) or len(input_hw) != 2
            or any(isinstance(n, bool) or not isinstance(n, int) or n <= 0 or n % 16 for n in input_hw)):
        raise ValueError("input_hw must contain two positive integer multiples of 16")
    rows: list[dict] = []
    shapes = {"input": (3, *input_hw)}

    def conv(name, source, channels, kernel, stride=1, groups=1, head=False):
        cin, height, width = shapes[source]
        shape = (channels, height // stride, width // stride)
        shapes[name] = shape
        rows.append({
            "id": name, "op": "conv2d", "inputs": [source],
            "module_name": name,
            "parameter_prefix": name if head else name + ".conv",
            "weight_module": name if head else name + ".conv",
            "in_channels": cin, "out_channels": channels,
            "input_chw": list(shapes[source]), "output_chw": list(shape),
            "kernel": kernel, "stride": stride, "padding": kernel // 2,
            "groups": groups, "activation": "none" if head else "relu",
            "logical_output_bits": 32 if head else 8,
        })

    def block(name, source, channels):
        if variant == "dense":
            conv(name, source, channels, 3)
        else:
            cin = shapes[source][0]
            conv(name + "_spatial", source, cin, 3, groups=cin)
            conv(name, name + "_spatial", channels, 1)

    def up_add(name, upper, lateral):
        up = name + "_up"
        shape = shapes[lateral]
        shapes[up] = shapes[name] = shape
        rows.append({
            "id": up, "op": "nearest_upsample2x", "inputs": [upper],
            "module_name": up, "in_channels": shapes[upper][0],
            "out_channels": shape[0], "input_chw": list(shapes[upper]),
            "output_chw": list(shape), "scale_factor": 2,
            "logical_output_bits": 8,
        })
        rows.append({
            "id": name, "op": "add", "inputs": [up, lateral],
            "module_name": name, "in_channels": shape[0],
            "out_channels": shape[0], "input_chw": list(shape),
            "output_chw": list(shape), "logical_output_bits": 8,
        })

    conv("stem", "input", 8, 3, 2)
    conv("s4", "stem", 16, 3, 2)
    conv("s8", "s4", 24, 3, 2)
    conv("s16", "s8", 32, 3, 2)
    block("context1", "s16", 32)
    block("context2", "context1", 32)
    conv("p4", "context2", 16, 1)
    conv("lateral3", "s8", 16, 1)
    up_add("add3", "p4", "lateral3")
    block("refine3", "add3", 16)
    conv("head3", "refine3", OUTPUT_CHANNELS, 1, head=True)
    conv("p3", "refine3", 16, 1)
    conv("lateral2", "s4", 16, 1)
    up_add("add2", "p3", "lateral2")
    block("refine2", "add2", 16)
    conv("head2", "refine2", OUTPUT_CHANNELS, 1, head=True)
    return rows


class _Add(nn.Module):
    def forward(self, left: Tensor, right: Tensor) -> Tensor:
        return left + right


class TinyCNNStudent(nn.Module):
    """Two-head FP32 student, with stable named modules for inference export.

    Construction consumes the caller's Torch RNG without resetting it. No
    pretrained weights are downloaded. Non-head kernels use Kaiming-normal
    fan-in/ReLU initialization; heads use normal(std=.01). Class and quality
    biases are logit(.01); geometry biases are +1 stride unit. That initial
    bias does not impose any positivity constraint during execution.
    """
    def __init__(self, variant: str = "dense"):
        super().__init__()
        _validate_variant(variant)
        self.variant = variant
        self.architecture_id = ARCHITECTURE_IDS[variant]
        self.is_fused = False
        self._spec = graph_spec(variant)
        for row in self._spec:
            name, op = row["id"], row["op"]
            if op == "conv2d":
                head = row["activation"] == "none"
                conv = nn.Conv2d(
                    row["in_channels"], row["out_channels"], row["kernel"],
                    stride=row["stride"], padding=row["padding"],
                    groups=row["groups"], bias=head,
                )
                if head:
                    nn.init.normal_(conv.weight, mean=0.0, std=0.01)
                    with torch.no_grad():
                        conv.bias[:4].fill_(math.log(CLASS_INITIAL_PRIOR / (1 - CLASS_INITIAL_PRIOR)))
                        conv.bias[4:8].fill_(GEOMETRY_INITIAL_BIAS)
                        conv.bias[8].fill_(math.log(QUALITY_INITIAL_PRIOR / (1 - QUALITY_INITIAL_PRIOR)))
                    module = conv
                else:
                    nn.init.kaiming_normal_(conv.weight, mode="fan_in", nonlinearity="relu")
                    module = nn.Sequential(OrderedDict([
                        ("conv", conv), ("bn", nn.BatchNorm2d(row["out_channels"])),
                        ("relu", nn.ReLU(inplace=False)),
                    ]))
            elif op == "nearest_upsample2x":
                module = nn.Upsample(scale_factor=2, mode="nearest")
            else:
                module = _Add()
            self.add_module(name, module)

    def graph_spec(self, input_hw: tuple[int, int] = (384, 640)) -> list[dict]:
        """Return fresh static rows; editing them cannot change this model."""
        return graph_spec(self.variant, input_hw=input_hw)

    def forward(self, x: Tensor, return_features: bool = False):
        """Return ``{4: P2, 8: P3}``, optionally paired with feature tensors.

        Features contain ``input`` and every graph row id. Conv features are
        after BN/ReLU (linear for heads); Add/Upsample features are their exact
        outputs. Features remain attached to autograd and are not cloned, so
        callers doing calibration should use no_grad and avoid retaining all
        batches. No intermediate is modified in place.
        """
        if (not isinstance(x, Tensor) or x.ndim != 4 or x.shape[0] <= 0
                or tuple(x.shape[1:]) != INPUT_SHAPE or x.dtype != torch.float32):
            raise ValueError("Expected nonempty FP32 NCHW input [N,3,384,640]")
        if not torch.isfinite(x).all():
            raise ValueError("Input must be finite")
        if not isinstance(return_features, bool):
            raise ValueError("return_features must be bool")
        features = {"input": x}
        for row in self._spec:
            inputs = [features[source] for source in row["inputs"]]
            features[row["id"]] = getattr(self, row["module_name"])(*inputs)
        outputs = {4: features["head2"], 8: features["head3"]}
        return (outputs, features) if return_features else outputs

    def fused_copy(self) -> TinyCNNStudent:
        """Fold stored BN running statistics into a new independent eval model.

        Never updates the original model's mode, buffers or parameters. Folding
        does not calibrate running statistics. Repeated folding is idempotent
        in value but always returns another independent copy.
        """
        result = copy.deepcopy(self).eval()
        if not result.is_fused:
            for row in result._spec:
                if row["op"] != "conv2d" or row["activation"] == "none":
                    continue
                block = getattr(result, row["module_name"])
                conv = fuse_conv_bn_eval(block.conv, block.bn)
                setattr(result, row["module_name"], nn.Sequential(OrderedDict([
                    ("conv", conv), ("relu", nn.ReLU(inplace=False)),
                ])))
            result.is_fused = True
        return result

    def resource_ledger(self) -> dict:
        return resource_ledger(self.variant)


def resource_ledger(variant: str = "dense") -> dict:
    """Exact batch-one conv counts plus explicit, unqualified S8/S32 estimates.

    MAC counts include zero-padding terms. PE12/SIMD16 floor assumes an
    independent tap vector per PE for depthwise, without proving feed ports.
    Logical memory materializes each graph edge without aliasing and retains
    both heads to the end; it is neither Torch FP32 RAM nor a bank allocation.
    """
    rows = graph_spec(variant)
    sizes = {"input": math.prod(INPUT_SHAPE)}
    produced = {"input": -1}
    last_use: dict[str, int] = {}
    traffic = 0
    for index, row in enumerate(rows):
        name = row["id"]
        channels, height, width = row["output_chw"]
        weights = biases = macs = cycles = 0
        if row["op"] == "conv2d":
            terms = row["in_channels"] // row["groups"] * row["kernel"] ** 2
            weights = channels * terms
            biases = channels
            macs = weights * height * width
            if row["groups"] == row["in_channels"] == channels:
                cycles = math.ceil(channels / 12) * math.ceil(terms / 16) * height * width
            else:
                cycles = (row["groups"] * math.ceil(channels / row["groups"] / 12)
                          * math.ceil(terms / 16) * height * width)
        sizes[name] = math.prod(row["output_chw"]) * row["logical_output_bits"] // 8
        produced[name] = index
        for source in row["inputs"]:
            last_use[source] = index
        traffic += sum(sizes[source] for source in row["inputs"]) + sizes[name]
        row.update(weight_count=weights, bias_count=biases, useful_mac=macs,
                   mac_issue_cycles_pe12_simd16=cycles, logical_output_bytes=sizes[name])
    for name in sizes:
        if name not in last_use:
            last_use[name] = len(rows)
    peak = max(sum(sizes[name] for name in sizes
                   if produced[name] <= index <= last_use[name]) for index in range(len(rows)))
    weights = sum(row["weight_count"] for row in rows)
    biases = sum(row["bias_count"] for row in rows)
    cycles = sum(row["mac_issue_cycles_pe12_simd16"] for row in rows)
    return {
        "schema": "EITS_TINYCNN_STUDENT_RESOURCE_LEDGER_1",
        "architecture_id": ARCHITECTURE_IDS[variant], "variant": variant,
        "input_chw": list(INPUT_SHAPE), "classes": list(CLASSES),
        "output_strides": list(OUTPUT_STRIDES), "layers": rows,
        "weights": weights, "biases": biases, "fused_parameters": weights + biases,
        "training_parameters": weights + 18 + 2 * (biases - 18),
        "useful_mac_per_frame": sum(row["useful_mac"] for row in rows),
        "mac_issue_cycles_pe12_simd16": cycles,
        "assumed_192mac_100mhz_ideal_issued_compute_ms": cycles / 100_000,
        "w8_weight_bytes": weights, "estimated_int32_bias_bytes": 4 * biases,
        "estimated_requant_metadata_9bytes_per_channel": 9 * biases,
        "estimated_w8_s32bias_requant_bytes": weights + 13 * biases,
        "logical_raw_heads_int32_bytes": sizes["head2"] + sizes["head3"],
        "logical_materialized_peak_bytes": peak,
        "logical_materialized_read_write_bytes_per_frame": traffic,
        "integer_execution": False, "native_fit_qualified": False, "quality_qualified": False,
        "limitations": [
            "Logical S8/S32 memory is not FP32 Torch runtime RAM or physical bank allocation.",
            "Ideal MAC cycles omit non-MAC, requantization, DDR, stalls, decode and other tasks.",
            "Depthwise cycle floor assumes independent input taps per PE; ports are unproved.",
            "No real-data calibration/training, SCNN replacement or whole-chip qualification.",
        ],
    }
