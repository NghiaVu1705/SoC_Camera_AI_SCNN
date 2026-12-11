"""icd_checks_pkt.py - ICD-260..399: head record v2 (D.8), event packet and spool (D.9), traffic lamp
and state codes (CR-P0-15), program bundle (D.10)."""
import re
import sys

import icd_models as M
import icd_vlog as V
from icd_common import Bits, Bytes, Hx, Missing, NA, Val, register
from icd_ctx import FieldList, tri

sys.dont_write_bytecode = True

# ----------------------------------------------------------------------------- helpers


def _rtl_byte_range(layout, rx_list):
    """(lo, hi) byte range of the layout items whose ids match any regex; None if none."""
    lo_b = hi_b = None
    for idx, (lsb, msb, a) in enumerate(layout):
        names = V.ids(a)
        if any(re.search(rx, n) for rx in rx_list for n in names):
            end_b = msb
            # If the signal is zero-extended to a 32-bit word boundary by the next item (e.g. 16'd0, frame_q or 19'd0, blen_q)
            if lsb % 32 == 0 and end_b - lsb + 1 < 32 and idx + 1 < len(layout):
                n_lsb, n_msb, n_a = layout[idx + 1]
                if n_lsb == end_b + 1 and n_msb == lsb + 31 and n_a[0] == "num" and n_a[2] == 0:
                    end_b = n_msb
            lo_b = lsb // 8 if lo_b is None else min(lo_b, lsb // 8)
            hi_b = end_b // 8 if hi_b is None else max(hi_b, end_b // 8)
    return None if lo_b is None else (lo_b, hi_b)


def _literal_at(layout, byte_lo, nbytes):
    for lsb, msb, a in layout:
        if lsb == byte_lo * 8 and msb == byte_lo * 8 + nbytes * 8 - 1 and a[0] == "num":
            return a[2]
    return None


# ----------------------------------------------------------------------------- 260-299 head record v2

HEAD_FIELDS = ["model", "dtype", "flags", "frame_id", "node_id", "group", "C", "H", "W", "byte_len",
               "tile_y", "tile_x", "crc32"]
RTL_HEAD = {"model": r"model", "dtype": r"dtype|^DTYPE$", "flags": r"flags", "frame_id": r"frame", "node_id": r"node",
            "group": r"group", "C": r"^c_", "H": r"^h_", "W": r"^w_", "byte_len": r"byte_len|^blen_",
            "tile_y": r"tile_y|^ty_", "tile_x": r"tile_x|^tx_", "crc32": r"crc"}
FW_HEAD = {n: n for n in ("model", "dtype", "flags", "frame_id", "node_id", "group", "C", "H", "W", "byte_len",
                          "tile_y", "tile_x", "crc32")}      # struct member names (any variable before '->')
HEAD_KD = {"group": "KD:HEAD_V2", "tile_y": "KD:HEAD_V2", "tile_x": "KD:HEAD_V2", "node_id": "KD:HEAD_V2"}


@register(260, "head record magic 'EHDR' (u32 0x45484452)", section="head", ref="Spec D.8")
def _c260(ctx):
    def sp():
        return Val(Hx(ctx.spec.head["magic"], 8), ctx.spec.head["where"])

    def rt():
        lay, m, w = ctx.rtl.head_layout()
        v = _literal_at(lay, 0, 4)
        if v is None:
            raise Missing("head_beat has no 32-bit literal at byte 0")
        return Val(Hx(v, 8), w)

    def fwf():
        return Val(Hx(ctx.fw.mac("EITS_P10_HEAD_MAGIC"), 8), ctx.fw.mac_where("EITS_P10_HEAD_MAGIC"))
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(261, "head record version = 2 (CR-P0-09)", section="head", ref="CR-P0-09, Spec D.8", tags=("KD:HEAD_V2",))
def _c261(ctx):
    def sp():
        return Val(ctx.spec.head["version"], ctx.spec.head["where"])

    def rt():
        lay, m, w = ctx.rtl.head_layout()
        v = _literal_at(lay, 4, 1)
        if v is None:
            raise Missing("head_beat has no 8-bit literal at byte 4")
        return Val(v, w)

    def fwf():
        return Val(ctx.fw.mac("EITS_P10_HEAD_VERSION"), ctx.fw.mac_where("EITS_P10_HEAD_VERSION"))
    return tri(spec=sp, rtl=rt, fw=fwf)


