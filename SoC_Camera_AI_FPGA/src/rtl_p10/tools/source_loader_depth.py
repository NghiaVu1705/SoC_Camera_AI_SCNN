#!/usr/bin/env python3
"""source_loader_depth.py - LUT-level depth estimate of a Yosys synth_gowin netlist (planning aid).

usage: yosys -q -p "read_verilog -sv <rtl>; synth_gowin -top <top> -noiopads -nobram -json net.json"
       python3 -B source_loader_depth.py net.json [--top 12]

Reads the JSON netlist, builds the combinational graph between sequential elements / ports
and prints the paths with the largest estimated delay.  Unit delays (ns, rough GW5A numbers
including a routing allowance, NOT a timing signoff):
  LUT1..4 0.9, MUX2_LUT5..8 0.35, ALU 0.9 for I->SUM/COUT and 0.12 for CIN->COUT/SUM (carry chain),
  RAM16SDP4 read (RAD->DO) 1.4, MULTxx 5.0 (when its operands come straight from registers).
Sequential endpoints: DFF*, RAM write ports.  GowinSynthesis / P&R are the authority; this tool
only ranks structures so that obviously deep cones can be pipelined before the OOC run.
"""
import json
import sys
from collections import defaultdict

LUT_D = 0.9
DELAY = {"LUT1": LUT_D, "LUT2": LUT_D, "LUT3": LUT_D, "LUT4": LUT_D, "MUX2_LUT5": 0.35, "MUX2_LUT6": 0.35,
         "MUX2_LUT7": 0.35, "MUX2_LUT8": 0.35}


def main():
    path = sys.argv[1]
    ntop = 12
    if "--top" in sys.argv:
        ntop = int(sys.argv[sys.argv.index("--top") + 1])
    d = json.load(open(path))
    top = [m for m in d["modules"].values() if m.get("attributes", {}).get("top")] or list(d["modules"].values())[-1:]
    m = top[0]
    names = {}
    for nm, net in m["netnames"].items():
        for i, b in enumerate(net["bits"]):
            if isinstance(b, int) and b not in names:
                names[b] = nm if len(net["bits"]) == 1 else "%s[%d]" % (nm, i)
    # combinational edges: src bit -> list of (dst bit, delay)
    edges = defaultdict(list)
    indeg = defaultdict(int)
    startpoints = set()
    endpoints = {}
    for cn, c in m["cells"].items():
        t = c["type"]
        pd = c.get("port_directions", {})
        conns = c["connections"]
        ins = [(p, b) for p, bs in conns.items() if pd.get(p) == "input" for b in bs if isinstance(b, int)]
        outs = [(p, b) for p, bs in conns.items() if pd.get(p) == "output" for b in bs if isinstance(b, int)]
        seq = t.startswith("DFF") or t.startswith("IDDR") or t == "RAM16SDP4" and False
        if t.startswith("DFF"):
            for p, b in ins:
                if p in ("D",):
                    endpoints.setdefault(b, []).append("%s.D" % cn)
            for p, b in outs:
                startpoints.add(b)
            continue
        if t == "RAM16SDP4":
            for p, b in ins:
                if p.startswith("RAD"):
                    for q, o in outs:
                        edges[b].append((o, 1.4)); indeg[o] += 1
                else:
                    endpoints.setdefault(b, []).append("%s.%s" % (cn, p))
            continue
        if t == "ALU":
            for p, b in ins:
                dl = 0.12 if p == "CIN" else LUT_D
                for q, o in outs:
                    if p == "CIN" and q in ("SUM", "COUT"):
                        edges[b].append((o, 0.12 if q == "COUT" else 0.5)); indeg[o] += 1
                    elif p != "CIN":
                        edges[b].append((o, LUT_D if q == "SUM" else 0.6)); indeg[o] += 1
            continue
        if t.startswith("MULT"):
            for p, b in ins:
                for q, o in outs:
                    edges[b].append((o, 5.0)); indeg[o] += 1
            continue
        dl = DELAY.get(t)
        if dl is None:
            continue
        for p, b in ins:
            for q, o in outs:
                edges[b].append((o, dl)); indeg[o] += 1
    # input ports are start points
    for pn, p in m["ports"].items():
        if p["direction"] == "input":
            for b in p["bits"]:
                if isinstance(b, int):
                    startpoints.add(b)
    # longest path by topological relaxation
    dist = defaultdict(float)
    pred = {}
    order = []
    ready = [b for b in set(list(edges.keys()) + list(indeg.keys())) if indeg.get(b, 0) == 0]
    seen = set()
    while ready:
        b = ready.pop()
        if b in seen:
            continue
        seen.add(b)
        order.append(b)
        for (o, dl) in edges.get(b, ()):
            if dist[b] + dl > dist[o]:
                dist[o] = dist[b] + dl
                pred[o] = b
            indeg[o] -= 1
            if indeg[o] == 0:
                ready.append(o)
    # output ports are endpoints too
    for pn, p in m["ports"].items():
        if p["direction"] == "output":
            for b in p["bits"]:
                if isinstance(b, int):
                    endpoints.setdefault(b, []).append("port:%s" % pn)
    rows = []
    for b, labels in endpoints.items():
        rows.append((dist[b], b, labels[0]))
    rows.sort(reverse=True)
    print("endpoints %d, worst estimated delays (ns, planning only):" % len(rows))
    shown = set()
    for dl, b, lab in rows:
        key = lab.split("[")[0]
        grp = names.get(b, "?").split("[")[0]
        if grp in shown:
            continue
        shown.add(grp)
        chain = []
        x = b
        while x in pred and len(chain) < 60:
            chain.append(names.get(x, "?"))
            x = pred[x]
        print("  %6.2f ns  -> %-34s start: %s  (%d stages)" % (dl, names.get(b, "?"), names.get(x, "?"), len(chain)))
        if len(shown) >= ntop:
            break


if __name__ == "__main__":
    main()
