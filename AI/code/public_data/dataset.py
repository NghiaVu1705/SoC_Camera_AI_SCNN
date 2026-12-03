"""Pinned public-record dataset that feeds ``software.training.data.TrainingSource`` like the project loader.

A built directory holds ``config.json`` (pins of ``records.jsonl`` and ``splits.json``, the datasets root, the target
policies), ``records.jsonl`` (one ``EITS_PUBLIC_RECORD_1`` per sample) and ``splits.json`` (group -> role). Roles are
``internal_train``, ``internal_validation`` (the dev of the training loop) and ``public_test`` (held out; never given to
``TrainingSource``, only to ``software.public_data.evaluate_public``). Every image is read by path relative to the
datasets root and checked against its byte count and SHA-256 before decoding; a coarse cache entry is keyed by the
recorded SHA-256 and written only after that check, and a later cache hit is not re-verified.

Target options that change train AND dev targets (plate regression cells, coarse positive cells, central radius,
max box) are folded into ``config_pin``, so the training manifest, the resume check and DEV checkpoint selection tell
runs with different targets apart; the gate still compares the unchanged ``records``/``splits`` pins of config.json.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
from pathlib import Path
import tempfile
from typing import Any

import numpy as np
import torch

from software.ml.data import DevelopmentIdentity, DevelopmentSample
from software.ml.losses import OCR_ALPHABET
from software.ml.model import FrameContext
from software.ml.preprocess import canonical_sha256
from software.ml.scnn_dataset import AdapterSample

from .coarse_box_b import BOX_ENCODINGS
from .encoders import EncodeError, coarse_targets, decode_rgb, encode_helmet, encode_ocr_quad, encode_plate, semantic_quad
from .render import render_coarse

RECORD_SCHEMA = "EITS_PUBLIC_RECORD_1"
CONFIG_SCHEMA = "EITS_PUBLIC_DATASET_CONFIG_1"
SPLITS_SCHEMA = "EITS_PUBLIC_GROUP_SPLITS_1"
ROLES = ("internal_train", "internal_validation", "public_test")
CHAR_REPEAT_KEY = r"(\d+:)?[0-9A-Z]"      # 'C' or 'position:C'; C must also be in the OCR alphabet (checked below)
SHAPES = {"perception_coarse": (3, 384, 640), "plate_roi128x192": (3, 128, 192), "helmet_roi96": (3, 96, 96),
          "ocr_line32x160": (1, 32, 160)}
TIME_KEYS = ("epoch", "frame_id", "pts_ns", "expected_frame_step", "max_gap_ns", "reset_reason")
DEFAULT_TARGETS = {"plate_regression_cells": "centre", "coarse_positive_cells": "centre", "coarse_central_radius": None,
                   "coarse_max_box_px": None}
MAX_OCR_CORNER_JITTER = 0.2
COARSE_CATEGORIES = ("vehicle", "rider", "head")


def derived_totals(records: Any) -> dict[str, int]:
    """Builder derivations summed over records (from the record annotations; no image is read)."""
    totals: dict[str, int] = {}
    for row in records:
        for key, value in derived_counts(row.get("annotation", {})).items():
            totals[key] = totals.get(key, 0) + value
    return dict(sorted(totals.items()))


def derived_counts(annotation: dict[str, Any]) -> dict[str, int]:
    """Entities and geometry a builder derived from publisher labels (declared per entity in the records)."""
    counts: dict[str, int] = {}
    for entity in annotation.get("entities", ()):
        for key in ("derivation", "source_unit"):
            value = entity.get(key)
            if value and not str(value).startswith("individual_") and value not in ("motorcycle", "bicycle"):
                counts[str(value)] = counts.get(str(value), 0) + 1
    if annotation.get("roi_source"):
        counts[str(annotation["roi_source"])] = 1
    return counts


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


class PublicDataset:
    """Records of one task and one role from a built public directory."""

    def __init__(self, built_dir: str | Path, task: str, split: str, *, cache_dir: str | Path | None = None,
                 verify_media: bool = True, max_items: int | None = None, negative_ratio: float | None = None,
                 plate_regression_cells: str = "centre", ocr_corner_jitter: float = 0.0,
                 coarse_positive_cells: str = "centre", coarse_central_radius: int | None = None,
                 coarse_max_box_px: dict | None = None, class_repeat: dict[str, int] | None = None,
                 coarse_hflip: bool = False, dataset_repeat: dict[str, int] | None = None,
                 char_repeat: dict[str, int] | None = None, draw_salt: str | None = None,
                 coarse_box_encoding: str = "linear") -> None:
        if task not in SHAPES:
            raise ValueError(f"Unknown task {task!r}")
        if split not in ROLES:
            raise ValueError(f"Unknown role {split!r}")
        if plate_regression_cells not in ("centre", "inside") or coarse_positive_cells not in ("centre", "central"):
            raise ValueError("Unknown plate_regression_cells or coarse_positive_cells")
        if coarse_central_radius is not None and (int(coarse_central_radius) != coarse_central_radius or coarse_central_radius < 0):
            raise ValueError("coarse_central_radius must be a non-negative integer")
        if coarse_max_box_px is not None and (set(coarse_max_box_px) - set(COARSE_CATEGORIES)
                                              or any(not (float(v) > 0) for v in coarse_max_box_px.values())):
            raise ValueError(f"coarse_max_box_px keys must be in {COARSE_CATEGORIES} with positive sizes")
        if coarse_box_encoding not in BOX_ENCODINGS:
            raise ValueError(f"coarse_box_encoding must be one of {BOX_ENCODINGS}")
        if not 0.0 <= ocr_corner_jitter <= MAX_OCR_CORNER_JITTER:
            raise ValueError(f"ocr_corner_jitter must be within [0, {MAX_OCR_CORNER_JITTER}]")
        self.built_dir = Path(built_dir).resolve()
        config_path = self.built_dir / "config.json"
        raw_config = config_path.read_bytes()
        self.config: dict[str, Any] = json.loads(raw_config)
        if self.config.get("schema") != CONFIG_SCHEMA:
            raise ValueError("Not a public dataset config")
        self.config_file_sha256 = hashlib.sha256(raw_config).hexdigest()
        self.target_options = {"plate_regression_cells": plate_regression_cells,
                               "coarse_positive_cells": coarse_positive_cells,
                               "coarse_central_radius": coarse_central_radius,
                               "coarse_max_box_px": None if coarse_max_box_px is None else
                               {k: float(v) for k, v in sorted(coarse_max_box_px.items())}}
        if coarse_box_encoding != "linear":    # only when set: every earlier pin and identity stays byte for byte
            self.target_options["coarse_box_encoding"] = coarse_box_encoding
        pin = self.config_file_sha256 if self.target_options == DEFAULT_TARGETS else canonical_sha256(
            {"config_sha256": self.config_file_sha256, "target_options": self.target_options})
        self.config_pin = {"path": str(config_path), "sha256": pin}
        for key in ("records", "splits"):
            pin = self.config[key]
            if sha256_file(self.built_dir / pin["path"]) != pin["sha256"]:
                raise ValueError(f"{key} file differs from its pin in config.json")
        groups = json.loads((self.built_dir / self.config["splits"]["path"]).read_bytes())
        if groups.get("schema") != SPLITS_SCHEMA:
            raise ValueError("Not a public split map")
        self.groups: dict[str, str] = groups["groups"]
        self.root = Path(self.config["root"])
        rows = []
        with open(self.built_dir / self.config["records"]["path"], "rb") as handle:
            for line in handle:
                if not line.strip():
                    continue
                row = json.loads(line)
                if row.get("schema") != RECORD_SCHEMA or row.get("split") not in ROLES:
                    raise ValueError("Invalid public record")
                if self.groups.get(row["group_id"]) != row["split"]:
                    raise ValueError("Record role differs from its group role")
                if row["graph_id"] == task and row["split"] == split:
                    rows.append(row)
        if not rows:
            raise ValueError(f"No {task} records with role {split}")
        if max_items is not None and len(rows) > max_items:
            # deterministic subset (by hash of the sample id) to bound in-loop DEV evaluation cost
            rows = sorted(rows, key=lambda r: hashlib.sha256(("subset|" + r["sample_id"]).encode()).hexdigest())[:max_items]
            rows.sort(key=lambda r: r["sample_id"])
        self.records = tuple(rows)
        self.task, self.split = task, split
        # Train-only options (negative subsampling, OCR corner jitter) change what the model is fed but not the dev, so
        # they cannot enter config_pin (train and dev pins must match); they enter the train membership instead, which
        # the training manifest and its resume check cover.
        if class_repeat is not None and (task != "helmet_roi96" or any(int(v) != v or v < 1 for v in class_repeat.values())):
            raise ValueError("class_repeat is for helmet_roi96, with integer repeats >= 1")
        if dataset_repeat is not None and any(int(v) != v or v < 1 for v in dataset_repeat.values()):
            raise ValueError("dataset_repeat needs integer repeats >= 1")
        if char_repeat is not None and (task != "ocr_line32x160" or any(
                not re.fullmatch(CHAR_REPEAT_KEY, k) or k[-1] not in OCR_ALPHABET or int(v) != v or v < 1
                for k, v in char_repeat.items())):
            raise ValueError("char_repeat is for ocr_line32x160: 'C' (anywhere) or 'position:C' keys with C in the OCR "
                             "alphabet, integer repeats >= 1")
        if draw_salt is not None and (type(draw_salt) is not str or not draw_salt or "|" in draw_salt):
            raise ValueError("draw_salt must be a non-empty string without '|'")
        repeat = dict(class_repeat or {}) if split == "internal_train" else {}
        by_dataset = dict(dataset_repeat or {}) if split == "internal_train" else {}
        by_char = dict(char_repeat or {}) if split == "internal_train" else {}
        self.train_options = {"negative_ratio": negative_ratio if split == "internal_train" else None,
                              "ocr_corner_jitter": ocr_corner_jitter if split == "internal_train" else 0.0}
        if repeat:
            self.train_options["class_repeat"] = {k: int(v) for k, v in sorted(repeat.items())}
        if by_dataset:
            self.train_options["dataset_repeat"] = {k: int(v) for k, v in sorted(by_dataset.items())}
        if by_char:
            self.train_options["char_repeat"] = {k: int(v) for k, v in sorted(by_char.items())}
        # copy number of every row (0 = the row itself, 1.. = repeats): each copy draws its own random stream
        self._copy = [0] * len(self.records)
        self.rows_before_repeats = len(self.records)

        def char_hit(key: str, text: str) -> bool:
            if ":" not in key:
                return key in text
            position, char = int(key.split(":")[0]), key.split(":", 1)[1]
            return position < len(text) and text[position] == char
        # base rows each repeat key matches (train_public refuses a key that matches no row of any public part)
        self.repeat_matches = {name: {key: sum(1 for row in self.records if hit(key, row)) for key in keys}
                               for name, keys, hit in (
                                   ("class_repeat", repeat, lambda key, row: row["annotation"].get("label") == key),
                                   ("dataset_repeat", by_dataset, lambda key, row: row["dataset"] == key),
                                   ("char_repeat", by_char,
                                    lambda key, row: char_hit(key, row["annotation"].get("text") or "")))
                               if keys}
        if repeat or by_dataset or by_char:
            # Repeats (train role) duplicate rows, so every per-index view (frame contexts of the coarse windows,
            # samplers) stays aligned; the leakage checks use sets of ids and are unaffected.
            # OCR plates containing a listed character ('C' anywhere, 'p:C' at position p) are served that many times
            # (the largest count wins), so a rare glyph in a fixed slot (CCPD-Green 'F' after the city letter: 12 %;
            # a city letter other than A: 2 %) is not drowned by the slot's usual character.
            def char_factor(text: str) -> int:
                return max([int(v) for k, v in by_char.items() if char_hit(k, text)] or [1])
            expanded, copies = [], []
            for row in self.records:
                factor = (int(repeat.get(row["annotation"].get("label"), 1)) * int(by_dataset.get(row["dataset"], 1))
                          * char_factor(row["annotation"].get("text") or ""))
                expanded.extend([row] * factor)
                copies.extend(range(factor))
            self.records, self._copy = tuple(expanded), copies
        # Horizontal flip of coarse frames (train role, 50 % per access, seeded like the negative draw).
        self.coarse_hflip = bool(coarse_hflip) and split == "internal_train" and task == "perception_coarse"
        if self.coarse_hflip:
            self.train_options["coarse_hflip"] = True
        self._index = list(range(len(self.records)))
        members = [row["sample_id"] for row in self.records]
        self.membership_sha256 = (canonical_sha256(members) if self.train_options == {"negative_ratio": None,
                                                                                         "ocr_corner_jitter": 0.0}
                                  else canonical_sha256({"members": members, "train_options": self.train_options}))
        self.cache_dir = Path(cache_dir) if cache_dir is not None else None
        self.verify_media = verify_media
        # Negative subsampling balances the mean-reduced BCE; train role only, so DEV/test precision sees every negative.
        # The draw is seeded by (sample id, copy number, access count): reproducible for a deterministic training order.
        # The access counters live in this object only, so a process resumed after epoch 0 would replay draws already
        # trained on; train_public gives such a resume its own ``draw_salt`` (the checkpoint's global step), which moves
        # every draw into a key space no earlier process of the run used: it never repeats a draw, and it is not
        # bit-identical to an uninterrupted run. A resume inside epoch 0 needs no salt and stays exact
        # (train_public.resume_draw_salt). draw_salt enters no pin or membership: a resume keeps its manifest.
        self.negative_ratio = negative_ratio if split == "internal_train" else None
        self.draw_salt = draw_salt
        self._access: dict[int, int] = {}
        self.plate_regression_cells = plate_regression_cells
        self.coarse_positive_cells = coarse_positive_cells
        self.coarse_central_radius = coarse_central_radius
        self.coarse_max_box_px = coarse_max_box_px
        self.coarse_box_encoding = coarse_box_encoding
        # OCR corner jitter (train role only): each corner moves by up to the fraction of the plate width/height, so
        # the reader tolerates the corners a plate head predicts; seeded like the negative draw.
        self.ocr_corner_jitter = ocr_corner_jitter if split == "internal_train" else 0.0

    def _rng(self, index: int, sample_id: str) -> np.random.Generator | None:
        if self.negative_ratio is None and not self.ocr_corner_jitter and not self.coarse_hflip:
            return None
        count = self._access.get(index, 0)
        self._access[index] = count + 1
        copy = self._copy[self._index[index]]
        # copy 0 of an unsalted run keeps the original key, so runs without repeats or resume draw exactly as before
        key = "|".join(["neg", sample_id] + ([self.draw_salt] if self.draw_salt else []) + ([f"copy{copy}"] if copy else [])
                       + [str(count)])
        return np.random.default_rng(int.from_bytes(hashlib.sha256(key.encode()).digest()[:8], "little"))

    def pin_draw_count(self, index: int, count: int) -> None:
        """Make the next draw of row ``index`` use the access count ``count`` (audit fix 07/11/2026).

        The key of a draw counts the visits of the row by THIS object. A caller that reads the rows in several processes
        (the batched trainer's DataLoader workers, each with its own copy of the dataset) would replay draws: a worker
        that meets a row for the first time starts at count 0 again, whatever the epoch. A caller that knows the visit
        number (the epoch) pins it before reading the row, so the key is the same in every process and independent of
        the worker count. The count still advances by one after the read, as always. ``train_public`` never calls this:
        its counters stay the number of earlier reads of the row in its one process (the frozen Trainer's train audit
        reads included), so its draws are exactly as before."""
        if not 0 <= index < len(self._index):
            raise IndexError(index)
        if int(count) != count or count < 0:
            raise ValueError("a draw count is a non-negative integer")
        self._access[index] = int(count)

    def __len__(self) -> int:
        return len(self._index)

    def _raw(self, image: dict[str, Any]) -> bytes:
        path = self.root / image["path"]
        raw = path.read_bytes()
        if len(raw) != image["bytes"]:
            raise ValueError("Image byte count differs from its record")
        if self.verify_media and hashlib.sha256(raw).hexdigest() != image["sha256"]:
            raise ValueError("Image SHA-256 differs from its record")
        return raw

    def _coarse_pixels(self, image: dict[str, Any]) -> tuple[np.ndarray, np.ndarray]:
        cache = None if self.cache_dir is None else self.cache_dir / (image["sha256"] + ".npz")
        if cache is not None and cache.exists():
            with np.load(cache) as stored:
                return stored["chw"], stored["valid"]
        pixels, _ = decode_rgb(self._raw(image))
        if pixels.shape[1] != image["width"] or pixels.shape[0] != image["height"]:
            raise ValueError("Decoded size differs from the record")
        chw, valid, _ = render_coarse(pixels)
        if cache is not None:
            # one temporary name per writer: processes sharing the cache directory never rename each other's file
            cache.parent.mkdir(parents=True, exist_ok=True)
            handle, temporary = tempfile.mkstemp(prefix=image["sha256"] + ".", suffix=".tmp.npz", dir=cache.parent)
            try:
                os.fchmod(handle, 0o644)                    # mkstemp creates 0600; cache entries stay world-readable
                with os.fdopen(handle, "wb") as stream:
                    np.savez(stream, chw=chw, valid=valid)
                os.replace(temporary, cache)
            except BaseException:
                Path(temporary).unlink(missing_ok=True)
                raise
        return chw, valid

    def __getitem__(self, index: int) -> AdapterSample:
        row = self.records[self._index[index]]
        image, annotation, task = row["image"], row["annotation"], row["graph_id"]
        frame = None
        if task == "perception_coarse":
            chw, valid_px = self._coarse_pixels(image)
            rng = self._rng(index, row["sample_id"])
            flip = bool(self.coarse_hflip and rng.random() < 0.5)
            if flip:
                chw, valid_px = np.ascontiguousarray(chw[:, :, ::-1]), np.ascontiguousarray(valid_px[:, ::-1])
            geometry, supervision = coarse_targets(image["width"], image["height"], annotation["entities"],
                                                   annotation["coverage"], annotation.get("ignore_regions", ()),
                                                   negative_ratio=self.negative_ratio, rng=rng, mirror=flip,
                                                   positive_cells=self.coarse_positive_cells,
                                                   central_radius=self.coarse_central_radius,
                                                   max_box_px=self.coarse_max_box_px,
                                                   box_encoding=self.coarse_box_encoding)
            tensor, valid = torch.from_numpy(chw.astype(np.float32) / np.float32(128)), torch.from_numpy(valid_px)
            frame = FrameContext(**{key: row["time"][key] for key in TIME_KEYS})
        elif task == "plate_roi128x192":
            pixels, _ = decode_rgb(self._raw(image))
            tensor, valid, geometry, supervision = encode_plate(pixels, annotation["roi"], annotation["plate_bbox"],
                                                                annotation["corners"], annotation.get("exhaustive", False),
                                                                negative_ratio=self.negative_ratio,
                                                                rng=self._rng(index, row["sample_id"]),
                                                                corner_order=annotation.get("corner_order", "topmost_first"),
                                                                regression_cells=self.plate_regression_cells)
        elif task == "helmet_roi96":
            tensor, valid, geometry, supervision = encode_helmet(self._raw(image), image["width"], image["height"],
                                                                 annotation["crop_bbox"], annotation["label"])
        else:
            pixels, _ = decode_rgb(self._raw(image))
            corners = annotation["corners"]
            jittered = None
            if self.ocr_corner_jitter:
                rng = self._rng(index, row["sample_id"])
                quad = np.asarray(semantic_quad(corners), dtype=np.float64)
                size = np.array([np.linalg.norm(quad[1] - quad[0]), np.linalg.norm(quad[3] - quad[0])])
                for _ in range(8):           # redraw a jitter that would shear the plate into an unreadable quad
                    candidate = (quad + rng.uniform(-1, 1, size=(4, 2)) * self.ocr_corner_jitter * size).tolist()
                    try:
                        jittered = encode_ocr_quad(pixels, candidate, annotation["text"],
                                                   crop_left_fraction=annotation.get("crop_left_fraction", 0.0))
                        break
                    except EncodeError:
                        continue
            tensor, valid, geometry, supervision = jittered or encode_ocr_quad(
                pixels, corners, annotation["text"], crop_left_fraction=annotation.get("crop_left_fraction", 0.0))
            geometry["corner_jitter"] = self.ocr_corner_jitter if jittered else 0.0
        role = row["split"] if row["split"] != "public_test" else "internal_validation"
        identity = DevelopmentIdentity(row["sample_id"], row["group_id"], role, image["sha256"],
                                       canonical_sha256(annotation), self.config["splits"]["sha256"],
                                       "source_existing_provisional")
        sample = DevelopmentSample(identity, task, tensor, supervision, frame)
        if row["split"] != "public_test":
            sample.validate(SHAPES[task])
        # Helmet and OCR tensors come from the project's own P0 crop preprocessing, so they share its profile ids
        # (and may share a batch with rc3 rows); coarse and plate use the public letterbox ports.
        profile = {"helmet_roi96": "P0_HELMET_V1", "ocr_line32x160": "P0_OCR_LINE_V1"}.get(task, "PUBLIC_" + task.upper() + "_V1")
        provenance = {"sample_id": row["sample_id"], "profile_id": profile,
                      "label_source": "publisher",
                      "annotation": {"method": "source_existing", "source_ref": row["dataset"], "label_source": "publisher"},
                      "dataset": row["dataset"], "licence": row["licence"], "role": row["split"],
                      "target_policy": geometry.get("target_policy"), "annotation_sha256": canonical_sha256(annotation),
                      "source_image_sha256": image["sha256"], "time": row.get("time"),
                      "derived_by_builder": derived_counts(annotation), "target_options": self.target_options,
                      "independent_gold": False, "temporal_qualified": False}
        return AdapterSample(sample, valid, geometry, provenance)
