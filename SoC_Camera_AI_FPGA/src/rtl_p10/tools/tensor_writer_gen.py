#!/usr/bin/env python3
"""tensor_writer_gen.py - vector generator of the tensor writer / head writer testbenches
(RTL Plan P12-06, Verification Plan VM-13 / VM-17).

    tensor_writer_gen.py --out DIR [--cases LIST] [--program-bundle FILE] [--ring-size BYTES] [--selfcheck]

LIST (comma separated, default 's8all,heads,rand:20261111:12'):
    s8all                    every S8 conv-like node of the real program (65 nodes), source = golden case00
    s8:<model>:<node>        one real S8 node (node name or model-local index), e.g. s8:helmet:b2_pw
    heads                    the five HEAD nodes (golden int32 tensors, head record v2 reference ring)
    head:<model>:<node>      one HEAD node
    rand:<seed>:<count>      random S8 geometries (all tiles x groups, random order, random data)
    pair:<seed>:<count>      chained random geometries pair_<seed>_<k>_{a,b,c} (one simulation, no reset in between)
    hw:<seed>:<count>        head_writer unit vectors (random records) -> files hw_<seed>.*

Files written to DIR for every tensor-writer case <c> (see tb_eits_p10_tensor_writer.v for the reader):
    <c>.cfg.hex    32 words  case header (indices CFG_* below)
    <c>.jobs.hex   32 words per job (indices J_* below), one word per line
    <c>.src.hex    S8: one byte per line (CHW golden tensor); head: one signed 32-bit word per line
    <c>.ring.hex   head only: expected committed records, 256-bit lines (head beat, padded payload beats)
    cases.lst      '<case> <kind> <jobs>' (kind s8|head|hw)
Golden: $EITS_GOLDEN (default /Users/m1/Documents/EITS-train-public-20261101/int8_20261107/hw_handoff_v1/golden),
SHA-256 checked by Verification/analysis/golden_io.py; missing -> exit 3 (BLOCKED).  The program geometry is read
from the real program bundle (gen_p10_program.py output) and the layer programs; tile grid, DDR segments, beat
counts, head records and CRC are computed by the independent code of tensor_writer_lib.py and cross-checked
against gen_p10_records (tile_grid, make_cmd_desc) and the totals of the contract (S5.1: 3,939 commands,
311,040 write segments).
"""
import argparse
import os
import random
import struct
import subprocess
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import tensor_writer_lib as L  # noqa: E402

FPGA = L.FPGA
sys.path.insert(0, os.path.join(FPGA, "Verification", "analysis"))
import gen_p10_records as GR  # noqa: E402

# ---------------------------------------------------------------- file layouts (shared with the TB)
CFG_MAGIC, CFG_NJOBS, CFG_KIND, CFG_C, CFG_H, CFG_W, CFG_BASE, CFG_MEMBASE, CFG_MEMLINES = range(9)
CFG_LEASE_LO, CFG_LEASE_HI, CFG_JOB_LO, CFG_JOB_HI, CFG_CORR, CFG_ELEMS, CFG_TOTBEATS = 9, 10, 11, 12, 13, 14, 15
CFG_RINGLINES, CFG_RINGSIZE, CFG_FRAME, CFG_MODEL, CFG_NODE = 16, 17, 18, 19, 20
CFG_WORDS = 32
CFG_MAGIC_VALUE = 0x54575F31
(J_FMT, J_GROUP, J_C, J_H, J_W, J_TY, J_TX, J_TH, J_TW, J_PIXELS, J_MASK, J_BASE, J_CLAIM, J_DRAIN,
 J_HFLAGS, J_NODE, J_MODEL, J_FRAME, J_EXPBEATS, J_EXPUSEFUL, J_EXPLINES) = range(21)
J_DESC0 = 21
J_WORDS = 32

LEASE = 0x1111222233334444
JOBID = 0x5555666677778888
CORR = 0x9ABCDEF0
MODELS = ["coarse", "helmet", "plate", "ocr"]


