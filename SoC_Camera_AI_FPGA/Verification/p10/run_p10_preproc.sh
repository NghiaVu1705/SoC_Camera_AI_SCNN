#!/bin/zsh
# Independent preprocess DV (Verification Plan VM-03b): regenerates every vector it needs from its own reference
# (p10_preproc_ref.py), builds tb_p10_preproc.v against src/rtl_p10/eits_p10_preprocess.v, runs the shards in
# parallel and prints the merged verdict line LAST.  Nothing is written into the package: all products live below
# <OUTDIR> (create it outside the package).
#
# Usage: run_p10_preproc.sh [--level full|quick] [--jobs N] [--timeout S] [--sim iverilog|verilator] [--seed N]
#                           [--dut FILE] [--plusarg ARG]... <OUTDIR>
#   --level    full (default, about 1.1k jobs) or quick (about 240 jobs, smoke of every section)
#   --jobs N   parallel shards (default 2; the case groups are split by group id, directed tests run in shard 0)
#   --timeout  wall-clock limit of one shard in seconds (default 14400)
#   --sim      iverilog (default, the project reference simulator) or verilator (--binary --timing, much faster)
#   --dut FILE DUT source to simulate (default: <src>/rtl_p10/eits_p10_preprocess.v); use it to check a patched copy
#   --plusarg  extra plusarg handed to every shard, e.g. +ONLY=12 +VERBOSE=1 +WD=4
# Last line: 'TB_P10_PREPROC: PASS checks=<N> errors=0 ...' rc 0; 'TB_P10_PREPROC: FAIL ...' rc 1; BLOCKED rc 3.
set -u
export PYTHONDONTWRITEBYTECODE=1
SELF=${0:a}
HERE=${SELF:h}                              # Verification/p10 (an alias path of the package is kept on purpose)
VER=${HERE:h}
SRC=${EITS_SRC:-${VER:h}/src}
LEVEL=full; JOBS=2; TMO=14400; SIM=iverilog; SEED=20261111; DUT_OVR=""
typeset -a PLUSARGS
PLUSARGS=()
OUT=""
while (( $# )); do
  case $1 in
    --level) LEVEL=${2:?--level needs full|quick}; shift 2 ;;
    --jobs) JOBS=${2:?--jobs needs a number}; shift 2 ;;
    --timeout) TMO=${2:?--timeout needs seconds}; shift 2 ;;
    --sim) SIM=${2:?--sim needs iverilog|verilator}; shift 2 ;;
    --seed) SEED=${2:?--seed needs a number}; shift 2 ;;
    --dut) DUT_OVR=${2:?--dut needs a file}; shift 2 ;;
    --plusarg) PLUSARGS+=(${2:?--plusarg needs an argument}); shift 2 ;;
    -h|--help) sed -n '2,/^set -u/p' "$SELF" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) print -u2 "run_p10_preproc: unknown option $1"; exit 2 ;;
    *) OUT=$1; shift ;;
  esac
done
[[ -n $OUT ]] || { print -u2 "usage: run_p10_preproc.sh [options] <OUTDIR>"; exit 2; }
for a in $PLUSARGS; do [[ $a == +ONLY=* ]] && JOBS=1; done          # a single debug case is never split over shards
[[ $JOBS == <1-> ]] || { print -u2 "run_p10_preproc: --jobs must be a positive integer"; exit 2; }

need() { command -v $1 >/dev/null 2>&1 || { print "BLOCKED: $1 not found in PATH ($2)"; exit 3; } }
need python3 "reference model and vector generator"
case $SIM in
  iverilog) need iverilog "simulator"; need vvp "simulator runtime" ;;
  verilator) need verilator "simulator" ;;
  *) print -u2 "run_p10_preproc: unknown --sim $SIM"; exit 2 ;;
esac
DUT=${DUT_OVR:-$SRC/rtl_p10/eits_p10_preprocess.v}
TB=$HERE/tb_p10_preproc.v
REF=$HERE/p10_preproc_ref.py
for f in $DUT $TB $REF; do [[ -f $f ]] || { print "BLOCKED: missing $f"; exit 3; }; done

