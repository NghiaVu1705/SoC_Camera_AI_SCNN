#!/bin/zsh
# run_weight_loader_tb.sh - vectors + build + run of tb_eits_p10_weight_loader (RTL Plan P12-03, VM-14).
#
# usage: run_weight_loader_tb.sh [options] <OUTDIR>
#   <OUTDIR>        scratch directory OUTSIDE the package (no white space); everything is written below it:
#                   gen/ (bundle, map, vec/ vectors), build/ (vvp images, compile logs), run/ (simulation logs),
#                   lint/ (Verilator reports), area/ (Yosys reports)
#   --quick         pass +QUICK (skip phase B and the 1-cycle reset repeat)
#   --nlayers N     pass +NLAYERS=N (limit the layers of phases A/B)
#   --seed S        pass +SEED=S (default 1)
#   --only bulk|legacy   run one variant (default: both, BULK=1 and BULK=0 = LEGACY32 serialiser)
#   --no-lint       skip the Verilator -Wall --lint-only step
#   --no-area       skip the Yosys synth_gowin area estimate
#   --no-sim        vectors/lint/area only
#   --plusarg A     extra plusarg for the simulations (repeatable)
# environment: EITS_FPGA_ROOT  package SoC_Camera_AI_FPGA (default: two levels above rtl_p10/tools)
#              GOWIN           GowinIDE directory (default /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE)
#              PRIM            vendor BSRAM model (default $GOWIN/simlib/gw5a/prim_sim.v); its SHA-256 must equal
#                              Verification/pins/prim_sim.sha256, else the run is BLOCKED
# Tools: python3, iverilog/vvp (-g2012), verilator (lint), yosys (area); a missing tool is reported as BLOCKED.
# Output: the lint/area summaries first, the verdict line(s) of the testbench LAST
#   'TB_P10_WEIGHT_LOADER: PASS checks=N errors=0'  (a failing verdict is always printed last).
# Exit status: 0 PASS, 1 FAIL (simulation, lint rule or area step), 2 usage, 3 BLOCKED (tool/model missing).
set -u
export PYTHONDONTWRITEBYTECODE=1
SELF=${0:a}
HERE=${SELF:h}                       # .../src/rtl_p10/tools (an alias path keeps its symlinks)
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h:h}}
SRC=$ROOT/src
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
PRIM=${PRIM:-$GOWIN/simlib/gw5a/prim_sim.v}
PINS=$ROOT/Verification/pins

QUICK=0 NLAY="" SEED=1 ONLY="" DO_LINT=1 DO_AREA=1 DO_SIM=1
typeset -a PLUSARGS
PLUSARGS=()
OUT=""
usage() { sed -n '2,/^set -u/p' "$SELF" | sed '$d' | sed 's/^# \{0,1\}//'; }
while (( $# )); do
  case $1 in
    --quick) QUICK=1; shift ;;
    --nlayers) NLAY=${2:?--nlayers needs a number}; shift 2 ;;
    --seed) SEED=${2:?--seed needs a number}; shift 2 ;;
    --only) ONLY=${2:?--only needs bulk or legacy}; shift 2 ;;
    --no-lint) DO_LINT=0; shift ;;
    --no-area) DO_AREA=0; shift ;;
    --no-sim) DO_SIM=0; shift ;;
    --plusarg) PLUSARGS+=(${2:?--plusarg needs an argument}); shift 2 ;;
    -h|--help) usage; exit 0 ;;
    -*) print -u2 "run_weight_loader_tb: unknown option $1"; usage >&2; exit 2 ;;
    *) if [[ -z $OUT ]]; then OUT=$1; else print -u2 "run_weight_loader_tb: one <OUTDIR> only"; exit 2; fi; shift ;;
  esac
