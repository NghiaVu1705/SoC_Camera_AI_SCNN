#!/usr/bin/env python3
"""p10_mean_ref.py - independent reference and vector generator for the P10 mean frontends
(Verification plan VM-05b: node gap6 = MEAN36 and node height_mean2 = MEAN2, bit-exact vs golden).

The two DUTs are eits_p10_mean6x6_frontend (96 ch = 8 groups x 12 lanes, 36 samples/group, 288 input
beats, 8 output beats) and eits_p10_mean2_frontend (128 ch = 11 groups x 12 lanes, 40 columns, 2
samples/column, 880 input beats, 440 output beats, last group lane mask 0x0FF). Python 3.9, standard
library only (no numpy).

Expected values never come from the RTL. Three sources are used and cross-checked:
  * the golden tensors (golden_io.py, SHA-256 checked): input = node_output of the producer node,
    expected = node_output of the MEAN node, both cases of both models;
  * this file's integer reference of the mean arithmetic, derived from the layer programs
    ("(sum+18)//36 over exactly 6x6" and "(a+b+1)//2 over exactly 2 rows", inputs non-negative S8)
    and from Spec "Hop dong so" (t=(sum+18)>>2, floor(t*1821/2^14); (sum+1)>>1);
  * the 84-node program map (program.map.json written by gen_p10_program.py): every node with
    op == MEAN is found there, and its profile / ids / shapes are cross-checked against the layer
    programs and the golden manifest.
The reference must reproduce the golden outputs from the golden inputs before any vector is written.

Subcommands
  selftest                              offline self-checks of the reference and of the checker logic
  gen   --map MAP --out VECDIR          build the vector files (m6_*.txt/hex, m2_*.txt/hex, golden_runs.json)
  check --map MAP --vec VECDIR --dump DUMPDIR
                                        rebuild the committed output tensors from the TB dump files and
                                        compare them with the golden node_output files (tensor level)
  rtlmut --src SRCDIR --out MUTDIR      write one-fault copies of the MEAN frontend/vector DUT files for
                                        the qualification run of the TB; the package RTL is only read
Exit status: 0 ok, 1 FAIL, 2 usage, 3 BLOCKED (golden data absent). Nothing is written outside --out.

Vector files (one set per DUT, tag m6 / m2), consumed by Verification/p10/tb_p10_mean_golden.v
  <tag>_runs.txt   first line "nstim nexp nruns", then one run per line:
                   name kind node in_base n_in out_base n_out in_mode in_par out_mode out_par seed a0 a1 a2
  <tag>_stim.hex   one 144-bit word per input beat   {tag[31:0], 4'b0, mask[11:0], data[95:0]}
  <tag>_exp.hex    one 168-bit word per output beat  {6'b0, col[5:0], group[3:0], tag[31:0], err[11:0], mask[11:0], data[95:0]}
  kind 0 normal run (a2 = extra cycles start is held)   1 reset after a0 accepted beats (+a2 cycles)
       2 fault run: beat a0 is bad (negative S8 lane, or tag / lane mask change inside the packet)
  flags a1: 1 early offer, 2 overrun offer, 4 chained run, 8 offer after done, 16 dump outputs,
            32 offer together with start, 64 keep in_valid through reset, 128 measure latency
  in_mode 0 none, 1 random gaps, 2 constant gap in_par, 3 long gap in_par before one beat per packet
  out_mode 0 always ready, 1 random (in_par/16), 2 periodic, 3 held low for out_par cycles, 4 hold each beat
"""
import argparse
import json
import os
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.normpath(os.path.join(HERE, "..", "analysis")))
import golden_io as gio  # noqa: E402

OP_MEAN = 3
PROFILE_KIND = {5: "MEAN36", 6: "MEAN2"}
LAYER_CLASS = {"MEAN36": "mean_fixed_6x6", "MEAN2": "height_mean_fixed2"}
LAYER_FORMULA = {"MEAN36": "(sum+18)//36 over exactly 6x6; inputs must be non-negative S8",
                 "MEAN2": "(a+b+1)//2 over exactly 2 rows; inputs must be non-negative S8"}
# MEAN36 / MEAN2 geometry of the two frontends (INTERFACE.md 4.14 / 4.15)
GEOM = {
    "MEAN36": dict(mode=6, tag="m6", ng=8, nc=1, spp=36),
    "MEAN2": dict(mode=2, tag="m2", ng=11, nc=40, spp=2),
}
MAX_SUM36 = 36 * 127          # largest sum of 36 non-negative S8 samples
LANES = 12
MASK64 = (1 << 64) - 1

F_EARLY, F_OVERRUN, F_CHAIN, F_AFTERDONE, F_DUMP, F_SIMUL, F_HOLDRST, F_LAT = (
    1, 2, 4, 8, 16, 32, 64, 128)
# stall variants (in_mode, in_par, out_mode, out_par)
VARIANTS = [
    (0, 0, 0, 0),        # v0 full speed
    (1, 0, 1, 8),        # v1 random input gaps, output ready 8/16
    (3, 40, 3, 150),     # v2 long mid-packet gaps, output held low for the first 150 cycles
    (2, 2, 4, 3),        # v3 two idle cycles per beat, every output held 3 cycles
]


class MeanRefError(Exception):
    pass


# ------------------------------------------------------------------ reference arithmetic
def mean36_ref(total):
    """Layer program formula '(sum+18)//36' (Spec: MEAN36)."""
    return (total + 18) // 36


def mean36_hw_form(total):
    """Spec 'Hop dong so': t=(sum+18)>>2, floor(t*1821/2^14) (no '*' or '/' in the RTL)."""
    t = (total + 18) >> 2
    return (t * 1821) >> 14


def mean2_ref(a, b):
    """Layer program formula '(a+b+1)//2' (Spec: MEAN2)."""
    return (a + b + 1) // 2


def mean2_hw_form(a, b):
    return (a + b + 1) >> 1


def check_forms():
    """The hardware formulation equals the layer-program formula over the whole domain."""
    n36 = 0
    for s in range(MAX_SUM36 + 1):
        if mean36_ref(s) != mean36_hw_form(s):
            raise MeanRefError("MEAN36 forms differ at sum=%d" % s)
        if not 0 <= mean36_ref(s) <= 127:
            raise MeanRefError("MEAN36 result outside S8 at sum=%d" % s)
        n36 += 1
    n2 = 0
    for a in range(128):
        for b in range(128):
            if mean2_ref(a, b) != mean2_hw_form(a, b) or not 0 <= mean2_ref(a, b) <= 127:
                raise MeanRefError("MEAN2 forms differ at a=%d b=%d" % (a, b))
            n2 += 1
    return n36, n2


