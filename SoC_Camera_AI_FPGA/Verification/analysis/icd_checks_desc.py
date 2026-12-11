"""icd_checks_desc.py - ICD-100..169: descriptor, parameter table, CRC-8, FAULT_INFO causes, IRQ/PLIC.

Spec Appendix D.1, D.2, D.5 against the RTL decode (eits_p10_csr.v), the firmware headers and
the descriptor/parameter sections that tools/gen_p10_program.py actually produces.
"""
import re
import sys

import icd_models as M
import icd_vlog as V
from icd_common import Bits, Hx, Missing, Val, register
from icd_checks_csr import _irq_map_rtl, fw_field_positions
from icd_ctx import FieldList, tri

sys.dont_write_bytecode = True

DESC_FIELDS = ["node_id", "layer_id", "op", "profile", "flags", "src_arena", "dst_arena", "dep_node_a",
               "dep_node_b", "src_b_arena", "param_idx", "reserved", "C", "H", "W", "K", "G", "tile_count",
               "next_node", "checksum"]
RTL_DESC = {"node_id": "node", "layer_id": "layer", "op": "op", "profile": "profile", "flags": "flags",
            "src_arena": "src_arena", "dst_arena": "dst_arena", "dep_node_a": "dep_a", "dep_node_b": "dep_b",
            "src_b_arena": "src_b_arena", "param_idx": "param_idx", "reserved": "reserved", "C": "c", "H": "h",
            "W": "w", "K": "k_field", "G": "g", "tile_count": "tile_count", "next_node": "next",
            "checksum": "checksum"}
FW_DESC = {"node_id": "id", "layer_id": "model_index", "op": "op", "profile": "profile", "flags": "flags",
           "src_arena": "src_arena", "dst_arena": "dst_arena", "dep_node_a": "dep_a", "dep_node_b": "dep_b",
           "src_b_arena": "src_b_arena", "param_idx": "param_idx", "C": "C", "H": "H", "W": "W", "K": "K",
           "G": "G", "tile_count": "tiles", "next_node": "next", "checksum": "checksum"}


def _desc_rows(ctx):
    """[(le int of the 128-bit descriptor, node map dict)] from the generated bundle."""
    def build():
        b = ctx.fw.bundle()
        if len(b["nodes"]) != len(b["desc"]):
            raise Missing("bundle map has %d nodes, %d descriptors" % (len(b["nodes"]), len(b["desc"])))
        return [(M.le_int(d), n) for d, n in zip(b["desc"], b["nodes"])]
    return ctx.memo("desc_rows", build)


def _param_rows(ctx):
    def build():
        b = ctx.fw.bundle()
        return [([M.le_int(p[4 * i:4 * i + 4]) for i in range(4)], n) for p, n in zip(b["param"], b["nodes"])]
    return ctx.memo("param_rows", build)


# ----------------------------------------------------------------------------- 100-119 descriptor fields


def _desc_field(num, fname):
    @register(num, "descriptor field %s position" % fname, section="descriptor", ref="Spec D.1")
    def _chk(ctx):
        def sp():
            f = ctx.spec.desc["fields"][fname]
            return Val(Bits(f["msb"], f["lsb"]), ctx.spec.desc["where"])

        def rt():
            hi, lo, w = ctx.rtl.desc_fields()[RTL_DESC[fname]]
            return Val(Bits(hi, lo), w)

        def fwf():
            f = ctx.spec.desc["fields"][fname]
            rows = _desc_rows(ctx)
            bad = 0
            for d, n in rows:
                got = M.bits(d, f["msb"], f["lsb"])
                if fname == "reserved":
                    want = 0
                elif fname == "K":
                    want = n["K"] - 1
                else:
                    want = n[FW_DESC[fname]]
                if got != want:
                    bad += 1
            if bad:
                return Val("%d/%d generated descriptors decode differently at %s" % (bad, len(rows), Bits(f["msb"], f["lsb"])),
                           "gen_p10_program.py")
            return Val(Bits(f["msb"], f["lsb"]), "gen_p10_program.py (%d descriptors decode)" % len(rows))
        return tri(spec=sp, rtl=rt, fw=fwf)
    return _chk


for _i, _f in enumerate(DESC_FIELDS):
    _desc_field(100 + _i, _f)


