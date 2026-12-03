"""icd_vlog.py - a small Verilog-2001 reader used by the ICD cross-check (RTL side).

Method.  Comments and attributes are stripped (line numbers are kept), the text is tokenised,
and a recursive-descent parser builds, per module: parameters/localparams (constant folded),
declared widths, continuous assigns, always-block statement trees (if/case/assign), function
bodies (as token text) and module instantiations.  On top of that sit the queries the checks
need: case tables keyed by a selector (e.g. the APB 'case (paddr)' read mux and write block),
concatenation bit layouts (which signal drives which bit of a read-back word), reset values
and the assignments made under a given condition.

Limits (stated again in check_icd.py --methods):
 * ANSI port lists only; no preprocessor (directive lines are skipped); generate blocks are
   scanned for instances but their statements are not analysed;
 * a width or constant that depends on something the folder cannot evaluate becomes None and
   the dependent check fails closed instead of guessing;
 * semantic identification of a field (which signal is 'busy_any') is by name and is done in
   icd_rtl.py with explicit alias patterns, never inferred here;
 * it reads source text, it does not elaborate: parameters overridden at an instance are not
   propagated.
"""
import os
import re
import sys

from icd_common import Missing

sys.dont_write_bytecode = True

# ----------------------------------------------------------------------------- tokens

_STRCOM = re.compile(r'("(?:\\.|[^"\\])*")|(//[^\n]*)|(/\*.*?\*/)', re.S)


def strip_comments(text):
    def rep(m):
        if m.group(1):
            return m.group(1)
        return re.sub(r"[^\n]", " ", m.group(0))
    text = _STRCOM.sub(rep, text)
    text = text.replace("(*)", "( * )")
    text = re.sub(r"\(\*\s.*?\s\*\)", lambda m: re.sub(r"[^\n]", " ", m.group(0)), text, flags=re.S)
    return text


class Tok(object):
    __slots__ = ("k", "t", "line")

    def __init__(self, k, t, line):
        self.k = k
        self.t = t
        self.line = line

    def __repr__(self):
        return "%s:%r@%d" % (self.k, self.t, self.line)


_TOK = re.compile(r"""
    (?P<ws>\s+)
  | (?P<dir>`[^\n]*)
  | (?P<num>(?:\d[\d_]*)?\s*'[sS]?[bBoOdDhH]\s*[0-9a-fA-FxXzZ_?]+|\d[\d_]*)
  | (?P<id>[A-Za-z_$][A-Za-z0-9_$]*)
  | (?P<str>"(?:\\.|[^"\\])*")
  | (?P<op><<<|>>>|===|!==|\+:|-:|<<|>>|<=|>=|==|!=|&&|\|\||\*\*|~&|~\||~\^|\^~|->|[-+*/%&|^~!<>=?:;,.\#@(){}\[\]])
""", re.X)


def tokenize(text):
    toks = []
    line = 1
    pos = 0
    n = len(text)
    while pos < n:
        m = _TOK.match(text, pos)
        if not m:
            raise Missing("verilog tokenizer: bad character %r at line %d" % (text[pos], line))
        k = m.lastgroup
        t = m.group(0)
        if k in ("num", "id", "str", "op"):
            toks.append(Tok(k, t.replace(" ", "") if k == "num" else t, line))
        line += t.count("\n")
        pos = m.end()
    return toks


def parse_num(t):
    """-> (width|None, value|None).  None value = contains x/z/?"""
    t = t.replace("_", "")
    if "'" not in t:
        return None, int(t)
    w, rest = t.split("'", 1)
    width = int(w) if w else None
    rest = rest.lstrip("sS")
    base = rest[0].lower()
    digits = rest[1:]
    if re.search(r"[xXzZ?]", digits):
        return width, None
    v = int(digits, {"b": 2, "o": 8, "d": 10, "h": 16}[base])
    if width is not None:
        v &= (1 << width) - 1
    return width, v


# ----------------------------------------------------------------------------- expressions

BINPREC = {"||": 1, "&&": 2, "|": 3, "~|": 3, "^": 4, "~^": 4, "^~": 4, "&": 5, "~&": 5,
           "==": 6, "!=": 6, "===": 6, "!==": 6, "<": 7, "<=": 7, ">": 7, ">=": 7,
           "<<": 8, ">>": 8, "<<<": 8, ">>>": 8, "+": 9, "-": 9, "*": 10, "/": 10, "%": 10,
           "**": 11}
