"""Deterministic coverage-aware targets and losses for the P2/P3 host student.

Policy v1 reserves exactly one unique location per known GT. Geometry channels
are signed (left, top, right, bottom)/stride from cell-center coordinates.
Unknown classes/regions are never assumed negative; there is no PU objective.
"""
from __future__ import annotations

import numpy as np
import torch
from torch.nn import functional as F


STRIDES = (4, 8)
POLICY = 'one_reserved_per_gt_p2_maxdim64_local3x3_then_alternate_then_full_v1'


class AssignmentCapacityError(ValueError):
    """The valid two-level grid cannot represent every supplied annotation."""

    def __init__(self, gt_count, capacity, assigned):
        self.gt_count, self.capacity, self.assigned = gt_count, capacity, assigned
        super().__init__(f'Assignment capacity exhausted: gt_count={gt_count}, valid_locations={capacity}, assigned={assigned}, unassigned={gt_count-assigned}')


def _boxes(value, name, height, width):
    boxes = np.asarray(value, dtype=np.float64)
    if boxes.size == 0:
        boxes = boxes.reshape(0, 4)
    if boxes.ndim != 2 or boxes.shape[1] != 4 or not np.isfinite(boxes).all():
        raise ValueError(f'{name} must be finite Nx4 XYXY')
    if (boxes[:, :2] < 0).any() or (boxes[:, 2:] > (width, height)).any() or (boxes[:, 2:] <= boxes[:, :2]).any():
        raise ValueError(f'{name} must be nonempty boxes inside input dimensions')
    return boxes


def _inside(points, rect):
    return ((points[:, 0] >= rect[0]) & (points[:, 0] < rect[2])
            & (points[:, 1] >= rect[1]) & (points[:, 1] < rect[3]))


