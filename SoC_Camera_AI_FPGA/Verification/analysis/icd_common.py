"""icd_common.py - check registry, value formatting and report logic of the ICD cross-check.

A check compares up to three renderings of one ICD fact: Spec Appendix D (authoritative),
the RTL source and the firmware.  Every pair of available values is compared; the check
fails when any pair differs or any source could not be read (fail closed).  Output is
one line per check:

    ICD-nnn PASS|FAIL|BLOCKED <what> (spec=.. rtl=.. fw=..) [<spec!=rtl ...>]

Part of Verification/analysis/check_icd.py (VM-10b, P8-09b, F7-06).  Python 3.9, stdlib only.
"""
import sys

sys.dont_write_bytecode = True


class Missing(Exception):
    """A source could not be read or a pattern was not found (fail closed)."""


class Undecidable(Missing):
    """The RTL/firmware shape is outside what the static extractor can decide (reported BLOCKED,
    with the plan item whose simulation covers it); never reported as PASS."""


class Blocked(Exception):
    """A required tool is missing (reported as BLOCKED, never as PASS)."""


class _NA(object):
    def __repr__(self):
        return "NA"


NA = _NA()          # this source has no opinion on the fact


class Err(object):
    """Extraction failure for one source of one check."""

    def __init__(self, msg):
        self.msg = str(msg)

    def __repr__(self):
        return "ERR(%s)" % self.msg


class Hx(int):
    """An int that prints as 0x%0*X (equality with plain ints is unchanged)."""

    def __new__(cls, value, digits=2):
        obj = int.__new__(cls, value)
        obj.digits = digits
        return obj

    def __str__(self):
        return "0x%0*X" % (self.digits, int(self))

    __repr__ = __str__


class Bits(object):
    """A bit range [msb:lsb] of a register or word."""

    __slots__ = ("msb", "lsb")

    def __init__(self, msb, lsb=None):
        self.msb = int(msb)
        self.lsb = int(msb if lsb is None else lsb)

    def __eq__(self, other):
        return isinstance(other, Bits) and (self.msb, self.lsb) == (other.msb, other.lsb)

    def __ne__(self, other):
        return not self.__eq__(other)

    def __hash__(self):
        return hash((self.msb, self.lsb))

    def __str__(self):
        return "[%d]" % self.msb if self.msb == self.lsb else "[%d:%d]" % (self.msb, self.lsb)

    __repr__ = __str__

    @property
    def width(self):
        return self.msb - self.lsb + 1


class Bytes(object):
    """A byte range of a record: '@12' or '@14..15'."""

    __slots__ = ("lo", "hi")

    def __init__(self, lo, hi=None):
        self.lo = int(lo)
        self.hi = int(lo if hi is None else hi)

    def __eq__(self, other):
        return isinstance(other, Bytes) and (self.lo, self.hi) == (other.lo, other.hi)

    def __ne__(self, other):
        return not self.__eq__(other)

    def __hash__(self):
        return hash((self.lo, self.hi))

    def __str__(self):
        return "@%d" % self.lo if self.lo == self.hi else "@%d..%d" % (self.lo, self.hi)

    __repr__ = __str__


class Val(object):
    """A value read from one source plus where it came from."""

    __slots__ = ("value", "where", "text")

    def __init__(self, value, where="", text=None):
        self.value = value
        self.where = where
        self.text = text

    def render(self):
        if self.text is not None:
            return self.text
        return fmt(self.value)


def fmt(v):
    if isinstance(v, (list, tuple)):
        return ",".join(fmt(x) for x in v)
    if isinstance(v, (set, frozenset)):
        return ",".join(fmt(x) for x in sorted(v))
    if isinstance(v, bool):
        return "yes" if v else "no"
    if isinstance(v, Hx):
        return str(v)
    if isinstance(v, int):
        return str(v)
    if v is None:
        return "-"
    return str(v)


def val(v, where=""):
    if isinstance(v, (Val, Err)) or v is NA:
        return v
    return Val(v, where)


SRC = ("spec", "rtl", "fw")


