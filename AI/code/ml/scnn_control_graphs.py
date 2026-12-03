"""PROPOSED, UNEXECUTED: bounded FP32 CNN-only descriptor and key projection.

This stdlib layer has no package/model/Torch imports or file discovery. The
lazy model factory at the bottom is a separate future runtime endpoint; the
caller must have ROOT's exact startup/source/runtime admission before calling
it. A descriptor, type, test result or flag never grants that permission.
No integer/QAT, analog-temporal, quality, physical or production qualification.
"""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
import json
import math
from typing import Any

BASE_SHA256 = 'b3113a956dcb88a5441b7122f4b63429345c5fd14f6d8f50adb12a4cafedcda7'
BASE_BYTES = 314578
CONTROL_ID = 'cnn_only_coarse_v1'
TASK_ID = 'perception_coarse'
SCHEMA = 'EITS_CNN_ONLY_DESCRIPTOR_1'
TRANSFORM = 'REMOVE_P4_TEMPORAL_BRANCH_DENSE_DIRECT_V1'
REMOVED = ('p4_current', 'p4_lif', 'p4_spike_proj', 'p4_temporal_fuse')
MAX_BYTES = 524288
MAX_NODES = 20000
MAX_DEPTH = 32
MAX_STRING = 4096
MAX_U64 = (1 << 64) - 1
MAX_DIM = 8192
BASE_GRAPH_IDS = frozenset(('perception_coarse', 'perception_shared_helmet_ablation',
    'helmet_roi96', 'plate_roi128x192', 'ocr_line32x160'))
PUBLIC = {'vehicle_head': [8, 48, 80], 'rider_head': [13, 96, 160]}


class ControlDescriptorHold(ValueError):
    """Constant ASCII codes only: no hostile-input echo or partial result."""
    def __init__(self, code: str):
        if type(code) is not str or not code.isascii() or len(code) > 256 or '\x00' in code:
            code = 'INTERNAL_REASON_BOUND'
        self.code = code
        super().__init__(code)


def _need(condition: bool, code: str) -> None:
    if not condition:
        raise ControlDescriptorHold(code)


def _text(value: Any) -> None:
    _need(type(value) is str and len(value) <= MAX_STRING and '\x00' not in value, 'JSON_TEXT')
    try:
        value.encode('utf-8', errors='strict')
    except UnicodeError:
        raise ControlDescriptorHold('JSON_UTF8') from None


def _json_guard(value: Any) -> None:
    # Iterate children without constructing an unbounded stack/list. Recursion
    # is checked before descending, includes keys, and has at most33 levels.
    count = 0
    active: set[int] = set()
    def visit(item: Any, depth: int) -> None:
        nonlocal count
        count += 1
        _need(count <= MAX_NODES and depth <= MAX_DEPTH, 'JSON_DEPTH_OR_NODES')
        kind = type(item)
        if kind is str:
            _text(item)
        elif kind is int:
            _need(abs(item).bit_length() <= 64, 'JSON_INTEGER_BITS')
        elif kind is float:
            _need(math.isfinite(item), 'JSON_NONFINITE')
        elif item is None or kind is bool:
            pass
        elif kind in (dict, list):
            identity = id(item)
            _need(identity not in active, 'JSON_CYCLE')
            active.add(identity)
            try:
                if kind is dict:
                    for key, child in item.items():
                        _need(type(key) is str, 'JSON_KEY_TYPE')
                        visit(key, depth + 1)
                        visit(child, depth + 1)
                else:
                    for child in item:
                        visit(child, depth + 1)
            finally:
                active.remove(identity)
        else:
            raise ControlDescriptorHold('JSON_TYPE')
    visit(value, 0)


def _parse_int(text: str) -> int:
    digits = text[1:] if text.startswith('-') else text
    _need(len(digits) <= 20, 'JSON_INTEGER_LEXEME')
    value = int(text)
    _need(abs(value).bit_length() <= 64, 'JSON_INTEGER_BITS')
    return value


def _parse_float(text: str) -> float:
    _need(len(text) <= 64, 'JSON_FLOAT_LEXEME')
    value = float(text)
    _need(math.isfinite(value), 'JSON_NONFINITE')
    return value


def _pairs(items):
    result = {}
    for key, value in items:
        _text(key)
        _need(key not in result, 'JSON_DUPLICATE_KEY')
        result[key] = value
    return result


def _bad_constant(_text_value):
    raise ControlDescriptorHold('JSON_NONFINITE')


