"""Task encoders for public records, with the dense-channel semantics of ``software.ml.scnn_dataset``.

Coarse and plate follow ``_coarse`` / ``_plate`` channel by channel (see the table in
``software/training/losses.py``); helmet reuses ``_crop_p0`` unchanged. Differences, declared in every record:
background negatives come from the coverage each record declares (a builder assumption about the publisher's labels,
see each builder) instead of a reviewed-background binding; a cell collision keeps the larger object
(``collision_keep_larger``) instead of holding the sample; public plate records may store their corners in the semantic
TL, TR, BR, BL order (``corner_order="semantic"``) instead of 'topmost vertex first'; optional negative subsampling on
the train role (``negative_subsample:<ratio>,min=<floor>``); targets are computed in float64 then stored as float32 (the project
computes exact fractions; the difference is below 1e-6 stride units).
"""
from __future__ import annotations

from collections import Counter
import io
from typing import Any, Mapping, Sequence

import numpy as np
from PIL import Image
import torch

from software.ml.losses import ClassTarget, DenseTarget, Supervision
from software.ml.scnn_dataset import _crop_p0, _fit

from .coarse_box_b import BOX_ENCODINGS, encode_size
from .render import letterbox_geometry, render_coarse

KNOWN_NON_MOTORCYCLE = {"car", "bus", "truck", "bicycle", "other"}
VEHICLE_SUBTYPES = KNOWN_NON_MOTORCYCLE | {"motorcycle", "unknown"}
MIN_BOX_PX = 2.0          # letterboxed pixels: smaller boxes block negatives but are not supervised as positives
HELMET_CLASSES = {"helmet": 0, "no_helmet": 1, "unverifiable": 2}
# Coverage values a record may declare per category; only the first two authorise background negatives.
COVERAGE_VALUES = ("exhaustive", "outside_vehicle_context", "partial", "partial_motorcycles_only", "none")
COARSE_GRIDS = {"vehicle": ("vehicle_head", 8, 48, 80), "rider": ("rider_head", 4, 96, 160),
                "head": ("rider_head", 4, 96, 160)}


class EncodeError(ValueError):
    """A record cannot become supervision (bad geometry, unsupported mode)."""


def decode_rgb(raw: bytes) -> tuple[np.ndarray, int | None]:
    """Decode RGB or L (repeated to RGB) without colour conversion or EXIF rotation, like the project loader."""
    with Image.open(io.BytesIO(raw)) as image:
        if image.mode not in {"RGB", "L"}:
            raise EncodeError(f"Unsupported image mode {image.mode}")
        orientation = image.getexif().get(274)
        image.load()
        pixels = np.asarray(image, dtype=np.uint8).copy()
        mode = image.mode
    if mode == "L":
        pixels = np.repeat(pixels[:, :, None], 3, axis=2)
    return pixels, orientation


def _area(box: Sequence[float]) -> float:
    return max(0.0, box[2] - box[0]) * max(0.0, box[3] - box[1])


def encode_coarse(pixels: np.ndarray, entities: Sequence[Mapping[str, Any]], coverage: Mapping[str, str],
                  ignore_regions: Sequence[Sequence[float]] = ()) -> tuple[torch.Tensor, torch.Tensor, dict, Supervision]:
    """Letterbox one frame and build the vehicle/rider/head dense targets (see ``coarse_targets``)."""
    chw, valid_px, _ = render_coarse(pixels)
    height, width = pixels.shape[:2]
    geometry, supervision = coarse_targets(width, height, entities, coverage, ignore_regions)
    return (torch.from_numpy(chw.astype(np.float32) / np.float32(128)), torch.from_numpy(valid_px), geometry, supervision)


def _subsample(negative: np.ndarray, positives: int, ratio: float | None, minimum: int,
               rng: np.random.Generator | None) -> np.ndarray:
    """Keep at most max(minimum, ratio * positives) negative cells (all positives are always kept)."""
    if ratio is None or rng is None:
        return negative
    cells = np.flatnonzero(negative)
    keep = int(max(minimum, round(ratio * positives)))
    if cells.size <= keep:
        return negative
    chosen = np.zeros(negative.size, dtype=bool)
    chosen[rng.choice(cells, size=keep, replace=False)] = True
    return chosen.reshape(negative.shape)


