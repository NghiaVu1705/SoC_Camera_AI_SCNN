"""FP/BN audit HOST mới: provenance decoder, matching và cached-head gradients.

Không đọc dữ liệu hoặc checkpoint khi import; không optimizer/model backward.
Identity location được carry qua indices, không reverse-match floating boxes.
"""
from __future__ import annotations

import copy
import time

import numpy as np
import torch

from .tinycnn_student_decode import decode_student, _sigmoid
from .tinycnn_student_targets import student_loss, _decoded_geometry, _aligned_iou
from .tinycnn_student_coco import complete_detection_counts
from .tinycnn_r_diagnostics import aligned_iou, tensor_state_digest, oracle_summary


class AuditBudget:
    def __init__(self, seconds=60., clock=time.monotonic, started=None):
        if not 0 < seconds <= 60:
            raise ValueError("Audit tối đa60 giây")
        self.clock, self.seconds = clock, seconds
        self.started = clock() if started is None else started
        self.forwards = self.head_calls = 0
        self.stages = []

    def check(self, stage):
        elapsed = self.clock()-self.started
        self.stages.append({"stage": stage, "elapsed_seconds": elapsed})
        if elapsed >= self.seconds:
            raise TimeoutError(f"Audit wall-cap: {stage}, elapsed={elapsed}")

    def forward(self):
        self.check("before_forward")
        if self.forwards >= 2:
            raise ValueError("Không thêm forward thứ3")
        self.forwards += 1

    def head_call(self):
        self.check("before_head_gradient")
        if self.head_calls >= 4:
            raise ValueError("Không thêm head-gradient call thứ5")
        self.head_calls += 1

    def report(self):
        return {"forwards": self.forwards, "head_gradient_calls": self.head_calls,
                "optimizer_updates": 0, "model_backward_calls": 0,
                "elapsed_seconds": self.clock()-self.started, "max_seconds": self.seconds,
                "stages": self.stages}


def _np(value):
    return value.detach().cpu().numpy() if isinstance(value, torch.Tensor) else np.asarray(value)


def _best(overlaps, indices):
    if not len(indices):
        return {"gt": None, "overlap": None, "ties": []}
    values = overlaps[indices]
    best = float(values.max())
    ties = indices[values == best].tolist()
    return {"gt": int(ties[0]), "overlap": best, "ties": [int(v) for v in ties]}


def _protocol_iou(box, gt):
    # Giữ dtype/arithmetic đúng complete_detection_counts, cả GT FP32 area.
    area = float(np.maximum(box[2:]-box[:2], 0).prod())
    overlap = np.maximum(np.minimum(gt[:, 2:], box[2:])-np.maximum(gt[:, :2], box[:2]), 0).prod(1)
    union = np.maximum(gt[:, 2:]-gt[:, :2], 0).prod(1)+area-overlap
    return overlap/np.maximum(union, 1e-12)


