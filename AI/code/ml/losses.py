"""Loss interfaces for explicitly supplied partial supervision.

Missing fields and false masks contribute zero loss, not implicit negatives.
Masks are annotation completeness/eligibility masks, never prediction masks.
No box rasterization, pseudo labels, geometry inference or alphabet repair.
"""

from __future__ import annotations

from dataclasses import dataclass, field

import torch
from torch import Tensor, nn
from torch.nn import functional as F


@dataclass(frozen=True)
class DenseTarget:
    values: Tensor
    valid: Tensor


@dataclass(frozen=True)
class ClassTarget:
    indices: Tensor
    valid: Tensor


@dataclass(frozen=True)
class CTCTarget:
    # Explicit per-row character sequences: blank is excluded from targets.
    sequences: tuple[Tensor, ...]
    valid: Tensor
    input_lengths: Tensor | None = None


@dataclass(frozen=True)
class Supervision:
    dense: dict[str, DenseTarget] = field(default_factory=dict)
    classes: dict[str, ClassTarget] = field(default_factory=dict)
    ctc: CTCTarget | None = None


@dataclass(frozen=True)
class LossResult:
    total: Tensor
    components: dict[str, Tensor]
    supervised_elements: dict[str, int]


# Channel meaning comes from the frozen public raw-head tables.
CHANNEL_LOSSES = {
    "vehicle_head": {"bce": (0, 1), "regression": (2, 3, 4, 5, 6, 7)},
    "rider_head": {"bce": (0, 5, 12), "regression": (1, 2, 3, 4, 6, 7, 8, 9, 10, 11)},
    "corners": {"bce": (0, 9), "regression": tuple(range(1, 9))},
}
OCR_ALPHABET = "0123456789ABCDEFGHIJKLMNOPQRSTUVXYZ"
OCR_BLANK = len(OCR_ALPHABET)  # Frozen 36 classes: symbols 0..34, blank 35.


def _masked_loss(prediction: Tensor, target: DenseTarget, channels: tuple[int, ...],
                 kind: str) -> tuple[Tensor, int]:
    if target.values.shape != prediction.shape or target.valid.shape != prediction.shape:
        raise ValueError("Dense supervision values and explicit per-element masks must match the raw head")
    if target.values.dtype != prediction.dtype or target.valid.dtype != torch.bool or target.values.device != prediction.device or target.valid.device != prediction.device:
        raise ValueError("Dense target/mask device or bool mask dtype differs")
    chosen = target.valid[:, channels]
    count = int(chosen.sum().item())
    if count == 0:
        return prediction.unsqueeze(0)[:0].sum(), 0
    p = prediction[:, channels][chosen]
    t = target.values[:, channels][chosen]
    if not torch.isfinite(t).all():
        raise ValueError("Supervised target values must be finite")
    if kind == "bce":
        if ((t < 0) | (t > 1)).any():
            raise ValueError("BCE target must be in [0,1] on supervised elements")
        return F.binary_cross_entropy_with_logits(p, t), count
    return F.smooth_l1_loss(p, t, beta=1.0), count


