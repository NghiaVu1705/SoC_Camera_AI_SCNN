"""Chẩn đoán HOST hữu hạn R1/R2; không discovery/admission hoặc sửa nhãn.

Các phép đo dùng targets đã được caller admitted. Trace đối chiếu decoder thật,
giữ identity từng location và mọi GT; oracle tại reserved GT không là accuracy.
Không tự đọc ảnh/checkpoint hoặc chạy optimizer khi import.
"""
from __future__ import annotations

import copy
import hashlib
import math
import time

import numpy as np
import torch

from .tinycnn_student import CLASSES
from .tinycnn_student_decode import decode_student, _nms, _sigmoid
from .tinycnn_student_targets import student_loss
from .tinycnn_student_coco import complete_detection_counts


STAGES = ("valid_points", "raw_geometry", "clipped_geometry", "score", "topk", "nms", "cap300")


def tensor_state_digest(model):
    digest = hashlib.sha256()
    for name, tensor in sorted(model.state_dict().items()):
        value = tensor.detach().cpu().contiguous()
        digest.update(name.encode())
        digest.update(str((tuple(value.shape), value.dtype)).encode())
        digest.update(value.numpy().tobytes())
    return digest.hexdigest()


def _np(value):
    return value.detach().cpu().numpy() if isinstance(value, torch.Tensor) else np.asarray(value)


def aligned_iou(a, b):
    a, b = np.asarray(a, np.float64), np.asarray(b, np.float64)
    wh = np.maximum(np.minimum(a[..., 2:], b[..., 2:]) - np.maximum(a[..., :2], b[..., :2]), 0)
    inter = wh.prod(axis=-1)
    union = np.maximum(a[..., 2:] - a[..., :2], 0).prod(axis=-1) + np.maximum(b[..., 2:] - b[..., :2], 0).prod(axis=-1) - inter
    return np.divide(inter, union, out=np.zeros_like(inter), where=union > 0)


def _summary(values):
    a = np.asarray(values, np.float64).ravel()
    if not np.isfinite(a).all():
        raise FloatingPointError("Số đo không hữu hạn")
    return {"count": len(a), "mean": float(a.mean()) if len(a) else None,
            "median": float(np.median(a)) if len(a) else None,
            "l1": float(np.abs(a).sum()), "l2": float(np.linalg.norm(a)),
            "max_abs": float(np.abs(a).max()) if len(a) else 0.,
            "positive": int((a > 0).sum()), "negative": int((a < 0).sum()),
            "nonzero": int(np.count_nonzero(a))}


def gradient_diagnostics(outputs, targets):
    """Gradient tại head, tách positives/negatives/mask=false và từng loss."""
    heads = {s: h.detach().clone().requires_grad_(True) for s, h in outputs.items()}
    losses = student_loss(heads, targets)
    result = {"losses": {k: float(losses[k].detach()) for k in ("total", "class", "box", "quality")},
              "diagnostics": losses["diagnostics"], "by_loss": {}}
    masks = {}
    for stride in (4, 8):
        levels = [t["levels"][stride] for t in targets]
        ct = torch.stack([v["class_target"] for v in levels]).bool()
        cm = torch.stack([v["class_mask"] for v in levels])
        pm = torch.stack([v["positive_mask"] for v in levels])
        qm = torch.stack([v["quality_mask"] for v in levels])
        masks[stride] = {"class_positive": cm & ct, "class_negative": cm & ~ct,
                         "class_ignored": ~cm, "geometry_positive": pm[:, None].expand(-1, 4, -1, -1),
                         "geometry_ignored": ~pm[:, None].expand(-1, 4, -1, -1),
                         "quality_positive": qm & pm, "quality_negative": qm & ~pm,
                         "quality_ignored": ~qm}
    for loss_name in ("class", "box", "quality", "total"):
        grads = torch.autograd.grad(losses[loss_name], tuple(heads.values()), retain_graph=True, allow_unused=True)
        rows = {}
        for (stride, head), grad in zip(heads.items(), grads):
            disconnected = grad is None
            # Loss có thể không phụ thuộc level không có positives/known masks.
            # Đây là zero derivative, giữ cờ disconnected thay vì che mất nó.
            if disconnected:
                grad = torch.zeros_like(head)
            g = grad.detach().cpu()
            if not bool(torch.isfinite(g).all()):
                raise FloatingPointError("Gradient không hữu hạn")
            row = {}
            for name, mask in masks[stride].items():
                channel = g[:, :4] if name.startswith("class") else g[:, 4:8] if name.startswith("geometry") else g[:, 8]
                row[name] = _summary(channel[mask].numpy())
            row["class_by_class"] = {
                name: {kind: _summary(g[:, cls][masks[stride]["class_" + kind][:, cls]].numpy())
                       for kind in ("positive", "negative", "ignored")}
                for cls, name in enumerate(CLASSES)}
            row["autograd_disconnected_level"] = disconnected
            rows[str(stride)] = row
        result["by_loss"][loss_name] = rows
    ignored = [v[k]["max_abs"] for v in result["by_loss"]["total"].values()
               for k in ("class_ignored", "geometry_ignored", "quality_ignored")]
    result["mask_false_gradient_exact_zero"] = all(v == 0 for v in ignored)
    return result


