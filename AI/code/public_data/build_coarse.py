"""Build perception_coarse public records from DhakaAI (CC0 1.0), HELMET Myanmar (CC BY 4.0) and the HF mirror.

Coverage is declared per record and is a BUILDER assumption about the publisher's labels, never a publisher statement:

* DhakaAI: Pascal VOC boxes of 21 vehicle classes on Dhaka street images (boxes rescaled when an XML declares another
  <size> of the same aspect, record dropped when the aspect differs; the image is the same-stem file of the XML,
  case-exact). Vehicles are taken as exhaustively boxed, so
  vehicle background is negative. Riders are not boxed; because a rider always rides a boxed vehicle, rider negatives
  are allowed only on cells clear of every vehicle box widened around the rider zone (``outside_vehicle_context``).
  Heads are unsupervised (pedestrian heads are not boxed and look like rider heads). Leakage groups are blocks of 40
  consecutive images of one photographer series (name prefix + index // 40), roles by hash; an image next to a block
  boundary whose neighbour block has another role is dropped (buffer).
* HELMET: one box per motorcycle together with its riders (``source_unit: motorcycle_with_riders``) on 10 fps clips of
  one site (Yangon_II); other vehicles are not boxed (vehicle coverage partial, no negatives). Frames are subsampled
  (every ``--helmet-step``). Roles are contiguous clip blocks with one buffer clip between them (train 12-29, dev 31-32,
  test 34-39; clips 30 and 33 dropped): the dev and test are in-site.
* HF mirror ``helmet/``: head boxes (helmet, no helmet), taken as exhaustive for heads. A box that is not head-shaped
  (more than 6 % of the image, h/w above 2.2, or more than 96 letterboxed pixels on its long side) becomes an ignore
  region (blocks negatives, no positive). ``helmet_license_plate/``: its 'helmet' boxes are heads and its 'rider' boxes
  riders, both PARTIAL (no 'no helmet' class; only 23 % of its helmet boxes lie inside a rider box), so they give
  positives only; riders taller than 224 letterboxed pixels are ignored (close-ups outside the street-camera range).
  Leakage groups are shared with ``build_helmet_hf`` (dataset + Roboflow source stem).

Every frame is a cold single-frame sample (sequence_frames 1): the temporal state is not trained or claimed.

    .venv/bin/python -B -m software.public_data.build_coarse --dhaka <dir> --helmet-images <dir> --hf-heads --out <new dir>
"""
from __future__ import annotations

import argparse
import csv
from collections import defaultdict
import hashlib
import json
import os
from pathlib import Path
import re
import xml.etree.ElementTree as ET

from PIL import Image

from .build_common import DATASETS_ROOT, role_by_hash, write_built
from .dataset import RECORD_SCHEMA
from .render import letterbox_geometry

HELMET_ROOT = DATASETS_ROOT / "helmet_myanmar_osf"
DHAKA_SUBTYPE = {"motorbike": "motorcycle", "scooter": "motorcycle", "bicycle": "bicycle", "bus": "bus",
                 "minibus": "bus", "car": "car", "taxi": "car", "suv": "car", "pickup": "car", "van": "car",
                 "minivan": "car", "truck": "truck", "army vehicle": "truck", "policecar": "car",
                 "ambulance": "car", "rickshaw": "other", "auto rickshaw": "other", "three wheelers (cng)": "other",
                 "human hauler": "other", "wheelbarrow": "other", "garbagevan": "truck"}
DHAKA_BLOCK = 40
HELMET_CLIP_ROLES = {**{n: "internal_train" for n in range(12, 30)}, 31: "internal_validation",
                     32: "internal_validation", **{n: "public_test" for n in range(34, 40)}}