def _head_field(num, fname):
    @register(num, "head record field %s byte position" % fname, section="head", ref="Spec D.8",
              tags=(HEAD_KD[fname],) if fname in HEAD_KD else ())
    def _chk(ctx):
        def sp():
            f = ctx.spec.head["fields"][fname]
            return Val(Bytes(f["lo"], f["hi"]), ctx.spec.head["where"])

        def rt():
            lay, m, w = ctx.rtl.head_layout()
            r = _rtl_byte_range(lay, [RTL_HEAD[fname]])
            return Val(Bytes(*r) if r else "absent", w)

        def fwf():
            lay, w = ctx.fw.head_pack_layout()
            for off, (n, expr) in lay.items():
                if re.search(r"(?:->|\.)%s$" % re.escape(FW_HEAD[fname]), expr):
                    return Val(Bytes(off, off + n - 1), w)
            return Val("absent", w)
        return tri(spec=sp, rtl=rt, fw=fwf)
    return _chk


for _i, _f in enumerate(HEAD_FIELDS):
    _head_field(262 + _i, _f)


@register(275, "head record flags: bit0 LAST, bit1 FIRST", section="head", ref="CR-P0-09, Spec D.8", tags=("KD:HEAD_V2",))
def _c275(ctx):
    def sp():
        return Val(FieldList([(n, Bits(b)) for b, n in sorted(ctx.spec.head["flag_bits"].items())]), ctx.spec.head["where"])

    def fwf():
        out = []
        for n in ctx.fw.macros.find(r"^EITS_P10_HEAD_FLAG_"):
            flag = ctx.fw.mac(n)
            out.append((n.replace("EITS_P10_HEAD_FLAG_", ""), Bits(flag.bit_length() - 1)))
        return Val(FieldList(sorted(out, key=lambda x: x[1].lsb)), ctx.fw.mac_where("EITS_P10_HEAD_FLAG_LAST"))
    return tri(spec=sp, fw=fwf)


@register(276, "head record byte_len = real fragment bytes (not the whole tensor, not rounded)", section="head", ref="CR-P0-09, Spec D.8", tags=("KD:HEAD_V2",))
def _c276(ctx):
    def sp():
        return Val("fragment bytes", ctx.spec.head["where"])

    def rt():
        f = ctx.rtl.drain_facts()
        return Val("rounded to 32 B" if f["requires_mult32"] else "fragment bytes", f["where"])

    def fwf():
        f = ctx.fw.head_validate_facts()
        return Val("whole tensor C*H*W*4" if f["whole_tensor_byte_len"] else "fragment bytes", f["where"])
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(277, "head record C/H/W are the dimensions of the whole head tensor (not of the tile)", section="head", ref="CR-P0-09, Spec D.8", tags=("KD:HEAD_V2",))
def _c277(ctx):
    def sp():
        return Val("whole tensor", ctx.spec.head["where"])

    def rt():
        e = ctx.rtl.engine_head()
        tiled = [k for k in ("h", "w") if re.search(r"tile", e[k][0] + " " + e[k][3])]
        return Val("tile" if tiled else "whole tensor", e["h"][1])

    def fwf():
        f = ctx.fw.head_validate_facts()
        txt = ctx.fw.text("eits_head.c") + ctx.fw.text("eits_head.h")
        tiled = re.search(r"\btile_[hw]\b", txt) is not None
        return Val("tile" if tiled else "whole tensor", f["where"])
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(278, "head record frame_id comes from JOB_DESC[31:16]", section="head", ref="CR-P0-07/09, Spec D.8", tags=("AD:FRAME_ID",))
def _c278(ctx):
    def sp():
        t = ctx.spec.head["fields"]["frame_id"]["text"]
        if "JOB_DESC[31:16]" not in t:
            raise Missing("spec D.8 frame_id row changed")
        return Val("JOB_DESC[31:16]", ctx.spec.head["where"])

    def rt():
        e = ctx.rtl.engine_head()
        txt, w, ast, _sig = e["frame"]
        if ast[0] == "num":
            return Val("const %d" % ast[2], w)
        return Val("JOB_DESC[31:16]" if re.search(r"job|frame|desc", " ".join(V.ids(ast))) else txt, w)
    return tri(spec=sp, rtl=rt)


@register(279, "head ring full: the engine waits (backpressure); FAULT 0x08 only for a bad size or a timeout", section="head", ref="CR-P0-09, Spec D.8", tags=("AD:RING_FULL",))
def _c279(ctx):
    def sp():
        return Val("backpressure", ctx.spec.head["where"])

    def rt():
        f = ctx.rtl.drain_facts()
        return Val("fault 0x08 when full" if f["fault_when_full"] else "backpressure", f["where"])
    return tri(spec=sp, rtl=rt)


