"""Read-only manual-box pilot input and partial-supervision loss.

Unknown pixels never become background targets. This loss learns class and
geometry at annotated centers only; it does NOT learn calibrated objectness.
It cannot establish full-frame detector precision from partial annotations.
"""
from __future__ import annotations

import hashlib
import json
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps
import torch
from torch.nn import functional as F

from .tinycnn_detector import CLASSES, INPUT_SHAPE, STRIDE


def sha256(path):
    digest = hashlib.sha256()
    with Path(path).open('rb') as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def letterbox_geometry(width, height):
    if width <= 0 or height <= 0:
        raise ValueError('Positive native dimensions required')
    _, out_h, out_w = INPUT_SHAPE
    scale = min(out_w / width, out_h / height)
    new_w, new_h = round(width * scale), round(height * scale)
    left, top = (out_w - new_w) // 2, (out_h - new_h) // 2
    return (new_w / width, new_h / height), (left, top), (left, top, left + new_w, top + new_h)


def encode_centers(boxes, labels):
    """Exclude every object at an ambiguous shared cell, without overwriting.

    A single class-CE target cannot represent two objects at one cell even
    when their classes differ. Report this stride-capacity loss explicitly.
    """
    boxes = np.asarray(boxes, dtype=np.float32).reshape(-1, 4)
    labels = np.asarray(labels, dtype=np.int64)
    if labels.shape != (len(boxes),) or not np.isfinite(boxes).all():
        raise ValueError('Invalid boxes/labels')
    if np.any(labels < 0) or np.any(labels >= len(CLASSES)):
        raise ValueError('Unknown class')
    wh = boxes[:, 2:] - boxes[:, :2]
    centers = (boxes[:, :2] + boxes[:, 2:]) / (2 * STRIDE)
    cells = np.floor(centers).astype(np.int64)
    if (wh <= 0).any() or (cells < 0).any() or (cells[:, 0] >= 80).any() or (cells[:, 1] >= 48).any():
        raise ValueError('Box outside model input or empty box')
    if len(cells):
        _, reverse, counts = np.unique(cells, axis=0, return_inverse=True, return_counts=True)
        valid = counts[reverse] == 1
    else:
        valid = np.zeros(0, dtype=bool)
    return {
        'cells': torch.as_tensor(cells[valid], dtype=torch.long),
        'labels': torch.as_tensor(labels[valid], dtype=torch.long),
        'offsets': torch.as_tensor((centers - cells)[valid], dtype=torch.float32),
        'log_wh': torch.as_tensor(np.log(wh[valid] / STRIDE), dtype=torch.float32),
        'boxes': torch.as_tensor(boxes[valid], dtype=torch.float32),
        'collision_objects': int((~valid).sum()),
        'annotated_objects': int(len(boxes)),
    }


class FrozenManualFrames:
    """Loads only the specified immutable cohort; no raw queue or holdout."""
    def __init__(self, root, rows):
        self.root = Path(root).resolve()
        self.rows = rows

    def load(self, index):
        row = self.rows[index]
        image_path = (self.root / row['image_path']).resolve()
        label_path = (self.root / row['label_path']).resolve()
        for path in (image_path, label_path):
            if not path.is_relative_to(self.root):
                raise ValueError('Input escapes annotation workspace')
        if sha256(image_path) != row['image_sha256'] or sha256(label_path) != row['label_sha256']:
            raise ValueError('Frozen input hash mismatch')
        annotation = json.loads(label_path.read_text())
        if annotation.get('model') != 'perception_coarse' or annotation.get('image_sha256') != row['image_sha256']:
            raise ValueError('Wrong annotation identity')
        if annotation.get('coordinate_space') != 'EXIF_UPRIGHT_NATIVE_PIXELS':
            raise ValueError('Unsupported coordinate system')
        if annotation.get('coverage_scope') not in ('selected_objects_only_others_unknown', 'manual_empty_declaration'):
            raise ValueError('Unsupported coverage contract')
        with Image.open(image_path) as opened:
            image = ImageOps.exif_transpose(opened).convert('RGB')
        width, height = image.size
        if annotation['image_size_wh'] != [width, height]:
            raise ValueError('Native dimensions mismatch')
        (sx, sy), (left, top), rect = letterbox_geometry(width, height)
        canvas = Image.new('RGB', (640, 384), color=(114, 114, 114))
        image = image.resize((rect[2] - left, rect[3] - top), Image.Resampling.BILINEAR)
        canvas.paste(image, (left, top))
        boxes, labels = [], []
        for box in annotation['boxes']:
            class_id = box['class_id']
            if type(class_id) is not int or not 0 <= class_id < 4 or box['class_name'] != CLASSES[class_id]:
                raise ValueError('Manual class mapping mismatch')
            x1, y1, x2, y2 = box['bbox']
            if not np.isfinite([x1,y1,x2,y2]).all() or not (0 <= x1 < x2 <= width and 0 <= y1 < y2 <= height):
                raise ValueError('Invalid manual geometry')
            boxes.append([x1*sx+left, y1*sy+top, x2*sx+left, y2*sy+top])
            labels.append(class_id)
        target = {'boxes': np.asarray(boxes, np.float32).reshape(-1,4), 'labels': np.asarray(labels,np.int64)}
        return {
            'image': torch.from_numpy(np.array(canvas).transpose(2,0,1).copy()).float().div_(255),
            'target': target, 'encoded': encode_centers(boxes, labels),
            'valid_rect': rect, 'image_id': row['image_id'],
            'coverage_scope': annotation['coverage_scope'],
        }


def partial_center_loss(raw, encoded, class_weights=None):
    """Class CE and geometry only at unambiguous, manually annotated centers."""
    logits, classes, geometry, targets = [], [], [], []
    for n, item in enumerate(encoded):
        cells, labels = item['cells'].to(raw.device), item['labels'].to(raw.device)
        if not len(cells):
            continue
        x, y = cells[:, 0], cells[:, 1]
        logits.append(raw[n, :, 0, y, x].transpose(0, 1))
        classes.append(labels)
        geometry.append(raw[n, labels, 1:, y, x])
        targets.append(torch.cat([item['offsets'], item['log_wh']], dim=1).to(raw.device))
    if not logits:
        return raw.sum() * 0, {'class_ce': 0.0, 'box_loss': 0.0, 'supervised_objects': 0}
    logits, classes = torch.cat(logits), torch.cat(classes)
    geometry, targets = torch.cat(geometry), torch.cat(targets)
    cls_loss = F.cross_entropy(logits, classes, weight=class_weights)
    # MPS SmoothL1 requires contiguous slices on this admitted Torch runtime.
    box_loss = F.smooth_l1_loss(geometry[:, :2].sigmoid().contiguous(), targets[:, :2].contiguous()) + F.smooth_l1_loss(geometry[:, 2:].contiguous(), targets[:, 2:].contiguous())
    loss = cls_loss + 2 * box_loss
    return loss, {'class_ce': float(cls_loss.detach()), 'box_loss': float(box_loss.detach()), 'supervised_objects': len(classes)}


def proposal_ranking_raw(raw):
    """Convert class-CE scores to decoder-compatible ranking logits.

    Class confidence is conditional on a candidate object being present.
    It is not objectness; ranking full-frame proposals is exploratory only.
    """
    result = raw.clone()
    probability = raw[:, :, 0].softmax(dim=1).clamp(1e-6, 1 - 1e-6)
    result[:, :, 0] = torch.logit(probability)
    return result
