"""Train-split augmentation policies; a transform exists only if it provably keeps the label.

Operates on the FP32 CHW tensor produced by the loaders: values (u8 - 128) / 128
in [-1, 127/128], padding exactly 0.0, plus the boolean valid-pixel mask. The
policy never sees the supervision, so it cannot alter it. Output stays on the
u8 lattice, inside the value range, with invalid (padded) pixels bit-identical.
Draws are deterministic given a ``torch.Generator``; calling a policy for the
dev or test split raises.

Photometric chain (all tasks), on u = 128 x + 128::

    gamma     u <- 255 (u / 255) ** g        g in [0.8, 1.25]
    contrast  u <- (u - 128) c + 128         c in [0.8, 1.2]
    shift     u <- u + b                     b in [-15, 15] levels
    noise     u <- u + N(0, s)               s in [0, 3] levels
    output    round, clamp to [0, 255]

Label preservation (proof sketch). Every target in the loader contract is a
function of object structure and geometry, never of absolute intensity. The
chain acts pointwise (an output pixel depends only on the same input pixel,
tested), so no edge, cell, corner or glyph position moves. Its deterministic
part is a monotone non-decreasing transfer curve (composition of increasing
maps, clamp and round), so it cannot invert polarity or the sign of an edge;
the bounds above keep at least 190 of the 256 input levels distinct (measured
at least 199, tested). Gaussian noise has zero mean and sigma <= 3 of 255
levels, well below the edge contrasts that carry the label. Photometric jitter
therefore keeps the target of every task. This is an argument plus
synthetic-oracle tests; no real image was inspected, and "unverifiable" labels
caused by extreme exposure are the reason the bounds are deliberately mild.

Per task:

* helmet_roi96: photometric + horizontal flip. The target is one class index in
  {helmet, no_helmet, unverifiable} with no geometry; the class definition has
  no left/right, text or direction cue, so a mirror L(Rx) = L(x) maps a head
  wearing a helmet to a head wearing a helmet. No target transform is needed.
* plate_roi128x192: photometric only. A mirror reverses the winding of the
  TL, TR, BR, BL corner order (the loader demands clockwise), moves the cell to
  23 - col with negated x offsets, changes the topmost-left start corner and
  the letterbox pad parity, and mirrors the plate text read by the
  readability channel. Each needs a target transform the contract does not
  provide, so none is applied.
* ocr_line32x160: photometric only. A mirror turns every glyph into a shape
  outside the alphabet and reverses reading order; rotation/shear break the
  fixed 32-row, 4-pixel-per-step column layout of the 40 CTC steps; a shift
  clips glyphs at the frame edge for long lines and moves the centred-pad
  layout the CTC length bound ``len + repeats <= 40`` assumes.
* perception_coarse: photometric only. Box and cell targets are floored onto a
  stride-8/4 grid anchored at the letterbox origin; flip, shift or scale would
  need exact re-rasterisation, and the temporal P4 state encodes travel
  direction, which a mirror reverses (wrong-way semantics). Photometric draws
  are shared by the frames of one window (see ``draw``/``apply``); only the
  sensor noise differs per frame.
"""
from __future__ import annotations

from dataclasses import dataclass
import math
from typing import Any

import torch
from torch import Tensor

TRAIN_SPLIT = "train"
VALUE_MIN = -1.0
VALUE_MAX = 127.0 / 128.0
FLIP_INVARIANT_TASKS = ("helmet_roi96",)
PHOTOMETRIC_TRANSFORMS = ("brightness", "contrast", "gamma", "gaussian_noise")

_GEOMETRIC_REASON = {
    "helmet_roi96": "The P0 crop is aspect-fit with centred padding; a rotation, shift, scale or shear can cut "
                    "the helmet or move it into the padding, which cannot be shown to keep the class.",
    "plate_roi128x192": "Corner order, cell index, letterbox parity and text orientation would need exact "
                        "target transforms that the supervision contract does not provide.",
    "ocr_line32x160": "Mirroring creates glyphs outside the alphabet and reverses reading order; rotation, "
                      "shear and shifts break the 4-pixel-per-step CTC column layout or clip glyphs.",
    "perception_coarse": "Box and cell targets are floored onto a grid anchored at the letterbox origin and the "
                         "temporal state encodes travel direction (wrong-way semantics).",
}
_GEOMETRIC_TRANSFORMS = ("horizontal_flip", "vertical_flip", "rotation", "translation", "scale_crop", "shear")


class AugmentationSplitError(ValueError):
    """Augmentation was requested for a split other than train."""


class ForbiddenAugmentation(ValueError):
    """A transform whose label preservation is not proven for the task."""


@dataclass(frozen=True)
class AugmentationDraw:
    """All random numbers of one sample; shared across the frames of a coarse window."""

    brightness_levels: float
    contrast: float
    gamma: float
    noise_sigma_levels: float
    flip: bool


@dataclass(frozen=True)
class AugmentedImage:
    image: Tensor
    valid: Tensor
    draw: AugmentationDraw


