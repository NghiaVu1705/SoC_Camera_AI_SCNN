"""Vectorised port of ``scripts.coarse_pixel_reference.render_coarse_rgb8`` with the same integer arithmetic.

Half-pixel bilinear sampling with the clamp before floor, one final round-half-even per channel, aspect-preserving
640x384 letterbox with centred padding. ``RenderEqualityTests`` in ``tests/public_data/test_public_data.py`` checks
byte equality with the pure-Python reference; this port exists only because the reference costs about a second per frame.
"""
from __future__ import annotations

import numpy as np

TARGET_W, TARGET_H = 640, 384


def _half_up(numerator: int, denominator: int) -> int:
    quotient, remainder = divmod(numerator, denominator)
    return quotient + int(2 * remainder >= denominator)


def letterbox_geometry(width: int, height: int) -> tuple[int, int, int, int]:
    """Resized width/height and left/top padding of the coarse letterbox (same rule as the reference)."""
    if not (1 <= width <= 8192 and 1 <= height <= 8192):
        raise ValueError("Source size outside the reference bounds")
    if TARGET_W * height <= TARGET_H * width:
        resized_w, resized_h = TARGET_W, _half_up(TARGET_W * height, width)
    else:
        resized_w, resized_h = _half_up(TARGET_H * width, height), TARGET_H
    if resized_w == 0 or resized_h == 0:
        raise ValueError("Degenerate letterbox")
    return resized_w, resized_h, (TARGET_W - resized_w) // 2, (TARGET_H - resized_h) // 2


def _axis(raw: int, resized: int) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    index = np.arange(resized, dtype=np.int64)
    denominator = 2 * resized
    numerator = np.clip((2 * index + 1) * raw - resized, 0, (raw - 1) * denominator)
    low = numerator // denominator
    return low, np.minimum(low + 1, raw - 1), numerator - low * denominator


def render_coarse(pixels: np.ndarray) -> tuple[np.ndarray, np.ndarray, tuple[int, int, int, int]]:
    """HWC uint8 RGB -> (int8 CHW 3x384x640, bool valid mask 384x640, (resized_w, resized_h, left, top))."""
    if pixels.dtype != np.uint8 or pixels.ndim != 3 or pixels.shape[2] != 3:
        raise ValueError("HWC uint8 RGB required")
    height, width = pixels.shape[:2]
    resized_w, resized_h, left, top = letterbox_geometry(width, height)
    x0, x1, ax = _axis(width, resized_w)
    y0, y1, ay = _axis(height, resized_h)
    dx, dy = 2 * resized_w, 2 * resized_h
    denominator = dx * dy
    wx0, wy0 = dx - ax, dy - ay
    source = pixels.astype(np.int64)
    row0, row1 = source[y0], source[y1]
    numerator = (row0[:, x0] * (wx0[None, :, None] * wy0[:, None, None])
                 + row0[:, x1] * (ax[None, :, None] * wy0[:, None, None])
                 + row1[:, x0] * (wx0[None, :, None] * ay[:, None, None])
                 + row1[:, x1] * (ax[None, :, None] * ay[:, None, None]))
    quotient = numerator // denominator
    twice = 2 * (numerator - quotient * denominator)
    u8 = quotient + ((twice > denominator) | ((twice == denominator) & ((quotient & 1) == 1)))
    chw = np.zeros((3, TARGET_H, TARGET_W), dtype=np.int8)
    chw[:, top:top + resized_h, left:left + resized_w] = (u8 - 128).astype(np.int8).transpose(2, 0, 1)
    valid = np.zeros((TARGET_H, TARGET_W), dtype=bool)
    valid[top:top + resized_h, left:left + resized_w] = True
    return chw, valid, (resized_w, resized_h, left, top)
