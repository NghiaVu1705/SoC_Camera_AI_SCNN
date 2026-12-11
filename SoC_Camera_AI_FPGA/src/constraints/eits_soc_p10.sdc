# P10c D1 candidate: AE AHB PLL CLKOUT2 supplies both EXTS and the neural island.
# D1 only. Use the standalone NEU PLL and its constraint for frequency stepping.

create_clock -name clk -period 20 -waveform {0 10} [get_ports {clk}]

# CPU PLL: CORE 800 MHz (x16); DDR_CLK and AHB/APB are 50 MHz = same frequency as the input, so the
# tool already derives clocks for CLKOUT0/CLKOUT2 ("default_gen_clk"); they feed only the hard macro.
create_generated_clock -name ae_core -source [get_ports {clk}] -master_clock clk -divide_by 1 -multiply_by 16 [get_pins {u_clk_rst/u_pll_ae350/u_pll/PLL_inst/CLKOUT1}]

# D1 actual shared source. The hard AE350 passes AHB_CLK to EXTS_HCLK.
# Both the neural island and EXTS are timed on this same physical output.
create_generated_clock -name neural_clk -source [get_ports {clk}] -master_clock clk -divide_by 1 -multiply_by 1 [get_pins {u_clk_rst/u_pll_ae350/u_pll/PLL_inst/CLKOUT2}] -add
create_clock -name ddr_hclk -period 20 -waveform {0 10} [get_nets {ddr_hclk}]

# SPI flash (XIP) clock produced inside the AE350 netlist; created as in the predecessor project's SDC
create_clock -name flash_spi_pad -period 20 -waveform {0 10} [get_ports {flash_spi_clk}]
create_clock -name flash_spi_clk -period 20 -waveform {0 10} [get_nets {u_ae350/FLASH_SPI_CLK_in}]

# RTC clock: 50 MHz / 1526 from a fabric flip-flop (always on, RTC disabled in firmware)
create_clock -name rtc_clk_32k -period 30517.578 -waveform {0 15258.789} [get_nets {rtc_clk_32k}]

# ---- V2: main PLL (Gowin_PLL u_main_pll inside u_eits_ddr3_shell): IDIV 1, FBDIV 1, MDIV 24 -> VCO 1200 MHz
# CLKOUT0 = VCO / 50 = 24 MHz (camera XCLK to the pad), CLKOUT2 = VCO / 3 = 400 MHz (DDR3 memory_clk)
create_generated_clock -name cam_xclk -source [get_ports {clk}] -master_clock clk -divide_by 50 -multiply_by 24 [get_pins {u_eits_ddr3_shell/u_main_pll/u_pll/PLL_inst/CLKOUT0}]
create_generated_clock -name mem_clk  -source [get_ports {clk}] -master_clock clk -divide_by 3  -multiply_by 24 [get_pins {u_eits_ddr3_shell/u_main_pll/u_pll/PLL_inst/CLKOUT2}]

# ---- V2: DDR3 user clock = memory_clk / 4 (clock divider fclkdiv inside the vendor DDR3 PHY, user ratio 1:4); dma_clk of the VFB
create_generated_clock -name clk_x1 -source [get_pins {u_eits_ddr3_shell/u_main_pll/u_pll/PLL_inst/CLKOUT2}] -master_clock mem_clk -divide_by 4 -multiply_by 1 [get_pins {u_eits_ddr3_shell/u_ddr3_exact/gw3_top/u_ddr_phy_top/fclkdiv/CLKOUT}]

# ---- V2: single TMDS PLL (EITS_TMDS_PLL1, instance u_tmds_pll): IDIV 1, FBDIV 2, MDIV 11.125 -> VCO 1112.5 MHz
# CLKOUT0 = VCO / 3  = 370.8333 MHz = 50 x 89 / 12 (TMDS serial clock, 5x)
# CLKOUT1 = VCO / 15 =  74.1667 MHz = 50 x 89 / 60 (pixel clock, 1650 x 750 -> 59.93 Hz)
create_generated_clock -name clk_tmds_5x -source [get_ports {clk}] -master_clock clk -divide_by 12 -multiply_by 89 [get_pins {u_tmds_pll/u_pll/PLL_inst/CLKOUT0}]
create_generated_clock -name clk_pix     -source [get_ports {clk}] -master_clock clk -divide_by 60 -multiply_by 89 [get_pins {u_tmds_pll/u_pll/PLL_inst/CLKOUT1}]

