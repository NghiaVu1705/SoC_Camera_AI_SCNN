"""Partial-label supervision for the isolated four-class tinyCNN host pilot.

Unknown locations receive no hard labels. Optional nnPU objectness uses an
explicit supplied positive prior and the non-negative empirical risk of Kiryo
et al. (2017), Eq. 6, with logistic loss, scaled by 1/prior for this pilot:
https://arxiv.org/html/1703.00593v2#S3.E6
This is the risk objective, not the paper's alternate gradient correction.
Manual positive selection need not satisfy the PU sampling assumptions; using
this objective does not establish calibrated objectness or complete labels.
"""
from __future__ import annotations

from collections import defaultdict
import math

import numpy as np
import torch
from torch.nn import functional as F


NUM_CLASSES = 4
INPUT_WH = (640, 384)
STRIDE = 4


def encode_targets_v2(boxes, labels, stride=4):
    """Encode only supplied boxes; return CPU tensors without changing inputs.

    Every unique XY center cell is a positive and a class-supervision location.
    A cell's soft target is uniform over known distinct class presence. Same
    class/cell duplicates are all omitted from geometry; different classes at
    one cell retain their separate geometry channels. No assignment is written
    to annotation files and no unknown region becomes a negative target.
    """
    if isinstance(stride, bool) or not isinstance(stride, (int, np.integer)) or stride <= 0:
        raise ValueError('stride must be a positive integer')
    if any(d % stride for d in INPUT_WH):
        raise ValueError('stride must divide the fixed input dimensions')
    boxes = np.asarray(boxes, dtype=np.float32)
    if boxes.size == 0:
        boxes = boxes.reshape(0, 4)
    if boxes.ndim != 2 or boxes.shape[1] != 4 or not np.isfinite(boxes).all():
        raise ValueError('boxes must be finite Nx4 xyxy')
    labels = np.asarray(labels)
    if labels.ndim != 1 or len(labels) != len(boxes):
        raise ValueError('labels must have shape N')
    if labels.size and not np.issubdtype(labels.dtype, np.integer):
        raise ValueError('class labels must be integers')
    labels = labels.astype(np.int64, copy=False)
    if np.any(labels < 0) or np.any(labels >= NUM_CLASSES):
        raise ValueError('class labels must be in 0..3')
    wh = boxes[:, 2:] - boxes[:, :2]
    if (wh <= 0).any() or (boxes[:, :2] < 0).any() or (boxes[:, 2:] > INPUT_WH).any():
        raise ValueError('boxes must be nonempty and inside 640x384 model input')
    centers = (boxes[:, :2] + boxes[:, 2:]) / (2 * stride)
    cells = np.floor(centers).astype(np.int64)
    class_cells, inverse = np.unique(cells, axis=0, return_inverse=True)
    presence = np.zeros((len(class_cells), NUM_CLASSES), dtype=np.float32)
    presence[inverse, labels] = 1
    presence_count = presence.sum(axis=1)
    distribution = presence / presence_count[:, None]
    single = presence_count == 1
    groups = defaultdict(list)
    for index, ((x, y), label) in enumerate(zip(cells, labels)):
        groups[(int(x), int(y), int(label))].append(index)
    valid = np.ones(len(boxes), dtype=bool)
    for indices in groups.values():
        if len(indices) > 1:
            valid[indices] = False
    to_tensor = lambda a, dtype: torch.as_tensor(np.array(a, copy=True), dtype=dtype)
    return {
        'stride': int(stride),
        'class_cells': to_tensor(class_cells, torch.long),
        'class_distribution': to_tensor(distribution, torch.float32),
        'positive_cells': to_tensor(class_cells, torch.long),
        'single_class_mask': to_tensor(single, torch.bool),
        'single_class_cells': to_tensor(class_cells[single], torch.long),
        'single_class_labels': to_tensor(presence[single].argmax(axis=1), torch.long),
        'geom_cells': to_tensor(cells[valid], torch.long),
        'geom_labels': to_tensor(labels[valid], torch.long),
        'offsets': to_tensor((centers - cells)[valid], torch.float32),
        'log_wh': to_tensor(np.log(wh[valid] / stride), torch.float32),
        'boxes': to_tensor(boxes[valid], torch.float32),
        'annotated_objects': int(len(boxes)),
        'class_cells_count': int(len(class_cells)),
        'single_class_cells_count': int(single.sum()),
        'mixed_class_cells_count': int((~single).sum()),
        'geometry_objects': int(valid.sum()),
        'same_class_collision_objects': int((~valid).sum()),
        'geometry_collision_objects': int((~valid).sum()),
    }


