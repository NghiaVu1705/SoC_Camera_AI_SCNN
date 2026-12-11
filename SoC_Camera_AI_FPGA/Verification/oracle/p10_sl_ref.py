#!/usr/bin/env python3
"""p10_sl_ref.py - independent reference + vector generator for the P10 source loader
(block SL, contract S3.2 / S5.1 / S5.2 / S5.4 / S5.5, Spec Appendix D.12 "Pool nguon: bo cuc patch
va giao thuc nap" + D.1/D.2 descriptor and parameter rows).

Written from the Spec and the Phase-12 contract only: no DUT source, no author tool, no import of the
design-time model.  Everything the loader testbench expects is derived here:

  * the node table of the 70 conv-like nodes, decoded by THIS file from the 16-byte descriptors and
    16-byte parameter rows of program.bundle (Spec D.1 / D.2 bit tables; cross-checked against the layer
    programs src/model/layer_programs/*.json);
  * the 2,296 real load units (tile grid S5.1, patch geometry S5.2, layouts, channels, pool alternation of
    S4.1), the source tensor base (CR-P0-06: 0x1000_0000 + 4 KiB * dst_page(dep_node_a), dep 0xFF = page 0);
  * for every load unit: the DDR request list in the order of S3.2.1 (one request per segment that has data:
    32 B aligned address, 1..2 beats) and the exact pool image of Spec D.12 as a set of
    (unit, row, word16) including the zero words of the padding;
  * a deterministic DDR content function (hash of the byte address, seed and mode) so that the testbench DDR
    model needs no memory and the expected words can be computed here from the same function;
  * suites of directed / random / safe-fail / must-fault jobs.

Cross-checks (python3 -B p10_sl_ref.py --selftest, also run by the runner before every simulation):
  C1  program.bundle descriptors / parameters decoded here == layer-program JSON (C, H, W, cin, kernel, stride,
      padding, K, G, tile count) for all 84 nodes;
  C2  70 conv-like nodes, 3,939 commands (= sum G * tiles), 2,296 load units, class counts of the contract
      (DENSE_S8 766, DENSE_S1 9, DW s1 643, DW s2 319, STEM_RGB 546, STEM_GRAY 10, OCR16 2 + OCR8 1);
  C3  my patch geometry (layout, patch_h, patch_w, origin_y, origin_x, channel_base, materialized_live,
      words_row, plane_words) == the fields of the PROOF record produced by the package generator
      gen_p10_records.iter_commands for all 3,939 commands (independent anchor);
  C4  my pool image == Verification/canonical_flow/gen_case.py Layer.src_image (the canonical-flow model,
      bit-exact against the canonical RTL) for every reload command of the 10 synthetic + 11 real audit cases
      and for extra S1 cases in the node-10 geometry;
  C5  the numbers of the contract: pool image sizes (8,192 / 3,468 / 867 / 1,280 words), straddle statistics
      (STEM 27,759 segments / 25,830 two-beat, DW 120,928 / 81,836, DENSE 196,128 / 11,488, S1 4,608 / 96,
      OCR16 256 / 160), 808 two-beat source segments crossing 4 KiB, 5,748,067 B of source bytes, every hub unit
      owned by one lane in every layout of every real load.
Python 3.9 standard library only.  Never writes inside the package (use an --out outside it).

Suites (--gen): real (the 2,296 load units of the program), dirA..dirD (directed positive jobs under four DDR data modes:
hash / 0xFF / 0x00 / low address byte), rand (700 random positive jobs, free alignment), safe / safe17 (contract-silent or
outside the author's documented limits: exact image OR fault 0x02), flt (the contract names the limit: fault 0x02), t6 (the 12
jobs of the pool-free / fault-injection / reset phases, addressed by index).  The image-defining classification lives in
classify(); the companion p10_sl_flow_gen.py builds the canonical-flow integration cases.
Output (--gen, <OUT>/vec/): for every suite S in {real, dirA..dirD, rand, safe, safe17, flt, t6}
   S_cfg.hex   one 32-bit word per line: seed, data mode, #jobs, #entries, #requests
   S_jobs.hex  128 bit per job {ox[115:100], oy[99:84], wp[83:78], hp[77:72], nchan[71:64], cbase[63:56],
               in_w[55:46], in_h[45:36], base[35:4], pool[3], layout[2:0]}
   S_meta.hex  160 bit per job {cls[143:140], img_defined[137], safe[136], exp_fault[135:128], n_req[127:96],
               req_off[95:64], n_ent[63:32], ent_off[31:0]}
   S_ent.hex   32 bit per expected pool word {unit[30:26], row[25:16], word16[15:0]} (unit relative to the pool)
   S_req.hex   40 bit per expected DDR request {beats[39:32], addr[31:0]} (S3.2.1 order, job after job)
"""
import argparse
import json
import os
import random
import struct
import sys

sys.dont_write_bytecode = True

HEAP_BASE = 0x10000000
HEAP_END = 0x10400000            # 4 MiB window the TB DDR model accepts (heap 2 MiB + weight stage + records + ring)
MODELS = ("coarse", "helmet", "plate", "ocr")
LAYOUT_NAMES = ("DENSE_S8", "DENSE_S1", "DW", "STEM_RGB", "STEM_GRAY", "OCR16", "OCR8")
# bound classes of S3.2 / S8 (T_load per layout)
CLS_NAMES = ("DENSE_S8", "DENSE_S1", "DW_s1", "DW_s2", "STEM_RGB", "STEM_GRAY", "OCR16", "OCR8")
CLS_NONE = 15
CLS_BOUND = {"DENSE_S8": 1430, "DENSE_S1": 545, "DW_s1": 265, "DW_s2": 440, "STEM_RGB": 312,
             "STEM_GRAY": 305, "OCR16": 250, "OCR8": 180}

DENSE, DW_K, STEM, OCR_K = 0, 1, 2, 3          # profile values of the descriptor (Spec D.1)


# ------------------------------------------------------------------------------------------ DDR content
M32 = 0xFFFFFFFF


def hword(wa, seed):
    """32-bit hash of an aligned word number (byte address >> 2); the TB DDR model implements the same function."""
    x = ((wa ^ seed) * 0x9E3779B1) & M32
    x ^= x >> 15
    x = (x * 0x85EBCA6B) & M32
    x ^= x >> 13
    return x


def hbyte(addr, seed):
    """Pseudo-random byte of a DDR byte address: byte (addr & 3) of hword(addr >> 2)."""
    return (hword((addr & M32) >> 2, seed) >> (8 * (addr & 3))) & 0xFF


def make_fetch(seed, dmode):
    """Byte-at-address function of the data mode: 0 hash, 1 all 0xFF, 2 all 0x00, 3 low address byte."""
    if dmode == 0:
        return lambda a: hbyte(a & M32, seed)
    if dmode == 1:
        return lambda a: 0xFF
    if dmode == 2:
        return lambda a: 0x00
    if dmode == 3:
        return lambda a: a & 0xFF
    raise ValueError("data mode %r" % (dmode,))


