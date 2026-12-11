// eits_free_primary.cst.frag - EXPERIMENT (07/11/2026), not part of the default build. Use with
//   EITS_CST_EXTRA=hardware/fpga/soc/constraints/eits_free_primary.cst.frag hardware/fpga/soc/flow/run_soc.sh ...
// Goal: give back PRIMARY global clock buffers held by AE350-internal nets (V0 uses PRIMARY 7/8; V1 camera 8/8;
// DDR3 clk_out, TMDS pixel clock and the camera PCLK need more).
// Result on V0.9 @ 100 MHz (run soc_v0o_e100_freeprim_*): PRIMARY 7/8 -> 6/8 (u_ae350/n250_3 left the PRIMARY
// buffers), 0 setup / 0 hold violations, neural_clk Fmax 100.99 MHz. The three gray_rd_ptr[5..7] nets of the
// flash RX FIFO (fanout 1 029 / 2 053 / 2 053) stayed on PRIMARY: the CLOCK_LOC lines for them were accepted
// without a message but had no effect (net-name spelling for bracketed nets still to be found).
CLOCK_LOC "u_ae350/n250_3" LOCAL_CLOCK;
CLOCK_LOC "u_ae350/u_RiscV_AE350_SOC/u_riscv_ae350_flash_top/u_gwspiflash/u_spi_fifo/u_spi_rxfifo/gray_rd_ptr[5]" LOCAL_CLOCK;
CLOCK_LOC "u_ae350/u_RiscV_AE350_SOC/u_riscv_ae350_flash_top/u_gwspiflash/u_spi_fifo/u_spi_rxfifo/gray_rd_ptr[6]" LOCAL_CLOCK;
CLOCK_LOC "u_ae350/u_RiscV_AE350_SOC/u_riscv_ae350_flash_top/u_gwspiflash/u_spi_fifo/u_spi_rxfifo/gray_rd_ptr[7]" LOCAL_CLOCK;
