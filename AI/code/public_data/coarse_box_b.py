r"""Direction B for the coarse heads (07/11/2026): log-scale box sizes and an IoU box loss.

Owner request of 07/11/2026 (chat): keep the layer/channel frame of the FPGA-budgeted coarse graphs A90/A95
(``configs/dev/scnn_graphs_coarse_pm1.json``) and apply "Hướng B" of
``~/Documents/EITS-train-public-20261101/DE_XUAT_KIEN_TRUC_COARSE_20261102.md``: box sizes on a log scale and the
smooth-L1 box loss replaced by an IoU loss (CIoU or GIoU). The 02/11 diagnosis behind it: predicted boxes collapse to
40-130 px whatever the object size (linear w/8 targets with smooth L1 at regression weight 0.1), so AP at IoU 0.3 is
about four times AP at IoU 0.5.

Nothing in ``software/training`` or ``software/ml`` changes. The encoding is an option of
``encoders.coarse_targets`` / ``PublicDataset`` and of ``decode.decode_category``; the loss is a drop-in for
``software.ml.losses.PartialTaskLoss`` that ``train_public --coarse-loss`` installs on the frozen ``Trainer``
(every gate of the Trainer applies unchanged). Without these options every run, target and decode is exactly as before.

A saved state is a bare state_dict and does not say how its size channels are encoded (audit fix 07/11/2026). Every
command line that decodes a saved coarse state (evaluate_public, tracking_eval detect-*, demo_video, video_proxy) takes
``--box-encoding {linear,log}`` with no default and resolves it with ``resolve_box_encoding_cli``: the encoding recorded
next to the state wins, a contradicting flag is refused, a state with no record is decoded as ``linear`` with a
warning, and the output names the encoding and where it came from (``encoding_fields``). The library functions keep
``box_encoding="linear"`` as their default.

Channel semantics with ``box_encoding="log"`` (stride s = 8 for ``vehicle_head``, 4 for ``rider_head``):

    size channels   vehicle 2,3 | rider 1,2 | head 6,7 :  ln(w / s), ln(h / s)      ("linear": w / s, h / s)
    centre channels vehicle 4,5 | rider 3,4 | head 8,9 :  cx / s - col, cy / s - row (grid offsets, unchanged)

Decoding: ``w = s * exp(clamp(v, LOG_SIZE_MIN, LOG_SIZE_MAX))``. The heads stay raw S32 accumulators on the FPGA (no
requant); the exponential is evaluated by the CPU decoder only on the peak cells it keeps.

Loss (``DirectionBLoss``, per frame, on explicitly supervised elements only, false masks contribute nothing):

    total = bce_weight * BCE(objectness/flag channels, as PartialTaskLoss)
          + iou_weight * mean over box cells (1 - CIoU or 1 - GIoU)   (a "box cell" has all four box channels supervised)
          + l1_weight  * smooth L1 (beta 1) on the four raw box channels of the box cells
          + regression_weight * smooth L1 on the other regression channels (ground contact, head-to-rider), if any

IoU is translation invariant and a prediction is compared with the target of its own cell, so boxes are formed in
cell-relative stride units (the cell origin cancels). CIoU follows Zheng et al. (2020): IoU - rho^2/c^2 - alpha v with
v = 4/pi^2 (atan(w_t/h_t) - atan(w_p/h_p))^2 and alpha = v / (1 - IoU + v) treated as a constant.
"""
from __future__ import annotations

import json
import math
from pathlib import Path
import sys
from typing import Callable, Mapping

import torch
from torch import Tensor, nn
from torch.nn import functional as F

from software.ml.losses import CHANNEL_LOSSES, LossResult, Supervision, _masked_loss

BOX_ENCODINGS = ("linear", "log")
IOU_KINDS = ("giou", "ciou")
COARSE_LOSSES = ("partial", *IOU_KINDS)
LOG_SIZE_MIN, LOG_SIZE_MAX = -4.0, 6.0        # decode clamp: stride * e^-4 .. stride * e^6 (8 px stride: 0.15 .. 3227 px)
LINEAR_SIZE_MIN = 1e-3                         # linear encoding inside the IoU loss: sizes must stay positive
# box groups: head, stride, channels (size_w, size_h, centre_x, centre_y)
BOX_GROUPS: dict[str, tuple[str, int, tuple[int, int, int, int]]] = {
    "vehicle": ("vehicle_head", 8, (2, 3, 4, 5)),
    "rider": ("rider_head", 4, (1, 2, 3, 4)),
    "head": ("rider_head", 4, (6, 7, 8, 9)),
}
SIZE_CHANNELS = {"vehicle_head": (2, 3), "rider_head": (1, 2, 6, 7)}
_EPS = 1e-7


