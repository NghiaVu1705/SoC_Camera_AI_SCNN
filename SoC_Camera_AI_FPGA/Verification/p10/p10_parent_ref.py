#!/usr/bin/env python3
"""p10_parent_ref.py - independent reference + stimulus generator for the
reduced conv parent (eits_p10_conv_parent), VM-11 (conv_parent) / VC-02b.

Independence: the PLAN stream of every command is computed here from
  * the plan formulas of RTL Plan 3.12.4 (index / tail / pw / word_a / word_b /
    row,depth / selector) and Spec Appendix D.12 (DENSE pool layouts 0 and 1),
  * the 285-bit PLAN record layout fixed by the CONSUMER side
    (eits_conv_tile_controller: src_dense_record packing and plan_owner_bad),
  * the command/proof bit tables of INTEGRATION_ADDENDUM.md sections 2-4.
Neither eits_p10_conv_parent.v, its author testbench, its mutant tool nor the
canonical eits_conv_parent_adapter body were read to write this file.

Usage
  p10_parent_ref.py gen --vec-dir <dir> --out <dir> [--seed N] [--rand-count N]
      <dir> holds the output of gen_p10_records.py: hex/cmds_{cmd,proof,index}.hex,
      hex/exp_{cmd,proof}.hex and records.map.json.
      Writes <out>/set<N>.{cmd,proof,meta,exp}.hex, <out>/nsets.txt and
      <out>/coverage_py.txt.  Nothing is written outside <out>.
  p10_parent_ref.py selftest
      Self-consistency checks of the reference (no files written).

Set files (one line per item; MSB-first hex, $readmemh format)
  setN.cmd.hex    3312 bit  command record (setup_command)
  setN.proof.hex  2549 bit  proof record
  setN.meta.hex   64 bit    {aux[63:48], scn[47:40], flags[39:32], class[31:16], count[15:0]}
  setN.exp.hex    285 bit   the expected PLAN records of all items, concatenated
                            (count[15:0] records per item, in item order)
flags: b0 DENSE, b1 S1, b2 node template (group 0 / tile 0), b3 last tile,
       b4 last group, b5 NULL_CONV template, b6 DUT only, b7 canonical only.
scn  : scenario code (SCN_* below), interpreted by tb_p10_parent.v.
Sets written by `gen`: set0 = directed protocol / reset / fault scenarios + the DUT-only FORMULA PROBE (204
out-of-contract commands, informational), set1 = the 3,939 real command records + 14 NULL_CONV templates,
set2 = every tile shape x S8/S1 x K 1..8, set3 = K x tail-mask sweep, set4 = random legal commands.
"""

import argparse
import json
import os
import random
import sys

sys.dont_write_bytecode = True

# ------------------------------------------------------------------ constants
SCN_NORMAL, SCN_PULSE, SCN_HOLD, SCN_EARLYREL = 0, 1, 2, 3
SCN_RST_CMD, SCN_RST_PLAN, SCN_RST_DONE, SCN_RST_RET = 4, 5, 6, 7
SCN_FAULT, SCN_DONESTALL, SCN_FASTDONE, SCN_LONGSTALL, SCN_READYHIGH = 8, 9, 10, 11, 12
SCN_SPURIOUS, SCN_RELEARLY, SCN_FORMULA = 13, 14, 15

F_DENSE, F_S1, F_TEMPLATE, F_LASTTILE, F_LASTGROUP, F_NULL, F_DUTONLY, F_CANONLY = (
    1 << 0, 1 << 1, 1 << 2, 1 << 3, 1 << 4, 1 << 5, 1 << 6, 1 << 7)

CL_REAL_DENSE, CL_REAL_OTHER, CL_NULL, CL_SHAPE, CL_KMASK, CL_RAND, CL_DIR, CL_PROBE = 1, 2, 3, 4, 5, 6, 7, 8
CL_NAMES = {CL_REAL_DENSE: "real-dense", CL_REAL_OTHER: "real-non-dense", CL_NULL: "null-template",
            CL_SHAPE: "shape-sweep", CL_KMASK: "k-mask-sweep", CL_RAND: "random", CL_DIR: "directed", CL_PROBE: "formula-probe"}

MAX_EXP_PER_SET = 1000000       # TB window is 2**20 records; keep margin


def bits(v, hi, lo):
    return (v >> lo) & ((1 << (hi - lo + 1)) - 1)


def setbits(v, hi, lo, x):
    w = hi - lo + 1
    m = ((1 << w) - 1) << lo
    return (v & ~m) | ((x << lo) & m)


# ------------------------------------------------- command / proof field map
# (hi, lo) transcribed from INTEGRATION_ADDENDUM.md tables 2, 3 and 4.
C_JOB = (63, 0)
C_PLAN_BASE = (95, 64)
C_REFBUNDLE = (607, 96)
C_REFAVAIL = (614, 608)
C_REFVALID = (615, 615)
C_DIG_A, C_DIG_B, C_DIG_C = (871, 616), (1127, 872), (1383, 1128)
C_NUM_LEASE, C_NUM_TAG, C_REL_TAG = (1447, 1384), (1479, 1448), (1511, 1480)
C_SRC_LEASE = (1575, 1512)
C_W_LEASE, C_W_CORR_A, C_W_CORR_B = (1639, 1576), (1671, 1640), (1703, 1672)
C_W_ROWS, C_W_ROWBASE = (1713, 1704), (1723, 1714)
C_CIN, C_KBLOCKS, C_LASTK = (1739, 1724), (1746, 1740), (1762, 1747)
C_SRC_POOL, C_SRC_GEN, C_SRC_CORR = (1763, 1763), (1827, 1764), (1859, 1828)
C_KIND = (1861, 1860)
C_SRC_TAGBASE = (1893, 1862)
C_S1 = (1898, 1898)
C_MAC_TAG, C_RQ_TAG, C_W_TAG, C_DENSE_TAG = (1930, 1899), (1962, 1931), (1994, 1963), (2026, 1995)
C_CTX, C_DST, C_FMT = (2058, 2027), (2090, 2059), (2092, 2091)
C_OUT_LEASE, C_OUT_CLAIM, C_OUT_CORR = (2156, 2093), (2188, 2157), (2220, 2189)
C_DESC = (2555, 2221)
C_BIAS0, C_MULT0, C_SHIFT0, C_RELU0 = 2556, 2940, 3228, 3300

