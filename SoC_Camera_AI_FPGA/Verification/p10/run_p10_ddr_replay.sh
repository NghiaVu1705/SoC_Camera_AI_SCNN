#!/bin/zsh
# P10 DDR traffic replay runner (Verification Plan 'Native UI DDR3 va cau CPU': the G2 feasibility measurement).
# Usage: p10/run_p10_ddr_replay.sh [OUTDIR]
#   env  SIM=verilator|icarus   simulator of the matrix runs (default verilator when installed: 50x faster, identical
#                               numbers; the iverilog build of the DDRF closure always runs one short cross-check)
#        QUICK=1                reduced matrix (coarse L=16 only + helmet)     SELFTEST=0  skip the generator self-test
#        JOBS=n                 parallel simulations (default 2)               CPUPER=n    CPU poll period (default 400)
# Generates the traces with Verification/oracle/ddr_replay_ref.py, builds tb_p10_ddr_replay (eits_p10_ddr_arb + the
# unmodified ddr3_native_model / vfb_behav_model), runs  read latency 0/8/16 x video off/nominal/1.5x  for the coarse lap
# (paced = compute gaps and 50 MHz engine ports, ddr_only = no gaps and unthrottled ports) and the helmet/plate/OCR jobs
# at nominal video, prints the REPLAY table.  Last line: TB_P10_REPLAY: PASS|FAIL checks=N errors=E.
set -u
HERE=${0:A:h}
FPGA=${HERE:h:h}
OUT=${1:-/tmp/eits_p10_ddr_replay}
SIM=${SIM:-}
QUICK=${QUICK:-0}
JOBS=${JOBS:-2}
CPUPER=${CPUPER:-400}
SELFTEST=${SELFTEST:-1}
# the package path may contain blanks (iCloud): work through a blank-free alias
if [[ "$FPGA" == *" "* ]]; then
  ALIAS=/tmp/eits_replay_pkg_$$
  ln -s "${FPGA:h}" "$ALIAS" && FPGA=$ALIAS/${FPGA:t}
  trap 'rm -f "$ALIAS"' EXIT
fi
SRC=$FPGA/src/rtl_p10
MODELS=$FPGA/Verification/soc_sim/models
TB=$HERE/tb_p10_ddr_replay.v
GEN=$FPGA/Verification/oracle/ddr_replay_ref.py
mkdir -p "$OUT/build" || exit 2
: > "$OUT/commands.txt"
rc_all=0
note() { echo "$@" | tee -a "$OUT/summary.txt"; }
: > "$OUT/summary.txt"
logcmd() { echo "$1 | rc=$2 | log=$3" >> "$OUT/commands.txt"; }

[[ -z "$SIM" ]] && { command -v verilator > /dev/null && SIM=verilator || SIM=icarus; }

# DDR subsystem closure of run_p10_tb.sh (the arbiter and its helpers are inside it) + the executable-standard models
DDRF=( "$SRC/eits_p10_ddr_subsys.v" "$SRC/eits_p10_ddr_arb.v" "$SRC/eits_p10_ddr_ctx.v" "$SRC/eits_p10_ddr_dataq.v"
       "$SRC/eits_p10_ddr_wstage.v" "$SRC/eits_p10_dma.v" "$SRC/eits_p10_fifo.v" "$SRC/eits_p10_ahb64_bridge.v"
       "$SRC/eits_p10_cdc_sync.v" "$MODELS/ddr3_native_model.v" "$MODELS/vfb_behav_model.v"
       "$FPGA/src/rtl_soc/vid/eits_vid_ddr_mon.v" )
VLF=( "$SRC/eits_p10_ddr_arb.v" "$SRC/eits_p10_ddr_ctx.v" "$SRC/eits_p10_ddr_dataq.v" "$SRC/eits_p10_ddr_wstage.v"
      "$SRC/eits_p10_fifo.v" "$MODELS/ddr3_native_model.v" "$MODELS/vfb_behav_model.v" )

# ---- 1. generator self-test
if [[ "$SELFTEST" == 1 ]]; then
  python3 -B "$GEN" --selftest > "$OUT/selftest.log" 2>&1; rc=$?
  logcmd "python3 -B ddr_replay_ref.py --selftest" $rc "$OUT/selftest.log"
  note "selftest: rc=$rc $(tail -1 "$OUT/selftest.log")"
  [[ $rc -eq 0 ]] || rc_all=1
fi

