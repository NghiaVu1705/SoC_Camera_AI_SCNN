#!/usr/bin/env python3
"""graph_ref_ops.py - integer kernels of the graph oracle (VN-10).  numpy only, exact.

Every kernel works on int64 inside (|acc| < 2**31 and M < 2**24 give products below 2**55, so
nothing can wrap silently) and follows the numeric contract of Spec section "Hop dong so"
(B2.3): S8 activations and weights, S32 accumulator (bias included, wrap + flag on overflow),
U24 multiplier, shift 0..55, round to nearest even on the magnitude with the sign restored,
ADD = two independent rescales then ONE S8 clamp, LIF on S33 with an S16 clamp, MEAN36 =
(sum+18)>>2 then *1821>>14, MEAN2 = (sum+1)>>1.

No file or package access happens here; graph_ref_prog.py loads the data, graph_ref.py
schedules the kernels.  Kernels return plain numpy arrays and a small stats dict (counters
the golden manifest also reports: clamp events, ADD saturations, RNE ties, errors).
"""
import sys

sys.dont_write_bytecode = True

try:
    import numpy as np
    from numpy.lib.stride_tricks import sliding_window_view
except ImportError:                                     # pragma: no cover - reported by callers
    np = None
    sliding_window_view = None


class OpsBlocked(ImportError):
    """numpy is not installed (the oracle reports BLOCKED: numpy, exit status 3)."""


def require_numpy():
    if np is None:
        raise OpsBlocked("BLOCKED: numpy")
    return np


S8_MIN, S8_MAX = -128, 127
S16_MIN, S16_MAX = -(1 << 15), (1 << 15) - 1
S32_MIN, S32_MAX = -(1 << 31), (1 << 31) - 1
U24_MAX = (1 << 24) - 1
SHIFT_MAX = 55                      # shift 56..63 is an error: result 0 (Spec numeric contract)
LEAK_SHIFT = 3                      # LIF leak: old - (old >> 3)
MEAN36_SCALE = 1821                 # floor(t * 1821 / 2**14) == floor(t / 9) for 0 <= t <= 3283
MEAN36_SHIFT = 14


# ------------------------------------------------------------------------ integer helpers
def to_i64(a):
    """Any integer array-like -> int64 ndarray (no copy when it already is one)."""
    return np.asarray(a, dtype=np.int64)


def wrap_s32(a):
    """Two's complement wrap of int64 values into the S32 range (RTL accumulator behaviour)."""
    a = to_i64(a)
    return ((a + (1 << 31)) & 0xFFFFFFFF) - (1 << 31)


def _lane_shape(a, ndim):
    """Per-channel vector -> shape (C, 1, ...) broadcasting against a [C, ...] tensor."""
    return to_i64(a).reshape((-1,) + (1,) * (ndim - 1))


def rne_shift(prod, sh):
    """round-half-to-even(prod / 2**sh) on the magnitude, sign restored; sh = 0 returns prod.
    prod int64, sh int64 (broadcastable, 0 <= sh <= 62)."""
    prod = to_i64(prod)
    sh = to_i64(sh)
    one = np.int64(1)
    mag = np.abs(prod)
    q = mag >> sh
    rem = mag & ((one << sh) - one)
    half = (one << sh) >> one                           # 0 when sh == 0
    up = (sh > 0) & ((rem > half) | ((rem == half) & ((q & one) == one)))
    q = q + up
    return np.where(prod < 0, -q, q)


def rne_ties(prod, sh):
    """Number of exact ties (remainder == half, sh > 0) of rne_shift(prod, sh)."""
    prod = to_i64(prod)
    sh = to_i64(sh)
    one = np.int64(1)
    mag = np.abs(prod)
    rem = mag & ((one << sh) - one)
    half = (one << sh) >> one
    return int(np.count_nonzero((sh > 0) & (rem == half)))


