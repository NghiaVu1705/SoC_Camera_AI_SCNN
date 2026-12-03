"""icd_cflow.py - tiny C reader for the DDR-access rule: top-level functions, statement trees, call sites
with the path condition that guards each call.

Question answered (ICD-197): which calls to a function that dereferences a byte/halfword pointer can be
reached with an operand that lies in the DDR window?  A call is accepted only when every pointer
parameter of the caller that is passed on is proven NOT to be in the DDR window on that path, i.e. the
call sits in the else-part of `if (IS_DDR(x))`, after an early `return` taken when IS_DDR(x), or under a
`!IS_DDR(x)` / `x >= WINDOW_END` condition.

Handled subset (what freestanding firmware helpers use): blocks, if/else chains, return, for/while
loops, expression and declaration statements, conditions built from ! && || and parentheses.  Anything
else (switch, goto, do, labels, unknown characters) raises Undecidable, so a re-written primitive can
never turn into a silent PASS; the caller reports it as a failing check.
"""
import re
import sys

from icd_common import Undecidable

sys.dont_write_bytecode = True

_TOK = re.compile(r"""\s+|(?P<id>[A-Za-z_]\w*)|(?P<num>0[xX][0-9a-fA-F]+[uUlL]*|\d+[uUlL]*)"""
                  r"""|(?P<str>"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])+')"""
                  r"""|(?P<op><<=|>>=|->|<<|>>|<=|>=|==|!=|&&|\|\||\+\+|--|[-+*/%&|^~!<>=?:;,.(){}\[\]])""")

SUBWORD_TYPES = ("char", "uint8_t", "int8_t", "uint16_t", "int16_t", "short")
TYPE_WORDS = frozenset(("const", "volatile", "unsigned", "signed", "char", "short", "int", "long", "void",
                        "uint8_t", "int8_t", "uint16_t", "int16_t", "uint32_t", "int32_t", "uint64_t",
                        "int64_t", "size_t", "uintptr_t", "intptr_t", "ptrdiff_t", "struct", "mem_word_t"))
KEYWORDS = frozenset(("if", "else", "while", "for", "switch", "return", "sizeof", "do", "goto"))
DDR_PRED = re.compile(r"(?i)(?:is_?ddr|in_?ddr)")
DDR_BOUND = re.compile(r"(?i)(?:window_end|ddr_end|ddr_limit)")
CMP_OPS = ("==", "!=", "<", ">", "<=", ">=")


def tokenize(text):
    """[(text, line, kind)] for comment-free C text; preprocessor lines are dropped."""
    out, cont = [], False
    for ln in text.split("\n"):
        if cont or ln.lstrip().startswith("#"):
            cont = ln.rstrip().endswith("\\")
            out.append("")
        else:
            out.append(ln)
    text = "\n".join(out)
    toks, pos, line, n = [], 0, 1, len(text)
    while pos < n:
        m = _TOK.match(text, pos)
        if not m:
            raise Undecidable("C reader: unexpected character %r at line %d" % (text[pos], line))
        if m.lastgroup:
            toks.append((m.group(0), line, m.lastgroup))
        line += m.group(0).count("\n")
        pos = m.end()
    return toks


class Func(object):
    def __init__(self, name, params, body, line, static):
        self.name, self.params, self.body, self.line, self.static = name, params, body, line, static

    def pointer_params(self):
        """Names of the pointer parameters (a parameter whose tokens contain '*')."""
        res, cur = [], []
        for t in self.params + [(",", 0, "op")]:
            if t[0] == "," :
                ids = [x[0] for x in cur if x[2] == "id"]
                if any(x[0] == "*" for x in cur) and ids:
                    res.append(ids[-1])
                cur = []
            else:
                cur.append(t)
        return res


def functions(toks):
    """Top-level function definitions {name: Func}."""
    funcs, depth, i, n = {}, 0, 0, len(toks)
    while i < n:
        t = toks[i][0]
        if t == "{":
            if depth == 0 and i > 0 and toks[i - 1][0] == ")":
                j, pd = i - 1, 0
                while j >= 0:
                    if toks[j][0] == ")":
                        pd += 1
                    elif toks[j][0] == "(":
                        pd -= 1
                        if pd == 0:
                            break
                    j -= 1
                if j > 0 and toks[j - 1][2] == "id":
                    k, bd = i, 0
                    while k < n:
                        if toks[k][0] == "{":
                            bd += 1
                        elif toks[k][0] == "}":
                            bd -= 1
                            if bd == 0:
                                break
                        k += 1
                    else:
                        raise Undecidable("C reader: unbalanced braces in %s" % toks[j - 1][0])
                    s = j - 1
                    while s > 0 and toks[s - 1][0] not in (";", "}", "{"):
                        s -= 1
                    funcs[toks[j - 1][0]] = Func(toks[j - 1][0], toks[j + 1:i - 1], toks[i + 1:k], toks[j - 1][1],
                                                 any(x[0] == "static" for x in toks[s:j - 1]))
                    i = k + 1
                    continue
            depth += 1
        elif t == "}":
            depth -= 1
        i += 1
    return funcs


