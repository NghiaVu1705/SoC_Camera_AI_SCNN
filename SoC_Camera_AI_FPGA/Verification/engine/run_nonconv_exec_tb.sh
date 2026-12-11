#!/bin/zsh
# Runner of the INDEPENDENT testbench of eits_p10_nonconv_exec (BLOCK NC, MEAN36 slice; contract S7.1).
#
# Usage: run_nonconv_exec_tb.sh [options] <OUTDIR>
#   <OUTDIR>        scratch/product directory, must be OUTSIDE the package and must not contain spaces; vectors, vvp
#                   images, logs and the summary are written below it.  Nothing is written into the package.
#   --src DIR       source tree holding rtl_canonical/ and rtl_p10/ (default $EITS_SRC, else <this package>/src)
#   --no-golden     the golden directory is absent: run with synthetic stand-ins for the two golden datasets
#                   (the golden check is then reported as BLOCKED in the log, never as PASS)
#   --quick         about one third of the sweeps (development)
#   --negall        negative byte at all 3456 input positions (slow, default: 340 positions)
#   --failfast      stop at the first failed check
#   --seed N        extra seed for the testbench random numbers (default: fixed)
#   --refdut        run the testbench against the behavioural reference DUT (qualifies the TB; MUT 0) instead of the RTL
#   --mutants       qualification: run the testbench against every mutant of the behavioural reference DUT; every mutant
#                   must be rejected (FAIL); the table is printed before the verdict.  Implies a normal DUT run after it.
#   --only-mutants  like --mutants but skip the DUT run
#   --verilator     additionally build the lean companion testbench tb_p10_nonconv_exec_vlinit.v with Verilator
#                   (--binary --timing --x-initial unique) and run it with 8 random-initialisation seeds (detects reliance
#                   on uninitialised data registers; under Icarus every register starts as X and 'if (X)' hides this)
#   --lint          Verilator -Wall --lint-only of the DUT top (informational)
#   -h, --help      this text
# Steps: 1 program map (package tool gen_p10_program.py, real hand-off addresses of node 58)
#        2 reference selftest (Verification/oracle/p10_nc_ref.py: arithmetic forms, package cross-check, golden)
#        3 vector generation (p10_nc_ref.py gen), 4 iverilog -g2012 -Wall -Wno-timescale build, 5 vvp run.
# The LAST line printed is the testbench verdict  'TB_P10_NONCONV_EXEC: PASS checks=N errors=0'  (or FAIL ...).
# Exit status: 0 PASS, 1 FAIL, 2 usage error, 3 BLOCKED (tool or golden missing).
set -u
export PYTHONDONTWRITEBYTECODE=1
SELF=${0:a}
HERE=${SELF:h}                       # Verification/engine (symlinks of the /tmp alias are kept on purpose)
VER=${HERE:h}                        # Verification
FPGA=${VER:h}                        # SoC_Camera_AI_FPGA
SRC=${EITS_SRC:-$FPGA/src}
OUT=""
GOLD=1 QUICK=0 NEGALL=0 FAILFAST=0 SEED="" REFDUT=0 MUTANTS=0 DUT_RUN=1 VERIL=0 LINT=0

usage() { sed -n '2,/^# Exit status/p' "$SELF" | sed 's/^# \{0,1\}//'; }
while (( $# )); do
  case $1 in
    --src) SRC=${2:?--src needs a directory}; shift 2 ;;
    --no-golden) GOLD=0; shift ;;
    --quick) QUICK=1; shift ;;
    --negall) NEGALL=1; shift ;;
    --failfast) FAILFAST=1; shift ;;
    --seed) SEED=${2:?--seed needs a number}; shift 2 ;;
    --refdut) REFDUT=1; shift ;;
    --mutants) MUTANTS=1; shift ;;
    --only-mutants) MUTANTS=1; DUT_RUN=0; shift ;;
    --verilator) VERIL=1; shift ;;
    --lint) LINT=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) print -u2 "run_nonconv_exec_tb: unknown option $1"; usage >&2; exit 2 ;;
    *) if [[ -z $OUT ]]; then OUT=$1; else print -u2 "run_nonconv_exec_tb: extra argument $1"; exit 2; fi; shift ;;
  esac
done
[[ -n $OUT ]] || { print -u2 "run_nonconv_exec_tb: <OUTDIR> is required"; usage >&2; exit 2; }
SRC=${SRC:a}
[[ -f $SRC/rtl_p10/eits_p10_nonconv_exec.v ]] || { print -u2 "run_nonconv_exec_tb: $SRC/rtl_p10/eits_p10_nonconv_exec.v not found"; exit 2; }
ROOT=${SRC:h}                        # repo root of the tree under test (SoC_Camera_AI_FPGA)

