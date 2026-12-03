#!/usr/bin/env python3
"""gen_engine_vectors.py - test vectors of tb_eits_p10_engine.v.

Derives every vector file the engine TB reads from the two generator outputs:
  * the firmware program bundle   (gen_p10_program.py --out ...)
  * the RTL record bundle         (gen_p10_records.py  --program-bundle ... --out ...)
Nothing is read from a previous session and nothing is hand written: the 84
descriptors / parameter rows come from the program bundle sections 0/1, the
records from the record bundle sections.

Files written to --out (all $readmemh text):
  bundle.hex256       record bundle, one 256-bit beat per line, beat 0 first
  bundle_head0.hex256 same, with the META op of node 0 forced to HEAD (6): the
                      forced-HEAD scenario drives the head-record path with the
                      real output of node 0 (STEM, S8); the real HEAD nodes (S32)
                      run through the one-node tables below
  desc.hex param.hex  the 84 descriptors / parameter rows, 128 bit per line
  desc_one.hex        descriptor of node 0 with next_node = 0xFF (CRC-8 fixed)
  desc_n<k>.hex param_n<k>.hex   k in ONE_NODES (2 DENSE, 10 SPIKE with the packed-S1 source,
                      46 coarse HEAD S32, 59 helmet HEAD S32 with 1 pixel x 3 lanes, 80 with the
                      88-row weight load = 4,224 words): a
                      one-entry program table (table position 0) holding the descriptor of
                      the real node k (dependencies cleared, next_node = 0xFF, param_idx = 0,
                      CRC-8 fixed) and its parameter row, so a job runs exactly that node
  chain_desc.hex chain_param.hex chain_n.hex
                      mixed NULL/CONV chain (ADD, STEM, UP2X, DW, MEAN36, MEAN2, LIF, STEM, ADD, DW 2x1): table position i carries the
                      descriptor of the node CHAIN[i] with next = i+1, no
                      dependencies and param_idx = i (CRC-8 fixed), and the
                      parameter row of that node, so one job exercises the
                      NULL -> CONV and CONV -> NULL transitions of the engine
  exp_node.hex        per node, 32 bit: [8:0] pixels, [16:12] live lanes,
                      [18:17] output format, [19] cmd applicable
  exp_rq.hex          per node, 384 bit: lane l = sign-extended RNE requant of
                      the command's bias (acc = bias because weights and
                      sources are zero templates), S32 raw = bias for format 1,
                      0 for masked lanes.  Plumbing reference only, NOT golden.
  exp_head.hex        per node, 128 bit: what a HEAD node writes as its (skeleton) head
                      record: [15:0] channels, [31:16] tile_h, [47:32] tile_w,
                      [95:64] byte_len (pixels x live lanes x 4 B rounded up to whole
                      32-byte beats), [103:96] node id, [111:104] model (record META),
                      [119:112] flags (record META), [127:120] dtype (1 for the S32
                      format).  Derived from the record bundle (CMD descriptor + META),
                      never from the DUT.
"""

import argparse
import os
import struct
import sys

sys.dont_write_bytecode = True

NODE_COUNT = 84
# mixed chain: ADD, STEM, UP2X, DW, MEAN36, MEAN2, LIF, STEM again, ADD again,
# and node 75 (OCR depthwise 3x3, stride 2x1: the one asymmetric-stride DW node
# that does not need the DENSE plan stream)
CHAIN = (11, 0, 31, 1, 58, 81, 9, 0, 11, 75)
CHAIN_OPS = {11: 1, 0: 0, 31: 4, 1: 0, 58: 3, 81: 3, 9: 2, 75: 0}   # descriptor op per node
# real nodes run alone from a one-entry program table: DENSE (2), SPIKE with the packed-S1
# source (10), the coarse HEAD in S32 (46), a helmet HEAD in S32 with 1 pixel x 3 lanes (59) and a
# node with an 88-row weight load (80: 88 x 48 = 4,224 words, longer than the 4,096-cycle CSR watchdog)
ONE_NODES = (2, 10, 46, 59, 80)


def fail(msg):
    sys.stderr.write("gen_engine_vectors: ERROR: %s\n" % msg)
    sys.exit(2)


def bits(v, hi, lo):
    return (v >> lo) & ((1 << (hi - lo + 1)) - 1)


def put(v, hi, lo, x):
    mask = ((1 << (hi - lo + 1)) - 1) << lo
    return (v & ~mask) | ((x << lo) & mask)


def crc8_120(desc_value):
    """CRC-8 poly 0x07, init 0xFF over bits 127:8, MSB first (INTERFACE.md 2.1)."""
    crc = 0xFF
    for bit in range(127, 7, -1):
        b = (desc_value >> bit) & 1
        inv = (crc >> 7) & 1
        crc = (crc << 1) & 0xFF
        if inv ^ b:
            crc ^= 0x07
    return crc


