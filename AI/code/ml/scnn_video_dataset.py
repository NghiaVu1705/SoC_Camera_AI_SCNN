"""Pinned native-video logical views; RAM only, no model or label inference.

Each window is an independent cold start. Exhaust or explicitly close iterators.
Random access is deliberately unsupported: it would hide reader lifetime/order.
"""
from __future__ import annotations

from dataclasses import asdict, dataclass
from fractions import Fraction
import hashlib
import io
import stat
from pathlib import Path

import numpy as np
from PIL import Image
import torch

from .data import DevelopmentIdentity, DevelopmentSample
from .losses import ClassTarget, CTCTarget, DenseTarget, OCR_ALPHABET, Supervision
from .model import FrameContext
from .preprocess import canonical_sha256, read_preprocess_contract
from .scnn_dataset import (AdapterSample, PROFILES, ROLES, _read, _path,
                           _strict_json, _need, _integer, _digest, _text,
                           _crop_p0, _coarse, _plate, _ocr_target)
from .scnn_source_resolver import SourceResolver, FIELDS, TOKENS, relative
from .scnn_video import PinnedVideoReader, MAX_WINDOW_FRAMES, MAX_VIDEO_BYTES, _rational

_CONTEXT = ('epoch', 'frame_id', 'pts_ns', 'expected_frame_step', 'max_gap_ns', 'reset_reason')
_CAPS = {'records': 256 * 1024**2, 'splits': 128 * 1024**2,
         'graphs': 16 * 1024**2, 'preprocessing': 1024**2,
         'decode_receipt': 16 * 1024**2, 'sources': 16 * 1024**2}


@dataclass(frozen=True)
class VideoSequencePlan:
    schema: str
    window_id: str
    group_id: str
    split: str
    start_frame: int
    stop_frame_exclusive: int
    record_indices: tuple[tuple[int, ...], ...]
    metadata_sha256: str

    @property
    def plan_sha256(self):
        return canonical_sha256(asdict(self))


