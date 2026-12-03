"""Deterministic synthetic datasets for loop smoke runs. THESE ARE NOT DATA.

Every sample is drawn from a seeded generator and says nothing about real
imagery, annotation quality or model quality; they exist only to show that the
training loop, losses, checkpoints and evaluation run end to end. Targets have
exactly the shapes, dtypes and cell conventions of the real loader
(``software.ml.scnn_dataset``); the channel meaning is in ``losses.py``.
Provenance carries ``label_source = "synthetic"`` (configurable only so that
guard tests can mark samples ``machine_draft``).

``generate`` returns ``(image, Supervision, extras)``; ``__getitem__`` wraps it
into the real ``AdapterSample`` so that ``collate_samples`` is reused.
"""
from __future__ import annotations

import math
from typing import Any

import torch
from torch import Tensor

from software.ml.data import DevelopmentIdentity, DevelopmentSample
from software.ml.losses import ClassTarget, CTCTarget, DenseTarget, OCR_ALPHABET, Supervision
from software.ml.model import FrameContext
from software.ml.preprocess import canonical_sha256
from software.ml.scnn_dataset import AdapterSample

from .data import LABEL_SOURCE_CLASSES, check_split, stable_seed

SYNTHETIC_VERSION = "EITS_SCNN_SYNTHETIC_1"
GLYPH_ROWS, GLYPH_COLS, GLYPH_SCALE, GLYPH_GAP, LINE_MARGIN = 7, 5, 3, 4, 6
GLYPH_SLOT = GLYPH_COLS * GLYPH_SCALE + GLYPH_GAP
FRAME_PTS_STEP_NS = 33_333_333


def _uniform(generator: torch.Generator, low: float, high: float) -> float:
    return low + (high - low) * float(torch.rand(1, generator=generator))


def _randint(generator: torch.Generator, low: int, high: int) -> int:
    """Uniform integer in [low, high]."""
    return low + int(torch.randint(0, high - low + 1, (1,), generator=generator))


def _lattice(u8: Tensor) -> Tensor:
    """Round to the u8 lattice and normalise like the loaders: (u8 - 128) / 128."""
    return (torch.round(u8).clamp(0.0, 255.0) - 128.0) / 128.0


def _grid(height: int, width: int) -> tuple[Tensor, Tensor]:
    ys, xs = torch.meshgrid(torch.arange(height, dtype=torch.float32) + 0.5,
                            torch.arange(width, dtype=torch.float32) + 0.5, indexing="ij")
    return ys, xs


def _background_cells(rows: int, cols: int, stride: int, content: tuple[int, int, int, int],
                      boxes: list[tuple[float, float, float, float]], keep_fraction: float,
                      generator: torch.Generator) -> Tensor:
    """Authorised background cells, as the loader's reviewed-background rule.

    A cell qualifies when it lies fully inside ``content`` (left, top, right,
    bottom) and its footprint is strictly disjoint from every box. A seeded
    ``keep_fraction`` thins the set (the random draw is always consumed).
    """
    left, top, right, bottom = content
    ys = torch.arange(rows)[:, None] * stride
    xs = torch.arange(cols)[None, :] * stride
    free = (xs >= left) & (xs + stride <= right) & (ys >= top) & (ys + stride <= bottom)
    for x1, y1, x2, y2 in boxes:
        free &= (xs + stride < x1) | (xs > x2) | (ys + stride < y1) | (ys > y2)
    return free & (torch.rand(rows, cols, generator=generator) < keep_fraction)


