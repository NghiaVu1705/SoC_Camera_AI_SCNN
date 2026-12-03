r"""Build perception_coarse public records from COCO 2017 (annotations CC BY 4.0; images under their Flickr licences,
recorded per record; downloaded from images.cocodataset.org without account).

Selection: train2017 images with at least one motorcycle or bicycle, plus images with at least two cars/buses/trucks
(street scenes), capped by ``--max-images`` (deterministic order by hash of the image id).

Targets (builder derivations, declared per record):

* Vehicles: car, bus, truck as boxed; a motorcycle or bicycle box is merged with the boxes of its riders into one
  ``motorcycle_with_riders`` / ``bicycle_with_riders`` box, the convention of HELMET and DhakaAI (whose two-wheeler
  boxes include the riders: median height/width 1.54). COCO boxes every instance of these classes except crowds, so
  vehicle coverage is ``exhaustive``; crowd regions and trains, airplanes and boats are ignore regions.
* Riders: a person is a rider of a two-wheeler when at least 25 % of the person box lies inside the two-wheeler box
  widened upwards by its height, the person's centre is within the two-wheeler's x-range and the person's bottom edge
  reaches the lower 75 % of the two-wheeler box (``rider_derived_from_person_on_two_wheeler``); a person who qualifies
  for several two-wheelers is attached to the first in annotation order (1.9 % of riders would go to another wheel
  by largest overlap). Persons are boxed
  exhaustively, so rider coverage is ``exhaustive``; every other person box is an ignore region (a pedestrian is
  neither a rider positive nor a background negative).
* Heads: for riders with at least two LABELLED face keypoints (nose, eyes, ears; COCO visibility v > 0, so an occluded
  but placed point counts: 15.5 % of the heads use one) in person_keypoints_train2017, a square
  head box centred on the face keypoints, side max(1.4 x ear distance, 3.0 x eye distance, 0.55 x shoulder width,
  0.18 x person height), moved up by 15 % of the side (``head_derived_from_keypoints``). Head coverage is
  ``exhaustive`` only when every rider of the image got a head box; otherwise ``partial`` and the top quarter of each
  rider box without a head box is an ignore region.

Leakage groups are COCO image ids (roles by hash 80/10/10).

    .venv/bin/python -B -m software.public_data.build_coco --annotations <dir with instances_train2017.json> \
        --images <dir with downloaded train2017 jpgs> --out <new built dir>
    .venv/bin/python -B -m software.public_data.build_coco --annotations <dir> --list-urls 12000 > urls.txt
"""
from __future__ import annotations

import argparse
import hashlib
import json
from collections import defaultdict
from pathlib import Path

from .build_common import DATASETS_ROOT, role_by_hash, stable_unit, write_built
from .dataset import RECORD_SCHEMA

VEHICLE = {3: "car", 6: "bus", 8: "truck"}
TWO_WHEELER = {4: "motorcycle", 2: "bicycle"}
IGNORED_CLASSES = {5: "airplane", 7: "train", 9: "boat"}
PERSON = 1
POLICY = {"coco": "vehicles exhaustive (two-wheelers merged with their riders); riders derived from persons on "
                  "two-wheelers, exhaustive; other persons, crowds, trains, airplanes, boats are ignore regions; heads "
                  "derived from face keypoints of riders (exhaustive only when every rider has one); roles by image hash"}
DATASET = {"name": "coco2017", "licence": "annotations CC-BY-4.0; images: per-image Flickr licence (recorded)",
           "source": "http://images.cocodataset.org (train2017, annotations_trainval2017.zip)"}


def _xyxy(bbox: list[float]) -> list[float]:
    x, y, w, h = bbox
    return [x, y, x + w, y + h]


def is_rider(person: list[float], wheel: list[float]) -> bool:
    px1, py1, px2, py2 = person
    wx1, wy1, wx2, wy2 = wheel
    widened = [wx1, wy1 - (wy2 - wy1), wx2, wy2]
    ix = max(0.0, min(px2, widened[2]) - max(px1, widened[0]))
    iy = max(0.0, min(py2, widened[3]) - max(py1, widened[1]))
    area = max(1e-6, (px2 - px1) * (py2 - py1))
    return (ix * iy / area >= 0.25 and wx1 <= (px1 + px2) / 2 <= wx2
            and py2 >= wy1 + 0.25 * (wy2 - wy1))