HEAD_MAX_LETTERBOX_PX = 96
RIDER_MAX_LETTERBOX_PX = 224
POLICY = {"coarse": "coverage per record (builder assumption): DhakaAI vehicles exhaustive, riders outside the vehicle "
                    "context, heads none; HELMET motorcycles-with-riders only, no negatives; HF helmet/ heads exhaustive "
                    "with non-head boxes as ignore regions; HF helmet_license_plate heads and riders partial; negatives "
                    "clear of every box of every category; collision_keep_larger; cold single frames",
          "groups": "DhakaAI series blocks of 40 with boundary buffer; HELMET contiguous clip blocks with buffer clips; "
                    "HF Roboflow source stems shared with build_helmet_hf"}


def static_time(epoch: str) -> dict:
    return {"kind": "static_image", "epoch": epoch, "frame_id": 0, "pts_ns": 0, "expected_frame_step": 1,
            "max_gap_ns": None, "reset_reason": "static_image", "provenance": "public still image"}


def image_record(path: Path) -> tuple[dict, bytes] | None:
    with Image.open(path) as image:
        if image.mode not in ("RGB", "L") or image.getexif().get(274, 1) != 1:
            return None
        width, height = image.size
    raw = path.read_bytes()
    return {"path": str(path.relative_to(DATASETS_ROOT)), "sha256": hashlib.sha256(raw).hexdigest(), "bytes": len(raw),
            "width": width, "height": height}, raw


def letterbox_scale(width: int, height: int) -> float:
    resized_w, _, _, _ = letterbox_geometry(width, height)
    return resized_w / width


def dhaka_series(stem: str) -> tuple[str, int] | None:
    match = re.fullmatch(r"\s*([A-Za-z]*)[\s_(]*(\d+)\)?\s*", stem)
    if match is None:
        return None
    return (match.group(1).lower() or "numbered"), int(match.group(2))


IMAGE_SUFFIXES = (".jpg", ".jpeg", ".png")


def dhaka_image(xml_path: Path, filename: str, listing: dict[Path, dict[str, str]]) -> Path | None:
    """The image of one DhakaAI XML from a real (case-exact) directory listing: the same-stem image first; the XML
    <filename> only when its stem equals the XML stem (261 XMLs name another file, one of them an existing wrong image).
    The returned path carries the on-disk spelling, so the record also resolves on a case-sensitive volume."""
    if xml_path.parent not in listing:                       # one listing per directory (setdefault would re-list)
        listing[xml_path.parent] = {name.lower(): name for name in os.listdir(xml_path.parent)}
    names = listing[xml_path.parent]
    for suffix in IMAGE_SUFFIXES:
        found = names.get((xml_path.stem + suffix).lower())
        if found is not None:
            return xml_path.parent / found
    if filename and Path(filename).stem == xml_path.stem:
        found = names.get(Path(filename).name.lower())
        if found is not None:
            return xml_path.parent / found
    return None


def xml_scale(tree: ET.Element, width: int, height: int) -> tuple[float, float] | None:
    """Factors from the XML <size> frame to the image; None when the declared frame has another aspect ratio.
    Three numbered DhakaAI XMLs declare 720x960 for 491x654 images: their boxes are in the declared frame."""
    try:
        xml_w, xml_h = (int(float(tree.findtext(f"size/{tag}"))) for tag in ("width", "height"))
    except (TypeError, ValueError):
        return 1.0, 1.0                                     # no usable <size>: the boxes are taken as image pixels
    if xml_w <= 0 or xml_h <= 0 or (xml_w, xml_h) == (width, height):
        return 1.0, 1.0
    if abs(xml_w / xml_h - width / height) > 0.02 * (width / height):
        return None
    return width / xml_w, height / xml_h


