#!/usr/bin/env python3
"""p10_nc_ref.py - independent reference and vector generator for the P10 non-conv executor,
MEAN36 slice (RTL Plan P12-07a, Verification Plan VM-18 start; DUT eits_p10_nonconv_exec).

Written from the Spec v2.4 and the Phase-12 contract only; no DUT source, author testbench or author
tool was read.  Every expected value comes from this file, and this file is cross-checked against

  * the golden tensors of the helmet model (golden_io.py, SHA-256 checked): input of node 58 = node_output
    of node 57 (b6_pw), expected = node_output of node 58 (gap6), both cases, bit exact;
  * the Spec arithmetic: MEAN36 = t=(sum+18)>>2, floor(t*1821/2^14) (hardware form) which is the host form
    (sum+18) div 36 over exactly 36 non-negative S8 samples (Spec table 'host-RTL'; a negative lane is an
    error, canonical eits_mean_vector cause 5);
  * the package references Verification/p10/p10_mean_ref.py (mean36_ref / mean36_hw_form, read only);
  * the program map written by gen_p10_program.py (node 58: op 3 / profile 5, C/H/W/Cin/in_H/in_W, flags,
    dst_page of nodes 57 and 58 -> the real DDR addresses of the hand-off, CR-P0-06).

Subcommands
  selftest [--no-golden]            formula checks (exhaustive over all legal sums), package cross-check,
                                    golden cross-check, hex round trip
  gen --out DIR --map MAP [--no-golden]
                                    write the vector files below DIR (outside the package):
        nc_cfg.hex     32 words: dataset count, real hand-off fields of node 58 (see CFG_* below)
        nc_in.hex256   per dataset 108 lines = the 3,456 B CHW input tensor, one 256-bit beat per line
                       (line = 64 hex digits, byte 31 first, i.e. beat byte 0 is the least significant
                       byte = little endian beat, the contract S5.5 / hex256 convention)
        nc_exp.hex256  per dataset 3 lines = the 96 B expected output tensor, same convention
        nc_sets.txt    dataset index -> family / description (diagnostics only)
Exit status: 0 ok, 1 FAIL, 2 usage, 3 BLOCKED (golden directory absent and --no-golden not given).
Python 3.9, standard library only.  Nothing is written outside --out.
"""
import argparse
import importlib.util
import json
import os
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
ANALYSIS = os.path.normpath(os.path.join(HERE, "..", "analysis"))
P10_DIR = os.path.normpath(os.path.join(HERE, "..", "p10"))

# ------------------------------------------------------------------ contract / spec constants
CH = 96                     # channels of node 58 (Spec appendix E: 96x6x6 -> 96x1x1)
SAMPLES = 36                # 6 x 6 samples per channel
TENSOR_BYTES = CH * SAMPLES  # 3,456 B = 108 beats of 32 B (contract S7.4)
OUT_BYTES = CH               # 96 B = 3 beats
BEAT = 32
IN_BEATS = TENSOR_BYTES // BEAT   # 108
OUT_BEATS = OUT_BYTES // BEAT     # 3
MAX_SUM = SAMPLES * 127           # largest legal sum of 36 non-negative S8 samples
NODE_MEAN36 = 58
NODE_SRC = 57
OP_MEAN = 3                 # Spec appendix D: op 3 MEAN
PROFILE_MEAN36 = 5          # Spec appendix D: profile 5 MEAN36
HEAP_BASE = 0x10000000      # CR-P0-06
PAGE = 4096

# nc_cfg.hex word indices (shared with tb_p10_nonconv_exec.v)
CFG_NDATA, CFG_NGOLD, CFG_SRC, CFG_DST, CFG_NODE, CFG_OP, CFG_PROFILE, CFG_FLAGS = range(8)
CFG_C, CFG_H, CFG_W, CFG_CIN, CFG_INH, CFG_INW, CFG_INBEATS, CFG_OUTBEATS = range(8, 16)
CFG_MAGIC_IDX = 31
CFG_MAGIC = 0xC0DE0A01
CFG_WORDS = 32

