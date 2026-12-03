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
set_clock_groups -asynchronous -group [get_clocks {cmos_pclk}] -group [get_clocks {clk ae_core exts_hclk ddr_hclk neural_clk rtc_clk_32k flash_spi_pad flash_spi_clk}]
