#!/usr/bin/env python3
"""gen_vectors.py - bit-exact test vectors for src/eits_golden.c (V0 engine slice).

Nothing here shares code with the C golden model. The expectations come from
three independent sources:

  * RQ8        scripts/requant_scalar_reference.py::requant_s8 - the project
               oracle, loaded with importlib from its absolute path. Called for
               every vector with shift 0..55.
  * SCALED32   exact rational rounding (fractions.Fraction, round-half-even).
               On every vector the clamp of this value is asserted equal to the
               oracle result, so the two models are tied to each other.
  * ACC / mac_error   block-sequential S32 accumulate written from
               hardware/fpga/rtl/eits_mac_pe.v: total = base + dot, overflow
               checked on EVERY block step (sticky), stored value wraps mod 2^32.
  * shift > 55 follows eits_requant_lane.v: RQ8 0, SCALED32 0, rq_error and
               scaled32_error both set.

Output (text, decimal, one vector per line):
  # EITS-VECTORS 1 seed=<s> R=<n> D=<n> oracle=<absolute path>
  R <acc> <m> <sh> <relu> <rq8> <scaled32> <rq_err> <s32_err>
  D <bias> <k> <a[0..16k-1]> <w[0..16k-1]> <acc> <mac_err>
tests/host_golden_check.c reads this file and checks every line against
src/eits_golden.c.

Usage: python3 -B tools/gen_vectors.py --out <file> [--seed N] [--scale F]
"""
import sys
sys.dont_write_bytecode = True   # never drop __pycache__ next to the oracle or this file

import argparse
import importlib.util
import os
import random
from fractions import Fraction

HERE = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.abspath(os.path.join(HERE, "..", "..", "..", ".."))
DEFAULT_ORACLE = os.path.join(REPO_ROOT, "scripts", "requant_scalar_reference.py")

S32_MIN, S32_MAX = -2**31, 2**31 - 1
M_MAX = 0xFFFFFF


