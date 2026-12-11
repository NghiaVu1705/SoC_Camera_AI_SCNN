"""icd_checks_csr.py - ICD-001..099: sources and the ENGINE CSR map (Spec D.3, D.5 IRQ gating).

Each check compares Spec Appendix D (authoritative), the RTL source and the firmware.  See
icd_rtl.py / icd_fw.py for how the RTL and firmware values are obtained and their limits.
"""
import re
import sys

import icd_vlog as V
from icd_common import Bits, Hx, Missing, Val, register
from icd_ctx import FieldList, tri

sys.dont_write_bytecode = True

# ----------------------------------------------------------------------------- shared tables

CSR_NAMES = ["ID", "CTRL", "STATUS", "IRQ_STATUS", "JOB_DESC", "JOB_SUBMIT", "JOB_DONE_ID",
             "FAULT_INFO", "CYCLES", "VERSION", "CAPS", "CLK_INFO", "CYCLE_CNT", "ST_CFG",
             "ST_STATUS", "PROG_BASE", "PROG_COUNT", "CUR_NODE", "SCOREBOARD0", "SCOREBOARD1",
             "SCOREBOARD2", "OWNER_STATUS", "WATCHDOG", "DMA_STATUS", "IRQ_MASK", "PARAM_BASE",
             "PARAM_COUNT", "HOST_IDX", "HOST_DATA", "HOST_STAT", "HOST_CTRL", "WROW_BASE",
             "WPARAM_BASE"]


def _has(rx):
    r = re.compile(rx)
    return lambda ast: any(r.search(n) for n in V.ids(ast))


def _slice_of(name, hi, lo):
    def pred(ast):
        if ast[0] != "sel" or ast[1] != ("id", name):
            return False
        try:
            return V.ceval(ast[2], {}) == hi and V.ceval(ast[3], {}) == lo
        except Missing:
            return False
    return pred


# which signal reads back each register (RTL read mux)
RD_ALIAS = {
    "ID": _has(r"^ID_VALUE$"), "CTRL": _has(r"^ctrl_irq_en$"), "STATUS": _has(r"^busy_now$"),
    "IRQ_STATUS": _has(r"^irq_status_r$"), "JOB_DESC": _has(r"^job_desc_r$"),
    "JOB_DONE_ID": _has(r"^job_done_id$"), "FAULT_INFO": _has(r"^fault_info_r$"),
    "CYCLES": _has(r"^job_done_cycles$"), "VERSION": _has(r"^VERSION_VALUE$"),
    "CAPS": _has(r"^CAPS_VALUE$"), "CLK_INFO": _has(r"^CLK_MHZ$"), "CYCLE_CNT": _has(r"^cycle_cnt$"),
    "ST_CFG": _has(r"^st_cfg_r$"), "PROG_BASE": _has(r"^prog_base_r$"),
    "PROG_COUNT": _has(r"^prog_count_r$"), "CUR_NODE": _has(r"^cur_node_r$"),
    "SCOREBOARD0": _slice_of("score_done_r", 31, 0), "SCOREBOARD1": _slice_of("score_done_r", 63, 32),
    "SCOREBOARD2": _has(r"^(busy_any|busy_count|fault_any)$"),
    "OWNER_STATUS": _has(r"^owner_status$"), "WATCHDOG": _has(r"^watchdog_r$"),
    "DMA_STATUS": _has(r"^dma_status$"), "IRQ_MASK": _has(r"^irq_mask_r$"),
    "PARAM_BASE": _has(r"^param_base_r$"), "PARAM_COUNT": _has(r"^param_count_r$"),
    "HOST_IDX": _has(r"^host_auto_inc$"), "HOST_DATA": _has(r"^host_w0$"),
    "HOST_STAT": _has(r"^host_written_count$"), "HOST_CTRL": _has(r"^host_irq_en_r$"),
    "WROW_BASE": _has(r"wrow"), "WPARAM_BASE": _has(r"wparam"),
}
# registers that are write-only / constant-zero in the RTL: found through the write table or a const read
WR_ALIAS = {"JOB_SUBMIT": r"^job_submit_q$"}
CONST_ZERO = ("ST_STATUS",)

