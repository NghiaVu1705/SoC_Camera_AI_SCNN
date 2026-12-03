"""DSV1 dataset-only adapters; no model execution, optimizer or label inference.

P0 crop interfaces are reused. Coarse geometry follows M1G1 positive-only units
and the public M1P1 bilinear renderer; this is a separate development profile,
not adoption of bilinear into P0, production preprocessing, or temporal truth.
"""
from __future__ import annotations

import argparse
from collections import Counter, defaultdict
from dataclasses import dataclass
from fractions import Fraction
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import stat
import struct
from typing import Any

import numpy as np
from PIL import Image
import torch
from torch import Tensor

from .scnn_source_resolver import SourceResolver
from .data import DevelopmentIdentity, DevelopmentSample, validate_group_assignment
from .losses import ClassTarget, CTCTarget, DenseTarget, OCR_ALPHABET, Supervision
from .model import FrameContext
from .preprocess import canonical_sha256, preprocess_crop, read_preprocess_contract
from scripts.coarse_pixel_reference import CoarsePixelHold, render_coarse_rgb8

PROFILES = {
    'P0_HELMET_V1': ('helmet_roi96', (3, 96, 96)),
    'P0_OCR_LINE_V1': ('ocr_line32x160', (1, 32, 160)),
    'P0_PLATE_V1': ('plate_roi128x192', (3, 128, 192)),
    'DSV1_COARSE_M1G1_BILINEAR_POSITIVE_V1': ('perception_coarse', (3, 384, 640)),
    'DSV2_COARSE_OBSERVED_V1': ('perception_coarse', (3, 384, 640)),
    'DSV2_PLATE_OBSERVED_V1': ('plate_roi128x192', (3, 128, 192)),
}
ROLES = {'internal_train', 'internal_validation'}
MAX_IMAGE_BYTES = 64 * 1024 * 1024
MAX_PIXELS = 64 * 1024 * 1024
OCR_NORMALIZATION_SHA256 = '2d984f1c3f1db28ff49ca8e7e7f31904ed76c92f5d2d8a00e81196eb8e57ed23'

OCR_MANUAL_NORMALIZATION_POLICY = {
    'id': 'development-ocr-fresh-agent-manual-ascii-uppercase-remove-space-dot-hyphen-v1',
    'revision': 1,
    'scope': 'DEVELOPMENT_ONLY; mechanical target encoding from fresh agent manual literal, no independent quality or gold claim',
    'literal_source': 'agent_manual_through_UI',
    'uppercase': 'ASCII a-z to A-Z only',
    'removed_codepoints': ['U+0020 SPACE', 'U+002E FULL STOP', 'U+002D HYPHEN-MINUS'],
    'other_characters': 'retained verbatim; no Unicode folding or punctuation substitutions',
    'literal_text': 'retained verbatim with immutable manual record identity',
    'sequence_and_row_order': 'retained; no reordering, unfolding, row guessing, or row-specific labels generated',
    'target_text': 'caller explicit; exactly recipe(literal_text), no source-label equality assertion',
}
OCR_MANUAL_NORMALIZATION_SHA256 = 'ddc720eac4c57c24fe9510a633e19506efe400a4e236d48410bef1921a1d53a0'


class DatasetHold(ValueError):
    """An invalid declaration fails before it can be treated as supervision."""


def _need(ok: bool, message: str) -> None:
    if not ok:
        raise DatasetHold(message)


def _integer(value: Any, low: int = 0, high: int = (1 << 63) - 1) -> bool:
    return type(value) is int and low <= value <= high


def _digest(value: Any) -> bool:
    return type(value) is str and len(value) == 64 and all(c in '0123456789abcdef' for c in value)


def _text(value: Any) -> bool:
    return type(value) is str and 0 < len(value) <= 2048 and '\x00' not in value


def _strict_json(raw: bytes) -> Any:
    def pairs(items):
        result = {}
        for key, value in items:
            _need(key not in result, 'Duplicate JSON key')
            result[key] = value
        return result
    def constant(value):
        raise DatasetHold('Nonfinite JSON value: ' + value)
    return json.loads(raw.decode('utf-8'), object_pairs_hook=pairs, parse_constant=constant)


def _path(project: Path, relative: str) -> Path:
    _need(type(relative) is str and '\\' not in relative, 'Relative POSIX path required')
    parts = PurePosixPath(relative)
    _need(not parts.is_absolute() and bool(parts.parts) and all(p not in {'.', '..'} for p in parts.parts)
          and str(parts) == relative, 'Unsafe or noncanonical path')
    current = project
    for part in parts.parts:
        current = current / part
        _need(not current.is_symlink(), 'Symlink payload or ancestor is not independent media')
    info = current.stat()
    _need(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, 'Regular independent file required')
    return current


def _read(project: Path, pin: dict, cap: int = MAX_IMAGE_BYTES) -> bytes:
    _need(type(pin) is dict and _digest(pin.get('sha256')), 'Missing file SHA256')
    path = _path(project, pin.get('path'))
    size = path.stat().st_size
    _need(0 < size <= cap, 'File size outside loader bound')
    if 'bytes' in pin:
        _need(_integer(pin['bytes'], 1) and size == pin['bytes'], 'File byte count mismatch')
    raw = path.read_bytes()
    _need(hashlib.sha256(raw).hexdigest() == pin['sha256'], 'File SHA256 mismatch: ' + pin['path'])
    return raw


def _bbox(value: Any, wh: tuple[int, int]) -> tuple[int, int, int, int]:
    _need(type(value) is list and len(value) == 4 and all(_integer(v) for v in value), 'Integer native xyxy required')
    x1, y1, x2, y2 = value
    _need(0 <= x1 < x2 <= wh[0] and 0 <= y1 < y2 <= wh[1], 'BBox outside native pixel-edge geometry')
    return x1, y1, x2, y2


