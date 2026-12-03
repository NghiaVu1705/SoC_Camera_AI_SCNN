#!/usr/bin/env python3
"""p10rtl_tool.py - helper of Verification/p10rtl/run_rtl_p10_tbs.sh (Python 3.9, stdlib only).

Nothing in this tool writes into the source tree: every product (vvp images, logs,
result records, lint reports) goes below the <out> directory given by the driver.

Sub-commands (the driver calls them; see run_rtl_p10_tbs.sh for the user interface):
  list      --src S                    inventory of rtl.f / tb.f / TB files
  run-tbs   --src S --out O [names]    compile + run the RTL-lane TBs, write O/results/<tb>.json
  run-engine --src S --out O           call S/rtl_p10/tools/run_engine_smoke.sh (explicit SKIP when absent)
  rtlf      --src S --out O            elaborate the whole rtl.f list (compile-only check of the list itself)
  lint      --src S --out O            Verilator -Wall --lint-only per module, per-type warning table
  summary   --out O                    merge O/results/*.json into O/summary.txt (+ exit status)
  compare   --old FILE --new FILE      diff TB check counts of two summaries
  selftest  --out O                    prove that the classifier reports FAIL/TIMEOUT/... correctly
  needs-vectors --src S names          yes/no: does a selected TB read a generated-vector plusarg?
  vecdir / gen-record / clean          driver helpers (merged +VECDIR view / record a generator outcome / remove
                                       runner-owned products below <out>)

Verdict contract of a TB (Verification Plan V0-05): its output ends with a line
  <TAG>: PASS checks=N errors=0      or      <TAG>: FAIL ...
A TB is reported PASS only if the simulator exits 0, every verdict line is PASS with
N > 0 and errors=0, and no failure line (FAIL..., ERROR:, FATAL:, TB_CHECK_FAIL, $readmem
problems) appears in its log.  The simulator exit status alone is never trusted.
"""
import argparse
import collections
import concurrent.futures as cf
import glob
import hashlib
import io
import json
import os
import re
import shlex
import shutil
import signal
import subprocess
import sys
import time

sys.dont_write_bytecode = True

GOWIN_DEFAULT = "/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE"
GOLDEN_DEFAULT = "/Users/m1/Documents/EITS-train-public-20261101/int8_20261107/hw_handoff_v1/golden"
# Modules that must come from the vendor simulation model (prim_sim.v).  A project file that
# defines them (e.g. the retired src/rtl_p10/sim/DPB.v, which ignores byte enables) is never compiled.
VENDOR_SHADOW = ("DPB", "SP", "GSR")
PRIM_INST_TYPES = ("SP", "DPB", "SDPB", "pROM", "ROM", "rPLL", "PLLA")
FAIL_STATUSES = ("FAIL", "COMPILE_FAIL", "TIMEOUT", "NO_VERDICT", "BLOCKED", "GEN_FAIL")
OK_STATUSES = ("PASS", "COMPILE_OK")

# ----------------------------------------------------------------------------- generic helpers
def rp(p):
    return os.path.realpath(p)


def read_text(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for blk in iter(lambda: f.read(1 << 20), b""):
            h.update(blk)
    return h.hexdigest()


def tool_version(cmd):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=20)
        txt = (p.stdout + p.stderr).strip().splitlines()
        return txt[0].strip() if txt else "?"
    except (OSError, subprocess.SubprocessError):
        return "MISSING"


def run_cmd(cmd, log, cwd=None, timeout=None, env=None):
    """Run cmd with stdout+stderr in `log`; kill the whole process group on timeout (rc 124)."""
    t0 = time.time()
    timed_out = False
    with open(log, "w", encoding="utf-8", errors="replace") as f:
        try:
            p = subprocess.Popen(cmd, stdout=f, stderr=subprocess.STDOUT, cwd=cwd, env=env,
                                 start_new_session=True)
        except OSError as e:
            f.write("p10rtl_tool: cannot execute %s: %s\n" % (cmd[0], e))
            return 127, time.time() - t0, False
        try:
            rc = p.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            timed_out = True
            try:
                os.killpg(p.pid, signal.SIGKILL)
            except OSError:
                pass
            p.wait()
            rc = 124
            f.write("\np10rtl_tool: TIMEOUT after %ss, process group killed\n" % timeout)
    return rc, time.time() - t0, timed_out


def write_json(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(obj, f, indent=1, sort_keys=True)
        f.write("\n")


# ----------------------------------------------------------------------------- HDL scanning
_STRIP_RE = re.compile(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\\n])*"', re.S)
_MOD_RE = re.compile(r'(?<![\w$`])module\s+(?:automatic\s+|static\s+)?([A-Za-z_]\w*)')
_END_RE = re.compile(r'(?<![\w$])endmodule\b')
_ID_RE = re.compile(r'[A-Za-z_]\w*')
_INST_RE = re.compile(r'(?<![\w$.`])([A-Za-z_]\w*)\s*(?:#\s*\((?:[^;]*?)\))?\s+([A-Za-z_]\w*)\s*\(', re.S)

_scan_cache = {}


def strip_hdl(text):
    return _STRIP_RE.sub(" ", text)


def scan_file(path):
    """-> list of (module name, set of identifiers in its body, instantiation types)."""
    key = rp(path)
    if key in _scan_cache:
        return _scan_cache[key]
    txt = strip_hdl(read_text(path))
    mods = []
    pos = 0
    while True:
        m = _MOD_RE.search(txt, pos)
        if not m:
            break
        e = _END_RE.search(txt, m.end())
        end = e.end() if e else len(txt)
        body = txt[m.end():end]
        idents = set(_ID_RE.findall(body))
        inst = set(mm.group(1) for mm in _INST_RE.finditer(body))
        mods.append((m.group(1), idents, inst))
        pos = end
    _scan_cache[key] = mods
    return mods


_port_cache = {}


def module_port_info(path):
    """{module name: True if the module declares ports}.  A testbench top has none; a model/helper has."""
    key = rp(path)
    if key in _port_cache:
        return _port_cache[key]
    txt = strip_hdl(read_text(path))
    info = {}
    n = len(txt)
    for m in _MOD_RE.finditer(txt):
        i = m.end()
        while i < n and txt[i].isspace():
            i += 1
        if i < n and txt[i] == "#":                       # parameter port list: skip the balanced parentheses
            i += 1
            while i < n and txt[i].isspace():
                i += 1
            if i < n and txt[i] == "(":
                depth = 0
                while i < n:
                    if txt[i] == "(":
                        depth += 1
                    elif txt[i] == ")":
                        depth -= 1
                        if depth == 0:
                            i += 1
                            break
                    i += 1
            while i < n and txt[i].isspace():
                i += 1
        has = False
        if i < n and txt[i] == "(":
            j = i + 1
            while j < n and txt[j].isspace():
                j += 1
            has = j < n and txt[j] != ")"
        info[m.group(1)] = has
    _port_cache[key] = info
    return info


def tb_top_of(path, stem):
    """Name of the testbench top module of a tb_*.v file (a module without ports), or None for a helper model."""
    info = module_port_info(path)
    if stem in info and not info[stem]:
        return stem
    cands = [name for name, has in info.items() if not has]
    return cands[0] if cands else None


# ----------------------------------------------------------------------------- file lists
class Flist(object):
    def __init__(self):
        self.files = []        # absolute source files in list order (de-duplicated)
        self.incdirs = []
        self.defines = []
        self.errors = []
        self.dups = []


def parse_filelist(lst, base, fl=None, _stack=None):
    """Flatten an iverilog command file.  Relative paths are relative to `base` (the directory
    iverilog is run from: src/rtl_p10), exactly as for `iverilog -f`.  Unknown options are errors."""
    top = fl is None
    fl = fl or Flist()
    _stack = _stack or []
    lst = lst if os.path.isabs(lst) else os.path.join(base, lst)
    if rp(lst) in _stack:
        fl.errors.append("recursive -f %s" % lst)
        return fl
    if not os.path.isfile(lst):
        fl.errors.append("file list not found: %s" % lst)
        return fl
    _stack = _stack + [rp(lst)]
    for lineno, raw in enumerate(read_text(lst).splitlines(), 1):
        line = re.sub(r'(^|\s)(#|//).*$', r'\1', raw)
        try:
            toks = shlex.split(line)
        except ValueError as e:
            fl.errors.append("%s:%d: %s" % (lst, lineno, e))
            continue
        i = 0
        while i < len(toks):
            t = toks[i]
            i += 1
            if t in ("-f", "-F") or (t.startswith("-f") and len(t) > 2):
                arg = t[2:] if len(t) > 2 else (toks[i] if i < len(toks) else "")
                if len(t) == 2:
                    i += 1
                sub = arg
                if t.startswith("-F") and not os.path.isabs(arg):
                    sub = os.path.join(os.path.dirname(lst), arg)
                parse_filelist(sub, base, fl, _stack)
            elif t.startswith("+incdir+"):
                fl.incdirs += [d if os.path.isabs(d) else os.path.join(base, d) for d in t[8:].split("+") if d]
            elif t.startswith("-I"):
                arg = t[2:] if len(t) > 2 else (toks[i] if i < len(toks) else "")
                if len(t) == 2:
                    i += 1
                fl.incdirs.append(arg if os.path.isabs(arg) else os.path.join(base, arg))
            elif t.startswith("+define+"):
                fl.defines += [d for d in t[8:].split("+") if d]
            elif t.startswith("-D") and len(t) > 2:
                fl.defines.append(t[2:])
            elif t.startswith("-") or t.startswith("+"):
                fl.errors.append("%s:%d: unsupported option %r" % (lst, lineno, t))
            else:
                p = os.path.normpath(t if os.path.isabs(t) else os.path.join(base, t))
                if p in fl.files:
                    fl.dups.append(p)
                else:
                    fl.files.append(p)
    return fl


def defined_modules(path):
    return [m[0] for m in scan_file(path)]


