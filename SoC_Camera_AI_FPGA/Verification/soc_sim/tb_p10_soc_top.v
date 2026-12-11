`timescale 1ns/1ps
// VI-11 + VM-07b: Top-level SoC P10 integration & 8-IRQ verification on eits_soc_top_p10 (p10c).
// Covers:
//   - VI-11: Power-on boot -> PLL locks -> DDR3 calib -> shell RUN -> SYS/VID/ENGINE/PRE/CAMR/OUTR/TRAF/DDRX/IRQX
//            APB/AHB R/W via AE350 EXTS; AE350 CPU 64/32-bit DDR R/W via ddr_h_guard + ddr_hub; OOB AHB ERROR guard.
//   - VM-07b: All 8 interrupt sources (PLIC IDs 4..11 <-> EXT_INT[7:0]):
//            Real hardware sources (JOB_DONE, JOB_FAULT, DMA_DONE, DMA_ERROR, CAM_FRAME, VID_SHELL, WATCHDOG, SPOOL/HEAD_COMMIT)
//            AND IRQX_FORCE one-hot walk + combined multi-bit mask check across neural_clk -> exts_hclk synchronisers.
module tb_p10_soc_top;
    localparam [31:0] RING_BASE   = 32'h0010_0000;
    localparam [31:0] PRE_SRC     = 32'h0020_0000;
    localparam [31:0] PRE_DST     = 32'h1000_0000;
    localparam [31:0] WSTAGE_BASE = 32'h1020_0000;
    localparam [31:0] RECORD_BASE = 32'h1028_0000;
    localparam [31:0] HEAP_BASE   = 32'h1000_0000;
    localparam [31:0] OUT_RING    = 32'h1030_0000;

    reg clk = 1'b0;
    always #10 clk = ~clk; // 50 MHz system clock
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

    // Simulation-only IP lock/calib/VFB slot speedups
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
    task automatic chk(input [8*56-1:0] name, input ok);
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

    // Watchdog (simulation time)
    initial begin
        #60_000_000;
        $display("TB_P10_SOC_TOP: FAIL WATCHDOG (t=%0t checks=%0d errors=%0d shell_run=%b irq_ext=%h)",
                 $time, checks, errors, dut.shell_run_q, dut.u_ae350.EXT_INT);
        $finish;
    end

    reg [127:0] desc_mem   [0:83];
    reg [127:0] param_mem  [0:83];
    reg [255:0] stage_mem  [0:16383];
    reg [255:0] bundle_mem [0:4095];
    reg [8*512-1:0] hexdir;

    reg [31:0] v, v2, wr_ptr, rd_ptr, commits, fi;
    reg [63:0] d64;
    integer i, poll, bit_i;
    integer hw_irq_ok;

    initial begin
        if (!$value$plusargs("HEXDIR=%s", hexdir)) begin
            $display("TB_P10_SOC_TOP: FAIL missing +HEXDIR");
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

        // ------------------------------------------------------------
        // 1. VI-11: Boot, PLL lock, DDR3 calib, shell RUN
        // ------------------------------------------------------------
        poll = 0;
        while ((!dut.shell_run_q || !dut.u_ae350.EXTS_HRSTN || !dut.u_ae350.DDR_HRSTN) && poll < 250000) begin
            @(posedge clk);
            poll = poll + 1;
        end
        chk("boot_shell_run", dut.shell_run_q === 1'b1 && dut.u_ae350.EXTS_HRSTN === 1'b1);
        repeat (40) @(posedge dut.exts_hclk);

        exts_rd(32'hE801_0000, v); chk("sys_id", v == 32'h5359_5331);
        exts_rd(32'hE801_000C, v); chk("sys_status_pll_cal", (v & 32'h7) == 32'h7);
        exts_rd(32'hE801_0020, v); chk("sys_features_engine", v[0] === 1'b1);
        exts_wr(32'hE801_0010, 32'hA55A_1234);
        exts_rd(32'hE801_0010, v); chk("sys_scratch0_rw", v == 32'hA55A_1234);

        // ------------------------------------------------------------
        // 2. VI-11: ENGINE CSR + PRE_* + CAMR + OUTR + TRAF + DDRX + IRQX + VID via EXTS
        // ------------------------------------------------------------
        exts_rd(32'hE800_0000, v); chk("eng_id",      v == 32'h4549_5453);
        exts_rd(32'hE800_0024, v); chk("eng_version", v == 32'h0001_1000);
        exts_rd(32'hE800_0028, v); chk("eng_caps",    v == 32'h080F_0C06);
        exts_rd(32'hE800_0280, v); chk("outr_base",   v == OUT_RING);
        exts_rd(32'hE800_0284, v); chk("outr_size",   v == 32'h0010_0000);
        exts_rd(32'hE800_0300, v); chk("ddrx_link_cal_ok", v[0] === 1'b1 && v[5] === 1'b1);
        exts_wr(32'hE800_02C8, 32'd15000);
        exts_rd(32'hE800_02C8, v); chk("traf_green_ms_rw", v == 32'd15000);
        exts_wr(32'hE800_0240, RING_BASE);
        exts_rd(32'hE800_0240, v); chk("camr_ring_base_rw", v == RING_BASE);
        exts_rd(32'hE803_0000, v); chk("vid_id_readable", v != 32'd0);

        // Seed WSTAGE and RECORD bundles in DDR P10 region
        for (i = 0; i < 16384; i = i + 1)
            dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.p10_mem[((WSTAGE_BASE - HEAP_BASE) >> 5) + i] = stage_mem[i];
        for (i = 0; i < 4096; i = i + 1)
            dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.p10_mem[((RECORD_BASE - HEAP_BASE) >> 5) + i] = bundle_mem[i];

        // ------------------------------------------------------------
        // 3. VI-11: AE350 CPU DDR_H 64-bit & 32-bit R/W + Window Guard OOB ERROR
        // ------------------------------------------------------------
        dut.u_ae350.ddr_wr64(32'h0010_0000, 64'hCAFE_BABE_1234_5678);
        chk("ddr_h_wr64_low_noerr", dut.u_ae350.ddr_err === 1'b0);
        dut.u_ae350.ddr_rd64(32'h0010_0000);
        chk("ddr_h_rd64_low_match", dut.u_ae350.ddr_err === 1'b0 && dut.u_ae350.ddr_q == 64'hCAFE_BABE_1234_5678);

        dut.u_ae350.ddr_wr64(32'h1000_0000, 64'h1122_3344_5566_7788);
        chk("ddr_h_wr64_p10_noerr", dut.u_ae350.ddr_err === 1'b0);
        dut.u_ae350.ddr_rd64(32'h1000_0000);
        chk("ddr_h_rd64_p10_match", dut.u_ae350.ddr_err === 1'b0 && dut.u_ae350.ddr_q == 64'h1122_3344_5566_7788);

        dut.u_ae350.ddr_wr32(32'h0010_0040, 32'hDEAD_BEEF);
        dut.u_ae350.ddr_wr32(32'h0010_0044, 32'hA5A5_5A5A);
        dut.u_ae350.ddr_rd32(32'h0010_0040);
        v = dut.u_ae350.ddr_q32;
        dut.u_ae350.ddr_rd32(32'h0010_0044);
        v2 = dut.u_ae350.ddr_q32;
        dut.u_ae350.ddr_rd64(32'h0010_0040);
        chk("ddr_h_wr32_rd32_lanes", dut.u_ae350.ddr_err === 1'b0 && v == 32'hDEAD_BEEF &&
            v2 == 32'hA5A5_5A5A && dut.u_ae350.ddr_q == 64'hA5A5_5A5A_DEAD_BEEF);

        // Populate a non-zero test frame in PRE_SRC (64x32 RGB565 in low DDR) for PRE_* test
        for (i = 0; i < 256; i = i + 1)
            dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.mem[(PRE_SRC >> 5) + i] = {8{32'h7BEF_39E7}};

        // Negative guard check: haddr[31:30] != 0 must fail AHB ERROR and set DDRX.STICKY[6] (WINDOW_ERR)
        exts_wr(32'hE800_0304, 32'h0000_01FF); // clear DDRX sticky first
        dut.u_ae350.ddr_probe(32'h4000_0000);
        repeat (10) @(posedge dut.exts_hclk);
        exts_rd(32'hE800_0304, v);
        chk("ddr_h_guard_oob_err", dut.u_ae350.ddr_err === 1'b1 && v[6] === 1'b1);
        exts_wr(32'hE800_0304, 32'h0000_01FF); // clear

        // ------------------------------------------------------------
        // 4. VI-11 Host-Load Window (CR-P0-01): load 84 descriptors + 84 params via APB
        // ------------------------------------------------------------
        exts_wr(32'hE800_0080, 32'h0000_0100); // HOST_IDX: is_param=0, auto_inc=1, idx=0
        for (i = 0; i < 84; i = i + 1) begin
            exts_wr(32'hE800_0084, desc_mem[i][31:0]);
            exts_wr(32'hE800_0084, desc_mem[i][63:32]);
            exts_wr(32'hE800_0084, desc_mem[i][95:64]);
            exts_wr(32'hE800_0084, desc_mem[i][127:96]);
        end
        exts_wr(32'hE800_0080, 32'h0000_0180); // HOST_IDX: is_param=1, auto_inc=1, idx=0
        for (i = 0; i < 84; i = i + 1) begin
            exts_wr(32'hE800_0084, param_mem[i][31:0]);
            exts_wr(32'hE800_0084, param_mem[i][63:32]);
            exts_wr(32'hE800_0084, param_mem[i][95:64]);
            exts_wr(32'hE800_0084, param_mem[i][127:96]);
        end
        exts_rd(32'hE800_0088, v);
        chk("hostload_168_entries", ((v >> 10) & 8'hFF) == 8'd168 && v[9] === 1'b0);
        exts_rd(32'hE800_0068, v);
        chk("owner_param_valid", v[4] === 1'b1);

        // Configure ENGINE basics + enable
        exts_wr(32'hE800_0050, RECORD_BASE);
        exts_wr(32'hE800_0078, WSTAGE_BASE + 32'h0005_FA00);
        exts_wr(32'hE800_0054, 32'd84);
        exts_wr(32'hE800_007C, 32'd84);
        exts_wr(32'hE800_006C, 32'd1048576); // generous WATCHDOG
        exts_wr(32'hE800_0074, 32'h0000_00FF); // IRQ_MASK all 8 enabled
        exts_wr(32'hE800_000C, 32'h0000_00FF); // clear IRQ_STATUS
        exts_wr(32'hE800_0004, 32'h0000_0005); // ENABLE | IRQ_EN

        // ------------------------------------------------------------
        // 5. VM-07b Part A: Real hardware triggers for ALL 8 IRQ sources (EXT_INT[7:0] / PLIC 4..11)
        // ------------------------------------------------------------
        hw_irq_ok = 0;

        // Clear any pending VID/CAM/DDRX sticky first
        exts_wr(32'hE800_0304, 32'h0000_01FF);
        exts_wr(32'hE800_000C, 32'h0000_00FF);

        // IRQ[2] = DMA_DONE (PLIC 6): run valid PRE job (MODEL=1 Helmet 96x96) -> pre_done_pulse
        exts_wr(32'hE800_0074, 32'h0000_0004);
        exts_wr(32'hE800_0144, 32'h0000_0001);
        exts_wr(32'hE800_0104, PRE_SRC);
        exts_wr(32'hE800_0108, PRE_DST);
        exts_wr(32'hE800_010C, 32'h0060_0060); // 96x96 Helmet frozen shape
        exts_wr(32'hE800_0110, 32'h0000_0000);
        exts_wr(32'hE800_0114, 32'h0060_0060); // 96x96 crop
        exts_wr(32'hE800_0118, 32'h0100_0100); // 1.0x scale
        exts_wr(32'hE800_0100, 32'h0000_0003); // MODEL=1 (Helmet), START=1
        poll = 0;
        while (dut.u_ae350.EXT_INT[7:0] !== 8'h04 && poll < 300000) begin @(posedge dut.exts_hclk); poll = poll + 1; end
        if (dut.u_ae350.EXT_INT[7:0] !== 8'h04) begin
            exts_rd(32'hE800_0140, v);
            exts_rd(32'hE800_000C, v2);
            $display("DBG irq2 timeout PRE_STATUS=%h IRQ_STATUS=%h EXT_INT=%h", v, v2, dut.u_ae350.EXT_INT);
        end
        chk("vm07b_hw_irq2_dma_done", dut.u_ae350.EXT_INT[7:0] === 8'h04);
        if (dut.u_ae350.EXT_INT[7:0] === 8'h04) hw_irq_ok = hw_irq_ok + 1;
        // Clear PRE_DONE + verify PRE output readable by CPU via DDR_H!
        exts_wr(32'hE800_0144, 32'h0000_0001);
        dut.u_ae350.ddr_rd64(PRE_DST);
        chk("pre_dst_readable_via_ddr_h", dut.u_ae350.ddr_err === 1'b0 && dut.u_ae350.ddr_q !== 64'd0);
        exts_wr(32'hE800_000C, 32'h0000_00FF);

        // IRQ[3] = DMA_ERROR (PLIC 7): trigger invalid PRE CFG_ERROR -> pre_error_pulse
        exts_wr(32'hE800_0074, 32'h0000_0008);
        exts_wr(32'hE800_0144, 32'h0000_0001);
        exts_wr(32'hE800_0114, 32'h0000_0000); // zero crop_w -> CFG_ERROR
        exts_wr(32'hE800_0100, 32'h0000_0001); // START=1
        poll = 0;
        while (dut.u_ae350.EXT_INT[7:0] !== 8'h08 && poll < 20000) begin @(posedge dut.exts_hclk); poll = poll + 1; end
        chk("vm07b_hw_irq3_dma_err", dut.u_ae350.EXT_INT[7:0] === 8'h08);
        if (dut.u_ae350.EXT_INT[7:0] === 8'h08) hw_irq_ok = hw_irq_ok + 1;
        exts_wr(32'hE800_0144, 32'h0000_0001);
        exts_wr(32'hE800_000C, 32'h0000_00FF);

        // IRQ[0] = JOB_DONE (PLIC 4) + IRQ[7] = SPOOL_EVENT (PLIC 11, via IRQX HEAD_COMMIT)
        // Run real Helmet 13-node job (START_NODE=47, MODEL=1, WROW=1018, WPARAM=0x67140)
        exts_wr(32'hE800_034C, 32'h0000_0001); // IRQX_EN: HEAD_COMMIT
        exts_wr(32'hE800_0348, 32'h0000_0003); // clear IRQX_CAUSE
        exts_wr(32'hE800_0074, 32'h0000_0001); // unmask bit 0 first
        exts_wr(32'hE800_0090, 32'd1018);
        exts_wr(32'hE800_0094, 32'h0006_7140);
        exts_wr(32'hE800_0010, {16'h00A1, 6'd0, 2'd1, 8'd47});
        exts_wr(32'hE800_0014, 32'h0000_0021); // JOB_SUBMIT
        poll = 0;
        while (dut.u_ae350.EXT_INT[7:0] !== 8'h01 && poll < 500000) begin @(posedge dut.exts_hclk); poll = poll + 1; end
        exts_rd(32'hE800_001C, fi);
        chk("vm07b_hw_irq0_job_done", dut.u_ae350.EXT_INT[7:0] === 8'h01 && fi == 32'd0);
        if (dut.u_ae350.EXT_INT[7:0] === 8'h01 && fi == 32'd0) hw_irq_ok = hw_irq_ok + 1;

        // Verify Helmet committed head record via OUTR CSR & CPU DDR_H read!
        exts_rd(32'hE800_029C, commits);
        exts_rd(32'hE800_028C, wr_ptr);
        exts_rd(32'hE800_0290, rd_ptr);
        dut.u_ae350.ddr_rd64(OUT_RING);
        d64 = dut.u_ae350.ddr_q;
        chk("real_helmet_head_committed", commits >= 32'd1 && wr_ptr > rd_ptr && d64[31:0] == 32'h4548_4452); // EITS_HEAD_MAGIC 'EHDR'

        // Now isolate bit 7 (SPOOL_EVENT from IRQX HEAD_COMMIT)
        exts_wr(32'hE800_0074, 32'h0000_0080);
        repeat (10) @(posedge dut.exts_hclk);
        chk("vm07b_hw_irq7_spool_head", dut.u_ae350.EXT_INT[7:0] === 8'h80);
        if (dut.u_ae350.EXT_INT[7:0] === 8'h80) hw_irq_ok = hw_irq_ok + 1;
        exts_wr(32'hE800_0348, 32'h0000_0003); // clear IRQX_CAUSE
        exts_wr(32'hE800_034C, 32'h0000_0000);
        exts_wr(32'hE800_000C, 32'h0000_00FF);

        // IRQ[1] = JOB_FAULT (PLIC 5): submit START_NODE = 84 >= PROG_COUNT -> FAULT 0x01
        exts_wr(32'hE800_0074, 32'h0000_0002);
        exts_wr(32'hE800_0010, {16'h00A2, 6'd0, 2'd0, 8'd84});
        exts_wr(32'hE800_0014, 32'h0000_0022);
        poll = 0;
        while (dut.u_ae350.EXT_INT[7:0] !== 8'h02 && poll < 10000) begin @(posedge dut.exts_hclk); poll = poll + 1; end
        exts_rd(32'hE800_001C, fi);
        chk("vm07b_hw_irq1_job_fault", dut.u_ae350.EXT_INT[7:0] === 8'h02 && fi[7:0] == 8'h01);
        if (dut.u_ae350.EXT_INT[7:0] === 8'h02 && fi[7:0] == 8'h01) hw_irq_ok = hw_irq_ok + 1;
        exts_wr(32'hE800_0004, 32'h0000_0007); // SOFT_RESET | ENABLE | IRQ_EN
        repeat (30) @(posedge dut.exts_hclk);
        exts_wr(32'hE800_000C, 32'h0000_00FF);

        // IRQ[6] = WATCHDOG (PLIC 10): WATCHDOG=8 + stall DDR reads during job
        exts_wr(32'hE800_0074, 32'h0000_0040); // mask to bit 6 (WATCHDOG sets bit 6 & bit 1)
        exts_wr(32'hE800_006C, 32'd8);
        dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.stall_all = 1'b1;
        exts_wr(32'hE800_0010, {16'h00A3, 6'd0, 2'd1, 8'd47});
        exts_wr(32'hE800_0014, 32'h0000_0023);
        poll = 0;
        while (dut.u_ae350.EXT_INT[7:0] !== 8'h40 && poll < 50000) begin @(posedge dut.exts_hclk); poll = poll + 1; end
        dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.stall_all = 1'b0;
        exts_rd(32'hE800_001C, fi);
        chk("vm07b_hw_irq6_watchdog", dut.u_ae350.EXT_INT[7:0] === 8'h40 && fi[7:0] == 8'h04);
        if (dut.u_ae350.EXT_INT[7:0] === 8'h40 && fi[7:0] == 8'h04) hw_irq_ok = hw_irq_ok + 1;
        exts_wr(32'hE800_0004, 32'h0000_0007); // SOFT_RESET
        repeat (30) @(posedge dut.exts_hclk);
        exts_wr(32'hE800_006C, 32'd1048576);
        exts_wr(32'hE800_000C, 32'h0000_00FF);

        // IRQ[4] = CAM_FRAME (PLIC 8): wait cam_cfg_done -> enable CAMR -> 1 frame captured
        poll = 0;
        exts_rd(32'hE802_0008, v);
        while (!v[0] && poll < 50000) begin repeat (20) @(posedge dut.exts_hclk); exts_rd(32'hE802_0008, v); poll = poll + 1; end
        chk("cam_cfg_done_vi11", v[0] === 1'b1 && v[1] === 1'b0);
        exts_wr(32'hE800_0074, 32'h0000_0010);
        exts_wr(32'hE800_000C, 32'h0000_00FF);
        wait (dut.bridge_arst_n === 1'b1 && dut.cmos_vsync === 1'b0);
        exts_wr(32'hE800_0264, 32'h0000_0001); // CAMR ENABLE=1
        poll = 0;
        while (dut.u_ae350.EXT_INT[7:0] !== 8'h10 && poll < 200000) begin @(posedge dut.exts_hclk); poll = poll + 1; end
        chk("vm07b_hw_irq4_cam_frame", dut.u_ae350.EXT_INT[7:0] === 8'h10);
        if (dut.u_ae350.EXT_INT[7:0] === 8'h10) hw_irq_ok = hw_irq_ok + 1;
        exts_wr(32'hE800_0264, 32'h0000_0000);
        exts_wr(32'hE800_000C, 32'h0000_00FF);

        // IRQ[5] = VID_SHELL (PLIC 9): clear any startup VID STICKY first (so err_any_h is 0), then inject VFB FIFO full -> 0->1 edge
        exts_wr(32'hE803_0008, 32'h0000_0018); // VID CTRL: MON_EN | CLR pulse
        repeat (30) @(posedge dut.exts_hclk);
        exts_wr(32'hE800_0074, 32'h0000_0020);
        exts_wr(32'hE800_000C, 32'h0000_00FF);
        dut.u_vfb_rgb565.u_exact_vfb.inj_full = 1'b1;
        poll = 0;
        while (dut.u_ae350.EXT_INT[7:0] !== 8'h20 && poll < 50000) begin @(posedge dut.exts_hclk); poll = poll + 1; end
        dut.u_vfb_rgb565.u_exact_vfb.inj_full = 1'b0;
        chk("vm07b_hw_irq5_vid_shell", dut.u_ae350.EXT_INT[7:0] === 8'h20);
        if (dut.u_ae350.EXT_INT[7:0] === 8'h20) hw_irq_ok = hw_irq_ok + 1;
        exts_wr(32'hE803_0008, 32'h0000_0018); // VID CTRL: CLR sticky
        exts_wr(32'hE800_0074, 32'h0000_0000);
        exts_wr(32'hE800_000C, 32'h0000_00FF);

        // ------------------------------------------------------------
        // 6. VM-07b Part B: IRQX_FORCE walking-1 & 0xFF across all 8 lines
        // ------------------------------------------------------------
        for (bit_i = 0; bit_i < 8; bit_i = bit_i + 1) begin
            exts_wr(32'hE800_0344, (32'd1 << bit_i));
            repeat (12) @(posedge dut.exts_hclk);
            chk("vm07b_irqx_force_onehot", dut.u_ae350.EXT_INT === {8'd0, (8'd1 << bit_i)});
        end
        exts_wr(32'hE800_0344, 32'h0000_00FF);
        repeat (12) @(posedge dut.exts_hclk);
        chk("vm07b_irqx_force_all8", dut.u_ae350.EXT_INT === 16'h00FF);
        exts_wr(32'hE800_0344, 32'h0000_0000);
        repeat (12) @(posedge dut.exts_hclk);
        chk("vm07b_irqx_force_clear", dut.u_ae350.EXT_INT === 16'h0000);

        // SYS_CSR positive & negative coverage (0xE801_0000..0020)
        exts_rd(32'hE801_0000, v); chk("sys_id", v === 32'h5359_5331);
        exts_rd(32'hE801_0004, v); exts_rd(32'hE801_0008, v);
        exts_rd(32'hE801_000C, v); exts_rd(32'hE801_001C, v); exts_rd(32'hE801_0020, v);
        exts_wr(32'hE801_0010, 32'hCAFE_BABE); exts_rd(32'hE801_0010, v); chk("sys_s0_rw", v === 32'hCAFE_BABE);
        exts_wr(32'hE801_0014, 32'h1234_5678); exts_rd(32'hE801_0014, v); chk("sys_s1_rw", v === 32'h1234_5678);
        exts_wr(32'hE801_0018, 32'h0000_011F); exts_rd(32'hE801_0018, v); chk("sys_led_rw", (v & 32'h11F) === 32'h11F);
        exts_wr(32'hE801_0018, 32'h0000_0000);
        dut.u_ae350.exts_rd32(32'hE801_00FC); chk("neg_sys_unmapped", dut.u_ae350.qerr === 1'b1);
        dut.u_ae350.exts_wr32(32'hE801_0000, 32'd0); chk("neg_sys_ro_wr", dut.u_ae350.qerr === 1'b1);

        // Negative checks (VW-01 / VW-04): unmapped APB slot (RAZ/OKAY), unmapped EXTS slot (HRESP), + OOB DDR_H > 1 GiB
        exts_rd(32'hE800_0F00, v);
        chk("neg_apb_unmapped_raz", v === 32'd0);
        dut.u_ae350.exts_rd32(32'hE804_0000);
        chk("neg_exts_unmapped_hresp", dut.u_ae350.qerr === 1'b1);
        dut.u_ae350.ddr_xfer(1'b0, 32'h4000_0000, 64'd0, 3'b011);
        chk("neg_ddr_h_oob_guard_err", dut.u_ae350.ddr_err === 1'b1);

        $display("INFO hw_irq_sources=%0d/8 helmet_out_wr=%0d commits=%0d head_magic=%08x",
                 hw_irq_ok, wr_ptr, commits, d64[31:0]);
        chk("vm07b_all8_hw_irq", hw_irq_ok == 8);

        if (errors == 0)
            $display("TB_P10_SOC_TOP: PASS checks=%0d errors=0 hw_irqs=%0d", checks, hw_irq_ok);
        else
            $display("TB_P10_SOC_TOP: FAIL checks=%0d errors=%0d hw_irqs=%0d", checks, errors, hw_irq_ok);
        $finish;
    end
endmodule
