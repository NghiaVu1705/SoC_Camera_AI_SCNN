"""Training-only GT-gated distillation; no parameters or inference graph changes.

Teacher proposals only select detached class probabilities at assigned known
positives. They NEVER become regression/quality targets or annotations.
Attention transfer is restricted to accepted GT foreground, valid pixels and
non-ignore regions. Cached supervision retains CPU probabilities, masks and
channel-mean energy, not teacher boxes or raw multi-channel features.
"""
from __future__ import annotations

import copy
import hashlib
import json

import numpy as np
import torch
from torch.nn import functional as F


SCHEMA = "EITS_GT_GATED_DISTILLATION_1"
TEMPERATURE = 2.0
MATCH_IOU = 0.5
MATCH_CONFIDENCE = 0.1
PROBABILITY_EPS = 1e-6
ATTENTION_EPS = 1e-12
_STRIDES = (4, 8)


def _cpu(value, name, *, floating=False):
    if not isinstance(value, torch.Tensor) or (floating and not value.is_floating_point()):
        raise ValueError(f"{name} must be a {'floating ' if floating else ''}Tensor")
    result = value.detach().cpu().contiguous().clone()
    if result.is_floating_point() and not bool(torch.isfinite(result).all()):
        raise ValueError(f"{name} must be finite")
    return result


def _target_info(targets):
    if not isinstance(targets, (list, tuple)) or not targets:
        raise ValueError("targets must be a nonempty list of encoded targets")
    result, shape = [], None
    for target in targets:
        hw = tuple(target["input_hw"])
        if (len(hw) != 2 or any(isinstance(v, bool) or not isinstance(v, int) or v <= 0 or v % 8 for v in hw)
                or (shape is not None and hw != shape)):
            raise ValueError("targets need equal input_hw divisible by 8")
        shape = hw
        height, width = hw
        boxes = _cpu(target["boxes"], "GT boxes", floating=True).double()
        labels = _cpu(target["labels"], "GT labels")
        if (boxes.ndim != 2 or boxes.shape[1] != 4 or labels.shape != (len(boxes),)
                or labels.dtype not in (torch.int32, torch.int64) or bool(((labels < 0) | (labels > 3)).any())
                or bool((boxes[:, 2:] <= boxes[:, :2]).any())
                or bool((boxes[:, :2] < 0).any()) or bool((boxes[:, 2:] > torch.tensor([width, height])).any())):
            raise ValueError("invalid known GT boxes/classes")
        digest = hashlib.sha256(str(hw).encode())
        levels = {}
        reserved = torch.zeros(len(boxes), dtype=torch.long)
        for value in (boxes, labels):
            digest.update(value.numpy().tobytes())
        for stride in _STRIDES:
            original = target["levels"][stride]
            h, w = height // stride, width // stride
            levels[stride] = level = {}
            for key in ("positive_mask", "valid_mask", "ignore_mask", "assigned_gt"):
                value = _cpu(original[key], key)
                expected_dtype = (torch.int64, torch.int32) if key == "assigned_gt" else (torch.bool,)
                if value.shape != (h, w) or value.dtype not in expected_dtype:
                    raise ValueError("invalid target mask/assignment shape or dtype")
                level[key] = value
                digest.update(value.numpy().tobytes())
            positive, assigned = level["positive_mask"], level["assigned_gt"]
            if (bool((positive & ~level["valid_mask"]).any())
                    or bool((assigned[~positive] != -1).any())
                    or bool(((assigned[positive] < 0) | (assigned[positive] >= len(boxes))).any())):
                raise ValueError("invalid positive-to-GT assignment")
            if bool(positive.any()):
                reserved += torch.bincount(assigned[positive].long(), minlength=len(boxes))
        if bool((reserved == 0).any()):
            raise ValueError("every known GT must have an assigned positive")
        result.append({"boxes": boxes, "labels": labels.long(), "levels": levels,
                       "signature": digest.hexdigest()})
    return result, shape