def encode_targets(boxes, labels, input_hw=(384, 640), valid_rect=None,
                   complete_classes=(False, False, False, False), ignore_boxes=None):
    """Return CPU targets at strides 4/8 without changing annotations.

    GT order is the deterministic assignment order. For each GT try the
    preferred nearest point and 3x3 neighbors, the alternate level's same local
    neighborhood, then all remaining preferred/alternate valid points sorted
    by squared center distance and row-major tie order. Full-grid fallback is
    finite and explicitly counted. No extra positives or silent GT drops.

    complete_classes explicitly permits per-class negatives in valid, non-ignore
    cells only. Ignore rectangles suppress every negative class/quality mask;
    known GT positives survive. Quality background exists only with all four
    classes complete. Partial empty images therefore remain entirely ignored.
    """
    if len(input_hw) != 2 or any(isinstance(v, bool) or not isinstance(v, (int, np.integer)) or v <= 0 or v % 8 for v in input_hw):
        raise ValueError('input_hw must be two positive multiples of 8')
    height, width = map(int, input_hw)
    rect = np.asarray((0, 0, width, height) if valid_rect is None else valid_rect, dtype=np.float64)
    if rect.shape != (4,) or not np.isfinite(rect).all() or not (0 <= rect[0] < rect[2] <= width and 0 <= rect[1] < rect[3] <= height):
        raise ValueError('valid_rect must be finite nonempty XYXY inside input')
    complete = np.asarray(complete_classes)
    if complete.shape != (4,) or complete.dtype != np.bool_:
        raise ValueError('complete_classes must contain exactly four explicit booleans')
    boxes = _boxes(boxes, 'boxes', height, width)
    if len(boxes) and ((boxes[:, :2] < rect[:2]).any() or (boxes[:, 2:] > rect[2:]).any()):
        raise ValueError('known GT must be contained in valid_rect')
    labels = np.asarray(labels)
    if labels.shape != (len(boxes),) or (labels.size and not np.issubdtype(labels.dtype, np.integer)):
        raise ValueError('labels must be integer N in 0..3')
    labels = labels.astype(np.int64, copy=False)
    if ((labels < 0) | (labels >= 4)).any():
        raise ValueError('labels must be integer N in 0..3')
    ignores = _boxes([] if ignore_boxes is None else ignore_boxes, 'ignore_boxes', height, width)
    levels, coordinates, available = {}, {}, {}
    for stride in STRIDES:
        h, w = height // stride, width // stride
        yy, xx = np.mgrid[:h, :w]
        points = np.stack([(xx.ravel() + .5) * stride, (yy.ravel() + .5) * stride], axis=1)
        valid = _inside(points, rect).reshape(h, w)
        ignored = np.zeros(h * w, dtype=bool)
        for ignore in ignores:
            ignored |= _inside(points, ignore)
        ignored = ignored.reshape(h, w)
        negative = complete[:, None, None] & valid[None] & ~ignored[None]
        levels[stride] = {
            'class_target': np.zeros((4, h, w), np.float32),
            'class_mask': negative.copy(), 'negative_mask': negative.copy(),
            'geometry': np.zeros((4, h, w), np.float32),
            'positive_mask': np.zeros((h, w), bool),
            'quality_mask': (valid & ~ignored) if bool(complete.all()) else np.zeros((h, w), bool),
            'assigned_gt': np.full((h, w), -1, np.int64),
            'valid_mask': valid, 'ignore_mask': ignored,
        }
        indices = np.flatnonzero(valid.ravel())
        coordinates[stride] = (indices, points[indices], w)
        available[stride] = set(int(i) for i in indices)
    capacity = sum(len(v) for v in available.values())
    if len(boxes) > capacity:
        raise AssignmentCapacityError(len(boxes), capacity, 0)
    stats = {
        'policy': POLICY, 'gt_count': int(len(boxes)), 'reserved': 0,
        'valid_location_capacity': capacity, 'preferred_nearest': 0,
        'preferred_neighbor': 0, 'alternate_level': 0, 'alternate_neighbor': 0,
        'full_grid_fallback': 0, 'interior_assignments': 0,
        'outside_box_assignments': 0, 'signed_negative_geometry_assignments': 0,
        'max_assignment_distance_pixels': 0., 'max_assignment_distance_grid': 0.,
        'assigned_per_level': {'4': 0, '8': 0}, 'extra_positives': 0,
    }
    for gt, (box, cls) in enumerate(zip(boxes, labels)):
        center = (box[:2] + box[2:]) / 2
        preferred = 4 if float((box[2:] - box[:2]).max()) <= 64 else 8
        alternate = 8 if preferred == 4 else 4
        options = {}
        for stride in (preferred, alternate):
            indices, points, w = coordinates[stride]
            distance = ((points - center) ** 2).sum(axis=1)
            order = np.argsort(distance, kind='stable')
            if not len(order):
                options[stride] = ([], [], None)
                continue
            nearest = int(indices[order[0]])
            nx, ny = nearest % w, nearest // w
            ordered = indices[order]
            local_mask = (np.abs(ordered % w - nx) <= 1) & (np.abs(ordered // w - ny) <= 1)
            options[stride] = (ordered[local_mask].tolist(), ordered[~local_mask].tolist(), nearest)
        selected = None
        stages = ((preferred, 0, False), (alternate, 0, False),
                  (preferred, 1, True), (alternate, 1, True))
        for stride, which, full in stages:
            for index in options[stride][which]:
                if index in available[stride]:
                    selected = (stride, int(index), full, index == options[stride][2])
                    break
            if selected is not None:
                break
        if selected is None:
            raise AssignmentCapacityError(len(boxes), capacity, gt)
        stride, index, full, nearest = selected
        available[stride].remove(index)
        level = levels[stride]
        w = width // stride
        y, x = divmod(index, w)
        point = np.array([(x + .5) * stride, (y + .5) * stride])
        geometry = np.array([point[0] - box[0], point[1] - box[1], box[2] - point[0], box[3] - point[1]]) / stride
        level['class_target'][cls, y, x] = 1
        level['class_mask'][cls, y, x] = True
        level['negative_mask'][cls, y, x] = False
        level['positive_mask'][y, x] = True
        level['quality_mask'][y, x] = True
        level['geometry'][:, y, x] = geometry
        level['assigned_gt'][y, x] = gt
        stats['reserved'] += 1
        stats['assigned_per_level'][str(stride)] += 1
        stats['full_grid_fallback'] += int(full)
        stats['alternate_level'] += int(stride != preferred)
        stats['alternate_neighbor'] += int(stride != preferred and not nearest and not full)
        stats['preferred_nearest'] += int(stride == preferred and nearest and not full)
        stats['preferred_neighbor'] += int(stride == preferred and not nearest and not full)
        interior = bool((geometry >= 0).all())
        stats['interior_assignments'] += int(interior)
        stats['outside_box_assignments'] += int(not interior)
        stats['signed_negative_geometry_assignments'] += int((geometry < 0).any())
        distance = float(np.linalg.norm(point - center))
        stats['max_assignment_distance_pixels'] = max(stats['max_assignment_distance_pixels'], distance)
        stats['max_assignment_distance_grid'] = max(stats['max_assignment_distance_grid'], distance / stride)
    if stats['reserved'] != len(boxes):
        raise RuntimeError('Every-GT reservation invariant failed')
    for level in levels.values():
        for key, value in level.items():
            level[key] = torch.from_numpy(value.copy())
    return {'levels': levels, 'input_hw': (height, width), 'valid_rect': tuple(float(v) for v in rect),
            'complete_classes': tuple(bool(v) for v in complete),
            'boxes': torch.tensor(boxes, dtype=torch.float32),
            'labels': torch.tensor(labels, dtype=torch.long), 'stats': stats}


def _decoded_geometry(geometry, points, stride):
    return torch.stack([points[:, 0] - geometry[:, 0] * stride,
                        points[:, 1] - geometry[:, 1] * stride,
                        points[:, 0] + geometry[:, 2] * stride,
                        points[:, 1] + geometry[:, 3] * stride], dim=1)


def _aligned_iou(prediction, target):
    intersection_wh = (torch.minimum(prediction[:, 2:], target[:, 2:])
                       - torch.maximum(prediction[:, :2], target[:, :2])).clamp_min(0)
    intersection = intersection_wh.prod(dim=1)
    pa = (prediction[:, 2:] - prediction[:, :2]).clamp_min(0).prod(dim=1)
    ta = (target[:, 2:] - target[:, :2]).clamp_min(0).prod(dim=1)
    union = pa + ta - intersection
    return intersection / union.clamp_min(torch.finfo(prediction.dtype).tiny)


def student_loss(outputs, targets):
    """Return total/class/box/quality tensor scalars and JSON diagnostics.

    Fixed policy: focal BCE alpha=.25/gamma=2, divided by max(positives,1);
    box=mean(SmoothL1 signed edges)+mean(1-IoU) at reserved positives;
    quality=masked BCE * abs(detached IoU - sigmoid(logit))**2, normalized
    by max(positives,1). This continuous focal weighting suppresses easy
    background without diluting rare positive gradients by the entire grid.
    It uses a separate quality branch, not the merged class head of GFL.
    Total is class+box+quality. No nnPU.
    """
    if not isinstance(outputs, dict) or set(outputs) != set(STRIDES):
        raise ValueError('outputs must have exactly stride 4 and 8 keys')
    first = outputs[4]
    if not isinstance(first, torch.Tensor) or first.ndim != 4 or not first.is_floating_point():
        raise ValueError('heads must be floating Nx9xHxW tensors')
    n = first.shape[0]
    if n <= 0 or len(targets) != n:
        raise ValueError('one target per nonempty batch image required')
    input_hw = (first.shape[2] * 4, first.shape[3] * 4)
    class_sum, smooth_sum, iou_sum, quality_sum = (first.sum() * 0 for _ in range(4))
    positives = class_known = quality_known = negative_count = 0
    quality_target_iou_sum = 0.
    for stride in STRIDES:
        raw = outputs[stride]
        if (not isinstance(raw, torch.Tensor) or raw.shape != (n, 9, input_hw[0] // stride, input_hw[1] // stride)
                or raw.dtype != first.dtype or raw.device != first.device or not raw.is_floating_point()
                or not bool(torch.isfinite(raw).all())):
            raise ValueError('finite aligned Nx9xHxW heads with same dtype/device required')
        for batch, target in enumerate(targets):
            if tuple(target['input_hw']) != input_hw:
                raise ValueError('target and output input dimensions differ')
            level = target['levels'][stride]
            ct = level['class_target'].to(device=raw.device, dtype=raw.dtype)
            cm = level['class_mask'].to(device=raw.device)
            pm = level['positive_mask'].to(device=raw.device)
            qm = level['quality_mask'].to(device=raw.device)
            gt = level['geometry'].to(device=raw.device, dtype=raw.dtype)
            shape = raw.shape[2:]
            if ct.shape != (4, *shape) or cm.shape != ct.shape or gt.shape != ct.shape or pm.shape != shape or qm.shape != shape:
                raise ValueError('invalid target tensor shapes')
            if cm.dtype != torch.bool or pm.dtype != torch.bool or qm.dtype != torch.bool:
                raise ValueError('target masks must be bool')
            if not bool(torch.isfinite(ct).all()) or not bool(torch.isfinite(gt).all()) or bool(((ct != 0) & (ct != 1)).any()):
                raise ValueError('class targets must be binary and geometry finite')
            logits = raw[batch, :4]
            probability = logits.sigmoid()
            pt = torch.where(ct.bool(), probability, 1 - probability)
            alpha = torch.where(ct.bool(), .25, .75)
            bce = F.binary_cross_entropy_with_logits(logits.contiguous(), ct.contiguous(), reduction='none')
            class_sum = class_sum + (alpha * (1 - pt).square() * bce)[cm].sum()
            class_known += int(cm.sum())
            negative_count += int((cm & ~ct.bool()).sum())
            count = int(pm.sum())
            positives += count
            quality_target = torch.zeros_like(raw[batch, 8])
            if count:
                y, x = torch.where(pm)
                predicted_geometry = raw[batch, 4:8].permute(1, 2, 0)[y, x].contiguous()
                target_geometry = gt.permute(1, 2, 0)[y, x].contiguous()
                points = torch.stack([(x.to(raw.dtype) + .5) * stride, (y.to(raw.dtype) + .5) * stride], dim=1)
                prediction = _decoded_geometry(predicted_geometry, points, stride)
                truth = _decoded_geometry(target_geometry, points, stride)
                iou = _aligned_iou(prediction, truth)
                smooth_sum = smooth_sum + F.smooth_l1_loss(predicted_geometry, target_geometry, reduction='none').mean(dim=1).sum()
                iou_sum = iou_sum + (1 - iou).sum()
                quality_target[y, x] = iou.detach()
                quality_target_iou_sum += float(iou.detach().sum())
            if bool(qm.any()):
                qlogit = raw[batch, 8][qm].contiguous()
                qtarget = quality_target[qm].contiguous()
                qbce = F.binary_cross_entropy_with_logits(qlogit, qtarget, reduction='none')
                quality_sum = quality_sum + (qbce * (qtarget - qlogit.sigmoid()).square()).sum()
                quality_known += int(qm.sum())
    cls = class_sum / max(positives, 1)
    box = (smooth_sum + iou_sum) / max(positives, 1)
    quality = quality_sum / max(positives, 1)
    total = cls + box + quality
    if not bool(torch.isfinite(total)):
        raise FloatingPointError('nonfinite student loss')
    return {'total': total, 'class': cls, 'box': box, 'quality': quality,
            'diagnostics': {'positive_locations': positives, 'class_supervised_elements': class_known,
                            'class_negative_elements': negative_count, 'quality_supervised_locations': quality_known,
                            'positive_iou_target_mean': quality_target_iou_sum / max(positives, 1),
                            'nnpu': False, 'quality_policy': 'separate_iou_focal_beta2_positive_normalization',
                            'assignment_policy': POLICY}}
