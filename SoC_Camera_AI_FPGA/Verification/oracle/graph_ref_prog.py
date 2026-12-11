#!/usr/bin/env python3
"""graph_ref_prog.py - package inputs of the graph oracle (VN-10): SHA-checked asset access, the
84-node program (layer programs), the parameters of every node from the contract view
(src/model/contract/<model>/params.bin, OIHW weights) or from the packed view
(weights/<model>.rows192.bin + params_g12.bin + coarse.lif_cfg2944.bin) and the packers.

The package is only read.  Every file that is consumed is checked against the SHA-256 lists
that ship with it (src/model/SHA256SUMS.txt, weights/SHA256SUMS.txt); a missing or altered file
is a PackageError (FAIL), never silently ignored.

Packed formats (README_HANDOFF_VI sections 5.1-5.3):
  ROWS192   rows[g*K + k][pe][j] = flat[12g+pe][16k+j]  (int8, 192 B per row, zero padded),
            flat[o][t] = OIHW weights of output channel o with t = (cin, kh, kw) flattened
            (depthwise: t = kh*3 + kw)
  PARAM_G12 per group 36 little-endian u32 = bias[12] (two's complement), M[12], SH[12];
            lanes beyond Cout and the M/SH of raw heads are 0
  LIF_CFG   368 B = 64 x 46 bit little-endian: [23:0] M, [29:24] SH, [45:30] threshold
"""
import hashlib
import json
import os
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import graph_ref_ops as ops          # noqa: E402
import graph_ref_tile as tl          # noqa: E402

np = ops.np

MODELS = ("coarse", "helmet", "plate", "ocr")
NODE_COUNTS = {"coarse": 47, "helmet": 13, "plate": 12, "ocr": 12}
START_NODE = {"coarse": 0, "helmet": 47, "plate": 60, "ocr": 72}   # = JOB_DESC.START_NODE
DEFAULT_ROOT = os.path.normpath(os.path.join(HERE, "..", ".."))

CONV_KINDS = ("STEM", "DW", "DENSE", "DENSE_S1", "OCR")
KIND_OF_CLASS = {
    "stem_3x3": "STEM", "depthwise_3x3": "DW", "pointwise_1x1": "DENSE",
    "dense_1x5_context": "OCR", "head_1x1_raw_s32": "DENSE",
    "spike_projection_1x1_S1": "DENSE_S1", "add_requant_align": "ADD",
    "recurrent_lif": "LIF", "nearest_upsample2x": "UP2X", "mean_fixed_6x6": "MEAN36",
    "height_mean_fixed2": "MEAN2"}
DTYPE_NP = {"|i1": "int8", "|u1": "uint8", "<i2": "int16", "<i4": "int32", "<u4": "uint32"}


class PackageError(Exception):
    """A package input is missing, altered (SHA-256) or inconsistent (FAIL)."""


class Check(object):
    """Counting checker shared by the structural checks, the self-test and the self-check."""

    def __init__(self, say=print, limit=40):
        self.checks = 0
        self.errors = 0
        self.say = say
        self.limit = limit

    def ok(self, cond, what):
        self.checks += 1
        if not cond:
            self.errors += 1
            if self.errors <= self.limit:
                self.say("  FAIL: %s" % what)
            elif self.errors == self.limit + 1:
                self.say("  FAIL: ... further failures not listed")
        return bool(cond)

    def add(self, other):
        self.checks += other.checks
        self.errors += other.errors


# ----------------------------------------------------------------------------- locations
def fpga_root(root=None):
    """Package root (the SoC_Camera_AI_FPGA directory): argument, $EITS_FPGA_ROOT, or the two
    levels above this file."""
    r = root or os.environ.get("EITS_FPGA_ROOT") or DEFAULT_ROOT
    return os.path.abspath(os.path.expanduser(r))


def asset_paths(root, model):
    m = os.path.join(root, "src", "model")
    w = os.path.join(root, "weights")
    return {
        "program": os.path.join(m, "layer_programs", "layer_program_%s.json" % model),
        "graph": os.path.join(m, "contract", model, "graph.json"),
        "index": os.path.join(m, "contract", model, "index.json"),
        "meta": os.path.join(m, "contract", model, "meta.json"),
        "params": os.path.join(m, "contract", model, "params.bin"),
        "rows": os.path.join(w, "%s.rows192.bin" % model),
        "g12": os.path.join(w, "%s.params_g12.bin" % model),
        "lif": os.path.join(w, "%s.lif_cfg2944.bin" % model),
    }


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