def _provenance(value):
    if not isinstance(value, dict) or value.get("split") != "train":
        raise ValueError("teacher supervision requires declared train provenance")
    try:
        return json.loads(json.dumps(value, allow_nan=False))
    except (ValueError, TypeError) as exc:
        raise ValueError("teacher provenance must be finite JSON metadata") from exc


def build_teacher_supervision(targets_list, teacher_outputs):
    """Match GT/proposals globally by descending IoU, tie GT then teacher index.

    Gate: same argmax among four mapped classes, IoU >= .5, and objectness
    times probability of GT class >= .1. Each GT and proposal is used at most
    once. Unmatched GT retains normal supervised loss outside this module.
    Inputs: boxes[N,L,4] XYXY canvas pixels; class_probs[N,L,4] (or the sole
    alias probs), objectness[N,L], features{8: [N,C,H/8,W/8]}, provenance split
    train. Production requires eligible_mask[N,L] from the teacher's full-class
    argmax, excluding non-target categories before the four-class argmax gate.
    Only explicitly synthetic fixtures may omit that mask. Floating teacher
    tensors are detached; no gradient reaches teacher.
    """
    infos, (height, width) = _target_info(targets_list)
    provenance = _provenance(teacher_outputs.get("provenance"))
    aliases = [key for key in ("class_probs", "probs") if key in teacher_outputs]
    if len(aliases) != 1:
        raise ValueError("supply exactly one of class_probs or probs")
    boxes = _cpu(teacher_outputs["boxes"], "teacher boxes", floating=True).double()
    probs = _cpu(teacher_outputs[aliases[0]], "teacher probabilities", floating=True).double()
    obj = _cpu(teacher_outputs["objectness"], "teacher objectness", floating=True).double()
    n = len(infos)
    if (boxes.ndim != 3 or boxes.shape[0] != n or boxes.shape[2] != 4
            or probs.shape != (*boxes.shape[:2], 4) or obj.shape != boxes.shape[:2]
            or bool((boxes[..., 2:] <= boxes[..., :2]).any())
            or bool(((probs < 0) | (probs > 1)).any()) or bool(((obj < 0) | (obj > 1)).any())):
        raise ValueError("invalid teacher boxes/probabilities/objectness")
    if "eligible_mask" not in teacher_outputs:
        if provenance.get("synthetic") is not True:
            raise ValueError("production teacher outputs require eligible_mask from full-class argmax")
        eligible = torch.ones(boxes.shape[:2], dtype=torch.bool)
    else:
        eligible = _cpu(teacher_outputs["eligible_mask"], "eligible_mask")
        if eligible.shape != boxes.shape[:2] or eligible.dtype != torch.bool:
            raise ValueError("eligible_mask must be bool [N,L]")
    feature = teacher_outputs["features"][8]
    if (not isinstance(feature, torch.Tensor) or not feature.is_floating_point()
            or feature.ndim != 4 or feature.shape[0] != n or feature.shape[1] <= 0
            or feature.shape[2:] != (height // 8, width // 8) or not bool(torch.isfinite(feature).all())):
        raise ValueError("teacher feature8 must be finite aligned NCHW")
    energy = feature.detach().float().square().mean(dim=1, keepdim=True).cpu().contiguous().clone()
    if not bool(torch.isfinite(energy).all()):
        raise ValueError("teacher attention energy overflow")
    levels = {s: {"positions": [], "class_probabilities": [], "gt_indices": [], "teacher_indices": [],
                  "attention_mask": torch.zeros(n, height // s, width // s, dtype=torch.bool)} for s in _STRIDES}
    stats = {"gt_count": sum(len(t["boxes"]) for t in infos), "accepted_gt": 0,
             "eligible_pairs": 0, "class_kd_locations": 0, "assigned_ignore_skipped": 0}
    stats["ineligible_teacher_proposals"] = int((~eligible).sum())
    matches = []
    for batch, info in enumerate(infos):
        truth = info["boxes"].numpy()
        candidates = boxes[batch].numpy()
        probabilities = probs[batch].numpy()
        objectness = obj[batch].numpy()
        classes = probabilities.argmax(1)
        candidate_area = (candidates[:, 2:] - candidates[:, :2]).prod(1)
        if not np.isfinite(candidate_area).all():
            raise ValueError("teacher box area overflow")
        pairs = []
        for gt, (box, label) in enumerate(zip(truth, info["labels"].tolist())):
            intersection = np.maximum(0, np.minimum(box[2:], candidates[:, 2:])
                                      - np.maximum(box[:2], candidates[:, :2])).prod(1)
            union = (box[2:] - box[:2]).prod() + candidate_area - intersection
            iou = intersection / np.maximum(union, np.finfo(np.float64).tiny)
            confidence = objectness * probabilities[:, label]
            valid = eligible[batch].numpy() & (classes == label) & (iou >= MATCH_IOU) & (confidence >= MATCH_CONFIDENCE)
            for teacher in np.flatnonzero(valid):
                pairs.append((-float(iou[teacher]), gt, int(teacher), float(confidence[teacher])))
        pairs.sort(key=lambda p: (p[0], p[1], p[2]))
        stats["eligible_pairs"] += len(pairs)
        used_gt, used_teacher, accepted = set(), set(), {}
        for negative_iou, gt, teacher, confidence in pairs:
            if gt in used_gt or teacher in used_teacher:
                continue
            used_gt.add(gt)
            used_teacher.add(teacher)
            accepted[gt] = teacher
        stats["accepted_gt"] += len(accepted)
        matches.append([{"gt_index": gt, "teacher_index": teacher} for gt, teacher in sorted(accepted.items())])
        for stride in _STRIDES:
            source, dest = info["levels"][stride], levels[stride]
            foreground = torch.zeros(height // stride, width // stride, dtype=torch.bool)
            yy, xx = torch.meshgrid(torch.arange(height // stride), torch.arange(width // stride), indexing="ij")
            cx, cy = (xx + .5) * stride, (yy + .5) * stride
            for gt, teacher in accepted.items():
                box = truth[gt]
                foreground |= (cx >= box[0]) & (cx < box[2]) & (cy >= box[1]) & (cy < box[3])
                assigned = source["positive_mask"] & (source["assigned_gt"] == gt)
                stats["assigned_ignore_skipped"] += int((assigned & source["ignore_mask"]).sum())
                keep = assigned & source["valid_mask"] & ~source["ignore_mask"]
                for y, x in torch.nonzero(keep, as_tuple=False).tolist():
                    dest["positions"].append((batch, y, x))
                    dest["class_probabilities"].append(probs[batch, teacher].float())
                    dest["gt_indices"].append(gt)
                    dest["teacher_indices"].append(teacher)
                    stats["class_kd_locations"] += 1
            dest["attention_mask"][batch] = foreground & source["valid_mask"] & ~source["ignore_mask"]
    for level in levels.values():
        level["positions"] = torch.tensor(level["positions"], dtype=torch.long).reshape(-1, 3)
        level["class_probabilities"] = (torch.stack(level["class_probabilities"]) if level["class_probabilities"]
                                         else torch.empty(0, 4, dtype=torch.float32))
        for key in ("gt_indices", "teacher_indices"):
            level[key] = torch.tensor(level[key], dtype=torch.long)
    stats["unmatched_gt"] = stats["gt_count"] - stats["accepted_gt"]
    return {"schema": SCHEMA, "temperature": TEMPERATURE, "input_hw": (height, width),
            "batch_size": n, "provenance": provenance, "levels": levels,
            "teacher_energy8": energy, "matches": matches,
            "target_signatures": [info["signature"] for info in infos], "diagnostics": stats}


def merge_teacher_supervision(items):
    """Batch detached CPU caches without mutating/aliasing any input cache."""
    if not isinstance(items, (list, tuple)) or not items:
        raise ValueError("need nonempty supervision caches")
    for item in items:
        _check_supervision(item)
    hw = tuple(items[0]["input_hw"])
    if any(tuple(item["input_hw"]) != hw for item in items):
        raise ValueError("cached supervision dimensions differ")
    result = {"schema": SCHEMA, "temperature": TEMPERATURE, "input_hw": hw,
              "batch_size": sum(item["batch_size"] for item in items),
              "provenance": {"split": "train", "sources": [copy.deepcopy(item["provenance"]) for item in items]},
              "levels": {}, "teacher_energy8": torch.cat([item["teacher_energy8"] for item in items]),
              "matches": copy.deepcopy([match for item in items for match in item["matches"]]),
              "target_signatures": [sig for item in items for sig in item["target_signatures"]],
              "diagnostics": {key: sum(item["diagnostics"][key] for item in items) for key in items[0]["diagnostics"]}}
    for stride in _STRIDES:
        offset, positions = 0, []
        for item in items:
            value = item["levels"][stride]["positions"].clone()
            value[:, 0] += offset
            positions.append(value)
            offset += item["batch_size"]
        result["levels"][stride] = {"positions": torch.cat(positions)}
        for key in ("class_probabilities", "gt_indices", "teacher_indices", "attention_mask"):
            result["levels"][stride][key] = torch.cat([item["levels"][stride][key] for item in items])
    return result


def _check_supervision(item):
    if (not isinstance(item, dict) or item.get("schema") != SCHEMA or item.get("temperature") != TEMPERATURE
            or not isinstance(item.get("batch_size"), int) or item["batch_size"] <= 0):
        raise ValueError("invalid supervision schema/temperature/batch")
    _provenance(item.get("provenance"))
    n = item["batch_size"]
    height, width = item["input_hw"]
    energy = item["teacher_energy8"]
    if (not isinstance(energy, torch.Tensor) or energy.shape != (n, 1, height // 8, width // 8)
            or energy.device.type != "cpu" or energy.requires_grad or not bool(torch.isfinite(energy).all())
            or bool((energy < 0).any())):
        raise ValueError("invalid detached CPU teacher energy")
    if len(item["target_signatures"]) != n or len(item["matches"]) != n:
        raise ValueError("supervision target identity length mismatch")
    for stride in _STRIDES:
        level = item["levels"][stride]
        positions, probabilities, mask = level["positions"], level["class_probabilities"], level["attention_mask"]
        if (positions.ndim != 2 or positions.shape[1] != 3 or positions.dtype != torch.long
                or probabilities.shape != (len(positions), 4) or mask.shape != (n, height // stride, width // stride)
                or mask.dtype != torch.bool or probabilities.dtype != torch.float32):
            raise ValueError("invalid sparse supervision shapes/dtypes")
        for value in level.values():
            if not isinstance(value, torch.Tensor) or value.device.type != "cpu" or value.requires_grad:
                raise ValueError("cached tensors must be detached CPU tensors")
        if (not bool(torch.isfinite(probabilities).all()) or bool(((probabilities < 0) | (probabilities > 1)).any())
                or bool((positions < 0).any())
                or bool((positions >= torch.tensor([n, height // stride, width // stride])).any())
                or len(torch.unique(positions, dim=0)) != len(positions)):
            raise ValueError("invalid probabilities/duplicate or out-of-range positions")


def distillation_loss(student_outputs, student_features, targets_list, supervision):
    """Return unweighted class_kd, attention_kd and JSON diagnostics.

    Class: Bernoulli KL(teacher||student), T=2 and T² scaling; average four
    classes then accepted assigned locations. Attention: interpolate detached
    mean(channel²) teacher stride8 energy with bilinear/align_corners=False;
    mask accepted GT foreground, L2-normalize per image/level, squared L2 sum,
    then average valid groups. Teacher-zero-norm groups are skipped/reported.
    No geometry/quality KD, projector, trainable parameter or outside-GT loss.
    ROOT selects weights externally; this function does not add supervised loss.
    """
    if isinstance(supervision, (list, tuple)):
        supervision = merge_teacher_supervision(supervision)
    _check_supervision(supervision)
    infos, hw = _target_info(targets_list)
    if (tuple(supervision["input_hw"]) != hw or supervision["batch_size"] != len(infos)
            or supervision["target_signatures"] != [info["signature"] for info in infos]):
        raise ValueError("cached supervision does not match current target identities")
    if not isinstance(student_outputs, dict) or set(student_outputs) != set(_STRIDES):
        raise ValueError("student outputs must contain stride4/8")
    first = student_outputs[4]
    if not isinstance(first, torch.Tensor) or not first.is_floating_point():
        raise ValueError("student heads must be floating tensors")
    n, (height, width) = len(infos), hw
    for stride in _STRIDES:
        raw = student_outputs[stride]
        feature = student_features["refine2" if stride == 4 else "refine3"]
        if (not isinstance(raw, torch.Tensor) or raw.shape != (n, 9, height // stride, width // stride)
                or raw.dtype != first.dtype or raw.device != first.device or not bool(torch.isfinite(raw).all())
                or not isinstance(feature, torch.Tensor) or not feature.is_floating_point() or feature.ndim != 4
                or feature.shape[0] != n or feature.shape[1] <= 0 or feature.shape[2:] != raw.shape[2:]
                or feature.device != first.device or not bool(torch.isfinite(feature).all())):
            raise ValueError("student outputs/features must be finite aligned tensors")
    zero = sum(raw.float().sum() * 0 for raw in student_outputs.values())
    class_sum, count, attention_terms = zero, 0, []
    zero_teacher = zero_student = empty_groups = 0
    for stride in _STRIDES:
        level = supervision["levels"][stride]
        positions = level["positions"].to(first.device)
        if len(positions):
            p = level["class_probabilities"].to(first.device).clamp(PROBABILITY_EPS, 1 - PROBABILITY_EPS)
            softened = (torch.logit(p) / TEMPERATURE).sigmoid()
            logits = student_outputs[stride][:, :4].permute(0, 2, 3, 1)[positions[:, 0], positions[:, 1], positions[:, 2]].float()
            scaled = logits / TEMPERATURE
            kl = (softened * (softened.log() - F.logsigmoid(scaled))
                  + (1 - softened) * (torch.log1p(-softened) - F.logsigmoid(-scaled)))
            class_sum = class_sum + kl.clamp_min(0).mean(dim=1).sum() * TEMPERATURE**2
            count += len(positions)
        feature = student_features["refine2" if stride == 4 else "refine3"].float()
        energy = feature.square().mean(dim=1)
        if not bool(torch.isfinite(energy).all()):
            raise FloatingPointError("student attention energy overflow")
        teacher = F.interpolate(supervision["teacher_energy8"].to(first.device), size=energy.shape[-2:],
                                mode="bilinear", align_corners=False)[:, 0]
        mask = level["attention_mask"].to(first.device)
        zero = zero + feature.sum() * 0
        for batch in range(n):
            if not bool(mask[batch].any()):
                empty_groups += 1
                continue
            se, te = energy[batch][mask[batch]], teacher[batch][mask[batch]]
            teacher_norm, student_norm = te.norm(p=2), se.norm(p=2)
            if float(teacher_norm) <= ATTENTION_EPS:
                zero_teacher += 1
                continue
            zero_student += int(float(student_norm.detach()) <= ATTENTION_EPS)
            attention_terms.append((se / student_norm.clamp_min(ATTENTION_EPS)
                                    - te / teacher_norm).square().sum())
    class_kd = class_sum / max(count, 1)
    attention_kd = torch.stack(attention_terms).mean() if attention_terms else zero
    if not bool(torch.isfinite(class_kd)) or not bool(torch.isfinite(attention_kd)):
        raise FloatingPointError("nonfinite distillation loss")
    diagnostics = copy.deepcopy(supervision["diagnostics"])
    diagnostics.update(temperature=TEMPERATURE, attention_groups=len(attention_terms),
                       attention_empty_groups=empty_groups, attention_teacher_zero_norm_groups=zero_teacher,
                       attention_student_zero_norm_groups=zero_student,
                       geometry_kd=False, quality_kd=False, inference_parameters_added=0)
    return {"class_kd": class_kd, "attention_kd": attention_kd, "diagnostics": diagnostics}