def check_encoding(encoding: str) -> str:
    if encoding not in BOX_ENCODINGS:
        raise ValueError(f"Unknown box encoding {encoding!r} (one of {BOX_ENCODINGS})")
    return encoding


def encode_size(pixels: float, stride: int, encoding: str) -> float:
    """Target value of a size channel for a box side of ``pixels`` letterboxed pixels (> 0)."""
    check_encoding(encoding)
    if not pixels > 0:
        raise ValueError("box side must be positive")
    return pixels / stride if encoding == "linear" else math.log(pixels / stride)


def decode_size(value: float, stride: int, encoding: str) -> float:
    """Letterboxed pixels of a size channel value (log: clamped exponent; linear: at least 1 px, as before)."""
    check_encoding(encoding)
    if encoding == "linear":
        return max(1.0, value * stride)
    return stride * math.exp(min(LOG_SIZE_MAX, max(LOG_SIZE_MIN, value)))


# Records that sit next to a saved coarse state and say how its size channels are encoded (audit fix 07/11/2026:
# the encoding is not inside the bare state_dict, and a linear decode of log weights fails silently).
#   runs/<label>/summary.json   train_public (``direction_b.box_encoding``; a coarse summary without it is linear,
#                               the only encoding before 07/11) and train_coarse_batched (``box_encoding``)
#   <qat dir>/qat_record.json   quant_public (``box_encoding``)
#   runs/<label>/direction_b_options.json   written when a run STARTS (train_public with Direction B options,
#                               train_coarse_batched always; ``box_encoding``), so the checkpoints and states of a run that
#                               was killed before its summary, or resumed (summary_resume_*.json), are still covered
# A state in ``<run>/checkpoints/`` is resolved through the run directory. The state's own directory is searched first,
# then its parent; within one directory the files are tried in the order below (the start record and the summary of one
# run name the same encoding, and qat_record.json goes into <run>/qat_best, so the order is only a tie-break; a file
# that does not name the encoding is skipped). A plain train_public run (linear, no Direction B option) writes no start
# record: killed before its summary, it has no record and is decoded as linear, which is what it trained.
ENCODING_RECORDS = ("summary.json", "qat_record.json", "direction_b_options.json")


def _record_encoding(record: Mapping) -> str | None:
    value = record.get("box_encoding")
    if value is None and isinstance(record.get("direction_b"), Mapping):
        value = record["direction_b"].get("box_encoding")
    if value is None and "coarse" in str(record.get("task", "")) and "loss" not in record and "public_data_code_sha256" in record:
        value = "linear"                      # train_public coarse summary written without Direction B options
    return None if value is None else check_encoding(str(value))


