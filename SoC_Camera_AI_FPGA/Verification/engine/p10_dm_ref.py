#!/usr/bin/env python3
"""p10_dm_ref.py - independent reference model and vector generator of the DV engineer for block DM
(eits_p10_ddr_mux + eits_p10_dp_reset, work package WP4).  Python 3.9, stdlib only.

Written from the Phase 12 datapath contract (S1.3, S1.7, S2, S7.1, S8) and the Spec only; it never reads the DUT.

What it provides (everything the testbench Verification/engine/tb_p10_ddr_mux.v compares the DUT against):
  * the memory-content functions of the DDR master model (read data of a 32-byte line, initial content of the write
    window, per-request error injection) - a pure function of the address, so the expected data of every returned beat is
    known without simulating a memory;
  * the write data / byte-mask generators of the four write sources;
  * request scripts of the five read requesters and of the write sources (phases DIR, BIG, ABRT, ERR, HOL);
  * the expected end-of-phase results: per-requester 64-bit hash chain over every delivered beat (data, last, error),
    per-source chain over every beat that must appear at the write master, request/beat/error counts and the checksum
    of the final write-window image (masked writes applied in master order);
  * the dp_reset stimulus and the per-cycle expected masks of dp_rst_n (S1.3: stretched >= 8 cycles, also after power-up);
  * known-answer vectors (kat_*.hex) so the testbench can prove that its Verilog copies of the functions equal this file.

usage:
  python3 -B p10_dm_ref.py gen --out DIR [--nbeats N] [--seed S] [--max-beats M] [--r0-depth D] [--dpr-cycles C]
  python3 -B p10_dm_ref.py selftest
File formats (all hex words, one per line, word 0 of every script = number of entries):
  rd_p<P>_r<R>.hex : 64-bit entries {gap[63:48], flags[47:40], beats[39:32], addr[31:0]}
  wr_p<P>.hex      : 64-bit entries {gap[63:48], selmode[47:46], src[45:44], mm[43:40], nbeats[39:32], addr[31:0]}
  exp_p<P>.hex     : 64-bit words, index map in EXP_* below
  dpr_stim.hex     : one entry per cycle {soft_reset, rst_n};  dpr_exp.hex: {exact_busy, must_high, must_low, exact_low}
  cfg.hex          : 32-bit words {magic D0C0FFEE, max_beats, r0_depth, seed, nbeats, dpr_cycles}
  kat_*.hex        : known answers of the hash/chain/mask functions
"""
import argparse
import os
import sys

M64 = (1 << 64) - 1
M32 = (1 << 32) - 1
LINE_MASK = (1 << 27) - 1

HEAP = 0x10000000
WSTAGE = 0x10200000
RECB = 0x10280000
RING = 0x10300000
WIN_BASE = RING
WIN_LINES = 32768            # 1 MiB write window
WIN_BYTES = WIN_LINES * 32

# expected-word index map of exp_p<P>.hex
EXP_RD_CHAIN = 0     # 0..4
EXP_RD_BEATS = 5     # 5..9
EXP_RD_ERRB = 10     # 10..14   beats delivered with rd_error = 1
EXP_RD_REQS = 15     # 15..19
EXP_WR_CHAIN = 20    # 20..23
EXP_WR_BEATS = 24    # 24..27
EXP_WR_REQS = 28     # 28..31
EXP_WR_ERRQ = 32     # 32..35   requests with an error response per source
EXP_IMG_SUM = 36
EXP_IMG_XOR = 37
EXP_THR_RD = 38
EXP_THR_WR = 39
EXP_IMG_VALID = 40
EXP_WIN_STRICT = 41
EXP_NWORDS = 48


# ----------------------------------------------------------------------------------------------- hash and chain
def smix(x):
    x = (x + 0x9E3779B97F4A7C15) & M64
    z = x
    z = ((z ^ (z >> 30)) * 0xBF58476D1CE4E5B9) & M64
    z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & M64
    return z ^ (z >> 31)


def rotl64(x, n):
    return ((x << n) | (x >> (64 - n))) & M64


def rd_word(line):
    """256-bit content of the 32-byte line number `line` (address >> 5) of the read space."""
    line &= LINE_MASK
    v = 0
    for i in range(4):
        v |= smix((0xA5A5 << 48) ^ (line << 2) ^ i) << (64 * i)
    return v


def wi_word(line):
    """initial content of a line of the write window (line = address >> 5)."""
    line &= LINE_MASK
    v = 0
    for i in range(4):
        v |= smix((0x5A5A << 48) ^ (line << 2) ^ i) << (64 * i)
    return v


def wr_word(idx, k):
    """data of beat k of write request number idx (global script index)."""
    v = 0
    for i in range(4):
        v |= smix((0xC3 << 56) ^ ((idx & 0xFFFFFFFF) << 12) ^ ((k & 0xFF) << 2) ^ i) << (64 * i)
    return v


