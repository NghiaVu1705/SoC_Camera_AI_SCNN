#!/usr/bin/env python3
"""check_jobs.py - independent check of the firmware's self-test job table.

Input: the text dump written by tests/host_jobs_dump.c (job inputs plus the
results of the C golden model). For every job, pixel and lane this script
re-computes ACC / mac_error / RQ8 / SCALED32 / rq_error / scaled32_error with the
Python models of tools/gen_vectors.py (project oracle requant_s8 + exact
Fraction rounding + eits_mac_pe.v accumulate) and compares everything with the C
golden results. It then asserts that the table covers the required categories:

  a  K=4 N=8 random, ReLU off, bias in [-2^20, 2^20], SH 0..55
  b  K=1 N=1 ReLU            c  K=2 N=5 SKIP_RQ
  d  all -128 data with a large bias, SH 0 and 55, M 0 and 0xFFFFFF, constructed
     round-half ties (both rounding outcomes, both signs), S8 / S32 boundaries
  e  S32 overflow flagged (also the sticky case: intermediate overflow although
     the exact total fits) and lanes landing exactly on INT32_MAX / INT32_MIN
  f  SH > 55 on lanes of a normal job (RQ8 0, SCALED32 0, rq_error)
"""
import sys
sys.dont_write_bytecode = True

import argparse
import os

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import gen_vectors as gv   # noqa: E402  (independent models shared with gen_vectors.py)

S32_MIN, S32_MAX = gv.S32_MIN, gv.S32_MAX
N_PE = 12