# descriptor (335 bit, offsets inside the descriptor)
D_DRAIN, D_DST, D_CTX = (334, 303), (302, 271), (270, 239)
D_MASK, D_FMT, D_PIXELS, D_PLANE = (238, 227), (226, 225), (224, 216), (215, 200)
D_TW, D_TH, D_TX, D_TY = (199, 184), (183, 168), (167, 152), (151, 136)
D_W, D_H, D_CBASE, D_CHANNELS = (135, 120), (119, 104), (103, 88), (87, 72)

# proof (2549 bit)
P_VERSION = (7, 0)
P_PLAN_BASE, P_JOB = (103, 72), (167, 104)
P_REFBUNDLE, P_REFAVAIL, P_REFVALID = (679, 168), (686, 680), (687, 687)
P_DIG_A, P_DIG_B, P_DIG_C = (943, 688), (1199, 944), (1455, 1200)
P_CIN = (1559, 1544)
P_INH, P_INW = (1575, 1560), (1591, 1576)
P_KH, P_KW, P_SH, P_SW = (1594, 1592), (1597, 1595), (1599, 1598), (1601, 1600)
P_PT, P_PB, P_PL, P_PR = (1604, 1602), (1607, 1605), (1610, 1608), (1613, 1611)
P_MAT, P_MATLIVE = (1621, 1614), (1629, 1622)
P_CBASE, P_OY, P_OX = (1645, 1630), (1661, 1646), (1677, 1662)
P_LAYOUT, P_PATCHH, P_PATCHW = (1680, 1678), (1686, 1681), (1692, 1687)
P_WORDSROW, P_PLANEWORDS = (1697, 1693), (1710, 1698)
P_SRCWORDS, P_SRCWORDS2 = (1727, 1711), (1744, 1728)
P_SRCPOOL, P_SRCGEN, P_SRCCORR = (1745, 1745), (1809, 1746), (1841, 1810)
P_MARK1 = (1881, 1874)
P_SRCLEASE = (1945, 1882)
P_W_LEASE, P_W_CORR_A, P_W_CORR_B = (2009, 1946), (2041, 2010), (2073, 2042)
P_W_ROWS, P_W_WORDS, P_W_WORDS2 = (2083, 2074), (2100, 2084), (2117, 2101)
P_MARK2 = (2189, 2182)
P_NUM_LEASE, P_NUM_TAG, P_REL_TAG = (2253, 2190), (2285, 2254), (2317, 2286)
P_CTX, P_DST, P_FMT = (2349, 2318), (2381, 2350), (2383, 2382)
P_OUT_LEASE, P_OUT_CLAIM, P_OUT_CORR = (2447, 2384), (2479, 2448), (2511, 2480)
P_FLAGS2, P_FLAGS = (2545, 2544), (2548, 2546)


def getf(v, f):
    return bits(v, f[0], f[1])


def putf(v, f, x):
    return setbits(v, f[0], f[1], x)


# ---------------------------------------------------------------- the model
def expected_plan(cmd, proof):
    """PLAN stream of one command (list of 285-bit records).

    Formulas: RTL Plan 3.12.4
        index = (py*tw+px)*K + k ;  tail = (k==K-1) ? last_k_mask : 16'hFFFF
        pw    = py*words_row + (s1 ? px>>4 : px>>1)
        word_a = 2*k*plane_words + pw ;  word_b = word_a + plane_words
        row_a/depth_a = |tail[7:0]  ? word_a[9:0]/word_a[11:10] : 0
        row_b/depth_b = |tail[15:8] ? word_b[9:0]/word_b[11:10] : 0
        selector = s1 ? px[3:0] : px[0]
    Record layout (fixed by the consumer, eits_conv_tile_controller):
        [31:0] plan_base  [95:32] job  [159:96] source_generation (cmd[1827:1764])
        [223:160] source_lease (cmd[1575:1512])  [239:224] index
        [241:240] depth_a [243:242] depth_b [253:244] row_a [263:254] row_b
        [267:264] selector [268] s1 [284:269] tail
    Only DENSE (conv_kind 0) commands have a plan stream.
    """
    if getf(cmd, C_KIND) != 0:
        return []
    desc = getf(cmd, C_DESC)
    th, tw = getf(desc, D_TH), getf(desc, D_TW)
    kblk = getf(cmd, C_KBLOCKS)
    last_k_mask = getf(cmd, C_LASTK)
    s1 = getf(cmd, C_S1)
    plane_words = getf(proof, P_PLANEWORDS)
    words_row = getf(proof, P_WORDSROW)
    low = (getf(cmd, C_PLAN_BASE)
           | (getf(cmd, C_JOB) << 32)
           | (getf(cmd, C_SRC_GEN) << 96)
           | (getf(cmd, C_SRC_LEASE) << 160))
    out = []
    for py in range(th):
        for px in range(tw):
            pw = py * words_row + ((px >> 4) if s1 else (px >> 1))
            selector = (px & 15) if s1 else (px & 1)
            for k in range(kblk):
                index = (py * tw + px) * kblk + k
                tail = last_k_mask if k == kblk - 1 else 0xFFFF
                word_a = 2 * k * plane_words + pw
                word_b = word_a + plane_words
                row_a = (word_a & 0x3FF) if (tail & 0x00FF) else 0
                depth_a = ((word_a >> 10) & 3) if (tail & 0x00FF) else 0
                row_b = (word_b & 0x3FF) if (tail & 0xFF00) else 0
                depth_b = ((word_b >> 10) & 3) if (tail & 0xFF00) else 0
                rec = (low | (index << 224) | (depth_a << 240) | (depth_b << 242)
                       | (row_a << 244) | (row_b << 254) | (selector << 264)
                       | (s1 << 268) | (tail << 269))
                out.append(rec)
    return out