def load_oracle(path):
    """Import requant_s8 from `path` (absolute) without writing bytecode."""
    path = os.path.abspath(path)
    spec = importlib.util.spec_from_file_location("requant_scalar_reference", path)
    if spec is None or spec.loader is None:
        raise SystemExit("cannot load oracle from %s" % path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod.requant_s8, path


# ---------------------------------------------------------------- models ----

def expect_requant(oracle, acc, m, sh, relu):
    """-> (rq8, scaled32, rq_err, s32_err) following eits_requant_lane.v."""
    if sh > 55:
        return 0, 0, 1, 1
    r = round(Fraction(acc * m, 1 << sh))          # exact RNE (round-half-even)
    q = oracle(acc, m, sh, relu=bool(relu))        # project oracle (clamped S8)
    lo = 0 if relu else -128
    ref = lo if r < lo else (127 if r > 127 else r)
    if q != ref:
        raise AssertionError("oracle/Fraction mismatch acc=%d m=%d sh=%d relu=%d: %d vs %d"
                             % (acc, m, sh, relu, q, ref))
    fits = S32_MIN <= r <= S32_MAX
    return q, (r if fits else 0), 0, (0 if fits else 1)


def expect_acc(bias, a_blocks, w_blocks):
    """-> (acc, mac_err) following eits_mac_pe.v (per-step overflow, sticky)."""
    acc = bias
    err = 0
    for a, w in zip(a_blocks, w_blocks):
        dot = sum(x * y for x, y in zip(a, w))
        total = acc + dot
        if not (S32_MIN <= total <= S32_MAX):
            err = 1
        acc = ((total + 2**31) % 2**32) - 2**31      # two's-complement wrap
    return acc, err


def make_tie(rng, sh):
    """(acc, m) with |acc*m| mod 2^sh == 2^(sh-1) exactly (a round-half tie)."""
    t = sh - 1                                       # v2(acc) + v2(m) must equal t
    a = rng.randint(max(0, t - 23), min(t, 31))
    b = t - a
    if a == 31:
        acc = -2**31
    else:
        lim = (1 << (31 - a)) - 1                    # largest odd magnitude
        u = 2 * rng.randint(0, (lim - 1) // 2) + 1
        acc = (u << a) * rng.choice((-1, 1))
    vlim = (1 << (24 - b)) - 1
    v = 2 * rng.randint(0, (vlim - 1) // 2) + 1
    m = v << b
    assert abs(acc * m) % (1 << sh) == (1 << (sh - 1)), (acc, m, sh)
    assert S32_MIN <= acc <= S32_MAX and 0 < m <= M_MAX
    return acc, m


# --------------------------------------------------------- R vector sets ----

def r_uniform(rng, n):
    for _ in range(n):
        yield (rng.randint(S32_MIN, S32_MAX), rng.randint(0, M_MAX),
               rng.randint(0, 55), rng.randint(0, 1))


def r_calibrated(rng, n):
    """Shift chosen so the result lands around +-2^6..2^9 (mid-range S8 values)."""
    for _ in range(n):
        bits = rng.randint(1, 31)
        acc = rng.randint(-(1 << bits), (1 << bits) - 1)
        m = rng.randint(1, M_MAX)
        target = rng.randint(5, 10)
        sh = max(0, min(55, m.bit_length() + max(1, abs(acc).bit_length()) - target))
        yield acc, m, sh, rng.randint(0, 1)


def r_small_dense(rng, n):
    """Tiny operands: exact ties and near-ties occur naturally."""
    for _ in range(n):
        yield (rng.randint(-600, 600), rng.randint(0, 40), rng.randint(0, 6),
               rng.randint(0, 1))


def r_ties(rng, n):
    for i in range(n):
        sh = 1 + (i % 55)
        acc, m = make_tie(rng, sh)
        yield acc, m, sh, rng.randint(0, 1)


def r_near_ties_m1(rng, n):
    """M = 1, acc = tie +-1 (one count above / below the halfway point)."""
    for i in range(n):
        sh = 1 + (i % 31)
        maxodd = (S32_MAX - 1) >> (sh - 1)
        o = 2 * rng.randint(0, (maxodd + 1) // 2 - 1) + 1
        d = rng.choice((-1, 1))
        acc = ((o << (sh - 1)) + d) * rng.choice((-1, 1))
        yield acc, 1, sh, rng.randint(0, 1)


def r_edges():
    accs = [S32_MIN, S32_MIN + 1, -2**30, -65536, -129, -128, -127, -2, -1, 0, 1, 2,
            127, 128, 129, 65536, 2**30, S32_MAX - 1, S32_MAX]
    ms = [0, 1, 2, 3, 0x7FFFFF, 0x800000, 0x800001, 0xFFFFFE, 0xFFFFFF]
    shs = [0, 1, 2, 23, 24, 31, 32, 54, 55]
    for acc in accs:
        for m in ms:
            for sh in shs + [56, 57, 60, 63]:
                for relu in (0, 1):
                    yield acc, m, sh, relu


def r_s8_boundary():
    """Results exactly at / around every S8 clamp point, for M = 1."""
    for sh in range(0, 9):
        half = (1 << (sh - 1)) if sh else None
        deltas = [-1, 0, 1]
        if half is not None:
            deltas += [half - 1, half, half + 1]
        for k in range(-130, 131):
            for d in deltas:
                acc = k * (1 << sh) + d
                if S32_MIN <= acc <= S32_MAX:
                    for relu in (0, 1):
                        yield acc, 1, sh, relu


def r_s32_boundary(rng, n):
    """Rounded result within +-3 of the S32 limits (scaled32 fits / does not fit)."""
    got = 0
    tries = 0
    while got < n and tries < 40 * n:
        tries += 1
        sh = rng.randint(0, 55)
        m = rng.randint(1, M_MAX)
        sign = rng.choice((-1, 1))
        target = sign * (2**31) + rng.randint(-2, 2)
        acc0 = round(Fraction(target * (1 << sh), m))
        for acc in (acc0 - 1, acc0, acc0 + 1):
            if not (S32_MIN <= acc <= S32_MAX):
                continue
            r = round(Fraction(acc * m, 1 << sh))
            if abs(r - sign * 2**31) <= 3:
                yield acc, m, sh, rng.randint(0, 1)
                got += 1


# --------------------------------------------------------- D vector sets ----

def s8(rng):
    return rng.randint(-128, 127)


def d_vectors(rng, n):
    for i in range(n):
        k = rng.randint(1, 4)
        kind = i % 6
        if kind == 0:                                # uniform random
            a = [[s8(rng) for _ in range(16)] for _ in range(k)]
            w = [[s8(rng) for _ in range(16)] for _ in range(k)]
        elif kind == 1:                              # extreme positive (-128 * -128)
            a = [[-128] * 16 for _ in range(k)]
            w = [[-128] * 16 for _ in range(k)]
        elif kind == 2:                              # extreme negative
            a = [[-128] * 16 for _ in range(k)]
            w = [[127] * 16 for _ in range(k)]
        elif kind == 3:                              # sparse
            a = [[s8(rng) if rng.random() < 0.2 else 0 for _ in range(16)] for _ in range(k)]
            w = [[s8(rng) if rng.random() < 0.5 else 0 for _ in range(16)] for _ in range(k)]
        elif kind == 4:                              # saturated values only
            pick = (-128, -127, 126, 127, 0)
            a = [[rng.choice(pick) for _ in range(16)] for _ in range(k)]
            w = [[rng.choice(pick) for _ in range(16)] for _ in range(k)]
        else:                                        # sign-alternating blocks
            sa = [rng.choice((-1, 1)) for _ in range(k)]
            a = [[127 * sa[b] for _ in range(16)] for b in range(k)]
            w = [[127 * rng.choice((-1, 1)) for _ in range(16)] for _ in range(k)]
        sel = rng.randint(0, 9)
        # distance to the S32 edge: tiny, medium or up to the largest possible 4-block sum
        reach = rng.choice((rng.randint(0, 1024), rng.randint(0, 300000), rng.randint(0, 2 * 1048576)))
        if sel < 2:
            bias = rng.randint(S32_MIN, S32_MAX)
        elif sel < 5:
            bias = S32_MAX - reach                           # near the top: overflows often
        elif sel < 8:
            bias = S32_MIN + reach                           # near the bottom
        else:
            bias = rng.randint(-1048576, 1048576)
        acc, err = expect_acc(bias, a, w)
        yield bias, k, a, w, acc, err


# ------------------------------------------------------------------ main ----

def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--out", required=True, help="output vector file")
    ap.add_argument("--seed", type=int, default=20261107)
    ap.add_argument("--scale", type=float, default=1.0,
                    help="scale the random sets (1.0 = ~286k R + 60k D vectors)")
    ap.add_argument("--oracle", default=os.environ.get("EITS_REQUANT_REF", DEFAULT_ORACLE),
                    help="path of scripts/requant_scalar_reference.py")
    args = ap.parse_args()

    oracle, oracle_path = load_oracle(args.oracle)
    rng = random.Random(args.seed)
    sc = lambda n: max(1, int(n * args.scale))

    def r_all():
        yield from r_edges()
        yield from r_s8_boundary()
        yield from r_uniform(rng, sc(100000))
        yield from r_calibrated(rng, sc(60000))
        yield from r_small_dense(rng, sc(30000))
        yield from r_ties(rng, sc(40000))
        yield from r_near_ties_m1(rng, sc(10000))
        yield from r_s32_boundary(rng, sc(15000))

    n_r = n_d = 0
    stats = {"tie": 0, "sh0": 0, "sh55": 0, "m0": 0, "mmax": 0, "relu1": 0, "rq_err": 0,
             "s32_err": 0, "clamp_hi": 0, "clamp_lo": 0, "mac_err": 0}
    body = []
    for acc, m, sh, relu in r_all():
        rq8, sc32, rq_err, s32_err = expect_requant(oracle, acc, m, sh, relu)
        body.append("R %d %d %d %d %d %d %d %d\n" % (acc, m, sh, relu, rq8, sc32, rq_err, s32_err))
        n_r += 1
        if 1 <= sh <= 55 and abs(acc * m) % (1 << sh) == (1 << (sh - 1)):
            stats["tie"] += 1
        stats["sh0"] += sh == 0
        stats["sh55"] += sh == 55
        stats["m0"] += m == 0
        stats["mmax"] += m == M_MAX
        stats["relu1"] += relu == 1
        stats["rq_err"] += rq_err
        stats["s32_err"] += s32_err
        stats["clamp_hi"] += (sh <= 55 and rq8 == 127)
        stats["clamp_lo"] += (sh <= 55 and rq8 == (0 if relu else -128))
    for bias, k, a, w, acc, err in d_vectors(rng, sc(60000)):
        flat_a = [x for blk in a for x in blk]
        flat_w = [x for blk in w for x in blk]
        body.append("D %d %d %s %s %d %d\n" % (bias, k, " ".join(map(str, flat_a)),
                                               " ".join(map(str, flat_w)), acc, err))
        n_d += 1
        stats["mac_err"] += err

    with open(args.out, "w") as f:
        f.write("# EITS-VECTORS 1 seed=%d R=%d D=%d oracle=%s\n" % (args.seed, n_r, n_d, oracle_path))
        f.writelines(body)

    print("gen_vectors: R=%d D=%d seed=%d -> %s" % (n_r, n_d, args.seed, args.out))
    print("gen_vectors: oracle=%s" % oracle_path)
    print("gen_vectors: coverage " + " ".join("%s=%d" % kv for kv in sorted(stats.items())))
    # self-checks of the vector set itself
    need = {"tie": 20000, "sh0": 100, "sh55": 100, "m0": 100, "mmax": 100, "relu1": 1000,
            "rq_err": 100, "s32_err": 1000, "clamp_hi": 1000, "clamp_lo": 1000, "mac_err": 5000}
    if args.scale >= 1.0:
        bad = [k for k, v in need.items() if stats[k] < v]
        if n_r < 200000 or bad:
            raise SystemExit("gen_vectors: coverage too low: R=%d, short=%s" % (n_r, bad))
    return 0


if __name__ == "__main__":
    sys.exit(main())