# ----------------------------------------------------------------------------- RNG
class Rng(object):
    """xorshift64* - deterministic and independent of the interpreter version."""

    def __init__(self, seed):
        self.s = ((seed + 1) * 0x9E3779B97F4A7C15 + 0x1234567) & MASK64 or 1

    def next64(self):
        x = self.s
        x ^= x >> 12
        x ^= (x << 25) & MASK64
        x ^= x >> 27
        self.s = x
        return (x * 0x2545F4914F6CDD1D) & MASK64

    def u32(self):
        return self.next64() >> 32

    def below(self, n):
        return self.u32() % n

    def shuffle(self, lst):
        for i in range(len(lst) - 1, 0, -1):
            j = self.below(i + 1)
            lst[i], lst[j] = lst[j], lst[i]


def decompose(total, n, rng):
    """n values in [0,127] with the given sum, randomly spread (random pair transfers)."""
    if not 0 <= total <= 127 * n:
        raise MeanRefError("cannot split %d into %d S8 samples" % (total, n))
    q, r = divmod(total, n)
    v = [q + 1] * r + [q] * (n - r)
    rng.shuffle(v)
    for _ in range(2 * n):
        i, j = rng.below(n), rng.below(n)
        if i == j:
            continue
        room = min(v[i], 127 - v[j])
        if room <= 0:
            continue
        d = 1 + rng.below(room)
        v[i] -= d
        v[j] += d
    if sum(v) != total or min(v) < 0 or max(v) > 127:
        raise MeanRefError("decompose broke the sum")
    return v


# --------------------------------------------------------------------- packet helpers
def pack_lanes(lanes):
    """12 S8 lane values -> 96-bit integer, lane 0 in the least significant byte."""
    if len(lanes) != LANES:
        raise MeanRefError("need %d lanes" % LANES)
    v = 0
    for i, x in enumerate(lanes):
        if not -128 <= x <= 127:
            raise MeanRefError("lane value %d is not S8" % x)
        v |= (x & 0xFF) << (8 * i)
    return v


def unpack_lanes(word):
    return [(word >> (8 * i)) & 0xFF for i in range(LANES)]


def group_mask(g, channels):
    """Lane mask of channel group g of a tensor with `channels` channels (last group partial)."""
    n = max(0, min(LANES, channels - LANES * g))
    return (1 << n) - 1


def ref_beat(kind, pk):
    """Expected output beat (data, mask, err, tag, group, col) of one packet, from the reference.
    pk["mask"] is the mask fed with the beats; pk["exp_mask"] (default: the same) is the mask the
    frontend must report (MEAN2 group 10: ICD 4.15 'the last group uses lane mask 0x0FF')."""
    emask = pk.get("exp_mask", pk["mask"])
    lanes = []
    for l in range(LANES):
        if not (emask >> l) & 1:
            lanes.append(0)
            continue
        vals = [s[l] for s in pk["samples"]]
        if min(vals) < 0:
            raise MeanRefError("reference given a negative sample")
        if kind == "MEAN36":
            lanes.append(mean36_ref(sum(vals)))
        else:
            lanes.append(mean2_ref(vals[0], vals[1]))
    return (pack_lanes(lanes), emask, 0, pk["tag"], pk["g"], pk["col"])


class Dut(object):
    """Stimulus/expected arrays and run table of one frontend."""

    def __init__(self, kind, node_id):
        g = GEOM[kind]
        self.kind, self.node = kind, node_id
        self.tag, self.ng, self.nc, self.spp = g["tag"], g["ng"], g["nc"], g["spp"]
        self.nin = self.ng * self.nc * self.spp
        self.nout = self.ng * self.nc
        self.stim, self.exp, self.runs = [], [], []
        self.used_tags = {}

    def add_dataset(self, packets, exp_beats=None):
        """Append the beats of `packets` (feed order) and their expected output beats."""
        if len(packets) != self.nout:
            raise MeanRefError("dataset has %d packets, DUT needs %d" % (len(packets), self.nout))
        in_base, out_base = len(self.stim), len(self.exp)
        for pk in packets:
            if len(pk["samples"]) != self.spp:
                raise MeanRefError("packet with %d samples" % len(pk["samples"]))
            for lanes in pk["samples"]:
                self.stim.append((pack_lanes(lanes), pk["mask"], pk["tag"]))
        exp = exp_beats if exp_beats is not None else [ref_beat(self.kind, pk) for pk in packets]
        self.exp.extend(exp)
        return dict(in_base=in_base, n_in=self.nin, out_base=out_base, n_out=self.nout)

    def add_run(self, name, kind, ds, var=(0, 0, 0, 0), seed=None, a0=0, a1=0, a2=0,
                n_in=None, n_out=None):
        if len(name) > 23 or " " in name:
            raise MeanRefError("run name %r" % name)
        inm, inp, outm, outp = var
        self.runs.append(dict(
            name=name, kind=kind, node=self.node, in_base=ds["in_base"],
            n_in=ds["n_in"] if n_in is None else n_in, out_base=ds["out_base"],
            n_out=ds["n_out"] if n_out is None else n_out, inm=inm, inp=inp, outm=outm,
            outp=outp, seed=(len(self.runs) * 7919 + 13) if seed is None else seed,
            a0=a0, a1=a1, a2=a2))

    def packets_from(self, sample_fn, mask_fn, tag_fn):
        pks = []
        for g in range(self.ng):
            for col in range(self.nc):
                pks.append(dict(g=g, col=col, mask=mask_fn(g), tag=tag_fn(g, col),
                                samples=sample_fn(g, col)))
        return pks

    def write(self, outdir):
        tag = self.tag
        if len(self.stim) > 65536 or len(self.exp) > 65536 or len(self.runs) > 512:
            raise MeanRefError("%s vector set exceeds the TB memories" % tag)
        with open(os.path.join(outdir, tag + "_stim.hex"), "w") as f:
            for data, mask, tg in self.stim:
                f.write("%08x%04x%024x\n" % (tg, mask & 0xFFF, data))
        with open(os.path.join(outdir, tag + "_exp.hex"), "w") as f:
            for data, mask, err, tg, g, col in self.exp:
                word = data | (mask << 96) | (err << 108) | (tg << 120) | (g << 152) | (col << 156)
                f.write("%042x\n" % word)
        with open(os.path.join(outdir, tag + "_runs.txt"), "w") as f:
            f.write("%d %d %d\n" % (len(self.stim), len(self.exp), len(self.runs)))
            for r in self.runs:
                f.write("%s %d %d %d %d %d %d %d %d %d %d %d %d %d %d\n" % (
                    r["name"], r["kind"], r["node"], r["in_base"], r["n_in"], r["out_base"],
                    r["n_out"], r["inm"], r["inp"], r["outm"], r["outp"], r["seed"],
                    r["a0"], r["a1"], r["a2"]))


# -------------------------------------------------------------------- node discovery
def load_layer_programs():
    out = {}
    for m in gio.MODELS:
        path = os.path.join(gio.PKG_PROGRAMS, "layer_program_%s.json" % m)
        with open(path, "r") as f:
            out[m] = json.load(f)
    return out