class Assets(object):
    """SHA-checked read access to the package inputs.  Files are cached (read once)."""

    def __init__(self, root=None, verify=True):
        self.root = fpga_root(root)
        self.verify = verify
        self._cache = {}
        self._sums = {}
        self.verified = {}              # absolute path -> sha256 (files that passed the check)

    def _sums_for(self, path):
        base = None
        for sub in (os.path.join("src", "model"), "weights"):
            d = os.path.join(self.root, sub)
            if path.startswith(d + os.sep):
                base = d
                break
        if base is None:
            raise PackageError("%s is outside the pinned package areas" % path)
        if base not in self._sums:
            sums = os.path.join(base, "SHA256SUMS.txt")
            if not os.path.isfile(sums):
                raise PackageError("missing %s" % sums)
            table = {}
            with open(sums, "r") as f:
                for line in f:
                    parts = line.split()
                    if len(parts) == 2:
                        table[os.path.normpath(parts[1].lstrip("*"))] = parts[0].lower()
            self._sums[base] = table
        return base, self._sums[base]

    def read(self, path):
        path = os.path.abspath(path)
        if path in self._cache:
            return self._cache[path]
        if not os.path.isfile(path):
            raise PackageError("package file missing: %s" % path)
        with open(path, "rb") as f:
            data = f.read()
        if self.verify:
            base, table = self._sums_for(path)
            rel = os.path.normpath(os.path.relpath(path, base))
            want = table.get(rel)
            if want is None:
                raise PackageError("no pinned SHA-256 for %s in %s/SHA256SUMS.txt" % (rel, base))
            got = sha256_bytes(data)
            if got != want:
                raise PackageError("SHA-256 mismatch: %s: got %s, pinned %s" % (rel, got, want))
            self.verified[path] = got
        self._cache[path] = data
        return data

    def json(self, path):
        return json.loads(self.read(path).decode("utf-8"))


# --------------------------------------------------------------------------------- packers
def pack_rows192(w, cout, terms):
    """OIHW int8 weights -> ROWS192 bytes of one layer (G*K rows of 192 B, zero padded)."""
    g = tl.group_count(cout)
    k = (terms + 15) // 16
    flat = np.zeros((g * 12, k * 16), dtype=np.int8)
    flat[:cout, :terms] = np.asarray(w, dtype=np.int8).reshape(cout, terms)
    rows = flat.reshape(g, 12, k, 16).transpose(0, 2, 1, 3)
    return np.ascontiguousarray(rows).reshape(g * k, 192).tobytes()


def unpack_rows192(blob, cout, terms):
    """ROWS192 bytes -> (flat int8 [cout, terms], padding_is_zero)."""
    g = tl.group_count(cout)
    k = (terms + 15) // 16
    if len(blob) != g * k * 192:
        raise PackageError("rows192 segment %d B, expected %d" % (len(blob), g * k * 192))
    rows = np.frombuffer(blob, dtype=np.int8).reshape(g, k, 12, 16)
    flat = rows.transpose(0, 2, 1, 3).reshape(g * 12, k * 16)
    pad_ok = not (flat[cout:, :].any() or flat[:, terms:].any())
    return flat[:cout, :terms].copy(), pad_ok


def pack_params_g12(bias, mult, shift, cout):
    """PARAM_G12 bytes of one layer; mult/shift None (raw head) -> M = SH = 0."""
    g = tl.group_count(cout)
    out = np.zeros((g, 3, 12), dtype=np.int64)
    b = np.zeros(g * 12, dtype=np.int64)
    b[:cout] = np.asarray(bias, dtype=np.int64)
    out[:, 0, :] = (b & 0xFFFFFFFF).reshape(g, 12)
    if mult is not None:
        m = np.zeros(g * 12, dtype=np.int64)
        s = np.zeros(g * 12, dtype=np.int64)
        m[:cout] = np.asarray(mult, dtype=np.int64)
        s[:cout] = np.asarray(shift, dtype=np.int64)
        out[:, 1, :] = m.reshape(g, 12)
        out[:, 2, :] = s.reshape(g, 12)
    return out.astype("<u4").tobytes()