# the output directory must be outside the package
mkdir -p "$OUT" || { print -u2 "cannot create $OUT"; exit 2; }
OUTR=${OUT:A}; PKGR=${${VER:h}:A}
if [[ $OUTR == $PKGR || $OUTR == $PKGR/* ]]; then print -u2 "run_p10_preproc: OUTDIR must be outside the package ($PKGR)"; exit 2; fi
VEC=$OUT/vec
mkdir -p "$VEC"
SUMMARY=$OUT/summary.txt
: > "$SUMMARY"
say() { print -r -- "$*" | tee -a "$SUMMARY"; }
t0=$SECONDS
say "DUT: $DUT sha256=$(shasum -a 256 "$DUT" | cut -c1-16)...  TB: $TB  level=$LEVEL jobs=$JOBS sim=$SIM"

# ------------------------------------------------------------------ 1. reference self-test
python3 -B "$REF" selftest > "$OUT/ref_selftest.log" 2>&1; rc=$?
if (( rc == 3 )); then say "BLOCKED: numpy"; cat "$OUT/ref_selftest.log"; exit 3; fi
ref_line=$(grep -E "^PP_REF: (PASS|FAIL)" "$OUT/ref_selftest.log" | tail -1)
say "reference self-test: rc=$rc ${ref_line:-NO_VERDICT} (log $OUT/ref_selftest.log)"
ref_checks=$(print -r -- "$ref_line" | sed -n 's/.*checks=\([0-9]*\).*/\1/p'); ref_checks=${ref_checks:-0}
(( rc == 0 )) || { say "TB_P10_PREPROC: FAIL reference self-test failed (see $OUT/ref_selftest.log)"; exit 1; }

# ------------------------------------------------------------------ 2. vectors
python3 -B "$REF" gen "$VEC" --level "$LEVEL" --seed "$SEED" > "$OUT/gen.log" 2>&1; rc=$?
if (( rc == 3 )); then say "BLOCKED: numpy"; exit 3; fi
say "vector generation: rc=$rc $(tail -1 "$OUT/gen.log") (log $OUT/gen.log)"
(( rc == 0 )) || { say "TB_P10_PREPROC: FAIL vector generation failed"; exit 1; }

# ------------------------------------------------------------------ 3. build
if [[ $SIM == iverilog ]]; then
  iverilog -g2012 -Wall -Wno-timescale -s tb_p10_preproc -o "$OUT/tb_p10_preproc.vvp" "$TB" "$DUT" > "$OUT/compile.log" 2>&1; rc=$?
  say "compile (iverilog): rc=$rc (log $OUT/compile.log)"
  (( rc == 0 )) || { say "TB_P10_PREPROC: FAIL compile error"; exit 1; }
  RUNCMD=(vvp -n "$OUT/tb_p10_preproc.vvp")
else
  ( cd "$OUT" && verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style --top-module tb_p10_preproc \
      --Mdir "$OUT/obj_dir" -o tb_p10_preproc_vl "$TB" "$DUT" ) > "$OUT/compile.log" 2>&1; rc=$?
  say "compile (verilator): rc=$rc (log $OUT/compile.log)"
  (( rc == 0 )) || { say "TB_P10_PREPROC: FAIL compile error"; exit 1; }
  RUNCMD=("$OUT/obj_dir/tb_p10_preproc_vl")
fi

# ------------------------------------------------------------------ 4. shards
typeset -a PIDS
PIDS=()
k=0
while (( k < JOBS )); do
  (
    cd "$OUT"
    if command -v timeout >/dev/null 2>&1; then
      timeout $TMO "${RUNCMD[@]}" +VECDIR="$VEC" +SHARD=$k +NSHARD=$JOBS ${PLUSARGS[@]} > "$OUT/shard_$k.log" 2>&1
    elif command -v gtimeout >/dev/null 2>&1; then
      gtimeout $TMO "${RUNCMD[@]}" +VECDIR="$VEC" +SHARD=$k +NSHARD=$JOBS ${PLUSARGS[@]} > "$OUT/shard_$k.log" 2>&1
    else
      "${RUNCMD[@]}" +VECDIR="$VEC" +SHARD=$k +NSHARD=$JOBS ${PLUSARGS[@]} > "$OUT/shard_$k.log" 2>&1
    fi
    print -r -- $? > "$OUT/shard_$k.rc"
  ) &
  PIDS+=($!)
  k=$((k + 1))
done
for p in $PIDS; do wait $p; done

# ------------------------------------------------------------------ 5. merge
tot_checks=0; tot_err=0; tot_cases=0; tot_cfg=0; tot_notes=0; tot_cyc=0; bad=0
k=0
while (( k < JOBS )); do
  src=$OUT/shard_$k.log; rcv=$(cat "$OUT/shard_$k.rc" 2>/dev/null || print 255)
  line=$(grep -E "^TB_P10_PREPROC: (PASS|FAIL) " "$src" | tail -1)
  say "shard $k: rc=$rcv ${line:-NO_VERDICT}"
  if [[ -z $line ]]; then bad=1; else
    c=$(print -r -- "$line" | sed -n 's/.* checks=\([0-9]*\).*/\1/p');   tot_checks=$((tot_checks + ${c:-0}))
    e=$(print -r -- "$line" | sed -n 's/.* errors=\([0-9]*\).*/\1/p');   tot_err=$((tot_err + ${e:-0}))
    c=$(print -r -- "$line" | sed -n 's/.* cases=\([0-9]*\).*/\1/p');    tot_cases=$((tot_cases + ${c:-0}))
    c=$(print -r -- "$line" | sed -n 's/.* cfg_cases=\([0-9]*\).*/\1/p'); tot_cfg=$((tot_cfg + ${c:-0}))
    c=$(print -r -- "$line" | sed -n 's/.* notes=\([0-9]*\).*/\1/p');    tot_notes=$((tot_notes + ${c:-0}))
    c=$(print -r -- "$line" | sed -n 's/.* cycles=\([0-9]*\).*/\1/p');   tot_cyc=$((tot_cyc + ${c:-0}))
    [[ $line == *"TB_P10_PREPROC: PASS"* && $rcv == 0 ]] || bad=1
  fi
  k=$((k + 1))
done
grep -h "MISMATCH\|FATAL" "$OUT"/shard_*.log 2>/dev/null | head -40 | tee -a "$SUMMARY"
grep -h "TB_P10_PREPROC: MISMATCH" "$OUT"/shard_*.log 2>/dev/null | sed 's/\[case [-0-9]*\] //' | sed 's/[0-9][0-9]* of [0-9][0-9]*/N of M/; s/=[0-9][0-9]*/=N/g; s/(c=.*//' | sort | uniq -c | sort -rn > "$OUT/failures_summary.txt"
if [[ -s "$OUT/failures_summary.txt" ]]; then say "failure classes (count of failing cases per message, see $OUT/failures_summary.txt):"; head -25 "$OUT/failures_summary.txt" | tee -a "$SUMMARY"; fi
cp "$VEC/manifest.txt" "$OUT/manifest.txt" 2>/dev/null; cp "$VEC/cases.lst" "$OUT/cases.lst" 2>/dev/null
grep -h "TB_P10_PREPROC: NOTE" "$OUT"/shard_*.log 2>/dev/null | sed 's/\[case [-0-9]*\] //' | sort | uniq -c | sort -rn > "$OUT/notes_summary.txt"
say "notes (spec-silent observations, never counted as errors): $(wc -l < "$OUT/notes_summary.txt" | tr -d ' ') distinct, see $OUT/notes_summary.txt"
total=$((tot_checks + ref_checks))
elapsed=$((SECONDS - t0))
if (( bad == 0 && tot_err == 0 )); then
  say "TB_P10_PREPROC: PASS checks=$total errors=0 tb_checks=$tot_checks ref_checks=$ref_checks cases=$tot_cases cfg_cases=$tot_cfg notes=$tot_notes cycles=$tot_cyc shards=$JOBS level=$LEVEL sim=$SIM elapsed=${elapsed}s (out=$OUT)"
  exit 0
fi
say "TB_P10_PREPROC: FAIL checks=$total errors=$tot_err tb_checks=$tot_checks ref_checks=$ref_checks cases=$tot_cases cfg_cases=$tot_cfg shards=$JOBS level=$LEVEL sim=$SIM elapsed=${elapsed}s (out=$OUT)"
exit 1
