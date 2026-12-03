r"""Build helmet_roi96 public records from two more Hugging Face helmet datasets (head boxes, helmet / no helmet).

Parts used (licence as published):
- ``shravya11/bike-helmet-dataset``: the Roboflow COCO export "Bike Helmet Detection" by Syed Salman Reza in ``train/``,
  ``valid/``, ``test/`` (README.dataset.txt: "License: Public Domain"; the repo card says CC BY 4.0, so attribution is
  kept) and ``helmet_voc/`` (Pascal VOC "BikesHelmets"; repo card CC BY 4.0). "With Helmet" -> helmet, "Without
  Helmet" -> no_helmet. The repo's unannotated web-image folders (licence unknown) are not used.
- ``DeBoniz/helmet-detection-dataset`` (card: CC BY 4.0): YOLO export, 18,157 images stretched to 640x640, classes
  Helmet -> helmet, No-Helmet -> no_helmet, urban traffic plus some surveillance/industrial scenes.
Boxes are filtered to head shape with the limits of ``build_helmet_hf`` (area <= 6 % of the image, h/w <= 2.2 in
pixels, sides >= 8 px).

Leakage. A group joins every image of one source stem (Roboflow writes several augmented versions of one source image)
and every pair of images whose 64-bit difference hash, or the hash of the mirrored image, differs in at most
``NEAR_BITS`` bits (union-find over all parts). Roles are assigned per group by hash (80/10/10), not by the publishers'
folders. These repos re-publish images of ``alirahman08/motorcycle-detection-dataset``, whose public test is the helmet
target set: any group holding an image within ``LEAK_BITS`` bits of an alirahman08 image (or its mirror) is dropped
whole. On 02/11 the shravya11 parts lost 1,600 of 2,140 images that way (1,511 at distance 0-1); DeBoniz distances form
a continuum without a gap, so the same conservative 11 bits are used everywhere. Images in modes other than RGB/L (the
RGBA PNGs of ``helmet_voc``) are skipped like everywhere else in the public loader.

    .venv/bin/python -B -m software.public_data.build_helmet_extra --out <new built dir>
"""
from __future__ import annotations

import argparse
from collections import defaultdict
import hashlib
import json
from pathlib import Path
import re

import numpy as np
from PIL import Image

from .build_common import DATASETS_ROOT, role_by_hash, write_built
from .build_helmet_hf import MAX_AREA_FRACTION, MAX_ASPECT_H_OVER_W, MIN_SIDE, source_stem
from .dataset import RECORD_SCHEMA

SHRAVYA = DATASETS_ROOT / "shravya11_bike_helmet"
DEBONIZ = DATASETS_ROOT / "deboniz_helmet" / "extracted" / "datasetmodelloscelto" / "dataset10kadjusted"
HF_HELMET = DATASETS_ROOT / "hf_alirahman08_motorcycle"
NAMES = {"With Helmet": "helmet", "Without Helmet": "no_helmet"}
DEBONIZ_CLASSES = {0: "helmet", 1: "no_helmet"}
NEAR_BITS = 6       # one leakage group inside the new parts (augmented versions sit at 0-3 bits)
LEAK_BITS = 11      # distance to any target-set image that drops the whole group
PARTS = {"bikehelmet_reza": ("CC-BY-4.0 (repo card; the Roboflow README.dataset.txt says Public Domain)",
                             "https://huggingface.co/datasets/shravya11/bike-helmet-dataset@a0b9f0348d2d4d93d1022783adfd4c74200a2fa5"),
         "bikehelmet_voc": ("CC-BY-4.0 (repo card)",
                            "https://huggingface.co/datasets/shravya11/bike-helmet-dataset@a0b9f0348d2d4d93d1022783adfd4c74200a2fa5"),
         "deboniz_helmet": ("CC-BY-4.0 (repo card)",
                            "https://huggingface.co/datasets/DeBoniz/helmet-detection-dataset@a14955d41c4209935d2bee70a2e7224a8fdc0f4a "
                            "(helmet-detection-dataset.zip, sha256 b507cf4c7c252cec667c6d64cf059282974dc18c624fec7edddcc071f22a96b2)")}
POLICY = {"helmet_extra": "one head box -> one P0 crop; helmet/no_helmet classes as published; head-shape filter "
                          "(area <= 6 % of the image, h/w <= 2.2 in pixels); leakage groups = source stem + "
                          "dHash/mirror-dHash clusters (<= 6 bits); groups within 11 bits of any alirahman08 image "
                          "dropped; roles by hash"}
