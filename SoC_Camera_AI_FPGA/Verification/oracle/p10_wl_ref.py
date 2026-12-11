#!/usr/bin/env python3
"""p10_wl_ref.py - independent reference + vector generator for the P10 weight loader
(block WL, contract S3.1 / S5.5 / S8, Spec ICD "Bản đồ DDR", "Định dạng trọng số",
"Bảng tham số", R-EX-02, R-EX-03).

Written from the Spec and the Phase-12 contract only (no DUT source, no author tool).  It
derives, from the shipped model files alone,

  * the node table of the 70 conv-like nodes (row0 = WROW_BASE(model) + weight_row_base,
    rows = G*K, 16*param_base, G groups) from src/model/layer_programs/*.json,
  * the weight-stage image at 0x1020_0000 (rows192 of the four models back to back, params_g12
    at +0x5FA00, LIF cfg at +0x6E140) from weights/*.bin,
  * the bank-row view of every layer (1536-bit row: byte pe*16+bank*4+byte = file byte) and the
    expected PARAM_FETCH data word {shift[71:0], mult[287:0], bias[383:0]} of every group
    (bias[32*i+:32] = u32 word i, mult[24*i+:24] = word 12+i [23:0], shift[6*i+:6] = word 24+i
    [5:0]) from the raw params_g12 bytes,

and cross-checks them against independent anchors:

  * weights/weights_manifest.json (a second description of every layer: offsets, G, K, rows,
    SHA-256 of every rows192 / params_g12 slice, SHA-256 of the bias / multiplier / shift tensors),
  * weights/*.rows192.hex256 (the 256-bit BULK beat files of the training hand-off),
  * the numbers stated by the contract (70 layers, 2,040 rows = 391,680 B, 411 groups, 1,548 weight
    requests of which 46 cross 4 KiB, 13 of 411 param requests cross 4 KiB, 206/205 records at
    offset 0/16 mod 32, WROW_BASE 0/1018/1198/1347, WPARAM_BASE 0x5FA00/0x67140/0x694B0/0x6B3A0),
  * (optional, --gen-dir) the package generator gen_p10_program.py: its stage.hex256 and its
    parameter table words (weight_row_base, weight_rows, param_base) and model table.

usage:
  python3 -B p10_wl_ref.py --repo-root <SoC_Camera_AI_FPGA> --out <OUTDIR> [--gen-dir <dir with the
         generator outputs: program.bundle program.map.json hex/stage.hex256 hex/param.hex>]
  python3 -B p10_wl_ref.py --selftest
Output <OUTDIR>/vec/wli_*.hex (read by tb_p10_weight_loader.v with $readmemh):
  wli_stage.hex256   one 256-bit beat per line (lowest address byte = least significant byte)
  wli_rows.hex       one 1536-bit bank row per line, absolute row 0..2039
  wli_layers.hex     one 64-bit entry per layer {node[63:56], model[55:48], G[47:40], K[39:32],
                     row0[31:16], rows[15:0]} in node order
  wli_groups.hex     32-bit absolute byte address of every group record (layer order, g ascending)
  wli_pf.hex         744-bit expected PARAM_FETCH word of every group (same order)
  wli_rpf_addr.hex / wli_rpf_exp.hex   random 16-byte aligned PARAM_FETCH jobs (fixed seed)
  wli_meta.hex       32-bit constants (see META_* below)
Python 3.9 standard library only.  Never writes inside the package (use an --out outside it)."""
import argparse
import hashlib
import json
import os
import random
import struct
import sys

sys.dont_write_bytecode = True

MODELS = ("coarse", "helmet", "plate", "ocr")
STAGE_BASE = 0x10200000              # Spec ICD DDR map: weight stage
STAGE_ROWS_OFF = 0x00000             # rows192, 391,680 B
STAGE_PARAMS_OFF = 0x5FA00           # params_g12, 59,184 B
STAGE_LIF_OFF = 0x6E140              # LIF cfg, 368 B
ROW_BYTES = 192                      # 12 PE x 4 bank x 32 bit
BEAT_BYTES = 32
BEATS_PER_ROW = 6                    # BULK256: beat c carries PE 2c and 2c+1
PARAM_REC_BYTES = 144                # 36 u32
PARAM_REC_BEATS = 5
LOAD_REQ_BEATS = 8                   # contract S3.1: requests of 8 beats

