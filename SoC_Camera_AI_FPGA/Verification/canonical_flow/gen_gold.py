#!/usr/bin/env python3
"""Golden-fed stimulus, planner and judge of the canonical conv flow (Verification plan VC-01b, part b).

What is fed into the UNMODIFIED canonical conv modules (tb_flow_gold.v) for one of the 70 conv-like
nodes of the P10 bundle:
  * the REAL command / proof record of every command (tile x group) taken from the bundle's
    hex/cmds_{cmd,proof,release}.hex (gen_p10_records.py --commands-hex), with only the runtime
    identity overlay of the source pool (pool bit + generation, Spec addendum 11) applied in place;
  * the REAL weight rows of the node, cut from the section 2 of program.bundle with the model table and
    the node's parameter row (the view of the firmware loader), cross-checked against the shipped
    weights/<model>.rows192.bin slice;
  * the REAL source patch of every tile, cut from the golden tensor of the producing node (or the model
    input) through golden_io.py (SHA-256 checked), packed with the source-pool layouts of gen_case.py
    (already proved on synthetic layers and 11 shipped-weight nodes by the legacy matrix);
  * expected = the golden tensor of the node (|i1 S8 or <i4 raw S32), sign-extended to 12 S32 lanes.
Nothing here derives an expected value from the RTL under test.  The python conv model (Layer.out on the
OIHW tensors of src/model/contract) is used only (a) to check on sample pixels that golden == model on
the golden input, so a later mismatch can be blamed, and (b) to PREDICT the exact outcome of the
deliberate mutations of the negative controls.

Sub-commands (python3 -B gen_gold.py <cmd> ...):
  precheck <bundle>                            golden data (manifest SHA-256) and bundle present?  exit 3 = BLOCKED
  selfcheck <bundle>                           bundle / tile grid / weights / params consistency, no simulation
  plan <bundle> <outdir> [options]             write every job directory + jobs.tsv + chains.tsv
                                               (--parts nodes,stress,variants,credit,chain,neg,xcheck  --cases  --long  --only)
  judge <jobdir>                               judge one finished run: TB verdict line + second judge on the TB dump
  assemble <jobdir> <file>                     DUT output tensor (all commands run) -> raw CHW file (chains)
  chainstep <bundle> <dir> <chain> <step>      vector directory of one chain step (source = previous DUT tensor)
  chainnodes <chain>                           node ids of a chain
  summary <outdir>                             aggregate result.json files, coverage tables, verdict line
  selftest                                     judge / selection / summary self-test, no simulation, no golden needed
Environment: EITS_FPGA_ROOT (package SoC_Camera_AI_FPGA), EITS_GOLDEN (golden directory).
Exit status: 0 ok, 1 FAIL, 2 usage, 3 BLOCKED (golden data / bundle missing).
"""
import argparse
import hashlib
import json
import os
import re
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import gen_case as GC  # noqa: E402  (puts src/rtl_p10/tools on sys.path)
import gen_real as GR  # noqa: E402

G = GC.G
ANALYSIS = os.path.join(GC.FPGA_ROOT, "Verification", "analysis")
sys.path.insert(0, ANALYSIS)
import golden_io as gio  # noqa: E402

DENSE, DW, STEM, OCR = GC.DENSE, GC.DW, GC.STEM, GC.OCR
KIND_NAME = {DENSE: "DENSE", DW: "DW", STEM: "STEM", OCR: "OCR"}
CONVKIND = {"DENSE": DENSE, "DENSE_S1": DENSE, "DW": DW, "STEM": STEM, "OCR": OCR}
PHASES = ("IDLE", "WAIT_NUM_PERMIT", "NUM_ACQUIRE", "RQ_CTX", "MAC_CTX", "SRC_BIND", "SRC_BIND_REPLY",
          "SRC_START", "SRC_START_REPLY", "RUN", "DRAIN", "SRC_DONE_REPLY", "SRC_RELEASE",
          "SRC_RELEASE_REPLY", "WEIGHT_RETIRE", "WAIT_NUM_RELEASE_PERMIT", "NUM_RELEASE", "DONE")

# capacities of tb_flow_gold.v (its `NCMD_MAX / `SRC_MAX / `EXP_MAX defaults) and of the weight bank
CAP = dict(ncmd=128, src=40960, exp=16384, wt=24576)
SMALL_ALL = 16          # nodes with at most this many commands run all of them in the default mode
CONV_NODES = 70
TOTAL_COMMANDS = 3939
# golden cases that exist only for some models (the warm LIF chain of the coarse model); others cover all four
CASE_MODELS = {"warm_frame1": ("coarse",)}


class Blocked(Exception):
    """A required input (golden data, bundle) is missing: exit status 3."""


def fail(msg):
    raise SystemExit("GEN_GOLD: ERROR: %s" % msg)


# ------------------------------------------------------------------------------------ hex readers
class HexFile(object):
    """Fixed-width $readmemh file: line i is read by seeking (the files hold 3 939 lines of 3.3 kbit)."""

    def __init__(self, path, bits):
        self.f = open(path, "rb")
        self.w = (bits + 3) // 4
        self.n = os.path.getsize(path) // (self.w + 1)

    def get(self, i):
        if not 0 <= i < self.n:
            raise IndexError("line %d outside 0..%d" % (i, self.n - 1))
        self.f.seek(i * (self.w + 1))
        txt = self.f.read(self.w)
        if len(txt) != self.w:
            raise ValueError("short read")
        return int(txt, 16)


# ------------------------------------------------------------------------------------ the bundle
class Bundle(object):
    def __init__(self, path):
        d = os.path.abspath(path)
        for need in ("program.bundle", "records.bundle", "program.map.json", "records.map.json",
                     "hex/cmds_cmd.hex", "hex/cmds_proof.hex", "hex/cmds_release.hex", "hex/cmds_index.hex"):
            if not os.path.isfile(os.path.join(d, need)):
                raise Blocked("bundle file missing: %s (run firmware/target/ae350_smoke/tools/gen_p10_bundle.sh)"
                              % os.path.join(d, need))
        self.dir = d
        self.pmap = json.load(open(os.path.join(d, "program.map.json")))
        self.rmap = json.load(open(os.path.join(d, "records.map.json")))
        prog = G.read_program_bundle(os.path.join(d, "program.bundle"))
        self.weights = prog["sections"][2]
        self.params = prog["sections"][3]
        self.models = prog["models"]
        self.rec = open(os.path.join(d, "records.bundle"), "rb").read()
        if hashlib.sha256(self.rec).hexdigest() != self.rmap["sha256"]:
            fail("records.bundle SHA-256 differs from records.map.json")
        hx = os.path.join(d, "hex")
        self.hx = {"cmd": HexFile(os.path.join(hx, "cmds_cmd.hex"), 3312),
                   "proof": HexFile(os.path.join(hx, "cmds_proof.hex"), 2549),
                   "release": HexFile(os.path.join(hx, "cmds_release.hex"), 2587),
                   "index": HexFile(os.path.join(hx, "cmds_index.hex"), 128)}
        n = self.hx["index"].n
        if n != TOTAL_COMMANDS:
            fail("cmds_index.hex has %d lines, expected %d" % (n, TOTAL_COMMANDS))
        self.line = {}          # (node, group, tile index) -> line
        self.idx = []
        for i in range(n):
            v = self.hx["index"].get(i)
            ent = (v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFFFF, (v >> 32) & 0xFFFF, (v >> 48) & 0xFFFF,
                   (v >> 64) & 0xFF, (v >> 72) & 0xFF, (v >> 80) & 1)
            self.idx.append(ent)
            key = (ent[0], ent[1], ent[2])
            if key in self.line:
                fail("duplicate command index %r" % (key,))
            self.line[key] = i
        self.conv = [x["node"] for x in self.rmap["nodes"] if x["cmd_applicable"]]
        if len(self.conv) != CONV_NODES:
            fail("%d conv-like nodes in records.map.json, expected %d" % (len(self.conv), CONV_NODES))
        sec = []
        for i in range(6):
            off, nb = struct.unpack_from("<II", self.rec, 0x54 + 40 * i)
            sec.append((off, nb))
        self.rsec = sec

    def model_of(self, pn):
        """Model-table entry of a program.map.json node (its `model_index` is the index inside the model)."""
        return self.models[G.MODELS.index(pn["model"])]

    def template(self, node, which):
        stride = {"cmd": G.CMD_BYTES, "proof": G.PROOF_BYTES}[which]
        sec = {"cmd": G.SEC_CMD, "proof": G.SEC_PROOF}[which]
        off = self.rsec[sec][0] + node * stride
        return int.from_bytes(self.rec[off:off + stride], "little")

    def records(self, node, g, ti):
        i = self.line[(node, g, ti)]
        return (self.hx["cmd"].get(i), self.hx["proof"].get(i), self.hx["release"].get(i), i)


# ------------------------------------------------------------------------------------ node model
def tile_grid(kind, H, W):
    """Tile grid of one conv-like node, re-derived from Spec R-EX-04: raster over the output plane, 8x16
    tiles (OCR 1x16), clipped at the plane edge; (ty, tx, th, tw, edge8) with edge8 = the odd OCR 1x8 tile."""
    th_max = 1 if kind == OCR else 8
    out = []
    for ty in range(0, H, th_max):
        for tx in range(0, W, 16):
            th = min(th_max, H - ty)
            tw = min(16, W - tx)
            out.append((ty, tx, th, tw, kind == OCR and tw == 8))
    return out


class GoldLayer(GC.Layer):
    """A GC.Layer (OIHW weights, bias, M, shift, relu of the real node: the python reference model)
    whose activations are a golden tensor.  `shift` / `poke` implement the source-side mutations."""

    def x(self, c, y, xx):
        if self.xshift is not None:
            y += self.xshift[0]
            xx += self.xshift[1]
        if y < 0 or xx < 0 or y >= self.in_h or xx >= self.in_w:
            return 0
        v = self.src[(c * self.in_h + y) * self.in_w + xx]
        if self.poke is not None and self.poke[0] == c and self.poke[1] == y and self.poke[2] == xx:
            v = self.poke[3]
        return v


class GoldRef(object):
    """out(oc, y, x) -> element of the golden node output tensor."""

    def __init__(self, tensor):
        self.t = tensor
        self.vals = tensor.values()
        self.C, self.H, self.W = tensor.shape

    def out(self, oc, y, x):
        return self.vals[(oc * self.H + y) * self.W + x]


_PARAMS_BIN = {}


def build_layer(gid):
    """GoldLayer of conv-like node gid with the OIHW tensors of src/model/contract/<model>/params.bin
    (the un-packed truth of the shipped weights); activations are set by the caller."""
    model, idx, node = GR.select_node(gid)
    if model not in _PARAMS_BIN:
        with open(os.path.join(GC.FPGA_ROOT, "src/model/contract/%s/params.bin" % model), "rb") as f:
            _PARAMS_BIN[model] = f.read()
    pbin = _PARAMS_BIN[model]
    geo = node["geometry"]
    cls = node["class"]
    kind = GR.KIND[cls]
    cout = geo["cout"]
    cin = geo["cin_per_group"] if kind != DW else cout
    kh, kw = geo["kernel_hw"]
    sh, sw = geo["stride_hw"]
    pt, pb, pl, pr = geo["padding_tblr"]
    in_shape = node["in_shape_chw"]
    L = GoldLayer.__new__(GoldLayer)
    L.kind, L.cin, L.cout = kind, cin, cout
    L.in_h, L.in_w = in_shape[1], in_shape[2]
    L.kh, L.kw, L.sh, L.sw = kh, kw, sh, sw
    L.pt, L.pb, L.pl, L.pr = pt, pb, pl, pr
    raw = cls == "head_1x1_raw_s32"
    L.relu = node["activation"] == "relu"
    L.gray = kind == STEM and cin == 1
    L.fmt = 1 if raw else 0
    L.packed = cls == "spike_projection_1x1_S1"
    L.out_h = ((L.in_h + pt + pb - kh) >> (1 if sh == 2 else 0)) + 1
    L.out_w = ((L.in_w + pl + pr - kw) >> (1 if sw == 2 else 0)) + 1
    L.terms = 9 if kind == DW else cin * kh * kw
    L.K = (L.terms + 15) // 16
    L.G = (cout + 11) // 12
    w = GR._tensor(pbin, node, "weights", "b", 1)
    assert node["params"]["weights"]["layout"] == "OIHW"
    o, i, hh, ww_ = node["params"]["weights"]["shape"]
    assert o == cout and hh == kh and ww_ == kw, node["params"]["weights"]["shape"]
    if kind == DW:
        assert i == 1
        L.W = [[[w[(oc * kh + ky) * kw + kx] for kx in range(kw)] for ky in range(kh)] for oc in range(cout)]
    else:
        assert i == cin
        L.W = [[[[w[((oc * cin + ic) * kh + ky) * kw + kx] for kx in range(kw)] for ky in range(kh)]
                for ic in range(cin)] for oc in range(cout)]
    L.bias = GR._tensor(pbin, node, "bias", "i", 4)
    if raw:
        L.M = [0] * cout
        L.SH = [0] * cout
    else:
        L.M = GR._tensor(pbin, node, "multipliers", "I", 4)
        L.SH = GR._tensor(pbin, node, "shifts", "B", 1)
    assert L.K == node["packing"]["rows192"]["K"] and L.G == node["packing"]["rows192"]["G"]
    L.X = None
    L.src = None
    L.xshift = None
    L.poke = None
    L.model, L.idx, L.node, L.gid = model, idx, node, gid
    return L


