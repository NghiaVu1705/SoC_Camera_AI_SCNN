"""Reader sequence DSV1: chỉ metadata và decode một frame theo yêu cầu."""
from __future__ import annotations

from dataclasses import asdict, dataclass
from typing import Iterator

from .model import FrameContext
from .preprocess import canonical_sha256
from .scnn_dataset import AdapterSample, DatasetHold, ScnnDataset, _read, _strict_json

MAX_SEQUENCE_RECORDS = 1_000_000
_CONTEXT_KEYS = ('epoch', 'frame_id', 'pts_ns', 'expected_frame_step', 'max_gap_ns', 'reset_reason')


def _require(value: bool, message: str) -> None:
    if not value:
        raise DatasetHold(message)


def _metadata_sha256(dataset: ScnnDataset) -> str:
    _require(isinstance(dataset, ScnnDataset), 'ScnnDataset instance required')
    _require(0 < len(dataset.records) <= MAX_SEQUENCE_RECORDS, 'Sequence membership exceeds finite bound')
    _require(dataset.membership_sha256 == canonical_sha256([r['sample_id'] for r in dataset.records]),
             'Dataset membership drift')
    return canonical_sha256({'config_pin': dataset.config_pin, 'config': dataset.config,
                             'groups': dataset.groups, 'records': dataset.records,
                             'membership_sha256': dataset.membership_sha256})


def _verify_binding(dataset: ScnnDataset) -> None:
    dataset.verify_metadata()
    declared = _strict_json(_read(dataset.project, dataset.config_pin, 1024 * 1024))
    _require(canonical_sha256(declared) == canonical_sha256(dataset.config), 'In-memory config differs from pinned input')
    splits = _strict_json(_read(dataset.project, dataset.config['splits'], 128 * 1024 * 1024))
    _require(canonical_sha256(splits['groups']) == canonical_sha256(dataset.groups), 'In-memory groups differ from pinned input')
    raw = _read(dataset.project, dataset.config['records'], 256 * 1024 * 1024)
    lines = raw.splitlines()
    _require(len(lines) <= MAX_SEQUENCE_RECORDS, 'Pinned records exceed finite sequence bound')
    source = {}
    for line in lines:
        if not line.strip():
            continue
        row = _strict_json(line)
        _require(row['sample_id'] not in source, 'Duplicate pinned sample membership')
        source[row['sample_id']] = canonical_sha256(row)
    _require(all(source.get(row['sample_id']) == canonical_sha256(row) for row in dataset.records),
             'In-memory record differs from pinned input')


@dataclass(frozen=True)
class SequencePlan:
    """Tuple bất biến; chỉ số tham chiếu records gốc, không sửa context."""
    schema: str
    epoch: str
    group_id: str
    split: str
    graph_id: str
    profile_id: str
    time_kind: str
    indices: tuple[int, ...]
    sample_ids: tuple[str, ...]
    frames: tuple[FrameContext, ...]
    config_sha256: str
    dataset_membership_sha256: str
    dataset_metadata_sha256: str
    sequence_membership_sha256: str

    @property
    def plan_sha256(self) -> str:
        return canonical_sha256(asdict(self))


def _plans(dataset: ScnnDataset, metadata_sha: str) -> tuple[SequencePlan, ...]:
    epochs = {}
    for index, row in enumerate(dataset.records):
        dataset._validate_row(row)
        _require(dataset.groups.get(row['group_id']) == row['split'], 'Sequence group/split binding drift')
        time = row['time']
        if time is None or time['kind'] == 'static_image':
            continue
        _require(time['kind'] in {'nominal_declared', 'measured_pts'}, 'Unsupported continuous clock')
        epochs.setdefault(time['epoch'], []).append((index, row))
    plans = []
    for epoch in sorted(epochs):
        rows = epochs[epoch]
        boundary = {(r['group_id'], r['split'], r['graph_id'], r['profile_id'], r['time']['kind'])
                    for _, r in rows}
        _require(len(boundary) == 1, 'Sequence epoch crosses group/split/graph/profile/clock boundary')
        group, split, graph, profile, kind = next(iter(boundary))
        rows.sort(key=lambda item: (item[1]['time']['frame_id'], item[1]['time']['pts_ns']))
        indices, ids, frames = [], [], []
        previous = None
        for index, row in rows:
            current = FrameContext(**{key: row['time'][key] for key in _CONTEXT_KEYS})
            if previous is None:
                _require(current.reset_reason is not None, 'Sequence cold start needs explicit reset')
            else:
                _require(current.frame_id > previous.frame_id and current.pts_ns > previous.pts_ns,
                         'Duplicate/nonmonotonic sequence frame or PTS')
                gap = current.frame_id != previous.frame_id + current.expected_frame_step
                gap |= current.max_gap_ns is not None and current.pts_ns - previous.pts_ns > current.max_gap_ns
                _require(not gap or current.reset_reason is not None, 'Sequence source gap needs explicit reset')
            indices.append(index)
            ids.append(row['sample_id'])
            frames.append(current)
            previous = current
        _require(len(set(ids)) == len(ids), 'Duplicate sequence sample membership')
        plans.append(SequencePlan('EITS_SCNN_SEQUENCE_PLAN_1', epoch, group, split, graph, profile, kind,
                     tuple(indices), tuple(ids), tuple(frames), dataset.config_pin['sha256'],
                     dataset.membership_sha256, metadata_sha, canonical_sha256(ids)))
    return tuple(plans)


def build_sequence_plans(dataset: ScnnDataset) -> tuple[SequencePlan, ...]:
    """Chỉ metadata; loại static/crop; sắp epoch rồi frame theo nguồn."""
    before = _metadata_sha256(dataset)
    _verify_binding(dataset)
    plans = _plans(dataset, before)
    _verify_binding(dataset)
    _require(_metadata_sha256(dataset) == before, 'Dataset metadata changed while planning')
    return plans


def iter_sequence(dataset: ScnnDataset, plan: SequencePlan) -> Iterator[AdapterSample]:
    """Mỗi yield một AdapterSample/FrameContext; không tạo state/model/target."""
    _require(type(plan) is SequencePlan, 'Exact SequencePlan required')
    _require(_metadata_sha256(dataset) == plan.dataset_metadata_sha256, 'Sequence plan dataset metadata drift')
    _verify_binding(dataset)
    _require(plan in _plans(dataset, plan.dataset_metadata_sha256), 'Sequence plan membership/context drift')
    try:
        for index, sample_id, frame in zip(plan.indices, plan.sample_ids, plan.frames):
            _require(_metadata_sha256(dataset) == plan.dataset_metadata_sha256, 'Dataset metadata drift before frame')
            item = dataset[index]
            _require(_metadata_sha256(dataset) == plan.dataset_metadata_sha256, 'Dataset metadata drift after frame')
            _require(item.sample.identity.sample_id == sample_id and item.sample.frame == frame,
                     'Decoded sequence identity/context drift')
            _require(item.provenance['time'] == dataset.records[index]['time'], 'Decoded clock provenance drift')
            yield item
    finally:
        _verify_binding(dataset)
        _require(_metadata_sha256(dataset) == plan.dataset_metadata_sha256, 'Dataset metadata drift at sequence close')
