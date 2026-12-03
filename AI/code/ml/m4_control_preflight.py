"""M4A topology/cadence/control checks bằng stdlib; numeric có gate riêng.

Không import software.ml hoặc Torch ở module scope. Graph tables được kiểm SHA
trước parse; các control thiếu implementation không được đổi tên thành available.
"""
from __future__ import annotations

import hashlib
import functools
import json
import math
from pathlib import Path
import time

GRAPH_SHA = 'b3113a956dcb88a5441b7122f4b63429345c5fd14f6d8f50adb12a4cafedcda7'
SOURCE_CONTRACT_SHA = '8da68b8e3e22b2814c48031e1871e5047e89dbd94eb4732f3844cd13b6d9453d'
MAIN_IDS = ('perception_coarse', 'helmet_roi96', 'plate_roi128x192', 'ocr_line32x160')
SOURCE_LEAVES = ('software/ml/m4_supervision_bridge.py', 'software/ml/m4_control_preflight.py',
                 'scripts/m4_model_preflight.py', 'tests/software/test_m4_supervision_bridge.py',
                 'tests/software/test_m4_control_preflight.py')
RELEASE_REL = 'reports/project_execution_20261013/control/m4a_numeric_release_001.json'
MANIFEST_REL = 'reports/project_execution_20261013/ml/m4a_preflight/repair_001/fixture_manifest.json'
REPAIR_REL = 'reports/project_execution_20261013/control/m4a_repair_contract_001.json'
REPAIR_SHA = '4549fea87c1d59d98173779c931b7813d83234712b4f2a451a7d04582a91f001'
CONTRACT_REL = 'reports/project_execution_20261013/control/m4a_source_contract_001.json'
OPS = {'conv2d', 'conv2d_spike_accumulate', 'recurrent_lif', 'add_requant_align',
       'nearest_upsample2x', 'mean_fixed_6x6', 'height_mean_fixed2'}


class ControlHold(ValueError):
    def __init__(self, code):
        self.code = code
        super().__init__(code)


def need(condition, code):
    if not condition:
        raise ControlHold(code)


def digest(raw):
    return hashlib.sha256(raw).hexdigest()


def canonical_sha(value):
    def bounded(item, depth=0, nodes=None):
        if nodes is None: nodes = [0]
        nodes[0] += 1
        need(depth <= 12 and nodes[0] <= 8192, 'JSON_BOUND')
        if type(item) is dict:
            need(len(item) <= 64, 'JSON_OBJECT_BOUND')
            for key,child in item.items():
                need(type(key) is str and len(key) <= 128 and '\x00' not in key, 'JSON_KEY_BOUND')
                try: raw = key.encode('utf-8',errors='strict')
                except UnicodeError: raise ControlHold('JSON_UTF8_KEY') from None
                need(len(raw) <= 128, 'JSON_KEY_BOUND'); bounded(child,depth+1,nodes)
        elif type(item) is list:
            need(len(item) <= 64, 'JSON_ARRAY_BOUND')
            for child in item: bounded(child,depth+1,nodes)
        elif type(item) is str:
            need(len(item) <= 256 and '\x00' not in item, 'JSON_STRING_BOUND')
            try: raw = item.encode('utf-8',errors='strict')
            except UnicodeError: raise ControlHold('JSON_UTF8_VALUE') from None
            need(len(raw) <= 256, 'JSON_STRING_BOUND')
        elif type(item) is int: need(item.bit_length() <= 64, 'JSON_INTEGER_BITS')
        else: need(item is None or type(item) is bool or type(item) is float and math.isfinite(item), 'JSON_VALUE')
    bounded(value)
    return digest(json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(',', ':'), allow_nan=False).encode())


def is_sha(value):
    return type(value) is str and len(value) == 64 and all(c in '0123456789abcdef' for c in value)


def shape(value):
    need(type(value) is list and len(value) == 3 and all(type(v) is int and 1 <= v <= 640 for v in value), 'GRAPH_SHAPE')
    return value


def bounded_metadata(function):
    @functools.wraps(function)
    def bounded(*args, **kwargs):
        try:
            return function(*args, **kwargs)
        except ControlHold:
            raise
        except (TypeError, ValueError, KeyError, AttributeError, IndexError, OverflowError, RecursionError) as error:
            raise ControlHold('MALFORMED_BOUNDED_METADATA') from error
    return bounded


