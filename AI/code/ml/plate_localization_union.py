"""M1C14U2 fixed 48-selection development metadata/target boundary.

Canonical fresh bootstrap: spec_from_file_location('_eits_plate_localization_union',
the exact NEW source path), register that name, then exec_module.  This file does
not import the software.ml package or execute any legacy source.  No API writes.
Contract 117801:144183, SHA553602939f2bcba0e9bcb238b2864d80a3274324c6530f58d02b18344d71adc2.
"""
from __future__ import annotations

from contextlib import ExitStack
from dataclasses import dataclass, fields
from datetime import datetime, timedelta
from fractions import Fraction
import hashlib
import io
import json
import math
import os
from pathlib import Path, PurePosixPath
import platform
import re
import stat
import sys
from typing import Any
from uuid import UUID

PROJECT = Path(__file__).resolve().parents[2]
SOURCE = 'software/ml/plate_localization_union.py'
APPROVAL = 'configs/plate_localization_union_adapter_001.json'
DOCUMENT = 'docs/data_models.md'
CONTRACT = {'path': DOCUMENT, 'offset': 117801, 'bytes': 26382,
            'sha256': '553602939f2bcba0e9bcb238b2864d80a3274324c6530f58d02b18344d71adc2'}
HISTORICAL = {'path': DOCUMENT, 'prefix_bytes': 117801,
              'prefix_sha256': 'de29e94af6c31d9845d7590b5dbbf888a313b4be947c8e3de418f213eafb4c83',
              'prefix_mtime_ns': 1791007138496554208}
ENCODING = 'M1C12T_DEVELOPMENT_ONLY_ENCODING_1'
PAIR = '648de2b618dd7102d7d57faf40b136293df9c016701544dc996ac634125575fd'
SCOPED = '8b50c4b206274081c3caf2dbbdfdcf51afb4f2788e6afae859575a79af9b0fec'
RANK9_40 = '646b575ec2145165ddb717f09554a2116525f8decebd2452d7901814607923aa'
RANK41_48 = 'bd66bc9c227236f943b73a1d937980e82c853ee8cdcf93339c27f1fb18a0ad93'
CAPS = {'sessions': 6, 'selections': 48, 'cards_per_session': 8,
        'semantic_records_per_complete_session': 16, 'accepted_semantic_records': 80,
        'journal_bytes': 2097152, 'journal_line_bytes': 131072, 'rejection_rows': 64,
        'rejection_line_bytes': 8192, 'rejection_bytes': 524288, 'source_bytes': 131072,
        'approval_bytes': 131072, 'document_bytes': 1048576, 'input_bytes': 67108864,
        'JSON_depth': 64, 'JSON_nodes': 10000000, 'original_dimension': 8192,
        'original_pixels': 67108864, 'tensor_cards': 40, 'tensor_bytes': 13547520}
RUNTIME = {'python': '3.12.14', 'torch': '2.8.0', 'numpy': '2.2.6', 'Pillow': '11.3.0'}
MANUAL_CAPS = {'cards': 8, 'ignore_rectangles_per_card': 8, 'plates_per_card': 2,
               'semantic_submissions': 16, 'vehicle_ROIs_per_card': 1}
FLAG_NAMES = ('metadata_admission_authorized', 'adapter_authorized', 'pixel_decode_authorized',
              'target_construction_authorized', 'optimizer_authorized', 'inference_authorized',
              'model_evaluation_authorized', 'checkpoint_authorized', 'export_authorized',
              'validation_test_authorized', 'artifact_write_authorized', 'human_reviewed',
              'independent_gold', 'quality_qualified', 'board_authorized', 'DV_authorized',
              'semantic_label_generation_authorized')
PIN_NAMES = ('path', 'sha256', 'bytes', 'mtime_ns', 'ctime_ns', 'dev', 'ino', 'mode', 'uid', 'nlink')
PHASES = ('AUTHORIZATION', 'NATIVE', 'JSON', 'SELECTION', 'SESSION', 'TARGET_PLAN', 'DECODE', 'FINAL_GUARD')
CODES = ('APPROVAL_PATH', 'APPROVAL_SCHEMA', 'AUTHORIZATION', 'PATH', 'PIN',
         'NATIVE_IDENTITY', 'CAPACITY', 'JSON_SCHEMA', 'SELECTION_MISMATCH',
         'SESSION_SCHEMA', 'JOURNAL_ORDER', 'UUID', 'PROVENANCE', 'FREEZE', 'TERMINAL',
         'UNEXPECTED_INCOMPLETE', 'TARGET_INCOMPLETE_BBOX', 'TARGET_UNKNOWN_PARENT',
         'TARGET_CROSSING_ROI', 'TARGET_COLLISION', 'TARGET_UNREPRESENTABLE',
         'TARGET_PARITY', 'DECODE_PROFILE', 'RUNTIME_VERSION', 'GUARD_CHANGED')
BLOCKERS = ('TARGET_INCOMPLETE_BBOX', 'TARGET_UNKNOWN_PARENT', 'TARGET_CROSSING_ROI',
            'TARGET_COLLISION', 'TARGET_UNREPRESENTABLE')
FIRST_RESIZE = (152, 171, 178, 154, None, 52, 84, 97)
FIRST_PADS = ((20, 20), (10, 11), (7, 7), (19, 19), None, (70, 70), (54, 54), (47, 48))
FIRST_ANCHORS = (((13, 13),), ((8, 11),), ((11, 13),), (), (), (), ((11, 12),), ((7, 11),))
FIRST_NEGATIVES = (243, 0, 321, 0, 0, 0, 121, 131)
FIRST_CORNERS = (8, 0, 8, 0, 0, 0, 8, 0)
SESSION_IDS = tuple(f'plate_geometry_{n:03d}' for n in range(1, 7))
CLOSED_CHUNKS = (None, 'd3513b', '248f26', '026165', '2db3ce', 'e27241')
GUIDES = ((47199, 17009, 'ea02ac0dd8f2a2e78d800675281fe027d13ae2e49d45b5500c9d74659c1d8bad'),
          (89127, 8693, '75289ebd34a5848fe57ebbd3863a6545d1fed0b990a3562422c8bcea29bd7ba6'),
          (97820, 15953, 'c44703c32f9894fd76dbdb77e4fdc7d52ac3249313de637a5777565857ea822d'))
INPUT_PATHS = {
    'document_current': DOCUMENT,
    'inventory': 'data/curated/development_v1/inventory.json',
    'internal_train': 'data/curated/development_v1/internal_train.jsonl',
    'legacy_adapter_source': 'software/ml/plate_localization.py',
    'legacy_adapter_approval': 'configs/plate_localization_adapter_001.json',
    'legacy_target_receipt': 'runs/ml/plate_localization_adapter_001/target_receipt.json',
    'legacy_target_artifact': 'runs/ml/plate_localization_adapter_001/targets.npz',
    'manual_server_001': 'scripts/manual_plate_geometry_server.py',
    'manual_server_002_005': 'scripts/manual_plate_geometry_campaign_server.py',
    'manual_server_006': 'scripts/manual_plate_geometry_selected_roi_v2_server.py',
    'manual_fixture_006': 'tests/software/test_manual_plate_geometry_selected_roi_v2.py',
    'graph_config': 'configs/research_graphs.json', 'graph_source': 'software/ml/graphs.py',
    'model_source': 'software/ml/model.py', 'loss_source': 'software/ml/losses.py',
    'data_source': 'software/ml/data.py', 'package_source': 'software/ml/__init__.py',
    'preprocessing_config': 'configs/preprocessing.json', 'preprocessing_source': 'software/ml/preprocess.py',
    'model_training_config': 'configs/model_training.json',
    'summary_001': 'data/manifests/manual_plate_geometry_summary_001.json',
    'registry_002_005': 'data/manifests/manual_plate_geometry_campaign_002_005.json',
    'progress_002_005': 'data/manifests/manual_plate_geometry_campaign_002_005_progress.json',
    'registry_006': 'data/manifests/manual_plate_geometry_campaign_006.json',
    'receipt_006': 'data/manifests/manual_plate_geometry_session_006_receipt.json',
}


@dataclass(frozen=True, slots=True)
class UnionHold(ValueError):
    code: str
    phase: str
    selection_id: tuple[str, int] | None = None

    def __post_init__(self):
        if type(self.code) is not str or type(self.phase) is not str or self.code not in CODES or self.phase not in PHASES:
            raise ValueError('INVALID_UNION_HOLD')
        if self.selection_id is not None and not (type(self.selection_id) is tuple
                and len(self.selection_id) == 2 and type(self.selection_id[0]) is str
                and type(self.selection_id[1]) is int and 0 <= self.selection_id[1] < 8):
            raise ValueError('INVALID_UNION_HOLD')
        ValueError.__init__(self, self.code, self.phase, self.selection_id)


@dataclass(frozen=True, slots=True)
class UnionSelection:
    selection_index: int
    session_id: str
    card_index: int
    opaque_id: str
    sample_id: str
    group_id: str
    cohort_card_canonical: bytes
    record_status: str
    geometry_body_canonical: bytes | None
    coverage_body_canonical: bytes | None
    geometry_record_sha256: str | None
    coverage_record_sha256: str | None
    target_status: str
    target_reason: str
    transform_canonical: bytes | None
    target_blocking_code: str | None
    provenance_canonical: bytes


@dataclass(frozen=True, slots=True)
class UnionSession:
    session_id: str
    session_raw: bytes
    accepted_journal_raw: bytes
    rejected_journal_raw: bytes | None
    terminal_raw: bytes
    accounting_canonical: bytes


@dataclass(frozen=True, slots=True)
class UnionAdmission:
    approval_sha256: str
    adapter_source_sha256: str
    selection_pair_sha256: str
    scoped_identity_sha256: str
    selections: tuple[UnionSelection, ...]
    sessions: tuple[UnionSession, ...]
    selection_ledger_canonical: bytes
    session_accounting_canonical: bytes
    target_output_disposition: str


@dataclass(frozen=True, slots=True)
class UnionPlateCard:
    selection: UnionSelection
    input: Any
    values: Any
    valid: Any
    valid_pixels: Any


def _need(ok, code='JSON_SCHEMA', phase='JSON', selection=None):
    if not ok:
        raise UnionHold(code, phase, selection)


def _keys(value, names, code='JSON_SCHEMA', phase='JSON', selection=None):
    names = names.split() if type(names) is str else names
    _need(type(value) is dict and set(value) == set(names), code, phase, selection)


def _int(value, low=0, high=(1 << 63) - 1):
    _need(type(value) is int and low <= value <= high)
    return value


def _text(value, maximum=1000):
    _need(type(value) is str and len(value) <= maximum
          and not any(0xD800 <= ord(c) <= 0xDFFF for c in value))
    return value


def _digest(value):
    _need(type(value) is str and re.fullmatch('[0-9a-f]{64}', value) is not None)
    return value


def _canonical(value):
    return (json.dumps(value, sort_keys=True, separators=(',', ':'),
                       ensure_ascii=False, allow_nan=False) + '\n').encode('utf8')


def _hash(raw):
    return hashlib.sha256(raw).hexdigest()


def _same(a, b):
    return _canonical(a) == _canonical(b)


class _JSONBudget:
    def __init__(self):
        self.remaining = CAPS['JSON_nodes']


def _json(raw, budget=None):
    _need(type(raw) is bytes and len(raw) <= CAPS['input_bytes'], 'CAPACITY')
    budget = _JSONBudget() if budget is None else budget
    depth, quoted, escaped = 0, False, False
    for byte in raw:
        if quoted:
            if escaped:
                escaped = False
            elif byte == 92:
                escaped = True
            elif byte == 34:
                quoted = False
        elif byte == 34:
            quoted = True
        elif byte in (91, 123):
            depth += 1
            _need(depth <= CAPS['JSON_depth'], 'CAPACITY')
        elif byte in (93, 125):
            depth -= 1
            _need(depth >= 0)
    def pairs(items):
        result = {}
        for key, value in items:
            _need(key not in result)
            result[key] = value
        return result
    def integer(token):
        _need(len(token) <= 40, 'CAPACITY')
        return int(token)
    def floating(token):
        _need(len(token) <= 128, 'CAPACITY')
        v = float(token)
        _need(math.isfinite(v))
        return v
    def constant(_):
        raise UnionHold('JSON_SCHEMA', 'JSON')
    try:
        value = json.loads(raw.decode('utf8', 'strict'), object_pairs_hook=pairs,
                           parse_int=integer, parse_float=floating, parse_constant=constant)
    except UnionHold:
        raise
    except (ValueError, UnicodeError, RecursionError):
        raise UnionHold('JSON_SCHEMA', 'JSON') from None
    pending = [value]
    while pending:
        v = pending.pop()
        budget.remaining -= 1
        _need(budget.remaining >= 0, 'CAPACITY')
        if type(v) is dict:
            _need(all(type(k) is str for k in v))
            pending.extend(v.values())
        elif type(v) is list:
            pending.extend(v)
        elif type(v) is str:
            _text(v, CAPS['input_bytes'])
        elif type(v) is float:
            _need(math.isfinite(v))
        else:
            _need(type(v) in (int, bool, type(None)))
    return value


