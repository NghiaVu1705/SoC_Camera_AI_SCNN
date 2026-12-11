#!/usr/bin/env python3
"""fw3_oracle.py - independent oracles for the FW3 verification suite (head record v2, fragment
reassembly, ROI decode, decode constants).  Written from Spec v2.4 Appendix D.8 / the contract
meta.json files / the Firmware Plan rows F7-04, F6-07, F6-11, F6-12, NOT from the author code.

Everything the C tests compare against is computed here with Python integers, Fractions and
doubles (zlib.crc32 is the CRC oracle).  Golden tensors come through Verification/analysis/
golden_io.py (SHA-256 checked, external).  Standard library only; run with python3 -B.
"""
import hashlib
import json
import math
import os
import random
import struct
import sys
import zlib
from fractions import Fraction

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.abspath(__file__))
FPGA = os.path.normpath(os.path.join(HERE, "..", "..", ".."))          # .../SoC_Camera_AI_FPGA
sys.path.insert(0, os.path.join(FPGA, "Verification", "analysis"))
sys.path.insert(0, os.path.join(FPGA, "Verification", "oracle"))

CONTRACT = os.path.join(FPGA, "src", "model", "contract")

# ----------------------------------------------------------------------------- Spec D.8 constants
MAGIC = 0x45484452
VERSION = 2
DTYPE_S32 = 1            # Spec: "S32 raw for HEAD"; the numeric code is the RTL's (eits_p10_head_writer DTYPE=1)
FLAG_LAST = 0x01
FLAG_FIRST = 0x02
LANES = 12
TILE_W = 16
TILE_H = 8               # engine tile of the delivered model (Spec D.8 sizes: 128 px per record)
MAX_PAYLOAD = 6144
HEAD_BYTES = 32

# node ids of the head nodes of the delivered 84-node program (Spec D.1: next_node = 0xFF at 46, 59, 71, 83)
NODE_VEHICLE, NODE_RIDER, NODE_HELMET, NODE_PLATE, NODE_OCR = 39, 46, 59, 71, 83
MODEL_COARSE, MODEL_HELMET, MODEL_PLATE, MODEL_OCR = 0, 1, 2, 3


def pad32(n):
    return (n + 31) & ~31


def groups(c):
    return (c + LANES - 1) // LANES


def lanes(c, g):
    return min(LANES, c - LANES * g) if LANES * g < c else 0


def ack_len(byte_len):
    return HEAD_BYTES + pad32(byte_len)


def crc32_padded(payload):
    """CRC-32 (IEEE 802.3, reflected, init FFFFFFFF, final xor) of the payload zero padded to 32 B."""
    return zlib.crc32(bytes(payload) + b"\x00" * (pad32(len(payload)) - len(payload))) & 0xFFFFFFFF


def crc32_bitwise(data):
    """Second, table-free CRC-32 implementation: cross-checks zlib inside the self-test."""
    crc = 0xFFFFFFFF
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ (0xEDB88320 if crc & 1 else 0)
    return crc ^ 0xFFFFFFFF


HEAD_FMT = "<IBBBBIBBHHHIHHI"      # magic ver model dtype flags frame node group C H W byte_len ty tx crc


def make_head(model, flags, frame_id, node, group, C, H, W, byte_len, ty, tx, crc,
              version=VERSION, magic=MAGIC, dtype=DTYPE_S32):
    h = struct.pack(HEAD_FMT, magic, version, model, dtype, flags, frame_id, node, group, C, H, W,
                    byte_len, ty, tx, crc)
    assert len(h) == HEAD_BYTES
    return h


def parse_head(h):
    (magic, version, model, dtype, flags, frame_id, node, group, C, H, W, byte_len, ty, tx,
     crc) = struct.unpack(HEAD_FMT, bytes(h))
    return dict(magic=magic, version=version, model=model, dtype=dtype, flags=flags,
                frame_id=frame_id, node=node, group=group, C=C, H=H, W=W, byte_len=byte_len,
                tile_y=ty, tile_x=tx, crc=crc)


