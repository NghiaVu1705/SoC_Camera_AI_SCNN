#!/bin/zsh
# run_engine_smoke.sh - engine top skeleton regression of eits_engine_top_full (RTL Plan P12-01,
# Verification V0-11 and VI-10): vector generation, lint, testbench.  Nothing is read from or written
# into the package: the vectors are regenerated from the repository generators into <outdir>.
#
# usage: run_engine_smoke.sh <outdir> [--full84] [--only <scenario>] [--stopfail] [--lint-only]
#   <outdir>        empty or reusable scratch directory (use a path without spaces)
#   --full84        after the scenario suite also run the real 84-node program (one job per
#                   model): every node must complete (PASS expected, gating since lane P's DENSE
#                   plan stream is in the parent)
#   --only <name>   run one scenario only: smoke fault chain head0 faults wb idle blind stall
#                   head46 head59 dense spike drain headpat midreset early gate (default: all)
#   --stopfail      stop at the first failed check (mutation runs)
#   --lint-only     run only the lint step and print its verdict (no vectors, no simulation)
#
# steps: gen_p10_program.py -> gen_p10_records.py --check --check-identity-overlay
#        -> gen_engine_vectors.py -> lint (Verilator -Wall, see below) -> iverilog -g2012 -Wall
#        -Wno-timescale from engine.f (= rtl.f) plus the vendor prim_sim.v (the retired sim/DPB.v
#        dropped the BSRAM write byte enables, see RTL Plan section 3.12.5) -> vvp.
# lint:  Verilator --lint-only -Wall over engine.f with the vendor SP/DPB models (extracted from
#        prim_sim.v with the GSR.GSRO reference tied high, because prim_sim.v needs a top-level GSR
#        instance that a lint run does not have).  Gate on the engine file: no warning of any type
#        except the UNOPTFLAT anchors, whose number must not exceed EXPECT_UNOPTFLAT (default 1: the
#        canonical hub / tile controller loop through tc_src_rsp_ready, WAIVER-E1; set 0 once the
#        loop is removed); plus the static wiring check of the F17 join certificate.  Final line
#        "LINT_P10_ENGINE: PASS|FAIL ...".
# env:   GOWIN  Gowin EDA root (default /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE)
#        PYTHON python interpreter (default python3)
#        EXPECT_UNOPTFLAT  allowed number of UNOPTFLAT warnings in the lint (default 1)
# exit:  0 only if every step that was executed passed; the last line printed is the verdict line
#        "TB_P10_ENGINE: ..." of the last simulation (or "LINT_P10_ENGINE: ..." with --lint-only).
#        3 generator/compile failure, 4 BLOCKED (missing tool or vendor model).
set -u
setopt pipefail

HERE=${0:A:h}                       # <fpga>/src/rtl_p10/tools
RTL=${HERE:h}                       # <fpga>/src/rtl_p10
FPGA=${RTL:h:h}                     # <fpga>
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
PYTHON=${PYTHON:-python3}
EXPECT_UNOPTFLAT=${EXPECT_UNOPTFLAT:-1}

OUTARG=""
FULL84=0
LINTONLY=0
STOPFAIL=0
ONLY=""
while (( $# > 0 )); do
  case $1 in
    --full84) FULL84=1 ;;
    --lint-only) LINTONLY=1 ;;
    --stopfail) STOPFAIL=1 ;;
    --only) shift; [[ $# -gt 0 ]] || { echo "run_engine_smoke.sh: --only needs a scenario name" >&2; exit 2; }; ONLY=$1 ;;
    -h|--help) sed -n '2,32p' $0; exit 0 ;;
    -*) echo "run_engine_smoke.sh: unknown option $1" >&2; exit 2 ;;
    *) if [[ -z $OUTARG ]]; then OUTARG=$1; else echo "run_engine_smoke.sh: more than one <outdir>" >&2; exit 2; fi ;;
  esac
  shift
