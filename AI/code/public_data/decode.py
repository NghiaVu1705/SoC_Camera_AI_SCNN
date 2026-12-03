"""Plain peak/NMS decoding of the coarse dev graph's heads (letterboxed 640x384 pixels), shared by the public object-level
evaluation and the demo. Not the contract decoder: ``software.ml.coarse_decode`` is bound to the historical R6 graph
identity and holds the dev graph.

Channel semantics follow ``software/training/losses.py``: vehicle_head 0 objectness, 1 motorcycle, 2-3 w/h over 8,
4-5 centre offsets in cells; rider_head 0 rider objectness, 1-2 w/h over 4, 3-4 offsets, 5 head objectness, 6-7 w/h
over 4, 8-9 offsets. Weights trained with the Direction B log encoding (``coarse_box_b``) hold ln(w/stride),
ln(h/stride) in the size channels: decode them with ``box_encoding="log"`` (the default is the linear encoding, which
reads a log-encoded size as a few pixels without any error). The command lines that decode a saved state do not rely on
that default: they resolve the encoding from the record next to the state (``coarse_box_b.resolve_box_encoding_cli``)
and pass it to every call (audit fix 07/11/2026). ``tests/public_data`` pins this table against the frozen channel
table of ``software.training.losses`` and against the encoder (round trips of all three categories).
"""
from __future__ import annotations

from typing import Sequence

import torch

from .coarse_box_b import check_encoding, decode_size

LAYOUT = {"vehicle": ("vehicle_head", 8, 0, 2, 3, 4, 5), "rider": ("rider_head", 4, 0, 1, 2, 3, 4),
          "head": ("rider_head", 4, 5, 6, 7, 8, 9)}


def peaks(heat: torch.Tensor, threshold: float, top_k: int) -> list[tuple[int, int, float]]:
    pooled = torch.nn.functional.max_pool2d(heat[None, None], 3, stride=1, padding=1)[0, 0]
    keep = (heat >= threshold) & (heat == pooled)
    rows, cols = torch.nonzero(keep, as_tuple=True)
    scores = heat[rows, cols]
    order = torch.argsort(scores, descending=True)[:top_k]
    return [(int(rows[i]), int(cols[i]), float(scores[i])) for i in order]


def iou(a: Sequence[float], b: Sequence[float]) -> float:
    ix = max(0.0, min(a[2], b[2]) - max(a[0], b[0]))
    iy = max(0.0, min(a[3], b[3]) - max(a[1], b[1]))
    inter = ix * iy
    union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - inter
    return inter / union if union > 0 else 0.0


def nms(boxes: list[dict], threshold: float) -> list[dict]:
    kept: list[dict] = []
    for box in sorted(boxes, key=lambda b: -b["score"]):
        if all(iou(box["bbox"], k["bbox"]) < threshold for k in kept):
            kept.append(box)
    return kept


def decode_category(outputs: dict[str, torch.Tensor], category: str, *, threshold: float, top_k: int = 256,
                    nms_iou: float = 0.5, box_encoding: str = "linear") -> list[dict]:
    """Boxes of one category in letterboxed pixels (batch item 0); vehicles carry ``motorcycle`` (probability).
    ``box_encoding`` must be the one the weights were trained with ("linear" here only because that was the encoding
    before Direction B: callers that decode a saved state resolve it from its record, see the module docstring)."""
    check_encoding(box_encoding)
    head, stride, obj, cw, ch, ox, oy = LAYOUT[category]
    tensor = outputs[head][0].float().cpu()
    heat = torch.sigmoid(tensor[obj])
    found = []
    for row, col, score in peaks(heat, threshold, top_k):
        cx, cy = (col + float(tensor[ox, row, col])) * stride, (row + float(tensor[oy, row, col])) * stride
        bw = decode_size(float(tensor[cw, row, col]), stride, box_encoding)
        bh = decode_size(float(tensor[ch, row, col]), stride, box_encoding)
        box = {"bbox": [cx - bw / 2, cy - bh / 2, cx + bw / 2, cy + bh / 2], "score": score, "cell": [row, col]}
        if category == "vehicle":
            box["motorcycle"] = float(torch.sigmoid(tensor[1, row, col]))
        found.append(box)
    return nms(found, nms_iou)


def to_source(box: Sequence[float], geometry: Sequence[int], width: int, height: int) -> list[float]:
    """Letterboxed pixels -> source pixels, clipped to the image."""
    resized_w, resized_h, left, top = geometry
    sx, sy = resized_w / width, resized_h / height
    x1, y1 = (box[0] - left) / sx, (box[1] - top) / sy
    x2, y2 = (box[2] - left) / sx, (box[3] - top) / sy
    return [max(0.0, x1), max(0.0, y1), min(width - 1.0, x2), min(height - 1.0, y2)]