# ----------------------------------------------------------------------------- records
class Rec(object):
    """One record as written to the ring: 32-byte head + payload padded to a multiple of 32."""

    def __init__(self, head, payload_padded, tag=""):
        self.head = bytes(head)
        self.payload = bytes(payload_padded)
        self.tag = tag

    @property
    def total(self):
        return len(self.head) + len(self.payload)

    def wire(self):
        return self.head + self.payload

    def fields(self):
        return parse_head(self.head)

    def copy(self):
        return Rec(self.head, self.payload, self.tag)


class Frag(object):
    def __init__(self, group, ty, tx, rows, cols, payload):
        self.group, self.ty, self.tx, self.rows, self.cols, self.payload = group, ty, tx, rows, cols, payload


def tile_payload(vals, C, H, W, group, ty, tx, rows, cols):
    """Spec D.8 element order: pixels in raster order inside the tile, per pixel the lanes 0..lanes-1."""
    ln = lanes(C, group)
    out = []
    for p in range(rows * cols):
        y = ty + p // cols
        x = tx + p % cols
        for l in range(ln):
            c = LANES * group + l
            out.append(vals[(c * H + y) * W + x])
    return struct.pack("<%di" % len(out), *out)


def engine_fragments(vals, C, H, W):
    """The tile x group fragments of the delivered engine: 16x8 tiles (clipped by the plane), groups of 12."""
    frs = []
    for ty in range(0, H, TILE_H):
        rows = min(TILE_H, H - ty)
        for tx in range(0, W, TILE_W):
            cols = min(TILE_W, W - tx)
            for g in range(groups(C)):
                frs.append(Frag(g, ty, tx, rows, cols, tile_payload(vals, C, H, W, g, ty, tx, rows, cols)))
    return frs