def _limit_check(ctx, rule, key, spec_codes, what):
    """RTL limit of a code field (d_op > N): (value, where, failure message or None)."""
    txt, line = ctx.rtl.desc_rules()["desc_bad"]
    m = re.search(r"%s > \d+'d(\d+)" % key, txt)
    if not m:
        raise Missing("eits_p10_csr.v: no %s limit in desc_bad" % key)
    mx = int(m.group(1))
    smax = max(spec_codes.values())
    return mx, "eits_p10_csr.v:%d" % line, (None if mx == smax else "rtl max %s %d != spec %d" % (what, mx, smax))


@register(120, "descriptor op codes (0 CONV .. 6 HEAD)", section="descriptor", ref="Spec D.1")
def _c120(ctx):
    def sp():
        return Val(FieldList(sorted(ctx.spec.desc["ops"].items(), key=lambda x: x[1])), ctx.spec.desc["where"])

    def fwf():
        out = []
        for name in sorted(ctx.spec.desc["ops"], key=lambda n: ctx.spec.desc["ops"][n]):
            mac = "EITS_P10_DESC_OP_" + name
            out.append((name, ctx.fw.mac(mac) if ctx.fw.macros.has(mac) else "absent"))
        return Val(FieldList(out), ctx.fw.mac_where("EITS_P10_DESC_OP_CONV"))
    r = tri(spec=sp, fw=fwf)
    try:
        mx, w, bad = _limit_check(ctx, "desc_bad", "d_op", ctx.spec.desc["ops"], "op")
        r.info["rtl"] = "legal op <= %d" % mx
        if bad:
            r.force_fail = bad
    except Missing as e:
        r.force_fail = str(e)
    r.evaluate()
    return r


@register(121, "descriptor profile codes (0 DENSE .. 7 UP2X)", section="descriptor", ref="Spec D.1")
def _c121(ctx):
    alias = {"ADD_GEN": "ADD"}

    def sp():
        return Val(FieldList(sorted(ctx.spec.desc["profile"].items(), key=lambda x: x[1])), ctx.spec.desc["where"])

    def fwf():
        out = []
        for name in sorted(ctx.spec.desc["profile"], key=lambda n: ctx.spec.desc["profile"][n]):
            mac = "EITS_P10_DESC_PROFILE_" + alias.get(name, name)
            out.append((name, ctx.fw.mac(mac) if ctx.fw.macros.has(mac) else "absent"))
        return Val(FieldList(out), ctx.fw.mac_where("EITS_P10_DESC_PROFILE_DENSE"))
    r = tri(spec=sp, fw=fwf)
    try:
        mx, w, bad = _limit_check(ctx, "desc_bad", "d_profile", ctx.spec.desc["profile"], "profile")
        r.info["rtl"] = "legal profile <= %d" % mx
        if bad:
            r.force_fail = bad
    except Missing as e:
        r.force_fail = str(e)
    r.evaluate()
    return r


@register(122, "descriptor flag bits (RELU .. LAST)", section="descriptor", ref="Spec D.1")
def _c122(ctx):
    def sp():
        return Val(FieldList([(n, Bits(b)) for b, n in sorted(ctx.spec.desc["flags"].items())]), ctx.spec.desc["where"])

    def fwf():
        out = []
        for b, n in sorted(ctx.spec.desc["flags"].items()):
            mac = "EITS_P10_DESC_FLAG_" + n
            try:
                m_, l_, _ = ctx.fw.field(flag=mac)
                out.append((n, Bits(m_, l_)))
            except Missing:
                out.append((n, "absent"))
        return Val(FieldList(out), ctx.fw.mac_where("EITS_P10_DESC_FLAG_RELU"))
    return tri(spec=sp, fw=fwf)