FW_FIELDS = {
    "CTRL": {"ENABLE": ("EITS_ENG_CTRL_ENABLE", None), "SOFT_RESET": ("EITS_ENG_CTRL_SOFT_RESET", None),
             "IRQ_EN": ("EITS_ENG_CTRL_IRQ_EN", None)},
    "STATUS": {n: ("EITS_ENG_STATUS_" + n, None) for n in
               ("BUSY", "QUIESCENT", "PSUM_OWNED", "WEIGHT_OWNED", "TEMPORAL_CLOSED", "GUARD_FAILED",
                "ENABLED", "DONE")},
    "IRQ_STATUS": {"JOB_DONE": ("EITS_P10_IRQ_STATUS_ENGINE_DONE", None),
                   "FAULT": ("EITS_P10_IRQ_STATUS_ENGINE_FAULT", None),
                   "DMA_DONE": ("EITS_P10_IRQ_STATUS_DMA_DONE", None),
                   "DMA_ERROR": ("EITS_P10_IRQ_STATUS_DMA_ERROR", None),
                   "CAM_FRAME": ("EITS_P10_IRQ_STATUS_CAM_FRAME", None),
                   "VID_SHELL": ("EITS_P10_IRQ_STATUS_VID_SHELL", None),
                   "WATCHDOG": ("EITS_P10_IRQ_STATUS_WATCHDOG", None),
                   "SPOOL": ("EITS_P10_IRQ_STATUS_SPOOL", None)},
    "IRQ_MASK": {"JOB_DONE": ("EITS_P10_IRQ_ENGINE_DONE", None), "FAULT": ("EITS_P10_IRQ_ENGINE_FAULT", None),
                 "DMA_DONE": ("EITS_P10_IRQ_DMA_DONE", None), "DMA_ERROR": ("EITS_P10_IRQ_DMA_ERROR", None),
                 "CAM_FRAME": ("EITS_P10_IRQ_CAM_FRAME", None), "VID_SHELL": ("EITS_P10_IRQ_VID_SHELL", None),
                 "WATCHDOG": ("EITS_P10_IRQ_WATCHDOG", None), "SPOOL": ("EITS_P10_IRQ_SPOOL", None)},
    "FAULT_INFO": {"cause": (None, "EITS_ENG_FAULT_INFO_CAUSE_MASK"), "source": (None, "EITS_ENG_FAULT_INFO_SOURCE_MASK"),
                   "slot": (None, "EITS_ENG_FAULT_INFO_SLOT_MASK"), "type": (None, "EITS_ENG_FAULT_INFO_KIND_MASK")},
    "OWNER_STATUS": {"engine": ("EITS_P10_OWNER_ENGINE", None), "dma": ("EITS_P10_OWNER_DMA", None),
                     "cpu": ("EITS_P10_OWNER_CPU", None), "quiescent": ("EITS_P10_OWNER_QUIESCENT", None),
                     "PARAM_VALID": ("EITS_P10_OWNER_PARAM_VALID", None),
                     "weight_valid": ("EITS_P10_OWNER_WEIGHT_VALID", None),
                     "output_pending": ("EITS_P10_OWNER_OUTPUT_PENDING", None),
                     "busy_any": ("EITS_P10_OWNER_BUSY_ANY", None), "fault_any": ("EITS_P10_OWNER_FAULT_ANY", None),
                     "epoch": (None, "EITS_P10_OWNER_EPOCH_MASK"), "owner_tag": (None, "EITS_P10_OWNER_TAG_MASK")},
    "SCOREBOARD2": {"done": (None, "EITS_P10_SCOREBOARD2_DONE_MASK"),
                    "busy_count": (None, "EITS_P10_SCOREBOARD2_BUSY_MASK"),
                    "busy_any": ("EITS_P10_SCOREBOARD2_BUSY_ANY", None),
                    "fault_any": ("EITS_P10_SCOREBOARD2_FAULT_ANY", None)},
    "HOST_IDX": {"index": (None, "EITS_P10_HOST_IDX_INDEX_MASK"), "is_param": ("EITS_P10_HOST_IDX_IS_PARAM", None),
                 "auto_inc": ("EITS_P10_HOST_IDX_AUTO_INC", None), "reset_index": ("EITS_P10_HOST_IDX_RESET_INDEX", None)},
    "HOST_STAT": {"index": (None, "EITS_P10_HOST_STAT_INDEX_MASK"), "is_param": ("EITS_P10_HOST_STAT_IS_PARAM", None),
                  "busy": ("EITS_P10_HOST_STAT_BUSY", None), "error": ("EITS_P10_HOST_STAT_ERROR", None),
                  "written_count": (None, "EITS_P10_HOST_STAT_WRITTEN_MASK")},
    "HOST_CTRL": {"flush": ("EITS_P10_HOST_CTRL_FLUSH", None), "irq_en": ("EITS_P10_HOST_CTRL_IRQ_EN", None),
                  "soft_reset": ("EITS_P10_HOST_CTRL_SOFT_RESET", None)},
    "CAPS": {"SELFTEST": ("EITS_ENG_CAPS_SELFTEST_SLICE", None), "DMA_SEQ": ("EITS_ENG_CAPS_DMA_SEQ", None),
             "FULL_GRAPH": ("EITS_ENG_CAPS_FULL_GRAPH", None), "N_PE": (None, "EITS_ENG_CAPS_N_PE_MASK"),
             "K_MAX": (None, "EITS_ENG_CAPS_K_MAX_MASK"), "PIX_MAX": (None, "EITS_ENG_CAPS_PIX_MAX_MASK")},
}