def random_fragments(vals, C, H, W, rng):
    """A random but legal partition of the (group, pixel) space: column stripes at multiples of 16 (the
    tile width is min(16, W - tile_x), so a stripe is the only legal width), per (stripe, group) an
    independent random row partition; payload limit 6144 B honoured."""
    frs = []
    for tx in range(0, W, TILE_W):
        cols = min(TILE_W, W - tx)
        for g in range(groups(C)):
            ln = lanes(C, g)
            max_rows = max(1, MAX_PAYLOAD // (cols * ln * 4))
            ty = 0
            while ty < H:
                rows = min(rng.randint(1, max(1, min(max_rows, 9))), H - ty)
                frs.append(Frag(g, ty, tx, rows, cols, tile_payload(vals, C, H, W, g, ty, tx, rows, cols)))
                ty += rows
    return frs


def order_fragments(frs, how, rng=None):
    frs = list(frs)
    if how == "natural":
        return frs
    if how == "reverse":
        return frs[::-1]
    if how == "group_major":
        return sorted(frs, key=lambda f: (f.group, f.ty, f.tx))
    if how == "column_major":
        return sorted(frs, key=lambda f: (f.tx, f.ty, f.group))
    if how == "shuffle":
        rng.shuffle(frs)
        return frs
    raise ValueError(how)


def head_records(frs, model, frame_id, node, C, H, W, tag=""):
    """Records of one head in the order given; FIRST on the first, LAST on the last (Spec D.8)."""
    recs = []
    n = len(frs)
    for i, f in enumerate(frs):
        flags = (FLAG_FIRST if i == 0 else 0) | (FLAG_LAST if i == n - 1 else 0)
        pay = f.payload + b"\x00" * (pad32(len(f.payload)) - len(f.payload))
        crc = crc32_padded(f.payload)
        h = make_head(model, flags, frame_id, node, f.group, C, H, W, len(f.payload), f.ty, f.tx, crc)
        recs.append(Rec(h, pay, tag))
    return recs


# ----------------------------------------------------------------------------- reference acceptor
class Verdict(object):
    def __init__(self, kind, consumed, why=""):
        self.kind = kind            # "ok" | "reject" | "incomplete"
        self.consumed = consumed    # records accepted (and ACKed) before the first error / end
        self.why = why

    def __repr__(self):
        return "Verdict(%s, consumed=%d, %s)" % (self.kind, self.consumed, self.why)


def accept_stream(recs, frame_id, model, heads):
    """Reference acceptor derived from Spec D.8: `heads` = {node: (C, H, W)}.  Returns Verdict.

    Per record (context free): magic, version 2, dtype S32, reserved flag bits, frame, model, node,
    shape equal to the armed head, group exists, byte_len whole pixels of the lanes and <= 6144,
    tile inside the plane with pixels divisible by the tile width, CRC-32 of the padded payload, zero
    padding.  In context: FIRST exactly on the first record of a head, no record after LAST,
    no (group, pixel) delivered twice, LAST only when every pixel of every group arrived and no LAST
    missing once everything arrived."""
    st = {}
    for node, (C, H, W) in heads.items():
        st[node] = dict(first=False, done=False, cover=set(), total=groups(C) * H * W, C=C, H=H, W=W,
                        sum=0)
    for i, r in enumerate(recs):
        f = r.fields()
        if f["magic"] != MAGIC:
            return Verdict("reject", i, "magic")
        if f["version"] != VERSION:
            return Verdict("reject", i, "version")
        if f["dtype"] != DTYPE_S32:
            return Verdict("reject", i, "dtype")
        if f["flags"] & 0xFC:
            return Verdict("reject", i, "flags")
        if f["frame_id"] != frame_id:
            return Verdict("reject", i, "frame")
        if f["model"] != model:
            return Verdict("reject", i, "model")
        if f["node"] not in st:
            return Verdict("reject", i, "node")
        s = st[f["node"]]
        C, H, W = s["C"], s["H"], s["W"]
        if (f["C"], f["H"], f["W"]) != (C, H, W):
            return Verdict("reject", i, "shape")
        if f["group"] >= groups(C):
            return Verdict("reject", i, "group")
        ln = lanes(C, f["group"])
        bl = f["byte_len"]
        if bl == 0 or bl > MAX_PAYLOAD or bl % (4 * ln):
            return Verdict("reject", i, "size")
        px = bl // (4 * ln)
        ty, tx = f["tile_y"], f["tile_x"]
        if ty >= H or tx >= W:
            return Verdict("reject", i, "tile")
        cols = min(TILE_W, W - tx)
        if px % cols:
            return Verdict("reject", i, "tile")
        rows = px // cols
        if ty + rows > H:
            return Verdict("reject", i, "tile")
        # the payload really present in the ring: byte_len padded
        pl = r.payload
        want_len = pad32(bl)
        if len(pl) < want_len:
            return Verdict("reject", i, "ring")
        pl = pl[:want_len]
        if zlib.crc32(pl) & 0xFFFFFFFF != f["crc"]:
            return Verdict("reject", i, "crc")
        if any(pl[bl:]):
            return Verdict("reject", i, "pad")
        # context
        if s["done"]:
            return Verdict("reject", i, "after_last")
        want_first = not s["first"]
        if bool(f["flags"] & FLAG_FIRST) != want_first:
            return Verdict("reject", i, "first")
        cells = [(f["group"], (ty + p // cols) * W + tx + p % cols) for p in range(px)]
        if any(c in s["cover"] for c in cells):
            return Verdict("reject", i, "overlap")
        s["cover"].update(cells)
        s["first"] = True
        s["sum"] += bl
        complete = len(s["cover"]) == s["total"]
        if f["flags"] & FLAG_LAST:
            if not complete:
                return Verdict("reject", i, "missing")
            s["done"] = True
        elif complete:
            return Verdict("reject", i, "complete_without_last")
    if all(s["done"] for s in st.values()):
        return Verdict("ok", len(recs))
    return Verdict("incomplete", len(recs))


# ----------------------------------------------------------------------------- golden access
_GOLDEN = [None]


def golden():
    if _GOLDEN[0] is None:
        import golden_io as gio
        _GOLDEN[0] = gio.Golden()
    return _GOLDEN[0]


def golden_head(model, case, node_name):
    t = golden().node_output(model, case, node_name)
    return t.shape, t.values(), t.data


HEADS = {
    # model key: (job model code, [(node id, golden node name)])
    "coarse": (MODEL_COARSE, [(NODE_VEHICLE, "vehicle_head"), (NODE_RIDER, "rider_head")]),
    "helmet": (MODEL_HELMET, [(NODE_HELMET, "logits")]),
    "plate": (MODEL_PLATE, [(NODE_PLATE, "corners")]),
    "ocr": (MODEL_OCR, [(NODE_OCR, "ctc_head")]),
}


# ----------------------------------------------------------------------------- contract / constants
def load_meta(model):
    with open(os.path.join(CONTRACT, model, "meta.json"), "rb") as f:
        raw = f.read()
    return json.loads(raw.decode("utf-8")), hashlib.sha256(raw).hexdigest()


def q32(real):
    """Real value -> Q0.32 as exact rational (not rounded)."""
    return Fraction(real) * (1 << 32)


def expected_consts():
    """name -> expectation, derived from the contract text only.  An int is an exact value, a tuple
    ('q32', real_float) means round-to-nearest of real * 2^32 (+-0.5 allowed), ('str', s) a string."""
    out = {}
    cm, cm_sha = load_meta("coarse")
    hm, hm_sha = load_meta("helmet")
    pm, pm_sha = load_meta("plate")
    om, om_sha = load_meta("ocr")
    out["EITS_DECODE_CONTRACT_SCHEMA"] = ("str", cm["schema"])
    for key, sha in (("COARSE", cm_sha), ("HELMET", hm_sha), ("PLATE", pm_sha), ("OCR", om_sha)):
        out["EITS_DECODE_META_SHA256_" + key] = ("str", sha)
    out["EITS_DECODE_UNIT_FRAC_BITS"] = 32
    # clamp and NMS come from the meaning strings / rule text
    meaning = cm["decode"]["heads"]["vehicle_head"]["channels"][2]["meaning"]
    assert "clamp(v, -4, 6)" in meaning, meaning
    out["EITS_DECODE_LOG_CLAMP_LO_Q16"] = -4 * 65536
    out["EITS_DECODE_LOG_CLAMP_HI_Q16"] = 6 * 65536
    assert "NMS IoU 0.5" in cm["decode"]["rule"]
    out["EITS_DECODE_NMS_IOU_Q16"] = 32768

    def head_consts(prefix, head, names):
        chs = {c["name"]: c["index"] for c in head["channels"]}
        shape = head["shape_chw"]
        out[prefix + "_CHANNELS"] = shape[0]
        out[prefix + "_H"] = shape[1]
        out[prefix + "_W"] = shape[2]
        out[prefix + "_STRIDE"] = head["stride_px"]
        for macro, chname in names:
            out[macro] = chs[chname]
        units = head["real_value_of_one_step_per_channel"]
        assert len(units) == shape[0]
        return units

    veh = cm["decode"]["heads"]["vehicle_head"]
    vu = head_consts("EITS_DECODE_VEH", veh,
                     [("EITS_DECODE_VEH_CH_OBJ", "objectness"), ("EITS_DECODE_VEH_CH_MOTORCYCLE", "motorcycle"),
                      ("EITS_DECODE_VEH_CH_W", "box_w"), ("EITS_DECODE_VEH_CH_H", "box_h"),
                      ("EITS_DECODE_VEH_CH_CX", "centre_x"), ("EITS_DECODE_VEH_CH_CY", "centre_y"),
                      ("EITS_DECODE_VEH_CH_CONTACT_DX", "contact_dx"),
                      ("EITS_DECODE_VEH_CH_CONTACT_DY", "contact_dy")])
    rid = cm["decode"]["heads"]["rider_head"]
    ru = head_consts("EITS_DECODE_RID", rid,
                     [("EITS_DECODE_RIDER_CH_OBJ", "rider_objectness"), ("EITS_DECODE_RIDER_CH_W", "rider_w"),
                      ("EITS_DECODE_RIDER_CH_H", "rider_h"), ("EITS_DECODE_RIDER_CH_CX", "rider_centre_x"),
                      ("EITS_DECODE_RIDER_CH_CY", "rider_centre_y"), ("EITS_DECODE_HEAD_CH_OBJ", "head_objectness"),
                      ("EITS_DECODE_HEAD_CH_W", "head_w"), ("EITS_DECODE_HEAD_CH_H", "head_h"),
                      ("EITS_DECODE_HEAD_CH_CX", "head_centre_x"), ("EITS_DECODE_HEAD_CH_CY", "head_centre_y"),
                      ("EITS_DECODE_HEAD_CH_VIS", "head_visibility"),
                      ("EITS_DECODE_HEAD_CH_TO_RIDER_DX", "head_to_rider_dx"),
                      ("EITS_DECODE_HEAD_CH_TO_RIDER_DY", "head_to_rider_dy")])
    pl = pm["decode"]["heads"]["corners"]
    pu = head_consts("EITS_DECODE_PLATE", pl,
                     [("EITS_DECODE_PLATE_CH_OBJ", "objectness"), ("EITS_DECODE_PLATE_CH_READABILITY", "readability"),
                      ("EITS_DECODE_PLATE_CH_TL_X", "tl_x"), ("EITS_DECODE_PLATE_CH_TL_Y", "tl_y"),
                      ("EITS_DECODE_PLATE_CH_TR_X", "tr_x"), ("EITS_DECODE_PLATE_CH_TR_Y", "tr_y"),
                      ("EITS_DECODE_PLATE_CH_BR_X", "br_x"), ("EITS_DECODE_PLATE_CH_BR_Y", "br_y"),
                      ("EITS_DECODE_PLATE_CH_BL_X", "bl_x"), ("EITS_DECODE_PLATE_CH_BL_Y", "bl_y")])
    # plate rule: corner k = (8 col + 4 + 8 dx_k, 8 row + 4 + 8 dy_k) in the 192x128 letterbox
    rule = pm["decode"]["rule"]
    assert "8 col + 4 + 8 dx_k" in rule and "192x128" in rule, rule
    out["EITS_DECODE_PLATE_CELL_HALF"] = 4
    out["EITS_DECODE_PLATE_CORNER_SCALE"] = 8
    out["EITS_DECODE_PLATE_LETTERBOX_W"] = 192
    out["EITS_DECODE_PLATE_LETTERBOX_H"] = 128
    # helmet / ocr
    hl = hm["decode"]["heads"]["logits"]
    out["EITS_DECODE_HELMET_CLASSES"] = hl["shape_chw"][0]
    hu = hl["real_value_of_one_step_per_channel"]
    assert len(set(hu)) == 1
    out["EITS_DECODE_HELMET_UNIT_Q32"] = ("q32", hu[0])
    ocr = om["decode"]["heads"]["ctc_head"]
    out["EITS_DECODE_OCR_CLASSES"] = ocr["shape_chw"][0]
    out["EITS_DECODE_OCR_STEPS"] = ocr["shape_chw"][2]
    orule = om["decode"]["rule"]
    alphabet = orule.split("alphabet ")[1].strip()
    out["EITS_DECODE_OCR_ALPHABET"] = ("str", alphabet)
    assert "blank 35" in orule
    out["EITS_DECODE_OCR_BLANK"] = 35
    assert len(alphabet) + 1 == ocr["shape_chw"][0] and ocr["shape_chw"][0] - 1 == 35
    ou = ocr["real_value_of_one_step_per_channel"]
    assert len(set(ou)) == 1
    out["EITS_DECODE_OCR_UNIT_Q32"] = ("q32", ou[0])
    return out, dict(veh=vu, rid=ru, plate=pu, helmet=hu[0], ocr=ou[0])


def helmet_class_names():
    hm, _ = load_meta("helmet")
    rule = hm["decode"]["rule"]
    # "...: 0 helmet, 1 no_helmet, 2 unverifiable"
    tail = rule.split(": ")[-1]
    names = []
    for part in tail.split(","):
        idx, name = part.strip().split(" ", 1)
        assert int(idx) == len(names)
        names.append(name.strip())
    return names


# ----------------------------------------------------------------------------- decode reference
def sigmoid(x):
    if x >= 0:
        return 1.0 / (1.0 + math.exp(-x))
    e = math.exp(x)
    return e / (1.0 + e)


def rnd(v):
    """Round half away from zero (the firmware rounds the Q16.16 value that way)."""
    return int(math.floor(abs(v) + 0.5)) * (1 if v >= 0 else -1)


class DecodeTarget(object):
    def __init__(self, name, model, head, C, H, W, stride, obj, cls, base_class, w, h, cx, cy, vis, units,
                 topk, thr=0.5):
        self.__dict__.update(locals())


def decode_targets():
    cm, _ = load_meta("coarse")
    veh = cm["decode"]["heads"]["vehicle_head"]
    rid = cm["decode"]["heads"]["rider_head"]
    vu = veh["real_value_of_one_step_per_channel"]
    ru = rid["real_value_of_one_step_per_channel"]
    return {
        "vehicle": DecodeTarget("vehicle", "coarse", "vehicle_head", 8, 48, 80, 8, 0, 1, 0, 2, 3, 4, 5, None, vu, 16),
        "rider": DecodeTarget("rider", "coarse", "rider_head", 13, 96, 160, 4, 0, None, 2, 1, 2, 3, 4, None, ru, 16),
        "head": DecodeTarget("head", "coarse", "rider_head", 13, 96, 160, 4, 5, None, 3, 6, 7, 8, 9, 12, ru, 16),
    }


def iou_q16_ref(a, b):
    """Exact integer IoU in Q16.16 (floor), boxes (x, y, w, h)."""
    ax, ay, aw, ah = a
    bx, by, bw, bh = b
    if aw <= 0 or ah <= 0 or bw <= 0 or bh <= 0:
        return 0
    ix1, iy1 = max(ax, bx), max(ay, by)
    ix2, iy2 = min(ax + aw, bx + bw), min(ay + ah, by + bh)
    if ix2 <= ix1 or iy2 <= iy1:
        return 0
    inter = (ix2 - ix1) * (iy2 - iy1)
    uni = aw * ah + bw * bh - inter
    if uni <= 0:
        return 0
    return (inter << 16) // uni


def decode_ref(t, raw, thr=0.5, topk=None, capacity=1 << 30, unit_override=None, clamp_centre=False, legacy_capacity=False):
    """Float reference of the decode rule (contract meta 'rule'): objectness logit = raw * unit;
    sigmoid >= threshold; 3x3 raw peak (a neighbour strictly larger disables it, ties are peaks);
    centre = (col + dx) * stride; side = stride * exp(clamp(v, -4, 6)); class / visibility by sign of the
    logit; candidates sorted by objectness (stable, raster order), per-class NMS (suppress when the IoU of
    the rounded boxes is above 1/2), top-k.  Returns a list of dicts with real and rounded values."""
    units = unit_override if unit_override is not None else t.units
    C, H, W = t.C, t.H, t.W
    hw = H * W
    obj = raw[t.obj * hw:(t.obj + 1) * hw]
    uo = units[t.obj]
    cands = []
    for row in range(H):
        for col in range(W):
            i = row * W + col
            v = obj[i]
            peak = True
            for dr in (-1, 0, 1):
                rr = row + dr
                if rr < 0 or rr >= H:
                    continue
                for dc in (-1, 0, 1):
                    cc = col + dc
                    if (dr == 0 and dc == 0) or cc < 0 or cc >= W:
                        continue
                    if obj[rr * W + cc] > v:
                        peak = False
                        break
                if not peak:
                    break
            if not peak:
                continue
            logit = v * uo
            score = sigmoid(logit)
            if thr <= 0.0:
                ok = True
            elif thr >= 1.0:
                ok = False
            else:
                ok = logit >= math.log(thr / (1.0 - thr))
            if not ok:
                continue
            cands.append((row, col, i, v, score))
    out = []
    if legacy_capacity:
        # The behaviour of the baseline decoder when more peaks pass than the caller's capacity: candidates are taken in
        # raster order; once the list is full a candidate replaces the FIRST entry of minimal score if it is strictly better.
        # Not a Spec rule (the Spec is silent): used by the over-capacity regression vectors only.
        lst = []
        for c in cands:
            q = int(round(c[4] * 65536.0))
            if len(lst) < capacity:
                lst.append((q, c))
            else:
                w = 0
                for k in range(1, len(lst)):
                    if lst[k][0] < lst[w][0]:
                        w = k
                if q > lst[w][0]:
                    lst[w] = (q, c)
        cands = [c for q, c in sorted(lst, key=lambda e: -e[0])]       # stable: equal scores keep the list order
        capacity = 1 << 30
    else:
        # score (Q16.16, nearest) descending, raster order on ties: the firmware sorts the quantised score, so
        # saturated scores (|logit| > ~8) tie there even when their raw values differ
        cands.sort(key=lambda c: (-int(round(c[4] * 65536.0)), c[2]))
    for row, col, i, v, score in cands:
        def val(ch):
            return raw[ch * hw + i] * units[ch]
        dx, dy = val(t.cx), val(t.cy)
        if clamp_centre:
            dx = min(max(dx, -4.0), 6.0)
            dy = min(max(dy, -4.0), 6.0)
        lw = min(max(val(t.w), -4.0), 6.0)
        lh = min(max(val(t.h), -4.0), 6.0)
        cx = (col + dx) * t.stride
        cy = (row + dy) * t.stride
        w = t.stride * math.exp(lw)
        h = t.stride * math.exp(lh)
        cls = t.base_class
        if t.cls is not None and val(t.cls) >= 0.0:
            cls += 1
        vis = 1 if (t.vis is not None and val(t.vis) >= 0.0) else 0
        icx, icy = rnd(cx), rnd(cy)
        iw, ih = max(1, rnd(w)), max(1, rnd(h))
        ix, iy = icx - iw // 2, icy - ih // 2
        out.append(dict(cls=cls, cell=i, score=score, cx=cx, cy=cy, w=w, h=h, icx=icx, icy=icy, iw=iw, ih=ih,
                        ix=ix, iy=iy, vis=vis, raw=v))
    out = out[:capacity] if capacity < len(out) else out
    keep = []
    kmax = topk if topk is not None else t.topk
    for d in out:
        if len(keep) >= kmax:
            break                                   # the first kmax survivors do not depend on later candidates
        if any(k["cls"] == d["cls"] and iou_q16_ref((k["ix"], k["iy"], k["iw"], k["ih"]),
                                                   (d["ix"], d["iy"], d["iw"], d["ih"])) > 32768
               for k in keep):
            continue
        keep.append(d)
    return keep[:kmax]


# ----------------------------------------------------------------------------- ROI references
def helmet_ref(logits):
    best = 0
    for i in (1, 2):
        if logits[i] > logits[best]:
            best = i
    srt = sorted(logits, reverse=True)
    return dict(cls=best, tie=1 if srt[0] == srt[1] else 0, margin=srt[0] - srt[1])


def ocr_ref(raw, alphabet, blank=35, steps=40, classes=36):
    syms = []
    margins = []
    tie = 0
    for s in range(steps):
        col = [raw[c * steps + s] for c in range(classes)]
        best = 0
        for c in range(1, classes):
            if col[c] > col[best]:
                best = c
        srt = sorted(col, reverse=True)
        if srt[0] == srt[1]:
            tie = 1
        margins.append(srt[0] - srt[1])
        syms.append(best)
    text = []
    prev = blank
    for s in syms:
        if s != blank and s != prev:
            text.append(alphabet[s])
        prev = s
    return dict(symbols=syms, text="".join(text), min_margin=min(margins), tie=tie)


def plate_ref(raw, units, C=10, H=16, W=24):
    """Plate head: arg-max objectness cell (first in raster order), corner k = (8 col + 4 + 8 dx_k, 8 row + 4
    + 8 dy_k), TL TR BR BL, exact (Fraction) coordinates; readability by sign."""
    hw = H * W
    best = 0
    for i in range(1, hw):
        if raw[i] > raw[best]:
            best = i
    row, col = divmod(best, W)
    corners = []
    for k in range(4):
        cx_ch, cy_ch = 1 + 2 * k, 2 + 2 * k
        dx = Fraction(raw[cx_ch * hw + best]) * Fraction(units[cx_ch])
        dy = Fraction(raw[cy_ch * hw + best]) * Fraction(units[cy_ch])
        corners.append((8 * col + 4 + 8 * dx, 8 * row + 4 + 8 * dy))
    logit = raw[best] * units[0]
    return dict(cell=best, row=row, col=col, corners=corners, objectness_raw=raw[best],
                score=sigmoid(logit), readable=1 if raw[9 * hw + best] >= 0 else 0,
                valid=1 if raw[best] >= 0 else 0)


def solve_homography(src, dst):
    """Exact projective map (Fractions) sending the 4 points src[i] to dst[i]; returns 3x3 matrix with
    m[2][2] = 1 (8x8 Gauss-Jordan)."""
    A = []
    b = []
    for (x, y), (u, v) in zip(src, dst):
        x, y, u, v = Fraction(x), Fraction(y), Fraction(u), Fraction(v)
        A.append([x, y, 1, 0, 0, 0, -u * x, -u * y])
        b.append(u)
        A.append([0, 0, 0, x, y, 1, -v * x, -v * y])
        b.append(v)
    n = 8
    M = [A[i] + [b[i]] for i in range(n)]
    for c in range(n):
        p = next(r for r in range(c, n) if M[r][c] != 0)
        M[c], M[p] = M[p], M[c]
        piv = M[c][c]
        M[c] = [e / piv for e in M[c]]
        for r in range(n):
            if r != c and M[r][c] != 0:
                f = M[r][c]
                M[r] = [e - f * g for e, g in zip(M[r], M[c])]
    h = [M[i][n] for i in range(n)]
    return [[h[0], h[1], h[2]], [h[3], h[4], h[5]], [h[6], h[7], Fraction(1)]]


def matmul3(a, b):
    return [[sum(a[i][k] * b[k][j] for k in range(3)) for j in range(3)] for i in range(3)]


def rect_to_quad_index_homography(corners, dst_w, dst_h):
    """H_index(x, y) = H_cont(x + 1/2, y + 1/2) - 1/2 where H_cont maps the rectangle [0,dst_w]x[0,dst_h]
    onto TL TR BR BL (continuous coordinates).  Returns the 8 coefficients as exact Fractions."""
    rect = [(0, 0), (dst_w, 0), (dst_w, dst_h), (0, dst_h)]
    m = solve_homography(rect, corners)
    half = Fraction(1, 2)
    tp = [[1, 0, half], [0, 1, half], [0, 0, 1]]
    tm = [[1, 0, -half], [0, 1, -half], [0, 0, 1]]
    mi = matmul3(tm, matmul3(m, tp))
    s = mi[2][2]
    mi = [[e / s for e in row] for row in mi]
    return [mi[0][0], mi[0][1], mi[0][2], mi[1][0], mi[1][1], mi[1][2], mi[2][0], mi[2][1]]


def apply_h(h, x, y):
    """Apply 8 real coefficients (h8 = 1) at a real point."""
    den = h[6] * x + h[7] * y + 1
    return (h[0] * x + h[1] * y + h[2]) / den, (h[3] * x + h[4] * y + h[5]) / den


def homography_pixel_oracle(h_q16, x, y):
    """The preprocess oracle (Verification/oracle/preprocess_ref.py homography_q16_16, div_rne)."""
    import preprocess_ref as pr
    return pr.homography_q16_16(x, y, tuple(h_q16))