def _utc(value):
    try:
        stamp = datetime.fromisoformat(_text(value, 64))
        _need(stamp.tzinfo is not None and stamp.utcoffset() == timedelta(0)
              and stamp.isoformat() == value)
        return stamp
    except ValueError:
        raise UnionHold('JSON_SCHEMA', 'JSON') from None


def _relative(path):
    _need(type(path) is str, 'PATH', 'NATIVE')
    try:
        size = len(path.encode('utf8', 'strict'))
    except UnicodeError:
        raise UnionHold('PATH', 'NATIVE') from None
    _need(0 < size <= 512, 'PATH', 'NATIVE')
    p = PurePosixPath(path)
    _need(not p.is_absolute() and p.as_posix() == path and '\\' not in path
          and '\x00' not in path and all(x not in ('', '.', '..') for x in path.split('/')),
          'PATH', 'NATIVE')
    return p


def _pin(value, path, frozen=None, allow_empty=False):
    _keys(value, PIN_NAMES, 'PIN', 'NATIVE')
    _need(value['path'] == path, 'PATH', 'NATIVE')
    _relative(path)
    _need(type(value['sha256']) is str and re.fullmatch('[0-9a-f]{64}', value['sha256']) is not None, 'PIN', 'NATIVE')
    for k in ('bytes', 'mtime_ns', 'ctime_ns', 'dev', 'ino', 'mode', 'uid', 'nlink'):
        _need(type(value[k]) is int and (1 if k in ('dev', 'ino') else 0) <= value[k] <= (1 << 63) - 1, 'PIN', 'NATIVE')
    _need(0 <= value['bytes'] <= CAPS['input_bytes'] and (value['bytes'] > 0 or allow_empty)
          and value['mode'] in (0o600, 0o644) and value['uid'] == 501
          and value['nlink'] == 1, 'PIN', 'NATIVE')
    if frozen is not None:
        _need(value['sha256'] == frozen[0] and value['bytes'] == frozen[1], 'PIN', 'NATIVE')


