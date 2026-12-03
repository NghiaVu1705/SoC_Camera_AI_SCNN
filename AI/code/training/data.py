"""Training-side data plumbing: split guard, provenance guard, batching and samplers.

``TrainingSource`` adapts a real ``ScnnDataset`` or a synthetic dataset to
batches through the accepted ``collate_samples``. It owns three guards:

* split names are exactly train/dev/test. The real loader only knows
  ``internal_train`` (train) and ``internal_validation`` (dev); a test source
  can never come from it, and the training loop never accepts a test source.
* a sample whose ``label_source`` is ``machine_draft`` is refused. With
  ``allow_machine_draft_for_loader_check=True`` the batch is returned with
  ``supervision=None`` (readability check only). A sample whose label source
  is unknown, malformed or contradictory is refused too: no loss on labels of
  unknown provenance.
* augmentation is attached to train sources only and never touches targets.
* a source is synthetic only when the TYPE of its dataset derives from ``SyntheticDataset``
  (``issubclass(type(dataset), ...)``, recomputed on every access; never a declared ``synthetic`` attribute,
  and not ``isinstance``, which a ``__class__`` override or a ``Mock(spec=...)`` satisfies; so a wrapper
  cannot talk its way past the real-data gates). Anything else is real data; its records must all carry
  the role of the source's split and the task of the source, checked at construction from metadata alone,
  and ``check_real_pair`` ties a train and a dev source to one adapter with no shared sample or group.
  A deliberate subclass of ``SyntheticDataset`` that serves real data is stopped at its first access
  (``_load`` refuses a record of a synthetic source whose provenance lacks the ``synthetic=True`` flag of
  generator output) unless it forges that flag as well. Assigning ``__class__`` of a real dataset, or
  rebinding ``source.dataset`` after a ``Trainer`` admitted the source, is outside this guard (process
  discipline, see README.md of this package; ``Trainer.fit`` refuses a replaced source object, not an
  attribute rebound inside one).

Label sources. A record declares ``label_source`` (at the top of the provenance
or inside ``provenance["annotation"]``; the rc3 adapter records use the latter).
Accepted strings and their canonical class are listed in ``LABEL_SOURCE_CLASSES``;
the raw string is kept as ``label_source_detail`` because "unreviewed" matters
in reports. Records that declare nothing fall back to the annotation ``method``
(``METHOD_TO_LABEL_SOURCE``); that inference is a fallback only.
"""
from __future__ import annotations

from dataclasses import dataclass, replace
import hashlib
from typing import Any, Mapping, Sequence

import torch
from torch import Tensor

from software.ml.losses import Supervision
from software.ml.model import FrameContext
from software.ml.preprocess import canonical_sha256
from software.ml.scnn_dataset import AdapterSample, collate_samples

from .augment import AugmentationPolicy, AugmentationSplitError
from .losses import TASKS, mask_corner_and_readability, supervision_to

SPLITS = ("train", "dev", "test")
REAL_ROLE_TO_SPLIT = {"internal_train": "train", "internal_validation": "dev"}
MACHINE_DRAFT = "machine_draft"
# Declared label_source string -> canonical class. The last three are the rc3 adapter strings.
LABEL_SOURCE_CLASSES = {
    "human": "human", "agent": "agent", "publisher": "publisher", "synthetic": "synthetic",
    "mechanical_projection": "mechanical_projection", MACHINE_DRAFT: MACHINE_DRAFT,
    "agent_unreviewed": "agent", "human_unreviewed": "human", "human_legacy_not_rereviewed": "human"}
LABEL_SOURCES = tuple(dict.fromkeys(LABEL_SOURCE_CLASSES.values()))
# Fallback for records that declare no label_source at all.
METHOD_TO_LABEL_SOURCE = {"agent_manual_through_UI": "agent", "source_existing": "publisher",
                          "mechanical_projection": "mechanical_projection"}
_TIME_KEYS = ("epoch", "frame_id", "pts_ns", "expected_frame_step", "max_gap_ns", "reset_reason")


class SplitError(ValueError):
    """A split name or a split/source combination that the guards forbid."""


class ProvenanceError(ValueError):
    """Label provenance is machine_draft (not allowed here) or cannot be determined."""


def check_split(split: str) -> str:
    if split not in SPLITS:
        raise SplitError(f"Split must be one of {SPLITS}; got {split!r}")
    return split


def _is_synthetic_dataset(dataset: Any) -> bool:
    """True when the TYPE of ``dataset`` derives from ``SyntheticDataset`` (``type()``, never ``isinstance``)."""
    from .synthetic import SyntheticDataset  # local import: synthetic.py imports this module

    return issubclass(type(dataset), SyntheticDataset)


