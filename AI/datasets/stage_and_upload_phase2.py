#!/usr/bin/env python3
"""Stage, upload, verify, and clean Phase 2 data (EyeInTheSky_Next/data & EITS-demo-drive-20261106)."""
from __future__ import annotations

import hashlib
import json
import subprocess
import time
from pathlib import Path

DATA_ROOT = Path("/Users/m1/Documents/EyeInTheSky_Next/data")
DEMO_ROOT = Path("/Users/m1/Documents/EITS-demo-drive-20261106")
STAGING_DIR = Path("/Users/m1/Documents/EITS-upload-staging-phase2")
AI_DS_DIR = Path(
    "/Users/m1/Library/Mobile Documents/com~apple~CloudDocs/Documents/SoC_Camera_AI/AI/datasets"
)
FOLDER_ID = "1V9R8GfWYUHtXU9jLgEYORG3qJTfcF6dx"
MANIFEST_DRIVE_ID = "1uDwuS15lulwHxOkz_41iTtlnD5kJt1Ft"
SHA_DRIVE_ID = "19Dt5wM8TiitPsY0HDEBzZ-XJW5A5-sYk"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while chunk := f.read(8 * 1024 * 1024):
            h.update(chunk)
    return h.hexdigest()


def list_drive() -> list[dict]:
    for attempt in range(1, 11):
        proc = subprocess.run(
            ["gdrive", "readonly", "ls", FOLDER_ID, "--max", "200", "--json"],
            text=True,
            capture_output=True,
        )
        if proc.returncode == 0:
            return json.loads(proc.stdout)
        print(f"  [WARN] list_drive attempt {attempt}/10 failed: {proc.stderr.strip()}", flush=True)
        time.sleep(5 * attempt)
    raise RuntimeError("list_drive failed after 10 attempts")


def upload_and_verify(pkg_path: Path, expected_bytes: int) -> str:
    for attempt in range(1, 11):
        items = list_drive()
        for x in items:
            if x.get("name") == pkg_path.name and int(x.get("size", -1)) == expected_bytes:
                print(f"[SKIP] {pkg_path.name} already on Drive ({expected_bytes} B, ID {x['id']})", flush=True)
                return x["id"]

        print(f"[UPLOAD attempt {attempt}/10] {pkg_path.name} ({expected_bytes} B) -> Drive...", flush=True)
        proc = subprocess.run(
            ["gdrive", "mutate", "upload", str(pkg_path), "--parent", FOLDER_ID, "--json"],
            text=True,
            capture_output=True,
        )
        if proc.returncode == 0:
            print(f"  {proc.stdout.strip()}", flush=True)
            items = list_drive()
            for x in items:
                if x.get("name") == pkg_path.name and int(x.get("size", -1)) == expected_bytes:
                    print(f"[VERIFIED] {pkg_path.name} matches {expected_bytes} B on Drive (ID {x['id']}).", flush=True)
                    return x["id"]
        else:
            print(f"  [WARN] Upload attempt {attempt}/10 failed: {proc.stderr.strip() or proc.stdout.strip()}", flush=True)
        time.sleep(6 * attempt)

    raise RuntimeError(f"Post-upload verification failed after 10 attempts for {pkg_path.name}")


def force_rmtree(path: Path) -> None:
    if path.exists():
        subprocess.run(["chmod", "-R", "u+w", str(path)], check=False)
        subprocess.run(["rm", "-rf", "--", str(path)], check=True)


def save_manifests(existing_by_name: dict[str, dict], status: str) -> None:
    manifest_path = AI_DS_DIR / "UPLOAD_MANIFEST.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    all_pkgs = sorted(existing_by_name.values(), key=lambda x: x["bytes"])
    manifest["packages"] = all_pkgs
    manifest["total_packages"] = len(all_pkgs)
    manifest["total_bytes"] = sum(p["bytes"] for p in all_pkgs)
    manifest["total_gib"] = round(manifest["total_bytes"] / (1024 ** 3), 3)
    manifest["upload_status"] = status
    manifest_path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    sha_path = AI_DS_DIR / "SHA256SUMS.txt"
    sha_path.write_text("".join(f"{p['sha256']}  {p['name']}\n" for p in all_pkgs), encoding="utf-8")