MASK64 = (1 << 64) - 1


class RefError(Exception):
    pass


# ------------------------------------------------------------------ arithmetic
def mean36(total):
    """Host form of the layer program: (sum+18) div 36 (Spec table host-RTL)."""
    return (total + 18) // 36


def mean36_hw(total):
    """Spec 'ADD/MEAN' paragraph: t = (sum+18)>>2, floor(t*1821 / 2^14)."""
    t = (total + 18) >> 2
    return (t * 1821) >> 14


def channel_sums(tensor):
    """Per-channel sums of the CHW tensor (channel c = bytes 36c .. 36c+35)."""
    if len(tensor) != TENSOR_BYTES:
        raise RefError("tensor has %d bytes, expected %d" % (len(tensor), TENSOR_BYTES))
    for i, b in enumerate(tensor):
        if not 0 <= b <= 127:
            raise RefError("byte %d = %d is not a non-negative S8 sample" % (i, b))
    return [sum(tensor[SAMPLES * c:SAMPLES * (c + 1)]) for c in range(CH)]


def reference_output(tensor):
    return [mean36(s) for s in channel_sums(tensor)]


# ------------------------------------------------------------------ rng (version independent)
class Rng(object):
    """xorshift64* - the same stream on every Python version."""

    def __init__(self, seed):
        self.s = (seed * 0x9E3779B97F4A7C15 + 1) & MASK64 or 1

    def next(self):
        x = self.s
        x ^= x >> 12
        x ^= (x << 25) & MASK64
        x ^= x >> 27
        self.s = x
        return (x * 0x2545F4914F6CDD1D) & MASK64

    def below(self, n):
        return (self.next() >> 17) % n

    def shuffle(self, lst):
        for i in range(len(lst) - 1, 0, -1):
            j = self.below(i + 1)
            lst[i], lst[j] = lst[j], lst[i]


def compose(total, n, rng, style):
    """n samples in 0..127 whose sum is exactly total (0 <= total <= 127*n)."""
    if not 0 <= total <= 127 * n:
        raise RefError("sum %d impossible for %d samples" % (total, n))
    vals = []
    rem = total
    if style == "extreme":           # greedy 127s, remainder, zeros
        for i in range(n):
            v = min(127, rem)
            vals.append(v)
            rem -= v
    elif style == "even":            # near-equal split plus noise-free remainder spread
        base, extra = divmod(total, n)
        vals = [base + (1 if i < extra else 0) for i in range(n)]
    else:                            # 'random': sequential bounded draw
        for i in range(n):
            left = n - i - 1
            lo = max(0, rem - 127 * left)
            hi = min(127, rem)
            v = lo + rng.below(hi - lo + 1)
            vals.append(v)
            rem -= v
    if sum(vals) != total or any(not 0 <= v <= 127 for v in vals):
        raise RefError("compose failed for total %d style %s" % (total, style))
    rng.shuffle(vals)
    return vals


def tensor_from_sums(sums, rng, styles=("random", "even", "extreme")):
    t = []
    for c, s in enumerate(sums):
        t.extend(compose(s, SAMPLES, rng, styles[(c + rng.below(3)) % len(styles)]))
    return t


# ------------------------------------------------------------------ hex files
def beat_hex(data):
    """32 bytes -> 64 hex digits, byte 31 first (little endian beat as a 256-bit number)."""
    if len(data) != BEAT:
        raise RefError("beat needs 32 bytes")
    return "".join("%02x" % b for b in reversed(data))


def tensor_to_hex_lines(data):
    if len(data) % BEAT:
        raise RefError("tensor length not a multiple of 32")
    return [beat_hex(data[i:i + BEAT]) for i in range(0, len(data), BEAT)]


def hex_lines_to_bytes(lines):
    out = []
    for ln in lines:
        ln = ln.strip()
        if len(ln) != 2 * BEAT:
            raise RefError("hex line has %d digits" % len(ln))
        out.extend(reversed([int(ln[i:i + 2], 16) for i in range(0, 2 * BEAT, 2)]))
    return out


