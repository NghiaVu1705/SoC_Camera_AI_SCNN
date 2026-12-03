#!/usr/bin/env python3
"""gen_p10_records.py - RTL-owned P10 record compiler for CR-P0-05.

Input:
  * the firmware program bundle (version 2) produced by gen_p10_program.py
  * the four src/model/layer_programs/layer_program_<model>.json files
  * weights/<model>.params_g12.bin and weights/<model>.rows192.bin
  Every input is pinned first: the layer programs against src/model/SHA256SUMS.txt, the assets against
  weights/SHA256SUMS.txt (an input that is not listed there stops the tool), and the program bundle must carry
  exactly these sources (graph digest, weights, params_g12 and LIF sections).

Output:
  * a deterministic record bundle containing 84 node records in six
    sections (CMD, PROOF, RELEASE, DESC, FRAME, META), 512-byte header,
    SHA-256 per section, CRC-32 per header and per node payload.
  * a JSON map with every SHA-256, stride, flag and node identity.
  * optional $readmemh files for the loader TB.

The static record of a node is the template of group 0 / tile 0 (Spec R-EX-04,
addendum 2.1).  This file also holds the reference of the per-command patch:
tile_grid() (8x16 raster, STEM exactly 8x16, OCR 1x16 with one odd 1x8 tile that
sets ocr_edge8), build_command()/build_proof() (the full record of any
tile x group), patch_command()/patch_proof() (template -> record, the rules the
engine sequencer implements).  The commands are emitted in engine issue order:
the tile raster outermost and the groups of a tile adjacent (--commands-order
tile_outer, the default; group_outer is the first release's group-major order).

Checks (CR-P0-05 condition (c); bundle generation always runs both):
  --check                  re-reads the written bundle FROM DISK (header CRC-32, section
                           SHA-256, strides, META, per-node CRC-32), compares the decoded
                           records with the compiled ones, runs the Python mirrors of the
                           canonical intrinsic checks and then sweeps EVERY command of every
                           conv-like node (3 939 = sum of G*tiles, odd OCR tile included):
                           the patched template must equal the fully built record, pass the
                           intrinsic, binding and release-mirror checks AND equal the record
                           of the INDEPENDENT SEMANTIC MODEL (field tables of the Addendum,
                           own tile raster, group parameters read from weights/*.bin, own
                           CRC-32 and tag-base formulas: the canonical mirrors only say that a
                           record would be admitted, they do not constrain bias/M/SH, relu,
                           the weight CRCs, the tag bases or the tile order).  Finally every
                           written file (records, exp_*.hex, bundle.hex256, cmds_*.hex with
                           their issue order, the map) is read back and checked at rest.
  --check-identity-overlay overlays a synthetic job/lease/tag tuple in place on
                           the command, proof and release records following
                           addendum 11 (not by rebuilding), re-runs every check,
                           requires the in-place proof to equal a freshly built
                           one, and proves the check can fail (negative controls on both
                           sides of every row and on the 512-bit reference bundle).
  --self-test              patches the builder (a bias taken from the wrong group, relu
                           inverted, a CRC over the wrong slice, column-major tiles, HEAD as
                           format 0, plan_base of the next node, per-command tag bases, ...):
                           the gate has to reject every one of these builders.
  --verify RECORDS         checks an existing records bundle (with --hex-dir, --commands-hex,
                           --commands-order, --map) at rest against --program-bundle; writes nothing.

No firmware file, no canonical RTL file and no Document is modified.
"""

import argparse
import hashlib
import json
import os
import struct
import sys
import zlib

sys.dont_write_bytecode = True

MAGIC = 0x52303150          # 'P10R'
VERSION = 1
PROGRAM_MAGIC = 0x42303150  # 'P10B'
PROGRAM_VERSION = 2         # firmware program bundle read by this tool
HEAP_PAGES = 512            # 2 MiB tensor heap in 4 KiB pages (CR-P0-06)
HEADER_BYTES = 512
NODE_COUNT = 84
MODELS = ("coarse", "helmet", "plate", "ocr")
RECORD_BASE = 0x10280000
# Issue order of the commands of a node (Spec R-EX-04 / R-EX-05, Phase 12 design S3): the engine walks the tile
# raster and issues the groups of one tile back to back, because DENSE / STEM / OCR share ONE source load per
# tile across the groups.  cmds_*.hex and iter_commands() use this order; `group_outer` (every group walks the
# whole raster, the order of the first release of this tool) stays available for tools that want it.
ORDER_TILE, ORDER_GROUP = "tile_outer", "group_outer"
COMMAND_ORDERS = (ORDER_TILE, ORDER_GROUP)
DEFAULT_ORDER = ORDER_TILE
SEC_CMD, SEC_PROOF, SEC_RELEASE, SEC_DESC, SEC_FRAME, SEC_META = range(6)
SEC_NAMES = ("cmd", "proof", "release", "desc", "frame", "meta")
CMD_BYTES = 416
PROOF_BYTES = 320
RELEASE_BYTES = 352
DESC_BYTES = 64
FRAME_BYTES = 128
META_BYTES = 32
STRIDES = (CMD_BYTES, PROOF_BYTES, RELEASE_BYTES, DESC_BYTES, FRAME_BYTES,
           META_BYTES)
SEC_BYTES = tuple(NODE_COUNT * s for s in STRIDES)
META_MAGIC = 0x4154454D      # 'META'

# command kind/profile values
KIND_DENSE, KIND_DW, KIND_STEM, KIND_OCR = 0, 1, 2, 3
FLAG_RELU = 1 << 0
FLAG_SKIP_RQ = 1 << 1
FLAG_PACKED_S1 = 1 << 2
FLAG_DW_SH2 = 1 << 3
FLAG_DW_SW2 = 1 << 4
FLAG_STEM_GRAY = 1 << 5
FLAG_FIRST = 1 << 6
FLAG_LAST = 1 << 7

# node class -> conv command kind; the firmware OP/PROFILE maps are mirrored.
OP = {"conv2d": 0, "add_requant_align": 1, "recurrent_lif": 2,
      "mean_fixed_6x6": 3, "height_mean_fixed2": 3, "nearest_upsample2x": 4,
      "spike_projection_1x1_S1": 5, "head_1x1_raw_s32": 6}
PROFILE = {"dense": 0, "depthwise_3x3": 1, "stem_3x3": 2,
           "dense_1x5_context": 3, "add_requant_align": 4,
           "mean_fixed_6x6": 5, "height_mean_fixed2": 6,
           "nearest_upsample2x": 7}


def fail(msg):
    raise SystemExit("P10-RECORD: ERROR: %s" % msg)


def sha256(data):
    return hashlib.sha256(data).digest()


def crc32(data, crc=0xFFFFFFFF):
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ (0xEDB88320 if (crc & 1) else 0)
    return crc ^ 0xFFFFFFFF


def bits(v, hi, lo):
    return (v >> lo) & ((1 << (hi - lo + 1)) - 1)


def signed(v, width):
    m = 1 << (width - 1)
    return (v & (m - 1)) - (v & m)


def prefix_mask(live):
    if live <= 0:
        return 0
    if live >= 12:
        return 0xFFF
    return 0xFFF >> (12 - live)


def channel_groups(channels):
    if channels <= 12:
        return 1
    if channels <= 24:
        return 2
    if channels <= 36:
        return 3
    if channels <= 48:
        return 4
    if channels <= 60:
        return 5
    if channels <= 72:
        return 6
    if channels <= 84:
        return 7
    if channels <= 96:
        return 8
    if channels <= 108:
        return 9
    if channels <= 120:
        return 10
    return 11


def channel_group_index(base):
    if base in (0, 12, 24, 36, 48, 60, 72, 84, 96, 108, 120):
        return base // 12
    return 15


def canonical_reference(bundle, available):
    return (((0 & 0xFFFFFFFF) << 480) |
            ((bundle >> 448) & 0xFFFFFFFF if (available >> 6) & 1 else 0) << 448 |
            ((bundle >> 352) & ((1 << 96) - 1) if (available >> 5) & 1 else 0) << 352 |
            ((bundle >> 288) & ((1 << 64) - 1) if (available >> 4) & 1 else 0) << 288 |
            ((bundle >> 224) & ((1 << 64) - 1) if (available >> 3) & 1 else 0) << 224 |
            ((bundle >> 160) & ((1 << 64) - 1) if (available >> 2) & 1 else 0) << 160 |
            ((bundle >> 96) & ((1 << 64) - 1) if (available >> 1) & 1 else 0) << 96 |
            ((bundle >> 0) & ((1 << 96) - 1) if available & 1 else 0))


def put(v, hi, lo, x):
    """OR a field into an integer that is still zero there (record builders)."""
    return v | ((x & ((1 << (hi - lo + 1)) - 1)) << lo)


def setbits(v, hi, lo, x):
    """Replace a field (patches and overlays of an existing record)."""
    mask = ((1 << (hi - lo + 1)) - 1) << lo
    return (v & ~mask) | ((x << lo) & mask)


# ---------------------------------------------------------------------------
# Firmware program bundle parser
# ---------------------------------------------------------------------------

def read_program_bundle(path):
    data = open(path, "rb").read()
    if len(data) < HEADER_BYTES:
        fail("program bundle shorter than 512 B: %s" % path)
    magic, version, header_bytes = struct.unpack_from("<IHH", data, 0)
    total, node_count = struct.unpack_from("<II", data, 8)
    if magic != PROGRAM_MAGIC:
        fail("program bundle magic 0x%08x != 0x%08x" % (magic, PROGRAM_MAGIC))
    if version != PROGRAM_VERSION or header_bytes != HEADER_BYTES:
        fail("program bundle version %d / header %d, expected version %d / %d" %
             (version, header_bytes, PROGRAM_VERSION, HEADER_BYTES))
    if node_count != NODE_COUNT:
        fail("program bundle node_count %d != 84" % node_count)
    if total != len(data):
        fail("program bundle total_bytes %d != file %d" % (total, len(data)))
    graph_sha = data[0x14:0x34]
    weights_sha = data[0x34:0x54]
    secs = []
    for i in range(5):
        off, nbytes = struct.unpack_from("<II", data, 0x54 + i * 40)
        h = data[0x54 + i * 40 + 8:0x54 + i * 40 + 40]
        if off + nbytes > len(data):
            fail("program section %d out of range" % i)
        blob = data[off:off + nbytes]
        if sha256(blob) != h:
            fail("program section %d SHA-256 mismatch" % i)
        secs.append(blob)
    models = []
    for i in range(4):
        base = 0x11C + i * 32
        (node_first, node_count_m, weight_offset, weight_rows,
         param_offset, param_bytes, lif_offset, lif_bytes) = struct.unpack_from(
            "<IIIIIIII", data, base)
        models.append({
            "name": MODELS[i], "node_first": node_first,
            "node_count": node_count_m, "weight_offset": weight_offset,
            "weight_rows": weight_rows, "param_offset": param_offset,
            "param_bytes": param_bytes, "lif_offset": lif_offset,
            "lif_bytes": lif_bytes,
        })
    return {
        "data": data, "graph_sha256": graph_sha, "weights_sha256": weights_sha,
        "sections": secs, "models": models,
    }


def parse_layer_programs(root):
    out = []
    for model in MODELS:
        path = os.path.join(root, "src", "model", "layer_programs",
                            "layer_program_%s.json" % model)
        raw = open(path, "rb").read()
        prog = json.loads(raw)
        nodes = prog.get("nodes", [])
        if not nodes:
            fail("empty layer program %s" % model)
        out.append({"name": model, "raw": raw, "prog": prog, "nodes": nodes, "root": root})
    total = sum(len(m["nodes"]) for m in out)
    if total != NODE_COUNT:
        fail("layer programs total %d nodes, expected 84" % total)
    return out


def decode_desc128(blob):
    w0, w1 = struct.unpack("<QQ", blob)
    return {
        "word0": w0, "word1": w1, "value": w0 | (w1 << 64),
        "node_id": (w1 >> 56) & 0xFF, "layer_id": (w1 >> 48) & 0xFF,
        "op": (w1 >> 44) & 0xF, "profile": (w1 >> 40) & 0xF,
        "flags": (w1 >> 32) & 0xFF, "C": (w0 >> 56) & 0xFF,
        "H": (w0 >> 46) & 0x3FF, "W": (w0 >> 36) & 0x3FF,
        "K": ((w0 >> 30) & 0x3F) + 1, "G": (w0 >> 26) & 0xF,
        "tiles": (w0 >> 16) & 0x3FF, "next": (w0 >> 8) & 0xFF,
        "checksum": w0 & 0xFF, "param_idx": (w1 >> 5) & 0xFF,
        "dep_a": (w1 >> 22) & 0xFF, "dep_b": (w1 >> 14) & 0xFF,
        "src_arena": (w1 >> 31) & 1, "dst_arena": (w1 >> 30) & 1,
        "src_b_arena": (w1 >> 13) & 1,
    }


def decode_param_row(blob, op):
    """Parameter row (Spec D.2).  ADD rows (op 1) carry the two branch
    parameters in words 0/1 instead of the input geometry (CR-P0-14)."""
    w0, w1, w2, w3 = struct.unpack("<IIII", blob)
    row = {
        "word0": w0, "word1": w1, "word2": w2, "word3": w3,
        "weight_row_base": w2 & 0x3FF, "weight_rows": (w2 >> 10) & 0x3FF,
        "param_base": (w2 >> 20) & 0xFFF,
        "dst_page": w3 >> 22, "src_bits": w3 & 0x3FFFFF,
    }
    if op == 1:
        row.update({"m_a": w0 & 0xFFFFFF, "sh_a": (w0 >> 24) & 0x3F, "rsv_a": w0 >> 30,
                    "m_b": w1 & 0xFFFFFF, "sh_b": (w1 >> 24) & 0x3F, "rsv_b": w1 >> 30})
    else:
        row.update({"Cin": w0 & 0xFF, "stride_h": (w0 >> 8) & 0xF,
                    "stride_w": (w0 >> 12) & 0xF, "pad_top": (w0 >> 16) & 0xFF,
                    "pad_left": (w0 >> 24) & 0xFF,
                    "in_H": w1 & 0x3FF, "in_W": (w1 >> 10) & 0x3FF,
                    "kh": (w1 >> 20) & 0xF, "kw": (w1 >> 24) & 0xF,
                    "flags2": (w1 >> 28) & 0xF})
    return row


def crc8_120(desc_value):
    crc = 0xFF
    for bit in range(127, 7, -1):
        b = (desc_value >> bit) & 1
        inv = (crc >> 7) & 1
        crc = ((crc << 1) & 0xFF)
        if inv ^ b:
            crc ^= 0x07
    return crc


def verify_program_against_programs(bundle, progs):
    """Recompute descriptor/param rows and compare with the firmware bundle."""
    desc_blob = bundle["sections"][0]
    param_blob = bundle["sections"][1]
    if len(desc_blob) != 84 * 16 or len(param_blob) != 84 * 16:
        fail("program descriptor/param section size is not 84*16")
    gid = 0
    for m in progs:
        for i, n in enumerate(m["nodes"]):
            d = decode_desc128(desc_blob[gid * 16:(gid + 1) * 16])
            p = decode_param_row(param_blob[gid * 16:(gid + 1) * 16], d["op"])
            if d["node_id"] != gid:
                fail("%s node %d descriptor node_id %d" % (m["name"], i, d["node_id"]))
            if crc8_120(d["value"]) != d["checksum"]:
                fail("%s node %d descriptor CRC-8 mismatch" % (m["name"], i))
            out_shape = n.get("out_shape_chw", [1, 1, 1])
            if [d["C"], d["H"], d["W"]] != [int(v) for v in out_shape]:
                fail("%s node %d descriptor shape != layer program" % (m["name"], i))
            if p["src_bits"] != 0:
                fail("%s node %d parameter word 3 [21:0] = 0x%x, CR-P0-08 needs 0" %
                     (m["name"], i, p["src_bits"]))
            if d["op"] == 6:
                if p["dst_page"] != 0:
                    fail("%s node %d: HEAD dst_page != 0" % (m["name"], i))
            elif p["dst_page"] >= HEAP_PAGES:
                fail("%s node %d dst_page %d outside the %d-page heap" %
                     (m["name"], i, p["dst_page"], HEAP_PAGES))
            cp = n.get("executes_on", {}).get("full_engine", {}).get("command_plan")
            if d["op"] in (0, 5, 6):
                if cp is None or (d["K"], d["G"], d["tiles"]) != (
                        int(cp["K"]), int(cp["G"]), int(cp["tiles"])):
                    fail("%s node %d descriptor K/G/tiles %s != command plan" %
                         (m["name"], i, (d["K"], d["G"], d["tiles"])))
            elif (d["K"], d["G"], d["tiles"]) != (1, 1, 1):
                fail("%s node %d: non-conv node must carry K=G=tiles=1" % (m["name"], i))
            if d["op"] == 1:
                # CR-P0-14: branch a = dep_node_a, matched to quant.legs by tensor name
                legs = n["quant"]["legs"]
                want = {}
                for leg in legs.values():
                    want[leg["input"]] = (int(leg["multiplier"]["constant"]),
                                          int(leg["shift"]["constant"]))
                ins = n["inputs"]
                if want.get(ins[0]) != (p["m_a"], p["sh_a"]) or \
                        want.get(ins[1]) != (p["m_b"], p["sh_b"]) or p["rsv_a"] or p["rsv_b"]:
                    fail("%s node %d ADD parameters do not match quant.legs" % (m["name"], i))
            else:
                geom = n.get("geometry", {})
                in_shape = n.get("in_shape_chw", [1, 1, 1])
                stride = geom.get("stride_hw", [1, 1])
                kernel = geom.get("kernel_hw", [1, 1])
                pad = geom.get("padding_tblr", [0, 0, 0, 0])
                if p["Cin"] != int(in_shape[0]) or p["in_H"] != int(in_shape[1]) \
                        or p["in_W"] != int(in_shape[2]):
                    fail("%s node %d param cin/in shape mismatch" % (m["name"], i))
                if p["stride_h"] != int(stride[0]) or p["stride_w"] != int(stride[1]):
                    fail("%s node %d param stride mismatch" % (m["name"], i))
                if p["kh"] != int(kernel[0]) or p["kw"] != int(kernel[1]):
                    fail("%s node %d param kernel mismatch" % (m["name"], i))
                if p["pad_top"] != int(pad[0]) or p["pad_left"] != int(pad[2]):
                    fail("%s node %d param pad mismatch" % (m["name"], i))
            gid += 1


# ---------------------------------------------------------------------------
# Static record builders
# ---------------------------------------------------------------------------

def make_seed(model, node, desc_blob, param_blob, pgroup, extra=b""):
    h = hashlib.sha256()
    h.update(b"P10REC-v1\0")
    h.update(model.encode("ascii"))
    h.update(struct.pack("<H", node))
    h.update(desc_blob)
    h.update(param_blob)
    h.update(pgroup)
    h.update(extra)
    return h.digest()


def seed32(s, off):
    return struct.unpack_from("<I", s, off)[0]


def seed64(s, off):
    return struct.unpack_from("<Q", s, off)[0]


def identity(seed, node):
    """Deterministic template identity tuple.  Nonzero where the ABI needs it."""
    stream = b""
    ctr = 0
    while len(stream) < 160:
        stream += hashlib.sha256(b"P10IDENT" + seed +
                                 bytes([ctr & 0xFF])).digest()
        ctr += 1
    job = seed64(stream, 0) | 1
    plan_base = (0x20000000 + node * 0x1000) & 0xFFFFFFFF
    numeric_lease = seed64(stream, 8) | 1
    numeric_tag = seed32(stream, 16)
    release_tag = seed32(stream, 20)
    source_lease = seed64(stream, 24) | 1
    weight_lease = seed64(stream, 32) | 1
    weight_corr_a = seed32(stream, 40)
    weight_corr_b = seed32(stream, 44)
    source_generation = seed64(stream, 48) | 1
    source_corr = seed32(stream, 56)
    context = seed32(stream, 60)
    destination = seed32(stream, 64)
    output_lease = seed64(stream, 68) | 1
    output_claim = seed32(stream, 76)
    output_corr = seed32(stream, 80)
    frame_lease = seed64(stream, 84) | 1
    ref_a = int.from_bytes(stream[92:104], "little")
    ref_b = seed64(stream, 104)
    digest_a = int.from_bytes(hashlib.sha256(b"A" + stream).digest(), "little")
    digest_b = int.from_bytes(hashlib.sha256(b"B" + stream).digest(), "little")
    digest_c = int.from_bytes(hashlib.sha256(b"C" + stream).digest(), "little")
    return {
        "job": job, "plan_base": plan_base, "numeric_lease": numeric_lease,
        "numeric_tag": numeric_tag, "release_tag": release_tag,
        "source_lease": source_lease, "weight_lease": weight_lease,
        "weight_corr_a": weight_corr_a, "weight_corr_b": weight_corr_b,
        "source_generation": source_generation, "source_corr": source_corr,
        "context": context, "destination": destination,
        "output_lease": output_lease, "output_claim": output_claim,
        "output_corr": output_corr, "frame_lease": frame_lease,
        "source_pool": node & 1,
        "drain_base": (0x1A000000 + node * 0x10000) & 0xFFFFFFFF,
        "ref_a": ref_a, "ref_b": ref_b,
        "digest_a": digest_a, "digest_b": digest_b, "digest_c": digest_c,
    }


