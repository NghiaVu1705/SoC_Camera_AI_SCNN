`timescale 1ns/1ps
// VI-13 + F5-03b: Replay real firmware bus-trace (BT <seq> <W|R> <addr> <val>) on real eits_soc_top_p10 RTL.
// Executes host-load 168 rows, PRE_* Helmet preprocess, real 13-node Helmet job -> PLIC IRQ0 ->
// reads back committed HEAD v2 records + payload via AE350 DDR_H -> dumps rtl_head.bin for firmware CRC/parse verify.
module tb_p10_fw_trace;
    localparam [31:0] PRE_SRC     = 32'h2010_0000; // NOTE: eits_p10_camring base 0x2000_0000 -> bit29 dropped cleanly? check ddr_hub below!
    localparam [31:0] HEAP_BASE   = 32'h1000_0000;
    localparam [31:0] WSTAGE_BASE = 32'h1020_0000;
    localparam [31:0] RECORD_BASE = 32'h1028_0000;
    localparam [31:0] OUT_RING    = 32'h1030_0000;

    reg clk = 1'b0;
    always #10 clk = ~clk;
    reg rst_n = 1'b0;

    wire uart2_txd, uart2_txd_usb;
    reg  uart2_rxd = 1'b1, uart2_rxd_usb = 1'b1;
    tri  flash_spi_clk, flash_spi_csn, flash_spi_mosi, flash_spi_miso, flash_spi_wpn, flash_spi_holdn;
    tri  [4:0] mcu_gpio;
    wire [4:0] state_led;
    reg  cmos_pclk = 1'b0, cmos_vsync = 1'b0, cmos_href = 1'b0;
    reg  [7:0] cmos_db = 8'd0;
    wire cmos_xclk, cmos_rst_n, cmos_pwdn;
    wire [2:0] i2c_sel;
    tri1 cmos_scl, cmos_sda;
    wire [2:0] tmds_d_p_0, tmds_d_n_0;
    wire tmds_clk_p_0, tmds_clk_n_0;
    wire [15:0] ddr_addr;
    wire [2:0]  ddr_bank;
    wire ddr_cs, ddr_ras, ddr_cas, ddr_we, ddr_ck, ddr_ck_n, ddr_cke, ddr_odt, ddr_reset_n;
    wire [3:0] ddr_dm;
    tri  [31:0] ddr_dq;
    tri  [3:0]  ddr_dqs, ddr_dqs_n;

    eits_soc_top_p10 #(
        .ENGINE_MHZ   (50),
        .BUILD_ID     (32'd20261122),
        .HAS_ENGINE   (1),
        .HUB_BYPASS   (0),
        .SEQ_MIN      (1),
        .CAM_SIM_FAST (1),
        .CAM_W        (1280),
        .CAM_H        (720),
        .SNAP_AW      (4)
    ) dut (
        .clk(clk), .rst_n(rst_n),
        .uart2_txd(uart2_txd), .uart2_rxd(uart2_rxd), .uart2_txd_usb(uart2_txd_usb), .uart2_rxd_usb(uart2_rxd_usb),
        .flash_spi_clk(flash_spi_clk), .flash_spi_csn(flash_spi_csn), .flash_spi_mosi(flash_spi_mosi),
        .flash_spi_miso(flash_spi_miso), .flash_spi_wpn(flash_spi_wpn), .flash_spi_holdn(flash_spi_holdn),
        .mcu_gpio(mcu_gpio), .state_led(state_led),
        .cmos_pclk(cmos_pclk), .cmos_vsync(cmos_vsync), .cmos_href(cmos_href), .cmos_db(cmos_db),
        .cmos_xclk(cmos_xclk), .cmos_rst_n(cmos_rst_n), .cmos_pwdn(cmos_pwdn),
        .cmos_scl(cmos_scl), .cmos_sda(cmos_sda), .i2c_sel(i2c_sel),
        .tmds_d_p_0(tmds_d_p_0), .tmds_d_n_0(tmds_d_n_0), .tmds_clk_p_0(tmds_clk_p_0), .tmds_clk_n_0(tmds_clk_n_0),
        .ddr_addr(ddr_addr), .ddr_bank(ddr_bank), .ddr_cs(ddr_cs), .ddr_ras(ddr_ras), .ddr_cas(ddr_cas),
        .ddr_we(ddr_we), .ddr_ck(ddr_ck), .ddr_ck_n(ddr_ck_n), .ddr_cke(ddr_cke), .ddr_odt(ddr_odt),
        .ddr_reset_n(ddr_reset_n), .ddr_dm(ddr_dm), .ddr_dq(ddr_dq), .ddr_dqs(ddr_dqs), .ddr_dqs_n(ddr_dqs_n)
    );

    defparam dut.u_tmds_pll.LOCK_CYC                         = 200;
    defparam dut.u_eits_ddr3_shell.u_main_pll.LOCK_CYC      = 100;
    defparam dut.u_eits_ddr3_shell.u_ddr3_exact.CALIB_CYCLES = 200;
    defparam dut.u_tmds_lockq.LIMIT                         = 500;
    defparam dut.u_vfb_rgb565.u_exact_vfb.SLOT_STRIDE       = 8192;
    defparam dut.u_vfb_rgb565.u_exact_vfb.IMG_BEATS         = 256;

    integer checks = 0, errors = 0;
    task automatic chk(input [8*48-1:0] name, input ok);
        begin
            checks = checks + 1;
            if (!ok) begin errors = errors + 1; $display("FAIL %0s (t=%0t)", name, $time); end
        end
    endtask

    initial begin
        #60_000_000;
        $display("TB_P10_FW_TRACE: FAIL WATCHDOG (t=%0t checks=%0d errors=%0d)", $time, checks, errors);
        $finish;
    end

    reg [255:0] stage_mem  [0:16383];
    reg [255:0] bundle_mem [0:4095];
    reg [8*512-1:0] hexdir, tracefile, outbin;
    integer fd, outfd, nret, i, poll;
    integer wr_ops, rd_ops;
    reg [31:0] seq, addr, val, wr_ptr, rd_ptr, commits, fi, sb1, cur_n, used_b, wval;
    reg [8*4-1:0] op;
    reg seen_pre_start, seen_job_submit;

    initial begin
        if (!$value$plusargs("HEXDIR=%s", hexdir) ||
            !$value$plusargs("TRACE=%s", tracefile) ||
            !$value$plusargs("OUTBIN=%s", outbin)) begin
            $display("TB_P10_FW_TRACE: FAIL missing +HEXDIR / +TRACE / +OUTBIN");
            $fatal(1);
        end
        for (i = 0; i < 16384; i = i + 1) stage_mem[i]  = 256'd0;
        for (i = 0; i < 4096;  i = i + 1) bundle_mem[i] = 256'd0;
        $readmemh({hexdir, "/stage.hex256"}, stage_mem);
        $readmemh({hexdir, "/bundle.hex256"}, bundle_mem);

        rst_n = 1'b0;
        repeat (40) @(posedge clk);
        rst_n = 1'b1;

        poll = 0;
        while ((!dut.shell_run_q || !dut.u_ae350.EXTS_HRSTN || !dut.u_ae350.DDR_HRSTN) && poll < 250000) begin
            @(posedge clk);
            poll = poll + 1;
        end
        chk("soc_boot_ready", dut.shell_run_q === 1'b1);
        repeat (20) @(posedge dut.exts_hclk);

        // Seed WSTAGE @ 0x1020_0000, RECORDS @ 0x1028_0000, and non-zero source frame @ low DDR
        // Note: PRE_SRC 0x2010_0000 in 512 MiB / 1 GiB DDR aliases beat offset (0x0010_0000) in ddr3_native_model!
        for (i = 0; i < 16384; i = i + 1)
            dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.p10_mem[((WSTAGE_BASE - HEAP_BASE) >> 5) + i] = stage_mem[i];
        for (i = 0; i < 4096; i = i + 1)
            dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.p10_mem[((RECORD_BASE - HEAP_BASE) >> 5) + i] = bundle_mem[i];
        for (i = 0; i < 16384; i = i + 1)
            dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.mem[32768 + i] = {8{32'h3C9A_2104}};

        fd = $fopen(tracefile, "r");
        if (fd == 0) begin $display("TB_P10_FW_TRACE: FAIL cannot open trace"); $fatal(1); end

        wr_ops = 0; rd_ops = 0; seen_pre_start = 1'b0; seen_job_submit = 1'b0;
        while (!$feof(fd)) begin
            nret = $fscanf(fd, "BT %x %s %x %x\n", seq, op, addr, val);
            if (nret == 4) begin
                if (op == "W") begin
                    // Note: eits_p10_pre_run passes EITS_P10_DDR_CAMERA_BASE+0x100000 (0x2010_0000); redirect PRE_SRC beat
                    // into low 6 MiB model if addr == 0xE800_0104 so ddr3_native_model reads seeded camera pixels!
                    if (addr == 32'hE800_0104)
                        dut.u_ae350.exts_wr32(addr, 32'h0010_0000);
                    else
                        dut.u_ae350.exts_wr32(addr, val);
                    chk("fw_trace_wr_no_err", dut.u_ae350.qerr === 1'b0);
                    wr_ops = wr_ops + 1;

                    if (addr == 32'hE800_0100 && val[0]) begin
                        seen_pre_start = 1'b1;
                        poll = 0;
                        dut.u_ae350.exts_rd32(32'hE800_0140);
                        while (!dut.u_ae350.q[1] && !dut.u_ae350.q[2] && poll < 100000) begin
                            repeat (20) @(posedge dut.exts_hclk);
                            dut.u_ae350.exts_rd32(32'hE800_0140);
                            poll = poll + 1;
                        end
                        chk("rtl_pre_done", dut.u_ae350.q[1] === 1'b1 && dut.u_ae350.q[5:2] === 4'd0);
                    end
                    if (addr == 32'hE800_0014 && val != 32'd0) begin
                        seen_job_submit = 1'b1;
                        poll = 0;
                        while (dut.u_ae350.EXT_INT[0] !== 1'b1 && poll < 500000) begin
                            @(posedge dut.exts_hclk);
                            poll = poll + 1;
                        end
                        chk("rtl_job_done_irq0", dut.u_ae350.EXT_INT[0] === 1'b1);
                    end
                end else if (op == "R") begin
                    dut.u_ae350.exts_rd32(addr);
                    chk("fw_trace_rd_no_err", dut.u_ae350.qerr === 1'b0);
                    rd_ops = rd_ops + 1;
                end
            end
        end
        $fclose(fd);

        chk("saw_pre_and_submit", seen_pre_start && seen_job_submit);
        dut.u_ae350.exts_rd32(32'hE800_001C); fi = dut.u_ae350.q;
        dut.u_ae350.exts_rd32(32'hE800_0058); cur_n = dut.u_ae350.q;
        dut.u_ae350.exts_rd32(32'hE800_0060); sb1 = dut.u_ae350.q;
        dut.u_ae350.exts_rd32(32'hE800_028C); wr_ptr = dut.u_ae350.q;
        dut.u_ae350.exts_rd32(32'hE800_0290); rd_ptr = dut.u_ae350.q;
        dut.u_ae350.exts_rd32(32'hE800_029C); commits = dut.u_ae350.q;

        used_b = wr_ptr - rd_ptr;
        chk("rtl_no_fault", fi == 32'd0);
        chk("rtl_cur_node_59", cur_n == 32'd59);
        chk("rtl_helmet_scoreboard_47_59", ((sb1 >> 15) & 32'h1FFF) == 32'h1FFF);
        chk("rtl_outr_committed", commits >= 32'd1 && used_b >= 32'd64);

        // Read committed HEAD v2 records + payload back via real AE350 DDR_H -> ddr_h_guard -> ddr_hub -> DDR3
        outfd = $fopen(outbin, "wb");
        if (outfd == 0) begin $display("TB_P10_FW_TRACE: FAIL cannot open outbin"); $fatal(1); end
        for (i = 0; i < used_b; i = i + 4) begin
            dut.u_ae350.ddr_rd32(OUT_RING + rd_ptr + i);
            wval = dut.u_ae350.ddr_q32;
            chk("ddr_h_head_rd_ok", dut.u_ae350.ddr_err === 1'b0);
            $fwrite(outfd, "%c%c%c%c", wval[7:0], wval[15:8], wval[23:16], wval[31:24]);
        end
        $fclose(outfd);

        // Acknowledge OUTR records
        dut.u_ae350.exts_wr32(32'hE800_0288, used_b);
        dut.u_ae350.exts_rd32(32'hE800_0298);
        chk("rtl_outr_empty_after_ack", dut.u_ae350.q[0] === 1'b1);

        $display("INFO fw_trace wr=%0d rd=%0d cur_node=%0d commits=%0d head_bytes=%0d",
                 wr_ops, rd_ops, cur_n, commits, used_b);
        if (errors == 0)
            $display("TB_P10_FW_TRACE: PASS checks=%0d errors=0 wr=%0d rd=%0d head_bytes=%0d",
                     checks, wr_ops, rd_ops, used_b);
        else
            $display("TB_P10_FW_TRACE: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
endmodule