@register(123, "descriptor K is stored as K-1 (hardware K = field + 1)", section="descriptor", ref="Spec D.1")
def _c123(ctx):
    def sp():
        f = ctx.spec.desc["fields"]["K"]
        return Val("K-1 in [%d:%d]" % (f["msb"], f["lsb"]), ctx.spec.desc["where"])

    def rt():
        txt, w = ctx.rtl.k_expr()
        f = ctx.rtl.desc_fields()["k_field"]
        ok = bool(re.search(r"\+ 7'd1\)?$", txt))
        return Val("K-1 in [%d:%d]" % (f[0], f[1]) if ok else "other: %s" % txt, w)

    def fwf():
        f = ctx.spec.desc["fields"]["K"]
        rows = _desc_rows(ctx)
        ok = all(M.bits(d, f["msb"], f["lsb"]) + 1 == n["K"] for d, n in rows)
        return Val("K-1 in [%d:%d]" % (f["msb"], f["lsb"]) if ok else "K stored without -1", "gen_p10_program.py")
    return tri(spec=sp, rtl=rt, fw=fwf)


# ----------------------------------------------------------------------------- 124-126 CRC-8


def _crc8_text(poly, init, hi, lo, msb_first, reflect=False, xorout=0):
    return "poly=0x%02X init=0x%02X [%d:%d] %s%s%s" % (poly, init, hi, lo, "msb-first" if msb_first else "lsb-first",
                                                       " reflected" if reflect else "", "" if xorout == 0 else " xorout")


@register(124, "descriptor CRC-8 parameters (poly, init, coverage, bit order)", section="crc", ref="Spec D.1 note 1")
def _c124(ctx):
    def sp():
        c = ctx.spec.crc8
        return Val(_crc8_text(c["poly"], c["init"], c["hi"], c["lo"], c["msb_first"], c["reflect"], c["xorout"]), c["where"])

    def rt():
        c = ctx.rtl.crc8()
        return Val(_crc8_text(c["poly"], c["init"], c["covers"][0], c["covers"][1], c["msb_first"], c["reflect"],
                              c["xorout"]), c["where"])

    def fwf():
        h = ctx.fw.harness_crc()
        c = ctx.spec.crc8
        # the byte-wise firmware CRC-8 (eits_crc8) must equal the model of the spec parameters
        want = M.crc8_bytes(b"123456789", c["poly"], c["init"])
        if h["crc8"] != want:
            return Val("eits_crc8('123456789')=0x%02X, spec model 0x%02X" % (h["crc8"], want), "eits_crc.c")
        return Val(_crc8_text(c["poly"], c["init"], c["hi"], c["lo"], c["msb_first"], c["reflect"], c["xorout"]),
                   "eits_crc.c (eits_crc8 matches the spec model; generator order checked in ICD-125)")
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(125, "descriptor checksums of the 84 generated descriptors equal the CRC-8 model (spec params / RTL params)", section="crc", ref="Spec D.1 note 1")
def _c125(ctx):
    def sp():
        rows = _desc_rows(ctx)
        c = ctx.spec.crc8
        ok = sum(1 for d, n in rows if M.desc_crc(d, c["hi"], c["lo"], c["poly"], c["init"], 8, c["msb_first"]) == (d & 0xFF))
        return Val("%d/%d" % (ok, len(rows)), "spec model over bundle DESC")

    def rt():
        rows = _desc_rows(ctx)
        c = ctx.rtl.crc8()
        ok = sum(1 for d, n in rows if M.desc_crc(d, c["covers"][0], c["covers"][1], c["poly"], c["init"], 8,
                                                   c["msb_first"]) == (d & 0xFF))
        return Val("%d/%d" % (ok, len(rows)), "RTL-extracted model over bundle DESC")

    def fwf():
        rows = _desc_rows(ctx)
        ok = sum(1 for d, n in rows if (d & 0xFF) == n["checksum"])
        return Val("%d/%d" % (ok, len(rows)), "generator map checksum == byte 0")
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(126, "every generated descriptor passes the RTL DECODE legality rules (desc_bad / shape_bad)", section="crc", ref="Spec D.1 note 5")
def _c126(ctx):
    def rt():
        R = ctx.rtl
        ast = R.desc_rule_asts()
        pos = R.desc_fields()
        rows = _desc_rows(ctx)
        illegal = []
        for i, (d, n) in enumerate(rows):
            env = {"cur_desc_written_r": 1, "cur_param_written_r": 1, "prog_count_r": 84, "param_count_r": 84,
                   "cur_node_r": i}
            for name, (hi, lo, w) in pos.items():
                env["d_" + name] = M.bits(d, hi, lo)
            env["d_k"] = env.get("d_k_field", 0) + 1
            try:
                bad = V.ceval(ast["desc_bad"][0], env) or V.ceval(ast["shape_bad"][0], env)
            except Missing as e:
                raise Missing("cannot evaluate RTL rule: %s" % e)
            if bad:
                illegal.append(i)
        return Val("%d/%d accepted" % (len(rows) - len(illegal), len(rows)), "eits_p10_csr.v rules on gen_p10_program.py output",
                   text="%d/%d accepted%s" % (len(rows) - len(illegal), len(rows),
                                              (" (rejected: %s)" % illegal[:6]) if illegal else ""))

    def fwf():
        return Val("%d/%d accepted" % (len(_desc_rows(ctx)), len(_desc_rows(ctx))), "gen_p10_program.py emits legal descriptors")
    return tri(rtl=rt, fw=fwf)


