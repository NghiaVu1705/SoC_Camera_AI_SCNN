#!/usr/bin/env python3
"""source_loader_ref.py - reference model of eits_p10_source_loader (RTL Plan P12-04, VM-15).

stdlib only, python3 -B.  Importable library used by source_loader_vectors.py and
source_loader_anchor.py; nothing here reads or writes anything but its arguments.

Contents
  * DDR content model shared with the testbench (mix32 / ddr_byte): the testbench DDR
    returns byte(seed, address) for every address, so a wrongly addressed or wrongly
    aligned read can never match by accident;
  * pool_image(): the pool word placement written from Spec D.12 / Table icd:pool
    (layout 0 DENSE S8, 1 DENSE S1, 2 DW, 3/4 STEM RGB/gray, 5/6 OCR16/OCR8; word =
    16 bit, even x in the low byte, positions outside the input plane are zero);
    this is an independent implementation, it does not use p10_model.pool_image_g and
    it is cross-checked against Verification/canonical_flow/gen_case.py src_image
    (source_loader_anchor.py);
  * derive_loads(): the 2,296 pool loads of the 3,939 commands of the 84-node program
    (gen_p10_records.iter_commands order plus the per-tile / per-(tile,group) load rule
    of Spec D.12), with the patch geometry computed from the descriptor / parameter
    words (S5.2) and compared with the proof record of the generator;
  * segments(): the DDR requests of a load in the order of contract S3.2.1;
  * t_model(): cycle model of the lane-bound slot loader (contract S3.2, LAT = 12,
    2-cycle commit), used as the T_load reference of the testbench.
"""
import os
import sys

sys.dont_write_bytecode = True

HEAP_BASE = 0x10000000
M32 = 0xFFFFFFFF
M64 = 0xFFFFFFFFFFFFFFFF
LAYOUT_NAME = {0: "DENSE_S8", 1: "DENSE_S1", 2: "DW", 3: "STEM_RGB", 4: "STEM_GRAY",
               5: "OCR16", 6: "OCR8"}
KIND_DENSE, KIND_DW, KIND_STEM, KIND_OCR = 0, 1, 2, 3
FLAG_PACKED_S1 = 1 << 2
FLAG_STEM_GRAY = 1 << 5


# --------------------------------------------------------------------------- hashes
def mix32(x):
    x &= M32
    x ^= x >> 16
    x = (x * 0x7FEB352D) & M32
    x ^= x >> 15
    x = (x * 0x846CA68B) & M32
    x ^= x >> 16
    return x


def mix64(x):
    """splitmix64 finaliser (same in the testbench)."""
    x = (x + 0x9E3779B97F4A7C15) & M64
    x = ((x ^ (x >> 30)) * 0xBF58476D1CE4E5B9) & M64
    x = ((x ^ (x >> 27)) * 0x94D049BB133111EB) & M64
    return x ^ (x >> 31)


_DDR_CACHE = {}


def ddr_word(seed, widx):
    """32-bit little-endian word number widx (byte address >> 2) of the synthetic DDR."""
    k = (seed, widx)
    v = _DDR_CACHE.get(k)
    if v is None:
        if len(_DDR_CACHE) > 4000000:
            _DDR_CACHE.clear()
        v = _DDR_CACHE[k] = mix32((widx & M32) ^ ((seed * 0x9E3779B1) & M32))
    return v


def ddr_byte(seed, addr):
    return (ddr_word(seed, addr >> 2) >> (8 * (addr & 3))) & 0xFF


def word_sig(unit, row, word):
    """signature term of one pool word (the testbench sums these modulo 2^64)."""
    return mix64(((unit & 0x3F) << 26) | ((row & 0x3FF) << 16) | (word & 0xFFFF))


def req_sig_step(sig, addr_aligned, beats):
    return mix64((sig + ((addr_aligned >> 5) << 1 | (beats - 1)) + 1) & M64)