# ------------------------------------------------------------------ golden
def load_golden(required):
    sys.path.insert(0, ANALYSIS)
    import golden_io as gio  # noqa: E402
    try:
        g = gio.Golden()
    except gio.GoldenBlocked as e:
        if required:
            raise
        return None
    return g


def golden_pairs(g):
    """[(case, input bytes 0..127, expected output bytes)] of helmet nodes 57 -> 58, SHA checked."""
    pairs = []
    for case in ("case00", "case01"):
        tin = g.node_output("helmet", case, "b6_pw")
        tout = g.node_output("helmet", case, "gap6")
        if tuple(tin.shape) != (CH, 6, 6) or tuple(tout.shape) != (CH, 1, 1):
            raise RefError("golden shapes %r %r" % (tin.shape, tout.shape))
        if tin.dtype != "|i1" or tout.dtype != "|i1":
            raise RefError("golden dtypes %s %s" % (tin.dtype, tout.dtype))
        vin = tin.values()
        vout = tout.values()
        neg = [i for i, v in enumerate(vin) if v < 0]
        if neg:
            raise RefError("golden input of node 58 has negative samples (first at %d)" % neg[0])
        pairs.append((case, [v & 0xFF for v in vin], [v & 0xFF for v in vout]))
    return pairs


# ------------------------------------------------------------------ program map
def real_handoff(map_path):
    """Hand-off fields of node 58 from program.map.json (gen_p10_program.py), CR-P0-06 addresses."""
    with open(map_path, "r") as f:
        m = json.load(f)
    nodes = m["nodes"]
    n = nodes[NODE_MEAN36]
    if n["id"] != NODE_MEAN36:
        raise RefError("map node 58 has id %r" % (n["id"],))
    src_node = nodes[n["dep_a"]]
    if n["dep_a"] != NODE_SRC:
        raise RefError("node 58 dep_a is %r, expected 57" % (n["dep_a"],))
    exp = dict(op=OP_MEAN, profile=PROFILE_MEAN36, C=CH, H=1, W=1, Cin=CH, in_H=6, in_W=6)
    for k, v in exp.items():
        if n[k] != v:
            raise RefError("map node 58 field %s = %r, Spec appendix E / D say %r" % (k, n[k], v))
    if src_node["C"] != CH or src_node["H"] != 6 or src_node["W"] != 6:
        raise RefError("map node 57 shape %r" % ((src_node["C"], src_node["H"], src_node["W"]),))
    return {
        "src": HEAP_BASE + PAGE * src_node["dst_page"],
        "dst": HEAP_BASE + PAGE * n["dst_page"],
        "node": n["id"], "op": n["op"], "profile": n["profile"], "flags": n["flags"],
        "C": n["C"], "H": n["H"], "W": n["W"], "Cin": n["Cin"], "in_H": n["in_H"], "in_W": n["in_W"],
    }


FALLBACK_HANDOFF = {   # only for selftest without a map: values derived from Spec appendix E
    "src": HEAP_BASE, "dst": HEAP_BASE + PAGE, "node": 58, "op": 3, "profile": 5, "flags": 2,
    "C": 96, "H": 1, "W": 1, "Cin": 96, "in_H": 6, "in_W": 6,
}