# ----------------------------------------------------------------------------- 127-131 parameter table


@register(127, "parameter word 2 fields used by the sequencer (weight_row_base [9:0], weight_rows [19:10])", section="param", ref="Spec D.2")
def _c127(ctx):
    def sp():
        f = {n: Bits(m, l) for n, m, l in ctx.spec.param["words"][2]}
        return Val(FieldList([("weight_row_base", f["weight_row_base"]), ("weight_rows", f["weight_rows"])]), ctx.spec.param["where"])

    def rt():
        u = ctx.rtl.param_use()
        bad = [k for k, v in u.items() if v[2] != "disp_param_w2"]
        if bad:
            raise Missing("sequencer reads %s from a word other than w2" % bad)
        return Val(FieldList([("weight_row_base", Bits(u["wload_row_base"][0], u["wload_row_base"][1])),
                              ("weight_rows", Bits(u["wload_rows"][0], u["wload_rows"][1]))]), u["wload_rows"][3])
    return tri(spec=sp, rtl=rt)


PARAM_KEYS = {"Cin": "Cin", "stride_h": "stride_h", "stride_w": "stride_w", "pad_top": "pad_top", "pad_left": "pad_left",
              "in_H": "in_H", "in_W": "in_W", "kh": "kh", "kw": "kw", "weight_row_base": "weight_base",
              "weight_rows": "weight_rows", "param_base": "param_base"}


@register(128, "parameter table fields (words 0-2; ADD words 0/1 excepted) decode to the generator values for all 84 nodes", section="param", ref="Spec D.2")
def _c128(ctx):
    def sp():
        n = sum(1 for w in (0, 1, 2) for name, m, l in ctx.spec.param["words"][w] if name in PARAM_KEYS)
        return Val("%d fields" % n, ctx.spec.param["where"])

    def fwf():
        rows = _param_rows(ctx)
        bad = 0
        total = 0
        for words, node in rows:
            for w in (0, 1, 2):
                if w < 2 and node.get("op") == 1:
                    continue                  # CR-P0-14: ADD nodes carry {SH, M} in words 0/1 (ICD-131)
                for name, msb, lsb in ctx.spec.param["words"][w]:
                    if name not in PARAM_KEYS or PARAM_KEYS[name] not in node:
                        continue
                    total += 1
                    if M.bits(words[w], msb, lsb) != node[PARAM_KEYS[name]]:
                        bad += 1
        nfields = sum(1 for w in (0, 1, 2) for name, m, l in ctx.spec.param["words"][w] if name in PARAM_KEYS)
        if bad:
            return Val("%d of %d field values decode differently" % (bad, total), "gen_p10_program.py")
        return Val("%d fields" % nfields, "gen_p10_program.py (%d values)" % total)
    return tri(spec=sp, fw=fwf)


@register(129, "parameter word 3 bits [21:0] are reserved zero (src_* fields removed)", section="param", ref="CR-P0-08, Spec D.2", tags=("AD:PARAM_W3",))
def _c129(ctx):
    def sp():
        r = ctx.spec.param["w3_reserved"]
        if r is None:
            raise Missing("spec D.2: CR-P0-08 sentence not found")
        return Val("w3[%d:%d]=0" % r, ctx.spec.param["where"])

    def fwf():
        r = ctx.spec.param["w3_reserved"]
        rows = _param_rows(ctx)
        nz = sum(1 for words, n in rows if M.bits(words[3], r[0], r[1]) != 0)
        return Val("w3[%d:%d]=0" % r if nz == 0 else "%d/%d nodes have w3[%d:%d]!=0" % (nz, len(rows), r[0], r[1]),
                   "gen_p10_program.py")
    return tri(spec=sp, fw=fwf)