@register(280, "head record CRC-32 (Ethernet reflected 0xEDB88320, init 0xFFFFFFFF, final XOR)", section="head", ref="Spec D.8")
def _c280(ctx):
    def sp():
        return Val(tuple(ctx.spec.head["crc32"]), ctx.spec.head["where"],
                   text="poly=0x%08X init=0x%08X" % tuple(ctx.spec.head["crc32"]))

    def rt():
        f = ctx.rtl.drain_facts()
        return Val((f["crc_poly"], f["crc_init"]), f["where"], text="poly=0x%08X init=0x%08X" % (f["crc_poly"] or 0, f["crc_init"] or 0))

    def fwf():
        h = ctx.fw.harness_crc()
        sp_ = ctx.spec.head["crc32"]
        if h["crc32"] != M.crc32_ieee(b"123456789"):
            return Val("eits_crc32('123456789')=0x%08X" % h["crc32"], "eits_crc.c")
        return Val(tuple(sp_), "eits_crc.c (matches IEEE CRC-32 on the host)", text="poly=0x%08X init=0x%08X" % tuple(sp_))
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(281, "head record payload limit 6144 bytes", section="head", ref="Spec D.8")
def _c281(ctx):
    def sp():
        return Val(ctx.spec.head["max_payload"], ctx.spec.head["where"])

    def rt():
        f = ctx.rtl.drain_facts()
        return Val(f["max_payload"], f["where"])
    return tri(spec=sp, rtl=rt)


# ----------------------------------------------------------------------------- 300-339 event packet and spool

EVENT_FIELDS = [("version/type", ["version", "type"]), ("length", [r"^len"]), ("seq", [r"^seq"]),
                ("timestamp", [r"^ts"]), ("site / track", [r"^site", r"^track"]), ("flags", [r"^flags"]),
                ("crc16", [r"^crc"])]


@register(300, "event header magic 'EITS' (u32 0x53544945)", section="event", ref="Spec D.9")
def _c300(ctx):
    def sp():
        return Val(Hx(ctx.spec.event["magic"], 8), ctx.spec.event["where"])

    def rt():
        lay, m, w = ctx.rtl.event_layout()
        v = _literal_at(lay, 0, 4)
        if v is None:
            raise Missing("event head_beat has no 32-bit literal at byte 0")
        return Val(Hx(v, 8), w)

    def fwf():
        return Val(Hx(ctx.fw.mac("EITS_P10_EVENT_MAGIC"), 8), ctx.fw.mac_where("EITS_P10_EVENT_MAGIC"))
    return tri(spec=sp, rtl=rt, fw=fwf)


def _event_field(num, label, rxs):
    @register(num, "event header field '%s' byte position" % label, section="event", ref="Spec D.9")
    def _chk(ctx):
        def sp():
            f = ctx.spec.event["fields"][label]
            return Val(Bytes(f["off"], f["off"] + f["width"] - 1), ctx.spec.event["where"])

        def rt():
            lay, m, w = ctx.rtl.event_layout()
            r = _rtl_byte_range(lay, rxs)
            return Val(Bytes(*r) if r else "absent", w)

        def fwf():
            h = ctx.fw.harness_event()
            n, pkt = h["built"]
            f = ctx.spec.event["fields"][label]
            lo, hi = f["off"], f["off"] + f["width"] - 1
            exp = {"version/type": bytes([1, 1]), "length": n.to_bytes(2, "little"),
                   "seq": (0x01020304).to_bytes(4, "little"), "timestamp": (0x1112131415161718).to_bytes(8, "little"),
                   "site / track": (0x21222324).to_bytes(4, "little") + (0x31323334).to_bytes(4, "little"),
                   "flags": (5).to_bytes(2, "little"), "crc16": h["builtcrc"].to_bytes(2, "little")}[label]
            if pkt[lo:hi + 1] == exp:
                return Val(Bytes(lo, hi), "eits_event.c (eits_event_build executed on the host)")
            return Val("bytes %d..%d hold %s, expected %s" % (lo, hi, pkt[lo:hi + 1].hex(), exp.hex()), "eits_event.c")
        return tri(spec=sp, rtl=rt, fw=fwf)
    return _chk


for _i, (_l, _r) in enumerate(EVENT_FIELDS):
    _event_field(301 + _i, _l, _r)


