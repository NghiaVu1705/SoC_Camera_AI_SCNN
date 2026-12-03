"""icd_fw.py - ICD facts extracted from the firmware sources (firmware/target/ae350_smoke).

Three extraction methods, used together:
  * static    - #define macros of src/*.h are evaluated (C constant expressions, recursive),
                enums/structs are parsed, and the bodies of the functions that implement the
                ICD (event CRC, head pack/validate, spool write, DDR primitives) are matched
                against explicit patterns;
  * executed  - small host programs (built with the host cc from the *real* firmware .c files,
                -DHOST_TEST, one executable per feature so one API change breaks only its
                own checks) print CRC values, header bytes, spool bytes and DMA words that the
                checker compares with the Spec and RTL models;
  * generated - tools/gen_p10_program.py is run into a scratch directory and the descriptor/
                parameter sections of the produced bundle are decoded with the Spec D.1/D.2
                field positions.

Limits: the static patterns recognise the shapes used today (put_u32/wr32 stores, memcpy of
the event/spool path, byte-pointer loops in mem.c).  A re-written implementation that no longer
matches a pattern makes the dependent check say 'pattern not found' (FAIL), never PASS; the
executed checks do not depend on source shape and are decisive where both exist.
The DDR-access rule (ICD-197/242) reads mem.c as compiled with EITS_P10_FW and follows if/else and
early-return dispatch (icd_cflow.py): a byte/halfword helper may be reached only when every pointer
operand it receives is proven outside the DDR window.  It is conservative (a wrapper that calls a
byte helper counts as one) and does not look inside the word-granular eits_p10_ddr_* helpers
(their 32/64-bit behaviour is the job of the firmware unit test with the modelled AHB64 bridge).
"""
import atexit
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

from icd_common import Blocked, Missing

sys.dont_write_bytecode = True

BASE = os.path.basename

MEM_PRIMS = ("memset", "memcpy", "memmove", "memcmp")


# ----------------------------------------------------------------------------- C text helpers


def strip_c_comments(text):
    def rep(m):
        if m.group(1):
            return m.group(1)
        return re.sub(r"[^\n]", " ", m.group(0))
    return re.sub(r'("(?:\\.|[^"\\])*")|(//[^\n]*)|(/\*.*?\*/)', rep, text, flags=re.S)


class Macro(object):
    __slots__ = ("name", "expr", "value", "line", "file")

    def __init__(self, name, expr, line, file):
        self.name, self.expr, self.value, self.line, self.file = name, expr, None, line, file


def _c2py(expr):
    e = re.sub(r"\(\s*(?:u?int(?:8|16|32|64)_t|unsigned(?:\s+int)?|int|size_t|uintptr_t)\s*\)", "", expr)
    e = re.sub(r"\b(0[xX][0-9a-fA-F]+|\d+)[uUlL]+\b", r"\1", e)
    return e


class CMacros(object):
    """Macro table over a set of headers."""

    def __init__(self, paths):
        self.m = {}
        for p in paths:
            self._read(p)

    def _read(self, path):
        raw = open(path, encoding="utf-8", errors="replace").read()
        text = strip_c_comments(raw)
        # join backslash continuations, keeping the first line number
        lines = text.split("\n")
        i = 0
        while i < len(lines):
            ln = lines[i]
            start = i + 1
            while ln.rstrip().endswith("\\") and i + 1 < len(lines):
                i += 1
                ln = ln.rstrip()[:-1] + " " + lines[i]
            i += 1
            m = re.match(r"\s*#\s*define\s+([A-Za-z_]\w*)(\([^)]*\))?\s*(.*)$", ln)
            if m and not m.group(2):
                self.m[m.group(1)] = Macro(m.group(1), m.group(3).strip(), start, BASE(path))

    def get(self, name, _stack=()):
        mac = self.m.get(name)
        if mac is None:
            raise Missing("firmware macro %s not defined" % name)
        if mac.value is not None:
            return mac.value
        if name in _stack:
            raise Missing("macro cycle at %s" % name)
        expr = _c2py(mac.expr)

        def sub(mo):
            n = mo.group(0)
            if n in ("sizeof",):
                raise Missing("sizeof in macro %s" % name)
            return str(self.get(n, _stack + (name,)))
        expr2 = re.sub(r"\b[A-Za-z_]\w*\b", sub, expr)
        if not re.match(r"^[0-9xXa-fA-F_ ()<>|&^~+\-*/%]*$", expr2):
            raise Missing("macro %s: unsupported expression %r" % (name, mac.expr))
        try:
            mac.value = int(eval(expr2, {"__builtins__": {}}, {}))
        except Exception:
            raise Missing("macro %s: cannot evaluate %r" % (name, mac.expr))
        return mac.value

    def has(self, name):
        return name in self.m

    def where(self, name):
        mac = self.m.get(name)
        return "%s:%d" % (mac.file, mac.line) if mac else ""

    def find(self, pattern):
        rx = re.compile(pattern)
        return sorted(n for n in self.m if rx.search(n))