def exclude_shadow(files):
    """Drop project files that would shadow the vendor primitives (sim/DPB.v & co)."""
    keep, dropped = [], []
    for f in files:
        names = defined_modules(f) if os.path.isfile(f) else []
        shadow = [n for n in names if n in VENDOR_SHADOW]
        if os.path.basename(f) == "DPB.v" or shadow:
            dropped.append((f, shadow or ["DPB.v"]))
        else:
            keep.append(f)
    return keep, dropped


# ----------------------------------------------------------------------------- context
class Ctx(object):
    def __init__(self, a):
        self.src = os.path.abspath(a.src)
        self.base = os.path.join(self.src, "rtl_p10")
        self.canon = os.path.join(self.src, "rtl_canonical")
        self.root = os.path.dirname(self.src)                    # SoC_Camera_AI_FPGA of the tree under test
        self.out = os.path.abspath(getattr(a, "out", "") or ".")
        gowin = os.environ.get("GOWIN") or GOWIN_DEFAULT
        self.prim = getattr(a, "prim", None) or os.path.join(gowin, "simlib", "gw5a", "prim_sim.v")
        self.models_dir = getattr(a, "models_dir", None) or ""
        self.jobs = int(getattr(a, "jobs", 4) or 4)
        self.timeout = int(getattr(a, "timeout", 1800) or 1800)
        self.compile_timeout = 900
        self.engine_timeout = int(getattr(a, "engine_timeout", 3600) or 3600)
        self.full_list = bool(getattr(a, "full_list", False))
        self.listed_only = bool(getattr(a, "listed_only", False))
        self.extra_libs = list(getattr(a, "lib", None) or [])
        self.extra_plusargs = list(getattr(a, "plusarg", None) or [])
        self.hexdir = os.path.join(self.out, "rec", "hex")
        self.vecdir = os.path.join(self.out, "vec")
        self.recdir = os.path.join(self.out, "rec")
        self.vecall = os.path.join(self.out, "vecdir")

    def list_path(self, name):
        return os.path.join(self.base, name)


def load_rtl_list(ctx):
    fl = parse_filelist(ctx.list_path("rtl.f"), ctx.base)
    files, dropped = exclude_shadow([f for f in fl.files])
    return fl, files, dropped


def tb_dir(ctx):
    return os.path.join(ctx.base, "tb")


def discover_tbs(ctx):
    """tb_*.v below src/rtl_p10/tb -> ({stem: path} of testbenches, duplicate paths, {stem: path} of helper models).
    A tb_*.v file whose modules all have ports (e.g. a DDR/UI model named tb_*.v) is a helper, not a testbench."""
    found, helpers = {}, {}
    dups = []
    pats = glob.glob(os.path.join(tb_dir(ctx), "**", "tb_*.v"), recursive=True)
    for p in sorted(pats):
        stem = os.path.splitext(os.path.basename(p))[0]
        if tb_top_of(p, stem) is None:
            helpers[stem] = p
            continue
        if stem in found:
            dups.append(p)
        else:
            found[stem] = p
    return found, dups, helpers


def listed_tbs(ctx):
    """TB files referenced by tb.f (entries below tb/), in list order, and those of tb_engine.f."""
    tbd = tb_dir(ctx) + os.sep
    listed, engine = [], []
    if os.path.isfile(ctx.list_path("tb.f")):
        fl = parse_filelist(ctx.list_path("tb.f"), ctx.base)
        listed = [f for f in fl.files if f.startswith(tbd)]
    if os.path.isfile(ctx.list_path("tb_engine.f")):
        fl = parse_filelist(ctx.list_path("tb_engine.f"), ctx.base)
        engine = [f for f in fl.files if f.startswith(tbd)]
    return listed, engine


def library_files(ctx):
    """Library candidates, resolved on demand only: vendor primitives, shared sim models, TB helpers."""
    libs = []
    _, _, helpers = discover_tbs(ctx)
    if os.path.isfile(ctx.prim):
        libs.append(ctx.prim)
    if ctx.models_dir:
        for n in ("ddr3_native_model.v", "vfb_behav_model.v"):
            p = os.path.join(ctx.models_dir, n)
            if os.path.isfile(p):
                libs.append(p)
    tbd = tb_dir(ctx)
    for p in sorted(glob.glob(os.path.join(tbd, "*.v"))):
        if not os.path.basename(p).startswith("tb_"):
            libs.append(p)
    libs += sorted(helpers.values())
    for sub in ("models", "lib", "common"):
        libs += sorted(glob.glob(os.path.join(tbd, sub, "*.v")))
    libs += [os.path.abspath(x) for x in ctx.extra_libs]
    seen, out = set(), []
    for p in libs:
        if rp(p) not in seen:
            seen.add(rp(p))
            out.append(p)
    return out


class Graph(object):
    """Module -> defining file, identifier dependencies; closure of a top over project + fallback + library files.

    Priority of a definition: project files (rtl.f) > fallback files (RTL present in the tree but not listed in
    rtl.f, used so that a TB can run before the list owner has caught up) > library files (vendor/shared models)."""

    def __init__(self, files, libs, fallback=()):
        self.defs = {}       # name -> file (project sources)
        self.fbdefs = {}     # name -> file (RTL files not listed in rtl.f)
        self.libdefs = {}    # name -> file (libraries)
        self.idents = {}     # name -> identifier set
        self.nomod = []      # project files without any module (macro/header files): always kept
        self.dup_defs = []
        for f in files:
            mods = scan_file(f)
            if not mods:
                self.nomod.append(f)
            for name, ids, _ in mods:
                if name in self.defs:
                    self.dup_defs.append((name, self.defs[name], f))
                    continue
                self.defs[name] = f
                self.idents[name] = ids
        for f in fallback:
            for name, ids, _ in scan_file(f):
                if name in self.defs or name in self.fbdefs:
                    continue
                self.fbdefs[name] = f
                self.idents[name] = ids
        for f in libs:
            for name, ids, _ in scan_file(f):
                if name in self.defs or name in self.fbdefs or name in self.libdefs:
                    continue
                self.libdefs[name] = f
                self.idents[name] = ids

    def closure(self, top):
        """-> (reachable modules, project files, library files, fallback files)"""
        reach, stack = set(), [top]
        while stack:
            m = stack.pop()
            if m in reach or m not in self.idents:
                continue
            reach.add(m)
            for i in self.idents[m]:
                if i != m and i in self.idents and i not in reach:
                    stack.append(i)
        proj = set(self.defs[m] for m in reach if m in self.defs)
        fb = set(self.fbdefs[m] for m in reach if m in self.fbdefs and m not in self.defs)
        lib = set(self.libdefs[m] for m in reach if m in self.libdefs and m not in self.defs and m not in self.fbdefs)
        return reach, proj, lib, fb


def unlisted_rtl(ctx, rtl_files):
    """P10/canonical RTL files present in the tree but not listed in rtl.f (shadows of vendor primitives excluded)."""
    listed = set(rp(f) for f in rtl_files)
    cand = sorted(glob.glob(os.path.join(ctx.base, "*.v")) + glob.glob(os.path.join(ctx.canon, "*.v")))
    cand, _ = exclude_shadow(cand)
    return [f for f in cand if rp(f) not in listed]


def pick_top(tbfile, stem):
    top = tb_top_of(tbfile, stem)
    if top:
        return top
    mods = defined_modules(tbfile)
    return mods[0] if mods else None


# ----------------------------------------------------------------------------- verdict classification
VERDICT_RE = re.compile(r'^(?:(?P<tag>[A-Za-z][\w.\-]*):\s*)?(?P<v>PASS|FAIL)\b(?P<rest>.*)$')
FAILLINE_RE = re.compile(r'^(?:FAIL\b|TB_CHECK_FAIL\b|ERROR:|FATAL:|%Error)')
READMEM_RE = re.compile(r'\$readmem[hb]|Unable to open .* for reading|Not enough words in the file')
CHECKS_RE = re.compile(r'\bchecks=(\d+)')
ERRORS_RE = re.compile(r'\berrors=(\d+)')


def classify(log_lines, run_rc, timed_out, counted_pass_only=False):
    """-> dict(status, checks, errors, verdict, reason) for a simulation log, given as an iterable of lines
    (an open file: a chatty TB must not have to fit in memory) - see the module docstring.
    counted_pass_only: for the console of a script that also runs generators/compilers ('<tag>: PASS' lines without
    'checks=N' are then informational, only 'PASS checks=N errors=M' lines count as verdicts; FAIL lines always count)."""
    verdicts = collections.OrderedDict()
    fail_lines, readmem = [], []
    nwarn = 0
    for raw in log_lines:
        s = raw.strip()
        if not s:
            continue
        if s.startswith("WARNING:"):
            nwarn += 1
        if READMEM_RE.search(s) and (s.startswith("ERROR:") or s.startswith("WARNING:")):
            readmem.append(s)
        m = VERDICT_RE.match(s)
        if m and counted_pass_only and m.group("v") == "PASS" and not CHECKS_RE.search(s):
            continue
        if m and (m.group("tag") or CHECKS_RE.search(s)):
            verdicts[m.group("tag")] = (m.group("v"), s)
        elif FAILLINE_RE.match(s) or (m and m.group("v") == "FAIL"):
            fail_lines.append(s)
    res = dict(status="FAIL", checks=None, errors=None, verdict="", reason="", fail_lines=fail_lines[:8],
               run_warnings=nwarn)
    res["verdict"] = " || ".join(v[1] for v in verdicts.values())
    if timed_out:
        res.update(status="TIMEOUT", reason="wall-clock timeout, no completion")
        return res
    if run_rc != 0:
        res["reason"] = "simulator exit status %d" % run_rc
        if not verdicts and fail_lines:
            res["verdict"] = fail_lines[-1]
        return res
    if not verdicts:
        res.update(status="NO_VERDICT", reason="no '<TAG>: PASS|FAIL checks=N errors=M' line in the log")
        if fail_lines:
            res["verdict"] = fail_lines[-1]
        return res
    bad = [tag for tag, (v, _) in verdicts.items() if v != "PASS"]
    if bad:
        res["reason"] = "verdict FAIL (%s)" % ",".join(str(b) for b in bad)
        cs = [CHECKS_RE.search(v[1]) for v in verdicts.values()]
        es = [ERRORS_RE.search(v[1]) for v in verdicts.values()]
        res["checks"] = sum(int(c.group(1)) for c in cs if c) if any(cs) else None
        res["errors"] = sum(int(e.group(1)) for e in es if e) if any(es) else None
        return res
    if fail_lines:
        res["reason"] = "PASS verdict but failure line(s) in the log: %s" % fail_lines[0][:160]
        return res
    if readmem:
        res["reason"] = "vector file problem: %s" % readmem[0][:160]
        return res
    checks = errors = 0
    for tag, (v, line) in verdicts.items():
        c, e = CHECKS_RE.search(line), ERRORS_RE.search(line)
        if not c or not e:
            res["reason"] = "PASS line lacks 'checks=N errors=M': %s" % line[:160]
            return res
        checks += int(c.group(1))
        errors += int(e.group(1))
    res["checks"], res["errors"] = checks, errors
    if errors != 0:
        res["reason"] = "PASS line with errors=%d" % errors
        return res
    if checks <= 0:
        res["reason"] = "vacuous PASS (checks=0)"
        return res
    res.update(status="PASS", reason="")
    return res


