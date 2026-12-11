#!/bin/zsh
# P10 independent DV runner (DV-owned TBs, separate from src/rtl_p10/tb).
# Usage: p10/run_p10_tb.sh <abi|drain|seq|ddr|add_gen|up2x|mean6|mean2|traffic|event|add_pair|all> [OUTDIR]
set -u
HERE=${0:A:h}
SRC=${HERE:h:h}/src/rtl_p10
OUT=${2:-$(mktemp -d /tmp/eits_p10_dv.XXXXXX)}
[[ -n $OUT ]] || exit 2
OUT=${OUT:A}
mkdir -p "$OUT" || exit 2
rc_all=0
for tool in iverilog vvp; do
  command -v "$tool" >/dev/null 2>&1 || { echo "p10: BLOCKED $tool missing"; exit 4; }
done
# DDR subsystem closure (CR-P0-12 native UI, lane D) + the executable-standard models; the independent DDR TB
# (tb_p10_ddr.v) drives the subsystem with the unmodified native model and the VFB behavioural model.
MODELS=${HERE:h}/soc_sim/models
DDRF=( "$SRC/eits_p10_ddr_subsys.v" "$SRC/eits_p10_ddr_arb.v" "$SRC/eits_p10_ddr_ctx.v" "$SRC/eits_p10_ddr_dataq.v"
       "$SRC/eits_p10_ddr_wstage.v" "$SRC/eits_p10_dma.v" "$SRC/eits_p10_fifo.v" "$SRC/eits_p10_ahb64_bridge.v"
       "$SRC/eits_p10_cdc_sync.v" "$MODELS/ddr3_native_model.v" "$MODELS/vfb_behav_model.v"
       "$SRC/../rtl_soc/vid/eits_vid_ddr_mon.v" )

run_one() {
  local m=$1; shift
  local tb=$HERE/tb_p10_$m.v
  local vvp=$OUT/tb_p10_$m.vvp
  local tag=TB_P10_${(U)m}
  [[ $m == ddr ]] && tag=TB_P10_DDRNAT
  if [[ -e $vvp || -e $OUT/$m.compile.log || -e $OUT/$m.run.log ]]; then
    echo "p10_$m: output already exists in $OUT" >&2
    rc_all=1; return
  fi
  iverilog -g2012 -Wall -Wno-timescale -s tb_p10_$m -o "$vvp" "$tb" "$@" > "$OUT/$m.compile.log" 2>&1
  local rc=$?
  if [[ $rc -ne 0 ]]; then
    echo "p10_$m: COMPILE_FAIL rc=$rc (log $OUT/$m.compile.log)" | tee -a "$OUT/summary.txt"
    rc_all=1; return
  fi
  ( cd "$OUT" && vvp -n "$vvp" ) > "$OUT/$m.run.log" 2>&1
  rc=$?
  local line=$(grep -E "^$tag: (PASS|FAIL)([[:space:]]|$)" "$OUT/$m.run.log")
  echo "p10_$m: rc=$rc ${line:-NO_VERDICT}" | tee -a "$OUT/summary.txt"
  local pass_pattern="^$tag: PASS checks?=[1-9][0-9]* errors=0[[:blank:]]*$"
  [[ $rc -eq 0 && $line =~ $pass_pattern ]] || rc_all=1
}

case ${1:-all} in
  abi) run_one abi "$SRC/eits_p10_csr.v" "$SRC/eits_p10_prog_store.v" "$SRC/eits_p10_crc8_120.v" ;;
  drain) run_one drain "$SRC/eits_p10_output_drain.v" ;;
  seq) run_one seq "$SRC/eits_p10_sequencer.v" "$SRC/eits_p10_csr.v" \
        "$SRC/eits_p10_prog_store.v" "$SRC/eits_p10_crc8_120.v" ;;
  ddr) run_one ddr "${DDRF[@]}" ;;
  add_gen) run_one add_gen "$SRC/eits_p10_add_gen.v" \
        "$SRC/eits_p10_requant_lane_r2.v" "$SRC/../rtl_canonical/eits_add_vector.v" ;;
  up2x) run_one up2x "$SRC/eits_p10_upsample2x.v" ;;
  mean6) run_one mean6 "$SRC/eits_p10_mean6x6_frontend.v" \
        "$SRC/eits_p10_mean_vector.v" ;;
  mean2) run_one mean2 "$SRC/eits_p10_mean2_frontend.v" \
        "$SRC/../rtl_canonical/eits_mean_vector.v" ;;
  traffic) run_one traffic "$SRC/eits_p10_traffic.v" ;;
  event) run_one event "$SRC/eits_p10_event_spool.v" ;;
  add_pair) run_one add_pair "$SRC/../rtl_canonical/eits_add_pair_controller.v" \
        "$SRC/../rtl_canonical/eits_add_vector.v" ;;
  all)
    run_one abi "$SRC/eits_p10_csr.v" "$SRC/eits_p10_prog_store.v" "$SRC/eits_p10_crc8_120.v"
    run_one drain "$SRC/eits_p10_output_drain.v"
    run_one seq "$SRC/eits_p10_sequencer.v" "$SRC/eits_p10_csr.v" \
        "$SRC/eits_p10_prog_store.v" "$SRC/eits_p10_crc8_120.v"
    run_one ddr "${DDRF[@]}"
    run_one add_gen "$SRC/eits_p10_add_gen.v" \
        "$SRC/eits_p10_requant_lane_r2.v" "$SRC/../rtl_canonical/eits_add_vector.v"
    run_one up2x "$SRC/eits_p10_upsample2x.v"
    run_one mean6 "$SRC/eits_p10_mean6x6_frontend.v" \
        "$SRC/eits_p10_mean_vector.v"
    run_one mean2 "$SRC/eits_p10_mean2_frontend.v" \
        "$SRC/../rtl_canonical/eits_mean_vector.v"
    run_one traffic "$SRC/eits_p10_traffic.v"
    run_one event "$SRC/eits_p10_event_spool.v"
    run_one add_pair "$SRC/../rtl_canonical/eits_add_pair_controller.v" \
        "$SRC/../rtl_canonical/eits_add_vector.v"
    ;;
  *) echo "usage: $0 <abi|drain|seq|ddr|all> [OUTDIR]"; exit 2 ;;
esac
echo "p10: $([[ $rc_all == 0 ]] && echo PASS || echo FAIL) (out=$OUT)"
exit $rc_all