# --------------------------------------------------------------------------- D.12 image
def _pix(job, c, py, px):
    """S8 value (0..255) of patch position (c, py, px) or 0 outside the input plane.
    job["fetch8"](c, y, x) overrides the synthetic DDR (used by the anchor check)."""
    y = job["oy"] + py
    x = job["ox"] + px
    if y < 0 or x < 0 or y >= job["in_h"] or x >= job["in_w"]:
        return 0
    f = job.get("fetch8")
    if f is not None:
        return f(c, y, x) & 0xFF
    return ddr_byte(job["seed"], job["src_base"] + c * job["in_h"] * job["in_w"] + y * job["in_w"] + x)


def _bit(job, c, py, px):
    """spike bit of the packed-S1 source image at patch position (c, py, px)."""
    y = job["oy"] + py
    x = job["ox"] + px
    if y < 0 or x < 0 or y >= job["in_h"] or x >= job["in_w"]:
        return 0
    f = job.get("fetch1")
    if f is not None:
        return f(c, y, x) & 1
    pitch = job["in_w"] // 8
    byte = ddr_byte(job["seed"], job["src_base"] + c * job["in_h"] * pitch + y * pitch + (x >> 3))
    return (byte >> (x & 7)) & 1


def pool_image(job):
    """{(unit, row): word16} written for one pool load.  job keys: layout, nchan, cbase, hp,
    wp, oy, ox, in_h, in_w, src_base, seed (Spec D.12, Table icd:pool)."""
    lay, hp, wp = job["layout"], job["hp"], job["wp"]
    img = {}
    if lay in (0, 3, 4, 5, 6):                       # DENSE S8 / STEM / OCR: unit 4(c%8)+(Wd>>10)
        words_row = (wp + 1) // 2
        plane_words = hp * words_row
        for c in range(job["nchan"]):
            for py in range(hp):
                for j in range(words_row):
                    wd = (c >> 3) * plane_words + py * words_row + j
                    lo = _pix(job, c, py, 2 * j)
                    hi = _pix(job, c, py, 2 * j + 1) if 2 * j + 1 < wp else 0
                    key = (4 * (c % 8) + (wd >> 10), wd % 1024)
                    assert key not in img
                    img[key] = lo | (hi << 8)
    elif lay == 1:                                    # DENSE S1: bit px%16 of word px>>4
        words_row = (wp + 15) // 16
        plane_words = hp * words_row
        for c in range(job["nchan"]):
            for py in range(hp):
                for j in range(words_row):
                    wd = (c >> 3) * plane_words + py * words_row + j
                    w = 0
                    for b in range(16):
                        if 16 * j + b < wp:
                            w |= _bit(job, c, py, 16 * j + b) << b
                    key = (4 * (c % 8) + (wd >> 10), wd % 1024)
                    assert key not in img
                    img[key] = w
    elif lay == 2:                                    # DW: unit 2(c-cbase)+(ys%2), row (ys>>1)*Ww+(xs>>1)
        ww = (wp + 1) // 2
        for lane in range(job["nchan"]):
            c = job["cbase"] + lane
            for ys in range(hp):
                for j in range(ww):
                    lo = _pix(job, c, ys, 2 * j)
                    hi = _pix(job, c, ys, 2 * j + 1) if 2 * j + 1 < wp else 0
                    key = (2 * lane + (ys % 2), (ys >> 1) * ww + j)
                    assert key not in img
                    img[key] = lo | (hi << 8)
    else:
        raise ValueError("layout %r" % lay)
    return img


def image_sig(img):
    s = 0
    for (u, r), w in img.items():
        s = (s + word_sig(u, r, w)) & M64
    return s


