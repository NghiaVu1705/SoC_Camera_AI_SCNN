#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""mem_style_lint.py - P10 memory-style lint (contract S3.1 item 4: MR-1..MR-6, decision D-24; S8.1(b)).

PURPOSE
  GW5AST-138B has no SSRAM / distributed RAM (UG300 Table 5-1 note, Spec lines 1157-1158).  GowinSynthesis only warns
  (IF0005) and turns every syn_ramstyle="distributed_ram" array into flip-flops plus read multiplexers.  This tool scans
  the P10-owned RTL and prints an inventory of EVERY unpacked array with a verdict per array.

RULES (stable ids, quoted in the verdict column)
  MR-a  FAIL  any ramstyle attribute whose value selects distributed RAM / ROM16 (syn_ramstyle="distributed_ram",
              syn_romstyle="distributed_rom", or the foreign spellings ram_style="distributed", ramstyle="MLAB"/"logic"
              ...).  Checked on EVERY attribute / synthesis comment of the file, whatever object carries it.
  MR-b  FAIL  a register array of depth >= 2 without an explicit style attribute on the array itself
              ((* syn_ramstyle = "..." *) before the declaration or /* synthesis syn_ramstyle="..." */ before its ';').
              The foreign spellings (ram_style, ramstyle, rom_style) are not honoured by GowinSynthesis and do not count.
              A style set only on the module header is accepted with a WARN (MR-3 wants it on the array).
  MR-c  FAIL  an array attributed "block_ram" whose read is asynchronous: read in a continuous assign / net initialiser /
              combinational always block / instance connection / function with an address that is not a plain register
              output.  Synchronous read forms accepted (SUG550 5.16 example 3 and contract MR-3): (1) the read is inside
              a clocked always block (output register), (2) the read address is made only of register outputs and
              constants (registered address, shown as rd=regaddr).
        FAIL  (MR-c2) a "block_ram" array written in a for loop (many entries in one cycle: no single BSRAM write port).
  MR-d  WARN  the stated style contradicts MR-3: BSRAM iff stored bits W x D >= 380 x ceil(W/36).  "distributed_ram"
              counts as an invalid style (MR-a), not as a style.  Parameter-dependent sizes are evaluated with the module
              defaults (inventory) and, with --top, with the real instance parameters (instance table).
  MR-e  WARN  an array of a clocked write with several write sites in different always blocks (needs a second port).
  Net arrays (wire [..] x [0:N]) are listed as kind=net and are not judged.  ROM-like arrays (only written by initial
  blocks / $readmem) accept syn_romstyle (block_rom | logic) as explicit style.

OUTPUT   inventory table (file:line, module, name, kind, W, D, bits, style, source, read, verdict), per-file counts,
         instance table with --top, last line  'MEM_STYLE_LINT: PASS|FAIL arrays=N fail=F warn=W files=K'.
EXIT     0 = no FAIL, 1 = FAIL (or a file the front end cannot parse: fail closed), 2 = usage error.

SHARED FRONT END
  This file also holds the stdlib Verilog front end (lexer with attributes and synthesis comments, parser, constant
  evaluator, hierarchy elaborator) used by cdc_lint_p10.py and rst_fanout_lint.py (import mem_style_lint as vf).
  Limits (also printed by --limits): Verilog-2001/SystemVerilog subset used by the P10 tree; ANSI and non-ANSI port
  lists; generate for/if/case (a generate-for body is elaborated once with an unknown genvar, so a condition on the genvar
  keeps both arms); no macros beyond `define of object-like constants and `ifdef; no user-defined primitives, no
  interfaces/structs/packages.  Anything the parser cannot read is reported as PARSE-ERROR (never skipped silently).

