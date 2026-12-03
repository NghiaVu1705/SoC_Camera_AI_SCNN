"""R3 quality-only: beta2 control nguyên bản, beta1 treatment; không data IO."""
from __future__ import annotations

import copy
import math
import time

import numpy as np
import torch
from torch.nn import functional as F

from .tinycnn_student_targets import student_loss, _decoded_geometry, _aligned_iou
from .tinycnn_student_decode import decode_student
from .tinycnn_student_coco import complete_detection_counts
from .tinycnn_r_diagnostics import reservation_roundtrip, oracle_summary, tensor_state_digest, aligned_iou
from .tinycnn_r_fp_audit import candidate_ledger


def quality_loss(outputs, targets, beta=1):
    """Class/box unchanged; single exponent beta2->beta1, no epsilon/knob."""
    if type(beta) is not int or beta not in (1, 2):
        raise ValueError("R3 chỉ beta1 hoặc pinned beta2")
    base = student_loss(outputs, targets)
    if beta == 2:
        return base
    first = outputs[4]
    total_quality = first.sum()*0
    positives = 0
    for stride in (4, 8):
        raw = outputs[stride]
        for batch, target in enumerate(targets):
            level = target["levels"][stride]
            pm = level["positive_mask"].to(raw.device)
            qm = level["quality_mask"].to(raw.device)
            gt = level["geometry"].to(device=raw.device, dtype=raw.dtype)
            count = int(pm.sum()); positives += count
            qtarget = torch.zeros_like(raw[batch, 8])
            if count:
                y, x = torch.where(pm)
                predicted = raw[batch, 4:8].permute(1, 2, 0)[y, x].contiguous()
                truth = gt.permute(1, 2, 0)[y, x].contiguous()
                points = torch.stack([(x.to(raw.dtype)+.5)*stride, (y.to(raw.dtype)+.5)*stride], dim=1)
                iou = _aligned_iou(_decoded_geometry(predicted, points, stride), _decoded_geometry(truth, points, stride))
                qtarget[y, x] = iou.detach()
            if bool(qm.any()):
                z, t = raw[batch, 8][qm].contiguous(), qtarget[qm].contiguous()
                bce = F.binary_cross_entropy_with_logits(z, t, reduction="none")
                # abs tại t=p có Torch derivative0, không sqrt-square NaN.
                total_quality = total_quality + (bce*(t-z.sigmoid()).abs()).sum()
    quality = total_quality/max(positives, 1)
    total = base["class"]+base["box"]+quality
    if not bool(torch.isfinite(total)):
        raise FloatingPointError("R3 loss không hữu hạn")
    diagnostics = dict(base["diagnostics"])
    diagnostics["quality_policy"] = "separate_iou_focal_beta1_positive_normalization"
    return {"total": total, "class": base["class"], "box": base["box"], "quality": quality, "diagnostics": diagnostics}


def _grad_summary(values):
    values = values.detach().double()
    if not bool(torch.isfinite(values).all()):
        raise FloatingPointError("Head gradient không hữu hạn")
    return {"elements": values.numel(), "signed_sum": float(values.sum()), "l1": float(values.abs().sum()),
            "l2": float(values.square().sum().sqrt()), "max_abs": float(values.abs().max()) if values.numel() else 0.}