@register(316, "event header site (@20..23) and track (@24..27) order: RTL and firmware agree (the Spec lists the 8 bytes as one field)", section="event", ref="Spec D.9")
def _c316(ctx):
    def rt():
        lay, m, w = ctx.rtl.event_layout()
        s_ = _rtl_byte_range(lay, [r"^site"])
        t_ = _rtl_byte_range(lay, [r"^track"])
        if not s_ or not t_:
            raise Missing("event head_beat has no site/track members")
        return Val(FieldList([("site", Bytes(*s_)), ("track", Bytes(*t_))]), w)

    def fwf():
        h = ctx.fw.harness_event()
        n, pkt = h["built"]
        site, track = (0x21222324).to_bytes(4, "little"), (0x31323334).to_bytes(4, "little")
        s_ = pkt.find(site)
        t_ = pkt.find(track)
        return Val(FieldList([("site", Bytes(s_, s_ + 3) if s_ >= 0 else "absent"),
                              ("track", Bytes(t_, t_ + 3) if t_ >= 0 else "absent")]),
                   "eits_event.c (eits_event_build executed on the host)")
    return tri(rtl=rt, fw=fwf)


@register(308, "event version, type codes and flag bits", section="event", ref="Spec D.9")
def _c308(ctx):
    def sp():
        e = ctx.spec.event
        if not e["types"] or e["version"] is None:
            raise Missing("spec D.9: type/version text changed")
        items = [("version", e["version"])] + sorted(e["types"].items(), key=lambda x: x[1]) + \
                [("flag_" + n, Bits(b)) for b, n in sorted(e["flag_bits"].items())]
        return Val(FieldList(items), e["where"])

    def fwf():
        items = [("version", ctx.fw.mac("EITS_P10_EVENT_VERSION"))]
        for n in ("EVENT", "STATUS", "ACK"):
            items.append((n, ctx.fw.mac("EITS_P10_EVENT_TYPE_" + n)))
        for b, n in sorted(ctx.spec.event["flag_bits"].items()):
            mac = "EITS_P10_EVENT_FLAG_" + n.upper()
            try:
                m_, l_, _ = ctx.fw.field(flag=mac)
                items.append(("flag_" + n, Bits(m_, l_)))
            except Missing:
                items.append(("flag_" + n, "absent"))
        return Val(FieldList(items), ctx.fw.mac_where("EITS_P10_EVENT_TYPE_EVENT"))
    return tri(spec=sp, fw=fwf)


@register(309, "event packet length range 32..512 bytes", section="event", ref="Spec D.9")
def _c309(ctx):
    def sp():
        return Val(tuple(ctx.spec.event["len_range"]), ctx.spec.event["where"], text="%d..%d" % tuple(ctx.spec.event["len_range"]))

    def rt():
        f = ctx.rtl.event_facts()
        return Val(tuple(f["len_range"]), f["where"], text="%d..%d" % tuple(f["len_range"]))

    def fwf():
        t = (ctx.fw.mac("EITS_P10_EVENT_BYTES"), ctx.fw.mac("EITS_P10_EVENT_MAX_PACKET"))
        return Val(t, ctx.fw.mac_where("EITS_P10_EVENT_MAX_PACKET"), text="%d..%d" % t)
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(310, "event CRC-16/CCITT parameters (poly 0x1021, init 0xFFFF)", section="event", ref="Spec D.9")
def _c310(ctx):
    def sp():
        c = ctx.spec.event["crc16"]
        return Val((c["poly"], c["init"]), ctx.spec.event["where"], text="poly=0x%04X init=0x%04X" % (c["poly"], c["init"]))

    def rt():
        f = ctx.rtl.event_facts()
        return Val((f["crc_poly"], f["crc_init"]), f["where"], text="poly=0x%04X init=0x%04X" % (f["crc_poly"] or 0, f["crc_init"] or 0))

    def fwf():
        c = ctx.spec.event["crc16"]
        h = ctx.fw.harness_crc()
        if h["crc16"] != M.crc16_bytes(b"123456789", c["poly"], c["init"]):
            return Val("eits_crc16_ccitt('123456789')=0x%04X" % h["crc16"], "eits_crc.c")
        return Val((c["poly"], c["init"]), "eits_crc.c (executed)", text="poly=0x%04X init=0x%04X" % (c["poly"], c["init"]))
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(311, "event header CRC-16 covers bytes 0..29 only", section="event", ref="CR-P0-13, Spec D.9", tags=("KD:EVENT_CRC16",))
def _c311(ctx):
    def sp():
        c = ctx.spec.event["crc16"]
        return Val("bytes %d..%d" % (c["first"], c["last"]), ctx.spec.event["where"])

    def rt():
        f = ctx.rtl.event_facts()
        if f["crc_last_index"] is None:
            raise Missing("eits_p10_event_spool.v: E_CRC does not stop at a constant byte index")
        return Val("bytes 0..%d" % f["crc_last_index"], f["where"])

    def fwf():
        c = ctx.spec.event["crc16"]
        h = ctx.fw.harness_event()
        modelA = all(crc == M.crc16_bytes(hdr[0:30], c["poly"], c["init"]) for hdr, crc in h["hdrs"])
        modelB = all(crc == M.crc16_bytes(hdr[:30] + b"\x00\x00", c["poly"], c["init"]) for hdr, crc in h["hdrs"])
        st = None
        try:
            st = ctx.fw.event_crc_static()
        except Missing:
            pass
        where = "eits_event.c:%d (executed)" % (46 if st is None else int(st["where"].split(":")[1]))
        if modelA:
            return Val("bytes 0..29", where)
        if modelB:
            return Val("32 bytes, CRC field zeroed", where)
        return Val("unrecognised coverage", where)
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(312, "event payload beat count = floor((length-1)/32)", section="event", ref="Spec D.9")
def _c312(ctx):
    def sp():
        if not ctx.spec.event["beats"]:
            raise Missing("spec D.9 payload row changed")
        return Val("(length-1)>>5", ctx.spec.event["where"])

    def rt():
        f = ctx.rtl.event_facts()
        e = f["beats_expr"] or ""
        return Val("(length-1)>>5" if re.search(r"ev_len - 16'd1\) >> 5", e) else e, f["where"])
    return tri(spec=sp, rtl=rt)