class PartialTaskLoss(nn.Module):
    def __init__(self, graph_id: str, *, bce_weight: float = 1.0,
                 regression_weight: float = 1.0, class_weight: float = 1.0,
                 ctc_weight: float = 1.0) -> None:
        super().__init__()
        if graph_id == "perception_shared_helmet_ablation":
            raise ValueError("Shared-helmet ablation needs separately reviewed joint-class targets/loss")
        if graph_id not in {"perception_coarse", "helmet_roi96", "plate_roi128x192", "ocr_line32x160"}:
            raise ValueError("Unknown task graph")
        self.graph_id = graph_id
        self.weights = {"bce": bce_weight, "regression": regression_weight,
                        "class": class_weight, "ctc": ctc_weight}
        if any(not 0 <= weight < float("inf") for weight in self.weights.values()):
            raise ValueError("Loss weights must be finite and nonnegative")
        self.ctc_loss = nn.CTCLoss(blank=OCR_BLANK, reduction="mean", zero_infinity=False)

    def forward(self, outputs: dict[str, Tensor], supervision: Supervision) -> LossResult:
        expected = {
            "perception_coarse": {"vehicle_head", "rider_head"},
            "plate_roi128x192": {"corners"},
            "helmet_roi96": set(), "ocr_line32x160": set(),
        }[self.graph_id]
        if set(supervision.dense) - expected:
            raise ValueError("Supervision contains dense targets for another graph")
        allowed_classes = {"logits"} if self.graph_id == "helmet_roi96" else set()
        if set(supervision.classes) - allowed_classes:
            raise ValueError("Supervision contains class targets for another graph")
        if supervision.ctc is not None and self.graph_id != "ocr_line32x160":
            raise ValueError("CTC supervision belongs only to the OCR line graph")
        total = next(iter(outputs.values())).unsqueeze(0)[:0].sum()
        components: dict[str, Tensor] = {}
        counts: dict[str, int] = {}
        for head, target in supervision.dense.items():
            for kind, channels in CHANNEL_LOSSES[head].items():
                loss, count = _masked_loss(outputs[head], target, channels, kind)
                name = f"{head}/{kind}"
                components[name], counts[name] = loss, count
                total = total + loss * self.weights[kind]
        if "logits" in supervision.classes:
            target = supervision.classes["logits"]
            logits = outputs["logits"][:, :, 0, 0]
            if target.indices.shape != (logits.shape[0],) or target.valid.shape != target.indices.shape:
                raise ValueError("Class targets require one index and eligibility mask per ROI")
            if target.indices.dtype != torch.long or target.valid.dtype != torch.bool:
                raise ValueError("Class labels require long indices and bool masks")
            if target.indices.device != logits.device or target.valid.device != logits.device:
                raise ValueError("Class target device differs")
            count = int(target.valid.sum().item())
            selected = target.indices[target.valid]
            if ((selected < 0) | (selected >= 3)).any():
                raise ValueError("Helmet class index must be 0=helmet, 1=no_helmet, 2=unverifiable")
            loss = F.cross_entropy(logits[target.valid], selected) if count else logits.unsqueeze(0)[:0].sum()
            components["logits/class"], counts["logits/class"] = loss, count
            total = total + loss * self.weights["class"]
        if supervision.ctc is not None:
            loss, count = self._ctc(outputs["ctc_logits_tnc"], supervision.ctc)
            components["ctc_head/ctc"], counts["ctc_head/ctc"] = loss, count
            total = total + loss * self.weights["ctc"]
        return LossResult(total, components, counts)

    def _ctc(self, logits: Tensor, target: CTCTarget) -> tuple[Tensor, int]:
        time, batch, classes = logits.shape
        if classes != 36 or target.valid.shape != (batch,) or target.valid.dtype != torch.bool:
            raise ValueError("CTC expects frozen 36 classes and explicit per-row bool mask")
        if len(target.sequences) != batch:
            raise ValueError("Provide one explicit sequence per row; unannotated rows use false masks")
        input_lengths = target.input_lengths
        if input_lengths is None:
            input_lengths = torch.full((batch,), time, dtype=torch.long)
        if input_lengths.dtype != torch.long or input_lengths.shape != (batch,):
            raise ValueError("CTC input lengths must be a long batch vector")
        ids = target.valid.detach().cpu().nonzero(as_tuple=False).flatten().tolist()
        if not ids:
            return logits.unsqueeze(0)[:0].sum(), 0
        sequences = []
        lengths = []
        inputs = []
        for index in ids:
            sequence = target.sequences[index]
            if sequence.ndim != 1 or sequence.dtype != torch.long:
                raise ValueError("CTC target rows require 1D long symbol sequences")
            if ((sequence < 0) | (sequence >= OCR_BLANK)).any():
                raise ValueError("Unsupported symbol/blank in CTC target; do not repair alphabet silently")
            length = int(input_lengths[index].item())
            repeats = int((sequence[1:] == sequence[:-1]).sum().item())
            if length < 1 or length > time or len(sequence) + repeats > length:
                raise ValueError("CTC alignment is impossible for the supplied row/input length")
            sequences.append(sequence.to(logits.device))
            lengths.append(len(sequence))
            inputs.append(length)
        packed = torch.cat(sequences)
        selected = logits[:, ids, :].log_softmax(dim=2)
        loss = self.ctc_loss(selected, packed, torch.tensor(inputs, dtype=torch.long),
                             torch.tensor(lengths, dtype=torch.long))
        if not torch.isfinite(loss):
            raise FloatingPointError("Nonfinite CTC loss; masked/invalid labels are not hidden")
        return loss, len(ids)
