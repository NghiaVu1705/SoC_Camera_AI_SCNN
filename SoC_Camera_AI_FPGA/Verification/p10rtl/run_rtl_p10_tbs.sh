#!/bin/zsh
# Reproducible runner of the RTL-lane P10 testbenches (src/rtl_p10/tb) - Verification Plan V0-09, V0-11, VR-07,
# RTL Plan P11-12.  Nothing is written into the source tree: every product (vectors, vvp images, logs, lint
# reports, summary) lives below <OUTDIR>, which must be outside the package.
#
# Usage: run_rtl_p10_tbs.sh [options] <OUTDIR> [tb-name ...]
#   tb-name       run only the named TBs (full name, or the short form: csr, preprocess, ...); "engine" selects the
#                 engine smoke.  Default: every tb/tb_*.v found + engine smoke + rtl.f elaboration check.
#   --src DIR     source tree holding rtl_canonical/ and rtl_p10/ (read-only; default $EITS_SRC, else <this
#                 package>/src).  The vector generators are taken from the same tree (repo root = DIR/..).
#   --listed-only run only the TBs listed in rtl_p10/tb.f (default: also TBs found in tb/ but not listed)
#   --no-gen      do not regenerate the vectors (reuse <OUTDIR>/rec and <OUTDIR>/vec).  With explicit tb-names
#                 that read no vector plusarg the generators are skipped automatically.
#   --full-list   compile every rtl.f file for every TB (default: only the dependency closure of the TB)
#   --lint        also run Verilator -Wall --lint-only per P10 module (closure) -> <OUTDIR>/lint, with the
#                 per-type warning table (UNDRIVEN MULTIDRIVEN WIDTH PINMISSING UNOPTFLAT UNUSEDSIGNAL ...)
#   --lint-only   lint phase only (= --lint --no-tb)
#   --lint-strict with --lint: fail when a P10-owned UNDRIVEN/MULTIDRIVEN/WIDTH*/PINMISSING/UNOPTFLAT exists
#   --no-tb       skip the TB phase
#   --compare F   diff the TB check counts against an earlier summary F (this runner's summary.txt or the
#                 Documents/.../rtl_p10_tb/summary.txt evidence); a decrease or a missing TB is a failure
#   -j, --jobs N  parallel compile+run jobs (default 4)
#   --timeout S   wall-clock limit of one TB simulation (default 1800)
#   --engine-timeout S   limit for tools/run_engine_smoke.sh (default 3600)
#   --lib FILE    extra Verilog library file, pulled in only when one of its modules is instantiated (repeatable)
#   --plusarg A   extra plusarg handed to every TB (repeatable, e.g. +GOLDEN=/path)
#   --strict      a SKIP (e.g. engine smoke script absent) and any RTL/TB file present in the tree but not listed in
#                 rtl.f/tb.f count as failure
#   --list        list the RTL/TB inventory of --src and exit
#   --selftest    prove the classifier on synthetic TBs (PASS/FAIL/TIMEOUT/...) in <OUTDIR>; no package files used
#   -h, --help    this text
#
# Conventions handed to every TB (vvp plusargs, all absolute paths below <OUTDIR>):
#   +HEXDIR=<OUTDIR>/rec/hex   gen_p10_records.py --hex-dir output (bundle.hex256, exp_*.hex)
#   +SRCDIR=<OUTDIR>/vec       gen_preprocess_vectors.py --out output (src_frame.hex, exp_*.hex)
#   +RECDIR=<OUTDIR>/rec       program.bundle, records.bundle and their maps
#   +VECDIR=<OUTDIR>/vecdir    merged view (symlinks) of every vector above: bundle.hex256, exp_*.hex, src_frame.hex,
#                              records.bundle and p10_bundle.bin (= program.bundle); a TB that is given one single
#                              directory (tb_eits_p10_conv_parent, tb_eits_p10_job_entry) reads it from here
#                             Author TBs with private fixture layouts receive their own vector directory.
#   +OUTDIR=<OUTDIR>           runner root;  +GOLDEN=$EITS_GOLDEN when that directory exists
# A TB that needs a vector directory must FAIL (non-zero exit) when its plusarg is missing.  Older TBs that still
# declare 'parameter SRCDIR' / '`ifdef HEXDIR' are also fed via -P/-D so that a pristine tree can be replayed.
#
# Engine smoke: <src>/rtl_p10/tools/run_engine_smoke.sh <OUTDIR>/engine is called when it exists (explicit SKIP in the
# summary otherwise).  It runs with cwd=<OUTDIR>/engine and the environment EITS_SRC, EITS_RTLTB_OUT/_REC/_HEXDIR/_VEC/
# _VECDIR (the directories above) and EITS_GOLDEN (golden directory, default location when it exists); it must print a
# '<TAG>: PASS checks=N errors=0' (or FAIL) line and exit non-zero on failure.  Its exit status alone is never trusted.
# Library resolution: a TB gets only the rtl.f files its top module needs (dependency closure; --full-list for all);
# RTL present in rtl_p10/ but not listed in rtl.f is used as a fallback and reported; the rtl.f elaboration check never
# uses it (it fails when the engine top needs such a file), and --strict turns the omission into a failure.
#
# TB classification: tb_*.v with a module that has no ports = testbench; tb_*.v whose modules all have ports = helper
# model (resolved on demand, never run); TBs named in tb_engine.f = engine class (delegated to the engine smoke).
#
# Memory/IP models: BSRAM = $GOWIN/simlib/gw5a/prim_sim.v (added only when SP/DPB/GSR are instantiated);
# Verification/soc_sim/models/{ddr3_native_model,vfb_behav_model}.v likewise on demand.  src/rtl_p10/sim/DPB.v
# (ignores byte enables) is never compiled, whatever rtl.f says.
# Exit status: 0 PASS or PASS_WITH_SKIPS, 1 FAIL, 2 usage error, 3 BLOCKED (missing tool).
set -u
export PYTHONDONTWRITEBYTECODE=1
typeset -a ARGV
ARGV=("$@")
SELF=${0:a}
HERE=${SELF:h}                     # Verification/p10rtl (symlinks of an alias path are kept on purpose)
VER=${HERE:h}                      # Verification
TOOL=$HERE/p10rtl_tool.py
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
PRIM=$GOWIN/simlib/gw5a/prim_sim.v
SRC=${EITS_SRC:-}
OUT=""
typeset -a NAMES PLUSARGS LIBS
NAMES=() PLUSARGS=() LIBS=()
DO_TB=1 DO_GEN=1 DO_LINT=0 LISTED=0 FULL=0 STRICT=0 LINT_STRICT=0 DO_LIST=0 DO_SELF=0
JOBS=4 TMO=1800 ETMO=3600 COMPARE=""

