"""Fake-quantisation primitives that follow ``software.ml.integer_ops`` in float arithmetic.

Integer-valued tensors are carried in float tensors. The requant product ``acc * M`` is formed
in float64, also for float32 tensors, and scaled by the exact power of two ``2**-shift``, so it
is exact while ``|acc * M| < 2**53``. ``torch.round`` rounds half to even, which equals the
integer RNE (magnitude RNE, sign restored). The one remaining float32 inexactness is a conv
partial sum above 2**24. Host training aid only: no claim about calibration quality, hardware
fit or release numeric packages.
"""
from __future__ import annotations

import math
from typing import NamedTuple

import numpy as np
import torch
from torch import Tensor, nn

from software.ml.integer_ops import S8_MAX, S8_MIN, S32_MAX, S32_MIN, U24_MAX

INPUT_SCALE = 1.0 / 128.0         # S8 code = U8 - 128; the loader supplies (U8 - 128) / 128
MAX_SHIFT = 55
WEIGHT_ABS_FLOOR = 2.0 ** -24     # keeps all-zero weight channels away from a zero scale
ACTIVATION_ABS_FLOOR = 2.0 ** -24
EXACT_PRODUCT_LIMIT = 2.0 ** 53
_POW2_NEG = torch.tensor([math.ldexp(1.0, -k) for k in range(MAX_SHIFT + 1)], dtype=torch.float64)


class _RoundSTE(torch.autograd.Function):
    @staticmethod
    def forward(ctx, x: Tensor) -> Tensor:
        return torch.round(x)

    @staticmethod
    def backward(ctx, grad: Tensor) -> Tensor:
        return grad


class _FloorSTE(torch.autograd.Function):
    @staticmethod
    def forward(ctx, x: Tensor) -> Tensor:
        return torch.floor(x)

    @staticmethod
    def backward(ctx, grad: Tensor) -> Tensor:
        return grad


def round_ste(x: Tensor) -> Tensor:
    """Round half to even; the gradient is the identity (straight-through)."""
    return _RoundSTE.apply(x)


def floor_ste(x: Tensor) -> Tensor:
    """Floor (arithmetic right shift for division by a power of two); identity gradient."""
    return _FloorSTE.apply(x)


def quantise_input(x: Tensor) -> Tensor:
    """Input S8 codes: ``clamp(round(x * 128))``. Exact for the loader grid (U8 - 128) / 128."""
    return round_ste(x / INPUT_SCALE).clamp(S8_MIN, S8_MAX)


def ratio_to_mult_shift(ratio):
    """Return (M, shift) with ``M * 2**-shift`` closest to ``ratio``; M < 2**24, shift <= 55.

    The largest shift that keeps M below 2**24 is used, so M carries 23-24 significant bits
    (fewer only when the shift limit is reached); trailing zero bits are then folded into
    the shift, which leaves the value unchanged. Ratio 0 gives (0, 0). Scalars return Python
    ints, arrays return int64 arrays. Raises ValueError for negative or non-finite ratios,
    ratios of 2**24 or more, and positive ratios of 2**-56 or less that would round to M = 0.
    """
    values = np.asarray(ratio, dtype=np.float64)
    if not np.all(np.isfinite(values)) or np.any(values < 0.0):
        raise ValueError("RATIO_RANGE")
    shift = 24 - np.frexp(values)[1].astype(np.int64)
    if np.any(shift < 0):
        raise ValueError("RATIO_TOO_LARGE")
    shift = np.minimum(shift, MAX_SHIFT)
    multiplier = np.rint(np.ldexp(values, shift))
    # Rounding can reach 2**24 only when the mantissa is within half a step of 1.
    shift = np.where(multiplier > U24_MAX, shift - 1, shift)
    if np.any(shift < 0):
        raise ValueError("RATIO_TOO_LARGE")
    multiplier = np.rint(np.ldexp(values, shift)).astype(np.int64)
    if np.any((values > 0.0) & (multiplier == 0)):
        raise ValueError("RATIO_UNDERFLOW")
    lowest_bit = (multiplier & -multiplier).astype(np.float64)
    folded = np.where(multiplier > 0, np.frexp(lowest_bit)[1].astype(np.int64) - 1, 0)
    folded = np.minimum(folded, shift)
    multiplier, shift = multiplier >> folded, np.where(multiplier > 0, shift - folded, 0)
    if values.ndim == 0:
        return int(multiplier), int(shift)
    return multiplier, shift