# Asynchronous groups. Every clock domain of the SoC is crossed through synchronisers (2-FF levels, toggle handshakes,
# Gray counters, held bundles) or a vendor FIFO, except the quasi-static control paths inside the byte-exact predecessor SHELL sequencer between clk and clk_x1
# (audit of 08/11: data delay up to 8.4 ns clk -> clk_x1 and 9.0 ns clk_x1 -> clk, V2_FLOW.md 4.3), which are neither synchronised nor timed; no path between
# different groups is timed. Kept together in one group:
# flash_spi_pad with flash_spi_clk (the same pin), mem_clk with clk_x1 (the 4:1 divider of one DDR3 PHY is never asynchronous
# to its own memory clock) and, in the normal build, clk_tmds_5x with clk_pix (one PLL). The oscillator clock `clk` and the
# AHB clock `exts_hclk` are separate groups (the LED-override / lock-status / VID status levels cross there).
set_clock_groups -asynchronous -group [get_clocks {neural_clk}] -group [get_clocks {clk}] -group [get_clocks {ddr_hclk}] -group [get_clocks {ae_core}] -group [get_clocks {flash_spi_pad flash_spi_clk}] -group [get_clocks {rtc_clk_32k}] -group [get_clocks {mem_clk clk_x1}] -group [get_clocks {clk_tmds_5x clk_pix}] -group [get_clocks {cam_xclk}]

# Camera front end: create_clock cmos_pclk, the DVP input delays and the camera's own clock-group statement (eits_cam.sdc.frag)
# eits_cam.sdc.frag - camera front-end timing constraints, to be appended to the SoC SDC (eits_soc_v0.sdc.tmpl expansion).
# Gowin's SDC parser accepts ASCII and '#' comments only.
#
# Camera pixel clock: OV5640 720p RGB565 8-bit, HTotal 1892 x VTotal 740, 2 bytes per pixel -> PCLK = 84 MHz,
# period 11.90 ns (as in the predecessor's TMDS_60HZ.sdc). The PCLK is an input port; it is the only clock of the
# camera capture domain. XCLK (24 MHz) is a plain PLL-to-pad output of the SoC top: it needs no constraint here.
create_clock -name cmos_pclk -period 11.90 -waveform {0 5.95} [get_ports {cmos_pclk}]

# DVP data timing relative to PCLK, same values as the predecessor (OV5640 default 0x4740 = 0x20: data change on the
# PCLK falling edge, the FPGA samples on the rising edge). The datasheet gives no tCO(PCLK -> D/HREF/VSYNC): these
# numbers are a PROVISIONAL conservative board budget (max 5.000 ns after the falling edge, min -1.000 ns), NOT
# datasheet data - confirm with the sensor module / PCB before relying on timing closure of the camera input paths.
set_input_delay -clock cmos_pclk 5.000 -clock_fall -max [get_ports {cmos_db[0] cmos_db[1] cmos_db[2] cmos_db[3] cmos_db[4] cmos_db[5] cmos_db[6] cmos_db[7] cmos_href cmos_vsync}]
set_input_delay -clock cmos_pclk -1.000 -clock_fall -min [get_ports {cmos_db[0] cmos_db[1] cmos_db[2] cmos_db[3] cmos_db[4] cmos_db[5] cmos_db[6] cmos_db[7] cmos_href cmos_vsync}]

# cmos_pclk is asynchronous to every other clock of the SoC. Its crossings (all inside eits_cam_sub):
#   hclk -> pclk : ARM toggle (2-FF), capture-engine reset (asynchronous assertion + 2-FF synchronous release)
#   pclk -> hclk : VSYNC toggle (2-FF), 20-bit Gray PCLK counter (2-FF per bit), result-valid level (2-FF), and the
#                  multi-bit capture results that are only sampled after result-valid has been seen (stable for >= 40 ns)
#   hclk RAM read port <-> pclk RAM write port of the two 8192 x 16 buffers (reads while a capture runs are undefined by design)
# No data path between the groups is timed. Note that clock groups take precedence over set_max_delay / set_max_skew,
# so the skew between the bits of the Gray bus is not constrained: it is a physical-design assumption (bit skew << 11.9 ns).
# Existing SoC clocks: clk, ae_core, exts_hclk, ddr_hclk, neural_clk, rtc_clk_32k, flash_spi_pad, flash_spi_clk.
set_clock_groups -asynchronous -group [get_clocks {cmos_pclk}] -group [get_clocks {clk ae_core ddr_hclk neural_clk rtc_clk_32k flash_spi_pad flash_spi_clk}]

