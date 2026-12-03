#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""cdc_lint_p10.py - structural clock-domain-crossing lint of the P10 RTL (contract S2.6, S8.1(b), decisions D-30 / D-31).

PURPOSE
  Zero-delay RTL simulation cannot show metastability or Gray-bus skew; CDC safety rests on structure (contract S2.6).
  This tool checks the structural rules of S2.6 on the source text, for every crossing it finds:
    CDC-1  the source of every crossing bit is a flop output: no logic between it and the first synchroniser flop
           (a combinational Gray encode, an inverter, an AND ... in front of the first stage is a FAIL)
    CDC-2  the synchroniser is a project primitive (eits_vid_sync1, eits_p10_cdc_sync, snn_reset_sync, eits_vid_snap)
           or an inline chain of >= 2 flops in the destination domain whose flops carry the full attribute set
           (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *)  (names are case-sensitive: lower-case async_reg alone
           is the defect A9c of the review)
    CDC-3  the first flop of a chain feeds only the second flop (no other reader)
    CDC-4  buses cross only as Gray counters (a flop assigned from x ^ (x >> 1) or a bin2gray-style function, or a
           constant), through eits_vid_snap, or as a protocol-stable bundle DECLARED in the config (bundle + qualifier
           level; when the qualifier is given, every clocked read of the bundle in the destination domain must sit under a
           condition that contains it)
    CDC-5  a signal of another clock domain used in logic / conditions without any of the above is FAIL (direct use)
    CDC-6  an asynchronous reset pin or a synchronous reset condition driven from another domain without a reset
           synchroniser is FAIL
    CDC-7  an array written in one domain and read in another (the data store of an async FIFO) is accepted only inside a
           module that also carries Gray 2-FF crossings in BOTH directions (the pointer handshake); else FAIL
    CDC-8  a register assigned in always blocks of more than one domain, or a clock that cannot be traced to the clock map
  Rows: unit | instance | from -> to | signal (root flops) | mechanism | verdict | note.

METHOD
  Parse (shared front end of mem_style_lint.py), elaborate the hierarchy below --top with the instance parameters
  (generate-if evaluated, generate-for bodies elaborated once), resolve the clock of every clocked always block through
  the port connections up to the top ports and map it with the clock map (JSON, below), propagate the domain of every net
  (registers: domain of their clock; wires: union of their drivers; instance ports through the connections), and report
  every read of a foreign-domain net in a clocked block as a crossing.  Project primitives are black boxes whose input
  connections are judged (flop source, domain of the clock port).

CONFIG (JSON; --config FILE, the built-in LIVE_UNITS below are the same schema; every key optional)
  {"clocks":  {"wclk": "W", "rclk": "R"},                 top-level clock net (glob) -> domain label; default = the net name
   "ports":   [["wr_*", "W"], ["rd_*", "R"]],             top-level input port (glob) -> domain, first match wins; unlisted inputs
                                                          get the domain UNSPEC (reported as WARN rows)
   "registered": ["wr_valid"],                            top-level inputs that are flop outputs in their domain
   "primitives": {"mod": {"kind": "sync|rsync|snap", "clk": "clk", "in": ["d"], "out": ["q"]}},   added to the project list
   "bundles":  [{"module": "m", "signals": ["b_addr"], "qualifier": "req_s", "note": "..."}],      protocol-stable bundles
   "judge":    ["eits_p10_*"],                             module globs whose crossings are judged; others are BASELINE rows
   "waivers":  [{"match": "u_x.sig", "rule": "CDC-5", "reason": "..."}],     glob on 'instance.signal', 'signal' or the name of a root
                                                          flop of the crossing (the part after '<-' in a row); verdict WAIVED
   "levels":   ["u_irq_sync*"]}                           instance globs of W-bit sync primitives that carry independent levels

OUTPUT   unit table, crossing rows, per-instance clock-domain summary, last line
         'CDC_LINT_P10: PASS|FAIL units=N crossings=M fail=F warn=W waived=X'.
EXIT     0 PASS, 1 FAIL, 2 tool problem (parse / elaboration error: fail closed).

LIMITS (stated, not hidden): signal granularity is the declared net (bit-level skew inside a bus is not seen); functions
  are opaque except bin2gray-style bodies; a clock reached through logic is labelled gen:<path> and judged as its own
  domain; hierarchical references into other instances are ignored; an instance of a module without a definition is a
  black box (reported, outputs get no domain).