class Blocked(Exception):
    pass


# ---------------------------------------------------------------- program / golden access
def ensure_program_bundle(path, outdir):
    if path:
        return path
    dst = os.path.join(outdir, "program.bundle")
    if not os.path.isfile(dst):
        subprocess.check_call([sys.executable, "-B",
                               os.path.join(FPGA, "firmware", "target", "ae350_smoke", "tools", "gen_p10_program.py"),
                               "--repo-root", FPGA, "--out", dst, "--map", os.path.join(outdir, "program.map.json")],
                              stdout=subprocess.DEVNULL)
    return dst


def load_program(bundle_path):
    """Per node: gid, model, local index, name, kind, conv-like flag, C/H/W, format, dst_page."""
    bundle = GR.read_program_bundle(bundle_path)
    progs = GR.parse_layer_programs(FPGA)
    desc_blob, param_blob = bundle["sections"][0], bundle["sections"][1]
    nodes = []
    gid = 0
    for m in progs:
        for i, n in enumerate(m["nodes"]):
            d = GR.decode_desc128(desc_blob[gid * 16:(gid + 1) * 16])
            p = GR.decode_param_row(param_blob[gid * 16:(gid + 1) * 16], d["op"])
            fe = n.get("executes_on", {}).get("full_engine", {})
            cp = fe.get("command_plan")
            kind = fe.get("kind", "")
            conv = kind in ("DENSE", "DENSE_S1", "DW", "STEM", "OCR") and cp is not None
            nodes.append(dict(gid=gid, model=m["name"], idx=i, name=n.get("name"), kind=kind, conv=conv,
                              C=d["C"], H=d["H"], W=d["W"], G=d["G"], fmt=int(cp.get("format", 0)) if cp else 0,
                              page=p["dst_page"], commands=int(cp.get("commands", 0)) if cp else 0,
                              d=d))
            gid += 1
    return nodes


def open_golden():
    import golden_io as gio
    try:
        return gio.Golden(), gio
    except gio.GoldenBlocked as e:
        raise Blocked(str(e))


# ---------------------------------------------------------------- case construction
def write(path, text):
    with open(path, "w") as f:
        f.write(text)


def mem_window(lo, hi):
    """32-byte aligned window around [lo, hi) with one poison line before and after."""
    base = (lo & ~31) - 64
    end = ((hi + 31) & ~31) + 64
    return base, (end - base) // 32


def make_job(fmt, node, C, H, W, g, ty, tx, th, tw, dst_base, jidx, hflags=0, model=0, frame=0, exp_lines=0):
    live = min(12, C - 12 * g)
    mask = L.prefix_mask(live)
    pixels = th * tw
    drain_base = 0x1A000000 + jidx * 0x200
    claim = 0x40000000 + jidx * 3 + 1
    context = 0x50000000 + node
    destination = 0x60000000 + node
    desc = GR.make_cmd_desc(C, H, W, th, tw, fmt, 12 * g, context, destination, drain_base, mask, ty, tx)
    if fmt == 0:
        exp_beats = sum(L.beats_of(a, n) for a, n in L.s8_segments(dst_base, C, H, W, g, ty, tx, th, tw))
        exp_useful = pixels * live
    else:
        exp_beats = 0
        exp_useful = pixels * live * 4
    w = [0] * J_WORDS
    w[J_FMT], w[J_GROUP], w[J_C], w[J_H], w[J_W] = fmt, g, C, H, W
    w[J_TY], w[J_TX], w[J_TH], w[J_TW], w[J_PIXELS], w[J_MASK] = ty, tx, th, tw, pixels, mask
    w[J_BASE], w[J_CLAIM], w[J_DRAIN] = dst_base & 0xFFFFFFFF, claim, drain_base
    w[J_HFLAGS], w[J_NODE], w[J_MODEL], w[J_FRAME] = hflags, node, model, frame
    w[J_EXPBEATS], w[J_EXPUSEFUL], w[J_EXPLINES] = exp_beats, exp_useful, exp_lines
    for k in range(11):
        w[J_DESC0 + k] = (desc >> (32 * k)) & 0xFFFFFFFF
    return w


