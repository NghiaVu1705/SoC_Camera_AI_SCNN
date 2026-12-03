#!/bin/zsh
# run_nonconv_exec_tb.sh - author smoke TB of eits_p10_nonconv_exec (MEAN36 slice, P12-07a).
# Nothing is read from or written into the package except the sources: vectors, build products
# and logs go to <outdir> (a path without spaces, e.g. /tmp/eits_nc_tb).
#
# usage: run_nonconv_exec_tb.sh <outdir> [--lint] [--area] [--depth] [--variants] [--blackbox]
#                                        [--mutants] [--long] [--failfast] [--all] [--no-golden]
#   (default)   vectors -> iverilog -g2012 -Wall -> vvp; verdict line "TB_P10_NONCONV_EXEC: ..."
#   --lint      also Verilator --lint-only -Wall on the RTL (module + frontend + mean_vector):
#               every warning must be absent
#   --area      also the Yosys synth_gowin planning estimate (LUT4/ALU/FF/BSRAM) of the block
#   --depth     also the logic-depth proxy (nonconv_exec_depth.py, gate on the Gowin-model depth) and the
#               reviewer's LUT4-level figure (informational)
#   --variants  also rebuild the TB with other DMA_TIMEOUT / MAX_WR_OUT values (NC-R05: no setting may
#               deadlock or mistime) and run each in +SHORT mode (two simulations at a time)
#   --blackbox  also build the TB with -DNC_NO_WHITEBOX (port-level checks only, no DUT-internal names)
#   --mutants   also the mutation qualification (nonconv_exec_mutants.py; about 15-25 minutes)
#   --long      heavy sweeps (+LONG): negative byte at all 3456 positions, 1-cycle reset + restart at
#               every offset 0..419
#   --failfast  stop the TB at the first failed check (+FAILFAST)
#   --all       --lint --area --depth --variants --blackbox
#   --no-golden skip the two helmet golden cases (synthetic cases only)
# vectors: nonconv_exec_vectors.py (golden through $EITS_GOLDEN, SHA-256 checked; BLOCKED if absent)
# exit:  0 only if every requested step passed; 2 usage, 3 generator/compile failure, 4 BLOCKED
#        (missing tool or golden), 1 TB/lint/area/depth/variant/mutant failure.
# note (gate-level runs): the stock Yosys gowin/cells_sim.v evaluates the ALU model with 'always @*', which
#        never fires for constant-fed ALUs under Icarus, so a post-synthesis simulation shows X on the data
#        path with the stock model (not a design problem); use 'always_comb' in a scratch copy of the model.
set -u
setopt pipefail

HERE=${0:A:h}                       # <fpga>/src/rtl_p10/tools
RTL=${HERE:h}                       # <fpga>/src/rtl_p10
FPGA=${RTL:h:h}                     # <fpga>
PYTHON=${PYTHON:-python3}
DEPTH_LIMIT=8.0                     # Gowin-model LUT-equivalent units (measured 7.1; the three-stage-free design was 10.8)

OUTARG=""; LINT=0; AREA=0; DEPTH=0; VARIANTS=0; BLACKBOX=0; MUTANTS=0; LONG=0; FAILFAST=0; GOLDEN_OPT=""
for a in "$@"; do
  case $a in
    --lint) LINT=1 ;;
    --area) AREA=1 ;;
    --depth) DEPTH=1 ;;
    --variants) VARIANTS=1 ;;
    --blackbox) BLACKBOX=1 ;;
    --mutants) MUTANTS=1 ;;
    --long) LONG=1 ;;
    --failfast) FAILFAST=1 ;;
    --all) LINT=1; AREA=1; DEPTH=1; VARIANTS=1; BLACKBOX=1 ;;
    --no-golden) GOLDEN_OPT="--no-golden" ;;
    -h|--help) sed -n '2,/^# note/p' $0; exit 0 ;;
    -*) echo "run_nonconv_exec_tb.sh: unknown option $a" >&2; exit 2 ;;
    *) if [[ -z $OUTARG ]]; then OUTARG=$a; else echo "run_nonconv_exec_tb.sh: more than one <outdir>" >&2; exit 2; fi ;;
  esac