def pool_cell(plane, py, px, s1, plane_words, words_row):
    """Spec D.12 table: (unit_offset 'depth', row) of the 16-bit pool word that
    holds pixel (py,px) of 8-channel plane `plane` for layout 0 (S8) / 1 (S1)."""
    w_d = plane * plane_words + py * words_row + ((px >> 4) if s1 else (px >> 1))
    return (w_d >> 10), (w_d & 1023)


def consumer_ok(cmd, rec, n):
    """The plan acceptance rules of the consumer (plan_owner_bad / w3 of
    eits_conv_tile_controller) applied to record `rec` at running index `n`."""
    desc = getf(cmd, C_DESC)
    kblk = getf(cmd, C_KBLOCKS)
    limit = getf(desc, D_PIXELS) * kblk
    tail = getf(cmd, C_LASTK) if (n % kblk) == kblk - 1 else 0xFFFF
    selector = bits(rec, 267, 264)
    s1 = bits(rec, 268, 268)
    return (bits(rec, 31, 0) == getf(cmd, C_PLAN_BASE)
            and bits(rec, 95, 32) == getf(cmd, C_JOB)
            and bits(rec, 159, 96) == getf(cmd, C_SRC_GEN)
            and bits(rec, 223, 160) == getf(cmd, C_SRC_LEASE)
            and bits(rec, 239, 224) == n and n < limit
            and s1 == getf(cmd, C_S1)
            and bits(rec, 284, 269) == tail
            and (s1 or selector <= 1))


def model_selfcheck(cmd, proof, recs):
    """Cross-checks of the model: consumer rules (every record) and the D.12
    pool-cell mapping (the a / b word of every record)."""
    if getf(cmd, C_KIND) != 0:
        assert not recs
        return
    desc = getf(cmd, C_DESC)
    th, tw = getf(desc, D_TH), getf(desc, D_TW)
    kblk = getf(cmd, C_KBLOCKS)
    s1 = getf(cmd, C_S1)
    pwords, wrow = getf(proof, P_PLANEWORDS), getf(proof, P_WORDSROW)
    assert getf(desc, D_PIXELS) == th * tw, "pixels != th*tw"
    assert len(recs) == th * tw * kblk, "record count"
    n = 0
    for py in range(th):
        for px in range(tw):
            for k in range(kblk):
                rec = recs[n]
                assert consumer_ok(cmd, rec, n), "consumer rule violated at %d" % n
                tail = bits(rec, 284, 269)
                da, ra = pool_cell(2 * k, py, px, s1, pwords, wrow)
                db, rb = pool_cell(2 * k + 1, py, px, s1, pwords, wrow)
                if tail & 0x00FF:
                    assert (bits(rec, 241, 240), bits(rec, 253, 244)) == (da & 3, ra), "cell a %d" % n
                else:
                    assert (bits(rec, 241, 240), bits(rec, 253, 244)) == (0, 0)
                if tail & 0xFF00:
                    assert (bits(rec, 243, 242), bits(rec, 263, 254)) == (db & 3, rb), "cell b %d" % n
                else:
                    assert (bits(rec, 243, 242), bits(rec, 263, 254)) == (0, 0)
                n += 1


# ------------------------------------------------------------ record builders
def prefix_mask(live):
    if live <= 0:
        return 0
    return 0xFFF if live >= 12 else (0xFFF >> (12 - live))


def channel_groups(c):
    return (c + 11) // 12 if c <= 120 else 11


class Ident:
    """Random identity tuple of a synthetic command (Addendum 11 rows)."""
    FIELDS = ("job", "plan_base", "num_lease", "num_tag", "rel_tag", "src_lease",
              "w_lease", "w_corr_a", "w_corr_b", "src_gen", "src_corr", "ctx", "dst",
              "out_lease", "out_claim", "out_corr", "src_pool", "drain", "ref_a",
              "ref_b", "dig_a", "dig_b", "dig_c")

    def __init__(self, rng):
        r = rng.getrandbits
        self.job, self.plan_base = r(64) | 1, (r(20) << 12) & 0xFFFFFFFF
        self.num_lease, self.num_tag, self.rel_tag = r(64) | 1, r(32), r(32)
        self.src_lease, self.w_lease = r(64) | 1, r(64) | 1
        self.w_corr_a, self.w_corr_b = r(32), r(32)
        self.src_gen, self.src_corr = r(64) | 1, r(32)
        self.ctx, self.dst = r(32), r(32)
        self.out_lease, self.out_claim, self.out_corr = r(64) | 1, r(32), r(32)
        self.src_pool = r(1)
        self.drain = r(32)
        self.ref_a, self.ref_b = r(96), r(64)
        self.dig_a, self.dig_b, self.dig_c = r(256), r(256), r(256)


def make_reference_bundle(ident):
    """Addendum 2.2 with reference_available = 0x77."""
    v = 0
    v = setbits(v, 95, 0, ident.ref_a)
    v = setbits(v, 159, 96, ident.job)
    v = setbits(v, 223, 160, ident.ref_b)
    v = setbits(v, 447, 352, ident.ref_a)
    v = setbits(v, 479, 448, ident.out_corr)
    return v


