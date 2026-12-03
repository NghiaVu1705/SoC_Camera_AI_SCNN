"""GPU Teacher Knowledge Distillation generators for Coarse (YOLO) and Helmet (ConvNeXt).

Strictly operates ONLY on internal_train split — NEVER touches internal_validation or public_test.
"""
from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image
import torch
from torch import nn
from torch.nn import functional as F
from torch.utils.data import DataLoader, Dataset

from software.public_data.encoders import HELMET_CLASSES, decode_rgb
from .datasets_aug import _load_records

# COCO vehicle class IDs in Ultralytics YOLO models
YOLO_VEHICLE_CLASSES = {1: "bicycle", 2: "car", 3: "motorcycle", 5: "bus", 7: "truck"}


def generate_coarse_teacher_preds(
    built_dir: str | Path,
    out_path: str | Path,
    *,
    model_name: str = "yolo11l.pt",
    device: str = "cuda",
    batch_size: int = 32,
    imgsz: int = 640,
    conf: float = 0.25,
) -> Path:
    """Run a strong pretrained YOLO teacher ONCE on internal_train coarse images and cache predictions."""
    out = Path(out_path)
    if out.is_file():
        print(f"[Teacher-Coarse] Using existing cache: {out}", flush=True)
        return out

    from ultralytics import YOLO  # installed on Colab

    built = Path(built_dir)
    root, rows = _load_records(built, "perception_coarse", "internal_train")
    print(f"[Teacher-Coarse] Running {model_name} on {len(rows)} internal_train images...", flush=True)

    teacher = YOLO(model_name)
    preds: dict[str, list[dict[str, Any]]] = {}

    for start in range(0, len(rows), batch_size):
        chunk = rows[start:start + batch_size]
        paths = [str(root / r["image"]["path"]) for r in chunk]
        results = teacher.predict(
            paths,
            imgsz=imgsz,
            conf=conf,
            classes=list(YOLO_VEHICLE_CLASSES.keys()),
            device=device,
            half=(device.startswith("cuda")),
            verbose=False,
        )
        for row, res in zip(chunk, results):
            boxes_out: list[dict[str, Any]] = []
            if res.boxes is not None and len(res.boxes) > 0:
                xyxy = res.boxes.xyxy.cpu().numpy()
                confs = res.boxes.conf.cpu().numpy()
                clss = res.boxes.cls.cpu().numpy().astype(int)
                for b, s, c in zip(xyxy, confs, clss):
                    if c in YOLO_VEHICLE_CLASSES:
                        boxes_out.append({
                            "bbox": [float(b[0]), float(b[1]), float(b[2]), float(b[3])],
                            "score": float(s),
                            "subtype": YOLO_VEHICLE_CLASSES[int(c)],
                        })
            preds[row["sample_id"]] = boxes_out
        if (start // batch_size) % 50 == 0:
            print(f"  [Teacher-Coarse] {min(start + batch_size, len(rows))}/{len(rows)} images", flush=True)

    out.parent.mkdir(parents=True, exist_ok=True)
    torch.save(preds, out)
    print(f"[Teacher-Coarse] Saved {len(preds)} teacher prediction records to {out}", flush=True)
    return out


class _HelmetTeacherDataset(Dataset):
    """224x224 ImageNet-normalized head crop dataset for training ConvNeXt-Small teacher."""

    def __init__(self, items: list[dict[str, Any]], augment: bool) -> None:
        self.items = items
        self.augment = augment
        self.mean = torch.tensor([0.485, 0.456, 0.406]).view(3, 1, 1)
        self.std = torch.tensor([0.229, 0.224, 0.225]).view(3, 1, 1)

    def __len__(self) -> int:
        return len(self.items)

    def __getitem__(self, idx: int) -> tuple[torch.Tensor, int, str]:
        rng = np.random.default_rng()
        it = self.items[idx]
        pixels, _ = decode_rgb(it["path"].read_bytes())
        h, w = pixels.shape[:2]
        x1, y1, x2, y2 = [int(v) for v in it["bbox"]]
        if self.augment:
            bw, bh = max(4, x2 - x1), max(4, y2 - y1)
            nx1 = max(0, x1 + int(round(rng.uniform(-0.12, 0.12) * bw)))
            ny1 = max(0, y1 + int(round(rng.uniform(-0.12, 0.12) * bh)))
            nx2 = min(w, x2 + int(round(rng.uniform(-0.12, 0.12) * bw)))
            ny2 = min(h, y2 + int(round(rng.uniform(-0.12, 0.12) * bh)))
            if nx2 - nx1 >= 8 and ny2 - ny1 >= 8:
                x1, y1, x2, y2 = nx1, ny1, nx2, ny2
        crop = Image.fromarray(pixels[y1:y2, x1:x2]).resize((224, 224), Image.BILINEAR)
        if self.augment and rng.random() < 0.5:
            crop = crop.transpose(Image.FLIP_LEFT_RIGHT)
        arr = np.asarray(crop, dtype=np.float32) / 255.0
        t = torch.from_numpy(arr.transpose(2, 0, 1))
        t = (t - self.mean) / self.std
        return t, int(it["label"]), it["id"]


def train_and_export_helmet_teacher_logits(
    built_dir: str | Path,
    out_path: str | Path,
    *,
    rc3_records_path: str | Path | None = None,
    rc3_root: str | Path | None = None,
    device: str = "cuda",
    epochs: int = 12,
    batch_size: int = 64,
    workers: int = 4,
) -> Path:
    """Fine-tune pretrained ConvNeXt-Small on helmet internal_train and export soft logits for student KD."""
    out = Path(out_path)
    if out.is_file():
        print(f"[Teacher-Helmet] Using existing logits cache: {out}", flush=True)
        return out

    from torchvision.models import ConvNeXt_Small_Weights, convnext_small

    root, pub_rows = _load_records(Path(built_dir), "helmet_roi96", "internal_train")
    items: list[dict[str, Any]] = [
        {
            "id": r["sample_id"],
            "path": root / r["image"]["path"],
            "bbox": r["annotation"]["crop_bbox"],
            "label": HELMET_CLASSES[r["annotation"]["label"]],
        }
        for r in pub_rows
    ]
    if rc3_records_path is not None and rc3_root is not None and Path(rc3_records_path).is_file():
        rc3_base = Path(rc3_root)
        with Path(rc3_records_path).open("r", encoding="utf-8") as f:
            for line in f:
                if not line.strip():
                    continue
                r = json.loads(line)
                if r.get("graph_id") != "helmet_roi96" or r.get("split") != "internal_train":
                    continue
                if r["image"].get("source_id") != "next_project":
                    continue
                rel = r["image"].get("path") or r["image"].get("relative_path") or ""
                full = rc3_base / rel
                lbl = r["annotation"].get("label")
                if full.is_file() and lbl in HELMET_CLASSES:
                    items.append({
                        "id": f"rc3:{r['sample_id']}",
                        "path": full,
                        "bbox": r["annotation"]["crop_bbox"],
                        "label": HELMET_CLASSES[lbl],
                    })

    print(f"[Teacher-Helmet] Fine-tuning ConvNeXt-Small on {len(items)} internal_train crops...", flush=True)
    teacher = convnext_small(weights=ConvNeXt_Small_Weights.DEFAULT)
    in_f = teacher.classifier[2].in_features
    teacher.classifier[2] = nn.Linear(in_f, 3)
    teacher.to(device)

    ds_train = _HelmetTeacherDataset(items, augment=True)
    dl_train = DataLoader(ds_train, batch_size=batch_size, shuffle=True, num_workers=workers, pin_memory=True)

    opt = torch.optim.AdamW(teacher.parameters(), lr=1.5e-4, weight_decay=1e-2)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=epochs)
    cw = torch.tensor([1.0, 2.0, 1.0], device=device)
    use_amp = device.startswith("cuda")
    amp_dtype = torch.bfloat16 if (use_amp and torch.cuda.is_bf16_supported()) else torch.float16

    teacher.train()
    for ep in range(1, epochs + 1):
        loss_sum, n_sum = 0.0, 0
        for x, y, _ in dl_train:
            x, y = x.to(device, non_blocking=True), y.to(device, non_blocking=True)
            opt.zero_grad(set_to_none=True)
            with torch.amp.autocast("cuda", dtype=amp_dtype, enabled=use_amp):
                logits = teacher(x)
                loss = F.cross_entropy(logits, y, weight=cw, label_smoothing=0.05)
            loss.backward()
            torch.nn.utils.clip_grad_norm_(teacher.parameters(), 2.0)
            opt.step()
            loss_sum += float(loss.detach()) * x.shape[0]
            n_sum += x.shape[0]
        sched.step()
        print(f"  [Teacher-Helmet] Epoch {ep}/{epochs}: loss={loss_sum / max(1, n_sum):.4f}", flush=True)

    # Export clean soft logits (flip-averaged TTA on train items)
    teacher.eval()
    ds_eval = _HelmetTeacherDataset(items, augment=False)
    dl_eval = DataLoader(ds_eval, batch_size=batch_size, shuffle=False, num_workers=workers, pin_memory=True)
    logits_map: dict[str, list[float]] = {}
    with torch.no_grad():
        for x, _, ids in dl_eval:
            x = x.to(device, non_blocking=True)
            with torch.amp.autocast("cuda", dtype=amp_dtype, enabled=use_amp):
                l1 = teacher(x)
                l2 = teacher(torch.flip(x, dims=[-1]))
                avg = 0.5 * (l1.float() + l2.float())
            for sid, vec in zip(ids, avg.cpu().tolist()):
                logits_map[sid] = vec

    out.parent.mkdir(parents=True, exist_ok=True)
    torch.save(logits_map, out)
    print(f"[Teacher-Helmet] Saved {len(logits_map)} teacher logits to {out}", flush=True)
    return out