def head_from_keypoints(keypoints: list[float], person: list[float]) -> list[float] | None:
    points = {i: (keypoints[3 * i], keypoints[3 * i + 1]) for i in range(17) if keypoints[3 * i + 2] > 0}
    face = [points[i] for i in range(5) if i in points]
    if len(face) < 2:
        return None
    cx = sum(p[0] for p in face) / len(face)
    cy = sum(p[1] for p in face) / len(face)
    sizes = [0.18 * (person[3] - person[1])]
    if 3 in points and 4 in points:
        sizes.append(1.4 * abs(points[3][0] - points[4][0]))
    if 1 in points and 2 in points:
        sizes.append(3.0 * abs(points[1][0] - points[2][0]))
    if 5 in points and 6 in points:
        sizes.append(0.55 * abs(points[5][0] - points[6][0]))
    side = max(sizes)
    cy -= 0.15 * side
    return [cx - side / 2, cy - side / 2, cx + side / 2, cy + side / 2]


def load(annotations: Path) -> tuple[dict, dict, dict, dict]:
    instances = json.loads((annotations / "instances_train2017.json").read_bytes())
    images = {image["id"]: image for image in instances["images"]}
    by_image = defaultdict(list)
    for ann in instances["annotations"]:
        by_image[ann["image_id"]].append(ann)
    keypoints = {}
    path = annotations / "person_keypoints_train2017.json"
    if path.exists():
        for ann in json.loads(path.read_bytes())["annotations"]:
            keypoints[ann["id"]] = ann["keypoints"]
    licences = {item["id"]: item["name"] for item in instances["licenses"]}
    return images, by_image, keypoints, licences


def select(images: dict, by_image: dict, max_images: int) -> list[int]:
    chosen = []
    for image_id, anns in by_image.items():
        cats = [a["category_id"] for a in anns if not a.get("iscrowd")]
        if any(c in TWO_WHEELER for c in cats) or sum(c in VEHICLE for c in cats) >= 2:
            chosen.append(image_id)
    chosen.sort(key=lambda i: stable_unit(f"coco|{i}"))
    return chosen[:max_images]


