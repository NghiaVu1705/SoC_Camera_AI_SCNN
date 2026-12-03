#!/usr/bin/env python3
"""Package cleaned EITS public datasets into ~/Documents/EITS-upload-staging/.

Selects only assets actively referenced by public_all_v2, public_all_v3, and
public_all_v6 (plus HELMET Myanmar clips for tracking_eval.py, VNTraffic tracking
benchmark, ledger/scripts, and metadata). Excludes MIO-TCD (unused, NC licence),
unused raw images/archives, old _built drafts, and _cache.
"""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import tarfile
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path

DATASETS_ROOT = Path("/Users/m1/Documents/EITS-public-datasets")
STAGING_DIR = Path("/Users/m1/Documents/EITS-upload-staging")
AI_DATASETS_DIR = Path(
    "/Users/m1/Library/Mobile Documents/com~apple~CloudDocs/Documents/SoC_Camera_AI/AI/datasets"
)
GDRIVE_FOLDER_ID = "1V9R8GfWYUHtXU9jLgEYORG3qJTfcF6dx"
BUILT_VERSIONS = ("public_all_v2", "public_all_v3", "public_all_v6")
MIN_FREE_GB = 150.0


def check_free_disk(path: Path, min_gb: float = MIN_FREE_GB) -> float:
    """Ensure available disk space stays above min_gb before writing packages."""
    free_gb = shutil.disk_usage(path).free / (1024 ** 3)
    if free_gb < min_gb:
        raise RuntimeError(
            f"Free disk space {free_gb:.2f} GB dropped below threshold {min_gb:.1f} GB"
        )
    return free_gb


def sha256_file(path: Path) -> str:
    """Compute SHA-256 hex digest of a file in 8 MiB chunks."""
    h = hashlib.sha256()
    with path.open("rb") as f:
        while chunk := f.read(8 * 1024 * 1024):
            h.update(chunk)
    return h.hexdigest()


def collect_used_images() -> dict[str, list[Path]]:
    """Collect unique image paths referenced by public_all_v2/v3/v6 and verify on disk."""
    by_top: dict[str, set[Path]] = defaultdict(set)
    for ver in BUILT_VERSIONS:
        rec_file = DATASETS_ROOT / "_built" / ver / "records.jsonl"
        if not rec_file.is_file():
            raise FileNotFoundError(f"Missing built records file: {rec_file}")
        with rec_file.open("r", encoding="utf-8") as f:
            for line in f:
                rel = json.loads(line)["image"]["path"]
                full = DATASETS_ROOT / rel
                if not full.is_file():
                    raise FileNotFoundError(f"Referenced image missing on disk: {full}")
                top = rel.split("/", 1)[0]
                by_top[top].add(Path(rel))
    return {k: sorted(v) for k, v in by_top.items()}


def create_tar(
    out_path: Path, rel_paths: list[Path], compress: bool = False
) -> tuple[int, str, int]:
    """Archive unique relative paths from DATASETS_ROOT atomically."""
    check_free_disk(out_path.parent)
    unique_paths = sorted(set(rel_paths))
    tmp_path = out_path.with_suffix(out_path.suffix + ".tmp")
    if tmp_path.exists():
        tmp_path.unlink()
    mode = "w:gz" if compress else "w"
    with tarfile.open(tmp_path, mode) as tf:
        for rel in unique_paths:
            src = DATASETS_ROOT / rel
            if not src.is_file():
                raise FileNotFoundError(f"Missing file during tar creation: {src}")
            tf.add(src, arcname=str(rel), recursive=False)
    tmp_path.replace(out_path)
    return out_path.stat().st_size, sha256_file(out_path), len(unique_paths)


def rglob_files(rel_dir: Path, ignore_names: set[str] | None = None) -> list[Path]:
    """List all regular files under a relative directory, ignoring junk files."""
    ignore = ignore_names or {".DS_Store", "__pycache__"}
    base = DATASETS_ROOT / rel_dir
    out: list[Path] = []
    for p in base.rglob("*"):
        if not p.is_file():
            continue
        if any(part in ignore or part.startswith("._") for part in p.relative_to(DATASETS_ROOT).parts):
            continue
        out.append(p.relative_to(DATASETS_ROOT))
    return sorted(out)


