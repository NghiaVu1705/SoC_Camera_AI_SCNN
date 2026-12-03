#!/usr/bin/env python3
"""p10_nx_ref.py - independent reference + vector generator for eits_p10_node_exec
(block NX, RTL Plan P12-05, Verification Plan VM-16, contract S3.3 / S4 / S5 / S8).

Written from the Spec (EITS_Specification_20261111: descriptor / parameter table / head record /
pool layout / bundle chapters) and the Phase-12 contract only: no DUT source, no author tool and no
author testbench was read.  From the two shipped bundles alone (program.bundle = firmware program
bundle version 2, records.bundle = RTL record bundle) it derives everything the testbench compares:

  * the 84 descriptors / parameter rows as the sequencer presents them (disp_* fields),
  * the derived K / G / T / tile grid / issue order of every conv-like node (contract S5.1),
  * the patched 3,312-bit command of every one of the 3,939 commands (contract S5.6 + W15 identity
    overlay; source_generation is DUT generated and is masked by the testbench),
  * the load units (source-loader jobs, contract S3.2 / S5.2: layout, pool, source base, geometry),
  * the tensor-writer jobs (S3.4), the numeric parameters of every group (R-EX-03, read from
    weights/<model>.params_g12.bin), the non-conv hand-off values (S1.7), page table (CR-P0-06).

Independent anchors (all checked here, a failed anchor = FAIL, exit 1):
  * the descriptor K / G / tile_count fields of the program bundle (derived K/G/T == descriptor),
  * src/model/layer_programs/*.json command_plan (K, G, tiles, commands, weight_rows, patch_hw, flags),
  * the package generator gen_p10_records (patch_command, iter_commands -> cmds_*.hex of --gen-dir):
    every command equals the package command outside the identity-overlay fields, and the union of
    the differing bits is exactly the overlay field set,
  * the package proof records (cmds_proof.hex): origin, layout, patch size, words_row, plane_words,
    channel base / live lanes of every command == the geometry derived here,
  * weights/<model>.params_g12.bin (numeric fields of g = 0 equal the template of the record bundle),
  * program.map.json (page of every node, source pages, WROW_BASE / WPARAM_BASE of the model table),
  * the numbers of the contract (3,939 commands, 2,296 load units, 411 parameter groups, per-node T*G),
  * the golden tensor sizes (C*H*W per node; skipped with a note when the golden directory is absent).

usage:
  python3 -B p10_nx_ref.py --repo-root <SoC_Camera_AI_FPGA> --gen-dir <dir with program.bundle,
          records.bundle and hex/ of the package generators> --out <OUTDIR outside the package>
  python3 -B p10_nx_ref.py --selftest ... (the same inputs: the negative controls of the cross-checks)
Output: <OUTDIR>/vec/*.hex and <OUTDIR>/vec/nx_layout.vh (localparams of every packed vector).
Python 3.9 standard library only.  Never writes inside the package.
"""
import argparse
import json
import os
import struct
import sys

sys.dont_write_bytecode = True

HEAP_BASE = 0x10000000
WSTAGE_BASE = 0x10200000
RECORD_BASE = 0x10280000
STAGE_ROWS_OFF = 0
STAGE_PARAMS_OFF = 0x5FA00
MODELS = ("coarse", "helmet", "plate", "ocr")
NODE_COUNT = 84

# op codes (Spec descriptor table)
OP_CONV, OP_ADD, OP_LIF, OP_MEAN, OP_UP, OP_SPIKE, OP_HEAD = range(7)
# conv kinds (= descriptor profile for conv-like nodes)
K_DENSE, K_DW, K_STEM, K_OCR = range(4)
# node classes used by the testbench
C_CONV, C_HEAD, C_NONCONV, C_LIF = range(4)

# flag bits of the descriptor (Spec)
F_RELU, F_SKIP, F_S1, F_SH2, F_SW2, F_GRAY, F_FIRST, F_LAST = [1 << i for i in range(8)]

CHECKS = [0]
FAILS = []


def check(cond, what):
    CHECKS[0] += 1
    if not cond:
        FAILS.append(what)
        print("NXREF: FAIL: %s" % what)
    return cond


def bits(v, hi, lo):
    return (v >> lo) & ((1 << (hi - lo + 1)) - 1)


def setf(v, hi, lo, x):
    m = ((1 << (hi - lo + 1)) - 1) << lo
    return (v & ~m) | ((x << lo) & m)