def first_error(log_text):
    for l in log_text.splitlines():
        if re.search(r'\berror\b', l, re.I) or "Unknown module type" in l:
            return l.strip()
    lines = [l.strip() for l in log_text.splitlines() if l.strip()]
    return lines[0] if lines else "no output"


def count_compile_warnings(log_text, lib_files):
    libs = set(os.path.basename(x) for x in lib_files)
    n = 0
    for l in log_text.splitlines():
        m = re.match(r'^([^:\n]+):\d+: warning:', l)
        if m and os.path.basename(m.group(1)) not in libs:
            n += 1
    return n


# ----------------------------------------------------------------------------- run-tbs
def make_vecdir(ctx):
    """<out>/vecdir: one directory with a symlink to every generated vector, so that a TB that is given a single
    +VECDIR finds what it needs: bundle.hex256 + exp_cmd/proof/release/desc/frame/meta.hex (records, gen_p10_records
    --hex-dir), src_frame.hex + exp_*.hex (preprocess vectors), records.bundle/program.bundle and, under the name
    the firmware tool chain uses, p10_bundle.bin (= program.bundle).  Name clashes keep the first file."""
    shutil.rmtree(ctx.vecall, ignore_errors=True)
    os.makedirs(ctx.vecall, exist_ok=True)
    srcs = []
    for d in (os.path.join(ctx.out, "rec", "hex"), os.path.join(ctx.out, "vec"), os.path.join(ctx.out, "rec")):
        if os.path.isdir(d):
            srcs += [(f, os.path.join(d, f)) for f in sorted(os.listdir(d)) if os.path.isfile(os.path.join(d, f))]
    pb = os.path.join(ctx.out, "rec", "program.bundle")
    if os.path.isfile(pb):
        srcs.append(("p10_bundle.bin", pb))
    n = 0
    for name, path in srcs:
        dst = os.path.join(ctx.vecall, name)
        if not os.path.lexists(dst):
            os.symlink(path, dst)
            n += 1
    return n


def golden_dir():
    """EITS_GOLDEN if it names a directory, else the campaign default location when it exists (outside the package)."""
    for g in (os.environ.get("EITS_GOLDEN", ""), GOLDEN_DEFAULT):
        if g and os.path.isdir(g):
            return g
    return ""


AUTHOR_FIXTURES = {
    "tb_eits_p10_head_writer": "head_writer",
    "tb_eits_p10_node_exec": "node_exec",
    "tb_eits_p10_nonconv_exec": "nonconv_exec",
    "tb_eits_p10_regs_map": "regs_map",
    "tb_eits_p10_source_loader": "source_loader",
    "tb_eits_p10_source_loader_flow": "source_loader_flow",
    "tb_eits_p10_tensor_writer": "tensor_writer",
    "tb_eits_p10_weight_loader": "weight_loader",
}
GOLDEN_FIXTURES = {"nonconv_exec", "tensor_writer"}
PRIVATE_VECTOR_DIRS = {
    "source_loader_flow": "source_loader_flow",
    "tensor_writer": "tensor_writer",
    "weight_loader": os.path.join("weight_loader", "vec"),
}


def plusargs(ctx, stem=None):
    # +HEXDIR: record bundle hex (gen_p10_records.py --hex-dir); +SRCDIR: preprocess vectors
    # (gen_preprocess_vectors.py --out); +VECDIR: merged view of all vectors (see make_vecdir); +RECDIR: bundles
    fixture = AUTHOR_FIXTURES.get(stem)
    private = PRIVATE_VECTOR_DIRS.get(fixture)
    vecall = os.path.join(ctx.vecdir, private) if private else ctx.vecall
    pa = ["+OUTDIR=%s" % ctx.out, "+HEXDIR=%s" % ctx.hexdir, "+SRCDIR=%s" % ctx.vecdir,
          "+RECDIR=%s" % ctx.recdir]
    if not any(p.startswith("+VECDIR=") for p in ctx.extra_plusargs):
        pa.append("+VECDIR=%s" % vecall)
    if fixture == "tensor_writer" and not any(p.startswith("+CASE=") for p in ctx.extra_plusargs):
        pa.append("+CASE=head_n059_helmet_logits")
    if fixture == "regs_map" and not any(p.startswith("+REGTAB=") for p in ctx.extra_plusargs):
        pa.append("+REGTAB=%s" % os.path.join(ctx.vecdir, "regs_map", "regmap_table.txt"))
    g = golden_dir()
    if g:
        pa.append("+GOLDEN=%s" % g)
    return pa + ctx.extra_plusargs


def compile_cmd(ctx, graph, rtl_fl, rtl_files, top, tbfile, vvp, legacy):
    reach, proj, lib, fb = graph.closure(top)
    if ctx.full_list:
        files = list(rtl_files)
    else:
        files = [f for f in rtl_files if f in proj or f in graph.nomod]
    files = files + sorted(fb) + ([tbfile] if tbfile not in files else []) + sorted(lib)
    opts = ["-g2012", "-Wall", "-Wno-timescale"] + legacy
    opts += ["-I%s" % d for d in rtl_fl.incdirs] + ["-D%s" % d for d in rtl_fl.defines]
    cmd = ["iverilog"] + opts + ["-s", top, "-o", vvp] + files
    return cmd, sorted(lib), sorted(fb)


def run_one_tb(ctx, libs, fallback, rtl_fl, rtl_files, stem, tbfile, listed):
    d = os.path.join(ctx.out, "tb", stem)
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(d, exist_ok=True)
    rec = dict(name=stem, kind="tb", file=tbfile, listed=bool(listed), status="FAIL", compile_rc=None,
               run_rc=None, secs=None, csecs=None, warn=None, checks=None, errors=None, verdict="",
               reason="", libs=[], dir=d, legacy=[], tb_sha256=sha256_file(tbfile))
    if (AUTHOR_FIXTURES.get(stem) in GOLDEN_FIXTURES and not golden_dir()
            and not any(p.startswith("+VECDIR=") for p in ctx.extra_plusargs)):
        reason = "BLOCKED: D2 golden data missing (EITS_GOLDEN)"
        rec.update(status="BLOCKED", reason=reason, verdict=reason)
        return rec
    top = pick_top(tbfile, stem)
    if not top:
        rec.update(status="COMPILE_FAIL", reason="no module in %s" % tbfile)
        return rec
    rec["top"] = top
    txt = read_text(tbfile)
    legacy = []
    if re.search(r'(?m)^\s*parameter\s+SRCDIR\b', txt):
        legacy.append('-P%s.SRCDIR="%s"' % (top, ctx.vecdir))
    if re.search(r'`(?:ifn?def)\s+HEXDIR\b|`HEXDIR\b', txt):
        legacy.append('-DHEXDIR="%s"' % ctx.hexdir)
    rec["legacy"] = legacy
    vvp = os.path.join(d, stem + ".vvp")
    graph = Graph(rtl_files + [tbfile], libs, fallback)
    cmd, used_libs, used_fb = compile_cmd(ctx, graph, rtl_fl, rtl_files, top, tbfile, vvp, legacy)
    rec["libs"] = [os.path.basename(x) for x in used_libs]
    rec["unlisted_rtl"] = [os.path.basename(x) for x in used_fb]
    with open(os.path.join(d, "compile.cmd.txt"), "w") as f:
        f.write(shlex.join(cmd) + "\n")
    clog = os.path.join(d, "compile.log")
    rc, secs, _ = run_cmd(cmd, clog, timeout=ctx.compile_timeout)
    ctext = read_text(clog)
    rec.update(compile_rc=rc, csecs=round(secs, 1), warn=count_compile_warnings(ctext, libs))
    if rc != 0 or not os.path.isfile(vvp):
        miss = re.search(r'Unknown module type: (\w+)', ctext)
        if miss and miss.group(1) in ("DPB", "SP", "GSR") and not os.path.isfile(ctx.prim):
            rec.update(status="BLOCKED", reason="BLOCKED: Gowin prim_sim.v not found at %s" % ctx.prim)
        else:
            rec.update(status="COMPILE_FAIL", reason=first_error(ctext))
        rec["verdict"] = rec["reason"]
        return rec
    run = ["vvp", "-n", vvp] + plusargs(ctx, stem)
    with open(os.path.join(d, "run.cmd.txt"), "w") as f:
        f.write("cd %s && %s\n" % (shlex.quote(d), shlex.join(run)))
    rlog = os.path.join(d, "run.log")
    rrc, rsecs, to = run_cmd(run, rlog, cwd=d, timeout=ctx.timeout)
    with open(rlog, encoding="utf-8", errors="replace") as lf:
        c = classify(lf, rrc, to)
    rec.update(run_rc=rrc, secs=int(round(rsecs)), status=c["status"], checks=c["checks"], errors=c["errors"],
               verdict=c["verdict"], reason=c["reason"], fail_lines=c["fail_lines"],
               run_warnings=c["run_warnings"])
    return rec