def make_reference_bundle(ident, output_corr):
    ref = 0
    ref = put(ref, 95, 0, ident["ref_a"])
    ref = put(ref, 159, 96, ident["job"])
    ref = put(ref, 223, 160, ident["ref_b"])
    ref = put(ref, 287, 224, 0)
    ref = put(ref, 351, 288, 0)
    ref = put(ref, 447, 352, ident["ref_a"])
    ref = put(ref, 479, 448, output_corr)
    ref = put(ref, 511, 480, 0)
    return ref


def make_cmd_desc(C, H, W, th, tw, fmt, base, context, destination,
                  drain_base, mask=None, ty=0, tx=0):
    plane = H * W
    pixels = th * tw
    if mask is None:
        mask = prefix_mask(min(12, C - base))
    d = 0
    d = put(d, 334, 303, drain_base)
    d = put(d, 302, 271, destination)
    d = put(d, 270, 239, context)
    d = put(d, 238, 227, mask)
    d = put(d, 226, 225, fmt)
    d = put(d, 224, 216, pixels)
    d = put(d, 215, 200, plane)
    d = put(d, 199, 184, tw)
    d = put(d, 183, 168, th)
    d = put(d, 167, 152, tx)
    d = put(d, 151, 136, ty)
    d = put(d, 135, 120, W)
    d = put(d, 119, 104, H)
    d = put(d, 103, 88, base)
    d = put(d, 87, 72, C)
    return d


def tile_grid(kind, H, W):
    """Tile grid of one conv-like node (Spec R-EX-04): raster 8x16 over the output
    plane, last tiles clipped to H/W; STEM tiles are exactly 8x16; OCR tiles are
    1x16 with one odd 1x8 tile (ocr_edge8) when W % 16 == 8.  Each tile is
    (ty, tx, th, tw, edge8); ty/tx are the output-plane pixel coordinates of the
    tile origin (descriptor tile_y/tile_x)."""
    th_max = 1 if kind == KIND_OCR else 8
    if kind == KIND_OCR and H != 1:
        fail("OCR node with H=%d" % H)
    tiles = []
    for ty in range(0, H, th_max):
        for tx in range(0, W, 16):
            th = min(th_max, H - ty)
            tw = min(16, W - tx)
            if kind == KIND_STEM and (th, tw) != (8, 16):
                fail("STEM tile %dx%d is not 8x16 (plane %dx%d)" % (th, tw, H, W))
            if kind == KIND_OCR and tw not in (8, 16):
                fail("OCR tile width %d is neither 16 nor 8" % tw)
            tiles.append((ty, tx, th, tw, kind == KIND_OCR and tw == 8))
    return tiles


def make_null_desc(ident):
    return make_cmd_desc(1, 1, 1, 1, 1, 0, 0, ident["context"],
                         ident["destination"], 0x1A000000 & 0xFFFFFFFF)


def build_command(node_ctx, null_template=False, group=0, tile=None):
    """Full command record of one (group, tile).  The static bundle stores the
    template: group 0 and the first tile of tile_grid()."""
    ident = node_ctx["ident"]
    edge8 = False
    ty = tx = 0
    if null_template:
        C = H = W = th = tw = 1
        fmt = 0
        base = 0
        cin = 1
        kb = 1
        tail = 0x0001
        kind = KIND_DENSE
        flags = {}
        g = 1
        drain_base = ident["drain_base"]
        desc335 = make_null_desc(ident)
        plan_base = ident["plan_base"]
        source_base = 0
        dense_base = 0
    else:
        d = node_ctx["desc"]
        p = node_ctx["param"]
        cp = node_ctx["cp"]
        C, H, W = d["C"], d["H"], d["W"]
        kind = node_ctx["kind"]
        fmt = int(cp.get("format", 0))
        g = int(cp.get("G", d["G"]))
        kb = int(cp.get("K", d["K"]))
        flags = cp.get("flags", {})
        cin = p["Cin"]
        if kind == KIND_DW:
            cin = C
            kb = 1
            tail = 0x01FF
        elif kind == KIND_STEM:
            gray = bool(flags.get("stem_gray", False))
            cin = 1 if gray else 3
            kb = 1 if gray else 2
            tail = 0x01FF if gray else 0x07FF
        elif kind == KIND_OCR:
            cin = 128
            kb = 40
            tail = 0xFFFF
        else:
            kb = (cin + 15) >> 4
            low = cin & 15
            tail = 0xFFFF if low == 0 else (1 << low) - 1
        if tile is None:
            tile = tile_grid(kind, H, W)[0]
        ty, tx, th, tw, edge8 = tile
        if not 0 <= group < g:
            fail("node %d: group %d outside 0..%d" % (node_ctx["node"], group, g - 1))
        base = 12 * group
        plan_base = ident["plan_base"]
        source_base = (0x15000000 + node_ctx["node"] * 0x10000) & 0xFFFFFFFF
        dense_base = (0x14000000 + node_ctx["node"] * 0x10000) & 0xFFFFFFFF
        drain_base = ident["drain_base"]
        desc335 = make_cmd_desc(C, H, W, th, tw, fmt, base,
                                ident["context"], ident["destination"],
                                drain_base, ty=ty, tx=tx)
    if kind == KIND_DENSE:
        source_base = 0
    if kind != KIND_DENSE:
        dense_base = 0
    ref = make_reference_bundle(ident, ident["output_corr"])

    c = 0
    c = put(c, 63, 0, ident["job"])
    c = put(c, 95, 64, plan_base)
    c = put(c, 607, 96, ref)
    c = put(c, 614, 608, 0x77)
    c = put(c, 615, 615, 1)
    c = put(c, 871, 616, ident["digest_a"])
    c = put(c, 1127, 872, ident["digest_b"])
    c = put(c, 1383, 1128, ident["digest_c"])
    c = put(c, 1447, 1384, ident["numeric_lease"])
    c = put(c, 1479, 1448, ident["numeric_tag"])
    c = put(c, 1511, 1480, ident["release_tag"])
    c = put(c, 1575, 1512, ident["source_lease"])
    c = put(c, 1639, 1576, ident["weight_lease"])
    c = put(c, 1671, 1640, ident["weight_corr_a"])
    c = put(c, 1703, 1672, ident["weight_corr_b"])
    rows = g * kb
    c = put(c, 1713, 1704, rows)
    c = put(c, 1723, 1714, group * kb)
    c = put(c, 1739, 1724, cin)
    c = put(c, 1746, 1740, kb)
    c = put(c, 1762, 1747, tail)
    c = put(c, 1763, 1763, ident["source_pool"])
    c = put(c, 1827, 1764, ident["source_generation"])
    c = put(c, 1859, 1828, ident["source_corr"])
    c = put(c, 1861, 1860, kind)
    c = put(c, 1893, 1862, source_base)
    if kind == KIND_DW:
        c = put(c, 1894, 1894, 1 if flags.get("dw_sh2", False) else 0)
        c = put(c, 1895, 1895, 1 if flags.get("dw_sw2", False) else 0)
    elif kind == KIND_STEM:
        c = put(c, 1896, 1896, 1 if flags.get("stem_gray", False) else 0)
    elif kind == KIND_OCR:
        c = put(c, 1897, 1897, 1 if edge8 else 0)    # set by the odd 1x8 tile only
    elif kind == KIND_DENSE:
        c = put(c, 1898, 1898, 1 if flags.get("dense_packed_s1", False) else 0)
    c = put(c, 1930, 1899, (0x11000000 + node_ctx["node"] * 0x10000) & 0xFFFFFFFF)
    c = put(c, 1962, 1931, (0x12000000 + node_ctx["node"] * 0x10000) & 0xFFFFFFFF)
    c = put(c, 1994, 1963, (0x13000000 + node_ctx["node"] * 0x10000) & 0xFFFFFFFF)
    c = put(c, 2026, 1995, dense_base)
    c = put(c, 2058, 2027, ident["context"])
    c = put(c, 2090, 2059, ident["destination"])
    c = put(c, 2092, 2091, fmt)
    c = put(c, 2156, 2093, ident["output_lease"])
    c = put(c, 2188, 2157, ident["output_claim"])
    c = put(c, 2220, 2189, ident["output_corr"])
    c = put(c, 2555, 2221, desc335)

    # numeric: parameters of the group (zero for NULL_CONV)
    if null_template:
        bias = [0] * 12
        mult = [0] * 12
        shift = [0] * 12
        relu = [0] * 12
    else:
        bias, mult, shift, relu = node_ctx["numeric_fn"](group)[:4]
    for lane in range(12):
        c = put(c, 2556 + 32 * lane + 31, 2556 + 32 * lane, bias[lane])
        c = put(c, 2940 + 24 * lane + 23, 2940 + 24 * lane, mult[lane])
        c = put(c, 3228 + 6 * lane + 5, 3228 + 6 * lane, shift[lane])
        c = put(c, 3300 + lane, 3300 + lane, relu[lane])
    return c, desc335, rows


def build_proof(cmd, desc335, node_ctx, null_template=False):
    d = desc335
    job = bits(cmd, 63, 0)
    plan_base = bits(cmd, 95, 64)
    cin = bits(cmd, 1739, 1724)
    rows = bits(cmd, 1713, 1704)
    fmt = bits(cmd, 2092, 2091)
    th = bits(d, 183, 168)
    tw = bits(d, 199, 184)
    kind = bits(cmd, 1861, 1860)
    if null_template:
        in_H = in_W = 1
        kh = kw = sh = sw = pt = pb = pl = pr = 1 if False else 0
        kh = kw = sh = sw = 1
        pt = pb = pl = pr = 0
        layout = 0
        materialized = materialized_live = 1
        base = 0
    else:
        p = node_ctx["param"]
        geom = node_ctx["geom"]
        in_H, in_W = p["in_H"], p["in_W"]
        kh, kw = p["kh"], p["kw"]
        sh, sw = p["stride_h"], p["stride_w"]
        pt, pl = p["pad_top"], p["pad_left"]
        pads = geom.get("padding_tblr", [pt, 0, pl, 0])
        pb = int(pads[1]) if len(pads) > 1 else 0
        pr = int(pads[3]) if len(pads) > 3 else 0
        base = bits(d, 103, 88)
        if kind == KIND_DENSE:
            layout = 1 if bits(cmd, 1898, 1898) else 0
            materialized = cin
            materialized_live = cin
        elif kind == KIND_DW:
            layout = 2
            materialized = 12
            live = bits(d, 87, 72) - base
            materialized_live = 12 if live >= 12 else live
        elif kind == KIND_STEM:
            gray = bits(cmd, 1896, 1896)
            layout = 4 if gray else 3
            materialized = 1 if gray else 3
            materialized_live = materialized
        else:
            layout = 6 if bits(cmd, 1897, 1897) else 5
            materialized = 128
            materialized_live = 128
    patch_h = (th - 1) * sh + kh
    patch_w = (tw - 1) * sw + kw
    words_row = ((patch_w + 15) >> 4) if layout == 1 else ((patch_w + 1) >> 1)
    plane_words = patch_h * words_row
    source_words = materialized * plane_words
    weight_words = 48 * rows
    origin_y = (bits(d, 151, 136) * sh - pt) & 0xFFFF
    origin_x = (bits(d, 167, 152) * sw - pl) & 0xFFFF

    p = 0
    p = put(p, 7, 0, 1)
    p = put(p, 103, 72, plan_base)
    p = put(p, 167, 104, job)
    p = put(p, 679, 168, bits(cmd, 607, 96))
    p = put(p, 686, 680, bits(cmd, 614, 608))
    p = put(p, 687, 687, bits(cmd, 615, 615))
    p = put(p, 943, 688, bits(cmd, 871, 616))
    p = put(p, 1199, 944, bits(cmd, 1127, 872))
    p = put(p, 1455, 1200, bits(cmd, 1383, 1128))
    p = put(p, 1463, 1456, bits(d, 7, 0))
    p = put(p, 1479, 1464, bits(d, 23, 8))
    p = put(p, 1511, 1480, bits(d, 71, 40))
    p = put(p, 1527, 1512, bits(d, 39, 24))
    p = put(p, 1559, 1544, cin)
    p = put(p, 1575, 1560, in_H)
    p = put(p, 1591, 1576, in_W)
    p = put(p, 1594, 1592, kh)
    p = put(p, 1597, 1595, kw)
    p = put(p, 1599, 1598, sh)
    p = put(p, 1601, 1600, sw)
    p = put(p, 1604, 1602, pt)
    p = put(p, 1607, 1605, pb)
    p = put(p, 1610, 1608, pl)
    p = put(p, 1613, 1611, pr)
    p = put(p, 1621, 1614, materialized)
    p = put(p, 1629, 1622, materialized_live)
    p = put(p, 1645, 1630, base if kind == KIND_DW else 0)   # only DW patches carry the channel base
    p = put(p, 1661, 1646, origin_y)
    p = put(p, 1677, 1662, origin_x)
    p = put(p, 1680, 1678, layout)
    p = put(p, 1686, 1681, patch_h)
    p = put(p, 1692, 1687, patch_w)
    p = put(p, 1697, 1693, words_row)
    p = put(p, 1710, 1698, plane_words)
    p = put(p, 1727, 1711, source_words)
    p = put(p, 1744, 1728, source_words)
    p = put(p, 1745, 1745, bits(cmd, 1763, 1763))
    p = put(p, 1809, 1746, bits(cmd, 1827, 1764))
    p = put(p, 1841, 1810, bits(cmd, 1859, 1828))
    p = put(p, 1881, 1874, 0xFF)
    p = put(p, 1945, 1882, bits(cmd, 1575, 1512))
    p = put(p, 2009, 1946, bits(cmd, 1639, 1576))
    p = put(p, 2041, 2010, bits(cmd, 1671, 1640))
    p = put(p, 2073, 2042, bits(cmd, 1703, 1672))
    p = put(p, 2083, 2074, rows)
    p = put(p, 2100, 2084, weight_words)
    p = put(p, 2117, 2101, weight_words)
    p = put(p, 2189, 2182, 0xFF)
    p = put(p, 2253, 2190, bits(cmd, 1447, 1384))
    p = put(p, 2285, 2254, bits(cmd, 1479, 1448))
    p = put(p, 2317, 2286, bits(cmd, 1511, 1480))
    p = put(p, 2349, 2318, bits(cmd, 2058, 2027))
    p = put(p, 2381, 2350, bits(cmd, 2090, 2059))
    p = put(p, 2383, 2382, fmt)
    p = put(p, 2447, 2384, bits(cmd, 2156, 2093))
    p = put(p, 2479, 2448, bits(cmd, 2188, 2157))
    p = put(p, 2511, 2480, bits(cmd, 2220, 2189))
    p = put(p, 2545, 2544, 3)
    p = put(p, 2548, 2546, 7)
    return p


def build_release(proof):
    return proof | (0x3F << 2581)


def make_frame_config(ident):
    job = ident["job"] & ((1 << 64) - 1)
    lease = ident["frame_lease"] & ((1 << 64) - 1)
    claim = ident["output_claim"]
    ref = 0
    ref = put(ref, 95, 0, ident["ref_a"])
    ref = put(ref, 159, 96, job)
    ref = put(ref, 223, 160, 0)
    ref = put(ref, 287, 224, 0)
    ref = put(ref, 351, 288, lease)
    ref = put(ref, 447, 352, ident["ref_a"])
    ref = put(ref, 479, 448, claim)
    ref = put(ref, 511, 480, 0)
    f = 0
    f = put(f, 31, 0, 0x01000000 + (ident["job"] & 0xFFFF))
    f = put(f, 95, 32, lease)
    f = put(f, 159, 96, job)
    f = put(f, 191, 160, claim)
    f = put(f, 223, 192, ident["numeric_tag"])
    f = put(f, 255, 224, ident["context"])
    f = put(f, 287, 256, ident["destination"])
    f = put(f, 319, 288, 0x1A000000 + (ident["job"] & 0xFFFF))
    f = put(f, 831, 320, ref)
    f = put(f, 838, 832, 0x77)
    f = put(f, 839, 839, 1)
    return f


# ---------------------------------------------------------------------------
# Python mirror of the canonical intrinsic checks
# ---------------------------------------------------------------------------

def command_intrinsic_bad(c):
    d = bits(c, 2555, 2221)
    refs = bits(c, 607, 96)
    available = bits(c, 614, 608)
    channels = bits(d, 87, 72)
    base = bits(d, 103, 88)
    h = bits(d, 119, 104)
    w = bits(d, 135, 120)
    y = bits(d, 151, 136)
    x = bits(d, 167, 152)
    th = bits(d, 183, 168)
    tw = bits(d, 199, 184)
    pixels = bits(d, 224, 216)
    fmt = bits(d, 226, 225)
    mask = bits(d, 238, 227)
    cin = bits(c, 1739, 1724)
    kb = bits(c, 1746, 1740)
    tail = bits(c, 1762, 1747)
    kind = bits(c, 1861, 1860)
    groups = channel_groups(channels)
    group_index = channel_group_index(base)
    live = channels - base
    expected_mask = prefix_mask(min(12, live) if live > 0 else 0)
    expected_tail = 0xFFFF if (cin & 15) == 0 else ((1 << (cin & 15)) - 1)
    plane = h * w
    tile = th * tw
    inputs = pixels * kb
    rows = groups * kb
    row_base = group_index * kb
    last_row = bits(c, 1723, 1714) + kb - 1
    ref_bad = (bits(c, 615, 615) != 1 or available not in (0x57, 0x77)
               or refs != canonical_reference(refs, available)
               or bits(refs, 159, 96) != bits(c, 63, 0)
               or (((available >> 5) & 1) and bits(refs, 447, 352) != bits(refs, 95, 0))
               or bits(refs, 479, 448) != bits(c, 2220, 2189))
    geometry_bad = (channels == 0 or channels > 128 or group_index == 15
                    or base >= channels or mask != expected_mask
                    or h == 0 or w == 0 or plane == 0 or plane > 61440
                    or plane != bits(d, 215, 200)
                    or ((y >> 15) & 1) or ((x >> 15) & 1) or y >= h or x >= w
                    or th == 0 or th > 8 or tw == 0 or tw > 16
                    or tile == 0 or tile > 128 or tile != pixels
                    or y + th > h or x + tw > w
                    or fmt > 1 or bits(c, 2092, 2091) > 1
                    or bits(c, 2058, 2027) != bits(d, 270, 239)
                    or bits(c, 2090, 2059) != bits(d, 302, 271))
    if kind == KIND_DENSE:
        dense_k = (cin + 15) >> 4
        profile_bad = (cin == 0 or cin > 128 or kb != dense_k
                       or tail != expected_tail or bits(c, 1893, 1862) != 0
                       or bits(c, 1897, 1894) != 0)
    elif kind == KIND_DW:
        profile_bad = (cin != channels or kb != 1 or tail != 0x01FF
                       or bits(c, 1898, 1896) != 0 or bits(c, 2026, 1995) != 0)
    elif kind == KIND_STEM:
        gray = bits(c, 1896, 1896)
        profile_bad = ((cin != 1 or kb != 1 or tail != 0x01FF) if gray
                       else (cin != 3 or kb != 2 or tail != 0x07FF))
        profile_bad = (profile_bad or th != 8 or tw != 16 or pixels != 128
                       or bits(c, 1894, 1894) or bits(c, 1895, 1895)
                       or bits(c, 1897, 1897) or bits(c, 1898, 1898)
                       or bits(c, 2026, 1995) != 0)
    else:
        profile_bad = (cin != 128 or kb != 40 or tail != 0xFFFF
                       or th != 1 or tw != (8 if bits(c, 1897, 1897) else 16)
                       or bits(c, 1896, 1894) != 0 or bits(c, 1898, 1898)
                       or bits(c, 2026, 1995) != 0)
    numeric_bad = 0
    for lane in range(12):
        lane_mask = (mask >> lane) & 1
        bias = bits(c, 2556 + 32 * lane + 31, 2556 + 32 * lane)
        m = bits(c, 2940 + 24 * lane + 23, 2940 + 24 * lane)
        sh = bits(c, 3228 + 6 * lane + 5, 3228 + 6 * lane)
        relu = bits(c, 3300 + lane, 3300 + lane)
        if (not lane_mask and bias != 0) \
                or ((fmt == 1 or not lane_mask) and (m != 0 or sh != 0 or relu != 0)) \
                or (fmt == 0 and lane_mask and sh > 55):
            numeric_bad = 1
    mac_end = bits(c, 1930, 1899) + pixels - 1
    rq_end = bits(c, 1962, 1931) + pixels - 1
    weight_end = bits(c, 1994, 1963) + inputs - 1
    source_base = bits(c, 2026, 1995) if kind == KIND_DENSE else bits(c, 1893, 1862)
    source_end = source_base + (inputs - 1 if kind == KIND_DENSE else pixels - 1)
    count_bad = (kb == 0 or inputs == 0 or inputs > 5120
                 or rows > 512 or rows != bits(c, 1713, 1704)
                 or row_base != bits(c, 1723, 1714) or last_row >= rows
                 or mac_end > 0xFFFFFFFF
                 or (fmt == 0 and rq_end > 0xFFFFFFFF)
                 or weight_end > 0xFFFFFFFF or source_end > 0xFFFFFFFF)
    return bool(ref_bad or geometry_bad or profile_bad or numeric_bad or count_bad)


