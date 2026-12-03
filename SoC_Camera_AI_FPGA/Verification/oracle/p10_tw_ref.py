#!/usr/bin/env python3
"""p10_tw_ref.py - INDEPENDENT reference and vector generator for the P10 tensor writer + head writer
(block TW, RTL Plan P12-06, Verification Plan VM-17 / VM-13, work package WP3).

Written from the Phase-12 contract (S3.4, S3.5, S5.1, S5.5, S8), Spec D.8 / CR-P0-09 (head record v2),
the store protocol of the canonical eits_output_store and the golden tensors only.  No DUT source and
no author tool/testbench was read.  Python 3.9, standard library only; run with python3 -B.

What it provides
  node table      from the program map written by firmware/target/ae350_smoke/tools/gen_p10_program.py
                  (C/H/W/G/dst_page/op/profile per node; shapes cross-checked against the golden manifest)
  tile grid       S5.1: th_max = 1 for OCR else 8, tw_max = 16, raster tiles, group inner, K/G/T untouched
  S8 writer       S5.5: element (c,y,x) -> dst_base + c*H*W + y*W + x; per (lane, tile row) one segment of tw bytes,
                  1 beat (mask = tw bytes at o = A & 31) or 2 beats when o + tw > 32
  head records    Spec D.8 v2: 32 B header (explicit byte offsets of the Spec table), payload padded with zeros to a
                  multiple of 32 B, CRC-32 (zlib.crc32 = IEEE reflected 0xEDB88320) over the padded payload, element
                  order pixel raster x lane, S32 little endian, ACK = 32 + padded length
  vectors         hex files read by the testbenches (+VECDIR)
  self checks     (1) node/tile/command table == package generator gen_p10_records.iter_commands (3,939 commands),
                  descriptor fields mask/pixels/tw/th/tx/ty/channel_base of every command == the real command words,
                  (2) the reference S8 beats reproduce the golden tensor of every conv node byte for byte, each byte
                  exactly once, (3) the head records reassemble to the golden S32 heads (firmware-style parser:
                  magic, version, CRC, FIRST/LAST, sum(byte_len) == 4*C*H*W, no overlap) and equal the independent
                  firmware-side stream generator fw3_head_stream.py, (4) every command descriptor satisfies the
                  geometry rules of the output store claim (so the testbench never claims an illegal geometry).

Command line
  p10_tw_ref.py gen --out DIR --gen-dir PROGDIR --set NAME[,NAME...] [--seed N] [--case case00] [--nodes SPEC]
        sets (testbench eits_p10_tensor_writer):  s8real  headreal  align  edge  rand:N  pair  headrand:N  hwreal  hwrand:N
        --nodes SPEC   restrict s8real/headreal to node ids/ranges (e.g. 12-30,47-59) or model names
  p10_tw_ref.py selfcheck --gen-dir PROGDIR            the self checks only (no vectors)
  p10_tw_ref.py checkring --vec DIR --dump FILE        reassemble a ring dump written by the testbench (record per line)
Exit: 0 ok, 1 FAIL, 3 BLOCKED (golden data missing for a set that needs them).

File formats (all $readmemh words, little-endian bit order; the same constants are repeated in the testbenches)
  segs.hex word0   [31:0] 0x54575631  [63:32] nseg  [95:64] ncmd_total
  segs.hex word k  [1:0] kind (0 S8, 1 HEAD)  [2] cov_all  [15:8] node  [23:16] model  [39:24] frame_id  [55:40] C
                   [71:56] H  [87:72] W  [119:88] dst_base  [151:120] first_cmd  [183:152] ncmd  [215:184] stim_beats
                   [247:216] rec_beats  [255:248] 0xA5
  cmds.hex         [15:0] ty [31:16] tx [43:32] mask [52:44] pixels [56:53] th [61:57] tw [65:62] group [73:66] hflags
                   [105:74] exp_beats (S8: W0 beats, HEAD: W1 beats incl. head) [137:106] exp_useful [153:138] idx
                   [185:154] exp_cyc (single-shadow-bank flush model, S8) [186] stall_free  [255:248] 0xA5
  seg<k>_stim.hex  S8: memory image beats (index (dst_base-0x10000000)>>5 ...) holding the golden node output;
                   HEAD: raw CHW S32 tensor beats from beat 0
  seg<k>_cov.hex   32-bit mask per stim beat: bytes that must be written (only when cov_all = 0)
  seg<k>_rec.hex   HEAD: expected ring records back to back (32 B header beat + padded payload beats)
  hw_*.hex         standalone head writer vectors (see make_hw_vectors)
"""
import argparse
import json
import os
import random
import struct
import sys
import zlib

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_ROOT = os.path.normpath(os.path.join(HERE, "..", ".."))

HEAP_BASE = 0x10000000        # Spec D.2 memory map: tensor heap
RING_BASE = 0x10300000        # Spec D.2: output ring (1 MiB)
RING_SIZE = 0x100000
LANES = 12
MAX_PAYLOAD = 6144
MAGIC_HEAD = 0x45484452       # Spec D.8: 'EHDR' as a u32, stored little endian
SEGS_MAGIC = 0x54575631
CMD_MAGIC8 = 0xA5

# ----------------------------------------------------------------------------- tiny helpers


def pad32(n):
    return (n + 31) & ~31


def popcount(x):
    return bin(x).count("1")


def prefix_mask(n):
    return (1 << max(0, min(12, n))) - 1


def live_lanes(C, g):
    return max(0, min(LANES, C - LANES * g))


def groups_of(C):
    return (C + LANES - 1) // LANES


def hexline(data, width_bytes=32):
    """little-endian bytes -> one $readmemh line (most significant byte first)."""
    return bytes(reversed(bytes(data).ljust(width_bytes, b"\0")[:width_bytes])).hex()


def beats_of_bytes(data):
    data = bytes(data)
    n = (len(data) + 31) // 32
    data = data + b"\0" * (n * 32 - len(data))
    return [hexline(data[32 * i:32 * i + 32]) for i in range(n)]