DATASETS = [{"name": name, "licence": licence, "source": source} for name, (licence, source) in PARTS.items()]


def head_box_ok_px(box_w: float, box_h: float, width: int, height: int) -> bool:
    """``build_helmet_hf.head_box_ok`` in pixels: area at most 6 % of the image, height at most 2.2 x width. The HF
    rule works on normalised sides of square 640x640 exports; the parts here include non-square images, where
    normalised sides would bend the aspect limit by the image's own aspect."""
    return box_w * box_h <= MAX_AREA_FRACTION * width * height and box_h <= MAX_ASPECT_H_OVER_W * box_w


def dhash(image: Image.Image, mirror: bool = False) -> int:
    gray = image.convert("L")
    if mirror:
        gray = gray.transpose(Image.FLIP_LEFT_RIGHT)
    pixels = np.asarray(gray.resize((9, 8), Image.BILINEAR), dtype=np.int16)
    bits = (pixels[:, 1:] > pixels[:, :-1]).flatten()
    return int("".join("1" if b else "0" for b in bits), 2)


def bit_distance(hashes: np.ndarray, value: int) -> np.ndarray:
    """Hamming distance of every 64-bit hash of ``hashes`` (uint64) to ``value``."""
    x = np.ascontiguousarray(np.bitwise_xor(hashes, np.uint64(value)))
    return np.unpackbits(x.view(np.uint8).reshape(-1, 8), axis=1).sum(axis=1, dtype=np.int64)


def _voc_boxes(xml: str) -> list[tuple[str, list[float]]]:
    boxes = []
    for block in re.findall(r"<object>(.*?)</object>", xml, flags=re.S):
        name = re.search(r"<name>([^<]+)</name>", block)
        coords = [re.search(rf"<{tag}>([-0-9.]+)</{tag}>", block) for tag in ("xmin", "ymin", "xmax", "ymax")]
        if name and all(coords):
            boxes.append((name.group(1).strip(), [float(c.group(1)) for c in coords]))
    return boxes


def _items() -> list[dict]:
    """Every annotated image of the parts: dataset, path, stem, label boxes (pixels or YOLO-normalised)."""
    items = []
    for folder in ("train", "valid", "test"):
        coco = json.loads((SHRAVYA / folder / "_annotations.coco.json").read_text())
        names = {c["id"]: c["name"] for c in coco["categories"]}
        by_image = defaultdict(list)
        for a in coco["annotations"]:
            x, y, w, h = a["bbox"]
            if names[a["category_id"]] in NAMES:
                by_image[a["image_id"]].append((NAMES[names[a["category_id"]]], [x, y, x + w, y + h]))
        for image in coco["images"]:
            items.append({"dataset": "bikehelmet_reza", "path": SHRAVYA / folder / image["file_name"],
                          "stem": source_stem(image["file_name"]), "boxes": by_image.get(image["id"], []),
                          "normalised": False, "box_format": "coco_xywh_pixels"})
    for xml_path in sorted((SHRAVYA / "helmet_voc" / "annotations").glob("*.xml")):
        xml = xml_path.read_text()
        filename = re.search(r"<filename>([^<]+)</filename>", xml)
        path = SHRAVYA / "helmet_voc" / "images" / (filename.group(1).strip() if filename else xml_path.stem + ".png")
        items.append({"dataset": "bikehelmet_voc", "path": path, "stem": Path(path.name).stem,
                      "boxes": [(NAMES[n], b) for n, b in _voc_boxes(xml) if n in NAMES],
                      "normalised": False, "box_format": "voc_pixels"})
    for folder in ("train", "val", "test"):
        for path in sorted((DEBONIZ / folder / "images").glob("*")):
            label = DEBONIZ / folder / "labels" / (path.stem + ".txt")
            boxes = []
            for line in (label.read_text().splitlines() if label.exists() else []):
                parts = line.split()
                if len(parts) == 5 and int(float(parts[0])) in DEBONIZ_CLASSES:
                    cx, cy, bw, bh = (float(v) for v in parts[1:])
                    boxes.append((DEBONIZ_CLASSES[int(float(parts[0]))], [cx - bw / 2, cy - bh / 2, cx + bw / 2, cy + bh / 2]))
            items.append({"dataset": "deboniz_helmet", "path": path, "stem": "deboniz:" + source_stem(path.stem),
                          "boxes": boxes, "normalised": True, "box_format": "yolo_normalised_rounded"})
    return items