def section(data, idx, what):
    """Header section table of both bundles: {offset u32, bytes u32, sha256} at 0x54 + 40 i."""
    off, nbytes = struct.unpack_from("<II", data, 0x54 + 40 * idx)
    if off + nbytes > len(data):
        fail("%s section %d out of range" % (what, idx))
    return off, nbytes


def read_program(path):
    data = open(path, "rb").read()
    magic, = struct.unpack_from("<I", data, 0)
    if magic != 0x42303150:
        fail("%s is not a program bundle (magic 0x%08x)" % (path, magic))
    node_count, = struct.unpack_from("<I", data, 12)
    if node_count != NODE_COUNT:
        fail("program bundle node_count %d != %d" % (node_count, NODE_COUNT))
    off0, n0 = section(data, 0, "program")
    off1, n1 = section(data, 1, "program")
    if n0 != 16 * NODE_COUNT or n1 != 16 * NODE_COUNT:
        fail("program bundle descriptor/parameter sections are not 84 x 16 B")
    desc = [int.from_bytes(data[off0 + 16 * i:off0 + 16 * i + 16], "little") for i in range(NODE_COUNT)]
    par = [int.from_bytes(data[off1 + 16 * i:off1 + 16 * i + 16], "little") for i in range(NODE_COUNT)]
    return desc, par


def read_records(path):
    data = open(path, "rb").read()
    magic, = struct.unpack_from("<I", data, 0)
    if magic != 0x52303150:
        fail("%s is not a record bundle (magic 0x%08x)" % (path, magic))
    if len(data) % 32:
        fail("record bundle length %d is not a multiple of 32" % len(data))
    strides = struct.unpack_from("<6H", data, 0x144)
    secs = [section(data, i, "record") for i in range(6)]
    return data, secs, strides


def rq(acc, m, sh, relu):
    """RNE requant of the canonical lane (same arithmetic as the harness gen_case.requant)."""
    prod = acc * m
    neg = prod < 0
    mag = -prod if neg else prod
    q = mag >> sh
    if sh > 0:
        rem = mag & ((1 << sh) - 1)
        half = 1 << (sh - 1)
        if rem > half or (rem == half and (q & 1)):
            q += 1
    r = -q if neg else q
    if relu and r < 0:
        return 0
    return max(-128, min(127, r))


def s32(v):
    v &= 0xFFFFFFFF
    return v - (1 << 32) if v & 0x80000000 else v


def node_expectation(cmd):
    """(pixels, live, fmt, 384-bit expected drain payload) of one command record."""
    desc = bits(cmd, 2555, 2221)
    pixels = bits(desc, 224, 216)
    mask = bits(desc, 238, 227)
    fmt = bits(desc, 226, 225)
    lanes = 0
    live = 0
    for l in range(12):
        if not (mask >> l) & 1:
            continue
        live += 1
        bias = s32(bits(cmd, 2556 + 32 * l + 31, 2556 + 32 * l))
        m = bits(cmd, 2940 + 24 * l + 23, 2940 + 24 * l)
        sh = bits(cmd, 3228 + 6 * l + 5, 3228 + 6 * l)
        relu = bits(cmd, 3300 + l, 3300 + l)
        val = bias if fmt == 1 else rq(bias, m, sh, relu)
        lanes |= (val & 0xFFFFFFFF) << (32 * l)
    return pixels, live, fmt, lanes


def head_expectation(cmd, meta, node):
    """128-bit expectation of the skeleton head record of a HEAD node (see the module docstring)."""
    desc = bits(cmd, 2555, 2221)
    channels = bits(desc, 87, 72)
    ch_base = bits(desc, 103, 88)
    tile_h = bits(desc, 183, 168)
    tile_w = bits(desc, 199, 184)
    pixels, live, fmt, _ = node_expectation(cmd)
    live_ch = min(12, max(0, channels - ch_base))
    if live_ch != live:
        fail("node %d: live lanes from the channel fields (%d) differ from the lane mask (%d)" % (node, live_ch, live))
    words = pixels * live
    beats = (words + 7) // 8
    model = bits(meta, 47, 40)
    flags = bits(meta, 79, 72)
    dtype = 1 if fmt == 1 else 0
    return (channels | (tile_h << 16) | (tile_w << 32) | ((beats * 32) << 64) | (node << 96) |
            (model << 104) | (flags << 112) | (dtype << 120))


def table_entry(d, position, nxt):
    """Descriptor d moved to table position `position`: no dependencies, param_idx = position,
    next_node = nxt, CRC-8 fixed (the engine TB tables are not the real program order)."""
    d = put(d, 93, 86, 0xFF)
    d = put(d, 85, 78, 0xFF)
    d = put(d, 76, 69, position)
    d = put(d, 15, 8, nxt)
    return put(d, 7, 0, crc8_120(d))


