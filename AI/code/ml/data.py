"""Interfaces for reviewed development samples; no media/label discovery.

The curation owner supplies immutable group/split/annotation identities.
This module consumes caller-created tensors and checks approval/partial masks;
it never invents labels or reads qualification/holdout data.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Mapping, Protocol, Sequence

import torch
from torch import Tensor

from .graphs import MAIN_GRAPH_IDS
from .losses import Supervision
from .model import FrameContext


@dataclass(frozen=True)
class DevelopmentIdentity:
    sample_id: str
    group_id: str
    split: str
    source_sha256: str
    annotation_sha256: str | None
    split_manifest_sha256: str
    annotation_status: str  # reviewed_partial / reviewed_complete / source_existing_provisional / unannotated

    def validate(self) -> None:
        if self.split not in {"train", "internal_train", "internal_validation"}:
            raise ValueError("ML interfaces accept internal_train/internal_validation; train is a legacy interface alias")
        if not self.sample_id or not self.group_id:
            raise ValueError("Immutable sample and leakage-group IDs are required")
        hashes = [self.source_sha256, self.split_manifest_sha256]
        if self.annotation_status not in {"reviewed_partial", "reviewed_complete", "source_existing_provisional", "unannotated"}:
            raise ValueError("Unreviewed annotation status")
        if self.annotation_status != "unannotated":
            if self.annotation_sha256 is None:
                raise ValueError("Reviewed supervision needs an annotation identity")
            hashes.append(self.annotation_sha256)
        for digest in hashes:
            if len(digest) != 64 or any(char not in "0123456789abcdef" for char in digest):
                raise ValueError("Expected lowercase SHA256 identities")


@dataclass(frozen=True)
class DevelopmentSample:
    identity: DevelopmentIdentity
    graph_id: str
    image_chw: Tensor
    supervision: Supervision
    frame: FrameContext | None = None

    def validate(self, input_shape_chw: Sequence[int]) -> None:
        self.identity.validate()
        if self.graph_id not in MAIN_GRAPH_IDS:
            raise ValueError("Only the four reviewed main graphs have pilot interfaces")
        if self.image_chw.dtype != torch.float32 or tuple(self.image_chw.shape) != tuple(input_shape_chw):
            raise ValueError("Caller must supply reviewed-preprocessed FP32 CHW tensors")
        if not torch.isfinite(self.image_chw).all():
            raise ValueError("Nonfinite input sample")
        if (self.graph_id == "perception_coarse") != (self.frame is not None):
            raise ValueError("Only coarse samples require explicit frame/PTS/epoch context")
        labels_present = bool(self.supervision.dense or self.supervision.classes or self.supervision.ctc is not None)
        if self.identity.annotation_status == "unannotated" and labels_present:
            raise ValueError("Unannotated media must not carry inferred supervised targets")


class ReviewedDevelopmentDataset(Protocol):
    """Curation-specific loaders implement this after root approves a real split."""
    def __len__(self) -> int: ...
    def __getitem__(self, index: int) -> DevelopmentSample: ...


def validate_group_assignment(samples: Sequence[DevelopmentIdentity],
                              approved_groups: Mapping[str, str],
                              approved_manifest_sha256: str) -> None:
    """Verify supplied group assignments, never generate random frame splits."""
    if not approved_groups:
        raise ValueError("No approved development group assignment")
    seen: dict[str, str] = {}
    for sample in samples:
        sample.validate()
        if sample.split_manifest_sha256 != approved_manifest_sha256:
            raise ValueError("Sample split manifest differs from the reviewed manifest")
        if approved_groups.get(sample.group_id) != sample.split:
            raise ValueError("Missing group or unexpected split assignment")
        if sample.group_id in seen and seen[sample.group_id] != sample.split:
            raise ValueError("Leakage group crosses development splits")
        seen[sample.group_id] = sample.split