def resolve_names(names, found):
    """TB selection by full stem, by short form (csr, cam_cdc, ...) or by unambiguous prefix/suffix."""
    prefixes = ("tb_eits_p10_", "tb_eits_", "tb_p10_", "tb_")
    out, errs = [], []
    for n in names:
        n2 = os.path.basename(n)
        n2 = n2[:-2] if n2.endswith(".v") else n2
        cands = [n2] if n2 in found else []
        if not cands:
            cands = [pre + n2 for pre in prefixes if pre + n2 in found][:1]
        if not cands:
            cands = sorted(k for k in found if k.endswith("_" + n2) or any(k.startswith(pre + n2 + "_") for pre in prefixes))
        if len(cands) == 1:
            out.append(cands[0])
        elif cands:
            errs.append("%s: ambiguous (%s)" % (n, ", ".join(cands)))
        else:
            errs.append("%s: no such TB (found: %s)" % (n, ", ".join(sorted(found))))
    return out, errs


def cmd_run_tbs(a):
    ctx = Ctx(a)
    os.makedirs(os.path.join(ctx.out, "results"), exist_ok=True)
    rtl_fl, rtl_files, dropped = load_rtl_list(ctx)
    for e in rtl_fl.errors:
        print("p10rtl_tool: rtl.f: %s" % e, file=sys.stderr)
    found, dups, helpers = discover_tbs(ctx)
    listed, engine = listed_tbs(ctx)
    listed_set = set(rp(x) for x in listed)
    engine_set = set(rp(x) for x in engine)
    engine_stems = set(s for s, p in found.items() if rp(p) in engine_set)
    names, errs = resolve_names(a.names, found) if a.names else ([], [])
    if errs:
        for e in errs:
            print("p10rtl_tool: %s" % e, file=sys.stderr)
        return 2
    if a.names:
        sel = list(collections.OrderedDict.fromkeys(names))
    else:
        sel = [s for s in found if s not in engine_stems]
        if ctx.listed_only:
            sel = [s for s in sel if rp(found[s]) in listed_set]
        # order: tb.f order first, then the unlisted ones alphabetically
        order = {rp(p): i for i, p in enumerate(listed)}
        sel.sort(key=lambda s: (order.get(rp(found[s]), 10 ** 6), s))
    nvec = len(os.listdir(ctx.vecall)) if os.path.isdir(ctx.vecall) else make_vecdir(ctx)
    tree_start = tree_snapshot(ctx.src)
    libs = library_files(ctx)
    fallback = unlisted_rtl(ctx, rtl_files)
    for f in rtl_files + fallback + [found[s] for s in sel] + libs:   # warm the scan cache before the threads start
        if os.path.isfile(f):
            scan_file(f)
    graph0 = Graph(rtl_files, libs)
    skipped = []
    if ctx.listed_only and not a.names:
        skipped = sorted(s for s in found if s not in engine_stems and s not in sel)
        for st in skipped:
            print("NOTE: not run (--listed-only): %s is in tb/ but not listed in tb.f" % st)
    meta = dict(src=ctx.src, rtl_files=len(rtl_files), excluded=[[f, n] for f, n in dropped], skipped_unlisted=skipped,
                rtl_list_errors=rtl_fl.errors, rtl_list_dups=rtl_fl.dups, dup_defs=graph0.dup_defs,
                unlisted_rtl=[os.path.relpath(f, ctx.src) for f in fallback],
                dup_tb_stems=dups, selected=sel, delegated=sorted(engine_stems), libs=libs, tree_start=tree_start,
                helpers=sorted(os.path.relpath(p, ctx.src) for p in helpers.values()),
                listed=[os.path.splitext(os.path.basename(p))[0] for p in listed],
                subset=bool(a.names or ctx.listed_only))
    write_json(os.path.join(ctx.out, "results", "_meta_tbs.json"), meta)
    for f, n in dropped:
        print("NOTE: not compiled (shadows vendor primitive %s, use prim_sim.v): %s" % ("/".join(n), f))
    for e in rtl_fl.errors:
        print("ERROR: %s" % e)
    print("run-tbs: %d TB(s), jobs=%d, timeout=%ds, libs=%s, vecdir=%d links" %
          (len(sel), ctx.jobs, ctx.timeout, ",".join(os.path.basename(x) for x in libs) or "-", nvec), flush=True)
    results = []
    t0 = time.time()
    with cf.ThreadPoolExecutor(max_workers=max(1, ctx.jobs)) as ex:
        futs = {}
        for s in sel:
            futs[ex.submit(run_one_tb, ctx, libs, fallback, rtl_fl, rtl_files, s, found[s],
                           rp(found[s]) in listed_set)] = s
        done = 0
        for fu in cf.as_completed(futs):
            s = futs[fu]
            try:
                r = fu.result()
            except Exception as e:  # keep going: an internal error is reported as a FAIL, never swallowed
                r = dict(name=s, kind="tb", file=found[s], listed=rp(found[s]) in listed_set, status="FAIL",
                         reason="runner exception: %r" % (e,), verdict="", checks=None, errors=None,
                         compile_rc=None, run_rc=None, secs=None, warn=None, libs=[], legacy=[])
            write_json(os.path.join(ctx.out, "results", s + ".json"), r)
            results.append(r)
            done += 1
            print("[%2d/%d] %-12s %-34s checks=%s  (%ss)" %
                  (done, len(sel), r["status"], s, "-" if r.get("checks") is None else r["checks"],
                   "-" if r.get("secs") is None else r["secs"]), flush=True)
    # delegated engine TBs are reported by run-engine; record which ones were skipped by selection
    print("run-tbs: finished in %.0fs" % (time.time() - t0))
    return 0


# ----------------------------------------------------------------------------- engine smoke
def cmd_run_engine(a):
    ctx = Ctx(a)
    os.makedirs(os.path.join(ctx.out, "results"), exist_ok=True)
    script = os.path.join(ctx.base, "tools", "run_engine_smoke.sh")
    _, engine = listed_tbs(ctx)
    rec = dict(name="engine_smoke", kind="engine", file=script, listed=True, status="SKIP", compile_rc=None,
               run_rc=None, secs=None, warn=None, checks=None, errors=None, verdict="", reason="",
               tbs=[os.path.basename(p) for p in engine])
    if not os.path.isfile(script):
        rec.update(status="SKIP", reason="SKIP: %s not found (the engine smoke runner has not been delivered)" %
                   os.path.relpath(script, ctx.src))
        print("engine smoke: %s" % rec["reason"])
    else:
        d = os.path.join(ctx.out, "engine")
        shutil.rmtree(d, ignore_errors=True)
        os.makedirs(d, exist_ok=True)
        if not os.path.isdir(ctx.vecall):
            make_vecdir(ctx)
        cmd = [script, d] if os.access(script, os.X_OK) else ["zsh", script, d]
        env = dict(os.environ)
        env.update(EITS_SRC=ctx.src, EITS_RTLTB_OUT=ctx.out, EITS_RTLTB_REC=ctx.recdir,
                   EITS_RTLTB_HEXDIR=ctx.hexdir, EITS_RTLTB_VEC=ctx.vecdir, EITS_RTLTB_VECDIR=ctx.vecall,
                   PYTHONDONTWRITEBYTECODE="1")
        if golden_dir():
            env["EITS_GOLDEN"] = golden_dir()
        log = os.path.join(ctx.out, "engine_smoke.console.log")
        with open(os.path.join(ctx.out, "engine_smoke.cmd.txt"), "w") as f:
            f.write(shlex.join(cmd) + "\n")
        rc, secs, to = run_cmd(cmd, log, cwd=d, timeout=ctx.engine_timeout, env=env)
        with open(log, encoding="utf-8", errors="replace") as lf:
            c = classify(lf, rc, to, counted_pass_only=True)
        rec.update(run_rc=rc, secs=int(round(secs)), status=c["status"], checks=c["checks"], errors=c["errors"],
                   verdict=c["verdict"], reason=c["reason"], fail_lines=c["fail_lines"], log=log)
        print("engine smoke: %s rc=%d secs=%d :: %s" % (rec["status"], rc, secs, rec["verdict"] or rec["reason"]))
    write_json(os.path.join(ctx.out, "results", "engine_smoke.json"), rec)
    return 0


# ----------------------------------------------------------------------------- whole rtl.f elaboration
def cmd_rtlf(a):
    ctx = Ctx(a)
    os.makedirs(os.path.join(ctx.out, "results"), exist_ok=True)
    d = os.path.join(ctx.out, "rtlf")
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(d, exist_ok=True)
    rtl_fl, rtl_files, dropped = load_rtl_list(ctx)
    top = a.top
    rec = dict(name="rtl_f_elaboration", kind="rtlf", file=ctx.list_path("rtl.f"), listed=True, status="FAIL",
               compile_rc=None, run_rc=None, secs=None, warn=None, checks=None, errors=None, verdict="",
               reason="", top=top)
    libs = library_files(ctx)
    graph = Graph(rtl_files, libs)
    if top not in graph.defs:
        rec.update(status="COMPILE_FAIL", reason="top module %s is not defined by rtl.f" % top)
    else:
        _, proj, lib, _fb = graph.closure(top)
        opts = ["-g2012", "-Wall", "-Wno-timescale"] + ["-I%s" % x for x in rtl_fl.incdirs] + \
               ["-D%s" % x for x in rtl_fl.defines]
        # GSR as a second root resolves the hierarchical GSR.GSRO reference of the vendor BSRAM model
        roots = ["-s", top] + (["-s", "GSR"] if "GSR" in graph.libdefs and lib else [])
        cmd = ["iverilog"] + opts + roots + ["-o", os.path.join(d, "rtl_f.vvp")] + rtl_files + sorted(lib)
        with open(os.path.join(d, "compile.cmd.txt"), "w") as f:
            f.write(shlex.join(cmd) + "\n")
        log = os.path.join(d, "compile.log")
        rc, secs, _ = run_cmd(cmd, log, timeout=ctx.compile_timeout)
        t = read_text(log)
        rec.update(compile_rc=rc, csecs=round(secs, 1), warn=count_compile_warnings(t, sorted(lib)))
        miss = [os.path.relpath(f, ctx.src) for f in unlisted_rtl(ctx, rtl_files)]
        if rc == 0:
            rec.update(status="COMPILE_OK", verdict="elaborated %s from %d rtl.f files (compile only, no simulation)" %
                       (top, len(rtl_files)))
        else:
            why = first_error(t)
            if miss:
                why += "  [RTL files present but not listed in rtl.f: %s]" % ", ".join(miss)
            rec.update(status="COMPILE_FAIL", reason=why, verdict=why)
        rec["unlisted_rtl"] = miss
    print("rtl.f elaboration (%s): %s%s" % (top, rec["status"], " :: " + rec["reason"] if rec["reason"] else ""))
    write_json(os.path.join(ctx.out, "results", "rtl_f_elaboration.json"), rec)
    return 0


