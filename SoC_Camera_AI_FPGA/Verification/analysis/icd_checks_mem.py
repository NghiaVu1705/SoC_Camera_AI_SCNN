"""icd_checks_mem.py - ICD-170..259: PRE_* block, DMA descriptor, AHB64 bridge and firmware DDR access,
DDR3 native-UI conventions, and the DDR map (Spec D.4, D.6, D.7)."""
import re
import sys

from icd_common import Bits, Missing, Val, register
from icd_ctx import FieldList, tri

sys.dont_write_bytecode = True

# ----------------------------------------------------------------------------- 170-179 PRE_*

PRE_BASES = {"CTRL": 0x00, "SRC": 0x04, "DST": 0x08, "SHAPE": 0x0C, "CROP_XY": 0x10, "CROP_WH": 0x14,
             "SCALE": 0x18, "HOMO": 0x20, "STATUS": 0x40, "DONE": 0x44}


def _pre_spec_offsets(ctx):
    offs = set()
    for r in ctx.spec.pre:
        t = r["offs"]
        m = re.match(r"^0x([0-9A-Fa-f]+)\.\.0x([0-9A-Fa-f]+)$", t.replace(" ", ""))
        if m:
            offs.update(range(int(m.group(1), 16), int(m.group(2), 16) + 1, 4))
        else:
            for h in re.findall(r"0x([0-9A-Fa-f]+)", t):
                offs.add(int(h, 16))
    return offs


@register(170, "PRE_* register offsets (ENGINE+0x100 block)", section="pre", ref="Spec D.4")
def _c170(ctx):
    def sp():
        o = _pre_spec_offsets(ctx)
        return Val(tuple(sorted(o)), ctx.spec.where("\\label{icd:pre}"), text="%d offsets 0x00..0x44" % len(o))

    def rt():
        m, rd, wr = ctx.rtl.pre()
        o = set(rd[0]) | set(wr[0])
        return Val(tuple(sorted(o)), "eits_p10_preprocess.v", text="%d offsets 0x00..0x44" % len(o))

    def fwf():
        names = ctx.fw.macros.find(r"PRE_(CTRL|SRC|DST|SHAPE|CROP|SCALE|HOMO|STATUS|DONE)")
        if not names:
            return Val("absent (no PRE_* offsets; F6-04)", "eits_p10.h")
        vals = set()
        for n in names:
            try:
                v = ctx.fw.mac(n)
            except Missing:
                continue
            v &= 0xFFF                                   # offset inside the 4 KiB ENGINE window
            vals.add(v - 0x100 if v >= 0x100 else v)
        need = set(PRE_BASES.values())
        o = _pre_spec_offsets(ctx)
        return Val(tuple(sorted(o)) if need <= vals else "incomplete %s" % sorted(vals), "firmware PRE_* macros",
                   text="%d offsets 0x00..0x44" % len(o) if need <= vals else "incomplete")
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(171, "PRE_CTRL bits: START[0] (self-clearing), MODEL[3:1], DST_ARENA[4]", section="pre", ref="Spec D.4")
def _c171(ctx):
    want = {"START", "MODEL", "DST_ARENA"}

    def sp():
        row = [r for r in ctx.spec.pre if r["name"] == "PRE_CTRL"][0]
        f = [(n, Bits(m_, l_)) for n, m_, l_ in row["fields"] if n in want]
        return Val(FieldList(f), row["where"])

    def rt():
        c = ctx.rtl.pre_ctrl_bits()
        used = set(c["used"])
        items = [("START", Bits(c["start_bit"])) if c["start_bit"] is not None else ("START", "absent"),
                 ("MODEL", Bits(3, 1) if (3, 1) in used else "absent"),
                 ("DST_ARENA", Bits(4) if (4, 4) in used else "absent")]
        return Val(FieldList(items), c["where"])
    r = tri(spec=sp, rtl=rt)
    try:
        r.info["IRQ_EN[6]"] = "stored, no interrupt output" if (6, 6) not in set(ctx.rtl.pre_ctrl_bits()["used"]) else "used"
    except Missing:
        pass
    return r


