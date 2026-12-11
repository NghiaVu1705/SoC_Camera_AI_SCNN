#!/usr/bin/env python3
"""Stimulus generator of the canonical conv-flow harness (Verification plan VC-01b).

Builds, for one synthetic layer, everything an integration layer has to drive into the
canonical modules, using the address maps reverse-engineered from the canonical RTL:
  * cmd.hex / proof.hex   (3312 / 2549 bit records, one line per command)
  * wt.hex                (LEGACY32 weight words, rows = G*K, 48 words/row)
  * src.hex               (source-hub LOAD beats: {ce32, row10 x32, data16 x32})
  * exp.hex               (expected out_write_record value, 384 bit per pixel)
  * manifest.hex          ([0]=ncmd, then per cmd: src offset, src beats, exp offset)
The expected values come from a plain conv reference on the un-packed tensors, so a PASS
proves the packing maps, not just self-consistency.

usage: gen_case.py <case> <outdir>      (env SPLIT=1: two byte-lane load beats per row;
                                         env EITS_FPGA_ROOT: package SoC_Camera_AI_FPGA)

Seams for the next steps of VC-01b (gen_real.py is the first user of all of them):
  * a command is a dict(g, ty, tx, th, tw, pool, reload[, edge8]); emit_case() accepts any
    list of them, so tile x group loops only have to build that list (TB_CAP gives the limits);
  * expected() takes any reference object with out(oc, y, x) -> int, so a golden-backed
    reference can replace the plain conv reference of Layer;
  * build_records() takes the numeric lanes of a group (bias, M, shift) explicitly, so they
    can come from shipped assets instead of the Layer tensors.
"""
import os
import random
import sys

# Package root: $EITS_FPGA_ROOT, else the SoC_Camera_AI_FPGA directory two levels above this file
# (Verification/canonical_flow/).
FPGA_ROOT = os.environ.get("EITS_FPGA_ROOT") or os.path.normpath(os.path.join(
    os.path.dirname(os.path.abspath(__file__)), "..", ".."))
TOOLS = os.path.join(FPGA_ROOT, "src", "rtl_p10", "tools")
sys.path.insert(0, TOOLS)
sys.dont_write_bytecode = True
import gen_p10_records as G  # noqa: E402

put, bits = G.put, G.bits
DENSE, DW, STEM, OCR = 0, 1, 2, 3

# Depth of the stimulus memories declared in tb_flow.v; emit_case() refuses to write more.
TB_CAP = dict(manifest=64, cmd=16, wt=24576, src=8192, exp=4096)


def s8(v):
    return v & 0xFF


def requant(acc, m, sh, relu):
    prod = acc * m
    neg = prod < 0
    mag = -prod if neg else prod
    q = mag >> sh
    if sh > 0:
        rem = mag & ((1 << sh) - 1)
        half = 1 << (sh - 1)
        if rem > half or (rem == half and (q & 1)):
            q += 1
    r = -q if neg else q
    if relu and r < 0:
        return 0
    if r > 127:
        return 127
    if r < -128:
        return -128
    return r