def main() -> None:
    manifest_path = AI_DS_DIR / "UPLOAD_MANIFEST.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    existing_by_name = {p["name"]: p for p in manifest["packages"]}

    # Record pkg 12 which already uploaded & verified in previous run (ID 1CViHgJRgrowoIcvFMNfUWou50Y2uGLi0, 639129600 B)
    items = list_drive()
    for x in items:
        if x.get("name") == "12_raw_video_IMG_4148_dev.tar" and int(x.get("size", -1)) == 639129600:
            if "12_raw_video_IMG_4148_dev.tar" not in existing_by_name:
                # Compute tar sha256 if still present or from source IMG_4148.MOV tar
                pkg12_tar = STAGING_DIR / "12_raw_video_IMG_4148_dev.tar"
                if not pkg12_tar.is_file():
                    import tarfile
                    img4148 = DATA_ROOT / "raw" / "scnn_video_development_v1" / "IMG_4148.MOV"
                    with tarfile.open(pkg12_tar, "w") as tf:
                        tf.add(img4148, arcname="EyeInTheSky_Next/data/raw/scnn_video_development_v1/IMG_4148.MOV", recursive=False)
                dig12 = sha256_file(pkg12_tar)
                pkg12_tar.unlink()
                existing_by_name["12_raw_video_IMG_4148_dev.tar"] = {
                    "name": "12_raw_video_IMG_4148_dev.tar",
                    "bytes": 639129600,
                    "sha256": dig12,
                    "file_count": 1,
                    "description": "Raw development street video IMG_4148.MOV (15 min, 720p30)",
                    "gdrive_file_id": x["id"],
                }
                save_manifests(existing_by_name, "PHASE2_IN_PROGRESS")

    remaining = [
        (
            STAGING_DIR / "14_demo_submission_videos_and_reports.tar",
            3442,
            "Final demo submission videos, violation reel, InnoWorks/ViMach deliverables & reports",
        ),
        (
            STAGING_DIR / "11_internal_rc3_and_curated_datasets.tar",
            118743,
            "Internal EyeInTheSky_Next/data: annotation_workspace, rc3 curated datasets, manifests, local_source_v1",
        ),
        (
            STAGING_DIR / "13_raw_video_IMG_4150_holdout.tar",
            1,
            "Raw project holdout street video IMG_4150.MOV",
        ),
    ]

    for pkg_path, fcnt, desc in remaining:
        if pkg_path.name in existing_by_name and any(
            x.get("name") == pkg_path.name and int(x.get("size", -1)) == existing_by_name[pkg_path.name]["bytes"]
            for x in list_drive()
        ):
            print(f"[ALREADY RECORDED] {pkg_path.name}", flush=True)
            if pkg_path.exists():
                pkg_path.unlink()
            continue

        sz = pkg_path.stat().st_size
        print(f"Computing SHA-256 for {pkg_path.name} ({sz} B)...", flush=True)
        dig = sha256_file(pkg_path)
        fid = upload_and_verify(pkg_path, sz)
        existing_by_name[pkg_path.name] = {
            "name": pkg_path.name,
            "bytes": sz,
            "sha256": dig,
            "file_count": fcnt,
            "description": desc,
            "gdrive_file_id": fid,
        }
        save_manifests(existing_by_name, "PHASE2_IN_PROGRESS")
        pkg_path.unlink()

    save_manifests(existing_by_name, "PHASE1_AND_PHASE2_VERIFIED_AND_LOCAL_CLEANED")

    for doc_id, fpath in [
        (MANIFEST_DRIVE_ID, AI_DS_DIR / "UPLOAD_MANIFEST.json"),
        (SHA_DRIVE_ID, AI_DS_DIR / "SHA256SUMS.txt"),
    ]:
        for attempt in range(1, 6):
            proc = subprocess.run(["gdrive", "mutate", "update", doc_id, str(fpath)])
            if proc.returncode == 0:
                break
            time.sleep(5 * attempt)

    # Final local cleanup after 100% Drive verification
    for d in (STAGING_DIR, DATA_ROOT, DEMO_ROOT):
        if d.exists():
            print(f"Cleaning verified directory: {d}", flush=True)
            force_rmtree(d)

    print("ALL PHASE 2 PACKAGES UPLOADED, VERIFIED, AND LOCAL DIRECTORIES CLEANED!", flush=True)


if __name__ == "__main__":
    main()