# RTL read-back drivers per field: (all regexes that must be among the item's ids, excluded regexes)
RTL_FIELDS = {
    "STATUS": {"BUSY": (["^busy"], []), "QUIESCENT": (["quiescent"], []), "PSUM_OWNED": (["^owner_active$"], []),
               "WEIGHT_OWNED": (["^weight_valid$"], []), "GUARD_FAILED": (["^S_FAULT$"], []),
               "ENABLED": (["^ctrl_enable$"], []), "DONE": (["^S_DONE$"], []), "TEMPORAL_CLOSED": "const0"},
    "OWNER_STATUS": {"engine": (["^owner_active$"], ["^dma_owner$"]), "dma": (["^dma_owner$"], ["^owner_active$"]),
                     "cpu": (["^owner_active$", "^dma_owner$"], []), "quiescent": (["quiescent"], []),
                     "PARAM_VALID": (["param_all_valid|param_valid"], []), "weight_valid": (["^weight_valid$"], []),
                     "output_pending": (["^output_pending$"], []), "busy_any": (["^busy_any$"], []),
                     "fault_any": (["^fault_any$"], []), "epoch": (["epoch"], []), "owner_tag": (["job_id"], [])},
    "SCOREBOARD2": {"done": (["^score_done"], []), "busy_count": (["busy_count"], []),
                    "busy_any": (["^busy_any$"], []), "fault_any": (["^fault_any$"], [])},
    "HOST_IDX": {"index": (["^host_idx_r$"], []), "is_param": (["^host_is_param_r$"], []),
                 "auto_inc": (["^host_auto_inc$"], []), "reset_index": "write9"},
    "HOST_STAT": {"index": (["^host_idx_r$"], []), "is_param": (["^host_is_param_r$"], []),
                  "busy": (["^host_phase$"], []), "error": (["^host_error_r$"], []),
                  "written_count": (["^host_written_count$"], [])},
}


# ----------------------------------------------------------------------------- helpers


def spec_fields(ctx, reg):
    return [(n, Bits(m, l)) for n, m, l in ctx.spec.reg("%s" % reg)["fields"]]


def rtl_layout(ctx, reg):
    """(layout, where) of a register's read-back concatenation (resolving a wire to its assign)."""
    off = ctx.spec.reg(reg)["offset"]
    return ctx.rtl.csr_read_layout(off)


def rtl_field_positions(ctx, reg):
    """[(spec field, Bits|'absent')] using the alias table RTL_FIELDS[reg] on the RTL read-back."""
    R = ctx.rtl
    lay, where = rtl_layout(ctx, reg)
    out = []
    for fname, b in spec_fields(ctx, reg):
        al = RTL_FIELDS[reg][fname]
        if al == "const0":
            ok = all(R.const_zero_at(lay, i) for i in range(b.lsb, b.msb + 1))
            out.append((fname, Bits(b.msb, b.lsb) if ok else "absent"))
            continue
        if al == "write9":
            wb = [x for x in R.csr_write_bits(ctx.spec.reg(reg)["offset"]) if x[3] == "cond"]
            out.append((fname, Bits(wb[0][0], wb[0][1]) if wb else "absent"))
            continue
        hit = R.find_field(lay, al[0], al[1])
        out.append((fname, Bits(hit[0], hit[1]) if hit else "absent"))
    return out, where


def fw_field_positions(ctx, reg, names):
    out = []
    for fname in names:
        flag, mask = FW_FIELDS[reg][fname]
        try:
            m, l, _ = ctx.fw.field(flag=flag, mask=mask)
            out.append((fname, Bits(m, l)))
        except Missing:
            out.append((fname, "absent"))
    return out


def fw_macro_where(ctx, reg, fname):
    flag, mask = FW_FIELDS[reg][fname]
    nm = flag or mask
    return ctx.fw.mac_where(nm) if nm and ctx.fw.macros.has(nm) else ""


def rtl_offset(ctx, name):
    """Offset at which the RTL exposes register `name`, or 'absent'."""
    R = ctx.rtl
    m = R.csr()
    rd, wr = R.csr_tables()
    spec_off = ctx.spec.reg(name)["offset"]
    if name in CONST_ZERO:
        e = rd.get(spec_off)
        return Hx(spec_off, 3) if e is not None and e[0] == "asg" and e[2][0] == "num" and e[2][2] == 0 else "absent"
    if name in WR_ALIAS:
        rx = re.compile(WR_ALIAS[name])
        hits = []
        for off, stmt in sorted(wr.items()):
            names = set()
            for node, _ in V.walk_stmts(stmt):
                if node[0] == "asg":
                    n = V.base_name(node[1])
                    if n:
                        names.add(n)
            if any(rx.search(n) for n in names):
                hits.append(off)
    else:
        pred = RD_ALIAS[name]
        hits = [off for off, s in sorted(rd.items()) if s[0] == "asg" and pred(s[2])]
    if not hits:
        return "absent"
    return Hx(spec_off if spec_off in hits else hits[0], 3)


def fw_offset(ctx, name):
    for cand in ("EITS_P10_ENG_" + name, "EITS_ENG_" + name):
        if ctx.fw.macros.has(cand):
            return Hx(ctx.fw.mac(cand), 3), ctx.fw.mac_where(cand)
    for cand in ctx.fw.macros.find(r"(?:^|_)%s$" % name):         # e.g. EITS_P10_WROW_BASE
        try:
            v = ctx.fw.mac(cand)
        except Missing:
            continue
        if v < 0x1000:
            return Hx(v, 3), ctx.fw.mac_where(cand)
    return "absent", ""


# ----------------------------------------------------------------------------- 001-005 sources


@register(1, "spec Appendix D parsed", section="sources")
def _c001(ctx):
    def f():
        s = ctx.spec
        return Val("desc=%d csr=%d pre=%d faults=%d head=%d event=%d ddr=%d" % (
            len(s.desc["fields"]), len(s.csr), len(s.pre), len(s.faults["causes"]),
            len(s.head["fields"]), len(s.event["fields"]), len(s.ddr["regions"])), s.name)
    return tri(spec=f)