def ceil_div(a, b):
    return -((-a) // b)


def prefix_mask(n):
    return (1 << max(0, min(12, n))) - 1


# ----------------------------------------------------------------------------------------------
# packed vector layouts (the single source of truth: written to nx_layout.vh for the testbench)
# ----------------------------------------------------------------------------------------------
class Layout(object):
    def __init__(self, prefix, fields):
        self.prefix = prefix
        self.fields = fields
        self.pos = {}
        p = 0
        for name, w in fields:
            self.pos[name] = (p, w)
            p += w
        self.width = p

    def pack(self, **kw):
        v = 0
        for name, w in self.fields:
            x = kw.get(name, 0)
            if x < 0:
                x &= (1 << w) - 1
            if x >> w:
                raise ValueError("%s.%s = %d does not fit %d bits" % (self.prefix, name, x, w))
            v |= x << self.pos[name][0]
        return v

    def get(self, v, name):
        lo, w = self.pos[name]
        return (v >> lo) & ((1 << w) - 1)

    def vh(self):
        out = ["localparam integer %s_W = %d;" % (self.prefix, self.width)]
        for name, w in self.fields:
            out.append("localparam integer %s_%s_LO = %d;" % (self.prefix, name.upper(), self.pos[name][0]))
            out.append("localparam integer %s_%s_W = %d;" % (self.prefix, name.upper(), w))
        return out


# disp_* inputs of the DUT exactly as the sequencer presents them
LAY_NODE = Layout("NODE", [
    ("node", 8), ("layer", 8), ("op", 4), ("profile", 4), ("flags", 8), ("c", 8), ("h", 10), ("w", 10),
    ("k", 7), ("g", 5), ("tiles", 10), ("pw0", 32), ("pw1", 32), ("pw2", 32), ("pw3", 32),
    ("dep_a", 8), ("dep_b", 8), ("next", 8)])

# derived expectations per node
LAY_NODEX = Layout("NODEX", [
    ("cls", 2), ("kind", 2), ("k", 8), ("g", 5), ("t", 10), ("ncmd", 12), ("nunit", 12),
    ("cmd_base", 14), ("unit_base", 14), ("exec_sel", 2), ("wr_sel", 2),
    ("src_a", 32), ("src_b", 32), ("dst", 32), ("row0", 12), ("rows", 10), ("model", 2),
    ("cmd_app", 1), ("nc_cin", 8), ("nc_in_h", 10), ("nc_in_w", 10), ("nc_geom", 1),
    ("param_addr", 32), ("first_of_model", 1), ("last_of_chain", 1), ("nc_frame", 1)])

# derived expectations per command (tile-major, group-minor)
LAY_CMDX = Layout("CMDX", [
    ("node", 8), ("ci", 12), ("tile", 10), ("g", 4), ("unit", 10), ("region", 1), ("pool", 1),
    ("last_of_unit", 1), ("th", 4), ("tw", 5), ("ty", 16), ("tx", 16), ("pixels", 9),
    ("lane_mask", 12), ("live", 4), ("first", 1), ("last", 1), ("plane_words", 12),
    ("param_addr", 32), ("edge8", 1), ("hflags", 2), ("fmt", 1), ("dst", 32),
    ("H", 16), ("W", 16), ("C", 8)])

# derived expectations per load unit (source-loader job)
LAY_UNIT = Layout("UNIT", [
    ("node", 8), ("u", 10), ("layout", 3), ("pool", 1), ("src", 32), ("in_h", 10), ("in_w", 10),
    ("cbase", 8), ("nchan", 8), ("hp", 6), ("wp", 6), ("oy", 16), ("ox", 16), ("cmd0", 14)])

# record meta of the record-loader stub
LAY_META = Layout("META", [
    ("node", 8), ("model", 8), ("layer", 8), ("op", 8), ("profile", 8), ("mflags", 8)])

# model table
LAY_MODEL = Layout("MODEL", [
    ("start", 8), ("first", 8), ("count", 8), ("wrow", 12), ("wparam", 20), ("lif", 1)])

LAYOUTS = (LAY_NODE, LAY_NODEX, LAY_CMDX, LAY_UNIT, LAY_META, LAY_MODEL)


# ----------------------------------------------------------------------------------------------
# bundle readers (own, from the Spec bundle chapter and the Addendum record-bundle table)
# ----------------------------------------------------------------------------------------------
class Program(object):
    def __init__(self, path):
        d = open(path, "rb").read()
        self.data = d
        magic, ver, hdr = struct.unpack_from("<IHH", d, 0)
        total, ncount = struct.unpack_from("<II", d, 8)
        check(magic == 0x42303150, "program magic")
        check(ver == 2 and hdr == 512, "program version/header")
        check(total == len(d) and ncount == NODE_COUNT, "program total/node count")
        secs = []
        for i in range(5):
            off, nb = struct.unpack_from("<II", d, 0x54 + 40 * i)
            secs.append((off, nb))
        self.secs = secs
        self.desc = []
        self.param = []
        for n in range(NODE_COUNT):
            dv = int.from_bytes(d[secs[0][0] + 16 * n: secs[0][0] + 16 * n + 16], "little")
            self.desc.append(dv)
            self.param.append(struct.unpack_from("<4I", d, secs[1][0] + 16 * n))
        self.models = []
        for i in range(4):
            f = struct.unpack_from("<8I", d, 0x11C + 32 * i)
            self.models.append({"first": f[0], "count": f[1], "weight_off": f[2], "rows": f[3],
                                "param_off": f[4], "param_bytes": f[5], "lif_off": f[6], "lif_bytes": f[7]})


def decode_desc(v):
    """Spec descriptor table (bit 127 = MSB)."""
    return {
        "node": bits(v, 127, 120), "layer": bits(v, 119, 112), "op": bits(v, 111, 108),
        "profile": bits(v, 107, 104), "flags": bits(v, 103, 96), "dep_a": bits(v, 93, 86),
        "dep_b": bits(v, 85, 78), "param_idx": bits(v, 76, 69), "C": bits(v, 63, 56),
        "H": bits(v, 55, 46), "W": bits(v, 45, 36), "K": bits(v, 35, 30) + 1, "G": bits(v, 29, 26),
        "tiles": bits(v, 25, 16), "next": bits(v, 15, 8), "csum": bits(v, 7, 0)}


def crc8_desc(v):
    """Spec descriptor note 1: poly 0x07, init 0xFF, bit 127 first, bit 8 last."""
    crc = 0xFF
    for bit in range(127, 7, -1):
        inb = (v >> bit) & 1
        top = (crc >> 7) & 1
        crc = (crc << 1) & 0xFF
        if top ^ inb:
            crc ^= 0x07
    return crc


class Records(object):
    def __init__(self, path):
        d = open(path, "rb").read()
        self.data = d
        magic, ver, hdr = struct.unpack_from("<IHH", d, 0)
        check(magic == 0x52303150 and ver == 1 and hdr == 512, "record bundle magic/version")
        total, ncount = struct.unpack_from("<II", d, 8)
        check(total == len(d) and ncount == NODE_COUNT, "record bundle total/count")
        self.sec = [struct.unpack_from("<II", d, 0x54 + 40 * i) for i in range(6)]
        self.stride = struct.unpack_from("<6H", d, 0x144)
        check(tuple(self.stride) == (416, 320, 352, 64, 128, 32), "record strides")

    def rec(self, sec, n):
        off, nb = self.sec[sec]
        st = self.stride[sec]
        return int.from_bytes(self.data[off + st * n: off + st * (n + 1)], "little")

    def cmd(self, n):
        return self.rec(0, n) & ((1 << 3312) - 1)

    def desc(self, n):
        return self.rec(3, n) & ((1 << 335) - 1)

    def frame(self, n):
        return self.rec(4, n) & ((1 << 840) - 1)

    def meta(self, n):
        m = self.rec(5, n)
        return {"magic": bits(m, 31, 0), "node": bits(m, 39, 32), "model": bits(m, 47, 40),
                "layer": bits(m, 55, 48), "op": bits(m, 63, 56), "profile": bits(m, 71, 64),
                "flags": bits(m, 79, 72)}


# ----------------------------------------------------------------------------------------------
# node model
# ----------------------------------------------------------------------------------------------
def node_class(op):
    if op in (OP_CONV, OP_SPIKE):
        return C_CONV
    if op == OP_HEAD:
        return C_HEAD
    if op == OP_LIF:
        return C_LIF
    return C_NONCONV


def tile_grid(kind, H, W):
    """Contract S5.1: raster 8x16 (OCR 1x16), last tiles clipped, iy outer, ix inner."""
    thm = 1 if kind == K_OCR else 8
    out = []
    for ty in range(0, H, thm):
        for tx in range(0, W, 16):
            th = min(thm, H - ty)
            tw = min(16, W - tx)
            out.append((ty, tx, th, tw, kind == K_OCR and tw == 8))
    return out


def derive_k(kind, flags, cin):
    if kind == K_DENSE:
        return ceil_div(cin, 16)
    if kind == K_DW:
        return 1
    if kind == K_STEM:
        return 1 if flags & F_GRAY else 2
    return 40


class NodeInfo(object):
    pass


def build_nodes(prog, rec, mapjson):
    """Everything per node.  `rec` supplies the templates, `prog` the descriptors / parameters."""
    nodes = []
    for n in range(NODE_COUNT):
        d = decode_desc(prog.desc[n])
        pw = prog.param[n]
        ni = NodeInfo()
        ni.n = n
        ni.d = d
        ni.pw = pw
        ni.op = d["op"]
        ni.cls = node_class(d["op"])
        ni.model = max(i for i in range(4) if prog.models[i]["first"] <= n)
        ni.meta = rec.meta(n)
        ni.tpl = rec.cmd(n)
        ni.tdesc = rec.desc(n)
        ni.frame = rec.frame(n)
        ni.page = pw[3] >> 22
        ni.cmd_app = bool(ni.meta["flags"] & 1)
        ni.frame_app = bool(ni.meta["flags"] & 4)
        # geometry words (Spec parameter table); ADD rows carry M/SH in words 0/1 (CR-P0-14)
        if d["op"] != OP_ADD:
            ni.cin = pw[0] & 0xFF
            ni.sh_ = bits(pw[0], 11, 8)
            ni.sw_ = bits(pw[0], 15, 12)
            ni.pt = bits(pw[0], 23, 16)
            ni.pl = bits(pw[0], 31, 24)
            ni.in_h = bits(pw[1], 9, 0)
            ni.in_w = bits(pw[1], 19, 10)
            ni.kh = bits(pw[1], 23, 20)
            ni.kw = bits(pw[1], 27, 24)
        else:
            ni.cin = ni.sh_ = ni.sw_ = ni.pt = ni.pl = ni.in_h = ni.in_w = ni.kh = ni.kw = 0
        ni.row_local = bits(pw[2], 9, 0)
        ni.rows = bits(pw[2], 19, 10)
        ni.param_base = bits(pw[2], 31, 20)
        ni.kind = d["profile"] if ni.cls in (C_CONV, C_HEAD) else None
        nodes.append(ni)
    return nodes


def schedule(ni, prog, nodes):
    """Commands / units of one conv-like node (contract S4.1, S5.1, S5.2).  Returns a list of dicts."""
    d = ni.d
    kind = ni.kind
    ni.K = derive_k(kind, d["flags"], ni.cin)
    ni.G = ceil_div(d["C"], 12)
    ni.tiles_list = tile_grid(kind, d["H"], d["W"])
    ni.T = len(ni.tiles_list)
    ni.layout_of = {}
    cmds = []
    units = []
    # order: tile raster outer, group inner
    for ti, (ty, tx, th, tw, e8) in enumerate(ni.tiles_list):
        for g in range(ni.G):
            cmds.append({"tile": ti, "g": g, "ty": ty, "tx": tx, "th": th, "tw": tw, "edge8": e8})
    N = len(cmds)
    for ci, c in enumerate(cmds):
        c["ci"] = ci
        c["region"] = ci % 2
        if kind == K_DW:
            c["unit"] = ci
            c["last_of_unit"] = 1
        else:
            c["unit"] = ci // ni.G
            c["last_of_unit"] = 1 if (ci % ni.G) == ni.G - 1 else 0
        c["pool"] = c["unit"] % 2
        c["first"] = 1 if ci == 0 else 0
        c["last"] = 1 if ci == N - 1 else 0
    # load units
    seen = set()
    for c in cmds:
        u = c["unit"]
        if u in seen:
            continue
        seen.add(u)
        th, tw = c["th"], c["tw"]
        hp = (th - 1) * ni.sh_ + ni.kh
        wp = (tw - 1) * ni.sw_ + ni.kw
        oy = c["ty"] * ni.sh_ - ni.pt
        ox = c["tx"] * ni.sw_ - ni.pl
        if kind == K_DENSE:
            layout = 1 if d["flags"] & F_S1 else 0
            cbase, nchan = 0, ni.cin
        elif kind == K_DW:
            layout = 2
            cbase = 12 * c["g"]
            nchan = min(12, d["C"] - cbase)
        elif kind == K_STEM:
            layout = 4 if d["flags"] & F_GRAY else 3
            cbase, nchan = 0, (1 if d["flags"] & F_GRAY else 3)
        else:
            layout = 6 if tw == 8 else 5
            cbase, nchan = 0, 128
        src_page = 0 if d["dep_a"] == 0xFF else nodes[d["dep_a"]].page
        units.append({"u": u, "layout": layout, "pool": c["pool"], "src": HEAP_BASE + (src_page << 12),
                      "in_h": ni.in_h, "in_w": ni.in_w, "cbase": cbase, "nchan": nchan, "hp": hp, "wp": wp,
                      "oy": oy, "ox": ox, "cmd0": c["ci"], "cmd": c})
        c["layout"] = layout
        c["hp"], c["wp"], c["oy"], c["ox"] = hp, wp, oy, ox
        c["cbase"], c["nchan"] = cbase, nchan
    for c in cmds:
        u = units[c["unit"]]
        c["layout"] = u["layout"]
        c["hp"], c["wp"], c["oy"], c["ox"] = u["hp"], u["wp"], u["oy"], u["ox"]
        c["cbase"], c["nchan"] = u["cbase"], u["nchan"]
        wr = ceil_div(c["wp"], 16) if c["layout"] == 1 else ceil_div(c["wp"], 2)
        c["words_row"] = wr
        c["plane_words"] = c["hp"] * wr if kind == K_DENSE else 0
    ni.cmds = cmds
    ni.units = units
    return cmds


def read_params_group(repo, model, node, g):
    """36 u32 of the group record (R-EX-03): bias[12], M[12], SH[12] at 16*param_base + 144*g."""
    path = os.path.join(repo, "weights", "%s.params_g12.bin" % MODELS[model])
    off = 16 * node.param_base + 144 * g
    with open(path, "rb") as f:
        f.seek(off)
        raw = f.read(144)
    return struct.unpack("<36I", raw)


def numeric_fields(repo, ni, g):
    """bias / M / SH / relu of group g as the command carries them (R-EX-03, Addendum cmd table, contract S5.6).

    Active lanes (lane < live) carry bias (S32), M, SH from the group record; inactive lanes are 0; relu = RELU flag
    and active lane and format 0.  Format 1 (S32 head): M, SH and relu are 0 (Addendum: 'shift / multiplier 0 when
    format = 1, relu must be 0 when format = 1') while the BIAS stays: the head output is the raw accumulator which
    includes the bias (gen_case.Layer.out returns the bias-including accumulator for fmt 1; golden helmet logits ==
    golden acc).  Contract S5.6 wording 'format 1 forces bias = 0' contradicts this and is recorded as a spec delta.
    The M / SH words of every head group are 0 in params_g12 (checked in derive_everything), so 'forced to 0' and
    'taken from the record' agree for them."""
    d = ni.d
    fmt = 1 if ni.cls == C_HEAD else 0
    live = min(12, d["C"] - 12 * g)
    w = read_params_group(repo, ni.model, ni, g)
    bias = [0] * 12
    mult = [0] * 12
    shift = [0] * 12
    relu = [0] * 12
    for l in range(live):
        bias[l] = w[l] & 0xFFFFFFFF
        if fmt == 0:
            mult[l] = w[12 + l] & 0xFFFFFF
            shift[l] = w[24 + l] & 0x3F
            relu[l] = 1 if (d["flags"] & F_RELU) else 0
    return bias, mult, shift, relu


def overlay_ids(node):
    """Contract W15: node identity of the weight bank."""
    return {"corr_a": (0x5741 << 16) | node, "corr_b": (0x5742 << 16) | node,
            "lease": (0x574C4541 << 32) | node}


def expected_cmd(repo, ni, c):
    """Contract S5.6 + W15 on the template of the record bundle.  source_generation stays 0 (masked)."""
    t = ni.tpl
    d = ni.d
    g = c["g"]
    th, tw = c["th"], c["tw"]
    r = c["region"]
    tpl_claim = bits(t, 2188, 2157)
    tpl_drain = bits(t, 2555, 2524)
    v = t
    v = setf(v, 1723, 1714, g * ni.K)
    v = setf(v, 2459, 2448, prefix_mask(min(12, d["C"] - 12 * g)))
    v = setf(v, 2445, 2437, th * tw)
    v = setf(v, 2420, 2405, tw)
    v = setf(v, 2404, 2389, th)
    v = setf(v, 2388, 2373, c["tx"])
    v = setf(v, 2372, 2357, c["ty"])
    v = setf(v, 2324, 2309, 12 * g)
    v = setf(v, 2555, 2524, (tpl_drain + (r << 8)) & 0xFFFFFFFF)
    if ni.kind == K_OCR:
        v = setf(v, 1897, 1897, 1 if c["edge8"] else 0)
    v = setf(v, 1763, 1763, c["pool"])
    v = setf(v, 1827, 1764, 0)
    v = setf(v, 2188, 2157, (tpl_claim + r) & 0xFFFFFFFF)
    bias, mult, shift, relu = numeric_fields(repo, ni, g)
    for l in range(12):
        v = setf(v, 2556 + 32 * l + 31, 2556 + 32 * l, bias[l])
        v = setf(v, 2940 + 24 * l + 23, 2940 + 24 * l, mult[l])
        v = setf(v, 3228 + 6 * l + 5, 3228 + 6 * l, shift[l])
        v = setf(v, 3300 + l, 3300 + l, relu[l])
    ids = overlay_ids(ni.n)
    v = setf(v, 1639, 1576, ids["lease"])
    v = setf(v, 1671, 1640, ids["corr_a"])
    v = setf(v, 1703, 1672, ids["corr_b"])
    return v


# bit ranges (hi, lo) of the identity-overlay fields, i.e. everything the package patch keeps from the
# template and this reference changes: used by the cross-check against the package patch
OVERLAY_RANGES = ((1763, 1763), (1827, 1764), (2188, 2157), (2555, 2524), (1639, 1576), (1671, 1640),
                  (1703, 1672))


def field_mask(ranges):
    m = 0
    for hi, lo in ranges:
        m |= ((1 << (hi - lo + 1)) - 1) << lo
    return m


# ----------------------------------------------------------------------------------------------
# vector writer
# ----------------------------------------------------------------------------------------------
def hexw(v, width):
    nd = (width + 3) // 4
    return ("%0*x" % (nd, v & ((1 << width) - 1)))


def write_hex(path, vals, width):
    with open(path, "w") as f:
        for v in vals:
            f.write(hexw(v, width) + "\n")


def build_all(repo, prog, rec, mapjson):
    nodes = build_nodes(prog, rec, mapjson)
    for ni in nodes:
        if ni.cls in (C_CONV, C_HEAD):
            schedule(ni, prog, nodes)
        else:
            ni.cmds = []
            ni.units = []
            ni.K, ni.G, ni.T = 1, 1, 1
    return nodes


def derive_everything(repo, prog, rec, mapjson, golden):
    nodes = build_all(repo, prog, rec, mapjson)
    # ---- descriptor consistency: derived K/G/T against the program descriptor (independent anchor 1)
    total_cmds = 0
    total_units = 0
    for ni in nodes:
        d = ni.d
        check(d["node"] == ni.n, "descriptor node id %d" % ni.n)
        check(crc8_desc(prog.desc[ni.n]) == d["csum"], "descriptor CRC-8 node %d" % ni.n)
        if ni.cls in (C_CONV, C_HEAD):
            check(ni.K == d["K"], "node %d: derived K %d != descriptor K %d" % (ni.n, ni.K, d["K"]))
            check(ni.G == d["G"], "node %d: derived G %d != descriptor G %d" % (ni.n, ni.G, d["G"]))
            check(ni.T == d["tiles"], "node %d: derived T %d != descriptor tile_count %d" % (ni.n, ni.T, d["tiles"]))
            check(ni.K * ni.G == ni.rows, "node %d: G*K %d != param rows %d" % (ni.n, ni.K * ni.G, ni.rows))
            check(ni.cmd_app, "node %d conv-like but META cmd_applicable = 0" % ni.n)
            total_cmds += len(ni.cmds)
            total_units += len(ni.units)
        else:
            check(d["K"] == 1 and d["G"] == 1 and d["tiles"] == 1, "node %d non-conv K/G/T = 1" % ni.n)
            check(not ni.cmd_app, "node %d non-conv META cmd_applicable" % ni.n)
    check(total_cmds == 3939, "total commands %d != 3939" % total_cmds)
    check(total_units == 2296, "total load units %d != 2296 (contract S3.2)" % total_units)
    total_groups = sum(ni.G for ni in nodes if ni.cls in (C_CONV, C_HEAD))
    check(total_groups == 411, "total parameter groups %d != 411 (contract S3.1 / S5.5)" % total_groups)
    # ---- model table vs contract numbers
    want_rows = (0, 1018, 1198, 1347)
    want_param = (0x5FA00, 0x67140, 0x694B0, 0x6B3A0)
    for i, m in enumerate(prog.models):
        check(m["weight_off"] // 192 == want_rows[i] and m["weight_off"] % 192 == 0, "WROW_BASE model %d" % i)
        check(STAGE_PARAMS_OFF + m["param_off"] == want_param[i], "WPARAM_BASE model %d" % i)
    # ---- layer-program command_plan anchor (independent anchor 2)
    lp_cmds = 0
    for mi, mname in enumerate(MODELS):
        p = json.load(open(os.path.join(repo, "src", "model", "layer_programs", "layer_program_%s.json" % mname)))
        for jn in p["nodes"]:
            gid = prog.models[mi]["first"] + jn["index"]
            fe = jn.get("executes_on", {}).get("full_engine", {})
            cp = fe.get("command_plan")
            ni = nodes[gid]
            if cp is None or ni.cls not in (C_CONV, C_HEAD):
                continue
            lp_cmds += cp["commands"]
            check(cp["K"] == ni.K and cp["G"] == ni.G, "layer program K/G node %d" % gid)
            check(cp["tiles"] == ni.T and cp["commands"] == len(ni.cmds), "layer program tiles/commands node %d" % gid)
            check(cp["weight_rows"] == ni.rows, "layer program weight_rows node %d" % gid)
            fl = cp["flags"]
            check(bool(fl["dense_packed_s1"]) == bool(ni.d["flags"] & F_S1), "flag S1 node %d" % gid)
            check(bool(fl["stem_gray"]) == bool(ni.d["flags"] & F_GRAY), "flag gray node %d" % gid)
            check(bool(fl["dw_sh2"]) == bool(ni.d["flags"] & F_SH2), "flag dw_sh2 node %d" % gid)
            check(bool(fl["dw_sw2"]) == bool(ni.d["flags"] & F_SW2), "flag dw_sw2 node %d" % gid)
            check(cp["format"] == (1 if ni.cls == C_HEAD else 0), "layer program format node %d" % gid)
            # the node-level patch_hw is the patch of a FULL tile: compare against the largest-patch command
            hpmax = max(c["hp"] for c in ni.cmds)
            wpmax = max(c["wp"] for c in ni.cmds)
            check([hpmax, wpmax] == list(cp["patch_hw"]), "layer program patch_hw node %d: derived max %s vs %s" %
                  (gid, [hpmax, wpmax], cp["patch_hw"]))
    check(lp_cmds == 3939, "layer program commands %d != 3939" % lp_cmds)
    # ---- page table / program.map.json anchor (independent anchor 3)
    if mapjson is not None:
        for ni in nodes:
            mn = mapjson["nodes"][ni.n]
            check(mn["dst_page"] == ni.page, "map dst_page node %d" % ni.n)
            pa = 0 if ni.d["dep_a"] == 0xFF else nodes[ni.d["dep_a"]].page
            if ni.d["dep_a"] != 0xFF:
                check(mn["src_pages"][0] == pa, "map src page a node %d: %s vs %d" % (ni.n, mn["src_pages"][0], pa))
            else:
                check(mn["src_pages"][0] in (0, None), "map src page a (input) node %d" % ni.n)
            if ni.d["dep_b"] != 0xFF:
                check(mn["src_pages"][1] == nodes[ni.d["dep_b"]].page, "map src page b node %d" % ni.n)
        for i, mm in enumerate(mapjson["models"]):
            check(mm["wrow_base"] == prog.models[i]["weight_off"] // 192, "map wrow_base %d" % i)
            check(mm["wparam_base"] == STAGE_PARAMS_OFF + prog.models[i]["param_off"], "map wparam_base %d" % i)
    # ---- template numeric fields of group 0 == params_g12 group 0 (R-EX-03)
    for ni in nodes:
        if ni.cls not in (C_CONV, C_HEAD):
            continue
        bias, mult, shift, relu = numeric_fields(repo, ni, 0)
        t = ni.tpl
        ok = True
        for l in range(12):
            ok &= bits(t, 2556 + 32 * l + 31, 2556 + 32 * l) == bias[l]
            ok &= bits(t, 2940 + 24 * l + 23, 2940 + 24 * l) == mult[l]
            ok &= bits(t, 3228 + 6 * l + 5, 3228 + 6 * l) == shift[l]
            ok &= bits(t, 3300 + l, 3300 + l) == relu[l]
        check(ok, "template numeric fields node %d == params_g12 group 0" % ni.n)
        if ni.cls == C_HEAD:
            allz = True
            for g in range(ni.G):
                w = read_params_group(repo, ni.model, ni, g)
                live = min(12, ni.d["C"] - 12 * g)
                allz &= all(w[12 + l] == 0 and w[24 + l] == 0 for l in range(12))
            check(allz, "head node %d: params_g12 M/SH words are all 0 (format 1)" % ni.n)
        # template descriptor sanity: C/H/W and kind / k_blocks / format
        td = ni.tdesc
        check(bits(td, 87, 72) == ni.d["C"] and bits(td, 119, 104) == ni.d["H"] and bits(td, 135, 120) == ni.d["W"],
              "template descriptor C/H/W node %d" % ni.n)
        check(bits(t, 1861, 1860) == ni.kind, "template conv_kind node %d" % ni.n)
        check(bits(t, 1746, 1740) == ni.K, "template k_blocks node %d" % ni.n)
        check(bits(t, 2092, 2091) == (1 if ni.cls == C_HEAD else 0), "template format node %d" % ni.n)
        check(bits(t, 1713, 1704) == ni.rows, "template weight_rows node %d" % ni.n)
    # ---- golden tensor sizes (independent anchor 4)
    gnote = "golden: skipped (directory not found)"
    if golden and os.path.isdir(golden):
        gcount = 0
        for ni in nodes:
            mdir = os.path.join(golden, MODELS[ni.model], "case00")
            idx = ni.n - prog.models[ni.model]["first"]
            hits = [f for f in os.listdir(mdir) if f.startswith("%03d_" % idx) and os.path.isfile(os.path.join(mdir, f))]
            check(len(hits) == 1, "golden file of node %d" % ni.n)
            if hits:
                sz = os.path.getsize(os.path.join(mdir, hits[0]))
                chw = ni.d["C"] * ni.d["H"] * ni.d["W"]
                esz = 4 if ni.cls == C_HEAD else 1
                check(sz == chw * esz, "golden size node %d: %d != %d*%d" % (ni.n, sz, chw, esz))
                gcount += 1
        gnote = "golden: %d node tensor sizes equal C*H*W (x4 for HEAD)" % gcount
    print("NXREF: " + gnote)
    return nodes


# ----------------------------------------------------------------------------------------------
# cross-check against the package patch (independent anchor 5)
# ----------------------------------------------------------------------------------------------
def read_hex_lines(path):
    with open(path) as f:
        return [int(x, 16) for x in f.read().split()]


def package_cross_check(repo, nodes, gen_dir):
    hexdir = os.path.join(gen_dir, "hex")
    pk = read_hex_lines(os.path.join(hexdir, "cmds_cmd.hex"))
    pidx = read_hex_lines(os.path.join(hexdir, "cmds_index.hex"))
    ppf = read_hex_lines(os.path.join(hexdir, "cmds_proof.hex"))
    allc = []
    for ni in nodes:
        for c in ni.cmds:
            allc.append((ni, c))
    check(len(pk) == len(allc) == 3939, "package command count %d vs %d" % (len(pk), len(allc)))
    ovl = field_mask(OVERLAY_RANGES)
    union = 0
    maxdiff_outside = 0
    for i, (ni, c) in enumerate(allc):
        mine = expected_cmd(repo, ni, c)
        diff = mine ^ pk[i]
        union |= diff
        if diff & ~ovl:
            maxdiff_outside += 1
            if maxdiff_outside <= 5:
                bad = diff & ~ovl
                lo = (bad & -bad).bit_length() - 1
                print("NXREF: cmd %d (node %d ci %d g %d tile %d) differs outside the overlay at bit %d" %
                      (i, ni.n, c["ci"], c["g"], c["tile"], lo))
        # package index record: node, group, tile index, ty, tx, th, tw, edge8
        iv = pidx[i]
        want = (ni.n | (c["g"] << 8) | (c["tile"] << 16) | (c["ty"] << 32) | (c["tx"] << 48) |
                (c["th"] << 64) | (c["tw"] << 72) | ((1 if c["edge8"] else 0) << 80))
        if iv != want:
            check(False, "package cmds_index %d: %x vs %x" % (i, iv, want))
        # package proof geometry
        pf = ppf[i]
        u = ni.units[c["unit"]]
        okp = (bits(pf, 1661, 1646) == (c["oy"] & 0xFFFF) and bits(pf, 1677, 1662) == (c["ox"] & 0xFFFF) and
               bits(pf, 1680, 1678) == c["layout"] and bits(pf, 1686, 1681) == c["hp"] and
               bits(pf, 1692, 1687) == c["wp"])
        if ni.kind == K_DW:
            okp &= bits(pf, 1645, 1630) == c["cbase"] and bits(pf, 1629, 1622) == c["nchan"]
        wr = ceil_div(c["wp"], 16) if c["layout"] == 1 else ceil_div(c["wp"], 2)
        okp &= bits(pf, 1697, 1693) == wr and bits(pf, 1710, 1698) == c["hp"] * wr
        if not okp:
            check(False, "package proof geometry cmd %d node %d" % (i, ni.n))
    check(maxdiff_outside == 0, "%d commands differ from the package patch outside the identity overlay" % maxdiff_outside)
    # the union of the differing bits must lie in the overlay and cover each overlay field somewhere
    check(union & ~ovl == 0, "union of differing bits leaves the overlay")
    for hi, lo in OVERLAY_RANGES:
        check(union & field_mask(((hi, lo),)) != 0, "overlay field [%d:%d] never differs from the package patch" % (hi, lo))
    CHECKS[0] += len(allc)
    print("NXREF: package patch cross-check: %d commands equal outside the overlay fields; differing bits only in %s" %
          (len(allc), ",".join("[%d:%d]" % r for r in OVERLAY_RANGES)))
    return allc


# ----------------------------------------------------------------------------------------------
# vector generation
# ----------------------------------------------------------------------------------------------
def write_vectors(repo, prog, rec, nodes, outdir):
    vec = os.path.join(outdir, "vec")
    os.makedirs(vec, exist_ok=True)
    node_rows, nodex_rows, cmdx_rows, cmds_rows, unit_rows, meta_rows = [], [], [], [], [], []
    rec_cmd, rec_desc, rec_frame = [], [], []
    cmd_base = 0
    unit_base = 0
    page_of = [ni.page for ni in nodes]
    for ni in nodes:
        d = ni.d
        node_rows.append(LAY_NODE.pack(node=ni.n, layer=d["layer"], op=d["op"], profile=d["profile"], flags=d["flags"],
                                       c=d["C"], h=d["H"], w=d["W"], k=d["K"], g=d["G"], tiles=d["tiles"],
                                       pw0=ni.pw[0], pw1=ni.pw[1], pw2=ni.pw[2], pw3=ni.pw[3], dep_a=d["dep_a"],
                                       dep_b=d["dep_b"], next=d["next"]))
        src_a = HEAP_BASE + ((0 if d["dep_a"] == 0xFF else page_of[d["dep_a"]]) << 12)
        src_b = HEAP_BASE + (page_of[d["dep_b"]] << 12) if d["dep_b"] != 0xFF else 0
        dst = HEAP_BASE + (ni.page << 12)
        if ni.cls == C_CONV:
            exec_sel, wr_sel = 0, 0
        elif ni.cls == C_HEAD:
            exec_sel, wr_sel = 0, 1
        elif ni.cls == C_NONCONV:
            exec_sel, wr_sel = 1, 2
        else:
            exec_sel, wr_sel = 2, 3
        m = prog.models[ni.model]
        row0 = (m["weight_off"] // 192) + ni.row_local
        paddr0 = WSTAGE_BASE + STAGE_PARAMS_OFF + m["param_off"] + 16 * ni.param_base
        geom = 1 if (ni.cls in (C_NONCONV, C_LIF) and d["op"] != OP_ADD) else 0
        ncmd = len(ni.cmds)
        nunit = len(ni.units)
        nodex_rows.append(LAY_NODEX.pack(
            cls=ni.cls, kind=(ni.kind or 0), k=ni.K, g=ni.G, t=ni.T, ncmd=ncmd, nunit=nunit, cmd_base=cmd_base,
            unit_base=unit_base, exec_sel=exec_sel, wr_sel=wr_sel, src_a=src_a, src_b=src_b, dst=dst,
            row0=row0, rows=ni.rows if ni.cls in (C_CONV, C_HEAD) else 0, model=ni.model,
            cmd_app=1 if ni.cmd_app else 0, nc_cin=ni.cin, nc_in_h=ni.in_h, nc_in_w=ni.in_w, nc_geom=geom,
            param_addr=paddr0, first_of_model=1 if ni.n == m["first"] else 0,
            last_of_chain=1 if d["next"] == 0xFF else 0, nc_frame=1 if ni.frame_app else 0))
        for u in ni.units:
            unit_rows.append(LAY_UNIT.pack(node=ni.n, u=u["u"], layout=u["layout"], pool=u["pool"], src=u["src"],
                                           in_h=u["in_h"], in_w=u["in_w"], cbase=u["cbase"], nchan=u["nchan"],
                                           hp=u["hp"], wp=u["wp"], oy=u["oy"], ox=u["ox"], cmd0=cmd_base + u["cmd0"]))
        for c in ni.cmds:
            cv = expected_cmd(repo, ni, c)
            cmds_rows.append(cv)
            live = min(12, d["C"] - 12 * c["g"])
            cmdx_rows.append(LAY_CMDX.pack(
                node=ni.n, ci=c["ci"], tile=c["tile"], g=c["g"], unit=c["unit"], region=c["region"], pool=c["pool"],
                last_of_unit=c["last_of_unit"], th=c["th"], tw=c["tw"], ty=c["ty"], tx=c["tx"], pixels=c["th"] * c["tw"],
                lane_mask=prefix_mask(live), live=live, first=c["first"], last=c["last"],
                plane_words=c.get("plane_words", 0), param_addr=(paddr0 + 144 * c["g"]) if c["g"] > 0 else 0,
                edge8=1 if c["edge8"] else 0,
                hflags=(c["last"]) | (c["first"] << 1), fmt=1 if ni.cls == C_HEAD else 0, dst=dst,
                H=d["H"], W=d["W"], C=d["C"]))
        cmd_base += ncmd
        unit_base += nunit
        mt = ni.meta
        meta_rows.append(LAY_META.pack(node=mt["node"], model=mt["model"], layer=mt["layer"], op=mt["op"],
                                       profile=mt["profile"], mflags=mt["flags"]))
        rec_cmd.append(ni.tpl)
        rec_desc.append(ni.tdesc)
        rec_frame.append(ni.frame)
    write_hex(os.path.join(vec, "nodes.hex"), node_rows, LAY_NODE.width)
    write_hex(os.path.join(vec, "nodex.hex"), nodex_rows, LAY_NODEX.width)
    write_hex(os.path.join(vec, "cmds.hex"), cmds_rows, 3312)
    write_hex(os.path.join(vec, "cmdx.hex"), cmdx_rows, LAY_CMDX.width)
    write_hex(os.path.join(vec, "units.hex"), unit_rows, LAY_UNIT.width)
    write_hex(os.path.join(vec, "rec_meta.hex"), meta_rows, LAY_META.width)
    write_hex(os.path.join(vec, "rec_cmd.hex"), rec_cmd, 3312)
    write_hex(os.path.join(vec, "rec_desc.hex"), rec_desc, 335)
    write_hex(os.path.join(vec, "rec_frame.hex"), rec_frame, 840)
    mrows = []
    for i, m in enumerate(prog.models):
        mrows.append(LAY_MODEL.pack(start=m["first"], first=m["first"], count=m["count"], wrow=m["weight_off"] // 192,
                                    wparam=STAGE_PARAMS_OFF + m["param_off"], lif=1 if m["lif_bytes"] else 0))
    write_hex(os.path.join(vec, "models.hex"), mrows, LAY_MODEL.width)
    with open(os.path.join(vec, "nx_layout.vh"), "w") as f:
        f.write("// generated by p10_nx_ref.py (single source of truth of the packed vector layouts)\n")
        for L in LAYOUTS:
            f.write("\n".join(L.vh()) + "\n")
        f.write("localparam integer NX_NCMD = %d;\nlocalparam integer NX_NUNIT = %d;\n" % (cmd_base, unit_base))
    print("NXREF: vectors written to %s (%d commands, %d units, %d nodes)" % (vec, cmd_base, unit_base, len(nodes)))


# ----------------------------------------------------------------------------------------------
# negative controls of the cross-checks (the reference must be able to fail)
# ----------------------------------------------------------------------------------------------
def selftest(repo, prog, rec, nodes, gen_dir):
    """Re-run the package cross-check with deliberately wrong rules; every one must be caught."""
    import copy
    ok_all = True
    saved_checks = CHECKS[0]
    saved_fails = list(FAILS)

    def run_mut(name, mut):
        n0 = len(FAILS)
        mut()
        import contextlib
        import io
        with contextlib.redirect_stdout(io.StringIO()):
            package_cross_check(repo, nodes, gen_dir)
        caught = len(FAILS) > n0
        del FAILS[n0:]
        print("NXREF: selftest mutant %-34s %s" % (name, "KILLED" if caught else "SURVIVED"))
        return caught

    results = []
    orig_expected = globals()["expected_cmd"]

    def wrap(fn):
        globals()["expected_cmd"] = fn

    def m_edge8():
        def f(repo_, ni, c):
            v = orig_expected(repo_, ni, c)
            if ni.kind == K_OCR:
                v = setf(v, 1897, 1897, 1 - bits(v, 1897, 1897))
            return v
        wrap(f)

    def m_group_mask():
        def f(repo_, ni, c):
            v = orig_expected(repo_, ni, c)
            if c["g"] == ni.G - 1 and ni.G > 1:
                v = setf(v, 2459, 2448, 0xFFF)
            return v
        wrap(f)

    def m_relu():
        def f(repo_, ni, c):
            v = orig_expected(repo_, ni, c)
            if c["g"] == 1:
                v = setf(v, 3311, 3300, 0)
            return v
        wrap(f)

    def m_rowbase():
        def f(repo_, ni, c):
            v = orig_expected(repo_, ni, c)
            return setf(v, 1723, 1714, c["g"])
        wrap(f)

    def m_tile_xy():
        def f(repo_, ni, c):
            v = orig_expected(repo_, ni, c)
            if c["tile"] == 3:
                v = setf(v, 2388, 2373, bits(v, 2372, 2357))
            return v
        wrap(f)

    for name, mut in (("ocr edge8 inverted", m_edge8),
                      ("last group mask 0xFFF", m_group_mask), ("relu dropped for g=1", m_relu),
                      ("row base = g (not g*K)", m_rowbase), ("tile_x := tile_y for tile 3", m_tile_xy)):
        results.append((name, run_mut(name, mut)))
        globals()["expected_cmd"] = orig_expected
    survivors = [n for n, k in results if not k]
    CHECKS[0] = saved_checks
    return survivors


# ----------------------------------------------------------------------------------------------
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo-root", required=True)
    ap.add_argument("--gen-dir", required=True, help="dir with program.bundle, records.bundle, program.map.json, hex/")
    ap.add_argument("--out", required=True)
    ap.add_argument("--golden", default=os.environ.get(
        "EITS_GOLDEN", "/Users/m1/Documents/EITS-train-public-20261101/int8_20261107/hw_handoff_v1/golden"))
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()
    repo = os.path.abspath(a.repo_root)
    out = os.path.abspath(a.out)
    if (out + os.sep).startswith(repo + os.sep) or (out + os.sep).startswith(os.path.dirname(repo) + os.sep):
        print("NXREF: ERROR: --out must be outside the package")
        return 2
    prog = Program(os.path.join(a.gen_dir, "program.bundle"))
    rec = Records(os.path.join(a.gen_dir, "records.bundle"))
    mp = json.load(open(os.path.join(a.gen_dir, "program.map.json")))
    nodes = derive_everything(repo, prog, rec, mp, a.golden)
    allc = package_cross_check(repo, nodes, a.gen_dir)
    write_vectors(repo, prog, rec, nodes, out)
    if a.selftest:
        surv = selftest(repo, prog, rec, nodes, a.gen_dir)
        check(not surv, "selftest mutants survived: %s" % surv)
    if FAILS:
        print("NXREF: FAIL checks=%d failures=%d" % (CHECKS[0], len(FAILS)))
        return 1
    print("NXREF: PASS checks=%d" % CHECKS[0])
    return 0


if __name__ == "__main__":
    sys.exit(main())