done
[[ -n $OUTARG ]] || { echo "usage: run_nonconv_exec_tb.sh <outdir> [--lint] [--area] [--depth] [--variants] [--blackbox] [--mutants] [--long] [--failfast] [--all] [--no-golden]" >&2; exit 2; }
for tool in iverilog vvp $PYTHON; do
  command -v $tool > /dev/null || { echo "BLOCKED: $tool not found"; exit 4; }
done
OUT=${OUTARG:A}
if [[ $OUT == *[[:space:]]* ]]; then
  echo "run_nonconv_exec_tb.sh: <outdir> must not contain spaces ($OUT)" >&2; exit 2
fi
mkdir -p $OUT || exit 3
ln -sfn "$FPGA" $OUT/pkg            # the package path contains spaces: tools see this alias
P=$OUT/pkg
DUT_SRCS=($P/src/rtl_p10/eits_p10_nonconv_exec.v $P/src/rtl_p10/eits_p10_nonconv_ext.v
          $P/src/rtl_p10/eits_p10_mean6x6_frontend.v $P/src/rtl_p10/eits_p10_mean2_frontend.v
          $P/src/rtl_p10/eits_p10_mean_vector.v
          $P/src/rtl_p10/eits_p10_upsample2x.v
          $P/src/rtl_canonical/eits_mean_vector.v $P/src/rtl_canonical/eits_add_vector.v)
ND_SRCS=($P/src/rtl_canonical/eits_shared_numeric_domain.v $P/src/rtl_canonical/eits_rq_transaction_shim.v
         $P/src/rtl_canonical/eits_rq_transaction_shim_guarded_screen.v $P/src/rtl_canonical/eits_compute_array.v
         $P/src/rtl_canonical/eits_mac_pe.v $P/src/rtl_canonical/eits_dot16.v $P/src/rtl_canonical/eits_requant_lane.v)
SRCS=($DUT_SRCS $ND_SRCS)
TBV=$P/src/rtl_p10/tb/tb_eits_p10_nonconv_exec.v
rc_all=0

echo "nonconv exec TB: out=$OUT package=$FPGA"
$PYTHON -B $P/src/rtl_p10/tools/nonconv_exec_vectors.py --out $OUT/vec $GOLDEN_OPT 2>&1 | tee $OUT/vectors.log
vrc=${pipestatus[1]}
if [[ $vrc -eq 3 ]]; then echo "BLOCKED: golden data missing (use --no-golden for the synthetic cases)"; exit 4; fi
[[ $vrc -eq 0 ]] || { echo "vector generation failed rc=$vrc"; exit 3; }

PLUS=()
(( LONG )) && PLUS+=(+LONG)
(( FAILFAST )) && PLUS+=(+FAILFAST)

# build_run <name>: builds $OUT/<name>.vvp with the defines in BR_DEFS (array), runs it with BR_PLUS (array),
# sets RUN_VERDICT / RUN_RC (3 = build failure)
build_run() {
  local name=$1
  iverilog -g2012 -Wall -Wno-timescale $BR_DEFS -s tb_eits_p10_nonconv_exec -o $OUT/$name.vvp $TBV $SRCS > $OUT/$name.build.log 2>&1
  local brc=$?
  if [[ -s $OUT/$name.build.log ]]; then cat $OUT/$name.build.log; fi
  if [[ $brc -ne 0 ]]; then RUN_VERDICT="build failed"; RUN_RC=3; return; fi
  vvp $OUT/$name.vvp +VECDIR=$OUT/vec $BR_PLUS > $OUT/$name.log 2>&1
  RUN_RC=$?
  RUN_VERDICT=$(grep "TB_P10_NONCONV_EXEC:" $OUT/$name.log | tail -1)
}