@register(2, "RTL sources parsed (csr, drain, spool, traffic, dma, ahb64, ddr_arb, preprocess, crc8)", section="sources")
def _c002(ctx):
    def f():
        R = ctx.rtl
        names = ["eits_p10_csr.v", "eits_p10_output_drain.v", "eits_p10_event_spool.v", "eits_p10_traffic.v",
                 "eits_p10_dma.v", "eits_p10_ahb64_bridge.v", "eits_p10_ddr_arb.v", "eits_p10_preprocess.v",
                 "eits_p10_crc8_120.v"]
        for n in names:
            R.mod(n)
        return Val("%d modules" % len(names), R.dir)
    return tri(rtl=f)


@register(3, "firmware sources parsed (eits_p10.h, eits_regs.h, head/event/spool/traffic/dma/mem)", section="sources")
def _c003(ctx):
    def f():
        F = ctx.fw
        for n in ("eits_p10.h", "eits_regs.h", "eits_head.c", "eits_event.c", "eits_spool.c", "eits_traffic.h",
                  "eits_dma.h", "eits_p10_mem.h", "mem.c"):
            F.path(n)
        return Val("%d macros" % len(F.macros.m), F.src)
    return tri(fw=f)


@register(4, "firmware host harnesses built from the real sources (crc, event, spool, dma)", section="sources")
def _c004(ctx):
    def f():
        F = ctx.fw
        F.harness_crc()
        F.harness_event()
        F.harness_spool()
        F.harness_dma()
        return Val("4/4 built and run", "scratch dir")
    return tri(fw=f)


@register(5, "program bundle generated by tools/gen_p10_program.py (84 descriptors, 84 parameter rows)", section="sources")
def _c005(ctx):
    def f():
        b = ctx.fw.bundle()
        return Val("%d desc, %d param" % (len(b["desc"]), len(b["param"])), "gen_p10_program.py")
    return tri(fw=f)


# ----------------------------------------------------------------------------- 010-042 offsets


def _make_offset_check(num, name):
    @register(num, "CSR %s offset" % name, section="csr-offset", ref="Spec D.3")
    def _chk(ctx):
        def sp():
            r = ctx.spec.reg(name)
            return Val(Hx(r["offset"], 3), r["where"])

        def rt():
            v = rtl_offset(ctx, name)
            return Val(v, ctx.rtl.where(ctx.rtl.csr(), ctx.rtl.csr().line))

        def fw():
            v, w = fw_offset(ctx, name)
            return Val(v, w)
        return tri(spec=sp, rtl=rt, fw=fw)
    return _chk


for _i, _n in enumerate(CSR_NAMES):
    _make_offset_check(10 + _i, _n)


@register(43, "CSR register list: every Spec D.3 register is covered by an offset check", section="csr-offset")
def _c043(ctx):
    def sp():
        names = [r["name"] for r in ctx.spec.csr]
        extra = [n for n in names if n not in CSR_NAMES]
        missing = [n for n in CSR_NAMES if n not in names]
        return Val("%d registers" % len(names) if not extra and not missing else
                   "uncovered=%s missing=%s" % (extra, missing), ctx.spec.name)
    r = tri(spec=sp)
    s = r.vals["spec"]
    if isinstance(s, Val) and "uncovered" in str(s.value):
        r.force_fail = "checker table out of date"
        r.evaluate()
    return r


@register(44, "CSR access types (RO/RW/WO/W1C) match the RTL write/read tables", section="csr-access", ref="Spec D.3")
def _c044(ctx):
    def sp():
        return Val("33 registers", ctx.spec.name)

    def rt():
        R = ctx.rtl
        rd, wr = R.csr_tables()
        bad = []
        for r in ctx.spec.csr:
            off, acc, name = r["offset"], r["access"], r["name"]
            in_wr, in_rd = off in wr, off in rd
            if acc == "RO":
                ok = in_rd and not in_wr
            elif acc == "RW":
                ok = in_rd and in_wr
            elif acc == "WO":
                ok = in_wr
            elif acc == "W1C":
                ok = in_wr and R.irq_clear_w1c()
            else:
                ok = False
            if not ok:
                bad.append("%s(%s:rd=%d,wr=%d)" % (name, acc, in_rd, in_wr))
        return Val("33 registers" if not bad else "mismatch " + ",".join(bad), "eits_p10_csr.v")
    return tri(spec=sp, rtl=rt)


# ----------------------------------------------------------------------------- 045.. reset values


def _reset_check(num, name, fw_macro=None, title=None):
    @register(num, "%s reset value" % name if not title else title, section="csr-reset", ref="Spec D.3")
    def _chk(ctx):
        def sp():
            v = ctx.spec.reg_reset(name)
            if v is None:
                raise Missing("spec D.3 %s: no reset value in the cell" % name)
            return Val(Hx(v, 8 if v > 0xFFFF else 2 if v < 0x100 else 4), ctx.spec.reg(name)["where"])

        def rt():
            v, w = ctx.rtl.csr_reset_value(ctx.spec.reg(name)["offset"])
            return Val(Hx(v, 8 if v > 0xFFFF else 2 if v < 0x100 else 4), w)
        fwf = None
        if fw_macro:
            def fwf():
                v = ctx.fw.mac(fw_macro)
                return Val(Hx(v, 8 if v > 0xFFFF else 2 if v < 0x100 else 4), ctx.fw.mac_where(fw_macro))
        return tri(spec=sp, rtl=rt, fw=fwf)
    return _chk