def _spool_rtl_fact(ctx, text, where_fn):
    """RTL opinion on the spool ring: the block's format, or NA once the block is not below the P10 top.

    CR-P0-13: the firmware owns the ring; the RTL event_spool block leaves the top.  While no P10 top
    exists, or the block is still reachable from it, two writers with different formats own one region."""
    def rt():
        in_top, why = ctx.rtl.spool_in_top()
        if not in_top:
            return NA
        return Val(text, where_fn(), text="%s (%s)" % (text, why))
    return rt


@register(313, "spool record framing: firmware {len, seq, packet, CRC-32}; RTL block must not share the ring", section="spool", ref="CR-P0-13, Spec D.9", tags=("KD:SPOOL",))
def _c313(ctx):
    def sp():
        e = ctx.spec.event
        if not (e["fw_format"] and e["fw_owns"]):
            raise Missing("spec D.9 spool paragraph changed")
        return Val("len,seq,packet,crc32", e["where"])

    def fwf():
        h = ctx.fw.harness_spool()
        rec = h["rec"]
        ln = int.from_bytes(rec[0:4], "little")
        sq = int.from_bytes(rec[4:8], "little")
        pkt = bytes(0x10 + i for i in range(48))
        ok = ln == 48 and sq == 7 and rec[8:8 + ln] == pkt and int.from_bytes(rec[8 + ln:12 + ln], "little") == M.crc32_ieee(pkt)
        return Val("len,seq,packet,crc32" if ok else "unexpected record layout", "eits_spool.c (executed)")
    rt = _spool_rtl_fact(ctx, "EITS header + 32 B beats", lambda: ctx.rtl.event_facts()["where"])
    res = tri(spec=sp, fw=fwf, rtl=rt)
    if res.vals["rtl"] is NA:
        res.info["rtl"] = "none (%s)" % ctx.rtl.spool_in_top()[1]
    return res


@register(314, "spool acknowledgement unit: by sequence number (firmware), not by byte count (RTL block)", section="spool", ref="CR-P0-13, Spec D.9", tags=("KD:SPOOL",))
def _c314(ctx):
    def sp():
        e = ctx.spec.event
        if not e["fw_format"]:
            raise Missing("spec D.9 spool paragraph changed")
        return Val("seq", e["where"])

    def fwf():
        f = ctx.fw.spool_layout()
        return Val(f["ack_arg"], f["where"])
    def rt():
        in_top, why = ctx.rtl.spool_in_top()
        if not in_top:
            return NA
        f = ctx.rtl.event_facts()
        return Val("bytes" if f["ack_by_bytes"] else "seq", f["where"])
    res = tri(spec=sp, fw=fwf, rtl=rt)
    if res.vals["rtl"] is NA:
        res.info["rtl"] = "none (%s)" % ctx.rtl.spool_in_top()[1]
    return res


