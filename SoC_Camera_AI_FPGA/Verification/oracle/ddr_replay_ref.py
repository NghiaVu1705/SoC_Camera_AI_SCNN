#!/usr/bin/env python3
"""ddr_replay_ref.py - DDR access-pattern generator for the coarse-lap replay (Verification Plan, section
'Native UI DDR3 va cau CPU': replay of the coarse/helmet/plate/OCR access pattern through the DDR arbiter).

Python 3.9, standard library only (the optional self-test cross-check against graph_ref.py needs numpy and
prints 'BLOCKED: numpy' for that part when it is missing).  Nothing is written inside the package: the
trace goes to --out, scratch files of the self-test to the system temp directory.

What it produces (one job = one engine job: START_NODE 0/47/60/72 -> coarse/helmet/plate/OCR):
  * the ORDERED request stream the engine masters put on the arbiter clients 2 (read) and 3 (write), grouped
    per node and per command (tile x group), with a per-command compute gap (engine cycles) and the
    dependencies the TB needs (pool double-buffer gate, node barrier);
  * a region table (real P10 byte addresses -> address window of the unmodified ddr3_native_model, which
    only decodes 6 MiB) and the header totals (requests, beats, useful bytes per class) the TB re-counts.

Sources used (all read from the package, nothing from the datapath contract):
  * src/model/layer_programs/layer_program_<model>.json (SHA-256 checked against src/model/SHA256SUMS.txt):
    node graph, shapes, kernel/stride/padding, groups/K, weight/param offsets;
  * Spec v2.4 Appendix D.12 (pool = patch of ONE tile: origin (t_y s_h - pad_top, t_x s_w - pad_left), size
    ((t_h-1)s_h+k_h) x ((t_w-1)s_w+k_w); DW reloads per command, DENSE/STEM/OCR once per tile; padding is not
    read: the loader writes zeros), D.6 (native UI), D.9 (weight stage, record bundle, 32 B beats), D.8/CR-P0-09
    (head record v2), Spec 9.1.1 and RTL Plan 3.12.7 (counting rules: raster 8x16 tile grid, OCR 1x16, beat =
    32 B aligned, a 'native command' = a chain of consecutive beats of at most 8, no reuse between tiles);
  * graph_ref.py (tile grid / command order, self-test only) and cycle_estimate_by_node.json (per node conv
    compute cycles: the stated source of the compute gaps; the Spec per-command formulas are the independent
    cross-check and the fall-back).

Pattern model (all of it is a documented assumption, see --help-model):
  layout chw        tensors CHW, 1 B per S8 sample, 4 KiB pages (CR-P0-06/08); source segment = one row of one
                    channel; channels of one load and rows are visited c-outer, y-inner;
  layout interleaved  HWC (Plan 'xen kenh'): one contiguous span per patch row, writer gathers all groups of a
                    tile and writes the tile row spans; DW reads only the beats that hold its 12 channels;
  coalesce run      consecutive / adjacent / overlapping beats of the segment list are merged into one run (the
                    counting rule that reproduces the Plan table exactly); a run becomes requests of at most
                    --rq-max beats;  coalesce seg  one request per segment (no cross-segment merge);
  writes            1-beat requests with a byte mask (engine contract S2.1), beats of consecutive segments
                    merged in 'run' mode; head record v2 payload (<= 16 beats per request) + 32 B header;
  non-conv nodes    (ADD/UP2X/MEAN/LIF) sequential chunk traffic: chunk = (12-channel group, row band) in CHW,
                    one row band of all channels in HWC; reads = whole channel segments of the band, writes
                    1-beat requests;
  records           per node 41 beats from six section arrays (416/320/352/64/128/32 B stride) at
                    RECORD_BASE, prefetched during the previous node, header 16 beats once per job;
  weights           G*K rows of 192 B (6 beats each) contiguous from the model offset, LIF cfg 368 B;
  params            --params cmd (default, the P12 weight-loader contract): the 144 B record of group g > 0 (5 beats) is
                    fetched before every command (the record template carries g == 0); --params node: all G records
                    once per node (PARAM_CACHE).
Compute gaps: per command, the node total est_conv_cycles of cycle_estimate_by_node.json distributed with the Spec 9.1.1
per-command weights (DENSE T*K+32, head T*K+25, STEM 312/205, OCR 40T+32, DW 216/252 for the full tile); non-conv chunks:
ADD 2 cycles per 12-lane vector, UP2X 3 per output vector, LIF 13.67 per vector, MEAN 1 per input vector.
Self-test (--selftest): geometry of all 84 nodes against graph_ref (tile grid, G/K, commands, patch loads), the Plan 3.12.7
table (exact for coarse/plate and for every HWC number; OCR/helmet CHW within 0.6 %), byte-exact write coverage, element-wise
read coverage, weight/param/record/LIF read addresses, allocator non-overlap, compute model against the cycle JSON, trace
round trip.  Mutation of any of these makes it fail (see the V3 mutation log).

Command line:
    ddr_replay_ref.py --job coarse|helmet|plate|ocr --layout chw|interleaved --out TRACE [--json J] [--table]
                      [--coalesce run|seg] [--rq-max 1..16] [--params cmd|node] [--max-nodes N]
    ddr_replay_ref.py --selftest [--quick]    (exit 0 PASS, 1 FAIL, 3 BLOCKED numpy)
    ddr_replay_ref.py --report OUTDIR         (merge the runs of run_p10_ddr_replay.sh into the REPLAY table)
Trace: text, one 64-bit hex word per line ('//' comments are ignored by $readmemh); word layout in TRACE_LAYOUT.
"""
import argparse
import hashlib
import json
import os
import sys
import tempfile

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))

MODELS = ("coarse", "helmet", "plate", "ocr")
START_NODE = {"coarse": 0, "helmet": 47, "plate": 60, "ocr": 72}
NODE_COUNT = {"coarse": 47, "helmet": 13, "plate": 12, "ocr": 12}
JOB_ID = {"coarse": 0, "helmet": 1, "plate": 2, "ocr": 3}
LAYOUT_ID = {"chw": 0, "interleaved": 1}
COAL_ID = {"run": 0, "seg": 1}

# ---- P10 DDR map (Spec D.5 / table icd-ddr), byte addresses
VFB_BASE = 0x00000000
HEAP_BASE = 0x10000000
HEAP_BYTES = 2 << 20
PAGE = 4096
WSTAGE_BASE = 0x10200000
ROWS_OFF = 0
PARAMS_OFF = 0x5FA00
LIF_OFF = 0x6E140
LIF_BYTES = 368
REC_BASE = 0x10280000
REC_BYTES = 110720
RING_BASE = 0x10300000
RING_BYTES = 1 << 20
CPU_BASE = 0x10440000
CPU_BYTES = 4096
CAM_BASE = 0x20000000

# ---- record bundle layout (Spec D.9): header 512 B, then six section arrays over 84 nodes
REC_HEADER = 512
REC_SECTIONS = (("CMD", 416), ("PROOF", 320), ("RELEASE", 352), ("DESC", 64), ("FRAME", 128), ("META", 32))
REC_NODES = 84

CLS_NAMES = ("REC", "WGT", "PRM", "SRC", "NCR", "TWR", "HWR", "NCW")
CLS_REC, CLS_WGT, CLS_PRM, CLS_SRC, CLS_NCR, CLS_TWR, CLS_HWR, CLS_NCW = range(8)
RD_CLASSES = (CLS_REC, CLS_WGT, CLS_PRM, CLS_SRC, CLS_NCR)
WR_CLASSES = (CLS_TWR, CLS_HWR, CLS_NCW)

KIND_OF_CLASS = {
    "stem_3x3": "STEM", "depthwise_3x3": "DW", "pointwise_1x1": "DENSE", "dense_1x5_context": "OCR",
    "head_1x1_raw_s32": "DENSE", "spike_projection_1x1_S1": "DENSE_S1", "add_requant_align": "ADD",
    "recurrent_lif": "LIF", "nearest_upsample2x": "UP2X", "mean_fixed_6x6": "MEAN36",
    "height_mean_fixed2": "MEAN2"}
CONV_KINDS = ("STEM", "DW", "DENSE", "DENSE_S1", "OCR")
KIND_CODE = {"STEM": 1, "DW": 2, "DENSE": 3, "DENSE_S1": 4, "OCR": 5, "ADD": 6, "UP2X": 7, "MEAN36": 8,
             "MEAN2": 9, "LIF": 10}
TILE_H, TILE_W = 8, 16
LANES = 12

# Plan (RTL Plan 3.12.7 / Spec 9.1.1 table perf-est) numbers used by the self-test as cross-check only.
PLAN = {
    # model: loads, read bytes, write bytes (heads counted as 1 B/element), chw rd/wr beats, chw rd+wr cmds,
    #        hwc rd/wr beats, hwc rd+wr cmds
    "coarse": dict(loads=1919, rbytes=5748067, wbytes=4112640, chw_beats=(384023, 266720), chw_cmds=464884,
                   hwc_beats=(253890, 129000), hwc_cmds=61930 + 20040),
    "plate": dict(loads=188, rbytes=487529, wbytes=384768, chw_beats=(None, None), chw_cmds=19958,
                  hwc_beats=(None, None), hwc_cmds=11667, total_beats=52455, hwc_total_beats=41792),
    "ocr": dict(loads=112, rbytes=147748, wbytes=142240, chw_beats=(None, None), chw_cmds=6666,
                hwc_beats=(None, None), hwc_cmds=5733, total_beats=22887, hwc_total_beats=15598),
    "helmet": dict(loads=77, rbytes=146174, wbytes=115203, chw_beats=(None, None), chw_cmds=3947,
                   hwc_beats=(None, None), hwc_cmds=3846, total_beats=12679, hwc_total_beats=12927),
}
# Spec table icd-models (weight rows, params_g12 bytes) and Spec 9.1.1 non-MAC kernel figures
SPEC_ROWS = {"coarse": 1018, "helmet": 180, "plate": 149, "ocr": 693}
SPEC_PARAMS = {"coarse": 30528, "helmet": 9072, "plate": 7920, "ocr": 11664}
SPEC_ROW_BASE = {"coarse": 0, "helmet": 1018, "plate": 1198, "ocr": 1347}

