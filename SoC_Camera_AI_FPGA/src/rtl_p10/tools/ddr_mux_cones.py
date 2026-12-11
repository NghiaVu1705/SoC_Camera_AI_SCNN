#!/usr/bin/env python3
"""ddr_mux_cones.py - structural timing-hygiene check of eits_p10_ddr_mux (Phase 12 WP4, slices (a), (b), (e) of S1.7).

Builds a bit level gate netlist with Yosys (flatten, memories mapped to flip-flops, techmap) and computes, for every
output of the module, which module INPUTS reach it through combinational logic only (the search stops at flip-flops).
The contract needs mem_rd_data_ready to be "a short function of registers" and the requester/master ready paths to be
decoupled; the module claims (header):
  * rq_ready_r          depends on rq_valid_* (round robin) and registers only - NOT on mem_rd_req_ready
  * mem_rd_data_ready   depends on rd_ready_1..rd_ready_4 and registers only - NOT on mem_rd_data_valid / rd_ready_0
  * wq_ready_w          depends on mem_wr_ready and registers only - NOT on wq_valid_* and not on wr_sel
  * wr_done_w / wr_err_w   pass mem_wr_rsp_done / mem_wr_rsp_error through one AND with registers
  * every other output is a pure register output (no combinational input at all)
Exit status 0 when all claims hold.

usage: ddr_mux_cones.py --rtl <eits_p10_ddr_mux.v> --out <dir>
"""
import argparse
import json
import os
import re
import subprocess
import sys


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rtl", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--top", default="eits_p10_ddr_mux")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    src = open(a.rtl).read()
    src = re.sub(r'^\s*\(\*\s*syn_ramstyle[^*]*\*\)\s*\n', '', src, flags=re.M)
    src = re.sub(r'/\*\s*synthesis[^*]*\*/', '', src)
    vf = os.path.join(a.out, "cones_src.v")
    jf = os.path.join(a.out, "cones.json")
    open(vf, "w").write(src)
    cmd = ('read_verilog -sv "%s"; hierarchy -top %s; proc; flatten; opt; memory -nomap; memory_map; opt; techmap; opt; '
           'write_json "%s"' % (vf, a.top, jf))
    r = subprocess.run(["yosys", "-q", "-p", cmd], capture_output=True, text=True)
    if r.returncode != 0:
        print("yosys failed:", r.stderr[-500:])
        return 2
    m = json.load(open(jf))["modules"][a.top]
    ports, cells = m["ports"], m["cells"]
    bit_in = {}
    for name, p in ports.items():
        if p["direction"] == "input":
            for b in p["bits"]:
                if isinstance(b, int):
                    bit_in[b] = name
    drv = {}
    for cn, c in cells.items():
        for pn, bits in c["connections"].items():
            if c["port_directions"][pn] == "output":
                for b in bits:
                    if isinstance(b, int):
                        drv[b] = cn

    def seq(t):
        return t.startswith(("$_DFF", "$_SDFF", "$_ALDFF", "$_DLATCH", "$dff", "$sdff", "$adff"))

    def comb_inputs(bits):
        seen, stack, ins = set(), [b for b in bits if isinstance(b, int)], set()
        while stack:
            b = stack.pop()
            if b in seen:
                continue
            seen.add(b)
            if b in bit_in:
                ins.add(bit_in[b])
                continue
            cn = drv.get(b)
            if cn is None:
                continue
            c = cells[cn]
            if seq(c["type"]):
                continue
            for pn, bs in c["connections"].items():
                if c["port_directions"][pn] == "input":
                    stack.extend(x for x in bs if isinstance(x, int))
        return ins

    allowed = {}
    for r_ in range(5):
        allowed["rq_ready_%d" % r_] = {"rq_valid_%d" % k for k in range(5)}
    allowed["mem_rd_data_ready"] = {"rd_ready_1", "rd_ready_2", "rd_ready_3", "rd_ready_4"}
    for w_ in range(4):
        allowed["wq_ready_%d" % w_] = {"mem_wr_ready"}
        allowed["wr_done_%d" % w_] = {"mem_wr_rsp_done"}
        allowed["wr_err_%d" % w_] = {"mem_wr_rsp_error"}
    bad = 0
    for name, p in sorted(ports.items()):
        if p["direction"] != "output":
            continue
        ins = comb_inputs(p["bits"])
        ok = ins <= allowed.get(name, set())
        if not ok:
            bad += 1
        if name in allowed or not ok:
            print("%-20s %s  comb inputs %s" % (name, "ok " if ok else "BAD", sorted(ins)))
    n_out = sum(1 for p in ports.values() if p["direction"] == "output")
    print("CONES: %d outputs analysed, %d violate the register-output claims -> %s" % (n_out, bad, "PASS" if bad == 0 else "FAIL"))
    return 0 if bad == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