done
[[ -n $OUT ]] || { print -u2 "run_weight_loader_tb: <OUTDIR> is required"; usage >&2; exit 2; }
[[ -z $ONLY || $ONLY == bulk || $ONLY == legacy ]] || { print -u2 "run_weight_loader_tb: --only bulk|legacy"; exit 2; }
[[ $OUT != *[[:space:]]* ]] || { print -u2 "run_weight_loader_tb: <OUTDIR> must not contain white space"; exit 2; }
OUT=${OUT:a}
[[ $OUT == /*/* ]] || { print -u2 "run_weight_loader_tb: refusing OUTDIR $OUT (too shallow)"; exit 2; }
for p in ${ROOT:a} ${ROOT:A} ${ROOT:h:a} ${ROOT:h:A}; do
  if [[ $OUT == $p || $OUT == $p/* || ${OUT:A} == $p || ${OUT:A} == $p/* ]]; then
    print -u2 "run_weight_loader_tb: OUTDIR $OUT is inside the package ($p); build products must stay outside"; exit 2
  fi
done
need() { (( $+commands[$1] )) || { print "BLOCKED: $1 not found in PATH ($2)"; exit 3; } }
need python3 "vector generator"
(( DO_SIM )) && { need iverilog "simulation"; need vvp "simulation"; }
(( DO_LINT )) && need verilator "lint"
(( DO_AREA )) && need yosys "area estimate"
for f in $SRC/rtl_p10/eits_p10_weight_loader.v $SRC/rtl_p10/tb/tb_eits_p10_weight_loader.v \
         $SRC/rtl_canonical/eits_weight_bank.v $SRC/rtl_canonical/eits_weight_bank_core_guarded.v \
         $HERE/weight_loader_vectors.py; do
  [[ -r $f ]] || { print "BLOCKED: missing file $f"; exit 3; }
done
if (( DO_SIM )); then
  [[ -r $PRIM ]] || { print "BLOCKED: vendor BSRAM model $PRIM missing"; exit 3; }
  if [[ -r $PINS/prim_sim.sha256 ]]; then
    got=$(shasum -a 256 "$PRIM" | cut -c1-64); want=$(cut -c1-64 "$PINS/prim_sim.sha256")
    [[ $got == $want ]] || { print "BLOCKED: vendor model SHA-256 mismatch (got $got, pinned $want)"; exit 3; }
  fi
fi
mkdir -p $OUT/gen $OUT/build $OUT/run $OUT/lint $OUT/area || exit 2
rc=0

# ------------------------------------------------------------------ vectors
print "WL-RUN: vectors -> $OUT/gen/vec"
python3 -B $HERE/weight_loader_vectors.py --repo-root $ROOT --out $OUT/gen > $OUT/gen/vectors.log 2>&1
vrc=$?
cat $OUT/gen/vectors.log
(( vrc == 0 )) || { print "TB_P10_WEIGHT_LOADER: FAIL vector generation failed (rc=$vrc, $OUT/gen/vectors.log)"; exit 1; }
VEC=$OUT/gen/vec

# ------------------------------------------------------------------ lint (Verilator -Wall --lint-only, both variants)
if (( DO_LINT )); then
  for v in 1 0; do
    log=$OUT/lint/lint_bulk$v.log
    verilator -Wall --lint-only -GBULK=$v --top-module eits_p10_weight_loader $SRC/rtl_p10/eits_p10_weight_loader.v > $log 2>&1
    lrc=$?
    nbad=$(grep -cE '^%(Warning|Error)-(UNDRIVEN|MULTIDRIVEN|WIDTH[A-Z]*|PINMISSING|UNOPTFLAT)' $log)
    nall=$(grep -cE '^%(Warning|Error)' $log)
    print "WL-RUN: lint BULK=$v: verilator rc=$lrc, $nall warning(s), $nbad of the gated kinds (UNDRIVEN MULTIDRIVEN WIDTH PINMISSING UNOPTFLAT), log $log"
    (( lrc == 0 && nbad == 0 )) || rc=1
  done
fi

# ------------------------------------------------------------------ area (Yosys synth_gowin, planning estimate)
if (( DO_AREA )); then
  for v in 1 0; do
    alog=$OUT/area/yosys_bulk$v.log; stat=$OUT/area/stat_bulk$v.txt
    yosys -q -l $alog -p "read_verilog -sv $SRC/rtl_p10/eits_p10_weight_loader.v; chparam -set BULK $v eits_p10_weight_loader; synth_gowin -top eits_p10_weight_loader -noiopads -nobram -nolutram -nowidelut; tee -o $stat stat" > /dev/null 2>&1
    if (( $? != 0 )); then print "WL-RUN: area BULK=$v: yosys FAILED (see $alog)"; rc=1; continue; fi
    # structural check: no latch, no combinational loop, no undriven/multiply driven net (yosys check -assert)
    clog=$OUT/area/yosys_check_bulk$v.log
    yosys -p "read_verilog -sv $SRC/rtl_p10/eits_p10_weight_loader.v; chparam -set BULK $v eits_p10_weight_loader; hierarchy -check -top eits_p10_weight_loader; proc; opt; check -assert" > $clog 2>&1
    crc=$?
    nlatch=$(grep -c "Latch inferred" $clog)
    print "WL-RUN: yosys check -assert BULK=$v: rc=$crc, latches inferred: $nlatch, $(grep -E 'Found and reported' $clog | tail -1)"
    (( crc == 0 && nlatch == 0 )) || rc=1
    python3 -B - $stat $v <<'PY'
import re, sys
cells = {}
for line in open(sys.argv[1]):
    m = re.match(r'^\s+(\d+)\s+(\S+)\s*$', line)
    if m:
        cells[m.group(2)] = cells.get(m.group(2), 0) + int(m.group(1))
lut = sum(v for k, v in cells.items() if k.startswith('LUT'))
ff = sum(v for k, v in cells.items() if k.startswith('DFF'))
print("WL-RUN: area BULK=%s (yosys synth_gowin -nowidelut -nobram -nolutram, planning estimate): LUT4 %d + ALU %d, FF %d, BSRAM 0"
      % (sys.argv[2], lut, cells.get('ALU', 0), ff))
PY
  done
fi

# ------------------------------------------------------------------ build and run
typeset -a VARIANTS
VARIANTS=()
[[ $ONLY != legacy ]] && VARIANTS+=(bulk)
[[ $ONLY != bulk ]] && VARIANTS+=(legacy)
typeset -A VPAR VOFF
VPAR=(bulk 1 legacy 0)
# the LEGACY32 run also moves the weight stage by 0x0D00_0000 (a multiple of 4 KiB) to prove the WSTAGE_BASE parameter
VOFF=(bulk 0 legacy 218103808)
typeset -a VERD_PASS VERD_FAIL
VERD_PASS=() VERD_FAIL=()
if (( DO_SIM )); then
  typeset -a SIMARGS
  SIMARGS=(+VECDIR=$VEC +SEED=$SEED)
  (( QUICK )) && SIMARGS+=(+QUICK)
  [[ -n $NLAY ]] && SIMARGS+=(+NLAYERS=$NLAY)
  SIMARGS+=($PLUSARGS)
  typeset -A PIDS
  for v in $VARIANTS; do
    clog=$OUT/build/compile_$v.log
    iverilog -g2012 -Wall -Wno-timescale -P tb_eits_p10_weight_loader.BULK=${VPAR[$v]} -P tb_eits_p10_weight_loader.BASE_OFFSET=${VOFF[$v]} -s tb_eits_p10_weight_loader \
      -o $OUT/build/tb_$v.vvp $SRC/rtl_p10/tb/tb_eits_p10_weight_loader.v $SRC/rtl_p10/eits_p10_weight_loader.v \
      $SRC/rtl_canonical/eits_weight_bank.v $SRC/rtl_canonical/eits_weight_bank_core_guarded.v $PRIM > $clog 2>&1
    if (( $? != 0 )); then print "WL-RUN: compile FAILED for $v (see $clog)"; tail -5 $clog; rc=1; continue; fi
    nwarn=$(grep -v 'prim_sim.v' $clog | grep -c 'warning')
    print "WL-RUN: compiled $v (BULK=${VPAR[$v]}, BASE_OFFSET=${VOFF[$v]}), $nwarn warning(s) outside the vendor model, $clog"
  done
  # at most two simulations at a time
  for v in $VARIANTS; do
    [[ -x $OUT/build/tb_$v.vvp ]] || continue
    ( cd $OUT/run && vvp -n $OUT/build/tb_$v.vvp $SIMARGS > $OUT/run/run_$v.log 2>&1; print -- $? > $OUT/run/rc_$v.txt ) &
    lastpid=$!
    PIDS[$v]=$lastpid
  done
  for v in $VARIANTS; do
    [[ -n ${PIDS[$v]:-} ]] || continue
    wait ${PIDS[$v]}
  done
  for v in $VARIANTS; do
    log=$OUT/run/run_$v.log
    [[ -r $OUT/run/rc_$v.txt ]] || continue
    vrc=$(<$OUT/run/rc_$v.txt)
    nverd=$(grep -cE '^TB_P10_WEIGHT_LOADER: (PASS|FAIL)' $log)
    line=$(grep -E '^TB_P10_WEIGHT_LOADER: (PASS|FAIL)' $log | tail -1)
    print "WL-RUN: simulation $v (BULK=${VPAR[$v]}): vvp rc=$vrc, log $log"
    if (( nverd != 1 )) || [[ -z $line ]]; then
      VERD_FAIL+=("TB_P10_WEIGHT_LOADER: FAIL no single verdict line for $v (verdict lines: $nverd, vvp rc=$vrc, $log)"); rc=1; continue
    fi
    if [[ $line == "TB_P10_WEIGHT_LOADER: PASS "* ]] && (( vrc == 0 )); then
      VERD_PASS+=("$line   [BULK=${VPAR[$v]}]")
    else
      VERD_FAIL+=("$line   [BULK=${VPAR[$v]}, vvp rc=$vrc, $log]"); rc=1
    fi
  done
fi
for l in $VERD_PASS; do print -r -- "$l"; done
for l in $VERD_FAIL; do print -r -- "$l"; done
if (( ${#VERD_PASS} + ${#VERD_FAIL} == 0 && DO_SIM )); then
  print "TB_P10_WEIGHT_LOADER: FAIL no simulation verdict"; rc=1
fi
exit $rc