def _inside(inner, outer) -> bool:
    return outer[0] <= inner[0] < inner[2] <= outer[2] and outer[1] <= inner[1] < inner[3] <= outer[3]


def _decode(raw: bytes, image: dict) -> tuple[np.ndarray, dict]:
    wh = image['width'], image['height']
    with Image.open(io.BytesIO(raw)) as decoded:
        _need(decoded.size == wh and decoded.mode in {'RGB', 'L'}, 'Decoded geometry/mode mismatch')
        _need(decoded.width * decoded.height <= MAX_PIXELS, 'Decode exceeds pixel bound')
        orientation = decoded.getexif().get(274)
        decoded.load()
        pixels = np.asarray(decoded, dtype=np.uint8).copy()
        mode = decoded.mode
    if mode == 'L':
        pixels = np.repeat(pixels[:, :, None], 3, axis=2)
    return pixels, {'decoded_mode': mode, 'exif_orientation': orientation, 'exif_applied': False,
                    'icc_applied': False, 'source_wh': list(wh)}


def _crop_p0(raw: bytes, image: dict, annotation: dict, graph: str):
    box = annotation.get('crop_bbox')
    origin = [0, 0]
    wh = (image['width'], image['height'])
    if box is not None:
        x1, y1, x2, y2 = _bbox(box, wh)
        pixels, _ = _decode(raw, image)
        output = io.BytesIO()
        Image.fromarray(pixels[y1:y2, x1:x2]).save(output, format='PNG')
        raw, wh, origin = output.getvalue(), (x2 - x1, y2 - y1), [x1, y1]
    result = preprocess_crop(raw, graph, expected_wh=wh)
    geometry = dict(result.geometry, original_wh=[image['width'], image['height']],
                    crop_origin_xy=origin, crop_bbox=box,
                    inverse_edge_x=[origin[0], result.geometry['padding_tblr'][2], wh[0], result.geometry['resized_hw'][1]],
                    inverse_edge_y=[origin[1], result.geometry['padding_tblr'][0], wh[1], result.geometry['resized_hw'][0]])
    return result.tensor_chw, result.valid_hw, geometry


def _fit(width: int, height: int, target_wh: tuple[int, int]):
    tw, th = target_wh
    if tw * height <= th * width:
        rw, rh = tw, (2 * height * tw + width) // (2 * width)
    else:
        rw, rh = (2 * width * th + height) // (2 * height), th
    _need(rw > 0 and rh > 0, 'Degenerate rounded geometry')
    return rw, rh, (tw - rw) // 2, (th - rh) // 2


def _float32(value: Fraction) -> float:
    """Exact rational -> binary32 round-to-nearest-even, with no double rounding."""
    n, d = value.numerator, value.denominator
    if n == 0:
        return 0.0
    sign, n = (1 if n < 0 else 0), abs(n)
    exponent = n.bit_length() - d.bit_length()
    below_power = n < d << exponent if exponent >= 0 else n << -exponent < d
    if below_power:
        exponent -= 1
    shift = 23 - max(exponent, -126)
    q, r = divmod(n << shift, d) if shift >= 0 else divmod(n, d << -shift)
    denom = d if shift >= 0 else d << -shift
    q += int(2 * r > denom or (2 * r == denom and q % 2))
    if q >= 1 << 24:
        q >>= 1
        exponent += 1
    _need(exponent <= 127, 'Target overflows binary32')
    encoded_exp = 0 if exponent < -126 and q < 1 << 23 else max(exponent, -126) + 127
    bits = sign << 31 | encoded_exp << 23 | (q if encoded_exp == 0 else q - (1 << 23))
    return struct.unpack('<f', struct.pack('<I', bits))[0]


def _ocr_target(annotation: dict) -> str | None:
    """Validate an explicit existing target, never silently normalize a label."""
    literal = annotation.get('literal_text')
    target = annotation.get('target_text', literal)
    _need((literal is None or type(literal) is str) and (target is None or type(target) is str), 'OCR text fields must be strings or explicit null')
    normalization = annotation.get('normalization')
    if normalization is None:
        _need(target == literal, 'OCR target differs from literal without explicit normalization')
        return target
    _need(type(normalization) is dict and _text(literal) and _text(target), 'Explicit OCR literal/target/policy required')
    policy = normalization.get('policy')
    _need(type(policy) is dict, 'Unsupported OCR normalization policy')
    comparison = ''.join(chr(ord(c) - 32) if 'a' <= c <= 'z' else c for c in literal if c not in ' .-')
    if normalization.get('policy_sha256') == OCR_MANUAL_NORMALIZATION_SHA256:
        _need(canonical_sha256(policy) == OCR_MANUAL_NORMALIZATION_SHA256,
              'Unsupported OCR manual normalization policy')
        _need(set(normalization) == {'policy', 'policy_sha256', 'source_review_ref', 'manual_record_sha256', 'literal_source'},
              'OCR manual normalization fields must be exact; mixed source policy forbidden')
        _need('target_text' in annotation, 'OCR manual target must be explicitly supplied')
        _need(_text(normalization.get('source_review_ref')) and _digest(normalization.get('manual_record_sha256'))
              and normalization.get('literal_source') == 'agent_manual_through_UI',
              'OCR manual normalization needs immutable manual provenance')
        _need(target == comparison, 'OCR manual target differs from exact policy comparison')
    else:
        _need(normalization.get('policy_sha256') == OCR_NORMALIZATION_SHA256
              and canonical_sha256(policy) == OCR_NORMALIZATION_SHA256, 'Unsupported OCR normalization policy')
        _need(not any(k in normalization for k in ('manual_record_sha256', 'literal_source')),
              'Mixed OCR normalization provenance forbidden')
        _need(_text(normalization.get('source_review_ref')), 'OCR normalization needs source review provenance')
        _need(target == comparison == normalization.get('source_label'), 'OCR target differs from unchanged source or exact policy comparison')
    return target


