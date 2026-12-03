#!/bin/zsh
# GowinSynthesis out-of-context run of the WP-REGS lane: eits_p10_apb_dec + CAMR + OUTR + TRAF + traffic core + DDRX + IRQX.
# Usage: run_ooc_rg_wrap.sh [N]   (build products go to /tmp/eits_p10_build/I1_RG_<N>, outside the package)
GOWIN=/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE
export DYLD_LIBRARY_PATH=$GOWIN/lib DYLD_FRAMEWORK_PATH=$GOWIN/lib QT_QPA_PLATFORM=offscreen
PKG=/tmp/eits_pkg/SoC_Camera_AI_FPGA
SRC=$PKG/src/rtl_p10
N=${1:-1}
OUT=/tmp/eits_p10_build/I1_RG_$N
mkdir -p $OUT
cd $OUT
nice -n 5 "$GOWIN/bin/gw_sh" $PKG/build_p10_ooc.tcl rg_wrap $OUT/ooc 100 \
  $SRC/syn/20261111_2033_RG/rg_wrap.v $SRC/eits_p10_apb_dec.v $SRC/eits_p10_regs_camr.v $SRC/eits_p10_regs_outr.v \
  $SRC/eits_p10_regs_traf.v $SRC/eits_p10_regs_ddrx.v $SRC/eits_p10_regs_irqx.v $SRC/eits_p10_traffic.v \
  $PKG/src/rtl_soc/vid/eits_vid_sync1.v > $OUT/ooc_rg_wrap.log 2>&1
echo "rc=$?" >> $OUT/ooc_rg_wrap.log