# cmos_pclk against the clocks that did not exist when the camera fragment was written. One two-group statement per pair, so
# that the result does not depend on how the tool combines several set_clock_groups statements that share clocks.
# Crossings: eits_vid_cam_tap / eits_camera_vfb_line_bridge (PCLK -> pixel clock, toggle handshakes), cam_cfg_done and
# pclk_alive status levels (PCLK -> exts_hclk, 2-FF).
set_clock_groups -asynchronous -group [get_clocks {cmos_pclk}] -group [get_clocks {mem_clk}]
set_clock_groups -asynchronous -group [get_clocks {cmos_pclk}] -group [get_clocks {clk_x1}]
set_clock_groups -asynchronous -group [get_clocks {cmos_pclk}] -group [get_clocks {clk_tmds_5x}]
set_clock_groups -asynchronous -group [get_clocks {cmos_pclk}] -group [get_clocks {clk_pix}]
set_clock_groups -asynchronous -group [get_clocks {cmos_pclk}] -group [get_clocks {cam_xclk}]

# ---- P10 CDC documentation (S2.6, comments only). Every P10 crossing is between clocks that the asynchronous groups above
# already make untimed, and every P10 source is a flop output followed by a project synchroniser (S2.6 structural rules), so
# NO new set_false_path / set_max_delay is required and none is added by this file (contract S2.7). Each crossing:
#   #1  exts_hclk -> neural_clk  APB register access, eits_apb_cdc 4-phase (u_cdc, TIMEOUT 1024) ....... exts_hclk | neural_clk
#   #2  neural_clk -> exts_hclk  plic_irq[7:0] levels, eits_vid_sync1 per bit (top s_irq[0..7]) ........ neural_clk | exts_hclk
#   #3  exts_hclk -> neural_clk  vid_err_any_h level, eits_vid_sync1 inside the island ................ exts_hclk | neural_clk
#   #4  ddr_hclk <-> dma_clk     AHB64 req/ack/reset levels, eits_p10_cdc_sync 4-phase (u_ddr_hub) ..... ddr_hclk | clk_x1
#   #5  neural_clk -> dma_clk    read/write requests, eits_p10_xfifo_a Gray pointers (u_xing) ........... neural_clk | clk_x1
#   #6  dma_clk -> neural_clk    read data, eits_p10_xfifo_a Gray pointers (u_xing) .................... clk_x1 | neural_clk
#   #7  neural_clk -> dma_clk    write data {mask,data}, eits_p10_xfifo_a STYLE 1 BSRAM (u_xing) ....... neural_clk | clk_x1
#   #8  dma_clk -> neural_clk    write completions, Gray counter ackg_q + 2-FF (u_xing) ................ clk_x1 | neural_clk
#   #9  reset/link levels        snn_reset_sync / eits_vid_sync1 inside u_xing ......................... clk_x1 | neural_clk
#   #10 cmos_pclk -> dma_clk     camera beats, eits_p10_async_fifo 512 x 288 (u_camring) ............... cmos_pclk | clk_x1
#   #11 neural_clk -> cmos_pclk  ring base/enable/epoch/ack, ONE eits_vid_snap(60) (u_camring) ......... neural_clk | cmos_pclk
#   #12 cmos_pclk -> neural_clk  writer/DMA bundles A+B, two eits_vid_snap (u_camring) ................. cmos_pclk | neural_clk
#   #13 dma_clk -> neural_clk    ring-DMA status + hub_busy/hub_err/cal_ok, snap/sync1 ................. clk_x1 | neural_clk
#   #14 ddr_hclk -> neural_clk   guard window-error counter, eits_vid_snap(8) (g_hub) ................. ddr_hclk | neural_clk
#   #15 dma_rst_n -> cmos_pclk   cam_be_rst_n / cam_fe_rst_n, snn_reset_sync(3) (u_camring) ........... reset event, same as #9
# The P10 instance paths (g_p10.u_isl, g_hub.u_ddr_hub, g_hub.u_xing, g_hub.u_camring) are not named by any constraint
# statement: clock groups match by clock name, so the generate prefix does not matter (S1.2). Per-crossing set_max_delay
# bounds on the Gray pointers (wptr_g/rptr_g/ackg_q, wgray/rgray, hold_src/data_dst) belong to the AUDIT variant only
# (eits_soc_p10_audit.sdc.frag, S2.7): clock groups take precedence over set_max_delay in this tool, so they would be
# no-ops here, and adding them would imply a timing check that does not exist. The genuine CDC in the V2 netlist
# (mem_clk <-> clk_x1 inside the vendor PHY, clk_pix -> clk_tmds_5x at the DVI reset release) keeps its V2 false paths,
# unchanged below; no path inside neural_clk, clk_x1/dma_clk, ddr_hclk, exts_hclk, clk or cmos_pclk is cut by this file.

