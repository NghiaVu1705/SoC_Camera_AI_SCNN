#!/bin/zsh
# Resource / memory estimate of the P10 DDR subsystem modules with Yosys (P8-03e).  No GowinSynthesis, no gw_sh.
#
# usage: ddr_resource_report.sh [OUTDIR] [SRCDIR]
#   SRCDIR  directory with the RTL to measure (default: this package's src/rtl_p10); point it at the pristine
#           snapshot of the as-built RTL to get the "before" numbers.
#   OUTDIR  default /tmp/eits_p10_ddr_res; logs and the table summary.txt are written there.
#
# Flow: yosys read_verilog -sv; hierarchy -top <module>; synth_gowin -family gw5a; stat.  The RTL carries the
# GowinSynthesis constraint syn_ramstyle="distributed_ram" / "block_ram" (SUG550 5.16); Yosys spells the memory
# classes "distributed" / "block", so the script feeds Yosys sanitized copies (in OUTDIR, never in the package).
# Numbers are Yosys technology-mapped cell counts: LUT = LUT1..LUT4, ALU, FF = DFF*, SSRAM = RAM16SDP* cells
# (each RAM16SDP4 is a 16 x 4 distributed RAM built from the LUT resources of one logic tile), BSRAM = SDPB/DPB/SP cells.
set -u
HERE=${0:A:h}
SRC=${2:-${HERE:h}}
OUT=${1:-/tmp/eits_p10_ddr_res}
SYNTH_OPTS=${SYNTH_OPTS:--nowidelut}      # LUT4-only mapping tracks GowinSynthesis counts best (see the as-built calibration)
mkdir -p "$OUT/rtl"
: > "$OUT/summary.txt"
for f in $SRC/eits_p10_*.v; do
  sed -e 's/syn_ramstyle = "distributed_ram"/syn_ramstyle = "distributed"/' \
      -e 's/syn_ramstyle = "block_ram"/syn_ramstyle = "block"/' "$f" > "$OUT/rtl/${f:t}"
done
R=$OUT/rtl

stat_one() {
  local label=$1 top=$2; shift 2
  local ys=$OUT/$label.ys log=$OUT/$label.log
  { for f in "$@"; do [[ -f $R/$f ]] && echo "read_verilog -sv $R/$f"; done
    echo "hierarchy -top $top"
    echo "synth_gowin -family gw5a -top $top $SYNTH_OPTS"
    echo "stat"; } > $ys
  yosys -q -l $log $ys > /dev/null 2>&1
  python3 -B - "$log" "$label" <<'PY' | tee -a "$OUT/summary.txt"
import re, sys
log = open(sys.argv[1]).read()
if 'ERROR' in log:
    msg = re.findall(r'ERROR: ([^\n]*)', log)[0]
    print("%-22s YOSYS ERROR: %s" % (sys.argv[2], msg))
    sys.exit(0)
blk = log[log.rfind('Printing statistics'):]
def n(pat):
    m = re.search(r'^\s+(\d+)\s+' + pat + r'\s*$', blk, re.M)
    return int(m.group(1)) if m else 0
lut = sum(n('LUT%d' % i) for i in (1, 2, 3, 4))
ff = sum(int(x) for x in re.findall(r'^\s+(\d+)\s+DFF\w*\s*$', blk, re.M))
ssram = n('RAM16SDP4') + n('RAM16SDP2') + n('RAM16SDP1') + n('RAM16S4') + n('RAM16S2') + n('RAM16S1')
bsram = n('SDPB') + n('DPB') + n('SP') + n('SDPX9B') + n('DPX9B') + n('SPX9')
print(f"{sys.argv[2]:22s} LUT={lut:6d}  ALU={n('ALU'):4d}  FF={ff:6d}  SSRAM(RAM16 cells)={ssram:4d}  BSRAM={bsram:2d}")
PY
}
echo "# module                 resources (Yosys synth_gowin -family gw5a, source: $SRC)" | tee -a "$OUT/summary.txt"
stat_one arb      eits_p10_ddr_arb      eits_p10_ddr_arb.v eits_p10_ddr_ctx.v eits_p10_ddr_dataq.v eits_p10_ddr_wstage.v eits_p10_fifo.v
stat_one dma      eits_p10_dma          eits_p10_dma.v eits_p10_fifo.v
stat_one bridge   eits_p10_ahb64_bridge eits_p10_ahb64_bridge.v eits_p10_cdc_sync.v
stat_one subsys   eits_p10_ddr_subsys   eits_p10_ddr_subsys.v eits_p10_ddr_arb.v eits_p10_ddr_ctx.v eits_p10_ddr_dataq.v eits_p10_ddr_wstage.v eits_p10_fifo.v eits_p10_dma.v eits_p10_ahb64_bridge.v eits_p10_cdc_sync.v
echo "ddr_resource_report: done (out=$OUT)"
