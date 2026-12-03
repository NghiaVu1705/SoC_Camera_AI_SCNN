"""icd_checks_sim.py - ICD-400..419: behaviour probes of the RTL in simulation (iverilog).

These checks observe the interface the Spec defines (APB read-back, SCOREBOARD2 bits, HOST_CTRL
read-modify-write, the dependency fault, arbiter native-UI encoding) without relying on signal names,
and so cross-validate the static extraction of icd_checks_csr.py / icd_checks_mem.py.
They are BLOCKED (never PASS) when iverilog is missing or --no-sim is given.
"""
import sys

import icd_models as M
import icd_sim
from icd_common import Hx, Missing, Val, register
from icd_ctx import FieldList, tri

sys.dont_write_bytecode = True

A_ADDRS = [0x000, 0x004, 0x008, 0x00C, 0x010, 0x024, 0x028, 0x054, 0x06C, 0x074, 0x07C, 0x08C]
A_NAMES = {0x000: "ID", 0x004: "CTRL", 0x008: "STATUS", 0x00C: "IRQ_STATUS", 0x010: "JOB_DESC", 0x024: "VERSION",
           0x028: "CAPS", 0x054: "PROG_COUNT", 0x06C: "WATCHDOG", 0x074: "IRQ_MASK", 0x07C: "PARAM_COUNT",
           0x08C: "HOST_CTRL"}


def build_desc(spec, **kw):
    """128-bit descriptor from Spec D.1 field positions, checksum from the Spec CRC-8 model."""
    f = spec.desc["fields"]
    base = dict(node_id=0, layer_id=0, op=0, profile=0, flags=0, src_arena=0, dst_arena=0, dep_node_a=0xFF,
                dep_node_b=0xFF, src_b_arena=0, param_idx=0, reserved=0, C=1, H=1, W=1, K=0, G=1, tile_count=1,
                next_node=0xFF)
    base.update(kw)
    v = 0
    for name, val in base.items():
        v |= (val & ((1 << f[name]["width"]) - 1)) << f[name]["lsb"]
    c = spec.crc8
    crc = M.desc_crc(v, c["hi"], c["lo"], c["poly"], c["init"], 8, c["msb_first"])
    return v | (crc << f["checksum"]["lsb"])


def _csr_probe(ctx):
    def run():
        sim = ctx.sim_env()
        spec = ctx.spec
        ok = build_desc(spec)
        dep = build_desc(spec, dep_node_a=5)
        param = 0x1 | (0x00010000 << 32)           # any parameter row: Cin=1, in_H=1
        tb = icd_sim.csr_probe_tb(sim, ok, dep, param)
        lines = sim.run("csr_probe", tb, "eits_p10_sequencer")
        rds, disp = icd_sim.parse_rd(lines)
        if len(rds) < 25 or disp is None:
            raise Missing("csr probe produced %d reads (expected 25)" % len(rds))
        return {"rds": rds, "disp": disp}
    return ctx.memo("sim_csr", run)


@register(400, "CSR reset values read over APB in simulation (ID, VERSION, CAPS, PROG/PARAM_COUNT, WATCHDOG, IRQ_MASK, JOB_DESC)",
          section="sim", ref="Spec D.3")
def _c400(ctx):
    names = ["ID", "VERSION", "CAPS", "PROG_COUNT", "PARAM_COUNT", "WATCHDOG", "IRQ_MASK", "JOB_DESC"]

    def sp():
        out = []
        for n in names:
            v = ctx.spec.reg_reset(n)
            out.append((n, Hx(v, 8 if v > 0xFFFF else 2 if v < 0x100 else 4)))
        return Val(FieldList(out), ctx.spec.reg("ID")["where"])

    def rt():
        p = _csr_probe(ctx)
        got = {a: v for a, v in p["rds"][:12]}
        out = []
        for n in names:
            v = got[ctx.spec.reg(n)["offset"]]
            out.append((n, Hx(v, 8 if v > 0xFFFF else 2 if v < 0x100 else 4)))
        return Val(FieldList(out), "iverilog probe (eits_p10_sequencer)")
    return tri(spec=sp, rtl=rt)


@register(401, "HOST_CTRL.irq_en reads back at bit 1 and a firmware read-modify-write does not reset the host block (simulation)",
          section="sim", ref="Spec D.3 (HOST_CTRL)", tags=("KD:HOST_CTRL",))
def _c401(ctx):
    good = "irq_en reads back at bit 1; RMW keeps the loaded entry"

    def sp():
        return Val(good, ctx.spec.reg("HOST_CTRL")["where"])

    def rt():
        p = _csr_probe(ctx)
        r = p["rds"]
        wc0 = (r[12][1] >> 10) & 0xFF
        v1, v2 = r[13][1], r[14][1]
        wc1 = (r[15][1] >> 10) & 0xFF
        ok = ((v1 >> 1) & 1) == 1 and ((v1 >> 2) & 1) == 0 and wc1 == wc0 and wc0 == 1
        return Val(good if ok else "after writing irq_en HOST_CTRL reads 0x%X, written_count %d -> %d" % (v1, wc0, wc1),
                   "iverilog probe (eits_p10_sequencer)")
    return tri(spec=sp, rtl=rt)