def _observation(field: Any, statuses: set[str]) -> str:
    _need(type(field) is dict and field.get('status') in statuses, 'Explicit observed-field status required')
    provenance = field.get('provenance')
    _need(type(provenance) is dict and provenance.get('method') == 'agent_manual_through_UI'
          and _digest(provenance.get('record_sha256')) and _text(provenance.get('source_ref')),
          'Observed channel requires immutable manual UI provenance; ROOT verifies journal binding')
    if field['status'] == 'unknown':
        _need(_text(field.get('reason')), 'Unknown observation requires reason')
    return field['status']


def _coarse(annotation: dict, pixels: np.ndarray, *, observed: bool = False):
    scopes = {'selected_objects_only_others_unknown', 'complete_frame_vehicles_riders_heads'} if observed else {'selected_objects_only_others_unknown'}
    _need(annotation.get('coverage_scope') in scopes, 'Coarse coverage must preserve unknown background')
    if observed:
        _need(annotation.get('target_policy') == 'DSV2_OBSERVED_CHANNELS_1', 'Explicit observed target policy required')
    height, width = pixels.shape[:2]
    rw, rh, left, top = _fit(width, height, (640, 384))
    entities = annotation.get('entities')
    _need(type(entities) is list and len(entities) <= 4096, 'Explicit bounded coarse entities required')
    by_id, boxes = {}, {}
    categories = {'vehicle', 'rider', 'head'}
    for entity in entities:
        _need(type(entity) is dict and _text(entity.get('id')) and entity['id'] not in by_id, 'Duplicate/missing entity ID')
        category = entity.get('category')
        _need(category in categories and entity.get('source_unit') == 'individual_' + category,
              'Composite or unknown source unit cannot become an individual object')
        _need(entity.get('visibility') in {'visible', 'partial', 'ambiguous'}, 'Explicit visibility required')
        _need(entity.get('association_status') in {'confirmed', 'unknown'}, 'Explicit association required')
        _need(entity.get('head_presence') in ({'located', 'ambiguous'} if category == 'head' else {'not_applicable'}), 'Invalid head-presence declaration')
        by_id[entity['id']], boxes[entity['id']] = entity, _bbox(entity.get('bbox'), (width, height))
        if observed and 'ground_contact' in entity:
            _need(category == 'vehicle', 'Ground contact belongs only to vehicle')
            contact = entity['ground_contact']
            state = _observation(contact, {'observed', 'unknown'})
            p = contact.get('point')
            if state == 'observed':
                box = boxes[entity['id']]
                _need(type(p) is list and len(p) == 2 and all(_integer(v) for v in p)
                      and box[0] <= p[0] <= box[2] and box[1] <= p[1] <= box[3], 'Observed contact outside visible vehicle extent')
            else:
                _need(p is None, 'Unknown ground contact must not contain inferred point')
        if observed and 'head_visibility' in entity:
            _need(category == 'head', 'Head visibility belongs only to head')
            _observation(entity['head_visibility'], {'full_visible', 'partial_visible', 'unknown'})
    for entity in entities:
        parent = entity.get('parent_id')
        if entity['category'] == 'vehicle':
            _need(parent is None and entity.get('parent_reason') == 'not_applicable', 'Vehicle cannot have inferred parent')
            _need(entity.get('subtype') in {'motorcycle', 'car', 'bus', 'truck', 'bicycle', 'other', 'unknown'}, 'Unknown vehicle subtype')
        elif parent is None:
            _need(entity.get('parent_reason') in {'occlusion', 'multiple_candidates', 'insufficient_context'}, 'Missing explicit unknown-parent reason')
        else:
            wanted = 'vehicle' if entity['category'] == 'rider' else 'rider'
            _need(parent in by_id and by_id[parent]['category'] == wanted and entity.get('parent_reason') == 'not_applicable', 'Invalid typed parent reference')
        if entity['category'] != 'vehicle' and entity['association_status'] == 'confirmed':
            _need(parent is not None, 'Confirmed association cannot have unknown parent')
            if entity['category'] == 'head':
                rider = by_id[parent]
                _need(rider.get('parent_id') in by_id and by_id[rider['parent_id']]['category'] == 'vehicle', 'Confirmed head association lacks complete chain')
    def eligible(entity):
        return entity['visibility'] != 'ambiguous' and (entity['category'] != 'head' or entity['head_presence'] == 'located')
    def point(x, y):
        return Fraction(left) + Fraction(x) * rw / width, Fraction(top) + Fraction(y) * rh / height
    values = {'vehicle_head': torch.zeros((1, 8, 48, 80)), 'rider_head': torch.zeros((1, 13, 96, 160))}
    masks = {key: torch.zeros(value.shape, dtype=torch.bool) for key, value in values.items()}
    seen, anchors = set(), []
    for entity in entities:
        if not eligible(entity):
            continue
        category = entity['category']
        x1, y1, x2, y2 = boxes[entity['id']]
        qx, qy = point(Fraction(x1 + x2, 2), Fraction(y1 + y2, 2))
        stride = 8 if category == 'vehicle' else 4
        col, row = qx // stride, qy // stride
        key = (category, row, col)
        _need(key not in seen, 'Coarse same-category cell collision: whole sample HOLD')
        seen.add(key)
        head = 'vehicle_head' if category == 'vehicle' else 'rider_head'
        channels = ({0: Fraction(1), 2: Fraction((x2 - x1) * rw, width * stride),
                     3: Fraction((y2 - y1) * rh, height * stride), 4: qx / stride - col, 5: qy / stride - row}
                    if category == 'vehicle' else
                    {(0 if category == 'rider' else 5): Fraction(1),
                     (1 if category == 'rider' else 6): Fraction((x2 - x1) * rw, width * stride),
                     (2 if category == 'rider' else 7): Fraction((y2 - y1) * rh, height * stride),
                     (3 if category == 'rider' else 8): qx / stride - col,
                     (4 if category == 'rider' else 9): qy / stride - row})
        if category == 'vehicle' and entity['subtype'] == 'motorcycle':
            channels[1] = Fraction(1)
        elif observed and category == 'vehicle' and entity['subtype'] != 'unknown':
            channels[1] = Fraction(0)
        if observed and category == 'vehicle' and entity.get('ground_contact', {}).get('status') == 'observed':
            gx, gy = point(*entity['ground_contact']['point'])
            channels[6], channels[7] = (gx - qx) / 8, (gy - qy) / 8
        if observed and category == 'head' and entity.get('head_visibility', {}).get('status') in {'full_visible', 'partial_visible'}:
            channels[12] = Fraction(int(entity['head_visibility']['status'] == 'full_visible'))
        if category == 'head' and entity['association_status'] == 'confirmed':
            rider = by_id.get(entity['parent_id'])
            _need(rider is not None and rider.get('parent_id') in by_id
                  and by_id[rider['parent_id']]['category'] == 'vehicle', 'Confirmed head association lacks complete chain')
            if eligible(rider):
                bx = boxes[rider['id']]
                rx, ry = point(Fraction(bx[0] + bx[2], 2), Fraction(bx[1] + bx[3], 2))
                channels[10], channels[11] = (rx - qx) / 4, (ry - qy) / 4
        for channel, value in channels.items():
            _need(not bool(masks[head][0, channel, row, col]), 'Dense target collision')
            values[head][0, channel, row, col] = _float32(value)
            masks[head][0, channel, row, col] = True
        anchors.append({'entity_id': entity['id'], 'head': head, 'row': row, 'col': col, 'channels': sorted(channels)})
    negative_counts = {}
    if observed and annotation['coverage_scope'] == 'complete_frame_vehicles_riders_heads':
        coverage = annotation.get('coverage')
        _need(type(coverage) is dict and coverage.get('scope') == 'complete'
              and coverage.get('negative_authorization') in {'none', 'reviewed_background'}, 'Explicit complete coverage authorization required')
        ignores = annotation.get('ignore_regions')
        _need(type(ignores) is list, 'Complete scene needs explicit ignore regions')
        exclusions = list(boxes.values()) + [_bbox(box, (width, height)) for box in ignores]
        if coverage['negative_authorization'] == 'reviewed_background':
            author = annotation.get('provenance', {}).get('operator_id')
            reviewer = coverage.get('reviewer_operator_id')
            _need(coverage.get('review_outcome') == 'consistent' and _text(author) and _text(reviewer)
                  and author != reviewer and _digest(coverage.get('review_record_sha256'))
                  and _text(coverage.get('review_ref')), 'Background requires distinct fresh semantic reviewer binding')
            for head, channel, stride in [('vehicle_head', 0, 8), ('rider_head', 0, 4), ('rider_head', 5, 4)]:
                count = 0
                for row in range(values[head].shape[2]):
                    for col in range(values[head].shape[3]):
                        x, y = col * stride, row * stride
                        if not (left <= x and x + stride <= left + rw and top <= y and y + stride <= top + rh):
                            continue
                        footprint = (Fraction((x - left) * width, rw), Fraction((y - top) * height, rh),
                                     Fraction((x + stride - left) * width, rw), Fraction((y + stride - top) * height, rh))
                        if all(footprint[2] < b[0] or footprint[0] > b[2] or footprint[3] < b[1] or footprint[1] > b[3] for b in exclusions):
                            _need(not bool(masks[head][0, channel, row, col]), 'Negative overlaps positive anchor')
                            masks[head][0, channel, row, col] = True
                            count += 1
                negative_counts[head + '/' + str(channel)] = count
    rendered = render_coarse_rgb8(pixels.tobytes(), width, height)
    _need(not isinstance(rendered, CoarsePixelHold), 'Coarse pixel renderer HOLD')
    image = torch.from_numpy(np.frombuffer(rendered.signed_int8_chw, dtype=np.int8).copy().astype(np.float32).reshape(3, 384, 640) / np.float32(128))
    valid = torch.from_numpy(np.frombuffer(rendered.valid_mask_hw, dtype=np.uint8).copy().reshape(384, 640).astype(np.bool_))
    geometry = {'profile': 'DSV1_COARSE_M1G1_BILINEAR_POSITIVE_V1', 'source_wh': [width, height],
                'resized_wh': [rw, rh], 'pad_left_top': [left, top], 'scale_x': [rw, width], 'scale_y': [rh, height],
                'inverse_edge_x': [0, left, width, rw], 'inverse_edge_y': [0, top, height, rh],
                'anchors': anchors, 'background_supervised': any(negative_counts.values()), 'negative_cells': negative_counts,
                'projected_negative_cells': dict(negative_counts),
                'target_policy': 'DSV2_OBSERVED_CHANNELS_1' if observed else 'M1G1_POSITIVE_ONLY', 'temporal_qualified': False}
    return image, valid, geometry, Supervision(dense={key: DenseTarget(values[key], masks[key]) for key in values})