class SyntheticDataset:
    """Base class: deterministic per-index generation wrapped as ``AdapterSample``."""

    synthetic = True
    task = ""

    def __init__(self, split: str, *, size: int, seed: int = 0, label_source: str = "synthetic",
                 unlabeled_every: int = 0, **options: Any) -> None:
        if size < 1 or unlabeled_every < 0:
            raise ValueError("size must be positive and unlabeled_every non-negative")
        if label_source not in LABEL_SOURCE_CLASSES:
            raise ValueError(f"Unknown label_source {label_source!r}")
        self.split, self.size, self.seed = check_split(split), size, seed
        self.label_source, self.unlabeled_every, self.options = label_source, unlabeled_every, options

    def __len__(self) -> int:
        return self.size

    @property
    def manifest_sha256(self) -> str:
        return canonical_sha256({"version": SYNTHETIC_VERSION, "task": self.task, "split": self.split,
                                 "size": self.size, "seed": self.seed, "label_source": self.label_source,
                                 "unlabeled_every": self.unlabeled_every, "options": self.options})

    def rng(self, *parts: object) -> torch.Generator:
        return torch.Generator().manual_seed(stable_seed(SYNTHETIC_VERSION, self.task, self.split, self.seed, *parts))

    def generate(self, index: int) -> tuple[Tensor, Supervision, dict[str, Any]]:
        raise NotImplementedError

    def __getitem__(self, index: int) -> AdapterSample:
        if not 0 <= index < self.size:
            raise IndexError(index)
        image, supervision, extras = self.generate(index)
        unlabeled = bool(self.unlabeled_every) and index % self.unlabeled_every == 0
        if unlabeled:
            supervision = Supervision()
        sample_id = f"syn-{self.task}-{self.split}-{self.seed}-{index}"
        digest = canonical_sha256(sample_id)
        identity = DevelopmentIdentity(
            sample_id, f"group-{sample_id}", "internal_train" if self.split == "train" else "internal_validation",
            digest, digest, self.manifest_sha256, "unannotated" if unlabeled else "source_existing_provisional")
        frame = extras.get("frame")
        sample = DevelopmentSample(identity, self.task, image, supervision, frame)
        sample.validate(tuple(image.shape))
        provenance = {
            "sample_id": sample_id, "profile_id": f"SYNTHETIC_{self.task}_V1", "label_source": self.label_source,
            "annotation": {"method": "synthetic_generator", "source_ref": f"software.training.synthetic:{self.task}"},
            "annotation_sha256": digest, "ocr": None, "source_image_sha256": digest, "independent_gold": False,
            "training_authorized": False, "temporal_qualified": False, "synthetic": True, "split": self.split,
            "time": None if frame is None else {"kind": "synthetic", "epoch": frame.epoch, "frame_id": frame.frame_id},
            "truth": extras.get("truth"), "parent_confirmed": extras.get("parent_confirmed", True)}
        return AdapterSample(sample, extras["valid_pixels"], {"profile": "SYNTHETIC", "synthetic": True}, provenance)


# --------------------------------------------------------------------------- helmet

def render_helmet_pattern(label: int, *, size: int = 96, shift: float = 0.0, base: float = 120.0,
                          amp: float = 70.0) -> Tensor:
    """Noise-free (size, size) pattern in u8 units; each class is mirror-symmetric about its centre.

    0 helmet: bright dome above a dark visor band; 1 no_helmet: face disc between
    two dark hair bars; 2 unverifiable: weak horizontal texture.
    """
    ys, xs = _grid(size, size)
    dx = xs - (size / 2 + shift)
    image = torch.full((size, size), base)
    if label == 0:
        dome = (dx / (0.30 * size)) ** 2 + ((ys - 0.40 * size) / (0.28 * size)) ** 2 <= 1.0
        visor = (dx.abs() <= 0.30 * size) & (ys >= 0.55 * size) & (ys <= 0.64 * size)
        image = image + amp * dome - amp * visor
    elif label == 1:
        face = (dx / (0.20 * size)) ** 2 + ((ys - 0.52 * size) / (0.26 * size)) ** 2 <= 1.0
        bars = (dx.abs() >= 0.30 * size) & (dx.abs() <= 0.38 * size) & (ys >= 0.15 * size) & (ys <= 0.80 * size)
        image = image + 0.5 * amp * face - amp * bars
    elif label == 2:
        image = image + 12.0 * torch.sin(2.0 * math.pi * ys / 14.0)
    else:
        raise ValueError("Helmet class must be 0, 1 or 2")
    return image