"""
import argparse
import collections
import fnmatch
import glob
import json
import os
import re
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mem_style_lint as vf  # noqa: E402

DEFAULT_PRIMS = {
    "eits_vid_sync1": {"kind": "sync", "clk": "clk", "in": ["d"], "out": ["q"]},
    "eits_p10_cdc_sync": {"kind": "sync", "clk": "clk", "in": ["d"], "out": ["q"]},
    "snn_reset_sync": {"kind": "rsync", "clk": "clk", "in": ["arst_n"], "out": ["srst_n"]},
    "eits_vid_snap": {"kind": "snap", "src_clk": "src_clk", "dst_clk": "dst_clk", "in": ["src_data"],
                      "out": ["dst_data", "dst_valid"]},
}
SYNC_ATTRS = (("ASYNC_REG", ("true",)), ("syn_preserve", ("1", "true")), ("syn_keep", ("1", "true")))
RESET_RE = re.compile(r"(^|[_.])[a-z]?(rst|reset)", re.I)          # rst_n, arst_n, hresetn, h_rst_ds ... but not "first", "burst"

# --------------------------------------------------------------------------------------------- live-tree units
# Every unit = one --top elaboration with its own clock map.  Domain labels are the clock port names unless mapped.
# `bundles` are the four-phase / held-bundle crossings of the lane-D CPU bridge (S3.6, INTERFACE.md 4.8): the request
# bundle b_* is read by the dclk FSM only under req_s (synchronised req_lvl), the response bundle r_data by hclk under ack_s.
def _bridge_bundles(mod, resp_signals, resp_note):
    return [{"module": mod, "signals": ["b_addr", "b_wr", "b_dw", "b_wdata"], "qualifier": "req_s",
             "note": "request bundle, loaded before req_lvl rises, stable while req_lvl = 1"},
            {"module": mod, "signals": resp_signals, "qualifier": "ack_s", "note": resp_note}]


_BRIDGE_B = _bridge_bundles("eits_p10_ahb64_bridge", ["r_data"], "response bundle, stable while ack_lvl = 1")
_BRIDGE_RC_B = _bridge_bundles("eits_p10_ahb64_bridge_rc", ["rdata"],
                               "arbiter response FIFO head: stable while ack_lvl = 1 (rdata_ready stays 0 until req_lvl fell)")
_BRIDGE_RC_B[0]["signals"] += ["b_wide", "b_line", "b_lanes"]
_BRIDGE_RC_B[0]["require_high"] = True
_BRIDGE_RC_B[0]["note"] = ("request bundle loaded with req_lvl; D_IDLE captures only under synchronized req_s; "
                           "peer reset acknowledgment gates reuse on independent restarts")

_DDR_FILES = ["rtl_p10/eits_p10_ddr_arb.v", "rtl_p10/eits_p10_ddr_ctx.v", "rtl_p10/eits_p10_ddr_dataq.v",
              "rtl_p10/eits_p10_ddr_wstage.v", "rtl_p10/eits_p10_fifo.v", "rtl_p10/eits_p10_cdc_sync.v"]

LIVE_UNITS = [
    {"name": "async_fifo", "top": "eits_p10_async_fifo",
     "files": ["rtl_p10/eits_p10_async_fifo.v"],
     "clocks": {"wclk": "WCLK", "rclk": "RCLK"},
     "ports": [["w*", "WCLK"], ["r*", "RCLK"]]},
    {"name": "async_fifo_camera_folded", "top": "eits_p10_async_fifo",
     "params": {"FOLD_CAMERA": 1, "WIDTH": 288, "AW": 9, "DEPTH": 512},
     "files": ["rtl_p10/eits_p10_async_fifo.v", "rtl_p10/eits_p10_xfifo_a.v"],
     "clocks": {"wclk": "WCLK", "rclk": "RCLK"},
     "ports": [["w*", "WCLK"], ["r*", "RCLK"]]},
    {"name": "xfifo_a_ff", "top": "eits_p10_xfifo_a", "params": {"STYLE": 0},
     "files": ["rtl_p10/eits_p10_xfifo_a.v"],
     "clocks": {"wclk": "WCLK", "rclk": "RCLK"},
     "ports": [["w*", "WCLK"], ["r*", "RCLK"]]},
    {"name": "xfifo_a_bram", "top": "eits_p10_xfifo_a", "params": {"STYLE": 1, "WIDTH": 288, "AW": 5},
     "files": ["rtl_p10/eits_p10_xfifo_a.v"],
     "clocks": {"wclk": "WCLK", "rclk": "RCLK"},
     "ports": [["w*", "WCLK"], ["r*", "RCLK"]]},
    {"name": "cdc_sync", "top": "eits_p10_cdc_sync",
     "files": ["rtl_p10/eits_p10_cdc_sync.v"], "clocks": {"clk": "DST"}, "ports": [["d", "SRC"]], "registered": ["d"]},
    {"name": "vid_sync1", "top": "eits_vid_sync1",
     "files": ["rtl_soc/vid/eits_vid_sync1.v"], "clocks": {"clk": "DST"}, "ports": [["d", "SRC"]], "registered": ["d"]},
    {"name": "snn_reset_sync", "top": "snn_reset_sync",
     "files": ["rtl_soc/vid/snn_reset_sync.v"], "clocks": {"clk": "DST"}, "ports": [["arst_n", "SRC"]], "registered": ["arst_n"]},
    {"name": "vid_snap", "top": "eits_vid_snap",
     "files": ["rtl_soc/vid/eits_vid_snap.v"], "clocks": {"src_clk": "SRC", "dst_clk": "DST"},
     "ports": [["src_*", "SRC"], ["dst_*", "DST"]],
     "bundles": [{"module": "eits_vid_snap", "signals": ["hold_src"], "qualifier": "req_sync2_dst",
                  "note": "hold_src is written only while idle and read by dst_clk only when req_sync2_dst != ack_tog_dst"}]},
    {"name": "ahb64_bridge", "top": "eits_p10_ahb64_bridge",
     "files": ["rtl_p10/eits_p10_ahb64_bridge.v", "rtl_p10/eits_p10_cdc_sync.v"],
     "clocks": {"hclk": "ddr_hclk", "dclk": "dma_clk"},
     "ports": [["h*", "ddr_hclk"], ["*", "dma_clk"]], "bundles": _BRIDGE_B},
    {"name": "ahb64_bridge_rc", "top": "eits_p10_ahb64_bridge_rc",
     "files": ["rtl_p10/eits_p10_ahb64_bridge_rc.v", "rtl_p10/eits_p10_cdc_sync.v"],
     "clocks": {"hclk": "ddr_hclk", "dclk": "dma_clk"},
     "ports": [["rc_en", "ddr_hclk"], ["rd_ahead", "ddr_hclk"], ["h*", "ddr_hclk"], ["*", "dma_clk"]], "bundles": _BRIDGE_RC_B},
    {"name": "cam_cdc_bridge", "top": "eits_p10_cam_cdc_bridge",
     "files": ["rtl_p10/eits_p10_cam_cdc_bridge.v", "rtl_p10/eits_p10_cam_ring_writer.v", "rtl_p10/eits_p10_async_fifo.v"],
     "clocks": {"cmos_pclk": "cmos_pclk", "dma_clk": "dma_clk"},
     "ports": [["odma_*", "dma_clk"], ["dma_*", "dma_clk"], ["fifo_*", "cmos_pclk"], ["*", "cmos_pclk"]]},
    {"name": "ddr_subsys", "top": "eits_p10_ddr_subsys",
     "files": ["rtl_p10/eits_p10_ddr_subsys.v", "rtl_p10/eits_p10_ahb64_bridge.v", "rtl_p10/eits_p10_dma.v"] + _DDR_FILES,
     "clocks": {"clk": "dma_clk", "hclk": "ddr_hclk"},
     "ports": [["h*", "ddr_hclk"], ["*", "dma_clk"]], "bundles": _BRIDGE_B},
    {"name": "eng_xing", "top": "eits_p10_eng_xing",
     "files": ["rtl_p10/eits_p10_eng_xing.v", "rtl_p10/eits_p10_xfifo_a.v", "rtl_p10/eits_p10_xfifo_s.v", "rtl_soc/vid/snn_reset_sync.v"],
     "clocks": {"nclk": "neural_clk", "dclk": "dma_clk"},
     "ports": [["nrst_n", "neural_clk"], ["dma_rst_n", "dma_clk"], ["drst_n", "dma_clk"], ["e_*", "neural_clk"], ["p_*", "neural_clk"],
               ["c2_*", "dma_clk"], ["c3_*", "dma_clk"], ["cam_*", "dma_clk"]]},
    {"name": "ddr_hub", "top": "eits_p10_ddr_hub",
     "files": ["rtl_p10/eits_p10_ddr_hub.v", "rtl_p10/eits_p10_ahb64_bridge_rc.v"] + _DDR_FILES,
     "clocks": {"clk": "dma_clk", "hclk": "ddr_hclk"},
     "ports": [["rc_en", "neural_clk"], ["rd_ahead", "neural_clk"], ["h*", "ddr_hclk"], ["*", "dma_clk"]],
     "registered": ["rc_en", "rd_ahead"], "bundles": _BRIDGE_RC_B},
    # whole top (S2.6): not part of the default gate while eits_soc_top_p10 is under construction; vendor IP are black boxes.
    # The V2 glue inside the top and the byte-identical V2 copies (cam_cap) are judged like new code until the Owner decides waivers.
    {"name": "soc_top", "top": "eits_soc_top_p10", "default": False,
     "files": ["rtl_soc/*.v", "rtl_soc/vid/*.v", "rtl_soc/cam/*.v", "rtl_p10/*.v", "rtl_canonical/*.v"],
     "clocks": {"clk": "clk", "cmos_pclk": "cmos_pclk", "neural_clk": "neural_clk", "u_clk_rst.neu_c1": "neural_clk",
                "ddr_hclk": "ddr_hclk", "exts_hclk": "exts_hclk", "dma_clk": "dma_clk", "video_clk": "video_clk",
                "serial_clk": "serial_clk", "ae_*": "ae_core", "rtc_clk_32k": "rtc", "xclk_24": "xclk_24"},
     "ports": [["cmos_*", "cmos_pclk"], ["rst_n", "clk"], ["*", "EXT"]],
     "judge": ["eits_p10_*", "eits_soc_top_p10"], "bundles": _BRIDGE_RC_B + _BRIDGE_B},
]


# --------------------------------------------------------------------------------------------- model
class Node(object):
    __slots__ = ("inst", "decl", "key", "dom", "roots", "flop", "drivers", "readers", "reg", "blocks", "is_array",
                 "gray", "is_port_in", "assigns")

    def __init__(self, inst, decl):
        self.inst, self.decl = inst, decl
        self.key = (id(inst), decl.scope, decl.name)
        self.dom = set()
        self.roots = set()
        self.flop = None            # True / False after finish()
        self.drivers = []           # Edge list
        self.readers = []           # Stmt list (clocked reads)
        self.reg = False            # assigned in a clocked block
        self.blocks = []            # (domain, line, IAlways) of the clocked blocks that assign it
        self.is_array = bool(decl.dims) and decl.kind in vf.REG_KINDS
        self.gray = None
        self.is_port_in = False
        self.assigns = []           # Stmt list assigning this node (clocked)

    def name(self):
        nm = ".".join(self.decl.scope + (self.decl.name,))
        return (self.inst.path + "." if self.inst.path else "") + nm

    def local(self):
        return ".".join(self.decl.scope + (self.decl.name,))


class Edge(object):
    __slots__ = ("dst", "srcs", "plain", "line", "kind", "rhs")

    def __init__(self, dst, srcs, plain, line, kind="comb", rhs=None):
        self.dst, self.srcs, self.plain, self.line, self.kind, self.rhs = dst, srcs, plain, line, kind, rhs


class Stmt(object):
    """one assignment of a clocked always block"""

    def __init__(self):
        self.inst = self.scope = self.blk = self.dom = None
        self.lhs = []            # nodes written
        self.rhs = None
        self.rhs_nodes = []
        self.arrays = []         # (array node, idx exprs) read
        self.warrays = []        # array nodes written
        self.guards = []         # [(kind, expr, labels)]
        self.guard_nodes = []
        self.sel_nodes = []      # nodes read by lvalue selects
        self.line = 0
        self.plain = False


class Row(object):
    def __init__(self, unit, inst, frm, to, signal, mech, verdict, note="", rule="", where=""):
        self.unit, self.inst, self.frm, self.to, self.signal = unit, inst, frm, to, signal
        self.mech, self.verdict, self.note, self.rule, self.where = mech, verdict, note, rule, where


def is_plain(e):
    """wiring only: identifier / constant-select / concatenation of those (no operators)"""
    k = e[0]
    if k in ("id", "n"):
        return True
    if k in ("ix", "rg", "ip"):
        return is_plain(e[1]) and all(x[0] == "n" or (x[0] == "id" and False) or _const_sel(x) for x in
                                      ([e[2]] if k == "ix" else [e[2], e[3]] if k == "rg" else [e[2], e[4]]))
    if k == "cat":
        return all(is_plain(x) for x in e[1])
    if k == "rep":
        return all(is_plain(x) for x in e[2])
    return False


def _const_sel(e):
    """a select index made of numbers and parameter-looking arithmetic (no register can be inside: checked later by name)"""
    k = e[0]
    if k == "n":
        return True
    if k == "id":
        return True            # parameter / localparam / genvar names are not nodes; a register index would show up as a node read
    if k in ("b", "u", "t", "call"):
        return all(_const_sel(c) for c in vf.ast_children(e))
    return False


def is_gray_expr(e, mod, depth=0):
    """x ^ (x >> 1), or a call of a function whose body is that"""
    if e[0] == "b" and e[1] == "^":
        a, b = e[2], e[3]
        for x, y in ((a, b), (b, a)):
            if y[0] == "b" and y[1] in (">>", ">>>") and y[3][0] == "n" and y[3][2] == 1 and vf.ast_text(y[2]) == vf.ast_text(x):
                return True
    if e[0] == "call" and depth < 2 and e[1] in mod.funcs and len(e[2]) == 1:
        f = mod.funcs[e[1]]
        stmts = list(f.body)
        while len(stmts) == 1 and isinstance(stmts[0], vf.SBlock):
            stmts = list(stmts[0].stmts)
        if len(stmts) == 1 and isinstance(stmts[0], vf.SAssign) and stmts[0].lhs == ("id", f.name) and f.ports:
            body = stmts[0].rhs
            pn = f.ports[0]
            if body[0] == "b" and body[1] == "^":
                for x, y in ((body[2], body[3]), (body[3], body[2])):
                    if x == ("id", pn) and y[0] == "b" and y[1] in (">>", ">>>") and y[2] == ("id", pn) and y[3][0] == "n" and y[3][2] == 1:
                        return True
    return False


class Design(object):
    def __init__(self, lib, root, cfg, unit):
        self.lib, self.root, self.cfg, self.unit = lib, root, cfg, unit
        self.nodes = {}
        self.stmts = []
        self.edges = []
        self.prims = []                     # (inst, scope, IInst, child Inst, spec)
        self.rows = []
        self.blocks = []                    # (inst, IAlways, root, domain)
        self.issues = []
        self.arr_reads = []                 # (inst, array node, index nodes, Stmt|None, line)
        self.prim_specs = dict(DEFAULT_PRIMS)
        self.prim_specs.update(cfg.get("primitives") or {})
        self.port_rules = [list(x) for x in (cfg.get("ports") or [])]
        self.clock_map = dict(cfg.get("clocks") or {})
        self.checked_neural_reset = None
        self.registered = cfg.get("registered") or []
        self.bundles = cfg.get("bundles") or []
        self.levels = cfg.get("levels") or []
        self.waivers = cfg.get("waivers") or []
        self.judge_globs = cfg.get("judge")
        self.blackboxes = set()
        self.assign_alias = {}              # (id(inst), decl key) -> [(rhs, scope)]
        self.prim_info = []
        self.chain_dirs = collections.defaultdict(set)
        self.edge_reads = set()

    # ---------------------------------------------------------------- hierarchy walk (primitives are black boxes)
    def walk(self, inst):
        yield inst
        for c in inst.children:
            if c.mod is None or c.mod.name in self.prim_specs:
                continue
            for x in self.walk(c):
                yield x

    # ---------------------------------------------------------------- nodes and reads
    def node_of(self, inst, scope, name):
        d = inst.mod.lookup(scope, name)
        if d is None or d.kind == "genvar":
            return None
        key = (id(inst), d.scope, d.name)
        n = self.nodes.get(key)
        if n is None:
            n = Node(inst, d)
            self.nodes[key] = n
        return n

    def collect_reads(self, inst, scope, e, nodes, arrays):
        k = e[0]
        if k == "id":
            n = self.node_of(inst, scope, e[1])
            if n is not None:
                if n.is_array:
                    arrays.append((n, []))
                else:
                    nodes.append(n)
            return
        if k == "ix":
            idxs, node = [], e
            while node[0] == "ix":
                idxs.append(node[2])
                node = node[1]
            idxs.reverse()
            if node[0] == "id":
                n = self.node_of(inst, scope, node[1])
                if n is not None and n.is_array:
                    arrays.append((n, idxs))
                    for x in idxs:
                        self.collect_reads(inst, scope, x, nodes, arrays)
                    return
            self.collect_reads(inst, scope, node, nodes, arrays)
            for x in idxs:
                self.collect_reads(inst, scope, x, nodes, arrays)
            return
        for c in vf.ast_children(e):
            self.collect_reads(inst, scope, c, nodes, arrays)

    def lhs_nodes(self, inst, scope, lhs):
        out, arr = [], []
        for b in vf.lhs_bases(lhs):
            n = self.node_of(inst, scope, b)
            if n is not None:
                (arr if n.is_array else out).append(n)
        return out, arr

    def node_width(self, n):
        gs = n.decl.scope
        env = n.inst.env
        for k in range(len(gs), -1, -1):
            if gs[:k] in n.inst.scope_env:
                env = n.inst.scope_env[gs[:k]]
                break
        return vf.decl_width(n.decl, env)

    # ---------------------------------------------------------------- clock resolution
    def conn_expr(self, inst, port):
        it = inst.item
        if it is None:
            return None
        cm = inst.mod
        for j, (nm, ex) in enumerate(it.conns):
            if nm == port:
                return ex
            if nm is None and j < len(cm.ports) and cm.ports[j] == port:
                return ex
        return None

    def clock_root(self, inst, scope, e, depth=0):
        """-> ('top', net) | ('gen', text) | ('open', text) | ('unknown', text)"""
        if depth > 40:
            return ("gen", "deep:" + vf.ast_text(e))
        base, sel = e, ""
        while base[0] in ("ix", "rg", "ip"):
            sel = vf.ast_text(base)[len(vf.ast_text(base[1])):] + sel
            base = base[1]
        if base[0] != "id":
            return ("gen", "expr:" + vf.ast_text(e))
        d = inst.mod.lookup(scope, base[1])
        if d is None:
            return ("unknown", base[1])
        if d.dir == "input" and not d.scope:
            if inst.parent is None:
                return ("top", d.name + sel)
            ex = self.conn_expr(inst, d.name)
            if ex is None:
                return ("open", (inst.path + "." if inst.path else "") + d.name)
            if sel == "[0]" and isinstance(ex, tuple) and ex[0] == "cat" and ex[1]:
                return self.clock_root(inst.parent, getattr(inst, "scope", ()), ex[1][-1], depth + 1)
            return self.clock_root(inst.parent, getattr(inst, "scope", ()), ex, depth + 1)
        al = self.assign_alias.get((id(inst), (d.scope, d.name)))
        if al and len(al) == 1 and al[0][0][0] in ("id", "ix", "rg", "ip"):
            return self.clock_root(inst, al[0][1], al[0][0], depth + 1)
        if inst.parent is None and d.dir is None and not al:
            return ("top", d.name + sel)
        return ("gen", (inst.path + "." if inst.path else "") + ".".join(d.scope + (d.name,)))

    def domain_label(self, root):
        kind, text = root
        if kind in ("top", "gen"):
            for g, dom in self.clock_map.items():
                if fnmatch.fnmatchcase(text, g) or fnmatch.fnmatchcase(re.sub(r"\[.*$", "", text), g):
                    return dom
            return text if kind == "top" else "gen:" + text
        return "UNRESOLVED:" + text

    def domain_of_clock_expr(self, inst, scope, ex):
        if ex is None:
            return "UNRESOLVED:open"
        return self.domain_label(self.clock_root(inst, scope, ex))

    # ---------------------------------------------------------------- scanning
    def build(self):
        for inst in self.walk(self.root):
            for it, scope, env in inst.leaves:
                if isinstance(it, vf.IAssign):
                    for b in vf.lhs_bases(it.lhs):
                        d = inst.mod.lookup(scope, b)
                        if d is not None:
                            self.assign_alias.setdefault((id(inst), (d.scope, d.name)), []).append((it.rhs, scope))
        if self.cfg.get("p10_d1_neural_clock"):
            from p10_clock_cdc import configure
            try:
                evidence = configure(self, self.cfg["__src__"])
            except (OSError, ValueError) as err:
                self.issues.append(("CDC-8", self.root, 1, "D1 neural clock/reset: " + str(err)))
            else:
                self.emit(self.root, "-", "neural_clk", "u_clk_rst", "D1 clock/reset", "PASS", evidence, "")

        for inst in self.walk(self.root):
            for it, scope, env in inst.leaves:
                if isinstance(it, vf.IAssign):
                    self.add_assign(inst, scope, it)
                elif isinstance(it, vf.IAlways):
                    self.add_always(inst, scope, it)
                elif isinstance(it, vf.IInst):
                    ch = next((c for c in inst.children if c.item is it), None)
                    self.add_inst(inst, scope, it, ch)
        for d in self.root.mod.all_decl_list:
            if d.dir == "input" and not d.scope:
                n = self.node_of(self.root, (), d.name)
                if n is not None:
                    n.is_port_in = True

    def add_assign(self, inst, scope, it):
        lhs, _a = self.lhs_nodes(inst, scope, it.lhs)
        nodes, arrays = [], []
        self.collect_reads(inst, scope, it.rhs, nodes, arrays)
        for sx in vf.lhs_selects(it.lhs):
            self.collect_reads(inst, scope, sx, nodes, arrays)
        srcs = list(nodes)
        for a, idxs in arrays:
            ins = []
            for x in idxs:
                self.collect_reads(inst, scope, x, ins, [])
            srcs.extend(ins)
            self.arr_reads.append((inst, a, ins, None, it.line))
        plain = vf_plain(it.rhs) and not arrays
        for n in lhs:
            self.edges.append(Edge(n, srcs, plain, it.line, "comb", it.rhs))

    def find_clock(self, it):
        edges = it.edges()
        if len(edges) == 1:
            return edges[0][1], []
        first = it.body
        while isinstance(first, vf.SBlock) and first.stmts:
            first = first.stmts[0]
        tested = set(vf.ast_ids(first.cond)) if isinstance(first, vf.SIf) else set()
        resets = [ex for _e, ex in edges if vf.ast_ids(ex) and vf.ast_ids(ex)[0] in tested]
        clocks = [ex for _e, ex in edges if ex not in resets]
        if len(clocks) == 1:
            return clocks[0], resets
        return edges[0][1], [ex for _e, ex in edges[1:]]

    def add_always(self, inst, scope, it):
        if it.clocked():
            clk_e, rst_es = self.find_clock(it)
            root = self.clock_root(inst, scope, clk_e)
            dom = self.domain_label(root)
            self.blocks.append((inst, it, root, dom))
            if root[0] in ("open", "unknown"):
                self.issues.append(("CDC-8", inst, it.line, "clock %s of the always block cannot be traced to a top port (%s)"
                                    % (vf.ast_text(clk_e), root[1])))
            rnodes = []
            for ex in rst_es:
                self.collect_reads(inst, scope, ex, rnodes, [])
            if rnodes:
                st = Stmt()
                st.inst, st.scope, st.blk, st.dom, st.line = inst, scope, it, dom, it.line
                st.guard_nodes = rnodes
                st.guards = [("async", ex, None) for ex in rst_es]
                self.stmts.append(st)
                for n in rnodes:
                    n.readers.append(st)

            def fn(s, sc, guards):
                st = Stmt()
                st.inst, st.scope, st.blk, st.dom, st.line = inst, sc, it, dom, s.line
                st.lhs, st.warrays = self.lhs_nodes(inst, sc, s.lhs)
                st.rhs = s.rhs
                nodes, arrays = [], []
                self.collect_reads(inst, sc, s.rhs, nodes, arrays)
                st.rhs_nodes, st.arrays = nodes, arrays
                st.guards = list(guards)
                gn = []
                for kind, ex, labels in guards:
                    self.collect_reads(inst, sc, ex, gn, [])
                    for lb in (labels or []):
                        self.collect_reads(inst, sc, lb, gn, [])
                st.guard_nodes = gn
                sn = []
                for sx in vf.lhs_selects(s.lhs):
                    self.collect_reads(inst, sc, sx, sn, [])
                st.sel_nodes = sn
                st.plain = vf_plain(s.rhs) and not arrays
                self.stmts.append(st)
                for n in st.lhs + st.warrays:
                    n.reg = True
                    n.blocks.append((dom, s.line, it))
                    n.assigns.append(st)
                    n.dom.add(dom)
                for n in nodes + gn + sn:
                    n.readers.append(st)
                for a, idxs in arrays:
                    ins = []
                    for x in idxs:
                        self.collect_reads(inst, sc, x, ins, [])
                    self.arr_reads.append((inst, a, ins, st, s.line))
                    for n in ins:
                        n.readers.append(st)

            self.walk_assigns(it.body, scope, [], fn)
        elif any(e == "star" for e, _ in it.events) or (it.events and all(e == "lvl" for e, _ in it.events)):
            reads, arrays, assigned = [], [], []

            def fa(s, sc, guards):
                lhs, _a = self.lhs_nodes(inst, sc, s.lhs)
                assigned.extend(lhs)
                self.collect_reads(inst, sc, s.rhs, reads, arrays)
                for sx in vf.lhs_selects(s.lhs):
                    self.collect_reads(inst, sc, sx, reads, arrays)
                for kind, ex, labels in guards:
                    self.collect_reads(inst, sc, ex, reads, arrays)
                    for lb in (labels or []):
                        self.collect_reads(inst, sc, lb, reads, arrays)

            self.walk_assigns(it.body, scope, [], fa)
            srcs = list(reads)
            for a, idxs in arrays:
                ins = []
                for x in idxs:
                    self.collect_reads(inst, scope, x, ins, [])
                srcs.extend(ins)
                self.arr_reads.append((inst, a, ins, None, it.line))
            for n in set(assigned):
                self.edges.append(Edge(n, srcs, False, it.line))

    def walk_assigns(self, s, scope, guards, fn):
        if s is None:
            return
        if isinstance(s, vf.SBlock):
            for x in s.stmts:
                self.walk_assigns(x, s.scope, guards, fn)
        elif isinstance(s, vf.SAssign):
            fn(s, scope, guards)
        elif isinstance(s, vf.SIf):
            self.walk_assigns(s.t, scope, guards + [("then", s.cond, None)], fn)
            self.walk_assigns(s.e, scope, guards + [("else", s.cond, None)], fn)
        elif isinstance(s, vf.SCase):
            for labels, st in s.arms:
                self.walk_assigns(st, scope, guards + [("case", s.expr, labels)], fn)
        elif isinstance(s, vf.SFor):
            fn(s.init, scope, guards)
            fn(s.step, scope, guards)
            self.walk_assigns(s.body, scope, guards + [("then", s.cond, None)], fn)
        elif isinstance(s, vf.SLoop):
            self.walk_assigns(s.body, scope, guards + ([("then", s.cond, None)] if s.cond is not None else []), fn)
        elif isinstance(s, vf.SEvent):
            self.walk_assigns(s.stmt, scope, guards, fn)

    def add_inst(self, inst, scope, it, ch):
        spec = self.prim_specs.get(it.mtype)
        if spec is not None:
            self.prims.append((inst, scope, it, ch, spec))
            return
        if ch is None or ch.mod is None:
            self.blackboxes.add(it.mtype)
            return
        cm = ch.mod
        for j, (nm, ex) in enumerate(it.conns):
            if nm == "*":
                self.issues.append(("CDC-8", inst, it.line, "implicit .* port connection of %s is not supported" % it.iname))
                continue
            port = nm if nm is not None else (cm.ports[j] if j < len(cm.ports) else None)
            if port is None or ex is None:
                continue
            d = cm.lookup((), port)
            if d is None:
                continue
            pn = self.node_of(ch, (), port)
            nodes, arrays = [], []
            self.collect_reads(inst, scope, ex, nodes, arrays)
            if d.dir in ("input", "inout"):
                self.edges.append(Edge(pn, nodes, vf_plain(ex), it.line, "port", ex))
            if d.dir in ("output", "inout"):
                lhs, _a = self.lhs_nodes(inst, scope, ex)
                for n in lhs:
                    self.edges.append(Edge(n, [pn], True, it.line, "port", ("id", "_port")))

    # ---------------------------------------------------------------- propagation
    def port_domain(self, name):
        for g, dom in self.port_rules:
            if fnmatch.fnmatchcase(name, g):
                return dom
        return "UNSPEC"

    def prim_conn(self, it, ch, port):
        pm = ch.mod if ch is not None else None
        for j, (nm, ex) in enumerate(it.conns):
            if nm == port:
                return ex
            if nm is None and pm is not None and j < len(pm.ports) and pm.ports[j] == port:
                return ex
        return None

    def finish(self):
        clock_ports = set()
        for inst, it, root, dom in self.blocks:
            if root[0] == "top":
                clock_ports.add(re.sub(r"\[.*$", "", root[1]))
        for n in list(self.nodes.values()):
            if n.is_port_in and n.inst is self.root:
                n.dom.add("CLK" if n.decl.name in clock_ports else self.port_domain(n.decl.name))
        for inst, scope, it, ch, spec in self.prims:
            if spec["kind"] in ("sync", "rsync"):
                dst = self.domain_of_clock_expr(inst, scope, self.prim_conn(it, ch, spec["clk"]))
                src_dom = None
            else:
                dst = self.domain_of_clock_expr(inst, scope, self.prim_conn(it, ch, spec["dst_clk"]))
                src_dom = self.domain_of_clock_expr(inst, scope, self.prim_conn(it, ch, spec["src_clk"]))
            self.prim_info.append((inst, scope, it, ch, spec, dst, src_dom))
            for o in spec.get("out", []):
                ex = self.prim_conn(it, ch, o)
                if ex is None:
                    continue
                lhs, _a = self.lhs_nodes(inst, scope, ex)
                for n in lhs:
                    n.dom.add(dst)
                    n.reg = True
                    n.blocks.append((dst, it.line, None))
                    n.roots = {n}
        for e in self.edges:
            e.dst.drivers.append(e)
            for s in e.srcs:
                self.edge_reads.add(s.key)
        changed, guard = True, 0
        while changed and guard < 300:
            changed, guard = False, guard + 1
            for e in self.edges:
                if e.dst.reg:
                    continue
                add = set()
                for s in e.srcs:
                    add |= s.dom
                if not add <= e.dst.dom:
                    e.dst.dom |= add
                    changed = True
        for n in self.nodes.values():
            if n.reg:
                n.roots = {n}
        changed, guard = True, 0
        while changed and guard < 300:
            changed, guard = False, guard + 1
            for e in self.edges:
                if e.dst.reg:
                    continue
                add = set()
                for s in e.srcs:
                    add |= s.roots
                if not add <= e.dst.roots:
                    e.dst.roots |= add
                    changed = True
        self.compute_flop()
        self.compute_gray()

    def compute_flop(self):
        for n in self.nodes.values():
            if n.reg and not n.drivers:
                n.flop = True
        for n in self.nodes.values():
            if n.is_port_in and n.inst is self.root and n.flop is None:
                if any(fnmatch.fnmatchcase(n.decl.name, g) for g in self.registered):
                    n.flop = True
        changed, guard = True, 0
        while changed and guard < 200:
            changed, guard = False, guard + 1
            for n in self.nodes.values():
                if n.flop is not None or n.reg or not n.drivers:
                    continue
                ok, undecided = True, False
                for e in n.drivers:
                    if not e.plain:
                        ok = False
                        break
                    for s in e.srcs:
                        if s.flop is False:
                            ok = False
                        elif s.flop is None:
                            undecided = True
                if not ok:
                    n.flop, changed = False, True
                elif not undecided:
                    n.flop, changed = True, True
        for n in self.nodes.values():
            if n.flop is None:
                n.flop = False

    def compute_gray(self):
        def gray_rhs(st):
            if st.rhs is None:
                return False
            if not st.rhs_nodes and not st.arrays:          # a constant (reset value, replication of a literal)
                return True
            return is_gray_expr(st.rhs, st.inst.mod)

        for n in self.nodes.values():
            if not n.reg or not n.assigns:
                n.gray = False
                continue
            ok = True
            for st in n.assigns:
                if gray_rhs(st):
                    continue
                if st.rhs is not None and st.rhs[0] == "id":
                    src = self.node_of(st.inst, st.scope, st.rhs[1])
                    if src is not None and src is not n:
                        if src.reg and src.assigns and all(gray_rhs(s2) for s2 in src.assigns):
                            continue
                        al = self.assign_alias.get((id(src.inst), (src.decl.scope, src.decl.name)))
                        if al and len(al) == 1 and is_gray_expr(al[0][0], src.inst.mod):
                            continue
                ok = False
                break
            n.gray = ok

    # ---------------------------------------------------------------- verdict plumbing
    def emit(self, inst, frm, to, signal, mech, verdict, note="", rule="", node=None, where=""):
        if verdict in ("FAIL", "WARN"):
            judged = self.judge_globs is None or any(fnmatch.fnmatchcase(inst.mod.name, g) for g in self.judge_globs)
            if not judged:
                verdict = "BASELINE"
            else:
                full = (inst.path + "." if inst.path else "") + signal
                cands = [full, signal]
                if node is not None:
                    for r in node.roots:
                        cands += [r.name(), r.local()]
                for w in self.waivers:
                    if any(fnmatch.fnmatchcase(c, w.get("match", "*")) for c in cands):
                        if not w.get("rule") or w.get("rule") in (rule or "").split(","):
                            verdict = "WAIVED"
                            note = (note + " " if note else "") + "[waiver: %s]" % w.get("reason", "")
        roots = ""
        if node is not None and node.roots:
            rs = sorted(r.name() for r in node.roots)
            roots = ",".join(rs[:3]) + ("..." if len(rs) > 3 else "")
        self.rows.append(Row(self.unit, inst.path or "<top>", frm, to, signal + (" <- " + roots if roots and roots != signal else ""),
                             mech, verdict, note, rule, where))

    def foreign(self, n, y):
        return sorted(d for d in n.dom if d not in (y, "CLK", "CONST"))

    def where_of(self, inst, line):
        return "%s:%d" % (os.path.basename(inst.mod.path), line)

    def attr_missing(self, decl):
        a = decl.all_attrs()
        miss = []
        for name, vals in SYNC_ATTRS:
            v = a.get(name)
            if v is None:
                alt = [k for k in a if k.lower() == name.lower()]
                miss.append(name + ("(spelled %s)" % alt[0] if alt else ""))
            elif v.strip().lower() not in vals:
                miss.append("%s=%s" % (name, v))
        return miss

    def bundle_for(self, n):
        for r in (list(n.roots) or []) + [n]:
            for b in self.bundles:
                if r.inst.mod.name == b.get("module") and r.decl.name in b.get("signals", []):
                    return b
        return None

    def guarded_by(self, st, q, require_high=False):
        # A four-phase bundle uses an asserted level. A toggle snapshot
        # instead qualifies on request != acknowledged toggle (either level).
        if not require_high:
            for kind, ex, labels in st.guards:
                ids = [i.split(".")[-1] for i in vf.ast_ids(ex)]
                if kind in ("then", "case") and q in ids:
                    return True
                if kind == "else" and ex[0] == "u" and ex[1] in ("!", "~") and ex[2][0] == "id" and ex[2][1].split(".")[-1] == q:
                    return True
            return False

        def needs_high(ex):
            if ex[0] == "id":
                return ex[1].split(".")[-1] == q
            if ex[0] == "b" and ex[1] in ("&&", "&"):
                return needs_high(ex[2]) or needs_high(ex[3])
            if ex[0] == "b" and ex[1] in ("||", "|"):
                return needs_high(ex[2]) and needs_high(ex[3])
            return False

        for kind, ex, labels in st.guards:
            if kind == "then" and needs_high(ex):
                return True
            if kind == "else" and ex[0] == "u" and ex[1] in ("!", "~") and needs_high(ex[2]):
                return True
            if (kind == "case" and ex[0] == "id" and ex[1].split(".")[-1] == q and labels
                    and all(label[0] == "n" and label[2] == 1 for label in labels)):
                return True
        return False

    # ---------------------------------------------------------------- judging
    def judge(self):
        self.judge_prims()
        self.judge_stmt_crossings()
        self.judge_arrays()
        self.judge_multi_domain()
        for rule, inst, line, text in self.issues:
            self.emit(inst, "-", "-", "<clock>", "clock domain", "FAIL", text, rule, where=self.where_of(inst, line))

    def judge_prims(self):
        for inst, scope, it, ch, spec, dst, src_dom in self.prim_info:
            kind = spec["kind"]
            where = self.where_of(inst, it.line)
            full = (inst.path + "." if inst.path else "") + it.iname
            if dst.startswith("UNRESOLVED") or (src_dom or "").startswith("UNRESOLVED"):
                self.emit(inst, "?", dst, it.iname, kind + ":" + it.mtype, "FAIL", "clock of the primitive cannot be traced",
                          "CDC-8", where=where)
                continue
            if kind in ("sync", "rsync"):
                ex = self.prim_conn(it, ch, spec["in"][0])
                if ex is None:
                    continue
                nodes, arrays = [], []
                self.collect_reads(inst, scope, ex, nodes, arrays)
                foreign = {}
                for n in nodes:
                    for x in self.foreign(n, dst):
                        foreign.setdefault(x, []).append(n)
                if not foreign:
                    self.emit(inst, dst, dst, full, "%s:%s (same domain)" % (kind, it.mtype), "INFO",
                              "input already in the destination domain: no crossing", "", where=where)
                    continue
                for x, ns in sorted(foreign.items()):
                    probs = []                       # (rule, text)
                    sig = ",".join(sorted(set(n.local() for n in ns)))
                    if kind == "sync":
                        if not vf_plain(ex):
                            probs.append(("CDC-1", "logic in front of the first synchroniser flop: %s" % vf.ast_text(ex)))
                        elif not all(n.flop for n in ns):
                            probs.append(("CDC-1", "source %s is not a flop output" % ",".join(n.local() for n in ns if not n.flop)))
                        w = None
                        d = ch.mod.lookup((), spec["in"][0]) if ch is not None and ch.mod is not None else None
                        if d is not None:
                            w = vf.decl_width(d, ch.env)
                        elif len(ns) == 1:
                            w = self.node_width(ns[0])
                        if (w is None or w > 1) and not any(fnmatch.fnmatchcase(full, g) for g in self.levels):
                            if not all(r.gray for n in ns for r in (n.roots or {n})):
                                probs.append(("CDC-4", "multi-bit input (W=%s) of a level synchroniser that is neither Gray nor declared as independent levels" % w))
                    else:
                        if not reset_tree(ex):
                            probs.append(("CDC-1", "reset input is not an AND/OR/NOT tree of reset nets: %s" % vf.ast_text(ex)))
                        bad = [n.local() for n in ns if not self.reset_ok(n)]
                        if bad:
                            probs.append(("CDC-1", "reset source %s is derived by logic other than AND/OR/NOT of flop outputs / reset ports" % ",".join(bad)))
                    mech = "%s:%s" % (kind, it.mtype)
                    if probs:
                        self.emit(inst, x, dst, sig, mech, "FAIL", "; ".join(t for _r, t in probs),
                                  ",".join(sorted(set(r for r, _t in probs))), node=ns[0], where=where)
                    else:
                        gray = (kind == "sync" and any(n.reg and n.assigns for n in ns) and all(self.node_width(n) not in (None, 1) for n in ns)
                                and all(r.gray for n in ns for r in (n.roots or {n})))
                        self.emit(inst, x, dst, sig, mech, "PASS", ("project reset synchroniser (asynchronous assert, synchronous release); source is a reset net"
                                                                      if kind == "rsync" else
                                                                      "project primitive; source is a flop output" + ("; Gray source" if gray else "")),
                                  "", node=ns[0], where=where)
                    if kind == "sync" and not probs:
                        self.chain_dirs[id(inst)].add((x, dst))
            else:   # snapshot
                ex = self.prim_conn(it, ch, spec["in"][0])
                nodes, arrays = [], []
                if ex is not None:
                    self.collect_reads(inst, scope, ex, nodes, arrays)
                bad = []
                for n in nodes:
                    for x in self.foreign(n, src_dom):
                        bad.append((x, n))
                for x, n in bad:
                    self.emit(inst, x, src_dom, n.local(), "snap:%s source" % it.mtype, "FAIL",
                              "snapshot source is not in the src_clk domain", "CDC-4", node=n, where=where)
                if src_dom == dst:
                    self.emit(inst, src_dom, dst, full, "snap:%s (same domain)" % it.mtype, "INFO", "src_clk and dst_clk are the same domain", "", where=where)
                else:
                    self.emit(inst, src_dom, dst, full, "snap:%s" % it.mtype, "PASS",
                              "snapshot bundle (toggle handshake inside the primitive)", "", where=where)

    def reset_ok(self, n, depth=0):
        """a reset source: a flop output, a top input, or a wire that is an AND/OR/NOT tree of such sources"""
        if n.flop or n.is_port_in or n.reg:
            return True
        if depth > 8 or not n.drivers:
            return False
        for e in n.drivers:
            if e.rhs is None or not reset_tree(e.rhs):
                return False
            if not all(self.reset_ok(x, depth + 1) for x in e.srcs):
                return False
        return True

    def judge_stmt_crossings(self):
        groups = collections.OrderedDict()
        for st in self.stmts:
            y = st.dom
            is_async = bool(st.guards) and st.guards[0][0] == "async"
            for role, nodes in (("data", st.rhs_nodes), ("ctrl", st.guard_nodes + st.sel_nodes)):
                for n in nodes:
                    if n.is_array:
                        continue
                    for x in self.foreign(n, y):
                        g = groups.setdefault((n.key, x, y), {"node": n, "X": x, "Y": y, "uses": []})
                        g["uses"].append((st, "areset" if is_async else role))
        for g in groups.values():
            self.classify(g)

    def classify(self, g):
        n, x, y, uses = g["node"], g["X"], g["Y"], g["uses"]
        inst = n.inst
        sig = n.local()
        roles = set(r for _s, r in uses)
        where = self.where_of(inst, uses[0][0].line)
        prim_mod = inst.mod.name in self.prim_specs
        spec_self = self.prim_specs.get(inst.mod.name)
        if "areset" in roles and spec_self is not None and spec_self["kind"] == "rsync" and n.decl.name in spec_self.get("in", []):
            self.emit(inst, x, y, sig, "rsync primitive internals", "PASS",
                      "asynchronous assertion, synchronous release: this is the reset-synchroniser primitive itself", "", node=n, where=where)
            return
        if ("areset" in roles and self.checked_neural_reset and
                n.inst is self.checked_neural_reset[0] and n.decl.name == "neu_rst_async_n" and
                all(st.blk is self.checked_neural_reset[1] for st, role in uses)):
            self.emit(inst, x, y, sig, "verified 2-FF async-assert/sync-release", "PASS",
                      "raw reset only reaches the checked neural reset-release chain", "", node=n, where=where)
            return
        if "areset" in roles:
            self.emit(inst, x, y, sig, "async reset pin", "FAIL",
                      "asynchronous reset driven from domain %s without a reset synchroniser (snn_reset_sync)" % x, "CDC-6", node=n, where=where)
            return
        bd = self.bundle_for(n)
        if bd is not None:
            q = bd.get("qualifier")
            bad = []
            for st, role in uses:
                if role != "data":
                    bad.append("control use at line %d" % st.line)
                elif q and not self.guarded_by(st, q, bd.get("require_high", False)):
                    bad.append("line %d is not under %s" % (st.line, q))
            if bad:
                self.emit(inst, x, y, sig, "bundle[%s]" % (q or "declared"), "FAIL",
                          "declared bundle read without its qualifier: " + "; ".join(bad[:3]), "CDC-4", node=n, where=where)
            else:
                self.emit(inst, x, y, sig, "bundle[%s]" % (q or "declared"), "PASS", "protocol-stable bundle: " + bd.get("note", ""),
                          "", node=n, where=where)
            return
        w = self.node_width(n)
        is_gray = all(r.gray for r in (n.roots or {n})) and bool(n.roots or n.reg)
        bus_bad = (w is None or w > 1) and not is_gray
        chain = self.chain_check(n, y, uses)
        probs, warns = [], []          # (rule, text)
        if chain is None:
            lbs = self.logic_before_sync(uses, y)
            if lbs:
                probs.append(("CDC-1", "logic between the source flop and the first synchroniser flop (line %s)" % ",".join(str(l) for l in lbs[:3])))
                if bus_bad:
                    probs.append(("CDC-4", "multi-bit (W=%s) crossing that is not a Gray counter flop, snapshot or declared bundle" % w))
                self.emit(inst, x, y, sig, "logic before synchroniser", "FAIL", "; ".join(t for _r, t in probs),
                          ",".join(sorted(set(r for r, _t in probs))), node=n, where=where)
                return
            ctrl = "ctrl" in roles
            rule = "CDC-6" if (ctrl and RESET_RE.search(sig)) else "CDC-5"
            what = "a reset condition" if rule == "CDC-6" else ("logic / a condition" if ctrl or not all(st.plain for st, _r in uses) else "logic")
            hint = " (the input port domain is not declared: add a 'ports' rule to the config)" if x == "UNSPEC" else ""
            self.emit(inst, x, y, sig, "direct use", "FAIL", "domain %s signal used in %s of domain %s without a synchroniser (line %s)%s" % (
                x, what, y, ",".join(str(st.line) for st, _r in uses[:3]), hint), rule, node=n, where=where)
            return
        if chain.get("error"):
            probs.append(("CDC-3", chain["error"]))
        if not n.flop:
            probs.append(("CDC-1", "source %s is not a flop output: logic between it and the first synchroniser flop" % sig))
        if bus_bad:
            probs.append(("CDC-4", "multi-bit (W=%s) crossing that is not a Gray counter flop, snapshot or declared bundle" % w))
        miss = {}
        for c in chain.get("nodes", [])[:2]:
            m = self.attr_missing(c.decl)
            if m:
                miss[c.local()] = m
        if miss:
            txt = "synchroniser flop attributes: " + "; ".join("%s lacks %s" % (k, ",".join(v)) for k, v in sorted(miss.items()))
            if prim_mod:
                warns.append(("CDC-2", txt + " (primitive accepted by name)"))
            else:
                probs.append(("CDC-2", txt))
        gray_bus = (w is None or w > 1) and is_gray
        mech = "%s inline%s%s" % (("%dFF" % chain["stages"]) if chain["stages"] else "FF", ", Gray" if gray_bus else "",
                                  " (ASYNC_REG/syn_preserve/syn_keep ok)" if not miss else " (attributes MISSING)")
        if chain.get("stages", 0) >= 2 and not bus_bad and n.flop:
            self.chain_dirs[id(inst)].add((x, y))
        if probs:
            self.emit(inst, x, y, sig, mech, "FAIL", "; ".join(t for _r, t in probs + warns), ",".join(sorted(set(r for r, _t in probs))),
                      node=n, where=where)
        elif warns:
            self.emit(inst, x, y, sig, mech, "WARN", "; ".join(t for _r, t in warns), "CDC-2", node=n, where=where)
        else:
            self.emit(inst, x, y, sig, mech, "PASS", "%d stages in %s; source is a flop output" % (chain["stages"], y), "", node=n, where=where)

    def logic_before_sync(self, uses, y):
        """lines of data captures `c <= f(x)` whose register c is only read by plain second flops (a synchroniser with logic in front)"""
        lines = []
        for st, role in uses:
            if role != "data" or st.plain or not st.lhs:
                return []
            for c in st.lhs:
                rs = [s2 for s2 in c.readers if s2 is not st]
                if not rs or c.key in self.edge_reads or not all(self.pure_capture(s2, c, y) for s2 in rs):
                    return []
            lines.append(st.line)
        return lines

    def pure_capture(self, st, c, y):
        return (st.plain and st.dom == y and not (set(st.rhs_nodes) - {c} - set(st.lhs))
                and c not in st.guard_nodes and c not in st.sel_nodes)

    def chain_check(self, n, y, uses):
        caps = []
        for st, role in uses:
            if role != "data" or not st.plain or n in st.guard_nodes or n in st.sel_nodes:
                return None
            if set(st.rhs_nodes) - {n} - set(st.lhs):
                return None
            caps.append(st)
        stage1 = []
        for st in caps:
            for c in st.lhs:
                if c not in stage1:
                    stage1.append(c)
        if not stage1:
            return None
        res = {"nodes": [], "stages": 0}
        errs = []
        for c in stage1:
            selfshift = any(c in st.rhs_nodes for st in caps if c in st.lhs)
            res["nodes"].append(c)
            if selfshift:
                w = self.node_width(c)
                if w is None or w < 2:
                    errs.append("shift-register synchroniser %s is %s bit wide" % (c.local(), w))
                res["stages"] = max(res["stages"], w or 1)
                continue
            readers = [st for st in c.readers if st not in caps]
            if not readers:
                errs.append("first-stage flop %s has no second stage (single-flop capture)" % c.local())
                res["stages"] = max(res["stages"], 1)
                continue
            if c.key in self.edge_reads:
                errs.append("first-stage flop %s also feeds combinational logic" % c.local())
            if not all(self.pure_capture(st, c, y) for st in readers):
                errs.append("first-stage flop %s is read by logic other than a plain second flop" % c.local())
                res["stages"] = max(res["stages"], 1)
                continue
            stages, cur = 2, readers[0].lhs[0] if readers[0].lhs else None
            if cur is not None:
                res["nodes"].append(cur)
            for _ in range(3):
                rs = [st for st in (cur.readers if cur is not None else []) if st not in readers]
                if cur is not None and rs and cur.key not in self.edge_reads and all(self.pure_capture(st, cur, y) for st in rs) and rs[0].lhs:
                    cur = rs[0].lhs[0]
                    stages += 1
                else:
                    break
            res["stages"] = max(res["stages"], stages)
        if errs:
            res["error"] = "; ".join(errs)
        return res

    def judge_arrays(self):
        done = set()
        for inst, a, ins, st, line in self.arr_reads:
            wd = set(d for d in a.dom if d not in ("CLK", "CONST"))
            if st is not None:
                rd = {st.dom}
            else:
                rd = set(d for n in ins for d in n.dom if d not in ("CLK", "CONST"))
            for y in sorted(rd):
                for x in sorted(wd - {y}):
                    key = (a.key, x, y)
                    if key in done:
                        continue
                    done.add(key)
                    both, where_ptr = False, None
                    cur = a.inst
                    while cur is not None and not both:                 # the RAM may be a leaf module under the FIFO control
                        dirs = self.chain_dirs.get(id(cur), set())
                        both = (x, y) in dirs and (y, x) in dirs
                        where_ptr = cur
                        cur = cur.parent
                    if both:
                        self.emit(a.inst, x, y, a.local(), "array (async-FIFO store)", "PASS",
                                  "data store written in %s, read in %s; Gray 2-FF pointers cross both ways in %s" % (
                                      x, y, ("this module" if where_ptr is a.inst else "the enclosing instance " + (where_ptr.path or "<top>"))), "",
                                  where=self.where_of(a.inst, line))
                    else:
                        self.emit(a.inst, x, y, a.local(), "array (no pointer handshake)", "FAIL",
                                  "array written in %s and read in %s without Gray 2-FF pointer crossings in both directions in the same module" % (x, y),
                                  "CDC-7", where=self.where_of(a.inst, line))

    def judge_multi_domain(self):
        for n in self.nodes.values():
            doms = sorted(set(d for d, _l, _b in n.blocks))
            if len(doms) > 1:
                self.emit(n.inst, "-", "-", n.local(), "multi-domain register", "FAIL",
                          "register assigned in always blocks of several clock domains: %s" % ",".join(doms), "CDC-8", node=n,
                          where=self.where_of(n.inst, n.blocks[0][1]))


def vf_plain(e):
    return is_plain(e)


def reset_tree(e):
    """AND / OR / NOT tree of identifiers (reset nets combine like that)"""
    k = e[0]
    if k in ("id", "n"):
        return True
    if k in ("ix", "rg", "ip"):
        return reset_tree(e[1])
    if k == "u":
        return e[1] in ("!", "~") and reset_tree(e[2])
    if k == "b":
        return e[1] in ("&", "&&", "|", "||") and reset_tree(e[2]) and reset_tree(e[3])
    if k == "cat":
        return all(reset_tree(x) for x in e[1])
    return False


# --------------------------------------------------------------------------------------------- unit runner / CLI
def run_unit(ucfg, src, defines, out, show_blocks=False, extra_lib=None):
    name, top = ucfg.get("name", ucfg["top"]), ucfg["top"]
    files = []
    for f in ucfg.get("files", []):
        fp = f if os.path.isabs(f) else os.path.join(src, f)
        files.extend(sorted(glob.glob(fp)) if any(ch in fp for ch in "*?[") else [fp])
    files += list(extra_lib or [])
    missing = [f for f in files if not os.path.isfile(f)]
    if missing and ucfg.get("skip_missing", True) and ucfg.get("__live__"):
        out.write("\nCDC unit %s: SKIPPED (file not present yet: %s)\n" % (name, ", ".join(os.path.relpath(m, src) for m in missing)))
        return "skip", []
    lib = vf.Lib()
    errs = []
    for f in files:
        try:
            lib.add(vf.parse_file(f, defines))
        except (vf.VSyntax, IOError) as e:
            errs.append(str(e))
    if errs:
        for e in errs:
            out.write("CDC unit %s: PARSE-ERROR %s\n" % (name, e))
        return None, errs
    try:
        root = vf.build_tree(lib, top, ucfg.get("params", {}))
    except vf.VSyntax as e:
        out.write("CDC unit %s: ELABORATION-ERROR %s\n" % (name, e))
        return None, [str(e)]
    d = Design(lib, root, dict(ucfg, __src__=src), name)
    d.build()
    d.finish()
    d.judge()
    return d, []


def print_unit(d, out, show_blocks):
    doms = collections.Counter(dom for _i, _b, _r, dom in d.blocks)
    out.write("\n=== unit %s: top=%s, %d instances, %d clocked always blocks, domains: %s%s\n" % (
        d.unit, d.root.mod.name, sum(1 for _ in d.walk(d.root)), len(d.blocks),
        ", ".join("%s(%d)" % kv for kv in sorted(doms.items())) or "-",
        ("; black boxes: " + ",".join(sorted(d.blackboxes))) if d.blackboxes else ""))
    if show_blocks:
        for inst, it, root, dom in d.blocks:
            out.write("    block %-34s line %-5d clock %-26s domain %s\n" % (inst.path or "<top>", it.line, root[1], dom))
    rows = [r for r in d.rows if r.verdict != "INFO"]
    infos = [r for r in d.rows if r.verdict == "INFO"]
    out.write("%-26s %-22s %-22s %-44s %-52s %-8s %s\n" % ("instance", "from", "to", "signal <- root flops", "mechanism", "verdict", "note [file:line]"))
    order = {"FAIL": 0, "WARN": 1, "WAIVED": 2, "BASELINE": 3, "PASS": 4}
    for r in sorted(rows, key=lambda r: (order.get(r.verdict, 9), r.inst, r.frm, r.to, r.signal)):
        out.write("%-26s %-22s %-22s %-44s %-52s %-8s %s [%s]\n" % (r.inst[:26], r.frm[:22], r.to[:22], r.signal[:44], r.mech[:52], r.verdict, r.note, r.where))
    for r in infos:
        out.write("%-26s %-22s %-22s %-44s %-52s %-8s %s [%s]\n" % (r.inst[:26], r.frm[:22], r.to[:22], r.signal[:44], r.mech[:52], r.verdict, r.note, r.where))
    if not rows and not infos:
        out.write("(no crossing found)\n")


def main(argv=None):
    ap = argparse.ArgumentParser(description="structural CDC lint of the P10 RTL (contract S2.6)")
    ap.add_argument("--src", default=None)
    ap.add_argument("--live", action="store_true", help="run the built-in LIVE_UNITS")
    ap.add_argument("--unit", nargs="*", default=None, help="names of LIVE_UNITS (default all)")
    ap.add_argument("--top", default=None, help="ad-hoc unit: top module")
    ap.add_argument("--files", nargs="*", default=[], help="ad-hoc unit: files")
    ap.add_argument("--filelist", nargs="*", default=[])
    ap.add_argument("--config", default=None, help="JSON: a unit dict, a list of unit dicts or {units:[...]} ")
    ap.add_argument("--clock", action="append", default=[], help="NETGLOB=DOMAIN (ad-hoc unit)")
    ap.add_argument("--port", action="append", default=[], help="PORTGLOB=DOMAIN (ad-hoc unit)")
    ap.add_argument("--judge", nargs="*", default=None, help="module globs whose crossings are judged")
    ap.add_argument("--json", default=None)
    ap.add_argument("--blocks", action="store_true", help="list every clocked always block with its domain")
    ap.add_argument("--dump-config", action="store_true")
    ap.add_argument("--limits", action="store_true")
    ap.add_argument("-D", dest="defines", action="append", default=[])
    a = ap.parse_args(argv)
    if a.limits:
        sys.stdout.write("LIMITS (stated" + __doc__.split("LIMITS (stated")[1])
        return 0
    if a.dump_config:
        json.dump({"units": LIVE_UNITS}, sys.stdout, indent=1)
        sys.stdout.write("\n")
        return 0
    src = os.path.realpath(a.src) if a.src else os.path.realpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "src"))
    defines = {}
    for dd in a.defines:
        k, _, v = dd.partition("=")
        defines[k] = v or "1"
    units = []
    if a.config:
        with open(a.config) as fh:
            js = json.load(fh)
        if isinstance(js, dict) and "units" in js:
            units = js["units"]
        elif isinstance(js, list):
            units = js
        else:
            units = [js]
    if a.top:
        u = {"name": a.top, "top": a.top, "files": list(a.files)}
        for lst in a.filelist:
            u["files"] += vf.read_filelist(lst)
        u["clocks"] = dict(c.split("=", 1) for c in a.clock)
        u["ports"] = [list(p.split("=", 1)) for p in a.port]
        if a.judge is not None:
            u["judge"] = a.judge
        units.append(u)
    if a.live or (not units):
        sel = [u for u in LIVE_UNITS if u.get("default", True)] if a.unit is None else [u for u in LIVE_UNITS if u["name"] in a.unit]
        units = list(units) + [dict(u, __live__=True) for u in sel]
    out = sys.stdout
    tot = collections.Counter()
    rows_js = []
    bad = 0
    skipped = 0
    for u in units:
        d, errs = run_unit(u, src, defines, out, a.blocks)
        if d == "skip":
            skipped += 1
            continue
        if d is None:
            bad += 1
            continue
        print_unit(d, out, a.blocks)
        for r in d.rows:
            if r.verdict != "INFO":
                tot[r.verdict] += 1
            rows_js.append({"unit": r.unit, "inst": r.inst, "from": r.frm, "to": r.to, "signal": r.signal, "mechanism": r.mech,
                            "verdict": r.verdict, "rule": r.rule, "note": r.note, "where": r.where})
    ncross = sum(tot.values())
    fail = tot["FAIL"] + bad
    if a.json:
        with open(a.json, "w") as fh:
            json.dump(rows_js, fh, indent=1)
    out.write("\nCDC_LINT_P10: %s units=%d skipped=%d crossings=%d fail=%d warn=%d waived=%d baseline=%d\n" % (
        "FAIL" if fail else "PASS", len(units) - skipped, skipped, ncross, fail, tot["WARN"], tot["WAIVED"], tot["BASELINE"]))
    return 2 if bad and not tot["FAIL"] else (1 if fail else 0)


if __name__ == "__main__":
    sys.exit(main())