# ------------------------------------------------------------------------------ requant
def requant_s8(acc, mult, shift, relu):
    """eits_requant_lane semantics for a [C, ...] accumulator tensor with per-channel U24
    multiplier and shift vectors: RNE(acc*M / 2**SH), shift > 55 -> 0 and an error, ReLU or
    below -128 handling, clamp to [lo, 127].  Returns (out int64, stats)."""
    acc = to_i64(acc)
    m = _lane_shape(mult, acc.ndim)
    sh = _lane_shape(shift, acc.ndim)
    bad = sh > SHIFT_MAX
    shc = np.where(bad, 0, sh)
    prod = acc * m
    r = rne_shift(prod, shc)
    lo = 0 if relu else S8_MIN
    out = np.where(bad, 0, np.clip(r, lo, S8_MAX))
    live = ~bad
    stats = {
        "clamp_hi": int(np.count_nonzero((r > S8_MAX) & live)),
        # manifest definition: result > 127, or < -128 without ReLU (ReLU zeroing is not counted)
        "clamp_lo": 0 if relu else int(np.count_nonzero((r < S8_MIN) & live)),
        "relu_zero": int(np.count_nonzero((r < 0) & live)) if relu else 0,
        "ties": rne_ties(prod, shc),
        "shift_errors": int(np.count_nonzero(np.broadcast_to(bad, acc.shape))),
    }
    return out, stats


def scaled32(x, mult, shift):
    """requant 'scaled32' path (no clamp): RNE(x*M / 2**SH); shift > 55 or a result outside
    S32 gives 0 with an error.  x [C, ...], per-channel mult/shift.  Returns (value, errors)."""
    x = to_i64(x)
    m = _lane_shape(mult, x.ndim)
    sh = _lane_shape(shift, x.ndim)
    bad_sh = sh > SHIFT_MAX
    r = rne_shift(x * m, np.where(bad_sh, 0, sh))
    bad = np.broadcast_to(bad_sh, x.shape) | (r < S32_MIN) | (r > S32_MAX)
    return np.where(bad, 0, r), int(np.count_nonzero(bad))


# --------------------------------------------------------------------------------- conv
def conv_acc(x, w, bias, stride, pad, depthwise=False):
    """S32-bound accumulator of a conv: bias[o] + sum over (c, ky, kx) in OIHW reduction order
    of x[c][y*sh+ky-pt][x*sw+kx-pl] * w[o][c][ky][kx] (zero padding).
    x int [Cin,H,W]; w int [Cout, Cin, kh, kw] (dense) or [C, 1, kh, kw] (depthwise);
    bias [Cout]; stride (sh, sw); pad (top, bottom, left, right).
    Returns int64 [Cout, OH, OW]; NOT wrapped (callers use wrap_s32 and flag overflow)."""
    x = to_i64(x)
    w = to_i64(w)
    sh, sw = stride
    pt, pb, pl, pr = pad
    cout, cg, kh, kw = w.shape
    cin, h, wd = x.shape
    if depthwise:
        if not (cg == 1 and cin == cout):
            raise ValueError("depthwise conv needs w [C,1,kh,kw] and x [C,H,W], got %r and %r"
                             % (w.shape, x.shape))
    elif cg != cin:
        raise ValueError("dense conv needs w [Cout,%d,kh,kw], got %r" % (cin, w.shape))
    if pt or pb or pl or pr:
        x = np.pad(x, ((0, 0), (pt, pb), (pl, pr)), mode="constant")
    hp, wp = x.shape[1], x.shape[2]
    if hp < kh or wp < kw:
        raise ValueError("patch %dx%d smaller than kernel %dx%d" % (hp, wp, kh, kw))
    oh = (hp - kh) // sh + 1
    ow = (wp - kw) // sw + 1
    b = to_i64(bias).reshape(-1, 1, 1)
    if depthwise:
        acc = np.zeros((cout, oh, ow), dtype=np.int64)
        for ky in range(kh):
            for kx in range(kw):
                acc += (x[:, ky:ky + sh * (oh - 1) + 1:sh, kx:kx + sw * (ow - 1) + 1:sw]
                        * w[:, 0, ky, kx][:, None, None])
        return acc + b
    if (kh, kw, sh, sw) == (1, 1, 1, 1):
        cols = x.reshape(cin, -1)
    else:
        win = sliding_window_view(x, (kh, kw), axis=(1, 2))[:, ::sh, ::sw]   # [cin,oh,ow,kh,kw]
        cols = win.transpose(0, 3, 4, 1, 2).reshape(cin * kh * kw, oh * ow)
    acc = w.reshape(cout, -1) @ cols
    return acc.reshape(cout, oh, ow) + b