def write_case(outdir, name, kind, cfg, jobs, src_text, ring_text=None):
    cfgw = [0] * CFG_WORDS
    for k, v in cfg.items():
        cfgw[k] = v & 0xFFFFFFFF
    cfgw[CFG_MAGIC] = CFG_MAGIC_VALUE
    cfgw[CFG_NJOBS] = len(jobs)
    cfgw[CFG_LEASE_LO], cfgw[CFG_LEASE_HI] = LEASE & 0xFFFFFFFF, LEASE >> 32
    cfgw[CFG_JOB_LO], cfgw[CFG_JOB_HI] = JOBID & 0xFFFFFFFF, JOBID >> 32
    cfgw[CFG_CORR] = CORR
    write(os.path.join(outdir, name + ".cfg.hex"), L.hex_lines(cfgw, 32))
    flat = []
    for j in jobs:
        flat.extend(j)
    write(os.path.join(outdir, name + ".jobs.hex"), L.hex_lines(flat, 32))
    write(os.path.join(outdir, name + ".src.hex"), src_text)
    if ring_text is not None:
        write(os.path.join(outdir, name + ".ring.hex"), ring_text)


def build_s8_case(outdir, name, C, H, W, tiles, base, src, node, order="tile", rng=None):
    """Real or random S8 tensor: all tiles x groups of `tiles`, order 'tile' (tile-major, group-minor),
    'group' (group-major), 'grev' (tile-major, group descending) or 'rand' (shuffled, first job group > 0)."""
    assert len(src) == C * H * W
    G_ = L.groups_of(C)
    pairs = [(t, g) for t in tiles for g in range(G_)]
    if order == "group":
        pairs = [(t, g) for g in range(G_) for t in tiles]
    elif order == "grev":                      # tile-major, groups descending: the first job has group G-1 > 0
        pairs = [(t, g) for t in tiles for g in reversed(range(G_))]
    elif order == "rand":
        rng.shuffle(pairs)
        if G_ > 1 and pairs[0][1] == 0:         # the job that follows a cold H*W cache must be able to have group > 0
            k = [i for i, p in enumerate(pairs) if p[1] > 0][0]
            pairs[0], pairs[k] = pairs[k], pairs[0]
    jobs = []
    tot_beats = 0
    for ji, ((ty, tx, th, tw), g) in enumerate(pairs):
        w = make_job(0, node, C, H, W, g, ty, tx, th, tw, base, ji)
        tot_beats += w[J_EXPBEATS]
        jobs.append(w)
    mb, ml = mem_window(base, base + C * H * W)
    cfg = {CFG_KIND: 0, CFG_C: C, CFG_H: H, CFG_W: W, CFG_BASE: base, CFG_MEMBASE: mb, CFG_MEMLINES: ml,
           CFG_ELEMS: C * H * W, CFG_TOTBEATS: tot_beats, CFG_NODE: node}
    src_text = "".join("%02x\n" % b for b in src)
    write_case(outdir, name, "s8", cfg, jobs, src_text)
    return len(jobs), tot_beats