done
[[ -n $OUTARG ]] || { echo "usage: run_engine_smoke.sh <outdir> [--full84] [--only <scenario>] [--stopfail] [--lint-only]" >&2; exit 2; }

for tool in iverilog vvp verilator $PYTHON; do
  command -v $tool > /dev/null || { echo "BLOCKED: $tool not found"; exit 4; }
done
PRIM=$GOWIN/simlib/gw5a/prim_sim.v
[[ -r $PRIM ]] || { echo "BLOCKED: vendor BSRAM simulation model $PRIM not readable"; exit 4; }

OUT=${OUTARG:A}
if [[ $OUT == *[[:space:]]* ]]; then
  echo "run_engine_smoke.sh: <outdir> must not contain spaces ($OUT); use a path such as /tmp/eits_engine_smoke" >&2
  exit 2
fi
mkdir -p $OUT || exit 3
VEC=$OUT/vec
mkdir -p $VEC
# the package path contains spaces: every tool sees it through this alias
ln -sfn "$FPGA" $OUT/pkg
P=$OUT/pkg
echo "engine smoke: out=$OUT package=$FPGA"

# engine.f is an alias of rtl.f ('-f rtl.f'): expand nested -f lines
FILES=()
read_list() {
  local lst=$1 f
  while read -r f; do
    [[ -z $f || $f == \#* ]] && continue
    if [[ $f == -f\ * ]]; then read_list $P/src/rtl_p10/${f#-f }; continue; fi
    [[ $f == sim/DPB.v ]] && continue      # retired model (ignored byte enables), never compiled
    FILES+=($P/src/rtl_p10/$f)
  done < $lst
}
read_list $P/src/rtl_p10/engine.f

# ---------------------------------------------------------------- lint
LINT_RC=0
run_lint() {
  mkdir -p $OUT/lint
  awk '/^module (SP|DPB|SDPB)[ (]/{f=1} f{print} /^endmodule/{f=0}' $PRIM | sed 's/GSR\.GSRO/1'"'"'b1/g' > $OUT/lint/bsram_models.v
  verilator --lint-only -Wall -Wno-fatal -Wno-TIMESCALEMOD -Wno-IEEEMAYDEPRECATE --top-module eits_engine_top_full \
      $FILES $OUT/lint/bsram_models.v > $OUT/lint/verilator.log 2>&1
  local vrc=$?
  EXPECT_UNOPTFLAT=$EXPECT_UNOPTFLAT $PYTHON -B - $OUT/lint/verilator.log $vrc $RTL/eits_engine_top_full.v <<'PYEOF'
import collections, os, re, sys
log, vrc, eng = sys.argv[1], int(sys.argv[2]), sys.argv[3]
txt = open(log).read()
pat = re.compile(r'^%(Warning|Error)-([A-Z0-9_]+): ([^:]+):(\d+):(\d+): (.*)$', re.M)
mine, other, anchors, errs = collections.Counter(), collections.Counter(), [], 0
for m in pat.finditer(txt):
    typ, f = m.group(2), os.path.basename(m.group(3))
    if m.group(1) == "Error":
        errs += 1
    if typ == "UNOPTFLAT":
        sig = re.search(r"'([^']+)'", m.group(6))
        anchors.append("%s:%s %s" % (f, m.group(4), sig.group(1) if sig else "?"))
    elif f == "eits_engine_top_full.v":
        mine[typ] += 1
    else:
        other[(typ, f)] += 1
expect = int(os.environ.get("EXPECT_UNOPTFLAT", "1"))
src = open(eng).read()
join_conn = len(re.findall(r"\.conv_join_drained\(tc_conv_join_drained\)", src))
# static wiring of the fault collector: every collector input net (cf_*) is assigned from its source net and the
# numeric domain's coherence outputs reach their nets (simulation cannot prove the wiring of the two coherence
# sources: their nets feed back into the child, so forcing them also raises the child's other fault outputs)
CF = [("cf_rl", "rl_fault"), ("cf_hub", "hub_fault"), ("cf_par", "par_fault"), ("cf_os", "os_fault"),
      ("cf_od", "od_fault"), ("cf_tc_w", "tc_obs_W"), ("cf_tc_o", "tc_obs_O"), ("cf_nd_rq", "nd_rq_fault"),
      ("cf_nd_rq_coh", "nd_rq_coh_fault"), ("cf_nd_mac_coh", "nd_mac_coherence_fault"),
      ("cf_nd_own_w", "nd_owner_obs_W"), ("cf_nd_own_o", "nd_owner_obs_O"), ("cf_nd_rq_w", "nd_rq_obs_W"),
      ("cf_nd_rq_o", "nd_rq_obs_O")]
cf_bad = [c for c, srcnet in CF if not re.search(r"\b%s\s*=\s*%s\s*[,;]" % (c, srcnet), src)]
inst_bad = [t for t in (r"\.rq_coherence_fault\(nd_rq_coh_fault\)", r"\.mac_coherence_fault\(nd_mac_coherence_fault\)")
            if not re.search(t, src)]
nd_terms = re.search(r"assign nd_fault\s*=([^;]*);", src)
nd_missing = [c for c, _ in CF if c.startswith("cf_nd_") and (not nd_terms or c not in nd_terms.group(1))]
src_terms = re.search(r"wire fault_src_w\s*=([^;]*);", src)
# Support both direct fault_src_w terms and 1-cycle local pipeline registers (*_fault_pipe_q <= <term>)
PIPE_MAP = {
    "cf_hub": "hub_fault_pipe_q",
    "cf_os": "os_fault_pipe_q",
    "cf_tc_w": "tc_fault_pipe_q",
    "cf_tc_o": "tc_fault_pipe_q",
    "nd_fault": "nd_fault_pipe_q",
}
def _fault_wired(term):
    if not src_terms:
        return False
    rhs = src_terms.group(1)
    if re.search(r"\b%s\b" % re.escape(term), rhs):
        return True
    p = PIPE_MAP.get(term)
    if not p or not re.search(r"\b%s\b" % re.escape(p), rhs):
        return False
    return any(re.search(r"\b%s\b" % re.escape(term), m.group(1))
               for m in re.finditer(r"\b%s\s*<=([^;]*);" % re.escape(p), src))
src_missing = [c for c in ("cf_rl", "cf_hub", "cf_par", "cf_os", "cf_od", "cf_tc_w", "cf_tc_o", "nd_fault", "mem_wr_rsp_error")
               if not _fault_wired(c)]
print("lint: Verilator rc=%d, %d error(s); engine file warnings by type: %s" % (vrc, errs, dict(mine) if mine else "none"))
print("lint: UNOPTFLAT %d (allowed %d): %s" % (len(anchors), expect, "; ".join(anchors) if anchors else "none"))
for (typ, f), n in sorted(other.items()):
    if typ in ("PINMISSING", "PINCONNECTEMPTY", "UNDRIVEN", "MULTIDRIVEN"):
        print("lint: informational, outside the engine file: %s %s %d" % (typ, f, n))
print("lint: F17 static wiring: .conv_join_drained(tc_conv_join_drained) appears %d times (tile controller output + numeric domain input = 2)" % join_conn)
print("lint: collector static wiring: cf_* assignments wrong/missing=%s, numeric-domain output connections missing=%s, "
      "nd_fault terms missing=%s, fault_src terms missing=%s" % (cf_bad or "none", inst_bad or "none", nd_missing or "none", src_missing or "none"))
ok = (vrc == 0 and errs == 0 and not mine and len(anchors) <= expect and join_conn == 2 and
      not cf_bad and not inst_bad and not nd_missing and not src_missing)
print("LINT_P10_ENGINE: %s engine_file_warnings=%d unoptflat=%d/%d" %
      ("PASS" if ok else "FAIL", sum(mine.values()), len(anchors), expect))
sys.exit(0 if ok else 1)
PYEOF
  LINT_RC=$?
}

mkdir -p $OUT/lint
if (( LINTONLY )); then
  run_lint > $OUT/lint/summary.log 2>&1
  cat $OUT/lint/summary.log
  exit $LINT_RC
fi

# ---------------------------------------------------------------- vectors
{
  $PYTHON -B $P/firmware/target/ae350_smoke/tools/gen_p10_program.py --repo-root $P \
      --out $VEC/program.bundle --map $VEC/program.map.json &&
  $PYTHON -B $P/src/rtl_p10/tools/gen_p10_records.py --repo-root $P \
      --program-bundle $VEC/program.bundle --out $VEC/records.bundle --map $VEC/records.map.json \
      --check --check-identity-overlay &&
  $PYTHON -B $P/src/rtl_p10/tools/gen_engine_vectors.py \
      --program-bundle $VEC/program.bundle --records-bundle $VEC/records.bundle --out $VEC
} > $OUT/gen.log 2>&1
GEN_RC=$?
tail -3 $OUT/gen.log
if (( GEN_RC != 0 )); then echo "FAIL: vector generation (see $OUT/gen.log)"; exit 3; fi
shasum -a 256 $VEC/program.bundle $VEC/records.bundle | sed 's|'$VEC'/||'

# ---------------------------------------------------------------- lint
run_lint > $OUT/lint/summary.log 2>&1
cat $OUT/lint/summary.log
RC=0
(( LINT_RC != 0 )) && RC=1

# ---------------------------------------------------------------- build
TBFILES=($FILES $PRIM $P/src/rtl_p10/tb/tb_eits_p10_engine.v)
iverilog -g2012 -Wall -Wno-timescale -s tb_eits_p10_engine -o $OUT/engine_smoke.vvp $TBFILES > $OUT/compile.log 2>&1
COMPILE_RC=$?
NWARN=$(grep -c 'warning:' $OUT/compile.log)
NWARN_P10=$(grep 'warning:' $OUT/compile.log | grep -v 'prim_sim.v' | grep -vc 'rtl_canonical')
echo "iverilog rc=$COMPILE_RC warnings=$NWARN (outside vendor model and canonical files: $NWARN_P10) log=$OUT/compile.log"
if (( COMPILE_RC != 0 )); then tail -20 $OUT/compile.log; echo "FAIL: compile"; exit 3; fi

# ---------------------------------------------------------------- run
PLUS=()
(( STOPFAIL )) && PLUS+=(+STOPFAIL)
[[ -n $ONLY ]] && PLUS+=(+ONLY=$ONLY)
LAST=$OUT/run_smoke.log
( cd $OUT && vvp -n engine_smoke.vvp +VECDIR=$VEC $PLUS ) > $LAST 2>&1
R=$?
(( R != 0 )) && RC=1
grep -E '^(SCEN|INFO|FAIL|DRAIN|HEAD|PIXEL|PATTERN|PERF|COV)' $LAST | grep -v '^SCEN .*:.*checks=' | head -80
grep -E '^SCEN .*checks=' $LAST

if (( FULL84 )); then
  LAST=$OUT/run_full84.log
  ( cd $OUT && vvp -n engine_smoke.vvp +VECDIR=$VEC +FULL84 $PLUS ) > $LAST 2>&1
  R=$?
  (( R != 0 )) && RC=1
  echo "---- 84-node program (one job per model) ----"
  grep -E '^(SCEN|FULL84|FAIL|PERF)' $LAST
fi

echo "log: $LAST"
VERDICT=$(grep '^TB_P10_ENGINE:' $LAST | tail -1)
[[ -n $VERDICT ]] || VERDICT="TB_P10_ENGINE: FAIL no verdict line in $LAST"
echo $VERDICT
exit $RC
