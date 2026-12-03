#!/bin/zsh
# run_node_exec_tb.sh - build and run the eits_p10_node_exec testbench (RTL Plan P12-05, Verification Plan VM-16).
# Nothing is read from or written into the package other than reading sources: vectors, builds, logs and reports
# live below <outdir>, which must be outside the package and free of spaces.
#
# usage: run_node_exec_tb.sh <outdir> [--scen a,b,c] [--no-icarus] [--no-verilator] [--no-lint] [--no-area] [--jobs N]
#   --scen LIST     scenarios of tb_eits_p10_node_exec (smoke handshake prefetch order realrl random faults pending init resets full);
#                   default: all.  They are split into two groups that run concurrently (at most two simulations).
#   --no-icarus     skip the Icarus run of the smoke scenario (the reference simulator; ~25 s per 45 k cycles)
#   --no-verilator  skip the Verilator --binary --timing build and the long scenarios
#   --no-lint       skip Verilator -Wall --lint-only of eits_p10_node_exec.v
#   --no-area       skip the Yosys synth_gowin area estimate
# steps: gen_p10_bundle.sh (program + record bundle, checked) -> tools/node_exec_vectors.py (expected commands of the
#        generator's patch rule, issue order) -> vector directory -> Icarus build + smoke -> Verilator build + all
#        scenarios -> Verilator -Wall lint -> Yosys area estimate (synth_gowin -noiopads -nobram -nolutram -nowidelut).
# env:   GOWIN  Gowin EDA root (default /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE)
#        PYTHON python interpreter (default python3)
# exit:  0 only if every simulation that was run printed 'TB_P10_NODE_EXEC: PASS checks=N errors=0' and exited 0, the
#        lint has no warning and the vector generation succeeded.  3 generator/compile failure, 4 BLOCKED (tool or
#        vendor model missing, vendor model SHA mismatch).
set -u
setopt pipefail

HERE=${0:A:h}                       # <fpga>/src/rtl_p10/tools
RTL=${HERE:h}                       # <fpga>/src/rtl_p10
FPGA=${RTL:h:h}                     # <fpga>
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
PYTHON=${PYTHON:-python3}
export PYTHONDONTWRITEBYTECODE=1

OUTARG=""
SCEN="smoke,handshake,prefetch,order,realrl,random,faults,pending,init,resets,full"
DO_ICARUS=1 DO_VL=1 DO_LINT=1 DO_AREA=1 JOBS=4
while (( $# )); do
  case $1 in
    --scen) SCEN=${2:?--scen needs a list}; shift 2 ;;
    --no-icarus) DO_ICARUS=0; shift ;;
    --no-verilator) DO_VL=0; shift ;;
    --no-lint) DO_LINT=0; shift ;;
    --no-area) DO_AREA=0; shift ;;
    --jobs) JOBS=${2:?--jobs needs a number}; shift 2 ;;
    -h|--help) sed -n '2,24p' $0; exit 0 ;;
    -*) echo "run_node_exec_tb.sh: unknown option $1" >&2; exit 2 ;;
    *) if [[ -z $OUTARG ]]; then OUTARG=$1; else echo "run_node_exec_tb.sh: more than one <outdir>" >&2; exit 2; fi; shift ;;
  esac
done
[[ -n $OUTARG ]] || { echo "usage: run_node_exec_tb.sh <outdir> [options]" >&2; exit 2; }

for tool in iverilog vvp verilator yosys $PYTHON shasum; do
  command -v $tool > /dev/null || { echo "BLOCKED: $tool not found"; exit 4; }
done
PRIM=$GOWIN/simlib/gw5a/prim_sim.v
[[ -r $PRIM ]] || { echo "BLOCKED: vendor BSRAM simulation model $PRIM not readable"; exit 4; }
PIN=$FPGA/Verification/pins/prim_sim.sha256
if [[ -r $PIN ]]; then
  got=$(shasum -a 256 "$PRIM" | cut -c1-64); want=$(cut -c1-64 "$PIN")
  [[ $got == $want ]] || { echo "BLOCKED: vendor model SHA-256 mismatch (got $got, pinned $want)"; exit 4; }
fi

mkdir -p $OUTARG || exit 3
OUT=${OUTARG:A}
if [[ $OUT == *[[:space:]]* ]]; then
  echo "run_node_exec_tb.sh: <outdir> must not contain spaces ($OUT); use a path such as /tmp/eits_nx_tb" >&2
  exit 2