# ---- V2 timing exceptions (07/11/2026, measured on the V2A video-chain probe: the paths below fail STA in every placement option)
# (a) Vendor DDR3 PHY, memory clock <-> its own divided clock: DLL STEP -> fabric registers (setup -6.0 ns), read_rclksel / hold -> DQS HOLD
#     (setup -2.7 ns), ides_calib -> IDES8_MEM CALIB (setup -0.2, hold -0.4 ns). All of them are quasi-static or held calibration controls inside the
#     encrypted PHY; the data paths of the interface live inside the IO logic (PCLK = clk_x1) and are not cut by this. Silicon behaviour: board only.
set_false_path -from [get_clocks {mem_clk}] -to [get_clocks {clk_x1}]
set_false_path -from [get_clocks {clk_x1}] -to [get_clocks {mem_clk}]
# (b) DVI TX: core_release (pixel domain, qualified at a blanking pixel) releases the asynchronous RESET of the OSER10 serialisers: recovery check
#     against the serial clock fails by up to -4.3 ns; no data path crosses between the two clocks of the TMDS PLL.
set_false_path -from [get_clocks {clk_pix}] -to [get_clocks {clk_tmds_5x}]

# ---- Diagnostics only (no constraint): the default timing report lists the 25 worst paths of the whole design, which hides the other
# clock domains behind the one that is tightest. These lines add the 25 worst setup paths of each domain to eits_soc.tr (07/11/2026:
# without them the video domain was invisible behind the DDR user clock; with them the CRC and snapshot paths of the VID block showed up).
report_timing -setup -from_clock [get_clocks {clk_pix}] -to_clock [get_clocks {clk_pix}] -max_paths 25 -max_common_paths 1
report_timing -setup -from_clock [get_clocks {clk_x1}] -to_clock [get_clocks {clk_x1}] -max_paths 25 -max_common_paths 1
report_timing -setup -from_clock [get_clocks {cmos_pclk}] -to_clock [get_clocks {cmos_pclk}] -max_paths 25 -max_common_paths 1
report_timing -setup -from_clock [get_clocks {neural_clk}] -to_clock [get_clocks {neural_clk}] -max_paths 25 -max_common_paths 1
report_timing -setup -from_clock [get_clocks {clk}] -to_clock [get_clocks {clk}] -max_paths 25 -max_common_paths 1

# ---- P10 diagnostics only (no constraint, S2.7 footer): the cross-domain worst paths that the asynchronous groups keep
# out of the default report. These lines add no timing check and cut nothing; if the tool errors on an empty cross-domain
# report, drop the offending line (the footer is diagnostic, S2.7).
report_timing -setup -from_clock [get_clocks {neural_clk}] -to_clock [get_clocks {clk_x1}] -max_paths 25 -max_common_paths 1
report_timing -setup -from_clock [get_clocks {clk_x1}] -to_clock [get_clocks {neural_clk}] -max_paths 25 -max_common_paths 1
report_timing -setup -from_clock [get_clocks {ddr_hclk}] -to_clock [get_clocks {clk_x1}] -max_paths 25 -max_common_paths 1
report_timing -setup -from_clock [get_clocks {clk_x1}] -to_clock [get_clocks {ddr_hclk}] -max_paths 25 -max_common_paths 1
report_timing -setup -from_clock [get_clocks {cmos_pclk}] -to_clock [get_clocks {clk_x1}] -max_paths 25 -max_common_paths 1
