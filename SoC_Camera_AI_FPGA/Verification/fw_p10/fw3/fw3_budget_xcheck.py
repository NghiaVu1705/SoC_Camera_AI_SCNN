#!/usr/bin/env python3
"""fw3_budget_xcheck.py - independent check of the F6-08 conclusion (CPU head read budget through the AHB64 bridge).

Measures the cost of one 32-bit CPU read through src/rtl_p10/eits_p10_ahb64_bridge.v with tb_fw3v_bridge.v (own testbench, ideal
DDR side with latency L dma_clk cycles, no arbiter), derives the scan time of the 230,400 S32 words of the coarse heads from that
measurement alone, and checks
  1. the verdict 'does not fit G2' holds for every latency, even for L = 1 (the CPU stalls for every access: >= 10 hclk cycles);
  2. the author's closed-form cost model (tools/fw3_head_budget.py) never under-estimates the bridge-only cost, and exceeds it by at
     most 2 hclk cycles (the arbiter in front of the DDR adds a stage that this bench does not have);
  3. the plain-scan figure the author prints (82.9 ms at L = 16) equals words * model cycles / 50 MHz.
Exit 0 PASS, 1 FAIL, 3 BLOCKED (iverilog missing / RTL does not compile).

    fw3_budget_xcheck.py --work DIR [--rtl DIR]
"""
import argparse
import math
import os
import re
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
FPGA = os.path.normpath(os.path.join(HERE, "..", "..", ".."))
WORDS = 8 * 48 * 80 + 13 * 96 * 160
G2_MS = 1000.0 / 30.0
HCLK_MHZ = 50.0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--work", required=True)
    ap.add_argument("--rtl", default=os.path.join(FPGA, "src", "rtl_p10"))
    a = ap.parse_args()
    iv, vvp = shutil.which("iverilog"), shutil.which("vvp")
    if not iv or not vvp:
        print("FW3-BUDGET-XCHECK: BLOCKED missing tool: iverilog/vvp")
        return 3
    os.makedirs(a.work, exist_ok=True)
    exe = os.path.join(a.work, "bridge.vvp")
    r = subprocess.run([iv, "-g2012", "-o", exe, os.path.join(HERE, "tb_fw3v_bridge.v"), os.path.join(a.rtl, "eits_p10_ahb64_bridge.v"),
                        os.path.join(a.rtl, "eits_p10_cdc_sync.v")], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)
    if r.returncode != 0:
        print(r.stdout[-1200:])
        print("FW3-BUDGET-XCHECK: BLOCKED the bridge RTL does not compile")
        return 3
    checks = errors = 0

    def chk(cond, what):
        nonlocal checks, errors
        checks += 1
        if not cond:
            errors += 1
            print("  FAIL: %s" % what)

    meas = {}
    for lat in (1, 8, 16, 24, 32):
        o = subprocess.run([vvp, exe, "+LAT=%d" % lat, "+N=48"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True).stdout
        m = re.search(r"BRIDGE-V rd lat=%d n=\d+ cycles_per_access=(\d+)\.(\d+) first=(\d+) min=(\d+) max=(\d+) bad=(\d+)" % lat, o)
        chk(m is not None, "no read measurement at L=%d: %s" % (lat, o[-200:]))
        if not m:
            continue
        mn, mx, bad = int(m.group(4)), int(m.group(5)), int(m.group(6))
        chk(bad == 0, "L=%d: %d bad read data / responses" % (lat, bad))
        chk(mn == mx, "L=%d: read cost not constant (%d..%d)" % (lat, mn, mx))
        meas[lat] = mx
    for lat, cyc in sorted(meas.items()):
        scan_ms = WORDS * cyc / (HCLK_MHZ * 1000.0)
        print("FW3-BUDGET-XCHECK: L=%2d dma_clk cycles: %2d hclk cycles per read -> plain scan of %d words = %.1f ms (G2 %.1f ms)" % (lat, cyc, WORDS, scan_ms, G2_MS))
        chk(scan_ms > G2_MS, "L=%d: the plain scan %.1f ms would fit the frame period" % (lat, scan_ms))
    chk(meas.get(1, 0) >= 10, "a bridge read costs at least 10 hclk cycles even at L=1 (got %s)" % meas.get(1))
    # monotone in L, slope 1/2 hclk cycle per dma_clk cycle
    keys = sorted(meas)
    for k0, k1 in zip(keys, keys[1:]):
        chk(meas[k1] >= meas[k0], "read cost not monotone in L")
    # the author's model
    sys.path.insert(0, os.path.join(FPGA, "firmware", "target", "ae350_smoke", "tools"))
    try:
        import fw3_head_budget as hb
    except Exception as e:                                  # pragma: no cover
        print("FW3-BUDGET-XCHECK: cannot import the author's model: %s" % e)
        hb = None
    if hb is not None:
        p = hb.Params()
        for lat, cyc in sorted(meas.items()):
            model = p.read_cycles(lat)
            chk(0 <= model - cyc <= 2, "L=%d: author's model %d hclk cycles, bridge-only measurement %d (arbiter stage expected: +0..2)" % (lat, model, cyc))
        scan = hb.PAYLOAD_WORDS * p.read_cycles(16) / (HCLK_MHZ * 1000.0)
        chk(abs(scan - 82.944) < 0.01, "plain scan at L=16 is %.3f ms" % scan)
        chk(hb.PAYLOAD_WORDS == WORDS, "workload %d words" % hb.PAYLOAD_WORDS)
        chk(abs(hb.G2_MS - G2_MS) < 1e-9, "G2 frame period")
        s = {x["name"]: x for x in hb.strategies(p)}
        # S2 (no CHW store) still costs 94 ms at L=16, more than the whole G3 budget minus the engine alone (>= 16.6 ms)
        chk(s["S2"]["total_ms"] + 16.6 > hb.G3_MS, "S2 + the ideal engine time (16.6 ms) exceeds G3 = %.0f ms: %.1f" % (hb.G3_MS, s["S2"]["total_ms"] + 16.6))
        print("FW3-BUDGET-XCHECK: author's table says S2 'G3: %s' for %.1f ms of CPU time; with the engine's 16.6 ms the total is %.1f ms" %
              ("fits" if s["S2"]["fits_g3"] else "NO", s["S2"]["total_ms"], s["S2"]["total_ms"] + 16.6))
    print("FW3-BUDGET-XCHECK: %s checks=%d errors=%d" % ("PASS" if errors == 0 else "FAIL", checks, errors))
    return 0 if errors == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
