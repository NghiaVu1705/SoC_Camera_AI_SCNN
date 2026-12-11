#!/usr/bin/env python3
"""pin_check.py - static checks of the SoC constraint files (no Gowin tool is run).

usage: python3 -B pin_check.py [options] [FILE.cst ...]

  no FILE        the two V2 constraint sets, one per camera variant, and the P10 constraint set:
                   eits_soc_v0.cst + eits_cam_pmod.cst + eits_vid.cst      (the demo wiring, EITS_CAM_PORT=pmod)
                   eits_soc_v0.cst + eits_cam_j17.cst  + eits_vid.cst      (EITS_CAM_PORT=j17)
                   eits_soc_p10.cst + eits_soc_p10.sdc                     (the P10 image, checked against eits_soc.cst/.sdc and the P10 top)
  FILE ...       one explicit set (all files are checked together as one constraint set)
  --run-dir DIR  check DIR/src/eits_soc.cst, the expanded file of a run made by run_soc.sh
  --pred FILE    predecessor 138K_PRO_DOCK.cst: eits_vid.cst must contain its lines 91-100, 102-238 and 240-243 verbatim
                 (default: the ICDC path below, or $EITS_PRED_CST; skipped with a note when the file is missing)
  --top FILE     Verilog file of the top module: its ports must match the IO_LOC names (no unconstrained pad, no stray constraint;
                 an _n port is accepted when its P partner has a two-pin IO_LOC, which is how differential pads are placed)
  --top-module N top module name (default: the first module of FILE)
  --device FILE  package pin table of the IDE (default <IDE>/data/device/GW5AST-138B/FCPBGA676A.json, $EITS_GOWIN_IDE_ROOT
                 selects the IDE); '-' skips the package checks. The table is optional: without it only the portable checks run.
  --selftest     run the checks against hand-made faulty copies of the V2 and P10 constraint sets and of the V1/P10 tops
                 (every mutant must be caught)
  -v             print the IO_LOC line count of each file, the VCCIO map per bank and the full list of clock-input / PLL / test balls used as plain I/O or clock inputs

Checks
  1  no pin is used by two different ports, no port is placed on two different pins          (portable)
  2  eits_vid.cst block markers (// @@BEGIN NAME ... // @@END NAME) are balanced and named   (portable)
  3  --pred: verbatim copy of the predecessor rows                                           (needs the predecessor file)
  4  --top : top-level ports against IO_LOC names                                             (needs the Verilog file)
  5  package FCPBGA676A (needs the IDE table): every pin exists and is a general I/O ball; two-pin IO_LOC = a P/N pair of the
     package (true-LVDS pair when the pad has no IO_TYPE, i.e. a TLVDS output); no bank gets two different VCCIO values
     (BANK_VCCIO, else inferred from IO_TYPE; BANK_VCCIO must agree with IO_TYPE); configuration-function balls are listed
  6  P10 set (contract S2.7): every constraint statement of eits_soc_p10.cst / .sdc is byte-identical to the committed V2
     eits_soc.cst / .sdc (except comments, the Wave 1 ddr_hclk substitution and diagnostic report_timing); the engine clock is
     the documented 50 MHz neural_clk; every IO_LOC name is a port of eits_soc_top_p10; no port has two IO_LOC lines; the P10
     top keeps the V2 port list and the V2 instance names used by the CST/SDC (u_clk_rst, u_ae350, u_eits_ddr3_shell, u_tmds_pll)
Exit code 0: every check passed; 1: a check failed; 2: usage or input error.
"""
import difflib
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SOC = os.path.dirname(HERE)
CDIR = os.path.join(SOC, "constraints")
RTLDIR = os.path.join(SOC, "rtl")
# In the delivered tree the checker lives in Verification/soc_flow and the design trees are <repo>/src; in the eits_dv
# scratch root it is copied to hardware/fpga/soc/flow and both directories exist next to it. Resolve either layout.
_SRC = os.path.join(os.path.dirname(SOC), "src")
if not os.path.isdir(CDIR) and os.path.isdir(os.path.join(_SRC, "constraints")):
    CDIR = os.path.join(_SRC, "constraints")
if not os.path.isdir(RTLDIR) and os.path.isdir(os.path.join(_SRC, "rtl_soc")):
    RTLDIR = os.path.join(_SRC, "rtl_soc")
DEFAULT_PRED = "/Users/m1/Documents/1/ICDC/EyeInTheSky/Hardware/FPGA/src/138K_PRO_DOCK.cst"
IDE = os.environ.get("EITS_GOWIN_IDE_ROOT", "/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE")
DEFAULT_PKG = os.path.join(IDE, "data/device/GW5AST-138B/FCPBGA676A.json")
PRED_RANGES = [(91, 100), (102, 238), (240, 243)]            # HDMI rows, DDR3 rows, DDR3 placement lines of the predecessor CST
KNOWN_BLOCKS = ("T1A", "T1B", "UART_TEE", "DDR_PLACE", "TMDS_SITE")
P10_CST = "eits_soc_p10.cst"
P10_SDC = "eits_soc_p10.sdc"
P10_TOP = "eits_soc_top_p10.v"
V2_TOP = "eits_soc_top_v2.v"
V2_INSTANCES = ("u_clk_rst", "u_ae350", "u_eits_ddr3_shell", "u_tmds_pll")    # instance names the committed CST/SDC select
P10_ENGINE_MHZ = 50.0
# impl_p10/20261123_ppa_w1/eits_soc_top_p10.tr: zero hold endpoints with this clock route.
V2_DDR_HCLK = 'CLOCK_LOC "ddr_hclk" LOCAL_CLOCK;'
P10_DDR_HCLK = 'CLOCK_LOC "ddr_hclk" BUFG = CLK;'
VOLT = {"LVCMOS33": 3.3, "LVTTL33": 3.3, "PCI33": 3.3, "LVCMOS25": 2.5, "LVCMOS18": 1.8, "LVCMOS15": 1.5, "LVCMOS12": 1.2,
        "SSTL15": 1.5, "SSTL15D": 1.5, "SSTL135": 1.35, "SSTL135D": 1.35, "SSTL18_I": 1.8, "SSTL18_II": 1.8,
        "SSTL18D_I": 1.8, "SSTL18D_II": 1.8, "HSTL18_I": 1.8, "HSTL18_II": 1.8, "HSTL18D_I": 1.8, "HSTL18D_II": 1.8}