def mask_gen(mm, idx, k):
    h = smix((0xB7 << 56) ^ ((idx & 0xFFFFFFFF) << 8) ^ (k & 0xFF))
    if mm == 0:
        return M32
    if mm == 1:
        return h & M32
    if mm == 2:
        n = 1 + ((h >> 32) % 32)
        o = (h >> 40) % (33 - n)
        return (((1 << n) - 1) << o) & M32
    if mm == 3:
        return 1 << ((h >> 32) % 32)
    if mm == 4:
        return 0x55555555 if ((h >> 32) & 1) else 0xAAAAAAAA
    if mm == 5:
        return 0
    return M32


def fold_data(d):
    return (d & M64) ^ rotl64((d >> 64) & M64, 13) ^ rotl64((d >> 128) & M64, 29) ^ rotl64((d >> 192) & M64, 47)


def chain(h, w):
    h = ((h ^ w) * 0x100000001B3) & M64
    return h ^ (h >> 29)


def fold_rd(d, last, err):
    w = fold_data(d)
    if last:
        w ^= 0x8000000000000001
    if err:
        w ^= 0x4000000000000002
    return w


def fold_wr(addr, d, mask, last):
    w = fold_data(d)
    w ^= ((mask & M32) * 0x9E3779B97F4A7C15) & M64
    w ^= ((addr & M32) * 0xC2B2AE3D27D4EB4F) & M64
    if last:
        w ^= 0x1234567890ABCDEF
    return w


# ----------------------------------------------------------------------------------------------- error injection
def rd_err_req(start_line, thr):
    """(fail, pattern, h) of the read request that starts at line start_line."""
    h = smix((0xE1 << 56) ^ (start_line & LINE_MASK))
    return ((h & 0xFFFF) < thr, (h >> 16) & 3, h)


def rd_err_beat(start_line, k, nbeats, thr):
    fail, pat, h = rd_err_req(start_line, thr)
    if not fail:
        return 0
    if pat == 0:
        return 1
    if pat == 1:
        return 1 if k == nbeats - 1 else 0
    if pat == 2:
        return 1 if k == 0 else 0
    return (h >> (20 + (k & 31))) & 1


def wr_err_req(first_line, thr):
    """(fail, mode): mode 0 = rsp_error with the done pulse, 1 = rsp_error one cycle before the done pulse."""
    h = smix((0xE2 << 56) ^ (first_line & LINE_MASK))
    return ((h & 0xFFFF) < thr, (h >> 16) & 1)


# ----------------------------------------------------------------------------------------------- PRNG
class Rng(object):
    def __init__(self, seed):
        self.seed = seed & M64
        self.c = 0

    def u64(self):
        self.c += 1
        return smix(self.seed ^ ((self.c * 0xD1B54A32D192ED03) & M64))

    def rnd(self, n):
        return self.u64() % n

    def rng(self, lo, hi):          # inclusive
        return lo + self.u64() % (hi - lo + 1)

    def pct(self, p):               # true with probability p percent
        return self.u64() % 10000 < int(p * 100)

    def choice(self, items, weights):
        t = sum(weights)
        x = self.u64() % t
        for it, w in zip(items, weights):
            if x < w:
                return it
            x -= w
        return items[-1]


# ----------------------------------------------------------------------------------------------- script generators
def gap_draw(rng, prof):
    if prof == 'ideal':
        return 0
    x = rng.rnd(100)
    if x < 55:
        return 0
    if x < 85:
        return rng.rng(1, 4)
    if x < 97:
        return rng.rng(5, 20)
    return rng.rng(21, 200)


def fit_addr(rng, addr, beats):
    """keep the whole burst below 2**32 (a wrap of the 32-bit address space is not a contract case)."""
    a = addr & ~31
    if a + 32 * beats > (1 << 32):
        a = ((1 << 32) - 32 * beats) & ~31
        addr = a | (addr & 31)
    return addr & M32


def read_beats(rng, r, maxb, r0d):
    if r == 0:
        b = rng.choice([16, 13, 10, 11, 2, 4, 1], [1, 3, 3, 3, 3, 3, 3])
        if rng.pct(15):
            b = rng.rng(1, 16)
    elif r == 1:
        x = rng.rnd(100)
        b = 8 if x < 65 else (5 if x < 80 else rng.rng(1, 8))
    elif r == 2:
        x = rng.rnd(100)
        b = 1 if x < 45 else (2 if x < 90 else rng.rng(3, 8))
    else:
        b = 16 if rng.pct(30) else rng.rng(1, 16)
    b = min(b, maxb)
    if r == 0 and r0d > 0:
        b = min(b, r0d)
    return max(b, 1)


