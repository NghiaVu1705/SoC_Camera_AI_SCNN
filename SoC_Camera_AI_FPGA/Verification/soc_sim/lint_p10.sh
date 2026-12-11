#!/bin/zsh
# lint_p10.sh - Verilator -Wall lint of eits_soc_top_p10 per configuration with the warnings counted PER FILE (P10 contract S8.1(a); modelled on lint_v2.sh).
#
# Usage: lint_p10.sh [OUTDIR] [p10a p10b p10c ...]        (OUTDIR under /tmp or /private/tmp, default /private/tmp/eits_cc/lint_p10_<stamp>; default configurations: all three)
#   p10a = HAS_ENGINE 0, HUB_BYPASS 1, SNAP_AW 13 | p10b = HAS_ENGINE 0, HUB_BYPASS 0, SNAP_AW 13 | p10c = HAS_ENGINE 1, HUB_BYPASS 0, SNAP_AW 4 (product)
# The file closure of each configuration comes from run_p10_top_elab.sh --list (real RTL, the sim models of the V2 testbench as vendor IP stand-ins, scratch shells
# from EITS_P10_SHELLDIR for glue modules that do not exist yet; the summary says how many shells were used). The V2 baseline is the same command on eits_soc_top_v2
# (HAS_ENGINE 0, MIN sequencer, as lint_v2.sh min).
# Gates (exit status 0 iff all hold):
#   1. P10-owned files of this work package (eits_soc_top_p10.v, eits_p10_cam_sub.v, eits_p10_cam_cap.v): 0 UNDRIVEN, MULTIDRIVEN, WIDTH*, PINMISSING; the top 0 warnings of any kind;
#      the two camera copies only the warning types of their originals (PROCASSINIT, plus UNUSEDSIGNAL when SNAP_AW < 13: the upper address bits are unused on purpose).
#   2. Pre-existing files (V2 RTL, sim models) keep their V2 baseline: per file and per type the count equals the count of the V2 run (the 26 WIDTHEXPAND of
#      ddr3_native_model, eits_exts_ahb_slave and vga_timing are the D-18 waiver: they are part of that baseline and are listed, not hidden).
# Informational: the same four-type check for every other eits_p10_*.v file of the closure (glue, register blocks, engine: owned by other work packages), with
#   per-file counts; their violations do not change this script's exit status.
# Output: OUTDIR/lint_<config>.log (full Verilator log), OUTDIR/lint_v2_baseline.log, OUTDIR/lint_summary.txt, last line LINT_P10: PASS|FAIL ...
set -u
HERE=${0:a:h}
V=${HERE:h}
PKG=${V:h}
SRC=${EITS_SRC:-$PKG/src}
MOD=$HERE/models
RTL=$SRC/rtl_soc
OUT=${1:-/private/tmp/eits_cc/lint_p10_$(date -u +%Y%m%dT%H%M%SZ)}
shift 2>/dev/null
case $OUT in /private/tmp/*|/tmp/*) ;; *) echo "lint_p10: OUTDIR must be under /private/tmp or /tmp (got $OUT)"; exit 2 ;; esac
CFGS=($@); (( ${#CFGS} )) || CFGS=(p10a p10b p10c)
mkdir -p "$OUT" || exit 2
SUM=$OUT/lint_summary.txt; : > "$SUM"
say() { print -r -- "$*" | tee -a "$SUM"; }
VL=(verilator --lint-only -Wall -Wno-fatal -Wno-TIMESCALEMOD -Wno-DECLFILENAME)

# ---------------------------------------------------------------- V2 baseline (same models and RTL as lint_v2.sh, MIN sequencer, engine stub)
v2files=($MOD/ae350_stub.v $MOD/ddr3_native_model.v $MOD/ddr3_ip_stub.v $MOD/vfb_behav_model.v $MOD/dvi_tx_stub.v $MOD/tmds_pll_stub.v $MOD/v2_pll_stubs.v $MOD/v2_camera_line_sdp.v)
for f in $RTL/*.v; do
  case ${f:t} in eits_soc_top_v1.v|eits_soc_top.v|eits_neural_pll.v|eits_neural_pll_mod.v|eits_engine_top.v|eits_soc_top_p10.v|eits_p10_*.v) ;; *) v2files+=($f);; esac
done
v2files+=($RTL/cam/cmos_8_16bit.v $RTL/cam/i2c_master_top.v $RTL/cam/i2c_master_byte_ctrl.v $RTL/cam/i2c_master_bit_ctrl.v $RTL/cam/lut_ov5640_rgb565_1280_720.v $RTL/cam/ov5640_cfg.v)
v2files+=($RTL/vid/*.v $RTL/vid/seq_min/*.v $SRC/rtl_bisect/eits_engine_stub.v)
$VL --top-module eits_soc_top_v2 -GHAS_ENGINE=0 -I$RTL/cam $v2files > "$OUT/lint_v2_baseline.log" 2>&1
say "V2 baseline: verilator exit $?, $(grep -c '^%Warning' "$OUT/lint_v2_baseline.log") warnings (eits_soc_top_v2, HAS_ENGINE 0, MIN sequencer)"

# ---------------------------------------------------------------- per-configuration lint
rc_all=0
for CFG in $CFGS; do
  case $CFG in
    p10a) G=(-GHAS_ENGINE=0 -GHUB_BYPASS=1 -GSNAP_AW=13 -GENGINE_MHZ=25);;
    p10b) G=(-GHAS_ENGINE=0 -GHUB_BYPASS=0 -GSNAP_AW=13 -GENGINE_MHZ=25);;
    p10c) G=(-GHAS_ENGINE=1 -GHUB_BYPASS=0 -GSNAP_AW=4  -GENGINE_MHZ=50);;
    *) say "lint_p10: unknown configuration $CFG"; exit 2;;
  esac
  zsh "$HERE/run_p10_top_elab.sh" --list $CFG > "$OUT/files_$CFG.txt" || { say "lint_p10: file closure failed for $CFG"; exit 2; }
  files=(); while IFS=$'\t' read -r tg p; do files+=("$p"); done < "$OUT/files_$CFG.txt"
  nshell=$(grep -c '^S' "$OUT/files_$CFG.txt")
  $VL --top-module eits_soc_top_p10 $G -I$RTL/cam $files > "$OUT/lint_$CFG.log" 2>&1
  vrc=$?
  say "== $CFG: verilator exit $vrc, $(grep -c '^%Warning' "$OUT/lint_$CFG.log") warnings, $(wc -l < "$OUT/files_$CFG.txt") files in the closure, scratch shells: $nshell"
  python3 -B - "$OUT/lint_$CFG.log" "$OUT/lint_v2_baseline.log" "$OUT/files_$CFG.txt" "$CFG" "$SUM" <<'PY'
import collections, re, sys
logf, basef, listf, cfg, sumf = sys.argv[1:6]
def counts(path):
    per = collections.defaultdict(collections.Counter)
    for l in open(path, errors='replace'):
        m = re.match(r'%Warning-([A-Z0-9_]+): (.+?):(\d+):(\d+): ', l)
        if m: per[m.group(2)][m.group(1)] += 1
    return per
cur, base = counts(logf), counts(basef)
tags = {}
for l in open(listf):
    tg, p = l.rstrip("\n").split("\t"); tags[p] = tg
def bn(p): return p.rsplit('/', 1)[-1]
GATE4 = lambda c: sum(n for k, n in c.items() if k in ('UNDRIVEN', 'MULTIDRIVEN', 'PINMISSING') or k.startswith('WIDTH'))
out = []
def emit(s): out.append(s); print(s)
bad = 0
# ---- 1. P10-owned files of this work package
orig = {'eits_p10_cam_cap.v': 'eits_cam_cap.v', 'eits_p10_cam_sub.v': 'eits_cam_sub.v'}
bycur = {bn(p): c for p, c in cur.items()}
bybase = {bn(p): c for p, c in base.items()}
mine = ['eits_soc_top_p10.v', 'eits_p10_cam_sub.v', 'eits_p10_cam_cap.v']
for f in mine:
    c = bycur.get(f, collections.Counter())
    g4 = GATE4(c)
    ok = (g4 == 0)
    if f == 'eits_soc_top_p10.v':
        ok = ok and sum(c.values()) == 0
    else:
        allowed = set(bybase.get(orig[f], {}).keys()) | ({'UNUSEDSIGNAL'} if cfg == 'p10c' else set())
        ok = ok and set(c.keys()) <= allowed
    emit("  P10-OWNED %-22s %s  UNDRIVEN/MULTIDRIVEN/WIDTH*/PINMISSING=%d  all=%s" % (f, "PASS" if ok else "FAIL", g4, dict(c)))
    if not ok: bad += 1
