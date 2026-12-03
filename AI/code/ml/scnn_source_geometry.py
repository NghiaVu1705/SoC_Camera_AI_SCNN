"""Exact sparse geometry preview of existing InaTRC source boxes, metadata only.

No media I/O, tensor, model or semantic admission. Potential channels are not
supervision masks: author, semantics, visibility and completeness remain unknown.
A structural failure or anchor collision holds the entire image, with no winner.
"""
from __future__ import annotations

from collections import Counter
from copy import deepcopy
from fractions import Fraction
import hashlib
import re

_DECIMAL = re.compile(r'[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?\Z')
_MAX_OBJECTS = 4096
_MAX_TEXT_BYTES = 2 * 1024**2
_MAX_RATIONAL_BITS = 4096


class SourceGeometryHold(ValueError):
    """Invalid structural metadata; caller must not salvage part of the image."""


def _need(condition, message):
    if not condition:
        raise SourceGeometryHold(message)


def _integer(value, low=0, high=(1 << 63) - 1):
    return type(value) is int and low <= value <= high


def _fraction(value):
    _need(type(value) is dict and set(value) == {'numerator', 'denominator'}, 'exact rational fields required')
    n, d = value['numerator'], value['denominator']
    _need(type(n) is int and type(d) is int and d > 0
          and n.bit_length() <= _MAX_RATIONAL_BITS and d.bit_length() <= _MAX_RATIONAL_BITS,
          'bounded integer numerator/positive denominator required')
    return Fraction(n, d)


def _rationals(value):
    _need(type(value) is list and len(value) == 4, 'four exact rational coordinates required')
    return tuple(_fraction(v) for v in value)


def _rational(value):
    return {'numerator': value.numerator, 'denominator': value.denominator}


def _fit(width, height):
    """Same 640x384 positive half-up fit recipe as the coarse adapter.

    Only the resize dimensions are integer-rounded. Source box coordinates are
    never rounded or clamped. Left/top padding uses integer floor centering.
    """
    if 640 * height <= 384 * width:
        rw, rh = 640, (2 * height * 640 + width) // (2 * width)
    else:
        rw, rh = (2 * width * 384 + height) // (2 * height), 384
    _need(rw > 0 and rh > 0, 'degenerate rounded resize geometry')
    return rw, rh, (640 - rw) // 2, (384 - rh) // 2


def _object_projection(obj, width, height, fit, raw_lines):
    _need(type(obj) is dict, 'source object dictionary required')
    _need(_integer(obj.get('line'), 1) and obj['line'] <= len(raw_lines), 'original source line index required')
    literal = obj.get('original_line')
    _need(type(literal) is str and literal == raw_lines[obj['line'] - 1], 'original literal source line mismatch')
    tokens = obj.get('lexical_tokens')
    _need(type(tokens) is list and tokens == literal.split() and len(tokens) == 5,
          'original lexical tokens mismatch')
    _need(re.fullmatch('[0-4]', tokens[0]) is not None
          and type(obj.get('source_class_id')) is int and obj['source_class_id'] == int(tokens[0]),
          'source tariff class mismatch')
    _need(type(obj.get('source_class')) is str and obj['source_class']
          and obj.get('candidate_class') == 'generic_vehicle', 'explicit source class/generic vehicle mapping required')
    _need(type(obj.get('truck_family_known')) is bool
          and obj['truck_family_known'] == (obj['source_class_id'] != 0), 'source truck-family declaration mismatch')
    _need(obj.get('status') == 'SOURCE_VEHICLE_BBOX_CANDIDATE'
          and obj.get('issues') == [], 'source object structurally held')
    _need(obj.get('units') == {'source': 'normalized', 'projection': 'native_image_pixels_exact_rational'},
          'source rational units mismatch')
    for token in tokens[1:]:
        _need(type(token) is str and len(token) <= 128 and _DECIMAL.fullmatch(token) is not None,
              'bounded source decimal literal required')
        _need('e' not in token.lower() or abs(int(token.lower().split('e')[1])) <= 128,
              'source decimal exponent bound')
    center = tuple(Fraction(v) for v in tokens[1:])
    _need(_rationals(obj.get('normalized_cx_cy_w_h')) == center, 'literal/normalized center-size mismatch')
    cx, cy, bw, bh = center
    edges = (cx - bw / 2, cy - bh / 2, cx + bw / 2, cy + bh / 2)
    _need(bw > 0 and bh > 0 and all(0 <= v <= 1 for v in (*center, *edges)),
          'strict source nonpositive/out-of-bounds geometry; no serialization tolerance clamp')
    _need(_rationals(obj.get('normalized_xyxy')) == edges, 'literal/normalized edges mismatch')
    box = tuple(v * scale for v, scale in zip(edges, (width, height, width, height)))
    _need(_rationals(obj.get('native_xyxy')) == box, 'normalized/native exact rational mismatch')
    # Unknown source declarations remain unknown. This API never accepts new
    # semantic fields as permission to promote a publisher box into supervision.
    _need(all(obj.get(k) == 'UNKNOWN' for k in ('visibility', 'parent', 'coverage')),
          'source semantic declaration differs from unknown importer contract')
    rw, rh, left, top = fit
    x1, y1, x2, y2 = box
    qx = Fraction(left) + (x1 + x2) * rw / (2 * width)
    qy = Fraction(top) + (y1 + y2) * rh / (2 * height)
    col, row = qx // 8, qy // 8
    _need(0 <= col < 80 and 0 <= row < 48, 'anchor outside coarse grid')
    channels = {0: Fraction(1), 2: (x2 - x1) * rw / (width * 8),
                3: (y2 - y1) * rh / (height * 8), 4: qx / 8 - col, 5: qy / 8 - row}
    if obj['truck_family_known']:
        channels[1] = Fraction(0)
    return {'source_object': deepcopy(obj), 'head': 'vehicle_head', 'row': row, 'col': col,
            'target_center_xy': [_rational(qx), _rational(qy)],
            'potential_source_bbox_channels': {str(k): _rational(channels[k]) for k in sorted(channels)},
            'unknown_vehicle_channels': [6, 7] if obj['truck_family_known'] else [1, 6, 7],
            'supervision_allowed': False, 'visibility': 'UNKNOWN', 'parent': 'UNKNOWN', 'coverage': 'UNKNOWN'}


