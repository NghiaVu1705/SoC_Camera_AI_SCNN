`timescale 1ns/1ps
// Concurrent full-720p Hardware-Demo Parity Test on eits_soc_top_p10 (p10c):
//   Exercises ALL live demo subsystems simultaneously without VFB shrinking or CAMR pause:
//     1. OV5640 SCCB + 1280x720 RGB565 DVP continuous capture (eits_cam_dvp_model)
//     2. Full-stride 3-slot 720p VFB triple-buffer (SLOT_STRIDE=524288, IMG_BEATS=57600, 0x0000_0000..0x005F_FFFF)
//        -> 720p60 HDMI DVI TX sink (dvi_tx_stub: frame count, line lengths, MSB-rep, bit-exact RGB888 pixels!)
//     3. Continuous 1280x720 CamRing DMA to real EITS_P10_DDR_CAMERA_BASE (0x2000_0000..0x207F_FFFF)
//        with bit-exact RGB565 pixel verification + CPU DDR_H readback + CAMR_ACK release
//     4. Concurrent Preprocess (PRE_* reading real 0x2000_0000 -> 0x1000_0000) while CamRing & VFB/HDMI run
//     5. Concurrent 13-node Helmet Engine job -> OUT_RING ('EHDR' read back via CPU DDR_H) while CamRing & VFB/HDMI run
module tb_p10_demo_concurrent;
    localparam [31:0] RING_BASE   = 32'h2000_0000; // real EITS_P10_DDR_CAMERA_BASE (8 MiB cam_mem)
    localparam [31:0] HEAP_BASE   = 32'h1000_0000;
    localparam [31:0] PRE_DST     = 32'h1000_0000;
    localparam [31:0] WSTAGE_BASE = 32'h1020_0000;
    localparam [31:0] RECORD_BASE = 32'h1028_0000;
    localparam [31:0] OUT_RING    = 32'h1030_0000;
    localparam integer FRAME_BYTES = 1280 * 720 * 2;       // 1,843,200 B
    localparam integer FRAME_BEATS = FRAME_BYTES / 32;     // 57,600 beats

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
        .BUILD_ID     (32'd20261201),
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

    // Simulation-only PLL/calib lock speedups; NO VFB geometry or stride shrinking!
    // VFB runs full 720p triple-buffer: SLOT_STRIDE=524288 (2 MiB x 3 = 6 MiB), IMG_BEATS=57600.
    defparam dut.u_tmds_pll.LOCK_CYC                         = 200;
    defparam dut.u_eits_ddr3_shell.u_main_pll.LOCK_CYC      = 100;
    defparam dut.u_eits_ddr3_shell.u_ddr3_exact.CALIB_CYCLES = 200;
    defparam dut.u_tmds_lockq.LIMIT                         = 500;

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

    function automatic [23:0] rgb565_to_888(input [15:0] p);
        rgb565_to_888 = {p[15:11], p[15:13], p[10:5], p[10:9], p[4:0], p[4:2]};
    endfunction

    integer checks = 0, errors = 0;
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
        #160_000_000;
        $display("TB_P10_DEMO_CONCURRENT: FAIL WATCHDOG (t=%0t vs=%0d done_seq=%0d sel_cam=%b vfb_vin=%0d dvi_frames=%0d rec=%0d)",
                 $time, vs_count, dut.cr_done_seq, dut.sel_cam_m,
                 dut.u_vfb_rgb565.u_exact_vfb.vin_frames,
                 dut.u_dvi_tx0.u_exact_dvi_tx.frames,
                 dut.u_dvi_tx0.u_exact_dvi_tx.rec_done_cnt);
        $finish;
    end

    reg [127:0] desc_mem   [0:83];
    reg [127:0] param_mem  [0:83];
    reg [255:0] stage_mem  [0:16383];
    reg [255:0] bundle_mem [0:4095];
    reg [8*512-1:0] hexdir;

    reg [31:0] v, frame_base, frame_seq, wr_ptr, rd_ptr, done_seq, done_seq2, camr_st, ovf_cnt, bad_seq;
    reg [31:0] pre_st, fi, commits, out_wr, out_rd, vid_st, vid_sticky;
    reg [63:0] d64;
    integer i, poll, sx, sy, p_idx, b_idx, lane_idx, cam_px_ok, dvi_px_ok, nz_pre;
    integer vin_f_at_cam, vfb_wr0, vfb_rd0, vfb_wr1, vfb_rd1, dvi_pix0, dvi_pix1, vfb_underrun0;
    reg [15:0] exp565, got565;
    reg [23:0] exp888, got888;
    reg [255:0] beat;
    time t_pre_start, t_pre_end, t_eng_start, t_eng_end;

    // 16 diverse (x, y) sample coordinates across 1280x720 (corners, edges, center, odd/even lanes)
    integer sample_x [0:15];
    integer sample_y [0:15];

    initial begin
        sample_x[0]  = 0;    sample_y[0]  = 0;
        sample_x[1]  = 1;    sample_y[1]  = 0;
        sample_x[2]  = 15;   sample_y[2]  = 0;
        sample_x[3]  = 1279; sample_y[3]  = 0;
        sample_x[4]  = 0;    sample_y[4]  = 1;
        sample_x[5]  = 123;  sample_y[5]  = 45;
        sample_x[6]  = 320;  sample_y[6]  = 180;
        sample_x[7]  = 639;  sample_y[7]  = 359;
        sample_x[8]  = 640;  sample_y[8]  = 360;
        sample_x[9]  = 777;  sample_y[9]  = 411;
        sample_x[10] = 960;  sample_y[10] = 540;
        sample_x[11] = 1024; sample_y[11] = 600;
        sample_x[12] = 1264; sample_y[12] = 700;
        sample_x[13] = 0;    sample_y[13] = 719;
        sample_x[14] = 640;  sample_y[14] = 719;
        sample_x[15] = 1279; sample_y[15] = 719;

        if (!$value$plusargs("HEXDIR=%s", hexdir)) begin
            $display("TB_P10_DEMO_CONCURRENT: FAIL missing +HEXDIR");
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

        // 1. Wait for DDR3 shell RUN + AE350 resets released
        poll = 0;
        while ((!dut.shell_run_q || !dut.u_ae350.EXTS_HRSTN || !dut.u_ae350.DDR_HRSTN) && poll < 250000) begin
            @(posedge clk);
            poll = poll + 1;
        end
        chk("boot_shell_run", dut.shell_run_q === 1'b1 && dut.u_ae350.EXTS_HRSTN === 1'b1);
        repeat (40) @(posedge dut.exts_hclk);

        // 2. Seed WSTAGE (0x1020_0000) and RECORDS (0x1028_0000) and host-load 84+84 entries
        for (i = 0; i < 16384; i = i + 1)
            dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.p10_mem[((WSTAGE_BASE - HEAP_BASE) >> 5) + i] = stage_mem[i];
        for (i = 0; i < 4096; i = i + 1)
            dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.p10_mem[((RECORD_BASE - HEAP_BASE) >> 5) + i] = bundle_mem[i];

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
        exts_rd(32'hE800_0088, v);
        chk("hostload_168_entries", ((v >> 10) & 8'hFF) == 8'd168 && v[9] === 1'b0);

        exts_wr(32'hE800_0050, RECORD_BASE);
        exts_wr(32'hE800_0078, WSTAGE_BASE + 32'h0005_FA00);
        exts_wr(32'hE800_0054, 32'd84);
        exts_wr(32'hE800_007C, 32'd84);
        exts_wr(32'hE800_006C, 32'd1048576);
        exts_wr(32'hE800_0074, 32'h0000_0001); // unmask JOB_DONE
        exts_wr(32'hE800_000C, 32'h0000_00FF);
        exts_wr(32'hE800_0004, 32'h0000_0005); // ENABLE | IRQ_EN

        // 3. Configure CAMR to REAL EITS_P10_DDR_CAMERA_BASE = 0x2000_0000 (do NOT stop later!)
        exts_wr(32'hE800_0264, 32'h0000_0000);
        exts_wr(32'hE800_0240, RING_BASE);
        exts_wr(32'hE800_0248, 32'hFFFF_FFFF);
        exts_wr(32'hE800_0264, 32'h0000_0004); // CLR pulse

        // Wait for OV5640 SCCB config done
        poll = 0;
        exts_rd(32'hE802_0008, v);
        while (!v[0] && poll < 100000) begin
            repeat (20) @(posedge dut.exts_hclk);
            exts_rd(32'hE802_0008, v);
            poll = poll + 1;
        end
        chk("cam_cfg_done", v[0] === 1'b1 && v[1] === 1'b0);
        $display("INFO cam_cfg_done at t=%0t sc_bytes=%0d", $time, sc_bytes);

        // Wait for bridge release between lines, then enable CAMR continuously
        wait (dut.bridge_arst_n === 1'b1 && dut.cmos_vsync === 1'b0);
        exts_wr(32'hE800_0264, 32'h0000_0001); // CAMR ENABLE=1 (stays enabled!)

        // Wait for VID AUTO mode to switch HDMI/VFB source to CAMERA (sel_cam_m == 1)
        poll = 0;
        while (dut.sel_cam_m !== 1'b1 && poll < 300000) begin
            repeat (20) @(posedge dut.exts_hclk);
            poll = poll + 1;
        end
        chk("vid_auto_switched_to_camera", dut.sel_cam_m === 1'b1);
        vin_f_at_cam  = dut.u_vfb_rgb565.u_exact_vfb.vin_frames;
        vfb_underrun0 = dut.u_vfb_rgb565.u_exact_vfb.n_underrun;
        $display("INFO sel_cam_m=1 at t=%0t vin_frames=%0d dvi_frames=%0d boot_underrun=%0d",
                 $time, vin_f_at_cam, dut.u_dvi_tx0.u_exact_dvi_tx.frames, vfb_underrun0);

        // Wait for Frame 1 to finish writing into CamRing at 0x2000_0000 (CAMR stays enabled!)
        poll = 0;
        exts_rd(32'hE800_0260, done_seq);
        while (done_seq < 32'd1 && poll < 300000) begin
            repeat (100) @(posedge dut.exts_hclk);
            exts_rd(32'hE800_0260, done_seq);
            poll = poll + 1;
        end
        exts_rd(32'hE800_024C, frame_base);
        exts_rd(32'hE800_0250, frame_seq);
        exts_rd(32'hE800_0254, wr_ptr);
        $display("INFO CAMR frame 1 ready at t=%0t done_seq=%0d frame_seq=%0d base=%h wr_ptr=%0d",
                 $time, done_seq, frame_seq, frame_base, wr_ptr);
        chk("camr_done_seq_ge_1", done_seq >= 32'd1);
        chk("camr_base_0x20000000", frame_base == RING_BASE || frame_base == (RING_BASE + FRAME_BYTES));
        chk("camr_wr_ptr_ge_1frame", wr_ptr >= FRAME_BYTES);

        // Bit-exact check of 16 sampled RGB565 pixels of Frame 1 directly in cam_mem (0x2000_0000)
        cam_px_ok = 0;
        for (i = 0; i < 16; i = i + 1) begin
            sx = sample_x[i]; sy = sample_y[i];
            p_idx = sy * 1280 + sx;
            b_idx = p_idx >> 4;
            lane_idx = p_idx & 15;
            exp565 = u_dvp.pat(sx, sy);
            got565 = dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.cam_mem[b_idx][16*lane_idx +: 16];
            if (got565 === exp565) cam_px_ok = cam_px_ok + 1;
            else $display("FAIL cam_mem pixel (%0d,%0d): got=%h exp=%h", sx, sy, got565, exp565);
        end
        chk("cam_mem_16px_bit_exact", cam_px_ok == 16);

        // Verify AE350 CPU DDR_H reads Frame 1 pixels at 0x2000_0000 cleanly
        dut.u_ae350.ddr_rd32(RING_BASE);
        chk("cpu_ddr_h_rd_cam_0x20000000",
            dut.u_ae350.ddr_err === 1'b0 &&
            dut.u_ae350.ddr_q32 === {u_dvp.pat(1, 0), u_dvp.pat(0, 0)});

        // 4. CONCURRENT PHASE: Keep OV5640 -> CamRing (Frame 2+) AND VFB WR/RD -> HDMI running
        //    while launching Preprocess (PRE_SRC = 0x2000_0000 -> PRE_DST = 0x1000_0000) + 13-node Helmet Engine!
        vfb_wr0  = dut.u_vfb_rgb565.u_exact_vfb.n_wr_beats;
        vfb_rd0  = dut.u_vfb_rgb565.u_exact_vfb.n_rd_beats;
        dvi_pix0 = dut.u_dvi_tx0.u_exact_dvi_tx.tot_pix;
        t_pre_start = $time;

        exts_wr(32'hE800_0144, 32'h0000_0001); // PRE_DONE clear
        exts_wr(32'hE800_0104, RING_BASE);     // PRE_SRC = real 0x2000_0000 Frame 1!
        exts_wr(32'hE800_0108, PRE_DST);       // PRE_DST = 0x1000_0000 (HEAP)
        exts_wr(32'hE800_010C, 32'h0060_0060); // 96x96 Helmet
        exts_wr(32'hE800_0110, 32'h0064_0064); // crop y0=100, x0=100
        exts_wr(32'hE800_0114, 32'h00C0_00C0); // crop 192x192
        exts_wr(32'hE800_0118, 32'h0200_0200); // scale 2.0x
        exts_wr(32'hE800_0100, 32'h0000_0003); // MODEL=1 (Helmet), START=1

        poll = 0;
        exts_rd(32'hE800_0140, pre_st);
        while (!pre_st[1] && !pre_st[2] && poll < 200000) begin
            repeat (50) @(posedge dut.exts_hclk);
            exts_rd(32'hE800_0140, pre_st);
            poll = poll + 1;
        end
        t_pre_end = $time;
        chk("concurrent_pre_done_ok", pre_st[1] === 1'b1 && pre_st[5:2] === 4'd0 && pre_st[0] === 1'b0);

        nz_pre = 0;
        for (i = 0; i < 128; i = i + 1) begin
            beat = dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.p10_mem[i];
            if (|beat) nz_pre = nz_pre + 1;
        end
        chk("concurrent_pre_dst_nonzero", nz_pre > 100);
        $display("INFO PRE done [%0t..%0t] st=%h nz_pre=%0d/128", t_pre_start, t_pre_end, pre_st, nz_pre);

        // Release Frame 1 via real CAMR_ACK (1,843,200 B) while Frame 2 is capturing!
        exts_wr(32'hE800_0244, FRAME_BYTES);
        repeat (40) @(posedge dut.exts_hclk);
        exts_rd(32'hE800_0258, rd_ptr);
        chk("camr_ack_advanced_rd_ptr", rd_ptr >= FRAME_BYTES);

        // 5. Launch real 13-node Helmet Engine job CONCURRENTLY while CamRing + VFB + DVI run!
        t_eng_start = $time;
        exts_wr(32'hE800_000C, 32'h0000_00FF);
        exts_wr(32'hE800_0090, 32'd1018);
        exts_wr(32'hE800_0094, 32'h0006_7140);
        exts_wr(32'hE800_0010, {16'h00D1, 6'd0, 2'd1, 8'd47});
        exts_wr(32'hE800_0014, 32'h0000_0021); // JOB_SUBMIT

        poll = 0;
        while (dut.u_ae350.EXT_INT[0] !== 1'b1 && poll < 500000) begin
            @(posedge dut.exts_hclk);
            poll = poll + 1;
        end
        t_eng_end = $time;
        exts_rd(32'hE800_001C, fi);
        exts_rd(32'hE800_029C, commits);
        exts_rd(32'hE800_028C, out_wr);
        exts_rd(32'hE800_0290, out_rd);
        dut.u_ae350.ddr_rd64(OUT_RING);
        d64 = dut.u_ae350.ddr_q;

        vfb_wr1  = dut.u_vfb_rgb565.u_exact_vfb.n_wr_beats;
        vfb_rd1  = dut.u_vfb_rgb565.u_exact_vfb.n_rd_beats;
        dvi_pix1 = dut.u_dvi_tx0.u_exact_dvi_tx.tot_pix;

        $display("INFO ENGINE done [%0t..%0t] fi=%h commits=%0d out_wr=%0d head_magic=%08x | overlap delta: vfb_wr=%0d vfb_rd=%0d dvi_pix=%0d",
                 t_eng_start, t_eng_end, fi, commits, out_wr, d64[31:0],
                 vfb_wr1 - vfb_wr0, vfb_rd1 - vfb_rd0, dvi_pix1 - dvi_pix0);
        chk("concurrent_engine_job_done", dut.u_ae350.EXT_INT[0] === 1'b1 && fi == 32'd0);
        chk("concurrent_engine_head_ehdr", commits >= 32'd1 && out_wr > out_rd && d64[31:0] == 32'h4548_4452);
        chk("overlap_vfb_wr_during_ai", (vfb_wr1 - vfb_wr0) > 1000);
        chk("overlap_vfb_rd_during_ai", (vfb_rd1 - vfb_rd0) > 1000);
        chk("overlap_dvi_pix_during_ai", (dvi_pix1 - dvi_pix0) > 10000);

        // 6. Wait for 2 complete camera frames into VFB (post sel_cam_m=1) AND CamRing done_seq >= 2,
        //    then record a full 1280x720 HDMI frame in dvi_tx_stub and verify pixels bit-exact!
        poll = 0;
        while ((dut.u_vfb_rgb565.u_exact_vfb.vin_frames < (vin_f_at_cam + 2) || dut.cr_done_seq < 32'd2) && poll < 500000) begin
            repeat (100) @(posedge dut.exts_hclk);
            poll = poll + 1;
        end
        exts_rd(32'hE800_0260, done_seq2);
        chk("concurrent_camr_captured_ge_2_frames", done_seq2 >= 32'd2);

        // Arm dvi_tx_stub full-frame framebuffer capture on next HDMI VSYNC
        dut.u_dvi_tx0.u_exact_dvi_tx.rec_req = 1'b1;
        poll = 0;
        while (dut.u_dvi_tx0.u_exact_dvi_tx.rec_done_cnt < 1 && poll < 500000) begin
            repeat (100) @(posedge dut.exts_hclk);
            poll = poll + 1;
        end
        chk("dvi_recorded_cam_frame", dut.u_dvi_tx0.u_exact_dvi_tx.rec_done_cnt >= 1);
        chk("dvi_frames_ge_3",        dut.u_dvi_tx0.u_exact_dvi_tx.frames >= 3);
        chk("dvi_zero_bad_line_len",  dut.u_dvi_tx0.u_exact_dvi_tx.n_bad_len == 0);
        chk("dvi_720p_lines_and_pix", dut.u_dvi_tx0.u_exact_dvi_tx.last_lines == 720 &&
                                      dut.u_dvi_tx0.u_exact_dvi_tx.last_pix == (1280 * 720));
        chk("dvi_msb_rep_exact",      dut.u_dvi_tx0.u_exact_dvi_tx.last_nonrep == 0);
        chk("dvi_nonblack_frame",     dut.u_dvi_tx0.u_exact_dvi_tx.last_zero < (1280 * 720));

        // Bit-exact RGB888 pixel check on recorded 1280x720 HDMI frame vs OV5640 DVP pattern!
        dvi_px_ok = 0;
        for (i = 0; i < 16; i = i + 1) begin
            sx = sample_x[i]; sy = sample_y[i];
            exp888 = rgb565_to_888(u_dvp.pat(sx, sy));
            got888 = dut.u_dvi_tx0.u_exact_dvi_tx.fb_px(sx, sy);
            if (got888 === exp888) dvi_px_ok = dvi_px_ok + 1;
            else $display("FAIL dvi_fb pixel (%0d,%0d): got=%h exp=%h", sx, sy, got888, exp888);
        end
        chk("dvi_hdmi_16px_bit_exact_vs_ov5640", dvi_px_ok == 16);

        // 7. End-of-run health checks across CAMR, VFB, Bridge, VID, and DDR3 model
        exts_rd(32'hE800_0248, camr_st);
        exts_rd(32'hE800_0268, ovf_cnt);
        exts_rd(32'hE800_026C, bad_seq);
        exts_rd(32'hE803_000C, vid_st);
        exts_rd(32'hE803_0010, vid_sticky);

        chk("camr_health_clean",  camr_st[2] === 1'b0 && camr_st[6] === 1'b0 && camr_st[7] === 1'b0 &&
                                  camr_st[11] === 1'b0 && ovf_cnt == 32'd0 && bad_seq == 32'd0);
        chk("bridge_no_overflow", dut.br_overflow === 1'b0);
        chk("vid_sticky_clean",   vid_sticky === 32'd0);
        chk("vfb_zero_drops_and_live_underruns",
            dut.u_vfb_rgb565.u_exact_vfb.n_drop_full == 0 &&
            dut.u_vfb_rgb565.u_exact_vfb.n_underrun == vfb_underrun0 &&
            dut.u_vfb_rgb565.u_exact_vfb.n_run_nocalib == 0 &&
            dut.u_vfb_rgb565.u_exact_vfb.n_rd_end_bad == 0);
        chk("ddr_model_zero_errors",
            dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.n_oob == 0 &&
            dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.n_misal == 0 &&
            dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.n_bad_cmd == 0 &&
            dut.u_eits_ddr3_shell.u_ddr3_exact.u_native.n_end_bad == 0);

        $display("INFO DVI frames=%0d lines=%0d pix=%0d bad_len=%0d nonrep=%0d zero=%0d hash=%08x dvi_px_ok=%0d/16",
                 dut.u_dvi_tx0.u_exact_dvi_tx.frames,
                 dut.u_dvi_tx0.u_exact_dvi_tx.last_lines,
                 dut.u_dvi_tx0.u_exact_dvi_tx.last_pix,
                 dut.u_dvi_tx0.u_exact_dvi_tx.n_bad_len,
                 dut.u_dvi_tx0.u_exact_dvi_tx.last_nonrep,
                 dut.u_dvi_tx0.u_exact_dvi_tx.last_zero,
                 dut.u_dvi_tx0.u_exact_dvi_tx.last_hash,
                 dvi_px_ok);
        $display("INFO VFB vin=%0d vout=%0d wr_beats=%0d rd_beats=%0d drop_full=%0d underrun=%0d | CAMR done_seq=%0d rd_ptr=%0d | VID st=%h sticky=%h",
                 dut.u_vfb_rgb565.u_exact_vfb.vin_frames,
                 dut.u_vfb_rgb565.u_exact_vfb.vout_frames,
                 dut.u_vfb_rgb565.u_exact_vfb.n_wr_beats,
                 dut.u_vfb_rgb565.u_exact_vfb.n_rd_beats,
                 dut.u_vfb_rgb565.u_exact_vfb.n_drop_full,
                 dut.u_vfb_rgb565.u_exact_vfb.n_underrun,
                 done_seq2, rd_ptr, vid_st, vid_sticky);

        if (errors == 0)
            $display("TB_P10_DEMO_CONCURRENT: PASS checks=%0d errors=0", checks);
        else
            $display("TB_P10_DEMO_CONCURRENT: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
endmodule