class SyntheticHelmet(SyntheticDataset):
    """3x96x96 crops whose class (index % 3) is a simple pattern; some crops are padded like P0."""

    task = "helmet_roi96"

    def generate(self, index: int) -> tuple[Tensor, Supervision, dict[str, Any]]:
        g = self.rng("item", index)
        label = index % 3
        pattern = render_helmet_pattern(label, shift=_uniform(g, -4, 4), base=_uniform(g, 90, 160),
                                        amp=_uniform(g, 55, 80))
        tint = torch.tensor([_uniform(g, -8, 8) for _ in range(3)])
        image = _lattice(pattern[None] + tint[:, None, None] + torch.randn(3, 96, 96, generator=g) * 4.0)
        width = _randint(g, 64, 96) if bool(torch.rand(1, generator=g) < 0.5) else 96
        valid = torch.zeros(96, 96, dtype=torch.bool)
        left = (96 - width) // 2
        valid[:, left:left + width] = True
        image = torch.where(valid.unsqueeze(0), image, torch.zeros(()))
        supervision = Supervision(classes={"logits": ClassTarget(torch.tensor([label], dtype=torch.long),
                                                                 torch.tensor([True]))})
        return image, supervision, {"valid_pixels": valid, "truth": {"label": label}}


# --------------------------------------------------------------------------- ocr

def _build_glyphs(count: int, seed: int = 20261024) -> Tensor:
    """Fixed random glyph bitmaps; none mirror-symmetric, none equal to another glyph or its mirror."""
    generator = torch.Generator().manual_seed(seed)
    bank: list[Tensor] = []
    while len(bank) < count:
        candidate = torch.rand(GLYPH_ROWS, GLYPH_COLS, generator=generator) < 0.5
        mirrored = candidate.flip(-1)
        if not 10 <= int(candidate.sum()) <= 24 or torch.equal(candidate, mirrored):
            continue
        if any(torch.equal(candidate, b) or torch.equal(mirrored, b) for b in bank):
            continue
        bank.append(candidate)
    return torch.stack(bank)


GLYPHS = _build_glyphs(len(OCR_ALPHABET))


def render_text_line(symbols: list[int], *, background: float, ink: float, offset_y: int = 0) -> Tensor:
    """Noise-free (32, content_width) u8-unit canvas of the symbols' glyphs."""
    glyph_h, glyph_w = GLYPH_ROWS * GLYPH_SCALE, GLYPH_COLS * GLYPH_SCALE
    width = 2 * LINE_MARGIN + len(symbols) * GLYPH_SLOT - GLYPH_GAP
    canvas = torch.full((32, width), background)
    top = (32 - glyph_h) // 2 + offset_y
    for k, symbol in enumerate(symbols):
        bitmap = GLYPHS[symbol].repeat_interleave(GLYPH_SCALE, 0).repeat_interleave(GLYPH_SCALE, 1)
        left = LINE_MARGIN + k * GLYPH_SLOT
        window = canvas[top:top + glyph_h, left:left + glyph_w]
        window[bitmap] = ink
    return canvas