def build_head_case(outdir, name, C, H, W, tensor, model, node, frame, ring_size, tiles=None):
    """HEAD node: one job (record) per command, tile-major / group-minor, FIRST on command 0, LAST on the last."""
    if tiles is None:
        tiles = L.tile_grid("DENSE", H, W)
    G_ = L.groups_of(C)
    pairs = [(t, g) for t in tiles for g in range(G_)]
    jobs = []
    ring_lines = []
    records = []
    for ji, ((ty, tx, th, tw), g) in enumerate(pairs):
        flags = (L.FLAG_FIRST if ji == 0 else 0) | (L.FLAG_LAST if ji == len(pairs) - 1 else 0)
        payload = L.head_payload(tensor, C, H, W, g, ty, tx, th, tw)
        padded = payload + bytes(L.pad32(len(payload)) - len(payload))
        rec = L.head_record(model, frame, node, g, flags, C, H, W, len(payload), ty, tx, padded)
        blob = rec + padded
        records.append(blob)
        ring_lines.append(L.bytes_to_hex256(blob))
        jobs.append(make_job(1, node, C, H, W, g, ty, tx, th, tw, 0, ji, hflags=flags, model=model, frame=frame,
                             exp_lines=len(blob) // 32))
    cfg = {CFG_KIND: 1, CFG_C: C, CFG_H: H, CFG_W: W, CFG_BASE: L.RING_BASE, CFG_MEMBASE: L.RING_BASE,
           CFG_MEMLINES: ring_size // 32, CFG_ELEMS: C * H * W, CFG_TOTBEATS: len(records),
           CFG_RINGLINES: sum(len(r) // 32 for r in records), CFG_RINGSIZE: ring_size, CFG_FRAME: frame,
           CFG_MODEL: model, CFG_NODE: node}
    src_text = "".join("%08x\n" % (v & 0xFFFFFFFF) for v in tensor)
    write_case(outdir, name, "head", cfg, jobs, src_text, "".join(ring_lines))
    return records


def reassemble_heads(records, C, H, W):
    """Independent reassembly of head records (Spec D.8 / firmware rule): returns the flat CHW tensor and
    raises AssertionError when a rule is violated (sum of byte_len, no overlap, CRC, flags)."""
    out = [None] * (C * H * W)
    total = 0
    for k, blob in enumerate(records):
        head, rest = blob[:32], blob[32:]
        r = L.parse_record(head)
        assert r["magic"] == L.MAGIC and r["version"] == 2 and r["dtype"] == 1
        assert (r["C"], r["H"], r["W"]) == (C, H, W)
        padded = rest
        assert len(padded) == L.pad32(r["byte_len"]) and L.crc32(padded) == r["crc32"], "crc"
        assert bool(r["flags"] & L.FLAG_FIRST) == (k == 0) and bool(r["flags"] & L.FLAG_LAST) == (k == len(records) - 1)
        lanes = min(12, C - 12 * r["group"])
        tw = min(16, W - r["tile_x"])
        pixels = r["byte_len"] // (4 * lanes)
        assert pixels * lanes * 4 == r["byte_len"] and pixels % tw == 0
        total += r["byte_len"]
        for p in range(pixels):
            yy, x = divmod(p, tw)
            for l in range(lanes):
                idx = ((12 * r["group"] + l) * H + r["tile_y"] + yy) * W + r["tile_x"] + x
                assert out[idx] is None, "overlap"
                out[idx] = struct.unpack_from("<i", padded, 4 * (p * lanes + l))[0]
    assert total == 4 * C * H * W, "sum(byte_len)"
    assert None not in out
    return out


# ---------------------------------------------------------------- head_writer unit vectors
def build_hw_case(outdir, name, seed, count):
    """Random head records for tb_eits_p10_head_writer: per record 16 descriptor words, payload beats,
    expected committed record (head + padded payload)."""
    rng = random.Random(seed)
    sizes = [4, 8, 12, 28, 32, 36, 60, 64, 100, 508, 512, 1024, 4096, 6140, 6144, 4064, 4032]
    jobs, pay_lines, exp_lines = [], [], []
    n_edge = len(sizes)
    for k in range(count):
        blen = sizes[k] if k < n_edge else 4 * rng.randint(1, 1536)
        payload = bytes(rng.getrandbits(8) for _ in range(blen))
        padded = payload + bytes(L.pad32(blen) - blen)
        model, frame, node, group = rng.randint(0, 3), rng.getrandbits(16), rng.randint(0, 83), rng.randint(0, 10)
        flags = rng.choice([0, 1, 2, 3])
        C, H, W = rng.randint(1, 128), rng.randint(1, 192), rng.randint(1, 320)
        ty, tx = rng.getrandbits(16), rng.getrandbits(16)
        rec = L.head_record(model, frame, node, group, flags, C, H, W, blen, ty, tx, padded)
        w = [model, frame, node, group, flags, C, H, W, ty, tx, blen, len(padded) // 32,
             1 + len(padded) // 32, 0, 0, 0]
        jobs.append(w)
        pay_lines.append(L.bytes_to_hex256(padded))
        exp_lines.append(L.bytes_to_hex256(rec + padded))
    write(os.path.join(outdir, name + ".hwjobs.hex"), L.hex_lines([x for j in jobs for x in j], 32))
    write(os.path.join(outdir, name + ".hwpay.hex"), "".join(pay_lines))
    write(os.path.join(outdir, name + ".hwexp.hex"), "".join(exp_lines))
    cfg = [0] * 8
    cfg[0], cfg[1] = CFG_MAGIC_VALUE, count
    write(os.path.join(outdir, name + ".hwcfg.hex"), L.hex_lines(cfg, 32))


# ---------------------------------------------------------------- random S8 geometries
def tiles_of(H, W, thm, twm):
    return [(ty, tx, min(thm, H - ty), min(twm, W - tx)) for ty in range(0, H, thm) for tx in range(0, W, twm)]


def rand_case(outdir, name, rng, k):
    if k % 2 == 0:      # forced plane residues H*W mod 32 cycle through 0, 1, 4, 8, 16
        want = [0, 1, 4, 8, 16][(k // 2) % 5]
        while True:
            H, W = rng.randint(1, 24), rng.randint(1, 40)
            if (H * W) % 32 == want:
                break
    else:
        H, W = rng.randint(1, 30), rng.randint(1, 60)
    C = rng.choice([1, 2, 3, 5, 8, 10, 11, 12, 13, 14, 24, 25, 36, 48, 60]) if rng.random() < 0.85 else rng.randint(1, 100)
    while C * H * W > 60000:
        C = max(1, C // 2)
    thm, twm = (8, 16) if rng.random() < 0.4 else (rng.randint(1, 8), rng.randint(1, 16))
    if k % 4 == 1:                                    # narrow tiles (tw 1..3): the flush, not the drain, is the bottleneck
        twm = rng.choice([1, 2, 3])
    tiles = tiles_of(H, W, thm, twm)
    while len(tiles) * L.groups_of(C) > 900:          # the testbench holds at most 1024 jobs
        thm, twm = min(8, thm + 1), min(16, twm + 1)
        tiles = tiles_of(H, W, thm, twm)
    base = L.HEAP_BASE + 4096 * rng.randint(0, 40) + (0 if rng.random() < 0.6 else rng.randint(0, 31))
    src = bytes(rng.getrandbits(8) for _ in range(C * H * W))
    order = rng.choice(["tile", "group", "rand", "grev"])
    nj, nb = build_s8_case(outdir, name, C, H, W, tiles, base, src, 200 + k, order, rng)
    return "C%d H%d W%d tiles %dx%d base+%d order %s" % (C, H, W, thm, twm, base & 31, order), nj, nb


def pair_case(outdir, prefix, rng, k):
    """Three consecutive random geometries for ONE simulation without a reset (the writer caches H*W): the 2nd keeps H
    and changes W, the 3rd keeps W and changes H."""
    H1, W1 = rng.randint(2, 20), rng.randint(5, 40)
    geos = [(H1, W1), (H1, W1 + rng.randint(1, 9)), (H1 + rng.randint(1, 5), 0)]
    geos[2] = (geos[2][0], geos[1][1])
    names = []
    for i, (H, W) in enumerate(geos):
        C = rng.choice([3, 8, 12, 13, 25, 40])
        while C * H * W > 40000:
            C = max(1, C // 2)
        thm, twm = (8, 16) if rng.random() < 0.5 else (rng.randint(1, 8), rng.randint(1, 16))
        tiles = [(ty, tx, min(thm, H - ty), min(twm, W - tx)) for ty in range(0, H, thm) for tx in range(0, W, twm)]
        base = L.HEAP_BASE + 4096 * rng.randint(0, 40)
        src = bytes(rng.getrandbits(8) for _ in range(C * H * W))
        name = "%s_%s" % (prefix, "abc"[i])
        build_s8_case(outdir, name, C, H, W, tiles, base, src, 220 + 3 * k + i, rng.choice(["tile", "group", "grev", "rand"]), rng)
        names.append(name)
    return names


# ---------------------------------------------------------------- main
def self_check(nodes, golden=None):
    """Cross-checks of the contract numbers and of the independent code against the package generators."""
    conv = [n for n in nodes if n["conv"]]
    assert len(conv) == 70, len(conv)
    cmds = segs = byts = 0
    s8_segs = 0
    for n in conv:
        mine = L.tile_grid(n["kind"], n["H"], n["W"])
        pkg = GR.tile_grid({"DENSE": GR.KIND_DENSE, "DENSE_S1": GR.KIND_DENSE, "DW": GR.KIND_DW,
                            "STEM": GR.KIND_STEM, "OCR": GR.KIND_OCR}[n["kind"]], n["H"], n["W"])
        assert [(t[0], t[1], t[2], t[3]) for t in pkg] == mine, "tile grid of node %d" % n["gid"]
        G_ = L.groups_of(n["C"])
        assert G_ == n["G"], "G of node %d" % n["gid"]
        cmds += len(mine) * G_
        assert len(mine) * G_ == n["commands"], "commands of node %d" % n["gid"]
        if n["fmt"] == 0:
            for (ty, tx, th, tw) in mine:
                for g in range(G_):
                    for a, ln in L.s8_segments(HEAP_BASE_OF(n), n["C"], n["H"], n["W"], g, ty, tx, th, tw):
                        segs += 1
                        byts += ln
    print("TW-GEN: selfcheck commands %d (contract S5.1: 3939) write segments %d (contract: 311040) "
          "bytes %d (contract: 4519168)" % (cmds, segs, byts))
    assert cmds == 3939 and segs == 311040 and byts == 4519168
    # golden geometry
    if golden is not None:
        g, gio = golden
        for n in conv:
            t = g.node_output(n["model"], "case00", n["idx"]) if n["fmt"] == 0 else None
            if t is not None:
                assert tuple(t.shape) == (n["C"], n["H"], n["W"]), "golden shape of node %d" % n["gid"]
        for n in conv:
            if n["fmt"] == 1:
                t = g.node_output(n["model"], "case00", n["idx"])
                assert tuple(t.shape) == (n["C"], n["H"], n["W"]) and t.dtype == "<i4", "head shape %d" % n["gid"]
        print("TW-GEN: selfcheck golden shapes of the 65 S8 nodes and 5 heads equal the program geometry")


def HEAP_BASE_OF(n):
    return L.HEAP_BASE + 4096 * n["page"]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", required=True)
    ap.add_argument("--cases", default="s8all,heads,rand:20261111:12")
    ap.add_argument("--program-bundle")
    ap.add_argument("--ring-size", type=int, default=16384)
    ap.add_argument("--selfcheck", action="store_true")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    bundle = ensure_program_bundle(a.program_bundle, a.out)
    nodes = load_program(bundle)
    conv = [n for n in nodes if n["conv"]]
    cases = []
    try:
        gold = None
        need_gold = any(c.split(":")[0] in ("s8all", "s8", "heads", "head") for c in a.cases.split(",")) or a.selfcheck
        if need_gold:
            gold = open_golden()
        if a.selfcheck:
            self_check(nodes, gold)

        def find(model, node):
            for n in conv:
                if n["model"] == model and (str(n["idx"]) == node or n["name"] == node):
                    return n
            raise SystemExit("unknown node %s:%s" % (model, node))

        def do_s8(n):
            g, gio = gold
            t = g.node_output(n["model"], "case00", n["idx"])
            assert tuple(t.shape) == (n["C"], n["H"], n["W"])
            name = "s8_n%03d_%s_%s" % (n["gid"], n["model"], n["name"])
            tiles = L.tile_grid(n["kind"], n["H"], n["W"])
            nj, nb = build_s8_case(a.out, name, n["C"], n["H"], n["W"], tiles, HEAP_BASE_OF(n), t.data, n["gid"])
            cases.append((name, "s8", nj))
            print("TW-GEN: %s C%d H%d W%d %s jobs %d expected beats %d base 0x%08x" %
                  (name, n["C"], n["H"], n["W"], n["kind"], nj, nb, HEAP_BASE_OF(n)))

        def do_head(n):
            g, gio = gold
            t = g.node_output(n["model"], "case00", n["idx"])
            assert tuple(t.shape) == (n["C"], n["H"], n["W"]) and t.dtype == "<i4"
            name = "head_n%03d_%s_%s" % (n["gid"], n["model"], n["name"])
            recs = build_head_case(a.out, name, n["C"], n["H"], n["W"], t.values(), MODELS.index(n["model"]),
                                   n["gid"], 0x1234 + n["gid"], a.ring_size)
            back = reassemble_heads(recs, n["C"], n["H"], n["W"])
            assert back == t.values(), "reference reassembly differs from golden"
            cases.append((name, "head", len(recs)))
            print("TW-GEN: %s C%d H%d W%d records %d bytes %d (reference ring reassembles to golden)" %
                  (name, n["C"], n["H"], n["W"], len(recs), sum(len(r) for r in recs)))

        for tok in a.cases.split(","):
            kind = tok.split(":")[0]
            if kind == "s8all":
                for n in conv:
                    if n["fmt"] == 0:
                        do_s8(n)
            elif kind == "s8":
                _, m, nd = tok.split(":")
                do_s8(find(m, nd))
            elif kind == "heads":
                for n in conv:
                    if n["fmt"] == 1:
                        do_head(n)
            elif kind == "head":
                _, m, nd = tok.split(":")
                do_head(find(m, nd))
            elif kind == "rand":
                _, sd, cnt = tok.split(":")
                rng = random.Random(int(sd))
                for k in range(int(cnt)):
                    name = "rand_%s_%02d" % (sd, k)
                    desc, nj, nb = rand_case(a.out, name, rng, k)
                    cases.append((name, "s8", nj))
                    print("TW-GEN: %s %s jobs %d expected beats %d" % (name, desc, nj, nb))
            elif kind == "pair":
                _, sd, cnt = tok.split(":")
                rng = random.Random(int(sd))
                for k in range(int(cnt)):
                    names = pair_case(a.out, "pair_%s_%02d" % (sd, k), rng, k)
                    for nm in names:
                        cases.append((nm, "s8", 0))
                    print("TW-GEN: pair_%s_%02d chained cases %s" % (sd, k, " ".join(names)))
            elif kind == "hw":
                _, sd, cnt = tok.split(":")
                name = "hw_%s" % sd
                build_hw_case(a.out, name, int(sd), int(cnt))
                cases.append((name, "hw", int(cnt)))
                print("TW-GEN: %s records %s" % (name, cnt))
            elif kind == "none":
                pass
            else:
                raise SystemExit("unknown case token %r" % tok)
    except Blocked as e:
        print("TW-GEN: BLOCKED: %s" % e)
        return 3
    write(os.path.join(a.out, "cases.lst"), "".join("%s %s %d\n" % c for c in cases))
    print("TW-GEN: wrote %d cases into %s" % (len(cases), a.out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