TRACE_LAYOUT = """\
word 0   magic 'DDRPTRC1' (0x4444525054524331)
word 1   header length in words (HDR_WORDS)
word 2   {params[31:28] (0 cmd, 1 node), compute[27:24], rq_max[23:16], coalesce[15:12], layout[11:8], job[7:0]}
word 3   n_nodes     word 4 n_cmds     word 5 n_rd     word 6 n_wr     word 7 n_regions
word 8   off_regions (2 words per region)   word 9 off_nodes (4 per node)   word 10 off_cmds (3 per cmd)
word 11  off_rd   word 12 off_wr   word 13 first global node id   word 14 total words
word 15  sum of compute gaps (engine cycles)   word 16 heap bytes used   word 17 head ring bytes written
word 18  vfb region bytes   word 19 camera frame bytes   word 20 camera frames in the ring
words 24+3k..26+3k  class k totals {requests, beats, useful bytes}, k = 0..7 (REC WGT PRM SRC NCR TWR HWR NCW)
region (2 words): {size_beats[63:32], real_beat_base[31:0]},  {model_beat_base[31:0]} (real byte address >> 5)
node (4 words):   w0 {n_cmds, first_cmd}   w1 {pro_n, pro_first}   w2 {pf_n, pf_first}
                  w3 {est_compute_eng[63:32], gid[31:24], kind[23:16], wcls[15:8], rcls_mask[7:0]}
cmd (3 words):    c0 {n_rd, first_rd}   c1 {n_wr, first_wr}   c2 {n_prm[63:56], gate[55:32], gap_eng[31:0]}
                  (the first n_prm read requests of a command are PARAM_FETCH reads: not pool gated)
rd word:          [26:0] beat address, [31:27] beats (1..16), [35:32] class, [47:36] useful bytes
wr word:          [26:0] beat address, [31:27] beats (1..16), [63:32] byte mask (1 = written)
"""
HDR_WORDS = 64
MAGIC = 0x4444525054524331


class PackageError(Exception):
    pass


# ------------------------------------------------------------------------------------------ package access
def fpga_root(root=None):
    r = root or os.environ.get("EITS_FPGA_ROOT") or os.path.normpath(os.path.join(HERE, "..", ".."))
    return os.path.abspath(os.path.expanduser(r))


def _sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        h.update(f.read())
    return h.hexdigest()


def load_layer_program(root, model):
    base = os.path.join(root, "src", "model")
    path = os.path.join(base, "layer_programs", "layer_program_%s.json" % model)
    sums = os.path.join(base, "SHA256SUMS.txt")
    if not os.path.isfile(path) or not os.path.isfile(sums):
        raise PackageError("missing %s or %s" % (path, sums))
    want = None
    with open(sums, "r") as f:
        for line in f:
            p = line.split()
            if len(p) == 2 and os.path.normpath(p[1].lstrip("*")) == os.path.normpath("layer_programs/layer_program_%s.json" % model):
                want = p[0].lower()
    if want is None:
        raise PackageError("no pinned SHA-256 for layer_program_%s.json" % model)
    got = _sha256(path)
    if got != want:
        raise PackageError("SHA-256 mismatch for layer_program_%s.json: %s != %s" % (model, got, want))
    with open(path, "r") as f:
        return json.load(f)


def load_cycle_json(root):
    path = os.path.join(os.path.dirname(root), "Documents", "Report", "Progress", "evidence_20261111", "model",
                        "cycle_estimate_by_node.json")
    if not os.path.isfile(path):
        return None
    with open(path, "r") as f:
        return json.load(f)


# ------------------------------------------------------------------------------------------ graph
class Node(object):
    """One node of a model from the layer program (geometry independent of the datapath contract)."""

    def __init__(self, model, raw):
        self.model = model
        self.raw = raw
        self.idx = raw["index"]
        self.gid = START_NODE[model] + self.idx
        self.name = raw["name"]
        self.cls = raw["class"]
        if self.cls not in KIND_OF_CLASS:
            raise PackageError("%s:%s unknown class %r" % (model, self.name, self.cls))
        self.kind = KIND_OF_CLASS[self.cls]
        self.inputs = list(raw["inputs"])
        self.in_shape = tuple(raw["in_shape_chw"])
        self.out_shape = tuple(raw["out_shape_chw"])
        self.is_conv = self.kind in CONV_KINDS
        self.is_head = self.cls == "head_1x1_raw_s32"
        self.G = self.K = 1
        if self.is_conv:
            g = raw["geometry"]
            self.kh, self.kw = g["kernel_hw"]
            self.sh, self.sw = g["stride_hw"]
            self.pt, self.pb, self.pl, self.pr = g["padding_tblr"]
            self.G = g["out_groups12"]
            self.K = g["k_blocks16"]
            pk = raw["packing"]
            self.rows_off = pk["rows192"]["offset_bytes"]
            self.rows_n = pk["rows192"]["rows"]
            self.par_off = pk["params_g12"]["offset_bytes"]
            self.par_n = pk["params_g12"]["nbytes"]
            self.plan_patch = tuple(raw["executes_on"]["full_engine"]["command_plan"]["patch_hw"])
        self.lif_cfg = (self.kind == "LIF")
        self.tiles = tile_grid(self.kind, self.out_shape[1], self.out_shape[2]) if self.is_conv else []

    def __repr__(self):
        return "Node(%d %s %s %s->%s)" % (self.gid, self.name, self.kind, self.in_shape, self.out_shape)


def tile_grid(kind, h, w):
    """Raster tile grid of the OUTPUT plane (Spec R-EX-04): 8x16, OCR 1x16 (+ odd 1x8), STEM exactly 8x16."""
    th_max = 1 if kind == "OCR" else TILE_H
    if kind == "OCR" and h != 1:
        raise PackageError("OCR node with H=%d" % h)
    tiles = []
    for ty in range(0, h, th_max):
        for tx in range(0, w, TILE_W):
            th, tw = min(th_max, h - ty), min(TILE_W, w - tx)
            if kind == "STEM" and (th, tw) != (TILE_H, TILE_W):
                raise PackageError("STEM tile %dx%d is not 8x16" % (th, tw))
            tiles.append((ty, tx, th, tw))
    return tiles


def load_model(root, model):
    prog = load_layer_program(root, model)
    nodes = [Node(model, r) for r in prog["nodes"]]
    if len(nodes) != NODE_COUNT[model]:
        raise PackageError("%s has %d nodes, expected %d" % (model, len(nodes), NODE_COUNT[model]))
    return prog, nodes


# ------------------------------------------------------------------------------------------ tensors
class Tensor(object):
    """A tensor in DDR.  bits 8: S8/u8 one byte per element; bits 1: bit-packed spike image (always CHW,
    row of W bits padded to bytes: byte = c*H*rb + y*rb + (x>>3))."""

    def __init__(self, name, base, c, h, w, bits, layout):
        self.name, self.base, self.C, self.H, self.W, self.bits = name, base, c, h, w, bits
        self.layout = "chw" if bits == 1 else layout

    @property
    def nbytes(self):
        if self.bits == 1:
            return self.C * self.H * ((self.W + 7) >> 3)
        return self.C * self.H * self.W

    def a0(self, c, y, x):
        """Byte address of (the byte holding) element (c, y, x)."""
        if self.bits == 1:
            rb = (self.W + 7) >> 3
            return self.base + c * self.H * rb + y * rb + (x >> 3)
        if self.layout == "chw":
            return self.base + c * self.H * self.W + y * self.W + x
        return self.base + (y * self.W + x) * self.C + c


def allocate_heap(nodes, input_shape, layout):
    """CR-P0-06 lifetime allocator: 4 KiB pages in the 2 MiB heap, first fit at the lowest page, a tensor is
    live from the node that produces it to the last node that consumes it (inclusive); the input is at page
    0.  Heads are not heap tensors (head records go to the output ring).  Returns ({name: Tensor}, pages)."""
    produced = {"input": -1}
    last = {}
    for i, n in enumerate(nodes):
        if not n.is_head:
            produced[n.name] = i
        for t in n.inputs:
            last[t] = i
    shape = {"input": input_shape}
    bits = {"input": 8}
    for n in nodes:
        shape[n.name] = n.out_shape
        bits[n.name] = 1 if n.kind == "LIF" else 8
    tensors = {}
    live = []                                    # (first_page, last_page_exclusive, name)
    max_page = 0

    def tbytes(name):
        c, h, w = shape[name]
        return c * h * ((w + 7) >> 3) if bits[name] == 1 else c * h * w

    def place(name, step):
        nonlocal max_page
        need = (tbytes(name) + PAGE - 1) // PAGE
        ivs = sorted((a, b) for (a, b, nm) in live)
        cur = 0
        for a, b in ivs:
            if a - cur >= need:
                break
            cur = max(cur, b)
        if cur + need > HEAP_BYTES // PAGE:
            raise PackageError("heap overflow placing %s (%d pages at page %d)" % (name, need, cur))
        live.append((cur, cur + need, name))
        max_page = max(max_page, cur + need)
        c, h, w = shape[name]
        tensors[name] = Tensor(name, HEAP_BASE + cur * PAGE, c, h, w, bits[name], layout)

    place("input", -1)
    for i, n in enumerate(nodes):
        # tensors whose last consumer ran before node i are dead
        live[:] = [(a, b, nm) for (a, b, nm) in live if last.get(nm, -1) >= i or nm == n.name]
        if not n.is_head:
            place(n.name, i)
    return tensors, max_page


# ------------------------------------------------------------------------------------------ the generator
class NodePlan(object):
    def __init__(self, node):
        self.node = node
        self.first_cmd = self.n_cmds = 0
        self.pro = (0, 0)
        self.pf = (0, 0)
        self.est_eng = 0
        self.wcls = CLS_TWR
        self.stats = {k: [0, 0, 0] for k in range(8)}


