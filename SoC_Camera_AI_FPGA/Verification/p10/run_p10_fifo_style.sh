#!/bin/zsh
# Memory-style equivalence runner of eits_p10_fifo (WP-MEM: contract S3.1 MR-1..MR-6, decisions D-24 / D-38).
#
# usage: run_p10_fifo_style.sh <OUTDIR>
#        run_p10_fifo_style.sh --netlist <module> <netlist.vg> <WIDTH> <AW> <EXP_BRAM 0|1> <OUTDIR>
#
#   (default)  builds tb_p10_fifo_style.v + eits_p10_fifo.v + the vendor cell models (prim_sim.v) with Icarus Verilog and
#              runs it once: 7 geometries (the six FIFO instances of the lane-D subsystem + a 36 x 256 case), one stimulus
#              per geometry, 100,000 random cycles each, fixed seeds; the same stimulus drives the reference queue, the
#              flip-flop style, the block-RAM style, the MR-3 automatic style and, for the three block-RAM geometries, two explicit
#              vendor-cell (SDPB / SDPX9B) FIFOs (one with the read-during-write result poisoned).  Build products and logs go to
#              <OUTDIR> only.
#   --netlist  single geometry: the GowinSynthesis netlist (.vg, top <module>, same ports as eits_p10_fifo) of an OOC run of
#              a wrapper around eits_p10_fifo is simulated with the vendor cells next to the same references, EXP_BRAM is the
#              style that MR-3 selects for that geometry.
#   env  EITS_FPGA_ROOT  package SoC_Camera_AI_FPGA             (default: two levels above this file)
#        EITS_P10_SRC    directory that holds eits_p10_fifo.v   (default: $EITS_FPGA_ROOT/src/rtl_p10)
#        GOWIN           Gowin IDE root                          (default /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE)
#        P10FS_SCALE     percent of the 100,000 random cycles per geometry (default 100; anything below 100 is a quick check only)
#        P10FS_OLD_FILE  optional: a file with the pre-WP-MEM eits_p10_fifo.v; it is renamed eits_p10_fifo_old inside <OUTDIR>
#                        and compared as an additional DUT (default mode only)
# Last line: TB_P10_FIFOSTYLE: PASS checks=N errors=0 | FAIL ...    exit 0 PASS, 1 FAIL, 2 build problem, 4 BLOCKED (file/tool missing)
set -u
HERE=${0:A:h}
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h}}
SRC=${EITS_P10_SRC:-$ROOT/src/rtl_p10}
PKG=${ROOT:h:A}
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
PRIM=$GOWIN/simlib/gw5a/prim_sim.v
TB=$HERE/tb_p10_fifo_style.v
MODE=std
NETMOD=; NETFILE=; NW=; NAW=; NEXP=
if [[ ${1:-} == --netlist ]]; then
  (( $# == 7 )) || { print -u2 "usage: $0 --netlist <module> <netlist.vg> <WIDTH> <AW> <EXP_BRAM> <OUTDIR>"; exit 64; }
  MODE=net; NETMOD=$2; NETFILE=$3; NW=$4; NAW=$5; NEXP=$6; shift 6
fi
(( $# == 1 )) || { print -u2 "usage: $0 <OUTDIR>"; exit 64; }
OUT=${1:A}
case "$OUT" in "$PKG"|"$PKG"/*) echo "TB_P10_FIFOSTYLE: FAIL refusing to write inside the package: $OUT"; exit 2 ;; esac
mkdir -p "$OUT" || { echo "TB_P10_FIFOSTYLE: FAIL cannot create $OUT"; exit 2; }
for t in iverilog vvp; do (( $+commands[$t] )) || { echo "TB_P10_FIFOSTYLE: BLOCKED: $t not found in PATH"; exit 4; }; done
for f in "$TB" "$SRC/eits_p10_fifo.v" "$PRIM"; do [[ -r $f ]] || { echo "TB_P10_FIFOSTYLE: BLOCKED: $f missing"; exit 4; }; done

DEFS=()
FILES=( "$TB" "$SRC/eits_p10_fifo.v" "$PRIM" )
TOP=tb_p10_fifo_style
if [[ $MODE == net ]]; then
  [[ -r $NETFILE ]] || { echo "TB_P10_FIFOSTYLE: BLOCKED: $NETFILE missing"; exit 4; }
  cat > "$OUT/tb_fs_net_top.v" <<EOF
\`timescale 1ns/1ps
module tb_fs_net_top;
    reg clk = 1'b0;
    always #5 clk = ~clk;
    GSR GSR (.GSRI(1'b1));
    wire        done;
    wire [31:0] c, e, v;
    p10fs_bench #(.WIDTH($NW), .AW($NAW), .EXP_BRAM($NEXP), .SEED(32'h2545F491)) g (.clk(clk), .done(done), .checks(c), .errors(e), .cov_bad(v));
    initial begin
        wait (done);
        #20;
        \$display("TB_P10_FIFOSTYLE: %0s checks=%0d errors=%0d (netlist $NETMOD, W=$NW AW=$NAW, coverage misses=%0d)", ((e + v) == 0) ? "PASS" : "FAIL", c + 1, e + v, v);
        if ((e + v) != 0) \$fatal(1, "TB_P10_FIFOSTYLE: netlist run failed");
        \$finish;
    end
    initial begin
        #200_000_000;
        \$display("TB_P10_FIFOSTYLE: FAIL timeout checks=0 errors=1");
        \$fatal(1, "TB_P10_FIFOSTYLE: global timeout");
    end
endmodule
EOF
  # the netlist of the wrapper contains a module of the same name as the RTL FIFO: rename it in a copy
  (( $+commands[perl] )) || { echo "TB_P10_FIFOSTYLE: BLOCKED: perl not found in PATH"; exit 4; }
  perl -pe 's/\beits_p10_fifo\b/eits_p10_fifo_net/g' "$NETFILE" > "$OUT/netlist_renamed.v" || { echo "TB_P10_FIFOSTYLE: FAIL cannot rewrite $NETFILE"; exit 2; }
  FILES+=( "$OUT/tb_fs_net_top.v" "$OUT/netlist_renamed.v" )
  DEFS+=( -DP10FS_NET "-DP10FS_NETMOD=$NETMOD" )
  TOP=tb_fs_net_top
elif [[ -n ${P10FS_OLD_FILE:-} ]]; then
  [[ -r $P10FS_OLD_FILE ]] || { echo "TB_P10_FIFOSTYLE: BLOCKED: $P10FS_OLD_FILE missing"; exit 4; }
  sed 's/eits_p10_fifo/eits_p10_fifo_old/g' "$P10FS_OLD_FILE" > "$OUT/eits_p10_fifo_old.v"
  FILES+=( "$OUT/eits_p10_fifo_old.v" )
  DEFS+=( -DP10FS_OLD )
fi

VVP="$OUT/tb_p10_fifo_style.vvp"
START=$SECONDS
iverilog -g2012 -Wall -Wno-timescale -s $TOP ${DEFS[@]} -o "$VVP" "${FILES[@]}" > "$OUT/compile.log" 2>&1
rc=$?
if [[ $rc -ne 0 ]]; then
  echo "COMPILE_FAIL rc=$rc (log $OUT/compile.log)"; echo "TB_P10_FIFOSTYLE: FAIL compile"; exit 2
fi
( cd "$OUT" && vvp -n "$VVP" +SCALE=${P10FS_SCALE:-100} ) > "$OUT/run.log" 2>&1
rc=$?
grep -E '^(geometries|BENCH|PROBE|FAIL|COVER-MISS)' "$OUT/run.log" | head -60
line=$(grep -E '^TB_P10_FIFOSTYLE: (PASS|FAIL)' "$OUT/run.log" | tail -1)
echo "run: rc=$rc elapsed=$(( SECONDS - START )) s, log $OUT/run.log"
if [[ -z $line ]]; then echo "TB_P10_FIFOSTYLE: FAIL no verdict"; exit 1; fi
echo "$line"
[[ $line == *PASS* && $rc -eq 0 ]] || exit 1
exit 0