_reset_check(45, "ID", "EITS_ENG_ID_VALUE")
_reset_check(46, "VERSION", "EITS_P10_ENGINE_VERSION")
_reset_check(47, "CAPS")
_reset_check(48, "JOB_DESC")
_reset_check(49, "PROG_COUNT", "EITS_P10_PROG_COUNT")
_reset_check(50, "PARAM_COUNT", "EITS_P10_PARAM_COUNT")
_reset_check(51, "WATCHDOG")
_reset_check(52, "IRQ_MASK")


@register(53, "CAPS bit fields (SELFTEST=0, DMA_SEQ=1, FULL_GRAPH=1, N_PE=12, K_MAX=0xF, PIX_MAX=8)", section="csr-fields", ref="Spec D.3")
def _c053(ctx):
    def sp():
        return FieldList([(n, v) for n, (m, l, v) in sorted(ctx.spec.caps_values().items())])

    def rt():
        val_, w = ctx.rtl.csr_reset_value(ctx.spec.reg("CAPS")["offset"])
        out = []
        for n, (m, l, v) in sorted(ctx.spec.caps_values().items()):
            out.append((n, (val_ >> l) & ((1 << (m - l + 1)) - 1)))
        return Val(FieldList(out), w)

    def fwf():
        out = []
        for n, (m, l, v) in sorted(ctx.spec.caps_values().items()):
            flag, mask = FW_FIELDS["CAPS"][n]
            try:
                fm, fl, _ = ctx.fw.field(flag=flag, mask=mask)
                out.append((n, "[%d:%d]" % (fm, fl) if fm != fl else "[%d]" % fm))
            except Missing:
                out.append((n, "absent"))
        return FieldList(out)
    r = tri(spec=sp, rtl=rt)
    return r


@register(54, "CAPS field positions in firmware headers", section="csr-fields", ref="Spec D.3")
def _c054(ctx):
    def sp():
        return FieldList([(n, Bits(m, l)) for n, (m, l, v) in sorted(ctx.spec.caps_values().items())])

    def fwf():
        return FieldList(fw_field_positions(ctx, "CAPS", [n for n, _ in sp().items]))
    return tri(spec=sp, fw=fwf)


# ----------------------------------------------------------------------------- 055.. layouts


def _layout_check(num, reg, title=None):
    @register(num, title or "%s bit layout" % reg, section="csr-fields", ref="Spec D.3")
    def _chk(ctx):
        def sp():
            return Val(FieldList(spec_fields(ctx, reg)), ctx.spec.reg(reg)["where"])

        def rt():
            items, w = rtl_field_positions(ctx, reg)
            return Val(FieldList(items), w)

        def fwf():
            names = [n for n, _ in spec_fields(ctx, reg)]
            return Val(FieldList(fw_field_positions(ctx, reg, names)),
                       ctx.fw.mac_where(FW_FIELDS[reg][names[0]][0] or FW_FIELDS[reg][names[0]][1]))
        return tri(spec=sp, rtl=rt, fw=fwf if reg in FW_FIELDS else None)
    return _chk


_layout_check(55, "STATUS")
_layout_check(56, "OWNER_STATUS")
_layout_check(57, "HOST_IDX")
_layout_check(58, "HOST_STAT")


@register(59, "CTRL bits (ENABLE, SOFT_RESET self-clearing, IRQ_EN): write and read-back", section="csr-fields", ref="Spec D.3")
def _c059(ctx):
    def sp():
        return Val(FieldList(spec_fields(ctx, "CTRL")), ctx.spec.reg("CTRL")["where"])

    def rt():
        R = ctx.rtl
        off = ctx.spec.reg("CTRL")["offset"]
        wb = R.csr_write_bits(off)
        pos = {}
        for hi, lo, names, kind, line in wb:
            for n in names:
                pos[(n, kind)] = Bits(hi, lo)
        items = []
        for fname, lhs, kind in (("ENABLE", "ctrl_enable", "data"), ("SOFT_RESET", "soft_reset_q", "cond"),
                                 ("IRQ_EN", "ctrl_irq_en", "data")):
            items.append((fname, pos.get((lhs, kind), "absent")))
        lay, w = rtl_layout(ctx, "CTRL")
        rb = {}
        for fname, ids in (("ENABLE", "^ctrl_enable$"), ("IRQ_EN", "^ctrl_irq_en$")):
            h = R.find_field(lay, [ids])
            rb[fname] = Bits(h[0], h[1]) if h else "absent"
        rb["SOFT_RESET"] = Bits(1, 1) if R.const_zero_at(lay, 1) else "absent"
        for fname, b in items:
            if rb[fname] != b:
                items.append(("readback_" + fname, str(rb[fname])))
        return Val(FieldList(items), w)

    def fwf():
        return Val(FieldList(fw_field_positions(ctx, "CTRL", ["ENABLE", "SOFT_RESET", "IRQ_EN"])),
                   ctx.fw.mac_where("EITS_ENG_CTRL_ENABLE"))
    return tri(spec=sp, rtl=rt, fw=fwf)


