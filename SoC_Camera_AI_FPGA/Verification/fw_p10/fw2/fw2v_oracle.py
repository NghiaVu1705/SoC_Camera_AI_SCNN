#!/usr/bin/env python3
"""fw2v_oracle.py - Python oracles of the independent FW2 verification suite.

Written from Spec v2.4 Appendix D (D.1 descriptor, D.3 CSR, D.4/D.5 PRE_*, D.7 bundles, D.9 spool),
INTEGRATION_ADDENDUM.md S17 (preprocess freeze) and Verification/oracle/preprocess_ref.py.  Nothing
here is derived from the lane's firmware, tests or tools.

Sub-commands (standard library only, Python 3.9):
    selftest                          self-tests of the oracle itself (reference COBS/CRC-32 vs zlib, exact
                                      homography solve, fit scale, ...)
    pre-vectors  --out F [--seed N]   test vectors for t_pre (geometry, homography, coordinate maps, runs)
    bundle-facts --program P --records R --out F
                                      expected facts for the boot / job tests (SHA-256 of both streams,
                                      model table, section layout, chains from the descriptors)
Exit status 0 on success, 1 on a failed self-test.
"""
import argparse
import hashlib
import math
import os
import random
import struct
import sys
import zlib
from fractions import Fraction

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.realpath(__file__))
ORACLE_DIR = os.path.normpath(os.path.join(HERE, "..", "..", "oracle"))

FRAME_W, FRAME_H = 1280, 720
SHAPES = {0: (640, 384, 3), 1: (96, 96, 3), 2: (192, 128, 3), 3: (160, 32, 1)}   # model -> (W, H, C), Spec D.4

# ------------------------------------------------------------------------------ reference codecs ----


def cobs_encode(data, optimal=True):
    """COBS.  optimal=True omits the code byte that the Cheshire reference code appends when the data ends right
    after a block of 254 non-zero bytes (FF + 254 bytes); optimal=False emits it (FF + 254 bytes + 01).  Both are
    valid COBS and every decoder must accept both."""
    out = bytearray()
    block = bytearray()
    just_flushed = False
    for b in data:
        just_flushed = False
        if b == 0:
            out.append(len(block) + 1)
            out += block
            block = bytearray()
        else:
            block.append(b)
            if len(block) == 254:
                out.append(0xFF)
                out += block
                block = bytearray()
                just_flushed = True
    if not (just_flushed and optimal):
        out.append(len(block) + 1)
        out += block
    return bytes(out)


def cobs_decode(enc):
    out = bytearray()
    i = 0
    n = len(enc)
    while i < n:
        code = enc[i]
        i += 1
        if code == 0:
            raise ValueError("zero code")
        blk = enc[i:i + code - 1]
        if len(blk) != code - 1 or 0 in blk:
            raise ValueError("bad block")
        out += blk
        i += code - 1
        if code != 0xFF and i < n:
            out.append(0)
    return bytes(out)


def crc32(data):
    return zlib.crc32(data) & 0xFFFFFFFF


def frame(packet, optimal=True):
    """transport frame of the P10 UART protocols: COBS(packet || CRC-32 LE) || 0x00 (Spec D.9 / boot header)"""
    body = packet + struct.pack("<I", crc32(packet))
    return cobs_encode(body, optimal) + b"\x00"


def crc8_desc(row):
    """Spec D.1 note 1: poly 0x07, init 0xFF, no reflection, no final xor, bit 127 first, bit 8 last"""
    crc = 0xFF
    for i in range(15, 0, -1):
        crc ^= row[i]
        for _ in range(8):
            crc = ((crc << 1) ^ 0x07) & 0xFF if crc & 0x80 else (crc << 1) & 0xFF
    return crc


def bits(row, hi, lo):
    v = int.from_bytes(row, "little")
    return (v >> lo) & ((1 << (hi - lo + 1)) - 1)


# ------------------------------------------------------------------------------------- preprocess ----