@dataclass(frozen=True)
class AugmentationPolicy:
    task: str
    brightness_levels: float = 15.0
    contrast: tuple[float, float] = (0.8, 1.2)
    gamma: tuple[float, float] = (0.8, 1.25)
    noise_sigma_levels: float = 3.0
    hflip_probability: float = 0.0

    def __post_init__(self) -> None:
        if self.task not in _GEOMETRIC_REASON:
            raise ValueError(f"Unknown task: {self.task}")
        if self.hflip_probability != 0.0 and self.task not in FLIP_INVARIANT_TASKS:
            raise ForbiddenAugmentation(f"horizontal_flip is forbidden for {self.task}: "
                                        + _GEOMETRIC_REASON[self.task])
        if not 0.0 <= self.hflip_probability <= 1.0:
            raise ValueError("hflip_probability must lie in [0, 1]")
        if not (0.0 < self.contrast[0] <= self.contrast[1] and 0.0 < self.gamma[0] <= self.gamma[1]):
            raise ValueError("Contrast and gamma ranges must be positive and ordered")
        if not (math.isfinite(self.brightness_levels) and 0.0 <= self.brightness_levels <= 64.0
                and math.isfinite(self.noise_sigma_levels) and 0.0 <= self.noise_sigma_levels <= 16.0):
            raise ValueError("Brightness/noise bounds must be finite and mild")

    @property
    def allowed(self) -> tuple[str, ...]:
        return PHOTOMETRIC_TRANSFORMS + (("horizontal_flip",) if self.task in FLIP_INVARIANT_TASKS else ())

    @property
    def forbidden(self) -> dict[str, str]:
        reason = _GEOMETRIC_REASON[self.task]
        return {name: reason for name in _GEOMETRIC_TRANSFORMS if name not in self.allowed}

    def describe(self) -> dict[str, Any]:
        return {"task": self.task, "allowed": list(self.allowed), "brightness_levels": self.brightness_levels,
                "contrast": list(self.contrast), "gamma": list(self.gamma),
                "noise_sigma_levels": self.noise_sigma_levels, "hflip_probability": self.hflip_probability}

    def draw(self, generator: torch.Generator, *, split: str) -> AugmentationDraw:
        """Consume exactly five uniforms so the stream position never depends on the configuration."""
        if split != TRAIN_SPLIT:
            raise AugmentationSplitError(f"Augmentation is train-split only; got split={split!r}")
        u = [float(v) for v in torch.rand(5, generator=generator)]
        return AugmentationDraw(
            brightness_levels=(2.0 * u[0] - 1.0) * self.brightness_levels,
            contrast=self.contrast[0] + u[1] * (self.contrast[1] - self.contrast[0]),
            gamma=math.exp(math.log(self.gamma[0]) + u[2] * (math.log(self.gamma[1]) - math.log(self.gamma[0]))),
            noise_sigma_levels=u[3] * self.noise_sigma_levels,
            flip=u[4] < self.hflip_probability)

    def apply(self, image: Tensor, valid: Tensor, draw: AugmentationDraw,
              noise_generator: torch.Generator | None = None) -> tuple[Tensor, Tensor]:
        """Apply one draw; invalid pixels are copied bit-exactly, the mask is flipped with the image."""
        _check_image(image, valid)
        if draw.noise_sigma_levels > 0.0 and noise_generator is None:
            raise ValueError("A noise generator is required for reproducible noise")
        u = image * 128.0 + 128.0
        u = 255.0 * (u / 255.0).clamp(0.0, 1.0).pow(draw.gamma)
        u = (u - 128.0) * draw.contrast + 128.0 + draw.brightness_levels
        if draw.noise_sigma_levels > 0.0:
            u = u + torch.randn(u.shape, generator=noise_generator) * draw.noise_sigma_levels
        out = (torch.round(u).clamp(0.0, 255.0) - 128.0) / 128.0
        out = torch.where(valid.unsqueeze(0), out, image)
        if draw.flip:
            out, valid = out.flip(-1), valid.flip(-1)
        return out, valid

    def __call__(self, image: Tensor, valid: Tensor, generator: torch.Generator, *,
                 split: str) -> AugmentedImage:
        draw = self.draw(generator, split=split)
        out, mask = self.apply(image, valid, draw, generator)
        return AugmentedImage(out, mask, draw)


def _check_image(image: Tensor, valid: Tensor) -> None:
    if image.dtype != torch.float32 or image.ndim != 3:
        raise ValueError("Augmentation expects an FP32 CHW tensor")
    if valid.dtype != torch.bool or tuple(valid.shape) != tuple(image.shape[1:]):
        raise ValueError("The valid-pixel mask must be a bool HxW tensor matching the image")
    if not bool(torch.isfinite(image).all()) or float(image.min()) < VALUE_MIN or float(image.max()) > VALUE_MAX:
        raise ValueError("Image values must be finite and lie in [-1, 127/128]")


def build_policy(task: str, **overrides: Any) -> AugmentationPolicy:
    """Default policy of a task: photometric everywhere, plus a 50 % mirror for helmet only."""
    defaults = {"hflip_probability": 0.5} if task in FLIP_INVARIANT_TASKS else {}
    return AugmentationPolicy(task=task, **{**defaults, **overrides})