def recorded_box_encoding(state_path: str | Path) -> tuple[str | None, str | None]:
    """(encoding, record path) recorded next to a saved coarse state, or (None, None) if no record says it."""
    path = Path(state_path).resolve()
    for directory in (path.parent, path.parent.parent):
        for name in ENCODING_RECORDS:
            record = directory / name
            if not record.is_file():
                continue
            try:
                data = json.loads(record.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                continue
            if isinstance(data, Mapping):
                value = _record_encoding(data)
                if value is not None:
                    return value, str(record)
    return None, None


def resolve_box_encoding(state_path: str | Path | None, requested: str | None = None) -> tuple[str, dict]:
    """Box encoding to decode a coarse state with, and where it came from.

    ``requested`` (a CLI value, ``None`` when the option was not given) must agree with the record next to the state;
    a contradiction raises instead of decoding silently with the wrong rule. Without a record the requested value is
    used, else ``"linear"``; the returned provenance says so (``source``: ``record``, ``argument`` or
    ``default_no_record``) so that every report can carry it."""
    if requested is not None:
        check_encoding(requested)
    recorded, record = (None, None) if state_path is None else recorded_box_encoding(state_path)
    if recorded is None:
        if requested is not None:
            return requested, {"box_encoding": requested, "source": "argument", "record": None}
        return "linear", {"box_encoding": "linear", "source": "default_no_record", "record": None}
    if requested is not None and requested != recorded:
        raise ValueError(f"box encoding {requested!r} contradicts {recorded!r} recorded in {record}")
    return recorded, {"box_encoding": recorded, "source": "record", "record": record}


def resolve_box_encoding_cli(state_path: str | Path | None, requested: str | None = None, *,
                             error: Callable[[str], object] | None = None) -> tuple[str, dict]:
    """``resolve_box_encoding`` for a command line (audit fix 07/11/2026).

    A flag that contradicts the record (or a record that names an unknown encoding) stops the command with a clear
    message: through ``error`` when given (``parser.error``: usage and exit code 2), else ``SystemExit``. A state with
    no record is decoded as ``linear``, which is wrong for Direction B/C weights, so that case says so on stderr."""
    try:
        encoding, provenance = resolve_box_encoding(state_path, requested)
    except ValueError as exc:
        message = f"{exc}; drop --box-encoding to decode with the recorded encoding"
        if error is not None:
            error(message)
        raise SystemExit(f"error: {message}")
    if provenance["source"] == "default_no_record":
        print(f"warning: no record ({', '.join(ENCODING_RECORDS)}) next to {state_path} says how its box sizes are "
              "encoded: decoding with the default 'linear' (Direction B/C weights need --box-encoding log)", file=sys.stderr)
    return encoding, provenance


def encoding_fields(provenance: Mapping) -> dict:
    """The three keys every output of a decoding command carries: the encoding used, where it came from (``record``,
    ``argument`` or ``default_no_record``) and the record file that said so (None without one)."""
    return {"box_encoding": provenance["box_encoding"], "box_encoding_source": provenance["source"],
            "box_encoding_record": provenance["record"]}


def _sizes(values: Tensor, encoding: str) -> Tensor:
    if encoding == "log":
        return torch.exp(values.clamp(LOG_SIZE_MIN, LOG_SIZE_MAX))
    return values.clamp_min(LINEAR_SIZE_MIN)


def box_iou_terms(prediction: Tensor, target: Tensor, encoding: str, kind: str) -> tuple[Tensor, Tensor]:
    """(IoU, GIoU or CIoU) of (N, 4) raw box channels [size_w, size_h, centre_x, centre_y] in cell-relative units."""
    check_encoding(encoding)
    if kind not in IOU_KINDS:
        raise ValueError(f"Unknown IoU kind {kind!r}")
    if prediction.shape != target.shape or prediction.ndim != 2 or prediction.shape[1] != 4:
        raise ValueError("box tensors must be (N, 4)")
    pw, ph = _sizes(prediction[:, 0], encoding), _sizes(prediction[:, 1], encoding)
    tw, th = _sizes(target[:, 0], encoding), _sizes(target[:, 1], encoding)
    px, py, tx, ty = prediction[:, 2], prediction[:, 3], target[:, 2], target[:, 3]
    p1x, p2x, p1y, p2y = px - pw / 2, px + pw / 2, py - ph / 2, py + ph / 2
    t1x, t2x, t1y, t2y = tx - tw / 2, tx + tw / 2, ty - th / 2, ty + th / 2
    inter = ((torch.minimum(p2x, t2x) - torch.maximum(p1x, t1x)).clamp_min(0)
             * (torch.minimum(p2y, t2y) - torch.maximum(p1y, t1y)).clamp_min(0))
    union = pw * ph + tw * th - inter + _EPS
    iou = inter / union
    cw = torch.maximum(p2x, t2x) - torch.minimum(p1x, t1x)
    ch = torch.maximum(p2y, t2y) - torch.minimum(p1y, t1y)
    if kind == "giou":
        hull = cw * ch + _EPS
        return iou, iou - (hull - union) / hull
    diagonal = cw ** 2 + ch ** 2 + _EPS
    distance = (px - tx) ** 2 + (py - ty) ** 2
    v = (4 / math.pi ** 2) * (torch.atan(tw / th) - torch.atan(pw / ph)) ** 2
    with torch.no_grad():
        alpha = v / (1 - iou + v + _EPS)
    return iou, iou - distance / diagonal - alpha * v


class DirectionBLoss(nn.Module):
    """Drop-in for ``PartialTaskLoss`` on ``perception_coarse`` with the IoU box loss of Direction B (module docstring)."""

    def __init__(self, *, kind: str = "ciou", box_encoding: str = "log", bce_weight: float = 1.0,
                 iou_weight: float = 1.0, l1_weight: float = 0.0, regression_weight: float = 1.0) -> None:
        super().__init__()
        if kind not in IOU_KINDS:
            raise ValueError(f"Unknown IoU kind {kind!r}")
        self.kind, self.box_encoding = kind, check_encoding(box_encoding)
        self.weights = {"bce": bce_weight, "iou": iou_weight, "l1": l1_weight, "regression": regression_weight}
        if any(not (0 <= weight < float("inf")) for weight in self.weights.values()):
            raise ValueError("Loss weights must be finite and nonnegative")
        self.graph_id = "perception_coarse"

    def describe(self) -> dict:
        """Loss record of a run summary. ``loss`` is the class that really ran (audit fix 07/11/2026: the constant
        "DirectionBLoss" was also written by ``DenseDirectionBLoss``, so Direction C summaries named the sparse class)."""
        return {"loss": type(self).__name__, "kind": self.kind, "box_encoding": self.box_encoding,
                "weights": dict(self.weights), "box_groups": {k: [v[0], v[1], list(v[2])] for k, v in BOX_GROUPS.items()},
                "log_size_clamp": [LOG_SIZE_MIN, LOG_SIZE_MAX]}

    def forward(self, outputs: Mapping[str, Tensor], supervision: Supervision) -> LossResult:
        if set(supervision.dense) - {"vehicle_head", "rider_head"} or supervision.classes or supervision.ctc is not None:
            raise ValueError("DirectionBLoss takes the dense coarse targets only")
        total = next(iter(outputs.values())).unsqueeze(0)[:0].sum()
        components: dict[str, Tensor] = {}
        counts: dict[str, int] = {}
        for head, target in supervision.dense.items():
            prediction = outputs[head]
            loss, count = _masked_loss(prediction, target, CHANNEL_LOSSES[head]["bce"], "bce")
            components[f"{head}/bce"], counts[f"{head}/bce"] = loss, count
            total = total + loss * self.weights["bce"]
            boxed: set[int] = set()
            for group, (group_head, _, channels) in BOX_GROUPS.items():
                if group_head != head:
                    continue
                boxed.update(channels)
                chosen = list(channels)
                valid = target.valid[:, chosen]
                cells = valid.all(dim=1)
                if bool((valid.any(dim=1) & ~cells).any()):
                    raise ValueError(f"{head}: the four box channels of {group} must be supervised together")
                n = int(cells.sum().item())
                zero = prediction.unsqueeze(0)[:0].sum()
                if n == 0:
                    components[f"{head}/{group}_{self.kind}"], counts[f"{head}/{group}_{self.kind}"] = zero, 0
                    if self.weights["l1"]:
                        components[f"{head}/{group}_l1"], counts[f"{head}/{group}_l1"] = zero, 0
                    continue
                p = prediction[:, chosen].permute(0, 2, 3, 1)[cells]
                t = target.values[:, chosen].permute(0, 2, 3, 1)[cells]
                if not torch.isfinite(t).all():
                    raise ValueError("Supervised box targets must be finite")
                _, value = box_iou_terms(p, t, self.box_encoding, self.kind)
                iou_loss = (1.0 - value).mean()
                components[f"{head}/{group}_{self.kind}"], counts[f"{head}/{group}_{self.kind}"] = iou_loss, n
                total = total + iou_loss * self.weights["iou"]
                if self.weights["l1"]:
                    l1 = F.smooth_l1_loss(p, t, beta=1.0)
                    components[f"{head}/{group}_l1"], counts[f"{head}/{group}_l1"] = l1, 4 * n
                    total = total + l1 * self.weights["l1"]
            rest = tuple(c for c in CHANNEL_LOSSES[head]["regression"] if c not in boxed)
            if rest:
                loss, count = _masked_loss(prediction, target, rest, "regression")
                components[f"{head}/regression_other"], counts[f"{head}/regression_other"] = loss, count
                total = total + loss * self.weights["regression"]
        return LossResult(total, components, counts)


class DenseDirectionBLoss(DirectionBLoss):
    """The objective of ``DirectionBLoss`` computed densely: every term is evaluated on all cells and multiplied by the
    supervision mask, then divided by the mask count (0 when nothing is supervised), so no boolean indexing and no
    device-to-host synchronisation happens inside a step (the batched trainer on MPS). Same total and components as
    ``DirectionBLoss`` on the same inputs (tests); ``supervised_elements`` holds 0-d tensors instead of ints, and the
    "four box channels supervised together" check of ``DirectionBLoss`` is left to the encoder (it always writes them
    together)."""

    def forward(self, outputs: Mapping[str, Tensor], supervision: Supervision) -> LossResult:
        if set(supervision.dense) - {"vehicle_head", "rider_head"} or supervision.classes or supervision.ctc is not None:
            raise ValueError("DirectionBLoss takes the dense coarse targets only")
        total = next(iter(outputs.values())).sum() * 0.0
        components: dict[str, Tensor] = {}
        counts: dict[str, Tensor] = {}

        def masked_mean(values: Tensor, mask: Tensor) -> tuple[Tensor, Tensor]:
            count = mask.sum()
            return (values * mask).sum() / count.clamp_min(1.0), count

        for head, target in supervision.dense.items():
            prediction = outputs[head]
            bce = list(CHANNEL_LOSSES[head]["bce"])
            elements = F.binary_cross_entropy_with_logits(prediction[:, bce], target.values[:, bce], reduction="none")
            loss, count = masked_mean(elements, target.valid[:, bce].to(prediction.dtype))
            components[f"{head}/bce"], counts[f"{head}/bce"] = loss, count
            total = total + loss * self.weights["bce"]
            boxed: set[int] = set()
            for group, (group_head, _, channels) in BOX_GROUPS.items():
                if group_head != head:
                    continue
                boxed.update(channels)
                chosen = list(channels)
                cells = target.valid[:, chosen].all(dim=1).to(prediction.dtype)          # (B, H, W)
                p = prediction[:, chosen].permute(0, 2, 3, 1).reshape(-1, 4)
                t = target.values[:, chosen].permute(0, 2, 3, 1).reshape(-1, 4)
                _, value = box_iou_terms(p, t, self.box_encoding, self.kind)
                loss, count = masked_mean(1.0 - value, cells.reshape(-1))
                components[f"{head}/{group}_{self.kind}"], counts[f"{head}/{group}_{self.kind}"] = loss, count
                total = total + loss * self.weights["iou"]
                if self.weights["l1"]:
                    l1 = F.smooth_l1_loss(prediction[:, chosen], target.values[:, chosen], beta=1.0, reduction="none")
                    loss, count4 = masked_mean(l1, cells[:, None].expand_as(l1))
                    components[f"{head}/{group}_l1"], counts[f"{head}/{group}_l1"] = loss, count4
                    total = total + loss * self.weights["l1"]
            rest = [c for c in CHANNEL_LOSSES[head]["regression"] if c not in boxed]
            if rest:
                elements = F.smooth_l1_loss(prediction[:, rest], target.values[:, rest], beta=1.0, reduction="none")
                loss, count = masked_mean(elements, target.valid[:, rest].to(prediction.dtype))
                components[f"{head}/regression_other"], counts[f"{head}/regression_other"] = loss, count
                total = total + loss * self.weights["regression"]
        return LossResult(total, components, counts)


@torch.no_grad()
def reset_size_channels(model: nn.Module, value: float = math.log(4.0)) -> list[str]:
    """Warm start of a linear-encoding state under the log encoding: zero the weight rows of the size channels of both
    coarse heads and set their bias to ``value`` (ln 4: 32 px vehicles, 16 px riders/heads), so the first log-size
    predictions are a constant instead of linear widths read as exponents. Returns the tensor names changed."""
    graph = getattr(model, "graph", None)
    if not graph:
        raise ValueError("model without a graph")
    changed = []
    for node in graph["layers"]:
        channels = SIZE_CHANNELS.get(node["output"])
        if channels is None:
            continue
        if node["op"] != "conv2d" or node["requant"] or not node["bias"]:
            raise ValueError(f"head {node['output']} is not a raw conv with bias")
        conv = model.nodes[node["name"]].conv
        conv.weight[list(channels)] = 0.0
        conv.bias[list(channels)] = value
        changed += [f"nodes.{node['name']}.conv.weight[{list(channels)}]", f"nodes.{node['name']}.conv.bias[{list(channels)}]"]
    if len(changed) != 4:
        raise ValueError("both coarse heads are required")
    return changed


__all__ = ["BOX_ENCODINGS", "BOX_GROUPS", "COARSE_LOSSES", "DenseDirectionBLoss", "DirectionBLoss", "ENCODING_RECORDS", "IOU_KINDS",
           "LOG_SIZE_MAX", "LOG_SIZE_MIN", "SIZE_CHANNELS", "box_iou_terms", "check_encoding", "decode_size", "encode_size",
           "encoding_fields", "recorded_box_encoding", "reset_size_channels", "resolve_box_encoding", "resolve_box_encoding_cli"]