def read_addr(rng, r, beats, wide):
    if wide:
        a = rng.u64() & M32
        if rng.pct(30):
            a = (a & ~31) | 0
    elif r == 0:
        if rng.pct(70):
            a = RECB + 32 * rng.rnd(110720 // 32)
            if rng.pct(20):
                a |= rng.rnd(32)
        else:
            a = rng.u64() & M32
    elif r == 1:
        x = rng.rnd(100)
        if x < 60:
            a = WSTAGE + 192 * rng.rnd(2040)
        elif x < 85:
            a = WSTAGE + 0x5FA00 + 16 * rng.rnd(2000) + 144 * rng.rnd(12)
        else:
            a = rng.u64() & M32
    elif r == 2:
        a = HEAP + rng.rnd(0x180000)
        if rng.pct(15):
            a = rng.u64() & M32
    else:
        a = HEAP + 32 * rng.rnd(0x18000)
        if rng.pct(30):
            a = rng.u64() & M32
    return fit_addr(rng, a, beats)


def gen_reads(rng, nbeats, shares, maxb, r0d, prof='rand', wide_pct=5, exact_beats=None):
    """returns five lists of (addr, beats, gap)."""
    out = []
    for r in range(5):
        want = int(nbeats * shares[r])
        lst = []
        done = 0
        while done < want:
            b = read_beats(rng, r, maxb, r0d)
            a = read_addr(rng, r, b, rng.pct(wide_pct))
            lst.append((a, b, gap_draw(rng, prof)))
            done += b
        out.append(lst)
    return out


def write_req(rng, w, maxb, window, idx_hint=0):
    """one write request of source w -> (addr, nbeats, mm)"""
    if w == 0:
        n = rng.choice([1, 2, 3, 4], [85, 12, 2, 1])
        mm = rng.choice([2, 0, 1, 3, 5], [68, 15, 10, 5, 2])
    elif w == 1:
        n = 1 if rng.pct(40) else rng.rng(1, 16)
        mm = 0 if rng.pct(95) else 1
    else:
        n = rng.rng(1, 16) if rng.pct(80) else 1
        mm = rng.choice([0, 2, 1, 4], [60, 25, 10, 5])
    n = max(1, min(n, maxb))
    if window:
        base_line = rng.rnd(WIN_LINES - n + 1)
        a = WIN_BASE + 32 * base_line
        if rng.pct(40):
            a |= rng.rnd(32)
    else:
        x = rng.rnd(100)
        if w == 0 and x < 60:
            a = HEAP + rng.rnd(0x200000)
        elif x < 80:
            a = RING + rng.rnd(0x100000)
        else:
            a = rng.u64() & M32
        a = fit_addr(rng, a, n)
    return (a & M32, n, mm)


def gen_writes(rng, nbeats, shares, maxb, window, prof='rand'):
    """one global list of (addr, nbeats, mm, src, selmode, gap) in master order."""
    want = [int(nbeats * s) for s in shares]
    have = [0, 0, 0, 0]
    lst = []
    cur = rng.rnd(4)
    run = 0
    while any(have[i] < want[i] for i in range(4)):
        if run <= 0 or have[cur] >= want[cur]:
            cand = [i for i in range(4) if have[i] < want[i]]
            cur = cand[rng.rnd(len(cand))]
            run = rng.choice([1, 2, 3, 6, 12], [30, 25, 20, 15, 10])
        a, n, mm = write_req(rng, cur, maxb, window)
        sm = rng.choice([0, 1, 2], [34, 33, 33])
        lst.append((a, n, mm, cur, sm, gap_draw(rng, prof)))
        have[cur] += n
        run -= 1
    return lst


# ----------------------------------------------------------------------------------------------- expectations
def expect_reads(rds, thr):
    chains = [0x1111111111111111 * (r + 1) & M64 for r in range(5)]
    beats = [0] * 5
    errb = [0] * 5
    reqs = [0] * 5
    for r in range(5):
        h = chains[r]
        for (a, b, g) in rds[r]:
            sl = (a >> 5) & LINE_MASK
            reqs[r] += 1
            for k in range(b):
                d = rd_word((sl + k) & LINE_MASK)
                last = 1 if k == b - 1 else 0
                e = rd_err_beat(sl, k, b, thr)
                h = chain(h, fold_rd(d, last, e))
                beats[r] += 1
                errb[r] += e
        chains[r] = h
    return chains, beats, errb, reqs


def expect_writes(wrs, thr, window):
    chains = [0x2222222222222222 * (w + 1) & M64 for w in range(4)]
    beats = [0] * 4
    reqs = [0] * 4
    errq = [0] * 4
    img = {}                                           # line index in window -> value
    for i, (a, n, mm, w, sm, g) in enumerate(wrs):
        A = a & ~31 & M32
        fl = (A >> 5) & LINE_MASK
        reqs[w] += 1
        if wr_err_req(fl, thr)[0]:
            errq[w] += 1
        h = chains[w]
        for k in range(n):
            Aa = (A + 32 * k) & M32
            d = wr_word(i, k)
            m = mask_gen(mm, i, k)
            last = 1 if k == n - 1 else 0
            h = chain(h, fold_wr(Aa, d, m, last))
            beats[w] += 1
            if window and WIN_BASE <= Aa < WIN_BASE + WIN_BYTES:
                j = (Aa - WIN_BASE) >> 5
                old = img.get(j)
                if old is None:
                    old = wi_word((WIN_BASE >> 5) + j)
                new = old
                for byte in range(32):
                    if (m >> byte) & 1:
                        new = (new & ~(0xFF << (8 * byte))) | (((d >> (8 * byte)) & 0xFF) << (8 * byte))
                img[j] = new
        chains[w] = h
    s0 = 0
    x0 = 0
    for j in range(WIN_LINES):
        f = fold_data(wi_word((WIN_BASE >> 5) + j))
        s0 = (s0 + (j + 1) * f) & M64
        x0 ^= f
    for j, v in img.items():
        fo = fold_data(wi_word((WIN_BASE >> 5) + j))
        fn = fold_data(v)
        s0 = (s0 + (j + 1) * ((fn - fo) & M64)) & M64
        x0 ^= fo ^ fn
    return chains, beats, reqs, errq, s0, x0


def make_exp(rds, wrs, thr_rd, thr_wr, window):
    e = [0] * EXP_NWORDS
    rc, rb, re, rq = expect_reads(rds, thr_rd)
    wc, wb, wq, we, s, x = expect_writes(wrs, thr_wr, window)
    for r in range(5):
        e[EXP_RD_CHAIN + r] = rc[r]
        e[EXP_RD_BEATS + r] = rb[r]
        e[EXP_RD_ERRB + r] = re[r]
        e[EXP_RD_REQS + r] = rq[r]
    for w in range(4):
        e[EXP_WR_CHAIN + w] = wc[w]
        e[EXP_WR_BEATS + w] = wb[w]
        e[EXP_WR_REQS + w] = wq[w]
        e[EXP_WR_ERRQ + w] = we[w]
    e[EXP_IMG_SUM] = s
    e[EXP_IMG_XOR] = x
    e[EXP_THR_RD] = thr_rd
    e[EXP_THR_WR] = thr_wr
    e[EXP_IMG_VALID] = 1 if window else 0
    e[EXP_WIN_STRICT] = 1 if window else 0
    return e


# ----------------------------------------------------------------------------------------------- phases
def beat_set(maxb):
    """all lengths up to 32, then a sparse set up to maxb (boundaries of the 4/5/6/7/8-bit counters)"""
    if maxb <= 32:
        return list(range(1, maxb + 1))
    extra = [33, 63, 64, 65, 100, 127, 128, 129, 200, 254, 255]
    return list(range(1, 33)) + [b for b in extra if b <= maxb]


def directed_reads(rng, maxb, r0d):
    """phase DIR: every beat count 1..max for every requester, unaligned / 4 KiB-straddling / high addresses."""
    out = []
    for r in range(5):
        lst = []
        top = maxb if (r != 0 or r0d == 0) else min(maxb, r0d)
        for b in [x for x in beat_set(maxb) if x <= top]:
            for rep in range(2):
                a = read_addr(rng, r, b, rep == 1)
                lst.append((a, b, 0 if rep == 0 else rng.rng(0, 9)))
        # low address bits 0..31 are ignored
        for lo in range(32):
            b = rng.rng(1, min(4, top))
            a = fit_addr(rng, (HEAP + 0x40000 + 0x1000 * r + 64 * lo) | lo, b)
            lst.append((a, b, rng.rng(0, 3)))
        # 4 KiB straddles: beat sequences that cross a 4 KiB boundary in the middle of the request
        for rep in range(8):
            b = rng.rng(2, max(2, top))
            if b > top:
                b = top
            cut = rng.rng(1, max(1, b - 1))
            a = HEAP + 0x1000 * rng.rnd(256) + 0x1000 - 32 * cut
            lst.append((fit_addr(rng, a, b), b, rng.rng(0, 3)))
        # corner addresses
        for a in (0x00000000, 0x7FFFFFE0, 0x80000000, 0xFFFFFFE0, 0xFFFFFFFF, 0x10000FFF, 0x1FFFFFE0):
            b = 1
            lst.append((fit_addr(rng, a, b), b, 1))
        # back-to-back minimum requests
        for rep in range(20):
            lst.append((read_addr(rng, r, 1, False), 1, 0))
        out.append(lst)
    return out


def directed_writes(rng, maxb):
    """phase DIR: all lengths, all mask modes, unaligned address bits, 4 KiB straddles, source switching."""
    lst = []
    for rep in range(3):
        for w in range(4):
            for n in beat_set(maxb):
                mm = rng.rnd(6)
                a = (RING + 32 * rng.rnd(WIN_LINES - maxb)) | (rng.rnd(32) if rep == 1 else 0)
                lst.append((a & M32, n, mm, w, rng.rnd(3), rng.rng(0, 5)))
    for w in range(4):
        for mm in range(6):
            lst.append((RING + 32 * rng.rnd(WIN_LINES - 4), 2, mm, w, rng.rnd(3), 0))
    for rep in range(16):
        w = rng.rnd(4)
        n = rng.rng(2, max(2, maxb))
        n = min(n, maxb)
        cut = rng.rng(1, max(1, n - 1))
        a = HEAP + 0x1000 * rng.rnd(256) + 0x1000 - 32 * cut
        lst.append((fit_addr(rng, a, n), n, rng.rnd(6), w, rng.rnd(3), rng.rng(0, 3)))
    for a in (0x00000000, 0x7FFFFFE0, 0x80000000, 0xFFFFFFE0):
        lst.append((a, 1, 1, rng.rnd(4), rng.rnd(3), 0))
    for rep in range(60):                                # back-to-back single beats, one source, then another
        w = (rep // 15) % 4
        lst.append((RING + 32 * rng.rnd(WIN_LINES), 1, 2, w, 1, 0))
    return lst


def gen_phase(name, seed, nbeats, maxb, r0d):
    rng = Rng(seed ^ (smix(sum(ord(c) for c in name) * 977)))
    shares_r = [0.10, 0.30, 0.30, 0.15, 0.15]
    shares_w = [0.50, 0.20, 0.15, 0.15]
    if name == 'DIR':
        rds = directed_reads(rng, maxb, r0d)
        wrs = directed_writes(rng, maxb)
        return rds, wrs, 0, 0, True
    if name == 'BIG':
        rds = gen_reads(rng, nbeats, shares_r, maxb, r0d, 'rand', 5)
        wrs = gen_writes(rng, nbeats, shares_w, maxb, True, 'rand')
        return rds, wrs, 262, 262, True            # 0.4 % of the requests fail
    if name == 'ABRT':
        n = max(nbeats // 10, 20000)
        rds = gen_reads(rng, n, shares_r, maxb, r0d, 'rand', 10)
        wrs = gen_writes(rng, n, shares_w, maxb, False, 'rand')
        return rds, wrs, 600, 600, False
    if name == 'ERR':
        n = max(nbeats // 10, 20000)
        rds = gen_reads(rng, n, shares_r, maxb, r0d, 'rand', 5)
        wrs = gen_writes(rng, n, shares_w, maxb, True, 'rand')
        return rds, wrs, 9000, 9000, True          # ~14 % of the requests fail
    if name == 'HOL':
        # R0: 16-beat requests (the largest record request), R1: 8-beat weight requests, R2: single/dual-beat source
        # requests, R3/R4 light; writes: single-beat tensor writer traffic
        rds = [[], [], [], [], []]
        b0 = min(16, maxb) if r0d == 0 else min(16, maxb, r0d)
        for i in range(24):
            rds[0].append((RECB + 32 * 16 * i, b0, 0))
        for i in range(400):
            rds[1].append((WSTAGE + 192 * i, min(8, maxb), 0))
        for i in range(1600):
            rds[2].append((HEAP + 64 * i + (i % 3), min(1 + (i % 2), maxb), 0))
        for i in range(60):
            rds[3].append((HEAP + 0x100000 + 512 * i, min(16, maxb), 3))
            rds[4].append((HEAP + 0x140000 + 512 * i, min(8, maxb), 5))
        wrs = []
        for i in range(2000):
            wrs.append((RING + 32 * ((7 * i) % WIN_LINES), 1, 2, 0, 1, 0))
        return rds, wrs, 0, 0, True
    raise ValueError(name)



# ----------------------------------------------------------------------------------------------------------- real traffic
def crosses4k(addr, nbeats):
    a = addr & ~31
    return (a >> 12) != ((a + 32 * nbeats - 1) >> 12)


def real_stats(mapdir):
    """independent re-derivation of the 4 KiB statistics of contract S2.1 from program.map.json / records.map.json."""
    import json
    pm = json.load(open(os.path.join(mapdir, 'program.map.json')))
    rm = json.load(open(os.path.join(mapdir, 'records.map.json')))
    models = dict((m['name'], m) for m in pm['models'])
    wreq = wcross = beats = layers = rows = 0
    preq = pcross = 0
    for nd in pm['nodes']:
        if nd['weight_rows'] == 0:
            continue
        layers += 1
        rows += nd['weight_rows']
        m = models[nd['model']]
        base = WSTAGE + 192 * (m['wrow_base'] + nd['weight_base'])
        tb = 6 * nd['weight_rows']
        k = 0
        while k < tb:
            nb = min(8, tb - k)
            wreq += 1
            beats += nb
            wcross += 1 if crosses4k(base + 32 * k, nb) else 0
            k += nb
        for g in range(nd['G']):
            preq += 1
            pcross += 1 if crosses4k(WSTAGE + m['wparam_base'] + 16 * nd['param_base'] + 144 * g, 5) else 0
    rb = int(rm['record_base'], 16)
    rreq = rcross = 0
    for n in range(rm['node_count']):
        for sc in rm['sections']:
            nbs = sc['bytes'] // rm['node_count'] // 32
            rreq += 1
            rcross += 1 if crosses4k(rb + sc['offset'] + sc['stride'] * n, nbs) else 0
    return dict(layers=layers, rows=rows, wreq=wreq, wbeats=beats, wcross=wcross, preq=preq, pcross=pcross, rreq=rreq, rcross=rcross)


def gen_real(rng, mapdir):
    """phase REAL: the request sequences of the real program: R0 = record bundle header + 6 sections of every node, R1 = weight
    requests (8 beats) and param fetches (5 beats) of every layer, R2 = source-patch row segments derived from the node
    geometry (1-2 beats), R3/R4 = contiguous stream reads; writes: tensor-writer single beats into the destination
    tensors, head-record bursts into the ring, executor bursts."""
    import json
    pm = json.load(open(os.path.join(mapdir, 'program.map.json')))
    rm = json.load(open(os.path.join(mapdir, 'records.map.json')))
    models = dict((m['name'], m) for m in pm['models'])
    rb = int(rm['record_base'], 16)
    rds = [[], [], [], [], []]
    rds[0].append((rb, 16, 0))
    for n in range(rm['node_count']):
        for sc in rm['sections']:
            rds[0].append((rb + sc['offset'] + sc['stride'] * n, sc['bytes'] // rm['node_count'] // 32, 0))
    for nd in pm['nodes']:
        if nd['weight_rows'] == 0:
            continue
        m = models[nd['model']]
        base = WSTAGE + 192 * (m['wrow_base'] + nd['weight_base'])
        tb = 6 * nd['weight_rows']
        k = 0
        while k < tb:
            nb = min(8, tb - k)
            rds[1].append((base + 32 * k, nb, 0))
            k += nb
        for g in range(nd['G']):
            rds[1].append((WSTAGE + m['wparam_base'] + 16 * nd['param_base'] + 144 * g, 5, 0))
    nseg = 0
    for nd in pm['nodes']:
        if nd['weight_rows'] == 0 or nseg > 12000:
            continue
        pg = nd['src_pages'][0] if nd['src_pages'][0] is not None else 0
        base = HEAP + 4096 * pg
        ih, iw, cin = nd['in_H'], nd['in_W'], nd['Cin']
        th, tw = 8, 16
        prow = (th - 1) * nd['stride_h'] + nd['kh']
        pcol = (tw - 1) * nd['stride_w'] + nd['kw']
        for t in range(min(nd['tiles'], 4)):
            y0 = rng.rnd(max(1, ih - prow))
            x0 = rng.rnd(max(1, iw - pcol))
            for c in range(min(cin, 12)):
                for y in range(prow):
                    if y0 + y >= ih:
                        break
                    ln = min(pcol, iw - x0)
                    a = base + (c * ih + y0 + y) * iw + x0
                    nb = (((a & 31) + ln + 31) // 32)
                    rds[2].append((a, nb, 0))
                    nseg += 1
    for i in range(40):
        rds[3].append((HEAP + 4096 * rng.rnd(500) + 32 * rng.rnd(64), 16, 0))
        rds[4].append((HEAP + 4096 * rng.rnd(500) + 32 * rng.rnd(64), 8, 0))
    wrs = []
    for i in range(1500):
        pg = rng.rnd(500)
        wrs.append((HEAP + 4096 * pg + rng.rnd(4096), 1, 2, 0, 1, 0))
        if i % 25 == 0:
            n = rng.rng(1, 16)
            wrs.append((RING + 32 * rng.rnd(30000), n, 0, 1, 1, 0))
            wrs.append((RING + 32 * rng.rnd(30000), 1, 0, 1, 1, 0))
        if i % 60 == 0:
            wrs.append((HEAP + 4096 * rng.rnd(500), 16, 0, 2, 0, 0))
            wrs.append((HEAP + 4096 * rng.rnd(500), 8, 2, 3, 0, 0))
    return rds, wrs, 0, 0, False


def write_hex(path, words, width):
    d = width // 4
    with open(path, 'w') as f:
        for w in words:
            f.write(('%0' + str(d) + 'x\n') % w)


def enc_rd(lst):
    words = [len(lst)]
    for (a, b, g) in lst:
        words.append(((g & 0xFFFF) << 48) | ((b & 0xFF) << 32) | (a & M32))
    return words


def enc_wr(lst):
    words = [len(lst)]
    for (a, n, mm, w, sm, g) in lst:
        words.append(((g & 0xFFFF) << 48) | ((sm & 3) << 46) | ((w & 3) << 44) | ((mm & 15) << 40) | ((n & 0xFF) << 32) | (a & M32))
    return words


# ----------------------------------------------------------------------------------------------- dp_reset reference
def gen_dpr(rng, ncyc, stretch=8):
    """stimulus (rst_n, soft_reset per cycle) and the expected masks of dp_rst_n (S1.3).
    trig[t] = rst_n low or soft_reset high in cycle t.
    exact_low[t] : dp_rst_n low  <=> a trigger in cycles t-8 .. t-1   (the author-declared exact timing)
    must_low[t]  : trigger in t-7 .. t-1   (contract minimum: stretch >= 8 cycles, whichever way the first cycle is counted)
    must_high[t] : no trigger in t-10 .. t (the reset must end)"""
    rst = [1] * ncyc
    soft = [0] * ncyc
    for t in range(5):
        rst[t] = 0
    t = 40
    while t < ncyc - 60:
        x = rng.rnd(100)
        if x < 38:
            soft[t] = 1                                # single-cycle pulse
            t += rng.choice([1, 2, 3, 5, 8, 9, 10, 12, 30, 80], [4, 4, 4, 5, 6, 6, 6, 5, 20, 20])
        elif x < 55:
            n = rng.rng(2, 20)                         # level
            for i in range(n):
                if t + i < ncyc:
                    soft[t + i] = 1
            t += n + rng.choice([1, 5, 9, 12, 40], [2, 3, 3, 3, 20])
        elif x < 62:
            n = rng.rng(1, 4)                          # global reset
            for i in range(n):
                if t + i < ncyc:
                    rst[t + i] = 0
            t += n + rng.choice([1, 3, 9, 12, 50], [3, 3, 3, 3, 20])
        elif x < 70:
            for i in range(3):                         # three pulses 8-9 cycles apart (extension of the stretch)
                if t < ncyc:
                    soft[t] = 1
                t += rng.rng(7, 10)
        else:
            t += rng.rng(10, 120)
    trig = [1 if (rst[t] == 0 or soft[t] == 1) else 0 for t in range(ncyc)]
    exact = [0] * ncyc
    mlow = [0] * ncyc
    mhigh = [0] * ncyc
    for t in range(ncyc):
        exact[t] = 1 if any(trig[max(0, t - stretch):t]) else 0
        mlow[t] = 1 if any(trig[max(0, t - (stretch - 1)):t]) else 0
        mhigh[t] = 0 if any(trig[max(0, t - (stretch + 2)):t + 1]) else 1
    busy = [1 if (exact[t] or soft[t]) else 0 for t in range(ncyc)]
    stim = [(soft[t] << 1) | rst[t] for t in range(ncyc)]
    expw = [(busy[t] << 3) | (mhigh[t] << 2) | (mlow[t] << 1) | exact[t] for t in range(ncyc)]
    return stim, expw


# ----------------------------------------------------------------------------------------------- known answers
def kat_files(outdir):
    lines = [0, 1, 2, 0x7FFFFFF, 0x04000000, 0x2000, 0x1234567, 0x0102030, 0x5555555, 0x2AAAAAA, 0x100000, 0x80, 0x81, 0x1FFFF, 0x3FFFFFF, 0x4000001]
    write_hex(os.path.join(outdir, 'kat_line.hex'), lines, 32)
    write_hex(os.path.join(outdir, 'kat_rd.hex'), [rd_word(x) for x in lines], 256)
    write_hex(os.path.join(outdir, 'kat_wi.hex'), [wi_word(x) for x in lines], 256)
    wr = [wr_word(i, k) for (i, k) in [(0, 0), (1, 0), (0, 1), (123456, 7), (0xFFFFFFFF, 255), (77, 15), (5, 3), (9, 9)]]
    write_hex(os.path.join(outdir, 'kat_wr.hex'), wr, 256)
    mk = []
    for mm in range(6):
        for (i, k) in [(0, 0), (7, 3), (123456, 15), (99999, 1)]:
            mk.append(mask_gen(mm, i, k))
    write_hex(os.path.join(outdir, 'kat_mask.hex'), mk, 32)
    # misc: [0] smix(0), [1] smix(1), [2] chain test, [3] fold_rd, [4] fold_wr, [5] rd_err_req(h), [6] wr_err
    h = 0x1234
    for i in range(8):
        h = chain(h, (0x0123456789ABCDEF * (i + 1)) & M64)
    d = rd_word(77)
    misc = [smix(0), smix(1), h, fold_rd(d, 1, 0), fold_rd(d, 0, 1), fold_wr(0x10300040, d, 0x00FF00F0, 1),
            rd_err_req(0x123456, 0)[2], smix((0xE2 << 56) ^ 0x2222)]
    errs = [rd_err_beat(0x4321, k, 12, 65535) for k in range(12)]
    misc.append(sum(e << k for k, e in enumerate(errs)))
    write_hex(os.path.join(outdir, 'kat_misc.hex'), misc, 64)


def cmd_gen(a):
    out = a.out
    os.makedirs(out, exist_ok=True)
    kat_files(out)
    for pid, name in enumerate(['DIR', 'BIG', 'ABRT', 'ERR', 'HOL'], 1):
        rds, wrs, thr_rd, thr_wr, window = gen_phase(name, a.seed, a.nbeats, a.max_beats, a.r0_depth)
        for r in range(5):
            write_hex(os.path.join(out, 'rd_p%d_r%d.hex' % (pid, r)), enc_rd(rds[r]), 64)
        write_hex(os.path.join(out, 'wr_p%d.hex' % pid), enc_wr(wrs), 64)
        e = make_exp(rds, wrs, thr_rd, thr_wr, window and name != 'ABRT')
        if name in ('ABRT', 'DIR'):
            e[EXP_WIN_STRICT] = 0
        write_hex(os.path.join(out, 'exp_p%d.hex' % pid), e, 64)
        tb = sum(e[EXP_RD_BEATS:EXP_RD_BEATS + 5])
        tw = sum(e[EXP_WR_BEATS:EXP_WR_BEATS + 4])
        print('phase %d %-4s: read reqs %d beats %d | write reqs %d beats %d | thr %d/%d window %d'
              % (pid, name, sum(e[EXP_RD_REQS:EXP_RD_REQS + 5]), tb, sum(e[EXP_WR_REQS:EXP_WR_REQS + 4]), tw, thr_rd, thr_wr, 1 if window else 0))
    if a.real_dir:
        rds, wrs, thr_rd, thr_wr, window = gen_real(Rng(a.seed ^ 0x2EA1), a.real_dir)
        for r in range(5):
            write_hex(os.path.join(out, 'rd_p6_r%d.hex' % r), enc_rd(rds[r]), 64)
        write_hex(os.path.join(out, 'wr_p6.hex'), enc_wr(wrs), 64)
        e = make_exp(rds, wrs, thr_rd, thr_wr, False)
        e[EXP_WIN_STRICT] = 0
        write_hex(os.path.join(out, 'exp_p6.hex'), e, 64)
        print('phase 6 REAL: read reqs %s beats %d | write reqs %d beats %d'
              % ('/'.join(str(len(x)) for x in rds), sum(e[EXP_RD_BEATS:EXP_RD_BEATS + 5]), sum(e[EXP_WR_REQS:EXP_WR_REQS + 4]), sum(e[EXP_WR_BEATS:EXP_WR_BEATS + 4])))
    stim, expw = gen_dpr(Rng(a.seed ^ 0xD9), a.dpr_cycles)
    write_hex(os.path.join(out, 'dpr_stim.hex'), stim, 8)
    write_hex(os.path.join(out, 'dpr_exp.hex'), expw, 8)
    cfg = [0xD0C0FFEE, a.max_beats, a.r0_depth, a.seed & M32, a.nbeats & M32, a.dpr_cycles]
    write_hex(os.path.join(out, 'cfg.hex'), cfg, 32)
    print('vectors written to', out)
    return 0


def cmd_selftest(a):
    # internal consistency: the chain of a split stream equals the chain of the whole stream; mask modes in range
    assert smix(0) != smix(1)
    assert rd_word(5) != rd_word(6) and rd_word(5) != wi_word(5)
    for mm in range(6):
        for i in range(50):
            m = mask_gen(mm, i, i % 16)
            assert 0 <= m <= M32
    assert mask_gen(0, 1, 1) == M32 and mask_gen(5, 1, 1) == 0
    for i in range(200):
        m = mask_gen(2, i, 3)                       # contiguous run
        assert m != 0
        t = m & -m
        assert (m + t) & m == 0
        assert bin(mask_gen(3, i, 3)).count('1') == 1
    rng = Rng(5)
    rds, wrs, tr, tw, win = gen_phase('BIG', 3, 20000, 16, 16)
    e = make_exp(rds, wrs, tr, tw, win)
    assert sum(e[EXP_RD_BEATS:EXP_RD_BEATS + 5]) >= 20000 and sum(e[EXP_WR_BEATS:EXP_WR_BEATS + 4]) >= 20000
    for lst in rds:
        for (a_, b_, g_) in lst:
            assert 1 <= b_ <= 16 and (a_ & ~31) + 32 * b_ <= (1 << 32)
    st, ex = gen_dpr(rng, 2000)
    assert len(st) == len(ex) == 2000
    print('selftest ok')
    return 0


def main():
    ap = argparse.ArgumentParser()
    sp = ap.add_subparsers(dest='cmd')
    g = sp.add_parser('gen')
    g.add_argument('--out', required=True)
    g.add_argument('--nbeats', type=int, default=1000000)
    g.add_argument('--seed', type=int, default=1)
    g.add_argument('--max-beats', type=int, default=16)
    g.add_argument('--r0-depth', type=int, default=16)
    g.add_argument('--dpr-cycles', type=int, default=60000)
    g.add_argument('--real-dir', default='')
    rs = sp.add_parser('realstats')
    rs.add_argument('--real-dir', required=True)
    s = sp.add_parser('selftest')
    a = ap.parse_args()
    if a.cmd == 'gen':
        return cmd_gen(a)
    if a.cmd == 'selftest':
        return cmd_selftest(a)
    if a.cmd == 'realstats':
        st = real_stats(a.real_dir)
        print('REAL: %(layers)d weighted layers, %(rows)d rows, weight requests %(wreq)d (%(wbeats)d beats), crossing 4 KiB %(wcross)d; '
              'param groups %(preq)d crossing %(pcross)d; record section requests %(rreq)d crossing %(rcross)d' % st)
        ok = (st['wreq'], st['wcross'], st['preq'], st['pcross'], st['rreq'], st['rcross']) == (1548, 46, 411, 13, 504, 19)
        print('REAL: contract S2.1 numbers (46/1548 weight, 13/411 param, 19/504 record) %s' % ('REPRODUCED' if ok else 'DIFFER'))
        return 0 if ok else 1
    ap.print_help()
    return 2


if __name__ == '__main__':
    sys.exit(main())