class SyntheticOcr(SyntheticDataset):
    """1x32x160 text lines of 1-6 random symbols rendered with the fixed glyph bank.

    ``alphabet`` restricts the symbols drawn (class indices stay those of OCR_ALPHABET).
    """

    task = "ocr_line32x160"

    def __init__(self, split: str, *, size: int, seed: int = 0, alphabet: str = OCR_ALPHABET, **kwargs: Any) -> None:
        if not alphabet or any(c not in OCR_ALPHABET for c in alphabet):
            raise ValueError("alphabet must be a non-empty subset of OCR_ALPHABET")
        super().__init__(split, size=size, seed=seed, alphabet=alphabet, **kwargs)
        self.symbols = [OCR_ALPHABET.index(c) for c in alphabet]

    def generate(self, index: int) -> tuple[Tensor, Supervision, dict[str, Any]]:
        g = self.rng("item", index)
        length = _randint(g, 1, 6)
        sequence = [self.symbols[_randint(g, 0, len(self.symbols) - 1)] for _ in range(length)]
        canvas = render_text_line(sequence, background=_uniform(g, 150, 215), ink=_uniform(g, 30, 90),
                                  offset_y=_randint(g, -3, 3))
        line = _lattice(canvas + torch.randn(canvas.shape, generator=g) * 3.0)
        width = line.shape[1]
        left = (160 - width) // 2
        image = torch.zeros(1, 32, 160)
        image[0, :, left:left + width] = line
        valid = torch.zeros(32, 160, dtype=torch.bool)
        valid[:, left:left + width] = True
        tensor = torch.tensor(sequence, dtype=torch.long)
        repeats = int((tensor[1:] == tensor[:-1]).sum())
        if length + repeats > 40:
            raise RuntimeError("Synthetic CTC target violates len + repeats <= 40")
        supervision = Supervision(ctc=CTCTarget((tensor,), torch.tensor([True]), torch.tensor([40], dtype=torch.long)))
        return image, supervision, {"valid_pixels": valid,
                                    "truth": {"text": "".join(OCR_ALPHABET[s] for s in sequence)}}


# --------------------------------------------------------------------------- plate