def unpack_params_g12(blob, cout):
    """PARAM_G12 bytes -> (bias int32 [cout], M uint32 [cout], SH uint8 [cout], padding_is_zero)."""
    g = tl.group_count(cout)
    if len(blob) != g * 144:
        raise PackageError("params_g12 segment %d B, expected %d" % (len(blob), g * 144))
    a = np.frombuffer(blob, dtype="<u4").reshape(g, 3, 12)
    bias = a[:, 0, :].reshape(-1).view("<i4")
    mult = a[:, 1, :].reshape(-1)
    sh = a[:, 2, :].reshape(-1)
    pad_ok = (not (bias[cout:].any() or mult[cout:].any() or sh[cout:].any())) and \
        int(mult.max(initial=0)) <= ops.U24_MAX and int(sh.max(initial=0)) < 64
    return (bias[:cout].astype(np.int32), mult[:cout].astype(np.uint32),
            sh[:cout].astype(np.uint8), bool(pad_ok))


def pack_lif_cfg2944(mult, shift, thr):
    """LIF_CFG2944 bytes: channel i at bit 46*i = {thr[15:0], SH[5:0], M[23:0]}."""
    v = 0
    for i in range(len(mult)):
        rec = (int(mult[i]) & 0xFFFFFF) | ((int(shift[i]) & 0x3F) << 24) | ((int(thr[i]) & 0xFFFF) << 30)
        v |= rec << (46 * i)
    return v.to_bytes((46 * len(mult) + 7) // 8, "little")


def unpack_lif_cfg2944(blob, channels=64):
    """LIF_CFG2944 bytes -> (M int64 [ch], SH int64 [ch], thr int64 [ch] as signed 16 bit)."""
    if len(blob) != (46 * channels + 7) // 8:
        raise PackageError("lif cfg %d B, expected %d" % (len(blob), (46 * channels + 7) // 8))
    v = int.from_bytes(blob, "little")
    m, s, t = [], [], []
    for i in range(channels):
        rec = (v >> (46 * i)) & ((1 << 46) - 1)
        m.append(rec & 0xFFFFFF)
        s.append((rec >> 24) & 0x3F)
        th = (rec >> 30) & 0xFFFF
        t.append(th - 65536 if th & 0x8000 else th)
    return (np.array(m, dtype=np.int64), np.array(s, dtype=np.int64), np.array(t, dtype=np.int64))


# ------------------------------------------------------------------------------------ nodes
class Node(object):
    """One node of a model.  Geometry and shapes come from the layer program; `p` holds the
    parameter arrays (keys: weights bias mult shift | add_ml add_sl add_mr add_sr |
    lif_mc lif_sc lif_thr), selected by the source view (contract or packed)."""

    def __init__(self, model, gid, raw):
        self.model = model
        self.gid = gid
        self.raw = raw
        self.idx = raw["index"]
        self.name = raw["name"]
        self.op = raw["op"]
        self.cls = raw["class"]
        if self.cls not in KIND_OF_CLASS:
            raise PackageError("%s:%s has the unknown class %r" % (model, self.name, self.cls))
        self.kind = KIND_OF_CLASS[self.cls]
        self.inputs = list(raw["inputs"])
        self.in_shape = tuple(raw["in_shape_chw"])
        self.out_shape = tuple(raw["out_shape_chw"])
        self.out_dtype = raw["output_dtype"]
        self.is_conv = self.kind in CONV_KINDS
        self.is_head = self.cls == "head_1x1_raw_s32"
        self.fmt = (1 if self.is_head else 0) if self.is_conv else None
        self.p = {}
        self.dep = []                    # filled by the model: local index of each producer, None = input
        self._tiles = None
        if self.is_conv:
            geo = raw["geometry"]
            self.kh, self.kw = geo["kernel_hw"]
            self.sh, self.sw = geo["stride_hw"]
            self.pt, self.pb, self.pl, self.pr = geo["padding_tblr"]
            self.groups = geo["groups"]
            self.cout = geo["cout"]
            self.cin_g = geo["cin_per_group"]
            self.terms = geo["terms"]
            self.K = geo["k_blocks16"]
            self.G = geo["out_groups12"]
            self.depthwise = self.kind == "DW"
            q = raw["quant"]["requant"]
            self.requant = bool(q["present"])
            self.relu = bool(q.get("relu", False))      # a raw head has no requant block fields
        else:
            self.cout = self.out_shape[0]
            self.requant = False
            self.relu = False
            self.K = self.G = 1

    def __repr__(self):
        return "Node(%d %s:%s %s %s->%s)" % (self.gid, self.model, self.name, self.kind,
                                             self.in_shape, self.out_shape)

    # -- tile / group geometry (Spec R-EX-04)
    @property
    def plane(self):
        return self.out_shape[1], self.out_shape[2]

    @property
    def tiles(self):
        """Tile grid of a conv-like node ([] for ADD/LIF/UP2X/MEAN nodes)."""
        if self._tiles is None:
            self._tiles = tl.tile_grid(self.kind, *self.plane) if self.is_conv else []
        return self._tiles

    @property
    def lane_groups(self):
        """Number of 12-lane groups of the output channels."""
        return tl.group_count(self.out_shape[0])

    def commands(self, order="tile_outer"):
        return tl.iter_commands(self, self.tiles, order) if self.is_conv else iter(())

    @property
    def ncommands(self):
        return len(self.tiles) * self.G if self.is_conv else 0

    def reload_flags(self, order="tile_outer"):
        """Per command (in the given order): does a new source patch have to be loaded first?  With
        tile_outer the number of True entries is the number of patch loads of the node (Spec R-EX-05)."""
        return tl.reload_flags(self.kind, list(self.commands(order)))

    # -- packed views of this node's parameters (what the weight stage carries)
    def rows192(self):
        """ROWS192 bytes of this layer, packed from the OIHW weights (conv-like nodes)."""
        return pack_rows192(self.p["weights"], self.cout, self.terms)

    def params_g12(self):
        """PARAM_G12 bytes of this layer (conv-like nodes)."""
        return pack_params_g12(self.p["bias"], self.p.get("mult"), self.p.get("shift"), self.cout)

    def group_params(self, g):
        """(bias[12], M[12], SH[12]) of group g as python ints, dead lanes 0 (R-EX-03)."""
        seg = np.frombuffer(self.params_g12(), dtype="<u4").reshape(self.G, 3, 12)[g]
        bias = seg[0].view("<i4").astype(np.int64).tolist()
        return bias, seg[1].astype(np.int64).tolist(), seg[2].astype(np.int64).tolist()

    def add_params(self):
        """(M_a, SH_a, M_b, SH_b) of an ADD node (CR-P0-14: branch a = dep_node_a = inputs[0]);
        raises when a leg is not constant per channel."""
        out = []
        for m, s in (("add_ml", "add_sl"), ("add_mr", "add_sr")):
            mm, ss = self.p[m], self.p[s]
            if int(mm.min()) != int(mm.max()) or int(ss.min()) != int(ss.max()):
                raise PackageError("%s:%s ADD leg %s is not constant per channel" % (self.model, self.name, m))
            out += [int(mm[0]), int(ss[0])]
        return tuple(out)

    def add_param_words(self):
        """Parameter-table words 0/1 of an ADD node (CR-P0-14): {2'b0, SH[5:0], M[23:0]} of branch a / b."""
        ma, sa, mb, sb = self.add_params()
        return (ma & 0xFFFFFF) | ((sa & 0x3F) << 24), (mb & 0xFFFFFF) | ((sb & 0x3F) << 24)

    def clone(self):
        n = Node.__new__(Node)
        n.__dict__.update(self.__dict__)
        n.p = dict((k, v.copy()) for k, v in self.p.items())
        n._tiles = None
        return n


def _tensor(blob, ent):
    dt = np.dtype(ent["dtype"])
    shape = tuple(ent["shape"])
    n = int(np.prod(shape)) if shape else 1
    if n * dt.itemsize != ent["nbytes"]:
        raise PackageError("tensor %s: %d x %d B != %d B" % (ent.get("tensor"), n, dt.itemsize, ent["nbytes"]))
    off = ent["params_bin_offset"]
    if off + ent["nbytes"] > len(blob):
        raise PackageError("tensor %s outside params.bin" % ent.get("tensor"))
    a = np.frombuffer(blob, dtype=dt, count=n, offset=off).reshape(shape)
    return a.copy()


def _contract_params(node, blob):
    prm = node.raw.get("params", {})        # UP2X / MEAN nodes carry no parameters
    p = {}
    if node.is_conv:
        p["weights"] = _tensor(blob, prm["weights"])
        p["bias"] = _tensor(blob, prm["bias"])
        if node.requant:
            p["mult"] = _tensor(blob, prm["multipliers"])
            p["shift"] = _tensor(blob, prm["shifts"])
    elif node.kind == "ADD":
        p["add_ml"] = _tensor(blob, prm["left_multipliers"])
        p["add_sl"] = _tensor(blob, prm["left_shifts"])
        p["add_mr"] = _tensor(blob, prm["right_multipliers"])
        p["add_sr"] = _tensor(blob, prm["right_shifts"])
    elif node.kind == "LIF":
        p["lif_mc"] = _tensor(blob, prm["current_multipliers"])
        p["lif_sc"] = _tensor(blob, prm["current_shifts"])
        p["lif_thr"] = _tensor(blob, prm["thresholds"])
    return p


def _leg_arrays(node):
    """ADD leg parameters of the layer program (quant.legs), mapped by input tensor name:
    branch a = inputs[0], branch b = inputs[1].  Returns the four constant per-channel arrays."""
    legs = node.raw["quant"]["legs"]
    by_input = dict((leg["input"], leg) for leg in legs.values())
    arrs = []
    for tname in node.inputs:
        leg = by_input.get(tname)
        if leg is None:
            raise PackageError("%s:%s has no quant leg for input %s" % (node.model, node.name, tname))
        m, s = leg["multiplier"], leg["shift"]
        for ent in (m, s):
            if ent["range"][0] != ent["constant"] or ent["range"][1] != ent["constant"]:
                raise PackageError("%s:%s leg %s is not constant per channel" % (node.model, node.name, tname))
        c = node.out_shape[0]
        arrs += [np.full(c, int(m["constant"]), dtype=np.uint32), np.full(c, int(s["constant"]), dtype=np.uint8)]
    return arrs


def _packed_params(node, assets, paths, lif_cfg):
    """Parameters from the packed weight files (independent of contract/params.bin); ADD legs
    come from the layer program (the packed view has no ADD layout)."""
    p = {}
    pk = node.raw.get("packing", {})
    if node.is_conv:
        r, g12 = pk["rows192"], pk["params_g12"]
        rows = assets.read(paths["rows"])[r["offset_bytes"]:r["offset_bytes"] + r["nbytes"]]
        flat, pad_ok = unpack_rows192(rows, node.cout, node.terms)
        if not pad_ok:
            raise PackageError("%s:%s rows192 padding is not zero" % (node.model, node.name))
        p["weights"] = flat.reshape(node.cout, node.cin_g, node.kh, node.kw)
        seg = assets.read(paths["g12"])[g12["offset_bytes"]:g12["offset_bytes"] + g12["nbytes"]]
        bias, mult, shift, pad_ok = unpack_params_g12(seg, node.cout)
        if not pad_ok:
            raise PackageError("%s:%s params_g12 padding is not zero" % (node.model, node.name))
        p["bias"] = bias
        if node.requant:
            p["mult"], p["shift"] = mult, shift
        elif mult.any() or shift.any():
            raise PackageError("%s:%s raw head carries M/SH in params_g12" % (node.model, node.name))
    elif node.kind == "ADD":
        p["add_ml"], p["add_sl"], p["add_mr"], p["add_sr"] = _leg_arrays(node)
    elif node.kind == "LIF":
        mc, sc, thr = lif_cfg
        p["lif_mc"], p["lif_sc"], p["lif_thr"] = mc.astype(np.uint32), sc.astype(np.uint8), thr.astype(np.int16)
    return p


def build_nodes(model, prog, assets, paths, source="contract"):
    """Node objects of one model with the parameters of the requested source view."""
    if source not in ("contract", "packed"):
        raise ValueError("source must be 'contract' or 'packed'")
    base = START_NODE[model]
    nodes = [Node(model, base + i, raw) for i, raw in enumerate(prog["nodes"])]
    names = dict((n.name, n.idx) for n in nodes)
    for n in nodes:
        n.dep = [None if t == "input" else names.get(t) for t in n.inputs]
    if source == "contract":
        blob = assets.read(paths["params"])
        for n in nodes:
            n.p = _contract_params(n, blob)
    else:
        lif_cfg = None
        if any(n.kind == "LIF" for n in nodes):
            lif_cfg = unpack_lif_cfg2944(assets.read(paths["lif"]))
        for n in nodes:
            n.p = _packed_params(n, assets, paths, lif_cfg)
    return nodes


def compare_params(a_nodes, b_nodes):
    """List of (node name, key, what) differences between two parameter sets of the same model."""
    diffs = []
    for a, b in zip(a_nodes, b_nodes):
        if set(a.p) != set(b.p):
            diffs.append((a.name, "keys", "%s vs %s" % (sorted(a.p), sorted(b.p))))
            continue
        for k in sorted(a.p):
            x, y = a.p[k], b.p[k]
            if x.shape != y.shape or not np.array_equal(x.astype(np.int64), y.astype(np.int64)):
                diffs.append((a.name, k, "differs"))
    return diffs