def discover(map_path, golden):
    """Every MEAN node of the 84-node program, cross-checked three ways. Returns a list of dicts."""
    with open(map_path, "r") as f:
        pm = json.load(f)
    nodes = pm["nodes"]
    if pm["node_count"] != 84 or len(nodes) != 84:
        raise MeanRefError("program map has %d nodes, expected 84" % len(nodes))
    firsts = {m["name"]: m["node_first"] for m in pm["models"]}
    lps = load_layer_programs()
    found = []
    for n in nodes:
        if n["op"] != OP_MEAN:
            continue
        if n["profile"] not in PROFILE_KIND:
            raise MeanRefError("MEAN node %d has profile %r" % (n["id"], n["profile"]))
        kind = PROFILE_KIND[n["profile"]]
        model, li, name = n["model"], n["model_index"], n["name"]
        lp = lps[model]["nodes"][li]
        if lp["name"] != name or lp["class"] != LAYER_CLASS[kind]:
            raise MeanRefError("node %d: layer program says %s/%s" % (n["id"], lp["name"], lp["class"]))
        if lp.get("formula") != LAYER_FORMULA[kind]:
            raise MeanRefError("node %d: layer program formula %r differs from the reference"
                               % (n["id"], lp.get("formula")))
        if n["id"] != firsts[model] + li:
            raise MeanRefError("node %d: id != node_first(%s)+index" % (n["id"], model))
        prod_name = lp["inputs"][0]
        prod_idx = [x["name"] for x in lps[model]["nodes"]].index(prod_name)
        if n["dep_a"] != firsts[model] + prod_idx or n["dep_b"] != 255:
            raise MeanRefError("node %d: dep_a/dep_b disagree with the layer program" % n["id"])
        in_shape = tuple(lp["in_shape_chw"])
        out_shape = tuple(lp["out_shape_chw"])
        if in_shape != (n["Cin"], n["in_H"], n["in_W"]) or out_shape != (n["C"], n["H"], n["W"]):
            raise MeanRefError("node %d: program map shapes disagree with the layer program" % n["id"])
        g = GEOM[kind]
        want_in = (96, 6, 6) if kind == "MEAN36" else (128, 2, 40)
        if in_shape != want_in:
            raise MeanRefError("node %d: input shape %r is not what the frontend handles (%r)"
                               % (n["id"], in_shape, want_in))
        if in_shape[0] > g["ng"] * LANES or out_shape[2] != g["nc"]:
            raise MeanRefError("node %d does not fit the frontend geometry" % n["id"])
        cases = golden.cases(model)
        for case in cases:
            ein = golden.entry(model, case, "node_output", prod_name)
            eout = golden.entry(model, case, "node_output", name)
            if ein.shape != in_shape or eout.shape != out_shape or ein.dtype != "|i1" \
                    or eout.dtype != "|i1":
                raise MeanRefError("golden %s/%s shapes/dtypes disagree with node %d"
                                   % (model, case, n["id"]))
        found.append(dict(id=n["id"], kind=kind, model=model, index=li, name=name,
                          producer=prod_name, dep_a=n["dep_a"], C=n["C"], in_shape=in_shape,
                          out_shape=out_shape, cases=cases))
    # reverse direction: every layer-program node with a MEAN class is in the map
    for m, lp in lps.items():
        for i, x in enumerate(lp["nodes"]):
            if x["class"] in LAYER_CLASS.values() and (firsts[m] + i) not in [f["id"] for f in found]:
                raise MeanRefError("layer program %s node %s is a mean but not in the program map"
                                   % (m, x["name"]))
    if len(found) != 2 or sorted(f["id"] for f in found) != [58, 81] \
            or {f["id"]: f["kind"] for f in found} != {58: "MEAN36", 81: "MEAN2"}:
        raise MeanRefError("expected exactly node 58 (MEAN36) and node 81 (MEAN2), found %r"
                           % [(f["id"], f["kind"]) for f in found])
    found.sort(key=lambda f: f["id"])
    return found


# --------------------------------------------------------------------- golden packets
def golden_packets(node, golden, case):
    """Packets in the order a node executor feeds the frontend (group-major, column, sample)."""
    g = GEOM[node["kind"]]
    tin = golden.node_output(node["model"], case, node["producer"])
    tout = golden.node_output(node["model"], case, node["name"])
    if min(tin.values()) < 0:
        raise MeanRefError("golden input of node %d has a negative sample" % node["id"])
    C = node["C"]
    pks, exp = [], []
    for grp in range(g["ng"]):
        c0 = LANES * grp
        mask = group_mask(grp, C)
        for col in range(g["nc"]):
            if node["kind"] == "MEAN36":
                # tile(): per pixel in raster order the 12 lanes of channels c0.. (sample-major)
                samples = tin.tile(c0, LANES, 0, 0, 6, 6)
                exp_lanes = tout.lanes(0, 0, c0, LANES)
            else:
                samples = tin.tile(c0, LANES, 0, col, 2, 1)
                exp_lanes = tout.lanes(0, col, c0, LANES)
            tag = (node["id"] << 16) | (grp << 8) | col
            pk = dict(g=grp, col=col, mask=mask, tag=tag, samples=samples)
            pks.append(pk)
            exp.append((pack_lanes([v if (mask >> i) & 1 else 0 for i, v in enumerate(exp_lanes)]),
                        mask, 0, tag, grp, col))
    return pks, exp


# ---------------------------------------------------------------- synthetic datasets
MASK_CHOICES = [0xFFF, 0xFFF, 0xFFF, 0xFFF, 0x000, 0x001, 0x800, 0x0FF, 0xF00, 0x555, 0xAAA,
                0x00F, 0xFF0, 0x7FF, 0xFFE]


def garbage(rng):
    """Any S8 value, negative included: what a lane that the mask switches off may carry."""
    return rng.below(256) - 128


def lane_values(dtype, spp, rng):
    """spp samples of one lane for one packet; dtype selects the distribution."""
    if dtype == 0:
        return [rng.below(128) for _ in range(spp)]
    if dtype == 1:                                   # sparse, ReLU-like
        return [0 if rng.below(10) < 7 else min(rng.below(128), rng.below(128)) for _ in range(spp)]
    if dtype == 2:
        return [rng.below(4) for _ in range(spp)]
    if dtype == 3:
        return [120 + rng.below(8) for _ in range(spp)]
    if dtype == 4:                                   # constant: exact multiple of the divisor
        v = rng.below(128)
        return [v] * spp
    return [127 if rng.below(2) else 0 for _ in range(spp)]


def make_masks(dut, rng, style, k):
    """Lane mask per group. MEAN2: group 10 always 0x0FF (Spec/ICD: the last group uses 0x0FF)."""
    masks = []
    for g in range(dut.ng):
        if style == "full":
            m = 0xFFF
        elif style == "rand":
            m = MASK_CHOICES[rng.below(len(MASK_CHOICES))] if rng.below(4) else rng.below(4096)
        else:                                        # "partial": channels not a multiple of 12
            m = 0xFFF
        if g == dut.ng - 1:
            if dut.kind == "MEAN2":
                m = 0x0FF
            elif style == "partial":
                m = (0x00F, 0x001, 0x3FF)[k % 3]      # C = 100, 85, 106 style tails
        masks.append(m)
    return masks


