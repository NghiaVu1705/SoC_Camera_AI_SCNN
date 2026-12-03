"""Evaluation harness: measures a model on a dev or test source and nothing else.

``evaluate`` runs under ``torch.no_grad`` in eval mode, restores the previous
mode, never touches an optimiser and returns plain numbers. It is read-only for the
model: a quantisation model has its ``update_scales`` switched off for the
measurement (restored afterwards), so evaluation data never reaches an activation
observer, and the SHA-256 of the whole ``state_dict`` is compared before and after
(``EvaluationMutatedModel`` otherwise). The state found on entry is kept and put back
when a change is detected, and also when the measurement fails half-way, so the model
leaves ``evaluate`` as it entered it. It contains no
checkpoint selection and no thresholds tuned on the data; selection lives in
``checkpoint.select_best_checkpoint``, which refuses test reports. Every report
carries the label-provenance histograms of the evaluated samples (canonical
class and declared detail, e.g. "agent" and "agent_unreviewed") and aggregate
numbers only (no decoded text, no sample content).

Metrics (all on supervised elements only; an undefined quantity is ``None``):

* helmet: accuracy, per-class precision/recall/F1 (F1 = 2TP / (2TP + FP + FN)),
  confusion matrix (rows = truth, columns = prediction; classes helmet,
  no_helmet, unverifiable).
* ocr: exact-match rate and corpus character error rate (Levenshtein over
  class indices) of the accepted greedy CTC rule of ``software.ml.roi_ctc_s32``
  (blank = 35 emits nothing but updates "previous"; ties -> lowest class).
* plate: objectness peak accuracy (is the strongest response one of the
  annotated plate cells; a peak on an unsupervised neighbouring cell counts as
  a miss, so ``..._within_1_cell`` also reports peaks within one cell of an
  annotated one), cell-level objectness accuracy at a stated threshold, and
  mean per-corner Euclidean error in input pixels at the annotated cell, only
  where all eight corner channels are supervised.
* coarse: per entity (vehicle, rider, head) objectness precision/recall/F1 at a
  stated threshold over supervised cells, and box width/height absolute error
  in input pixels on matched cells (predicted and annotated positive).
  Precision and F1 need authorised negative cells; without them they are
  ``None``, because a false positive on an unsupervised cell is unobservable.
  The macro F1 averages the entities whose F1 is defined.
"""
from __future__ import annotations

from collections import Counter
import contextlib
import hashlib
from typing import Any, Iterator, Sequence

import torch
from torch import Tensor, nn
from torch.nn import functional as F

from software.ml.losses import OCR_BLANK, Supervision

from .data import Batch, ProvenanceError, SplitError, TrainingSource, evaluation_units
from .losses import HEAD_STRIDE_PX

REPORT_SCHEMA = "EITS_SCNN_EVAL_REPORT_1"
HELMET_CLASSES = ("helmet", "no_helmet", "unverifiable")
# Primary dev metric and direction per task, used by checkpoint selection.
PRIMARY_METRICS = {"helmet_roi96": ("accuracy", "max"), "ocr_line32x160": ("character_error_rate", "min"),
                   "plate_roi128x192": ("mean_corner_error_px", "min"),
                   "perception_coarse": ("objectness_f1_macro", "max")}
_COARSE_ENTITIES = (("vehicle", "vehicle_head", 0, 2, 3), ("rider", "rider_head", 0, 1, 2),
                    ("head", "rider_head", 5, 6, 7))


class WindowStateError(RuntimeError):
    """The P4 state link of a coarse window did not behave as a cold-then-warm sequence."""


class EvaluationMutatedModel(RuntimeError):
    """evaluate() changed the model's state_dict: measuring must leave weights, buffers and scales as they were."""


def state_digest(model: nn.Module) -> str:
    """SHA-256 over name, dtype, shape and bytes of every tensor of ``model.state_dict()`` (parameters and buffers)."""
    digest = hashlib.sha256()
    for name, value in sorted(model.state_dict().items()):
        tensor = value.detach().cpu().contiguous()
        digest.update(f"{name}|{tensor.dtype}|{tuple(tensor.shape)}|".encode())
        digest.update(tensor.numpy().tobytes())
    return digest.hexdigest()