# ---- 2. pre-existing files keep their V2 baseline
pre = {}
for p, c in cur.items():
    f = bn(p)
    if f in ('eits_soc_top_p10.v', 'eits_p10_cam_sub.v', 'eits_p10_cam_cap.v') or f.startswith('eits_p10_') or tags.get(p) == 'S': continue
    pre[f] = c
nd = 0
gone = []
for f in sorted(set(pre) | set(bybase)):
    if f in ('eits_soc_top_v2.v', 'eits_cam_sub.v', 'eits_cam_cap.v'): continue
    if f not in pre:
        if bybase.get(f): gone.append(f)       # warnings of V2 that do not occur here: the module is not instantiated in this configuration (e.g. eits_ddr_h_term) or clean
        continue
    a, b = dict(pre[f]), dict(bybase.get(f, {}))
    # SYNCASYNCNET is reported at the DECLARATION of a reset net: a P10 module that uses an existing reset net (e.g. neural_rst_n) as an asynchronous reset adds
    # one to the count of the pre-existing file without any change in it. It is informational, every other type must equal the V2 baseline.
    a2 = {k: v for k, v in a.items() if k != 'SYNCASYNCNET'}; b2 = {k: v for k, v in b.items() if k != 'SYNCASYNCNET'}
    if a2 != b2:
        nd += 1; emit("  BASELINE DELTA %-34s p10=%s v2=%s" % (f, a, b))
    elif a != b:
        emit("  info: SYNCASYNCNET %-34s p10=%d v2=%d (reset net also used asynchronously by P10 modules; informational)" % (f, a.get('SYNCASYNCNET', 0), b.get('SYNCASYNCNET', 0)))