def bounded_quality_fit(model, samples, *, beta, max_steps=1000, max_seconds=900, learning_rate=.002,
                        weight_decay=.0001, clock=time.monotonic, observer=None, outer_guard=None):
    if len(samples) != 16 or type(max_steps) is not int or not 0 < max_steps <= 1000 or not 0 < max_seconds <= 900:
        raise ValueError("R3 cần16inputs/caps1000updates/900s")
    if next(model.parameters()).device.type != "cpu":
        raise ValueError("R3 v1 chỉ CPU")
    for sample in samples:
        reservation_roundtrip(sample["target"])
        if not len(sample["boxes"]):
            raise ValueError("Không silent-drop unknown/empty input")
    start = clock()
    optimizer = torch.optim.AdamW(model.parameters(), lr=learning_rate, weight_decay=weight_decay)
    if optimizer.state:
        raise RuntimeError("Optimizer phải fresh")
    model.train()
    initial = tensor_state_digest(model)
    records, reason = [], "step_cap"
    for step in range(max_steps):
        if outer_guard: outer_guard("before_update")
        if clock()-start >= max_seconds:
            reason = "wall_cap_before_update"; break
        sample = samples[step % 16]
        optimizer.zero_grad(set_to_none=True)
        outputs = model(sample["image"][None])
        for h in outputs.values(): h.retain_grad()
        losses = quality_loss(outputs, [sample["target"]], beta)
        losses["total"].backward()
        norms = []
        for name, parameter in model.named_parameters():
            if parameter.grad is None or not bool(torch.isfinite(parameter.grad).all()):
                raise FloatingPointError(f"Missing/nonfinite model gradient: {name}")
            norms.append(float(parameter.grad.detach().double().square().sum()))
        head_rows = {}
        for stride, raw in outputs.items():
            level = sample["target"]["levels"][stride]
            if raw.grad is None:
                raise FloatingPointError("Missing retained head gradient")
            cm, ct, qm, pm = level["class_mask"], level["class_target"].bool(), level["quality_mask"], level["positive_mask"]
            g = raw.grad[0]
            head_rows[str(stride)] = {
                "class_positive": _grad_summary(g[:4][cm & ct]), "class_negative": _grad_summary(g[:4][cm & ~ct]),
                "quality_positive": _grad_summary(g[8][qm & pm]), "quality_negative": _grad_summary(g[8][qm & ~pm]),
                "class_mask_false": _grad_summary(g[:4][~cm]), "quality_mask_false": _grad_summary(g[8][~qm]),
                "geometry_mask_false": _grad_summary(g[4:8][:, ~pm])}
            if any(head_rows[str(stride)][key]["max_abs"] != 0 for key in ("class_mask_false", "quality_mask_false", "geometry_mask_false")):
                raise RuntimeError("Masked head gradients phải0")
        optimizer.step()
        states = list(model.state_dict().values())+[v for state in optimizer.state.values() for v in state.values() if isinstance(v, torch.Tensor)]
        if any(v.is_floating_point() and not bool(torch.isfinite(v).all()) for v in states):
            raise FloatingPointError("Nonfinite model/optimizer state")
        elapsed = clock()-start
        row = {"step": step+1, "image_id": sample["image_id"], "beta": beta, "elapsed_seconds": elapsed,
               "loss": {k: float(losses[k].detach()) for k in ("total", "class", "box", "quality")},
               "gradient_l2": math.sqrt(math.fsum(norms)), "head_gradients": head_rows,
               "assignment": sample["target"]["stats"], "loss_masks": losses["diagnostics"]}
        records.append(row)
        if observer: observer(row)
        if outer_guard: outer_guard("after_update")
        if elapsed >= max_seconds:
            reason = "wall_cap_after_update"; break
    elapsed = clock()-start
    return {"initial_state_sha256": initial, "updates": len(records), "stop_reason": reason, "elapsed_seconds": elapsed,
            "wall_cap_respected": elapsed <= max_seconds, "all_steps_complete": len(records) == max_steps,
            "finite": True, "silent_drop": 0, "optimizer_state_initially_empty": True,
            "order": [s["image_id"] for s in samples], "records": records}