def coarse_targets(width: int, height: int, entities: Sequence[Mapping[str, Any]], coverage: Mapping[str, str],
                   ignore_regions: Sequence[Sequence[float]] = (), *, negative_ratio: float | None = None,
                   min_negatives: int = 64, rng: np.random.Generator | None = None, positive_cells: str = "centre",
                   central_fraction: float = 0.4, central_radius: int | None = None,
                   max_box_px: Mapping[str, float] | None = None, mirror: bool = False,
                   box_encoding: str = "linear") -> tuple[dict, Supervision]:
    """Vehicle/rider/head dense targets of one frame on the 640x384 letterbox.

    ``entities``: dicts with ``category`` (vehicle/rider/head), ``bbox`` [x1, y1, x2, y2] in source pixels, ``subtype``
    for vehicles and optional ``ignore``. ``coverage[category] == "exhaustive"`` authorises background negatives on
    that category's objectness channel. ``"outside_vehicle_context"`` (riders on vehicle-exhaustive images) authorises
    negatives only on cells clear of every vehicle box widened by 25 % of its width on each side, 100 % of its height
    upwards and 10 % downwards: a rider always rides a boxed vehicle, so no rider can be out there. Any other value
    leaves background unsupervised. A negative cell must also be clear of every box of every category and of the
    ignore regions, like the project's ``_coarse``.

    ``positive_cells="centre"`` is the project rule (objectness and box at the centre cell only). ``"central"`` (public
    round) also makes positive, with the same box, every cell whose centre lies in the box shrunk to
    ``central_fraction`` of its width and height around its centre (offsets relative to each cell), so a peak decoder
    never reads an untrained cell next to the centre; a central cell claimed by two objects goes to the smaller one,
    and centre cells are never overwritten. ``central_radius`` caps the central cells to that many cells around the
    centre cell (1 = at most 3x3), so a large object does not outweigh a small one in the losses. ``max_box_px``
    (letterboxed long side per category) turns larger objects into ignored boxes: they block negatives but are not
    positives (beyond the receptive field of the heads). ``mirror=True`` gives the targets of the horizontally flipped
    letterbox canvas (the caller flips the rendered canvas and its valid mask): boxes are mirrored in the source frame
    and the image sits at the mirrored left padding. ``box_encoding="log"`` (Direction B, ``coarse_box_b``) writes the
    size channels as ln(side / stride) instead of side / stride; centre offsets and every other channel are unchanged.
    """
    if positive_cells not in ("centre", "central"):
        raise EncodeError(f"Unknown positive_cells {positive_cells!r}")
    if box_encoding not in BOX_ENCODINGS:
        raise EncodeError(f"Unknown box_encoding {box_encoding!r}")
    resized_w, resized_h, left, top = letterbox_geometry(width, height)
    if mirror:
        left = 640 - left - resized_w
        entities = [dict(e, bbox=[width - e["bbox"][2], e["bbox"][1], width - e["bbox"][0], e["bbox"][3]]) for e in entities]
        ignore_regions = [[width - r[2], r[1], width - r[0], r[3]] for r in ignore_regions]
    sx, sy = resized_w / width, resized_h / height
    values = {"vehicle_head": np.zeros((8, 48, 80), np.float32), "rider_head": np.zeros((13, 96, 160), np.float32)}
    masks = {key: np.zeros(value.shape, dtype=bool) for key, value in values.items()}
    occupied = {cat: np.zeros((gh, gw), dtype=bool) for cat, (_, _, gh, gw) in COARSE_GRIDS.items()}
    used: dict[str, set] = {cat: set() for cat in COARSE_GRIDS}
    counts: Counter = Counter()

    def letterboxed(box: Sequence[float]) -> tuple[float, float, float, float]:
        return left + box[0] * sx, top + box[1] * sy, left + box[2] * sx, top + box[3] * sy

    def block(cat: str, box: tuple[float, float, float, float]) -> None:
        _, stride, gh, gw = COARSE_GRIDS[cat]
        c0, c1 = max(0, int(np.floor(box[0] / stride))), min(gw - 1, int(np.floor(box[2] / stride)))
        r0, r1 = max(0, int(np.floor(box[1] / stride))), min(gh - 1, int(np.floor(box[3] / stride)))
        if c0 <= c1 and r0 <= r1:
            occupied[cat][r0:r1 + 1, c0:c1 + 1] = True

    # Like the project's _coarse, a negative cell must be free of EVERY box of every category and of ignore regions.
    for region in ignore_regions:
        box = letterboxed(region)
        for cat in COARSE_GRIDS:
            block(cat, box)
    for entity in entities:
        if entity["category"] not in COARSE_GRIDS:
            raise EncodeError(f"Unknown coarse category {entity['category']!r}")
        box = letterboxed(entity["bbox"])
        for cat in COARSE_GRIDS:
            block(cat, box)
    def write(cat: str, entity: Mapping[str, Any], box: tuple[float, float, float, float], row: int, col: int) -> None:
        head, stride = COARSE_GRIDS[cat][:2]
        x1, y1, x2, y2 = box
        cx, cy = (x1 + x2) / 2.0, (y1 + y2) / 2.0
        target, mask = values[head], masks[head]
        if cat == "vehicle":
            subtype = entity.get("subtype", "unknown")
            target[0, row, col] = 1.0
            target[2, row, col] = encode_size(x2 - x1, 8, box_encoding)
            target[3, row, col] = encode_size(y2 - y1, 8, box_encoding)
            target[4, row, col] = cx / 8.0 - col
            target[5, row, col] = cy / 8.0 - row
            mask[[0, 2, 3, 4, 5], row, col] = True
            if subtype == "motorcycle":
                target[1, row, col], mask[1, row, col] = 1.0, True
            elif subtype in KNOWN_NON_MOTORCYCLE:
                target[1, row, col], mask[1, row, col] = 0.0, True
            else:
                target[1, row, col], mask[1, row, col] = 0.0, False
        else:
            base = 0 if cat == "rider" else 5
            target[base, row, col] = 1.0
            target[base + 1, row, col] = encode_size(x2 - x1, 4, box_encoding)
            target[base + 2, row, col] = encode_size(y2 - y1, 4, box_encoding)
            target[base + 3, row, col] = cx / 4.0 - col
            target[base + 4, row, col] = cy / 4.0 - row
            mask[base:base + 5, row, col] = True

    placed = []
    for entity in sorted(entities, key=lambda e: -_area(e["bbox"])):
        cat = entity["category"]
        head, stride, gh, gw = COARSE_GRIDS[cat]
        x1, y1, x2, y2 = box = letterboxed(entity["bbox"])
        if entity.get("ignore") or x2 - x1 < MIN_BOX_PX or y2 - y1 < MIN_BOX_PX:
            counts[cat + "_ignored"] += 1
            continue
        if max_box_px and max(x2 - x1, y2 - y1) > max_box_px.get(cat, float("inf")):
            counts[cat + "_too_large_ignored"] += 1
            continue
        if cat == "vehicle" and entity.get("subtype", "unknown") not in VEHICLE_SUBTYPES:
            raise EncodeError(f"Unknown vehicle subtype {entity.get('subtype')!r}")
        cx, cy = (x1 + x2) / 2.0, (y1 + y2) / 2.0
        col, row = int(cx // stride), int(cy // stride)
        if not (0 <= col < gw and 0 <= row < gh):
            counts[cat + "_outside"] += 1
            continue
        if (row, col) in used[cat]:
            counts[cat + "_collision_kept_larger"] += 1
            continue
        used[cat].add((row, col))
        write(cat, entity, box, row, col)
        placed.append((cat, entity, box))
        counts[cat] += 1
    if positive_cells == "central":
        for cat, entity, box in placed:                       # larger first: a smaller object overwrites later
            head, stride, gh, gw = COARSE_GRIDS[cat]
            x1, y1, x2, y2 = box
            cx, cy = (x1 + x2) / 2.0, (y1 + y2) / 2.0
            hw, hh = central_fraction * (x2 - x1) / 2.0, central_fraction * (y2 - y1) / 2.0
            c0, c1 = max(0, int(np.ceil((cx - hw) / stride - 0.5))), min(gw - 1, int(np.floor((cx + hw) / stride - 0.5)))
            r0, r1 = max(0, int(np.ceil((cy - hh) / stride - 0.5))), min(gh - 1, int(np.floor((cy + hh) / stride - 0.5)))
            if central_radius is not None:
                col, row = int(cx // stride), int(cy // stride)
                c0, c1 = max(c0, col - central_radius), min(c1, col + central_radius)
                r0, r1 = max(r0, row - central_radius), min(r1, row + central_radius)
            for r in range(r0, r1 + 1):
                for c in range(c0, c1 + 1):
                    if (r, c) not in used[cat]:
                        write(cat, entity, box, r, c)
                        counts[cat + "_central_cells"] += 1
    for cat, channel in (("vehicle", 0), ("rider", 0), ("head", 5)):
        policy = coverage.get(cat, "none")
        if policy not in COVERAGE_VALUES:
            raise EncodeError(f"Unknown coverage {policy!r} for {cat}")
        if policy not in ("exhaustive", "outside_vehicle_context"):
            continue
        head, stride, gh, gw = COARSE_GRIDS[cat]
        cols, rows = np.arange(gw), np.arange(gh)
        inside = (((rows * stride >= top) & ((rows + 1) * stride <= top + resized_h))[:, None]
                  & ((cols * stride >= left) & ((cols + 1) * stride <= left + resized_w))[None, :])
        negative = inside & ~occupied[cat] & ~masks[head][channel]
        if policy == "outside_vehicle_context":
            if coverage.get("vehicle") != "exhaustive":
                raise EncodeError("outside_vehicle_context needs vehicle coverage 'exhaustive'")
            context = np.zeros((gh, gw), dtype=bool)
            for entity in entities:
                if entity["category"] != "vehicle":
                    continue
                x1, y1, x2, y2 = letterboxed(entity["bbox"])
                w, h = x2 - x1, y2 - y1
                c0, c1 = max(0, int(np.floor((x1 - 0.25 * w) / stride))), min(gw - 1, int(np.floor((x2 + 0.25 * w) / stride)))
                r0, r1 = max(0, int(np.floor((y1 - 1.0 * h) / stride))), min(gh - 1, int(np.floor((y2 + 0.1 * h) / stride)))
                if c0 <= c1 and r0 <= r1:
                    context[r0:r1 + 1, c0:c1 + 1] = True
            negative &= ~context
        # exact positive cells of this channel (a central cell rewritten by a smaller object counts once)
        positives = int((masks[head][channel] & (values[head][channel] >= 0.5)).sum())
        negative = _subsample(negative, positives, negative_ratio, min_negatives, rng)
        values[head][channel][negative] = 0.0
        masks[head][channel][negative] = True
        counts[cat + "_negative_cells"] += int(negative.sum())
    supervision = Supervision(dense={key: DenseTarget(torch.from_numpy(values[key])[None], torch.from_numpy(masks[key])[None])
                                     for key in values})
    geometry = {"profile": "PUBLIC_COARSE_LETTERBOX_V1", "source_wh": [width, height], "resized_wh": [resized_w, resized_h],
                "pad_left_top": [left, top],
                "target_policy": "coverage_declared_per_record+collision_keep_larger"
                                 + ("+central_positives:%g" % central_fraction if positive_cells == "central" else "")
                                 + ("+central_radius:%d" % central_radius if positive_cells == "central" and central_radius is not None else "")
                                 + ("+max_box_px:" + ",".join(f"{k}={v:g}" for k, v in sorted(max_box_px.items())) if max_box_px else "")
                                 + ("+negative_subsample:%g,min=%d" % (negative_ratio, min_negatives)
                                    if negative_ratio is not None else "")
                                 + ("+box_size_log" if box_encoding == "log" else ""),
                "coverage": dict(coverage), "counts": dict(counts), "mirrored": bool(mirror), "temporal_qualified": False}
    return geometry, supervision


def semantic_quad(corners: Sequence[Sequence[float]]) -> list[list[float]]:
    """Rotate a clockwise quad so that it starts at the plate's geometric top-left corner.

    In a clockwise ring with image y pointing down the top edge TL->TR is the edge with the largest positive x extent,
    so the corner that starts it is TL. This is stable for near-horizontal plates, where 'topmost vertex first' flips
    between TL and TR on one pixel of label noise.
    """
    ring = [list(map(float, p)) for p in corners]
    start = max(range(4), key=lambda i: ring[(i + 1) % 4][0] - ring[i][0])
    return ring[start:] + ring[:start]


def encode_plate(pixels: np.ndarray, roi: Sequence[int], plate_bbox: Sequence[float], corners: Sequence[Sequence[float]],
                 exhaustive: bool = True, *, negative_ratio: float | None = None, min_negatives: int = 16,
                 rng: np.random.Generator | None = None, corner_order: str = "topmost_first",
                 regression_cells: str = "centre") -> tuple[torch.Tensor, torch.Tensor, dict, Supervision]:
    """Vehicle-ROI letterbox to 192x128 (nearest, as ``_plate``) with plate objectness and the four ordered corners.

    ``corner_order="topmost_first"`` is the project's rule (start at the topmost(-left) point, clockwise);
    ``"semantic"`` (public round) requires the geometric TL, TR, BR, BL order of ``semantic_quad``.
    """
    height, width = pixels.shape[:2]
    x1, y1, x2, y2 = (int(v) for v in roi)
    if not (0 <= x1 < x2 <= width and 0 <= y1 < y2 <= height):
        raise EncodeError("ROI outside the image")
    px1, py1, px2, py2 = plate_bbox
    if not (x1 <= px1 < px2 <= x2 and y1 <= py1 < py2 <= y2):
        raise EncodeError("Plate box not inside the ROI")
    if len(corners) != 4:
        raise EncodeError("Four corners required")
    if corner_order == "topmost_first":
        if min(range(4), key=lambda i: (corners[i][1], corners[i][0])) != 0:
            raise EncodeError("Corners must start at the topmost-left point")
    elif corner_order == "semantic":
        if semantic_quad(corners) != [list(map(float, p)) for p in corners]:
            raise EncodeError("Corners must start at the geometric top-left corner")
    else:
        raise EncodeError(f"Unknown corner order {corner_order!r}")
    for i in range(4):
        a, b, c = corners[i], corners[(i + 1) % 4], corners[(i + 2) % 4]
        if (b[0] - a[0]) * (c[1] - b[1]) - (b[1] - a[1]) * (c[0] - b[0]) <= 0:
            raise EncodeError("Corners must be a clockwise convex quad")
    cw, ch = x2 - x1, y2 - y1
    resized_w, resized_h, left, top = _fit(cw, ch, (192, 128))

    def edge(x: float, y: float) -> tuple[float, float]:
        return left + (x - x1) * resized_w / cw, top + (y - y1) * resized_h / ch

    values = np.zeros((10, 16, 24), np.float32)
    valid = np.zeros((10, 16, 24), dtype=bool)
    cx, cy = edge((px1 + px2) / 2.0, (py1 + py2) / 2.0)
    col, row = int(cx // 8), int(cy // 8)
    if not (0 <= col < 24 and 0 <= row < 16):
        raise EncodeError("Plate centre outside the output grid")
    values[0, row, col], valid[0, row, col] = 1.0, True
    # Corner offsets at the centre cell (project rule); with regression_cells="inside" (public round) also at every
    # cell whose centre lies inside the plate quad, so the arg-max cell of a decoder reads trained offsets.
    projected = [edge(px, py) for px, py in corners]
    cells = [(row, col)]
    if regression_cells == "inside":
        ring = semantic_quad(projected)
        for r in range(16):
            for c in range(24):
                qx, qy = 8 * c + 4, 8 * r + 4
                if (r, c) != (row, col) and all(
                        (ring[(k + 1) % 4][0] - ring[k][0]) * (qy - ring[k][1])
                        - (ring[(k + 1) % 4][1] - ring[k][1]) * (qx - ring[k][0]) >= 0 for k in range(4)):
                    cells.append((r, c))
    elif regression_cells != "centre":
        raise EncodeError(f"Unknown regression_cells {regression_cells!r}")
    for r, c in cells:
        for index, (ex, ey) in enumerate(projected):
            values[1 + index * 2, r, c] = (ex - (8 * c + 4)) / 8.0
            values[2 + index * 2, r, c] = (ey - (8 * r + 4)) / 8.0
        valid[1:9, r, c] = True
    negatives = 0
    if exhaustive:
        ex1, ey1 = edge(px1, py1)
        ex2, ey2 = edge(px2, py2)
        cols, rows = np.arange(24), np.arange(16)
        inside = (((rows * 8 >= top) & ((rows + 1) * 8 <= top + resized_h))[:, None]
                  & ((cols * 8 >= left) & ((cols + 1) * 8 <= left + resized_w))[None, :])
        apart = ((((cols + 1) * 8 < ex1) | (cols * 8 > ex2))[None, :]
                 | (((rows + 1) * 8 < ey1) | (rows * 8 > ey2))[:, None])
        negative = _subsample(inside & apart & ~valid[0], 1, negative_ratio, min_negatives, rng)
        values[0][negative], valid[0][negative] = 0.0, True
        negatives = int(negative.sum())
    crop = pixels[y1:y2, x1:x2]
    xs = ((2 * np.arange(resized_w, dtype=np.int64) + 1) * cw) // (2 * resized_w)
    ys = ((2 * np.arange(resized_h, dtype=np.int64) + 1) * ch) // (2 * resized_h)
    canvas = np.full((128, 192, 3), 128, dtype=np.uint8)
    canvas[top:top + resized_h, left:left + resized_w] = crop[ys[:, None], xs[None, :]]
    image = torch.from_numpy(np.ascontiguousarray(((canvas.astype(np.float32) - np.float32(128)) / np.float32(128)).transpose(2, 0, 1)))
    pixels_valid = torch.zeros((128, 192), dtype=torch.bool)
    pixels_valid[top:top + resized_h, left:left + resized_w] = True
    geometry = {"profile": "PUBLIC_PLATE_ROI_V1", "roi": [x1, y1, x2, y2], "resized_wh": [resized_w, resized_h],
                "pad_left_top": [left, top], "negative_cells": negatives, "corner_order": corner_order,
                "corner_regression_cells": regression_cells, "n_regression_cells": len(cells),
                "target_policy": ("builder_assumed_exhaustive" if exhaustive else "positive_only")
                                 + ("+negative_subsample:%g,min=%d" % (negative_ratio, min_negatives)
                                    if negative_ratio is not None else "")}
    supervision = Supervision(dense={"corners": DenseTarget(torch.from_numpy(values)[None], torch.from_numpy(valid)[None])})
    return image, pixels_valid, geometry, supervision


def rectify_quad(pixels: np.ndarray, corners: Sequence[Sequence[float]]) -> np.ndarray:
    """Perspective-rectify a clockwise quad to an upright RGB crop of its natural size.

    The ring is first rotated to start at the geometric top-left corner (``semantic_quad``), whatever corner the caller
    put first, so a quad stored 'topmost vertex first' never yields a 90-degree turned crop.
    """
    tl, tr, br, bl = (np.asarray(p, dtype=np.float64) for p in semantic_quad(corners))
    out_w = int(round(max(np.linalg.norm(tr - tl), np.linalg.norm(br - bl))))
    out_h = int(round(max(np.linalg.norm(bl - tl), np.linalg.norm(br - tr))))
    if out_w < 8 or out_h < 4:
        raise EncodeError("Plate quad too small to rectify")
    destination = [(0, 0), (out_w, 0), (out_w, out_h), (0, out_h)]
    source = [tl, tr, br, bl]
    matrix, vector = [], []
    for (x, y), (u, v) in zip(destination, source):
        matrix += [[x, y, 1, 0, 0, 0, -u * x, -u * y], [0, 0, 0, x, y, 1, -v * x, -v * y]]
        vector += [u, v]
    coefficients = np.linalg.solve(np.asarray(matrix, dtype=np.float64), np.asarray(vector, dtype=np.float64))
    warped = Image.fromarray(pixels).transform((out_w, out_h), Image.PERSPECTIVE, tuple(coefficients), Image.BILINEAR)
    return np.asarray(warped, dtype=np.uint8)


def encode_ocr_quad(pixels: np.ndarray, corners: Sequence[Sequence[float]], text: str, *, crop_left_fraction: float = 0.0
                    ) -> tuple[torch.Tensor, torch.Tensor, dict, Supervision]:
    """Rectified one-line plate crop through the project's P0 OCR preprocessing, with a CTC target.

    ``crop_left_fraction`` removes the left part of the rectified plate (CCPD: the province glyph, which is outside the
    35-symbol alphabet and absent from the target text).
    """
    from software.ml.losses import CTCTarget, OCR_ALPHABET
    from software.ml.preprocess import preprocess_crop
    if not text or any(c not in OCR_ALPHABET for c in text):
        raise EncodeError("OCR text outside the frozen 35-symbol alphabet")
    if len(text) + sum(a == b for a, b in zip(text, text[1:])) > 40:
        raise EncodeError("CTC alignment impossible")
    if not 0.0 <= crop_left_fraction < 0.5:
        raise EncodeError("crop_left_fraction outside [0, 0.5)")
    crop = rectify_quad(pixels, corners)
    if crop.shape[1] < crop.shape[0]:
        raise EncodeError("Rectified plate is taller than wide")
    crop = np.ascontiguousarray(crop[:, int(round(crop.shape[1] * crop_left_fraction)):])
    buffer = io.BytesIO()
    Image.fromarray(crop).save(buffer, format="PNG")
    result = preprocess_crop(buffer.getvalue(), "ocr_line32x160", expected_wh=(crop.shape[1], crop.shape[0]))
    sequence = torch.tensor([OCR_ALPHABET.index(c) for c in text], dtype=torch.long)
    supervision = Supervision(ctc=CTCTarget((sequence,), torch.tensor([True]), torch.tensor([40], dtype=torch.long)))
    geometry = dict(result.geometry, rectified_wh=[crop.shape[1], crop.shape[0]], profile="PUBLIC_OCR_RECTIFIED_V1")
    return result.tensor_chw, result.valid_hw, geometry, supervision


def encode_helmet(raw: bytes, width: int, height: int, crop_bbox: Sequence[int], label: str
                  ) -> tuple[torch.Tensor, torch.Tensor, dict, Supervision]:
    """P0 head crop through the project's ``_crop_p0`` and a three-class target."""
    if label not in HELMET_CLASSES:
        raise EncodeError(f"Unknown helmet label {label!r}")
    image, valid, geometry = _crop_p0(raw, {"width": width, "height": height}, {"crop_bbox": [int(v) for v in crop_bbox]},
                                      "helmet_roi96")
    supervision = Supervision(classes={"logits": ClassTarget(torch.tensor([HELMET_CLASSES[label]], dtype=torch.long),
                                                             torch.tensor([True]))})
    return image, valid, geometry, supervision
