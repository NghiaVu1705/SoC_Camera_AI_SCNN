#!/usr/bin/env python3
"""Build the standalone Colab code tarball (eits_upgrade_v2_code.tar.gz) and
1-click Google Colab Notebook (EITS_Train_Upgrade_v2_Colab.ipynb).

Packages:
  - software/{__init__.py, contract_resources.py, ml/, training/, public_data/, hardware/, evaluation/, upgrade_v2/}
  - configs/ (exact unmodified JSONs so all SHA-256 contract pins pass)
  - All pinned oracle/reference scripts & RTL files named in configs/dev/scnn_numeric_packages_v1.json
    so quant_public verify (7 RTL scalar oracles + official IntegerGraphModel) passes 100% standalone.
"""
from __future__ import annotations

import hashlib
import json
import tarfile
from pathlib import Path
from typing import Any

NEXT_ROOT = Path("/Users/m1/Documents/EyeInTheSky_Next")
UPGRADE_DIR = Path(__file__).resolve().parent
DIST_DIR = UPGRADE_DIR / "dist"

SOFTWARE_SUBDIRS = ("ml", "training", "public_data", "hardware", "evaluation")
SOFTWARE_FILES = ("__init__.py", "contract_resources.py")
UPGRADE_FILES = (
    "__init__.py",
    "rep_model.py",
    "losses.py",
    "datasets_aug.py",
    "teachers.py",
    "train_all.py",
    "export_qat.py",
    "test_upgrade_v2.py",
)


def _should_skip(path: Path) -> bool:
    parts = set(path.parts)
    if "__pycache__" in parts or ".DS_Store" in parts:
        return True
    if path.suffix in (".pyc", ".pyo"):
        return True
    return False


def build_code_tarball(out_tar: Path) -> dict[str, Any]:
    out_tar.parent.mkdir(parents=True, exist_ok=True)
    added: set[str] = set()

    def _add_file(tf: tarfile.TarFile, src: Path, arcname: str) -> None:
        if arcname in added or _should_skip(src):
            return
        if not src.is_file():
            raise FileNotFoundError(f"Expected file missing: {src}")
        tf.add(src, arcname=arcname, recursive=False)
        added.add(arcname)

    def _add_tree(tf: tarfile.TarFile, src_dir: Path, arc_prefix: str) -> None:
        for p in sorted(src_dir.rglob("*")):
            if p.is_file() and not _should_skip(p):
                rel = p.relative_to(src_dir).as_posix()
                _add_file(tf, p, f"{arc_prefix}/{rel}")

    with tarfile.open(out_tar, "w:gz") as tf:
        # 1. Exact unmodified configs/
        _add_tree(tf, NEXT_ROOT / "configs", "configs")

        # 2. software/ top-level files + required subpackages
        # Ensure software/__init__.py exists (create empty if repo relies on namespace package)
        sw_init = NEXT_ROOT / "software" / "__init__.py"
        if sw_init.is_file():
            _add_file(tf, sw_init, "software/__init__.py")
        else:
            import io
            info = tarfile.TarInfo(name="software/__init__.py")
            info.size = 0
            tf.addfile(info, io.BytesIO(b""))
            added.add("software/__init__.py")

        for fname in SOFTWARE_FILES:
            p = NEXT_ROOT / "software" / fname
            if p.is_file():
                _add_file(tf, p, f"software/{fname}")

        for sub in SOFTWARE_SUBDIRS:
            _add_tree(tf, NEXT_ROOT / "software" / sub, f"software/{sub}")

        # 3. upgrade_v2 package from SoC_Camera_AI/AI/code/upgrade_v2
        for fname in UPGRADE_FILES:
            _add_file(tf, UPGRADE_DIR / fname, f"software/upgrade_v2/{fname}")

        # 4. Every pinned source file in configs/dev/scnn_numeric_packages_v1.json (scripts/* & hardware/fpga/rtl/*)
        pkg_json = json.loads((NEXT_ROOT / "configs/dev/scnn_numeric_packages_v1.json").read_text(encoding="utf-8"))
        pinned_paths: set[str] = set()
        for pkg in pkg_json["packages"]:
            for k in ("oracle_sources", "hardware_contract_sources"):
                for s in pkg[k]:
                    pinned_paths.add(s["path"])
            pinned_paths.add(pkg["preprocessing"]["source"]["path"])
            pinned_paths.add(pkg["head_order_source"]["path"])
        for rel in sorted(pinned_paths):
            _add_file(tf, NEXT_ROOT / rel, rel)

    digest = hashlib.sha256(out_tar.read_bytes()).hexdigest()
    size = out_tar.stat().st_size
    return {"path": str(out_tar), "files": len(added), "bytes": size, "sha256": digest}