usage() { sed -n '2,/^set -u/p' "$SELF" | sed '$d' | sed 's/^# \{0,1\}//'; }

while (( $# )); do
  case $1 in
    --src) SRC=${2:?--src needs a directory}; shift 2 ;;
    --src=*) SRC=${1#--src=}; shift ;;
    --listed-only) LISTED=1; shift ;;
    --no-gen) DO_GEN=0; shift ;;
    --full-list) FULL=1; shift ;;
    --lint) DO_LINT=1; shift ;;
    --lint-only) DO_LINT=1; DO_TB=0; shift ;;
    --lint-strict) LINT_STRICT=1; DO_LINT=1; shift ;;
    --no-tb) DO_TB=0; shift ;;
    --compare) COMPARE=${2:?--compare needs a summary file}; shift 2 ;;
    --compare=*) COMPARE=${1#--compare=}; shift ;;
    -j|--jobs) JOBS=${2:?--jobs needs a number}; shift 2 ;;
    --timeout) TMO=${2:?--timeout needs seconds}; shift 2 ;;
    --engine-timeout) ETMO=${2:?--engine-timeout needs seconds}; shift 2 ;;
    --lib) LIBS+=(${2:?--lib needs a file}); shift 2 ;;
    --plusarg) PLUSARGS+=(${2:?--plusarg needs an argument}); shift 2 ;;
    --strict) STRICT=1; shift ;;
    --list) DO_LIST=1; shift ;;
    --selftest) DO_SELF=1; shift ;;
    -h|--help) usage; exit 0 ;;
    --) shift; NAMES+=("$@"); break ;;
    -*) print -u2 "run_rtl_p10_tbs: unknown option $1"; usage >&2; exit 2 ;;
    *) if [[ -z $OUT ]]; then OUT=$1; else NAMES+=($1); fi; shift ;;
  esac
