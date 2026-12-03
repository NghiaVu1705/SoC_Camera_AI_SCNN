#!/usr/bin/env python3
"""ddr_mux_area.py - Yosys planning estimate of eits_p10_ddr_mux / eits_p10_dp_reset (Phase 12 WP4).

Same flow as the contract analogues (design/final/ya/run.sh: read_verilog -sv; synth_gowin -noiopads -nobram),
run for the RTL with the GowinSynthesis attribute `syn_ramstyle` stripped (Yosys does not know the value
"distributed_ram" and refuses to map such a memory):
  lutram   : distributed memories mapped to RAM16SDP4 (the planning value: the R0 absorb FIFO is LUTRAM, S2.2)
  nolutram : -nolutram, every memory built from flip-flops and read multiplexers (worst case, ~4.1k FF for the FIFO)
Each is run for the target family (-family gw5a, the gate) and for the contract flow without -family ("gw1n" default).
Numbers are the cell counts of `stat`: LUT = LUT1..LUT4, ALU, MUX2_LUT5..8 (wide-LUT multiplexers, free inside the slice),
FF = DFF*, RAM16SDP4.  GowinSynthesis was 0.5-1.0x of Yosys on the shipped blocks (S9 R9).
Gate (S8): <= LIMIT LUT (default 1500, the LUT1..LUT4 cell count of the gw5a lutram run).

usage: ddr_mux_area.py --rtl <src/rtl_p10> --out <dir> [--limit 1500] [--param NAME=VAL ...]
Exit status 0 when the gate holds.
"""
import argparse
import os
import re
import subprocess
import sys


def strip_attrs(text):
    text = re.sub(r'^\s*\(\*\s*syn_ramstyle[^*]*\*\)\s*\n', '', text, flags=re.M)
    return re.sub(r'/\*\s*synthesis[^*]*\*/', '', text)


def run_yosys(src, top, extra, params, outdir, tag, family=""):
    ys = os.path.join(outdir, "%s_%s.stat" % (top, tag))
    cmd = 'read_verilog -sv "%s"; hierarchy -top %s; ' % (src, top)
    for k, v in params:
        cmd += "chparam -set %s %s %s; " % (k, v, top)
    fam = ("-family %s " % family) if family else ""
    cmd += 'synth_gowin %s-top %s -noiopads -nobram %s; tee -o "%s" stat' % (fam, top, extra, ys)
    log = os.path.join(outdir, "%s_%s.log" % (top, tag))
    with open(log, "w") as lf:
        rc = subprocess.call(["yosys", "-q", "-p", cmd], stdout=lf, stderr=subprocess.STDOUT)
    if rc != 0:
        print("yosys failed for %s/%s (see %s)" % (top, tag, log), file=sys.stderr)
        return None
    cells = {}
    for line in open(ys).read().splitlines():
        m = re.match(r'^\s+(\d+)\s+(\S+)\s*$', line)
        if m:
            cells[m.group(2)] = cells.get(m.group(2), 0) + int(m.group(1))
    return cells


def summarize(cells):
    lut = sum(v for k, v in cells.items() if re.match(r'LUT\d$', k))
    alu = cells.get("ALU", 0)
    mux = sum(v for k, v in cells.items() if k.startswith("MUX2_LUT"))
    ff = sum(v for k, v in cells.items() if k.startswith("DFF"))
    ram = sum(v for k, v in cells.items() if k.startswith("RAM16"))
    return lut, alu, mux, ff, ram


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rtl", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--limit", type=int, default=1500)
    ap.add_argument("--param", action="append", default=[])
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    params = [tuple(p.split("=", 1)) for p in a.param]
    ok = True
    for top in ("eits_p10_ddr_mux", "eits_p10_dp_reset"):
        src = os.path.join(a.rtl, top + ".v")
        stripped = os.path.join(a.out, top + "_stripped.v")
        with open(stripped, "w") as f:
            f.write(strip_attrs(open(src).read()))
        for fam in ("gw5a", ""):
            for tag, extra in (("lutram", ""), ("nolutram", "-nolutram")):
                ftag = "%s_%s" % (fam or "default", tag)
                cells = run_yosys(stripped, top, extra, params if top == "eits_p10_ddr_mux" else [], a.out, ftag, fam)
                if cells is None:
                    ok = False
                    continue
                lut, alu, mux, ff, ram = summarize(cells)
                print("AREA %-18s %-7s %-9s LUT4 %5d  ALU %4d  MUX2_LUTx %4d  FF %5d  RAM16SDP4 %3d" %
                      (top, fam or "default", tag, lut, alu, mux, ff, ram))
                if top == "eits_p10_ddr_mux" and tag == "lutram" and fam == "gw5a":
                    gate = lut <= a.limit
                    print("AREA_GATE eits_p10_ddr_mux (gw5a, lutram) LUT4 %d <= %d : %s" % (lut, a.limit, "PASS" if gate else "FAIL"))
                    ok = ok and gate
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
