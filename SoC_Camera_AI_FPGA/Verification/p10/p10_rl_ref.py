#!/usr/bin/env python3
"""p10_rl_ref.py - independent reference model and vector generator for the
record-loader DV testbench (Verification Plan VM-11, lane VA).

Written from INTEGRATION_ADDENDUM.md section 12 (record bundle format), section
14 (fault mapping) and INTERFACE.md section 4.21 - NOT from the RTL.  Standard
library only.

What it does
  * parses a record bundle (records.bundle written by gen_p10_records.py) with
    its own parser: header, six sections, strides, META, payload CRC-32;
  * builds a second, synthetic bundle with the same layout and random record
    content (every record bit is exercised; CRCs/META correct);
  * implements the REFERENCE LOADER RULES (what a conforming loader must accept
    or reject) and uses them to label every test case:
        PASS    (class 0) every request must produce a bit-exact bundle
        FAULT   (class 1) the first bad request must raise FAULT 0x09 and no
                bundle may be presented for it
        OBSERVE (class 2) the specification does not say; the TB only logs the
                behaviour (monitors for protocol rules stay active)
  * writes the memory images, the expected-word files and the case table the
    Verilog testbench reads through +VEC=<dir>.

Usage
  p10_rl_ref.py gen --bundle <records.bundle> --out <dir> [--seed N] [--scale full|quick]
  p10_rl_ref.py selftest [--bundle <records.bundle>]
  p10_rl_ref.py mutate --rtl <eits_p10_record_loader.v> --out <dir>    (TB qualification mutants)

Exit status: 0 ok, 1 self-check failed, 2 usage/input error.
"""
import argparse
import os
import random
import struct
import sys
import zlib

sys.dont_write_bytecode = True

