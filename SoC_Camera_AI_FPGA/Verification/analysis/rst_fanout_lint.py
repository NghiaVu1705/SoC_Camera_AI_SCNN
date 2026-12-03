#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""rst_fanout_lint.py - reset-net fan-out lint of the P10 design (contract S2.3: R-RST-1..3, S8.1(b), decisions D-30/D-31).

PURPOSE
  Counts, per reset net and per clock domain, the flip-flop loads of every reset net of a design and checks the limits
  of the reset table of the contract:
    * dma_clk replicas  : <= 300 loads each (flop with asynchronous clear from the root and D = 1, control state only)
    * neural_clk replicas: <= 3000 loads each (dp_rst_n: 8 registered replicas, syn_keep)
    * R-RST-3           : no load may hang on the dma reset root except the replica flops
    * the replica list  : minimum replica count per group, every replica a registered net, driven as the recipe says.

METHOD (Yosys 0.67, no synthesis beyond elaboration)
  read_verilog -sv; hierarchy -top; proc; opt_clean; flatten; opt_dff; opt_clean; write_json.  opt_dff turns the
  'if (!rst) q <= const' of a clocked block into a $sdff* cell with an SRST pin, and 'negedge rst' blocks are $adff*
  cells with an ARST pin: ONE LOAD = ONE FLOP BIT whose ARST / SRST / SET / CLR / ALOAD pin hangs on the net.  The flop
  clock net is mapped to a clock domain with the clock map (net-name globs, see below).  Inverters ($not, $logic_not,
  $reduce_bool, == / != against a constant) in front of a reset pin are absorbed (the FF polarity is free), so the
  load lands on the source net.  A reset formed by logic ('if (!rst_n || flush)') is a DERIVED reset net of its own:
  the root then has ONE logic load (the gate) and the derived net carries the flop loads; both are listed.
  Loads that are not reset pins of flops (the reset used as data, enable, FSM input) are counted separately as
  'other' and shown in the table; they count toward the limit of a replica (the physical net drives them too).

CONFIG (JSON, optional --config; every key optional; command line --clock/--limit add to it)
  {"clocks":   [["neural_clk","neural"], ["dma_clk","dma"], ["clk","dma"]],      first matching glob wins; a glob matches
                                                                                 any alias of the clock net or its last path part
   "limits":   {"dma": 300, "neural": 3000},                                      loads per net and domain
   "roots":    ["rst_n"],                  reset nets that are a global root (reported, not limited): glob on any alias
   "budgets":  {"rst_n": 900},             top-level input ports: the budget the parent must provide (checked if present)
   "replicas": [{"name": "dma replicas", "match": "*dma_rst_rep*", "domain": "dma", "min_count": 6, "max_loads": 300,
                 "recipe": "async_clear_d1", "root": "*vfb_rst_a*", "control_only": true, "required": true,
                 "keep": false},
                {"name": "dp replicas", "match": "*dp_rst_rep*", "domain": "neural", "min_count": 8, "max_loads": 3000,
                 "recipe": "registered", "keep": true, "required": true}],
   "sink_rules": [{"net": "*vfb_rst_a[1]", "allowed": ["*dma_rst_rep*", "*vfb_rst_q*"], "name": "R-RST-3"}]}
  recipe async_clear_d1: the replica is a flop (async clear/set from a net matching `root`, D constant 1);
  recipe registered: the replica is the Q of a flop; keep: the net must carry (* syn_keep = 1 *);
  control_only: no sink register of 32 or more bits (data registers must not be reset by a replica: WARN).

OUTPUT   table of reset nets (name, driver, loads per domain, other sinks, limit, verdict), replica group results,
         last line 'RST_FANOUT_LINT: PASS|FAIL top=T nets=N max_loads=M fail=F'.
EXIT     0 PASS, 1 FAIL, 2 tool/Yosys problem (nothing is judged then), 4 BLOCKED (yosys missing).

USAGE
  python3 -B rst_fanout_lint.py --top MOD (--files F ... | --filelist L.f) [--stub S.v ...] [--clock NET=DOMAIN ...]
          [--limit DOMAIN=N ...] [--root GLOB ...] [--config C.json] [--workdir DIR] [--json OUT] [--min-loads N]
          [--rows N] [--netlist EXISTING.json] [-D NAME]