def _plate(annotation: dict, pixels: np.ndarray, *, observed: bool = False):
    if observed:
        _need(annotation.get('target_policy') == 'DSV2_OBSERVED_CHANNELS_1', 'Explicit observed target policy required')
    height, width = pixels.shape[:2]
    vehicle = annotation.get('vehicle_roi')
    _need(type(vehicle) is dict and _text(vehicle.get('id')) and vehicle.get('visibility') in {'full_visible', 'partial_visible'}, 'Explicit visible selected vehicle ROI required')
    roi = _bbox(vehicle.get('bbox'), (width, height))
    x1, y1, x2, y2 = roi
    cw, ch = x2 - x1, y2 - y1
    rw, rh, left, top = _fit(cw, ch, (192, 128))
    def edge(x, y):
        return Fraction(left) + Fraction(x - x1) * rw / cw, Fraction(top) + Fraction(y - y1) * rh / ch
    plates = annotation.get('plates')
    _need(type(plates) is list and len(plates) <= 384, 'Explicit plate list required')
    values, valid = torch.zeros((1, 10, 16, 24)), torch.zeros((1, 10, 16, 24), dtype=torch.bool)
    seen, ids, exclusions, anchors = set(), set(), [], []
    for plate in plates:
        _need(_text(plate.get('id')) and plate['id'] not in ids, 'Duplicate/missing plate ID')
        ids.add(plate['id'])
        bbox = _bbox(plate.get('bbox'), (width, height))
        _need(plate.get('bbox_extent') == 'complete_outer_plate' and _inside(bbox, roi), 'Plate complete bbox must be contained in selected ROI')
        _need(plate.get('parent_vehicle_id') == vehicle['id'] and plate.get('association_status') == 'confirmed', 'Plate parent must be explicit and confirmed')
        exclusions.append(bbox)
        cx, cy = edge(Fraction(bbox[0] + bbox[2], 2), Fraction(bbox[1] + bbox[3], 2))
        col, row = cx // 8, cy // 8
        _need((row, col) not in seen, 'Plate cell collision: whole sample HOLD')
        seen.add((row, col))
        values[0, 0, row, col], valid[0, 0, row, col] = 1, True
        corners = plate.get('corners')
        _need(plate.get('corner_status') in {'observed', 'unobserved'}, 'Explicit corner status required')
        if plate['corner_status'] == 'observed':
            _need(type(corners) is list and len(corners) == 4, 'Observed quad requires ordered TL/TR/BR/BL points')
            for index, p in enumerate(corners):
                _need(type(p) is list and len(p) == 2 and all(_integer(v) for v in p)
                      and bbox[0] <= p[0] <= bbox[2] and bbox[1] <= p[1] <= bbox[3], 'Observed corner outside plate bbox')
                px, py = edge(*p)
                values[0, 1 + index * 2, row, col] = _float32((px - (8 * col + 4)) / 8)
                values[0, 2 + index * 2, row, col] = _float32((py - (8 * row + 4)) / 8)
            _need(len({tuple(p) for p in corners}) == 4 and corners[0] == min(corners, key=lambda p: (p[1], p[0])), 'Quad must retain observed topmost-left start')
            for i in range(4):
                a, b, c = corners[i], corners[(i + 1) % 4], corners[(i + 2) % 4]
                _need((b[0] - a[0]) * (c[1] - b[1]) - (b[1] - a[1]) * (c[0] - b[0]) > 0, 'Quad must be distinct clockwise convex observations')
            valid[0, 1:9, row, col] = True
        else:
            _need(corners is None, 'Unobserved corners must be null; bbox is not a quad')
        if observed and 'readability' in plate:
            state = _observation(plate['readability'], {'readable', 'limited', 'unreadable', 'unknown'})
            if state != 'unknown':
                values[0, 9, row, col] = int(state == 'readable')
                valid[0, 9, row, col] = True
        anchors.append({'plate_id': plate['id'], 'row': row, 'col': col, 'corner_status': plate['corner_status']})
    ignores = annotation.get('ignore_regions')
    _need(type(ignores) is list, 'Explicit ignore-region list required')
    exclusions += [_bbox(box, (width, height)) for box in ignores]
    coverage = annotation.get('coverage')
    _need(type(coverage) is dict and coverage.get('scope') in {'partial', 'complete'}
          and coverage.get('negative_authorization') in {'none', 'reviewed_background'}, 'Explicit plate coverage required')
    negative_count = 0
    if coverage['negative_authorization'] == 'reviewed_background':
        _need(coverage['scope'] == 'complete' and coverage.get('review_outcome') == 'consistent', 'Unreviewed background cannot become negative')
        if observed:
            author = annotation.get('provenance', {}).get('operator_id')
            reviewer = coverage.get('reviewer_operator_id')
            _need(_text(author) and _text(reviewer) and author != reviewer
                  and _digest(coverage.get('review_record_sha256')) and _text(coverage.get('review_ref')),
                  'Plate background requires distinct fresh semantic reviewer binding')
        for row in range(16):
            for col in range(24):
                x, y = col * 8, row * 8
                if not (left <= x and x + 8 <= left + rw and top <= y and y + 8 <= top + rh):
                    continue
                footprint = (Fraction(x1) + Fraction((x - left) * cw, rw), Fraction(y1) + Fraction((y - top) * ch, rh),
                             Fraction(x1) + Fraction((x + 8 - left) * cw, rw), Fraction(y1) + Fraction((y + 8 - top) * ch, rh))
                if all(footprint[2] < b[0] or footprint[0] > b[2] or footprint[3] < b[1] or footprint[1] > b[3] for b in exclusions):
                    _need((row, col) not in seen, 'Background overlaps plate anchor')
                    valid[0, 0, row, col] = True
                    negative_count += 1
    crop = pixels[y1:y2, x1:x2]
    xs = ((2 * np.arange(rw, dtype=np.int64) + 1) * cw) // (2 * rw)
    ys = ((2 * np.arange(rh, dtype=np.int64) + 1) * ch) // (2 * rh)
    canvas = np.full((128, 192, 3), 128, dtype=np.uint8)
    canvas[top:top + rh, left:left + rw] = crop[ys[:, None], xs[None, :]]
    image = torch.from_numpy(np.ascontiguousarray(((canvas.astype(np.float32) - np.float32(128)) / np.float32(128)).transpose(2, 0, 1)))
    pixels_valid = torch.zeros((128, 192), dtype=torch.bool)
    pixels_valid[top:top + rh, left:left + rw] = True
    geometry = {'profile': 'P0_PLATE_V1', 'roi': list(roi), 'source_wh': [width, height],
                'resized_wh': [rw, rh], 'pad_left_top': [left, top], 'anchors': anchors,
                'inverse_edge_x': [x1, left, cw, rw], 'inverse_edge_y': [y1, top, ch, rh], 'negative_cells': negative_count,
                'projected_negative_cells': negative_count, 'background_supervised': negative_count > 0}
    return image, pixels_valid, geometry, Supervision(dense={'corners': DenseTarget(values, valid)})


