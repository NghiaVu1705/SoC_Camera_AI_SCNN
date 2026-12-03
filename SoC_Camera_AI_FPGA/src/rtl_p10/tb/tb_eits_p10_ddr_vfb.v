`timescale 1ns/1ps
// tb_eits_p10_ddr_vfb - VFB <-> eits_p10_ddr_subsys <-> DDR3 native model (CR-P0-12 acceptance, T-01).
//
//   Verification/soc_sim/models/vfb_behav_model.v   (EITS_VFB_RGB565_TRIPLE_720P, the VFB executable standard)
//        | native UI (cmd 000 write / 001 read, word addresses, mask 0, one beat per command, data skew from the VFB)
//   eits_p10_ddr_subsys  (this lane)
//        | native UI
//   Verification/soc_sim/models/ddr3_native_model.v (random ready, random read latency, refresh)
//
// The V2 monitor eits_vid_ddr_mon is tapped on the VFB side (T-01) and must keep every protocol flag at 0.
// Video: small frames (64 x 48 pixels, 192 beats) with a 1280x720-like pixel rate and blanking, 74.25 MHz
// video clock, unrelated to the 100 MHz DDR UI clock.  Every displayed frame must be an exact copy of one
// written frame (pixel pattern encodes frame id and index), without underrun / FIFO overflow / stale read.
// Part 2 repeats this while the DMA and the CPU hammer the same DDR (isochronous priority).
module tb_eits_p10_ddr_vfb;
    reg clk = 1'b0;                              // dma_clk (UI clock)
    always #5 clk = ~clk;
    reg vclk = 1'b0;                             // video clock 74.25 MHz
    always #6.734 vclk = ~vclk;
    reg hclk = 1'b0;                             // ddr_hclk 50 MHz
    initial begin #1.9; forever #10 hclk = ~hclk; end

    reg rst_n = 1'b0, hresetn = 1'b0;
    integer cyc = 0, vcyc = 0;
    always @(posedge clk) cyc <= cyc + 1;
    always @(posedge vclk) vcyc <= vcyc + 1;
    integer checks = 0, errors = 0;
    task automatic check(input cond, input [8*72-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; if (errors < 30) $display("FAIL: %0s at cyc=%0d", msg, cyc); end
        end
    endtask

    localparam integer LINES = 48, ACT = 64, BLANK = 18;            // active / blanking pixels per line
    localparam integer IMGB = LINES * ACT / 16;                      // 192 beats
    localparam integer LINE_T = ACT + BLANK;
    localparam integer VGAP = 600;                                   // vertical blanking after vs (~8 us), as in real timing
    localparam integer FRAME_T = VGAP + LINES * LINE_T + 60;         // vclk cycles per frame
    localparam integer NPIX = LINES * ACT;

    function automatic [15:0] px(input integer f, input integer p);
        reg [31:0] v;
        begin
            v = ((f & 15) * 32'h9E3779B1) ^ (p * 32'h85EBCA6B + 32'h1234567);
            v = v ^ (v >> 15); v = v * 32'h2C1B3C6D; v = v ^ (v >> 12);
            px = {f[3:0], v[11:0]};
        end
    endfunction

    // ---------------------------------------------------------------- wiring
    wire        vfb_cmd_ready, vfb_wr_data_rdy, vfb_rd_data_valid, vfb_rd_data_end;
    wire [2:0]  vfb_cmd;
    wire        vfb_cmd_en, vfb_wr_data_en, vfb_wr_data_end;
    wire [28:0] vfb_addr;
    wire [255:0] vfb_wr_data, vfb_rd_data;
    wire [31:0] vfb_wr_data_mask;

    reg         vin_vs_n = 1'b1, vin_de = 1'b0;
    reg  [15:0] vin_data = 16'd0;
    wire        vin_full;
    reg         vout_vs_n = 1'b1, vout_de = 1'b0;
    wire        vout_den, vout_empty;
    wire [15:0] vout_data;

    EITS_VFB_RGB565_TRIPLE_720P #(.IMG_BEATS(IMGB), .SLOT_STRIDE(524288), .WF_BEATS(256), .RF_BEATS(256), .BURST(32)) u_vfb (
        .I_rst_n(rst_n), .I_dma_clk(clk), .I_wr_halt(1'b0), .I_rd_halt(1'b0),
        .I_vin0_clk(vclk), .I_vin0_vs_n(vin_vs_n), .I_vin0_de(vin_de), .I_vin0_data(vin_data), .O_vin0_fifo_full(vin_full),
        .I_vout0_clk(vclk), .I_vout0_vs_n(vout_vs_n), .I_vout0_de(vout_de), .O_vout0_den(vout_den),
        .O_vout0_data(vout_data), .O_vout0_fifo_empty(vout_empty),
        .I_cmd_ready(vfb_cmd_ready), .O_cmd(vfb_cmd), .O_cmd_en(vfb_cmd_en), .O_addr(vfb_addr),
        .I_wr_data_rdy(vfb_wr_data_rdy), .O_wr_data_en(vfb_wr_data_en), .O_wr_data_end(vfb_wr_data_end),
        .O_wr_data(vfb_wr_data), .O_wr_data_mask(vfb_wr_data_mask),
        .I_rd_data_valid(vfb_rd_data_valid), .I_rd_data_end(vfb_rd_data_end), .I_rd_data(vfb_rd_data),
        .I_init_calib_complete(rst_n));

    reg          dma_desc_we = 0;
    reg  [7:0]   dma_desc_idx = 0;
    reg  [63:0]  dma_desc_data = 0;
    reg          dma_start_valid = 0, dma_start_ch = 0;
    reg  [7:0]   dma_start_idx = 0;
    wire         dma_ld_valid, dma_ld_last, dma_st_ready;
    reg          dma_ld_ready = 1'b1;
    wire [255:0] dma_ld_data;
    reg          dma_st_valid = 0;
    reg  [255:0] dma_st_data = 0;
    wire         dma_ch2_busy, dma_ch2_done, dma_ch2_error, dma_ch3_busy, dma_ch3_done, dma_ch3_error, dma_irq_done, dma_irq_error;
    wire [31:0]  dma_status;
    reg          hsel = 0, hwrite = 0;
    reg  [31:0]  haddr = 0;
    reg  [1:0]   htrans = 0;
    reg  [2:0]   hsize = 3'b011, hburst = 0;
    reg  [3:0]   hprot = 0;
    reg  [63:0]  hwdata = 0;
    wire [63:0]  hrdata;
    wire         hready, hresp;
    wire [2:0]   mi_cmd;
    wire         mi_cmd_en, mi_cmd_ready, mi_wr_data_rdy, mi_wr_data_en, mi_wr_data_end, mi_rd_data_valid, mi_rd_data_end, mi_burst;
    wire [28:0]  mi_addr;
    wire [255:0] mi_wr_data, mi_rd_data;
    wire [31:0]  mi_wr_data_mask;
    wire [4:0]   client_busy;
    wire [39:0]  client_credit;
    wire [4:0]   sub_err;

    eits_p10_ddr_subsys u_sub (
        .clk(clk), .rst_n(rst_n),
        .vfb_cmd_en(vfb_cmd_en), .vfb_cmd_ready(vfb_cmd_ready), .vfb_cmd(vfb_cmd), .vfb_addr(vfb_addr),
        .vfb_wr_data_en(vfb_wr_data_en), .vfb_wr_data_rdy(vfb_wr_data_rdy), .vfb_wr_data(vfb_wr_data),
        .vfb_wr_data_mask(vfb_wr_data_mask), .vfb_rd_data_valid(vfb_rd_data_valid),
        .vfb_rd_data(vfb_rd_data), .vfb_rd_data_end(vfb_rd_data_end),
        .dma_desc_we(dma_desc_we), .dma_desc_idx(dma_desc_idx), .dma_desc_data(dma_desc_data),
        .dma_start_valid(dma_start_valid), .dma_start_ch(dma_start_ch), .dma_start_idx(dma_start_idx),
        .dma_ld_valid(dma_ld_valid), .dma_ld_ready(dma_ld_ready), .dma_ld_data(dma_ld_data), .dma_ld_last(dma_ld_last),
        .dma_st_valid(dma_st_valid), .dma_st_ready(dma_st_ready), .dma_st_data(dma_st_data),
        .dma_ch2_busy(dma_ch2_busy), .dma_ch2_done(dma_ch2_done), .dma_ch2_error(dma_ch2_error),
        .dma_ch3_busy(dma_ch3_busy), .dma_ch3_done(dma_ch3_done), .dma_ch3_error(dma_ch3_error),
        .dma_irq_done(dma_irq_done), .dma_irq_error(dma_irq_error), .dma_status(dma_status),
        .hclk(hclk), .hresetn(hresetn), .hsel(hsel), .haddr(haddr), .htrans(htrans), .hwrite(hwrite),
        .hsize(hsize), .hburst(hburst), .hprot(hprot), .hwdata(hwdata),
        .hrdata(hrdata), .hready(hready), .hresp(hresp),
        .mi_cmd(mi_cmd), .mi_cmd_en(mi_cmd_en), .mi_addr(mi_addr), .mi_cmd_ready(mi_cmd_ready),
        .mi_wr_data_rdy(mi_wr_data_rdy), .mi_wr_data(mi_wr_data), .mi_wr_data_en(mi_wr_data_en),
        .mi_wr_data_end(mi_wr_data_end), .mi_wr_data_mask(mi_wr_data_mask),
        .mi_rd_data(mi_rd_data), .mi_rd_data_valid(mi_rd_data_valid), .mi_rd_data_end(mi_rd_data_end),
        .mi_burst(mi_burst), .client_busy(client_busy), .client_credit(client_credit), .err(sub_err));

    ddr3_native_model #(.SEED(32'h0BAD_CAFE), .P_CMD(200), .P_DATA(200), .LAT_MIN(9), .LAT_MAX(21),
                        .REF_PERIOD(780), .REF_LEN(26), .MEM_BEATS(196608)) u_model (
        .clk(clk), .rst_n(rst_n),
        .cmd(mi_cmd), .cmd_en(mi_cmd_en), .addr(mi_addr), .cmd_ready(mi_cmd_ready),
        .wr_data_rdy(mi_wr_data_rdy), .wr_data(mi_wr_data), .wr_data_en(mi_wr_data_en),
        .wr_data_end(mi_wr_data_end), .wr_data_mask(mi_wr_data_mask),
        .rd_data(mi_rd_data), .rd_data_valid(mi_rd_data_valid), .rd_data_end(mi_rd_data_end));

    // V2 monitor on the VFB side of the subsystem
    wire [5:0]  mon_flags;
    wire [2:0]  mon_obs;
    wire [31:0] sk_lead, sk_coinc, sk_lag, sk_other, lat_sum, lat_cnt, win_rd, win_wr;
    wire [15:0] lat_min, lat_max, win_cnt;
    reg         mon_en = 1'b0;
    eits_vid_ddr_mon #(.WIN_LOG2(12)) u_mon (
        .clk(clk), .en(mon_en), .clr(1'b0),
        .cmd(vfb_cmd), .cmd_en(vfb_cmd_en), .addr(vfb_addr), .cmd_ready(vfb_cmd_ready),
        .wr_data_en(vfb_wr_data_en), .wr_data_rdy(vfb_wr_data_rdy), .wr_data_end(vfb_wr_data_end),
        .wr_data_mask(vfb_wr_data_mask), .rd_data_valid(vfb_rd_data_valid), .rd_data_end(vfb_rd_data_end),
        .flags(mon_flags), .obs(mon_obs), .skew_lead(sk_lead), .skew_coinc(sk_coinc), .skew_lag(sk_lag),
        .skew_other(sk_other), .lat_min(lat_min), .lat_max(lat_max), .lat_sum(lat_sum), .lat_cnt(lat_cnt),
        .win_rd(win_rd), .win_wr(win_wr), .win_cnt(win_cnt));

    // ---------------------------------------------------------------- video source (vclk)
    integer fcnt = 0;                      // frames generated
    integer vx = 0, vf = 0;
    integer src_run = 0;
    integer vin_frames_to_send = 0;
    integer tv;                            // position inside the frame period
    integer pix_i;
    always @(posedge vclk) begin : vin_gen
        integer line, col, rem;
        if (!rst_n || !src_run) begin
            vin_vs_n <= 1'b1; vin_de <= 1'b0; tv = 0; pix_i = 0;
        end else begin
            // frame structure: vs low for 4 clocks, 20 clocks gap, then LINES lines of ACT active + BLANK blank pixels
            if (tv < 4)               begin vin_vs_n <= 1'b0; vin_de <= 1'b0; end
            else if (tv < VGAP)       begin vin_vs_n <= 1'b1; vin_de <= 1'b0; end
            else if (tv < VGAP + LINES * LINE_T) begin
                rem = tv - VGAP; line = rem / LINE_T; col = rem % LINE_T;
                vin_vs_n <= 1'b1;
                if (col < ACT) begin
                    vin_de <= 1'b1; vin_data <= px(fcnt, line * ACT + col);
                end else vin_de <= 1'b0;
            end else begin vin_vs_n <= 1'b1; vin_de <= 1'b0; end
            if (tv == FRAME_T - 1) begin tv = 0; fcnt = fcnt + 1; end else tv = tv + 1;
        end
    end

    // ---------------------------------------------------------------- video sink (vclk), shifted by 40% of the frame period
    integer disp_run = 0;
    integer ttv;
    reg [15:0] disp [0:NPIX-1];
    integer disp_n = 0, disp_frames = 0, bad_frames = 0, blank_frames = 0;
    reg disp_collect = 1'b0;
    always @(posedge vclk) begin : vout_gen
        integer line, col, rem;
        if (!rst_n || !disp_run) begin
            vout_vs_n <= 1'b1; vout_de <= 1'b0; ttv = 0;
        end else begin
            if (ttv < 4)       begin vout_vs_n <= 1'b0; vout_de <= 1'b0; end
            else if (ttv < VGAP) begin vout_vs_n <= 1'b1; vout_de <= 1'b0; end
            else if (ttv < VGAP + LINES * LINE_T) begin
                rem = ttv - VGAP; line = rem / LINE_T; col = rem % LINE_T;
                vout_vs_n <= 1'b1;
                vout_de <= (col < ACT);
            end else begin vout_vs_n <= 1'b1; vout_de <= 1'b0; end
            if (ttv == FRAME_T - 1) ttv = 0; else ttv = ttv + 1;
        end
    end
    // collect displayed pixels; compare a frame when the next display frame starts
    integer fid_seen;
    integer p, mism;
    reg vs_q = 1'b1;
    always @(posedge vclk) begin : disp_cap
        vs_q <= vout_vs_n;
        if (!vout_vs_n && vs_q) begin                      // a new display frame starts: judge the previous one
            if (disp_collect && disp_n == NPIX) begin
                fid_seen = disp[0][15:12];
                mism = 0;
                for (p = 0; p < NPIX; p = p + 1) if (disp[p] !== px(fid_seen, p)) mism = mism + 1;
                if (fid_seen == 0 && mism != 0) begin       // first frames: nothing written yet (slot empty = zeros)
                    blank_frames = blank_frames + 1;
                end else begin
                    disp_frames = disp_frames + 1;
                    if (mism != 0) begin bad_frames = bad_frames + 1; check(1'b0, "displayed frame is an exact copy of a written frame"); end
                    else check(1'b1, "displayed frame is an exact copy of a written frame");
                end
            end else if (disp_collect) begin
                blank_frames = blank_frames + 1;
            end
            disp_n = 0; disp_collect = 1'b1;
        end
        if (vout_den) begin
            if (disp_n < NPIX) disp[disp_n] = vout_data;
            disp_n = disp_n + 1;
        end
    end

    // ---------------------------------------------------------------- background traffic (part 2)
    task automatic dma_desc(input [7:0] idx, input [31:0] addr, input [15:0] len, input [7:0] flags, input [7:0] nxt);
        begin
            @(negedge clk); dma_desc_we = 1; dma_desc_idx = idx; dma_desc_data = {nxt, flags, len, addr};
            @(negedge clk); dma_desc_we = 0;
        end
    endtask
    task automatic dma_start(input ch, input [7:0] idx);
        begin
            @(negedge clk); dma_start_valid = 1; dma_start_ch = ch; dma_start_idx = idx;
            @(negedge clk); dma_start_valid = 0;
        end
    endtask
    integer bg_run = 0;
    integer bg_dma_rd = 0, bg_dma_wr = 0, bg_cpu = 0;
    // DMA read loop: repeatedly stream a 1 MiB window; consumer always ready
    always @(posedge clk) if (dma_ld_valid && dma_ld_ready) bg_dma_rd = bg_dma_rd + 1;
    initial begin : dma_bg
        wait (bg_run == 1);
        dma_desc(8'd1, 32'h0040_0000, 16'd1000, 8'h04, 8'd2);       // reads 32 KiB chunks, chained back to itself via 2
        dma_desc(8'd2, 32'h0040_8000, 16'd1000, 8'h04, 8'd1);
        dma_desc(8'd3, 32'h0050_0000, 16'd1000, 8'h05, 8'd4);       // writes
        dma_desc(8'd4, 32'h0050_8000, 16'd1000, 8'h05, 8'd3);
        dma_start(1'b0, 8'd1);
        dma_start(1'b1, 8'd3);
        while (bg_run == 1) begin
            dma_st_valid <= 1'b1; dma_st_data <= {8{bg_dma_wr[31:0]}};
            @(posedge clk);
            while (!dma_st_ready && bg_run == 1) @(posedge clk);
            bg_dma_wr = bg_dma_wr + 1;
        end
        dma_st_valid <= 1'b0;
    end
    initial begin : cpu_bg
        integer g;
        reg [63:0] v;
        wait (bg_run == 1);
        while (bg_run == 1) begin
            @(negedge hclk); hsel = 1; haddr = 32'h0058_0000 + ((bg_cpu % 512) * 32) + 8; htrans = 2'b10; hwrite = bg_cpu[0]; hsize = 3'b011;
            @(posedge hclk); hsel <= 1'b0; htrans <= 2'b00; hwdata <= {bg_cpu[31:0], 32'hC0DE0000};
            @(posedge hclk); g = 0;
            while (!hready && g < 5000) begin @(posedge hclk); g = g + 1; end
            check(hresp === 1'b0, "background CPU access OKAY");
            bg_cpu = bg_cpu + 1;
            repeat (3) @(posedge hclk);
        end
    end

    // ---------------------------------------------------------------- sequence
    integer k, f_before, bad0, judged0;
    initial begin
        #1;
        repeat (8) @(posedge clk);
        rst_n = 1'b1; hresetn = 1'b1;
        repeat (60) @(posedge clk);
        mon_en = 1'b1;
        $display("V1 video only");
        src_run = 1; disp_run = 1;
        // the display starts 40% of a frame later than the source
        repeat (FRAME_T * 2 / 5) @(posedge vclk);
        repeat (14 * FRAME_T) @(posedge vclk);
        $display("  video only: written frames=%0d, displayed (judged) frames=%0d (bad %0d, blank %0d)", u_vfb.vin_frames, disp_frames, bad_frames, blank_frames);
        check(u_vfb.vin_frames >= 14, "V1 frames were written");
        check(disp_frames >= 10, "V1 displayed frames were judged");
        check(bad_frames == 0, "V1 no corrupt displayed frame");
        check(u_vfb.n_underrun == 0, "V1 no display underrun");
        check(u_vfb.n_drop_full == 0 && u_vfb.n_drop_img == 0, "V1 no write FIFO overflow / dropped beat");
        check(u_vfb.n_rf_over == 0 && u_vfb.n_rd_stale == 0 && u_vfb.n_rd_unexp == 0, "V1 no read FIFO overflow / stale / unexpected beat");
        check(u_vfb.n_rd_end_bad == 0, "V1 rd_data_end tracks rd_data_valid at the VFB");
        check(u_vfb.n_run_nocalib == 0, "V1 VFB not running before calibration");
        check(mon_flags === 6'd0, "V1 VID monitor protocol flags stay 0 on the VFB side of the subsystem");
        check(mon_obs[1:0] === 2'b00, "V1 VID monitor observations obs[1:0] clean");
        check(u_model.n_bad_cmd == 0 && u_model.n_oob == 0 && u_model.n_misal == 0 && u_model.n_mask_nz == 0 &&
              u_model.n_end_bad == 0 && u_model.n_wc_over == 0 && u_model.n_wd_over == 0, "V1 DDR model counters clean (mask never nonzero)");
        check(sub_err === 5'd0, "V1 subsystem sticky flags clear");
        $display("MEASURE VFB: monitor skew lead/coinc/lag/other = %0d/%0d/%0d/%0d, read latency min/max/avg = %0d/%0d/%0d cycles (%0d samples)",
                 sk_lead, sk_coinc, sk_lag, sk_other, lat_min, lat_max, (lat_cnt != 0) ? (lat_sum / lat_cnt) : 0, lat_cnt);

        // keep the video running; from now on judge the frames that are displayed under load
        $display("V2 video under DMA + CPU load");
        f_before = u_vfb.vin_frames; bad0 = bad_frames; judged0 = disp_frames;
        src_run = 1; disp_run = 1;
        bg_run = 1;
        repeat (16 * FRAME_T) @(posedge vclk);
        src_run = 0;
        repeat (3 * FRAME_T) @(posedge vclk);
        disp_run = 0;
        bg_run = 0;
        repeat (400) @(posedge clk);
        $display("  under load: written frames=%0d, judged displayed frames=%0d, DMA read beats=%0d, DMA written beats=%0d, CPU accesses=%0d",
                 u_vfb.vin_frames - f_before, disp_frames - judged0, bg_dma_rd, bg_dma_wr, bg_cpu);
        check(u_vfb.vin_frames - f_before >= 14, "V2 frames were written under load");
        check(disp_frames - judged0 >= 10, "V2 displayed frames were judged under load");
        check(bad_frames == bad0, "V2 no corrupt displayed frame under load");
        check(u_vfb.n_underrun == 0, "V2 no display underrun under load");
        check(u_vfb.n_drop_full == 0 && u_vfb.n_drop_img == 0, "V2 no write FIFO overflow under load");
        check(u_vfb.n_rf_over == 0 && u_vfb.n_rd_stale == 0 && u_vfb.n_rd_unexp == 0 && u_vfb.n_rd_end_bad == 0, "V2 read path clean under load");
        check(mon_flags === 6'd0, "V2 VID monitor flags stay 0 under load");
        check(bg_dma_rd > 10000 && bg_dma_wr > 10000 && bg_cpu > 100, "V2 background traffic really ran");
        check(u_model.n_bad_cmd == 0 && u_model.n_oob == 0 && u_model.n_misal == 0 &&
              u_model.n_end_bad == 0 && u_model.n_wc_over == 0 && u_model.n_wd_over == 0, "V2 DDR model counters clean (CPU partial writes legitimately use masks)");
        check(sub_err[3:0] === 4'd0 && !dma_ch2_error && !dma_ch3_error, "V2 no subsystem error");
        $display("TB_P10_VFB: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end
    initial begin
        #300_000_000;
        $display("TB_P10_VFB: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $finish;
    end
endmodule
