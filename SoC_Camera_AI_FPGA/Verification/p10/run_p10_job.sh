#!/bin/zsh
# Runner of the independent CSR / sequencer job testbench (Verification Plan VM-01b, DV lane C).
#
#   run_p10_job.sh [options] <OUTDIR>
#
# Builds tb_p10_job.v with  iverilog -g2012 -Wall -Wno-timescale  from eits_p10_sequencer.v + eits_p10_csr.v +
# eits_p10_prog_store.v + eits_p10_crc8_120.v, regenerates the scripts with p10_job_ref.py (fixed seed), generates the
# real 84-node bundle with firmware/target/ae350_smoke/tools/gen_p10_program.py --hex-dir (into <OUTDIR>/bundle), runs
# the testbench and prints the TB verdict line LAST.  Exit status: 0 = PASS, 1 = FAIL / no verdict, 2 = usage,
# 3 = BLOCKED (a required tool or input is missing).  Nothing is written outside <OUTDIR>.
#
# Options
#   --rtl DIR          directory with the four RTL files (default: <package>/src/rtl_p10)
#   --extra FILE       extra Verilog source compiled with the DUT (repeatable; e.g. a port-level mutation wrapper)
#   --define NAME      iverilog -D macro (repeatable)
#   --seed N           seed of the script generator (default 1)
#   --random-jobs M    jobs of the random suite (default 220)
#   --no-bundle        do not run the real-bundle suite (the TB still runs; the verdict line is unchanged but a NOTE is
#                      printed and the run is NOT a complete VM-01b run)
#   --no-directed      skip the Verilog directed tests (+NODIRECTED)
#   --suites LIST      comma separated subset of entry,fault,random,bundle (default all)
#   --plusarg ARG      extra plusarg for vvp (repeatable)
set -u
HERE=${0:A:h}
PKG=${HERE:h:h}
RTL=$PKG/src/rtl_p10
GEN=$PKG/firmware/target/ae350_smoke/tools/gen_p10_program.py
REF=$HERE/p10_job_ref.py
SEED=1
NJOBS=220
BUNDLE=1
DIRECTED=1
SUITES=entry,fault,random,bundle
typeset -a EXTRA PLUS DEFS
EXTRA=()
PLUS=()
DEFS=()
OUT=""
while [[ $# -gt 0 ]]; do
  case $1 in
    --rtl) RTL=$2; shift 2 ;;
    --extra) EXTRA+=("$2"); shift 2 ;;
    --define) DEFS+=("-D$2"); shift 2 ;;
    --seed) SEED=$2; shift 2 ;;
    --random-jobs) NJOBS=$2; shift 2 ;;
    --no-bundle) BUNDLE=0; shift ;;
    --no-directed) DIRECTED=0; shift ;;
    --suites) SUITES=$2; shift 2 ;;
    --plusarg) PLUS+=("$2"); shift 2 ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
    -*) echo "run_p10_job.sh: unknown option $1" >&2; exit 2 ;;
    *) OUT=$1; shift ;;
  esac
done
[[ -n $OUT ]] || { echo "usage: run_p10_job.sh [options] <OUTDIR>" >&2; exit 2; }
for t in iverilog vvp python3; do
  command -v $t > /dev/null || { echo "BLOCKED: $t not found"; echo "TB_P10_JOB: BLOCKED (missing tool $t)"; exit 3; }
done
for f in eits_p10_sequencer.v eits_p10_csr.v eits_p10_prog_store.v eits_p10_crc8_120.v; do
  [[ -r $RTL/$f ]] || { echo "BLOCKED: $RTL/$f not readable"; echo "TB_P10_JOB: BLOCKED (missing $f)"; exit 3; }
done
mkdir -p "$OUT/vec" "$OUT/bundle" || exit 2
OUT=${OUT:A}
: > "$OUT/summary.txt"
say() { echo "$@" | tee -a "$OUT/summary.txt"; }