UNARY = ("+", "-", "!", "~", "&", "|", "^", "~&", "~|", "~^", "^~")


class Sym(object):
    __slots__ = ("name", "width", "kind", "dims", "line")

    def __init__(self, name, width, kind, dims, line):
        self.name, self.width, self.kind, self.dims, self.line = name, width, kind, dims, line


class Inst(object):
    def __init__(self, mtype, iname, conns, line):
        self.mtype, self.iname, self.conns, self.line = mtype, iname, conns, line


class Module(object):
    def __init__(self, name, path, line):
        self.name = name
        self.path = path
        self.line = line
        self.params = {}            # name -> int (folded) or None
        self.param_ast = {}
        self.syms = {}              # name -> Sym
        self.assigns = []           # (lhs_ast, rhs_ast, line)
        self.always = []            # (stmt_ast, line)
        self.funcs = {}             # name -> token text
        self.insts = []             # Inst
        self.ports = []

    # constant/width helpers bound to this module
    def env(self):
        return {k: v for k, v in self.params.items() if v is not None}

    def ceval(self, ast):
        return ceval(ast, self.env())

    def width(self, ast):
        return ewidth(ast, self)

    def sym(self, name):
        return self.syms.get(name)

    def where(self, line):
        return "%s:%d" % (os.path.basename(self.path), line)


