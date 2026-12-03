`timescale 1ns/1ps
// Top-level integration test of eits_soc_top with behavioural stand-ins for the AE350 hard core and the two
// PLL wrappers (sim/models). Plays the firmware's role through the stub's EXTS master tasks: reset/lock
// sequencing, SYS and ENGINE registers, an engine job with results checked against the Python model,
// the engine IRQ on EXT_INT[0], LED override, and the DDR_H terminator answering with an AHB error.
module tb_soc_top;
    parameter ENGINE_MHZ = 100;
    parameter JW = 613;
    reg clk = 1'b0;
    always #10 clk = ~clk;                       // 50 MHz oscillator
    reg rst_n = 1'b0;
    wire uart2_txd; reg uart2_rxd = 1'b1;
    wire [4:0] state_led;
    tri flash_spi_clk, flash_spi_csn, flash_spi_mosi, flash_spi_miso, flash_spi_wpn, flash_spi_holdn;
    tri [4:0] mcu_gpio;

    eits_soc_top #(.ENGINE_MHZ(ENGINE_MHZ), .BUILD_ID(32'd20261107)) dut (
        .clk(clk), .rst_n(rst_n), .uart2_txd(uart2_txd), .uart2_rxd(uart2_rxd),
        .flash_spi_clk(flash_spi_clk), .flash_spi_csn(flash_spi_csn), .flash_spi_mosi(flash_spi_mosi),
        .flash_spi_miso(flash_spi_miso), .flash_spi_wpn(flash_spi_wpn), .flash_spi_holdn(flash_spi_holdn),
        .mcu_gpio(mcu_gpio), .state_led(state_led));

    integer errors = 0, checks = 0;
    task check(input [255:0] name, input [31:0] got, input [31:0] exp);
        begin
            checks = checks + 1;
            if (got !== exp) begin errors = errors + 1; $display("MISMATCH %0s got=%08x exp=%08x t=%0t", name, got, exp, $time); end
        end
    endtask

    reg [31:0] mem [0:16*JW-1];
    reg [1023:0] vecfile;
    integer i, j, base, ok, pp, w, npix;
    reg [31:0] stcfg, v1;

    task load_job(input integer jb);
        begin
            base = jb * JW;
            dut.u_ae350.exts_wr32(32'hE8000040, mem[base]);
            for (i = 0; i < 12; i = i + 1) dut.u_ae350.exts_wr32(32'hE8000100 + 4*i, mem[base + 1 + i]);
            for (i = 0; i < 12; i = i + 1) dut.u_ae350.exts_wr32(32'hE8000140 + 4*i, mem[base + 13 + i]);
            for (i = 0; i < 12; i = i + 1) dut.u_ae350.exts_wr32(32'hE8000180 + 4*i, mem[base + 25 + i]);
            for (i = 0; i < 128; i = i + 1) dut.u_ae350.exts_wr32(32'hE8000200 + 4*i, mem[base + 37 + i]);
            for (i = 0; i < 192; i = i + 1) dut.u_ae350.exts_wr32(32'hE8000400 + (i/48)*32'hC0 + (i%48)*4, mem[base + 165 + i]);
        end
    endtask

    initial begin
        if (!$value$plusargs("VEC=%s", vecfile)) vecfile = "vectors.hex";
        $readmemh(vecfile, mem);
        #1000 rst_n = 1'b1;
        // power-up: 2 ms debounce, PLL lock stubs 20 us, synchronisers
        wait (dut.u_clk_rst.ae_lock === 1'b1 && dut.u_clk_rst.neu_lock === 1'b1);
        wait (dut.ahb_rst_n === 1'b1 && dut.eng_alive === 1'b1);
        repeat (20) @(posedge dut.exts_hclk);

        // identity / SYS
        dut.u_ae350.exts_rd32(32'hE8010000); check("SYS_ID", dut.u_ae350.q, 32'h5359_5331);
        dut.u_ae350.exts_rd32(32'hE8010004); check("SYS_BUILD", dut.u_ae350.q, 32'd20261107);
        dut.u_ae350.exts_rd32(32'hE8010008); check("SYS_CLK", dut.u_ae350.q, {16'd50, ENGINE_MHZ[15:0]});
        dut.u_ae350.exts_rd32(32'hE801000C); check("SYS_STATUS", dut.u_ae350.q, 32'h3);
        dut.u_ae350.exts_wr32(32'hE8010010, 32'h1357_9BDF);
        dut.u_ae350.exts_rd32(32'hE8010010); check("SCRATCH", dut.u_ae350.q, 32'h1357_9BDF);
        dut.u_ae350.exts_rd32(32'hE8000000); check("ENG_ID", dut.u_ae350.q, 32'h4549_5453);
        dut.u_ae350.exts_rd32(32'hE802_0000); check("CAM_slot_err_in_V0", {31'd0, dut.u_ae350.qerr}, 32'd1);
        dut.u_ae350.exts_rd32(32'hE8000050); check("ENG_unmapped_err", {31'd0, dut.u_ae350.qerr}, 32'd1);
        dut.u_ae350.exts_rd32(32'hE8000000); check("ENG_ID_after_err", dut.u_ae350.q, 32'h4549_5453);

        // LEDs (active low): ae_lock => led[4] lit (0); SYS.LED override all on => 5'b00000
        repeat (10) @(posedge clk);
        check("LED4_ae_lock", {31'd0, state_led[4]}, 32'd0);
        dut.u_ae350.exts_wr32(32'hE8010018, 32'h0000_011F);
        repeat (10) @(posedge clk);
        check("LED_override_all_on", {27'd0, state_led}, 32'd0);
        dut.u_ae350.exts_wr32(32'hE8010018, 32'h0000_0100);
        repeat (10) @(posedge clk);
        check("LED_override_all_off", {27'd0, state_led}, 32'h1F);
        dut.u_ae350.exts_wr32(32'hE8010018, 32'h0);

        // UART idle level
        check("UART_idle", {31'd0, uart2_txd}, 32'd1);

        // DDR_H terminator answers with an error and does not hang
        dut.u_ae350.ddr_probe(32'h0000_0000);
        check("DDR_H_error", {31'd0, dut.u_ae350.ddr_err}, 32'd1);

        // engine job through the whole chain, IRQ on EXT_INT[0]
        dut.u_ae350.exts_wr32(32'hE8000004, 32'h5);      // ENABLE | IRQ_EN
        for (j = 1; j <= 2; j = j + 1) begin
            load_job(j);
            dut.u_ae350.exts_wr32(32'hE8000014, 32'h0000_A000 + j);
            ok = 0;
            for (i = 0; i < 600 && !ok; i = i + 1) begin
                dut.u_ae350.exts_rd32(32'hE8000008);
                if (dut.u_ae350.q[7]) ok = 1;
            end
            check("JOB_DONE", ok, 32'd1);
            repeat (6) @(posedge dut.exts_hclk);
            check("EXT_INT0_high", {31'd0, dut.u_ae350.EXT_INT[0]}, 32'd1);
            stcfg = mem[j*JW];
            npix = stcfg[3:0] + 1;
            for (pp = 0; pp < npix; pp = pp + 1)
                for (w = 0; w < 32; w = w + 1) begin
                    dut.u_ae350.exts_rd32(32'hE8000800 + pp*32'h80 + w*4);
                    check("RESULT", dut.u_ae350.q, mem[j*JW + 357 + pp*32 + w]);
                end
            dut.u_ae350.exts_wr32(32'hE800000C, 32'h1);   // W1C
            repeat (6) @(posedge dut.exts_hclk);
            check("EXT_INT0_low", {31'd0, dut.u_ae350.EXT_INT[0]}, 32'd0);
        end

        $display("TB_SOC_TOP(ENGINE_MHZ=%0d): %0s checks=%0d errors=%0d", ENGINE_MHZ, (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end
    initial begin #600_000_000; $display("TB_SOC_TOP: FAIL watchdog checks=%0d errors=%0d", checks, errors); $finish; end
endmodule