def _pre_layout(num, regname, offset, alias, title):
    @register(num, title, section="pre", ref="Spec D.4")
    def _chk(ctx):
        def sp():
            row = [r for r in ctx.spec.pre if r["name"] == regname][0]
            return Val(FieldList([(n, Bits(m_, l_)) for n, m_, l_ in row["fields"]]), row["where"])

        def rt():
            lay, w = ctx.rtl.pre_status_layouts()[offset]
            items = []
            row = [r for r in ctx.spec.pre if r["name"] == regname][0]
            for n, m_, l_ in row["fields"]:
                h = ctx.rtl.find_field(lay, [alias[n]])
                items.append((n, Bits(h[0], h[1]) if h else "absent"))
            return Val(FieldList(items), w)
        return tri(spec=sp, rtl=rt)
    return _chk


_pre_layout(172, "PRE_STATUS", 0x40, {"BUSY": "^busy_r$", "DONE": "^done_r$", "ERROR": "^error_r$",
                                       "SRC_FAULT": "^src_fault_r$", "DST_FAULT": "^dst_fault_r$",
                                       "CFG_ERROR": "^cfg_error_r$", "MODEL": "^job_model$", "PHASE": "^state$"},
            "PRE_STATUS bit layout")
_pre_layout(173, "PRE_DONE", 0x44, {"DONE": "^done_r$", "ERROR": "^error_r$", "BUSY": "^busy_r$"},
            "PRE_DONE bit layout")


@register(174, "PRE_HOMO reset value = identity homography (h0 = h4 = 1.0 Q16.16)", section="pre", ref="Spec D.4")
def _c174(ctx):
    def sp():
        row = [r for r in ctx.spec.pre if r["name"].startswith("PRE_HOMO")][0]
        if "reset = đồng nhất" not in row["text"]:
            raise Missing("spec D.4 PRE_HOMO: reset sentence changed")
        return Val(FieldList([("h0", 0x10000), ("h4", 0x10000)]), row["where"])

    def rt():
        d = ctx.rtl.pre_homo_reset()
        return Val(FieldList([("h%d" % k, v) for k, v in sorted(d.items())]), "eits_p10_preprocess.v")
    return tri(spec=sp, rtl=rt)


# ----------------------------------------------------------------------------- 190-199 DMA / AHB64 / firmware DDR access


def _dma_names():
    return ["addr", "len", "flags", "next"]


@register(190, "DMA descriptor field positions (addr, len, flags, next_idx)", section="dma", ref="Spec D.6")
def _c190(ctx):
    def sp():
        d = ctx.spec.dma
        return Val(FieldList([("addr", Bits(*d["addr"])), ("len", Bits(*d["len"])), ("flags", Bits(*d["flags"])),
                              ("next", Bits(*d["next"]))]), d["where"])

    def rt():
        f = ctx.rtl.dma()["pos"]
        return Val(FieldList([("addr", Bits(*f["q_addr"])), ("len", Bits(*f["q_len"])), ("flags", Bits(*f["q_flags"])),
                              ("next", Bits(*f["q_next"]))]), ctx.rtl.dma()["where"])

    def fwf():
        pos = ctx.fw.dma_positions()
        h = ctx.fw.harness_dma()
        d = ctx.spec.dma
        want = 0x10200020 | (0x1234 << d["len"][1]) | (0x15 << d["flags"][1]) | (0x5A << d["next"][1])
        if h["word"] != want:
            return Val("eits_dma_desc_pack word 0x%016X, spec model 0x%016X" % (h["word"], want), "eits_dma.c")
        return Val(FieldList([(n, Bits(*pos[n])) for n in _dma_names()]), "eits_dma.h (pack checked on host)")
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(191, "DMA flag bits 0..2 as decoded by the RTL (write, last, irq)", section="dma", ref="Spec D.6")
def _c191(ctx):
    names = {"0 = đọc / 1 = ghi": "write", "last": "last", "irq": "irq"}

    def sp():
        fb = ctx.spec.dma["flag_bits"]
        return Val(FieldList([(names[fb[b]], Bits(b)) for b in (0, 1, 2)]), ctx.spec.dma["where"])

    def rt():
        roles = ctx.rtl.dma()["flag_roles"]
        return Val(FieldList([(roles[b], Bits(b)) if b in roles else ("?", Bits(b)) for b in (0, 1, 2)]),
                   ctx.rtl.dma()["where"])

    def fwf():
        out = []
        for n, mac in (("write", "EITS_DMA_FLAG_WRITE"), ("last", "EITS_DMA_FLAG_LAST"), ("irq", "EITS_DMA_FLAG_IRQ")):
            try:
                m_, l_, _ = ctx.fw.field(flag=mac)
                out.append((n, Bits(m_, l_)))
            except Missing:
                out.append((n, "absent"))
        return Val(FieldList(out), ctx.fw.mac_where("EITS_DMA_FLAG_WRITE"))
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(192, "DMA flag bits 3..5 (weight/source, output, cpu) in spec and firmware (hint bits, not decoded by the RTL)", section="dma", ref="Spec D.6")
def _c192(ctx):
    names = {"weight/source": "weight_source", "output": "output", "cpu": "cpu"}

    def sp():
        fb = ctx.spec.dma["flag_bits"]
        return Val(FieldList([(names[fb[b]], Bits(b)) for b in (3, 4, 5)]), ctx.spec.dma["where"])

    def fwf():
        out = []
        for n, mac in (("weight_source", "EITS_DMA_FLAG_WEIGHT_SOURCE"), ("output", "EITS_DMA_FLAG_OUTPUT"),
                       ("cpu", "EITS_DMA_FLAG_CPU")):
            try:
                m_, l_, _ = ctx.fw.field(flag=mac)
                out.append((n, Bits(m_, l_)))
            except Missing:
                out.append((n, "absent"))
        return Val(FieldList(out), ctx.fw.mac_where("EITS_DMA_FLAG_OUTPUT"))
    return tri(spec=sp, fw=fwf)