USAGE
  python3 -B mem_style_lint.py [--src SRC] [--files F ...] [--filelist L.f ...] [--top MOD ...] [--param NAME=V ...]
                               [--json OUT.json] [--no-inventory] [--limits] [-D NAME]
  without --files/--filelist: src/rtl_p10/*.v, src/rtl_soc/eits_p10_*.v, src/rtl_soc/eits_soc_top_p10.v and every file named
  in src/rtl_p10/rtl.f / engine.f / filelist.f that is neither canonical (src/rtl_canonical) nor vendor (ip_gowin, simlib).
"""
import argparse
import collections
import glob
import json
import os
import re
import sys

sys.dont_write_bytecode = True


class VSyntax(Exception):
    """front-end syntax error (file:line: message)"""


# =============================================================================================== lexer
Tok = collections.namedtuple("Tok", "k t line")

_TOK = re.compile(r"""
    (?P<nl>\n)
  | (?P<ws>[ \t\r\f\v]+)
  | (?P<lc>//[^\n]*)
  | (?P<bc>/\*.*?\*/)
  | (?P<attr>\(\*(?!\s*\))(?:.*?)\*\))
  | (?P<dir>`[^\n]*)
  | (?P<str>"(?:\\.|[^"\\])*")
  | (?P<num>(?:\d[\d_]*)?\s*'[sS]?[bBoOdDhH]\s*[0-9a-fA-FxXzZ_?]+|'[01xXzZ](?![A-Za-z0-9_])|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?)
  | (?P<id>\\\S+|[A-Za-z_][A-Za-z0-9_$]*|\$[A-Za-z_][A-Za-z0-9_$]*)
  | (?P<op><<<|>>>|===|!==|<<|>>|<=|>=|==|!=|&&|\|\||\*\*|~&|~\||~\^|\^~|\+:|-:|->|[-+*/%&|^~!<>=?:;,.\#@(){}\[\]])
""", re.X | re.S)

_DIRECTIVES = ("ifdef", "ifndef", "elsif", "else", "endif", "define", "undef", "include", "timescale", "default_nettype",
               "resetall", "celldefine", "endcelldefine", "line", "pragma", "begin_keywords", "end_keywords",
               "unconnected_drive", "nounconnected_drive")
_SYN_RE = re.compile(r"^/\*\s*(?:synopsys|synthesis|pragma)\s+(.*?)\s*\*/$", re.S)
_OFF_RE = re.compile(r"(?:synopsys|synthesis|pragma)\s+translate_off", re.I)
_ON_RE = re.compile(r"(?:synopsys|synthesis|pragma)\s+translate_on", re.I)
_ATTR_KV = re.compile(r'([A-Za-z_][A-Za-z0-9_$]*)(?:\s*=\s*("(?:\\.|[^"\\])*"|[^\s,;]+))?')


def parse_attr_items(txt):
    """'ASYNC_REG = "TRUE", syn_keep = 1' -> [(name, value-without-quotes), ...]; a bare name has value '1'."""
    res = []
    for m in _ATTR_KV.finditer(txt):
        name, val = m.group(1), m.group(2)
        if val is None:
            val = "1"
        elif len(val) >= 2 and val[0] == '"' and val[-1] == '"':
            val = val[1:-1]
        res.append((name, val.strip()))
    return res


def lex(text, path, defines=None):
    """-> (toks, attrs, syns).  attrs[i] = [(name, value)] of the (* *) groups located just before token i;
    syns[i] = [(name, value)] of the /* synthesis ... */ comments located just before token i (i.e. after token i-1).
    Tokens of ifdef-ed out regions and of translate_off regions are dropped; line numbers are kept."""
    macros = dict(defines or {})
    toks, attrs, syns = [], {}, {}
    line, pos, n = 1, 0, len(text)
    cond = []                      # [parent_active, any_taken]
    active, off = True, False
    while pos < n:
        m = _TOK.match(text, pos)
        if not m:
            raise VSyntax("%s:%d: unexpected character %r" % (path, line, text[pos]))
        k, t = m.lastgroup, m.group(0)
        start = pos
        pos = m.end()
        if k == "nl":
            line += 1
            continue
        if k == "ws":
            continue
        if k == "lc":
            if _OFF_RE.search(t):
                off = True
            elif _ON_RE.search(t):
                off = False
            continue
        if k == "bc":
            sm = _SYN_RE.match(t)
            if sm and _OFF_RE.search(t):
                off = True
            elif sm and _ON_RE.search(t):
                off = False
            elif sm and active and not off:
                syns.setdefault(len(toks), []).extend(parse_attr_items(sm.group(1)))
            line += t.count("\n")
            continue
        if k == "attr":
            if active and not off:
                attrs.setdefault(len(toks), []).extend(parse_attr_items(t[2:-2]))
            line += t.count("\n")
            continue
        if k == "dir":
            ls = text.rfind("\n", 0, start) + 1
            mm = re.match(r"`([A-Za-z_][A-Za-z0-9_$]*)", t)
            name = mm.group(1) if mm else ""
            if name not in _DIRECTIVES or text[ls:start].strip():
                # macro use (`NAME): only the name belongs to this token, the rest of the line is lexed normally
                pos = start + (mm.end() if mm else len(t))
                if active and not off:
                    if name not in macros:
                        raise VSyntax("%s:%d: undefined macro `%s" % (path, line, name))
                    sub, _a, _s = lex(macros[name], path, macros)
                    for st in sub:
                        toks.append(Tok(st.k, st.t, line))
                continue
            d = t[1:].split(None, 1)
            arg = re.sub(r"//.*$", "", d[1]).strip() if len(d) > 1 else ""
            if name in ("ifdef", "ifndef"):
                sym = arg.split()[0] if arg else ""
                val = (sym in macros) != (name == "ifndef")
                cond.append([active, val])
                active = active and val
            elif name == "elsif":
                sym = arg.split()[0] if arg else ""
                par, taken = cond[-1]
                val = (sym in macros) and not taken
                cond[-1][1] = taken or val
                active = par and val
            elif name == "else":
                par, taken = cond[-1]
                active = par and not taken
                cond[-1][1] = True
            elif name == "endif":
                par, _ = cond.pop()
                active = par
            elif active and not off:
                if name == "define":
                    parts = arg.split(None, 1)
                    if parts:
                        macros[parts[0]] = parts[1] if len(parts) > 1 else "1"
                elif name == "undef":
                    macros.pop(arg.split()[0], None) if arg else None
                elif name == "include":
                    mi = re.match(r'"([^"]+)"', arg)
                    if mi:
                        inc = os.path.join(os.path.dirname(path), mi.group(1))
                        if os.path.isfile(inc):
                            with open(inc, "r", errors="replace") as fh:
                                itext = fh.read()
                            lex(itext, inc, macros)
                            for ln2 in re.finditer(r"^\s*`define\s+(\w+)\s*(.*?)\s*$", itext, re.M):
                                macros.setdefault(ln2.group(1), re.sub(r"//.*$", "", ln2.group(2)).strip() or "1")
            continue
        if not active or off:
            continue
        toks.append(Tok(k, t.replace(" ", "") if k == "num" else t, line))
    return toks, attrs, syns


def parse_num(t):
    """-> (width|None, value|None); value None = contains x/z/? or a real number"""
    t = t.replace("_", "")
    if "'" not in t:
        try:
            return None, int(t)
        except ValueError:
            return None, None
    w, rest = t.split("'", 1)
    width = int(w) if w else None
    rest = rest.lstrip("sS")
    if not rest or rest[0] in "01xXzZ" and len(rest) == 1:     # '0 '1 'x
        if rest in ("0", "1"):
            return width, (int(rest) if width is None else (((1 << width) - 1) if rest == "1" else 0))
        return width, None
    base = rest[0].lower()
    digits = rest[1:]
    if re.search(r"[xXzZ?]", digits):
        return width, None
    v = int(digits, {"b": 2, "o": 8, "d": 10, "h": 16}[base])
    if width is not None:
        v &= (1 << width) - 1
    return width, v


# =============================================================================================== data model
class Decl(object):
    """a net / variable / port / array declaration"""
    __slots__ = ("name", "kind", "dir", "signed", "rng", "dims", "attrs", "syn", "line", "init", "scope", "port", "path",
                 "mod")

    def __init__(self, name, kind, line, path, scope=(), mod=None):
        self.name, self.kind, self.line, self.path, self.scope, self.mod = name, kind, line, path, scope, mod
        self.dir = None
        self.signed = False
        self.rng = None            # (msb_ast, lsb_ast) packed range
        self.dims = []             # [(a_ast, b_ast)] unpacked dimensions
        self.attrs = {}            # (* name = value *)
        self.syn = {}              # /* synthesis name = value */
        self.init = None
        self.port = False

    def all_attrs(self):
        d = dict(self.syn)
        d.update(self.attrs)
        return d


class Param(object):
    __slots__ = ("name", "expr", "local", "line", "scope")

    def __init__(self, name, expr, local, line, scope=()):
        self.name, self.expr, self.local, self.line, self.scope = name, expr, local, line, scope


class Func(object):
    def __init__(self, name, line):
        self.name, self.line = name, line
        self.ports = []
        self.body = []
        self.rng = None
        self.decls = {}


class Mod(object):
    def __init__(self, name, path, line):
        self.name, self.path, self.line, self.endline = name, path, line, line
        self.params = []           # [Param] in textual order (header + body, all scopes)
        self.param_ports = []      # names of the overridable header/body parameters in order
        self.ports = []            # port names in order
        self.decls = {}            # (scope, name) -> Decl
        self.items = []
        self.funcs = {}
        self.gen_scopes = set()    # scopes created by generate constructs
        self.attrs = {}            # (* *) on the module keyword
        self.syn = {}              # /* synthesis */ after the header
        self.all_decl_list = []

    def lookup(self, scope, name):
        if "." in name:
            parts = name.split(".")
            for k in range(len(scope), -1, -1):
                d = self.decls.get((scope[:k] + tuple(parts[:-1]), parts[-1]))
                if d is not None:
                    return d
            return None
        for k in range(len(scope), -1, -1):
            d = self.decls.get((scope[:k], name))
            if d is not None:
                return d
        return None


# items
class IAssign(object):
    def __init__(self, lhs, rhs, line):
        self.lhs, self.rhs, self.line = lhs, rhs, line


class IAlways(object):
    def __init__(self, events, body, line, attrs):
        self.events, self.body, self.line, self.attrs = events, body, line, attrs

    def edges(self):
        return [(e, x) for e, x in self.events if e in ("pos", "neg")]

    def clocked(self):
        return bool(self.edges())


class IInitial(object):
    def __init__(self, body, line):
        self.body, self.line = body, line


class IInst(object):
    def __init__(self, mtype, pov, iname, rng, conns, line, attrs, syn):
        self.mtype, self.pov, self.iname, self.rng, self.conns = mtype, pov, iname, rng, conns
        self.line, self.attrs, self.syn = line, attrs, syn


class IParam(object):
    def __init__(self, param):
        self.param = param


class IGenFor(object):
    def __init__(self, var, init, cond, step, label, items, line):
        self.var, self.init, self.cond, self.step, self.label, self.items, self.line = var, init, cond, step, label, items, line


class IGenIf(object):
    def __init__(self, cond, tlabel, titems, elabel, eitems, line):
        self.cond, self.tlabel, self.titems, self.elabel, self.eitems, self.line = cond, tlabel, titems, elabel, eitems, line


class IGenCase(object):
    def __init__(self, expr, arms, line):
        self.expr, self.arms, self.line = expr, arms, line      # arms [(labels|None, label, items)]


class IGenBlock(object):
    def __init__(self, label, items, line):
        self.label, self.items, self.line = label, items, line


class IFuncItem(object):
    def __init__(self, func):
        self.func = func


# statements
class SBlock(object):
    def __init__(self, stmts, label, scope, line):
        self.stmts, self.label, self.scope, self.line = stmts, label, scope, line


class SAssign(object):
    def __init__(self, lhs, rhs, blocking, line):
        self.lhs, self.rhs, self.blocking, self.line = lhs, rhs, blocking, line


class SIf(object):
    def __init__(self, cond, t, e, line):
        self.cond, self.t, self.e, self.line = cond, t, e, line


class SCase(object):
    def __init__(self, kind, expr, arms, line):
        self.kind, self.expr, self.arms, self.line = kind, expr, arms, line     # arms [(labels|None, stmt)]


class SFor(object):
    def __init__(self, init, cond, step, body, line):
        self.init, self.cond, self.step, self.body, self.line = init, cond, step, body, line


class SLoop(object):
    def __init__(self, kind, cond, body, line):
        self.kind, self.cond, self.body, self.line = kind, cond, body, line


class SEvent(object):
    def __init__(self, events, stmt, line):
        self.events, self.stmt, self.line = events, stmt, line


class SCall(object):
    def __init__(self, name, args, line):
        self.name, self.args, self.line = name, args, line


class SNop(object):
    def __init__(self, line):
        self.line = line


# =============================================================================================== parser
BINPREC = {"||": 1, "&&": 2, "|": 3, "~|": 3, "^": 4, "~^": 4, "^~": 4, "&": 5, "~&": 5,
           "==": 6, "!=": 6, "===": 6, "!==": 6, "<": 7, "<=": 7, ">": 7, ">=": 7,
           "<<": 8, ">>": 8, "<<<": 8, ">>>": 8, "+": 9, "-": 9, "*": 10, "/": 10, "%": 10, "**": 11}
UNARY = ("+", "-", "!", "~", "&", "|", "^", "~&", "~|", "~^", "^~")
NET_KW = ("wire", "tri", "wand", "wor", "supply0", "supply1", "tri0", "tri1", "uwire")
VAR_KW = ("reg", "integer", "real", "time", "realtime", "logic", "bit", "byte", "int", "shortint", "longint")
DECL_KW = NET_KW + VAR_KW + ("genvar", "input", "output", "inout", "parameter", "localparam")
GATE_KW = ("and", "or", "nand", "nor", "xor", "xnor", "not", "buf", "bufif0", "bufif1", "notif0", "notif1",
           "pullup", "pulldown", "nmos", "pmos", "cmos", "tran")
ITEM_KW = DECL_KW + ("assign", "always", "always_ff", "always_comb", "always_latch", "initial", "function", "task",
                     "generate", "endgenerate", "for", "if", "case", "begin", "defparam", "specify", "endmodule",
                     "typedef", "final", "assert") + GATE_KW


class Parser(object):
    def __init__(self, toks, attrs, syns, path):
        self.toks, self.attrs, self.syns, self.path = toks, attrs, syns, path
        self.i = 0
        self.nblk = 0

    # ------------------------------------------------------------------ cursor
    def peek(self, k=0):
        j = self.i + k
        if j < len(self.toks):
            return self.toks[j]
        return Tok("eof", "", self.toks[-1].line if self.toks else 0)

    def nxt(self):
        t = self.peek()
        self.i += 1
        return t

    def at(self, text, k=0):
        t = self.peek(k)
        return t.t == text and t.k in ("id", "op")

    def at_any(self, texts, k=0):
        t = self.peek(k)
        return t.t in texts and t.k in ("id", "op")

    def accept(self, text):
        if self.at(text):
            self.i += 1
            return True
        return False

    def err(self, msg, tok=None):
        t = tok or self.peek()
        return VSyntax("%s:%d: %s (near %r)" % (os.path.basename(self.path), t.line, msg, t.t))

    def expect(self, text):
        t = self.nxt()
        if t.t != text or t.k not in ("id", "op"):
            raise self.err("expected %r" % text, t)
        return t

    def ident(self):
        t = self.nxt()
        if t.k != "id":
            raise self.err("identifier expected", t)
        return t.t

    def skip_to_semi(self):
        depth = 0
        while True:
            t = self.nxt()
            if t.k == "eof":
                raise self.err("unterminated statement")
            if t.t in ("(", "[", "{") and t.k == "op":
                depth += 1
            elif t.t in (")", "]", "}") and t.k == "op":
                depth -= 1
            elif t.t == ";" and depth <= 0:
                return

    def attrs_here(self):
        return dict(self.attrs.get(self.i, []))

    def syn_here(self):
        return dict(self.syns.get(self.i, []))

    # ------------------------------------------------------------------ file / module
    def parse_file(self):
        mods = []
        while self.peek().k != "eof":
            if self.at_any(("module", "macromodule")):
                mods.append(self.parse_module())
            elif self.at("primitive"):
                while not self.at("endprimitive"):
                    if self.peek().k == "eof":
                        raise self.err("unterminated primitive")
                    self.nxt()
                self.nxt()
            elif self.at("package"):
                while not self.at("endpackage"):
                    if self.peek().k == "eof":
                        raise self.err("unterminated package")
                    self.nxt()
                self.nxt()
            else:
                raise self.err("module expected")
        return mods

    def parse_module(self):
        mattrs = self.attrs_here()
        kw = self.nxt()
        if self.at("automatic") or self.at("static"):
            self.nxt()
        name = self.ident()
        mod = Mod(name, self.path, kw.line)
        self._cur_mod = mod
        mod.attrs = mattrs
        if self.at("#"):
            self.nxt()
            self.expect("(")
            self.parse_param_ports(mod)
        if self.at("("):
            self.nxt()
            self.parse_ports(mod)
        mod.syn = self.syn_here()
        self.expect(";")
        while not self.at("endmodule"):
            if self.peek().k == "eof":
                raise self.err("missing endmodule for %s" % name, kw)
            self.parse_item(mod, mod.items, ())
        mod.endline = self.nxt().line
        return mod

    def parse_range_opt(self):
        if self.at("["):
            return self.parse_range()
        return None

    def parse_range(self):
        self.expect("[")
        a = self.parse_expr()
        if self.accept(":"):
            b = self.parse_expr()
        else:
            b = None                    # single size [N] (SystemVerilog unpacked size)
        self.expect("]")
        return (a, b)

    def parse_type_prefix(self):
        """optional type keywords of a parameter / port: integer real signed unsigned time ... -> (kind, signed)"""
        kind, signed = None, False
        while self.at_any(("integer", "real", "realtime", "time", "signed", "unsigned", "logic", "bit", "reg", "wire",
                           "byte", "int", "shortint", "longint", "string")):
            t = self.nxt().t
            if t == "signed":
                signed = True
            elif t != "unsigned":
                kind = t
        return kind, signed

    def parse_param_ports(self, mod):
        # after '#(' : [parameter|localparam] [type] [signed] [range] name = expr {, ...}
        local = False
        while True:
            if self.at(")"):
                self.nxt()
                return
            if self.at("parameter"):
                self.nxt()
                local = False
            elif self.at("localparam"):
                self.nxt()
                local = True
            self.parse_type_prefix()
            if self.at("["):
                self.parse_range()
            ln = self.peek().line
            name = self.ident()
            self.expect("=")
            e = self.parse_expr()
            p = Param(name, e, local, ln, ())
            mod.params.append(p)
            mod.items.append(IParam(p))
            if not local:
                mod.param_ports.append(name)
            if self.accept(","):
                continue
            self.expect(")")
            return

    def parse_ports(self, mod):
        # after '(' of the port list
        if self.accept(")"):
            return
        if not self.at_any(("input", "output", "inout")):
            # non-ANSI: plain names, the directions follow as port declarations in the body
            while True:
                mod.ports.append(self.ident())
                if self.accept(","):
                    continue
                self.expect(")")
                return
        cur = {"dir": None, "kind": "wire", "signed": False, "rng": None}
        while True:
            pattrs = self.attrs_here()
            if self.at_any(("input", "output", "inout")):
                cur = {"dir": self.nxt().t, "kind": "wire", "signed": False, "rng": None}
                k2, sg = self.parse_type_prefix()
                if k2:
                    cur["kind"] = k2
                cur["signed"] = sg
                cur["rng"] = self.parse_range_opt()
            elif self.at_any(NET_KW + VAR_KW + ("signed",)):
                k2, sg = self.parse_type_prefix()
                if k2:
                    cur["kind"] = k2
                cur["signed"] = sg
                cur["rng"] = self.parse_range_opt()
            elif self.at("["):
                cur["rng"] = self.parse_range_opt()
            ln = self.peek().line
            name = self.ident()
            d = Decl(name, cur["kind"], ln, self.path, (), mod)
            d.dir, d.signed, d.rng, d.port = cur["dir"], cur["signed"], cur["rng"], True
            d.attrs = pattrs
            while self.at("["):
                d.dims.append(self.parse_range())
            d.syn = self.syn_here()
            if self.accept("="):
                d.init = self.parse_expr()
            self.add_decl(mod, d)
            mod.ports.append(name)
            if self.accept(","):
                continue
            self.expect(")")
            return

    def add_decl(self, mod, d):
        key = (d.scope, d.name)
        old = mod.decls.get(key)
        if old is not None and old.port and not d.port:
            # non-ANSI: 'reg [7:0] q;' after 'output q;' completes the port declaration
            if d.rng is not None:
                old.rng = d.rng
            if d.kind not in ("wire",) or old.kind == "wire":
                old.kind = d.kind if d.kind != "wire" or old.kind == "wire" else old.kind
            old.dims = old.dims or d.dims
            old.attrs.update(d.attrs)
            old.syn.update(d.syn)
            return old
        if old is not None and not d.port and old.dir is None and old.kind == "wire" and d.kind != "wire":
            pass
        mod.decls[key] = d
        mod.all_decl_list.append(d)
        return d

    # ------------------------------------------------------------------ module items
    def parse_item(self, mod, items, scope):
        t = self.peek()
        ln = t.line
        if t.k == "eof":
            raise self.err("unexpected end of file")
        iattrs = self.attrs_here()
        tt = t.t
        if t.k == "id" and tt in ("parameter", "localparam"):
            self.parse_param_decl(mod, items, scope)
            return
        if t.k == "id" and tt in ("input", "output", "inout"):
            self.parse_port_decl(mod, scope, iattrs)
            return
        if t.k == "id" and tt in NET_KW + VAR_KW:
            self.parse_decl(mod, items, scope, iattrs)
            return
        if t.k == "id" and tt == "genvar":
            self.nxt()
            while True:
                nm = self.ident()
                d = Decl(nm, "genvar", ln, self.path, scope, mod)
                self.add_decl(mod, d)
                if self.accept(","):
                    continue
                break
            self.expect(";")
            return
        if t.k == "id" and tt == "assign":
            self.nxt()
            if self.at("#"):
                self.nxt()
                self.parse_delay()
            while True:
                lhs = self.parse_lvalue()
                self.expect("=")
                rhs = self.parse_expr()
                items.append(IAssign(lhs, rhs, ln))
                if self.accept(","):
                    continue
                break
            self.expect(";")
            return
        if t.k == "id" and tt in ("always", "always_ff", "always_comb", "always_latch"):
            self.nxt()
            events = []
            if tt == "always_comb":
                events = [("star", None)]
            elif tt == "always_latch":
                events = [("star", None)]
            elif self.at("@"):
                events = self.parse_event_control()
            body = self.parse_stmt(scope)
            items.append(IAlways(events, body, ln, iattrs))
            return
        if t.k == "id" and tt in ("initial", "final"):
            self.nxt()
            body = self.parse_stmt(scope)
            items.append(IInitial(body, ln))
            return
        if t.k == "id" and tt == "function":
            f = self.parse_function(mod, scope)
            mod.funcs[f.name] = f
            items.append(IFuncItem(f))
            return
        if t.k == "id" and tt == "task":
            while not self.at("endtask"):
                if self.peek().k == "eof":
                    raise self.err("unterminated task")
                self.nxt()
            self.nxt()
            return
        if t.k == "id" and tt == "generate":
            self.nxt()
            while not self.at("endgenerate"):
                if self.peek().k == "eof":
                    raise self.err("missing endgenerate")
                self.parse_item(mod, items, scope)
            self.nxt()
            return
        if t.k == "id" and tt == "endgenerate":
            self.nxt()
            return
        if t.k == "id" and tt == "defparam":
            self.skip_to_semi()
            return
        if t.k == "id" and tt.startswith("$"):          # elaboration system task ($error, $fatal, $info ...)
            self.skip_to_semi()
            return
        if t.k == "id" and tt == "specify":
            while not self.at("endspecify"):
                if self.peek().k == "eof":
                    raise self.err("unterminated specify")
                self.nxt()
            self.nxt()
            return
        if t.k == "id" and tt == "typedef":
            raise self.err("typedef is not supported by the front end")
        if t.k == "id" and tt == "for":
            items.append(self.parse_gen_for(mod, scope))
            return
        if t.k == "id" and tt == "if":
            items.append(self.parse_gen_if(mod, scope))
            return
        if t.k == "id" and tt == "case":
            items.append(self.parse_gen_case(mod, scope))
            return
        if t.k == "id" and tt == "begin":
            label, sub = self.parse_gen_block(mod, scope)
            items.append(IGenBlock(label, sub, ln))
            return
        if t.k == "id" and tt in GATE_KW:
            # gate primitive: treat as an instance with positional connections
            self.nxt()
            iname = None
            if self.peek().k == "id" and self.peek(1).t == "(":
                iname = self.ident()
            self.expect("(")
            conns = []
            while True:
                conns.append((None, self.parse_expr() if not self.at(",") and not self.at(")") else None))
                if self.accept(","):
                    continue
                break
            self.expect(")")
            self.expect(";")
            items.append(IInst(tt, [], iname or ("_g%d" % ln), None, conns, ln, iattrs, {}))
            return
        if t.k == "id":
            self.parse_instance(mod, items, scope, iattrs)
            return
        if t.k == "op" and tt == ";":
            self.nxt()
            return
        raise self.err("unexpected token at module level")

    def parse_param_decl(self, mod, items, scope):
        local = self.nxt().t == "localparam"
        self.parse_type_prefix()
        if self.at("["):
            self.parse_range()
        while True:
            ln = self.peek().line
            name = self.ident()
            self.expect("=")
            e = self.parse_expr()
            p = Param(name, e, local, ln, scope)
            mod.params.append(p)
            items.append(IParam(p))
            if not local and not scope:
                mod.param_ports.append(name)
            if self.accept(","):
                continue
            break
        self.expect(";")

    def parse_port_decl(self, mod, scope, iattrs):
        dr = self.nxt().t
        kind, rng, signed = "wire", None, False
        if self.at_any(NET_KW + VAR_KW):
            kind = self.nxt().t
        k2, sg = self.parse_type_prefix()
        if k2:
            kind = k2
        signed = sg
        rng = self.parse_range_opt()
        while True:
            ln = self.peek().line
            name = self.ident()
            d = Decl(name, kind, ln, self.path, scope, mod)
            d.dir, d.rng, d.signed, d.port = dr, rng, signed, True
            d.attrs = dict(iattrs)
            while self.at("["):
                d.dims.append(self.parse_range())
            d.syn = self.syn_here()
            if self.accept("="):
                d.init = self.parse_expr()
            key = (scope, name)
            old = mod.decls.get(key)
            if old is not None:
                old.dir = dr
                old.port = True
                if rng is not None:
                    old.rng = rng
                if kind != "wire":
                    old.kind = kind
                old.attrs.update(d.attrs)
                old.syn.update(d.syn)
            else:
                mod.decls[key] = d
                mod.all_decl_list.append(d)
            if self.accept(","):
                continue
            break
        self.expect(";")

    def parse_decl(self, mod, items, scope, iattrs):
        kind = self.nxt().t
        signed = False
        if self.at("signed"):
            self.nxt()
            signed = True
        elif self.at("unsigned"):
            self.nxt()
        if kind in NET_KW and self.at_any(NET_KW):      # e.g. 'wire logic'
            self.nxt()
        rng = self.parse_range_opt()
        if self.at("#"):                                # net delay
            self.nxt()
            self.parse_delay()
        while True:
            ln = self.peek().line
            name = self.ident()
            d = Decl(name, kind, ln, self.path, scope, mod)
            d.signed, d.rng = signed, rng
            d.attrs = dict(iattrs)
            while self.at("["):
                d.dims.append(self.parse_range())
            syn = self.syn_here()
            init = None
            if self.accept("="):
                init = self.parse_expr()
                syn.update(self.syn_here())
            d.syn = syn
            d.init = init
            self.add_decl(mod, d)
            if init is not None and kind in NET_KW:
                items.append(IAssign(("id", name), init, ln))
            if self.accept(","):
                continue
            break
        self.expect(";")

    def parse_delay(self):
        if self.accept("("):
            self.parse_expr()
            while self.accept(","):
                self.parse_expr()
            self.expect(")")
        else:
            t = self.nxt()
            if t.k not in ("num", "id"):
                raise self.err("delay expected", t)

    def parse_instance(self, mod, items, scope, iattrs):
        t0 = self.nxt()
        mtype = t0.t
        pov = []
        if self.at("#"):
            self.nxt()
            self.expect("(")
            if not self.at(")"):
                while True:
                    if self.at("."):
                        self.nxt()
                        nm = self.ident()
                        self.expect("(")
                        e = None if self.at(")") else self.parse_expr()
                        self.expect(")")
                        pov.append((nm, e))
                    else:
                        pov.append((None, self.parse_expr()))
                    if self.accept(","):
                        continue
                    break
            self.expect(")")
        while True:
            ln = self.peek().line
            iname = self.ident()
            rng = self.parse_range_opt()
            self.expect("(")
            conns = []
            if not self.at(")"):
                while True:
                    if self.at("."):
                        self.nxt()
                        if self.at("*"):
                            self.nxt()
                            conns.append(("*", None))
                        else:
                            nm = self.ident()
                            if self.at("("):
                                self.nxt()
                                e = None if self.at(")") else self.parse_expr()
                                self.expect(")")
                            else:
                                e = ("id", nm)
                            conns.append((nm, e))
                    elif self.at(",") or self.at(")"):
                        conns.append((None, None))
                    else:
                        conns.append((None, self.parse_expr()))
                    if self.accept(","):
                        continue
                    break
            self.expect(")")
            isyn = self.syn_here()
            items.append(IInst(mtype, pov, iname, rng, conns, ln, iattrs, isyn))
            if self.accept(","):
                continue
            break
        self.expect(";")

    def parse_function(self, mod, scope):
        kw = self.nxt()
        f = Func("", kw.line)
        while self.at_any(("automatic", "static")):
            self.nxt()
        if self.at("signed"):
            self.nxt()
        if self.at("integer") or self.at("real") or self.at("time"):
            f.rng = (("n", None, 31, "31"), ("n", None, 0, "0"))
            self.nxt()
        elif self.at("["):
            f.rng = self.parse_range()
        f.name = self.ident()
        fscope = scope + ("_fn_" + f.name,)
        if self.accept("("):
            if not self.at(")"):
                cur = None
                while True:
                    if self.at_any(("input", "output", "inout")):
                        cur = {"dir": self.nxt().t, "rng": None}
                        self.parse_type_prefix()
                        cur["rng"] = self.parse_range_opt()
                    elif self.at("[") and cur is not None:
                        cur["rng"] = self.parse_range_opt()
                    elif cur is None:
                        cur = {"dir": "input", "rng": None}
                        self.parse_type_prefix()
                        cur["rng"] = self.parse_range_opt()
                    ln = self.peek().line
                    nm = self.ident()
                    d = Decl(nm, "reg", ln, self.path, fscope, mod)
                    d.dir, d.rng, d.port = cur["dir"], cur["rng"], True
                    mod.decls[(fscope, nm)] = d
                    f.ports.append(nm)
                    if self.accept(","):
                        continue
                    break
            self.expect(")")
        self.expect(";")
        # old-style declarations then statements
        while self.at_any(("input", "output", "inout", "reg", "integer", "real", "time", "parameter", "localparam", "wire")):
            kw2 = self.nxt().t
            rng = None
            if kw2 in ("parameter", "localparam"):
                self.parse_type_prefix()
                rng = self.parse_range_opt()
                while True:
                    ln = self.peek().line
                    nm = self.ident()
                    self.expect("=")
                    e = self.parse_expr()
                    p = Param(nm, e, True, ln, fscope)
                    mod.params.append(p)
                    if self.accept(","):
                        continue
                    break
                self.expect(";")
                continue
            k2, sg = self.parse_type_prefix()
            if self.at("["):
                rng = self.parse_range()
            elif kw2 == "integer":
                rng = (("n", None, 31, "31"), ("n", None, 0, "0"))
            while True:
                ln = self.peek().line
                nm = self.ident()
                d = Decl(nm, "reg" if kw2 in ("input", "output", "inout") else kw2, ln, self.path, fscope, mod)
                d.dir = kw2 if kw2 in ("input", "output", "inout") else None
                d.rng = rng
                if kw2 in ("input", "output", "inout"):
                    d.port = True
                    f.ports.append(nm)
                mod.decls[(fscope, nm)] = d
                while self.at("["):
                    d.dims.append(self.parse_range())
                if self.accept("="):
                    self.parse_expr()
                if self.accept(","):
                    continue
                break
            self.expect(";")
        stmts = []
        while not self.at("endfunction"):
            if self.peek().k == "eof":
                raise self.err("unterminated function")
            stmts.append(self.parse_stmt(fscope))
        self.nxt()
        f.body = stmts
        f.scope = fscope
        return f

    # ------------------------------------------------------------------ generate constructs
    def parse_gen_block(self, mod, scope):
        """begin [: label] items end -> (label, items); declarations go to the block scope"""
        self.expect("begin")
        label = None
        if self.accept(":"):
            label = self.ident()
        if label is None:
            self.nblk += 1
            label = "_gb%d" % self.nblk
        bscope = scope + (label,)
        mod.gen_scopes.add(bscope)
        sub = []
        while not self.at("end"):
            if self.peek().k == "eof":
                raise self.err("missing end of generate block")
            self.parse_item(mod, sub, bscope)
        self.nxt()
        if self.accept(":"):
            self.ident()
        return label, sub

    def parse_gen_body(self, mod, scope, fallback_label):
        """a generate-if/for/case body: a begin-end block or a single item"""
        if self.at("begin"):
            return self.parse_gen_block(mod, scope)
        sub = []
        mod.gen_scopes.add(scope + (fallback_label,))
        self.parse_item(mod, sub, scope + (fallback_label,))
        return fallback_label, sub

    def parse_gen_for(self, mod, scope):
        ln = self.nxt().line
        self.expect("(")
        if self.at("genvar"):
            self.nxt()
            d = Decl(self.peek().t, "genvar", ln, self.path, scope, mod)
            self.add_decl(mod, d)
        var = self.ident()
        self.expect("=")
        init = self.parse_expr()
        self.expect(";")
        cond = self.parse_expr()
        self.expect(";")
        self.ident()
        self.expect("=")
        step = self.parse_expr()
        self.expect(")")
        label, sub = self.parse_gen_body(mod, scope, "_gf%d" % ln)
        return IGenFor(var, init, cond, step, label, sub, ln)

    def parse_gen_if(self, mod, scope):
        ln = self.nxt().line
        self.expect("(")
        cond = self.parse_expr()
        self.expect(")")
        tl, ti = self.parse_gen_body(mod, scope, "_gt%d" % ln)
        el, ei = None, []
        if self.accept("else"):
            el, ei = self.parse_gen_body(mod, scope, "_ge%d" % ln)
        return IGenIf(cond, tl, ti, el, ei, ln)

    def parse_gen_case(self, mod, scope):
        ln = self.nxt().line
        self.expect("(")
        e = self.parse_expr()
        self.expect(")")
        arms = []
        while not self.at("endcase"):
            if self.peek().k == "eof":
                raise self.err("unterminated generate case")
            alt_line = self.peek().line
            if self.accept("default"):
                self.accept(":")
                labels = None
            else:
                labels = [self.parse_expr()]
                while self.accept(","):
                    labels.append(self.parse_expr())
                self.expect(":")
            lab, sub = self.parse_gen_body(mod, scope, "_gc%d" % alt_line)
            arms.append((labels, lab, sub))
        self.nxt()
        return IGenCase(e, arms, ln)

    # ------------------------------------------------------------------ statements
    def parse_event_control(self):
        self.expect("@")
        if self.at("*"):
            self.nxt()
            return [("star", None)]
        self.expect("(")
        if self.at("*"):
            self.nxt()
            self.expect(")")
            return [("star", None)]
        evs = []
        while True:
            edge = "lvl"
            if self.at("posedge"):
                self.nxt()
                edge = "pos"
            elif self.at("negedge"):
                self.nxt()
                edge = "neg"
            e = self.parse_expr()
            evs.append((edge, e))
            if self.at("or") or self.at(","):
                self.nxt()
                continue
            break
        self.expect(")")
        return evs

    def parse_stmt(self, scope):
        t = self.peek()
        ln = t.line
        self.attrs_here()
        if t.k == "op" and t.t == ";":
            self.nxt()
            return SNop(ln)
        if t.k == "id" and t.t == "begin":
            self.nxt()
            label = None
            if self.accept(":"):
                label = self.ident()
            bscope = scope + ((label,) if label else ())
            if self.at_any(DECL_KW):
                if not label:
                    self.nblk += 1
                    bscope = scope + ("_sb%d" % self.nblk,)
                while self.at_any(DECL_KW):
                    self.parse_local_decl(bscope)
            stmts = []
            while not self.at("end"):
                if self.peek().k == "eof":
                    raise self.err("missing end")
                stmts.append(self.parse_stmt(bscope))
            self.nxt()
            if self.accept(":"):
                self.ident()
            return SBlock(stmts, label, bscope, ln)
        if t.k == "id" and t.t == "if":
            self.nxt()
            self.expect("(")
            c = self.parse_expr()
            self.expect(")")
            th = self.parse_stmt(scope)
            el = None
            if self.accept("else"):
                el = self.parse_stmt(scope)
            return SIf(c, th, el, ln)
        if t.k == "id" and t.t in ("unique", "unique0", "priority"):
            self.nxt()
            return self.parse_stmt(scope)
        if t.k == "id" and t.t in ("case", "casez", "casex"):
            kind = self.nxt().t
            self.expect("(")
            e = self.parse_expr()
            self.expect(")")
            arms = []
            while not self.at("endcase"):
                if self.peek().k == "eof":
                    raise self.err("missing endcase")
                if self.accept("default"):
                    self.accept(":")
                    labels = None
                else:
                    labels = [self.parse_expr()]
                    while self.accept(","):
                        labels.append(self.parse_expr())
                    self.expect(":")
                arms.append((labels, self.parse_stmt(scope)))
            self.nxt()
            return SCase(kind, e, arms, ln)
        if t.k == "id" and t.t == "for":
            self.nxt()
            self.expect("(")
            init = self.parse_assign_core()
            self.expect(";")
            c = self.parse_expr()
            self.expect(";")
            step = self.parse_assign_core()
            self.expect(")")
            body = self.parse_stmt(scope)
            return SFor(init, c, step, body, ln)
        if t.k == "id" and t.t in ("while", "repeat"):
            kind = self.nxt().t
            self.expect("(")
            c = self.parse_expr()
            self.expect(")")
            return SLoop(kind, c, self.parse_stmt(scope), ln)
        if t.k == "id" and t.t == "forever":
            self.nxt()
            return SLoop("forever", None, self.parse_stmt(scope), ln)
        if t.k == "id" and t.t == "wait":
            self.nxt()
            self.expect("(")
            c = self.parse_expr()
            self.expect(")")
            return SLoop("wait", c, self.parse_stmt(scope), ln)
        if t.k == "id" and t.t == "disable":
            self.skip_to_semi()
            return SNop(ln)
        if t.k == "op" and t.t == "@":
            evs = self.parse_event_control()
            return SEvent(evs, self.parse_stmt(scope), ln)
        if t.k == "op" and t.t == "#":
            self.nxt()
            self.parse_delay()
            return self.parse_stmt(scope)
        if t.k == "id" and t.t in ("assign", "force", "release", "deassign"):
            self.nxt()
            a = self.parse_assign_core()
            self.expect(";")
            return a
        if t.k == "id" and (t.t.startswith("$") or self.peek(1).t == "(") and not (self.peek(1).t in ("=", "<=", "[")):
            name = self.nxt().t
            args = []
            if self.accept("("):
                if not self.at(")"):
                    while True:
                        args.append(self.parse_expr() if not self.at(",") else None)
                        if self.accept(","):
                            continue
                        break
                self.expect(")")
            self.expect(";")
            return SCall(name, args, ln)
        if t.k == "id" and self.peek(1).t == ";" and not t.t.startswith("$"):
            self.nxt()
            self.nxt()
            return SCall(t.t, [], ln)
        a = self.parse_assign_core()
        self.expect(";")
        return a

    def parse_local_decl(self, scope):
        """declaration inside a begin-end block"""
        ln = self.peek().line
        kw = self.nxt().t
        if kw in ("parameter", "localparam"):
            self.parse_type_prefix()
            self.parse_range_opt()
            while True:
                nm = self.ident()
                self.expect("=")
                e = self.parse_expr()
                self._cur_mod.params.append(Param(nm, e, True, ln, scope))
                if self.accept(","):
                    continue
                break
            self.expect(";")
            return
        signed = False
        if self.at("signed"):
            self.nxt()
            signed = True
        rng = self.parse_range_opt()
        while True:
            l2 = self.peek().line
            nm = self.ident()
            d = Decl(nm, kw, l2, self.path, scope, self._cur_mod)
            d.rng, d.signed = rng, signed
            while self.at("["):
                d.dims.append(self.parse_range())
            if self.accept("="):
                d.init = self.parse_expr()
            self._cur_mod.decls[(scope, nm)] = d
            self._cur_mod.all_decl_list.append(d)
            if self.accept(","):
                continue
            break
        self.expect(";")

    def parse_assign_core(self):
        ln = self.peek().line
        if self.at_any(("integer", "int", "genvar")):
            self.nxt()
        lhs = self.parse_lvalue()
        if self.at("="):
            self.nxt()
            blocking = True
        elif self.at("<="):
            self.nxt()
            blocking = False
        else:
            raise self.err("assignment operator expected")
        if self.at("#"):
            self.nxt()
            self.parse_delay()
        elif self.at("@") or self.at("repeat"):
            raise self.err("intra-assignment event control is not supported")
        rhs = self.parse_expr()
        return SAssign(lhs, rhs, blocking, ln)

    # ------------------------------------------------------------------ expressions
    def parse_lvalue(self):
        if self.at("{"):
            return self.parse_primary()
        t = self.peek()
        if t.k != "id":
            raise self.err("lvalue expected")
        return self.parse_primary(no_call=True)

    def parse_expr(self):
        c = self.parse_binary(1)
        if self.at("?"):
            self.nxt()
            a = self.parse_expr()
            self.expect(":")
            b = self.parse_expr()
            return ("t", c, a, b)
        return c

    def parse_binary(self, minp):
        lhs = self.parse_unary()
        while True:
            t = self.peek()
            if t.k != "op" or t.t not in BINPREC:
                break
            p = BINPREC[t.t]
            if p < minp:
                break
            self.nxt()
            rhs = self.parse_binary(p + 1)
            lhs = ("b", t.t, lhs, rhs)
        return lhs

    def parse_unary(self):
        t = self.peek()
        if t.k == "op" and t.t in UNARY:
            self.nxt()
            e = self.parse_unary()
            return ("u", t.t, e)
        return self.parse_primary()

    def parse_primary(self, no_call=False):
        t = self.nxt()
        if t.k == "num":
            w, v = parse_num(t.t)
            return ("n", w, v, t.t)
        if t.k == "str":
            return ("s", t.t)
        if t.k == "op" and t.t == "(":
            e = self.parse_expr()
            if self.at(":"):                       # (min:typ:max)
                self.nxt()
                e = self.parse_expr()
                self.expect(":")
                self.parse_expr()
            self.expect(")")
            return e
        if t.k == "op" and t.t == "{":
            e1 = self.parse_expr()
            if self.at("{"):                       # replication {n{...}}
                self.nxt()
                items = [self.parse_expr()]
                while self.accept(","):
                    items.append(self.parse_expr())
                self.expect("}")
                self.expect("}")
                return ("rep", e1, items)
            items = [e1]
            while self.accept(","):
                items.append(self.parse_expr())
            self.expect("}")
            return ("cat", items)
        if t.k == "id":
            name = t.t
            while self.at(".") and self.peek(1).k == "id":
                self.nxt()
                name = name + "." + self.nxt().t
            if not no_call and self.at("("):
                self.nxt()
                args = []
                if not self.at(")"):
                    while True:
                        args.append(self.parse_expr())
                        if self.accept(","):
                            continue
                        break
                self.expect(")")
                return ("call", name, args)
            if name.startswith("$") and not self.at("("):
                return ("call", name, [])
            base = ("id", name)
            while self.at("["):
                self.nxt()
                e1 = self.parse_expr()
                if self.accept(":"):
                    e2 = self.parse_expr()
                    self.expect("]")
                    base = ("rg", base, e1, e2)
                elif self.at("+:") or self.at("-:"):
                    op = self.nxt().t
                    w = self.parse_expr()
                    self.expect("]")
                    base = ("ip", base, e1, op, w)
                else:
                    self.expect("]")
                    base = ("ix", base, e1)
            return base
        raise self.err("expression expected", t)


class SrcFile(object):
    """parse result of one file"""

    def __init__(self, path, mods, toks, attrs, syns):
        self.path, self.mods, self.toks, self.attrs, self.syns = path, mods, toks, attrs, syns

    def line_of(self, idx):
        if not self.toks:
            return 0
        return self.toks[min(idx, len(self.toks) - 1)].line


def parse_text(text, path, defines=None):
    toks, attrs, syns = lex(text, path, defines)
    p = Parser(toks, attrs, syns, path)
    mods = p.parse_file()
    return SrcFile(path, mods, toks, attrs, syns)


def parse_file(path, defines=None):
    with open(path, "r", errors="replace") as f:
        text = f.read()
    return parse_text(text, path, defines)


# =============================================================================================== AST helpers
def ast_children(e):
    k = e[0]
    if k in ("n", "s", "id"):
        return []
    if k == "ix":
        return [e[1], e[2]]
    if k == "rg":
        return [e[1], e[2], e[3]]
    if k == "ip":
        return [e[1], e[2], e[4]]
    if k == "cat":
        return list(e[1])
    if k == "rep":
        return [e[1]] + list(e[2])
    if k == "u":
        return [e[2]]
    if k == "b":
        return [e[2], e[3]]
    if k == "t":
        return [e[1], e[2], e[3]]
    if k == "call":
        return list(e[2])
    return []


def ast_ids(e, out=None):
    """identifier names read by an expression (selects included, hierarchical names as written)"""
    if out is None:
        out = []
    if e is None:
        return out
    if e[0] == "id":
        out.append(e[1])
    for c in ast_children(e):
        ast_ids(c, out)
    return out


def ast_text(e):
    """compact text of an expression (for reports)"""
    if e is None:
        return ""
    k = e[0]
    if k == "n":
        return e[3]
    if k == "s":
        return e[1]
    if k == "id":
        return e[1]
    if k == "ix":
        return "%s[%s]" % (ast_text(e[1]), ast_text(e[2]))
    if k == "rg":
        return "%s[%s:%s]" % (ast_text(e[1]), ast_text(e[2]), ast_text(e[3]))
    if k == "ip":
        return "%s[%s%s%s]" % (ast_text(e[1]), ast_text(e[2]), e[3], ast_text(e[4]))
    if k == "cat":
        return "{%s}" % ",".join(ast_text(x) for x in e[1])
    if k == "rep":
        return "{%s{%s}}" % (ast_text(e[1]), ",".join(ast_text(x) for x in e[2]))
    if k == "u":
        return "%s%s" % (e[1], ast_text(e[2]))
    if k == "b":
        return "(%s %s %s)" % (ast_text(e[2]), e[1], ast_text(e[3]))
    if k == "t":
        return "(%s ? %s : %s)" % (ast_text(e[1]), ast_text(e[2]), ast_text(e[3]))
    if k == "call":
        return "%s(%s)" % (e[1], ",".join(ast_text(x) for x in e[2]))
    return "?"


def lhs_bases(e, out=None):
    """declared names written by an lvalue expression (index / select expressions are NOT included)"""
    if out is None:
        out = []
    k = e[0]
    if k == "id":
        out.append(e[1])
    elif k in ("ix", "rg", "ip"):
        lhs_bases(e[1], out)
    elif k == "cat":
        for x in e[1]:
            lhs_bases(x, out)
    return out


def lhs_selects(e, out=None):
    """expressions read while forming an lvalue (index / select expressions)"""
    if out is None:
        out = []
    k = e[0]
    if k == "ix":
        lhs_selects(e[1], out)
        out.append(e[2])
    elif k == "rg":
        lhs_selects(e[1], out)
        out.extend([e[2], e[3]])
    elif k == "ip":
        lhs_selects(e[1], out)
        out.extend([e[2], e[4]])
    elif k == "cat":
        for x in e[1]:
            lhs_selects(x, out)
    return out


def iter_items(items, scope=()):
    """yield (item, scope) for every leaf item, descending into ALL arms of generate constructs"""
    for it in items:
        if isinstance(it, IGenBlock):
            for r in iter_items(it.items, scope + (it.label,)):
                yield r
        elif isinstance(it, IGenFor):
            for r in iter_items(it.items, scope + (it.label,)):
                yield r
        elif isinstance(it, IGenIf):
            for r in iter_items(it.titems, scope + (it.tlabel,)):
                yield r
            if it.elabel is not None:
                for r in iter_items(it.eitems, scope + (it.elabel,)):
                    yield r
        elif isinstance(it, IGenCase):
            for _labels, lab, sub in it.arms:
                for r in iter_items(sub, scope + (lab,)):
                    yield r
        else:
            yield it, scope


def walk_stmt(s, scope, loop, fn_assign, fn_expr, fn_call=None):
    """walk a statement tree: fn_assign(SAssign, scope, loopdepth), fn_expr(expr, scope) for conditions / labels"""
    if s is None:
        return
    if isinstance(s, SBlock):
        for x in s.stmts:
            walk_stmt(x, s.scope, loop, fn_assign, fn_expr, fn_call)
    elif isinstance(s, SAssign):
        fn_assign(s, scope, loop)
    elif isinstance(s, SIf):
        fn_expr(s.cond, scope)
        walk_stmt(s.t, scope, loop, fn_assign, fn_expr, fn_call)
        walk_stmt(s.e, scope, loop, fn_assign, fn_expr, fn_call)
    elif isinstance(s, SCase):
        fn_expr(s.expr, scope)
        for labels, st in s.arms:
            for lb in (labels or []):
                fn_expr(lb, scope)
            walk_stmt(st, scope, loop, fn_assign, fn_expr, fn_call)
    elif isinstance(s, SFor):
        fn_assign(s.init, scope, loop + 1)
        fn_expr(s.cond, scope)
        fn_assign(s.step, scope, loop + 1)
        walk_stmt(s.body, scope, loop + 1, fn_assign, fn_expr, fn_call)
    elif isinstance(s, SLoop):
        if s.cond is not None:
            fn_expr(s.cond, scope)
        walk_stmt(s.body, scope, loop + 1, fn_assign, fn_expr, fn_call)
    elif isinstance(s, SEvent):
        walk_stmt(s.stmt, scope, loop, fn_assign, fn_expr, fn_call)
    elif isinstance(s, SCall):
        if fn_call is not None:
            fn_call(s, scope, loop)
        for a in s.args:
            if a is not None:
                fn_expr(a, scope)


# =============================================================================================== constant evaluation
def clog2(v):
    n, x = 0, 1
    while x < v:
        x <<= 1
        n += 1
    return n


def ceval(e, env, depth=0):
    """constant-fold an expression with the integer environment env; None = not a constant / unresolved"""
    if e is None:
        return None
    k = e[0]
    if k == "n":
        return e[2]
    if k == "id":
        v = env.get(e[1])
        return v if isinstance(v, int) else None
    if k == "u":
        a = ceval(e[2], env, depth)
        if a is None:
            return None
        op = e[1]
        if op == "-":
            return -a
        if op == "+":
            return a
        if op == "!":
            return int(not a)
        if op == "~":
            return ~a
        return None                       # reduction operators need a width
    if k == "b":
        a = ceval(e[2], env, depth)
        b = ceval(e[3], env, depth)
        op = e[1]
        if op == "&&":
            if a is not None and b is not None:
                return int(bool(a) and bool(b))
            if (a == 0) or (b == 0):
                return 0
            return None
        if op == "||":
            if a is not None and b is not None:
                return int(bool(a) or bool(b))
            if (a is not None and a != 0) or (b is not None and b != 0):
                return 1
            return None
        if a is None or b is None:
            return None
        try:
            if op == "+":
                return a + b
            if op == "-":
                return a - b
            if op == "*":
                return a * b
            if op == "/":
                return int(a / b) if (a < 0) != (b < 0) else a // b
            if op == "%":
                return (abs(a) % abs(b)) * (1 if a >= 0 else -1)
            if op == "**":
                return a ** b if b >= 0 else None
            if op in ("<<", "<<<"):
                return a << b
            if op in (">>", ">>>"):
                return a >> b
            if op in ("==", "==="):
                return int(a == b)
            if op in ("!=", "!=="):
                return int(a != b)
            if op == "<":
                return int(a < b)
            if op == "<=":
                return int(a <= b)
            if op == ">":
                return int(a > b)
            if op == ">=":
                return int(a >= b)
            if op == "&":
                return a & b
            if op == "|":
                return a | b
            if op == "^":
                return a ^ b
            if op in ("~^", "^~"):
                return ~(a ^ b)
        except (ZeroDivisionError, ValueError, OverflowError):
            return None
        return None
    if k == "t":
        c = ceval(e[1], env, depth)
        if c is None:
            a, b = ceval(e[2], env, depth), ceval(e[3], env, depth)
            return a if (a is not None and a == b) else None
        return ceval(e[2] if c else e[3], env, depth)
    if k == "call":
        name = e[1]
        args = [ceval(a, env, depth) for a in e[2]]
        if name == "$clog2" and len(args) == 1 and args[0] is not None:
            return clog2(args[0])
        if name in ("$signed", "$unsigned") and len(args) == 1:
            return args[0]
        if name in ("$max",) and args and None not in args:
            return max(args)
        if name in ("$min",) and args and None not in args:
            return min(args)
        funcs = env.get("__funcs__")
        if funcs and name in funcs and depth < 8 and None not in args:
            return cfunc(funcs[name], args, env, depth + 1)
        return None
    if k in ("rg", "ix", "ip"):
        base = ceval(e[1], env, depth)
        if base is None:
            return None
        if k == "ix":
            i = ceval(e[2], env, depth)
            return None if i is None else (base >> i) & 1
        if k == "rg":
            msb, lsb = ceval(e[2], env, depth), ceval(e[3], env, depth)
            if msb is None or lsb is None:
                return None
            return (base >> lsb) & ((1 << (msb - lsb + 1)) - 1)
        st, w = ceval(e[2], env, depth), ceval(e[4], env, depth)
        if st is None or w is None:
            return None
        lo = st if e[3] == "+:" else st - w + 1
        return (base >> lo) & ((1 << w) - 1)
    if k == "cat":
        v, ok = 0, True
        for x in e[1]:
            w = ewidth_const(x)
            xv = ceval(x, env, depth)
            if w is None or xv is None:
                return None
            v = (v << w) | (xv & ((1 << w) - 1))
        return v if ok else None
    if k == "rep":
        n = ceval(e[1], env, depth)
        if n is None:
            return None
        inner = ("cat", e[2])
        w = ewidth_const(inner)
        iv = ceval(inner, env, depth)
        if w is None or iv is None:
            return None
        v = 0
        for _ in range(n):
            v = (v << w) | iv
        return v
    return None


def ewidth_const(e):
    """width of a sized constant expression, else None"""
    if e[0] == "n":
        return e[1]
    if e[0] == "cat":
        tot = 0
        for x in e[1]:
            w = ewidth_const(x)
            if w is None:
                return None
            tot += w
        return tot
    return None


def cfunc(func, args, env, depth):
    """interpret a small constant function (integer arithmetic, for loops); None when it cannot be evaluated"""
    local = dict(env)
    for nm, a in zip(func.ports, args):
        local[nm] = a
    local[func.name] = 0
    steps = [0]

    def run(s):
        if s is None:
            return True
        steps[0] += 1
        if steps[0] > 20000:
            return False
        if isinstance(s, SBlock):
            for x in s.stmts:
                if not run(x):
                    return False
            return True
        if isinstance(s, SAssign):
            if s.lhs[0] != "id":
                return False
            v = ceval(s.rhs, local, depth)
            if v is None:
                return False
            local[s.lhs[1]] = v
            return True
        if isinstance(s, SIf):
            c = ceval(s.cond, local, depth)
            if c is None:
                return False
            return run(s.t if c else s.e)
        if isinstance(s, SFor):
            if not run(s.init):
                return False
            while True:
                c = ceval(s.cond, local, depth)
                if c is None:
                    return False
                if not c:
                    return True
                if not run(s.body) or not run(s.step):
                    return False
                if steps[0] > 20000:
                    return False
        if isinstance(s, SCase):
            v = ceval(s.expr, local, depth)
            if v is None:
                return False
            dflt = None
            for labels, st in s.arms:
                if labels is None:
                    dflt = st
                    continue
                for lb in labels:
                    lv = ceval(lb, local, depth)
                    if lv is None:
                        return False
                    if lv == v:
                        return run(st)
            return run(dflt) if dflt is not None else True
        if isinstance(s, (SNop,)):
            return True
        return False

    for st in func.body:
        if not run(st):
            return None
    r = local.get(func.name)
    return r if isinstance(r, int) else None


def decl_width(d, env):
    if d.kind == "integer":
        return 32
    if d.rng is None:
        return 1
    a = ceval(d.rng[0], env)
    b = ceval(d.rng[1], env) if d.rng[1] is not None else 0
    if a is None or b is None:
        return None
    return abs(a - b) + 1


def dim_size(dim, env):
    a = ceval(dim[0], env)
    if dim[1] is None:
        return a
    b = ceval(dim[1], env)
    if a is None or b is None:
        return None
    return abs(a - b) + 1


def decl_depth(d, env):
    if not d.dims:
        return 1
    tot = 1
    for dim in d.dims:
        sz = dim_size(dim, env)
        if sz is None:
            return None
        tot *= sz
    return tot


def expr_params(e, env_names):
    """identifiers of e that are parameters (names in env_names)"""
    return sorted(set(n for n in ast_ids(e) if n in env_names))


# =============================================================================================== library / elaboration
class Lib(object):
    """modules by name from a set of parsed files"""

    def __init__(self):
        self.mods = {}
        self.files = {}
        self.dups = []

    def add(self, sf):
        self.files[sf.path] = sf
        for m in sf.mods:
            if m.name in self.mods and self.mods[m.name].path != m.path:
                self.dups.append((m.name, self.mods[m.name].path, m.path))
            self.mods.setdefault(m.name, m)

    def get(self, name):
        return self.mods.get(name)


class Inst(object):
    """one elaborated module instance"""

    def __init__(self, path, mod, parent, iname, item, overrides):
        self.path, self.mod, self.parent, self.iname, self.item = path, mod, parent, iname, item
        self.overrides = overrides            # {param name: int|None} given by the parent
        self.env = {}                         # module-level parameter values
        self.scope_env = {}                   # scope tuple -> env of that generate scope
        self.leaves = []                      # (item, scope, env)
        self.active = set()                   # generate scopes elaborated
        self.children = []
        self.trips = {}                       # generate-for scope -> trip count (None unknown)

    def label(self):
        return self.path if self.path else "<top>"


def trip_count(it, env):
    """number of iterations of a generate-for (None when not computable)"""
    i0 = ceval(it.init, env)
    if i0 is None:
        return None
    e = dict(env)
    n = 0
    v = i0
    while n < 4096:
        e[it.var] = v
        c = ceval(it.cond, e)
        if c is None:
            return None
        if not c:
            return n
        n += 1
        nv = ceval(it.step, e)
        if nv is None:
            return None
        v = nv
    return None


def flatten(inst):
    """evaluate parameters in textual order and expand the generate constructs of an instance"""
    mod = inst.mod
    env = {}
    if mod.funcs:
        env["__funcs__"] = mod.funcs
    inst.scope_env[()] = env
    inst.active.add(())

    def run(items, scope, env):
        for it in items:
            if isinstance(it, IParam):
                p = it.param
                if not p.local and not scope and p.name in inst.overrides:
                    env[p.name] = inst.overrides[p.name]
                else:
                    env[p.name] = ceval(p.expr, env)
            elif isinstance(it, IGenBlock):
                e2 = dict(env)
                inst.scope_env[scope + (it.label,)] = e2
                inst.active.add(scope + (it.label,))
                run(it.items, scope + (it.label,), e2)
            elif isinstance(it, IGenFor):
                e2 = dict(env)
                e2[it.var] = None
                sc = scope + (it.label,)
                inst.scope_env[sc] = e2
                inst.active.add(sc)
                inst.trips[sc] = trip_count(it, env)
                run(it.items, sc, e2)
            elif isinstance(it, IGenIf):
                c = ceval(it.cond, env)
                if c is None or c:
                    sc = scope + (it.tlabel,)
                    e2 = dict(env)
                    inst.scope_env[sc] = e2
                    inst.active.add(sc)
                    run(it.titems, sc, e2)
                if (c is None or not c) and it.elabel is not None:
                    sc = scope + (it.elabel,)
                    e2 = dict(env)
                    inst.scope_env[sc] = e2
                    inst.active.add(sc)
                    run(it.eitems, sc, e2)
            elif isinstance(it, IGenCase):
                v = ceval(it.expr, env)
                taken = False
                for labels, lab, sub in it.arms:
                    hit = False
                    if v is None:
                        hit = True
                    elif labels is None:
                        hit = False                   # default handled after the loop
                    else:
                        for lb in labels:
                            lv = ceval(lb, env)
                            if lv is None or lv == v:
                                hit = True
                    if hit and labels is not None:
                        taken = True
                        sc = scope + (lab,)
                        e2 = dict(env)
                        inst.scope_env[sc] = e2
                        inst.active.add(sc)
                        run(sub, sc, e2)
                for labels, lab, sub in it.arms:
                    if labels is None and (v is None or not taken):
                        sc = scope + (lab,)
                        e2 = dict(env)
                        inst.scope_env[sc] = e2
                        inst.active.add(sc)
                        run(sub, sc, e2)
            else:
                inst.leaves.append((it, scope, env))

    run(mod.items, (), env)
    inst.env = env


def build_tree(lib, top, top_params=None, max_depth=48, unknown=None):
    """elaborate the hierarchy below module `top`; unknown (set) collects module names without a definition"""
    if unknown is None:
        unknown = set()
    m = lib.get(top)
    if m is None:
        raise VSyntax("top module %s not found" % top)
    root = Inst("", m, None, top, None, dict(top_params or {}))
    stack = [root]
    while stack:
        inst = stack.pop()
        flatten(inst)
        if inst.path.count(".") >= max_depth:
            raise VSyntax("hierarchy deeper than %d at %s (recursive instantiation?)" % (max_depth, inst.path))
        for it, scope, env in inst.leaves:
            if not isinstance(it, IInst):
                continue
            cm = lib.get(it.mtype)
            ov = {}
            if cm is not None:
                for j, (nm, ex) in enumerate(it.pov):
                    if ex is None:
                        continue
                    if nm is None:
                        if j < len(cm.param_ports):
                            ov[cm.param_ports[j]] = ceval(ex, env)
                    else:
                        ov[nm] = ceval(ex, env)
            else:
                unknown.add(it.mtype)
            cpath = (inst.path + "." if inst.path else "") + ".".join(scope + (it.iname,)) if False else \
                (inst.path + "." if inst.path else "") + it.iname
            ch = Inst(cpath, cm, inst, it.iname, it, ov)
            ch.scope = scope
            inst.children.append(ch)
            if cm is not None:
                stack.append(ch)
    return root


def walk_tree(inst):
    yield inst
    for c in inst.children:
        if c.mod is not None:
            for x in walk_tree(c):
                yield x


# =============================================================================================== file lists / discovery
VENDOR_PARTS = ("/ip_gowin/", "/simlib/", "/GowinIDE.app/", "prim_sim")
CANON_PART = "/rtl_canonical/"


def read_filelist(path, seen=None):
    """expand a .f list (comments, -f includes); paths relative to the list directory"""
    seen = seen if seen is not None else set()
    path = os.path.realpath(path)
    if path in seen or not os.path.isfile(path):
        return []
    seen.add(path)
    base = os.path.dirname(path)
    out = []
    for raw in open(path, errors="replace"):
        line = raw.split("#", 1)[0].split("//", 1)[0].strip()
        if not line:
            continue
        toks = line.split()
        if toks[0] in ("-f", "-F") and len(toks) > 1:
            out.extend(read_filelist(os.path.join(base, toks[1]) if not os.path.isabs(toks[1]) else toks[1], seen))
        elif toks[0].startswith(("+", "-")):
            continue
        else:
            for t in toks:
                out.append(os.path.realpath(t if os.path.isabs(t) else os.path.join(base, t)))
    return out


def is_vendor(p):
    return any(x in p for x in VENDOR_PARTS)


def discover(src):
    """-> (lint_files, lib_files): P10-owned files to judge, and every file the lists name (for elaboration)"""
    lint, lib = [], []
    for pat in ("rtl_p10/*.v", "rtl_soc/eits_p10_*.v", "rtl_soc/eits_soc_top_p10.v"):
        lint.extend(sorted(glob.glob(os.path.join(src, pat))))
    for lst in ("rtl.f", "engine.f", "filelist.f"):
        for f in read_filelist(os.path.join(src, "rtl_p10", lst)):
            lib.append(f)
            if CANON_PART not in f and not is_vendor(f):
                lint.append(f)
    allf = []
    seen = set()
    for f in lint + lib:
        r = os.path.realpath(f)
        if r not in seen and os.path.isfile(r):
            seen.add(r)
            allf.append(r)
    lint_set = []
    seen2 = set()
    for f in lint:
        r = os.path.realpath(f)
        if r not in seen2 and os.path.isfile(r):
            seen2.add(r)
            lint_set.append(r)
    return lint_set, allf


# =============================================================================================== mem style analysis
DISTRIBUTED_TOKENS = ("distributed_ram", "distributed", "ssram", "lutram", "mlab", "ram16", "distributed_rom", "rom16")
RAMSTYLE_NAMES = ("syn_ramstyle", "syn_romstyle", "ramstyle", "ram_style", "rom_style")
HONOURED = ("syn_ramstyle", "syn_romstyle")
REG_KINDS = ("reg", "logic", "bit", "integer", "int", "byte", "shortint", "longint", "time", "real")


def style_tokens(val):
    return [t for t in re.split(r"[\s,;+|]+", val.strip().lower()) if t]


def classify_attrs(all_attrs):
    """-> dict(style, name, distributed(bool), foreign [(name, value)], values [(name, value)])"""
    res = {"style": None, "name": None, "distributed": False, "foreign": [], "values": []}
    for nm, val in all_attrs.items():
        if nm.lower() not in RAMSTYLE_NAMES:
            continue
        res["values"].append((nm, val))
        toks = style_tokens(val)
        dist = any(t in DISTRIBUTED_TOKENS for t in toks)
        if nm in HONOURED:
            if dist:
                res["distributed"] = True
                res["style"] = "distributed"
                res["name"] = nm
            elif "block_ram" in toks or "block_rom" in toks:
                if res["style"] != "distributed":
                    res["style"], res["name"] = "block_ram", nm
            elif "registers" in toks or "logic" in toks:
                if res["style"] is None:
                    res["style"], res["name"] = "registers", nm
        else:
            res["foreign"].append((nm, val))
            if dist:
                res["distributed"] = True
    return res


def bsram_threshold(w):
    return 380 * ((w + 35) // 36)


def mr3_pick(w, d):
    """the style MR-3 selects: BSRAM iff W x D >= 380 x ceil(W/36), else flip-flops"""
    if w is None or d is None or d < 2:
        return "?"
    return "BRAM" if w * d >= bsram_threshold(w) else "FF"


def bsram_blocks(w, d):
    return ((w + 35) // 36) * max(1, (d + 511) // 512)


class ArrInfo(object):
    def __init__(self, decl):
        self.decl = decl
        self.reads = []           # (ctx, idx_list, line, scope)
        self.writes = []          # (ctx, line, in_loop, blk_id, const_rhs, cond_has_rst)
        self.nwblocks = set()


class ModInfo(object):
    def __init__(self, mod):
        self.mod = mod
        self.clocked = set()       # decl keys assigned in clocked always blocks
        self.other_driven = set()  # decl keys driven by assign / comb always / instance output
        self.arr = {}              # decl key -> ArrInfo
        self.wire_assign = {}      # decl key -> [(rhs, scope)] of continuous assignments (alias following)


def is_array_decl(d):
    return bool(d.dims)


def analyze_module(mod):
    info = ModInfo(mod)
    for d in mod.all_decl_list:
        if is_array_decl(d):
            info.arr[(d.scope, d.name)] = ArrInfo(d)
    # function locals are in mod.decls but not in all_decl_list: ignored on purpose

    def visit_reads(e, scope, ctx, line):
        """record array reads in expression e"""
        if e is None:
            return
        k = e[0]
        if k == "ix":
            idxs, node = [], e
            while node[0] == "ix":
                idxs.append(node[2])
                node = node[1]
            idxs.reverse()
            if node[0] == "id":
                d = mod.lookup(scope, node[1])
                if d is not None and (d.scope, d.name) in info.arr:
                    info.arr[(d.scope, d.name)].reads.append((ctx, idxs, line, scope))
            else:
                visit_reads(node, scope, ctx, line)
            for x in idxs:
                visit_reads(x, scope, ctx, line)
            return
        for c in ast_children(e):
            visit_reads(c, scope, ctx, line)

    def visit_lhs(e, scope, ctx, line, loop, blk, rhs, rstcond):
        k = e[0]
        if k == "cat":
            for x in e[1]:
                visit_lhs(x, scope, ctx, line, loop, blk, None, rstcond)
            return
        node, idxs = e, []
        while node[0] in ("ix", "rg", "ip"):
            if node[0] == "ix":
                idxs.append(node[2])
            node = node[1]
        idxs.reverse()
        for x in lhs_selects(e):
            visit_reads(x, scope, ctx, line)
        if node[0] == "id":
            d = mod.lookup(scope, node[1])
            if d is not None:
                kk = (d.scope, d.name)
                if ctx == "clk":
                    info.clocked.add(kk)
                elif ctx in ("comb", "assign", "inst"):
                    info.other_driven.add(kk)
                if kk in info.arr:
                    constrhs = rhs is not None and rhs[0] == "n"
                    info.arr[kk].writes.append((ctx, line, loop, blk, constrhs, rstcond))

    def process_always(it, scope):
        evs = it.events
        if it.clocked():
            ctx = "clk"
        elif any(e == "star" for e, _ in evs) or (evs and all(e == "lvl" for e, _ in evs)):
            ctx = "comb"
        else:
            return
        blk = id(it)

        def fa(s, sc, loop):
            visit_lhs(s.lhs, sc, ctx, s.line, loop, blk, s.rhs, False)
            visit_reads(s.rhs, sc, ctx, s.line)

        def fe(e, sc):
            visit_reads(e, sc, ctx, it.line)

        def fc(s, sc, loop):
            if s.name.startswith("$readmem") and len(s.args) >= 2 and s.args[1] is not None:
                tgt = s.args[1]
                if tgt[0] == "id":
                    d = mod.lookup(sc, tgt[1])
                    if d is not None and (d.scope, d.name) in info.arr:
                        info.arr[(d.scope, d.name)].writes.append(("init", s.line, loop, blk, True, False))

        walk_stmt(it.body, scope, 0, fa, fe, fc)

    def process_initial(it, scope):
        blk = id(it)

        def fa(s, sc, loop):
            visit_lhs(s.lhs, sc, "init", s.line, loop, blk, s.rhs, False)
            visit_reads(s.rhs, sc, "init", s.line)

        def fe(e, sc):
            visit_reads(e, sc, "init", it.line)

        def fc(s, sc, loop):
            if s.name.startswith("$readmem") and len(s.args) >= 2 and s.args[1] is not None and s.args[1][0] == "id":
                d = mod.lookup(sc, s.args[1][1])
                if d is not None and (d.scope, d.name) in info.arr:
                    info.arr[(d.scope, d.name)].writes.append(("init", s.line, loop, blk, True, False))

        walk_stmt(it.body, scope, 0, fa, fe, fc)

    for it, scope in iter_items(mod.items):
        if isinstance(it, IAssign):
            visit_lhs(it.lhs, scope, "assign", it.line, 0, id(it), it.rhs, False)
            visit_reads(it.rhs, scope, "assign", it.line)
            if it.lhs[0] == "id":
                dd = mod.lookup(scope, it.lhs[1])
                if dd is not None:
                    info.wire_assign.setdefault((dd.scope, dd.name), []).append((it.rhs, scope))
        elif isinstance(it, IAlways):
            process_always(it, scope)
        elif isinstance(it, IInitial):
            process_initial(it, scope)
        elif isinstance(it, IInst):
            for _nm, ex in it.conns:
                if ex is not None:
                    visit_reads(ex, scope, "inst", it.line)
                    for b in lhs_bases(ex):
                        d = mod.lookup(scope, b)
                        if d is not None:
                            info.other_driven.add((d.scope, d.name))
        elif isinstance(it, IFuncItem):
            f = it.func

            def fa(s, sc, loop):
                visit_reads(s.rhs, sc, "func", s.line)
                for x in lhs_selects(s.lhs):
                    visit_reads(x, sc, "func", s.line)

            def fe(e, sc):
                visit_reads(e, sc, "func", f.line)

            for st in f.body:
                walk_stmt(st, getattr(f, "scope", ()), 0, fa, fe)
    return info


def const_select(e, env_names, mod, scope):
    """a select expression made only of constants / parameters"""
    for n in ast_ids(e):
        if n in env_names:
            continue
        d = mod.lookup(scope, n)
        if d is not None and d.kind == "genvar":
            continue
        return False
    for node in _nodes(e):
        if node[0] == "call" and not node[1].startswith("$clog2"):
            return False
    return True


def _nodes(e):
    yield e
    for c in ast_children(e):
        for x in _nodes(c):
            yield x


def is_reg_addr(e, mod, info, scope, env_names, depth=0):
    """True when the address expression is made only of register outputs and constants (registered address); a wire that
    is a plain alias of such an expression counts too"""
    k = e[0]
    if k == "n":
        return True
    if k == "id":
        if e[1] in env_names:
            return True
        d = mod.lookup(scope, e[1])
        if d is None:
            return False
        if d.kind == "genvar":
            return True
        key = (d.scope, d.name)
        if d.kind in REG_KINDS:
            return key in info.clocked and key not in info.other_driven and not d.dims
        als = info.wire_assign.get(key)
        if als and len(als) == 1 and depth < 4 and not d.dims and key not in info.clocked:
            rhs, sc = als[0]
            return is_reg_addr(rhs, mod, info, sc, env_names, depth + 1)
        return False
    if k == "ix":
        return is_reg_addr(e[1], mod, info, scope, env_names, depth) and const_select(e[2], env_names, mod, scope)
    if k == "rg":
        return is_reg_addr(e[1], mod, info, scope, env_names, depth) and const_select(e[2], env_names, mod, scope) \
            and const_select(e[3], env_names, mod, scope)
    if k == "ip":
        return is_reg_addr(e[1], mod, info, scope, env_names, depth) and const_select(e[2], env_names, mod, scope) \
            and const_select(e[4], env_names, mod, scope)
    if k == "cat":
        return all(is_reg_addr(x, mod, info, scope, env_names, depth) for x in e[1])
    if k == "rep":
        return const_select(e[1], env_names, mod, scope) and all(is_reg_addr(x, mod, info, scope, env_names, depth) for x in e[2])
    return False


class Row(object):
    """one inventory row (an array)"""

    def __init__(self):
        self.path = self.mod = self.name = self.kind = None
        self.line = 0
        self.W = self.D = None
        self.style = None
        self.src = "-"
        self.rd = "-"
        self.reasons = []        # (severity, rule, text)
        self.verdict = "OK"
        self.params = []
        self.rom = False
        self.nwsites = 0
        self.est = None
        self.scope = ()
        self.decl = None
        self.modobj = None

    def add(self, sev, rule, text):
        self.reasons.append((sev, rule, text))
        if sev == "FAIL":
            self.verdict = "FAIL"
        elif sev == "WARN" and self.verdict != "FAIL":
            self.verdict = "WARN"


def default_env(mod):
    inst = Inst("", mod, None, mod.name, None, {})
    flatten(inst)
    return inst


def read_form(arr, mod, info, scope_env_for):
    """summarise how the array is read: clk | regaddr | async | none, and the offending lines"""
    forms, bad = set(), []
    for ctx, idxs, line, scope in arr.reads:
        if ctx in ("clk", "init"):
            forms.add("clk" if ctx == "clk" else "init")
            continue
        env = scope_env_for(scope)
        names = set(env.keys())
        ok = bool(idxs) and all(is_reg_addr(x, mod, info, scope, names) for x in idxs)
        if ok:
            forms.add("regaddr")
        else:
            forms.add("async")
            bad.append((ctx, line))
    return forms, bad


def judge_array(d, arr, mod, info, env, mod_style, scope_env_for):
    """build the row of one array declaration with module-default parameters"""
    r = Row()
    r.path, r.mod, r.name, r.line, r.scope = d.path, mod.name, d.name, d.line, d.scope
    r.decl, r.modobj = d, mod
    r.kind = d.kind if d.kind in REG_KINDS else "net"
    r.W = decl_width(d, env)
    r.D = decl_depth(d, env)
    pnames = set(n for n, v in env.items() if n != "__funcs__")
    pd = set()
    if d.rng is not None:
        pd.update(expr_params(d.rng[0], pnames))
        if d.rng[1] is not None:
            pd.update(expr_params(d.rng[1], pnames))
    for dim in d.dims:
        pd.update(expr_params(dim[0], pnames))
        if dim[1] is not None:
            pd.update(expr_params(dim[1], pnames))
    r.params = sorted(pd)
    r.rom = bool(arr.writes) and all(w[0] == "init" for w in arr.writes) or (not arr.writes and False)
    r.nwsites = len(set(w[3] for w in arr.writes if w[0] != "init"))
    if r.kind == "net":
        r.style = "-"
        r.verdict = "n/a"
        return r
    ca = classify_attrs(d.all_attrs())
    src = "array" if ca["style"] else "-"
    style = ca["style"]
    if style is None and mod_style["style"] is not None:
        style, src = mod_style["style"], "module"
    r.style, r.src = style, src
    # --- MR-a
    if ca["distributed"] or (src == "module" and style == "distributed"):
        which = ", ".join("%s=%s" % nv for nv in ca["values"]) or "module attribute"
        r.add("FAIL", "MR-a", "distributed RAM requested (%s): no SSRAM on GW5AST-138B" % which)
    # --- MR-b
    depth_ok = r.D is None or r.D >= 2
    if depth_ok and style is None:
        if ca["foreign"]:
            r.add("FAIL", "MR-b", "only the foreign spelling %s is present: GowinSynthesis honours syn_ramstyle only"
                  % ", ".join("%s=%s" % nv for nv in ca["foreign"]))
        else:
            r.add("FAIL", "MR-b", "no explicit syn_ramstyle (block_ram | registers) on the array")
    elif style is not None and src == "module" and not ca["distributed"]:
        r.add("WARN", "MR-b", "style %s is set on the module header only; MR-3 wants it on the array" % style)
    # --- reads
    forms, bad = read_form(arr, mod, info, scope_env_for)
    ordered = [x for x in ("clk", "regaddr", "async", "init") if x in forms]
    r.rd = "+".join(ordered) if ordered else "none"
    if style == "block_ram":
        if "async" in forms:
            r.add("FAIL", "MR-c", "asynchronous read of a block_ram array (%s) at %s"
                  % ("/".join(sorted(set(c for c, _l in bad))), ",".join(str(l) for _c, l in bad[:4])))
        loops = [w for w in arr.writes if w[0] in ("clk", "comb", "assign") and w[2] > 0]
        if loops:
            r.add("FAIL", "MR-c2", "array written inside a for loop (many entries per cycle) at line %d" % loops[0][1])
        if r.nwsites > 2:
            r.add("WARN", "MR-e", "%d distinct write blocks (a BSRAM has at most two ports)" % r.nwsites)
    elif style == "registers" and r.nwsites > 1:
        pass
    # --- MR-d
    if style in ("block_ram", "registers") and r.W is not None and r.D is not None and r.D >= 2:
        bits = r.W * r.D
        thr = bsram_threshold(r.W)
        tag = " [module defaults]" if r.params else ""
        if style == "block_ram" and bits < thr:
            r.add("WARN", "MR-d", "block_ram below the MR-3 threshold: W*D=%d < %d (flip-flops preferred)%s" % (bits, thr, tag))
        elif style == "registers" and bits >= thr:
            r.add("WARN", "MR-d", "registers above the MR-3 threshold: W*D=%d >= %d (BSRAM preferred)%s" % (bits, thr, tag))
        if style == "block_ram":
            r.est = bsram_blocks(r.W, r.D)
    elif r.W is None or r.D is None:
        r.add("WARN", "MR-d", "size unresolved (W=%s D=%s, depends on %s): see the instance table (--top)"
              % (r.W, r.D, ",".join(r.params) or "an unresolved constant"))
    if not arr.reads and not arr.writes:
        r.add("WARN", "MR-x", "array is never accessed")
    return r


def module_style(mod):
    ca = classify_attrs(dict(list(mod.syn.items()) + list(mod.attrs.items())))
    return ca


def attr_occurrences(sf):
    """every ramstyle-like attribute / synthesis comment of the file: [(line, name, value, kind)]"""
    occ = []
    for kind, dct in (("attr", sf.attrs), ("syn", sf.syns)):
        for idx, lst in dct.items():
            ln = sf.line_of(idx if kind == "attr" else max(idx - 1, 0))
            for nm, val in lst:
                if nm.lower() in RAMSTYLE_NAMES:
                    occ.append((ln, nm, val, kind, idx))
    return sorted(occ)


def lint_file(sf):
    """-> (rows, extra_rows) for one parsed file"""
    rows, extra = [], []
    for mod in sf.mods:
        info = analyze_module(mod)
        dinst = default_env(mod)

        def scope_env_for(scope, _i=dinst):
            for k in range(len(scope), -1, -1):
                if scope[:k] in _i.scope_env:
                    return _i.scope_env[scope[:k]]
            return _i.env

        ms = module_style(mod)
        for (scope, name), arr in sorted(info.arr.items(), key=lambda kv: kv[1].decl.line):
            d = arr.decl
            env = scope_env_for(scope)
            r = judge_array(d, arr, mod, info, env, ms, scope_env_for)
            rows.append(r)
        # module-level distributed attribute
        if ms["distributed"]:
            rr = Row()
            rr.path, rr.mod, rr.name, rr.line, rr.kind = mod.path, mod.name, "(module)", mod.line, "module"
            rr.add("FAIL", "MR-a", "module header carries %s" % ", ".join("%s=%s" % nv for nv in ms["values"]))
            extra.append(rr)
        # instance-level distributed attribute
        for it, scope in iter_items(mod.items):
            if isinstance(it, IInst):
                ci = classify_attrs(dict(list(it.syn.items()) + list(it.attrs.items())))
                if ci["distributed"]:
                    rr = Row()
                    rr.path, rr.mod, rr.name, rr.line, rr.kind = mod.path, mod.name, "(inst %s)" % it.iname, it.line, "inst"
                    rr.add("FAIL", "MR-a", "instance carries %s" % ", ".join("%s=%s" % nv for nv in ci["values"]))
                    extra.append(rr)
    # safety net: distributed attributes that no object above accounts for
    covered = set()
    for rr in rows + extra:
        for sev, rule, _t in rr.reasons:
            if rule == "MR-a":
                covered.add(rr.line)
    spans = {}
    for mod in sf.mods:
        for d in mod.all_decl_list:
            spans.setdefault(d.line, d)
    for ln, nm, val, kind, idx in attr_occurrences(sf):
        toks = style_tokens(val)
        if any(t in DISTRIBUTED_TOKENS for t in toks):
            near = [l for l in covered if abs(l - ln) <= 2]
            if not near:
                rr = Row()
                rr.path, rr.mod, rr.name, rr.line, rr.kind = sf.path, "-", "(attribute)", ln, "attr"
                rr.add("FAIL", "MR-a", "%s=%s on an object the inventory does not list" % (nm, val))
                extra.append(rr)
    return rows, extra


# =============================================================================================== instance table
class InstRow(object):
    def __init__(self):
        self.mod = self.name = self.path = None
        self.line = 0
        self.W = self.D = None
        self.style = None
        self.count = 0
        self.first = ""
        self.verdict = "OK"
        self.notes = []
        self.kind = "reg"
        self.est = None
        self.pick = "?"


def instance_table(lib, tops, top_params, rowmap):
    """elaborate each top and judge every array of every instance with the real parameters (MR-d)"""
    agg = collections.OrderedDict()
    unknown = set()
    for top in tops:
        root = build_tree(lib, top, top_params.get(top, {}), unknown=unknown)
        for inst in walk_tree(root):
            mod = inst.mod
            key_rows = rowmap.get(mod.name, {})
            gen_scopes = mod.gen_scopes
            for (scope, name), r in key_rows.items():
                # active only if the generate part of the scope was elaborated
                gs = ()
                for k in range(len(scope)):
                    if scope[:k + 1] in gen_scopes:
                        gs = scope[:k + 1]
                if gs and gs not in inst.active:
                    continue
                env = inst.scope_env.get(gs, inst.env)
                d = r["decl"]
                W, D = decl_width(d, env), decl_depth(d, env)
                k2 = (mod.name, name, W, D, r["style"], r["line"], r["path"])
                ir = agg.get(k2)
                if ir is None:
                    ir = InstRow()
                    ir.mod, ir.name, ir.line, ir.path = mod.name, name, r["line"], r["path"]
                    ir.W, ir.D, ir.style, ir.kind = W, D, r["style"], r["kind"]
                    ir.pick = "-" if r["kind"] == "net" else mr3_pick(W, D)
                    if r["kind"] == "net":
                        ir.verdict = "n/a"
                    for sev, rule, _txt in r["static"]:
                        ir.notes.append(rule)
                        if sev == "FAIL":
                            ir.verdict = "FAIL"
                    ir.first = (top + "." + inst.path) if inst.path else top
                    ir.est = None
                    if r["kind"] != "net" and r["style"] in ("block_ram", "registers", None) and W is not None and D is not None and D >= 2:
                        bits = W * D
                        thr = bsram_threshold(W)
                        if r["style"] == "block_ram":
                            ir.est = bsram_blocks(W, D)
                            if bits < thr:
                                ir.verdict = "WARN" if ir.verdict != "FAIL" else "FAIL"
                                ir.notes.append("MR-d block_ram below threshold W*D=%d < %d" % (bits, thr))
                        elif r["style"] == "registers" and bits >= thr:
                            ir.verdict = "WARN" if ir.verdict != "FAIL" else "FAIL"
                            ir.notes.append("MR-d registers above threshold W*D=%d >= %d" % (bits, thr))
                    elif W is None or D is None:
                        ir.verdict = "WARN" if ir.verdict != "FAIL" else "FAIL"
                        ir.notes.append("size unresolved")
                    agg[k2] = ir
                ir.count += 1
    return list(agg.values()), sorted(unknown)


# =============================================================================================== reporting / main
def rel(path, src):
    try:
        r = os.path.relpath(path, src)
        return r if not r.startswith("..") else path
    except ValueError:
        return path


def fmt(v):
    return "?" if v is None else str(v)


def print_inventory(rows, extra, src, out):
    hdr = "%-44s %-40s %-5s %5s %6s %8s %-18s %-14s %4s %-4s %-7s %s" % (
        "file:line", "module.array", "kind", "W", "D", "bits", "style[source]", "read", "bram", "MR-3", "verdict", "reasons")
    out.write(hdr + "\n")
    for r in rows:
        bits = "?" if (r.W is None or r.D is None) else str(r.W * r.D)
        style = "%s[%s]" % (r.style or "NONE", r.src) if r.kind != "net" else "-"
        reas = "; ".join("%s %s" % (rule, txt) for sev, rule, txt in r.reasons)
        out.write("%-44s %-40s %-5s %5s %6s %8s %-18s %-14s %4s %-4s %-7s %s\n" % (
            "%s:%d" % (rel(r.path, src), r.line), (r.mod + "." + r.name + ("" if not r.scope else " <" + ".".join(r.scope) + ">"))[:40],
            r.kind, fmt(r.W), fmt(r.D), bits, style, r.rd + (" rom" if r.rom else ""),
            fmt(r.est) if r.est is not None else "-", ("-" if r.kind == "net" else mr3_pick(r.W, r.D)), r.verdict, reas))
    for r in extra:
        reas = "; ".join("%s %s" % (rule, txt) for sev, rule, txt in r.reasons)
        out.write("%-44s %-40s %-5s %5s %6s %8s %-18s %-14s %4s %-4s %-7s %s\n" % (
            "%s:%d" % (rel(r.path, src), r.line), (r.mod + "." + r.name)[:40], r.kind, "-", "-", "-", "-", "-", "-", "-", r.verdict, reas))


def summarize(rows, extra):
    per = collections.OrderedDict()
    rules = collections.Counter()
    for r in rows + extra:
        d = per.setdefault(r.path, collections.Counter())
        d["arrays" if r in rows else "attr"] += 1
        d[r.verdict] += 1
        for sev, rule, _t in r.reasons:
            rules["%s %s" % (sev, rule)] += 1
    return per, rules


def main(argv=None):
    ap = argparse.ArgumentParser(description="P10 memory-style lint (MR-1..MR-6)", add_help=True)
    ap.add_argument("--src", default=None, help="package src directory (default: derived from this file)")
    ap.add_argument("--files", nargs="*", default=None, help="lint exactly these files (instead of the P10 discovery)")
    ap.add_argument("--filelist", nargs="*", default=[], help=".f lists whose files are linted (non-canonical) and used as library")
    ap.add_argument("--lib", nargs="*", default=[], help="extra files parsed only for elaboration (--top)")
    ap.add_argument("--top", nargs="*", default=[], help="elaborate these tops and print the instance table")
    ap.add_argument("--param", action="append", default=[], help="TOP.NAME=VALUE parameter override of a top")
    ap.add_argument("--json", default=None, help="write the machine-readable result here")
    ap.add_argument("--no-inventory", action="store_true", help="print only the summaries")
    ap.add_argument("--limits", action="store_true", help="print the front-end limits and exit")
    ap.add_argument("-D", dest="defines", action="append", default=[], help="preprocessor define NAME[=VALUE]")
    a = ap.parse_args(argv)
    if a.limits:
        sys.stdout.write("SHARED FRONT END" + __doc__.split("SHARED FRONT END")[1].split("USAGE")[0])
        return 0
    src = os.path.realpath(a.src) if a.src else os.path.realpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "src"))
    defines = {}
    for dd in a.defines:
        nm, _, vv = dd.partition("=")
        defines[nm] = vv or "1"
    if a.files is not None:
        lint_files = [os.path.realpath(f) for f in a.files]
        lib_files = list(lint_files)
    else:
        lint_files, lib_files = discover(src)
    for lst in a.filelist:
        for f in read_filelist(lst):
            lib_files.append(f)
            if CANON_PART not in f and not is_vendor(f):
                lint_files.append(f)
    lint_files = list(collections.OrderedDict.fromkeys(lint_files))
    lib_files = list(collections.OrderedDict.fromkeys(lib_files + [os.path.realpath(f) for f in a.lib] + lint_files))
    out = sys.stdout
    lib = Lib()
    parse_errors = []
    parsed = {}
    for f in lib_files:
        try:
            sf = parse_file(f, defines)
            parsed[f] = sf
            lib.add(sf)
        except (VSyntax, IOError) as e:
            parse_errors.append((f, str(e)))
    rows_all, extra_all = [], []
    for f in lint_files:
        sf = parsed.get(f)
        if sf is None:
            continue
        r, e = lint_file(sf)
        rows_all.extend(r)
        extra_all.extend(e)
    out.write("MEM_STYLE_LINT scope: %d files linted (%d parsed as library), src=%s\n" % (len(lint_files), len(parsed), src))
    for f, msg in parse_errors:
        out.write("PARSE-ERROR %s\n" % msg)
    if lib.dups:
        for nm, p1, p2 in lib.dups:
            out.write("NOTE duplicate module %s: %s and %s (first wins)\n" % (nm, rel(p1, src), rel(p2, src)))
    if not a.no_inventory:
        out.write("\n== inventory of every unpacked array (module defaults for parameterised sizes) ==\n")
        print_inventory(rows_all, extra_all, src, out)
    per, rules = summarize(rows_all, extra_all)
    out.write("\n== per-file counts ==\n")
    out.write("%-44s %6s %5s %5s %5s %5s %5s\n" % ("file", "arrays", "FAIL", "WARN", "OK", "net", "attr"))
    for f in lint_files:
        c = per.get(f)
        if c is None:
            continue
        out.write("%-44s %6d %5d %5d %5d %5d %5d\n" % (rel(f, src), c["arrays"], c["FAIL"], c["WARN"], c["OK"], c["n/a"], c["attr"]))
    out.write("\n== findings per rule ==\n")
    for k, v in sorted(rules.items()):
        out.write("%-18s %d\n" % (k, v))
    inst_rows, unknown = [], []
    if a.top:
        rowmap = {}
        for r in rows_all:
            if r.decl is not None:
                rowmap.setdefault(r.mod, {})[(r.scope, r.name)] = {
                    "decl": r.decl, "style": r.style, "kind": r.kind, "line": r.line, "path": r.path,
                    "static": [(sev, rule, txt) for sev, rule, txt in r.reasons if rule in ("MR-a", "MR-b", "MR-c", "MR-c2")]}
        tp = {}
        for pv in a.param:
            lhs, _, vv = pv.partition("=")
            t, _, pn = lhs.partition(".")
            tp.setdefault(t, {})[pn] = int(vv, 0)
        try:
            inst_rows, unknown = instance_table(lib, a.top, tp, rowmap)
        except VSyntax as e:
            out.write("ELABORATION-ERROR %s\n" % e)
            parse_errors.append(("<elab>", str(e)))
        out.write("\n== instance table (real instance parameters) for top(s) %s ==\n" % ", ".join(a.top))
        out.write("%-40s %-40s %6s %6s %8s %-14s %4s %-4s %5s  %-7s %s\n" % ("module.array", "file:line", "W", "D", "bits", "style", "bram", "MR-3", "inst", "verdict", "first instance / notes"))
        for ir in inst_rows:
            bits = "?" if (ir.W is None or ir.D is None) else str(ir.W * ir.D)
            out.write("%-40s %-40s %6s %6s %8s %-14s %4s %-4s %5d  %-7s %s %s\n" % (
                (ir.mod + "." + ir.name)[:40], ("%s:%d" % (rel(ir.path, src), ir.line))[:40], fmt(ir.W), fmt(ir.D), bits,
                ir.style or ("-" if ir.kind == "net" else "NONE"), fmt(ir.est) if ir.est is not None else "-", ir.pick, ir.count,
                ir.verdict, ir.first, "; ".join(ir.notes)))
        if unknown:
            out.write("modules without definition (black boxes, not judged): %s\n" % ", ".join(unknown))
        tot_b = sum((ir.est or 0) * ir.count for ir in inst_rows)
        out.write("instance-table estimate: %d BSRAM blocks in the block_ram arrays of the judged (P10-owned) modules below the top(s); "
                  "arrays of canonical / V2 modules are not counted, generate-for bodies count once\n" % tot_b)
    nfail = sum(1 for r in rows_all + extra_all if r.verdict == "FAIL") + len(parse_errors)
    nwarn = sum(1 for r in rows_all + extra_all if r.verdict == "WARN")
    if a.json:
        js = {"files": [rel(f, src) for f in lint_files], "arrays": [], "extra": [], "parse_errors": parse_errors}
        for r in rows_all + extra_all:
            js["arrays" if r in rows_all else "extra"].append({
                "file": rel(r.path, src), "line": r.line, "module": r.mod, "name": r.name, "kind": r.kind, "W": r.W, "D": r.D,
                "style": r.style, "source": r.src, "read": r.rd, "verdict": r.verdict,
                "reasons": ["%s %s %s" % x for x in r.reasons]})
        js["instances"] = [{"module": i.mod, "name": i.name, "W": i.W, "D": i.D, "style": i.style, "count": i.count,
                            "verdict": i.verdict, "first": i.first, "notes": i.notes} for i in inst_rows]
        with open(a.json, "w") as fh:
            json.dump(js, fh, indent=1)
    out.write("\nMEM_STYLE_LINT: %s arrays=%d fail=%d warn=%d files=%d\n" % (
        "FAIL" if nfail else "PASS", len(rows_all), nfail, nwarn, len(lint_files)))
    return 1 if nfail else 0


if __name__ == "__main__":
    sys.exit(main())
