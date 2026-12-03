"""CPU integer operators for the software SCNN hardware numeric contract.

The independent ``scripts/*_reference.py`` implementations remain the oracles.
Inputs are explicit NumPy integer arrays; floats, bools, object arrays and array
subclasses are rejected rather than coerced. Intermediate arithmetic uses signed
64-bit integers only after validating bounds. Outputs own their storage and no
operator mutates its inputs or commits temporal state.

CHW/OIHW geometry and channel tails are semantic tensor conventions. These HOST
operators do not establish native frontend support, allocation, timing, quality,
training authority or FPGA fit. In particular, a mathematical mean over 128
channels does not qualify the canonical 96-channel GAP frontend.
"""
from __future__ import annotations

import numpy as np


S8_MIN, S8_MAX = -128, 127
S16_MIN, S16_MAX = -32768, 32767
S32_MIN, S32_MAX = -2147483648, 2147483647
U24_MAX = 16777215
MAX_K_TERMS = 1024
_POSITION_CHUNK = 4096

__all__ = (
    "conv2d_s32", "requant_s8", "wide_requant_s32", "add_aligned_s8",
    "lif_step_s16", "lif_current_s8", "fixed_mean6x6", "height_mean2",
    "nearest2x_s8", "lane_masks", "pack_channels12", "unpack_channels12",
)


def _array_type(value, name):
    if type(value) is not np.ndarray:
        raise TypeError(name + "_ARRAY_TYPE")
    if value.dtype.kind not in "iu" or value.dtype.itemsize > 8:
        raise TypeError(name + "_INTEGER_DTYPE")
    return value


def _parameter_type(value, name):
    if type(value) is int:
        return
    _array_type(value, name)


def _range(value, lower, upper, name):
    if type(value) is int:
        minimum = maximum = value
    else:
        if value.size == 0:
            raise ValueError(name + "_EMPTY")
        # Convert extrema to Python integers before signed/unsigned comparisons.
        # No uint64 operand can wrap during the later conversion to signed64.
        minimum, maximum = int(value.min()), int(value.max())
    if minimum < lower or maximum > upper:
        raise ValueError(name + "_RANGE")


def _parameter(value, shape, lower, upper, name):
    _range(value, lower, upper, name)
    result = np.asarray(value, dtype=np.int64)
    if result.shape == () or result.shape == shape:
        return result
    if shape and result.shape == (shape[0],):
        return result.reshape((shape[0],) + (1,) * (len(shape) - 1))
    raise ValueError(name + "_SHAPE")


def _boolean(value, name):
    if type(value) is not bool:
        raise TypeError(name + "_TYPE")


def _shape_pair(left, right):
    if left.shape != right.shape:
        raise ValueError("OPERAND_SHAPE")


def _rne(value, multiplier, shift):
    """Validated S32 times U24: magnitude is strictly below 2**55."""
    product = value * multiplier
    magnitude = np.abs(product)
    divisor = np.left_shift(np.int64(1), shift)
    quotient = np.right_shift(magnitude, shift)
    remainder = np.bitwise_and(magnitude, divisor - 1)
    half = np.right_shift(divisor, 1)
    increment = (shift != 0) & ((remainder > half) |
                               ((remainder == half) & ((quotient & 1) != 0)))
    rounded = quotient + increment.astype(np.int64)
    return np.where(product < 0, -rounded, rounded)


def _requant_operands(acc, multipliers, shifts):
    _array_type(acc, "ACC")
    _parameter_type(multipliers, "MULTIPLIER")
    _parameter_type(shifts, "SHIFT")
    _range(acc, S32_MIN, S32_MAX, "ACC")
    multiplier = _parameter(multipliers, acc.shape, 0, U24_MAX, "MULTIPLIER")
    shift = _parameter(shifts, acc.shape, 0, 55, "SHIFT")
    return acc.astype(np.int64), multiplier, shift