def proof_binding_bad(p, c):
    """Mirror of proof_binding_bad(p, c, reference_equal) of eits_conv_parent_adapter.v; reference_equal is the
    comparison of the full 512-bit reference bundle, cmd[607:96] == proof[679:168] (rule W3)."""
    d = bits(c, 2555, 2221)
    return bool(
        bits(p, 103, 72) != bits(c, 95, 64)
        or bits(p, 167, 104) != bits(c, 63, 0)
        or bits(p, 679, 168) != bits(c, 607, 96)
        or bits(p, 686, 680) != bits(c, 614, 608)
        or bits(p, 687, 687) != bits(c, 615, 615)
        or bits(p, 943, 688) != bits(c, 871, 616)
        or bits(p, 1199, 944) != bits(c, 1127, 872)
        or bits(p, 1455, 1200) != bits(c, 1383, 1128)
        or bits(p, 1463, 1456) != bits(d, 7, 0)
        or bits(p, 1479, 1464) != bits(d, 23, 8)
        or bits(p, 1511, 1480) != bits(d, 71, 40)
        or bits(p, 1527, 1512) != bits(d, 39, 24)
        or bits(p, 1559, 1544) != bits(c, 1739, 1724)
        or bits(p, 1745, 1745) != bits(c, 1763, 1763)
        or bits(p, 1809, 1746) != bits(c, 1827, 1764)
        or bits(p, 1841, 1810) != bits(c, 1859, 1828)
        or bits(p, 1945, 1882) != bits(c, 1575, 1512)
        or bits(p, 2009, 1946) != bits(c, 1639, 1576)
        or bits(p, 2041, 2010) != bits(c, 1671, 1640)
        or bits(p, 2073, 2042) != bits(c, 1703, 1672)
        or bits(p, 2083, 2074) != bits(c, 1713, 1704)
        or bits(p, 2253, 2190) != bits(c, 1447, 1384)
        or bits(p, 2285, 2254) != bits(c, 1479, 1448)
        or bits(p, 2317, 2286) != bits(c, 1511, 1480)
        or bits(p, 2349, 2318) != bits(c, 2058, 2027)
        or bits(p, 2381, 2350) != bits(c, 2090, 2059)
        or bits(p, 2383, 2382) != bits(c, 2092, 2091)
        or bits(p, 2447, 2384) != bits(c, 2156, 2093)
        or bits(p, 2479, 2448) != bits(c, 2188, 2157)
        or bits(p, 2511, 2480) != bits(c, 2220, 2189))


def proof_intrinsic_bad(p, c):
    d = bits(c, 2555, 2221)
    refs = bits(p, 679, 168)
    available = bits(p, 686, 680)
    layout = bits(p, 1680, 1678)
    kh = bits(p, 1594, 1592)
    kw = bits(p, 1597, 1595)
    sh = bits(p, 1599, 1598)
    sw = bits(p, 1601, 1600)
    pt = bits(p, 1604, 1602)
    pb = bits(p, 1607, 1605)
    pl = bits(p, 1610, 1608)
    pr = bits(p, 1613, 1611)
    cin = bits(p, 1559, 1544)
    ih = bits(p, 1575, 1560)
    iw = bits(p, 1591, 1576)
    materialized = bits(p, 1621, 1614)
    materialized_live = bits(p, 1629, 1622)
    channels = bits(d, 87, 72)
    base = bits(d, 103, 88)
    th = bits(d, 183, 168)
    tw = bits(d, 199, 184)
    live = channels - base
    expected_live = 12 if live >= 12 else live
    expected_base = 0
    kind = bits(c, 1861, 1860)
    profile_bad = 0
    if kind == KIND_DENSE:
        expected_layout = 1 if bits(c, 1898, 1898) else 0
        expected_materialized = cin
        expected_live = cin
        profile_bad = (kh != 1 or kw != 1 or sh != 1 or sw != 1
                       or pt != 0 or pb != 0 or pl != 0 or pr != 0)
    elif kind == KIND_DW:
        expected_layout = 2
        expected_materialized = 12
        expected_base = base
        profile_bad = (kh != 3 or kw != 3
                       or sh != (2 if bits(c, 1894, 1894) else 1)
                       or sw != (2 if bits(c, 1895, 1895) else 1)
                       or cin != channels)
    elif kind == KIND_STEM:
        gray = bits(c, 1896, 1896)
        expected_layout = 4 if gray else 3
        expected_materialized = 1 if gray else 3
        expected_live = expected_materialized
        profile_bad = (kh != 3 or kw != 3 or sh != 2 or sw != 2
                       or th != 8 or tw != 16)
    else:
        expected_layout = 6 if bits(c, 1897, 1897) else 5
        expected_materialized = 128
        expected_live = 128
        profile_bad = (kh != 1 or kw != 5 or sh != 1 or sw != 1
                       or th != 1 or tw != (8 if bits(c, 1897, 1897) else 16))
    patch_h = (th - 1) * sh + kh
    patch_w = (tw - 1) * sw + kw
    words_row = ((patch_w + 15) >> 4) if layout == 1 else ((patch_w + 1) >> 1)
    plane = patch_h * words_row
    source_words = materialized * plane
    padded_h = ih + pt + pb
    padded_w = iw + pl + pr
    out_h = ((padded_h - kh) >> (1 if sh == 2 else 0)) + 1
    out_w = ((padded_w - kw) >> (1 if sw == 2 else 0)) + 1
    origin_y = (bits(d, 151, 136) * sh - pt) & 0xFFFF
    origin_x = (bits(d, 167, 152) * sw - pl) & 0xFFFF
    rows = channel_groups(channels) * bits(c, 1746, 1740)
    weight_words = 48 * rows
    dense_planes = (materialized + 7) >> 3
    if layout <= 1:
        maximum_word = dense_planes * plane - 1
    elif layout == 2:
        maximum_word = ((patch_h - 1) >> 1) * words_row + ((patch_w - 1) >> 1)
    elif layout in (3, 4):
        maximum_word = 288
    else:
        maximum_word = 16 * words_row - 1
    native_bad = (maximum_word >= (4096 if layout <= 1 else 1024))
    reference_bad = (bits(p, 687, 687) != 1 or available not in (0x57, 0x77)
                     or refs != canonical_reference(refs, available)
                     or bits(refs, 159, 96) != bits(p, 167, 104)
                     or (((available >> 5) & 1) and bits(refs, 447, 352) != bits(refs, 95, 0))
                     or bits(refs, 479, 448) != bits(p, 2511, 2480))
    shape_bad = (ih == 0 or iw == 0 or cin == 0 or cin > 128
                 or layout > 6 or layout != expected_layout
                 or materialized != expected_materialized
                 or materialized_live != expected_live
                 or bits(p, 1645, 1630) != expected_base
                 or patch_h == 0 or patch_h > 63
                 or patch_w == 0 or patch_w > 63
                 or patch_h != bits(p, 1686, 1681)
                 or patch_w != bits(p, 1692, 1687)
                 or words_row != bits(p, 1697, 1693)
                 or plane != bits(p, 1710, 1698)
                 or source_words == 0 or source_words > 131071
                 or source_words != bits(p, 1727, 1711)
                 or bits(p, 1744, 1728) != bits(p, 1727, 1711)
                 or padded_h < kh or padded_w < kw
                 or out_h != bits(d, 119, 104)
                 or out_w != bits(d, 135, 120)
                 or origin_y != bits(p, 1661, 1646)
                 or origin_x != bits(p, 1677, 1662)
                 or rows == 0 or rows > 512
                 or rows != bits(p, 2083, 2074)
                 or weight_words != bits(p, 2100, 2084)
                 or bits(p, 2117, 2101) != bits(p, 2100, 2084))
    return bool(bits(p, 7, 0) != 1 or bits(p, 1881, 1874) != 0xFF
                or bits(p, 2189, 2182) != 0xFF
                or bits(p, 2545, 2544) != 3 or bits(p, 2548, 2546) != 7
                or reference_bad or profile_bad or shape_bad or native_bad)


def release_mirror_ok(release, proof):
    return ((release & ((1 << 2549) - 1)) == proof
            and bits(release, 2586, 2581) == 0x3F)


def source_pool_match(status, cmd):
    pool = bits(cmd, 1763, 1763)
    gen = bits(status, 135, 72) if pool else bits(status, 71, 8)
    return bool(bits(status, pool, pool) and not bits(status, 2 + pool, 2 + pool)
                and bits(status, 4 + pool, 4 + pool)
                and bits(status, 6 + pool, 6 + pool)
                and gen == bits(cmd, 1827, 1764))


def weight_binding_match(wb, cmd):
    return bool(bits(wb, 2, 0) == 3 and bits(wb, 3, 3)
                and bits(wb, 35, 4) == bits(cmd, 1671, 1640)
                and bits(wb, 67, 36) == bits(cmd, 1703, 1672)
                and bits(wb, 68, 68)
                and bits(wb, 78, 69) == bits(cmd, 1713, 1704)
                and bits(wb, 142, 79) == bits(cmd, 1639, 1576))


def output_binding_match(ob, cmd):
    return bool(bits(ob, 1, 0) == 2 and bits(ob, 5, 2) == 2
                and bits(ob, 69, 6) == bits(cmd, 2156, 2093)
                and bits(ob, 133, 70) == bits(cmd, 63, 0)
                and bits(ob, 165, 134) == bits(cmd, 2188, 2157)
                and bits(ob, 197, 166) == bits(cmd, 2220, 2189)
                and bits(ob, 532, 198) == bits(cmd, 2555, 2221))


# ---------------------------------------------------------------------------
# Per-command patch (Spec R-EX-04, addendum 2.1): template -> record of (group, tile)
# ---------------------------------------------------------------------------

def patch_command(cmd, node_ctx, group, tile):
    """Patch the group-0 / first-tile template to the command of (group, tile):
    lane_mask, channel_base, weight_row_base = group*K, group parameters,
    tile_x/y, tile_h/w, pixels and, for the odd OCR tile, ocr_edge8.  The tag
    bases are node constants (base + inputs - 1 never overflows), so they stay."""
    ty, tx, th, tw, edge8 = tile
    kind = bits(cmd, 1861, 1860)
    kb = bits(cmd, 1746, 1740)
    d = bits(cmd, 2555, 2221)
    channels = bits(d, 87, 72)
    base = 12 * group
    d = setbits(d, 238, 227, prefix_mask(min(12, channels - base)))
    d = setbits(d, 224, 216, th * tw)
    d = setbits(d, 199, 184, tw)
    d = setbits(d, 183, 168, th)
    d = setbits(d, 167, 152, tx)
    d = setbits(d, 151, 136, ty)
    d = setbits(d, 103, 88, base)
    c = setbits(cmd, 2555, 2221, d)
    c = setbits(c, 1723, 1714, group * kb)
    if kind == KIND_OCR:
        c = setbits(c, 1897, 1897, 1 if edge8 else 0)
    bias, mult, shift, relu = node_ctx["numeric_fn"](group)[:4]
    for lane in range(12):
        c = setbits(c, 2556 + 32 * lane + 31, 2556 + 32 * lane, bias[lane])
        c = setbits(c, 2940 + 24 * lane + 23, 2940 + 24 * lane, mult[lane])
        c = setbits(c, 3228 + 6 * lane + 5, 3228 + 6 * lane, shift[lane])
        c = setbits(c, 3300 + lane, 3300 + lane, relu[lane])
    return c


def patch_proof(proof, cmd, node_ctx):
    """Patch the proof template to the (already patched) command: origin, layout
    (OCR edge tile), patch size, words_row, plane_words, source_words and, for DW,
    the channel base / live lanes of the group."""
    d = bits(cmd, 2555, 2221)
    th, tw = bits(d, 183, 168), bits(d, 199, 184)
    ty, tx = bits(d, 151, 136), bits(d, 167, 152)
    base, channels = bits(d, 103, 88), bits(d, 87, 72)
    kind = bits(cmd, 1861, 1860)
    kh, kw = bits(proof, 1594, 1592), bits(proof, 1597, 1595)
    sh, sw = bits(proof, 1599, 1598), bits(proof, 1601, 1600)
    pt, pl = bits(proof, 1604, 1602), bits(proof, 1610, 1608)
    if kind == KIND_DENSE:
        layout = 1 if bits(cmd, 1898, 1898) else 0
    elif kind == KIND_DW:
        layout = 2
    elif kind == KIND_STEM:
        layout = 4 if bits(cmd, 1896, 1896) else 3
    else:
        layout = 6 if bits(cmd, 1897, 1897) else 5
    patch_h = (th - 1) * sh + kh
    patch_w = (tw - 1) * sw + kw
    words_row = ((patch_w + 15) >> 4) if layout == 1 else ((patch_w + 1) >> 1)
    plane_words = patch_h * words_row
    source_words = bits(proof, 1621, 1614) * plane_words
    p = setbits(proof, 1661, 1646, (ty * sh - pt) & 0xFFFF)
    p = setbits(p, 1677, 1662, (tx * sw - pl) & 0xFFFF)
    p = setbits(p, 1680, 1678, layout)
    p = setbits(p, 1686, 1681, patch_h)
    p = setbits(p, 1692, 1687, patch_w)
    p = setbits(p, 1697, 1693, words_row)
    p = setbits(p, 1710, 1698, plane_words)
    p = setbits(p, 1727, 1711, source_words)
    p = setbits(p, 1744, 1728, source_words)
    if kind == KIND_DW:
        p = setbits(p, 1645, 1630, base)
        p = setbits(p, 1629, 1622, min(12, channels - base))
    return p


def command_sequence(groups, tiles, order=DEFAULT_ORDER):
    """(group, tile index) of every command of one node in the given issue order."""
    if order == ORDER_TILE:
        return [(g, ti) for ti in range(len(tiles)) for g in range(groups)]
    if order == ORDER_GROUP:
        return [(g, ti) for g in range(groups) for ti in range(len(tiles))]
    fail("unknown command order %r (use one of %s)" % (order, ", ".join(COMMAND_ORDERS)))


def iter_commands(nodes, order=DEFAULT_ORDER):
    """Every command of every conv-like node in engine issue order (node ascending; inside a node the tile
    raster outermost and the groups of a tile innermost, `tile_outer`, Spec R-EX-04 / R-EX-05; order="group_outer"
    gives the group-major sequence): yields (node, group, tile_index, tile, cmd, proof, release) with the record
    produced by patch_command()/patch_proof() from the stored template.  tile = (ty, tx, th, tw, edge8).
    3 939 commands in total."""
    for node in nodes:
        if not node["cmd_applicable"]:
            continue
        ctx = node["ctx"]
        d = ctx["desc"]
        tiles = tile_grid(ctx["kind"], d["H"], d["W"])
        for g, ti in command_sequence(d["G"], tiles, order):
            t = tiles[ti]
            cmd = patch_command(node["cmd"], ctx, g, t)
            proof = patch_proof(node["proof"], cmd, ctx)
            yield node, g, ti, t, cmd, proof, build_release(proof)


def write_command_vectors(nodes, out_dir, order=DEFAULT_ORDER):
    """cmds_*.hex for $readmemh: one line per command in the given issue order (default tile_outer, the order the
    engine issues them; each line is identified by cmds_index.hex, so a reader may also look commands up by key).
    cmds_index.hex is 128 bit: [7:0] node, [15:8] group, [31:16] tile index, [47:32] tile_y, [63:48] tile_x,
    [71:64] tile_h, [79:72] tile_w, [80] ocr_edge8."""
    os.makedirs(out_dir, exist_ok=True)
    idx, cmds, proofs, releases = [], [], [], []
    for node, g, ti, t, cmd, proof, release in iter_commands(nodes, order):
        ty, tx, th, tw, edge8 = t
        idx.append(node["node"] | (g << 8) | (ti << 16) | (ty << 32) | (tx << 48) |
                   (th << 64) | (tw << 72) | ((1 if edge8 else 0) << 80))
        cmds.append(cmd)
        proofs.append(proof)
        releases.append(release)
    write_hex(os.path.join(out_dir, "cmds_index.hex"), idx, 128)
    write_hex(os.path.join(out_dir, "cmds_cmd.hex"), cmds, 3312)
    write_hex(os.path.join(out_dir, "cmds_proof.hex"), proofs, 2549)
    write_hex(os.path.join(out_dir, "cmds_release.hex"), releases, 2587)
    return len(idx)


def sem_infos_of_nodes(nodes):
    """The independent per-node facts for compiled nodes (layer program node and root travel in ctx)."""
    root = nodes[0]["ctx"]["root"]
    return sem_infos(root, [(MODELS.index(nd["model"]), nd["model_index"], nd["ctx"]["lp"]) for nd in nodes])


def sem_fail(rep, what):
    if rep.fails:
        fail("%s: %d problem(s) in %d checks, first: %s" %
             (what, len(rep.fails), rep.n, "; ".join("[%s] %s" % f for f in rep.fails[:5])))