@register(402, "SCOREBOARD2 busy_any at [28] and fault_any at [29] in simulation (dispatch, then node fault)", section="sim",
          ref="Spec D.3 (SCOREBOARD2)", tags=("KD:SCOREBOARD2",))
def _c402(ctx):
    good = "busy_any=[28] fault_any=[29]"

    def sp():
        return Val(good, ctx.spec.reg("SCOREBOARD2")["where"])

    def rt():
        p = _csr_probe(ctx)
        r = p["rds"]
        busy, fault = r[16][1], r[19][1]
        if p["disp"][0] != 1:
            return Val("job never dispatched (FAULT_INFO 0x%04X)" % r[17][1], "iverilog probe")
        ok = ((busy >> 28) & 1) == 1 and ((fault >> 29) & 1) == 1
        return Val(good if ok else "busy read 0x%08X (bit28=%d), fault read 0x%08X (bit29=%d)" % (
            busy, (busy >> 28) & 1, fault, (fault >> 29) & 1), "iverilog probe (eits_p10_sequencer)")
    return tri(spec=sp, rtl=rt)


@register(403, "a descriptor whose CRC-8 is computed with the Spec model is accepted and dispatched by the RTL (simulation)",
          section="sim", ref="Spec D.1 note 1")
def _c403(ctx):
    def sp():
        return Val("accepted", ctx.spec.desc["where"])

    def rt():
        p = _csr_probe(ctx)
        r = p["rds"]
        fi = r[17][1]
        if p["disp"][0] == 1 and (fi & 0xFF) == 0:
            return Val("accepted", "iverilog probe (eits_p10_sequencer)")
        return Val("rejected: FAULT_INFO=0x%04X, dispatched=%d" % (fi, p["disp"][0]), "iverilog probe")
    return tri(spec=sp, rtl=rt)


@register(404, "an unmet dependency raises FAULT cause 0x05 within 3500 cycles (simulation)", section="sim",
          ref="Spec D.5 (0x05)", tags=("AD:DEP_FAULT",))
def _c404(ctx):
    def sp():
        return Val("cause 0x05", ctx.spec.faults["where"])

    def rt():
        p = _csr_probe(ctx)
        fi = p["rds"][22][1]
        return Val("cause 0x%02X" % (fi & 0xFF), "iverilog probe (eits_p10_sequencer)")
    return tri(spec=sp, rtl=rt)


def _arb_probe(ctx):
    def run():
        sim = ctx.sim_env()
        lines = sim.run("arb_probe", icd_sim.arb_probe_tb(sim), "eits_p10_ddr_arb")
        r = icd_sim.parse_arb(lines)
        if r.get("n_cmd", 0) < 2 or "w_cmd" not in r or "r_cmd" not in r:
            raise Missing("arbiter probe saw %s native commands (write+read expected)" % r.get("n_cmd"))
        return r
    return ctx.memo("sim_arb", run)


@register(405, "DDR3 native UI write mask: byte-enable all-ones drives wr_data_mask = 0 (bit 1 = byte masked)", section="sim",
          ref="CR-P0-12, Spec D.6", tags=("AD:NATIVE_UI",))
def _c405(ctx):
    def sp():
        if not ctx.spec.native["mask_1_is_masked"]:
            raise Missing("spec D.6: mask sentence changed")
        return Val("full write -> mask 0x00000000", ctx.spec.native["where"])

    def rt():
        r = _arb_probe(ctx)
        if "w_mask" not in r:
            raise Missing("arbiter probe saw no write data beat")
        return Val("full write -> mask 0x%08X" % r["w_mask"], "iverilog probe (eits_p10_ddr_arb)")
    return tri(spec=sp, rtl=rt)


@register(410, "firmware eits_event_parse accepts the 32-byte header the RTL event spool writes (RTL -> firmware, executed)",
          section="sim", ref="CR-P0-13, Spec D.9", tags=("KD:EVENT_CRC16",))
def _c410(ctx):
    def sp():
        return Val("accepted", ctx.spec.event["where"])

    def fwf():
        sim = ctx.sim_env()
        lines = sim.run("event_probe", icd_sim.event_probe_tb(sim), "eits_p10_event_spool")
        got = icd_sim.parse_event(lines)
        if got is None:
            raise Missing("event probe saw no header write")
        addr, hdr = got
        r = ctx.fw.harness_event_parse(hdr)
        return Val("accepted" if r["rc"] == 0 else "rejected (rc=%d: %s)" % (
            r["rc"], {-2: "magic", -3: "version", -4: "length", -5: "header CRC-16"}.get(r["rc"], "?")),
            "eits_event_parse on the RTL header %s" % hdr.hex())
    return tri(spec=sp, fw=fwf)