# ---- default run (white-box build)
BR_DEFS=(); BR_PLUS=($PLUS)
build_run sim
[[ $RUN_RC -eq 3 ]] && { echo "iverilog failed (log $OUT/sim.build.log)"; exit 3; }
grep -E "INFO:|FAIL|MISMATCH|TB_P10_NONCONV_EXEC" $OUT/sim.log | grep -v "INFO: section" | tail -40
if [[ $RUN_RC -eq 0 && $RUN_VERDICT == *"PASS"* && $RUN_VERDICT == *"errors=0"* ]]; then
  echo "step tb: PASS (log $OUT/sim.log)"
else
  echo "step tb: FAIL rc=$RUN_RC (log $OUT/sim.log)"; rc_all=1
fi

# ---- black-box build: no DUT-internal names (the port-level checks must hold for any implementation)
if [[ $BLACKBOX -eq 1 ]]; then
  BR_DEFS=(-DNC_NO_WHITEBOX); BR_PLUS=($PLUS)
  build_run simbb
  [[ $RUN_RC -eq 3 ]] && { echo "iverilog failed (log $OUT/simbb.build.log)"; exit 3; }
  if [[ $RUN_RC -eq 0 && $RUN_VERDICT == *"PASS"* && $RUN_VERDICT == *"errors=0"* ]]; then
    echo "step blackbox: PASS ${RUN_VERDICT#TB_P10_NONCONV_EXEC: PASS } (log $OUT/simbb.log)"
  else
    echo "step blackbox: FAIL rc=$RUN_RC (log $OUT/simbb.log)"; rc_all=1
  fi
fi