class Gen(object):
    def __init__(self, job, layout="chw", coalesce="run", rq_max=8, compute="auto", root=None, vfb_bytes=786432,
                 cam_frame_bytes=230400, cam_frames=4, max_nodes=None, plan_equiv=False, params="cmd"):
        self.job, self.layout, self.coalesce, self.rq_max = job, layout, coalesce, rq_max
        self.params = params                 # cmd: PARAM_FETCH of group g>0 before every command (design); node: once per node
        self.root = fpga_root(root)
        self.vfb_bytes, self.cam_frame_bytes, self.cam_frames = vfb_bytes, cam_frame_bytes, cam_frames
        self.plan_equiv = plan_equiv         # self-test: spike as u8, heads as 1 B/element tensors (Plan counting)
        self.progs, self.models = {}, {}
        for m in MODELS:
            self.progs[m], self.models[m] = load_model(self.root, m)
        # weight-stage offsets of the models (rows are laid out model after model)
        self.row_base, self.par_base = {}, {}
        rows = par = 0
        for m in MODELS:
            self.row_base[m], self.par_base[m] = rows, par
            for n in self.models[m]:
                if n.is_conv:
                    rows += n.rows_n
                    par += n.par_n
        self.cyc_json = load_cycle_json(self.root) if compute in ("auto", "json") else None
        if compute == "json" and self.cyc_json is None:
            raise PackageError("compute=json but cycle_estimate_by_node.json is missing")
        self.compute = "json" if self.cyc_json is not None else "formula"
        self.nodes = self.models[job]
        if max_nodes:
            self.nodes = self.nodes[:max_nodes]
        self.input_shape = tuple(self.progs[job]["input"]["shape_chw"])
        self.tensors, self.heap_pages = allocate_heap(self.nodes, self.input_shape, layout)
        self.rd, self.wr, self.cmds = [], [], []
        self.stats = {k: [0, 0, 0] for k in range(8)}
        self.cur = None
        self.ring_pos = 0
        self.ring_written = 0
        self.wsum = 0
        self.build()

    # ---------------------------------------------------------------- emission
    def emit_rd(self, fb, lb, cls, ub):
        """One run of beats fb..lb (inclusive) as requests of <= rq_max beats; ub = useful bytes of the run."""
        b = fb
        rem = ub
        while b <= lb:
            n = min(self.rq_max, lb - b + 1)
            u = min(rem, 32 * n)
            rem -= u
            self.rd.append(b | (n << 27) | (cls << 32) | (u << 36))
            for st in (self.stats[cls], self.cur.stats[cls]):
                st[0] += 1
                st[1] += n
                st[2] += u
            b += n

    def emit_wr(self, beat, n, mask, cls):
        self.wr.append(beat | (n << 27) | (mask << 32))
        ub = bin(mask).count("1") * n
        for st in (self.stats[cls], self.cur.stats[cls]):
            st[0] += 1
            st[1] += n
            st[2] += ub

    def reads_from_segments(self, segs, cls):
        """segs: [(byte address, nbytes)] in loader order."""
        if not segs:
            return
        if self.coalesce == "seg":
            for a, n in segs:
                self.emit_rd(a >> 5, (a + n - 1) >> 5, cls, n)
            return
        cur = None
        for a, n in segs:
            fb, lb = a >> 5, (a + n - 1) >> 5
            if cur is not None and fb <= cur[1] + 1:
                cur[1] = max(cur[1], lb)
                cur[2] += n
            else:
                if cur is not None:
                    self.emit_rd(cur[0], cur[1], cls, cur[2])
                cur = [fb, lb, n]
        if cur is not None:
            self.emit_rd(cur[0], cur[1], cls, cur[2])

    def reads_from_beatset(self, need, cls):
        """need: {beat: useful bytes}; sorted unique beats merged into runs (HWC depthwise)."""
        run = None
        for b in sorted(need):
            if run is not None and b <= run[1] + 1:
                run[1] = b
                run[2] += need[b]
            else:
                if run is not None:
                    self.emit_rd(run[0], run[1], cls, run[2])
                run = [b, b, need[b]]
        if run is not None:
            self.emit_rd(run[0], run[1], cls, run[2])

    @staticmethod
    def seg_masks(a, n):
        """[(beat, mask)] of the byte range a..a+n-1."""
        out = []
        for b in range(a >> 5, ((a + n - 1) >> 5) + 1):
            lo = max(a, b << 5) - (b << 5)
            hi = min(a + n, (b + 1) << 5) - (b << 5)
            out.append((b, ((1 << (hi - lo)) - 1) << lo))
        return out

    def writes_from_segments(self, segs, cls):
        """1-beat write requests.  run mode: beats of consecutive adjacent/overlapping segments are merged
        (masks OR-ed); seg mode: every segment on its own."""
        if self.coalesce == "seg":
            for a, n in segs:
                for b, m in self.seg_masks(a, n):
                    self.emit_wr(b, 1, m, cls)
            return
        cur = None                                   # [first beat, last beat, {beat: mask}]
        for a, n in segs:
            sm = self.seg_masks(a, n)
            fb, lb = sm[0][0], sm[-1][0]
            if cur is not None and fb <= cur[1] + 1 and lb >= cur[0] - 1:
                cur[0], cur[1] = min(cur[0], fb), max(cur[1], lb)
            else:
                if cur is not None:
                    for b in sorted(cur[2]):
                        self.emit_wr(b, 1, cur[2][b], cls)
                cur = [fb, lb, {}]
            for b, m in sm:
                cur[2][b] = cur[2].get(b, 0) | m
        if cur is not None:
            for b in sorted(cur[2]):
                self.emit_wr(b, 1, cur[2][b], cls)

    # ---------------------------------------------------------------- regions / records / weights
    def rec_addr(self, sec, gid):
        off = REC_HEADER
        for i, (nm, stride) in enumerate(REC_SECTIONS):
            if i == sec:
                return REC_BASE + off + gid * stride, stride
            off += REC_NODES * stride
        raise ValueError(sec)

    def emit_records(self, gid):
        for sec in range(len(REC_SECTIONS)):
            a, n = self.rec_addr(sec, gid)
            self.emit_rd(a >> 5, (a + n - 1) >> 5, CLS_REC, n)

    # ---------------------------------------------------------------- compute gaps
    def conv_weight(self, n, tile):
        """Relative cycle weight of a command of a conv node (Spec 9.1.1 per-command formulas)."""
        t = tile[2] * tile[3]
        if n.kind == "STEM":
            return 205.0 if n.in_shape[0] == 1 else 312.0
        if n.kind == "DW":
            return (52.0 if n.sh == 2 else 16.0) + 1.5625 * t
        return t * n.K + (25 if n.is_head else 32)

    def conv_gaps(self, n):
        """Per-command compute gap (engine cycles) in command order; sum = est_conv_cycles of the JSON."""
        cmds = [(ti, g) for ti in range(len(n.tiles)) for g in range(n.G)]
        w = [self.conv_weight(n, n.tiles[ti]) for ti, g in cmds]
        tot_w = sum(w)
        total = None
        if self.cyc_json is not None:
            for e in self.cyc_json.get(self.job, []):
                if e["index"] == n.idx:
                    total = e["est_conv_cycles"]
        if total is None:
            total = int(round(tot_w))
        gaps, prev, accw = [], 0, 0.0
        for x in w:                                     # floor-difference distribution: the gaps sum to `total`
            accw += x
            tgt = int(total * accw / tot_w + 1e-9)
            gaps.append(tgt - prev)
            prev = tgt
        gaps[-1] += total - prev
        return gaps, total

    # ---------------------------------------------------------------- build
    def build(self):
        self.node_plans = []
        for i, n in enumerate(self.nodes):
            np_ = NodePlan(n)
            self.cur = np_
            self.node_plans.append(np_)
            np_.first_cmd = len(self.cmds)
            # ---- prefetch of the NEXT node's records (not gating)
            f0 = len(self.rd)
            if i + 1 < len(self.nodes):
                self.emit_records(self.nodes[i + 1].gid)
            np_.pf = (f0, len(self.rd) - f0)
            # ---- prologue (gating): job header + own records for the first node, weights, params, LIF cfg
            f0 = len(self.rd)
            if i == 0:
                self.emit_rd(REC_BASE >> 5, (REC_BASE + REC_HEADER - 1) >> 5, CLS_REC, REC_HEADER)
                self.emit_records(n.gid)
            if n.is_conv:
                m = self.job
                wa = WSTAGE_BASE + ROWS_OFF + self.row_base[m] * 192 + n.rows_off
                wn = n.G * n.K * 192
                self.emit_rd(wa >> 5, (wa + wn - 1) >> 5, CLS_WGT, wn)
                if self.params == "node":
                    pa = WSTAGE_BASE + PARAMS_OFF + self.par_base[m] + n.par_off
                    pn = n.G * 144
                    self.emit_rd(pa >> 5, (pa + pn - 1) >> 5, CLS_PRM, pn)
            if n.lif_cfg:
                la = WSTAGE_BASE + LIF_OFF
                self.emit_rd(la >> 5, (la + LIF_BYTES - 1) >> 5, CLS_PRM, LIF_BYTES)
            np_.pro = (f0, len(self.rd) - f0)
            # ---- commands
            if n.is_conv:
                self.gen_conv(n, np_)
            else:
                self.gen_nonconv(n, np_)
            np_.n_cmds = len(self.cmds) - np_.first_cmd
            self.set_gates(np_)
            self.cur = None
        self.regions = self.build_regions()

    def set_gates(self, np_):
        """Pool double buffering: load t may start when every command before the first command of load t-1 has
        finished computing (load t-2 owns the same pool)."""
        starts = [np_.first_cmd + k for k in range(np_.n_cmds)
                  if self.cmds[np_.first_cmd + k]["n_rd"] - self.cmds[np_.first_cmd + k]["n_prm"] > 0]
        for t, c in enumerate(starts):
            self.cmds[c]["gate"] = starts[t - 1] if t >= 2 else np_.first_cmd

    # ---------------------------------------------------------------- conv node
    def add_cmd(self, n_rd0, n_wr0, gap, n_prm=0):
        np_ = self.cur
        self.cmds.append({"first_rd": n_rd0, "n_rd": len(self.rd) - n_rd0, "first_wr": n_wr0,
                          "n_wr": len(self.wr) - n_wr0, "gap": gap, "gate": 0, "n_prm": n_prm})
        self.wsum += gap

    def gen_conv(self, n, np_):
        src = self.tensors[n.inputs[0]]
        dst = None if n.is_head else self.tensors[n.name]
        if self.plan_equiv and src.bits == 1:
            src = Tensor(src.name, src.base, src.C, src.H, src.W, 8, self.layout)    # u8 spike (Plan counting)
        np_.wcls = CLS_HWR if n.is_head else CLS_TWR
        gaps, total = self.conv_gaps(n)
        np_.est_eng = sum(gaps)
        ci, hi, wi = n.in_shape
        co, ho, wo = n.out_shape
        k = 0
        for ti, tile in enumerate(n.tiles):
            ty, tx, th, tw = tile
            ph, pw = (th - 1) * n.sh + n.kh, (tw - 1) * n.sw + n.kw
            oy, ox = ty * n.sh - n.pt, tx * n.sw - n.pl
            ys = [y for y in range(oy, oy + ph) if 0 <= y < hi]
            x0, x1 = max(ox, 0), min(ox + pw, wi)
            nx = x1 - x0
            for g in range(n.G):
                r0, w0 = len(self.rd), len(self.wr)
                lanes = min(LANES, co - LANES * g)
                nprm = 0
                if self.params == "cmd" and g > 0:               # PARAM_FETCH g>0 (the record template carries g == 0)
                    pa = WSTAGE_BASE + PARAMS_OFF + self.par_base[self.job] + n.par_off + 144 * g
                    self.emit_rd(pa >> 5, (pa + 143) >> 5, CLS_PRM, 144)
                    nprm = len(self.rd) - r0
                if n.kind == "DW" or g == 0:
                    chans = range(LANES * g, LANES * g + min(LANES, ci - LANES * g)) if n.kind == "DW" else range(ci)
                    self.load_patch(n, src, chans, ys, x0, x1, nx)
                self.store_tile(n, dst, tile, g, lanes)
                self.add_cmd(r0, w0, gaps[k], nprm)
                k += 1

    def load_patch(self, n, src, chans, ys, x0, x1, nx):
        if nx <= 0 or not ys:
            return
        if src.layout == "chw" or src.bits == 1:
            segs = []
            for c in chans:
                for y in ys:
                    a = src.a0(c, y, x0)
                    segs.append((a, src.a0(c, y, x1 - 1) - a + 1))
            self.reads_from_segments(segs, CLS_SRC)
        elif n.kind == "DW":
            need = {}
            cc = len(chans)
            c0 = chans[0]
            for y in ys:
                for x in range(x0, x1):
                    a = src.a0(c0, y, x)
                    for b in range(a >> 5, ((a + cc - 1) >> 5) + 1):
                        lo, hi = max(a, b << 5), min(a + cc, (b + 1) << 5)
                        need[b] = need.get(b, 0) + (hi - lo)
            self.reads_from_beatset(need, CLS_SRC)
        else:
            segs = []
            for y in ys:
                a = src.a0(0, y, x0)
                segs.append((a, nx * src.C))
            self.reads_from_segments(segs, CLS_SRC)

    def store_tile(self, n, dst, tile, g, lanes):
        ty, tx, th, tw = tile
        co, ho, wo = n.out_shape
        wcls = CLS_TWR
        if n.is_head:
            if not self.plan_equiv:
                self.store_head(n, tile, g, lanes)
                return
            dst = Tensor("head", HEAP_BASE, co, ho, wo, 8, self.layout)     # Plan counting: 1 B/element tensor
            wcls = CLS_HWR
        if self.layout == "chw":
            segs = []
            for l in range(lanes):
                c = LANES * g + l
                for yy in range(th):
                    segs.append((dst.a0(c, ty + yy, tx), tw))
            self.writes_from_segments(segs, wcls)
        elif g == n.G - 1:                                  # writer gathers all groups of the tile
            segs = [(dst.a0(0, ty + yy, tx), tw * co) for yy in range(th)]
            self.writes_from_segments(segs, wcls)

    def store_head(self, n, tile, g, lanes):
        ty, tx, th, tw = tile
        co, ho, wo = n.out_shape
        payload = th * tw * lanes * 4
        padded = (payload + 31) & ~31
        rec = 32 + padded
        base = RING_BASE + self.ring_pos
        pos = 0
        while pos < padded:                                  # payload at base+32 (wraps at the ring end)
            a = RING_BASE + ((self.ring_pos + 32 + pos) % RING_BYTES)
            run = min(padded - pos, RING_BYTES - ((self.ring_pos + 32 + pos) % RING_BYTES), 16 * 32)
            self.emit_wr(a >> 5, run // 32, 0xFFFFFFFF, CLS_HWR)
            pos += run
        self.emit_wr(base >> 5, 1, 0xFFFFFFFF, CLS_HWR)      # header last (carries the payload CRC)
        self.ring_pos = (self.ring_pos + rec) % RING_BYTES
        self.ring_written += rec

    # ---------------------------------------------------------------- non-conv nodes
    def gen_nonconv(self, n, np_):
        np_.wcls = CLS_NCW
        ins = [self.tensors[t] for t in n.inputs]
        dst = self.tensors[n.name]
        ci, hi, wi = n.in_shape
        co, ho, wo = n.out_shape
        ngrp = (co + LANES - 1) // LANES
        if n.kind == "MEAN36":
            bands = [(0, hi)]
        elif n.kind == "MEAN2":
            bands = [(0, hi)]
        else:
            rows = max(1, 512 // max(1, wi if ins[0].bits == 8 else 1))
            rows = min(rows, hi)
            bands = [(r, min(r + rows, hi)) for r in range(0, hi, rows)]
        est = 0
        if self.layout == "chw":
            work = [(g, b) for g in range(ngrp) for b in bands]
        else:
            work = [(None, b) for b in bands]
        for g, (r0, r1) in work:
            rd0, wr0 = len(self.rd), len(self.wr)
            nrows = r1 - r0
            chans = range(ci) if g is None else range(LANES * g, min(LANES * g + LANES, ci))
            ng_chunk = ngrp if g is None else 1
            for t in ins:
                if t.layout == "chw" or t.bits == 1:
                    segs = []
                    for c in chans:
                        a = t.a0(c, r0, 0)
                        segs.append((a, t.a0(c, r1 - 1, wi - 1) - a + 1))
                else:
                    a = t.a0(0, r0, 0)
                    segs = [(a, nrows * wi * t.C)]
                self.reads_from_segments(segs, CLS_NCR)
            # outputs
            if n.kind == "UP2X":
                o0, o1 = 2 * r0, 2 * r1
            elif n.kind in ("MEAN36", "MEAN2"):
                o0, o1 = 0, ho
            else:
                o0, o1 = r0, r1
            if dst.layout == "chw" or dst.bits == 1:
                segs = []
                for c in (chans if n.kind != "UP2X" else chans):
                    a = dst.a0(c, o0, 0)
                    segs.append((a, dst.a0(c, o1 - 1, wo - 1) - a + 1))
            else:
                a = dst.a0(0, o0, 0)
                segs = [(a, (o1 - o0) * wo * dst.C)]
            self.writes_from_segments(segs, CLS_NCW)
            vec_in = nrows * wi * ng_chunk
            if n.kind == "ADD":
                gap = 2 * vec_in
            elif n.kind == "UP2X":
                gap = 3 * 4 * vec_in
            elif n.kind == "LIF":
                gap = int(round(78724.0 / 5760.0 * vec_in))
            else:
                gap = vec_in
            gap = max(1, gap)
            est += gap
            self.add_cmd(rd0, wr0, gap)
        np_.est_eng = est

    # ---------------------------------------------------------------- regions
    def build_regions(self):
        """(real_byte_base, size_bytes, model_byte_base): compact map into the 6 MiB of the native model."""
        def up(x):
            return (x + PAGE - 1) // PAGE * PAGE
        regs = [("VFB", VFB_BASE, up(self.vfb_bytes)),
                ("HEAP", HEAP_BASE, self.heap_pages * PAGE),
                ("WGT", WSTAGE_BASE, up(LIF_OFF + LIF_BYTES)),
                ("REC", REC_BASE, up(REC_BYTES)),
                ("RING", RING_BASE, up(min(RING_BYTES, max(PAGE, self.ring_written)))),
                ("CPU", CPU_BASE, CPU_BYTES),
                ("CAM", CAM_BASE, up(self.cam_frame_bytes * self.cam_frames))]
        out, mb = [], 0
        for nm, rb, sz in regs:
            out.append((nm, rb, sz, mb))
            mb += sz
        if mb > 6 * 1024 * 1024:
            raise PackageError("regions need %d bytes, the native model decodes 6 MiB" % mb)
        return out

    # ---------------------------------------------------------------- totals / output
    def totals(self):
        return {CLS_NAMES[k]: list(self.stats[k]) for k in range(8)}

    def write_trace(self, path):
        words = [0] * HDR_WORDS
        nreg = len(self.regions)
        off_reg = HDR_WORDS
        off_nodes = off_reg + 2 * nreg
        off_cmds = off_nodes + 4 * len(self.node_plans)
        off_rd = off_cmds + 3 * len(self.cmds)
        off_wr = off_rd + len(self.rd)
        total = off_wr + len(self.wr)
        words[0] = MAGIC
        words[1] = HDR_WORDS
        words[2] = (JOB_ID[self.job] | (LAYOUT_ID[self.layout] << 8) | (COAL_ID[self.coalesce] << 12) |
                    (self.rq_max << 16) | ((1 if self.compute == "json" else 0) << 24) | ((0 if self.params == "cmd" else 1) << 28))
        words[3], words[4], words[5], words[6], words[7] = len(self.node_plans), len(self.cmds), len(self.rd), len(self.wr), nreg
        words[8], words[9], words[10], words[11], words[12] = off_reg, off_nodes, off_cmds, off_rd, off_wr
        words[13], words[14] = self.nodes[0].gid, total
        words[15], words[16], words[17] = self.wsum, self.heap_pages * PAGE, self.ring_written
        words[18], words[19], words[20] = self.vfb_bytes, self.cam_frame_bytes, self.cam_frames
        for k in range(8):
            for j in range(3):
                words[24 + 3 * k + j] = self.stats[k][j]
        body = []
        for nm, rb, sz, mb in self.regions:
            body.append(((sz >> 5) << 32) | (rb >> 5))
            body.append(mb >> 5)
        for p in self.node_plans:
            n = p.node
            rmask = 0
            for k in RD_CLASSES:
                if p.stats[k][0]:
                    rmask |= 1 << k
            body.append((p.n_cmds << 32) | p.first_cmd)
            body.append((p.pro[1] << 32) | p.pro[0])
            body.append((p.pf[1] << 32) | p.pf[0])
            body.append((p.est_eng << 32) | (n.gid << 24) | (KIND_CODE[n.kind] << 16) | (p.wcls << 8) | rmask)
        for c in self.cmds:
            body.append((c["n_rd"] << 32) | c["first_rd"])
            body.append((c["n_wr"] << 32) | c["first_wr"])
            body.append(((c["n_prm"] << 56) | (c["gate"] << 32)) | c["gap"])
        with open(path, "w") as f:
            f.write("// ddr_replay_ref.py trace job=%s layout=%s coalesce=%s rq_max=%d compute=%s\n" % (
                self.job, self.layout, self.coalesce, self.rq_max, self.compute))
            f.write("// nodes=%d cmds=%d rd=%d wr=%d words=%d\n" % (len(self.node_plans), len(self.cmds), len(self.rd),
                                                                  len(self.wr), total))
            for k in range(8):
                f.write("// class %-3s requests=%d beats=%d bytes=%d\n" % ((CLS_NAMES[k],) + tuple(self.stats[k])))
            for w in words + body + self.rd + self.wr:
                f.write("%016x\n" % w)
        return total

    def node_table(self):
        rows = []
        for p in self.node_plans:
            n = p.node
            rows.append(dict(gid=n.gid, idx=n.idx, name=n.name, kind=n.kind, cmds=p.n_cmds, est_eng=p.est_eng,
                             stats={CLS_NAMES[k]: p.stats[k] for k in range(8) if p.stats[k][0]}))
        return rows


# ------------------------------------------------------------------------------------------ trace reader
def read_trace(path):
    words = []
    with open(path, "r") as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("//"):
                words.append(int(line, 16))
    return words


def trace_recount(words):
    """Independent recount of the per-class totals from the request words (round-trip check)."""
    h = words
    assert h[0] == MAGIC
    n_rd, n_wr, off_rd, off_wr = h[5], h[6], h[11], h[12]
    tot = {k: [0, 0, 0] for k in range(8)}
    for w in words[off_rd:off_rd + n_rd]:
        k = (w >> 32) & 0xF
        tot[k][0] += 1
        tot[k][1] += (w >> 27) & 0x1F
        tot[k][2] += (w >> 36) & 0xFFF
    # write class from the node table: each node writes exactly one class
    nodes = h[9]
    cmds = h[10]
    for ni in range(h[3]):
        nw = words[nodes + 4 * ni:nodes + 4 * ni + 4]
        first_cmd, n_cmds = nw[0] & 0xFFFFFFFF, nw[0] >> 32
        wcls = (nw[3] >> 8) & 0xFF
        for c in range(first_cmd, first_cmd + n_cmds):
            c1 = words[cmds + 3 * c + 1]
            fw, nwr = c1 & 0xFFFFFFFF, c1 >> 32
            for w in words[off_wr + fw:off_wr + fw + nwr]:
                nb = (w >> 27) & 0x1F
                tot[wcls][0] += 1
                tot[wcls][1] += nb
                tot[wcls][2] += bin(w >> 32).count("1") * nb
    return tot


# ------------------------------------------------------------------------------------------ self-test
class Checker(object):
    def __init__(self):
        self.checks = 0
        self.errors = 0

    def ok(self, cond, what):
        self.checks += 1
        if not cond:
            self.errors += 1
            if self.errors <= 60:
                print("  FAIL: %s" % what)
        return bool(cond)


def _within(a, b, tol):
    return abs(a - b) <= tol * max(1, abs(b))


def selftest(root=None, quick=False):
    ck = Checker()
    root = fpga_root(root)
    blocked = []
    # ---- 1. packages, weight offsets, record bundle arithmetic
    gens = {}
    for m in MODELS:
        g = Gen(m, "chw", "run", 8, root=root, plan_equiv=True)
        gens[m] = g
    g0 = gens["coarse"]
    for m in MODELS:
        nodes = g0.models[m]
        rows = sum(n.rows_n for n in nodes if n.is_conv)
        par = sum(n.par_n for n in nodes if n.is_conv)
        ck.ok(rows == SPEC_ROWS[m], "%s weight rows %d != Spec %d" % (m, rows, SPEC_ROWS[m]))
        ck.ok(par == SPEC_PARAMS[m], "%s params_g12 %d != Spec %d" % (m, par, SPEC_PARAMS[m]))
        ck.ok(g0.row_base[m] == SPEC_ROW_BASE[m], "%s row base %d != Spec %d" % (m, g0.row_base[m], SPEC_ROW_BASE[m]))
        for n in nodes:
            if n.is_conv:
                ck.ok(n.rows_n == n.G * n.K, "%s:%s rows %d != G*K %d" % (m, n.name, n.rows_n, n.G * n.K))
                ck.ok(n.par_n == n.G * 144, "%s:%s param bytes %d != 144*G" % (m, n.name, n.par_n))
    ck.ok(sum(SPEC_ROWS.values()) * 192 == 391680, "weight section 391,680 B")
    ck.ok(sum(SPEC_PARAMS.values()) == 59184, "params_g12 59,184 B")
    sec_total = REC_HEADER + REC_NODES * sum(s for _, s in REC_SECTIONS)
    ck.ok(sec_total == REC_BYTES, "record bundle arithmetic %d != %d" % (sec_total, REC_BYTES))
    ck.ok(sum(s for _, s in REC_SECTIONS) // 32 == 41, "41 beats of records per node")
    ck.ok(PARAMS_OFF == 391680, "params offset")
    # ---- 2. geometry vs graph_ref (needs numpy)
    try:
        sys.path.insert(0, HERE)
        import graph_ref as gr                                  # noqa: E402
        prog = gr.load_program()
        for m in MODELS:
            gm = prog.model(m)
            ck.ok(len(gm.nodes) == len(g0.models[m]), "%s node count vs graph_ref" % m)
            for n, gn in zip(g0.models[m], gm.nodes):
                ck.ok(n.name == gn.name and n.kind == gn.kind, "%s node %d name/kind %s/%s vs %s/%s" % (
                    m, n.idx, n.name, n.kind, gn.name, gn.kind))
                ck.ok(n.in_shape == tuple(gn.in_shape) and n.out_shape == tuple(gn.out_shape), "%s:%s shapes" % (m, n.name))
                ck.ok([tuple(x) for x in n.tiles] == [tuple(x)[:4] for x in gn.tiles] if n.is_conv else not gn.tiles,
                      "%s:%s tile grid vs graph_ref" % (m, n.name))
                if n.is_conv:
                    ck.ok((n.kh, n.kw, n.sh, n.sw, n.pt, n.pb, n.pl, n.pr) == (
                        gn.kh, gn.kw, gn.sh, gn.sw, gn.pt, gn.pb, gn.pl, gn.pr), "%s:%s kernel/stride/pad" % (m, n.name))
                    ck.ok(n.G == gn.G and n.K == gn.K, "%s:%s G/K" % (m, n.name))
                    ck.ok(len(n.tiles) * n.G == gn.ncommands, "%s:%s commands %d vs %d" % (
                        m, n.name, len(n.tiles) * n.G, gn.ncommands))
                    loads = sum(1 for f in gn.reload_flags() if f)
                    mine = sum(1 for ti in range(len(n.tiles)) for g in range(n.G) if n.kind == "DW" or g == 0)
                    ck.ok(loads == mine, "%s:%s patch loads %d vs graph_ref reload flags %d" % (m, n.name, mine, loads))
                    # the full interior tile patch equals the layer-program command-plan patch
                    ph, pw = (min(TILE_H, n.out_shape[1]) - 1) * n.sh + n.kh, (min(TILE_W, n.out_shape[2]) - 1) * n.sw + n.kw
                    if n.kind == "OCR":
                        ph = 1
                    ck.ok((ph, pw) == n.plan_patch, "%s:%s patch %s vs plan %s" % (m, n.name, (ph, pw), n.plan_patch))
    except ImportError as e:
        blocked.append("graph_ref cross-check: BLOCKED: numpy (%s)" % e)
    except Exception as e:                                       # a package problem is a FAIL, not a skip
        ck.ok(False, "graph_ref cross-check raised %r" % (e,))
    # ---- 3. Plan table reproduction (conv nodes only, Plan counting: heads 1 B/element, spike u8, chains <= 8)
    for m in MODELS:
        for layout in ("chw", "interleaved"):
            g = gens[m] if layout == "chw" else Gen(m, "interleaved", "run", 8, root=root, plan_equiv=True)
            pl = PLAN[m]
            conv_rd = [0, 0, 0]
            conv_wr = [0, 0, 0]
            for p in g.node_plans:
                if p.node.is_conv:
                    for k, dst in ((CLS_SRC, conv_rd), (CLS_TWR, conv_wr), (CLS_HWR, conv_wr)):
                        for j in range(3):
                            dst[j] += p.stats[k][j]
            loads = sum(1 for n in g.nodes if n.is_conv for ti in range(len(n.tiles)) for gg in range(n.G)
                        if n.kind == "DW" or gg == 0)
            if layout == "chw":
                ck.ok(loads == pl["loads"], "%s patch loads %d vs Plan %d" % (m, loads, pl["loads"]))
                ck.ok(conv_rd[2] == pl["rbytes"], "%s patch read bytes %d vs Plan %d" % (m, conv_rd[2], pl["rbytes"]))
                ck.ok(conv_wr[2] == pl["wbytes"], "%s result write bytes %d vs Plan %d" % (m, conv_wr[2], pl["wbytes"]))
                if pl["chw_beats"][0]:
                    ck.ok(conv_rd[1] == pl["chw_beats"][0] and conv_wr[1] == pl["chw_beats"][1],
                          "%s CHW beats %d+%d vs Plan %s" % (m, conv_rd[1], conv_wr[1], pl["chw_beats"]))
                else:
                    ck.ok(_within(conv_rd[1] + conv_wr[1], pl["total_beats"], 0.01),
                          "%s CHW beats %d vs Plan %d" % (m, conv_rd[1] + conv_wr[1], pl["total_beats"]))
                cm = _plan_cmds(g)
                ck.ok(_within(cm, pl["chw_cmds"], 0.01), "%s CHW chain commands %d vs Plan %d" % (m, cm, pl["chw_cmds"]))
            else:
                if pl["hwc_beats"][0]:
                    ck.ok(conv_rd[1] == pl["hwc_beats"][0] and conv_wr[1] == pl["hwc_beats"][1],
                          "%s HWC beats %d+%d vs Plan %s" % (m, conv_rd[1], conv_wr[1], pl["hwc_beats"]))
                else:
                    ck.ok(conv_rd[1] + conv_wr[1] == pl["hwc_total_beats"],
                          "%s HWC beats %d vs Plan %d" % (m, conv_rd[1] + conv_wr[1], pl["hwc_total_beats"]))
                cm = _plan_cmds(g)
                ck.ok(cm == pl["hwc_cmds"], "%s HWC chain commands %d vs Plan %d" % (m, cm, pl["hwc_cmds"]))
    # ---- 3b. Spec 9.1.1 per-command formulas (independent of the JSON) against cycle_estimate_by_node.json:
    #      DENSE/STEM/OCR/head nodes exactly (T*K+32, T*K+25, 312, 205); the Spec gives DW only for the full 8x16 tile
    #      (216 stride 1, 252 stride 2) so DW edge tiles are a fit: checked on the full tile and on the model totals (2 %)
    if g0.cyc_json is not None:
        for m in MODELS:
            tot_f = tot_j = 0.0
            for n in g0.models[m]:
                if not n.is_conv:
                    continue
                want = [e["est_conv_cycles"] for e in g0.cyc_json[m] if e["index"] == n.idx][0]
                got = sum(g0.conv_weight(n, t) for t in n.tiles for gg in range(n.G))
                tot_f += got
                tot_j += want
                if n.kind != "DW":
                    ck.ok(abs(got - want) < 1e-6, "%s:%s Spec formula %.1f vs JSON %d" % (m, n.name, got, want))
                else:
                    full = g0.conv_weight(n, (0, 0, TILE_H, TILE_W))
                    ck.ok(abs(full - (252.0 if n.sh == 2 else 216.0)) < 1e-9, "%s:%s DW full tile %.1f vs Spec 216/252" % (m, n.name, full))
            ck.ok(abs(tot_f - tot_j) <= 0.02 * tot_j, "%s: formula total %.0f vs JSON total %.0f" % (m, tot_f, tot_j))
    # ---- 4. real generator: invariants per job and layout
    for m in MODELS:
        for layout in ("chw", "interleaved"):
            for coal in ("run", "seg"):
                if quick and (coal == "seg" or m != "helmet"):
                    continue
                g = Gen(m, layout, coal, 16, root=root)
                _check_job(ck, g, "%s/%s/%s" % (m, layout, coal))
    for m in MODELS:
        if quick and m != "helmet":
            continue
        g = Gen(m, "chw", "run", 8, root=root, params="node")
        _check_job(ck, g, "%s/chw/run/params-node" % m)
    # ---- 5. trace round trip
    with tempfile.TemporaryDirectory(prefix="ddr_replay_selftest_") as td:
        for m, layout in (("helmet", "chw"), ("ocr", "interleaved")):
            g = Gen(m, layout, "run", 16, root=root)
            p = os.path.join(td, "t_%s_%s.trace" % (m, layout))
            g.write_trace(p)
            w = read_trace(p)
            ck.ok(w[0] == MAGIC and w[14] == len(w), "%s trace header words" % m)
            rc = trace_recount(w)
            for k in range(8):
                ck.ok(rc[k] == [w[24 + 3 * k], w[25 + 3 * k], w[26 + 3 * k]], "%s round trip class %s %s vs header" % (
                    m, CLS_NAMES[k], rc[k]))
    for b in blocked:
        print(b)
    if blocked:
        print("DDR_REPLAY_REF selftest: BLOCKED checks=%d errors=%d" % (ck.checks, ck.errors))
        return 3 if ck.errors == 0 else 1
    print("DDR_REPLAY_REF selftest: %s checks=%d errors=%d" % ("PASS" if ck.errors == 0 else "FAIL", ck.checks, ck.errors))
    return 0 if ck.errors == 0 else 1


def _plan_cmds(g):
    """Plan 'native command' count of the conv nodes (chains of consecutive beats, at most 8 per command):
    read side = requests of a generator built with rq_max 8; write side = chains re-formed from the beat order."""
    c = 0
    for p in g.node_plans:
        if p.node.is_conv:
            c += p.stats[CLS_SRC][0]
    return c + _chain_cmds(g)


def _chain_cmds(g):
    """Chain count (<= 8 beats) of the conv result writes, recomputed from the write words of every command
    (consecutive beats of one command form a chain)."""
    c = 0
    for p in g.node_plans:
        if not p.node.is_conv or (p.node.is_head and not g.plan_equiv):
            continue
        for cm in g.cmds[p.first_cmd:p.first_cmd + p.n_cmds]:
            run = 0
            prev = None
            for w in g.wr[cm["first_wr"]:cm["first_wr"] + cm["n_wr"]]:
                b = w & 0x7FFFFFF
                if prev is not None and b == prev + 1 and run < 8:
                    run += 1
                else:
                    c += 1
                    run = 1
                prev = b
    return c


def _check_job(ck, g, tag):
    """Coverage / consistency invariants of a generated job."""
    regs = g.regions
    inreg = lambda beat: any((rb >> 5) <= beat < ((rb + sz) >> 5) for _, rb, sz, mb in regs)
    # (a) all request addresses inside a region; beat counts 1..16
    bad = 0
    for w in g.rd:
        if not inreg(w & 0x7FFFFFF) or not 1 <= ((w >> 27) & 0x1F) <= 16:
            bad += 1
    for w in g.wr:
        if not inreg(w & 0x7FFFFFF) or not 1 <= ((w >> 27) & 0x1F) <= 16 or (w >> 32) == 0:
            bad += 1
    ck.ok(bad == 0, "%s: %d requests outside the regions / bad beats / empty mask" % (tag, bad))
    # (b) per node: S8 outputs written exactly once (every byte of the tensor, no byte twice); heads: payload bytes
    for p in g.node_plans:
        n = p.node
        if n.is_head:
            co, ho, wo = n.out_shape
            want = sum(((t[2] * t[3] * min(LANES, co - LANES * gg) * 4 + 31) & ~31) + 32 for t in n.tiles for gg in range(n.G))
            got = p.stats[CLS_HWR][2]
            ck.ok(got == want, "%s:%s head record bytes %d != %d" % (tag, n.name, got, want))
            pay = sum(t[2] * t[3] * min(LANES, co - LANES * gg) * 4 for t in n.tiles for gg in range(n.G))
            ck.ok(pay == co * ho * wo * 4, "%s:%s head payload %d != 4CHW" % (tag, n.name, pay))
            continue
        t = g.tensors[n.name]
        cov = {}
        dup = 0
        for cm in g.cmds[p.first_cmd:p.first_cmd + p.n_cmds]:
            for w in g.wr[cm["first_wr"]:cm["first_wr"] + cm["n_wr"]]:
                b, m = w & 0x7FFFFFF, w >> 32
                if cov.get(b, 0) & m:
                    dup += 1
                cov[b] = cov.get(b, 0) | m
        nbytes = sum(bin(m).count("1") for m in cov.values())
        ck.ok(dup == 0, "%s:%s %d beats rewrite a byte" % (tag, n.name, dup))
        ck.ok(nbytes == t.nbytes, "%s:%s writes cover %d bytes, tensor has %d" % (tag, n.name, nbytes, t.nbytes))
        lo, hi = t.base >> 5, (t.base + t.nbytes - 1) >> 5
        ck.ok(all(lo <= b <= hi for b in cov), "%s:%s write outside the tensor" % (tag, n.name))
    # (c) conv source coverage, element by element (independent of the segment arithmetic): all commands of the
    #     small models, every 7th command otherwise
    stride = 1 if g.job != "coarse" else 7
    for p in g.node_plans:
        n = p.node
        if not n.is_conv:
            continue
        src = g.tensors[n.inputs[0]]
        ci, hi, wi = n.in_shape
        k = 0
        for ti, tile in enumerate(n.tiles):
            ty, tx, th, tw = tile
            for gg in range(n.G):
                ci_cmd = p.first_cmd + k
                k += 1
                if (ci_cmd % stride) != 0:
                    continue
                cm = g.cmds[ci_cmd]
                beats = set()
                for w in g.rd[cm["first_rd"]:cm["first_rd"] + cm["n_rd"]]:
                    b0, nb = w & 0x7FFFFFF, (w >> 27) & 0x1F
                    beats.update(range(b0, b0 + nb))
                has_load = n.kind == "DW" or gg == 0
                ck.ok((cm["n_rd"] - cm["n_prm"] > 0) == has_load, "%s:%s load presence" % (tag, n.name))
                if not has_load:
                    continue
                chans = range(LANES * gg, min(LANES * gg + LANES, ci)) if n.kind == "DW" else range(ci)
                miss = 0
                for yy in range(th * n.sh + n.kh - n.sh):
                    y = ty * n.sh - n.pt + yy
                    if not 0 <= y < hi:
                        continue
                    for xx in range((tw - 1) * n.sw + n.kw):
                        x = tx * n.sw - n.pl + xx
                        if not 0 <= x < wi:
                            continue
                        for c in chans:
                            if (src.a0(c, y, x) >> 5) not in beats:
                                miss += 1
                ck.ok(miss == 0, "%s:%s cmd %d: %d needed source bytes not requested" % (tag, n.name, ci_cmd, miss))
    # (c2) prologue reads: weights G*K rows of 192 B from the model offset, params G*144 B, LIF cfg 368 B, 41 record beats per
    #      node (header 16 beats once per job); the expected beats are recomputed here from the Spec constants
    def cls_words(plan_rng, cls):
        f, n = plan_rng
        return [w for w in g.rd[f:f + n] if ((w >> 32) & 0xF) == cls]
    par_base = 0
    for m in MODELS:
        if m == g.job:
            break
        par_base += sum(n.par_n for n in g.models[m] if n.is_conv)
    rec_total = 0
    for i, p in enumerate(g.node_plans):
        n = p.node
        pro_w = cls_words(p.pro, CLS_WGT)
        pro_p = cls_words(p.pro, CLS_PRM)
        if n.is_conv:
            wa = WSTAGE_BASE + SPEC_ROW_BASE[g.job] * 192 + n.rows_off
            want = (wa >> 5, (wa + n.G * n.K * 192 - 1) >> 5)
            got = (pro_w[0] & 0x7FFFFFF, (pro_w[-1] & 0x7FFFFFF) + ((pro_w[-1] >> 27) & 0x1F) - 1) if pro_w else None
            ck.ok(got == want, "%s:%s weight beats %s != %s" % (tag, n.name, got, want))
            ck.ok(sum((w >> 27) & 0x1F for w in pro_w) == want[1] - want[0] + 1, "%s:%s weight beat count" % (tag, n.name))
            pa = WSTAGE_BASE + PARAMS_OFF + par_base + n.par_off
            if g.params == "node":
                pwant = (pa >> 5, (pa + n.G * 144 - 1) >> 5)
                pgot = (pro_p[0] & 0x7FFFFFF, (pro_p[-1] & 0x7FFFFFF) + ((pro_p[-1] >> 27) & 0x1F) - 1) if pro_p else None
                ck.ok(pgot == pwant, "%s:%s param beats %s != %s" % (tag, n.name, pgot, pwant))
            else:
                ck.ok(not pro_p, "%s:%s prologue params in cmd mode" % (tag, n.name))
                # PARAM_FETCH: every command with g>0 starts with the 5 beats (144 B) of its group record, g == 0 none
                k = 0
                for ti in range(len(n.tiles)):
                    for gg in range(n.G):
                        cm = g.cmds[p.first_cmd + k]
                        k += 1
                        if gg == 0:
                            ck.ok(cm["n_prm"] == 0, "%s:%s cmd g0 has params" % (tag, n.name))
                            continue
                        ga = pa + 144 * gg
                        w0 = g.rd[cm["first_rd"]]
                        ck.ok(cm["n_prm"] >= 1 and (w0 & 0x7FFFFFF) == (ga >> 5) and ((w0 >> 32) & 0xF) == CLS_PRM and
                              sum((w >> 27) & 0x1F for w in g.rd[cm["first_rd"]:cm["first_rd"] + cm["n_prm"]]) == ((ga + 143) >> 5) - (ga >> 5) + 1,
                              "%s:%s cmd %d (g%d) param fetch" % (tag, n.name, p.first_cmd + k - 1, gg))
        else:
            ck.ok(not pro_w and (n.kind == "LIF" or not pro_p), "%s:%s unexpected weight reads" % (tag, n.name))
        if n.kind == "LIF":
            la = WSTAGE_BASE + LIF_OFF
            ck.ok(sum((w >> 27) & 0x1F for w in pro_p) == ((la + LIF_BYTES - 1) >> 5) - (la >> 5) + 1, "%s:%s LIF cfg beats" % (tag, n.name))
        rec_total += sum((w >> 27) & 0x1F for w in cls_words(p.pro, CLS_REC)) + sum((w >> 27) & 0x1F for w in cls_words(p.pf, CLS_REC))
    ck.ok(rec_total == 16 + 41 * len(g.node_plans), "%s: record beats %d != 16 + 41*%d" % (tag, rec_total, len(g.node_plans)))
    # record addresses: the beats fetched for node gid are exactly the six section records at RECORD_BASE (Spec D.9:
    # header 512 B, then 84 records of 416 / 320 / 352 / 64 / 128 / 32 B per section), the header once per job
    def beats_of(words):
        out = []
        for w in words:
            b0, nb = w & 0x7FFFFFF, (w >> 27) & 0x1F
            out.extend(range(b0, b0 + nb))
        return sorted(out)
    for i, p in enumerate(g.node_plans):
        gid = p.node.gid
        src = cls_words(p.pro, CLS_REC) if i == 0 else cls_words(g.node_plans[i - 1].pf, CLS_REC)
        want = []
        if i == 0:
            want.extend(range(REC_BASE >> 5, (REC_BASE + 512) >> 5))
        base = REC_BASE + 512
        for stride in (416, 320, 352, 64, 128, 32):
            a = base + gid * stride
            want.extend(range(a >> 5, ((a + stride - 1) >> 5) + 1))
            base += 84 * stride
        ck.ok(beats_of(src) == sorted(want), "%s:%s record beats of gid %d are not the Spec D.9 section records" % (tag, p.node.name, gid))
    # (d) gates are monotone and within the node; gap >= 1
    for p in g.node_plans:
        cs = g.cmds[p.first_cmd:p.first_cmd + p.n_cmds]
        ck.ok(all(c["gap"] >= 1 for c in cs), "%s:%s gap >= 1" % (tag, p.node.name))
        ck.ok(all(p.first_cmd <= c["gate"] <= p.first_cmd + p.n_cmds for c in cs if c["n_rd"] - c["n_prm"] > 0), "%s:%s gate range" % (tag, p.node.name))
        if p.node.is_conv:
            ck.ok(p.est_eng == sum(c["gap"] for c in cs), "%s:%s gaps %d != est %d" % (tag, p.node.name, sum(c["gap"] for c in cs), p.est_eng))
            if g.cyc_json is not None:
                want = [e["est_conv_cycles"] for e in g.cyc_json[g.job] if e["index"] == p.node.idx]
                ck.ok(len(want) == 1 and p.est_eng == want[0], "%s:%s compute gaps %d != cycle_estimate_by_node.json %s" % (
                    tag, p.node.name, p.est_eng, want))
    # (e) heap allocation: tensors alive at the same node never overlap (live = produced <= i <= last use)
    produced = {"input": -1}
    last = {}
    for i, n in enumerate(g.nodes):
        if not n.is_head:
            produced[n.name] = i
        for t in n.inputs:
            last[t] = i
    for i, n in enumerate(g.nodes):
        alive = [t for nm, t in g.tensors.items() if produced[nm] <= i <= last.get(nm, produced[nm])]
        iv = sorted((t.base, t.base + t.nbytes, t.name) for t in alive)
        for (a0, a1, nm0), (b0, b1, nm1) in zip(iv, iv[1:]):
            ck.ok(a1 <= b0, "%s: tensors %s and %s overlap while node %s runs" % (tag, nm0, nm1, n.name))
    ck.ok(g.heap_pages * PAGE <= HEAP_BYTES, "%s: heap %d pages" % (tag, g.heap_pages))


# ------------------------------------------------------------------------------------------ report (REPLAY table)
def _kv(line):
    """'REPLAY a=1 b=2.5 c=yes' -> {'a': 1, 'b': 2.5, 'c': 'yes'}"""
    out = {}
    for tok in line.split()[1:]:
        if "=" in tok:
            k, v = tok.split("=", 1)
            try:
                out[k] = int(v)
            except ValueError:
                try:
                    out[k] = float(v)
                except ValueError:
                    out[k] = v
    return out


def parse_run_log(path):
    """Collect the REPLAY lines of one TB log."""
    r = {"nodes": {}, "verdict": None, "checks": 0, "errors": 0, "chk": []}
    if not os.path.isfile(path):
        return None
    with open(path, "r", errors="replace") as f:
        for line in f:
            if line.startswith("REPLAY_NODE"):
                d = _kv(line)
                r["nodes"][d["i"]] = d
            elif line.startswith("REPLAY_CFG"):
                r["cfg"] = _kv(line)
            elif line.startswith("REPLAY_REQ"):
                r["req"] = _kv(line)
            elif line.startswith("REPLAY_ARB"):
                r["arb"] = _kv(line)
            elif line.startswith("REPLAY_VID"):
                r["vid"] = _kv(line)
            elif line.startswith("REPLAY_CAM"):
                r["cam"] = _kv(line)
            elif line.startswith("REPLAY "):
                r["lap"] = _kv(line)
            elif line.startswith("REPLAY_CHK["):
                r["chk"].append(line.strip())
            elif line.startswith("TB_P10_REPLAY:"):
                r["verdict"] = line.strip()
                for tok in line.split():
                    if tok.startswith("checks="):
                        r["checks"] = int(tok[7:])
                    if tok.startswith("errors="):
                        r["errors"] = int(tok[7:])
    return r


def report(outdir):
    """Merge the runs listed in OUTDIR/manifest.tsv into the REPLAY table.  Returns (checks, errors, text lines)."""
    man = []
    with open(os.path.join(outdir, "manifest.tsv"), "r") as f:
        for line in f:
            p = line.rstrip("\n").split("\t")
            if len(p) >= 9 and p[0] != "tag":
                man.append(dict(tag=p[0], job=p[1], layout=p[2], coal=p[3], lat=int(p[4]), video=int(p[5]), mode=p[6],
                                extra="" if p[7] == "-" else p[7], rc=int(p[8])))
    runs = {}
    for m in man:
        r = parse_run_log(os.path.join(outdir, m["tag"] + ".log"))
        if r is not None:
            r["m"] = m
            runs[m["tag"]] = r
    meta = {}
    for job in MODELS:
        for layout in ("chw", "interleaved"):
            for coal in ("run", "seg"):
                jp = os.path.join(outdir, "%s_%s_%s.json" % (job, layout, coal))
                if os.path.isfile(jp):
                    with open(jp, "r") as f:
                        meta[(job, layout, coal)] = json.load(f)
    out = []
    checks = errors = 0
    for t, r in runs.items():
        checks += r["checks"]
        errors += r["errors"] + (0 if r["verdict"] and "PASS" in r["verdict"] and r["m"]["rc"] == 0 else 1)

    def find(job, layout, coal, lat, video, mode, extra=""):
        for t, r in runs.items():
            m = r["m"]
            if (m["job"], m["layout"], m["coal"], m["lat"], m["video"], m["mode"], m["extra"]) == (job, layout, coal, lat, video, mode, extra):
                return r
        return None

    vname = {0: "off", 100: "nominal", 150: "1.5x"}
    out.append("REPLAY_LEGEND paced = open-loop compute gaps (cycle_estimate_by_node.json, 1 engine cycle = 2 UI cycles), pool/output double "
               "buffering, node barrier, engine ports at the engine clock (1 read request / read beat / write beat per 2 UI cycles), "
               "<= 32 outstanding reads and writes, glue FIFO 32 beats; ddr_only = no compute gaps and ports at the UI rate (the DDR "
               "side alone); video nominal = display read 3.45 M beats/s + VFB write 1.72 M + camera ring 1.72 M (client 3, 512 beat "
               "FIFO) + CPU polling every 400 cycles; read latency L as set in the model (0 is floored at 1); native model default "
               "command-ready probability 200/256 with refresh = 0.75 commands/cycle unless the row says ideal_ready/rdyNNN")
    out.append("REPLAY_TABLE_HEAD columns: job layout coalesce mode(paced|ddr_only) read_lat video | lap_cycles lap_ms(100MHz) native_cmds "
               "cmds_per_cycle ddr_util(cmds/ready cycle) max_outstanding_rd waited_for_credit c2_wait_max c3_wait_max | "
               "vfb_rd_lat_max(cyc) vfb_underruns vfb_drops cam_fifo_max(of 512) cam_age_max(cyc) page_changes cpu_reads cpu_writes")
    order = sorted(runs.values(), key=lambda r: (MODELS.index(r["m"]["job"]), r["m"]["layout"], r["m"]["coal"], r["m"]["extra"],
                                               r["m"]["mode"], r["m"]["video"], r["m"]["lat"]))
    for r in order:
        m = r["m"]
        if "lap" not in r:
            out.append("REPLAY_TABLE %s %s %s %s L=%d V=%s NO_RESULT verdict=%s" % (m["job"], m["layout"], m["coal"], m["mode"], m["lat"],
                                                                              vname.get(m["video"], m["video"]), r["verdict"]))
            continue
        lap, arb, vid, cam = r["lap"], r.get("arb", {}), r.get("vid", {}), r.get("cam", {})
        out.append("REPLAY_TABLE %s %s %s %s%s L=%d V=%s | lap_cycles=%d lap_ms=%.3f cmds=%d cmds_per_cycle=%.3f ddr_util=%.3f max_out_rd=%s "
                   "credit_wait=%s c2_wait_max=%s c3_wait_max=%s | vfb_lat_max=%s underruns=%s drops=%s cam_fifo_max=%s cam_age_max=%s page_changes=%s cpu_reads=%s cpu_writes=%s" % (
                       m["job"], m["layout"], m["coal"], m["mode"], ("+" + m["extra"]) if m["extra"] else "", m["lat"],
                       vname.get(m["video"], m["video"]), lap["lap_cycles"], lap["lap_ms"], lap["cmds_issued"], lap["cmds_per_cycle"],
                       lap["ddr_util"], arb.get("max_outstanding_reads"), arb.get("waited_for_credit"), arb.get("c2_wait_max"),
                       arb.get("c3_wait_max"), vid.get("v0_lat_max"), vid.get("underruns"), (vid.get("drop_full", 0) + vid.get("drop_img", 0)),
                       cam.get("fifo_max"), cam.get("age_max"), lap.get("page_changes"), cam.get("cpu_reads"), cam.get("cpu_writes")))
    # per node: coarse, nominal video, run coalescing, all latencies
    for lat in (0, 8, 16):
        d = find("coarse", "chw", "run", lat, 100, "ddr_only")
        p = find("coarse", "chw", "run", lat, 100, "paced")
        mt = meta.get(("coarse", "chw", "run"))
        if not d or not p or not mt:
            continue
        out.append("REPLAY_NODE_HEAD coarse chw run L=%d nominal video: node name kind cmds | ddr_only_cycles compute_ui_cycles paced_cycles "
                   "paced_load_stall | verdict" % lat)
        nb = 0
        for i, nd in enumerate(mt["nodes"]):
            dn, pn = d["nodes"].get(i), p["nodes"].get(i)
            if not dn or not pn:
                continue
            comp = nd["est_eng"] * 2
            ddr = dn["elapsed"]
            flag = "DDR_BOUND" if ddr > comp else "ok"
            if pn["elapsed"] > 1.05 * comp:
                flag += "+PACED_STALL(%.0f%%)" % (100.0 * (pn["elapsed"] - comp) / comp)
            if ddr > comp:
                nb += 1
            out.append("REPLAY_NODE %d %s %s cmds=%d | ddr_only=%d compute_ui=%d paced=%d ld_stall=%d | %s" % (
                nd["gid"], nd["name"], nd["kind"], nd["cmds"], ddr, comp, pn["elapsed"], pn["ld_stall"], flag))
        out.append("REPLAY_NODE_SUM L=%d nodes_ddr_bound(ddr_only>compute)=%d of %d  sum_ddr_only=%d sum_compute_ui=%d sum_paced=%d" % (
            lat, nb, len(mt["nodes"]), sum(n["elapsed"] for n in d["nodes"].values()), sum(nd["est_eng"] * 2 for nd in mt["nodes"]),
            sum(n["elapsed"] for n in p["nodes"].values())))
    # verdict lines on feasibility
    for lat in (0, 8, 16):
        for v in (0, 100, 150):
            d = find("coarse", "chw", "run", lat, v, "ddr_only")
            p = find("coarse", "chw", "run", lat, v, "paced")
            if not d or not p or "lap" not in d or "lap" not in p:
                continue
            comp = p["req"]["compute_ui_cycles"]
            out.append("REPLAY_G2 coarse chw L=%d V=%s: ddr_only=%d cycles (%.2f ms, criterion <= 1.0e6 at L=16: %s) paced_lap=%.2f ms "
                       "compute_only=%.2f ms ddr_overhead=%.1f%% budget28.08ms: %s" % (
                           lat, vname[v], d["lap"]["lap_cycles"], d["lap"]["lap_ms"],
                           ("PASS" if d["lap"]["lap_cycles"] <= 1000000 else "FAIL") if lat == 16 else "n/a",
                           p["lap"]["lap_ms"], comp / 100000.0, 100.0 * (p["lap"]["lap_cycles"] - comp) / comp,
                           "within" if p["lap"]["lap_ms"] <= 28.08 else "ABOVE"))
    base = find("coarse", "chw", "run", 16, 100, "paced")
    best = find("coarse", "chw", "run", 0, 0, "paced", "bestddr")
    fast = find("coarse", "chw", "run", 16, 100, "paced", "fastports")
    bf = find("coarse", "chw", "run", 16, 100, "paced", "bestddr_fastports")
    if base and best and "lap" in base and "lap" in best:
        out.append("REPLAY_DDRCOST coarse paced lap L=16 nominal video = %.3f ms; best case (no video, ideal DDR ready, L=0) = %.3f ms: "
                   "DDR/video/model contention cost = %.3f ms (%.2f%% of the lap)" % (
                       base["lap"]["lap_ms"], best["lap"]["lap_ms"], base["lap"]["lap_ms"] - best["lap"]["lap_ms"],
                       100.0 * (base["lap"]["lap_ms"] - best["lap"]["lap_ms"]) / base["lap"]["lap_ms"]))
    if base and fast and "lap" in base and "lap" in fast:
        out.append("REPLAY_PORTCOST coarse paced lap with engine ports at the engine clock = %.3f ms, with ports at the UI rate "
                   "(compute gaps unchanged) = %.3f ms: engine-port share of the DW stall = %.3f ms%s" % (
                       base["lap"]["lap_ms"], fast["lap"]["lap_ms"], base["lap"]["lap_ms"] - fast["lap"]["lap_ms"],
                       (" ; with ideal DDR as well = %.3f ms" % bf["lap"]["lap_ms"]) if bf and "lap" in bf else ""))
    eff = []
    for label, extra in (("256+no-refresh", "ideal_ready"), ("200+refresh(default)", ""), ("160", "rdy160"), ("128", "rdy128"), ("96", "rdy96")):
        r = find("coarse", "chw", "run", 16, 100, "paced", extra)
        if r and "lap" in r:
            eff.append("p_ready=%s: lap %.2f ms (%.3f cmds/cycle)" % (label, r["lap"]["lap_ms"], r["lap"]["cmds_per_cycle"]))
    if eff:
        out.append("REPLAY_EFF coarse paced L=16 nominal video vs model command-ready probability (x/256): " + " | ".join(eff))
    d128 = find("coarse", "chw", "run", 16, 100, "ddr_only", "rdy128")
    if d128 and "lap" in d128:
        out.append("REPLAY_EFF coarse ddr_only L=16 nominal video at p_ready=128/256: %d cycles (%.2f ms)" % (d128["lap"]["lap_cycles"], d128["lap"]["lap_ms"]))
    for (layout, coal) in (("chw", "run"), ("chw", "seg"), ("interleaved", "run")):
        for lat in (0, 8, 16):
            tot = 0.0
            ok = True
            parts = []
            for job in MODELS:
                p = find(job, layout, coal, lat, 100, "paced")
                if not p or "lap" not in p:
                    ok = False
                    break
                tot += p["lap"]["lap_ms"]
                parts.append("%s=%.3f" % (job, p["lap"]["lap_ms"]))
            if ok:
                out.append("REPLAY_G2_FOUR %s %s L=%d paced one pass coarse+helmet+plate+ocr = %.2f ms (%s) vs G2 33.33 ms: %s" % (
                    layout, coal, lat, tot, " ".join(parts), "within" if tot <= 33.33 else "ABOVE"))
    return checks, errors, out


# ------------------------------------------------------------------------------------------ CLI
def main(argv=None):
    ap = argparse.ArgumentParser(description="DDR access-pattern generator for the coarse/helmet/plate/OCR lap replay "
                                             "(trace for tb_p10_ddr_replay; --help-model prints the pattern model)")
    ap.add_argument("--job", choices=MODELS)
    ap.add_argument("--layout", choices=("chw", "interleaved"), default="chw")
    ap.add_argument("--out", help="trace file to write")
    ap.add_argument("--json", help="write a node summary / totals JSON")
    ap.add_argument("--coalesce", choices=("run", "seg"), default="run")
    ap.add_argument("--rq-max", type=int, default=8, help="maximum beats of one read request (1..16; 8 = Plan chain length)")
    ap.add_argument("--params", choices=("cmd", "node"), default="cmd",
                    help="cmd: PARAM_FETCH of group g>0 before every command (design); node: once per node")
    ap.add_argument("--compute", choices=("auto", "json", "formula"), default="auto")
    ap.add_argument("--max-nodes", type=int, default=0, help="only the first N nodes of the job (quick runs)")
    ap.add_argument("--root", help="package FPGA root (default: two levels above this file / $EITS_FPGA_ROOT)")
    ap.add_argument("--vfb-bytes", type=int, default=786432)
    ap.add_argument("--cam-frame-bytes", type=int, default=230400)
    ap.add_argument("--cam-frames", type=int, default=4)
    ap.add_argument("--table", action="store_true", help="print the per-node summary")
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--quick", action="store_true", help="selftest: reduced matrix")
    ap.add_argument("--help-model", action="store_true", help="print the pattern/trace documentation")
    ap.add_argument("--report", metavar="OUTDIR", help="merge the runs of OUTDIR/manifest.tsv into the REPLAY table")
    a = ap.parse_args(argv)
    if a.help_model:
        print(__doc__)
        print(TRACE_LAYOUT)
        return 0
    if a.report:
        checks, errors, lines = report(a.report)
        for ln in lines:
            print(ln)
        print("REPLAY_REPORT runs_checks=%d runs_errors=%d" % (checks, errors))
        return 0
    try:
        if a.selftest:
            return selftest(a.root, a.quick)
        if not a.job:
            ap.error("--job is required (or --selftest)")
        if not 1 <= a.rq_max <= 16:
            ap.error("--rq-max must be 1..16")
        g = Gen(a.job, a.layout, a.coalesce, a.rq_max, a.compute, a.root, a.vfb_bytes, a.cam_frame_bytes,
                a.cam_frames, a.max_nodes or None, params=a.params)
    except PackageError as e:
        print("BLOCKED: %s" % e)
        return 3
    tot = g.totals()
    print("ddr_replay_ref job=%s layout=%s coalesce=%s rq_max=%d params=%s compute=%s nodes=%d cmds=%d heap_pages=%d" % (
        a.job, a.layout, a.coalesce, a.rq_max, a.params, g.compute, len(g.node_plans), len(g.cmds), g.heap_pages))
    brd = sum(tot[CLS_NAMES[k]][1] for k in RD_CLASSES)
    bwr = sum(tot[CLS_NAMES[k]][1] for k in WR_CLASSES)
    print("totals: read requests=%d beats=%d | write requests=%d beats=%d | native commands=%d | compute gap sum=%d eng cycles" % (
        sum(tot[CLS_NAMES[k]][0] for k in RD_CLASSES), brd, sum(tot[CLS_NAMES[k]][0] for k in WR_CLASSES), bwr,
        brd + bwr, g.wsum))
    for k in range(8):
        print("  class %-3s requests=%-8d beats=%-8d bytes=%d" % ((CLS_NAMES[k],) + tuple(g.stats[k])))
    if a.table:
        for r in g.node_table():
            print("  node %2d %-18s %-8s cmds=%-4d est_eng=%-7d %s" % (r["gid"], r["name"], r["kind"], r["cmds"], r["est_eng"],
                                                                    " ".join("%s=%d/%d/%d" % (k, v[0], v[1], v[2]) for k, v in r["stats"].items())))
    if a.out:
        nw = g.write_trace(a.out)
        print("trace written: %s (%d words)" % (a.out, nw))
    if a.json:
        with open(a.json, "w") as f:
            json.dump(dict(job=a.job, layout=a.layout, coalesce=a.coalesce, rq_max=a.rq_max, params=a.params, compute=g.compute,
                           totals=tot, compute_gap_sum=g.wsum, nodes=g.node_table(), heap_pages=g.heap_pages,
                           ring_bytes=g.ring_written, regions=[list(r) for r in g.regions]), f, indent=1)
    return 0


if __name__ == "__main__":
    sys.exit(main())
