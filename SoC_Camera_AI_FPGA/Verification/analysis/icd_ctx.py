"""icd_ctx.py - per-run context (lazy sources) and helpers shared by the check modules."""
import os
import sys

from icd_common import Bits, Hx, Missing, NA, Res, grab

sys.dont_write_bytecode = True

DEFAULT_ROOT = "/tmp/eits_pkg"


def default_root():
    """Package root: the tree this script lives in when it has Documents/ + SoC_Camera_AI_FPGA/,
    else the campaign alias /tmp/eits_pkg."""
    here = os.path.dirname(os.path.abspath(__file__))
    cand = os.path.abspath(os.path.join(here, "..", "..", ".."))
    if os.path.isdir(os.path.join(cand, "Documents", "Specification")) and \
       os.path.isdir(os.path.join(cand, "SoC_Camera_AI_FPGA")):
        return cand
    return DEFAULT_ROOT


class _Lazy(object):
    """Cache either the value or the exception of a loader."""

    def __init__(self, fn):
        self.fn = fn
        self.done = False
        self.val = None
        self.exc = None

    def get(self):
        if not self.done:
            try:
                self.val = self.fn()
            except Missing as e:
                self.exc = e
            self.done = True
        if self.exc is not None:
            raise self.exc
        return self.val


class Ctx(object):
    def __init__(self, root, sim=True):
        import icd_spec
        import icd_rtl
        import icd_fw
        self.root = os.path.abspath(root)
        self.fpga = os.path.join(self.root, "SoC_Camera_AI_FPGA")
        self.sim = sim
        self._spec = _Lazy(lambda: icd_spec.SpecICD(icd_spec.find_spec(self.root)))
        self._rtl = _Lazy(lambda: icd_rtl.Rtl(self.fpga))
        self._fw = _Lazy(lambda: icd_fw.Fw(self.fpga))
        self.cache = {}

    @property
    def spec(self):
        return self._spec.get()

    @property
    def rtl(self):
        return self._rtl.get()

    @property
    def fw(self):
        return self._fw.get()

    def sim_env(self):
        """SimEnv for the RTL probes; Blocked when simulation is disabled or iverilog is missing."""
        from icd_common import Blocked
        if not self.sim:
            raise Blocked("simulation probes disabled (--no-sim)")
        if "simenv" not in self.cache:
            import icd_sim
            env = icd_sim.SimEnv(self.rtl)
            env.need_tools()
            self.cache["simenv"] = (env, None)
        return self.cache["simenv"][0]

    def memo(self, key, fn):
        """Cache an expensive derived fact (value or Missing)."""
        if key not in self.cache:
            try:
                self.cache[key] = (fn(), None)
            except Missing as e:
                self.cache[key] = (None, e)
        v, e = self.cache[key]
        if e is not None:
            raise e
        return v


def tri(spec=None, rtl=None, fw=None, **kw):
    """Build a Res from three zero-arg callables (None = this source has no opinion).

    A callable may return a plain value or a Val; Missing/other errors become Err (fail closed)."""
    vals = {}
    for k, f in (("spec", spec), ("rtl", rtl), ("fw", fw)):
        vals[k] = NA if f is None else grab(f)
    return Res(spec=vals["spec"], rtl=vals["rtl"], fw=vals["fw"], **kw)


def hx(v, d=2):
    return Hx(v, d)


def pos_text(items):
    """[(name, Bits)] -> 'NAME[7:0],OTHER[8]'"""
    return ",".join("%s%s" % (n, b) for n, b in items)


def fields_tuple(items):
    """Comparable, printable tuple of (name, Bits-or-text)."""
    return tuple(items)


class FieldList(object):
    """Comparable list of (field, Bits|str) with a compact rendering."""

    def __init__(self, items):
        self.items = tuple((n, b) for n, b in items)

    def __eq__(self, other):
        return isinstance(other, FieldList) and self.items == other.items

    def __ne__(self, other):
        return not self.__eq__(other)

    def __hash__(self):
        return hash(self.items)

    def __str__(self):
        return ",".join("%s%s" % (n, b if isinstance(b, Bits) else "=" + str(b)) for n, b in self.items)

    __repr__ = __str__