# ---- output directory guard: outside the package, no spaces
OUT=${OUT:a}
if [[ $OUT == *" "* ]]; then print -u2 "run_nonconv_exec_tb: <OUTDIR> must not contain spaces: $OUT"; exit 2; fi
PKGP=${ROOT:A}
if [[ ${OUT:A} == $PKGP || ${OUT:A} == $PKGP/* ]]; then
  print -u2 "run_nonconv_exec_tb: refusing to write inside the package: $OUT"; exit 2
fi
if [[ $SRC == *" "* || $HERE == *" "* ]]; then
  print -u2 "run_nonconv_exec_tb: the package path contains spaces; call the script through the /tmp alias"; exit 2
fi
need() { command -v $1 >/dev/null 2>&1 || { print "BLOCKED: $1 not found in PATH ($2)"; exit 3; } }
need python3 "reference model and vector generation"
need iverilog "simulation"
need vvp "simulation"
mkdir -p $OUT/prog $OUT/vec $OUT/build $OUT/log || exit 2
LOG=$OUT/log/run.log
: > $LOG
say() { print -r -- "$*" | tee -a $LOG; }

REF=$VER/oracle/p10_nc_ref.py
TB=$HERE/tb_p10_nonconv_exec.v
MEM=$HERE/p10_nc_mem_model.v
REFDUTV=$HERE/p10_nc_ref_dut.v
GENPROG=$ROOT/firmware/target/ae350_smoke/tools/gen_p10_program.py
for f in $REF $TB $MEM $REFDUTV $GENPROG; do [[ -r $f ]] || { say "NC_TB: FAIL: missing file $f"; exit 2; }; done

say "NC_TB: package $ROOT  src $SRC  out $OUT"
say "NC_TB: iverilog $(iverilog -V 2>&1 | head -1)"

# ---- 1 program map (real hand-off addresses of node 58, CR-P0-06 heap)
say "NC_TB: step 1: program map (gen_p10_program.py)"
python3 -B $GENPROG --repo-root $ROOT --out $OUT/prog/program.bundle --map $OUT/prog/program.map.json \
  > $OUT/log/01_program.log 2>&1 || { tail -5 $OUT/log/01_program.log | tee -a $LOG; say "NC_TB: FAIL: gen_p10_program.py rc!=0"; exit 1; }
say "NC_TB:   $(tail -1 $OUT/log/01_program.log)"

# ---- 2 reference selftest, 3 vectors
GOLDOPT=()
(( GOLD )) || GOLDOPT=(--no-golden)
say "NC_TB: step 2: reference selftest (p10_nc_ref.py)"
python3 -B $REF selftest --map $OUT/prog/program.map.json $GOLDOPT > $OUT/log/02_selftest.log 2>&1
rc=$?
tail -6 $OUT/log/02_selftest.log | tee -a $LOG
if (( rc == 3 )); then say "NC_TB: BLOCKED: golden directory not found (use --no-golden to run without the golden datasets)"; exit 3; fi
(( rc == 0 )) || { say "NC_TB: FAIL: reference selftest rc=$rc"; exit 1; }
say "NC_TB: step 3: vector generation"
python3 -B $REF gen --out $OUT/vec --map $OUT/prog/program.map.json $GOLDOPT > $OUT/log/03_gen.log 2>&1
rc=$?
tail -2 $OUT/log/03_gen.log | tee -a $LOG
if (( rc == 3 )); then say "NC_TB: BLOCKED: golden directory not found"; exit 3; fi
(( rc == 0 )) || { say "NC_TB: FAIL: vector generation rc=$rc"; exit 1; }
(( GOLD )) || say "NC_TB: NOTE golden check BLOCKED (--no-golden): the two golden datasets are synthetic stand-ins"

PLUS=("+VECDIR=$OUT/vec")
(( QUICK )) && PLUS+=("+QUICK")
(( NEGALL )) && PLUS+=("+NEGALL")
(( FAILFAST )) && PLUS+=("+FAILFAST")
[[ -n $SEED ]] && PLUS+=("+SEED=$SEED")

# the DUT file list: author RTL + the two reused modules; -y resolves anything else it may instantiate later
DUT_LINT_FILES=($SRC/rtl_p10/eits_p10_nonconv_exec.v $SRC/rtl_p10/eits_p10_nonconv_ext.v
                $SRC/rtl_p10/eits_p10_mean6x6_frontend.v $SRC/rtl_p10/eits_p10_mean2_frontend.v
                $SRC/rtl_p10/eits_p10_upsample2x.v
                $SRC/rtl_canonical/eits_mean_vector.v $SRC/rtl_canonical/eits_add_vector.v)
DUT_FILES=($DUT_LINT_FILES
           $SRC/rtl_canonical/eits_shared_numeric_domain.v $SRC/rtl_canonical/eits_rq_transaction_shim.v
           $SRC/rtl_canonical/eits_rq_transaction_shim_guarded_screen.v $SRC/rtl_canonical/eits_compute_array.v
           $SRC/rtl_canonical/eits_mac_pe.v $SRC/rtl_canonical/eits_dot16.v $SRC/rtl_canonical/eits_requant_lane.v)
LIBS=(-y $SRC/rtl_p10 -y $SRC/rtl_canonical -Y .v)
IVFLAGS=(-g2012 -Wall -Wno-timescale)
TBTOP=tb_p10_nonconv_exec

typeset -a BOPTS BFILES
build_and_run() {   # $1 name; options in BOPTS, files in BFILES (options must precede the files for iverilog); sets RUN_RC
  local name=$1
  iverilog $IVFLAGS $BOPTS -s $TBTOP -o $OUT/build/$name.vvp $BFILES > $OUT/log/build_$name.log 2>&1
  local brc=$?
  if (( brc != 0 )); then cat $OUT/log/build_$name.log | head -30 | tee -a $LOG; RUN_RC=2; return; fi
  if [[ -s $OUT/log/build_$name.log ]]; then
    say "NC_TB: build warnings ($name): $(wc -l < $OUT/log/build_$name.log) lines in $OUT/log/build_$name.log"
  fi
  vvp $OUT/build/$name.vvp $PLUS > $OUT/log/run_$name.log 2>&1
  RUN_RC=$?
}

# ---- qualification of the testbench against the mutants of the behavioural reference DUT
MUT_LIST=(1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 31 32 33 34 35 36 37 39 40 42 43 44 45 47 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64)
if (( MUTANTS )); then
  say "NC_TB: mutation qualification: ${#MUT_LIST} single-defect mutants of the behavioural reference DUT"
  # the unmutated reference must PASS first
  iverilog $IVFLAGS -DUSE_REF_DUT -DMUTANT=0 -s $TBTOP -o $OUT/build/ref0.vvp $TB $MEM $REFDUTV > $OUT/log/build_ref0.log 2>&1 \
    || { head -20 $OUT/log/build_ref0.log | tee -a $LOG; say "NC_TB: FAIL: reference DUT build"; exit 1; }
  vvp $OUT/build/ref0.vvp ${PLUS[@]:#+FAILFAST} > $OUT/log/run_ref0.log 2>&1
  r0=$(grep -E "^TB_P10_NONCONV_EXEC: (PASS|FAIL) checks" $OUT/log/run_ref0.log | tail -1)
  say "NC_TB:   reference DUT (MUT 0): ${r0#TB_P10_NONCONV_EXEC: }"
  [[ $r0 == *"PASS checks"* ]] || { say "NC_TB: FAIL: the unmutated reference DUT does not pass: the testbench is not qualified"; exit 1; }
  survivors=0
  mrun() {
    local m=$1
    iverilog $IVFLAGS -DUSE_REF_DUT -DMUTANT=$m -s $TBTOP -o $OUT/build/m$m.vvp $TB $MEM $REFDUTV > $OUT/log/build_m$m.log 2>&1 || { echo "MUT $m BUILD-FAIL"; return; }
    timeout 900 vvp $OUT/build/m$m.vvp +VECDIR=$OUT/vec +FAILFAST ${PLUS[@]:#+FAILFAST} > $OUT/log/run_m$m.log 2>&1
    local first=$(grep -m1 "CHECK FAIL" $OUT/log/run_m$m.log | sed -E 's/.*CHECK FAIL \[([A-Z]+)\].*cyc=([0-9]+) job=([0-9]+): (.*)/\1 job=\3: \4/')
    if grep -q "^TB_P10_NONCONV_EXEC: PASS checks" $OUT/log/run_m$m.log; then echo "MUT $m SURVIVED"; else echo "MUT $m killed by $first"; fi
  }
  # two simulations at a time at most
  i=1
  while (( i <= ${#MUT_LIST} )); do
    a=${MUT_LIST[$i]}; b=${MUT_LIST[$((i+1))]:-}
    mrun $a > $OUT/log/mut_$a.txt &
    pa=$!
    if [[ -n $b ]]; then mrun $b > $OUT/log/mut_$b.txt & pb=$!; else pb=""; fi
    wait $pa; [[ -n $pb ]] && wait $pb
    i=$((i+2))
  done
  for m in $MUT_LIST; do
    line=$(cat $OUT/log/mut_$m.txt)
    say "NC_TB:   $line"
    [[ $line == *SURVIVED* || $line == *BUILD-FAIL* ]] && survivors=$((survivors+1))
  done
  if (( survivors == 0 )); then say "NC_MUTATION: PASS killed=${#MUT_LIST}/${#MUT_LIST} survivors=0"
  else say "NC_MUTATION: FAIL survivors=$survivors of ${#MUT_LIST}"; fi
  if (( survivors )); then (( DUT_RUN )) || exit 1; fi
  (( DUT_RUN )) || exit 0
fi

# ---- optional lint of the DUT (informational)
if (( LINT )); then
  if command -v verilator >/dev/null 2>&1; then
    verilator --lint-only -Wall --top-module eits_p10_nonconv_exec $DUT_LINT_FILES > $OUT/log/lint_dut.log 2>&1
    say "NC_TB: Verilator lint of eits_p10_nonconv_exec: rc=$? ($(grep -c '%Warning' $OUT/log/lint_dut.log) warnings, log $OUT/log/lint_dut.log)"
  else say "NC_TB: BLOCKED: verilator not found (lint skipped)"; fi
fi

# ---- the run against the RTL (or the reference DUT)
if (( REFDUT )); then
  say "NC_TB: step 4/5: iverilog build + vvp run against the behavioural reference DUT (MUT 0)"
  BOPTS=(-DUSE_REF_DUT -DMUTANT=0); BFILES=($TB $MEM $REFDUTV)
  build_and_run refdut
else
  say "NC_TB: step 4/5: iverilog -g2012 -Wall -Wno-timescale build + vvp run against $SRC/rtl_p10/eits_p10_nonconv_exec.v"
  BOPTS=($LIBS); BFILES=($TB $MEM $DUT_FILES)
  build_and_run dut
fi
NAME=$( (( REFDUT )) && print refdut || print dut )
RUNLOG=$OUT/log/run_$NAME.log

# ---- optional Verilator run with random initial values (lean companion TB, not for the reference DUT)
VRC=0
if (( VERIL && ! REFDUT )); then
  if command -v verilator >/dev/null 2>&1; then
    say "NC_TB: Verilator random-initialisation runs (tb_p10_nonconv_exec_vlinit.v, x-initial unique): build"
    verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style --x-assign unique --x-initial unique -Mdir $OUT/build/vl_dut \
      --top-module tb_p10_nonconv_exec_vlinit -y $SRC/rtl_p10 -y $SRC/rtl_canonical -o tb_vl \
      $HERE/tb_p10_nonconv_exec_vlinit.v $MEM $DUT_FILES \
      > $OUT/log/build_verilator.log 2>&1
    if (( $? != 0 )); then tail -15 $OUT/log/build_verilator.log | tee -a $LOG; say "NC_TB: Verilator build FAILED"; VRC=1
    else
      for s in 1 2 3 4 5 6 7 8; do
        $OUT/build/vl_dut/tb_vl +VECDIR=$OUT/vec +verilator+rand+reset+2 +verilator+seed+$s > $OUT/log/run_verilator_$s.log 2>&1
        v=$(grep -E "^TB_P10_NCVL: (PASS|FAIL) checks" $OUT/log/run_verilator_$s.log | tail -1)
        say "NC_TB: Verilator random-init seed $s: $(grep -m1 'pre-reset' $OUT/log/run_verilator_$s.log | sed 's/TB_P10_NCVL: INFO //') -> ${v:-NO VERDICT}"
        [[ $v == *"PASS checks"* ]] || VRC=1
      done
    fi
  else say "NC_TB: BLOCKED: verilator not found (random-initialisation runs skipped)"; fi
fi

grep -E "INFO|NOTE|CHECK FAIL|MISMATCH|fault code|latency|SETUP|MEM: ERROR" $RUNLOG | head -80 | tee -a $LOG
V=$(grep -E "^TB_P10_NONCONV_EXEC: (PASS|FAIL) checks" $RUNLOG | tail -1)
if [[ -z $V ]]; then
  say "NC_TB: no verdict line in $RUNLOG (simulation aborted: rc=$RUN_RC)"; tail -15 $RUNLOG | tee -a $LOG
  V="TB_P10_NONCONV_EXEC: FAIL no verdict (rc=$RUN_RC)"
fi
RC=0
[[ $V == *"PASS checks"* && $RUN_RC == 0 ]] || RC=1
(( VRC )) && RC=1
print -r -- "$V" | tee -a $LOG
exit $RC
