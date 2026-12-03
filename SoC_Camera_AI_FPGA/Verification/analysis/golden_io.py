#!/usr/bin/env python3
"""golden_io.py - reader API for the EITS golden tensors (Verification plan V0-10).

The golden set (hw_handoff_v1/golden: 403 files, 76.1 MB) is external data. It is
located through $EITS_GOLDEN (default DEFAULT_GOLDEN) and is never copied into the
package. Shapes, dtypes, sizes and SHA-256 come from src/model/golden_manifest.json
(the package copy of the manifest, which must be byte-identical to the one inside
the golden directory). Python 3.9, standard library only.

    import golden_io as gio
    g = gio.Golden()                      # raises gio.GoldenBlocked if the data are absent
    t = g.node_output("helmet", "case00", "b4_pw")   # node by name or by index
    t.shape, t.dtype, t.get(c, y, x), t.values(), t.chw(), t.tile(c0, 12, y0, x0, th, tw)
    mm = gio.first_mismatch(ddr_bytes, t.data, t.shape, t.dtype)   # (c, y, x, got, exp)

Layout: a tensor file is the raw C-order CHW array; element size and byte order are
given by the manifest dtype ('|i1' '|u1' '<i2' '<i4'). A DDR tensor region (CR-P0-08)
has the same layout, so "flat bytes <-> CHW" is a reshape plus a dtype decode.

Command line (all subcommands read $EITS_GOLDEN unless --golden DIR is given):
    golden_io.py selftest [--require-golden]   synthetic checks, then real-data checks
    golden_io.py path MODEL CASE KIND [NODE]   SHA-verified absolute file path (stdout)
    golden_io.py info [MODEL]                  list nodes: index, name, shape, dtype
Exit status: 0 ok, 1 FAIL, 2 usage, 3 BLOCKED (golden directory not found). Without
--require-golden the selftest skips the real-data part (stated on the last line) when the
golden directory is absent.
"""
import argparse
import array
import collections
import hashlib
import json
import os
import shutil
import sys
import tempfile

sys.dont_write_bytecode = True

DEFAULT_GOLDEN = ("/Users/m1/Documents/EITS-train-public-20261101/"
                  "int8_20261107/hw_handoff_v1/golden")
MANIFEST_NAME = "golden_manifest.json"
EXPECTED_FILES = 403
MODELS = ("coarse", "helmet", "plate", "ocr")

HERE = os.path.dirname(os.path.abspath(__file__))
PKG_FPGA = os.path.normpath(os.path.join(HERE, "..", ".."))
PKG_MANIFEST = os.path.join(PKG_FPGA, "src", "model", MANIFEST_NAME)
PKG_PROGRAMS = os.path.join(PKG_FPGA, "src", "model", "layer_programs")

# manifest dtype -> (array typecode, bytes per element, min, max); all little endian
DTYPES = {
    "|i1": ("b", 1, -(1 << 7), (1 << 7) - 1),
    "|u1": ("B", 1, 0, (1 << 8) - 1),
    "<i2": ("h", 2, -(1 << 15), (1 << 15) - 1),
    "<u2": ("H", 2, 0, (1 << 16) - 1),
    "<i4": ("i", 4, -(1 << 31), (1 << 31) - 1),
    "<u4": ("I", 4, 0, (1 << 32) - 1),
}
KINDS = ("input", "node_output", "accumulator", "state_in", "state_out", "chain")
_BIG_ENDIAN = sys.byteorder == "big"


class GoldenError(Exception):
    """Golden data are present but violate the manifest or the contract (FAIL)."""


class GoldenBlocked(GoldenError):
    """Golden data are not available on this machine (BLOCKED)."""


# --------------------------------------------------------------------- locations
def golden_dir(path=None):
    """Golden directory: argument, else $EITS_GOLDEN, else DEFAULT_GOLDEN."""
    d = path or os.environ.get("EITS_GOLDEN") or DEFAULT_GOLDEN
    return os.path.abspath(os.path.expanduser(d))


def require_golden_dir(path=None):
    d = golden_dir(path)
    if not os.path.isdir(d):
        raise GoldenBlocked("golden directory not found: %s" % d)
    return d


def sha256_file(path, chunk=1 << 20):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            b = f.read(chunk)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def manifest_relpath(path):
    """Manifest paths start with 'golden/'; return the path below the golden dir."""
    parts = path.split("/")
    if parts and parts[0] == "golden":
        parts = parts[1:]
    if not parts or any(p in ("", ".", "..") for p in parts):
        raise GoldenError("unsafe manifest path %r" % (path,))
    return os.path.join(*parts)


# ---------------------------------------------------------------- dtype / layout
def dtype_info(dtype):
    try:
        return DTYPES[dtype]
    except KeyError:
        raise GoldenError("unsupported dtype %r" % (dtype,))


def itemsize(dtype):
    return dtype_info(dtype)[1]


def numel(shape):
    n = 1
    for d in shape:
        n *= d
    return n


def _check_shape(shape):
    if len(shape) != 3 or any((not isinstance(d, int)) or d <= 0 for d in shape):
        raise ValueError("shape must be (C, H, W) of positive ints, got %r" % (shape,))


