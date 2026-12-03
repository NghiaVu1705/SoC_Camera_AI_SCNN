#!/usr/bin/env python3
"""Unified CUDA/MPS trainer for all 4 EITS SCNN models (RepBN + upgraded losses + KD + EMA).

Outputs folded exact frozen DevGraphModel checkpoints ready for official evaluate_public,
quant_public (QAT + INT8 parity + bundle.bin), and hw_handoff (rows192/params_g12/lif_cfg2944).
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import time
from pathlib import Path
from typing import Any

import numpy as np
import torch
from torch import nn
from torch.nn import functional as F
from torch.utils.data import DataLoader

from software.public_data.evaluate_public import (
    measure,
    measure_coarse_objects,
    measure_plate_e2e,
)
from .datasets_aug import (
    CoarseUpgradedDataset,
    HelmetUpgradedDataset,
    OCRUpgradedDataset,
    PlateUpgradedDataset,
    collate_ocr,
)
from .losses import (
    CoarseCenterFocalCIoULoss,
    HelmetDistillLoss,
    OCRCTCLoss,
    PlateWingFocalLoss,
)
from .rep_model import ModelEMA, RepGraphModel
from .teachers import (
    generate_coarse_teacher_preds,
    train_and_export_helmet_teacher_logits,
)


def _save_folded(rep_model: RepGraphModel, out_pt: Path, *, box_encoding: str | None = None) -> dict[str, Any]:
    """Fold RepGraphModel -> frozen DevGraphModel, verify exact equivalence, and save state_dict."""
    dev_model = rep_model.export_to_dev_model(verify_tol=1e-3)
    out_pt.parent.mkdir(parents=True, exist_ok=True)
    state = {k: v.detach().cpu() for k, v in dev_model.state_dict().items()}
    torch.save(state, out_pt)
    digest = hashlib.sha256(out_pt.read_bytes()).hexdigest()
    if box_encoding is not None:
        rec = {
            "schema": "EITS_UPGRADE_V2_RUN_1",
            "graph_id": rep_model.graph_id,
            "box_encoding": box_encoding,
            "folded_state_sha256": digest,
        }
        (out_pt.parent / "direction_b_options.json").write_text(json.dumps(rec, indent=2) + "\n", encoding="utf-8")
    return {"path": str(out_pt), "sha256": digest}


def _amp_context(device: str):
    if device.startswith("cuda"):
        dtype = torch.bfloat16 if torch.cuda.is_bf16_supported() else torch.float16
        return torch.amp.autocast("cuda", dtype=dtype, enabled=True), (dtype == torch.float16)
    return torch.amp.autocast("cpu", enabled=False), False


# ==============================================================================
# 1. TRAIN COARSE (perception_coarse_dev_a95)
# ==============================================================================
def train_coarse(
    built_v3: Path,
    built_v2: Path,
    out_dir: Path,
    *,
    device: str = "cuda",
    epochs: int = 90,
    batch_size: int = 64,
    lr: float = 2e-3,
    workers: int = 6,
    use_teacher: bool = True,
    eval_every: int = 5,
    resume: bool = False,
) -> Path:
    out_dir.mkdir(parents=True, exist_ok=True)
    best_pt = out_dir / "best_coarse_a95_fp32.pt"
    done_flag = out_dir / "task_done.json"
    if resume and done_flag.exists() and best_pt.exists():
        print(f"[Coarse] Resume: already completed ({best_pt}), skipping.", flush=True)
        return best_pt

    teacher_cache = None
    if use_teacher:
        teacher_cache = generate_coarse_teacher_preds(
            built_v3, out_dir / "teacher_coarse_preds.pt", device=device
        )

    ds_train = CoarseUpgradedDataset(
        built_v3, "internal_train", augment=True, mosaic_prob=0.45,
        hflip_prob=0.5, scale_range=(0.6, 1.4), teacher_preds_path=teacher_cache,
    )

    def _make_loader() -> DataLoader:
        return DataLoader(
            ds_train, batch_size=batch_size, shuffle=True, num_workers=workers,
            pin_memory=device.startswith("cuda"), drop_last=True, persistent_workers=workers > 0,
        )

    dl_train = _make_loader()

    model = RepGraphModel("perception_coarse_dev_a95", use_rep_branches=True).to(device)
    ema = ModelEMA(model, decay=0.999)
    criterion = CoarseCenterFocalCIoULoss(
        hm_weight=1.0, ciou_weight=2.0, l1_weight=0.15, moto_weight=0.5,
        moto_pos_weight=2.0, rider_weight=0.6, head_weight=0.6,
        kd_hm_weight=0.5 if use_teacher else 0.0,
        kd_box_weight=0.5 if use_teacher else 0.0,
        use_iou_aware=True,
    )

    optimizer = torch.optim.AdamW(model.parameters(), lr=lr, weight_decay=2e-4)
    total_steps = epochs * len(dl_train)
    warmup_steps = min(500, max(50, len(dl_train) * 2))

    def lr_lambda(step: int) -> float:
        if step < warmup_steps:
            return float(step + 1) / float(warmup_steps)
        prog = (step - warmup_steps) / max(1, total_steps - warmup_steps)
        return 0.02 + 0.98 * 0.5 * (1.0 + math.cos(math.pi * prog))

    scheduler = torch.optim.lr_scheduler.LambdaLR(optimizer, lr_lambda)
    amp_ctx, use_scaler = _amp_context(device)
    scaler = torch.amp.GradScaler("cuda", enabled=use_scaler)

    best_ap = -1.0
    history: list[dict[str, Any]] = []
    start_ep = 1
    resume_ckpt = out_dir / "resume_state.pt"
    if resume and resume_ckpt.exists():
        ck = torch.load(resume_ckpt, map_location=device, weights_only=False)
        model.load_state_dict(ck["model"])
        ema.ema.load_state_dict(ck["ema"])
        ema.updates = int(ck.get("ema_updates", 0))
        optimizer.load_state_dict(ck["optimizer"])
        scheduler.load_state_dict(ck["scheduler"])
        best_ap = float(ck.get("best_ap", -1.0))
        history = list(ck.get("history", []))
        start_ep = int(ck["epoch"]) + 1
        print(f"[Coarse] Resumed from epoch {start_ep - 1} (best DEV600 AP50={best_ap:.4f})", flush=True)

    mosaic_off_epoch = int(epochs * 0.85)
    iou_aware_start_epoch = max(10, int(epochs * 0.25))
    mosaic_disabled = False
    if start_ep > mosaic_off_epoch:
        ds_train.mosaic_prob = 0.0
        dl_train = _make_loader()
        mosaic_disabled = True

    print(f"[Coarse] Training perception_coarse_dev_a95 ep {start_ep}..{epochs} ({len(ds_train)} images, bs={batch_size})...", flush=True)
    t0 = time.time()

    for ep in range(start_ep, epochs + 1):
        if ep > mosaic_off_epoch and not mosaic_disabled:
            ds_train.mosaic_prob = 0.0
            dl_train = _make_loader()   # refresh workers so forked copies observe mosaic_prob=0.0
            mosaic_disabled = True
        iou_aware = ep >= iou_aware_start_epoch
        model.train()
        ep_metrics: dict[str, float] = {}
        n_batches = 0

        for imgs, targets in dl_train:
            imgs = imgs.to(device, non_blocking=True)
            t_dev = {k: v.to(device, non_blocking=True) for k, v in targets.items()}
            t_out = None
            if use_teacher and bool(t_dev["t_veh_hm_valid"].any()):
                t_out = {
                    "veh_hm": t_dev["t_veh_hm"],
                    "veh_hm_valid": t_dev["t_veh_hm_valid"],
                    "veh_box": t_dev["t_veh_box"],
                    "veh_box_weight": t_dev["t_veh_box_weight"],
                }

            optimizer.zero_grad(set_to_none=True)
            with amp_ctx:
                outs = model(imgs)
                loss, m = criterion(outs, t_dev, iou_aware_active=iou_aware, teacher_outputs=t_out)

            if use_scaler:
                scaler.scale(loss).backward()
                scaler.unscale_(optimizer)
                torch.nn.utils.clip_grad_norm_(model.parameters(), 5.0)
                scaler.step(optimizer)
                scaler.update()
            else:
                loss.backward()
                torch.nn.utils.clip_grad_norm_(model.parameters(), 5.0)
                optimizer.step()

            scheduler.step()
            ema.update(model)
            for k, v in m.items():
                ep_metrics[k] = ep_metrics.get(k, 0.0) + v
            n_batches += 1

        avg_m = {k: round(v / max(1, n_batches), 4) for k, v in ep_metrics.items()}
        cur_lr = optimizer.param_groups[0]["lr"]
        print(
            f"[Coarse] Ep {ep:3d}/{epochs} ({time.time()-t0:6.1f}s) lr={cur_lr:.2e} "
            f"tot={avg_m['total']:.4f} v_hm={avg_m['veh_hm']:.4f} v_ciou={avg_m['veh_ciou']:.4f} "
            f"v_iou={avg_m['veh_iou']:.3f} moto={avg_m['moto_bce']:.4f}",
            flush=True,
        )

        if ep % eval_every == 0 or ep == epochs:
            tmp_pt = out_dir / "latest_coarse_a95_fp32.pt"
            _save_folded(ema.ema, tmp_pt, box_encoding="log")
            rep = measure_coarse_objects(
                built_v3, tmp_pt, "internal_validation", limit=600,
                device=device, graph="perception_coarse_dev_a95", box_encoding="log",
            )
            v_ap = float(rep["objects"]["vehicle"]["all"]["ap"] or 0.0)
            r_ap = float(rep["objects"]["rider"]["all"]["ap"] or 0.0)
            h_ap = float(rep["objects"]["head"]["all"]["ap"] or 0.0)
            m_acc = float(rep["objects"]["vehicle"]["motorcycle_flag_on_matched"]["accuracy"] or 0.0)
            print(
                f"  >>> [Coarse DEV600] ep={ep}: veh_AP50={v_ap:.4f} rider_AP50={r_ap:.4f} "
                f"head_AP50={h_ap:.4f} moto_acc={m_acc:.4f}",
                flush=True,
            )
            history.append({"epoch": ep, "train": avg_m, "dev600": {"veh_ap50": v_ap, "rider_ap50": r_ap, "head_ap50": h_ap, "moto_acc": m_acc}})
            if v_ap > best_ap:
                best_ap = v_ap
                _save_folded(ema.ema, best_pt, box_encoding="log")
                torch.save({"epoch": ep, "rep_state": ema.ema.state_dict(), "best_ap50": best_ap}, out_dir / "best_rep_ckpt.pt")
            torch.save(
                {"epoch": ep, "model": model.state_dict(), "ema": ema.ema.state_dict(), "ema_updates": ema.updates,
                 "optimizer": optimizer.state_dict(), "scheduler": scheduler.state_dict(), "best_ap": best_ap, "history": history},
                resume_ckpt,
            )
            (out_dir / "train_history.json").write_text(json.dumps(history, indent=2) + "\n", encoding="utf-8")

    done_flag.write_text(json.dumps({"best_pt": str(best_pt), "best_dev600_veh_ap50": best_ap}, indent=2) + "\n", encoding="utf-8")
    print(f"[Coarse DONE] Best DEV600 veh_AP50={best_ap:.4f} | Saved {best_pt}", flush=True)
    return best_pt


# ==============================================================================
# 2. TRAIN PLATE (plate_roi128x192_dev_v1)
# ==============================================================================
def train_plate(
    built_v6: Path,
    built_v2: Path,
    out_dir: Path,
    *,
    device: str = "cuda",
    epochs: int = 35,
    batch_size: int = 128,
    lr: float = 2.5e-3,
    workers: int = 6,
    eval_every: int = 5,
    resume: bool = False,
) -> Path:
    out_dir.mkdir(parents=True, exist_ok=True)
    best_pt = out_dir / "best_plate_fp32.pt"
    done_flag = out_dir / "task_done.json"
    if resume and done_flag.exists() and best_pt.exists():
        print(f"[Plate] Resume: already completed ({best_pt}), skipping.", flush=True)
        return best_pt

    ds_train = PlateUpgradedDataset(built_v6, "internal_train", augment=True, green_repeat=4)
    dl_train = DataLoader(
        ds_train, batch_size=batch_size, shuffle=True, num_workers=workers,
        pin_memory=device.startswith("cuda"), drop_last=True, persistent_workers=workers > 0,
    )

    model = RepGraphModel("plate_roi128x192_dev_v1", use_rep_branches=True).to(device)
    ema = ModelEMA(model, decay=0.999)
    criterion = PlateWingFocalLoss(hm_weight=1.0, corner_weight=4.0)
    optimizer = torch.optim.AdamW(model.parameters(), lr=lr, weight_decay=2e-4)
    total_steps = epochs * len(dl_train)
    warmup_steps = min(500, len(dl_train))

    def lr_lambda(step: int) -> float:
        if step < warmup_steps:
            return float(step + 1) / float(warmup_steps)
        prog = (step - warmup_steps) / max(1, total_steps - warmup_steps)
        return 0.02 + 0.98 * 0.5 * (1.0 + math.cos(math.pi * prog))

    scheduler = torch.optim.lr_scheduler.LambdaLR(optimizer, lr_lambda)
    amp_ctx, use_scaler = _amp_context(device)
    scaler = torch.amp.GradScaler("cuda", enabled=use_scaler)

    best_err = float("inf")
    history: list[dict[str, Any]] = []
    start_ep = 1
    resume_ckpt = out_dir / "resume_state.pt"
    if resume and resume_ckpt.exists():
        ck = torch.load(resume_ckpt, map_location=device, weights_only=False)
        model.load_state_dict(ck["model"])
        ema.ema.load_state_dict(ck["ema"])
        ema.updates = int(ck.get("ema_updates", 0))
        optimizer.load_state_dict(ck["optimizer"])
        scheduler.load_state_dict(ck["scheduler"])
        best_err = float(ck.get("best_err", float("inf")))
        history = list(ck.get("history", []))
        start_ep = int(ck["epoch"]) + 1
        print(f"[Plate] Resumed from epoch {start_ep - 1} (best DEV median={best_err:.3f}px)", flush=True)

    print(f"[Plate] Training plate_roi128x192_dev_v1 ep {start_ep}..{epochs} ({len(ds_train)} weighted samples, bs={batch_size})...", flush=True)
    t0 = time.time()

    for ep in range(start_ep, epochs + 1):
        model.train()
        ep_m: dict[str, float] = {}
        nb = 0
        for imgs, targets in dl_train:
            imgs = imgs.to(device, non_blocking=True)
            t_dev = {k: v.to(device, non_blocking=True) for k, v in targets.items()}
            optimizer.zero_grad(set_to_none=True)
            with amp_ctx:
                outs = model(imgs)
                loss, m = criterion(outs, t_dev)
            if use_scaler:
                scaler.scale(loss).backward()
                scaler.unscale_(optimizer)
                torch.nn.utils.clip_grad_norm_(model.parameters(), 5.0)
                scaler.step(optimizer)
                scaler.update()
            else:
                loss.backward()
                torch.nn.utils.clip_grad_norm_(model.parameters(), 5.0)
                optimizer.step()
            scheduler.step()
            ema.update(model)
            for k, v in m.items():
                ep_m[k] = ep_m.get(k, 0.0) + v
            nb += 1

        avg_m = {k: round(v / max(1, nb), 4) for k, v in ep_m.items()}
        print(f"[Plate] Ep {ep:2d}/{epochs} ({time.time()-t0:6.1f}s) tot={avg_m['total']:.4f} hm={avg_m['hm']:.4f} wing={avg_m['wing']:.4f} train_err_px={avg_m['corner_err_px']:.2f}", flush=True)

        if ep % eval_every == 0 or ep == epochs:
            tmp_pt = out_dir / "latest_plate_fp32.pt"
            _save_folded(ema.ema, tmp_pt)
            rep = measure_plate_e2e(built_v2, tmp_pt, None, "internal_validation", device=device)
            med_px = float(rep["argmax_corner_error_letterbox_px"]["median"])
            mean_px = float(rep["argmax_corner_error_letterbox_px"]["mean"])
            le4 = float(rep["argmax_corner_error_letterbox_px"]["share_le_4px"])
            print(f"  >>> [Plate DEV] ep={ep}: median={med_px:.3f}px mean={mean_px:.3f}px <=4px={le4:.3f}", flush=True)
            history.append({"epoch": ep, "train": avg_m, "dev": {"median_px": med_px, "mean_px": mean_px, "share_le_4px": le4}})
            if med_px < best_err:
                best_err = med_px
                _save_folded(ema.ema, best_pt)
            torch.save(
                {"epoch": ep, "model": model.state_dict(), "ema": ema.ema.state_dict(), "ema_updates": ema.updates,
                 "optimizer": optimizer.state_dict(), "scheduler": scheduler.state_dict(), "best_err": best_err, "history": history},
                resume_ckpt,
            )
            (out_dir / "train_history.json").write_text(json.dumps(history, indent=2) + "\n", encoding="utf-8")

    done_flag.write_text(json.dumps({"best_pt": str(best_pt), "best_dev_median_px": best_err}, indent=2) + "\n", encoding="utf-8")
    print(f"[Plate DONE] Best DEV median corner error={best_err:.3f}px", flush=True)
    return best_pt


# ==============================================================================
# 3. TRAIN OCR (ocr_line32x160_dev_v1)
# ==============================================================================
def train_ocr(
    built_v6: Path,
    built_v2: Path,
    out_dir: Path,
    *,
    device: str = "cuda",
    epochs: int = 35,
    batch_size: int = 128,
    lr: float = 2.5e-3,
    workers: int = 6,
    eval_every: int = 5,
    resume: bool = False,
) -> Path:
    out_dir.mkdir(parents=True, exist_ok=True)
    best_pt = out_dir / "best_ocr_fp32.pt"
    done_flag = out_dir / "task_done.json"
    if resume and done_flag.exists() and best_pt.exists():
        print(f"[OCR] Resume: already completed ({best_pt}), skipping.", flush=True)
        return best_pt

    ds_train = OCRUpgradedDataset(built_v6, "internal_train", augment=True, green_repeat=5)
    dl_train = DataLoader(
        ds_train, batch_size=batch_size, shuffle=True, num_workers=workers,
        pin_memory=device.startswith("cuda"), drop_last=True, collate_fn=collate_ocr,
        persistent_workers=workers > 0,
    )

    model = RepGraphModel("ocr_line32x160_dev_v1", use_rep_branches=True, dropout_p=0.1).to(device)
    ema = ModelEMA(model, decay=0.999)
    criterion = OCRCTCLoss(entropy_weight=0.005)
    optimizer = torch.optim.AdamW(model.parameters(), lr=lr, weight_decay=2e-4)
    total_steps = epochs * len(dl_train)
    warmup_steps = min(500, len(dl_train))

    def lr_lambda(step: int) -> float:
        if step < warmup_steps:
            return float(step + 1) / float(warmup_steps)
        prog = (step - warmup_steps) / max(1, total_steps - warmup_steps)
        return 0.02 + 0.98 * 0.5 * (1.0 + math.cos(math.pi * prog))

    scheduler = torch.optim.lr_scheduler.LambdaLR(optimizer, lr_lambda)
    amp_ctx, use_scaler = _amp_context(device)
    scaler = torch.amp.GradScaler("cuda", enabled=use_scaler)

    best_exact = -1.0
    history: list[dict[str, Any]] = []
    start_ep = 1
    resume_ckpt = out_dir / "resume_state.pt"
    if resume and resume_ckpt.exists():
        ck = torch.load(resume_ckpt, map_location=device, weights_only=False)
        model.load_state_dict(ck["model"])
        ema.ema.load_state_dict(ck["ema"])
        ema.updates = int(ck.get("ema_updates", 0))
        optimizer.load_state_dict(ck["optimizer"])
        scheduler.load_state_dict(ck["scheduler"])
        best_exact = float(ck.get("best_exact", -1.0))
        history = list(ck.get("history", []))
        start_ep = int(ck["epoch"]) + 1
        print(f"[OCR] Resumed from epoch {start_ep - 1} (best DEV exact={best_exact:.4f})", flush=True)

    print(f"[OCR] Training ocr_line32x160_dev_v1 ep {start_ep}..{epochs} ({len(ds_train)} weighted samples, bs={batch_size})...", flush=True)
    t0 = time.time()

    for ep in range(start_ep, epochs + 1):
        model.train()
        ep_m: dict[str, float] = {}
        nb = 0
        for imgs, targets_flat, target_lengths in dl_train:
            imgs = imgs.to(device, non_blocking=True)
            targets_flat = targets_flat.to(device, non_blocking=True)
            target_lengths = target_lengths.to(device, non_blocking=True)
            optimizer.zero_grad(set_to_none=True)
            with amp_ctx:
                outs = model(imgs)
                loss, m = criterion(outs["ctc_logits_tnc"], targets_flat, target_lengths)
            if not torch.isfinite(loss):
                continue
            if use_scaler:
                scaler.scale(loss).backward()
                scaler.unscale_(optimizer)
                torch.nn.utils.clip_grad_norm_(model.parameters(), 5.0)
                scaler.step(optimizer)
                scaler.update()
            else:
                loss.backward()
                torch.nn.utils.clip_grad_norm_(model.parameters(), 5.0)
                optimizer.step()
            scheduler.step()
            ema.update(model)
            for k, v in m.items():
                ep_m[k] = ep_m.get(k, 0.0) + v
            nb += 1

        avg_m = {k: round(v / max(1, nb), 4) for k, v in ep_m.items()}
        print(f"[OCR] Ep {ep:2d}/{epochs} ({time.time()-t0:6.1f}s) ctc={avg_m.get('ctc', 0.0):.4f}", flush=True)

        if ep % eval_every == 0 or ep == epochs:
            tmp_pt = out_dir / "latest_ocr_fp32.pt"
            _save_folded(ema.ema, tmp_pt)
            rep = measure("ocr_line32x160", built_v2, tmp_pt, "internal_validation", batch_size=32, device=device)
            exact = float(rep["metrics"]["exact_match_rate"])
            cer = float(rep["metrics"]["character_error_rate"])
            print(f"  >>> [OCR DEV] ep={ep}: exact_match={exact:.4f} CER={cer:.4f}", flush=True)
            history.append({"epoch": ep, "train": avg_m, "dev": {"exact_match": exact, "cer": cer}})
            if exact > best_exact:
                best_exact = exact
                _save_folded(ema.ema, best_pt)
            torch.save(
                {"epoch": ep, "model": model.state_dict(), "ema": ema.ema.state_dict(), "ema_updates": ema.updates,
                 "optimizer": optimizer.state_dict(), "scheduler": scheduler.state_dict(), "best_exact": best_exact, "history": history},
                resume_ckpt,
            )
            (out_dir / "train_history.json").write_text(json.dumps(history, indent=2) + "\n", encoding="utf-8")

    done_flag.write_text(json.dumps({"best_pt": str(best_pt), "best_dev_exact": best_exact}, indent=2) + "\n", encoding="utf-8")
    print(f"[OCR DONE] Best DEV exact_match={best_exact:.4f}", flush=True)
    return best_pt


# ==============================================================================
# 4. TRAIN HELMET (helmet_roi96_dev_v1 — 2-stage + ConvNeXt Teacher KD)
# ==============================================================================
def train_helmet(
    built_v6: Path,
    built_v2: Path,
    out_dir: Path,
    *,
    rc3_records_path: Path | None = None,
    rc3_root: Path | None = None,
    device: str = "cuda",
    stage1_epochs: int = 50,
    stage2_epochs: int = 25,
    batch_size: int = 128,
    lr: float = 2e-3,
    workers: int = 6,
    use_teacher: bool = True,
    resume: bool = False,
) -> Path:
    out_dir.mkdir(parents=True, exist_ok=True)
    best_pt = out_dir / "best_helmet_fp32.pt"
    done_flag = out_dir / "task_done.json"
    if resume and done_flag.exists() and best_pt.exists():
        print(f"[Helmet] Resume: already completed ({best_pt}), skipping.", flush=True)
        return best_pt

    teacher_logits = None
    if use_teacher:
        teacher_logits = train_and_export_helmet_teacher_logits(
            built_v6, out_dir / "teacher_helmet_logits.pt",
            rc3_records_path=rc3_records_path, rc3_root=rc3_root,
            device=device, epochs=12, batch_size=64, workers=workers,
        )

    model = RepGraphModel("helmet_roi96_dev_v1", use_rep_branches=True, dropout_p=0.15).to(device)
    ema = ModelEMA(model, decay=0.998)
    criterion = HelmetDistillLoss(
        class_weights=(1.0, 2.2, 1.0), gamma=1.5, label_smoothing=0.04,
        kd_alpha=0.5 if use_teacher else 0.0, kd_temp=3.0,
    )
    amp_ctx, use_scaler = _amp_context(device)
    scaler = torch.amp.GradScaler("cuda", enabled=use_scaler)

    best_macro_f1 = -1.0
    history: list[dict[str, Any]] = []
    stages = [
        ("stage1_broad", False, stage1_epochs, lr),
        ("stage2_traffic_focus", True, stage2_epochs, lr * 0.15),
    ]
    t0 = time.time()
    global_ep = 0

    for st_name, domain_focus, st_epochs, st_lr in stages:
        ds = HelmetUpgradedDataset(
            built_v6, "internal_train", augment=True, domain_focus=domain_focus,
            rc3_records_path=rc3_records_path, rc3_root=rc3_root,
            teacher_logits_path=teacher_logits,
        )
        dl = DataLoader(
            ds, batch_size=batch_size, shuffle=True, num_workers=workers,
            pin_memory=device.startswith("cuda"), drop_last=True, persistent_workers=workers > 0,
        )
        optimizer = torch.optim.AdamW(model.parameters(), lr=st_lr, weight_decay=3e-4)
        scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, T_max=max(1, st_epochs * len(dl)), eta_min=st_lr * 0.02)
        print(f"[Helmet/{st_name}] {st_epochs} epochs on {len(ds)} weighted crops, lr={st_lr:.2e}...", flush=True)

        for ep in range(1, st_epochs + 1):
            global_ep += 1
            model.train()
            ep_loss, nb = 0.0, 0
            for imgs, labels, t_vecs, has_t in dl:
                imgs = imgs.to(device, non_blocking=True)
                labels = labels.to(device, non_blocking=True)
                t_vecs = t_vecs.to(device, non_blocking=True)
                has_t = has_t.to(device, non_blocking=True)

                # Mild MixUp (30% of batches)
                soft_targets = None
                teacher_in = t_vecs if (use_teacher and bool(has_t.any())) else None
                teacher_mask = has_t if teacher_in is not None else None
                if np.random.random() < 0.30:
                    lam = float(np.random.beta(0.3, 0.3))
                    perm = torch.randperm(imgs.shape[0], device=device)
                    imgs = lam * imgs + (1.0 - lam) * imgs[perm]
                    oh = F.one_hot(labels, num_classes=3).float()
                    soft_targets = lam * oh + (1.0 - lam) * oh[perm]
                    if teacher_in is not None:
                        teacher_in = lam * teacher_in + (1.0 - lam) * teacher_in[perm]
                        teacher_mask = has_t & has_t[perm]

                optimizer.zero_grad(set_to_none=True)
                with amp_ctx:
                    logits = model(imgs)["logits"][:, :, 0, 0]
                    loss, _ = criterion(
                        logits, labels, soft_targets=soft_targets,
                        teacher_logits=teacher_in, teacher_mask=teacher_mask,
                    )

                if use_scaler:
                    scaler.scale(loss).backward()
                    scaler.unscale_(optimizer)
                    torch.nn.utils.clip_grad_norm_(model.parameters(), 3.0)
                    scaler.step(optimizer)
                    scaler.update()
                else:
                    loss.backward()
                    torch.nn.utils.clip_grad_norm_(model.parameters(), 3.0)
                    optimizer.step()

                scheduler.step()
                ema.update(model)
                ep_loss += float(loss.detach())
                nb += 1

            if ep % 5 == 0 or ep == st_epochs:
                tmp_pt = out_dir / "latest_helmet_fp32.pt"
                _save_folded(ema.ema, tmp_pt)
                rep = measure("helmet_roi96", built_v2, tmp_pt, "internal_validation", batch_size=32, device=device)
                acc = float(rep["metrics"]["accuracy"])
                f1_h = float(rep["metrics"]["per_class"]["helmet"]["f1"])
                f1_nh = float(rep["metrics"]["per_class"]["no_helmet"]["f1"])
                macro_f1 = 0.5 * (f1_h + f1_nh)
                print(
                    f"  >>> [Helmet/{st_name}] ep={ep}/{st_epochs} ({time.time()-t0:5.1f}s) "
                    f"loss={ep_loss/max(1,nb):.4f} DEV acc={acc:.4f} macro_f1={macro_f1:.4f} (h={f1_h:.3f}, nh={f1_nh:.3f})",
                    flush=True,
                )
                history.append({"stage": st_name, "epoch": global_ep, "dev": {"accuracy": acc, "macro_f1": macro_f1, "f1_helmet": f1_h, "f1_no_helmet": f1_nh}})
                if macro_f1 > best_macro_f1:
                    best_macro_f1 = macro_f1
                    _save_folded(ema.ema, best_pt)
                (out_dir / "train_history.json").write_text(json.dumps(history, indent=2) + "\n", encoding="utf-8")

    done_flag.write_text(json.dumps({"best_pt": str(best_pt), "best_dev_macro_f1": best_macro_f1}, indent=2) + "\n", encoding="utf-8")
    print(f"[Helmet DONE] Best DEV macro_f1={best_macro_f1:.4f}", flush=True)
    return best_pt


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--task", choices=("coarse", "plate", "ocr", "helmet", "all"), default="all")
    p.add_argument("--built-v2", type=Path, required=True)
    p.add_argument("--built-v3", type=Path, required=True)
    p.add_argument("--built-v6", type=Path, required=True)
    p.add_argument("--rc3-records", type=Path, default=None)
    p.add_argument("--rc3-root", type=Path, default=None)
    p.add_argument("--out-dir", type=Path, required=True)
    p.add_argument("--device", default="cuda" if torch.cuda.is_available() else ("mps" if torch.backends.mps.is_available() else "cpu"))
    p.add_argument("--workers", type=int, default=6)
    p.add_argument("--no-teacher", action="store_true")
    p.add_argument("--resume", action="store_true")
    p.add_argument("--coarse-epochs", type=int, default=90)
    p.add_argument("--plate-epochs", type=int, default=35)
    p.add_argument("--ocr-epochs", type=int, default=35)
    p.add_argument("--helmet-stage1-epochs", type=int, default=50)
    p.add_argument("--helmet-stage2-epochs", type=int, default=25)
    args = p.parse_args()

    args.out_dir.mkdir(parents=True, exist_ok=True)
    use_teacher = not args.no_teacher

    if args.task in ("coarse", "all"):
        train_coarse(
            args.built_v3, args.built_v2, args.out_dir / "coarse",
            device=args.device, epochs=args.coarse_epochs, workers=args.workers,
            use_teacher=use_teacher, resume=args.resume,
        )
    if args.task in ("plate", "all"):
        train_plate(
            args.built_v6, args.built_v2, args.out_dir / "plate",
            device=args.device, epochs=args.plate_epochs, workers=args.workers,
            resume=args.resume,
        )
    if args.task in ("ocr", "all"):
        train_ocr(
            args.built_v6, args.built_v2, args.out_dir / "ocr",
            device=args.device, epochs=args.ocr_epochs, workers=args.workers,
            resume=args.resume,
        )
    if args.task in ("helmet", "all"):
        train_helmet(
            args.built_v6, args.built_v2, args.out_dir / "helmet",
            rc3_records_path=args.rc3_records, rc3_root=args.rc3_root,
            device=args.device, stage1_epochs=args.helmet_stage1_epochs,
            stage2_epochs=args.helmet_stage2_epochs, workers=args.workers,
            use_teacher=use_teacher, resume=args.resume,
        )


if __name__ == "__main__":
    main()