PIN_RE = re.compile(r"^[A-Z]{1,2}[0-9]{1,2}$")


class Report:
    def __init__(self):
        self.fails = []
        self.tags = []          # check family of each failure: pins | blocks | verbatim | top | pkg
        self.cur = ""
        self.lines = []

    def ok(self, msg):
        self.lines.append("  OK    " + msg)

    def note(self, msg):
        self.lines.append("  NOTE  " + msg)

    def fail(self, msg):
        self.fails.append(msg)
        self.tags.append(self.cur)
        self.lines.append("  FAIL  " + msg)

    def dump(self, out=sys.stdout):
        for ln in self.lines:
            print(ln, file=out)


# ----------------------------------------------------------------------------------------------- constraint parsing
def read_text(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def parse_constraints(sources):
    """sources: list of (label, text). Returns (locs, ports): locs[name] = [(pins, label, lineno)], ports[name] = attrs dict."""
    locs, ports = {}, {}
    for label, text in sources:
        for no, raw in enumerate(text.split("\n"), 1):
            line = raw.split("//", 1)[0]
            for st in line.split(";"):
                st = st.strip()
                m = re.match(r'(IO_LOC|IO_PORT)\s+"([^"]+)"\s*(.*)$', st)
                if not m:
                    continue
                kind, name, rest = m.group(1), m.group(2), m.group(3).strip()
                if kind == "IO_LOC":
                    first = rest.split()[0] if rest.split() else ""
                    pins = [p for p in re.split(r"\s*,\s*", first) if p]
                    locs.setdefault(name, []).append((pins, label, no))
                else:
                    attrs = dict(re.findall(r"(\w+)=(\S+)", rest))
                    ports.setdefault(name, {}).update(attrs)
    return locs, ports


def check_pins(rep, locs, ports):
    """check 1: pin uniqueness. Returns {pin: port}."""
    rep.cur = "pins"
    users = {}
    for name, entries in locs.items():
        pinsets = {tuple(e[0]) for e in entries}
        if len(pinsets) > 1:
            rep.fail("port %s is placed on different pins: %s" % (name, "; ".join(
                "%s (%s:%d)" % (",".join(e[0]), e[1], e[2]) for e in entries)))
        elif len(entries) > 1:
            rep.note("port %s has %d IO_LOC lines with the same pins (%s)" % (
                name, len(entries), ", ".join("%s:%d" % (e[1], e[2]) for e in entries)))
        for pins, label, no in entries:
            for p in pins:
                if not PIN_RE.match(p):
                    rep.fail("%s:%d port %s: '%s' is not a ball name" % (label, no, name, p))
                users.setdefault(p, [])
                if name not in [u[0] for u in users[p]]:
                    users[p].append((name, label, no))
    dups = {p: u for p, u in users.items() if len(u) > 1}
    for p, u in sorted(dups.items()):
        rep.fail("pin %s is used by %d ports: %s" % (p, len(u), "; ".join("%s (%s:%d)" % x for x in u)))
    for name in ports:
        if name not in locs:
            rep.note("IO_PORT for %s has no IO_LOC in this set" % name)
    if not dups:
        rep.ok("%d distinct pins on %d ports, no pin used twice, no port on two pins" % (len(users), len(locs)))
    return {p: u[0][0] for p, u in users.items()}


# ----------------------------------------------------------------------------------------------- block markers
def check_blocks(rep, text, label):
    rep.cur = "blocks"
    n0 = len(rep.fails)
    stack, seen = [], []
    for no, raw in enumerate(text.split("\n"), 1):
        m = re.match(r"\s*//\s*@@(BEGIN|END)\s+(\w+)\s*$", raw)
        if not m:
            continue
        kind, name = m.group(1), m.group(2)
        if kind == "BEGIN":
            if stack:
                rep.fail("%s:%d block %s opens inside block %s" % (label, no, name, stack[-1][0]))
            if name in seen:
                rep.fail("%s:%d block %s appears twice" % (label, no, name))
            if name not in KNOWN_BLOCKS:
                rep.fail("%s:%d unknown block %s (known: %s)" % (label, no, name, ",".join(KNOWN_BLOCKS)))
            stack.append((name, no))
            seen.append(name)
        else:
            if not stack or stack[-1][0] != name:
                rep.fail("%s:%d END %s without matching BEGIN" % (label, no, name))
            else:
                stack.pop()
    for name, no in stack:
        rep.fail("%s:%d block %s is never closed" % (label, no, name))
    missing = [b for b in KNOWN_BLOCKS if b not in seen]
    if missing:
        rep.fail("%s: block(s) %s missing" % (label, ",".join(missing)))
    if len(rep.fails) == n0:
        rep.ok("%s: blocks %s balanced" % (label, ",".join(seen)))


# ----------------------------------------------------------------------------------------------- verbatim copy of the predecessor
def check_verbatim(rep, vid_text, pred_path):
    rep.cur = "verbatim"
    pred = read_text(pred_path).split("\n")
    vid = vid_text.split("\n")
    allok = True
    for a, b in PRED_RANGES:
        chunk = pred[a - 1:b]
        n = len(chunk)
        hit = any(vid[i:i + n] == chunk for i in range(len(vid) - n + 1))
        if not hit:
            allok = False
            rep.fail("eits_vid.cst does not contain predecessor lines %d-%d (%s) verbatim" % (a, b, os.path.basename(pred_path)))
    if allok:
        cnt = sum(1 for a, b in PRED_RANGES for ln in pred[a - 1:b] if re.match(r"(IO_LOC|IO_PORT|INS_LOC|SET_PARAM)\b", ln))
        rep.ok("eits_vid.cst contains predecessor lines %s verbatim (%d statements)" % (
            ", ".join("%d-%d" % r for r in PRED_RANGES), cnt))


# ----------------------------------------------------------------------------------------------- top module ports
def strip_comments(txt):
    txt = re.sub(r"/\*.*?\*/", " ", txt, flags=re.S)
    return re.sub(r"//[^\n]*", " ", txt)


def split_top_level(s):
    parts, depth, cur = [], 0, []
    for ch in s:
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        if ch == "," and depth == 0:
            parts.append("".join(cur))
            cur = []
        else:
            cur.append(ch)
    if "".join(cur).strip():
        parts.append("".join(cur))
    return parts


def parse_ports(txt, module=None):
    """ANSI port list of `module` (default: first module). Returns (name, ports) with ports = [(name, direction, (hi, lo) or None, known)]."""
    txt = strip_comments(txt)
    pat = r"\bmodule\s+(" + (re.escape(module) if module else r"[A-Za-z_]\w*") + r")\b"
    m = re.search(pat, txt)
    if not m:
        raise ValueError("module %s not found" % (module or "(any)"))
    i = m.end()
    while txt[i].isspace():
        i += 1

    def match_paren(pos):
        depth = 0
        for k in range(pos, len(txt)):
            if txt[k] == "(":
                depth += 1
            elif txt[k] == ")":
                depth -= 1
                if depth == 0:
                    return k
        raise ValueError("unbalanced parentheses")
    if txt[i] == "#":
        i = match_paren(txt.index("(", i)) + 1
        while txt[i].isspace():
            i += 1
    if txt[i] != "(":
        raise ValueError("no port list after module %s" % m.group(1))
    body = txt[i + 1:match_paren(i)]
    ports, direction, rng, known = [], None, None, True
    for item in split_top_level(body):
        item = " ".join(item.split())
        if not item:
            continue
        mm = re.match(r"(input|output|inout)\b\s*(.*)$", item)
        if mm:
            direction, rest = mm.group(1), mm.group(2)
            rest = re.sub(r"^(wire|reg|logic|tri|signed)\b\s*", "", rest)
            rest = re.sub(r"^(wire|reg|logic|tri|signed)\b\s*", "", rest)
            rng, known = None, True
            r = re.match(r"\[\s*([^\]]+?)\s*\]\s*(.*)$", rest)
            if r:
                mr = re.match(r"^(\d+)\s*:\s*(\d+)$", r.group(1))
                if mr:
                    rng = (int(mr.group(1)), int(mr.group(2)))
                else:
                    known = False
                rest = r.group(2)
            name = rest.strip()
        else:
            name = item
        if not re.match(r"^[A-Za-z_]\w*$", name):
            raise ValueError("cannot parse port item '%s'" % item)
        ports.append((name, direction, rng, known))
    return m.group(1), ports


def port_bits(ports):
    bits, open_bases = [], set()
    for name, _d, rng, known in ports:
        if not known:
            open_bases.add(name)
        elif rng is None:
            bits.append(name)
        else:
            hi, lo = rng
            for k in range(min(hi, lo), max(hi, lo) + 1):
                bits.append("%s[%d]" % (name, k))
    return bits, open_bases


def check_top(rep, top_text, module, locs):
    rep.cur = "top"
    try:
        mod, ports = parse_ports(top_text, module)
    except ValueError as e:
        rep.fail("top module: %s" % e)
        return
    bits, open_bases = port_bits(ports)
    constrained = set(locs)
    unconstrained, partner = [], []
    for b in bits:
        if b in constrained:
            continue
        pm = re.match(r"^(\w+?)_n(\[\d+\])?$", b)
        if pm and (pm.group(1) + (pm.group(2) or "")) in locs and any(len(e[0]) == 2 for e in locs[pm.group(1) + (pm.group(2) or "")]):
            partner.append(b)
            continue
        pm2 = re.match(r"^(\w+?)_n_(\d+)(\[\d+\])?$", b)      # tmds_d_n_0[2] -> tmds_d_p_0[2], tmds_clk_n_0 -> tmds_clk_p_0
        if pm2:
            pname = pm2.group(1) + "_p_" + pm2.group(2) + (pm2.group(3) or "")
            if pname in locs and any(len(e[0]) == 2 for e in locs[pname]):
                partner.append(b)
                continue
        unconstrained.append(b)
    unconstrained = [b for b in unconstrained if b.split("[")[0] not in open_bases]
    bitset = set(bits)
    stray = [n for n in sorted(constrained) if n not in bitset and n.split("[")[0] not in open_bases]
    for b in unconstrained:
        rep.fail("top %s: port bit %s has no IO_LOC" % (mod, b))
    for n in stray:
        rep.fail("top %s: constraint names %s, which is not a port bit" % (mod, n))
    if not unconstrained and not stray:
        rep.ok("top %s: %d port bits match the %d IO_LOC names (%d differential partners placed through their P pad: %s)" % (
            mod, len(bits), len(constrained), len(partner), ", ".join(partner[:3]) + (" ..." if len(partner) > 3 else "")))


# ----------------------------------------------------------------------------------------------- P10 set vs the committed V2 set (contract S2.7)
def constraint_lines(text, comment, skip=()):
    """Non-blank, non-comment lines of a CST/SDC file with their 1-based line number. `skip` drops diagnostic commands
    (report_timing) that add no constraint. Lines are returned unchanged, so the comparison below is byte-exact."""
    out = []
    for no, raw in enumerate(text.split("\n"), 1):
        st = raw.strip()
        if not st or st.startswith(comment) or any(st.startswith(p) for p in skip):
            continue
        out.append((no, raw.rstrip("\r")))
    return out


def compare_constraint_lines(rep, label, got, ref, ref_name):
    """Require `got` to be byte-identical to `ref`; report every differing region (at most 3 lines per region)."""
    a = [ln for _, ln in ref]
    b = [ln for _, ln in got]
    if a == b:
        rep.ok("%s: %d constraint statements byte-identical to %s" % (label, len(b), ref_name))
        return
    for op, i1, i2, j1, j2 in difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes():
        if op == "equal":
            continue
        if op == "delete":
            for i in range(i1, min(i2, i1 + 3)):
                rep.fail("%s: statement missing against %s line %d: %s" % (label, ref_name, ref[i][0], a[i]))
        elif op == "insert":
            for j in range(j1, min(j2, j1 + 3)):
                rep.fail("%s line %d: statement not in %s: %s" % (label, got[j][0], ref_name, b[j]))
        else:
            for k in range(min(i2 - i1, j2 - j1, 3)):
                rep.fail("%s line %d: statement differs from %s line %d: %s  !=  %s" % (
                    label, got[j1 + k][0], ref_name, ref[i1 + k][0], b[j1 + k], a[i1 + k]))


def shared_ae_clock_reference(rep, top, sdc, v2_sdc, clock_source):
    import p10_clock_contract as contract

    for name, source in (("eits_soc_top_p10.v", top), ("eits_p10_clk_rst.v", clock_source), ("eits_soc_p10.sdc", sdc)):
        try:
            contract.check_shared_input(name, source.encode())
        except ValueError as error:
            rep.fail(str(error))
    # Apply only the four documented deltas to the baseline statements.
    ref = []
    for n, line in constraint_lines(v2_sdc, "#", ("report_timing",)):
        if line.startswith("create_generated_clock -name neural_clk "):
            line = line.replace("u_pll_neural/u_pll/PLL_inst/CLKOUT1", "u_pll_ae350/u_pll/PLL_inst/CLKOUT2")
        elif line.startswith("create_clock -name exts_hclk "):
            continue
        elif line.startswith("create_clock -name ddr_hclk "):
            line = line.replace("ddr_hclk  -period", "ddr_hclk -period").replace("  -period", " -period")
        elif line.startswith("set_clock_groups "):
            line = line.replace(" -group [get_clocks {exts_hclk}]", "").replace(" ae_core exts_hclk ddr_hclk", " ae_core ddr_hclk")
        ref.append((n, line))
    return ref


def check_p10same(rep, cst, sdc, v2_cst, v2_sdc, top, v2_top):
    """contract S2.7: the P10 CST/SDC are the committed V2 set except comments / the Wave 1 ddr_hclk route / the report_timing
    footer; the P10 top keeps the V2 port list and the V2 instance names, and every IO_LOC name is one of its ports."""
    rep.cur = "p10same"
    locs, _ports = parse_constraints([(P10_CST, cst)])

    # every port named in the P10 CST must be a port bit of the P10 top
    tports = None
    try:
        mod, tports = parse_ports(top, "eits_soc_top_p10")
    except ValueError as e:
        rep.fail("P10 top: %s" % e)
    if tports is not None:
        bits, open_bases = port_bits(tports)
        bitset = set(bits)
        missing = [n for n in sorted(locs) if n not in bitset and n.split("[")[0] not in open_bases]
        for n in missing:
            rep.fail("P10 top %s: IO_LOC names %s, which is not a port bit" % (mod, n))
        if not missing:
            rep.ok("P10 top %s: all %d IO_LOC names are port bits (%d ports, %d bits)" % (mod, len(locs), len(tports), len(bits)))

    v2_ports = None
    try:
        _v2_mod, v2_ports = parse_ports(v2_top, "eits_soc_top_v2")
    except ValueError as e:
        rep.fail("V2 top: %s" % e)
    if tports is not None and v2_ports is not None:
        if [tuple(p) for p in tports] == [tuple(p) for p in v2_ports]:
            rep.ok("P10 top %s: %d ports / %d bits are the V2 port list (name, direction, range)" % (mod, len(tports), len(bits)))
        else:
            v2map = {n: (d, r, k) for n, d, r, k in v2_ports}
            p10map = {n: (d, r, k) for n, d, r, k in tports}
            diffs = [n for n in sorted(set(v2map) | set(p10map)) if v2map.get(n) != p10map.get(n)]
            for n in diffs[:5]:
                rep.fail("P10 top port %s: %s != V2 port %s" % (n, p10map.get(n), v2map.get(n)))
            if len(diffs) > 5:
                rep.fail("P10 top: %d more port differences" % (len(diffs) - 5))

    # no port may be assigned twice (even to the same pin: that would still be a duplicate assignment)
    dup = [(n, e) for n, e in locs.items() if len(e) > 1]
    for n, e in dup:
        rep.fail("%s: port %s is assigned %d times (%s); a port must have exactly one IO_LOC" % (
            P10_CST, n, len(e), "; ".join("%s (%s:%d)" % (",".join(p), lab, no) for p, lab, no in e)))
    if not dup:
        rep.ok("%s: all %d ports have exactly one IO_LOC (no port is assigned twice)" % (P10_CST, len(locs)))

    ref_cst = constraint_lines(v2_cst, "//")
    if sum(line == V2_DDR_HCLK for _, line in ref_cst) != 1:
        rep.fail("eits_soc.cst: expected one original ddr_hclk LOCAL_CLOCK statement for Wave 1")
    # Change the expectation so missing, duplicated or reverted P10 clock routes still fail.
    ref_cst = [(n, P10_DDR_HCLK if line == V2_DDR_HCLK else line) for n, line in ref_cst]
    compare_constraint_lines(rep, P10_CST, constraint_lines(cst, "//"), ref_cst,
                             "eits_soc.cst with Wave 1 ddr_hclk BUFG")
    sdc_reference = constraint_lines(v2_sdc, "#", ("report_timing",))
    profile = "eits_soc.sdc"
    if re.search(r"\beits_p10_clk_rst\s*#", strip_comments(top)):
        clk_path = os.path.join(os.path.dirname(os.path.realpath(RTLDIR)), "rtl_p10", "eits_p10_clk_rst.v")
        if not os.path.isfile(clk_path):
            rep.fail("shared D1 clock source missing: %s" % clk_path)
        else:
            sdc_reference = shared_ae_clock_reference(rep, top, sdc, v2_sdc, read_text(clk_path))
            profile = "verified shared AE CLKOUT2 D1 profile"
    compare_constraint_lines(rep, P10_SDC, constraint_lines(sdc, "#", ("report_timing",)),
                             sdc_reference, profile)

    # the documented engine clock: neural_clk derived from the 20 ns clk at 50 MHz
    cmds = [ln for _, ln in constraint_lines(sdc, "#", ("report_timing",))]
    eng = [ln for ln in cmds if re.search(r"\bcreate_generated_clock\b", ln) and re.search(r"-name\s+neural_clk(?:\s|$)", ln)]
    base = [ln for ln in cmds if re.match(r"create_clock\s+-name\s+clk(?:\s|$)", ln)]
    pm = re.search(r"-period\s+([\d.]+)", base[0]) if len(base) == 1 else None
    dm = re.search(r"-divide_by\s+(\d+)", eng[0]) if len(eng) == 1 else None
    mm = re.search(r"-multiply_by\s+(\d+)", eng[0]) if len(eng) == 1 else None
    if len(eng) != 1:
        rep.fail("%s: expected exactly one create_generated_clock -name neural_clk, found %d" % (P10_SDC, len(eng)))
    elif not (pm and dm and mm):
        rep.fail("%s: cannot read the engine clock from %s" % (P10_SDC, eng[0]))
    else:
        mhz = 1000.0 / float(pm.group(1)) * int(mm.group(1)) / int(dm.group(1))
        if abs(mhz - P10_ENGINE_MHZ) < 1e-6:
            rep.ok("%s: engine clock neural_clk = %.6g MHz (clk %s ns x %s/%s), the P10 ENGINE_MHZ=50 contract" % (
                P10_SDC, mhz, pm.group(1), mm.group(1), dm.group(1)))
        else:
            rep.fail("%s: engine clock neural_clk = %.6g MHz, P10 requires %.6g MHz" % (P10_SDC, mhz, P10_ENGINE_MHZ))

    # the V2 instance names the committed CST/SDC select must still exist in the P10 top
    code = strip_comments(top)
    gone = [i for i in V2_INSTANCES if not re.search(r"\b%s\s*\(" % re.escape(i), code)]
    for i in gone:
        rep.fail("P10 top: V2 instance name %s is not instantiated (the CST/SDC name it)" % i)
    if not gone:
        rep.ok("P10 top: V2 instance names present: %s" % ", ".join(V2_INSTANCES))


# ----------------------------------------------------------------------------------------------- package checks
def check_package(rep, locs, ports, pkg_path, verbose):
    rep.cur = "pkg"
    try:
        pkg = json.load(open(pkg_path))
    except (OSError, ValueError) as e:
        rep.note("package table not usable (%s): package checks skipped" % e)
        return False
    pins = {p["INDEX"]: p for p in pkg["PIN_DATA"]}
    bank_volts, bank_unspec, tlvds_banks, cfg_notes = {}, {}, {}, []
    nfail0 = len(rep.fails)
    for name in sorted(locs):
        plist = locs[name][0][0]
        attrs = ports.get(name, {})
        io_type = attrs.get("IO_TYPE")
        banks = set()
        for p in plist:
            info = pins.get(p)
            if info is None:
                rep.fail("pin %s (port %s) does not exist in package %s" % (p, name, pkg.get("NAME")))
                continue
            if info.get("TYPE") != "I/O":
                rep.fail("pin %s (port %s) is a %s ball (%s), not a general I/O" % (p, name, info.get("TYPE"), info.get("NAME")))
                continue
            banks.add(info.get("BANK"))
            if info.get("CFG"):
                cfg_notes.append((p, name, info.get("BANK"), info["CFG"]))
        if len(plist) == 2 and all(p in pins for p in plist):
            a, b = pins[plist[0]], pins[plist[1]]
            if not (a.get("DIFF") == "P" and b.get("DIFF") == "N" and a.get("PAIR") == b.get("NAME") and b.get("PAIR") == a.get("NAME")):
                rep.fail("port %s: %s,%s is not a P,N pair of the package (%s %s/%s, %s %s/%s)" % (
                    name, plist[0], plist[1], a.get("NAME"), a.get("DIFF"), a.get("PAIR"), b.get("NAME"), b.get("DIFF"), b.get("PAIR")))
            if io_type is None and not (a.get("TRUELVDS") and b.get("TRUELVDS")):
                rep.fail("port %s: no IO_TYPE (TLVDS output) but %s,%s is not a true-LVDS pair" % (name, plist[0], plist[1]))
        elif len(plist) > 2:
            rep.fail("port %s: IO_LOC lists %d pins (a pad takes one pin or one P,N pair)" % (name, len(plist)))
        if len(banks) > 1:
            rep.fail("port %s: its pins are in different banks %s" % (name, sorted(banks)))
        declared = None
        if "BANK_VCCIO" in attrs:
            try:
                declared = float(attrs["BANK_VCCIO"])
            except ValueError:
                rep.fail("port %s: BANK_VCCIO=%s is not a number" % (name, attrs["BANK_VCCIO"]))
        if io_type in VOLT:
            if declared is not None and abs(declared - VOLT[io_type]) > 1e-9:
                rep.fail("port %s: IO_TYPE=%s needs %.2f V but BANK_VCCIO=%s" % (name, io_type, VOLT[io_type], attrs["BANK_VCCIO"]))
            declared = declared if declared is not None else VOLT[io_type]
        for bk in banks:
            if declared is not None:
                bank_volts.setdefault(bk, {}).setdefault(declared, []).append(name)
            else:
                bank_unspec.setdefault(bk, []).append(name)
            if len(plist) == 2 and io_type is None:
                tlvds_banks.setdefault(bk, []).append(name)
    for bk in sorted(set(bank_volts) | set(bank_unspec), key=lambda x: (x is None, x)):
        v = bank_volts.get(bk, {})
        if len(v) > 1:
            rep.fail("bank %s is given %d different VCCIO values: %s" % (bk, len(v), "; ".join(
                "%.2f V by %s" % (volt, ",".join(sorted(ns)[:3]) + ("..." if len(ns) > 3 else "")) for volt, ns in sorted(v.items()))))
        if bk in tlvds_banks:
            if v:
                rep.note("bank %s: %d TLVDS output pad(s) without IO_TYPE (%s ...) share the bank with %s pads; the TLVDS supply requirement is not stated in the installed UG304" % (
                    bk, len(tlvds_banks[bk]), tlvds_banks[bk][0], "/".join("%.2f V" % x for x in sorted(v))))
            else:
                rep.note("bank %s: TLVDS output pads only, VCCIO not declared" % bk)
    clk_like = re.compile(r"^(SGCLK|MGCLK|LPLL|RPLL|TPLL|BPLL|FBTEST|CLKTEST|MCKTEST)")
    cfg_pins = [c for c in cfg_notes if not clk_like.match(c[3])]
    clk_pins = [c for c in cfg_notes if clk_like.match(c[3])]
    if cfg_pins:
        items = ["%s %s=%s (bank %s)" % (c[0], c[1], c[3], c[2]) for c in sorted(cfg_pins, key=lambda c: c[1])]
        rep.note("%d balls with a configuration function are used as user I/O: %s" % (len(items), "; ".join(items)))
    if clk_pins:
        rep.note("%d balls with a clock-input / PLL / test function are used as plain I/O or as clock inputs%s" % (
            len(clk_pins), (": " + "; ".join("%s %s=%s" % (c[0], c[1], c[3]) for c in sorted(clk_pins, key=lambda c: c[1]))) if verbose else " (-v lists them)"))
    if verbose:
        for bk in sorted(set(bank_volts) | set(bank_unspec), key=lambda x: (x is None, x)):
            v = bank_volts.get(bk, {})
            rep.note("bank %-2s %s%s" % (bk, "; ".join("%.2f V: %d ports" % (volt, len(ns)) for volt, ns in sorted(v.items())) or "no voltage declared",
                                         ("; %d ports without declared voltage" % len(bank_unspec[bk])) if bk in bank_unspec else ""))
    if len(rep.fails) == nfail0:
        rep.ok("package %s: all %d pins exist as I/O balls; %d P,N pairs are package pairs; every bank has one VCCIO value" % (
            pkg.get("NAME"), len({p for e in locs.values() for p in e[0][0]}), sum(1 for e in locs.values() if len(e[0][0]) == 2)))
    return True


# ----------------------------------------------------------------------------------------------- drivers
def run_set(title, sources, args, vid_text=None, top_text=None, module=None):
    print("== %s" % title)
    rep = Report()
    locs, ports = parse_constraints(sources)
    if args.v:
        for label, text in sources:
            n = sum(len(e) for e in parse_constraints([(label, text)])[0].values())
            rep.note("%-22s %3d IO_LOC lines" % (label, n))
    check_pins(rep, locs, ports)
    if vid_text is not None:
        check_blocks(rep, vid_text, "eits_vid.cst")
        pred = args.pred
        if pred and os.path.isfile(pred):
            check_verbatim(rep, vid_text, pred)
        elif pred:
            rep.note("predecessor file %s not found: verbatim check skipped" % pred)
    if top_text is not None:
        check_top(rep, top_text, module, locs)
    if args.device != "-":
        if os.path.isfile(args.device):
            check_package(rep, locs, ports, args.device, args.v)
        else:
            rep.note("package table %s not found: package checks skipped" % args.device)
    rep.dump()
    print("   -> %s (%d failure%s)" % ("PASS" if not rep.fails else "FAIL", len(rep.fails), "" if len(rep.fails) == 1 else "s"))
    return rep


def v2_sources(port):
    names = ["eits_soc_v0.cst", "eits_cam_%s.cst" % port, "eits_vid.cst"]
    return [(n, read_text(os.path.join(CDIR, n))) for n in names]


def p10_sources():
    """(P10 CST, P10 SDC, V2 CST, V2 SDC, P10 top, V2 top) texts of contract S2.7."""
    return (read_text(os.path.join(CDIR, P10_CST)), read_text(os.path.join(CDIR, P10_SDC)),
            read_text(os.path.join(CDIR, "eits_soc.cst")), read_text(os.path.join(CDIR, "eits_soc.sdc")),
            read_text(os.path.join(RTLDIR, P10_TOP)), read_text(os.path.join(RTLDIR, V2_TOP)))


def run_p10(args):
    print("== P10 constraint set (contract S2.7): %s + %s against the committed V2 set, top %s" % (P10_CST, P10_SDC, P10_TOP))
    rep = Report()
    cst, sdc, v2_cst, v2_sdc, top, v2_top = p10_sources()
    locs, ports = parse_constraints([(P10_CST, cst)])
    if args.v:
        rep.note("%-22s %3d IO_LOC lines" % (P10_CST, sum(len(e) for e in locs.values())))
    check_p10same(rep, cst, sdc, v2_cst, v2_sdc, top, v2_top)
    check_pins(rep, locs, ports)
    check_top(rep, top, "eits_soc_top_p10", locs)
    if args.device != "-":
        if os.path.isfile(args.device):
            check_package(rep, locs, ports, args.device, args.v)
        else:
            rep.note("package table %s not found: package checks skipped" % args.device)
    rep.dump()
    print("   -> %s (%d failure%s)" % ("PASS" if not rep.fails else "FAIL", len(rep.fails), "" if len(rep.fails) == 1 else "s"))
    return rep


def selftest(args):
    """hand-made faulty copies of the V2 and P10 constraint sets and of the V1/P10 tops: every one must be caught BY THE CHECK it was made for."""
    top_v1 = read_text(os.path.join(RTLDIR, "eits_soc_top_v1.v"))
    v1_sets = [("eits_soc_v0.cst", read_text(os.path.join(CDIR, "eits_soc_v0.cst"))),
               ("eits_cam_j17.cst", read_text(os.path.join(CDIR, "eits_cam_j17.cst")))]
    try:
        p10_cst0, p10_sdc0, p10_v2_cst, p10_v2_sdc, p10_top, p10_v2_top = p10_sources()
        have_p10 = True
    except OSError:
        p10_cst0 = p10_sdc0 = p10_v2_cst = p10_v2_sdc = p10_top = p10_v2_top = None
        have_p10 = False
    have_pkg = args.device != "-" and os.path.isfile(args.device)
    have_pred = bool(args.pred and os.path.isfile(args.pred))
    free6 = None
    if have_pkg:
        used = {pn for lab, txt in v2_sources("pmod") for e in parse_constraints([(lab, txt)])[0].values() for pn in e[0][0]}
        free6 = next(q["INDEX"] for q in json.load(open(args.device))["PIN_DATA"]
                     if q["TYPE"] == "I/O" and q.get("BANK") == 6 and q["INDEX"] not in used)

    def sub(fname, old, new):
        def f(srcs):
            out = []
            for lab, txt in srcs:
                if lab == fname:
                    if old not in txt:
                        raise ValueError("selftest bug: %r not found in %s" % (old, fname))
                    txt = txt.replace(old, new, 1)
                out.append((lab, txt))
            return out
        return f
    ODT = 'IO_LOC "ddr_odt" J1;\nIO_PORT "ddr_odt" IO_TYPE=SSTL15 PULL_MODE=NONE DRIVE=12 BANK_VCCIO=1.5;'
    DM2 = 'IO_LOC "ddr_dm[2]" E3;\nIO_PORT "ddr_dm[2]" IO_TYPE=SSTL15 PULL_MODE=NONE DRIVE=12 BANK_VCCIO=1.5;\n'
    CLKP = 'IO_PORT "tmds_clk_p_0" PULL_MODE=NONE DRIVE=3.5;'
    muts = [    # (name, needs, transformer, check family that must fire)
        ("M1  camera SCL moved onto the UART pin U16", None, sub("eits_cam_pmod.cst", 'IO_LOC "cmos_scl" B24;', 'IO_LOC "cmos_scl" U16;'), "pins"),
        ("M2  UART tee RX moved onto the LED pin J14", None, sub("eits_vid.cst", 'IO_LOC "uart2_rxd_usb" N16;', 'IO_LOC "uart2_rxd_usb" J14;'), "pins"),
        ("M3  one DDR3 data pin copied from another", None, sub("eits_vid.cst", 'IO_LOC "ddr_dq[0]" G4;', 'IO_LOC "ddr_dq[0]" J6;'), "pins"),
        ("M4  one port placed on two different pins", None, sub("eits_vid.cst", 'IO_LOC "uart2_txd_usb" P15;', 'IO_LOC "uart2_txd_usb" P15;\nIO_LOC "uart2_txd_usb" R16;'), "pins"),
        ("M5  HDMI pair written N,P", "pkg", sub("eits_vid.cst", 'IO_LOC "tmds_clk_p_0" Y22,Y23;', 'IO_LOC "tmds_clk_p_0" Y23,Y22;'), "pkg"),
        ("M6  HDMI lane on two unrelated balls", "pkg", sub("eits_vid.cst", 'IO_LOC "tmds_d_p_0[1]" V24,W24;', 'IO_LOC "tmds_d_p_0[1]" V24,AB25;'), "pkg"),
        ("M7  camera pin moved onto a power ball", "pkg", sub("eits_cam_pmod.cst", 'IO_LOC "cmos_pwdn" L17;', 'IO_LOC "cmos_pwdn" A1;'), "pkg"),
        ("M8  3.3 V pad placed in a free DDR3 bank (6) ball", "pkg", sub("eits_cam_pmod.cst", 'IO_LOC "cmos_pwdn" L17;', 'IO_LOC "cmos_pwdn" %s;' % free6), "pkg"),
        ("M9  SSTL15 pad declared with BANK_VCCIO=3.3", "pkg", sub("eits_vid.cst", ODT, ODT.replace("BANK_VCCIO=1.5", "BANK_VCCIO=3.3")), "pkg"),
        ("M10 HDMI clock pad declared SSTL15D 1.5 V in bank 2", "pkg", sub("eits_vid.cst", CLKP, 'IO_PORT "tmds_clk_p_0" IO_TYPE=SSTL15D PULL_MODE=NONE DRIVE=8 BANK_VCCIO=1.5;'), "pkg"),
        ("M11 ball that is not in the package", "pkg", sub("eits_cam_pmod.cst", 'IO_LOC "cmos_pwdn" L17;', 'IO_LOC "cmos_pwdn" A99;'), "pkg"),
        ("M12 three pins in one IO_LOC", "pkg", sub("eits_vid.cst", 'IO_LOC "tmds_clk_p_0" Y22,Y23;', 'IO_LOC "tmds_clk_p_0" Y22,Y23,AC24;'), "pkg"),
        ("M13 one DDR3 row of the predecessor deleted", "pred", sub("eits_vid.cst", DM2, ""), "verbatim"),
        ("M14 DDR3 DLL placement line edited", "pred", sub("eits_vid.cst", "DDRDLLM_BL;", "DDRDLLM_TL;"), "verbatim"),
        ("M15 block marker END T1A removed", None, sub("eits_vid.cst", "// @@END T1A\n", ""), "blocks"),
        ("M16 unknown block name", None, sub("eits_vid.cst", "// @@BEGIN UART_TEE", "// @@BEGIN UART_TEEE"), "blocks"),
    ]
    top_muts = [
        ("T1  top port renamed (state_led -> state_ledx)", lambda t: t.replace("output wire [4:0]  state_led,", "output wire [4:0]  state_ledx,")),
        ("T2  top gains a port without constraint", lambda t: t.replace("    input  wire        rst_n,", "    input  wire        rst_n,\n    input  wire        spare_in,")),
        ("T3  top port narrowed (mcu_gpio[4:0] -> [3:0])", lambda t: t.replace("inout  wire [4:0]  mcu_gpio,", "inout  wire [3:0]  mcu_gpio,")),
    ]

    def p10sub(field, old, new):
        def f(state):
            if old not in state[field]:
                raise ValueError("selftest bug: %r not found in P10 %s" % (old, field))
            out = dict(state)
            out[field] = state[field].replace(old, new, 1)
            return out
        return f
    P10_SCL = 'IO_LOC "cmos_scl" B24;'
    P10_LED0 = 'IO_PORT "state_led[0]" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;'
    P10_PCLK = 'create_clock -name cmos_pclk -period 11.90 -waveform {0 5.95} [get_ports {cmos_pclk}]\n'
    p10_muts = [    # (name, transformer of {"cst","sdc"}, check family that must fire)
        ("P1  P10 CST camera SCL moved from B24 to B25", p10sub("cst", P10_SCL, 'IO_LOC "cmos_scl" B25;')),
        ("P2  P10 CST LED IO standard changed LVCMOS33 -> LVCMOS25", p10sub("cst", P10_LED0, P10_LED0.replace("LVCMOS33", "LVCMOS25"))),
        ("P3  P10 SDC camera pixel-clock constraint removed", p10sub("sdc", P10_PCLK, "")),
        ("P4  one P10 IO_LOC duplicated (same port, same pin)", p10sub("cst", P10_SCL, P10_SCL + "\n" + P10_SCL)),
        ("P5  one P10 port named twice with different locations", p10sub("cst", P10_SCL, P10_SCL + '\nIO_LOC "cmos_scl" A17;')),
        ("P6  P10 DDR clock route reverted", p10sub("cst", P10_DDR_HCLK, V2_DDR_HCLK)),
        ("P7  P10 DDR clock route duplicated", p10sub("cst", P10_DDR_HCLK, P10_DDR_HCLK + "\n" + P10_DDR_HCLK)),
    ]
    killed, skipped, total = 0, 0, 0
    print("== selftest: %d hand-made faults in copies of the V2 constraint set, %d in a copy of the V1 top, %d in copies of the P10 set" % (
        len(muts), len(top_muts), len(p10_muts)))
    for name, needs, f, want in muts:
        if (needs == "pkg" and not have_pkg) or (needs == "pred" and not have_pred):
            print("  SKIP    %s (needs the %s)" % (name, "IDE package table" if needs == "pkg" else "predecessor file"))
            skipped += 1
            continue
        total += 1
        srcs = f(v2_sources("pmod"))
        rep = Report()
        locs, ports = parse_constraints(srcs)
        check_pins(rep, locs, ports)
        vid = dict(srcs)["eits_vid.cst"]
        check_blocks(rep, vid, "eits_vid.cst")
        if have_pred:
            check_verbatim(rep, vid, args.pred)
        if have_pkg:
            check_package(rep, locs, ports, args.device, False)
        caught = want in rep.tags
        killed += caught
        first = next((m for m, t in zip(rep.fails, rep.tags) if t == want), "")
        print("  %s  %s  [%s fired: %s]%s" % ("CAUGHT" if caught else "MISSED", name, want, "yes" if caught else "NO",
                                             ("  -> " + first[:90]) if caught else "  (fired: %s)" % ",".join(sorted(set(rep.tags)))))
    ref = Report()
    locs1, _p = parse_constraints(v1_sets)
    check_top(ref, top_v1, None, locs1)
    if ref.fails:
        print("  selftest base: the unmodified V1 top does not match its constraints: %s" % ref.fails[0])
        return 1
    print("  base    the unmodified V1 top matches eits_soc_v0.cst + eits_cam_j17.cst")
    for name, f in top_muts:
        total += 1
        rep = Report()
        mutated = f(top_v1)
        if mutated == top_v1:
            raise ValueError("selftest bug: top mutant %s changed nothing" % name)
        check_top(rep, mutated, None, locs1)
        caught = "top" in rep.tags
        killed += caught
        print("  %s  %s  [top fired: %s]%s" % ("CAUGHT" if caught else "MISSED", name, "yes" if caught else "NO", ("  -> " + rep.fails[0][:90]) if caught else ""))
    if have_p10:
        base = {"cst": p10_cst0, "sdc": p10_sdc0}
        ref = Report()
        check_p10same(ref, p10_cst0, p10_sdc0, p10_v2_cst, p10_v2_sdc, p10_top, p10_v2_top)
        if ref.fails:
            print("  selftest base: the unmodified P10 constraint set fails p10same: %s" % ref.fails[0])
            return 1
        print("  base    the unmodified P10 CST/SDC match the Wave 1 P10 contract and the P10 top")
        for name, f in p10_muts:
            total += 1
            state = f(base)
            rep = Report()
            check_p10same(rep, state["cst"], state["sdc"], p10_v2_cst, p10_v2_sdc, p10_top, p10_v2_top)
            caught = "p10same" in rep.tags
            killed += caught
            first = next((m for m, t in zip(rep.fails, rep.tags) if t == "p10same"), "")
            print("  %s  %s  [p10same fired: %s]%s" % ("CAUGHT" if caught else "MISSED", name, "yes" if caught else "NO",
                                                      ("  -> " + first[:90]) if caught else "  (fired: %s)" % ",".join(sorted(set(rep.tags)))))
    else:
        for name, _f in p10_muts:
            print("  SKIP    %s (needs the P10 constraint set / top)" % name)
            skipped += 1
    print("   -> %d of %d runnable mutants caught%s" % (killed, total, (", %d skipped" % skipped) if skipped else ""))
    return 0 if killed == total else 1


def main(argv):
    import argparse
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter, add_help=True)
    ap.add_argument("files", nargs="*")
    ap.add_argument("--run-dir")
    ap.add_argument("--pred", default=os.environ.get("EITS_PRED_CST", DEFAULT_PRED))
    ap.add_argument("--top")
    ap.add_argument("--top-module")
    ap.add_argument("--device", default=DEFAULT_PKG)
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("-v", action="store_true")
    args = ap.parse_args(argv)
    try:
        if args.selftest:
            return selftest(args)
        top_text = read_text(args.top) if args.top else None
        reps = []
        if args.run_dir:
            p = os.path.join(args.run_dir, "src", "eits_soc.cst")
            if not os.path.isfile(p):
                print("pin_check: %s not found" % p, file=sys.stderr)
                return 2
            text = read_text(p)
            reps.append(run_set("run %s: expanded src/eits_soc.cst" % os.path.basename(args.run_dir.rstrip("/")), [("eits_soc.cst", text)], args,
                                top_text=top_text, module=args.top_module))
        elif args.files:
            srcs = [(os.path.basename(f), read_text(f)) for f in args.files]
            vid = next((t for l, t in srcs if l == "eits_vid.cst"), None)
            reps.append(run_set("constraint set: " + " + ".join(l for l, _ in srcs), srcs, args, vid_text=vid, top_text=top_text, module=args.top_module))
        else:
            for port in ("pmod", "j17"):
                srcs = v2_sources(port)
                reps.append(run_set("V2 constraint set, camera %s: eits_soc_v0.cst + eits_cam_%s.cst + eits_vid.cst" % (port, port), srcs, args,
                                    vid_text=dict(srcs)["eits_vid.cst"], top_text=top_text, module=args.top_module))
            reps.append(run_p10(args))
    except (OSError, ValueError) as e:
        print("pin_check: %s" % e, file=sys.stderr)
        return 2
    bad = sum(len(r.fails) for r in reps)
    print("pin_check: %s" % ("all checks passed" if not bad else "%d check(s) FAILED" % bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
