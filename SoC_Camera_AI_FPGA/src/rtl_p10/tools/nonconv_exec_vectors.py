#!/usr/bin/env python3
"""nonconv_exec_vectors.py - stimulus/expected vectors for tb_eits_p10_nonconv_exec (MEAN36).

    nonconv_exec_vectors.py --out DIR [--golden DIR] [--no-golden] [--seed N]

Writes below DIR (never into the package):
  nc_manifest.txt  first line N, then one line per case: "<idx> <src_page> <dst_page> <name>"
  nc_c<idx>_in.hex 108 lines x 64 hex digits = the 96x6x6 S8 input tensor (CHW), one 32 B beat per
                   line, byte 0 = least significant byte (same convention as stage.hex256)
  nc_c<idx>_exp.hex 3 lines x 64 hex digits = the 96x1x1 expected output tensor (96 B)

Expected values: floor((sum + 18) / 36) per channel (positive half-up mean of 36 S8 samples).
Self checks before anything is written: (1) the multiplier-free quotient of eits_mean_vector,
t = (sum + 18) >> 2 and floor(t * 1821 / 2**14), equals the closed form for every possible
sum 0..36*127; (2) for the two helmet golden cases (golden_io, SHA-256 checked) the input is the
output tensor of node 57 (b6_pw), the expected tensor is the golden node 58 (gap6) and the closed
form reproduces it byte for byte.  Exit: 0 ok, 1 FAIL, 3 BLOCKED (golden data missing).
Python 3.9, standard library only.
"""
import argparse
import os
import random
import sys

sys.dont_write_bytecode = True

C, N = 96, 36                 # channels, samples per channel (6x6)
BEATS = (C * N) // 32         # 108


def mean36(s):
    return (s + 18) // 36


def mean36_hw(s):
    t = (s + 18) >> 2
    return (t * 1821) >> 14


def check_formula():
    for s in range(0, 36 * 127 + 1):
        if mean36(s) != mean36_hw(s):
            raise SystemExit("FAIL: formula mismatch at sum %d" % s)


def expect(data):
    assert len(data) == C * N and all(0 <= b <= 127 for b in data)
    return bytes(mean36(sum(data[c * N:(c + 1) * N])) for c in range(C))


def beat_lines(buf):
    assert len(buf) % 32 == 0
    return ["".join("%02x" % b for b in reversed(buf[o:o + 32])) for o in range(0, len(buf), 32)]


def spread(total):
    """36 values 0..127 with the given sum, as even as possible."""
    q, r = divmod(total, N)
    return [q + (1 if i < r else 0) for i in range(N)]


def synthetic_cases(rng):
    cases = []
    cases.append(("zeros", bytes(C * N)))
    cases.append(("all127", bytes([127] * (C * N))))
    cases.append(("chan_ramp", bytes(min(127, c) for c in range(C) for _ in range(N))))
    cases.append(("sample_ramp", bytes((s * 3) % 128 for _ in range(C) for s in range(N))))
    for k in (17, 18):                    # rounding boundary: (36k+17+18)/36 = k, (36k+18+18)/36 = k+1
        data = bytearray()
        for c in range(C):
            kk = (c * 127) // (C - 1) if (36 * ((c * 127) // (C - 1)) + k) <= 36 * 127 else 126
            data += bytes(spread(min(36 * kk + k, 36 * 127)))
        cases.append(("threshold_%d" % k, bytes(data)))
    data = bytearray()
    for c in range(C):                    # a single large sample, rest zero
        row = [0] * N
        row[rng.randrange(N)] = 127
        data += bytes(row)
    cases.append(("single_127", bytes(data)))
    for i in range(6):
        cases.append(("random_%d" % i, bytes(rng.randrange(128) for _ in range(C * N))))
    data = bytearray()
    for c in range(C):                    # alternating 0/127 per channel parity, mixed sums
        data += bytes((127 if (s + c) % 2 else 0) for s in range(N))
    cases.append(("checker", bytes(data)))
    return cases


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--out", required=True)
    ap.add_argument("--golden", default=None)
    ap.add_argument("--no-golden", action="store_true")
    ap.add_argument("--seed", type=int, default=20261111)
    a = ap.parse_args()
    check_formula()
    cases = []                            # (name, src_page, dst_page, input, expected)
    if not a.no_golden:
        here = os.path.dirname(os.path.abspath(__file__))
        gdir = os.path.normpath(os.path.join(here, "..", "..", "..", "Verification", "analysis"))
        sys.path.insert(0, gdir)
        import golden_io as gio
        try:
            g = gio.Golden(a.golden)
            for case in ("case00", "case01"):
                t57 = g.node_output("helmet", case, "b6_pw")      # node 57 (model index 10)
                t58 = g.node_output("helmet", case, "gap6")       # node 58 (model index 11)
                if t57.shape != (96, 6, 6) or t58.shape != (96, 1, 1):
                    raise SystemExit("FAIL: unexpected golden shapes %r %r" % (t57.shape, t58.shape))
                data = bytes(v & 0xFF for v in t57.values())
                if any(v < 0 for v in t57.values()):
                    raise SystemExit("FAIL: node 57 output has negative lanes (%s)" % case)
                exp = bytes(v & 0xFF for v in t58.values())
                if expect(data) != exp:
                    raise SystemExit("FAIL: closed form != golden node 58 (%s)" % case)
                cases.append(("golden_%s" % case, 0, 1, data, exp))
                if case == "case00":
                    cases.append(("golden_%s_moved" % case, 13, 47, data, exp))
        except gio.GoldenBlocked as e:
            print("BLOCKED: %s" % e)
            return 3
        except gio.GoldenError as e:
            print("FAIL: %s" % e)
            return 1
    rng = random.Random(a.seed)
    for name, data in synthetic_cases(rng):
        sp = rng.randrange(64)
        dp = rng.randrange(64)
        while dp == sp:
            dp = rng.randrange(64)
        cases.append((name, sp, dp, data, expect(data)))
    os.makedirs(a.out, exist_ok=True)
    with open(os.path.join(a.out, "nc_manifest.txt"), "w") as f:
        f.write("%d\n" % len(cases))
        for i, (name, sp, dp, _, _) in enumerate(cases):
            f.write("%d %d %d %s\n" % (i, sp, dp, name))
    for i, (_, _, _, data, exp) in enumerate(cases):
        with open(os.path.join(a.out, "nc_c%d_in.hex" % i), "w") as f:
            f.write("\n".join(beat_lines(data)) + "\n")
        with open(os.path.join(a.out, "nc_c%d_exp.hex" % i), "w") as f:
            f.write("\n".join(beat_lines(exp)) + "\n")
    print("NONCONV-VECTORS: PASS cases=%d (golden %s) out=%s"
          % (len(cases), "off" if a.no_golden else "on", a.out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