# numbers stated by the Spec (ICD tables) / contract (S3.1, S5.5, S8) used as anchors
EXPECT_LAYERS = 70
EXPECT_ROWS = 2040
EXPECT_GROUPS = 411
EXPECT_WROW_BASE = (0, 1018, 1198, 1347)
EXPECT_WPARAM_BASE = (0x5FA00, 0x67140, 0x694B0, 0x6B3A0)
EXPECT_NODE_FIRST = (0, 47, 60, 72)
EXPECT_LOAD_REQS = 1548
EXPECT_LOAD_CROSS = 46
EXPECT_PARAM_CROSS = 13
EXPECT_REC_OFF = {0: 206, 16: 205}

META_NAMES = ("n_layers", "n_groups", "stage_beats", "n_rpf", "total_rows", "load_reqs",
              "load_cross", "param_cross", "stage_base", "idx_big", "big_rows", "param_off0",
              "param_off16", "n_models")

CHECKS = [0]
FAILS = []


def chk(cond, msg):
    CHECKS[0] += 1
    if not cond:
        FAILS.append(msg)
        print("WLREF: FAIL %s" % msg)
    return cond


def sha(b):
    return hashlib.sha256(b).hexdigest()


# ----------------------------------------------------------------------------------------------
# model files
# ----------------------------------------------------------------------------------------------
class Model(object):
    def __init__(self, root, name):
        self.name = name
        self.rows_bin = open(os.path.join(root, "weights", "%s.rows192.bin" % name), "rb").read()
        self.params_bin = open(os.path.join(root, "weights", "%s.params_g12.bin" % name), "rb").read()
        lif = os.path.join(root, "weights", "%s.lif_cfg2944.bin" % name)
        self.lif_bin = open(lif, "rb").read() if os.path.exists(lif) else b""
        prog = json.load(open(os.path.join(root, "src", "model", "layer_programs",
                                           "layer_program_%s.json" % name)))
        self.nodes = prog["nodes"]
        chk(len(self.rows_bin) % ROW_BYTES == 0, "%s rows192.bin not a multiple of 192" % name)
        self.nrows = len(self.rows_bin) // ROW_BYTES


def verify_sums(root):
    """weights/SHA256SUMS.txt must match the files (input integrity)."""
    path = os.path.join(root, "weights", "SHA256SUMS.txt")
    n = 0
    for line in open(path, encoding="utf-8"):
        parts = line.split()
        if len(parts) != 2 or len(parts[0]) != 64:
            continue
        rel = parts[1].replace("./", "")
        full = os.path.join(root, "weights", rel)
        if os.path.exists(full):
            n += 1
            chk(sha(open(full, "rb").read()) == parts[0], "SHA256SUMS mismatch %s" % rel)
    chk(n >= 20, "SHA256SUMS lists only %d existing files" % n)