def project_inatrc_candidate(candidate):
    """Return JSON-safe exact preview; preserve the complete caller candidate.

    Expected input is a record from scnn_inatrc_admission full003 candidates.
    Only geometry_status EXACT_SPARSE_PREVIEW permits use of potential channel
    values for further review. admission_status is always HOLD. HOLD_GEOMETRY
    has no proposals, including otherwise valid objects in that same image.
    No source path is opened. Input remains unmodified and output owns its copy.
    """
    _need(type(candidate) is dict, 'candidate dictionary required')
    result = {'schema': 'EITS_SCNN_SOURCE_GEOMETRY_PREVIEW_1',
              'source_candidate': deepcopy(candidate), 'sample_id': candidate.get('sample_id'),
              'geometry_status': 'HOLD_GEOMETRY', 'admission_status': 'HOLD_UNKNOWN_SOURCE_SEMANTICS',
              'training_authorized': False, 'independent_gold': False, 'semantic_labels_generated': False,
              'tensor_supervision_generated': False, 'background_supervised': False,
              'potential_proposals': [], 'issues': [], 'source_class_counts': {},
              'unknown': {'annotation_author': candidate.get('annotation_author', 'UNKNOWN'),
                          'annotation_creation_method': candidate.get('annotation_creation_method', 'UNKNOWN'),
                          'semantic_QA': 'UNKNOWN', 'visibility': 'UNKNOWN', 'parents': 'UNKNOWN',
                          'full_coverage': 'UNKNOWN', 'negative_background': 'UNKNOWN',
                          'ground_contact': 'UNKNOWN', 'plate_corners': 'UNKNOWN'}}
    try:
        objects = candidate.get('source_objects')
        _need(type(objects) is list, 'explicit source objects required')
        counts = Counter(str(o.get('source_class_id', 'INVALID')) if type(o) is dict else 'INVALID' for o in objects)
        result['source_class_counts'] = dict(counts)
        _need(len(objects) <= _MAX_OBJECTS, 'bounded explicit source objects required')
        _need(candidate.get('status') == 'SOURCE_EXISTING_CANDIDATE_ONLY' and candidate.get('issues') == [],
              'source candidate import HOLD propagates')
        record = candidate.get('source_record')
        _need(type(record) is dict and record.get('source') == 'inatrc_v1', 'InaTRC source record required')
        width, height = record.get('width'), record.get('height')
        _need(_integer(width, 1, 8192) and _integer(height, 1, 8192), 'bounded native image dimensions required')
        original = candidate.get('original_annotation')
        _need(type(original) is dict and original.get('format') == 'YOLO'
              and type(original.get('raw_text')) is str, 'original YOLO literal required')
        raw = original['raw_text'].encode('utf-8')
        _need(len(raw) <= _MAX_TEXT_BYTES and original.get('bytes') == len(raw)
              and original.get('sha256') == hashlib.sha256(raw).hexdigest(), 'original annotation digest/length mismatch')
        lines = original['raw_text'].splitlines()
        expected_lines = {i for i, line in enumerate(lines, 1) if line.strip()}
        _need(len(objects) == len(expected_lines), 'source object count differs from nonempty literal lines')
        fit = _fit(width, height)
        rw, rh, left, top = fit
        result['geometry'] = {'target_wh': [640, 384], 'source_wh': [width, height],
                              'resized_wh': [rw, rh], 'pad_left_top': [left, top], 'stride': 8,
                              'inverse_edge_x': [0, left, width, rw], 'inverse_edge_y': [0, top, height, rh],
                              'source_box_rounding': False, 'source_box_clamping': False}
        seen_lines, seen_cells, proposals = set(), {}, []
        for offset, obj in enumerate(objects):
            try:
                preview = _object_projection(obj, width, height, fit, lines)
                line = obj['line']
                _need(line not in seen_lines, 'duplicate source line membership')
                seen_lines.add(line)
                cell = preview['row'], preview['col']
                _need(cell not in seen_cells, 'vehicle anchor collision with source line ' + str(seen_cells.get(cell)))
                seen_cells[cell] = line
                proposals.append(preview)
            except (SourceGeometryHold, ValueError, TypeError, KeyError, OverflowError) as exc:
                result['issues'].append({'source_object_offset': offset, 'source_line': obj.get('line') if type(obj) is dict else None,
                                         'reason': str(exc)})
        if not result['issues']:
            _need(seen_lines == expected_lines, 'source line membership mismatch')
            result['potential_proposals'] = proposals
            result['geometry_status'] = 'EXACT_SPARSE_PREVIEW'
    except (SourceGeometryHold, ValueError, TypeError, KeyError, OverflowError) as exc:
        result['issues'].append({'source_object_offset': None, 'source_line': None, 'reason': str(exc)})
    return result