@register(193, "DMA descriptor rules: 32-byte aligned address, non-zero beat count, 0xFF ends the chain", section="dma", ref="Spec D.6")
def _c193(ctx):
    def sp():
        d = ctx.spec.dma
        return Val("align=%d len!=0 end=0x%02X" % (d["align"], d["next_end"]), d["where"])

    def rt():
        f = ctx.rtl.dma()
        return Val("align=%d len!=0 end=0x%02X" % (32 if f["align_check"] else 0, 0xFF if f["next_end"] else -1)
                   if f["len_nonzero"] else "len may be 0", f["where"])

    def fwf():
        body, line = ctx.fw.func_body("eits_dma.c", "eits_dma_desc_validate")
        nonzero = bool(re.search(r"beats\s*==\s*0u?", body))
        return Val("align=%d len!=0 end=0x%02X" % (ctx.fw.mac("EITS_DMA_BEAT_BYTES") if "EITS_DMA_BEAT_BYTES" in body else 0,
                                                    ctx.fw.mac("EITS_DMA_NEXT_END")) if nonzero else "len may be 0",
                   "eits_dma.c:%d" % line)
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(194, "DMA descriptor table depth (256 entries)", section="dma", ref="Spec D.6")
def _c194(ctx):
    def sp():
        return Val(ctx.spec.dma["entries"], ctx.spec.dma["where"])

    def rt():
        return Val(ctx.rtl.dma()["entries"], ctx.rtl.dma()["where"])
    return tri(spec=sp, rtl=rt)