def matching_ledger(prediction, sample, threshold=.5):
    """Public complete_counts exact protocol: available GT trước crowd trước FP."""
    # Public validation + authoritative count reference trước custom matching.
    reference = complete_detection_counts([prediction], [sample], iou_threshold=threshold, score_threshold=0.)
    gt, labels = sample["boxes"], sample["labels"]
    available = np.ones(len(gt), bool)
    rows = [None]*len(prediction["boxes"])
    order = np.argsort(-prediction["scores"], kind="stable")
    for cls in range(4):
        same = np.flatnonzero(labels == cls)
        crowd_ids = np.flatnonzero(sample["ignore_labels"] == cls)
        crowd = sample["ignore_boxes"][crowd_ids]
        for idx in order:
            if prediction["labels"][idx] != cls:
                continue
            box = prediction["boxes"][idx]
            overlaps = _protocol_iou(box, gt)
            candidates = same[available[same]]
            best_available = _best(overlaps, candidates)
            same_best = _best(overlaps, same)
            any_best = _best(overlaps, np.arange(len(gt)))
            area = float(np.maximum(box[2:]-box[:2], 0).prod())
            inter = np.maximum(np.minimum(crowd[:, 2:], box[2:])-np.maximum(crowd[:, :2], box[:2]), 0).prod(1)
            coverage = inter/max(area, 1e-12)
            crowd_best = _best(coverage, np.arange(len(crowd)))
            consumed = [int(i) for i in same if not available[i] and overlaps[i] >= threshold]
            row = {"prediction_index": int(idx), "same_class_best": same_best, "any_class_best": any_best,
                   "best_available_same_class": best_available, "same_class_consumed_qualifiers": consumed,
                   "crowd_prediction_area_coverage": crowd_best, "crowd_original_indices": crowd_ids.tolist(),
                   "matched_gt": None, "fp_subtype": None}
            if best_available["gt"] is not None and best_available["overlap"] >= threshold:
                matched = best_available["gt"]
                available[matched] = False
                row.update(outcome="TP", matched_gt=matched)
            elif len(coverage) and float(coverage.max()) >= threshold:
                row.update(outcome="CROWD_IGNORED")
            else:
                if consumed:
                    subtype = "DUPLICATE_CONSUMED_SAME_CLASS_GT"
                elif any_best["gt"] is not None and any_best["overlap"] >= threshold:
                    subtype = "WRONG_CLASS_GT_OVERLAP"
                else:
                    subtype = "NO_QUALIFYING_GT"
                row.update(outcome="FP", fp_subtype=subtype)
            rows[int(idx)] = row
    counts = {"tp": sum(r["outcome"] == "TP" for r in rows), "fp": sum(r["outcome"] == "FP" for r in rows),
              "fn": int(available.sum()), "crowd_ignored": sum(r["outcome"] == "CROWD_IGNORED" for r in rows)}
    if any(counts[k] != reference["overall"][k] for k in counts):
        raise RuntimeError("Matching ledger khác complete_counts pinned")
    return {"rows": rows, "fn_gt_indices": np.flatnonzero(available).tolist(), "counts": reference,
            "exact_counts_match": True, "protocol": "available same-class GT first, then same-class crowd prediction-area coverage, then FP"}