class Parser(object):
    def __init__(self, toks, path):
        self.toks = toks
        self.i = 0
        self.path = path

    # -- cursor
    def peek(self, k=0):
        j = self.i + k
        return self.toks[j] if j < len(self.toks) else Tok("eof", "", self.toks[-1].line if self.toks else 0)

    def nxt(self):
        t = self.peek()
        self.i += 1
        return t

    def at(self, text, k=0):
        t = self.peek(k)
        return t.t == text and t.k in ("id", "op")

    def accept(self, text):
        if self.at(text):
            self.i += 1
            return True
        return False

    def expect(self, text):
        t = self.nxt()
        if t.t != text:
            raise Missing("%s:%d: expected %r, found %r" % (os.path.basename(self.path), t.line, text, t.t))
        return t

    def skip_balanced(self, open_, close):
        depth = 0
        while True:
            t = self.nxt()
            if t.k == "eof":
                raise Missing("%s: unbalanced %s" % (os.path.basename(self.path), open_))
            if t.t == open_ and t.k == "op":
                depth += 1
            elif t.t == close and t.k == "op":
                depth -= 1
                if depth == 0:
                    return

    def skip_to_semi(self):
        depth = 0
        while True:
            t = self.nxt()
            if t.k == "eof":
                return
            if t.k == "op":
                if t.t in "([{":
                    depth += 1
                elif t.t in ")]}":
                    depth -= 1
                elif t.t == ";" and depth <= 0:
                    return

    # -- expressions
    def parse_expr(self):
        c = self.parse_bin(1)
        if self.at("?"):
            self.nxt()
            a = self.parse_expr()
            self.expect(":")
            b = self.parse_expr()
            return ("cond", c, a, b)
        return c

    def parse_bin(self, minprec):
        lhs = self.parse_unary()
        while True:
            t = self.peek()
            prec = BINPREC.get(t.t) if t.k == "op" else None
            if prec is None or prec < minprec:
                return lhs
            self.nxt()
            rhs = self.parse_bin(prec + 1)
            lhs = ("bin", t.t, lhs, rhs)

    def parse_unary(self):
        t = self.peek()
        if t.k == "op" and t.t in UNARY:
            self.nxt()
            return ("un", t.t, self.parse_unary())
        return self.parse_postfix(self.parse_primary())

    def parse_postfix(self, base):
        while self.at("["):
            self.nxt()
            e1 = self.parse_expr()
            if self.accept(":"):
                e2 = self.parse_expr()
                base = ("sel", base, e1, e2)
            elif self.at("+:") or self.at("-:"):
                op = self.nxt().t
                e2 = self.parse_expr()
                base = ("isel", base, e1, e2, op)
            else:
                base = ("idx", base, e1)
            self.expect("]")
        return base

    def parse_primary(self):
        t = self.nxt()
        if t.k == "num":
            w, v = parse_num(t.t)
            return ("num", w, v, t.t)
        if t.k == "str":
            return ("str", t.t)
        if t.k == "id":
            name = t.t
            while self.at(".") and self.peek(1).k == "id":     # hierarchical name
                self.nxt()
                name += "." + self.nxt().t
            if self.at("("):
                self.nxt()
                args = []
                if not self.at(")"):
                    args.append(self.parse_expr())
                    while self.accept(","):
                        args.append(self.parse_expr())
                self.expect(")")
                return ("call", name, args)
            return ("id", name)
        if t.t == "(":
            e = self.parse_expr()
            self.expect(")")
            return e
        if t.t == "{":
            first = self.parse_expr()
            if self.at("{"):                                  # replication {N{...}}
                self.nxt()
                items = [self.parse_expr()]
                while self.accept(","):
                    items.append(self.parse_expr())
                self.expect("}")
                self.expect("}")
                return ("rep", first, items)
            items = [first]
            while self.accept(","):
                items.append(self.parse_expr())
            self.expect("}")
            return ("cat", items)
        raise Missing("%s:%d: unexpected token %r in expression" % (os.path.basename(self.path), t.line, t.t))

    def parse_lvalue(self):
        if self.at("{"):
            self.nxt()
            items = [self.parse_lvalue()]
            while self.accept(","):
                items.append(self.parse_lvalue())
            self.expect("}")
            return ("cat", items)
        t = self.nxt()
        if t.k != "id":
            raise Missing("%s:%d: bad assignment target %r" % (os.path.basename(self.path), t.line, t.t))
        return self.parse_postfix(("id", t.t))

    # -- statements
    def parse_stmt(self):
        t = self.peek()
        line = t.line
        if t.t == ";" and t.k == "op":
            self.nxt()
            return ("nop", line)
        if t.k == "id":
            if t.t == "begin":
                self.nxt()
                if self.accept(":"):
                    self.nxt()
                stmts = []
                while not self.at("end"):
                    if self.peek().k == "eof":
                        raise Missing("%s: missing 'end'" % os.path.basename(self.path))
                    stmts.append(self.parse_stmt())
                self.nxt()
                return ("blk", stmts, line)
            if t.t == "if":
                self.nxt()
                self.expect("(")
                cond = self.parse_expr()
                self.expect(")")
                then = self.parse_stmt()
                els = None
                if self.at("else"):
                    self.nxt()
                    els = self.parse_stmt()
                return ("if", cond, then, els, line)
            if t.t in ("case", "casez", "casex"):
                self.nxt()
                self.expect("(")
                sel = self.parse_expr()
                self.expect(")")
                items = []
                while not self.at("endcase"):
                    if self.peek().k == "eof":
                        raise Missing("%s: missing 'endcase'" % os.path.basename(self.path))
                    if self.at("default"):
                        self.nxt()
                        self.accept(":")
                        items.append((None, self.parse_stmt()))
                        continue
                    labels = [self.parse_expr()]
                    while self.accept(","):
                        labels.append(self.parse_expr())
                    self.expect(":")
                    items.append((labels, self.parse_stmt()))
                self.nxt()
                return ("case", t.t, sel, items, line)
            if t.t in ("for", "while", "repeat", "forever", "wait"):
                self.nxt()
                if self.at("("):
                    self.skip_balanced("(", ")")
                body = self.parse_stmt()
                return ("loop", body, line)
            if t.t.startswith("$") or t.t in ("disable", "release", "force", "deassign"):
                self.skip_to_semi()
                return ("other", line)
            nx = self.peek(1)
            if nx.k == "op" and (nx.t == "(" or nx.t == ";"):       # user task enable: name(args); / name;
                self.skip_to_semi()
                return ("other", line)
        if t.k == "op" and t.t == "#":                        # delay
            self.nxt()
            self.parse_primary()
            return self.parse_stmt()
        if t.k == "op" and t.t == "@":
            self.nxt()
            if self.at("("):
                self.skip_balanced("(", ")")
            else:
                self.nxt()
            return self.parse_stmt()
        lhs = self.parse_lvalue()
        op = self.nxt()
        if op.t not in ("<=", "="):
            raise Missing("%s:%d: expected assignment operator, found %r" %
                          (os.path.basename(self.path), op.line, op.t))
        if self.at("#"):
            self.nxt()
            self.parse_primary()
        rhs = self.parse_expr()
        self.expect(";")
        return ("asg", lhs, rhs, op.t == "<=", line)

    # -- declarations
    def parse_range(self, mod):
        """[msb:lsb] -> (msb, lsb) ints or (None, None)."""
        self.expect("[")
        a = self.parse_expr()
        self.expect(":")
        b = self.parse_expr()
        self.expect("]")
        try:
            return mod.ceval(a), mod.ceval(b)
        except Missing:
            return None, None

    def parse_param_list(self, mod, local):
        """parameter/localparam [type] [range] NAME = expr {, NAME = expr}  (after the keyword)."""
        while self.peek().k == "id" and self.peek().t in ("integer", "signed", "unsigned", "real", "time"):
            self.nxt()
        if self.at("["):
            self.skip_balanced("[", "]")
        while True:
            name = self.nxt().t
            self.expect("=")
            ast = self.parse_expr()
            mod.param_ast[name] = ast
            try:
                mod.params[name] = mod.ceval(ast)
            except Missing:
                mod.params[name] = None
            if not self.at(","):
                return
            # a comma inside a header list may be followed by another 'parameter' keyword
            if self.peek(1).t in ("parameter", "localparam"):
                return
            self.nxt()

    def declare(self, mod, name, width, kind, dims, line):
        mod.syms[name] = Sym(name, width, kind, dims, line)

    def parse_decl_names(self, mod, kind, width):
        """names [dims] [= init] {, ...} ; used after kind/range were read."""
        while True:
            t = self.nxt()
            if t.k != "id":
                raise Missing("%s:%d: bad declaration" % (os.path.basename(self.path), t.line))
            dims = []
            while self.at("["):
                self.nxt()
                a = self.parse_expr()
                self.expect(":")
                b = self.parse_expr()
                self.expect("]")
                try:
                    dims.append((mod.ceval(a), mod.ceval(b)))
                except Missing:
                    dims.append((None, None))
            self.declare(mod, t.t, width, kind, dims, t.line)
            if self.accept("="):
                rhs = self.parse_expr()
                mod.assigns.append((("id", t.t), rhs, t.line))
            if not self.accept(","):
                break
        self.expect(";")

    def parse_var_decl(self, mod, kind):
        signed = False
        while self.peek().k == "id" and self.peek().t in ("signed", "unsigned", "wire", "reg", "logic", "var"):
            self.nxt()
        width = 32 if kind in ("integer", "genvar", "time") else 1
        if self.at("["):
            msb, lsb = self.parse_range(mod)
            width = None if msb is None else abs(msb - lsb) + 1
        self.parse_decl_names(mod, kind, width)

    def parse_ports(self, mod):
        """ANSI port list after the '(' of the module header."""
        cur_dir, cur_kind, cur_w = None, "wire", 1
        while not self.at(")"):
            t = self.peek()
            if t.t in ("input", "output", "inout"):
                cur_dir = self.nxt().t
                cur_kind = "wire"
                cur_w = 1
                while self.peek().k == "id" and self.peek().t in ("wire", "reg", "logic", "signed", "unsigned", "var"):
                    if self.peek().t in ("reg", "logic"):
                        cur_kind = "reg"
                    self.nxt()
                if self.at("["):
                    msb, lsb = self.parse_range(mod)
                    cur_w = None if msb is None else abs(msb - lsb) + 1
            name = self.nxt()
            if name.k != "id":
                raise Missing("%s:%d: bad port declaration near %r" % (os.path.basename(self.path), name.line, name.t))
            self.declare(mod, name.t, cur_w, cur_kind, [], name.line)
            mod.ports.append((name.t, cur_dir, cur_w))
            if not self.accept(","):
                break
        self.expect(")")

    def parse_module(self):
        kw = self.nxt()                                    # 'module'
        name = self.nxt()
        mod = Module(name.t, self.path, kw.line)
        if self.at("#"):
            self.nxt()
            self.expect("(")
            while not self.at(")"):
                if self.peek().t in ("parameter", "localparam"):
                    self.nxt()
                self.parse_param_list(mod, False)
                self.accept(",")
            self.expect(")")
        if self.at("("):
            self.nxt()
            self.parse_ports(mod)
        self.expect(";")
        while not self.at("endmodule"):
            t = self.peek()
            if t.k == "eof":
                raise Missing("%s: missing endmodule" % os.path.basename(self.path))
            self.parse_item(mod)
        self.nxt()
        return mod

    def parse_item(self, mod):
        t = self.peek()
        if t.t == ";" and t.k == "op":
            self.nxt()
            return
        if t.k != "id":
            self.skip_to_semi()
            return
        w = t.t
        if w in ("parameter", "localparam"):
            self.nxt()
            self.parse_param_list(mod, w == "localparam")
            self.expect(";")
        elif w in ("input", "output", "inout"):
            self.nxt()
            kind = "wire"
            while self.peek().k == "id" and self.peek().t in ("wire", "reg", "logic", "signed", "unsigned"):
                if self.peek().t in ("reg", "logic"):
                    kind = "reg"
                self.nxt()
            width = 1
            if self.at("["):
                msb, lsb = self.parse_range(mod)
                width = None if msb is None else abs(msb - lsb) + 1
            self.parse_decl_names(mod, kind, width)
        elif w in ("wire", "reg", "integer", "genvar", "real", "time", "logic", "tri", "supply0", "supply1"):
            self.nxt()
            self.parse_var_decl(mod, w)
        elif w == "assign":
            self.nxt()
            while True:
                line = self.peek().line
                lhs = self.parse_lvalue()
                self.expect("=")
                rhs = self.parse_expr()
                mod.assigns.append((lhs, rhs, line))
                if not self.accept(","):
                    break
            self.expect(";")
        elif w in ("always", "always_ff", "always_comb", "always_latch"):
            self.nxt()
            line = t.line
            if self.at("@"):
                self.nxt()
                if self.at("("):
                    self.skip_balanced("(", ")")
                else:
                    self.nxt()
            mod.always.append((self.parse_stmt(), line))
        elif w == "initial":
            self.nxt()
            self.parse_stmt()
        elif w == "function":
            self.nxt()
            start = self.i
            while not self.at("endfunction"):
                if self.peek().k == "eof":
                    raise Missing("%s: missing endfunction" % os.path.basename(self.path))
                self.nxt()
            toks = self.toks[start:self.i]
            self.nxt()
            fname = None
            for tk in toks:
                if tk.k == "id" and tk.t not in ("automatic", "signed", "integer", "reg", "input", "begin"):
                    fname = tk.t
                    break
            mod.funcs[fname] = " ".join(tk.t for tk in toks)
            mod.funcs[fname + "#line"] = toks[0].line if toks else t.line
        elif w == "task":
            while not self.at("endtask"):
                if self.peek().k == "eof":
                    return
                self.nxt()
            self.nxt()
        elif w == "generate":
            start = self.i
            while not self.at("endgenerate"):
                if self.peek().k == "eof":
                    raise Missing("%s: missing endgenerate" % os.path.basename(self.path))
                self.nxt()
            self.scan_instances(mod, self.toks[start:self.i])
            self.nxt()
        elif w in ("defparam", "specify", "timeunit", "timeprecision"):
            self.skip_to_semi()
        else:
            self.parse_inst(mod)

    def parse_inst(self, mod):
        mtype = self.nxt()
        if self.at("#"):
            self.nxt()
            self.skip_balanced("(", ")")
        while True:
            iname = self.nxt()
            if iname.k != "id":
                self.skip_to_semi()
                return
            while self.at("["):
                self.skip_balanced("[", "]")
            if not self.at("("):
                self.skip_to_semi()
                return
            self.nxt()
            conns = []
            while not self.at(")"):
                if self.at("."):
                    self.nxt()
                    pname = self.nxt().t
                    self.expect("(")
                    expr = None if self.at(")") else self.parse_expr()
                    self.expect(")")
                    conns.append((pname, expr))
                else:
                    conns.append((None, self.parse_expr()))
                if not self.accept(","):
                    break
            self.expect(")")
            mod.insts.append(Inst(mtype.t, iname.t, conns, mtype.line))
            if not self.accept(","):
                break
        self.expect(";")

    def scan_instances(self, mod, toks):
        """Instances inside generate blocks: 'ID [#(...)] ID (' pattern, ports not analysed."""
        kw = {"module", "begin", "end", "if", "else", "for", "case", "endcase", "genvar", "assign",
              "always", "wire", "reg", "integer", "localparam", "parameter", "generate", "input",
              "output", "function", "endfunction", "initial", "default"}
        i = 0
        while i + 2 < len(toks):
            a, b, c = toks[i], toks[i + 1], toks[i + 2]
            if a.k == "id" and a.t not in kw and not a.t.startswith("$"):
                if b.k == "id" and b.t not in kw and c.t in ("(", "["):
                    mod.insts.append(Inst(a.t, b.t, [], a.line))
                    i += 2
                    continue
                if b.t == "#" and c.t == "(":
                    depth, j = 0, i + 2
                    while j < len(toks):
                        if toks[j].t == "(":
                            depth += 1
                        elif toks[j].t == ")":
                            depth -= 1
                            if depth == 0:
                                break
                        j += 1
                    if j + 2 < len(toks) and toks[j + 1].k == "id" and toks[j + 2].t in ("(", "["):
                        mod.insts.append(Inst(a.t, toks[j + 1].t, [], a.line))
                        i = j + 1
                        continue
            i += 1


