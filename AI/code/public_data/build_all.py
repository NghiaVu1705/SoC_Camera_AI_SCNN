"""Build ONE public directory with the records of every task (coarse, helmet, plate, OCR) under one set of pins.

One image belongs to one leakage group and one role across all tasks (``write_built`` checks it), and two trainings that
read the same ``--data`` list share the data pins, so they can run under one gate opening. The parts are the builders'
own ``collect`` functions with their declared policies (see ``build_ccpd``, ``build_helmet_hf``, ``build_coarse``).

    .venv/bin/python -B -m software.public_data.build_all --out <new built dir>
"""
from __future__ import annotations

import argparse
import json
import math
from pathlib import Path

from . import build_ccpd, build_coarse, build_coco, build_helmet_extra, build_helmet_hf, build_miotcd
from .build_common import DATASETS_ROOT, write_built

CCPD_SOURCE = DATASETS_ROOT / "ccpd" / "CCPD2020_extracted" / "CCPD2020" / "ccpd_green"
DHAKA_SOURCE = DATASETS_ROOT / "dhakaai" / "train_extracted"
HELMET_IMAGES = DATASETS_ROOT / "helmet_myanmar_osf" / "part_7_extracted"
CCPD2019_SOURCE = DATASETS_ROOT / "ccpd2019" / "extracted" / "CCPD2019"
CCPD2019_CAPS = {"ccpd_base": 60000, "ccpd_challenge": 15000, "ccpd_db": 10000, "ccpd_fn": 10000, "ccpd_rotate": 10000,
                 "ccpd_tilt": 15000, "ccpd_weather": 10000, "ccpd_blur": 10000}
CCPD2019_MIN_OCR_ASPECT = 1.5      # blue plates are 3.1:1; CCPD-Green keeps every record (its test set is a target set)
MIOTCD_SOURCE = DATASETS_ROOT / "miotcd" / "extracted" / "MIO-TCD-Localization"
COCO_ANNOTATIONS = DATASETS_ROOT / "coco2017" / "annotations_extracted" / "annotations"
COCO_IMAGES = DATASETS_ROOT / "coco2017" / "train2017"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--helmet-step", type=int, default=5)
    parser.add_argument("--coco-max-images", type=int, default=0, help="0 = no COCO part")
    parser.add_argument("--miotcd-max-images", type=int, default=0, help="0 = no MIO-TCD part")
    parser.add_argument("--helmet-extra", action="store_true",
                        help="add the shravya11 bike-helmet and DeBoniz helmet parts (build_helmet_extra)")
    parser.add_argument("--ccpd2019-crop-left", type=float, default=0.0,
                        help="province-glyph crop of the blue CCPD2019 plates; 0 = no CCPD2019 part")
    args = parser.parse_args()
    # Checked before anything is read or written: the OCR encoder refuses crops outside [0, 0.5) only when a sample is
    # loaded, which would stop a training run on its first CCPD2019 plate.
    crop = args.ccpd2019_crop_left
    if not math.isfinite(crop) or not (crop == 0 or 0 < crop < 0.5):
        parser.error("--ccpd2019-crop-left: 0 (no CCPD2019 part) or a fraction in (0, 0.5)")
    if args.coco_max_images < 0 or args.miotcd_max_images < 0 or args.helmet_step < 1:
        parser.error("--coco-max-images and --miotcd-max-images must be >= 0, --helmet-step >= 1")
    records, groups, skipped, datasets, policy = [], {}, {}, [], {}

    def merge(part_records: list[dict], part_groups: dict[str, str], name: str) -> None:
        for group, role in part_groups.items():
            if groups.setdefault(group, role) != role:
                raise ValueError(f"Group {group} has two roles across builders")
        records.extend(part_records)

    policy["build_parameters"] = {"helmet_step": args.helmet_step, "coco_max_images": args.coco_max_images,
                                  "ccpd2019_crop_left": args.ccpd2019_crop_left,
                                  "miotcd_max_images": args.miotcd_max_images, "helmet_extra": args.helmet_extra,
                                  "ccpd2019_caps": CCPD2019_CAPS if args.ccpd2019_crop_left else None,
                                  "ccpd2019_min_ocr_aspect": CCPD2019_MIN_OCR_ASPECT if args.ccpd2019_crop_left else None,
                                  "datasets_root": str(DATASETS_ROOT)}
    r, g, s = build_ccpd.collect(CCPD_SOURCE, "ccpd_green")
    merge(r, g, "ccpd")
    skipped["ccpd"], policy["ccpd"] = s, build_ccpd.POLICY
    datasets.append({"name": "ccpd_green", **build_ccpd.DATASET})
    if args.ccpd2019_crop_left:
        r, g, s = build_ccpd.collect(CCPD2019_SOURCE, "ccpd2019", folders=tuple(CCPD2019_CAPS), caps=CCPD2019_CAPS,
                                     crop_left_fraction=args.ccpd2019_crop_left, min_ocr_aspect=CCPD2019_MIN_OCR_ASPECT)
        merge(r, g, "ccpd2019")
        skipped["ccpd2019"] = s
        datasets.append({"name": "ccpd2019", **build_ccpd.DATASET,
                         "mirror": "https://huggingface.co/datasets/htkien95/ccpd2019 (original archive, sha256 "
                                   "e4fd23c9f289c9e5404d9b25da6b2453714150c71b8804c7e96b9d94debcb44e)"})
    r, g, s = build_helmet_hf.collect()
    merge(r, g, "helmet_hf")
    skipped["helmet_hf"], policy["helmet_hf"] = s, build_helmet_hf.POLICY
    datasets.extend(build_helmet_hf.DATASETS)
    if args.helmet_extra:
        r, g, s = build_helmet_extra.collect()
        merge(r, g, "helmet_extra")
        skipped["helmet_extra"], policy["helmet_extra"] = s, build_helmet_extra.POLICY["helmet_extra"]
        datasets.extend(build_helmet_extra.DATASETS)
    r, g, extra, d = build_coarse.collect(DHAKA_SOURCE, HELMET_IMAGES, args.helmet_step, True)
    merge(r, g, "coarse")
    skipped["coarse"], policy["coarse"] = extra, build_coarse.POLICY
    datasets.extend(d)
    if args.coco_max_images:
        r, g, s = build_coco.collect(COCO_ANNOTATIONS, COCO_IMAGES, args.coco_max_images)
        merge(r, g, "coco")
        skipped["coco"], policy["coco"] = s, build_coco.POLICY
        datasets.append(build_coco.DATASET)
    if args.miotcd_max_images:
        r, g, s = build_miotcd.collect(MIOTCD_SOURCE, args.miotcd_max_images)
        merge(r, g, "miotcd")
        skipped["miotcd"], policy["miotcd"] = s, build_miotcd.POLICY
        datasets.append(build_miotcd.DATASET)
    report = write_built(args.out, records, groups, policy=policy, datasets=datasets)
    report["skipped"] = skipped
    (args.out / "build_report.json").write_text(json.dumps(report, indent=1, sort_keys=True) + "\n", encoding="ascii")
    print(json.dumps(report, indent=1, sort_keys=True))


if __name__ == "__main__":
    main()