@register(195, "AHB64 bridge accepts only aligned 32/64-bit accesses (byte/halfword/misaligned -> ERROR)", section="ahb64", ref="Spec D.6")
def _c195(ctx):
    def sp():
        s = ctx.spec.dma["ahb_sizes"]
        if not s or not ctx.spec.dma["ahb_byte_error"]:
            raise Missing("spec D.6: AHB64 restriction sentence changed")
        return Val("%d/%d-bit natural-aligned" % s, ctx.spec.dma["where"])

    def rt():
        a = ctx.rtl.ahb()
        ok = all(al == (sz // 8).bit_length() - 1 for sz, al in a["accepted"])
        sizes = "/".join(str(sz) for sz, al in a["accepted"])
        return Val("%s-bit natural-aligned" % sizes if ok else "%s-bit, alignment unchecked" % sizes, a["where"])

    def fwf():
        w = ctx.fw.ddr_accessors()
        sizes = set(x for v in w.values() for x in v)
        ok = sizes <= {"uint32_t", "uint64_t"} and sizes
        return Val("32/64-bit natural-aligned" if ok else "sub-word DDR accessor", "eits_p10_mem.h")
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(196, "AHB64 bridge timeout (cycles before AHB ERROR)", section="ahb64", ref="Spec D.6")
def _c196(ctx):
    def sp():
        return Val(ctx.spec.dma["ahb_timeout"], ctx.spec.dma["where"])

    def rt():
        a = ctx.rtl.ahb()
        return Val(a["timeout"], a["where"])
    return tri(spec=sp, rtl=rt)


@register(197, "firmware DDR access is 32/64-bit only: no byte primitives (memset/memcpy) on DDR-resident objects", section="ddr-access", ref="Spec D.6, F7-02", tags=("KD:DDR_ACCESS",))
def _c197(ctx):
    def sp():
        if not ctx.spec.dma["fw_ddr_word_only"]:
            raise Missing("spec D.6: firmware DDR rule sentence changed")
        return Val("word-only", ctx.spec.dma["where"])

    def rt():
        a = ctx.rtl.ahb()
        return Val("word-only" if all(sz in (32, 64) for sz, al in a["accepted"]) else "sub-word accepted", a["where"])

    def fwf():
        d = ctx.fw.ddr_access()
        if d["dispatch_error"] is not None:
            raise d["dispatch_error"]
        v = [x for x in d["violations"] if "(uint" not in x]
        return Val("word-only" if not v else "%d byte-primitive uses (%s)" % (len(v), "; ".join(v[:3])),
                   d["where"])
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(198, "firmware stores to the DDR workspace use 32-bit fields (no uint8_t/uint16_t member stores)", section="ddr-access", ref="Spec D.6, F7-02", tags=("KD:DDR_ACCESS",))
def _c198(ctx):
    def sp():
        return Val("word-only", ctx.spec.dma["where"])

    def rt():
        a = ctx.rtl.ahb()
        return Val("word-only" if all(sz in (32, 64) for sz, al in a["accepted"]) else "sub-word accepted", a["where"])

    def fwf():
        d = ctx.fw.ddr_access()
        v = [x for x in d["violations"] if "(uint" in x]
        return Val("word-only" if not v else "%d sub-word stores (%s)" % (len(v), "; ".join(v[:3])), d["where"])
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(242, "firmware memory primitives: DDR window = byte addresses below 1 GiB (0x4000_0000), word-only access inside",
          section="ddr-access", ref="Spec D.6, D.7, F7-02", tags=("KD:DDR_ACCESS",))
def _c242(ctx):
    def end():
        e = ctx.spec.ddr["below_end"]
        if e is None:
            raise Missing("spec D.7: '1 GiB (0x4000_0000)' sentence changed")
        return e

    def sp():
        return Val(("word-only", 0, end()), ctx.spec.ddr["where"], text="word-only below 0x%08X" % end())

    def fwf():
        w = ctx.fw.ddr_window()
        if w["kind"] == "bytewise":
            return Val("byte loops, no DDR window", w["where"], text="byte loops for every operand (no DDR window test)")
        if w["kind"] == "wordwise":
            return Val(("word-only", 0, end()), w["where"], text="primitives word-wise for every operand")
        if w["end"] < w["map_end"]:
            return Val(("window below the DDR map", w["base"], w["end"]), w["where"],
                       text="window [0x%08X,0x%08X) ends below the DDR map end 0x%08X" % (w["base"], w["end"], w["map_end"]))
        return Val(("word-only", w["base"], w["end"]), w["where"], text="word-only below 0x%08X" % w["end"] if w["base"] == 0 else
                   "word-only on [0x%08X,0x%08X)" % (w["base"], w["end"]))
    return tri(spec=sp, fw=fwf)


def _native_rtl(ctx):
    """Native-UI facts of the arbiter: static when the source shape allows it, else the simulation probe.

    -> (cmd_write, cmd_read, addr_shift, where)"""
    from icd_common import Undecidable
    try:
        n = ctx.rtl.native_ui()
        return n["cmd_write"], n["cmd_read"], n["addr_shift"], n["where"]
    except Undecidable:
        import icd_checks_sim as S
        r = S._arb_probe(ctx)
        byte = 0x10200040
        shift = None
        for k in range(0, 8):
            if (byte >> k) == r["w_addr"] and (0x10200080 >> k) == r["r_addr"]:
                shift = k
        return r["w_cmd"], r["r_cmd"], ("not a plain shift (0x%X)" % r["w_addr"] if shift is None else shift), \
            "iverilog probe (eits_p10_ddr_arb)"


@register(199, "DDR3 native UI: cmd = 3'b000 write, 3'b001 read", section="native-ui", ref="CR-P0-12, Spec D.6", tags=("AD:NATIVE_UI",))
def _c199(ctx):
    def sp():
        n = ctx.spec.native
        if n["cmd_write"] is None:
            raise Missing("spec D.6: native UI cmd sentence not found")
        return Val("write=%s read=%s" % (format(n["cmd_write"], "03b"), format(n["cmd_read"], "03b")), n["where"])

    def rt():
        w, r, sh, where = _native_rtl(ctx)
        return Val("write=%s read=%s" % (format(w, "03b"), format(r, "03b")), where)
    return tri(spec=sp, rtl=rt)


@register(200, "DDR3 native UI: addr = byte address >> 2 (one 256-bit beat = 8 addresses)", section="native-ui", ref="CR-P0-12, Spec D.6", tags=("AD:NATIVE_UI",))
def _c200(ctx):
    def sp():
        n = ctx.spec.native
        if n["addr_shift"] is None:
            raise Missing("spec D.6: native UI address sentence not found")
        return Val("addr = byte >> %d" % n["addr_shift"], n["where"])

    def rt():
        w, r, sh, where = _native_rtl(ctx)
        return Val("addr = byte >> %s" % sh, where)
    return tri(spec=sp, rtl=rt)


# ----------------------------------------------------------------------------- 230-259 DDR map

MIB = 1 << 20
REGIONS = [
    # spec name, fw base macro, fw size (macro or None), rtl size source (file, module, param) or None
    ("VFB", "EITS_P10_DDR_VFB_BASE", None, None),
    ("Tensor heap", "EITS_P10_DDR_TENSOR_A_BASE", "heap", None),
    ("Weight stage", "EITS_P10_DDR_WEIGHT_BASE", "EITS_P10_DDR_WEIGHT_BYTES", None),
    ("Output ring", "EITS_P10_DDR_OUTPUT_BASE", "EITS_P10_DDR_OUTPUT_BYTES",
     ("eits_p10_output_drain.v", "eits_p10_output_drain", "RING_SIZE")),
    ("LIF shadow", "EITS_P10_DDR_LIF_BASE", "EITS_P10_DDR_LIF_BYTES", None),
    ("CPU workspace", "EITS_P10_DDR_CPU_WS_BASE", "EITS_P10_DDR_CPU_WS_BYTES", None),
    ("Camera raw ring", "EITS_P10_DDR_CAMERA_BASE", "EITS_P10_DDR_CAMERA_BYTES",
     ("eits_p10_cam_ring_writer.v", "eits_p10_cam_ring_writer", "RING_SIZE")),
    ("Event spool", "EITS_P10_DDR_EVENT_BASE", "EITS_P10_DDR_EVENT_BYTES",
     ("eits_p10_event_spool.v", "eits_p10_event_spool", "RING_SIZE")),
]


def _region_text(base, size):
    return "base=0x%08X size=%s" % (base, "-" if size is None else
                                    ("%dMiB" % (size // MIB) if size % MIB == 0 else
                                     "%dKiB" % (size // 1024) if size % 1024 == 0 else "%dB" % size))


def _make_region_check(num, spec_name, base_mac, size_src, rtl_src):
    @register(num, "DDR map region: %s" % spec_name, section="ddr-map", ref="Spec D.7")
    def _chk(ctx):
        def sp():
            r = ctx.spec.ddr["regions"][spec_name]
            return Val((r["addr"], r["size"]), r["where"], text=_region_text(r["addr"], r["size"]))

        def fwf():
            base = ctx.fw.mac(base_mac)
            size = None
            if size_src == "heap":
                a, b = ctx.fw.mac("EITS_P10_DDR_TENSOR_A_BASE"), ctx.fw.mac("EITS_P10_DDR_TENSOR_B_BASE")
                ba = ctx.fw.mac("EITS_P10_DDR_TENSOR_BYTES")
                size = 2 * ba if b == a + ba else None
            elif size_src:
                size = ctx.fw.mac(size_src)
            spec_size = ctx.spec.ddr["regions"][spec_name]["size"]
            if spec_size is None:
                size = None
            return Val((base, size), ctx.fw.mac_where(base_mac), text=_region_text(base, size))
        fn = None
        if rtl_src:
            def rt():
                v, w = ctx.rtl.param_default(*rtl_src)
                r = ctx.spec.ddr["regions"][spec_name]
                return Val((r["addr"], v), w, text="size=%s (parameter %s)" % (
                    "%dMiB" % (v // MIB) if v % MIB == 0 else v, rtl_src[2]))
            fn = rt
        # the RTL has no base address constant (the top supplies it): compare base only with spec/fw
        res = tri(spec=sp, rtl=fn, fw=fwf)
        return res
    return _chk


for _i, (_n, _b, _s, _r) in enumerate(REGIONS):
    _make_region_check(230 + _i, _n, _b, _s, _r)


@register(238, "DDR map region: Record bundle (CR-P0-05) in firmware and record loader", section="ddr-map", ref="Spec D.7, CR-P0-05", tags=("AD:RECORD_BASE",))
def _c238(ctx):
    def sp():
        r = ctx.spec.ddr["regions"]["Record bundle"]
        return Val((r["addr"], r["size"]), r["where"], text=_region_text(r["addr"], r["size"]))

    def rt():
        m = ctx.rtl.mod("eits_p10_record_loader.v")
        v = m.params.get("TOTAL_BYTES")
        r = ctx.spec.ddr["regions"]["Record bundle"]
        return Val((r["addr"], v), "eits_p10_record_loader.v", text="size=%s (TOTAL_BYTES; base is a port)" % v)

    def fwf():
        names = ctx.fw.macros.find(r"RECORD_BASE")
        if not names:
            return Val("absent (no RECORD_BASE macro; F6-03)", "eits_p10.h")
        r = ctx.spec.ddr["regions"]["Record bundle"]
        v = ctx.fw.mac(names[0])
        return Val((v, r["size"]), ctx.fw.mac_where(names[0]), text=_region_text(v, r["size"]))
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(239, "weight stage sub-offsets (params_g12 +0x5FA00, LIF cfg +0x6E140)", section="ddr-map", ref="Spec D.7")
def _c239(ctx):
    def sp():
        s = ctx.spec.ddr["weight_sub"]
        return Val((s["params_g12"], s["lif"]), ctx.spec.ddr["where"],
                   text="params_g12=+0x%X lif=+0x%X" % (s["params_g12"], s["lif"]))

    def fwf():
        base = ctx.fw.mac("EITS_P10_DDR_WEIGHT_BASE")
        p = ctx.fw.mac("EITS_P10_STAGE_PARAMS_ADDR") - base
        l = ctx.fw.mac("EITS_P10_STAGE_LIF_ADDR") - base
        return Val((p, l), ctx.fw.mac_where("EITS_P10_STAGE_PARAMS_ADDR"), text="params_g12=+0x%X lif=+0x%X" % (p, l))
    return tri(spec=sp, fw=fwf)


@register(240, "every DDR region lies below 1 GiB (0x4000_0000)", section="ddr-map", ref="Spec D.7")
def _c240(ctx):
    def sp():
        if not ctx.spec.ddr["below_1gib"]:
            raise Missing("spec D.7: '< 1 GiB' sentence changed")
        top = max(r["addr"] + (r["size"] or 0) for r in ctx.spec.ddr["regions"].values())
        return Val(top <= 0x40000000, ctx.spec.ddr["where"], text="max end 0x%08X" % top if top <= 0x40000000 else "exceeds")

    def fwf():
        top = 0
        for n in ctx.fw.macros.find(r"^EITS_P10_DDR_.*_BASE$"):
            b = ctx.fw.mac(n)
            sz = n.replace("_BASE", "_BYTES")
            top = max(top, b + (ctx.fw.mac(sz) if ctx.fw.macros.has(sz) else 0))
        return Val(top <= 0x40000000, "eits_p10.h", text="max end 0x%08X" % top if top <= 0x40000000 else "exceeds")
    return tri(spec=sp, fw=fwf, eq=lambda a, b: bool(a) == bool(b))


@register(241, "camera raw ring: 1280x720 RGB565 frame bytes and 4 frames fit the 8 MiB ring", section="ddr-map", ref="Spec D.7")
def _c241(ctx):
    def sp():
        fb = ctx.spec.ddr["frame_bytes"]
        size = ctx.spec.ddr["regions"]["Camera raw ring"]["size"]
        return Val((fb, 4 * fb <= size), ctx.spec.ddr["where"], text="frame=%d B, 4 frames fit=%s" % (fb, 4 * fb <= size))

    def rt():
        m = ctx.rtl.mod("eits_p10_cam_ring_writer.v")
        w, h, ring = m.params.get("W_ACTIVE"), m.params.get("H_ACTIVE"), m.params.get("RING_SIZE")
        if None in (w, h, ring):
            raise Missing("cam_ring_writer W_ACTIVE/H_ACTIVE/RING_SIZE not constant")
        fb = w * h * 2
        return Val((fb, 4 * fb <= ring), "eits_p10_cam_ring_writer.v", text="frame=%d B, 4 frames fit=%s" % (fb, 4 * fb <= ring))
    return tri(spec=sp, rtl=rt)