def random_packets(dut, rng, dtype, style, k):
    """One random dataset: distribution `dtype`, mask style, unique tags (k picks the tag scheme)."""
    masks = make_masks(dut, rng, style, k)
    pks = []
    for g in range(dut.ng):
        for col in range(dut.nc):
            samples = [[0] * LANES for _ in range(dut.spp)]
            for l in range(LANES):
                vals = lane_values(dtype, dut.spp, rng)
                for s in range(dut.spp):
                    samples[s][l] = vals[s] if (masks[g] >> l) & 1 else garbage(rng)
            i = g * dut.nc + col
            if k % 5 == 4:                           # odd tags: all-zero, all-one, sign bits, hashed
                tag = ([0x00000000, 0xFFFFFFFF, 0x80000000, 0x7FFFFFFF] + [0] * (dut.nout))[i] \
                    if i < 4 else (0x9E3779B1 * (i + 1)) & 0xFFFFFFFF
            else:
                tag = 0xA0000000 | ((k & 0xFFF) << 16) | (g << 8) | col
            pks.append(dict(g=g, col=col, mask=masks[g], tag=tag, samples=samples))
    tags = [pk["tag"] for pk in pks]
    if len(set(tags)) != len(tags):
        raise MeanRefError("duplicate tags in a synthetic dataset")
    return pks


def forced_mask_packets(dut, rng):
    """MEAN2: the caller feeds mask 0xFFF in every group, lanes 8..11 of group 10 carry garbage;
    the frontend must still report mask 0x0FF there and zero the lanes (ICD 4.15)."""
    pks = random_packets(dut, rng, 0, "full", 7)
    for pk in pks:
        if pk["g"] == dut.ng - 1:
            pk["mask"] = 0xFFF
            pk["exp_mask"] = 0x0FF
    return pks


def exhaustive_packets36(rng, run, sums_by_run):
    """One MEAN36 run whose 96 lane slots hold the next 96 sums of the shuffled sum list."""
    sums = sums_by_run[run]
    pks = []
    for g in range(8):
        lane_samples = []
        for l in range(LANES):
            lane_samples.append(decompose(sums[g * LANES + l], 36, rng))
        samples = [[lane_samples[l][s] for l in range(LANES)] for s in range(36)]
        pks.append(dict(g=g, col=0, mask=0xFFF, tag=0xE0000000 | (run << 8) | g, samples=samples))
    return pks


def exhaustive_packets2(rng, run, pairs_by_run):
    """One MEAN2 run: the valid lane slots hold the next (a,b) pairs; masked lanes get filler."""
    pairs = pairs_by_run[run]
    k = 0
    pks = []
    for g in range(11):
        mask = 0xFFF if g < 10 else 0x0FF
        for col in range(40):
            s0, s1 = [0] * LANES, [0] * LANES
            for l in range(LANES):
                if (mask >> l) & 1:
                    s0[l], s1[l] = pairs[k]
                    k += 1
                else:                                # masked lane: any byte, negative included
                    s0[l], s1[l] = garbage(rng), garbage(rng)
            pks.append(dict(g=g, col=col, mask=mask, tag=0xE2000000 | (run << 16) | (g << 8) | col,
                            samples=[s0, s1]))
    if k != len(pairs):
        raise MeanRefError("exhaustive MEAN2 run consumed %d of %d pairs" % (k, len(pairs)))
    return pks


def coverage_sums36(dut):
    """Distinct lane sums seen in the MEAN36 exhaustive runs, recomputed from the stimulus beats."""
    seen = set()
    for r in dut.runs:
        if not r["name"].startswith("e6_"):
            continue
        for g in range(8):
            for l in range(LANES):
                tot = 0
                for s in range(36):
                    data = dut.stim[r["in_base"] + g * 36 + s][0]
                    v = (data >> (8 * l)) & 0xFF
                    tot += v
                seen.add(tot)
    return seen


def coverage_pairs2(dut):
    seen = set()
    for r in dut.runs:
        if not r["name"].startswith("e2_"):
            continue
        for g in range(11):
            lanes = 12 if g < 10 else 8
            for col in range(40):
                b = r["in_base"] + (g * 40 + col) * 2
                for l in range(lanes):
                    seen.add((((dut.stim[b][0] >> (8 * l)) & 0xFF),
                              ((dut.stim[b + 1][0] >> (8 * l)) & 0xFF)))
    return seen


# --------------------------------------------------------------------------- gen
def mask_coverage(dut):
    """Distinct lane masks fed to the DUT, recomputed from the stimulus words."""
    return sorted(set(m for _, m, _ in dut.stim))


def masked_negative_bytes(dut):
    """Number of masked-off lanes whose byte has the sign bit set (negative garbage that must not fault)."""
    n = 0
    for data, mask, _ in dut.stim:
        for l in range(LANES):
            if not (mask >> l) & 1 and (data >> (8 * l)) & 0x80:
                n += 1
    return n