class _Files:
    def __init__(self):
        self.pins = {}

    def read(self, path, pin=None, bound=67108864, keep=True, allow_empty=False):
        p = _relative(path)
        try:
            with ExitStack() as stack:
                parent = os.open('/', os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
                stack.callback(os.close, parent)
                for name in (PROJECT / p).parent.parts[1:]:
                    parent = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
                    stack.callback(os.close, parent)
                    directory = os.fstat(parent)
                    _need(stat.S_ISDIR(directory.st_mode) and not directory.st_mode & 0o022,
                          'NATIVE_IDENTITY', 'NATIVE')
                fd = os.open(p.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
                stack.callback(os.close, fd)
                start = os.fstat(fd)
                def identity(s):
                    _need(stat.S_ISREG(s.st_mode) and s.st_uid == 501 and s.st_nlink == 1
                          and stat.S_IMODE(s.st_mode) in (0o600, 0o644), 'NATIVE_IDENTITY', 'NATIVE')
                    return (s.st_dev, s.st_ino, s.st_uid, s.st_nlink, s.st_size,
                            s.st_mtime_ns, s.st_ctime_ns, stat.S_IMODE(s.st_mode))
                before = identity(start)
                _need(0 <= start.st_size <= bound and (start.st_size > 0 or allow_empty), 'CAPACITY', 'NATIVE')
                blocks, digest, offset = [], hashlib.sha256(), 0
                while offset < start.st_size:
                    block = os.pread(fd, min(1048576, start.st_size - offset), offset)
                    _need(bool(block), 'NATIVE_IDENTITY', 'NATIVE')
                    offset += len(block)
                    digest.update(block)
                    if keep:
                        blocks.append(block)
                _need(os.pread(fd, 1, offset) == b'' and before == identity(os.fstat(fd))
                      == identity(os.stat(p.name, dir_fd=parent, follow_symlinks=False)), 'NATIVE_IDENTITY', 'NATIVE')
                actual = {'path': path, 'sha256': digest.hexdigest(), 'bytes': offset,
                          'mtime_ns': start.st_mtime_ns, 'ctime_ns': start.st_ctime_ns,
                          'dev': start.st_dev, 'ino': start.st_ino, 'mode': stat.S_IMODE(start.st_mode),
                          'uid': start.st_uid, 'nlink': start.st_nlink}
                if pin is not None:
                    _need(_same(actual, pin), 'NATIVE_IDENTITY', 'NATIVE')
                if path in self.pins:
                    _need(_same(actual, self.pins[path]), 'GUARD_CHANGED', 'FINAL_GUARD')
                else:
                    self.pins[path] = actual
                return b''.join(blocks) if keep else b''
        except UnionHold:
            raise
        except (OSError, ValueError, UnicodeError):
            raise UnionHold('NATIVE_IDENTITY', 'NATIVE') from None

    def verify(self):
        try:
            for path, pin in tuple(self.pins.items()):
                self.read(path, pin, bound=pin['bytes'], keep=False, allow_empty=pin['bytes'] == 0)
        except UnionHold:
            raise UnionHold('GUARD_CHANGED', 'FINAL_GUARD') from None


def _preimports():
    _need(not any(n == 'torch' or n.startswith('torch.') or n == 'numpy' or n.startswith('numpy.')
                  or n == 'PIL' or n.startswith('PIL.') or n == 'software.ml'
                  or n.startswith('software.ml.') for n in sys.modules), 'AUTHORIZATION', 'AUTHORIZATION')


# Historical content seals are independent of the future approval's native pins.
FROZEN_INPUTS = (
    ('f3386c0f4c966396124fad5826b3500a49299c99aae3f0d40e57fc4e289bc835', 2982588),
    ('79f6f3cfb6ff7c673b62d9cbd73ac8d23e5850d8e2fac71e803a579391ee6e4a', 44430277),
    ('45fb9184d6f99de005ea4591d3b5a33b39818f4ec1f755343dd08d9066725b96', 52502),
    ('c576ca30f10887bde7868b28f0607cb2489ee98ac084338e3cc30c6063ffc289', 4575),
    ('9787526cd0d7052e23f4707208a34420f96562ed38840d98881fed9e66c05a4f', 32270),
    ('2592edf7fc8ab848c05669f69fefdbe2e45fd66e453e7f404785e507fd0c8251', 222822),
    ('04cc2bcdf9ce0198ccbda22385bb38c2d731c26a91cbb2e6da9184af30957086', 71743),
    ('c2df4e6ae3dd3d0c986d82c68644ca38961b29663c88b924fb975f7a1e3c09ca', 88741),
    ('126979af223cb9b0172842cd68d64cf57a2ee0492576e5972a3f91ea39d4bc21', 116701),
    ('b80feff3e6defad749f076c657157504e33b4d799c97ce5776aeffa16b43afdf', 41456),
    ('b3113a956dcb88a5441b7122f4b63429345c5fd14f6d8f50adb12a4cafedcda7', 314578),
    ('dcd7e4b035afc6d17bde0ba344ea8bae113eef97d5e4237931c5d2023306e885', 3999),
    ('154300a98dedc3ad8f56810d75584267816253d0a9eecc5ccbececb4932fadde', 13672),
    ('4dd81a527f0473fa3b23cb6d47d15eb72a9b58632a088f5dbdda716e8fc0e53f', 8817),
    ('30489a61ae22661fb84a4597d02ca2654a1d836f7794feb2142d97d4c819f5a0', 4302),
    ('b71e11cdfc912523adce86c061eb40911acd3f91afa4e86afa6e3b3c281566eb', 383),
    ('acb62dd3ca403a7560a2eb7c6c73c3e49353eba79c834dfac67be5461f3e6d99', 2472),
    ('17f57b1806e06fa75c09f3abfd321b075afb70b92dc95ae68ebc10d4e1f0d989', 5195),
    ('4d54095ceedd7de9362af0c8dc4aa7026a3f64288158e32a26691b74e21bf063', 5445),
    ('3f516b0c15395e15322a7df9a32f8d419558695d78dd9e0f5a44a94e906b336d', 10515),
    ('b2fb85a74b5f0fc11dac027e8987f15249dd9c9a01c6110ddd0db03a1bf008a6', 10085),
    ('01705909fa59aa0065bc7539b47fd2b06c956f04349a1edc61c02553d050127f', 473758),
    ('49484fceabb1752e5e5aeef145a0d7a60c44efdbc6e9bb741fe0b82a5f42dc28', 12422),
    ('db816299e193cf40c1f193169dfb75f4382deb65e8045f1f98d3bd29e6e23107', 148990),
)
# Each row: cohort, config, session, accepted journal, terminal (SHA, bytes).
FROZEN_SESSIONS = (
 (('b532c5dcd7f3d7b1a0c34f939c7febe71c4680a3e1e70ae052fe6e72e5ba52d5',17306),('a76733dde9c242f4db03d515ab0d3088a01ee3ae1ca675bb546fd6c5f59b3a61',733),('5e790792a63942d7fd0221c8983d4e5b77e25df10c81114ed076e792abd7dcc8',950),('e41ad9912f359c3e781a8e32ba49e0d19181f6089f3fad20632656b4a941bb75',52002),('f261550f8a623b99880d68b30f810baee800c635d8c0f1d7325d47778f97e4fd',1228)),
 (('ce0a12c1773d27a2b47824d3042c7e311ef056269d9ed8678ef29458e6fb6523',17553),('f964385a0df15c73d4faad57a3474d661bf4f5055e5c9c05c42b768494ec477c',929),('6cd763526d093e24ade399f3da369b4a4cc56a842aeb0748f315f295b0c7bc7a',950),('6cd6fdd602f195d4c4fd6fe75247996d8b6cd9f95a11a590b7fa84988e2425c2',51696),('b982bf1b5db51a6d19fbf3b045f916bb23a0a2f63935ca4a59b4de043d1f0fc9',1228)),
 (('39afbdb85007469fac52524c04b25630ceb745e40d43f3328fa22258c2dfeea0',17554),('1a68c17c80f3e4080027d15f710de43b10c6d73ce95090bac8306e04f7e387ec',929),('ce43cdabd930e6255e72777c2ca1ac1df33d8f36e4dadca21a8009a91c8de7bd',950),('62de8c49de662a57188db8b3be96977523736d2d264e1a1ce675a754991974aa',52796),('39004c8e6a86d0967c0c1746366606f670d4707280073ce6dc953d0075532a6e',1228)),
 (('5abfe9e2c2664ae7660cd74a7a71d691f51675d065f8b7805930425add3cf5ba',17553),('57330a672c9c5425bd896cd40fb48594a330123ee77e947469327eed17a67acd',929),('611bd17b05f79ed4dff605496773809434f6c9d049f104fbfd1925a6381bd357',950),('d9d9a393f8d29569b455955c34d38e78b8b99629ab38de29ceb7bf64b500badb',54125),('00159e3173efa36d6be7576b0ffeecf26ec870f2355951cd0348c541119c68ea',1228)),
 (('097606c66a43871f09a78db52c5d25d0155e18742947b773fb7b62ce8921845a',17554),('7834f58603d4797bcfe0dd872050164bc13bff5a015da73ae1a14016508d06c6',929),('bdeefe7afa9dc66ba12b041ba128ff638067735691c84c926b127f64ec9f336d',950),('e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',0),('78f9d05c46f496486317fef274c9430d4acbcce7c4efbc86d022783be4ca8012',1094)),
 (('25bfa26a6736d81997326afafa10b82e78c060ce6251664d22c94b26a7470f69',18422),('f69beac31d934e8ce22c47e2a7d3973ff55bfd248c2e892f74b8d3ce97f7223c',926),('a7309f64e558fd3036bb884e35adb4b2f119fed1471a6d1c01a6c1d0b4b3a783',950),('e5e049304f99ca1ad72cf2890331fd35d82d4eec215f8f5f746f13a4ca06f9aa',50864),('8e965ce8c6538d1bd0e081c9f954820b9eacca2c39a6dd23cc0f2e4e4cedde2a',1538)),
)
FREEZES = (
 ('b93bac8ac22494e365411ac9e2d3feeaccb4481bf9d32e75f87bc0101ffef1bb','1d9e82021c9da99a303a56add41408d0268dfd7c8b6c6610a2e2b0ae568a695e'),
 ('94ac04e32ab542366468791bc7a023de0ee603b382ab2796f8efb3156f346b11','1e5559cd34f0b41a4ef1c565f9fd81f560d667bd2e26737c3dcd4782c4ad236c'),
 ('a7cd2d08452044e1f1766d8700dfb72f6b0a15d768476b100b3caa06d94dc7ec','76b7e72c941865dff9f0d03328a075a1cc7578fe425d5d0d5ed2366ea7b55e3d'),
 ('99d472550ac4cbd0a5246f2d6e5cbecfd4d02c3a2bf619780ea93918f11c8c22','c146ce3e8c8c650d9fd66c5b6fc089963eab61bfa6ee32f17b4cd492432f7074'),
 (None,None),
 ('7c0ede0284d7a40d191de921da4d08eb2d8afbc09a3f8ecaca38e50e93834f23','fd4ead40715d4b4b305b73b10cc457495d92d4c42f51ddf965279523ad67ef80'),
)


def _counts(n):
    complete = n != 4
    return {'accepted_rows': 18 if complete else 0, 'semantic_submissions': 16 if complete else 0,
            'geometry_records': 8 if complete else 0, 'coverage_records': 8 if complete else 0,
            'rejection_journal_rows': 0 if n == 5 else None, 'complete': complete,
            'failed': False, 'phase': 'COMPLETE_FROZEN' if complete else 'GEOMETRY'}


def _closure(n):
    return {'kind': 'SUMMARY_ONLY' if n == 0 else 'CLOSED_EXECUTION',
            'input_key': 'summary_001' if n == 0 else 'receipt_006' if n == 5 else 'progress_002_005',
            'tool_chunk_id': CLOSED_CHUNKS[n], 'exit_code': None if n == 0 else 0}


def _session_paths(n):
    number = n + 1
    folder = f'data/curated/manual_plate_geometry_v{2 if number == 6 else 1}/session_{number:03d}'
    return {'cohort': f'data/manifests/manual_plate_geometry_cohort_{number:03d}.json',
            'manual_config': f'configs/manual_plate_geometry_{number:03d}.json',
            'session': folder + '/session.json', 'journal': folder + '/journal.jsonl',
            'terminal': folder + '/terminal.json', 'rejections': folder + '/rejections.jsonl'}


def _approval_path(path):
    _need(type(path) in (str, Path) or type(path) is type(PROJECT), 'APPROVAL_PATH', 'AUTHORIZATION')
    _need(str(path) in (APPROVAL, str(PROJECT / APPROVAL)), 'APPROVAL_PATH', 'AUTHORIZATION')



def _document_storage(approval):
    """New physical binding; old logical/native document record is historical.

    Never apply the old inode/mtime to Specification, or skip a physical pin.
    Old approval schema stays HOLD and must not be relabeled in place.
    """
    from software.contract_resources import SPECIFICATION_PATH, MAX_SPECIFICATION_BYTES
    _need(approval.get('schema') == 'EITS_NEXT_PLATE_LOCALIZATION_UNION_APPROVAL_2',
          'APPROVAL_SCHEMA', 'AUTHORIZATION')
    storage = approval.get('document_storage')
    _keys(storage, 'schema resource_id physical_pin', 'APPROVAL_SCHEMA', 'AUTHORIZATION')
    _need(storage['schema'] == 'EITS_CONTRACT_RESOURCE_STORAGE_1'
          and storage['resource_id'] == DOCUMENT, 'APPROVAL_SCHEMA', 'AUTHORIZATION')
    _pin(storage['physical_pin'], SPECIFICATION_PATH)
    _need(storage['physical_pin']['mode'] == 0o644
          and 0 < storage['physical_pin']['bytes'] <= MAX_SPECIFICATION_BYTES,
          'CAPACITY', 'NATIVE')
    return storage['physical_pin']


def _read_document_resource(files, physical_pin, logical_pin):
    from software.contract_resources import (SPECIFICATION_PATH, MAX_SPECIFICATION_BYTES,
                                             extract_contract_resource, ContractResourceError)
    container = files.read(SPECIFICATION_PATH, physical_pin, MAX_SPECIFICATION_BYTES)
    try:
        document = extract_contract_resource(container, DOCUMENT)
    except ContractResourceError as error:
        raise UnionHold('PIN', 'NATIVE') from error
    _need(0 < len(document) <= CAPS['document_bytes']
          and len(document) == logical_pin['bytes']
          and _hash(document) == logical_pin['sha256'], 'PIN', 'NATIVE')
    return document

def _approval(files, path, budget):
    _approval_path(path)
    _preimports()
    _need(__name__ == '_eits_plate_localization_union' and Path(__file__) == PROJECT / SOURCE,
          'AUTHORIZATION', 'AUTHORIZATION')
    raw = files.read(APPROVAL, bound=CAPS['approval_bytes'])
    _need(files.pins[APPROVAL]['mode'] == 0o600, 'PIN', 'NATIVE')
    a = _json(raw, budget)
    _keys(a, 'schema status revision project_root contract historical_document adapter_source inputs sessions selection raw_sources caps runtime_versions phase_flags document_storage', 'APPROVAL_SCHEMA', 'AUTHORIZATION')
    _need(a['schema'] == 'EITS_NEXT_PLATE_LOCALIZATION_UNION_APPROVAL_2'
          and a['revision'] == 'M1C14U2' and a['project_root'] == str(PROJECT)
          and a['status'] in ('METADATA_ONLY_APPROVED', 'TARGET_ONLY_APPROVED')
          and _same(a['contract'], CONTRACT) and _same(a['historical_document'], HISTORICAL)
          and _same(a['caps'], CAPS) and _same(a['runtime_versions'], RUNTIME),
          'APPROVAL_SCHEMA', 'AUTHORIZATION')
    physical_document_pin = _document_storage(a)
    _keys(a['phase_flags'], FLAG_NAMES, 'AUTHORIZATION', 'AUTHORIZATION')
    target = a['status'] == 'TARGET_ONLY_APPROVED'
    expected = {k: i < 2 or (i < 4 and target) for i, k in enumerate(FLAG_NAMES)}
    _need(_same(a['phase_flags'], expected), 'AUTHORIZATION', 'AUTHORIZATION')
    _pin(a['adapter_source'], SOURCE)
    _need(a['adapter_source']['mode'] == 0o644 and a['adapter_source']['bytes'] <= CAPS['source_bytes'],
          'PIN', 'NATIVE')
    _keys(a['inputs'], INPUT_PATHS, 'APPROVAL_SCHEMA', 'AUTHORIZATION')
    _need(tuple(a['inputs']) == tuple(INPUT_PATHS), 'APPROVAL_SCHEMA', 'AUTHORIZATION')
    for i, (key, p) in enumerate(INPUT_PATHS.items()):
        _pin(a['inputs'][key], p, None if i == 0 else FROZEN_INPUTS[i - 1])
        _need(a['inputs'][key]['mode'] == (0o600 if key in ('legacy_adapter_approval', 'legacy_target_receipt',
              'legacy_target_artifact', 'summary_001', 'registry_002_005', 'progress_002_005', 'registry_006', 'receipt_006') else 0o644), 'PIN', 'NATIVE')
        if key == 'document_current':
            _need(a['inputs'][key]['bytes'] <= CAPS['document_bytes'], 'CAPACITY', 'NATIVE')
    _need(type(a['sessions']) is list and len(a['sessions']) == 6, 'APPROVAL_SCHEMA', 'AUTHORIZATION')
    for n, d in enumerate(a['sessions']):
        _keys(d, 'session_id selection_start cohort manual_config session journal rejections terminal closure_evidence expected_counts expected_freezes', 'APPROVAL_SCHEMA', 'AUTHORIZATION')
        _need(d['session_id'] == SESSION_IDS[n] and type(d['selection_start']) is int
              and d['selection_start'] == 8 * n and _same(d['closure_evidence'], _closure(n))
              and _same(d['expected_counts'], _counts(n))
              and _same(d['expected_freezes'], dict(zip(('geometry_freeze_sha256', 'complete_freeze_sha256'), FREEZES[n]))),
              'APPROVAL_SCHEMA', 'AUTHORIZATION')
        paths = _session_paths(n)
        for i, key in enumerate(('cohort', 'manual_config', 'session', 'journal', 'terminal')):
            _pin(d[key], paths[key], FROZEN_SESSIONS[n][i], allow_empty=n == 4 and key == 'journal')
            _need(d[key]['mode'] == (0o644 if n == 0 and key == 'cohort' else 0o600), 'PIN', 'NATIVE')
            _need(d[key]['bytes'] <= (CAPS['journal_bytes'] if key == 'journal' else CAPS['input_bytes']), 'CAPACITY', 'NATIVE')
        if n == 5:
            _pin(d['rejections'], paths['rejections'], (_hash(b''), 0), allow_empty=True)
            _need(d['rejections']['mode'] == 0o600, 'PIN', 'NATIVE')
        else:
            _need(d['rejections'] is None, 'APPROVAL_SCHEMA', 'AUTHORIZATION')
    _keys(a['selection'], 'recipe candidate_rows candidate_components selected_count pair_sha256 scoped_identity_sha256 all_raw_image_bytes all_upstream_label_bytes', 'APPROVAL_SCHEMA', 'AUTHORIZATION')
    _need(_same(a['selection'], {'recipe': 'MIN_SAMPLE_PER_GROUP_LEX_GROUP_RANKS_1_48',
          'candidate_rows': 3084, 'candidate_components': 2869, 'selected_count': 48,
          'pair_sha256': PAIR, 'scoped_identity_sha256': SCOPED,
          'all_raw_image_bytes': 2019508, 'all_upstream_label_bytes': 2530}), 'SELECTION_MISMATCH', 'SELECTION')
    _need(type(a['raw_sources']) is list and len(a['raw_sources']) == 48, 'APPROVAL_SCHEMA', 'AUTHORIZATION')
    for index, r in enumerate(a['raw_sources']):
        _keys(r, 'selection_id image upstream_label', 'PIN', 'NATIVE')
        _need(_same(r['selection_id'], [SESSION_IDS[index // 8], index % 8]), 'PIN', 'NATIVE')
        for key, folder, suffix in (('image', 'images', '.jpg'), ('upstream_label', 'labels', '.txt')):
            pin = r[key]
            _keys(pin, PIN_NAMES, 'PIN', 'NATIVE')
            p = f'data/curated/development_v1/local/plate/{folder}/{_digest(pin["sha256"])}{suffix}'
            _pin(pin, p)
            _need(pin['mode'] == 0o644, 'PIN', 'NATIVE')
    # Only after every declared pin is structurally admitted are files traversed.
    files.read(SOURCE, a['adapter_source'], CAPS['source_bytes'], keep=False)
    data = {}
    for key, p in INPUT_PATHS.items():
        keep = key in ('document_current', 'inventory', 'internal_train', 'legacy_adapter_approval',
                       'legacy_target_receipt', 'graph_config', 'preprocessing_config', 'model_training_config',
                       'summary_001', 'registry_002_005', 'progress_002_005', 'registry_006', 'receipt_006')
        data[key] = (_read_document_resource(files, physical_document_pin, a['inputs'][key])
                     if key == 'document_current' else files.read(p, a['inputs'][key], keep=keep))
    session_data = []
    for n, d in enumerate(a['sessions']):
        row = {}
        for key in ('cohort', 'manual_config', 'session', 'journal', 'rejections', 'terminal'):
            row[key] = None if d[key] is None else files.read(d[key]['path'], d[key],
                       CAPS['rejection_bytes'] if key == 'rejections' else CAPS['journal_bytes'] if key == 'journal' else CAPS['input_bytes'],
                       allow_empty=key == 'rejections' or (n == 4 and key == 'journal'))
        session_data.append(row)
    for row in a['raw_sources']:
        for key in ('image', 'upstream_label'):
            files.read(row[key]['path'], row[key], keep=False)
    document = data['document_current']
    _need(_hash(document[:117801]) == HISTORICAL['prefix_sha256']
          and _hash(document[117801:144183]) == CONTRACT['sha256'], 'PIN', 'NATIVE')
    for offset, size, digest in GUIDES:
        _need(_hash(document[offset:offset + size]) == digest, 'PIN', 'NATIVE')
    _need(platform.python_version() == RUNTIME['python'], 'RUNTIME_VERSION', 'AUTHORIZATION')
    return a, _hash(raw), data, session_data


def _pair_hash(rows):
    return _hash(json.dumps(rows, sort_keys=True, separators=(',', ':'), ensure_ascii=True,
                            allow_nan=False).encode('ascii'))


def _selection(data, budget):
    inventory = _json(data['inventory'], budget)
    _need(type(inventory) is dict and inventory['rows'] == 22214 and inventory['semantic_labels_generated'] is False
          and inventory['legacy_gold_payloads_opened'] == 0 and inventory['publisher_test_payloads_opened'] == 0,
          'SELECTION_MISMATCH', 'SELECTION')
    _need(_same(inventory['manifests']['internal_train.jsonl'], {
          'path': INPUT_PATHS['internal_train'], 'bytes': FROZEN_INPUTS[1][1],
          'sha256': FROZEN_INPUTS[1][0], 'rows': 15456}), 'SELECTION_MISMATCH', 'SELECTION')
    lines = data['internal_train'].splitlines(keepends=True)
    _need(len(lines) == 15456 and all(x.endswith(b'\n') for x in lines), 'SELECTION_MISMATCH', 'SELECTION')
    chosen, sample_ids, population = {}, set(), 0
    for raw in lines:
        row = _json(raw, budget)
        _need(type(row) is dict, 'JSON_SCHEMA', 'JSON')
        if row.get('task') != 'plate' or row.get('source_license_key') != 'vn_plate_roboflow_v2':
            continue
        sample, group = _text(row['sample_id'], 128), _text(row['group_id'], 128)
        _need(sample not in sample_ids and row['role'] == 'internal_train'
              and row['source'] == 'staged_local_source_v1' and row['training_permitted'] is False
              and row['independent_gold'] is False and row['semantic_labels_generated'] is False
              and row['added_target_road'] is False and row['split_is_provisional'] is True,
              'SELECTION_MISMATCH', 'SELECTION')
        sample_ids.add(sample)
        population += 1
        if group not in chosen or sample < chosen[group]['sample_id']:
            chosen[group] = row
    _need(population == 3084 and len(chosen) == 2869, 'SELECTION_MISMATCH', 'SELECTION')
    rows = [chosen[g] for g in sorted(chosen)[:48]]
    pairs = [{'group_id': r['group_id'], 'sample_id': r['sample_id']} for r in rows]
    _need(_pair_hash(pairs) == PAIR and _pair_hash(pairs[8:40]) == RANK9_40
          and _pair_hash(pairs[40:48]) == RANK41_48, 'SELECTION_MISMATCH', 'SELECTION')
    return rows


def _guide(n):
    offset, size, sha = GUIDES[0 if n == 0 else 2 if n == 5 else 1]
    return {'path': DOCUMENT, 'offset': offset, 'bytes': size, 'sha256': sha}


def _six_pins(n):
    server = 6 if n == 0 else 8 if n == 5 else 7
    return {'cohort_sha256': FROZEN_SESSIONS[n][0][0], 'config_sha256': FROZEN_SESSIONS[n][1][0],
            'guide_span_sha256': _guide(n)['sha256'], 'internal_train_sha256': FROZEN_INPUTS[1][0],
            'inventory_sha256': FROZEN_INPUTS[0][0], 'server_sha256': FROZEN_INPUTS[server][0]}


def _cohort(raw, n, selected, approval, budget):
    cohort, config = _json(raw['cohort'], budget), _json(raw['manual_config'], budget)
    _keys(cohort, 'UI_activated adapter_authorized caps cards guide human_reviewed independent_gold input_pins phase_order public_guide purpose revision schema selection semantic_labels_generated source_image_bytes status training_approval upstream_label_bytes', 'SESSION_SCHEMA', 'SESSION')
    _need(cohort['schema'] == f'EITS_NEXT_MANUAL_PLATE_GEOMETRY_COHORT_{2 if n == 5 else 1}'
          and cohort['revision'] == ('M1C12G' if n == 0 else 'M1C14G' if n == 5 else 'M1C13G')
          and _same(cohort['guide'], _guide(n)) and _same(cohort['caps'], MANUAL_CAPS), 'SESSION_SCHEMA', 'SESSION')
    for key in ('UI_activated', 'adapter_authorized', 'human_reviewed', 'independent_gold', 'semantic_labels_generated', 'training_approval'):
        _need(cohort[key] is False, 'SESSION_SCHEMA', 'SESSION')
    _need(_same(cohort['phase_order'], ['GEOMETRY', 'GEOMETRY_FROZEN', 'COVERAGE', 'COMPLETE_FROZEN'])
          and _same(cohort['input_pins'], [{'path': INPUT_PATHS[k], 'sha256': FROZEN_INPUTS[i][0], 'bytes': FROZEN_INPUTS[i][1]}
                    for k, i in (('internal_train', 1), ('inventory', 0))]), 'SESSION_SCHEMA', 'SESSION')
    _keys(cohort['public_guide'], 'sha256 text', 'SESSION_SCHEMA', 'SESSION')
    _need(_hash(_text(cohort['public_guide']['text'], 12000).encode('utf8')) == _digest(cohort['public_guide']['sha256']),
          'SESSION_SCHEMA', 'SESSION')
    paths, guide = _session_paths(n), _guide(n)
    expected_config = {'schema': 'EITS_NEXT_MANUAL_PLATE_GEOMETRY_CONFIG_1', 'session_id': SESSION_IDS[n],
        'port': 8423 + n, 'reviewer': 'fresh_m1c12_manual' if n == 0 else 'fresh_m1c14_manual' if n == 5 else 'fresh_m1c13_manual',
        'operator_tool': 'mcp__cua_repl', 'cohort_path': paths['cohort'], 'cohort_sha256': FROZEN_SESSIONS[n][0][0],
        'server_sha256': _six_pins(n)['server_sha256'], 'guide_path': DOCUMENT, 'guide_offset': guide['offset'],
        'guide_bytes': guide['bytes'], 'guide_sha256': guide['sha256'],
        'output_dir': str(PurePosixPath(paths['session']).parent), 'image_orientation_policy': 'absent_only_no_transform'}
    if n:
        key = 'registry_006' if n == 5 else 'registry_002_005'
        expected_config.update(campaign_path=INPUT_PATHS[key], campaign_sha256=approval['inputs'][key]['sha256'],
                               campaign_bytes=approval['inputs'][key]['bytes'])
    _need(_same(config, expected_config), 'SESSION_SCHEMA', 'SESSION')
    cards = cohort['cards']
    _need(type(cards) is list and len(cards) == 8, 'CAPACITY', 'SESSION')
    for i, card in enumerate(cards):
        sid = (SESSION_IDS[n], i)
        _keys(card, 'group_id image independent_gold opaque_id rights_ref role sample_id source source_license_key split_is_provisional training_permitted upstream_label_identity', 'SESSION_SCHEMA', 'SESSION', sid)
        row = selected[8 * n + i]
        _need(card['sample_id'] == row['sample_id'] and card['group_id'] == row['group_id']
              and re.fullmatch('candidate_component:[0-9a-f]{24}', card['group_id']) is not None
              and card['opaque_id'] == f'plate-geometry-{i + 1:02d}' and card['role'] == 'internal_train'
              and card['source'] == 'staged_local_source_v1' and card['source_license_key'] == 'vn_plate_roboflow_v2'
              and card['split_is_provisional'] is True and card['training_permitted'] is False
              and card['independent_gold'] is False, 'SELECTION_MISMATCH', 'SELECTION', sid)
        _need(_same(card['rights_ref'], {'claim_only': True, 'inventory_path': INPUT_PATHS['inventory'],
                    'inventory_sha256': FROZEN_INPUTS[0][0], 'source_license_key': 'vn_plate_roboflow_v2'}),
              'PROVENANCE', 'SESSION', sid)
        image, label = card['image'], card['upstream_label_identity']
        _keys(image, 'EXIF_orientation bytes format height mode mtime_ns orientation_policy path sha256 width', 'SESSION_SCHEMA', 'SESSION', sid)
        _keys(label, 'bytes exposed_in_UI mtime_ns path payload_values_projected sha256', 'SESSION_SCHEMA', 'SESSION', sid)
        w, h = _int(image['width'], 1, 8192), _int(image['height'], 1, 8192)
        _need(w * h <= CAPS['original_pixels'] and w == row['width'] and h == row['height']
              and image['format'] == 'JPEG' and image['mode'] == 'RGB' and image['EXIF_orientation'] is None
              and image['orientation_policy'] == 'absent_only_no_transform' and label['exposed_in_UI'] is False
              and label['payload_values_projected'] is False, 'SESSION_SCHEMA', 'SESSION', sid)
        for key, identity in (('image', image), ('upstream_label', label)):
            pin = approval['raw_sources'][8 * n + i][key]
            for field in ('path', 'sha256', 'bytes', 'mtime_ns'):
                _need(_same(identity[field], pin[field]), 'PIN', 'NATIVE', sid)
        _need(image['path'] == row['image_path'] and image['sha256'] == row['image_sha256']
              and image['bytes'] == row['image_bytes'] and label['path'] == row['label_path'], 'SELECTION_MISMATCH', 'SELECTION', sid)
    _need(sum(c['image']['bytes'] for c in cards) == cohort['source_image_bytes']
          and sum(c['upstream_label_identity']['bytes'] for c in cards) == cohort['upstream_label_bytes'], 'SELECTION_MISMATCH', 'SELECTION')
    return cards, config


def _request_base(request, card, seen):
    value = _text(request['request_id'], 36)
    try:
        parsed = UUID(value)
    except ValueError:
        raise UnionHold('UUID', 'SESSION') from None
    _need(str(parsed) == value and parsed.version == 4 and value not in seen, 'UUID', 'SESSION')
    seen.add(value)
    _need(request['opaque_id'] == card['opaque_id'] and request['displayed'] is True, 'SESSION_SCHEMA', 'SESSION')
    _digest(request['nonce'])
    _int(request['elapsed_ms'])
    _text(request['note'])


def _bbox(value, width, height):
    _need(type(value) is list and len(value) == 4, 'SESSION_SCHEMA', 'SESSION')
    for i, bound in enumerate((width, height, width, height)):
        _int(value[i], 0, bound)
    _need(value[0] < value[2] and value[1] < value[3], 'SESSION_SCHEMA', 'SESSION')
    return value


def _contained(inner, outer):
    return outer[0] <= inner[0] < inner[2] <= outer[2] and outer[1] <= inner[1] < inner[3] <= outer[3]


def _intersection(a, b):
    return max(a[0], b[0]) < min(a[2], b[2]) and max(a[1], b[1]) < min(a[3], b[3])


def _geometry(request, card, seen):
    _keys(request, 'request_id opaque_id nonce displayed vehicle_roi plates ignore_regions disposition note elapsed_ms', 'SESSION_SCHEMA', 'SESSION')
    _request_base(request, card, seen)
    w, h, vehicle = card['image']['width'], card['image']['height'], request['vehicle_roi']
    _need(request['disposition'] in ('recorded', 'no_vehicle_context', 'vehicle_ambiguous', 'budget_cutoff'), 'SESSION_SCHEMA', 'SESSION')
    if vehicle is not None:
        _keys(vehicle, 'vehicle_id bbox visibility note', 'SESSION_SCHEMA', 'SESSION')
        _need(vehicle['vehicle_id'] == 'vehicle-1' and vehicle['visibility'] in ('full_visible', 'partial_visible', 'ambiguous'), 'SESSION_SCHEMA', 'SESSION')
        _bbox(vehicle['bbox'], w, h)
        _text(vehicle['note'])
    plates, ignores = request['plates'], request['ignore_regions']
    _need(type(plates) is list and len(plates) <= 2 and type(ignores) is list and len(ignores) <= 8, 'CAPACITY', 'SESSION')
    _need(vehicle is not None or (not plates and not ignores), 'SESSION_SCHEMA', 'SESSION')
    if request['disposition'] == 'recorded':
        _need(vehicle is not None and vehicle['visibility'] in ('full_visible', 'partial_visible'), 'SESSION_SCHEMA', 'SESSION')
    if request['disposition'] == 'no_vehicle_context':
        _need(vehicle is None and not plates and not ignores, 'SESSION_SCHEMA', 'SESSION')
    identifiers = set()
    for p in plates:
        _keys(p, 'plate_id bbox bbox_extent parent_vehicle_id association_status association_reason corner_status corners corner_reason note', 'SESSION_SCHEMA', 'SESSION')
        _need(p['plate_id'] in ('plate-1', 'plate-2') and p['plate_id'] not in identifiers, 'SESSION_SCHEMA', 'SESSION')
        identifiers.add(p['plate_id'])
        box = _bbox(p['bbox'], w, h)
        _need(_intersection(box, vehicle['bbox']) and p['bbox_extent'] in ('complete_outer_plate', 'visible_part_only', 'ambiguous'), 'SESSION_SCHEMA', 'SESSION')
        if p['association_status'] == 'confirmed':
            _need(p['parent_vehicle_id'] == 'vehicle-1' and p['association_reason'] == 'not_applicable', 'SESSION_SCHEMA', 'SESSION')
        else:
            _need(p['association_status'] == 'unknown' and p['parent_vehicle_id'] is None
                  and p['association_reason'] in ('ambiguous_vehicle', 'occlusion', 'insufficient_context', 'other_vehicle', 'budget_cutoff', 'unknown'), 'SESSION_SCHEMA', 'SESSION')
        _text(p['note'])
        if p['corner_status'] == 'observed':
            points = p['corners']
            _need(p['bbox_extent'] == 'complete_outer_plate' and p['corner_reason'] == 'not_applicable'
                  and type(points) is list and len(points) == 4, 'SESSION_SCHEMA', 'SESSION')
            for point in points:
                _need(type(point) is list and len(point) == 2, 'SESSION_SCHEMA', 'SESSION')
                _int(point[0], box[0], box[2])
                _int(point[1], box[1], box[3])
            _need(len({tuple(x) for x in points}) == 4 and points[0] == min(points, key=lambda x: (x[1], x[0])), 'SESSION_SCHEMA', 'SESSION')
            for j in range(4):
                a, b, c = points[j], points[(j + 1) % 4], points[(j + 2) % 4]
                _need((b[0] - a[0]) * (c[1] - b[1]) - (b[1] - a[1]) * (c[0] - b[0]) > 0, 'SESSION_SCHEMA', 'SESSION')
        else:
            _need(p['corner_status'] == 'unavailable' and p['corners'] is None
                  and p['corner_reason'] in ('blur', 'occlusion', 'partial_plate', 'too_small', 'ambiguous_border', 'other'), 'SESSION_SCHEMA', 'SESSION')
    identifiers = set()
    for r in ignores:
        _keys(r, 'ignore_id bbox reason note', 'SESSION_SCHEMA', 'SESSION')
        _need(type(r['ignore_id']) is str and re.fullmatch('ignore-[1-8]', r['ignore_id']) is not None
              and r['ignore_id'] not in identifiers, 'SESSION_SCHEMA', 'SESSION')
        identifiers.add(r['ignore_id'])
        _need(_intersection(_bbox(r['bbox'], w, h), vehicle['bbox'])
              and r['reason'] in ('unselected_vehicle', 'ambiguous_candidate', 'occlusion', 'unreviewed_region', 'budget_cutoff', 'other'), 'SESSION_SCHEMA', 'SESSION')
        _text(r['note'])


def _coverage(request, geometry, card, digest, seen):
    _keys(request, 'request_id opaque_id nonce displayed geometry_record_sha256 coverage negative_authorization outcome reason note elapsed_ms', 'SESSION_SCHEMA', 'SESSION')
    _request_base(request, card, seen)
    _need(request['geometry_record_sha256'] == digest and request['coverage'] in ('complete', 'partial', 'unknown')
          and request['negative_authorization'] in ('reviewed_background', 'withheld')
          and request['outcome'] in ('consistent', 'needs_rework')
          and request['reason'] in ('not_applicable', 'missing_vehicle', 'ambiguous_geometry', 'partial_inspection', 'budget_cutoff', 'unresolved_parent', 'other'), 'SESSION_SCHEMA', 'SESSION')
    if request['outcome'] == 'needs_rework':
        _need(request['coverage'] == 'unknown' and request['negative_authorization'] == 'withheld' and bool(request['note'].strip()), 'SESSION_SCHEMA', 'SESSION')
    if request['reason'] == 'other':
        _need(bool(request['note'].strip()), 'SESSION_SCHEMA', 'SESSION')
    if geometry['vehicle_roi'] is None:
        reason = {'no_vehicle_context': 'missing_vehicle', 'vehicle_ambiguous': 'ambiguous_geometry', 'budget_cutoff': 'budget_cutoff'}.get(geometry['disposition'])
        _need(request['coverage'] == 'unknown' and request['negative_authorization'] == 'withheld' and request['reason'] == reason, 'SESSION_SCHEMA', 'SESSION')
    if request['negative_authorization'] == 'reviewed_background':
        _need(geometry['disposition'] == 'recorded' and geometry['vehicle_roi'] is not None
              and geometry['vehicle_roi']['visibility'] in ('full_visible', 'partial_visible')
              and request['coverage'] == 'complete' and request['outcome'] == 'consistent' and request['reason'] == 'not_applicable'
              and all(p['association_status'] == 'confirmed' and p['bbox_extent'] == 'complete_outer_plate' for p in geometry['plates']), 'SESSION_SCHEMA', 'SESSION')


def _provenance(value, card, config, n):
    _keys(value, 'reviewer operator_tool agent_manual_through_UI human_reviewed independent_gold received_utc cohort_card pins', 'PROVENANCE', 'SESSION')
    _need(value['reviewer'] == config['reviewer'] and value['operator_tool'] == config['operator_tool']
          and value['agent_manual_through_UI'] is True and value['human_reviewed'] is False
          and value['independent_gold'] is False and _same(value['cohort_card'], card)
          and _same(value['pins'], _six_pins(n)), 'PROVENANCE', 'SESSION')
    _utc(value['received_utc'])


def _journal(raw, cards, config, n, budget):
    if n == 4:
        _need(raw == b'', 'UNEXPECTED_INCOMPLETE', 'SESSION')
        return (), (), (), (), ()
    lines = raw.splitlines(keepends=True)
    _need(len(raw) <= CAPS['journal_bytes'] and all(len(line) <= CAPS['journal_line_bytes'] for line in lines), 'CAPACITY', 'SESSION')
    _need(len(lines) >= 18, 'UNEXPECTED_INCOMPLETE', 'SESSION')
    _need(len(lines) == raw.count(b'\n') == 18, 'JOURNAL_ORDER', 'SESSION')
    rows = [_json(line, budget) for line in lines]
    _need(all(_canonical(row) == line for row, line in zip(rows, lines)), 'JOURNAL_ORDER', 'SESSION')
    g, c, gd, cd, seen = [], [], [], [], set()
    for i in range(8):
        row = rows[i]
        _keys(row, 'kind body geometry_record_sha256', 'JOURNAL_ORDER', 'SESSION')
        b = row['body']
        _keys(b, 'schema session_id card_index request provenance', 'SESSION_SCHEMA', 'SESSION')
        _need(row['kind'] == 'GEOMETRY' and b['schema'] == 'EITS_NEXT_MANUAL_PLATE_GEOMETRY_RECORD_1'
              and b['session_id'] == SESSION_IDS[n] and _int(b['card_index'], 0, 7) == i, 'JOURNAL_ORDER', 'SESSION')
        try:
            _geometry(b['request'], cards[i], seen)
            _provenance(b['provenance'], cards[i], config, n)
        except UnionHold as e:
            raise UnionHold(e.code, e.phase, (SESSION_IDS[n], i)) from None
        digest = _hash(_canonical(b))
        _need(row['geometry_record_sha256'] == digest, 'FREEZE', 'SESSION')
        g.append(b)
        gd.append(digest)
    f, t = FREEZES[n]
    _need(_hash(_canonical(g)) == f, 'FREEZE', 'SESSION')
    _need(_same(rows[8], {'schema': 'EITS_NEXT_MANUAL_PLATE_GEOMETRY_FREEZE_1', 'kind': 'GEOMETRY_FROZEN',
          'session_id': SESSION_IDS[n], 'count': 8, 'ordered_records': [{'opaque_id': cards[i]['opaque_id'],
          'geometry_record_sha256': gd[i]} for i in range(8)], 'geometry_freeze_sha256': f}), 'FREEZE', 'SESSION')
    for i in range(8):
        row = rows[i + 9]
        _keys(row, 'kind body coverage_record_sha256', 'JOURNAL_ORDER', 'SESSION')
        b = row['body']
        _keys(b, 'schema session_id card_index geometry_freeze_sha256 request provenance', 'SESSION_SCHEMA', 'SESSION')
        _need(row['kind'] == 'COVERAGE' and b['schema'] == 'EITS_NEXT_MANUAL_PLATE_COVERAGE_RECORD_1'
              and b['session_id'] == SESSION_IDS[n] and _int(b['card_index'], 0, 7) == i and b['geometry_freeze_sha256'] == f,
              'JOURNAL_ORDER', 'SESSION')
        try:
            _coverage(b['request'], g[i]['request'], cards[i], gd[i], seen)
            _provenance(b['provenance'], cards[i], config, n)
        except UnionHold as e:
            raise UnionHold(e.code, e.phase, (SESSION_IDS[n], i)) from None
        digest = _hash(_canonical(b))
        _need(row['coverage_record_sha256'] == digest, 'FREEZE', 'SESSION')
        c.append(b)
        cd.append(digest)
    _need(len(seen) == 16 and _hash(_canonical({'geometry_freeze_sha256': f, 'coverage_records': c})) == t, 'FREEZE', 'SESSION')
    _need(_same(rows[17], {'schema': 'EITS_NEXT_MANUAL_PLATE_COMPLETE_FREEZE_1', 'kind': 'COMPLETE_FROZEN',
          'session_id': SESSION_IDS[n], 'count': 8, 'geometry_freeze_sha256': f,
          'ordered_records': [{'opaque_id': cards[i]['opaque_id'], 'coverage_record_sha256': cd[i]} for i in range(8)],
          'complete_freeze_sha256': t}), 'FREEZE', 'SESSION')
    return tuple(g), tuple(c), tuple(gd), tuple(cd), tuple(rows)


def _embedded_pin(pin, actual):
    # Historical receipts use four closed native pin spellings, without ctime.
    forms = ({'path', 'sha256', 'bytes', 'mtime_ns'},
             {'path', 'sha256', 'bytes', 'mtime_ns', 'mode', 'uid', 'nlink'},
             {'path', 'sha256', 'bytes', 'mtime_ns', 'mode_octal', 'uid', 'nlink'},
             {'path', 'sha256', 'bytes', 'mtime_ns', 'mode_octal', 'uid', 'nlink', 'device', 'inode'})
    _need(type(pin) is dict and set(pin) in forms, 'PIN', 'SESSION')
    for k, v in pin.items():
        target = {'device': 'dev', 'inode': 'ino'}.get(k, k)
        wanted = oct(actual['mode']) if k == 'mode_octal' else actual[target]
        _need(_same(v, wanted), 'PIN', 'SESSION')


def _embedded_records(records, raw, descriptor, budget, modern=False):
    keys = ('session', 'journal', 'rejections', 'terminal') if modern else ('session', 'journal', 'terminal')
    _need(type(records) is list and len(records) == len(keys), 'SESSION_SCHEMA', 'SESSION')
    for record, key in zip(records, keys):
        text_key = 'raw_utf8' if modern else 'raw_text'
        _keys(record, ('parsed', 'pin', text_key), 'SESSION_SCHEMA', 'SESSION')
        _embedded_pin(record['pin'], descriptor[key])
        _need(type(record[text_key]) is str and record[text_key].encode('utf8') == raw[key], 'PIN', 'SESSION')
        parsed = ([_json(line, budget) for line in raw[key].splitlines(keepends=True)]
                  if key in ('journal', 'rejections') else _json(raw[key], budget))
        _need(_same(record['parsed'], parsed), 'SESSION_SCHEMA', 'SESSION')


def _closure_records(n, raw, descriptor, evidence, budget):
    if n == 0:
        _keys(evidence, 'schema status session_id provenance artifacts input_pins guide_span geometry_freeze_sha256 complete_freeze_sha256 counts timing card_ledger independent_metadata_review disposition', 'SESSION_SCHEMA', 'SESSION')
        _need(evidence['schema'] == 'EITS_NEXT_MANUAL_PLATE_GEOMETRY_SUMMARY_1'
              and evidence['status'] == 'CLOSED_METADATA_REVIEWED' and evidence['session_id'] == SESSION_IDS[n]
              and _same(evidence['input_pins'], _six_pins(n)) and _same(evidence['guide_span'], _guide(n)), 'SESSION_SCHEMA', 'SESSION')
        _need(type(evidence['artifacts']) is list and len(evidence['artifacts']) == 3, 'SESSION_SCHEMA', 'SESSION')
        for pin, key in zip(evidence['artifacts'], ('session', 'journal', 'terminal')):
            _embedded_pin(pin, descriptor[key])
        _need(evidence['geometry_freeze_sha256'] == FREEZES[n][0] and evidence['complete_freeze_sha256'] == FREEZES[n][1], 'FREEZE', 'SESSION')
        return
    if n == 5:
        _keys(evidence, 'accepted_journal_rows closed_files complete_freeze_sha256 counts created_unix_ns geometry_freeze_sha256 independent_metadata_review input_pins operator_context phase_flags qualification rejected_attempts root_QA_count_correction schema semantic_submissions session_id status tool_evidence', 'SESSION_SCHEMA', 'SESSION')
        _need(evidence['schema'] == 'EITS_NEXT_MANUAL_PLATE_CLOSED_SESSION_RECEIPT_2'
              and evidence['status'] == 'CLOSED_COMPLETE_METADATA_REVIEWED'
              and evidence['qualification'] == 'CLOSED_AGENT_MANUAL_SESSION_METADATA_ONLY'
              and evidence['session_id'] == SESSION_IDS[n] and type(evidence['accepted_journal_rows']) is int
              and evidence['accepted_journal_rows'] == 18 and type(evidence['semantic_submissions']) is int
              and evidence['semantic_submissions'] == 16 and evidence['geometry_freeze_sha256'] == FREEZES[n][0]
              and evidence['complete_freeze_sha256'] == FREEZES[n][1], 'SESSION_SCHEMA', 'SESSION')
        _need(_same(evidence['root_QA_count_correction'], {'actual_field': 'corner_status',
              'correct_observed_corners': 6, 'original_field_used': 'corners_status', 'original_observed_corners': 0,
              'other_canonical_schema_pin_UUID_freeze_terminal_checks_unchanged': True, 'unavailable_corners': 1}), 'SESSION_SCHEMA', 'SESSION')
        _embedded_records(evidence['closed_files'], raw, descriptor, budget, modern=True)
        tool = evidence['tool_evidence']['closed_tool']
    else:
        _need(type(evidence['sessions']) is list and len(evidence['sessions']) == 4, 'SESSION_SCHEMA', 'SESSION')
        entry = evidence['sessions'][n - 1]
        _need(entry['session_id'] == SESSION_IDS[n] and entry['status'] == ('CLOSED_ON_UI_REJECTION_INCOMPLETE' if n == 4 else 'CLOSED_COMPLETE_FROZEN')
              and type(entry['closed_tool_exit_code']) is int and entry['closed_tool_exit_code'] == 0
              and entry['no_positive_or_background_target_promotion'] is True, 'SESSION_SCHEMA', 'SESSION')
        _embedded_records(entry['actual_records'], raw, descriptor, budget)
        tool = entry['tool_closed']
        if n == 4:
            report = entry['operator_report']
            _need(report['evidence_basis'] == 'AGENT_REPORT_OF_CUA_TOOL_RESULT_NO_DURABLE_REQUEST_RECEIPT'
                  and type(report['attempted_geometry_saves']) is int and report['attempted_geometry_saves'] == 1
                  and report['accepted_geometry'] == report['accepted_coverage'] == report['retries'] == 0
                  and report['unaccepted_draft_is_not_a_label'] is True and entry['server_failed_flag'] is False
                  and entry['server_complete_flag'] is False, 'SESSION_SCHEMA', 'SESSION')
    _keys(tool, 'chunk_id exit_code original_token_count output wall_time_seconds', 'SESSION_SCHEMA', 'SESSION')
    _need(tool['chunk_id'] == CLOSED_CHUNKS[n] and type(tool['exit_code']) is int and tool['exit_code'] == 0
          and type(tool['output']) is str, 'SESSION_SCHEMA', 'SESSION')
    output = _json(tool['output'].encode('utf8'), budget)
    complete = n != 4
    _need(_same(output, {'status': 'STOPPED_FROZEN', 'phase': 'COMPLETE_FROZEN' if complete else 'GEOMETRY',
          'geometry_cards': 8 if complete else 0, 'coverage_cards': 8 if complete else 0,
          'complete': complete, 'journal_sha256': _hash(raw['journal']), 'human_reviewed': False, 'independent_gold': False}), 'TERMINAL', 'SESSION')


def _closed_session(raw, cards, config, n, descriptor, evidence, geometry, coverage, budget):
    session, terminal = _json(raw['session'], budget), _json(raw['terminal'], budget)
    _keys(session, 'caps created_utc fresh_only_no_resume human_reviewed independent_gold operator_tool pins reviewer schema session_id training_authorized', 'SESSION_SCHEMA', 'SESSION')
    _need(session['schema'] == 'EITS_NEXT_MANUAL_PLATE_GEOMETRY_SESSION_1' and session['session_id'] == SESSION_IDS[n]
          and session['reviewer'] == config['reviewer'] and session['operator_tool'] == config['operator_tool']
          and _same(session['caps'], MANUAL_CAPS) and _same(session['pins'], _six_pins(n))
          and session['fresh_only_no_resume'] is True and session['human_reviewed'] is False
          and session['independent_gold'] is False and session['training_authorized'] is False, 'SESSION_SCHEMA', 'SESSION')
    start = _utc(session['created_utc'])
    names = 'actual_journal_bytes actual_journal_sha256 complete complete_freeze_sha256 coverage_cards failed geometry_cards geometry_freeze_sha256 human_reviewed independent_gold phase pins schema session_id stopped_utc tracked_journal_sha256 training_authorized'.split()
    if n == 5:
        names.append('rejection_journal')
    _keys(terminal, names, 'TERMINAL', 'SESSION')
    complete = n != 4
    _need(terminal['schema'] == 'EITS_NEXT_MANUAL_PLATE_GEOMETRY_TERMINAL_1' and terminal['session_id'] == SESSION_IDS[n]
          and terminal['complete'] is complete and terminal['failed'] is False
          and terminal['phase'] == ('COMPLETE_FROZEN' if complete else 'GEOMETRY')
          and type(terminal['geometry_cards']) is int and terminal['geometry_cards'] == (8 if complete else 0)
          and type(terminal['coverage_cards']) is int and terminal['coverage_cards'] == (8 if complete else 0)
          and type(terminal['actual_journal_bytes']) is int and terminal['actual_journal_bytes'] == len(raw['journal'])
          and terminal['actual_journal_sha256'] == terminal['tracked_journal_sha256'] == _hash(raw['journal'])
          and terminal['geometry_freeze_sha256'] == FREEZES[n][0] and terminal['complete_freeze_sha256'] == FREEZES[n][1]
          and _same(terminal['pins'], _six_pins(n)) and terminal['human_reviewed'] is False
          and terminal['independent_gold'] is False and terminal['training_authorized'] is False, 'TERMINAL', 'SESSION')
    end = _utc(terminal['stopped_utc'])
    _need(start <= end, 'TERMINAL', 'SESSION')
    previous = start
    for body in (*geometry, *coverage):
        received = _utc(body['provenance']['received_utc'])
        _need(previous <= received <= end, 'PROVENANCE', 'SESSION')
        previous = received
    if n == 5:
        _need(raw['rejections'] == b'' and _same(terminal['rejection_journal'], {
              'actual_bytes': 0, 'actual_count': 0, 'actual_sha256': _hash(b''),
              'bounded_integrity_status': 'EXACT_TRACKED_BOUNDED', 'tracked_bytes': 0,
              'tracked_count': 0, 'tracked_sha256': _hash(b'')}), 'TERMINAL', 'SESSION')
    _closure_records(n, raw, descriptor, evidence, budget)
    return {'schema': 'EITS_NEXT_PLATE_UNION_SESSION_ACCOUNT_1', 'session_id': SESSION_IDS[n],
            'selection_start': n * 8, 'selected_cards': 8, 'accepted_journal_rows': 18 if complete else 0,
            'geometry_records': 8 if complete else 0, 'coverage_records': 8 if complete else 0,
            'auxiliary_freezes': 2 if complete else 0, 'rejection_journal_rows': 0 if n == 5 else None,
            'complete': complete, 'failed': False, 'phase': terminal['phase'],
            'geometry_freeze_sha256': FREEZES[n][0], 'complete_freeze_sha256': FREEZES[n][1],
            'OS_exit_evidence': 'SUMMARY_ONLY' if n == 0 else 'CLOSED_EXECUTION',
            'OS_exit_code': None if n == 0 else 0, 'tool_chunk_id': CLOSED_CHUNKS[n],
            'operator_reported_rejected_attempts': 1 if n == 4 else 0 if n == 5 else None,
            'rejected_request_payload_durable': False if n == 4 else True if n == 5 else None,
            'evidence_scope': 'CLOSED_METADATA_ONLY', 'source_actor': config['reviewer'],
            'human_reviewed': False, 'independent_gold': False}


def _transform(card, roi):
    x1, y1, x2, y2 = roi
    cw, ch = x2 - x1, y2 - y1
    if 192 * ch <= 128 * cw:
        rw, rh = 192, (2 * ch * 192 + cw) // (2 * cw)
    else:
        rw, rh = (2 * cw * 128 + ch) // (2 * ch), 128
    _need(1 <= rw <= 192 and 1 <= rh <= 128, 'TARGET_UNREPRESENTABLE', 'TARGET_PLAN')
    left, top = (192 - rw) // 2, (128 - rh) // 2
    return {'encoding': ENCODING, 'coordinate_space': 'RAW_SELECTED_VEHICLE_ROI',
            'raw_wh': [card['image']['width'], card['image']['height']], 'roi': list(roi),
            'crop_wh': [cw, ch], 'resized_wh': [rw, rh],
            'pads': [left, top, 192 - rw - left, 128 - rh - top],
            'scale_x': [rw, cw], 'scale_y': [rh, ch],
            'inverse_x': [x1, left, cw, rw], 'inverse_y': [y1, top, ch, rh],
            'anchors': [], 'negative_count': 0, 'corner_element_count': 0}


def _edge(point, transform):
    roi, (cw, ch), (rw, rh) = transform['roi'], transform['crop_wh'], transform['resized_wh']
    left, top = transform['pads'][:2]
    return (Fraction(left) + Fraction(point[0] - roi[0]) * rw / cw,
            Fraction(top) + Fraction(point[1] - roi[1]) * rh / ch)


def _closed_disjoint(footprint, rectangle):
    return (footprint[2] < rectangle[0] or footprint[0] > rectangle[2]
            or footprint[3] < rectangle[1] or footprint[1] > rectangle[3])


def _negative_cells(geometry, coverage, transform, seen):
    if coverage['negative_authorization'] != 'reviewed_background':
        return []
    _need(coverage['coverage'] == 'complete' and coverage['outcome'] == 'consistent'
          and coverage['reason'] == 'not_applicable', 'SESSION_SCHEMA', 'SESSION')
    roi, (cw, ch), (rw, rh) = transform['roi'], transform['crop_wh'], transform['resized_wh']
    left, top = transform['pads'][:2]
    exclusions = [p['bbox'] for p in geometry['plates']] + [r['bbox'] for r in geometry['ignore_regions']]
    cells = []
    for row in range(16):
        for col in range(24):
            x, y = 8 * col, 8 * row
            if not (left <= x and x + 8 <= left + rw and top <= y and y + 8 <= top + rh):
                continue
            footprint = (Fraction(roi[0]) + Fraction((x - left) * cw, rw),
                         Fraction(roi[1]) + Fraction((y - top) * ch, rh),
                         Fraction(roi[0]) + Fraction((x + 8 - left) * cw, rw),
                         Fraction(roi[1]) + Fraction((y + 8 - top) * ch, rh))
            if all(_closed_disjoint(footprint, rectangle) for rectangle in exclusions):
                _need((row, col) not in seen, 'TARGET_UNREPRESENTABLE', 'TARGET_PLAN')
                cells.append((row, col))
    return cells


def _plan(card, geometry, coverage, index):
    # Result: status, reason, complete transform or null, blocker or null, positives, negatives.
    if 32 <= index < 40:
        return ('HELD_INCOMPLETE_SESSION', 'incomplete_session_no_accepted_records', None, None, (), ())
    vehicle = geometry['vehicle_roi']
    if vehicle is None:
        special = index == 4
        return ('HELD_REWORK_NO_ROI' if special else 'HELD_NO_ROI',
                'unknown_needs_rework_missing_selected_roi' if special else 'no_selected_roi', None, None, (), ())
    if geometry['disposition'] != 'recorded' or vehicle['visibility'] not in ('full_visible', 'partial_visible'):
        return ('HELD_UNRELIABLE_ROI', 'unreliable_selected_roi', None, None, (), ())
    if coverage['outcome'] == 'needs_rework':
        return ('HELD_REWORK', 'coverage_needs_rework', None, None, (), ())
    try:
        # Arithmetic failure is delayed until the first plate's bbox/parent/containment checks.
        try:
            transform = _transform(card, vehicle['bbox'])
        except UnionHold:
            transform = None
        positive, seen = [], set()
        for p in geometry['plates']:
            _need(p['bbox_extent'] == 'complete_outer_plate', 'TARGET_INCOMPLETE_BBOX', 'TARGET_PLAN')
            _need(p['association_status'] == 'confirmed' and p['parent_vehicle_id'] == 'vehicle-1', 'TARGET_UNKNOWN_PARENT', 'TARGET_PLAN')
            _need(_contained(p['bbox'], vehicle['bbox'])
                  and (p['corners'] is None or all(vehicle['bbox'][0] <= q[0] <= vehicle['bbox'][2]
                        and vehicle['bbox'][1] <= q[1] <= vehicle['bbox'][3] for q in p['corners'])), 'TARGET_CROSSING_ROI', 'TARGET_PLAN')
            _need(transform is not None, 'TARGET_UNREPRESENTABLE', 'TARGET_PLAN')
            box = p['bbox']
            qx, qy = _edge((Fraction(box[0] + box[2], 2), Fraction(box[1] + box[3], 2)), transform)
            col, row = qx.numerator // (8 * qx.denominator), qy.numerator // (8 * qy.denominator)
            _need(0 <= col < 24 and 0 <= row < 16, 'TARGET_UNREPRESENTABLE', 'TARGET_PLAN')
            offsets = []
            if p['corner_status'] == 'observed':
                for point in p['corners']:
                    px, py = _edge(point, transform)
                    dx, dy = (px - (8 * col + 4)) / 8, (py - (8 * row + 4)) / 8
                    _need(-Fraction(47, 2) <= dx <= Fraction(47, 2)
                          and -Fraction(31, 2) <= dy <= Fraction(31, 2), 'TARGET_UNREPRESENTABLE', 'TARGET_PLAN')
                    offsets.extend((dx, dy))
            _need((row, col) not in seen, 'TARGET_COLLISION', 'TARGET_PLAN')
            seen.add((row, col))
            positive.append((row, col, tuple(offsets)))
            transform['anchors'].append({'plate_id': p['plate_id'], 'row': row, 'col': col, 'corner_status': p['corner_status']})
        _need(transform is not None, 'TARGET_UNREPRESENTABLE', 'TARGET_PLAN')
        negative = _negative_cells(geometry, coverage, transform, seen)
        transform['negative_count'] = len(negative)
        transform['corner_element_count'] = sum(len(p[2]) for p in positive)
        if not positive and not negative:
            legacy = index in (3, 5)
            return ('HELD_ZERO_SUPERVISION', 'partial_withheld_no_observed_plate' if legacy else 'zero_supervision',
                    transform, None, (), ())
        return ('SUPERVISED_DEVELOPMENT_ONLY', 'confirmed_manual_plate_partial_masks', transform, None,
                tuple(positive), tuple(negative))
    except UnionHold as e:
        if e.code not in BLOCKERS:
            raise
        return ('BLOCKED_TARGET', 'unrepresentable_manual_target', None, e.code, (), ())


def _first_parity(plans):
    for index in range(8):
        status, reason, transform, blocker, positive, negative = plans[index]
        _need(blocker is None and tuple((p[0], p[1]) for p in positive) == FIRST_ANCHORS[index]
              and len(negative) == FIRST_NEGATIVES[index] and sum(len(p[2]) for p in positive) == FIRST_CORNERS[index],
              'TARGET_PARITY', 'TARGET_PLAN', (SESSION_IDS[0], index))
        if index == 4:
            _need(transform is None and status == 'HELD_REWORK_NO_ROI'
                  and reason == 'unknown_needs_rework_missing_selected_roi', 'TARGET_PARITY', 'TARGET_PLAN', (SESSION_IDS[0], index))
        else:
            _need(transform is not None and transform['resized_wh'] == [FIRST_RESIZE[index], 128]
                  and tuple(transform['pads'][::2]) == FIRST_PADS[index], 'TARGET_PARITY', 'TARGET_PLAN', (SESSION_IDS[0], index))
            if index in (3, 5):
                _need(status == 'HELD_ZERO_SUPERVISION' and reason == 'partial_withheld_no_observed_plate',
                      'TARGET_PARITY', 'TARGET_PLAN', (SESSION_IDS[0], index))


def _union_provenance(card, n, i):
    return {'schema': 'EITS_NEXT_PLATE_UNION_PROVENANCE_1', 'selection_id': [SESSION_IDS[n], i],
            'source_image_sha256': card['image']['sha256'], 'upstream_label_sha256': card['upstream_label_identity']['sha256'],
            'cohort_sha256': FROZEN_SESSIONS[n][0][0], 'manual_config_sha256': FROZEN_SESSIONS[n][1][0],
            'manual_server_sha256': _six_pins(n)['server_sha256'], 'geometry_freeze_sha256': FREEZES[n][0],
            'complete_freeze_sha256': FREEZES[n][1], 'agent_manual_through_UI': True,
            'human_reviewed': False, 'independent_gold': False, 'added_target_road': False,
            'semantic_labels_generated_by_adapter': False}


def _selection_json(selection):
    result = {}
    for f in fields(UnionSelection):
        v = getattr(selection, f.name)
        result[f.name] = _json(v) if type(v) is bytes else v
    return result


def _make_admission(approval_sha, source_sha, selections, sessions, accounts):
    _need(len(selections) == 48 and len(sessions) == len(accounts) == 6, 'CAPACITY', 'FINAL_GUARD')
    _need(all(s.selection_index == i and s.session_id == SESSION_IDS[i // 8] and s.card_index == i % 8
              for i, s in enumerate(selections))
          and all(s.session_id == SESSION_IDS[n] for n, s in enumerate(sessions)), 'SELECTION_MISMATCH', 'SELECTION')
    return UnionAdmission(approval_sha, source_sha, PAIR, SCOPED, tuple(selections), tuple(sessions),
          _canonical([_selection_json(s) for s in selections]), _canonical(accounts),
          'HOLD_REQUIRED' if any(s.target_blocking_code is not None for s in selections) else 'PLANNABLE')


def _metadata_sources(data, approval, budget):
    parsed = {key: _json(data[key], budget) for key in (
        'legacy_adapter_approval', 'legacy_target_receipt', 'graph_config', 'preprocessing_config',
        'model_training_config', 'summary_001', 'registry_002_005', 'progress_002_005', 'registry_006', 'receipt_006')}
    legacy = parsed['legacy_adapter_approval']
    _keys(legacy, 'schema status revision project_root contract adapter_source inputs phase_flags')
    _need(legacy['schema'] == 'EITS_NEXT_PLATE_LOCALIZATION_ADAPTER_APPROVAL_1' and legacy['status'] == 'ADAPTER_ONLY_APPROVED'
          and legacy['revision'] == 'M1C12T1' and legacy['project_root'] == str(PROJECT), 'JSON_SCHEMA', 'JSON')
    receipt = parsed['legacy_target_receipt']
    _keys(receipt, 'schema status revision project_root pid started_ns approval source contract inputs phase_flags call_count model_calls loss_calls optimizer_steps inference_calls independent_gold quality_qualified input_pixels_persisted guards_are_point_in_time adapter_elapsed_ns runtime_versions card_ledger tensor_metadata counts target_artifact input_pins_unchanged source_and_approval_unchanged package_model_and_loss_not_imported recorded_ns utility_elapsed_ns')
    _need(receipt['schema'] == 'EITS_NEXT_PLATE_LOCALIZATION_TARGET_RECEIPT_1'
          and receipt['status'] == 'TARGET_RETURNED_UNREVIEWED' and receipt['revision'] == 'M1C12T1'
          and receipt['project_root'] == str(PROJECT) and receipt['independent_gold'] is False
          and receipt['quality_qualified'] is False and type(receipt['tensor_metadata']) is list
          and len(receipt['tensor_metadata']) == 8, 'JSON_SCHEMA', 'JSON')
    graph = parsed['graph_config']
    plate = [g for g in graph['graphs'] if g['id'] == 'plate_roi128x192']
    channels = ['plate_heatmap', 'corner1_dx', 'corner1_dy', 'corner2_dx', 'corner2_dy',
                'corner3_dx', 'corner3_dy', 'corner4_dx', 'corner4_dy', 'readability']
    _need(graph['revision'] == 'R6-ANALYTIC-P2' and len(plate) == 1
          and _same(plate[0]['input']['shape_chw'], [3, 128, 192])
          and len(plate[0]['outputs']) == 1 and plate[0]['outputs'][0]['id'] == 'corners'
          and _same(plate[0]['outputs'][0]['shape_chw'], [10, 16, 24])
          and _same(plate[0]['outputs'][0]['channels'], channels)
          and plate[0]['layers'][-1]['activation'] == 'none' and plate[0]['layers'][-1]['requant'] is False)
    preprocess, training = parsed['preprocessing_config'], parsed['model_training_config']
    _need(preprocess['schema'] == 'EITS_NEXT_PREPROCESS_1' and preprocess['revision'] == 'P0'
          and _same(preprocess['graphs']['plate_roi128x192'], {'target_hw': [128, 192], 'channels': 3, 'color': 'RGB'})
          and training['numeric_mode'] == 'FP32_BASELINE' and training['batch_norm'] is False
          and training['approval_gates']['training_authorized'] is False
          and training['approval_gates']['production_export_authorized'] is False)
    registry = parsed['registry_002_005']
    _keys(registry, 'base_guide guide input_pins phase_flags prior_adapter prior_cohort prior_server revision schema selection sessions status totals')
    _need(_same(registry['base_guide'], _guide(0)) and _same(registry['guide'], _guide(1))
          and type(registry['sessions']) is list and len(registry['sessions']) == 4)
    newer = parsed['registry_006']
    _keys(newer, 'guide input_pins phase_flags prior_inputs revision schema selection session status totals')
    expected_guide = {'path': DOCUMENT,
        'contract': {'bytes': 15953, 'offset': 97820, 'sha256': GUIDES[2][2]},
        'legacy_prefix': {'bytes': 97820, 'sha256': 'c623cfa4eb6b01c8be8c5ae679a827de9d077a2fca110dc4cd244f328fae60d3'},
        'legacy_spans': [{k: v for k, v in _guide(n).items() if k != 'path'} for n in (0, 1)],
        'public': {'bytes': 4028, 'offset': 113773, 'sha256': '0b372cf184510d8e62e130d3495d99809b02de1b461c12da76b6dd581fbe0227'},
        'whole': {'bytes': 117801, 'mode_octal': '0o644', 'mtime_ns': HISTORICAL['prefix_mtime_ns'],
                  'nlink': 1, 'sha256': HISTORICAL['prefix_sha256'], 'uid': 501}}
    _need(_same(newer['guide'], expected_guide))
    document = data['document_current']
    _need(_hash(document[:97820]) == expected_guide['legacy_prefix']['sha256']
          and _hash(document[113773:117801]) == expected_guide['public']['sha256'], 'PIN', 'NATIVE')
    for r in (registry, newer):
        _need(_same(r['phase_flags'], {k: False for k in ('UI_activated', 'adapter_authorized', 'added_target_road',
              'human_reviewed', 'independent_gold', 'semantic_labels_generated', 'training_approval')}))
    available = {p['path']: p for p in approval['inputs'].values()}
    for d in approval['sessions']:
        available.update({d[k]['path']: d[k] for k in ('cohort', 'manual_config', 'session', 'journal', 'terminal')})
    for pin in newer['prior_inputs']:
        _need(pin['path'] in available, 'PIN', 'NATIVE')
        _embedded_pin(pin, available[pin['path']])
    return parsed


def _registry_sessions(metadata, all_cards, configs):
    descriptors = metadata['registry_002_005']['sessions'] + [metadata['registry_006']['session']]
    for n, d in enumerate(descriptors, 1):
        cards, config = all_cards[n], configs[n]
        expected = {'cohort_bytes': FROZEN_SESSIONS[n][0][1], 'cohort_path': _session_paths(n)['cohort'],
            'cohort_sha256': FROZEN_SESSIONS[n][0][0], 'config_path': _session_paths(n)['manual_config'],
            'group_ids': [c['group_id'] for c in cards], 'output_dir': config['output_dir'], 'port': config['port'],
            'public_opaque_ids': [c['opaque_id'] for c in cards], 'reviewer': config['reviewer'],
            'sample_ids': [c['sample_id'] for c in cards], 'selection_count': 8, 'selection_start': n * 8,
            'session_id': SESSION_IDS[n], 'source_image_bytes': sum(c['image']['bytes'] for c in cards),
            'upstream_label_bytes': sum(c['upstream_label_identity']['bytes'] for c in cards)}
        _need(_same(d, expected), 'SELECTION_MISMATCH', 'SELECTION')


def _legacy_plans(receipt, geometry, coverage, gd, cd, plans):
    _first_parity(plans)
    for i, row in enumerate(receipt['tensor_metadata']):
        _need(type(row['card_index']) is int and row['card_index'] == i and row['status'] == plans[i][0]
              and row['geometry_body_sha256'] == gd[i] and row['coverage_body_sha256'] == cd[i], 'TARGET_PARITY', 'TARGET_PLAN')
        if plans[i][0] == 'SUPERVISED_DEVELOPMENT_ONLY':
            _keys(row['tensors'], 'input values valid valid_pixels', 'TARGET_PARITY', 'TARGET_PLAN')
            for key, shape, dtype, size in (('input', [1, 3, 128, 192], 'float32', 294912),
                    ('values', [1, 10, 16, 24], 'float32', 15360), ('valid', [1, 10, 16, 24], 'bool', 3840),
                    ('valid_pixels', [128, 192], 'bool', 24576)):
                m = row['tensors'][key]
                _keys(m, 'shape dtype bytes sha256 contiguous finite', 'TARGET_PARITY', 'TARGET_PLAN')
                _need(_same(m['shape'], shape) and m['dtype'] == dtype and type(m['bytes']) is int
                      and m['bytes'] == size and m['contiguous'] is True and m['finite'] is True,
                      'TARGET_PARITY', 'TARGET_PLAN')
                _digest(m['sha256'])
        else:
            _need(row['tensors'] is None, 'TARGET_PARITY', 'TARGET_PLAN')


def _admit_internal(approval_path):
    files, budget = _Files(), _JSONBudget()
    approval, approval_sha, data, session_raws = _approval(files, approval_path, budget)
    selected = _selection(data, budget)
    metadata = _metadata_sources(data, approval, budget)
    all_cards, configs, records, accounts, sessions = [], [], [], [], []
    for n, raw in enumerate(session_raws):
        cards, config = _cohort(raw, n, selected, approval, budget)
        g, c, gd, cd, rows = _journal(raw['journal'], cards, config, n, budget)
        evidence = metadata['summary_001' if n == 0 else 'receipt_006' if n == 5 else 'progress_002_005']
        account = _closed_session(raw, cards, config, n, approval['sessions'][n], evidence, g, c, budget)
        all_cards.append(cards)
        configs.append(config)
        records.append((g, c, gd, cd))
        accounts.append(account)
        sessions.append(UnionSession(SESSION_IDS[n], raw['session'], raw['journal'], raw['rejections'], raw['terminal'], _canonical(account)))
    _registry_sessions(metadata, all_cards, configs)
    flat = [c for block in all_cards for c in block]
    _need(len({c['group_id'] for c in flat}) == len({c['image']['sha256'] for c in flat}) == 48
          and len({p[k]['path'] for p in approval['raw_sources'] for k in ('image', 'upstream_label')}) == 96
          and sum(c['image']['bytes'] for c in flat) == 2019508
          and sum(c['upstream_label_identity']['bytes'] for c in flat) == 2530, 'SELECTION_MISMATCH', 'SELECTION')
    identities = [{'session_id': SESSION_IDS[n], 'card_index': i, 'opaque_id': c['opaque_id'],
                   'sample_id': c['sample_id'], 'group_id': c['group_id']}
                  for n, block in enumerate(all_cards) for i, c in enumerate(block)]
    _need(_pair_hash(identities) == SCOPED and sum(x['geometry_records'] for x in accounts) == 40
          and sum(x['geometry_records'] + x['coverage_records'] for x in accounts) == CAPS['accepted_semantic_records']
          and sum(x['auxiliary_freezes'] for x in accounts) == 10, 'SELECTION_MISMATCH', 'SELECTION')
    selections, plans = [], []
    for index, card in enumerate(flat):
        n, i = divmod(index, 8)
        g, c, gd, cd = records[n]
        plan = _plan(card, None if n == 4 else g[i]['request'], None if n == 4 else c[i]['request'], index)
        status, reason, transform, blocker, _, _ = plan
        plans.append(plan)
        selections.append(UnionSelection(index, SESSION_IDS[n], i, card['opaque_id'], card['sample_id'], card['group_id'],
            _canonical(card), 'HELD_INCOMPLETE_SESSION' if n == 4 else 'ACCEPTED_COMPLETE_SESSION',
            None if n == 4 else _canonical(g[i]), None if n == 4 else _canonical(c[i]),
            None if n == 4 else gd[i], None if n == 4 else cd[i], status, reason,
            None if transform is None else _canonical(transform), blocker, _canonical(_union_provenance(card, n, i))))
    _legacy_plans(metadata['legacy_target_receipt'], *records[0], plans)
    supervised = sum(p[0] == 'SUPERVISED_DEVELOPMENT_ONLY' for p in plans)
    _need(supervised <= 40 and supervised * 338688 <= CAPS['tensor_bytes'], 'CAPACITY', 'TARGET_PLAN')
    files.verify()
    admission = _make_admission(approval_sha, approval['adapter_source']['sha256'], selections, sessions, accounts)
    return admission, approval, files, tuple(plans), tuple(flat), metadata['legacy_target_receipt']


def _closed_failure(error):
    if isinstance(error, UnionHold):
        return UnionHold(error.code, error.phase, error.selection_id)
    if isinstance(error, (MemoryError, RecursionError)):
        return UnionHold('CAPACITY', 'JSON')
    return UnionHold('JSON_SCHEMA', 'JSON')


def admit_approved_plate_union(approval_path: str | Path = PROJECT / APPROVAL) -> UnionAdmission:
    """Admit and plan the fixed48 metadata; no pixel/ML imports or writes."""
    try:
        return _admit_internal(approval_path)[0]
    except Exception as error:
        failure = _closed_failure(error)
    # Raise outside the handler so raw internal exception contexts are not public.
    raise failure from None


def _load_gate(admission, approval):
    _need(approval['status'] == 'TARGET_ONLY_APPROVED', 'AUTHORIZATION', 'AUTHORIZATION')
    for s in admission.selections:
        if s.target_blocking_code is not None:
            raise UnionHold(s.target_blocking_code, 'TARGET_PLAN', (s.session_id, s.card_index))


def _runtime():
    # This is the sole dependency entry, after complete metadata and whole-output gates.
    import numpy as np
    from PIL import Image, __version__ as pillow_version
    import torch
    _need(platform.python_version() == RUNTIME['python'] and np.__version__ == RUNTIME['numpy']
          and torch.__version__.split('+')[0] == RUNTIME['torch'] and pillow_version == RUNTIME['Pillow'], 'RUNTIME_VERSION', 'DECODE')
    return np, Image, torch


def _materialize(raw, transform, positive, negative, runtime):
    np, Image, torch = runtime
    try:
        with Image.open(io.BytesIO(raw)) as image:
            _need(image.format == 'JPEG' and image.mode == 'RGB'
                  and image.size == tuple(transform['raw_wh']) and 274 not in image.getexif(), 'DECODE_PROFILE', 'DECODE')
            image.load()
            pixels = np.asarray(image, dtype=np.uint8)
            _need(pixels.shape == (transform['raw_wh'][1], transform['raw_wh'][0], 3), 'DECODE_PROFILE', 'DECODE')
            x1, y1, x2, y2 = transform['roi']
            crop = pixels[y1:y2, x1:x2].copy()
        del pixels, image
        cw, ch = transform['crop_wh']
        rw, rh = transform['resized_wh']
        left, top = transform['pads'][:2]
        _need(crop.shape == (ch, cw, 3), 'DECODE_PROFILE', 'DECODE')
        xs = ((2 * np.arange(rw, dtype=np.int64) + 1) * cw) // (2 * rw)
        ys = ((2 * np.arange(rh, dtype=np.int64) + 1) * ch) // (2 * rh)
        _need(bool(((xs >= 0) & (xs < cw)).all()) and bool(((ys >= 0) & (ys < ch)).all()), 'DECODE_PROFILE', 'DECODE')
        canvas = np.full((128, 192, 3), 128, dtype=np.uint8)
        canvas[top:top + rh, left:left + rw] = crop[ys[:, None], xs[None, :]]
        normalized = (canvas.astype(np.float32) - np.float32(128)) / np.float32(128)
        inputs = np.ascontiguousarray(normalized.transpose(2, 0, 1)[None])
        pixels_valid = np.zeros((128, 192), dtype=np.bool_)
        pixels_valid[top:top + rh, left:left + rw] = True
        values = np.zeros((1, 10, 16, 24), dtype=np.float32)
        valid = np.zeros((1, 10, 16, 24), dtype=np.bool_)
        for row, col in negative:
            valid[0, 0, row, col] = True
        for row, col, offsets in positive:
            values[0, 0, row, col], valid[0, 0, row, col] = np.float32(1), True
            if offsets:
                values[0, 1:9, row, col] = [np.float32(float(v)) for v in offsets]
                valid[0, 1:9, row, col] = True
        arrays = (inputs, values, valid, pixels_valid)
        _need(sum(a.nbytes for a in arrays) == 338688 and all(a.flags.c_contiguous for a in arrays)
              and bool(np.isfinite(inputs).all()) and bool(np.isfinite(values).all())
              and not bool(valid[:, 9].any()) and not bool(values[~valid].any())
              and int(valid[:, 0].sum()) == len(positive) + len(negative)
              and int(valid[:, 1:9].sum()) == sum(len(p[2]) for p in positive), 'DECODE_PROFILE', 'DECODE')
        return tuple(torch.from_numpy(a) for a in arrays)
    except UnionHold:
        raise
    except Exception:
        raise UnionHold('DECODE_PROFILE', 'DECODE') from None


def load_approved_plate_union(approval_path: str | Path = PROJECT / APPROVAL) -> tuple[tuple[UnionPlateCard, ...], UnionAdmission]:
    """Independently readmit; target-only/all-plannable gate precedes any decode."""
    try:
        admission, approval, files, plans, cards, legacy = _admit_internal(approval_path)
        _load_gate(admission, approval)
        files.verify()
        runtime = _runtime()
        result = []
        total = 0
        for index, (selection, plan, card) in enumerate(zip(admission.selections, plans, cards)):
            tensors = (None, None, None, None)
            if selection.target_status == 'SUPERVISED_DEVELOPMENT_ONLY':
                files.verify()
                pin = approval['raw_sources'][index]['image']
                raw = files.read(pin['path'], pin)
                try:
                    tensors = _materialize(raw, plan[2], plan[4], plan[5], runtime)
                    total += 338688
                    _need(total <= CAPS['tensor_bytes'], 'CAPACITY', 'DECODE')
                    if index < 8:
                        for key, tensor in zip(('input', 'values', 'valid', 'valid_pixels'), tensors):
                            _need(_hash(tensor.numpy().tobytes(order='C')) == legacy['tensor_metadata'][index]['tensors'][key]['sha256'],
                                  'TARGET_PARITY', 'DECODE', (selection.session_id, selection.card_index))
                except UnionHold as error:
                    raise UnionHold(error.code, error.phase, (selection.session_id, selection.card_index)) from None
                finally:
                    del raw
            result.append(UnionPlateCard(selection, *tensors))
        files.verify()
        _need(len(result) == 48, 'CAPACITY', 'FINAL_GUARD')
        return tuple(result), admission
    except Exception as error:
        failure = _closed_failure(error)
    raise failure from None