def sweep_commands(nodes, log, patch_cmd_fn=None, patch_proof_fn=None, order=DEFAULT_ORDER):
    """Every command of every conv-like node, in the given issue order: the patched template must equal the
    fully built record, pass the canonical intrinsic/binding/mirror checks AND equal the independently derived
    record of the semantic model (every field, every bit, the order and the tile raster).
    (The patch functions can be replaced to prove that the sweep catches a wrong patch rule.)"""
    patch_cmd_fn = patch_cmd_fn or patch_command
    patch_proof_fn = patch_proof_fn or patch_proof
    infos = sem_infos_of_nodes(nodes)
    srep = SemReport()
    templates = {}
    for node in nodes:
        ctx = node["ctx"]
        templates[node["node"]] = (node["cmd"], node["proof"])
        sem_check_template(srep, infos[node["node"]], node["cmd"], node["proof"], node["release"], node["desc"],
                           node["frame"], ctx["desc"], ctx["param"])
    sem_fail(srep, "independent check of the stored templates")
    stats = {"total": 0, "odd": 0}
    per_model = {}

    def stream():
        for node in nodes:
            if not node["cmd_applicable"]:
                continue
            ctx = node["ctx"]
            d = ctx["desc"]
            kind = ctx["kind"]
            tiles = tile_grid(kind, d["H"], d["W"])
            if len(tiles) != d["tiles"]:
                fail("node %d: tile grid has %d tiles, descriptor says %d" %
                     (node["node"], len(tiles), d["tiles"]))
            covered = set()
            for (ty, tx, th, tw, _) in tiles:
                for y in range(ty, ty + th):
                    for x in range(tx, tx + tw):
                        covered.add((y, x))
            if len(covered) != d["H"] * d["W"] or sum(t[2] * t[3] for t in tiles) != d["H"] * d["W"]:
                fail("node %d: tiles do not partition the %dx%d output plane" %
                     (node["node"], d["H"], d["W"]))
            if channel_groups(d["C"]) != d["G"]:
                fail("node %d: descriptor G=%d but C=%d needs %d groups" %
                     (node["node"], d["G"], d["C"], channel_groups(d["C"])))
            plan_edge8 = bool(ctx["cp"].get("flags", {}).get("ocr_edge8", False))
            if plan_edge8 != any(t[4] for t in tiles):
                fail("node %d: command_plan ocr_edge8=%s but the tile grid %s an odd 1x8 tile" %
                     (node["node"], plan_edge8, "has" if any(t[4] for t in tiles) else "has no"))
            full0, desc0, _ = build_command(ctx, False, 0, tiles[0])
            if full0 != node["cmd"] or bits(full0, 2555, 2221) != node["desc"]:
                fail("node %d: stored template is not group 0 / first tile" % node["node"])
            for g, ti in command_sequence(d["G"], tiles, order):
                t = tiles[ti]
                full, fdesc, _ = build_command(ctx, False, g, t)
                fproof = build_proof(full, fdesc, ctx, False)
                pc = patch_cmd_fn(node["cmd"], ctx, g, t)
                pp = patch_proof_fn(node["proof"], pc, ctx)
                rel = build_release(pp)
                where = "node %d group %d tile (y=%d,x=%d,%dx%d)" % (node["node"], g, t[0], t[1], t[2], t[3])
                if pc != full:
                    fail("%s: patched command differs from the full record" % where)
                if pp != fproof:
                    fail("%s: patched proof differs from the full proof" % where)
                if command_intrinsic_bad(pc):
                    fail("%s: command_intrinsic_bad" % where)
                if proof_binding_bad(pp, pc):
                    fail("%s: proof_binding_bad" % where)
                if proof_intrinsic_bad(pp, pc):
                    fail("%s: proof_intrinsic_bad" % where)
                if not release_mirror_ok(rel, pp):
                    fail("%s: release mirror" % where)
                if kind == KIND_OCR and bool(bits(pc, 1897, 1897)) != bool(t[4]):
                    fail("%s: ocr_edge8 does not follow the tile width" % where)
                stats["odd"] += 1 if t[4] else 0
                stats["total"] += 1
                per_model[node["model"]] = per_model.get(node["model"], 0) + 1
                yield node["node"], g, ti, t, pc, pp, rel

    sem_check_stream(srep, infos, templates, stream(), order)
    sem_fail(srep, "independent check of the %d commands" % stats["total"])
    log("P10-RECORD: CHECK command sweep: %d commands (%s), odd OCR 1x8 commands=%d, order %s; independent "
        "semantic model: %d checks" %
        (stats["total"], ", ".join("%s %d" % (m, per_model.get(m, 0)) for m in MODELS), stats["odd"], order, srep.n))
    return stats["total"], per_model, stats["odd"]


# ---------------------------------------------------------------------------
# Independent re-read of the written bundle (--check)
# ---------------------------------------------------------------------------

def check_bundle(data, program, progs, nodes, log):
    """Independent re-parse of the record bundle bytes; fail() on the first problem list."""
    errors = []

    def ck(cond, what):
        if not cond:
            errors.append(what)

    ck(len(data) >= HEADER_BYTES, "bundle shorter than the header")
    if errors:
        fail("; ".join(errors))
    magic, version, hdr = struct.unpack_from("<IHH", data, 0)
    total, count = struct.unpack_from("<II", data, 8)
    ck(magic == MAGIC and version == VERSION and hdr == HEADER_BYTES, "magic/version/header")
    ck(total == len(data) and count == NODE_COUNT, "total_bytes/node_count")
    ck(data[0x10:0x14] == bytes(4), "header bytes 0x10..0x13 not zero")
    graph = hashlib.sha256(b"".join(m["raw"] for m in progs)).digest()
    ck(data[0x14:0x34] == graph, "graph SHA-256 is not the SHA-256 of the four layer programs")
    ck(data[0x34:0x54] == sha256(program["sections"][3]), "params_g12 SHA-256 differs from the program bundle")
    ck(data[0x144 + 12:0x1F8] == bytes(0x1F8 - 0x144 - 12), "header padding not zero")
    ck(data[0x1FC:0x200] == bytes(4), "header tail not zero")
    hcrc = struct.unpack_from("<I", data, 0x1F8)[0]
    ck(hcrc == crc32(data[0:0x1F8]), "header CRC-32")
    strides = struct.unpack_from("<6H", data, 0x144)
    ck(tuple(strides) == STRIDES, "stride table %s" % (strides,))
    secs = []
    prev_end = HEADER_BYTES
    for i in range(6):
        off, n = struct.unpack_from("<II", data, 0x54 + 40 * i)
        sha = data[0x54 + 40 * i + 8:0x54 + 40 * i + 40]
        # sections follow each other, each at the next multiple of 64, zero padding in front (a corrupted offset
        # field is an error line, never an exception)
        ck(off == ((prev_end + 63) & ~63) and off + n <= len(data), "section %d bounds" % i)
        ck(n == SEC_BYTES[i], "section %d bytes %d != 84*stride" % (i, n))
        ck(off >= prev_end and data[prev_end:off] == bytes(max(0, off - prev_end)),
           "padding before section %d not zero" % i)
        blob = data[off:off + n]
        ck(sha256(blob) == sha, "section %d SHA-256" % i)
        secs.append(blob)
        prev_end = off + n
    ck(prev_end == len(data), "bytes after the last section")
    if errors:
        fail("record bundle check: " + "; ".join(errors[:10]))

    def rec(sec, stride, n, width_bits):
        raw = secs[sec][n * stride:(n + 1) * stride]
        v = int.from_bytes(raw, "little")
        ck(v >> width_bits == 0, "node %d section %d bits above %d are not zero" % (n, sec, width_bits))
        return v

    decoded = 0
    srep = SemReport()
    infos = sem_infos(progs[0]["root"], sem_items_of(progs))
    for node in nodes:
        n = node["node"]
        cmd = rec(SEC_CMD, CMD_BYTES, n, 3312)
        proof = rec(SEC_PROOF, PROOF_BYTES, n, 2549)
        release = rec(SEC_RELEASE, RELEASE_BYTES, n, 2587)
        desc = rec(SEC_DESC, DESC_BYTES, n, 335)
        frame = rec(SEC_FRAME, FRAME_BYTES, n, 840)
        meta_raw = secs[SEC_META][n * META_BYTES:(n + 1) * META_BYTES]
        meta = int.from_bytes(meta_raw, "little")
        ck((cmd, proof, release, desc, frame) ==
           (node["cmd"], node["proof"], node["release"], node["desc"], node["frame"]),
           "node %d: records read back differ from the compiled ones" % n)
        payload = (secs[SEC_CMD][n * CMD_BYTES:(n + 1) * CMD_BYTES] +
                   secs[SEC_PROOF][n * PROOF_BYTES:(n + 1) * PROOF_BYTES] +
                   secs[SEC_RELEASE][n * RELEASE_BYTES:(n + 1) * RELEASE_BYTES] +
                   secs[SEC_DESC][n * DESC_BYTES:(n + 1) * DESC_BYTES] +
                   secs[SEC_FRAME][n * FRAME_BYTES:(n + 1) * FRAME_BYTES])
        ck(len(payload) == 1280, "node %d payload length" % n)
        ck(bits(meta, 31, 0) == META_MAGIC and bits(meta, 39, 32) == n, "node %d META magic/node" % n)
        ck(bits(meta, 47, 40) == MODELS.index(node["model"]), "node %d META model" % n)
        ck(bits(meta, 55, 48) == node["layer_id"], "node %d META layer_id" % n)
        ck((bits(meta, 63, 56), bits(meta, 71, 64)) == (node["op"], node["profile"]), "node %d META op/profile" % n)
        flags = bits(meta, 79, 72)
        ck(flags == (node["cmd_applicable"] | (node["proof_applicable"] << 1) |
                     (node["frame_applicable"] << 2) | (node["desc_applicable"] << 3)),
           "node %d META flags" % n)
        ck(bits(meta, 95, 80) == 0 and bits(meta, 255, 192) == 0, "node %d META reserved" % n)
        ck(bits(meta, 127, 96) == seed32(node["seed"], 0), "node %d META node_seed" % n)
        ck(bits(meta, 159, 128) == crc32(payload), "node %d META payload CRC-32" % n)
        ck(bits(meta, 191, 160) == 5, "node %d META section_count" % n)
        # canonical intrinsic checks on the bytes that were read back
        ck(not command_intrinsic_bad(cmd), "node %d: command_intrinsic_bad" % n)
        ck(not proof_binding_bad(proof, cmd), "node %d: proof_binding_bad" % n)
        ck(not proof_intrinsic_bad(proof, cmd), "node %d: proof_intrinsic_bad" % n)
        ck(release_mirror_ok(release, proof), "node %d: release mirror" % n)
        ck(null_template_frame_ok(frame), "node %d: frame schema" % n)
        ck(desc == bits(cmd, 2555, 2221) if node["cmd_applicable"] else True,
           "node %d: DESC section is not the command descriptor" % n)
        # program bundle cross-check: one descriptor decides op/shape/plan
        pd = decode_desc128(program["sections"][0][n * 16:(n + 1) * 16])
        pr = decode_param_row(program["sections"][1][n * 16:(n + 1) * 16], pd["op"])
        ck((pd["op"], pd["profile"], pd["layer_id"]) == (node["op"], node["profile"], node["layer_id"]),
           "node %d: op/profile/layer differ from the program descriptor" % n)
        ck((bits(desc, 87, 72), bits(desc, 119, 104), bits(desc, 135, 120)) == (pd["C"], pd["H"], pd["W"]),
           "node %d: DESC shape differs from the program descriptor" % n)
        if node["cmd_applicable"]:
            ck(bits(cmd, 1746, 1740) == pd["K"], "node %d: command k_blocks %d != descriptor K %d" %
               (n, bits(cmd, 1746, 1740), pd["K"]))
            ck(bits(cmd, 1713, 1704) == pd["G"] * pd["K"] == pr["weight_rows"],
               "node %d: command weight_rows %d != G*K = %d" % (n, bits(cmd, 1713, 1704), pd["G"] * pd["K"]))
        # independent semantic model: every non-identity field of the records as read from the bytes
        sem_check_template(srep, infos[n], cmd, proof, release, desc, frame, pd, pr)
        decoded += 1
    if errors:
        fail("record bundle check: %d problems, first: %s" % (len(errors), "; ".join(errors[:5])))
    sem_fail(srep, "independent semantic check of the stored records")
    log("P10-RECORD: CHECK re-read: header CRC-32, 6 sections (SHA-256, strides, padding), "
        "%d META (payload CRC-32, flags, seed), records equal to the compiled ones, "
        "intrinsic/binding/mirror PASS, independent semantic model %d checks" % (decoded, srep.n))
    # template of the odd OCR node is tile 0 (1x16), the last tile is the 1x8 edge tile
    for node in nodes:
        if node["cmd_applicable"] and node["kind"] == "OCR":
            cmd = node["cmd"]
            d = bits(cmd, 2555, 2221)
            tiles = tile_grid(KIND_OCR, node["ctx"]["desc"]["H"], node["ctx"]["desc"]["W"])
            ck(bits(d, 199, 184) == 16 and bits(cmd, 1897, 1897) == 0,
               "node %d: OCR template must be the 1x16 first tile with ocr_edge8=0" % node["node"])
            ck(tiles[-1][3] == 8 and tiles[-1][4], "node %d: last OCR tile must be the 1x8 edge tile" % node["node"])
            log("P10-RECORD: CHECK OCR node %d tiles %s (template = first tile, ocr_edge8=0; "
                "last tile 1x8 sets ocr_edge8)" % (node["node"], [(t[1], t[3]) for t in tiles]))
    if errors:
        fail("record bundle check: " + "; ".join(errors[:5]))


def check_negative_controls(blob, program, progs, nodes, log):
    """--check must be able to fail: every deliberate fault below has to be rejected."""
    def rejected(fn):
        try:
            fn()
        except SystemExit:
            return True
        return False

    def fix_sections(buf):
        """Recompute section SHA-256 and header CRC-32 so that only the semantic
        checks can notice the edit."""
        for i in range(6):
            off, n = struct.unpack_from("<II", buf, 0x54 + 40 * i)
            buf[0x54 + 40 * i + 8:0x54 + 40 * i + 40] = sha256(bytes(buf[off:off + n]))
        struct.pack_into("<I", buf, 0x1F8, crc32(bytes(buf[0:0x1F8])))

    def sec_off(buf, i):
        return struct.unpack_from("<I", buf, 0x54 + 40 * i)[0]

    cases = []

    def case(text, mutate):
        buf = bytearray(blob)
        mutate(buf)
        cases.append((text, rejected(lambda: check_bundle(bytes(buf), program, progs, nodes,
                                                          lambda *_: None))))

    case("one bit of a command record flipped, hashes left alone",
         lambda b: b.__setitem__(sec_off(b, SEC_CMD) + 3 * CMD_BYTES + 5,
                                 b[sec_off(b, SEC_CMD) + 3 * CMD_BYTES + 5] ^ 1))

    def flip_fixed(b):
        o = sec_off(b, SEC_PROOF) + 40 * PROOF_BYTES + 100
        b[o] ^= 0x10
        fix_sections(b)
    case("one bit of a proof record flipped, section SHA and header CRC repaired", flip_fixed)

    def meta_node(b):
        o = sec_off(b, SEC_META) + 10 * META_BYTES + 4
        b[o] = 11
        fix_sections(b)
    case("META node field of node 10 changed, hashes repaired", meta_node)

    def ocr_template(b):
        # make the OCR template the edge tile again (the old bug): ocr_edge8 = 1
        o = sec_off(b, SEC_CMD) + 82 * CMD_BYTES + 1897 // 8
        b[o] |= 1 << (1897 % 8)
        fix_sections(b)
    case("ocr_edge8 set in the node 82 template (it describes tile 0), hashes repaired", ocr_template)

    def stride(b):
        struct.pack_into("<H", b, 0x144, 417)
        fix_sections(b)
    case("command stride changed to 417", stride)

    def bad_offset(b):
        struct.pack_into("<I", b, 0x54 + 40 * 3, 0x10)      # below the end of section 2: an error line, not an exception
    case("section 3 offset field corrupted to 0x10 (crash-proof check)", bad_offset)

    def header_rsv(b):
        b[0x10] = 1
        fix_sections(b)
    case("reserved header byte 0x10 set, header CRC repaired", header_rsv)

    def tail(b):
        b.extend(bytes(64))
        struct.pack_into("<I", b, 8, len(b))
        fix_sections(b)
    case("64 zero bytes behind the last section, total_bytes and header CRC patched", tail)

    def other_pool(b):                                      # command source_pool no longer the descriptor src_arena
        o = sec_off(b, SEC_CMD) + 3 * CMD_BYTES + 1763 // 8
        b[o] ^= 1 << (1763 % 8)
        fix_sections(b)
    case("node 3 command source_pool != program descriptor src_arena, hashes repaired", other_pool)

    def no_edge8(cmd, ctx, g, t):
        c = patch_command(cmd, ctx, g, t)
        return setbits(c, 1897, 1897, 0) if ctx["kind"] == KIND_OCR else c

    def broken_tile(cmd, ctx, g, t):
        return patch_command(cmd, ctx, g, (t[0], t[1], t[2], t[3] if t[3] == 16 else 16, t[4]))
    cases.append(("a patch rule that forgets ocr_edge8 on the odd 1x8 tile",
                  rejected(lambda: sweep_commands(nodes, lambda *_: None, patch_cmd_fn=no_edge8))))
    cases.append(("a patch rule that widens the odd 1x8 tile to 1x16",
                  rejected(lambda: sweep_commands(nodes, lambda *_: None, patch_cmd_fn=broken_tile))))

    def stale_group(cmd, ctx, g, t):
        c = patch_command(cmd, ctx, g, t)
        return setbits(c, 1723, 1714, 0)             # weight_row_base not advanced per group
    cases.append(("a patch rule that never advances weight_row_base with the group",
                  rejected(lambda: sweep_commands(nodes, lambda *_: None, patch_cmd_fn=stale_group))))

    def stale_origin(proof, cmd, ctx):
        p = patch_proof(proof, cmd, ctx)
        return setbits(p, 1677, 1662, 0)             # origin_x left at the first tile
    cases.append(("a proof patch that keeps the origin of the first tile",
                  rejected(lambda: sweep_commands(nodes, lambda *_: None, patch_proof_fn=stale_origin))))

    bad = [t for t, ok in cases if not ok]
    if bad:
        fail("--check negative controls not detected: " + "; ".join(bad))
    log("P10-RECORD: CHECK negative controls: %d deliberate faults rejected (bit flips, repaired-hash "
        "edits, old OCR template, wrong patch rules)" % len(cases))


# ---------------------------------------------------------------------------
# Independent semantic model of the records (finding G-02, CR-P0-05 (c))
# ---------------------------------------------------------------------------
# The canonical admission mirrors above (command_intrinsic_bad, proof_binding_bad, ...) only say that a record
# would be ADMITTED; the RTL does not constrain bias/M/SH of a group, the relu flags, the weight CRCs, the tag
# bases, the tile order or the output format.  A builder that is wrong in those fields and consistent with
# itself passes the mirrors, and sweep_commands() compares the patch rule with build_command(), which share
# make_numeric_fn(), crc32_asset() and tile_grid().  So this section states what every record MUST contain,
# derived only from the layer programs, the shipped assets and the Spec / Addendum rules:
#
#   * its own field tables (Addendum 2, 3, 4), typed once here;
#   * its own tile enumeration, group parameters (read straight from weights/*.bin), CRC-32 (zlib), tag-base
#     formulas, kind/profile arithmetic;
#   * for every stored template: every field except the runtime identity tuple;
#   * for every one of the 3 939 commands: the node template with EXACTLY the fields of the patch rule
#     (R-EX-04 / Addendum 2.1) replaced by independently derived values - so no other bit may differ - plus the
#     binding equalities command <-> proof <-> release and the issue order.
#
# Nothing in this section calls build_command(), build_proof(), patch_command(), patch_proof(), tile_grid(),
# make_numeric_fn(), crc32_asset(), identity(), load_params_group() or crc32() of this file.

M32 = 0xFFFFFFFF

