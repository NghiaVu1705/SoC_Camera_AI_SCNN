#!/usr/bin/env python3
"""check_cam.py - unit-level check of the camera helpers (src/eits_cam.c) against the
independent Python model tools/cam_model.py, using the dump of tests/host_cam_check.c:

  * RGB565 -> gray for ALL 65536 words (exact against the integer formula, and within one
    level of the floating-point BT.601 luma of the expanded colour);
  * the ASCII ramp for every gray value; gray statistics and the 40x22 ASCII preview of a test
    image; the PGM byte stream (header + 14400 bytes);
  * the 12-filter bank: every kernel against its formula, S8 range, zero sums of the edge
    kernels, and that a pattern matching the kernel with +-40 gray levels of amplitude lands
    in 32..127 after requant (the filters use a good part of the S8 range, without
    saturating);
  * cam_build_job(): the 8 adjacent 4x4 windows of the centre strip (S8 = gray - 128) and the
    per-lane weights / bias / M / SH.
"""
import sys
sys.dont_write_bytecode = True

import argparse
import os
import subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import cam_model as cm          # noqa: E402
import gen_vectors as gv        # noqa: E402  (load_oracle)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", required=True, help="host_cam_check binary")
    ap.add_argument("--oracle", default=gv.DEFAULT_ORACLE)
    args = ap.parse_args()

    oracle, _ = gv.load_oracle(args.oracle)
    out = subprocess.run([args.exe], check=True, stdout=subprocess.PIPE, universal_newlines=True).stdout.splitlines()
    bad = []

    gray_c, ramp_c, filt_c, art_c = {}, {}, {}, {}
    tstat = pgm = None
    job_geo, src_c, wgt_c, lane_c = None, {}, {}, {}
    for ln in out:
        t = ln.split(" ")
        if t[0] == "G":
            gray_c[int(t[1])] = int(t[2])
        elif t[0] == "R":
            ramp_c[int(t[1])] = int(t[2])
        elif t[0] == "F":
            filt_c[int(t[1])] = (t[2], int(t[3]), int(t[4]), int(t[5]), [int(x) for x in t[6:22]])
        elif t[0] == "T":
            tstat = tuple(int(x) for x in t[1:4])
        elif t[0] == "A":
            art_c[int(t[1])] = ln.split(" ", 2)[2]
        elif t[0] == "P":
            pgm = (int(t[1]), int(t[2]), int(t[3]))
        elif t[0] == "J":
            job_geo = tuple(int(x) for x in t[1:5])
        elif t[0] == "S":
            src_c[int(t[1])] = [int(x) for x in t[2:18]]
        elif t[0] == "W":
            wgt_c[int(t[1])] = [int(x) for x in t[2:18]]
        elif t[0] == "B":
            lane_c[int(t[1])] = tuple(int(x) for x in t[2:5])

    # ---- gray conversion: all 65536 words ----
    if len(gray_c) != 65536:
        bad.append("gray table has %d entries" % len(gray_c))
    worst = 0.0
    for v in range(65536):
        g = cm.gray565(v)
        if gray_c.get(v) != g:
            bad.append("gray(0x%04x): C=%s python=%d" % (v, gray_c.get(v), g))
            if len(bad) > 8:
                break
        r5, g6, b5 = (v >> 11) & 31, (v >> 5) & 63, v & 31
        r, gg, b = (r5 << 3) | (r5 >> 2), (g6 << 2) | (g6 >> 4), (b5 << 3) | (b5 >> 2)
        luma = 0.299 * r + 0.587 * gg + 0.114 * b
        worst = max(worst, abs(g - luma))
    if worst > 1.0:
        bad.append("integer gray differs from the float luma by %.3f (> 1)" % worst)
    for v, expect in ((0x0000, 0), (0xFFFF, 255)):
        if gray_c.get(v) != expect:
            bad.append("gray(0x%04x) must be %d" % (v, expect))

    # ---- ramp ----
    for g in range(256):
        if ramp_c.get(g) != ord(cm.ramp_char(g)):
            bad.append("ramp char of gray %d: C=%s python=%r" % (g, ramp_c.get(g), cm.ramp_char(g)))
            break
    if cm.ramp_char(0) != " " or cm.ramp_char(255) != "@":
        bad.append("the ramp must run from ' ' (dark) to '@' (bright)")

    # ---- statistics, preview, pgm of the test image A ----
    img = [(7 * i + i // 160) & 255 for i in range(cm.N_PIX)]
    if tstat != cm.stats(img):
        bad.append("stats: C=%s python=%s" % (tstat, cm.stats(img)))
    rows = cm.ascii_rows(img)
    for r in range(cm.ART_H):
        if art_c.get(r) != rows[r]:
            bad.append("ascii row %d: C=%r python=%r" % (r, art_c.get(r), rows[r]))
            break
    if pgm != (14 + cm.N_PIX, 1, sum(img)):
        bad.append("pgm stream: C=%s expected=%s" % (pgm, (14 + cm.N_PIX, 1, sum(img))))

    # ---- filter bank ----
    if len(filt_c) != len(cm.FILTERS):
        bad.append("%d filters in C, %d in the model" % (len(filt_c), len(cm.FILTERS)))
    names = set()
    for i, (name, w, bias, m, sh) in enumerate(cm.FILTERS):
        c = filt_c.get(i)
        if c != (name, bias, m, sh, w):
            bad.append("filter %d (%s): C=%s model=%s" % (i, name, c, (name, bias, m, sh, w)))
        names.add(name)
        if not all(-128 <= x <= 127 for x in w):
            bad.append("filter %s has a weight outside S8" % name)
        if not (0 <= m <= 0xFFFFFF and 0 <= sh <= 55):
            bad.append("filter %s: M / SH out of range" % name)
        if name.endswith("blur"):
            if sum(w) <= 0:
                bad.append("blur filter %s must have a positive sum" % name)
        elif sum(w) != 0:
            bad.append("edge filter %s must have zero sum (sum=%d)" % (name, sum(w)))
        # matched pattern: input = +-40 following the sign of the weights (blurs: constant +40)
        pat_in = [40 if x > 0 else (-40 if x < 0 else 0) for x in w]
        acc = bias + sum(a * b for a, b in zip(w, pat_in))
        out_v = oracle(acc, m, sh, relu=False)
        if not (32 <= abs(out_v) <= 127):
            bad.append("filter %s: matched +-40 pattern gives %d, expected 32..127" % (name, out_v))
        # a full-scale matched pattern must saturate or reach the S8 rails, never wrap
        acc_max = bias + sum(abs(x) * 127 for x in w)
        if oracle(acc_max, m, sh, relu=False) != 127:
            bad.append("filter %s: full-scale matched pattern does not reach +127" % name)
    if len(names) != len(cm.FILTERS):
        bad.append("filter names are not unique")

    # ---- cam_build_job ----
    if job_geo != (8, 1, 0, 0):
        bad.append("job geometry %s, expected (n_pix=8, k=1, relu=0, skip=0)" % (job_geo,))
    wins = cm.windows(img)
    for p in range(cm.N_WIN):
        if src_c.get(p) != wins[p]:
            bad.append("window %d: C=%s model=%s" % (p, src_c.get(p), wins[p]))
            break
    for e, (name, w, bias, m, sh) in enumerate(cm.FILTERS):
        if wgt_c.get(e) != w or lane_c.get(e) != (bias, m, sh):
            bad.append("lane %d (%s): weights / bias / M / SH differ from the model" % (e, name))
    if not all(-128 <= x <= 127 for win in wins for x in win):
        bad.append("windows leave the S8 range")

    for b in bad[:12]:
        print("CHECK-CAM: FAIL " + b)
    ok = not bad
    print("CHECK-CAM: %s (65536 gray words, 256 ramp values, preview/stats/pgm of a test image, %d filters, 8 windows)"
          % ("PASS" if ok else "FAIL", len(cm.FILTERS)))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
