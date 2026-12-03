#!/usr/bin/env python3
"""graph_ref_selftest.py - unit tests of the graph oracle (VN-10): no golden data needed.

What is proven here (every group of vectors counts one check per vector):
  * the vectorised requant / LIF kernels equal the existing scalar references
    (requant_scalar_reference.requant_s8, lif_scalar_reference.lif_step_s16) on random, edge and
    exact-tie vectors; ADD, MEAN36, MEAN2, UP2X equal independent pure-python formulas
    (MEAN36 / MEAN2 exhaustively over the S8 range);
  * the conv kernel equals a naive scalar convolution on random small layers of every class
    (dense 1x1, STEM RGB/gray, DW stride 1 / 2x2 / (2,1), OCR 1x5, S1) incl. asymmetric padding;
  * the tile grid / command order / lane groups follow Spec R-EX-04 (coverage exactly once,
    STEM 8x16, OCR 1x16 + 1x8, groups of 12, both orders are permutations), slicing and
    scattering invert each other, locate() finds every element, 384 bit words and S32 head payloads
    round-trip;
  * for ALL 70 conv nodes of the four models a command-by-command regeneration from the source
    patches (random and extreme stimuli) equals the whole-tensor kernel output and accumulator;
  * the packers invert their unpackers, a synthetic case written by write_case() is read back
    by golden_io, stimuli are deterministic, API errors are raised.
Last line: 'GRAPH_REF_SELFTEST: PASS checks=N errors=0'.
"""
import os
import sys
import tempfile
import shutil

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import graph_ref as gr                       # noqa: E402
import graph_ref_ops as ops                  # noqa: E402
import graph_ref_prog as prog                # noqa: E402
import graph_ref_tile as tl                  # noqa: E402
import requant_scalar_reference as RQ        # noqa: E402
import lif_scalar_reference as LF            # noqa: E402

np = ops.np


class Counter(prog.Check):
    """prog.Check plus batch accounting (one check per vector of a vector test)."""

    def batch(self, n, bad, what):
        self.checks += n
        if bad:
            self.errors += bad
            self.say("  FAIL: %s: %d of %d vectors differ" % (what, bad, n))


def rne_py(v, sh):
    """independent scalar RNE on the magnitude (python ints)."""
    if sh == 0:
        return v
    mag = -v if v < 0 else v
    q, r = divmod(mag, 1 << sh)
    half = 1 << (sh - 1)
    if r > half or (r == half and (q & 1)):
        q += 1
    return -q if v < 0 else q


def clamp(v, lo, hi):
    return lo if v < lo else hi if v > hi else v


# ---------------------------------------------------------------------------- requant / LIF
def t_requant(c):
    rs = np.random.RandomState(20261111)
    n = 60000
    third = n // 3
    acc = np.concatenate([
        rs.randint(-(1 << 31), 1 << 31, size=third, dtype=np.int64),
        rs.randint(-4096, 4096, size=third, dtype=np.int64),
        np.where(rs.randint(0, 2, size=n - 2 * third) == 1, 1, -1) *
        rs.randint(0, 64, size=n - 2 * third, dtype=np.int64) + np.where(
            rs.randint(0, 2, size=n - 2 * third) == 1, (1 << 31) - 64, -(1 << 31) + 64)])
    acc = np.clip(acc, -(1 << 31), (1 << 31) - 1)
    mult = np.where(rs.randint(0, 4, size=n) == 0, rs.randint(0, 17, size=n), rs.randint(0, 1 << 24, size=n))
    sh = rs.randint(0, 56, size=n)
    for relu in (False, True):
        out, st = ops.requant_s8(acc.reshape(n, 1), mult, sh, relu)
        out = out.reshape(n)
        bad = 0
        for i in range(n):
            want = RQ.requant_s8(int(acc[i]), int(mult[i]), int(sh[i]), relu=relu)
            if int(out[i]) != want:
                bad += 1
                if bad == 1:
                    c.say("  first requant diff: acc=%d M=%d sh=%d relu=%s got=%d want=%d"
                          % (acc[i], mult[i], sh[i], relu, out[i], want))
        c.batch(n, bad, "requant vs requant_scalar_reference (relu=%s)" % relu)
    # exact ties: acc odd, M = 2**(sh-1) (sh <= 24) and acc = odd << (sh-24), M = 2**23 beyond
    tie_acc, tie_m, tie_sh = [], [], []
    for sh_ in range(1, 25):
        for odd in range(-17, 18, 2):
            tie_acc.append(odd)
            tie_m.append(1 << (sh_ - 1))
            tie_sh.append(sh_)
    for sh_ in range(25, 55):
        for odd in (-3, -1, 1, 3):
            a = odd << (sh_ - 24)
            if -(1 << 31) <= a < (1 << 31):
                tie_acc.append(a)
                tie_m.append(1 << 23)
                tie_sh.append(sh_)
    ta = np.array(tie_acc, dtype=np.int64)
    tm = np.array(tie_m, dtype=np.int64)
    ts = np.array(tie_sh, dtype=np.int64)
    out, st = ops.requant_s8(ta.reshape(-1, 1), tm, ts, False)
    out = out.reshape(-1)
    bad = 0
    for i in range(len(ta)):
        prod = int(ta[i]) * int(tm[i])
        is_tie = prod != 0 and abs(prod) % (1 << int(ts[i])) == (1 << (int(ts[i]) - 1))
        want = RQ.requant_s8(int(ta[i]), int(tm[i]), int(ts[i]), relu=False)
        if not is_tie or int(out[i]) != want:
            bad += 1
    c.batch(len(ta), bad, "exact RNE ties (kernel == scalar, vector is a true tie)")
    c.ok(st["ties"] == len(ta), "tie counter counts %d ties (got %d)" % (len(ta), st["ties"]))
    # Spec table (RNE example table) and error / edge rows
    table = [(5, 1, 1, 0, 2), (3, 1, 1, 0, 2), (-5, 1, 1, 0, -2), (2, 1, 2, 0, 0), (6, 1, 2, 0, 2),
             (1000, 1, 0, 0, 127), (-1000, 1, 0, 0, -128), (-1000, 1, 0, 1, 0),
             ((1 << 31) - 1, (1 << 24) - 1, 0, 0, 127), (-(1 << 31), (1 << 24) - 1, 0, 0, -128),
             (0, 5, 3, 0, 0), (7, 0, 5, 0, 0)]
    for a, m, s, r, want in table:
        out, _ = ops.requant_s8(np.array([[a]], dtype=np.int64), [m], [s], bool(r))
        c.ok(int(out[0, 0]) == want, "Spec RNE row acc=%d M=%d sh=%d relu=%d -> %d (got %d)" % (a, m, s, r, want, out[0, 0]))
    out, st = ops.requant_s8(np.array([[5]], dtype=np.int64), [3], [56], False)
    c.ok(int(out[0, 0]) == 0 and st["shift_errors"] == 1, "shift 56 -> out 0 with an error (Spec row 5,3,56)")
    # stats of one tensor: clamp events and ReLU zeroing
    acc = np.array([[200, -200, 50, -50]], dtype=np.int64)
    out, st = ops.requant_s8(acc, [1], [0], False)
    c.ok(out.tolist() == [[127, -128, 50, -50]] and st["clamp_hi"] == 1 and st["clamp_lo"] == 1,
         "requant clamp statistics without ReLU")
    out, st = ops.requant_s8(acc, [1], [0], True)
    c.ok(out.tolist() == [[127, 0, 50, 0]] and st["clamp_hi"] == 1 and st["clamp_lo"] == 0
         and st["relu_zero"] == 2, "requant statistics with ReLU (zeroing is not a clamp event)")


