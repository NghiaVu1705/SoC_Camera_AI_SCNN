#!/bin/zsh
GOWIN=/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE
export DYLD_LIBRARY_PATH=$GOWIN/lib DYLD_FRAMEWORK_PATH=$GOWIN/lib QT_QPA_PLATFORM=offscreen
cd /tmp/eits_p10_build/20261111_1630
nice -n 5 "$GOWIN/bin/gw_sh" /tmp/eits_pkg/SoC_Camera_AI_FPGA/build_p10_ooc.tcl eits_p10_ddr_subsys /tmp/eits_p10_build/20261111_1630/ooc_ddr_subsys 100 /tmp/eits_pkg/SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_ddr_subsys.v /tmp/eits_pkg/SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_ddr_arb.v /tmp/eits_pkg/SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_ddr_ctx.v /tmp/eits_pkg/SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_ddr_dataq.v /tmp/eits_pkg/SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_ddr_wstage.v /tmp/eits_pkg/SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_fifo.v /tmp/eits_pkg/SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_dma.v /tmp/eits_pkg/SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_ahb64_bridge.v /tmp/eits_pkg/SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_cdc_sync.v > /tmp/eits_p10_build/20261111_1630/ooc_ddr_subsys.log 2>&1
echo "rc=$?" >> /tmp/eits_p10_build/20261111_1630/ooc_ddr_subsys.log
