#!/usr/bin/env python3
"""nonconv_exec_depth.py - logic-depth proxy of eits_p10_nonconv_exec (50 MHz planning gate, NC-R06).

    nonconv_exec_depth.py --out DIR [--mode gowin|lut4] [--src SRCDIR] [--rtl FILE]
                          [--max-depth N] [--top K]

Maps the block (executor + eits_p10_mean6x6_frontend + canonical eits_mean_vector, flattened) and
computes, from the mapped netlist (Yosys JSON), the worst register-to-register / port-to-port delay
in LUT-equivalent units.  A register-to-register path is one clock cycle, so the maximum is the
slowest single-cycle path of the block.  Both modes are PROXIES: no placement, no routing, no
GowinSynthesis timing library; they rank structures and detect regressions.  The real Fmax belongs
to GowinSynthesis + P&R (the coordinator's P12-11 step).

  --mode lut4   (the reviewer's metric) synth -flatten; abc -lut 4: every LUT4 = 1.0 level,
                adders are ordinary logic (no carry chain), so adder chains look very deep.
  --mode gowin  (default) synth_gowin -noiopads -nobram -nolutram: LUT1..4 = 1.0, MUX2_LUT5..8 = 0.3
                (select 0.5), ALU data input -> SUM/COUT = 1.0, ALU CIN -> COUT = 0.1, CIN -> SUM = 0.5
                (one carry chain bit).  Constants are the planning model of this script, not vendor data:
                a 13-bit adder costs about 2.6 units, a 23-bit incrementer about 3.5.

Prints the worst endpoints (register/port name, depth), the critical path (start -> end with the
cell types on it), the cell counts and the verdict line
    NONCONV-DEPTH: PASS max=<units> limit=<N> mode=<m>   (FAIL above the limit, INFO without --max-depth)
Exit: 0 ok, 1 depth above --max-depth, 3 BLOCKED (yosys missing), 2 usage/tool error.
--src defaults to the package src/ (this file lives in <fpga>/src/rtl_p10/tools); --rtl overrides the
executor file only (mutants, experiments).  Everything is written below --out, never into the
package.  Python 3.9, standard library only.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True

TOP = "eits_p10_nonconv_exec"
D_LUT = 1.0
D_MUXL = 0.3        # MUX2_LUT5..8 data -> out
D_MUXS = 0.5        # MUX2_LUT5..8 select -> out
D_ALU_IN = 1.0      # ALU data input (I0/I1/I3) -> SUM/COUT
D_ALU_CC = 0.1      # ALU CIN -> COUT
D_ALU_CS = 0.5      # ALU CIN -> SUM
D_DSP    = 3.0      # hard DSP multiplier (MULT9X9 / MULT18X18) planning proxy


def run_yosys(src, rtl, out, mode):
    ys = shutil.which("yosys")
    if ys is None:
        print("BLOCKED: yosys not found")
        sys.exit(3)
    files = [rtl,
             os.path.join(src, "rtl_p10", "eits_p10_nonconv_ext.v"),
             os.path.join(src, "rtl_p10", "eits_p10_mean6x6_frontend.v"),
             os.path.join(src, "rtl_p10", "eits_p10_mean2_frontend.v"),
             os.path.join(src, "rtl_p10", "eits_p10_mean_vector.v"),
             os.path.join(src, "rtl_p10", "eits_p10_upsample2x.v"),
             os.path.join(src, "rtl_canonical", "eits_mean_vector.v"),
             os.path.join(src, "rtl_canonical", "eits_add_vector.v")]
    for f in files:
        if not os.path.isfile(f):
            print("NONCONV-DEPTH: FAIL: missing %s" % f)
            sys.exit(2)
    js = os.path.join(out, "depth_%s.json" % mode)
    if mode == "lut4":
        synth = "synth -flatten -top %s; abc -lut 4; opt_clean" % TOP
    else:
        synth = "synth_gowin -top %s -noiopads -nobram -nolutram" % TOP
    script = "read_verilog -sv %s; %s; write_json %s" % (" ".join(files), synth, js)
    log = os.path.join(out, "depth_%s_yosys.log" % mode)
    rc = subprocess.call([ys, "-q", "-l", log, "-p", script], stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT)
    if rc != 0:
        print("NONCONV-DEPTH: FAIL: yosys rc=%d (log %s)" % (rc, log))
        sys.exit(2)
    return js


def bit_names(mod):
    """one readable name per bit: registers of the RTL end in _q, so prefer those; else the shortest alias"""
    names = {}
    score = {}

    def rank(base, label):
        if base.endswith("_q"):
            return (0 if "." not in base else 1, len(label))
        return (2, len(label))

    for nm, nd in mod["netnames"].items():
        if nm.startswith("$"):
            continue
        for i, b in enumerate(nd["bits"]):
            if isinstance(b, int):
                label = nm if len(nd["bits"]) == 1 else "%s[%d]" % (nm, i)
                r = rank(nm, label)
                if b not in names or r < score[b]:
                    names[b] = label
                    score[b] = r
    return names


def analyse(js, mode, top_k, path_to=None):
    d = json.load(open(js))
    mod = d["modules"][TOP]
    names = bit_names(mod)

    def nm(b):
        return names.get(b, "n%s" % b)

    # arrival time at every driven bit; registers/ports/constants are sources at 0
    drivers = {}       # bit -> (cell, kind)
    ffs = []
    ncell = {}
    for cn, c in mod["cells"].items():
        t = c["type"]
        ncell[t] = ncell.get(t, 0) + 1
        if t == "$scopeinfo" or t in ("GND", "VCC"):
            continue
        if "DFF" in t or "DLATCH" in t or t.startswith("DL") or t in ("DPB", "DPX9B", "SDPB", "SDPX9B", "SP", "SPX9"):
            ffs.append(c)
            continue
        if t == "$lut" or t.startswith("LUT"):
            kind = "lut"
        elif t.startswith("MUX2_LUT"):
            kind = "mux"
        elif t == "ALU":
            kind = "alu"
        elif t.startswith("MULT"):
            kind = "dsp"
        else:
            print("NONCONV-DEPTH: FAIL: unexpected cell type %s in the %s netlist" % (t, mode))
            sys.exit(2)
        for pin, dirn in c["port_directions"].items():
            if dirn == "output":
                for b in c["connections"][pin]:
                    drivers[b] = (c, kind, pin)

    sys.setrecursionlimit(1000000)
    arr = {}
    pred = {}

    const_bits = set()
    for cn, c in mod["cells"].items():
        if c["type"] in ("GND", "VCC"):
            for pin, dirn in c["port_directions"].items():
                if dirn == "output":
                    const_bits.update(b for b in c["connections"][pin] if isinstance(b, int))
    NEG = -1.0e9

    def at(b):
        if not isinstance(b, int) or b in const_bits:
            return NEG                      # a constant never sets the arrival time
        if b in arr:
            return arr[b]
        drv = drivers.get(b)
        if drv is None:
            arr[b] = 0.0                    # register output or primary input
            return 0.0
        c, kind, opin = drv
        best, bb = -1.0, None
        cons = c["connections"]
        if kind == "lut":
            for pin, dirn in c["port_directions"].items():
                if dirn == "input":
                    for a in cons[pin]:
                        v = at(a) + D_LUT
                        if v > best:
                            best, bb = v, a
        elif kind == "mux":
            for pin, dirn in c["port_directions"].items():
                if dirn == "input":
                    for a in cons[pin]:
                        v = at(a) + (D_MUXS if pin == "S0" else D_MUXL)
                        if v > best:
                            best, bb = v, a
        elif kind == "dsp":
            for pin, dirn in c["port_directions"].items():
                if dirn == "input" and pin not in ("CLK", "CE", "RESET", "ASEL", "BSEL", "ASIGN", "BSIGN"):
                    for a in cons[pin]:
                        v = at(a) + D_DSP
                        if v > best:
                            best, bb = v, a
        else:   # ALU
            for pin in ("I0", "I1", "I3"):
                for a in cons.get(pin, []):
                    v = at(a) + D_ALU_IN
                    if v > best:
                        best, bb = v, a
            for a in cons.get("CIN", []):
                v = at(a) + (D_ALU_CC if opin == "COUT" else D_ALU_CS)
                if v > best:
                    best, bb = v, a
        arr[b] = best if best >= 0 else 0.0     # all inputs constant: a constant function
        pred[b] = (bb, kind)
        return arr[b]

    ends = []
    for c in ffs:
        qbits = c["connections"].get("Q") or c["connections"].get("DOA") or c["connections"].get("DO")
        qname = nm(qbits[0]) if qbits else c["type"]
        for pin, dirn in c["port_directions"].items():
            if dirn == "input" and pin not in ("CLK", "C", "CLKN", "CLKA", "CLKB"):
                for b in c["connections"][pin]:
                    ends.append((at(b), b, qname if pin in ("D",) else "%s.%s" % (qname, pin)))
    for pn, p in mod["ports"].items():
        if p["direction"] == "output":
            for i, b in enumerate(p["bits"]):
                ends.append((at(b), b, "port %s[%d]" % (pn, i)))
    ends = [(max(e[0], 0.0), e[1], e[2]) for e in ends]
    ends.sort(key=lambda x: -x[0])
    mx = ends[0][0]
    nl = sum(v for k, v in ncell.items() if k == "$lut" or k.startswith("LUT"))
    na = ncell.get("ALU", 0)
    nf = len(ffs)
    print("NONCONV-DEPTH: mode=%s mapped netlist: LUT4-class %d, ALU %d, FF %d" % (mode, nl, na, nf))
    print("NONCONV-DEPTH: worst endpoints (LUT-equivalent units):")
    seen = set()
    shown = 0
    for dd, b, lab in ends:
        base = lab.split("[")[0]
        if base in seen:
            continue
        seen.add(base)
        print("  %5.1f  %s" % (dd, lab))
        shown += 1
        if shown >= top_k:
            break
    def trace(b):
        hops = []
        while isinstance(b, int) and b in pred:
            pb, k = pred[b]
            hops.append((b, k))
            b = pb
        return b, hops

    def summary(end):
        start_bit, hops = trace(end[1])
        start = nm(start_bit) if isinstance(start_bit, int) else str(start_bit)
        cnt = {}
        for _, k in hops:
            cnt[k] = cnt.get(k, 0) + 1
        return start, cnt, hops

    start, cnt, _ = summary(ends[0])
    print("NONCONV-DEPTH: critical path: %s -> (%s) -> %s = %.1f units"
          % (start, ", ".join("%d %s" % (v, k) for k, v in sorted(cnt.items())), ends[0][2], mx))
    if path_to:
        cands = [e for e in ends if path_to in e[2]]
        if not cands:
            print("NONCONV-DEPTH: --path %s: no such endpoint" % path_to)
        else:
            e = cands[0]
            st, cn, hops = summary(e)
            print("NONCONV-DEPTH: path to %s (%.1f units): start %s" % (e[2], e[0], st))
            for b, k in reversed(hops):
                print("    %5.1f  %-4s %s" % (arr.get(b, 0.0), k, nm(b)))
    return mx


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--out", required=True)
    ap.add_argument("--mode", choices=("gowin", "lut4"), default="gowin")
    ap.add_argument("--src", default=os.path.normpath(os.path.join(here, "..", "..")))
    ap.add_argument("--rtl", default=None)
    ap.add_argument("--max-depth", type=float, default=None)
    ap.add_argument("--top", type=int, default=12)
    ap.add_argument("--path", default=None, help="print the hops of the worst path to an endpoint whose label contains this text")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    rtl = a.rtl or os.path.join(a.src, "rtl_p10", "eits_p10_nonconv_exec.v")
    js = run_yosys(a.src, rtl, a.out, a.mode)
    mx = analyse(js, a.mode, a.top, a.path)
    if a.max_depth is None:
        print("NONCONV-DEPTH: INFO max=%.1f mode=%s (no limit given)" % (mx, a.mode))
        return 0
    if mx <= a.max_depth:
        print("NONCONV-DEPTH: PASS max=%.1f limit=%.1f mode=%s" % (mx, a.max_depth, a.mode))
        return 0
    print("NONCONV-DEPTH: FAIL max=%.1f limit=%.1f mode=%s" % (mx, a.max_depth, a.mode))
    return 1


if __name__ == "__main__":
    sys.exit(main())