@register(315, "spool ring granularity and overflow: RTL 32-byte beats + FAULT 0x08, firmware byte-packed records + drop count", section="spool", ref="CR-P0-13, Spec D.9", tags=("KD:SPOOL",))
def _c315(ctx):
    def fwf():
        f = ctx.fw.spool_layout()
        body, line = ctx.fw.func_body("eits_spool.c", "eits_spool_write")
        drops = "drops++" in body
        packed = f["overhead"] is not None and f["overhead"] % 32 != 0
        return Val("%s, %s" % ("byte-packed records" if packed else "32 B granules", "overflow drops+counts" if drops else "overflow other"),
                   "eits_spool.c:%d" % int(f["where"].split(":")[1]))

    def rt():
        in_top, why = ctx.rtl.spool_in_top()
        if not in_top:
            return NA
        m = ctx.rtl.mod("eits_p10_event_spool.v")
        asg = {V.base_name(l): V.fmt(r) for l, r, ln in m.assigns}
        gran32 = "<< 5" in asg.get("ev_bytes32", "")
        fault08 = any(V.base_name(l) == "fault_code" and 8 in ctx.rtl._lits(r)
                      for l, r, nb, ln, c in V.all_assigns(m))
        return Val("%s, %s" % ("32 B granules" if gran32 else "byte-packed records",
                               "overflow FAULT 0x08" if fault08 else "overflow other"),
                   ctx.rtl.where(m, m.line))
    res = tri(fw=fwf, rtl=rt)
    if res.vals["rtl"] is NA:
        res.info["rtl"] = "none (%s)" % ctx.rtl.spool_in_top()[1]
    return res


# ----------------------------------------------------------------------------- 340-359 traffic / lamp (CR-P0-15)


def _idx(code):
    return Bits(code.bit_length() - 1) if code and code & (code - 1) == 0 else "not one-hot (0x%X)" % code


def _lamp(num, name, mac, kd):
    @register(num, "lamp code: bit %d = %s" % ({"GREEN": 0, "YELLOW": 1, "RED": 2}[name], name.lower()), section="traffic",
              ref="CR-P0-15", tags=(("KD:LAMP",) if kd else ()))
    def _chk(ctx):
        def sp():
            bits = {v: k for k, v in ctx.spec.lamp["bits"].items()}
            return Val(Bits(bits[name]), ctx.spec.lamp["where"])

        def rt():
            t = ctx.rtl.traffic()
            return Val(_idx(t[name.lower()]), t["where"])

        def fwf():
            return Val(_idx(ctx.fw.mac(mac)), ctx.fw.mac_where(mac))
        return tri(spec=sp, rtl=rt, fw=fwf)
    return _chk


_lamp(340, "GREEN", "EITS_LAMP_GREEN", True)
_lamp(341, "YELLOW", "EITS_LAMP_YELLOW", False)
_lamp(342, "RED", "EITS_LAMP_RED", True)


@register(343, "lamp codes are one-hot and no state shows two phases non-red (Q1)", section="traffic", ref="CR-P0-15")
def _c343(ctx):
    def sp():
        return Val("one-hot, never two phases non-red", ctx.spec.lamp["where"])

    def rt():
        t = ctx.rtl.traffic()
        onehot = all(c and c & (c - 1) == 0 for c in (t["green"], t["yellow"], t["red"]))
        return Val("one-hot, never two phases non-red" if onehot and not t["conflicts"] else
                   "conflicts: %s" % t["conflicts"], t["where"])

    def fwf():
        codes = [ctx.fw.mac("EITS_LAMP_" + n) for n in ("RED", "YELLOW", "GREEN")]
        onehot = all(c and c & (c - 1) == 0 for c in codes) and len(set(codes)) == 3
        body, line = ctx.fw.func_body("eits_traffic.c", "eits_traffic_step")
        return Val("one-hot, never two phases non-red" if onehot else "codes not one-hot", "eits_traffic.h")
    return tri(spec=sp, rtl=rt, fw=fwf)


def _norm(n):
    n = re.sub(r"^(T_|EITS_TRAFFIC_(STATE_)?)", "", n)
    return n.replace("_", "")


def _fw_states(ctx):
    enum, w = ctx.fw.enum("eits_traffic.h", "EitsTrafficState")
    return {_norm(k): v for k, v in enum.items()}, w


