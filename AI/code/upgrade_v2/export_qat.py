#!/usr/bin/env python3
"""PTQ calibration, GPU-accelerated QAT fine-tuning, strict DEV selection,
held-out public_test evaluation, INT8 bundle_v3 build+verify, and FPGA hw_handoff_v2 export.

All exported artifacts strictly conform to the frozen software.public_data.quant_public,
software.public_data.int8_bundle, and software.public_data.hw_handoff contracts.
"""
from __future__ import annotations

import argparse
import copy
import hashlib
import json
import math
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

import numpy as np
import torch
from torch import Tensor, nn
from torch.nn import functional as F
from torch.utils.data import DataLoader

from software.ml.integer_ops import S8_MAX, S8_MIN, S16_MAX, S16_MIN, S32_MAX, S32_MIN, U24_MAX
from software.ml.model import FrameContext, ForwardResult, P4State, _HardSpike
from software.public_data import hw_handoff, quant_public as qp
from software.public_data.coarse_graphs import build_graph_model
from software.public_data.evaluate_public import measure, measure_coarse_objects, measure_plate_e2e
from software.training.qat_model import CONV_OPS, QATGraphModel, QATTrace
from software.training.quant import (
    INPUT_SCALE,
    MAX_SHIFT,
    floor_ste,
    quantise_conv_parameters,
    quantise_input,
    ratio_to_mult_shift,
    round_ste,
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

# Historical baseline numbers on public_test (INT8 bundle_b11_v2, 07/11/2026)
BASELINE_PUBLIC_TEST = {
    "coarse_vehicle_ap50": 0.0824,
    "coarse_rider_ap50": 0.0739,
    "coarse_head_ap50": 0.0659,
    "coarse_moto_flag_acc": 0.8794,
    "helmet_accuracy": 0.8814,
    "helmet_macro_f1": 0.6823,
    "plate_median_px": 2.71,
    "plate_mean_px": 3.37,
    "ocr_exact_match": 0.9183,
    "ocr_cer": 0.0185,
    "e2e_plate_ocr_exact": 0.7682,
    "e2e_plate_ocr_cer": 0.0579,
}

HEAD_POLICY = {
    "coarse": "per_channel",
    "plate": "per_channel",
    "ocr": "per_tensor",
    "helmet": "per_tensor",
}

TASK_NAME = {
    "coarse": "perception_coarse",
    "plate": "plate_roi128x192",
    "ocr": "ocr_line32x160",
    "helmet": "helmet_roi96",
}

GRAPH_ID = {
    "coarse": "perception_coarse_dev_a95",
    "plate": "plate_roi128x192_dev_v1",
    "ocr": "ocr_line32x160_dev_v1",
    "helmet": "helmet_roi96_dev_v1",
}


# ==============================================================================
# 1. Dead-channel bias bound sanitizer (guarantees 0 S32 bias clamps for F17)
# ==============================================================================
@torch.no_grad()
def sanitize_bias_bounds(qat: QATGraphModel, *, safety_fraction: float = 0.90) -> dict[str, Any]:
    """Ensure every conv bias stays strictly inside S32 and bias + worst-case accumulator <= S32_MAX.

    Only touches channels where |bias_code| + worst_reach > safety_fraction * S32_MAX
    (which only occurs on dead/near-zero-weight channels after BN folding).
    """
    from software.training.quant import quantise_weight

    report_before = qp.bias_clamp_report(qat)
    if report_before["total_bound_exceeded"] == 0:
        return {"sanitized_channels": 0, "before": report_before["total_bound_exceeded"], "after": 0}

    scales = qat.integer_parameters().scales
    per_channel_heads = isinstance(qat, qp.PerChannelHeadQAT)
    sanitized = 0
    limit = int(safety_fraction * S32_MAX)

    for node in qat.graph["layers"]:
        if node["op"] not in CONV_OPS or not node["bias"]:
            continue
        head = not node["requant"]
        per_tensor = head and not per_channel_heads
        conv = qat.nodes[node["name"]].conv
        codes, weight_scale = quantise_weight(conv.weight, per_tensor=per_tensor)
        unit = weight_scale * scales[node["inputs"][0]]
        ideal = torch.round(conv.bias.detach().to(torch.float64) / unit)
        reach = codes.abs().sum(dim=(1, 2, 3)) * (1.0 if node["op"] == "conv2d_spike_accumulate" else 128.0)
        bad = (ideal < S32_MIN) | (ideal > S32_MAX) | (ideal.abs() + reach > S32_MAX)
        if not bool(bad.any()):
            continue
        relu = node["requant"] and node["activation"] == "relu"
        for ch in torch.nonzero(bad).flatten().tolist():
            w_max = float(conv.weight.detach()[ch].abs().max())
            b_val = float(conv.bias.detach()[ch])
            if relu and w_max < 1e-5 and b_val <= 0.0:
                conv.bias.data[ch] = 0.0
            else:
                max_codes = max(0.0, float(limit) - float(reach[ch]))
                max_real = max_codes * float(unit[ch])
                conv.bias.data[ch] = float(np.clip(b_val, -max_real, max_real))
            sanitized += 1

    report_after = qp.bias_clamp_report(qat)
    return {
        "sanitized_channels": sanitized,
        "before": report_before["total_bound_exceeded"],
        "after": report_after["total_bound_exceeded"],
    }


# ==============================================================================
# 2. Device-aware exact STE fake-quant model for CUDA QAT fine-tuning
# ==============================================================================
def _rne_requant_device(acc: Tensor, multiplier: np.ndarray, shift: np.ndarray, pow2_neg: Tensor) -> Tensor:
    """Exact same integer-matching float64 RNE requant as software.training.quant.rne_requant,
    supporting CUDA/MPS tensors without altering the frozen CPU quant module."""
    dev = acc.device
    m_t = torch.as_tensor(multiplier, dtype=torch.float64, device=dev)
    s_t = torch.as_tensor(shift, dtype=torch.int64, device=dev)
    product = acc.to(torch.float64) * m_t
    return round_ste(product * pow2_neg[s_t]).to(acc.dtype)


class DeviceQATModel(QATGraphModel):
    """Exact-math device-aware QAT model used ONLY during GPU QAT fine-tuning.

    Master weights and observer buffers are copied back into the unmodified official
    QATGraphModel / PerChannelHeadQAT on CPU before export, parity, and bundling.
    """

    def __init__(self, graph: dict[str, Any], *, per_channel_heads: bool = False, observer_momentum: float = 0.9) -> None:
        super().__init__(graph, observer_momentum=observer_momentum)
        self.per_channel_heads = bool(per_channel_heads)
        self.register_buffer(
            "_pow2_neg",
            torch.tensor([math.ldexp(1.0, -k) for k in range(MAX_SHIFT + 1)], dtype=torch.float64),
            persistent=False,
        )

    @classmethod
    def from_official_qat(cls, qat: QATGraphModel) -> "DeviceQATModel":
        per_ch = isinstance(qat, qp.PerChannelHeadQAT)
        obj = cls(qat.graph, per_channel_heads=per_ch, observer_momentum=0.9)
        # Preserve each observer's momentum too
        for k, obs in qat.observers.items():
            obj.observers[k].momentum = obs.momentum
        obj.load_state_dict(qat.state_dict(), strict=True)
        return obj

    def export_to_official_qat(self) -> QATGraphModel:
        cls = qp.PerChannelHeadQAT if self.per_channel_heads else QATGraphModel
        qat = cls(self.graph, observer_momentum=0.9)
        for k, obs in self.observers.items():
            qat.observers[k].momentum = obs.momentum
        state = {k: v.detach().cpu() for k, v in self.state_dict().items()}
        qat.load_state_dict(state, strict=True)
        qat.update_scales = False
        return qat.eval()

    def _conv(self, node, module, code: Tensor, in_scale: float):
        conv = module.conv
        head = not node["requant"]
        per_tensor = head and (not self.per_channel_heads)
        quant = quantise_conv_parameters(conv.weight, conv.bias, in_scale, per_tensor=per_tensor)
        accumulator = F.conv2d(
            code, quant.weight.to(code.dtype), quant.bias.to(code.dtype),
            conv.stride, conv.padding, 1, conv.groups,
        )
        if head:
            unit = quant.unit.detach().cpu().numpy().copy() if self.per_channel_heads else float(quant.unit[0].detach().cpu())
            return accumulator, accumulator, unit
        relu = node["activation"] == "relu"
        peak = None
        if self.update_scales:
            seen = accumulator.detach().amax(dim=(0, 2, 3)).clamp_min(0.0) if relu else accumulator.detach().abs().amax(dim=(0, 2, 3))
            peak = float((seen.double() * quant.unit.detach()).amax().cpu())
        unit_np = quant.unit.detach().cpu().numpy()
        scale, multiplier, shift = self._requant_plan(node, unit_np, peak)
        out = _rne_requant_device(
            accumulator,
            multiplier.reshape(1, -1, 1, 1),
            shift.reshape(1, -1, 1, 1),
            self._pow2_neg,
        )
        return out.clamp(0 if relu else S8_MIN, S8_MAX), accumulator, scale

    def _add(self, node, codes: list[Tensor], in_scales: list[float]):
        peak = None
        if self.update_scales:
            total = codes[0].detach() * in_scales[0] + codes[1].detach() * in_scales[1]
            peak = float(total.abs().amax().cpu())
        scale, ((left_m, left_s), (right_m, right_s)) = self._add_plan(node, in_scales, peak)
        total = (
            _rne_requant_device(codes[0], left_m.reshape(1, -1, 1, 1), left_s.reshape(1, -1, 1, 1), self._pow2_neg)
            + _rne_requant_device(codes[1], right_m.reshape(1, -1, 1, 1), right_s.reshape(1, -1, 1, 1), self._pow2_neg)
        )
        return total.clamp(S8_MIN, S8_MAX), scale

    @staticmethod
    def _current_alignment(module: nn.Module):
        return ratio_to_mult_shift(module.current_to_state.detach().double().cpu().numpy())

    def _lif(self, module: nn.Module, current: Tensor, state_unit: float, old: Tensor, zero_spike_ablation: bool):
        multiplier, shift = self._current_alignment(module)
        threshold = self._threshold(module, state_unit).to(dtype=current.dtype, device=current.device).view(1, -1, 1, 1)
        aligned = _rne_requant_device(current, multiplier.reshape(1, -1, 1, 1), shift.reshape(1, -1, 1, 1), self._pow2_neg)
        integrated = old - floor_ste(old / (1 << module.leak_shift)) + aligned
        voltage = integrated.clamp(S16_MIN, S16_MAX)
        spikes = _HardSpike.apply((voltage - threshold) * state_unit)
        membrane = voltage - spikes * threshold
        stats = {"spike_rate": float(spikes.detach().mean().cpu()), "zero_spike_ablation": zero_spike_ablation}
        return (torch.zeros_like(spikes) if zero_spike_ablation else spikes), membrane, stats

    def forward_train_batch(self, x: Tensor) -> dict[str, Tensor]:
        """Batched cold-start QAT forward in float32 (exact requant product stays float64)."""
        input_id = self.graph["input"]["id"]
        values = {input_id: quantise_input(x)}
        scales: dict[str, Any] = {input_id: INPUT_SCALE}
        for node in self.graph["layers"]:
            op, out_id = node["op"], node["output"]
            args = [values[s] for s in node["inputs"]]
            in_scales = [scales[s] for s in node["inputs"]]
            module = self.nodes[node["name"]]
            if op in CONV_OPS:
                out, _, scale = self._conv(node, module, args[0], in_scales[0])
            elif op == "recurrent_lif":
                old = torch.zeros_like(args[0])
                out, _, _ = self._lif(module, args[0], in_scales[0], old, False)
                scale = 1.0
            elif op == "add_requant_align":
                out, scale = self._add(node, args, in_scales)
            elif op == "mean_fixed_6x6":
                out, scale = floor_ste((args[0].sum(dim=(-2, -1), keepdim=True) + 18.0) / 36.0), in_scales[0]
            elif op == "height_mean_fixed2":
                out, scale = floor_ste((args[0].sum(dim=-2, keepdim=True) + 1.0) / 2.0), in_scales[0]
            else:
                out, scale = module(args[0]), in_scales[0]
            values[out_id], scales[out_id] = out, scale

        outputs: dict[str, Tensor] = {}
        for output in self.graph["outputs"]:
            name = output["id"]
            code = values[name]
            unit = scales[name]
            if np.ndim(unit):
                unit_t = torch.as_tensor(np.asarray(unit, dtype=np.float64), dtype=code.dtype, device=code.device).view(1, -1, 1, 1)
                outputs[name] = code * unit_t
            else:
                outputs[name] = code * float(unit)
        if self.semantic_task_id == "ocr_line32x160":
            outputs["ctc_logits_tnc"] = outputs["ctc_head"].squeeze(2).permute(2, 0, 1)
        return outputs


# ==============================================================================
# 3. PTQ calibration + GPU QAT fine-tuning + DEV evaluation
# ==============================================================================
def calibrate_ptq_model(
    key: str,
    fp32_state: Path,
    built_cal: Path,
    out_dir: Path,
    *,
    cal_rows: int = 256,
    momentum: float = 0.9,
) -> Path:
    """Calibrate FP32 weights on internal_train rows and save an official quant_public QAT dir."""
    task = TASK_NAME[key]
    graph_id = GRAPH_ID[key]
    head_policy = HEAD_POLICY[key]
    code = qp.code_identity()

    encoding, provenance = None, None
    if task == "perception_coarse":
        encoding, provenance = qp.resolve_calibration_encoding(fp32_state, "log")

    fp32_model = qp.load_fp32(task, fp32_state, graph_id)
    qat = qp.to_qat(fp32_model, momentum=momentum, head_policy=head_policy)
    rows, identity = qp.calibration_rows(
        task, built_cal, cal_rows,
        target_options={"coarse_box_encoding": encoding} if encoding else {},
    )
    t0 = time.monotonic()
    qp.calibrate_rows(qat, rows)

    # Guard against dead-channel S32 bias clamping before saving
    san = sanitize_bias_bounds(qat)
    source_path = fp32_state
    if san["sanitized_channels"] > 0:
        print(f"  [PTQ/{key}] Sanitized {san['sanitized_channels']} dead-channel bias(es) for S32 compliance.", flush=True)
        # Keep source_state consistent with sanitized biases
        clean_fp32 = build_graph_model(graph_id)
        clean_state = {k: v for k, v in qat.state_dict().items() if not k.startswith("observers.")}
        clean_fp32.load_state_dict(clean_state, strict=True)
        source_path = out_dir.parent / f"{key}_fp32_sanitized.pt"
        source_path.parent.mkdir(parents=True, exist_ok=True)
        torch.save(clean_fp32.state_dict(), source_path)
        if encoding is not None:
            (source_path.parent / "direction_b_options.json").write_text(
                json.dumps({"graph_id": graph_id, "box_encoding": encoding}, indent=2) + "\n", encoding="utf-8"
            )

    record = {
        "task": task,
        "source_state": str(source_path),
        "source_state_sha256": qp.sha256_file(source_path),
        "observer_momentum": momentum,
        "head_policy": head_policy,
        "calibration": {
            **identity,
            "batch": qp.CALIBRATION_BATCH,
            "stateful_frames_cold": qat.has_state,
            "seconds": time.monotonic() - t0,
        },
        "box_encoding": encoding,
        "box_encoding_source": None if provenance is None else provenance["source"],
        "box_encoding_record": None if provenance is None else provenance["record"],
        "scales_source": qp.SCALES_SOURCE_PTQ,
        "code_identity": code,
        "qat_finetune": None,
        "owner_request": qp.OWNER_REQUEST,
    }
    qp.save_qat(out_dir, qat, record)
    # Verify exact parity immediately on 2 train rows
    par = qp.parity_qat_vs_executor(qat, rows[:2], warm_chain=qat.has_state)
    if not par["all_exact"]:
        raise RuntimeError(f"PTQ parity mismatch on {key}: {par['total_mismatches']}")
    print(f"[PTQ/{key}] Calibrated on {len(rows)} train rows; parity exact ({par['elements_compared']} elements, 0 mismatches).", flush=True)
    return out_dir


def eval_qat_dev(key: str, qat_dir: Path, built_v2: Path, built_v3: Path) -> tuple[float, dict[str, Any]]:
    """Evaluate an INT8 QAT directory in exact float64 on internal_validation.
    Returns (selection_score_higher_is_better, full_metrics_summary)."""
    qat, record = qp.load_qat(qat_dir)
    f64 = qp.Float64Model(qat).eval()
    if key == "coarse":
        rep = measure_coarse_objects(
            built_v3, Path(record["source_state"]), "internal_validation", limit=400,
            device="cpu", graph=record["graph_id"], box_encoding="log", model=f64,
        )
        v_ap = float(rep["objects"]["vehicle"]["all"]["ap"] or 0.0)
        r_ap = float(rep["objects"]["rider"]["all"]["ap"] or 0.0)
        h_ap = float(rep["objects"]["head"]["all"]["ap"] or 0.0)
        m_acc = float(rep["objects"]["vehicle"]["motorcycle_flag_on_matched"]["accuracy"] or 0.0)
        return v_ap, {"veh_ap50": v_ap, "rider_ap50": r_ap, "head_ap50": h_ap, "moto_acc": m_acc}
    if key == "plate":
        rep = measure_plate_e2e(
            built_v2, Path(record["source_state"]), None, "internal_validation",
            device="cpu", plate_model=f64,
        )
        med = float(rep["argmax_corner_error_letterbox_px"]["median"])
        mean = float(rep["argmax_corner_error_letterbox_px"]["mean"])
        le4 = float(rep["argmax_corner_error_letterbox_px"]["share_le_4px"])
        return -med, {"median_px": med, "mean_px": mean, "share_le_4px": le4}
    if key == "ocr":
        rep = measure(
            "ocr_line32x160", built_v2, Path(record["source_state"]), "internal_validation",
            batch_size=16, device="cpu", model=f64,
        )
        exact = float(rep["metrics"]["exact_match_rate"])
        cer = float(rep["metrics"]["character_error_rate"])
        return exact, {"exact_match": exact, "cer": cer}
    if key == "helmet":
        rep = measure(
            "helmet_roi96", built_v2, Path(record["source_state"]), "internal_validation",
            batch_size=16, device="cpu", model=f64,
        )
        acc = float(rep["metrics"]["accuracy"])
        f1_h = float(rep["metrics"]["per_class"]["helmet"]["f1"])
        f1_nh = float(rep["metrics"]["per_class"]["no_helmet"]["f1"])
        macro = 0.5 * (f1_h + f1_nh)
        return macro, {"accuracy": acc, "macro_f1": macro, "f1_helmet": f1_h, "f1_no_helmet": f1_nh}
    raise ValueError(f"Unknown key {key}")


def finetune_qat_gpu(
    key: str,
    ptq_dir: Path,
    built_v3: Path,
    built_v6: Path,
    out_dir: Path,
    *,
    device: str = "cuda",
    epochs: int = 4,
    max_steps_per_epoch: int = 300,
    lr: float = 1e-4,
    workers: int = 4,
    rc3_records: Path | None = None,
    rc3_root: Path | None = None,
) -> Path:
    """Short STE QAT fine-tune on CUDA/CPU starting from calibrated PTQ state."""
    qat_cpu, record = qp.load_qat(ptq_dir)
    dev_qat = DeviceQATModel.from_official_qat(qat_cpu).to(device)

    if key == "coarse":
        ds = CoarseUpgradedDataset(built_v3, "internal_train", augment=True, mosaic_prob=0.0, hflip_prob=0.5, scale_range=(0.8, 1.2))
        dl = DataLoader(ds, batch_size=24, shuffle=True, num_workers=workers, pin_memory=device.startswith("cuda"), drop_last=True)
        criterion = CoarseCenterFocalCIoULoss(hm_weight=1.0, ciou_weight=2.0, l1_weight=0.15, moto_weight=0.5, use_iou_aware=True)
    elif key == "plate":
        ds = PlateUpgradedDataset(built_v6, "internal_train", augment=True, green_repeat=4)
        dl = DataLoader(ds, batch_size=64, shuffle=True, num_workers=workers, pin_memory=device.startswith("cuda"), drop_last=True)
        criterion = PlateWingFocalLoss(hm_weight=1.0, corner_weight=4.0)
    elif key == "ocr":
        ds = OCRUpgradedDataset(built_v6, "internal_train", augment=True, green_repeat=5)
        dl = DataLoader(ds, batch_size=64, shuffle=True, num_workers=workers, pin_memory=device.startswith("cuda"), drop_last=True, collate_fn=collate_ocr)
        criterion = OCRCTCLoss(entropy_weight=0.002)
    elif key == "helmet":
        ds = HelmetUpgradedDataset(built_v6, "internal_train", augment=True, domain_focus=True, rc3_records_path=rc3_records, rc3_root=rc3_root)
        dl = DataLoader(ds, batch_size=64, shuffle=True, num_workers=workers, pin_memory=device.startswith("cuda"), drop_last=True)
        criterion = HelmetDistillLoss(class_weights=(1.0, 2.2, 1.0), gamma=1.5, label_smoothing=0.02, kd_alpha=0.0)
    else:
        raise ValueError(key)

    total_steps = epochs * min(len(dl), max_steps_per_epoch)
    optimizer = torch.optim.AdamW(dev_qat.parameters(), lr=lr, weight_decay=1e-4)
    scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, T_max=max(1, total_steps), eta_min=lr * 0.05)

    freeze_step = int(total_steps * 0.60)
    step = 0
    t0 = time.time()
    print(f"[QAT-FT/{key}] Starting {epochs} epochs (<= {total_steps} steps) on {device}, lr={lr:.1e}...", flush=True)

    for ep in range(1, epochs + 1):
        dev_qat.train()
        ep_loss, nb = 0.0, 0
        for batch in dl:
            if nb >= max_steps_per_epoch:
                break
            dev_qat.update_scales = step < freeze_step
            optimizer.zero_grad(set_to_none=True)

            if key == "coarse":
                imgs, targets = batch
                imgs = imgs.to(device, non_blocking=True)
                t_dev = {k: v.to(device, non_blocking=True) for k, v in targets.items()}
                outs = dev_qat.forward_train_batch(imgs)
                loss, _ = criterion(outs, t_dev, iou_aware_active=True)
            elif key == "plate":
                imgs, targets = batch
                imgs = imgs.to(device, non_blocking=True)
                t_dev = {k: v.to(device, non_blocking=True) for k, v in targets.items()}
                outs = dev_qat.forward_train_batch(imgs)
                loss, _ = criterion(outs, t_dev)
            elif key == "ocr":
                imgs, targets_flat, target_lengths = batch
                imgs = imgs.to(device, non_blocking=True)
                targets_flat = targets_flat.to(device, non_blocking=True)
                target_lengths = target_lengths.to(device, non_blocking=True)
                outs = dev_qat.forward_train_batch(imgs)
                loss, _ = criterion(outs["ctc_logits_tnc"], targets_flat, target_lengths)
            else:  # helmet
                imgs, labels, _, _ = batch
                imgs = imgs.to(device, non_blocking=True)
                labels = labels.to(device, non_blocking=True)
                outs = dev_qat.forward_train_batch(imgs)
                loss, _ = criterion(outs["logits"][:, :, 0, 0], labels)

            if not torch.isfinite(loss):
                continue
            loss.backward()
            torch.nn.utils.clip_grad_norm_(dev_qat.parameters(), 1.0)
            optimizer.step()
            scheduler.step()
            ep_loss += float(loss.detach().cpu())
            nb += 1
            step += 1
        print(f"  [QAT-FT/{key}] ep={ep}/{epochs} ({time.time()-t0:5.1f}s) step={step} loss={ep_loss/max(1,nb):.4f} obs_upd={dev_qat.update_scales}", flush=True)

    # Export back to unmodified official CPU QATGraphModel / PerChannelHeadQAT
    qat_final = dev_qat.export_to_official_qat()
    san = sanitize_bias_bounds(qat_final)
    if san["sanitized_channels"] > 0:
        print(f"  [QAT-FT/{key}] Sanitized {san['sanitized_channels']} dead-channel bias(es).", flush=True)

    ft_record = {
        **{k: v for k, v in record.items() if k not in ("qat_state_sha256", "scales_sha256")},
        "scales_source": qp.SCALES_SOURCE_FINETUNE,
        "code_identity": qp.code_identity(),
        "qat_finetune": {
            "runner": "software.upgrade_v2.export_qat.finetune_qat_gpu",
            "best_state": "qat_state.pt",
            "best": {"step": step, "value": None},
            "steps": step,
            "status": "completed",
            "lr": lr,
            "epochs": epochs,
            "device": device,
        },
    }
    qp.save_qat(out_dir, qat_final, ft_record)
    return out_dir