_CACHE = {}


def parse_file(path):
    """-> {module name: Module}.  Cached per absolute path."""
    ap = os.path.abspath(path)
    if ap in _CACHE:
        return _CACHE[ap]
    try:
        text = open(ap, encoding="utf-8", errors="replace").read()
    except IOError as e:
        raise Missing("cannot read %s: %s" % (path, e))
    p = Parser(tokenize(strip_comments(text)), ap)
    mods = {}
    while p.peek().k != "eof":
        if p.at("module") or p.at("macromodule"):
            m = p.parse_module()
            mods[m.name] = m
        else:
            p.nxt()
    _CACHE[ap] = mods
    return mods


def get_module(path, name=None):
    mods = parse_file(path)
    if name is None:
        if len(mods) != 1:
            raise Missing("%s: %d modules, name required" % (path, len(mods)))
        return list(mods.values())[0]
    if name not in mods:
        raise Missing("%s: module %s not found" % (path, name))
    return mods[name]


# ----------------------------------------------------------------------------- AST utilities


def fmt(ast):
    """Compact source-like rendering of an expression."""
    k = ast[0]
    if k == "num":
        return ast[3]
    if k == "id":
        return ast[1]
    if k == "str":
        return ast[1]
    if k == "idx":
        return "%s[%s]" % (fmt(ast[1]), fmt(ast[2]))
    if k == "sel":
        return "%s[%s:%s]" % (fmt(ast[1]), fmt(ast[2]), fmt(ast[3]))
    if k == "isel":
        return "%s[%s%s%s]" % (fmt(ast[1]), fmt(ast[2]), ast[4], fmt(ast[3]))
    if k == "cat":
        return "{%s}" % ", ".join(fmt(x) for x in ast[1])
    if k == "rep":
        return "{%s{%s}}" % (fmt(ast[1]), ", ".join(fmt(x) for x in ast[2]))
    if k == "un":
        return "%s%s" % (ast[1], fmt(ast[2]))
    if k == "bin":
        return "(%s %s %s)" % (fmt(ast[2]), ast[1], fmt(ast[3]))
    if k == "cond":
        return "(%s ? %s : %s)" % (fmt(ast[1]), fmt(ast[2]), fmt(ast[3]))
    if k == "call":
        return "%s(%s)" % (ast[1], ", ".join(fmt(x) for x in ast[2]))
    return "?"