# ---- 2. traces
typeset -A TRW
gen_trace() {   # job layout coalesce [variant [generator args]]
  local job=$1 layout=$2 coal=$3 var=${4:-} gargs=${5:-}
  local tag="${job}_${layout}_${coal}${var:+_$var}"
  python3 -B "$GEN" --job $job --layout $layout --coalesce $coal --rq-max 8 ${=gargs} --out "$OUT/$tag.trace" --json "$OUT/$tag.json" > "$OUT/$tag.gen.log" 2>&1
  local rc=$?
  logcmd "ddr_replay_ref.py --job $job --layout $layout --coalesce $coal --rq-max 8 $gargs" $rc "$OUT/$tag.gen.log"
  [[ $rc -eq 0 ]] || { note "generator FAILED for $tag (rc=$rc)"; rc_all=1; }
  TRW[$tag]=$(grep -o "([0-9]* words)" "$OUT/$tag.gen.log" | tr -dc '0-9')
}
gen_trace coarse chw run
gen_trace helmet chw run
if [[ "$QUICK" != 1 ]]; then
  gen_trace plate chw run; gen_trace ocr chw run
  gen_trace coarse interleaved run; gen_trace coarse chw seg
  gen_trace coarse chw run rq16 "--rq-max 16"
  gen_trace coarse chw run pnode "--params node"
  for j in helmet plate ocr; do gen_trace $j chw seg; gen_trace $j interleaved run; done
fi

# ---- 3. builds
build_icarus() {
  iverilog -g2012 -Wall -Wno-timescale -s tb_p10_ddr_replay -o "$OUT/build/replay.vvp" "$TB" "${DDRF[@]}" > "$OUT/build/icarus.log" 2>&1
  local rc=$?; logcmd "iverilog -g2012 ... $TB DDRF" $rc "$OUT/build/icarus.log"
  return $rc
}
build_verilator() {
  ( cd "$OUT/build" && verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD --top-module tb_p10_ddr_replay \
      -Mdir vl_obj -o replay_vl -O1 "$TB" "${VLF[@]}" ) > "$OUT/build/verilator.log" 2>&1
  local rc=$?; logcmd "verilator --binary --timing ... $TB arbiter closure" $rc "$OUT/build/verilator.log"
  return $rc
}
build_icarus || { note "iverilog build FAILED (see $OUT/build/icarus.log)"; rc_all=1; }
if [[ "$SIM" == verilator ]]; then
  build_verilator || { note "verilator build FAILED, falling back to icarus"; SIM=icarus; }
fi
note "simulator for the matrix: $SIM"