def evaluate_quality(model, samples, decoder, r300_decoder, guard=None):
    before = tensor_state_digest(model)
    clone = copy.deepcopy(model).eval()
    predictions, r300_predictions, all_oracles, images = [], [], [], []
    observed = []
    hook = clone.register_forward_pre_hook(lambda module, inputs: observed.append(len(observed)))
    try:
        with torch.no_grad():
            for sample in samples:
                if guard: guard("before_eval_forward")
                outputs = clone(sample["image"][None])
                if guard: guard("after_eval_forward")
                trace = candidate_ledger(outputs, sample, decoder)
                predictions.append(trace.pop("prediction"))
                r300_predictions.append(decode_student(outputs, valid_rects=[sample["valid_rect"]], **r300_decoder)[0])
                rows = []
                for stride, level in sample["target"]["levels"].items():
                    raw = outputs[stride][0].cpu().numpy().astype(np.float64)
                    for y, x in np.argwhere(level["positive_mask"].numpy()):
                        gt = int(level["assigned_gt"][y, x]); cls = int(sample["labels"][gt])
                        cx, cy = (x+.5)*stride, (y+.5)*stride
                        g = raw[4:8, y, x]*stride
                        box = np.array([cx-g[0], cy-g[1], cx+g[2], cy+g[3]])
                        iou = float(aligned_iou(box, sample["boxes"][gt]))
                        quality = float(1/(1+np.exp(-np.clip(raw[8, y, x], -80, 80))))
                        area = float(np.prod(sample["boxes"][gt, 2:]-sample["boxes"][gt, :2]))
                        rows.append({"gt": gt, "true_class": cls, "predicted_class": int(raw[:4, y, x].argmax()),
                                     "class_correct": int(raw[:4, y, x].argmax()) == cls, "quality": quality, "raw_iou": iou,
                                     "quality_abs_error": abs(quality-iou), "size": "small" if area < 32**2 else "medium" if area < 96**2 else "large"})
                all_oracles.extend(rows)
                images.append({"image_id": sample["image_id"], "trace": trace,
                               "reservation": reservation_roundtrip(sample["target"]), "oracle": oracle_summary(rows)})
                if guard: guard("after_cached_decoders")
    finally:
        hook.remove()
    counts = complete_detection_counts(predictions, samples, score_threshold=decoder["score_threshold"])
    r300 = complete_detection_counts(r300_predictions, samples, score_threshold=0.)
    f1 = [r["f1"] for r in counts["per_class"].values()]
    supported = all(r["recall"] is not None for r in counts["per_class"].values())
    macro = float(np.mean(f1)) if supported and all(v is not None for v in f1) else None
    if len(observed) != len(samples) or before != tensor_state_digest(model) or before != tensor_state_digest(clone):
        raise RuntimeError("Eval counter/state preservation sai")
    return {"oracle": oracle_summary(all_oracles), "full_decode": counts, "macro_f1_four_classes": macro,
            "r300": r300, "inputs": images, "observed_eval_forwards": len(observed),
            "original_unchanged": True, "finite": True, "all_gt_reservations_preserved": all(x["reservation"]["pass"] for x in images)}


def compare_pair(a, b, criteria):
    identity = (a["initial_state_sha256"] == b["initial_state_sha256"]
                and a["order"] == b["order"] and a["seed"] == b["seed"]
                and a["contract_sha256"] == b["contract_sha256"] and a["fit"]["updates"] == b["fit"]["updates"] == 1000
                and a["arm"] == "A_beta2" and b["arm"] == "B_beta1")
    valid = identity and all(x["numeric_cap_valid"] and x["pins_unchanged"] for x in (a, b))
    if not valid:
        return {"decision": "INVALID_NO_ADOPT", "checks": {"valid_matched_pair": False}, "adopted": False,
                "scope": "Numeric/cap/identity fail; không causal conclusion hoặc gate relaxation"}
    ae, be = a["evaluation"], b["evaluation"]
    aq, bq = ae["oracle"]["overall"]["paired_quality_mae"], be["oracle"]["overall"]["paired_quality_mae"]
    classes = ae["full_decode"]["per_class"]
    supported = all(ae["oracle"]["per_class"][c]["support"] > 0 and be["oracle"]["per_class"][c]["support"] > 0 for c in classes)
    recall_deltas = {c: be["full_decode"]["per_class"][c]["recall"]-classes[c]["recall"] for c in classes} if supported else None
    macro_delta = be["macro_f1_four_classes"]-ae["macro_f1_four_classes"] if supported else None
    r300_delta = be["r300"]["overall"]["recall"]-ae["r300"]["overall"]["recall"]
    checks = {"valid_matched_pair": valid, "four_class_support": supported,
              "quality_mae": aq-bq >= criteria["quality_mae_control_minus_treatment_min"],
              "macro_f1": macro_delta is not None and macro_delta >= criteria["macro_f1_treatment_minus_control_min"],
              "r300_retention": r300_delta >= criteria["r300_treatment_minus_control_min"],
              "per_class_retention": recall_deltas is not None and all(v >= criteria["each_class_recall_treatment_minus_control_min"] for v in recall_deltas.values())}
    decision = "INVALID_NO_ADOPT" if not valid else "HEADROOM_UNAVAILABLE_NO_ADOPT" if aq < .10 else "ACCEPT_HYPOTHESIS_TRAIN_ONLY" if all(checks.values()) else "HYPOTHESIS_NOT_ACCEPTED_NO_ADOPT"
    return {"decision": decision, "checks": checks, "quality_mae_improvement": aq-bq,
            "macro_f1_delta": macro_delta, "r300_delta": r300_delta, "per_class_recall_deltas": recall_deltas,
            "adopted": False, "scope": "One-seed TRAIN16 trial; không independent quality/generalization/native/board PASS"}