# ----------------------------------------------------------------------------
# Addendum section 12 constants
# ----------------------------------------------------------------------------
MAGIC = 0x52303150            # "P10R"
VERSION = 1
HEADER_BYTES = 512
NODE_COUNT = 84
META_MAGIC = 0x4154454D       # "META"
STRIDES = (416, 320, 352, 64, 128, 32)          # CMD PROOF RELEASE DESC FRAME META
LIVE_BITS = (3312, 2549, 2587, 335, 840)        # record widths of the five static sections
SEC_NAMES = ("cmd", "proof", "release", "desc", "frame", "meta")
HDR_CRC_OFF = 0x1F8
HDR_SEC0 = 0x054                                  # section i entry at 0x054 + 40 i
HDR_STRIDE0 = 0x144
WINDOW_BYTES = 0x20000                            # 128 KiB record window (4096 beats)
WINDOW_WORDS = WINDOW_BYTES // 32
WORDS_PER_NODE = sum(s // 32 for s in STRIDES)    # 41 beats
RECORD_BASE = 0x10280000
ALT_BASE = 0x3FF3F840                             # 64-byte aligned, carries into bit 30

C_PASS, C_FAULT, C_OBS = 0, 1, 2
K_INTEG, K_DMA, K_TMO, K_ANY = 0, 1, 2, 3

# DMA/driver profiles: (lat_min, lat_max, gap_pct, req_ready_pct)
DMA_PROFILES = ((0, 0, 0, 100), (1, 3, 10, 80), (3, 40, 40, 50), (0, 150, 5, 30))


def crc32(data):
    return zlib.crc32(bytes(data)) & 0xFFFFFFFF


def crc32_bitwise(data):
    """Independent bit-serial CRC-32 (Ethernet, reflected 0xEDB88320, init/final all ones)."""
    c = 0xFFFFFFFF
    for b in data:
        c ^= b
        for _ in range(8):
            c = (c >> 1) ^ (0xEDB88320 if (c & 1) else 0)
    return c ^ 0xFFFFFFFF


def u16(img, off):
    return struct.unpack_from("<H", img, off)[0]


def u32(img, off):
    return struct.unpack_from("<I", img, off)[0]


def put32(img, off, v):
    struct.pack_into("<I", img, off, v & 0xFFFFFFFF)


def put16(img, off, v):
    struct.pack_into("<H", img, off, v & 0xFFFF)


def fix_header_crc(img):
    put32(img, HDR_CRC_OFF, crc32(img[0:HDR_CRC_OFF]))


# ----------------------------------------------------------------------------
# parser + reference loader rules
# ----------------------------------------------------------------------------
class Header:
    def __init__(self, img):
        self.magic = u32(img, 0)
        self.version = u16(img, 4)
        self.header_bytes = u16(img, 6)
        self.total = u32(img, 8)
        self.node_count = u32(img, 12)
        self.sec_off = [u32(img, HDR_SEC0 + 40 * i) for i in range(6)]
        self.sec_bytes = [u32(img, HDR_SEC0 + 40 * i + 4) for i in range(6)]
        self.strides = [u16(img, HDR_STRIDE0 + 2 * i) for i in range(6)]
        self.crc = u32(img, HDR_CRC_OFF)
        self.crc_calc = crc32(img[0:HDR_CRC_OFF])


def window_read(img, off, n):
    """Bytes of the record window [off, off+n); the DDR beyond the image reads as zero."""
    out = bytearray(n)
    for i in range(n):
        a = off + i
        if 0 <= a < len(img):
            out[i] = img[a]
    return bytes(out)


# rule names (used by the rule-coverage self-check)
RULES = ("node_range", "magic", "version", "node_count", "header_crc", "stride",
         "bounds", "record_crc", "meta_magic", "meta_node")


def ref_node(img, node, disabled=()):
    """Reference loader decision for one node request on memory image 'img'.
    Returns ('OK', info) or ('FAULT', rule).  'disabled' removes rules (self-check only)."""
    def on(r):
        return r not in disabled
    if on("node_range") and node >= NODE_COUNT:
        return "FAULT", "node_range"
    h = Header(img)
    if on("magic") and h.magic != MAGIC:
        return "FAULT", "magic"
    if on("version") and h.version != VERSION:
        return "FAULT", "version"
    if on("node_count") and h.node_count != NODE_COUNT:
        return "FAULT", "node_count"
    if on("header_crc") and h.crc != h.crc_calc:
        return "FAULT", "header_crc"
    if on("stride") and list(h.strides) != list(STRIDES):
        return "FAULT", "stride"
    if on("bounds"):
        for i in range(6):
            if (node + 1) * STRIDES[i] > h.sec_bytes[i]:
                return "FAULT", "bounds"
    recs = [window_read(img, h.sec_off[i] + node * STRIDES[i], STRIDES[i]) for i in range(6)]
    meta = recs[5]
    pcrc = struct.unpack_from("<I", meta, 16)[0]
    if on("record_crc") and crc32(b"".join(recs[0:5])) != pcrc:
        return "FAULT", "record_crc"
    if on("meta_magic") and struct.unpack_from("<I", meta, 0)[0] != META_MAGIC:
        return "FAULT", "meta_magic"
    if on("meta_node") and meta[4] != (node & 0xFF):
        return "FAULT", "meta_node"
    info = dict(node=meta[4], model=meta[5], layer=meta[6], op=meta[7], profile=meta[8],
                flags=meta[9], seed=struct.unpack_from("<I", meta, 12)[0], recs=recs)
    return "OK", info


# ----------------------------------------------------------------------------
# bundle construction
# ----------------------------------------------------------------------------
def load_window(path):
    data = open(path, "rb").read()
    if len(data) > WINDOW_BYTES:
        raise SystemExit("bundle larger than the 128 KiB window: %d" % len(data))
    img = bytearray(WINDOW_BYTES)
    img[0:len(data)] = data
    return img


def validate_bundle(img):
    """Full conformance check of a whole bundle against the format of section 12."""
    errs = []
    h = Header(img)
    if h.magic != MAGIC:
        errs.append("magic")
    if h.version != VERSION or h.header_bytes != HEADER_BYTES:
        errs.append("version/header_bytes")
    if h.node_count != NODE_COUNT:
        errs.append("node_count")
    if h.crc != h.crc_calc:
        errs.append("header_crc")
    if list(h.strides) != list(STRIDES):
        errs.append("strides")
    prev_end = HEADER_BYTES
    for i in range(6):
        if h.sec_bytes[i] != NODE_COUNT * STRIDES[i]:
            errs.append("sec_bytes[%d]" % i)
        if h.sec_off[i] % 64:
            errs.append("sec_off[%d] align" % i)
        if h.sec_off[i] < prev_end:
            errs.append("sec_off[%d] overlap" % i)
        prev_end = h.sec_off[i] + h.sec_bytes[i]
    if prev_end > h.total:
        errs.append("total_bytes")
    for n in range(NODE_COUNT):
        r, info = ref_node(img, n)
        if r != "OK":
            errs.append("node %d: %s" % (n, info))
        else:
            if info["model"] != (0 if n < 47 else 1 if n < 60 else 2 if n < 72 else 3):
                errs.append("node %d model" % n)
    return errs


def build_synth(real, rng):
    """Same layout as 'real', random record content with correct CRCs/META."""
    img = bytearray(WINDOW_BYTES)
    img[0:HEADER_BYTES] = real[0:HEADER_BYTES]
    h = Header(real)
    # random digests (SHA-256 is not checked by the RTL)
    for off in range(0x14, 0x54):
        img[off] = rng.getrandbits(8)
    for i in range(6):
        for k in range(32):
            img[HDR_SEC0 + 40 * i + 8 + k] = rng.getrandbits(8)
    for n in range(NODE_COUNT):
        recs = []
        for s in range(5):
            r = bytearray(STRIDES[s])
            live = (LIVE_BITS[s] + 7) // 8
            for i in range(live):
                r[i] = rng.getrandbits(8)
            extra = live * 8 - LIVE_BITS[s]
            if extra:
                r[live - 1] &= (1 << (8 - extra)) - 1
            recs.append(r)
        model = 0 if n < 47 else 1 if n < 60 else 2 if n < 72 else 3
        meta = bytearray(32)
        struct.pack_into("<I", meta, 0, META_MAGIC)
        meta[4] = n
        meta[5] = model
        meta[6] = rng.getrandbits(6)
        meta[7] = rng.randrange(0, 7)
        meta[8] = rng.randrange(0, 8)
        meta[9] = rng.getrandbits(4)
        struct.pack_into("<I", meta, 12, rng.getrandbits(32))
        struct.pack_into("<I", meta, 16, crc32(b"".join(bytes(r) for r in recs)))
        struct.pack_into("<I", meta, 20, 5)
        recs.append(meta)
        for s in range(6):
            o = h.sec_off[s] + n * STRIDES[s]
            img[o:o + STRIDES[s]] = recs[s]
    fix_header_crc(img)
    return img


def words_hex(img, nwords):
    return ["%064x" % int.from_bytes(img[32 * k:32 * k + 32], "little") for k in range(nwords)]


def expected_words(img):
    """41 beats per node: cmd(13) proof(10) release(11) desc(2) frame(4) meta(1)."""
    h = Header(img)
    out = []
    for n in range(NODE_COUNT):
        for s in range(6):
            o = h.sec_off[s] + n * STRIDES[s]
            for k in range(STRIDES[s] // 32):
                out.append("%064x" % int.from_bytes(img[o + 32 * k:o + 32 * k + 32], "little"))
    return out


# ----------------------------------------------------------------------------
# case table
# ----------------------------------------------------------------------------
class Case:
    def __init__(self, name, base, reqs, patches=(), hint="auto", kclass=K_INTEG,
                 dma=0, brdy=(0, 0), reqm=(0, 0), flags=0):
        self.group = 0
        self.name = name
        self.base = base
        self.reqs = list(reqs)
        self.patches = list(patches)
        self.hint = hint
        self.kclass = kclass
        self.dma = dma
        self.brdy = brdy
        self.reqm = reqm
        self.flags = flags
        self.cls = C_PASS
        self.exp_good = 0
        self.reason = ""


class Maker:
    def __init__(self, images, seed):
        self.images = images             # [real, synth]
        self.rng = random.Random(seed)
        self.cases = []
        self.group = 0                   # 0 early positives, 1 negatives, 2 late positives (stable sort at the end)

    def hdr_patches(self, base, edits, fixcrc=True):
        """edits: list of (offset, nbytes, value) on the header; returns byte patches (incl. CRC fix)."""
        img = bytearray(self.images[base])
        out = {}
        for off, nb, val in edits:
            for i in range(nb):
                b = (val >> (8 * i)) & 0xFF
                img[off + i] = b
                out[off + i] = b
        if fixcrc:
            fix_header_crc(img)
            for i in range(4):
                out[HDR_CRC_OFF + i] = img[HDR_CRC_OFF + i]
        return sorted(out.items())

    def flip(self, base, off, bit):
        v = self.images[base][off] ^ (1 << bit)
        return [(off, v)]

    def add(self, c):
        c.group = self.group
        self.cases.append(c)
        return c

    def rl(self):
        return self.rng.randrange(0, 256)

    def resolve(self):
        """Label every case with the reference loader rules."""
        self.cases.sort(key=lambda c: c.group)
        for c in self.cases:
            img = bytearray(self.images[c.base])
            for off, v in c.patches:
                img[off] = v
            good = 0
            reason = "ok"
            for node, layer in c.reqs:
                r, info = ref_node(img, node)
                if r != "OK":
                    reason = info
                    break
                good += 1
            c.exp_good = good
            c.reason = reason
            if c.hint == "observe":
                c.cls = C_OBS
            else:
                c.cls = C_PASS if good == len(c.reqs) else C_FAULT
            if c.cls == C_FAULT and reason == "node_range":
                # a node >= 84 is detected when the request is accepted: the fault may preempt the
                # bundles of earlier queued requests (the job is aborted anyway)
                c.flags |= 8


def build_cases(images, seed, scale):
    m = Maker(images, seed)
    R = m.rng
    quick = (scale == "quick")
    real_nodes = list(range(NODE_COUNT)) if not quick else [0, 1, 17, 46, 47, 59, 60, 71, 72, 83]

    # ---------------- A: clean loads -------------------------------------------------
    for n in real_nodes:
        m.group = 0 if n in (0, 1, 2, 47, 83) else 2
        m.add(Case("pass.real.n%02d" % n, 0, [(n, m.rl())], dma=n % 4, brdy=((0, 0), (1, 50), (2, 7), (0, 0))[n % 4]))
    m.group = 2
    synth_nodes = [0, 1, 2, 17, 31, 46, 47, 59, 60, 71, 72, 83] + ([R.randrange(0, 84) for _ in range(8)] if not quick else [])
    for n in synth_nodes:
        m.add(Case("pass.synth.n%02d" % n, 1, [(n, m.rl())], dma=(n + 1) % 4, brdy=((0, 0), (1, 30), (2, 13), (1, 80))[n % 4]))
    for n in ([3, 44, 83] if quick else [3, 11, 29, 44, 65, 83]):
        m.add(Case("pass.altbase.n%02d" % n, 0, [(n, m.rl())], flags=2, dma=n % 4))
        m.add(Case("pass.altbase.synth.n%02d" % n, 1, [(n, m.rl())], flags=2, dma=(n + 2) % 4))
    # back-to-back sequences
    m.add(Case("seq.real.all84.fwd", 0, [(n, m.rl()) for n in range(NODE_COUNT)], dma=0, brdy=(0, 0), reqm=(0, 0)))
    perm = list(range(NODE_COUNT))
    R.shuffle(perm)
    m.add(Case("seq.synth.all84.perm", 1, [(n, m.rl()) for n in perm], dma=1, brdy=(1, 50), reqm=(1, 20)))
    if not quick:
        m.add(Case("seq.real.all84.rev", 0, [(n, m.rl()) for n in reversed(range(NODE_COUNT))], dma=2, brdy=(2, 3), reqm=(1, 5)))
        m.add(Case("seq.altbase.rand40", 1, [(R.randrange(0, 84), m.rl()) for _ in range(40)], flags=2, dma=3, brdy=(1, 70), reqm=(1, 60)))
    m.add(Case("seq.repeat.same.n05x4", 0, [(5, m.rl()) for _ in range(4)], dma=0, brdy=(1, 50)))
    m.add(Case("seq.hammer.x4", 1, [(n, m.rl()) for n in (7, 8, 9, 10)], dma=1, brdy=(2, 120), reqm=(2, 0)))
    m.add(Case("seq.pushpop.real.x8", 0, [(n, m.rl()) for n in (12, 13, 14, 15, 16, 17, 18, 19)], dma=0, brdy=(0, 0), reqm=(3, 0)))
    m.add(Case("seq.pushpop.synth.x6", 1, [(n, m.rl()) for n in (82, 81, 0, 1, 40, 41)], dma=1, brdy=(2, 5), reqm=(3, 0)))
    m.add(Case("seq.repeat.alt.0-83", 1, [(0, 1), (83, 2), (0, 3), (83, 4), (41, 5), (42, 6)], dma=2, brdy=(2, 40)))
    for p in range(4):
        for bm in range(3):
            m.add(Case("sweep.dma%d.brdy%d" % (p, bm), 0, [(R.randrange(0, 84), m.rl()) for _ in range(3)], dma=p,
                       brdy=((0, 0), (1, 40), (2, 25))[bm], reqm=(1, 30 * bm)))

    # ---------------- B: header faults --------------------------------------------------
    m.group = 1
    H = HDR_SEC0
    for k in range(4):
        m.add(Case("hdr.magic.flip.b%d" % k, 0, [(0, 1)], patches=m.hdr_patches(0, [(k, 1, images[0][k] ^ 0x10)])))
    m.add(Case("hdr.magic.zero", 0, [(0, 1)], patches=m.hdr_patches(0, [(0, 4, 0)])))
    m.add(Case("hdr.magic.ones", 0, [(0, 1)], patches=m.hdr_patches(0, [(0, 4, 0xFFFFFFFF)])))
    m.add(Case("hdr.magic.swapped", 0, [(0, 1)], patches=m.hdr_patches(0, [(0, 4, 0x50313052)])))
    for v in (0, 2, 0x0100, 0xFFFF, 0x0101):
        m.add(Case("hdr.version.%04x" % v, 0, [(0, 1)], patches=m.hdr_patches(0, [(4, 2, v)])))
    for v in (0, 1, 83, 85, 255, 0x154, 0x10000054, 0xFFFFFFFF):
        m.add(Case("hdr.nodecnt.%x" % v, 0, [(0, 1)], patches=m.hdr_patches(0, [(12, 4, v)])))
    for i in range(6):
        for tag, v in (("plus32", STRIDES[i] + 32), ("minus32", STRIDES[i] - 32 if STRIDES[i] > 32 else 0),
                       ("zero", 0), ("bit0", STRIDES[i] ^ 1)):
            m.add(Case("hdr.stride%d.%s" % (i, tag), 0, [(0, 1)], patches=m.hdr_patches(0, [(HDR_STRIDE0 + 2 * i, 2, v)])))
    h0 = Header(images[0])
    for i in range(6):
        off_i = H + 40 * i
        # section too short for the last node (request node 83) / empty section (node 0)
        m.add(Case("hdr.secbytes%d.short83" % i, 0, [(83, 1)], patches=m.hdr_patches(0, [(off_i + 4, 4, 83 * STRIDES[i])])))
        m.add(Case("hdr.secbytes%d.zero" % i, 0, [(0, 1)], patches=m.hdr_patches(0, [(off_i + 4, 4, 0)])))
        m.add(Case("hdr.secbytes%d.half" % i, 0, [(83, 1)], patches=m.hdr_patches(0, [(off_i + 4, 4, 42 * STRIDES[i])])))
        m.add(Case("hdr.secbytes%d.big" % i, 0, [(0, 1)], hint="observe",
                   patches=m.hdr_patches(0, [(off_i + 4, 4, 85 * STRIDES[i])])))
        for tag, v in (("plus32", h0.sec_off[i] + 32), ("inhdr", 0x100), ("beyond", 0x20000), ("wrap", 0xFFFFFFC0),
                       ("minus64", h0.sec_off[i] - 64)):
            m.add(Case("hdr.secoff%d.%s" % (i, tag), 0, [(0, 1)], patches=m.hdr_patches(0, [(off_i, 4, v)])))
    for pos in (0x00, 0x04, 0x08, 0x0C, 0x10, 0x14, 0x33, 0x34, 0x53, 0x54, 0x58, 0x70, 0xF0, 0x144, 0x14F,
                0x150, 0x1A0, 0x1F7):
        m.add(Case("hdr.crcflip.at%03x" % pos, 0, [(0, 1)], patches=m.flip(0, pos, 3)))
    for bit in (0, 1, 7, 8, 15, 16, 23, 24, 31):
        m.add(Case("hdr.crcfield.bit%d" % bit, 0, [(0, 1)],
                   patches=[(HDR_CRC_OFF + bit // 8, images[0][HDR_CRC_OFF + bit // 8] ^ (1 << (bit % 8)))]))
    m.add(Case("hdr.crcfield.zero", 0, [(0, 1)], patches=[(HDR_CRC_OFF + i, 0) for i in range(4)]))
    # fields the RTL does not check (SHA-256 is checked by tools): CRC repaired -> loads
    m.add(Case("hdr.sha.graph", 0, [(0, 1)], patches=m.hdr_patches(0, [(0x14, 4, 0xDEADBEEF)])))
    m.add(Case("hdr.sha.params", 0, [(7, 1)], patches=m.hdr_patches(0, [(0x34, 4, 0x01020304)])))
    m.add(Case("hdr.sha.section3", 0, [(9, 1)], patches=m.hdr_patches(0, [(H + 40 * 3 + 8, 4, 0xA5A5A5A5)])))
    # not specified: logged only
    for tag, edits in (("total.minus64", [(8, 4, 110720 - 64)]), ("total.plus64", [(8, 4, 110720 + 64)]),
                       ("total.zero", [(8, 4, 0)]), ("total.ones", [(8, 4, 0xFFFFFFFF)]),
                       ("hdrbytes.256", [(6, 2, 256)]), ("hdrbytes.1024", [(6, 2, 1024)]),
                       ("hdrbytes.0", [(6, 2, 0)]), ("word10", [(0x10, 4, 0x12345678)]),
                       ("reserved.150", [(0x150, 4, 0xCAFEF00D)]), ("reserved.1f0", [(0x1F0, 4, 0x1)])):
        m.add(Case("hdr.obs." + tag, 0, [(0, 1)], hint="observe", patches=m.hdr_patches(0, edits)))
    m.add(Case("hdr.obs.after_crc.1fc", 0, [(0, 1)], hint="observe", patches=m.flip(0, 0x1FC, 2)))

    # ---------------- C: record faults ---------------------------------------------------
    nodes_bad = [0, 47, 83] if quick else [0, 1, 46, 47, 83]
    for n in nodes_bad:
        for s in range(5):
            live = (LIVE_BITS[s] + 7) // 8
            offs = [("first", 0, 0), ("mid", STRIDES[s] // 2, 4), ("lastlive", live - 1, 0)]
            if STRIDES[s] > live:
                offs.append(("padfirst", live, 1))
                offs.append(("padlast", STRIDES[s] - 1, 7))
            else:
                offs.append(("last", STRIDES[s] - 1, 7))
            if quick:
                offs = offs[:1] + offs[-2:]
            for tag, o, bit in offs:
                abs_off = h0.sec_off[s] + n * STRIDES[s] + o
                m.add(Case("rec.%s.n%02d.%s" % (SEC_NAMES[s], n, tag), 0, [(n, m.rl())], patches=m.flip(0, abs_off, bit)))
    for n in ([2, 55] if quick else [2, 13, 55, 70]):
        for s in range(5):
            o = h0.sec_off[s] + n * STRIDES[s] + R.randrange(0, STRIDES[s])
            m.add(Case("rec.%s.n%02d.rand" % (SEC_NAMES[s], n), 1, [(n, m.rl())], patches=m.flip(1, o, R.randrange(0, 8))))
    # META faults
    for n in ([0, 83] if quick else [0, 29, 83]):
        mo = h0.sec_off[5] + n * 32
        for k in range(4):
            m.add(Case("meta.magic.b%d.n%02d" % (k, n), 0, [(n, 1)], patches=m.flip(0, mo + k, 5)))
        for tag, v in (("plus1", (n + 1) & 0xFF), ("minus1", (n - 1) & 0xFF), ("zero", 0 if n else 1), ("ff", 0xFF),
                       ("xor80", n ^ 0x80)):
            m.add(Case("meta.node.%s.n%02d" % (tag, n), 0, [(n, 1)], patches=[(mo + 4, v)]))
        for bit in (0, 7, 15, 31):
            m.add(Case("meta.crc.bit%d.n%02d" % (bit, n), 0, [(n, 1)], patches=m.flip(0, mo + 16 + bit // 8, bit % 8)))
        m.add(Case("meta.crc.zero.n%02d" % n, 0, [(n, 1)], patches=[(mo + 16 + i, 0) for i in range(4)]))
    # CRC repaired, content patched -> loads the patched bytes (every bit reaches the port)
    for n in ([5, 80] if quick else [5, 40, 80]):
        for s in range(5):
            img = bytearray(images[0])
            o = h0.sec_off[s] + n * STRIDES[s]
            live = (LIVE_BITS[s] + 7) // 8
            patches = {}
            for k in (0, live // 2, live - 1):
                img[o + k] ^= 0xA5 if k != live - 1 else (0x01 if LIVE_BITS[s] % 8 else 0x80)
                patches[o + k] = img[o + k]
            recs = b"".join(bytes(img[h0.sec_off[i] + n * STRIDES[i]:h0.sec_off[i] + (n + 1) * STRIDES[i]]) for i in range(5))
            mo = h0.sec_off[5] + n * 32
            nc = crc32(recs)
            for i in range(4):
                patches[mo + 16 + i] = (nc >> (8 * i)) & 0xFF
            m.add(Case("recfix.%s.n%02d" % (SEC_NAMES[s], n), 0, [(n, m.rl())], patches=sorted(patches.items())))
    for tag, (o, v) in (("model", (5, 3)), ("layer", (6, 0x2B)), ("op", (7, 5)), ("profile", (8, 6)),
                        ("flags", (9, 0x0F)), ("seed0", (12, 0x5A)), ("seed3", (15, 0xC3))):
        n = 21
        mo = h0.sec_off[5] + n * 32
        m.add(Case("metafield.%s" % tag, 0, [(n, m.rl())], patches=[(mo + o, v)]))
    # neighbouring node corrupt: the requested node must still load
    for n in (40,):
        for s in range(5):
            o = h0.sec_off[s] + n * STRIDES[s]
            m.add(Case("neighbour.%s.n%02d" % (SEC_NAMES[s], n), 0, [(n - 1, 1), (n + 1, 2)], patches=m.flip(0, o + 3, 2),
                       brdy=(1, 60)))
            m.add(Case("neighbour2.%s.n%02d" % (SEC_NAMES[s], n), 0, [(n - 1, 1), (n, 2), (n + 1, 3)], patches=m.flip(0, o + 3, 2)))
    mo = h0.sec_off[5] + 40 * 32
    m.add(Case("neighbour.meta.n40", 0, [(39, 1), (41, 2)], patches=[(mo + 4, 0x7F)]))
    # padding with a recomputed CRC: format says zero, the spec does not say the RTL rejects it
    n = 9
    img = bytearray(images[0])
    o = h0.sec_off[0] + n * STRIDES[0] + 414
    img[o] = 0x5A
    img[o + 1] = 0xA5
    recs = b"".join(bytes(img[h0.sec_off[i] + n * STRIDES[i]:h0.sec_off[i] + (n + 1) * STRIDES[i]]) for i in range(5))
    mo = h0.sec_off[5] + n * 32
    nc = crc32(recs)
    m.add(Case("obs.cmdpad.crcfixed.n09", 0, [(n, 1)], hint="observe",
               patches=[(o, 0x5A), (o + 1, 0xA5)] + [(mo + 16 + i, (nc >> (8 * i)) & 0xFF) for i in range(4)]))
    m.add(Case("obs.meta.section_count", 0, [(9, 1)], hint="observe", patches=[(mo + 20, 4)]))
    m.add(Case("obs.meta.reserved.lo", 0, [(9, 1)], hint="observe", patches=[(mo + 10, 0x5A)]))
    m.add(Case("obs.meta.reserved.hi", 0, [(9, 1)], hint="observe", patches=[(mo + 24, 0xA5)]))

    # ---------------- D: request faults ---------------------------------------------------
    for n in (84, 85, 100, 127, 128, 200, 255):
        m.add(Case("req.node%d" % n, 0, [(n, 3)]))
    m.add(Case("req.0then84", 0, [(0, 1), (84, 2)]))
    m.add(Case("req.84then0", 0, [(84, 1), (0, 2)]))
    m.add(Case("req.2then255then3", 1, [(2, 1), (255, 2), (3, 3)]))
    m.resolve()
    return m.cases


def write_case_table(cases, path):
    out = []
    out.append("%x" % len(cases))
    for i, c in enumerate(cases):
        lat_min, lat_max, gap, rdy = DMA_PROFILES[c.dma]
        out.append("%x %x %x %x %x %x %x %x %x %x %x %x %x %x %x %x %x %x" % (
            i, c.base, c.cls, c.exp_good, c.kclass, len(c.reqs), len(c.patches), c.flags,
            lat_min, lat_max, gap, rdy, c.brdy[0], c.brdy[1], c.reqm[0], c.reqm[1], 0, 0))
        for off, v in c.patches:
            out.append("%x %x" % (off, v))
        for node, layer in c.reqs:
            out.append("%x %x" % (node, layer))
    open(path, "w").write("\n".join(out) + "\n")


def write_index(cases, path):
    cn = {C_PASS: "PASS", C_FAULT: "FAULT", C_OBS: "OBSERVE"}
    with open(path, "w") as f:
        for i, c in enumerate(cases):
            f.write("%04d %-34s base=%d %-7s good=%d/%d reason=%s patches=%d\n" % (
                i, c.name, c.base, cn[c.cls], c.exp_good, len(c.reqs), c.reason, len(c.patches)))


def rule_coverage(cases, images):
    """Each reference rule, removed alone, must change the verdict of at least one FAULT case.
    node_range is redundant with 'bounds' inside the reference (a node >= 84 also leaves every
    section), so it is counted as the number of FAULT cases that request such a node."""
    cov = {}
    n_range = 0
    for c in cases:
        if c.cls == C_FAULT and c.reqs[c.exp_good][0] >= NODE_COUNT:
            n_range += 1
    cov["node_range"] = n_range
    for r in RULES:
        if r == "node_range":
            continue
        n = 0
        for c in cases:
            if c.cls != C_FAULT:
                continue
            img = bytearray(images[c.base])
            for off, v in c.patches:
                img[off] = v
            bad = c.exp_good
            res, info = ref_node(img, c.reqs[bad][0], disabled=(r,))
            if res == "OK":
                n += 1
        cov[r] = n
    return cov


# ----------------------------------------------------------------------------
# TB qualification: mutants of the DUT text.  Each entry removes one check or breaks one wire of the
# CURRENT eits_p10_record_loader.v; the TB must fail on every 'kill' mutant.  'survive' mutants remove
# checks that the Addendum does not require (the as-built is stricter than the spec): the TB must NOT
# fail on them, which proves those cases are classified OBSERVE and not mandated.  A pattern that no
# longer occurs in the RTL is reported as SKIP (the RTL changed), never as a pass.
# (id, simulation, expectation, description, old text, new text, occurrence)
MUTANTS = [
    ("M01", "full", "kill", "header magic not checked", "(hdr_magic_q == BUNDLE_MAGIC) &&", "1'b1 &&", 0),
    ("M02", "full", "kill", "header version not checked", "(hdr_version_q == BUNDLE_VERSION) &&", "1'b1 &&", 0),
    ("M03", "full", "kill", "header node_count not checked", "(hdr_node_count_q == NODE_COUNT) &&", "1'b1 &&", 0),
    ("M04", "full", "kill", "header CRC-32 not compared", "(hdr_crc_field_q == ~hdr_crc_q);", "1'b1;", 0),
    ("M05", "full", "kill", "CMD stride not checked", "(stride_q0 == SEC_STRIDE_CMD)", "1'b1", 0),
    ("M06", "full", "kill", "META stride not checked", "(stride_q5 == SEC_STRIDE_META)", "1'b1", 0),
    ("M07", "full", "kill", "META section length not checked", "(sec_bytes_q5 == SEC_BYTES_META)", "1'b1", 0),
    ("M08", "full", "kill", "CMD section length not checked", "(sec_bytes_q0 == SEC_BYTES_CMD)", "1'b1", 0),
    ("M09", "full", "kill", "DESC section offset not checked", "(sec_off_q3 == SEC_OFF_DESC)", "1'b1", 0),
    ("M10", "full", "kill", "record CRC-32 not compared", "(meta_buf[159:128] == ~rec_crc_q) &&", "1'b1 &&", 0),
    ("M11", "full", "kill", "META magic not checked", "(meta_buf[31:0] == 32'h4154_454D) &&", "1'b1 &&", 0),
    ("M12", "full", "kill", "META node not checked", "(meta_buf[39:32] == node_q) &&", "1'b1 &&", 0),
    ("M13", "full", "kill", "DMA error ignored in the header", "if (beat_error_q) begin", "if (1'b0) begin", 0),
    ("M14", "full", "kill", "DMA error ignored in CMD..FRAME", "if (beat_error_q) begin", "if (1'b0) begin", 1),
    ("M15", "full", "kill", "DMA error ignored in META", "if (dma_rdata_error) begin", "if (1'b0) begin", 0),
    ("M16", "full", "kill", "missing last ignored in CMD..FRAME", "if (!beat_last_q) begin", "if (1'b0) begin", 0),
    ("M17", "full", "kill", "missing last ignored in META", "end else if (!dma_rdata_last) begin", "end else if (1'b0) begin", 0),
    ("M18", "full", "kill", "bundle_cmd bits 0/1 swapped", "assign bundle_cmd   = cmd_buf;", "assign bundle_cmd   = {cmd_buf[3311:2], cmd_buf[0], cmd_buf[1]};", 0),
    ("M19", "full", "kill", "bundle_proof MSB dropped", "assign bundle_proof = proof_buf;", "assign bundle_proof = {1'b0, proof_buf[2547:0]};", 0),
    ("M20", "full", "kill", "bundle_release top bits swapped", "assign bundle_release = release_buf;", "assign bundle_release = {release_buf[2585], release_buf[2586], release_buf[2584:0]};", 0),
    ("M21", "full", "kill", "bundle_desc MSB dropped", "assign bundle_desc  = desc_buf;", "assign bundle_desc  = {1'b0, desc_buf[333:0]};", 0),
    ("M22", "full", "kill", "bundle_frame MSB dropped", "assign bundle_frame = frame_buf;", "assign bundle_frame = {1'b0, frame_buf[838:0]};", 0),
    ("M23", "full", "kill", "bundle_flags slice shifted", "assign bundle_flags      = meta_buf[79:72];", "assign bundle_flags      = meta_buf[78:71];", 0),
    ("M24", "full", "kill", "bundle_seed slice shifted", "assign bundle_seed  = meta_buf[127:96];", "assign bundle_seed  = meta_buf[126:95];", 0),
    ("M25", "full", "kill", "bundle_model slice shifted", "assign bundle_model      = meta_buf[47:40];", "assign bundle_model      = meta_buf[46:39];", 0),
    ("M26", "full", "kill", "bundle_op slice shifted", "assign bundle_op         = meta_buf[63:56];", "assign bundle_op         = meta_buf[62:55];", 0),
    ("M27", "full", "kill", "bundle_profile slice shifted", "assign bundle_profile    = meta_buf[71:64];", "assign bundle_profile    = meta_buf[70:63];", 0),
    ("M28", "full", "kill", "bundle_meta_layer slice shifted", "assign bundle_meta_layer = meta_buf[55:48];", "assign bundle_meta_layer = meta_buf[54:47];", 0),
    ("M29", "full", "kill", "bundle_layer is META.layer_id instead of the requested layer", "assign bundle_layer      = layer_q;", "assign bundle_layer      = meta_buf[55:48];", 0),
    ("M30", "full", "kill", "PROOF record stride wrong (288 B)", "3'd1: node_stride_bytes = (node_ext << 8) + (node_ext << 6);", "3'd1: node_stride_bytes = (node_ext << 8) + (node_ext << 5);", 0),
    ("M31", "full", "kill", "DESC record stride wrong (32 B)", "3'd3: node_stride_bytes = (node_ext << 6);", "3'd3: node_stride_bytes = (node_ext << 5);", 0),
    ("M32", "full", "kill", "record_base ignored for the records", "(record_base + sec_off + node_stride_bytes)", "(32'h1028_0000 + sec_off + node_stride_bytes)", 0),
    ("M33", "full", "kill", "record_base ignored for the header", "? record_base\n", "? 32'h1028_0000\n", 0),
    ("M34", "timeout", "kill", "DMA timeout disabled", "wire timeout_hit = (timeout_q >= TIMEOUT_CYCLES);", "wire timeout_hit = 1'b0;", 0),
    ("M35", "full", "kill", "clear does not clear the fault", "if (clear && fault) begin", "if (1'b0) begin", 0),
    ("M36", "full", "kill", "node >= 84 is not a fault", "if (req_valid && req_ready && (req_node >= 8'd84)) begin", "if (1'b0) begin", 0),
    ("M37", "full", "kill", "req_credit off by one", "assign req_credit   = 3'd4 - fifo_count_q;", "assign req_credit   = 3'd3 - fifo_count_q;", 0),
    ("M38", "full", "kill", "done_layer wrong", "done_layer     <= layer_q;", "done_layer     <= node_q;", 0),
    ("M39", "full", "kill", "fault is not sticky", "S_FAULT: begin\n                        bundle_valid_q <= 1'b0;", "S_FAULT: begin\n                        bundle_valid_q <= 1'b0; fault <= 1'b0;", 0),
    ("M40", "full", "kill", "request FIFO accepts a fifth entry", "(fifo_count_q < 3'd4);", "(fifo_count_q < 3'd5);", 0),
    ("M41", "full", "kill", "record CRC seed wrong", "rec_crc_q    <= 32'hFFFF_FFFF;\n                            timeout_q    <= 16'd0;\n                            state_q      <= S_SEC_REQ;", "rec_crc_q    <= 32'h0;\n                            timeout_q    <= 16'd0;\n                            state_q      <= S_SEC_REQ;", 0),
    ("M42", "full", "kill", "header not re-validated after reset (hdr_loaded kept)", "hdr_loaded_q   <= 1'b0;", "hdr_loaded_q   <= hdr_loaded_q;", 0),
    ("M43", "full", "kill", "done pulse for the wrong node (done_node)", "done_node      <= node_q;", "done_node      <= node_q ^ 8'h01;", 0),
    ("M49", "full", "kill", "clear also flushes the request FIFO", "crc_busy_q <= 1'b0;\n            end else begin", "crc_busy_q <= 1'b0;\n                fifo_count_q <= 3'd0; fifo_wr_q <= 2'd0; fifo_rd_q <= 2'd0;\n            end else begin", 0),
    ("M44", "full", "survive", "total_bytes not checked (not in the Addendum list)", "(hdr_total_q == TOTAL_BYTES) &&", "1'b1 &&", 0),
    ("M45", "full", "survive", "header_bytes not checked (not in the Addendum list)", "(hdr_header_bytes_q == HEADER_BYTES) &&", "1'b1 &&", 0),
    ("M46", "full", "survive", "META reserved fields not checked", "meta_reserved_ok;", "1'b1;", 0),
    ("M47", "full", "survive", "META section_count not checked", "(meta_buf[191:160] == 32'd5) &&", "1'b1 &&", 0),
    ("M48", "full", "survive", "early last not detected in the header (still fails the header CRC)", "if (beat_q != 4'd15) begin", "if (1'b0) begin", 0),
]


# phase mask (+PHASES of the TB) in which the mutant is expected to die; everything else runs all phases
MUTANT_PHASES = {
    "M13": "04", "M14": "04", "M15": "04", "M16": "04", "M17": "04",     # DMA error / last: sweeps
    "M35": "10", "M40": "10", "M49": "10",                                            # clear, request FIFO depth: clear/credit phase
    "M44": "02", "M45": "02", "M46": "02", "M47": "02", "M48": "04",     # survivors: only the phase that holds their cases
}


def cmd_mutate(rtl, out):
    os.makedirs(out, exist_ok=True)
    text = open(rtl).read()
    lines = []
    open(os.path.join(out, "M00.v"), "w").write(text)
    lines.append("M00|full|survive|3F|control: the unmodified RTL must pass with the qualification plusargs")
    for mid, sim, expect, desc, old, new, occ in MUTANTS:
        old = old.replace("\\n", "\n")
        new = new.replace("\\n", "\n")
        pos = -1
        start = 0
        for _ in range(occ + 1):
            pos = text.find(old, start)
            if pos < 0:
                break
            start = pos + 1
        if pos < 0:
            lines.append("%s|%s|SKIP|3F|%s (pattern not found: the RTL changed)" % (mid, sim, desc))
            continue
        open(os.path.join(out, mid + ".v"), "w").write(text[:pos] + new + text[pos + len(old):])
        lines.append("%s|%s|%s|%s|%s" % (mid, sim, expect, MUTANT_PHASES.get(mid, "3F"), desc))
    open(os.path.join(out, "manifest.txt"), "w").write("\n".join(lines) + "\n")
    print("RL_REF: wrote %d mutants (%d skipped) to %s" % (sum(1 for l in lines if "|SKIP|" not in l),
                                                          sum(1 for l in lines if "|SKIP|" in l), out))
    return 0


def selftest(bundle):
    errs = 0

    def chk(cond, msg):
        nonlocal errs
        if not cond:
            errs += 1
            print("RL_REF: SELFTEST FAIL %s" % msg)

    chk(crc32(b"123456789") == 0xCBF43926, "crc32 known answer (zlib)")
    chk(crc32_bitwise(b"123456789") == 0xCBF43926, "crc32 known answer (bitwise)")
    r = random.Random(7)
    for _ in range(20):
        d = bytes(r.getrandbits(8) for _ in range(r.randrange(1, 200)))
        chk(crc32(d) == crc32_bitwise(d), "crc32 zlib == bitwise")
    chk(NODE_COUNT == 84 and sum(STRIDES[:5]) == 1280 and WORDS_PER_NODE == 41, "layout constants")
    chk(sum(STRIDES[i] * NODE_COUNT for i in range(6)) + HEADER_BYTES == 110720, "bundle size 110720")
    if bundle:
        real = load_window(bundle)
        e = validate_bundle(real)
        chk(not e, "real bundle validates: %s" % e[:3])
        synth = build_synth(real, random.Random(11))
        e = validate_bundle(synth)
        chk(not e, "synthetic bundle validates: %s" % e[:3])
        cases = build_cases([real, synth], 1, "full")
        cn = {C_PASS: 0, C_FAULT: 0, C_OBS: 0}
        for c in cases:
            cn[c.cls] += 1
        chk(cn[C_FAULT] > 100 and cn[C_PASS] > 100, "case mix %s" % cn)
        cov = rule_coverage(cases, [real, synth])
        for k, v in cov.items():
            chk(v > 0, "rule %s exercised by %d FAULT case(s)" % (k, v))
        print("RL_REF: rule coverage " + " ".join("%s=%d" % kv for kv in cov.items()))
        # mutation of the reference itself: a bundle with one flipped bit anywhere in node 5's payload must fail
        img = bytearray(real)
        h = Header(real)
        for s in range(5):
            img[h.sec_off[s] + 5 * STRIDES[s] + 1] ^= 4
            chk(ref_node(img, 5)[0] == "FAULT", "bit flip in section %d is rejected by the reference" % s)
            img[h.sec_off[s] + 5 * STRIDES[s] + 1] ^= 4
        chk(ref_node(img, 5)[0] == "OK", "restored image passes again")
    print("RL_REF: SELFTEST %s errors=%d" % ("PASS" if errs == 0 else "FAIL", errs))
    return 0 if errs == 0 else 1


def cross_check_generator_hex(real, bundle):
    """Compare this reference's view of the bundle with the generator's own hex exports (bundle.hex256 and the
    exact-width exp_*.hex files that sit next to records.bundle in hex/).  Returns (ok, text)."""
    hexdir = os.path.join(os.path.dirname(os.path.abspath(bundle)), "hex")
    h = Header(real)
    parts = []
    ok = True
    f = os.path.join(hexdir, "bundle.hex256")
    if os.path.isfile(f):
        lines = [l.strip() for l in open(f) if l.strip()]
        mine = words_hex(real, len(lines))
        bad = sum(1 for a, b in zip(lines, mine) if int(a, 16) != int(b, 16))
        ok = ok and bad == 0 and len(lines) == 110720 // 32
        parts.append("bundle.hex256 %d words, %d differ" % (len(lines), bad))
    else:
        parts.append("bundle.hex256 absent")
    for si, name in enumerate(SEC_NAMES):
        f = os.path.join(hexdir, "exp_%s.hex" % name)
        if not os.path.isfile(f):
            parts.append("exp_%s.hex absent" % name)
            continue
        lines = [l.strip() for l in open(f) if l.strip()]
        bad = 0
        for n, l in enumerate(lines):
            rec = real[h.sec_off[si] + n * STRIDES[si]: h.sec_off[si] + (n + 1) * STRIDES[si]]
            bits = LIVE_BITS[si] if si < 5 else 256
            mine = int.from_bytes(rec, "little") & ((1 << bits) - 1)
            if int(l, 16) != mine:
                bad += 1
        ok = ok and bad == 0 and len(lines) == NODE_COUNT
        parts.append("exp_%s %d/%d equal" % (name, len(lines) - bad, len(lines)))
    return ok, "; ".join(parts)


def gen(bundle, out, seed, scale):
    os.makedirs(out, exist_ok=True)
    real = load_window(bundle)
    e = validate_bundle(real)
    if e:
        print("RL_REF: FAIL real bundle does not validate against Addendum section 12: %s" % e[:5])
        return 1
    okx, txt = cross_check_generator_hex(real, bundle)
    print("RL_REF: cross-check against the generator's hex exports: %s" % txt)
    if not okx:
        print("RL_REF: FAIL this reference and the generator's hex files describe different bundles")
        return 1
    synth = build_synth(real, random.Random(seed * 7919 + 13))
    e = validate_bundle(synth)
    if e:
        print("RL_REF: FAIL synthetic bundle does not validate: %s" % e[:5])
        return 1
    images = [real, synth]
    for b in range(2):
        open(os.path.join(out, "mem%d.hex" % b), "w").write("\n".join(words_hex(images[b], WINDOW_WORDS)) + "\n")
        open(os.path.join(out, "exp%d.hex" % b), "w").write("\n".join(expected_words(images[b])) + "\n")
    cases = build_cases(images, seed, scale)
    cov = rule_coverage(cases, images)
    if any(v == 0 for v in cov.values()):
        print("RL_REF: FAIL a reference rule is not exercised by any FAULT case: %s" % cov)
        return 1
    # layout table (hex tokens): per base total, record_base, 6 offsets, 6 strides, node_count
    with open(os.path.join(out, "layout.txt"), "w") as f:
        for b in range(2):
            h = Header(images[b])
            f.write("%x %x %s %s %x\n" % (h.total, RECORD_BASE,
                                          " ".join("%x" % x for x in h.sec_off),
                                          " ".join("%x" % x for x in STRIDES), NODE_COUNT))
        f.write("%x\n" % ALT_BASE)
    write_case_table(cases, os.path.join(out, "cases.txt"))
    write_index(cases, os.path.join(out, "cases_index.txt"))
    cn = {C_PASS: 0, C_FAULT: 0, C_OBS: 0}
    for c in cases:
        cn[c.cls] += 1
    print("RL_REF: wrote %s: cases=%d pass=%d fault=%d observe=%d images=2 (real %s crc32 %08x, synth) rules=%s" % (
        out, len(cases), cn[C_PASS], cn[C_FAULT], cn[C_OBS], os.path.basename(bundle), crc32(real[:110720]),
        ",".join("%s:%d" % kv for kv in cov.items())))
    return 0


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd")
    g = sub.add_parser("gen")
    g.add_argument("--bundle", required=True)
    g.add_argument("--out", required=True)
    g.add_argument("--seed", type=int, default=1)
    g.add_argument("--scale", choices=("full", "quick"), default="full")
    s = sub.add_parser("selftest")
    s.add_argument("--bundle")
    mu = sub.add_parser("mutate")
    mu.add_argument("--rtl", required=True)
    mu.add_argument("--out", required=True)
    a = ap.parse_args(argv)
    if a.cmd == "gen":
        if not os.path.isfile(a.bundle):
            print("RL_REF: FAIL bundle not found: %s" % a.bundle)
            return 2
        return gen(a.bundle, a.out, a.seed, a.scale)
    if a.cmd == "selftest":
        return selftest(a.bundle)
    if a.cmd == "mutate":
        return cmd_mutate(a.rtl, a.out)
    ap.print_usage()
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