def parse(path):
    jobs = []
    cur = None
    with open(path) as f:
        for line in f:
            t = line.split()
            if not t or t[0] == "#":
                continue
            if t[0] == "JOB":
                cur = {"idx": int(t[1]), "name": t[2], "n": int(t[3]), "k": int(t[4]),
                       "relu": int(t[5]), "skip": int(t[6]), "src": {}, "wgt": {}, "exp": {}}
            elif t[0] == "BIAS":
                cur["bias"] = [int(x) for x in t[1:]]
            elif t[0] == "M":
                cur["m"] = [int(x) for x in t[1:]]
            elif t[0] == "SH":
                cur["sh"] = [int(x) for x in t[1:]]
            elif t[0] == "SRC":
                cur["src"][(int(t[1]), int(t[2]))] = [int(x) for x in t[3:]]
            elif t[0] == "WGT":
                cur["wgt"][(int(t[1]), int(t[2]))] = [int(x) for x in t[3:]]
            elif t[0] == "EXP":
                v = [int(x) for x in t[2:]]
                cur["exp"][int(t[1])] = {"acc": v[0:12], "rq8": v[12:24], "sc32": v[24:36],
                                         "fa": v[36], "fb": v[37]}
            elif t[0] == "END":
                jobs.append(cur)
                cur = None
    return jobs


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dump", required=True)
    ap.add_argument("--oracle", default=gv.DEFAULT_ORACLE)
    args = ap.parse_args()

    oracle, oracle_path = gv.load_oracle(args.oracle)
    jobs = parse(args.dump)
    if not jobs:
        print("CHECK-JOBS: FAIL empty dump")
        return 1

    bad = 0
    lanes = 0
    cov = dict(ties=0, tie_up=0, tie_stay=0, tie_neg=0, tie_pos=0, mac_err=0, sticky=0, at_max=0, at_min=0,
               sh_err=0, s32_err=0, relu_jobs=0, clamp_hi=0, clamp_lo=0, sh0=0, sh55=0, mmax=0, m0=0,
               skip_badshift=0)
    shapes = set()
    cat = dict(a=False, b=False, c=False, d_neg=False, d_bigbias=False)

    for j in jobs:
        n, k = j["n"], j["k"]
        shapes.add((k, n))
        if j["relu"] and not j["skip"]:
            cov["relu_jobs"] += 1
        if k == 4 and n == 8 and not j["relu"] and not j["skip"] and \
                all(-(1 << 20) <= b <= (1 << 20) for b in j["bias"]) and all(0 <= s <= 55 for s in j["sh"]):
            cat["a"] = True
        if k == 1 and n == 1 and j["relu"] and not j["skip"]:
            cat["b"] = True
        if k == 2 and n == 5 and j["skip"]:
            cat["c"] = True
        if k == 4 and n == 8 and all(x == -128 for v in j["src"].values() for x in v) and \
                all(x == -128 for v in j["wgt"].values() for x in v):
            cat["d_neg"] = True
            if any(abs(b) >= (1 << 30) for b in j["bias"]):
                cat["d_bigbias"] = True
        if j["skip"] and any(s > 55 for s in j["sh"]):
            cov["skip_badshift"] += 1

        for p in range(n):
            e = j["exp"][p]
            fa = fb = 0
            for lane in range(N_PE):
                a_blocks = [j["src"][(p, b)] for b in range(k)]
                w_blocks = [j["wgt"][(b, lane)] for b in range(k)]
                acc, merr = gv.expect_acc(j["bias"][lane], a_blocks, w_blocks)
                exact_total = j["bias"][lane] + sum(sum(x * y for x, y in zip(a, w))
                                                    for a, w in zip(a_blocks, w_blocks))
                if j["skip"]:
                    rq8 = sc32 = rqe = s32e = 0
                else:
                    rq8, sc32, rqe, s32e = gv.expect_requant(oracle, acc, j["m"][lane], j["sh"][lane], j["relu"])
                fa |= (merr << lane) | (rqe << (16 + lane))
                fb |= s32e << lane
                got = (e["acc"][lane], e["rq8"][lane], e["sc32"][lane])
                if got != (acc, rq8, sc32):
                    bad += 1
                    if bad <= 10:
                        print("CHECK-JOBS: MISMATCH job=%d(%s) pix=%d lane=%d C=%s python=%s"
                              % (j["idx"], j["name"], p, lane, got, (acc, rq8, sc32)))
                lanes += 1

                # coverage bookkeeping (non-skip jobs only for the requant categories)
                cov["mac_err"] += merr
                if merr and S32_MIN <= exact_total <= S32_MAX:
                    cov["sticky"] += 1
                if not merr and acc == S32_MAX:
                    cov["at_max"] += 1
                if not merr and acc == S32_MIN:
                    cov["at_min"] += 1
                if not j["skip"]:
                    sh, m = j["sh"][lane], j["m"][lane]
                    cov["sh_err"] += sh > 55
                    cov["s32_err"] += s32e
                    cov["sh0"] += sh == 0
                    cov["sh55"] += sh == 55
                    cov["mmax"] += m == gv.M_MAX
                    cov["m0"] += m == 0
                    cov["clamp_hi"] += (sh <= 55 and rq8 == 127)
                    cov["clamp_lo"] += (sh <= 55 and rq8 == (0 if j["relu"] else -128))
                    if 1 <= sh <= 55 and abs(acc * m) % (1 << sh) == (1 << (sh - 1)):
                        cov["ties"] += 1
                        q = abs(acc * m) >> sh
                        cov["tie_up" if q & 1 else "tie_stay"] += 1
                        cov["tie_neg" if acc < 0 else "tie_pos"] += 1
                    if sh > 55 and not (rq8 == 0 and sc32 == 0 and rqe == 1):
                        bad += 1
                        print("CHECK-JOBS: FAIL job=%d lane=%d sh>55 must give rq8=0 sc32=0 rq_error" % (j["idx"], lane))
            if (e["fa"], e["fb"]) != (fa, fb):
                bad += 1
                if bad <= 10:
                    print("CHECK-JOBS: MISMATCH job=%d(%s) pix=%d flags C=(%d,%d) python=(%d,%d)"
                          % (j["idx"], j["name"], p, e["fa"], e["fb"], fa, fb))

    need = [
        ("a: K=4 N=8 random ReLU-off job", cat["a"]),
        ("b: K=1 N=1 ReLU job", cat["b"]),
        ("c: K=2 N=5 SKIP_RQ job", cat["c"]),
        ("c2: SKIP_RQ job with illegal shifts", cov["skip_badshift"] >= 1),
        ("d: all -128 activations and weights, K=4 N=8", cat["d_neg"]),
        ("d: ... with a large bias (|bias| >= 2^30)", cat["d_bigbias"]),
        ("d: shift 0 lanes >= 10", cov["sh0"] >= 10),
        ("d: shift 55 lanes >= 10", cov["sh55"] >= 10),
        ("d: M = 0xFFFFFF lanes >= 10", cov["mmax"] >= 10),
        ("d: M = 0 lanes >= 3", cov["m0"] >= 3),
        ("d: exact RNE ties >= 60", cov["ties"] >= 60),
        ("d: ties round up AND stay (even/odd quotient)", cov["tie_up"] >= 10 and cov["tie_stay"] >= 10),
        ("d: ties of both signs", cov["tie_neg"] >= 10 and cov["tie_pos"] >= 10),
        ("d: S8 clamp hit high and low", cov["clamp_hi"] >= 10 and cov["clamp_lo"] >= 10),
        ("d: scaled32_error lanes >= 20", cov["s32_err"] >= 20),
        ("e: mac_error lanes >= 20", cov["mac_err"] >= 20),
        ("e: sticky overflow (exact total fits S32)", cov["sticky"] >= 2),
        ("e: lanes exactly at INT32_MAX and INT32_MIN without flag", cov["at_max"] >= 2 and cov["at_min"] >= 2),
        ("f: SH > 55 lanes >= 6", cov["sh_err"] >= 6),
        ("ReLU jobs >= 3", cov["relu_jobs"] >= 3),
        ("K = 1..4 all present", {1, 2, 3, 4} <= {s[0] for s in shapes}),
        ("N covers 1, 3, 5, 7, 8", {1, 3, 5, 7, 8} <= {s[1] for s in shapes}),
    ]
    miss = [name for name, ok in need if not ok]
    for name in miss:
        print("CHECK-JOBS: coverage FAIL " + name)

    print("CHECK-JOBS: jobs=%d lanes=%d oracle=%s" % (len(jobs), lanes, oracle_path))
    print("CHECK-JOBS: coverage " + " ".join("%s=%d" % kv for kv in sorted(cov.items())))
    ok = (bad == 0 and not miss)
    print("CHECK-JOBS: %s (C golden vs Python on %d lanes, %d coverage rules)"
          % ("PASS" if ok else "FAIL", lanes, len(need)))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