SEM_CMD = {
    "relu": (3311, 3300), "shift": (3299, 3228), "mult": (3227, 2940), "bias": (2939, 2556),
    "desc": (2555, 2221), "output_corr": (2220, 2189), "output_claim": (2188, 2157),
    "output_lease": (2156, 2093), "output_fmt": (2092, 2091), "dest_tag": (2090, 2059),
    "ctx_tag": (2058, 2027), "dense_src_tag": (2026, 1995), "weight_tag": (1994, 1963),
    "rq_tag": (1962, 1931), "mac_tag": (1930, 1899), "dense_s1": (1898, 1898),
    "ocr_edge8": (1897, 1897), "stem_gray": (1896, 1896), "dw_sw2": (1895, 1895), "dw_sh2": (1894, 1894),
    "src_tag": (1893, 1862), "kind": (1861, 1860), "src_corr": (1859, 1828), "src_gen": (1827, 1764),
    "src_pool": (1763, 1763), "tail": (1762, 1747), "kb": (1746, 1740), "cin": (1739, 1724),
    "row_base": (1723, 1714), "rows": (1713, 1704), "wcorr_b": (1703, 1672), "wcorr_a": (1671, 1640),
    "wlease": (1639, 1576), "src_lease": (1575, 1512), "rel_tag": (1511, 1480), "num_tag": (1479, 1448),
    "num_lease": (1447, 1384), "dig_c": (1383, 1128), "dig_b": (1127, 872), "dig_a": (871, 616),
    "ref_valid": (615, 615), "ref_avail": (614, 608), "ref": (607, 96), "plan_base": (95, 64),
    "job": (63, 0),
}
SEM_DSC = {
    "drain": (334, 303), "dest": (302, 271), "ctx": (270, 239), "mask": (238, 227), "fmt": (226, 225),
    "pixels": (224, 216), "plane": (215, 200), "tw": (199, 184), "th": (183, 168), "tx": (167, 152),
    "ty": (151, 136), "W": (135, 120), "H": (119, 104), "base": (103, 88), "C": (87, 72), "low": (71, 0),
}
SEM_PRF = {
    "flags": (2548, 2546), "flags2": (2545, 2544), "rsv_a": (2543, 2512), "out_corr": (2511, 2480),
    "out_claim": (2479, 2448), "out_lease": (2447, 2384), "out_fmt": (2383, 2382), "dest": (2381, 2350),
    "ctx": (2349, 2318), "rel_tag": (2317, 2286), "num_tag": (2285, 2254), "num_lease": (2253, 2190),
    "mark1": (2189, 2182), "rsv_b": (2181, 2118), "wwords_dup": (2117, 2101), "wwords": (2100, 2084),
    "rows": (2083, 2074), "wcorr_b": (2073, 2042), "wcorr_a": (2041, 2010), "wlease": (2009, 1946),
    "src_lease": (1945, 1882), "mark2": (1881, 1874), "rsv_c": (1873, 1842), "src_corr": (1841, 1810),
    "src_gen": (1809, 1746), "src_pool": (1745, 1745), "swords_dup": (1744, 1728), "swords": (1727, 1711),
    "plane_words": (1710, 1698), "words_row": (1697, 1693), "patch_w": (1692, 1687), "patch_h": (1686, 1681),
    "layout": (1680, 1678), "origin_x": (1677, 1662), "origin_y": (1661, 1646), "cbase": (1645, 1630),
    "mlive": (1629, 1622), "mat": (1621, 1614), "pad_r": (1613, 1611), "pad_l": (1610, 1608),
    "pad_b": (1607, 1605), "pad_t": (1604, 1602), "sw": (1601, 1600), "sh": (1599, 1598), "kw": (1597, 1595),
    "kh": (1594, 1592), "iw": (1591, 1576), "ih": (1575, 1560), "cin": (1559, 1544), "rsv_d": (1543, 1528),
    "d_b3_4": (1527, 1512), "d_b5_8": (1511, 1480), "d_b1_2": (1479, 1464), "d_b0": (1463, 1456),
    "dig_c": (1455, 1200), "dig_b": (1199, 944), "dig_a": (943, 688), "ref_valid": (687, 687),
    "ref_avail": (686, 680), "ref": (679, 168), "job": (167, 104), "plan_base": (103, 72), "rsv_e": (71, 8),
    "version": (7, 0),
}
# proof field <- command field (Addendum 4, column "Source": "equal")
SEM_BIND = (
    ("out_corr", "output_corr"), ("out_claim", "output_claim"), ("out_lease", "output_lease"),
    ("out_fmt", "output_fmt"), ("dest", "dest_tag"), ("ctx", "ctx_tag"), ("rel_tag", "rel_tag"),
    ("num_tag", "num_tag"), ("num_lease", "num_lease"), ("rows", "rows"), ("wcorr_b", "wcorr_b"),
    ("wcorr_a", "wcorr_a"), ("wlease", "wlease"), ("src_lease", "src_lease"), ("src_corr", "src_corr"),
    ("src_gen", "src_gen"), ("src_pool", "src_pool"), ("cin", "cin"), ("dig_c", "dig_c"),
    ("dig_b", "dig_b"), ("dig_a", "dig_a"), ("ref_valid", "ref_valid"), ("ref_avail", "ref_avail"),
    ("ref", "ref"), ("job", "job"), ("plan_base", "plan_base"),
)
# fields that the per-command patch (Spec R-EX-04, Addendum 2.1) replaces in the descriptor
SEM_PATCH_DSC = ("mask", "pixels", "tw", "th", "tx", "ty", "base")
CONV_KINDS = ("DENSE", "DENSE_S1", "DW", "STEM", "OCR")


class SemReport(object):
    def __init__(self):
        self.n = 0
        self.fails = []

    def ck(self, cond, cid, msg=""):
        self.n += 1
        if not cond:
            self.fails.append((cid, msg))
        return bool(cond)

    def ids(self):
        return set(c for c, _ in self.fails)


def _sf(v, table, name):
    hi, lo = table[name]
    return (v >> lo) & ((1 << (hi - lo + 1)) - 1)


def _sset(v, table, name, x):
    hi, lo = table[name]
    mask = ((1 << (hi - lo + 1)) - 1) << lo
    return (v & ~mask) | ((x << lo) & mask)


def _sdiff(a, b, table):
    """Names of the fields in which two records differ, plus 'unmapped' for bits outside every field."""
    out = []
    covered = 0
    for name, (hi, lo) in table.items():
        mask = ((1 << (hi - lo + 1)) - 1) << lo
        covered |= mask
        if (a ^ b) & mask:
            out.append(name)
    if (a ^ b) & ~covered:
        out.append("unmapped")
    return sorted(out)


def _spack(vals, width):
    v = 0
    for i, x in enumerate(vals):
        v |= (x & ((1 << width) - 1)) << (width * i)
    return v


def _slow_mask(live):
    return (1 << max(0, min(12, live))) - 1


def sem_tiles(kn, H, W):
    """Tile raster of one node (R-EX-04): 8x16 over the output plane, last tiles clipped; OCR 1x16 with an odd
    1x8 tile.  (ty, tx, th, tw, ocr_edge8)"""
    th_max = 1 if kn == "OCR" else 8
    out = []
    for ty in range(0, H, th_max):
        for tx in range(0, W, 16):
            out.append((ty, tx, min(th_max, H - ty), min(16, W - tx), kn == "OCR" and W - tx == 8))
    return out


def sem_assets(root):
    """The shipped weight assets, read straight from weights/ (never through the builders' cache)."""
    out = {}
    for m in MODELS:
        for kind in ("rows192", "params_g12"):
            with open(os.path.join(root, "weights", "%s.%s.bin" % (m, kind)), "rb") as f:
                out[(m, kind)] = f.read()
    return out


def sem_items_of(progs):
    """(model index, local index, layer program node) of every node, in firmware order."""
    return [(mi, i, n) for mi, mp in enumerate(progs) for i, n in enumerate(mp["nodes"])]


def sem_infos(root, items):
    """Per node (84) the facts every record has to reproduce, from the layer programs and the assets."""
    assets = sem_assets(root)
    infos = []
    for gid, (mi, i, n) in enumerate(items):
        model = MODELS[mi]
        fe = n.get("executes_on", {}).get("full_engine", {})
        kn = fe.get("kind")
        cp = fe.get("command_plan")
        C, H, W = [int(v) for v in n["out_shape_chw"]]
        inf = {"gid": gid, "mi": mi, "i": i, "model": model, "name": n.get("name"), "kn": kn,
               "conv": kn in CONV_KINDS and cp is not None, "C": C, "H": H, "W": W, "G": (C + 11) // 12,
               "cls": n.get("class")}
        if inf["conv"]:
            geo = n["geometry"]
            cin_p, ih, iw = [int(v) for v in n["in_shape_chw"]]
            kh, kw = geo["kernel_hw"]
            sh, sw = geo["stride_hw"]
            pt, pb, pl, pr = geo["padding_tblr"]
            fl = cp["flags"]
            inf.update(kh=kh, kw=kw, sh=sh, sw=sw, pt=pt, pb=pb, pl=pl, pr=pr, ih=ih, iw=iw, cin_p=cin_p,
                       flags=fl, relu=1 if n.get("activation") == "relu" else 0,
                       fmt=1 if int(n.get("output_bits", 8)) == 32 else 0, cp=cp)
            if kn in ("DENSE", "DENSE_S1"):
                inf.update(kind=0, cin=cin_p, kb=(cin_p + 15) // 16, layout0=1 if fl.get("dense_packed_s1") else 0,
                           mat=cin_p, tail=0xFFFF if cin_p % 16 == 0 else (1 << (cin_p % 16)) - 1)
            elif kn == "DW":
                inf.update(kind=1, cin=C, kb=1, layout0=2, mat=12, tail=0x01FF)
            elif kn == "STEM":
                gray = bool(fl.get("stem_gray"))
                inf.update(kind=2, cin=1 if gray else 3, kb=1 if gray else 2, layout0=4 if gray else 3,
                           mat=1 if gray else 3, tail=0x01FF if gray else 0x07FF)
            else:
                inf.update(kind=3, cin=128, kb=40, layout0=5, mat=128, tail=0xFFFF)
            rw, pg = n["packing"]["rows192"], n["packing"]["params_g12"]
            inf["file_ok"] = (rw.get("file") == "weights/%s.rows192.bin" % model and
                              pg.get("file") == "weights/%s.params_g12.bin" % model)
            rows = assets[(model, "rows192")][int(rw["offset_bytes"]):int(rw["offset_bytes"]) + int(rw["nbytes"])]
            inf["pbytes"] = assets[(model, "params_g12")][int(pg["offset_bytes"]):
                                                          int(pg["offset_bytes"]) + 144 * inf["G"]]
            if len(inf["pbytes"]) != 144 * inf["G"] or len(rows) != int(rw["nbytes"]):
                fail("node %d (%s): the packing slices of the layer program do not fit weights/%s.*.bin" %
                     (gid, inf["name"], model))
            inf["wcorr_a"] = zlib.crc32(rows) & M32
            inf["wcorr_b"] = zlib.crc32(inf["pbytes"][:144]) & M32
            inf["rows_len"] = len(rows)
            inf["tiles"] = sem_tiles(kn, H, W)
        infos.append(inf)
    return infos


def sem_numeric(inf, g):
    """bias / M / SH / relu of the 12 lanes of group g (R-EX-03), straight from the params_g12 slice."""
    words = struct.unpack_from("<36I", inf["pbytes"], 144 * g)
    live = max(0, min(12, inf["C"] - 12 * g))
    bias, mult, shift, relu = [], [], [], []
    for lane in range(12):
        act = lane < live
        bias.append(words[lane] if act else 0)
        mult.append((words[12 + lane] & 0xFFFFFF) if (act and inf["fmt"] == 0) else 0)
        shift.append((words[24 + lane] & 0x3F) if (act and inf["fmt"] == 0) else 0)
        relu.append(inf["relu"] if (act and inf["fmt"] == 0) else 0)
    return _spack(bias, 32), _spack(mult, 24), _spack(shift, 6), _spack(relu, 1)


def sem_template_cmd_fields(inf):
    """Non-identity command fields of the stored template (group 0, first tile), Addendum 2 / 2.1 / 3."""
    gid, k = inf["gid"], inf["kind"]
    ty, tx, th, tw, e8 = inf["tiles"][0]
    b, m, s, r = sem_numeric(inf, 0)
    e = {"relu": r, "shift": s, "mult": m, "bias": b, "output_fmt": inf["fmt"],
         "mac_tag": (0x11000000 + 0x10000 * gid) & M32, "rq_tag": (0x12000000 + 0x10000 * gid) & M32,
         "weight_tag": (0x13000000 + 0x10000 * gid) & M32,
         "dense_src_tag": (0x14000000 + 0x10000 * gid) & M32 if k == 0 else 0,
         "src_tag": (0x15000000 + 0x10000 * gid) & M32 if k != 0 else 0,
         "dense_s1": 1 if (k == 0 and inf["flags"].get("dense_packed_s1")) else 0,
         "ocr_edge8": 1 if (k == 3 and e8) else 0,       # the template is the first tile (1x16 for node 82)
         "stem_gray": 1 if (k == 2 and inf["flags"].get("stem_gray")) else 0,
         "dw_sw2": 1 if (k == 1 and inf["flags"].get("dw_sw2")) else 0,
         "dw_sh2": 1 if (k == 1 and inf["flags"].get("dw_sh2")) else 0,
         "kind": k, "tail": inf["tail"], "kb": inf["kb"], "cin": inf["cin"], "row_base": 0,
         "rows": inf["G"] * inf["kb"], "wcorr_b": inf["wcorr_b"], "wcorr_a": inf["wcorr_a"],
         "src_pool": gid & 1, "ref_valid": 1, "ref_avail": 0x77, "plan_base": (0x20000000 + 0x1000 * gid) & M32}
    d = {"drain": (0x1A000000 + 0x10000 * gid) & M32, "mask": _slow_mask(min(12, inf["C"])), "fmt": inf["fmt"],
         "pixels": th * tw, "plane": inf["H"] * inf["W"], "tw": tw, "th": th, "tx": tx, "ty": ty, "W": inf["W"],
         "H": inf["H"], "base": 0, "C": inf["C"], "low": 0}
    return e, d


def _sem_ref_ok(ref, job, out_corr):
    """Reference bundle of the command (Addendum 2.2, available 0x77)."""
    return (((ref >> 224) & ((1 << 128) - 1)) == 0 and ((ref >> 480) & M32) == 0
            and ((ref >> 96) & ((1 << 64) - 1)) == job
            and ((ref >> 352) & ((1 << 96) - 1)) == (ref & ((1 << 96) - 1))
            and ((ref >> 448) & M32) == out_corr)


def _sem_cmp(rep, rec, table, want, cid, where):
    """Every named field of `rec` equals the independently derived value."""
    for name, value in want.items():
        got = _sf(rec, table, name)
        rep.ck(got == value, cid, "%s: %s = 0x%x, expected 0x%x" % (where, name, got, value))


def sem_proof_static_fields(inf):
    """Non-identity proof fields that do not depend on group and tile (Addendum 4)."""
    rows = inf["G"] * inf["kb"]
    return {"flags": 7, "flags2": 3, "rsv_a": 0, "mark1": 0xFF, "rsv_b": 0, "wwords": 48 * rows,
            "wwords_dup": 48 * rows, "rows": rows, "mark2": 0xFF, "rsv_c": 0, "mat": inf["mat"],
            "pad_r": inf["pr"], "pad_l": inf["pl"], "pad_b": inf["pb"], "pad_t": inf["pt"], "sw": inf["sw"],
            "sh": inf["sh"], "kw": inf["kw"], "kh": inf["kh"], "iw": inf["iw"], "ih": inf["ih"],
            "cin": inf["cin"], "rsv_d": 0, "d_b3_4": 0, "d_b5_8": 0, "d_b1_2": 0, "d_b0": 0, "rsv_e": 0,
            "version": 1}


def sem_proof_patch_fields(inf, g, tile):
    """The proof fields of the patch rule for (group g, tile): origin, layout, patch size, words, DW base."""
    ty, tx, th, tw, e8 = tile
    k = inf["kind"]
    layout = (6 if e8 else 5) if k == 3 else inf["layout0"]
    patch_h = (th - 1) * inf["sh"] + inf["kh"]
    patch_w = (tw - 1) * inf["sw"] + inf["kw"]
    words_row = ((patch_w + 15) >> 4) if layout == 1 else ((patch_w + 1) >> 1)
    plane_words = patch_h * words_row
    live = min(12, inf["C"] - 12 * g)
    return {"origin_y": (ty * inf["sh"] - inf["pt"]) & 0xFFFF, "origin_x": (tx * inf["sw"] - inf["pl"]) & 0xFFFF,
            "layout": layout, "patch_h": patch_h, "patch_w": patch_w, "words_row": words_row,
            "plane_words": plane_words, "swords": inf["mat"] * plane_words, "swords_dup": inf["mat"] * plane_words,
            "cbase": 12 * g if k == 1 else 0, "mlive": live if k == 1 else inf["mat"]}


def sem_check_bindings(rep, cmd, proof, rel, where):
    for pn, cn in SEM_BIND:
        rep.ck(_sf(proof, SEM_PRF, pn) == _sf(cmd, SEM_CMD, cn), "bind.%s" % pn,
               "%s: proof %s != command %s" % (where, pn, cn))
    d = _sf(cmd, SEM_CMD, "desc")
    rep.ck(_sf(proof, SEM_PRF, "d_b0") == (d & 0xFF) and _sf(proof, SEM_PRF, "d_b1_2") == (d >> 8) & 0xFFFF
           and _sf(proof, SEM_PRF, "d_b3_4") == (d >> 24) & 0xFFFF and _sf(proof, SEM_PRF, "d_b5_8") == (d >> 40) & M32,
           "bind.descriptor_bytes", "%s: proof descriptor bytes != descriptor[71:0]" % where)
    rep.ck(_sf(proof, SEM_PRF, "dest") == _sf(d, SEM_DSC, "dest") and _sf(proof, SEM_PRF, "ctx") == _sf(d, SEM_DSC, "ctx"),
           "bind.desc_tags", "%s: destination/context tag differ between proof and descriptor" % where)
    rep.ck(_sf(cmd, SEM_CMD, "dest_tag") == _sf(d, SEM_DSC, "dest") and _sf(cmd, SEM_CMD, "ctx_tag") == _sf(d, SEM_DSC, "ctx"),
           "bind.desc_tags", "%s: destination/context tag differ between command and descriptor" % where)
    rep.ck(_sem_ref_ok(_sf(cmd, SEM_CMD, "ref"), _sf(cmd, SEM_CMD, "job"), _sf(cmd, SEM_CMD, "output_corr")),
           "bind.reference", "%s: reference bundle structure (Addendum 2.2)" % where)
    rep.ck(rel == (proof | (0x3F << 2581)) and rel >> 2587 == 0, "bind.release", "%s: release is not proof | 0x3F<<2581" % where)


def sem_check_template(rep, inf, cmd, proof, rel, dsc, frame, pd, pr):
    """The stored record set of one node.  `pd` / `pr` = decoded program descriptor / parameter row."""
    gid = inf["gid"]
    where = "node %d (%s)" % (gid, inf["name"])
    meta_ok = rep.ck(cmd >> 3312 == 0 and proof >> 2549 == 0 and rel >> 2587 == 0 and dsc >> 335 == 0 and frame >> 840 == 0,
                     "tpl.width", "%s: bits above the record width" % where)
    d = _sf(cmd, SEM_CMD, "desc")
    if inf["conv"]:
        rep.ck(inf["file_ok"], "tpl.source_file", "%s: the layer program points at another asset file" % where)
        cp = inf["cp"]
        rep.ck((int(cp["K"]), int(cp["G"]), int(cp["tiles"]), int(cp["format"])) ==
               (inf["kb"], inf["G"], len(inf["tiles"]), inf["fmt"]), "tpl.plan",
               "%s: command plan K/G/tiles/format %s disagrees with the geometry (%s)" %
               (where, (cp["K"], cp["G"], cp["tiles"], cp["format"]), (inf["kb"], inf["G"], len(inf["tiles"]), inf["fmt"])))
        rep.ck(int(cp["weight_rows"]) * 192 == inf["rows_len"] and int(cp["weight_rows"]) == inf["G"] * inf["kb"],
               "tpl.plan", "%s: weight_rows of the plan / packing" % where)
        e, dw = sem_template_cmd_fields(inf)
        _sem_cmp(rep, cmd, SEM_CMD, e, "tpl.cmd", where)
        _sem_cmp(rep, d, SEM_DSC, dw, "tpl.desc", where)
        _sem_cmp(rep, proof, SEM_PRF, sem_proof_static_fields(inf), "tpl.proof", where)
        _sem_cmp(rep, proof, SEM_PRF, sem_proof_patch_fields(inf, 0, inf["tiles"][0]), "tpl.proof", where)
        rep.ck(dsc == d, "tpl.dsc_section", "%s: DESC section is not the command descriptor" % where)
        # the program bundle describes the same node
        op_prof = _SEM_OP.get(inf["cls"], (-1, -1))
        rep.ck((pd["op"], pd["profile"], pd["layer_id"]) == (op_prof[0], op_prof[1], inf["i"]),
               "tie.program", "%s: op/profile/layer of the program descriptor (class %s)" % (where, inf["cls"]))
        rep.ck((pd["C"], pd["H"], pd["W"], pd["K"], pd["G"], pd["tiles"]) ==
               (inf["C"], inf["H"], inf["W"], inf["kb"], inf["G"], len(inf["tiles"])), "tie.program",
               "%s: shape / K / G / tiles of the program descriptor" % where)
        rep.ck(pr["weight_rows"] == inf["G"] * inf["kb"], "tie.program", "%s: weight_rows of the parameter row" % where)
        rep.ck(_sf(cmd, SEM_CMD, "src_pool") == pd["src_arena"], "tie.source_pool",
               "%s: command source_pool %d != descriptor src_arena %d" % (where, _sf(cmd, SEM_CMD, "src_pool"), pd["src_arena"]))
    else:
        # NULL_CONV template (the sequencer never dispatches it) and the real output geometry in DESC
        rep.ck(_sf(cmd, SEM_CMD, "kind") == 0 and _sf(cmd, SEM_CMD, "cin") == 1 and _sf(cmd, SEM_CMD, "kb") == 1 and
               _sf(cmd, SEM_CMD, "tail") == 1 and _sf(cmd, SEM_CMD, "rows") == 1 and _sf(cmd, SEM_CMD, "row_base") == 0 and
               _sf(cmd, SEM_CMD, "output_fmt") == 0 and _sf(cmd, SEM_CMD, "dense_src_tag") == 0 and
               _sf(cmd, SEM_CMD, "src_tag") == 0, "tpl.null", "%s: NULL_CONV template fields" % where)
        rep.ck(_sf(cmd, SEM_CMD, "mac_tag") == (0x11000000 + 0x10000 * gid) & M32 and
               _sf(cmd, SEM_CMD, "rq_tag") == (0x12000000 + 0x10000 * gid) & M32 and
               _sf(cmd, SEM_CMD, "weight_tag") == (0x13000000 + 0x10000 * gid) & M32 and
               _sf(cmd, SEM_CMD, "plan_base") == (0x20000000 + 0x1000 * gid) & M32 and
               _sf(cmd, SEM_CMD, "src_pool") == gid & 1, "tpl.null", "%s: NULL_CONV tag bases / plan_base / source_pool" % where)
        rep.ck(_sf(cmd, SEM_CMD, "bias") == 0 and _sf(cmd, SEM_CMD, "mult") == 0 and _sf(cmd, SEM_CMD, "shift") == 0
               and _sf(cmd, SEM_CMD, "relu") == 0, "tpl.null", "%s: NULL_CONV numeric lanes are not zero" % where)
        _sem_cmp(rep, dsc, SEM_DSC,
                 {"C": inf["C"], "H": inf["H"], "W": inf["W"], "th": min(8, inf["H"]), "tw": min(16, inf["W"]),
                  "ty": 0, "tx": 0, "base": 0, "pixels": min(8, inf["H"]) * min(16, inf["W"]),
                  "plane": inf["H"] * inf["W"], "mask": _slow_mask(min(12, inf["C"])), "fmt": 0, "low": 0,
                  "drain": (0x1A000000 + 0x10000 * gid) & M32}, "tpl.null_desc", where)
        rep.ck(_sf(proof, SEM_PRF, "flags") == 7 and _sf(proof, SEM_PRF, "flags2") == 3 and
               _sf(proof, SEM_PRF, "version") == 1 and _sf(proof, SEM_PRF, "mark1") == 0xFF and
               _sf(proof, SEM_PRF, "mark2") == 0xFF and _sf(proof, SEM_PRF, "rows") == 1, "tpl.null",
               "%s: NULL_CONV proof constants" % where)
        rep.ck((pd["K"], pd["G"], pd["tiles"]) == (1, 1, 1) and pr["weight_rows"] == 0, "tie.program",
               "%s: non-conv node K/G/tiles / weight rows in the program bundle" % where)
        rep.ck(_sf(cmd, SEM_CMD, "src_pool") == pd["src_arena"], "tie.source_pool",
               "%s: command source_pool != descriptor src_arena" % where)
    sem_check_bindings(rep, cmd, proof, rel, where)
    # the frame record (Addendum 6): constants, reference bundle, tag headroom
    fref = (frame >> 320) & ((1 << 512) - 1)
    rep.ck(((frame >> 839) & 1) == 1 and ((frame >> 832) & 0x7F) == 0x77 and (fref & ((1 << 96) - 1)) == (fref >> 352) & ((1 << 96) - 1)
           and ((fref >> 96) & ((1 << 64) - 1)) == (frame >> 96) & ((1 << 64) - 1) and ((fref >> 448) & M32) == (frame >> 160) & M32
           and ((fref >> 288) & ((1 << 64) - 1)) == (frame >> 32) & ((1 << 64) - 1) and ((fref >> 160) & ((1 << 128) - 1)) == 0
           and ((fref >> 480) & M32) == 0 and (frame & M32) + 5759 <= M32 and ((frame >> 288) & M32) + 3839 <= M32,
           "tpl.frame", "%s: frame record structure" % where)
    return meta_ok