def requant_s8(acc, multipliers, shifts, *, relu=False):
    """RNE magnitude, restore sign, then clamp to S8 or nonnegative S8.

    Parameter arrays may be scalar, the exact operand shape, or one value per
    channel (axis zero). Native Python integer scalars are also accepted.
    """
    _boolean(relu, "RELU")
    value, multiplier, shift = _requant_operands(acc, multipliers, shifts)
    rounded = _rne(value, multiplier, shift)
    return np.asarray(np.clip(rounded, 0 if relu else S8_MIN, S8_MAX), dtype=np.int8)


def wide_requant_s32(acc, multipliers, shifts):
    """The unclipped RNE path; reject out-of-S32 values instead of narrowing."""
    value, multiplier, shift = _requant_operands(acc, multipliers, shifts)
    rounded = _rne(value, multiplier, shift)
    if np.any(rounded < S32_MIN) or np.any(rounded > S32_MAX):
        raise OverflowError("WIDE_REQUANT_OVERFLOW")
    return np.asarray(rounded, dtype=np.int32)


def add_aligned_s8(left, right, *, left_multiplier, left_shift,
                   right_multiplier, right_shift):
    """Return S8 sum and saturation mask; never clamp either aligned leg."""
    _array_type(left, "LEFT")
    _array_type(right, "RIGHT")
    for value, name in ((left_multiplier, "LEFT_MULTIPLIER"), (left_shift, "LEFT_SHIFT"),
                        (right_multiplier, "RIGHT_MULTIPLIER"), (right_shift, "RIGHT_SHIFT")):
        _parameter_type(value, name)
    _shape_pair(left, right)
    _range(left, S8_MIN, S8_MAX, "LEFT")
    _range(right, S8_MIN, S8_MAX, "RIGHT")
    lm = _parameter(left_multiplier, left.shape, 0, U24_MAX, "LEFT_MULTIPLIER")
    ls = _parameter(left_shift, left.shape, 0, 55, "LEFT_SHIFT")
    rm = _parameter(right_multiplier, right.shape, 0, U24_MAX, "RIGHT_MULTIPLIER")
    rs = _parameter(right_shift, right.shape, 0, 55, "RIGHT_SHIFT")
    # Each S8*U24 aligned leg fits S32; their sum fits signed33 exactly.
    total = _rne(left.astype(np.int64), lm, ls) + _rne(right.astype(np.int64), rm, rs)
    saturated = (total < S8_MIN) | (total > S8_MAX)
    return np.asarray(np.clip(total, S8_MIN, S8_MAX), dtype=np.int8), np.asarray(saturated)


def _lif(old, current, threshold, state_valid):
    effective_old = old if state_valid else np.zeros_like(old)
    # Old S16 leak plus current S32 lies in [-2147512320,2147512319].
    integrated = effective_old - np.right_shift(effective_old, 3) + current
    saturated = (integrated < S16_MIN) | (integrated > S16_MAX)
    voltage = np.clip(integrated, S16_MIN, S16_MAX)
    spike = voltage >= threshold
    next_state = voltage - spike.astype(np.int64) * threshold
    return (np.asarray(next_state, dtype=np.int16), np.asarray(spike, dtype=np.uint8),
            np.asarray(saturated))


def lif_step_s16(old, current, threshold, *, state_valid):
    """LIF with current already in S32 state units; validate old even if cold."""
    _array_type(old, "OLD")
    _array_type(current, "CURRENT")
    _parameter_type(threshold, "THRESHOLD")
    _boolean(state_valid, "STATE_VALID")
    _shape_pair(old, current)
    _range(old, S16_MIN, S16_MAX, "OLD")
    _range(current, S32_MIN, S32_MAX, "CURRENT")
    thresholds = _parameter(threshold, old.shape, 1, S16_MAX, "THRESHOLD")
    return _lif(old.astype(np.int64), current.astype(np.int64), thresholds, state_valid)