def collect(annotations: Path, image_dir: Path, max_images: int) -> tuple[list[dict], dict[str, str], dict]:
    images, by_image, keypoints, licences = load(annotations)
    records, groups, skipped = [], {}, defaultdict(int)
    seen: set[str] = set()
    for image_id in select(images, by_image, max_images):
        meta = images[image_id]
        path = image_dir / meta["file_name"]
        if not path.exists():
            skipped["image_not_downloaded"] += 1
            continue
        raw = path.read_bytes()
        digest = hashlib.sha256(raw).hexdigest()
        if digest in seen:            # COCO holds a few byte-identical images under two ids: keep the first
            skipped["duplicate_image_dropped"] += 1
            continue
        seen.add(digest)
        anns = by_image[image_id]
        entities, ignore = [], []
        wheels = [(a, _xyxy(a["bbox"])) for a in anns if a["category_id"] in TWO_WHEELER and not a.get("iscrowd")]
        riders_of: dict[int, list] = defaultdict(list)
        rider_ids = set()
        for a in anns:
            if a["category_id"] != PERSON or a.get("iscrowd"):
                continue
            box = _xyxy(a["bbox"])
            owner = next((w for w, wbox in wheels if is_rider(box, wbox)), None)
            if owner is None:
                ignore.append(box)
                continue
            riders_of[owner["id"]].append((a, box))
            rider_ids.add(a["id"])
        all_heads = True
        for a in anns:
            box = _xyxy(a["bbox"])
            if a.get("iscrowd") or a["category_id"] in IGNORED_CLASSES:
                ignore.append(box)
            elif a["category_id"] in VEHICLE:
                entities.append({"category": "vehicle", "bbox": box, "subtype": VEHICLE[a["category_id"]],
                                 "source_class": VEHICLE[a["category_id"]], "id": f"a{a['id']}"})
            elif a["category_id"] in TWO_WHEELER:
                merged = list(box)
                for _, rbox in riders_of.get(a["id"], []):
                    merged = [min(merged[0], rbox[0]), min(merged[1], rbox[1]), max(merged[2], rbox[2]),
                              max(merged[3], rbox[3])]
                name = TWO_WHEELER[a["category_id"]]
                entities.append({"category": "vehicle", "bbox": merged, "subtype": name,
                                 "source_class": name, "source_unit": f"{name}_with_riders" if riders_of.get(a["id"]) else name,
                                 "id": f"a{a['id']}"})
            elif a["id"] in rider_ids:
                entities.append({"category": "rider", "bbox": box, "id": f"a{a['id']}",
                                 "derivation": "rider_derived_from_person_on_two_wheeler"})
                head = head_from_keypoints(keypoints[a["id"]], box) if a["id"] in keypoints else None
                if head is None:
                    all_heads = False
                    ignore.append([box[0], box[1], box[2], box[1] + 0.25 * (box[3] - box[1])])
                else:
                    head = [max(0.0, head[0]), max(0.0, head[1]), min(float(meta["width"]), head[2]),
                            min(float(meta["height"]), head[3])]
                    if head[2] - head[0] >= 1 and head[3] - head[1] >= 1:
                        entities.append({"category": "head", "bbox": head, "id": f"h{a['id']}",
                                         "derivation": "head_derived_from_keypoints"})
        clipped = []
        for entity in entities:
            x1, y1, x2, y2 = entity["bbox"]
            entity["bbox"] = [max(0.0, x1), max(0.0, y1), min(float(meta["width"]), x2), min(float(meta["height"]), y2)]
            if entity["bbox"][2] - entity["bbox"][0] >= 1 and entity["bbox"][3] - entity["bbox"][1] >= 1:
                clipped.append(entity)
        if not any(e["category"] == "vehicle" for e in clipped):
            skipped["no_vehicle_left"] += 1
            continue
        has_riders = any(e["category"] == "rider" for e in clipped)
        coverage = {"vehicle": "exhaustive", "rider": "exhaustive",
                    "head": "exhaustive" if (all_heads and has_riders) else ("partial" if has_riders else "none")}
        group = f"coco:{image_id}"
        role = groups.setdefault(group, role_by_hash(group))
        records.append({
            "schema": RECORD_SCHEMA, "sample_id": f"coco2017:train2017/{meta['file_name']}", "group_id": group,
            "split": role, "graph_id": "perception_coarse", "dataset": "coco2017",
            "licence": licences.get(meta.get("license"), "unknown"),
            "image": {"path": str(path.relative_to(DATASETS_ROOT)), "sha256": digest,
                      "bytes": len(raw), "width": meta["width"], "height": meta["height"]},
            "time": {"kind": "static_image", "epoch": group, "frame_id": 0, "pts_ns": 0, "expected_frame_step": 1,
                     "max_gap_ns": None, "reset_reason": "static_image", "provenance": "public still image"},
            "annotation": {"entities": clipped, "ignore_regions": ignore, "coverage": coverage,
                           "flickr_url": meta.get("flickr_url"), "coco_url": meta.get("coco_url")}})
    return records, groups, dict(skipped)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--annotations", type=Path, required=True)
    parser.add_argument("--images", type=Path)
    parser.add_argument("--max-images", type=int, default=12000)
    parser.add_argument("--list-urls", type=int, help="print the coco_url of the first N selected images and exit")
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    if args.list_urls:
        images, by_image, _, _ = load(args.annotations)
        for image_id in select(images, by_image, args.list_urls):
            print(images[image_id]["coco_url"])
        return
    if args.images is None or args.out is None:
        parser.error("--images and --out are required unless --list-urls")
    records, groups, skipped = collect(args.annotations, args.images, args.max_images)
    report = write_built(args.out, records, groups, policy=POLICY, datasets=[DATASET])
    report["skipped"] = skipped
    print(json.dumps(report, indent=1, sort_keys=True))


if __name__ == "__main__":
    main()