def rne_requant(acc: Tensor, multiplier, shift) -> Tensor:
    """``RNE(acc * multiplier / 2**shift)`` as in ``integer_ops._rne``, without clamping.

    ``multiplier`` (0..2**24-1) and ``shift`` (0..55) are ints or arrays broadcastable
    against ``acc``. The product is formed in float64 even for float32 ``acc`` and needs
    ``|acc * multiplier| < 2**53`` elementwise (else OverflowError); it is then exact, so the
    result is bit-identical to the integer operator for any integer-valued ``acc``. The
    gradient with respect to ``acc`` is ``multiplier / 2**shift``.
    """
    if acc.dtype not in (torch.float32, torch.float64):
        raise TypeError("REQUANT_FLOAT_DTYPE")
    multiplier = torch.as_tensor(multiplier, dtype=torch.float64)
    shift = torch.as_tensor(shift, dtype=torch.int64)
    if bool((multiplier < 0).any() | (multiplier > U24_MAX).any()):
        raise ValueError("MULTIPLIER_RANGE")
    if bool((shift < 0).any() | (shift > MAX_SHIFT).any()):
        raise ValueError("SHIFT_RANGE")
    product = acc.to(torch.float64) * multiplier
    if bool(product.detach().abs().amax() >= EXACT_PRODUCT_LIMIT):
        raise OverflowError("REQUANT_PRODUCT_NOT_EXACT")
    return round_ste(product * _POW2_NEG[shift]).to(acc.dtype)


def quantise_weight(weight: Tensor, *, per_tensor: bool) -> tuple[Tensor, Tensor]:
    """Symmetric int8 codes in [-127, 127] and float64 scales [C] (scale = max|w| / 127).

    One scale per output channel, or the same scale for every channel when ``per_tensor``.
    Always computed in float64 from the master weight, so training and export use identical
    integers whatever the compute dtype is. Straight-through gradient ``1 / scale``.
    """
    master = weight.to(torch.float64)
    if not bool(torch.isfinite(master).all()):
        raise ValueError("QAT_NONFINITE_WEIGHT")
    magnitude = master.detach().abs()
    peak = magnitude.amax().expand(master.shape[0]) if per_tensor else magnitude.amax(dim=(1, 2, 3))
    scale = peak.clamp_min(WEIGHT_ABS_FLOOR) / S8_MAX
    return round_ste(master / scale.view(-1, 1, 1, 1)).clamp(-S8_MAX, S8_MAX), scale


class ConvQuant(NamedTuple):
    weight: Tensor   # int8-valued float64, OIHW; straight-through gradient to the master weight
    bias: Tensor     # S32-valued float64 at scale ``unit``; straight-through gradient
    unit: Tensor     # float64 [C]: real value of one accumulator step (weight scale * input scale)


def quantise_conv_parameters(weight: Tensor, bias: Tensor | None, input_scale: float, *,
                             per_tensor: bool) -> ConvQuant:
    """Quantised weights plus the S32 bias at accumulator unit ``weight scale * input scale``."""
    codes, scale = quantise_weight(weight, per_tensor=per_tensor)
    unit = scale * input_scale
    master = torch.zeros_like(unit) if bias is None else bias.to(torch.float64)
    if not bool(torch.isfinite(master).all()):
        raise ValueError("QAT_NONFINITE_BIAS")
    return ConvQuant(codes, round_ste(master / unit).clamp(S32_MIN, S32_MAX), unit)


class ActivationObserver(nn.Module):
    """EMA of the batch max-abs of one activation tensor in real units (deterministic).

    The first update initialises the estimate; later updates blend with ``momentum``. The
    scale is max-abs / 127 (symmetric S8; ReLU outputs use [0, 127] of the same scale).
    """

    def __init__(self, momentum: float = 0.9) -> None:
        super().__init__()
        if not 0.0 <= momentum < 1.0:
            raise ValueError("Observer momentum must be in [0, 1)")
        self.momentum = momentum
        self.register_buffer("max_abs", torch.zeros((), dtype=torch.float64))
        self.register_buffer("updates", torch.zeros((), dtype=torch.int64))

    def reset(self) -> None:
        self.max_abs.zero_()
        self.updates.zero_()

    @torch.no_grad()
    def update(self, peak: float) -> None:
        if not math.isfinite(peak) or peak < 0.0:
            raise ValueError("OBSERVER_PEAK")
        if int(self.updates) == 0:
            self.max_abs.fill_(peak)
        else:
            self.max_abs.fill_(self.momentum * float(self.max_abs) + (1.0 - self.momentum) * peak)
        self.updates += 1

    def scale(self) -> float:
        if int(self.updates) == 0:
            raise RuntimeError("QAT_SCALE_UNCALIBRATED")
        return max(float(self.max_abs), ACTIVATION_ABS_FLOOR) / S8_MAX
