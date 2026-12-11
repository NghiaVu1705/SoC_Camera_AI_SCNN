#!/usr/bin/env python3
"""Independent reference model + case/vector generator for the P10 preprocess DV (VM-03b).

Written from Spec v2.4 (Appendix D "PRE_*", CR-P0-02, Table p0-pre) and
src/rtl_p10/INTEGRATION_ADDENDUM.md section 17 only; it does not use the RTL, its author
testbench or gen_preprocess_vectors.py.  Verification/oracle/preprocess_ref.py is used as a
THIRD, independent opinion by the self-test (cross-check of the arithmetic building blocks).

Subcommands
  selftest [--deep]         known answers, scalar-vs-numpy cross-check, cross-check against the
                            existing oracle; exit 0 only when everything agrees
  gen OUTDIR [--level full|quick] [--seed N] [--xcheck N]
                            write frame_<k>.hex, cases.txt, cases.lst, exp_<i>.hex, scr_<i>.hex,
                            manifest.txt below OUTDIR (must be outside the package); every Nth RUN case (default 3),
                            every plate case and every small-content coarse case is re-computed with the literal
                            scalar model, a sample also with the existing oracle (mismatch -> exit 1)
  show OUTDIR IDX           print one case (parameters + description)

numpy is used only for speed (640x384 bilinear, 1280x720 frames); the scalar model is pure
Python and is the literal transcription of the Addendum pseudo-code.  Missing numpy ->
'BLOCKED: numpy', exit 3.
"""
import sys
sys.dont_write_bytecode = True
import os
import math
import random
import argparse
import hashlib
import importlib.util

try:
    import numpy as np
except ImportError:                                   # pragma: no cover
    print("BLOCKED: numpy")
    sys.exit(3)

# --------------------------------------------------------------------------- constants
FW, FH = 1280, 720                                    # frozen source frame
MODEL_SHAPE = {0: (640, 384, 3), 1: (96, 96, 3), 2: (192, 128, 3), 3: (160, 32, 1)}
MODEL_NAME = {0: "coarse", 1: "helmet", 2: "plate", 3: "ocr"}
ARENA_BYTES = 1 << 20
SCRATCH_OFF = 0x20000
PL_W, PL_H = 192, 128                                 # plate intermediate size
IDENT = (65536, 0, 0, 0, 65536, 0, 0, 0)
N_FRAMES = 6

R5 = np.array([(v << 3) | (v >> 2) for v in range(32)], dtype=np.int64)
G6 = np.array([(v << 2) | (v >> 4) for v in range(64)], dtype=np.int64)


# --------------------------------------------------------------------------- configuration
class Cfg(object):
    """One programming of the PRE_* block (register view)."""
    def __init__(self, model, cx, cy, cw, ch, sx, sy, arena=0, src=0x01000000, dst=0x10000000,
                 homo=IDENT, dw=None, dh=None):
        self.model = model
        self.arena = arena
        self.src = src
        self.dst = dst
        mw, mh, _ = MODEL_SHAPE.get(model & 3, (0, 0, 0))
        self.dw = mw if dw is None else dw
        self.dh = mh if dh is None else dh
        self.cx, self.cy, self.cw, self.ch = cx, cy, cw, ch
        self.sx, self.sy = sx, sy
        self.homo = tuple(homo)

    # raw register words
    def w_shape(self): return ((self.dh & 0xFFFF) << 16) | (self.dw & 0xFFFF)
    def w_crop0(self): return ((self.cy & 0xFFFF) << 16) | (self.cx & 0xFFFF)
    def w_crop1(self): return ((self.ch & 0xFFFF) << 16) | (self.cw & 0xFFFF)
    def w_scale(self): return ((self.sy & 0xFFFF) << 16) | (self.sx & 0xFFFF)


