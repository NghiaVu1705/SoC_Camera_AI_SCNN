#!/bin/zsh
# Differential simulation of RTL timing variants against the frozen originals (iverilog).
#   sim/run_variant_sim.sh OUTDIR [requant|array|all]
# requant: eits_requant_lane (rtl/) renamed *_ref  vs  soc/rtl_variants/eits_requant_lane_ar4.v
# array  : the engine testbench (tb_engine_top) with the array variant given in $EITS_ARRAY_FILE
set -u
HERE=${0:A:h}
REPO=${HERE:h:h:h:h}
OUT=${1:-/private/tmp/eits_cc/variant_sim_$(date -u +%Y%m%dT%H%M%SZ)}
WHAT=${2:-all}
RTL=$REPO/hardware/fpga/rtl
VAR=$REPO/hardware/fpga/soc/rtl_variants
mkdir -p "$OUT"
rc=0
if [[ $WHAT == requant || $WHAT == all ]]; then
  sed 's/module eits_requant_lane/module eits_requant_lane_ref/' "$RTL/eits_requant_lane.v" > "$OUT/eits_requant_lane_ref.v"
  iverilog -g2012 -Wall -Wno-timescale -o "$OUT/tb_requant.vvp" "$HERE/tb_requant_ar4.v" \
    "$OUT/eits_requant_lane_ref.v" "$VAR/eits_requant_lane_ar4.v" 2>&1 | head -20
  ( cd "$OUT" && vvp -n tb_requant.vvp ) | tee "$OUT/requant_run.log" | tail -12
  grep -q 'TB_REQUANT_AR4: PASS' "$OUT/requant_run.log" || rc=1
fi
if [[ $WHAT == requant_ns || $WHAT == all ]]; then
  # no-stall variant: only valid for streams that are always acknowledged (STALLS=0)
  sed 's/module eits_requant_lane/module eits_requant_lane_ref/' "$RTL/eits_requant_lane.v" > "$OUT/eits_requant_lane_ref.v"
  iverilog -g2012 -Wall -Wno-timescale -Ptb_requant_ar4.STALLS=0 -o "$OUT/tb_requant_ns.vvp" "$HERE/tb_requant_ar4.v" \
    "$OUT/eits_requant_lane_ref.v" "$VAR/eits_requant_lane_ar4_ns.v" 2>&1 | head -20
  ( cd "$OUT" && vvp -n tb_requant_ns.vvp ) | tee "$OUT/requant_ns_run.log" | tail -6
  grep -q 'TB_REQUANT_AR4: PASS' "$OUT/requant_ns_run.log" || rc=1
fi
echo "run_variant_sim: out=$OUT rc=$rc"
exit $rc