"""
import argparse
import collections
import fnmatch
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mem_style_lint as vf  # noqa: E402  (file-list expansion only)

RESET_PINS = {
    "$adff": [("ARST", "async")], "$adffe": [("ARST", "async")],
    "$sdff": [("SRST", "sync")], "$sdffe": [("SRST", "sync")], "$sdffce": [("SRST", "sync")],
    "$aldff": [("ALOAD", "aload")], "$aldffe": [("ALOAD", "aload")],
    "$dffsr": [("SET", "set"), ("CLR", "clr")], "$dffsre": [("SET", "set"), ("CLR", "clr")],
    "$adlatch": [("ARST", "async")], "$dlatchsr": [("SET", "set"), ("CLR", "clr")],
}
FLOP_TYPES = set(RESET_PINS) | {"$dff", "$dffe", "$dlatch"}
DEFAULT_CLOCKS = [["neural_clk", "neural"], ["nclk", "neural"], ["dma_clk", "dma"], ["clk_x1", "dma"], ["dclk", "dma"],
                  ["exts_hclk", "exts_hclk"], ["ddr_hclk", "ddr_hclk"], ["hclk", "ddr_hclk"], ["cmos_pclk", "cmos"],
                  ["video_clk", "video"], ["clk", "clk"]]
DEFAULT_LIMITS = {"dma": 300, "neural": 3000}
ABSORB = ("$not", "$logic_not", "$reduce_bool", "$pos", "$buf")


def die(msg, rc=2):
    sys.stdout.write("RST_FANOUT_LINT: ERROR %s\n" % msg)
    sys.exit(rc)


def guard_workdir(wd, src):
    """build products never go into the package (the parent of src/)"""
    pkg = os.path.realpath(os.path.join(src, ".."))
    if os.path.realpath(wd).startswith(pkg + os.sep) or os.path.realpath(wd) == pkg:
        die("refusing to write inside the package: %s" % wd)


def run_yosys(yosys, files, stubs, top, workdir, defines, log):
    js = os.path.join(workdir, "netlist.json")
    ys = os.path.join(workdir, "rst_fanout.ys")
    lines = []
    dflags = " ".join("-D%s=%s" % (k, v) for k, v in defines.items())
    for st in stubs:
        lines.append('read_verilog -sv -lib %s "%s"' % (dflags, st))
    lines.append("read_verilog -sv %s %s" % (dflags, " ".join('"%s"' % f for f in files)))
    lines += ["hierarchy -top %s" % top, "proc", "opt_clean", "flatten", "opt_dff", "opt_clean",
              'write_json "%s"' % js]
    with open(ys, "w") as fh:
        fh.write("\n".join(lines) + "\n")
    r = subprocess.run([yosys, "-q", "-l", log, ys], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)
    if r.returncode != 0:
        sys.stdout.write(r.stdout[-3000:])
        die("yosys failed (rc=%d), see %s" % (r.returncode, log))
    return js


class Net(object):
    __slots__ = ("bit", "loads", "kinds", "other", "absorbed", "sinkregs")

    def __init__(self, bit):
        self.bit = bit
        self.loads = collections.Counter()      # domain -> flop reset pins
        self.kinds = collections.Counter()      # async / sync / ...
        self.other = []                         # non-reset sinks (cell, port)
        self.sinkregs = collections.Counter()   # sink register name -> bits


def analyze(js, top, cfg, minloads):
    mod = js["modules"][top]
    cells, netnames, ports = mod["cells"], mod["netnames"], mod.get("ports", {})
    alias = collections.defaultdict(list)       # bit -> [(name, hidden)]
    for nm, nd in netnames.items():
        for b in nd["bits"]:
            if isinstance(b, int):
                alias[b].append((nm, int(nd.get("hide_name", 0))))
    driver, sinks = {}, collections.defaultdict(list)
    for pn, pd in ports.items():
        for i, b in enumerate(pd["bits"]):
            if isinstance(b, int):
                if pd["direction"] == "input":
                    driver[b] = ("<port>", pn, i)
                else:
                    sinks[b].append(("<port>", pn, i))
    for cn, c in cells.items():
        pdirs = c.get("port_directions", {})
        for port, bits in c["connections"].items():
            d = pdirs.get(port)
            for i, b in enumerate(bits):
                if not isinstance(b, int):
                    continue
                if d == "output":
                    driver[b] = (cn, port, i)
                elif d == "input":
                    sinks[b].append((cn, port, i))
                else:
                    sinks[b].append((cn, port, i))          # unknown direction (black box): counted as a load
    def best_name(b):
        al = alias.get(b)
        if not al:
            return "<net %s>" % b
        pub = [a for a in al if not a[1]] or al
        pub.sort(key=lambda a: (a[0].count("."), len(a[0])))
        return pub[0][0]

    def bit_names(b):
        return [a[0] for a in alias.get(b, [])]

    def pretty(b):
        """readable name of a net: auto-named nets (driven by a logic gate) are shown as hierarchy.<type @file:line>"""
        nm = best_name(b)
        if not nm.startswith("$"):
            return nm
        d = driver.get(b)
        if d is None or d[0] == "<port>":
            return nm[:60]
        c = cells[d[0]]
        m = re.search(r"([^/\\|]+):(\d+)", c.get("attributes", {}).get("src", ""))
        where = "%s:%s" % (m.group(1), m.group(2)) if m else "?"
        prefix = ""
        cn = d[0]
        if cn.startswith("$flatten"):
            rest = cn[len("$flatten"):].lstrip("\\")
            k = rest.find(".$")
            if k > 0:
                prefix = rest[:k].replace(".\\", ".") + "."
        return "%s<%s @%s>" % (prefix, c["type"], where)

    clk_rules = [list(x) for x in (cfg.get("clocks") or [])] + [list(x) for x in DEFAULT_CLOCKS]

    def domain_of(b):
        # aliases are tried shallowest first (the top-level port name wins over the port names of sub-instances);
        # pass 1 matches the full alias, pass 2 its last path component
        names = sorted(bit_names(b), key=lambda x: (x.count("."), len(x)))
        for use_base in (False, True):
            for nm in names:
                base = re.sub(r"\[\d+\]$", "", re.split(r"[.\\/]", nm)[-1])
                for glob, dom in clk_rules:
                    if fnmatch.fnmatchcase(base if use_base else nm, glob):
                        return dom
        return "clk:" + best_name(b)

    def canon(b):
        """follow absorbable inverters back to the source net -> (root bit, set of absorbed cells)"""
        absorbed = set()
        for _ in range(16):
            d = driver.get(b)
            if d is None or d[0] == "<port>":
                break
            c = cells[d[0]]
            t = c["type"]
            if t in ("$not", "$logic_not", "$reduce_bool", "$pos", "$buf", "$reduce_or", "$reduce_and", "$reduce_xor"):
                a = c["connections"].get("A", [])
                if len(a) == 1 and isinstance(a[0], int):
                    absorbed.add(d[0])
                    b = a[0]
                    continue
                break
            if t in ("$eq", "$ne", "$eqx", "$nex"):
                a, bb = c["connections"].get("A", []), c["connections"].get("B", [])
                if len(a) == 1 and len(bb) == 1:
                    if isinstance(a[0], int) and not isinstance(bb[0], int):
                        absorbed.add(d[0])
                        b = a[0]
                        continue
                    if isinstance(bb[0], int) and not isinstance(a[0], int):
                        absorbed.add(d[0])
                        b = bb[0]
                        continue
                break
            break
        return b, absorbed

    nets = {}
    flops = 0
    flop_bits = 0
    absorbed_all = set()
    reset_pin_cells = set()
    for cn, c in cells.items():
        t = c["type"]
        if t not in FLOP_TYPES:
            continue
        w = int(c["parameters"].get("WIDTH", "0"), 2) if isinstance(c["parameters"].get("WIDTH"), str) else int(c["parameters"].get("WIDTH", 0))
        flops += 1
        flop_bits += w
        clk = c["connections"].get("CLK") or c["connections"].get("EN") or []
        dom = domain_of(clk[0]) if clk and isinstance(clk[0], int) else "none"
        q = c["connections"].get("Q", [])
        qn = best_name(q[0]) if q and isinstance(q[0], int) else cn
        for pin, kind in RESET_PINS.get(t, []):
            sig = c["connections"].get(pin, [])
            for i, b in enumerate(sig):
                if not isinstance(b, int):
                    continue
                root, ab = canon(b)
                absorbed_all |= ab
                n = nets.get(root)
                if n is None:
                    n = nets[root] = Net(root)
                if len(sig) == 1:
                    n.loads[dom] += w
                    n.kinds[kind] += w
                    n.sinkregs[qn] += w
                else:
                    n.loads[dom] += 1
                    n.kinds[kind] += 1
                    n.sinkregs[qn] += 1
            reset_pin_cells.add((cn, pin))
    # other sinks of each reset root
    for root, n in nets.items():
        for (cn, port, i) in sinks.get(root, []):
            if cn in absorbed_all or (cn, port) in reset_pin_cells:
                continue
            n.other.append((cn, port))

    rows = []
    for root, n in nets.items():
        total = sum(n.loads.values())
        d = driver.get(root)
        if d is None:
            drv = "const/undriven"
        elif d[0] == "<port>":
            drv = "port %s" % d[1]
        else:
            c = cells[d[0]]
            if c["type"] in FLOP_TYPES:
                ck = c["connections"].get("CLK", [])
                drv = "flop (%s clk %s)" % (c["type"], domain_of(ck[0]) if ck and isinstance(ck[0], int) else "?")
            else:
                drv = "logic %s" % c["type"]
        names = bit_names(root)
        rows.append({"bit": root, "name": pretty(root), "aliases": sorted(set(names), key=lambda x: (x.count("."), len(x)))[:6],
                     "driver": drv, "loads": dict(n.loads), "total": total, "other": len(n.other), "kinds": dict(n.kinds),
                     "is_port": drv.startswith("port"), "obj": n, "dcell": d})
    rows.sort(key=lambda r: (-(r["total"] + r["other"]), r["name"]))
    def drv_desc(b):
        d = driver.get(b)
        if d is None:
            return "const/undriven"
        if d[0] == "<port>":
            return "port %s" % d[1]
        c = cells[d[0]]
        if c["type"] in FLOP_TYPES:
            ck = c["connections"].get("CLK", [])
            return "flop (%s clk %s)" % (c["type"], domain_of(ck[0]) if ck and isinstance(ck[0], int) else "?")
        return "logic %s" % c["type"]

    bbox = collections.Counter(c["type"] for c in cells.values() if not c["type"].startswith("$"))
    return {"bbox": bbox, "rows": rows, "nets": nets, "absorbed": absorbed_all, "reset_pin_cells": reset_pin_cells, "drv_desc": drv_desc,
            "alias": alias, "cells": cells, "driver": driver, "sinks": sinks, "flops": flops,
            "flop_bits": flop_bits, "domain_of": domain_of, "best_name": pretty, "bit_names": bit_names, "mod": mod}


def glob_any(globs, names):
    for g in globs:
        for nm in names:
            if fnmatch.fnmatchcase(nm, g):
                return True
    return False


def judge(res, cfg, minloads, nrows, out):
    rows = res["rows"]
    limits = dict(DEFAULT_LIMITS)
    limits.update(cfg.get("limits") or {})
    roots = cfg.get("roots") or []
    budgets = cfg.get("budgets") or {}
    fails, notes = [], []
    out.write("\n== reset nets (one load = one flop bit with its ARST/SRST/SET/CLR pin on the net; clock domains from the clock map) ==\n")
    out.write("%-44s %-26s %-28s %8s %7s %-18s %s\n" % ("reset net", "driver", "loads per domain", "total", "other", "limit", "verdict"))
    shown = 0
    for r in rows:
        status, why = "ok", ""
        names = r["aliases"] + [r["name"]]
        is_root = glob_any(roots, names)
        lim_txt = "-"
        for dom, cnt in sorted(r["loads"].items()):
            lim = limits.get(dom)
            tot_dom = cnt + (r["other"] if len(r["loads"]) == 1 else 0)
            if r["is_port"]:
                b = None
                for g, v in budgets.items():
                    if glob_any([g], names):
                        b = v
                if b is not None:
                    lim_txt = "budget %d" % b
                    if tot_dom > b:
                        status, why = "FAIL", "RST-1 port %s drives %d loads > budget %d" % (r["name"], tot_dom, b)
                else:
                    lim_txt = "port (info)"
                    if status == "ok":
                        status = "PORT"
            elif is_root:
                lim_txt = "root"
                if status == "ok":
                    status = "ROOT"
            elif lim is not None:
                lim_txt = "<= %d" % lim
                if tot_dom > lim:
                    status, why = "FAIL", "RST-1 %s: %d loads > %d (domain %s)" % (r["name"], tot_dom, lim, dom)
        if status == "FAIL":
            fails.append(why)
        r["status"], r["limit"] = status, lim_txt
        if r["total"] + r["other"] >= minloads and shown < nrows:
            shown += 1
            out.write("%-44s %-26s %-28s %8d %7d %-18s %s%s\n" % (
                r["name"][:44], r["driver"][:26], ",".join("%s=%d" % kv for kv in sorted(r["loads"].items()))[:28],
                r["total"], r["other"], lim_txt, status, (" (" + why + ")") if why else ""))
    if res["bbox"]:
        out.write("NOTE black boxes (modules without a definition in the file list; their flops are NOT counted): %s\n"
                  % ", ".join("%s x%d" % kv for kv in sorted(res["bbox"].items())))
    hidden = sum(1 for r in rows if r["total"] + r["other"] < minloads)
    out.write("(%d further reset nets with fewer than %d loads not shown; %d flops = %d flop bits in the flat design)\n"
              % (hidden, minloads, res["flops"], res["flop_bits"]))

    # ---- replica groups
    for g in cfg.get("replicas") or []:
        out.write("\n== replica group '%s' (match %s) ==\n" % (g.get("name", g["match"]), g["match"]))
        match = [r for r in rows if glob_any([g["match"]], r["aliases"] + [r["name"]])]
        # replicas that carry no reset load are invisible in `rows`: look for them by name too
        nm_all = {}
        for b, al in res["alias"].items():
            for nm, _h in al:
                if fnmatch.fnmatchcase(nm, g["match"]):
                    nm_all.setdefault(b, nm)
        cnt = len(set(nm_all) | set(r["bit"] for r in match))
        mn = g.get("min_count", 1)
        lim = g.get("max_loads", limits.get(g.get("domain"), None))
        if cnt == 0:
            if g.get("required", False):
                fails.append("RST-2 replica group '%s': no net matches %s" % (g.get("name"), g["match"]))
                out.write("MISSING: no net matches %s\n" % g["match"])
            else:
                out.write("not present in this design (group not required here)\n")
            continue
        out.write("%d replica nets (min %d)\n" % (cnt, mn))
        if cnt < mn:
            fails.append("RST-2 replica group '%s': %d replicas < %d" % (g.get("name"), cnt, mn))
        for b in sorted(set(nm_all) | set(r["bit"] for r in match)):
            rr = next((x for x in rows if x["bit"] == b), None)
            if rr is not None:
                loads = rr["total"] + rr["other"]
            else:                                  # a replica without reset-pin loads: count every non-inverter sink
                loads = sum(1 for (cn, port, _i) in res["sinks"].get(b, []) if cn not in res["absorbed"])
            dnm = res["drv_desc"](b)
            msgs = []
            if lim is not None and loads > lim:
                msgs.append("%d loads > %d" % (loads, lim))
            d = res["driver"].get(b)
            c = res["cells"][d[0]] if d and d[0] != "<port>" else None
            is_flop = c is not None and c["type"] in FLOP_TYPES
            rec = g.get("recipe")
            if rec in ("async_clear_d1", "registered") and not is_flop:
                msgs.append("not a registered net (driver %s)" % dnm)
            if rec == "async_clear_d1" and is_flop:
                if c["type"] not in ("$adff", "$adffe", "$dffsr", "$dffsre"):
                    msgs.append("not an async clear/set flop (%s)" % c["type"])
                else:
                    dd = c["connections"].get("D", [])
                    if not (len(dd) == 1 and dd[0] in ("1", 1) and not isinstance(dd[0], int)):
                        msgs.append("D is not constant 1")
                    rs = c["connections"].get("ARST") or c["connections"].get("CLR") or []
                    if g.get("root") and rs and isinstance(rs[0], int):
                        rb, _ab = res_canon(res, rs[0])
                        if not glob_any([g["root"]], res["bit_names"](rb)):
                            msgs.append("async reset is not the root %s (%s)" % (g["root"], res["best_name"](rb)))
            if g.get("keep"):
                kept = False
                for nm, _h in res["alias"].get(b, []):
                    nd = res["mod"]["netnames"].get(nm, {})
                    if "syn_keep" in nd.get("attributes", {}) or "keep" in nd.get("attributes", {}):
                        kept = True
                if not kept:
                    msgs.append("no syn_keep attribute on the net")
            if g.get("control_only") and rr is not None:
                wide = [(nm, w) for nm, w in rr["obj"].sinkregs.items() if w >= 32]
                if wide:
                    notes.append("WARN replica %s resets wide data register(s): %s" % (nm_all.get(b, rr["name"]), ", ".join("%s(%d)" % x for x in wide[:3])))
            out.write("  %-40s %-28s loads=%-6d %s\n" % (nm_all.get(b, rr["name"] if rr else str(b))[:40], dnm[:28], loads, "OK" if not msgs else "FAIL: " + "; ".join(msgs)))
            if msgs:
                fails.append("RST-2 replica %s: %s" % (nm_all.get(b, str(b)), "; ".join(msgs)))
    # ---- sink rules (R-RST-3)
    for sr in cfg.get("sink_rules") or []:
        out.write("\n== sink rule %s: only %s may hang on %s ==\n" % (sr.get("name", "?"), ", ".join(sr["allowed"]), sr["net"]))
        tgt = [r for r in rows if glob_any([sr["net"]], r["aliases"] + [r["name"]])]
        if not tgt:
            out.write("net not present / no reset loads (rule trivially satisfied)\n")
            continue
        for r in tgt:
            bad = []
            for nm, w in r["obj"].sinkregs.items():
                if not glob_any(sr["allowed"], [nm]):
                    bad.append((nm, w))
            for (cn, port) in r["obj"].other:
                nm = res["best_name"](res["cells"][cn]["connections"].get("Q", [None])[0]) if cn in res["cells"] and res["cells"][cn]["connections"].get("Q") else cn
                if not glob_any(sr["allowed"], [nm]):
                    bad.append((nm + "." + port, 1))
            out.write("%s: %d sink(s) outside the allowed list%s\n" % (r["name"], len(bad), "" if not bad else ": " + ", ".join("%s(%d)" % x for x in bad[:8])))
            if bad:
                fails.append("RST-3 sink rule %s: %d loads of %s outside %s" % (sr.get("name"), len(bad), r["name"], sr["allowed"]))
    for n in notes:
        out.write(n + "\n")
    return fails


def res_canon(res, b):
    """canonical root of a bit (inverters absorbed) - helper used by the recipe check"""
    cells, driver = res["cells"], res["driver"]
    for _ in range(16):
        d = driver.get(b)
        if d is None or d[0] == "<port>":
            break
        c = cells[d[0]]
        if c["type"] in ABSORB:
            a = c["connections"].get("A", [])
            if len(a) == 1 and isinstance(a[0], int):
                b = a[0]
                continue
        break
    return b, set()


# --------------------------------------------------------------------------------------------- live-tree units
# One Yosys elaboration per unit; the limits are those of contract S2.3 (dma replicas 300 loads, neural 3000).
# `budgets` are the loads a top-level reset input of the unit may carry (= replicas the parent provides x 300 / 3000);
# `roots` are global reset roots (the neural_rst_n LW net of S2.2); `replicas` / `sink_rules` are the replica list of S2.3 and R-RST-3.
_DDR = ["rtl_p10/eits_p10_ddr_arb.v", "rtl_p10/eits_p10_ddr_ctx.v", "rtl_p10/eits_p10_ddr_dataq.v", "rtl_p10/eits_p10_ddr_wstage.v",
        "rtl_p10/eits_p10_fifo.v", "rtl_p10/eits_p10_cdc_sync.v"]
LIVE_UNITS = [
    {"name": "ddr_subsys", "top": "eits_p10_ddr_subsys",
     "files": ["rtl_p10/eits_p10_ddr_subsys.v", "rtl_p10/eits_p10_ahb64_bridge.v", "rtl_p10/eits_p10_dma.v"] + _DDR,
     "clocks": [["clk", "dma"], ["hclk", "ddr_hclk"]]},
    {"name": "ddr_hub", "top": "eits_p10_ddr_hub",
     "files": ["rtl_p10/eits_p10_ddr_hub.v", "rtl_p10/eits_p10_ahb64_bridge_rc.v"] + _DDR,
     "clocks": [["clk", "dma"], ["hclk", "ddr_hclk"]],
     "budgets": {"rst_n": 900}, "budget_note": "S2.3: the hub group has 3 replicas x 300 loads"},
    {"name": "eng_xing", "top": "eits_p10_eng_xing",
     "files": ["rtl_p10/eits_p10_eng_xing.v", "rtl_p10/eits_p10_xfifo_a.v", "rtl_p10/eits_p10_xfifo_s.v", "rtl_soc/vid/snn_reset_sync.v"],
     "clocks": [["nclk", "neural"], ["dclk", "dma"]],
     "budgets": {"drst_n": 300}, "roots": ["nrst_n"], "budget_note": "S2.3: the xing dma half has 1 replica x 300 loads"},
    {"name": "rst_rep", "top": "eits_p10_rst_rep",
     "files": ["rtl_p10/eits_p10_rst_rep.v"],
     "clocks": [["clk", "dma"]],
     "replicas": [{"name": "dma replicas (S2.3: >= 6, async clear from the root, D = 1)", "match": "*rep_q", "domain": "dma",
                   "min_count": 6, "max_loads": 300, "recipe": "async_clear_d1", "root": "arst_n", "keep": True,
                   "control_only": True, "required": True}]},
    {"name": "engine_top", "top": "eits_engine_top_full", "filelist": "rtl_p10/rtl.f",
     "clocks": [["clk", "neural"]], "roots": ["rst_n"], "slow": True,
     "replicas": [{"name": "dp_rst_n replicas (S2.3: 8 registered replicas, syn_keep, <= 3k loads each)", "match": "*dp_rst_rep*",
                   "domain": "neural", "min_count": 8, "max_loads": 3000, "recipe": "registered", "keep": True, "required": False}]},
]


def run_unit(u, src, a, out):
    """-> (fails list, max loads, nets) ; None on a tool problem"""
    cfg = {"clocks": [list(x) for x in u.get("clocks", [])], "limits": dict(u.get("limits", {})), "roots": list(u.get("roots", [])),
           "budgets": dict(u.get("budgets", {})), "replicas": u.get("replicas", []), "sink_rules": u.get("sink_rules", [])}
    files = [f if os.path.isabs(f) else os.path.join(src, f) for f in u.get("files", [])]
    if u.get("filelist"):
        lst = u["filelist"] if os.path.isabs(u["filelist"]) else os.path.join(src, u["filelist"])
        files += vf.read_filelist(lst)
    files = [f.replace(os.path.realpath("/tmp/eits_pkg"), "/tmp/eits_pkg") for f in files]
    missing = [f for f in files if not os.path.isfile(f)]
    if missing:
        out.write("\nRST unit %s: SKIPPED (file not present yet: %s)\n" % (u["name"], ", ".join(os.path.relpath(m, src) for m in missing)))
        return "skip"
    wd = os.path.join(a.workdir, u["name"]) if a.workdir else tempfile.mkdtemp(prefix="rst_fanout_%s_" % u["name"])
    guard_workdir(wd, src)
    os.makedirs(wd, exist_ok=True)
    out.write("\n=== unit %s: top=%s files=%d%s\n" % (u["name"], u["top"], len(files), ("  [%s]" % u["budget_note"]) if u.get("budget_note") else ""))
    out.flush()
    js_path = run_yosys(a.yosys, files, [], u["top"], wd, {}, os.path.join(wd, "yosys.log"))
    with open(js_path) as fh:
        js = json.load(fh)
    res = analyze(js, u["top"], cfg, a.min_loads)
    fails = judge(res, cfg, a.min_loads, a.rows, out)
    mx = max([r["total"] + r["other"] for r in res["rows"]] or [0])
    return {"unit": u["name"], "fails": fails, "max_loads": mx, "nets": len(res["rows"]),
            "table": [{k: r[k] for k in ("name", "driver", "loads", "total", "other", "status", "limit")} for r in res["rows"][:60]]}


def main(argv=None):
    ap = argparse.ArgumentParser(description="reset-net fan-out lint (contract S2.3)")
    ap.add_argument("--top")
    ap.add_argument("--files", nargs="*", default=[])
    ap.add_argument("--filelist", nargs="*", default=[])
    ap.add_argument("--stub", nargs="*", default=[], help="black-box stub files (read_verilog -lib)")
    ap.add_argument("--clock", action="append", default=[], help="NETGLOB=DOMAIN (first match wins, before the defaults)")
    ap.add_argument("--limit", action="append", default=[], help="DOMAIN=N loads per net")
    ap.add_argument("--root", action="append", default=[], help="glob of a reset net that is a global root (not limited)")
    ap.add_argument("--budget", action="append", default=[], help="GLOB=N budget of a top-level reset input")
    ap.add_argument("--config", default=None)
    ap.add_argument("--live", action="store_true", help="run the built-in LIVE_UNITS (one Yosys run each)")
    ap.add_argument("--unit", nargs="*", default=None, help="names of LIVE_UNITS (default all)")
    ap.add_argument("--quick", action="store_true", help="--live: skip the slow units (engine top)")
    ap.add_argument("--dump-config", action="store_true")
    ap.add_argument("--src", default=None)
    ap.add_argument("--workdir", default=None)
    ap.add_argument("--yosys", default="yosys")
    ap.add_argument("--json", default=None)
    ap.add_argument("--min-loads", type=int, default=8)
    ap.add_argument("--rows", type=int, default=40)
    ap.add_argument("--netlist", default=None, help="analyse an existing Yosys JSON instead of running Yosys")
    ap.add_argument("-D", dest="defines", action="append", default=[])
    a = ap.parse_args(argv)
    out = sys.stdout
    if a.dump_config:
        json.dump({"units": LIVE_UNITS}, out, indent=1)
        out.write("\n")
        return 0
    src = os.path.realpath(a.src) if a.src else os.path.realpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "src"))
    if a.live:
        if shutil.which(a.yosys) is None:
            die("BLOCKED: yosys not found", 4)
        sel = [u for u in LIVE_UNITS if (a.unit is None or u["name"] in a.unit) and not (a.quick and u.get("slow"))]
        allfails, results, skipped = [], [], 0
        for u in sel:
            r = run_unit(u, src, a, out)
            if r == "skip":
                skipped += 1
                continue
            results.append(r)
            allfails += ["%s: %s" % (u["name"], f) for f in r["fails"]]
        if a.json:
            with open(a.json, "w") as fh:
                json.dump(results, fh, indent=1)
        out.write("\nRST_FANOUT_LINT: %s units=%d skipped=%d fail=%d max_loads=%d\n" % (
            "FAIL" if allfails else "PASS", len(results), skipped, len(allfails), max([r["max_loads"] for r in results] or [0])))
        for f in allfails:
            out.write("  FAIL: %s\n" % f)
        return 1 if allfails else 0
    if not a.top:
        ap.error("--top is required (or --live)")
    cfg = {}
    if a.config:
        with open(a.config) as fh:
            cfg = json.load(fh)
    cfg.setdefault("clocks", [])
    for c in a.clock:
        g, _, d = c.partition("=")
        cfg["clocks"].insert(0, [g, d])
    cfg.setdefault("limits", {})
    for l in a.limit:
        d, _, n = l.partition("=")
        cfg["limits"][d] = int(n)
    cfg.setdefault("roots", [])
    cfg["roots"] = list(cfg["roots"]) + a.root
    cfg.setdefault("budgets", {})
    for b in a.budget:
        g, _, n = b.partition("=")
        cfg["budgets"][g] = int(n)
    if a.netlist:
        js_path = a.netlist
        out.write("RST_FANOUT_LINT: analysing existing netlist %s\n" % js_path)
    else:
        if shutil.which(a.yosys) is None:
            die("BLOCKED: yosys not found", 4)
        files = [os.path.abspath(f) for f in a.files]
        for lst in a.filelist:
            for f in vf.read_filelist(lst):
                files.append(f.replace(os.path.realpath("/tmp/eits_pkg"), "/tmp/eits_pkg"))
        files = list(collections.OrderedDict.fromkeys(files))
        if not files:
            die("no input files")
        wd = a.workdir or tempfile.mkdtemp(prefix="rst_fanout_")
        guard_workdir(wd, src)
        os.makedirs(wd, exist_ok=True)
        defines = {}
        for d in a.defines:
            k, _, v = d.partition("=")
            defines[k] = v or "1"
        log = os.path.join(wd, "yosys.log")
        out.write("RST_FANOUT_LINT: top=%s files=%d workdir=%s\n" % (a.top, len(files), wd))
        js_path = run_yosys(a.yosys, files, [os.path.abspath(x) for x in a.stub], a.top, wd, defines, log)
    with open(js_path) as fh:
        js = json.load(fh)
    if a.top not in js["modules"]:
        die("top %s not in the netlist" % a.top)
    res = analyze(js, a.top, cfg, a.min_loads)
    fails = judge(res, cfg, a.min_loads, a.rows, out)
    mx = max([r["total"] + r["other"] for r in res["rows"]] or [0])
    if a.json:
        jj = {"top": a.top, "flops": res["flops"], "flop_bits": res["flop_bits"], "fails": fails,
              "nets": [{k: r[k] for k in ("name", "aliases", "driver", "loads", "total", "other", "kinds", "status", "limit")} for r in res["rows"]]}
        with open(a.json, "w") as fh:
            json.dump(jj, fh, indent=1)
    out.write("\nRST_FANOUT_LINT: %s top=%s nets=%d max_loads=%d fail=%d\n" % ("FAIL" if fails else "PASS", a.top, len(res["rows"]), mx, len(fails)))
    for f in fails:
        out.write("  FAIL: %s\n" % f)
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
