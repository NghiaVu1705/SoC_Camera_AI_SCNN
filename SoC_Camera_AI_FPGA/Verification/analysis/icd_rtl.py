"""icd_rtl.py - ICD facts extracted from the RTL source (src/rtl_p10, src/rtl_soc).

Every extractor returns plain values with a provenance string and raises Missing when the
pattern it relies on is not present (the dependent check then fails closed).  The extraction
method for each fact is documented at the extractor; icd_vlog.py documents the parser.

Identification of a *field* (which signal is 'busy_any') is by name, using the alias tables in
this file.  That is the main limit of a source-only check: renaming a signal without updating
the alias makes the check FAIL (never PASS), and the optional simulation probes of
check_icd.py (--sim) give an independent view that does not depend on names.
"""
import glob
import os
import re
import sys

import icd_vlog as V
from icd_common import Missing

sys.dont_write_bytecode = True

BASE = os.path.basename


def _lay_text(layout):
    return ["%s=%s" % (V.fmt(a), "[%d:%d]" % (m, l) if m != l else "[%d]" % m) for l, m, a in layout]


class Rtl(object):
    def __init__(self, fpga_root):
        self.fpga = fpga_root
        self.dir = os.path.join(fpga_root, "src", "rtl_p10")
        self.soc_dir = os.path.join(fpga_root, "src", "rtl_soc")
        self.canon_dir = os.path.join(fpga_root, "src", "rtl_canonical")
        self._graph = None

    # ------------------------------------------------------------------ files
    def path(self, name):
        p = os.path.join(self.dir, name)
        if not os.path.exists(p):
            raise Missing("RTL file %s not found under %s" % (name, self.dir))
        return p

    def mod(self, fname, mname=None):
        return V.get_module(self.path(fname), mname or fname[:-2])

    def where(self, mod, line):
        return "%s:%d" % (BASE(mod.path), line)

    # ------------------------------------------------------------------ CSR (eits_p10_csr.v)
    def csr(self):
        return self.mod("eits_p10_csr.v")

    def csr_tables(self):
        """-> (read_table, write_table): {offset: stmt}.  Read = the case(paddr) whose items assign prdata."""
        m = self.csr()
        rd = wr = None
        for node, conds, table, default in V.case_tables(m, "paddr"):
            first = next(iter(table.values()), None)
            if first is None:
                continue
            if first[0] == "asg" and V.base_name(first[1]) == "prdata":
                rd = table
            else:
                wr = table
        if rd is None:
            raise Missing("eits_p10_csr.v: no case(paddr) read mux assigning prdata")
        if wr is None:
            raise Missing("eits_p10_csr.v: no case(paddr) write block")
        return rd, wr

    def csr_offsets(self):
        rd, wr = self.csr_tables()
        return set(rd) | set(wr)

    def csr_read_ast(self, off):
        rd, _ = self.csr_tables()
        if off not in rd:
            raise Missing("eits_p10_csr.v: no read entry for offset 0x%03X" % off)
        s = rd[off]
        if s[0] != "asg":
            raise Missing("eits_p10_csr.v: read entry 0x%03X is not a single assignment" % off)
        return s[2], s[4]

    def resolve(self, mod, ast, depth=0):
        """Follow `id` -> its single continuous assign (assign x = {...}) to reach a concatenation."""
        if ast[0] == "id" and depth < 4:
            rhs = [r for l, r, ln in mod.assigns if l == ("id", ast[1])]
            if len(rhs) == 1:
                return self.resolve(mod, rhs[0], depth + 1)
        return ast

    def csr_read_layout(self, off):
        m = self.csr()
        ast, line = self.csr_read_ast(off)
        ast = self.resolve(m, ast)
        lay = V.cat_layout(ast, m)
        return lay, self.where(m, line)

    def reg_width(self, mod, name):
        s = mod.sym(name)
        if s is None or s.width is None:
            raise Missing("%s: no declared width for %s" % (BASE(mod.path), name))
        return s.width

    # -- field lookup in a layout by alias
    @staticmethod
    def find_field(layout, ids_all, exclude=(), exact=None):
        """First layout item whose expression mentions every regex in ids_all and none in exclude.
        -> (msb, lsb, ast) or None."""
        for lsb, msb, a in layout:
            names = V.ids(a)
            if exact is not None:
                if a != ("id", exact):
                    continue
                return msb, lsb, a
            if all(any(re.search(rx, n) for n in names) for rx in ids_all) and \
               not any(any(re.search(rx, n) for n in names) for rx in exclude):
                return msb, lsb, a
        return None

    @staticmethod
    def const_zero_at(layout, bit):
        for lsb, msb, a in layout:
            if lsb <= bit <= msb and a[0] == "num" and a[2] == 0:
                return True
        return False

    # -- reset values
    def csr_reset_value(self, off):
        """Reset value of a register as seen through its read-back expression."""
        m = self.csr()
        ast, line = self.csr_read_ast(off)
        resets = V.reset_values(m)
        env = m.env()

        def ev(a):
            k = a[0]
            if k == "num":
                if a[2] is None:
                    raise Missing("x in %s" % V.fmt(a))
                return a[2], (a[1] or 32)
            if k == "id":
                n = a[1]
                if n in env:
                    return env[n], m.width(a) or 32
                if n in resets:
                    return ev(resets[n][0])[0], self.reg_width(m, n)
                raise Missing("no reset value for %s" % n)
            if k == "sel":
                v, _ = ev(a[1])
                hi, lo = m.ceval(a[2]), m.ceval(a[3])
                return (v >> lo) & ((1 << (hi - lo + 1)) - 1), hi - lo + 1
            if k == "idx":
                v, _ = ev(a[1])
                return (v >> m.ceval(a[2])) & 1, 1
            if k == "cat":
                val, pos = 0, 0
                for it in reversed(a[1]):
                    v, w = ev(it)
                    val |= (v & ((1 << w) - 1)) << pos
                    pos += w
                return val, pos
            if k == "un" and a[1] == "!":
                return int(not ev(a[2])[0]), 1
            if k == "un" and a[1] == "~":
                v, w = ev(a[2])
                return (~v) & ((1 << w) - 1), w
            if k == "bin" and a[1] in ("&&", "||", "==", "!=", "&", "|", "^", "+", "-"):
                x, wx = ev(a[2])
                y, wy = ev(a[3])
                r = {"&&": int(bool(x and y)), "||": int(bool(x or y)), "==": int(x == y),
                     "!=": int(x != y), "&": x & y, "|": x | y, "^": x ^ y, "+": x + y, "-": x - y}[a[1]]
                return r, 1 if a[1] in ("&&", "||", "==", "!=") else max(wx, wy)
            raise Missing("cannot evaluate %s at reset" % V.fmt(a))

        v, _ = ev(self.resolve(m, ast))
        return v & 0xFFFFFFFF, self.where(m, line)

    # -- write side
    def csr_write_bits(self, off):
        """For the write case entry of `off`: [(pwdata_msb, pwdata_lsb, lhs_names, kind, line)].

        kind 'data'  - RHS mentions pwdata[msb:lsb] (stored/forwarded);
        kind 'cond'  - an if-condition mentions pwdata[bit] and the guarded statements assign lhs_names."""
        _, wr = self.csr_tables()
        m = self.csr()
        if off not in wr:
            return []
        out = []
        for node, conds in V.walk_stmts(wr[off]):
            if node[0] != "asg":
                continue
            lhs = V.base_name(node[1])
            lhs_names = {lhs} if lhs else V.ids(node[1])
            for sel in self._pw_sels(node[2]):
                out.append((sel[0], sel[1], lhs_names, "data", node[4]))
            for c in conds:
                if c[0] == "if":
                    for sel in self._pw_sels(c[1]):
                        out.append((sel[0], sel[1], lhs_names, "cond", node[4]))
        return out

    def _pw_sels(self, ast):
        """(msb, lsb) of every pwdata select inside an expression (whole word = (31, 0))."""
        res = []
        m = self.csr()

        def walk(a):
            k = a[0]
            if k in ("idx", "sel") and a[1] == ("id", "pwdata"):
                try:
                    hi = m.ceval(a[2])
                    lo = m.ceval(a[3]) if k == "sel" else hi
                    res.append((hi, lo))
                except Missing:
                    pass
                return
            if k == "id" and a[1] == "pwdata":
                res.append((31, 0))
                return
            for ch in a[1:]:
                if isinstance(ch, tuple) and ch and isinstance(ch[0], str):
                    walk(ch)
                elif isinstance(ch, list):
                    for x in ch:
                        if isinstance(x, tuple):
                            walk(x)
        walk(ast)
        return res

    # -- FSM facts
    def fsm_item(self, state_name):
        """Statement of the csr `case (state)` item whose label is `state_name` (a localparam)."""
        m = self.csr()
        want = m.params.get(state_name)
        if want is None:
            raise Missing("eits_p10_csr.v: no localparam %s" % state_name)
        for stmt, _ in m.always:
            for node, c in V.walk_stmts(stmt):
                if node[0] == "case" and node[2] == ("id", "state"):
                    for labels, s in node[3]:
                        if labels and any(l == ("id", state_name) for l in labels):
                            return s
        raise Missing("eits_p10_csr.v: no case(state) item for %s" % state_name)

    def fault_assignments(self):
        """All non-zero assignments to fault_info_r: [{line, bounds, cause, source, type}]."""
        m = self.csr()
        out = []
        for lhs, rhs, nb, line, conds in V.all_assigns(m):
            if V.base_name(lhs) != "fault_info_r" or rhs[0] != "cat":
                continue
            lay = V.cat_layout(rhs, m)
            by_lsb = {l: (mm, a) for l, mm, a in lay}
            if set(by_lsb) != {0, 8, 10, 13}:
                # a zero-clear ({15{1'b0}} or 15'd0) is not a record; skip anything that is not 4 members
                continue
            def lit(l):
                a = by_lsb[l][1]
                return a[2] if a[0] == "num" else None
            out.append({"line": line, "bounds": sorted((l, mm) for l, (mm, a) in by_lsb.items()),
                        "cause": lit(0), "source": lit(8), "type": lit(13),
                        "slot": V.fmt(by_lsb[10][1])})
        if not out:
            raise Missing("eits_p10_csr.v: no 4-member fault_info_r assignment")
        return out

    def irq_status_sets(self):
        """{bit: [cond text]} from `irq_status_r[N] <= 1'b1` assignments."""
        m = self.csr()
        out = {}
        for lhs, rhs, nb, line, conds in V.all_assigns(m):
            if lhs[0] == "idx" and lhs[1] == ("id", "irq_status_r") and rhs[0] == "num" and rhs[2] == 1:
                try:
                    n = m.ceval(lhs[2])
                except Missing:
                    continue
                txt = " & ".join(V.fmt(c[1]) for c in conds if c[0] == "if" and c[2]) or "-"
                out.setdefault(n, []).append((txt, line))
        return out

    def irq_clear_w1c(self):
        """True when IRQ_STATUS (0x00C) write clears bits with `irq_status_r & ~pwdata[7:0]`."""
        _, wr = self.csr_tables()
        if 0x00C not in wr:
            raise Missing("eits_p10_csr.v: no write entry for IRQ_STATUS 0x00C")
        for node, _ in V.walk_stmts(wr[0x00C]):
            if node[0] == "asg" and V.base_name(node[1]) == "irq_status_r":
                t = V.fmt(node[2])
                return "irq_status_r" in t and "~pwdata" in t
        return False

    # ------------------------------------------------------------------ CRC-8 (eits_p10_crc8_120.v)
    def crc8(self):
        m = self.mod("eits_p10_crc8_120.v")
        w = self.reg_width(m, "sh")
        poly = None
        init = None
        for lhs, rhs, nb, line, conds in V.all_assigns(m):
            n = V.base_name(lhs)
            if n == "c_next":
                lits = [x for x in self._lits(rhs) if x]
                if len(set(lits)) != 1:
                    raise Missing("eits_p10_crc8_120.v: cannot isolate the polynomial in c_next")
                poly = lits[0]
            if n == "c" and rhs[0] == "num" and rhs[2]:
                init = rhs[2]
        if poly is None or init is None:
            raise Missing("eits_p10_crc8_120.v: polynomial/init not found")
        msb_first = any(V.fmt(r) == "sh[%d]" % (w - 1) for l, r, ln in m.assigns if V.base_name(l) == "msb")
        shift_left = any("sh" == V.base_name(l) and V.fmt(r).startswith("{sh[%d:0]" % (w - 2))
                         for l, r, nb, ln, c in V.all_assigns(m) if nb)
        xorout = 0
        for lhs, rhs, nb, line, conds in V.all_assigns(m):
            if V.base_name(lhs) == "crc" and "^" in V.fmt(rhs):
                xorout = None                      # a final XOR exists
        # the instance in eits_p10_csr.v tells which descriptor bits are covered
        covers = None
        cm = self.csr()
        for inst in cm.insts:
            if inst.mtype == "eits_p10_crc8_120":
                for p, e in inst.conns:
                    if p == "data" and e is not None and e[0] == "sel" and e[1][0] == "id":
                        covers = (cm.ceval(e[2]), cm.ceval(e[3]), e[1][1])
        if covers is None:
            raise Missing("eits_p10_csr.v: u_crc data connection is not a part-select")
        return {"poly": poly, "init": init, "width": w, "msb_first": bool(msb_first and shift_left),
                "reflect": False, "xorout": xorout, "covers": covers[:2], "src": covers[2],
                "where": self.where(m, m.line)}

    @staticmethod
    def _lits(ast):
        """Literal values inside an expression; select bounds/indices are not data and are skipped."""
        out = []
        if ast[0] == "num" and ast[2] is not None:
            out.append(ast[2])
        if ast[0] in ("idx", "sel", "isel"):
            return Rtl._lits(ast[1])
        for ch in ast[1:]:
            if isinstance(ch, tuple) and ch and isinstance(ch[0], str):
                out.extend(Rtl._lits(ch))
            elif isinstance(ch, list):
                for x in ch:
                    if isinstance(x, tuple):
                        out.extend(Rtl._lits(x))
        return out

    # ------------------------------------------------------------------ descriptor decode (eits_p10_csr.v)
    def desc_fields(self):
        """{name: Bits-like (msb, lsb)} from the `d_*` wires sliced out of desc_latched."""
        m = self.csr()
        out = {}
        for lhs, rhs, line in m.assigns:
            n = V.base_name(lhs)
            if n and n.startswith("d_") and rhs[0] in ("sel", "idx") and rhs[1] == ("id", "desc_latched"):
                hi = m.ceval(rhs[2])
                lo = m.ceval(rhs[3]) if rhs[0] == "sel" else hi
                out[n[2:]] = (hi, lo, self.where(m, line))
        if len(out) < 18:
            raise Missing("eits_p10_csr.v: only %d d_* descriptor slices found" % len(out))
        return out

    def desc_rules(self):
        """Legality rules of DECODE: constants in desc_bad / shape_bad."""
        m = self.csr()
        txt = {}
        for lhs, rhs, line in m.assigns:
            n = V.base_name(lhs)
            if n in ("desc_bad", "shape_bad", "dep_idx_ok"):
                txt[n] = (V.fmt(rhs), line)
        if "desc_bad" not in txt or "shape_bad" not in txt:
            raise Missing("eits_p10_csr.v: desc_bad/shape_bad not found")
        return txt

    def desc_rule_asts(self):
        """{'desc_bad'|'shape_bad': (ast, line)} - the DECODE legality expressions of eits_p10_csr.v."""
        m = self.csr()
        out = {}
        for lhs, rhs, line in m.assigns:
            n = V.base_name(lhs)
            if n in ("desc_bad", "shape_bad"):
                out[n] = (rhs, line)
        if len(out) != 2:
            raise Missing("eits_p10_csr.v: desc_bad/shape_bad not both found")
        return out

    def k_expr(self):
        """RHS text of the assign that expands the stored K-1 field (d_k)."""
        m = self.csr()
        for lhs, rhs, line in m.assigns:
            if V.base_name(lhs) == "d_k":
                return V.fmt(rhs), self.where(m, line)
        raise Missing("eits_p10_csr.v: d_k not found")

    def param_use(self):
        """Parameter-word slices used by the sequencer: {'wload_row_base': (hi, lo, word), ...}."""
        m = self.mod("eits_p10_sequencer.v")
        out = {}
        for lhs, rhs, line in m.assigns:
            n = V.base_name(lhs)
            if n in ("wload_row_base", "wload_rows") and rhs[0] in ("sel", "idx") and rhs[1][0] == "id":
                hi = m.ceval(rhs[2])
                lo = m.ceval(rhs[3]) if rhs[0] == "sel" else hi
                out[n] = (hi, lo, rhs[1][1], self.where(m, line))
        if len(out) != 2:
            raise Missing("eits_p10_sequencer.v: wload_row_base/wload_rows slices not found")
        return out

    # ------------------------------------------------------------------ job start (CR-P0-07)
    def start_node_source(self):
        """How S_IDLE initialises cur_node_r at job start: ('const', n) or ('expr', text)."""
        s = self.fsm_item("S_IDLE")
        m = self.csr()
        for lhs, rhs, nb, line, conds in V.assigns_in(s):
            if V.base_name(lhs) == "cur_node_r":
                if rhs[0] == "num":
                    return ("const", rhs[2]), self.where(m, line)
                return ("expr", V.fmt(rhs)), self.where(m, line)
        raise Missing("eits_p10_csr.v: S_IDLE does not assign cur_node_r")

    def dep_fault_present(self):
        """True when the DEP/DEP2 states can raise cause 0x05 (a dependency that never completes)."""
        m = self.csr()
        found = []
        for st in ("S_DEP", "S_DEP2"):
            try:
                s = self.fsm_item(st)
            except Missing:
                continue
            for lhs, rhs, nb, line, conds in V.assigns_in(s):
                if V.base_name(lhs) == "fault_info_r" and 5 in self._lits(rhs):
                    found.append(self.where(m, line))
        return bool(found), (found[0] if found else self.where(m, m.line))

    def emitted_causes(self):
        """{cause code: [where]} - causes driven onto fault-code style signals in rtl_p10/*.v.

        Sources: literals assigned to *fault_code / fault_cause / ext_fault_code* signals and the
        cause member (bits [7:0]) of the 4-member fault_info_r records of eits_p10_csr.v."""
        out = {}
        for f in sorted(glob.glob(os.path.join(self.dir, "eits_*.v"))):
            for m in V.parse_file(f).values():
                for lhs, rhs, nb, line, conds in V.all_assigns(m):
                    n = V.base_name(lhs) or ""
                    if re.search(r"fault_code|fault_cause|ext_fault|cause_r", n):
                        for lit in self._lits(rhs):
                            if 0 < lit < 0x10:
                                out.setdefault(lit, []).append("%s:%d" % (BASE(f), line))
                    if n == "fault_info_r" and rhs[0] == "cat":
                        try:
                            lay = V.cat_layout(rhs, m)
                        except Missing:
                            continue
                        for l, mm, a in lay:
                            if l == 0:
                                for lit in self._lits(a):
                                    if 0 < lit < 0x10:
                                        out.setdefault(lit, []).append("%s:%d" % (BASE(f), line))
                if m.name == "eits_p10_record_loader":
                    for lhs, rhs, line in m.assigns:
                        if V.base_name(lhs) == "fault_code":
                            for lit in self._lits(rhs):
                                out.setdefault(lit, []).append("%s:%d" % (BASE(f), line))
        return out

    # ------------------------------------------------------------------ head record (output_drain)
    def _find_beat(self, magic, preferred):
        """(layout, module, where) of the first concatenation in rtl_p10/*.v that carries `magic` as a
        32-bit literal in its low word and is at least 224 bits wide (the record's header beat).  The
        preferred file is tried first; any other module is accepted so a move/rename keeps working."""
        files = [os.path.join(self.dir, preferred)] + [f for f in sorted(glob.glob(os.path.join(self.dir, "eits_*.v")))
                                                       if os.path.basename(f) != preferred]
        for f in files:
            if not os.path.exists(f):
                continue
            for m in V.parse_file(f).values():
                cands = [(rhs, line) for lhs, rhs, line in m.assigns]
                cands += [(rhs, line) for lhs, rhs, nb, line, c in V.all_assigns(m)]
                for rhs, line in cands:
                    if rhs[0] != "cat":
                        continue
                    try:
                        lay = V.cat_layout(rhs, m)
                    except Missing:
                        continue
                    if lay and lay[-1][1] >= 223 and lay[0][2][0] == "num" and lay[0][2][2] == magic and lay[0][1] == 31:
                        return lay, m, self.where(m, line)
        raise Missing("no header-beat concatenation with magic 0x%08X found in rtl_p10/*.v" % magic)

    def head_layout(self):
        """Byte layout of the head record's 256-bit header beat (concatenation carrying 'EHDR')."""
        pref = "eits_p10_head_writer.v" if os.path.exists(os.path.join(self.dir, "eits_p10_head_writer.v")) else "eits_p10_output_drain.v"
        return self._find_beat(0x45484452, pref)

    def drain_facts(self):
        hw_path = os.path.join(self.dir, "eits_p10_head_writer.v")
        if os.path.exists(hw_path):
            m = self.mod("eits_p10_head_writer.v")
            f = {"where": self.where(m, m.line), "ring_size": m.params.get("RING_SIZE")}
            f["max_payload"] = m.params.get("MAX_PAYLOAD")
            f["requires_mult32"] = False
            f["fault_when_full"] = False
            has_crc_m = "CRC_M" in m.params and m.params["CRC_M"] is not None
            init = [rhs for lhs, rhs, nb, line, c in V.all_assigns(m)
                    if "crc" in (V.base_name(lhs) or "") and rhs[0] == "num" and rhs[2] == 0xFFFFFFFF]
            f["crc_poly"] = 0xEDB88320 if has_crc_m else None
            f["crc_init"] = 0xFFFFFFFF if init else None
            return f
        m = self.mod("eits_p10_output_drain.v")
        f = {"where": self.where(m, m.line), "ring_size": m.params.get("RING_SIZE")}
        lim, mult32, ring_fault = None, False, False
        env = m.env()

        def cmp_limits(a):
            """('>' , head_byte_len, rhs) comparisons inside an expression -> upper limit values."""
            found = []
            if a[0] == "bin" and a[1] == ">" and V.ids(a[2]) == {"head_byte_len"}:
                try:
                    found.append(V.ceval(a[3], env))
                except Missing:
                    pass
            for ch in a[1:]:
                if isinstance(ch, tuple) and ch and isinstance(ch[0], str):
                    found.extend(cmp_limits(ch))
                elif isinstance(ch, list):
                    for x in ch:
                        if isinstance(x, tuple):
                            found.extend(cmp_limits(x))
            return found
        for lhs, rhs, nb, line, conds in V.all_assigns(m):
            if V.base_name(lhs) != "fault_code":
                continue
            for c in conds:
                if c[0] != "if":
                    continue
                ctext = V.fmt(c[1])
                for v in cmp_limits(c[1]):
                    lim = v
                if "head_byte_len[4:0]" in ctext:
                    mult32 = True
                if "free_bytes" in ctext:
                    ring_fault = True
        f["max_payload"] = lim
        f["requires_mult32"] = mult32
        f["fault_when_full"] = ring_fault
        # CRC-32: reflected polynomial and all-ones init, wherever they are written (function, localparam, table)
        lits = set()
        for l, r, ln in m.assigns:
            lits.update(self._lits(r))
        for l, r, nb, ln, c in V.all_assigns(m):
            lits.update(self._lits(r))
        lits.update(v for v in m.params.values() if v is not None)
        fn = " ".join(m.funcs.get(k, "") for k in m.funcs if not k.endswith("#line")).replace(" ", "").replace("_", "")
        f["crc_poly"] = 0xEDB88320 if (0xEDB88320 in lits or re.search(r"32'hEDB88320", fn, re.I)) else None
        init = [rhs for lhs, rhs, nb, line, c in V.all_assigns(m)
                if "crc" in (V.base_name(lhs) or "") and rhs[0] == "num" and rhs[2] == 0xFFFFFFFF]
        f["crc_init"] = 0xFFFFFFFF if init else None
        return f

    def engine_head(self):
        """What eits_engine_top_full feeds to the drain's head ports: {key: (rhs text, where, ast, signal)}
        for keys h, w, c, frame, len, ...  The driving signal of each drain head port is found through the
        instance connections (so renamed internal signals keep working); od_head_* names are the fallback.
        The signal name is returned too: a wire called tile_h_w carries its meaning in the name."""
        m = self.mod("eits_engine_top_full.v")
        ports = {"h": "head_h", "w": "head_w", "c": "head_c", "frame": "head_frame_id", "len": "head_byte_len",
                 "model": "head_model", "node": "head_node_id", "flags": "head_flags", "dtype": "head_dtype"}
        conn = {}
        for inst in m.insts:
            if inst.mtype == "eits_p10_output_drain":
                for p, e in inst.conns:
                    if p and e is not None:
                        conn[p] = e
        out = {}
        for key, port in ports.items():
            e = conn.get(port)
            sig = V.base_name(e) if e is not None else None
            if sig is None and key in ("h", "w", "frame"):
                sig = "od_head_" + key
            if sig is None:
                continue
            for lhs, rhs, nb, line, conds in V.all_assigns(m):
                if V.base_name(lhs) != sig:
                    continue
                if rhs[0] == "num" and rhs[2] == 0 and key in out:
                    continue          # the reset branch
                out[key] = (V.fmt(rhs), self.where(m, line), rhs, sig)
            if key not in out and e is not None:
                out[key] = (V.fmt(e), self.where(m, m.line), e, sig or "")   # driven by a wire/expression directly
        if ("h" not in out or "w" not in out) and os.path.exists(os.path.join(self.dir, "eits_p10_node_exec.v")):
            nx = self.mod("eits_p10_node_exec.v", "eits_p10_node_exec")
            nx_map = {"h": "tw_H", "w": "tw_W", "c": "tw_C", "frame": "tw_frame_id",
                      "model": "tw_model", "node": "tw_node", "flags": "tw_hflags"}
            for key, sig in nx_map.items():
                for lhs, rhs, line in nx.assigns:
                    if V.base_name(lhs) == sig:
                        out[key] = (V.fmt(rhs), self.where(nx, line), rhs, sig)
        if "h" not in out or "w" not in out:
            raise Missing("eits_engine_top_full.v: the drain's head_h/head_w drivers were not found")
        return out

    def spool_in_top(self):
        """(True|False, why): is eits_p10_event_spool reachable from the P10 SoC top?

        With no eits_soc_top_p10.v the spool cannot be shown to have left the top (CR-P0-13 pending)."""
        top = self.top_p10()
        if top is None:
            return True, "no src/rtl_soc/eits_soc_top_p10.v yet"
        mods = V.parse_file(top)
        if "eits_soc_top_p10" not in mods:
            return True, "eits_soc_top_p10.v does not define module eits_soc_top_p10"
        r = self.reachable("eits_soc_top_p10", "eits_p10_event_spool")
        # only files that can instantiate a P10 block matter (rtl_p10, rtl_soc); canonical files cannot
        names = set(BASE(f) for d in (self.dir, self.soc_dir) for f in glob.glob(os.path.join(d, "*.v")))
        bad = [e for e in self.graph_errors if e.split(":", 1)[0] in names]
        if not r and bad:
            return True, "instantiation graph incomplete (%s)" % bad[0][:80]
        return r, "reachable from eits_soc_top_p10" if r else "not instantiated below eits_soc_top_p10"

    # ------------------------------------------------------------------ event spool
    def event_layout(self):
        """Byte layout of the event header beat (concatenation carrying 'EITS')."""
        return self._find_beat(0x53544945, "eits_p10_event_spool.v")

    def event_facts(self):
        m = self.mod("eits_p10_event_spool.v")
        f = {"where": self.where(m, m.line), "ring_size": m.params.get("RING_SIZE")}
        fn = m.funcs.get("crc16_byte", "").replace(" ", "")
        f["crc_poly"] = 0x1021 if re.search(r"16'h1021", fn, re.I) else None
        f["msb_first"] = bool(re.search(r"x\[15\]\^y\[7\]", fn)) and "x<<1" in fn
        init = [rhs for lhs, rhs, nb, line, c in V.all_assigns(m)
                if V.base_name(lhs) == "crc_r" and rhs[0] == "num"]
        f["crc_init"] = init[0][2] if init else None
        # coverage: last index processed in state E_CRC
        last = None
        for stmt, _ in m.always:
            for node, c in V.walk_stmts(stmt):
                if node[0] == "case" and node[2] == ("id", "state"):
                    for labels, s in node[3]:
                        if labels and labels[0] == ("id", "E_CRC"):
                            for n2, c2 in V.walk_stmts(s):
                                if n2[0] == "if" and n2[1][0] == "bin" and n2[1][1] == "==" and \
                                   n2[1][2] == ("id", "crc_idx") and n2[1][3][0] == "num":
                                    last = n2[1][3][2]
        f["crc_last_index"] = last
        # source of the CRC'd bytes
        f["crc_src_bits"] = None
        s = m.sym("hdr30")
        if s is not None:
            f["crc_src_bits"] = s.width
        # length range & beat formula
        rng = None
        for lhs, rhs, nb, line, conds in V.all_assigns(m):
            if V.base_name(lhs) == "fault_code":
                for c in conds:
                    if c[0] == "if" and "ev_len" in V.fmt(c[1]):
                        mm = re.findall(r"ev_len (<|>) 16'd(\d+)", V.fmt(c[1]))
                        if mm:
                            rng = {op: int(n) for op, n in mm}
        f["len_range"] = (rng.get("<"), rng.get(">")) if rng else None
        bt = [rhs for lhs, rhs, line in m.assigns if V.base_name(lhs) == "ev_beats16"]
        f["beats_expr"] = V.fmt(bt[0]) if bt else None
        # ack/pointer policy: monotonic pointers (unmasked difference) and byte-count ack
        ub = [rhs for lhs, rhs, line in m.assigns if V.base_name(lhs) == "used_bytes"]
        f["used_bytes"] = V.fmt(ub[0]) if ub else None
        f["ack_by_bytes"] = any(p[0] == "ack_len" for p in m.ports)
        return f

    # ------------------------------------------------------------------ traffic
    def traffic(self):
        """Lamp codes and state numbers of eits_p10_traffic, derived from its case table."""
        m = self.mod("eits_p10_traffic.v")
        env = m.env()
        for lhs, rhs, line in m.assigns:
            n = V.base_name(lhs)
            if n and n not in env and rhs[0] == "num" and rhs[2] is not None:
                env[n] = rhs[2]
        states = {k: v for k, v in m.params.items() if re.match(r"(T|S|ST)_[A-Z]", k) and v is not None}
        if not states:
            raise Missing("eits_p10_traffic.v: no T_*/S_*/ST_* state localparams")
        table = None
        pre_ns = pre_ew = None
        for stmt, _ in m.always:
            p_ns = p_ew = None
            for node, c in V.walk_stmts(stmt):
                if node[0] == "asg" and not c:
                    n = V.base_name(node[1])
                    try:
                        v = V.ceval(node[2], env)
                        if n == "lamp_ns":
                            p_ns = v
                        elif n == "lamp_ew":
                            p_ew = v
                    except Missing:
                        pass
                if node[0] == "case" and node[2][0] == "id":
                    first = node[3][0][1]
                    if any(V.base_name(l) in ("lamp_ns", "lamp_ew") for l, r, nb, ln, cc in V.assigns_in(first)):
                        table = node
                        pre_ns, pre_ew = p_ns, p_ew
        if table is None:
            raise Missing("eits_p10_traffic.v: no combinational case(st) driving the lamps")
        lamps = {}
        def_ns, def_ew = pre_ns, pre_ew
        for labels, s in table[3]:
            ns, ew = pre_ns, pre_ew
            for lhs, rhs, nb, line, c in V.assigns_in(s):
                n = V.base_name(lhs)
                try:
                    v = V.ceval(rhs, env)
                except Missing:
                    raise Missing("eits_p10_traffic.v: lamp value is not constant")
                if n == "lamp_ns":
                    ns = v
                elif n == "lamp_ew":
                    ew = v
            if labels is None:
                def_ns, def_ew = ns, ew
                continue
            for lbl in labels:
                nm = lbl[1]
                lamps[nm] = (ns, ew, table[-1])
        for st_name in states:
            if st_name not in lamps and (def_ns is not None or def_ew is not None):
                lamps[st_name] = (def_ns, def_ew, table[-1])
        def find(rx):
            hit = [k for k in lamps if re.search(rx, k)]
            if not hit:
                raise Missing("eits_p10_traffic.v: no state matching /%s/ in the lamp table" % rx)
            return hit[0]
        green = lamps[find(r"GREEN.*NS|NS.*GREEN")][0]
        yellow = lamps[find(r"YELLOW.*NS|NS.*YELLOW")][0]
        red = lamps[find(r"(ALL.?RED|ARED|RED).*NS|NS.*(ALL.?RED|ARED|RED)")][0]
        conflicts = [s for s, (ns, ew, _) in lamps.items()
                     if ns is not None and ew is not None and ns != red and ew != red]
        return {"states": states, "lamps": lamps, "green": green, "yellow": yellow, "red": red,
                "conflicts": conflicts, "where": self.where(m, m.line)}

    # ------------------------------------------------------------------ DMA descriptor (eits_p10_dma.v)
    def dma(self):
        m = self.mod("eits_p10_dma.v")
        f = {"where": self.where(m, m.line)}
        pos = {}
        for lhs, rhs, line in m.assigns:
            n = V.base_name(lhs)
            if n in ("q_addr", "q_len", "q_flags", "q_next") and rhs[0] == "sel" and rhs[1] == ("id", "desc_q"):
                pos[n] = (m.ceval(rhs[2]), m.ceval(rhs[3]))
        if len(pos) != 4:
            for lhs, rhs, line in m.assigns:
                n = V.base_name(lhs)
                if n in ("q2_addr", "q2_len", "q2_flags", "q2_next") and rhs[0] == "sel" and rhs[1] == ("id", "desc_q2"):
                    pos["q_" + n[3:]] = (m.ceval(rhs[2]), m.ceval(rhs[3]))
        if len(pos) != 4:
            raise Missing("eits_p10_dma.v: q_addr/q_len/q_flags/q_next slices not all found")
        f["pos"] = pos
        # which flag bits does the FSM look at?
        used = set()
        for lhs, rhs, nb, line, conds in V.all_assigns(m):
            for expr in [rhs] + [c[1] for c in conds if c[0] == "if"]:
                used |= self._flag_bits(expr)
        for lhs, rhs, line in m.assigns:
            used |= self._flag_bits(rhs)
        f["flag_bits_used"] = sorted(used)
        roles = {}
        asg = {V.base_name(l): r for l, r, ln in m.assigns}
        for sig, role in (("q_dir_ok", "write"), ("q2_ok", "write"), ("q3_ok", "write"),
                          ("q_last", "last"), ("q2_last", "last"), ("q3_last", "last")):
            if sig in asg:
                for b in self._flag_bits(asg[sig]):
                    roles[b] = role
        for lhs, rhs, nb, line, conds in V.all_assigns(m):
            if V.base_name(lhs) == "irq_done_r" and rhs[0] == "num" and rhs[2] == 1:
                for c in conds:
                    if c[0] == "if":
                        for b in self._flag_bits(c[1]):
                            roles[b] = "irq"
        f["flag_roles"] = roles
        txt = {V.base_name(l): V.fmt(r) for l, r, ln in m.assigns}
        qok = txt.get("q_ok") or txt.get("q2_ok", "")
        qlast = txt.get("q_last") or txt.get("q2_last", "")
        f["align_check"] = ("q_addr[4:0] == 5'd0" in qok) or ("q2_addr[4:0] == 5'd0" in qok)
        f["len_nonzero"] = ("q_len != 16'd0" in qok) or ("q2_len != 16'd0" in qok)
        f["next_end"] = ("q_next == 8'hFF" in qlast) or ("q2_next == 8'hFF" in qlast)
        s = m.sym("desc_mem")
        f["entries"] = (abs(s.dims[0][0] - s.dims[0][1]) + 1) if s is not None and s.dims else None
        f["timeout"] = m.params.get("TIMEOUT")
        return f

    @staticmethod
    def _flag_bits(expr):
        out = set()

        def walk(a):
            if a[0] == "idx" and a[1][0] == "id" and re.match(r"(q|q\d|ch\d)_flags$", a[1][1]) and a[2][0] == "num":
                out.add(a[2][2])
            for ch in a[1:]:
                if isinstance(ch, tuple) and ch and isinstance(ch[0], str):
                    walk(ch)
                elif isinstance(ch, list):
                    for x in ch:
                        if isinstance(x, tuple):
                            walk(x)
        walk(expr)
        return out

    # ------------------------------------------------------------------ AHB64 bridge
    def ahb(self):
        m = self.mod("eits_p10_ahb64_bridge.v")
        fmt_ok = None
        for lhs, rhs, line in m.assigns:          # the legality term: any assign over hsize and haddr
            if {"hsize", "haddr"} <= V.ids(rhs) and V.base_name(lhs) not in ("hrdata",):
                fmt_ok = (rhs, line)
                break
        if fmt_ok is None:
            raise Missing("eits_p10_ahb64_bridge.v: no assign combining hsize and haddr (access legality)")
        accepted = []

        def clauses(a):
            if a[0] == "bin" and a[1] == "||":
                return clauses(a[2]) + clauses(a[3])
            return [a]

        def conj(a):
            if a[0] == "bin" and a[1] == "&&":
                return conj(a[2]) + conj(a[3])
            return [a]

        for cl in clauses(fmt_ok[0]):
            size = align_bits = None
            for t in conj(cl):
                if t[0] == "bin" and t[1] == "==":
                    if t[2] == ("id", "hsize") and t[3][0] == "num":
                        size = 8 << t[3][2]
                    elif t[2][0] == "sel" and t[2][1] == ("id", "haddr") and t[3][0] == "num":
                        align_bits = m.ceval(t[2][2]) + 1
            if size is not None:
                accepted.append((size, align_bits))
        return {"accepted": sorted(accepted), "timeout": m.params.get("TIMEOUT"),
                "where": self.where(m, fmt_ok[1])}

    # ------------------------------------------------------------------ DDR arbiter native UI
    def native_ui(self):
        """Native-UI command code and address unit of the arbiter output (eits_p10_ddr_arb.v).

        mi_cmd must be a function of exactly one non-constant signal (the write flag, any name, either
        polarity); mi_addr must be a concatenation made of one direct slice of a byte-address signal
        plus constant padding.  Anything else is Undecidable (simulation, VM-02b, covers it)."""
        from icd_common import Undecidable
        m = self.mod("eits_p10_ddr_arb.v")
        cmd = addr = None
        for lhs, rhs, nb, line, conds in V.all_assigns(m):
            n = V.base_name(lhs)
            if any(V.fmt(c[1]) == "!rst_n" and c[2] for c in conds if c[0] == "if"):
                continue
            if n == "mi_cmd" and rhs[0] != "num":
                cmd = (rhs, line)
            if n == "mi_addr" and rhs[0] != "num":
                addr = (rhs, line)
        if cmd is None or addr is None:
            raise Missing("eits_p10_ddr_arb.v: mi_cmd/mi_addr driving assignments not found")
        out = {"where": self.where(m, cmd[1]), "where_addr": self.where(m, addr[1])}
        flags = sorted(n for n in V.ids(cmd[0]) if n not in m.params)
        if len(flags) != 1:
            raise Undecidable("mi_cmd depends on %s, not on a single write flag: needs simulation (VM-02b/c)" % flags)
        flag = flags[0]

        def evalcat(a, v):
            if a[0] == "cat":
                val = pos = 0
                for it in reversed(a[1]):
                    w = m.width(it) or 1
                    val |= (evalcat(it, v) & ((1 << w) - 1)) << pos
                    pos += w
                return val
            if a[0] == "un" and a[1] == "~":
                w = m.width(a[2]) or 1
                return (~evalcat(a[2], v)) & ((1 << w) - 1)
            if a[0] == "id" and a[1] == flag:
                return v
            return V.ceval(a, m.env())
        try:
            wr, rd = evalcat(cmd[0], 1), evalcat(cmd[0], 0)
        except Missing as e:
            raise Undecidable("mi_cmd expression not evaluable (%s): needs simulation (VM-02b/c)" % e)
        if not re.search(r"wr", flag):
            raise Undecidable("mi_cmd flag %s is not recognisable as a write flag: needs simulation (VM-02b/c)" % flag)
        out["cmd_write"], out["cmd_read"] = wr, rd
        out["flag"] = flag
        lay = V.cat_layout(addr[0], m) if addr[0][0] == "cat" else [(0, (m.width(addr[0]) or 1) - 1, addr[0])]
        shifts = set()
        for lsb, msb, a in lay:
            if a[0] == "num":
                continue
            if a[0] == "sel" and a[1][0] == "id":
                shifts.add(m.ceval(a[3]) - lsb)
            else:
                raise Undecidable("mi_addr is driven by %s, not a direct slice of the byte address: "
                                  "needs simulation (VM-02b/c)" % V.fmt(a))
        if len(shifts) != 1:
            raise Undecidable("mi_addr slices disagree: needs simulation (VM-02b/c)")
        out["addr_shift"] = shifts.pop()
        return out

    # ------------------------------------------------------------------ PRE_* block (eits_p10_preprocess.v)
    def pre(self):
        m = self.mod("eits_p10_preprocess.v")
        rd = wr = None
        for node, conds, table, default in V.case_tables(m, "paddr"):
            first = next(iter(table.values()), None)
            if first is None:
                continue
            if first[0] == "asg" and V.base_name(first[1]) == "prdata":
                rd = (table, node)
            else:
                wr = (table, node)
        if rd is None or wr is None:
            raise Missing("eits_p10_preprocess.v: APB read/write case(paddr) not found")
        return m, rd, wr

    def pre_status_layouts(self):
        m, rd, wr = self.pre()
        out = {}
        for off in (0x40, 0x44):
            if off not in rd[0]:
                raise Missing("eits_p10_preprocess.v: no read entry 0x%02X" % off)
            ast = rd[0][off][2]
            out[off] = (V.cat_layout(ast, m), self.where(m, rd[0][off][4]))
        return out

    def pre_ctrl_bits(self):
        """Bit positions of cfg_ctrl that the block uses: START (write bit 0), MODEL, DST_ARENA."""
        m, rd, wr = self.pre()
        used = set()

        def walk(a):
            if a[0] in ("idx", "sel") and a[1] == ("id", "cfg_ctrl"):
                hi = m.ceval(a[2])
                lo = m.ceval(a[3]) if a[0] == "sel" else hi
                used.add((hi, lo))
            for ch in a[1:]:
                if isinstance(ch, tuple) and ch and isinstance(ch[0], str):
                    walk(ch)
                elif isinstance(ch, list):
                    for x in ch:
                        if isinstance(x, tuple):
                            walk(x)
        for lhs, rhs, nb, line, conds in V.all_assigns(m):
            if V.base_name(lhs) in ("cfg_ctrl",):
                continue
            walk(rhs)
            for c in conds:
                if c[0] == "if":
                    walk(c[1])
        for lhs, rhs, line in m.assigns:
            walk(rhs)
        start = None
        w = wr[0].get(0x00)
        if w is not None:
            for lhs, rhs, nb, line, conds in V.assigns_in(w):
                if V.base_name(lhs) == "start_req":
                    for c in conds:
                        if c[0] == "if":
                            for hi, lo in self._sels(c[1], "pwdata", m):
                                start = hi
        return {"used": sorted(used), "start_bit": start, "where": self.where(m, m.line)}

    @staticmethod
    def _sels(ast, name, m):
        res = []

        def walk(a):
            if a[0] in ("idx", "sel") and a[1] == ("id", name):
                hi = m.ceval(a[2])
                lo = m.ceval(a[3]) if a[0] == "sel" else hi
                res.append((hi, lo))
            for ch in a[1:]:
                if isinstance(ch, tuple) and ch and isinstance(ch[0], str):
                    walk(ch)
                elif isinstance(ch, list):
                    for x in ch:
                        if isinstance(x, tuple):
                            walk(x)
        walk(ast)
        return res

    def pre_homo_reset(self):
        m, rd, wr = self.pre()
        out = {}
        for lhs, rhs, nb, line, conds in V.all_assigns(m):
            if lhs[0] == "idx" and lhs[1] == ("id", "cfg_homo") and rhs[0] == "num" and \
               any(V.fmt(c[1]) == "!rst_n" for c in conds):
                try:
                    out[m.ceval(lhs[2])] = rhs[2]
                except Missing:
                    pass
        return out

    # ------------------------------------------------------------------ DDR-size parameters
    def param_default(self, fname, module, name):
        m = self.mod(fname, module)
        if name not in m.params or m.params[name] is None:
            raise Missing("%s: parameter %s not constant" % (fname, name))
        return m.params[name], self.where(m, m.line)

    # ------------------------------------------------------------------ instantiation graph
    def graph(self):
        """{module: {instantiated module}} over rtl_p10, rtl_soc and rtl_canonical, plus defining file."""
        if self._graph is not None:
            return self._graph
        g, where = {}, {}
        self.graph_errors = []
        for d in (self.dir, self.soc_dir, self.canon_dir):
            for f in sorted(glob.glob(os.path.join(d, "*.v"))):
                try:
                    mods = V.parse_file(f)
                except Missing as e:
                    self.graph_errors.append("%s: %s" % (BASE(f), e))
                    continue
                for name, m in mods.items():
                    g[name] = set(i.mtype for i in m.insts)
                    where[name] = f
        self._graph = (g, where)
        return self._graph

    def top_p10(self):
        p = os.path.join(self.soc_dir, "eits_soc_top_p10.v")
        return p if os.path.exists(p) else None

    def reachable(self, top, target):
        g, _ = self.graph()
        seen, stack = set(), [top]
        while stack:
            n = stack.pop()
            if n in seen:
                continue
            seen.add(n)
            stack.extend(g.get(n, ()))
        return target in seen