def _irq_map_rtl(ctx):
    """{bit: source name} of IRQ_STATUS from the conditions that set each bit.

    A bit set by exactly one kind of event is named after that event; a bit set from several
    unrelated places (decode errors, owner violation, node fault, watchdog) is the FAULT summary."""
    sets = ctx.rtl.irq_status_sets()
    alias = [("JOB_DONE", r"commit_ready|node_done|d_next"), ("DMA_DONE", r"dma_done"),
             ("DMA_ERROR", r"dma_error"), ("CAM_FRAME", r"cam_frame"), ("VID_SHELL", r"vid_shell"),
             ("SPOOL", r"spool"), ("WATCHDOG", r"wd_cnt|watchdog")]
    out = {}
    for bit, entries in sorted(sets.items()):
        hit = [name for name, rx in alias if all(re.search(rx, t) for t, ln in entries)]
        if len(hit) == 1:
            out[bit] = hit[0]
        elif len(entries) > 2:
            out[bit] = "FAULT"
    return out


@register(60, "IRQ_STATUS bit map (8 sources) and write-1-to-clear", section="csr-fields", ref="Spec D.3/D.5")
def _c060(ctx):
    def sp():
        return Val(FieldList([(n, Bits(b)) for n, b in sorted(ctx.spec.irq["status_bits"].items(), key=lambda x: x[1])]),
                   ctx.spec.irq["where"])

    def rt():
        m = _irq_map_rtl(ctx)
        items = [(n, Bits(b)) for b, n in sorted(m.items())]
        if not ctx.rtl.irq_clear_w1c():
            items.append(("W1C", "no"))
        return Val(FieldList(items), "eits_p10_csr.v")

    def fwf():
        names = [n for n, _ in sorted(ctx.spec.irq["status_bits"].items(), key=lambda x: x[1])]
        return Val(FieldList(fw_field_positions(ctx, "IRQ_STATUS", names)), ctx.fw.mac_where("EITS_P10_IRQ_STATUS_SPOOL"))
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(61, "FAULT_INFO field boundaries ([7:0] cause, [9:8] source, [12:10] slot, [14:13] type)", section="csr-fields", ref="Spec D.5")
def _c061(ctx):
    def sp():
        return Val(FieldList(sorted(spec_fields(ctx, "FAULT_INFO"), key=lambda x: x[1].lsb)), ctx.spec.faults["where"])

    def rt():
        recs = ctx.rtl.fault_assignments()
        names = [n for n, _ in sorted(spec_fields(ctx, "FAULT_INFO"), key=lambda x: x[1].lsb)]
        first = recs[0]["bounds"]
        for rec in recs:
            if rec["bounds"] != first:
                raise Missing("fault_info_r assignments differ in layout")
        items = [(n, Bits(hi, lo)) for n, (lo, hi) in zip(names, first)]
        return Val(FieldList(items), "eits_p10_csr.v:%d" % recs[0]["line"])

    def fwf():
        names = [n for n, _ in sorted(spec_fields(ctx, "FAULT_INFO"), key=lambda x: x[1].lsb)]
        return Val(FieldList(sorted(fw_field_positions(ctx, "FAULT_INFO", names), key=lambda x: x[1].lsb if isinstance(x[1], Bits) else -1)),
                   ctx.fw.mac_where("EITS_ENG_FAULT_INFO_CAUSE_MASK"))
    return tri(spec=sp, rtl=rt, fw=fwf)


# ----------------------------------------------------------------------------- 062.. SCOREBOARD / HOST_CTRL per field


def _scoreboard_field(num, fname, title):
    @register(num, title, section="csr-fields", ref="Spec D.3 (SCOREBOARD2)", tags=("KD:SCOREBOARD2",) if fname != "done" else ())
    def _chk(ctx):
        def sp():
            return Val(dict(spec_fields(ctx, "SCOREBOARD2"))[fname], ctx.spec.reg("SCOREBOARD2")["where"])

        def rt():
            items, w = rtl_field_positions(ctx, "SCOREBOARD2")
            return Val(dict(items)[fname], w)

        def fwf():
            return Val(dict(fw_field_positions(ctx, "SCOREBOARD2", [fname]))[fname],
                       fw_macro_where(ctx, "SCOREBOARD2", fname))
        return tri(spec=sp, rtl=rt, fw=fwf)
    return _chk


_scoreboard_field(62, "done", "SCOREBOARD2.done[83:64] position")
_scoreboard_field(63, "busy_count", "SCOREBOARD2.busy_count position")
_scoreboard_field(64, "busy_any", "SCOREBOARD2.busy_any bit")
_scoreboard_field(65, "fault_any", "SCOREBOARD2.fault_any bit")