# ----------------------------------------------------------------------------- vector need
VEC_USE_RE = re.compile(r'\$(?:value|test)\$plusargs\s*\(\s*"(?:HEXDIR|SRCDIR|VECDIR|RECDIR|OUTDIR|GOLDEN|REGTAB)\b|'
                        r'^\s*parameter\s+SRCDIR\b|`(?:ifn?def)\s+HEXDIR\b', re.M)


def cmd_needs_vectors(a):
    """Print yes/no: does any of the named TBs read the generated vectors (plusargs or legacy overrides)?"""
    ctx = Ctx(a)
    found, _, _ = discover_tbs(ctx)
    names, errs = resolve_names(a.names, found)
    if errs:
        for e in errs:
            print("p10rtl_tool: %s" % e, file=sys.stderr)
        return 2
    if a.fixtures:
        if not a.names:
            listed, _ = listed_tbs(ctx)
            listed_set = {rp(f) for f in listed}
            names = [n for n, f in found.items() if not ctx.listed_only or rp(f) in listed_set]
        names = [AUTHOR_FIXTURES[n] for n in names if n in AUTHOR_FIXTURES]
        have_golden = bool(golden_dir())
        if any(p.startswith("+REGTAB=") for p in ctx.extra_plusargs):
            names = [n for n in names if n != "regs_map"]
        print(" ".join(n for n in names if n not in GOLDEN_FIXTURES or have_golden))
        return 0
    need = any(VEC_USE_RE.search(read_text(found[n])) for n in names)
    print("yes" if need else "no")
    return 0


# ----------------------------------------------------------------------------- list
def cmd_list(a):
    ctx = Ctx(a)
    rtl_fl, rtl_files, dropped = load_rtl_list(ctx)
    found, dups, helpers = discover_tbs(ctx)
    listed, engine = listed_tbs(ctx)
    ls, es = set(rp(x) for x in listed), set(rp(x) for x in engine)
    print("src   : %s" % ctx.src)
    print("rtl.f : %d files (%d dropped as vendor-primitive shadows)" % (len(rtl_files), len(dropped)))
    for f, n in dropped:
        print("  dropped %s (%s)" % (os.path.relpath(f, ctx.src), "/".join(n)))
    for e in rtl_fl.errors:
        print("  rtl.f ERROR: %s" % e)
    print("TBs   : %d file(s) under rtl_p10/tb" % len(found))
    for s, p in found.items():
        tag = "engine(tb_engine.f -> run_engine_smoke.sh)" if rp(p) in es else \
              ("listed(tb.f)" if rp(p) in ls else "UNLISTED(not in tb.f)")
        print("  %-36s %s" % (s, tag))
    for p in dups:
        print("  DUPLICATE TB stem: %s" % p)
    for st, p in helpers.items():
        print("  %-36s helper model (no testbench top; pulled in on demand)" % st)
    return 0


# ----------------------------------------------------------------------------- lint
LINT_KEY = ("UNDRIVEN", "MULTIDRIVEN", "WIDTH", "PINMISSING", "UNOPTFLAT", "UNUSEDSIGNAL")
WARN_RE = re.compile(r'^%Warning-(\w+): (.*?):(\d+):(\d+):')


def lint_type_group(t):
    return "WIDTH" if t.startswith("WIDTH") else t


def cmd_lint(a):
    ctx = Ctx(a)
    ld = os.path.join(ctx.out, "lint")
    shutil.rmtree(ld, ignore_errors=True)
    os.makedirs(ld, exist_ok=True)
    os.makedirs(os.path.join(ctx.out, "results"), exist_ok=True)
    rtl_fl, rtl_files, dropped = load_rtl_list(ctx)
    p10_files = sorted(glob.glob(os.path.join(ctx.base, "*.v")))
    p10_files, _ = exclude_shadow(p10_files)
    canon_files = sorted(glob.glob(os.path.join(ctx.canon, "*.v")))
    listed = set(rp(x) for x in rtl_files)
    universe = []
    seen = set()
    for f in rtl_files + p10_files + canon_files + [os.path.abspath(x) for x in ctx.extra_libs]:
        # rtl.f order first, then unlisted sources and explicit dependencies.
        if rp(f) not in seen and os.path.isfile(f):
            seen.add(rp(f))
            universe.append(f)
    graph = Graph(universe, [])
    prim_names = set()
    if os.path.isfile(ctx.prim):
        prim_names = set(n for n, _, _ in scan_file(ctx.prim))
    tops = []
    for f in p10_files:
        for n in defined_modules(f):
            tops.append((n, f))
    if a.only:
        tops = [t for t in tops if t[0] in a.only]
    p10 = ctx.base + os.sep
    canon = ctx.canon + os.sep

    def owner(path):
        r = rp(path) if os.path.isabs(path) else path
        if r.startswith(p10) or r.startswith(rp(ctx.base) + os.sep):
            return "p10"
        if r.startswith(canon) or r.startswith(rp(ctx.canon) + os.sep):
            return "canon"
        if os.path.basename(r) == "prim_sim.v":
            return "vendor"
        if os.path.basename(r).startswith("lint_wrap_"):
            return "wrap"
        return "other"

    def lint_one(item):
        top, tfile = item
        reach, proj, _, _fb = graph.closure(top)
        files = [f for f in universe if f in proj or f in graph.nomod]
        insts = set()
        for f in files:
            for name, _, inst in scan_file(f):
                if name in reach:
                    insts |= set(inst)
        used_prim = sorted(t for t in insts if t in prim_names and t != "GSR" and t not in graph.defs)
        row = dict(module=top, file=os.path.relpath(tfile, ctx.src), nfiles=len(files), rc=0, errors=0, timeout=False,
                   prim=used_prim, listed=rp(tfile) in listed, warns=[], vendor_syncasync=0, blocked="", secs=0.0)
        if used_prim and not os.path.isfile(ctx.prim):
            row.update(rc=-1, errors=1, blocked="BLOCKED: Gowin prim_sim.v not found at %s (needed for %s)" %
                       (ctx.prim, "/".join(used_prim)))
            return row
        extra, topname = [], top
        if used_prim:
            wrap = os.path.join(ld, "lint_wrap_%s.v" % top)
            with open(wrap, "w") as f:   # prim_sim.v reads GSR.GSRO hierarchically: the wrapper provides GSR
                f.write("module lint_wrap_%s;\n  GSR GSR (.GSRI(1'b1));\n  %s dut ();\nendmodule\n" % (top, top))
            topname, extra = "lint_wrap_%s" % top, [wrap, ctx.prim]
        cmd = ["verilator", "--lint-only", "-Wall", "-Wno-fatal", "-Wno-TIMESCALEMOD"] + \
              ["-I%s" % x for x in rtl_fl.incdirs] + ["--top-module", topname] + files + extra
        log = os.path.join(ld, "%s.log" % top)
        with open(os.path.join(ld, "%s.cmd.txt" % top), "w") as f:
            f.write(shlex.join(cmd) + "\n")
        rc, secs, to = run_cmd(cmd, log, timeout=600)
        txt = read_text(log)
        for l in txt.splitlines():
            m = WARN_RE.match(l)
            if not m:
                continue
            o = owner(m.group(2))
            if o in ("vendor", "wrap"):
                continue
            if used_prim and m.group(1) == "SYNCASYNCNET":
                row["vendor_syncasync"] += 1          # the vendor BSRAM model's own async-set pin, not RTL
                continue
            fpath = os.path.relpath(m.group(2), ctx.src) if os.path.isabs(m.group(2)) else m.group(2)
            row["warns"].append((m.group(1), o, fpath, int(m.group(3)), int(m.group(4))))
        row["errors"] = sum(1 for l in txt.splitlines() if l.startswith("%Error") and "Exiting due to" not in l)
        row.update(rc=rc, timeout=to, secs=round(secs, 1))
        return row

    rows = []
    with cf.ThreadPoolExecutor(max_workers=max(1, ctx.jobs)) as ex:
        for r in ex.map(lint_one, tops):
            rows.append(r)
    # ---- tables
    key_cols = list(LINT_KEY)
    out = []
    ver = tool_version(["verilator", "--version"])
    out.append("LINT  %s  -Wall --lint-only -Wno-fatal -Wno-TIMESCALEMOD; closure of each module "
               "(P10 + canonical sources, vendor model prim_sim.v only when SP/DPB are instantiated)" % ver)
    out.append("src=%s  modules=%d  (vendor-model SYNCASYNCNET not counted: %d)" %
               (ctx.src, len(rows), sum(r["vendor_syncasync"] for r in rows)))
    out.append("")
    out.append("Per-module warning counts, P10-owned files only (WIDTH = every WIDTH* type; OTHER = remaining types):")
    hdr = "%-30s %5s %3s %3s | " % ("module", "files", "rc", "err") + " ".join("%11s" % c for c in key_cols) + \
          " %6s | %5s %5s" % ("OTHER", "P10", "CANON")
    out.append(hdr)
    uniq = collections.defaultdict(set)           # grouped type -> {(type, file, line, col)}  (P10-owned)
    uniq_all = collections.defaultdict(set)       # (owner, type) -> {(file, line, col)}
    tsv = ["module\ttype\towner\tcount"]
    for r in rows:
        byt = collections.Counter()
        canon_n = 0
        for t, o, f, ln, col in r["warns"]:
            uniq_all[(o, t)].add((f, ln, col))
            if o == "p10":
                byt[lint_type_group(t)] += 1
                uniq[lint_type_group(t)].add((t, f, ln, col))
            elif o == "canon":
                canon_n += 1
        other = sum(v for k, v in byt.items() if k not in key_cols)
        p10n = sum(byt.values())
        r["by_type"] = dict(byt)
        r["canon_warnings"] = canon_n
        out.append("%-30s %5d %3d %3d | " % (r["module"], r["nfiles"], r["rc"], r["errors"]) +
                   " ".join("%11d" % byt.get(c, 0) for c in key_cols) + " %6d | %5d %5d" % (other, p10n, canon_n))
        cnt = collections.Counter((t, o) for t, o, f, ln, col in r["warns"])
        for (t, o), n in sorted(cnt.items()):
            tsv.append("%s\t%s\t%s\t%d" % (r["module"], t, o, n))
    uq = {k: len(v) for k, v in uniq.items()}
    out.append("%-30s %5s %3s %3s | " % ("UNIQUE P10-owned warnings", "", "", "") +
               " ".join("%11d" % uq.get(c, 0) for c in key_cols) +
               " %6d | %5d %5s" % (sum(v for k, v in uq.items() if k not in key_cols), sum(uq.values()), ""))
    clean = [r for r in rows if r["errors"] == 0 and r["rc"] == 0 and not sum(r["by_type"].values())]
    out.append("clean (0 P10-owned warnings, 0 errors): %d/%d modules" % (len(clean), len(rows)))
    # per-type table over the whole run: every distinct warning site counted once
    types = sorted(set(t for (_, t) in uniq_all))
    out.append("")
    out.append("Warnings by type over all modules (distinct file:line:col sites)   P10-owned | canonical")
    for t in types:
        out.append("  %-16s %6d | %6d" % (t, len(uniq_all.get(("p10", t), ())), len(uniq_all.get(("canon", t), ()))))
    out.append("  %-16s %6d | %6d" % ("TOTAL", sum(len(v) for (o, t), v in uniq_all.items() if o == "p10"),
                                      sum(len(v) for (o, t), v in uniq_all.items() if o == "canon")))
    # engine top: VL-08 gate over the whole hierarchy of the top
    for r in rows:
        if r["module"] != "eits_engine_top_full":
            continue
        cnt = collections.Counter()
        for t, o, f, ln, col in r["warns"]:
            cnt[(lint_type_group(t), o)] += 1
        out.append("")
        out.append("eits_engine_top_full (Verification Plan VL-08), whole hierarchy of the top, by type  P10-owned | canonical")
        for k in key_cols:
            out.append("  %-16s %6d | %6d" % (k, cnt.get((k, "p10"), 0), cnt.get((k, "canon"), 0)))
        oth = sorted(set(t for (t, o) in cnt if t not in key_cols))
        for k in oth:
            out.append("  %-16s %6d | %6d" % (k, cnt.get((k, "p10"), 0), cnt.get((k, "canon"), 0)))
        out.append("  VL-08 gate (UNDRIVEN, MULTIDRIVEN, WIDTH*, UNOPTFLAT), P10+canonical: " + ", ".join(
            "%s=%d" % (k, cnt.get((k, "p10"), 0) + cnt.get((k, "canon"), 0))
            for k in ("UNDRIVEN", "MULTIDRIVEN", "WIDTH", "UNOPTFLAT")))
    unl = [r["module"] for r in rows if not r["listed"]]
    if unl:
        out.append("")
        out.append("NOTE: modules in P10 files that are not listed in rtl.f: " + ", ".join(unl))
    bad = [r["module"] for r in rows if r["errors"] or r["rc"] != 0 or r["timeout"]]
    blocked = [r["blocked"] for r in rows if r["blocked"]]
    strict_bad = []
    for r in rows:
        for t, o, f, ln, col in r["warns"]:
            if o == "p10" and (lint_type_group(t) in ("UNDRIVEN", "MULTIDRIVEN", "WIDTH", "PINMISSING", "UNOPTFLAT")):
                strict_bad.append((r["module"], t, f, ln))
    out.append("")
    out.append("lint tool errors: %s" % (", ".join(bad) if bad else "none"))
    for b in sorted(set(blocked)):
        out.append(b)
    gate = sorted(set((t, f, ln) for m, t, f, ln in strict_bad))
    out.append("campaign gate types (UNDRIVEN/MULTIDRIVEN/WIDTH*/PINMISSING/UNOPTFLAT) in P10-owned files: %d unique" %
               len(gate))
    for t, f, ln in gate[:40]:
        out.append("  %s %s:%d" % (t, f, ln))
    if len(gate) > 40:
        out.append("  ... %d more (see lint.tsv and the per-module logs)" % (len(gate) - 40))
    txt = "\n".join(out) + "\n"
    with open(os.path.join(ld, "summary.txt"), "w") as f:
        f.write(txt)
    with open(os.path.join(ld, "lint.tsv"), "w") as f:
        f.write("\n".join(tsv) + "\n")
    write_json(os.path.join(ld, "lint.json"), rows)
    print(txt, end="")
    rec = dict(name="lint", kind="lint", status="PASS", reason="", verdict="%d modules, %d clean, gate-type warnings %d" %
               (len(rows), len(clean), len(gate)), gate=len(gate), tool_errors=bad)
    if bad:
        rec.update(status="BLOCKED" if blocked and len(blocked) == len(bad) else "FAIL",
                   reason=(blocked[0] if blocked else "verilator errors/timeouts in: " + ", ".join(bad)))
    elif a.strict and gate:
        rec.update(status="FAIL", reason="%d P10-owned gate-type warnings (--lint-strict)" % len(gate))
    write_json(os.path.join(ctx.out, "results", "lint.json"), rec)
    return 1 if rec["status"] in ("FAIL", "BLOCKED") else 0


