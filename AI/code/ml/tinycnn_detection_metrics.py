"""NumPy-only development decoder and full-image detection metrics.

Raw heads are N x 4 x 5 x H x W with channels (heatmap logit, dx logit,
dy logit, log width in cells, log height in cells). Coordinates use continuous
xyxy edges in model-input pixels: no inclusive-pixel +1 convention is applied.
This module performs no I/O, label admission, fitting, or threshold selection.
"""
from __future__ import annotations

import numpy as np

IOU_THRESHOLDS = tuple(round(0.5 + 0.05 * index, 2) for index in range(10))


def _probability(value, name):
    if not np.isscalar(value) or not np.isfinite(value) or not 0 <= value <= 1:
        raise ValueError(name + " must be a finite probability in [0, 1]")
    return float(value)


def _boxes(value, name):
    result = np.asarray(value, dtype=np.float64)
    if result.size == 0:
        result = result.reshape(0, 4)
    if result.ndim != 2 or result.shape[1] != 4 or not np.isfinite(result).all():
        raise ValueError(name + " must be finite N x 4 xyxy boxes")
    if np.any(result[:, 2:] <= result[:, :2]):
        raise ValueError(name + " must have positive width and height")
    return result


def box_iou(boxes_a, boxes_b):
    """Return pairwise IoU without an epsilon that biases very small boxes."""
    a, b = _boxes(boxes_a, "boxes_a"), _boxes(boxes_b, "boxes_b")
    lower = np.maximum(a[:, None, :2], b[None, :, :2])
    upper = np.minimum(a[:, None, 2:], b[None, :, 2:])
    intersection = np.prod(np.maximum(upper - lower, 0), axis=-1)
    area_a = np.prod(a[:, 2:] - a[:, :2], axis=-1)
    area_b = np.prod(b[:, 2:] - b[:, :2], axis=-1)
    union = area_a[:, None] + area_b[None, :] - intersection
    return np.divide(intersection, union, out=np.zeros_like(intersection), where=union > 0)


def _sigmoid(value):
    value = np.asarray(value, dtype=np.float64)
    exp_negative_abs = np.exp(-np.abs(value))
    return np.where(value >= 0, 1 / (1 + exp_negative_abs),
                    exp_negative_abs / (1 + exp_negative_abs))


def classwise_nms(boxes, scores, labels, iou_threshold=0.5):
    """Return indices in descending score order, suppressing IoU strictly > t.

    Ties preserve incoming order. Overlap never suppresses a different class.
    """
    boxes = _boxes(boxes, "boxes")
    scores = np.asarray(scores, dtype=np.float64)
    labels = np.asarray(labels)
    if scores.shape != (len(boxes),) or labels.shape != (len(boxes),):
        raise ValueError("NMS boxes, scores and labels must have the same length")
    if not np.isfinite(scores).all() or not np.issubdtype(labels.dtype, np.integer):
        raise ValueError("NMS needs finite scores and integer labels")
    threshold = _probability(iou_threshold, "iou_threshold")
    order = np.argsort(-scores, kind="stable")
    keep = []
    while len(order):
        current = int(order[0])
        keep.append(current)
        rest = order[1:]
        same = labels[rest] == labels[current]
        suppress = np.zeros(len(rest), dtype=bool)
        if same.any():
            suppress[same] = box_iou(boxes[current:current + 1], boxes[rest[same]])[0] > threshold
        order = rest[~suppress]
    return np.asarray(keep, dtype=np.int64)


