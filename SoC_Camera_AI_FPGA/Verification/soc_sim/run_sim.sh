#!/bin/zsh
# Simulation runner for the SoC integration RTL (iverilog). All outputs go to a scratch directory
# OUTSIDE the repository (argument 1, default /private/tmp/eits_cc/sim_<stamp>).
# Usage: sim/run_sim.sh [OUTDIR] [engine|exts|soc|fw|all|v1]   (v1 = camera top, long, not part of all; camera block alone: sim/run_cam_sim.sh)
set -u
HERE=${0:A:h}
REPO=${HERE:h:h:h:h}
OUT=${1:-/private/tmp/eits_cc/sim_$(date -u +%Y%m%dT%H%M%SZ)}
WHAT=${2:-all}
RTL=$REPO/hardware/fpga/rtl
SOC=$REPO/hardware/fpga/soc/rtl
mkdir -p "$OUT"
rc=0

python3 -B "$HERE/gen_vectors.py" "$OUT" || exit 2

if [[ $WHAT == engine || $WHAT == all ]]; then
  iverilog -g2012 -Wall -Wno-timescale -o "$OUT/tb_engine.vvp" \
    "$HERE/tb_engine_top.v" "$SOC/eits_engine_top.v" \
    "$RTL/eits_compute_array.v" "$RTL/eits_mac_pe.v" "$RTL/eits_dot16.v" "$RTL/eits_requant_lane.v" \
    2>&1 | tee "$OUT/engine_compile.log" | head -20
  ( cd "$OUT" && vvp -n tb_engine.vvp +VEC="$OUT/vectors.hex" ) | tee "$OUT/engine_run.log" | tail -25
  grep -q 'TB_ENGINE: PASS' "$OUT/engine_run.log" || rc=1
fi

if [[ $WHAT == exts || $WHAT == all ]]; then
  # three neural clock settings (half period 5/10/20 ns = 100/50/25 MHz) against the 50 MHz AHB clock
  for HALF in 5 10 20; do
    iverilog -g2012 -Wall -Wno-timescale -Ptb_exts_path.NEURAL_HALF_NS=$HALF -o "$OUT/tb_exts_$HALF.vvp" \
      "$HERE/tb_exts_path.v" "$SOC/eits_exts_ahb_slave.v" "$SOC/eits_apb_cdc.v" "$SOC/eits_sys_csr.v" \
      "$SOC/eits_engine_top.v" \
      "$RTL/eits_compute_array.v" "$RTL/eits_mac_pe.v" "$RTL/eits_dot16.v" "$RTL/eits_requant_lane.v" \
      2>&1 | tee "$OUT/exts_compile_$HALF.log" | head -20
    ( cd "$OUT" && vvp -n tb_exts_$HALF.vvp +VEC="$OUT/vectors.hex" ) | tee "$OUT/exts_run_$HALF.log" | tail -4
    grep -q 'TB_EXTS: PASS' "$OUT/exts_run_$HALF.log" || rc=1
  done
fi

if [[ $WHAT == soc || $WHAT == all ]]; then
  for MHZ in 100 80 67 25; do
    iverilog -g2012 -Wall -Wno-timescale -Ptb_soc_top.ENGINE_MHZ=$MHZ -o "$OUT/tb_soc_$MHZ.vvp" \
      "$HERE/tb_soc_top.v" "$HERE/models/ae350_stub.v" "$HERE/models/pll_stubs.v" \
      "$SOC/eits_soc_top.v" "$SOC/eits_clk_rst.v" "$SOC/eits_exts_ahb_slave.v" "$SOC/eits_apb_cdc.v" \
      "$SOC/eits_sys_csr.v" "$SOC/eits_ddr_h_term.v" "$SOC/eits_engine_top.v" \
      "$RTL/eits_compute_array.v" "$RTL/eits_mac_pe.v" "$RTL/eits_dot16.v" "$RTL/eits_requant_lane.v" \
      2>&1 | tee "$OUT/soc_compile_$MHZ.log" | head -20
    ( cd "$OUT" && vvp -n tb_soc_$MHZ.vvp +VEC="$OUT/vectors.hex" ) | tee "$OUT/soc_run_$MHZ.log" | tail -8
    grep -q 'TB_SOC_TOP(ENGINE_MHZ='$MHZ'): PASS' "$OUT/soc_run_$MHZ.log" || rc=1
  done
fi
if [[ $WHAT == fw || $WHAT == all ]]; then
  # RTL against the firmware's own self-test job table (C golden model results)
  FWD=$REPO/firmware/target/ae350_smoke
  cc -O1 -std=c11 -I"$FWD/src" -I"$FWD/tests" "$FWD/tests/host_jobs_dump.c" "$FWD/src/eits_jobs.c" "$FWD/src/eits_golden.c" -o "$OUT/host_jobs_dump" || exit 2
  "$OUT/host_jobs_dump" > "$OUT/jobs_dump.txt"
  NJ=$(python3 -B "$HERE/fwdump_to_vectors.py" "$OUT/jobs_dump.txt" "$OUT" | sed 's/jobs=//')
  iverilog -g2012 -Wno-timescale -Ptb_engine_top.NJOBS=$NJ -o "$OUT/tb_engine_fw.vvp" \
    "$HERE/tb_engine_top.v" "$SOC/eits_engine_top.v" \
    "$RTL/eits_compute_array.v" "$RTL/eits_mac_pe.v" "$RTL/eits_dot16.v" "$RTL/eits_requant_lane.v" || exit 2
  ( cd "$OUT" && vvp -n tb_engine_fw.vvp +VEC="$OUT/vectors_fw.hex" ) | tee "$OUT/fw_run.log" | tail -3
  grep -q 'TB_ENGINE: PASS' "$OUT/fw_run.log" || rc=1
fi

if [[ $WHAT == v1 ]]; then
  # V1-lite top (camera): long (about 10 minutes of CPU, 25 ms simulated: SCCB table + one frame)
  iverilog -g2012 -Wno-timescale -I"$SOC/cam" -o "$OUT/tb_soc_v1.vvp" \
    "$HERE/tb_soc_top_v1.v" "$SOC/eits_soc_top_v1.v" "$SOC/eits_clk_rst.v" "$SOC/eits_exts_ahb_slave.v" "$SOC/eits_apb_cdc.v" \
    "$SOC/eits_sys_csr.v" "$SOC/eits_ddr_h_term.v" "$SOC/eits_engine_top.v" \
    "$RTL/eits_compute_array.v" "$RTL/eits_mac_pe.v" "$RTL/eits_dot16.v" "$RTL/eits_requant_lane.v" \
    "$HERE/models/ae350_stub.v" "$HERE/models/pll_stubs.v" "$HERE/models/eits_cam_dvp_model.v" "$HERE/models/eits_cam_sccb_model.v" \
    "$SOC"/eits_cam_*.v "$SOC/cam/cmos_8_16bit.v" "$SOC/cam/i2c_master_top.v" "$SOC/cam/i2c_master_byte_ctrl.v" \
    "$SOC/cam/i2c_master_bit_ctrl.v" "$SOC/cam/lut_ov5640_rgb565_1280_720.v" "$SOC/cam/ov5640_cfg.v" || exit 2
  ( cd "$OUT" && vvp -n tb_soc_v1.vvp ) | tee "$OUT/soc_v1_run.log" | tail -4
  grep -q 'TB_SOC_TOP_V1: PASS' "$OUT/soc_v1_run.log" || rc=1
fi

echo "run_sim: out=$OUT rc=$rc"
exit $rc