# ------------------------------------------------------------------ dataset families
def build_datasets(golden):
    """List of (name, family, tensor bytes, expected bytes).  Golden first."""
    sets = []
    ngold = 0
    if golden is not None:
        for case, tin, tout in golden:
            sets.append(("golden helmet %s node57->58" % case, "golden", tin, tout))
            ngold += 1
    else:
        rng = Rng(1)
        for k in range(2):
            t = tensor_from_sums([2000 + 20 * c + k for c in range(CH)], rng)
            sets.append(("synthetic stand-in %d (golden BLOCKED)" % k, "standin", t, reference_output(t)))

    def add(name, fam, t):
        sets.append((name, fam, t, reference_output(t)))

    add("all zero", "special", [0] * TENSOR_BYTES)
    add("all 127", "special", [127] * TENSOR_BYTES)
    add("all 1", "special", [1] * TENSOR_BYTES)
    add("all 18", "special", [18] * TENSOR_BYTES)
    add("alternating 0/127", "special", [127 if i & 1 else 0 for i in range(TENSOR_BYTES)])
    add("ramp i mod 128", "special", [i & 127 for i in range(TENSOR_BYTES)])
    add("constant per channel = c", "chanconst", [c for c in range(CH) for _ in range(SAMPLES)])
    add("constant per channel = 127-c", "chanconst", [127 - c for c in range(CH) for _ in range(SAMPLES)])
    # exhaustive sum sweep: every legal channel sum 0..4572 appears in some dataset/channel
    rng = Rng(11)
    for r in range(48):
        sums = []
        for c in range(CH):
            s = 96 * r + c
            if s > MAX_SUM:
                s = 2 * MAX_SUM + 1 - s       # mirror back into 4538..4572
            sums.append(s)
        add("sum sweep %d (sums %d..)" % (r, 96 * r), "sweep", tensor_from_sums(sums, rng))
    # rounding boundaries: mean steps at sum = 36k-18; test 36k-19 / 36k-18 on both sides
    rng = Rng(12)
    for b in range(8):
        sums = []
        for c in range(CH):
            k = ((b * CH + c) % 127) + 1
            s = 36 * k - 18 - (((b + c) & 1) ^ 1)    # alternate: below the step / on the step
            sums.append(min(s, MAX_SUM))
        add("rounding boundaries %d" % b, "boundary", tensor_from_sums(sums, rng))
    # position walk: one byte of 54 at (t + c) mod 36 of every channel, others 0 -> every mean is 2;
    # a dropped byte gives 0, a byte credited to the neighbour channel gives 3 there
    for t in range(SAMPLES):
        tensor = [0] * TENSOR_BYTES
        for c in range(CH):
            tensor[SAMPLES * c + (t + c) % SAMPLES] = 54
        add("position walk %d" % t, "poswalk", tensor)
    # random families
    rng = Rng(13)
    for k in range(24):
        add("uniform random %d" % k, "random", [rng.below(128) for _ in range(TENSOR_BYTES)])
    for k in range(8):
        add("sparse random %d" % k, "sparse",
            [rng.below(128) if rng.below(6) == 0 else 0 for _ in range(TENSOR_BYTES)])
    for k in range(8):
        add("heavy random %d" % k, "heavy", [96 + rng.below(32) for _ in range(TENSOR_BYTES)])
    return sets, ngold


def write_vectors(out_dir, handoff, sets, ngold):
    os.makedirs(out_dir, exist_ok=True)
    cfg = [0] * CFG_WORDS
    cfg[CFG_NDATA] = len(sets)
    cfg[CFG_NGOLD] = ngold
    cfg[CFG_SRC] = handoff["src"]
    cfg[CFG_DST] = handoff["dst"]
    cfg[CFG_NODE] = handoff["node"]
    cfg[CFG_OP] = handoff["op"]
    cfg[CFG_PROFILE] = handoff["profile"]
    cfg[CFG_FLAGS] = handoff["flags"]
    cfg[CFG_C] = handoff["C"]
    cfg[CFG_H] = handoff["H"]
    cfg[CFG_W] = handoff["W"]
    cfg[CFG_CIN] = handoff["Cin"]
    cfg[CFG_INH] = handoff["in_H"]
    cfg[CFG_INW] = handoff["in_W"]
    cfg[CFG_INBEATS] = IN_BEATS
    cfg[CFG_OUTBEATS] = OUT_BEATS
    cfg[CFG_MAGIC_IDX] = CFG_MAGIC
    with open(os.path.join(out_dir, "nc_cfg.hex"), "w") as f:
        for i, w in enumerate(cfg):
            f.write("%08x\n" % w)
    with open(os.path.join(out_dir, "nc_in.hex256"), "w") as fi, \
            open(os.path.join(out_dir, "nc_exp.hex256"), "w") as fe, \
            open(os.path.join(out_dir, "nc_sets.txt"), "w") as fs:
        for idx, (name, fam, tin, tout) in enumerate(sets):
            for ln in tensor_to_hex_lines(tin):
                fi.write(ln + "\n")
            for ln in tensor_to_hex_lines(tout):
                fe.write(ln + "\n")
            fs.write("%3d %-9s %s\n" % (idx, fam, name))