def _cells(value, name, device, width, height):
    value = torch.as_tensor(value, device=device)
    if value.dtype != torch.long or value.ndim != 2 or value.shape[1] != 2:
        raise ValueError(f'{name} must be a long tensor with shape Mx2 XY')
    if len(value) and (bool((value < 0).any()) or bool((value[:, 0] >= width).any()) or bool((value[:, 1] >= height).any())):
        raise ValueError(f'{name} outside output grid')
    return value


def partial_loss_v2(raw, objectness, targets, *, class_weights=None, pu_prior=None, valid_rects=None):
    """Weighted soft class CE + 2*balanced geometry + optional normalized nnPU.

    raw: N,4,5,H,W; objectness: N,1,H,W or N,H,W, ignored when PU is off.
    Geometry is averaged within each present class first, then class-weighted.
    U is every cell whose center falls within its image's valid xyxy rectangle,
    including all P. A PU batch requires at least one positive; all positive
    cells must be inside U. Each target carries the stride used by its encoder.
    Return (differentiable scalar, JSON-serializable scalar components).
    """
    if not isinstance(raw, torch.Tensor) or not raw.is_floating_point() or raw.ndim != 5 or raw.shape[1:3] != (4, 5):
        raise ValueError('raw must be floating Nx4x5xHxW')
    batch, _, _, height, width = raw.shape
    if batch <= 0 or height <= 0 or width <= 0 or len(targets) != batch:
        raise ValueError('nonempty raw batch and one target per image required')
    weights = torch.ones(4, device=raw.device, dtype=raw.dtype) if class_weights is None else torch.as_tensor(class_weights, device=raw.device, dtype=raw.dtype)
    if weights.shape != (4,) or not bool(torch.isfinite(weights).all()) or bool((weights <= 0).any()):
        raise ValueError('class_weights must be four finite positive values')
    if valid_rects is not None and len(valid_rects) != batch:
        raise ValueError('one valid rectangle per image required')
    if pu_prior is not None:
        if isinstance(pu_prior, bool) or not math.isfinite(float(pu_prior)) or not 0 < float(pu_prior) < 1:
            raise ValueError('pu_prior must be strictly between 0 and 1')
        if not isinstance(objectness, torch.Tensor) or not objectness.is_floating_point():
            raise ValueError('PU requires floating objectness logits')
        if objectness.shape == (batch, 1, height, width):
            objectness = objectness[:, 0]
        if objectness.shape != (batch, height, width) or objectness.device != raw.device:
            raise ValueError('objectness must share raw device and Nx1xHxW or NxHxW shape')
    # Zero-linked raw preserves a valid backward path even for an empty batch.
    zero = raw.sum() * 0
    class_logits, distributions, geom_logits, geom_targets, geom_labels = [], [], [], [], []
    positive_logits, marginal_logits = [], []
    single_count, positive_count = 0, 0
    for n, target in enumerate(targets):
        cells = _cells(target['class_cells'], 'class_cells', raw.device, width, height)
        dist = torch.as_tensor(target['class_distribution'], device=raw.device, dtype=raw.dtype)
        if dist.shape != (len(cells), 4) or not bool(torch.isfinite(dist).all()) or bool((dist < 0).any()):
            raise ValueError('class_distribution must be finite nonnegative Mx4')
        if len(cells) and not bool(torch.allclose(dist.sum(dim=1), torch.ones(len(cells), device=raw.device, dtype=raw.dtype))):
            raise ValueError('class distributions must sum to one')
        # Targets are metadata, so validate uniqueness on CPU: Torch 2.8 MPS
        # does not implement unique_dim. No model values cross this boundary.
        if len(cells) != len(torch.unique(cells.detach().cpu(), dim=0)):
            raise ValueError('class_cells must be unique')
        if len(cells):
            x, y = cells[:, 0], cells[:, 1]
            class_logits.append(raw[n, :, 0, y, x].transpose(0, 1).contiguous())
            distributions.append(dist)
        single_count += int((dist.gt(0).sum(dim=1) == 1).sum())
        positive_count += len(cells)
        gc = _cells(target['geom_cells'], 'geom_cells', raw.device, width, height)
        gl = torch.as_tensor(target['geom_labels'], device=raw.device)
        offsets = torch.as_tensor(target['offsets'], device=raw.device, dtype=raw.dtype)
        log_wh = torch.as_tensor(target['log_wh'], device=raw.device, dtype=raw.dtype)
        if gl.dtype != torch.long or gl.shape != (len(gc),) or bool(((gl < 0) | (gl >= 4)).any()):
            raise ValueError('geom_labels must be long K in 0..3')
        if offsets.shape != (len(gc), 2) or log_wh.shape != (len(gc), 2):
            raise ValueError('geometry targets must be Kx2')
        if not bool(torch.isfinite(offsets).all()) or not bool(torch.isfinite(log_wh).all()) or bool(((offsets < 0) | (offsets >= 1)).any()):
            raise ValueError('finite geometry with offsets in [0,1) required')
        if len(gc):
            gx, gy = gc[:, 0], gc[:, 1]
            geom_logits.append(raw[n].permute(2, 3, 0, 1)[gy, gx, gl, 1:].contiguous())
            geom_targets.append(torch.cat([offsets, log_wh], dim=1).contiguous())
            geom_labels.append(gl)
        if pu_prior is not None:
            positives = _cells(target['positive_cells'], 'positive_cells', raw.device, width, height)
            if not torch.equal(positives, cells):
                raise ValueError('positive_cells must equal all unique annotated class cells')
            stride = target.get('stride')
            if isinstance(stride, bool) or not isinstance(stride, int) or stride <= 0:
                raise ValueError('PU target requires positive integer stride')
            rect = (0, 0, width * stride, height * stride) if valid_rects is None else valid_rects[n]
            rect = np.asarray(rect, dtype=np.float64)
            if rect.shape != (4,) or not np.isfinite(rect).all() or not (0 <= rect[0] < rect[2] <= width * stride and 0 <= rect[1] < rect[3] <= height * stride):
                raise ValueError('valid rectangle must be inside model grid extent')
            xs = (torch.arange(width, device=raw.device, dtype=raw.dtype) + .5) * stride
            ys = (torch.arange(height, device=raw.device, dtype=raw.dtype) + .5) * stride
            mask = ((ys >= rect[1]) & (ys < rect[3]))[:, None] & ((xs >= rect[0]) & (xs < rect[2]))[None, :]
            if not bool(mask.any()):
                raise ValueError('valid rectangle contains no cell centers')
            if len(positives):
                px, py = positives[:, 0], positives[:, 1]
                if not bool(mask[py, px].all()):
                    raise ValueError('positive center cells must be within marginal valid grid')
                positive_logits.append(objectness[n, py, px].contiguous())
            marginal_logits.append(objectness[n][mask].contiguous())
    if class_logits:
        logits, q = torch.cat(class_logits), torch.cat(distributions)
        weighted_q = q * weights[None, :]
        cls_loss = -(weighted_q * F.log_softmax(logits, dim=1)).sum() / weighted_q.sum()
    else:
        cls_loss = zero
    geometry_loss, geometry_count = zero, 0
    if geom_logits:
        prediction, expected, labels = torch.cat(geom_logits), torch.cat(geom_targets), torch.cat(geom_labels)
        per_object = (F.smooth_l1_loss(prediction[:, :2].sigmoid().contiguous(), expected[:, :2].contiguous(), reduction='none').mean(dim=1)
                      + F.smooth_l1_loss(prediction[:, 2:].contiguous(), expected[:, 2:].contiguous(), reduction='none').mean(dim=1))
        present = torch.tensor([cls for cls in range(4) if bool((labels == cls).any())], device=raw.device, dtype=torch.long)
        class_means = torch.stack([per_object[labels == cls].mean() for cls in present])
        geometry_loss = (class_means * weights[present]).sum() / weights[present].sum()
        geometry_count = len(labels)
    pu_loss, positive_risk, negative_risk, marginal_risk, negative_before_clamp = zero, zero, zero, zero, zero
    marginal_count = 0
    if pu_prior is not None:
        if positive_count == 0:
            raise ValueError('nnPU requires at least one positive in every batch')
        positives, marginal = torch.cat(positive_logits), torch.cat(marginal_logits)
        prior = float(pu_prior)
        positive_risk = prior * F.softplus(-positives).mean()
        marginal_risk = F.softplus(marginal).mean()
        negative_before_clamp = marginal_risk - prior * F.softplus(positives).mean()
        negative_risk = negative_before_clamp.clamp_min(0)
        pu_loss = (positive_risk + negative_risk) / prior
        marginal_count = len(marginal)
    loss = cls_loss + 2 * geometry_loss + pu_loss
    if not bool(torch.isfinite(loss)):
        raise FloatingPointError('nonfinite partial loss')
    scalar = lambda value: float(value.detach())
    return loss, {
        'loss': scalar(loss), 'class_ce': scalar(cls_loss), 'box_loss': scalar(geometry_loss),
        'pu_loss': scalar(pu_loss), 'pu_positive_risk': scalar(positive_risk),
        'pu_marginal_risk': scalar(marginal_risk), 'pu_negative_risk_unclamped': scalar(negative_before_clamp),
        'pu_negative_risk': scalar(negative_risk), 'pu_enabled': pu_prior is not None,
        'pu_prior': None if pu_prior is None else float(pu_prior),
        'class_cells': sum(len(t['class_cells']) for t in targets),
        'single_class_cells': single_count, 'geometry_objects': geometry_count,
        'positive_cells': positive_count, 'marginal_cells': marginal_count,
    }