@contextlib.contextmanager
def frozen_scales(model: nn.Module) -> Iterator[None]:
    """Quantisation observers must not see evaluation data: ``update_scales`` is off for the block and then restored."""
    previous = getattr(model, "update_scales", None)
    if previous is not None:
        model.update_scales = False
    try:
        yield
    finally:
        if previous is not None:
            model.update_scales = previous


def run_window(model: nn.Module, task: str, batches: Sequence[Batch], *, bptt: bool) -> list[dict[str, Tensor]]:
    """Forward one unit: an ROI micro-batch, or a coarse window with the P4 state link.

    The first coarse frame is a cold start (``state=None``); every later frame
    receives the state committed by the previous one. ``bptt`` keeps the graph
    of that link (``commit(detach=False)``); otherwise it is detached. A frame
    that the model resets although a warm state was passed raises.
    """
    if task != "perception_coarse":
        (batch,) = batches
        return [model(batch.images).outputs]
    outputs, state = [], None
    for position, batch in enumerate(batches):
        result = model(batch.images, state=state, frame=batch.frame)
        stats = getattr(result, "state_stats", None) or {}
        cold = stats.get("cold_start")
        if cold is not None and cold != (position == 0):
            raise WindowStateError(f"Frame {position} of the window had cold_start={cold} "
                                   f"(reset_reason={stats.get('reset_reason')!r})")
        outputs.append(result.outputs)
        state = result.state.commit(detach=not bptt) if position < len(batches) - 1 else None
    return outputs


def greedy_ctc_decode(logits_tc: Tensor) -> list[int]:
    """Greedy CTC decode of (T, 36) scores with the accepted ``roi_ctc_s32`` rule."""
    decoded, previous = [], OCR_BLANK
    for winner in logits_tc.argmax(dim=-1).tolist():
        if winner != OCR_BLANK and winner != previous:
            decoded.append(winner)
        previous = winner
    return decoded


def edit_distance(a: Sequence[int], b: Sequence[int]) -> int:
    previous = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        current = [i]
        for j, y in enumerate(b, 1):
            current.append(min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (x != y)))
        previous = current
    return previous[-1]


def _ratio(numerator: float, denominator: float) -> float | None:
    return numerator / denominator if denominator else None


def _f1(tp: int, fp: int, fn: int) -> float | None:
    """F1 in confusion form, 2TP / (2TP + FP + FN); undefined only when there is nothing to score."""
    return 2 * tp / (2 * tp + fp + fn) if 2 * tp + fp + fn else None


class HelmetMeter:
    def __init__(self) -> None:
        self.confusion = [[0] * 3 for _ in HELMET_CLASSES]

    def update(self, supervision: Supervision, outputs: dict[str, Tensor]) -> None:
        target = supervision.classes["logits"]
        guesses = outputs["logits"][:, :, 0, 0].argmax(dim=1)
        for truth, guess in zip(target.indices[target.valid].tolist(), guesses[target.valid].tolist()):
            self.confusion[truth][guess] += 1

    def result(self) -> dict[str, Any]:
        total = sum(map(sum, self.confusion))
        per_class = {}
        for i, name in enumerate(HELMET_CLASSES):
            tp, predicted, actual = self.confusion[i][i], sum(row[i] for row in self.confusion), sum(self.confusion[i])
            per_class[name] = {"precision": _ratio(tp, predicted), "recall": _ratio(tp, actual),
                               "f1": _f1(tp, predicted - tp, actual - tp), "support": actual}
        return {"accuracy": _ratio(sum(self.confusion[i][i] for i in range(3)), total), "n_supervised": total,
                "per_class": per_class, "confusion_matrix": self.confusion,
                "confusion_axes": "rows=truth, columns=prediction"}


