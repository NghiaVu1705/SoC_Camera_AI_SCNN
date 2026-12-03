#!/bin/zsh
# usage: run_ooc.sh <srcdir> <outdir> <logfile> [top] [freq_MHz]
# GowinSynthesis out-of-context run of a lane-D closure found in <srcdir> (no P&R, no bitstream, no constraints);
# the last line of <logfile> is rc=N.  top = eits_p10_ddr_subsys (default, whole subsystem) | eits_p10_ddr_arb
#  | eits_p10_dma | any other top whose file list is "<top>.v + the closure of that top" (see case below).
SRCDIR=${1:?srcdir}
OUTDIR=${2:?outdir}
LOG=${3:?logfile}
TOP=${4:-eits_p10_ddr_subsys}
FREQ=${5:-100}
GOWIN=/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE
export DYLD_LIBRARY_PATH=$GOWIN/lib DYLD_FRAMEWORK_PATH=$GOWIN/lib QT_QPA_PLATFORM=offscreen
case $TOP in
  eits_p10_ddr_subsys) FILES=(eits_p10_ddr_subsys eits_p10_ddr_arb eits_p10_ddr_ctx eits_p10_ddr_dataq eits_p10_ddr_wstage eits_p10_fifo eits_p10_dma eits_p10_ahb64_bridge eits_p10_cdc_sync) ;;
  eits_p10_ddr_arb)    FILES=(eits_p10_ddr_arb eits_p10_ddr_ctx eits_p10_ddr_dataq eits_p10_ddr_wstage eits_p10_fifo) ;;
  eits_p10_dma)        FILES=(eits_p10_dma eits_p10_fifo) ;;
  *) FILES=() ;;
esac
EXTRA=()
for f in $FILES; do EXTRA+=("$SRCDIR/$f.v"); done
[[ ${#EXTRA} -eq 0 ]] && EXTRA=(${=EXTRA_FILES})
mkdir -p "$OUTDIR" "${LOG:h}"
cd "$OUTDIR"
nice -n 5 "$GOWIN/bin/gw_sh" /tmp/eits_pkg/SoC_Camera_AI_FPGA/build_p10_ooc.tcl $TOP "$OUTDIR/ooc_$TOP" $FREQ $EXTRA > "$LOG" 2>&1
echo "rc=$?" >> "$LOG"