def main() -> None:
    STAGING_DIR.mkdir(parents=True, exist_ok=True)
    free_before = check_free_disk(STAGING_DIR)
    print(f"Free disk before staging: {free_before:.2f} GB")

    used = collect_used_images()
    total_imgs = sum(len(v) for v in used.values())
    print(f"Verified {total_imgs} unique referenced images across {BUILT_VERSIONS}.")

    packages: list[dict] = []

    # 1. Metadata & scripts
    meta_files = [Path("LEDGER.json"), Path("LEDGER_20261101.json")]
    meta_files.extend(rglob_files(Path("_scripts")))
    sz, dig, cnt = create_tar(STAGING_DIR / "01_metadata_and_scripts.tar.gz", meta_files, compress=True)
    packages.append({
        "name": "01_metadata_and_scripts.tar.gz",
        "bytes": sz,
        "sha256": dig,
        "file_count": cnt,
        "description": "LEDGER manifests and download/ledger scripts",
    })

    # 2. Built manifests (v2, v3, v6)
    built_files: list[Path] = []
    for ver in BUILT_VERSIONS:
        for fn in ("build_report.json", "config.json", "splits.json", "records.jsonl"):
            built_files.append(Path("_built") / ver / fn)
    sz, dig, cnt = create_tar(STAGING_DIR / "02_built_manifests_v2_v3_v6.tar.gz", built_files, compress=True)
    packages.append({
        "name": "02_built_manifests_v2_v3_v6.tar.gz",
        "bytes": sz,
        "sha256": dig,
        "file_count": cnt,
        "description": "Active built dataset manifests (public_all_v2, v3, v6)",
    })

    # 3. Preserve existing vn_vehicle_tracking.tar already uploaded to Drive
    vn_tar = STAGING_DIR / "vn_vehicle_tracking.tar"
    if not vn_tar.is_file():
        raise FileNotFoundError(f"Expected pre-uploaded archive missing: {vn_tar}")
    with tarfile.open(vn_tar, "r") as tf:
        vn_cnt = sum(1 for m in tf.getmembers() if m.isfile())
    packages.append({
        "name": vn_tar.name,
        "bytes": vn_tar.stat().st_size,
        "sha256": sha256_file(vn_tar),
        "file_count": vn_cnt,
        "description": "VNTraffic held-out tracking benchmark (already uploaded to Drive)",
        "gdrive_file_id": "1p_s-edKo_5Qth0fFuJSct0GiKMewKdyX",
    })

    # 4. shravya11_bike_helmet clean
    shravya_files: list[Path] = [
        Path("shravya11_bike_helmet/README.dataset.txt"),
        Path("shravya11_bike_helmet/README.md"),
        Path("shravya11_bike_helmet/README.roboflow.txt"),
    ]
    for sub in ("train", "valid", "test"):
        ann = DATASETS_ROOT / "shravya11_bike_helmet" / sub / "_annotations.coco.json"
        if ann.is_file():
            shravya_files.append(ann.relative_to(DATASETS_ROOT))
    for img_rel in used["shravya11_bike_helmet"]:
        shravya_files.append(img_rel)
        if "helmet_voc" in img_rel.parts:
            xml_rel = img_rel.parent.parent / "annotations" / f"{img_rel.stem}.xml"
            if (DATASETS_ROOT / xml_rel).is_file():
                shravya_files.append(xml_rel)
    sz, dig, cnt = create_tar(STAGING_DIR / "03_shravya11_bike_helmet_clean.tar", shravya_files)
    packages.append({
        "name": "03_shravya11_bike_helmet_clean.tar",
        "bytes": sz,
        "sha256": dig,
        "file_count": cnt,
        "description": "shravya11 bike-helmet: 367 deduplicated images + matching annotations/READMEs",
    })

    # 5. hf_alirahman08_motorcycle clean
    hf_files: list[Path] = []
    for folder in ("helmet", "helmet_license_plate"):
        for meta in ("README.dataset.txt", "README.roboflow.txt", "data.yaml"):
            cand = Path("hf_alirahman08_motorcycle") / folder / meta
            if (DATASETS_ROOT / cand).is_file():
                hf_files.append(cand)
    for img_rel in used["hf_alirahman08_motorcycle"]:
        hf_files.append(img_rel)
        lbl_rel = img_rel.parent.parent / "labels" / f"{img_rel.stem}.txt"
        if (DATASETS_ROOT / lbl_rel).is_file():
            hf_files.append(lbl_rel)
    sz, dig, cnt = create_tar(STAGING_DIR / "04_hf_alirahman08_motorcycle_clean.tar", hf_files)
    packages.append({
        "name": "04_hf_alirahman08_motorcycle_clean.tar",
        "bytes": sz,
        "sha256": dig,
        "file_count": cnt,
        "description": "alirahman08 motorcycle helmet: 2,056 used images + matching YOLO labels & metadata",
    })

    # 6. deboniz_helmet clean
    deboniz_files: list[Path] = []
    for img_rel in used["deboniz_helmet"]:
        deboniz_files.append(img_rel)
        lbl_rel = img_rel.parent.parent / "labels" / f"{img_rel.stem}.txt"
        if (DATASETS_ROOT / lbl_rel).is_file():
            deboniz_files.append(lbl_rel)
    sz, dig, cnt = create_tar(STAGING_DIR / "05_deboniz_helmet_clean.tar", deboniz_files)
    packages.append({
        "name": "05_deboniz_helmet_clean.tar",
        "bytes": sz,
        "sha256": dig,
        "file_count": cnt,
        "description": "DeBoniz helmet: 4,558 deduplicated images + matching YOLO labels",
    })

    # 7. ccpd2020 green clean
    sz, dig, cnt = create_tar(STAGING_DIR / "06_ccpd2020_green_clean.tar", used["ccpd"])
    packages.append({
        "name": "06_ccpd2020_green_clean.tar",
        "bytes": sz,
        "sha256": dig,
        "file_count": cnt,
        "description": "CCPD2020 green plates: 11,764 used images (labels encoded in filenames)",
    })

    # 8. helmet_myanmar_osf clean (preserve part_7_extracted + annotation_extracted for tracking_eval)
    myanmar_files: list[Path] = [
        Path("helmet_myanmar_osf/Readme.txt"),
        Path("helmet_myanmar_osf/data_split.csv"),
    ]
    myanmar_files.extend(rglob_files(Path("helmet_myanmar_osf/annotation_extracted")))
    myanmar_files.extend(rglob_files(Path("helmet_myanmar_osf/part_7_extracted")))
    sz, dig, cnt = create_tar(STAGING_DIR / "07_helmet_myanmar_osf_clean.tar", myanmar_files)
    packages.append({
        "name": "07_helmet_myanmar_osf_clean.tar",
        "bytes": sz,
        "sha256": dig,
        "file_count": cnt,
        "description": "HELMET Myanmar OSF: part_7 clips + extracted annotations (excluding duplicate annotation.zip)",
    })

    # 9. dhakaai clean
    dhaka_files: list[Path] = []
    for img_rel in used["dhakaai"]:
        dhaka_files.append(img_rel)
        xml_rel = img_rel.with_suffix(".xml")
        if not (DATASETS_ROOT / xml_rel).is_file():
            raise FileNotFoundError(f"Missing DhakaAI XML: {xml_rel}")
        dhaka_files.append(xml_rel)
    sz, dig, cnt = create_tar(STAGING_DIR / "08_dhakaai_clean.tar", dhaka_files)
    packages.append({
        "name": "08_dhakaai_clean.tar",
        "bytes": sz,
        "sha256": dig,
        "file_count": cnt,
        "description": "DhakaAI train_extracted: 2,937 used images + 2,937 matching Pascal VOC XMLs",
    })

    # 10. coco2017 vehicle subset clean
    coco_files: list[Path] = [
        Path("coco2017/annotations_extracted/annotations/instances_train2017.json"),
        Path("coco2017/annotations_extracted/annotations/person_keypoints_train2017.json"),
    ]
    coco_files.extend(used["coco2017"])
    sz, dig, cnt = create_tar(STAGING_DIR / "09_coco2017_vehicle_subset_clean.tar", coco_files)
    packages.append({
        "name": "09_coco2017_vehicle_subset_clean.tar",
        "bytes": sz,
        "sha256": dig,
        "file_count": cnt,
        "description": "COCO 2017 vehicle subset: 15,139 train2017 images + instances/person_keypoints JSONs",
    })

    # 11. ccpd2019 used subset clean
    ccpd19_files: list[Path] = [
        Path("ccpd2019/extracted/CCPD2019/LICENSE"),
        Path("ccpd2019/extracted/CCPD2019/README.md"),
    ]
    ccpd19_files.extend(rglob_files(Path("ccpd2019/extracted/CCPD2019/splits")))
    ccpd19_files.extend(used["ccpd2019"])
    sz, dig, cnt = create_tar(STAGING_DIR / "10_ccpd2019_used_subset_clean.tar", ccpd19_files)
    packages.append({
        "name": "10_ccpd2019_used_subset_clean.tar",
        "bytes": sz,
        "sha256": dig,
        "file_count": cnt,
        "description": "CCPD2019 used subset: 124,006 images + LICENSE/README/splits (filtered from 25 GB raw)",
    })

    packages.sort(key=lambda x: x["bytes"])
    total_bytes = sum(p["bytes"] for p in packages)

    manifest = {
        "schema": "EITS_CLEAN_STAGING_MANIFEST_1",
        "created_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "gdrive_folder_id": GDRIVE_FOLDER_ID,
        "gdrive_folder_url": f"https://drive.google.com/drive/folders/{GDRIVE_FOLDER_ID}?hl=vi",
        "source_datasets_root": str(DATASETS_ROOT),
        "staging_dir": str(STAGING_DIR),
        "total_packages": len(packages),
        "total_bytes": total_bytes,
        "total_gib": round(total_bytes / (1024 ** 3), 3),
        "excluded": {
            "miotcd": "3.6 GB, CC-BY-NC-SA-4.0 (non-commercial), unused in any _built",
            "ccpd2019_unused_images": "~16.6 GB extra images outside public_all_v6 caps/filters",
            "deboniz_and_shravya_filtered": "~1.5 GB duplicate/near-duplicate/non-head images dropped by leakage guard",
            "dhakaai_test": "101 MB test1.rar + test_extracted (unused)",
            "old_built_and_cache": "~380 MB (_built drafts v1/v4/v5/ccpd_green_v*/coarse_v1/helmet_hf_v1 and _cache)",
            "redundant_archives": "coco2017/annotations_trainval2017.zip (242 MB), helmet_myanmar_osf/annotation.zip (3 MB)",
        },
        "packages": packages,
    }

    manifest_json = json.dumps(manifest, indent=2, ensure_ascii=False) + "\n"
    (STAGING_DIR / "UPLOAD_MANIFEST.json").write_text(manifest_json, encoding="utf-8")
    (AI_DATASETS_DIR / "UPLOAD_MANIFEST.json").write_text(manifest_json, encoding="utf-8")

    sha_lines = [f"{p['sha256']}  {p['name']}\n" for p in packages]
    sha_txt = "".join(sha_lines)
    (STAGING_DIR / "SHA256SUMS.txt").write_text(sha_txt, encoding="utf-8")
    (AI_DATASETS_DIR / "SHA256SUMS.txt").write_text(sha_txt, encoding="utf-8")

    free_after = check_free_disk(STAGING_DIR)
    print(f"Created {len(packages)} packages, total {total_bytes / (1024**3):.2f} GiB.")
    print(f"Free disk after staging: {free_after:.2f} GB")


if __name__ == "__main__":
    main()