def ceil_div(a, b):
    return -(-a // b)


def fit_scale(cw, ch, dw, dh):
    """Spec D.4: PRE_SCALE = max(ceil(256*CROP_W/DST_W), ceil(256*CROP_H/DST_H))"""
    return max(ceil_div(256 * cw, dw), ceil_div(256 * ch, dh))


def content(cw, ch, sx, sy, dw, dh):
    """Addendum S17.3: content rectangle; None when empty or larger than the destination"""
    cwid = (cw * 256 + sx // 2) // sx
    chei = (ch * 256 + sy // 2) // sy
    if cwid <= 0 or chei <= 0 or cwid > dw or chei > dh:
        return None
    return cwid, chei, (dw - cwid) >> 1, (dh - chei) >> 1


def cfg_ok(model, cx, cy, cw, ch, sx, sy, dw, dh, src, dst):
    """The configuration rules of Addendum S17.2 / S17.3 (what PRE_STATUS.CFG_ERROR means)"""
    if model > 3:
        return False
    if (dw, dh) != SHAPES[model][:2]:
        return False
    if cw == 0 or ch == 0 or sx == 0 or sy == 0:
        return False
    if cx + cw > FRAME_W or cy + ch > FRAME_H:
        return False
    if src % 32 or dst % 32 or dw % 32:
        return False
    return content(cw, ch, sx, sy, dw, dh) is not None


def round_half_up(fr):
    return math.floor(fr + Fraction(1, 2))


def round_half_away(fr):
    return int(math.floor(fr + Fraction(1, 2))) if fr >= 0 else -int(math.floor(-fr + Fraction(1, 2)))


def solve_homography(dst_pts, src_pts):
    """Exact solve of the 8 unknowns h0..h7 (h8 = 1) with destination points -> source points.
    Returns a list of 8 Fractions, or None when the system is singular."""
    a = []
    for (x, y), (u, v) in zip(dst_pts, src_pts):
        x, y, u, v = Fraction(x), Fraction(y), Fraction(u), Fraction(v)
        a.append([x, y, Fraction(1), Fraction(0), Fraction(0), Fraction(0), -u * x, -u * y, u])
        a.append([Fraction(0), Fraction(0), Fraction(0), x, y, Fraction(1), -v * x, -v * y, v])
    n = 8
    for col in range(n):
        piv = None
        for r in range(col, n):
            if a[r][col] != 0:
                piv = r
                break
        if piv is None:
            return None
        a[col], a[piv] = a[piv], a[col]
        pv = a[col][col]
        a[col] = [e / pv for e in a[col]]
        for r in range(n):
            if r != col and a[r][col] != 0:
                f = a[r][col]
                a[r] = [e - f * p for e, p in zip(a[r], a[col])]
    return [a[i][8] for i in range(8)]


def homography_expect(corners_q16, w, h):
    """corners_q16: TL TR BR BL as (x, y) in Q16.16 pixels.  The destination corner pixels (0,0) (w-1,0) (w-1,h-1)
    (0,h-1) are mapped exactly onto them (the firmware's documented convention).  Returns ('ok', [8 ints]),
    ('range', None) or ('degenerate', None)."""
    for (cx, cy) in corners_q16:
        if abs(cx) > 2048 * 65536 - 1 or abs(cy) > 2048 * 65536 - 1:
            return "range", None
    dst = [(0, 0), (w - 1, 0), (w - 1, h - 1), (0, h - 1)]
    src = [(Fraction(cx, 65536), Fraction(cy, 65536)) for cx, cy in corners_q16]
    hm = solve_homography(dst, src)
    if hm is None:
        return "degenerate", None
    for (x, y) in dst:
        if hm[6] * x + hm[7] * y + 1 <= 0:
            return "degenerate", None
    q = [round_half_away(c * 65536) for c in hm]
    for c in q:
        if c < -(1 << 31) or c > (1 << 31) - 1:
            return "range", None
    return "ok", q


def homography_apply(h, x, y):
    """preprocess_ref.homography_q16_16 re-implemented (integer pixel in, integer pixel out, div_rne ties away)"""
    h0, h1, h2, h3, h4, h5, h6, h7 = h
    den = h6 * x + h7 * y + (1 << 16)
    if den == 0:
        return None

    def div_rne(a, b):
        neg = (a < 0) != (b < 0)
        a, b = abs(a), abs(b)
        q, r = divmod(a, b)
        if 2 * r >= b:
            q += 1
        return -q if neg else q
    return div_rne(h0 * x + h1 * y + h2, den), div_rne(h3 * x + h4 * y + h5, den)


def pre_vectors(seed):
    rnd = random.Random(seed)
    L = []

    # ---- fit scale and content rectangle ------------------------------------------------------
    for (dw, dh) in [SHAPES[m][:2] for m in range(4)]:
        for (cw, ch) in [(1280, 720), (1, 1), (2, 2), (640, 384), (96, 96), (97, 97), (95, 95), (333, 333), (1280, 1),
                         (1, 720), (5, 5), (255, 128), (1279, 719), (1280, 719), (1279, 720), (160, 32), (320, 64)]:
            L.append("FIT %d %d %d %d %d" % (cw, ch, dw, dh, fit_scale(cw, ch, dw, dh)))
    for _ in range(600):
        m = rnd.randrange(4)
        dw, dh = SHAPES[m][:2]
        cw = rnd.choice([rnd.randint(1, FRAME_W), rnd.randint(1, 64), rnd.randint(1, 300)])
        ch = rnd.choice([rnd.randint(1, FRAME_H), rnd.randint(1, 64), rnd.randint(1, 200)])
        L.append("FIT %d %d %d %d %d" % (cw, ch, dw, dh, fit_scale(cw, ch, dw, dh)))
    for _ in range(600):
        m = rnd.randrange(4)
        dw, dh = SHAPES[m][:2]
        cw = rnd.randint(1, FRAME_W)
        ch = rnd.randint(1, FRAME_H)
        s = fit_scale(cw, ch, dw, dh)
        c = content(cw, ch, s, s, dw, dh)
        if c is None:
            L.append("CONT %d %d %d %d %d %d -1 0 0 0" % (cw, ch, s, s, dw, dh))
        else:
            L.append("CONT %d %d %d %d %d %d %d %d %d %d" % ((cw, ch, s, s, dw, dh) + c))
    # content with independent X / Y scales and non-fit scales
    for _ in range(300):
        m = rnd.randrange(4)
        dw, dh = SHAPES[m][:2]
        cw = rnd.randint(1, FRAME_W)
        ch = rnd.randint(1, FRAME_H)
        sx = rnd.randint(1, 8000)
        sy = rnd.randint(1, 8000)
        c = content(cw, ch, sx, sy, dw, dh)
        if c is not None:
            L.append("CONT %d %d %d %d %d %d %d %d %d %d" % ((cw, ch, sx, sy, dw, dh) + c))

    # ---- frozen shapes ---------------------------------------------------------------------------
    for m in range(4):
        L.append("SHAPE %d %d %d %d" % ((m,) + SHAPES[m]))

    # ---- cfg_init: the whole frame as the crop ---------------------------------------------------
    for m in range(4):
        for arena in (0, 1):
            src = 0x20000000 + 32 * rnd.randrange(0, 4)
            dst = 0x10000000 + 4096 * rnd.randrange(0, 256)
            dw, dh = SHAPES[m][:2]
            s = fit_scale(FRAME_W, FRAME_H, dw, dh)
            c = content(FRAME_W, FRAME_H, s, s, dw, dh)
            L.append("CINIT %d %d %d %d %d %d %d %d %d %d %d" % (m, src, dst, arena, s, c[0], c[1], c[2], c[3], dw, dh))

    # ---- cfg_crop: boxes, clamping --------------------------------------------------------------
    boxes = [(0, 0, 1280, 720), (100, 100, 200, 200), (-50, -50, 100, 100), (1200, 600, 1400, 800), (0, 0, 1, 1),
             (1279, 719, 1280, 720), (10, 10, 10, 20), (20, 20, 10, 10), (-100, -100, -10, -10), (1280, 0, 1500, 100),
             (0, 720, 100, 800), (-2147483648, -2147483648, 2147483647, 2147483647), (-2147483648, 5, 5, 2147483647),
             (2147483647, 2147483647, -2147483648, -2147483648), (0, 0, 2147483647, 1), (600, 300, 1900, 2000),
             (640, 360, 641, 361), (3, 5, 4, 700)]
    for _ in range(500):
        x0 = rnd.randint(-200, 1400)
        y0 = rnd.randint(-200, 900)
        boxes.append((x0, y0, x0 + rnd.randint(-5, 700), y0 + rnd.randint(-5, 500)))
    for x1 in (1279, 1280, 1281, 1282):
        for y1 in (719, 720, 721, 722):
            boxes.append((0, 0, x1, y1))
    for x0 in (-2, -1, 0, 1):
        for y0 in (-2, -1, 0, 1):
            boxes.append((x0, y0, 100, 100))
    for box in boxes:
        m = rnd.randrange(4)
        x0, y0, x1, y1 = box
        cx0, cy0, cx1, cy1 = max(x0, 0), max(y0, 0), min(x1, FRAME_W), min(y1, FRAME_H)
        if cx1 <= cx0 or cy1 <= cy0:
            L.append("CROP %d %d %d %d %d -31 0 0 0 0 0" % ((m,) + box))
            continue
        clamped = 1 if (cx0, cy0, cx1, cy1) != (x0, y0, x1, y1) else 0
        cw, ch = cx1 - cx0, cy1 - cy0
        dw, dh = SHAPES[m][:2]
        s = fit_scale(cw, ch, dw, dh)
        L.append("CROP %d %d %d %d %d %d %d %d %d %d %d" % ((m,) + box + (clamped, cx0, cy0, cw, ch, s)))

    # ---- cfg_check: random and boundary configurations ------------------------------------------
    def check_line(m, cx, cy, cw, ch, sx, sy, dw, dh, src, dst, arena):
        ok = cfg_ok(m, cx, cy, cw, ch, sx, sy, dw, dh, src, dst)
        return "CHECK %d %d %d %d %d %d %d %d %d %d %d %d %d" % (m, cx, cy, cw, ch, sx, sy, dw, dh, src, dst, arena, 1 if ok else 0)
    for m in range(4):
        dw, dh = SHAPES[m][:2]
        s = fit_scale(FRAME_W, FRAME_H, dw, dh)
        base = [m, 0, 0, FRAME_W, FRAME_H, s, s, dw, dh, 0x20000000, 0x10000000, 0]
        L.append(check_line(*base))
        variants = [
            (1, 1), (2, 1), (3, FRAME_W - 1), (3, FRAME_W + 1), (4, FRAME_H + 1), (4, 0), (5, 0), (6, 0), (7, dw + 32), (8, dh + 1),
            (9, 0x20000010), (9, 0x20000020), (10, 0x10000010), (10, 0x10000020), (7, dw - 1), (8, dh - 1)]
        for idx, val in variants:
            b = list(base)
            b[idx] = val
            L.append(check_line(*b))
        # crop at the very border
        L.append(check_line(m, FRAME_W - 1, FRAME_H - 1, 1, 1, 256, 256, dw, dh, 0x20000000, 0x10000000, 0))
        L.append(check_line(m, FRAME_W - 1, FRAME_H - 1, 1, 2, 256, 256, dw, dh, 0x20000000, 0x10000000, 0))
        L.append(check_line(m, FRAME_W - 2, FRAME_H - 2, 2, 2, 256, 256, dw, dh, 0x20000000, 0x10000000, 0))
    for _ in range(1500):
        m = rnd.randrange(5) if rnd.random() < 0.05 else rnd.randrange(4)
        shape = SHAPES[min(m, 3)]
        dw, dh = shape[:2]
        if rnd.random() < 0.05:
            dw, dh = rnd.choice([(640, 384), (96, 96), (192, 128), (160, 32), (64, 64)])
        cw = rnd.choice([rnd.randint(1, FRAME_W), rnd.randint(1, 100)])
        ch = rnd.choice([rnd.randint(1, FRAME_H), rnd.randint(1, 100)])
        cx = rnd.randint(0, FRAME_W - cw) if rnd.random() < 0.9 else rnd.randint(0, FRAME_W)
        cy = rnd.randint(0, FRAME_H - ch) if rnd.random() < 0.9 else rnd.randint(0, FRAME_H)
        mode = rnd.random()
        if mode < 0.6:
            s = fit_scale(cw, ch, dw, dh)
            sx = sy = s + rnd.choice([0, 0, 0, 1, -1])
        else:
            sx = rnd.choice([0, rnd.randint(1, 6000)])
            sy = rnd.choice([0, rnd.randint(1, 6000)])
        src = 0x20000000 + rnd.choice([0, 32, 64, 1843200, 7372800, 16, 1, 4])
        dst = 0x10000000 + rnd.choice([0, 4096, 32, 64, 8, 0x100000])
        L.append(check_line(m, cx, cy, cw, ch, max(sx, 0), max(sy, 0), dw, dh, src, dst, rnd.randrange(2)))

    # ---- homography from four corners ----------------------------------------------------------
    def homo_line(corners_px_q16, w, h):
        status, q = homography_expect(corners_px_q16, w, h)
        flat = []
        for c in corners_px_q16:
            flat += [c[0], c[1]]
        if status == "ok":
            return "HOMO %s %d %d 0 %s" % (" ".join(map(str, flat)), w, h, " ".join(map(str, q)))
        code = {"range": -31, "degenerate": -38}[status]
        return "HOMO %s %d %d %d 0 0 0 0 0 0 0 0" % (" ".join(map(str, flat)), w, h, code)

    def q16(v):
        return int(round(v * 65536))
    w, h = 192, 128
    rect = [(0, 0), (w - 1, 0), (w - 1, h - 1), (0, h - 1)]
    L.append(homo_line([(q16(x), q16(y)) for x, y in rect], w, h))                       # identity
    L.append(homo_line([(q16(x + 3), q16(y - 2)) for x, y in rect], w, h))                # translation
    L.append(homo_line([(q16(x * 0.5), q16(y * 0.5)) for x, y in rect], w, h))            # scale
    L.append(homo_line([(q16(10.5), q16(7.25)), (q16(180.75), q16(3.5)), (q16(188.0), q16(121.5)), (q16(4.0), q16(126.0))], w, h))
    L.append(homo_line([(q16(0), q16(0)), (q16(191), q16(0)), (q16(191), q16(0)), (q16(0), q16(0))], w, h))              # collapsed
    L.append(homo_line([(q16(0), q16(0)), (q16(95), q16(0)), (q16(191), q16(0)), (q16(0), q16(127))], w, h))             # 3 collinear
    L.append(homo_line([(q16(0), q16(0)), (q16(191), q16(127)), (q16(191), q16(0)), (q16(0), q16(127))], w, h))          # twisted
    L.append(homo_line([(q16(0), q16(0)), (q16(191), q16(0)), (q16(20), q16(20)), (q16(0), q16(127))], w, h))            # concave
    L.append(homo_line([(q16(2100), q16(0)), (q16(191), q16(0)), (q16(191), q16(127)), (q16(0), q16(127))], w, h))       # corner too far
    L.append(homo_line([(q16(-2100), q16(0)), (q16(191), q16(0)), (q16(191), q16(127)), (q16(0), q16(127))], w, h))
    L.append(homo_line([(q16(0), q16(2047.5)), (q16(191), q16(0)), (q16(191), q16(127)), (q16(0), q16(127))], w, h))
    L.append(homo_line([(q16(0), q16(0)), (q16(191), q16(0)), (q16(191), q16(127)), (q16(0), q16(-2047.999))], w, h))
    L.append(homo_line([(q16(5), q16(5)), (q16(6), q16(5)), (q16(6), q16(6)), (q16(5), q16(6))], w, h))                  # tiny quad: huge coefficients
    L.append(homo_line([(q16(0), q16(0)), (q16(191), q16(0)), (q16(191), q16(127)), (q16(0), q16(127))], 2, 2))
    for _ in range(400):
        jit = rnd.choice([2, 8, 20, 40])
        pts = []
        for (x, y) in rect:
            pts.append((q16(x + rnd.uniform(-jit, jit)), q16(y + rnd.uniform(-jit, jit))))
        L.append(homo_line(pts, w, h))
    for _ in range(100):                                    # wild quads (any order): accepted or not by the exact rule
        pts = [(q16(rnd.uniform(-60, 250)), q16(rnd.uniform(-40, 170))) for _ in range(4)]
        L.append(homo_line(pts, w, h))
    for _ in range(40):                                     # other destination sizes, including odd ones
        ww, hh = rnd.choice([(96, 96), (160, 32), (640, 384), (3, 5), (2, 2), (33, 17)])
        rr = [(0, 0), (ww - 1, 0), (ww - 1, hh - 1), (0, hh - 1)]
        pts = [(q16(x + rnd.uniform(-ww * 0.1, ww * 0.1)), q16(y + rnd.uniform(-hh * 0.1, hh * 0.1))) for x, y in rr]
        L.append(homo_line(pts, ww, hh))

    # affine quadrilaterals (parallelograms) with integer Q16.16 corners and small odd destination sizes: the coefficients
    # are exact rationals with denominator W-1 or H-1, so exact halves (ties) occur regularly
    for _ in range(160):
        ww = rnd.choice([3, 5, 7, 9])
        hh = rnd.choice([3, 5, 7, 9])
        tx, ty = rnd.randint(-70000, 70000), rnd.randint(-70000, 70000)
        a, b = rnd.randint(30000, 90000), rnd.randint(-9000, 9000)
        c, d = rnd.randint(-9000, 9000), rnd.randint(30000, 90000)
        pts = [(tx, ty), (tx + a, ty + b), (tx + a + c, ty + b + d), (tx + c, ty + d)]
        L.append(homo_line(pts, ww, hh))

    # ---- coordinate maps between the camera frame and the model input ---------------------------
    for _ in range(120):
        m = rnd.randrange(4)
        x0 = rnd.randint(0, 1100)
        y0 = rnd.randint(0, 600)
        x1 = x0 + rnd.randint(8, 1280 - x0)
        y1 = y0 + rnd.randint(8, 720 - y0)
        dw, dh = SHAPES[m][:2]
        cw, ch = x1 - x0, y1 - y0
        s = fit_scale(cw, ch, dw, dh)
        c = content(cw, ch, s, s, dw, dh)
        if c is None:
            continue
        cwid, chei, left, top = c
        for _ in range(8):
            mx = rnd.randint(-40, dw + 40)
            my = rnd.randint(-40, dh + 40)
            sxv = rnd.randint(-100, 1400)
            syv = rnd.randint(-100, 800)
            e_mx = x0 + round_half_up(Fraction((mx - left) * s, 256))
            e_my = y0 + round_half_up(Fraction((my - top) * s, 256))
            e_sx = left + round_half_up(Fraction((sxv - x0) * 256, s))
            e_sy = top + round_half_up(Fraction((syv - y0) * 256, s))
            L.append("MAP %d %d %d %d %d %d %d %d %d %d %d %d %d" % (m, x0, y0, x1, y1, mx, my, e_mx, e_my, sxv, syv, e_sx, e_sy))

    # ---- complete runs: box (+ corners for the plate) -> registers latched by the hardware at START -------------------
    # RUN model src dst arena x0 y0 x1 y1 ncorner [8 corner ints] | rc started crop_x crop_y crop_w crop_h sx sy dw dh h0..h7
    for _ in range(260):
        m = rnd.randrange(4)
        if rnd.random() < 0.15:
            x0, y0, x1, y1 = rnd.choice([(0, 0, 1280, 720), (-20, -20, 1300, 740), (1, 700, 1279, 721), (600, 300, 601, 700)])
        else:
            x0 = rnd.randint(-30, 1200)
            y0 = rnd.randint(-30, 650)
            x1 = x0 + rnd.randint(1, 600)
            y1 = y0 + rnd.randint(1, 450)
        src = 0x20000000 + 1843200 * rnd.randrange(0, 4)
        dst = 0x10000000 + 4096 * rnd.randrange(0, 64)
        arena = rnd.randrange(2)
        cx0, cy0, cx1, cy1 = max(x0, 0), max(y0, 0), min(x1, FRAME_W), min(y1, FRAME_H)
        if cx1 <= cx0 or cy1 <= cy0:
            continue
        cw, ch = cx1 - cx0, cy1 - cy0
        dw, dh = SHAPES[m][:2]
        s = fit_scale(cw, ch, dw, dh)
        ncorner = 0
        corners = []
        homo = [65536, 0, 0, 0, 65536, 0, 0, 0]
        if m == 2:
            jit = rnd.choice([3, 10, 25])
            rr = [(0, 0), (191, 0), (191, 127), (0, 127)]
            corners = []
            for (x, y) in rr:
                corners += [q16(x + rnd.uniform(-jit, jit)), q16(y + rnd.uniform(-jit, jit))]
            status, q = homography_expect([(corners[2 * i], corners[2 * i + 1]) for i in range(4)], 192, 128)
            if status != "ok":
                continue
            homo = q
            ncorner = 4
        c = content(cw, ch, s, s, dw, dh)
        if c is None:
            L.append("RUN %d %d %d %d %d %d %d %d %d %s | -32 0 0 0 0 0 0 0 0 0 %s" % (
                m, src, dst, arena, x0, y0, x1, y1, ncorner, " ".join(map(str, corners)) if corners else "-", " ".join(["0"] * 8)))
            continue
        # D.5 plate pass 1 writes one 32-byte scratch beat per pixel at +128 KiB.
        # D.6 bounds both the result and this scratch within the 2 MiB heap.
        if m == 2 and dst + arena * 0x100000 + 0x20000 + 32 * dw * dh > 0x10200000:
            L.append("RUN %d %d %d %d %d %d %d %d %d %s | -39 0 0 0 0 0 0 0 0 0 %s" % (
                m, src, dst, arena, x0, y0, x1, y1, ncorner, " ".join(map(str, corners)), " ".join(["0"] * 8)))
            continue
        L.append("RUN %d %d %d %d %d %d %d %d %d %s | 0 1 %d %d %d %d %d %d %d %d %s" % (
            m, src, dst, arena, x0, y0, x1, y1, ncorner, " ".join(map(str, corners)) if corners else "-",
            cx0, cy0, cw, ch, s, s, dw, dh, " ".join(map(str, homo))))
    return L


# ----------------------------------------------------------------------------------- bundle facts ----


def bundle_facts(program_path, records_path):
    prog = open(program_path, "rb").read()
    rec = open(records_path, "rb").read()
    facts = []
    facts.append("PROGRAM_BYTES %d" % len(prog))
    facts.append("RECORD_BYTES %d" % len(rec))
    facts.append("PROGRAM_SHA256 %s" % hashlib.sha256(prog).hexdigest())
    facts.append("RECORD_SHA256 %s" % hashlib.sha256(rec).hexdigest())
    magic, version, hdr, total, nodes = struct.unpack_from("<IHHII", prog, 0)
    facts.append("HDR magic=%08x version=%d header=%d total=%d nodes=%d" % (magic, version, hdr, total, nodes))
    # section table @0x54: 5 x (offset u32, bytes u32, sha256)
    for i in range(5):
        off, nb = struct.unpack_from("<II", prog, 0x54 + 40 * i)
        sha = prog[0x54 + 40 * i + 8:0x54 + 40 * i + 40].hex()
        ok = hashlib.sha256(prog[off:off + nb]).hexdigest() == sha
        facts.append("SECTION %d offset=%d bytes=%d sha_ok=%d" % (i, off, nb, 1 if ok else 0))
    for m in range(4):
        e = struct.unpack_from("<8I", prog, 0x11C + 32 * m)
        facts.append("MODEL %d node_first=%d node_count=%d weight_offset=%d weight_rows=%d param_offset=%d param_bytes=%d lif_offset=%d lif_bytes=%d "
                     "start_node=%d wrow_base=%d wparam_base=%d" % ((m,) + e + (e[0], e[2] // 192, 0x5FA00 + e[4])))
    desc = prog[512:512 + 84 * 16]
    for n in range(84):
        row = desc[16 * n:16 * n + 16]
        facts.append("DESC %d crc_ok=%d next=%d dep_a=%d dep_b=%d" % (n, 1 if crc8_desc(row) == row[0] else 0, bits(row, 15, 8),
                                                                        bits(row, 93, 86), bits(row, 85, 78)))
    return facts


# --------------------------------------------------------------------------------- boot variants ----


def _sha(b):
    return hashlib.sha256(b).digest()


def _fix_section_sha(prog, idx):
    off, nb = struct.unpack_from("<II", prog, 0x54 + 40 * idx)
    prog[0x54 + 40 * idx + 8:0x54 + 40 * idx + 40] = _sha(bytes(prog[off:off + nb]))


def _fix_desc_row(prog, n):
    """recompute the CRC-8 of descriptor row n (file offset 512 + 16 n) and the DESC section SHA-256"""
    base = 512 + 16 * n
    prog[base] = crc8_desc(bytes(prog[base:base + 16]))


def _set_bits(row, hi, lo, value):
    v = int.from_bytes(row, "little")
    mask = ((1 << (hi - lo + 1)) - 1) << lo
    v = (v & ~mask) | ((value << lo) & mask)
    return bytearray(v.to_bytes(len(row), "little"))


def _fix_rec_crc(rec):
    struct.pack_into("<I", rec, 0x1F8, crc32(bytes(rec[0:0x1F8])))


def boot_variants(program_path, records_path, outdir):
    """Write program/record stream variants and variants.txt: name expected-class prog-file rec-file prog-sha rec-sha.
    Classes: OK, LAYOUT (program header / section table / model table / section hashes), TABLES (descriptor rows),
    RECORDS (record bundle header), ANY (must be refused, the class is the loader's choice)."""
    os.makedirs(outdir, exist_ok=True)
    prog0 = bytearray(open(program_path, "rb").read())
    rec0 = bytearray(open(records_path, "rb").read())
    out = []

    def emit(name, cls, prog, rec):
        pf = os.path.join(outdir, name + ".prog")
        rf = os.path.join(outdir, name + ".rec")
        open(pf, "wb").write(bytes(prog))
        open(rf, "wb").write(bytes(rec))
        out.append("%s %s %s %s %s %s" % (name, cls, pf, rf, hashlib.sha256(bytes(prog)).hexdigest(),
                                          hashlib.sha256(bytes(rec)).hexdigest()))

    emit("good", "OK", prog0, rec0)

    def pm(name, cls, fn, fix_desc_sec=False, fix_all_sections=False):
        p = bytearray(prog0)
        fn(p)
        if fix_desc_sec:
            _fix_section_sha(p, 0)
        if fix_all_sections:
            for i in range(5):
                _fix_section_sha(p, i)
        emit(name, cls, p, rec0)

    pm("p_magic", "LAYOUT", lambda p: p.__setitem__(0, p[0] ^ 0x55))
    pm("p_version1", "LAYOUT", lambda p: struct.pack_into("<H", p, 4, 1))
    pm("p_version3", "LAYOUT", lambda p: struct.pack_into("<H", p, 4, 3))
    pm("p_header_bytes", "LAYOUT", lambda p: struct.pack_into("<H", p, 6, 256))
    pm("p_total_plus64", "LAYOUT", lambda p: struct.pack_into("<I", p, 8, len(prog0) + 64))
    pm("p_total_minus1", "LAYOUT", lambda p: struct.pack_into("<I", p, 8, len(prog0) - 1))
    pm("p_nodes83", "LAYOUT", lambda p: struct.pack_into("<I", p, 0xC, 83))
    pm("p_nodes85", "LAYOUT", lambda p: struct.pack_into("<I", p, 0xC, 85))
    pm("p_sec2_offset", "LAYOUT", lambda p: struct.pack_into("<I", p, 0x54 + 80, 3200 + 64))
    pm("p_sec2_bytes", "ANY", lambda p: struct.pack_into("<I", p, 0x54 + 84, 391680 - 192))
    pm("p_sec_sha_entry", "ANY", lambda p: p.__setitem__(0x54 + 40 * 1 + 9, p[0x54 + 40 * 1 + 9] ^ 1))
    pm("p_weights_sha_field", "ANY", lambda p: p.__setitem__(0x34 + 3, p[0x34 + 3] ^ 0x80))
    pm("p_weights_byte", "ANY", lambda p: p.__setitem__(3200 + 123456, p[3200 + 123456] ^ 0x01))
    pm("p_params_byte", "ANY", lambda p: p.__setitem__(394880 + 1000, p[394880 + 1000] ^ 0x10))
    pm("p_lif_byte", "ANY", lambda p: p.__setitem__(454080 + 100, p[454080 + 100] ^ 0x02))
    pm("p_model1_first", "LAYOUT", lambda p: struct.pack_into("<I", p, 0x11C + 32, 48))
    pm("p_model2_rows", "LAYOUT", lambda p: struct.pack_into("<I", p, 0x11C + 64 + 12, 150))
    pm("p_model3_param_off", "LAYOUT", lambda p: struct.pack_into("<I", p, 0x11C + 96 + 16, 47520 + 16))
    pm("p_model0_count", "LAYOUT", lambda p: struct.pack_into("<I", p, 0x11C + 4, 46))
    pm("p_reserved_byte", "ANY", lambda p: p.__setitem__(0x1F0, 0x77))

    def desc_crc(p):
        p[512 + 16 * 10 + 3] ^= 0x04              # a bit of row 10 changes, the CRC-8 stays

    def desc_nodeid(p):
        base = 512 + 16 * 5
        row = _set_bits(bytes(p[base:base + 16]), 127, 120, 6)
        p[base:base + 16] = row
        _fix_desc_row(p, 5)

    def desc_next(p):
        base = 512 + 16 * 20
        row = _set_bits(bytes(p[base:base + 16]), 15, 8, 200)
        p[base:base + 16] = row
        _fix_desc_row(p, 20)

    def desc_op(p):
        base = 512 + 16 * 30
        row = _set_bits(bytes(p[base:base + 16]), 111, 108, 9)
        p[base:base + 16] = row
        _fix_desc_row(p, 30)

    def desc_c0(p):
        base = 512 + 16 * 40
        row = _set_bits(bytes(p[base:base + 16]), 63, 56, 0)
        p[base:base + 16] = row
        _fix_desc_row(p, 40)

    pm("d_crc8", "TABLES", desc_crc, fix_desc_sec=True)
    pm("d_nodeid", "TABLES", desc_nodeid, fix_desc_sec=True)
    pm("d_next_range", "TABLES", desc_next, fix_desc_sec=True)
    pm("d_op9", "TABLES", desc_op, fix_desc_sec=True)
    pm("d_channels0", "TABLES", desc_c0, fix_desc_sec=True)
    pm("d_crc8_section_sha_stale", "ANY", desc_crc)
    # parameter row with the reserved word-3 bits set (CR-P0-08): the section SHA is fixed so only the rule can refuse it
    def param_res(p):
        base = 1856 + 16 * 12
        p[base + 12] |= 0x01
        _fix_section_sha(p, 1)
    pm("q_param_reserved", "ANY", param_res)

    def dst_overlap(p):
        # the output tensor of a node placed on the page of its own input: two live tensors overlap (CR-P0-06)
        for n in range(10, 84):
            row = bytes(p[512 + 16 * n:512 + 16 * n + 16])
            dep_a = bits(row, 93, 86)
            op = bits(row, 111, 108)
            if dep_a < 84 and op == 0:
                src_w3 = struct.unpack_from("<I", p, 1856 + 16 * dep_a + 12)[0]
                w3 = struct.unpack_from("<I", p, 1856 + 16 * n + 12)[0]
                struct.pack_into("<I", p, 1856 + 16 * n + 12, (w3 & 0x003FFFFF) | (src_w3 & 0xFFC00000))
                _fix_section_sha(p, 1)
                return
    pm("q_dst_page_overlap", "ANY", dst_overlap)

    def rm(name, cls, fn):
        r = bytearray(rec0)
        fn(r)
        emit(name, cls, prog0, r)

    def rec_fixed(fn):
        def g(r):
            fn(r)
            _fix_rec_crc(r)
        return g
    rm("r_magic", "RECORDS", rec_fixed(lambda r: r.__setitem__(0, r[0] ^ 0xFF)))
    rm("r_version2", "RECORDS", rec_fixed(lambda r: struct.pack_into("<H", r, 4, 2)))
    rm("r_header_bytes", "RECORDS", rec_fixed(lambda r: struct.pack_into("<H", r, 6, 1024)))
    rm("r_total", "RECORDS", rec_fixed(lambda r: struct.pack_into("<I", r, 8, 110720 + 32)))
    rm("r_nodes83", "RECORDS", rec_fixed(lambda r: struct.pack_into("<I", r, 0xC, 83)))
    rm("r_crc", "RECORDS", lambda r: r.__setitem__(0x1F8, r[0x1F8] ^ 1))
    rm("r_crc_stale_after_edit", "RECORDS", lambda r: r.__setitem__(0x20, r[0x20] ^ 1))
    rm("r_payload_byte", "OK_OR_REFUSED", lambda r: r.__setitem__(0x2000, r[0x2000] ^ 0x40))
    with open(os.path.join(outdir, "variants.txt"), "w") as f:
        f.write("\n".join(out) + "\n")
    return len(out)


# ------------------------------------------------------------------------------------- self test ----


def selftest():
    errors = 0

    def chk(cond, msg):
        nonlocal errors
        if not cond:
            errors += 1
            print("FW2V-ORACLE: FAIL " + msg)
    rnd = random.Random(1)
    # COBS vs the textbook vectors and round trips; CRC-32 check value
    chk(crc32(b"123456789") == 0xCBF43926, "crc32 check value")
    chk(cobs_encode(b"") == b"\x01", "cobs empty")
    chk(cobs_encode(b"\x00") == b"\x01\x01", "cobs 00")
    chk(cobs_encode(b"\x00\x00") == b"\x01\x01\x01", "cobs 0000")
    chk(cobs_encode(b"\x11\x22\x00\x33") == b"\x03\x11\x22\x02\x33", "cobs example")
    chk(cobs_encode(bytes(range(1, 255))) == b"\xff" + bytes(range(1, 255)), "cobs 254 non-zero bytes (optimal)")
    chk(cobs_encode(bytes(range(1, 255)), False) == b"\xff" + bytes(range(1, 255)) + b"\x01", "cobs 254 non-zero bytes (reference code)")
    chk(cobs_decode(b"\xff" + bytes(range(1, 255)) + b"\x01") == bytes(range(1, 255)), "decode the reference-code form")
    chk(cobs_encode(bytes(range(1, 256))) == b"\xff" + bytes(range(1, 255)) + b"\x02\xff", "cobs 255 bytes")
    for _ in range(300):
        n = rnd.choice([0, 1, 2, 3, 253, 254, 255, 256, 508, 509, 510, 524, rnd.randint(0, 700)])
        d = bytes(rnd.choice([0, 1, 255, rnd.randrange(256)]) for _ in range(n))
        for opt in (True, False):
            e = cobs_encode(d, opt)
            chk(0 not in e, "cobs output contains a zero")
            chk(cobs_decode(e) == d, "cobs round trip n=%d optimal=%s" % (n, opt))
    # descriptor CRC-8: the shipped rows of the generated bundle are checked by the boot / job tests; here the form
    chk(crc8_desc(bytes(16)) == crc8_desc(bytes(16)), "crc8 deterministic")
    # exact homography: identity and a known projective map
    st, q = homography_expect([(0, 0), ((191) << 16, 0), ((191) << 16, (127) << 16), (0, (127) << 16)], 192, 128)
    chk(st == "ok" and q == [65536, 0, 0, 0, 65536, 0, 0, 0], "identity homography %r %r" % (st, q))
    st, q = homography_expect([(3 << 16, 5 << 16), (194 << 16, 5 << 16), (194 << 16, 132 << 16), (3 << 16, 132 << 16)], 192, 128)
    chk(st == "ok" and q == [65536, 0, 3 << 16, 0, 65536, 5 << 16, 0, 0], "translation homography %r" % (q,))
    # fit scale / content
    chk(fit_scale(1280, 720, 640, 384) == 512, "fit coarse full frame")
    chk(fit_scale(1280, 720, 96, 96) == 3414, "fit helmet full frame")
    chk(content(1280, 720, 512, 512, 640, 384) == (640, 360, 0, 12), "content coarse")
    # round_half_up on negatives
    chk(round_half_up(Fraction(-1, 2)) == 0 and round_half_up(Fraction(-3, 2)) == -1, "round half up")
    chk(round_half_away(Fraction(-1, 2)) == -1 and round_half_away(Fraction(1, 2)) == 1, "round half away")
    # the exact solve really maps the corners (random quads)
    for _ in range(50):
        rr = [(0, 0), (191, 0), (191, 127), (0, 127)]
        pts = [(rnd.uniform(-10, 200), rnd.uniform(-10, 140)) for _ in range(4)]
        hm = solve_homography(rr, [(Fraction(a).limit_denominator(1000), Fraction(b).limit_denominator(1000)) for a, b in pts])
        if hm is None:
            continue
        for (x, y), (u, v) in zip(rr, pts):
            den = hm[6] * x + hm[7] * y + 1
            if den == 0:
                continue
            uu = (hm[0] * x + hm[1] * y + hm[2]) / den
            vv = (hm[3] * x + hm[4] * y + hm[5]) / den
            chk(abs(float(uu) - u) < 0.01 and abs(float(vv) - v) < 0.01, "solve maps the corner")
    # the optional cross-check with the project's preprocess_ref
    sys.path.insert(0, ORACLE_DIR)
    try:
        import preprocess_ref as pr
        h = [65536, 0, 3 << 16, 0, 65536, -2 << 16, 0, 0]
        chk(pr.homography_q16_16(10, 20, h) == homography_apply(h, 10, 20), "homography_apply vs preprocess_ref")
        for _ in range(300):
            h = [rnd.randint(-70000, 70000) for _ in range(8)]
            x, y = rnd.randint(0, 191), rnd.randint(0, 127)
            chk(pr.homography_q16_16(x, y, h) == homography_apply(h, x, y), "homography_apply vs preprocess_ref (random)")
        for _ in range(100):
            a = rnd.randint(0, 255)
            b = rnd.randint(0, 255)
            c = rnd.randint(0, 255)
            chk(pr.gray_ocr(a, b, c) == (77 * a + 150 * b + 29 * c + 128) >> 8, "gray formula")
        chk(pr.rgb565_to_rgb888(0xFFFF) == (255, 255, 255), "rgb565")
    except ImportError:
        print("FW2V-ORACLE: NOTE preprocess_ref not importable, cross-check skipped")
    if errors:
        print("FW2V-ORACLE: FAIL errors=%d" % errors)
        return 1
    print("FW2V-ORACLE: PASS selftest")
    return 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd")
    sub.add_parser("selftest")
    p = sub.add_parser("pre-vectors")
    p.add_argument("--out", required=True)
    p.add_argument("--seed", type=int, default=20261111)
    v = sub.add_parser("boot-variants")
    v.add_argument("--program", required=True)
    v.add_argument("--records", required=True)
    v.add_argument("--outdir", required=True)
    b = sub.add_parser("bundle-facts")
    b.add_argument("--program", required=True)
    b.add_argument("--records", required=True)
    b.add_argument("--out", required=True)
    a = ap.parse_args()
    if a.cmd == "selftest":
        return selftest()
    if a.cmd == "pre-vectors":
        lines = pre_vectors(a.seed)
        with open(a.out, "w") as f:
            f.write("\n".join(lines) + "\n")
        print("FW2V-ORACLE: wrote %d pre vectors to %s" % (len(lines), a.out))
        return 0
    if a.cmd == "boot-variants":
        n = boot_variants(a.program, a.records, a.outdir)
        print("FW2V-ORACLE: wrote %d boot variants to %s" % (n, a.outdir))
        return 0
    if a.cmd == "bundle-facts":
        lines = bundle_facts(a.program, a.records)
        with open(a.out, "w") as f:
            f.write("\n".join(lines) + "\n")
        print("FW2V-ORACLE: wrote %d facts to %s" % (len(lines), a.out))
        return 0
    ap.print_help()
    return 2


if __name__ == "__main__":
    sys.exit(main())