def _decode(raw: bytes, maximum: int) -> Any:
    _need(type(raw) is bytes and 0 < len(raw) <= maximum, 'JSON_BYTE_CAP')
    try:
        text = raw.decode('utf-8', errors='strict')
        result = json.loads(text, object_pairs_hook=_pairs, parse_int=_parse_int,
                            parse_float=_parse_float, parse_constant=_bad_constant)
    except ControlDescriptorHold:
        raise
    except (UnicodeError, ValueError, RecursionError, OverflowError):
        raise ControlDescriptorHold('JSON_DECODE') from None
    _json_guard(result)
    return result


def _canonical(value: Any) -> bytes:
    _json_guard(value)
    try:
        pieces = []
        size = 0
        encoder = json.JSONEncoder(sort_keys=True, ensure_ascii=False, allow_nan=False,
                                   separators=(',', ':'))
        for part in encoder.iterencode(value):
            encoded = part.encode('utf-8', errors='strict')
            size += len(encoded)
            _need(size <= MAX_BYTES, 'DESCRIPTOR_BYTE_CAP')
            pieces.append(encoded)
        raw = b''.join(pieces)
    except ControlDescriptorHold:
        raise
    except (ValueError, UnicodeError, RecursionError, OverflowError):
        raise ControlDescriptorHold('JSON_CANONICAL') from None
    _need(len(raw) <= MAX_BYTES, 'DESCRIPTOR_BYTE_CAP')
    return raw


def _uint(value: Any, low: int = 0, high: int = MAX_U64) -> int:
    _need(type(value) is int and low <= value <= high, 'INTEGER_RANGE_TYPE')
    return value


def _shape(value: Any) -> list[int]:
    _need(type(value) is list and len(value) == 3, 'CHW_SHAPE')
    return [_uint(x, 1, MAX_DIM) for x in value]


def _base(raw: bytes, expected_sha256: str) -> dict:
    _need(type(expected_sha256) is str and expected_sha256 == BASE_SHA256, 'BASE_DECLARED_PIN')
    _need(type(raw) is bytes and len(raw) == BASE_BYTES, 'BASE_EXACT_BYTES')
    _need(hashlib.sha256(raw).hexdigest() == BASE_SHA256, 'BASE_BYTES_PIN')
    bundle = _decode(raw, BASE_BYTES)
    _need(type(bundle) is dict and bundle.get('revision') == 'R6-ANALYTIC-P2', 'BASE_REVISION')
    graphs = bundle.get('graphs')
    _need(type(graphs) is list and len(graphs) == 5 and all(type(g) is dict for g in graphs), 'BASE_GRAPH_SET')
    _need({g.get('id') for g in graphs} == BASE_GRAPH_IDS, 'BASE_GRAPH_IDS')
    selected = next(g for g in graphs if g['id'] == TASK_ID)
    layers = selected['layers']
    _need(type(layers) is list and len(layers) == 27, 'BASE_NODE_COUNT')
    _need([n['id'] for n in layers] == list(range(27)) and len({n['name'] for n in layers}) == 27, 'BASE_ORDER_NAMES')
    _need({o['id']: o['shape_chw'] for o in selected['outputs']} == PUBLIC, 'BASE_HEADS')
    return selected


