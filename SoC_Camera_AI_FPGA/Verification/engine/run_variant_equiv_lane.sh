#!/bin/zsh
# run_variant_equiv_lane.sh - ordered-stream equivalence TBs for the small P10 arithmetic variants.
#
#   tb_p10_requant_lane_equiv : eits_p10_requant_lane  vs canonical eits_requant_lane  (TAG_W = 32)
#   tb_p10_lif_vector_equiv   : eits_p10_lif_vector    vs canonical eits_lif_vector
#
# Both tops live in Verification/engine/tb_p10_variant_equiv_lane.v.  Nothing is written into the package.
# Usage: run_variant_equiv_lane.sh [OUTDIR]      Exit 0 only if every seed of both tops passes.
set -u
HERE=${0:A:h}; FPGA=${HERE:h:h}
SRC=${EITS_SRC:-$FPGA/src}
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
OUT=${1:-/tmp/eits_variant_equiv}; OUT=${OUT:A}
[[ $OUT == *" "* ]] && { print -u2 "OUTDIR must not contain spaces"; exit 2; }
mkdir -p $OUT/logs
PRIM=$GOWIN/simlib/gw5a/prim_sim.v
[[ -r $PRIM ]] || { print "BLOCKED: $PRIM not found"; exit 3; }
TB=$FPGA/Verification/engine/tb_p10_variant_equiv_lane.v
rc=0
iverilog -g2012 -Wno-timescale -s tb_p10_requant_lane_equiv -o $OUT/rl.vvp \
    $TB $SRC/rtl_canonical/eits_requant_lane.v $SRC/rtl_p10/eits_p10_requant_lane.v $PRIM \
    > $OUT/logs/01_compile_rl.log 2>&1 || { print "COMPILE rl: FAIL"; exit 1; }
iverilog -g2012 -Wno-timescale -s tb_p10_mean_vector_equiv -o $OUT/mv.vvp \
    $FPGA/Verification/engine/tb_p10_mean_vector_equiv.v \
    $SRC/rtl_canonical/eits_mean_vector.v $SRC/rtl_p10/eits_p10_mean_vector.v $PRIM \
    > $OUT/logs/02b_compile_mv.log 2>&1 || { print "COMPILE mv: FAIL"; exit 1; }
iverilog -g2012 -Wno-timescale -s tb_p10_lif_vector_equiv -o $OUT/lv.vvp \
    $TB $SRC/rtl_canonical/eits_lif_vector.v $SRC/rtl_canonical/eits_lif_lane.v \
    $SRC/rtl_p10/eits_p10_lif_vector.v $PRIM \
    > $OUT/logs/02_compile_lv.log 2>&1 || { print "COMPILE lv: FAIL"; exit 1; }
print "COMPILE: ok"
for s in 1 2 3 4; do
  ( cd $OUT && timeout 900 vvp -n rl.vvp +SEED=$s +N=400 ) > $OUT/logs/03_rl_s$s.log 2>&1
  v=$(grep -E "^TB_P10_RL_EQ: (PASS|FAIL) " $OUT/logs/03_rl_s$s.log | tail -1)
  print "RL seed=$s: ${v:-no verdict}"; [[ $v == *PASS* ]] || rc=1
done
for s in 1 2 3 4; do
  ( cd $OUT && timeout 900 vvp -n mv.vvp +SEED=$s +N=400 ) > $OUT/logs/05_mv_s$s.log 2>&1
  v=$(grep -E "^TB_P10_MV_EQ: (PASS|FAIL) " $OUT/logs/05_mv_s$s.log | tail -1)
  print "MV seed=$s: ${v:-no verdict}"; [[ $v == *PASS* ]] || rc=1
done
for s in 1 2 3 4; do
  ( cd $OUT && timeout 900 vvp -n lv.vvp +SEED=$s +N=200 ) > $OUT/logs/04_lv_s$s.log 2>&1
  v=$(grep -E "^TB_P10_LV_EQ: (PASS|FAIL) " $OUT/logs/04_lv_s$s.log | tail -1)
  print "LV seed=$s: ${v:-no verdict}"; [[ $v == *PASS* ]] || rc=1
done
(( rc == 0 )) && print "RESULT: PASS" || print "RESULT: FAIL"
exit $rc
