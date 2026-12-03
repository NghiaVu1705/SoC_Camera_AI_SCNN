#!/bin/zsh
# Runner for independent LIF executor DV TB (VM-19: cold/warm coarse LIF + prim_sim.v + u_nd).
# Usage: run_lif_exec_tb.sh [--verilator] <OUTDIR>
set -u
SELF=${0:a}
HERE=${SELF:h}
VER=${HERE:h}
FPGA=${VER:h}
SRC=${EITS_SRC:-$FPGA/src}
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
USE_VERIL=0
OUT=""
while (( $# > 0 )); do
  case $1 in
    --verilator) USE_VERIL=1 ;;
    -h|--help) echo "usage: run_lif_exec_tb.sh [--verilator] <OUTDIR>"; exit 0 ;;
    *) [[ -z $OUT ]] && OUT=$1 || { print -u2 "usage: run_lif_exec_tb.sh [--verilator] <OUTDIR>"; exit 2; } ;;
  esac
  shift
done
[[ -n $OUT ]] || { print -u2 "usage: run_lif_exec_tb.sh [--verilator] <OUTDIR>"; exit 2; }
OUT=${OUT:a}
if [[ $OUT == *" "* ]]; then print -u2 "OUTDIR must not contain spaces"; exit 2; fi
PRIM=$GOWIN/simlib/gw5a/prim_sim.v
SIM_CMD=iverilog
(( USE_VERIL )) && SIM_CMD=verilator
for cmd in python3 $SIM_CMD; do command -v $cmd >/dev/null || { echo "BLOCKED: $cmd missing"; exit 3; }; done
if (( !USE_VERIL )); then
  command -v vvp >/dev/null || { echo "BLOCKED: vvp missing"; exit 3; }
fi
[[ -r $PRIM ]] || { echo "BLOCKED: missing $PRIM"; exit 3; }

mkdir -p $OUT/vec $OUT/build $OUT/log
python3 -B $VER/oracle/p10_lif_ref.py gen --out $OUT/vec || exit $?

FILES=(
  $SRC/rtl_p10/eits_p10_lif_exec.v
  $SRC/rtl_p10/eits_p10_lif_state_ddr.v
  $SRC/rtl_p10/eits_p10_lif_vector.v
  $SRC/rtl_p10/eits_p10_lif_serial_join.v
  $SRC/rtl_canonical/eits_lif_serial_join.v
  $SRC/rtl_canonical/eits_lif_state_store.v
  $SRC/rtl_canonical/eits_lif_vector.v
  $SRC/rtl_canonical/eits_lif_lane.v
  $SRC/rtl_canonical/eits_spike_store.v
  $SRC/rtl_canonical/eits_spike_store_core.v
  $SRC/rtl_canonical/eits_shared_numeric_domain.v
  $SRC/rtl_canonical/eits_rq_transaction_shim.v
  $SRC/rtl_canonical/eits_rq_transaction_shim_guarded_screen.v
  $SRC/rtl_canonical/eits_compute_array.v
  $SRC/rtl_canonical/eits_mac_pe.v
  $SRC/rtl_canonical/eits_dot16.v
  $SRC/rtl_canonical/eits_requant_lane.v
  $HERE/p10_nc_mem_model.v
  $HERE/tb_p10_lif_exec.v
)
if (( USE_VERIL )); then
  awk '/^module (SP|DPB|SDPB)[ (]/{f=1} f{print} /^endmodule/{f=0}' $PRIM | sed 's/GSR\.GSRO/1'"'"'b1/g' > $OUT/build/bsram_models.v
  cat << 'EOF' > $OUT/build/gsr_stub.v
module GSR (input GSRI);
  wire GSRO = GSRI;
endmodule
EOF
  verilator --binary --timing -j 4 -Wno-fatal -Wno-TIMESCALEMOD -Wno-IEEEMAYDEPRECATE -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNOPTFLAT \
    -y $SRC/rtl_canonical --top-module tb_p10_lif_exec -Mdir $OUT/build/vl -o lif_tb_vl \
    $FILES $OUT/build/bsram_models.v $OUT/build/gsr_stub.v > $OUT/log/build.log 2>&1
  brc=$?
  if (( brc != 0 )); then cat $OUT/log/build.log; exit 1; fi
  $OUT/build/vl/lif_tb_vl +VECDIR=$OUT/vec | tee $OUT/log/sim.log
  exit ${pipestatus[1]}
else
  iverilog -g2012 -Wall -Wno-timescale -y $SRC/rtl_canonical -Y .v -s tb_p10_lif_exec -o $OUT/build/lif_tb.vvp $FILES $PRIM > $OUT/log/build.log 2>&1
  brc=$?
  if (( brc != 0 )); then cat $OUT/log/build.log; exit 1; fi
  vvp $OUT/build/lif_tb.vvp +VECDIR=$OUT/vec | tee $OUT/log/sim.log
  exit ${pipestatus[1]}
fi