# ==============================================================================
# 4. End-to-end export, bundle, verify, hw_handoff, and Before-vs-After report
# ==============================================================================
def _run_module(module: str, args: list[str], cwd: Path) -> None:
    cmd = [sys.executable, "-B", "-m", module, *args]
    print(f"\n$ {' '.join(cmd)}", flush=True)
    proc = subprocess.run(cmd, cwd=str(cwd))
    if proc.returncode != 0:
        raise RuntimeError(f"Command failed (rc={proc.returncode}): {' '.join(cmd)}")


def _extract_metrics(eval_reports: dict[str, dict[str, Any]], variant: str) -> dict[str, float | None]:
    """Extract comparable metrics from quant_public evaluate reports (variant='int8' or 'fp32')."""
    out: dict[str, float | None] = {}
    if "coarse" in eval_reports:
        r = eval_reports["coarse"][variant]
        out["coarse_vehicle_ap50"] = r["objects"]["vehicle"]["all"]["ap"]
        out["coarse_rider_ap50"] = r["objects"]["rider"]["all"]["ap"]
        out["coarse_head_ap50"] = r["objects"]["head"]["all"]["ap"]
        out["coarse_moto_flag_acc"] = r["objects"]["vehicle"]["motorcycle_flag_on_matched"]["accuracy"]
    if "helmet" in eval_reports:
        r = eval_reports["helmet"][variant]
        out["helmet_accuracy"] = r["metrics"]["accuracy"]
        pc = r["metrics"]["per_class"]
        out["helmet_macro_f1"] = 0.5 * (float(pc["helmet"]["f1"]) + float(pc["no_helmet"]["f1"]))
    if "plate" in eval_reports:
        r = eval_reports["plate"][variant]
        out["plate_median_px"] = r["argmax_corner_error_letterbox_px"]["median"]
        out["plate_mean_px"] = r["argmax_corner_error_letterbox_px"]["mean"]
        if r.get("end_to_end_ocr"):
            out["e2e_plate_ocr_exact"] = r["end_to_end_ocr"]["exact_match_rate"]
            out["e2e_plate_ocr_cer"] = r["end_to_end_ocr"]["character_error_rate"]
    if "ocr" in eval_reports:
        r = eval_reports["ocr"][variant]
        out["ocr_exact_match"] = r["metrics"]["exact_match_rate"]
        out["ocr_cer"] = r["metrics"]["character_error_rate"]
    return out