_SEM_OP = {"stem_3x3": (0, 2), "depthwise_3x3": (0, 1), "pointwise_1x1": (0, 0), "dense_1x5_context": (0, 3),
           "head_1x1_raw_s32": (6, 0), "spike_projection_1x1_S1": (5, 0), "add_requant_align": (1, 4),
           "recurrent_lif": (2, 0), "mean_fixed_6x6": (3, 5), "height_mean_fixed2": (3, 6),
           "nearest_upsample2x": (4, 7)}


def sem_expected_command(inf, tcmd, g, tile):
    """The node template with exactly the fields of the command patch rule replaced (R-EX-04 / Addendum 2.1)."""
    ty, tx, th, tw, e8 = tile
    d = _sf(tcmd, SEM_CMD, "desc")
    for name, value in (("mask", _slow_mask(inf["C"] - 12 * g)), ("pixels", th * tw), ("tw", tw), ("th", th),
                        ("tx", tx), ("ty", ty), ("base", 12 * g)):
        d = _sset(d, SEM_DSC, name, value)
    c = _sset(tcmd, SEM_CMD, "desc", d)
    c = _sset(c, SEM_CMD, "row_base", g * inf["kb"])
    if inf["kind"] == 3:
        c = _sset(c, SEM_CMD, "ocr_edge8", 1 if e8 else 0)
    b, m, s, r = sem_numeric(inf, g)
    for name, value in (("bias", b), ("mult", m), ("shift", s), ("relu", r)):
        c = _sset(c, SEM_CMD, name, value)
    return c


def sem_expected_proof(inf, tproof, g, tile):
    p = tproof
    for name, value in sem_proof_patch_fields(inf, g, tile).items():
        p = _sset(p, SEM_PRF, name, value)
    return p


def sem_check_command(rep, inf, tcmd, tproof, g, ti, tile, cmd, proof, rel):
    """One patched command against the independently derived expectation (no other bit may differ)."""
    where = "node %d group %d tile %d (y=%d,x=%d,%dx%d)" % (inf["gid"], g, ti, tile[0], tile[1], tile[2], tile[3])
    want = sem_expected_command(inf, tcmd, g, tile)
    if cmd != want:
        names = _sdiff(cmd, want, SEM_CMD)
        if "desc" in names:
            names += ["desc." + x for x in _sdiff(_sf(cmd, SEM_CMD, "desc"), _sf(want, SEM_CMD, "desc"), SEM_DSC)]
        rep.ck(False, "cmd.fields", "%s: command differs from the derived record in %s" % (where, names))
    else:
        rep.ck(True, "cmd.fields")
    wp = sem_expected_proof(inf, tproof, g, tile)
    if proof != wp:
        rep.ck(False, "proof.fields", "%s: proof differs from the derived record in %s" % (where, _sdiff(proof, wp, SEM_PRF)))
    else:
        rep.ck(True, "proof.fields")
    sem_check_bindings(rep, cmd, proof, rel, where)


def sem_issue_order(infos, order, only=None):
    """(gid, group, tile index, tile) of every command in the given issue order (R-EX-05: DENSE/STEM/OCR share one
    source load per tile, so the groups of a tile are adjacent in tile_outer order).  `only`: node ids to list."""
    for inf in infos:
        if not inf["conv"] or (only is not None and inf["gid"] not in only):
            continue
        tiles = inf["tiles"]
        if order == "tile_outer":
            seq = [(g, ti) for ti in range(len(tiles)) for g in range(inf["G"])]
        else:
            seq = [(g, ti) for g in range(inf["G"]) for ti in range(len(tiles))]
        for g, ti in seq:
            yield inf["gid"], g, ti, tiles[ti]


def sem_check_stream(rep, infos, templates, stream, order, expect_count=3939, only=None):
    """`stream` yields (gid, g, ti, tile, cmd, proof, release) in file / emission order.  The order must be the
    declared issue order, every (node, group, tile) exactly once, tiles equal to the independent raster."""
    expected = list(sem_issue_order(infos, order, only))
    if only is not None:
        expect_count = len(expected)
    n = 0
    for pos, (gid, g, ti, tile, cmd, proof, rel) in enumerate(stream):
        n += 1
        if pos >= len(expected):
            rep.ck(False, "cmd.order", "command %d is beyond the %d expected commands" % (pos, len(expected)))
            break
        egid, eg, eti, etile = expected[pos]
        if not rep.ck((gid, g, ti, tuple(tile)) == (egid, eg, eti, tuple(etile)), "cmd.order",
                      "command %d is (node %d, group %d, tile %d %s), the %s order has (node %d, group %d, tile %d %s)" %
                      (pos, gid, g, ti, tuple(tile), order, egid, eg, eti, tuple(etile))):
            continue
        tcmd, tproof = templates[gid]
        sem_check_command(rep, infos[gid], tcmd, tproof, g, ti, etile, cmd, proof, rel)
    rep.ck(n == len(expected) == expect_count, "cmd.count", "%d commands, expected %d" % (n, expect_count))
    return n


def check_semantic_negative_controls(nodes, log):
    """The independent model must be able to fail: records with the faults of a wrong but self-consistent
    builder (the cases the canonical mirrors cannot see) have to be rejected, the right ones accepted."""
    infos = sem_infos_of_nodes(nodes)
    only = set([2, 3, 10, 46, 82])                      # DENSE G=2, DW, DENSE_S1, raw HEAD, OCR with the odd tile
    by_id = dict((nd["node"], nd) for nd in nodes)
    stream = [(nd["node"], g, ti, t, c, p, r) for nd, g, ti, t, c, p, r in iter_commands(nodes) if nd["node"] in only]
    cases = []

    def run(templates, stm, order=DEFAULT_ORDER):
        rep = SemReport()
        sem_check_stream(rep, infos, templates, iter(stm), order, only=only)
        return rep

    def clean_templates():
        return dict((g, (by_id[g]["cmd"], by_id[g]["proof"])) for g in only)

    def tpl_rep(gid, cmd=None, proof=None, dsc=None):
        nd = by_id[gid]
        rep = SemReport()
        sem_check_template(rep, infos[gid], nd["cmd"] if cmd is None else cmd, nd["proof"] if proof is None else proof,
                           build_release(nd["proof"] if proof is None else proof), nd["desc"] if dsc is None else dsc,
                           nd["frame"], nd["ctx"]["desc"], nd["ctx"]["param"])
        return rep

    def expect(text, rep, ids):
        """rejected, and every named check id (or id prefix such as 'bind.') tripped"""
        got = rep.ids()
        cases.append((text, bool(rep.fails) and all(any(x == i or x.startswith(i) for x in got) for i in ids)))

    ok = run(clean_templates(), stream)
    cases.append(("the unmodified records are accepted (control)", not ok.fails))

    def swap_field(entry, table, name, fn):
        gid, g, ti, t, c, p, r = entry
        if table is SEM_CMD:
            c = _sset(c, table, name, fn(_sf(c, table, name)))
        else:
            p = _sset(p, table, name, fn(_sf(p, table, name)))
            r = build_release(p)
        return (gid, g, ti, t, c, p, r)

    # B1: bias of group g taken from group 0 (patch_command / make_numeric_fn)
    g0 = dict(((e[0], e[2]), _sf(e[4], SEM_CMD, "bias")) for e in stream if e[1] == 0)
    s1 = [(e[0], e[1], e[2], e[3], _sset(e[4], SEM_CMD, "bias", g0[(e[0], e[2])]), e[5], e[6]) if (e[0] == 2 and e[1] == 1) else e
          for e in stream]
    expect("B1  bias of group 1 taken from group 0", run(clean_templates(), s1), ("cmd.fields",))
    # B2: relu flags inverted in the template (and in the stream)
    tpl = clean_templates()
    tpl[2] = (_sset(tpl[2][0], SEM_CMD, "relu", _sf(tpl[2][0], SEM_CMD, "relu") ^ 0xFFF), tpl[2][1])
    expect("B2  relu inverted in a stored template", tpl_rep(2, cmd=tpl[2][0]), ("tpl.cmd",))
    # B3 / B7: weight CRCs over the wrong slice
    nd = by_id[2]
    expect("B3  weight_corr_a over a shifted slice",
           tpl_rep(2, cmd=_sset(nd["cmd"], SEM_CMD, "wcorr_a", _sf(nd["cmd"], SEM_CMD, "wcorr_a") ^ 0x10000)), ("tpl.cmd",))
    wrong_b = zlib.crc32(infos[2]["pbytes"][144:288]) & M32
    expect("B7  weight_corr_b (group 0 params CRC) computed over group 1",
           tpl_rep(2, cmd=_sset(nd["cmd"], SEM_CMD, "wcorr_b", wrong_b)), ("tpl.cmd",))
    # B4: column-major tile order
    col = sorted([e for e in stream if e[0] == 3], key=lambda e: (e[3][1], e[3][0], e[1]))
    s4 = [e for e in stream if e[0] < 3] + col + [e for e in stream if e[0] > 3]
    expect("B4  tile raster walked column-major", run(clean_templates(), s4), ("cmd.order",))
    # B5: source_pool 0 for every node
    nd3 = by_id[3]
    expect("B5  source_pool = 0 on an odd node", tpl_rep(3, cmd=_sset(nd3["cmd"], SEM_CMD, "src_pool", 0)), ("tpl.cmd", "tie.source_pool"))
    # B6: raw head emitted as format 0
    nd46 = by_id[46]
    c6 = _sset(nd46["cmd"], SEM_CMD, "output_fmt", 0)
    c6 = _sset(c6, SEM_CMD, "desc", _sset(_sf(c6, SEM_CMD, "desc"), SEM_DSC, "fmt", 0))
    expect("B6  HEAD (raw S32) emitted as format 0", tpl_rep(46, cmd=c6), ("tpl.cmd",))
    # B8: plan_base of node n+1
    expect("B8  plan_base of node n+1", tpl_rep(2, cmd=_sset(nd["cmd"], SEM_CMD, "plan_base", 0x20000000 + 0x1000 * 3)), ("tpl.cmd",))
    # tag bases patched per command (R-EX-04 lists them, the reference keeps node constants: any change is deliberate)
    s9 = [swap_field(e, SEM_CMD, "mac_tag", lambda v: (v + 1) & M32) if (e[0] == 2 and e[2] == 3) else e for e in stream]
    expect("B9  mac_tag_base patched in one command", run(clean_templates(), s9), ("cmd.fields",))
    # DW channel base of the proof one group off
    s10 = [swap_field(e, SEM_PRF, "cbase", lambda v: v + 12) if (e[0] == 3 and e[1] == 1) else e for e in stream]
    expect("B10 DW proof channel base one group off", run(clean_templates(), s10), ("proof.fields",))
    # proof reference bundle differing from the command reference (the canonical reference_equal term)
    s11 = [swap_field(e, SEM_PRF, "ref", lambda v: v ^ (1 << 200)) if (e[0] == 2 and e[2] == 5) else e for e in stream]
    expect("B11 proof reference_bundle differs from the command's", run(clean_templates(), s11), ("bind.ref",))
    # the odd OCR tile must set ocr_edge8, an even one must not
    s12 = [swap_field(e, SEM_CMD, "ocr_edge8", lambda v: 0) if (e[0] == 82 and e[3][4]) else e for e in stream]
    expect("B12 odd OCR tile without ocr_edge8", run(clean_templates(), s12), ("cmd.fields",))
    # group-major sequence against the declared tile-major order, and two swapped commands
    group_major = [(e[0]["node"], e[1], e[2], e[3], e[4], e[5], e[6])
                   for e in iter_commands(nodes, ORDER_GROUP) if e[0]["node"] in only]
    expect("B13 group-major emission against the tile-major order", run(clean_templates(), group_major), ("cmd.order",))
    s14 = list(stream)
    s14[10], s14[11] = s14[11], s14[10]
    expect("B14 two commands swapped", run(clean_templates(), s14), ("cmd.order",))
    # a dropped command
    expect("B15 a command missing", run(clean_templates(), stream[:-1]), ("cmd.count",))
    bad = [t for t, okc in cases if not okc]
    if bad:
        fail("independent-model negative controls not detected: " + "; ".join(bad))
    log("P10-RECORD: CHECK semantic negative controls: %d cases (a bias taken from the wrong group, relu inverted, "
        "weight CRC over the wrong slice, column-major tiles, HEAD as format 0, plan_base of the next node, "
        "patched tag bases, ...) rejected, the unmodified records accepted" % len(cases))


# ---------------------------------------------------------------------------
# Runtime identity overlay (addendum 11), applied in place
# ---------------------------------------------------------------------------

# (name, command bits, proof bits, identity key): the tuples of the addendum 11 table
OVERLAY_ROWS = (
    ("job", (63, 0), (167, 104), "job"),
    ("plan_base", (95, 64), (103, 72), "plan_base"),
    ("numeric_lease", (1447, 1384), (2253, 2190), "numeric_lease"),
    ("numeric_tag", (1479, 1448), (2285, 2254), "numeric_tag"),
    ("release_tag", (1511, 1480), (2317, 2286), "release_tag"),
    ("source_lease", (1575, 1512), (1945, 1882), "source_lease"),
    ("source_generation", (1827, 1764), (1809, 1746), "source_generation"),
    ("source_corr", (1859, 1828), (1841, 1810), "source_corr"),
    ("source_pool", (1763, 1763), (1745, 1745), "source_pool"),
    ("weight_lease", (1639, 1576), (2009, 1946), "weight_lease"),
    ("weight_corr_a", (1671, 1640), (2041, 2010), "weight_corr_a"),
    ("weight_corr_b", (1703, 1672), (2073, 2042), "weight_corr_b"),
    ("context", (2058, 2027), (2349, 2318), "context"),
    ("destination", (2090, 2059), (2381, 2350), "destination"),
    ("output_lease", (2156, 2093), (2447, 2384), "output_lease"),
    ("output_claim", (2188, 2157), (2479, 2448), "output_claim"),
    ("output_corr", (2220, 2189), (2511, 2480), "output_corr"),
)


def overlay_ident(node):
    """Synthetic identity tuple, different from the template in every field."""
    ident = dict(node["ident"])
    base = hashlib.sha256(b"P10OVERLAY-v1").digest()
    stream = b""
    ctr = 0
    while len(stream) < 160:
        stream += hashlib.sha256(b"OVL" + base + bytes([ctr & 0xFF])).digest()
        ctr += 1
    n = node["node"]
    ident["job"] = (seed64(stream, 0) | 1) ^ n
    ident["plan_base"] = 0x20000000 + n * 0x1000 + 0x40
    ident["numeric_lease"] = seed64(stream, 8) | 1
    ident["numeric_tag"] = seed32(stream, 16)
    ident["release_tag"] = seed32(stream, 20)
    ident["source_lease"] = seed64(stream, 24) | 1
    ident["weight_lease"] = seed64(stream, 32) | 1
    ident["weight_corr_a"] = seed32(stream, 40)
    ident["weight_corr_b"] = seed32(stream, 44)
    ident["source_generation"] = seed64(stream, 48) | 1
    ident["source_corr"] = seed32(stream, 56)
    ident["context"] = seed32(stream, 60)
    ident["destination"] = seed32(stream, 64)
    ident["output_lease"] = seed64(stream, 68) | 1
    ident["output_claim"] = seed32(stream, 76)
    ident["output_corr"] = seed32(stream, 80)
    ident["frame_lease"] = seed64(stream, 84) | 1
    ident["ref_a"] = int.from_bytes(stream[92:104], "little")
    ident["ref_b"] = seed64(stream, 104)
    ident["source_pool"] = (n + 1) & 1
    ident["drain_base"] = (0x1A000000 + (n + 1) * 0x10000) & 0xFFFFFFFF
    return ident


def overlay_in_place(cmd, proof, ident, skip_proof=(), skip_cmd=()):
    """Overlay the identity tuples into the template records IN PLACE (field
    replacement, as the sequencer does), then recompute the release mirror."""
    c, p = cmd, proof
    for name, cb, pb, key in OVERLAY_ROWS:
        if name not in skip_cmd:
            c = setbits(c, cb[0], cb[1], ident[key])
        if name not in skip_proof:
            p = setbits(p, pb[0], pb[1], ident[key])
    ref = make_reference_bundle(ident, ident["output_corr"])
    if "reference" not in skip_cmd:
        c = setbits(c, 607, 96, ref)
    if "reference" not in skip_proof:
        p = setbits(p, 679, 168, ref)
    d = bits(c, 2555, 2221)
    d = setbits(d, 270, 239, ident["context"])
    d = setbits(d, 302, 271, ident["destination"])
    d = setbits(d, 334, 303, ident["drain_base"])
    c = setbits(c, 2555, 2221, d)
    return c, p, build_release(p)


def records_bad(cmd, proof, release):
    """True when any canonical mirror rejects the (cmd, proof, release) triple."""
    return bool(command_intrinsic_bad(cmd) or proof_binding_bad(proof, cmd) or
                proof_intrinsic_bad(proof, cmd) or not release_mirror_ok(release, proof))