class OcrMeter:
    def __init__(self) -> None:
        self.rows = self.exact = self.distance = self.reference_chars = 0

    def update(self, supervision: Supervision, outputs: dict[str, Tensor]) -> None:
        logits, ctc = outputs["ctc_logits_tnc"], supervision.ctc
        for row in ctc.valid.nonzero().flatten().tolist():
            steps = logits.shape[0] if ctc.input_lengths is None else int(ctc.input_lengths[row])
            reference = ctc.sequences[row].tolist()
            decoded = greedy_ctc_decode(logits[:steps, row])
            self.rows += 1
            self.exact += decoded == reference
            self.distance += edit_distance(decoded, reference)
            self.reference_chars += len(reference)

    def result(self) -> dict[str, Any]:
        return {"exact_match_rate": _ratio(self.exact, self.rows),
                "character_error_rate": _ratio(self.distance, self.reference_chars),
                "n_supervised": self.rows, "reference_characters": self.reference_chars,
                "decode_rule": "greedy; blank=35 emits nothing but updates previous; ties -> lowest class"}


class PlateMeter:
    def __init__(self, threshold: float) -> None:
        self.threshold = threshold
        self.cells = self.cells_correct = self.positives = self.negatives = 0
        self.peak_rows = self.peak_hits = self.peak_near_hits = 0
        self.corner_cells = 0
        self.corner_error_px = 0.0

    def update(self, supervision: Supervision, outputs: dict[str, Tensor]) -> None:
        prediction, target = outputs["corners"], supervision.dense["corners"]
        valid0 = target.valid[:, 0]
        positive = valid0 & (target.values[:, 0] >= 0.5)
        negative = valid0 & ~positive
        decided = torch.sigmoid(prediction[:, 0]) >= self.threshold
        self.cells += int(valid0.sum())
        self.cells_correct += int(((decided & positive) | (~decided & negative)).sum())
        self.positives += int(positive.sum())
        self.negatives += int(negative.sum())
        for row in positive.flatten(1).any(dim=1).nonzero().flatten().tolist():
            peak = int(prediction[row, 0].flatten().argmax())
            self.peak_rows += 1
            self.peak_hits += int(positive[row].flatten()[peak])
            near = F.max_pool2d(positive[row].float()[None, None], 3, 1, 1)[0, 0] > 0
            self.peak_near_hits += int(near.flatten()[peak])
        located = positive & target.valid[:, 1:9].all(dim=1)
        if located.any():
            guess = prediction[:, 1:9].permute(0, 2, 3, 1)[located].view(-1, 4, 2)
            truth = target.values[:, 1:9].permute(0, 2, 3, 1)[located].view(-1, 4, 2)
            self.corner_cells += guess.shape[0]
            self.corner_error_px += float((guess - truth).norm(dim=-1).sum()) * HEAD_STRIDE_PX["corners"]

    def result(self) -> dict[str, Any]:
        return {"objectness_peak_accuracy": _ratio(self.peak_hits, self.peak_rows),
                "objectness_peak_accuracy_within_1_cell": _ratio(self.peak_near_hits, self.peak_rows),
                "n_peak_samples": self.peak_rows,
                "objectness_cell_accuracy": _ratio(self.cells_correct, self.cells),
                "objectness_threshold": self.threshold,
                "n_positive_cells": self.positives, "n_negative_cells": self.negatives,
                "mean_corner_error_px": _ratio(self.corner_error_px, 4 * self.corner_cells),
                "n_corner_cells": self.corner_cells}


class CoarseMeter:
    def __init__(self, threshold: float) -> None:
        self.threshold = threshold
        self.counts = {name: Counter() for name, *_ in _COARSE_ENTITIES}
        self.errors = {name: [0.0, 0.0] for name, *_ in _COARSE_ENTITIES}

    def update(self, supervision: Supervision, outputs: dict[str, Tensor]) -> None:
        for name, head, objectness, width, height in _COARSE_ENTITIES:
            prediction, target = outputs[head], supervision.dense[head]
            valid = target.valid[:, objectness]
            positive = valid & (target.values[:, objectness] >= 0.5)
            negative = valid & ~positive
            decided = torch.sigmoid(prediction[:, objectness]) >= self.threshold
            matched = decided & positive & target.valid[:, width] & target.valid[:, height]
            counts = self.counts[name]
            counts["tp"] += int((decided & positive).sum())
            counts["fp"] += int((decided & negative).sum())
            counts["fn"] += int((~decided & positive).sum())
            counts["positives"] += int(positive.sum())
            counts["negatives"] += int(negative.sum())
            counts["matched"] += int(matched.sum())
            stride = HEAD_STRIDE_PX[head]
            for slot, channel in enumerate((width, height)):
                error = (prediction[:, channel] - target.values[:, channel]).abs() * stride
                self.errors[name][slot] += float(error[matched].sum())

    def result(self) -> dict[str, Any]:
        entities, f1s = {}, []
        for name, *_ in _COARSE_ENTITIES:
            c = self.counts[name]
            observable = c["negatives"] > 0  # a false positive can only be seen on an authorised negative cell
            f1 = _f1(c["tp"], c["fp"], c["fn"]) if observable else None
            f1s.extend([] if f1 is None else [f1])
            entities[name] = {
                "precision": _ratio(c["tp"], c["tp"] + c["fp"]) if observable else None,
                "recall": _ratio(c["tp"], c["positives"]), "f1": f1, "n_positive_cells": c["positives"],
                "n_negative_cells": c["negatives"], "n_matched": c["matched"],
                "box_w_mae_px": _ratio(self.errors[name][0], c["matched"]),
                "box_h_mae_px": _ratio(self.errors[name][1], c["matched"]),
                "precision_note": None if observable else "no authorised negative cells: precision unobservable"}
        return {"objectness_f1_macro": sum(f1s) / len(f1s) if f1s else None,
                "objectness_threshold": self.threshold, "entities": entities}