# --------------------------------------------------------------------------- segments (S3.2.1 / S5.5)
def segments(job):
    """DDR requests of one load, in issue order: list of (lane, py, c, addr, nbytes, beats)
    for the segments that have data, plus the list of all segments (incl. zero rows)
    as (lane, has_data, beats) for the timing model.  addr = byte address of the first
    live byte, beats = 32-byte beats covered."""
    lay, hp, wp = job["layout"], job["hp"], job["wp"]
    in_h, in_w, ox, oy = job["in_h"], job["in_w"], job["ox"], job["oy"]
    x0 = max(ox, 0)
    x1 = min(ox + wp, in_w)
    ncol = x1 - x0
    s1 = (lay == 1)
    if s1:
        pitch = in_w // 8
        nbytes = (ncol + 7) // 8 if ncol > 0 else 0
        xb = x0 >> 3
    else:
        pitch = in_w
        nbytes = ncol if ncol > 0 else 0
        xb = x0
    base = job["src_base"]
    order = []
    if lay == 2:
        for ys in range(hp):
            for lane in range(job["nchan"]):
                order.append((lane, ys, job["cbase"] + lane))
    else:
        planes = (job["nchan"] + 7) // 8
        for gp in range(planes):
            for py in range(hp):
                for lane in range(8):
                    c = 8 * gp + lane
                    if c < job["nchan"]:
                        order.append((lane, py, c))
    reqs, allseg = [], []
    for lane, py, c in order:
        y = oy + py
        if 0 <= y < in_h and nbytes > 0:
            a = base + c * in_h * pitch + y * pitch + xb
            beats = ((a + nbytes - 1) >> 5) - (a >> 5) + 1
            reqs.append((lane, py, c, a, nbytes, beats))
            allseg.append((lane, True, beats))
        else:
            allseg.append((lane, False, 0))
    return reqs, allseg


def req_signature(job):
    reqs, _ = segments(job)
    sig, beats = 0, 0
    for (_l, _py, _c, a, _n, b) in reqs:
        sig = req_sig_step(sig, a & ~31 & M32, b)
        beats += b
    return len(reqs), beats, sig