done

need() { command -v $1 >/dev/null 2>&1 || { print "BLOCKED: $1 not found in PATH ($2)"; exit 3; } }
need python3 "helper tool and vector generators"
SRC=${SRC:-${VER:h}/src}
SRC=${SRC:a}
if (( ! DO_SELF )) && [[ ! -f $SRC/rtl_p10/rtl.f ]]; then
  print -u2 "run_rtl_p10_tbs: $SRC is not a source tree (no rtl_p10/rtl.f); use --src"; exit 2
fi
ROOT=${SRC:h}                                              # repo root of the tree under test

# P10 camera/ring, IRQ and engine crossing leaves instantiate these SoC
# helpers. Pull them in by dependency, including for --lint-only.
typeset -U LIBS
for helper in snn_reset_sync eits_vid_snap eits_vid_sync1 eits_vid_ddr_mon; do
  lib=$SRC/rtl_soc/vid/$helper.v
  [[ -r $lib ]] && LIBS+=("$lib")
done

if (( DO_LIST )); then
  exec python3 -B $TOOL list --src $SRC
fi

# ------------------------------------------------------------------ output directory guard
if [[ -z $OUT ]]; then print -u2 "run_rtl_p10_tbs: <OUTDIR> is required"; usage >&2; exit 2; fi
if [[ $OUT == *[[:space:]]* ]]; then
  print -u2 "run_rtl_p10_tbs: <OUTDIR> must not contain white space ($OUT)"; exit 2