say "run_p10_job: out=$OUT rtl=$RTL seed=$SEED random-jobs=$NJOBS suites=$SUITES"
HEXARG=()
if [[ $SUITES == *bundle* && $BUNDLE -eq 1 ]]; then
  if [[ -r $GEN ]]; then
    python3 -B "$GEN" --repo-root "$PKG" --out "$OUT/bundle/p10.bin" --map "$OUT/bundle/map.json" \
        --hex-dir "$OUT/bundle/hex" > "$OUT/bundle/gen.log" 2>&1
    rcg=$?
    if [[ $rcg -ne 0 || ! -r $OUT/bundle/hex/desc.hex ]]; then
      say "bundle: gen_p10_program.py FAILED rc=$rcg (log $OUT/bundle/gen.log)"
      echo "TB_P10_JOB: BLOCKED (bundle generator failed; use --no-bundle to waive explicitly)"
      exit 3
    fi
    say "bundle: $(grep -E 'P10-PROGRAM: (wrote|PASS)' "$OUT/bundle/gen.log" | tr '\n' ' ')"
    HEXARG=(--bundle-hex-dir "$OUT/bundle/hex")
  else
    say "bundle: generator $GEN not found"
    echo "TB_P10_JOB: BLOCKED (bundle generator missing; use --no-bundle to waive explicitly)"
    exit 3
  fi
else
  say "NOTE: real-bundle suite NOT run (--no-bundle or not selected): this is not a complete VM-01b run"
fi

python3 -B "$REF" selftest "${HEXARG[@]}" > "$OUT/ref_selftest.log" 2>&1
rcs=$?
say "reference model selftest: $(tail -1 "$OUT/ref_selftest.log") (rc=$rcs)"
[[ $rcs -eq 0 ]] || { echo "TB_P10_JOB: FAIL (reference model selftest failed, see $OUT/ref_selftest.log)"; exit 1; }

python3 -B "$REF" gen --out "$OUT/vec" --seed $SEED --random-jobs $NJOBS "${HEXARG[@]}" > "$OUT/gen.log" 2>&1
rcg=$?
[[ $rcg -eq 0 ]] || { say "script generation FAILED rc=$rcg (see $OUT/gen.log)"; echo "TB_P10_JOB: FAIL (script generation failed)"; exit 1; }
cat "$OUT/gen.log" | while read -r l; do say "  $l"; done

iverilog -g2012 -Wall -Wno-timescale "${DEFS[@]}" -s tb_p10_job -o "$OUT/tb_p10_job.vvp" "$HERE/tb_p10_job.v" \
    "$RTL/eits_p10_sequencer.v" "$RTL/eits_p10_csr.v" "$RTL/eits_p10_prog_store.v" "$RTL/eits_p10_crc8_120.v" \
    "${EXTRA[@]}" > "$OUT/compile.log" 2>&1
rcc=$?
if [[ $rcc -ne 0 ]]; then
  say "COMPILE_FAIL rc=$rcc (log $OUT/compile.log)"
  echo "TB_P10_JOB: FAIL (compile error)"
  exit 1
fi
say "compile: ok ($(grep -c -i warning "$OUT/compile.log") warning line(s) in $OUT/compile.log)"

typeset -a ARGS
ARGS=()
i=0
for s in ${(s:,:)SUITES}; do
  [[ $s == bundle && ( $BUNDLE -eq 0 ) ]] && continue
  ARGS+=("+SUITE$i=$OUT/vec/$s")
  i=$((i+1))
done
[[ $DIRECTED -eq 1 ]] || ARGS+=("+NODIRECTED")
[[ $SUITES == *bundle* && $BUNDLE -eq 1 ]] && ARGS+=("+BUNDLE=$OUT/bundle/hex")
ARGS+=("${PLUS[@]}")
( cd "$OUT" && vvp -n tb_p10_job.vvp "${ARGS[@]}" ) > "$OUT/run.log" 2>&1
rcr=$?
say "run: vvp rc=$rcr (log $OUT/run.log)"
say "$(grep -c 'MISMATCH' "$OUT/run.log") MISMATCH line(s), $(grep -c 'WARN ' "$OUT/run.log") WARN line(s), $(grep -c 'OBSERVE' "$OUT/run.log") OBSERVE line(s)"
grep -E 'TB_P10_JOB: +[A-Z/ ]+ .*checks=' "$OUT/run.log" | sed 's/^/  /' | tee -a "$OUT/summary.txt"
verdict=$(grep -E '^TB_P10_JOB: (PASS|FAIL)' "$OUT/run.log" | tail -1)
echo "$verdict" >> "$OUT/summary.txt"
if [[ -z $verdict ]]; then
  echo "TB_P10_JOB: FAIL (no verdict line; see $OUT/run.log)"
  exit 1
fi
echo "$verdict"
[[ $verdict == *PASS* && $rcr -eq 0 ]] && exit 0
exit 1