def acc_stats(acc64):
    """Wrapped accumulator and overflow flag/width statistics of an int64 accumulator tensor."""
    wrapped = wrap_s32(acc64)
    ovf = int(np.count_nonzero(wrapped != acc64))
    amax = int(np.abs(acc64).max()) if acc64.size else 0
    return wrapped, {"s32_overflow": ovf, "acc_absmax": amax,
                     "acc_bits": (amax.bit_length() + 1) if amax else 1}


# ----------------------------------------------------------------------- non-conv nodes
def add_requant_align(a, b, ma, sa, mb, sb):
    """ADD node (eits_add_vector semantics): leg a = RNE(a*Ma>>Sa), leg b = RNE(b*Mb>>Sb),
    S33 sum, ONE clamp to S8, no ReLU.  a, b [C,H,W] int; M/S per-channel vectors.
    Returns (out int64, stats)."""
    ra, ea = scaled32(a, ma, sa)
    rb, eb = scaled32(b, mb, sb)
    s = ra + rb
    out = np.clip(s, S8_MIN, S8_MAX)
    stats = {"add_sat": int(np.count_nonzero((s < S8_MIN) | (s > S8_MAX))),
             "scaled32_errors": ea + eb}
    return out, stats


def upsample2x(x):
    """nearest 2x2: every sample copied into a 2x2 block ([C,H,W] -> [C,2H,2W])."""
    x = np.asarray(x)
    return np.repeat(np.repeat(x, 2, axis=1), 2, axis=2)


def mean36(x):
    """MEAN36 ([C,6,6] -> [C,1,1]): t = (sum+18)>>2, out = floor(t*1821 / 2**14) (= floor(t/9),
    i.e. (sum+18)//36 for the S8 range).  Negative samples are an error (counted, value still
    computed by the same formula).  Returns (out int64, stats)."""
    x = to_i64(x)
    if x.ndim != 3 or x.shape[1:] != (6, 6):
        raise ValueError("MEAN36 needs [C,6,6], got %r" % (x.shape,))
    s = x.reshape(x.shape[0], -1).sum(axis=1)
    t = (s + 18) >> 2
    out = (t * MEAN36_SCALE) >> MEAN36_SHIFT
    return out.reshape(-1, 1, 1), {"neg_lanes": int(np.count_nonzero(x < 0))}


def mean2(x):
    """MEAN2 ([C,2,W] -> [C,1,W]): (a+b+1)>>1 per column; negative samples are an error."""
    x = to_i64(x)
    if x.ndim != 3 or x.shape[1] != 2:
        raise ValueError("MEAN2 needs [C,2,W], got %r" % (x.shape,))
    out = (x[:, 0:1, :] + x[:, 1:2, :] + 1) >> 1
    return out, {"neg_lanes": int(np.count_nonzero(x < 0))}


def lif_step(cur, old, thr, valid, leak_shift=LEAK_SHIFT):
    """eits_lif_lane semantics on [C,H,W] tensors: update = old - (old>>3) + current (S33, old
    = 0 when the state is not valid), clamp to S16, spike when clipped >= threshold, soft
    reset (state = clipped - thr, at most one spike).  A threshold outside 1..32767 is an
    error: no spike, state = clipped.  thr is a per-channel vector.
    Returns (spike int64 0/1, new_state int64, stats)."""
    cur = to_i64(cur)
    t = _lane_shape(thr, cur.ndim)
    if valid:
        o = to_i64(old)
        if o.shape != cur.shape:
            raise ValueError("LIF state %r does not match the current %r" % (o.shape, cur.shape))
        if o.size and (o.min() < S16_MIN or o.max() > S16_MAX):
            raise ValueError("LIF state outside S16")
    else:
        o = np.zeros_like(cur)
    leaked = o - (o >> leak_shift)
    integ = leaked + cur
    sat = (integ < S16_MIN) | (integ > S16_MAX)
    v = np.clip(integ, S16_MIN, S16_MAX)
    bad_thr = (t < 1) | (t > S16_MAX)
    spike = (v >= t) & ~bad_thr
    new = np.where(spike, v - t, v)
    stats = {"lif_sat": int(np.count_nonzero(sat)),
             "thr_errors": int(np.count_nonzero(np.broadcast_to(bad_thr, cur.shape))),
             "spikes": int(np.count_nonzero(spike))}
    return spike.astype(np.int64), new, stats