@register(130, "parameter word 3 bits [31:22] carry dst_page (tensor heap page allocation)", section="param", ref="CR-P0-06, Spec D.2", tags=("AD:PARAM_W3",))
def _c130(ctx):
    def sp():
        r = ctx.spec.param["dst_page"]
        if r is None:
            raise Missing("spec D.2: CR-P0-06 dst_page sentence not found")
        return Val("dst_page=w3[%d:%d] allocated" % r, ctx.spec.param["where"])

    def fwf():
        r = ctx.spec.param["dst_page"]
        rows = _param_rows(ctx)
        pages = set(M.bits(words[3], r[0], r[1]) for words, n in rows)
        return Val("dst_page=w3[%d:%d] allocated" % r if len(pages) > 1 else "dst_page=w3[%d:%d] all zero" % r,
                   "gen_p10_program.py")
    return tri(spec=sp, fw=fwf)


@register(131, "ADD nodes: parameter word 0/1 = {2'b0, SH[5:0], M[23:0]} of branch a/b (a = dep_node_a)", section="param", ref="CR-P0-14, Spec D.2", tags=("AD:ADD_PARAMS",))
def _c131(ctx):
    def sp():
        a = ctx.spec.param["add"]
        if a is None:
            raise Missing("spec D.2: CR-P0-14 sentence not found")
        return Val("w0={SH_a,M_a} w1={SH_b,M_b}", ctx.spec.param["where"])

    def fwf():
        rows = _param_rows(ctx)
        progs = {}
        total = ok = 0
        for words, node in rows:
            if node["op"] != 1:
                continue
            total += 1
            prog = progs.setdefault(node["model"], ctx.fw.layer_program(node["model"]))
            ln = prog["nodes"][node["model_index"]]
            legs = ln["quant"]["legs"]
            ins = ln["inputs"]
            leg_a = [l for l in legs.values() if l.get("input") == ins[0]]
            leg_b = [l for l in legs.values() if l.get("input") == ins[1]]
            if len(leg_a) != 1 or len(leg_b) != 1:
                continue

            def word(leg):
                return (int(leg["shift"]["constant"]) << 24) | int(leg["multiplier"]["constant"])
            if words[0] == word(leg_a[0]) and words[1] == word(leg_b[0]):
                ok += 1
        if total == 0:
            raise Missing("no ADD nodes in the generated bundle")
        return Val("w0={SH_a,M_a} w1={SH_b,M_b}" if ok == total else "%d/%d ADD nodes carry the branch parameters" % (ok, total),
                   "gen_p10_program.py vs layer_program.quant.legs")
    return tri(spec=sp, fw=fwf)


@register(132, "next_node = 0xFF exactly at the last node of each model (46, 59, 71, 83)", section="descriptor", ref="Spec D.1 note 3")
def _c132(ctx):
    def sp():
        c = ctx.spec.desc["chain_ends"]
        if c is None:
            raise Missing("spec D.1 note 3 changed")
        return Val(tuple(c), ctx.spec.desc["where"], text=",".join(str(x) for x in c))

    def fwf():
        f = ctx.spec.desc["fields"]["next_node"]
        ends = tuple(i for i, (d, n) in enumerate(_desc_rows(ctx)) if M.bits(d, f["msb"], f["lsb"]) == 0xFF)
        return Val(ends, "gen_p10_program.py", text=",".join(str(x) for x in ends))
    return tri(spec=sp, fw=fwf)