def lif_current_s8(old, current_s8, threshold, *, state_valid, multiplier, shift):
    """Wide current alignment then LIF; the aligned current is never S8-clipped."""
    _array_type(old, "OLD")
    _array_type(current_s8, "CURRENT_S8")
    for value, name in ((threshold, "THRESHOLD"), (multiplier, "MULTIPLIER"), (shift, "SHIFT")):
        _parameter_type(value, name)
    _boolean(state_valid, "STATE_VALID")
    _shape_pair(old, current_s8)
    _range(old, S16_MIN, S16_MAX, "OLD")
    _range(current_s8, S8_MIN, S8_MAX, "CURRENT_S8")
    thresholds = _parameter(threshold, old.shape, 1, S16_MAX, "THRESHOLD")
    multipliers = _parameter(multiplier, old.shape, 0, U24_MAX, "MULTIPLIER")
    shifts = _parameter(shift, old.shape, 0, 55, "SHIFT")
    current = _rne(current_s8.astype(np.int64), multipliers, shifts)
    return _lif(old.astype(np.int64), current, thresholds, state_valid)


def _chw(value, name):
    _array_type(value, name)
    if value.ndim != 3 or any(dimension < 1 for dimension in value.shape):
        raise ValueError(name + "_CHW_SHAPE")