class Layer:
    def __init__(self, rng, kind, cin, cout, in_h, in_w, kh, kw, sh, sw,
                 pt, pb, pl, pr, relu, gray=False, fmt=0, packed=False):
        self.kind, self.cin, self.cout = kind, cin, cout
        self.in_h, self.in_w = in_h, in_w
        self.kh, self.kw, self.sh, self.sw = kh, kw, sh, sw
        self.pt, self.pb, self.pl, self.pr = pt, pb, pl, pr
        self.relu, self.gray, self.fmt = relu, gray, fmt
        self.packed = packed
        self.out_h = ((in_h + pt + pb - kh) >> (1 if sh == 2 else 0)) + 1
        self.out_w = ((in_w + pl + pr - kw) >> (1 if sw == 2 else 0)) + 1
        lo, hi = (0, 1) if packed else (-128, 127)
        self.X = [[[rng.randint(lo, hi) for _ in range(in_w)]
                   for _ in range(in_h)] for _ in range(cin)]
        if kind == DW:
            self.terms = 9
            self.W = [[[rng.randint(-128, 127) for _ in range(3)]
                       for _ in range(3)] for _ in range(cout)]
        else:
            self.terms = cin * kh * kw
            self.W = [[[[rng.randint(-128, 127) for _ in range(kw)]
                        for _ in range(kh)] for _ in range(cin)]
                      for _ in range(cout)]
        self.K = (self.terms + 15) // 16
        self.G = (cout + 11) // 12
        self.bias = [rng.randint(-20000, 20000) for _ in range(cout)]
        self.M = [rng.randint(1 << 19, (1 << 21) - 1) for _ in range(cout)]
        # keep the S8 result well spread: |acc| ~ terms * 5e3
        base_sh = 29 + max(0, (self.terms).bit_length() - 4)
        self.SH = [rng.randint(base_sh - 2, base_sh + 1) for _ in range(cout)]

    def x(self, c, y, xx):
        if y < 0 or xx < 0 or y >= self.in_h or xx >= self.in_w:
            return 0
        return self.X[c][y][xx]

    def flat_weight(self, oc, t):
        if t >= self.terms:
            return 0
        if self.kind == DW:
            return self.W[oc][t // 3][t % 3]
        per = self.kh * self.kw
        ic, r = divmod(t, per)
        return self.W[oc][ic][r // self.kw][r % self.kw]

    def acc(self, oc, oy, ox):
        a = self.bias[oc]
        if self.kind == DW:
            for ky in range(3):
                for kx in range(3):
                    a += (self.x(oc, oy * self.sh + ky - self.pt,
                                 ox * self.sw + kx - self.pl)
                          * self.W[oc][ky][kx])
        else:
            for ic in range(self.cin):
                for ky in range(self.kh):
                    for kx in range(self.kw):
                        a += (self.x(ic, oy * self.sh + ky - self.pt,
                                     ox * self.sw + kx - self.pl)
                              * self.W[oc][ic][ky][kx])
        return a

    def out(self, oc, oy, ox):
        a = self.acc(oc, oy, ox)
        if self.fmt == 1:
            return a
        return requant(a, self.M[oc], self.SH[oc], self.relu)

    # ---- weight bank image: row = g*K + k, 12 PE x 16 taps -------------
    def weight_words(self):
        words = []
        for g in range(self.G):
            for k in range(self.K):
                for pe in range(12):
                    oc = 12 * g + pe
                    taps = [self.flat_weight(oc, 16 * k + j) if oc < self.cout
                            else 0 for j in range(16)]
                    for bank in range(4):
                        w = 0
                        for b in range(4):
                            w |= s8(taps[bank * 4 + b]) << (8 * b)
                        words.append(w)
        return words

    def group_lanes(self, g):
        """(bias, M, shift) of the 12 lanes of group g as taken from the Layer tensors;
        lanes beyond cout are zero."""
        base = 12 * g
        lanes = [(self.bias[base + i], self.M[base + i], self.SH[base + i])
                 if base + i < self.cout else (0, 0, 0) for i in range(12)]
        return tuple(list(t) for t in zip(*lanes))

    # ---- source pool image for ONE tile (and, for DW, one group) -------
    def src_image(self, g, ty, tx, th, tw):
        img = {}

        def wr(unit, row, lane, val):
            assert 0 <= unit < 32 and 0 <= row < 1024, (unit, row)
            w = img.get((unit, row), 0)
            w = (w & ~(0xFF << (8 * lane))) | (s8(val) << (8 * lane))
            img[(unit, row)] = w

        oy0 = ty * self.sh - self.pt
        ox0 = tx * self.sw - self.pl
        hp = (th - 1) * self.sh + self.kh
        wp = (tw - 1) * self.sw + self.kw
        ww = (wp + 1) // 2
        if self.kind == DENSE and self.packed:
            ww16 = (wp + 15) // 16
            plane = hp * ww16
            for c in range(self.cin):
                for py in range(hp):
                    for px in range(wp):
                        word = (c // 8) * plane + py * ww16 + (px >> 4)
                        key = ((c % 8) * 4 + (word >> 10), word & 1023)
                        img[key] = img.get(key, 0) | (
                            self.x(c, oy0 + py, ox0 + px) << (px & 15))
        elif self.kind == DENSE:
            plane = hp * ww
            for c in range(self.cin):
                for py in range(hp):
                    for px in range(wp):
                        word = (c // 8) * plane + py * ww + (px >> 1)
                        wr((c % 8) * 4 + (word >> 10), word & 1023, px & 1,
                           self.x(c, oy0 + py, ox0 + px))
        elif self.kind == DW:
            for lane in range(12):
                c = 12 * g + lane
                if c >= self.cout:
                    continue
                for ys in range(hp):
                    for xs in range(wp):
                        wr(2 * lane + (ys & 1), (ys >> 1) * ww + (xs >> 1),
                           xs & 1, self.x(c, oy0 + ys, ox0 + xs))
        elif self.kind == STEM:
            assert hp == 17 and wp == 33
            for c in range(self.cin):
                for ys in range(17):
                    for xs in range(33):
                        wr(4 * c, ys * 17 + (xs >> 1), xs & 1,
                           self.x(c, oy0 + ys, ox0 + xs))
        else:
            assert hp == 1
            for c in range(self.cin):
                for xs in range(wp):
                    wr(4 * (c % 8), (c // 8) * ww + (xs >> 1), xs & 1,
                       self.x(c, oy0, ox0 + xs))
        return img


def beats_from_image(img, split):
    """One LOAD beat per distinct row; every CE'd unit writes a full word.
    split: two beats per row, byte lane 0 then byte lane 1 (the other byte of the data
    bus carries garbage to prove the byte-enable map)."""
    by_row = {}
    for (unit, row), w in img.items():
        by_row.setdefault(row, {})[unit] = w
    out = []
    for row in sorted(by_row):
        for be in ((1, 2) if split else (3,)):
            ce = 0
            rows = 0
            data = 0
            for unit, w in by_row[row].items():
                if be == 1:
                    w = (w & 0x00FF) | 0xA500
                elif be == 2:
                    w = (w & 0xFF00) | 0x005A
                ce |= 1 << unit
                rows |= row << (10 * unit)
                data |= w << (16 * unit)
            out.append((be << 864) | (ce << 832) | (rows << 512) | data)
    return out


def build_records(L, ident, g, ty, tx, th, tw, pool, node=1, edge8=False, lanes=None):
    """Command (3312 bit) and proof (2549 bit) record of one (group, tile).
    lanes: (bias, M, shift) lists of the 12 lanes of group g (default: from the Layer);
    bias is a signed int, M/shift are the raw U24/U6 values."""
    C, H, W = L.cout, L.out_h, L.out_w
    base = 12 * g
    mask = G.prefix_mask(min(12, C - base))
    kind = L.kind
    kb = L.K
    cin = L.cin
    if lanes is None:
        lanes = L.group_lanes(g)
    lane_bias, lane_m, lane_sh = lanes
    if kind == DW:
        cin, tail = C, 0x01FF
    elif kind == STEM:
        tail = 0x01FF if L.gray else 0x07FF
    elif kind == OCR:
        tail = 0xFFFF
    else:
        low = cin & 15
        tail = 0xFFFF if low == 0 else (1 << low) - 1
    d = 0
    d = put(d, 334, 303, ident["drain_base"])
    d = put(d, 302, 271, ident["destination"])
    d = put(d, 270, 239, ident["context"])
    d = put(d, 238, 227, mask)
    d = put(d, 226, 225, L.fmt)
    d = put(d, 224, 216, th * tw)
    d = put(d, 215, 200, H * W)
    d = put(d, 199, 184, tw)
    d = put(d, 183, 168, th)
    d = put(d, 167, 152, tx)
    d = put(d, 151, 136, ty)
    d = put(d, 135, 120, W)
    d = put(d, 119, 104, H)
    d = put(d, 103, 88, base)
    d = put(d, 87, 72, C)
    ref = G.make_reference_bundle(ident, ident["output_corr"])
    c = 0
    c = put(c, 63, 0, ident["job"])
    c = put(c, 95, 64, ident["plan_base"])
    c = put(c, 607, 96, ref)
    c = put(c, 614, 608, 0x77)
    c = put(c, 615, 615, 1)
    c = put(c, 871, 616, ident["digest_a"])
    c = put(c, 1127, 872, ident["digest_b"])
    c = put(c, 1383, 1128, ident["digest_c"])
    c = put(c, 1447, 1384, ident["numeric_lease"])
    c = put(c, 1479, 1448, ident["numeric_tag"])
    c = put(c, 1511, 1480, ident["release_tag"])
    c = put(c, 1575, 1512, ident["source_lease"])
    c = put(c, 1639, 1576, ident["weight_lease"])
    c = put(c, 1671, 1640, ident["weight_corr_a"])
    c = put(c, 1703, 1672, ident["weight_corr_b"])
    rows = L.G * kb
    c = put(c, 1713, 1704, rows)
    c = put(c, 1723, 1714, g * kb)
    c = put(c, 1739, 1724, cin)
    c = put(c, 1746, 1740, kb)
    c = put(c, 1762, 1747, tail)
    c = put(c, 1763, 1763, pool)
    c = put(c, 1827, 1764, ident["source_generation"] + pool)
    c = put(c, 1859, 1828, ident["source_corr"])
    c = put(c, 1861, 1860, kind)
    c = put(c, 1893, 1862, 0 if kind == DENSE else 0x15000000 + node * 0x10000)
    if kind == DW:
        c = put(c, 1894, 1894, 1 if L.sh == 2 else 0)
        c = put(c, 1895, 1895, 1 if L.sw == 2 else 0)
    elif kind == STEM:
        c = put(c, 1896, 1896, 1 if L.gray else 0)
    elif kind == OCR:
        c = put(c, 1897, 1897, 1 if edge8 else 0)
    elif L.packed:
        c = put(c, 1898, 1898, 1)
    c = put(c, 1930, 1899, 0x11000000 + node * 0x10000)
    c = put(c, 1962, 1931, 0x12000000 + node * 0x10000)
    c = put(c, 1994, 1963, 0x13000000 + node * 0x10000)
    c = put(c, 2026, 1995, 0x14000000 + node * 0x10000 if kind == DENSE else 0)
    c = put(c, 2058, 2027, ident["context"])
    c = put(c, 2090, 2059, ident["destination"])
    c = put(c, 2092, 2091, L.fmt)
    c = put(c, 2156, 2093, ident["output_lease"])
    c = put(c, 2188, 2157, ident["output_claim"])
    c = put(c, 2220, 2189, ident["output_corr"])
    c = put(c, 2555, 2221, d)
    for lane in range(12):
        oc = base + lane
        if oc >= C:
            continue
        c = put(c, 2556 + 32 * lane + 31, 2556 + 32 * lane, lane_bias[lane])
        if L.fmt == 0:
            c = put(c, 2940 + 24 * lane + 23, 2940 + 24 * lane, lane_m[lane])
            c = put(c, 3228 + 6 * lane + 5, 3228 + 6 * lane, lane_sh[lane])
            c = put(c, 3300 + lane, 3300 + lane, 1 if L.relu else 0)

    if kind == DENSE:
        layout, mat, mat_live, pbase = (1 if L.packed else 0), cin, cin, 0
    elif kind == DW:
        layout, mat, pbase = 2, 12, base
        mat_live = min(12, C - base)
    elif kind == STEM:
        layout = 4 if L.gray else 3
        mat = mat_live = 1 if L.gray else 3
        pbase = 0
    else:
        layout, mat, mat_live, pbase = (6 if edge8 else 5), 128, 128, 0
    patch_h = (th - 1) * L.sh + L.kh
    patch_w = (tw - 1) * L.sw + L.kw
    words_row = ((patch_w + 15) >> 4) if layout == 1 else ((patch_w + 1) >> 1)
    plane_words = patch_h * words_row
    p = 0
    p = put(p, 7, 0, 1)
    p = put(p, 103, 72, ident["plan_base"])
    p = put(p, 167, 104, ident["job"])
    p = put(p, 679, 168, bits(c, 607, 96))
    p = put(p, 686, 680, 0x77)
    p = put(p, 687, 687, 1)
    p = put(p, 943, 688, bits(c, 871, 616))
    p = put(p, 1199, 944, bits(c, 1127, 872))
    p = put(p, 1455, 1200, bits(c, 1383, 1128))
    p = put(p, 1463, 1456, bits(d, 7, 0))
    p = put(p, 1479, 1464, bits(d, 23, 8))
    p = put(p, 1511, 1480, bits(d, 71, 40))
    p = put(p, 1527, 1512, bits(d, 39, 24))
    p = put(p, 1559, 1544, cin)
    p = put(p, 1575, 1560, L.in_h)
    p = put(p, 1591, 1576, L.in_w)
    p = put(p, 1594, 1592, L.kh)
    p = put(p, 1597, 1595, L.kw)
    p = put(p, 1599, 1598, L.sh)
    p = put(p, 1601, 1600, L.sw)
    p = put(p, 1604, 1602, L.pt)
    p = put(p, 1607, 1605, L.pb)
    p = put(p, 1610, 1608, L.pl)
    p = put(p, 1613, 1611, L.pr)
    p = put(p, 1621, 1614, mat)
    p = put(p, 1629, 1622, mat_live)
    p = put(p, 1645, 1630, pbase)
    p = put(p, 1661, 1646, (ty * L.sh - L.pt) & 0xFFFF)
    p = put(p, 1677, 1662, (tx * L.sw - L.pl) & 0xFFFF)
    p = put(p, 1680, 1678, layout)
    p = put(p, 1686, 1681, patch_h)
    p = put(p, 1692, 1687, patch_w)
    p = put(p, 1697, 1693, words_row)
    p = put(p, 1710, 1698, plane_words)
    p = put(p, 1727, 1711, mat * plane_words)
    p = put(p, 1744, 1728, mat * plane_words)
    p = put(p, 1745, 1745, pool)
    p = put(p, 1809, 1746, bits(c, 1827, 1764))
    p = put(p, 1841, 1810, bits(c, 1859, 1828))
    p = put(p, 1881, 1874, 0xFF)
    p = put(p, 1945, 1882, bits(c, 1575, 1512))
    p = put(p, 2009, 1946, bits(c, 1639, 1576))
    p = put(p, 2041, 2010, bits(c, 1671, 1640))
    p = put(p, 2073, 2042, bits(c, 1703, 1672))
    p = put(p, 2083, 2074, rows)
    p = put(p, 2100, 2084, 48 * rows)
    p = put(p, 2117, 2101, 48 * rows)
    p = put(p, 2189, 2182, 0xFF)
    p = put(p, 2253, 2190, bits(c, 1447, 1384))
    p = put(p, 2285, 2254, bits(c, 1479, 1448))
    p = put(p, 2317, 2286, bits(c, 1511, 1480))
    p = put(p, 2349, 2318, bits(c, 2058, 2027))
    p = put(p, 2381, 2350, bits(c, 2090, 2059))
    p = put(p, 2383, 2382, L.fmt)
    p = put(p, 2447, 2384, bits(c, 2156, 2093))
    p = put(p, 2479, 2448, bits(c, 2188, 2157))
    p = put(p, 2511, 2480, bits(c, 2220, 2189))
    p = put(p, 2545, 2544, 3)
    p = put(p, 2548, 2546, 7)
    assert not G.command_intrinsic_bad(c), "command_intrinsic_bad"
    assert not G.proof_binding_bad(p, c), "proof_binding_bad"
    assert not G.proof_intrinsic_bad(p, c), "proof_intrinsic_bad"
    return c, p


def expected(ref, cout, g, ty, tx, th, tw):
    """Per pixel (raster order inside the tile) the 12 S32 lanes of group g packed LSB first
    (lanes beyond cout are 0). ref: any object with out(oc, y, x) -> int, e.g. a Layer."""
    out = []
    for py in range(th):
        for px in range(tw):
            v = 0
            for lane in range(12):
                oc = 12 * g + lane
                if oc < cout:
                    v |= (ref.out(oc, ty + py, tx + px) & 0xFFFFFFFF) << (32 * lane)
            out.append(v)
    return out


def emit_case(outdir, L, cmds, ident, wt=None, group_lanes=None, split=None):
    """Write manifest.hex, cmd.hex, proof.hex, wt.hex, src.hex and exp.hex of one case.
    cmds: list of dict(g, ty, tx, th, tw, pool, reload[, edge8]).
    wt: LEGACY32 weight words (default: packed from the Layer tensors).
    group_lanes: optional g -> (bias, M, shift) lists carried by the command of group g.
    split: byte-lane load beats (default: env SPLIT=1).
    Returns dict(src_beats=..., exp_pixels=..., exp_lines=[hex line per expected pixel])."""
    if split is None:
        split = os.environ.get("SPLIT") == "1"
    manifest = [len(cmds)]
    cmd_lines, proof_lines, src_lines, exp_lines = [], [], [], []
    for cd in cmds:
        c, p = build_records(L, ident, cd["g"], cd["ty"], cd["tx"], cd["th"], cd["tw"],
                             cd["pool"], edge8=cd.get("edge8", False),
                             lanes=group_lanes(cd["g"]) if group_lanes else None)
        cmd_lines.append("%0828x" % c)
        proof_lines.append("%0638x" % p)
        src_off, nb = len(src_lines), 0
        if cd["reload"]:
            beats = beats_from_image(
                L.src_image(cd["g"], cd["ty"], cd["tx"], cd["th"], cd["tw"]), split)
            nb = len(beats)
            src_lines += ["%0218x" % b for b in beats]
        manifest += [src_off, nb, len(exp_lines)]
        exp_lines += ["%096x" % v for v in
                      expected(L, L.cout, cd["g"], cd["ty"], cd["tx"], cd["th"], cd["tw"])]
    if wt is None:
        wt = L.weight_words()
    assert len(wt) == 48 * L.G * L.K, (len(wt), L.G, L.K)
    for name, have in (("manifest", len(manifest)), ("cmd", len(cmds)), ("wt", len(wt)),
                       ("src", len(src_lines)), ("exp", len(exp_lines))):
        assert have <= TB_CAP[name], "%s needs %d entries, tb_flow.v holds %d" % (
            name, have, TB_CAP[name])

    def dump(fn, lines):
        with open(os.path.join(outdir, fn), "w") as f:
            f.write("\n".join(lines) + "\n")

    os.makedirs(outdir, exist_ok=True)
    dump("manifest.hex", ["%08x" % v for v in manifest])
    dump("cmd.hex", cmd_lines)
    dump("proof.hex", proof_lines)
    dump("wt.hex", ["%08x" % w for w in wt])
    dump("src.hex", src_lines if src_lines else ["0"])
    dump("exp.hex", exp_lines)
    return dict(src_beats=len(src_lines), exp_pixels=len(exp_lines), exp_lines=exp_lines)


CASES = {}


def case(fn):
    CASES[fn.__name__] = fn
    return fn


# each case returns (Layer, [commands]); command = dict(g, ty, tx, th, tw,
# pool, reload, edge8)
@case
def dense(rng):
    L = Layer(rng, DENSE, 40, 20, 13, 27, 1, 1, 1, 1, 0, 0, 0, 0, relu=True)
    return L, [dict(g=0, ty=0, tx=0, th=8, tw=16, pool=0, reload=True),
               dict(g=1, ty=0, tx=0, th=8, tw=16, pool=0, reload=False),
               dict(g=1, ty=8, tx=16, th=5, tw=11, pool=1, reload=True),
               dict(g=0, ty=8, tx=16, th=5, tw=11, pool=1, reload=False)]


@case
def dense128(rng):
    L = Layer(rng, DENSE, 128, 12, 8, 16, 1, 1, 1, 1, 0, 0, 0, 0, relu=False)
    return L, [dict(g=0, ty=0, tx=0, th=8, tw=16, pool=1, reload=True)]


@case
def dense_raw(rng):
    L = Layer(rng, DENSE, 48, 8, 8, 16, 1, 1, 1, 1, 0, 0, 0, 0, relu=False,
              fmt=1)
    return L, [dict(g=0, ty=0, tx=0, th=8, tw=16, pool=0, reload=True)]


@case
def dense_s1(rng):
    # spike-projection style: packed S1 source (layout 1), cin 64, K 4
    L = Layer(rng, DENSE, 64, 24, 8, 27, 1, 1, 1, 1, 0, 0, 0, 0, relu=False,
              packed=True)
    L.bias = [rng.randint(-300, 300) for _ in range(L.cout)]
    L.SH = [rng.randint(22, 24) for _ in range(L.cout)]
    return L, [dict(g=1, ty=0, tx=0, th=8, tw=16, pool=0, reload=True),
               dict(g=0, ty=0, tx=16, th=8, tw=11, pool=1, reload=True)]


@case
def dw_s1(rng):
    L = Layer(rng, DW, 20, 20, 16, 32, 3, 3, 1, 1, 1, 1, 1, 1, relu=True)
    return L, [dict(g=1, ty=8, tx=16, th=8, tw=16, pool=0, reload=True),
               dict(g=0, ty=0, tx=0, th=8, tw=16, pool=1, reload=True)]


@case
def dw_s2(rng):
    L = Layer(rng, DW, 12, 12, 32, 64, 3, 3, 2, 2, 1, 1, 1, 1, relu=True)
    return L, [dict(g=0, ty=8, tx=16, th=8, tw=16, pool=0, reload=True),
               dict(g=0, ty=0, tx=0, th=8, tw=16, pool=1, reload=True)]


@case
def dw_s21(rng):
    # OCR-style depthwise, stride (2,1)
    L = Layer(rng, DW, 12, 12, 8, 40, 3, 3, 2, 1, 1, 1, 1, 1, relu=True)
    return L, [dict(g=0, ty=0, tx=16, th=4, tw=16, pool=0, reload=True),
               dict(g=0, ty=0, tx=32, th=4, tw=8, pool=1, reload=True)]


@case
def stem(rng):
    L = Layer(rng, STEM, 3, 16, 48, 96, 3, 3, 2, 2, 1, 1, 1, 1, relu=True)
    return L, [dict(g=0, ty=0, tx=0, th=8, tw=16, pool=0, reload=True),
               dict(g=1, ty=0, tx=0, th=8, tw=16, pool=0, reload=False),
               dict(g=0, ty=16, tx=32, th=8, tw=16, pool=1, reload=True)]


@case
def stem_gray(rng):
    L = Layer(rng, STEM, 1, 12, 32, 64, 3, 3, 2, 2, 1, 1, 1, 1, relu=True,
              gray=True)
    return L, [dict(g=0, ty=8, tx=16, th=8, tw=16, pool=0, reload=True)]


@case
def ocr(rng):
    L = Layer(rng, OCR, 128, 36, 1, 40, 1, 5, 1, 1, 0, 0, 2, 2, relu=True)
    return L, [dict(g=1, ty=0, tx=16, th=1, tw=16, pool=0, reload=True),
               dict(g=2, ty=0, tx=32, th=1, tw=8, pool=1, reload=True,
                    edge8=True),
               dict(g=0, ty=0, tx=0, th=1, tw=16, pool=0, reload=True)]


def main(argv):
    if len(argv) != 3 or argv[1] not in CASES:
        sys.exit("usage: gen_case.py <%s> <outdir>" % "|".join(sorted(CASES)))
    name, outdir = argv[1], argv[2]
    rng = random.Random(20261111 + sum(map(ord, name)))
    L, cmds = CASES[name](rng)
    ident = G.identity(G.sha256(("audit-" + name).encode()), 1)
    n = emit_case(outdir, L, cmds, ident)
    print("case %s: kind=%d cin=%d cout=%d G=%d K=%d rows=%d cmds=%d "
          "src_beats=%d exp_pixels=%d" % (name, L.kind, L.cin, L.cout, L.G,
                                          L.K, L.G * L.K, len(cmds),
                                          n["src_beats"], n["exp_pixels"]))


if __name__ == "__main__":
    main(sys.argv)