@bounded_metadata
def inspect_graph(graph):
    """Inspect finite metadata; caller independently binds raw bundle SHA."""
    need(type(graph) is dict and graph.get('id') in MAIN_IDS, 'MAIN_FOUR_GRAPHS_ONLY')
    nodes = graph.get('layers')
    need(type(nodes) is list and 1 <= len(nodes) <= 64, 'GRAPH_NODE_BOUND')
    known = {graph['input']['id']: shape(graph['input']['shape_chw'])}
    successors, names, lifs, weights, biases, useful, thresholds = {}, set(), [], 0, 0, 0, 0
    derived_nodes = []
    for node in nodes:
        need(type(node) is dict and node['op'] in OPS and node['name'] not in names, 'GRAPH_OP_DUPLICATE')
        names.add(node['name'])
        inputs = node['inputs']
        need(type(inputs) is list and len(inputs) in (1, 2) and all(type(s) is str and s in known for s in inputs), 'GRAPH_NON_TOPOLOGICAL')
        inp, out = shape(node['input_shape_chw']), shape(node['output_shape_chw'])
        need(known[inputs[0]] == inp and node['output'] not in known, 'GRAPH_BINDING_SHAPE')
        for source in inputs: successors.setdefault(source, []).append(node['output'])
        op = node['op']
        node_weights = node_biases = node_ops = 0
        if op in ('conv2d', 'conv2d_spike_accumulate'):
            ci, hi, wi = inp; co, ho, wo = out
            kh, kw = node['kernel_hw']; sh, sw = node['stride_hw']; pt, pb, pl, pr = node['padding_tblr']
            group = node['groups']
            need(all(type(v) is int and v > 0 for v in (kh, kw, sh, sw, group)) and all(type(v) is int and v >= 0 for v in (pt, pb, pl, pr)), 'CONV_INTEGRAL_GEOMETRY')
            need(group == 1 or group == ci == co, 'CONV_FROZEN_GROUPS')
            need((ho, wo) == ((hi+pt+pb-kh)//sh+1, (wi+pl+pr-kw)//sw+1), 'CONV_OUTPUT_GEOMETRY')
            node_weights = co*(ci//group)*kh*kw
            node_biases = co if node['bias'] else 0
            node_ops = co*ho*wo*(ci//group)*kh*kw
            need((node_weights, node_biases, node_ops) == (node['weights_count'], node['bias_count'], node['useful_ops']), 'CONV_COST_TABLE_MISMATCH')
        elif op == 'recurrent_lif':
            need(inp == out == [64, 24, 40] and len(inputs) == 1 and node['state']['shape_chw'] == out
                 and node['state']['bits'] == 16 and node['state']['bytes'] == math.prod(out)*2, 'P4_STATE_GEOMETRY')
            lifs.append(node['output']); thresholds += out[0]
        elif op == 'add_requant_align':
            need(len(inputs) == 2 and all(known[s] == inp for s in inputs) and out == inp, 'ADD_INPUT_GEOMETRY')
        elif op == 'nearest_upsample2x':
            need(len(inputs) == 1 and out == [inp[0], inp[1]*2, inp[2]*2], 'UPSAMPLE_GEOMETRY')
        elif op == 'mean_fixed_6x6':
            need(inp[1:] == [6, 6] and out == [inp[0], 1, 1], 'FIXEDMEAN36_GEOMETRY')
        else:
            need(inp[1] == 2 and out == [inp[0], 1, inp[2]], 'FIXEDMEAN2_GEOMETRY')
        known[node['output']] = out
        weights += node_weights; biases += node_biases; useful += node_ops
        derived_nodes.append({'id': node['name'], 'op': op, 'inputs': inputs, 'output': node['output'],
                              'weights': node_weights, 'biases': node_biases, 'useful_multiply_ops': node_ops})
    outputs = graph['outputs']
    need(type(outputs) is list and 1 <= len(outputs) <= 2, 'OUTPUT_BOUND')
    for output in outputs: need(known.get(output['id']) == output['shape_chw'], 'PUBLIC_HEAD_GEOMETRY')
    paths = {}
    for lif in lifs:
        for output in outputs:
            queue = [[lif]]
            visited = {lif}
            while queue:
                route = queue.pop(0)
                if route[-1] == output['id']:
                    paths[output['id']] = route; break
                for destination in successors.get(route[-1], []):
                    if destination not in visited:
                        visited.add(destination); queue.append(route+[destination])
            need(output['id'] in paths, 'P4_MISSING_PUBLIC_HEAD_PATH')
    need(len(lifs) == (1 if graph['id'] == 'perception_coarse' else 0), 'ONLY_ONE_P4_MAIN_STATE')
    if lifs:
        need(all('p4_spike_proj' in p and 'p4_temporal_fuse' in p for p in paths.values()), 'P4_PROJECTION_FUSE_PATH')
    return {'graph_id': graph['id'], 'nodes': derived_nodes, 'node_count': len(nodes),
            'input_chw': graph['input']['shape_chw'], 'outputs': {o['id']: o['shape_chw'] for o in outputs},
            'weights': weights, 'biases': biases, 'learned_thresholds': thresholds,
            'parameter_count': weights+biases+thresholds, 'useful_multiply_ops': useful,
            'has_state': bool(lifs), 'P4_to_public_head_paths': paths,
            'logical_state_INT16_bytes': math.prod([64, 24, 40])*2 if lifs else 0,
            'host_state_FP32_bytes': math.prod([64, 24, 40])*4 if lifs else 0,
            'cost_scope': 'DERIVED_LOGICAL_METADATA_NOT_PHYSICAL_SERVICE_OR_PACKAGE_RAM'}


@bounded_metadata
def derive_graph_metadata(raw):
    need(type(raw) is bytes and len(raw) <= 350000 and digest(raw) == GRAPH_SHA, 'FROZEN_GRAPH_BYTES_PIN')
    bundle = json.loads(raw)
    need(bundle['revision'] == 'R6-ANALYTIC-P2' and len(bundle['graphs']) == 5, 'GRAPH_BUNDLE_REVISION')
    tables = {g['id']: g for g in bundle['graphs'] if g['id'] in MAIN_IDS}
    need(set(tables) == set(MAIN_IDS), 'MAIN_GRAPH_ID_SET')
    summaries = {gid: inspect_graph(tables[gid]) for gid in MAIN_IDS}
    count = sum(g['node_count'] for g in summaries.values())
    need(count <= 64, 'MAIN_GRAPH_TOTAL_NODE_BOUND')
    state_bytes = summaries['perception_coarse']['logical_state_INT16_bytes']
    return {'scope': 'SYNTHETIC_METADATA_ONLY', 'graph_sha256': GRAPH_SHA, 'graphs': summaries,
            'graph_count': len(summaries), 'total_nodes': count,
            'total_parameter_count': sum(g['parameter_count'] for g in summaries.values()),
            'P4_logical_read_write_bytes_per_frame': state_bytes*2,
            'P4_logical_read_write_bytes_per_second_at_declared30': state_bytes*2*30,
            'DDR_measured': False, 'physical_qualified': False, 'quality_qualified': False}


@bounded_metadata
def validate_sequence(frames):
    need(type(frames) is list and 1 <= len(frames) <= 8, 'SEQUENCE_FRAME_BOUND')
    required = {'identity', 'graph_sha256', 'profile_sha256', 'schema_sha256', 'source_sha256',
                'fixture_input_sha256', 'time_kind', 'pts_ns', 'rate_policy_sha256',
                'expected_frame_step', 'max_gap_ns', 'reset_reason'}
    identity_fields = {'source_id', 'record_id', 'group_id', 'split', 'frame_id', 'epoch_id'}
    first, previous, seen_ids, actions = None, None, set(), []
    for frame in frames:
        need(type(frame) is dict and set(frame) == required, 'SEQUENCE_CLOSED_FIELDS')
        ident = frame['identity']
        need(type(ident) is dict and set(ident) == identity_fields and all(type(ident[k]) is str and 0 < len(ident[k]) <= 128 for k in ('source_id','record_id','group_id','epoch_id')), 'SEQUENCE_IDENTITY')
        need(type(ident['frame_id']) is int and 0 <= ident['frame_id'] < 2**63 and ident['split'] in ('train','dev','test'), 'SEQUENCE_FRAME_SPLIT')
        need(all(is_sha(frame[k]) for k in ('graph_sha256','profile_sha256','schema_sha256','source_sha256','fixture_input_sha256','rate_policy_sha256')) and frame['graph_sha256'] == GRAPH_SHA, 'SEQUENCE_PINS')
        need(frame['time_kind'] in ('synthetic_clock','measured_pts','nominal_declared','static_image'), 'SEQUENCE_TIME_KIND')
        need(frame['time_kind'] != 'static_image', 'STATIC_CANNOT_BECOME_REAL_TEMPORAL')
        need(type(frame['pts_ns']) is int and 0 <= frame['pts_ns'] < 2**63 and type(frame['expected_frame_step']) is int and frame['expected_frame_step'] >= 1
             and type(frame['max_gap_ns']) is int and frame['max_gap_ns'] > 0, 'SEQUENCE_INTEGER_TIMING')
        need(frame['reset_reason'] is None or type(frame['reset_reason']) is str and 0 < len(frame['reset_reason']) <= 128, 'SEQUENCE_RESET_REASON')
        key = tuple(ident[k] for k in ('source_id','group_id','split','epoch_id')) + tuple(frame[k] for k in ('graph_sha256','profile_sha256','schema_sha256','source_sha256','rate_policy_sha256','time_kind','expected_frame_step','max_gap_ns'))
        if first is None: first = key
        need(key == first, 'SEQUENCE_GROUP_SOURCE_EPOCH_PROFILE_GRAPH_RATE_BOUNDARY')
        need(ident['record_id'] not in seen_ids, 'SEQUENCE_REPEATED_RECORD_NO_PADDING')
        seen_ids.add(ident['record_id'])
        if previous:
            need(ident['frame_id'] > previous['identity']['frame_id'] and frame['pts_ns'] > previous['pts_ns'], 'SEQUENCE_REORDER_OR_PTS_DISCONTINUITY')
            gap = ident['frame_id'] != previous['identity']['frame_id']+frame['expected_frame_step'] or frame['pts_ns']-previous['pts_ns'] > frame['max_gap_ns']
            need(not gap or frame['reset_reason'] is not None, 'SEQUENCE_GAP_EXPLICIT_RESET_REQUIRED')
        actions.append({'record_id': ident['record_id'], 'frame_id': ident['frame_id'], 'reset': frame['reset_reason'] or ('cold_start' if previous is None else None), 'timesteps': 1})
        previous = frame
    nominal = frames[0]['time_kind'] == 'nominal_declared'
    return {'scope': 'SYNTHETIC_ONLY' if frames[0]['time_kind'] == 'synthetic_clock' else 'DECLARED_METADATA_UNQUALIFIED',
            'status': 'NOMINAL_ONLY_NO_MEASURED_30FPS_REFERENCE' if nominal else 'SEQUENCE_METADATA_VALID',
            'actions': actions, 'frames_accounted': len(frames), 'real_temporal_quality': False,
            'measured_30fps_qualified': False, 'semantic_targets_inferred': False, 'input_fingerprint': canonical_sha(frames)}


@bounded_metadata
def control_availability(metadata, declaration):
    fields = {'control_name','graph_id','input_kind','cadence_kind','unit_contract_sha256','physical_reference_sha256','temporal_reference_sha256'}
    need(type(declaration) is dict and set(declaration) == fields and declaration['graph_id'] in metadata['graphs'], 'CONTROL_DECLARATION_FIELDS')
    need(declaration['input_kind'] in ('invented_sequence','static_image','native_measured') and declaration['cadence_kind'] in ('synthetic','nominal10','measured30'), 'CONTROL_INPUT_CADENCE')
    for key in ('unit_contract_sha256','physical_reference_sha256','temporal_reference_sha256'):
        need(declaration[key] is None or is_sha(declaration[key]), 'CONTROL_REFERENCE_PIN')
    name = declaration['control_name']
    need(name in ('hybrid','zero_spike','cnn_only','nonspiking_temporal'), 'CONTROL_UNKNOWN_NAME')
    summary = metadata['graphs'][declaration['graph_id']]
    holds = [key.upper()+'_MISSING' for key in ('unit_contract_sha256','physical_reference_sha256','temporal_reference_sha256') if declaration[key] is None]
    if summary['has_state'] and declaration['input_kind'] == 'static_image': holds.append('STATIC_INPUT_NOT_TEMPORAL_REFERENCE')
    if declaration['cadence_kind'] != 'measured30': holds.append('CADENCE_NOT_MEASURED_30FPS')
    disabled = name in ('cnn_only','nonspiking_temporal')
    if name == 'zero_spike' and not summary['has_state']: raise ControlHold('ROI_CANNOT_ACCEPT_ZERO_SPIKE')
    return {'control_name': name, 'status': 'DISABLED_UNIMPLEMENTED' if disabled else 'PUBLIC_API_AVAILABLE_NUMERIC_RELEASE_REQUIRED',
            'implemented': not disabled, 'graph_id': declaration['graph_id'], 'graph_sha256': metadata['graph_sha256'],
            'has_state': summary['has_state'], 'zero_spike_is_CNN_only': False,
            'execution_enabled_now': False, 'qualification_holds': holds,
            'parameter_count': None if disabled else summary['parameter_count'],
            'useful_multiply_ops': None if disabled else summary['useful_multiply_ops'],
            'logical_state_bytes': None if disabled else summary['logical_state_INT16_bytes'],
            'missing_implementation': 'SEPARATE_DESCRIPTOR_SOURCE_COST_REQUIRED' if disabled else None,
            'physical_qualified': False, 'temporal_usefulness_qualified': False}


@bounded_metadata
def check_dispatch(graph_id, input_spec, supervised_objectives, *, state_contract=None):
    need(graph_id in MAIN_IDS and type(supervised_objectives) is int and supervised_objectives >= 0, 'DISPATCH_GRAPH_OBJECTIVES')
    expected = {'perception_coarse':[1,3,384,640], 'helmet_roi96':[1,3,96,96], 'plate_roi128x192':[1,3,128,192], 'ocr_line32x160':[1,1,32,160]}[graph_id]
    need(type(input_spec) is dict and set(input_spec) == {'shape','dtype','origin'} and input_spec['shape'] == expected and input_spec['dtype'] == 'float32' and input_spec['origin'] == 'INVENTED_NUMERIC_RECIPE', 'DISPATCH_SHAPE_DTYPE_ORIGIN')
    need(state_contract is None or is_sha(state_contract), 'STATE_CONTRACT_PIN')
    available = supervised_objectives > 0 or graph_id == 'perception_coarse' and state_contract is not None
    return {'forward_planned': available, 'optimizer': False,
            'reason': 'FUTURE_RELEASED_SYNTHETIC_ONLY' if available else 'ENTIRELY_UNSUPERVISED_STATIC_ROI_SKIP',
            'semantic_targets_inferred': False}


NUMERIC_RECIPE = {
    'schema': 'EITS_M4_INVENTED_NUMERIC_RECIPE_1', 'scope': 'SYNTHETIC_ONLY', 'seed': 20261013,
    'coarse_frames': 4, 'frame_formula': 'linear_ramp_minus_half_plus_frame_index_div64',
    'contexts': [
        {'epoch':'invented_g1_e1','frame_id':0,'pts_ns':0,'reset_reason':'cold_start'},
        {'epoch':'invented_g1_e1','frame_id':1,'pts_ns':33333333,'reset_reason':None},
        {'epoch':'invented_g1_e1','frame_id':3,'pts_ns':100000000,'reset_reason':'missing_frame_gap'},
        {'epoch':'invented_g2_e2','frame_id':0,'pts_ns':0,'reset_reason':'group_and_epoch_changed'},
    ],
    'cell_currents': [1.5, 1.5, 0.0], 'cell_spikes': [0.0, 1.0, 0.0],
    'cell_membrane': [1.5, 0.8125, 0.7109375], 'memoryless_relu': [1.5, 1.5, 0.0],
    'leaky_no_reset': [1.5, 2.8125, 2.4609375], 'surrogate_margins': [-0.5, 0.0, 0.5],
    'surrogate_gradient_rationals': [[4,49],[1,1],[4,49]],
    'ROI_graphs_once': ['helmet_roi96','plate_roi128x192','ocr_line32x160'],
    'ROI_supervision': 'EXPLICIT_ALL_FALSE_MASKS_LOSS_AND_GRADIENT_ZERO',
    'amplification_or_retry': False,
}


@bounded_metadata
def validate_approved_manifest(root, manifest):
    root = Path(root).resolve()
    need(root == Path('/Users/m1/Documents/EyeInTheSky_Next') and digest((root / REPAIR_REL).read_bytes()) == REPAIR_SHA, 'REPAIR_ROOT_CONTRACT_PIN')
    need(type(manifest) is dict and manifest.get('schema') == 'EITS_M4_REPAIR_FIXTURE_MANIFEST_2'
         and manifest.get('approved_repair_contract_sha256') == REPAIR_SHA
         and manifest.get('approved_manifest_rel') == MANIFEST_REL and manifest.get('frozen_before_first_test') is True, 'APPROVED_REPAIR_MANIFEST_IDENTITY')
    need(set(manifest['source_pins']) == set(SOURCE_LEAVES), 'REPAIR_FIVE_SOURCE_SET')
    for path,pin in manifest['source_pins'].items():
        raw = (root / path).read_bytes()
        need(pin == {'sha256':digest(raw),'bytes':len(raw)}, 'REPAIR_SOURCE_PIN_MISMATCH')
    for path,pin in manifest['artifact_pins'].items():
        need(type(path) is str and path.startswith('reports/project_execution_20261013/ml/m4a_preflight/repair_001/')
             and not Path(path).is_absolute() and '..' not in Path(path).parts, 'REPAIR_APPROVED_ARTIFACT_PATH')
        raw = (root / path).read_bytes()
        need(pin == {'sha256':digest(raw),'bytes':len(raw)}, 'REPAIR_ARTIFACT_PIN_MISMATCH')
    return {'status':'APPROVED_FIXED_REPAIR_MANIFEST_BOUND','manifest_rel':MANIFEST_REL,'source_pins':manifest['source_pins'],'Torch_imports':0}


@bounded_metadata
def guard_numeric_release(root, argv):
    """Fixed root-owned release; return HOLD before any Torch import when absent."""
    root = Path(root).resolve()
    need(root == Path('/Users/m1/Documents/EyeInTheSky_Next'), 'WORKSPACE_IDENTITY')
    validate_approved_manifest(root,json.loads((root / MANIFEST_REL).read_text()))
    release_path = root / RELEASE_REL
    empty = {'graph_forward_attempts':0, 'cell_only_LIF_calls':0, 'total_LIF_calls':0,
             'autograd_calls':0, 'optimizer_updates':0, 'Torch_imports':0}
    if not release_path.exists():
        return {'authorized':False, 'status':'NUMERIC_HOLD_ROOT_RELEASE_ABSENT', 'counters':empty,
                'release_path':RELEASE_REL, 'Torch_imported_by_entry':False}
    raw = release_path.read_bytes()
    need(len(raw) <= 65536, 'NUMERIC_RELEASE_BOUND')
    release = json.loads(raw)
    fields = {'schema','status','source_contract_sha256','fixture_manifest_sha256','source_pins',
              'fixture_pins','caps','argv','seed','graph_sha256','output_rel'}
    need(type(release) is dict and set(release) == fields and release['schema'] == 'eits.m4a.numeric_release.v1'
         and release['status'] == 'ROOT_RELEASED_EXACT_SYNTHETIC_NUMERIC', 'NUMERIC_ROOT_RELEASE_FIELDS')
    contract_raw = (root / CONTRACT_REL).read_bytes()
    need(digest(contract_raw) == SOURCE_CONTRACT_SHA == release['source_contract_sha256'], 'NUMERIC_SOURCE_CONTRACT_PIN')
    contract = json.loads(contract_raw)
    need(release['caps'] == contract['prospective_numeric_caps_NOT_RELEASED'], 'NUMERIC_CAPS_EXACT')
    need(release['argv'] == list(argv) and release['seed'] == NUMERIC_RECIPE['seed'] and release['graph_sha256'] == GRAPH_SHA, 'NUMERIC_ARGV_SEED_GRAPH')
    need(release['output_rel'] == 'reports/project_execution_20261013/ml/m4a_preflight/numeric_001', 'NUMERIC_OUTPUT_NAMESPACE')
    need(set(release['source_pins']) == set(SOURCE_LEAVES), 'NUMERIC_FIVE_SOURCE_PINS')
    for path, pin in release['source_pins'].items():
        content = (root / path).read_bytes()
        need(type(pin) is dict and pin == {'sha256':digest(content),'bytes':len(content)}, 'NUMERIC_SOURCE_PIN_MISMATCH')
    manifest_raw = (root / MANIFEST_REL).read_bytes()
    need(digest(manifest_raw) == release['fixture_manifest_sha256'], 'NUMERIC_FIXTURE_MANIFEST_PIN')
    manifest = json.loads(manifest_raw)
    need(release['fixture_pins'] == manifest['artifact_pins'], 'NUMERIC_FIXTURE_SET_PIN')
    for path, pin in release['fixture_pins'].items():
        need(type(path) is str and path.startswith('reports/project_execution_20261013/ml/m4a_preflight/')
             and path.startswith('reports/project_execution_20261013/ml/m4a_preflight/repair_001/')
             and '..' not in Path(path).parts and not Path(path).is_absolute(), 'NUMERIC_FIXTURE_PATH')
        content = (root / path).read_bytes()
        need(pin == {'sha256':digest(content),'bytes':len(content)}, 'NUMERIC_FIXTURE_PIN_MISMATCH')
    for path, pin in contract['immutable_dependency_pins'].items():
        content = (root / path).read_bytes()
        need(pin == {'sha256':digest(content),'bytes':len(content)}, 'NUMERIC_DEPENDENCY_CHANGED')
    recipe = json.loads((root / 'reports/project_execution_20261013/ml/m4a_preflight/repair_001/numeric_recipe.json').read_text())
    need(recipe == NUMERIC_RECIPE, 'NUMERIC_FINITE_RECIPE_CHANGED')
    derive_graph_metadata((root / 'configs/research_graphs.json').read_bytes())
    return {'authorized':True, 'status':'EXACT_ROOT_RELEASE_VALIDATED', 'counters':empty,
            'release_sha256':digest(raw), 'release':release, 'Torch_imported_by_entry':False}


def numeric_preflight(root, argv, *, entry_started=None):
    """Prospective finite run only; absent release dispatches zero numerical work.

    Entry is single use through exclusive token. Full wrapper wall deadline still
    belongs to coordinator; this code checks it at every finite stage/call.
    """
    started = time.monotonic() if entry_started is None else entry_started
    gate = guard_numeric_release(root, argv)
    if not gate['authorized']:
        return gate
    root = Path(root)
    out = root / gate['release']['output_rel']
    out.mkdir(exist_ok=False)
    (out / 'entry_token.json').write_text(json.dumps({'release_sha256':gate['release_sha256'],'argv':list(argv),'retries_allowed':False}))
    # Only this released branch may initialize the existing ML package/Torch.
    import copy
    import torch
    import importlib.util
    import sys
    import types
    package_name = '_eits_m4_released_numeric_api'
    package = types.ModuleType(package_name)
    package.__path__ = [str(root / 'software/ml')]
    sys.modules[package_name] = package
    loaded = {}
    for leaf in ('graphs','model','losses'):
        name = package_name+'.'+leaf
        spec = importlib.util.spec_from_file_location(name,root / ('software/ml/'+leaf+'.py'))
        module = importlib.util.module_from_spec(spec)
        sys.modules[name] = module
        spec.loader.exec_module(module)
        loaded[leaf] = module
    GraphModel, LearnedP4LIF, FrameContext = (getattr(loaded['model'], name) for name in ('GraphModel','LearnedP4LIF','FrameContext'))
    PartialTaskLoss, Supervision, DenseTarget, ClassTarget, CTCTarget = (getattr(loaded['losses'], name) for name in ('PartialTaskLoss','Supervision','DenseTarget','ClassTarget','CTCTarget'))

    counters = gate['counters']
    counters['Torch_imports'] += 1
    counters['graph_model_instances'] = 0
    record = {'schema':'EITS_M4_NUMERIC_RESULT_1','scope':'SYNTHETIC_ONLY',
              'release_sha256':gate['release_sha256'], 'fixture_manifest_sha256':gate['release']['fixture_manifest_sha256'],
              'source_pins':gate['release']['source_pins'], 'graph_sha256':GRAPH_SHA,
              'counters':counters,'product_gates_closed':False,'physical_qualified':False,'quality_qualified':False}
    def budget():
        need(time.monotonic()-started <= 120, 'NUMERIC_WHOLE_ENTRY_DEADLINE')
        need(counters['graph_forward_attempts'] <= 11 and counters['cell_only_LIF_calls'] <= 12
             and counters['total_LIF_calls'] <= 20 and counters['autograd_calls'] <= 4, 'NUMERIC_COUNTER_CAP')
    def lif_hook(_module, _inputs):
        counters['total_LIF_calls'] += 1; budget()
    def forward(model, tensor, **kwargs):
        budget(); counters['graph_forward_attempts'] += 1; budget()
        result = model(tensor, **kwargs)
        budget(); return result
    def gradient(total, tensor):
        budget(); counters['autograd_calls'] += 1; budget()
        result = torch.autograd.grad(total, tensor)[0]
        budget(); return result
    hooks = []
    try:
        budget()
        tables = {g['id']:g for g in json.loads((root / 'configs/research_graphs.json').read_text())['graphs'] if g['id'] in MAIN_IDS}
        # Recipes are fixed before any model or frame construction.
        for gid in MAIN_IDS:
            check_dispatch(gid, {'shape':[1]+tables[gid]['input']['shape_chw'],'dtype':'float32','origin':'INVENTED_NUMERIC_RECIPE'}, 1)
        with torch.random.fork_rng(devices=[]):
            torch.manual_seed(NUMERIC_RECIPE['seed'])
            hybrid = GraphModel(tables['perception_coarse']).eval()
            zero = copy.deepcopy(hybrid)
            counters['graph_model_instances'] += 2
            need(all(torch.equal(a,b) for a,b in zip(hybrid.parameters(),zero.parameters())), 'CONTROL_PARAMETERS_NOT_IDENTICAL')
            hooks.extend(m.nodes['p4_lif'].register_forward_pre_hook(lif_hook) for m in (hybrid, zero))
            base = torch.linspace(-0.5,0.5,3*384*640,dtype=torch.float32).reshape(1,3,384,640)
            states, frame_records = [None,None], []
            with torch.no_grad():
                for index, context in enumerate(NUMERIC_RECIPE['contexts']):
                    tensor = base+index/64.0
                    frame = FrameContext(**context, expected_frame_step=1, max_gap_ns=50000000)
                    results = []
                    for arm, model in enumerate((hybrid,zero)):
                        if index == 3 and states[arm] is not None:
                            states[arm] = states[arm].invalidate('group_changed')
                        result = forward(model,tensor,state=states[arm],frame=frame,zero_spike_ablation=bool(arm))
                        need(result.state is not None and result.state.complete and not result.state.valid, 'PENDING_STATE_COMMIT_BOUNDARY')
                        need(result.state_stats['timestep_count'] == 1, 'ONE_TIMESTEP_PER_NEW_FRAME')
                        if context['reset_reason'] is not None:
                            need(result.state_stats['reset_reason'] == context['reset_reason'], 'EXPLICIT_RESET_NOT_OBSERVED')
                        expected = {o['id']:[1]+o['shape_chw'] for o in tables['perception_coarse']['outputs']}
                        need(set(result.outputs) == set(expected) and all(list(t.shape) == expected[k] and bool(torch.isfinite(t).all()) for k,t in result.outputs.items()), 'SYNTHETIC_SINK_OUTPUT_REJECTED')
                        need((result.state.epoch,result.state.frame_id,result.state.pts_ns) == (frame.epoch,frame.frame_id,frame.pts_ns), 'SYNTHETIC_SINK_IDENTITY_REJECTED')
                        # Only this finite synthetic sink accepts these exact identities.
                        states[arm] = result.state.commit()
                        results.append(result)
                    difference = max(float((results[0].outputs[k]-results[1].outputs[k]).abs().max()) for k in results[0].outputs)
                    frame_records.append({'context':context,'hybrid_stats':results[0].state_stats,
                                          'zero_stats':results[1].state_stats,'max_output_difference':difference,
                                          'sink_scope':'EXACT_SYNTHETIC_FRAME_ONLY','state_committed_after_sink':True})
            record['frames'] = frame_records
            effect = any(r['max_output_difference'] > 0 for r in frame_records)
            record['hybrid_zero_path_effect'] = 'SYNTHETIC_EFFECT_OBSERVED_UNTRAINED_NOT_USEFULNESS' if effect else 'INCONCLUSIVE_NO_ADAPTIVE_AMPLIFICATION'
            cell = LearnedP4LIF()
            hooks.append(cell.register_forward_pre_hook(lif_hook))
            old = torch.zeros((1,64,1,1),dtype=torch.float32)
            cell_records = []
            with torch.no_grad():
                for value in NUMERIC_RECIPE['cell_currents']:
                    current = torch.full_like(old,value)
                    counters['cell_only_LIF_calls'] += 1; budget()
                    spikes, old, _ = cell(current,old)
                    counters['cell_only_LIF_calls'] += 1; budget()
                    cold_spikes, _, _ = cell(current,torch.zeros_like(old))
                    cell_records.append({'spike':float(spikes[0,0,0,0]),'membrane':float(old[0,0,0,0]),'cold_spike':float(cold_spikes[0,0,0,0])})
            need([r['spike'] for r in cell_records] == NUMERIC_RECIPE['cell_spikes'] and [r['membrane'] for r in cell_records] == NUMERIC_RECIPE['cell_membrane']
                 and all(r['cold_spike'] == 0 for r in cell_records), 'FIXED_CELL_TRACE_MISMATCH')
            relu_reference = [max(0,value) for value in NUMERIC_RECIPE['cell_currents']]
            analog_reference, analog_state = [], 0.0
            for value in NUMERIC_RECIPE['cell_currents']:
                analog_state = analog_state*7/8+value
                analog_reference.append(analog_state)
            need(relu_reference == NUMERIC_RECIPE['memoryless_relu'] and analog_reference == NUMERIC_RECIPE['leaky_no_reset'], 'INDEPENDENT_CELL_REFERENCE_MISMATCH')
            margins = torch.tensor(NUMERIC_RECIPE['surrogate_margins'],dtype=torch.float32)
            current = (margins+2).reshape(1,1,1,3).repeat(1,64,1,1).requires_grad_()
            counters['cell_only_LIF_calls'] += 1; budget()
            spikes, _, _ = cell(current,torch.zeros_like(current))
            grad = gradient(spikes.sum(),current)[0,0,0]
            expected_gradient = torch.tensor([a/b for a,b in NUMERIC_RECIPE['surrogate_gradient_rationals']])
            need(bool(torch.allclose(grad,expected_gradient,atol=1e-6,rtol=1e-6)) and bool(torch.isfinite(grad).all()), 'SURROGATE_ANALYTIC_GRADIENT_MISMATCH')
            record['cell_reference'] = {'trace':cell_records,'surrogate_gradients':grad.tolist(),
                                        'memoryless_relu':relu_reference,
                                        'leaky_no_reset':analog_reference,
                                        'scope':'CELL_ONLY_NOT_FULL_ARCHITECTURE_CONTROL','hard_step_finite_difference_used':False}
            roi_records = []
            for gid in NUMERIC_RECIPE['ROI_graphs_once']:
                budget()
                model = GraphModel(tables[gid]).eval(); counters['graph_model_instances'] += 1
                dims = [1]+tables[gid]['input']['shape_chw']
                tensor = torch.linspace(-0.25,0.25,math.prod(dims),dtype=torch.float32).reshape(dims)
                result = forward(model,tensor)
                need(result.state is None, 'ROI_STATE_FORBIDDEN')
                if gid == 'helmet_roi96':
                    subject = result.outputs['logits']
                    target = Supervision(classes={'logits':ClassTarget(torch.zeros(1,dtype=torch.long),torch.zeros(1,dtype=torch.bool))})
                elif gid == 'plate_roi128x192':
                    subject = result.outputs['corners']
                    target = Supervision(dense={'corners':DenseTarget(torch.zeros_like(subject),torch.zeros_like(subject,dtype=torch.bool))})
                else:
                    subject = result.outputs['ctc_logits_tnc']
                    target = Supervision(ctc=CTCTarget((torch.empty(0,dtype=torch.long),),torch.zeros(1,dtype=torch.bool),torch.full((1,),40,dtype=torch.long)))
                expected_shape = {'helmet_roi96':[1,3,1,1],'plate_roi128x192':[1,10,16,24],'ocr_line32x160':[40,1,36]}[gid]
                need(list(subject.shape) == expected_shape and bool(torch.isfinite(subject).all()), 'ROI_PUBLIC_SHAPE_OR_FINITE')
                loss = PartialTaskLoss(gid)(result.outputs,target)
                grad = gradient(loss.total,subject)
                need(float(loss.total.detach()) == 0 and int(torch.count_nonzero(grad)) == 0 and not any(loss.supervised_elements.values()), 'FALSE_MASK_LOSS_OR_GRADIENT_NONZERO')
                roi_records.append({'graph_id':gid,'public_shape':list(subject.shape),'masked_loss':float(loss.total.detach()),'nonzero_masked_gradient':int(torch.count_nonzero(grad)),'supervised_elements':loss.supervised_elements})
            record['ROIs'] = roi_records
        budget()
        need(counters['graph_forward_attempts'] == 11 and counters['cell_only_LIF_calls'] == 7 and counters['total_LIF_calls'] == 15 and counters['autograd_calls'] == 4, 'FIXED_NUMERIC_COUNTS_MISMATCH')
        record['status'] = 'FINITE_SYNTHETIC_NUMERIC_COMPLETE_NOT_PRODUCT_PASS'
    except BaseException as error:
        record['status'] = 'NUMERIC_FAILED_NO_RETRY'
        record['error'] = {'type':type(error).__name__,'message':str(error)}
        raise
    finally:
        for hook in hooks: hook.remove()
        record['whole_entry_seconds'] = time.monotonic()-started
        raw = json.dumps(record,ensure_ascii=False,indent=2)
        need(len(raw.encode()) <= 1048576, 'NUMERIC_OUTPUT_CAP')
        (out / 'result.json').write_text(raw+'\n')
    return record