def finite_difference(outputs, targets, probes, *, epsilon=1e-5, tolerance=1e-3):
    """Probes (loss, stride, NCHW index), double, ngoài points không trơn.

    Quality có stop-gradient IoU: chỉ class/quality logits được finite-diff;
    geometry probe dùng riêng box loss, tránh nhầm derivative target detach.
    Caller chọn probes cách biên min/max/abs/ReLU và kiểm epsilon prospective.
    """
    if not 0 < epsilon < .01 or not 0 < tolerance < 1:
        raise ValueError("epsilon/tolerance không hợp lệ")
    heads = {s: h.detach().cpu().double().clone().requires_grad_(True) for s, h in outputs.items()}
    rows = []
    for loss_name, stride, index in probes:
        if loss_name not in ("class", "box", "quality") or stride not in heads:
            raise ValueError("Probe không hợp lệ")
        channel = index[1]
        if loss_name == "quality" and 4 <= channel < 8:
            raise ValueError("Không finite-diff quality qua detached IoU geometry")
        losses = student_loss(heads, targets)
        derivative = torch.autograd.grad(losses[loss_name], heads[stride], allow_unused=True)[0]
        analytical = float(derivative[index]) if derivative is not None else 0.
        values = []
        for delta in (-epsilon, epsilon):
            shifted = {s: h.detach().clone() for s, h in heads.items()}
            shifted[stride][index] += delta
            values.append(float(student_loss(shifted, targets)[loss_name]))
        numerical = (values[1] - values[0]) / (2 * epsilon)
        absolute_error = abs(analytical - numerical)
        relative_error = absolute_error / max(abs(analytical), abs(numerical), 1e-8)
        rows.append({"loss": loss_name, "stride": stride, "index": [int(i) for i in index],
                     "analytical": analytical, "numerical": numerical,
                     "absolute_error": absolute_error, "relative_error": relative_error,
                     "pass": bool(relative_error <= tolerance)})
    return {"epsilon": epsilon, "tolerance": tolerance, "probes": rows,
            "pass": bool(rows) and all(r["pass"] for r in rows)}


def reservation_roundtrip(target, *, atol=1e-4, min_iou=.9999):
    gt_boxes = _np(target["boxes"])
    labels = _np(target["labels"])
    seen, rows = [], []
    for stride, level in target["levels"].items():
        pm, assigned = _np(level["positive_mask"]), _np(level["assigned_gt"])
        if not np.array_equal(pm, assigned >= 0):
            raise ValueError("Identity reservation/mask sai")
        for y, x in np.argwhere(pm):
            gt = int(assigned[y, x])
            if not 0 <= gt < len(gt_boxes):
                raise ValueError("GT index vượt phạm vi")
            if not bool(level["valid_mask"][y, x]) or not bool(level["quality_mask"][y, x]):
                raise ValueError("Known positive bị mask")
            cls = int(labels[gt])
            if not bool(level["class_mask"][cls, y, x]) or float(level["class_target"][cls, y, x]) != 1:
                raise ValueError("Known class positive bị mask")
            g = _np(level["geometry"][:, y, x]).astype(np.float64) * stride
            cx, cy = (x + .5) * stride, (y + .5) * stride
            box = np.array([cx-g[0], cy-g[1], cx+g[2], cy+g[3]])
            err, iou = float(np.abs(box-gt_boxes[gt]).max()), float(aligned_iou(box, gt_boxes[gt]))
            rows.append({"gt": gt, "stride": stride, "y": int(y), "x": int(x),
                         "max_abs_error": err, "iou": iou, "pass": err <= atol and iou >= min_iou})
            seen.append(gt)
    if sorted(seen) != list(range(len(gt_boxes))) or target["stats"]["reserved"] != len(gt_boxes):
        raise ValueError("GT bị mất hoặc reservation trùng")
    return {"gt_count": len(gt_boxes), "reserved": len(seen), "atol": atol, "min_iou": min_iou,
            "pass": all(r["pass"] for r in rows), "rows": rows, "assignment": target["stats"]}