def make_meter(task: str, threshold: float) -> HelmetMeter | OcrMeter | PlateMeter | CoarseMeter:
    if task == "helmet_roi96":
        return HelmetMeter()
    if task == "ocr_line32x160":
        return OcrMeter()
    return PlateMeter(threshold) if task == "plate_roi128x192" else CoarseMeter(threshold)


def evaluate(model: nn.Module, source: TrainingSource, split: str, *, batch_size: int = 8,
             sequence_frames: int = 2, objectness_threshold: float = 0.5) -> dict[str, Any]:
    """Measure ``model`` on a dev or test source. Reads only; returns a JSON-friendly report."""
    if split not in ("dev", "test"):
        raise SplitError("evaluate() measures the dev or test split only")
    if source.split != split:
        raise SplitError(f"Source split {source.split!r} differs from the requested {split!r}")
    if source.allow_machine_draft_for_loader_check:
        raise ProvenanceError("A loader-check source carries no supervision and cannot be evaluated")
    device = next(model.parameters()).device
    units = evaluation_units(source, batch_size, sequence_frames)
    if not units:
        raise ValueError("No evaluation unit can be formed from this source (coarse needs contiguous frames)")
    meter, provenance, detail, items = make_meter(source.task, objectness_threshold), Counter(), Counter(), 0
    state_before = state_digest(model)
    snapshot = {name: value.detach().clone() for name, value in model.state_dict().items()}   # state on entry (small models: cheap)
    was_training = model.training
    model.eval()
    try:
        with torch.no_grad(), frozen_scales(model):
            for unit in units:
                batches = [b.to(device) for b in source.unit(unit)]
                for batch, outputs in zip(batches, run_window(model, source.task, batches, bptt=False)):
                    meter.update(batch.supervision, outputs)
                    provenance.update(batch.label_sources)
                    detail.update(batch.label_source_detail)
                    items += len(batch.sample_ids)
        if state_digest(model) != state_before:
            model.load_state_dict(snapshot)      # the model leaves evaluate() as it entered it, also when the error is raised
            raise EvaluationMutatedModel("evaluate() changed the model state_dict; a measurement must be read-only")
    except EvaluationMutatedModel:
        raise
    except BaseException:
        if state_digest(model) != state_before:   # a measurement that fails half-way must not leave a changed model either
            model.load_state_dict(snapshot)
        raise
    finally:
        model.train(was_training)
    return {"schema": REPORT_SCHEMA, "task": source.task, "split": split,
            "graph_id": getattr(model, "graph_id", None), "graph_sha256": getattr(model, "graph_sha256", None),
            "data_manifest_sha256": source.manifest_sha256, "synthetic": source.synthetic,
            "scope": ("SYNTHETIC_SMOKE_NOT_A_QUALITY_MEASUREMENT" if source.synthetic else "MEASUREMENT_ONLY"),
            "n_items": items, "n_items_skipped": len(source) - items,
            "label_provenance": dict(sorted(provenance.items())),
            "label_provenance_detail": dict(sorted(detail.items())), "metrics": meter.result()}