# ----------------------------------------------------------------------------- summary / compare
def fmt_line(r):
    tail = r.get("verdict") or r.get("reason") or ""
    if r["status"] not in OK_STATUSES and r.get("reason") and r.get("verdict") and r["reason"] not in r["verdict"]:
        tail = "%s [%s]" % (r["verdict"], r["reason"])
    extra = ""
    if r.get("legacy"):
        extra = " legacy_path_override=1"
    if r.get("libs"):
        extra += " libs=" + ",".join(r["libs"])
    if r.get("listed") is False and r["kind"] == "tb":
        extra += " UNLISTED"
    if r.get("unlisted_rtl"):
        extra += " unlisted_rtl=" + ",".join(r["unlisted_rtl"])
    return "%s %s compile_rc=%s run_rc=%s secs=%s warn=%s%s :: %s" % (
        r["name"], r["status"], r.get("compile_rc") if r.get("compile_rc") is not None else "-",
        r.get("run_rc") if r.get("run_rc") is not None else "-",
        r.get("secs") if r.get("secs") is not None else "-",
        r.get("warn") if r.get("warn") is not None else "-", extra, tail)


def tree_snapshot(src):
    """{relative path: sha256} of the P10 RTL/lists/TBs/tools and the canonical RTL that a run exercises."""
    pats = ["rtl_p10/*.v", "rtl_p10/*.f", "rtl_p10/tb/*.v", "rtl_p10/tb/**/*.v", "rtl_p10/tools/*", "rtl_canonical/*.v"]
    files = sorted(set(p for pat in pats for p in glob.glob(os.path.join(src, pat), recursive=True) if os.path.isfile(p)))
    return {os.path.relpath(f, src): sha256_file(f) for f in files}


def snapshot_digest(snap):
    h = hashlib.sha256()
    for k in sorted(snap):
        h.update(k.encode() + b"\0" + snap[k].encode() + b"\n")
    return h.hexdigest()