def _md_cell(source: str) -> dict[str, Any]:
    return {
        "cell_type": "markdown",
        "metadata": {},
        "source": [line + "\n" for line in source.strip("\n").split("\n")],
    }


def _code_cell(source: str) -> dict[str, Any]:
    return {
        "cell_type": "code",
        "execution_count": None,
        "metadata": {},
        "outputs": [],
        "source": [line + "\n" for line in source.strip("\n").split("\n")],
    }


def build_colab_notebook(out_ipynb: Path) -> dict[str, Any]:
    out_ipynb.parent.mkdir(parents=True, exist_ok=True)

    cells = [
        _md_cell(
            """# EITS SCNN Upgrade v2 — Huấn luyện 4 Mô Hình INT8 SCNN (Tương Thích 100% FPGA RTL)

Notebook 1-click này huấn luyện, lượng tử hóa QAT/INT8, kiểm chứng bit-exact parity (`0` sai lệch với backend số nguyên & 7 RTL scalar oracle) và xuất trực tiếp **bundle_v3** + gói phần cứng **hw_handoff_v2** (`ROWS192`, `PARAM_G12`, `LIF_CFG2944`, `.hex32/.hex256/.hex2944`) cho **cả 4 mô hình SCNN**:

1. **Coarse A95 (`perception_coarse_dev_a95`)**: RepBN (3×3+1×1+Id+BN gập về 1 Conv2d) + CenterNet Gaussian Penalty-Reduced Focal Loss (xử lý dứt điểm lỗi interior-box FP) + tách riêng `motorcycle_flag` BCE + CIoU + IoU-aware peak + Mosaic/HFlip/Scale + **YOLO11l Knowledge Distillation**.
2. **Plate v1 (`plate_roi128x192_dev_v1`)**: RepBN + dữ liệu gấp 10 lần (`public_all_v6` 108,610 biển số, tăng trọng CCPD-Green ×4) + ROI jitter & HFlip + **Wing Loss** + Gaussian Focal.
3. **OCR v1 (`ocr_line32x160_dev_v1`)**: RepBN (`1×5 + 1×3 + 1×1 + Id + BN`) + `public_all_v6` (101,409 biển số, cân bằng chữ `F` & mã vùng) + **corner-jitter trước `rectify_quad`** + CTC + entropy reg + tiền xử lý P0 bit-exact.
4. **Helmet v1 (`helmet_roi96_dev_v1`)**: RepBN + **ConvNeXt-Small ImageNet Teacher KD** (TTA flip-averaged soft logits) + 2-stage traffic-domain fine-tune + Focal CE + MixUp + Random Erasing.

### Hướng dẫn chạy trên Google AI Ultra (A100 / L4)
1. Chọn **Runtime → Change runtime type → Hardware accelerator: `A100 GPU`** (khuyến nghị, tổng thời gian ~2.5–4 giờ; hoặc `L4 GPU` ~4–6 giờ) và bật **High-RAM**.
2. Nhấn **Runtime → Run all** (hoặc chạy từng cell 1 → 5).
3. Mọi checkpoint, báo cáo so sánh `BEFORE_VS_AFTER_SUMMARY.md`, `bundle_v3/` và `hw_handoff_v2/` đều được lưu tự động trực tiếp vào thư mục `Dataset-SCNN-Camera-AI/upgrade_v2_outputs/` trên Google Drive (hỗ trợ `--resume` an toàn nếu ngắt phiên)."""
        ),
        _code_cell(
            """#@title Cell 1: Kiểm tra GPU/RAM/SSD & Mount Google Drive + Tìm thư mục Dataset-SCNN-Camera-AI
import os
import subprocess
from pathlib import Path
from google.colab import drive

print("=== GPU & System Resources ===")
subprocess.run(["nvidia-smi"], check=False)
subprocess.run(["df", "-h", "/content"], check=False)

drive.mount("/content/drive", force_remount=False)

# Tự động tìm thư mục chứa UPLOAD_MANIFEST.json và eits_upgrade_v2_code.tar.gz trên Drive
CANDIDATE_ROOTS = [
    Path("/content/drive/MyDrive/Dataset-SCNN-Camera-AI"),
    Path("/content/drive/MyDrive"),
    Path("/content/drive/Shareddrives"),
]

DRIVE_DIR = None
for root in CANDIDATE_ROOTS:
    if not root.exists():
        continue
    if (root / "eits_upgrade_v2_code.tar.gz").is_file() and (root / "UPLOAD_MANIFEST.json").is_file():
        DRIVE_DIR = root
        break
    for hit in root.rglob("eits_upgrade_v2_code.tar.gz"):
        if (hit.parent / "UPLOAD_MANIFEST.json").is_file():
            DRIVE_DIR = hit.parent
            break
    if DRIVE_DIR is not None:
        break

if DRIVE_DIR is None:
    raise FileNotFoundError(
        "Không tìm thấy thư mục chứa 'eits_upgrade_v2_code.tar.gz' và 'UPLOAD_MANIFEST.json' trên Google Drive! "
        "Hãy kiểm tra lại đường dẫn thư mục Dataset-SCNN-Camera-AI trong MyDrive."
    )

OUT_ROOT = DRIVE_DIR / "upgrade_v2_outputs"
OUT_ROOT.mkdir(parents=True, exist_ok=True)
print(f"\\n[OK] DRIVE_DIR = {DRIVE_DIR}")
print(f"[OK] OUT_ROOT  = {OUT_ROOT}")"""
        ),
        _code_cell(
            """#@title Cell 2: Giải nén Code + Datasets (01-11) ra SSD cục bộ /content & Cài ultralytics
import json
import os
import subprocess
import tarfile
import time
from pathlib import Path

REPO_DIR = Path("/content/eits_repo")
PUB_DIR = Path("/content/EITS-public-datasets")
NEXT_DATA_DIR = Path("/content/EyeInTheSky_Next/data")

# 1. Giải nén code bundle
if not (REPO_DIR / "software/upgrade_v2/train_all.py").is_file():
    REPO_DIR.mkdir(parents=True, exist_ok=True)
    print(f"Extracting {DRIVE_DIR / 'eits_upgrade_v2_code.tar.gz'} -> {REPO_DIR} ...", flush=True)
    with tarfile.open(DRIVE_DIR / "eits_upgrade_v2_code.tar.gz", "r:gz") as tf:
        tf.extractall(REPO_DIR)
else:
    print(f"[Skip] Code already extracted at {REPO_DIR}")

# 2. Giải nén 11 gói dataset huấn luyện (KHÔNG giải nén video 12, 13 holdout, 14 demo)
PUBLIC_PACKAGES = [
    "01_metadata_and_scripts.tar.gz",
    "02_built_manifests_v2_v3_v6.tar.gz",
    "03_shravya11_bike_helmet_clean.tar",
    "04_hf_alirahman08_motorcycle_clean.tar",
    "05_deboniz_helmet_clean.tar",
    "06_ccpd2020_green_clean.tar",
    "07_helmet_myanmar_osf_clean.tar",
    "08_dhakaai_clean.tar",
    "09_coco2017_vehicle_subset_clean.tar",
    "10_ccpd2019_used_subset_clean.tar",
]
INTERNAL_PACKAGE = "11_internal_rc3_and_curated_datasets.tar"

PUB_DIR.mkdir(parents=True, exist_ok=True)
NEXT_DATA_DIR.mkdir(parents=True, exist_ok=True)
MARKERS = Path("/content/.extract_markers")
MARKERS.mkdir(parents=True, exist_ok=True)

def smart_extract(archive_path: Path, default_dest: Path, top_prefix: str) -> None:
    marker = MARKERS / f"{archive_path.name}.done"
    if marker.is_file():
        print(f"  [Skip] {archive_path.name}", flush=True)
        return
    if not archive_path.is_file():
        raise FileNotFoundError(f"Missing dataset archive on Drive: {archive_path}")
    t0 = time.time()
    mode = "r:gz" if archive_path.name.endswith(".gz") else "r:"
    with tarfile.open(archive_path, mode) as tf:
        first = tf.next()
        first_name = first.name.lstrip("./") if first else ""
    dest = default_dest.parent if first_name.startswith(top_prefix + "/") else default_dest
    dest.mkdir(parents=True, exist_ok=True)
    # Dùng tar CLI để giải nén siêu nhanh trên SSD
    flag = "-xzf" if archive_path.name.endswith(".gz") else "-xf"
    subprocess.run(["tar", flag, str(archive_path), "-C", str(dest)], check=True)
    marker.write_text("ok\\n")
    print(f"  [OK] {archive_path.name} -> {dest} ({time.time()-t0:.1f}s)", flush=True)

print("\\nExtracting public datasets (01..10) to local SSD...", flush=True)
for pkg in PUBLIC_PACKAGES:
    smart_extract(DRIVE_DIR / pkg, PUB_DIR, "EITS-public-datasets")

print("\\nExtracting internal curated/rc3 datasets (11) to local SSD...", flush=True)
if (DRIVE_DIR / INTERNAL_PACKAGE).is_file():
    smart_extract(DRIVE_DIR / INTERNAL_PACKAGE, NEXT_DATA_DIR, "data")
else:
    print("  [Warn] Optional package 11 not found; proceeding with public_all_v6 only.")

# 3. Tạo symlink chuẩn để giữ nguyên 100% SHA-256 config.json của _built/public_all_v{2,3,6}
os.makedirs("/Users/m1/Documents/EyeInTheSky_Next", exist_ok=True)
for link, target in [
    ("/Users/m1/Documents/EITS-public-datasets", str(PUB_DIR)),
    ("/Users/m1/Documents/EyeInTheSky_Next/data", str(NEXT_DATA_DIR)),
    (str(REPO_DIR / "data"), str(NEXT_DATA_DIR)),
]:
    if os.path.islink(link) or os.path.exists(link):
        if os.path.islink(link):
            os.unlink(link)
    if not os.path.exists(link):
        os.symlink(target, link)

# 4. Xác minh đường dẫn ảnh thật trên đĩa cho v2, v3, v6
for v in ("public_all_v2", "public_all_v3", "public_all_v6"):
    bdir = PUB_DIR / "_built" / v
    cfg = json.loads((bdir / "config.json").read_text())
    root = Path(cfg["root"])
    seen_ds = {}
    with (bdir / cfg["records"]["path"]).open() as f:
        for line in f:
            r = json.loads(line)
            ds = r["dataset"]
            if ds not in seen_ds:
                img_p = root / r["image"]["path"]
                assert img_p.is_file(), f"Missing image {img_p} from {v}/{ds}!"
                seen_ds[ds] = str(img_p)
    print(f"[VERIFIED] {v}: {len(seen_ds)} datasets resolved cleanly ({sorted(seen_ds.keys())})")

# Tìm file rc3 helmet nếu có
RC3_RECORDS = None
for cand in sorted(NEXT_DATA_DIR.rglob("*records*.jsonl")):
    if "rc3" in str(cand).lower() or "pilot" in str(cand).lower():
        RC3_RECORDS = cand
        break
print(f"[INFO] RC3 records = {RC3_RECORDS}")

# 5. Cài đặt ultralytics (cho YOLO11l Teacher Distillation) không ghi đè PyTorch CUDA của Colab
subprocess.run(["pip", "install", "-q", "ultralytics"], check=True)
print("\\n[READY] Môi trường Colab đã sẵn sàng!")"""
        ),
        _code_cell(
            """#@title Cell 3: Self-Test (RepBN Folding + INT8 Bit-Exact Parity + 7 RTL Oracles + hw_handoff)
import os
import subprocess
import sys

env = {**os.environ, "PYTHONPATH": "/content/eits_repo"}
subprocess.run(
    [sys.executable, "-B", "-m", "software.upgrade_v2.test_upgrade_v2"],
    cwd="/content/eits_repo",
    env=env,
    check=True,
)"""
        ),
        _code_cell(
            """#@title Cell 4: Huấn luyện 4 Mô Hình Nâng Cấp (RepBN + KD + EMA + Auto-Resume lên Drive)
import os
import subprocess
import sys

# --- Cấu hình huấn luyện (có thể giữ mặc định cho A100 / L4) ---
TASK = "all"              # "all" hoặc "coarse" | "plate" | "ocr" | "helmet"
COARSE_EPOCHS = 90        # ~75-100 phút trên A100
PLATE_EPOCHS = 35         # ~30-45 phút trên A100 (108k biển số)
OCR_EPOCHS = 35           # ~25-35 phút trên A100 (101k biển số)
HELMET_STAGE1 = 50        # ~15 phút trên A100 (bao gồm train ConvNeXt-Small teacher)
HELMET_STAGE2 = 25        # ~5 phút trên A100 (traffic domain fine-tune)
WORKERS = 6
USE_TEACHER = True
RESUME = True             # An toàn nếu Colab bị ngắt giữa chừng -> chạy lại sẽ tiếp tục

TRAIN_OUT = OUT_ROOT / "train"
cmd = [
    sys.executable, "-B", "-m", "software.upgrade_v2.train_all",
    "--task", TASK,
    "--built-v2", "/content/EITS-public-datasets/_built/public_all_v2",
    "--built-v3", "/content/EITS-public-datasets/_built/public_all_v3",
    "--built-v6", "/content/EITS-public-datasets/_built/public_all_v6",
    "--out-dir", str(TRAIN_OUT),
    "--device", "cuda",
    "--workers", str(WORKERS),
    "--coarse-epochs", str(COARSE_EPOCHS),
    "--plate-epochs", str(PLATE_EPOCHS),
    "--ocr-epochs", str(OCR_EPOCHS),
    "--helmet-stage1-epochs", str(HELMET_STAGE1),
    "--helmet-stage2-epochs", str(HELMET_STAGE2),
]
if RC3_RECORDS is not None:
    cmd += ["--rc3-records", str(RC3_RECORDS), "--rc3-root", "/content/EyeInTheSky_Next"]
if not USE_TEACHER:
    cmd.append("--no-teacher")
if RESUME:
    cmd.append("--resume")

print("$ " + " ".join(cmd), flush=True)
env = {**os.environ, "PYTHONPATH": "/content/eits_repo", "PYTHONUNBUFFERED": "1"}
subprocess.run(cmd, cwd="/content/eits_repo", env=env, check=True)"""
        ),
        _code_cell(
            """#@title Cell 5: PTQ + CUDA QAT Fine-Tune, Đánh giá public_test, Xuất bundle_v3 & FPGA hw_handoff_v2
import json
import os
import subprocess
import sys
from IPython.display import Markdown, display

EXPORT_OUT = OUT_ROOT / "export_int8"
TRAIN_OUT = OUT_ROOT / "train"

cmd = [
    sys.executable, "-B", "-m", "software.upgrade_v2.export_qat",
    "--train-out", str(TRAIN_OUT),
    "--built-v2", "/content/EITS-public-datasets/_built/public_all_v2",
    "--built-v3", "/content/EITS-public-datasets/_built/public_all_v3",
    "--built-v6", "/content/EITS-public-datasets/_built/public_all_v6",
    "--out-dir", str(EXPORT_OUT),
    "--cal-rows", "256",
    "--qat-epochs", "4",
    "--device", "cuda",
    "--workers", "4",
    "--threads", "8",
]
if RC3_RECORDS is not None:
    cmd += ["--rc3-records", str(RC3_RECORDS), "--rc3-root", "/content/EyeInTheSky_Next"]

print("$ " + " ".join(cmd), flush=True)
env = {**os.environ, "PYTHONPATH": "/content/eits_repo", "PYTHONUNBUFFERED": "1"}
subprocess.run(cmd, cwd="/content/eits_repo", env=env, check=True)

# Hiển thị bảng kết quả Before vs After và B11 Verify Verdict
verify_path = EXPORT_OUT / "bundle_v3_verify.json"
if verify_path.is_file():
    ver = json.loads(verify_path.read_text())
    print("\\n=== B11 BUNDLE_V3 VERIFICATION VERDICT ===")
    print(json.dumps(ver["verdict"], indent=2))

summary_md = EXPORT_OUT / "BEFORE_VS_AFTER_SUMMARY.md"
if summary_md.is_file():
    display(Markdown(summary_md.read_text()))"""
        ),
    ]

    nb = {
        "nbformat": 4,
        "nbformat_minor": 5,
        "metadata": {
            "colab": {
                "name": "EITS_Train_Upgrade_v2_Colab.ipynb",
                "provenance": [],
                "gpuType": "A100",
                "machine_shape": "hm",
            },
            "kernelspec": {
                "name": "python3",
                "display_name": "Python 3",
            },
            "language_info": {
                "name": "python",
            },
            "accelerator": "GPU",
        },
        "cells": cells,
    }
    out_ipynb.write_text(json.dumps(nb, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    digest = hashlib.sha256(out_ipynb.read_bytes()).hexdigest()
    return {"path": str(out_ipynb), "bytes": out_ipynb.stat().st_size, "sha256": digest, "cells": len(cells)}


def main() -> None:
    DIST_DIR.mkdir(parents=True, exist_ok=True)
    tar_info = build_code_tarball(DIST_DIR / "eits_upgrade_v2_code.tar.gz")
    nb_info = build_colab_notebook(DIST_DIR / "EITS_Train_Upgrade_v2_Colab.ipynb")
    print(json.dumps({"tarball": tar_info, "notebook": nb_info}, indent=2))


if __name__ == "__main__":
    main()