def bits_of_flag(v):
    """(1<<n) -> n, else None."""
    return v.bit_length() - 1 if v > 0 and v & (v - 1) == 0 else None


def bits_of_mask(v):
    """Contiguous mask -> (msb, lsb) else None."""
    if v <= 0:
        return None
    lsb = (v & -v).bit_length() - 1
    top = v.bit_length() - 1
    if v == ((1 << (top + 1)) - 1) & ~((1 << lsb) - 1):
        return top, lsb
    return None


# ----------------------------------------------------------------------------- the firmware


class Fw(object):
    def __init__(self, fpga_root, spec_for_harness=None):
        self.root = os.path.join(fpga_root, "firmware", "target", "ae350_smoke")
        self.fpga = fpga_root
        self.src = os.path.join(self.root, "src")
        self.tools = os.path.join(self.root, "tools")
        if not os.path.isdir(self.src):
            raise Missing("firmware source dir %s not found" % self.src)
        self._macros = None
        self._tmp = None
        self._built = {}
        self._bundle = None

    # -- paths / text
    def path(self, name):
        p = os.path.join(self.src, name)
        if not os.path.exists(p):
            raise Missing("firmware file %s not found" % name)
        return p

    def text(self, name):
        return open(self.path(name), encoding="utf-8", errors="replace").read()

    def ctext(self, name):
        return strip_c_comments(self.text(name))

    @property
    def macros(self):
        if self._macros is None:
            self._macros = CMacros(sorted(glob.glob(os.path.join(self.src, "*.h"))))
        return self._macros

    def mac(self, name):
        return self.macros.get(name)

    def mac_where(self, name):
        return self.macros.where(name)

    # -- field lookup through macros
    def field(self, flag=None, mask=None, shift=None):
        """Bits of a field from a flag macro, or a MASK (+SHIFT) macro pair.  First name that exists wins."""
        for cand in _aslist(flag):
            if self.macros.has(cand):
                n = bits_of_flag(self.mac(cand))
                if n is None:
                    raise Missing("%s is not a single-bit flag" % cand)
                return n, n, self.mac_where(cand)
        for cand in _aslist(mask):
            if self.macros.has(cand):
                v = self.mac(cand)
                bm = bits_of_mask(v)
                if bm is None:
                    raise Missing("%s is not a contiguous mask" % cand)
                return bm[0], bm[1], self.mac_where(cand)
        raise Missing("firmware defines none of %s" % ", ".join(_aslist(flag) + _aslist(mask)))

    # -- function bodies
    def func_body(self, fname, func):
        text = self.ctext(fname)
        m = re.search(r"(?:^|\n)[\w \t\*]*\b%s\s*\([^;{]*\)\s*\{" % re.escape(func), text)
        if not m:
            raise Missing("%s: function %s not found" % (fname, func))
        i = m.end() - 1
        depth = 0
        for j in range(i, len(text)):
            if text[j] == "{":
                depth += 1
            elif text[j] == "}":
                depth -= 1
                if depth == 0:
                    line = text.count("\n", 0, m.start() + 1) + 1
                    return text[i:j + 1], line
        raise Missing("%s: unbalanced braces in %s" % (fname, func))

    def enum(self, fname, typedef_name):
        text = self.ctext(fname)
        m = re.search(r"typedef\s+enum\s*\{([^{}]*)\}\s*%s\s*;" % re.escape(typedef_name), text, re.S)
        if not m:
            raise Missing("%s: enum %s not found" % (fname, typedef_name))
        out, nxt = {}, 0
        for item in m.group(1).split(","):
            item = item.strip()
            if not item:
                continue
            mm = re.match(r"([A-Za-z_]\w*)\s*(?:=\s*(.+))?$", item, re.S)
            if not mm:
                raise Missing("%s: bad enum item %r" % (fname, item))
            if mm.group(2):
                expr = _c2py(mm.group(2).strip())
                expr = re.sub(r"\b[A-Za-z_]\w*\b", lambda x: str(self.mac(x.group(0))) if self.macros.has(x.group(0))
                              else str(out[x.group(0)]), expr)
                nxt = int(eval(expr, {"__builtins__": {}}, {}))
            out[mm.group(1)] = nxt
            nxt += 1
        line = text.count("\n", 0, m.start()) + 1
        return out, "%s:%d" % (fname, line)

    def struct_fields(self, fname, typedef_name):
        """[(type, name)] of a typedef struct (array dims dropped from the name)."""
        text = self.ctext(fname)
        m = re.search(r"typedef\s+struct\s*\{([^{}]*)\}\s*%s\s*;" % re.escape(typedef_name), text, re.S)
        if not m:
            raise Missing("%s: struct %s not found" % (fname, typedef_name))
        out = []
        for st in m.group(1).split(";"):
            st = " ".join(st.split())
            mm = re.match(r"((?:const )?[A-Za-z_]\w*(?: \*)?)\s+\**([A-Za-z_]\w*)(?:\[[^\]]*\])?$", st)
            if mm:
                out.append((mm.group(1), mm.group(2)))
        return out, "%s:%d" % (fname, text.count("\n", 0, m.start()) + 1)

    # ------------------------------------------------------------------ static: event header CRC
    def event_crc_static(self):
        body, line = self.func_body("eits_event.c", "eits_event_header_crc")
        args = call_args(body, "eits_crc16_ccitt")
        if not args or len(args) != 2:
            raise Missing("eits_event.c: eits_crc16_ccitt call not found in eits_event_header_crc")
        arg, n = args[0], args[1]
        length = None
        sm = re.match(r"sizeof\s*\(\s*(\w+)\s*\)$", n)
        if sm:
            dm = re.search(r"uint8_t\s+%s\s*\[\s*([^\]]+)\]" % re.escape(sm.group(1)), body)
            if dm:
                length = self._cexpr(dm.group(1))
        else:
            length = self._cexpr(n)
        zeroed = sorted(int(x) for x in re.findall(r"%s\s*\[\s*(\d+)\s*\]\s*=\s*0u?\s*;" % re.escape(arg), body))
        return {"len": length, "zeroed": zeroed, "where": "eits_event.c:%d" % line}

    def _cexpr(self, expr):
        e = _c2py(expr.strip())
        e = re.sub(r"\b[A-Za-z_]\w*\b", lambda x: str(self.mac(x.group(0))), e)
        return int(eval(e, {"__builtins__": {}}, {}))

    # ------------------------------------------------------------------ static: head record wire layout
    def head_pack_layout(self):
        """{byte_offset: (nbytes, field)} from the stores of eits_head_pack."""
        body, line = self.func_body("eits_head.c", "eits_head_pack")
        out = {}
        # any 16/32-bit store helper:  wr32(p + 0x14u, expr)  put_u32(...)  st_le16(...)
        for m in re.finditer(r"\b\w*?(16|32)\s*\(\s*\w+\s*\+\s*(0x[0-9A-Fa-f]+|\d+)u?\s*,\s*([^;]+?)\)\s*;", body):
            out[int(m.group(2), 0)] = (int(m.group(1)) // 8, re.sub(r"\s+", "", m.group(3)))
        for m in re.finditer(r"\bp\s*\[\s*(0x[0-9A-Fa-f]+|\d+)u?\s*\]\s*=\s*([^;]+);", body):
            out[int(m.group(1), 0)] = (1, re.sub(r"\s+", "", m.group(2)))
        if not out:
            raise Missing("eits_head.c: no wr16/wr32/p[] stores found in eits_head_pack")
        return out, "eits_head.c:%d" % line

    def head_validate_facts(self):
        body, line = self.func_body("eits_head.c", "eits_head_validate")
        whole_tensor = bool(re.search(r"->\s*C\s*\*\s*\w+->\s*H\s*\*\s*\w+->\s*W\s*\*\s*4u?", body) or
                            re.search(r"C\s*\*\s*r->H\s*\*\s*r->W\s*\*\s*4", body))
        return {"whole_tensor_byte_len": whole_tensor,
                "uses_version_macro": "EITS_P10_HEAD_VERSION" in body,
                "where": "eits_head.c:%d" % line}

    # ------------------------------------------------------------------ static: spool record layout
    def spool_layout(self):
        body, line = self.func_body("eits_spool.c", "eits_spool_write")
        fields = {}
        for m in re.finditer(r"put_u32\s*\(\s*p\s*(?:\+\s*([^,]+?))?\s*,\s*([^;]+?)\)\s*;", body):
            off = (m.group(1) or "0").strip()
            fields[re.sub(r"\s+", "", off)] = re.sub(r"\s+", "", m.group(2))
        mc = re.search(r"memcpy\s*\(\s*p\s*\+\s*([^,]+?)\s*,\s*packet", body)
        proto = re.search(r"int\s+eits_spool_ack\s*\(\s*EitsSpool\s*\*\s*\w+\s*,\s*uint32_t\s+(\w+)", self.ctext("eits_spool.h"))
        return {"u32": fields, "packet_off": re.sub(r"\s+", "", mc.group(1)) if mc else None,
                "ack_arg": proto.group(1) if proto else None,
                "overhead": self.mac("EITS_SPOOL_RECORD_OVERHEAD") if self.macros.has("EITS_SPOOL_RECORD_OVERHEAD") else None,
                "where": "eits_spool.c:%d" % line}

    # ------------------------------------------------------------------ static: DDR access rules
    def ddr_access(self):
        """Violations of the AHB64 rule (Spec D.6: DDR accepts only aligned 32/64-bit accesses).

        Rules, each tied to a named DDR-resident object of the P10 firmware:
          R1  mem.c primitives are byte loops AND are called on DDR-resident objects
              (workspace in eits_p10_mem.c, the spool ring in eits_spool.c);
          R2  a sub-word (uint8_t/uint16_t) field of the DDR workspace header is stored by
              member syntax in eits_p10_mem.c;
        R1 is satisfied when the P10 branch of mem.c has no byte-wide pointer inside memset/memcpy/
        memmove and every call from those primitives to a helper that does dereference a byte/halfword
        pointer is guarded by a negative DDR-window test of each pointer operand it passes on (R1b,
        icd_cflow).  The fix may either make the primitives word-wise for every operand or dispatch DDR
        operands to word-granular helpers; both pass."""
        viol = []
        memc = self._p10_branch(self.ctext("mem.c"))
        byte_prims = []
        for fn in ("memset", "memcpy", "memmove"):
            m = re.search(r"\b%s\s*\([^)]*\)\s*\{(.*?)\n\}" % fn, memc, re.S)
            if m and re.search(r"(?:unsigned char|uint8_t|char)\s*\*", m.group(1)):
                byte_prims.append(fn)
        word_wise = not byte_prims
        dispatch, dispatch_error = None, None
        if word_wise:
            try:
                dv, dispatch = self.mem_dispatch()
                viol.extend(dv)
            except Missing as e:            # reported by ICD-197/242 only; ICD-198 does not depend on mem.c
                dispatch_error = e
        calls = []
        ws_body, ws_line = self.func_body("eits_p10_mem.c", "eits_p10_ws_init")
        for m in re.finditer(r"\b(memset|memcpy|memmove)\s*\(\s*workspace\b", ws_body):
            calls.append("eits_p10_mem.c:%d %s(workspace)" % (ws_line + ws_body[:m.start()].count("\n"), m.group(1)))
        spool_text = self.ctext("eits_spool.c")
        for fname in ("eits_spool_write", "eits_spool_read"):
            body, bl = self.func_body("eits_spool.c", fname)
            for m in re.finditer(r"\b(memset|memcpy|memmove)\s*\(([^;]*)\)\s*;", body):
                args = m.group(2)
                if re.search(r"\bp\s*\+|\bs->base", args):
                    calls.append("eits_spool.c:%d %s(%s)" % (bl + body[:m.start()].count("\n"), m.group(1),
                                                              " ".join(args.split())[:40]))
        if calls and not word_wise:
            viol.extend(calls)
        # R2: sub-word stores into the DDR workspace header
        fields, fl = self.struct_fields("eits_p10_mem.h", "EitsP10WorkspaceHeader")
        sub = [n for t, n in fields if t in ("uint8_t", "uint16_t")]
        stores = []
        for m in re.finditer(r"\bh\s*->\s*(\w+)\s*=", ws_body):
            if m.group(1) in sub:
                stores.append("eits_p10_mem.c:%d h->%s (%s)" % (
                    ws_line + ws_body[:m.start()].count("\n"), m.group(1),
                    dict((n, t) for t, n in fields)[m.group(1)]))
        viol.extend(stores)
        return {"violations": viol, "byte_primitives": byte_prims, "word_wise_prims": word_wise,
                "dispatch": dispatch, "dispatch_error": dispatch_error, "subword_fields": sub, "where": "mem.c / eits_p10_mem.c / eits_spool.c"}

    def mem_dispatch(self):
        """Reachability of the byte helpers from the P10 memory primitives (icd_cflow) -> (violations, facts).
        A shape the C reader cannot follow is Missing (the check fails), never a PASS."""
        from icd_cflow import CFlow
        from icd_common import Undecidable
        text = self._p10_branch(self.ctext("mem.c"))
        try:
            return CFlow(text).dispatch_violations(MEM_PRIMS)
        except Undecidable as e:
            raise Missing("mem.c: primitives cannot be analysed (%s)" % e)

    def _c_const(self, tok):
        tok = tok.strip()
        if re.match(r"^(0[xX][0-9a-fA-F]+|\d+)[uUlL]*$", tok):
            return int(re.sub(r"[uUlL]+$", "", tok), 0)
        return self.mac(tok)

    def ddr_window(self):
        """How the P10 memory primitives decide that an operand lies in the DDR window (ICD-242).
        -> {kind: bytewise | wordwise | dispatch, base, end, map_end, where}"""
        a = self.ddr_access()
        text = self._p10_branch(self.ctext("mem.c"))
        top = 0
        for n in self.macros.find(r"^EITS_P10_DDR_.*_BASE$"):
            sz = n.replace("_BASE", "_BYTES")
            top = max(top, self.mac(n) + (self.mac(sz) if self.macros.has(sz) else 0))
        out = {"kind": "bytewise", "base": None, "end": None, "map_end": top, "where": "mem.c"}
        if a["byte_primitives"]:
            return out
        if a["dispatch_error"] is not None:
            raise a["dispatch_error"]
        m = re.search(r"#\s*define\s+(\w*IS_?DDR\w*)\s*\(\s*\w+\s*\)\s*([^\n]*)", text)
        helpers = (a["dispatch"] or {}).get("helpers")
        if not m:
            if helpers:
                raise Missing("mem.c: byte helpers %s are used but the DDR predicate is not a #define "
                              "with a '< bound' term" % ",".join(helpers))
            out["kind"] = "wordwise"
            return out
        rhs = m.group(2)
        me = re.search(r"(?<!<)<(?![<=])\s*([A-Za-z_]\w*|0[xX][0-9a-fA-F]+[uUlL]*|\d+[uUlL]*)", rhs)
        if not me:
            raise Missing("mem.c: DDR predicate %s has no '< bound' term (%s)" % (m.group(1), rhs.strip()))
        mb = re.search(r">=\s*([A-Za-z_]\w*|0[xX][0-9a-fA-F]+[uUlL]*|\d+[uUlL]*)", rhs)
        out.update({"kind": "dispatch", "end": self._c_const(me.group(1)),
                    "base": self._c_const(mb.group(1)) if mb else 0,
                    "where": "mem.c:%d %s" % (text.count("\n", 0, m.start()) + 1, m.group(1))})
        return out

    @staticmethod
    def _p10_branch(text):
        """mem.c as compiled with EITS_P10_FW defined: conditional groups that test EITS_P10_FW are resolved
        (#ifdef / #if defined(..) keep the first part, #ifndef / #if !defined(..) keep the #else part), every
        other conditional keeps both parts.  The V0/V1/V2 byte loops of the same file are frozen on purpose and
        are not part of the P10 profile.  Dropped lines become blank, so line numbers stay those of the file;
        a file with no EITS_P10_FW test is returned unchanged."""
        pos = re.compile(r"#\s*ifdef\s+EITS_P10_FW\b|#\s*if\s+defined\s*\(?\s*EITS_P10_FW\s*\)?\s*$")
        neg = re.compile(r"#\s*ifndef\s+EITS_P10_FW\b|#\s*if\s+!\s*defined\s*\(?\s*EITS_P10_FW\s*\)?\s*$")
        out, stack, seen = [], [], False
        for ln in text.split("\n"):
            s = ln.strip()
            d = re.match(r"#\s*(\w+)", s) if s.startswith("#") else None
            d = d.group(1) if d else ""
            if d in ("if", "ifdef", "ifndef"):
                if pos.match(s):
                    stack.append(["pos", True])
                    seen = True
                elif neg.match(s):
                    stack.append(["neg", False])
                    seen = True
                else:
                    stack.append(["other", True])
                out.append("")
            elif d in ("else", "elif") and stack:
                if stack[-1][0] == "pos":
                    stack[-1][1] = False
                elif stack[-1][0] == "neg":
                    stack[-1][1] = True
                out.append("")
            elif d == "endif" and stack:
                stack.pop()
                out.append("")
            else:
                out.append(ln if all(st[1] for st in stack) else "")
        return "\n".join(out) if seen else text

    def ddr_accessors(self):
        """Width of the DDR/MMIO accessors in eits_p10_mem.h."""
        txt = self.ctext("eits_p10_mem.h")
        widths = {}
        for fn in ("rd32", "wr32", "rd64", "wr64"):
            m = re.search(r"eits_p10_%s\s*\([^)]*\)\s*\{(.*?)\}" % fn, txt, re.S)
            if not m:
                raise Missing("eits_p10_mem.h: accessor eits_p10_%s not found" % fn)
            bodies = m.group(1)
            w = sorted(set(re.findall(r"volatile\s+(uint(?:8|16|32|64)_t)", bodies)))
            if not w and re.search(r"eits_p10_(?:rd|wr)32", bodies):
                w = ["uint32_t"]                       # composed of two 32-bit accesses
            widths[fn] = w
        return widths

    def mem_c_stores(self):
        memc = self.ctext("mem.c")
        return sorted(set(re.findall(r"\b(unsigned char|uint8_t|uint16_t|uint32_t|uint64_t)\s*\*", memc)))

    # ------------------------------------------------------------------ host mock of the P10 top
    def mock_job_scope(self):
        """How tests/mock_p10_top.c runs a job (function run_job): which nodes, from where."""
        path = os.path.join(self.root, "tests", "mock_p10_top.c")
        if not os.path.exists(path):
            raise Missing("tests/mock_p10_top.c not found")
        text = strip_c_comments(open(path, encoding="utf-8", errors="replace").read())
        m = re.search(r"static\s+void\s+run_job\s*\([^)]*\)\s*\{", text)
        if not m:
            raise Missing("mock_p10_top.c: run_job not found")
        i, depth = m.end() - 1, 0
        for j in range(i, len(text)):
            depth += text[j] == "{"
            depth -= text[j] == "}"
            if depth == 0:
                body = text[i:j + 1]
                break
        else:
            raise Missing("mock_p10_top.c: unbalanced braces in run_job")
        return {"walks_all": re.search(r"for\s*\(\s*(?:uint32_t|unsigned|int)\s+\w+\s*=\s*0u?\s*;\s*\w+\s*<\s*EITS_P10_PROG_COUNT", body) is not None,
                "uses_start": "g_job_desc" in body,
                "uses_next": re.search(r"next_node|\.next\b|->next\b|\bnext\b", body) is not None,
                "clears_all": re.search(r"memset\s*\(\s*g_score_done", body) is not None,
                "where": "tests/mock_p10_top.c:%d" % (text.count("\n", 0, m.start()) + 1)}

    # ------------------------------------------------------------------ DMA descriptor (macros)
    def dma_positions(self):
        d = {}
        for fld, key in (("addr", "ADDR"), ("len", "LEN"), ("flags", "FLAGS"), ("next", "NEXT")):
            if key == "ADDR":
                mask = self.mac("EITS_DMA_ADDR_MASK")
                bm = bits_of_mask(mask)
                d[fld] = (bm[0], bm[1])
            else:
                sh = self.mac("EITS_DMA_%s_SHIFT" % key)
                mk = self.mac("EITS_DMA_%s_MASK" % key)
                bm = bits_of_mask(mk)
                d[fld] = (sh + bm[0], sh + bm[1])
        return d

    # ------------------------------------------------------------------ executed: host harness
    def _workdir(self):
        if self._tmp is None:
            self._tmp = tempfile.mkdtemp(prefix="icd_fw_")
            atexit.register(shutil.rmtree, self._tmp, True)
        return self._tmp

    def _compile(self, cc, cf, exe, sources, timeout):
        """cc cf + sources -> exe.  On 'undefined symbol' the firmware .c files that define the missing
        functions are added (up to four rounds), so a refactor that moves a helper does not break the
        harness; returns (ok, first error line)."""
        srcs = list(sources)
        for _ in range(5):
            cmd = [cc, "-std=c11", "-O1", "-DHOST_TEST", "-w", "-I", self.src, cf] + [self.path(s) for s in srcs] + ["-o", exe]
            p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
            if p.returncode == 0:
                return True, ""
            err = p.stderr.decode("utf-8", "replace")
            missing = set(re.findall(r'"_(\w+)", referenced from', err)) | set(re.findall(r"undefined reference to .(\w+)'", err))
            added = False
            for sym in sorted(missing):
                for fn in sorted(os.listdir(self.src)):
                    if fn.endswith(".c") and fn not in srcs and fn != "main.c" and not fn.startswith("main_"):
                        txt = strip_c_comments(open(os.path.join(self.src, fn), encoding="utf-8", errors="replace").read())
                        if re.search(r"(?:^|\n)[\w \t\*]*\b%s\s*\([^;{]*\)\s*\{" % re.escape(sym), txt):
                            srcs.append(fn)
                            added = True
                            break
            if not added:
                lines = [l for l in err.strip().splitlines() if l.strip()]
                return False, (lines[0] if lines else "?")[:140]
        return False, "unresolved symbols after 4 rounds"

    def build_run(self, name, c_source, sources, timeout=60):
        """Compile c_source + firmware sources with the host cc and run it; -> stdout lines."""
        if name in self._built:
            r = self._built[name]
            if isinstance(r, Exception):
                raise r
            return r
        cc = shutil.which("cc") or shutil.which("gcc") or shutil.which("clang")
        if not cc:
            raise Blocked("no host C compiler (cc/gcc/clang)")
        wd = self._workdir()
        cf = os.path.join(wd, name + ".c")
        exe = os.path.join(wd, name)
        open(cf, "w").write(c_source)
        try:
            ok, why = self._compile(cc, cf, exe, sources, timeout)
        except subprocess.TimeoutExpired:
            err = Missing("harness %s: compile timeout" % name)
            self._built[name] = err
            raise err
        if not ok:
            err = Missing("harness %s did not build: %s" % (name, why))
            self._built[name] = err
            raise err
        try:
            r = subprocess.run([exe], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
        except subprocess.TimeoutExpired:
            err = Missing("harness %s: run timeout" % name)
            self._built[name] = err
            raise err
        if r.returncode != 0:
            err = Missing("harness %s exited with %d" % (name, r.returncode))
            self._built[name] = err
            raise err
        out = r.stdout.decode("utf-8", "replace").splitlines()
        self._built[name] = out
        return out

    def build_exe(self, name, c_source, sources, timeout=60):
        """Compile a harness once; -> path of the executable (cached; Missing/Blocked on failure)."""
        key = "exe:" + name
        if key in self._built:
            r = self._built[key]
            if isinstance(r, Exception):
                raise r
            return r
        cc = shutil.which("cc") or shutil.which("gcc") or shutil.which("clang")
        if not cc:
            raise Blocked("no host C compiler (cc/gcc/clang)")
        wd = self._workdir()
        cf, exe = os.path.join(wd, name + ".c"), os.path.join(wd, name)
        open(cf, "w").write(c_source)
        ok, why = self._compile(cc, cf, exe, sources, timeout)
        if not ok:
            err = Missing("harness %s did not build: %s" % (name, why))
            self._built[key] = err
            raise err
        self._built[key] = exe
        return exe

    def harness_event_parse(self, packet):
        """Run the firmware eits_event_parse on `packet` bytes; -> {'rc': int, 'seq': int, 'type': int}."""
        src = r'''
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include "eits_event.h"
int main(int argc, char **argv){
    uint8_t buf[512]; size_t n = 0;
    for (const char *p = argv[1]; p[0] && p[1] && n < sizeof buf; p += 2) {
        char t[3] = { p[0], p[1], 0 }; buf[n++] = (uint8_t)strtoul(t, 0, 16);
    }
    EitsEventHeader h; memset(&h, 0, sizeof h); size_t plen = 0;
    int rc = eits_event_parse(buf, n, &h, 0, 0, &plen);
    printf("parse %d %u %u\n", rc, (unsigned)h.seq, (unsigned)h.type);
    return 0;
}
'''
        exe = self.build_exe("icd_event_parse", src, ["eits_crc.c", "eits_event.c"])
        r = subprocess.run([exe, bytes(packet).hex()], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30)
        for l in r.stdout.decode().splitlines():
            p = l.split()
            if p and p[0] == "parse":
                return {"rc": int(p[1]), "seq": int(p[2]), "type": int(p[3])}
        raise Missing("event parse harness printed no result")

    def harness_crc(self):
        src = r'''
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include "eits_crc.h"
int main(void){
    static const uint8_t v[] = "123456789";
    printf("crc8 %02x\n", eits_crc8(v, 9));
    printf("crc16 %04x\n", eits_crc16_ccitt(v, 9));
    printf("crc32 %08x\n", eits_crc32(v, 9));
    uint8_t buf[120]; uint32_t s = 0x12345678u;
    for (int i = 0; i < 120; i++) { s = s * 1664525u + 1013904223u; buf[i] = (uint8_t)(s >> 24); }
    printf("crc8big %02x\n", eits_crc8(buf, 120));
    printf("crc16big %04x\n", eits_crc16_ccitt(buf, 120));
    printf("crc32big %08x\n", eits_crc32(buf, 120));
    return 0;
}
'''
        out = self.build_run("icd_crc", src, ["eits_crc.c"])
        return {l.split()[0]: int(l.split()[1], 16) for l in out if l.strip()}

    def harness_event(self):
        src = r'''
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include "eits_event.h"
int main(void){
    uint32_t s = 0xC0FFEEu;
    for (int t = 0; t < 8; t++) {
        uint8_t hdr[32];
        for (int i = 0; i < 32; i++) { s = s * 1664525u + 1013904223u; hdr[i] = (uint8_t)(s >> 24); }
        printf("hdr");
        for (int i = 0; i < 32; i++) printf(" %02x", hdr[i]);
        printf(" crc %04x\n", eits_event_header_crc(hdr));
    }
    EitsEventHeader h; memset(&h, 0, sizeof h);
    h.version = 1; h.type = 1; h.seq = 0x01020304u; h.timestamp_us = 0x1112131415161718ull;
    h.site = 0x21222324u; h.track = 0x31323334u; h.flags = 0x0005u;
    uint8_t payload[40]; for (int i = 0; i < 40; i++) payload[i] = (uint8_t)(0xA0 + i);
    uint8_t pkt[128]; memset(pkt, 0xEE, sizeof pkt);
    size_t n = eits_event_build(&h, payload, sizeof payload, pkt, sizeof pkt);
    printf("built %zu", n);
    for (size_t i = 0; i < 32 && i < n; i++) printf(" %02x", pkt[i]);
    printf("\n");
    printf("builtcrc %04x\n", eits_event_header_crc(pkt));
    return 0;
}
'''
        out = self.build_run("icd_event", src, ["eits_crc.c", "eits_event.c"])
        hdrs = []
        built = None
        builtcrc = None
        for l in out:
            p = l.split()
            if p and p[0] == "hdr":
                hdrs.append((bytes(int(x, 16) for x in p[1:33]), int(p[34], 16)))
            if p and p[0] == "built":
                built = (int(p[1]), bytes(int(x, 16) for x in p[2:34]))
            if p and p[0] == "builtcrc":
                builtcrc = int(p[1], 16)
        if not hdrs or built is None or builtcrc is None:
            raise Missing("event harness printed no data")
        return {"hdrs": hdrs, "built": built, "builtcrc": builtcrc}

    def harness_spool(self):
        src = r'''
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include "eits_spool.h"
int main(void){
    static uint8_t ring[4096]; EitsSpool s;
    memset(ring, 0xEE, sizeof ring);
    if (eits_spool_init(&s, ring, sizeof ring) != 0) return 2;
    uint8_t pkt[48]; for (int i = 0; i < 48; i++) pkt[i] = (uint8_t)(0x10 + i);
    if (eits_spool_write(&s, pkt, sizeof pkt, 7u) != 0) return 3;
    printf("rec");
    for (int i = 0; i < 12 + 48; i++) printf(" %02x", ring[i]);
    printf("\nused %u head %u\n", s.used, s.head);
    if (eits_spool_write(&s, pkt, sizeof pkt, 8u) != 0) return 4;
    printf("ack0 %d\n", eits_spool_ack(&s, 7u));
    printf("pending %u\n", eits_spool_pending(&s));
    return 0;
}
'''
        out = self.build_run("icd_spool", src, ["eits_crc.c", "eits_spool.c"])
        res = {}
        for l in out:
            p = l.split()
            if p and p[0] == "rec":
                res["rec"] = bytes(int(x, 16) for x in p[1:])
            elif len(p) == 4 and p[0] == "used":
                res["used"] = int(p[1])
            elif p and p[0] == "ack0":
                res["ack_released"] = int(p[1])
            elif p and p[0] == "pending":
                res["pending"] = int(p[1])
        if "rec" not in res:
            raise Missing("spool harness printed no record")
        return res

    def harness_dma(self):
        src = r'''
#include <stdio.h>
#include <stdint.h>
#include "eits_dma.h"
int main(void){
    EitsDmaDesc d; d.addr = 0x10200020u; d.beats = 0x1234u;
    d.flags = (uint8_t)(EITS_DMA_FLAG_WRITE | EITS_DMA_FLAG_IRQ | EITS_DMA_FLAG_OUTPUT);
    d.next_idx = 0x5Au;
    uint64_t w = 0;
    if (eits_dma_desc_pack(&d, &w) != 0) return 2;
    printf("word %016llx\n", (unsigned long long)w);
    printf("flag_write %02x last %02x irq %02x weight %02x output %02x cpu %02x\n",
           (unsigned)EITS_DMA_FLAG_WRITE, (unsigned)EITS_DMA_FLAG_LAST, (unsigned)EITS_DMA_FLAG_IRQ,
           (unsigned)EITS_DMA_FLAG_WEIGHT_SOURCE, (unsigned)EITS_DMA_FLAG_OUTPUT, (unsigned)EITS_DMA_FLAG_CPU);
    return 0;
}
'''
        out = self.build_run("icd_dma", src, ["eits_dma.c"])
        res = {}
        for l in out:
            p = l.split()
            if p and p[0] == "word":
                res["word"] = int(p[1], 16)
            elif p and p[0] == "flag_write":
                res["flags"] = {p[i]: int(p[i + 1], 16) for i in range(0, len(p), 2)}
        if "word" not in res:
            raise Missing("dma harness printed no word")
        return res

    # ------------------------------------------------------------------ generated: program bundle
    def bundle(self):
        """Run tools/gen_p10_program.py into scratch; -> dict(desc=[16B..], param=[16B..], nodes=[map...])."""
        if self._bundle is not None:
            if isinstance(self._bundle, Exception):
                raise self._bundle
            return self._bundle
        gen = os.path.join(self.tools, "gen_p10_program.py")
        if not os.path.exists(gen):
            raise Missing("tools/gen_p10_program.py not found")
        wd = self._workdir()
        out = os.path.join(wd, "p10_bundle.bin")
        mp = os.path.join(wd, "p10_bundle_map.json")
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
        try:
            p = subprocess.run([sys.executable, "-B", gen, "--repo-root", self.fpga, "--out", out, "--map", mp],
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=240, env=env)
        except subprocess.TimeoutExpired:
            self._bundle = Missing("gen_p10_program.py timed out")
            raise self._bundle
        if p.returncode != 0:
            msg = (p.stderr or p.stdout).decode("utf-8", "replace").strip().splitlines()
            self._bundle = Missing("gen_p10_program.py failed: %s" % (msg[-1][:140] if msg else p.returncode))
            raise self._bundle
        data = open(out, "rb").read()
        info = json.load(open(mp))
        sec = info["sections"]
        d_off, d_n = sec[0]["offset"], sec[0]["bytes"]
        p_off, p_n = sec[1]["offset"], sec[1]["bytes"]
        res = {"data": data, "info": info,
               "desc": [data[d_off + 16 * i:d_off + 16 * i + 16] for i in range(d_n // 16)],
               "param": [data[p_off + 16 * i:p_off + 16 * i + 16] for i in range(p_n // 16)],
               "nodes": info.get("nodes", [])}
        self._bundle = res
        return res

    def layer_program(self, model):
        p = os.path.join(self.fpga, "src", "model", "layer_programs", "layer_program_%s.json" % model)
        if not os.path.exists(p):
            raise Missing("layer program %s not found" % model)
        return json.load(open(p))


def call_args(body, func):
    """Argument strings of the first call `func(...)` in body (balanced parentheses) or None."""
    m = re.search(r"\b%s\s*\(" % re.escape(func), body)
    if not m:
        return None
    i, depth, cur, args = m.end(), 1, "", []
    while i < len(body):
        ch = body[i]
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                args.append(cur.strip())
                return args
        if ch == "," and depth == 1:
            args.append(cur.strip())
            cur = ""
        else:
            cur += ch
        i += 1
    return None


def _aslist(x):
    if x is None:
        return []
    return list(x) if isinstance(x, (list, tuple)) else [x]