def cmd_summary(a):
    out = os.path.abspath(a.out)
    rd = os.path.join(out, "results")
    items = []
    for p in sorted(glob.glob(os.path.join(rd, "*.json"))):
        if os.path.basename(p).startswith("_"):
            continue
        with open(p) as f:
            items.append(json.load(f))
    meta = {}
    mp = os.path.join(rd, "_meta_tbs.json")
    if os.path.isfile(mp):
        with open(mp) as f:
            meta = json.load(f)
    gens = [i for i in items if i["kind"] == "gen"]
    tbs = [i for i in items if i["kind"] == "tb"]
    eng = [i for i in items if i["kind"] == "engine"]
    rtlf = [i for i in items if i["kind"] == "rtlf"]
    lint = [i for i in items if i["kind"] == "lint"]
    order = {n: k for k, n in enumerate(meta.get("listed", []))}
    tbs.sort(key=lambda r: (order.get(r["name"], 10 ** 6), r["name"]))
    L = []
    L.append("RTL-P10 TB RUN  %s" % time.strftime("%Y-%m-%d %H:%M:%S"))
    if a.cmdline:
        L.append("cmd: %s" % a.cmdline)
    L.append("src=%s" % (meta.get("src") or a.src or "?"))
    L.append("out=%s" % out)
    srcdir = meta.get("src") or a.src
    if srcdir and os.path.isdir(srcdir):
        snap = tree_snapshot(srcdir)
        L.append("tree: sha256=%s (%d files: rtl_p10 RTL/lists/TBs/tools + rtl_canonical) at the end of the run" %
                 (snapshot_digest(snap)[:16] + "...", len(snap)))
        start = meta.get("tree_start")
        if start:
            changed = sorted(k for k in set(start) | set(snap) if start.get(k) != snap.get(k))
            if changed:
                L.append("WARNING: the source tree changed while the run was in progress (%d file(s): %s%s); "
                         "results may mix two snapshots" % (len(changed), ", ".join(changed[:8]),
                                                            " ..." if len(changed) > 8 else ""))
    L.append("commands (exact text per item in <out>/tb/<name>/compile.cmd.txt and run.cmd.txt):")
    L.append("  compile: iverilog -g2012 -Wall -Wno-timescale -s <tb> -o <vvp> <rtl.f closure of the TB> <tb.v> [prim_sim.v when SP/DPB/GSR used]")
    L.append("  run    : (cd <out>/tb/<name> && vvp -n <vvp> +OUTDIR=<out> +HEXDIR=<out>/rec/hex +SRCDIR=<out>/vec +RECDIR=<out>/rec +VECDIR=<out>/vecdir)")
    L.append("tools: %s | %s | %s | %s" % (tool_version(["iverilog", "-V"]).replace("Icarus Verilog version", "iverilog"),
                                           tool_version(["verilator", "--version"]).split(" rev")[0],
                                           "python " + sys.version.split()[0], "zsh"))
    if a.prim:
        if os.path.isfile(a.prim):
            sha = sha256_file(a.prim)
            exp = ""
            if a.prim_pin and os.path.isfile(a.prim_pin):
                exp = read_text(a.prim_pin).split()[0]
            L.append("prim_sim.v: %s sha256=%s %s" % (a.prim, sha[:16] + "...",
                                                       ("MATCH pin" if exp == sha else "MISMATCH pin") if exp else "(no pin file)"))
        else:
            L.append("prim_sim.v: BLOCKED: not found at %s" % a.prim)
    if meta.get("helpers"):
        L.append("NOTE: tb/ files that are helper models, not testbenches (no module without ports; pulled in on demand): " +
                 ", ".join(meta["helpers"]))
    if meta.get("unlisted_rtl"):
        L.append("NOTE: RTL files present in the tree but NOT listed in rtl.f (TBs resolve them by directory scan; "
                 "the rtl.f elaboration check does not): " + ", ".join(meta["unlisted_rtl"]))
    for st in meta.get("skipped_unlisted", []):
        L.append("NOTE: %s not run (--listed-only): present in tb/ but not listed in tb.f" % st)
    if meta.get("excluded"):
        for f, n in meta["excluded"]:
            L.append("NOTE: %s not compiled (defines vendor primitive %s; prim_sim.v is used instead)" %
                     (os.path.relpath(f, meta.get("src", "")) if meta.get("src") else f, "/".join(n)))
    if gens:
        L.append("")
        L.append("vector generation:")
        for g in sorted(gens, key=lambda x: x.get("order", 0)):
            L.append("%s rc=%s %s %s" % (g["name"], g.get("rc"), g["status"], g.get("verdict", "")))
            if g.get("sha256"):
                L.append("%s  %s" % (g["sha256"], g.get("path", "")))
    L.append("")
    L.append("testbenches:")
    for r in tbs:
        L.append(fmt_line(r))
    for dlg in meta.get("delegated", []):
        e = eng[0] if eng else None
        if e or not meta.get("subset"):
            L.append("%s DELEGATED -> engine smoke (%s)" % (dlg, e["status"] if e else "not selected"))
    L.append("")
    L.append("other checks:")
    for r in rtlf + eng + lint:
        L.append(fmt_line(r) if r["kind"] != "lint" else "lint %s :: %s %s" % (r["status"], r.get("verdict", ""), r.get("reason", "")))
    # totals
    npass = sum(1 for r in tbs if r["status"] == "PASS")
    nfail = sum(1 for r in tbs if r["status"] in FAIL_STATUSES)
    checks = sum(r["checks"] or 0 for r in tbs if r["status"] == "PASS")
    others = rtlf + eng + gens + lint
    ofail = [r for r in others if r["status"] in FAIL_STATUSES]
    oskip = [r for r in others if r["status"] == "SKIP"]
    L.append("")
    L.append("TOTAL tbs=%d pass=%d fail=%d  total_checks=%d  other_fail=%d skip=%d" %
             (len(tbs), npass, nfail, checks, len(ofail), len(oskip)))
    for r in tbs + ofail:
        if r["status"] in FAIL_STATUSES:
            L.append("  FAILED: %s %s -> %s" % (r["name"], r["status"], r.get("reason") or r.get("verdict")))
            for fl in (r.get("fail_lines") or [])[:3]:
                L.append("      | %s" % fl[:200])
    for r in oskip:
        L.append("  SKIPPED: %s -> %s" % (r["name"], r.get("reason")))
    hygiene = []
    if a.strict:
        if meta.get("unlisted_rtl"):
            hygiene.append("RTL files not listed in rtl.f: " + ", ".join(meta["unlisted_rtl"]))
        unl = [r["name"] for r in tbs if r.get("listed") is False]
        if unl:
            hygiene.append("TBs not listed in tb.f: " + ", ".join(unl))
    for h in hygiene:
        L.append("  FAILED (--strict list hygiene): %s" % h)
    failed = bool(nfail or ofail) or (a.strict and bool(oskip)) or bool(hygiene)
    res = "FAIL" if failed else ("PASS_WITH_SKIPS" if oskip else "PASS")
    L.append("RESULT: %s%s" % (res, "  (strict: SKIP and unlisted files count as failure)" if a.strict and (oskip or hygiene) else ""))
    txt = "\n".join(L) + "\n"
    with open(os.path.join(out, "summary.txt"), "w") as f:
        f.write(txt)
    write_json(os.path.join(out, "summary.json"), dict(items=items, meta=meta, result=res))
    print(txt, end="")
    return 1 if failed else 0


LINE_RE = re.compile(r'^(?P<name>tb_\w+)\s+(?:(?P<status>[A-Z_]+)\s+)?(?:compile_rc=(?P<crc>\S+)\s+)?'
                     r'(?:run_rc=(?P<rrc>\S+)\s+)?.*?::\s*(?P<verdict>.*)$')


def parse_summary(path):
    d = collections.OrderedDict()
    for l in read_text(path).splitlines():
        m = LINE_RE.match(l.strip())
        if not m:
            continue
        v = m.group("verdict")
        vm = re.search(r'\b(PASS|FAIL)\b', v)
        c = CHECKS_RE.search(v)
        e = ERRORS_RE.search(v)
        st = m.group("status") or (vm.group(1) if vm else "UNKNOWN")
        d[m.group("name")] = dict(status=st, checks=int(c.group(1)) if c else None,
                                  errors=int(e.group(1)) if e else None)
    return d


def cmd_compare(a):
    old, new = parse_summary(a.old), parse_summary(a.new)
    subset = False
    mp = os.path.join(os.path.dirname(os.path.abspath(a.new)), "results", "_meta_tbs.json")
    if os.path.isfile(mp):
        with open(mp) as f:
            subset = bool(json.load(f).get("subset"))
    rows, bad = [], 0
    names = list(old) + [n for n in new if n not in old]
    for n in names:
        o, w = old.get(n), new.get(n)
        if o and w:
            if w["status"] != o["status"]:
                kind = "STATUS %s->%s" % (o["status"], w["status"])
                bad += 1
            elif w["checks"] != o["checks"]:
                if (w["checks"] or 0) < (o["checks"] or 0):
                    kind = "CHECKS DECREASED"
                    bad += 1
                else:
                    kind = "checks increased"
            else:
                kind = "same"
        elif o and not w:
            kind = "not in this run" if subset else "MISSING in new"
            bad += 0 if subset else 1
        else:
            kind = "new TB"
        rows.append((n, o["checks"] if o else None, w["checks"] if w else None, kind))
    print("compare  old=%s" % a.old)
    print("         new=%s" % a.new)
    print("%-36s %10s %10s  %s" % ("tb", "old checks", "new checks", "result"))
    for n, oc, nc, k in rows:
        print("%-36s %10s %10s  %s" % (n, oc if oc is not None else "-", nc if nc is not None else "-", k))
    same = sum(1 for r in rows if r[3] == "same")
    print("compare: %d identical, %d regression(s) %s" % (same, bad, "FAIL" if bad else "OK"))
    return 1 if bad else 0


def cmd_vecdir(a):
    """Build <out>/vecdir (merged symlink view of the generated vectors); called once by the driver."""
    ctx = Ctx(a)
    n = make_vecdir(ctx)
    print("vecdir: %d links in %s" % (n, ctx.vecall))
    return 0


# ----------------------------------------------------------------------------- clean (runner-owned sub-directories only)
CLEAN_DIRS = ("results", "tb", "engine", "rtlf", "lint", "gen", "rec", "vec", "vecdir", "selftest")


def cmd_clean(a):
    """Remove the named runner-owned products below <out>; never anything else, never a shallow path."""
    out = os.path.abspath(a.out)
    home = os.path.expanduser("~")
    if out.count(os.sep) < 2 or out in ("/", home) or not os.path.isdir(out):
        print("p10rtl_tool clean: refusing %s" % out, file=sys.stderr)
        return 2
    for w in a.what:
        if w == "summary":
            for n in ("summary.txt", "summary.json", "engine_smoke.console.log", "engine_smoke.runner.log",
                      "engine_smoke.cmd.txt"):
                try:
                    os.remove(os.path.join(out, n))
                except OSError:
                    pass
        elif w in CLEAN_DIRS:
            shutil.rmtree(os.path.join(out, w), ignore_errors=True)
        else:
            print("p10rtl_tool clean: unknown item %s" % w, file=sys.stderr)
            return 2
    return 0


# ----------------------------------------------------------------------------- generator records
def cmd_gen_record(a):
    """Record the outcome of one vector generator (called by the driver)."""
    rd = os.path.join(os.path.abspath(a.out), "results")
    log = read_text(a.log) if os.path.isfile(a.log) else ""
    lines = [l.strip() for l in log.splitlines() if l.strip()]
    last = lines[-1] if lines else ""
    ok = (a.rc == 0)
    rec = dict(name=a.name, kind="gen", status="PASS" if ok else "GEN_FAIL", rc=a.rc, verdict=last,
               reason="" if ok else "generator exit status %d" % a.rc, log=a.log, order=a.order)
    if ok and a.sha:
        p = a.sha
        if os.path.isfile(p):
            rec["sha256"] = sha256_file(p)
            rec["path"] = p
    write_json(os.path.join(rd, "%s.json" % a.name), rec)
    return 0


# ----------------------------------------------------------------------------- selftest
ST_CASES = collections.OrderedDict([
    ("tb_st_pass", "PASS"), ("tb_st_multi_pass", "PASS"), ("tb_st_plusarg", "PASS"), ("tb_st_legacy", "PASS"),
    ("tb_st_prim", "PASS"), ("tb_st_uses_helper", "PASS"), ("tb_st_fail_verdict", "FAIL"), ("tb_st_fail_rc", "FAIL"), ("tb_st_failline", "FAIL"),
    ("tb_st_multi_fail", "FAIL"), ("tb_st_vacuous", "FAIL"), ("tb_st_nocount", "FAIL"), ("tb_st_readmem", "FAIL"),
    ("tb_st_noverdict", "NO_VERDICT"), ("tb_st_compile_err", "COMPILE_FAIL"), ("tb_st_hang", "TIMEOUT"),
])