def bytes_to_flat(data, dtype):
    """Decode raw little-endian bytes into a flat list of ints."""
    code, size, _, _ = dtype_info(dtype)
    if len(data) % size:
        raise ValueError("%d bytes is not a multiple of %d (%s)" % (len(data), size, dtype))
    a = array.array(code)
    if a.itemsize != size:
        raise GoldenError("host array type %r is %d bytes, need %d" % (code, a.itemsize, size))
    a.frombytes(bytes(data))
    if size > 1 and _BIG_ENDIAN:
        a.byteswap()
    return a.tolist()


def flat_to_bytes(values, dtype):
    """Encode a flat list of ints as raw little-endian bytes (range checked)."""
    code, size, lo, hi = dtype_info(dtype)
    try:
        a = array.array(code, values)
    except (OverflowError, TypeError):
        for v in values:
            if not isinstance(v, int) or v < lo or v > hi:
                raise ValueError("value %r outside %s range [%d, %d]" % (v, dtype, lo, hi))
        raise
    if size > 1 and _BIG_ENDIAN:
        a.byteswap()
    return a.tobytes()


def flat_to_chw(flat, shape):
    """Flat C-order list -> nested [C][H][W] lists."""
    _check_shape(shape)
    c, h, w = shape
    if len(flat) != c * h * w:
        raise ValueError("%d elements for shape %r" % (len(flat), tuple(shape)))
    return [[list(flat[(ci * h + y) * w:(ci * h + y) * w + w]) for y in range(h)]
            for ci in range(c)]


def chw_to_flat(chw, shape=None):
    """Nested [C][H][W] lists -> flat C-order list; the nesting is validated."""
    flat = []
    c = len(chw)
    h = len(chw[0]) if c else 0
    w = len(chw[0][0]) if h else 0
    for plane in chw:
        if len(plane) != h:
            raise ValueError("ragged CHW tensor (plane height)")
        for row in plane:
            if len(row) != w:
                raise ValueError("ragged CHW tensor (row width)")
            flat.extend(row)
    if shape is not None and tuple(shape) != (c, h, w):
        raise ValueError("tensor is %r, expected %r" % ((c, h, w), tuple(shape)))
    return flat


def bytes_to_chw(data, shape, dtype):
    """Flat tensor bytes (DDR / golden file image) -> nested [C][H][W] ints."""
    _check_shape(shape)
    if len(data) != numel(shape) * itemsize(dtype):
        raise ValueError("%d bytes for shape %r %s" % (len(data), tuple(shape), dtype))
    return flat_to_chw(bytes_to_flat(data, dtype), shape)


def chw_to_bytes(chw, dtype, shape=None):
    """Nested [C][H][W] ints -> flat tensor bytes."""
    return flat_to_bytes(chw_to_flat(chw, shape), dtype)


def chw_index(c, y, x, shape):
    """Element index of (c, y, x) in a C-order CHW tensor (bounds checked)."""
    _check_shape(shape)
    cc, h, w = shape
    if not (0 <= c < cc and 0 <= y < h and 0 <= x < w):
        raise IndexError("(c=%d y=%d x=%d) outside shape %r" % (c, y, x, tuple(shape)))
    return (c * h + y) * w + x


def index_to_chw(index, shape):
    """Inverse of chw_index."""
    _check_shape(shape)
    cc, h, w = shape
    if not 0 <= index < cc * h * w:
        raise IndexError("element %d outside shape %r" % (index, tuple(shape)))
    return index // (h * w), (index // w) % h, index % w


