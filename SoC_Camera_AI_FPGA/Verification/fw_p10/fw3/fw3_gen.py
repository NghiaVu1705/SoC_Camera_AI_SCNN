#!/usr/bin/env python3
"""fw3_gen.py - vector generator and oracle self-test of the FW3 verification suite.

    fw3_gen.py selftest                 oracle self-test (CRC, Spec D.8 sizes, acceptor negative controls)
    fw3_gen.py gen --out DIR [--quick]  write every vector file the C tests read into DIR
    fw3_gen.py consts-table --out FILE  C source with one row per macro the oracle expects in eits_decode_consts.h

Golden data: Verification/analysis/golden_io.py ($EITS_GOLDEN, SHA-256 verified); without them gen exits 3
(BLOCKED), it never skips silently.  Standard library only; python3 -B.
"""
import argparse
import json
import os
import random
import struct
import sys
import time

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fw3_oracle as o  # noqa: E402

# ------------------------------------------------------------------------------------------ selftest


class Check(object):
    def __init__(self, name):
        self.name, self.n, self.err = name, 0, 0

    def ok(self, cond, what):
        self.n += 1
        if not cond:
            self.err += 1
            print("  FAIL: %s" % what)
        return cond

    def done(self):
        print("%s: %s checks=%d errors=%d" % (self.name, "PASS" if self.err == 0 else "FAIL", self.n, self.err))
        return 0 if self.err == 0 else 1


def selftest():
    c = Check("FW3-ORACLE-SELFTEST")
    # CRC: two independent implementations and the published check value of CRC-32
    c.ok(o.crc32_bitwise(b"123456789") == 0xCBF43926, "crc32 check value")
    c.ok(o.crc32_padded(b"123456789") == o.crc32_bitwise(b"123456789" + b"\0" * 23), "padded crc")
    rng = random.Random(1)
    for _ in range(50):
        d = bytes(rng.getrandbits(8) for _ in range(rng.randint(1, 80)))
        c.ok(o.crc32_bitwise(d) == (o.zlib.crc32(d) & 0xFFFFFFFF), "zlib == bitwise")
    # head layout: offsets of Spec D.8 table
    h = o.make_head(2, 3, 0xABCD, 0x47, 5, 0x1234, 0x5678, 0x9ABC, 0x11223344, 0xDEF0, 0x4321, 0xCAFEBABE)
    c.ok(h[0:4] == bytes([0x52, 0x44, 0x48, 0x45]), "magic bytes (u32 LE of 0x45484452)")
    c.ok(h[4] == 2 and h[5] == 2 and h[6] == 1 and h[7] == 3, "version/model/dtype/flags at 4..7")
    c.ok(h[8:12] == bytes([0xCD, 0xAB, 0, 0]), "frame_id 8..11")
    c.ok(h[12] == 0x47 and h[13] == 5, "node 12 group 13")
    c.ok(h[14:20] == bytes([0x34, 0x12, 0x78, 0x56, 0xBC, 0x9A]), "C/H/W 14..19")
    c.ok(h[20:24] == bytes([0x44, 0x33, 0x22, 0x11]), "byte_len 20..23")
    c.ok(h[24:28] == bytes([0xF0, 0xDE, 0x21, 0x43]), "tile_y 24..25 tile_x 26..27")
    c.ok(h[28:32] == bytes([0xBE, 0xBA, 0xFE, 0xCA]), "crc 28..31")
    # the sizes the Spec lists for the delivered model (D.8 'Voi model duoc giao')
    def sizes(C, H, W):
        zero = [0] * (C * H * W)
        frs = o.engine_fragments(zero, C, H, W)
        return [(f.group, len(f.payload)) for f in frs]
    veh = sizes(8, 48, 80)
    c.ok(len(veh) == 30 and all(b == 4096 for _, b in veh), "vehicle: 30 records of 4096 B")
    rid = sizes(13, 96, 160)
    c.ok(sum(1 for g, b in rid if g == 0 and b == 6144) == 120, "rider: 120 records of 6144 B (group 0)")
    c.ok(sum(1 for g, b in rid if g == 1 and b == 512) == 120 and len(rid) == 240, "rider: 120 records of 512 B (group 1)")
    hel = sizes(3, 1, 1)
    c.ok(hel == [(0, 12)] and o.pad32(12) == 32, "helmet: 1 record of 12 B padded to 32")
    pla = sizes(10, 16, 24)
    c.ok(len(pla) == 4 and sorted(b for _, b in pla) == [2560, 2560, 5120, 5120], "plate: 4 records of 5120/2560 B")
    ocr = sizes(36, 1, 40)
    c.ok(len(ocr) == 9 and sorted(b for _, b in ocr) == [384] * 3 + [768] * 6, "ocr: 9 records of 768/384 B")
    ring = sum(o.ack_len(b) for _, b in veh + rid)
    c.ok(ring == 930240, "one coarse pass occupies 930,240 B of ring (Spec D.8): got %d" % ring)
    c.ok(sum(b for _, b in veh) == 4 * 8 * 48 * 80 and sum(b for _, b in rid) == 4 * 13 * 96 * 160,
         "sum(byte_len) == 4*C*H*W")
    # element order, checked on a hand-made tile: C=2 H=2 W=3
    vals = list(range(100, 100 + 2 * 2 * 3))
    p = o.tile_payload(vals, 2, 2, 3, 0, 0, 0, 2, 3)
    got = struct.unpack("<12i", p)
    exp = []
    for y in range(2):
        for x in range(3):
            for ch in range(2):
                exp.append(vals[(ch * 2 + y) * 3 + x])
    c.ok(list(got) == exp, "element order: pixel raster, lanes inner")
    # acceptor: positive and negative controls on a small head
    rng = random.Random(7)
    C_, H_, W_ = 14, 9, 20
    v = [rng.randint(-2**31, 2**31 - 1) for _ in range(C_ * H_ * W_)]
    frs = o.engine_fragments(v, C_, H_, W_)
    recs = o.head_records(frs, 1, 77, 59, C_, H_, W_)
    heads = {59: (C_, H_, W_)}
    c.ok(o.accept_stream(recs, 77, 1, heads).kind == "ok", "acceptor: valid stream ok")
    c.ok(o.accept_stream(recs[:-1], 77, 1, heads).kind == "incomplete", "acceptor: LAST dropped -> incomplete")
    bad = [r.copy() for r in recs]
    bad[3] = o.Rec(bad[3].head, bytes([bad[3].payload[0] ^ 1]) + bad[3].payload[1:])
    vd = o.accept_stream(bad, 77, 1, heads)
    c.ok(vd.kind == "reject" and vd.consumed == 3 and vd.why == "crc", "acceptor: payload flip -> crc at 3 (%r)" % vd)
    dup = recs[:4] + [recs[2]] + recs[4:]
    vd = o.accept_stream(dup, 77, 1, heads)
    c.ok(vd.kind == "reject" and vd.consumed == 4 and vd.why == "overlap", "acceptor: duplicate -> overlap (%r)" % vd)
    c.ok(o.accept_stream(recs, 78, 1, heads).why == "frame", "acceptor: wrong frame")
    c.ok(o.accept_stream(recs, 77, 2, heads).why == "model", "acceptor: wrong model")
    return c.done()


# ------------------------------------------------------------------------------------------ stream files


def rec_expect(r):
    """(chk_ok, frag_ok, crc_ok, lanes, pixels, cols, rows) of one record from the Spec D.8 rules alone.
    chk_ok  : the header is well formed (magic, version 2, S32, reserved flag bits, C/H/W != 0, the group exists,
              byte_len a non-zero whole number of pixels of the lanes)
    frag_ok : chk_ok and the tile rectangle fits the plane and byte_len <= 6144
    crc_ok  : CRC-32 of the zero padded payload equals the head's (-1 when the record carries fewer payload bytes
              than byte_len)"""
    f = r.fields()
    C, H, W = f["C"], f["H"], f["W"]
    chk = (f["magic"] == o.MAGIC and f["version"] == o.VERSION and f["dtype"] == o.DTYPE_S32 and
           not (f["flags"] & 0xFC) and C and H and W and f["group"] < o.groups(C))
    ln = o.lanes(C, f["group"]) if chk else 0
    bl = f["byte_len"]
    if chk:
        chk = bl > 0 and ln > 0 and bl % (4 * ln) == 0
    pixels = bl // (4 * ln) if chk else 0
    frag, cols, rows = 0, 0, 0
    if chk and bl <= o.MAX_PAYLOAD and f["tile_x"] < W and f["tile_y"] < H:
        cols = min(o.TILE_W, W - f["tile_x"])
        if pixels % cols == 0:
            rows = pixels // cols
            frag = 1 if f["tile_y"] + rows <= H else 0
    if not frag:
        cols = rows = 0
    if bl > len(r.payload):
        crc_ok = -1
    else:
        crc_ok = 1 if o.crc32_padded(r.payload[:bl]) == f["crc"] else 0
    return (1 if chk else 0, frag, crc_ok, ln, pixels, cols, rows)