def pack_word(fields, width=256):
    """fields: list of (lo, nbits, value)."""
    w = 0
    for lo, nb, v in fields:
        if v < 0 or v >= (1 << nb):
            raise ValueError("field value %r does not fit %d bits at %d" % (v, nb, lo))
        w |= v << lo
    return "%0*x" % (width // 4, w)


class Fail(Exception):
    pass


def need(cond, msg):
    if not cond:
        raise Fail(msg)


# ----------------------------------------------------------------------------- node table / tile grid (S5.1)


def load_nodes(map_path):
    m = json.load(open(map_path))
    out = []
    for n in m["nodes"]:
        writer = n["op"] in (0, 5, 6)             # conv2d, spike projection (DENSE-S1), HEAD
        kind = None
        if writer:
            kind = {0: "DENSE", 1: "DW", 2: "STEM", 3: "OCR"}[n["profile"]]
        out.append(dict(id=n["id"], model=n["model"], mi=n["model_index"], name=n["name"], op=n["op"],
                        prof=n["profile"], kind=kind, writer=writer, head=(n["op"] == 6), C=n["C"], H=n["H"],
                        W=n["W"], G=n["G"], K=n["K"], page=n["dst_page"], tensor_bytes=n.get("tensor_bytes")))
    need(len(out) == 84, "program map has %d nodes" % len(out))
    return out


MODEL_ID = {"coarse": 0, "helmet": 1, "plate": 2, "ocr": 3}


def tile_grid(kind, H, W):
    """S5.1: th_max = 1 for OCR else 8, tw_max = 16; tile (iy,ix): ty = iy*th_max, tx = 16*ix,
    th = min(th_max, H-ty), tw = min(16, W-tx); raster order (iy outer, ix inner)."""
    th_max = 1 if kind == "OCR" else 8
    tiles = []
    for ty in range(0, H, th_max):
        for tx in range(0, W, 16):
            tiles.append((ty, tx, min(th_max, H - ty), min(16, W - tx)))
    return tiles


def node_commands(node):
    """Commands of a conv-like node in issue order: tile raster, group inner (S5.1)."""
    cmds = []
    tiles = tile_grid(node["kind"], node["H"], node["W"])
    G = groups_of(node["C"])
    need(G == node["G"], "node %d: G=%d from C=%d, program says %d" % (node["id"], G, node["C"], node["G"]))
    n = len(tiles) * G
    idx = 0
    for ti, (ty, tx, th, tw) in enumerate(tiles):
        for g in range(G):
            live = live_lanes(node["C"], g)
            cmds.append(dict(idx=idx, ti=ti, g=g, ty=ty, tx=tx, th=th, tw=tw, pixels=th * tw, live=live,
                             mask=prefix_mask(live)))
            idx += 1
    for c in cmds:
        c["hflags"] = (2 if c["idx"] == 0 else 0) | (1 if c["idx"] == n - 1 else 0)
    return cmds


# ----------------------------------------------------------------------------- S8 writer expectations (S5.5)


def seg_list(base, C, H, W, c):
    """The row segments of one command: list of (lane, yy, A, n, beats[(beat_addr, mask)])."""
    out = []
    for l in range(c["live"]):
        ch = LANES * c["g"] + l
        for yy in range(c["th"]):
            A = base + ch * H * W + (c["ty"] + yy) * W + c["tx"]
            n = c["tw"]
            o = A & 31
            if o + n <= 32:
                bts = [(A & ~31, ((1 << n) - 1) << o)]
            else:
                bts = [(A & ~31, (0xFFFFFFFF >> o) << o), ((A & ~31) + 32, (1 << (o + n - 32)) - 1)]
            out.append((l, yy, A, n, bts))
    return out


def cmd_beat_count(base, C, H, W, c):
    return sum(len(s[4]) for s in seg_list(base, C, H, W, c))


def flush_model(base, C, H, W, c, t0=3):
    """Cycle model of the architecture S3.4 mandates (rows copied into ONE shadow bank when complete and the bank is free;
    the bank is flushed at 1 beat per cycle while the next row drains at 1 pixel per cycle).  Returns (end, stall_free):
    end = cycle at which the flush of the last row ends, counted from the accept (t0 = latency of the first drain
    response), stall_free = no row needs more flush cycles (+1 for the start of the flush) than the next row needs drain cycles
    (then the drain must run at 1 pixel/cycle)."""
    rows = {}
    for (l, yy, A, n, bts) in seg_list(base, C, H, W, c):
        rows[yy] = rows.get(yy, 0) + len(bts)
    b = [rows[y] for y in range(c["th"])]
    shift = 0
    free = 0
    end = 0
    for r in range(c["th"]):
        arr = t0 + (r + 1) * c["tw"] - 1 + shift
        cp = max(arr + 1, free)
        shift += cp - (arr + 1)
        free = cp + b[r]
        end = free
    sf = all(b[r] + 1 <= c["tw"] for r in range(c["th"] - 1))        # one cycle of flush start latency is tolerated
    return end, sf


def lastrow_beats(base, C, H, W, c):
    return sum(len(s[4]) for s in seg_list(base, C, H, W, c) if s[1] == c["th"] - 1)


def apply_command(img, covcnt, base, C, H, W, c, tensor, img_start):
    """Apply the reference beats of a command to a byte image: image byte j is DDR address img_start + j;
    the data of segment byte i is the tensor element (ch, ty+yy, tx+i); covcnt counts the writes per byte."""
    for l, yy, A, n, bts in seg_list(base, C, H, W, c):
        ch = LANES * c["g"] + l
        row0 = (ch * H + c["ty"] + yy) * W + c["tx"]
        seg = tensor[row0:row0 + n]
        i = 0
        for (ba, mk) in bts:
            for b in range(32):
                if (mk >> b) & 1:
                    a = ba + b - img_start
                    img[a] = seg[i]
                    covcnt[a] += 1
                    i += 1
        need(i == n, "segment bytes %d != %d" % (i, n))


# ----------------------------------------------------------------------------- head records (Spec D.8 v2)


def head_header(model, flags, frame, node, group, C, H, W, byte_len, tile_y, tile_x, crc):
    h = bytearray(32)
    h[0:4] = MAGIC_HEAD.to_bytes(4, "little")             # bytes 0..3 magic
    h[4] = 2                                              # version
    h[5] = model & 0xFF                                   # model = JOB_DESC[9:8]
    h[6] = 1                                              # dtype: S32 raw (S9 #7)
    h[7] = flags & 0x03                                   # bit0 LAST, bit1 FIRST, bits 7:2 = 0
    h[8:12] = (frame & 0xFFFF).to_bytes(4, "little")      # frame_id zero extended
    h[12] = node & 0xFF
    h[13] = group & 0xFF
    h[14:16] = C.to_bytes(2, "little")
    h[16:18] = H.to_bytes(2, "little")
    h[18:20] = W.to_bytes(2, "little")
    h[20:24] = byte_len.to_bytes(4, "little")
    h[24:26] = tile_y.to_bytes(2, "little")
    h[26:28] = tile_x.to_bytes(2, "little")
    h[28:32] = crc.to_bytes(4, "little")
    return bytes(h)


def head_payload(words, C, H, W, c):
    """Element order of Spec D.8: pixels in raster order of the tile, per pixel the lanes 0..lanes-1, S32 LE.
    words: raw CHW S32 tensor bytes."""
    out = bytearray()
    for p in range(c["pixels"]):
        yy, xx = divmod(p, c["tw"])
        for l in range(c["live"]):
            ch = LANES * c["g"] + l
            off = ((ch * H + c["ty"] + yy) * W + c["tx"] + xx) * 4
            out += words[off:off + 4]
    return bytes(out)


def build_record(model, node, frame, C, H, W, c, words):
    payload = head_payload(words, C, H, W, c)
    byte_len = len(payload)
    need(byte_len == c["pixels"] * c["live"] * 4, "byte_len")
    padded = payload + b"\0" * (pad32(byte_len) - byte_len)
    crc = zlib.crc32(padded) & 0xFFFFFFFF
    head = head_header(model, c["hflags"], frame, node, c["g"], C, H, W, byte_len, c["ty"], c["tx"], crc)
    return head + padded, byte_len, padded, crc


def parse_records(blob, expect_len=None):
    """Firmware-style parser: returns list of dicts; raises Fail on a malformed record."""
    recs = []
    off = 0
    while off < len(blob):
        need(off + 32 <= len(blob), "truncated head at %d" % off)
        h = blob[off:off + 32]
        need(int.from_bytes(h[0:4], "little") == MAGIC_HEAD, "bad magic at %d" % off)
        r = dict(version=h[4], model=h[5], dtype=h[6], flags=h[7], frame=int.from_bytes(h[8:12], "little"),
                 node=h[12], group=h[13], C=int.from_bytes(h[14:16], "little"), H=int.from_bytes(h[16:18], "little"),
                 W=int.from_bytes(h[18:20], "little"), byte_len=int.from_bytes(h[20:24], "little"),
                 tile_y=int.from_bytes(h[24:26], "little"), tile_x=int.from_bytes(h[26:28], "little"),
                 crc=int.from_bytes(h[28:32], "little"))
        need(r["version"] == 2 and r["dtype"] == 1 and (r["flags"] & 0xFC) == 0, "bad version/dtype/flags at %d" % off)
        need(1 <= r["byte_len"] <= MAX_PAYLOAD, "bad byte_len %d" % r["byte_len"])
        plen = pad32(r["byte_len"])
        need(off + 32 + plen <= len(blob), "truncated payload at %d" % off)
        pay = blob[off + 32:off + 32 + plen]
        need(zlib.crc32(pay) & 0xFFFFFFFF == r["crc"], "CRC mismatch at %d" % off)
        need(pay[r["byte_len"]:] == b"\0" * (plen - r["byte_len"]), "non-zero padding at %d" % off)
        r["payload"] = pay[:r["byte_len"]]
        r["total"] = 32 + plen
        recs.append(r)
        off += 32 + plen
    return recs


def reassemble(recs):
    """Firmware-style reassembly of the records of ONE head into a CHW S32 byte image."""
    need(recs, "no records")
    C, H, W = recs[0]["C"], recs[0]["H"], recs[0]["W"]
    img = bytearray(4 * C * H * W)
    seen = bytearray(C * H * W)
    tot = 0
    for r in recs:
        need((r["C"], r["H"], r["W"]) == (C, H, W), "C/H/W differ between fragments")
        lanes = min(LANES, C - LANES * r["group"])
        need(lanes > 0, "group beyond C")
        tw = min(16, W - r["tile_x"])
        need(tw > 0 and r["tile_y"] < H, "tile outside the plane")
        need(r["byte_len"] % (4 * lanes * tw) == 0, "byte_len not a whole number of tile rows")
        rows = r["byte_len"] // (4 * lanes * tw)
        need(r["tile_y"] + rows <= H, "tile rows beyond H")
        tot += r["byte_len"]
        n = r["byte_len"] // 4
        for p in range(n // lanes):
            yy, xx = divmod(p, tw)
            for l in range(lanes):
                ch = LANES * r["group"] + l
                e = (ch * H + r["tile_y"] + yy) * W + r["tile_x"] + xx
                need(not seen[e], "overlapping fragments at element %d" % e)
                seen[e] = 1
                src = (p * lanes + l) * 4
                img[4 * e:4 * e + 4] = r["payload"][src:src + 4]
    need(tot == 4 * C * H * W, "sum(byte_len)=%d != 4*C*H*W=%d" % (tot, 4 * C * H * W))
    need(sum(seen) == C * H * W, "incomplete coverage")
    first = sum(1 for r in recs if r["flags"] & 2)
    last = sum(1 for r in recs if r["flags"] & 1)
    need(first == 1 and last == 1, "FIRST/LAST count %d/%d" % (first, last))
    return bytes(img), (C, H, W)


# ----------------------------------------------------------------------------- store claim geometry (RTL of the canonical store)


def claim_geometry_ok(C, H, W, c):
    """Mirror of the geometry rules the real eits_output_store applies at TILE_CLAIM (read from the canonical RTL):
    legal means the testbench claim is accepted."""
    base = LANES * c["g"]
    rem = C - base
    live = 12 if rem >= 12 else rem
    return (1 <= C <= 128 and base % 12 == 0 and base <= 120 and base < C and c["mask"] == prefix_mask(live)
            and H >= 1 and W >= 1 and H * W <= 61440 and 1 <= c["th"] <= 8 and 1 <= c["tw"] <= 16
            and c["ty"] + c["th"] <= H and c["tx"] + c["tw"] <= W and 1 <= c["pixels"] <= 128
            and c["th"] * c["tw"] == c["pixels"] and c["ty"] * W + c["tx"] < H * W)


# ----------------------------------------------------------------------------- golden access


class GoldenMissing(Exception):
    pass


def open_golden(root):
    sys.path.insert(0, os.path.join(root, "Verification", "analysis"))
    try:
        import golden_io as gio
    except Exception as e:                       # pragma: no cover
        raise GoldenMissing("golden_io import failed: %s" % e)
    try:
        return gio.Golden()
    except Exception as e:
        raise GoldenMissing(str(e))


# ----------------------------------------------------------------------------- segment containers


class Seg:
    def __init__(self, kind, node, model, frame, C, H, W, base, cmds, stim, cov_all=True, cov=None, rec=None, label=""):
        self.kind = kind
        self.node = node
        self.model = model
        self.frame = frame
        self.C, self.H, self.W = C, H, W
        self.base = base
        self.cmds = cmds
        self.stim = stim          # kind 0: image bytes starting at beat (base - HEAP_BASE) >> 5 ; kind 1: raw tensor
        self.cov_all = cov_all
        self.cov = cov
        self.rec = rec            # HEAD: concatenated expected records
        self.label = label


def s8_exp_beats(seg, c):
    return cmd_beat_count(seg.base, seg.C, seg.H, seg.W, c)


def head_exp_beats(c):
    return 1 + (pad32(c["pixels"] * c["live"] * 4) // 32)


def make_s8_seg(node_id, model, frame, C, H, W, base, cmds, tensor, label, cov_all=True):
    """tensor: raw CHW S8 bytes.  The stimulus image is the memory image of the tensor region."""
    need(len(tensor) == C * H * W, "tensor size")
    off = base & 31
    img = bytearray(off) + bytearray(tensor)
    cov = None
    if not cov_all:
        covcnt = bytearray(len(img))
        scratch = bytearray(len(img))
        for c in cmds:
            apply_command(scratch, covcnt, base, C, H, W, c, tensor, base - off)
        cov = covcnt
    return Seg(0, node_id, model, frame, C, H, W, base, cmds, bytes(img), cov_all, cov, None, label)


def make_head_seg(node_id, model, frame, C, H, W, cmds, words, label):
    recs = bytearray()
    for c in cmds:
        rec, _, _, _ = build_record(model, node_id, frame, C, H, W, c, words)
        recs += rec
    return Seg(1, node_id, model, frame, C, H, W, HEAP_BASE, cmds, bytes(words), True, None, bytes(recs), label)


# ----------------------------------------------------------------------------- sets


def parse_nodes_spec(spec, nodes):
    if not spec:
        return None
    ids = set()
    for part in spec.split(","):
        part = part.strip()
        if part in MODEL_ID:
            ids |= {n["id"] for n in nodes if n["model"] == part}
        elif "-" in part:
            a, b = part.split("-")
            ids |= set(range(int(a), int(b) + 1))
        else:
            ids.add(int(part))
    return ids


def set_s8real(nodes, gold, case, spec):
    sel = parse_nodes_spec(spec, nodes)
    segs = []
    for n in nodes:
        if not (n["writer"] and not n["head"]):
            continue
        if sel is not None and n["id"] not in sel:
            continue
        t = gold.node_output(n["model"], case, n["mi"])
        need(tuple(t.shape) == (n["C"], n["H"], n["W"]), "golden shape of node %d" % n["id"])
        cmds = node_commands(n)
        base = HEAP_BASE + 4096 * n["page"]
        segs.append(make_s8_seg(n["id"], MODEL_ID[n["model"]], 0x100 + n["id"], n["C"], n["H"], n["W"], base, cmds,
                                bytes(t.data), "s8real node %d %s/%s" % (n["id"], n["model"], n["name"])))
    return segs


def set_headreal(nodes, gold, case, spec):
    sel = parse_nodes_spec(spec, nodes)
    segs = []
    for n in nodes:
        if not n["head"]:
            continue
        if sel is not None and n["id"] not in sel:
            continue
        t = gold.node_output(n["model"], case, n["mi"])
        need(t.dtype == "<i4" and tuple(t.shape) == (n["C"], n["H"], n["W"]), "golden head shape node %d" % n["id"])
        cmds = node_commands(n)
        segs.append(make_head_seg(n["id"], MODEL_ID[n["model"]], 0x200 + n["id"], n["C"], n["H"], n["W"], cmds,
                                  bytes(t.data), "headreal node %d %s/%s" % (n["id"], n["model"], n["name"])))
    return segs


def rnd_tensor(rng, nbytes):
    return bytes(rng.getrandbits(8) for _ in range(nbytes))


def rnd_s32(rng, n):
    return b"".join(struct.pack("<I", rng.getrandbits(32)) for _ in range(n))


def set_align(rng):
    """Directed alignment sweep (S3.4 test plan: W not a multiple of 32, tw 1..16, plane bases with H*W mod 32 in
    {0,1,4,8,16}).  Segment 1: one command per pair (o, tw) with o = first byte address & 31 in 0..31 and tw 1..16 (one
    private row each, so that every byte is written once), C = 12 lanes of a plane with H*W = 511*48 (mod 32 = 16: the
    lanes alternate between o and o+16).  Further segments: full grids over planes with H*W mod 32 = 0, 1, 4, 8, 16, 17
    ... and a last group with one lane."""
    segs = []
    C, W, H = 12, 48, 512
    base = HEAP_BASE + 0x40000
    cmds = []
    seen = set()
    for k in range(512):
        o, tw = k % 32, 1 + k // 32
        ty = k
        # lane 0 address = base + ty*W + tx; make (address & 31) == o
        tx = (o - ((base + ty * W) & 31)) & 31
        need(tx + tw <= W, "align tile outside the plane")
        cmds.append(dict(idx=k, ti=0, g=0, ty=ty, tx=tx, th=1, tw=tw, pixels=tw, live=12, mask=prefix_mask(12), hflags=0))
        seen.add((o, tw))
    need(len(seen) == 512, "align sweep must cover every (offset, tw) pair")
    segs.append(make_s8_seg(0xA0, 0, 0xA0, C, H, W, base, cmds, rnd_tensor(rng, C * H * W),
                            "align sweep: every (offset 0..31, tw 1..16), plane 512x48", cov_all=False))
    for (H, W) in ((8, 20), (9, 16), (5, 13), (6, 6), (12, 20), (7, 9), (4, 8), (3, 11), (2, 17), (8, 31), (17, 33), (13, 7)):
        C = 25
        node = dict(kind="DENSE", H=H, W=W, C=C, G=groups_of(C), id=0xA1)
        cmds = node_commands(node)
        segs.append(make_s8_seg(0xA1, 0, 0xA1, C, H, W, HEAP_BASE + 0x60000 + 32 * (H + W), cmds,
                                rnd_tensor(rng, C * H * W), "align plane %dx%d mod32=%d" % (H, W, (H * W) % 32)))
    return segs


def set_edge(rng):
    """Directed geometry corners: single pixel, 1x16, 8x1, 8x16, edge tiles, all masks of the real program and
    the boundary masks 0x001/0x007/0x0FF/0x3FF/0xFFF, high groups, full-plane tiles, W < 16, H*W near the limit."""
    segs = []

    def seg(label, C, H, W, tiles, groups=None, base=HEAP_BASE + 0x1000, cov_all=False):
        cmds = []
        idx = 0
        for (ty, tx, th, tw) in tiles:
            for g in (groups if groups is not None else range(groups_of(C))):
                live = live_lanes(C, g)
                if live <= 0:
                    continue
                cmds.append(dict(idx=idx, ti=0, g=g, ty=ty, tx=tx, th=th, tw=tw, pixels=th * tw, live=live,
                                 mask=prefix_mask(live), hflags=0))
                idx += 1
        segs.append(make_s8_seg(0xB0 + len(segs), 0, 0xB0 + len(segs), C, H, W, base, cmds,
                                rnd_tensor(rng, C * H * W), label, cov_all=cov_all))

    seg("edge 1x1 plane", 3, 1, 1, [(0, 0, 1, 1)])
    seg("edge single pixel tiles", 13, 20, 20, [(0, 0, 1, 1), (19, 19, 1, 1), (7, 3, 1, 1)])
    seg("edge 1x16 row", 36, 3, 40, [(0, 0, 1, 16), (1, 16, 1, 16), (2, 24, 1, 8), (2, 32, 1, 8)])
    seg("edge 8x1 column", 10, 16, 9, [(0, 8, 8, 1), (8, 0, 8, 1), (3, 5, 5, 1)])
    seg("edge 8x16 full", 128, 8, 16, [(0, 0, 8, 16)], base=HEAP_BASE + 0x2000)
    seg("edge W<16 whole plane", 11, 8, 5, [(0, 0, 8, 5)])
    seg("edge odd planes", 25, 17, 33, [(0, 0, 8, 16), (8, 16, 8, 16), (16, 32, 1, 1), (0, 16, 8, 15), (0, 31, 8, 2), (16, 0, 1, 16), (16, 16, 1, 16)])
    seg("edge C=128 all groups 12x20", 128, 12, 20, [(0, 0, 8, 16), (8, 16, 4, 4), (0, 16, 8, 4), (8, 0, 4, 16)])
    seg("edge high group big plane", 24, 192, 320, [(184, 304, 8, 16), (0, 0, 8, 16), (96, 160, 8, 16)],
        base=HEAP_BASE, cov_all=False)
    return segs


def set_rand(rng, nseg):
    """Random legal segments: random C/H/W, random tile shapes, random subset of (tile, group) in random order."""
    segs = []
    for k in range(nseg):
        C = rng.choice([1, 2, 3, 5, 8, 10, 11, 12, 13, 24, 25, 36, 48, 64, 96, 100, 127, 128, rng.randint(1, 128)])
        while True:
            H = rng.choice([1, 2, 3, 4, 7, 8, 9, 12, 16, 17, 24, 31, 48, rng.randint(1, 64)])
            W = rng.choice([1, 2, 5, 8, 12, 15, 16, 17, 20, 24, 31, 32, 33, 40, 47, 64, rng.randint(1, 100)])
            if H * W <= 61440 and C * H * W <= 700000:
                break
        thm = rng.randint(1, 8)
        twm = rng.randint(1, 16)
        tiles = []
        for ty in range(0, H, thm):
            for tx in range(0, W, twm):
                tiles.append((ty, tx, min(thm, H - ty), min(twm, W - tx)))
        G = groups_of(C)
        allc = [(t, g) for t in tiles for g in range(G)]
        rng.shuffle(allc)
        take = max(1, min(len(allc), rng.randint(1, 40)))
        allc = allc[:take]
        cmds = []
        for i, ((ty, tx, th, tw), g) in enumerate(allc):
            live = live_lanes(C, g)
            cmds.append(dict(idx=i, ti=0, g=g, ty=ty, tx=tx, th=th, tw=tw, pixels=th * tw, live=live,
                             mask=prefix_mask(live), hflags=0))
        base = HEAP_BASE + 32 * rng.randint(0, 16384)
        if base + C * H * W + 64 > HEAP_BASE + 0x200000:
            base = HEAP_BASE + 32 * rng.randint(0, 64)
        segs.append(make_s8_seg(0xC0 + (k & 0x3F), rng.randint(0, 3), 0xC000 + k, C, H, W, base, cmds,
                                rnd_tensor(rng, C * H * W), "rand %d C=%d %dx%d tiles %dx%d cmds %d" %
                                (k, C, H, W, thm, twm, len(cmds)), cov_all=False))
    return segs


def set_pair(rng):
    """Consecutive segments with the same (H,W), same H / other W, same W / other H, same H*W / other (H,W) and
    back to the first - the (H,W) cache of the writer must follow every change."""
    segs = []
    shapes = [(12, 20), (12, 20), (12, 24), (10, 24), (20, 12), (24, 10), (12, 20), (8, 30), (30, 8), (12, 20),
              (1, 240), (240, 1), (16, 15), (15, 16)]
    for k, (H, W) in enumerate(shapes):
        C = 36
        node = dict(kind="DENSE", H=H, W=W, C=C, G=groups_of(C), id=0xD0)
        cmds = node_commands(node)
        cmds = cmds[:6] + cmds[-3:] if len(cmds) > 9 else cmds
        for i, c in enumerate(cmds):
            c["idx"] = i
        segs.append(make_s8_seg(0xD0 + k, 1, 0xD000 + k, C, H, W, HEAP_BASE + 0x80000, cmds,
                                rnd_tensor(rng, C * H * W), "pair %dx%d" % (H, W), cov_all=False))
    return segs


def set_headrand(rng, nseg):
    segs = []
    shapes = [(1, 1, 1), (3, 1, 1), (12, 8, 16), (13, 9, 33), (24, 17, 17), (25, 3, 40), (36, 1, 40), (5, 20, 2),
              (11, 8, 15), (12, 16, 32), (7, 7, 47), (30, 25, 5), (128, 2, 20), (10, 16, 24), (1, 8, 16), (12, 1, 1)]
    for k in range(nseg):
        if k < len(shapes):
            C, H, W = shapes[k]
        else:
            C = rng.randint(1, 60)
            H = rng.randint(1, 20)
            W = rng.randint(1, 50)
        node = dict(kind="DENSE", H=H, W=W, C=C, G=groups_of(C), id=0xE0)
        cmds = node_commands(node)
        if k % 3 == 2 and len(cmds) > 3:                 # arbitrary fragment order, FIRST/LAST by issue order
            rng.shuffle(cmds)
            for i, c in enumerate(cmds):
                c["idx"] = i
                c["hflags"] = (2 if i == 0 else 0) | (1 if i == len(cmds) - 1 else 0)
        segs.append(make_head_seg(0xE0 + (k & 0x1F), rng.randint(0, 3), 0xE000 + k, C, H, W, cmds,
                                  rnd_s32(rng, C * H * W), "headrand %d C=%d %dx%d cmds %d" % (k, C, H, W, len(cmds))))
    return segs


# ----------------------------------------------------------------------------- vector writer


def write_vectors(outdir, segs):
    os.makedirs(outdir, exist_ok=True)
    cmd_words = []
    seg_words = []
    first = 0
    for k, s in enumerate(segs):
        for c in s.cmds:
            if s.kind == 0:
                exp_b = s8_exp_beats(s, c)
                exp_u = c["pixels"] * c["live"]
                exp_cyc, exp_sf = flush_model(s.base, s.C, s.H, s.W, c)
            else:
                exp_b = head_exp_beats(c)
                exp_u = c["pixels"] * c["live"] * 4
                exp_cyc, exp_sf = 0, False
            need(claim_geometry_ok(s.C, s.H, s.W, c), "illegal claim geometry in %s: %r" % (s.label, c))
            cmd_words.append(pack_word([(0, 16, c["ty"]), (16, 16, c["tx"]), (32, 12, c["mask"]), (44, 9, c["pixels"]),
                                        (53, 4, c["th"]), (57, 5, c["tw"]), (62, 4, c["g"]), (66, 8, c["hflags"]),
                                        (74, 32, exp_b), (106, 32, exp_u), (138, 16, c["idx"] & 0xFFFF),
                                        (154, 32, exp_cyc), (186, 1, 1 if exp_sf else 0), (248, 8, CMD_MAGIC8)]))
        stim_beats = (len(s.stim) + 31) // 32
        rec_beats = (len(s.rec) // 32) if s.rec is not None else 0
        seg_words.append(pack_word([(0, 2, s.kind), (2, 1, 1 if s.cov_all else 0), (8, 8, s.node & 0xFF),
                                    (16, 8, s.model), (24, 16, s.frame & 0xFFFF), (40, 16, s.C), (56, 16, s.H),
                                    (72, 16, s.W), (88, 32, s.base), (120, 32, first), (152, 32, len(s.cmds)),
                                    (184, 32, stim_beats), (216, 32, rec_beats), (248, 8, CMD_MAGIC8)]))
        first += len(s.cmds)
        with open(os.path.join(outdir, "seg%d_stim.hex" % k), "w") as f:
            f.write("\n".join(beats_of_bytes(s.stim)) + "\n")
        if not s.cov_all:
            cv = s.cov
            n = (len(cv) + 31) // 32
            lines = []
            for i in range(n):
                m = 0
                for b in range(32):
                    j = 32 * i + b
                    if j < len(cv) and cv[j]:
                        need(cv[j] == 1, "coverage count %d of %s" % (cv[j], s.label))
                        m |= 1 << b
                lines.append("%08x" % m)
            with open(os.path.join(outdir, "seg%d_cov.hex" % k), "w") as f:
                f.write("\n".join(lines) + "\n")
        if s.rec is not None:
            with open(os.path.join(outdir, "seg%d_rec.hex" % k), "w") as f:
                f.write("\n".join(beats_of_bytes(s.rec)) + "\n")
    head = pack_word([(0, 32, SEGS_MAGIC), (32, 32, len(segs)), (64, 32, first)])
    with open(os.path.join(outdir, "segs.hex"), "w") as f:
        f.write("\n".join([head] + seg_words) + "\n")
    with open(os.path.join(outdir, "cmds.hex"), "w") as f:
        f.write("\n".join(cmd_words if cmd_words else ["0" * 64]) + "\n")
    with open(os.path.join(outdir, "meta.txt"), "w") as f:
        for k, s in enumerate(segs):
            f.write("seg %d kind %d node %d C %d H %d W %d base 0x%08x cmds %d stim_beats %d rec_beats %d : %s\n" %
                    (k, s.kind, s.node, s.C, s.H, s.W, s.base, len(s.cmds), (len(s.stim) + 31) // 32,
                     (len(s.rec) // 32) if s.rec else 0, s.label))
    return len(segs), first


# ----------------------------------------------------------------------------- standalone head writer vectors


def make_hw_records(specs, rng):
    """specs: list of dicts(model,frame,node,group,flags,C,H,W,ty,tx,byte_len) -> list of record tuples
    (spec, payload_beats(list of hex lines), expected_record_bytes)"""
    out = []
    for sp in specs:
        n = sp["byte_len"]
        pay = sp.get("payload")
        if pay is None:
            pay = bytes(rng.getrandbits(8) for _ in range(n))
        need(len(pay) == n, "payload length")
        padded = pay + b"\0" * (pad32(n) - n)
        crc = zlib.crc32(padded) & 0xFFFFFFFF
        head = head_header(sp["model"], sp["flags"], sp["frame"], sp["node"], sp["group"], sp["C"], sp["H"], sp["W"], n,
                           sp["ty"], sp["tx"], crc)
        out.append((sp, beats_of_bytes(padded), head + padded))
    return out


def write_hw_vectors(outdir, recs):
    os.makedirs(outdir, exist_ok=True)
    cw, pay, exp = [], [], []
    poff = 0
    eoff = 0
    for (sp, pb, rec) in recs:
        nb = len(pb)
        cw.append(pack_word([(0, 8, sp["model"]), (8, 16, sp["frame"]), (24, 8, sp["node"]), (32, 8, sp["group"]),
                             (40, 8, sp["flags"]), (48, 16, sp["C"]), (64, 16, sp["H"]), (80, 16, sp["W"]),
                             (96, 16, sp["ty"]), (112, 16, sp["tx"]), (128, 32, sp["byte_len"]), (160, 16, nb),
                             (176, 32, poff), (208, 32, eoff), (248, 8, CMD_MAGIC8)]))
        pay += pb
        exp += beats_of_bytes(rec)
        poff += nb
        eoff += len(rec) // 32
    with open(os.path.join(outdir, "hw_cmds.hex"), "w") as f:
        f.write("\n".join(cw + [pack_word([(0, 32, 0)])]) + "\n")
    with open(os.path.join(outdir, "hw_pay.hex"), "w") as f:
        f.write("\n".join(pay) + "\n")
    with open(os.path.join(outdir, "hw_exp.hex"), "w") as f:
        f.write("\n".join(exp) + "\n")
    with open(os.path.join(outdir, "hw_meta.txt"), "w") as f:
        f.write("records %d payload_beats %d expected_beats %d\n" % (len(recs), poff, eoff))
    return len(recs)


def hw_specs_from_segs(segs):
    out = []
    for s in segs:
        pos = 0
        for c in s.cmds:
            out.append(dict(model=s.model, frame=s.frame, node=s.node, group=c["g"], flags=c["hflags"], C=s.C, H=s.H,
                            W=s.W, ty=c["ty"], tx=c["tx"], byte_len=c["pixels"] * c["live"] * 4,
                            payload=head_payload(s.stim, s.C, s.H, s.W, c)))
    return out


def hw_directed_specs(rng):
    """Directed records of the standalone writer: records 0..23 have the listed byte lengths (multiples of 4, 4..6144,
    32 B boundaries), records 24.. have TOTAL sizes (32 + padded payload) 64, 96, ..., 6176 in steps of 32 so that the
    testbench can place the ring write position anywhere (record index of total N = 24 + (N - 64) / 32)."""
    lens = [4, 12, 28, 32, 36, 60, 64, 96, 128, 512, 768, 1024, 2016, 2560, 4032, 4064, 4096, 5120, 6016, 6112,
            6140, 6144, 8, 2048]
    need(len(lens) == 24, "directed list")
    specs = []
    for i, n in enumerate(lens):
        specs.append(dict(model=i & 3, frame=0x1000 + i, node=39 + (i % 5), group=i % 11,
                          flags=(2 if i == 0 else 0) | (1 if i == len(lens) - 1 else 0), C=rng.randint(1, 128),
                          H=rng.randint(1, 192), W=rng.randint(1, 320), ty=rng.randint(0, 64), tx=rng.randint(0, 300),
                          byte_len=n))
    for total in range(64, 6176 + 1, 32):
        i = len(specs)
        specs.append(dict(model=i & 3, frame=0x2000 + i, node=39 + (i % 5), group=i % 11, flags=i & 3,
                          C=rng.randint(1, 128), H=rng.randint(1, 192), W=rng.randint(1, 320),
                          ty=rng.randint(0, 64), tx=rng.randint(0, 300), byte_len=total - 32))
    return specs


def hw_random_specs(rng, n):
    specs = []
    for i in range(n):
        ln = 4 * rng.randint(1, 1536)
        if rng.random() < 0.3:
            ln = rng.choice([4, 8, 12, 32, 36, 64, 6144, 6140, 4096, 2048, 31 * 4, 33 * 4, 8 * 4 * 16])
        specs.append(dict(model=rng.randint(0, 3), frame=rng.getrandbits(16), node=rng.getrandbits(8),
                          group=rng.randint(0, 10), flags=rng.randint(0, 3), C=rng.randint(1, 128),
                          H=rng.randint(1, 192), W=rng.randint(1, 320), ty=rng.getrandbits(16), tx=rng.getrandbits(16),
                          byte_len=ln))
    return specs


# ----------------------------------------------------------------------------- self checks


def import_package_generator(root):
    tools = os.path.join(root, "src", "rtl_p10", "tools")
    sys.path.insert(0, tools)
    import gen_p10_records as G                  # package generator (contract-named cross-check reference)
    return G


def selfcheck(root, gen_dir, gold=None, case="case00", verbose=True):
    log = []

    def say(m):
        log.append(m)
        if verbose:
            print(m)

    nodes = load_nodes(os.path.join(gen_dir, "program.map.json"))
    G = import_package_generator(root)
    bundle = G.read_program_bundle(os.path.join(gen_dir, "program.bundle"))
    progs = G.parse_layer_programs(root)
    pnodes = G.compile_nodes(root, bundle, progs)
    # (1) node/tile/command table vs the package generator and the real command words
    ncmd = 0
    mine = []
    for n in nodes:
        if n["writer"]:
            mine += [(n, c) for c in node_commands(n)]
    theirs = list(G.iter_commands(pnodes))
    need(len(mine) == len(theirs) == 3939, "command count mine=%d theirs=%d" % (len(mine), len(theirs)))

    def fld(v, hi, lo):
        return (v >> lo) & ((1 << (hi - lo + 1)) - 1)
    for (n, c), (pn, g, ti, tile, cmd, proof, rel) in zip(mine, theirs):
        ty, tx, th, tw, e8 = tile
        need(pn["node"] == n["id"] and g == c["g"] and (ty, tx, th, tw) == (c["ty"], c["tx"], c["th"], c["tw"]),
             "command %d differs: mine node %d g %d tile %r, package node %d g %d tile %r" %
             (ncmd, n["id"], c["g"], (c["ty"], c["tx"], c["th"], c["tw"]), pn["node"], g, tile))
        d = pn["ctx"]["desc"]
        need((d["C"], d["H"], d["W"], d["G"]) == (n["C"], n["H"], n["W"], n["G"]), "node %d shape" % n["id"])
        got = (fld(cmd, 2459, 2448), fld(cmd, 2445, 2437), fld(cmd, 2420, 2405), fld(cmd, 2404, 2389),
               fld(cmd, 2388, 2373), fld(cmd, 2372, 2357), fld(cmd, 2324, 2309))
        exp = (c["mask"], c["pixels"], c["tw"], c["th"], c["tx"], c["ty"], 12 * c["g"])
        need(got == exp, "command %d descriptor fields: command word %r, reference %r" % (ncmd, got, exp))
        need(claim_geometry_ok(n["C"], n["H"], n["W"], c), "claim geometry node %d cmd %d" % (n["id"], c["idx"]))
        ncmd += 1
    say("selfcheck 1: %d commands (70 nodes) equal the package generator and the real command words" % ncmd)
    # total S8 bytes covered exactly once: 4,519,168 is the contract figure (S10: writer beat/mask formation)
    nseg = sum(c["live"] * c["th"] for n, c in mine if not n["head"])
    sbytes = sum(c["live"] * c["th"] * c["tw"] for n, c in mine if not n["head"])
    nbeat = sum(cmd_beat_count(HEAP_BASE + 4096 * n["page"], n["C"], n["H"], n["W"], c) for n, c in mine if not n["head"])
    say("selfcheck 1: S8 segments %d bytes %d beats %d (contract S5.5/S10: 311,040 segments incl. heads?, 4,519,168 B)" %
        (nseg, sbytes, nbeat))
    if gold is None:
        say("selfcheck 2/3: golden data not given (skipped)")
        return log
    # (2) reference S8 beats reproduce the golden tensor exactly once
    nbytes = 0
    for n in nodes:
        if not (n["writer"] and not n["head"]):
            continue
        t = gold.node_output(n["model"], case, n["mi"])
        data = bytes(t.data)
        base = HEAP_BASE + 4096 * n["page"]
        img = bytearray(len(data))
        cnt = bytearray(len(data))
        for c in node_commands(n):
            apply_command(img, cnt, base, n["C"], n["H"], n["W"], c, data, base)
        need(bytes(img) == data, "node %d: reference beats do not rebuild the golden tensor" % n["id"])
        need(min(cnt) == 1 and max(cnt) == 1, "node %d: bytes not covered exactly once" % n["id"])
        nbytes += len(data)
    say("selfcheck 2: %d S8 nodes, %d bytes: reference beats rebuild the golden tensors, every byte exactly once" %
        (sum(1 for n in nodes if n["writer"] and not n["head"]), nbytes))
    # (3) heads
    sys.path.insert(0, os.path.join(root, "firmware", "target", "ae350_smoke", "tools"))
    try:
        import fw3_head_stream as FW
    except Exception as e:
        FW = None
        say("selfcheck 3: fw3_head_stream not importable (%s): cross-check skipped" % e)
    for n in nodes:
        if not n["head"]:
            continue
        t = gold.node_output(n["model"], case, n["mi"])
        words = bytes(t.data)
        cmds = node_commands(n)
        blob = b""
        for c in cmds:
            rec, bl, padded, crc = build_record(MODEL_ID[n["model"]], n["id"], 0x200 + n["id"], n["C"], n["H"], n["W"], c, words)
            need(len(rec) <= 32 + MAX_PAYLOAD, "record too long")
            blob += rec
        recs = parse_records(blob)
        img, shp = reassemble(recs)
        need(shp == (n["C"], n["H"], n["W"]) and img == words, "head node %d: reassembly differs from golden" % n["id"])
        if FW is not None:
            vals = list(struct.unpack("<%di" % (len(words) // 4), words))
            frags = FW.cut_tensor(vals, n["C"], n["H"], n["W"])
            need(len(frags) == len(cmds), "head node %d: fragment count %d vs %d" % (n["id"], len(frags), len(cmds)))
            off = 0
            for fr, c in zip(frags, cmds):
                hd = FW.pack_head(MODEL_ID[n["model"]], c["hflags"], 0x200 + n["id"], n["id"], fr["group"], n["C"], n["H"],
                                  n["W"], fr["byte_len"], fr["tile_y"], fr["tile_x"], fr["crc"])
                rec = hd + fr["padded"]
                need(blob[off:off + len(rec)] == rec, "head node %d: record differs from fw3_head_stream" % n["id"])
                off += len(rec)
        say("selfcheck 3: head node %d (%s): %d records, %d B, reassembly == golden%s" %
            (n["id"], n["name"], len(cmds), len(blob), ", == fw3_head_stream" if FW else ""))
    return log


# ----------------------------------------------------------------------------- command line


def cmd_gen(args):
    root = args.repo_root
    nodes = load_nodes(os.path.join(args.gen_dir, "program.map.json"))
    rng = random.Random(args.seed)
    gold = None
    segs = []
    hwrecs = []
    need_gold = any(s.split(":")[0] in ("s8real", "headreal", "hwreal") for s in args.set.split(","))
    if need_gold:
        try:
            gold = open_golden(root)
        except GoldenMissing as e:
            print("BLOCKED: golden data not available: %s" % e)
            return 3
    for sname in args.set.split(","):
        base, _, arg = sname.partition(":")
        if base == "s8real":
            segs += set_s8real(nodes, gold, args.case, args.nodes)
        elif base == "headreal":
            segs += set_headreal(nodes, gold, args.case, args.nodes)
        elif base == "align":
            segs += set_align(rng)
        elif base == "edge":
            segs += set_edge(rng)
        elif base == "rand":
            segs += set_rand(rng, int(arg or 20))
        elif base == "pair":
            segs += set_pair(rng)
        elif base == "headrand":
            segs += set_headrand(rng, int(arg or 12))
        elif base == "hwreal":
            hs = set_headreal(nodes, gold, args.case, args.nodes)
            hwrecs += make_hw_records(hw_specs_from_segs(hs), rng)
        elif base == "hwdir":
            hwrecs += make_hw_records(hw_directed_specs(rng), rng)
        elif base == "hwrand":
            hwrecs += make_hw_records(hw_random_specs(rng, int(arg or 40)), rng)
        else:
            print("unknown set %r" % base)
            return 1
    if segs:
        ns, nc = write_vectors(args.out, segs)
        print("vectors: %d segments, %d commands -> %s" % (ns, nc, args.out))
    if hwrecs:
        nr = write_hw_vectors(args.out, hwrecs)
        print("head-writer vectors: %d records -> %s" % (nr, args.out))
    return 0


def cmd_selfcheck(args):
    gold = None
    try:
        gold = open_golden(args.repo_root)
    except GoldenMissing as e:
        print("golden data not available (%s): golden-anchored self checks skipped" % e)
    selfcheck(args.repo_root, args.gen_dir, gold, args.case)
    print("selfcheck: PASS")
    return 0


def cmd_checkring(args):
    """Post-run check of a ring dump: one 256-bit beat per line ($readmemh order), records back to back.  Records of every head are
    reassembled like the firmware does; with --golden the result is compared with the golden S32 head."""
    nodes = load_nodes(os.path.join(args.gen_dir, "program.map.json"))
    lines = [ln.strip() for ln in open(args.dump) if ln.strip() and not ln.startswith("#")]
    blob = b"".join(bytes.fromhex(ln)[::-1] for ln in lines)          # one 256-bit beat per line, byte 0 last
    recs = parse_records(blob)
    byhead = {}
    for r in recs:
        byhead.setdefault((r["model"], r["node"], r["frame"]), []).append(r)
    gold = None
    try:
        gold = open_golden(args.repo_root)
    except GoldenMissing:
        pass
    nchk = 0
    for (model, node, frame), rl in sorted(byhead.items()):
        img, shp = reassemble(rl)
        ns = [n for n in nodes if n["id"] == node and MODEL_ID[n["model"]] == model]
        if gold is not None and ns and frame == 0x200 + node:
            t = gold.node_output(ns[0]["model"], args.case, ns[0]["mi"])
            need(bytes(t.data) == img, "node %d: reassembled head differs from golden" % node)
            nchk += 1
        print("checkring: model %d node %d frame 0x%x: %d records, %r reassembled%s" %
              (model, node, frame, len(rl), shp, " == golden" if gold is not None and ns and frame == 0x200 + node else ""))
    print("checkring: PASS (%d records, %d heads compared with golden)" % (len(recs), nchk))
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd")
    for name in ("gen", "selfcheck", "checkring"):
        sp = sub.add_parser(name)
        sp.add_argument("--repo-root", default=DEFAULT_ROOT)
        sp.add_argument("--gen-dir", default=None, help="directory with program.bundle and program.map.json")
        sp.add_argument("--case", default="case00")
        if name == "gen":
            sp.add_argument("--out", required=True)
            sp.add_argument("--set", required=True)
            sp.add_argument("--seed", type=int, default=20261111)
            sp.add_argument("--nodes", default=None)
        if name == "checkring":
            sp.add_argument("--dump", required=True)
    args = ap.parse_args()
    if not args.cmd:
        ap.print_help()
        return 2
    try:
        if args.cmd == "gen":
            return cmd_gen(args)
        if args.cmd == "selfcheck":
            return cmd_selfcheck(args)
        return cmd_checkring(args)
    except Fail as e:
        print("FAIL: %s" % e)
        return 1


if __name__ == "__main__":
    sys.exit(main())