def write_lines(path, values, width_bits):
    nd = (width_bits + 3) // 4
    with open(path, "w", encoding="ascii") as f:
        for v in values:
            f.write("%0*x\n" % (nd, v))


def main():
    ap = argparse.ArgumentParser(description="Vectors of tb_eits_p10_engine.v from the generator outputs.")
    ap.add_argument("--program-bundle", required=True)
    ap.add_argument("--records-bundle", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)

    desc, par = read_program(args.program_bundle)
    rec, secs, strides = read_records(args.records_bundle)

    # --- record bundle beats
    beats = [rec[i:i + 32][::-1].hex() for i in range(0, len(rec), 32)]
    with open(os.path.join(args.out, "bundle.hex256"), "w", encoding="ascii") as f:
        f.write("\n".join(beats) + "\n")
    meta_off, meta_len = secs[5]
    meta_stride = strides[5]
    head0 = bytearray(rec)
    op_byte = meta_off + 0 * meta_stride + 7            # META bits 63:56 of node 0
    if head0[op_byte] != 0:
        fail("node 0 META op is %d, expected CONV (0)" % head0[op_byte])
    head0[op_byte] = 6                                  # HEAD
    with open(os.path.join(args.out, "bundle_head0.hex256"), "w", encoding="ascii") as f:
        f.write("\n".join(bytes(head0)[i:i + 32][::-1].hex() for i in range(0, len(head0), 32)) + "\n")

    # --- descriptors / parameter rows
    write_lines(os.path.join(args.out, "desc.hex"), desc, 128)
    write_lines(os.path.join(args.out, "param.hex"), par, 128)
    one = put(desc[0], 15, 8, 0xFF)
    one = put(one, 7, 0, crc8_120(one))
    write_lines(os.path.join(args.out, "desc_one.hex"), [one], 128)

    # --- mixed chain
    cdesc = []
    cpar = []
    for i, n in enumerate(CHAIN):
        d = desc[n]
        if bits(d, 127, 120) != n:
            fail("descriptor %d carries node id %d" % (n, bits(d, 127, 120)))
        if bits(d, 111, 108) != CHAIN_OPS[n]:
            fail("node %d has op %d, the chain assumes %d" % (n, bits(d, 111, 108), CHAIN_OPS[n]))
        # no dependencies, param_idx = table position (the parameter row is read by
        # node position or by param_idx)
        d = table_entry(d, i, 0xFF if i == len(CHAIN) - 1 else i + 1)
        cdesc.append(d)
        cpar.append(par[n])
    write_lines(os.path.join(args.out, "chain_desc.hex"), cdesc, 128)
    write_lines(os.path.join(args.out, "chain_param.hex"), cpar, 128)
    write_lines(os.path.join(args.out, "chain_n.hex"), [len(CHAIN)], 32)

    # --- one-node tables of real nodes (DENSE, SPIKE, HEAD S32)
    for n in ONE_NODES:
        d = desc[n]
        if bits(d, 127, 120) != n:
            fail("descriptor %d carries node id %d" % (n, bits(d, 127, 120)))
        write_lines(os.path.join(args.out, "desc_n%02d.hex" % n), [table_entry(d, 0, 0xFF)], 128)
        write_lines(os.path.join(args.out, "param_n%02d.hex" % n), [par[n]], 128)

    # --- per node expectations from the CMD records
    cmd_off, cmd_len = secs[0]
    cmd_stride = strides[0]
    exp_node = []
    exp_rq = []
    exp_head = []
    for n in range(NODE_COUNT):
        cmd = int.from_bytes(rec[cmd_off + n * cmd_stride:cmd_off + (n + 1) * cmd_stride], "little")
        meta = int.from_bytes(rec[meta_off + n * meta_stride:meta_off + (n + 1) * meta_stride], "little")
        applicable = bits(meta, 72, 72)                 # META flags bit0 = cmd_applicable
        pixels, live, fmt, lanes = node_expectation(cmd)
        exp_node.append((pixels & 0x1FF) | (live << 12) | (fmt << 17) | (applicable << 19))
        exp_rq.append(lanes)
        exp_head.append(head_expectation(cmd, meta, n) if applicable else 0)
    write_lines(os.path.join(args.out, "exp_node.hex"), exp_node, 32)
    write_lines(os.path.join(args.out, "exp_rq.hex"), exp_rq, 384)
    write_lines(os.path.join(args.out, "exp_head.hex"), exp_head, 128)
    sys.stdout.write("gen_engine_vectors: PASS wrote %s (%d beats, %d descriptors, chain %d)\n" %
                     (args.out, len(beats), len(desc), len(CHAIN)))


if __name__ == "__main__":
    main()