class ScnnVideoDataset:
    """Config/records/windows are explicit and pinned, never discovered.

    config schema EITS_SCNN_VIDEO_DATASET_CONFIG_1 references records, splits,
    graphs, preprocessing, sources and decode_receipt. windows is a list with
    window_id/group_id/split/video_ref/pts_index/start_frame/stop_frame_exclusive,
    epoch/max_gap_ns/cold_start_reason/continuity_policy. Every native frame has
    one or more EITS_SCNN_VIDEO_ADAPTER_RECORD_1 logical views. The receipt binds
    each raw RGB digest to original video SHA, native index, PTS and dimensions.
    """
    def __init__(self, project, config_path, expected_config_sha256):
        self.project = Path(project).resolve()
        self.config_pin = {'path': config_path, 'sha256': expected_config_sha256}
        self.config = _strict_json(_read(self.project, self.config_pin, 1024**2))
        c = self.config
        _need(c.get('schema') == 'EITS_SCNN_VIDEO_DATASET_CONFIG_1'
              and c.get('training_authorized') is False, 'Dataset-only video config required')
        _need(type(c.get('profiles')) is list and c['profiles']
              and all(p in PROFILES for p in c['profiles']), 'Explicit known profiles required')
        payloads = {k: _read(self.project, c[k], cap) for k, cap in _CAPS.items()}
        read_preprocess_contract(_path(self.project, c['preprocessing']['path']),
                                 hashlib.sha256(payloads['preprocessing']).hexdigest())
        graphs = _strict_json(payloads['graphs'])
        shapes = {g['id']: tuple(g['input']['shape_chw']) for g in graphs['graphs']}
        _need(all(shapes.get(PROFILES[p][0]) == PROFILES[p][1] for p in c['profiles']),
              'Graph/preprocess profile shape mismatch')
        splits = _strict_json(payloads['splits'])
        _need(splits.get('schema') == 'EITS_SCNN_GROUP_SPLITS_1'
              and type(splits.get('groups')) is dict and splits['groups'], 'Explicit group map required')
        self.groups = splits['groups']
        _need(all(_text(g) and s in ROLES for g, s in self.groups.items()), 'Internal group roles required')
        self.source_resolver = SourceResolver(self.project, c['sources'])
        self.records = tuple(_strict_json(line) for line in payloads['records'].splitlines() if line.strip())
        _need(0 < len(self.records) <= 1000000, 'Bounded nonempty records required')
        receipt = _strict_json(payloads['decode_receipt'])
        _need(receipt.get('schema') == 'EITS_DSV2_VIDEO_CPU_RECEIPT_1'
              and receipt.get('status') == 'PASS_NATIVE_VIDEO_RAM_WINDOWS_ONLY' and receipt.get('inputs_unchanged') is True
              and receipt.get('owned_lifecycle_unknown') is False
              and receipt.get('reader_closed') is True and receipt.get('media_bytes_written') == 0,
              'Closed retained native decode receipt required')
        self.receipt_frames = receipt['frames']
        _need(type(self.receipt_frames) is list and 0 < len(self.receipt_frames) <= 1000000,
              'Bounded retained frame metadata required')
        self.windows = c.get('windows')
        _need(type(self.windows) is list and self.windows, 'Explicit native windows required')
        self._plans = self._validate()
        self._snapshot = self._metadata_sha()
        # Plans include the complete metadata binding, not only sample IDs.
        self._plans = tuple(VideoSequencePlan(p.schema, p.window_id, p.group_id, p.split,
                           p.start_frame, p.stop_frame_exclusive, p.record_indices,
                           self._snapshot) for p in self._plans)
        self.active = None
        self.poisoned = False
        self.last_reader_diagnostics = None
        self.retained_reader = None
        self.last_cleanup_errors = []
        self.verify_metadata()

    def _metadata_sha(self):
        return canonical_sha256({'config': self.config, 'config_pin': self.config_pin,
                                 'records': self.records, 'groups': self.groups,
                                 'receipt_frames': self.receipt_frames,
                                 'registry': self.source_resolver.registry})

    def verify_metadata(self):
        _need(self._metadata_sha() == self._snapshot, 'Video dataset memory drift')
        _read(self.project, self.config_pin, 1024**2)
        for key, cap in _CAPS.items():
            _read(self.project, self.config[key], cap)
        for w in self.windows:
            _read(self.project, w['pts_index'], 128 * 1024**2)
        self.source_resolver.verify_registry()

    def _validate(self):
        ids, window_ids, media_groups, source_groups, epochs, plans = set(), set(), {}, {}, set(), []
        by_window = {}
        for row in self.records:
            _need(row.get('schema') == 'EITS_SCNN_VIDEO_ADAPTER_RECORD_1'
                  and row.get('protected') is False and row.get('disposition') == 'admitted', 'Admitted video record required')
            _need(_text(row.get('sample_id')) and row['sample_id'] not in ids, 'Unique logical sample ID required')
            ids.add(row['sample_id'])
            _need(row.get('profile_id') in self.config['profiles']
                  and PROFILES[row['profile_id']][0] == row.get('graph_id'), 'Video graph/profile mismatch')
            a = row.get('annotation')
            _need(type(a) is dict and a.get('status') in {'reviewed_partial', 'reviewed_complete', 'source_existing_provisional', 'unannotated'}
                  and type(a.get('task_valid')) is bool, 'Explicit annotation state required')
            provenance = a.get('provenance', {})
            _need(provenance.get('method') in {'source_existing', 'agent_manual_through_UI'}
                  and _text(provenance.get('source_ref')), 'Read-only source/manual annotation required')
            if provenance['method'] == 'agent_manual_through_UI':
                _need(_digest(provenance.get('record_sha256')) and _text(provenance.get('operator_id')),
                      'Immutable manual UI record/operator required')
            _need(a['status'] != 'unannotated' or a['task_valid'] is False, 'UNKNOWN cannot supervise')
            f = row.get('video_frame')
            _need(type(f) is dict and set(f) == {'index', 'pts_integer', 'time_base', 'pts_ns_nearest_ties_even', 'decoded_rgb_sha256'}
                  and _integer(f['index']) and type(f['pts_integer']) is int
                  and type(f['pts_ns_nearest_ties_even']) is int and _digest(f['decoded_rgb_sha256']), 'Exact native frame declaration required')
            _need(type(f['time_base']) is str and _rational(f['time_base']) > 0
                  and round(f['pts_integer'] * Fraction(f['time_base']) * 1000000000) == f['pts_ns_nearest_ties_even'],
                  'Native rational PTS conversion mismatch')
            by_window.setdefault(row.get('window_id'), []).append(row)
        for w in self.windows:
            wid = w.get('window_id')
            _need(_text(wid) and wid not in window_ids, 'Unique window ID required')
            window_ids.add(wid)
            _need(self.groups.get(w.get('group_id')) == w.get('split') and w.get('split') in ROLES,
                  'Window group/split mismatch')
            _need(_text(w.get('epoch')) and w['epoch'] not in epochs
                  and _text(w.get('cold_start_reason'))
                  and w.get('continuity_policy') == 'independent_window_cold_start', 'Independent window reset required')
            epochs.add(w['epoch'])
            start, stop = w.get('start_frame'), w.get('stop_frame_exclusive')
            _need(_integer(start) and _integer(stop) and 0 < stop - start <= MAX_WINDOW_FRAMES, 'Native window bounds required')
            ref = w['video_ref']
            _need(_digest(ref.get('sha256')) and _text(ref.get('source_id'))
                  and _text(ref.get('relative_path')) and 'path' not in ref, 'Explicit original video identity required')
            _need(ref['source_id'] in self.source_resolver.registry['sources'], 'Registered video source required')
            parts = relative(ref['relative_path'])
            native = ref.get('native_identity', {})
            _need(set(native) == set(FIELDS) and all(_integer(native[k]) for k in FIELDS)
                  and native['nlink'] == 1 and stat.S_ISREG(native['mode'])
                  and _integer(ref.get('bytes'), 1, MAX_VIDEO_BYTES) and native['size'] == ref['bytes']
                  and _integer(ref.get('width'), 1, 8192) and _integer(ref.get('height'), 1, 8192), 'Native original video declaration required')
            protected = self.source_resolver.registry['protected']
            declared_full = str(Path(self.source_resolver.registry['sources'][ref['source_id']]['root']).joinpath(*parts))
            full = str(Path(self.source_resolver.source_roots[ref['source_id']]).joinpath(*parts))  # U04 effective root
            _need(full not in protected['paths'] and declared_full not in protected['paths']
                  and ref['relative_path'] not in protected['paths']
                  and parts[-1].casefold() not in {v.casefold() for v in protected['basenames']}
                  and not any(v.casefold() in path.casefold() for path in (full, declared_full)
                              for v in (*TOKENS, *protected['path_tokens']))
                  and ref['sha256'] not in protected['sha256']
                  and not any((v['dev'], v['ino']) == (native['dev'], native['ino']) for v in protected['native_identities']), 'Protected video declaration')
            # Whole original digest and native inode bind all logical views/windows.
            source_key = (native['dev'], native['ino'])
            binding = (w['group_id'], w['split'], canonical_sha256(ref))
            _need(ref['sha256'] not in media_groups or media_groups[ref['sha256']] == binding[:2], 'Whole video crosses group/split')
            _need(source_key not in source_groups or source_groups[source_key] == binding, 'Video alias declaration drift')
            media_groups[ref['sha256']], source_groups[source_key] = binding[:2], binding
            rows = by_window.get(wid, [])
            _need(rows and all(r.get('group_id') == w['group_id'] and r.get('split') == w['split'] for r in rows), 'Logical crop crosses window group/split')
            _need(all(start <= r['video_frame']['index'] < stop for r in rows), 'Record outside window')
            _need(w['pts_index'].get('source_video_sha256') == ref['sha256'], 'PTS index original video binding required')
            index_rows = [_strict_json(line) for line in _read(self.project, w['pts_index'], 128 * 1024**2).splitlines()]
            _need(len(index_rows) >= stop, 'PTS index shorter than native window')
            last_pts = None
            tb = None
            indices = []
            for idx in range(start, stop):
                views = [r for r in rows if r['video_frame']['index'] == idx]
                _need(views, 'Every native frame needs explicit logical input record')
                f = views[0]['video_frame']
                _need(all(r['video_frame'] == f for r in views), 'Logical views disagree on native identity')
                actual = index_rows[idx]
                _need(type(actual.get('frame_index_zero_based_display_order')) is int and actual['frame_index_zero_based_display_order'] == idx
                      and actual.get('source_pts_integer') == f['pts_integer'] and actual.get('source_time_base') == f['time_base'], 'Native PTS index mismatch')
                _need((last_pts is None or f['pts_integer'] > last_pts) and (tb is None or tb == f['time_base']), 'Strict native PTS/timebase required')
                if last_pts is not None:
                    prior_ns = round(last_pts * Fraction(tb) * 1000000000)
                    _need(f['pts_ns_nearest_ties_even'] > prior_ns
                          and (w['max_gap_ns'] is None or f['pts_ns_nearest_ties_even'] - prior_ns <= w['max_gap_ns']), 'PTS gap requires a separate cold-start window')
                last_pts, tb = f['pts_integer'], f['time_base']
                retained = [v for v in self.receipt_frames if v.get('window_id') == wid and v.get('frame_index') == idx]
                _need(len(retained) == 1, 'Unique retained native frame receipt required')
                expected = {'window_id': wid, 'frame_index': idx, 'pts': f['pts_integer'], 'time_base': f['time_base'],
                            'pts_ns_nearest_ties_even': f['pts_ns_nearest_ties_even'], 'decoded_rgb_sha256': f['decoded_rgb_sha256'],
                            'source_video_sha256': ref['sha256'], 'width': ref['width'], 'height': ref['height']}
                _need(retained[0] == expected, 'Retained RGB/video identity mismatch')
                for row in views:
                    context = self._context(w, f)
                    expected_time = dict(zip(_CONTEXT, (getattr(context, k) for k in _CONTEXT)))
                    expected_time.update(kind='measured_pts', provenance='native_source_pts')
                    _need(row.get('time') == (expected_time if row['graph_id'] == 'perception_coarse' else None), 'Original context/reset mismatch')
                indices.append(tuple(i for i, r in enumerate(self.records) if r in views))
            plans.append(VideoSequencePlan('EITS_SCNN_VIDEO_SEQUENCE_PLAN_1', wid, w['group_id'], w['split'], start, stop, tuple(indices), ''))
        _need(set(by_window) == window_ids, 'Unknown window membership')
        return tuple(plans)

    @staticmethod
    def _context(w, f):
        return FrameContext(epoch=w['epoch'], frame_id=f['index'], pts_ns=f['pts_ns_nearest_ties_even'],
                            expected_frame_step=1, max_gap_ns=w['max_gap_ns'],
                            reset_reason=w['cold_start_reason'] if f['index'] == w['start_frame'] else None)

    def build_sequence_plans(self):
        self.verify_metadata()
        return self._plans

    def __len__(self):
        return len(self.records)

    def __getitem__(self, index):
        raise NotImplementedError('Use iter_window/iter_sequence; native video requires owned sequential lifetime')

    def iter_window(self, window_id):
        matches = [p for p in self._plans if p.window_id == window_id]
        _need(len(matches) == 1, 'Unknown window ID')
        return self.iter_sequence(matches[0])

    def iter_sequence(self, plan):
        _need(type(plan) is VideoSequencePlan and plan in self._plans, 'Exact pinned video plan required')
        return _VideoIterator(self, plan)

    def _project(self, row, frame):
        a, graph = row['annotation'], row['graph_id']
        pixels = np.frombuffer(frame.rgb, dtype=np.uint8).reshape(frame.height, frame.width, 3)
        active = a['task_valid']
        ocr = None
        if graph in {'helmet_roi96', 'ocr_line32x160'}:
            output = io.BytesIO()
            Image.fromarray(pixels).save(output, format='PNG')
            encoded = output.getvalue()
            image, valid, geometry = _crop_p0(encoded, {'width': frame.width, 'height': frame.height}, a, graph)
            geometry['ram_encoding'] = {'format': 'PNG', 'sha256': hashlib.sha256(encoded).hexdigest(), 'original_media_hash': False}
            if graph == 'helmet_roi96':
                _need(not active or a.get('target_scope') == 'single_head_roi', 'Single head target required')
                parent = a.get('parent', {})
                _need(not active or parent.get('association_status') in {'confirmed', 'unknown'}, 'Explicit helmet parent required')
                if parent.get('association_status') == 'confirmed':
                    _need(all(_text(parent.get(k)) for k in ('head_id', 'rider_id', 'vehicle_id')), 'Complete helmet association IDs required')
                label = a.get('label')
                _need(not active or label in {'helmet', 'no_helmet', 'unverifiable'}, 'Helmet class required')
                supervision = Supervision(classes={'logits': ClassTarget(torch.tensor([{'helmet': 0, 'no_helmet': 1, 'unverifiable': 2}.get(label, 0)]), torch.tensor([active]))})
            else:
                label = _ocr_target(a)
                _need(not active or (a.get('layout') == 'one_line' and _text(a.get('literal_text')) and _text(label)), 'Explicit OCR line literal required')
                row_info = a.get('row')
                if row_info is not None:
                    _need(row_info.get('parent_layout') == 'two_line' and row_info.get('row_count') == 2
                          and type(row_info.get('row_index')) is int and row_info['row_index'] in {0, 1}
                          and _text(row_info.get('provenance')) and a.get('crop_bbox') is not None, 'Explicit OCR row geometry/order required')
                if active:
                    _need(all(ch in OCR_ALPHABET for ch in label) and len(label) + sum(x == y for x, y in zip(label, label[1:])) <= 40, 'Unsupported OCR target/alignment')
                sequence = torch.tensor([OCR_ALPHABET.index(ch) for ch in label] if active else [], dtype=torch.long)
                supervision = Supervision(ctc=CTCTarget((sequence,), torch.tensor([active]), torch.tensor([40])))
                ocr = {'literal_text': a.get('literal_text'), 'target_text': label, 'normalization': a.get('normalization')}
        else:
            image, valid, geometry, supervision = (_coarse(a, pixels, observed=row['profile_id'] == 'DSV2_COARSE_OBSERVED_V1') if graph == 'perception_coarse'
                                                   else _plate(a, pixels, observed=row['profile_id'] == 'DSV2_PLATE_OBSERVED_V1'))
            if not active:
                supervision = Supervision(dense={k: DenseTarget(torch.zeros_like(t.values), torch.zeros_like(t.valid)) for k, t in supervision.dense.items()})
                geometry['background_supervised'] = False
                geometry['negative_cells'] = {k: 0 for k in geometry['negative_cells']} if isinstance(geometry['negative_cells'], dict) else 0
            else:
                _need(any(bool(t.valid.any()) for t in supervision.dense.values()), 'Active dense task needs observed target')
        if a['status'] == 'unannotated':
            supervision = Supervision()
        identity = DevelopmentIdentity(row['sample_id'], row['group_id'], row['split'], frame.raw_digest,
                                       canonical_sha256(a), self.config['splits']['sha256'], a['status'])
        context = FrameContext(**{k: row['time'][k] for k in _CONTEXT}) if row['time'] is not None else None
        sample = DevelopmentSample(identity, graph, image, supervision, context)
        sample.validate(PROFILES[row['profile_id']][1])
        _need(image.device.type == 'cpu' and bool((image >= -1).all()) and bool((image <= 127 / 128).all()), 'CPU preprocess range required')
        geometry['decode'] = {'decoded_mode': 'RGB', 'source_wh': [frame.width, frame.height], 'exif_applied': False, 'icc_applied': False}
        return AdapterSample(sample, valid, geometry,
                             {'sample_id': row['sample_id'], 'profile_id': row['profile_id'], 'annotation': a['provenance'],
                              'annotation_sha256': canonical_sha256(a), 'ocr': ocr, 'time': row['time'],
                              'video_frame': row['video_frame'], 'source_video_sha256': self.windows[next(i for i, w in enumerate(self.windows) if w['window_id'] == row['window_id'])]['video_ref']['sha256'],
                              'decoded_rgb_sha256': frame.raw_digest, 'source_identity_kind': 'decoded_native_RGB',
                              'independent_gold': False, 'training_authorized': False, 'temporal_qualified': False,
                              'continuity_policy': 'independent_window_cold_start'})