# ---- parameter variants: every DMA_TIMEOUT / MAX_WR_OUT setting must work (two simulations at a time)
if [[ $VARIANTS -eq 1 ]]; then
  mkdir -p $OUT/var
  VARS=("1024 0" "1024 1" "1024 2" "1024 3" "1024 64" "1024 65" "1024 255"
        "64 16" "127 16" "128 16" "129 16" "1023 16" "1025 16" "2047 16" "0 16" "1 16" "3 16")
  runv() {   # runv <tmo> <wrmax>  -> writes $OUT/var/v_<tmo>_<wrmax>.res
    local t=$1 w=$2 n=v_${1}_${2}
    iverilog -g2012 -Wall -Wno-timescale -DNC_TMO=$t -DNC_WRMAX=$w -s tb_eits_p10_nonconv_exec -o $OUT/var/$n.vvp $TBV $SRCS > $OUT/var/$n.build.log 2>&1 \
      || { echo "build-failed" > $OUT/var/$n.res; return; }
    vvp $OUT/var/$n.vvp +VECDIR=$OUT/vec +SHORT $PLUS > $OUT/var/$n.log 2>&1
    local rc=$?
    local v=$(grep "TB_P10_NONCONV_EXEC:" $OUT/var/$n.log | tail -1)
    if [[ $rc -eq 0 && $v == *"PASS"* && $v == *"errors=0"* ]]; then echo "PASS ${v#TB_P10_NONCONV_EXEC: PASS }" > $OUT/var/$n.res
    else echo "FAIL rc=$rc ${v:-no verdict}" > $OUT/var/$n.res; fi
  }
  nv=${#VARS}; i=1; vfail=0
  while (( i <= nv )); do
    set -- ${=VARS[$i]}; runv $1 $2 &
    pa=$!
    if (( i + 1 <= nv )); then set -- ${=VARS[$((i+1))]}; runv $1 $2 & pb=$!; else pb=""; fi
    wait $pa; [[ -n $pb ]] && wait $pb
    i=$((i+2))
  done
  for v in $VARS; do
    set -- ${=v}; r=$(cat $OUT/var/v_${1}_${2}.res)
    echo "step variant DMA_TIMEOUT=$1 MAX_WR_OUT=$2: $r"
    [[ $r == PASS* ]] || vfail=1
  done
  if (( vfail )); then echo "step variants: FAIL (logs $OUT/var/)"; rc_all=1
  else echo "step variants: PASS ($nv parameter settings, logs $OUT/var/)"; fi
fi

if [[ $LINT -eq 1 ]]; then
  command -v verilator > /dev/null || { echo "BLOCKED: verilator not found"; exit 4; }
  verilator --lint-only -Wall --top-module eits_p10_nonconv_exec $DUT_SRCS > $OUT/lint.log 2>&1
  lrc=$?
  nw=$(grep -c '^%Warning' $OUT/lint.log); ne=$(grep -c '^%Error' $OUT/lint.log)
  nmine=$(grep '^%Warning' $OUT/lint.log | grep -c 'eits_p10_nonconv_exec.v')
  echo "step lint: verilator rc=$lrc warnings=$nw errors=$ne in_nonconv_exec=$nmine (log $OUT/lint.log)"
  [[ $lrc -eq 0 && $ne -eq 0 && $nw -eq 0 ]] || rc_all=1
fi

if [[ $AREA -eq 1 ]]; then
  command -v yosys > /dev/null || { echo "BLOCKED: yosys not found"; exit 4; }
  for opt in "" "-nowidelut"; do
    tag=${opt:+nowidelut}; tag=${tag:-default}
    yosys -q -p "read_verilog -sv $DUT_SRCS; synth_gowin -top eits_p10_nonconv_exec -noiopads -nobram -nolutram $opt; tee -o $OUT/area_$tag.stat stat" > $OUT/area_$tag.log 2>&1 \
      || { echo "step area ($tag): yosys FAIL (log $OUT/area_$tag.log)"; rc_all=1; continue; }
    $PYTHON -B - $OUT/area_$tag.stat $tag <<'PYEOF'
import re, sys
txt = open(sys.argv[1]).read()
# the last "design hierarchy" block carries the whole-design numbers; fall back to the last stat block
blocks = txt.split("=== ")
cells = {}
for line in blocks[-1].splitlines():
    m = re.match(r'^\s+(\d+)\s+(\S+)\s*$', line)
    if m:
        cells[m.group(2)] = cells.get(m.group(2), 0) + int(m.group(1))
lut = sum(v for k, v in cells.items() if k.startswith('LUT'))
mux = sum(v for k, v in cells.items() if k.startswith('MUX2_LUT'))
ff = sum(v for k, v in cells.items() if k.startswith('DFF'))
alu = cells.get('ALU', 0)
ram = sum(v for k, v in cells.items() if 'RAM' in k or 'SSRAM' in k or 'BSRAM' in k)
print("step area (%s): LUT4 %d  MUX2_LUTx %d  ALU %d  FF %d  RAM %d  (stat %s)"
      % (sys.argv[2], lut, mux, alu, ff, ram, sys.argv[1]))
PYEOF
  done
fi

if [[ $DEPTH -eq 1 ]]; then
  $PYTHON -B $P/src/rtl_p10/tools/nonconv_exec_depth.py --out $OUT/depth --mode gowin --max-depth $DEPTH_LIMIT --top 8 > $OUT/depth_gowin.log 2>&1
  drc=$?
  grep -E "NONCONV-DEPTH: (mode|critical|PASS|FAIL|BLOCKED)" $OUT/depth_gowin.log
  $PYTHON -B $P/src/rtl_p10/tools/nonconv_exec_depth.py --out $OUT/depth --mode lut4 --top 3 > $OUT/depth_lut4.log 2>&1
  grep -E "NONCONV-DEPTH: (mode|critical|INFO)" $OUT/depth_lut4.log
  if [[ $drc -eq 0 ]]; then echo "step depth: PASS (log $OUT/depth_gowin.log)"
  elif [[ $drc -eq 3 ]]; then echo "BLOCKED: yosys not found"; exit 4
  else echo "step depth: FAIL rc=$drc (log $OUT/depth_gowin.log)"; rc_all=1; fi
fi

if [[ $MUTANTS -eq 1 ]]; then
  $PYTHON -B $P/src/rtl_p10/tools/nonconv_exec_mutants.py --out $OUT/mut --vec $OUT/vec --jobs 2 > $OUT/mut.log 2>&1
  mrc=$?
  tail -4 $OUT/mut.log
  if [[ $mrc -eq 0 ]]; then echo "step mutants: PASS (log $OUT/mut.log)"
  else echo "step mutants: FAIL rc=$mrc (log $OUT/mut.log)"; rc_all=1; fi
fi
exit $rc_all