class Res(object):
    """Result of one check."""

    def __init__(self, spec=NA, rtl=NA, fw=NA, eq=None, note=None, force_fail=None,
                 blocked=None, info=None):
        self.vals = {"spec": val(spec), "rtl": val(rtl), "fw": val(fw)}
        self.info = dict(info or {})        # shown after the sources, never compared
        self.eq = eq or (lambda a, b: a == b)
        self.note = note                # one-line explanation shown on FAIL
        self.force_fail = force_fail    # override: message, check fails regardless of values
        self.blocked = blocked
        self.detail = []                # extra evidence lines (shown with -v)
        self.pairs = {}
        self.ok = True
        self.evaluate()

    def evaluate(self):
        self.pairs = {}
        errs = [k for k in SRC if isinstance(self.vals[k], Err)]
        present = [k for k in SRC if isinstance(self.vals[k], Val)]
        ok = not errs and self.force_fail is None
        for i in range(len(present)):
            for j in range(i + 1, len(present)):
                a, b = present[i], present[j]
                same = bool(self.eq(self.vals[a].value, self.vals[b].value))
                self.pairs["%s~%s" % (a, b)] = same
                if not same:
                    ok = False
        self.ok = ok

    def line(self, cid, title):
        if self.blocked:
            return "%s BLOCKED %s (%s)" % (cid, title, self.blocked)
        parts = []
        for k in SRC:
            v = self.vals[k]
            if v is NA:
                continue
            if isinstance(v, Err):
                parts.append("%s=ERR:%s" % (k, v.msg))
            else:
                parts.append("%s=%s" % (k, v.render()))
        for k, v in self.info.items():
            parts.append("%s=%s" % (k, v))
        s = "%s %s %s" % (cid, "PASS" if self.ok else "FAIL", title)
        if parts:
            s += " (%s)" % " ".join(parts)
        if not self.ok:
            bad = ["%s!=%s" % tuple(p.split("~")) for p, same in sorted(self.pairs.items())
                   if not same]
            if bad:
                s += " <%s>" % " ".join(bad)
            if self.force_fail:
                s += " <%s>" % self.force_fail
            if self.note:
                s += " -- %s" % self.note
        return s

    def evidence(self):
        out = []
        for k in SRC:
            v = self.vals[k]
            if isinstance(v, Val) and v.where:
                out.append("    %s: %s" % (k, v.where))
        out.extend("    " + d for d in self.detail)
        return out


class Check(object):
    def __init__(self, num, title, func, section="", ref="", tags=()):
        self.num = num
        self.cid = "ICD-%03d" % num
        self.title = title
        self.func = func
        self.section = section
        self.ref = ref
        self.tags = tuple(tags)


REGISTRY = []
_SEEN = set()


def register(num, title, section="", ref="", tags=()):
    """Decorator: register check function(ctx) -> Res under ICD-<num>."""
    def deco(fn):
        if num in _SEEN:
            raise ValueError("duplicate check id %d" % num)
        _SEEN.add(num)
        REGISTRY.append(Check(num, title, fn, section, ref, tags))
        return fn
    return deco


def grab(fn, *args, **kw):
    """Call an extractor; map Missing to Err so one broken source fails only its check."""
    try:
        return fn(*args, **kw)
    except Undecidable as e:
        raise Blocked(str(e))
    except Missing as e:
        return Err(e)
    except Blocked:
        raise
    except Exception as e:       # extractor bug: still fail closed, but say so
        return Err("%s: %s" % (type(e).__name__, e))


def run_checks(ctx, only=None, verbose=False, out=None):
    """Run the registered checks; returns list of (check, Res)."""
    out = out or sys.stdout
    results = []
    for chk in sorted(REGISTRY, key=lambda c: c.num):
        if only and chk.num not in only:
            continue
        try:
            res = chk.func(ctx)
        except Blocked as e:
            res = Res(blocked=str(e))
        except Missing as e:
            res = Res(spec=Err(e), force_fail="extraction")
        except Exception as e:   # a check bug must not silently pass
            res = Res(spec=Err("%s: %s" % (type(e).__name__, e)), force_fail="check-error")
        results.append((chk, res))
        out.write(res.line(chk.cid, chk.title) + "\n")
        if verbose:
            for ln in res.evidence():
                out.write(ln + "\n")
    return results


def summarize(results):
    n = len(results)
    npass = sum(1 for _, r in results if not r.blocked and r.ok)
    nblock = sum(1 for _, r in results if r.blocked)
    nfail = n - npass - nblock
    pair_fail = {}
    for _, r in results:
        for p, same in r.pairs.items():
            if not same:
                pair_fail[p] = pair_fail.get(p, 0) + 1
    return {"checks": n, "pass": npass, "fail": nfail, "blocked": nblock, "pairs": pair_fail}


def error_values(results):
    """[(check id, source, message)] for every source whose extraction failed (an Err value)."""
    out = []
    for c, r in results:
        for k in SRC:
            v = r.vals[k]
            if isinstance(v, Err):
                out.append((c.cid, k, v.msg))
    return out


def failing_ids(results):
    return sorted(c.cid for c, r in results if not r.blocked and not r.ok)