def ids(ast, out=None):
    """Set of identifier names appearing in an expression."""
    out = set() if out is None else out
    k = ast[0]
    if k == "id":
        out.add(ast[1])
    elif k in ("idx", "sel", "isel"):
        ids(ast[1], out)
        for x in ast[2:4]:
            ids(x, out)
    elif k == "cat":
        for x in ast[1]:
            ids(x, out)
    elif k == "rep":
        ids(ast[1], out)
        for x in ast[2]:
            ids(x, out)
    elif k == "un":
        ids(ast[2], out)
    elif k == "bin":
        ids(ast[2], out)
        ids(ast[3], out)
    elif k == "cond":
        for x in ast[1:4]:
            ids(x, out)
    elif k == "call":
        for x in ast[2]:
            ids(x, out)
    return out


def base_name(ast):
    """Name of the signal an lvalue/select refers to (None for concatenations)."""
    k = ast[0]
    if k == "id":
        return ast[1]
    if k in ("idx", "sel", "isel"):
        return base_name(ast[1])
    return None


def ceval(ast, env):
    """Constant-fold; raises Missing when the expression is not constant under env."""
    k = ast[0]
    if k == "num":
        if ast[2] is None:
            raise Missing("x/z literal %s" % ast[3])
        return ast[2]
    if k == "id":
        if ast[1] in env:
            return env[ast[1]]
        raise Missing("not constant: %s" % ast[1])
    if k == "un":
        v = ceval(ast[2], env)
        return {"-": -v, "+": v, "!": int(not v), "~": ~v}[ast[1]] if ast[1] in "-+!~" else _bad(ast)
    if k == "bin":
        a, b, op = ceval(ast[2], env), ceval(ast[3], env), ast[1]
        if op == "+":
            return a + b
        if op == "-":
            return a - b
        if op == "*":
            return a * b
        if op == "/":
            return a // b if b else _bad(ast)
        if op == "%":
            return a % b if b else _bad(ast)
        if op == "<<":
            return a << b
        if op == ">>":
            return a >> b
        if op == "&":
            return a & b
        if op == "|":
            return a | b
        if op == "^":
            return a ^ b
        if op == "**":
            return a ** b
        if op in ("==", "!=", "<", "<=", ">", ">="):
            return int({"==": a == b, "!=": a != b, "<": a < b, "<=": a <= b, ">": a > b, ">=": a >= b}[op])
        if op == "&&":
            return int(bool(a) and bool(b))
        if op == "||":
            return int(bool(a) or bool(b))
        return _bad(ast)
    if k == "cond":
        return ceval(ast[2], env) if ceval(ast[1], env) else ceval(ast[3], env)
    if k == "call" and ast[1] == "$clog2":
        v = ceval(ast[2][0], env)
        return max(0, (v - 1).bit_length())
    return _bad(ast)