def build_node_table(root, models):
    """The conv-like nodes (those with a rows192 slice) in global node order."""
    man = json.load(open(os.path.join(root, "weights", "weights_manifest.json")))
    layers = []
    node_first = 0
    wrow = 0
    pbytes = 0
    bases = []
    for mi, m in enumerate(models):
        chk(node_first == EXPECT_NODE_FIRST[mi], "%s node_first %d != Spec %d" %
            (m.name, node_first, EXPECT_NODE_FIRST[mi]))
        m.node_first = node_first
        m.wrow_base = wrow
        m.wparam_base = STAGE_PARAMS_OFF + pbytes
        bases.append((m.wrow_base, m.wparam_base))
        mlayers = {e["index"]: e for e in man["models"][m.name]["layers"]}
        seen = set()
        for i, n in enumerate(m.nodes):
            pk = n.get("packing", {})
            r = pk.get("rows192")
            q = pk.get("params_g12")
            if not r:
                chk(not q, "%s node %d has params without rows" % (m.name, i))
                continue
            seen.add(i)
            G, K, rows = int(r["G"]), int(r["K"]), int(r["rows"])
            chk(rows == G * K, "%s node %d rows != G*K" % (m.name, i))
            chk(int(q["groups"]) == G, "%s node %d groups != G" % (m.name, i))
            chk(int(q["nbytes"]) == PARAM_REC_BYTES * G, "%s node %d params nbytes" % (m.name, i))
            chk(int(r["nbytes"]) == ROW_BYTES * rows, "%s node %d rows nbytes" % (m.name, i))
            chk(int(r["offset_bytes"]) % ROW_BYTES == 0, "%s node %d row offset" % (m.name, i))
            chk(int(q["offset_bytes"]) % 16 == 0, "%s node %d param offset" % (m.name, i))
            row_base = int(r["offset_bytes"]) // ROW_BYTES            # model local
            param_base = int(q["offset_bytes"]) // 16                 # model local
            # second description of the same layer: weights_manifest.json
            e = mlayers.get(i)
            if chk(e is not None, "%s node %d missing in weights_manifest.json" % (m.name, i)):
                er, eq = e["rows192"], e["params_g12"]
                chk((er["G"], er["K"], er["rows"], er["offset_bytes"], er["nbytes"], er["sha256"]) ==
                    (r["G"], r["K"], r["rows"], r["offset_bytes"], r["nbytes"], r["sha256"]),
                    "%s node %d rows192 manifest mismatch" % (m.name, i))
                chk((eq["groups"], eq["offset_bytes"], eq["nbytes"], eq["sha256"]) ==
                    (q["groups"], q["offset_bytes"], q["nbytes"], q["sha256"]),
                    "%s node %d params_g12 manifest mismatch" % (m.name, i))
            # integrity of the slices
            off = int(r["offset_bytes"])
            chk(sha(m.rows_bin[off:off + rows * ROW_BYTES]) == r["sha256"],
                "%s node %d rows192 slice sha" % (m.name, i))
            poff = int(q["offset_bytes"])
            chk(sha(m.params_bin[poff:poff + PARAM_REC_BYTES * G]) == q["sha256"],
                "%s node %d params slice sha" % (m.name, i))
            layers.append({
                "node": node_first + i, "model": mi, "mname": m.name, "local": i,
                "G": G, "K": K, "rows": rows, "row_base": row_base, "param_base": param_base,
                "row0": m.wrow_base + row_base,
                "paddr0": STAGE_BASE + m.wparam_base + 16 * param_base,
                "name": n.get("name"), "pk": n.get("params", {}),
            })
        wrow += m.nrows
        pbytes += len(m.params_bin)
        node_first += len(m.nodes)
    chk(tuple(b[0] for b in bases) == EXPECT_WROW_BASE, "WROW_BASE %s != Spec" % (bases,))
    chk(tuple(b[1] for b in bases) == EXPECT_WPARAM_BASE, "WPARAM_BASE != Spec")
    chk(wrow == EXPECT_ROWS, "total rows %d != %d" % (wrow, EXPECT_ROWS))
    chk(len(layers) == EXPECT_LAYERS, "layers %d != %d" % (len(layers), EXPECT_LAYERS))
    chk(sum(l["G"] for l in layers) == EXPECT_GROUPS, "groups != %d" % EXPECT_GROUPS)
    chk(node_first == 84, "node count %d != 84" % node_first)
    chk(wrow * ROW_BYTES == STAGE_PARAMS_OFF, "rows end != params offset")
    return layers


