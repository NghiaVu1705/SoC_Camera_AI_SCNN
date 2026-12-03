"""Fail-closed loader for explicitly root-approved existing crop supervision.

Curation rows remain training_permitted=false. A separately hashed root
allowlist authorizes only a bounded development pilot; it never changes source
roles/labels, grants production training, or makes historical review independent.
"""

from __future__ import annotations

from dataclasses import dataclass
import hashlib
import json
from pathlib import Path, PurePosixPath
from typing import Any

import torch
from torch import Tensor

from .data import DevelopmentIdentity, DevelopmentSample
from .graphs import FROZEN_GRAPH_SHA256
from .losses import ClassTarget, CTCTarget, OCR_ALPHABET, Supervision
from .preprocess import canonical_sha256, preprocess_crop, read_preprocess_contract

PROJECT_ROOT = Path(__file__).resolve().parents[2]
TASK_TO_GRAPH = {"helmet": "helmet_roi96", "ocr": "ocr_line32x160"}
ALLOWED_ROLES = {"internal_train", "internal_validation"}


def _digest(value: Any, name: str) -> str:
    if not isinstance(value, str) or len(value) != 64 or any(c not in "0123456789abcdef" for c in value):
        raise ValueError(f"Missing/invalid lowercase SHA256: {name}")
    return value


def _path(project: Path, relative: Any, prefix: str) -> Path:
    if not isinstance(relative, str):
        raise ValueError("Expected explicit project-relative path")
    posix = PurePosixPath(relative)
    if (posix.is_absolute() or ".." in posix.parts or "\\" in relative or "\x00" in relative or
            posix.as_posix() != relative or not relative.startswith(prefix + "/")):
        raise ValueError(f"Path is outside the allowed {prefix} boundary")
    resolved = (project / relative).resolve()
    try:
        resolved.relative_to(project)
        resolved.relative_to((project / prefix).resolve())
    except ValueError as error:
        raise ValueError("Resolved path escapes the approved project boundary") from error
    return resolved


def _read_hashed(path: Path, digest: Any, name: str) -> bytes:
    raw = path.read_bytes()
    if hashlib.sha256(raw).hexdigest() != _digest(digest, name):
        raise ValueError(f"Immutable {name} bytes changed")
    return raw


@dataclass(frozen=True)
class ApprovedSourceRow:
    row: dict[str, Any]
    approval: dict[str, Any]
    annotation_canonical_sha256: str


@dataclass(frozen=True)
class PilotCrop:
    sample: DevelopmentSample
    valid_hw: Tensor
    geometry: dict[str, Any]
    provenance: dict[str, Any]