@register(133, "FIRST/LAST flags mark the first/last node of every model (node_first .. node_first+count-1)", section="descriptor", ref="Spec D.1 note 3, D.10")
def _c133(ctx):
    def sp():
        if not ctx.spec.desc["first_last_per_model"]:
            raise Missing("spec D.1 note 3 changed")
        mt = ctx.spec.bundle["model_table"]
        order = ["coarse", "helmet", "plate", "OCR"]
        first = tuple(mt[n][0] for n in order)
        last = tuple(mt[n][0] + mt[n][1] - 1 for n in order)
        return Val((first, last), ctx.spec.desc["where"], text="FIRST=%s LAST=%s" % (",".join(map(str, first)), ",".join(map(str, last))))

    def fwf():
        flags = {v: k for k, v in ctx.spec.desc["flags"].items()}
        f = ctx.spec.desc["fields"]["flags"]
        rows = _desc_rows(ctx)
        first = tuple(i for i, (d, n) in enumerate(rows) if M.bits(d, f["msb"], f["lsb"]) >> flags["FIRST"] & 1)
        last = tuple(i for i, (d, n) in enumerate(rows) if M.bits(d, f["msb"], f["lsb"]) >> flags["LAST"] & 1)
        return Val((first, last), "gen_p10_program.py", text="FIRST=%s LAST=%s" % (",".join(map(str, first)), ",".join(map(str, last))))
    return tri(spec=sp, fw=fwf)


@register(134, "CONV/HEAD nodes: weight_rows (param word 2) = G x K and <= 512", section="param", ref="Spec D.2")
def _c134(ctx):
    def sp():
        lim = ctx.spec.param["rows_limit"]
        if lim is None:
            raise Missing("spec D.2: weight_rows = G*K <= N sentence changed")
        return Val("rows == G*K <= %d" % lim, ctx.spec.param["where"])

    def fwf():
        lim = ctx.spec.param["rows_limit"]
        df = ctx.spec.desc["fields"]
        wf = [(m_, l_) for n, m_, l_ in ctx.spec.param["words"][2] if n == "weight_rows"][0]
        bad = 0
        n_ = 0
        for (d, node), (words, _) in zip(_desc_rows(ctx), _param_rows(ctx)):
            if M.bits(d, df["op"]["msb"], df["op"]["lsb"]) not in (0, 6):
                continue
            n_ += 1
            g = M.bits(d, df["G"]["msb"], df["G"]["lsb"])
            k = M.bits(d, df["K"]["msb"], df["K"]["lsb"]) + 1
            rows = M.bits(words[2], wf[0], wf[1])
            if rows != g * k or rows > lim:
                bad += 1
        return Val("rows == G*K <= %d" % lim if bad == 0 else "%d of %d CONV/HEAD nodes violate rows == G*K <= %d" % (bad, n_, lim),
                   "gen_p10_program.py")
    return tri(spec=sp, fw=fwf)


# ----------------------------------------------------------------------------- 140-169 faults and interrupts

FAULT_NAMES = {0: "NONE", 1: "DESCRIPTOR", 2: "SHAPE", 3: "CHECKSUM", 4: "WATCHDOG", 5: "DEPENDENCY", 6: "OWNER",
               7: "DMA", 8: "OUTPUT_OVERFLOW", 9: "NUMERIC", 10: "LIF", 11: "INTERNAL"}
FAULT_KW = {1: "descriptor", 2: "shape", 3: "checksum", 4: "watchdog", 5: "dependency", 6: "owner", 7: "dma",
            8: "output", 9: "numeric", 10: "lif", 11: "internal"}


@register(140, "FAULT_INFO cause codes 0x00..0x0B (names and values)", section="fault", ref="Spec D.5")
def _c140(ctx):
    def sp():
        causes = ctx.spec.faults["causes"]
        for k, kw in FAULT_KW.items():
            if kw not in causes[k]["meaning"].lower():
                raise Missing("spec D.5: cause 0x%02X meaning no longer mentions '%s'" % (k, kw))
        return Val(FieldList([(FAULT_NAMES[k], Hx(k, 2)) for k in sorted(causes)]), ctx.spec.faults["where"])

    def fwf():
        out = []
        for k in sorted(FAULT_NAMES):
            mac = "EITS_P10_FAULT_" + FAULT_NAMES[k]
            out.append((FAULT_NAMES[k], Hx(ctx.fw.mac(mac), 2) if ctx.fw.macros.has(mac) else "absent"))
        return Val(FieldList(out), ctx.fw.mac_where("EITS_P10_FAULT_NONE"))
    return tri(spec=sp, fw=fwf)