def cmd_selftest(a):
    here = os.path.dirname(os.path.abspath(__file__))
    sdir = os.path.join(here, "selftest")
    out = os.path.abspath(a.out)
    root = os.path.join(out, "selftest")
    shutil.rmtree(root, ignore_errors=True)
    base = os.path.join(root, "src", "rtl_p10")
    os.makedirs(os.path.join(base, "tb"))
    os.makedirs(os.path.join(root, "src", "rtl_canonical"))
    shutil.copy(os.path.join(sdir, "st_dut.v"), base)
    for n in list(ST_CASES) + ["tb_st_helper_model"]:
        shutil.copy(os.path.join(sdir, n + ".v"), os.path.join(base, "tb"))
    with open(os.path.join(base, "rtl.f"), "w") as f:
        f.write("# synthetic list\nst_dut.v\n")
    with open(os.path.join(base, "tb.f"), "w") as f:
        f.write("-f rtl.f\n" + "\n".join("tb/%s.v" % n for n in list(ST_CASES)[:-1]) + "\n")   # tb_st_hang unlisted
    os.makedirs(os.path.join(root, "out", "rec", "hex"))
    os.makedirs(os.path.join(root, "out", "vec"))
    for d in (os.path.join("rec", "hex"), "vec"):
        with open(os.path.join(root, "out", d, "x.hex"), "w") as f:
            f.write("0000000000000001\n")
    na = argparse.Namespace(src=os.path.join(root, "src"), out=os.path.join(root, "out"), prim=a.prim,
                            models_dir=None, jobs=4, timeout=3, listed_only=False, full_list=False, lib=[],
                            plusarg=[], names=[])
    # prim case needs the vendor model; without it the case is expected to be BLOCKED/COMPILE_FAIL and is skipped
    skip_prim = not os.path.isfile(a.prim)
    cmd_run_tbs(na)
    exp = dict(ST_CASES)
    errors = checks = 0
    print("")
    print("%-22s %-13s %-13s %s" % ("case", "expected", "actual", "ok"))
    for n, want in exp.items():
        p = os.path.join(root, "out", "results", n + ".json")
        got = json.load(open(p))["status"] if os.path.isfile(p) else "MISSING"
        if n == "tb_st_prim" and skip_prim:
            print("%-22s %-13s %-13s SKIP (prim_sim.v not available)" % (n, want, got))
            continue
        ok = (got == want)
        checks += 1
        errors += 0 if ok else 1
        print("%-22s %-13s %-13s %s" % (n, want, got, "ok" if ok else "MISMATCH"))
    # a tb_*.v file with ports is a helper model: it must not appear as a TB result
    checks += 1
    if os.path.isfile(os.path.join(root, "out", "results", "tb_st_helper_model.json")):
        errors += 1
        print("tb_st_helper_model was run as a TB: MISMATCH")
    else:
        print("%-22s helper model, not run as a TB: ok" % "tb_st_helper_model")
    # engine smoke delegation: PASS / FAIL / rc!=0 / no verdict / timeout / script absent (SKIP)
    ecases = [("st_engine_pass.sh", "PASS"), ("st_engine_fail.sh", "FAIL"), ("st_engine_rcfail.sh", "FAIL"),
              ("st_engine_noverdict.sh", "NO_VERDICT"), ("st_engine_hang.sh", "TIMEOUT"), (None, "SKIP")]
    print("")
    print("%-26s %-13s %-13s %s" % ("engine smoke case", "expected", "actual", "ok"))
    skip_out = None
    for k, (script, want) in enumerate(ecases):
        src2 = os.path.join(root, "src_e%d" % k)
        os.makedirs(os.path.join(src2, "rtl_p10", "tools"))
        os.makedirs(os.path.join(src2, "rtl_canonical"))
        with open(os.path.join(src2, "rtl_p10", "rtl.f"), "w") as f:
            f.write("# empty\n")
        if script:
            dst = os.path.join(src2, "rtl_p10", "tools", "run_engine_smoke.sh")
            shutil.copy(os.path.join(sdir, script), dst)
            os.chmod(dst, 0o755)
        out2 = os.path.join(root, "out_e%d" % k)
        ea = argparse.Namespace(src=src2, out=out2, prim=a.prim, models_dir=None, jobs=1, timeout=3, engine_timeout=2,
                                listed_only=False, full_list=False, lib=[], plusarg=[], names=[])
        buf = io.StringIO()
        old = sys.stdout
        sys.stdout = buf
        cmd_run_engine(ea)
        sys.stdout = old
        p = os.path.join(out2, "results", "engine_smoke.json")
        got = json.load(open(p))["status"] if os.path.isfile(p) else "MISSING"
        ok = (got == want)
        if script and got != "SKIP" and not os.path.isfile(os.path.join(out2, "engine", "engine_ran.txt")):
            ok = False        # the script must be called with <OUT>/engine as its directory argument
        if want == "SKIP":
            skip_out = out2
        checks += 1
        errors += 0 if ok else 1
        print("%-26s %-13s %-13s %s" % (script or "(script absent)", want, got, "ok" if ok else "MISMATCH"))
    # a SKIP alone is not a failure unless --strict is given
    for strict, want_rc in ((False, 0), (True, 1)):
        sa2 = argparse.Namespace(out=skip_out, src=None, prim=None, prim_pin=None, strict=strict, cmdline="")
        buf = io.StringIO()
        old = sys.stdout
        sys.stdout = buf
        rc2 = cmd_summary(sa2)
        sys.stdout = old
        checks += 1
        if rc2 != want_rc:
            errors += 1
        print("summary of a SKIP-only run, strict=%s: exit %d (expected %d) %s" %
              (strict, rc2, want_rc, "ok" if rc2 == want_rc else "MISMATCH"))
    # summary must declare the run FAIL (it contains failing cases by construction)
    sa = argparse.Namespace(out=os.path.join(root, "out"), src=na.src, prim=None, prim_pin=None, strict=False,
                            cmdline="")
    buf = io.StringIO()
    old = sys.stdout
    sys.stdout = buf
    rc = cmd_summary(sa)
    sys.stdout = old
    checks += 1
    if rc == 0:
        errors += 1
        print("summary exit status was 0 although failing TBs exist: MISMATCH")
    else:
        print("summary exit status non-zero for a run with failing TBs: ok")
    print("SELFTEST: %s checks=%d errors=%d" % ("PASS" if errors == 0 else "FAIL", checks, errors))
    return 0 if errors == 0 else 1


# ----------------------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)

    def common(p, out=True):
        p.add_argument("--src", required=True)
        if out:
            p.add_argument("--out", required=True)
        p.add_argument("--prim", default=None)
        p.add_argument("--models-dir", dest="models_dir", default=None)
        p.add_argument("--jobs", type=int, default=4)
        p.add_argument("--timeout", type=int, default=1800)
        p.add_argument("--engine-timeout", dest="engine_timeout", type=int, default=3600)
        p.add_argument("--full-list", dest="full_list", action="store_true")
        p.add_argument("--listed-only", dest="listed_only", action="store_true")
        p.add_argument("--lib", action="append", default=[])
        p.add_argument("--plusarg", action="append", default=[])

    p = sub.add_parser("list")
    common(p, out=False)
    p.set_defaults(fn=cmd_list)
    p = sub.add_parser("needs-vectors")
    common(p, out=False)
    p.add_argument("--fixtures", action="store_true")
    p.add_argument("names", nargs="*")
    p.set_defaults(fn=cmd_needs_vectors)
    p = sub.add_parser("run-tbs")
    common(p)
    p.add_argument("names", nargs="*")
    p.set_defaults(fn=cmd_run_tbs)
    p = sub.add_parser("run-engine")
    common(p)
    p.set_defaults(fn=cmd_run_engine)
    p = sub.add_parser("rtlf")
    common(p)
    p.add_argument("--top", default="eits_engine_top_full")
    p.set_defaults(fn=cmd_rtlf)
    p = sub.add_parser("lint")
    common(p)
    p.add_argument("--only", action="append", default=[])
    p.add_argument("--strict", action="store_true")
    p.set_defaults(fn=cmd_lint)
    p = sub.add_parser("summary")
    p.add_argument("--out", required=True)
    p.add_argument("--src", default=None)
    p.add_argument("--prim", default=None)
    p.add_argument("--prim-pin", dest="prim_pin", default=None)
    p.add_argument("--strict", action="store_true")
    p.add_argument("--cmdline", default="")
    p.set_defaults(fn=cmd_summary)
    p = sub.add_parser("compare")
    p.add_argument("--old", required=True)
    p.add_argument("--new", required=True)
    p.set_defaults(fn=cmd_compare)
    p = sub.add_parser("vecdir")
    p.add_argument("--out", required=True)
    p.add_argument("--src", default=".")
    p.set_defaults(fn=cmd_vecdir)
    p = sub.add_parser("clean")
    p.add_argument("--out", required=True)
    p.add_argument("--what", nargs="+", required=True)
    p.set_defaults(fn=cmd_clean)
    p = sub.add_parser("gen-record")
    p.add_argument("--out", required=True)
    p.add_argument("--name", required=True)
    p.add_argument("--rc", type=int, required=True)
    p.add_argument("--log", required=True)
    p.add_argument("--sha", default=None)
    p.add_argument("--order", type=int, default=0)
    p.set_defaults(fn=cmd_gen_record)
    p = sub.add_parser("selftest")
    p.add_argument("--out", required=True)
    p.add_argument("--prim", default=os.path.join(os.environ.get("GOWIN") or GOWIN_DEFAULT, "simlib", "gw5a", "prim_sim.v"))
    p.set_defaults(fn=cmd_selftest)
    a = ap.parse_args()
    return a.fn(a)


if __name__ == "__main__":
    sys.exit(main())
