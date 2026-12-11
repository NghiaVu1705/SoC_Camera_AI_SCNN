`timescale 1ns/1ps
// V1-lite top-level integration test: eits_soc_top_v1 (AE350 + PLL stand-ins, real camera subsystem, engine)
// with the behavioural OV5640 DVP source and SCCB slave of sim/models. The stub AE350 plays the firmware:
// CAM bring-up (SCCB table written, PCLK alive), one captured frame read through 0xE802_xxxx and compared with
// the deterministic pixel pattern, SYS status/feature bits, and an engine register access to prove V0 is intact.
module tb_soc_top_v1;
    reg clk = 1'b0;
    always #10 clk = ~clk;
    reg rst_n = 1'b0;
    wire uart2_txd; wire [4:0] state_led;
    tri flash_spi_clk, flash_spi_csn, flash_spi_mosi, flash_spi_miso, flash_spi_wpn, flash_spi_holdn;
    tri [4:0] mcu_gpio;
    wire cmos_pclk, cmos_vsync, cmos_href; wire [7:0] cmos_db;
    wire cmos_xclk, cmos_rst_n, cmos_pwdn; wire [2:0] i2c_sel;
    tri1 cmos_scl, cmos_sda;

    eits_soc_top_v1 #(.ENGINE_MHZ(50), .BUILD_ID(32'd20261107), .CAM_SIM_FAST(1)) dut (
        .clk(clk), .rst_n(rst_n), .uart2_txd(uart2_txd), .uart2_rxd(1'b1),
        .flash_spi_clk(flash_spi_clk), .flash_spi_csn(flash_spi_csn), .flash_spi_mosi(flash_spi_mosi),
        .flash_spi_miso(flash_spi_miso), .flash_spi_wpn(flash_spi_wpn), .flash_spi_holdn(flash_spi_holdn),
        .mcu_gpio(mcu_gpio), .state_led(state_led),
        .cmos_pclk(cmos_pclk), .cmos_vsync(cmos_vsync), .cmos_href(cmos_href), .cmos_db(cmos_db),
        .cmos_xclk(cmos_xclk), .cmos_rst_n(cmos_rst_n), .cmos_pwdn(cmos_pwdn),
        .cmos_scl(cmos_scl), .cmos_sda(cmos_sda), .i2c_sel(i2c_sel));

    // sensor: powered when PWDN low and RESET released; geometry 320 x 200 (decimated 40 x 25)
    wire stream_on = !cmos_pwdn && cmos_rst_n;
    wire [31:0] vs_count, fpos;
    eits_cam_dvp_model u_dvp (
        .en(stream_on), .hact(16'd320), .vact(16'd200), .hblank(16'd40), .vs_cycles(32'd20),
        .vbp(16'd4), .vfp(16'd4), .half_ps(32'd5950), .start_delay(32'd200),
        .pclk(cmos_pclk), .vsync(cmos_vsync), .href(cmos_href), .db(cmos_db),
        .vs_count(vs_count), .fpos_o(fpos));
    wire [31:0] sc_start, sc_stop, sc_bytes, sc_tx;
    eits_cam_sccb_model u_sccb (.nack_mode(1'b0), .scl(cmos_scl), .sda(cmos_sda),
        .n_start(sc_start), .n_stop(sc_stop), .n_bytes(sc_bytes), .n_tx(sc_tx));

    integer errors = 0, checks = 0, i, ok;
    reg [31:0] s;
    task check(input [8*40-1:0] name, input [31:0] got, input [31:0] exp);
        begin
            checks = checks + 1;
            if (got !== exp) begin errors = errors + 1; $display("MISMATCH %0s got=%08x exp=%08x t=%0t", name, got, exp, $time); end
        end
    endtask
    function [31:0] exp_sum;
        input integer nc, nr;
        integer c, r; reg [31:0] a;
        begin
            a = 0;
            for (r = 0; r < nr; r = r + 1) for (c = 0; c < nc; c = c + 1) a = a + {16'd0, u_dvp.pat(c * 8, r * 8)};
            exp_sum = a;
        end
    endfunction

    initial begin
        #1000 rst_n = 1'b1;
        wait (dut.u_clk_rst.ae_lock === 1'b1 && dut.u_clk_rst.neu_lock === 1'b1 && dut.main_pll_lock === 1'b1);
        wait (dut.ahb_rst_n === 1'b1 && dut.eng_alive === 1'b1);
        repeat (20) @(posedge dut.exts_hclk);

        dut.u_ae350.exts_rd32(32'hE8020000); check("CAM_ID", dut.u_ae350.q, 32'h4341_4D31);
        check("CAM_ID_err", {31'd0, dut.u_ae350.qerr}, 32'd0);
        dut.u_ae350.exts_rd32(32'hE8010020); check("SYS_FEATURES_cam", dut.u_ae350.q, 32'h5);
        check("I2C_SEL_J17", {29'd0, i2c_sel}, 32'd5);
        check("XCLK_running", {31'd0, cmos_xclk !== 1'bx}, 32'd1);

        // sequencer: PWDN -> RESET -> SETTLE -> RUN, SCCB table written, sensor streams PCLK
        // (SIM_FAST: ~17 ms of SCCB table writes; poll every 40 us)
        ok = 0;
        for (i = 0; i < 3000 && !ok; i = i + 1) begin
            dut.u_ae350.exts_rd32(32'hE8020008);
            if (dut.u_ae350.q[0] && dut.u_ae350.q[8]) ok = 1;
            else repeat (2000) @(posedge dut.exts_hclk);
        end
        check("CAM_CFG_DONE_and_PCLK_ALIVE", ok, 32'd1);
        check("CAM_no_cfg_error", {31'd0, dut.u_ae350.q[1]}, 32'd0);
        check("SCCB_transactions", {31'd0, (sc_tx > 100)}, 32'd1);
        dut.u_ae350.exts_rd32(32'hE801000C); check("SYS_STATUS_cam_alive", dut.u_ae350.q[3:0], 32'hB);

        // one frame
        dut.u_ae350.exts_wr32(32'hE8020004, 32'h0000_0003);       // CAM_EN | ARM
        ok = 0;
        for (i = 0; i < 3000 && !ok; i = i + 1) begin
            dut.u_ae350.exts_rd32(32'hE8020008);
            if (dut.u_ae350.q[17]) ok = 1;
            else repeat (500) @(posedge dut.exts_hclk);
        end
        check("CAP_DONE", ok, 32'd1);
        dut.u_ae350.exts_rd32(32'hE8020010); check("MEAS", dut.u_ae350.q, {16'd200, 16'd320});
        dut.u_ae350.exts_rd32(32'hE8020020); check("CAP_COUNT", dut.u_ae350.q, 32'd1000);
        dut.u_ae350.exts_rd32(32'hE8020014); check("CAP_SUM", dut.u_ae350.q, exp_sum(40, 25));
        dut.u_ae350.exts_rd32(32'hE802001C); check("PCLK_KHZ_ok", {31'd0, (dut.u_ae350.q > 80000 && dut.u_ae350.q < 88000)}, 32'd1);
        dut.u_ae350.exts_rd32(32'hE8021000); check("BUF_k0", dut.u_ae350.q, {u_dvp.pat(8, 0), u_dvp.pat(0, 0)});
        dut.u_ae350.exts_rd32(32'hE8021004); check("BUF_k1", dut.u_ae350.q, {u_dvp.pat(24, 0), u_dvp.pat(16, 0)});
        dut.u_ae350.exts_rd32(32'hE8021000 + 4 * (12 * 80 + 7)); check("BUF_mid", dut.u_ae350.q, {u_dvp.pat(8 * (2 * 7 + 1), 8 * 12), u_dvp.pat(8 * (2 * 7), 8 * 12)});   // row stride 160 pixels = 80 words
        dut.u_ae350.exts_rd32(32'hE8021000 + 4 * (24 * 80 + 19)); check("BUF_last", dut.u_ae350.q, {u_dvp.pat(312, 192), u_dvp.pat(304, 192)});

        // engine still reachable (V0 intact) and an unmapped CAM offset errors
        dut.u_ae350.exts_rd32(32'hE8000000); check("ENG_ID", dut.u_ae350.q, 32'h4549_5453);
        dut.u_ae350.exts_rd32(32'hE8020100); check("CAM_unmapped_err", {31'd0, dut.u_ae350.qerr}, 32'd1);
        dut.u_ae350.exts_rd32(32'hE8000000); check("ENG_ID_after_err", dut.u_ae350.q, 32'h4549_5453);

        $display("TB_SOC_TOP_V1: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end
    initial begin #900_000_000; $display("TB_SOC_TOP_V1: FAIL watchdog checks=%0d errors=%0d", checks, errors); $finish; end
endmodule