def _fmt(v: float | None, unit: str = "") -> str:
    if v is None:
        return "N/A"
    return f"{v:.4f}{unit}" if not unit else f"{v:.2f}{unit}"


def write_comparison_report(
    out_dir: Path,
    eval_reports: dict[str, dict[str, Any]],
    selected: dict[str, dict[str, Any]],
    bundle_dir: Path,
    handoff_dir: Path,
) -> None:
    fp32_m = _extract_metrics(eval_reports, "fp32")
    int8_m = _extract_metrics(eval_reports, "int8")
    summary = {
        "baseline_bundle_b11_v2_int8": BASELINE_PUBLIC_TEST,
        "upgrade_v2_fp32": fp32_m,
        "upgrade_v2_int8_bundle_v3": int8_m,
        "selected_mode_per_model": {k: v["chosen"] for k, v in selected.items()},
        "bundle_dir": str(bundle_dir),
        "hw_handoff_dir": str(handoff_dir),
    }
    (out_dir / "BEFORE_VS_AFTER_SUMMARY.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")

    rows = [
        ("Coarse Vehicle AP@0.5", "coarse_vehicle_ap50", "", ">= 0.30"),
        ("Coarse Rider AP@0.5", "coarse_rider_ap50", "", ">= 0.25"),
        ("Coarse Head AP@0.5", "coarse_head_ap50", "", ">= 0.20"),
        ("Coarse Motorcycle Flag Acc", "coarse_moto_flag_acc", "", ">= 0.90"),
        ("Helmet Accuracy", "helmet_accuracy", "", ">= 0.90"),
        ("Helmet Macro-F1 (H/NH)", "helmet_macro_f1", "", ">= 0.80"),
        ("Plate Median Corner Error", "plate_median_px", " px", "<= 4.00 px"),
        ("Plate Mean Corner Error", "plate_mean_px", " px", "<= 4.00 px"),
        ("OCR Exact-Match (GT quad)", "ocr_exact_match", "", ">= 0.90"),
        ("OCR CER (GT quad)", "ocr_cer", "", "<= 0.05"),
        ("Plate + OCR E2E Exact-Match", "e2e_plate_ocr_exact", "", ">= 0.90"),
        ("Plate + OCR E2E CER", "e2e_plate_ocr_cer", "", "<= 0.05"),
    ]
    lines = [
        "# EITS SCNN Upgrade v2 — Before vs After (`public_test`)",
        "",
        "All 4 models preserve the **100% frozen FPGA graph topology** (`rows192` / `params_g12` / `lif_cfg2944`, zero RTL changes).",
        "",
        "| Metric | Baseline INT8 (`bundle_b11_v2`) | New FP32 (RepBN+KD) | New INT8 (`bundle_v3`) | Target |",
        "|---|---:|---:|---:|---:|",
    ]
    for label, key, unit, target in rows:
        lines.append(
            f"| {label} | {_fmt(BASELINE_PUBLIC_TEST.get(key), unit)} | "
            f"{_fmt(fp32_m.get(key), unit)} | **{_fmt(int8_m.get(key), unit)}** | {target} |"
        )
    lines += [
        "",
        "## Selected INT8 Path (strict `internal_validation` selection)",
        "",
    ]
    for k, info in selected.items():
        lines.append(f"- **{k}**: `{info['chosen']}` (PTQ dev={info['ptq_dev']} | QAT-FT dev={info.get('qat_ft_dev')})")
    lines += [
        "",
        "## Generated Artifacts",
        f"- INT8 Bundle: `{bundle_dir}` (`bundle.bin`, `bundle.hex`, `manifest.json`, golden vectors)",
        f"- FPGA Handoff: `{handoff_dir}` (`weights/rows192`, `params_g12`, `lif_cfg2944`, `.hex32/.hex256/.hex2944`, `layer_program_*.json`)",
    ]
    md = "\n".join(lines) + "\n"
    (out_dir / "BEFORE_VS_AFTER_SUMMARY.md").write_text(md, encoding="utf-8")
    print("\n" + md, flush=True)


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--train-out", type=Path, required=True, help="Output root of train_all.py")
    p.add_argument("--built-v2", type=Path, required=True)
    p.add_argument("--built-v3", type=Path, required=True)
    p.add_argument("--built-v6", type=Path, required=True)
    p.add_argument("--rc3-records", type=Path, default=None)
    p.add_argument("--rc3-root", type=Path, default=None)
    p.add_argument("--out-dir", type=Path, required=True)
    p.add_argument("--cal-rows", type=int, default=256)
    p.add_argument("--skip-qat-finetune", action="store_true")
    p.add_argument("--qat-epochs", type=int, default=4)
    p.add_argument("--device", default="cuda" if torch.cuda.is_available() else "cpu")
    p.add_argument("--workers", type=int, default=4)
    p.add_argument("--threads", type=int, default=6)
    args = p.parse_args()

    torch.set_num_threads(args.threads)
    args.out_dir.mkdir(parents=True, exist_ok=True)
    repo_root = Path(__file__).resolve().parents[2]

    fp32_paths = {
        "coarse": args.train_out / "coarse" / "best_coarse_a95_fp32.pt",
        "plate": args.train_out / "plate" / "best_plate_fp32.pt",
        "ocr": args.train_out / "ocr" / "best_ocr_fp32.pt",
        "helmet": args.train_out / "helmet" / "best_helmet_fp32.pt",
    }
    for k, pt in fp32_paths.items():
        if not pt.is_file():
            raise FileNotFoundError(f"Missing trained FP32 checkpoint for {k}: {pt}")

    cal_built = {"coarse": args.built_v3, "plate": args.built_v6, "ocr": args.built_v6, "helmet": args.built_v6}
    selected: dict[str, dict[str, Any]] = {}

    for key in ("coarse", "plate", "ocr", "helmet"):
        ptq_dir = args.out_dir / "qat_ptq" / key
        if not (ptq_dir / "qat_record.json").is_file():
            calibrate_ptq_model(key, fp32_paths[key], cal_built[key], ptq_dir, cal_rows=args.cal_rows)
        ptq_score, ptq_dev = eval_qat_dev(key, ptq_dir, args.built_v2, args.built_v3)
        print(f"[DEV/{key}] PTQ INT8: {ptq_dev}", flush=True)

        chosen_dir = ptq_dir
        chosen_kind = "ptq"
        ft_dev = None

        if not args.skip_qat_finetune:
            ft_dir = args.out_dir / "qat_ft" / key
            if not (ft_dir / "qat_record.json").is_file():
                finetune_qat_gpu(
                    key, ptq_dir, args.built_v3, args.built_v6, ft_dir,
                    device=args.device, epochs=args.qat_epochs, workers=args.workers,
                    rc3_records=args.rc3_records, rc3_root=args.rc3_root,
                )
            ft_score, ft_dev = eval_qat_dev(key, ft_dir, args.built_v2, args.built_v3)
            print(f"[DEV/{key}] QAT-FT INT8: {ft_dev}", flush=True)
            if ft_score > ptq_score:
                chosen_dir = ft_dir
                chosen_kind = "qat_ft"
                print(f"  >>> [SELECT/{key}] Picked QAT-FT (beats PTQ on internal_validation).", flush=True)
            else:
                print(f"  >>> [SELECT/{key}] Kept PTQ (better or equal on internal_validation).", flush=True)

        selected[key] = {
            "chosen": chosen_kind,
            "qat_dir": str(chosen_dir),
            "ptq_dev": ptq_dev,
            "qat_ft_dev": ft_dev,
        }

    (args.out_dir / "selection_dev.json").write_text(json.dumps(selected, indent=2) + "\n", encoding="utf-8")

    # 1. Official held-out public_test evaluation (INT8 float64 + FP32 source)
    eval_dir = args.out_dir / "public_test_eval"
    eval_dir.mkdir(parents=True, exist_ok=True)
    eval_reports: dict[str, dict[str, Any]] = {}
    for key in ("coarse", "ocr", "plate", "helmet"):
        out_json = eval_dir / f"{key}_public_test.json"
        if not out_json.is_file():
            cmd_args = [
                "evaluate",
                "--qat", selected[key]["qat_dir"],
                "--built", str(args.built_v2),
                "--split", "public_test",
                "--threads", str(args.threads),
                "--out", str(out_json),
            ]
            if key == "plate":
                cmd_args += ["--ocr-qat", selected["ocr"]["qat_dir"]]
            _run_module("software.public_data.quant_public", cmd_args, repo_root)
        eval_reports[key] = json.loads(out_json.read_text(encoding="utf-8"))

    # 2. Official bundle_v3 build + verify (golden vectors from internal_validation)
    bundle_dir = args.out_dir / "bundle_v3"
    model_flags = [
        f"--model={key}={selected[key]['qat_dir']}"
        for key in ("coarse", "plate", "ocr", "helmet")
    ]
    if not (bundle_dir / "bundle.bin").is_file():
        _run_module(
            "software.public_data.quant_public",
            [
                "bundle", *model_flags,
                "--golden-built", str(args.built_v2),
                "--golden-split", "internal_validation",
                "--golden-rows", "2",
                "--threads", str(args.threads),
                "--out", str(bundle_dir),
            ],
            repo_root,
        )

    verify_json = args.out_dir / "bundle_v3_verify.json"
    if not verify_json.is_file():
        _run_module(
            "software.public_data.quant_public",
            [
                "verify",
                "--bundle", str(bundle_dir),
                *model_flags,
                "--built", str(args.built_v2),
                "--split", "internal_validation",
                "--rows", "8",
                "--coarse-chain", "4",
                "--oracle-samples", "24",
                "--threads", str(args.threads),
                "--out", str(verify_json),
            ],
            repo_root,
        )

    # 3. Official FPGA hw_handoff_v2 build + deep verify
    handoff_dir = args.out_dir / "hw_handoff_v2"
    if not (handoff_dir / "manifest.json").is_file():
        _run_module(
            "software.public_data.hw_handoff",
            ["build", "--bundle", str(bundle_dir), "--out", str(handoff_dir), "--no-acc"],
            repo_root,
        )
    _run_module(
        "software.public_data.hw_handoff",
        ["verify", "--package", str(handoff_dir), "--bundle", str(bundle_dir)],
        repo_root,
    )

    write_comparison_report(args.out_dir, eval_reports, selected, bundle_dir, handoff_dir)


if __name__ == "__main__":
    main()