def _bad(ast):
    raise Missing("cannot fold %s" % fmt(ast))


def ewidth(ast, mod):
    """Self-determined width of an expression, or None if unknown."""
    k = ast[0]
    if k == "num":
        return ast[1] if ast[1] is not None else 32
    if k == "id":
        s = mod.sym(ast[1])
        if s is not None:
            return s.width
        if ast[1] in mod.params:
            past = mod.param_ast.get(ast[1])
            if past is not None and past != ast:
                pw = ewidth(past, mod)
                if pw is not None:
                    return pw
            return 32
        return None
    if k == "idx":
        b = ast[1]
        if b[0] == "id":
            s = mod.sym(b[1])
            if s is not None and s.dims:
                return s.width
        if b[0] == "idx":                                    # a[i][j] on an array
            bb = b[1]
            if bb[0] == "id":
                s = mod.sym(bb[1])
                if s is not None and s.dims:
                    return 1
        return 1
    if k == "sel":
        try:
            return abs(mod.ceval(ast[2]) - mod.ceval(ast[3])) + 1
        except Missing:
            return None
    if k == "isel":
        try:
            return mod.ceval(ast[3])
        except Missing:
            return None
    if k == "cat":
        ws = [ewidth(x, mod) for x in ast[1]]
        return None if any(w is None for w in ws) else sum(ws)
    if k == "rep":
        try:
            n = mod.ceval(ast[1])
        except Missing:
            return None
        ws = [ewidth(x, mod) for x in ast[2]]
        return None if any(w is None for w in ws) else n * sum(ws)
    if k == "un":
        return ewidth(ast[2], mod) if ast[1] in ("-", "+", "~") else 1
    if k == "bin":
        op = ast[1]
        if op in ("==", "!=", "===", "!==", "<", "<=", ">", ">=", "&&", "||"):
            return 1
        a, b = ewidth(ast[2], mod), ewidth(ast[3], mod)
        if op in ("<<", ">>", "<<<", ">>>", "**"):
            return a
        return None if a is None or b is None else max(a, b)
    if k == "cond":
        a, b = ewidth(ast[2], mod), ewidth(ast[3], mod)
        return None if a is None or b is None else max(a, b)
    if k == "call":
        return 32 if ast[1] in ("$clog2", "$signed", "$unsigned") else None
    return None