def check_real_pair(train_source: "TrainingSource", dev_source: "TrainingSource") -> None:
    """A train and a dev source must be of one kind; real ones must share one adapter and no sample or group.

    Metadata only. Synthetic pairs pass (their generators are separate by split and seed).
    """
    if train_source.synthetic != dev_source.synthetic:
        raise SplitError("Train and dev sources must both be real or both synthetic")
    if train_source.synthetic:
        return
    train_data, dev_data = train_source.dataset, dev_source.dataset
    pin = getattr(train_data, "config_pin", None)
    if pin is None or pin != getattr(dev_data, "config_pin", None):
        raise SplitError("Train and dev sources come from different adapter configs")
    for key in ("sample_id", "group_id"):
        shared = {row[key] for row in train_data.records} & {row[key] for row in dev_data.records}
        if shared:
            raise SplitError(f"Train and dev sources share {len(shared)} {key} value(s)")


def stable_seed(*parts: object) -> int:
    """Process-independent 63-bit seed from labelled parts (Python's hash() is salted)."""
    digest = hashlib.sha256("|".join(str(part) for part in parts).encode()).digest()
    return int.from_bytes(digest[:8], "little") & 0x7FFFFFFFFFFFFFFF


def label_source_info(provenance: Mapping[str, Any]) -> tuple[str, str]:
    """Return (canonical class, detail) of a sample's labels; the detail is the declared raw string.

    An explicit ``machine_draft`` anywhere wins. Unknown or non-string values and
    contradictory declarations raise. Only a record that declares nothing falls
    back to the annotation method (detail ``method:<name>``).
    """
    annotation = provenance.get("annotation")
    annotation = annotation if isinstance(annotation, Mapping) else {}
    declared = [value for value in (provenance.get("label_source"), annotation.get("label_source"))
                if value is not None]
    for value in declared:
        if not isinstance(value, str) or value not in LABEL_SOURCE_CLASSES:
            raise ProvenanceError(f"Unknown label_source {str(value)[:48]!r}")
    if any(LABEL_SOURCE_CLASSES[value] == MACHINE_DRAFT for value in declared):
        return MACHINE_DRAFT, MACHINE_DRAFT
    if len(set(declared)) > 1:
        raise ProvenanceError("Conflicting label_source declarations")
    if declared:
        return LABEL_SOURCE_CLASSES[declared[0]], declared[0]
    method = annotation.get("method")
    if method not in METHOD_TO_LABEL_SOURCE:
        raise ProvenanceError("Label provenance unknown: no label_source and no known annotation method")
    return METHOD_TO_LABEL_SOURCE[method], f"method:{method}"


def label_source_of(provenance: Mapping[str, Any]) -> str:
    """Canonical label class of a sample (see ``label_source_info``)."""
    return label_source_info(provenance)[0]


@dataclass(frozen=True)
class Batch:
    """One micro-batch. ``supervision`` is None only in machine-draft loader-check mode."""

    task: str
    images: Tensor
    supervision: Supervision | None
    sample_ids: tuple[str, ...]
    label_sources: tuple[str, ...]  # canonical class per sample
    label_source_detail: tuple[str, ...]  # declared raw string per sample (keeps "unreviewed")
    frame: FrameContext | None = None
    parent_confirmed: Tensor | None = None

    def to(self, device: torch.device | str) -> Batch:
        return replace(self, images=self.images.to(device),
                       supervision=None if self.supervision is None else supervision_to(self.supervision, device))


def continues(previous: FrameContext, current: FrameContext) -> bool:
    """True when the model would keep the P4 state between the two frames (no reset)."""
    return (current.reset_reason is None and current.epoch == previous.epoch
            and current.frame_id == previous.frame_id + current.expected_frame_step
            and current.pts_ns > previous.pts_ns
            and (current.max_gap_ns is None or current.pts_ns - previous.pts_ns <= current.max_gap_ns))


def build_windows(contexts: Sequence[FrameContext], sequence_frames: int = 2) -> list[tuple[int, ...]]:
    """Non-overlapping windows of ``sequence_frames`` contiguous frames; the next window starts cold.

    Frames that cannot complete a window are left out (the callers report how many).
    """
    if sequence_frames < 1:
        raise ValueError("sequence_frames must be at least 1")
    order = sorted(range(len(contexts)), key=lambda i: (contexts[i].epoch, contexts[i].frame_id))
    windows: list[tuple[int, ...]] = []
    current: list[int] = []
    for index in order:
        if current and len(current) < sequence_frames and continues(contexts[current[-1]], contexts[index]):
            current.append(index)
            continue
        if len(current) == sequence_frames:
            windows.append(tuple(current))
        current = [index]
    if len(current) == sequence_frames:
        windows.append(tuple(current))
    return windows