def build_stage(models):
    rows = b"".join(m.rows_bin for m in models)
    params = b"".join(m.params_bin for m in models)
    lif = b"".join(m.lif_bin for m in models)
    chk(len(rows) == STAGE_PARAMS_OFF and len(rows) == EXPECT_ROWS * ROW_BYTES == 391680,
        "rows section %d B" % len(rows))
    chk(len(params) == 59184, "params section %d B" % len(params))
    chk(len(lif) == 368, "lif section %d B" % len(lif))
    chk(((STAGE_PARAMS_OFF + len(params) + 63) & ~63) == STAGE_LIF_OFF, "LIF offset rule")
    end = STAGE_LIF_OFF + len(lif)
    img = bytearray(((end + BEAT_BYTES - 1) // BEAT_BYTES) * BEAT_BYTES)
    img[0:len(rows)] = rows
    img[STAGE_PARAMS_OFF:STAGE_PARAMS_OFF + len(params)] = params
    img[STAGE_LIF_OFF:STAGE_LIF_OFF + len(lif)] = lif
    return bytes(img)


# ----------------------------------------------------------------------------------------------
# the formulas under test
# ----------------------------------------------------------------------------------------------
def pf_word(rec):
    """PARAM_FETCH data word of a 144-byte group record (contract S3.1)."""
    assert len(rec) == PARAM_REC_BYTES
    w = struct.unpack("<36I", rec)
    bias = mult = shift = 0
    for i in range(12):
        bias |= w[i] << (32 * i)
        mult |= (w[12 + i] & 0xFFFFFF) << (24 * i)
        shift |= (w[24 + i] & 0x3F) << (6 * i)
    return (shift << (384 + 288)) | (mult << 384) | bias


def pf_fields(word):
    bias = [(word >> (32 * i)) & 0xFFFFFFFF for i in range(12)]
    mult = [(word >> (384 + 24 * i)) & 0xFFFFFF for i in range(12)]
    shift = [(word >> (672 + 6 * i)) & 0x3F for i in range(12)]
    return bias, mult, shift


def load_requests(row0, rows):
    """Request list of LOAD_ARM (addr, beats): 8-beat requests from WSTAGE_BASE+192*row0, 6*rows beats."""
    total = BEATS_PER_ROW * rows
    out = []
    a = STAGE_BASE + ROW_BYTES * row0
    k = 0
    while k < total:
        n = min(LOAD_REQ_BEATS, total - k)
        out.append((a, n))
        a += BEAT_BYTES * n
        k += n
    return out


def crosses_4k(addr, beats):
    return (addr >> 12) != ((addr + BEAT_BYTES * beats - 1) >> 12)


def param_request(paddr):
    """PARAM_FETCH request: first beat address & ~31, 5 beats (144 B starting at paddr)."""
    a = paddr & ~31
    beats = ((paddr & 31) + PARAM_REC_BYTES + 31) // 32
    return a, beats


# ----------------------------------------------------------------------------------------------
def crosscheck_tensors(layers, models):
    """Interpret every group record and compare the live lanes with the SHA-256 of the bias /
    multiplier / shift tensors of the training hand-off (independent of the offsets used above)."""
    nlanes = 0
    for l in layers:
        m = models[l["model"]]
        pk = l["pk"]
        cout = None
        for k in ("bias", "multipliers", "shifts"):
            if k in pk:
                cout = int(pk[k]["shape"][0])
        if cout is None:
            continue
        bias = b""
        mult = b""
        shift = b""
        for g in range(l["G"]):
            off = 16 * l["param_base"] + PARAM_REC_BYTES * g
            word = pf_word(m.params_bin[off:off + PARAM_REC_BYTES])
            b, mu, sh = pf_fields(word)
            live = min(12, cout - 12 * g)
            for i in range(live):
                bias += struct.pack("<I", b[i])
                mult += struct.pack("<I", mu[i])
                shift += struct.pack("<B", sh[i])
            nlanes += live
        for key, blob in (("bias", bias), ("multipliers", mult), ("shifts", shift)):
            if key in pk:
                chk(sha(blob) == pk[key]["sha256"], "node %d %s tensor sha (lane map of the record)" %
                    (l["node"], key))
    return nlanes


def crosscheck_hex256_root(root, models):
    """weights/<m>.rows192.hex256 (BULK256 beat files of the hand-off) == my beat view of rows192."""
    for m in models:
        path = os.path.join(root, "weights", "%s.rows192.hex256" % m.name)
        got = [ln.strip().lower() for ln in open(path) if ln.strip()]
        want = ["%064x" % int.from_bytes(m.rows_bin[i:i + BEAT_BYTES], "little")
                for i in range(0, len(m.rows_bin), BEAT_BYTES)]
        chk(got == want, "%s.rows192.hex256 differs from the beat view of rows192.bin" % m.name)


def crosscheck_generator(gen_dir, layers, stage, models):
    """Differential test against the package generator gen_p10_program.py."""
    hexd = os.path.join(gen_dir, "hex")
    st = [ln.strip().lower() for ln in open(os.path.join(hexd, "stage.hex256")) if ln.strip()]
    want = ["%064x" % int.from_bytes(stage[i:i + BEAT_BYTES], "little")
            for i in range(0, len(stage), BEAT_BYTES)]
    chk(len(st) == len(want), "generator stage.hex256 has %d beats, mine %d" % (len(st), len(want)))
    bad = [i for i in range(min(len(st), len(want))) if st[i] != want[i]]
    chk(not bad, "generator stage.hex256 differs from my stage image at beat %s" %
        (bad[:3],))
    # parameter table: 84 x 16 B, word 2 = row_base[9:0] | rows[19:10] | param_base[31:20]
    ptab = [ln.strip() for ln in open(os.path.join(hexd, "param.hex")) if ln.strip()]
    chk(len(ptab) == 84, "param.hex has %d entries" % len(ptab))
    byn = {}
    for n, ln in enumerate(ptab):
        raw = int(ln, 16).to_bytes(16, "little")
        w = struct.unpack("<4I", raw)
        byn[n] = w
    for l in layers:
        w2 = byn[l["node"]][2]
        chk((w2 & 0x3FF, (w2 >> 10) & 0x3FF, (w2 >> 20) & 0xFFF) ==
            (l["row_base"], l["rows"], l["param_base"]),
            "node %d param word2 0x%08x != (row_base %d rows %d param_base %d)" %
            (l["node"], w2, l["row_base"], l["rows"], l["param_base"]))
    nodeset = {l["node"] for l in layers}
    for n in range(84):
        if n not in nodeset:
            w2 = byn[n][2]
            chk((w2 & 0x3FF, (w2 >> 10) & 0x3FF) == (0, 0), "node %d has weight rows in the generator "
                "but is not a conv-like node of my table" % n)
    mp = os.path.join(gen_dir, "program.map.json")
    if os.path.exists(mp):
        j = json.load(open(mp))
        for mi, e in enumerate(j["models"]):
            chk((e["wrow_base"], e["wparam_base"], e["start_node"]) ==
                (models[mi].wrow_base, models[mi].wparam_base, EXPECT_NODE_FIRST[mi]),
                "generator model table entry %d differs" % mi)
        chk(j["stage"]["base"].lower() == "0x%08x" % STAGE_BASE, "generator stage base")
        chk(int(j["stage"]["image_bytes"]) == len(stage), "generator stage image size")


# ----------------------------------------------------------------------------------------------
def hexlines(path, vals, width_hex):
    with open(path, "w", encoding="ascii") as f:
        for v in vals:
            f.write(("%0" + str(width_hex) + "x\n") % v)


def generate(root, out, gen_dir):
    verify_sums(root)
    models = [Model(root, m) for m in MODELS]
    layers = build_node_table(root, models)
    stage = build_stage(models)
    crosscheck_hex256_root(root, models)
    nl = crosscheck_tensors(layers, models)
    print("WLREF: record lane map verified against the tensor SHA-256 of %d live lanes" % nl)

    # ---- bank rows (independent of the stage image: per-model indexing)
    exp_rows = []
    for m in models:
        for r in range(m.nrows):
            exp_rows.append(int.from_bytes(m.rows_bin[r * ROW_BYTES:(r + 1) * ROW_BYTES], "little"))
    chk(len(exp_rows) == EXPECT_ROWS, "expected row count")
    # the stage image must agree with the per-model rows
    for r in range(EXPECT_ROWS):
        if int.from_bytes(stage[r * ROW_BYTES:(r + 1) * ROW_BYTES], "little") != exp_rows[r]:
            chk(False, "stage row %d != per-model row" % r)
            break
    # layer slices: concatenation of my absolute rows must equal the manifest slice
    for l in layers:
        m = models[l["model"]]
        blob = b"".join(exp_rows[l["row0"] + i].to_bytes(ROW_BYTES, "little") for i in range(l["rows"]))
        off = l["row_base"] * ROW_BYTES
        chk(blob == m.rows_bin[off:off + l["rows"] * ROW_BYTES], "node %d row slice" % l["node"])

    # ---- groups / param words
    groups = []
    pf = []
    for l in layers:
        m = models[l["model"]]
        for g in range(l["G"]):
            paddr = l["paddr0"] + PARAM_REC_BYTES * g
            off = 16 * l["param_base"] + PARAM_REC_BYTES * g
            rec = m.params_bin[off:off + PARAM_REC_BYTES]
            # the same bytes at the absolute stage address
            sb = paddr - STAGE_BASE
            chk(stage[sb:sb + PARAM_REC_BYTES] == rec, "node %d g %d record at absolute address" %
                (l["node"], g))
            groups.append(paddr)
            pf.append(pf_word(rec))
    chk(len(groups) == EXPECT_GROUPS, "group count")

    # ---- numbers stated by the contract
    reqs = cross = 0
    for l in layers:
        for a, n in load_requests(l["row0"], l["rows"]):
            reqs += 1
            cross += 1 if crosses_4k(a, n) else 0
    chk(reqs == EXPECT_LOAD_REQS, "weight requests %d != %d" % (reqs, EXPECT_LOAD_REQS))
    chk(cross == EXPECT_LOAD_CROSS, "weight 4 KiB crossings %d != %d" % (cross, EXPECT_LOAD_CROSS))
    pcross = 0
    offs = {0: 0, 16: 0}
    for a in groups:
        ra, rb = param_request(a)
        chk(rb == PARAM_REC_BEATS, "param request beats at 0x%08x" % a)
        pcross += 1 if crosses_4k(ra, rb) else 0
        if (a & 31) in offs:
            offs[a & 31] += 1
        else:
            chk(False, "group address 0x%08x offset mod 32 is neither 0 nor 16" % a)
    chk(pcross == EXPECT_PARAM_CROSS, "param 4 KiB crossings %d != %d" % (pcross, EXPECT_PARAM_CROSS))
    chk(offs == {0: EXPECT_REC_OFF[0], 16: EXPECT_REC_OFF[16]}, "record offsets mod 32 %s" % (offs,))

    # ---- random PARAM_FETCH jobs (fixed seed): any 16-byte aligned record inside the stage image
    rng = random.Random(0x57A6E10)
    top = len(stage) - 160            # a 5-beat read of the record must stay inside the image
    rpf = []
    for _ in range(100):
        rpf.append(STAGE_BASE + 16 * rng.randrange(0, (top // 16) + 1))
    for _ in range(60):               # 5-beat reads that cross a 4 KiB boundary
        page = rng.randrange(1, len(stage) // 4096)
        rpf.append(STAGE_BASE + page * 4096 - 32 * rng.randrange(1, 5) + 16 * rng.randrange(0, 2))
    for a in groups[::4]:              # real group addresses shifted by +-16 / +-144 (not group aligned)
        d = rng.choice((-144, -16, 16, 144))
        rpf.append(min(max(a + d, STAGE_BASE), STAGE_BASE + top))
    rpf.append(STAGE_BASE)                           # first record of the image
    rpf.append(STAGE_BASE + 16)
    rpf.append(STAGE_BASE + (top & ~15))             # last record that fits
    rpf.append(STAGE_BASE + STAGE_LIF_OFF)           # LIF configuration
    rpf = [a & ~15 for a in rpf]
    for a in rpf:
        sb = a - STAGE_BASE
        chk(0 <= sb and sb + PARAM_REC_BYTES <= len(stage), "random param address 0x%08x outside image" % a)
        ra, rb = param_request(a)
        chk(rb == PARAM_REC_BEATS and ra + 160 <= STAGE_BASE + len(stage),
            "random param address 0x%08x: 5-beat read leaves the image" % a)
    rpf_exp = [pf_word(stage[a - STAGE_BASE:a - STAGE_BASE + PARAM_REC_BYTES]) for a in rpf]

    big = max(range(len(layers)), key=lambda i: layers[i]["rows"])
    meta = {
        "n_layers": len(layers), "n_groups": len(groups), "stage_beats": len(stage) // BEAT_BYTES,
        "n_rpf": len(rpf), "total_rows": EXPECT_ROWS, "load_reqs": reqs, "load_cross": cross,
        "param_cross": pcross, "stage_base": STAGE_BASE, "idx_big": big,
        "big_rows": layers[big]["rows"], "param_off0": offs[0], "param_off16": offs[16],
        "n_models": len(models),
    }
    chk(layers[big]["node"] == 82 and layers[big]["rows"] == 440, "largest layer is node 82 with 440 rows")

    if gen_dir:
        crosscheck_generator(gen_dir, layers, stage, models)

    vec = os.path.join(out, "vec")
    os.makedirs(vec, exist_ok=True)
    hexlines(os.path.join(vec, "wli_stage.hex256"),
             [int.from_bytes(stage[i:i + BEAT_BYTES], "little") for i in range(0, len(stage), BEAT_BYTES)], 64)
    hexlines(os.path.join(vec, "wli_rows.hex"), exp_rows, 384)
    hexlines(os.path.join(vec, "wli_layers.hex"),
             [(l["node"] << 56) | (l["model"] << 48) | (l["G"] << 40) | (l["K"] << 32) |
              (l["row0"] << 16) | l["rows"] for l in layers], 16)
    hexlines(os.path.join(vec, "wli_groups.hex"), groups, 8)
    hexlines(os.path.join(vec, "wli_pf.hex"), pf, 186)
    hexlines(os.path.join(vec, "wli_rpf_addr.hex"), rpf, 8)
    hexlines(os.path.join(vec, "wli_rpf_exp.hex"), rpf_exp, 186)
    hexlines(os.path.join(vec, "wli_meta.hex"), [meta[k] for k in META_NAMES], 8)
    print("WLREF: layers=%d rows=%d (%d B) groups=%d stage_beats=%d weight_reqs=%d (4KiB crossings %d) "
          "param_crossings=%d rec_off0/16=%d/%d rpf=%d" %
          (len(layers), EXPECT_ROWS, EXPECT_ROWS * ROW_BYTES, len(groups), meta["stage_beats"], reqs, cross,
           pcross, offs[0], offs[16], len(rpf)))
    print("WLREF: vectors written to %s" % vec)
    return 0 if not FAILS else 1


# ----------------------------------------------------------------------------------------------
def selftest():
    # hand-computed record: words 0..35 = i + 1 (bias), 0x1000000+i (mult, bit 24 must be dropped),
    # 0x40+i (shift, bits above 5 must be dropped)
    words = [100 + i for i in range(12)] + [0xAB000000 | (0x10000 + i) for i in range(12)] + \
            [0xC0 | (i + 1) for i in range(12)]
    rec = struct.pack("<36I", *words)
    w = pf_word(rec)
    b, m, s = pf_fields(w)
    chk(b == [100 + i for i in range(12)], "selftest bias")
    chk(m == [(0x10000 + i) for i in range(12)], "selftest mult")
    chk(s == [(i + 1) for i in range(12)], "selftest shift (bits above 5 dropped)")
    chk(w >> 744 == 0, "selftest width")
    # request list: 5 rows = 30 beats -> 8,8,8,6
    r = load_requests(3, 5)
    chk([n for _, n in r] == [8, 8, 8, 6], "selftest request split")
    chk(r[0][0] == STAGE_BASE + 576 and r[1][0] == STAGE_BASE + 576 + 256, "selftest request address")
    chk(param_request(STAGE_BASE + 16) == (STAGE_BASE, 5), "selftest param request off 16")
    chk(param_request(STAGE_BASE + 64 + 16)[0] == STAGE_BASE + 64, "selftest param request alignment")
    chk(crosses_4k(0x10200FE0, 1) is False and crosses_4k(0x10200FE0, 2) is True and
        crosses_4k(0x10200FC0, 2) is False, "selftest 4K cross")
    print("WLREF: selftest %s checks=%d" % ("PASS" if not FAILS else "FAIL", CHECKS[0]))
    return 0 if not FAILS else 1


def main():
    ap = argparse.ArgumentParser(description="Independent reference/vector generator of the P10 weight loader")
    ap.add_argument("--repo-root", help="SoC_Camera_AI_FPGA directory")
    ap.add_argument("--out", help="output directory (outside the package); vectors go to <out>/vec")
    ap.add_argument("--gen-dir", help="directory with gen_p10_program.py outputs "
                                      "(program.map.json, hex/stage.hex256, hex/param.hex) to cross-check")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()
    if a.selftest:
        return selftest()
    if not a.repo_root or not a.out:
        ap.error("--repo-root and --out are required")
    rc = generate(os.path.abspath(a.repo_root), os.path.abspath(a.out),
                  os.path.abspath(a.gen_dir) if a.gen_dir else None)
    print("WLREF: %s checks=%d failures=%d" % ("PASS" if rc == 0 else "FAIL", CHECKS[0], len(FAILS)))
    return rc


if __name__ == "__main__":
    sys.exit(main())
