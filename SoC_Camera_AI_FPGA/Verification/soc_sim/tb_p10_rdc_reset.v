`timescale 1ns/1ps
// VD-05: Reset-Domain-Crossing (RDC) & mid-transaction reset verification on eits_soc_top_p10 (p10c).
// Exercises concurrent transactions across PRE, ENGINE (Helmet 13-node), CAMR, VFB/VID, and AE350 CPU DDR_H,
// and injects four mid-transaction resets across the independent reset trees:
//   1. CTRL.SOFT_RESET (neural_clk dp_rst_rep[7:0] / u_dr): mid-flight Helmet conv job -> clean abort/quiescent -> fresh Helmet job PASS.
//   2. DDR3 shell inj_calib_drop (async ddr_resetn / dma_rst_n / dma_rst_rep / hub_rst_cpu_q / hub_rst_arb_q / u_xing / u_camring):
//      asserted mid-flight during CPU DDR_H + PRE + CAMR + ENGINE -> verify async assertion, sync release ordering, X-free recovery, fresh PRE + Helmet + DDR_H PASS.
//   3. Neural PLL lock_kill (async neu_rst_async_n -> neural_rst_n / neu_rst_eng_n / neu_rst_per_n):
//      asserted mid-flight during ENGINE + PRE -> verify recovery + X-free status + fresh Helmet job PASS.
//   4. Top-level EXT rst_n assertion mid-flight during active ENGINE + CAMR -> verify full debounce/PLL/DDR3 reboot + fresh Helmet job PASS.
module tb_p10_rdc_reset;
    localparam [31:0] RING_BASE   = 32'h0010_0000;
    localparam [31:0] PRE_SRC     = 32'h0020_0000;
    localparam [31:0] PRE_DST     = 32'h1000_0000;
    localparam [31:0] WSTAGE_BASE = 32'h1020_0000;
    localparam [31:0] RECORD_BASE = 32'h1028_0000;
    localparam [31:0] HEAP_BASE   = 32'h1000_0000;
    localparam [31:0] OUT_RING    = 32'h1030_0000;

    reg clk = 1'b0;
    always #10 clk = ~clk;
    reg rst_n = 1'b0;

    wire uart2_txd, uart2_txd_usb;
    reg  uart2_rxd = 1'b1, uart2_rxd_usb = 1'b1;
    tri  flash_spi_clk, flash_spi_csn, flash_spi_mosi, flash_spi_miso, flash_spi_wpn, flash_spi_holdn;
    tri  [4:0] mcu_gpio;
    wire [4:0] state_led;
    wire cmos_pclk, cmos_vsync, cmos_href;
    wire [7:0] cmos_db;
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
        .CAM_W        (64),
        .CAM_H        (16),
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

    // Speed up PLL/calib/VFB for multiple reset cycles within sim budget
    defparam dut.u_tmds_pll.LOCK_CYC                         = 200;
    defparam dut.u_eits_ddr3_shell.u_main_pll.LOCK_CYC      = 100;
    defparam dut.u_eits_ddr3_shell.u_ddr3_exact.CALIB_CYCLES = 200;
    defparam dut.u_tmds_lockq.LIMIT                         = 500;
    defparam dut.u_vfb_rgb565.u_exact_vfb.SLOT_STRIDE       = 8192;
    defparam dut.u_vfb_rgb565.u_exact_vfb.IMG_BEATS         = 256;

    wire stream_on = !cmos_pwdn && cmos_rst_n;
    wire [31:0] vs_count, fpos;
    eits_cam_dvp_model u_dvp (
        .en(stream_on), .hact(16'd64), .vact(16'd16), .hblank(16'd16), .vs_cycles(32'd10),
        .vbp(16'd2), .vfp(16'd2), .half_ps(32'd5000), .start_delay(32'd20),
        .pclk(cmos_pclk), .vsync(cmos_vsync), .href(cmos_href), .db(cmos_db),
        .vs_count(vs_count), .fpos_o(fpos)
    );
    wire [31:0] sc_start, sc_stop, sc_bytes, sc_tx;
    eits_cam_sccb_model u_sccb (
        .nack_mode(1'b0), .scl(cmos_scl), .sda(cmos_sda),
        .n_start(sc_start), .n_stop(sc_stop), .n_bytes(sc_bytes), .n_tx(sc_tx)
    );

    integer checks = 0;
    integer errors = 0;
    task automatic chk(input [8*64-1:0] name, input ok);
        begin
            checks = checks + 1;
            if (!ok) begin
                errors = errors + 1;
                $display("FAIL %0s (t=%0t)", name, $time);
            end
        end
    endtask

    task automatic exts_wr(input [31:0] a, input [31:0] d);
        begin
            dut.u_ae350.exts_wr32(a, d);
            if (dut.u_ae350.qerr !== 1'b0) begin
                errors = errors + 1;
                $display("FAIL exts_wr err addr=%h t=%0t", a, $time);
            end
        end
    endtask

    task automatic exts_rd(input [31:0] a, output [31:0] d);
        begin
            dut.u_ae350.exts_rd32(a);
            d = dut.u_ae350.q;
            if (dut.u_ae350.qerr !== 1'b0) begin
                errors = errors + 1;
                $display("FAIL exts_rd err addr=%h t=%0t", a, $time);
            end
        end
    endtask

    task automatic wait_boot(input [8*32-1:0] tag, input bit check_quiescent);
        integer poll;
        begin
            poll = 0;
            while ((!dut.shell_run_q || !dut.u_ae350.EXTS_HRSTN || !dut.u_ae350.DDR_HRSTN || !dut.u_clk_rst.neu_lock) && poll < 300000) begin
                @(posedge clk);
                poll = poll + 1;
            end
            chk({tag, "_shell_run"}, dut.shell_run_q === 1'b1 && dut.u_ae350.EXTS_HRSTN === 1'b1 && dut.u_ae350.DDR_HRSTN === 1'b1);
            poll = 0;
            while ((!dut.g_hub.u_ddr_hub.hub_rst_cpu_q || !dut.g_hub.u_ddr_hub.hub_rst_arb_q ||
                    !dut.g_p10.u_isl.neu_rst_eng_n || !dut.g_p10.u_isl.neu_rst_per_n ||
                    (&dut.g_p10.u_isl.u_eng.dp_rst_rep) !== 1'b1 ||
                    (check_quiescent && !dut.g_p10.u_isl.u_eng.quiescent)) && poll < 20000) begin
                @(posedge clk);
                poll = poll + 1;
            end
            chk({tag, "_replicas_rel"}, dut.g_hub.u_ddr_hub.hub_rst_cpu_q === 1'b1 &&
                                        dut.g_hub.u_ddr_hub.hub_rst_arb_q === 1'b1 &&
                                        dut.g_p10.u_isl.neu_rst_eng_n === 1'b1 &&
                                        dut.g_p10.u_isl.neu_rst_per_n === 1'b1 &&
                                        &dut.g_p10.u_isl.u_eng.dp_rst_rep === 1'b1 &&
                                        (!check_quiescent || dut.g_p10.u_isl.u_eng.quiescent === 1'b1));
            repeat (30) @(posedge dut.exts_hclk);
        end
    endtask

    reg [127:0] desc_mem   [0:83];
    reg [127:0] param_mem  [0:83];
    reg [255:0] stage_mem  [0:16383];
    reg [255:0] bundle_mem [0:4095];
    reg [8*512-1:0] hexdir;

    task automatic seed_ddr_and_load_host;
        integer i;
        reg [31:0] v;
        begin
            for (i = 0; i < 16384; i = i + 1)
                dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.p10_mem[((WSTAGE_BASE - HEAP_BASE) >> 5) + i] = stage_mem[i];
            for (i = 0; i < 4096; i = i + 1)
                dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.p10_mem[((RECORD_BASE - HEAP_BASE) >> 5) + i] = bundle_mem[i];
            for (i = 0; i < 256; i = i + 1)
                dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.mem[(PRE_SRC >> 5) + i] = {8{32'h7BEF_39E7}};

            exts_wr(32'hE800_0080, 32'h0000_0100);
            for (i = 0; i < 84; i = i + 1) begin
                exts_wr(32'hE800_0084, desc_mem[i][31:0]);
                exts_wr(32'hE800_0084, desc_mem[i][63:32]);
                exts_wr(32'hE800_0084, desc_mem[i][95:64]);
                exts_wr(32'hE800_0084, desc_mem[i][127:96]);
            end
            exts_wr(32'hE800_0080, 32'h0000_0180);
            for (i = 0; i < 84; i = i + 1) begin
                exts_wr(32'hE800_0084, param_mem[i][31:0]);
                exts_wr(32'hE800_0084, param_mem[i][63:32]);
                exts_wr(32'hE800_0084, param_mem[i][95:64]);
                exts_wr(32'hE800_0084, param_mem[i][127:96]);
            end
            exts_wr(32'hE800_0050, RECORD_BASE);
            exts_wr(32'hE800_0078, WSTAGE_BASE + 32'h0005_FA00);
            exts_wr(32'hE800_0054, 32'd84);
            exts_wr(32'hE800_007C, 32'd84);
            exts_wr(32'hE800_006C, 32'd1048576);
            exts_wr(32'hE800_0074, 32'h0000_00FF);
            exts_wr(32'hE800_000C, 32'h0000_00FF);
            exts_wr(32'hE800_0004, 32'h0000_0005); // ENABLE | IRQ_EN
            exts_wr(32'hE800_0240, RING_BASE);
            exts_rd(32'hE800_0300, v);
            chk("ddrx_cal_link_ok", v[0] === 1'b1 && v[5] === 1'b1);
        end
    endtask

    task automatic run_helmet_and_verify(input [8*32-1:0] tag, input [15:0] frame_id, input [31:0] prev_commits);
        integer poll;
        reg [31:0] fi, commits;
        reg [63:0] d64, pre64;
        begin
            // 1. Run PRE job + verify non-zero output via CPU DDR_H
            exts_wr(32'hE800_0144, 32'h0000_0001);
            exts_wr(32'hE800_0104, PRE_SRC);
            exts_wr(32'hE800_0108, PRE_DST);
            exts_wr(32'hE800_010C, 32'h0060_0060);
            exts_wr(32'hE800_0110, 32'h0000_0000);
            exts_wr(32'hE800_0114, 32'h0060_0060);
            exts_wr(32'hE800_0118, 32'h0100_0100);
            exts_wr(32'hE800_0100, 32'h0000_0003); // Helmet PRE START
            poll = 0;
            while (poll < 200000) begin
                exts_rd(32'hE800_0140, fi);
                if (fi[1]) break;
                poll = poll + 1;
            end
            chk({tag, "_pre_done"}, fi[1] === 1'b1 && fi[2] === 1'b0);
            dut.u_ae350.ddr_rd64(PRE_DST);
            pre64 = dut.u_ae350.ddr_q;
            chk({tag, "_pre_ddr_nonzero"}, dut.u_ae350.ddr_err === 1'b0 && pre64 !== 64'd0);

            // 2. Run Helmet 13-node engine job + verify head commit + X-free status
            exts_wr(32'hE800_000C, 32'h0000_00FF);
            exts_wr(32'hE800_0090, 32'd1018);
            exts_wr(32'hE800_0094, 32'h0006_7140);
            exts_wr(32'hE800_0010, {frame_id, 6'd0, 2'd1, 8'd47});
            exts_wr(32'hE800_0014, 32'h0000_0021);
            poll = 0;
            while (dut.u_ae350.EXT_INT[0] !== 1'b1 && poll < 500000) begin
                @(posedge dut.exts_hclk);
                poll = poll + 1;
            end
            exts_rd(32'hE800_001C, fi);
            exts_rd(32'hE800_029C, commits);
            dut.u_ae350.ddr_rd64(OUT_RING);
            d64 = dut.u_ae350.ddr_q;
            chk({tag, "_helmet_ok"}, dut.u_ae350.EXT_INT[0] === 1'b1 && fi === 32'd0 &&
                                     commits > prev_commits && d64[31:0] == 32'h4548_4452);
            exts_wr(32'hE800_000C, 32'h0000_00FF);
        end
    endtask

    task automatic start_concurrent_activity;
        begin
            // Start CAMR + PRE + Helmet concurrently in flight
            exts_wr(32'hE800_0264, 32'h0000_0001); // CAMR enable
            exts_wr(32'hE800_0144, 32'h0000_0001);
            exts_wr(32'hE800_0104, PRE_SRC);
            exts_wr(32'hE800_0108, PRE_DST);
            exts_wr(32'hE800_010C, 32'h0060_0060);
            exts_wr(32'hE800_0110, 32'h0000_0000);
            exts_wr(32'hE800_0114, 32'h0060_0060);
            exts_wr(32'hE800_0118, 32'h0100_0100);
            exts_wr(32'hE800_0100, 32'h0000_0003);
            exts_wr(32'hE800_0090, 32'd1018);
            exts_wr(32'hE800_0094, 32'h0006_7140);
            exts_wr(32'hE800_0010, {16'h00F1, 6'd0, 2'd1, 8'd47});
            exts_wr(32'hE800_0014, 32'h0000_0021);
        end
    endtask

    // Watchdog
    initial begin
        #150_000_000;
        $display("TB_P10_RDC_RESET: FAIL WATCHDOG (t=%0t checks=%0d errors=%0d shell_run=%b)",
                 $time, checks, errors, dut.shell_run_q);
        $finish;
    end

    // Monitor consecutive low cycles of dp_rst_rep[7:0] directly in neural_clk domain
    reg        mon_dpr_arm = 1'b0;
    integer    mon_dpr_low = 0;
    integer    mon_dpr_max = 0;
    always @(posedge dut.neural_clk) begin
        if (mon_dpr_arm) begin
            if (dut.g_p10.u_isl.u_eng.dp_rst_rep !== 8'hFF) begin
                if (dut.g_p10.u_isl.u_eng.dp_rst_rep !== 8'h00) begin
                    errors = errors + 1;
                    $display("FAIL dprep_skew %b t=%0t", dut.g_p10.u_isl.u_eng.dp_rst_rep, $time);
                end
                mon_dpr_low <= mon_dpr_low + 1;
                if ((mon_dpr_low + 1) > mon_dpr_max) mon_dpr_max <= mon_dpr_low + 1;
            end else begin
                mon_dpr_low <= 0;
            end
        end else begin
            mon_dpr_low <= 0;
        end
    end

    integer i, poll, dpr_low_cnt;
    reg [31:0] v, commits;
    initial begin
        if (!$value$plusargs("HEXDIR=%s", hexdir)) begin
            $display("TB_P10_RDC_RESET: FAIL missing +HEXDIR");
            $fatal(1);
        end
        for (i = 0; i < 16384; i = i + 1) stage_mem[i]  = 256'd0;
        for (i = 0; i < 4096;  i = i + 1) bundle_mem[i] = 256'd0;
        $readmemh({hexdir, "/desc.hex"}, desc_mem);
        $readmemh({hexdir, "/param.hex"}, param_mem);
        $readmemh({hexdir, "/stage.hex256"}, stage_mem);
        $readmemh({hexdir, "/bundle.hex256"}, bundle_mem);

        rst_n = 1'b0;
        repeat (40) @(posedge clk);
        rst_n = 1'b1;
        wait_boot("boot", 1'b1);
        seed_ddr_and_load_host();

        // Check initial VID CLR split stats/win reset works cleanly in dma_clk
        exts_wr(32'hE803_0008, 32'h0000_0018); // MON_EN | CLR
        repeat (30) @(posedge dut.exts_hclk);
        exts_rd(32'hE803_0020, v);
        chk("vid_clr_split_ok", v !== 32'hxxxx_xxxx);

        // ============================================================
        // Scenario 1: Mid-flight CTRL.SOFT_RESET -> dp_rst_rep[7:0] stretch >= 8 -> fresh job PASS
        // ============================================================
        start_concurrent_activity();
        repeat (150) @(posedge dut.neural_clk); // ensure conv job is well into execution
        chk("s1_eng_busy_midflight", dut.g_p10.u_isl.u_eng.busy === 1'b1);
        mon_dpr_arm = 1'b1;
        exts_wr(32'hE800_0004, 32'h0000_0007); // CTRL.SOFT_RESET | ENABLE | IRQ_EN
        repeat (30) @(posedge dut.neural_clk);
        mon_dpr_arm = 1'b0;
        dpr_low_cnt = mon_dpr_max;
        chk("s1_dprep_stretch_ge8", dpr_low_cnt >= 8 && dut.g_p10.u_isl.u_eng.dp_rst_rep === 8'hFF);
        poll = 0;
        while (!dut.g_p10.u_isl.u_eng.quiescent && poll < 5000) begin
            @(posedge dut.neural_clk);
            poll = poll + 1;
        end
        if (dut.g_p10.u_isl.u_eng.quiescent !== 1'b1) begin
            $display("DBG s1_quiescent: nx_idle=%b dm_idle=%b sl_init=%b dp_rst_n=%b dp_busy=%b soft_rst=%b rd_out=%0d wr_out=%0d",
                     dut.g_p10.u_isl.u_eng.nx_idle, dut.g_p10.u_isl.u_eng.dm_idle,
                     dut.g_p10.u_isl.u_eng.sl_init_done, dut.g_p10.u_isl.u_eng.dp_rst_n,
                     dut.g_p10.u_isl.u_eng.dp_rst_busy, dut.g_p10.u_isl.u_eng.seq_soft_reset,
                     dut.g_p10.u_isl.u_eng.dm_rd_outstanding, dut.g_p10.u_isl.u_eng.dm_wr_outstanding);
        end
        chk("s1_eng_quiescent_after_soft_reset", dut.g_p10.u_isl.u_eng.quiescent === 1'b1);
        exts_wr(32'hE800_0264, 32'h0000_0000);
        exts_rd(32'hE800_029C, commits);
        run_helmet_and_verify("s1_rec", 16'h0101, commits);

        // ============================================================
        // Scenario 2: Mid-flight DDR3 shell reset (inj_calib_drop)
        // ============================================================
        start_concurrent_activity();
        repeat (120) @(posedge dut.dma_clk);
        dut.u_eits_ddr3_shell.u_ddr3_exact.inj_calib_drop = 1'b1;
        poll = 0;
        while (dut.dma_rst_n !== 1'b0 && poll < 2000) begin
            @(posedge dut.dma_clk);
            poll = poll + 1;
        end
        chk("s2_dma_rst_asserted", dut.dma_rst_n === 1'b0 &&
                                   dut.g_hub.dma_rst_rep === 6'd0 &&
                                   dut.g_hub.u_ddr_hub.hub_rst_cpu_q === 1'b0 &&
                                   dut.g_hub.u_ddr_hub.hub_rst_arb_q === 1'b0 &&
                                   dut.vfb_rst_n === 1'b0);
        repeat (20) @(posedge clk);
        dut.u_eits_ddr3_shell.u_ddr3_exact.inj_calib_drop = 1'b0;
        wait_boot("s2_rec", 1'b0);
        // Verify synchronous release invariant: vfb_rst_n & hub replicas release cleanly, CPU DDR_H works!
        dut.u_ae350.ddr_wr64(32'h0010_0080, 64'hDEED_C0DE_55AA_1234);
        dut.u_ae350.ddr_rd64(32'h0010_0080);
        chk("s2_ddrh_recovered", dut.u_ae350.ddr_err === 1'b0 && dut.u_ae350.ddr_q == 64'hDEED_C0DE_55AA_1234);
        exts_wr(32'hE800_0264, 32'h0000_0000);
        // After hub reset / mid-flight abort, soft-reset engine datapath cleanly & clear stickies
        exts_wr(32'hE800_0004, 32'h0000_0007);
        repeat (30) @(posedge dut.exts_hclk);
        exts_wr(32'hE800_0304, 32'h0000_01FF);
        exts_rd(32'hE800_029C, commits);
        run_helmet_and_verify("s2_rec", 16'h0102, commits);

        // ============================================================
        // Scenario 3: Mid-flight Neural PLL lock_kill -> neu_rst_eng_n / neu_rst_per_n / xing.nrst_n
        // ============================================================
        start_concurrent_activity();
        repeat (120) @(posedge dut.neural_clk);
        dut.u_clk_rst.u_pll_neural.lock_kill = 1'b1;
        poll = 0;
        while (dut.neural_rst_n !== 1'b0 && poll < 2000) begin
            @(posedge clk);
            poll = poll + 1;
        end
        chk("s3_neu_rst_asserted", dut.neural_rst_n === 1'b0 &&
                                   dut.g_p10.u_isl.neu_rst_eng_n === 1'b0 &&
                                   dut.g_p10.u_isl.neu_rst_per_n === 1'b0);
        // Probe EXTS while neural domain is held in reset: must NOT hang AHB!
        exts_rd(32'hE801_0000, v);
        chk("s3_exts_alive_during_neu_rst", v == 32'h5359_5331);
        repeat (20) @(posedge clk);
        dut.u_clk_rst.u_pll_neural.lock_kill = 1'b0;
        wait_boot("s3_rec", 1'b1);
        seed_ddr_and_load_host();
        exts_wr(32'hE800_0264, 32'h0000_0000);
        exts_rd(32'hE800_029C, commits);
        run_helmet_and_verify("s3_rec", 16'h0103, commits);

        // ============================================================
        // Scenario 4: Mid-flight top-level EXT rst_n = 0 -> full cold reboot & clean rerun
        // ============================================================
        start_concurrent_activity();
        repeat (100) @(posedge clk);
        rst_n = 1'b0;
        repeat (40) @(posedge clk);
        chk("s4_top_rst_clears_all", dut.por_ok === 1'b0 &&
                                     dut.shell_run_q === 1'b0 &&
                                     dut.neural_rst_n === 1'b0 &&
                                     dut.dma_rst_n === 1'b0);
        rst_n = 1'b1;
        wait_boot("s4_rec", 1'b1);
        seed_ddr_and_load_host();
        exts_rd(32'hE800_029C, commits);
        run_helmet_and_verify("s4_rec", 16'h0104, commits);

        $display("INFO rdc_reset_scenarios=4/4 dp_stretch=%0d checks=%0d errors=%0d",
                 dpr_low_cnt, checks, errors);
        if (errors == 0)
            $display("TB_P10_RDC_RESET: PASS checks=%0d errors=0 scenarios=4/4", checks);
        else
            $display("TB_P10_RDC_RESET: FAIL checks=%0d errors=%0d scenarios=4/4", checks, errors);
        $finish;
    end
endmodule
