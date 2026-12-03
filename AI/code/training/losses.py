"""Loss wiring and supervision helpers for the four SCNN development tasks.

The loss itself is ``software.ml.losses.PartialTaskLoss``, reused unchanged: a
false mask contributes zero loss and is never an implicit negative. This module
adds the semantic table of the dense channels, owner decision DEC-8, a guard
against one-sided BCE supervision and a JSON-friendly loss report.

Dense channel semantics, derived from ``software.ml.scnn_dataset._coarse`` /
``_plate`` and ``software.ml.losses.CHANNEL_LOSSES`` (stride = input pixels per
cell; "stride unit" = pixels / stride; col/row = cell column/row)::

    vehicle_head (N, 8, 48, 80), stride 8 on the 640x384 letterboxed input
      0 BCE  vehicle objectness: 1 on the cell holding the box centre; 0 only
             on cells that a reviewed-background authorisation declares empty
      1 BCE  motorcycle: 1 for a motorcycle; 0 only for a known other subtype
             (DSV2 observed profile; the DSV1 positive-only profile never sets 0)
      2 reg  box width in stride units
      3 reg  box height in stride units
      4 reg  centre x inside the cell: cx / 8 - col, in [0, 1)
      5 reg  centre y inside the cell: cy / 8 - row, in [0, 1)
      6 reg  ground-contact x minus centre x, / 8 (observed ground contact only)
      7 reg  ground-contact y minus centre y, / 8

    rider_head (N, 13, 96, 160), stride 4 on the same input
      0 BCE  rider objectness (cell of the rider-box centre; 0 on authorised background)
      1 reg  rider box width in stride units
      2 reg  rider box height in stride units
      3 reg  rider centre x inside the cell
      4 reg  rider centre y inside the cell
      5 BCE  head objectness (cell of the head-box centre; 0 on authorised background)
      6 reg  head box width in stride units
      7 reg  head box height in stride units
      8 reg  head centre x inside the cell
      9 reg  head centre y inside the cell
     10 reg  head-to-rider centre x, (rider_cx - head_cx) / 4 (confirmed association only)
     11 reg  head-to-rider centre y
     12 BCE  head visibility: 1 full_visible, 0 partial_visible (DSV2 observed profile only)

    corners (N, 10, 16, 24), stride 8 on the 192x128 letterboxed plate ROI
      0 BCE  plate objectness (cell of the plate-bbox centre; 0 on authorised background)
      1..8 reg  corner offsets from the cell centre in stride units,
                (px - (8 * col + 4)) / 8, in the order TL.x TL.y TR.x TR.y BR.x
                BR.y BL.x BL.y (clockwise, starting at the topmost-left corner)
      9 BCE  readability: 1 readable, 0 limited/unreadable (unknown is unsupervised)

A BCE channel supervised with one polarity only (all positives or all
negatives) is degenerate: its minimiser is a constant logit, not a detector.
``bce_channel_counts`` measures this and ``mask_bce_channels`` removes such
channels from the objective; no negative is ever invented.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Any, Iterable, Mapping, Sequence

import torch
from torch import Tensor

from software.ml.losses import (CHANNEL_LOSSES, ClassTarget, CTCTarget, DenseTarget, LossResult,
                                PartialTaskLoss, Supervision)

TASKS = ("perception_coarse", "helmet_roi96", "plate_roi128x192", "ocr_line32x160")
TASK_HEADS = {"perception_coarse": ("vehicle_head", "rider_head"),
              "plate_roi128x192": ("corners",), "helmet_roi96": (), "ocr_line32x160": ()}
HEAD_SHAPES = {"vehicle_head": (8, 48, 80), "rider_head": (13, 96, 160), "corners": (10, 16, 24)}
HEAD_STRIDE_PX = {"vehicle_head": 8, "rider_head": 4, "corners": 8}


@dataclass(frozen=True)
class Channel:
    index: int
    name: str
    kind: str  # "bce" or "regression", taken from CHANNEL_LOSSES
    meaning: str


_MEANING = {
    "vehicle_head": (
        ("objectness", "1 on the box-centre cell; 0 only on authorised background"),
        ("motorcycle", "1 motorcycle; 0 known other subtype (observed profile only)"),
        ("box_w", "box width in stride units"), ("box_h", "box height in stride units"),
        ("centre_x", "cx / 8 - col"), ("centre_y", "cy / 8 - row"),
        ("contact_dx", "(ground_x - centre_x) / 8, observed contact only"),
        ("contact_dy", "(ground_y - centre_y) / 8, observed contact only")),
    "rider_head": (
        ("rider_objectness", "1 on the rider-centre cell; 0 only on authorised background"),
        ("rider_w", "rider box width in stride units"), ("rider_h", "rider box height in stride units"),
        ("rider_centre_x", "cx / 4 - col"), ("rider_centre_y", "cy / 4 - row"),
        ("head_objectness", "1 on the head-centre cell; 0 only on authorised background"),
        ("head_w", "head box width in stride units"), ("head_h", "head box height in stride units"),
        ("head_centre_x", "cx / 4 - col"), ("head_centre_y", "cy / 4 - row"),
        ("head_to_rider_dx", "(rider_cx - head_cx) / 4, confirmed association only"),
        ("head_to_rider_dy", "(rider_cy - head_cy) / 4, confirmed association only"),
        ("head_visibility", "1 full_visible, 0 partial_visible (observed profile only)")),
    "corners": (
        ("objectness", "1 on the plate-bbox-centre cell; 0 only on authorised background"),
        ("tl_x", "(px - (8 col + 4)) / 8"), ("tl_y", "(py - (8 row + 4)) / 8"),
        ("tr_x", "(px - (8 col + 4)) / 8"), ("tr_y", "(py - (8 row + 4)) / 8"),
        ("br_x", "(px - (8 col + 4)) / 8"), ("br_y", "(py - (8 row + 4)) / 8"),
        ("bl_x", "(px - (8 col + 4)) / 8"), ("bl_y", "(py - (8 row + 4)) / 8"),
        ("readability", "1 readable, 0 limited/unreadable; unknown unsupervised")),
}


def _channel_table() -> dict[str, tuple[Channel, ...]]:
    table = {}
    for head, rows in _MEANING.items():
        kinds = {channel: kind for kind, channels in CHANNEL_LOSSES[head].items() for channel in channels}
        if sorted(kinds) != list(range(len(rows))) or len(rows) != HEAD_SHAPES[head][0]:
            raise ValueError(f"Channel table of {head} disagrees with CHANNEL_LOSSES")
        table[head] = tuple(Channel(i, name, kinds[i], meaning) for i, (name, meaning) in enumerate(rows))
    return table


CHANNEL_SEMANTICS = _channel_table()


def build_loss(task: str, *, bce_weight: float = 1.0, regression_weight: float = 1.0,
               class_weight: float = 1.0, ctc_weight: float = 1.0) -> PartialTaskLoss:
    """Return the accepted partial-supervision loss for a semantic task id."""
    if task not in TASKS:
        raise ValueError(f"Unknown task: {task}")
    return PartialTaskLoss(task, bce_weight=bce_weight, regression_weight=regression_weight,
                           class_weight=class_weight, ctc_weight=ctc_weight)


def _with_dense(supervision: Supervision, replacements: Mapping[str, DenseTarget]) -> Supervision:
    return Supervision(dense={**supervision.dense, **replacements}, classes=supervision.classes,
                       ctc=supervision.ctc)


def _clear_channels(target: DenseTarget, rows: Tensor | None, channels: Sequence[int]) -> DenseTarget:
    """Copy of ``target`` with ``channels`` unsupervised (valid False, values zero) on ``rows``."""
    values, valid = target.values.clone(), target.valid.clone()
    selector = torch.zeros(valid.shape[:2], dtype=torch.bool, device=valid.device)
    selector[:, list(channels)] = True
    if rows is not None:
        selector &= rows.to(valid.device).unsqueeze(1)
    selector = selector[:, :, None, None].expand_as(valid)
    valid[selector] = False
    values[selector] = 0.0
    return DenseTarget(values, valid)


def mask_corner_and_readability(supervision: Supervision,
                                parent_confirmed: Tensor | Sequence[bool]) -> Supervision:
    """Owner decision DEC-8: a plate without a confirmed parent keeps box supervision only.

    Channel 0 of ``corners`` (objectness at the box-centre cell, and authorised
    background) is kept. Channels 1..9 (corners, readability) lose their valid
    mask, and their target values are zeroed to keep the loader invariant that
    values are zero where the mask is false, for every batch row whose parent
    is not confirmed. Rows with a confirmed parent and all other targets are
    untouched; the input supervision is never modified.
    """
    if "corners" not in supervision.dense:
        raise ValueError("DEC-8 applies to the corners head of the plate task")
    target = supervision.dense["corners"]
    confirmed = torch.as_tensor(parent_confirmed)
    if confirmed.dtype != torch.bool or confirmed.shape != (target.values.shape[0],):
        raise ValueError("parent_confirmed must be one bool per batch row")
    return _with_dense(supervision, {"corners": _clear_channels(target, ~confirmed, range(1, 10))})


def bce_channel_counts(supervision: Supervision) -> dict[str, dict[str, int]]:
    """Supervised positive/negative element counts of every BCE channel, keyed "head/channel"."""
    counts = {}
    for head, target in supervision.dense.items():
        for channel in CHANNEL_LOSSES[head]["bce"]:
            valid = target.valid[:, channel]
            positive = valid & (target.values[:, channel] >= 0.5)
            counts[f"{head}/{channel}"] = {"positives": int(positive.sum()),
                                           "negatives": int((valid & ~positive).sum())}
    return counts


def positive_only_channels(counts: Mapping[str, Mapping[str, int]]) -> list[str]:
    """BCE channels with supervised elements of exactly one polarity (degenerate objectives)."""
    return sorted(key for key, c in counts.items() if (c["positives"] > 0) != (c["negatives"] > 0))


def mask_bce_channels(supervision: Supervision, keys: Iterable[str]) -> Supervision:
    """Remove the given "head/channel" BCE channels from the objective; nothing is invented."""
    by_head: dict[str, list[int]] = {}
    for key in keys:
        head, _, channel = key.partition("/")
        if head not in supervision.dense or int(channel) not in CHANNEL_LOSSES[head]["bce"]:
            raise ValueError(f"Not a supervised BCE channel: {key}")
        by_head.setdefault(head, []).append(int(channel))
    return _with_dense(supervision, {head: _clear_channels(supervision.dense[head], None, channels)
                                     for head, channels in by_head.items()})


def supervision_to(supervision: Supervision, device: torch.device | str) -> Supervision:
    """Move every supervision tensor to ``device`` (the loss requires matching devices)."""
    dense = {k: DenseTarget(t.values.to(device), t.valid.to(device)) for k, t in supervision.dense.items()}
    classes = {k: ClassTarget(t.indices.to(device), t.valid.to(device)) for k, t in supervision.classes.items()}
    ctc = supervision.ctc
    if ctc is not None:
        lengths = None if ctc.input_lengths is None else ctc.input_lengths.to(device)
        ctc = CTCTarget(tuple(s.to(device) for s in ctc.sequences), ctc.valid.to(device), lengths)
    return Supervision(dense=dense, classes=classes, ctc=ctc)


def loss_report(result: LossResult) -> dict[str, Any]:
    """Per-component loss values and supervised element counts as plain Python numbers."""
    return {"total": float(result.total.detach()),
            "components": {name: {"value": float(value.detach()),
                                  "supervised_elements": int(result.supervised_elements[name])}
                           for name, value in result.components.items()}}