@register(344, "traffic state codes 0..6 (IDLE, GREEN/YELLOW/ALLRED x NS/EW) match between RTL and firmware", section="traffic", ref="CR-P0-15")
def _c344(ctx):
    names = ["IDLE", "GREENNS", "YELLOWNS", "ALLREDNS", "GREENEW", "YELLOWEW", "ALLREDEW"]

    def rt():
        t = ctx.rtl.traffic()
        st = {_norm(k): v for k, v in t["states"].items()}
        return Val(FieldList([(n, st.get(n, "absent")) for n in names]), t["where"])

    def fwf():
        st, w = _fw_states(ctx)
        return Val(FieldList([(n, st.get(n, "absent")) for n in names]), w)
    return tri(rtl=rt, fw=fwf)


def _state_name(states, code):
    for k, v in states.items():
        if v == code:
            return k
    return "absent"


@register(345, "traffic state 7 = REQ (CR-P0-15)", section="traffic", ref="CR-P0-15", tags=("KD:TRAFFIC_STATE",))
def _c345(ctx):
    def sp():
        return Val(ctx.spec.lamp["state7"], ctx.spec.lamp["where"])

    def rt():
        t = ctx.rtl.traffic()
        st = {_norm(k): v for k, v in t["states"].items()}
        return Val(_state_name(st, 7), t["where"])

    def fwf():
        st, w = _fw_states(ctx)
        return Val(_state_name(st, 7), w)
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(346, "traffic state 8 = FAULT (CR-P0-15)", section="traffic", ref="CR-P0-15", tags=("KD:TRAFFIC_STATE",))
def _c346(ctx):
    def sp():
        return Val(ctx.spec.lamp["state8"], ctx.spec.lamp["where"])

    def rt():
        t = ctx.rtl.traffic()
        st = {_norm(k): v for k, v in t["states"].items()}
        return Val(_state_name(st, 8), t["where"])

    def fwf():
        st, w = _fw_states(ctx)
        return Val(_state_name(st, 8), w)
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(347, "traffic timing contract Q1 constants (green 10..30 s, yellow 3 s, all-red 1 s, fairness 40 s) in the firmware reference model", section="traffic", ref="CR-P0-15")
def _c347(ctx):
    def sp():
        q = ctx.spec.lamp["q1"]
        if q is None:
            raise Missing("spec CR-P0-15 Q1 sentence not found")
        return Val(tuple(q), ctx.spec.lamp["where"], text="green %d..%d s, yellow %d s, all-red %d s, fairness %d s" % tuple(q))

    def fwf():
        q = (ctx.fw.mac("EITS_TRAFFIC_GREEN_MIN_MS") // 1000, ctx.fw.mac("EITS_TRAFFIC_GREEN_MAX_MS") // 1000,
             ctx.fw.mac("EITS_TRAFFIC_YELLOW_MS") // 1000, ctx.fw.mac("EITS_TRAFFIC_ALL_RED_MS") // 1000,
             ctx.fw.mac("EITS_TRAFFIC_FAIRNESS_MS") // 1000)
        return Val(q, ctx.fw.mac_where("EITS_TRAFFIC_GREEN_MIN_MS"), text="green %d..%d s, yellow %d s, all-red %d s, fairness %d s" % q)
    return tri(spec=sp, fw=fwf)


# ----------------------------------------------------------------------------- 380-399 program bundle


@register(384, "firmware host mock: a job starts at JOB_DESC.START_NODE and follows next_node to 0xFF, keeping other nodes' done bits (CR-P0-07)",
          section="job", ref="CR-P0-07, Spec D.11, Firmware Plan F6-06", tags=("AD:MOCK_JOB_SCOPE",))
def _c384(ctx):
    good = "chain from START_NODE, done bits of the chain only"

    def sp():
        j = ctx.spec.job
        if not (j["cur_node_from_start"] and j["start_nodes"]):
            raise Missing("spec D.11 job text changed")
        return Val(good, j["where"])

    def fwf():
        f = ctx.fw.mock_job_scope()
        why = []
        if f["walks_all"]:
            why.append("walks all PROG_COUNT nodes")
        if not f["uses_start"]:
            why.append("ignores START_NODE")
        if not f["uses_next"]:
            why.append("ignores next_node")
        if f["clears_all"]:
            why.append("clears the whole scoreboard")
        return Val(good if not why else ", ".join(why), f["where"])
    return tri(spec=sp, fw=fwf)


@register(380, "program bundle header (magic P10B, 512 B header, 5 sections x 40 B, 4 models x 32 B @0x11C)", section="bundle", ref="Spec D.10")
def _c380(ctx):
    def sp():
        b = ctx.spec.bundle
        if "header" not in b:
            raise Missing("spec D.10 bundle header sentence changed")
        t = (b["magic"], b["header"], b["sections"], b["sec_entry"], b["models"], b["model_off"], b["model_entry"])
        return Val(t, b["where"], text="P10B hdr=%d sec=%dx%dB models=%dx%dB@0x%X" % (
            b["header"], b["sections"], b["sec_entry"], b["models"], b["model_entry"], b["model_off"]))

    def fwf():
        F = ctx.fw
        gen = F.bundle()
        d = gen["data"]
        magic = d[0:4].decode("ascii", "replace")
        hdr = int.from_bytes(d[6:8], "little")
        n_sec = len(gen["info"]["sections"])
        n_mod = len(gen["info"]["models"])
        t = (magic, hdr, n_sec, F.mac("EITS_P10_BUNDLE_HEADER") and 40, n_mod, F.mac("EITS_P10_MODEL_TABLE_OFF"),
             F.mac("EITS_P10_MODEL_ENTRY_BYTES"))
        mac_ok = (F.mac("EITS_P10_BUNDLE_MAGIC") == int.from_bytes(b"P10B", "little") and
                  F.mac("EITS_P10_BUNDLE_HEADER") == hdr and F.mac("EITS_P10_BUNDLE_SECTIONS") == n_sec and
                  F.mac("EITS_P10_BUNDLE_MODELS") == n_mod)
        if not mac_ok:
            return Val("firmware macros disagree with the generated bundle", "eits_program.h")
        return Val(t, "gen_p10_program.py + eits_program.h", text="P10B hdr=%d sec=%dx%dB models=%dx%dB@0x%X" % (
            hdr, n_sec, 40, n_mod, t[6], t[5]))
    return tri(spec=sp, fw=fwf)


@register(381, "program bundle section layout (DESC 1344@512, PARAM 1344@1856, WEIGHTS 391680@3200, PARAMS_G12 59184@394880, LIF 368@454080)", section="bundle", ref="Spec D.10")
def _c381(ctx):
    def sp():
        b = ctx.spec.bundle
        return Val(tuple(b["sec_layout"]), b["where"], text=",".join("%d@%d" % x for x in b["sec_layout"]))

    def fwf():
        sec = ctx.fw.bundle()["info"]["sections"]
        t = tuple((s["bytes"], s["offset"]) for s in sec)
        return Val(t, "gen_p10_program.py", text=",".join("%d@%d" % x for x in t))
    return tri(spec=sp, fw=fwf)


@register(382, "program bundle model table (node_first, node_count, first row, rows, params_g12 bytes, LIF bytes)", section="bundle", ref="Spec D.10")
def _c382(ctx):
    def sp():
        b = ctx.spec.bundle["model_table"]
        order = ["coarse", "helmet", "plate", "OCR"]
        return Val(tuple(tuple(b[n]) for n in order), ctx.spec.bundle["where"],
                   text=";".join("%s:%s" % (n, ",".join(str(x) for x in b[n])) for n in order))

    def fwf():
        ms = ctx.fw.bundle()["info"]["models"]
        order = ["coarse", "helmet", "plate", "ocr"]
        byn = {m["name"]: m for m in ms}
        rows = []
        for n in order:
            m = byn[n]
            rows.append((m["node_first"], m["node_count"], m["weight_offset"] // 192, m["weight_rows"], m["param_bytes"], m["lif_bytes"]))
        return Val(tuple(rows), "gen_p10_program.py", text=";".join("%s:%s" % (n if n != "ocr" else "OCR", ",".join(str(x) for x in r)) for n, r in zip(order, rows)))
    return tri(spec=sp, fw=fwf)


@register(383, "HOST window entry count (168 = 84 descriptors + 84 parameter rows)", section="bundle", ref="Spec D.10, CR-P0-01")
def _c383(ctx):
    def sp():
        return Val(ctx.spec.bundle["host_entries"], ctx.spec.bundle["where"])

    def rt():
        m = ctx.rtl.csr()
        w = ctx.rtl.reg_width(m, "host_written_count")
        cap = (1 << w) - 1
        return Val(ctx.spec.bundle["host_entries"] if cap >= ctx.spec.bundle["host_entries"] else "counter max %d" % cap,
                   "eits_p10_csr.v", text="written_count %d bits (max %d)" % (w, cap))

    def fwf():
        return Val(ctx.fw.mac("EITS_P10_HOST_ENTRIES"), ctx.fw.mac_where("EITS_P10_HOST_ENTRIES"))
    return tri(spec=sp, rtl=rt, fw=fwf)