def candidate_ledger(outputs, sample, decoder):
    """Giữ đủ post-topk rows + NMS suppressor/source; exact public decoder."""
    if outputs[4].shape[0] != 1 or outputs[4].device.type != "cpu":
        raise ValueError("Audit batch1 CPU")
    official = decode_student(outputs, valid_rects=[sample["valid_rect"]], **decoder)[0]
    rectangle = np.asarray(sample["valid_rect"], np.float64)
    candidates = []
    for stride in (4, 8):
        head = _np(outputs[stride])[0].astype(np.float64)
        h, w = head.shape[1:]
        for y, x in np.ndindex(h, w):
            cx, cy = (x+.5)*stride, (y+.5)*stride
            if not (rectangle[0] <= cx < rectangle[2] and rectangle[1] <= cy < rectangle[3]):
                continue
            logits = head[:4, y, x]
            cls = int(logits.argmax())
            cp, qp = _sigmoid(logits), float(_sigmoid(head[8, y, x]))
            score = float(cp[cls]*qp)
            if score < decoder["score_threshold"]:
                continue
            g = head[4:8, y, x]*stride
            raw = np.asarray([cx-g[0], cy-g[1], cx+g[2], cy+g[3]])
            clipped = np.clip(raw, rectangle[[0, 1, 0, 1]], rectangle[[2, 3, 2, 3]])
            if np.any(clipped[2:] <= clipped[:2]):
                continue
            level = sample["target"]["levels"][stride]
            assigned = int(level["assigned_gt"][y, x])
            pm = bool(level["positive_mask"][y, x])
            qtarget = 0.
            if pm:
                # Exact FP32 target arithmetic của student_loss, khác raw-IoU
                # diagnostic FP64; không dùng GT original làm proxy target.
                dtype = outputs[stride].dtype
                point = torch.tensor([[cx, cy]], dtype=dtype)
                predicted = outputs[stride][0, 4:8, y, x][None]
                truth = level["geometry"][:, y, x].to(dtype=dtype)[None]
                qtarget = float(_aligned_iou(_decoded_geometry(predicted, point, stride),
                                            _decoded_geometry(truth, point, stride)).detach()[0])
            same_gt = np.flatnonzero(sample["labels"] == cls)
            raw_overlaps = aligned_iou(raw[None], sample["boxes"])
            clipped_overlaps = aligned_iou(clipped[None], sample["boxes"])
            crowd_ids = np.flatnonzero(sample["ignore_labels"] == cls)
            crowd = sample["ignore_boxes"][crowd_ids]
            inter = np.maximum(np.minimum(crowd[:, 2:], clipped[2:])-np.maximum(crowd[:, :2], clipped[:2]), 0).prod(1)
            crowd_coverage = inter/max(float(np.prod(clipped[2:]-clipped[:2])), 1e-12)
            row = {"image_id": sample["image_id"], "location": [stride, y, x],
                   "source_index_before_topk": len(candidates), "label": cls,
                   "class_probabilities": cp.tolist(), "quality": qp, "score": score,
                   "raw_box": raw.tolist(), "box": clipped.tolist(),
                   "valid_mask": bool(level["valid_mask"][y, x]), "ignore_mask": bool(level["ignore_mask"][y, x]),
                   "positive_mask": pm, "assigned_gt": assigned if assigned >= 0 else None,
                   "class_target": _np(level["class_target"][:, y, x]).tolist(),
                   "class_mask": _np(level["class_mask"][:, y, x]).tolist(),
                   "negative_mask": _np(level["negative_mask"][:, y, x]).tolist(),
                   "quality_mask": bool(level["quality_mask"][y, x]), "quality_target_raw_iou": qtarget,
                   "quality_target_arithmetic": "exact student_loss decoded FP32 (or supplied head dtype), detached IoU",
                   "best_raw_any_gt": _best(raw_overlaps, np.arange(len(sample["boxes"]))),
                   "best_raw_same_class_gt": _best(raw_overlaps, same_gt),
                   "best_clipped_any_gt": _best(clipped_overlaps, np.arange(len(sample["boxes"]))),
                   "best_clipped_same_class_gt": _best(clipped_overlaps, same_gt),
                   "best_same_class_crowd_coverage": _best(crowd_coverage, np.arange(len(crowd))),
                   "crowd_original_indices": crowd_ids.tolist()}
            candidates.append(row)
    order = np.argsort(-np.array([r["score"] for r in candidates]), kind="stable")[:decoder["pre_nms_topk"]]
    ledger = [candidates[int(i)] for i in order]
    # Same stable _nms algorithm, retaining suppressor provenance explicitly.
    boxes = np.asarray([r["box"] for r in ledger], np.float64).reshape(-1, 4)
    scores = np.asarray([r["score"] for r in ledger], np.float64)
    labels = np.asarray([r["label"] for r in ledger], np.int64)
    pending = np.argsort(-scores, kind="stable")
    keep = []
    for rank, row in enumerate(ledger):
        row.update(topk_rank=rank, survives_nms=False, survives_cap=False, suppressor_location=None)
    while len(pending):
        current = int(pending[0]); keep.append(current)
        ledger[current]["survives_nms"] = True
        rest = pending[1:]
        overlap = aligned_iou(boxes[current][None], boxes[rest])
        suppress = (labels[rest] == labels[current]) & (overlap > decoder["nms_iou"])
        for discarded in rest[suppress]:
            ledger[int(discarded)]["suppressor_location"] = ledger[current]["location"]
        pending = rest[~suppress]
    final = keep[:decoder["max_detections"]]
    prediction = {"boxes": boxes[final], "scores": scores[final], "labels": labels[final]}
    if any(not np.array_equal(prediction[k], official[k]) for k in prediction):
        raise RuntimeError("Location-preserving decoder không exact parity")
    if len(candidates) != official["stats"]["precap_candidates"] or len(ledger) != min(len(candidates), decoder["pre_nms_topk"]):
        raise RuntimeError("Ledger thiếu candidates")
    matching = matching_ledger(prediction, sample)
    for rank, index in enumerate(final):
        ledger[index].update(survives_cap=True, final_rank=rank, matching=matching["rows"][rank])
    return {"ledger": ledger, "final_locations": [ledger[i]["location"] for i in final],
            "prediction": prediction, "decoder_stats": official["stats"], "matching": matching,
            "exact_decoder_parity": True, "identity_policy": "stable carried source indices; never reverse-match boxes"}