def synth_dense(rng, th, tw, cin, s1, channels=24, group=0, fmt=0, height=None,
                width=None, ty=0, tx=0, ident=None):
    """A complete legal DENSE command + proof (1x1, stride 1, no padding,
    Addendum 2.1 / 3 / 4) of an arbitrary tile shape, K / tail mask and layout.
    Legality is cross-checked with the generator's mirrors of the canonical
    intrinsic checkers in check_legal() and by the canonical parent itself in
    simulation."""
    ident = ident or Ident(rng)
    kblk = (cin + 15) >> 4
    tail = 0xFFFF if (cin & 15) == 0 else (1 << (cin & 15)) - 1
    groups = channel_groups(channels)
    base = 12 * group
    assert 0 <= group < groups and 1 <= cin <= 128 and 1 <= th <= 8 and 1 <= tw <= 16
    height = height if height is not None else ty + th
    width = width if width is not None else tx + tw
    assert ty + th <= height and tx + tw <= width and height * width <= 61440
    rows = groups * kblk
    mask = prefix_mask(min(12, channels - base))
    d = 0
    d = putf(d, D_DRAIN, ident.drain)
    d = putf(d, D_DST, ident.dst)
    d = putf(d, D_CTX, ident.ctx)
    d = putf(d, D_MASK, mask)
    d = putf(d, D_FMT, fmt)
    d = putf(d, D_PIXELS, th * tw)
    d = putf(d, D_PLANE, height * width)
    d = putf(d, D_TW, tw)
    d = putf(d, D_TH, th)
    d = putf(d, D_TX, tx)
    d = putf(d, D_TY, ty)
    d = putf(d, D_W, width)
    d = putf(d, D_H, height)
    d = putf(d, D_CBASE, base)
    d = putf(d, D_CHANNELS, channels)
    ref = make_reference_bundle(ident)
    c = 0
    c = putf(c, C_JOB, ident.job)
    c = putf(c, C_PLAN_BASE, ident.plan_base)
    c = putf(c, C_REFBUNDLE, ref)
    c = putf(c, C_REFAVAIL, 0x77)
    c = putf(c, C_REFVALID, 1)
    c = putf(c, C_DIG_A, ident.dig_a)
    c = putf(c, C_DIG_B, ident.dig_b)
    c = putf(c, C_DIG_C, ident.dig_c)
    c = putf(c, C_NUM_LEASE, ident.num_lease)
    c = putf(c, C_NUM_TAG, ident.num_tag)
    c = putf(c, C_REL_TAG, ident.rel_tag)
    c = putf(c, C_SRC_LEASE, ident.src_lease)
    c = putf(c, C_W_LEASE, ident.w_lease)
    c = putf(c, C_W_CORR_A, ident.w_corr_a)
    c = putf(c, C_W_CORR_B, ident.w_corr_b)
    c = putf(c, C_W_ROWS, rows)
    c = putf(c, C_W_ROWBASE, group * kblk)
    c = putf(c, C_CIN, cin)
    c = putf(c, C_KBLOCKS, kblk)
    c = putf(c, C_LASTK, tail)
    c = putf(c, C_SRC_POOL, ident.src_pool)
    c = putf(c, C_SRC_GEN, ident.src_gen)
    c = putf(c, C_SRC_CORR, ident.src_corr)
    c = putf(c, C_KIND, 0)
    c = putf(c, C_S1, s1)
    for fld in (C_MAC_TAG, C_RQ_TAG, C_W_TAG, C_DENSE_TAG):
        c = putf(c, fld, (rng.getrandbits(12) << 16) | 0x10000000)
    c = putf(c, C_CTX, ident.ctx)
    c = putf(c, C_DST, ident.dst)
    c = putf(c, C_FMT, fmt)
    c = putf(c, C_OUT_LEASE, ident.out_lease)
    c = putf(c, C_OUT_CLAIM, ident.out_claim)
    c = putf(c, C_OUT_CORR, ident.out_corr)
    c = putf(c, C_DESC, d)
    for lane in range(12):
        if not (mask >> lane) & 1:
            continue
        c = setbits(c, C_BIAS0 + 32 * lane + 31, C_BIAS0 + 32 * lane, rng.getrandbits(32))
        if fmt == 0:
            c = setbits(c, C_MULT0 + 24 * lane + 23, C_MULT0 + 24 * lane, rng.getrandbits(24))
            c = setbits(c, C_SHIFT0 + 6 * lane + 5, C_SHIFT0 + 6 * lane, rng.randrange(56))
            c = setbits(c, C_RELU0 + lane, C_RELU0 + lane, rng.getrandbits(1))
    # proof
    layout = 1 if s1 else 0
    wrow = ((tw + 15) >> 4) if s1 else ((tw + 1) >> 1)
    pwords = th * wrow
    p = 0
    p = putf(p, P_VERSION, 1)
    p = putf(p, P_PLAN_BASE, ident.plan_base)
    p = putf(p, P_JOB, ident.job)
    p = putf(p, P_REFBUNDLE, ref)
    p = putf(p, P_REFAVAIL, 0x77)
    p = putf(p, P_REFVALID, 1)
    p = putf(p, P_DIG_A, ident.dig_a)
    p = putf(p, P_DIG_B, ident.dig_b)
    p = putf(p, P_DIG_C, ident.dig_c)
    p = setbits(p, 1463, 1456, getf(d, (7, 0)))
    p = setbits(p, 1479, 1464, getf(d, (23, 8)))
    p = setbits(p, 1511, 1480, getf(d, (71, 40)))
    p = setbits(p, 1527, 1512, getf(d, (39, 24)))
    p = putf(p, P_CIN, cin)
    p = putf(p, P_INH, height)
    p = putf(p, P_INW, width)
    p = putf(p, P_KH, 1)
    p = putf(p, P_KW, 1)
    p = putf(p, P_SH, 1)
    p = putf(p, P_SW, 1)
    p = putf(p, P_MAT, cin)
    p = putf(p, P_MATLIVE, cin)
    p = putf(p, P_OY, ty)
    p = putf(p, P_OX, tx)
    p = putf(p, P_LAYOUT, layout)
    p = putf(p, P_PATCHH, th)
    p = putf(p, P_PATCHW, tw)
    p = putf(p, P_WORDSROW, wrow)
    p = putf(p, P_PLANEWORDS, pwords)
    p = putf(p, P_SRCWORDS, cin * pwords)
    p = putf(p, P_SRCWORDS2, cin * pwords)
    p = putf(p, P_SRCPOOL, ident.src_pool)
    p = putf(p, P_SRCGEN, ident.src_gen)
    p = putf(p, P_SRCCORR, ident.src_corr)
    p = putf(p, P_MARK1, 0xFF)
    p = putf(p, P_SRCLEASE, ident.src_lease)
    p = putf(p, P_W_LEASE, ident.w_lease)
    p = putf(p, P_W_CORR_A, ident.w_corr_a)
    p = putf(p, P_W_CORR_B, ident.w_corr_b)
    p = putf(p, P_W_ROWS, rows)
    p = putf(p, P_W_WORDS, 48 * rows)
    p = putf(p, P_W_WORDS2, 48 * rows)
    p = putf(p, P_MARK2, 0xFF)
    p = putf(p, P_NUM_LEASE, ident.num_lease)
    p = putf(p, P_NUM_TAG, ident.num_tag)
    p = putf(p, P_REL_TAG, ident.rel_tag)
    p = putf(p, P_CTX, ident.ctx)
    p = putf(p, P_DST, ident.dst)
    p = putf(p, P_FMT, fmt)
    p = putf(p, P_OUT_LEASE, ident.out_lease)
    p = putf(p, P_OUT_CLAIM, ident.out_claim)
    p = putf(p, P_OUT_CORR, ident.out_corr)
    p = putf(p, P_FLAGS2, 3)
    p = putf(p, P_FLAGS, 7)
    return c, p