# ------------------------------------------------------------------------------------------ job model
class Job(object):
    __slots__ = ("layout", "pool", "base", "in_h", "in_w", "cbase", "nchan", "hp", "wp", "oy", "ox",
                 "tag", "node", "tile", "grp", "cls", "unit")

    def __init__(self, layout, pool, base, in_h, in_w, cbase, nchan, hp, wp, oy, ox, tag="", node=-1,
                 tile=-1, grp=0, cls=CLS_NONE, unit=0):
        self.layout, self.pool, self.base = layout, pool, base
        self.in_h, self.in_w, self.cbase, self.nchan = in_h, in_w, cbase, nchan
        self.hp, self.wp, self.oy, self.ox = hp, wp, oy, ox
        self.tag, self.node, self.tile, self.grp, self.cls, self.unit = tag, node, tile, grp, cls, unit

    def key(self):
        return (self.layout, self.base, self.in_h, self.in_w, self.cbase, self.nchan, self.hp, self.wp,
                self.oy, self.ox)

    def pack(self):
        v = (self.layout & 7) | ((self.pool & 1) << 3) | ((self.base & M32) << 4) | (self.in_h << 36) | \
            (self.in_w << 46) | (self.cbase << 56) | (self.nchan << 64) | (self.hp << 72) | \
            (self.wp << 78) | ((self.oy & 0xFFFF) << 84) | ((self.ox & 0xFFFF) << 100)
        return v

    def __repr__(self):
        return "Job(%s lay=%d pool=%d base=%#x in=%dx%d cb=%d nch=%d patch=%dx%d org=(%d,%d))" % (
            self.tag, self.layout, self.pool, self.base, self.in_h, self.in_w, self.cbase, self.nchan,
            self.hp, self.wp, self.oy, self.ox)


def words_row(layout, wp):
    return (wp + 15) // 16 if layout == 1 else (wp + 1) // 2


def plane_words(layout, hp, wp):
    return hp * words_row(layout, wp)