def check_identity_overlay(nodes, log=None):
    """CR-P0-05 (c): in-place overlay of a synthetic job tuple on all 84 nodes."""
    rows_seen = 0
    for node in nodes:
        ident = overlay_ident(node)
        for name, cb, pb, key in OVERLAY_ROWS:
            if bits(node["cmd"], cb[0], cb[1]) == ident[key]:
                fail("overlay node %d: row %s equals the template (the overlay would prove nothing)" %
                     (node["node"], name))
        cmd, proof, release = overlay_in_place(node["cmd"], node["proof"], ident)
        if cmd == node["cmd"] or proof == node["proof"]:
            fail("overlay node %d: records did not change" % node["node"])
        if command_intrinsic_bad(cmd):
            fail("overlay node %d: command_intrinsic_bad" % node["node"])
        if proof_binding_bad(proof, cmd):
            fail("overlay node %d: proof_binding_bad" % node["node"])
        if proof_intrinsic_bad(proof, cmd):
            fail("overlay node %d: proof_intrinsic_bad" % node["node"])
        if not release_mirror_ok(release, proof):
            fail("overlay node %d: release mirror" % node["node"])
        # the table must be complete: a freshly built proof equals the overlaid one
        fresh = build_proof(cmd, bits(cmd, 2555, 2221), node["ctx"],
                            null_template=not node["cmd_applicable"])
        if fresh != proof:
            fail("overlay node %d: in-place proof differs from a rebuilt one (table incomplete)" %
                 node["node"])
        if not source_pool_match(make_pool_status(cmd), cmd):
            fail("overlay node %d: source pool binding" % node["node"])
        if not weight_binding_match(make_weight_binding(cmd), cmd):
            fail("overlay node %d: weight binding" % node["node"])
        if not output_binding_match(make_output_binding(cmd), cmd):
            fail("overlay node %d: output binding" % node["node"])
        if not null_template_frame_ok(make_frame_config(ident)):
            fail("overlay node %d: frame record" % node["node"])
        # negative controls: the same overlay with a part left out must be rejected
        if not records_bad(*overlay_in_place(node["cmd"], node["proof"], ident, skip_proof=[r[0] for r in OVERLAY_ROWS])):
            fail("overlay node %d: command-only overlay was not rejected" % node["node"])
        c2, p2, r2 = overlay_in_place(node["cmd"], node["proof"], ident)
        if not records_bad(c2, p2, p2 | 0):      # release without its mirror bits
            fail("overlay node %d: release without mirror bits was not rejected" % node["node"])
        for name, _, _, _ in OVERLAY_ROWS:
            if not records_bad(*overlay_in_place(node["cmd"], node["proof"], ident, skip_proof=(name,))):
                fail("overlay node %d: leaving out the proof side of %s was not detected" %
                     (node["node"], name))
            if not records_bad(*overlay_in_place(node["cmd"], node["proof"], ident, skip_cmd=(name,))):
                fail("overlay node %d: leaving out the command side of %s was not detected" %
                     (node["node"], name))
        # the 512-bit reference bundle is part of the overlay too (rule W3: cmd[607:96] == proof[679:168])
        if not records_bad(*overlay_in_place(node["cmd"], node["proof"], ident, skip_proof=("reference",))):
            fail("overlay node %d: leaving out the proof side of the reference bundle was not detected" %
                 node["node"])
        if not records_bad(*overlay_in_place(node["cmd"], node["proof"], ident, skip_cmd=("reference",))):
            fail("overlay node %d: leaving out the command side of the reference bundle was not detected" %
                 node["node"])
        rows_seen += len(OVERLAY_ROWS)
    if log:
        log("P10-RECORD: CHECK overlay: 84 nodes, %d in-place rows, rebuilt proof equal, "
            "negative controls rejected (command-only overlay, no release mirror, each of the "
            "%d rows left out on the proof side AND on the command side, the reference bundle left out on "
            "either side)" % (rows_seen, len(OVERLAY_ROWS)))
    return True


def make_pool_status(cmd):
    gen = bits(cmd, 1827, 1764)
    return ((gen << 72) | (gen << 8) | 0xF3)


def make_weight_binding(cmd):
    v = 0
    v = put(v, 2, 0, 3)
    v = put(v, 3, 3, 1)
    v = put(v, 35, 4, bits(cmd, 1671, 1640))
    v = put(v, 67, 36, bits(cmd, 1703, 1672))
    v = put(v, 68, 68, 1)
    v = put(v, 78, 69, bits(cmd, 1713, 1704))
    v = put(v, 142, 79, bits(cmd, 1639, 1576))
    return v


def make_output_binding(cmd):
    v = 0
    v = put(v, 1, 0, 2)
    v = put(v, 5, 2, 2)
    v = put(v, 69, 6, bits(cmd, 2156, 2093))
    v = put(v, 133, 70, bits(cmd, 63, 0))
    v = put(v, 165, 134, bits(cmd, 2188, 2157))
    v = put(v, 197, 166, bits(cmd, 2220, 2189))
    v = put(v, 532, 198, bits(cmd, 2555, 2221))
    return v


# ---------------------------------------------------------------------------
# Node compilation
# ---------------------------------------------------------------------------

_FILE_CACHE = {}


def read_cached(path):
    if path not in _FILE_CACHE:
        _FILE_CACHE[path] = open(path, "rb").read()
    return _FILE_CACHE[path]


def load_params_group(root, model, node_pack, group):
    rel = node_pack["params_g12"]["file"]
    data = read_cached(os.path.join(root, rel))
    off = int(node_pack["params_g12"]["offset_bytes"]) + 144 * group
    if off + 144 > len(data):
        fail("%s params_g12 group %d out of range" % (model, group))
    words = list(struct.unpack_from("<36I", data, off))
    bias = [signed(w, 32) for w in words[0:12]]
    mult = [w & 0xFFFFFF for w in words[12:24]]
    shift = [w & 0x3F for w in words[24:36]]
    return words, bias, mult, shift, data[off:off + 144]


def make_numeric_fn(root, model, packing, C, fmt, relu_flag):
    """group -> (bias[12], M[12], SH[12], relu[12], params bytes) for the 12 lanes
    of that group; lanes outside the lane mask and every lane of a raw (format 1)
    command carry zero M/SH/relu."""
    cache = {}

    def numeric(group):
        if group not in cache:
            _, bias, mult, shift, raw = load_params_group(root, model, packing, group)
            live = max(0, min(12, C - 12 * group))
            relu = []
            for lane in range(12):
                active = lane < live
                if not active:
                    bias[lane] = 0
                    mult[lane] = 0
                    shift[lane] = 0
                relu.append(0 if (fmt == 1 or not active) else relu_flag)
            cache[group] = (bias, mult, shift, relu, raw)
        return cache[group]
    return numeric


def crc32_asset(root, model, node_pack):
    rows = node_pack.get("rows192")
    params = node_pack.get("params_g12")
    a = b""
    b = b""
    if rows:
        blob = read_cached(os.path.join(root, rows["file"]))
        a = blob[int(rows["offset_bytes"]):int(rows["offset_bytes"]) + int(rows["nbytes"])]
    if params:
        blob = read_cached(os.path.join(root, params["file"]))
        b = blob[int(params["offset_bytes"]):int(params["offset_bytes"]) + 144]
    return crc32(a), crc32(b)


def compile_nodes(root, bundle, progs):
    desc_blob = bundle["sections"][0]
    param_blob = bundle["sections"][1]
    nodes = []
    gid = 0
    for m in progs:
        for i, n in enumerate(m["nodes"]):
            d = decode_desc128(desc_blob[gid * 16:(gid + 1) * 16])
            p = decode_param_row(param_blob[gid * 16:(gid + 1) * 16], d["op"])
            fe = n.get("executes_on", {}).get("full_engine", {})
            cp = fe.get("command_plan")
            kind_name = fe.get("kind", "")
            kind = {"DENSE": KIND_DENSE, "DENSE_S1": KIND_DENSE,
                    "DW": KIND_DW, "STEM": KIND_STEM, "OCR": KIND_OCR}.get(kind_name)
            cmd_applicable = kind is not None and cp is not None
            op = OP.get(n.get("class", ""), d["op"])
            profile = PROFILE.get(n.get("class", ""), d["profile"])
            packing = n.get("packing", {})
            if cmd_applicable:
                relu_flag = 1 if n.get("activation") == "relu" else 0
                fmt = int(cp.get("format", 0))
                numeric_fn = make_numeric_fn(root, m["name"], packing, d["C"], fmt, relu_flag)
                bias, mult, shift, relu, pgroup = numeric_fn(0)
                ca, cb = crc32_asset(root, m["name"], packing)
            else:
                pgroup = bytes(144)
                numeric_fn = None
                bias = [0] * 12
                mult = [0] * 12
                shift = [0] * 12
                relu = [0] * 12
                ca, cb = 0, 0
                kind = KIND_DENSE
            seed = make_seed(m["name"], gid,
                             desc_blob[gid * 16:(gid + 1) * 16],
                             param_blob[gid * 16:(gid + 1) * 16], pgroup)
            ident = identity(seed, gid)
            if cmd_applicable:
                ident["weight_corr_a"] = ca
                ident["weight_corr_b"] = cb
            geom = n.get("geometry", {})
            ctx = {
                "node": gid, "model": m["name"], "model_index": i,
                "name": n.get("name"), "desc": d, "param": p, "cp": cp,
                "geom": geom, "kind": kind, "ident": ident,
                "numeric": (bias, mult, shift, relu), "numeric_fn": numeric_fn,
                "root": root, "lp": n,          # the layer program node, for the independent check
            }
            if cmd_applicable:
                cmd, desc335, rows = build_command(ctx, null_template=False)
                proof = build_proof(cmd, desc335, ctx, null_template=False)
            else:
                # Real 335-bit output descriptor for the DESC section.
                C, H, W = d["C"], d["H"], d["W"]
                th = min(8, H)
                tw = min(16, W)
                desc335 = make_cmd_desc(
                    C, H, W, th, tw, 0, 0, ident["context"],
                    ident["destination"],
                    (0x1A000000 + gid * 0x10000) & 0xFFFFFFFF)
                cmd, null_desc335, rows = build_command(ctx, null_template=True)
                proof = build_proof(cmd, null_desc335, ctx, null_template=True)
            release = build_release(proof)
            frame = make_frame_config(ident)
            nodes.append({
                "node": gid, "model": m["name"], "model_index": i,
                "name": n.get("name"), "op": op, "profile": profile,
                "kind": kind_name, "layer_id": d["layer_id"],
                "cmd_applicable": int(cmd_applicable),
                "proof_applicable": int(cmd_applicable),
                "frame_applicable": int(op in (2, 5)),
                "desc_applicable": 1,
                "cmd": cmd, "proof": proof, "release": release,
                "desc": desc335, "frame": frame, "meta": None,
                "seed": seed, "ident": ident, "ctx": ctx,
            })
            if command_intrinsic_bad(cmd):
                fail("%s node %d (%s): command_intrinsic_bad" %
                     (m["name"], i, n.get("name")))
            if proof_binding_bad(proof, cmd):
                fail("%s node %d: proof_binding_bad" % (m["name"], i))
            if proof_intrinsic_bad(proof, cmd):
                fail("%s node %d: proof_intrinsic_bad" % (m["name"], i))
            if not release_mirror_ok(release, proof):
                fail("%s node %d: release mirror mismatch" % (m["name"], i))
            if not null_template_frame_ok(frame):
                fail("%s node %d: ctl_frame_config schema mismatch" % (m["name"], i))
            gid += 1
    if len(nodes) != NODE_COUNT:
        fail("compiled %d nodes, expected 84" % len(nodes))
    return nodes


def null_template_frame_ok(f):
    ref = bits(f, 831, 320)
    avail = bits(f, 838, 832)
    return bool(bits(f, 839, 839) == 1 and avail == 0x77
                and bits(ref, 287, 224) == 0
                and bits(ref, 511, 480) == 0
                and bits(ref, 95, 0) == bits(ref, 447, 352)
                and bits(ref, 159, 96) == bits(f, 159, 96)
                and bits(ref, 479, 448) == bits(f, 191, 160)
                and bits(ref, 351, 288) == bits(f, 95, 32)
                and bits(f, 31, 0) + 5759 <= 0xFFFFFFFF
                and bits(f, 319, 288) + 3839 <= 0xFFFFFFFF)


def build_meta(node, payload_crc):
    m = 0
    m = put(m, 31, 0, META_MAGIC)
    m = put(m, 39, 32, node["node"])
    m = put(m, 47, 40, MODELS.index(node["model"]))
    m = put(m, 55, 48, node["layer_id"])
    m = put(m, 63, 56, node["op"])
    m = put(m, 71, 64, node["profile"])
    flags = (node["cmd_applicable"] | (node["proof_applicable"] << 1) |
             (node["frame_applicable"] << 2) | (node["desc_applicable"] << 3))
    m = put(m, 79, 72, flags)
    m = put(m, 127, 96, seed32(node["seed"], 0))
    m = put(m, 159, 128, payload_crc)
    m = put(m, 191, 160, 5)
    return m


def word_bytes(value, nbytes):
    return (value & ((1 << (8 * nbytes)) - 1)).to_bytes(nbytes, "little")


def build_bundle(bundle, progs, nodes):
    graph_hash = hashlib.sha256()
    for m in progs:
        graph_hash.update(m["raw"])
    params_sha = sha256(bundle["sections"][3])
    section_blobs = [b"" for _ in range(6)]
    for node in nodes:
        payload = b"".join([
            word_bytes(node["cmd"], CMD_BYTES),
            word_bytes(node["proof"], PROOF_BYTES),
            word_bytes(node["release"], RELEASE_BYTES),
            word_bytes(node["desc"], DESC_BYTES),
            word_bytes(node["frame"], FRAME_BYTES),
        ])
        if len(payload) != 1280:
            fail("internal payload length")
        payload_crc = crc32(payload)
        meta = build_meta(node, payload_crc)
        node["meta"] = meta
        section_blobs[0] += word_bytes(node["cmd"], CMD_BYTES)
        section_blobs[1] += word_bytes(node["proof"], PROOF_BYTES)
        section_blobs[2] += word_bytes(node["release"], RELEASE_BYTES)
        section_blobs[3] += word_bytes(node["desc"], DESC_BYTES)
        section_blobs[4] += word_bytes(node["frame"], FRAME_BYTES)
        section_blobs[5] += word_bytes(meta, META_BYTES)
    for i, blob in enumerate(section_blobs):
        if len(blob) != SEC_BYTES[i]:
            fail("section %d length %d != %d" % (i, len(blob), SEC_BYTES[i]))
    offsets = []
    off = HEADER_BYTES
    for blob in section_blobs:
        off = (off + 63) & ~63
        offsets.append(off)
        off += len(blob)
    total = off
    header = bytearray(HEADER_BYTES)
    struct.pack_into("<IHHII", header, 0, MAGIC, VERSION, HEADER_BYTES, total,
                     NODE_COUNT)
    header[0x14:0x34] = graph_hash.digest()
    header[0x34:0x54] = params_sha
    for i, blob in enumerate(section_blobs):
        base = 0x54 + i * 40
        struct.pack_into("<II", header, base, offsets[i], len(blob))
        header[base + 8:base + 40] = sha256(blob)
    for i, stride in enumerate(STRIDES):
        struct.pack_into("<H", header, 0x144 + i * 2, stride)
    struct.pack_into("<I", header, 0x1F8, 0)
    hcrc = crc32(bytes(header[0:0x1F8]))
    struct.pack_into("<I", header, 0x1F8, hcrc)
    blob = bytearray(total)
    blob[0:HEADER_BYTES] = header
    for i, section in enumerate(section_blobs):
        blob[offsets[i]:offsets[i] + len(section)] = section
    return bytes(blob), section_blobs, offsets, hcrc, graph_hash.digest(), params_sha


# ---------------------------------------------------------------------------
# Provenance: every input is pinned, the program bundle is the one of the same sources (G-08)
# ---------------------------------------------------------------------------

def read_sums(path):
    out = {}
    if not os.path.exists(path):
        fail("%s is missing: the model sources cannot be pinned" % path)
    for line in open(path, encoding="utf-8"):
        parts = line.split()
        if len(parts) == 2 and len(parts[0]) == 64:
            out[os.path.normpath(parts[1])] = parts[0]
    return out


def pin_file(name, data, sums, key, manifest):
    want = sums.get(os.path.normpath(key))
    if want is None:
        fail("%s is not listed in %s: the input is not pinned" % (name, manifest))
    if hashlib.sha256(data).hexdigest() != want:
        fail("SHA-256 of %s differs from %s (%s != %s)" % (name, manifest, hashlib.sha256(data).hexdigest(), want))


def verify_sources(root, progs, program):
    """The four layer programs against src/model/SHA256SUMS.txt, the shipped assets against
    weights/SHA256SUMS.txt, and the program bundle must carry exactly these sources: graph digest, weights,
    params_g12 and LIF sections.  A tampered layer program, a stale asset or a program bundle of another
    build stops the tool instead of producing records that look consistent."""
    msums = read_sums(os.path.join(root, "src", "model", "SHA256SUMS.txt"))
    for m in progs:
        pin_file("layer program %s" % m["name"], m["raw"], msums,
                 os.path.join("layer_programs", "layer_program_%s.json" % m["name"]), "src/model/SHA256SUMS.txt")
    wsums = read_sums(os.path.join(root, "weights", "SHA256SUMS.txt"))
    assets = {"rows192": b"", "params_g12": b"", "lif_cfg2944": b""}
    for model in MODELS:
        for kind in ("rows192", "params_g12", "lif_cfg2944"):
            name = "%s.%s.bin" % (model, kind)
            path = os.path.join(root, "weights", name)
            if not os.path.exists(path):
                if kind == "lif_cfg2944":
                    continue                    # only the coarse model has LIF configuration
                fail("weights/%s is missing" % name)
            data = open(path, "rb").read()
            pin_file("weights/%s" % name, data, wsums, name, "weights/SHA256SUMS.txt")
            assets[kind] += data
    if program["graph_sha256"] != hashlib.sha256(b"".join(m["raw"] for m in progs)).digest():
        fail("the program bundle was built from other layer programs (graph SHA-256 differs)")
    for sec, kind in ((2, "rows192"), (3, "params_g12"), (4, "lif_cfg2944")):
        if program["sections"][sec] != assets[kind]:
            fail("program bundle section %d is not the concatenation of weights/<model>.%s.bin (a bundle of "
                 "other assets than the ones this tool reads)" % (sec, kind))
    return assets


# ---------------------------------------------------------------------------
# At-rest verification of the written files (records bundle, hex vectors, map)
# ---------------------------------------------------------------------------

def read_hex_lines(path, width_bits, count=None):
    """$readmemh file written by write_hex(): exactly ceil(width/4) lower-case digits per line, values < 2**width."""
    digits = (width_bits + 3) // 4
    out = []
    try:
        f = open(path, "r", encoding="ascii")
    except (IOError, OSError) as e:
        fail("cannot read %s: %s" % (path, e))
    with f:
        for k, line in enumerate(f):
            text = line.rstrip("\n")
            if len(text) != digits or text != text.lower() or any(ch not in "0123456789abcdef" for ch in text):
                fail("%s line %d is not %d lower-case hex digits" % (path, k + 1, digits))
            v = int(text, 16)
            if v >> width_bits:
                fail("%s line %d has bits above bit %d" % (path, k + 1, width_bits - 1))
            out.append(v)
    if count is not None and len(out) != count:
        fail("%s has %d lines, expected %d" % (path, len(out), count))
    return out


def check_map_at_rest(data, mp, log):
    """records.map.json against the bundle bytes (digests, offsets, per-node record hashes / CRCs)."""
    errors = []

    def ck(cond, what):
        if not cond:
            errors.append(what)

    ck(mp.get("schema") == "P10REC-v1" and mp.get("node_count") == NODE_COUNT, "map schema / node_count")
    ck(mp.get("total_bytes") == len(data) and mp.get("sha256") == hashlib.sha256(data).hexdigest(),
       "map total_bytes / sha256 differ from the bundle")
    ck(mp.get("header_crc32") == "%08x" % struct.unpack_from("<I", data, 0x1F8)[0], "map header_crc32")
    ck(mp.get("graph_sha256") == data[0x14:0x34].hex() and mp.get("params_g12_sha256") == data[0x34:0x54].hex(),
       "map graph / params digests")
    ck(mp.get("record_base") == "0x%08x" % RECORD_BASE, "map record_base")
    secs = mp.get("sections", [])
    ck(len(secs) == 6, "map section count")
    for i, sec in enumerate(secs[:6]):
        off, n = struct.unpack_from("<II", data, 0x54 + 40 * i)
        ck(sec == {"index": i, "name": SEC_NAMES[i], "offset": off, "bytes": n, "stride": STRIDES[i],
                   "sha256": data[0x54 + 40 * i + 8:0x54 + 40 * i + 40].hex()}, "map section %d" % i)
    offs = [struct.unpack_from("<I", data, 0x54 + 40 * i)[0] for i in range(6)]
    nodes = mp.get("nodes", [])
    ck(len(nodes) == NODE_COUNT, "map node count")
    for n, e in enumerate(nodes[:NODE_COUNT]):
        want = {}
        for i, name in enumerate(("cmd", "proof", "release", "desc", "frame", "meta")):
            raw = data[offs[i] + n * STRIDES[i]:offs[i] + (n + 1) * STRIDES[i]]
            if name != "meta":                  # the map lists a SHA-256 for the five records, a CRC-32 for all six
                want[name + "_sha256"] = hashlib.sha256(raw).hexdigest()
            want[name + "_crc32"] = "%08x" % (zlib.crc32(raw) & M32)
        ck(e.get("node") == n and all(e.get(k) == v for k, v in want.items()), "map node %d record digests" % n)
    if errors:
        fail("records.map.json: %d problem(s), first: %s" % (len(errors), "; ".join(errors[:5])))
    log("P10-RECORD: CHECK map at rest: bundle digest, 6 sections and the CRC-32 / SHA-256 of 6 records x 84 nodes")