fi
OUT=${OUT:a}
[[ $OUT == /*/* ]] || { print -u2 "run_rtl_p10_tbs: refusing OUTDIR $OUT (too shallow)"; exit 2; }
typeset -a PROTECT
PROTECT=(${VER:h:h:a} ${VER:h:h:A})
(( DO_SELF )) || PROTECT+=(${SRC:h:a} ${SRC:h:A})
for p in $PROTECT; do
  if [[ $OUT == $p || $OUT == $p/* || ${OUT:A} == $p || ${OUT:A} == $p/* ]]; then
    print -u2 "run_rtl_p10_tbs: OUTDIR $OUT is inside the package/source tree $p; build products must stay outside"
    exit 2
  fi
done
mkdir -p $OUT || exit 2

if (( DO_SELF )); then
  need iverilog "selftest compiles synthetic TBs"; need vvp "selftest runs synthetic TBs"
  python3 -B $TOOL selftest --out $OUT --prim $PRIM
  exit $?
fi

if (( DO_TB )); then need iverilog "RTL/TB compile"; need vvp "RTL/TB simulation"; fi
if (( DO_LINT )); then need verilator "RTL lint"; fi
[[ -f $PRIM ]] || print "NOTE: $PRIM not found: TBs that instantiate SP/DPB/GSR will be reported BLOCKED"

# ------------------------------------------------------------------ what is selected
RUN_ENGINE=0 RUN_RTLF=0
typeset -a TBNAMES
TBNAMES=()
if (( DO_TB )); then
  if (( ${#NAMES} == 0 )); then
    RUN_ENGINE=1; RUN_RTLF=1
  else
    for n in $NAMES; do
      if [[ $n == engine || $n == engine_smoke ]]; then RUN_ENGINE=1; else TBNAMES+=($n); fi
    done
  fi
fi
TBARGS=(--src $SRC --out $OUT --prim $PRIM --models-dir $VER/soc_sim/models --jobs $JOBS --timeout $TMO
        --engine-timeout $ETMO)
(( LISTED )) && TBARGS+=(--listed-only)
(( FULL )) && TBARGS+=(--full-list)
for l in $LIBS; do TBARGS+=(--lib $l); done
for p in $PLUSARGS; do TBARGS+=(--plusarg $p); done

print "run_rtl_p10_tbs: src=$SRC"
print "run_rtl_p10_tbs: out=$OUT"
python3 -B $TOOL clean --out $OUT --what results tb engine rtlf lint gen vecdir summary || exit 2

# ------------------------------------------------------------------ vector generation (repository generators)
GEN_RC=0
gen_step() {   # gen_step <name> <order> <sha-file|-> <command...>
  local name=$1 order=$2 shaf=$3; shift 3
  mkdir -p $OUT/gen
  local log=$OUT/gen/$name.log
  local -a shaarg
  shaarg=()
  [[ $shaf != - ]] && shaarg=(--sha $shaf)
  print -r -- ${(q)@} > $OUT/gen/$name.cmd.txt
  "$@" > $log 2>&1
  local rc=$?
  python3 -B $TOOL gen-record --out $OUT --name $name --rc $rc --log $log --order $order $shaarg
  print "  $name rc=$rc  $(tail -n 1 $log | cut -c1-150)"
  return $rc
}
NEED_VEC=1
if (( DO_TB && DO_GEN && ${#TBNAMES} > 0 && RUN_ENGINE == 0 )); then
  NEED_VEC=$(python3 -B $TOOL needs-vectors --src $SRC $TBNAMES) || exit 2
  [[ $NEED_VEC == yes ]] && NEED_VEC=1 || NEED_VEC=0
fi
if (( DO_TB && DO_GEN && NEED_VEC )); then
  python3 -B $TOOL clean --out $OUT --what rec vec || exit 2
  mkdir -p $OUT/rec $OUT/vec
  print "vector generation (repository generators, $ROOT):"
  PROG_GEN=$ROOT/firmware/target/ae350_smoke/tools/gen_p10_program.py
  REC_GEN=$SRC/rtl_p10/tools/gen_p10_records.py
  PRE_GEN=$SRC/rtl_p10/tools/gen_preprocess_vectors.py
  for g in $PROG_GEN $REC_GEN $PRE_GEN; do
    [[ -f $g ]] || { print "  GEN_FAIL: generator missing: $g"; }
  done
  gen_step gen_p10_program 1 $OUT/rec/program.bundle \
    python3 -B $PROG_GEN --repo-root $ROOT --out $OUT/rec/program.bundle --map $OUT/rec/program.map.json \
      --hex-dir $OUT/rec/hex || GEN_RC=1
  if [[ -s $OUT/rec/program.bundle ]]; then
    gen_step gen_p10_records 2 $OUT/rec/records.bundle \
      python3 -B $REC_GEN --repo-root $ROOT --program-bundle $OUT/rec/program.bundle --out $OUT/rec/records.bundle \
        --map $OUT/rec/records.map.json --hex-dir $OUT/rec/hex --check --check-identity-overlay || GEN_RC=1
  else
    print "  gen_p10_records skipped: no program.bundle"
    print "program.bundle missing" > $OUT/gen/gen_p10_records.log
    python3 -B $TOOL gen-record --out $OUT --name gen_p10_records --rc 99 --log $OUT/gen/gen_p10_records.log --order 2
    GEN_RC=1
  fi
  gen_step gen_preprocess_vectors 3 - \
    python3 -B $PRE_GEN --out $OUT/vec --check-oracle || GEN_RC=1
  if (( ${#NAMES} == 0 || ${#TBNAMES} > 0 )); then
    fixture_args=(--src "$SRC" --fixtures)
    (( LISTED )) && fixture_args+=(--listed-only)
    for p in $PLUSARGS; do fixture_args+=(--plusarg $p); done
    fixtures=$(python3 -B "$TOOL" needs-vectors $fixture_args $TBNAMES) || exit 2
    GEN=$SRC/rtl_p10/tools
    for fixture in ${(z)fixtures}; do
      case $fixture in
        head_writer)
          gen_step tensor_writer_head_vectors 4 - python3 -B "$GEN/tensor_writer_gen.py" \
            --program-bundle "$OUT/rec/program.bundle" --out "$OUT/vec" --cases hw:20261111:40 || GEN_RC=1 ;;
        node_exec)
          gen_step node_exec_vectors 5 - python3 -B "$GEN/node_exec_vectors.py" \
            --repo-root "$ROOT" --program-bundle "$OUT/rec/program.bundle" --out "$OUT/vec" || GEN_RC=1 ;;
        nonconv_exec)
          gen_step nonconv_exec_vectors 6 - python3 -B "$GEN/nonconv_exec_vectors.py" --out "$OUT/vec" || GEN_RC=1 ;;
        source_loader)
          gen_step source_loader_vectors 7 - python3 -B "$GEN/source_loader_vectors.py" \
            --repo-root "$ROOT" --program-bundle "$OUT/rec/program.bundle" --out "$OUT/vec" || GEN_RC=1 ;;
        source_loader_flow)
          gen_step source_loader_flow_vectors 8 - python3 -B "$GEN/source_loader_flow_gen.py" \
            --repo-root "$ROOT" dense "$OUT/vec/source_loader_flow" || GEN_RC=1 ;;
        tensor_writer)
          gen_step tensor_writer_vectors 9 - python3 -B "$GEN/tensor_writer_gen.py" \
            --program-bundle "$OUT/rec/program.bundle" --out "$OUT/vec/tensor_writer" --selfcheck \
            --cases head:helmet:helmet_logits || GEN_RC=1 ;;
        weight_loader)
          gen_step weight_loader_vectors 10 - python3 -B "$GEN/weight_loader_vectors.py" \
            --repo-root "$ROOT" --prog-dir "$OUT/rec" --out "$OUT/vec/weight_loader" || GEN_RC=1 ;;
        regs_map)
          gen_step regs_map_table 11 "$OUT/vec/regs_map/regmap_table.txt" \
            zsh "$GEN/run_regs_tbs.sh" table "$OUT/vec/regs_map" || GEN_RC=1 ;;
      esac
    done
  fi
elif (( DO_TB && DO_GEN )); then
  print "vector generation skipped: the selected TBs read no generated vector (no +HEXDIR/+SRCDIR/... plusarg)"
elif (( DO_TB )); then
  print "vector generation skipped (--no-gen): reusing $OUT/rec and $OUT/vec"
fi

# merged symlink view of all vectors (+VECDIR); built once, before any background job reads it
if (( DO_TB )); then python3 -B $TOOL vecdir --out $OUT; fi

# ------------------------------------------------------------------ engine smoke (background) + rtl.f check + TBs
ENG_PID=""
if (( RUN_ENGINE )); then
  python3 -B $TOOL run-engine $TBARGS > $OUT/engine_smoke.runner.log 2>&1 &
  ENG_PID=$!
elif (( DO_TB )); then
  print "engine smoke: not selected (explicit TB names given)"
fi
if (( RUN_RTLF )); then
  python3 -B $TOOL rtlf $TBARGS
fi
if (( DO_TB && (${#NAMES} == 0 || ${#TBNAMES} > 0) )); then
  python3 -B $TOOL run-tbs $TBARGS $TBNAMES || { rc=$?; (( rc == 2 )) && exit 2; }
fi
if [[ -n $ENG_PID ]]; then
  wait $ENG_PID
  cat $OUT/engine_smoke.runner.log
fi

# ------------------------------------------------------------------ lint
if (( DO_LINT )); then
  print ""
  LARGS=(--src $SRC --out $OUT --prim $PRIM --jobs 6)
  for l in $LIBS; do LARGS+=(--lib $l); done
  (( LINT_STRICT )) && LARGS+=(--strict)
  python3 -B $TOOL lint $LARGS
fi

# ------------------------------------------------------------------ summary + compare
print ""
SARGS=(--out $OUT --src $SRC --prim $PRIM --prim-pin $VER/pins/prim_sim.sha256 --cmdline "${SELF:t} ${ARGV[*]}")
(( STRICT )) && SARGS+=(--strict)
python3 -B $TOOL summary $SARGS
RC=$?
if [[ -n $COMPARE ]]; then
  print ""
  python3 -B $TOOL compare --old $COMPARE --new $OUT/summary.txt || RC=1
fi
(( GEN_RC )) && RC=1
print "run_rtl_p10_tbs: exit $RC (summary $OUT/summary.txt)"
exit $RC