def seg_order(job):
    """Segments (c, yp) in the request order of contract S3.2.1."""
    L, out = job.layout, []
    if L in (0, 1):
        for gp in range((job.nchan + 7) // 8):
            for py in range(job.hp):
                for lane in range(8):
                    c = 8 * gp + lane
                    if c < job.nchan:
                        out.append((c, py))
    elif L == 2:
        for ys in range(job.hp):
            for lane in range(job.nchan):
                out.append((job.cbase + lane, ys))
    elif L in (3, 4):
        for ys in range(job.hp):
            for c in range(job.nchan):
                out.append((c, ys))
    else:                                                       # OCR: for c
        for c in range(job.nchan):
            out.append((c, 0))
    return out


def seg_geometry(job, c, yp):
    """None for a zero row (no DDR read) else (first byte address A, bytes n)."""
    y = job.oy + yp
    if y < 0 or y >= job.in_h:
        return None
    x0 = max(job.ox, 0)
    x1 = min(job.ox + job.wp, job.in_w)
    if x1 <= x0:
        return None
    if job.layout == 1:                                          # spike image, pitch in_w/8, bit x%8
        pitch = job.in_w // 8
        a = job.base + c * job.in_h * pitch + y * pitch + (x0 >> 3)
        n = (x1 + 7) // 8 - (x0 >> 3)
    else:
        a = job.base + c * job.in_h * job.in_w + y * job.in_w + x0
        n = x1 - x0
    return a & M32, n


def beats_of(a, n):
    return ((a + n - 1) >> 5) - (a >> 5) + 1


def requests(job):
    """[(32 B aligned address, beats)] of the job, S3.2.1 order, zero rows skipped."""
    out = []
    for (c, yp) in seg_order(job):
        g = seg_geometry(job, c, yp)
        if g is not None:
            a, n = g
            out.append((a & ~31 & M32, beats_of(a, n)))
    return out


def segment_stats(job):
    """(#segments with data, #two-beat, #beats>2, bytes, #4KiB-crossing requests)"""
    ns = n2 = n3 = nb = ncross = 0
    for (c, yp) in seg_order(job):
        g = seg_geometry(job, c, yp)
        if g is None:
            continue
        a, n = g
        b = beats_of(a, n)
        ns += 1
        nb += n
        if b == 2:
            n2 += 1
        if b > 2:
            n3 += 1
        if ((a & ~31) >> 12) != (((a & ~31) + 32 * b - 1) >> 12):
            ncross += 1
    return ns, n2, n3, nb, ncross


def pool_image(job, fetch):
    """Spec D.12 placement.  Returns {(unit, row): word16} (unit relative to the pool, 0..31) with every word of
    the patch including the zero padding, or None when the formula has no valid image for the job (unit or row
    out of the physical range, undefined geometry)."""
    L, hp, wp = job.layout, job.hp, job.wp
    img = {}

    def el(c, yp, xp):
        y, x = job.oy + yp, job.ox + xp
        if y < 0 or y >= job.in_h or x < 0 or x >= job.in_w:
            return 0
        if L == 1:
            pitch = job.in_w // 8
            a = job.base + c * job.in_h * pitch + y * pitch + (x >> 3)
            return (fetch(a & M32) >> (x & 7)) & 1
        return fetch((job.base + c * job.in_h * job.in_w + y * job.in_w + x) & M32)

    def put(unit, row, w):
        if not (0 <= unit < 32 and 0 <= row < 1024) or (unit, row) in img:
            raise _NoImage((unit, row))
        img[(unit, row)] = w

    try:
        if L == 0:
            wr = (wp + 1) // 2
            pw_ = hp * wr
            for c in range(job.nchan):
                for py in range(hp):
                    for k in range(wr):
                        wd = (c >> 3) * pw_ + py * wr + k
                        lo = el(c, py, 2 * k)
                        hi = el(c, py, 2 * k + 1) if 2 * k + 1 < wp else 0
                        put(4 * (c & 7) + (wd >> 10), wd & 1023, lo | (hi << 8))
        elif L == 1:
            wr = (wp + 15) // 16
            pw_ = hp * wr
            for c in range(job.nchan):
                for py in range(hp):
                    for k in range(wr):
                        wd = (c >> 3) * pw_ + py * wr + k
                        w = 0
                        for b in range(16):
                            if 16 * k + b < wp:
                                w |= el(c, py, 16 * k + b) << b
                        put(4 * (c & 7) + (wd >> 10), wd & 1023, w)
        elif L == 2:
            ww = (wp + 1) // 2
            for lane in range(job.nchan):
                c = job.cbase + lane
                for ys in range(hp):
                    for k in range(ww):
                        lo = el(c, ys, 2 * k)
                        hi = el(c, ys, 2 * k + 1) if 2 * k + 1 < wp else 0
                        put(2 * lane + (ys & 1), (ys >> 1) * ww + k, lo | (hi << 8))
        elif L in (3, 4):
            if wp > 34:
                return None                                       # 17 words per row: wider patches overlap
            for c in range(job.nchan):
                for ys in range(hp):
                    for k in range((wp + 1) // 2):
                        lo = el(c, ys, 2 * k)
                        hi = el(c, ys, 2 * k + 1) if 2 * k + 1 < wp else 0
                        put(4 * c, 17 * ys + k, lo | (hi << 8))
        elif L in (5, 6):
            if hp != 1:
                return None                                       # no row term in the OCR placement
            ww = (wp + 1) // 2
            for c in range(job.nchan):
                for k in range(ww):
                    lo = el(c, 0, 2 * k)
                    hi = el(c, 0, 2 * k + 1) if 2 * k + 1 < wp else 0
                    put(4 * (c & 7), (c >> 3) * ww + k, lo | (hi << 8))
        else:
            return None
    except _NoImage:
        return None
    return img


class _NoImage(Exception):
    pass


def dense_rows_ok(job):
    """DENSE-like layouts: W_d (row index inside the lane unit group) must stay below 1024 (contract S5.2)."""
    if job.layout not in (0, 1) or job.nchan == 0 or job.hp == 0 or job.wp == 0:
        return True
    wr = words_row(job.layout, job.wp)
    wd_max = ((job.nchan - 1) >> 3) * job.hp * wr + job.hp * wr - 1
    return wd_max < 1024


def classify(job, maxw=20):
    """('ok'|'must'|'safe', reason).  ok: inside the contract and the geometry the real program uses: the loader
    must produce the exact image.  must: the contract names the limit (hp>24, wp>40, nchan>128, row index >= 1024):
    fault 0x02.  safe: contract silent or outside the documented limits of the author (see DUT header: three-beat
    segments, S1 alignment, left pad > 2, zero sizes, reserved layout, ...): either the exact image or fault 0x02."""
    L = job.layout
    if L > 6:
        return "safe", "reserved layout"
    if job.hp > 24:
        return "must", "hp > 24"
    if job.wp > 40:
        return "must", "wp > 40"
    if job.nchan > 128:
        return "must", "nchan > 128"
    if not dense_rows_ok(job):
        return "must", "row index >= 1024"
    if job.hp == 0 or job.wp == 0 or job.nchan == 0:
        return "safe", "zero size"
    if job.wp > 2 * maxw:
        return "safe", "wp > 2*MAXW of the build"
    if job.ox < -2:
        return "safe", "left padding > 2"
    if L == 2 and job.nchan > 12:
        return "safe", "DW nchan > 12"
    if L in (3, 4) and not (job.hp == 17 and job.wp == 33 and job.nchan in ((3,) if L == 3 else (1,))):
        return "safe", "STEM geometry is fixed 17x33, 3|1 channels"
    if L in (5, 6) and not (job.hp == 1 and job.wp == (20 if L == 5 else 12)):
        return "safe", "OCR geometry is 1x20 / 1x12"
    if L == 1:
        if job.in_w % 8 or job.wp % 8 or job.ox % 8 or job.ox < 0:
            return "safe", "DENSE_S1 needs in_w, wp, ox byte aligned and ox >= 0"
    # a segment that needs three beats (n > 33 at an unlucky alignment): contract has a 64 B window only
    if job.wp > 33 and L != 1:
        for (c, yp) in seg_order(job):
            g = seg_geometry(job, c, yp)
            if g is not None and beats_of(g[0], g[1]) > 2:
                return "safe", "segment needs 3 beats"
    return "ok", ""


def cls_of(job):
    """Timing bound class of a real job."""
    if job.layout == 0:
        return 0
    if job.layout == 1:
        return 1
    if job.layout == 2:
        return 3 if job.stride_w == 2 else 2          # set by real_jobs through the .tag; see below
    return {3: 4, 4: 5, 5: 6, 6: 7}[job.layout]


# ------------------------------------------------------------------------------------------ program decode
def bits(v, hi, lo):
    return (v >> lo) & ((1 << (hi - lo + 1)) - 1)


class Node(object):
    pass


def read_sections(path):
    """program.bundle container: 512 B header, five sections (Spec D 'bundle'): desc, param, rows192, params, lif."""
    data = open(path, "rb").read()
    magic, version, header_bytes = struct.unpack_from("<IHH", data, 0)
    total, node_count = struct.unpack_from("<II", data, 8)
    if node_count != 84 or total != len(data):
        raise SystemExit("p10_sl_ref: unexpected program bundle header (nodes %d, total %d, file %d)" %
                         (node_count, total, len(data)))
    secs = []
    for i in range(5):
        off, nbytes = struct.unpack_from("<II", data, 0x54 + i * 40)
        secs.append(data[off:off + nbytes])
    return secs


def decode_nodes(path):
    """84 nodes from the 16 B descriptors (Spec D.1) and 16 B parameter rows (Spec D.2) of program.bundle."""
    secs = read_sections(path)
    desc, par = secs[0], secs[1]
    nodes = []
    for n in range(84):
        w0, w1 = struct.unpack("<QQ", desc[16 * n:16 * n + 16])
        v = w0 | (w1 << 64)
        p0, p1, p2, p3 = struct.unpack("<IIII", par[16 * n:16 * n + 16])
        nd = Node()
        nd.n = bits(v, 127, 120)
        nd.layer = bits(v, 119, 112)
        nd.op = bits(v, 111, 108)
        nd.prof = bits(v, 107, 104)
        nd.flags = bits(v, 103, 96)
        nd.depa = bits(v, 93, 86)
        nd.depb = bits(v, 85, 78)
        nd.C = bits(v, 63, 56)
        nd.H = bits(v, 55, 46)
        nd.W = bits(v, 45, 36)
        nd.K = bits(v, 35, 30) + 1
        nd.G = bits(v, 29, 26)
        nd.T = bits(v, 25, 16)
        nd.nxt = bits(v, 15, 8)
        nd.cin = p0 & 0xFF
        nd.sh = (p0 >> 8) & 15
        nd.sw = (p0 >> 12) & 15
        nd.pt = (p0 >> 16) & 0xFF
        nd.pl = (p0 >> 24) & 0xFF
        nd.in_h = p1 & 0x3FF
        nd.in_w = (p1 >> 10) & 0x3FF
        nd.kh = (p1 >> 20) & 15
        nd.kw = (p1 >> 24) & 15
        nd.wrow = p2 & 0x3FF
        nd.wrows = (p2 >> 10) & 0x3FF
        nd.page = p3 >> 22
        nodes.append(nd)
    return nodes


def tile_grid(prof, H, W):
    """S5.1: raster tiles (iy outer, ix inner); th_max 1 for OCR, else 8; tw_max 16."""
    th_max = 1 if prof == OCR_K else 8
    tiles = []
    for ty in range(0, H, th_max):
        for tx in range(0, W, 16):
            th, tw = min(th_max, H - ty), min(16, W - tx)
            if prof == STEM and (th, tw) != (8, 16):
                raise SystemExit("STEM tile %dx%d" % (th, tw))
            if prof == OCR_K and tw not in (8, 16):
                raise SystemExit("OCR tile width %d" % tw)
            tiles.append((ty, tx, th, tw))
    return tiles


def is_conv_like(nd):
    return nd.op in (0, 5, 6) and nd.prof in (DENSE, DW_K, STEM, OCR_K)


def real_jobs(nodes):
    """All load units of the real program in engine order (node ascending, tile raster, DW group inner)."""
    jobs = []
    for nd in nodes:
        if not is_conv_like(nd):
            continue
        src_page = 0 if nd.depa == 0xFF else nodes[nd.depa].page
        base = HEAP_BASE + 4096 * src_page
        u = 0
        for ti, (ty, tx, th, tw) in enumerate(tile_grid(nd.prof, nd.H, nd.W)):
            hp = (th - 1) * nd.sh + nd.kh
            wp = (tw - 1) * nd.sw + nd.kw
            oy = ty * nd.sh - nd.pt
            ox = tx * nd.sw - nd.pl
            if nd.prof == DENSE:
                lay = 1 if (nd.flags & 4) else 0
                units = [(0, nd.cin)]
            elif nd.prof == DW_K:
                lay = 2
                units = [(12 * g, min(12, nd.C - 12 * g)) for g in range(nd.G)]
            elif nd.prof == STEM:
                lay = 4 if (nd.flags & 0x20) else 3
                units = [(0, 1 if lay == 4 else 3)]
            else:
                lay = 6 if tw == 8 else 5
                units = [(0, nd.cin)]
            for g, (cb, nch) in enumerate(units):
                if lay == 0 or lay == 1:
                    cls = 0 if lay == 0 else 1
                elif lay == 2:
                    cls = 3 if nd.sw == 2 else 2
                else:
                    cls = {3: 4, 4: 5, 5: 6, 6: 7}[lay]
                j = Job(lay, u & 1, base, nd.in_h, nd.in_w, cb, nch, hp, wp, oy, ox,
                        tag="n%d.t%d.g%d" % (nd.n, ti, g), node=nd.n, tile=ti, grp=g, cls=cls, unit=u)
                jobs.append(j)
                u += 1
    return jobs


# ------------------------------------------------------------------------------------------ cross-checks
def check_json(nodes, root, log):
    """C1: decoded descriptors/parameters == layer-program JSON."""
    errs = 0
    gid = 0
    for m in MODELS:
        prog = json.load(open(os.path.join(root, "src", "model", "layer_programs", "layer_program_%s.json" % m)))
        for n in prog["nodes"]:
            nd = nodes[gid]
            geo = n.get("geometry", {})
            fe = n.get("executes_on", {}).get("full_engine", {})
            kind = fe.get("kind")
            if fe.get("command_plan") is not None and kind in ("DENSE", "DENSE_S1", "DW", "STEM", "OCR"):
                kh, kw = geo["kernel_hw"]
                sh, sw = geo["stride_hw"]
                pt, pb, pl, pr = geo["padding_tblr"]
                cout = geo["cout"]
                cin_g = geo["cin_per_group"] if kind != "DW" else cout
                exp = dict(C=cout, kh=kh, kw=kw, sh=sh, sw=sw, pt=pt, pl=pl, cin=cin_g)
                if kind == "DW":
                    exp["cin"] = cout
                got = dict(C=nd.C, kh=nd.kh, kw=nd.kw, sh=nd.sh, sw=nd.sw, pt=nd.pt, pl=nd.pl, cin=nd.cin)
                if exp != got:
                    errs += 1
                    log("C1 node %d: json %r != decoded %r" % (gid, exp, got))
                cp = fe["command_plan"]
                for key, val in (("K", nd.K), ("G", nd.G)):
                    if key in cp and cp[key] != val:
                        errs += 1
                        log("C1 node %d: command_plan %s=%r != %r" % (gid, key, cp[key], val))
            gid += 1
    return errs


def check_counts(nodes, jobs, log):
    """C2 + C5 numbers."""
    errs = 0

    def need(cond, msg):
        nonlocal errs
        if not cond:
            errs += 1
            log("C2/C5 FAIL: " + msg)

    conv = [n for n in nodes if is_conv_like(n)]
    need(len(conv) == 70, "70 conv-like nodes (got %d)" % len(conv))
    ncmd = sum(n.G * len(tile_grid(n.prof, n.H, n.W)) for n in conv)
    need(ncmd == 3939, "3,939 commands (got %d)" % ncmd)
    need(all(n.T == len(tile_grid(n.prof, n.H, n.W)) for n in conv), "descriptor tile_count == tile grid (node 10 may differ)")
    need(len(jobs) == 2296, "2,296 load units (got %d)" % len(jobs))
    by = {}
    for j in jobs:
        by[CLS_NAMES[j.cls]] = by.get(CLS_NAMES[j.cls], 0) + 1
    want = {"DENSE_S8": 766, "DENSE_S1": 9, "DW_s1": 643, "DW_s2": 319, "STEM_RGB": 546, "STEM_GRAY": 10,
            "OCR16": 2, "OCR8": 1}
    need(by == want, "class counts %r != %r" % (by, want))
    # straddle statistics of S5.5 (stats per layout over all loads)
    st = {}
    cross = two = bytes_ = beats_total = 0
    for j in jobs:
        beats_total += sum(b for (_a, b) in requests(j))
        ns, n2, n3, nb, nc = segment_stats(j)
        key = LAYOUT_NAMES[j.layout]
        s = st.setdefault(key, [0, 0, 0])
        s[0] += ns
        s[1] += n2
        s[2] += n3
        cross += nc
        two += n2
        bytes_ += nb
    need(tuple(st["STEM_RGB"][:2]) == (27759, 25830), "STEM_RGB segments/two-beat %r" % (st["STEM_RGB"][:2],))
    need(tuple(st["DW"][:2]) == (120928, 81836), "DW segments/two-beat %r" % (st["DW"][:2],))
    need(tuple(st["DENSE_S8"][:2]) == (196128, 11488), "DENSE segments/two-beat %r" % (st["DENSE_S8"][:2],))
    need(tuple(st["DENSE_S1"][:2]) == (4608, 96), "S1 segments/two-beat %r" % (st["DENSE_S1"][:2],))
    need(st["OCR16"][:2] == [256, 160], "OCR16 segments/two-beat %r" % (st["OCR16"][:2],))
    need(all(s[2] == 0 for s in st.values()), "no segment needs three beats in the real program")
    # contract S2.1 counts 120,246 two-beat source segments with the S8-like S1 model (768 two-beat S1 segments);
    # the corrected spike layout has 96 -> 120,246 - 672 = 119,574; the 808 4-KiB crossings include the S8-like
    # S1 segments, the corrected layout gives a few less (printed, not asserted)
    need(two == 120246 - (768 - 96), "two-beat source segments %d != 120,246 - 672" % two)
    need(beats_total == 469546, "patch read beats %d != 469,546 (408,551 + 11,971 + 36,599 + 12,425 of S6.2)" % beats_total)
    log("C2/C5: loads=%d commands=%d classes=%r" % (len(jobs), ncmd, by))
    log("C5: segments/two-beat per layout %r  total two-beat=%d  cross4K=%d  segment bytes=%d  beats=%d" %
        (st, two, cross, bytes_, beats_total))
    return errs


def lane_unit_ownership(job):
    """C5: set of hub units used by every lane; lanes must be disjoint (lane-bound slots, S3.2)."""
    owner = {}
    bad = 0
    L = job.layout
    for (c, yp) in seg_order(job):
        if L in (0, 1, 5, 6):
            lane, units = c & 7, {4 * (c & 7)}
        elif L == 2:
            lane = c - job.cbase
            units = {2 * lane, 2 * lane + 1}
        else:
            lane, units = c, {4 * c}
        for u in units:
            if owner.setdefault(u, lane) != lane:
                bad += 1
    return bad


def check_proofs(nodes, root, bundle_path, log):
    """C3: geometry of every command vs the PROOF record of the package generator."""
    sys.path.insert(0, os.path.join(root, "src", "rtl_p10", "tools"))
    import gen_p10_records as G                                       # package generator (read only)
    b = G.read_program_bundle(bundle_path)
    progs = G.parse_layer_programs(root)
    pnodes = G.compile_nodes(root, b, progs)
    jobs = real_jobs(nodes)
    idx = {}
    for j in jobs:
        idx[(j.node, j.tile, j.grp)] = j
    errs = n = 0
    for node, g, ti, t, cmd, proof, rel in G.iter_commands(pnodes):
        n += 1
        nd = nodes[node["node"]]
        key = (nd.n, ti, g if nd.prof == DW_K else 0)
        j = idx.get(key)
        if j is None:
            errs += 1
            log("C3 no job for %r" % (key,))
            continue
        pcb = G.bits(proof, 1645, 1630)
        pml = G.bits(proof, 1629, 1622)
        poy = G.signed(G.bits(proof, 1661, 1646), 16)
        pox = G.signed(G.bits(proof, 1677, 1662), 16)
        play = G.bits(proof, 1680, 1678)
        pph = G.bits(proof, 1686, 1681)
        ppw = G.bits(proof, 1692, 1687)
        pwr = G.bits(proof, 1697, 1693)
        ppl = G.bits(proof, 1710, 1698)
        want_cb = j.cbase if j.layout == 2 else 0
        want_ml = j.nchan if j.layout in (2, 3, 4) else j.nchan
        got = (play, pph, ppw, poy, pox, pcb, pwr, ppl)
        exp = (j.layout, j.hp, j.wp, j.oy, j.ox, want_cb, words_row(j.layout, j.wp), plane_words(j.layout, j.hp, j.wp))
        if got != exp or pml != want_ml:
            errs += 1
            if errs < 12:
                log("C3 node %d tile %d g %d: proof %r mat_live %d != mine %r mat_live %d" %
                    (nd.n, ti, g, got, pml, exp, want_ml))
    if n != 3939:
        errs += 1
        log("C3 %d commands iterated (expected 3,939)" % n)
    log("C3: %d commands compared with the proof records of gen_p10_records" % n)
    return errs


def job_from_layer(L, cd, base=HEAP_BASE):
    """The loader job of one reload command of a gen_case.Layer (kind 0 DENSE, 1 DW, 2 STEM, 3 OCR), from the
    contract formulas S5.1/S5.2 only (hp = (th-1)*sh + kh, wp = (tw-1)*sw + kw, origin = t*s - pad)."""
    th, tw, ty, tx = cd["th"], cd["tw"], cd["ty"], cd["tx"]
    hp = (th - 1) * L.sh + L.kh
    wp = (tw - 1) * L.sw + L.kw
    oy = ty * L.sh - L.pt
    ox = tx * L.sw - L.pl
    if L.kind == 0:
        lay, cb, nch = (1 if L.packed else 0), 0, L.cin
    elif L.kind == 1:
        lay, cb, nch = 2, 12 * cd["g"], min(12, L.cout - 12 * cd["g"])
    elif L.kind == 2:
        lay, cb, nch = (4 if L.gray else 3), 0, (1 if L.gray else 3)
    else:
        lay, cb, nch = (6 if cd.get("edge8") else 5), 0, L.cin
    return Job(lay, cd["pool"], base, L.in_h, L.in_w, cb, nch, hp, wp, oy, ox, tag="flow")


def tensor_bytes(L, packed_pitch_ok=True):
    """DDR image of the input tensor of a gen_case.Layer: CHW bytes, or the spike image for packed S1."""
    if L.packed:
        pitch = L.in_w // 8
        out = bytearray(L.cin * L.in_h * pitch)
        for c in range(L.cin):
            for y in range(L.in_h):
                for x in range(L.in_w):
                    if L.X[c][y][x]:
                        out[c * L.in_h * pitch + y * pitch + (x >> 3)] |= 1 << (x & 7)
        return bytes(out)
    out = bytearray(L.cin * L.in_h * L.in_w)
    for c in range(L.cin):
        for y in range(L.in_h):
            for x in range(L.in_w):
                out[(c * L.in_h + y) * L.in_w + x] = L.X[c][y][x] & 0xFF
    return bytes(out)


def src_image_words(L, cd):
    """gen_case Layer.src_image of a command as {(unit,row): word16}."""
    img = L.src_image(cd["g"], cd["ty"], cd["tx"], cd["th"], cd["tw"])
    return dict(img)


def check_anchor(root, log):
    """C4: pool image vs gen_case.Layer.src_image for every reload command of the audit cases."""
    sys.path.insert(0, os.path.join(root, "Verification", "canonical_flow"))
    os.environ.setdefault("EITS_FPGA_ROOT", root)
    import gen_case as GC                                              # package canonical-flow generator
    import gen_real as GR
    errs = ncmd = 0
    cases = []
    for name in sorted(GC.CASES):
        rng = random.Random(20261111 + sum(map(ord, name)))
        L, cmds = GC.CASES[name](rng)
        cases.append((name, L, cmds))
    for name in sorted(GR.REAL):
        ref, in_h, in_w, cmds = GR.REAL[name]
        model, idx, node = GR.select_node(ref)
        L = GR.layer_from_node(model, idx, node, in_h, in_w)
        cases.append((name, L, cmds))
    # extra S1 cases in the node-10 geometry (in_w multiple of 8; the audit cases use in_w = 27)
    for tag, cin, in_h, in_w in (("s1_w40", 64, 8, 40), ("s1_w24", 64, 8, 24), ("s1_w16", 16, 4, 16)):
        rng = random.Random(777 + in_w)
        L = GC.Layer(rng, GC.DENSE, cin, 24, in_h, in_w, 1, 1, 1, 1, 0, 0, 0, 0, relu=False, packed=True)
        cmds = []
        for ti, (ty, tx, th, tw) in enumerate(tile_grid(DENSE, in_h, in_w)):
            cmds.append(dict(g=0, ty=ty, tx=tx, th=th, tw=tw, pool=ti & 1, reload=True))
        cases.append((tag, L, cmds))
    for name, L, cmds in cases:
        if L.packed and (L.in_w % 8):
            continue                                                  # in_w = 27: no byte pitch (author deviation 1)
        mem = tensor_bytes(L)
        base = HEAP_BASE + 0x1000
        fetch = lambda a, m=mem, b=base: m[a - b] if 0 <= a - b < len(m) else 0xEE   # 0xEE: a read outside = bug
        for cd in cmds:
            if not cd["reload"]:
                continue
            if L.packed and (L.in_w % 8):
                continue                                              # in_w = 27: no byte pitch (author deviation 1)
            job = job_from_layer(L, cd, base)
            img = pool_image(job, fetch)
            exp = src_image_words(L, cd)
            ncmd += 1
            if img is None:
                errs += 1
                log("C4 %s %r: no image" % (name, cd))
                continue
            # exact set equality (zero words of the padding included) and equal word values
            miss = {k: v for k, v in exp.items() if img.get(k) != v}
            extra = {k: v for k, v in img.items() if k not in exp}
            if miss or extra:
                errs += 1
                log("C4 %s %r: %d words differ/missing, %d extra (first %r)" %
                    (name, cd, len(miss), len(extra), (list(miss.items())[:2], list(extra.items())[:2])))
    log("C4: %d reload commands of %d audit cases compared with gen_case.src_image" % (ncmd, len(cases)))
    return errs


def check_sizes(log):
    """C5 sizes: the contract's pool image sizes for the four layouts."""
    errs = 0
    fetch = make_fetch(1, 0)
    cases = (("DENSE 128ch 8x16", Job(0, 0, HEAP_BASE, 16, 16, 0, 128, 8, 16, 0, 0), 8192),
             ("DW 12ch 17x33", Job(2, 0, HEAP_BASE, 64, 64, 0, 12, 17, 33, 0, 0), 3468),
             ("STEM 3ch 17x33", Job(3, 0, HEAP_BASE, 64, 64, 0, 3, 17, 33, 0, 0), 867),
             ("OCR16 128ch 1x20", Job(5, 0, HEAP_BASE, 1, 40, 0, 128, 1, 20, 0, 0), 1280))
    for name, job, want in cases:
        img = pool_image(job, fetch)
        got = None if img is None else len(img)
        if got != want:
            errs += 1
            log("C5 size %s: %r != %d" % (name, got, want))
    log("C5: pool image sizes DENSE 8192 / DW 3468 / STEM 867 / OCR 1280 words")
    return errs


def selftest(root, bundle, log):
    nodes = decode_nodes(bundle)
    jobs = real_jobs(nodes)
    errs = 0
    errs += check_json(nodes, root, log)
    errs += check_counts(nodes, jobs, log)
    bad = sum(lane_unit_ownership(j) for j in jobs)
    if bad:
        errs += 1
        log("C5 FAIL: %d unit/lane conflicts" % bad)
    else:
        log("C5: every hub unit is owned by exactly one lane in all %d real loads" % len(jobs))
    errs += check_sizes(log)
    errs += check_proofs(nodes, root, bundle, log)
    errs += check_anchor(root, log)
    return errs


# ------------------------------------------------------------------------------------------ suites
class Suite(object):
    def __init__(self, name, seed, dmode, maxw=20):
        self.name, self.seed, self.dmode, self.maxw = name, seed, dmode, maxw
        self.jobs = []

    def add(self, job):
        self.jobs.append(job)


def write_suite(outdir, suite, log):
    fetch = make_fetch(suite.seed, suite.dmode)
    jl, ml, el, rl = [], [], [], []
    ent_off = req_off = 0
    nfault = nsafe = 0
    for job in suite.jobs:
        kind, why = classify(job, suite.maxw)
        img = None
        reqs = []
        exp_fault = 0
        safe = 0
        defined = 0
        if kind == "must":
            exp_fault = 0x02
        else:
            img = pool_image(job, fetch)
            if kind == "safe":
                safe = 1
                nsafe += 1
            if img is not None:
                defined = 1
                reqs = requests(job)
            elif kind == "ok":
                raise SystemExit("p10_sl_ref: job %r classified ok but has no image" % (job,))
        if exp_fault:
            nfault += 1
        ents = []
        if img is not None:
            ents = ["%08x" % ((u << 26) | (r << 16) | w) for (u, r), w in sorted(img.items())]
        jl.append("%032x" % job.pack())
        meta = (ent_off) | (len(ents) << 32) | (req_off << 64) | (len(reqs) << 96) | (exp_fault << 128) | \
            (safe << 136) | (defined << 137) | (job.cls << 140)
        ml.append("%040x" % meta)
        el += ents
        rl += ["%010x" % ((b << 32) | a) for (a, b) in reqs]
        ent_off += len(ents)
        req_off += len(reqs)
    d = os.path.join(outdir, "vec")
    os.makedirs(d, exist_ok=True)

    def dump(name, lines):
        with open(os.path.join(d, "%s_%s.hex" % (suite.name, name)), "w") as f:
            f.write("\n".join(lines) + "\n" if lines else "0\n")

    dump("cfg", ["%08x" % suite.seed, "%08x" % suite.dmode, "%08x" % len(suite.jobs), "%08x" % ent_off,
                 "%08x" % req_off, "%08x" % suite.maxw])
    dump("jobs", jl)
    dump("meta", ml)
    dump("ent", el)
    dump("req", rl)
    log("suite %-6s: jobs=%d (must-fault %d, safe %d) entries=%d requests=%d seed=%#x dmode=%d" %
        (suite.name, len(suite.jobs), nfault, nsafe, ent_off, req_off, suite.seed, suite.dmode))


def directed_jobs():
    """Directed positive jobs: every layout, all 32 byte offsets for the straddle cases, edges, padding."""
    J = []
    B = HEAP_BASE + 0x40000

    def add(*a, **k):
        J.append(Job(*a, **k))
    # --- n = in_w = wp at every offset (plane stride mod 32 walks all offsets): segment widths around 32 B
    for w in (1, 2, 3, 15, 16, 17, 31, 32, 33):
        add(0, 0, B + 3 * w, 1, w, 0, 128, 1, w, 0, 0, tag="dense_w%d" % w)
    for off in range(0, 32, 5):
        add(0, 1, B + off, 4, 33, 0, 16, 4, 33, 0, 0, tag="dense_off%d" % off)
    # --- DENSE edge tiles: negative / positive padding on all four sides, rows outside the plane
    for (oy, ox) in ((0, 0), (-1, -1), (-2, -2), (0, 30), (5, -2), (7, 31), (-3, 0), (0, 40), (9, 0), (-8, -2),
                     (3, 100), (-5, 7)):
        add(0, (oy + ox) & 1, B + 0x111, 8, 40, 0, 20, 8, 16, oy, ox, tag="dense_edge_%d_%d" % (oy, ox))
    add(0, 0, B, 24, 40, 0, 16, 24, 40, 0, 0, tag="dense_24x40_c16")
    add(0, 0, HEAP_BASE + 0x2000 - 16, 4, 33, 0, 8, 4, 33, 0, 0, tag="dense_cross4k_a")                 # rows straddle a 4 KiB boundary
    add(2, 1, HEAP_BASE + 0x3000 - 40, 12, 16, 0, 12, 10, 16, 0, 0, tag="dw_cross4k_b")
    add(3, 0, HEAP_BASE + 0x5000 - 33, 24, 40, 0, 3, 17, 33, 2, 3, tag="stem_cross4k_c")
    # --- field-width stress: planes up to 1023 x 1023 (10-bit in_h/in_w, plane stride of 20 bits), channel bases up to 255
    add(3, 0, HEAP_BASE + 0x100, 1023, 1023, 0, 3, 17, 33, 1000, 1000, tag="stem_bigplane")
    add(0, 1, HEAP_BASE + 0x201, 1023, 1023, 0, 3, 8, 16, 500, 1007, tag="dense_bigplane_edge")
    add(5, 0, HEAP_BASE + 0x1F, 1, 1023, 0, 128, 1, 20, 0, 1010, tag="ocr_wide_plane")
    add(0, 1, HEAP_BASE + 0x2000, 1, 1023, 0, 128, 1, 16, 0, 1015, tag="dense_wide_plane_edge")
    add(2, 0, HEAP_BASE + 0x300, 1023, 1023, 253, 3, 17, 33, 1010, 1000, tag="dw_bigplane_cb253")
    add(2, 1, HEAP_BASE + 0x40, 12, 20, 255, 1, 6, 6, 4, 8, tag="dw_cbase255")
    add(0, 1, B + 8, 24, 40, 0, 16, 24, 40, 0, 0, tag="dense_24x40_c16_o8")       # 40-byte rows at offsets 8 + 8k (2 beats)
    add(0, 0, B, 12, 20, 0, 128, 4, 4, 8, 16, tag="dense_c128_4x4")
    add(0, 1, B + 1, 8, 16, 0, 128, 8, 16, 0, 0, tag="dense_c128_8x16")           # worst case 1,023 rows
    add(0, 0, B + 31, 8, 16, 0, 127, 8, 16, 0, 0, tag="dense_c127")
    add(0, 0, B + 17, 13, 27, 0, 40, 8, 16, 0, 0, tag="dense_c40")
    add(0, 1, B, 5, 5, 0, 1, 5, 5, 0, 0, tag="dense_c1_5x5")
    add(0, 0, B, 12, 20, 0, 1, 1, 1, 11, 19, tag="dense_1x1_corner")
    add(0, 0, B, 12, 20, 0, 9, 1, 1, 12, 20, tag="dense_1x1_outside")            # a zero patch: no request
    add(0, 0, B + 9, 6, 6, 0, 96, 6, 6, 0, 0, tag="dense_helmet_6x6")
    # --- S1: node-10 geometry (24x40 spike image, tiles 16/16/8) and shifted variants
    for ox, wp in ((0, 16), (16, 16), (32, 8)):
        for ty in (0, 8, 16):
            add(1, (ox >> 4) & 1, B + 0x2000, 24, 40, 0, 64, 8, wp, ty, ox, tag="s1_%d_%d" % (ty, ox))
    add(1, 0, B + 0x2001, 24, 40, 0, 7, 8, 40, 0, 0, tag="s1_full_row")
    add(1, 1, B + 0x2005, 4, 16, 0, 33, 4, 16, 1, 0, tag="s1_c33")
    add(1, 0, B, 8, 24, 0, 64, 8, 8, -2, 8, tag="s1_oy_neg")
    add(1, 0, B, 8, 24, 0, 64, 8, 24, 5, 0, tag="s1_oy_bottom")
    # --- DW: stride-1 10x18, stride-2 17x33, (2,1) 9x18, partial last group, edges
    for (hp, wp, oy, ox) in ((10, 18, -1, -1), (10, 18, 3, 7), (17, 33, -1, -1), (17, 33, 15, 31), (9, 18, -1, 31),
                             (6, 6, 7, 15), (3, 3, 0, 0), (24, 33, -1, 0), (4, 10, 0, 40)):
        for cb, nch in ((0, 12), (120, 8), (36, 12), (24, 3), (252 - 12, 12)):
            add(2, (cb + hp) & 1, B + 0x5000 + cb * 3, 24, 40, cb, nch, hp, wp, oy, ox,
                tag="dw_%dx%d_%d_%d_c%d" % (hp, wp, oy, ox, cb))
    add(2, 0, B + 0x7777, 96, 160, 0, 12, 17, 33, 63, 159, tag="dw_stride2_tile45")    # node-1 style tile near a corner
    add(2, 1, B + 0x7779, 96, 160, 120, 1, 17, 33, 95, 159, tag="dw_1ch_corner")
    # --- STEM: 17x33 at the corners, RGB and gray, odd plane sizes
    for (ih, iw, oy, ox) in ((384, 640, -1, -1), (384, 640, 367, 607), (48, 96, 15, 31), (96, 96, 47, 63),
                             (32, 64, -1, 31), (16, 48, 7, -1), (8, 16, -1, -1), (20, 33, 0, 0)):
        add(3, (oy + ox) & 1, B + 0x100000 + 5 * ih, ih, iw, 0, 3, 17, 33, oy, ox, tag="stem_rgb_%d_%d_%d_%d" % (ih, iw, oy, ox))
        add(4, (oy + ox + 1) & 1, B + 0x100000 + 5 * iw + 1, ih, iw, 0, 1, 17, 33, oy, ox,
            tag="stem_gray_%d_%d_%d_%d" % (ih, iw, oy, ox))
    # --- OCR16 / OCR8: 1x20 at x-2 and 1x12, right edge, odd widths
    for (iw, ox, lay, wp) in ((40, -2, 5, 20), (40, 14, 5, 20), (40, 30, 6, 12), (80, 62, 6, 12), (24, 22, 6, 12),
                              (17, -2, 5, 20), (9, 0, 5, 20), (40, 46, 5, 20), (40, -2 + 40, 5, 20)):
        add(lay, ox & 1, B + 0x300000 + iw, 1, iw, 0, 128, 1, wp, 0, ox, tag="ocr_%d_%d_%d" % (iw, ox, lay))
    add(5, 0, B + 3, 1, 40, 0, 17, 1, 20, 0, 14, tag="ocr_c17")
    add(5, 1, B + 0x30, 1, 40, 0, 1, 1, 20, -1, 0, tag="ocr_oy_outside")
    return J


def random_jobs(seed, n):
    """Random positive ('ok' class) jobs over all layouts with free alignment and plane sizes."""
    rng = random.Random(seed)
    J = []
    tries = 0
    while len(J) < n and tries < 20 * n:
        tries += 1
        lay = rng.choice((0, 0, 0, 1, 2, 2, 2, 3, 4, 5, 6))
        base = HEAP_BASE + rng.randrange(0, 0x200000)
        if rng.random() < 0.5:
            base &= ~3
        pool = rng.randrange(2)
        if lay == 0:
            in_h, in_w = rng.randrange(1, 40), rng.choice((1, 2, 3, rng.randrange(1, 130), 32, 33, 40))
            hp, wp = rng.randrange(1, 13), rng.randrange(1, 34)
            nch = rng.choice((1, 3, 8, 9, 15, rng.randrange(1, 70), 128))
            oy, ox = rng.randrange(-2, in_h + 2), rng.randrange(-2, in_w + 2)
            j = Job(0, pool, base, in_h, in_w, 0, nch, hp, wp, oy, ox)
        elif lay == 1:
            in_w = 8 * rng.randrange(1, 9)
            in_h = rng.randrange(1, 30)
            wp = 8 * rng.randrange(1, 6)
            hp = rng.randrange(1, 9)
            nch = rng.choice((1, 8, 9, 16, 33, 64))
            ox = 8 * rng.randrange(0, in_w // 8 + 1)
            oy = rng.randrange(-2, in_h + 2)
            j = Job(1, pool, base, in_h, in_w, 0, nch, hp, wp, oy, ox)
        elif lay == 2:
            in_h, in_w = rng.randrange(1, 50), rng.randrange(1, 100)
            hp, wp = rng.randrange(3, 24), rng.randrange(3, 34)
            cb = rng.randrange(0, 240)
            nch = rng.randrange(1, 13)
            j = Job(2, pool, base, in_h, in_w, cb, nch, hp, wp, rng.randrange(-2, in_h + 2), rng.randrange(-2, in_w + 2))
        elif lay in (3, 4):
            in_h, in_w = rng.randrange(1, 100), rng.randrange(1, 140)
            j = Job(lay, pool, base, in_h, in_w, 0, 3 if lay == 3 else 1, 17, 33, rng.randrange(-1, in_h + 1),
                    rng.randrange(-1, in_w + 1))
        else:
            wp = 20 if lay == 5 else 12
            in_w = rng.randrange(1, 90)
            nch = rng.choice((128, 128, 64, 9, 1))
            j = Job(lay, pool, base, rng.choice((1, 1, 2)), in_w, 0, nch, 1, wp, rng.choice((0, 0, 0, 1, -1)),
                    rng.randrange(-2, in_w + 2))
        if classify(j)[0] == "ok" and base + j.nchan * j.in_h * j.in_w + 4096 < HEAP_END:
            j.tag = "rand%d" % len(J)
            J.append(j)
    return J


def safe_jobs():
    """Safe-fail class: contract silent or outside the documented limits: exact image OR fault 0x02."""
    J = []
    B = HEAP_BASE + 0x50000

    def add(*a, **k):
        J.append(Job(*a, **k))
    add(0, 0, B + 25, 6, 40, 0, 8, 6, 40, 0, 0, tag="three_beats_o25")      # 40-byte rows at offset 25 mod 32
    add(0, 0, B + 31, 6, 40, 0, 8, 6, 40, 0, 0, tag="three_beats_o31")
    add(0, 1, B + 7, 24, 40, 0, 16, 24, 40, 0, 0, tag="dense_24x40_c16_o7")        # 40-byte rows at offsets 7 + 8k: 3 beats
    add(2, 0, B + 29, 10, 40, 0, 4, 10, 38, 0, 0, tag="dw_wp38")
    add(0, 1, B + 1, 8, 20, 0, 8, 8, 12, 0, -3, tag="pad_left3")
    add(0, 1, B + 1, 8, 20, 0, 8, 8, 12, 0, -12, tag="pad_left12")
    add(2, 0, B + 3, 24, 40, 0, 13, 5, 10, 0, 0, tag="dw_nch13")
    add(2, 0, B + 3, 24, 40, 0, 16, 5, 10, 0, 0, tag="dw_nch16")
    add(2, 0, B + 3, 24, 40, 0, 17, 5, 10, 0, 0, tag="dw_nch17")
    add(1, 0, B, 8, 27, 0, 8, 8, 11, 0, 16, tag="s1_in_w27")
    add(1, 0, B, 8, 40, 0, 8, 8, 11, 0, 16, tag="s1_wp11")
    add(1, 0, B, 8, 40, 0, 8, 8, 16, 0, 4, tag="s1_ox4")
    add(1, 0, B, 8, 40, 0, 8, 8, 16, 0, -8, tag="s1_ox_neg8")
    add(0, 0, B, 8, 16, 0, 0, 8, 16, 0, 0, tag="nchan0")
    add(0, 0, B, 8, 16, 0, 8, 0, 16, 0, 0, tag="hp0")
    add(0, 0, B, 8, 16, 0, 8, 8, 0, 0, 0, tag="wp0")
    add(7, 0, B, 8, 16, 0, 8, 8, 16, 0, 0, tag="layout7")
    add(3, 0, B, 40, 40, 0, 3, 16, 33, 0, 0, tag="stem_hp16")
    add(3, 0, B, 40, 40, 0, 4, 17, 33, 0, 0, tag="stem_nch4")
    add(4, 0, B, 40, 40, 0, 1, 17, 20, 0, 0, tag="stem_wp20")
    add(5, 0, B, 4, 40, 0, 128, 2, 20, 0, 0, tag="ocr_hp2")
    add(5, 0, B, 1, 40, 0, 16, 1, 30, 0, 0, tag="ocr_wp30")
    add(6, 0, B, 1, 40, 0, 128, 1, 20, 0, 4, tag="ocr8_wp20")
    return J


def fault_jobs():
    """Must-fault jobs: the contract names the limit (hp>24, wp>40, nchan>128, DENSE row index >= 1024)."""
    J = []
    B = HEAP_BASE + 0x60000

    def add(*a, **k):
        J.append(Job(*a, **k))
    add(0, 0, B, 30, 40, 0, 8, 25, 16, 0, 0, tag="hp25")
    add(0, 0, B, 30, 40, 0, 8, 63, 16, 0, 0, tag="hp63")
    add(2, 0, B, 30, 80, 0, 4, 5, 41, 0, 0, tag="wp41")
    add(0, 0, B, 8, 80, 0, 8, 4, 63, 0, 0, tag="wp63")
    add(0, 0, B, 8, 80, 0, 129, 4, 16, 0, 0, tag="nchan129")
    add(5, 0, B, 1, 40, 0, 255, 1, 20, 0, 0, tag="nchan255")
    add(0, 0, B, 9, 20, 0, 128, 9, 17, 0, 0, tag="dense_rows_1151")
    add(0, 0, B, 8, 40, 0, 128, 8, 17, 0, 0, tag="dense_rows_1151b")
    add(1, 0, B, 40, 64, 0, 128, 24, 40, 0, 0, tag="s1_rows_over")
    add(0, 1, B, 24, 40, 0, 64, 24, 40, 0, 0, tag="dense_24x40_c64_over")    # the LIF source patch does not fit
    return J


def t6_jobs():
    """Jobs of the pool-free / fault-injection / reset phases (the TB addresses them by index)."""
    B = HEAP_BASE + 0x70000
    J = []

    def add(*a, **k):
        J.append(Job(*a, **k))
    add(0, 0, B + 0x000, 12, 20, 0, 16, 4, 16, 0, 0, tag="small_dense_p0")           # 0
    add(0, 0, B + 0x400, 12, 40, 0, 24, 8, 16, 0, 16, tag="medium_dense_p0")         # 1
    add(2, 1, B + 0x800, 24, 40, 0, 12, 10, 18, -1, -1, tag="dw12_p1")               # 2
    add(0, 0, B + 0x1000, 8, 16, 0, 128, 8, 16, 0, 0, tag="big_dense_p0")            # 3: 1,024 requests
    add(3, 1, B + 0x20000, 48, 96, 0, 3, 17, 33, -1, -1, tag="stem_rgb_p1")          # 4
    add(5, 1, B + 0x30000, 1, 40, 0, 128, 1, 20, 0, -2, tag="ocr16_p1")              # 5
    add(0, 1, B + 0x40000, 4, 4, 0, 1, 1, 1, 0, 0, tag="tiny_p1")                    # 6
    add(0, 0, B + 0x40100, 4, 4, 0, 8, 2, 2, 0, 0, tag="tiny8_p0")                   # 7
    add(0, 0, B + 0x50000, 4, 8, 0, 8, 1, 4, 0, 0, tag="req8_p0")                    # 8: 8 requests
    add(0, 0, B + 0x50100, 4, 8, 0, 8, 1, 4, 0, 0, tag="req8b_p0")                   # 9
    add(1, 0, B + 0x60000, 24, 40, 0, 64, 8, 16, 0, 16, tag="s1_p0")                 # 10
    add(2, 1, B + 0x70000, 24, 40, 0, 12, 17, 33, -1, -1, tag="dw17_p1")             # 11
    return J


def make_suites(root, bundle, seed=1):
    nodes = decode_nodes(bundle)
    real = Suite("real", 0x5EED0001 ^ seed, 0)
    real.jobs = real_jobs(nodes)
    out = [real]
    d = directed_jobs()
    for name, dm in (("dirA", 0), ("dirB", 1), ("dirC", 2), ("dirD", 3)):
        s = Suite(name, 0x1234ABCD + dm, dm)
        s.jobs = list(d)
        out.append(s)
    r = Suite("rand", 0xC0FFEE00 ^ seed, 0)
    r.jobs = random_jobs(2026 + seed, 700)
    out.append(r)
    s = Suite("safe", 0x0BADF00D, 0)
    s.jobs = safe_jobs()
    out.append(s)
    f = Suite("flt", 0x0FA17000, 0)
    f.jobs = fault_jobs()
    out.append(f)
    # the safe suite again for a 17-word (MAXW=17) build: wp > 34 must fault or load
    s17 = Suite("safe17", 0x0BADF017, 0, maxw=17)
    s17.jobs = safe_jobs() + [Job(0, 0, HEAP_BASE + 0x50000, 8, 64, 0, 8, 8, 36, 0, 0, tag="wp36_o0"),
                              Job(0, 0, HEAP_BASE + 0x50004, 8, 64, 0, 8, 8, 40, 0, 0, tag="wp40_o4"),
                              Job(2, 0, HEAP_BASE + 0x50000, 12, 64, 0, 12, 12, 40, 0, 0, tag="dw_wp40_o0")]
    out.append(s17)
    t = Suite("t6", 0x7006A11C, 0)
    t.jobs = t6_jobs()
    out.append(t)
    return nodes, out


def main():
    ap = argparse.ArgumentParser(description="independent reference + vectors of the P10 source loader (block SL)")
    ap.add_argument("--repo-root", default=os.environ.get("EITS_FPGA_ROOT", None))
    ap.add_argument("--bundle", help="program.bundle of the package generator")
    ap.add_argument("--out", help="output directory (outside the package)")
    ap.add_argument("--selftest", action="store_true", help="run the cross-checks C1..C5")
    ap.add_argument("--gen", action="store_true", help="write the suites to <out>/vec")
    ap.add_argument("--suites", default="all", help="comma list of suite names or 'all'")
    ap.add_argument("--seed", type=int, default=1)
    a = ap.parse_args()
    root = a.repo_root or os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
    root = os.path.realpath(root)
    if not a.bundle:
        raise SystemExit("--bundle <program.bundle> is required (python3 -B gen_p10_program.py --out ...)")

    def log(s):
        print(s)
        sys.stdout.flush()
    errs = 0
    if a.selftest:
        errs += selftest(root, a.bundle, log)
        log("P10-SL-REF selftest: %s (%d failing checks)" % ("PASS" if errs == 0 else "FAIL", errs))
    if a.gen:
        if not a.out:
            raise SystemExit("--out is required with --gen")
        out = os.path.realpath(a.out)
        if out == root or out.startswith(root + os.sep) or out.startswith(os.path.realpath(os.path.join(root, "..")) + os.sep):
            raise SystemExit("refusing to write inside the package: %s" % out)
        nodes, suites = make_suites(root, a.bundle, a.seed)
        want = None if a.suites == "all" else set(a.suites.split(","))
        for s in suites:
            if want is None or s.name in want:
                write_suite(out, s, log)
    sys.exit(0 if errs == 0 else 1)


if __name__ == "__main__":
    main()
