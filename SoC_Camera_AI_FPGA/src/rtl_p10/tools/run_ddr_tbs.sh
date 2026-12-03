#!/bin/zsh
# Runner of the P10 DDR subsystem testbenches (lane D: arbiter, DMA, AHB64 bridge + CDC, VFB loop, traffic replay).
#
# usage: run_ddr_tbs.sh <arb|range|ahb|subsys|vfb|traffic|all|soak> [OUTDIR]
#   builds and runs with Icarus Verilog (iverilog -g2012 / vvp), nothing is written inside the package.
#   The DDR model is Verification/soc_sim/models/ddr3_native_model.v (included by path, never copied).
#   OUTDIR defaults to /tmp/eits_p10_ddr_tbs.  Each TB prints "TB_P10_<name>: PASS checks=N errors=0" or FAIL;
#   the script exits non-zero if any run is not PASS.
#   The AHB/CDC TB runs for several unrelated clock ratios/phases (hclk period, dclk period, hclk phase in ns).
#   `all` runs the regression (fixed seeds): arb (default, WST4_DEPTH=1, RQ_AW=5 variants), range, ahb (6 clock
#   variants), subsys, vfb, traffic (3 read latencies).  `soak` (not part of `all`) re-runs the arbiter TB (default and
#   WST4_DEPTH=1 + RQ_AW=5 configurations) and the subsystem TB with other random seeds (+SEEDX xors into every fixed
#   seed); SOAK_SEEDS="1 2 3" selects the seeds.
#   For quick turn-around: ONLY=<n> runs one AHB test group, VERBOSE=1 prints the reset test steps; JOBS=<n> limits the parallel simulations (default 6).
set -u
HERE=${0:A:h}
SRC=${HERE:h}
PKG=${SRC:h:h}
MODELS=$PKG/Verification/soc_sim/models
OUT=${2:-/tmp/eits_p10_ddr_tbs}
mkdir -p "$OUT"
rc_all=0

RTL=( "$SRC/eits_p10_ddr_subsys.v" "$SRC/eits_p10_ddr_arb.v" "$SRC/eits_p10_ddr_ctx.v"
      "$SRC/eits_p10_ddr_dataq.v" "$SRC/eits_p10_ddr_wstage.v" "$SRC/eits_p10_fifo.v"
      "$SRC/eits_p10_dma.v" "$SRC/eits_p10_ahb64_bridge.v" "$SRC/eits_p10_cdc_sync.v" )
ARBONLY=( "$SRC/eits_p10_ddr_arb.v" "$SRC/eits_p10_ddr_ctx.v" "$SRC/eits_p10_ddr_dataq.v"
          "$SRC/eits_p10_ddr_wstage.v" "$SRC/eits_p10_fifo.v" )
BRIDGE=( "$SRC/eits_p10_ahb64_bridge.v" "$SRC/eits_p10_cdc_sync.v" "${ARBONLY[@]}" )

# build <name> <top> <files...>  ->  $OUT/<name>.vvp
build() {
  local name=$1 top=$2; shift 2
  iverilog -g2012 -Wall -Wno-timescale -s "$top" -o "$OUT/$name.vvp" "$@" > "$OUT/$name.compile.log" 2>&1
  local rc=$?
  if [[ $rc -ne 0 ]]; then
    echo "$name: COMPILE_FAIL rc=$rc (log $OUT/$name.compile.log)" | tee -a "$OUT/summary.txt"
    rc_all=1; return 1
  fi
  return 0
}
# run <name> <tag> <plusargs...>   (runs are started in the background and collected by `collect`)
typeset -a PENDING
PENDING=()
run() {
  local name=$1 tag=$2; shift 2
  rm -f "$OUT/$tag.verdict"
  (
    ( cd "$OUT" && vvp -n "$OUT/$name.vvp" "$@" ) > "$OUT/$tag.run.log" 2>&1
    rc=$?
    line=$(grep -E "TB_P10_[A-Z0-9]+: (PASS|FAIL)" "$OUT/$tag.run.log" | tail -1)
    if [[ "$line" == *PASS* && $rc -eq 0 ]]; then ok=1; else ok=0; fi
    echo "$tag: rc=$rc ${line:-NO_VERDICT}" > "$OUT/$tag.verdict"
    echo $ok > "$OUT/$tag.ok"
  ) &
  PENDING+=("$tag")
  # at most JOBS simulations at a time
  while (( $(jobs -r | wc -l) >= ${JOBS:-6} )); do sleep 1; done
}
collect() {
  wait
  local t
  for t in $PENDING; do
    cat "$OUT/$t.verdict" | tee -a "$OUT/summary.txt"
    [[ "$(cat $OUT/$t.ok 2>/dev/null)" == 1 ]] || rc_all=1
  done
  PENDING=()
}