@register(141, "RTL emits only cause codes defined by the spec", section="fault", ref="Spec D.5")
def _c141(ctx):
    def sp():
        return Val(tuple(sorted(ctx.spec.faults["causes"])), ctx.spec.faults["where"], text="0x00..0x0B")

    def rt():
        em = ctx.rtl.emitted_causes()
        return Val(tuple(sorted(em)), "rtl_p10/*.v", text=",".join("0x%02X" % c for c in sorted(em)))
    return tri(spec=sp, rtl=rt, eq=lambda a, b: set(b) <= set(a))


@register(142, "an unmet dependency raises cause 0x05 (no endless wait)", section="fault", ref="Spec D.5 (0x05)", tags=("AD:DEP_FAULT",))
def _c142(ctx):
    def sp():
        raw = ctx.spec.faults["causes"][5]["raw"]
        if "phải phát 0x05" not in raw:
            raise Missing("spec D.5 0x05 row no longer states the required behaviour")
        return Val("raises 0x05", ctx.spec.faults["where"])

    def rt():
        ok, w = ctx.rtl.dep_fault_present()
        return Val("raises 0x05" if ok else "waits forever (no 0x05 in DEP/DEP2)", w)
    return tri(spec=sp, rtl=rt)


@register(143, "DMA error/timeout raises cause 0x07 (some RTL block emits it)", section="fault", ref="Spec D.5 (0x07)", tags=("AD:DMA_FAULT",))
def _c143(ctx):
    def sp():
        raw = ctx.spec.faults["causes"][7]["raw"]
        if "chuẩn tắc cho mọi lỗi/timeout DMA" not in raw:
            raise Missing("spec D.5 0x07 row no longer states the required behaviour")
        return Val("emitted", ctx.spec.faults["where"])

    def rt():
        em = ctx.rtl.emitted_causes()
        if 7 in em:
            return Val("emitted", em[7][0])
        return Val("never emitted (loader reports DMA errors as 0x09)", "rtl_p10/*.v")
    return tri(spec=sp, rtl=rt)


@register(144, "PLIC source IDs 4..11 follow the IRQ_STATUS bit order", section="irq", ref="Spec D.5")
def _c144(ctx):
    names = ["JOB_DONE", "FAULT", "DMA_DONE", "DMA_ERROR", "CAM_FRAME", "VID_SHELL", "WATCHDOG", "SPOOL"]
    plic = {"JOB_DONE": "ENGINE_DONE", "FAULT": "ENGINE_FAULT", "DMA_DONE": "DMA_DONE", "DMA_ERROR": "DMA_ERROR",
            "CAM_FRAME": "CAM_FRAME", "VID_SHELL": "VID_SHELL", "WATCHDOG": "WATCHDOG", "SPOOL": "SPOOL"}

    def sp():
        i = ctx.spec.irq
        bits = i["status_bits"]
        if sorted(i["plic"]) != list(range(4, 12)):
            raise Missing("spec PLIC list is not 4..11")
        return Val(FieldList([(n, 4 + bits[n]) for n in names]), i["where"])

    def rt():
        m = _irq_map_rtl(ctx)
        by = {name: bit for bit, name in m.items()}
        return Val(FieldList([(n, 4 + by[n]) if n in by else (n, "absent") for n in names]), "eits_p10_csr.v")

    def fwf():
        out = []
        for n in names:
            mac = "EITS_P10_PLIC_ID_" + plic[n]
            out.append((n, ctx.fw.mac(mac) if ctx.fw.macros.has(mac) else "absent"))
        return Val(FieldList(out), ctx.fw.mac_where("EITS_P10_PLIC_ID_ENGINE_DONE"))
    return tri(spec=sp, rtl=rt, fw=fwf)


@register(145, "IRQ_MASK bit numbering equals IRQ_STATUS (bit n masks PLIC 4+n)", section="irq", ref="Spec D.3/D.5")
def _c145(ctx):
    names = ["JOB_DONE", "FAULT", "DMA_DONE", "DMA_ERROR", "CAM_FRAME", "VID_SHELL", "WATCHDOG", "SPOOL"]

    def sp():
        bits = ctx.spec.irq["status_bits"]
        return Val(FieldList([(n, Bits(bits[n])) for n in names]), ctx.spec.reg("IRQ_MASK")["where"])

    def fwf():
        return Val(FieldList(fw_field_positions(ctx, "IRQ_MASK", names)), ctx.fw.mac_where("EITS_P10_IRQ_SPOOL"))
    return tri(spec=sp, fw=fwf)