class StreamSet(object):
    """Streams sharing one binary file; manifest lines as documented in t_headasm.c."""

    def __init__(self, outdir, binname):
        self.outdir = outdir
        self.binname = binname
        self.blob = bytearray()
        self.lines = []
        self.tensors = {}
        self.blobidx = {}
        self.count = 0

    def tensor_file(self, key, vals):
        if key not in self.tensors:
            fn = "t_%s.s32" % key
            with open(os.path.join(self.outdir, fn), "wb") as f:
                f.write(struct.pack("<%di" % len(vals), *vals))
            self.tensors[key] = fn
        return self.tensors[key]

    def add(self, name, frame_id, model, heads, recs, verdict, tensor_keys, ring_cfg=None, code="-"):
        """heads: [(node, C, H, W)], tensor_keys: [str or None]; code: the error name the reader is expected to report
        (only for single-fault families whose code does not depend on the order of the checks), '-' = not pinned"""
        self.count += 1
        self.lines.append("STREAM %s %d %d %d %d %s %s %d %s" % (name, frame_id, model, len(heads), len(recs),
                                                              self.binname, verdict.kind, verdict.consumed, code))
        for (node, C, H, W), key in zip(heads, tensor_keys):
            self.lines.append("HEAD %d %d %d %d %s" % (node, C, H, W, self.tensors[key] if key else "-"))
        for r in recs:
            w = r.wire()
            off = self.blobidx.get(w)
            if off is None:                      # identical records of different streams share their bytes
                off = len(self.blob)
                self.blob += w
                self.blobidx[w] = off
            f = r.fields()
            self.lines.append("REC %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d" % (
                (off, r.total, f["model"], f["flags"], f["frame_id"], f["node"], f["group"], f["C"], f["H"], f["W"],
                 f["byte_len"], f["tile_y"], f["tile_x"], f["crc"]) + rec_expect(r)))
        self.lines.append("END")

    def write(self, manifest):
        with open(os.path.join(self.outdir, self.binname), "wb") as f:
            f.write(bytes(self.blob))
        with open(os.path.join(self.outdir, manifest), "w") as f:
            f.write("# fw3 stream manifest v1: %d streams\n" % self.count)
            f.write("\n".join(self.lines) + "\n")


def golden_jobs(quick):
    """[(model key, case, [(node, C, H, W, vals, key)])]"""
    out = []
    g = o.golden()
    for model, (mcode, heads) in o.HEADS.items():
        for case in g.cases(model):
            hs = []
            for node, name in heads:
                shape, vals, _ = o.golden_head(model, case, name)
                hs.append((node, shape[0], shape[1], shape[2], vals, "%s_%s_%s" % (model, case, name)))
            out.append((model, case, hs))
    return out


def gen_valid_streams(outdir, quick):
    ss = StreamSet(outdir, "valid.bin")
    rng = random.Random(0xF3)
    frame = 0x1001
    jobs = golden_jobs(quick)
    for model, case, hs in jobs:
        mcode = o.HEADS[model][0]
        orders = ["natural", "group_major", "shuffle"] if not (quick and model == "coarse") else ["natural"]
        if model == "coarse" and not quick:
            orders = ["natural", "group_major", "shuffle"]
        for order in orders:
            frame = (frame + 1) & 0xFFFF
            recs = []
            heads = []
            keys = []
            per_head = []
            for node, C, H, W, vals, key in hs:
                ss.tensor_file(key, vals)
                frs = o.order_fragments(o.engine_fragments(vals, C, H, W), order, rng)
                per_head.append(o.head_records(frs, mcode, frame, node, C, H, W, tag="%s/%s/%s" % (model, case, order)))
                heads.append((node, C, H, W))
                keys.append(key)
            # heads one after the other (the engine runs nodes sequentially)
            for ph in per_head:
                recs += ph
            ss.add("golden_%s_%s_%s" % (model, case, order), frame, mcode, heads, recs, o.Verdict("ok", len(recs)), keys)
        if model == "coarse":
            # interleaved heads: legal for the reader (each head keeps its own FIRST/LAST order)
            frame = (frame + 1) & 0xFFFF
            recs = []
            per_head = []
            heads, keys = [], []
            for node, C, H, W, vals, key in hs:
                frs = o.engine_fragments(vals, C, H, W)
                per_head.append(o.head_records(frs, mcode, frame, node, C, H, W))
                heads.append((node, C, H, W))
                keys.append(key)
            i = [0] * len(per_head)
            while any(i[k] < len(per_head[k]) for k in range(len(per_head))):
                k = rng.randrange(len(per_head))
                if i[k] < len(per_head[k]):
                    recs.append(per_head[k][i[k]])
                    i[k] += 1
            ss.add("golden_%s_%s_interleaved" % (model, case), frame, mcode, heads, recs, o.Verdict("ok", len(recs)), keys)
    # synthetic: boundary geometries + random ones
    geos = [(1, 1, 1), (3, 1, 1), (12, 8, 16), (12, 8, 17), (13, 8, 15), (24, 9, 33), (25, 1, 40), (36, 1, 40),
            (11, 3, 5), (7, 20, 31), (1, 17, 16), (2, 2, 2), (5, 5, 5), (12, 1, 16), (13, 1, 1), (48, 2, 18),
            (10, 16, 24), (8, 48, 80)]
    nrand = 12 if quick else 40
    for _ in range(nrand):
        geos.append((rng.randint(1, 40), rng.randint(1, 20), rng.randint(1, 50)))
    for gi, (C, H, W) in enumerate(geos):
        n = C * H * W
        kind = gi % 4
        if kind == 0:
            vals = [rng.randint(-2**31, 2**31 - 1) for _ in range(n)]
        elif kind == 1:
            vals = [rng.choice([0, -1, 1, 2**31 - 1, -2**31, 0x7F7F7F7F, -0x01010101]) for _ in range(n)]
        elif kind == 2:
            vals = [rng.randint(-5000, 5000) for _ in range(n)]
        else:
            vals = [(i * 2654435761) & 0xFFFFFFFF for i in range(n)]
            vals = [v - (1 << 32) if v >= (1 << 31) else v for v in vals]
        key = "syn%03d_%dx%dx%d" % (gi, C, H, W)
        ss.tensor_file(key, vals)
        for how in (["engine", "random"] if gi % 3 else ["engine", "random", "engine_rev"]):
            frame = (frame + 1) & 0xFFFF
            node = rng.choice([39, 46, 59, 71, 83])
            if how == "random":
                frs = o.random_fragments(vals, C, H, W, rng)
                frs = o.order_fragments(frs, "shuffle", rng)
            elif how == "engine_rev":
                frs = o.order_fragments(o.engine_fragments(vals, C, H, W), "reverse")
            else:
                frs = o.engine_fragments(vals, C, H, W)
            mcode = rng.randint(0, 3)
            recs = o.head_records(frs, mcode, frame, node, C, H, W)
            ss.add("syn_%s_%dx%dx%d" % (how, C, H, W), frame, mcode, [(node, C, H, W)], recs,
                   o.Verdict("ok", len(recs)), [key])
    ss.write("valid.manifest")
    return ss