def cat_layout(ast, mod, flatten=True):
    """Bit layout of a concatenation from the LSB: [(lsb, msb, item_ast)].

    flatten=True expands nested concatenations/replications down to their leaves."""
    if ast[0] != "cat":
        w = ewidth(ast, mod)
        if w is None:
            raise Missing("width of %s unknown" % fmt(ast))
        return [(0, w - 1, ast)]
    items = []
    for it in reversed(ast[1]):
        if flatten and it[0] == "cat":
            sub = cat_layout(it, mod, True)
            items.append(("sub", sub))
            continue
        if flatten and it[0] == "rep":
            try:
                n = mod.ceval(it[1])
            except Missing:
                n = None
            if n is not None:
                one = cat_layout(("cat", it[2]), mod, True)
                for _ in range(n):
                    items.append(("sub", one))
                continue
        w = ewidth(it, mod)
        if w is None:
            raise Missing("width of %s unknown" % fmt(it))
        items.append(("leaf", w, it))
    out = []
    pos = 0
    for ent in items:
        if ent[0] == "leaf":
            out.append((pos, pos + ent[1] - 1, ent[2]))
            pos += ent[1]
        else:
            sub = ent[1]
            for lsb, msb, a in sub:
                out.append((pos + lsb, pos + msb, a))
            pos += (sub[-1][1] + 1) if sub else 0
    return out