# ---- 4. runs
printf "tag\tjob\tlayout\tcoal\tlat\tvideo\tmode\textra\trc\n" > "$OUT/manifest.tsv"
run_sim() {   # tag job layout coal lat video mode extra-name extra-plusargs [simulator [trace key]]
  local tag=$1 job=$2 layout=$3 coal=$4 lat=$5 video=$6 mode=$7 xname=$8 xargs=$9 sim=${10:-$SIM} trk=${11:-${2}_${3}_${4}}
  local tr="$OUT/$trk.trace" words=${TRW[$trk]}
  # the first occurrence of a plusarg wins, so the per-run extras go first
  local pargs="$xargs +TRACE=$tr +TRWORDS=$words +LAT=$lat +VIDEO=$video +CPUPER=$CPUPER +TSTART=30000 +MAXCYC=60000000"
  [[ "$mode" == paced ]] && pargs="$pargs +PACE=1 +ENGDIV=2" || pargs="$pargs +PACE=0 +ENGDIV=1"
  local rc
  if [[ "$sim" == verilator ]]; then
    ( cd "$OUT" && "$OUT/build/vl_obj/replay_vl" ${=pargs} ) > "$OUT/$tag.log" 2>&1; rc=$?
  else
    ( cd "$OUT" && vvp -n "$OUT/build/replay.vvp" ${=pargs} ) > "$OUT/$tag.log" 2>&1; rc=$?
  fi
  printf "%s\t%s\t%s\t%s\t%d\t%d\t%s\t%s\t%d\n" "$tag" "$job" "$layout" "$coal" $lat $video $mode "${xname:--}" $rc >> "$OUT/manifest.tsv"
  logcmd "$sim $pargs" $rc "$OUT/$tag.log"
}
typeset -a PIDS
wait_slot() {   # block until fewer than JOBS simulations are running (jobs -r does not work inside $( ) in zsh)
  local alive p
  while true; do
    alive=()
    for p in $PIDS; do kill -0 $p 2> /dev/null && alive+=($p); done
    PIDS=($alive)
    (( ${#PIDS} < JOBS )) && break
    sleep 1
  done
}
queue() {   # job layout coal lat video mode [xname xargs [trace key]]
  local job=$1 layout=$2 coal=$3 lat=$4 video=$5 mode=$6 xname=${7:-} xargs=${8:-} trk=${9:-${1}_${2}_${3}}
  local tag="${job}_${layout}_${coal}_L${lat}_V${video}_${mode}${xname:+_$xname}"
  wait_slot
  run_sim "$tag" $job $layout $coal $lat $video $mode "$xname" "$xargs" $SIM $trk &
  PIDS+=($!)
}
if [[ "$QUICK" == 1 ]]; then
  for mode in paced ddr_only; do
    queue coarse chw run 16 100 $mode
    queue helmet chw run 16 100 $mode
  done
else
  for lat in 0 8 16; do
    for video in 0 100 150; do
      for mode in paced ddr_only; do queue coarse chw run $lat $video $mode; done
    done
    for job in helmet plate ocr; do
      for mode in paced ddr_only; do queue $job chw run $lat 100 $mode; done
    done
  done
  # sensitivity of the pattern and of the DDR model (nominal video)
  for mode in paced ddr_only; do
    for lat in 0 8 16; do
      queue coarse interleaved run $lat 100 $mode
      queue coarse chw seg $lat 100 $mode
    done
    queue coarse chw run 16 100 $mode ideal_ready "+PCMD=256 +PDATA=256 +REFON=0"
    queue coarse chw run 16 100 $mode rq16 "" coarse_chw_run_rq16
    queue coarse chw run 16 100 $mode pnode "" coarse_chw_run_pnode
    for j in helmet plate ocr; do
      queue $j chw seg 16 100 $mode
      queue $j interleaved run 16 100 $mode
    done
  done
  # what the DDR side costs inside the paced lap: no video + ideal DDR readiness (best case) and engine ports at UI rate
  queue coarse chw run 0 0 paced bestddr "+PCMD=256 +PDATA=256 +REFON=0"
  queue coarse chw run 16 100 paced fastports "+RQDIV=1 +SINKDIV=1 +WRDIV=1"
  queue coarse chw run 16 100 paced bestddr_fastports "+PCMD=256 +PDATA=256 +REFON=0 +RQDIV=1 +SINKDIV=1 +WRDIV=1"
  # DDR efficiency sweep (the model has no row/bank timing: a real IP will accept fewer commands per cycle than the default
  # 200/256 ready probability with refresh = 0.75): paced coarse lap, nominal video, L=16
  for p in 160 128 96; do queue coarse chw run 16 100 paced rdy$p "+PCMD=$p +PDATA=$p"; done
  queue coarse chw run 16 100 ddr_only rdy128 "+PCMD=128 +PDATA=128"
  # heavy CPU: client-4 reads back to back (the head drain of Spec 9.1: 115-230 k single-beat reads per lap)
  for mode in paced ddr_only; do queue coarse chw run 16 100 $mode heavycpu "+CPUPER=1"; done
fi
wait
# cross-check: iverilog and the matrix simulator must give identical numbers (helmet always, plate unless QUICK)
if [[ "$SIM" == verilator && -f "$OUT/build/replay.vvp" ]]; then
  xjobs=(helmet); [[ "$QUICK" != 1 ]] && xjobs=(helmet plate)
  for xj in $xjobs; do
    run_sim ${xj}_chw_run_L16_V100_paced_xcheck $xj chw run 16 100 paced xcheck "" icarus
    a=$(grep "^REPLAY lap_cycles" "$OUT/${xj}_chw_run_L16_V100_paced.log" | head -1)
    b=$(grep "^REPLAY lap_cycles" "$OUT/${xj}_chw_run_L16_V100_paced_xcheck.log" | head -1)
    if [[ -n "$a" && "$a" == "$b" ]]; then note "xcheck $xj: iverilog == verilator ($a)"
    else note "xcheck $xj: MISMATCH iverilog [$b] vs verilator [$a]"; rc_all=1; fi
  done
fi

# ---- 5. table and verdict
python3 -B "$GEN" --report "$OUT" > "$OUT/replay_table.txt" 2>&1; rc=$?
logcmd "python3 -B ddr_replay_ref.py --report $OUT" $rc "$OUT/replay_table.txt"
cat "$OUT/replay_table.txt"
[[ $rc -eq 0 ]] || rc_all=1
checks=0; errors=0
for f in "$OUT"/*.log; do
  line=$(grep -E "^TB_P10_REPLAY: (PASS|FAIL)" "$f" 2> /dev/null | tail -1)
  [[ -z "$line" ]] && continue
  c=${${line##*checks=}%% *}; e=${line##*errors=}; e=${e%% *}
  checks=$((checks + c)); errors=$((errors + e))
  [[ "$line" == *PASS* ]] || echo "run failed: $f: $line"
done
while read -r tag job layout coal lat video mode extra rc; do
  [[ "$tag" == tag ]] && continue
  [[ "$rc" == 0 ]] || { rc_all=1; errors=$((errors + 1)); echo "run rc=$rc: $tag"; }
done < "$OUT/manifest.tsv"
[[ $rc_all -eq 0 && $errors -eq 0 ]] && res=PASS || res=FAIL
echo "TB_P10_REPLAY: $res checks=$checks errors=$errors"
[[ "$res" == PASS ]] && exit 0 || exit 1
