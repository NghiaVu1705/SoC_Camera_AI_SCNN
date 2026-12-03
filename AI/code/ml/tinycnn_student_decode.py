"""Deterministic NumPy decoder for signed-edge P2/P3 nine-channel heads."""
from __future__ import annotations

import numpy as np


def _array(value):
    if hasattr(value, 'detach'):
        value = value.detach().cpu().numpy()
    return np.asarray(value, dtype=np.float64)


def _sigmoid(value):
    return 1 / (1 + np.exp(-np.clip(value, -80, 80)))


def _nms(boxes, scores, labels, threshold):
    order = np.argsort(-scores, kind='stable')
    keep = []
    while len(order):
        current = int(order[0])
        keep.append(current)
        rest = order[1:]
        if not len(rest):
            break
        a, b = boxes[current], boxes[rest]
        wh = np.maximum(0, np.minimum(a[2:], b[:, 2:]) - np.maximum(a[:2], b[:, :2]))
        intersection = wh.prod(axis=1)
        union = (a[2:] - a[:2]).prod() + (b[:, 2:] - b[:, :2]).prod(axis=1) - intersection
        iou = np.divide(intersection, union, out=np.zeros_like(intersection), where=union > 0)
        order = rest[~((labels[rest] == labels[current]) & (iou > threshold))]
    return np.asarray(keep, dtype=np.int64)


def decode_student(outputs, *, score_threshold, valid_rects=None, nms_iou=.5,
                   max_detections=300, pre_nms_topk=3000):
    """Decode one class/point, score=sigmoid(class)*sigmoid(quality).

    Signed LTRB are multiplied by stride around ((x+.5)s,(y+.5)s); no exp,
    positive-distance clamp, peak filtering or class-agnostic NMS. Padded points
    are excluded before decoding and decoded boxes are clipped to valid_rect.
    Stable tie order is score, then stride4 before stride8, then row-major cell.
    Pre-NMS and final caps expose candidate loss and overflow independently.
    """
    if not isinstance(outputs, dict) or set(outputs) != {4, 8}:
        raise ValueError('outputs require exactly stride4 and stride8 heads')
    if not np.isfinite(score_threshold) or not 0 <= score_threshold <= 1 or not np.isfinite(nms_iou) or not 0 <= nms_iou <= 1:
        raise ValueError('score_threshold and nms_iou must be finite in [0,1]')
    if isinstance(max_detections, bool) or not isinstance(max_detections, int) or not 1 <= max_detections <= 300:
        raise ValueError('max_detections must be an integer in 1..300')
    if isinstance(pre_nms_topk, bool) or not isinstance(pre_nms_topk, int) or pre_nms_topk < max_detections:
        raise ValueError('pre_nms_topk must be an integer at least max_detections')
    heads = {stride: _array(outputs[stride]) for stride in (4, 8)}
    first = heads[4]
    if first.ndim != 4 or first.shape[0] <= 0 or first.shape[1] != 9:
        raise ValueError('heads must have nonempty Nx9xHxW shapes')
    n, _, h4, w4 = first.shape
    height, width = h4 * 4, w4 * 4
    if height <= 0 or width <= 0 or height % 8 or width % 8:
        raise ValueError('input dimensions inferred from heads must be positive multiples of8')
    for stride, head in heads.items():
        if head.shape != (n, 9, height // stride, width // stride) or not np.isfinite(head).all():
            raise ValueError('heads must be finite with aligned stride4/8 spatial dimensions')
    rects = [(0, 0, width, height)] * n if valid_rects is None else valid_rects
    if len(rects) != n:
        raise ValueError('one valid rectangle per image is required')
    result = []
    for batch, rectangle in enumerate(rects):
        rect = np.asarray(rectangle, dtype=float)
        if rect.shape != (4,) or not np.isfinite(rect).all() or not (0 <= rect[0] < rect[2] <= width and 0 <= rect[1] < rect[3] <= height):
            raise ValueError('valid rectangles must be finite, nonempty and inside input')
        candidates, candidate_scores, candidate_labels = [], [], []
        valid_count = threshold_count = invalid_count = 0
        per_level = {}
        for stride, head in heads.items():
            h, w = head.shape[2:]
            yy, xx = np.mgrid[:h, :w]
            cx, cy = (xx.ravel() + .5) * stride, (yy.ravel() + .5) * stride
            valid = (cx >= rect[0]) & (cx < rect[2]) & (cy >= rect[1]) & (cy < rect[3])
            labels = head[batch, :4].reshape(4, -1).argmax(axis=0)
            class_logits = head[batch, :4].reshape(4, -1)[labels, np.arange(h * w)]
            scores = _sigmoid(class_logits) * _sigmoid(head[batch, 8].ravel())
            selected = np.flatnonzero(valid & (scores >= score_threshold))
            valid_count += int(valid.sum())
            threshold_count += len(selected)
            geom = head[batch, 4:8].reshape(4, -1)[:, selected].T * stride
            boxes = np.stack([cx[selected] - geom[:, 0], cy[selected] - geom[:, 1],
                              cx[selected] + geom[:, 2], cy[selected] + geom[:, 3]], axis=1)
            boxes[:, [0, 2]] = boxes[:, [0, 2]].clip(rect[0], rect[2])
            boxes[:, [1, 3]] = boxes[:, [1, 3]].clip(rect[1], rect[3])
            nonempty = (boxes[:, 2] > boxes[:, 0]) & (boxes[:, 3] > boxes[:, 1])
            invalid_count += int((~nonempty).sum())
            candidates.append(boxes[nonempty])
            candidate_scores.append(scores[selected][nonempty])
            candidate_labels.append(labels[selected][nonempty])
            per_level[str(stride)] = {'valid_locations': int(valid.sum()), 'above_threshold': len(selected),
                                      'valid_geometry_candidates': int(nonempty.sum())}
        boxes, scores, labels = np.concatenate(candidates), np.concatenate(candidate_scores), np.concatenate(candidate_labels)
        precap = len(scores)
        order = np.argsort(-scores, kind='stable')[:pre_nms_topk]
        boxes, scores, labels = boxes[order], scores[order], labels[order]
        keep = _nms(boxes, scores, labels, nms_iou)
        post_nms = len(keep)
        keep = keep[:max_detections]
        result.append({'boxes': boxes[keep], 'scores': scores[keep], 'labels': labels[keep].astype(np.int64),
                       'stats': {'valid_locations': valid_count, 'above_threshold': threshold_count,
                                 'invalid_geometry_discarded': invalid_count, 'precap_candidates': precap,
                                 'pre_nms_topk': pre_nms_topk, 'pre_nms_cap_discarded': max(0, precap - pre_nms_topk),
                                 'nms_suppressed': len(order) - post_nms, 'post_nms_candidates': post_nms,
                                 'max_detections': max_detections, 'final_cap_discarded': max(0, post_nms - max_detections),
                                 'overflow': precap > pre_nms_topk or post_nms > max_detections,
                                 'returned': len(keep), 'score_threshold': float(score_threshold),
                                 'nms_iou': float(nms_iou), 'per_level': per_level}})
    return result