@register(66, "SCOREBOARD0/1/2 done-bit slices (done[31:0], done[63:32], done[83:64])", section="csr-fields", ref="Spec D.3")
def _c066(ctx):
    def sp():
        return Val(tuple((n, ctx.spec.done_slice(n)) for n in ("SCOREBOARD0", "SCOREBOARD1", "SCOREBOARD2")),
                   ctx.spec.reg("SCOREBOARD0")["where"],
                   text="done[31:0],done[63:32],done[83:64]")

    def rt():
        out = []
        for n in ("SCOREBOARD0", "SCOREBOARD1", "SCOREBOARD2"):
            lay, w = rtl_layout(ctx, n)
            h = ctx.rtl.find_field(lay, ["^score_done"])
            if not h:
                raise Missing("no score_done slice in %s read-back" % n)
            a = h[2]
            if a[0] != "sel":
                raise Missing("%s: done bits are not a part-select" % n)
            out.append((n, (V.ceval(a[2], {}), V.ceval(a[3], {}))))
        return Val(tuple(out), "eits_p10_csr.v", text="done[%d:%d],done[%d:%d],done[%d:%d]" % tuple(
            x for _, (a, b) in out for x in (a, b)))
    return tri(spec=sp, rtl=rt)


def _hostctrl(num, title, fname, which, kd=False):
    @register(num, title, section="csr-fields", ref="Spec D.3 (HOST_CTRL)", tags=("KD:HOST_CTRL",) if kd else ())
    def _chk(ctx):
        def sp():
            return Val(dict(spec_fields(ctx, "HOST_CTRL"))[fname], ctx.spec.reg("HOST_CTRL")["where"])

        def rt():
            R = ctx.rtl
            off = ctx.spec.reg("HOST_CTRL")["offset"]
            if which == "readback":
                lay, w = rtl_layout(ctx, "HOST_CTRL")
                h = R.find_field(lay, ["^host_irq_en_r$"])
                return Val(Bits(h[0], h[1]) if h else "absent", w)
            wb = R.csr_write_bits(off)
            by_bit = {}
            for hi, lo, names, kind, line in wb:
                by_bit.setdefault((hi, lo), set()).update(names)
            if fname == "irq_en":
                hits = [b for b, n in by_bit.items() if "host_irq_en_r" in n and any(
                    x[3] == "data" and (x[0], x[1]) == b and "host_irq_en_r" in x[2] for x in wb)]
            elif fname == "soft_reset":
                hits = [b for b, n in by_bit.items() if "host_written_count" in n]
            else:  # flush: clears the partial entry but not the counters
                hits = [b for b, n in by_bit.items() if "host_phase" in n and "host_written_count" not in n]
            return Val(Bits(*hits[0]) if len(hits) == 1 else "absent", "eits_p10_csr.v:%d" % (wb[0][4] if wb else 0))

        def fwf():
            return Val(dict(fw_field_positions(ctx, "HOST_CTRL", [fname]))[fname], fw_macro_where(ctx, "HOST_CTRL", fname))
        return tri(spec=sp, rtl=rt, fw=fwf)
    return _chk


_hostctrl(67, "HOST_CTRL.flush write bit", "flush", "write")
_hostctrl(68, "HOST_CTRL.irq_en write bit", "irq_en", "write")
_hostctrl(69, "HOST_CTRL.irq_en read-back bit (firmware read-modify-write)", "irq_en", "readback", kd=True)
_hostctrl(70, "HOST_CTRL.soft_reset write bit", "soft_reset", "write")


# ----------------------------------------------------------------------------- 071.. behaviour constants


@register(71, "JOB_DESC fields: START_NODE[7:0] selects the first node of a job (CUR_NODE <- START_NODE)", section="csr-job", ref="CR-P0-07, Spec D.3/D.11", tags=("AD:JOB_DESC",))
def _c071(ctx):
    def sp():
        f = dict(spec_fields(ctx, "JOB_DESC"))
        if f["START_NODE"] != Bits(7, 0) or f["MODEL"] != Bits(9, 8) or f["FRAME_ID"] != Bits(31, 16):
            raise Missing("spec D.3 JOB_DESC fields changed")
        return Val("START_NODE=JOB_DESC[7:0]", ctx.spec.reg("JOB_DESC")["where"])

    def rt():
        v, w = ctx.rtl.start_node_source()
        if v[0] == "const":
            return Val("const %d" % v[1], w)
        return Val("START_NODE=JOB_DESC[7:0]" if re.search(r"job_desc\w*\[7:0\]", v[1]) else v[1], w)

    def fwf():
        found = []
        for key in ("START_NODE", "MODEL", "FRAME_ID"):
            names = [n for n in ctx.fw.macros.find(r"JOB_DESC") if key in n]
            found.append(bool(names))
        return Val("START_NODE=JOB_DESC[7:0]" if all(found) else "absent (no JOB_DESC field macros)",
                   "eits_p10.h")
    return tri(spec=sp, rtl=rt, fw=fwf)


def _wbase(num, name):
    @register(num, "%s register [%s] present" % (name, "11:0" if name == "WROW_BASE" else "19:0"), section="csr-job",
              ref="CR-P0-10, Spec D.3", tags=("AD:WROW_WPARAM",))
    def _chk(ctx):
        def sp():
            m, l = ctx.spec.reg_first_range(name)
            return Val(Bits(m, l), ctx.spec.reg(name)["where"])

        def rt():
            try:
                lay, w = rtl_layout(ctx, name)
            except Missing:
                return Val("absent", "eits_p10_csr.v")
            h = ctx.rtl.find_field(lay, [("wrow" if name == "WROW_BASE" else "wparam")])
            return Val(Bits(h[0], h[1]) if h else "absent", w)

        def fwf():
            for cand in ("EITS_P10_ENG_" + name,):
                if ctx.fw.macros.has(cand):
                    return Val(Bits(*ctx.spec.reg_first_range(name)), ctx.fw.mac_where(cand))
            return Val("absent", "eits_p10.h")
        return tri(spec=sp, rtl=rt, fw=fwf)
    return _chk