fi
case $OUT in
  ${FPGA:A}|${FPGA:A}/*) echo "run_node_exec_tb.sh: refusing to write inside the package ($OUT)" >&2; exit 2 ;;
esac
# the package path contains spaces: every tool sees it through this alias
ln -sfn "$FPGA" $OUT/pkg
P=$OUT/pkg
echo "node_exec TB: out=$OUT package=$FPGA scenarios=$SCEN"

# ---------------------------------------------------------------- vectors
mkdir -p $OUT/bundle $OUT/vec $OUT/vecdir
if ! sh $P/firmware/target/ae350_smoke/tools/gen_p10_bundle.sh --no-c-check --no-repro $OUT/bundle > $OUT/gen_bundle.log 2>&1; then
  tail -5 $OUT/gen_bundle.log; echo "FAIL: bundle generation (see $OUT/gen_bundle.log)"; exit 3
fi
tail -2 $OUT/gen_bundle.log
if ! $PYTHON -B $P/src/rtl_p10/tools/node_exec_vectors.py --repo-root $P --program-bundle $OUT/bundle/program.bundle \
     --out $OUT/vec > $OUT/gen_vec.log 2>&1; then
  tail -5 $OUT/gen_vec.log; echo "FAIL: vector generation (see $OUT/gen_vec.log)"; exit 3
fi
cat $OUT/gen_vec.log
for f in desc.hex param.hex stage.hex256 bundle.hex256 exp_cmd.hex exp_desc.hex exp_meta.hex exp_frame.hex; do
  ln -sfn $OUT/bundle/hex/$f $OUT/vecdir/$f
done
for f in nx_cmd.hex nx_proof.hex nx_info.hex nx_node.hex nx_mask.hex; do ln -sfn $OUT/vec/$f $OUT/vecdir/$f; done

# ---------------------------------------------------------------- file lists
RTLF=($P/src/rtl_p10/eits_p10_node_exec.v $P/src/rtl_p10/eits_p10_sequencer.v $P/src/rtl_p10/eits_p10_csr.v
      $P/src/rtl_p10/eits_p10_prog_store.v $P/src/rtl_p10/eits_p10_crc8_120.v $P/src/rtl_p10/eits_p10_dp_reset.v
      $P/src/rtl_p10/eits_p10_conv_parent.v $P/src/rtl_p10/eits_p10_record_loader.v $P/src/rtl_canonical/eits_output_store.v
      $P/src/rtl_canonical/eits_output_store_core.v $PRIM)
TBF=($P/src/rtl_p10/tb/tb_eits_p10_nx_stub_rl.v $P/src/rtl_p10/tb/tb_eits_p10_nx_stub_wl.v
     $P/src/rtl_p10/tb/tb_eits_p10_nx_stub_sl.v $P/src/rtl_p10/tb/tb_eits_p10_nx_stub_tw.v
     $P/src/rtl_p10/tb/tb_eits_p10_nx_stub_tc.v $P/src/rtl_p10/tb/tb_eits_p10_nx_stub_nc.v
     $P/src/rtl_p10/tb/tb_eits_p10_nx_stub_ddr.v
     $P/src/rtl_p10/tb/tb_eits_p10_node_exec.v)
RC=0
typeset -a PIDS

verdict() {   # verdict <log> <label>
  local v=$(grep '^TB_P10_NODE_EXEC:' $1 | tail -1)
  [[ -n $v ]] || v="TB_P10_NODE_EXEC: FAIL no verdict line in $1"
  echo "$2: $v"
  [[ $v == *"PASS checks="*"errors=0"* ]]
}

# ---------------------------------------------------------------- Icarus (reference simulator, smoke)
if (( DO_ICARUS )); then
  iverilog -g2012 -Wall -Wno-timescale -s tb_eits_p10_node_exec -o $OUT/nx_icarus.vvp $RTLF $TBF > $OUT/icarus_compile.log 2>&1
  CRC=$?
  echo "iverilog rc=$CRC warnings outside vendor/canonical files: $(grep 'warning:' $OUT/icarus_compile.log | grep -v 'prim_sim.v' | grep -vc 'rtl_canonical') log=$OUT/icarus_compile.log"
  if (( CRC != 0 )); then tail -20 $OUT/icarus_compile.log; echo "FAIL: Icarus compile"; exit 3; fi
  ( cd $OUT && vvp -n nx_icarus.vvp +VECDIR=$OUT/vecdir +SCEN=smoke > $OUT/run_icarus_smoke.log 2>&1 ) &
  PIDS+=($!)
fi

# ---------------------------------------------------------------- Verilator build
if (( DO_VL )); then
  verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNOPTFLAT \
    --top-module tb_eits_p10_node_exec -Mdir $OUT/vl --x-assign 0 --x-initial 0 -j $JOBS $RTLF $TBF > $OUT/verilator_build.log 2>&1
  VRC=$?
  if (( VRC != 0 )); then tail -20 $OUT/verilator_build.log; echo "FAIL: Verilator build (see $OUT/verilator_build.log)"; exit 3; fi
  echo "verilator build ok (log $OUT/verilator_build.log)"
  EXE=$OUT/vl/Vtb_eits_p10_node_exec
  # two groups, at most two simulations of ours at the same time (the Icarus smoke is the first)
  typeset -a GA GB
  GA=() GB=()
  for s in ${(s:,:)SCEN}; do
    case $s in
      full|faults) GA+=($s) ;;
      *) GB+=($s) ;;
    esac
  done
  GROUPS_RUN=()
  [[ -n "${GA[*]}" ]] && GROUPS_RUN+=(${(j:,:)GA})
  [[ -n "${GB[*]}" ]] && GROUPS_RUN+=(${(j:,:)GB})
  for g in $GROUPS_RUN; do
    ( cd $OUT && $EXE +VECDIR=$OUT/vecdir +SCEN=$g > $OUT/run_verilator_${g//,/_}.log 2>&1 ) &
    PIDS+=($!)
    # at most two at a time: wait for the oldest when two are running
    (( ${#PIDS} >= 2 )) && { wait ${PIDS[1]}; PIDS=(${PIDS[2,-1]}) }
  done
fi
for pid in $PIDS; do wait $pid; done

if (( DO_ICARUS )); then
  verdict $OUT/run_icarus_smoke.log "icarus   smoke" || RC=1
  grep -E '^(SCEN|INFO stats|INFO timing)' $OUT/run_icarus_smoke.log | head -4
fi
if (( DO_VL )); then
  for g in $GROUPS_RUN; do
    L=$OUT/run_verilator_${g//,/_}.log
    verdict $L "verilator $g" || RC=1
    grep -E '^(SCEN .*(PASS|FAIL)|INFO (stats|timing|reset coverage|faults))' $L | head -12
  done
fi

# ---------------------------------------------------------------- lint
if (( DO_LINT )); then
  verilator --lint-only -Wall --top-module eits_p10_node_exec $P/src/rtl_p10/eits_p10_node_exec.v > $OUT/lint.log 2>&1
  NW=$(grep -cE '^%(Warning|Error)' $OUT/lint.log)
  echo "verilator -Wall --lint-only eits_p10_node_exec.v: $NW warnings/errors (log $OUT/lint.log)"
  (( NW == 0 )) || { RC=1; head -20 $OUT/lint.log }
fi

# ---------------------------------------------------------------- area estimate (Yosys analogue of the contract's numbers)
# A: synth_gowin -nowidelut (the flags of the contract's analogue, LUT-RAM mapping allowed: the 84-entry page table
#    becomes RAM16SDP4 cells); B: the same with -nolutram (every memory bit a flip-flop, upper bound).
if (( DO_AREA )); then
  for V in lutram nolutram; do
    if [[ $V == lutram ]]; then YF="-nobram -nowidelut"; else YF="-nobram -nolutram -nowidelut"; fi
    yosys -q -p "read_verilog -sv $P/src/rtl_p10/eits_p10_node_exec.v; synth_gowin -top eits_p10_node_exec -noiopads $YF; tee -o $OUT/area_$V.stat stat" > $OUT/area_$V.log 2>&1 \
      || { echo "FAIL: yosys $V (see $OUT/area_$V.log)"; RC=1 }
    grep -ciE 'latch' $OUT/area_$V.log > $OUT/area_${V}_latch.count
    $PYTHON -B - $OUT/area_$V.stat $V <<'PYEOF'
import re, sys
txt = open(sys.argv[1]).read()
cells = {}
idx = txt.rfind('design hierarchy')
sec = txt[idx:] if idx >= 0 else txt
for line in sec.splitlines():
    m = re.match(r'^\s+(\d+)\s+(\S+)\s*$', line)
    if m:
        cells[m.group(2)] = cells.get(m.group(2), 0) + int(m.group(1))
lut = sum(v for k, v in cells.items() if k.startswith('LUT'))
ff = sum(v for k, v in cells.items() if k.startswith('DFF'))
ram = sum(v for k, v in cells.items() if 'RAM' in k or 'BSRAM' in k)
dsp = sum(v for k, v in cells.items() if 'MULT' in k or 'DSP' in k)
print("area estimate %s (yosys synth_gowin analogue, planning value only): LUT %d (LUT1-4), ALU %d, FF %d, RAM16/BSRAM %d, DSP %d"
      % (sys.argv[2], lut, cells.get('ALU', 0), ff, ram, dsp))
PYEOF
  done
  echo "yosys latch mentions in the synthesis logs: lutram $(cat $OUT/area_lutram_latch.count), nolutram $(cat $OUT/area_nolutram_latch.count)"
fi

echo "logs: $OUT"
if (( RC == 0 )); then echo "NODE_EXEC TB RUN: PASS"; else echo "NODE_EXEC TB RUN: FAIL"; fi
exit $RC