def fit_scale(cw, ch, dw, dh):
    """Firmware rule (Spec ICD PRE_*): max(ceil(256*CROP_W/DST_W), ceil(256*CROP_H/DST_H))."""
    return max(-(-256 * cw // dw), -(-256 * ch // dh))


def content_size(cw, ch, sx, sy):
    """Addendum 17.3: round half up, one rule."""
    return (cw * 256 + sx // 2) // sx, (ch * 256 + sy // 2) // sy


def cfg_error(c):
    """Reason string when the Spec makes this programming a CFG_ERROR, else None."""
    if c.model > 3:
        return "model>3 (no frozen shape)"
    dw, dh, _ = MODEL_SHAPE[c.model]
    if (c.dw, c.dh) != (dw, dh):
        return "shape"
    if c.dw % 32:
        return "width%32"
    if c.src & 31:
        return "src_align"
    if c.dst & 31:
        return "dst_align"
    if c.cw == 0 or c.ch == 0:
        return "crop_zero"
    if c.cx + c.cw > FW:
        return "crop_x_beyond"
    if c.cy + c.ch > FH:
        return "crop_y_beyond"
    if c.sx == 0 or c.sy == 0:
        return "scale_zero"
    cwid, chei = content_size(c.cw, c.ch, c.sx, c.sy)
    if cwid == 0 or chei == 0:
        return "content_zero"
    if cwid > dw or chei > dh:
        return "content_exceeds"
    return None


# --------------------------------------------------------------------------- scalar model
def rgb565_to_888(p):
    r5, g6, b5 = (p >> 11) & 31, (p >> 5) & 63, p & 31
    return ((r5 << 3) | (r5 >> 2), (g6 << 2) | (g6 >> 4), (b5 << 3) | (b5 >> 2))


def div_rne(a, b):
    """Addendum 17.7: magnitude division, tie away from zero."""
    neg = (a < 0) != (b < 0)
    aa, bb = abs(a), abs(b)
    q, r = divmod(aa, bb)
    if 2 * r >= bb:
        q += 1
    return -q if neg else q


def ref_scalar(c, rows):
    """Literal transcription of Addendum 17.3-17.8.  rows[y][x] = RGB565 int.
    Returns (tensor bytes S8 CHW, scratch beats list or None)."""
    dw, dh, nc = MODEL_SHAPE[c.model]
    cwid, chei = content_size(c.cw, c.ch, c.sx, c.sy)
    left, top = (dw - cwid) >> 1, (dh - chei) >> 1
    npl = 3 if c.model != 3 else 1
    pl = [[[128] * dw for _ in range(dh)] for _ in range(npl)]            # U8, pad 128
    if c.model == 0:
        for y in range(top, top + chei):
            cyv = (2 * y + 1) * c.sy - 256 - 2 * top * c.sy
            for x in range(left, left + cwid):
                cxv = (2 * x + 1) * c.sx - 256 - 2 * left * c.sx
                ix, fx = cxv >> 9, cxv & 511
                iy, fy = cyv >> 9, cyv & 511
                if ix >= c.cw - 1 and fx:
                    ix, fx = c.cw - 1, 0
                if iy >= c.ch - 1 and fy:
                    iy, fy = c.ch - 1, 0
                if ix < 0 or iy < 0 or ix >= c.cw or iy >= c.ch:
                    continue                                                # value 128
                x1, y1 = min(ix + 1, c.cw - 1), min(iy + 1, c.ch - 1)
                p = (rgb565_to_888(rows[c.cy + iy][c.cx + ix]), rgb565_to_888(rows[c.cy + iy][c.cx + x1]),
                     rgb565_to_888(rows[c.cy + y1][c.cx + ix]), rgb565_to_888(rows[c.cy + y1][c.cx + x1]))
                w00, w10 = (512 - fx) * (512 - fy), fx * (512 - fy)
                w01, w11 = (512 - fx) * fy, fx * fy
                for k in range(3):
                    acc = p[0][k] * w00 + p[1][k] * w10 + p[2][k] * w01 + p[3][k] * w11
                    q, rem = acc >> 18, acc & ((1 << 18) - 1)
                    pl[k][y][x] = q + 1 if (rem > 131072 or (rem == 131072 and (q & 1))) else q
    else:
        pw, ph = (PL_W, PL_H) if c.model == 2 else (dw, dh)
        for y in range(top, top + chei):
            sy_ = ((2 * (y - top) + 1) * c.ch) // (2 * chei)
            for x in range(left, left + cwid):
                sx_ = ((2 * (x - left) + 1) * c.cw) // (2 * cwid)
                r, g, b = rgb565_to_888(rows[c.cy + sy_][c.cx + sx_])
                if c.model == 3:
                    pl[0][y][x] = (77 * r + 150 * g + 29 * b + 128) >> 8
                else:
                    pl[0][y][x], pl[1][y][x], pl[2][y][x] = r, g, b
    scratch = None
    if c.model == 2:
        s8 = [[[v ^ 0x80 for v in row] for row in plane] for plane in pl]    # intermediate in S8
        scratch = []
        for iy in range(PL_H):
            for ix in range(PL_W):
                beat = bytearray(32)
                beat[0], beat[1], beat[2] = s8[0][iy][ix], s8[1][iy][ix], s8[2][iy][ix]
                scratch.append(bytes(beat))
        h0, h1, h2, h3, h4, h5, h6, h7 = c.homo
        out = [[[0] * dw for _ in range(dh)] for _ in range(3)]                # S8 pad = 0
        for y in range(dh):
            for x in range(dw):
                den = h6 * x + h7 * y + 65536
                xn = h0 * x + h1 * y + h2
                yn = h3 * x + h4 * y + h5
                if den == 0:
                    continue
                hx, hy = div_rne(xn, den), div_rne(yn, den)
                if hx < 0 or hy < 0 or hx >= PL_W or hy >= PL_H:
                    continue
                for k in range(3):
                    out[k][y][x] = s8[k][hy][hx]
        data = bytearray()
        for k in range(3):
            for y in range(dh):
                data.extend(v & 0xFF for v in out[k][y])
        return bytes(data), scratch
    data = bytearray()
    for k in range(npl):
        for y in range(dh):
            data.extend((v ^ 0x80) & 0xFF for v in pl[k][y])
    return bytes(data), scratch


# --------------------------------------------------------------------------- numpy model
def _rne_shift18(acc):
    q = acc >> 18
    rem = acc & ((1 << 18) - 1)
    up = (rem > 131072) | ((rem == 131072) & ((q & 1) == 1))
    return q + up.astype(np.int64)


def ref_numpy(c, frame, stats=None):
    """Vectorised implementation of the same contract.  frame: uint16 (720, 1280).
    Returns (tensor uint8 array (C,H,W) in S8, scratch uint8 array (24576,32) or None).
    stats (dict, optional) receives coverage counters: coarse 'ties_down'/'ties_up' (exact RNE ties rounded down /
    up, all planes), 'inpad' (pixels inside the content rectangle that are pad); plate 'den0', 'oor', 'inr'."""
    dw, dh, nc = MODEL_SHAPE[c.model]
    cwid, chei = content_size(c.cw, c.ch, c.sx, c.sy)
    left, top = (dw - cwid) >> 1, (dh - chei) >> 1
    roi = frame[c.cy:c.cy + c.ch, c.cx:c.cx + c.cw].astype(np.int64)
    rr, gg, bb = R5[(roi >> 11) & 31], G6[(roi >> 5) & 63], R5[roi & 31]
    npl = 1 if c.model == 3 else 3
    pl = np.full((npl, dh, dw), 128, dtype=np.int64)
    dx = np.arange(cwid, dtype=np.int64)
    dy = np.arange(chei, dtype=np.int64)
    if c.model == 0:
        cxv = (2 * dx + 1) * c.sx - 256
        cyv = (2 * dy + 1) * c.sy - 256
        ix, fx = cxv >> 9, cxv & 511
        iy, fy = cyv >> 9, cyv & 511
        m = (ix >= c.cw - 1) & (fx != 0)
        ix, fx = np.where(m, c.cw - 1, ix), np.where(m, 0, fx)
        m = (iy >= c.ch - 1) & (fy != 0)
        iy, fy = np.where(m, c.ch - 1, iy), np.where(m, 0, fy)
        vx = (ix >= 0) & (ix < c.cw)
        vy = (iy >= 0) & (iy < c.ch)
        x1 = np.clip(np.minimum(ix + 1, c.cw - 1), 0, c.cw - 1)
        y1 = np.clip(np.minimum(iy + 1, c.ch - 1), 0, c.ch - 1)
        ixc, iyc = np.clip(ix, 0, c.cw - 1), np.clip(iy, 0, c.ch - 1)
        w00 = (512 - fy)[:, None] * (512 - fx)[None, :]
        w10 = (512 - fy)[:, None] * fx[None, :]
        w01 = fy[:, None] * (512 - fx)[None, :]
        w11 = fy[:, None] * fx[None, :]
        valid = vy[:, None] & vx[None, :]
        for k, plane in enumerate((rr, gg, bb)):
            acc = (plane[np.ix_(iyc, ixc)] * w00 + plane[np.ix_(iyc, x1)] * w10 +
                   plane[np.ix_(y1, ixc)] * w01 + plane[np.ix_(y1, x1)] * w11)
            val = np.where(valid, _rne_shift18(acc), 128)
            pl[k, top:top + chei, left:left + cwid] = val
            if stats is not None:
                rem = acc & ((1 << 18) - 1)
                tie = valid & (rem == 131072)
                q = acc >> 18
                stats["ties_up"] = stats.get("ties_up", 0) + int((tie & ((q & 1) == 1)).sum())
                stats["ties_down"] = stats.get("ties_down", 0) + int((tie & ((q & 1) == 0)).sum())
        if stats is not None:
            stats["inpad"] = int((~valid).sum())
    else:
        sxi = ((2 * dx + 1) * c.cw) // (2 * cwid)
        syi = ((2 * dy + 1) * c.ch) // (2 * chei)
        sel = np.ix_(syi, sxi)
        if c.model == 3:
            pl[0, top:top + chei, left:left + cwid] = (77 * rr[sel] + 150 * gg[sel] + 29 * bb[sel] + 128) >> 8
        else:
            for k, plane in enumerate((rr, gg, bb)):
                pl[k, top:top + chei, left:left + cwid] = plane[sel]
    if c.model != 2:
        return ((pl ^ 0x80) & 0xFF).astype(np.uint8), None
    s8 = (pl ^ 0x80) & 0xFF                                             # intermediate, S8
    scr = np.zeros((PL_W * PL_H, 32), dtype=np.uint8)
    for k in range(3):
        scr[:, k] = s8[k].reshape(-1).astype(np.uint8)
    h = [np.int64(v) for v in c.homo]
    yy, xx = np.mgrid[0:dh, 0:dw].astype(np.int64)
    den = h[6] * xx + h[7] * yy + 65536
    xn = h[0] * xx + h[1] * yy + h[2]
    yn = h[3] * xx + h[4] * yy + h[5]
    zero = den == 0
    ds = np.where(zero, 1, den)

    def drne(a, b):
        neg = (a < 0) != (b < 0)
        aa, bq = np.abs(a), np.abs(b)
        q = aa // bq
        r = aa - q * bq
        q = q + (2 * r >= bq).astype(np.int64)
        return np.where(neg, -q, q)
    hx, hy = drne(xn, ds), drne(yn, ds)
    ok = (~zero) & (hx >= 0) & (hx < PL_W) & (hy >= 0) & (hy < PL_H)
    if stats is not None:
        stats["den0"] = int(zero.sum())
        stats["inr"] = int(ok.sum())
        stats["oor"] = int(((~zero) & (~ok)).sum())
    hxc, hyc = np.clip(hx, 0, PL_W - 1), np.clip(hy, 0, PL_H - 1)
    out = np.zeros((3, dh, dw), dtype=np.int64)
    for k in range(3):
        out[k] = np.where(ok, s8[k][hyc, hxc], 0)
    return out.astype(np.uint8), scr


# --------------------------------------------------------------------------- frames
def make_frame(fid):
    """Deterministic 720x1280 RGB565 frames (uint16)."""
    rs = np.random.RandomState(1000 + fid)
    if fid == 0:                                       # white noise, every pixel distinct
        return rs.randint(0, 65536, size=(FH, FW)).astype(np.uint16)
    if fid == 1:                                       # smooth ramps + a little noise
        y, x = np.mgrid[0:FH, 0:FW]
        r = ((x * 31) // FW + rs.randint(0, 2, size=(FH, FW))).clip(0, 31)
        g = ((y * 63) // FH + (x // 40) % 3).clip(0, 63)
        b = (((x + y) * 31) // (FW + FH) + rs.randint(0, 2, size=(FH, FW))).clip(0, 31)
        return ((r << 11) | (g << 5) | b).astype(np.uint16)
    if fid == 2:                                       # saturated / corner colours
        pal = np.array([0x0000, 0xFFFF, 0xF800, 0x07E0, 0x001F, 0xFFE0, 0x07FF, 0xF81F,
                        0x8410, 0x7BEF, 0x0821, 0xF7DE], dtype=np.uint16)
        return pal[rs.randint(0, len(pal), size=(FH, FW))]
    if fid == 3:
        return np.full((FH, FW), 0xFFFF, dtype=np.uint16)
    if fid == 4:
        return np.zeros((FH, FW), dtype=np.uint16)
    y, x = np.mgrid[0:FH, 0:FW]                        # fid 5: pixel checkerboard, white/black + noise bits
    cb = ((x + y) & 1).astype(np.uint16)
    return np.where(cb == 1, 0xFFFF, rs.randint(0, 3, size=(FH, FW))).astype(np.uint16)


def beats_hex(arr_bytes):
    """bytes -> text lines of 64 hex digits (one 256-bit beat per line, byte 0 = bits [7:0])."""
    a = np.frombuffer(arr_bytes, dtype=np.uint8).reshape(-1, 32)[:, ::-1]
    h = a.tobytes().hex()
    return "\n".join(h[i:i + 64] for i in range(0, len(h), 64)) + "\n"


# --------------------------------------------------------------------------- cross-checks
def _load_oracle():
    here = os.path.dirname(os.path.abspath(__file__))
    path = os.path.join(here, "..", "oracle", "preprocess_ref.py")
    spec = importlib.util.spec_from_file_location("eits_preprocess_oracle", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def oracle_tensor(orc, c, rows):
    """Expected tensor from the EXISTING oracle building blocks wrapped by the Addendum 17.3
    content rectangle (the oracle itself has no content rectangle).  Returns bytes (S8, CHW)."""
    dw, dh, nc = MODEL_SHAPE[c.model]
    cwid, chei = content_size(c.cw, c.ch, c.sx, c.sy)
    left, top = (dw - cwid) >> 1, (dh - chei) >> 1
    roi = [rows[c.cy + y][c.cx:c.cx + c.cw] for y in range(c.ch)]
    rgb = [[orc.rgb565_to_rgb888(p) for p in row] for row in roi]
    npl = 1 if c.model == 3 else 3
    pl = [[[128] * dw for _ in range(dh)] for _ in range(npl)]
    if c.model == 0:
        for k in range(3):
            plane = [[px[k] for px in row] for row in rgb]
            res = orc.bilinear_half_pixel_q8(plane, c.cw, c.ch, cwid, chei, c.sx, c.sy)
            for y in range(chei):
                pl[k][top + y][left:left + cwid] = res[y]
    elif c.model == 3:
        plane = [[orc.gray_ocr(*px) for px in row] for row in rgb]
        res = orc.nearest_center(plane, c.cw, c.ch, cwid, chei)
        for y in range(chei):
            pl[0][top + y][left:left + cwid] = res[y]
    else:
        for k in range(3):
            plane = [[px[k] for px in row] for row in rgb]
            res = orc.nearest_center(plane, c.cw, c.ch, cwid, chei)
            for y in range(chei):
                pl[k][top + y][left:left + cwid] = res[y]
    if c.model == 2:
        s8 = [[[v ^ 0x80 for v in row] for row in plane] for plane in pl]
        out = bytearray()
        maps = [[orc.homography_q16_16(x, y, c.homo) for x in range(dw)] for y in range(dh)]
        for k in range(3):
            for y in range(dh):
                for x in range(dw):
                    m = maps[y][x]
                    if m is None or not (0 <= m[0] < PL_W and 0 <= m[1] < PL_H):
                        out.append(0)
                    else:
                        out.append(s8[k][m[1]][m[0]])
        return bytes(out)
    out = bytearray()
    for k in range(npl):
        for y in range(dh):
            out.extend((v ^ 0x80) & 0xFF for v in pl[k][y])
    return bytes(out)


_checks = 0
_errors = 0


def _chk(cond, msg):
    global _checks, _errors
    _checks += 1
    if not cond:
        _errors += 1
        print("PP_REF: MISMATCH " + msg)


def _rand_valid_cfg(rng, model, max_content_px=None, homo=IDENT):
    """Random valid programming (retry until the Spec accepts it)."""
    dw, dh, _ = MODEL_SHAPE[model]
    while True:
        cw = rng.choice([rng.randint(1, 40), rng.randint(1, 400), rng.randint(1, FW)])
        ch = rng.choice([rng.randint(1, 30), rng.randint(1, 300), rng.randint(1, FH)])
        cx, cy = rng.randint(0, FW - cw), rng.randint(0, FH - ch)
        if rng.random() < 0.5:
            sx = sy = fit_scale(cw, ch, dw, dh)
        else:
            sx, sy = rng.randint(1, 700), rng.randint(1, 700)
        c = Cfg(model, cx, cy, cw, ch, sx, sy, homo=homo)
        if cfg_error(c):
            continue
        if max_content_px is not None:
            a, b = content_size(cw, ch, sx, sy)
            if a * b > max_content_px:
                continue
        return c


def selftest(deep=False):
    # 1. known answers computed by hand from the Addendum text
    _chk(rgb565_to_888(0xF800) == (255, 0, 0), "rgb565 red")
    _chk(rgb565_to_888(0x07E0) == (0, 255, 0), "rgb565 green")
    _chk(rgb565_to_888(0x001F) == (0, 0, 255), "rgb565 blue")
    _chk(rgb565_to_888(0x8410) == (132, 130, 132), "rgb565 mid grey 0x8410")
    _chk(content_size(1280, 720, 512, 512) == (640, 360), "coarse full-frame content 640x360")
    _chk(fit_scale(1280, 720, 640, 384) == 512, "coarse fit scale 512")
    _chk(fit_scale(120, 150, 96, 96) == 400, "helmet fit scale 400")
    _chk(content_size(120, 150, 400, 400) == (77, 96), "helmet 120x150 content 77x96")
    _chk(div_rne(5, 2) == 3 and div_rne(-5, 2) == -3 and div_rne(4, 2) == 2 and div_rne(-1, -2) == 1,
         "div_rne tie away from zero")
    _chk(div_rne(0, -7) == 0, "div_rne 0/neg")
    _chk(cfg_error(Cfg(0, 0, 0, 1280, 720, 512, 512)) is None, "coarse full frame valid")
    _chk(cfg_error(Cfg(0, 0, 0, 1280, 720, 256, 256)) == "content_exceeds", "coarse scale 256 -> content 1280")
    _chk(cfg_error(Cfg(1, 0, 0, 1, 1, 65535, 65535)) == "content_zero", "content zero")
    _chk(cfg_error(Cfg(1, 0xFFFF, 0, 2, 1, 400, 400)) == "crop_x_beyond", "16-bit wrap of CROP_X+CROP_W")
    # 2. scalar vs numpy on random configurations of all four models (and vs the oracle)
    orc = _load_oracle()
    rs = np.random.RandomState(77)
    frame = (rs.randint(0, 65536, size=(FH, FW))).astype(np.uint16)
    rows = frame.tolist()
    rng = random.Random(4242)
    n_each = 14 if deep else 7
    for model in (1, 3, 2, 0):
        for i in range(n_each):
            homo = IDENT
            if model == 2 and i % 2:
                homo = tuple(rng.randint(-(1 << 20), 1 << 20) for _ in range(8))
                homo = homo[:6] + (rng.randint(-300, 300), rng.randint(-300, 300))
            lim = 6000 if model == 0 else None
            c = _rand_valid_cfg(rng, model, max_content_px=lim, homo=homo)
            t_np, s_np = ref_numpy(c, frame)
            t_sc, s_sc = ref_scalar(c, rows)
            _chk(t_np.reshape(-1).tobytes() == t_sc, "numpy vs scalar tensor model=%d case=%d" % (model, i))
            if model == 2:
                _chk(b"".join(s_sc) == s_np.tobytes(), "numpy vs scalar scratch case=%d" % i)
            if i < (3 if not deep else 6):
                t_or = oracle_tensor(orc, c, rows)
                _chk(t_or == t_sc, "oracle-wrapped vs scalar tensor model=%d case=%d" % (model, i))
    # a full-size coarse run (real letterbox) against the scalar model, once
    c = Cfg(0, 0, 0, 1280, 720, 512, 512)
    t_np, _ = ref_numpy(c, frame)
    if deep:
        t_sc, _ = ref_scalar(c, rows)
        _chk(t_np.reshape(-1).tobytes() == t_sc, "coarse full frame numpy vs scalar")
    top_rows = t_np[0, :12, :]
    _chk(int(top_rows.min()) == 0 and int(top_rows.max()) == 0, "letterbox pad rows are S8 0")
    # 3. degenerate / singular homographies (den == 0 -> pad, no exception)
    c = Cfg(2, 100, 100, 400, 300, fit_scale(400, 300, 192, 128), fit_scale(400, 300, 192, 128),
            homo=(65536, 0, 0, 0, 65536, 0, -512, 0))                    # den = 0 on column x = 128
    t_np, _ = ref_numpy(c, frame)
    t_sc, _ = ref_scalar(c, rows)
    _chk(t_np.reshape(-1).tobytes() == t_sc, "singular column homography numpy vs scalar")
    _chk(int(np.abs(t_np[:, :, 128]).max()) == 0, "den==0 column is pad")
    print("PP_REF: %s checks=%d errors=%d" % ("PASS" if _errors == 0 else "FAIL", _checks, _errors))
    return 0 if _errors == 0 else 1


# --------------------------------------------------------------------------- case builder
SRC_BASES = [0x01000000, 0x00000000, 0x02345660, 0x7FE00020, 0xFFE00000, 0x00001000, 0x10800000, 0x0DEADBE0]
DST_BASES = [0x10000000, 0x10000000, 0x20000000, 0x12345680, 0x30000000, 0x7F000020, 0xC0000000, 0x1FF00000]
FLAG_POLL = 1          # poll PRE_STATUS over APB while the job runs
FLAG_SCRIBBLE = 2      # write garbage to config registers after START (observation only)
FLAG_NOCLEAR = 4       # do not W1C DONE after the job (next START with DONE still set)
FLAG_BACK2BACK = 8     # no idle gap between completion handling and the next programming
FLAG_POLLFAST = 16     # poll PRE_STATUS every 1..5 cycles while the job runs


class Case(object):
    def __init__(self, sec, desc, cfg, kind="RUN", frame=0, prof=0, flags=0):
        self.sec, self.desc, self.cfg, self.kind = sec, desc, cfg, kind
        self.frame, self.prof, self.flags = frame, prof, flags
        self.idx = -1
        self.grp = -1


class Builder(object):
    def __init__(self, seed, level):
        self.rng = random.Random(seed)
        self.level = level
        self.cases = []
        self.n_addr = 0
        self.grp_id = None          # cases of one group (back-to-back sequences) always run in the same shard

    def begin_group(self):
        self.grp_id = len(self.cases)

    def end_group(self):
        self.grp_id = None

    def bases(self, arena=None):
        i = self.n_addr
        self.n_addr += 1
        s = SRC_BASES[(i * 3 + 1) % len(SRC_BASES)]
        d = DST_BASES[(i * 5 + 2) % len(DST_BASES)]
        a = (i // 2) % 2 if arena is None else arena
        # keep dst + arena MiB + 1 MiB below 2^32 and the frame disjoint from both arenas
        if d + (a + 1) * ARENA_BYTES > (1 << 32):
            d = 0x10000000
        if s < d + 2 * ARENA_BYTES and d < s + FW * FH * 2:
            s = 0x01000000
        assert not (s < d + 2 * ARENA_BYTES and d < s + FW * FH * 2), "frame overlaps the arenas"
        return s, d, a

    def add(self, sec, desc, model, cx, cy, cw, ch, sx=None, sy=None, kind="AUTO", frame=0, prof=None,
            flags=0, homo=IDENT, dw=None, dh=None, src=None, dst=None, arena=None, heavy=False):
        """kind RUN/CFG are asserted against the Spec rule; AUTO classifies by the Spec rule."""
        mw, mh, _ = MODEL_SHAPE.get(model & 3, (96, 96, 3))
        if sx is None:
            sx = fit_scale(cw, ch, mw, mh) if cw and ch else 256
        if sy is None:
            sy = sx
        for fld in (cx, cy, cw, ch, sx, sy):
            assert 0 <= fld <= 0xFFFF, "register field out of range in %s %s" % (sec, desc)
        s0, d0, a0 = self.bases(arena)
        c = Cfg(model, cx, cy, cw, ch, sx, sy, arena=a0 if arena is None else arena,
                src=s0 if src is None else src, dst=d0 if dst is None else dst, homo=homo, dw=dw, dh=dh)
        why = cfg_error(c)
        if kind == "AUTO":
            kind = "CFG" if why else "RUN"
            if why:
                sec = sec + "~cfg"
        if kind == "RUN" and why:
            raise SystemExit("builder: RUN case is a CFG error (%s): %s %s" % (why, sec, desc))
        if kind == "CFG" and not why:
            raise SystemExit("builder: CFG case is valid: %s %s" % (sec, desc))
        if prof is None:
            n = len(self.cases)
            pool = [0, 1, 2, 3, 4, 6, 7] if heavy else [0, 1, 2, 3, 4, 5, 6, 7]
            prof = pool[(n * 7 + (n >> 3)) % len(pool)]
        case = Case(sec, desc + ("" if why is None else " [%s]" % why), c, kind, frame, prof, flags)
        case.idx = len(self.cases)
        case.grp = case.idx if self.grp_id is None else self.grp_id
        if flags & (FLAG_NOCLEAR | FLAG_BACK2BACK):
            assert case.grp != case.idx, "a back-to-back/no-clear case must belong to a group started earlier"
        self.cases.append(case)
        return case

    # ---------------------------------------------------------------- nearest-type model sweeps
    def sweeps(self, model, tag, n_ladder, n_walk, n_rand, n_scale, n_small=0):
        rng = self.rng
        mw, mh, _ = MODEL_SHAPE[model]
        W = [1, 2, 3, 5, 7, 8, 13, 15, 16, 17, 31, 32, 33, 47, 64, 95, 96, 97, 127, 128, 129, 160, 191, 192,
             193, 255, 256, 257, 383, 384, 385, 601, 640, 641, 1023, 1277, 1279, 1280]
        H = [1, 2, 3, 7, 9, 16, 31, 32, 33, 63, 64, 65, 95, 96, 97, 127, 128, 129, 359, 360, 361, 719, 720]
        # size ladder with the firmware fit scale; positions random but valid
        pairs = [(w, h) for w in W for h in H]
        rng.shuffle(pairs)
        for (w, h) in pairs[:n_ladder]:
            x0, y0 = rng.randint(0, FW - w), rng.randint(0, FH - h)
            self.add(tag + "_ladder", "roi %dx%d at (%d,%d) fit" % (w, h, x0, y0), model, x0, y0, w, h,
                     frame=rng.choice([0, 0, 0, 0, 0, 1, 2, 2, 3, 4, 5]))
        # exhaustive small ROI sizes (1..n x 1..n, firmware fit scale; thin ones may be CFG_ERROR by the Spec rule)
        for w in range(1, n_small + 1):
            for h in range(1, n_small + 1):
                self.add(tag + "_small", "exhaustive small roi %dx%d" % (w, h), model, 7 * w + 3, 11 * h + 5, w, h,
                         frame=(w + h) % 3 if (w * h) % 5 == 0 else 0)
        # one-pixel walk across beat/burst boundaries and the frame edges
        w, h = (45, 33) if model != 3 else (61, 9)
        for k in range(n_walk):
            self.add(tag + "_walkx", "x0=%d (roi %dx%d)" % (k, w, h), model, k, 3, w, h)
        for k in range(n_walk // 2):
            self.add(tag + "_walkr", "right edge: x0=%d (roi %dx%d)" % (FW - w - k, w, h), model, FW - w - k,
                     FH - h - (k % 4), w, h)
        for y0 in (0, 1, 2, 3, FH - h, FH - h - 1, FH - h - 2, 358, 359, 360):
            self.add(tag + "_walky", "y0=%d (roi %dx%d)" % (y0, w, h), model, 129, y0, w, h)
        # burst boundary (8-beat = 128-pixel units) and beat (16-pixel) alignment
        for x0 in (15, 16, 17, 127, 128, 129, 255, 256, 1151, 1152, 1153, 1263, 1264, 1265):
            for w2 in (1, 2, 17, 129):
                if x0 + w2 <= FW and (x0 * 7 + w2) % 3 != 0:
                    self.add(tag + "_burst", "x0=%d w=%d" % (x0, w2), model, x0, 300 + (x0 % 5), w2, 6 + (w2 % 7))
        for x1 in (16, 17, 127, 128, 129, 255, 257, 1024, 1279, 1280):     # roi END on the boundary
            w2 = 47 if model != 3 else 31
            if x1 < w2:
                continue
            self.add(tag + "_burst_end", "x1=%d (roi %dx11)" % (x1, w2), model, x1 - w2, 100, w2, 11)
        # scale ladder: fixed ROI, scale from the minimum valid upwards, odd / prime ratios
        for (cw, ch, cx, cy) in ((200, 150, 33, 21), (31, 17, 1000, 500)):
            smin = 1
            while True:
                c0 = Cfg(model, cx, cy, cw, ch, smin, smin)
                a, b = content_size(cw, ch, smin, smin)
                if a <= mw and b <= mh:
                    break
                smin += 1
            vals = list(range(smin, smin + n_scale // 2))
            for s in vals:
                self.add(tag + "_scale", "roi %dx%d scale=%d content=%dx%d" % (cw, ch, s, *content_size(cw, ch, s, s)),
                         model, cx, cy, cw, ch, s, s)
        # anisotropic scales / letterbox leftovers (odd and even)
        for i in range(n_scale // 2):
            cw, ch = rng.randint(2, 300), rng.randint(2, 200)
            sx0, sy0 = -(-256 * cw // mw), -(-256 * ch // mh)          # smallest scale per axis that fits the content
            sx, sy = sx0 + rng.randint(0, 90), sy0 + rng.randint(0, 90)
            if cfg_error(Cfg(model, 0, 0, cw, ch, sx, sy)):
                continue
            x0, y0 = rng.randint(0, FW - cw), rng.randint(0, FH - ch)
            self.add(tag + "_aniso", "roi %dx%d scale=(%d,%d) content=%dx%d" % (cw, ch, sx, sy, *content_size(cw, ch, sx, sy)),
                     model, x0, y0, cw, ch, sx, sy, frame=rng.choice([0, 1]))
        # extremes
        for (x0, y0, w2, h2) in ((0, 0, 1, 1), (FW - 1, FH - 1, 1, 1), (0, FH - 1, 1, 1), (FW - 1, 0, 1, 1),
                                 (0, 0, FW, FH), (0, 0, 1, FH), (0, 0, FW, 1), (FW - 1, 0, 1, FH),
                                 (0, FH - 1, FW, 1), (FW - 2, FH - 2, 2, 2), (0, 0, 2, 2), (1, 1, FW - 1, FH - 1)):
            self.add(tag + "_extreme", "roi %dx%d at (%d,%d)" % (w2, h2, x0, y0), model, x0, y0, w2, h2)
        # primes
        for (w2, h2) in ((97, 89), (1259, 709), (1277, 719), (13, 7), (601, 401), (1213, 3), (5, 701)):
            x0, y0 = rng.randint(0, FW - w2), rng.randint(0, FH - h2)
            self.add(tag + "_prime", "prime roi %dx%d at (%d,%d)" % (w2, h2, x0, y0), model, x0, y0, w2, h2)
        # random
        for i in range(n_rand):
            c = _rand_valid_cfg(rng, model)
            self.add(tag + "_rand", "random roi %dx%d at (%d,%d) scale=(%d,%d)" % (c.cw, c.ch, c.cx, c.cy, c.sx, c.sy),
                     model, c.cx, c.cy, c.cw, c.ch, c.sx, c.sy, frame=rng.choice([0, 0, 0, 1, 2, 5]))


def build_cases(level="full", seed=20261111):
    b = Builder(seed, level)
    rng = b.rng
    full = level == "full"
    # ---------- smoke head of the list (also reused by the directed tests): small, fast jobs
    b.add("smoke", "helmet 120x150 fit", 1, 400, 200, 120, 150, prof=0, flags=FLAG_POLL)
    b.add("smoke", "ocr 160x32-ish roi", 3, 50, 60, 320, 64, prof=1)
    # ---------- helmet / OCR sweeps
    if full:
        b.sweeps(1, "helmet", n_ladder=60, n_walk=40, n_rand=60, n_scale=60, n_small=8)
        b.sweeps(3, "ocr", n_ladder=40, n_walk=24, n_rand=50, n_scale=40, n_small=8)
    else:
        b.sweeps(1, "helmet", n_ladder=6, n_walk=6, n_rand=6, n_scale=6, n_small=3)
        b.sweeps(3, "ocr", n_ladder=4, n_walk=4, n_rand=5, n_scale=4, n_small=3)
    # ---------- plate: pass-1 geometry with identity homography, then homography families
    n_pl_id = 14 if full else 3
    for i in range(n_pl_id):
        c = _rand_valid_cfg(rng, 2)
        b.add("plate_id", "identity homo roi %dx%d at (%d,%d) scale=(%d,%d)" % (c.cw, c.ch, c.cx, c.cy, c.sx, c.sy),
              2, c.cx, c.cy, c.cw, c.ch, c.sx, c.sy, frame=rng.choice([0, 1]), heavy=True)
    plate_roi = (310, 480, 400, 128)
    fit = fit_scale(400, 128, 192, 128)
    homos = [
        ("translate +3,-2", (65536, 0, 3 << 16, 0, 65536, -2 << 16, 0, 0)),
        ("translate -7,+5", (65536, 0, -7 << 16, 0, 65536, 5 << 16, 0, 0)),
        ("zoom out x0.5", (131072, 0, 0, 0, 131072, 0, 0, 0)),
        ("zoom in x2", (32768, 0, 0, 0, 32768, 0, 0, 0)),
        ("rotation ~15deg", (63302, -16962, 20 << 16, 16962, 63302, -30 << 16, 0, 0)),
        ("shear", (65536, 20000, 0, 0, 65536, 0, 0, 0)),
        ("perspective h6,h7 small", (65536, 0, 0, 0, 65536, 0, 30, -40)),
        ("perspective stronger", (60000, 3000, 5 << 16, -2000, 64000, 2 << 16, 120, 200)),
        ("den zero on column x=128", (65536, 0, 0, 0, 65536, 0, -512, 0)),
        ("den zero on row y=64", (65536, 0, 0, 0, 65536, 0, 0, -1024)),
        ("den zero on diagonal", (65536, 0, 0, 0, 65536, 0, -256, -512)),
        ("den sign change (negative half)", (65536, 0, 0, 0, 65536, 0, -700, 0)),
        ("den == 1 at one pixel", (65536, 0, 0, 0, 65536, 0, -65535, 0)),
        ("near-degenerate den=+-small", (65536, 0, 0, 0, 65536, 0, -513, 0)),
        ("collapse to a point", (0, 0, 40 << 16, 0, 0, 30 << 16, 0, 0)),
        ("all zero", (0, 0, 0, 0, 0, 0, 0, 0)),
        ("mirror x", (-65536, 0, 191 << 16, 0, 65536, 0, 0, 0)),
        ("mirror xy", (-65536, 0, 191 << 16, 0, -65536, 127 << 16, 0, 0)),
        ("huge numerator", (0x7FFFFFFF, 0x7FFFFFFF, 0x7FFFFFFF, 0x7FFFFFFF, 0x7FFFFFFF, 0x7FFFFFFF, 0, 0)),
        ("huge negative", (-0x80000000, -0x80000000, -0x80000000, -0x80000000, -0x80000000, -0x80000000, 0, 0)),
        ("huge num / tiny den", (0x7FFFFFFF, 0, 0, 0, 65536, 0, -511, 0)),
        ("quotient wraps 32 bit", (0x7FFFFFFF, 0, 5 << 16, 0, 65536, 0, -65535, 0)),
        ("extreme den coeffs", (65536, 0, 0, 0, 65536, 0, 0x7FFFFFFF, -0x80000000)),
        ("fractional exact ties", (32768, 0, 0, 0, 32768, 0, 0, 0)),
        ("half-pixel translate", (65536, 0, 32768, 0, 65536, 32768, 0, 0)),
        ("tie rounding both signs", (65536, 0, -32768, 0, 65536, -32768, 0, 0)),
    ]
    if not full:
        homos = homos[:3] + homos[8:10] + homos[18:19]
    for name, h in homos:
        b.add("plate_homo", name, 2, plate_roi[0], plate_roi[1], plate_roi[2], plate_roi[3], fit, fit,
              homo=h, frame=0, heavy=True)
    if full:
        for i in range(6):                           # random 4-point homographies (as firmware would compute)
            h = quad_homography(rng)
            c = _rand_valid_cfg(rng, 2)
            b.add("plate_quad", "random quad->rect homography roi %dx%d" % (c.cw, c.ch), 2, c.cx, c.cy, c.cw, c.ch,
                  c.sx, c.sy, homo=h, frame=rng.choice([0, 1]), heavy=True)
        for i in range(4):                           # fully random coefficients (mostly out of range -> pad)
            h = tuple(rng.randint(-(1 << 31), (1 << 31) - 1) >> rng.choice([0, 8, 14, 18, 22]) for _ in range(8))
            b.add("plate_rand", "random 32-bit coefficients %d" % i, 2, plate_roi[0], plate_roi[1], plate_roi[2],
                  plate_roi[3], fit, fit, homo=h, frame=0, heavy=True)
    # ---------- coarse bilinear: real letterbox, 1-pixel offsets, upscaling, odd ratios, extremes
    if full:
        coarse = [
            ("full frame 1280x720 scale 512 (real letterbox, RNE ties)", 0, 0, 1280, 720, 512, 512, 0),
            ("same size, crop at (0,0) 1279x719", 0, 0, 1279, 719, 512, 512, 0),
            ("crop shifted by one pixel (1,1) 1279x719", 1, 1, 1279, 719, 512, 512, 0),
            ("crop shifted by one pixel in x only (1,0)", 1, 0, 1279, 720, 512, 512, 1),
            ("bottom-right corner roi 959x539", 321, 181, 959, 539, 512, 512, 0),
            ("small roi upscale x4 (160x90 -> 640x360)", 100, 50, 160, 90, 64, 64, 0),
            ("tiny roi 3x2 upscale", 700, 300, 3, 2, 2, 2, 0),
            ("odd scale 513 full frame", 0, 0, 1280, 720, 513, 513, 2),
            ("prime roi 997x563 fit", 111, 77, 997, 563, fit_scale(997, 563, 640, 384), fit_scale(997, 563, 640, 384), 0),
            ("anisotropic scale 300x450", 40, 30, 700, 500, 300, 450, 0),
            ("one-axis upscale 100x720", 600, 0, 100, 720, 160, 512, 1),
            ("white frame ties/overflow", 0, 0, 1280, 720, 512, 512, 3),
            ("pixel checkerboard frame", 0, 0, 1280, 720, 512, 512, 5),
            ("saturated colours roi 640x360 scale 256", 17, 9, 640, 360, 256, 256, 2),
        ]
    else:
        coarse = [
            ("full frame 1280x720 scale 512 (real letterbox, RNE ties)", 0, 0, 1280, 720, 512, 512, 0),
            ("crop shifted by one pixel (1,1) 1279x719", 1, 1, 1279, 719, 512, 512, 0),
        ]
    for desc, x0, y0, w, h, sx, sy, fr in coarse:
        b.add("coarse", desc, 0, x0, y0, w, h, sx, sy, frame=fr, heavy=True)
    # ---------- the real firmware address map (Spec memory map): camera ring slots and the two tensor arenas
    RING, FRM_B, HEAP = 0x20000000, 1843200, 0x10000000
    nreal = 4 if full else 2
    for k in range(nreal):
        b.add("realmap", "helmet roi from camera ring slot %d, arena %d" % (k, k & 1), 1, 300 + 11 * k, 150 + 7 * k,
              140 + 9 * k, 160 - 5 * k, src=RING + k * FRM_B, dst=HEAP, arena=k & 1, frame=k % 3)
    b.add("realmap", "ocr roi from camera ring slot 2, arena 1", 3, 520, 410, 330, 70, src=RING + 2 * FRM_B, dst=HEAP,
          arena=1, frame=0)
    if full:
        b.add("realmap", "plate roi from camera ring slot 3, arena 0", 2, 610, 380, 220, 70,
              fit_scale(220, 70, 192, 128), fit_scale(220, 70, 192, 128), src=RING + 3 * FRM_B, dst=HEAP, arena=0,
              frame=1, homo=(65536, 0, 2 << 16, 0, 65536, -1 << 16, 20, -30), heavy=True)
        b.add("realmap", "coarse full frame from camera ring slot 1, arena 1 (real letterbox)", 0, 0, 0, 1280, 720, 512, 512,
              src=RING + 1 * FRM_B, dst=HEAP, arena=1, frame=0, heavy=True)
    # ---------- consecutive jobs: same config, different frame content / base; model alternation
    base = (400, 200, 120, 150)
    b.begin_group()
    b.add("consec", "helmet frame 0", 1, *base, frame=0, prof=0)
    b.add("consec", "helmet same config frame 1 (cache must not survive)", 1, *base, frame=1, prof=0, flags=FLAG_NOCLEAR)
    b.add("consec", "helmet same config frame 2 (START with DONE still set)", 1, *base, frame=2, prof=1,
          flags=FLAG_BACK2BACK)
    b.add("consec", "ocr after helmet", 3, 400, 200, 120, 40, frame=2, prof=0, flags=FLAG_BACK2BACK)
    b.add("consec", "helmet after ocr", 1, 401, 200, 120, 150, frame=2, prof=3, flags=FLAG_BACK2BACK)
    b.add("consec", "plate after helmet", 2, 310, 480, 400, 128, fit_scale(400, 128, 192, 128),
          fit_scale(400, 128, 192, 128), frame=0, prof=0, heavy=True, flags=FLAG_BACK2BACK)
    b.add("consec", "ocr after plate", 3, 310, 480, 400, 128, frame=0, prof=2, flags=FLAG_BACK2BACK)
    b.end_group()
    for i in range(4 if full else 1):
        b.add("poll", "helmet with APB polling profile %d" % i, 1, 300 + i * 7, 100 + i, 90 + i * 13, 70 + i * 5,
              frame=1, prof=i * 2 + 1, flags=FLAG_POLL if i % 2 == 0 else FLAG_POLLFAST)
    for i in range(3 if full else 1):
        b.add("scribble", "registers changed after START (observation) %d" % i, 1, 500 + i, 300, 77 + i, 61, frame=0,
              prof=i, flags=FLAG_SCRIBBLE)
    # ---------- boundary-valid programmings next to the error ones (must NOT raise CFG_ERROR)
    b.add("edge_ok", "crop ends exactly at x=1280,y=720", 1, 1200, 640, 80, 80, kind="RUN", prof=0)
    b.add("edge_ok", "helmet content == 96x96 exactly (roi 96x96, scale 256)", 1, 10, 10, 96, 96, 256, 256, kind="RUN", prof=0)
    b.add("edge_ok", "same, crop shifted by one pixel", 1, 11, 10, 96, 96, 256, 256, kind="RUN", prof=0)
    b.add("edge_ok", "helmet content_w == DST_W with narrower roi", 1, 10, 10, 48, 96, 128, 256, kind="RUN", prof=1)
    b.add("edge_ok", "helmet content 1x1 (roi 1x1, scale 256)", 1, 700, 300, 1, 1, 256, 256, kind="RUN", prof=0)
    b.add("edge_ok", "helmet content 1x1 (roi 5x5, scale 1280)", 1, 700, 300, 5, 5, 1280, 1280, kind="RUN", prof=1)
    b.add("edge_ok", "helmet scale 65535 (content 1x1)", 1, 0, 0, 255, 255, 65535, 65535, kind="RUN", prof=0)
    b.add("edge_ok", "ocr content_h == 32 exactly", 3, 100, 100, 160, 32, 256, 256, kind="RUN", prof=0)
    b.add("edge_ok", "ocr roi 1x1 scale 256", 3, 0, 0, 1, 1, 256, 256, kind="RUN", prof=2)
    b.add("edge_ok", "plate content 192x128 exactly", 2, 0, 0, 192, 128, 256, 256, kind="RUN", prof=0, heavy=True)
    b.add("edge_ok", "coarse roi 2x1 scale 1 (content 512x256, extreme upscale)", 0, 3, 3, 2, 1, 1, 1, kind="RUN", prof=0,
          heavy=True)
    # ---------- CFG_ERROR cases (Spec: CFG_ERROR and no DDR write); one fault on top of a valid baseline
    errs = []
    for m in (0, 1, 2, 3):
        mw, mh, _ = MODEL_SHAPE[m]
        o = MODEL_SHAPE[(m + 1) & 3]
        errs += [
            ("shape W+1", m, dict(dw=mw + 1)), ("shape W-1", m, dict(dw=mw - 1)),
            ("shape H+1", m, dict(dh=mh + 1)), ("shape H-1", m, dict(dh=mh - 1)),
            ("shape zero", m, dict(dw=0, dh=0)),
            ("shape of another model", m, dict(dw=o[0], dh=o[1])), ("shape width 100 (not x32)", m, dict(dw=100)),
            ("shape 0xFFFF x 0xFFFF", m, dict(dw=0xFFFF, dh=0xFFFF)),
            ("src +1", m, dict(src=0x01000001)), ("src +16", m, dict(src=0x01000010)),
            ("src +31", m, dict(src=0x0100001F)), ("dst +1", m, dict(dst=0x10000001)),
            ("dst +4", m, dict(dst=0x10000004)), ("dst +16", m, dict(dst=0x10000010)),
            ("dst +31", m, dict(dst=0x1000001F)),
            ("crop_w=0", m, dict(cw=0)), ("crop_h=0", m, dict(ch=0)),
            ("crop_x+crop_w=1281", m, dict(cx=1200, cw=81)), ("crop_y+crop_h=721", m, dict(cy=640, ch=81)),
            ("crop_x=1280,w=1", m, dict(cx=1280, cw=1)), ("crop_y=720,h=1", m, dict(cy=720, ch=1)),
            ("crop_x+crop_w wraps 16 bit", m, dict(cx=0xFFFF, cw=2)), ("crop_w=65535", m, dict(cx=0, cw=65535)),
            ("crop_y+crop_h wraps 16 bit", m, dict(cy=0xFFFF, ch=2)), ("crop_h=65535", m, dict(cy=0, ch=65535)),
            ("crop_w=1281", m, dict(cx=0, cw=1281)), ("crop_h=721", m, dict(cy=0, ch=721)),
            ("scale_x=0", m, dict(sx=0)), ("scale_y=0", m, dict(sy=0)), ("scale both 0", m, dict(sx=0, sy=0)),
            ("content_w > DST_W (scale too small)", m, dict(cx=0, cy=0, cw=1280, ch=40, sx=100, sy=700)),
            ("content_h > DST_H (scale too small)", m, dict(cx=0, cy=0, cw=40, ch=720, sx=700, sy=100)),
            ("content_w = DST_W+1", m, dict(cx=0, cy=0, cw=mw + 1, ch=1, sx=256, sy=256)),
            ("content_h = DST_H+1", m, dict(cx=0, cy=0, cw=1, ch=mh + 1, sx=256, sy=256)),
            ("content zero (scale 65535 on 1-px roi)", m, dict(cx=5, cy=5, cw=1, ch=1, sx=65535, sy=65535)),
            ("content_h zero only", m, dict(cx=5, cy=5, cw=10, ch=1, sx=300, sy=65535)),
            ("content_w zero only", m, dict(cx=5, cy=5, cw=1, ch=10, sx=65535, sy=300)),
        ]
    for m in (0, 2, 3):                                    # W,H swapped is only wrong when W != H
        errs.append(("shape W,H swapped", m, dict(dw=MODEL_SHAPE[m][1], dh=MODEL_SHAPE[m][0])))
    for m in (4, 5, 6, 7):
        errs += [("model %d with helmet shape" % m, m, dict(dw=96, dh=96)),
                 ("model %d with coarse shape" % m, m, dict(dw=640, dh=384)),
                 ("model %d with OCR shape (a decoder that maps the unused codes to OCR must still reject)" % m, m,
                  dict(dw=160, dh=32)),
                 ("model %d with plate shape" % m, m, dict(dw=192, dh=128))]
    if not full:
        errs = errs[::11]
    BASE = (400, 200, 120, 150)
    for desc, m, ov in errs:
        mm = m & 3
        mw, mh, _ = MODEL_SHAPE[mm]
        bs = fit_scale(BASE[2], BASE[3], mw, mh)
        kw = dict(cx=BASE[0], cy=BASE[1], cw=BASE[2], ch=BASE[3], sx=bs, sy=bs)
        kw.update(dict((k, v) for k, v in ov.items() if k in kw))
        b.add("cfg_err", "%s (model %d)" % (desc, m), m, kw["cx"], kw["cy"], kw["cw"], kw["ch"], kw["sx"], kw["sy"],
              kind="CFG", prof=(m * 3 + len(b.cases)) % 4, dw=ov.get("dw"), dh=ov.get("dh"),
              src=ov.get("src"), dst=ov.get("dst"))
    # a good job must still work right after the error ones
    b.add("after_err", "helmet after a run of CFG_ERROR jobs", 1, 400, 200, 120, 150, frame=0, prof=0)
    b.add("after_err", "ocr after a run of CFG_ERROR jobs", 3, 400, 200, 120, 40, frame=0, prof=2)
    return b.cases


def quad_homography(rng):
    """Homography mapping the 192x128 output rectangle to a random convex quadrilateral in the
    192x128 intermediate (what the firmware computes from four corners), Q16.16, via an 8x8 solve."""
    from fractions import Fraction
    dst = [(0, 0), (191, 0), (191, 127), (0, 127)]
    jit = lambda v, lim: min(max(v + rng.randint(-24, 24), 0), lim)
    src = [(jit(10, 191), jit(8, 127)), (jit(180, 191), jit(14, 127)), (jit(184, 191), jit(118, 127)), (jit(6, 191), jit(120, 127))]
    a = []
    bvec = []
    for (x, y), (u, v) in zip(dst, src):
        a.append([Fraction(x), Fraction(y), Fraction(1), 0, 0, 0, Fraction(-u * x), Fraction(-u * y)])
        bvec.append(Fraction(u))
        a.append([0, 0, 0, Fraction(x), Fraction(y), Fraction(1), Fraction(-v * x), Fraction(-v * y)])
        bvec.append(Fraction(v))
    n = 8
    m = [[Fraction(v) for v in row] + [bvec[i]] for i, row in enumerate(a)]
    for col in range(n):
        piv = next(r for r in range(col, n) if m[r][col] != 0)
        m[col], m[piv] = m[piv], m[col]
        pv = m[col][col]
        m[col] = [v / pv for v in m[col]]
        for r in range(n):
            if r != col and m[r][col] != 0:
                f = m[r][col]
                m[r] = [rv - f * cv for rv, cv in zip(m[r], m[col])]
    sol = [m[i][n] for i in range(n)]
    return tuple(int(round(float(s) * 65536)) for s in sol)


# --------------------------------------------------------------------------- vector writer
def coverage_table(cases, stats):
    """Counts of the geometry classes the generated RUN/CFG cases exercise (printed into manifest.txt)."""
    cov = {}

    def hit(model, key):
        cov.setdefault(model, {})
        cov[model][key] = cov[model].get(key, 0) + 1
    for c in cases:
        cf = c.cfg
        m = MODEL_NAME.get(cf.model, "bad")
        hit(m, "cases " + c.kind)
        if c.kind != "RUN":
            continue
        dw, dh, _ = MODEL_SHAPE[cf.model]
        cwid, chei = content_size(cf.cw, cf.ch, cf.sx, cf.sy)
        left, top = (dw - cwid) >> 1, (dh - chei) >> 1
        if cf.cx == 0: hit(m, "roi touches left border")
        if cf.cy == 0: hit(m, "roi touches top border")
        if cf.cx + cf.cw == FW: hit(m, "roi touches right border")
        if cf.cy + cf.ch == FH: hit(m, "roi touches bottom border")
        if cf.cw < FW or cf.ch < FH: hit(m, "roi smaller than the frame")
        if cf.cw == FW and cf.ch == FH: hit(m, "roi = full frame")
        if cwid > cf.cw or chei > cf.ch: hit(m, "upscale (content larger than roi in x or y)")
        if cwid < cf.cw or chei < cf.ch: hit(m, "downscale (content smaller than roi in x or y)")
        if cwid > cf.cw and chei > cf.ch: hit(m, "upscale in both axes")
        if cwid < dw or chei < dh: hit(m, "letterbox pad around the content")
        if left > 0 and top > 0: hit(m, "pad on both axes")
        if (dw - cwid) % 2 or (dh - chei) % 2: hit(m, "odd letterbox leftover (floor split)")
        if cf.sx != cf.sy: hit(m, "anisotropic scale")
        if cf.sx != fit_scale(cf.cw, cf.ch, dw, dh) or cf.sy != fit_scale(cf.cw, cf.ch, dw, dh):
            hit(m, "scale differs from the firmware fit value")
        if cf.cw % 2 and cf.ch % 2: hit(m, "odd roi width and height")
        if cf.cw <= 2 or cf.ch <= 2: hit(m, "tiny roi (<=2 px in one axis)")
        if cf.cx % 16 in (1, 15): hit(m, "roi x start off a 16-pixel beat boundary by +-1")
        if cf.cx % 16 == 0 and cf.cx: hit(m, "roi x start on a beat boundary")
        if (cf.cx + cf.cw) % 16 in (0, 1, 15): hit(m, "roi x end on/next to a beat boundary")
        if cf.cx % 128 in (1, 127, 0) and cf.cx: hit(m, "roi x start on/next to a 128-pixel burst boundary")
        if (cf.cx + cf.cw) % 128 in (0, 1, 127): hit(m, "roi x end on/next to a 128-pixel burst boundary")
        if cf.arena: hit(m, "DST_ARENA B")
        if cf.src & 0x80000000: hit(m, "PRE_SRC with bit 31 set")
        if cf.dst & 0x80000000: hit(m, "PRE_DST with bit 31 set")
        st = stats.get(c.idx, {})
        if cf.model == 0:
            hit(m, "exact RNE ties (down)") if st.get("ties_down", 0) else None
            hit(m, "exact RNE ties (up)") if st.get("ties_up", 0) else None
            hit(m, "inside-content pad pixels (upscaled edge)") if st.get("inpad", 0) else None
        if cf.model == 2:
            hit(m, "den==0 pixels") if st.get("den0", 0) else None
            hit(m, "out-of-range (pad) pixels") if st.get("oor", 0) else None
            hit(m, "all pixels in range") if st.get("oor", 1) == 0 and st.get("den0", 1) == 0 else None
            if cf.homo == IDENT: hit(m, "identity homography")
            if any(h >= (1 << 30) or h < -(1 << 30) for h in cf.homo): hit(m, "coefficient magnitude >= 2^30")
    # CFG reasons
    reasons = {}
    for c in cases:
        if c.kind == "CFG":
            r = cfg_error(c.cfg)
            reasons[r] = reasons.get(r, 0) + 1
    return cov, reasons


def gen(outdir, level, seed, xcheck=3):
    pkg = os.path.realpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
    real_out = os.path.realpath(outdir)
    if real_out.startswith(pkg + os.sep) or real_out == pkg:
        print("GEN: refusing to write inside the package: %s" % real_out)
        return 2
    os.makedirs(outdir, exist_ok=True)
    cases = build_cases(level, seed)
    frames = {}
    rows_cache = {}
    used = sorted(set(c.frame for c in cases))
    for fid in used:
        frames[fid] = make_frame(fid)
        with open(os.path.join(outdir, "frame_%d.hex" % fid), "w") as f:
            f.write(beats_hex(frames[fid].astype("<u2").tobytes()))
    orc = None
    lines = []
    lst = []
    stats = {}
    tot_beats = 0
    xc_done = xc_bad = oc_done = 0
    n_run = 0
    for c in cases:
        cf = c.cfg
        nt = nscr = 0
        extra = ""
        if c.kind == "RUN":
            n_run += 1
            st = {}
            tens, scr = ref_numpy(cf, frames[c.frame], st)
            stats[c.idx] = st
            tb = np.ascontiguousarray(tens).reshape(-1).tobytes()
            nt = len(tb) // 32
            with open(os.path.join(outdir, "exp_%d.hex" % c.idx), "w") as f:
                f.write(beats_hex(tb))
            if scr is not None:
                nscr = scr.shape[0]
                with open(os.path.join(outdir, "scr_%d.hex" % c.idx), "w") as f:
                    f.write(beats_hex(scr.tobytes()))
            tot_beats += nt + nscr
            extra = " stats=" + ",".join("%s:%d" % (k, st[k]) for k in sorted(st)) if st else ""
            # second implementation: the literal scalar transcription must agree on every Nth case, on every
            # plate case and on every coarse case whose content area is small enough for pure Python
            cwid, chei = content_size(cf.cw, cf.ch, cf.sx, cf.sy)
            small = cwid * chei <= (20000 if cf.model == 0 else 10 ** 9)
            if xcheck > 0 and small and (cf.model == 2 or n_run % xcheck == 0 or cf.model == 0):
                if c.frame not in rows_cache:
                    rows_cache[c.frame] = frames[c.frame].tolist()
                t_sc, s_sc = ref_scalar(cf, rows_cache[c.frame])
                xc_done += 1
                if t_sc != tb or (s_sc is not None and b"".join(s_sc) != scr.tobytes()):
                    xc_bad += 1
                    print("GEN: numpy/scalar MISMATCH in case %d (%s)" % (c.idx, c.desc))
                if xc_done % 17 == 0:
                    if orc is None:
                        orc = _load_oracle()
                    if cwid * chei <= 6000 or cf.model != 0:
                        oc_done += 1
                        if oracle_tensor(orc, cf, rows_cache[c.frame]) != tb:
                            xc_bad += 1
                            print("GEN: oracle MISMATCH in case %d (%s)" % (c.idx, c.desc))
        hw = [h & 0xFFFFFFFF for h in cf.homo]
        lines.append(" ".join("%x" % v for v in (
            c.idx, 0 if c.kind == "RUN" else 1, cf.model, cf.arena, c.frame, c.prof, c.flags, cf.src, cf.dst,
            cf.w_shape(), cf.w_crop0(), cf.w_crop1(), cf.w_scale(), *hw, nt, nscr, c.grp)))
        cs = content_size(cf.cw, cf.ch, cf.sx, cf.sy) if cf.cw and cf.ch and cf.sx and cf.sy else (0, 0)
        lst.append("%4d %-6s %-7s %-14s m=%d a=%d fr=%d pf=%d fl=%d grp=%d src=%08x dst=%08x shape=%dx%d crop=(%d,%d,%d,%d) scale=(%d,%d) "
                   "content=%dx%d homo=%s%s | %s" % (
                       c.idx, c.kind, MODEL_NAME.get(cf.model, "bad%d" % cf.model), c.sec, cf.model, cf.arena, c.frame,
                       c.prof, c.flags, c.grp, cf.src, cf.dst, cf.dw, cf.dh, cf.cx, cf.cy, cf.cw, cf.ch, cf.sx, cf.sy,
                       cs[0], cs[1], ",".join(str(h) for h in cf.homo), extra, c.desc))
    with open(os.path.join(outdir, "cases.txt"), "w") as f:
        f.write("%d\n" % len(cases))
        f.write("\n".join(lines) + "\n")
    with open(os.path.join(outdir, "cases.lst"), "w") as f:
        f.write("\n".join(lst) + "\n")
    secs = {}
    for c in cases:
        secs[c.sec] = secs.get(c.sec, 0) + 1
    cov, reasons = coverage_table(cases, stats)
    with open(os.path.join(outdir, "manifest.txt"), "w") as f:
        f.write("level=%s seed=%d cases=%d frames=%s expected_beats=%d\n" % (level, seed, len(cases), used, tot_beats))
        f.write("cross-check: %d cases re-computed with the scalar model, %d of them also with the existing oracle, "
                "mismatches=%d\n" % (xc_done, oc_done, xc_bad))
        for k in sorted(secs):
            f.write("section %-18s %d\n" % (k, secs[k]))
        for m in sorted(cov):
            for k in sorted(cov[m]):
                f.write("coverage %-7s %-58s %d\n" % (m, k, cov[m][k]))
        for k in sorted(reasons):
            f.write("cfg_error reason %-20s %d\n" % (k, reasons[k]))
        h = hashlib.sha256(open(os.path.join(outdir, "cases.txt"), "rb").read()).hexdigest()
        f.write("cases.txt sha256 %s\n" % h)
    print("PP_GEN: cases=%d frames=%s expected_beats=%d xcheck=%d oracle=%d xcheck_mismatches=%d out=%s" % (
        len(cases), used, tot_beats, xc_done, oc_done, xc_bad, outdir))
    return 0 if xc_bad == 0 else 1


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd")
    s = sub.add_parser("selftest")
    s.add_argument("--deep", action="store_true")
    g = sub.add_parser("gen")
    g.add_argument("outdir")
    g.add_argument("--level", default="full", choices=["full", "quick"])
    g.add_argument("--seed", type=int, default=20261111)
    g.add_argument("--xcheck", type=int, default=3, help="re-compute every Nth RUN case with the scalar model (0 = off)")
    sh = sub.add_parser("show")
    sh.add_argument("outdir")
    sh.add_argument("idx", type=int)
    a = ap.parse_args()
    if a.cmd == "selftest":
        return selftest(a.deep)
    if a.cmd == "gen":
        return gen(a.outdir, a.level, a.seed, a.xcheck)
    if a.cmd == "show":
        for ln in open(os.path.join(a.outdir, "cases.lst")):
            if ln.split()[0] == str(a.idx):
                print(ln.rstrip())
        return 0
    ap.print_help()
    return 2


if __name__ == "__main__":
    sys.exit(main())
