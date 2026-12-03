`timescale 1ns/1ps
// P13-07 (T-08 / VI-12): Full 1280x720 top-level camera-path verification on eits_soc_top_p10:
//   eits_cam_dvp_model (1280x720) -> eits_p10_cam_sub -> eits_vid_cam_tap ->
//   eits_p10_camring (CDC FIFO + ring DMA) -> eits_p10_ddr_hub -> ddr3_native_model ->
//   eits_p10_preprocess (PRE_* via AE350 EXTS AHB).
module tb_p10_cam720p_top;
    localparam [31:0] RING_BASE = 32'h0010_0000;
    localparam [31:0] PRE_DST   = 32'h0030_0000;
    localparam integer FRAME_BEATS = (1280 * 720 * 2) / 32; // 57,600 beats = 1,843,200 bytes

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

    // Simulation-only IP lock/calib speedups; camera geometry remains full 1280x720 (CAM_W=1280, CAM_H=720).
    // Shrink VFB slots to 8192 DQ words (256 KiB each, low 768 KiB) so 0x0010_0000..0x005F_FFFF is dedicated
    // to the 1280x720 camera ring (1.84 MiB) + preprocess output inside the 6 MiB ddr3_native_model.
    defparam dut.u_tmds_pll.LOCK_CYC                         = 200;
    defparam dut.u_eits_ddr3_shell.u_main_pll.LOCK_CYC      = 100;
    defparam dut.u_eits_ddr3_shell.u_ddr3_exact.CALIB_CYCLES = 200;
    defparam dut.u_tmds_lockq.LIMIT                         = 500;
    defparam dut.u_vfb_rgb565.u_exact_vfb.SLOT_STRIDE       = 8192;
    defparam dut.u_vfb_rgb565.u_exact_vfb.IMG_BEATS         = 256;

    wire stream_on = !cmos_pwdn && cmos_rst_n;
    wire [31:0] vs_count, fpos;
    eits_cam_dvp_model u_dvp (
        .en(stream_on), .hact(16'd1280), .vact(16'd720), .hblank(16'd40), .vs_cycles(32'd20),
        .vbp(16'd4), .vfp(16'd4), .half_ps(32'd5000), .start_delay(32'd40),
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
    task automatic chk(input [8*48-1:0] name, input ok);
        begin
            checks = checks + 1;
            if (!ok) begin
                errors = errors + 1;
                $display("FAIL %0s (t=%0t)", name, $time);
            end
        end
    endtask

    // Watchdog (simulation time)
    initial begin
        #150_000_000;
        $display("TB_P10_CAM720P_TOP: FAIL WATCHDOG (t=%0t vs_cnt=%0d done_seq=%0d)",
                 $time, vs_count, dut.cr_done_seq);
        $finish;
    end

    reg [31:0] rval, frame_base, wr_ptr, done_seq, frame_seq, camr_st, ovf_cnt, bad_seq, pre_st;
    integer poll;
    integer nz_cam, nz_pre, b_i;
    reg [255:0] beat;

    initial begin
        #100 dut.u_clk_rst.rst_ok = 1'b0;
        #2000 rst_n = 1'b1;

        // Wait for DDR3 shell RUN + CAM configuration done
        wait (dut.shell_run_q === 1'b1);
        repeat (50) @(posedge dut.exts_hclk);

        // Configure CAMR (0xE800_0240..): pause enable, set RING_BASE = 0x0010_0000, clear status
        dut.u_ae350.exts_wr32(32'hE800_0264, 32'h0000_0000); // CAMR_CTRL enable=0
        dut.u_ae350.exts_wr32(32'hE800_0240, RING_BASE);     // CAMR_RING_BASE
        dut.u_ae350.exts_wr32(32'hE800_0248, 32'hFFFF_FFFF); // CAMR_STATUS W1C clear
        dut.u_ae350.exts_wr32(32'hE800_0264, 32'h0000_0004); // CAMR_CTRL CLR pulse

        // Wait for SCCB camera configuration done (CAM STATUS at +0x08, bit[0]=cfg_done, bit[1]=cfg_error)
        poll = 0;
        dut.u_ae350.exts_rd32(32'hE802_0008); // CAM STATUS
        while (!dut.u_ae350.q[0] && poll < 50000) begin
            repeat (20) @(posedge dut.exts_hclk);
            dut.u_ae350.exts_rd32(32'hE802_0008);
            poll = poll + 1;
        end
        chk("cam_cfg_done", dut.u_ae350.q[0] === 1'b1 && dut.u_ae350.q[1] === 1'b0);
        $display("INFO cam_cfg_done at t=%0t sc_bytes=%0d", $time, sc_bytes);

        // Wait until bridge_arst_n is released cleanly between lines, then enable CAMR
        wait (dut.bridge_arst_n === 1'b1 && dut.cmos_vsync === 1'b0);
        dut.u_ae350.exts_wr32(32'hE800_0264, 32'h0000_0001); // CAMR_CTRL.ENABLE = 1

        // Wait for at least 1 complete 1280x720 frame written into DDR3 (CAMR_DONE_SEQ >= 1)
        poll = 0;
        dut.u_ae350.exts_rd32(32'hE800_0260);
        done_seq = dut.u_ae350.q;
        while (done_seq < 32'd1 && poll < 200000) begin
            repeat (100) @(posedge dut.exts_hclk);
            dut.u_ae350.exts_rd32(32'hE800_0260);
            done_seq = dut.u_ae350.q;
            poll = poll + 1;
        end
        // Stop further capture while reading out & preprocessing the first 720p frame
        dut.u_ae350.exts_wr32(32'hE800_0264, 32'h0000_0000);
        repeat (50) @(posedge dut.exts_hclk);

        dut.u_ae350.exts_rd32(32'hE800_024C); frame_base = dut.u_ae350.q;
        dut.u_ae350.exts_rd32(32'hE800_0250); frame_seq  = dut.u_ae350.q;
        dut.u_ae350.exts_rd32(32'hE800_0254); wr_ptr     = dut.u_ae350.q;
        dut.u_ae350.exts_rd32(32'hE800_0260); done_seq   = dut.u_ae350.q;
        dut.u_ae350.exts_rd32(32'hE800_0248); camr_st    = dut.u_ae350.q;
        dut.u_ae350.exts_rd32(32'hE800_0268); ovf_cnt    = dut.u_ae350.q;
        dut.u_ae350.exts_rd32(32'hE800_026C); bad_seq    = dut.u_ae350.q;

        $display("INFO CAMR done_seq=%0d frame_seq=%0d base=%h wr_ptr=%0d status=%h ovf=%0d bad=%0d",
                 done_seq, frame_seq, frame_base, wr_ptr, camr_st, ovf_cnt, bad_seq);

        chk("camr_done_seq_ge_1", done_seq >= 32'd1);
        chk("camr_frame_base_ok", frame_base == RING_BASE);
        chk("camr_wr_ptr_ge_1frame", wr_ptr >= (32'd1843200 * done_seq));
        chk("camr_no_overflow",   camr_st[2] === 1'b0 && ovf_cnt == 32'd0);
        chk("camr_no_short",      camr_st[6] === 1'b0);
        chk("camr_no_pixloss",    camr_st[7] === 1'b0);
        chk("camr_no_rdma_err",   camr_st[11] === 1'b0);
        chk("camr_no_bad_seq",    bad_seq == 32'd0);
        chk("tap_no_vfb_ovf",     dut.br_overflow === 1'b0);

        // Verify non-zero 1280x720 beats actually landed in DDR3 across start, mid, end of frame 0
        nz_cam = 0;
        for (b_i = 0; b_i < FRAME_BEATS; b_i = b_i + 128) begin
            beat = dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.mem[(RING_BASE >> 5) + b_i];
            if (|beat) nz_cam = nz_cam + 1;
        end
        chk("ddr_cam720p_nonzero", nz_cam > 0);
        $display("INFO ddr_cam720p sampled non-zero beats=%0d / %0d", nz_cam, FRAME_BEATS / 128);

        // Now run eits_p10_preprocess on the captured 1280x720 frame via PRE_* APB (0xE800_0100..0x147)
        // Profile: OCR (model=3) 160x32 grayscale from crop (50,60, 320x64) -> PRE_DST
        dut.u_ae350.exts_wr32(32'hE800_0144, 32'h0000_0001); // PRE_DONE clear
        dut.u_ae350.exts_wr32(32'hE800_0104, frame_base);    // PRE_SRC = captured 720p frame
        dut.u_ae350.exts_wr32(32'hE800_0108, PRE_DST);       // PRE_DST
        dut.u_ae350.exts_wr32(32'hE800_010C, 32'h0020_00A0); // PRE_SHAPE: 32 x 160
        dut.u_ae350.exts_wr32(32'hE800_0110, 32'h003C_0032); // PRE_CROP0: y0=60, x0=50
        dut.u_ae350.exts_wr32(32'hE800_0114, 32'h0040_0140); // PRE_CROP1: ch=64, cw=320
        dut.u_ae350.exts_wr32(32'hE800_0118, 32'h0200_0200); // PRE_SCALE: sx=2.0, sy=2.0
        dut.u_ae350.exts_wr32(32'hE800_0100, 32'h0000_0007); // PRE_CTRL: MODEL=3 (OCR), START=1

        poll = 0;
        dut.u_ae350.exts_rd32(32'hE800_0140);
        pre_st = dut.u_ae350.q;
        while ((pre_st[1] === 1'b0) && (pre_st[2] === 1'b0) && poll < 200000) begin
            repeat (50) @(posedge dut.exts_hclk);
            dut.u_ae350.exts_rd32(32'hE800_0140);
            pre_st = dut.u_ae350.q;
            poll = poll + 1;
        end
        $display("INFO PRE_STATUS=%h polls=%0d t=%0t", pre_st, poll, $time);
        chk("pre_done_1",      pre_st[1] === 1'b1);
        chk("pre_error_0",     pre_st[5:2] === 4'd0 && pre_st[0] === 1'b0);

        // Verify preprocessed OCR beats (160*32 = 5,120 B = 160 beats) landed in DDR3
        nz_pre = 0;
        for (b_i = 0; b_i < 160; b_i = b_i + 1) begin
            beat = dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.mem[(PRE_DST >> 5) + b_i];
            if (|beat) nz_pre = nz_pre + 1;
        end
        $display("INFO pre_dst nonzero beats=%0d/160 ddr_oob=%0d ddr_misal=%0d",
                 nz_pre, dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.n_oob,
                 dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.n_misal);
        chk("pre_dst_nonzero",  nz_pre == 160);
        chk("ddr_no_oob_misal", dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.n_oob == 0 &&
                                dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.n_misal == 0);

        if (errors == 0)
            $display("TB_P10_CAM720P_TOP: PASS checks=%0d errors=0 frame_beats=%0d pre_beats=%0d",
                     checks, FRAME_BEATS, nz_pre);
        else
            $display("TB_P10_CAM720P_TOP: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
endmodule