def build_bad_dataset(dut, base_pks, a0, how, lane=0, value=0):
    """First a0+1 beats of a dataset whose last beat (index a0) is bad; expected outputs = the packets
    that end before it. how: 'neg' a negative S8 value in an active lane (Spec: negative lane = fault);
    'tag' / 'mask' the tag / lane mask changes inside a packet (canonical packet-continuation check)."""
    beats = []
    for pk in base_pks:
        for lanes in pk["samples"]:
            beats.append([list(lanes), pk["mask"], pk["tag"]])
    beats = beats[:a0 + 1]
    if not 0 <= a0 < len(beats):
        raise MeanRefError("bad beat index %d" % a0)
    if how == "neg":
        if ((beats[a0][1] >> lane) & 1) == 0:
            raise MeanRefError("negative lane must sit in an unmasked lane")
        beats[a0][0][lane] = value
    elif how == "tag":
        if a0 % dut.spp == 0:
            raise MeanRefError("a tag change must fall inside a packet")
        beats[a0][2] ^= 0x00010000
    elif how == "mask":
        if a0 % dut.spp == 0:
            raise MeanRefError("a mask change must fall inside a packet")
        beats[a0][1] ^= 0x400
    else:
        raise MeanRefError("unknown bad-beat kind %r" % how)
    in_base = len(dut.stim)
    for lanes, mask, tag in beats:
        dut.stim.append((pack_lanes(lanes), mask, tag))
    return dict(in_base=in_base, n_in=a0 + 1, out_base=None, n_out=a0 // dut.spp)


def gen(map_path, outdir, golden_dir=None):
    golden = gio.Golden(golden_dir)
    n36, n2 = check_forms()
    print("MEANREF: forms equal: MEAN36 (sum+18)//36 == (((sum+18)>>2)*1821)>>14 over sums 0..%d (%d), "
          "MEAN2 (a+b+1)//2 == (a+b+1)>>1 over all %d (a,b) pairs, results within S8"
          % (MAX_SUM36, n36, n2))
    nodes = discover(map_path, golden)
    for nd in nodes:
        print("MEANREF: node %d %s/%s %s C=%d in=%s out=%s dep_a=%d (%s) cases=%s" % (
            nd["id"], nd["model"], nd["name"], nd["kind"], nd["C"],
            "x".join(map(str, nd["in_shape"])), "x".join(map(str, nd["out_shape"])), nd["dep_a"],
            nd["producer"], ",".join(nd["cases"])))
    os.makedirs(outdir, exist_ok=True)
    duts = {}
    golden_runs = []
    refchecks = 0
    for nd in nodes:
        dut = Dut(nd["kind"], nd["id"])
        duts[nd["kind"]] = dut
        t6 = nd["kind"] == "MEAN36"
        p = dut.tag[1]                                # '6' or '2'
        gds = {}
        # ---- golden datasets: the reference must reproduce the golden before use
        for case in nd["cases"]:
            pks, exp = golden_packets(nd, golden, case)
            for pk, e in zip(pks, exp):
                if ref_beat(nd["kind"], pk) != e:
                    raise MeanRefError("reference differs from golden: node %d %s group %d col %d"
                                       % (nd["id"], case, pk["g"], pk["col"]))
                refchecks += LANES
            gds[case] = (dut.add_dataset(pks, exp), pks)
            print("MEANREF: oracle reproduces golden node %d %s/%s: %d output beats, %d elements" % (
                nd["id"], nd["model"], case, len(exp), nd["C"] * nd["out_shape"][2]))
        c0, c1 = nd["cases"][0], nd["cases"][1]
        # ---- golden runs: both cases x four stall variants, plus protocol variants
        for case in (c0, c1):
            for vi, var in enumerate(VARIANTS):
                name = "g%s_%s_v%d" % (p, case, vi)
                dut.add_run(name, 0, gds[case][0], var, a1=F_DUMP | (F_LAT if vi == 0 else 0))
                golden_runs.append(dict(run=name, dut=dut.tag, kind=nd["kind"], model=nd["model"], case=case,
                                        node=nd["name"], node_id=nd["id"], C=nd["C"],
                                        out_shape=list(nd["out_shape"])))
        probes = [("early", F_EARLY | F_SIMUL, c0, VARIANTS[0], 0),
                  ("overrun", F_OVERRUN, c1, VARIANTS[1], 0),
                  ("afterdone", F_AFTERDONE, c0, VARIANTS[3], 0),
                  ("chain_a", F_CHAIN, c0, VARIANTS[0], 0), ("chain_b", F_CHAIN, c1, VARIANTS[1], 0),
                  ("chain_c", F_CHAIN | F_SIMUL, c0, VARIANTS[0], 0),
                  ("simul", F_SIMUL, c1, VARIANTS[2], 0),
                  ("starthold", 0, c1, VARIANTS[1], 3)]            # start held 4 cycles, ignored while busy
        for label, fl, case, var, hold in probes:
            name = "g%s_%s" % (p, label)
            dut.add_run(name, 0, gds[case][0], var, a1=F_DUMP | fl, a2=hold)
            golden_runs.append(dict(run=name, dut=dut.tag, kind=nd["kind"], model=nd["model"], case=case,
                                    node=nd["name"], node_id=nd["id"], C=nd["C"],
                                    out_shape=list(nd["out_shape"])))
        rng = Rng(1000 + nd["id"])
        # ---- exhaustive arithmetic
        if t6:
            slots = 48 * 96
            sums = list(range(MAX_SUM36 + 1))
            rng.shuffle(sums)
            filler = list(range(MAX_SUM36 + 1))
            rng.shuffle(filler)
            sums += filler[:slots - len(sums)]
            sums_by_run = [sums[r * 96:(r + 1) * 96] for r in range(48)]
            for r in range(48):
                pks = exhaustive_packets36(rng, r, sums_by_run)
                dut.add_run("e6_%02d" % r, 0, dut.add_dataset(pks), VARIANTS[r % 4])
        else:
            pairs = [(a, b) for a in range(128) for b in range(128)]
            rng.shuffle(pairs)
            per_run = 10 * 12 * 40 + 8 * 40
            filler = list(pairs)
            rng.shuffle(filler)
            allp = pairs + filler[:4 * per_run - len(pairs)]
            pairs_by_run = [allp[r * per_run:(r + 1) * per_run] for r in range(4)]
            for r in range(4):
                pks = exhaustive_packets2(rng, r, pairs_by_run)
                dut.add_run("e2_%d" % r, 0, dut.add_dataset(pks), VARIANTS[r % 4])
        # ---- random data: distributions x mask styles
        styles = (["full"] * 6 + ["rand"] * 12 + ["partial"] * 6 + ["rand"] * 6) if t6 \
            else (["full"] * 4 + ["rand"] * 8)
        for r, style in enumerate(styles):
            dtype = r % 6
            pks = random_packets(dut, rng, dtype, style, r)
            dut.add_run("r%s_%02d_t%d%s" % (p, r, dtype, style[0]), 0, dut.add_dataset(pks),
                        VARIANTS[(r + 1) % 4])
        if not t6:                                   # caller mask 0xFFF in the last group
            pks = forced_mask_packets(dut, rng)
            dut.add_run("r2_forced_mask_g10", 0, dut.add_dataset(pks), VARIANTS[1])
        # ---- reset in the middle of a group / packet, each followed by a recovery run
        base_ds, base_pks = gds[c0]
        rec_ds = gds[c1][0]
        if t6:
            resets = [(1, 0, 0), (17, 3, 1), (35, 0, 0), (36, 0, 2), (37, 2, 2), (71, 1, 1),
                      (72, 0, 2), (100, 5, 0), (287, 0, 3), (288, 0, 3)]
        else:
            resets = [(1, 0, 0), (2, 3, 1), (3, 0, 0), (41, 0, 2), (79, 2, 1), (80, 0, 2),
                      (81, 1, 3), (400, 5, 0), (879, 0, 3), (880, 0, 2)]
        for k, (a0, a2, vi) in enumerate(resets):
            var = VARIANTS[vi]
            fl = F_HOLDRST if k % 2 else 0
            dut.add_run("rs%s_%d" % (p, a0), 1, base_ds, var, a0=a0, a1=fl, a2=a2)
            dut.add_run("rc%s_%d" % (p, a0), 0, rec_ds, VARIANTS[0], a1=F_DUMP)
            golden_runs.append(dict(run="rc%s_%d" % (p, a0), dut=dut.tag, kind=nd["kind"], model=nd["model"],
                                    case=c1, node=nd["name"], node_id=nd["id"], C=nd["C"],
                                    out_shape=list(nd["out_shape"])))
        # ---- negative lane (S8 < 0) -> fault, each followed by a recovery run
        if t6:
            negs = [(0, 0, -1), (17, 11, -128), (35, 5, -37), (36, 7, -2), (100, 3, -100), (287, 9, -64)]
        else:
            negs = [(0, 0, -1), (1, 11, -128), (2, 5, -37), (79, 7, -2), (439, 3, -100), (879, 7, -64)]
        bads = [("ng", a0, "neg", lane, val) for a0, lane, val in negs]
        # characterization: the canonical block also faults when tag or mask change inside a packet
        bads += [("tg", 17 if t6 else 1, "tag", 0, 0), ("mk", 17 if t6 else 1, "mask", 0, 0),
                 ("tg", 100 if t6 else 439, "tag", 0, 0), ("mk", 100 if t6 else 439, "mask", 0, 0)]
        for pre, a0, how, lane, val in bads:
            ds = build_bad_dataset(dut, base_pks, a0, how, lane, val)
            ds["out_base"] = base_ds["out_base"]
            dut.add_run("%s%s_%d" % (pre, p, a0), 2, ds, VARIANTS[1] if a0 % 2 else VARIANTS[0], a0=a0)
            dut.add_run("%sc%s_%d" % (pre[0] if pre != "ng" else "n", p, a0), 0, rec_ds, VARIANTS[0],
                        a1=F_DUMP)
            golden_runs.append(dict(run="%sc%s_%d" % (pre[0] if pre != "ng" else "n", p, a0), dut=dut.tag,
                                    kind=nd["kind"], model=nd["model"], case=c1, node=nd["name"],
                                    node_id=nd["id"], C=nd["C"], out_shape=list(nd["out_shape"])))
    # ---- coverage proofs recomputed from the stimulus that is written
    d6, d2 = duts["MEAN36"], duts["MEAN2"]
    s36 = coverage_sums36(d6)
    if set(range(MAX_SUM36 + 1)) - s36:
        raise MeanRefError("MEAN36 exhaustive runs miss sums %r" % sorted(set(range(MAX_SUM36 + 1)) - s36)[:8])
    p2 = coverage_pairs2(d2)
    if len(p2) != 128 * 128:
        raise MeanRefError("MEAN2 exhaustive runs cover %d of 16384 pairs" % len(p2))
    print("MEANREF: coverage recomputed from the stimulus beats: MEAN36 %d/%d distinct lane sums, "
          "MEAN2 %d/16384 distinct (a,b) pairs" % (len(s36 & set(range(MAX_SUM36 + 1))), MAX_SUM36 + 1, len(p2)))
    m6, m2 = mask_coverage(d6), mask_coverage(d2)
    singles = [m for m in m6 if bin(m).count("1") == 1]
    if 0 not in m6 or len(singles) < 2 or not {0x00F, 0x001, 0x3FF} <= set(m6):
        raise MeanRefError("MEAN36 mask coverage too thin: %d masks, zero=%s, singles=%d"
                           % (len(m6), 0 in m6, len(singles)))
    if not {0xFFF, 0x0FF} <= set(m2) or len(m2) < 6:
        raise MeanRefError("MEAN2 mask coverage too thin: %r" % [hex(m) for m in m2])
    print("MEANREF: lane masks fed (recomputed from the stimulus): MEAN36 %d distinct (mask 0, %d single-lane, "
          "partial last groups 0x00F/0x001/0x3FF), MEAN2 %d distinct (incl. 0x0FF, 0xFFF)"
          % (len(m6), len(singles), len(m2)))
    g6, g2 = masked_negative_bytes(d6), masked_negative_bytes(d2)
    if g6 < 100 or g2 < 100:
        raise MeanRefError("too few negative bytes in masked lanes (MEAN36 %d, MEAN2 %d)" % (g6, g2))
    print("MEANREF: masked-off lanes carrying a negative byte (must not fault, output 0): MEAN36 %d, MEAN2 %d" % (g6, g2))
    for dut in (d6, d2):
        dut.write(outdir)
        nruns = {}
        for r in dut.runs:
            key = {0: "normal", 1: "reset", 2: "fault"}[r["kind"]]
            nruns[key] = nruns.get(key, 0) + 1
        print("MEANREF: %s (%s, node %d): %d runs %s, %d input beats, %d expected output beats" % (
            dut.tag, dut.kind, dut.node, len(dut.runs), nruns, len(dut.stim), len(dut.exp)))
    with open(os.path.join(outdir, "golden_runs.json"), "w") as f:
        json.dump(golden_runs, f, indent=1, sort_keys=True)
    print("MEANREF: GEN PASS (reference-vs-golden element checks=%d, golden runs listed=%d)"
          % (refchecks, len(golden_runs)))
    return 0


# ------------------------------------------------------------------------- check
def read_dump(path):
    """Parse the TB dump: 'OUT <run> <k> <group> <col> <mask> <err> <tag> <data24hex>'."""
    runs = {}
    with open(path, "r") as f:
        for ln, line in enumerate(f, 1):
            p = line.split()
            if not p:
                continue
            if len(p) != 9 or p[0] != "OUT":
                raise MeanRefError("%s:%d: malformed dump line %r" % (path, ln, line.strip()))
            runs.setdefault(p[1], []).append(dict(
                k=int(p[2]), g=int(p[3]), col=int(p[4]), mask=int(p[5], 16), err=int(p[6], 16),
                tag=int(p[7], 16), data=int(p[8], 16)))
    return runs


def rebuild_tensor(kind, C, W, beats):
    """Committed output beats -> flat CHW S8 list; every (channel, column) exactly once."""
    ng, nc = GEOM[kind]["ng"], GEOM[kind]["nc"]
    if len(beats) != ng * nc:
        raise MeanRefError("%d output beats, expected %d" % (len(beats), ng * nc))
    flat = [None] * (C * W)
    seen = set()
    for i, b in enumerate(beats):
        if b["k"] != i:
            raise MeanRefError("dump beat index %d out of order (got %d)" % (i, b["k"]))
        if (b["g"], b["col"]) in seen or b["g"] >= ng or b["col"] >= nc:
            raise MeanRefError("beat %d: duplicate or out-of-range label g=%d col=%d" % (i, b["g"], b["col"]))
        seen.add((b["g"], b["col"]))
        if b["err"]:
            raise MeanRefError("beat %d: out_error=%03x" % (i, b["err"]))
        for l, v in enumerate(unpack_lanes(b["data"])):
            c = LANES * b["g"] + l
            if not (b["mask"] >> l) & 1:
                if v != 0:
                    raise MeanRefError("beat %d: masked lane %d carries %d" % (i, l, v))
                continue
            if c >= C:
                raise MeanRefError("beat %d: valid lane %d beyond channel %d" % (i, l, C))
            idx = c * W + b["col"]
            if flat[idx] is not None:
                raise MeanRefError("channel %d column %d written twice" % (c, b["col"]))
            flat[idx] = v - 256 if v >= 128 else v
    if any(x is None for x in flat):
        raise MeanRefError("%d elements of the tensor were never committed" % flat.count(None))
    return flat


def check(map_path, vecdir, dumpdir, golden_dir=None):
    golden = gio.Golden(golden_dir)
    with open(os.path.join(vecdir, "golden_runs.json"), "r") as f:
        want = json.load(f)
    dumps = {}
    for tag in ("m6", "m2"):
        dumps.update(read_dump(os.path.join(dumpdir, tag + "_dump.txt")))
    checks = errors = 0
    for w in want:
        checks += 1
        name = w["run"]
        if name not in dumps:
            print("TENSOR: FAIL %s: no committed output in the dump" % name)
            errors += 1
            continue
        kind = w["kind"]
        C, H, W = w["out_shape"]
        try:
            flat = rebuild_tensor(kind, C, W, dumps[name])
        except MeanRefError as e:
            print("TENSOR: FAIL %s: %s" % (name, e))
            errors += 1
            continue
        exp = golden.node_output(w["model"], w["case"], w["node"])
        got_bytes = gio.flat_to_bytes(flat, "|i1")
        mm = gio.first_mismatch(got_bytes, exp.data, (C, H, W), "|i1")
        checks += C * W
        if mm is not None:
            print("TENSOR: FAIL %s: %s (%d elements differ)" % (
                name, gio.format_mismatch("%d" % w["node_id"], mm),
                gio.count_mismatches(got_bytes, exp.data, "|i1")))
            errors += 1
        else:
            print("TENSOR: PASS %s node %d %s/%s/%s %dx%dx%d bit-exact" % (
                name, w["node_id"], w["model"], w["case"], w["node"], C, H, W))
    extra = sorted(set(dumps) - set(w["run"] for w in want))
    if extra:
        print("TENSOR: FAIL dump has runs that gen did not list: %s" % ",".join(extra[:6]))
        errors += 1
    print("P10_MEAN_TENSOR: %s checks=%d errors=%d (golden runs compared=%d)" % (
        "PASS" if errors == 0 and checks else "FAIL", checks, errors, len(want)))
    return 0 if errors == 0 and checks else 1


# ------------------------------------------------------------------------ RTL mutants
# (id, file key, description, exact text that must occur once, replacement). The TB must FAIL on each
# one; a pattern that no longer matches (RTL text changed) is reported and is not counted.
RTL_FILES = {"mv": "rtl_canonical/eits_mean_vector.v",
             "mv6": "rtl_p10/eits_p10_mean_vector.v",
             "m6": "rtl_p10/eits_p10_mean6x6_frontend.v",
             "m2": "rtl_p10/eits_p10_mean2_frontend.v"}
RTL_MUTANTS = [
    ("CV1", "mv6", "MEAN36 rounding constant 18 -> 17", "13'd18 : 13'd1))", "13'd17 : 13'd1))"),
    ("CV2", "mv", "MEAN2 rounding constant 1 -> 0 (floor, not half-up)", "13'd18 : 13'd1))", "13'd18 : 13'd0))"),
    ("CV3", "mv6", "MEAN36 DSP multiplier constant 1821 -> 1819", "* 22'd1821;", "* 22'd1819;"),
    ("CV4", "mv", "MEAN2 quotient taken one bit too high", "s0_biased_sum_q[lane*13+1 +: 8];",
     "s0_biased_sum_q[lane*13+2 +: 8];"),
    ("CV5", "mv", "negative-lane detector ignores the lane mask",
     "in_lane_mask[check_lane]\n                && in_value[check_lane*8+7];", "in_value[check_lane*8+7];"),
    # the block zeroes a masked lane twice (biased sum and output): removing one gate is an equivalent
    # mutant, only the removal of both is observable
    ("CV6", "mv", "masked lanes neither cleared at the sum nor at the output",
     ["in_lane_mask[lane]\n                ? (sum_with_sample + ((in_kind == KIND_MEAN36) ? 13'd18 : 13'd1))\n                : 13'd0;",
      "!s0_mask_q[lane]\n                ? 8'd0 : ((s0_kind_q == KIND_MEAN36) ? mean36_value : mean2_value);"],
     ["(sum_with_sample + ((in_kind == KIND_MEAN36) ? 13'd18 : 13'd1));",
      "((s0_kind_q == KIND_MEAN36) ? mean36_value : mean2_value);"]),
    ("CV7", "mv6", "MEAN36 quotient field shifted", "{1'b0,product1821[20:14]}", "{1'b0,product1821[19:13]}"),
    ("CV8", "mv6", "MEAN36 accumulator one bit too narrow", "(accumulator_q[lane*13 +: 13] + sample_unsigned)",
     "(accumulator_q[lane*13 +: 12] + sample_unsigned)"),
    ("F6a", "m6", "in_last one sample early", "if (sample == 6'd35) begin", "if (sample == 6'd34) begin"),
    ("F6b", "m6", "run ends after group 6", "if (group == 3'd7) begin", "if (group == 3'd6) begin"),
    ("F6c", "m6", "in_ready ignores wait_out", "assign in_ready = busy_r && !wait_out && mv_in_ready;",
     "assign in_ready = busy_r && mv_in_ready;"),
    ("F6d", "m6", "done never asserted", "done_r <= 1'b1;", "done_r <= 1'b0;"),
    ("F6e", "m6", "out_group stuck at 0", "assign out_group = group;", "assign out_group = 3'd0;"),
    ("F6f", "m6", "reset leaves busy set", "busy_r    <= 1'b0;", "busy_r    <= 1'b1;"),
    ("F2a", "m2", "last column off by one", "if (col == 6'd39) begin", "if (col == 6'd38) begin"),
    ("F2b", "m2", "run ends after group 9", "if (group == 4'd10) begin", "if (group == 4'd9) begin"),
    ("F2c", "m2", "no forced last-group mask", "in_lane_mask & ((group == 4'd10) ? 12'h0FF : 12'hFFF);",
     "in_lane_mask;"),
    ("F2d", "m2", "in_ready ignores wait_out", "assign in_ready = busy_r && !wait_out && mv_in_ready;",
     "assign in_ready = busy_r && mv_in_ready;"),
    ("F2e", "m2", "out_col stuck at 0", "assign out_col   = col;", "assign out_col   = 6'd0;"),
    ("F2f", "m2", "done never asserted", "done_r <= 1'b1;", "done_r <= 1'b0;"),
]


def rtlmut(srcdir, outdir):
    """Write <outdir>/<id>/<basename> for every mutant whose pattern matches exactly once, and
    <outdir>/manifest.txt ('id key path description' per applied mutant; 'NOT-APPLIED id reason')."""
    texts = {}
    for key, rel in RTL_FILES.items():
        with open(os.path.join(srcdir, rel), "r") as f:
            texts[key] = f.read()
    os.makedirs(outdir, exist_ok=True)
    lines, applied = [], 0
    for mid, key, desc, old, new in RTL_MUTANTS:
        pairs = list(zip(old, new)) if isinstance(old, (list, tuple)) else [(old, new)]
        text, bad = texts[key], None
        for o, nw in pairs:
            n = text.count(o)
            if n != 1:
                bad = n
                break
            text = text.replace(o, nw)
        if bad is not None:
            lines.append("NOT-APPLIED %s pattern found %d times in %s" % (mid, bad, RTL_FILES[key]))
            continue
        d = os.path.join(outdir, mid)
        os.makedirs(d, exist_ok=True)
        path = os.path.join(d, os.path.basename(RTL_FILES[key]))
        with open(path, "w") as f:
            f.write(text)
        lines.append("%s %s %s %s" % (mid, key, path, desc.replace(" ", "_")))
        applied += 1
    with open(os.path.join(outdir, "manifest.txt"), "w") as f:
        f.write("\n".join(lines) + "\n")
    print("RTLMUT: %d of %d mutants written (%d not applied)" % (applied, len(RTL_MUTANTS),
                                                                   len(RTL_MUTANTS) - applied))
    return 0


# ---------------------------------------------------------------------- selftest
def selftest():
    errors = checks = 0

    def ok(cond, what):
        nonlocal errors, checks
        checks += 1
        if not cond:
            errors += 1
            print("  FAIL: %s" % what)

    n36, n2 = check_forms()
    ok(n36 == 4573 and n2 == 16384, "domain sizes")
    # known values (Spec A6.5 examples used by the canonical unit TB)
    ok([mean36_ref(s) for s in (0, 17, 18, 53, 54, 4572)] == [0, 0, 1, 1, 2, 127], "MEAN36 anchors")
    ok([mean2_ref(a, b) for a, b in ((0, 0), (0, 1), (1, 1), (127, 127), (126, 127))]
       == [0, 1, 1, 127, 127], "MEAN2 anchors")
    # RNG determinism and decomposition
    r1, r2 = Rng(5), Rng(5)
    ok([r1.u32() for _ in range(5)] == [r2.u32() for _ in range(5)], "rng deterministic")
    r = Rng(11)
    for total in (0, 1, 17, 18, 35, 36, 1000, 4571, 4572):
        v = decompose(total, 36, r)
        ok(len(v) == 36 and sum(v) == total and 0 <= min(v) and max(v) <= 127, "decompose %d" % total)
    for total in (-1, 4573):
        try:
            decompose(total, 36, r)
            ok(False, "decompose %d must fail" % total)
        except MeanRefError:
            ok(True, "decompose %d rejected" % total)
    # packing
    lanes = [0, 1, 127, 5, 0, 77, 100, 9, 50, 4, 3, 126]
    ok(unpack_lanes(pack_lanes(lanes)) == lanes, "pack/unpack round trip")
    ok(pack_lanes([-1] + [0] * 11) == 0xFF, "negative lane packs as two's complement")
    ok(group_mask(10, 128) == 0x0FF and group_mask(0, 128) == 0xFFF and group_mask(7, 96) == 0xFFF
       and group_mask(8, 100) == 0x00F and group_mask(9, 100) == 0, "group_mask")
    # reference of one packet: masked lane is 0, error 0
    pk = dict(g=3, col=7, mask=0x0F0, tag=0x123, samples=[[10] * 12, [11] * 12])
    d, m, e, t, g, c = ref_beat("MEAN2", pk)
    ok(m == 0x0F0 and e == 0 and t == 0x123 and (g, c) == (3, 7) and
       unpack_lanes(d) == [0, 0, 0, 0, 11, 11, 11, 11, 0, 0, 0, 0], "ref_beat MEAN2 mask")
    pk = dict(g=0, col=0, mask=0xFFF, tag=1, samples=[[3] * 12] * 36)
    ok(unpack_lanes(ref_beat("MEAN36", pk)[0]) == [3] * 12, "ref_beat MEAN36 constant lanes")
    try:
        ref_beat("MEAN36", dict(g=0, col=0, mask=1, tag=1, samples=[[-1] + [0] * 11] * 36))
        ok(False, "negative sample must be rejected by the reference")
    except MeanRefError:
        ok(True, "negative sample rejected by the reference")
    # tensor rebuild: a correct set passes, a flipped element / swapped label / missing beat is caught
    beats = []
    for g in range(11):
        for col in range(40):
            mask = group_mask(g, 128)
            vals = [(c * 3 + col) % 100 for c in range(12 * g, 12 * g + 12)]
            beats.append(dict(k=len(beats), g=g, col=col, mask=mask, err=0, tag=0,
                              data=pack_lanes([v if (mask >> i) & 1 else 0 for i, v in enumerate(vals)])))
    flat = rebuild_tensor("MEAN2", 128, 40, beats)
    ok(flat[127 * 40 + 39] == (127 * 3 + 39) % 100 and flat[0] == 0, "rebuild_tensor positions")
    bad = [dict(b) for b in beats]
    bad[5]["data"] ^= 1
    ok(rebuild_tensor("MEAN2", 128, 40, bad) != flat, "flipped bit changes the tensor")
    for label, mut in (("duplicate label", lambda b: b[7].update(col=6)),
                       ("masked lane carries data", lambda b: b[439].update(data=b[439]["data"] | (1 << 88))),
                       ("error bit", lambda b: b[3].update(err=1)),
                       ("out of order", lambda b: b[9].update(k=10))):
        bad = [dict(b) for b in beats]
        mut(bad)
        try:
            rebuild_tensor("MEAN2", 128, 40, bad)
            ok(False, "%s must be rejected" % label)
        except MeanRefError:
            ok(True, "%s rejected" % label)
    try:
        rebuild_tensor("MEAN2", 128, 40, beats[:-1])
        ok(False, "missing beat must be rejected")
    except MeanRefError:
        ok(True, "missing beat rejected")
    # vector words
    d = Dut("MEAN2", 81)
    ok(d.nin == 880 and d.nout == 440, "MEAN2 geometry")
    d = Dut("MEAN36", 58)
    ok(d.nin == 288 and d.nout == 8, "MEAN36 geometry")
    print("P10_MEAN_REF_SELFTEST: %s checks=%d errors=%d" % ("PASS" if errors == 0 else "FAIL", checks, errors))
    return 0 if errors == 0 else 1


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd")
    sub.add_parser("selftest")
    g = sub.add_parser("gen")
    g.add_argument("--map", required=True)
    g.add_argument("--out", required=True)
    g.add_argument("--golden")
    r = sub.add_parser("rtlmut")
    r.add_argument("--src", required=True)
    r.add_argument("--out", required=True)
    c = sub.add_parser("check")
    c.add_argument("--map", required=True)
    c.add_argument("--vec", required=True)
    c.add_argument("--dump", required=True)
    c.add_argument("--golden")
    a = ap.parse_args(argv)
    if a.cmd is None:
        ap.print_usage(sys.stderr)
        return 2
    try:
        if a.cmd == "selftest":
            return selftest()
        if a.cmd == "gen":
            return gen(a.map, a.out, a.golden)
        if a.cmd == "rtlmut":
            return rtlmut(a.src, a.out)
        return check(a.map, a.vec, a.dump, a.golden)
    except gio.GoldenBlocked as e:
        print("BLOCKED: %s" % e)
        return 3
    except (gio.GoldenError, MeanRefError, KeyError, ValueError, OSError) as e:
        print("P10_MEAN_REF: FAIL %s: %s" % (type(e).__name__, e))
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