class ApprovedDevelopment:
    def __init__(self, approval_path: Path, approval_sha256: str, *, project: Path = PROJECT_ROOT) -> None:
        self.project = project.resolve()
        self.approval_sha256 = _digest(approval_sha256, "approval")
        config = json.loads(_read_hashed(approval_path, self.approval_sha256, "approval"))
        if (config.get("schema") != "EITS_NEXT_DEVELOPMENT_APPROVAL_1" or
                config.get("status") != "ROOT_APPROVED_BOUNDED_PILOT" or
                config.get("source_label_policy") != "source_existing_provisional" or
                config.get("graph_sha256") != FROZEN_GRAPH_SHA256):
            raise ValueError("Root approval schema/status/source-label/graph gate is closed")
        enabled = config.get("enabled_tasks")
        if not isinstance(enabled, list) or not enabled or len(set(enabled)) != len(enabled) or set(enabled) - set(TASK_TO_GRAPH.values()):
            raise ValueError("Root must explicitly enable only supported crop graph IDs")
        self.enabled_tasks = tuple(enabled)
        pilot = config.get("pilot", {})
        if pilot.get("authorized") is not True:
            raise ValueError("Bounded FP32 pilot is not authorized")
        for name, maximum in (("max_epochs", 3), ("max_optimizer_steps", 192)):
            value = pilot.get(name)
            if type(value) is not int or not 1 <= value <= maximum:
                raise ValueError(f"Missing or excessive bounded pilot limit: {name}")
        self.max_epochs, self.max_steps = pilot["max_epochs"], pilot["max_optimizer_steps"]
        curation = config.get("curation", {})
        self.manifest_sha256 = _digest(curation.get("samples_sha256"), "curation samples")
        source = _path(self.project, curation.get("samples_path"), "data/curated")
        raw = _read_hashed(source, self.manifest_sha256, "curation samples")
        inventory_path = _path(self.project, curation.get("inventory_path"), "data/curated")
        self.inventory_sha256 = _digest(curation.get("inventory_sha256"), "curation inventory")
        self.inventory = json.loads(_read_hashed(inventory_path, self.inventory_sha256, "curation inventory"))
        preprocess = config.get("preprocessing", {})
        self.preprocess_sha256 = _digest(preprocess.get("sha256"), "preprocessing")
        self.preprocess = read_preprocess_contract(_path(self.project, preprocess.get("path"), "configs"),
                                                   self.preprocess_sha256)
        self.source_review_evidence: dict[str, str] = {}
        self.source_reviews: dict[str, dict[str, Any]] = {}
        allowlist = config.get("allowlist")
        if not isinstance(allowlist, list) or not allowlist:
            raise ValueError("No explicit approved sample allowlist")
        by_id = {}
        for entry in allowlist:
            sid = entry.get("sample_id") if isinstance(entry, dict) else None
            if not isinstance(sid, str) or not sid or sid in by_id:
                raise ValueError("Duplicate/missing approved sample ID")
            by_id[sid] = entry
        selected = {}
        # Metadata is read only from the hashed curation manifest. Unapproved
        # images/label payloads and old source paths are never opened.
        for line in raw.decode("utf-8").splitlines():
            row = json.loads(line)
            sid = row.get("sample_id")
            if sid not in by_id:
                continue
            if sid in selected:
                raise ValueError("Duplicate sample ID in curation manifest")
            entry = by_id[sid]
            annotation_hash = self._validate_row(row, entry)
            selected[sid] = ApprovedSourceRow(row, entry, annotation_hash)
        if set(selected) != set(by_id):
            raise ValueError("Allowlist contains missing curation sample IDs")
        group_roles = {}
        for record in selected.values():
            group, role = record.row["group_id"], record.row["role"]
            if group in group_roles and group_roles[group] != role:
                raise ValueError("An approved leakage group crosses internal development roles")
            group_roles[group] = role
        self.records = tuple(selected[entry["sample_id"]] for entry in allowlist)
        self.config = config

    def _validate_row(self, row: dict[str, Any], entry: dict[str, Any]) -> str:
        graph_id = TASK_TO_GRAPH.get(row.get("task"))
        if graph_id not in self.enabled_tasks or row.get("role") not in ALLOWED_ROLES:
            raise ValueError("Allowlist includes an unsupported task or non-development role")
        if row.get("training_permitted") is not False:
            raise ValueError("Source row must retain training_permitted=false; only separate root approval overrides")
        if row.get("hold_reasons") or row.get("semantic_labels_generated") is not False:
            raise ValueError("Held/generated-label source cannot enter this pilot")
        for name in ("group_id", "role", "image_sha256"):
            if not entry.get(name) or row.get(name) != entry[name]:
                raise ValueError(f"Approval/source identity mismatch: {name}")
        _digest(row["image_sha256"], "source image")
        annotation = row.get("existing_annotation")
        if not isinstance(annotation, dict):
            raise ValueError("Missing existing annotation provenance")
        digest = canonical_sha256(annotation)
        if digest != _digest(entry.get("annotation_canonical_sha256"), "existing annotation"):
            raise ValueError("Existing annotation content differs from approval")
        if row["task"] == "helmet":
            if annotation.get("annotation_type") not in {"class_label", "manual_class_label"} or annotation.get("label") not in {"helmet", "no_helmet"}:
                raise ValueError("Helmet source label must be copied from the existing two-class ontology")
        else:
            if annotation.get("annotation_type") != "text_label" or not isinstance(annotation.get("label"), str):
                raise ValueError("OCR requires existing text annotation")
            if annotation.get("layout") != "one_line" or entry.get("source_layout_approved") is not True:
                raise ValueError("OCR two_line/unknown/unapproved layout is held; no row segmentation or label invention")
            # R12 audit: all historical OCR layout tags were aspect-ratio
            # heuristics. They are not row evidence. Root must separately bind
            # manual single-row/exact-existing-text review; never infer here.
            reference = entry.get("source_review_reference")
            prefix = "data/curated" if isinstance(reference, str) and reference.startswith("data/curated/") else "data/manifests"
            review_path = _path(self.project, reference, prefix)
            review_digest = _digest(entry.get("source_review_sha256"), "source row review")
            if reference in self.source_review_evidence and self.source_review_evidence[reference] != review_digest:
                raise ValueError("Source review reference has conflicting identities")
            if reference not in self.source_review_evidence:
                review_raw = _read_hashed(review_path, review_digest, "manual source row review")
                reviews = {}
                for line in review_raw.decode("utf-8").splitlines():
                    review = json.loads(line)
                    sid = review.get("sample_id") if isinstance(review, dict) else None
                    if not isinstance(sid, str) or sid in reviews:
                        raise ValueError("Duplicate/malformed manual source review")
                    reviews[sid] = review
                self.source_reviews[reference] = reviews
                self.source_review_evidence[reference] = review_digest
            review = self.source_reviews[reference].get(row["sample_id"], {})
            if (review.get("schema") != "source-crop-manual-review-v2" or
                    review.get("actor") != "agent_manual_through_UI" or
                    review.get("submission_channel") != "explicit_manual_UI_POST" or
                    review.get("independent_review") is not False or
                    review.get("source_image_or_label_modified") is not False or
                    review.get("outcome") != "confirm_source" or
                    review.get("manual_layout") != "one_line" or
                    review.get("review_id") != entry.get("source_review_id") or
                    not entry.get("source_review_id")):
                raise ValueError("OCR approval lacks an actual eligible manual UI review")
            for key, expected in (("group_id", row["group_id"]), ("source_role", row["role"]),
                                  ("original_image_sha256", row["image_sha256"]),
                                  ("existing_label", annotation["label"]), ("task", "ocr")):
                if review.get(key) != expected:
                    raise ValueError("Manual OCR review/source identity differs")
            policy = review.get("normalization_policy")
            policy_sha = entry.get("source_normalization_policy_sha256")
            if (not isinstance(policy, dict) or
                    policy.get("id") != "development-ocr-ascii-uppercase-remove-space-dot-hyphen-v1" or
                    canonical_sha256(policy) != _digest(policy_sha, "source normalization policy") or
                    review.get("normalization_policy_sha256") != policy_sha):
                raise ValueError("Manual OCR normalization identity is not approved")
            literal = review.get("exact_visual_text")
            if not isinstance(literal, str) or not literal:
                raise ValueError("Manual OCR review has no literal visual text")
            comparison = "".join(chr(ord(c) - 32) if "a" <= c <= "z" else c
                                 for c in literal if c not in " .-")
            if (comparison != annotation["label"] or
                    review.get("normalized_visual_text") != comparison or
                    review.get("normalized_visual_text_matches_source") is not True):
                raise ValueError("Manual OCR text differs from the unchanged source target")
            if annotation.get("source_kind") == "synthetic" and row["role"] != "internal_train":
                raise ValueError("Synthetic OCR is train-only, not internal real-image validation")
            text = annotation["label"]
            if not text or any(character not in OCR_ALPHABET for character in text):
                raise ValueError("OCR label is empty/unsupported; no normalization or repair")
            required_steps = len(text) + sum(a == b for a, b in zip(text, text[1:]))
            if required_steps > 40:
                raise ValueError("Existing OCR row is incompatible with the frozen 40-step CTC head")
        if type(row.get("width")) is not int or type(row.get("height")) is not int:
            raise ValueError("Explicit immutable source dimensions are required")
        _path(self.project, row.get("image_path"), "data/curated")
        return digest

    def dataset(self, graph_id: str, role: str) -> ApprovedCropDataset:
        if graph_id not in self.enabled_tasks or role not in ALLOWED_ROLES:
            raise ValueError("Task/role is not root-approved")
        records = tuple(record for record in self.records
                        if TASK_TO_GRAPH[record.row["task"]] == graph_id and record.row["role"] == role)
        return ApprovedCropDataset(self, graph_id, role, records)