def release_of(proof):
    return proof | (0x3F << 2581)


# -------------------------------------------------------------------- IO
def read_hex(path):
    with open(path, "r", encoding="ascii") as f:
        return [int(line, 16) for line in f if line.strip()]


def hexw(v, width_bits):
    return "%0*x" % ((width_bits + 3) // 4, v)


class Item:
    __slots__ = ("cmd", "proof", "cls", "flags", "scn", "aux")

    def __init__(self, cmd, proof, cls, flags=0, scn=SCN_NORMAL, aux=0):
        self.cmd, self.proof, self.cls, self.flags, self.scn, self.aux = cmd, proof, cls, flags, scn, aux
        if getf(cmd, C_KIND) == 0:
            self.flags |= F_DENSE
            if getf(cmd, C_S1):
                self.flags |= F_S1


def gen_dir():
    return os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                         "..", "..", "src", "rtl_p10", "tools"))


def import_generator(path=None):
    """The generator's Python mirrors of the canonical intrinsic checkers are
    used ONLY as a legality oracle for stimulus (never to compute a PLAN)."""
    sys.path.insert(0, path or gen_dir())
    import gen_p10_records as G   # noqa: E402
    return G


def check_legal(G, cmd, proof):
    return not (G.command_intrinsic_bad(cmd) or G.proof_binding_bad(proof, cmd)
                or G.proof_intrinsic_bad(proof, cmd)
                or not G.release_mirror_ok(release_of(proof), proof))


# -------------------------------------------------------------- set builders
def build_real(vec_dir):
    hexdir = os.path.join(vec_dir, "hex")
    cmds = read_hex(os.path.join(hexdir, "cmds_cmd.hex"))
    proofs = read_hex(os.path.join(hexdir, "cmds_proof.hex"))
    index = read_hex(os.path.join(hexdir, "cmds_index.hex"))
    assert len(cmds) == len(proofs) == len(index)
    with open(os.path.join(vec_dir, "records.map.json"), "r", encoding="utf-8") as f:
        node_map = json.load(f)["nodes"]
    # per node: max group, max tile index (to flag last tile / last group)
    max_g, max_t = {}, {}
    for x in index:
        n, g, t = x & 0xFF, (x >> 8) & 0xFF, (x >> 16) & 0xFFFF
        max_g[n] = max(max_g.get(n, 0), g)
        max_t[(n, g)] = max(max_t.get((n, g), 0), t)
    items = []
    for c, p, x in zip(cmds, proofs, index):
        n, g, t = x & 0xFF, (x >> 8) & 0xFF, (x >> 16) & 0xFFFF
        fl = 0
        if g == 0 and t == 0:
            fl |= F_TEMPLATE
        if t == max_t[(n, g)]:
            fl |= F_LASTTILE
        if g == max_g[n]:
            fl |= F_LASTGROUP
        dense = getf(c, C_KIND) == 0
        items.append(Item(c, p, CL_REAL_DENSE if dense else CL_REAL_OTHER, fl, aux=n))
    # the 14 NULL_CONV templates (nodes whose op is not a conv-like command)
    exp_cmd = read_hex(os.path.join(hexdir, "exp_cmd.hex"))
    exp_proof = read_hex(os.path.join(hexdir, "exp_proof.hex"))
    for nd in node_map:
        if not nd["cmd_applicable"]:
            n = nd["node"]
            items.append(Item(exp_cmd[n], exp_proof[n], CL_NULL, F_NULL | F_TEMPLATE, aux=n))
    # cross-check: the first command of every applicable node equals the stored template
    first = {}
    for it, x in zip(items, index):
        n, g, t = x & 0xFF, (x >> 8) & 0xFF, (x >> 16) & 0xFFFF
        if g == 0 and t == 0:
            first[n] = it
    for nd in node_map:
        if nd["cmd_applicable"]:
            n = nd["node"]
            assert first[n].cmd == exp_cmd[n] and first[n].proof == exp_proof[n], \
                "node %d: command (g0,t0) differs from the bundle template" % n
    return items