def decode_trace(outputs, sample, *, score_threshold=.01, nms_iou=.5, pre_nms_topk=3000, max_detections=300):
    """Trace batch1, validated against public decoder's exact final arrays."""
    official = decode_student(outputs, score_threshold=score_threshold, valid_rects=[sample["valid_rect"]],
                              nms_iou=nms_iou, pre_nms_topk=pre_nms_topk, max_detections=max_detections)[0]
    if outputs[4].shape[0] != 1:
        raise ValueError("Trace chỉ batch1")
    rect = np.asarray(sample["valid_rect"], np.float64)
    rows = []
    for stride in (4, 8):
        head = _np(outputs[stride])[0].astype(np.float64)
        h, w = head.shape[1:]
        yy, xx = np.mgrid[:h, :w]
        cx, cy = (xx.ravel()+.5)*stride, (yy.ravel()+.5)*stride
        cls = head[:4].reshape(4, -1).argmax(0)
        cp = _sigmoid(head[:4].reshape(4, -1)[cls, np.arange(h*w)])
        qp = _sigmoid(head[8].ravel())
        g = head[4:8].reshape(4, -1).T * stride
        raw = np.stack([cx-g[:, 0], cy-g[:, 1], cx+g[:, 2], cy+g[:, 3]], 1)
        clipped = np.clip(raw, rect[[0, 1, 0, 1]], rect[[2, 3, 2, 3]])
        valid = (cx >= rect[0]) & (cx < rect[2]) & (cy >= rect[1]) & (cy < rect[3])
        for index in np.flatnonzero(valid):
            rows.append({"location": [stride, int(index//w), int(index % w)], "label": int(cls[index]),
                         "class_probability": float(cp[index]), "quality": float(qp[index]),
                         "score": float(cp[index]*qp[index]), "raw_box": raw[index], "box": clipped[index]})
    raw_ok = np.array([bool((r["raw_box"][2:] > r["raw_box"][:2]).all()) for r in rows], dtype=bool)
    clip_ok = np.array([bool((r["box"][2:] > r["box"][:2]).all()) for r in rows], dtype=bool)
    scores = np.array([r["score"] for r in rows])
    boxes = np.asarray([r["box"] for r in rows]).reshape(-1, 4)
    labels = np.array([r["label"] for r in rows], np.int64)
    indices = np.flatnonzero(clip_ok & (scores >= score_threshold))
    topk = indices[np.argsort(-scores[indices], kind="stable")[:pre_nms_topk]]
    nms = topk[_nms(boxes[topk], scores[topk], labels[topk], nms_iou)]
    cap = nms[:max_detections]
    if not (np.array_equal(boxes[cap], official["boxes"]) and np.array_equal(scores[cap], official["scores"])
            and np.array_equal(labels[cap], official["labels"])):
        raise RuntimeError("Trace khác decoder pinned")
    stages = dict(zip(STAGES, (np.arange(len(rows)), np.flatnonzero(raw_ok), np.flatnonzero(clip_ok),
                              indices, topk, nms, cap)))
    target = sample["target"]
    reservation_roundtrip(target)
    by_location = {tuple(r["location"]): i for i, r in enumerate(rows)}
    gt_rows = []
    for stride, level in target["levels"].items():
        for y, x in np.argwhere(_np(level["positive_mask"])):
            gt = int(level["assigned_gt"][y, x])
            row_index = by_location[(stride, int(y), int(x))]
            row = rows[row_index]
            cls = int(sample["labels"][gt])
            iou = float(aligned_iou(row["raw_box"], sample["boxes"][gt]))
            clipped_iou = float(aligned_iou(row["box"], sample["boxes"][gt]))
            area = float(np.prod(sample["boxes"][gt, 2:]-sample["boxes"][gt, :2]))
            gt_rows.append({"gt": gt, "true_class": cls, "predicted_class": row["label"],
                            "size": "small" if area < 32**2 else "medium" if area < 96**2 else "large",
                            "location": row["location"], "class_correct": row["label"] == cls,
                            "raw_iou": iou, "clipped_iou": clipped_iou, "quality": row["quality"],
                            "score": row["score"], "class_probability": row["class_probability"],
                            "quality_abs_error": abs(row["quality"]-iou),
                            "survives": {name: bool(row_index in ids) for name, ids in stages.items()}})
    stage_stats = {}
    for name, ids in stages.items():
        ious = aligned_iou(boxes[ids, None], sample["boxes"][None])
        class_matches = labels[ids, None] == sample["labels"][None]
        matched = (ious >= .5) & class_matches
        stage_stats[name] = {"candidates": len(ids), "gt_with_any_class_iou_match": int(matched.any(0).sum()),
                             "reserved_surviving": sum(r["survives"][name] for r in gt_rows)}
    # Raw-stage matching must use raw boxes instead of clipped geometry.
    raw_boxes = np.asarray([r["raw_box"] for r in rows]).reshape(-1, 4)
    for name in ("valid_points", "raw_geometry"):
        ids = stages[name]
        matches = (aligned_iou(raw_boxes[ids, None], sample["boxes"][None]) >= .5) & (labels[ids, None] == sample["labels"][None])
        stage_stats[name]["gt_with_any_class_iou_match"] = int(matches.any(0).sum())
    return {"stages": stage_stats, "reserved_gt": sorted(gt_rows, key=lambda r: r["gt"]),
            "decoder_stats": official["stats"], "decoder_exact_match": True,
            "prediction": official, "note": "Stage any-match là coverage có thể, chưa one-to-one detector recall."}


def oracle_summary(rows):
    def record(selected):
        n = len(selected)
        return {"support": n, "class_correct": sum(r["class_correct"] for r in selected),
                "joint_correct": sum(r["class_correct"] and r["raw_iou"] >= .5 for r in selected),
                "class_rate": sum(r["class_correct"] for r in selected)/n if n else None,
                "joint_rate": sum(r["class_correct"] and r["raw_iou"] >= .5 for r in selected)/n if n else None,
                "paired_quality_mae": float(np.mean([r["quality_abs_error"] for r in selected])) if n else None,
                "quality": _summary([r["quality"] for r in selected]),
                "raw_iou": _summary([r["raw_iou"] for r in selected])}
    confusion = np.zeros((4, 4), np.int64)
    for row in rows:
        confusion[row["true_class"], row["predicted_class"]] += 1
    return {"overall": record(rows), "per_class": {c: record([r for r in rows if r["true_class"] == i]) for i, c in enumerate(CLASSES)},
            "per_size": {s: record([r for r in rows if r["size"] == s]) for s in ("small", "medium", "large")},
            "class_size": {c: {s: record([r for r in rows if r["true_class"] == i and r["size"] == s]) for s in ("small", "medium", "large")} for i, c in enumerate(CLASSES)},
            "confusion_true_rows_predicted_columns": confusion.tolist(),
            "quality_pairs": [{k: r[k] for k in ("gt", "quality", "raw_iou", "quality_abs_error", "true_class", "size")} for r in rows],
            "scope": "Oracle tại GT reservation; không detector accuracy/generalization."}


def bn_clone_diagnostics(model, images, *, rtol=1e-4, atol=1e-5):
    if next(model.parameters()).device.type != "cpu" or images.device.type != "cpu":
        raise ValueError("BN/fold tolerance chỉ CPU")
    before, modes = tensor_state_digest(model), [m.training for m in model.modules()]
    ev, tr = copy.deepcopy(model).eval(), copy.deepcopy(model).train()
    folded = ev.fused_copy()
    with torch.no_grad():
        eo, to, fo = ev(images), tr(images), folded(images)
    equality = {str(s): {"allclose": bool(torch.allclose(eo[s], fo[s], rtol=rtol, atol=atol)),
                         "max_abs_error": float((eo[s]-fo[s]).abs().max()),
                         "train_eval_max_abs_difference": float((to[s]-eo[s]).abs().max())} for s in (4, 8)}
    untouched = before == tensor_state_digest(model) and modes == [m.training for m in model.modules()]
    if not untouched:
        raise RuntimeError("Model gốc bị thay đổi")
    return {"eval": eo, "train": to, "fold": fo,
            "report": {"fold": equality, "rtol": rtol, "atol": atol, "original_unchanged": untouched,
                       "train_clone_buffers_changed": tensor_state_digest(tr) != before,
                       "pass": all(v["allclose"] for v in equality.values())}}


def evaluate_model(model, samples, decoder):
    predictions, rows, traces = [], [], []
    clone = copy.deepcopy(model).eval()
    with torch.no_grad():
        for sample in samples:
            out = clone(sample["image"][None])
            trace = decode_trace(out, sample, **decoder)
            predictions.append(trace.pop("prediction"))
            rows.extend(trace["reserved_gt"])
            traces.append({"image_id": sample["image_id"], **trace})
    metrics = complete_detection_counts(predictions, samples, score_threshold=decoder["score_threshold"])
    supported = [r["f1"] for r in metrics["per_class"].values() if r["recall"] is not None]
    metrics["macro_f1_supported_classes"] = float(np.mean(supported)) if supported else None
    metrics["macro_f1_four_classes"] = float(np.mean(supported)) if len(supported) == 4 else None
    return {"oracle": oracle_summary(rows), "full_decode": metrics, "traces": traces,
            "finite": True, "coverage": "supplied_COCO_four_categories_with_crowd_ignored"}


def memorization_gate(evaluation, count):
    if count not in (1, 8):
        raise ValueError("R2 chỉ 1 hoặc 8 ảnh")
    oracle = evaluation["oracle"]["overall"]
    coverage = evaluation.get("coverage") == "supplied_COCO_four_categories_with_crowd_ignored"
    cls, joint = (1., .95) if count == 1 else (.95, .90)
    checks = {"positive_support": oracle["support"] > 0,
              "class": oracle["class_rate"] is not None and oracle["class_rate"] >= cls,
              "joint_iou50": oracle["joint_rate"] is not None and oracle["joint_rate"] >= joint,
              "complete_coverage": coverage, "finite": evaluation.get("finite") is True,
              "full_decode_f1": coverage and evaluation["full_decode"]["overall"]["f1"] is not None
              and evaluation["full_decode"]["overall"]["f1"] >= .90}
    if count == 8:
        checks["four_classes_supported"] = all(r["support"] > 0 for r in evaluation["oracle"]["per_class"].values())
    return {"pass": all(checks.values()), "checks": checks, "class_required": cls, "joint_required": joint,
            "scope": "Memorization train-only; không generalization."}


def bounded_fit(model, samples, *, max_steps, max_seconds, learning_rate=.002, weight_decay=.0001, clock=time.monotonic, observer=None):
    """Scratch FP32, no aug/KD; fixed cyclic order, finite checks, wall guard.

    Guard trước/sau mỗi update; synchronous kernel có thể vượt hạn một update.
    Vượt hạn không PASS, không thêm update hoặc tự gia hạn/retry.
    """
    n = len(samples)
    limits = {1: (200, 180), 8: (1000, 900)}
    if n not in limits or type(max_steps) is not int or not 0 < max_steps <= limits[n][0] or not 0 < max_seconds <= limits[n][1]:
        raise ValueError("Budget R2 không hợp lệ")
    if next(model.parameters()).device.type != "cpu":
        raise ValueError("Runner R2 v1 chỉ CPU")
    for sample in samples:
        reservation_roundtrip(sample["target"])
        if not len(sample["boxes"]):
            raise ValueError("Input R2 không positive support")
    optimizer = torch.optim.AdamW(model.parameters(), lr=learning_rate, weight_decay=weight_decay)
    model.train()
    start = clock()
    records, reason = [], "step_cap"
    for step in range(max_steps):
        if clock()-start >= max_seconds:
            reason = "wall_cap_before_update"
            break
        sample = samples[step % n]
        optimizer.zero_grad(set_to_none=True)
        out = model(sample["image"][None])
        loss = student_loss(out, [sample["target"]])
        loss["total"].backward()
        norms = []
        for name, param in model.named_parameters():
            if param.grad is None or not bool(torch.isfinite(param.grad).all()):
                raise FloatingPointError(f"Missing/nonfinite gradient: {name}")
            norms.append(float(param.grad.detach().double().square().sum()))
        optimizer.step()
        for value in list(model.state_dict().values()) + [v for state in optimizer.state.values() for v in state.values() if isinstance(v, torch.Tensor)]:
            if value.is_floating_point() and not bool(torch.isfinite(value).all()):
                raise FloatingPointError("Nonfinite model/optimizer state")
        elapsed = clock()-start
        record = {"step": step+1, "image_id": sample["image_id"], "elapsed_seconds": elapsed,
                  "gradient_l2": math.sqrt(math.fsum(norms)),
                  "loss": {k: float(loss[k].detach()) for k in ("total", "class", "box", "quality")},
                  "assignment": sample["target"]["stats"], "loss_masks": loss["diagnostics"]}
        records.append(record)
        if observer is not None:
            observer(record)
        if elapsed >= max_seconds:
            reason = "wall_cap_after_update"
            break
    elapsed = clock()-start
    return {"updates": len(records), "stop_reason": reason, "elapsed_seconds": elapsed,
            "wall_cap_respected": elapsed <= max_seconds, "records": records,
            "optimizer": "AdamW", "learning_rate": learning_rate, "weight_decay": weight_decay,
            "order": [s["image_id"] for s in samples], "augmentation": False, "kd": False,
            "silent_drop": 0, "finite": True}