def _parameter_metadata(base: dict) -> dict[str, dict]:
    result = {}
    for node in base['layers']:
        prefix = 'nodes.' + node['name'] + '.'
        if node['op'] in ('conv2d', 'conv2d_spike_accumulate'):
            ci = _shape(node['input_shape_chw'])[0]
            co = _shape(node['output_shape_chw'])[0]
            groups = _uint(node['groups'], 1, ci)
            kh, kw = node['kernel_hw']
            _need(ci % groups == 0 and node['bias'] is True, 'BASE_PARAMETER_GEOMETRY')
            result[prefix + 'conv.weight'] = {'shape': [co, ci // groups, kh, kw], 'dtype': 'float32', 'kind': 'parameter'}
            result[prefix + 'conv.bias'] = {'shape': [co], 'dtype': 'float32', 'kind': 'parameter'}
        elif node['op'] == 'recurrent_lif':
            _need(node['name'] == 'p4_lif', 'BASE_LIF_ID')
            result[prefix + 'threshold_unconstrained'] = {'shape': [64], 'dtype': 'float32', 'kind': 'parameter'}
            result[prefix + 'current_to_state'] = {'shape': [64], 'dtype': 'float32', 'kind': 'buffer'}
    _need(len(result) == 44 and sum(v['kind'] == 'parameter' for v in result.values()) == 43
          and sum(v['kind'] == 'buffer' for v in result.values()) == 1, 'BASE_FULL_METADATA_SET')
    return result


def _cost_lifetimes(graph: dict) -> dict:
    tensors = {}
    source = graph['input']
    def tensor(name, shape, bits, producer):
        _need(type(name) is str and name and name not in tensors, 'TENSOR_ID')
        _text(name)
        chw = _shape(shape)
        _need(type(bits) is int and bits in (8, 32), 'TENSOR_BITS')
        elements = _uint(chw[0] * chw[1] * chw[2], 1)
        tensors[name] = {'shape_chw': chw, 'bits': bits, 'producer': producer,
                         'consumers': [], 'bytes': _uint(elements * (bits // 8), 1)}
    _need(source['bits'] == 8 and source['signed'] is True and source['layout'] == 'CHW', 'INPUT_LAYOUT')
    tensor(source['id'], source['shape_chw'], source['bits'], -1)
    parameters = weights = biases = multiplies = 0
    elements_by_op = {}
    layers = graph['layers']
    _need(len(layers) == 23, 'CONTROL_NODE_COUNT')
    for ordinal, node in enumerate(layers):
        _need(type(node['id']) is int and node['id'] == ordinal, 'CONTROL_ORDINAL')
        ci, hi, wi = _shape(node['input_shape_chw'])
        co, ho, wo = _shape(node['output_shape_chw'])
        op = node['op']
        inputs = node['inputs']
        _need(type(inputs) is list and len(inputs) == (2 if op == 'add_requant_align' else 1), 'INPUT_ARITY')
        _need(all(type(n) is str and n in tensors and tensors[n]['shape_chw'] == [ci, hi, wi] for n in inputs), 'TOPOLOGY_SHAPE')
        for name in inputs:
            tensors[name]['consumers'].append(ordinal)
        if op == 'conv2d':
            kh, kw = node['kernel_hw']; sh, sw = node['stride_hw']; pt, pb, pl, pr = node['padding_tblr']
            _need(all(type(v) is int and v >= 0 for v in (pt, pb, pl, pr)), 'PADDING')
            _need(all(type(v) is int and 1 <= v <= MAX_DIM for v in (kh, kw, sh, sw)), 'KERNEL_STRIDE')
            groups = _uint(node['groups'], 1, ci)
            _need(groups == 1 or groups == ci == co, 'GROUPS')
            _need(ci % groups == 0 and (hi + pt + pb - kh) // sh + 1 == ho
                  and (wi + pl + pr - kw) // sw + 1 == wo, 'CONV_GEOMETRY')
            count = _uint(co * (ci // groups) * kh * kw, 1)
            work = _uint(count * ho * wo, 1)
            _need(node['bias'] is True and node['weights_count'] == count and node['bias_count'] == co
                  and node['useful_ops'] == work, 'CONV_COUNTS')
            weights = _uint(weights + count); biases = _uint(biases + co)
            parameters = _uint(parameters + count + co); multiplies = _uint(multiplies + work)
        elif op == 'add_requant_align':
            _need([ci, hi, wi] == [co, ho, wo] and node['output_bits'] == 8, 'ADD_GEOMETRY')
        elif op == 'nearest_upsample2x':
            _need([co, ho, wo] == [ci, hi * 2, wi * 2] and node['output_bits'] == 8, 'UPSAMPLE_GEOMETRY')
        else:
            raise ControlDescriptorHold('CONTROL_FORBIDDEN_OPERATOR')
        if op != 'conv2d':
            elements_by_op[op] = _uint(elements_by_op.get(op, 0) + co * ho * wo)
        tensor(node['output'], node['output_shape_chw'], node['output_bits'], ordinal)
    _need({o['id']: o['shape_chw'] for o in graph['outputs']} == PUBLIC, 'CONTROL_HEADS')
    for out in graph['outputs']:
        _need(out['id'] in tensors and tensors[out['id']]['shape_chw'] == out['shape_chw']
              and tensors[out['id']]['bits'] == out['bits'] == 32, 'PUBLIC_LAYOUT')
        tensors[out['id']]['consumers'].append(len(layers))
    writes = reads = peak = 0
    for value in tensors.values():
        _need(bool(value['consumers']), 'UNCONSUMED_TENSOR')
        value['last_consumer'] = max(value['consumers'])
        if value['producer'] >= 0:
            writes = _uint(writes + value['bytes'])
        reads = _uint(reads + value['bytes'] * sum(c < len(layers) for c in value['consumers']))
    for ordinal in range(len(layers)):
        live = _uint(sum(t['bytes'] for t in tensors.values() if 0 <= t['producer'] <= ordinal <= t['last_consumer']))
        peak = max(peak, live)
    _need((parameters, weights, biases, multiplies) == (52933, 51920, 1013, 189880320), 'CONTROL_MANUAL_COST')
    _need(elements_by_op == {'add_requant_align': 614400, 'nearest_upsample2x': 614400}, 'CONTROL_NONMAC_COUNTS')
    return {'node_count': 23, 'parameter_count': parameters, 'conv_weights': weights,
        'conv_biases': biases, 'FP32_conv_multiply_opportunities': multiplies,
        'spike_AC_opportunities': 0, 'LIF_elements': 0, 'persistent_state_bytes': 0,
        'non_MAC_elements_by_op': elements_by_op, 'tensor_lifetimes': tensors,
        'materialized_layer_write_bytes': writes, 'materialized_consumer_read_bytes': reads,
        'materialized_read_write_bytes': _uint(writes + reads),
        'peak_live_bytes_excluding_input_state_weights': peak,
        'boundary': 'LOGICAL_S8_RAW_S32_METADATA_ONLY_NOT_HOST_RAM_OR_NATIVE_SERVICE',
        'physical_qualified': False, 'quality_qualified': False, 'measured_latency': False}


@dataclass(frozen=True)
class CnnOnlyDescriptorV1:
    canonical_bytes: bytes
    descriptor_sha256: str


@dataclass(frozen=True)
class ParameterProjectionV1:
    canonical_bytes: bytes
    projection_sha256: str


def derive_cnn_only_descriptor(base_bundle_bytes: bytes, expected_base_sha256: str = BASE_SHA256) -> CnnOnlyDescriptorV1:
    base = _base(base_bundle_bytes, expected_base_sha256)
    full_metadata = _parameter_metadata(base)
    layers = base['layers']
    removed = [n for n in layers if n['name'] in REMOVED]
    _need([n['name'] for n in removed] == list(REMOVED), 'REMOVE_EXACT_SET')
    graph = {'id': CONTROL_ID, 'input': base['input'], 'outputs': base['outputs'], 'layers': [],
             'state_only': [], 'status': 'PROPOSED_FP32_CONTROL_NOT_PRODUCTION'}
    for node in layers:
        if node['name'] in REMOVED:
            continue
        node['id'] = len(graph['layers'])
        if node['name'] == 'p4_up':
            _need(node['inputs'] == ['p4_temporal_fuse'], 'REWRITE_BASE_EDGE')
            node['inputs'] = ['p4_dense_proj']
        graph['layers'].append(node)
    _need(sum(n['name'] == 'p4_up' for n in graph['layers']) == 1, 'REWRITE_NODE')
    retained = sorted(k for k in full_metadata if not any(k.startswith('nodes.' + name + '.') for name in REMOVED))
    removed_keys = sorted(set(full_metadata) - set(retained))
    _need(len(retained) == 38 and all(full_metadata[k]['kind'] == 'parameter' for k in retained), 'RETAINED_SET')
    value = {'schema': SCHEMA, 'control_id': CONTROL_ID, 'semantic_task_id': TASK_ID,
        'base_bundle_sha256': BASE_SHA256, 'transform_revision': TRANSFORM,
        'graph': graph, 'removed_nodes': list(REMOVED), 'full_base_parameter_metadata': full_metadata,
        'retained_parameter_keys': retained, 'removed_state_dict_keys': removed_keys,
        'cost': _cost_lifetimes(graph), 'numeric_scope': 'FP32_CONTROL_ONLY_INTEGER_QAT_UNQUALIFIED',
        'execution_enabled': False, 'runtime_admission': 'SEPARATE_ROOT_CALLER_REQUIRED',
        'physical_qualified': False, 'temporal_usefulness_qualified': False}
    encoded = _canonical(value)
    return CnnOnlyDescriptorV1(encoded, hashlib.sha256(encoded).hexdigest())


def validate_cnn_only_descriptor(base_bundle_bytes: bytes, descriptor: CnnOnlyDescriptorV1) -> dict:
    _need(type(descriptor) is CnnOnlyDescriptorV1, 'DESCRIPTOR_TYPE')
    _need(type(descriptor.canonical_bytes) is bytes and len(descriptor.canonical_bytes) <= MAX_BYTES, 'DESCRIPTOR_BOUND')
    _need(type(descriptor.descriptor_sha256) is str and len(descriptor.descriptor_sha256) == 64, 'DESCRIPTOR_SHA_TYPE')
    _decode(descriptor.canonical_bytes, MAX_BYTES)
    expected = derive_cnn_only_descriptor(base_bundle_bytes)
    _need(descriptor.canonical_bytes == expected.canonical_bytes
          and descriptor.descriptor_sha256 == expected.descriptor_sha256, 'DESCRIPTOR_EXACT_REDERIVATION')
    _need(descriptor.descriptor_sha256 != BASE_SHA256, 'EXECUTED_IDENTITY_DISTINCT')
    # New JSON tree on every return; caller edits never modify the sealed bytes.
    return _decode(expected.canonical_bytes, MAX_BYTES)


def derive_parameter_projection(base_bundle_bytes: bytes, descriptor: CnnOnlyDescriptorV1,
                                base_metadata: dict[str, dict]) -> ParameterProjectionV1:
    value = validate_cnn_only_descriptor(base_bundle_bytes, descriptor)
    _need(type(base_metadata) is dict and len(base_metadata) == 44, 'METADATA_FULL_KEY_COUNT')
    _json_guard(base_metadata)
    expected = value['full_base_parameter_metadata']
    _need(set(base_metadata) == set(expected), 'METADATA_FULL_KEY_SET')
    for key, item in base_metadata.items():
        _need(type(item) is dict and set(item) == {'shape', 'dtype', 'kind'}, 'METADATA_FIELDS')
        shape = item['shape']
        _need(type(shape) is list and len(shape) in (1, 4), 'METADATA_SHAPE')
        for dimension in shape:
            _uint(dimension, 1, MAX_DIM)
        _need(type(item['dtype']) is str and type(item['kind']) is str and item == expected[key], 'METADATA_SHAPE_DTYPE_KIND')
    body = {'schema': 'EITS_CNN_ONLY_PARAMETER_PROJECTION_1', 'base_bundle_sha256': BASE_SHA256,
        'descriptor_sha256': descriptor.descriptor_sha256, 'base_metadata': expected,
        'retained_parameter_keys': value['retained_parameter_keys'],
        'removed_state_dict_keys': value['removed_state_dict_keys'],
        'common_values_policy': 'EXACT_OWNED_CLONE_AFTER_RUNTIME_ADMISSION_NO_OPTIMIZER_ALIAS',
        'metadata_only': True, 'tensor_copy_performed': False}
    raw = _canonical(body)
    return ParameterProjectionV1(raw, hashlib.sha256(raw).hexdigest())


def validate_parameter_projection(base_bundle_bytes: bytes, descriptor: CnnOnlyDescriptorV1,
                                  projection: ParameterProjectionV1) -> dict:
    _need(type(projection) is ParameterProjectionV1, 'PROJECTION_TYPE')
    _need(type(projection.projection_sha256) is str and len(projection.projection_sha256) == 64, 'PROJECTION_SHA_TYPE')
    decoded = _decode(projection.canonical_bytes, MAX_BYTES)
    _need(type(decoded) is dict and type(decoded.get('base_metadata')) is dict, 'PROJECTION_FIELDS')
    expected = derive_parameter_projection(base_bundle_bytes, descriptor, decoded['base_metadata'])
    _need(projection.canonical_bytes == expected.canonical_bytes
          and projection.projection_sha256 == expected.projection_sha256, 'PROJECTION_EXACT_REDERIVATION')
    return _decode(expected.canonical_bytes, MAX_BYTES)


def build_cnn_only_control(base_model, base_bundle_bytes: bytes,
                           descriptor: CnnOnlyDescriptorV1,
                           projection: ParameterProjectionV1):
    """PROPOSED future caller only. This function grants no runtime permission.

    External preconditions: admitted exact module/interpreter closure, CPU FP32
    defaults, exclusive stable base-model owner and finite ROOT call/copy/raw
    budget. No Torch/model import occurs in the metadata paths above.
    """
    validated = validate_cnn_only_descriptor(base_bundle_bytes, descriptor)
    plan = validate_parameter_projection(base_bundle_bytes, descriptor, projection)
    # Lazy dependency; only the separately admitted future runtime calls here.
    from .model import GraphModel, build_validated_cnn_only_control
    _need(type(base_model) is GraphModel, 'BASE_MODEL_TYPE')
    return build_validated_cnn_only_control(base_model, base_bundle_bytes,
                                          descriptor, projection, validated, plan)