def build_shape(rng):
    """All 128 tile shapes (th 1..8 x tw 1..16) x S8/S1 x K = 1..8 (every K); the
    tail mask cycles through all 16 variants (cin%16 = 1..16) across the K values."""
    items = []
    n = 0
    for th in range(1, 9):
        for tw in range(1, 17):
            for s1 in (0, 1):
                for kk in range(1, 9):
                    r = 1 + ((n * 5 + th + tw) % 16)
                    n += 1
                    cin = 16 * (kk - 1) + r
                    c, p = synth_dense(rng, th, tw, cin, s1, channels=12 + 12 * (n % 3))
                    items.append(Item(c, p, CL_SHAPE, aux=(th << 8) | tw))
    return items


def build_kmask(rng):
    """K = 1..8 x all 16 tail masks x S8/S1 for seven shapes."""
    items = []
    shapes = [(8, 16), (1, 1), (3, 5), (8, 3), (2, 16), (5, 7), (7, 8)]
    for (th, tw) in shapes:
        for s1 in (0, 1):
            for kk in range(1, 9):
                for r in range(1, 17):
                    cin = 16 * (kk - 1) + r
                    c, p = synth_dense(rng, th, tw, cin, s1, channels=12 * (1 + ((kk + r) % 4)))
                    items.append(Item(c, p, CL_KMASK, aux=(th << 8) | tw))
    return items


def build_random(rng, count):
    """Random legal DENSE commands: shape, K, mask, layout, channel count, group,
    format, plane size / tile origin, full random identity."""
    items = []
    for _ in range(count):
        th, tw = rng.randint(1, 8), rng.randint(1, 16)
        cin = rng.randint(1, 128)
        s1 = rng.getrandbits(1)
        channels = rng.randint(1, 128)
        group = rng.randrange(channel_groups(channels))
        fmt = rng.getrandbits(1)
        ty, tx = rng.randint(0, 40), rng.randint(0, 60)
        height, width = ty + th + rng.randint(0, 20), tx + tw + rng.randint(0, 30)
        c, p = synth_dense(rng, th, tw, cin, s1, channels, group, fmt, height, width, ty, tx)
        items.append(Item(c, p, CL_RAND, aux=(th << 8) | tw))
    return items


def build_formula_probe(rng):
    """DUT-only FORMULA PROBE (informational, never counted as an error): DENSE commands whose
    plane_words / last_k_mask lie outside what a legal DENSE tile can produce (the canonical parent
    rejects such records), so the depth fields of the plan record (word[11:10]), the high bits of
    the word pointers and the 'a' half gating (tail[7:0]==0) are exercised against the Plan 3.12.4
    formulas, which the Python model evaluates with the proof's plane_words / words_row and the
    command's last_k_mask exactly as written."""
    items = []
    for (th, tw, s1) in ((2, 3, 0), (8, 16, 0), (1, 1, 0), (4, 16, 1), (3, 5, 0)):
        for kblk in (1, 2, 3, 8):
            if th * tw * kblk > 1024:
                continue
            for words in (100, 255, 256, 511, 700, 1023, 1500, 2047, 4095):
                c, pr = synth_dense(rng, th, tw, 16 * kblk, s1, 24)
                pr = putf(pr, P_PLANEWORDS, words)
                items.append(Item(c, pr, CL_PROBE, F_DUTONLY, SCN_FORMULA))
    for mask in (0xFF00, 0xFFFE, 0x0100, 0x0F00, 0xFFF0, 0x8000, 0x00FF, 0x7FFF):
        for kblk in (1, 2, 5):
            c, pr = synth_dense(rng, 3, 4, 16 * kblk, 0, 24)
            c = putf(c, C_LASTK, mask)
            items.append(Item(c, pr, CL_PROBE, F_DUTONLY, SCN_FORMULA))
    return items