def t_lif(c):
    rs = np.random.RandomState(20261112)
    n = 20000
    old = np.concatenate([rs.randint(-32768, 32768, size=n // 2), rs.randint(-64, 64, size=n // 4),
                          rs.choice([-32768, 32767, 0, 7, -7, 8, -8], size=n - n // 2 - n // 4)]).astype(np.int64)
    cur = np.concatenate([rs.randint(-128, 128, size=n // 2), rs.randint(-(1 << 31), 1 << 31, size=n // 4),
                          rs.randint(-40000, 40000, size=n - n // 2 - n // 4)]).astype(np.int64)
    thr = np.where(rs.randint(0, 2, size=n) == 0, rs.randint(1, 16, size=n), rs.randint(1, 32768, size=n)).astype(np.int64)
    for valid in (False, True):
        spike, new, st = ops.lif_step(cur.reshape(n, 1, 1), old.reshape(n, 1, 1), thr, valid)
        spike = spike.reshape(n)
        new = new.reshape(n)
        bad = 0
        nsat = 0
        for i in range(n):
            ns, sp, sat = LF.lif_step_s16(int(old[i]), int(cur[i]), int(thr[i]), state_valid=valid)
            nsat += 1 if sat else 0
            if int(new[i]) != ns or bool(spike[i]) != sp:
                bad += 1
        c.batch(n, bad, "LIF vs lif_scalar_reference (state_valid=%s)" % valid)
        c.ok(st["lif_sat"] == nsat, "LIF saturation counter %d == scalar %d" % (st["lif_sat"], nsat))
    # Spec: threshold 0 or >= 32768 is an error (no spike, state = clipped)
    sp, nw, st = ops.lif_step(np.array([[[100]]]), np.array([[[0]]]), [0], True)
    c.ok(int(sp[0, 0, 0]) == 0 and int(nw[0, 0, 0]) == 100 and st["thr_errors"] == 1, "LIF threshold 0 is an error")
    sp, nw, st = ops.lif_step(np.array([[[100]]]), np.array([[[0]]]), [32768], True)
    c.ok(int(sp[0, 0, 0]) == 0 and st["thr_errors"] == 1, "LIF threshold 32768 is an error")
    # old 0..7 are fixed points of the leak, negative old leaks towards 0 by the floor shift
    sp, nw, _ = ops.lif_step(np.zeros((8, 1, 1), dtype=np.int64), np.arange(8).reshape(8, 1, 1), [1000] * 8, True)
    c.ok(nw.reshape(8).tolist() == list(range(8)), "LIF old 0..7 is a fixed point")
    sp, nw, _ = ops.lif_step(np.zeros((1, 1, 1), dtype=np.int64), np.array([[[-1]]]), [10], True)
    c.ok(int(nw[0, 0, 0]) == 0, "LIF old=-1: -1 - (-1 >> 3) = 0")
    for bad_state in (np.array([[[40000]]]), np.array([[[-40000]]])):
        try:
            ops.lif_step(np.zeros((1, 1, 1), dtype=np.int64), bad_state, [10], True)
            c.ok(False, "LIF accepts a state outside S16")
        except ValueError:
            c.ok(True, "LIF rejects a state outside S16")


def t_add_mean_up(c):
    rs = np.random.RandomState(20261113)
    n = 20000
    a = rs.randint(-128, 128, size=(n, 1, 1)).astype(np.int64)
    b = rs.randint(-128, 128, size=(n, 1, 1)).astype(np.int64)
    ma = rs.randint(1, 1 << 24, size=n)
    mb = rs.randint(1, 1 << 24, size=n)
    sa = rs.randint(15, 30, size=n)
    sb = rs.randint(15, 30, size=n)
    out, st = ops.add_requant_align(a, b, ma, sa, mb, sb)
    bad = 0
    sat = 0
    for i in range(n):
        s = rne_py(int(a[i, 0, 0]) * int(ma[i]), int(sa[i])) + rne_py(int(b[i, 0, 0]) * int(mb[i]), int(sb[i]))
        sat += 1 if (s < -128 or s > 127) else 0
        if int(out[i, 0, 0]) != clamp(s, -128, 127):
            bad += 1
    c.batch(n, bad, "ADD vs scalar formula")
    c.ok(st["add_sat"] == sat and sat > 0, "ADD saturation counter %d == scalar %d" % (st["add_sat"], sat))
    # exact RNE ties in both legs (M = 2**(sh-1) makes every odd sample a tie)
    tn = 4000
    ts_a = rs.randint(1, 25, size=tn)
    ts_b = rs.randint(1, 25, size=tn)
    ta = (rs.randint(-64, 64, size=(tn, 1, 1)) * 2 + 1).astype(np.int64)
    tb = (rs.randint(-64, 64, size=(tn, 1, 1)) * 2 + 1).astype(np.int64)
    out, _ = ops.add_requant_align(ta, tb, 1 << (ts_a - 1), ts_a, 1 << (ts_b - 1), ts_b)
    bad = 0
    for i in range(tn):
        s = rne_py(int(ta[i, 0, 0]) << (int(ts_a[i]) - 1), int(ts_a[i])) + \
            rne_py(int(tb[i, 0, 0]) << (int(ts_b[i]) - 1), int(ts_b[i]))
        if int(out[i, 0, 0]) != clamp(s, -128, 127):
            bad += 1
    c.batch(tn, bad, "ADD legs with exact RNE ties vs scalar formula")
    # one clamp only: legs are NOT clamped individually (|leg| may exceed 127 while the sum stays in range)
    out, _ = ops.add_requant_align(np.array([[[100]]]), np.array([[[-100]]]), [1 << 20], [20], [1 << 20], [20])
    c.ok(int(out[0, 0, 0]) == 0, "ADD legs are not clamped individually (+100 and -100 give 0)")
    out, _ = ops.add_requant_align(np.array([[[127]]]), np.array([[[127]]]), [1 << 20], [20], [1 << 20], [20])
    c.ok(int(out[0, 0, 0]) == 127, "ADD saturates at 127")
    out, _ = ops.add_requant_align(np.array([[[-128]]]), np.array([[[-128]]]), [1 << 20], [20], [1 << 20], [20])
    c.ok(int(out[0, 0, 0]) == -128, "ADD saturates at -128")

    # MEAN36 over every possible sum of 36 non-negative S8 samples
    sums = np.arange(0, 36 * 127 + 1)
    x = np.zeros((len(sums), 6, 6), dtype=np.int64)
    flat = x.reshape(len(sums), 36)
    full, rem = np.divmod(sums, 127)
    for i in range(len(sums)):
        flat[i, :full[i]] = 127
        if full[i] < 36:
            flat[i, full[i]] = rem[i]
    out, st = ops.mean36(x)
    want = (sums + 18) // 36
    c.batch(len(sums), int(np.count_nonzero(out.reshape(-1) != want)),
            "MEAN36 == (sum+18)//36 for every sum 0..4572")
    c.ok(st["neg_lanes"] == 0, "MEAN36 sees no negative lane")
    c.ok(np.array_equal(flat.sum(axis=1), sums), "MEAN36 test tensors carry the intended sums")
    out, st = ops.mean36(-np.ones((1, 6, 6), dtype=np.int64))
    c.ok(st["neg_lanes"] == 36, "MEAN36 flags negative lanes")
    # MEAN2 over every pair of non-negative S8 samples
    pa, pb = np.meshgrid(np.arange(128), np.arange(128), indexing="ij")
    x = np.stack([pa.reshape(-1), pb.reshape(-1)], axis=1).reshape(-1, 2, 1).astype(np.int64)
    out, st = ops.mean2(x)
    want = (pa.reshape(-1) + pb.reshape(-1) + 1) // 2
    c.batch(len(want), int(np.count_nonzero(out.reshape(-1) != want)), "MEAN2 == (a+b+1)//2 for every pair")
    for bad_shape, fn in (((4, 5, 6), ops.mean36), ((4, 3, 6), ops.mean2)):
        try:
            fn(np.zeros(bad_shape, dtype=np.int64))
            c.ok(False, "%s accepts shape %r" % (fn.__name__, bad_shape))
        except ValueError:
            c.ok(True, "%s rejects shape %r" % (fn.__name__, bad_shape))
    # UP2X against nested loops
    t = rs.randint(-128, 128, size=(3, 5, 7)).astype(np.int64)
    u = ops.upsample2x(t)
    ok = u.shape == (3, 10, 14) and all(u[ci, y, x_] == t[ci, y // 2, x_ // 2]
                                        for ci in range(3) for y in range(10) for x_ in range(14))
    c.ok(ok, "UP2X copies every sample to a 2x2 block")


# ------------------------------------------------------------------------------------ conv
def naive_conv(x, w, bias, stride, pad, depthwise):
    cin, h, wd = x.shape
    cout, cg, kh, kw = w.shape
    sh, sw = stride
    pt, pb, pl, pr = pad
    oh = (h + pt + pb - kh) // sh + 1
    ow = (wd + pl + pr - kw) // sw + 1
    acc = [[[int(bias[o]) for _ in range(ow)] for _ in range(oh)] for o in range(cout)]
    for o in range(cout):
        chans = [o] if depthwise else range(cin)
        for y in range(oh):
            for xx in range(ow):
                a = int(bias[o])
                for ii, ic in enumerate(chans):
                    for ky in range(kh):
                        for kx in range(kw):
                            yy, x2 = y * sh + ky - pt, xx * sw + kx - pl
                            if 0 <= yy < h and 0 <= x2 < wd:
                                a += int(x[ic, yy, x2]) * int(w[o, ii, ky, kx])
                acc[o][y][xx] = a
    return np.array(acc, dtype=np.int64)


def t_conv(c):
    rs = np.random.RandomState(20261114)
    cfgs = [  # name, cin, cout, h, w, kh, kw, stride, pad, depthwise, spike
        ("dense1x1", 20, 17, 5, 7, 1, 1, (1, 1), (0, 0, 0, 0), False, False),
        ("dense1x1 on 1x1", 96, 3, 1, 1, 1, 1, (1, 1), (0, 0, 0, 0), False, False),
        ("stem RGB 3x3 s2", 3, 13, 11, 14, 3, 3, (2, 2), (1, 1, 1, 1), False, False),
        ("stem gray 3x3 s2", 1, 5, 12, 16, 3, 3, (2, 2), (1, 1, 1, 1), False, False),
        ("dw3 s1", 14, 14, 6, 9, 3, 3, (1, 1), (1, 1, 1, 1), True, False),
        ("dw3 s2x2 even", 13, 13, 8, 10, 3, 3, (2, 2), (1, 1, 1, 1), True, False),
        ("dw3 s2x2 odd", 6, 6, 9, 11, 3, 3, (2, 2), (1, 1, 1, 1), True, False),
        ("dw3 s(2,1)", 7, 7, 8, 11, 3, 3, (2, 1), (1, 1, 1, 1), True, False),
        ("ocr 1x5", 33, 14, 1, 9, 1, 5, (1, 1), (0, 0, 2, 2), False, False),
        ("asym pad 3x3", 4, 6, 7, 8, 3, 3, (1, 1), (2, 0, 1, 3), False, False),
        ("spike 1x1 (S1)", 64, 11, 3, 4, 1, 1, (1, 1), (0, 0, 0, 0), False, True),
    ]
    for name, cin, cout, h, w_, kh, kw, st, pad, dw, spike in cfgs:
        x = rs.randint(0, 2, size=(cin, h, w_)) if spike else rs.randint(-128, 128, size=(cin, h, w_))
        wt = rs.randint(-128, 128, size=(cout, 1 if dw else cin, kh, kw))
        b = rs.randint(-100000, 100000, size=cout)
        got = ops.conv_acc(x, wt, b, st, pad, dw)
        want = naive_conv(x, wt, b, st, pad, dw)
        c.ok(got.shape == want.shape and np.array_equal(got, want), "conv_acc == naive loops: %s" % name)
    # extreme operands: no wrap inside the int64 kernel, wrap_s32 + overflow flag
    x = np.full((4, 1, 1), 127, dtype=np.int64)
    wt = np.full((1, 4, 1, 1), 127, dtype=np.int64)
    acc = ops.conv_acc(x, wt, [(1 << 31) - 1], (1, 1), (0, 0, 0, 0), False)
    wrapped, st = ops.acc_stats(acc)
    c.ok(int(acc[0, 0, 0]) == (1 << 31) - 1 + 4 * 127 * 127 and int(wrapped[0, 0, 0]) == int(acc[0, 0, 0]) - (1 << 32)
         and st["s32_overflow"] == 1, "S32 accumulator overflow wraps and is flagged")
    c.ok(int(ops.wrap_s32(np.array([-(1 << 31) - 1, (1 << 31), 5]))[0]) == (1 << 31) - 1
         and ops.wrap_s32(np.array([(1 << 31)])).tolist() == [-(1 << 31)], "wrap_s32 two's complement")


# ----------------------------------------------------------------------- tiles and groups
def t_tiles(c):
    # grids
    g = tl.tile_grid("DENSE", 24, 40)
    c.ok(len(g) == 9 and g[0] == tl.Tile(0, 0, 8, 16, False) and g[2] == tl.Tile(0, 32, 8, 8, False)
         and g[3] == tl.Tile(8, 0, 8, 16, False), "DENSE 24x40 -> 3x3 tiles, raster, last column 8 wide")
    g = tl.tile_grid("DW", 4, 40)
    c.ok([(t.th, t.tw) for t in g] == [(4, 16), (4, 16), (4, 8)], "DW 4x40 -> tiles cut by H and W")
    g = tl.tile_grid("OCR", 1, 40)
    c.ok(g == [tl.Tile(0, 0, 1, 16, False), tl.Tile(0, 16, 1, 16, False), tl.Tile(0, 32, 1, 8, True)],
         "OCR 1x40 -> 1x16, 1x16 and the odd 1x8 tile with edge8")
    c.ok(all(not t.edge8 for t in tl.tile_grid("OCR", 1, 32)), "OCR 1x32 has no edge8 tile")
    g = tl.tile_grid("STEM", 16, 80)
    c.ok(len(g) == 10 and all((t.th, t.tw) == (8, 16) for t in g), "STEM 16x80 -> 10 tiles of exactly 8x16")
    for kind, h, w_ in (("STEM", 8, 20), ("STEM", 12, 16), ("OCR", 2, 16), ("OCR", 1, 44)):
        try:
            tl.tile_grid(kind, h, w_)
            c.ok(False, "tile_grid(%s, %d, %d) must fail" % (kind, h, w_))
        except ValueError:
            c.ok(True, "tile_grid(%s, %d, %d) is rejected" % (kind, h, w_))
    # groups / lanes / masks
    c.ok([tl.group_count(x) for x in (1, 12, 13, 24, 48, 64, 96, 128)] == [1, 1, 2, 2, 4, 6, 8, 11], "group_count")
    c.ok([tl.group_lanes(128, 10), tl.group_lanes(128, 9), tl.group_lanes(16, 1), tl.group_lanes(16, 2)] == [8, 12, 4, 0],
         "group_lanes (C=128 last group has 8 live lanes)")
    c.ok([tl.lane_mask(128, 10), tl.lane_mask(128, 0), tl.lane_mask(16, 1), tl.lane_mask(3, 0)] == [0x0FF, 0xFFF, 0x00F, 0x007],
         "lane masks 0x0FF / 0xFFF / 0x00F / 0x007")

    class Fake(object):
        out_shape = (30, 20, 40)
    tiles = tl.tile_grid("DENSE", 20, 40)
    to = list(tl.iter_commands(Fake, tiles, "tile_outer"))
    go = list(tl.iter_commands(Fake, tiles, "group_outer"))
    c.ok(len(to) == len(go) == len(tiles) * 3 == 27, "command count = tiles x groups")
    c.ok([(x.ti, x.g) for x in to[:6]] == [(0, 0), (0, 1), (0, 2), (1, 0), (1, 1), (1, 2)], "tile_outer: group fastest")
    c.ok([(x.ti, x.g) for x in go[:6]] == [(0, 0), (1, 0), (2, 0), (3, 0), (4, 0), (5, 0)], "group_outer: tile fastest")
    c.ok(sorted((x.ti, x.g) for x in to) == sorted((x.ti, x.g) for x in go), "both orders are permutations of one set")
    c.ok([x.seq for x in to] == list(range(27)) and to[2].lanes == 6 and to[2].mask == 0x03F, "seq / partial group lanes")
    try:
        list(tl.iter_commands(Fake, tiles, "diagonal"))
        c.ok(False, "unknown order accepted")
    except ValueError:
        c.ok(True, "unknown order rejected")
    # slice / scatter / words / payload / vector view / locate on a random tensor
    rs = np.random.RandomState(20261115)
    for shape, kind in (((30, 20, 40), "DENSE"), ((16, 4, 40), "DW"), ((128, 1, 40), "OCR"), ((13, 8, 16), "STEM")):
        t = rs.randint(-128, 128, size=shape).astype(np.int8)
        tiles = tl.tile_grid(kind, shape[1], shape[2])
        back = np.zeros(shape, dtype=np.int64)
        cover = np.zeros(shape, dtype=np.int64)
        written = 0
        for ti, tile in enumerate(tiles):
            for gg in range(tl.group_count(shape[0])):
                lanes = tl.slice_lanes(t, gg, tile)
                written += tl.scatter_lanes(back, gg, tile, lanes)
                n = tl.group_lanes(shape[0], gg)
                cover[12 * gg:12 * gg + n, tile.ty:tile.ty + tile.th, tile.tx:tile.tx + tile.tw] += 1
                if n < 12 and np.any(lanes[:, n:]):
                    c.ok(False, "dead lanes not zero")
        c.ok(np.array_equal(back, t.astype(np.int64)) and written == t.size and np.all(cover == 1),
             "slice/scatter over all tiles x groups rebuilds %r exactly once (%s)" % (shape, kind))
        bad = 0
        for _ in range(300):
            cc, y, x = rs.randint(shape[0]), rs.randint(shape[1]), rs.randint(shape[2])
            loc = tl.locate(shape, tiles, kind, cc, y, x)
            lanes = tl.slice_lanes(t, loc.g, loc.tile)
            tile = tiles[loc.ti]
            if (loc.tile != tile or lanes[loc.pixel, loc.lane] != t[cc, y, x] or loc.lane != cc % 12 or
                    loc.g != cc // 12 or tile.ty + loc.py != y or tile.tx + loc.px != x):
                bad += 1
        c.batch(300, bad, "locate() of random elements %r (%s)" % (shape, kind))
        words = tl.pack_words384(tl.slice_lanes(t, 0, tiles[0]))
        c.ok(all(0 <= w < (1 << 384) for w in words) and
             np.array_equal(tl.unpack_words384(words), tl.slice_lanes(t, 0, tiles[0])),
             "384 bit words round-trip %r" % (shape,))
        for order in ("group_outer", "pixel_outer"):
            v = tl.vector_view(t, order)
            gcount = tl.group_count(shape[0])
            npix = shape[1] * shape[2]
            bad = 0
            for _ in range(200):
                cc, y, x = rs.randint(shape[0]), rs.randint(shape[1]), rs.randint(shape[2])
                gg, lane, pix = cc // 12, cc % 12, y * shape[2] + x
                idx = gg * npix + pix if order == "group_outer" else pix * gcount + gg
                bad += 0 if v[idx, lane] == t[cc, y, x] else 1
            c.batch(200, bad, "vector_view %s %r" % (order, shape))
            c.ok(v.shape == (gcount * npix, 12), "vector_view %s count %r" % (order, shape))
    t = np.array([[[-5, 7]], [[3, -2147483648]]], dtype=np.int64)
    w = tl.pack_words384(tl.slice_lanes(t, 0, tl.Tile(0, 0, 1, 2, False)))
    c.ok(w[0] == ((-5) & 0xFFFFFFFF) | (3 << 32) and w[1] == 7 | ((-2147483648 & 0xFFFFFFFF) << 32),
         "384 bit word: lane 0 least significant, lanes sign-masked to 32 bit")
    p = tl.head_payload(np.array([[1, 2, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0], [-1, -2, -3, 0, 0, 0, 0, 0, 0, 0, 0, 0]]), 3)
    c.ok(p == b"\x01\x00\x00\x00\x02\x00\x00\x00\x03\x00\x00\x00" + b"\xff\xff\xff\xff\xfe\xff\xff\xff\xfd\xff\xff\xff",
         "head payload: pixel raster, lanes 0..n-1, S32 little endian")
    c.ok(tl.patch_geometry(tl.Tile(8, 16, 8, 16, False), 3, 3, 2, 2, 1, 1) == (15, 31, 17, 33),
         "patch geometry of a stride-2 3x3 tile: origin (15,31), 17x33")
    c.ok(tl.patch_geometry(tl.Tile(0, 32, 1, 8, True), 1, 5, 1, 1, 0, 2) == (0, 30, 1, 12),
         "patch geometry of the odd OCR tile: 1x12 at column 30")
    p = tl.crop_patch(np.arange(12).reshape(1, 3, 4), -1, -1, 4, 6)
    c.ok(p.shape == (1, 4, 6) and p[0, 0].tolist() == [0] * 6 and p[0, 1].tolist() == [0, 0, 1, 2, 3, 0],
         "crop_patch zero-pads outside the plane")


# ------------------------------------------------------------ nodes: tile-by-tile == whole
def t_nodes(c, program, say):
    rs = np.random.RandomState(20261116)
    total_cmds = 0
    nodes_done = 0
    for kind in ("random", "extreme"):
        for mname in gr.MODELS:
            m = program.model(mname)
            for n in m.nodes:
                if not n.is_conv:
                    continue
                if n.kind == "DENSE_S1":
                    x = rs.randint(0, 2, size=n.in_shape).astype(np.uint8)
                elif kind == "random":
                    x = rs.randint(-128, 128, size=n.in_shape).astype(np.int8)
                else:
                    x = np.where(rs.randint(0, 2, size=n.in_shape) == 1, 127, -128).astype(np.int8)
                whole = m.run_node(n, [x])
                out, acc, ncmd, cover = m.regen_node_tilewise(n, x)
                ok = (np.array_equal(out, whole.out) and np.array_equal(acc, whole.acc) and
                      np.all(cover == 1) and ncmd == n.ncommands)
                c.ok(ok, "%s:%s (%s, %d cmds, %s stimulus): tile-by-tile == whole tensor"
                     % (mname, n.name, n.kind, ncmd, kind))
                # group_outer order must give the same tensor
                if n.ncommands <= 64:
                    out2, acc2, _, _ = m.regen_node_tilewise(n, x, "group_outer")
                    c.ok(np.array_equal(out2, out) and np.array_equal(acc2, acc),
                         "%s:%s group_outer regeneration equals tile_outer" % (mname, n.name))
                total_cmds += ncmd
                nodes_done += 1
    c.ok(nodes_done == 140, "70 conv nodes x 2 stimuli regenerated (got %d)" % nodes_done)
    c.ok(total_cmds == 2 * 3939, "command regenerations %d == 2 x 3939" % total_cmds)
    say("  regenerated %d commands of %d node runs" % (total_cmds, nodes_done))


def t_node_exec(c, program):
    # every non-conv kernel is reachable through run_node with the program shapes (random stimuli)
    rs = np.random.RandomState(20261117)
    m = program.model("coarse")
    for n in m.nodes:
        if n.is_conv:
            continue
        ins = [rs.randint(0, 100, size=n.in_shape).astype(np.int8) for _ in n.inputs]
        st = rs.randint(-300, 300, size=n.out_shape).astype(np.int16) if n.kind == "LIF" else None
        o = m.run_node(n, ins, state_in=st, state_valid=st is not None)
        c.ok(o.out.shape == n.out_shape and o.out.dtype == np.dtype(n.out_dtype), "%s runs with program shapes" % n.name)
        if n.kind == "UP2X":
            c.ok(np.array_equal(o.out[:, ::2, ::2], ins[0]) and np.array_equal(o.out[:, 1::2, 1::2], ins[0]),
                 "%s is a nearest 2x2 copy" % n.name)
    for mname, name in (("helmet", "gap6"), ("ocr", "height_mean2")):
        n = program.model(mname).node(name)
        x = rs.randint(0, 128, size=n.in_shape).astype(np.int8)
        o = program.model(mname).run_node(n, [x])
        want = ((x.astype(np.int64).reshape(x.shape[0], -1).sum(axis=1) + 18) // 36).reshape(-1, 1, 1) if name == "gap6" \
            else (x[:, 0:1, :].astype(np.int64) + x[:, 1:2, :] + 1) // 2
        c.ok(np.array_equal(o.out.astype(np.int64), want), "%s:%s equals its program formula" % (mname, name))
    # API behaviour
    try:
        m.run(np.zeros(m.input_shape, dtype=np.int8), state_valid=True)
        c.ok(False, "state_valid without state_in accepted")
    except ValueError:
        c.ok(True, "state_valid without state_in is rejected")
    try:
        program.model("helmet").run(np.zeros(program.model("helmet").input_shape, dtype=np.int8),
                                    state_in=np.zeros((1, 1, 1), dtype=np.int16))
        c.ok(False, "state_in on a stateless model accepted")
    except ValueError:
        c.ok(True, "state_in on a stateless model is rejected")
    try:
        m.as_input(np.zeros(5, dtype=np.int8))
        c.ok(False, "wrong input size accepted")
    except ValueError:
        c.ok(True, "wrong input size is rejected")
    try:
        m.as_input(np.full(m.input_shape, 200, dtype=np.int32))
        c.ok(False, "non-S8 input accepted")
    except ValueError:
        c.ok(True, "non-S8 input is rejected")
    try:
        m.node("nosuch")
        c.ok(False, "unknown node accepted")
    except KeyError:
        c.ok(True, "unknown node is a KeyError")
    gids = [n.gid for n in program.nodes]
    c.ok(gids == list(range(84)), "global node ids 0..83 in program order")
    c.ok([program.model(x).nodes[0].gid for x in gr.MODELS] == [0, 47, 60, 72], "START_NODE bases 0/47/60/72")
    c.ok(program.node("helmet:stem").gid == 47 and program.node(83).name == "ctc_head"
         and program.node("coarse:9").name == "p4_lif" and program.node("60").name == "stem", "Program.node references")
    # warm vs cold: the state changes the result (LIF is really stateful)
    x = gr.synthetic_input(m, seed=7, kind="sparse")
    r0 = m.run(x)
    r1 = m.run(x, state_in=r0.state_out)
    c.ok(r0.state_out is not None and r0.state_out.shape == (64, 24, 40) and r0.state_out.dtype == np.int16,
         "cold run returns an int16 [64,24,40] state")
    c.ok(not np.array_equal(r0.state_out, r1.state_out), "a warm frame evolves the state")
    r1b = m.run(x, state_in=r0.state_out, state_valid=False)
    c.ok(np.array_equal(r1b.tensor("p4_lif"), r0.tensor("p4_lif")) and np.array_equal(r1b.state_out, r0.state_out),
         "state_valid=False replaces a stale state by zero (== cold frame)")
    c.ok(set(r0.heads()) == {"vehicle_head", "rider_head"} and all(h.dtype == np.int32 for h in r0.heads().values()),
         "coarse heads are int32 tensors")
    # accumulator of a head equals its output; ADD parameter words follow CR-P0-14
    c.ok(np.array_equal(r0.acc("vehicle_head"), r0.tensor("vehicle_head")), "head accumulator == head output")
    ma, sa, mb, sb = m.node("p4_temporal_fuse").add_params()
    w0, w1 = m.node("p4_temporal_fuse").add_param_words()
    c.ok((ma, sa, mb, sb) == (2304795, 21, 12140413, 25) and w0 == (21 << 24) | 2304795 and w1 == (25 << 24) | 12140413,
         "ADD leg parameters / CR-P0-14 words of p4_temporal_fuse")


def t_heads_groupwise(c, program):
    rs = np.random.RandomState(20261119)
    # head records (Spec D.8): payload slicing + firmware reassembly on every HEAD node, random S8 stimuli
    nheads = 0
    for mname in gr.MODELS:
        m = program.model(mname)
        for n in m.nodes:
            if not n.is_head:
                continue
            x = rs.randint(-128, 128, size=n.in_shape).astype(np.int8)
            o = m.run_node(n, [x])
            recs = []
            for cmd in n.commands("tile_outer"):
                lanes = tl.slice_lanes(o.out, cmd.g, cmd.tile)
                pay = tl.head_payload(lanes, cmd.lanes)
                c.ok(len(pay) == cmd.tile.th * cmd.tile.tw * cmd.lanes * 4, "%s head payload byte_len = pixels*lanes*4" % n.name)
                recs.append((cmd.g, cmd.tile.ty, cmd.tile.tx, pay))
            t, problems = tl.reassemble_head(n.out_shape, recs)
            c.ok(not problems and np.array_equal(t, o.out), "%s:%s head records reassemble to the S32 tensor (%d records)"
                 % (mname, n.name, len(recs)))
            c.ok(sum(len(r[3]) for r in recs) == 4 * int(np.prod(n.out_shape)), "%s sum of byte_len = 4*C*H*W" % n.name)
            if len(recs) > 1:
                _, p1 = tl.reassemble_head(n.out_shape, recs[:-1])
                _, p2 = tl.reassemble_head(n.out_shape, recs + [recs[0]])
                c.ok(any("never written" in p for p in p1) and any("sum of byte_len" in p for p in p1),
                     "%s: a missing record is reported" % n.name)
                c.ok(any("more than once" in p for p in p2), "%s: a duplicated record is reported" % n.name)
            g0, ty0, tx0, pay0 = recs[0]
            _, p3 = tl.reassemble_head(n.out_shape, [(g0, ty0, tx0, pay0[:-4])] + recs[1:])
            c.ok(bool(p3), "%s: a truncated payload is reported" % n.name)
            nheads += 1
    c.ok(nheads == 5, "5 HEAD nodes (vehicle_head, rider_head, logits, corners, ctc_head), got %d" % nheads)
    # head_records() of a run equals the manual slicing
    m = program.model("helmet")
    r = m.run(gr.synthetic_input(m, seed=3, kind="random"))
    t, problems = tl.reassemble_head(m.node("logits").out_shape, r.head_records("logits"))
    c.ok(not problems and np.array_equal(t, r.tensor("logits")), "Result.head_records -> reassemble_head round trip")
    # group-wise regeneration of the non-conv nodes == whole-node kernels, random stimuli, warm and cold LIF
    done = 0
    for mname in gr.MODELS:
        m = program.model(mname)
        for n in m.nodes:
            if n.is_conv:
                continue
            ins = [rs.randint(0, 128, size=n.in_shape).astype(np.int8) for _ in n.inputs]
            for warm in ((False, True) if n.kind == "LIF" else (False,)):
                st = rs.randint(-3000, 3000, size=n.out_shape).astype(np.int16) if warm else None
                a = m.run_node(n, ins, state_in=st, state_valid=warm)
                b = m.regen_node_groupwise(n, ins, state_in=st, state_valid=warm)
                same = np.array_equal(a.out, b.out) and (a.state is None or np.array_equal(a.state, b.state))
                c.ok(same, "%s:%s group-wise regeneration == whole node (%s)" % (mname, n.name, "warm" if warm else "cold"))
                done += 1
    c.ok(done == 15, "14 non-conv nodes (coarse: 1 LIF + 8 ADD + 3 UP2X, helmet gap6, OCR height_mean2) regenerated, LIF cold and warm: %d runs" % done)
    try:
        program.model("coarse").regen_node_groupwise("stem", np.zeros((3, 384, 640), dtype=np.int8))
        c.ok(False, "group-wise regeneration of a conv node accepted")
    except ValueError:
        c.ok(True, "group-wise regeneration of a conv node is rejected")


def t_vs_canonical_flow(c, program):
    """Cross-check against the independent conv oracle of the canonical harness (canonical_flow/gen_case.py
    Layer.out, used with the unmodified canonical RTL): the 11 real-weight cases of gen_real.REAL, every
    command of their command lists, random stimulus; the 384 bit out_write_record words must be identical."""
    cf = os.path.normpath(os.path.join(HERE, "..", "canonical_flow"))
    if cf not in sys.path:
        sys.path.insert(0, cf)
    os.environ.setdefault("EITS_FPGA_ROOT", program.assets.root)
    try:
        import gen_case as GC
        import gen_real as GR
    except (ImportError, SystemExit) as e:                   # the harness (or the generator it imports) is unusable
        c.ok(False, "canonical_flow harness (gen_case / gen_real) cannot be imported from %s: %s" % (cf, e))
        return
    ncmd = 0
    for name, (ref, in_h, in_w, cmds) in sorted(GR.REAL.items()):
        mname, idx, raw = GR.select_node(ref)
        L = GR.layer_from_node(mname, idx, raw, in_h, in_w)
        m = program.model(mname)
        n = m.node(raw["name"])
        x = np.array(L.X, dtype=np.int64)
        for cd in cmds:
            tile = tl.Tile(cd["ty"], cd["tx"], cd["th"], cd["tw"], bool(cd.get("edge8", False)))
            _, out_l = m.command_compute(n, x, cd["g"], tile)
            mine = tl.pack_words384(out_l)
            want = GC.expected(L, L.cout, cd["g"], tile.ty, tile.tx, tile.th, tile.tw)
            c.ok(mine == want, "%s %s g=%d tile (%d,%d) %dx%d: oracle words == gen_case.Layer.out words"
                 % (name, ref, cd["g"], tile.ty, tile.tx, tile.th, tile.tw))
            ncmd += 1
        # the weight bank image and the lane parameters of the layer: gen_case's packer vs graph_ref's packers
        words = L.weight_words()
        c.ok(b"".join(w.to_bytes(4, "little") for w in words) == n.rows192(),
             "%s %s: gen_case.Layer.weight_words (LEGACY32) == pack_rows192 bytes" % (name, ref))
        # (a raw S32 head has no requant: gen_case keeps random M/SH in the Layer that fmt=1 never uses,
        #  the shipped params_g12 carries M = SH = 0 there: compare the bias lanes only)
        k = 1 if n.is_head else 3
        c.ok(all(tuple(map(list, L.group_lanes(g)))[:k] == tuple(n.group_params(g))[:k] for g in range(n.G)),
             "%s %s: gen_case.Layer.group_lanes == group_params (%s of every group)"
             % (name, ref, "bias" if n.is_head else "bias, M, SH"))
    c.ok(ncmd >= 20, "%d commands compared with gen_case.Layer.out (>= 20 expected)" % ncmd)


def t_reload(c, program):
    spec_loads = {"coarse": 1919, "plate": 188, "ocr": 112, "helmet": 77}      # Spec perf-est: source patch loads
    for mname, want in spec_loads.items():
        m = program.model(mname)
        total = sum(sum(n.reload_flags("tile_outer")) for n in m.nodes if n.is_conv)
        c.ok(total == want, "%s patch loads (tile-outer reload flags) %d == Spec %d" % (mname, total, want))
        for n in m.nodes:
            if not n.is_conv:
                continue
            fl = n.reload_flags("tile_outer")
            exp = n.ncommands if n.kind == "DW" else len(n.tiles)
            c.ok(sum(fl) == exp and fl[0], "%s:%s reloads %d (DW: every command, others: once per tile)" % (mname, n.name, sum(fl)))
            if n.kind != "DW" and n.G > 1:
                c.ok(sum(n.reload_flags("group_outer")) > sum(fl) or len(n.tiles) == 1,
                     "%s:%s group-outer order reloads more often (no patch reuse across groups)" % (mname, n.name))


def t_packers(c):
    rs = np.random.RandomState(20261118)
    for cout, terms in ((1, 1), (3, 96), (12, 16), (13, 17), (24, 27), (36, 640), (128, 9), (10, 33)):
        w = rs.randint(-128, 128, size=(cout, terms)).astype(np.int8)
        blob = prog.pack_rows192(w, cout, terms)
        flat, pad_ok = prog.unpack_rows192(blob, cout, terms)
        c.ok(len(blob) == 192 * tl.group_count(cout) * ((terms + 15) // 16) and pad_ok and np.array_equal(flat, w),
             "rows192 pack/unpack round trip cout=%d terms=%d" % (cout, terms))
        # row layout: rows[g*K + k][pe][j] = flat[12g+pe][16k+j]
        k = (terms + 15) // 16
        rows = np.frombuffer(blob, dtype=np.int8).reshape(-1, 12, 16)
        spot = all(rows[(o // 12) * k + t // 16][o % 12][t % 16] == w[o, t]
                   for o in range(cout) for t in range(0, terms, max(1, terms // 7)))
        c.ok(spot, "rows192 layout rows[g*K+k][pe][j] cout=%d terms=%d" % (cout, terms))
        bias = rs.randint(-(1 << 31), 1 << 31, size=cout)
        m_ = rs.randint(0, 1 << 24, size=cout)
        s_ = rs.randint(0, 56, size=cout)
        pb = prog.pack_params_g12(bias, m_, s_, cout)
        b2, m2, s2, pad_ok = prog.unpack_params_g12(pb, cout)
        c.ok(pad_ok and np.array_equal(b2, bias) and np.array_equal(m2, m_) and np.array_equal(s2, s_),
             "params_g12 pack/unpack round trip cout=%d" % cout)
        pb_raw = prog.pack_params_g12(bias, None, None, cout)
        b3, m3, s3, pad_ok = prog.unpack_params_g12(pb_raw, cout)
        c.ok(pad_ok and np.array_equal(b3, bias) and not m3.any() and not s3.any(), "raw head params_g12 has M = SH = 0")
    mc = rs.randint(0, 1 << 24, size=64)
    sc = rs.randint(0, 56, size=64)
    th = rs.randint(-32768, 32768, size=64)
    mm, ss, tt = prog.unpack_lif_cfg2944(prog.pack_lif_cfg2944(mc, sc, th))
    c.ok(np.array_equal(mm, mc) and np.array_equal(ss, sc) and np.array_equal(tt, th), "LIF cfg 2944 bit round trip")
    c.ok(len(prog.pack_lif_cfg2944(mc, sc, th)) == 368, "LIF cfg is 368 bytes")
    bad = bytearray(prog.pack_rows192(np.ones((13, 17), dtype=np.int8), 13, 17))
    bad[-1] = 1                                                  # a non-zero padding byte
    c.ok(prog.unpack_rows192(bytes(bad), 13, 17)[1] is False, "non-zero rows192 padding is detected")


def t_stimulus_emit(c, program, tmp):
    m = program.model("helmet")
    a = gr.synthetic_input(m, seed=5)
    b = gr.synthetic_input("helmet", seed=5)
    d = gr.synthetic_input(m, seed=6)
    c.ok(a.dtype == np.int8 and a.shape == (3, 96, 96) and np.array_equal(a, b) and not np.array_equal(a, d),
         "synthetic_input is deterministic per seed and S8 CHW")
    for kind in ("random", "extreme", "zero", "max", "min", "ramp", "sparse"):
        x = gr.synthetic_input(m, seed=1, kind=kind)
        c.ok(x.shape == m.input_shape and x.dtype == np.int8, "stimulus kind %s" % kind)
    c.ok(set(np.unique(gr.synthetic_input(m, 3, "extreme"))) <= {-128, 127}, "extreme stimulus is +-127/-128")
    c.ok(int(np.count_nonzero(gr.synthetic_input(m, 3, "zero"))) == 0, "zero stimulus is zero")
    try:
        gr.synthetic_input(m, 1, "nosuch")
        c.ok(False, "unknown stimulus kind accepted")
    except ValueError:
        c.ok(True, "unknown stimulus kind rejected")
    # write_case -> golden_io round trip (coarse chain: two frames, state in/out)
    cm = program.model("coarse")
    x0 = gr.synthetic_input(cm, seed=11, kind="sparse")
    x1 = gr.synthetic_input(cm, seed=12, kind="sparse")
    r0 = cm.run(x0)
    r1 = cm.run(x1, state_in=r0.state_out)
    out = os.path.join(tmp, "emit")
    gr.write_case(r0, out, "case00")
    gr.write_case(r1, out, "case01")
    sys.path.insert(0, os.path.normpath(os.path.join(HERE, "..", "analysis")))
    import golden_io as gio
    g = gio.Golden(os.path.join(out, "golden"), manifest=os.path.join(out, "golden_manifest.json"),
                   verify_manifest=False)
    ok = g.cases("coarse") == ["case00", "case01"] and g.nodes("coarse") == [n.name for n in cm.nodes]
    c.ok(ok, "golden_io reads the emitted tree: cases and node order")
    ok = True
    for rr, case in ((r0, "case00"), (r1, "case01")):
        for n in cm.nodes:
            t = g.node_output("coarse", case, n.name)
            ok = ok and t.shape == n.out_shape and np.array_equal(
                np.frombuffer(t.data, dtype=np.dtype(n.out_dtype)).reshape(t.shape), rr.tensor(n))
            if n.is_conv:
                a_ = g.accumulator("coarse", case, n.name)
                ok = ok and np.array_equal(np.frombuffer(a_.data, dtype="<i4").reshape(a_.shape), rr.acc(n))
        ok = ok and np.array_equal(np.frombuffer(g.input("coarse", case).data, dtype=np.int8).reshape(m_shape(cm)), rr.tensor("input"))
    c.ok(ok, "emitted tensors / accumulators / inputs read back identical through golden_io")
    c.ok(np.array_equal(np.frombuffer(g.state_in("coarse", "case01").data, dtype="<i2").reshape(64, 24, 40), r0.state_out)
         and np.array_equal(np.frombuffer(g.state_out("coarse", "case01").data, dtype="<i2").reshape(64, 24, 40), r1.state_out),
         "emitted state_in of frame 1 is the state_out of frame 0")


def m_shape(model):
    return model.input_shape


def run_selftest(say=print):
    """Run every unit test; returns the Counter."""
    c = Counter(say)
    tmp = tempfile.mkdtemp(prefix="graph_ref_selftest_")
    try:
        program = gr.load_program()
        for title, fn, args in (
                ("requant vs scalar reference", t_requant, ()), ("LIF vs scalar reference", t_lif, ()),
                ("ADD / MEAN / UP2X formulas", t_add_mean_up, ()), ("conv kernel vs naive loops", t_conv, ()),
                ("tile grid / commands / slicing", t_tiles, ()), ("packers", t_packers, ())):
            before = (c.checks, c.errors)
            fn(c, *args)
            say("selftest %-34s checks=%d errors=%d" % (title, c.checks - before[0], c.errors - before[1]))
        for title, fn in (("node execution / API", t_node_exec), ("head records / group-wise nodes", t_heads_groupwise),
                          ("vs canonical_flow gen_case oracle", t_vs_canonical_flow), ("patch reload flags", t_reload)):
            before = (c.checks, c.errors)
            fn(c, program)
            say("selftest %-34s checks=%d errors=%d" % (title, c.checks - before[0], c.errors - before[1]))
        before = (c.checks, c.errors)
        t_nodes(c, program, say)
        say("selftest %-34s checks=%d errors=%d" % ("70 conv nodes tile-by-tile", c.checks - before[0], c.errors - before[1]))
        before = (c.checks, c.errors)
        t_stimulus_emit(c, program, tmp)
        say("selftest %-34s checks=%d errors=%d" % ("stimulus / write_case round trip", c.checks - before[0], c.errors - before[1]))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    say("GRAPH_REF_SELFTEST: %s checks=%d errors=%d" % ("PASS" if c.errors == 0 and c.checks > 0 else "FAIL", c.checks, c.errors))
    return c


if __name__ == "__main__":
    sys.exit(0 if run_selftest().errors == 0 else 1)