def has_subword_pointer(toks):
    """True when the tokens declare or cast a pointer to a byte/halfword type."""
    for i, (t, _, _) in enumerate(toks):
        if t in SUBWORD_TYPES:
            j = i + 1
            while j < len(toks) and toks[j][0] in ("const", "volatile"):
                j += 1
            if j < len(toks) and toks[j][0] == "*":
                return True
    return False


def calls_in(toks):
    """[(callee, [arg token lists], line)] for every identifier followed by '(' (keywords excluded)."""
    res = []
    for i, (t, line, kind) in enumerate(toks):
        if kind != "id" or t in KEYWORDS or i + 1 >= len(toks) or toks[i + 1][0] != "(":
            continue
        depth, j, args, cur = 0, i + 1, [], []
        while j < len(toks):
            x = toks[j][0]
            if x == "(":
                depth += 1
                if depth > 1:
                    cur.append(toks[j])
            elif x == ")":
                depth -= 1
                if depth == 0:
                    if cur or args:
                        args.append(cur)
                    break
                cur.append(toks[j])
            elif x == "," and depth == 1:
                args.append(cur)
                cur = []
            else:
                cur.append(toks[j])
            j += 1
        else:
            raise Undecidable("C reader: unbalanced parentheses in a call to %s (line %d)" % (t, line))
        res.append((t, args, line))
    return res


# ----------------------------------------------------------------------------- conditions


def _strip_parens(toks):
    while len(toks) >= 2 and toks[0][0] == "(" and toks[-1][0] == ")":
        d = 0
        for k, x in enumerate(toks):
            d += x[0] == "("
            d -= x[0] == ")"
            if d == 0 and k < len(toks) - 1:
                return toks
        toks = toks[1:-1]
    return toks


def _split_top(toks, op):
    parts, cur, d = [], [], 0
    for x in toks:
        if x[0] in "([":
            d += 1
        elif x[0] in ")]":
            d -= 1
        if d == 0 and x[0] == op:
            parts.append(cur)
            cur = []
        else:
            cur.append(x)
    parts.append(cur)
    return parts


def _has_top(toks, ops):
    d = 0
    for x in toks:
        if x[0] in "([":
            d += 1
        elif x[0] in ")]":
            d -= 1
        elif d == 0 and x[0] in ops:
            return True
    return False


def cond_ast(toks):
    toks = _strip_parens(toks)
    parts = _split_top(toks, "||")
    if len(parts) > 1:
        return ("or", [cond_ast(p) for p in parts])
    parts = _split_top(toks, "&&")
    if len(parts) > 1:
        return ("and", [cond_ast(p) for p in parts])
    if toks and toks[0][0] == "!" and not _has_top(toks[1:], CMP_OPS):
        return ("not", cond_ast(toks[1:]))
    return ("atom", toks)


def _ids(toks):
    return [x[0] for x in toks if x[2] == "id" and x[0] not in TYPE_WORDS]


def atom_literal(toks):
    """('ddr', name, polarity) for IS_DDR(x) / x < WINDOW_END (polarity True) and x >= WINDOW_END
    (polarity False); ('opaque', text, True) for anything else."""
    toks = _strip_parens(toks)
    if len(toks) >= 4 and toks[0][2] == "id" and DDR_PRED.search(toks[0][0]) and toks[1][0] == "(" \
            and toks[-1][0] == ")":
        ids = _ids(toks[2:-1])
        if len(ids) == 1:
            return ("ddr", ids[0], True)
    for op, pol in (("<", True), (">=", False)):
        if _has_top(toks, (op,)):
            k = [x[0] for x in toks].index(op)
            left, right = _ids(toks[:k]), _ids(toks[k + 1:])
            if len(left) == 1 and len(right) == 1 and DDR_BOUND.search(right[0]):
                return ("ddr", left[0], pol)
    return ("opaque", " ".join(x[0] for x in toks), True)


def true_set(ast):
    k = ast[0]
    if k == "atom":
        return {atom_literal(ast[1])}
    if k == "not":
        return false_set(ast[1])
    if k == "and":
        return set().union(*[true_set(a) for a in ast[1]])
    sets = [true_set(a) for a in ast[1]]
    return set.intersection(*sets)


def false_set(ast):
    k = ast[0]
    if k == "atom":
        lit = atom_literal(ast[1])
        return {(lit[0], lit[1], not lit[2])}
    if k == "not":
        return true_set(ast[1])
    if k == "or":
        return set().union(*[false_set(a) for a in ast[1]])
    sets = [false_set(a) for a in ast[1]]
    return set.intersection(*sets)


# ----------------------------------------------------------------------------- statements