def build_directed(rng, real):
    """Directed protocol items: each runs a scenario of tb_p10_parent.v."""
    items = []

    def first_dense(node):
        for it in real:
            if it.aux == node and (it.flags & F_TEMPLATE) and (it.flags & F_DENSE):
                return it
        raise KeyError(node)

    t_k1 = first_dense(2)     # DENSE, K=1, 8x16
    t_s1 = first_dense(10)    # DENSE S1, K=4
    t_k2 = first_dense(46)    # DENSE head, K=2, mask 0x00FF, S32 output
    big, bigp = synth_dense(rng, 8, 16, 128, 0, 24)                   # 1024 records
    bigs, bigsp = synth_dense(rng, 8, 16, 128, 1, 24)                 # 1024 records, S1
    odd, oddp = synth_dense(rng, 5, 7, 45, 0, 12)                     # K=3, mask 0x1FFF
    one, onep = synth_dense(rng, 1, 1, 1, 0, 1)                       # single record
    def D(cls_item, scn, extra=0):
        return Item(cls_item.cmd, cls_item.proof, CL_DIR, cls_item.flags & (F_TEMPLATE | F_LASTTILE | F_LASTGROUP),
                    scn, extra)
    def S(cmd, proof, scn, extra=0):
        return Item(cmd, proof, CL_DIR, 0, scn, extra)
    # back-to-back and ready-always baseline (the plain protocol)
    for it in (t_k1, t_s1, t_k2):
        items.append(D(it, SCN_NORMAL))
    items.append(S(big, bigp, SCN_NORMAL))
    items.append(S(bigs, bigsp, SCN_NORMAL))
    items.append(S(one, onep, SCN_NORMAL))
    items.append(S(odd, oddp, SCN_NORMAL))
    # long stalls on cmd_ready / plan_ready
    for it in (t_k1, t_s1):
        items.append(D(it, SCN_LONGSTALL))
    items.append(S(odd, oddp, SCN_LONGSTALL))
    # conv_plan_ready stuck high (ready before valid, ready while no record is offered)
    for it in (t_k1, t_s1, t_k2):
        items.append(D(it, SCN_READYHIGH))
    for s_cmd, s_proof in ((one, onep), (odd, oddp)):
        items.append(S(s_cmd, s_proof, SCN_READYHIGH))
    # done held (done_ready low) and very fast done
    for it in (t_k1, t_k2):
        items.append(D(it, SCN_DONESTALL))
    for rep in range(4):
        for s_cmd, s_proof in ((one, onep), (odd, oddp)):
            items.append(S(s_cmd, s_proof, SCN_FASTDONE))
    # reset at every phase (each runs on both parents)
    for scn in (SCN_RST_CMD, SCN_RST_PLAN, SCN_RST_DONE, SCN_RST_RET):
        for it in (t_k1, t_s1, t_k2):
            items.append(D(it, scn))
        items.append(S(one, onep, scn))
        items.append(S(odd, oddp, scn))
    # reduced-parent-only protocol items
    for it in (t_k1, t_s1, t_k2):
        items.append(Item(it.cmd, it.proof, CL_DIR, it.flags | F_DUTONLY, SCN_PULSE))
        items.append(Item(it.cmd, it.proof, CL_DIR, it.flags | F_DUTONLY, SCN_HOLD))
        items.append(Item(it.cmd, it.proof, CL_DIR, it.flags | F_DUTONLY, SCN_EARLYREL))
        items.append(Item(it.cmd, it.proof, CL_DIR, it.flags | F_DUTONLY, SCN_FAULT))
    for it in (t_k1, t_s1, t_k2):
        items.append(Item(it.cmd, it.proof, CL_DIR, it.flags | F_DUTONLY, SCN_SPURIOUS))
    for cmd, proof in ((one, onep), (odd, oddp)):
        items.append(Item(cmd, proof, CL_DIR, F_DUTONLY, SCN_SPURIOUS))
    for it in (t_k1, t_k2):
        items.append(Item(it.cmd, it.proof, CL_DIR, it.flags | F_DUTONLY, SCN_RELEARLY))
    items.append(Item(odd, oddp, CL_DIR, F_DUTONLY, SCN_RELEARLY))
    for cmd, proof in ((one, onep), (odd, oddp), (big, bigp)):
        items.append(Item(cmd, proof, CL_DIR, F_DUTONLY, SCN_PULSE))
        items.append(Item(cmd, proof, CL_DIR, F_DUTONLY, SCN_HOLD))
        items.append(Item(cmd, proof, CL_DIR, F_DUTONLY, SCN_EARLYREL))
    return items


# ------------------------------------------------------------------ writers
def write_set(out_dir, name, items, log):
    recs_all = []
    counts = []
    for it in items:
        r = expected_plan(it.cmd, it.proof)
        model_selfcheck(it.cmd, it.proof, r)
        assert len(r) < 65536
        recs_all.extend(r)
        counts.append(len(r))
    assert len(recs_all) <= MAX_EXP_PER_SET, "%s: %d expected records exceed the TB window" % (name, len(recs_all))
    with open(os.path.join(out_dir, name + ".cmd.hex"), "w", encoding="ascii") as f:
        f.writelines(hexw(it.cmd, 3312) + "\n" for it in items)
    with open(os.path.join(out_dir, name + ".proof.hex"), "w", encoding="ascii") as f:
        f.writelines(hexw(it.proof, 2549) + "\n" for it in items)
    with open(os.path.join(out_dir, name + ".meta.hex"), "w", encoding="ascii") as f:
        for it, n in zip(items, counts):
            meta = n | (it.cls << 16) | (it.flags << 32) | (it.scn << 40) | (it.aux << 48)
            f.write(hexw(meta, 64) + "\n")
    with open(os.path.join(out_dir, name + ".exp.hex"), "w", encoding="ascii") as f:
        f.writelines(hexw(r, 285) + "\n" for r in recs_all)
    log("set %-8s items=%6d records=%8d" % (name, len(items), len(recs_all)))
    return counts


def split(items, limit_items=4000):
    return [items[i:i + limit_items] for i in range(0, len(items), limit_items)]