class BatchSampler:
    """Seeded epoch plans for the ROI tasks: a fresh permutation per epoch, remainder dropped."""

    def __init__(self, num_items: int, batch_size: int, seed: int) -> None:
        if batch_size < 1 or num_items < batch_size:
            raise ValueError("Need at least one full batch of items")
        self.num_items, self.batch_size, self.seed = num_items, batch_size, seed
        self.indices = tuple(range(num_items))

    def epoch(self, epoch: int) -> list[tuple[int, ...]]:
        generator = torch.Generator().manual_seed(stable_seed("order", self.seed, epoch))
        order = torch.randperm(self.num_items, generator=generator).tolist()
        size = self.batch_size
        return [tuple(order[i * size:(i + 1) * size]) for i in range(self.num_items // size)]


class WindowSampler:
    """Seeded epoch plans for the coarse task: windows keep their frames, only their order is shuffled."""

    def __init__(self, windows: Sequence[tuple[int, ...]], seed: int) -> None:
        if not windows:
            raise ValueError("No contiguous frame window can be formed from this source")
        self.windows, self.seed = tuple(windows), seed
        self.indices = tuple(sorted({index for window in windows for index in window}))

    def epoch(self, epoch: int) -> list[tuple[int, ...]]:
        generator = torch.Generator().manual_seed(stable_seed("order", self.seed, epoch))
        return [self.windows[i] for i in torch.randperm(len(self.windows), generator=generator).tolist()]


def build_sampler(source: TrainingSource, *, batch_size: int, seed: int,
                  sequence_frames: int = 2) -> BatchSampler | WindowSampler:
    """Shuffled sampler of a train source; dev and test are only ever iterated sequentially."""
    if source.split != "train":
        raise SplitError("Only a train source may be shuffled for optimisation")
    if source.task == "perception_coarse":
        if batch_size != 1:
            raise ValueError("The stateful coarse graph runs exactly one camera frame per forward")
        return WindowSampler(build_windows(source.frame_contexts(), sequence_frames), seed)
    return BatchSampler(len(source), batch_size, seed)


def evaluation_units(source: TrainingSource, batch_size: int, sequence_frames: int = 2) -> list[tuple[int, ...]]:
    """Deterministic, unshuffled micro-batches (ROI) or windows (coarse) covering a dev/test source."""
    if source.task == "perception_coarse":
        return build_windows(source.frame_contexts(), sequence_frames)
    return [tuple(range(i, min(i + batch_size, len(source)))) for i in range(0, len(source), batch_size)]


class TrainingSource:
    """Adapt a dataset to (images, Supervision) batches under the split and provenance guards."""

    def __init__(self, dataset: Any, *, task: str, split: str,
                 augment: AugmentationPolicy | None = None,
                 allow_machine_draft_for_loader_check: bool = False) -> None:
        if task not in TASKS:
            raise ValueError(f"Unknown task: {task}")
        self.dataset, self.task, self.split = dataset, task, check_split(split)
        synthetic = _is_synthetic_dataset(dataset)
        if synthetic and (dataset.split != split or dataset.task != task):
            raise SplitError("Synthetic dataset split/task differs from the requested source")
        if not synthetic:
            if split == "test":
                raise SplitError("The real loader has no test role; a test split never comes from ScnnDataset")
            self._check_roles()
        if augment is not None:
            if split != "train":
                raise AugmentationSplitError("Augmentation attaches to train sources only")
            if augment.task != task:
                raise ValueError("Augmentation policy belongs to another task")
        self.augment = augment
        self.allow_machine_draft_for_loader_check = allow_machine_draft_for_loader_check

    @property
    def synthetic(self) -> bool:
        """True only when the type of the dataset derives from ``SyntheticDataset``.

        Read-only, recomputed from ``type(self.dataset)`` on every access and independent of any declared attribute.
        """
        return _is_synthetic_dataset(self.dataset)

    def _check_roles(self) -> None:
        """Real sources: every record must carry the role of this split and the task of this source (metadata only, fail closed)."""
        records = getattr(self.dataset, "records", None)
        if records is None:
            raise ProvenanceError("A real source must expose its records so that their roles can be checked")
        roles = {row.get("split") if isinstance(row, Mapping) else None for row in records}
        allowed = {role for role, name in REAL_ROLE_TO_SPLIT.items() if name == self.split}
        if not roles or not roles <= allowed:
            raise SplitError(f"Records with role(s) {sorted(map(str, roles - allowed))} cannot feed the {self.split!r} source "
                             f"(allowed: {sorted(allowed)})")
        graphs = {row.get("graph_id") if isinstance(row, Mapping) else None for row in records}
        if graphs != {self.task}:
            raise ValueError(f"Records of task(s) {sorted(map(str, graphs - {self.task}))} cannot feed a {self.task!r} source")

    def __len__(self) -> int:
        return len(self.dataset)

    @property
    def manifest_sha256(self) -> str:
        if self.synthetic:
            return self.dataset.manifest_sha256
        return canonical_sha256({"kind": "scnn_dataset", "membership_sha256": self.dataset.membership_sha256,
                                 "config_sha256": self.dataset.config_pin["sha256"]})

    def describe(self) -> dict[str, Any]:
        return {"kind": "synthetic" if self.synthetic else "scnn_dataset", "task": self.task,
                "split": self.split, "size": len(self), "manifest_sha256": self.manifest_sha256,
                "augmentation": None if self.augment is None else self.augment.describe(),
                "allow_machine_draft_for_loader_check": self.allow_machine_draft_for_loader_check}

    def frame_contexts(self) -> list[FrameContext]:
        if self.task != "perception_coarse":
            raise ValueError("Only the coarse task has frame contexts")
        if self.synthetic:
            return list(self.dataset.frame_contexts())
        return [FrameContext(**{k: row["time"][k] for k in _TIME_KEYS}) for row in self.dataset.records]

    def _load(self, index: int) -> AdapterSample:
        item = self.dataset[index]
        if item.sample.graph_id != self.task:
            raise ValueError("Sample belongs to another task")
        if self.synthetic and item.provenance.get("synthetic") is not True:
            # generator output carries synthetic=True and no real record does: a SyntheticDataset subclass that serves real
            # records is stopped here, unless it forges this flag as well
            raise ProvenanceError("A synthetic source served a record that is not generator output (provenance lacks synthetic=True)")
        if not self.synthetic and REAL_ROLE_TO_SPLIT.get(item.sample.identity.split) != self.split:
            raise SplitError("Sample role does not match the split of this source")
        if label_source_of(item.provenance) == MACHINE_DRAFT and not self.allow_machine_draft_for_loader_check:
            raise ProvenanceError("machine_draft labels are refused (use the loader-check flag to only read images)")
        return item

    def _augmented(self, item: AdapterSample, aug_seed: int | None, slot: int, shared_draw: bool) -> AdapterSample:
        if self.augment is None:
            return item
        if aug_seed is None:
            raise ValueError("An augmentation seed is required for an augmented source")
        draw_seed = stable_seed("draw", aug_seed, 0 if shared_draw else slot)
        draw = self.augment.draw(torch.Generator().manual_seed(draw_seed), split=self.split)
        noise = torch.Generator().manual_seed(stable_seed("noise", aug_seed, slot))
        image, valid = self.augment.apply(item.sample.image_chw, item.valid_pixels, draw, noise)
        return replace(item, sample=replace(item.sample, image_chw=image), valid_pixels=valid)

    def _batch(self, indices: Sequence[int], aug_seed: int | None, slot: int, shared_draw: bool) -> Batch:
        if not indices:
            raise ValueError("Empty batch")
        if self.task == "perception_coarse" and len(indices) != 1:
            raise ValueError("The stateful coarse graph runs exactly one camera frame per forward")
        items = [self._load(i) for i in indices]
        rows = [self._augmented(item, aug_seed, slot + j, shared_draw) for j, item in enumerate(items)]
        images, supervision = collate_samples(rows)
        info = [label_source_info(item.provenance) for item in items]
        sources = tuple(canonical for canonical, _ in info)
        if MACHINE_DRAFT in sources:
            supervision = None
        parent_confirmed = None
        if self.task == "plate_roi128x192":
            # The real loader rejects plates whose parent is not confirmed, so a missing key means confirmed.
            parent_confirmed = torch.tensor([bool(item.provenance.get("parent_confirmed", True)) for item in items])
            if supervision is not None:
                supervision = mask_corner_and_readability(supervision, parent_confirmed)
        frame = items[0].sample.frame if self.task == "perception_coarse" else None
        return Batch(self.task, images, supervision, tuple(item.provenance["sample_id"] for item in items),
                     sources, tuple(detail for _, detail in info), frame, parent_confirmed)

    def batch(self, indices: Sequence[int], *, aug_seed: int | None = None) -> Batch:
        return self._batch(indices, aug_seed, 0, False)

    def unit(self, indices: Sequence[int], *, aug_seed: int | None = None) -> tuple[Batch, ...]:
        """One micro-batch, or the frames of one coarse window sharing a single photometric draw."""
        if self.task != "perception_coarse":
            return (self._batch(indices, aug_seed, 0, False),)
        return tuple(self._batch((index,), aug_seed, slot, True) for slot, index in enumerate(indices))