@dataclass(frozen=True)
class AdapterSample:
    sample: DevelopmentSample
    valid_pixels: Tensor
    geometry: dict
    provenance: dict


def collate_samples(rows: list[AdapterSample]) -> tuple[Tensor, Supervision]:
    _need(bool(rows) and len({r.sample.graph_id for r in rows}) == 1, 'Nonempty single-graph batch required')
    _need(len({r.provenance['profile_id'] for r in rows}) == 1, 'Mixed preprocessing profiles are forbidden')
    images = torch.stack([row.sample.image_chw for row in rows])
    graph = rows[0].sample.graph_id
    if graph == 'helmet_roi96':
        targets = [row.sample.supervision.classes.get('logits', ClassTarget(torch.tensor([0]), torch.tensor([False]))) for row in rows]
        supervision = Supervision(classes={'logits': ClassTarget(torch.cat([t.indices for t in targets]), torch.cat([t.valid for t in targets]))})
    elif graph == 'ocr_line32x160':
        targets = [row.sample.supervision.ctc or CTCTarget((torch.empty(0, dtype=torch.long),), torch.tensor([False]), torch.tensor([40])) for row in rows]
        supervision = Supervision(ctc=CTCTarget(tuple(t.sequences[0] for t in targets), torch.cat([t.valid for t in targets]), torch.cat([t.input_lengths for t in targets])))
    else:
        heads = {'vehicle_head': (1, 8, 48, 80), 'rider_head': (1, 13, 96, 160)} if graph == 'perception_coarse' else {'corners': (1, 10, 16, 24)}
        dense = {}
        for head, shape in heads.items():
            targets = [row.sample.supervision.dense.get(head, DenseTarget(torch.zeros(shape), torch.zeros(shape, dtype=torch.bool))) for row in rows]
            dense[head] = DenseTarget(torch.cat([t.values for t in targets]), torch.cat([t.valid for t in targets]))
        supervision = Supervision(dense=dense)
    return images, supervision