def verify_at_rest(root, program, progs, nodes, records_path, hex_dir, commands_dir, order, map_path, log):
    """Read the files from disk and check them: container + META + semantic templates (check_bundle), the
    $readmemh vectors against the records, the 3 939 command vectors against the independent model (order
    included) and the map.  Nothing here trusts what the generator held in memory."""
    data = open(records_path, "rb").read()
    check_bundle(data, program, progs, nodes, log)
    secs = []
    for i in range(6):
        off, n = struct.unpack_from("<II", data, 0x54 + 40 * i)
        secs.append(data[off:off + n])

    def record(sec, stride, n):
        return int.from_bytes(secs[sec][n * stride:(n + 1) * stride], "little")

    if hex_dir:
        for name, sec, stride, width in (("exp_cmd.hex", SEC_CMD, CMD_BYTES, 3312), ("exp_proof.hex", SEC_PROOF, PROOF_BYTES, 2549),
                                         ("exp_release.hex", SEC_RELEASE, RELEASE_BYTES, 2587),
                                         ("exp_desc.hex", SEC_DESC, DESC_BYTES, 335), ("exp_frame.hex", SEC_FRAME, FRAME_BYTES, 840),
                                         ("exp_meta.hex", SEC_META, META_BYTES, 256)):
            vals = read_hex_lines(os.path.join(hex_dir, name), width, NODE_COUNT)
            if vals != [record(sec, stride, n) for n in range(NODE_COUNT)]:
                fail("%s does not hold the records of %s" % (name, os.path.basename(records_path)))
        beats = []
        with open(os.path.join(hex_dir, "bundle.hex256"), "r", encoding="ascii") as f:
            for line in f:
                beats.append(bytes.fromhex(line.strip())[::-1])
        if b"".join(beats) != data:
            fail("bundle.hex256 does not hold the bytes of %s" % os.path.basename(records_path))
        log("P10-RECORD: CHECK hex at rest: exp_*.hex (6 x 84 records) and bundle.hex256 (%d beats of 256 bit) equal the "
            "records bundle on disk" % len(beats))
    if commands_dir:
        idx = read_hex_lines(os.path.join(commands_dir, "cmds_index.hex"), 128)
        cmds = read_hex_lines(os.path.join(commands_dir, "cmds_cmd.hex"), 3312, len(idx))
        proofs = read_hex_lines(os.path.join(commands_dir, "cmds_proof.hex"), 2549, len(idx))
        rels = read_hex_lines(os.path.join(commands_dir, "cmds_release.hex"), 2587, len(idx))
        infos = sem_infos(root, sem_items_of(progs))
        templates = dict((n, (record(SEC_CMD, CMD_BYTES, n), record(SEC_PROOF, PROOF_BYTES, n))) for n in range(NODE_COUNT))
        srep = SemReport()

        def stream():
            for k, ix in enumerate(idx):
                srep.ck(ix >> 81 == 0, "cmd.index", "command %d: index word has bits above bit 80" % k)
                yield (ix & 0xFF, (ix >> 8) & 0xFF, (ix >> 16) & 0xFFFF,
                       ((ix >> 32) & 0xFFFF, (ix >> 48) & 0xFFFF, (ix >> 64) & 0xFF, (ix >> 72) & 0xFF, bool((ix >> 80) & 1)),
                       cmds[k], proofs[k], rels[k])

        sem_check_stream(srep, infos, templates, stream(), order)
        sem_fail(srep, "independent check of the command vectors in %s" % commands_dir)
        log("P10-RECORD: CHECK commands at rest: %d command vectors read from disk equal the independent model "
            "(%d checks), issue order %s" % (len(idx), srep.n, order))
    if map_path:
        check_map_at_rest(data, json.load(open(map_path, encoding="utf-8")), log)


# ---------------------------------------------------------------------------
# Builder mutations (--self-test): the gate must reject a builder that is wrong but consistent with itself
# ---------------------------------------------------------------------------

INDEPENDENT_ONLY = ("B1", "B2", "B3", "B4", "B5", "B6", "B7", "B8")


def run_builder_mutants(root, program, progs, log):
    """Patch one builder function at a time (in this process), rebuild everything and run the same gate as
    --check (check_bundle + sweep_commands + identity overlay): every mutant has to be rejected."""
    g = globals()
    names = ("load_params_group", "make_numeric_fn", "crc32_asset", "tile_grid", "identity", "build_command",
             "patch_command", "patch_proof", "build_proof")
    saved = dict((k, g[k]) for k in names)
    mutants = []

    def mutant(tag, text):
        def deco(fn):
            mutants.append((tag, text, fn))
            return fn
        return deco

    @mutant("B1", "bias / M / SH of group g taken from group 0")
    def b1():
        o = saved["load_params_group"]
        g["load_params_group"] = lambda r, m, p, grp: o(r, m, p, 0)

    @mutant("B2", "relu flag inverted")
    def b2():
        o = saved["make_numeric_fn"]
        g["make_numeric_fn"] = lambda r, m, p, C, fmt, relu: o(r, m, p, C, fmt, 1 - relu)

    @mutant("B3", "weight_corr_a over a slice shifted by one row")
    def b3():
        def f(r, model, pack):
            rows, params = pack.get("rows192"), pack.get("params_g12")
            a = b = b""
            if rows:
                a = read_cached(os.path.join(r, rows["file"]))[int(rows["offset_bytes"]) + 192:
                                                                int(rows["offset_bytes"]) + int(rows["nbytes"]) + 192]
            if params:
                b = read_cached(os.path.join(r, params["file"]))[int(params["offset_bytes"]):
                                                                  int(params["offset_bytes"]) + 144]
            return crc32(a), crc32(b)
        g["crc32_asset"] = f

    @mutant("B4", "tile raster walked column-major")
    def b4():
        o = saved["tile_grid"]
        g["tile_grid"] = lambda kind, H, W: sorted(o(kind, H, W), key=lambda t: (t[1], t[0]))

    @mutant("B5", "source_pool = 0 for every node")
    def b5():
        o = saved["identity"]

        def f(seed, node):
            d = o(seed, node)
            d["source_pool"] = 0
            return d
        g["identity"] = f

    @mutant("B6", "raw HEAD nodes emitted as format 0")
    def b6():
        o = saved["build_command"]

        def f(ctx, null_template=False, group=0, tile=None):
            if not null_template and ctx["cp"] and int(ctx["cp"].get("format", 0)) == 1:
                ctx = dict(ctx)
                cp = dict(ctx["cp"])
                cp["format"] = 0
                ctx["cp"] = cp
            return o(ctx, null_template, group, tile)
        g["build_command"] = f

    @mutant("B7", "weight_corr_b over group 1 for multi-group nodes")
    def b7():
        def f(r, model, pack):
            rows, params = pack.get("rows192"), pack.get("params_g12")
            a = b = b""
            if rows:
                a = read_cached(os.path.join(r, rows["file"]))[int(rows["offset_bytes"]):
                                                                int(rows["offset_bytes"]) + int(rows["nbytes"])]
            if params:
                b = read_cached(os.path.join(r, params["file"]))[int(params["offset_bytes"]) + 144:
                                                                  int(params["offset_bytes"]) + 288]
            return crc32(a), crc32(b)
        g["crc32_asset"] = f

    @mutant("B8", "plan_base of node n+1")
    def b8():
        o = saved["identity"]

        def f(seed, node):
            d = o(seed, node)
            d["plan_base"] = (0x20000000 + (node + 1) * 0x1000) & 0xFFFFFFFF
            return d
        g["identity"] = f

    @mutant("B9", "DW proof channel base one group off")
    def b9():
        o = saved["patch_proof"]

        def f(proof, cmd, ctx):
            p = o(proof, cmd, ctx)
            if bits(cmd, 1861, 1860) == KIND_DW:
                p = setbits(p, 1645, 1630, bits(p, 1645, 1630) + 12)
            return p
        g["patch_proof"] = f

    @mutant("B10", "weight_row_base never advanced with the group")
    def b10():
        o = saved["patch_command"]
        g["patch_command"] = lambda cmd, ctx, grp, t: setbits(o(cmd, ctx, grp, t), 1723, 1714, 0)

    @mutant("B11", "mac_tag_base patched per command (tag bases are node constants)")
    def b11():
        o = saved["patch_command"]

        def f(cmd, ctx, grp, t):
            c = o(cmd, ctx, grp, t)
            return setbits(c, 1930, 1899, (bits(c, 1930, 1899) + grp) & 0xFFFFFFFF)
        g["patch_command"] = f

    results = []
    try:
        for tag, text, fn in mutants:
            for k in names:
                g[k] = saved[k]
            fn()
            rejected, why = False, ""
            try:
                nodes = compile_nodes(root, program, progs)
                blob = build_bundle(program, progs, nodes)[0]
                check_bundle(blob, program, progs, nodes, lambda *_: None)
                sweep_commands(nodes, lambda *_: None)
                check_identity_overlay(nodes, None)
            except SystemExit as e:
                rejected, why = True, str(e)
            results.append((tag, text, rejected, why))
    finally:
        for k in names:
            g[k] = saved[k]
    missed = [t for t, text, ok, _ in results if not ok]
    if missed:
        fail("builder mutants accepted by the gate: %s" % ", ".join(
            "%s (%s)" % (t, text) for t, text, ok, _ in results if not ok))
    # B1-B8 are the faults that the canonical mirrors and the builder-vs-patch comparison could not see: only the
    # independent model may be the one that rejects them
    for tag, text, ok, why in results:
        if tag in INDEPENDENT_ONLY and "independent" not in why:
            fail("builder mutant %s (%s) was rejected by something other than the independent model: %s" %
                 (tag, text, why[:200]))
    for tag, text, ok, why in results:
        log("P10-RECORD: SELF-TEST mutant %-3s rejected: %s -> %s" % (tag, text, why.replace("P10-RECORD: ERROR: ", "")[:110]))
    log("P10-RECORD: SELF-TEST builder mutants: %d wrong-but-consistent builders (%s) all rejected by "
        "check_bundle + sweep_commands + identity overlay" % (len(results), ", ".join(t for t, _, _, _ in results)))


def write_hex(path, values, width_bits):
    nd = (width_bits + 3) // 4
    with open(path, "w", encoding="ascii") as f:
        for v in values:
            f.write(("%0*x\n" % (nd, v)))


def write_bundle_hex256(path, bundle_blob):
    if len(bundle_blob) % 32:
        fail("bundle length is not 32-byte aligned")
    with open(path, "w", encoding="ascii") as f:
        for i in range(0, len(bundle_blob), 32):
            chunk = bundle_blob[i:i + 32]
            f.write(chunk[::-1].hex() + "\n")


def verify_mode(args, root):
    """--verify RECORDS: check an existing records bundle (and its hex vectors / map) at rest."""
    program = read_program_bundle(args.program_bundle)
    progs = parse_layer_programs(root)
    verify_sources(root, progs, program)
    verify_program_against_programs(program, progs)
    nodes = compile_nodes(root, program, progs)
    verify_at_rest(root, program, progs, nodes, args.verify, args.hex_dir, args.commands_hex,
                   args.commands_order, args.map, print)
    print("P10-RECORD: VERIFY PASS %s (%d B) against %s" % (args.verify, os.path.getsize(args.verify), args.program_bundle))
    return 0


def main():
    ap = argparse.ArgumentParser(
        description="Compile the P10 record bundle from the program bundle (version 2).")
    ap.add_argument("--repo-root", default=os.path.abspath(
        os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..")))
    ap.add_argument("--program-bundle", required=True)
    ap.add_argument("--out", help="records bundle to write (not needed with --verify)")
    ap.add_argument("--map")
    ap.add_argument("--hex-dir")
    ap.add_argument("--commands-hex", metavar="DIR",
                    help="also write cmds_{index,cmd,proof,release}.hex: the record of every one of "
                         "the 3 939 tile x group commands (patch of the templates)")
    ap.add_argument("--commands-order", choices=COMMAND_ORDERS, default=DEFAULT_ORDER,
                    help="line order of cmds_*.hex: tile_outer = tile raster outermost, the groups of a tile "
                         "adjacent (the engine issue order, default); group_outer = every group walks the raster")
    ap.add_argument("--check", action="store_true",
                    help="re-read the written bundle, sweep every tile x group command against the independent "
                         "semantic model and verify every written file at rest")
    ap.add_argument("--check-identity-overlay", action="store_true",
                    help="in-place overlay of a synthetic identity tuple with negative controls")
    ap.add_argument("--self-test", action="store_true",
                    help="also patch the builder (wrong but self-consistent variants) and require the gate to reject "
                         "every one of them")
    ap.add_argument("--verify", metavar="RECORDS",
                    help="check an existing records bundle (and --hex-dir / --commands-hex / --map files) at rest "
                         "against --program-bundle; writes nothing")
    args = ap.parse_args()
    root = os.path.abspath(args.repo_root)
    if args.verify:
        return verify_mode(args, root)
    if not args.out:
        ap.error("--out is required (or use --verify)")
    bundle = read_program_bundle(args.program_bundle)
    progs = parse_layer_programs(root)
    verify_sources(root, progs, bundle)
    verify_program_against_programs(bundle, progs)
    nodes = compile_nodes(root, bundle, progs)
    blob, sections, offsets, hcrc, graph_sha, params_sha = build_bundle(
        bundle, progs, nodes)
    sha = sha256(blob)
    if len(blob) > 128 * 1024:
        fail("record bundle %d B exceeds 128 KiB" % len(blob))
    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    with open(args.out, "wb") as f:
        f.write(blob)
    with open(args.out, "rb") as f:             # what the checks look at is the file, not the buffer
        written = f.read()
    if written != blob:
        fail("the records bundle read back from %s differs from the compiled one (write error)" % args.out)
    if args.check:
        check_bundle(written, bundle, progs, nodes, print)
        total, _, _ = sweep_commands(nodes, print, order=args.commands_order)
        check_negative_controls(written, bundle, progs, nodes, print)
        check_semantic_negative_controls(nodes, print)
        want = sum(int(x.get("executes_on", {}).get("full_engine", {}).get("command_plan", {})
                       .get("commands", 0)) for m in progs for x in m["nodes"])
        if total != want:
            fail("command sweep covered %d commands, layer programs list %d" % (total, want))
        print("P10-RECORD: CHECK PASS (%d commands = sum of G*tiles of the layer programs)" % total)
    if args.check_identity_overlay:
        check_identity_overlay(nodes, print)
    if args.self_test:
        run_builder_mutants(root, bundle, progs, print)
    node_map = []
    for n in nodes:
        node_map.append({
            "node": n["node"], "model": n["model"],
            "model_index": n["model_index"], "name": n["name"],
            "op": n["op"], "profile": n["profile"], "kind": n["kind"],
            "cmd_applicable": n["cmd_applicable"],
            "proof_applicable": n["proof_applicable"],
            "frame_applicable": n["frame_applicable"],
            "desc_applicable": n["desc_applicable"],
            "cmd_sha256": sha256(word_bytes(n["cmd"], CMD_BYTES)).hex(),
            "proof_sha256": sha256(word_bytes(n["proof"], PROOF_BYTES)).hex(),
            "release_sha256": sha256(word_bytes(n["release"], RELEASE_BYTES)).hex(),
            "desc_sha256": sha256(word_bytes(n["desc"], DESC_BYTES)).hex(),
            "frame_sha256": sha256(word_bytes(n["frame"], FRAME_BYTES)).hex(),
            "cmd_crc32": "%08x" % crc32(word_bytes(n["cmd"], CMD_BYTES)),
            "proof_crc32": "%08x" % crc32(word_bytes(n["proof"], PROOF_BYTES)),
            "release_crc32": "%08x" % crc32(word_bytes(n["release"], RELEASE_BYTES)),
            "desc_crc32": "%08x" % crc32(word_bytes(n["desc"], DESC_BYTES)),
            "frame_crc32": "%08x" % crc32(word_bytes(n["frame"], FRAME_BYTES)),
            "meta_crc32": "%08x" % crc32(word_bytes(n["meta"], META_BYTES)),
        })
    result = {
        "schema": "P10REC-v1", "record_base": "0x%08x" % RECORD_BASE,
        "bundle": os.path.basename(args.out), "total_bytes": len(blob),
        "sha256": sha.hex(), "header_crc32": "%08x" % hcrc,
        "node_count": NODE_COUNT,
        "sections": [
            {"index": i, "name": SEC_NAMES[i], "offset": offsets[i],
             "bytes": len(sections[i]), "stride": STRIDES[i],
             "sha256": sha256(sections[i]).hex()}
            for i in range(6)
        ],
        "graph_sha256": graph_sha.hex(),
        "params_g12_sha256": params_sha.hex(),
        "nodes": node_map,
    }
    if args.hex_dir:
        os.makedirs(args.hex_dir, exist_ok=True)
        write_hex(os.path.join(args.hex_dir, "exp_cmd.hex"),
                  [n["cmd"] for n in nodes], 3312)
        write_hex(os.path.join(args.hex_dir, "exp_proof.hex"),
                  [n["proof"] for n in nodes], 2549)
        write_hex(os.path.join(args.hex_dir, "exp_release.hex"),
                  [n["release"] for n in nodes], 2587)
        write_hex(os.path.join(args.hex_dir, "exp_desc.hex"),
                  [n["desc"] for n in nodes], 335)
        write_hex(os.path.join(args.hex_dir, "exp_frame.hex"),
                  [n["frame"] for n in nodes], 840)
        write_hex(os.path.join(args.hex_dir, "exp_meta.hex"),
                  [n["meta"] for n in nodes], 256)
        write_bundle_hex256(os.path.join(args.hex_dir, "bundle.hex256"), blob)
        result["hex_dir"] = os.path.basename(os.path.normpath(args.hex_dir))
    if args.commands_hex:
        count = write_command_vectors(nodes, args.commands_hex, args.commands_order)
        result["commands_hex_dir"] = os.path.basename(os.path.normpath(args.commands_hex))
        result["commands"] = count
        result["commands_order"] = args.commands_order
    if args.map:
        with open(args.map, "w", encoding="utf-8") as f:
            json.dump(result, f, indent=1, sort_keys=True)
            f.write("\n")
    if args.check:
        # every written file is read back from disk and checked again (records, vectors, map)
        verify_at_rest(root, bundle, progs, nodes, args.out, args.hex_dir, args.commands_hex,
                       args.commands_order, args.map, print)
    print("P10-RECORD: wrote %s (%d B), nodes=%d, sha256=%s" %
          (args.out, len(blob), len(nodes), sha.hex()))
    print("P10-RECORD: sections " + ", ".join(
        "%s:%d B@0x%x" % (SEC_NAMES[i], len(sections[i]), offsets[i])
        for i in range(6)))
    print("P10-RECORD: cmd_applicable=%d null_templates=%d" %
          (sum(n["cmd_applicable"] for n in nodes),
           sum(1 for n in nodes if not n["cmd_applicable"])))
    if args.commands_hex:
        print("P10-RECORD: wrote %d command records to %s (order %s)" %
              (result["commands"], args.commands_hex, args.commands_order))
    if args.check_identity_overlay:
        print("P10-RECORD: IDENTITY_OVERLAY PASS nodes=%d" % len(nodes))
    print("P10-RECORD: PASS")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (IOError, OSError) as e:             # a missing / unreadable input is an error line, not a traceback
        sys.exit("P10-RECORD: ERROR: %s" % e)