def decode_detections(raw, *, stride=8, score_threshold=0.05, topk=300,
                      nms_iou=0.5, valid_rects=None, input_size=(384, 640)):
    """Decode one list item per image, with boxes/scores/labels NumPy arrays.

    input_size is (height, width); valid_rects is N x 4 xyxy in input pixels,
    useful for excluding letterbox padding by clipping. Zero-area clipped boxes
    are discarded. Local maxima use a 3 x 3 neighborhood separately per class;
    tied peaks remain candidates. The highest `topk` candidates across all
    classes are selected before classwise NMS. Stable ties use class/row/column
    order. Width/height are exp(clamp(log_size, -6, 6)) * stride.
    """
    values = np.asarray(raw, dtype=np.float64)
    if values.ndim != 5 or values.shape[1:3] != (4, 5):
        raise ValueError("raw must have shape [N, 4, 5, H, W]")
    if not np.isfinite(values).all():
        raise ValueError("raw contains non-finite predictions")
    if not isinstance(stride, (int, np.integer)) or isinstance(stride, bool) or stride <= 0:
        raise ValueError("stride must be a positive integer")
    if not isinstance(topk, (int, np.integer)) or isinstance(topk, bool) or topk <= 0:
        raise ValueError("topk must be a positive integer")
    if (len(input_size) != 2 or any(not isinstance(v, (int, np.integer)) or isinstance(v, bool)
                                  or v <= 0 for v in input_size)):
        raise ValueError("input_size must be positive integer (height, width)")
    height, width = map(int, input_size)
    if values.shape[-2:] != (height // stride, width // stride) or height % stride or width % stride:
        raise ValueError("head grid, input_size and stride do not agree")
    threshold = _probability(score_threshold, "score_threshold")
    _probability(nms_iou, "nms_iou")
    count = values.shape[0]
    if valid_rects is None:
        rectangles = np.tile([0, 0, width, height], (count, 1)).astype(np.float64)
    else:
        rectangles = _boxes(valid_rects, "valid_rects")
        if rectangles.shape != (count, 4):
            raise ValueError("valid_rects must contain one rectangle per image")
        if (np.any(rectangles[:, :2] < 0) or np.any(rectangles[:, 2] > width)
                or np.any(rectangles[:, 3] > height)):
            raise ValueError("valid_rects must be inside the model input")
    result = []
    for head, rect in zip(values, rectangles):
        heat = _sigmoid(head[:, 0])
        padded = np.pad(heat, ((0, 0), (1, 1), (1, 1)), constant_values=-np.inf)
        peak = np.full_like(heat, -np.inf)
        gh, gw = heat.shape[-2:]
        for dy in range(3):
            for dx in range(3):
                np.maximum(peak, padded[:, dy:dy + gh, dx:dx + gw], out=peak)
        labels, rows, columns = np.nonzero((heat >= threshold) & (heat == peak))
        scores = heat[labels, rows, columns]
        offsets = _sigmoid(head[labels, 1:3, rows, columns])
        sizes = np.exp(np.clip(head[labels, 3:5, rows, columns], -6, 6)) * stride
        centers = (np.column_stack((columns, rows)) + offsets) * stride
        boxes = np.column_stack((centers - sizes / 2, centers + sizes / 2))
        boxes[:, [0, 2]] = np.clip(boxes[:, [0, 2]], rect[0], rect[2])
        boxes[:, [1, 3]] = np.clip(boxes[:, [1, 3]], rect[1], rect[3])
        nonempty = np.all(boxes[:, 2:] > boxes[:, :2], axis=1)
        boxes, scores, labels = boxes[nonempty], scores[nonempty], labels[nonempty]
        order = np.argsort(-scores, kind="stable")[:topk]
        boxes, scores, labels = boxes[order], scores[order], labels[order]
        keep = classwise_nms(boxes, scores, labels, nms_iou)
        result.append({"boxes": boxes[keep], "scores": scores[keep],
                       "labels": labels[keep].astype(np.int64, copy=False)})
    return result


def _records(items, num_classes, prediction, *, probability_scores=True):
    result = []
    for image_index, item in enumerate(items):
        if not isinstance(item, dict) or "boxes" not in item or "labels" not in item:
            raise ValueError("Every image needs boxes and labels")
        boxes = _boxes(item["boxes"], "boxes")
        raw_labels = np.asarray(item["labels"])
        if raw_labels.shape != (len(boxes),):
            raise ValueError("Labels and boxes must have the same length")
        if raw_labels.size and not np.issubdtype(raw_labels.dtype, np.integer):
            raise ValueError("Labels must be integer class indices")
        labels = raw_labels.astype(np.int64)
        if np.any(labels < 0) or np.any(labels >= num_classes):
            raise ValueError("Class index is outside num_classes")
        record = {"boxes": boxes, "labels": labels, "image_index": image_index}
        if prediction:
            if "scores" not in item:
                raise ValueError("Predictions need scores")
            scores = np.asarray(item["scores"], dtype=np.float64)
            if scores.shape != (len(boxes),) or not np.isfinite(scores).all():
                raise ValueError("Scores must be finite values matching boxes")
            if probability_scores and (np.any(scores < 0) or np.any(scores > 1)):
                raise ValueError("Scores must be probabilities in [0, 1]")
            record["scores"] = scores
        result.append(record)
    return result


def _match(detections, ground_truth, threshold, *, return_iou=False):
    used = {image: np.zeros(len(boxes), dtype=bool) for image, boxes in ground_truth.items()}
    true_positive = np.zeros(len(detections), dtype=np.int64)
    matched_iou = np.zeros(len(detections), dtype=np.float64)
    for position, (_, image, box) in enumerate(detections):
        boxes = ground_truth[image]
        available = np.flatnonzero(~used[image])
        if not len(available):
            continue
        overlaps = box_iou(np.asarray(box)[None, :], boxes[available])[0]
        best = int(np.argmax(overlaps))
        if overlaps[best] >= threshold:
            used[image][available[best]] = True
            true_positive[position] = 1
            matched_iou[position] = overlaps[best]
    return (true_positive, matched_iou) if return_iou else true_positive


def _ap101(true_positive, ground_truth_count):
    if ground_truth_count == 0:
        return None
    if len(true_positive) == 0:
        return 0.0
    cumulative_tp = np.cumsum(true_positive)
    recall = cumulative_tp / ground_truth_count
    precision = cumulative_tp / np.arange(1, len(true_positive) + 1)
    envelope = np.maximum.accumulate(precision[::-1])[::-1]
    points = np.linspace(0, 1, 101)
    indices = np.searchsorted(recall, points, side="left")
    sampled = np.zeros(101, dtype=np.float64)
    valid = indices < len(envelope)
    sampled[valid] = envelope[indices[valid]]
    return float(sampled.mean())


def _operating_metrics(tp, fp, fn, ground_truth_count):
    precision = tp / (tp + fp) if tp + fp else (0.0 if ground_truth_count else None)
    recall = tp / ground_truth_count if ground_truth_count else None
    f1 = 2 * tp / (2 * tp + fp + fn) if ground_truth_count else None
    return {"tp": int(tp), "fp": int(fp), "fn": int(fn),
            "precision": precision, "recall": recall, "f1": f1}


def evaluate_detections(predictions, targets, *, num_classes=4, class_names=None,
                        score_threshold=0.25):
    """Evaluate full-image detections, without matching across classes/images.

    AP uses every supplied prediction, sorted by confidence per class, greedy
    one-to-one matching independently at each IoU threshold, and COCO's 101
    interpolated recall points. This is not the complete COCO API: no crowd,
    ignore, area ranges, or maxDets re-filtering are implemented. Decoder limits
    apply before calling this function. Precision/recall/F1 use score >= 0.25
    by default and IoU >= 0.5. No test-data threshold fitting is performed.

    A class with no GT has null AP/recall/F1; its false positives still enter
    micro precision/F1. Macro aggregates only classes present in GT. No GT in
    the entire evaluation yields null macro/AP/recall/F1 rather than success.
    """
    if not isinstance(num_classes, (int, np.integer)) or isinstance(num_classes, bool) or num_classes <= 0:
        raise ValueError("num_classes must be a positive integer")
    threshold = _probability(score_threshold, "score_threshold")
    if class_names is None:
        class_names = [str(index) for index in range(num_classes)]
    if len(class_names) != num_classes or any(not isinstance(name, str) for name in class_names):
        raise ValueError("class_names must have num_classes strings")
    predictions, targets = list(predictions), list(targets)
    if len(predictions) != len(targets):
        raise ValueError("Predictions and targets must contain the same images")
    predictions = _records(predictions, num_classes, True)
    targets = _records(targets, num_classes, False)
    classes = []
    for class_id in range(num_classes):
        truth = {image: item["boxes"][item["labels"] == class_id] for image, item in enumerate(targets)}
        count = sum(len(boxes) for boxes in truth.values())
        detections = []
        for image, item in enumerate(predictions):
            for index in np.flatnonzero(item["labels"] == class_id):
                detections.append((float(item["scores"][index]), image, item["boxes"][index]))
        detections.sort(key=lambda item: -item[0])  # Stable image/input order breaks ties.
        ap_by_iou = []
        matched50 = None
        for iou in IOU_THRESHOLDS:
            matches = _match(detections, truth, iou)
            ap_by_iou.append(_ap101(matches, count))
            if iou == 0.5:
                matched50 = matches
        selected = np.array([score >= threshold for score, _, _ in detections], dtype=bool)
        tp = int(matched50[selected].sum())
        fp = int(selected.sum()) - tp
        metrics = _operating_metrics(tp, fp, count - tp, count)
        classes.append({"class_id": class_id, "class_name": class_names[class_id],
                        "ground_truth_count": count, "prediction_count": len(detections),
                        "operating_prediction_count": int(selected.sum()),
                        "ap50": ap_by_iou[0],
                        "ap50_95": float(np.mean(ap_by_iou)) if count else None,
                        "ap_by_iou": ap_by_iou, **metrics})
    present = [item for item in classes if item["ground_truth_count"] > 0]
    macro = {key: float(np.mean([item[key] for item in present])) if present else None
             for key in ("ap50", "ap50_95", "precision", "recall", "f1")}
    count = sum(item["ground_truth_count"] for item in classes)
    micro = _operating_metrics(sum(item["tp"] for item in classes),
                               sum(item["fp"] for item in classes),
                               sum(item["fn"] for item in classes), count)
    return {"images": len(predictions), "num_classes": int(num_classes),
            "ground_truth_count": count,
            "prediction_count": sum(item["prediction_count"] for item in classes),
            "iou_thresholds": list(IOU_THRESHOLDS), "ap_method": "101_point_interpolated",
            "ap_predictions": "all_supplied_detections",
            "operating_point": {"score_threshold": threshold, "iou_threshold": 0.5},
            "macro_class_ids": [item["class_id"] for item in present],
            "macro_policy": "only_classes_present_in_ground_truth",
            "per_class": classes, "macro": macro, "micro": micro,
            "map50": macro["ap50"], "map50_95": macro["ap50_95"]}


def evaluate_complete_detections(predictions, targets, *, coverage=None,
                                 num_classes=4, class_names=None,
                                 score_threshold=0.25):
    """Require explicit complete coverage before the diagnostic metric kernel.

    ``coverage`` is a list, one row per supplied image in the same order:
    {"image_index": 0, "classes": [
        {"class_id": 0, "coverage": "complete"}, ...]}.
    Every class, including classes absent from GT, must be declared exactly
    once in class-id order. Indices are strict built-in integers. Missing,
    unknown, partial, extra or misaligned declarations raise ValueError before
    calling evaluate_detections. Image indices bind positional records only;
    they do not verify the physical image identity or annotation truth.

    A complete declaration is a caller assertion, not semantic QA, independent
    gold, dataset admission or permission to train. The returned metric dict is
    exactly the diagnostic kernel's dict. No crowd/ignore handling is added;
    callers needing those semantics must not use this API as a COCO evaluator.
    Partial annotations belong in evaluate_annotated_recall instead.
    """
    if not isinstance(num_classes, (int, np.integer)) or isinstance(num_classes, bool) or num_classes <= 0:
        raise ValueError("num_classes must be a positive integer")
    predictions, targets = list(predictions), list(targets)
    if len(predictions) != len(targets):
        raise ValueError("Predictions and targets must contain the same images")
    if type(coverage) is not list or len(coverage) != len(targets):
        raise ValueError("coverage must explicitly declare every supplied image")
    for image_index, row in enumerate(coverage):
        if type(row) is not dict or set(row) != {"image_index", "classes"}:
            raise ValueError("coverage rows need exactly image_index and classes")
        if type(row["image_index"]) is not int or row["image_index"] != image_index:
            raise ValueError("coverage image_index must match supplied image order")
        classes = row["classes"]
        if type(classes) is not list or len(classes) != num_classes:
            raise ValueError("coverage must explicitly declare every evaluated class")
        for class_id, declaration in enumerate(classes):
            if type(declaration) is not dict or set(declaration) != {"class_id", "coverage"}:
                raise ValueError("class coverage needs exactly class_id and coverage")
            if type(declaration["class_id"]) is not int or declaration["class_id"] != class_id:
                raise ValueError("coverage class_id must match evaluated class order")
            if type(declaration["coverage"]) is not str or declaration["coverage"] != "complete":
                raise ValueError("full-image metrics require complete coverage for every class")
    return evaluate_detections(predictions, targets, num_classes=num_classes,
                               class_names=class_names, score_threshold=score_threshold)


def evaluate_annotated_recall(predictions, targets, *, num_classes=4, class_names=None,
                              ks=(100, 300), iou_thresholds=(0.5, 0.75)):
    """Measure recall of explicitly annotated objects in partially labeled data.

    Targets contain selected objects; other image regions/objects are unknown.
    Consequently unmatched detections are NOT verified false positives. AP,
    precision and F1 are not identifiable and are deliberately null. This API
    neither estimates whole-image recall nor treats omitted objects as negatives.

    At each K, keep the highest-scoring K detections per image across all classes,
    without a confidence cutoff. Scores may be arbitrary finite logits and are
    used only for ranking, not interpreted as calibrated probabilities. Match
    greedily in score order to one unused same-class annotation in the same
    image, with IoU >= threshold. Mean matched IoU conditions on successful
    matches and is null when there are none. Recall is null when no annotations
    exist in the corresponding class or complete evaluation.
    """
    if not isinstance(num_classes, (int, np.integer)) or isinstance(num_classes, bool) or num_classes <= 0:
        raise ValueError("num_classes must be a positive integer")
    if class_names is None:
        class_names = [str(index) for index in range(num_classes)]
    if len(class_names) != num_classes or any(not isinstance(name, str) for name in class_names):
        raise ValueError("class_names must have num_classes strings")
    ks = list(ks)
    if not ks or any(not isinstance(k, (int, np.integer)) or isinstance(k, bool) or k <= 0 for k in ks):
        raise ValueError("ks must contain positive integer detection limits")
    if len(set(ks)) != len(ks):
        raise ValueError("ks must not contain duplicate limits")
    thresholds = [_probability(value, "iou_threshold") for value in iou_thresholds]
    if not thresholds or len(set(thresholds)) != len(thresholds):
        raise ValueError("iou_thresholds must be nonempty and unique")
    predictions, targets = list(predictions), list(targets)
    if len(predictions) != len(targets):
        raise ValueError("Predictions and targets must contain the same images")
    predictions = _records(predictions, num_classes, True, probability_scores=False)
    targets = _records(targets, num_classes, False)
    truth = [{image: item["boxes"][item["labels"] == class_id]
              for image, item in enumerate(targets)} for class_id in range(num_classes)]
    annotated_counts = [sum(len(boxes) for boxes in class_truth.values()) for class_truth in truth]
    results = []
    for k in ks:
        selected = [np.argsort(-item["scores"], kind="stable")[:k] for item in predictions]
        ranked = [[] for _ in range(num_classes)]
        for image, (item, indices) in enumerate(zip(predictions, selected)):
            for index in indices:
                ranked[item["labels"][index]].append((float(item["scores"][index]), image,
                                                     item["boxes"][index]))
        for detections in ranked:
            detections.sort(key=lambda item: -item[0])
        for threshold in thresholds:
            per_class = []
            total_matched_iou = 0.0
            for class_id, detections in enumerate(ranked):
                matched, ious = _match(detections, truth[class_id], threshold, return_iou=True)
                matched_count = int(matched.sum())
                count = annotated_counts[class_id]
                total_matched_iou += float(ious.sum())
                per_class.append({"class_id": class_id, "class_name": class_names[class_id],
                                  "annotated_count": count, "matched_count": matched_count,
                                  "annotated_recall": matched_count / count if count else None,
                                  "matched_iou_mean": float(ious.sum() / matched_count) if matched_count else None,
                                  "ranked_prediction_count": len(detections),
                                  "unmatched_prediction_count": len(detections) - matched_count})
            count = sum(annotated_counts)
            matched_count = sum(item["matched_count"] for item in per_class)
            prediction_count = sum(len(indices) for indices in selected)
            results.append({"k": int(k), "iou_threshold": threshold, "per_class": per_class,
                            "micro": {"annotated_count": count, "matched_count": matched_count,
                                      "annotated_recall": matched_count / count if count else None,
                                      "matched_iou_mean": total_matched_iou / matched_count if matched_count else None,
                                      "ranked_prediction_count": prediction_count,
                                      "unmatched_prediction_count": prediction_count - matched_count}})
    return {"images": len(predictions), "num_classes": int(num_classes),
            "annotation_coverage": "selected_objects_only_others_unknown",
            "metric_scope": "recall_of_explicit_annotations_not_whole_image_recall",
            "score_policy": "ranking_only_uncalibrated_no_score_cutoff",
            "topk_policy": "per_image_across_all_classes_before_matching",
            "unmatched_prediction_policy": "unknown_not_verified_false_positive",
            "matching": "confidence_sorted_greedy_same_class_same_image_one_to_one",
            "precision": None, "f1": None, "ap50": None, "ap50_95": None,
            "non_identifiable_reason": "Unannotated objects and regions are unknown, not verified negatives.",
            "ks": [int(k) for k in ks], "iou_thresholds": thresholds, "results": results}
