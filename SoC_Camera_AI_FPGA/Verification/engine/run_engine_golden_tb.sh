#!/bin/zsh
# run_engine_golden_tb.sh - Full 4-model (84 nodes + coarse cold/warm) bit-exact golden verification.
set -u
SELF=${0:a}
HERE=${SELF:h}
VER=${HERE:h}
FPGA=${VER:h}
SRC=${EITS_SRC:-$FPGA/src}
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
OUT=${1:?usage: run_engine_golden_tb.sh <OUTDIR>}
OUT=${OUT:a}
if [[ $OUT == *" "* ]]; then print -u2 "OUTDIR must not contain spaces"; exit 2; fi
PRIM=$GOWIN/simlib/gw5a/prim_sim.v
for cmd in python3 verilator; do command -v $cmd >/dev/null || { echo "BLOCKED: $cmd missing"; exit 3; }; done
[[ -r $PRIM ]] || { echo "BLOCKED: missing $PRIM"; exit 3; }

mkdir -p $OUT/prog $OUT/vec $OUT/dump $OUT/build $OUT/log
python3 -B $HERE/p10_engine_golden.py gen --out $OUT || exit $?

# Extract vendor SP, DPB, GSR directly from prim_sim.v for Verilator simulation
awk '/^module (SP|DPB|SDPB|GSR)[ (]/{f=1} f{print} /^endmodule/{f=0}' "$PRIM" | sed 's/GSR\.GSRO/1'"'"'b1/g' > $OUT/build/bsram_models.v

ln -sfn "$FPGA" $OUT/pkg
P=$OUT/pkg
(
  cd $P/src/rtl_p10 && verilator --binary --timing -j 4 -Wno-fatal -Wno-TIMESCALEMOD -Wno-DECLFILENAME \
    -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-SYNCASYNCNET -Wno-UNUSEDSIGNAL -Wno-PINCONNECTEMPTY \
    -Wno-PINMISSING -Wno-CASEINCOMPLETE -Wno-LATCH -Wno-IMPLICIT -Wno-WIDTH -Wno-UNOPTFLAT \
    --Mdir $OUT/build/obj -o $OUT/build/eng_gold_ver \
    -f rtl.f $P/Verification/engine/tb_p10_engine_golden.v $OUT/build/bsram_models.v \
    --top-module tb_p10_engine_golden
) > $OUT/log/build.log 2>&1 || { tail -n 30 $OUT/log/build.log; exit 1; }

$OUT/build/eng_gold_ver +VECDIR=$OUT/vec +DUMPDIR=$OUT/dump | tee $OUT/log/sim.log
rc=${pipestatus[1]}
(( rc == 0 )) || exit $rc

python3 -B $HERE/p10_engine_golden.py verify --out $OUT | tee $OUT/log/verify.log
exit ${pipestatus[1]}
