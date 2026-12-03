"""Build helmet_roi96 public records from the Hugging Face mirror ``alirahman08/motorcycle-detection-dataset``.

Folders used (licence per folder as published in its ``data.yaml``/``README.dataset.txt``):
``helmet/`` (CC BY 4.0; classes helmet, no helmet) and ``helmet_license_plate/`` (MIT; only its ``helmet`` class is a head
box). Boxes are YOLO-normalised on 640x640 Roboflow exports; Roboflow made three augmented versions per source image,
so every version of one source shares a leakage group and groups are assigned to roles by hash (80/10/10), never by
the publisher's folders.

Head-box filter (review T4): in ``helmet/`` many 'helmet' boxes are close-ups or whole persons (median 3.2 % of the image,
90th percentile 35 %), while 'no helmet' boxes are tight heads (97 % within 6 %). A crop is used only when its box
covers at most 6 % of the image and its height/width ratio is at most 2.2 (``head_box_ok``), for both classes, so that
crop size and context do not predict the label.

    .venv/bin/python -B -m software.public_data.build_helmet_hf --out <new built dir>
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path

from PIL import Image

from .build_common import DATASETS_ROOT, role_by_hash, write_built
from .dataset import RECORD_SCHEMA

SOURCE = DATASETS_ROOT / "hf_alirahman08_motorcycle"
FOLDERS = {"helmet": ("hf_alirahman08_helmet", "CC-BY-4.0", {0: "helmet", 1: "no_helmet"}),
           "helmet_license_plate": ("hf_alirahman08_helmet_license_plate", "MIT", {0: "helmet"})}
MIN_SIDE = 8
MAX_AREA_FRACTION = 0.06
MAX_ASPECT_H_OVER_W = 2.2


def head_box_ok(bw: float, bh: float) -> bool:
    """YOLO-normalised width/height of a head box -> plausible single head (see the module docstring)."""
    return bw * bh <= MAX_AREA_FRACTION and bh <= MAX_ASPECT_H_OVER_W * bw


def source_stem(name: str) -> str:
    stem = name.split(".rf.")[0]
    for suffix in ("_jpg", "_jpeg", "_png", "_JPG", "_JPEG", "_PNG"):
        if stem.endswith(suffix):
            stem = stem[: -len(suffix)]
    return stem


def collect() -> tuple[list[dict], dict[str, str], dict[str, int]]:
    records, groups, skipped = [], {}, {"small_box": 0, "bad_line": 0, "no_image": 0, "mode": 0, "not_head_shaped": 0}
    for folder, (dataset, licence, classes) in FOLDERS.items():
        for label_path in sorted((SOURCE / folder).glob("*/labels/*.txt")):
            image_path = None
            for ext in (".jpg", ".jpeg", ".png", ".JPG"):
                candidate = label_path.parent.parent / "images" / (label_path.stem + ext)
                if candidate.exists():
                    image_path = candidate
                    break
            if image_path is None:
                skipped["no_image"] += 1
                continue
            with Image.open(image_path) as image:
                width, height, mode = image.width, image.height, image.mode
            if mode not in ("RGB", "L"):
                skipped["mode"] += 1
                continue
            raw = image_path.read_bytes()
            group = dataset + ":" + source_stem(label_path.stem)
            role = groups.setdefault(group, role_by_hash(group))
            for k, line in enumerate(label_path.read_text().splitlines()):
                parts = line.split()
                if len(parts) != 5:
                    skipped["bad_line"] += 1
                    continue
                cls = int(float(parts[0]))
                if cls not in classes:
                    continue
                cx, cy, bw, bh = (float(v) for v in parts[1:])
                if not head_box_ok(bw, bh):
                    skipped["not_head_shaped"] += 1
                    continue
                x1, y1 = max(0, int(round((cx - bw / 2) * width))), max(0, int(round((cy - bh / 2) * height)))
                x2, y2 = min(width, int(round((cx + bw / 2) * width))), min(height, int(round((cy + bh / 2) * height)))
                if x2 - x1 < MIN_SIDE or y2 - y1 < MIN_SIDE:
                    skipped["small_box"] += 1
                    continue
                records.append({
                    "schema": RECORD_SCHEMA, "sample_id": f"{dataset}:{label_path.parent.parent.name}/{label_path.stem}:{k}",
                    "group_id": group, "split": role, "graph_id": "helmet_roi96", "dataset": dataset, "licence": licence,
                    "image": {"path": str(image_path.relative_to(DATASETS_ROOT)), "sha256": hashlib.sha256(raw).hexdigest(),
                              "bytes": len(raw), "width": width, "height": height},
                    "annotation": {"crop_bbox": [x1, y1, x2, y2], "label": classes[cls],
                                   "source_class_id": cls, "box_format": "yolo_normalised_rounded",
                                   "box_filter": "area<=6%,h/w<=2.2"}})
    return records, groups, skipped


POLICY = {"helmet": "one head box -> one P0 crop; no inferred classes; boxes filtered to head shape (area <= 6 %, "
                    "h/w <= 2.2) for both classes"}
DATASETS = [{"name": name, "licence": lic, "folder": folder,
             "source": "https://huggingface.co/datasets/alirahman08/motorcycle-detection-dataset@1dc75fff4caed4b2f5fec551fa6fc1c0dc88a977"}
            for folder, (name, lic, _) in FOLDERS.items()]


def build(out: Path) -> dict:
    records, groups, skipped = collect()
    report = write_built(out, records, groups, policy=POLICY, datasets=DATASETS)
    report["skipped"] = skipped
    return report


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, required=True)
    print(json.dumps(build(parser.parse_args().out), indent=1, sort_keys=True))


if __name__ == "__main__":
    main()