def dhaka_records(root: Path, skipped: dict, unknown: dict, adjusted: dict | None = None) -> tuple[list, dict]:
    adjusted = {} if adjusted is None else adjusted
    parsed, listing = [], {}
    for xml_path in sorted(root.rglob("*.xml")):
        try:
            tree = ET.parse(xml_path).getroot()
        except ET.ParseError:
            skipped["dhaka_xml"] += 1
            continue
        filename = (tree.findtext("filename") or "").strip()
        image_path = dhaka_image(xml_path, filename, listing)
        if image_path is None:
            skipped["dhaka_no_image"] += 1
            continue
        series = dhaka_series(xml_path.stem)
        if series is None:
            skipped["dhaka_unparsed_name"] += 1
            continue
        parsed.append((series, xml_path, tree, image_path))
    block_role = {}
    for (prefix, index), *_ in parsed:
        block = (prefix, index // DHAKA_BLOCK)
        block_role.setdefault(block, role_by_hash(f"dhakaai:{prefix}:{block[1]}"))
    records, groups = [], {}
    for (prefix, index), xml_path, tree, image_path in parsed:
        block = index // DHAKA_BLOCK
        role = block_role[(prefix, block)]
        offset = index % DHAKA_BLOCK
        neighbour = (prefix, block - 1) if offset == 0 else ((prefix, block + 1) if offset == DHAKA_BLOCK - 1 else None)
        if neighbour is not None and block_role.get(neighbour, role) != role:
            skipped["dhaka_boundary_buffer"] += 1
            continue
        declared = image_record(image_path)
        if declared is None:
            skipped["dhaka_mode_or_exif"] += 1
            continue
        image, _ = declared
        scale = xml_scale(tree, image["width"], image["height"])
        if scale is None:
            skipped["dhaka_size_mismatch"] += 1
            continue
        if scale != (1.0, 1.0):
            adjusted["dhaka_size_rescaled"] = adjusted.get("dhaka_size_rescaled", 0) + 1   # kept, boxes rescaled
        entities = []
        for k, obj in enumerate(tree.iter("object")):
            name = (obj.findtext("name") or "").strip().lower()
            box = obj.find("bndbox")
            if box is None:
                continue
            try:
                x1, y1, x2, y2 = (float(box.findtext(tag)) for tag in ("xmin", "ymin", "xmax", "ymax"))
            except (TypeError, ValueError):
                skipped["dhaka_box"] += 1
                continue
            x1, x2, y1, y2 = x1 * scale[0], x2 * scale[0], y1 * scale[1], y2 * scale[1]
            x1, y1 = max(0.0, x1), max(0.0, y1)
            x2, y2 = min(float(image["width"]), x2), min(float(image["height"]), y2)
            if x2 - x1 < 1 or y2 - y1 < 1:
                skipped["dhaka_box"] += 1
                continue
            subtype = DHAKA_SUBTYPE.get(name)
            if subtype is None:
                unknown[name] = unknown.get(name, 0) + 1
                subtype = "unknown"
            entities.append({"category": "vehicle", "bbox": [x1, y1, x2, y2], "subtype": subtype, "source_class": name,
                             "id": f"o{k}"})
        if not entities:
            skipped["dhaka_empty"] += 1
            continue
        group = f"dhakaai:{prefix}:{block}"
        groups[group] = role
        records.append({"schema": RECORD_SCHEMA, "sample_id": "dhakaai:" + str(image_path.relative_to(root)),
                        "group_id": group, "split": role, "graph_id": "perception_coarse", "dataset": "dhakaai",
                        "licence": "CC0-1.0", "image": image, "time": static_time("dhakaai:" + image["sha256"][:16]),
                        "annotation": {"entities": entities, "ignore_regions": [],
                                       "coverage": {"vehicle": "exhaustive", "rider": "outside_vehicle_context",
                                                    "head": "none"}}})
    return records, groups


def helmet_records(images_root: Path, step: int, skipped: dict) -> tuple[list, dict]:
    annotations = HELMET_ROOT / "annotation_extracted" / "annotation"
    records, groups = [], {}
    for clip_dir in sorted(p for p in images_root.rglob("*") if p.is_dir()):
        frames = sorted(clip_dir.glob("*.jpg"))
        match = re.fullmatch(r"Yangon_II_(\d+)", clip_dir.name)
        if not frames or match is None:
            continue
        role = HELMET_CLIP_ROLES.get(int(match.group(1)))
        if role is None:
            skipped["helmet_buffer_clip"] += 1
            continue
        rows = defaultdict(list)
        csv_path = annotations / (clip_dir.name + ".csv")
        if not csv_path.exists():
            skipped["helmet_no_annotation"] += 1
            continue
        for row in csv.DictReader(open(csv_path)):
            rows[int(row["frame_id"])].append(row)
        group = "helmet_osf:" + clip_dir.name
        groups[group] = role
        for frame_path in frames:
            try:
                frame_id = int("".join(ch for ch in frame_path.stem if ch.isdigit()))
            except ValueError:
                skipped["helmet_frame_name"] += 1
                continue
            if (frame_id - 1) % step:
                continue
            declared = image_record(frame_path)
            if declared is None:
                skipped["helmet_mode_or_exif"] += 1
                continue
            image, _ = declared
            entities = []
            for k, row in enumerate(rows.get(frame_id, [])):
                x, y, w, h = (float(row[key]) for key in ("x", "y", "w", "h"))
                x1, y1 = max(0.0, x), max(0.0, y)
                x2, y2 = min(float(image["width"]), x + w), min(float(image["height"]), y + h)
                if x2 - x1 >= 1 and y2 - y1 >= 1:
                    entities.append({"category": "vehicle", "bbox": [x1, y1, x2, y2], "subtype": "motorcycle",
                                     "source_class": row["label"], "source_unit": "motorcycle_with_riders",
                                     "id": f"{row['track_id']}"})
            if not entities:
                skipped["helmet_frame_without_boxes"] += 1
                continue
            records.append({
                "schema": RECORD_SCHEMA, "sample_id": f"helmet_osf:{clip_dir.name}/{frame_path.name}", "group_id": group,
                "split": role, "graph_id": "perception_coarse", "dataset": "helmet_osf", "licence": "CC-BY-4.0",
                "image": image,
                "time": {"kind": "nominal_declared", "epoch": group + f":f{frame_id}", "frame_id": 0, "pts_ns": 0,
                         "expected_frame_step": 1, "max_gap_ns": None, "reset_reason": "subsampled_cold_frame",
                         "provenance": "HELMET 10 fps clip, frame %d, used as a cold single frame" % frame_id},
                "annotation": {"entities": entities, "ignore_regions": [],
                               "coverage": {"vehicle": "partial_motorcycles_only", "rider": "none", "head": "none"}}})
    return records, groups


def hf_head_records(skipped: dict) -> tuple[list, dict]:
    from .build_helmet_hf import FOLDERS, SOURCE, head_box_ok, source_stem
    records, groups = [], {}
    head_classes = {"helmet": {0, 1}, "helmet_license_plate": {0}}
    rider_classes = {"helmet": set(), "helmet_license_plate": {2}}
    coverage_by_folder = {"helmet": {"vehicle": "none", "head": "exhaustive", "rider": "none"},
                          "helmet_license_plate": {"vehicle": "none", "head": "partial", "rider": "partial"}}
    for folder, (dataset, licence, _) in FOLDERS.items():
        for label_path in sorted((SOURCE / folder).glob("*/labels/*.txt")):
            image_path = next((label_path.parent.parent / "images" / (label_path.stem + ext)
                               for ext in (".jpg", ".jpeg", ".png", ".JPG")
                               if (label_path.parent.parent / "images" / (label_path.stem + ext)).exists()), None)
            if image_path is None:
                skipped["hf_no_image"] += 1
                continue
            declared = image_record(image_path)
            if declared is None:
                skipped["hf_mode_or_exif"] += 1
                continue
            image, _ = declared
            scale = letterbox_scale(image["width"], image["height"])
            entities, ignore = [], []
            for k, line in enumerate(label_path.read_text().splitlines()):
                parts = line.split()
                if len(parts) != 5:
                    continue
                cls = int(float(parts[0]))
                category = "head" if cls in head_classes[folder] else ("rider" if cls in rider_classes[folder] else None)
                if category is None:
                    continue
                cx, cy, bw, bh = (float(v) for v in parts[1:])
                box = [max(0.0, (cx - bw / 2) * image["width"]), max(0.0, (cy - bh / 2) * image["height"]),
                       min(float(image["width"]), (cx + bw / 2) * image["width"]),
                       min(float(image["height"]), (cy + bh / 2) * image["height"])]
                if box[2] - box[0] < 1 or box[3] - box[1] < 1:
                    continue
                long_side = max(box[2] - box[0], box[3] - box[1]) * scale
                if category == "head" and (not head_box_ok(bw, bh) or long_side > HEAD_MAX_LETTERBOX_PX):
                    ignore.append(box)
                    skipped["hf_head_not_head_shaped_ignored"] += 1
                    continue
                if category == "rider" and (box[3] - box[1]) * scale > RIDER_MAX_LETTERBOX_PX:
                    ignore.append(box)
                    skipped["hf_rider_closeup_ignored"] += 1
                    continue
                entities.append({"category": category, "bbox": box, "id": f"o{k}"})
            if not entities:
                skipped["hf_no_usable_box"] += 1
                continue
            group = dataset + ":" + source_stem(label_path.stem)
            role = groups.setdefault(group, role_by_hash(group))
            records.append({"schema": RECORD_SCHEMA,
                            "sample_id": f"hfcoarse:{dataset}:{label_path.parent.parent.name}/{label_path.stem}",
                            "group_id": group, "split": role, "graph_id": "perception_coarse", "dataset": dataset,
                            "licence": licence, "image": image, "time": static_time(group),
                            "annotation": {"entities": entities, "ignore_regions": ignore,
                                           "coverage": dict(coverage_by_folder[folder])}})
    return records, groups


def collect(dhaka: Path | None, helmet_images: Path | None, helmet_step: int, hf_heads: bool
            ) -> tuple[list[dict], dict[str, str], dict, list[dict]]:
    skipped, unknown, adjusted = defaultdict(int), {}, {}
    records, groups, datasets = [], {}, []
    if dhaka:
        r, g = dhaka_records(dhaka, skipped, unknown, adjusted)
        records += r
        groups.update(g)
        datasets.append({"name": "dhakaai", "licence": "CC0-1.0", "source": "doi:10.7910/DVN/POREXF"})
    if helmet_images:
        r, g = helmet_records(helmet_images, helmet_step, skipped)
        records += r
        groups.update(g)
        datasets.append({"name": "helmet_osf", "licence": "CC-BY-4.0", "source": "https://osf.io/4pwj8/"})
    if hf_heads:
        r, g = hf_head_records(skipped)
        records += r
        for group, role in g.items():
            if groups.setdefault(group, role) != role:
                raise ValueError("Group role conflict")
        datasets.append({"name": "hf_alirahman08 (helmet/, helmet_license_plate/)", "licence": "CC-BY-4.0 / MIT",
                         "source": "https://huggingface.co/datasets/alirahman08/motorcycle-detection-dataset"})
    report_extra = {"skipped": dict(skipped), "adjusted_kept": adjusted, "unknown_dhaka_classes": unknown}
    return records, groups, report_extra, datasets


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dhaka", type=Path)
    parser.add_argument("--helmet-images", type=Path)
    parser.add_argument("--hf-heads", action="store_true")
    parser.add_argument("--helmet-step", type=int, default=5)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    records, groups, extra, datasets = collect(args.dhaka, args.helmet_images, args.helmet_step, args.hf_heads)
    report = write_built(args.out, records, groups, datasets=datasets, policy=POLICY)
    report.update(extra)
    print(json.dumps(report, indent=1, sort_keys=True))


if __name__ == "__main__":
    main()