_wbase(72, "WROW_BASE")
_wbase(73, "WPARAM_BASE")


@register(74, "PROG_COUNT / PARAM_COUNT write clamp 1..84", section="csr-job", ref="Spec D.3")
def _c074(ctx):
    def sp():
        out = []
        for n in ("PROG_COUNT", "PARAM_COUNT"):
            m = re.search(r"kẹp (\d+)\.\.(\d+)", ctx.spec.reg(n)["norm"])
            if not m:
                raise Missing("spec %s: no clamp range" % n)
            out.append((int(m.group(1)), int(m.group(2))))
        return Val(tuple(out), ctx.spec.reg("PROG_COUNT")["where"], text="1..84,1..84")

    def rt():
        R = ctx.rtl
        m = R.csr()
        _, wr = R.csr_tables()
        out = []
        for n in ("PROG_COUNT", "PARAM_COUNT"):
            stmt = wr[ctx.spec.reg(n)["offset"]]
            lits = None
            for node, _ in V.walk_stmts(stmt):
                if node[0] == "asg":
                    lits = sorted(x for x in R._lits(node[2]) if x)
            if not lits:
                raise Missing("no clamp literals for %s" % n)
            out.append((min(lits), max(lits)))
        return Val(tuple(out), "eits_p10_csr.v", text="%d..%d,%d..%d" % (out[0] + out[1]))
    return tri(spec=sp, rtl=rt)


@register(75, "WATCHDOG write of 0 is stored as 1", section="csr-job", ref="Spec D.3")
def _c075(ctx):
    def sp():
        return Val("0->1" if "ghi 0 thành 1" in ctx.spec.reg("WATCHDOG")["norm"] else "unspecified", ctx.spec.reg("WATCHDOG")["where"])

    def rt():
        _, wr = ctx.rtl.csr_tables()
        stmt = wr[ctx.spec.reg("WATCHDOG")["offset"]]
        for node, _ in V.walk_stmts(stmt):
            if node[0] == "asg" and node[2][0] == "cond":
                c = node[2]
                zero_test = c[1][0] == "bin" and c[1][1] == "==" and c[1][2] == ("id", "pwdata") and c[1][3][0] == "num" and c[1][3][2] == 0
                if zero_test and c[2][0] == "num" and c[2][2] == 1:
                    return Val("0->1", "eits_p10_csr.v:%d" % node[4])
        return Val("no clamp", "eits_p10_csr.v")
    return tri(spec=sp, rtl=rt)


@register(76, "JOB_SUBMIT: non-zero code, ignored when CTRL.ENABLE=0, busy submit raises FAULT 0x06", section="csr-job", ref="Spec D.3")
def _c076(ctx):
    def sp():
        t = ctx.spec.reg("JOB_SUBMIT")["norm"]
        ok = "mã job" in t and "FAULT 0x06" in t and "CTRL.ENABLE" in t
        return Val("nonzero,enable-gated,busy->0x06" if ok else "unparsed", ctx.spec.reg("JOB_SUBMIT")["where"])

    def rt():
        R = ctx.rtl
        m = R.csr()
        _, wr = R.csr_tables()
        stmt = wr[ctx.spec.reg("JOB_SUBMIT")["offset"]]
        nonzero = any(node[0] == "if" and "pwdata != 32'd0" in V.fmt(node[1]) for node, _ in V.walk_stmts(stmt))
        idle = R.fsm_item("S_IDLE")
        gated = any(node[0] == "if" and "job_submit_q" in V.fmt(node[1]) and "ctrl_enable" in V.fmt(node[1])
                    for node, _ in V.walk_stmts(idle))
        busy06 = any(rec["cause"] == 6 for rec in R.fault_assignments())
        return Val("nonzero,enable-gated,busy->0x06" if nonzero and gated and busy06 else
                   "nonzero=%s gated=%s busy06=%s" % (nonzero, gated, busy06), "eits_p10_csr.v")
    return tri(spec=sp, rtl=rt)


@register(77, "plic_irq[7:0] = IRQ_STATUS & IRQ_MASK; interrupt output gated by CTRL.IRQ_EN", section="csr-job", ref="Spec D.5")
def _c077(ctx):
    def sp():
        i = ctx.spec.irq
        return Val("status&mask,gated-by-IRQ_EN" if i["gate_mask"] and i["gate_ctrl"] else "unparsed", i["where"])

    def rt():
        m = ctx.rtl.csr()
        txt = {V.base_name(l): V.fmt(r) for l, r, ln in m.assigns}
        a = txt.get("plic_irq", "")
        b = txt.get("irq", "")
        ok = "irq_status_r" in a and "irq_mask_r[7:0]" in a and "&" in a and "plic_irq" in b and "ctrl_irq_en" in b
        return Val("status&mask,gated-by-IRQ_EN" if ok else "plic_irq=%s irq=%s" % (a, b), "eits_p10_csr.v")
    return tri(spec=sp, rtl=rt)