def cmd_gen(args):
    out = args.out
    os.makedirs(out, exist_ok=True)
    rng = random.Random(args.seed)
    G = import_generator(args.gen_dir)
    lines = []

    def log(s):
        print("P10PARENT-REF: " + s)
        lines.append(s)

    real = build_real(args.vec_dir)
    # legality oracle on every stimulus record
    for it in real:
        assert check_legal(G, it.cmd, it.proof), "real record rejected by the intrinsic mirrors"
    directed = build_directed(rng, real)
    shape = build_shape(rng)
    kmask = build_kmask(rng)
    rand = build_random(rng, args.rand_count)
    probe = build_formula_probe(random.Random(args.seed + 1))
    for grp in (directed, shape, kmask, rand):
        for it in grp:
            assert check_legal(G, it.cmd, it.proof), "synthetic record rejected by the intrinsic mirrors (cls %d)" % it.cls
    # the formula probe is deliberately outside the legal domain (DUT only): the mirrors must reject it for the
    # out-of-range plane_words items, which documents that the canonical parent is not a reference there
    n_illegal = sum(1 for it in probe if not check_legal(G, it.cmd, it.proof))
    log("formula probe: %d DUT-only items, %d of them rejected by the canonical intrinsic mirrors (out of contract)"
        % (len(probe), n_illegal))
    directed = directed + probe
    sets = [("dir", directed), ("real", real), ("shape", shape), ("kmask", kmask), ("rand", rand)]
    nset = 0
    cover = {}
    names = []
    for label, items in sets:
        for part, chunk in enumerate(split(items)):
            name = "set%d" % nset
            write_set(out, name, chunk, log)
            names.append((name, label))
            nset += 1
            for it in chunk:
                key = CL_NAMES[it.cls]
                cover[key] = cover.get(key, 0) + 1
    with open(os.path.join(out, "nsets.txt"), "w", encoding="ascii") as f:
        f.write("%d\n" % nset)
    with open(os.path.join(out, "setnames.txt"), "w", encoding="ascii") as f:
        for name, label in names:
            f.write("%s %s\n" % (name, label))
    # coverage summary of the stimulus
    allitems = [it for _, items in sets for it in items]
    dense = [it for it in allitems if it.flags & F_DENSE]
    shapes = set()
    kvals, masks, s1n = set(), set(), 0
    for it in dense:
        d = getf(it.cmd, C_DESC)
        shapes.add((getf(d, D_TH), getf(d, D_TW), getf(it.cmd, C_S1)))
        kvals.add(getf(it.cmd, C_KBLOCKS))
        masks.add(getf(it.cmd, C_LASTK))
        s1n += getf(it.cmd, C_S1)
    real_nodes = sorted({it.aux for it in real if it.cls in (CL_REAL_DENSE, CL_REAL_OTHER)})
    dense_nodes = sorted({it.aux for it in real if it.cls == CL_REAL_DENSE})
    log("coverage: items=%d (%s)" % (len(allitems), ", ".join("%s=%d" % kv for kv in sorted(cover.items()))))
    log("coverage: real conv nodes=%d (DENSE-kind nodes=%d), real commands=%d, NULL templates=%d"
        % (len(real_nodes), len(dense_nodes), sum(1 for it in real if it.cls != CL_NULL),
           sum(1 for it in real if it.cls == CL_NULL)))
    log("coverage: DENSE commands=%d, distinct (th,tw,s1)=%d, K values=%s, last_k_mask variants=%d, S1 commands=%d"
        % (len(dense), len(shapes), sorted(kvals), len(masks), s1n))
    with open(os.path.join(out, "coverage_py.txt"), "w", encoding="ascii") as f:
        f.write("\n".join(lines) + "\n")
    return 0


def cmd_selftest(_args):
    rng = random.Random(7)
    n = 0
    for th in range(1, 9):
        for tw in range(1, 17):
            for s1 in (0, 1):
                for cin in (1, 8, 9, 16, 17, 24, 33, 100, 128):
                    c, p = synth_dense(rng, th, tw, cin, s1)
                    r = expected_plan(c, p)
                    model_selfcheck(c, p, r)
                    n += len(r)
    # hand-computed record 1: 8x16 S8, cin=12 (K=1, tail 0x0FFF), plane_words 64,
    # pixel (py=1, px=3): index 19, pw = 1*8 + 1 = 9, word_a = 9, word_b = 73
    c, p = synth_dense(rng, 8, 16, 12, 0, 12)
    r = expected_plan(c, p)
    rec = r[1 * 16 + 3]
    assert bits(rec, 239, 224) == 19 and bits(rec, 267, 264) == 1
    assert bits(rec, 253, 244) == 9 and bits(rec, 263, 254) == 73
    assert bits(rec, 284, 269) == 0x0FFF and bits(rec, 268, 268) == 0
    # hand-computed record 2: 4x16 S1, cin=64 (K=4, tail 0xFFFF), words_row 1,
    # plane_words 4, pixel (py=2, px=13), k=3: index (2*16+13)*4+3 = 183,
    # pw = 2, word_a = 2*3*4+2 = 26, word_b = 30, selector = px = 13
    c, p = synth_dense(rng, 4, 16, 64, 1, 12)
    r = expected_plan(c, p)
    rec = r[(2 * 16 + 13) * 4 + 3]
    assert bits(rec, 239, 224) == 183 and bits(rec, 267, 264) == 13 and bits(rec, 268, 268) == 1
    assert bits(rec, 253, 244) == 26 and bits(rec, 263, 254) == 30 and bits(rec, 284, 269) == 0xFFFF
    # hand-computed record 3: partial mask 0x00FF (cin=24 -> K=2, last block has 8
    # live channels): the b-half of the last block is zeroed, the first block is not
    c, p = synth_dense(rng, 2, 3, 24, 0, 12)
    r = expected_plan(c, p)
    first_blk, last_blk = r[(1 * 3 + 2) * 2 + 0], r[(1 * 3 + 2) * 2 + 1]   # (py=1, px=2)
    assert bits(first_blk, 284, 269) == 0xFFFF and bits(last_blk, 284, 269) == 0x00FF
    assert bits(last_blk, 263, 254) == 0 and bits(last_blk, 243, 242) == 0
    # tile 2x3 S8: words_row 2, plane_words 4, pw = 1*2 + (2>>1) = 3
    assert bits(last_blk, 253, 244) == 2 * 1 * 4 + 3 and bits(first_blk, 263, 254) == 3 + 4
    print("P10PARENT-REF: selftest PASS (%d model records cross-checked)" % n)
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    g = sub.add_parser("gen")
    g.add_argument("--vec-dir", required=True)
    g.add_argument("--out", required=True)
    g.add_argument("--seed", type=int, default=20261111)
    g.add_argument("--rand-count", type=int, default=800)
    g.add_argument("--gen-dir", default=None)
    g.set_defaults(fn=cmd_gen)
    s = sub.add_parser("selftest")
    s.set_defaults(fn=cmd_selftest)
    args = ap.parse_args()
    return args.fn(args)


if __name__ == "__main__":
    sys.exit(main())
