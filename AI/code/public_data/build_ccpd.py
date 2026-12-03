"""Build plate_roi128x192 and ocr_line32x160 public records from CCPD (MIT licence; https://github.com/detectRecog/CCPD).

Labels live in the file names: area-tilt-bbox(x1&y1_x2&y2)-vertices(x&y x4)-characters-brightness-blur.jpg. The four
vertices start at the right-bottom vertex and run BR, BL, TL, TR; records store them in the SEMANTIC order TL, TR, BR,
BL (``corner_order: semantic``), which deviates from the project's 'topmost vertex first' rule on purpose: on nearly
horizontal plates the topmost vertex flips between TL and TR on one pixel of label noise, which makes the corner
targets ambiguous. A quad whose semantic order disagrees with ``encoders.semantic_quad`` (a plate turned beyond
atan(width/height), about 72 degrees for CCPD-Green's 3:1 plates) or that is not a convex clockwise quad is skipped and
counted.

Leakage groups are plate identities: the full character-index field of the name (province included, also for images
whose text is unusable for OCR); roles are assigned per group by hash (80/10/10), not by the publisher's folders, whose
tilt distributions differ (T7). Byte-identical images are kept once (first by folder then name).

CCPD has no vehicle box, so the vehicle ROI is SYNTHESISED around the plate (deterministic per file: width 2.0-5.0
plate widths at the 3:2 ROI aspect, plate centre at 20-80 % of the width and 35-85 % of the height, clipped to the
image); every record declares ``roi_source: synthesised_context_around_plate``. CCPD-Green plates are large (median
304 px of 720), so the clip dominates: 78 % of the requested ROIs are wider than the image, only 23 % keep 3:2, the
plate spans 27-64 % of the ROI width (p5-p95) and sits near its centre. After the 192x128 letterbox the plate still
spans 20-50 % of the canvas width, because the scale is set by the ROI height. Background outside the plate box inside
that ROI is used as negative because CCPD has one annotated plate per image: a BUILDER assumption
(``negative_policy: builder_assumed_exhaustive``), not a publisher statement.

OCR records crop the left 13.5 % of the rectified plate (the province glyph, outside the 35-symbol alphabet and absent
from the target text; boundary measured on the column edge profile of 289 rectified train plates).

    .venv/bin/python -B -m software.public_data.build_ccpd --source <dir with train/val/test> --name ccpd_green --out <dir>
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
from pathlib import Path

from PIL import Image

from .build_common import DATASETS_ROOT, role_by_hash, stable_unit, write_built
from .dataset import RECORD_SCHEMA
from .encoders import semantic_quad

FOLDERS = ("train", "val", "test")
# Character lists of the CCPD README (province, then alphabet, then the alphanumeric list; "O" = no character).
PROVINCES = 34
ALPHABETS = ["A", "B", "C", "D", "E", "F", "G", "H", "J", "K", "L", "M", "N", "P", "Q", "R", "S", "T", "U", "V", "W",
             "X", "Y", "Z", "O"]
ADS = ALPHABETS[:-1] + ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "O"]
OCR_CROP_LEFT_FRACTION = 0.135
POLICY = {"plate": "publisher vertices in semantic TL,TR,BR,BL order (deviation from topmost-first, declared); ROI "
                   "synthesised around the plate; one plate per image -> background outside the plate box is negative "
                   "(builder assumption); readability unsupervised",
          "ocr": "perspective-rectified plate without the province glyph (left 13.5 %); text = publisher indices "
                 "without the province character; plates with W or a missing character are not OCR records",
          "groups": "plate identity (full character-index field), roles by hash 80/10/10"}
DATASET = {"licence": "MIT", "source": "https://github.com/detectRecog/CCPD"}


def plate_text(name: str) -> str | None:
    """Characters after the (Chinese) province: None when a character is missing ("O") or outside the OCR alphabet (W)."""
    indices = [int(v) for v in Path(name).stem.split("-")[4].split("_")]
    if not indices or indices[0] >= PROVINCES:
        return None
    try:
        chars = [ALPHABETS[indices[1]]] + [ADS[i] for i in indices[2:]]
    except IndexError:
        return None
    text = "".join(chars)
    return None if ("O" in chars or "W" in text) else text


def plate_identity(name: str) -> str:
    return Path(name).stem.split("-")[4]


def parse_name(name: str) -> tuple[list[int], list[list[int]]]:
    fields = Path(name).stem.split("-")
    if len(fields) != 7:
        raise ValueError("Not a CCPD annotated file name")
    (x1, y1), (x2, y2) = ([int(v) for v in point.split("&")] for point in fields[2].split("_"))
    vertices = [[int(v) for v in point.split("&")] for point in fields[3].split("_")]
    if len(vertices) != 4:
        raise ValueError("Four vertices required")
    return [x1, y1, x2, y2], vertices


def semantic_corners(vertices: list[list[int]]) -> list[list[int]]:
    """CCPD vertices (BR, BL, TL, TR) -> TL, TR, BR, BL."""
    br, bl, tl, tr = vertices
    return [tl, tr, br, bl]


def convex_clockwise(corners: list[list[int]]) -> bool:
    return len({tuple(p) for p in corners}) == 4 and all(
        (corners[(i + 1) % 4][0] - corners[i][0]) * (corners[(i + 2) % 4][1] - corners[(i + 1) % 4][1])
        - (corners[(i + 1) % 4][1] - corners[i][1]) * (corners[(i + 2) % 4][0] - corners[(i + 1) % 4][0]) > 0
        for i in range(4))


def synthesise_roi(key: str, box: list[int], width: int, height: int) -> list[int]:
    px1, py1, px2, py2 = box
    pw, ph = px2 - px1, py2 - py1
    u = [stable_unit(f"{key}|{i}") for i in range(3)]
    roi_w = max(pw * (2.0 + 3.0 * u[0]), ph * 2.5 * 1.5)
    roi_h = roi_w * 128 / 192
    cx, cy = (px1 + px2) / 2, (py1 + py2) / 2
    x1 = cx - roi_w * (0.20 + 0.60 * u[1])
    y1 = cy - roi_h * (0.35 + 0.50 * u[2])
    x1 = min(max(0.0, x1), max(0.0, width - roi_w))
    y1 = min(max(0.0, y1), max(0.0, height - roi_h))
    roi = [int(x1), int(y1), int(min(width, x1 + roi_w)), int(min(height, y1 + roi_h))]
    return [min(roi[0], px1), min(roi[1], py1), max(roi[2], px2), max(roi[3], py2)]   # the plate always stays inside


def collect(source: Path, name: str, folders: tuple[str, ...] = FOLDERS, caps: dict[str, int] | None = None,
            crop_left_fraction: float = OCR_CROP_LEFT_FRACTION,
            min_ocr_aspect: float | None = None) -> tuple[list[dict], dict[str, str], dict[str, int]]:
    """Records of the given publisher folders (CCPD2020: train/val/test; CCPD2019: ccpd_base, ccpd_tilt, ...);
    ``caps`` keeps at most that many images of a folder, chosen by a stable hash of the file name. ``min_ocr_aspect``
    (width / height of the rectified quad) drops OCR records of extreme views: CCPD2019's tilt/rotate folders hold quads
    that rectify taller than wide, which the OCR encoder refuses (two training runs stopped on such quads on 02/11)."""
    if not (math.isfinite(crop_left_fraction) and 0.0 <= crop_left_fraction < 0.5):
        raise ValueError("crop_left_fraction must be within [0, 0.5) (the OCR encoder's range)")
    if min_ocr_aspect is not None and not (math.isfinite(min_ocr_aspect) and min_ocr_aspect > 0):
        raise ValueError("min_ocr_aspect must be a positive number")
    records, groups = [], {}
    skipped = {"name": 0, "mode": 0, "geometry": 0, "quad_not_convex": 0, "semantic_order_mismatch": 0, "ocr_text": 0,
               "duplicate_image_dropped": 0}
    seen: set[str] = set()
    for folder in folders:
        paths = sorted((source / folder).glob("*.jpg"))
        if caps and folder in caps and len(paths) > caps[folder]:
            paths = sorted(sorted(paths, key=lambda p: stable_unit(f"cap|{p.name}"))[:caps[folder]])
            skipped["capped_" + folder] = len(list((source / folder).glob("*.jpg"))) - caps[folder]
        for path in paths:
            raw = path.read_bytes()
            digest = hashlib.sha256(raw).hexdigest()
            if digest in seen:
                skipped["duplicate_image_dropped"] += 1
                continue
            seen.add(digest)
            try:
                box, vertices = parse_name(path.name)
            except ValueError:
                skipped["name"] += 1
                continue
            with Image.open(path) as image:
                width, height, mode = image.width, image.height, image.mode
            if mode != "RGB":
                skipped["mode"] += 1
                continue
            corners = semantic_corners(vertices)
            if not convex_clockwise(corners):
                skipped["quad_not_convex"] += 1
                continue
            if semantic_quad(corners) != [list(map(float, p)) for p in corners]:
                skipped["semantic_order_mismatch"] += 1
                continue
            xs, ys = [p[0] for p in corners], [p[1] for p in corners]
            plate = [max(0, min(box[0], min(xs))), max(0, min(box[1], min(ys))),
                     min(width, max(box[2], max(xs))), min(height, max(box[3], max(ys)))]
            if plate[2] - plate[0] < 8 or plate[3] - plate[1] < 4 or min(xs) < 0 or min(ys) < 0 \
                    or max(xs) > width or max(ys) > height:
                skipped["geometry"] += 1
                continue
            roi = synthesise_roi(path.name, plate, width, height)
            group = f"{name}:plate:{plate_identity(path.name)}"
            role = groups.setdefault(group, role_by_hash(group))
            image = {"path": str(path.relative_to(DATASETS_ROOT)), "sha256": digest, "bytes": len(raw),
                     "width": width, "height": height}
            records.append({
                "schema": RECORD_SCHEMA, "sample_id": f"{name}:{folder}/{path.name}", "group_id": group, "split": role,
                "graph_id": "plate_roi128x192", "dataset": name, "licence": "MIT", "image": image,
                "annotation": {"roi": roi, "plate_bbox": plate, "corners": corners, "corner_order": "semantic",
                               "exhaustive": True, "negative_policy": "builder_assumed_exhaustive",
                               "roi_source": "synthesised_context_around_plate", "corner_source": "publisher_vertices",
                               "publisher_folder": folder}})
            text = plate_text(path.name)
            if text is None:
                skipped["ocr_text"] += 1
                continue
            if min_ocr_aspect is not None:
                tl, tr, br, bl = corners
                side = lambda a, b: ((a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2) ** 0.5   # noqa: E731
                if max(side(tl, tr), side(bl, br)) < min_ocr_aspect * max(side(tl, bl), side(tr, br)):
                    skipped["ocr_plate_not_wide"] = skipped.get("ocr_plate_not_wide", 0) + 1
                    continue
            records.append({
                "schema": RECORD_SCHEMA, "sample_id": f"{name}:{folder}/{path.name}#ocr", "group_id": group, "split": role,
                "graph_id": "ocr_line32x160", "dataset": name, "licence": "MIT", "image": image,
                "annotation": {"corners": corners, "corner_order": "semantic", "text": text, "layout": "one_line",
                               "crop_left_fraction": crop_left_fraction,
                               "text_source": "publisher_indices_without_province_character",
                               "crop": "perspective_rectified_plate_without_province_glyph",
                               "publisher_folder": folder}})
    return records, groups, skipped


def build(source: Path, name: str, out: Path) -> dict:
    records, groups, skipped = collect(source, name)
    report = write_built(out, records, groups, policy=POLICY, datasets=[{"name": name, **DATASET}])
    report["skipped"] = skipped
    return report


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--name", default="ccpd_green")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(build(args.source, args.name, args.out), indent=1, sort_keys=True))


if __name__ == "__main__":
    main()