def cached_head_gradients(outputs, target, locations, budget):
    cached = {s: h.detach().clone().requires_grad_(True) for s, h in outputs.items()}
    if any(h.grad_fn is not None or not h.is_leaf for h in cached.values()):
        raise RuntimeError("Cached head phải detached leaf")
    losses = student_loss(cached, [target])
    gradients = {}
    for loss_name in ("class", "quality"):
        budget.head_call()
        grad = torch.autograd.grad(losses[loss_name], tuple(cached.values()), retain_graph=True, allow_unused=True)
        gradients[loss_name] = {s: (g.detach() if g is not None else torch.zeros_like(cached[s])) for s, g in zip(cached, grad)}
        budget.check("after_head_gradient")
    mask_zero = True
    for s in (4, 8):
        level = target["levels"][s]
        for name, channel, mask in (("class", slice(0, 4), level["class_mask"]), ("quality", 8, level["quality_mask"])):
            g = gradients[name][s][0, channel]
            if not bool(torch.isfinite(g).all()) or bool(torch.count_nonzero(g[~mask])):
                mask_zero = False
    records = {}
    for s, y, x in sorted(set(tuple(v) for v in locations)):
        records[f"{s}:{y}:{x}"] = {"class_signed_gradient": gradients["class"][s][0, :4, y, x].tolist(),
                                  "quality_signed_gradient": float(gradients["quality"][s][0, 8, y, x])}
    return {"losses": {k: float(losses[k].detach()) for k in ("class", "quality")},
            "diagnostics": losses["diagnostics"], "locations": records,
            "mask_false_gradient_exact_zero": mask_zero, "detached_head_leaf": True}


def _oracle(outputs, sample):
    rows = []
    locations = []
    for stride, level in sample["target"]["levels"].items():
        h = _np(outputs[stride])[0]
        for y, x in np.argwhere(_np(level["positive_mask"])):
            gt = int(level["assigned_gt"][y, x]); cx, cy = (x+.5)*stride, (y+.5)*stride
            g = h[4:8, y, x].astype(np.float64)*stride
            raw = np.asarray([cx-g[0], cy-g[1], cx+g[2], cy+g[3]])
            label, quality = int(h[:4, y, x].argmax()), float(_sigmoid(h[8, y, x]))
            iou = float(aligned_iou(raw, sample["boxes"][gt])); truth = int(sample["labels"][gt])
            area = float(np.prod(sample["boxes"][gt, 2:]-sample["boxes"][gt, :2]))
            rows.append({"gt": gt, "true_class": truth, "predicted_class": label,
                         "class_correct": label == truth, "raw_iou": iou, "quality": quality,
                         "quality_abs_error": abs(quality-iou),
                         "size": "small" if area < 32**2 else "medium" if area < 96**2 else "large"})
            locations.append([stride, int(y), int(x)])
    return oracle_summary(rows), locations