def fixed_mean6x6(values):
    """Positive half-up GAP over exactly 6x6, independently per channel."""
    _chw(values, "INPUT")
    if values.shape[-2:] != (6, 6):
        raise ValueError("MEAN6X6_SHAPE")
    _range(values, 0, S8_MAX, "INPUT")
    total = values.sum(axis=(-2, -1), keepdims=True, dtype=np.int64)
    return ((total + 18) // 36).astype(np.int8)


def height_mean2(values):
    """Positive half-up mean over exactly two rows; retain channel/column order."""
    _chw(values, "INPUT")
    if values.shape[-2] != 2:
        raise ValueError("MEAN2_SHAPE")
    _range(values, 0, S8_MAX, "INPUT")
    total = values.sum(axis=-2, keepdims=True, dtype=np.int64)
    return ((total + 1) // 2).astype(np.int8)


def nearest2x_s8(values):
    """Duplicate each S8 sample into a 2x2 block with no interpolation."""
    _chw(values, "INPUT")
    _range(values, S8_MIN, S8_MAX, "INPUT")
    return values.repeat(2, axis=1).repeat(2, axis=2).astype(np.int8)


def _geometry_tuple(value, count, lower, name):
    if type(value) is not tuple or any(type(item) is not int for item in value):
        raise TypeError(name + "_TYPE")
    if len(value) != count or any(item < lower for item in value):
        raise ValueError(name + "_RANGE")


def conv2d_s32(activation_chw, weights_oihw, biases, *, stride_hw=(1, 1),
               padding_tblr=(0, 0, 0, 0), groups=1, activation_kind="S8"):
    """Dense grouped OIHW cross-correlation with an S32 check after every dot16.

    K order is input channel, kernel row, kernel column. Spatial padding and
    the final K-block tail are numeric zero. Bias is loaded once per output;
    zero activations, weights and future requant multipliers never skip blocks.
    Output-position chunks bound temporary gather storage without changing K
    order. Generic grouped arithmetic is not a native grouping qualification.
    """
    for value, name in ((activation_chw, "ACTIVATION"), (weights_oihw, "WEIGHT"), (biases, "BIAS")):
        _array_type(value, name)
    if type(groups) is not int:
        raise TypeError("GROUPS_TYPE")
    if type(activation_kind) is not str:
        raise TypeError("ACTIVATION_KIND_TYPE")
    _geometry_tuple(stride_hw, 2, 1, "STRIDE")
    _geometry_tuple(padding_tblr, 4, 0, "PADDING")
    if activation_kind not in ("S8", "S1"):
        raise ValueError("ACTIVATION_KIND_RANGE")
    _chw(activation_chw, "ACTIVATION")
    if weights_oihw.ndim != 4 or any(dimension < 1 for dimension in weights_oihw.shape):
        raise ValueError("WEIGHT_OIHW_SHAPE")
    ci, hi, wi = activation_chw.shape
    co, cig, kh, kw = weights_oihw.shape
    if groups < 1 or ci % groups or co % groups or cig != ci // groups:
        raise ValueError("GROUPS_SHAPE")
    if biases.shape != (co,):
        raise ValueError("BIAS_SHAPE")
    terms = cig * kh * kw
    if not 1 <= terms <= MAX_K_TERMS:
        raise ValueError("TERM_COUNT_RANGE")
    sh, sw = stride_hw
    pt, pb, pl, pr = padding_tblr
    ho, wo = (hi + pt + pb - kh) // sh + 1, (wi + pl + pr - kw) // sw + 1
    if ho < 1 or wo < 1:
        raise ValueError("OUTPUT_SHAPE")
    _range(activation_chw, S8_MIN if activation_kind == "S8" else 0,
           S8_MAX if activation_kind == "S8" else 1, "ACTIVATION")
    _range(weights_oihw, S8_MIN, S8_MAX, "WEIGHT")
    _range(biases, S32_MIN, S32_MAX, "BIAS")
    activation = np.pad(activation_chw.astype(np.int64), ((0, 0), (pt, pb), (pl, pr)))
    weights = weights_oihw.astype(np.int64).reshape(co, terms)
    bias = biases.astype(np.int64)
    result = np.empty((co, ho * wo), dtype=np.int32)
    cout_group = co // groups
    for group in range(groups):
        out_begin, out_end = group * cout_group, (group + 1) * cout_group
        for position_start in range(0, ho * wo, _POSITION_CHUNK):
            position_stop = min(position_start + _POSITION_CHUNK, ho * wo)
            positions = np.arange(position_start, position_stop, dtype=np.int64)
            output_y, output_x = positions // wo, positions % wo
            psum = np.broadcast_to(bias[out_begin:out_end, None],
                                   (cout_group, len(positions))).copy()
            for start in range(0, terms, 16):
                stop = min(start + 16, terms)
                k = np.arange(start, stop, dtype=np.int64)
                channel = group * cig + k // (kh * kw)
                kernel_y, kernel_x = (k // kw) % kh, k % kw
                activation_block = np.zeros((16, len(positions)), dtype=np.int64)
                activation_block[:stop - start] = activation[
                    channel[:, None], output_y[None, :] * sh + kernel_y[:, None],
                    output_x[None, :] * sw + kernel_x[:, None]]
                weight_block = np.zeros((cout_group, 16), dtype=np.int64)
                weight_block[:, :stop - start] = weights[out_begin:out_end, start:stop]
                # Each dot has <=16 S8*S8 terms, absolute bound262144. Adding
                # to admitted S32 is exact in S33 and therefore signed64-safe.
                total = psum + weight_block @ activation_block
                if np.any(total < S32_MIN) or np.any(total > S32_MAX):
                    raise OverflowError("ACC_OVERFLOW")
                psum = total
            result[out_begin:out_end, position_start:position_stop] = psum
    return result.reshape(co, ho, wo)


def lane_masks(channels):
    """One 12-bit validity mask per physical output group, including tails."""
    if type(channels) is not int:
        raise TypeError("CHANNELS_TYPE")
    if channels < 1:
        raise ValueError("CHANNELS_RANGE")
    return tuple((1 << min(12, channels - start)) - 1 for start in range(0, channels, 12))


def pack_channels12(values):
    """Copy CHW integers to Gx12xHxW; all inactive lanes are explicit zero."""
    _chw(values, "INPUT")
    channels, height, width = values.shape
    masks = lane_masks(channels)
    result = np.zeros((len(masks), 12, height, width), dtype=values.dtype)
    result.reshape(-1, height, width)[:channels] = values
    return result


def unpack_channels12(packed, channels):
    """Return owned semantic CHW after checking geometry and canonical zero tails."""
    _array_type(packed, "PACKED")
    masks = lane_masks(channels)
    if (packed.ndim != 4 or packed.shape[:2] != (len(masks), 12)
            or any(dimension < 1 for dimension in packed.shape)):
        raise ValueError("PACKED_SHAPE")
    flat = packed.reshape(-1, *packed.shape[-2:])
    if np.any(flat[channels:] != 0):
        raise ValueError("INACTIVE_LANE_NONZERO")
    return flat[:channels].copy()
