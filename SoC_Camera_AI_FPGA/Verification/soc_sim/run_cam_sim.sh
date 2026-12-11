#!/bin/zsh
# Simulation runner for the camera front-end (eits_cam_sub, V1-lite) with iverilog.
# All outputs go to a scratch directory OUTSIDE the repository (argument 1, must be under /private/tmp or /tmp;
# default /private/tmp/eits_cc/cam_sim_<stamp>).
# Usage: sim/run_cam_sim.sh [OUTDIR] [sim|lint|all|cfg99|seq]      (default: sim)
#   sim    iverilog -g2012 -Wall -Wno-timescale, run tb_cam, prints "TB_CAM: PASS checks=N errors=0" or FAIL
#   lint   verilator --lint-only -Wall and a yosys hierarchy/check pass over the new RTL (if the tools exist)
#   all    sim + lint
#   cfg99  only the reset / power-sequencer / SCCB-configuration part of tb_cam (+CFG_ONLY) with the hardware SCCB
#          divider 99 instead of the SIM_FAST divider 19 (-DEITS_CAM_SIM_SCCB_FULL): ~70 s of CPU
#   seq    tb_cam_seq: the power sequencer with the real SIM_FAST=0 delays (51 ms simulated, prints TB_CAM_SEQ: PASS ...)
set -u
HERE=${0:A:h}
SOC=${HERE:h}                      # hardware/fpga/soc
RTL=$SOC/rtl
CAM=$RTL/cam
OUT=${1:-/private/tmp/eits_cc/cam_sim_$(date -u +%Y%m%dT%H%M%SZ)}
WHAT=${2:-sim}
case $OUT in
  /private/tmp/*|/tmp/*) ;;
  *) echo "run_cam_sim: OUTDIR must be under /private/tmp (got $OUT)"; exit 2 ;;
esac
mkdir -p "$OUT"
rc=0

# new RTL, in dependency-free order; verbatim predecessor files last
SRC_NEW=($RTL/eits_cam_sync2.v $RTL/eits_cam_rsync.v $RTL/eits_cam_ram.v $RTL/eits_cam_seq.v $RTL/eits_cam_pmeas.v \
         $RTL/eits_cam_cap.v $RTL/eits_cam_csr.v $RTL/eits_cam_sub.v)
SRC_PRED=($CAM/ov5640_cfg.v $CAM/lut_ov5640_rgb565_1280_720.v $CAM/i2c_master_top.v \
          $CAM/i2c_master_byte_ctrl.v $CAM/i2c_master_bit_ctrl.v $CAM/cmos_8_16bit.v)

if [[ $WHAT == sim || $WHAT == all ]]; then
  iverilog -g2012 -Wall -Wno-timescale -I "$CAM" -s tb_cam -o "$OUT/tb_cam.vvp" \
    "$HERE/tb_cam.v" "$HERE/models/eits_cam_dvp_model.v" "$HERE/models/eits_cam_sccb_model.v" \
    "$RTL/eits_exts_ahb_slave.v" $SRC_NEW $SRC_PRED \
    2>&1 | tee "$OUT/cam_compile.log" | head -30
  ( cd "$OUT" && time vvp -n tb_cam.vvp ) 2>&1 | tee "$OUT/cam_run.log" | tail -30
  grep -q 'TB_CAM: PASS' "$OUT/cam_run.log" || rc=1
fi

if [[ $WHAT == cfg99 ]]; then
  iverilog -g2012 -Wall -Wno-timescale -DEITS_CAM_SIM_SCCB_FULL -I "$CAM" -s tb_cam -o "$OUT/tb_cam_cfg99.vvp" \
    "$HERE/tb_cam.v" "$HERE/models/eits_cam_dvp_model.v" "$HERE/models/eits_cam_sccb_model.v" \
    "$RTL/eits_exts_ahb_slave.v" $SRC_NEW $SRC_PRED \
    2>&1 | tee "$OUT/cam_compile99.log" | head -30
  ( cd "$OUT" && time vvp -n tb_cam_cfg99.vvp +CFG_ONLY ) 2>&1 | tee "$OUT/cam_run99.log" | tail -12
  grep -q 'TB_CAM: PASS' "$OUT/cam_run99.log" || rc=1
fi

if [[ $WHAT == seq ]]; then
  iverilog -g2012 -Wall -Wno-timescale -I "$CAM" -s tb_cam_seq -o "$OUT/tb_cam_seq.vvp" \
    "$HERE/tb_cam_seq.v" $SRC_NEW $SRC_PRED \
    2>&1 | tee "$OUT/cam_seq_compile.log" | head -30
  ( cd "$OUT" && time vvp -n tb_cam_seq.vvp ) 2>&1 | tee "$OUT/cam_seq_run.log" | tail -12
  grep -q 'TB_CAM_SEQ: PASS' "$OUT/cam_seq_run.log" || rc=1
fi

if [[ $WHAT == lint || $WHAT == all ]]; then
  if command -v verilator >/dev/null; then
    # waived on purpose: PROCASSINIT (reg declaration initialisers = FPGA power-up values, kept in addition to the
    # resets so simulation never starts with X in a domain whose clock is not running), TIMESCALEMOD (the repo RTL has
    # no `timescale, the verbatim predecessor files do), DECLFILENAME (verbatim lut file name)
    verilator --lint-only -Wall -Wno-fatal -Wno-PROCASSINIT -Wno-TIMESCALEMOD -Wno-DECLFILENAME --top-module eits_cam_sub -I"$CAM" $SRC_NEW $SRC_PRED \
      > "$OUT/verilator_lint.log" 2>&1
    echo "verilator: warnings in new RTL: $(grep -c '^%Warning.*eits_cam_' "$OUT/verilator_lint.log")  (log: $OUT/verilator_lint.log)"
  fi
  if command -v yosys >/dev/null; then
    yosys -q -p "read_verilog -sv -I $CAM $SRC_NEW $SRC_PRED; hierarchy -check -top eits_cam_sub; proc; check -assert" \
      > "$OUT/yosys_check.log" 2>&1 && echo "yosys hierarchy -check + check -assert: OK" || { echo "yosys: problems, see $OUT/yosys_check.log"; rc=1; }
  fi
fi
echo "run_cam_sim: out=$OUT rc=$rc"
exit $rc