def paired_audit(model, sample, decoder, budget):
    if next(model.parameters()).device.type != "cpu" or sample["image"].dtype != torch.float32:
        raise ValueError("Audit chỉ CPU FP32")
    original_digest = tensor_state_digest(model)
    modes = [m.training for m in model.modules()]
    clones = {"eval": copy.deepcopy(model).eval(), "train": copy.deepcopy(model).train()}
    if any(tensor_state_digest(m) != original_digest for m in clones.values()):
        raise RuntimeError("BN clones phải cùng initial state")
    result = {}
    observed_forwards = []
    for mode, clone in clones.items():
        budget.forward()
        hook = clone.register_forward_pre_hook(lambda module, inputs: observed_forwards.append(mode))
        try:
            with torch.no_grad():
                outputs = clone(sample["image"][None])
        finally:
            hook.remove()
        budget.check("after_forward")
        trace = candidate_ledger(outputs, sample, decoder)
        budget.check("after_decoder_and_matching")
        oracle, known_locations = _oracle(outputs, sample)
        gradients = cached_head_gradients(outputs, sample["target"], trace["final_locations"]+known_locations, budget)
        trace.pop("prediction")
        changed = [name for name, value in clone.state_dict().items() if not torch.equal(value, model.state_dict()[name])]
        allowed = all(name.endswith(("running_mean", "running_var", "num_batches_tracked")) for name in changed)
        if (mode == "eval" and changed) or not allowed:
            raise RuntimeError("Clone đổi state ngoài BN buffers")
        for row in trace["ledger"]:
            if row["survives_cap"]:
                s, y, x = row["location"]
                row["gradients"] = gradients["locations"][f"{s}:{y}:{x}"]
        result[mode] = {**trace, "oracle": oracle, "head_gradients": gradients,
                        "initial_state_sha256": original_digest, "post_forward_state_sha256": tensor_state_digest(clone),
                        "changed_state_keys": changed, "only_train_bn_buffers_changed": allowed,
                        "all_parameter_grads_absent": all(p.grad is None for p in clone.parameters())}
        budget.check("after_mode_record")
    preserved = tensor_state_digest(model) == original_digest and modes == [m.training for m in model.modules()]
    if not preserved or any(p.grad is not None for p in model.parameters()):
        raise RuntimeError("Original model/state/modes/gradients thay đổi")
    if budget.forwards != 2 or budget.head_calls != 4 or observed_forwards != ["eval", "train"]:
        raise RuntimeError("Counter contract phải đúng2forward/4headcalls")
    return {"modes": result, "original_state_sha256": original_digest, "original_unchanged": preserved,
            "initial_states_equal": True, "counter_guards": budget.report(),
            "actual_forward_hooks": observed_forwards,
            "numeric_pass": all(v["head_gradients"]["mask_false_gradient_exact_zero"] for v in result.values())}


def reference_parity(eval_record, prior_evaluation, *, rtol=1e-4, atol=1e-5):
    counts = eval_record["matching"]["counts"]["overall"]
    expected = prior_evaluation["full_decode"]["overall"]
    exact = all(counts[k] == expected[k] for k in ("tp", "fp", "fn", "crowd_ignored"))
    exact &= eval_record["decoder_stats"] == prior_evaluation["traces"][0]["decoder_stats"]
    a, b = eval_record["oracle"]["overall"], prior_evaluation["oracle"]["overall"]
    rates = all(np.isclose(a[k], b[k], rtol=rtol, atol=atol) for k in ("class_rate", "joint_rate", "paired_quality_mae"))
    for key in ("raw_iou", "quality"):
        rates &= all(np.isclose(a[key][k], b[key][k], rtol=rtol, atol=atol) for k in ("mean", "median"))
    return {"pass": bool(exact and rates), "counts_stats_exact": bool(exact),
            "oracle_numeric_close": bool(rates), "rtol": rtol, "atol": atol}