def byte_offset_to_chw(offset, shape, dtype):
    """Byte offset inside a tensor region -> (c, y, x) of the element containing it."""
    return index_to_chw(offset // itemsize(dtype), shape)


Mismatch = collections.namedtuple("Mismatch", "c y x got exp index")


def first_mismatch(got, exp, shape, dtype):
    """First differing element (CHW raster order) of two equally sized tensor images,
    as Mismatch(c, y, x, got, exp, index); None when they are identical."""
    _check_shape(shape)
    size = itemsize(dtype)
    n = numel(shape) * size
    got, exp = bytes(got), bytes(exp)
    if len(got) != n or len(exp) != n:
        raise ValueError("compare %d vs %d bytes, tensor needs %d" % (len(got), len(exp), n))
    if got == exp:
        return None
    step = 4096
    pos = 0
    while pos < n and got[pos:pos + step] == exp[pos:pos + step]:
        pos += step
    while got[pos] == exp[pos]:
        pos += 1
    idx = pos // size
    lo, hi = idx * size, (idx + 1) * size
    c, y, x = index_to_chw(idx, shape)
    return Mismatch(c, y, x, bytes_to_flat(got[lo:hi], dtype)[0],
                    bytes_to_flat(exp[lo:hi], dtype)[0], idx)


def count_mismatches(got, exp, dtype):
    """Number of differing elements of two equally sized tensor images."""
    a, b = bytes_to_flat(got, dtype), bytes_to_flat(exp, dtype)
    if len(a) != len(b):
        raise ValueError("compare %d vs %d elements" % (len(a), len(b)))
    return sum(1 for p, q in zip(a, b) if p != q)


def format_mismatch(label, mm):
    """Report line required by the DV discipline: (node, c, y, x, got, exp)."""
    return "node=%s c=%d y=%d x=%d got=%d exp=%d" % (label, mm.c, mm.y, mm.x, mm.got, mm.exp)


# --------------------------------------------------------------- manifest entries
class Entry(object):
    """One 'files' record of golden_manifest.json."""
    __slots__ = ("kind", "model", "case", "node", "index", "dtype", "shape", "nbytes",
                 "sha256", "path")

    def __init__(self, raw):
        self.kind = raw["kind"]
        self.model = raw["model"]
        self.case = raw["case"]
        self.node = raw["node"]
        self.index = raw["index"]
        self.dtype = raw["dtype"]
        self.shape = tuple(raw["shape_chw"]) if raw["shape_chw"] is not None else None
        self.nbytes = raw["bytes"]
        self.sha256 = raw["sha256"]
        self.path = raw["path"]

    @property
    def itemsize(self):
        return itemsize(self.dtype) if self.dtype else None

    @property
    def numel(self):
        return numel(self.shape) if self.shape else None

    def key(self):
        return (self.kind, self.model, self.case, self.node)

    def __repr__(self):
        return "Entry(%s %s/%s/%s %s %s)" % (self.kind, self.model, self.case, self.node,
                                             self.shape, self.dtype)


class Tensor(object):
    """A verified golden tensor: raw bytes plus manifest shape/dtype."""

    def __init__(self, entry, data):
        if entry.shape is None or entry.dtype is None:
            raise GoldenError("%s is not a tensor file" % entry.path)
        self.entry = entry
        self.data = data
        self.shape = entry.shape
        self.dtype = entry.dtype
        self._vals = None

    def values(self):
        """Flat list of ints in C (CHW raster) order; cached."""
        if self._vals is None:
            self._vals = bytes_to_flat(self.data, self.dtype)
        return self._vals

    def chw(self):
        return flat_to_chw(self.values(), self.shape)

    def get(self, c, y, x):
        return self.values()[chw_index(c, y, x, self.shape)]

    def lanes(self, y, x, c0=0, n=12):
        """Channels c0..c0+n-1 of one pixel; channels beyond C read as 0 (the lane
        padding the engine uses for the last, partial output group)."""
        cc = self.shape[0]
        return [self.get(c, y, x) if c < cc else 0 for c in range(c0, c0 + n)]

    def tile(self, c0, n, y0, x0, th, tw):
        """Per pixel (raster order inside the tile) the n lanes starting at channel c0."""
        return [self.lanes(y0 + py, x0 + px, c0, n) for py in range(th) for px in range(tw)]

    def first_mismatch(self, other):
        return first_mismatch(other, self.data, self.shape, self.dtype)


class Golden(object):
    """Manifest-driven access to the golden directory; every file read is checked
    against the manifest size and SHA-256 before it is returned."""

    def __init__(self, root=None, manifest=None, verify_manifest=True):
        self.root = require_golden_dir(root)
        self.pkg_manifest = manifest or PKG_MANIFEST
        if not os.path.isfile(self.pkg_manifest):
            raise GoldenError("package manifest not found: %s" % self.pkg_manifest)
        self.manifest_sha256 = sha256_file(self.pkg_manifest)
        if verify_manifest:
            dir_manifest = os.path.join(self.root, MANIFEST_NAME)
            if not os.path.isfile(dir_manifest):
                raise GoldenError("golden directory has no %s: %s" % (MANIFEST_NAME, self.root))
            got = sha256_file(dir_manifest)
            if got != self.manifest_sha256:
                raise GoldenError("manifest SHA-256 mismatch: golden dir %s, package %s"
                                  % (got, self.manifest_sha256))
        with open(self.pkg_manifest, "r") as f:
            self.manifest = json.load(f)
        self.entries_all = [Entry(e) for e in self.manifest["files"]]
        self._by_key = {}
        self._by_path = {}
        for e in self.entries_all:
            if e.key() in self._by_key or e.path in self._by_path:
                raise GoldenError("duplicate manifest entry %r" % (e.key(),))
            self._by_key[e.key()] = e
            self._by_path[e.path] = e
        self._verified = set()

    # ---- lookup
    def entries(self, model=None, case=None, kind=None):
        return [e for e in self.entries_all
                if (model is None or e.model == model)
                and (case is None or e.case == case)
                and (kind is None or e.kind == kind)]

    def models(self):
        return [m for m in MODELS if self.entries(model=m)]

    def cases(self, model):
        out = []
        for e in self.entries(model=model, kind="node_output"):
            if e.case not in out:
                out.append(e.case)
        return sorted(out)

    def nodes(self, model):
        """Node names of a model in execution (index) order."""
        ents = [e for e in self.entries(model=model, case="case00", kind="node_output")]
        ents.sort(key=lambda e: e.index)
        return [e.node for e in ents]

    def node_name(self, model, node):
        """Accept a node name or an index; return the name."""
        names = self.nodes(model)
        if isinstance(node, int):
            if not 0 <= node < len(names):
                raise KeyError("%s has %d nodes, no index %d" % (model, len(names), node))
            return names[node]
        if node not in names:
            raise KeyError("%s has no node %r" % (model, node))
        return node

    def node_index(self, model, node):
        return self.nodes(model).index(self.node_name(model, node))

    def heads(self, model):
        """Head nodes of a model from the manifest: name -> (dtype, shape)."""
        return {k: (v["dtype"], tuple(v["shape_chw"]))
                for k, v in self.manifest["models"][model]["heads"].items()}

    def entry(self, model, case, kind, node=None):
        if node is not None and kind in ("node_output", "accumulator"):
            node = self.node_name(model, node)
        try:
            return self._by_key[(kind, model, case, node)]
        except KeyError:
            raise KeyError("no golden entry kind=%s model=%s case=%s node=%s"
                           % (kind, model, case, node))

    # ---- file access
    def abspath(self, entry):
        return os.path.join(self.root, manifest_relpath(entry.path))

    def read_bytes(self, entry, verify=True):
        path = self.abspath(entry)
        if not os.path.isfile(path):
            raise GoldenError("golden file missing: %s" % path)
        with open(path, "rb") as f:
            data = f.read()
        if len(data) != entry.nbytes:
            raise GoldenError("%s: size %d, manifest says %d" % (path, len(data), entry.nbytes))
        if verify:
            got = hashlib.sha256(data).hexdigest()
            if got != entry.sha256:
                raise GoldenError("%s: SHA-256 %s, manifest says %s" % (path, got, entry.sha256))
            self._verified.add(entry.path)
        return data

    def read(self, entry, verify=True):
        return Tensor(entry, self.read_bytes(entry, verify))

    def verified_path(self, entry):
        """Absolute path of the file after size and SHA-256 were checked (for TBs that
        read the golden file themselves, e.g. through a plusarg)."""
        if entry.path not in self._verified:
            self.read_bytes(entry, True)
        return self.abspath(entry)

    # ---- typed accessors
    def node_output(self, model, case, node):
        return self.read(self.entry(model, case, "node_output", node))

    def accumulator(self, model, case, node):
        """S32 accumulator (bias included, before requant) of a conv node."""
        return self.read(self.entry(model, case, "accumulator", node))

    def input(self, model, case):
        return self.read(self.entry(model, case, "input"))

    def state_in(self, model, case):
        return self.read(self.entry(model, case, "state_in"))

    def state_out(self, model, case):
        return self.read(self.entry(model, case, "state_out"))

    def chain(self, model="coarse"):
        """Parsed warm-chain description (chain.json), SHA-checked."""
        data = self.read_bytes(self.entry(model, "warm_chain", "chain"))
        return json.loads(data.decode("utf-8"))

    def warm_frames(self, model="coarse"):
        """Two-frame LIF chain: list of dict(frame, case, input, state_in, state_out,
        state_valid) holding manifest Entries (None where the chain has none).
        Frame 0 is case00; frame 1 reuses the input of case01 with frame 0's state."""
        out = []
        for fr in self.chain(model)["frames"]:
            def ent(p):
                if p is None:
                    return None
                if p not in self._by_path:
                    raise GoldenError("chain.json names %s, not in the manifest" % p)
                return self._by_path[p]
            case = "case00" if fr["frame"] == 0 else "warm_frame%d" % fr["frame"]
            out.append(dict(frame=fr["frame"], case=case, input=ent(fr["input"]),
                            state_in=ent(fr["state_in"]), state_out=ent(fr["state_out"]),
                            state_valid=bool(fr["state_valid"])))
        return out


# ------------------------------------------------------------------------ selftest
class _Check(object):
    def __init__(self):
        self.checks = 0
        self.errors = 0

    def ok(self, cond, what):
        self.checks += 1
        if not cond:
            self.errors += 1
            print("  FAIL: %s" % what)
        return cond

    def raises(self, exc, fn, what, frag=None):
        """fn() must raise exc; with frag, the message must also contain it (so a check
        cannot pass because of an unrelated failure)."""
        self.checks += 1
        try:
            fn()
        except exc as e:
            if frag is None or frag in str(e):
                return True
            self.errors += 1
            print("  FAIL: %s (message %r lacks %r)" % (what, str(e), frag))
            return False
        except Exception as e:                     # wrong exception type is a failure
            self.errors += 1
            print("  FAIL: %s (raised %s: %s)" % (what, type(e).__name__, e))
            return False
        self.errors += 1
        print("  FAIL: %s (no exception)" % what)
        return False


def _lcg(seed, n, lo, hi):
    """Deterministic pseudo-random ints in [lo, hi] (no dependency on random.py)."""
    out, s = [], seed & 0xFFFFFFFF
    span = hi - lo + 1
    for _ in range(n):
        s = (s * 1664525 + 1013904223) & 0xFFFFFFFF
        out.append(lo + ((s >> 8) % span))
    return out


def _selftest_synthetic(t):
    # --- dtype codecs: known vectors, limits, round trip
    t.ok(bytes_to_flat(bytes([0x80, 0x7F, 0xFF, 0x00]), "|i1") == [-128, 127, -1, 0], "i1 decode")
    t.ok(bytes_to_flat(bytes([0x80, 0x7F, 0xFF, 0x00]), "|u1") == [128, 127, 255, 0], "u1 decode")
    t.ok(bytes_to_flat(b"\x00\x80\xff\x7f", "<i2") == [-32768, 32767], "i2 decode")
    t.ok(bytes_to_flat(b"\xfe\xff\xff\xff\x00\x00\x00\x80", "<i4") == [-2, -2147483648],
         "i4 decode")
    t.ok(flat_to_bytes([1, -2], "<i4") == b"\x01\x00\x00\x00\xfe\xff\xff\xff", "i4 encode")
    for dt, (_, size, lo, hi) in sorted(DTYPES.items()):
        vals = [lo, hi, 0, 1 if hi > 0 else 0] + _lcg(7 + size, 60, lo, hi)
        raw = flat_to_bytes(vals, dt)
        t.ok(len(raw) == size * len(vals), "%s encode length" % dt)
        t.ok(bytes_to_flat(raw, dt) == vals, "%s flat round trip" % dt)
        t.raises(ValueError, lambda: flat_to_bytes([hi + 1], dt), "%s overflow rejected" % dt)
        t.raises(ValueError, lambda: flat_to_bytes([lo - 1], dt), "%s underflow rejected" % dt)
        if size > 1:
            t.raises(ValueError, lambda: bytes_to_flat(raw + b"\x00", dt),
                     "%s ragged length rejected" % dt)
    t.raises(GoldenError, lambda: dtype_info("<f4"), "unknown dtype rejected", "unsupported dtype")

    # --- CHW layout
    shape = (3, 2, 4)
    flat = list(range(24))
    chw = flat_to_chw(flat, shape)
    t.ok(len(chw) == 3 and len(chw[0]) == 2 and len(chw[0][0]) == 4, "chw nesting")
    t.ok(chw[1][0][2] == 10 and chw[2][1][3] == 23, "chw element values")
    t.ok(chw_to_flat(chw, shape) == flat, "chw flat round trip")
    t.ok(all(chw_index(c, y, x, shape) == chw[c][y][x]
             for c in range(3) for y in range(2) for x in range(4)), "chw_index")
    t.ok(all(index_to_chw(chw_index(c, y, x, shape), shape) == (c, y, x)
             for c in range(3) for y in range(2) for x in range(4)), "index_to_chw inverse")
    t.ok(byte_offset_to_chw(4 * 13 + 3, shape, "<i4") == index_to_chw(13, shape),
         "byte_offset_to_chw")
    t.raises(IndexError, lambda: chw_index(0, 2, 0, shape), "chw_index bounds (y)")
    t.raises(IndexError, lambda: chw_index(3, 0, 0, shape), "chw_index bounds (c)")
    t.raises(ValueError, lambda: flat_to_chw(flat[:-1], shape), "flat_to_chw length")
    t.raises(ValueError, lambda: chw_to_flat([[[1, 2], [3]]]), "ragged chw rejected")
    t.raises(ValueError, lambda: chw_to_flat(chw, (3, 2, 5)), "chw shape check")
    for dt in ("|i1", "<i2", "<i4"):
        lo, hi = DTYPES[dt][2], DTYPES[dt][3]
        vals = _lcg(11, 24, lo, hi)
        raw = flat_to_bytes(vals, dt)
        t.ok(chw_to_bytes(bytes_to_chw(raw, shape, dt), dt, shape) == raw,
             "%s bytes <-> chw round trip" % dt)

    # --- first_mismatch / count_mismatches
    a = flat_to_bytes(_lcg(3, 24, -2000000, 2000000), "<i4")
    t.ok(first_mismatch(a, a, shape, "<i4") is None, "identical images")
    b = bytearray(a)
    b[4 * 17 + 2] ^= 0x40                    # high byte of element 17 -> (c=2, y=0, x=1)
    mm = first_mismatch(a, bytes(b), shape, "<i4")
    t.ok(mm is not None and (mm.c, mm.y, mm.x, mm.index) == (2, 0, 1, 17), "mismatch position")
    t.ok(mm is not None and mm.got == bytes_to_flat(a, "<i4")[17]
         and mm.exp == bytes_to_flat(bytes(b), "<i4")[17], "mismatch values")
    t.ok(count_mismatches(a, bytes(b), "<i4") == 1, "one mismatching element")
    b[0] ^= 1
    t.ok(first_mismatch(a, bytes(b), shape, "<i4").index == 0, "first mismatch wins")
    t.ok(count_mismatches(a, bytes(b), "<i4") == 2, "two mismatching elements")
    big_shape = (4, 70, 70)                   # crosses the 4096-byte scan step
    base = bytes(_lcg(5, numel(big_shape), 0, 255))
    alt = bytearray(base)
    alt[9000] = (alt[9000] + 1) & 0xFF
    mm = first_mismatch(base, bytes(alt), big_shape, "|u1")
    t.ok(mm is not None and mm.index == 9000
         and (mm.c, mm.y, mm.x) == index_to_chw(9000, big_shape), "mismatch beyond first chunk")
    t.raises(ValueError, lambda: first_mismatch(a, a[:-4], shape, "<i4"), "length mismatch rejected")
    t.ok(format_mismatch("stem", mm).startswith("node=stem c=1 y=") and "got=" in
         format_mismatch("stem", mm), "mismatch report format")

    # --- synthetic golden directory mirroring the real schema
    tmp = tempfile.mkdtemp(prefix="golden_io_selftest_")
    try:
        _selftest_synthetic_dir(t, tmp)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def build_synthetic_golden(root):
    """Self-test fixture: a miniature golden tree with the schema of the real one (model
    'coarse', nodes a and b where b is the head, cases case00/case01/warm_frame1, accumulators,
    inputs, LIF state and the warm chain). Written below root; returns the manifest path."""
    files = []
    seed = [1]

    def rnd(lo, hi, cnt):
        seed[0] += 1
        return _lcg(seed[0], cnt, lo, hi)

    def add(rel, kind, case, node, index, dtype, shape, raw):
        p = os.path.join(root, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "wb") as f:
            f.write(raw)
        files.append(dict(bytes=len(raw), case=case, dtype=dtype, index=index, kind=kind,
                          model="coarse", node=node, path="golden/" + rel,
                          sha256=hashlib.sha256(raw).hexdigest(),
                          shape_chw=list(shape) if shape else None))
        return raw

    sh, n = (2, 3, 4), 24
    state = {}
    heads = {}
    for case, d in (("case00", "coarse/case00"), ("case01", "coarse/case01"),
                    ("warm_frame1", "coarse/warm_chain/frame1")):
        for idx, node in enumerate(("a", "b")):
            raw = add("%s/%03d_%s.s8" % (d, idx, node), "node_output", case, node, idx, "|i1",
                      sh, flat_to_bytes(rnd(-128, 127, n), "|i1"))
            if node == "b":
                heads[case] = hashlib.sha256(raw).hexdigest()
            if case != "warm_frame1":
                add("%s/acc/%03d_%s.s32" % (d, idx, node), "accumulator", case, node, idx,
                    "<i4", sh, flat_to_bytes(rnd(-90000, 90000, n), "<i4"))
        if case != "warm_frame1":
            add("%s/input.s8" % d, "input", case, None, -1, "|i1", (1, 3, 4),
                flat_to_bytes(rnd(-128, 127, 12), "|i1"))
        if case == "warm_frame1":
            add("%s/state_in.s16" % d, "state_in", case, None, -1, "<i2", sh, state["case00"])
        state[case] = add("%s/state_out.s16" % d, "state_out", case, None, -1, "<i2", sh,
                          flat_to_bytes(rnd(-32768, 32767, n), "<i2"))
    chain = dict(frames=[
        dict(frame=0, input="golden/coarse/case00/input.s8", state_in=None,
             state_out="golden/coarse/case00/state_out.s16", state_valid=False),
        dict(frame=1, input="golden/coarse/case01/input.s8",
             state_in="golden/coarse/warm_chain/frame1/state_in.s16",
             state_out="golden/coarse/warm_chain/frame1/state_out.s16", state_valid=True)],
        spike_count=dict(cold_case01=1, warm_frame1=2))
    add("coarse/warm_chain/chain.json", "chain", "warm_chain", None, -1, None, None,
        json.dumps(chain, sort_keys=True).encode("utf-8"))
    manifest = dict(files=files, models={"coarse": dict(
        input=dict(dtype="|i1", shape_chw=[1, 3, 4]),
        heads={"b": dict(dtype="|i1", node="b", shape_chw=list(sh),
                         bundle_golden_sha256={c: heads[c] for c in ("case00", "case01")})})},
        schema="SYNTHETIC")
    man = os.path.join(root, MANIFEST_NAME)
    with open(man, "w") as f:
        json.dump(manifest, f, sort_keys=True)
    return man


def _selftest_synthetic_dir(t, tmp):
    root = os.path.join(tmp, "golden")
    man = build_synthetic_golden(root)
    sh = (2, 3, 4)
    g = Golden(root, manifest=man)
    t.ok(len(g.entries_all) == 17, "synthetic manifest has 17 entries")
    t.ok(g.nodes("coarse") == ["a", "b"], "synthetic nodes in index order")
    t.ok(g.node_name("coarse", 1) == "b" and g.node_index("coarse", "b") == 1, "node by index/name")
    t.ok(g.cases("coarse") == ["case00", "case01", "warm_frame1"], "synthetic cases")
    t.ok(g.heads("coarse")["b"] == ("|i1", sh), "synthetic heads")
    out0 = g.read_bytes(g.entry("coarse", "case00", "node_output", "a"))
    t_a = g.node_output("coarse", "case00", "a")
    t.ok(t_a.data == out0 and t_a.shape == sh and t_a.dtype == "|i1", "node_output by name")
    t.ok(g.node_output("coarse", "case00", 0).data == out0, "node_output by index")
    vals = bytes_to_flat(out0, "|i1")
    t.ok(t_a.get(1, 2, 3) == vals[chw_index(1, 2, 3, sh)], "Tensor.get")
    t.ok(t_a.chw()[1][2][3] == vals[chw_index(1, 2, 3, sh)], "Tensor.chw")
    t.ok(t_a.lanes(1, 2, 0, 4) == [vals[chw_index(0, 1, 2, sh)], vals[chw_index(1, 1, 2, sh)], 0, 0],
         "Tensor.lanes zero-pads beyond C")
    tl = t_a.tile(0, 4, 1, 2, 2, 2)
    t.ok(len(tl) == 4 and [tl[i] for i in range(4)] == [
        t_a.lanes(1, 2, 0, 4), t_a.lanes(1, 3, 0, 4), t_a.lanes(2, 2, 0, 4), t_a.lanes(2, 3, 0, 4)],
         "Tensor.tile raster order")
    t.ok(g.accumulator("coarse", "case00", "a").dtype == "<i4", "accumulator accessor")
    t.ok(g.input("coarse", "case00").shape == (1, 3, 4), "input accessor")
    t.ok(g.state_out("coarse", "case00").dtype == "<i2", "state_out accessor")
    t.ok(g.state_in("coarse", "warm_frame1").data == g.state_out("coarse", "case00").data,
         "warm frame state_in accessor")
    fr = g.warm_frames()
    t.ok([f["case"] for f in fr] == ["case00", "warm_frame1"] and fr[0]["state_in"] is None
         and fr[1]["input"].case == "case01" and fr[1]["state_valid"], "warm_frames mapping")
    t.ok(g.chain()["spike_count"]["warm_frame1"] == 2, "chain.json reader")
    t.raises(KeyError, lambda: g.entry("coarse", "case00", "state_in"), "missing entry reported")
    t.raises(KeyError, lambda: g.node_name("coarse", "zz"), "unknown node reported")
    t.raises(KeyError, lambda: g.node_name("coarse", 5), "node index out of range reported")
    t.ok(os.path.isfile(g.verified_path(g.entry("coarse", "case00", "node_output", "b"))),
         "verified_path")
    t.ok(t_a.first_mismatch(out0) is None, "Tensor.first_mismatch identical")

    # tamper detection: one flipped byte, a truncated file, a missing file
    p = os.path.join(root, "coarse/case00/000_a.s8")
    with open(p, "r+b") as f:
        f.seek(5)
        f.write(bytes([out0[5] ^ 0x01]))
    t.raises(GoldenError, lambda: g.node_output("coarse", "case00", "a"), "flipped byte detected",
             "SHA-256")
    with open(p, "wb") as f:
        f.write(out0[:-1])
    t.raises(GoldenError, lambda: g.node_output("coarse", "case00", "a"), "truncated file detected",
             "size")
    os.remove(p)
    t.raises(GoldenError, lambda: g.node_output("coarse", "case00", "a"), "missing file detected",
             "missing")

    # manifest mismatch between the golden dir and the package copy
    with open(man, "r") as f:
        mf = json.load(f)
    other = os.path.join(tmp, "other_manifest.json")
    with open(other, "w") as f:
        json.dump(dict(mf, scope="DIFFERENT"), f, sort_keys=True)
    t.raises(GoldenError, lambda: Golden(root, manifest=other), "manifest SHA mismatch detected",
             "manifest SHA-256 mismatch")
    t.ok(Golden(root, manifest=other, verify_manifest=False).manifest["scope"] == "DIFFERENT",
         "verify_manifest=False skips the directory copy")
    t.raises(GoldenBlocked, lambda: Golden(os.path.join(tmp, "absent"), manifest=man),
             "absent directory is BLOCKED")
    # unsafe manifest path is rejected before any read
    badp = os.path.join(tmp, "unsafe_manifest.json")
    with open(badp, "w") as f:
        json.dump(dict(mf, files=[dict(mf["files"][0], path="golden/../escape.bin")]), f)
    gb = Golden(root, manifest=badp, verify_manifest=False)
    t.raises(GoldenError, lambda: gb.read_bytes(gb.entries_all[0]), "path traversal rejected",
             "unsafe")
    t.raises(GoldenError, lambda: Golden(root, manifest=badp),
             "package manifest that differs from the directory copy rejected")


def _selftest_real(t, g):
    # manifest versus the layer programs: every node, shape, dtype and index
    total = 0
    for m in MODELS:
        with open(os.path.join(PKG_PROGRAMS, "layer_program_%s.json" % m), "r") as f:
            prog = json.load(f)
        names = g.nodes(m)
        t.ok(names == [n["name"] for n in prog["nodes"]], "%s: node order matches layer program" % m)
        for n in prog["nodes"]:
            e = g.entry(m, "case00", "node_output", n["name"])
            t.ok(e.shape == tuple(n["out_shape_chw"]) and e.dtype == n["output_dtype"]
                 and e.index == n["index"], "%s/%s: shape/dtype/index vs layer program" % (m, n["name"]))
            total += 1
        inp = g.entry(m, "case00", "input")
        t.ok(inp.shape == tuple(g.manifest["models"][m]["input"]["shape_chw"])
             and inp.dtype == g.manifest["models"][m]["input"]["dtype"], "%s: input shape" % m)
    t.ok(total == 84, "84 nodes in the four models (got %d)" % total)

    # one tensor of every dtype: verified read, decode, re-encode, indexing
    probes = [("coarse", "case00", "node_output", "stem"),          # |i1
              ("coarse", "case00", "node_output", "p4_lif"),        # |u1
              ("coarse", "case00", "state_out", None),              # <i2
              ("helmet", "case00", "node_output", "logits"),        # <i4 head
              ("ocr", "case01", "accumulator", "stem"),             # <i4 accumulator
              ("coarse", "case00", "input", None)]                  # |i1 input
    for model, case, kind, node in probes:
        e = g.entry(model, case, kind, node)
        tn = g.read(e)
        what = "%s/%s/%s/%s" % (model, case, kind, node)
        t.ok(len(tn.data) == e.nbytes == e.numel * e.itemsize, what + ": size")
        t.ok(chw_to_bytes(tn.chw(), tn.dtype, tn.shape) == tn.data, what + ": CHW round trip")
        c, h, w = tn.shape
        t.ok(tn.get(c - 1, h - 1, w - 1) == tn.values()[-1] and tn.get(0, 0, 0) == tn.values()[0],
             what + ": corner elements")
        t.ok(first_mismatch(tn.data, tn.data, tn.shape, tn.dtype) is None, what + ": self compare")
    spikes = g.node_output("coarse", "case00", "p4_lif").values()
    t.ok(set(spikes) <= {0, 1}, "p4_lif output is binary")
    # a one-bit change must be located at the right (c, y, x)
    tn = g.node_output("helmet", "case00", "b4_pw")
    bad = bytearray(tn.data)
    c0, y0, x0 = tn.shape[0] - 1, tn.shape[1] // 2, tn.shape[2] - 1
    bad[chw_index(c0, y0, x0, tn.shape)] ^= 0x10
    mm = tn.first_mismatch(bytes(bad))
    t.ok(mm is not None and (mm.c, mm.y, mm.x) == (c0, y0, x0), "mismatch located in real tensor")

    # warm chain: state hand-over and the spike counts recorded in chain.json
    chain = g.chain()
    frames = g.warm_frames()
    t.ok(len(frames) == 2 and frames[0]["case"] == "case00" and frames[1]["case"] == "warm_frame1",
         "two warm frames")
    t.ok(frames[1]["state_in"].sha256 == frames[0]["state_out"].sha256,
         "frame 1 state_in is frame 0 state_out")
    t.ok(frames[1]["input"].path == g.entry("coarse", "case01", "input").path,
         "frame 1 input is the case01 input")
    t.ok(sum(g.node_output("coarse", "case01", "p4_lif").values()) == chain["spike_count"]["cold_case01"],
         "cold case01 spike count")
    t.ok(sum(g.node_output("coarse", "warm_frame1", "p4_lif").values()) == chain["spike_count"]["warm_frame1"],
         "warm frame 1 spike count")
    for model, heads in g.manifest["models"].items():
        for hname, h in heads["heads"].items():
            for case, sha in h["bundle_golden_sha256"].items():
                t.ok(g.entry(model, case, "node_output", h["node"]).sha256 == sha,
                     "%s/%s/%s head SHA ties to the bundle" % (model, case, hname))


def selftest(root=None, require_golden=False):
    t = _Check()
    print("golden_io selftest: synthetic checks")
    _selftest_synthetic(t)
    synth = t.checks
    real = "SKIPPED"
    try:
        g = Golden(root)
    except GoldenBlocked as e:
        print("BLOCKED: %s (real-data checks not run)" % e)
        if require_golden:
            print("GOLDEN_IO selftest: BLOCKED checks=%d errors=%d" % (t.checks, t.errors))
            return 3
    else:
        print("golden_io selftest: real-data checks on %s" % g.root)
        before = t.checks
        try:
            _selftest_real(t, g)
        except GoldenError as e:
            t.ok(False, "real-data read raised: %s" % e)
        real = "%d checks" % (t.checks - before)
    status = "PASS" if t.errors == 0 else "FAIL"
    print("GOLDEN_IO selftest: %s checks=%d errors=%d (synthetic %d, real golden: %s)"
          % (status, t.checks, t.errors, synth, real))
    return 0 if t.errors == 0 else 1


# ------------------------------------------------------------------------- CLI
def _parser():
    ap = argparse.ArgumentParser(
        prog="golden_io.py",
        description="EITS golden tensor reader (V0-10). Exit: 0 ok, 1 FAIL, 2 usage, "
                    "3 BLOCKED (golden directory not found).")
    ap.add_argument("--golden", default=None, help="golden directory (default $EITS_GOLDEN)")
    sub = ap.add_subparsers(dest="cmd")
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--golden", default=argparse.SUPPRESS, help=argparse.SUPPRESS)
    s = sub.add_parser("selftest", parents=[common],
                       help="synthetic checks, then checks on the real golden data")
    s.add_argument("--require-golden", action="store_true",
                   help="BLOCKED (rc 3) instead of skipping the real-data part")
    p = sub.add_parser("path", parents=[common],
                       help="print the SHA-256 verified absolute path of one golden file")
    p.add_argument("model")
    p.add_argument("case")
    p.add_argument("kind", choices=KINDS)
    p.add_argument("node", nargs="?", help="node name or index (node_output/accumulator)")
    i = sub.add_parser("info", parents=[common], help="list the nodes of a model")
    i.add_argument("model", nargs="?")
    return ap


def _cli(argv):
    ap = _parser()
    a = ap.parse_args(argv)
    if a.cmd is None:
        ap.print_help()
        return 2
    if a.cmd == "selftest":
        return selftest(a.golden, a.require_golden)
    try:
        g = Golden(a.golden)
        if a.cmd == "path":
            node = int(a.node) if a.node is not None and a.node.isdigit() else a.node
            print(g.verified_path(g.entry(a.model, a.case, a.kind, node)))
            return 0
        for m in ([a.model] if a.model else g.models()):
            print("%s: cases %s" % (m, ",".join(g.cases(m))))
            for idx, n in enumerate(g.nodes(m)):
                e = g.entry(m, "case00", "node_output", n)
                print("  %2d %-18s %-14s %s" % (idx, n, "x".join(str(d) for d in e.shape), e.dtype))
        return 0
    except GoldenBlocked as e:
        print("BLOCKED: %s" % e)
        return 3
    except GoldenError as e:
        print("FAIL: %s" % e)
        return 1
    except KeyError as e:
        print("FAIL: %s" % (e.args[0] if e.args else e))
        return 1


if __name__ == "__main__":
    sys.exit(_cli(sys.argv[1:]))