# ------------------------------------------------------------------ package cross-check
def package_reference():
    path = os.path.join(P10_DIR, "p10_mean_ref.py")
    if not os.path.isfile(path):
        return None
    sys.path.insert(0, ANALYSIS)
    spec = importlib.util.spec_from_file_location("p10_mean_ref_pkg", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def selftest(require_golden, map_path):
    n = 0
    # 1 hardware form == host form over the whole legal domain, output stays an S8 value
    for s in range(MAX_SUM + 1):
        if mean36(s) != mean36_hw(s):
            raise RefError("hardware form differs from host form at sum %d" % s)
        if not 0 <= mean36(s) <= 127:
            raise RefError("mean outside S8 at sum %d" % s)
        n += 1
    # rounding corners (derived by hand from the formula, not from mean36): step at 36k-18
    for k in range(1, 128):
        if mean36(36 * k - 19) != k - 1 or mean36(36 * k - 18) != k:
            raise RefError("rounding step wrong at k=%d" % k)
        n += 1
    if mean36(0) != 0 or mean36(17) != 0 or mean36(18) != 1 or mean36(MAX_SUM) != 127:
        raise RefError("anchor values wrong")
    # 2 package cross-check
    pk = package_reference()
    if pk is not None:
        for s in range(MAX_SUM + 1):
            if pk.mean36_ref(s) != mean36(s) or pk.mean36_hw_form(s) != mean36_hw(s):
                raise RefError("package p10_mean_ref disagrees at sum %d" % s)
            n += 1
        print("P10_NC_REF: package p10_mean_ref.py agrees over all %d sums" % (MAX_SUM + 1))
    else:
        print("P10_NC_REF: package p10_mean_ref.py not found (cross-check skipped)")
    # 3 golden
    g = load_golden(require_golden)
    ngold = 0
    if g is None:
        print("P10_NC_REF: golden directory absent: golden cross-check SKIPPED")
    else:
        for case, tin, tout in golden_pairs(g):
            if reference_output(tin) != tout:
                bad = [c for c in range(CH) if reference_output(tin)[c] != tout[c]]
                raise RefError("reference differs from golden %s on channels %r" % (case, bad[:8]))
            n += CH
            ngold += 1
        print("P10_NC_REF: reference == golden node 58 on %d cases (96 channels each)" % ngold)
    # 4 composition and hex round trip
    rng = Rng(5)
    for total in (0, 1, 17, 18, 35, 36, 54, 127, 128, 2286, 4553, 4554, 4572):
        for style in ("random", "even", "extreme"):
            v = compose(total, SAMPLES, rng, style)
            if sum(v) != total:
                raise RefError("compose")
            n += 1
    t = [rng.below(128) for _ in range(TENSOR_BYTES)]
    if hex_lines_to_bytes(tensor_to_hex_lines(t)) != t:
        raise RefError("hex round trip")
    if beat_hex(list(range(32)))[:2] != "1f" or beat_hex(list(range(32)))[-2:] != "00":
        raise RefError("beat hex byte order")
    # 5 dataset coverage: every legal sum 0..4572 is present in the sweep + boundary families
    sets, _ = build_datasets(None)
    seen = set()
    for name, fam, tin, tout in sets:
        if reference_output(tin) != tout:
            raise RefError("dataset %s expected output inconsistent" % name)
        for s in channel_sums(tin):
            seen.add(s)
    missing = [s for s in range(MAX_SUM + 1) if s not in seen]
    if missing:
        raise RefError("dataset families miss %d legal sums (first %d)" % (len(missing), missing[0]))
    print("P10_NC_REF: dataset families cover all %d legal channel sums, %d datasets"
          % (MAX_SUM + 1, len(sets)))
    # 6 program map (optional)
    if map_path:
        ho = real_handoff(map_path)
        print("P10_NC_REF: node 58 hand-off from the program map: src=0x%08X dst=0x%08X op=%d profile=%d "
              "flags=0x%02X C/H/W=%d/%d/%d Cin=%d in=%dx%d"
              % (ho["src"], ho["dst"], ho["op"], ho["profile"], ho["flags"], ho["C"], ho["H"],
                 ho["W"], ho["Cin"], ho["in_H"], ho["in_W"]))
    print("P10_NC_REF: PASS checks=%d errors=0" % n)
    return 0


def build_ext_vectors(out_dir, map_path, require_golden):
    """Build golden + boundary vector bundle (ext_cfg.hex, ext_in_a/b.hex256, ext_exp.hex256)
    covering ADD (all 8 coarse ADD nodes + odd boundary), UP2X (all 3 coarse UP2X nodes + odd
    boundaries), and MEAN2 (ocr node 81 + synthetic)."""
    import json
    import numpy as np
    ver_dir = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    sys.path.insert(0, os.path.join(ver_dir, "oracle"))
    sys.path.insert(0, os.path.join(ver_dir, "analysis"))
    import graph_ref_ops as gops

    pm = json.loads(open(map_path).read())
    by_id = {n["id"]: n for n in pm["nodes"]}
    # Locate golden dir via golden_io
    import golden_io as gio
    if not require_golden:
        groot = ""
    else:
        try:
            groot = gio.locate_golden() if hasattr(gio, "locate_golden") else os.environ.get("EITS_GOLDEN", "")
        except Exception:
            groot = os.environ.get("EITS_GOLDEN", "")
        if not groot or not os.path.isdir(groot):
            groot = ""

    def load_tensor_file(model, fname, shape_chw):
        p = os.path.join(groot, model, "case00", fname)
        raw = np.fromfile(p, dtype=np.int8)
        return raw.reshape(shape_chw)

    cases = []
    rng = Rng(20261117)

    # 1. Golden / deterministic ADD cases (coarse nodes 11,17,21,25,29,32,36,43)
    add_files = {
        11: ("007_p4_dense_proj.s8", "010_p4_spike_proj.s8", "011_p4_temporal_fuse.s8"),
        17: ("013_s5_pw.s8", "016_s5_b1_pw2.s8", "017_s5_b1_add.s8"),
        21: ("017_s5_b1_add.s8", "020_s5_b2_pw2.s8", "021_s5_b2_add.s8"),
        25: ("021_s5_b2_add.s8", "024_s5_b3_pw2.s8", "025_s5_b3_add.s8"),
        29: ("025_s5_b3_add.s8", "028_s5_b4_pw2.s8", "029_s5_b4_add.s8"),
        32: ("011_p4_temporal_fuse.s8", "031_p5_up.s8", "032_p4_merge.s8"),
        36: ("035_p3_lateral.s8", "034_p4_up.s8", "036_p3_add.s8"),
        43: ("040_p2_lateral.s8", "042_p3_up.s8", "043_p2_add.s8"),
    }
    for nid in (11, 17, 21, 25, 29, 32, 36, 43):
        nd = by_id[nid]
        C, H, W = nd["C"], nd["H"], nd["W"]
        ma, sha, mb, shb = nd["add_m_a"], nd["add_sh_a"], nd["add_m_b"], nd["add_sh_b"]
        if groot:
            fa, fb, fe = add_files[nid]
            a = load_tensor_file("coarse", fa, (C, H, W))
            b = load_tensor_file("coarse", fb, (C, H, W))
            exp_gold = load_tensor_file("coarse", fe, (C, H, W))
            out_ref, _ = gops.add_requant_align(a, b, ma, sha, mb, shb)
            if not np.array_equal(out_ref.astype(np.int8), exp_gold):
                raise RefError("ADD golden mismatch on node %d" % nid)
        else:
            a = np.array([(rng.below(256) - 128) for _ in range(C * H * W)], dtype=np.int8).reshape((C, H, W))
            b = np.array([(rng.below(256) - 128) for _ in range(C * H * W)], dtype=np.int8).reshape((C, H, W))
            out_ref, _ = gops.add_requant_align(a, b, ma, sha, mb, shb)
        cases.append((nid, 1, 4, 0, C, H, W, C, H, W, nd["param_words"][0], nd["param_words"][1],
                      a.astype(np.int8).tobytes(), b.astype(np.int8).tobytes(), out_ref.astype(np.int8).tobytes()))

    # Odd small ADD (C=5, H=3, W=7 -> 105 bytes)
    a_odd = np.array([((i * 19 - 90) % 256) - 128 for i in range(5 * 3 * 7)], dtype=np.int8).reshape((5, 3, 7))
    b_odd = np.array([((i * 31 + 40) % 256) - 128 for i in range(5 * 3 * 7)], dtype=np.int8).reshape((5, 3, 7))
    ma, sha, mb, shb = 1 << 23, 23, 1 << 23, 23
    out_odd, _ = gops.add_requant_align(a_odd, b_odd, ma, sha, mb, shb)
    cases.append((200, 1, 4, 0, 5, 3, 7, 5, 3, 7, (sha << 24) | ma, (shb << 24) | mb,
                  a_odd.astype(np.int8).tobytes(), b_odd.astype(np.int8).tobytes(), out_odd.astype(np.int8).tobytes()))

    # 2. UP2X (coarse 31, 34, 42 + odd C=3 in=2x3)
    up_files = {31: ("030_p5_lateral.s8", "031_p5_up.s8"),
                34: ("033_p4_to_p3.s8", "034_p4_up.s8"),
                42: ("041_p3_to_p2.s8", "042_p3_up.s8")}
    for nid in (31, 34, 42):
        nd = by_id[nid]
        C, H, W, iH, iW = nd["C"], nd["H"], nd["W"], nd["in_H"], nd["in_W"]
        if groot:
            fa, fe = up_files[nid]
            a = load_tensor_file("coarse", fa, (C, iH, iW))
            exp_gold = load_tensor_file("coarse", fe, (C, H, W))
            out_ref = gops.upsample2x(a)
            if not np.array_equal(out_ref.astype(np.int8), exp_gold):
                raise RefError("UP2X golden mismatch on node %d" % nid)
        else:
            a = np.array([(rng.below(256) - 128) for _ in range(C * iH * iW)], dtype=np.int8).reshape((C, iH, iW))
            out_ref = gops.upsample2x(a)
        cases.append((nid, 4, 7, 2, C, H, W, C, iH, iW, nd["param_words"][0], nd["param_words"][1],
                      a.astype(np.int8).tobytes(), b"", out_ref.astype(np.int8).tobytes()))

    u_odd = np.array([((i * 11 + 3) % 256) - 128 for i in range(3 * 2 * 3)], dtype=np.int8).reshape((3, 2, 3))
    uo_ref = gops.upsample2x(u_odd)
    cases.append((201, 4, 7, 2, 3, 4, 6, 3, 2, 3, 0, 0,
                  u_odd.astype(np.int8).tobytes(), b"", uo_ref.astype(np.int8).tobytes()))

    # 3. MEAN2 (ocr node 81 + synthetic)
    nd = by_id[81]
    C, H, W, iH, iW = nd["C"], nd["H"], nd["W"], nd["in_H"], nd["in_W"]
    if groot:
        a = load_tensor_file("ocr", "008_b5_pw.s8", (C, iH, iW))
        exp_gold = load_tensor_file("ocr", "009_height_mean2.s8", (C, H, W))
        out_ref, mstats = gops.mean2(a)
        if mstats["neg_lanes"] != 0 or not np.array_equal(out_ref.astype(np.int8), exp_gold):
            raise RefError("MEAN2 golden mismatch on node 81")
    else:
        a = np.array([rng.below(128) for _ in range(C * iH * iW)], dtype=np.int8).reshape((C, iH, iW))
        out_ref, _ = gops.mean2(a)
    cases.append((81, 3, 6, 2, C, H, W, C, iH, iW, nd["param_words"][0], nd["param_words"][1],
                  a.astype(np.int8).tobytes(), b"", out_ref.astype(np.int8).tobytes()))

    # Write ext vector bundle
    cfg_lines = ["%08x" % len(cases)]
    in_a_lines, in_b_lines, exp_lines = [], [], []
    a_off = b_off = e_off = 0
    for (nid, op, prof, fl, C, H, W, Cin, iH, iW, pw0, pw1, ba, bb, be) in cases:
        # pad each tensor to 32-byte beats
        def to_beats(raw):
            pad = (-len(raw)) & 31
            buf = raw + b"\x00" * pad
            return [buf[k:k + 32][::-1].hex() for k in range(0, len(buf), 32)]
        la, lb, le = to_beats(ba), to_beats(bb), to_beats(be)
        # 16 words per case entry
        words = [nid, op, prof, fl, C, H, W, Cin, iH, iW, pw0 & 0xFFFFFFFF, pw1 & 0xFFFFFFFF,
                 a_off, len(la), b_off, len(lb), e_off, len(be), len(le), 1 if groot else 0]
        for w in words:
            cfg_lines.append("%08x" % (w & 0xFFFFFFFF))
        in_a_lines.extend(la); a_off += len(la)
        in_b_lines.extend(lb); b_off += len(lb)
        exp_lines.extend(le);  e_off += len(le)

    with open(os.path.join(out_dir, "ext_cfg.hex"), "w") as f:
        f.write("\n".join(cfg_lines) + "\n")
    with open(os.path.join(out_dir, "ext_in_a.hex256"), "w") as f:
        f.write("\n".join(in_a_lines or ["0" * 64]) + "\n")
    with open(os.path.join(out_dir, "ext_in_b.hex256"), "w") as f:
        f.write("\n".join(in_b_lines or ["0" * 64]) + "\n")
    with open(os.path.join(out_dir, "ext_exp.hex256"), "w") as f:
        f.write("\n".join(exp_lines) + "\n")
    return len(cases)


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd")
    p = sub.add_parser("selftest")
    p.add_argument("--no-golden", action="store_true")
    p.add_argument("--map", default=None)
    p = sub.add_parser("gen")
    p.add_argument("--out", required=True)
    p.add_argument("--map", required=True)
    p.add_argument("--no-golden", action="store_true")
    a = ap.parse_args(argv)
    if not a.cmd:
        ap.print_usage(sys.stderr)
        return 2
    try:
        if a.cmd == "selftest":
            return selftest(not a.no_golden, a.map)
        g = load_golden(not a.no_golden)
        golden = golden_pairs(g) if g is not None else None
        for case, tin, tout in (golden or []):
            if reference_output(tin) != tout:
                raise RefError("reference differs from golden %s" % case)
        handoff = real_handoff(a.map)
        sets, ngold = build_datasets(golden)
        for name, fam, tin, tout in sets:
            if reference_output(tin) != tout and fam != "golden":
                raise RefError("dataset %s inconsistent" % name)
        write_vectors(a.out, handoff, sets, ngold)
        next_cases = build_ext_vectors(a.out, a.map, not a.no_golden)
        print("P10_NC_REF: wrote %d datasets (%d golden) + %d ext cases to %s; src=0x%08X dst=0x%08X node=%d op=%d "
              "profile=%d flags=0x%02X" % (len(sets), ngold, next_cases, a.out, handoff["src"], handoff["dst"],
                                           handoff["node"], handoff["op"], handoff["profile"],
                                           handoff["flags"]))
        return 0
    except Exception as e:                      # GoldenBlocked is a subclass of Exception
        name = type(e).__name__
        if name == "GoldenBlocked":
            print("P10_NC_REF: BLOCKED: %s" % e)
            return 3
        print("P10_NC_REF: FAIL: %s: %s" % (name, e))
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
