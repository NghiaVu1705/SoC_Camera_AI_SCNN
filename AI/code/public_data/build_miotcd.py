r"""Build perception_coarse public records from MIO-TCD localization (CC BY-NC-SA 4.0; tcd.miovision.com, no account).

Fixed traffic cameras (North America), 110,000 labelled training images whose README asks to "localize and label each
vehicle": vehicle coverage is taken as exhaustive (a builder assumption). Classes map to the project's vehicle
subtypes: car, pickup_truck, work_van -> car; articulated_truck, single_unit_truck -> truck; bus -> bus;
motorcycle -> motorcycle; bicycle -> bicycle; non-motorized_vehicle -> other; motorized_vehicle (type unknown because
of occlusion or perspective) -> unknown (no motorcycle-flag supervision). Pedestrians are ignore regions (neither
vehicle positives nor background); riders and heads are not annotated (coverage none). A deterministic subset (stable
hash of the image id) of ``--max-images`` keeps the source from swamping the others. Leakage groups are image ids
(roles by hash); the camera of each image is not published, so neighbouring frames of one camera may sit in different
roles (in-domain numbers on MIO-TCD are optimistic).

    .venv/bin/python -B -m software.public_data.build_miotcd --source <MIO-TCD-Localization dir> --max-images 15000 \
        --out <new built dir>
"""
from __future__ import annotations

import argparse
import csv
from collections import defaultdict
import hashlib
import json
from pathlib import Path

from PIL import Image

from .build_common import DATASETS_ROOT, role_by_hash, stable_unit, write_built
from .dataset import RECORD_SCHEMA

SUBTYPE = {"car": "car", "pickup_truck": "car", "work_van": "car", "articulated_truck": "truck",
           "single_unit_truck": "truck", "bus": "bus", "motorcycle": "motorcycle", "bicycle": "bicycle",
           "non-motorized_vehicle": "other", "motorized_vehicle": "unknown"}
POLICY = {"miotcd": "vehicles exhaustive (README: localize and label each vehicle); pedestrians ignore regions; riders "
                    "and heads not annotated; classes mapped to car/truck/bus/motorcycle/bicycle/other/unknown; image-id "
                    "groups, roles by hash; deterministic subset"}
DATASET = {"name": "miotcd", "licence": "CC-BY-NC-SA-4.0 (non-commercial; README of the archive)",
           "source": "https://tcd.miovision.com/static/dataset/MIO-TCD-Localization.tar"}


def collect(source: Path, max_images: int) -> tuple[list[dict], dict[str, str], dict]:
    boxes: dict[str, list[tuple[str, list[float]]]] = defaultdict(list)
    with open(source / "gt_train.csv") as handle:
        for row in csv.reader(handle):
            image_id, label = row[0], row[1]
            boxes[image_id].append((label, [float(v) for v in row[2:6]]))
    chosen = sorted(boxes, key=lambda i: stable_unit(f"miotcd|{i}"))[:max_images]
    records, groups, skipped, seen = [], {}, defaultdict(int), set()
    for image_id in sorted(chosen):
        path = source / "train" / f"{image_id}.jpg"
        if not path.exists():
            skipped["no_image"] += 1
            continue
        raw = path.read_bytes()
        digest = hashlib.sha256(raw).hexdigest()
        if digest in seen:
            skipped["duplicate_image_dropped"] += 1
            continue
        seen.add(digest)
        with Image.open(path) as image:
            if image.mode not in ("RGB", "L") or image.getexif().get(274, 1) != 1:
                skipped["mode_or_exif"] += 1
                continue
            width, height = image.size
        entities, ignore = [], []
        for k, (label, (x1, y1, x2, y2)) in enumerate(boxes[image_id]):
            box = [max(0.0, x1), max(0.0, y1), min(float(width), x2), min(float(height), y2)]
            if box[2] - box[0] < 1 or box[3] - box[1] < 1:
                skipped["box"] += 1
                continue
            if label == "pedestrian":
                ignore.append(box)
            elif label in SUBTYPE:
                entities.append({"category": "vehicle", "bbox": box, "subtype": SUBTYPE[label], "source_class": label,
                                 "id": f"o{k}"})
            else:
                skipped["unknown_class"] += 1
        if not entities:
            skipped["no_vehicle"] += 1
            continue
        group = f"miotcd:{image_id}"
        role = groups.setdefault(group, role_by_hash(group))
        records.append({
            "schema": RECORD_SCHEMA, "sample_id": f"miotcd:train/{image_id}.jpg", "group_id": group, "split": role,
            "graph_id": "perception_coarse", "dataset": "miotcd", "licence": "CC-BY-NC-SA-4.0",
            "image": {"path": str(path.relative_to(DATASETS_ROOT)), "sha256": digest, "bytes": len(raw),
                      "width": width, "height": height},
            "time": {"kind": "static_image", "epoch": group, "frame_id": 0, "pts_ns": 0, "expected_frame_step": 1,
                     "max_gap_ns": None, "reset_reason": "static_image", "provenance": "public still image"},
            "annotation": {"entities": entities, "ignore_regions": ignore,
                           "coverage": {"vehicle": "exhaustive", "rider": "none", "head": "none"}}})
    return records, groups, dict(skipped)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--max-images", type=int, default=15000)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    records, groups, skipped = collect(args.source, args.max_images)
    report = write_built(args.out, records, groups, policy=POLICY, datasets=[DATASET])
    report["skipped"] = skipped
    print(json.dumps(report, indent=1, sort_keys=True))


if __name__ == "__main__":
    main()