class _Parser(object):
    def __init__(self, toks):
        self.t, self.i = toks, 0

    def peek(self):
        return self.t[self.i][0] if self.i < len(self.t) else None

    def expect(self, s):
        if self.peek() != s:
            raise Undecidable("C reader: expected %r near line %d" % (s, self.t[min(self.i, len(self.t) - 1)][1]))
        self.i += 1

    def balanced(self, open_, close):
        self.expect(open_)
        start, d = self.i, 1
        while self.i < len(self.t):
            x = self.t[self.i][0]
            d += x == open_
            d -= x == close
            if d == 0:
                body = self.t[start:self.i]
                self.i += 1
                return body
            self.i += 1
        raise Undecidable("C reader: unbalanced %s" % open_)

    def stmt(self):
        p = self.peek()
        if p is None:
            raise Undecidable("C reader: statement expected at end of body")
        if p == "{":
            self.i += 1
            items = []
            while self.peek() != "}":
                if self.peek() is None:
                    raise Undecidable("C reader: unterminated block")
                items.append(self.stmt())
            self.i += 1
            return ("block", items)
        if p == "if":
            self.i += 1
            cond = self.balanced("(", ")")
            then = self.stmt()
            els = None
            if self.peek() == "else":
                self.i += 1
                els = self.stmt()
            return ("if", cond, then, els)
        if p in ("while", "for"):
            self.i += 1
            hdr = self.balanced("(", ")")
            return ("loop", hdr, self.stmt())
        if p in ("do", "switch", "goto", "case", "default"):
            raise Undecidable("C reader: '%s' statement is not supported (line %d)" % (p, self.t[self.i][1]))
        start, d = self.i, 0
        while self.i < len(self.t):
            x = self.t[self.i][0]
            if x in "({[":
                d += 1
            elif x in ")}]":
                d -= 1
            elif x == ";" and d == 0:
                self.i += 1
                return ("return" if p == "return" else "expr", self.t[start:self.i - 1])
            self.i += 1
        raise Undecidable("C reader: statement without ';'")


def parse_body(toks):
    ps = _Parser(toks)
    items = []
    while ps.peek() is not None:
        items.append(ps.stmt())
    return ("block", items)


def walk(node, pc, sink):
    """Record every call as (callee, args, frozenset(pc), line) into sink.
    Returns (falls_through, pc_at_end)."""
    k = node[0]
    if k == "block":
        for s in node[1]:
            ft, pc = walk(s, pc, sink)
            if not ft:
                return False, pc
        return True, pc
    if k in ("expr", "return"):
        for c in calls_in(node[1]):
            sink.append((c[0], c[1], frozenset(pc), c[2]))
        return k == "expr", pc
    if k == "loop":
        for c in calls_in(node[1]):
            sink.append((c[0], c[1], frozenset(pc), c[2]))
        walk(node[2], pc, sink)
        return True, pc
    # if
    for c in calls_in(node[1]):
        sink.append((c[0], c[1], frozenset(pc), c[2]))
    ast = cond_ast(node[1])
    ft_t, pc_t = walk(node[2], pc | true_set(ast), sink)
    if node[3] is not None:
        ft_e, pc_e = walk(node[3], pc | false_set(ast), sink)
    else:
        ft_e, pc_e = True, pc | false_set(ast)
    if ft_t and ft_e:
        return True, pc_t & pc_e
    if ft_t:
        return True, pc_t
    if ft_e:
        return True, pc_e
    return False, pc


def arg_pointer_params(arg, pointer_params):
    return [x for x in dict.fromkeys(t[0] for t in arg if t[2] == "id") if x in pointer_params]


class CFlow(object):
    """Functions of one translation unit (comment-free text) and the DDR reachability analysis."""

    def __init__(self, text):
        self.toks = tokenize(text)
        self.funcs = functions(self.toks)

    def byte_reaching(self, exclude=()):
        """Functions (outside `exclude`) that dereference a sub-word pointer, directly or through a callee."""
        bw = set(n for n, f in self.funcs.items() if n not in exclude and has_subword_pointer(f.body))
        changed = True
        while changed:
            changed = False
            for n, f in self.funcs.items():
                if n in bw or n in exclude:
                    continue
                if any(c[0] in bw for c in calls_in(f.body)):
                    bw.add(n)
                    changed = True
        return bw

    def dispatch_violations(self, primitives, fname="mem.c"):
        """(violations, facts): calls from `primitives` to byte-reaching helpers that are not guarded by a
        negative DDR test of every pointer operand passed on."""
        helpers = self.byte_reaching(exclude=primitives)
        viol, checked, guarded = [], 0, 0
        for pn in primitives:
            f = self.funcs.get(pn)
            if f is None:
                continue
            sink = []
            walk(parse_body(f.body), frozenset(), sink)
            pp = f.pointer_params()
            for callee, args, pc, line in sink:
                if callee not in helpers:
                    continue
                operands = []
                for a in args:
                    operands.extend(arg_pointer_params(a, pp))
                checked += 1
                missing = [o for o in dict.fromkeys(operands) if ("ddr", o, False) not in pc]
                if missing:
                    viol.append("%s:%d %s -> %s(%s) reachable with a DDR operand (no !DDR test of %s)" % (
                        fname, line, pn, callee, ", ".join(dict.fromkeys(operands)), ", ".join(missing)))
                else:
                    guarded += 1
        return viol, {"helpers": sorted(helpers), "calls_checked": checked, "calls_guarded": guarded}