def exact_fill_streams(outdir):
    """Streams whose records fill the 8192-byte ring exactly (ring full, avail == size)."""
    ss = StreamSet(outdir, "fill.bin")
    rng = random.Random(0xF111)
    # C=1 W=16: a record of r rows is 32 + 64 r bytes = 32 (1 + 2 r); r1 + r2 = 127 -> 8192 B
    C, H, W = 1, 127, 16
    vals = [rng.randint(-2**31, 2**31 - 1) for _ in range(C * H * W)]
    key = "fill_a"
    ss.tensor_file(key, vals)
    for (r1, name) in ((31, "fill_31_96"), (63, "fill_63_64"), (64, "fill_64_63"), (96, "fill_96_31")):
        # r1 + r2 = 127 rows: the two records are 32 + 64 r1 and 32 + 64 r2 bytes = exactly 8192 B together
        frs = [o.Frag(0, 0, 0, r1, 16, o.tile_payload(vals, C, H, W, 0, 0, 0, r1, 16)),
               o.Frag(0, r1, 0, H - r1, 16, o.tile_payload(vals, C, H, W, 0, r1, 0, H - r1, 16))]
        assert all(len(f.payload) <= o.MAX_PAYLOAD for f in frs)
        recs = o.head_records(frs, 2, 0x2000 + r1, 71, C, H, W)
        assert sum(r.total for r in recs) == 8192
        ss.add(name, 0x2000 + r1, 2, [(71, C, H, W)], recs, o.Verdict("ok", len(recs)), [key])
    ss.write("fill.manifest")
    return ss