def set_flat_weight(L, oc, t, val):
    """Inverse of Layer.flat_weight: set the tap t of output channel oc."""
    if L.kind == DW:
        L.W[oc][t // 3][t % 3] = val
    else:
        per = L.kh * L.kw
        ic, r = divmod(t, per)
        L.W[oc][ic][r // L.kw][r % L.kw] = val


# ------------------------------------------------------------------------------------ golden access
class GoldenCtx(object):
    """Golden tensors of one (model, case) with a small cache; every file is SHA-256 checked."""

    def __init__(self, root=None):
        try:
            self.g = gio.Golden(root)
        except gio.GoldenBlocked as e:
            raise Blocked(str(e))
        except gio.GoldenError as e:
            fail("golden data violate the manifest: %s" % e)
        self.cache = {}

    def tensor(self, model, case, kind, node=None):
        key = (model, case, kind, node)
        if key not in self.cache:
            if len(self.cache) > 6:
                self.cache.clear()
            try:
                if kind == "input" and case == "warm_frame1":
                    # the second frame of the warm LIF chain reuses the input listed by chain.json (case01's input)
                    frames = [f for f in self.g.warm_frames(model) if f["frame"] == 1]
                    self.cache[key] = self.g.read(frames[0]["input"])
                elif kind == "input":
                    self.cache[key] = self.g.input(model, case)
                else:
                    self.cache[key] = self.g.node_output(model, case, node)
            except gio.GoldenBlocked as e:
                raise Blocked(str(e))
            except (gio.GoldenError, KeyError) as e:
                fail("golden tensor %s/%s/%s %s: %s" % (model, case, kind, node, e))
        return self.cache[key]


def source_tensor(bundle, gctx, gid, case):
    """(golden Tensor of the node's source, producer description) from dep_node_a (255 = model input)."""
    pn = bundle.pmap["nodes"][gid]
    model = pn["model"]
    if pn["dep_a"] == 255:
        return gctx.tensor(model, case, "input"), "input"
    prod = bundle.pmap["nodes"][pn["dep_a"]]
    assert prod["model"] == model and prod["id"] == pn["dep_a"]
    return gctx.tensor(model, case, "node_output", prod["name"]), prod["name"]


def attach_source(L, tensor, bundle, gid):
    """Source values of the layer from a golden tensor (or a DUT-produced tensor of the same shape)."""
    cin, ih, iw = L.cin, L.in_h, L.in_w
    if tuple(tensor.shape) != (cin, ih, iw):
        fail("node %d: source tensor %s, node needs %s" % (gid, tuple(tensor.shape), (cin, ih, iw)))
    vals = tensor.values()
    if L.packed:
        if tensor.dtype != "|u1" or any(v not in (0, 1) for v in set(vals)):
            fail("node %d: packed S1 source must be a 0/1 |u1 tensor" % gid)
        L.src = vals
    else:
        if tensor.dtype != "|i1":
            fail("node %d: S8 source must be |i1, got %s" % (gid, tensor.dtype))
        L.src = vals


class RawTensor(object):
    """Minimal Tensor-like object over bytes written by `assemble` (the DUT-produced tensor of a chain)."""

    def __init__(self, data, shape, dtype):
        self.data, self.shape, self.dtype = data, tuple(shape), dtype

    def values(self):
        return gio.bytes_to_flat(self.data, self.dtype)


# ------------------------------------------------------------------------------------ command selection
def all_pairs(T, Gn):
    return [(ti, g) for ti in range(T) for g in range(Gn)]


def select_pairs(kind, tiles, Gn, mode):
    """(tile index, group) pairs of a node for a selection mode.
    all      every command (tile-major)
    default  all when T*G <= SMALL_ALL, else first/last tile x first/last/middle group, the corner tiles
             (first/last of first/last tile row), the smallest tile (edge clip, OCR 1x8) and the middle tile
    few      first, last and one middle command (credit sweeps, negatives)
    first    the first command only"""
    T = len(tiles)
    if mode == "all":
        return all_pairs(T, Gn)
    if mode == "first":
        return [(0, 0)]
    if mode == "few":
        mid = (T // 2, Gn // 2)
        return sorted(set([(0, 0), (T - 1, Gn - 1), mid]))
    if mode != "default":
        raise ValueError("selection mode %r" % mode)
    if T * Gn <= SMALL_ALL:
        return all_pairs(T, Gn)
    area = [t[2] * t[3] for t in tiles]
    smallest = min(range(T), key=lambda i: (area[i], -i))
    last_row_first = min(i for i, t in enumerate(tiles) if t[0] == tiles[-1][0])
    first_row_last = max(i for i, t in enumerate(tiles) if t[0] == tiles[0][0])
    tsel = sorted(set([0, T - 1, last_row_first, first_row_last, T // 2, smallest]))
    gsel = sorted(set([0, Gn - 1, Gn // 2]))
    pairs = set()
    for ti in (0, T - 1):
        for g in gsel:
            pairs.add((ti, g))
    for ti in tsel:
        pairs.add((ti, 0))
        pairs.add((ti, Gn - 1))
    pairs.add((T // 2, Gn // 2))
    pairs.add((smallest, Gn // 2))
    return sorted(pairs)


def src_beat_bound(kind, L, tile):
    """Upper bound of the source-load beats of one tile (distinct pool rows)."""
    ty, tx, th, tw, edge8 = tile
    hp = (th - 1) * L.sh + L.kh
    wp = (tw - 1) * L.sw + L.kw
    ww = (wp + 1) // 2
    if kind == DENSE:
        if L.packed:
            return ((L.cin + 7) // 8) * hp * ((wp + 15) // 16)
        return min(1024, ((L.cin + 7) // 8) * hp * ww)
    if kind == DW:
        return ((hp + 1) // 2) * ww
    if kind == STEM:
        return 17 * 17
    return 16 * ww


def chunk_pairs(kind, L, tiles, pairs):
    """Split an ordered pair list into runs that fit the TB capacities (commands, beats, pixels)."""
    chunks, cur, beats, pix, prev = [], [], 0, 0, None
    for (ti, g) in pairs:
        unit = (ti, g) if kind == DW else (ti,)
        b = src_beat_bound(kind, L, tiles[ti]) if unit != prev else 0
        p = tiles[ti][2] * tiles[ti][3]
        if cur and (len(cur) + 1 > CAP["ncmd"] or beats + b > CAP["src"] or pix + p > CAP["exp"]):
            chunks.append(cur)
            cur, beats, pix, prev = [], 0, 0, None
            b = src_beat_bound(kind, L, tiles[ti])
        cur.append((ti, g))
        beats += b
        pix += p
        prev = unit
    if cur:
        chunks.append(cur)
    return chunks


# ------------------------------------------------------------------------------------ record handling
def lane_params(c):
    """(bias, M, shift, relu) of the 12 lanes of a command record."""
    bias = [G.signed(G.bits(c, 2556 + 32 * l + 31, 2556 + 32 * l), 32) for l in range(12)]
    mult = [G.bits(c, 2940 + 24 * l + 23, 2940 + 24 * l) for l in range(12)]
    shift = [G.bits(c, 3228 + 6 * l + 5, 3228 + 6 * l) for l in range(12)]
    relu = [G.bits(c, 3300 + l, 3300 + l) for l in range(12)]
    return bias, mult, shift, relu


def records_ok(c, p, rel):
    """Python mirrors of the canonical intrinsic / binding / release checks."""
    return not (G.command_intrinsic_bad(c) or G.proof_binding_bad(p, c) or G.proof_intrinsic_bad(p, c)
                or not G.release_mirror_ok(rel, p))


def node_weight_words(bundle, gid):
    """LEGACY32 weight words of the node as the firmware loader sees them (program.bundle section 2)."""
    pn = bundle.pmap["nodes"][gid]
    mdl = bundle.model_of(pn)
    off = mdl["weight_offset"] + 192 * pn["weight_base"]
    n = 192 * pn["weight_rows"]
    blob = bundle.weights[off:off + n]
    if len(blob) != n:
        fail("node %d weight rows out of the bundle" % gid)
    return list(struct.unpack("<%dI" % (n // 4), blob))


def group_params_bundle(bundle, gid, g):
    """(bias, M, shift) of group g from program.bundle section 3 (params_g12) with the node's param_base."""
    pn = bundle.pmap["nodes"][gid]
    mdl = bundle.model_of(pn)
    off = mdl["param_offset"] + 16 * pn["param_base"] + 144 * g
    words = struct.unpack_from("<36I", bundle.params, off)
    return ([G.signed(w, 32) for w in words[0:12]], [w & 0xFFFFFF for w in words[12:24]],
            [w & 0x3F for w in words[24:36]])


# ------------------------------------------------------------------------------------ stimulus
class Mut(object):
    """A deliberate corruption of a golden-level negative control.  prepare_mutation() fills `pair` (the one
    command the run executes), `recipe` (what emit_job corrupts) and `info` (the exact outcome the python
    model predicts: pixels, elements, first mismatch in TB order)."""

    def __init__(self, name):
        self.name = name
        self.pair = None
        self.recipe = {}
        self.info = {}
        self.note = ""


def emit_job(bundle, gctx, gid, case, pairs, outdir, split=False, src_tensor=None, mut=None, model_check=2,
             label=None):
    """Write the vector directory of one run (one node, the given (tile, group) pairs, in order).
    Returns the meta dict.  src_tensor: replaces the golden source (chain: DUT-produced tensor)."""
    pn = bundle.pmap["nodes"][gid]
    rn = bundle.rmap["nodes"][gid]
    kind = CONVKIND[rn["kind"]]
    model = pn["model"]
    L = build_layer(gid)
    stensor, srcname = source_tensor(bundle, gctx, gid, case)
    if src_tensor is not None:
        stensor = src_tensor
        srcname = "chain"
    attach_source(L, stensor, bundle, gid)
    otensor = gctx.tensor(model, case, "node_output", pn["name"])
    C, H, W = pn["C"], pn["H"], pn["W"]
    raw = L.fmt == 1
    if tuple(otensor.shape) != (C, H, W) or otensor.dtype != ("<i4" if raw else "|i1"):
        fail("node %d golden output %s %s, node says %s" % (gid, otensor.shape, otensor.dtype, (C, H, W)))
    gold = GoldRef(otensor)
    tiles = tile_grid(kind, H, W)
    Gn = L.G
    if len(tiles) != pn["tiles"] or Gn != pn["G"] or L.K != pn["K"]:
        fail("node %d: own tile grid / G / K (%d, %d, %d) differ from the program (%d, %d, %d)"
             % (gid, len(tiles), Gn, L.K, pn["tiles"], pn["G"], pn["K"]))
    wt = node_weight_words(bundle, gid)
    if len(wt) != 48 * Gn * L.K or len(wt) > CAP["wt"]:
        fail("node %d weight words %d, expected %d" % (gid, len(wt), 48 * Gn * L.K))
    mut_note = None
    if mut is not None:
        if mut.pair is None or list(pairs) != [mut.pair]:
            fail("mutation %s must run exactly its prepared command" % mut.name)
        mut_note = mut.note
        if mut.name == "wrow":
            wt[mut.recipe["word"]] = mut.recipe["wordval"]
    os.makedirs(outdir, exist_ok=True)
    plan, cmd_lines, proof_lines, src_lines, exp_lines = [], [], [], [], []
    manifest = [len(pairs), gid, 0] + [0] * 5     # words 2..4 (pixels, source beats, weight words) are set below
    prev_unit, pool, seq = None, 1, 0
    cur_gen = None
    for ci, (ti, g) in enumerate(pairs):
        ty, tx, th, tw, edge8 = tiles[ti]
        c, p, rel, line = bundle.records(gid, g, ti)
        ix = bundle.idx[line]
        if ix != (gid, g, ti, ty, tx, th, tw, 1 if edge8 else 0):
            fail("node %d g%d tile %d: record index %r differs from the own tile grid %r"
                 % (gid, g, ti, ix, (gid, g, ti, ty, tx, th, tw, 1 if edge8 else 0)))
        if not records_ok(c, p, rel):
            fail("node %d g%d tile %d: the bundle record fails the canonical mirrors" % (gid, g, ti))
        # identity overlay: source pool ping-pong + generation (Spec addendum 11), proof and release in place
        unit = (ti, g) if kind == DW else (ti,)
        reload = unit != prev_unit
        if reload:
            pool ^= 1
            seq += 1
            cur_gen = (G.bits(c, 1827, 1764) + seq) & ((1 << 64) - 1)
        prev_unit = unit
        c = G.setbits(c, 1763, 1763, pool)
        c = G.setbits(c, 1827, 1764, cur_gen)
        p = G.setbits(p, 1745, 1745, pool)
        p = G.setbits(p, 1809, 1746, cur_gen)
        rel = G.build_release(p)
        if mut is not None:
            c, p, rel = apply_mutation_cmd(mut, ci, c, p, rel)
        if not records_ok(c, p, rel):
            fail("node %d g%d tile %d: the overlaid record fails the canonical mirrors" % (gid, g, ti))
        # the numeric lanes of the record must be the shipped params_g12 of the group (bundle section 3)
        if mut is None:
            b_bias, b_mult, b_shift = group_params_bundle(bundle, gid, g)
            r_bias, r_mult, r_shift, r_relu = lane_params(c)
            live = max(0, min(12, C - 12 * g))
            for lane in range(12):
                want = (b_bias[lane], b_mult[lane], b_shift[lane]) if lane < live else (0, 0, 0)
                got = (r_bias[lane], r_mult[lane], r_shift[lane])
                if raw:
                    want = (want[0], 0, 0)
                if got != want:
                    fail("node %d g%d lane %d: record numerics %r differ from params_g12 %r" % (gid, g, lane, got, want))
        cmd_lines.append("%0828x" % c)
        proof_lines.append("%0638x" % p)
        src_off, nb = len(src_lines), 0
        if reload:
            if mut is not None and mut.name == "origin":
                L.xshift = tuple(mut.recipe["shift"])
            if mut is not None and mut.name == "srcword":
                L.poke = tuple(mut.recipe["poke"])
            img = L.src_image(g, ty, tx, th, tw)
            L.xshift = None
            L.poke = None
            beats = GC.beats_from_image(img, split)
            nb = len(beats)
            src_lines += ["%0218x" % b for b in beats]
        exp_off = len(exp_lines)
        vals = GC.expected(gold, C, g, ty, tx, th, tw)
        if mut is not None and mut.name == "expect" and ci == 0:
            vals = apply_mutation_expect(mut, vals, C, g, ty, tx, th, tw)
        exp_lines += ["%096x" % v for v in vals]
        manifest += [src_off, nb, exp_off, th * tw]
        plan.append(dict(g=g, ti=ti, ty=ty, tx=tx, th=th, tw=tw, edge8=bool(edge8), c0=12 * g,
                         npix=th * tw, src_off=src_off, src_n=nb, exp_off=exp_off, pool=pool, gen=cur_gen,
                         line=line, reload=reload))
    pixels = sum(x["npix"] for x in plan)
    manifest[2] = pixels
    manifest[3] = len(src_lines)
    manifest[4] = len(wt)
    manifest += [0] * (8 + 4 * len(pairs) - len(manifest))
    for name, have in (("ncmd", len(pairs)), ("wt", len(wt)), ("src", len(src_lines)), ("exp", len(exp_lines))):
        if have > CAP[name]:
            fail("node %d needs %d %s entries, tb_flow_gold.v holds %d" % (gid, have, name, CAP[name]))

    def dump(fn, lines):
        with open(os.path.join(outdir, fn), "w") as f:
            f.write("\n".join(lines) + "\n")

    dump("manifest.hex", ["%08x" % v for v in manifest])
    dump("cmd.hex", cmd_lines)
    dump("proof.hex", proof_lines)
    dump("wt.hex", ["%08x" % w for w in wt])
    dump("src.hex", src_lines if src_lines else ["0"])
    dump("exp.hex", exp_lines)
    elems = sum(x["npix"] * max(0, min(12, C - x["c0"])) for x in plan)
    # ---- python model on sample pixels: golden == model(golden input)?  (data check, mutation-free runs)
    mc = dict(checked=0, bad=0)
    if mut is None and src_tensor is None and model_check:
        mc = model_check_samples(L, gold, plan, C, model_check)
    meta = dict(node=gid, model=model, name=pn["name"], case=case, kind=KIND_NAME[kind], label=label or "",
                kind_full=rn["kind"], ncmd=len(pairs), pixels=pixels, elems=elems, C=C, H=H, W=W, K=L.K,
                G=Gn, tiles=len(tiles), source=srcname, raw=raw, plan=plan, model_check=mc,
                mutation=(mut.name if mut else None), predicted=(mut.info if mut else None),
                mut_note=mut_note, split=bool(split), weight_words=len(wt), src_beats=len(src_lines))
    with open(os.path.join(outdir, "plan.json"), "w") as f:
        json.dump(meta, f)
    return meta


def model_check_samples(L, gold, plan, C, n):
    """Compare the python conv model on the golden input with the golden output for sample pixels:
    first / last pixel of the first and the last command (all live lanes)."""
    checked = bad = 0
    picks = []
    for cmd in (plan[0], plan[-1]):
        picks.append((cmd, 0))
        picks.append((cmd, cmd["npix"] - 1))
    seen = set()
    for cmd, pix in picks:
        if (cmd["g"], cmd["ti"], pix) in seen:
            continue
        seen.add((cmd["g"], cmd["ti"], pix))
        y = cmd["ty"] + pix // cmd["tw"]
        x = cmd["tx"] + pix % cmd["tw"]
        for lane in range(12):
            oc = cmd["c0"] + lane
            if oc >= C:
                continue
            checked += 1
            if L.out(oc, y, x) != gold.out(oc, y, x):
                bad += 1
    return dict(checked=checked, bad=bad)


# ------------------------------------------------------------------------------------ golden-level negatives
MUTATIONS = ("wrow", "bias", "shift", "mult", "origin", "srcword", "expect")


def predict(L, gold, cmd_list, C, tiles):
    """Pixels / elements / first mismatch (TB order: command, pixel, lane) of the python model of the
    (possibly mutated) layer against the golden tensor."""
    pix = elem = 0
    first = None
    for ci, (ti, g) in enumerate(cmd_list):
        ty, tx, th, tw, _ = tiles[ti]
        for py in range(th):
            for px in range(tw):
                bad = False
                for lane in range(12):
                    oc = 12 * g + lane
                    if oc >= C:
                        break
                    got = L.out(oc, ty + py, tx + px)
                    exp = gold.out(oc, ty + py, tx + px)
                    if (got & 0xFFFFFFFF) != (exp & 0xFFFFFFFF):
                        elem += 1
                        if not bad:
                            bad = True
                            if first is None:
                                first = (oc, ty + py, tx + px, got, exp)
                if bad:
                    pix += 1
    return dict(pixels=pix, elems=elem, first=first)


def patch_nonzero(L, g, tile, kind):
    """True when the source patch of a command holds a non-zero activation (an all-black patch hides every
    weight / origin / source mutation, so the search skips such commands)."""
    ty, tx, th, tw, _ = tile
    hp = (th - 1) * L.sh + L.kh
    wp = (tw - 1) * L.sw + L.kw
    oy, ox = ty * L.sh - L.pt, tx * L.sw - L.pl
    chans = range(12 * g, min(L.cout, 12 * g + 12)) if kind == DW else range(L.cin)
    for c in chans:
        for y in range(hp):
            for x in range(wp):
                if L.x(c, oy + y, ox + x):
                    return True
    return False


def prepare_mutation(bundle, gctx, gid, case, mut):
    """Find the command and the corruption of a negative control: the first command (preference order: the
    `few` selection, then the default one, then the rest) and the first target in a fixed order for which the
    python model says that the corruption is visible against the golden tensor.  The exact prediction is kept
    in mut.info; the model is restored afterwards."""
    pn = bundle.pmap["nodes"][gid]
    kind = CONVKIND[bundle.rmap["nodes"][gid]["kind"]]
    L = build_layer(gid)
    stensor, _ = source_tensor(bundle, gctx, gid, case)
    attach_source(L, stensor, bundle, gid)
    otensor = gctx.tensor(pn["model"], case, "node_output", pn["name"])
    gold = GoldRef(otensor)
    C = pn["C"]
    tiles = tile_grid(kind, pn["H"], pn["W"])
    Gn = L.G
    K = L.K
    wt = node_weight_words(bundle, gid)
    order = []
    for mode in ("few", "default", "all"):
        for pr in select_pairs(kind, tiles, Gn, mode):
            if pr not in order:
                order.append(pr)
    name = mut.name
    if name == "expect":
        mut.pair = order[0]
        mut.note = "expected value of one element corrupted by +1"
        mut.info = dict(pixels=1, elems=1, first=None)       # first is filled by apply_mutation_expect
        return
    for pair in order[:40]:
        ti0, g0 = pair
        live = min(12, C - 12 * g0)
        cmdl = [pair]
        if name in ("bias", "shift", "mult"):
            for lane in range(live):
                oc = 12 * g0 + lane
                old = (L.bias[oc], L.SH[oc], L.M[oc])
                if name == "bias":
                    L.bias[oc] = old[0] + (1 << 12)
                elif name == "shift":
                    L.SH[oc] = old[1] + 1 if old[1] < 55 else old[1] - 1
                else:
                    L.M[oc] = old[2] ^ (1 << 18)
                pr = predict(L, gold, cmdl, C, tiles)
                L.bias[oc], L.SH[oc], L.M[oc] = old
                if pr["pixels"] >= 1:
                    mut.pair, mut.recipe, mut.info = pair, dict(lane=lane), dict(lane=lane, oc=oc, **pr)
                    mut.note = "%s of lane %d (channel %d) changed" % (name, lane, oc)
                    return
            continue
        if not patch_nonzero(L, g0, tiles[ti0], kind):
            continue
        if name == "wrow":
            terms = L.terms
            for lane in range(live):
                oc = 12 * g0 + lane
                for t in list(range(0, terms, max(1, terms // 7))) + list(range(terms)):
                    kb, rem = divmod(t, 16)
                    bank, byte = divmod(rem, 4)
                    old = L.flat_weight(oc, t)
                    new = (old + 67) if old + 67 <= 127 else old - 67
                    set_flat_weight(L, oc, t, new)
                    pr = predict(L, gold, cmdl, C, tiles)
                    set_flat_weight(L, oc, t, old)
                    if pr["pixels"] >= 1:
                        row = g0 * K + kb
                        widx = row * 48 + lane * 4 + bank
                        w = (wt[widx] & ~(0xFF << (8 * byte))) | ((new & 0xFF) << (8 * byte))
                        mut.pair = pair
                        mut.recipe = dict(word=widx, wordval=w)
                        mut.info = dict(lane=lane, oc=oc, tap=t, row=row, word=widx, old=old, new=new, **pr)
                        mut.note = "weight row %d (group %d k-block %d) lane %d tap %d: %d -> %d" % (
                            row, g0, kb, lane, t, old, new)
                        return
        elif name == "origin":
            for dy, dx in ((0, 1), (1, 0), (1, 1)):
                L.xshift = (dy, dx)
                pr = predict(L, gold, cmdl, C, tiles)
                L.xshift = None
                if pr["pixels"] >= 1:
                    mut.pair, mut.recipe = pair, dict(shift=[dy, dx])
                    mut.info = dict(shift=[dy, dx], **pr)
                    mut.note = "source patch cut at origin (+%d, +%d)" % (dy, dx)
                    return
        elif name == "srcword":
            ty, tx = tiles[ti0][0], tiles[ti0][1]
            cands = []
            for ky in range(L.kh):
                for kx in range(L.kw):
                    y = ty * L.sh + ky - L.pt
                    x = tx * L.sw + kx - L.pl
                    if 0 <= y < L.in_h and 0 <= x < L.in_w:
                        cands.append((y, x))
            cands.sort(key=lambda yx: (abs(yx[0] - ty * L.sh) + abs(yx[1] - tx * L.sw), yx))
            chans = [12 * g0 + l for l in range(live)] if kind == DW else list(range(L.cin))
            for (y, x) in cands:
                for c in chans:
                    old = L.x(c, y, x)
                    new = (1 - old) if L.packed else (old + 64 if old + 64 <= 127 else old - 64)
                    L.poke = (c, y, x, new)
                    pr = predict(L, gold, cmdl, C, tiles)
                    L.poke = None
                    if pr["pixels"] >= 1:
                        mut.pair, mut.recipe = pair, dict(poke=[c, y, x, new])
                        mut.info = dict(poke=[c, y, x, old, new], **pr)
                        mut.note = "source element c=%d y=%d x=%d: %d -> %d" % (c, y, x, old, new)
                        return
        else:
            raise ValueError(name)
    fail("node %d: no visible %s mutation found in %d candidate commands" % (gid, name, min(40, len(order))))


def apply_mutation_cmd(mut, ci, c, p, rel):
    """Command-record mutations (bias / shift / multiplier of the prepared command): only the lane field of the
    command changes; proof and release stay (the canonical checks do not bind them)."""
    if ci != 0 or mut.name not in ("bias", "shift", "mult"):
        return c, p, rel
    lane = mut.recipe["lane"]
    if mut.name == "bias":
        old = G.signed(G.bits(c, 2556 + 32 * lane + 31, 2556 + 32 * lane), 32)
        c = G.setbits(c, 2556 + 32 * lane + 31, 2556 + 32 * lane, (old + (1 << 12)) & 0xFFFFFFFF)
    elif mut.name == "shift":
        old = G.bits(c, 3228 + 6 * lane + 5, 3228 + 6 * lane)
        c = G.setbits(c, 3228 + 6 * lane + 5, 3228 + 6 * lane, old + 1 if old < 55 else old - 1)
    else:
        old = G.bits(c, 2940 + 24 * lane + 23, 2940 + 24 * lane)
        c = G.setbits(c, 2940 + 24 * lane + 23, 2940 + 24 * lane, old ^ (1 << 18))
    if G.command_intrinsic_bad(c):
        fail("mutation %s produced a record the canonical intrinsic check rejects" % mut.name)
    return c, p, rel


def apply_mutation_expect(mut, vals, C, g, ty, tx, th, tw):
    """Corrupt the expected value of lane 0 of pixel 0 of the first command by +1 (judge self-test)."""
    v = vals[0]
    lane = 0
    old = (v >> (32 * lane)) & 0xFFFFFFFF
    new = (old + 1) & 0xFFFFFFFF
    vals = list(vals)
    vals[0] = (v & ~(0xFFFFFFFF << (32 * lane))) | (new << (32 * lane))
    s = lambda x: x - (1 << 32) if x & 0x80000000 else x   # noqa: E731
    mut.info = dict(pixels=1, elems=1, first=(12 * g, ty, tx, s(old), s(new)))
    return vals


# ------------------------------------------------------------------------------------ plan
REP_NODES = {"dense_k1": 2, "dense_k8": 15, "dense_s1": 10, "raw_head": 39, "dw_s1": 14, "dw_s22": 1,
             "dw_s21": 75, "stem_rgb": 0, "stem_gray": 72, "ocr": 82}
PROFILE_REPS = {"DENSE_K1": 2, "DENSE_K8": 15, "DW": 14, "STEM": 0, "OCR": 82}
# variants (id, plusargs, defines, tb tag): run on the representative nodes
VARIANTS = (
    ("sink_rand",   ["+sink=1"], [], ""),
    ("sink_heavy",  ["+sink=2"], [], ""),
    ("sink_burst",  ["+sink=3", "+blo=300", "+bhi=12"], [], ""),
    ("src_rand",    ["+src=1"], [], ""),
    ("wt_rand",     ["+wt=1"], [], ""),
    ("src_heavy",   ["+src=2", "+wtreq=1"], [], ""),
    ("wt_heavy",    ["+wt=2", "+wtreq=2"], [], ""),
    ("src_late",    ["+src=4", "+srcdly=23"], [], ""),
    ("wt_late",     ["+wt=4", "+wtdly=41"], [], ""),
    ("skew_both",   ["+src=1", "+wt=3", "+blo=9", "+bhi=4", "+wtreq=1", "+seed=7"], [], ""),
    ("stress",      ["+sink=1", "+src=1", "+wt=1", "+wtreq=1", "+rq=1", "+ret=1", "+seed=11"], [], ""),
    ("stress_b",    ["+sink=3", "+blo=21", "+bhi=5", "+src=2", "+wt=1", "+rq=1", "+ret=2", "+seed=13"], [], ""),
    ("prefetch",    ["+pf=1"], [], ""),
    ("bulk256",     [], ["BULK256"], "bulk"),
    ("quiescent2",  ["+quiesc=2"], [], ""),
    ("split",       [], [], ""),
)
WIRE_NEG = (
    # (name, plusarg of tb_flow_gold.v, representative node,
    #  signature on Icarus (4-state, the engine of the legacy matrix), signature on Verilator (2-state))
    # QUIESCENT_EXPR is a combinational loop (rq_empty <- effective_kill <- owner_obs_W <- owner_cmd_quiescent <-
    # rq_empty): it locks at X on Icarus (hang at NUM_ACQUIRE) and settles on Verilator (PASS) - both are documented.
    ("quiescent_expr", "+quiesc=1", "dense", r"^GOLD: FAIL watchdog st=12 tc\.phase=2 par\.phase=2 cyc=[0-9]+$", "PASS"),
    ("cand_zero", "+candzero=1", "dense", r"^GOLD: FAIL watchdog st=12 tc\.phase=9 par\.phase=2 cyc=[0-9]+$",
     r"^GOLD: FAIL watchdog st=12 tc\.phase=9 par\.phase=2 cyc=[0-9]+$"),
    ("cand_zero", "+candzero=1", "dw", r"^GOLD: FAIL watchdog st=12 tc\.phase=9 par\.phase=2 cyc=[0-9]+$",
     r"^GOLD: FAIL watchdog st=12 tc\.phase=9 par\.phase=2 cyc=[0-9]+$"),
    ("outphase_const", "+outphase=1", "dense",
     r"^GOLD: FAIL canonical fault cyc=[0-9]+ st=12 tc\.phase=10 hub=0\(code 0\) tcW=1 tcO=0 tc_code=6 "
     r"parW=0 parO=0 par_code=0 ndW=0 ndO=0 nd_code=0 rqW=0 rqO=0 rq_code=0 rqfault=0 maccoh=0$",
     r"^GOLD: FAIL canonical fault cyc=[0-9]+ st=12 tc\.phase=10 hub=0\(code 0\) tcW=1 tcO=0 tc_code=6 "
     r"parW=0 parO=0 par_code=0 ndW=0 ndO=0 nd_code=0 rqW=0 rqO=0 rq_code=0 rqfault=0 maccoh=0$"),
    ("swap_dw_stride", "+swapdw=1", "dw_s21", "DATA", "DATA"),
    ("swap_dw_stride", "+swapdw=1", "dw_s22", "PASS", "PASS"),
)


def main_plan(args):
    bundle = Bundle(args.bundle)
    gctx = GoldenCtx()
    outdir = os.path.abspath(args.out)
    os.makedirs(outdir, exist_ok=True)
    cases = [c for c in args.cases.split(",") if c]
    parts = [x for x in args.parts.split(",") if x]
    sel_default = "all" if args.long else "default"
    only = None
    if args.only:
        only = set(int(x) for x in args.only.split(","))
    jobs = []

    def add(jid, group, gid, case, pairs_mode, plus=(), defines=(), expect="P", mut=None, split=False,
            src_tensor=None, label="", sig="", pairs=None):
        jobs.append(dict(id=jid, group=group, gid=gid, case=case, mode=pairs_mode, plus=list(plus),
                         defines=list(defines), expect=expect, mut=mut, split=split, label=label, sig=sig,
                         pairs=pairs))

    def kind_of(gid):
        return CONVKIND[bundle.rmap["nodes"][gid]["kind"]]

    def has_case(gid, case):
        return bundle.pmap["nodes"][gid]["model"] in CASE_MODELS.get(case, G.MODELS)

    if "nodes" in parts:
        for case in cases:
            for gid in bundle.conv:
                if only is not None and gid not in only:
                    continue
                if not has_case(gid, case):
                    continue
                add("nom.%s.%02d" % (case, gid), "nodes", gid, case, sel_default)
    reps = dict(REP_NODES)
    if "variants" in parts:
        for vid, plus, defines, tag in VARIANTS:
            for rname, gid in sorted(reps.items()):
                if only is not None and gid not in only:
                    continue
                add("var.%s.%s" % (vid, rname), "variants", gid, cases[0], "few", plus=plus, defines=defines,
                    split=(vid == "split"), label=vid)
    if "stress" in parts:
        # every node under random backpressure / skew on every handshake (sink, source, weight, weight request,
        # RQ request, weight retire), default command selection
        for case in cases[:1]:
            for gid in bundle.conv:
                if only is not None and gid not in only:
                    continue
                if has_case(gid, case):
                    add("str.%s.%02d" % (case, gid), "stress", gid, case, sel_default,
                        plus=["+sink=1", "+src=1", "+wt=1", "+wtreq=1", "+rq=1", "+ret=1", "+seed=%d" % (3 + gid)],
                        label="stress")
    if "credit" in parts:
        for prof, gid in PROFILE_REPS.items():
            if only is not None and gid not in only:
                continue
            for lim in range(1, 8):
                add("cred.%s.lim%d" % (prof.lower(), lim), "credit", gid, cases[0], "few",
                    plus=["+rq=2", "+rqlim=%d" % lim, "+sink=5", "+sinkwm=%d" % lim], label="credit%d" % lim)
    if "neg" in parts:
        for rname, gid in sorted(reps.items()):
            if rname not in ("dense_k1", "dw_s1", "stem_rgb", "ocr", "dense_s1", "stem_gray"):
                continue
            if only is not None and gid not in only:
                continue
            for m in MUTATIONS:
                add("neg.%s.%s" % (m, rname), "neg", gid, cases[0], "first", expect="N", mut=m, label=m)
        for wname, wplus, rname, sig_ic, sig_vl in WIRE_NEG:
            gid = reps.get(rname, reps["dense_k1"] if rname == "dense" else reps["dw_s1"] if rname == "dw" else None)
            if only is not None and gid not in only:
                continue
            # a short watchdog: these runs hang by design
            add("wire.%s.%s" % (wname, rname), "wire", gid, cases[0], "few", plus=[wplus, "+wd=2000"],
                expect=("P" if sig_ic == "PASS" else "N"), sig=sig_ic, label=wname)
            if args.engine == "verilator":
                add("wirevl.%s.%s" % (wname, rname), "wirevl", gid, cases[0], "few", plus=[wplus, "+wd=2000"],
                    expect=("P" if sig_vl == "PASS" else "N"), sig=sig_vl, label=wname + "_2state")
    if "xcheck" in parts:
        stress = ["+sink=1", "+src=1", "+wt=1", "+wtreq=1", "+rq=1", "+ret=1", "+seed=11"]
        for rname, gid in sorted(reps.items()):
            if only is not None and gid not in only:
                continue
            # nodes with large weight sets use the BULK256 image so the Icarus half of the check stays short
            add("xchk.nom.%s" % rname, "xcheck", gid, cases[0], "first", label="xcheck",
                defines=(["BULK256"] if rname in ("ocr", "dense_k8") else []))
        for rname in ("dense_k1", "dw_s1", "stem_rgb"):
            gid = reps[rname]
            if only is not None and gid not in only:
                continue
            add("xchk.stress.%s" % rname, "xcheck", gid, cases[0], "first", plus=stress, label="xcheck_stress")
        gid = reps["dense_s1"]
        if only is None or gid in only:
            add("xchk.bulk.dense_s1", "xcheck", gid, cases[0], "first", defines=["BULK256"], label="xcheck_bulk")
    chains = []
    if "chain" in parts:
        for cname, nodes in CHAINS.items():
            chain_check(bundle, nodes)
            chains.append("chain.%s|%s" % (cname, cases[0]))
    # ---- generate
    tsv_lines = []
    total_cmds = 0
    for job in jobs:
        gid = job["gid"]
        kind = kind_of(gid)
        pn = bundle.pmap["nodes"][gid]
        tiles = tile_grid(kind, pn["H"], pn["W"])
        L = build_layer(gid)
        mut = None
        if job["mut"]:
            mut = Mut(job["mut"])
            prepare_mutation(bundle, gctx, gid, job["case"], mut)
            pairs = [mut.pair]
        else:
            pairs = select_pairs(kind, tiles, L.G, job["mode"])
        chunks = chunk_pairs(kind, L, tiles, pairs) if job["mode"] in ("all", "default") else [pairs]
        for k, ch in enumerate(chunks):
            jid = job["id"] if len(chunks) == 1 else "%s.k%02d" % (job["id"], k)
            jd = os.path.join(outdir, jid)
            meta = emit_job(bundle, gctx, gid, job["case"], ch, os.path.join(jd, "vec"), split=job["split"],
                            mut=mut, label=job["label"])
            meta.update(id=jid, group=job["group"], expect=job["expect"], plus=job["plus"],
                        defines=job["defines"], sig=job["sig"], chunk=[k, len(chunks)], mode=job["mode"])
            with open(os.path.join(jd, "plan.json"), "w") as f:
                json.dump(meta, f)
            total_cmds += meta["ncmd"]
            tsv_lines.append("|".join([jid, job["group"], str(gid), job["case"], ",".join(job["defines"]),
                                       " ".join(job["plus"]), job["expect"], str(meta["ncmd"]), str(meta["pixels"])]))
    with open(os.path.join(outdir, "jobs.tsv"), "w") as f:
        f.write("\n".join(tsv_lines) + "\n")
    with open(os.path.join(outdir, "chains.tsv"), "w") as f:
        f.write("\n".join(chains) + ("\n" if chains else ""))
    print("GEN_GOLD: planned %d runs, %d commands in %s" % (len(tsv_lines), total_cmds, outdir))
    return 0

# multi-node chains: the output tensor of every step is assembled from the DUT output (not the golden) and
# becomes the source of the next step; every step is judged against its own golden tensor
CHAINS = {
    "coarse_s5_pw_dw_pw": [13, 14, 15],            # DENSE -> DW -> DENSE, 128 channels on 12x20
    "helmet_stem_dw_pw_dw_pw": [47, 48, 49, 50, 51],   # STEM -> DW(2x2) -> DENSE -> DW(2x2) -> DENSE
    "ocr_stem_dw_pw_dw21_pw": [72, 73, 74, 75, 76],    # STEM(gray) -> DW(2x2) -> DENSE -> DW(2x1) -> DENSE
}


def chain_check(bundle, nodes):
    """Every step must read the previous node as dep_node_a, and the first step must be a conv node."""
    for a, b in zip(nodes, nodes[1:]):
        if bundle.pmap["nodes"][b]["dep_a"] != a:
            fail("chain %r: node %d does not read node %d" % (nodes, b, a))
    for n in nodes:
        if n not in bundle.conv:
            fail("chain node %d is not a conv-like node" % n)


# ------------------------------------------------------------------------------------ output / coverage parse
def s32(v):
    v &= 0xFFFFFFFF
    return v - (1 << 32) if v & 0x80000000 else v


def parse_cov(text):
    """GOLD: COV lines of one run -> dict(ent[4][18], cyc[4][18], arcs{(f,t): n}, cred[8], cred_max, kinds[4], flags{})."""
    cov = dict(ent=[[0] * 18 for _ in range(4)], cyc=[[0] * 18 for _ in range(4)], arcs={}, cred=[0] * 8,
               cred_max=0, cred_checks=0, kinds=[0] * 4, flags={}, par_ent=[0] * 4, par_cyc=[0] * 4, stalls={})
    seen = 0
    for ln in text.splitlines():
        if not ln.startswith("GOLD: COV "):
            continue
        parts = ln[len("GOLD: COV "):].split()
        if parts[0] in ("ent", "cyc"):
            k = int(parts[1].split("=")[1])
            cov[parts[0]][k] = [int(x) for x in parts[2:20]]
            seen += 1
        elif parts[0] == "arcs":
            for t in parts[1:]:
                ft, n = t.split("=")
                f, to = ft.split(">")
                cov["arcs"][(int(f), int(to))] = int(n)
            seen += 1
        elif parts[0] == "cred":
            cov["cred"] = [int(x) for x in parts[1:9]]
            for t in parts[9:]:
                key, val = t.split("=")
                if key == "max":
                    cov["cred_max"] = int(val)
                elif key == "checks":
                    cov["cred_checks"] = int(val)
            seen += 1
        elif parts[0] == "par":
            cov["par_ent"] = [int(x) for x in parts[2:6]]
            cov["par_cyc"] = [int(x) for x in parts[7:11]]
            seen += 1
        elif parts[0] == "stalls":
            for t in parts[1:]:
                key, val = t.split("=")
                cov["stalls"][key] = int(val)
            seen += 1
        elif parts[0] == "kinds":
            cov["kinds"] = [int(x) for x in parts[1:5]]
            for t in parts[5:]:
                key, val = t.split("=")
                cov["flags"][key] = int(val)
            seen += 1
    cov["lines"] = seen
    return cov


RE_PASS = re.compile(r"^GOLD: PASS node=(\d+) cmds=(\d+) checks=(\d+) elems=(\d+) errors=0 cyc=(\d+)$")
RE_FAIL = re.compile(r"^GOLD: FAIL node=(\d+) cmds=(\d+) checks=(\d+) elems=(\d+) errors=(\d+) data_errors=(\d+) "
                     r"rec_errors=(\d+) cred_errors=(\d+) elem_errors=(\d+) "
                     r"first=\((-?\d+),(-?\d+),(-?\d+),(-?\d+),(-?\d+),(-?\d+)\) cyc=(\d+)$")


def dump_judge(meta, dump_lines, gtensor):
    """Second judge: compare the TB dump (every output pixel written: 'cmd pix hex384') with the golden
    tensor.  Returns dict(lines, pix_bad, elem_bad, first, order_ok, tensor) where first is the first
    mismatch in TB order (cmd, pixel, lane) as (c, y, x, got, exp)."""
    plan = meta["plan"]
    C, H, W = meta["C"], meta["H"], meta["W"]
    vals = gtensor.values()
    nl = pix_bad = elem_bad = 0
    first = None
    order_ok = True
    got_t = {}
    want = [(ci, p) for ci, cmd in enumerate(plan) for p in range(cmd["npix"])]
    for line in dump_lines:
        parts = line.split()
        if len(parts) != 3:
            order_ok = False
            continue
        ci, pix, hx = int(parts[0]), int(parts[1]), int(parts[2], 16)
        if nl >= len(want) or want[nl] != (ci, pix):
            order_ok = False
        nl += 1
        cmd = plan[ci]
        y = cmd["ty"] + pix // cmd["tw"]
        x = cmd["tx"] + pix % cmd["tw"]
        bad = False
        for lane in range(12):
            v = s32(hx >> (32 * lane))
            oc = cmd["c0"] + lane
            if oc >= C:
                if v != 0:
                    bad = True
                    elem_bad += 1
                continue
            e = vals[(oc * H + y) * W + x]
            got_t[(oc, y, x)] = v
            if v != e:
                bad = True
                elem_bad += 1
                if first is None:
                    first = (oc, y, x, v, e)
        if bad:
            pix_bad += 1
    return dict(lines=nl, pix_bad=pix_bad, elem_bad=elem_bad, first=first, order_ok=order_ok and nl == len(want),
                tensor=got_t)


def tensor_bytes(got_t, C, H, W, raw):
    """DUT elements -> raw CHW bytes (|i1 or <i4); None when an element is missing."""
    n = C * H * W
    if len(got_t) != n:
        return None
    flat = [0] * n
    for (c, y, x), v in got_t.items():
        flat[(c * H + y) * W + x] = v
    return gio.flat_to_bytes(flat, "<i4" if raw else "|i1")


def judge_text(meta, log_text, rc, dump_lines=None, gtensor=None):
    """Verdict of one run.  Returns dict(ok, msg, verdict, ...).  rc = vvp exit status.
    meta['expect'] is 'P' (must PASS with the pinned counts) or 'N' (must FAIL as documented)."""
    res = dict(id=meta.get("id", "?"), ok=False, msg="", verdict="", rc=rc, expect=meta["expect"],
               group=meta.get("group", ""), node=meta["node"], case=meta["case"], cmds=meta["ncmd"],
               pixels=meta["pixels"], elems=meta["elems"], cyc=0, cov=None, second=None, tensor_ok=None,
               tensor_elems=meta["C"] * meta["H"] * meta["W"], mode=meta.get("mode", ""))
    verdicts = [ln for ln in log_text.splitlines() if ln.startswith("GOLD: PASS") or ln.startswith("GOLD: FAIL")]
    res["cov"] = parse_cov(log_text)
    if len(verdicts) != 1:
        res["msg"] = "NO VERDICT (verdict lines: %d, vvp rc=%s)" % (len(verdicts), rc)
        return res
    line = verdicts[0]
    res["verdict"] = line
    is_pass = line.startswith("GOLD: PASS ")
    if is_pass and rc != 0:
        res["msg"] = "PASS line but vvp rc=%s" % rc
        return res
    if (not is_pass) and rc == 0:
        res["msg"] = "FAIL line but vvp rc=0"
        return res
    mc = meta.get("model_check", {})
    if mc.get("bad", 0):
        res["msg"] = "DATA: golden differs from the python model on %d of %d sample elements" % (mc["bad"], mc["checked"])
        return res
    m = RE_PASS.match(line)
    f = RE_FAIL.match(line)
    # ---- second judge (TB dump against the golden tensor); wiring negatives stop early: no dump to judge
    second = None
    sig0 = meta.get("sig", "")
    wants_dump = meta["expect"] == "P" or bool(meta.get("mutation")) or sig0 == "DATA"
    if dump_lines is not None and gtensor is not None and wants_dump:
        second = dump_judge(meta, dump_lines, gtensor)
        res["second"] = dict(lines=second["lines"], pix_bad=second["pix_bad"], elem_bad=second["elem_bad"],
                             first=second["first"], order_ok=second["order_ok"])
        if second["lines"] != meta["pixels"] or not second["order_ok"]:
            res["msg"] = "dump has %d lines (expected %d) or wrong order" % (second["lines"], meta["pixels"])
            return res
        full = len(meta["plan"]) == meta["G"] * meta["tiles"]
        if full:
            tb = tensor_bytes(second["tensor"], meta["C"], meta["H"], meta["W"], meta["raw"])
            if tb is None:
                res["msg"] = "full-coverage run but the dump does not cover the tensor"
                return res
            mm = gio.first_mismatch(tb, gtensor.data, gtensor.shape, gtensor.dtype)
            res["tensor_ok"] = mm is None
            res["tensor_first"] = None if mm is None else (mm.c, mm.y, mm.x, mm.got, mm.exp)
    if meta["expect"] == "P":
        if not m:
            res["msg"] = "expected PASS, got: %s" % line
            return res
        node, cmds, checks, elems, cyc = [int(x) for x in m.groups()]
        res["cyc"] = cyc
        if (node, cmds, checks, elems) != (meta["node"], meta["ncmd"], meta["pixels"], meta["elems"]):
            res["msg"] = "PASS counts (node, cmds, checks, elems) %r differ from the pinned %r" % (
                (node, cmds, checks, elems), (meta["node"], meta["ncmd"], meta["pixels"], meta["elems"]))
            return res
        if second is not None and (second["pix_bad"] or second["elem_bad"]):
            res["msg"] = "TB says PASS but the dump has %d bad pixels (first %r)" % (second["pix_bad"], second["first"])
            return res
        # a gate that never held a handshake off tested nothing: a variant must have stalled what it gates (every
        # handshake of the all-node stress runs together: a one-pixel node may see no stall on one of them)
        plus = meta.get("plus") or []
        want = {"+sink=": "sink", "+src=": "src", "+wt=": "wt", "+wtreq=": "wtreq"}
        gated = [key for pa in plus for pre, key in want.items()
                 if pa.startswith(pre) and pa[len(pre):] not in ("0", "")]
        stalls = res["cov"]["stalls"]
        if gated and meta.get("group") != "credit":
            if meta.get("group") == "stress":
                if not any(stalls.get(k, 0) > 0 for k in ("sink", "src", "wt", "wtreq", "rq", "ret")):
                    res["msg"] = "stress run stalled nothing (stalls %r): the gates were never exercised" % (stalls,)
                    return res
            else:
                for key in gated:
                    if stalls.get(key, 0) <= 0:
                        res["msg"] = "variant gate %s stalled nothing (stalls %r): it was never exercised" % (key, stalls)
                        return res
        res["ok"] = True
        res["msg"] = "PASS as expected: node %d %s/%s %s %s, %d cmds, %d px, %d elems, %d cyc%s%s" % (
            meta["node"], meta.get("model", "?"), meta.get("name", "?"), meta.get("kind_full", meta.get("kind", "?")),
            meta.get("case", "?"), meta["ncmd"], meta["pixels"], meta["elems"], cyc,
            ", dump judge 0 mismatches" if second is not None else "",
            ", tensor == golden" if res["tensor_ok"] else "")
        return res
    # ---- negative control: must fail exactly as documented
    sig = meta.get("sig", "")
    if meta.get("mutation"):
        if not f:
            res["msg"] = "mutation %s: expected a data FAIL line, got: %s" % (meta["mutation"], line)
            return res
        (node, cmds, checks, elems, errors, data_errors, rec_errors, cred_errors, elem_errors,
         fn, fc, fy, fx, fgot, fexp, cyc) = [int(x) for x in f.groups()]
        pred = meta["predicted"]
        res["cyc"] = cyc
        want_first = pred["first"]
        got_first = (fc, fy, fx, fgot, fexp)
        problems = []
        if data_errors != pred["pixels"]:
            problems.append("data_errors %d != predicted %d" % (data_errors, pred["pixels"]))
        if elem_errors != pred["elems"]:
            problems.append("elem_errors %d != predicted %d" % (elem_errors, pred["elems"]))
        if (rec_errors, cred_errors, errors) != (0, 0, data_errors):
            problems.append("rec/cred/errors %d/%d/%d" % (rec_errors, cred_errors, errors))
        if want_first is not None and got_first != (want_first[0], want_first[1], want_first[2],
                                                    s32(want_first[3]), s32(want_first[4])):
            problems.append("first %r != predicted %r" % (got_first, want_first))
        if fn != meta["node"]:
            problems.append("first mismatch names node %d" % fn)
        if second is not None and meta["mutation"] == "expect":
            # the DUT is right and the corrupted EXPECTED value is what the TB trips over: the dump judge, which
            # compares with the true golden tensor, must see no mismatch at all
            if (second["pix_bad"], second["elem_bad"]) != (0, 0):
                problems.append("dump judge sees %d bad pixels against the true golden tensor" % second["pix_bad"])
        elif second is not None:
            if (second["pix_bad"], second["elem_bad"]) != (data_errors, elem_errors):
                problems.append("dump judge counts %d/%d differ from the TB %d/%d" % (
                    second["pix_bad"], second["elem_bad"], data_errors, elem_errors))
            if second["first"] is not None and second["first"] != got_first:
                problems.append("dump judge first %r differs from the TB first %r" % (second["first"], got_first))
        if problems:
            res["msg"] = "mutation %s not detected as predicted: %s" % (meta["mutation"], "; ".join(problems))
            return res
        res["ok"] = True
        res["msg"] = "FAIL as predicted (%d pixels, %d elements, first %r)" % (data_errors, elem_errors, got_first)
        return res
    if sig == "DATA":
        if not f:
            res["msg"] = "expected a data FAIL line, got: %s" % line
            return res
        (node, cmds, checks, elems, errors, data_errors, rec_errors, cred_errors, elem_errors,
         fn, fc, fy, fx, fgot, fexp, cyc) = [int(x) for x in f.groups()]
        res["cyc"] = cyc
        if data_errors * 2 <= checks or checks != meta["pixels"]:
            res["msg"] = "data FAIL signature needs more than half of the pixels wrong (%d of %d): %s" % (
                data_errors, checks, line)
            return res
        if second is not None and (second["pix_bad"], second["elem_bad"]) != (data_errors, elem_errors):
            res["msg"] = "dump judge counts differ from the TB: %s" % line
            return res
        res["ok"] = True
        res["msg"] = "FAIL as expected (%d of %d pixels wrong)" % (data_errors, checks)
        return res
    if sig and sig != "PASS":
        if re.search(sig, line):
            res["ok"] = True
            res["msg"] = "FAIL as expected"
            return res
        res["msg"] = "expected FAIL signature /%s/, got: %s" % (sig, line)
        return res
    res["msg"] = "negative control without a signature"
    return res


# ------------------------------------------------------------------------------------ job-level CLI
def read_text(path):
    with open(path, "r", errors="replace") as f:
        return f.read()


def xcheck_compare(jd):
    """Same stimulus on Icarus (run_ic.log, got_ic.hex) and Verilator (run.log, got.hex): the GOLD lines (verdict,
    configuration, coverage except the cycle-per-phase table) and the dump must be identical."""
    def gold_lines(path):
        out = []
        for ln in read_text(path).splitlines():
            if ln.startswith("GOLD: ") and not ln.startswith("GOLD: COV cyc"):
                out.append(ln)
        return out
    a = gold_lines(os.path.join(jd, "run.log"))
    b = gold_lines(os.path.join(jd, "run_ic.log"))
    if a != b:
        diff = [(x, y) for x, y in zip(a, b) if x != y][:1]
        return dict(ok=False, msg="GOLD lines differ (%d vs %d lines)%s" % (len(a), len(b), (": %r" % (diff[0],)) if diff else ""))
    da, db = os.path.join(jd, "got.hex"), os.path.join(jd, "got_ic.hex")
    if not (os.path.isfile(da) and os.path.isfile(db)):
        return dict(ok=False, msg="dump missing")
    if read_text(da) != read_text(db):
        return dict(ok=False, msg="dumps differ")
    rca = read_text(os.path.join(jd, "vvp.rc")).split()[0] if os.path.isfile(os.path.join(jd, "vvp.rc")) else "?"
    rcb = read_text(os.path.join(jd, "vvp_ic.rc")).split()[0] if os.path.isfile(os.path.join(jd, "vvp_ic.rc")) else "?"
    if (rca == "0") != (rcb == "0"):
        return dict(ok=False, msg="exit status differs (%s vs %s)" % (rca, rcb))
    return dict(ok=True, msg="%d GOLD lines and %d output pixels equal" % (len(a), len(read_text(da).splitlines())))


def main_judge(args):
    jd = os.path.abspath(args.jobdir)
    meta = json.load(open(os.path.join(jd, "plan.json")))
    log = read_text(os.path.join(jd, "run.log")) if os.path.isfile(os.path.join(jd, "run.log")) else ""
    rcf = os.path.join(jd, "vvp.rc")
    rc = int(read_text(rcf).split()[0]) if os.path.isfile(rcf) else 255
    dump = None
    dp = os.path.join(jd, "got.hex")
    if os.path.isfile(dp):
        dump = read_text(dp).splitlines()
    gctx = GoldenCtx()
    gt = gctx.tensor(meta["model"], meta["case"], "node_output", meta["name"])
    res = judge_text(meta, log, rc, dump, gt)
    if os.path.isfile(os.path.join(jd, "run_ic.log")):
        xc = xcheck_compare(jd)
        res["xcheck"] = xc
        if res["ok"] and not xc["ok"]:
            res["ok"] = False
            res["msg"] = "cross-engine check FAILED: %s" % xc["msg"]
        elif res["ok"]:
            res["msg"] += "; Icarus and Verilator identical (%s)" % xc["msg"]
    ef = os.path.join(jd, "engine.txt")
    res["engine"] = read_text(ef).split()[0] if os.path.isfile(ef) else ""
    if res["engine"] and res["ok"] and meta.get("group") in ("wire", "wirevl"):
        res["msg"] += " [%s]" % res["engine"]
    res["wall"] = None
    wf = os.path.join(jd, "wall.txt")
    if os.path.isfile(wf):
        try:
            res["wall"] = int(read_text(wf).split()[0])
        except ValueError:
            pass
    cv = res.get("cov")
    if cv is not None:
        cv = dict(cv)
        cv["arcs"] = {"%d>%d" % k: v for k, v in cv["arcs"].items()}
        res["cov"] = cv
    with open(os.path.join(jd, "result.json"), "w") as f:
        json.dump(res, f)
    print("%s %s: %s" % ("OK   " if res["ok"] else "ERROR", meta.get("id", "?"), res["msg"]))
    return 0 if res["ok"] else 1


def main_assemble(args):
    """DUT output tensor of a run that executed every command: raw CHW bytes of the node output."""
    jd = os.path.abspath(args.jobdir)
    meta = json.load(open(os.path.join(jd, "plan.json")))
    if len(meta["plan"]) != meta["G"] * meta["tiles"]:
        fail("%s did not run every command (%d of %d)" % (jd, len(meta["plan"]), meta["G"] * meta["tiles"]))
    gctx = GoldenCtx()
    gt = gctx.tensor(meta["model"], meta["case"], "node_output", meta["name"])
    dump = read_text(os.path.join(jd, "got.hex")).splitlines()
    sj = dump_judge(meta, dump, gt)
    tb = tensor_bytes(sj["tensor"], meta["C"], meta["H"], meta["W"], meta["raw"])
    if tb is None or not sj["order_ok"]:
        fail("%s: the dump does not cover the output tensor exactly once" % jd)
    with open(args.file, "wb") as f:
        f.write(tb)
    print("GEN_GOLD: assembled %d bytes (%d,%d,%d) %s -> %s" % (len(tb), meta["C"], meta["H"], meta["W"],
                                                              "<i4" if meta["raw"] else "|i1", args.file))
    return 0


def main_chainstep(args):
    """Vector directory of one chain step: golden source for step 0, the assembled DUT tensor otherwise."""
    bundle = Bundle(args.bundle)
    gctx = GoldenCtx()
    nodes = CHAINS[args.chain]
    chain_check(bundle, nodes)
    step = args.step
    gid = nodes[step]
    outd = os.path.abspath(args.out)
    jd = os.path.join(outd, "s%02d_%d" % (step, gid))
    kind = CONVKIND[bundle.rmap["nodes"][gid]["kind"]]
    pn = bundle.pmap["nodes"][gid]
    tiles = tile_grid(kind, pn["H"], pn["W"])
    L = build_layer(gid)
    pairs = select_pairs(kind, tiles, L.G, "all")
    chunks = chunk_pairs(kind, L, tiles, pairs)
    if len(chunks) != 1:
        fail("chain node %d needs %d runs (capacity)" % (gid, len(chunks)))
    src = None
    if step > 0:
        prev = nodes[step - 1]
        pp = bundle.pmap["nodes"][prev]
        pf = os.path.join(outd, "s%02d_%d" % (step - 1, prev), "tensor.bin")
        if not os.path.isfile(pf):
            fail("chain step %d: %s missing (previous step did not produce its tensor)" % (step, pf))
        data = open(pf, "rb").read()
        src = RawTensor(data, (pp["C"], pp["H"], pp["W"]), "|i1")
    meta = emit_job(bundle, gctx, gid, args.case, pairs, os.path.join(jd, "vec"), src_tensor=src,
                    label="chain:%s:%d" % (args.chain, step))
    meta.update(id="chain.%s.s%02d" % (args.chain, step), group="chain", expect="P", plus=[], defines=[],
                sig="", chunk=[0, 1], mode="all", chain=args.chain, step=step)
    with open(os.path.join(jd, "plan.json"), "w") as f:
        json.dump(meta, f)
    print(jd)
    return 0


# ------------------------------------------------------------------------------------ selfcheck
def main_selfcheck(args):
    """Bundle-level consistency, no simulation, no golden data needed: 70 conv nodes / 3 939 commands,
    own tile grid == record index, bundle weights == shipped rows192 slice, bundle params == record
    numerics == shipped params_g12 groups, canonical mirrors on every record, template == first command."""
    bundle = Bundle(args.bundle)
    checks = errors = 0

    def ok(cond, what):
        nonlocal checks, errors
        checks += 1
        if not cond:
            errors += 1
            if errors <= 12:
                print("  FAIL: %s" % what)

    ok(len(bundle.conv) == CONV_NODES, "70 conv-like nodes")
    ncmd = 0
    kinds = {}
    for gid in bundle.conv:
        pn = bundle.pmap["nodes"][gid]
        rn = bundle.rmap["nodes"][gid]
        kind = CONVKIND[rn["kind"]]
        kinds[KIND_NAME[kind]] = kinds.get(KIND_NAME[kind], 0) + 1
        L = build_layer(gid)
        tiles = tile_grid(kind, pn["H"], pn["W"])
        ok(len(tiles) == pn["tiles"] and L.G == pn["G"] and L.K == pn["K"], "node %d tile/G/K" % gid)
        # the default selection always holds first/last tile x first/last group; `all` is T*G commands
        sel = select_pairs(kind, tiles, L.G, "default")
        corners = {(0, 0), (0, L.G - 1), (len(tiles) - 1, 0), (len(tiles) - 1, L.G - 1)}
        ok(corners <= set(sel), "node %d: default selection holds the four corner commands" % gid)
        ok(len(select_pairs(kind, tiles, L.G, "all")) == len(tiles) * L.G, "node %d: `all` is T*G commands" % gid)
        ok(pn["weight_rows"] == L.G * L.K, "node %d weight rows" % gid)
        wt_b = node_weight_words(bundle, gid)
        model, idx, node = GR.select_node(gid)
        wt_s, glanes = GR.shipped_assets(node, L)
        ok(wt_b == wt_s, "node %d: bundle weight rows == shipped rows192 slice" % gid)
        c0 = bundle.template(gid, "cmd")
        p0 = bundle.template(gid, "proof")
        ok(bundle.records(gid, 0, 0)[0] == c0 and bundle.records(gid, 0, 0)[1] == p0,
           "node %d: record template == command (group 0, tile 0)" % gid)
        for g in range(L.G):
            b_bias, b_mult, b_shift = group_params_bundle(bundle, gid, g)
            s_bias, s_mult, s_shift = glanes(g)
            ok((b_bias, b_mult, b_shift) == (list(s_bias), list(s_mult), list(s_shift)),
               "node %d group %d: bundle params_g12 == shipped params_g12" % (gid, g))
            live = max(0, min(12, pn["C"] - 12 * g))
            for ti, t in enumerate(tiles):
                c, p, rel, line = bundle.records(gid, g, ti)
                ncmd += 1
                ix = bundle.idx[line]
                ok(ix == (gid, g, ti, t[0], t[1], t[2], t[3], 1 if t[4] else 0),
                   "node %d g%d tile %d: index entry == own tile grid" % (gid, g, ti))
                ok(records_ok(c, p, rel), "node %d g%d tile %d: canonical mirrors" % (gid, g, ti))
                rb, rm, rs, rr = lane_params(c)
                want_b = [b_bias[l] if l < live else 0 for l in range(12)]
                want_m = [b_mult[l] if (l < live and L.fmt == 0) else 0 for l in range(12)]
                want_s = [b_shift[l] if (l < live and L.fmt == 0) else 0 for l in range(12)]
                ok((rb, rm, rs) == (want_b, want_m, want_s),
                   "node %d g%d tile %d: record numerics == bundle params_g12" % (gid, g, ti))
                ok(G.bits(c, 1723, 1714) == g * L.K and G.bits(c, 1713, 1704) == L.G * L.K,
                   "node %d g%d: weight_row_base / weight_rows" % (gid, g))
    ok(ncmd == TOTAL_COMMANDS, "3939 commands (got %d)" % ncmd)
    print("GEN_GOLD selfcheck: %s checks=%d errors=%d nodes=%d commands=%d kinds=%s"
          % ("PASS" if errors == 0 else "FAIL", checks, errors, len(bundle.conv), ncmd,
             ",".join("%s:%d" % kv for kv in sorted(kinds.items()))))
    return 0 if errors == 0 else 1


def main_precheck(args):
    """Golden data (and, when given, the bundle) present?  Exit 3 (BLOCKED) when not."""
    try:
        GoldenCtx()
        if args.bundle:
            Bundle(args.bundle)
    except Blocked as e:
        print("BLOCKED: %s" % e)
        return 3
    print("GEN_GOLD: precheck ok (golden manifest SHA-256 matches%s)" % (", bundle present" if args.bundle else ""))
    return 0


# ------------------------------------------------------------------------------------ summary
def load_results(outdir):
    out = []
    tsv = os.path.join(outdir, "jobs.tsv")
    ids = []
    if os.path.isfile(tsv):
        for ln in read_text(tsv).splitlines():
            if ln.strip():
                ids.append(ln.split("|")[0])
    for jid in ids:
        rf = os.path.join(outdir, jid, "result.json")
        if os.path.isfile(rf):
            out.append(json.load(open(rf)))
        else:
            out.append(dict(id=jid, ok=False, msg="NO RESULT (the run did not finish or was not judged)",
                            group="?", expect="?", node=-1, case="?", cmds=0, pixels=0, elems=0, cyc=0, cov=None,
                            wall=None))
    return ids, out


def add_cov(acc, cov):
    if not cov:
        return
    for k in range(4):
        for p in range(18):
            acc["ent"][k][p] += cov["ent"][k][p]
            acc["cyc"][k][p] += cov["cyc"][k][p]
    for key, v in cov["arcs"].items():
        if isinstance(key, str):
            a, b = key.split(">")
            key = (int(a), int(b))
        acc["arcs"][key] = acc["arcs"].get(key, 0) + v
    for lvl in range(8):
        acc["cred"][lvl] += cov["cred"][lvl]
    acc["kinds"] = [a + b for a, b in zip(acc["kinds"], cov["kinds"])]
    for key, v in cov["flags"].items():
        acc["flags"][key] = acc["flags"].get(key, 0) + v


def main_summary(args):
    outdir = os.path.abspath(args.out)
    ids, results = load_results(outdir)
    parts = [x for x in args.parts.split(",") if x]
    cases = [c for c in args.cases.split(",") if c]
    groups = {}
    for r in results:
        g = groups.setdefault(r["group"], dict(n=0, ok=0, wall=0, cmds=0, pix=0, cyc=0))
        g["n"] += 1
        g["ok"] += 1 if r["ok"] else 0
        g["wall"] += r.get("wall") or 0
        if r["ok"]:
            g["cmds"] += r["cmds"]
            g["pix"] += r["pixels"]
            g["cyc"] += r.get("cyc") or 0
    errors = sum(1 for r in results if not r["ok"])
    for r in results:
        if not r["ok"]:
            print("ERROR %s: %s" % (r["id"], r["msg"]))
    # chain steps are judged in their own directories
    chain_n = chain_ok = 0
    chain_lines = []
    for cname in CHAINS:
        steps = []
        for st in range(len(CHAINS[cname])):
            gid = CHAINS[cname][st]
            rf = os.path.join(outdir, "chain.%s" % cname, "s%02d_%d" % (st, gid), "result.json")
            if os.path.isfile(rf):
                steps.append(json.load(open(rf)))
        if "chain" in parts:
            chain_n += 1
            good = len(steps) == len(CHAINS[cname]) and all(s["ok"] and s.get("tensor_ok") for s in steps)
            chain_ok += 1 if good else 0
            if not good:
                errors += 1
                print("ERROR chain.%s: %d of %d steps judged, %s" % (cname, len(steps), len(CHAINS[cname]),
                      "; ".join(s["msg"] for s in steps if not s["ok"]) or "a step has no tensor_ok"))
            chain_lines.append("  chain %-26s steps %s -> %s: %d commands, %d pixels, DUT tensors == golden at every step"
                               % (cname, "->".join(str(n) for n in CHAINS[cname]), "PASS" if good else "FAIL",
                                  sum(s["cmds"] for s in steps), sum(s["pixels"] for s in steps)))
    # ---- node sweep verdict
    nodes_ok = {}
    cmds_ok = {}
    per_node = {}
    for r in results:
        if r["group"] == "nodes":
            per_node.setdefault((r["case"], r["node"]), []).append(r)
    full_nodes = {}
    for (case, node), rs in per_node.items():
        if all(x["ok"] for x in rs):           # a node is PASS only when every run (chunk) of it passed
            nodes_ok.setdefault(case, set()).add(node)
            cmds_ok[case] = cmds_ok.get(case, 0) + sum(x["cmds"] for x in rs)
            # whole-tensor coverage: the runs of a node cover every element of its output tensor exactly once
            if all(x.get("mode") == "all" for x in rs):
                if sum(x["elems"] for x in rs) == rs[0]["tensor_elems"]:
                    full_nodes[case] = full_nodes.get(case, 0) + 1
                else:
                    errors += 1
                    print("ERROR nodes %s node %d: %d elements compared, tensor has %d" % (
                        case, node, sum(x["elems"] for x in rs), rs[0]["tensor_elems"]))
    nodes_all = 0
    if "nodes" in parts:
        wanted = {}
        for r in results:
            if r["group"] == "nodes":
                wanted.setdefault(r["case"], set()).add(r["node"])
        for case in cases:
            n = len(nodes_ok.get(case, set()))
            want = len(wanted.get(case, set())) if args.only_nodes else (
                CONV_NODES if case not in CASE_MODELS else len(wanted.get(case, set())))
            print("nodes %s: %d of %d conv nodes PASS golden, %d commands, %d pixels" %
                  (case, n, want, cmds_ok.get(case, 0),
                   sum(r["pixels"] for r in results if r["group"] == "nodes" and r["ok"] and r["case"] == case)))
            if full_nodes.get(case):
                print("nodes %s: %d nodes ran every command: all elements of their golden output tensors compared "
                      "(sum of compared elements == C*H*W)" % (case, full_nodes[case]))
            if n != want or want == 0:
                errors += 1
                print("ERROR nodes %s: %d of %d nodes judged PASS" % (case, n, want))
        nodes_all = len(set().union(*nodes_ok.values())) if nodes_ok else 0
    # ---- coverage over all positive runs
    acc = dict(ent=[[0] * 18 for _ in range(4)], cyc=[[0] * 18 for _ in range(4)], arcs={}, cred=[0] * 8,
               kinds=[0] * 4, flags={})
    for r in results:
        if r["ok"] and r["expect"] == "P":
            add_cov(acc, r.get("cov"))
    cov_ok = True
    prof = ("DENSE", "DW", "STEM", "OCR")
    print("COVERAGE phase entries per profile (all passing runs)")
    print("  %-2s %-24s %8s %8s %8s %8s" % ("ph", "phase", *prof))
    for p in range(18):
        row = [acc["ent"][k][p] for k in range(4)]
        print("  %2d %-24s %8d %8d %8d %8d" % (p, PHASES[p], *row))
    miss = [(PHASES[p], prof[k]) for p in range(18) for k in range(4) if acc["ent"][k][p] == 0]
    arcs_expected = set((p, p + 1) for p in range(17)) | {(17, 0)}
    arcs_seen = set(k for k, v in acc["arcs"].items() if v)
    print("COVERAGE phases: %d of 18 seen, phase x profile cells %d of 72 seen%s" %
          (sum(1 for p in range(18) if any(acc["ent"][k][p] for k in range(4))),
           sum(1 for p in range(18) for k in range(4) if acc["ent"][k][p]),
           ("" if not miss else "; unseen: " + ", ".join("%s/%s" % m for m in miss))))
    print("COVERAGE arcs: %d of %d sequential arcs seen (0>1 ... 17>0); extra arcs: %s" %
          (len(arcs_expected & arcs_seen), len(arcs_expected),
           ", ".join("%d>%d=%d" % (a, b, acc["arcs"][(a, b)]) for (a, b) in sorted(arcs_seen - arcs_expected)) or "none"))
    print("COVERAGE profiles: commands DENSE=%d DW=%d STEM=%d OCR=%d; DENSE_S1=%d STEM_gray=%d OCR_edge8=%d "
          "DW_sh2=%d DW_sw2=%d raw_S32=%d reload=%d reuse=%d" %
          (*acc["kinds"], acc["flags"].get("s1", 0), acc["flags"].get("gray", 0), acc["flags"].get("edge8", 0),
           acc["flags"].get("dwsh2", 0), acc["flags"].get("dwsw2", 0), acc["flags"].get("raw", 0),
           acc["flags"].get("reload", 0), acc["flags"].get("noreload", 0)))
    print("COVERAGE rq credits (cycles per level 0..7): %s" % " ".join(str(x) for x in acc["cred"]))
    # credit sweep: the maximum occupancy reached by every ceiling run
    sweep = {}
    for r in results:
        if r["group"] == "credit" and r["ok"] and r.get("cov"):
            m = re.match(r"cred\.(\w+)\.lim(\d)", r["id"])
            if m:
                sweep.setdefault(m.group(1), {})[int(m.group(2))] = r["cov"]["cred_max"]
    for prof_name in sorted(sweep):
        print("COVERAGE credit sweep %-6s ceiling 1..7 -> max occupancy reached: %s" %
              (prof_name, " ".join(str(sweep[prof_name].get(l, "-")) for l in range(1, 8))))
    for ln in chain_lines:
        print(ln)
    for gname in ("nodes", "stress", "variants", "credit", "chain", "neg", "wire", "wirevl", "xcheck"):
        if gname in groups:
            g = groups[gname]
            print("group %-8s %3d runs, %3d as expected, %6d commands, %8d pixels, %9d cycles, %6ds wall (sum)" %
                  (gname, g["n"], g["ok"], g["cmds"], g["pix"], g["cyc"], g["wall"]))
    # ---- coverage requirements (only when the parts that produce the coverage were run)
    if "nodes" in parts and "variants" in parts and "credit" in parts and miss and not args.only_nodes:
        cov_ok = False
        print("ERROR coverage: phase/profile cells never entered: %s" % ", ".join("%s/%s" % m for m in miss))
    if "credit" in parts and not args.only_nodes:
        if any(acc["cred"][l] == 0 for l in range(8)):
            cov_ok = False
            print("ERROR coverage: RQ credit levels never seen: %s" % [l for l in range(8) if acc["cred"][l] == 0])
        # a ceiling run must reach min(ceiling, M) where M is the occupancy the profile reaches without a ceiling
        # (its natural maximum, set by the spacing of its RQ requests); the K=1 profiles must reach all 7 levels
        for prof_name in PROFILE_REPS:
            row = sweep.get(prof_name.lower(), {})
            natural = row.get(7)
            exp = [min(l, natural) if natural else None for l in range(1, 8)]
            if natural is None or [row.get(l) for l in range(1, 8)] != exp:
                cov_ok = False
                print("ERROR coverage: credit sweep of %s reached %s, expected %s" % (
                    prof_name, [row.get(l) for l in range(1, 8)], exp))
        if not any(sweep.get(p_.lower(), {}).get(7) == 7 for p_ in PROFILE_REPS):
            cov_ok = False
            print("ERROR coverage: no profile reached RQ occupancy 7")
    if not cov_ok:
        errors += 1
    total_cmds = sum(cmds_ok.values())
    if errors == 0 and (nodes_all == CONV_NODES or (args.only_nodes and nodes_all > 0)):
        print("CANONICAL_GOLDEN: PASS nodes=%d commands=%d errors=0" % (nodes_all, total_cmds))
        return 0
    if errors == 0 and "nodes" not in parts:
        print("CANONICAL_GOLDEN: PASS nodes=0 commands=0 errors=0 (parts: %s)" % ",".join(parts))
        return 0
    print("CANONICAL_GOLDEN: FAIL nodes=%d commands=%d errors=%d" % (nodes_all, total_cmds, max(errors, 1)))
    return 1


# ------------------------------------------------------------------------------------ selftest
def main_selftest(args):
    """Self-test of the selection, chunking, parsing and judging logic: no bundle, no golden data, no simulation."""
    import tempfile
    checks = errors = 0

    def ok(cond, what):
        nonlocal checks, errors
        checks += 1
        if not cond:
            errors += 1
            print("  FAIL: %s" % what)

    # tile grid
    ok(len(tile_grid(STEM, 192, 320)) == 480, "stem plane 192x320 -> 480 tiles")
    ok(tile_grid(OCR, 1, 40) == [(0, 0, 1, 16, False), (0, 16, 1, 16, False), (0, 32, 1, 8, True)], "OCR 1x40 grid")
    ok(tile_grid(DENSE, 1, 1) == [(0, 0, 1, 1, False)], "1x1 plane")
    ok(len(tile_grid(DENSE, 48, 80)) == 30 and tile_grid(DENSE, 12, 20)[-1] == (8, 16, 4, 4, False), "12x20 clip")
    # selection
    tiles = tile_grid(DENSE, 48, 80)
    ok(select_pairs(DENSE, tiles, 1, "first") == [(0, 0)], "first")
    ok(select_pairs(DENSE, tiles, 4, "all") == [(t, g) for t in range(30) for g in range(4)], "all is tile-major")
    d = select_pairs(DENSE, tiles, 4, "default")
    ok((0, 0) in d and (0, 3) in d and (29, 0) in d and (29, 3) in d and len(d) <= 18, "default corners")
    ok(select_pairs(DENSE, tile_grid(DENSE, 12, 20), 1, "default") == [(0, 0), (1, 0), (2, 0), (3, 0)], "small node: all")
    sm = tile_grid(DENSE, 12, 20)
    ok(len(select_pairs(DENSE, sm, 11, "default")) <= 18 and (3, 10) in select_pairs(DENSE, sm, 11, "default"), "12x20 G=11")
    fw = select_pairs(DENSE, tiles, 4, "few")
    ok(fw[0] == (0, 0) and fw[-1] == (29, 3) and len(fw) == 3, "few")
    ocr = select_pairs(OCR, tile_grid(OCR, 1, 40), 11, "default")
    ok((2, 0) in ocr and (2, 10) in ocr, "OCR default keeps the odd 1x8 tile of the first and last group")
    try:
        select_pairs(DENSE, tiles, 1, "bogus")
        ok(False, "bad mode accepted")
    except ValueError:
        ok(True, "bad mode rejected")
    # chunking
    L = GoldLayer.__new__(GoldLayer)
    L.cin, L.sh, L.sw, L.kh, L.kw, L.packed = 128, 1, 1, 1, 1, False
    pairs = [(t, 0) for t in range(30)]
    ch = chunk_pairs(DENSE, L, tiles, pairs)
    ok(sum(len(c) for c in ch) == 30 and [p for c in ch for p in c] == pairs, "chunking keeps every command in order")
    ok(all(len(c) <= CAP["ncmd"] for c in ch), "chunk command cap")
    big = [(t, 0) for t in range(480)]
    ch = chunk_pairs(STEM, L, tile_grid(STEM, 192, 320), big)
    ok(len(ch) >= 4 and sum(len(c) for c in ch) == 480 and all(len(c) <= 128 for c in ch), "480 stem tiles need >= 4 runs")
    # hex file round trip
    with tempfile.TemporaryDirectory() as td:
        pth = os.path.join(td, "x.hex")
        with open(pth, "w") as f:
            f.write("%08x\n%08x\n%08x\n" % (1, 0xDEADBEEF, 77))
        hf = HexFile(pth, 32)
        ok(hf.n == 3 and hf.get(1) == 0xDEADBEEF and hf.get(2) == 77, "HexFile seek")
        try:
            hf.get(3)
            ok(False, "HexFile out of range accepted")
        except IndexError:
            ok(True, "HexFile out of range rejected")
    ok(s32(0xFFFFFFFF) == -1 and s32(0x80000000) == -(1 << 31) and s32(5) == 5, "s32")
    # coverage parse
    txt = "\n".join(["GOLD: COV ent k=%d %s" % (k, " ".join(str(k + p) for p in range(18))) for k in range(4)]
                    + ["GOLD: COV cyc k=%d %s" % (k, " ".join("1" for p in range(18))) for k in range(4)]
                    + ["GOLD: COV arcs 0>1=3 17>0=2", "GOLD: COV cred 9 8 7 6 5 4 3 2 max=7 checks=44 errors=0",
                       "GOLD: COV kinds 1 2 3 4 s1=5 gray=6 edge8=7 dwsh2=8 dwsw2=9 raw=10 reload=11 noreload=12"])
    cv = parse_cov(txt)
    ok(cv["ent"][2][5] == 7 and cv["arcs"] == {(0, 1): 3, (17, 0): 2} and cv["cred"][7] == 2 and cv["cred_max"] == 7
       and cv["kinds"] == [1, 2, 3, 4] and cv["flags"]["noreload"] == 12 and cv["lines"] == 11, "parse_cov")
    # dump judge on a tiny tensor: 2 channels (live lanes 0,1), 1x2 plane, one command
    class T(object):
        shape, dtype = (2, 1, 2), "|i1"
        data = bytes([1, 2, 253, 4])

        def values(self):
            return [1, 2, -3, 4]
    meta = dict(id="t", node=5, case="case00", ncmd=1, pixels=2, elems=4, C=2, H=1, W=2, G=1, tiles=1, raw=False,
                expect="P", group="nodes", model_check=dict(checked=4, bad=0), mutation=None, sig="", predicted=None,
                plan=[dict(g=0, ti=0, ty=0, tx=0, th=1, tw=2, c0=0, npix=2)])

    def lane_hex(vals):
        v = 0
        for l, x in enumerate(vals):
            v |= (x & 0xFFFFFFFF) << (32 * l)
        return "%096x" % v
    good = ["0 0 " + lane_hex([1, -3]), "0 1 " + lane_hex([2, 4])]
    dj = dump_judge(meta, good, T())
    ok(dj["pix_bad"] == 0 and dj["elem_bad"] == 0 and dj["order_ok"] and dj["first"] is None, "dump judge: all good")
    ok(tensor_bytes(dj["tensor"], 2, 1, 2, False) == T.data, "tensor_bytes round trip")
    badd = ["0 0 " + lane_hex([1, -3]), "0 1 " + lane_hex([9, 5])]
    dj = dump_judge(meta, badd, T())
    ok(dj["pix_bad"] == 1 and dj["elem_bad"] == 2 and dj["first"] == (0, 0, 1, 9, 2), "dump judge: first mismatch (c,y,x,got,exp)")
    dj = dump_judge(meta, ["0 1 " + lane_hex([2, 4]), "0 0 " + lane_hex([1, -3])], T())
    ok(not dj["order_ok"], "dump judge: wrong order detected")
    dj = dump_judge(meta, good[:1], T())
    ok(not dj["order_ok"], "dump judge: missing pixel detected")
    dj = dump_judge(meta, ["0 0 " + lane_hex([1, -3]), "0 1 " + lane_hex([2, 4])[:-1] + "1"], T())
    ok(dj["pix_bad"] == 1 and dj["elem_bad"] == 1 and dj["first"] == (0, 0, 1, 1, 2), "dump judge: one bad lane")
    # judge_text, positive
    pas = "GOLD: PASS node=5 cmds=1 checks=2 elems=4 errors=0 cyc=100"

    def J(m, log, rc, dump=None):
        return judge_text(m, log, rc, dump, T() if dump is not None else None)
    ok(J(meta, pas, 0)["ok"], "PASS with the pinned counts")
    ok(not J(meta, pas.replace("cmds=1", "cmds=2"), 0)["ok"], "PASS with a wrong command count is an error")
    ok(not J(meta, pas.replace("checks=2", "checks=1"), 0)["ok"], "PASS with a wrong check count is an error")
    ok(not J(meta, pas, 1)["ok"], "PASS line with rc 1 is an error")
    ok(not J(meta, "nothing", 1)["ok"] and "NO VERDICT" in J(meta, "nothing", 1)["msg"], "no verdict")
    ok(not J(meta, pas + "\n" + pas, 0)["ok"], "two verdict lines are not a verdict")
    ok(not J(meta, "GOLD: FAIL watchdog st=12 tc.phase=9 par.phase=2 cyc=5", 1)["ok"], "positive run that fails")
    ok(J(meta, pas, 0, good)["ok"], "PASS confirmed by the dump judge")
    ok(not J(meta, pas, 0, badd)["ok"], "TB PASS but the dump has bad pixels")
    ok(not J(dict(meta, model_check=dict(checked=4, bad=1)), pas, 0)["ok"], "golden != python model blocks the verdict")
    # a backpressure variant that never stalled anything tested nothing
    cov_txt = "\n".join(["GOLD: COV stalls sink=%d src=%d wt=%d wtreq=%d rq=%d ret=%d"])
    vm = dict(meta, plus=["+sink=1"], group="variants")
    ok(not J(vm, pas + "\n" + cov_txt % (0, 0, 0, 0, 0, 0), 0)["ok"], "variant +sink=1 without any sink stall is an error")
    ok(J(vm, pas + "\n" + cov_txt % (7, 0, 0, 0, 0, 0), 0)["ok"], "variant +sink=1 with sink stalls passes")
    ok(not J(dict(vm, plus=["+src=4", "+srcdly=9"]), pas + "\n" + cov_txt % (7, 0, 0, 0, 0, 0), 0)["ok"], "variant +src=4 needs source stalls")
    ok(J(dict(vm, plus=["+sink=0"]), pas + "\n" + cov_txt % (0, 0, 0, 0, 0, 0), 0)["ok"], "mode 0 needs no stall")
    sm = dict(vm, plus=["+sink=1", "+src=1", "+wt=1", "+wtreq=1", "+rq=1", "+ret=1"], group="stress")
    ok(J(sm, pas + "\n" + cov_txt % (0, 3, 0, 0, 0, 0), 0)["ok"], "stress run: one stalling handshake is enough")
    ok(not J(sm, pas + "\n" + cov_txt % (0, 0, 0, 0, 0, 0), 0)["ok"], "stress run without any stall is an error")
    ok(J(dict(vm, plus=["+sink=5", "+sinkwm=3"], group="credit"), pas + "\n" + cov_txt % (0, 0, 0, 0, 0, 0), 0)["ok"],
       "credit runs are judged by their occupancy, not by stalls")
    # judge_text, mutation negative
    mm = dict(meta, expect="N", mutation="bias", predicted=dict(pixels=1, elems=2, first=(0, 0, 1, 9, 2)), plan=meta["plan"])
    fl = "GOLD: FAIL node=5 cmds=1 checks=2 elems=4 errors=1 data_errors=1 rec_errors=0 cred_errors=0 elem_errors=2 first=(5,0,0,1,9,2) cyc=100"
    ok(J(mm, fl, 1)["ok"], "mutation detected exactly as predicted")
    ok(J(mm, fl, 1, badd)["ok"], "mutation prediction confirmed by the dump judge")
    ok(not J(mm, fl.replace("elem_errors=2", "elem_errors=3"), 1)["ok"], "wrong element count rejected")
    ok(not J(mm, fl.replace("first=(5,0,0,1,9,2)", "first=(5,0,0,2,9,2)"), 1)["ok"], "wrong first mismatch rejected")
    ok(not J(mm, pas, 0)["ok"], "mutation that passes is an error")
    ok(not J(mm, fl.replace("rec_errors=0", "rec_errors=1"), 1)["ok"], "record errors in a data mutation rejected")
    # judge_text, wiring negatives
    wm = dict(meta, expect="N", mutation=None, sig=r"^GOLD: FAIL watchdog st=12 tc\.phase=9 par\.phase=2 cyc=[0-9]+$")
    ok(J(wm, "GOLD: FAIL watchdog st=12 tc.phase=9 par.phase=2 cyc=30001", 1)["ok"], "wiring signature accepted")
    ok(not J(wm, "GOLD: FAIL watchdog st=12 tc.phase=2 par.phase=2 cyc=30001", 1)["ok"], "wrong wiring signature rejected")
    ok(not J(wm, pas, 0)["ok"], "wiring negative that passes is an error")
    dm = dict(meta, expect="N", mutation=None, sig="DATA")
    fl2 = fl.replace("errors=1 data_errors=1", "errors=2 data_errors=2").replace("elem_errors=2", "elem_errors=4")
    ok(J(dm, fl2, 1)["ok"], "DATA negative accepted when most pixels are wrong")
    ok(not J(dm, fl, 1)["ok"], "DATA negative rejected when only half of the pixels are wrong")
    ok(not J(dm, "GOLD: FAIL watchdog st=12 tc.phase=9 par.phase=2 cyc=5", 1)["ok"], "DATA negative without data errors rejected")
    # expect mutation: the DUT is right, the corrupted expected value is what the TB reports
    em = dict(meta, expect="N", mutation="expect", predicted=dict(pixels=1, elems=1, first=(0, 0, 1, 4, 5)))
    fe = "GOLD: FAIL node=5 cmds=1 checks=2 elems=4 errors=1 data_errors=1 rec_errors=0 cred_errors=0 elem_errors=1 first=(5,0,0,1,4,5) cyc=100"
    ok(J(em, fe, 1, good)["ok"], "expect mutation: TB trips over the corrupted expected value, dump judge sees no mismatch")
    ok(not J(em, fe, 1, badd)["ok"], "expect mutation: a wrong DUT output is not hidden by the corrupted expectation")
    # a wiring negative stops early: its partial dump must not be judged
    ok(J(wm, "GOLD: FAIL watchdog st=12 tc.phase=9 par.phase=2 cyc=30001", 1, good[:1])["ok"], "wiring negative with a partial dump")
    # expect mutation value formatting
    mu = Mut("expect")
    vals = apply_mutation_expect(mu, [lane_int for lane_int in (0x000000FF, 5)], 12, 1, 8, 16, 8, 16)
    ok((vals[0] & 0xFFFFFFFF) == 0x100 and mu.info["first"] == (12, 8, 16, 255, 256), "expect mutation: +1 on lane 0")
    for cname, nodes in CHAINS.items():
        ok(len(nodes) >= 3 and nodes == sorted(nodes), "chain %s well formed" % cname)
    # summary: verdict, chunked nodes, missing results, whole-tensor element accounting
    import contextlib
    import io

    def run_summary(rows, parts="nodes", cases="case00"):
        """rows: list of (id, group, node, case, ok, elems, tensor_elems, mode); returns (rc, text)."""
        with tempfile.TemporaryDirectory() as td:
            with open(os.path.join(td, "jobs.tsv"), "w") as f:
                f.write("\n".join("%s|%s|%d|%s|||P|1|1" % (r[0], r[1], r[2], r[3]) for r in rows) + "\n")
            for (jid, grp, node, case, good, elems, telems, mode) in rows:
                if good is None:
                    continue                                   # no result.json: the run never finished
                os.makedirs(os.path.join(td, jid))
                cv = dict(ent=[[1] * 18 for _ in range(4)], cyc=[[1] * 18 for _ in range(4)], arcs={},
                          cred=[1] * 8, cred_max=7, kinds=[1, 1, 1, 1], flags={})
                with open(os.path.join(td, jid, "result.json"), "w") as f:
                    json.dump(dict(id=jid, ok=good, msg="x", group=grp, expect="P", node=node, case=case, cmds=2,
                                   pixels=4, elems=elems, cyc=5, cov=cv, wall=1, tensor_elems=telems, mode=mode), f)
            ns = argparse.Namespace(out=td, parts=parts, cases=cases, only_nodes=True)
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = main_summary(ns)
            return rc, buf.getvalue()
    rc, txt = run_summary([("a", "nodes", 3, "case00", True, 48, 48, "default"), ("b", "nodes", 4, "case00", True, 48, 48, "default")])
    ok(rc == 0 and txt.strip().endswith("CANONICAL_GOLDEN: PASS nodes=2 commands=4 errors=0"), "summary: all nodes pass")
    rc, txt = run_summary([("a", "nodes", 3, "case00", True, 48, 48, "default"), ("b", "nodes", 4, "case00", False, 48, 48, "default")])
    ok(rc == 1 and "CANONICAL_GOLDEN: FAIL" in txt, "summary: one failing node fails the verdict")
    rc, txt = run_summary([("a", "nodes", 3, "case00", True, 48, 48, "default"), ("b", "nodes", 4, "case00", None, 0, 0, "default")])
    ok(rc == 1 and "NO RESULT" in txt, "summary: a run without result is an error")
    rc, txt = run_summary([("a.k00", "nodes", 3, "case00", True, 24, 48, "all"), ("a.k01", "nodes", 3, "case00", False, 24, 48, "all")])
    ok(rc == 1 and "nodes=0" in txt, "summary: a node with one failing chunk is not counted")
    rc, txt = run_summary([("a.k00", "nodes", 3, "case00", True, 24, 48, "all"), ("a.k01", "nodes", 3, "case00", True, 24, 48, "all")])
    ok(rc == 0 and "every command" in txt, "summary: chunks that cover the whole tensor")
    rc, txt = run_summary([("a.k00", "nodes", 3, "case00", True, 24, 48, "all"), ("a.k01", "nodes", 3, "case00", True, 12, 48, "all")])
    ok(rc == 1 and "elements compared" in txt, "summary: chunks that miss part of the tensor are an error")
    print("GEN_GOLD selftest: %s checks=%d errors=%d" % ("PASS" if errors == 0 else "FAIL", checks, errors))
    return 0 if errors == 0 else 1


# ------------------------------------------------------------------------------------ main
def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd")
    p = sub.add_parser("selfcheck")
    p.add_argument("bundle")
    p = sub.add_parser("precheck")
    p.add_argument("bundle", nargs="?", default="")
    p = sub.add_parser("plan")
    p.add_argument("bundle")
    p.add_argument("out")
    p.add_argument("--cases", default="case00,case01")
    p.add_argument("--parts", default="nodes,variants,credit,chain,neg,xcheck,stress")
    p.add_argument("--long", action="store_true", help="every command of every node (3 939 commands)")
    p.add_argument("--only", default="", help="comma list of node ids (debug)")
    p.add_argument("--engine", default="verilator", choices=("verilator", "icarus"))
    p = sub.add_parser("judge")
    p.add_argument("jobdir")
    p = sub.add_parser("assemble")
    p.add_argument("jobdir")
    p.add_argument("file")
    p = sub.add_parser("chainstep")
    p.add_argument("bundle")
    p.add_argument("out")
    p.add_argument("chain")
    p.add_argument("step", type=int)
    p.add_argument("--case", default="case00")
    p = sub.add_parser("chainnodes")
    p.add_argument("chain")
    p = sub.add_parser("summary")
    p.add_argument("out")
    p.add_argument("--cases", default="case00,case01")
    p.add_argument("--parts", default="nodes,variants,credit,chain,neg")
    p.add_argument("--only-nodes", action="store_true", help="debug runs restricted to some nodes")
    sub.add_parser("selftest")
    args = ap.parse_args(argv[1:])
    if args.cmd is None:
        ap.print_help()
        return 2
    try:
        if args.cmd == "selftest":
            return main_selftest(args)
        if args.cmd == "chainnodes":
            print(" ".join(str(n) for n in CHAINS[args.chain]))
            return 0
        return {"selfcheck": main_selfcheck, "precheck": main_precheck, "plan": main_plan, "judge": main_judge,
                "assemble": main_assemble, "chainstep": main_chainstep, "summary": main_summary}[args.cmd](args)
    except Blocked as e:
        print("BLOCKED: %s" % e)
        return 3


if __name__ == "__main__":
    sys.exit(main(sys.argv))