def collect() -> tuple[list[dict], dict[str, str], dict[str, int]]:
    skipped: dict[str, int] = defaultdict(int)
    reference = []
    for path in sorted(HF_HELMET.glob("*/*/images/*")):
        with Image.open(path) as image:
            reference += [dhash(image), dhash(image, mirror=True)]
    reference = np.array(reference, dtype=np.uint64)
    items, seen = [], set()
    for item in _items():
        if not item["path"].exists():
            skipped["no_image"] += 1
            continue
        raw = item["path"].read_bytes()
        digest = hashlib.sha256(raw).hexdigest()
        if digest in seen:
            skipped["duplicate_file_dropped"] += 1
            continue
        seen.add(digest)
        with Image.open(item["path"]) as image:
            if image.mode not in ("RGB", "L") or image.getexif().get(274, 1) != 1:
                skipped["mode_or_exif"] += 1
                continue
            item.update(bytes=len(raw), sha256=digest, width=image.width, height=image.height,
                        hashes=(dhash(image), dhash(image, mirror=True)))
        items.append(item)
    parent = list(range(len(items)))

    def find(i: int) -> int:
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i
    first_of_stem: dict[str, int] = {}
    for i, item in enumerate(items):
        if item["stem"] in first_of_stem:
            parent[find(i)] = find(first_of_stem[item["stem"]])
        else:
            first_of_stem[item["stem"]] = i
    hashes = np.array([item["hashes"][0] for item in items], dtype=np.uint64)
    for i, item in enumerate(items):
        close = (bit_distance(hashes, item["hashes"][0]) <= NEAR_BITS) | (bit_distance(hashes, item["hashes"][1]) <= NEAR_BITS)
        for j in np.nonzero(close)[0]:
            parent[find(int(j))] = find(i)
    clusters: dict[int, list[int]] = defaultdict(list)
    for i in range(len(items)):
        clusters[find(i)].append(i)
    leaked = [min(int(bit_distance(reference, v).min()) for v in item["hashes"]) <= LEAK_BITS for item in items]
    records, groups = [], {}
    for members in clusters.values():
        if any(leaked[i] for i in members):
            skipped["group_near_alirahman08_dropped_images"] += len(members)
            continue
        group = "helmet_extra:" + min(items[i]["stem"] for i in members)
        role = groups.setdefault(group, role_by_hash(group))
        for i in members:
            item = items[i]
            width, height = item["width"], item["height"]
            for k, (label, (x1, y1, x2, y2)) in enumerate(item["boxes"]):
                if item["normalised"]:
                    x1, x2, y1, y2 = x1 * width, x2 * width, y1 * height, y2 * height
                x1, y1 = max(0, int(round(x1))), max(0, int(round(y1)))
                x2, y2 = min(width, int(round(x2))), min(height, int(round(y2)))
                if x2 - x1 < MIN_SIDE or y2 - y1 < MIN_SIDE:
                    skipped["small_box"] += 1
                    continue
                if not head_box_ok_px(x2 - x1, y2 - y1, width, height):
                    skipped["not_head_shaped"] += 1
                    continue
                records.append({
                    "schema": RECORD_SCHEMA, "sample_id": f"{item['dataset']}:{item['path'].relative_to(DATASETS_ROOT)}:{k}",
                    "group_id": group, "split": role, "graph_id": "helmet_roi96", "dataset": item["dataset"],
                    "licence": "CC-BY-4.0",
                    "image": {"path": str(item["path"].relative_to(DATASETS_ROOT)), "sha256": item["sha256"],
                              "bytes": item["bytes"], "width": width, "height": height},
                    "annotation": {"crop_bbox": [x1, y1, x2, y2], "label": label, "box_format": item["box_format"],
                                   "box_filter": "area<=6%,h/w<=2.2"}})
    return records, groups, dict(skipped)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    records, groups, skipped = collect()
    report = write_built(args.out, records, groups, policy=POLICY, datasets=DATASETS)
    report["skipped"] = skipped
    print(json.dumps(report, indent=1, sort_keys=True))


if __name__ == "__main__":
    main()