def mutate_streams(outdir, quick):
    """Mutated streams with the verdict of the reference acceptor."""
    ss = StreamSet(outdir, "fuzz.bin")
    rng = random.Random(0xBADC0DE)
    frame = 0x3001
    bases = []
    # helmet-like (1 record, padded), plate-like (golden shape, synthetic values), ocr-like, a 2-group head,
    # and a two-head job
    def base(name, model, heads_geo, seedvals=None):
        recs, heads, keys = [], {}, []
        hl = []
        for node, (C, H, W) in heads_geo:
            vals = [rng.randint(-2**31, 2**31 - 1) for _ in range(C * H * W)]
            key = "mut_%s_%d" % (name, node)
            ss.tensor_file(key, vals)
            frs = o.engine_fragments(vals, C, H, W)
            hrecs = o.head_records(frs, model, frame, node, C, H, W)
            recs += hrecs
            heads[node] = (C, H, W)
            hl.append((node, C, H, W))
            keys.append(key)
        return dict(name=name, model=model, recs=recs, heads=heads, hl=hl, keys=keys)

    bases.append(base("helmet", 1, [(59, (3, 1, 1))]))
    bases.append(base("plate", 2, [(71, (10, 16, 24))]))
    bases.append(base("ocr", 3, [(83, (36, 1, 40))]))
    bases.append(base("grp2", 0, [(46, (14, 9, 20))]))
    bases.append(base("two", 0, [(39, (8, 8, 33)), (46, (13, 9, 17))]))
    frame_of = frame
    nflip_payload = 60 if quick else 200

    why_to_code = {"crc": "CRC", "pad": "PAD", "overlap": "OVERLAP", "frame": "FRAME", "model": "MODEL", "node": "NODE",
                   "missing": "MISSING", "after_last": "LAST", "complete_without_last": "LAST", "first": "FIRST", "group": "GROUP",
                   "magic": "HEAD", "version": "HEAD", "dtype": "HEAD", "flags": "HEAD"}
    pinned = ("paybit", "padnz", "alien_", "dup_", "drop", "swap", "trunc", "skip", "no_first", "all_first", "no_last", "all_last",
              "no_flags", "early_last", "set_group_", "set_magic_", "set_version_", "set_dtype_", "set_flags_", "set_crc_")

    def emit(b, recs, tag):
        v = o.accept_stream(recs, frame_of, b["model"], b["heads"])
        code = "-"
        if v.kind == "reject" and tag.startswith(pinned) and v.why in why_to_code:
            code = why_to_code[v.why]
        ss.add("%s_%s" % (b["name"], tag), frame_of, b["model"], b["hl"], recs, v, b["keys"], code=code)

    for b in bases:
        recs = b["recs"]
        emit(b, recs, "pristine")
        # all header bit flips of the small bases (every bit of every record), sampled for the big ones
        for ri, r in enumerate(recs):
            bits = range(256)
            if len(recs) > 5 and quick:
                bits = rng.sample(range(256), 24)
            for bit in bits:
                h = bytearray(r.head)
                h[bit // 8] ^= 1 << (bit % 8)
                m = recs[:ri] + [o.Rec(bytes(h), r.payload)] + recs[ri + 1:]
                emit(b, m, "hdrbit_r%d_b%d" % (ri, bit))
        # payload bit flips incl. padding bytes
        for k in range(nflip_payload):
            ri = rng.randrange(len(recs))
            r = recs[ri]
            pb = bytearray(r.payload)
            bit = rng.randrange(len(pb) * 8)
            pb[bit // 8] ^= 1 << (bit % 8)
            m = recs[:ri] + [o.Rec(r.head, bytes(pb))] + recs[ri + 1:]
            emit(b, m, "paybit_r%d_b%d" % (ri, bit))
        # padding made non-zero WITH a valid CRC (format violation only): needs a padded record
        for ri, r in enumerate(recs):
            f = r.fields()
            if f["byte_len"] % 32:
                pb = bytearray(r.payload)
                pb[f["byte_len"]] = 0x5A
                h = o.make_head(f["model"], f["flags"], f["frame_id"], f["node"], f["group"], f["C"], f["H"], f["W"],
                                f["byte_len"], f["tile_y"], f["tile_x"], o.zlib.crc32(bytes(pb)) & 0xFFFFFFFF)
                m = recs[:ri] + [o.Rec(h, bytes(pb))] + recs[ri + 1:]
                emit(b, m, "padnz_r%d" % ri)
        # record level edits
        n = len(recs)
        for ri in range(n):
            emit(b, recs[:ri] + recs[ri + 1:], "drop%d" % ri)
            emit(b, recs[:ri + 1] + [recs[ri]] + recs[ri + 1:], "dup_next%d" % ri)
            emit(b, recs + [recs[ri]], "dup_end%d" % ri)
            if ri + 1 < n:
                m = list(recs)
                m[ri], m[ri + 1] = m[ri + 1], m[ri]
                emit(b, m, "swap%d" % ri)
        for k in range(1, min(4, n)):
            emit(b, recs[:-k], "trunc%d" % k)
            emit(b, recs[k:], "skip%d" % k)
        # records of another frame / another model spliced in
        for ri in range(n):
            f = recs[ri].fields()
            for fname, newv in (("frame", f["frame_id"] ^ 1), ("frame", f["frame_id"] + 0x10000), ("model", f["model"] ^ 1),
                                ("node", f["node"] ^ 1)):
                kw = dict(model=f["model"], flags=f["flags"], frame_id=f["frame_id"], node=f["node"], group=f["group"],
                          C=f["C"], H=f["H"], W=f["W"], byte_len=f["byte_len"], ty=f["tile_y"], tx=f["tile_x"],
                          crc=f["crc"])
                key = {"frame": "frame_id", "model": "model", "node": "node"}[fname]
                kw[key] = newv
                h = o.make_head(**kw)
                emit(b, recs[:ri] + [o.Rec(h, recs[ri].payload)] + recs[ri + 1:], "alien_%s_r%d" % (fname, ri))
        # field substitutions that keep the CRC valid (CRC covers the payload only)
        for ri in range(n):
            f = recs[ri].fields()
            base_kw = dict(model=f["model"], flags=f["flags"], frame_id=f["frame_id"], node=f["node"], group=f["group"],
                           C=f["C"], H=f["H"], W=f["W"], byte_len=f["byte_len"], ty=f["tile_y"], tx=f["tile_x"],
                           crc=f["crc"])
            subs = []
            for g in (0, 1, 2, 11, 255):
                subs.append(("group", g))
            for fld in ("C", "H", "W"):
                for dv in (-1, 1, 0x10000 - f[fld]):       # last: 0
                    nv = f[fld] + dv if dv >= 0 or f[fld] + dv >= 0 else 0
                    subs.append((fld, max(0, min(0xFFFF, nv))))
                subs.append((fld, 0))
                subs.append((fld, 0xFFFF))
            for v in (0, 1, 3, 255):
                subs.append(("version", v))
            for v in (0, 2, 3, 255):
                subs.append(("dtype", v))
            for v in (0x04, 0x80, 0xFC, 0xFF, 0x00, 0x01, 0x02, 0x03):
                subs.append(("flags", v))
            for v in (0, 1, 4, 6143, 6144, 6145, 6176, 0xFFFFFFFF, 0x80000000, 0x10000, 4 * lanes_of(f)):
                subs.append(("byte_len", v))
            for v in (0, 1, 15, 16, f["H"] - 1, f["H"], f["H"] + 1, 0xFFFF, 0xFFF0, 0x8000):
                subs.append(("tile_y", v))
            for v in (0, 1, 15, 16, f["W"] - 1, f["W"], f["W"] + 1, 0xFFFF, 0xFFF0, 0xFFFC, 0x8000):
                subs.append(("tile_x", v))
            for v in (0, 0xFFFFFFFF, f["crc"] ^ 0x80000000):
                subs.append(("crc", v))
            for v in (0, 0x45484453, 0x44524845, 0xFFFFFFFF):
                subs.append(("magic", v))
            for fld, v in subs:
                kw = dict(base_kw)
                key = {"group": "group", "C": "C", "H": "H", "W": "W", "version": "version", "dtype": "dtype",
                       "flags": "flags", "byte_len": "byte_len", "tile_y": "ty", "tile_x": "tx", "crc": "crc",
                       "magic": "magic"}[fld]
                kw[key] = v
                h = o.make_head(**kw)
                emit(b, recs[:ri] + [o.Rec(h, recs[ri].payload)] + recs[ri + 1:], "set_%s_%x_r%d" % (fld, v, ri))
        # flag manipulations over the whole stream
        def with_flags(rs, fl):
            out = []
            for i2, r in enumerate(rs):
                f = r.fields()
                h = o.make_head(f["model"], fl(i2, len(rs), f["flags"]), f["frame_id"], f["node"], f["group"], f["C"],
                                f["H"], f["W"], f["byte_len"], f["tile_y"], f["tile_x"], f["crc"])
                out.append(o.Rec(h, r.payload))
            return out
        emit(b, with_flags(recs, lambda i2, n2, fl: fl & ~o.FLAG_FIRST if i2 == 0 else fl), "no_first")
        emit(b, with_flags(recs, lambda i2, n2, fl: fl | o.FLAG_FIRST), "all_first")
        emit(b, with_flags(recs, lambda i2, n2, fl: fl & ~o.FLAG_LAST), "no_last")
        emit(b, with_flags(recs, lambda i2, n2, fl: fl | o.FLAG_LAST), "all_last")
        emit(b, with_flags(recs, lambda i2, n2, fl: 0), "no_flags")
        if len(recs) > 2:
            emit(b, with_flags(recs, lambda i2, n2, fl: (fl | o.FLAG_LAST) if i2 == n2 // 2 else fl), "early_last")
    ss.write("fuzz.manifest")
    return ss


def lanes_of(f):
    return o.lanes(f["C"], f["group"]) if f["group"] < o.groups(f["C"]) else 1


# ------------------------------------------------------------------------------------------ decode refs


def write_tensor(path, vals):
    with open(path, "wb") as f:
        f.write(struct.pack("<%di" % len(vals), *vals))


def fmt(v):
    return repr(float(v))


def decode_vectors(outdir, quick):
    """decode_ref.txt: DEC lines (golden + synthetic) with the detections of the float reference."""
    targets = o.decode_targets()
    lines = []
    rng = random.Random(0xDEC0DE)

    def emit(name, t, tensor_file, raw, thr_q16=32768, topk=None, capacity=20000, tag="", thr=None, legacy=False):
        thr = thr if thr is not None else thr_q16 / 65536.0
        ref = o.decode_ref(t, raw, thr=thr, topk=topk, capacity=capacity, legacy_capacity=legacy)
        lines.append("DEC %s %s %s %d %d %d %d" % (name, t.name, tensor_file, thr_q16,
                                                    topk if topk is not None else t.topk, capacity, len(ref)))
        for d in ref:
            lines.append("D %d %d %s %s %s %s %s %d %d %d %d %d %d %d" % (
                d["cls"], d["cell"], fmt(d["score"]), fmt(d["cx"]), fmt(d["cy"]), fmt(d["w"]), fmt(d["h"]), d["vis"],
                d["icx"], d["icy"], d["iw"], d["ih"], d["ix"], d["iy"]))
        return len(ref)

    for tname in ("vehicle", "rider", "head"):
        t = targets[tname]
        lines.append("META %s %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %s" % (
            t.name, t.C, t.H, t.W, t.stride, t.obj, 255 if t.cls is None else t.cls, t.base_class, t.w, t.h, t.cx, t.cy,
            255 if t.vis is None else t.vis, t.topk, 32768, -4 * 65536, 6 * 65536, 32768,
            " ".join(repr(float(u)) for u in t.units)))
    g = o.golden()
    total = 0
    for case in g.cases("coarse"):
        for tname in ("vehicle", "rider", "head"):
            t = targets[tname]
            shape, vals, _ = o.golden_head("coarse", case, t.head)
            fn = "t_coarse_%s_%s.s32" % (case, t.head)
            if not os.path.exists(os.path.join(outdir, fn)):
                write_tensor(os.path.join(outdir, fn), vals)
            n = emit("golden_%s_%s" % (case, tname), t, fn, vals)
            total += n
    lines.append("# golden detections: %d" % total)
    # synthetic fields -----------------------------------------------------------------------
    def synth(t, kind, seed):
        r = random.Random(seed)
        C, H, W = t.C, t.H, t.W
        hw = H * W
        raw = [0] * (C * H * W)
        u = t.units
        for ch in range(C):
            for i in range(hw):
                # regression channels: values around the plausible range, in raw steps of the channel unit
                raw[ch * hw + i] = int(r.uniform(-1.0, 1.5) / u[ch]) if ch not in (t.obj,) else 0
        if t.cls is not None:
            for i in range(hw):
                raw[t.cls * hw + i] = r.randint(-3000, 3000)
        if t.vis is not None:
            for i in range(hw):
                raw[t.vis * hw + i] = r.randint(-3000, 3000)
        for ch in (t.w, t.h):
            for i in range(hw):
                if kind == "tiny":
                    lw = r.uniform(-4.5, -0.6)                       # sizes of about one pixel: the 1-pixel floor
                elif kind == "clamp":
                    lw = r.choice([r.uniform(-14, -3.9), r.uniform(5.9, 14), r.uniform(-1, 3)])   # beyond the clamp (-4, 6) on both sides
                else:
                    lw = r.uniform(-0.8, 2.2)
                raw[ch * hw + i] = int(lw / u[ch])
        for ch in (t.cls, t.vis):
            if ch is not None and kind in ("boundary", "sparse", "tiny", "clamp"):
                for i in range(hw):
                    if r.random() < 0.3:
                        raw[ch * hw + i] = r.choice([0, 0, 1, -1, 2, -2])    # logit exactly at / next to the decision boundary
        objs = [0] * hw
        if kind == "sparse":
            for i in range(hw):
                objs[i] = r.randint(-6000, -40)
            for _ in range(r.randint(3, 25)):
                objs[r.randrange(hw)] = r.randint(5, 9000)
        elif kind == "dense":
            for i in range(hw):
                objs[i] = r.randint(-600, 600)
        elif kind == "plateau":
            for i in range(hw):
                objs[i] = -100
            for _ in range(r.randint(2, 8)):
                y, x = r.randrange(H), r.randrange(W)
                v = r.randint(0, 5000)
                for dy in range(r.randint(1, 3)):
                    for dx in range(r.randint(1, 3)):
                        if y + dy < H and x + dx < W:
                            objs[(y + dy) * W + x + dx] = v
        elif kind == "border":
            for i in range(hw):
                objs[i] = -r.randint(1, 5000)
            for y, x in ((0, 0), (0, W - 1), (H - 1, 0), (H - 1, W - 1), (0, W // 2), (H - 1, W // 2), (H // 2, 0),
                         (H // 2, W - 1)):
                objs[y * W + x] = r.randint(1, 6000)
        elif kind == "saturated":
            for i in range(hw):
                objs[i] = -r.randint(1, 30000)
            for _ in range(r.randint(4, 20)):
                objs[r.randrange(hw)] = r.randint(8000, 600000)
        elif kind == "boundary":
            # raw values at -2..2 around the decision boundary of a BCE logit (0)
            for i in range(hw):
                objs[i] = r.randint(-2, 2) - 5 * (i % 7 != 0)
        for i in range(hw):
            raw[t.obj * hw + i] = objs[i]
        return raw

    kinds = ["sparse", "dense", "plateau", "border", "saturated", "boundary", "tiny", "clamp"]
    per = 2 if quick else 5
    for tname in ("vehicle", "rider", "head"):
        t = targets[tname]
        for kind in kinds:
            for s in range(per):
                seed = rng.getrandbits(32)
                raw = synth(t, kind, seed)
                fn = "t_syn_%s_%s_%d.s32" % (tname, kind, s)
                write_tensor(os.path.join(outdir, fn), raw)
                topk = rng.choice([None, 4, 16, 64, 255])
                thr_q16 = rng.choice([32768, 32768, 32768, 19661, 45875, 58982])
                emit("syn_%s_%s_%d" % (tname, kind, s), t, fn, raw, thr_q16=thr_q16, topk=topk, tag=kind)
    # more candidates than capacity: regression of the baseline replace-the-worst semantic (the Spec says nothing)
    for tname in ("vehicle", "rider", "head"):
        t = targets[tname]
        for s in range(2 if quick else 4):
            seed = rng.getrandbits(32)
            raw = synth(t, "dense", seed)
            fn = "t_ovf_%s_%d.s32" % (tname, s)
            write_tensor(os.path.join(outdir, fn), raw)
            emit("ovf_%s_%d" % (tname, s), t, fn, raw, thr_q16=rng.choice([32768, 19661]), topk=rng.choice([16, 64, 255]),
                 capacity=rng.choice([8, 32, 100, 700]), legacy=True)
    # more candidates than capacity, built so that the replace rule matters: 40 isolated peaks, small capacity, equal scores (a later
    # equal candidate must NOT replace), a descending then constant series, and an ascending series (a later better one must replace)
    def peaks_field(t, raws):
        hw = t.H * t.W
        raw = [0] * (t.C * hw)
        for j in range(hw):
            raw[t.obj * hw + j] = -100000
        pos = [(1 + 3 * i, 1 + 3 * j) for i in range(8) for j in range(5)]
        for (row, col), v in zip(pos, raws):
            raw[t.obj * hw + row * t.W + col] = v
        return raw
    series = {"eq": [500] * 40, "high_then_eq": [900] * 5 + [500] * 35, "ascending": [100 + 7 * i for i in range(40)],
              "descending": [400 - 7 * i for i in range(40)], "low_high_low": [300] * 12 + [800] * 4 + [300] * 24}
    for tname in ("vehicle", "rider", "head"):
        t = targets[tname]
        for sname, vals in series.items():
            raw = peaks_field(t, vals)
            fn = "t_ovfp_%s_%s.s32" % (tname, sname)
            write_tensor(os.path.join(outdir, fn), raw)
            for cap in (8, 3):
                emit("ovfp_%s_%s_c%d" % (tname, sname, cap), t, fn, raw, topk=255, capacity=cap, legacy=True)
    # contract-centre test: dx / dy beyond [-4, 6] are NOT clamped by the contract (only the size is)
    for tname in ("vehicle", "rider", "head"):
        t = targets[tname]
        hw = t.H * t.W
        raw = [0] * (t.C * hw)
        row, col = 20, 30
        i = row * t.W + col
        for j in range(hw):
            raw[t.obj * hw + j] = -100
        raw[t.obj * hw + i] = 2000
        raw[t.cx * hw + i] = int(7.5 / t.units[t.cx])        # dx = 7.5 cells  (contract: centre = (col + dx) * stride)
        raw[t.cy * hw + i] = int(-5.25 / t.units[t.cy])      # dy = -5.25 cells
        fn = "t_centre_unclamped_%s.s32" % tname
        write_tensor(os.path.join(outdir, fn), raw)
        emit("centre_unclamped_%s" % tname, t, fn, raw)
    # IoU sliver: two boxes with IoU a hair above 1/2 must be suppressed (contract: NMS IoU 0.5); the box
    # sizes below were found by search so that the exact IoU is 0.5000...(just above) at integer pixels
    with open(os.path.join(outdir, "decode_ref.txt"), "w") as f:
        f.write("# fw3 decode reference v1\n")
        f.write("\n".join(lines) + "\n")
    return total


# ------------------------------------------------------------------------------------------ roi refs


def roi_vectors(outdir, quick):
    lines = []
    rng = random.Random(0x20201)
    g = o.golden()
    names = o.helmet_class_names()
    lines.append("HELMET_NAMES %s" % " ".join(names))
    cm, _ = o.load_meta("coarse")
    pm, _ = o.load_meta("plate")
    om, _ = o.load_meta("ocr")
    pu = pm["decode"]["heads"]["corners"]["real_value_of_one_step_per_channel"]
    alphabet = om["decode"]["rule"].split("alphabet ")[1].strip()
    # helmet
    for case in g.cases("helmet"):
        shape, vals, _ = o.golden_head("helmet", case, "logits")
        r = o.helmet_ref(vals)
        lines.append("HELMET golden_%s %d %d %d %d %d %d" % (case, vals[0], vals[1], vals[2], r["cls"], r["tie"], r["margin"]))
    pool = [0, 1, -1, 5, 100, -100, 2**31 - 1, -2**31, 2**31 - 2, -2**31 + 1, 1000000, -1000000]
    for k in range(400):
        trip = [rng.choice(pool) if rng.random() < 0.6 else rng.randint(-2**31, 2**31 - 1) for _ in range(3)]
        if k % 5 == 0:
            trip[rng.randrange(3)] = trip[rng.randrange(3)]
        if k % 17 == 0:
            trip = [trip[0]] * 3
        r = o.helmet_ref(trip)
        lines.append("HELMET syn%03d %d %d %d %d %d %d" % (k, trip[0], trip[1], trip[2], r["cls"], r["tie"], r["margin"]))
    # ocr
    for case in g.cases("ocr"):
        shape, vals, _ = o.golden_head("ocr", case, "ctc_head")
        fn = "t_ocr_%s.s32" % case
        write_tensor(os.path.join(outdir, fn), vals)
        r = o.ocr_ref(vals, alphabet)
        lines.append("OCR golden_%s %s %s %d %d %d %s" % (case, fn, r["text"] or "-", len(r["text"]), r["tie"],
                                                      r["min_margin"], " ".join(map(str, r["symbols"]))))
    n_ocr = 60 if quick else 200
    for k in range(n_ocr):
        steps, classes = 40, 36
        raw = [rng.randint(-3000, 3000) for _ in range(steps * classes)]
        mode = k % 6
        if mode == 1:
            # strong sequences with blanks and repeats
            seq = [rng.choice([35, 35, 0, 1, 10, 34, 35]) for _ in range(steps)]
            for s, sym in enumerate(seq):
                raw[sym * steps + s] = 100000 + rng.randint(0, 1000)
        elif mode == 2:
            seq = [35] * steps
            for s, sym in enumerate(seq):
                raw[sym * steps + s] = 50000
        elif mode == 3:
            # ties between classes (the lowest index must win)
            for s in range(steps):
                a, b = rng.sample(range(classes), 2)
                raw[a * steps + s] = raw[b * steps + s] = 70000
        elif mode == 4:
            seq = [rng.randrange(35) for _ in range(steps)]
            for s, sym in enumerate(seq):
                raw[sym * steps + s] = 90000
        elif mode == 5:
            for i in range(len(raw)):
                raw[i] = rng.choice([-2**31, 2**31 - 1, 0])
        fn = "t_ocrsyn_%03d.s32" % k
        write_tensor(os.path.join(outdir, fn), raw)
        r = o.ocr_ref(raw, alphabet)
        lines.append("OCR syn%03d %s %s %d %d %d %s" % (k, fn, r["text"] or "-", len(r["text"]), r["tie"],
                                                    r["min_margin"], " ".join(map(str, r["symbols"]))))
    # plate heads
    def emit_plate(name, raw):
        fn = "t_plate_%s.s32" % name
        write_tensor(os.path.join(outdir, fn), raw)
        r = o.plate_ref(raw, pu)
        cs = " ".join("%s %s" % (fmt(float(x)), fmt(float(y))) for x, y in r["corners"])
        lines.append("PLATE %s %s %d %d %d %d %s %d %d %s" % (name, fn, r["cell"], r["row"], r["col"],
                                                            r["objectness_raw"], fmt(r["score"]), r["readable"],
                                                            r["valid"], cs))
        return r

    golden_plates = []
    for case in g.cases("plate"):
        shape, vals, _ = o.golden_head("plate", case, "corners")
        golden_plates.append((case, emit_plate("golden_%s" % case, vals)))
    for k in range(20 if quick else 60):
        hw = 16 * 24
        raw = [0] * (10 * hw)
        # background objectness negative with a random winner (sometimes a tie between two cells)
        for i in range(hw):
            raw[i] = -rng.randint(1, 8000)
        win = rng.randrange(hw)
        raw[win] = rng.randint(-50, 9000) if k % 4 else rng.randint(-5, 5)
        if k % 7 == 3:
            raw[(win + 5) % hw] = raw[win]          # tie: the first in raster order wins
        if k % 7 == 5:
            raw[win] = -2**31
            for i in range(hw):
                raw[i] = -2**31
        row, col = divmod(win, 24)
        # corners: a plausible quad around the cell centre (offsets in units of 8 px), then raw = offset / unit
        cx, cy = 8 * col + 4, 8 * row + 4
        w_half = rng.uniform(6, 40)
        h_half = rng.uniform(3, 16)
        skew = rng.uniform(-3, 3)
        quad = [(-w_half + skew, -h_half), (w_half + skew, -h_half + rng.uniform(-2, 2)),
                (w_half - skew, h_half), (-w_half - skew, h_half + rng.uniform(-2, 2))]
        for kk, (qx, qy) in enumerate(quad):
            raw[(1 + 2 * kk) * hw + win] = int(round((qx / 8.0) / pu[1 + 2 * kk]))
            raw[(2 + 2 * kk) * hw + win] = int(round((qy / 8.0) / pu[2 + 2 * kk]))
        raw[9 * hw + win] = rng.randint(-5000, 5000)
        if k % 6 == 0:
            raw[9 * hw + win] = 0                      # readability logit exactly 0 (sigmoid 1/2): readable
        elif k % 6 == 1:
            raw[9 * hw + win] = -1
        elif k % 6 == 2:
            raw[9 * hw + win] = 1
        if k % 8 == 0:
            raw[win] = 0                               # objectness exactly 0: score 1/2 = the policy threshold: valid
        elif k % 8 == 4:
            raw[win] = -1
        for ch in range(1, 10):
            for i in range(hw):
                if i != win:
                    raw[ch * hw + i] = rng.randint(-2000, 2000)
        if k % 7 == 3:
            alt = (win + 5) % hw
            for ch in range(1, 10):
                raw[ch * hw + alt] = rng.randint(-100000, 100000)
        emit_plate("syn%03d" % k, raw)
    # homography: corners are given directly in Q16.16 (multiples of 1/1024 so that the firmware's own
    # 1/1024 quantisation cannot differ from the exact solution)
    def emit_homo(name, corners_real, dw, dh):
        cq = [(int(round(x * 1024)) * 64, int(round(y * 1024)) * 64) for x, y in corners_real]
        exact = o.rect_to_quad_index_homography([(o.Fraction(a, 65536), o.Fraction(b, 65536)) for a, b in cq], dw, dh)
        hs = " ".join(fmt(float(e * 65536)) for e in exact)
        # what ideal rounding of the exact coefficients to Q16.16 achieves on the grid the C test uses (the accuracy floor of the
        # format): the firmware must come within a small margin of it
        hr = [float(e * 65536) for e in exact]
        hq = [round(v) for v in hr]

        def ap(h, x, y):
            den = h[6] / 65536 * x + h[7] / 65536 * y + 1
            return (h[0] / 65536 * x + h[1] / 65536 * y + h[2] / 65536) / den, (h[3] / 65536 * x + h[4] / 65536 * y + h[5] / 65536) / den
        mx_e = sx = sy = 0.0
        cnt = 0
        for y in range(0, dh, 5):
            for x in range(0, dw, 7):
                a_, b_ = ap(hq, x, y), ap(hr, x, y)
                dx_, dy_ = a_[0] - b_[0], a_[1] - b_[1]
                mx_e = max(mx_e, abs(dx_), abs(dy_))
                sx += dx_
                sy += dy_
                cnt += 1
        bias_e = max(abs(sx / cnt), abs(sy / cnt))
        corner_e = 0.0
        for (px, py), (cu, cv) in zip(cq, [(0, 0), (dw, 0), (dw, dh), (0, dh)]):
            q = ap(hq, cu - 0.5, cv - 0.5)
            corner_e = max(corner_e, abs(q[0] + 0.5 - px / 65536.0), abs(q[1] + 0.5 - py / 65536.0))
        lines.append("HOMO %s %d %d %s %s %s %s %s" % (name, dw, dh, " ".join("%d %d" % c for c in cq), hs, fmt(mx_e), fmt(bias_e),
                                                    fmt(corner_e)))

    for case, r in golden_plates:
        # the corners the plate decode must have produced (exact), snapped to 1/1024
        emit_homo("golden_%s" % case, [(float(x), float(y)) for x, y in r["corners"]], 192, 128)
    for k in range(40 if quick else 900):
        cx, cy = rng.uniform(40, 150), rng.uniform(30, 100)
        wh, hh = rng.uniform(12, 70), rng.uniform(6, 30)
        sk = rng.uniform(-6, 6)
        ph = rng.uniform(-3, 3)
        if k % 3 == 2:                                  # strong perspective: the sensitivity of h6/h7 and of the translation is largest
            wh, hh = rng.uniform(55, 92), rng.uniform(24, 60)
            cx, cy = rng.uniform(wh + 2, 190 - wh), rng.uniform(hh + 2, 126 - hh)
            sk, ph = rng.uniform(-14, 14), rng.uniform(-14, 14)
        quad = [(cx - wh + sk + ph, cy - hh), (cx + wh + sk - ph, cy - hh + rng.uniform(-3, 3)),
                (cx + wh - sk + ph, cy + hh), (cx - wh - sk - ph, cy + hh + rng.uniform(-3, 3))]
        emit_homo("syn%03d" % k, quad, 192, 128)
    # degenerate quads that must be refused
    def emit_bad(name, corners_real, dw, dh, kind):
        cq = [(int(round(x * 1024)) * 64, int(round(y * 1024)) * 64) for x, y in corners_real]
        lines.append("HOMOBAD %s %d %d %s %s" % (name, dw, dh, " ".join("%d %d" % c for c in cq), kind))

    sq = [(50.0, 40.0), (130.0, 40.0), (130.0, 80.0), (50.0, 80.0)]
    emit_bad("ccw", [sq[0], sq[3], sq[2], sq[1]], 192, 128, "degenerate")
    emit_bad("bowtie", [sq[0], sq[2], sq[1], sq[3]], 192, 128, "degenerate")
    emit_bad("collinear", [(10.0, 10.0), (50.0, 10.0), (90.0, 10.0), (130.0, 10.0)], 192, 128, "degenerate")
    emit_bad("point", [(50.0, 40.0)] * 4, 192, 128, "degenerate")
    emit_bad("line_pair", [(10.0, 10.0), (110.0, 10.0), (110.0, 10.0), (10.0, 10.0)], 192, 128, "degenerate")
    emit_bad("tiny", [(50.0, 40.0), (53.0, 40.0), (53.0, 42.0), (50.0, 42.0)], 192, 128, "degenerate")
    emit_bad("reflex", [(50.0, 40.0), (130.0, 40.0), (70.0, 60.0), (50.0, 80.0)], 192, 128, "degenerate")
    emit_bad("huge", [(-30000.0, -30000.0), (30000.0, -30000.0), (30000.0, 30000.0), (-30000.0, 30000.0)], 192, 128, "range")
    emit_bad("straight0", [(50.0, 40.0), (130.0, 40.0), (130.0, 80.0), (10.0, 40.0)], 192, 128, "degenerate")   # P3, P0, P1 collinear
    emit_bad("straight1", [(50.0, 40.0), (130.0, 40.0), (130.0, 80.0), (130.0, 120.0)], 192, 128, "degenerate")  # P1, P2, P3 collinear
    emit_bad("straight2", [(50.0, 40.0), (90.0, 40.0), (130.0, 40.0), (10.0, 80.0)], 192, 128, "degenerate")    # P0, P1, P2 collinear
    emit_bad("straight3", [(50.0, 40.0), (130.0, 40.0), (130.0, 120.0), (90.0, 80.0)], 192, 128, "degenerate")   # P2, P3, P0 collinear
    emit_bad("area15", [(50.0, 40.0), (55.0, 40.0), (55.0, 43.0), (50.0, 43.0)], 192, 128, "degenerate")     # 5 x 3 = 15 px^2 < 16
    emit_bad("area15b", [(50.0, 40.0), (65.0, 40.0), (65.0, 41.0), (50.0, 41.0)], 192, 128, "degenerate")    # 15 x 1 = 15 px^2
    emit_homo("area16", [(50.0, 40.0), (54.0, 40.0), (54.0, 44.0), (50.0, 44.0)], 192, 128)                 # 4 x 4 = 16 px^2: accepted
    emit_homo("area16b", [(50.0, 40.0), (58.0, 40.0), (58.0, 42.0), (50.0, 42.0)], 192, 128)                # 8 x 2 = 16 px^2: accepted
    emit_homo("area_big", [(10.0, 10.0), (190.0, 12.0), (188.0, 126.0), (12.0, 124.0)], 192, 128)           # the whole letterbox
    lines.append("HOMOFAR far 192 128 %s" % " ".join("%d %d" % (int(round(x * 1024)) * 64, int(round(y * 1024)) * 64)
                                                    for x, y in [(600.0, 100.0), (700.0, 100.0), (700.0, 150.0), (600.0, 150.0)]))
    with open(os.path.join(outdir, "roi_ref.txt"), "w") as f:
        f.write("# fw3 roi reference v1\n")
        f.write("\n".join(lines) + "\n")


# ------------------------------------------------------------------------------------------ constants


def consts_expect(outdir):
    exp, units = o.expected_consts()
    lines = []
    for name, v in exp.items():
        if isinstance(v, tuple) and v[0] == "str":
            lines.append("S %s %s" % (name, v[1]))
        elif isinstance(v, tuple) and v[0] == "q32":
            lines.append("Q %s %s" % (name, repr(float(v[1]))))
        else:
            lines.append("I %s %d" % (name, v))
    for key, arrname in (("veh", "EITS_DECODE_VEH_UNIT_Q32"), ("rid", "EITS_DECODE_RID_UNIT_Q32"),
                         ("plate", "EITS_DECODE_PLATE_UNIT_Q32")):
        lines.append("A %s %s" % (arrname, " ".join(repr(float(u)) for u in units[key])))
    lines.append("N helmet %s" % " ".join(o.helmet_class_names()))
    with open(os.path.join(outdir, "consts_expect.txt"), "w") as f:
        f.write("\n".join(lines) + "\n")
    return exp


def consts_table(out):
    exp, _ = o.expected_consts()
    rows = []
    for name, v in exp.items():
        if isinstance(v, tuple) and v[0] == "str":
            rows.append('    {"%s", 0, 0, %s},' % (name, name))
        elif isinstance(v, tuple) and v[0] == "q32":
            rows.append('    {"%s", 1, (int64_t)(%s), 0},' % (name, name))
        else:
            rows.append('    {"%s", 1, (int64_t)(%s), 0},' % (name, name))
    with open(out, "w") as f:
        f.write("/* generated by fw3_gen.py consts-table from the contract (one row per macro of the oracle) */\n")
        f.write("static const ConstRow g_rows[] = {\n" + "\n".join(rows) + "\n};\n")


def consts_audit(header):
    """Parse the #define lines of eits_decode_consts.h without a compiler and compare with the contract; every
    EITS_DECODE_* macro of the header must be either derived from the contract or in the documented non-contract set."""
    import re
    exp, units = o.expected_consts()
    c = Check("FW3-CONSTS-AUDIT")
    text = open(header).read()
    # join continuation lines
    text = re.sub(r"\\\n\s*", " ", text)
    defs = {}
    for m in re.finditer(r"^#define[ \t]+(EITS_DECODE_\w+)(?:[ \t]+(.*?))?[ \t]*$", text, re.M):
        name, val = m.group(1), (m.group(2) or "")
        val = re.sub(r"/\*.*?\*/", "", val).strip()
        defs[name] = val
    non_contract = {"EITS_DECODE_CONSTS_H", "EITS_DECODE_PEAK_RADIUS", "EITS_DECODE_CLASS_VEHICLE",
                    "EITS_DECODE_CLASS_MOTORCYCLE", "EITS_DECODE_CLASS_RIDER", "EITS_DECODE_CLASS_HEAD",
                    "EITS_DECODE_CLASS_PLATE", "EITS_DECODE_CLASS_COUNT", "EITS_DECODE_CLASS_NAMES",
                    "EITS_DECODE_HELMET_CLASS_NAMES", "EITS_DECODE_POLICY_SCORE_THRESHOLD_Q16",
                    "EITS_DECODE_POLICY_TOPK_VEHICLE", "EITS_DECODE_POLICY_TOPK_RIDER",
                    "EITS_DECODE_POLICY_TOPK_HEAD", "EITS_DECODE_POLICY_TOPK_PLATE",
                    "EITS_DECODE_VEH_UNIT_Q32", "EITS_DECODE_RID_UNIT_Q32", "EITS_DECODE_PLATE_UNIT_Q32"}

    def num(v):
        v = v.strip()
        while v.startswith("(") and v.endswith(")"):
            v = v[1:-1].strip()
        return int(v.rstrip("uUlL"), 0)

    for name, e in exp.items():
        c.ok(name in defs, "%s present in the header" % name)
        if name not in defs:
            continue
        v = defs[name]
        if isinstance(e, tuple) and e[0] == "str":
            c.ok(v == '"%s"' % e[1], "%s = %s, contract '%s'" % (name, v, e[1]))
        elif isinstance(e, tuple) and e[0] == "q32":
            c.ok(abs(num(v) - float(o.Fraction(e[1]) * (1 << 32))) <= 0.5 + 1e-6, "%s = %s vs contract %s" % (name, v, e[1]))
        else:
            c.ok(num(v) == e, "%s = %s, contract %d" % (name, v, e))
    for name in defs:
        if name in exp or name in non_contract:
            continue
        c.ok(False, "unexplained macro %s = %s (neither derived from the contract nor a documented non-contract value)" % (name, defs[name]))
    for key, arr in (("veh", "EITS_DECODE_VEH_UNIT_Q32"), ("rid", "EITS_DECODE_RID_UNIT_Q32"), ("plate", "EITS_DECODE_PLATE_UNIT_Q32")):
        nums = [int(x) for x in re.findall(r"(\d+)u", defs[arr])]
        c.ok(len(nums) == len(units[key]), "%s has %d entries, contract %d" % (arr, len(nums), len(units[key])))
        for i, (n, u) in enumerate(zip(nums, units[key])):
            c.ok(abs(n - float(o.Fraction(u) * (1 << 32))) <= 0.5 + 1e-6, "%s[%d]=%d vs %.4f" % (arr, i, n, float(o.Fraction(u) * (1 << 32))))
    pol = defs.get("EITS_DECODE_POLICY_SCORE_THRESHOLD_Q16")
    c.ok(pol is not None and num(pol) == 32768, "policy threshold is 1/2")
    return c.done()


def contract_mutants(outdir):
    """Writes outdir/<id>/<model>/meta.json: copies of the contract with ONE field damaged.  Prints 'id expect' lines
    (expect = fail: the generator must refuse the contract; change: it must produce a different header)."""
    import copy
    import shutil
    base = {m: o.load_meta(m)[0] for m in ("coarse", "helmet", "plate", "ocr")}

    def head(meta, model, name):
        return meta[model]["decode"]["heads"][name]

    muts = []

    def mut(mid, expect, fn):
        muts.append((mid, expect, fn))

    mut("no_decode_coarse", "fail", lambda m: m["coarse"].pop("decode"))
    mut("no_decode_ocr", "fail", lambda m: m["ocr"].pop("decode"))
    mut("no_units_vehicle", "fail", lambda m: head(m, "coarse", "vehicle_head").pop("real_value_of_one_step_per_channel"))
    mut("short_units_vehicle", "fail", lambda m: head(m, "coarse", "vehicle_head")["real_value_of_one_step_per_channel"].pop())
    mut("long_units_rider", "fail", lambda m: head(m, "coarse", "rider_head")["real_value_of_one_step_per_channel"].append(0.001))
    mut("unit_string", "fail", lambda m: head(m, "coarse", "vehicle_head")["real_value_of_one_step_per_channel"].__setitem__(3, "abc"))
    mut("unit_negative", "fail", lambda m: head(m, "coarse", "vehicle_head")["real_value_of_one_step_per_channel"].__setitem__(2, -0.001))
    mut("unit_zero", "fail", lambda m: head(m, "coarse", "vehicle_head")["real_value_of_one_step_per_channel"].__setitem__(0, 0.0))
    mut("unit_nan", "fail", lambda m: head(m, "coarse", "vehicle_head")["real_value_of_one_step_per_channel"].__setitem__(0, float("nan")))
    mut("shape_two_dims", "fail", lambda m: head(m, "coarse", "vehicle_head").__setitem__("shape_chw", [8, 48]))
    mut("shape_channels_mismatch", "fail", lambda m: head(m, "coarse", "vehicle_head").__setitem__("shape_chw", [9, 48, 80]))
    mut("no_stride_rider", "fail", lambda m: head(m, "coarse", "rider_head").pop("stride_px"))
    mut("stride_inconsistent", "fail", lambda m: head(m, "coarse", "vehicle_head").__setitem__("stride_px", 7))
    mut("rename_objectness", "fail", lambda m: head(m, "coarse", "vehicle_head")["channels"][0].__setitem__("name", "objectnessX"))
    mut("rename_box_w", "fail", lambda m: head(m, "coarse", "vehicle_head")["channels"][2].__setitem__("name", "width"))
    mut("rename_visibility", "fail", lambda m: head(m, "coarse", "rider_head")["channels"][12].__setitem__("name", "vis"))
    mut("channel_index_dup", "fail", lambda m: head(m, "coarse", "vehicle_head")["channels"][3].__setitem__("index", 2))
    mut("no_clamp_text", "fail", lambda m: [c.__setitem__("meaning", "ln(side / stride)") for c in head(m, "coarse", "vehicle_head")["channels"] if c["name"] in ("box_w", "box_h")])
    mut("clamp_changed", "change", lambda m: [c.__setitem__("meaning", c["meaning"].replace("clamp(v, -4, 6)", "clamp(v, -3, 5)")) for c in head(m, "coarse", "vehicle_head")["channels"]])
    mut("no_nms_text", "fail", lambda m: m["coarse"]["decode"].__setitem__("rule", m["coarse"]["decode"]["rule"].replace("NMS IoU 0.5", "NMS")))
    mut("nms_changed", "change", lambda m: m["coarse"]["decode"].__setitem__("rule", m["coarse"]["decode"]["rule"].replace("NMS IoU 0.5", "NMS IoU 0.6")))
    mut("no_rule_ocr", "fail", lambda m: m["ocr"]["decode"].pop("rule"))
    mut("alphabet_short", "fail", lambda m: m["ocr"]["decode"].__setitem__("rule", m["ocr"]["decode"]["rule"][:-1]))
    mut("blank_missing", "fail", lambda m: m["ocr"]["decode"].__setitem__("rule", m["ocr"]["decode"]["rule"].replace("blank 35", "blank")))
    mut("blank_moved", "fail", lambda m: m["ocr"]["decode"].__setitem__("rule", m["ocr"]["decode"]["rule"].replace("blank 35", "blank 34")))
    mut("ocr_units_differ", "fail", lambda m: head(m, "ocr", "ctc_head")["real_value_of_one_step_per_channel"].__setitem__(5, 0.5))
    mut("helmet_units_differ", "fail", lambda m: head(m, "helmet", "logits")["real_value_of_one_step_per_channel"].__setitem__(1, 0.5))
    mut("helmet_rule_order", "change", lambda m: m["helmet"]["decode"].__setitem__("rule", m["helmet"]["decode"]["rule"].replace("0 helmet, 1 no_helmet", "0 no_helmet, 1 helmet")))
    mut("helmet_name_dropped", "fail", lambda m: m["helmet"]["decode"].__setitem__("rule", m["helmet"]["decode"]["rule"].replace(", 2 unverifiable", "")))
    mut("plate_rule_corner", "fail", lambda m: m["plate"]["decode"].__setitem__("rule", m["plate"]["decode"]["rule"].replace("8 col + 4 + 8 dx_k", "8 col + 3 + 8 dx_k")))
    mut("plate_no_readability", "fail", lambda m: head(m, "plate", "corners")["channels"][9].__setitem__("name", "readable"))
    mut("plate_order", "fail", lambda m: m["plate"]["decode"].__setitem__("rule", m["plate"]["decode"]["rule"].replace("TL TR BR BL", "TL BL BR TR")))
    mut("unit_value_changed", "change", lambda m: head(m, "coarse", "vehicle_head")["real_value_of_one_step_per_channel"].__setitem__(0, 0.0014))
    mut("meta_schema_changed", "change", lambda m: m["coarse"].__setitem__("schema", "EITS_SCNN_INT8_MODEL_META_2"))
    mut("extra_key_ignored", "change", lambda m: m["coarse"].__setitem__("note", "x"))
    os.makedirs(outdir, exist_ok=True)
    listing = []
    for mid, expect, fn in muts:
        meta = copy.deepcopy(base)
        fn(meta)
        d = os.path.join(outdir, mid)
        if os.path.isdir(d):
            shutil.rmtree(d)
        for model, doc in meta.items():
            os.makedirs(os.path.join(d, model))
            with open(os.path.join(d, model, "meta.json"), "w") as f:
                json.dump(doc, f, indent=1, sort_keys=True, allow_nan=True)
        listing.append("%s %s" % (mid, expect))
    # file level damage: invalid JSON, missing file
    for mid, kind in (("invalid_json", "json"), ("missing_meta", "missing"), ("empty_meta", "empty")):
        d = os.path.join(outdir, mid)
        if os.path.isdir(d):
            shutil.rmtree(d)
        for model in base:
            os.makedirs(os.path.join(d, model))
            src = os.path.join(o.CONTRACT, model, "meta.json")
            dst = os.path.join(d, model, "meta.json")
            if model == "plate" and kind == "json":
                with open(src) as f:
                    t = f.read()
                with open(dst, "w") as f:
                    f.write(t[:len(t) // 2])
            elif model == "plate" and kind == "missing":
                pass
            elif model == "plate" and kind == "empty":
                open(dst, "w").close()
            else:
                shutil.copyfile(src, dst)
        listing.append("%s fail" % mid)
    with open(os.path.join(outdir, "LIST"), "w") as f:
        f.write("\n".join(listing) + "\n")
    return 0


# ------------------------------------------------------------------------------------------ main


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd")
    sub.add_parser("selftest")
    g = sub.add_parser("gen")
    g.add_argument("--out", required=True)
    g.add_argument("--quick", action="store_true")
    g.add_argument("--only", default="")
    c = sub.add_parser("consts-table")
    c.add_argument("--out", required=True)
    cm = sub.add_parser("contract-mutants")
    cm.add_argument("--out", required=True)
    ca = sub.add_parser("consts-audit")
    ca.add_argument("--header", required=True)
    a = ap.parse_args()
    if a.cmd == "selftest":
        return selftest()
    if a.cmd == "contract-mutants":
        return contract_mutants(a.out)
    if a.cmd == "consts-audit":
        return consts_audit(a.header)
    if a.cmd == "consts-table":
        consts_table(a.out)
        return 0
    if a.cmd == "gen":
        try:
            o.golden()
        except Exception as e:                      # GoldenBlocked / GoldenError
            print("FW3-GEN: BLOCKED golden data: %s" % e)
            return 3
        os.makedirs(a.out, exist_ok=True)
        t0 = time.time()
        only = set(a.only.split(",")) if a.only else None

        def want(k):
            return only is None or k in only
        if want("valid"):
            ss = gen_valid_streams(a.out, a.quick)
            print("FW3-GEN: valid streams %d (%.1fs)" % (ss.count, time.time() - t0))
        if want("fill"):
            ss = exact_fill_streams(a.out)
            print("FW3-GEN: ring-fill streams %d" % ss.count)
        if want("fuzz"):
            ss = mutate_streams(a.out, a.quick)
            print("FW3-GEN: mutated streams %d (%.1fs)" % (ss.count, time.time() - t0))
        if want("decode"):
            n = decode_vectors(a.out, a.quick)
            print("FW3-GEN: decode vectors, %d golden detections (%.1fs)" % (n, time.time() - t0))
        if want("roi"):
            roi_vectors(a.out, a.quick)
            print("FW3-GEN: roi vectors (%.1fs)" % (time.time() - t0))
        if want("consts"):
            consts_expect(a.out)
            print("FW3-GEN: constants expectation")
        return 0
    ap.print_help()
    return 2


if __name__ == "__main__":
    sys.exit(main())