if gone: emit("  V2 baseline files without warnings in this configuration (module not instantiated here, or clean): %s" % ", ".join(gone))
tot_pre = sum(sum(c.values()) for c in pre.values())
w26 = sum(n for f, c in pre.items() for k, n in c.items() if k == 'WIDTHEXPAND')
emit("  pre-existing files: %d files with warnings, %d warnings, %d WIDTHEXPAND (D-18 waiver files: %s), baseline deltas vs V2: %d" % (len(pre), tot_pre, w26,
     ", ".join("%s %d" % (f, c.get('WIDTHEXPAND', 0)) for f, c in sorted(pre.items()) if c.get('WIDTHEXPAND', 0)), nd))
if nd: bad += 1
# ---- informational: other P10 files of the closure
others = {}
for p, c in cur.items():
    f = bn(p)
    if f.startswith('eits_p10_') and f not in mine and tags.get(p) != 'S': others[f] = c
shell = {bn(p): c for p, c in cur.items() if tags.get(p) == 'S'}
nviol = sum(1 for c in others.values() if GATE4(c))
emit("  other P10 files with warnings (informational, owned by other work packages): %d files, %d with UNDRIVEN/MULTIDRIVEN/WIDTH*/PINMISSING" % (len(others), nviol))
for f, c in sorted(others.items()):
    emit("    %-34s %s%s" % (f, dict(c), "   <-- gate-4 violation" if GATE4(c) else ""))
nsh = sum(1 for t in tags.values() if t == 'S')
emit("  scratch shells in the closure: %d (their warnings are not counted)" % nsh)
open(sumf, 'a').write("\n".join(out) + "\n")
sys.exit(1 if bad else 0)
PY
  r=$?
  (( r != 0 )) && rc_all=1
done
say "LINT_P10: $([[ $rc_all == 0 ]] && echo PASS || echo FAIL) configs=${#CFGS} ($CFGS) outdir=$OUT"
exit $rc_all