class ScnnDataset:
    """Read a pinned release projection; membership is explicit, never discovered."""
    def __init__(self, project: str | Path, config_path: str, expected_config_sha256: str,
                 graph_id: str | None = None, split: str | None = None):
        self.project = Path(project).resolve()
        self.config_pin = {'path': config_path, 'sha256': expected_config_sha256}
        self.config = _strict_json(_read(self.project, self.config_pin, 1024 * 1024))
        c = self.config
        self.source_resolver = SourceResolver(self.project, c['sources']) if 'sources' in c else None
        _need(c.get('schema') == 'EITS_SCNN_DATASET_CONFIG_1' and c.get('training_authorized') is False, 'Dataset-only config required')
        _need(type(c.get('profiles')) is list and c['profiles'] and all(p in PROFILES for p in c['profiles']), 'Unknown or missing profiles')
        pre = _read(self.project, c['preprocessing'], 1024 * 1024)
        read_preprocess_contract(_path(self.project, c['preprocessing']['path']), hashlib.sha256(pre).hexdigest())
        graphs = _strict_json(_read(self.project, c['graphs'], 16 * 1024 * 1024))
        actual_shapes = {g['id']: tuple(g['input']['shape_chw']) for g in graphs['graphs']}
        _need(all(actual_shapes.get(PROFILES[p][0]) == PROFILES[p][1] for p in c['profiles']), 'Graph input shape differs from adapter')
        split_data = _strict_json(_read(self.project, c['splits'], 128 * 1024 * 1024))
        _need(split_data.get('schema') == 'EITS_SCNN_GROUP_SPLITS_1' and type(split_data.get('groups')) is dict, 'Explicit group split map required')
        self.groups = split_data['groups']
        _need(self.groups and all(_text(g) and role in ROLES for g, role in self.groups.items()), 'Unsupported group role')
        raw = _read(self.project, c['records'], 256 * 1024 * 1024)
        all_rows = [_strict_json(line) for line in raw.splitlines() if line.strip()]
        _need(bool(all_rows), 'Empty release projection')
        ids, media_groups, identities = set(), {}, []
        self._sequences = defaultdict(list)
        for row in all_rows:
            self._validate_row(row)
            _need(row['sample_id'] not in ids, 'Duplicate sample membership')
            ids.add(row['sample_id'])
            digest = row['image']['sha256']
            _need(digest not in media_groups or media_groups[digest] == row['group_id'], 'Exact-media duplicate crosses leakage groups')
            media_groups[digest] = row['group_id']
            identities.append(self._identity(row))
            if row['time'] is not None:
                self._sequences[row['time']['epoch']].append(row)
        validate_group_assignment(identities, self.groups, c['splits']['sha256'])
        self._validate_sequences()
        _need(graph_id is None or graph_id in {v[0] for v in PROFILES.values()}, 'Unknown graph filter')
        _need(split is None or split in ROLES, 'Unknown split filter')
        self.records = tuple(row for row in all_rows if (graph_id is None or row['graph_id'] == graph_id) and (split is None or row['split'] == split))
        _need(bool(self.records), 'Selected task/split has no admitted records')
        self.membership_sha256 = canonical_sha256([row['sample_id'] for row in self.records])

    def _validate_row(self, row):
        _need(type(row) is dict and row.get('schema') == 'EITS_SCNN_ADAPTER_RECORD_1', 'Invalid adapter record schema')
        _need(row.get('protected') is False and row.get('disposition') == 'admitted', 'Protected/held data cannot enter loader')
        _need(_text(row.get('sample_id')) and _text(row.get('group_id')) and row.get('split') in ROLES, 'Missing sample/group/split')
        profile = row.get('profile_id')
        _need(profile in self.config['profiles'] and PROFILES[profile][0] == row.get('graph_id'), 'Task/profile mismatch')
        image = row.get('image')
        _need(type(image) is dict and _digest(image.get('sha256')) and _integer(image.get('bytes'), 1, MAX_IMAGE_BYTES)
              and _integer(image.get('width'), 1, 8192) and _integer(image.get('height'), 1, 8192)
              and image['width'] * image['height'] <= MAX_PIXELS, 'Invalid media declaration')
        if 'source_id' in image:
            _need(self.source_resolver is not None, 'Source registry binding required')
            self.source_resolver.validate_reference(image)
        else:
            _need(type(image.get('path')) is str and image['path'].startswith(('data/raw/', 'data/curated/')), 'Admitted media must live in Next data tree')
            if self.source_resolver is not None:
                self.source_resolver.validate_legacy_reference(image)
        annotation = row.get('annotation')
        _need(type(annotation) is dict and annotation.get('status') in {'reviewed_partial', 'reviewed_complete', 'source_existing_provisional', 'unannotated'}
              and type(annotation.get('task_valid')) is bool, 'Explicit task validity and annotation status required')
        provenance = annotation.get('provenance')
        _need(type(provenance) is dict and provenance.get('method') in {'source_existing', 'agent_manual_through_UI', 'mechanical_projection'}
              and _text(provenance.get('source_ref')), 'Source/reviewer provenance required; generated labels forbidden')
        _need(annotation['status'] != 'unannotated' or annotation['task_valid'] is False, 'Unannotated data cannot be supervised')
        time = row.get('time')
        _need((row['graph_id'] == 'perception_coarse') == (time is not None), 'Only coarse uses explicit time context')
        if time is not None:
            _need(type(time) is dict and time.get('kind') in {'static_image', 'measured_pts', 'nominal_declared'} and _text(time.get('provenance')), 'Explicit source time provenance required')
            FrameContext(**{k: time[k] for k in ('epoch', 'frame_id', 'pts_ns', 'expected_frame_step', 'max_gap_ns', 'reset_reason')})
            if time['kind'] == 'static_image':
                _need(time['frame_id'] == 0 and time['pts_ns'] == 0 and time['reset_reason'] == 'static_image', 'Static-image context must be explicit cold sentinel')

    def _identity(self, row):
        return DevelopmentIdentity(row['sample_id'], row['group_id'], row['split'], row['image']['sha256'],
                                   canonical_sha256(row['annotation']), self.config['splits']['sha256'], row['annotation']['status'])

    def _validate_sequences(self):
        for epoch, rows in self._sequences.items():
            _need(len({r['group_id'] for r in rows}) == 1 and len({r['split'] for r in rows}) == 1, 'Sequence epoch crosses leakage groups/splits')
            _need(len({r['time']['kind'] for r in rows}) == 1, 'Sequence cannot mix nominal and measured clocks')
            rows.sort(key=lambda row: row['time']['frame_id'])
            previous = None
            for row in rows:
                time = row['time']
                if previous is None:
                    _need(time['reset_reason'] is not None, 'Sequence first frame requires explicit reset boundary')
                else:
                    _need(time['frame_id'] > previous['frame_id'] and time['pts_ns'] > previous['pts_ns'], 'Duplicate/nonmonotonic source time')
                    gap = time['frame_id'] != previous['frame_id'] + time['expected_frame_step']
                    gap |= time['max_gap_ns'] is not None and time['pts_ns'] - previous['pts_ns'] > time['max_gap_ns']
                    _need(not gap or time['reset_reason'] is not None, 'Source gap needs explicit reset boundary')
                previous = time

    def __len__(self):
        return len(self.records)

    def __getitem__(self, index: int) -> AdapterSample:
        row = self.records[index]
        self._validate_row(row)
        if self.source_resolver is not None:
            reader = (self.source_resolver.read_image if 'source_id' in row['image']
                      else self.source_resolver.read_legacy_image)
            raw = reader(row['image'], MAX_IMAGE_BYTES)
        else:
            raw = _read(self.project, row['image'])
        annotation, graph = row['annotation'], row['graph_id']
        active = annotation['task_valid']
        ocr_provenance = None
        if graph in {'helmet_roi96', 'ocr_line32x160'}:
            image, valid, geometry = _crop_p0(raw, row['image'], annotation, graph)
            if graph == 'helmet_roi96':
                _need(annotation.get('target_scope') == 'single_head_roi', 'Helmet target must identify one head ROI')
                parent = annotation.get('parent')
                _need(type(parent) is dict and parent.get('association_status') in {'confirmed', 'unknown'}, 'Helmet parent provenance required')
                if parent['association_status'] == 'confirmed':
                    _need(all(_text(parent.get(k)) for k in ('head_id', 'rider_id', 'vehicle_id')), 'Confirmed helmet association needs complete IDs')
                label = annotation.get('label')
                _need(not active or label in {'helmet', 'no_helmet', 'unverifiable'}, 'Missing/unknown helmet class')
                index = {'helmet': 0, 'no_helmet': 1, 'unverifiable': 2}.get(label, 0)
                supervision = Supervision(classes={'logits': ClassTarget(torch.tensor([index], dtype=torch.long), torch.tensor([active], dtype=torch.bool))})
            else:
                label = _ocr_target(annotation)
                _need(not active or (annotation.get('layout') == 'one_line' and _text(annotation.get('literal_text')) and _text(label)), 'OCR task needs explicit one-line literal and target text')
                row_info = annotation.get('row')
                if row_info is not None:
                    _need(type(row_info) is dict and row_info.get('parent_layout') == 'two_line' and row_info.get('row_count') == 2
                          and type(row_info.get('row_index')) is int and row_info['row_index'] in {0, 1}
                          and _text(row_info.get('provenance')) and annotation.get('crop_bbox') is not None, 'Two-line parent requires explicit row crop/order provenance')
                if active:
                    _need(all(c in OCR_ALPHABET for c in label), 'Unsupported OCR alphabet; no implicit normalization')
                    _need(len(label) + sum(a == b for a, b in zip(label, label[1:])) <= 40, 'CTC alignment impossible')
                sequence = torch.tensor([OCR_ALPHABET.index(c) for c in label] if active else [], dtype=torch.long)
                supervision = Supervision(ctc=CTCTarget((sequence,), torch.tensor([active]), torch.tensor([40], dtype=torch.long)))
                ocr_provenance = {'literal_text': annotation.get('literal_text'), 'target_text': label,
                                  'normalization': annotation.get('normalization')}
        else:
            pixels, decode = _decode(raw, row['image'])
            if graph == 'perception_coarse':
                image, valid, geometry, supervision = _coarse(annotation, pixels, observed=row['profile_id'] == 'DSV2_COARSE_OBSERVED_V1')
            else:
                image, valid, geometry, supervision = _plate(annotation, pixels, observed=row['profile_id'] == 'DSV2_PLATE_OBSERVED_V1')
            geometry['decode'] = decode
            if not active:
                supervision = Supervision(dense={k: DenseTarget(torch.zeros_like(t.values), torch.zeros_like(t.valid)) for k, t in supervision.dense.items()})
                geometry['background_supervised'] = False
                geometry['negative_cells'] = ({k: 0 for k in geometry['negative_cells']}
                                               if type(geometry['negative_cells']) is dict else 0)
            else:
                _need(any(bool(t.valid.any()) for t in supervision.dense.values()), 'task_valid true requires at least one observed target')
        if annotation['status'] == 'unannotated':
            supervision = Supervision()
        context = None if row['time'] is None else FrameContext(**{k: row['time'][k] for k in ('epoch', 'frame_id', 'pts_ns', 'expected_frame_step', 'max_gap_ns', 'reset_reason')})
        sample = DevelopmentSample(self._identity(row), graph, image, supervision, context)
        sample.validate(PROFILES[row['profile_id']][1])
        _need(image.device.type == 'cpu' and bool((image >= -1).all()) and bool((image <= 127 / 128).all()), 'Preprocess tensor range/device mismatch')
        return AdapterSample(sample, valid, geometry, {'sample_id': row['sample_id'], 'profile_id': row['profile_id'],
                    'annotation': annotation['provenance'], 'annotation_sha256': canonical_sha256(annotation),
                    'ocr': ocr_provenance,
                    'time': row['time'], 'source_image_sha256': row['image']['sha256'], 'independent_gold': False,
                    'training_authorized': False, 'temporal_qualified': False})

    def verify_metadata(self):
        if self.source_resolver is not None:
            self.source_resolver.verify_registry()
        _read(self.project, self.config_pin, 1024 * 1024)
        for key, cap in [('records', 256 * 1024 * 1024), ('splits', 128 * 1024 * 1024), ('graphs', 16 * 1024 * 1024), ('preprocessing', 1024 * 1024)]:
            _read(self.project, self.config[key], cap)

    def validate_all(self, batch_size: int = 8) -> dict:
        _need(_integer(batch_size, 1, 64), 'Batch size must be 1..64')
        self.verify_metadata()
        counts, masks, batches, pending = Counter(), Counter(), Counter(), defaultdict(list)
        def consume(key):
            images, supervision = collate_samples(pending[key])
            _need(images.dtype == torch.float32 and bool(torch.isfinite(images).all()), 'Invalid collated inputs')
            for name, target in supervision.dense.items():
                _need(target.values.dtype == torch.float32 and target.valid.dtype == torch.bool and target.values.shape == target.valid.shape
                      and bool(torch.isfinite(target.values).all()) and not bool(target.values[~target.valid].any()), 'Invalid dense/masked collate')
                masks[key[0] + '/' + name] += int(target.valid.sum())
            for name, target in supervision.classes.items():
                _need(target.indices.dtype == torch.long and target.valid.dtype == torch.bool, 'Invalid class collate')
                masks[key[0] + '/' + name] += int(target.valid.sum())
            if supervision.ctc is not None:
                masks[key[0] + '/ctc'] += int(supervision.ctc.valid.sum())
            batches[key[0]] += 1
            pending[key].clear()
        for index, row in enumerate(self.records):
            item = self[index]
            key = row['graph_id'], row['profile_id'], row['split']
            pending[key].append(item)
            counts[row['graph_id']] += 1
            if len(pending[key]) == batch_size:
                consume(key)
        for key in list(pending):
            if pending[key]:
                consume(key)
        self.verify_metadata()
        return {'schema': 'EITS_SCNN_LOADER_CHECK_1', 'scope': 'DATASET_CPU_LOADER_PREPROCESS_TARGETS_ONLY',
                'status': 'PASS', 'records': len(self), 'task_records': dict(counts), 'task_batches': dict(batches),
                'supervised_elements': dict(masks), 'membership_sha256': self.membership_sha256,
                'config_sha256': self.config_pin['sha256'], 'model_forwards': 0, 'optimizer_steps': 0,
                'training_authorized': False, 'dataset_ready_claim': False, 'independent_gold': False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--project', type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument('--config', required=True)
    parser.add_argument('--config-sha256', required=True)
    parser.add_argument('--graph')
    parser.add_argument('--split', choices=sorted(ROLES))
    parser.add_argument('--batch-size', type=int, default=8)
    args = parser.parse_args()
    dataset = ScnnDataset(args.project, args.config, args.config_sha256, args.graph, args.split)
    print(json.dumps(dataset.validate_all(args.batch_size), ensure_ascii=False, sort_keys=True, indent=2, allow_nan=False))


if __name__ == '__main__':
    main()
