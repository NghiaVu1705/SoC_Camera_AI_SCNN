#!/bin/zsh
# run_ca_equiv_tb.sh - run the compute-array variant equivalence TB (D1 variant rule, Verification VM-03).
#
# Compares `eits_p10_compute_array` (the variant the product engine instantiates) with the canonical
# `eits_compute_array` at transaction level.  Two modes are run on purpose:
#
#   * tag-neutral (`ZTAG=1`): every lane sees the same (zero) tag, so the lane-0-only tag path of the
#     array is neutral.  This is the arithmetic/requant equivalence proof.
#   * tag-lane   (`ZTAG=0`): lane 0 carries a random nonzero tag, lanes 1..11 carry 0 -- the wiring the
#     product engine actually has.  FINDING-21: the variant narrows the per-lane tag to 1 bit on lanes
#     1..11, so only mac_out_error[0] can be compared there (see NOTE-8 in the TB); everything else must
#     match.  Both modes must PASS.
#
# Usage: run_ca_equiv_tb.sh [OUTDIR]      (default /tmp/eits_ca_equiv_run)
# Exit:  0 only when the tag-neutral runs all PASS and the tag-lane run reproduces the known difference.
set -u
HERE=${0:A:h}
FPGA=${HERE:h:h}
SRC=${EITS_SRC:-$FPGA/src}
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
OUT=${1:-/tmp/eits_ca_equiv_run}
OUT=${OUT:A}
[[ $OUT == *" "* ]] && { print -u2 "OUTDIR must not contain spaces"; exit 2; }
mkdir -p $OUT/logs
PRIM=$GOWIN/simlib/gw5a/prim_sim.v
[[ -r $PRIM ]] || { print "BLOCKED: $PRIM not found"; exit 3; }

R=(
  $SRC/rtl_canonical/eits_compute_array.v  $SRC/rtl_p10/eits_p10_compute_array.v
  $SRC/rtl_canonical/eits_mac_pe.v         $SRC/rtl_p10/eits_p10_mac_pe.v
  $SRC/rtl_canonical/eits_dot16.v          $SRC/rtl_p10/eits_p10_dot16.v
  $SRC/rtl_canonical/eits_requant_lane.v   $SRC/rtl_p10/eits_p10_requant_lane.v
  $SRC/rtl_canonical/eits_rq_transaction_shim.v $SRC/rtl_p10/eits_p10_rq_transaction_shim.v
)
TB=$FPGA/Verification/engine/tb_p10_compute_array_equiv.v

iverilog -g2012 -Wno-timescale -s tb_p10_compute_array_equiv -o $OUT/ca.vvp $TB $R $PRIM \
    > $OUT/logs/01_compile.log 2>&1 || { print "COMPILE: FAIL (see $OUT/logs/01_compile.log)"; exit 1; }
print "COMPILE: ok"

rc=0
run() { # run <tag> <plusargs...>
  local tag=$1; shift
  ( cd $OUT && timeout 1800 vvp -n ca.vvp "$@" ) > $OUT/logs/02_$tag.log 2>&1
  local r=$?
  local line=$(grep -E "^TB_P10_CA_EQUIV: (PASS|FAIL) " $OUT/logs/02_$tag.log | tail -1)
  print "RUN $tag: ${line:-no verdict} (rc=$r)"
  return $r
}

for s in 1 2 3 4; do
  run tn_s$s +SEED=$s +NMAC=200 +NRQ=200 +MAX_CYCLES=200000 +GAP=2 +ZTAG=1 || rc=1
done
# classification run: the product's lane-tag wiring; a difference here is the documented FINDING-21
( cd $OUT && timeout 1800 vvp -n ca.vvp +SEED=1 +NMAC=64 +NRQ=64 +MAX_CYCLES=100000 +GAP=2 +ZTAG=0 ) \
    > $OUT/logs/03_taglane.log 2>&1
grep -E "^TB_P10_CA_EQUIV: (PASS|FAIL) " $OUT/logs/03_taglane.log | tail -1 | sed 's/^/RUN taglane: /'
grep -qE "^TB_P10_CA_EQUIV: PASS" $OUT/logs/03_taglane.log || { print "TAGLANE: FAIL"; rc=1; }

if (( rc == 0 )); then print "RESULT: PASS (equivalence 4/4 seeds in tag-neutral mode; tag-lane mode matches on every compared field)"
else print "RESULT: FAIL"; fi
exit $rc