def plate_target(corners: list[tuple[float, float]], *, readable: bool | None,
                 background: Tensor | None) -> tuple[Tensor, Tensor]:
    """The (1, 10, 16, 24) plate target of one plate, as the loader builds it.

    ``corners`` are TL, TR, BR, BL in letterboxed pixels; the objectness cell is
    that of the corner bounding-box centre; ``background`` is an optional
    (16, 24) bool mask of authorised negative cells (channel 0 only).
    """
    values, valid = torch.zeros(1, 10, 16, 24), torch.zeros(1, 10, 16, 24, dtype=torch.bool)
    xs, ys = [p[0] for p in corners], [p[1] for p in corners]
    col, row = int((min(xs) + max(xs)) / 2 // 8), int((min(ys) + max(ys)) / 2 // 8)
    values[0, 0, row, col], valid[0, 0, row, col] = 1.0, True
    for i, (px, py) in enumerate(corners):
        values[0, 1 + 2 * i, row, col] = (px - (8 * col + 4)) / 8
        values[0, 2 + 2 * i, row, col] = (py - (8 * row + 4)) / 8
    valid[0, 1:9, row, col] = True
    if readable is not None:
        values[0, 9, row, col], valid[0, 9, row, col] = float(readable), True
    if background is not None:
        valid[0, 0] |= background
    return values, valid


class SyntheticPlate(SyntheticDataset):
    """3x128x192 plate ROIs: a slightly tilted bright rectangle with four corners.

    Options: ``negative_keep_fraction`` thins the authorised background cells
    (1.0 = every qualifying cell, as the real reviewed-background rule),
    ``empty_every`` makes every n-th sample plate-free (background only),
    ``unconfirmed_every`` marks every n-th plate's parent as unconfirmed (DEC-8).
    """

    task = "plate_roi128x192"

    def __init__(self, split: str, *, size: int, seed: int = 0, negative_keep_fraction: float = 1.0,
                 empty_every: int = 0, unconfirmed_every: int = 0, **kwargs: Any) -> None:
        if not 0.0 <= negative_keep_fraction <= 1.0:
            raise ValueError("negative_keep_fraction must lie in [0, 1]")
        super().__init__(split, size=size, seed=seed, negative_keep_fraction=negative_keep_fraction,
                         empty_every=empty_every, unconfirmed_every=unconfirmed_every, **kwargs)

    def generate(self, index: int) -> tuple[Tensor, Supervision, dict[str, Any]]:
        g = self.rng("item", index)
        opts = self.options
        rw, rh = (192, 176, 160)[_randint(g, 0, 2)], (128, 112)[_randint(g, 0, 1)]
        left, top = (192 - rw) // 2, (128 - rh) // 2
        a, b, theta = _uniform(g, 24, 44), _uniform(g, 9, 16), math.radians(_uniform(g, 0, 5))
        readable = bool(torch.rand(1, generator=g) < 0.7)
        plate_value, ink_value = _uniform(g, 185, 235), _uniform(g, 20, 60)
        sin, cos = math.sin(theta), math.cos(theta)
        local = [(-a, -b), (a, -b), (a, b), (-a, b)]
        rotated = [(x * cos - y * sin, x * sin + y * cos) for x, y in local]
        half_w, half_h = max(abs(x) for x, _ in rotated), max(abs(y) for _, y in rotated)
        cx = _uniform(g, left + half_w + 4, left + rw - half_w - 4)
        cy = _uniform(g, top + half_h + 4, top + rh - half_h - 4)
        corners = [(float(round(cx + x)), float(round(cy + y))) for x, y in rotated]
        empty = bool(opts["empty_every"]) and index % opts["empty_every"] == 0
        ys, xs = _grid(128, 192)
        scene = 50.0 + 70.0 * torch.rand(1, generator=g) + 0.12 * xs - 0.08 * ys
        u = (xs - cx) * cos + (ys - cy) * sin
        v = -(xs - cx) * sin + (ys - cy) * cos
        if not empty:
            inside = (u.abs() <= a) & (v.abs() <= b)
            border = inside & ((u.abs() > a - 2) | (v.abs() > b - 2))
            text = inside & readable & (v.abs() < 0.55 * b) & (u.abs() < a - 6) & (torch.floor(u / 5) % 2 == 0)
            scene = torch.where(inside, torch.full_like(scene, plate_value), scene)
            scene = torch.where(border | text, torch.full_like(scene, ink_value), scene)
        picture = _lattice(scene[None].expand(3, -1, -1) + torch.randn(3, 128, 192, generator=g) * 3.0)
        valid = torch.zeros(128, 192, dtype=torch.bool)
        valid[top:top + rh, left:left + rw] = True
        picture = torch.where(valid.unsqueeze(0), picture, torch.zeros(()))
        boxes = [] if empty else [(min(p[0] for p in corners), min(p[1] for p in corners),
                                   max(p[0] for p in corners), max(p[1] for p in corners))]
        background = _background_cells(16, 24, 8, (left, top, left + rw, top + rh), boxes,
                                       opts["negative_keep_fraction"], g)
        if empty:
            values, mask = torch.zeros(1, 10, 16, 24), torch.zeros(1, 10, 16, 24, dtype=torch.bool)
            mask[0, 0] = background
        else:
            values, mask = plate_target(corners, readable=readable, background=background)
        confirmed = not (opts["unconfirmed_every"] and index % opts["unconfirmed_every"] == 0)
        truth = {"present": not empty, "corners": corners, "readable": readable}
        return picture, Supervision(dense={"corners": DenseTarget(values, mask)}), {
            "valid_pixels": valid, "truth": truth, "parent_confirmed": confirmed}


# --------------------------------------------------------------------------- coarse

Box = tuple[float, float, float, float]
_COLOURS = {"vehicle": (45.0, 60.0, 160.0), "rider": (225.0, 125.0, 45.0), "head": (240.0, 230.0, 70.0)}


def _centre(box: Box) -> tuple[float, float]:
    return (box[0] + box[2]) / 2, (box[1] + box[3]) / 2


def coarse_targets(vehicles: list[dict[str, Any]], background: dict[str, Tensor] | None) -> Supervision:
    """The loader's vehicle_head / rider_head targets for synthetic entities in letterboxed pixels.

    Each entry holds ``box``, ``motorcycle``, ``contact`` (x, y), ``rider`` and
    ``head`` boxes; the head carries a full-visibility flag and a confirmed
    head-to-rider association. ``background`` optionally maps "vehicle",
    "rider", "head" to bool masks of authorised negative cells.
    """
    values = {"vehicle_head": torch.zeros(1, 8, 48, 80), "rider_head": torch.zeros(1, 13, 96, 160)}
    valid = {key: torch.zeros(value.shape, dtype=torch.bool) for key, value in values.items()}

    def put(head: str, stride: int, box: Box, channels: tuple[int, int, int, int, int]) -> tuple[int, int]:
        qx, qy = _centre(box)
        col, row = int(qx // stride), int(qy // stride)
        cells = (1.0, (box[2] - box[0]) / stride, (box[3] - box[1]) / stride, qx / stride - col, qy / stride - row)
        for channel, value in zip(channels, cells):
            if valid[head][0, channel, row, col]:
                raise RuntimeError("Synthetic target cell collision")
            values[head][0, channel, row, col], valid[head][0, channel, row, col] = value, True
        return row, col

    for entity in vehicles:
        box = entity["box"]
        row, col = put("vehicle_head", 8, box, (0, 2, 3, 4, 5))
        qx, qy = _centre(box)
        for channel, value in ((1, float(entity["motorcycle"])), (6, (entity["contact"][0] - qx) / 8),
                               (7, (entity["contact"][1] - qy) / 8)):
            values["vehicle_head"][0, channel, row, col], valid["vehicle_head"][0, channel, row, col] = value, True
        put("rider_head", 4, entity["rider"], (0, 1, 2, 3, 4))
        row, col = put("rider_head", 4, entity["head"], (5, 6, 7, 8, 9))
        (hx, hy), (rx, ry) = _centre(entity["head"]), _centre(entity["rider"])
        for channel, value in ((10, (rx - hx) / 4), (11, (ry - hy) / 4), (12, float(entity["full_visible"]))):
            values["rider_head"][0, channel, row, col], valid["rider_head"][0, channel, row, col] = value, True
    if background is not None:
        valid["vehicle_head"][0, 0] |= background["vehicle"]
        valid["rider_head"][0, 0] |= background["rider"]
        valid["rider_head"][0, 5] |= background["head"]
    return Supervision(dense={key: DenseTarget(values[key], valid[key]) for key in values})


class SyntheticCoarse(SyntheticDataset):
    """3x384x640 frames in 2-frame sequences (index 2s, 2s+1) of moving vehicle/rider/head blobs.

    ``size`` counts frames and must be even. ``negative_keep_fraction`` thins the
    authorised background cells of the three objectness channels.
    """

    task = "perception_coarse"

    def __init__(self, split: str, *, size: int, seed: int = 0, negative_keep_fraction: float = 0.05,
                 **kwargs: Any) -> None:
        if size % 2 or not 0.0 <= negative_keep_fraction <= 1.0:
            raise ValueError("size must be even and negative_keep_fraction must lie in [0, 1]")
        super().__init__(split, size=size, seed=seed, negative_keep_fraction=negative_keep_fraction, **kwargs)

    def frame_contexts(self) -> list[FrameContext]:
        return [self._context(i) for i in range(self.size)]

    def _context(self, index: int) -> FrameContext:
        sequence, k = divmod(index, 2)
        return FrameContext(f"syn-{self.split}-{self.seed}-{sequence}", k, k * FRAME_PTS_STEP_NS,
                            reset_reason="clip_start" if k == 0 else None)

    def _scene(self, sequence: int) -> list[dict[str, Any]]:
        g = self.rng("scene", sequence)
        count = 1 + sequence % 2
        scene = []
        for k in range(count):
            motorcycle = (sequence + k) % 2 == 0
            w = _uniform(g, 30, 50) if motorcycle else _uniform(g, 80, 120)
            h = _uniform(g, 60, 90) if motorcycle else _uniform(g, 40, 60)
            slot = k if count == 2 else (sequence // 2) % 2
            lo, hi = 24 + 320 * slot, 296 + 320 * slot - w
            x1, y1 = _uniform(g, lo, hi), _uniform(g, 60, 384 - 24 - h)
            vx = max(min(_uniform(g, -12, 12), hi - x1), lo - x1)
            vy = max(min(_uniform(g, -8, 8), 384 - 24 - h - y1), 60 - y1)
            scene.append({"x1": x1, "y1": y1, "w": w, "h": h, "vx": vx, "vy": vy, "motorcycle": motorcycle,
                          "full_visible": bool(torch.rand(1, generator=g) < 0.6),
                          "shade": _uniform(g, -15, 15)})
        return scene

    def entities(self, index: int) -> list[dict[str, Any]]:
        """Vehicle/rider/head entities of frame ``index`` in letterboxed pixels (also the truth)."""
        sequence, k = divmod(index, 2)
        entities = []
        for spec in self._scene(sequence):
            x1, y1, w, h = spec["x1"] + k * spec["vx"], spec["y1"] + k * spec["vy"], spec["w"], spec["h"]
            cx, rider_w = x1 + w / 2, 0.45 * w
            rider_top = y1 - 0.45 * h
            head_w = 0.6 * rider_w
            entities.append({
                "box": (x1, y1, x1 + w, y1 + h), "motorcycle": spec["motorcycle"], "contact": (cx, y1 + h),
                "rider": (cx - rider_w / 2, rider_top, cx + rider_w / 2, rider_top + 0.95 * h),
                "head": (cx - head_w / 2, rider_top, cx + head_w / 2, rider_top + head_w),
                "full_visible": spec["full_visible"], "shade": spec["shade"]})
        return entities

    def generate(self, index: int) -> tuple[Tensor, Supervision, dict[str, Any]]:
        entities = self.entities(index)
        g = self.rng("frame", index)
        ys, xs = _grid(384, 640)
        scene = 110.0 + 25.0 * torch.rand(1, generator=g) + 0.03 * xs - 0.02 * ys
        canvas = scene[None].expand(3, -1, -1).clone()
        for entity in entities:
            for part in ("vehicle", "rider", "head"):
                x1, y1, x2, y2 = entity["box" if part == "vehicle" else part]
                colour = torch.tensor(_COLOURS[part]) + entity["shade"]
                patch = canvas[:, round(y1):round(y2), round(x1):round(x2)]
                patch[:] = colour[:, None, None]
        image = _lattice(canvas + torch.randn(3, 384, 640, generator=g) * 3.0)
        boxes = [e[p] for e in entities for p in ("box", "rider", "head")]
        content = (0, 0, 640, 384)
        keep = self.options["negative_keep_fraction"]
        masks = {"vehicle": _background_cells(48, 80, 8, content, boxes, keep, g),
                 "rider": _background_cells(96, 160, 4, content, boxes, keep, g),
                 "head": _background_cells(96, 160, 4, content, boxes, keep, g)}
        supervision = coarse_targets(entities, masks)
        truth = {"boxes": [e["box"] for e in entities], "motorcycle": [e["motorcycle"] for e in entities]}
        return image, supervision, {"valid_pixels": torch.ones(384, 640, dtype=torch.bool), "truth": truth,
                                    "frame": self._context(index)}


SYNTHETIC_DATASETS = {"helmet_roi96": SyntheticHelmet, "ocr_line32x160": SyntheticOcr,
                      "plate_roi128x192": SyntheticPlate, "perception_coarse": SyntheticCoarse}


def make_synthetic(task: str, split: str, *, size: int, seed: int = 0, **options: Any) -> SyntheticDataset:
    """Build the synthetic dataset of a task; options are those of the concrete class."""
    if task not in SYNTHETIC_DATASETS:
        raise ValueError(f"Unknown task: {task}")
    return SYNTHETIC_DATASETS[task](split, size=size, seed=seed, **options)