# --------------------------------------------------------------------------- timing model
def t_model(job, lat=12, commit=2, slots=12):
    """Cycles from the first DDR request to the committed pool flag (contract S3.2: one
    funnel register, lane-bound slots streaming 1 word/cycle, first beat after `lat`)."""
    _, allseg = segments(job)
    words = ((job["wp"] + 15) // 16) if job["layout"] == 1 else ((job["wp"] + 1) // 2)
    stream_next = lat
    funnel_free = 0
    slot_free = {}
    done = 0
    for (lane, has, beats) in allseg:
        s = lane % slots
        if has:
            first = max(stream_next, funnel_free)
            acc = first + beats - 1
            stream_next = acc + 1
        else:
            acc = funnel_free
        place = max(acc + 1, slot_free.get(s, 0))
        funnel_free = place
        slot_free[s] = place + words
        done = max(done, place + words)
    return done + commit


# --------------------------------------------------------------------------- program -> loads
def load_nodes(repo_root, program_bundle):
    tools = os.path.join(repo_root, "src", "rtl_p10", "tools")
    if tools not in sys.path:
        sys.path.insert(0, tools)
    import gen_p10_records as G
    bundle = G.read_program_bundle(program_bundle)
    progs = G.parse_layer_programs(repo_root)
    return G, G.compile_nodes(repo_root, bundle, progs)


def node_geometry(node):
    """Descriptor / parameter-word view of a conv-like node (S5.2)."""
    ctx = node["ctx"]
    d, p = ctx["desc"], ctx["param"]
    return dict(kind=ctx["kind"], C=d["C"], H=d["H"], W=d["W"], flags=d["flags"],
                cin=p["Cin"], in_h=p["in_H"], in_w=p["in_W"], kh=p["kh"], kw=p["kw"],
                sh=p["stride_h"], sw=p["stride_w"], pt=p["pad_top"], pl=p["pad_left"],
                dep_a=d["dep_a"], page=p["dst_page"])


def tile_list(kind, H, W):
    """Raster tile grid (S5.1): 8x16 tiles (STEM exactly 8x16), OCR 1x16 with a 1x8 edge tile."""
    th_max = 1 if kind == KIND_OCR else 8
    out = []
    for ty in range(0, H, th_max):
        for tx in range(0, W, 16):
            out.append((ty, tx, min(th_max, H - ty), min(16, W - tx)))
    return out


def load_geometry(g, tile, group):
    """Patch geometry of the pool load of (tile, group) (S5.2)."""
    ty, tx, th, tw = tile
    kind = g["kind"]
    hp = (th - 1) * g["sh"] + g["kh"]
    wp = (tw - 1) * g["sw"] + g["kw"]
    oy = ty * g["sh"] - g["pt"]
    ox = tx * g["sw"] - g["pl"]
    if kind == KIND_DENSE:
        layout = 1 if (g["flags"] & FLAG_PACKED_S1) else 0
        nchan, cbase = g["cin"], 0
    elif kind == KIND_DW:
        layout = 2
        cbase = 12 * group
        nchan = min(12, g["C"] - cbase)
    elif kind == KIND_STEM:
        gray = bool(g["flags"] & FLAG_STEM_GRAY)
        layout = 4 if gray else 3
        nchan, cbase = (1 if gray else 3), 0
    else:
        layout = 6 if tw == 8 else 5
        nchan, cbase = 128, 0
    return dict(layout=layout, hp=hp, wp=wp, oy=oy, ox=ox, nchan=nchan, cbase=cbase)


def derive_loads(repo_root, program_bundle, check_proof=True):
    """All pool loads of the program in node_exec order (node ascending, tile raster,
    groups of a DW tile inner).  Returns the list of job dicts; raises AssertionError when
    the geometry differs from the proof record of the generator."""
    G, nodes = load_nodes(repo_root, program_bundle)
    jobs = []
    proof_geo = {}
    if check_proof:
        # proof record geometry of every command: (node, group, tile index) -> fields
        for node, g, ti, t, cmd, proof, _rel in G.iter_commands(nodes):
            b = G.bits
            proof_geo[(node["node"], g, ti)] = dict(
                oy=b(proof, 1661, 1646), ox=b(proof, 1677, 1662), layout=b(proof, 1680, 1678),
                hp=b(proof, 1686, 1681), wp=b(proof, 1692, 1687), in_h=b(proof, 1575, 1560),
                in_w=b(proof, 1591, 1576), cin=b(proof, 1559, 1544))
    for node in nodes:
        if not node["cmd_applicable"]:
            continue
        g = node_geometry(node)
        tiles = tile_list(g["kind"], g["H"], g["W"])
        ngroups = G.channel_groups(g["C"])
        dep = g["dep_a"]
        src_page = 0 if dep == 0xFF else nodes[dep]["ctx"]["param"]["dst_page"]
        src_base = HEAP_BASE + 4096 * src_page
        for ti, tile in enumerate(tiles):
            groups = range(ngroups) if g["kind"] == KIND_DW else [0]
            for gi in groups:
                geo = load_geometry(g, tile, gi)
                if check_proof:
                    pg = proof_geo[(node["node"], gi, ti)]
                    sx = lambda v: v - 0x10000 if v & 0x8000 else v
                    assert sx(pg["oy"]) == geo["oy"] and sx(pg["ox"]) == geo["ox"], (node["node"], ti, gi, pg, geo)
                    assert pg["layout"] == geo["layout"] and pg["hp"] == geo["hp"] and pg["wp"] == geo["wp"], \
                        (node["node"], ti, gi, pg, geo)
                    assert pg["in_h"] == g["in_h"] and pg["in_w"] == g["in_w"], (node["node"], pg, g)
                job = dict(geo)
                job.update(node=node["node"], tile=ti, group=gi, in_h=g["in_h"], in_w=g["in_w"],
                           src_base=src_base, seed=node_seed(node["node"]), name=node["name"])
                jobs.append(job)
    return jobs


def node_seed(node):
    return mix32(0x5EED0000 + node)


def to_s16(v):
    return v - 0x10000 if v & 0x8000 else v