do_arb() {
  build arb tb_eits_p10_ddr_arb "$SRC/tb/tb_eits_p10_ddr_arb.v" "$MODELS/ddr3_native_model.v" "${ARBONLY[@]}" && run arb arb
  # same TB with the single-beat CPU write staging used by the subsystem (WST4_DEPTH = 1)
  iverilog -g2012 -Wall -Wno-timescale -s tb_eits_p10_ddr_arb -P tb_eits_p10_ddr_arb.WST4D=1 -o "$OUT/arb_w1.vvp" \
      "$SRC/tb/tb_eits_p10_ddr_arb.v" "$MODELS/ddr3_native_model.v" "${ARBONLY[@]}" > "$OUT/arb_w1.compile.log" 2>&1 && run arb_w1 arb_wst4_depth1
  # same TB with a 32-entry route queue (RQ_AW = 5): the latency-100 test saturates the in-order response routing
  iverilog -g2012 -Wall -Wno-timescale -s tb_eits_p10_ddr_arb -P tb_eits_p10_ddr_arb.RQAW=5 -o "$OUT/arb_rq5.vvp" \
      "$SRC/tb/tb_eits_p10_ddr_arb.v" "$MODELS/ddr3_native_model.v" "${ARBONLY[@]}" > "$OUT/arb_rq5.compile.log" 2>&1 && run arb_rq5 arb_routeq32
}
do_soak() {
  build arb tb_eits_p10_ddr_arb "$SRC/tb/tb_eits_p10_ddr_arb.v" "$MODELS/ddr3_native_model.v" "${ARBONLY[@]}" || return
  # second configuration: single-beat CPU write staging and a 32-entry route queue
  iverilog -g2012 -Wall -Wno-timescale -s tb_eits_p10_ddr_arb -P tb_eits_p10_ddr_arb.WST4D=1 -P tb_eits_p10_ddr_arb.RQAW=5 \
      -o "$OUT/arb_rq5w1.vvp" "$SRC/tb/tb_eits_p10_ddr_arb.v" "$MODELS/ddr3_native_model.v" "${ARBONLY[@]}" \
      > "$OUT/arb_rq5w1.compile.log" 2>&1 || { echo "arb_rq5w1: COMPILE_FAIL" | tee -a "$OUT/summary.txt"; rc_all=1; return; }
  build subsys tb_eits_p10_ddr_subsys "$SRC/tb/tb_eits_p10_ddr_subsys.v" "$MODELS/ddr3_native_model.v" "${RTL[@]}" || return
  local sx
  for sx in ${=SOAK_SEEDS:-1 2 3 5 8 13 21 34}; do
    run arb "arb_seedx$sx" "+SEEDX=$sx"
    run arb_rq5w1 "arb_rq5w1_seedx$sx" "+SEEDX=$sx"
    run subsys "subsys_seedx$sx" "+SEEDX=$sx"
  done
}
do_range() {
  build range tb_eits_p10_ddr_range "$SRC/tb/tb_eits_p10_ddr_range.v" "$SRC/tb/tb_eits_p10_ddr_sparse.v" "${ARBONLY[@]}" && run range range
}
do_ahb() {
  build ahb tb_eits_p10_ahb64_cdc "$SRC/tb/tb_eits_p10_ahb64_cdc.v" "$MODELS/ddr3_native_model.v" "${BRIDGE[@]}" || return
  local extra=()
  [[ -n ${ONLY:-} ]] && extra+=("+ONLY=$ONLY")
  [[ -n ${VERBOSE:-} ]] && extra+=("+VERBOSE=$VERBOSE")
  # hclk period, dclk period, hclk phase (ns): 50/100 MHz with several phases, a skewed one, unrelated ratios
  local v
  for v in "20.0 10.0 0.0" "20.0 10.0 3.3" "20.0 10.0 7.9" "21.7 9.3 0.0" "20.0 13.7 4.1" "18.3 10.0 2.0"; do
    set -- ${=v}
    run ahb "ahb_hp$1_dp$2_ph$3" "+HP=$1" "+DP=$2" "+PH=$3" "${extra[@]}"
  done
}
do_subsys() {
  build subsys tb_eits_p10_ddr_subsys "$SRC/tb/tb_eits_p10_ddr_subsys.v" "$MODELS/ddr3_native_model.v" "${RTL[@]}" && run subsys subsys
}
do_vfb() {
  build vfb tb_eits_p10_ddr_vfb "$SRC/tb/tb_eits_p10_ddr_vfb.v" "$MODELS/ddr3_native_model.v" "$MODELS/vfb_behav_model.v" \
        "$PKG/src/rtl_soc/vid/eits_vid_ddr_mon.v" "${RTL[@]}" && run vfb vfb
}
do_traffic() {
  build traffic tb_eits_p10_ddr_traffic "$SRC/tb/tb_eits_p10_ddr_traffic.v" "$MODELS/ddr3_native_model.v" "${RTL[@]}" || return
  local lat
  for lat in 0 8 16; do run traffic "traffic_lat$lat" "+LAT=$lat"; done
}

: > "$OUT/summary.txt"
case ${1:-all} in
  arb)     do_arb ;;
  range)   do_range ;;
  ahb)     do_ahb ;;
  subsys)  do_subsys ;;
  vfb)     do_vfb ;;
  traffic) do_traffic ;;
  all)     do_arb; do_range; do_ahb; do_subsys; do_vfb; do_traffic ;;
  soak)    do_soak ;;
  *) echo "usage: $0 <arb|range|ahb|subsys|vfb|traffic|all|soak> [OUTDIR]"; exit 2 ;;
esac
collect
echo "ddr tbs: $([[ $rc_all == 0 ]] && echo PASS || echo FAIL) (out=$OUT)"
exit $rc_all