class _VideoIterator:
    def __init__(self, dataset, plan):
        self.dataset, self.plan = dataset, plan
        _need(not dataset.poisoned and dataset.active is None, 'Dataset poisoned or iterator already owned')
        dataset.verify_metadata()
        self.reader = self.window = None
        self.closed = False
        self.generator = self._run()
        dataset.active = self

    def __iter__(self):
        return self

    def __next__(self):
        if self.closed:
            raise StopIteration
        try:
            return next(self.generator)
        except BaseException:
            self.closed = True
            raise

    def _run(self):
        d, p = self.dataset, self.plan
        try:
            d.verify_metadata()
            w = next(w for w in d.windows if w['window_id'] == p.window_id)
            self.reader = PinnedVideoReader(d.project, d.config['sources'], w['video_ref'], w['pts_index'])
            self.window = self.reader.iter_window(p.start_frame, p.stop_frame_exclusive)
            count = 0
            while True:
                # Check every resume before advancing decode, including the EOF probe.
                d.verify_metadata()
                try:
                    frame = next(self.window)
                except StopIteration:
                    break
                idx = count
                count += 1
                d.verify_metadata()
                _need(idx < len(p.record_indices), 'Extra decoded native frame')
                rows = [d.records[i] for i in p.record_indices[idx]]
                f = rows[0]['video_frame']
                _need((frame.frame_index, frame.pts, frame.time_base, frame.pts_ns, frame.raw_digest) ==
                      (f['index'], f['pts_integer'], f['time_base'], f['pts_ns_nearest_ties_even'], f['decoded_rgb_sha256'])
                      and frame.width == w['video_ref']['width'] and frame.height == w['video_ref']['height']
                      and len(frame.rgb) == frame.width * frame.height * 3
                      and hashlib.sha256(frame.rgb).hexdigest() == frame.raw_digest, 'Decoded native RGB/PTS identity mismatch')
                for row in rows:
                    d.verify_metadata()
                    item = d._project(row, frame)
                    d.verify_metadata()
                    yield item
            _need(count == len(p.record_indices), 'Missing decoded native frames')
        finally:
            original = __import__('sys').exc_info()[1]
            errors = []
            if self.reader is not None:
                try:
                    self.reader.close()
                except BaseException as exc:
                    errors.append(exc)
                d.last_reader_diagnostics = self.reader.last_diagnostics
                d.poisoned |= self.reader.poisoned
                if self.reader.poisoned:
                    d.retained_reader = self.reader
                    errors.append(RuntimeError('Owned decoder lifecycle UNKNOWN; dataset poisoned'))
            try:
                d.verify_metadata()
            except BaseException as exc:
                errors.append(exc)
            d.active = None
            d.last_cleanup_errors = [repr(e) for e in errors]
            if errors:
                if original is not None and not isinstance(original, GeneratorExit):
                    original.add_note('Video dataset final cleanup/guard failure: ' + repr(errors))
                else:
                    raise errors[0]

    def close(self):
        if not self.closed:
            try:
                self.generator.close()
                # A never-started generator does not execute finally.
                if self.reader is None:
                    self.dataset.verify_metadata()
            finally:
                self.dataset.active = None
                self.closed = True

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.close()