def driver_of(layout, name_re):
    """Entries of a layout whose expression mentions an identifier matching name_re."""
    rx = re.compile(name_re)
    hits = []
    for lsb, msb, a in layout:
        if any(rx.search(n) for n in ids(a)):
            hits.append((lsb, msb, a))
    return hits


# ----------------------------------------------------------------------------- statement queries


def walk_stmts(stmt, conds=()):
    """Yield (node, conds) for every statement node; conds = path of ('if',cond,bool) / ('case',sel,labels)."""
    yield stmt, conds
    k = stmt[0]
    if k == "blk":
        for s in stmt[1]:
            for x in walk_stmts(s, conds):
                yield x
    elif k == "if":
        for x in walk_stmts(stmt[2], conds + (("if", stmt[1], True),)):
            yield x
        if stmt[3] is not None:
            for x in walk_stmts(stmt[3], conds + (("if", stmt[1], False),)):
                yield x
    elif k == "case":
        for labels, s in stmt[3]:
            for x in walk_stmts(s, conds + (("case", stmt[2], labels),)):
                yield x
    elif k == "loop":
        for x in walk_stmts(stmt[1], conds):
            yield x


def assigns_in(stmt, conds=()):
    """Yield (lhs, rhs, nonblocking, line, conds) for every assignment under stmt."""
    for node, c in walk_stmts(stmt, conds):
        if node[0] == "asg":
            yield node[1], node[2], node[3], node[4], c


def all_assigns(mod):
    """Every assignment of a module: continuous ones with conds=() and procedural ones."""
    for lhs, rhs, line in mod.assigns:
        yield lhs, rhs, False, line, ()
    for stmt, _ in mod.always:
        for x in assigns_in(stmt):
            yield x


def case_tables(mod, selector):
    """Case statements whose selector is the identifier `selector`.

    -> list of (case_node, conds_to_it, {int_label: stmt}, default_stmt|None)."""
    out = []
    for stmt, _ in mod.always:
        for node, c in walk_stmts(stmt):
            if node[0] == "case" and node[2] == ("id", selector):
                table = {}
                default = None
                for labels, s in node[3]:
                    if labels is None:
                        default = s
                        continue
                    for lab in labels:
                        try:
                            table[mod.ceval(lab)] = s
                        except Missing:
                            pass
                out.append((node, c, table, default))
    return out


def reset_values(mod, rst="rst_n"):
    """Assignments in the reset branch of clocked always blocks: {name: rhs_ast}."""
    out = {}
    for stmt, _ in mod.always:
        node = stmt
        if node[0] == "blk" and len(node[1]) == 1:
            node = node[1][0]
        if node[0] != "if":
            continue
        cond = node[1]
        neg = cond[0] == "un" and cond[1] == "!" and cond[2] == ("id", rst)
        if not neg:
            continue
        for lhs, rhs, nb, line, c in assigns_in(node[2]):
            n = base_name(lhs)
            if n is not None and n not in out:
                out[n] = (rhs, line)
    return out


def stmt_text(stmt):
    """Flat text of all expressions inside a statement (for 'does this block mention X' tests)."""
    parts = []
    for node, _ in walk_stmts(stmt):
        if node[0] == "asg":
            parts.append("%s %s %s" % (fmt(node[1]), "<=" if node[3] else "=", fmt(node[2])))
        elif node[0] == "if":
            parts.append("if " + fmt(node[1]))
        elif node[0] == "case":
            parts.append("case " + fmt(node[2]))
    return "\n".join(parts)