class ApprovedCropDataset:
    def __init__(self, source: ApprovedDevelopment, graph_id: str, role: str,
                 records: tuple[ApprovedSourceRow, ...]) -> None:
        self.source, self.graph_id, self.role, self.records = source, graph_id, role, records

    def __len__(self) -> int:
        return len(self.records)

    def __getitem__(self, index: int) -> PilotCrop:
        record = self.records[index]
        row, annotation = record.row, record.row["existing_annotation"]
        path = _path(self.source.project, row["image_path"], "data/curated")
        if path.stat().st_size > 64 * 1024 * 1024:
            raise ValueError("Approved image exceeds bounded development byte limit")
        raw = _read_hashed(path, row["image_sha256"], "approved image")
        if row.get("image_bytes") is not None and len(raw) != row["image_bytes"]:
            raise ValueError("Approved image byte length differs")
        crop = preprocess_crop(raw, self.graph_id, expected_wh=(row["width"], row["height"]))
        if self.graph_id == "helmet_roi96":
            target = ClassTarget(torch.tensor([0 if annotation["label"] == "helmet" else 1], dtype=torch.long),
                                 torch.tensor([True], dtype=torch.bool))
            supervision = Supervision(classes={"logits": target})
        else:
            symbols = torch.tensor([OCR_ALPHABET.index(character) for character in annotation["label"]],
                                   dtype=torch.long)
            supervision = Supervision(ctc=CTCTarget((symbols,), torch.tensor([True], dtype=torch.bool),
                                                    torch.tensor([40], dtype=torch.long)))
        identity = DevelopmentIdentity(row["sample_id"], row["group_id"], row["role"], row["image_sha256"],
                                       record.annotation_canonical_sha256, self.source.manifest_sha256,
                                       "source_existing_provisional")
        sample = DevelopmentSample(identity, self.graph_id, crop.tensor_chw, supervision)
        sample.validate(crop.tensor_chw.shape)
        return PilotCrop(sample, crop.valid_hw, crop.geometry, {
            "sample_id": row["sample_id"], "group_id": row["group_id"], "role": row["role"],
            "source_image_sha256": row["image_sha256"],
            "annotation_canonical_sha256": record.annotation_canonical_sha256,
            "actual_source_label_status": annotation.get("label_status"),
            "actual_source_review_status": annotation.get("review_status"),
            "actual_source_layout": annotation.get("layout"),
            "source_manifest_fresh_semantic_review": row.get("fresh_semantic_review"),
            "source_manifest_provenance": row.get("source_manifest_provenance"),
            "source_license_key": row.get("source_license_key"),
            "original_annotation_sha256": annotation.get("annotation_sha256"),
            "original_annotation_type": annotation.get("annotation_type"),
            "original_annotation_group_id": annotation.get("group_id"),
            "source_kind": annotation.get("source_kind"),
            "annotation_policy": "source_existing_provisional", "independent_gold": False,
            "source_review_reference": record.approval.get("source_review_reference"),
            "source_review_sha256": record.approval.get("source_review_sha256"),
            "preprocess_sha256": self.source.preprocess_sha256, "geometry": crop.geometry,
        })


def collate_crops(crops: list[PilotCrop]) -> tuple[Tensor, Supervision]:
    if not crops or len({crop.sample.graph_id for crop in crops}) != 1:
        raise ValueError("A batch must contain nonempty crops from one approved graph")
    images = torch.stack([crop.sample.image_chw for crop in crops])
    if crops[0].sample.graph_id == "helmet_roi96":
        indices = torch.cat([crop.sample.supervision.classes["logits"].indices for crop in crops])
        masks = torch.cat([crop.sample.supervision.classes["logits"].valid for crop in crops])
        return images, Supervision(classes={"logits": ClassTarget(indices, masks)})
    targets = [crop.sample.supervision.ctc for crop in crops]
    assert all(target is not None for target in targets)
    return images, Supervision(ctc=CTCTarget(tuple(target.sequences[0] for target in targets),
                                           torch.cat([target.valid for target in targets]),
                                           torch.cat([target.input_lengths for target in targets])))
