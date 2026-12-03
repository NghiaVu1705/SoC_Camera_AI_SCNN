`timescale 1ns/1ps
// Testbench of the camera front-end eits_cam_sub (V1-lite, CAM_CSR_V1.md).
//
//   DVP camera model (any geometry / PCLK) ---- eits_cam_sub (SIM_FAST=1) ---- direct CAM bus driver
//   SCCB slave model (ACK / NACK-all)    ----/                          \---- eits_exts_ahb_slave (HAS_CAM=1) + AHB master BFM
//
// Checks: ID / reset values; power sequencer order and exact state durations; CFG_DONE with the ACK slave
// and the exact SCCB byte log against the lut_ov5640_rgb565 table; PCLK_ALIVE / PCLK_KHZ (+-2 %); FRAME_CNT /
// VSYNC_SEEN; one-frame capture of a 320x200 geometry (40x25 stored pixels), every stored pixel read back
// through the CAM bus window, MEAS / CAP_COUNT / CAP_SUM exact, ARM ignored while BUSY, CAP_DONE cleared by
// ARM, a frame in progress is not captured; the full 1280x720 geometry (14,400 pixels) and the window limits
// (x/8 < 160 and y/8 < 90) with 1288x16 and 16x724 geometries; capture abort by RESTART (and ARM ignored
// outside the RUN state); CFG_ERROR with the
// NACK slave, the retry; CAM_EN; the CAM slot bus protocol (cam_ready exactly 2 cycles after the pulse, held
// until the next pulse, low in the pulse cycle) and every error case; and an end-to-end pass through the real
// eits_exts_ahb_slave (HAS_CAM=1) driven by an AHB master BFM.
// Run: sim/run_cam_sim.sh OUTDIR        (plusarg +CFG_ONLY stops after the SCCB configuration checks)
module tb_cam;
    // ------------------------------------------------------------------ clocks / resets
    reg hclk = 1'b0;
    always #10 hclk = ~hclk;                          // 50 MHz AHB clock
    reg hresetn = 1'b0;
    reg xclk_ok = 1'b0;

    // ------------------------------------------------------------------ DVP / SCCB models and wiring
    reg         dvp_en = 1'b0;
    reg  [15:0] g_hact = 16'd320, g_vact = 16'd200, g_hblank = 16'd40;
    reg  [31:0] g_vs = 32'd300;
    reg  [15:0] g_vbp = 16'd4, g_vfp = 16'd4;
    reg  [31:0] g_half_ps = 32'd20800;
    reg  [31:0] g_dly = 32'd64;
    reg         sccb_nack = 1'b0;

    wire        cmos_pclk, cmos_vsync, cmos_href;
    wire [7:0]  cmos_db;
    wire        cmos_rst_n, cmos_pwdn;
    wire [2:0]  i2c_sel;
    tri1        cmos_scl, cmos_sda;
    wire        cam_cfg_done, cam_pclk_alive;
    wire [31:0] dvp_vs_count, dvp_fpos;

    wire stream_on = dvp_en & cmos_rst_n & ~cmos_pwdn;   // the sensor only streams when powered and out of reset

    eits_cam_dvp_model u_dvp (
        .en(stream_on), .hact(g_hact), .vact(g_vact), .hblank(g_hblank), .vs_cycles(g_vs),
        .vbp(g_vbp), .vfp(g_vfp), .half_ps(g_half_ps), .start_delay(g_dly),
        .pclk(cmos_pclk), .vsync(cmos_vsync), .href(cmos_href), .db(cmos_db),
        .vs_count(dvp_vs_count), .fpos_o(dvp_fpos)
    );

    wire [31:0] sccb_n_start, sccb_n_stop, sccb_n_bytes, sccb_n_tx;
    eits_cam_sccb_model u_sccb (
        .nack_mode(sccb_nack), .scl(cmos_scl), .sda(cmos_sda),
        .n_start(sccb_n_start), .n_stop(sccb_n_stop), .n_bytes(sccb_n_bytes), .n_tx(sccb_n_tx)
    );

    // ------------------------------------------------------------------ CAM bus: direct driver and AHB slave
    reg         d_wr = 1'b0, d_rd = 1'b0;
    reg  [15:0] d_addr = 16'd0;
    reg  [31:0] d_wdata = 32'd0;
    reg         use_ahb = 1'b0;
    wire        s_wr, s_rd;
    wire [15:0] s_addr;
    wire [31:0] s_wdata;
    wire        cam_wr    = d_wr | s_wr;
    wire        cam_rd    = d_rd | s_rd;
    wire [15:0] cam_addr  = use_ahb ? s_addr  : d_addr;
    wire [31:0] cam_wdata = use_ahb ? s_wdata : d_wdata;
    wire [31:0] cam_rdata;
    wire        cam_ready, cam_err;

    eits_cam_sub #(.SIM_FAST(1), .I2C_SEL(3'b101)) dut (
        .hclk(hclk), .hresetn(hresetn), .xclk_ok(xclk_ok),
        .cam_wr(cam_wr), .cam_rd(cam_rd), .cam_addr(cam_addr), .cam_wdata(cam_wdata),
        .cam_rdata(cam_rdata), .cam_ready(cam_ready), .cam_err(cam_err),
        .cmos_pclk(cmos_pclk), .cmos_vsync(cmos_vsync), .cmos_href(cmos_href), .cmos_db(cmos_db),
        .cmos_rst_n(cmos_rst_n), .cmos_pwdn(cmos_pwdn), .cmos_scl(cmos_scl), .cmos_sda(cmos_sda),
        .i2c_sel(i2c_sel), .cam_cfg_done(cam_cfg_done), .cam_pclk_alive(cam_pclk_alive)
    );

    // AHB master signals (as in tb_exts_path.v)
    reg         hsel = 1'b0;
    reg  [31:0] haddr = 32'd0;
    reg  [1:0]  htrans = 2'b00;
    reg         hwrite = 1'b0;
    reg  [2:0]  hsize = 3'b010;
    reg  [2:0]  hburst = 3'b000;
    reg  [3:0]  hprot = 4'd0;
    reg  [31:0] hwdata = 32'd0;
    wire [31:0] hrdata;
    wire        hready, hresp;

    /* verilator lint_off PINCONNECTEMPTY */
    eits_exts_ahb_slave #(.HAS_CAM(1'b1), .TIMEOUT(1024)) u_exts (
        .hclk(hclk), .hresetn(hresetn),
        .hsel(hsel), .haddr(haddr), .htrans(htrans), .hwrite(hwrite), .hsize(hsize),
        .hburst(hburst), .hprot(hprot), .hwdata(hwdata),
        .hrdata(hrdata), .hready(hready), .hresp(hresp),
        .eng_alive(1'b0), .eng_req(), .eng_write(), .eng_addr(), .eng_wdata(),
        .eng_busy(1'b0), .eng_done(1'b0), .eng_rdata(32'd0), .eng_err(1'b0),
        .sys_wr(), .sys_addr(), .sys_wdata(), .sys_rdata(32'd0), .sys_err(1'b0),
        .cam_wr(s_wr), .cam_rd(s_rd), .cam_addr(s_addr), .cam_wdata(s_wdata),
        .cam_rdata(cam_rdata), .cam_ready(cam_ready), .cam_err(cam_err),
        .vid_wr(), .vid_rd(), .vid_addr(), .vid_wdata(), .vid_rdata(32'd0), .vid_ready(1'b1), .vid_err(1'b0)
    );
    /* verilator lint_on PINCONNECTEMPTY */

    // ------------------------------------------------------------------ check helpers
    integer errors = 0;
    integer checks = 0;
    integer proto_viol = 0;       // cam_ready timing violations seen by cb_rd / cb_wr

    task check(input [8*40-1:0] name, input [31:0] got, input [31:0] exp);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("MISMATCH %0s got=%08x exp=%08x t=%0t", name, got, exp, $time);
            end
        end
    endtask

    // ------------------------------------------------------------------ direct CAM bus access
    // pulse cycle P = the cycle in which cam_rd / cam_wr is high. cam_ready must be 0 in P and P+1, 1 in P+2
    // and still 1 in P+3 with unchanged data (held until the next pulse).
    reg [31:0] cq, cq3;
    reg        cqerr;
    reg        cr0, cr1, cr2, cr3;

    task cb_check_proto;
        begin
            if (cr0 !== 1'b0 || cr1 !== 1'b0 || cr2 !== 1'b1 || cr3 !== 1'b1 || cq3 !== cq) begin
                proto_viol = proto_viol + 1;
                if (proto_viol < 6)
                    $display("PROTO violation: ready P=%b P+1=%b P+2=%b P+3=%b data %08x/%08x t=%0t", cr0, cr1, cr2, cr3, cq, cq3, $time);
            end
        end
    endtask

    task cb_rd(input [15:0] a);
        begin
            @(posedge hclk); #1; d_addr = a; d_rd = 1'b1;                 // cycle P begins
            @(posedge hclk); cr0 = cam_ready; #1; d_rd = 1'b0;            // end of P
            @(posedge hclk); cr1 = cam_ready;                             // end of P+1
            @(posedge hclk); cr2 = cam_ready; cq = cam_rdata; cqerr = cam_err;   // end of P+2
            @(posedge hclk); cr3 = cam_ready; cq3 = cam_rdata;            // end of P+3
            cb_check_proto;
        end
    endtask

    task cb_wr(input [15:0] a, input [31:0] d);
        begin
            @(posedge hclk); #1; d_addr = a; d_wdata = d; d_wr = 1'b1;
            @(posedge hclk); cr0 = cam_ready; #1; d_wr = 1'b0;
            @(posedge hclk); cr1 = cam_ready;
            @(posedge hclk); cr2 = cam_ready; cq = cam_rdata; cqerr = cam_err;
            @(posedge hclk); cr3 = cam_ready; cq3 = cam_rdata;
            cb_check_proto;
        end
    endtask

    // ------------------------------------------------------------------ AHB master BFM (from tb_exts_path.v)
    reg [31:0] q;
    reg        qerr;
    task ahb_xfer(input w, input [31:0] a, input [31:0] d, input [2:0] size);
        begin
            use_ahb = 1'b1;
            @(posedge hclk); #1;
            hsel = 1'b1; htrans = 2'b10; haddr = a; hwrite = w; hsize = size; hburst = 3'b000;
            @(posedge hclk);
            while (hready !== 1'b1) @(posedge hclk);       // address phase accepted at this edge
            #1;
            hsel = 1'b0; htrans = 2'b00; hwdata = d;       // data phase starts
            @(posedge hclk);
            while (hready !== 1'b1) @(posedge hclk);       // data phase completes (wait states / error cycle 1)
            q = hrdata; qerr = hresp;
            #1;
            repeat (3) @(posedge hclk);
            use_ahb = 1'b0;
        end
    endtask
    task wr32(input [31:0] a, input [31:0] d); begin ahb_xfer(1'b1, a, d, 3'b010); end endtask
    task rd32(input [31:0] a);                 begin ahb_xfer(1'b0, a, 32'd0, 3'b010); end endtask

    // ------------------------------------------------------------------ register offsets
    localparam [15:0] R_ID = 16'h0000, R_CTRL = 16'h0004, R_STATUS = 16'h0008, R_FRAME = 16'h000C,
                      R_MEAS = 16'h0010, R_SUM = 16'h0014, R_DIM = 16'h0018, R_KHZ = 16'h001C,
                      R_COUNT = 16'h0020, R_BUF = 16'h1000;

    // ------------------------------------------------------------------ expected-image helpers
    function [31:0] exp_sum;
        input integer nc;
        input integer nr;
        integer r, c;
        reg [31:0] s;
        begin
            s = 32'd0;
            for (r = 0; r < nr; r = r + 1)
                for (c = 0; c < nc; c = c + 1)
                    s = s + {16'd0, u_dvp.pat(c * 8, r * 8)};
            exp_sum = s;
        end
    endfunction

    // read every stored word through the CAM bus window and compare (nc even)
    task verify_window(input integer nc, input integer nr);
        integer r, j, k, bad;
        reg [31:0] e;
        begin
            bad = 0;
            for (r = 0; r < nr; r = r + 1)
                for (j = 0; j < nc / 2; j = j + 1) begin
                    k = r * 80 + j;
                    cb_rd(R_BUF + 4 * k);
                    e = {u_dvp.pat(16 * j + 8, 8 * r), u_dvp.pat(16 * j, 8 * r)};
                    checks = checks + 1;
                    if (cq !== e || cqerr !== 1'b0) begin
                        bad = bad + 1;
                        errors = errors + 1;
                        if (bad < 6) $display("WINDOW mismatch r=%0d j=%0d k=%0d got=%08x exp=%08x err=%b", r, j, k, cq, e, cqerr);
                    end
                end
        end
    endtask

    // verify the numeric results of one capture: hact x vact geometry, nc x nr stored pixels
    task verify_results(input integer hact, input integer vact, input integer nc, input integer nr);
        begin
            cb_rd(R_STATUS);
            check("RES_STATUS_BUSY0", cq[16], 1'b0);
            check("RES_STATUS_DONE1", cq[17], 1'b1);
            cb_rd(R_MEAS);     check("RES_MEAS", cq, {vact[15:0], hact[15:0]});
            cb_rd(R_COUNT);    check("RES_COUNT", cq, nc * nr);
            cb_rd(R_SUM);      check("RES_SUM", cq, exp_sum(nc, nr));
            cb_rd(R_DIM);      check("RES_DIM", cq, {16'd90, 16'd160});
        end
    endtask

    // poll STATUS until bit[b] == v (gap cycles between polls, at most maxp polls); sets wok
    reg wok;
    task wait_status(input integer b, input integer v, input integer gap, input integer maxp);
        integer n;
        begin
            wok = 1'b0;
            n = 0;
            while (!wok && n < maxp) begin
                cb_rd(R_STATUS);
                if (cq[b] === v[0]) wok = 1'b1;
                else begin repeat (gap) @(posedge hclk); n = n + 1; end
            end
        end
    endtask

    // poll STATUS until POWER_STATE == v; sets wok
    task wait_pstate(input integer v, input integer gap, input integer maxp);
        integer n;
        begin
            wok = 1'b0;
            n = 0;
            while (!wok && n < maxp) begin
                cb_rd(R_STATUS);
                if (cq[3:2] === v[1:0]) wok = 1'b1;
                else begin repeat (gap) @(posedge hclk); n = n + 1; end
            end
        end
    endtask

    // load a geometry into the camera model (the camera must be off: the model is restarted when it is enabled)
    task set_geo(input [15:0] ha, input [15:0] va, input [15:0] hb, input [31:0] vs,
                 input [15:0] bp, input [15:0] fp, input [31:0] half);
        begin
            dvp_en = 1'b0;
            #300;
            g_hact = ha; g_vact = va; g_hblank = hb; g_vs = vs; g_vbp = bp; g_vfp = fp; g_half_ps = half;
            #300;
        end
    endtask

    // ------------------------------------------------------------------ white-box timing taps (power sequencer)
    time t_xclk, t_pwdn_fall, t_rst_rise, t_run;
    always @(negedge cmos_pwdn) t_pwdn_fall = $time;
    always @(posedge cmos_rst_n) t_rst_rise = $time;
    always @(posedge dut.run)    t_run      = $time;

    // ------------------------------------------------------------------ LUT reference (expected SCCB writes)
    reg  [9:0]  ref_idx;
    wire [31:0] ref_data;
    lut_ov5640_rgb565 #(
        .HActive(12'd1280), .VActive(12'd720), .HTotal(13'd1892), .VTotal(13'd740),
        .LUT_AW(4'd10), .USE_colour_bar(0), .USE_4vs3_frame(1'b0)
    ) u_lutref (.lut_index(ref_idx), .lut_data(ref_data));

    // ------------------------------------------------------------------ main sequence
    integer i, n, ps, last_ps, khz_exp, khz_lo, khz_hi, bad;
    reg seq_ok;
    reg [31:0] fc0, fc1, vs0;
    reg [31:0] nb0, nt0;

    initial begin
        // ============================================================ reset values, sequencer gating
        $display("PHASE t=%0t  %s", $time, "reset values, sequencer gating");
        repeat (10) @(posedge hclk);
        #1 hresetn = 1'b1;
        repeat (5) @(posedge hclk);

        cb_rd(R_ID);      check("ID", cq, 32'h4341_4D31);   check("ID_err", {31'd0, cqerr}, 32'd0);
        cb_rd(R_CTRL);    check("CTRL_reset_CAM_EN", cq, 32'h1);
        cb_rd(R_STATUS);  check("STATUS_reset", cq, 32'h0);
        cb_rd(R_FRAME);   check("FRAME_CNT_reset", cq, 32'h0);
        cb_rd(R_MEAS);    check("MEAS_reset", cq, 32'h0);
        cb_rd(R_SUM);     check("SUM_reset", cq, 32'h0);
        cb_rd(R_DIM);     check("DIM", cq, {16'd90, 16'd160});
        cb_rd(R_KHZ);     check("KHZ_reset", cq, 32'h0);
        cb_rd(R_COUNT);   check("COUNT_reset", cq, 32'h0);
        check("PIN_pwdn_reset",  {31'd0, cmos_pwdn},  32'd1);
        check("PIN_rst_n_reset", {31'd0, cmos_rst_n}, 32'd0);
        check("PIN_i2c_sel",     {29'd0, i2c_sel},    32'd5);
        check("LED_cfg_done_reset", {31'd0, cam_cfg_done}, 32'd0);
        check("LED_pclk_alive_reset", {31'd0, cam_pclk_alive}, 32'd0);

        // no xclk_ok -> the sequencer must not start
        repeat (3000) @(posedge hclk);
        cb_rd(R_STATUS);  check("STATUS_no_xclk", cq, 32'h0);
        check("PIN_pwdn_no_xclk", {31'd0, cmos_pwdn}, 32'd1);

        // xclk_ok -> PWDN -> RESET -> SETTLE -> RUN, observed through STATUS.POWER_STATE
        @(posedge hclk); #1 xclk_ok = 1'b1; t_xclk = $time;
        seq_ok = 1'b1; last_ps = 0; n = 0;
        while (last_ps != 3 && n < 2000) begin
            cb_rd(R_STATUS);
            ps = cq[3:2];
            if (ps != last_ps) begin
                if (ps != last_ps + 1) seq_ok = 1'b0;
                last_ps = ps;
            end
            n = n + 1;
        end
        check("PWR_SEQ_0123_observed", seq_ok && (last_ps == 3), 32'd1);
        repeat (4) @(posedge hclk);
        check("PIN_pwdn_run",  {31'd0, cmos_pwdn},  32'd0);
        check("PIN_rst_n_run", {31'd0, cmos_rst_n}, 32'd1);
        n = (t_pwdn_fall - t_xclk) / 20;
        check("PWDN_len_cycles_252_254", (n >= 252 && n <= 254), 32'd1);
        n = (t_rst_rise - t_pwdn_fall) / 20;
        check("RESET_len_cycles_1001", n, 32'd1001);
        n = (t_run - t_rst_rise) / 20;                              // run rises on the last of the 1001 SETTLE clocks
        check("SETTLE_len_cycles_1000", n, 32'd1000);

        // PCLK does not run before the sensor is configured
        repeat (125000) @(posedge hclk);                       // > 2 windows of 1 ms
        cb_rd(R_STATUS);
        check("NO_PCLK_alive0",      cq[8],  1'b0);
        check("NO_PCLK_vsync_seen0", cq[9],  1'b0);
        check("CFG_not_done_yet",    cq[0],  1'b0);
        check("CFG_no_error_yet",    cq[1],  1'b0);
        cb_rd(R_KHZ);     check("NO_PCLK_khz0", cq, 32'h0);

        // ============================================================ SCCB configuration (ACK slave)
        $display("PHASE t=%0t  %s", $time, "SCCB configuration (ACK slave)");
        wait_status(0, 1, 2000, 4000);
        check("CFG_DONE_reached", {31'd0, wok}, 32'd1);
        cb_rd(R_STATUS);
        check("CFG_DONE_bit",  cq[0], 1'b1);
        check("CFG_ERROR_bit0", cq[1], 1'b0);
        check("POWER_STATE_RUN", cq[3:2], 2'd3);
        check("LED_cfg_done", {31'd0, cam_cfg_done}, 32'd1);
        check("SCCB_n_tx_250",   sccb_n_tx,   32'd250);
        check("SCCB_n_start_250", sccb_n_start, 32'd250);
        check("SCCB_n_stop_250", sccb_n_stop, 32'd250);
        check("SCCB_n_bytes_1000", sccb_n_bytes, 32'd1000);
        bad = 0;
        for (i = 0; i < 250; i = i + 1) begin
            ref_idx = i[9:0]; #1;
            if (u_sccb.tx_len[i] !== 4 ||
                u_sccb.tx_mem[4*i+0] !== {ref_data[31:25], 1'b0} ||
                u_sccb.tx_mem[4*i+1] !== ref_data[23:16] ||
                u_sccb.tx_mem[4*i+2] !== ref_data[15:8] ||
                u_sccb.tx_mem[4*i+3] !== ref_data[7:0]) begin
                bad = bad + 1;
                if (bad < 5) $display("SCCB log mismatch at row %0d: %02x %02x %02x %02x vs lut %08x", i,
                                      u_sccb.tx_mem[4*i+0], u_sccb.tx_mem[4*i+1], u_sccb.tx_mem[4*i+2], u_sccb.tx_mem[4*i+3], ref_data);
            end
        end
        check("SCCB_log_matches_LUT_rows0_249", bad, 32'd0);
        ref_idx = 10'd250; #1;
        check("LUT_row250_is_end_marker", ref_data[31:24], 8'hFF);
        check("SCCB_first_row_dev78_3008_02", {u_sccb.tx_mem[0], u_sccb.tx_mem[1], u_sccb.tx_mem[2], u_sccb.tx_mem[3]}, 32'h78_30_08_02);

        if ($test$plusargs("CFG_ONLY")) begin
            $display("TB_CAM: %0s checks=%0d errors=%0d (CFG_ONLY)", (errors == 0) ? "PASS" : "FAIL", checks, errors);
            $finish;
        end

        // ============================================================ camera streams at 24 MHz: PCLK alive, kHz
        $display("PHASE t=%0t  %s", $time, "camera streams at 24 MHz: PCLK alive, kHz");
        set_geo(16'd320, 16'd200, 16'd40, 32'd300, 16'd4, 16'd4, 32'd20800);     // PCLK = 24.04 MHz
        dvp_en = 1'b1;
        repeat (150000) @(posedge hclk);                              // 3 ms: three full windows
        cb_rd(R_STATUS);
        check("PCLK_alive1",      cq[8], 1'b1);
        check("VSYNC_SEEN1",      cq[9], 1'b1);
        check("LED_pclk_alive",   {31'd0, cam_pclk_alive}, 32'd1);
        khz_exp = 1000000000 / (2 * g_half_ps);
        khz_lo = khz_exp - khz_exp / 50;
        khz_hi = khz_exp + khz_exp / 50;
        cb_rd(R_KHZ);
        check("PCLK_KHZ_within_2pct_24MHz", (cq >= khz_lo && cq <= khz_hi), 32'd1);
        $display("INFO PCLK_KHZ(24 MHz run) = %0d (generated %0d)", cq, khz_exp);

        // ============================================================ 84 MHz, 320x200: kHz, FRAME_CNT
        $display("PHASE t=%0t  %s", $time, "84 MHz, 320x200: kHz, FRAME_CNT");
        set_geo(16'd320, 16'd200, 16'd40, 32'd300, 16'd4, 16'd4, 32'd5950);      // PCLK = 84.03 MHz
        dvp_en = 1'b1;
        repeat (150000) @(posedge hclk);
        cb_rd(R_STATUS);  check("PCLK84_alive1", cq[8], 1'b1);
        khz_exp = 1000000000 / (2 * g_half_ps);
        khz_lo = khz_exp - khz_exp / 50;
        khz_hi = khz_exp + khz_exp / 50;
        cb_rd(R_KHZ);
        check("PCLK_KHZ_within_2pct_84MHz", (cq >= khz_lo && cq <= khz_hi), 32'd1);
        $display("INFO PCLK_KHZ(84 MHz run) = %0d (generated %0d)", cq, khz_exp);

        @(posedge cmos_vsync); repeat (100) @(posedge hclk);
        cb_rd(R_FRAME);   check("FRAME_CNT_equals_model_midframe", cq, dvp_vs_count);
        fc0 = cq; vs0 = dvp_vs_count;
        @(posedge cmos_vsync); @(posedge cmos_vsync); @(posedge cmos_vsync);
        repeat (100) @(posedge hclk);
        cb_rd(R_FRAME);   check("FRAME_CNT_plus3_frames", cq, fc0 + 3);
        check("FRAME_CNT_equals_model_later", cq, dvp_vs_count);
        check("model_vs_count_plus3", dvp_vs_count, vs0 + 3);

        // ============================================================ capture, 320x200 geometry
        $display("PHASE t=%0t  %s", $time, "capture, 320x200 geometry");
        cb_rd(R_STATUS);
        check("CAP_idle_busy0", cq[16], 1'b0);
        check("CAP_idle_done0", cq[17], 1'b0);

        // ARM at an arbitrary frame phase: the frame in progress must NOT be captured
        @(posedge cmos_vsync);
        repeat (700) @(posedge hclk);                                // ~14 us after the VSYNC rise (frame is 1.7 ms long)
        cb_wr(R_CTRL, 32'h3);
        check("ARM_write_no_error", {31'd0, cqerr}, 32'd0);
        cb_rd(R_STATUS);
        check("ARM_busy1",  cq[16], 1'b1);
        check("ARM_done0",  cq[17], 1'b0);
        cb_rd(R_CTRL);
        check("CTRL_readback_ARM_self_cleared", cq, 32'h1);
        cb_wr(R_CTRL, 32'h3);                                        // second ARM while BUSY: ignored
        check("ARM_while_busy_no_error", {31'd0, cqerr}, 32'd0);
        wait_status(17, 1, 50, 8000);
        check("CAP_done_reached", {31'd0, wok}, 32'd1);
        verify_results(320, 200, 40, 25);
        verify_window(40, 25);
        // a frame is exactly one frame: lines = 200 (a partial frame would show fewer)
        cb_rd(R_MEAS);    check("MEAS_full_frame_not_partial", cq[31:16], 32'd200);

        // the ignored ARM did not queue a second capture: nothing changes during the next two frames
        cb_rd(R_FRAME); fc0 = cq;
        @(posedge cmos_vsync); @(posedge cmos_vsync); repeat (100) @(posedge hclk);
        cb_rd(R_STATUS);
        check("NO_requeue_busy0", cq[16], 1'b0);
        check("NO_requeue_done1", cq[17], 1'b1);
        cb_rd(R_FRAME);   check("FRAME_CNT_still_runs", cq, fc0 + 2);

        // ARM clears CAP_DONE; the new capture is identical (same pattern)
        cb_wr(R_CTRL, 32'h3);
        cb_rd(R_STATUS);
        check("ARM2_busy1", cq[16], 1'b1);
        check("ARM2_done_cleared", cq[17], 1'b0);
        wait_status(17, 1, 50, 8000);
        check("CAP2_done_reached", {31'd0, wok}, 32'd1);
        verify_results(320, 200, 40, 25);

        // ============================================================ bus protocol and error cases
        $display("PHASE t=%0t  %s", $time, "bus protocol and error cases");
        cb_rd(R_ID);       check("PROTO_ID_data", cq, 32'h4341_4D31);
        // data and ready held until the next pulse
        repeat (20) @(posedge hclk);
        check("PROTO_ready_held", {31'd0, cam_ready}, 32'd1);
        check("PROTO_rdata_held", cam_rdata, 32'h4341_4D31);
        // back-to-back accesses: ready must drop in the pulse cycle of the next access (cr0 inside cb_rd)
        cb_rd(R_ID); cb_rd(R_CTRL); cb_rd(R_DIM);
        check("PROTO_b2b_last", cq, {16'd90, 16'd160});

        // reads that must ERROR
        cb_rd(16'h0024);   check("ERR_rd_0024", {31'd0, cqerr}, 32'd1);
        cb_rd(16'h0100);   check("ERR_rd_0100", {31'd0, cqerr}, 32'd1);
        cb_rd(16'h0FFC);   check("ERR_rd_0FFC", {31'd0, cqerr}, 32'd1);
        cb_rd(16'h0001);   check("ERR_rd_unaligned_0001", {31'd0, cqerr}, 32'd1);
        cb_rd(16'h1002);   check("ERR_rd_unaligned_1002", {31'd0, cqerr}, 32'd1);
        cb_rd(16'h8080);   check("ERR_rd_window_k7200", {31'd0, cqerr}, 32'd1);
        cb_rd(16'h8FFC);   check("ERR_rd_window_8FFC", {31'd0, cqerr}, 32'd1);
        cb_rd(16'h9000);   check("ERR_rd_9000", {31'd0, cqerr}, 32'd1);
        cb_rd(16'hFFFC);   check("ERR_rd_FFFC", {31'd0, cqerr}, 32'd1);
        cb_rd(16'h807C);   check("OK_rd_window_k7199_no_error", {31'd0, cqerr}, 32'd0);
        cb_rd(16'h1000);   check("OK_rd_window_k0_no_error", {31'd0, cqerr}, 32'd0);
        // writes: only CTRL is writable
        cb_wr(R_ID,     32'h1);   check("ERR_wr_ID",       {31'd0, cqerr}, 32'd1);
        cb_wr(R_STATUS, 32'h1);   check("ERR_wr_STATUS",   {31'd0, cqerr}, 32'd1);
        cb_wr(R_FRAME,  32'h1);   check("ERR_wr_FRAME",    {31'd0, cqerr}, 32'd1);
        cb_wr(R_MEAS,   32'h1);   check("ERR_wr_MEAS",     {31'd0, cqerr}, 32'd1);
        cb_wr(R_SUM,    32'h1);   check("ERR_wr_SUM",      {31'd0, cqerr}, 32'd1);
        cb_wr(R_DIM,    32'h1);   check("ERR_wr_DIM",      {31'd0, cqerr}, 32'd1);
        cb_wr(R_KHZ,    32'h1);   check("ERR_wr_KHZ",      {31'd0, cqerr}, 32'd1);
        cb_wr(R_COUNT,  32'h1);   check("ERR_wr_COUNT",    {31'd0, cqerr}, 32'd1);
        cb_wr(R_BUF,    32'h1);   check("ERR_wr_window",   {31'd0, cqerr}, 32'd1);
        cb_wr(16'h0100, 32'h1);   check("ERR_wr_unmapped", {31'd0, cqerr}, 32'd1);
        cb_wr(R_CTRL,   32'h1);   check("OK_wr_CTRL_no_error", {31'd0, cqerr}, 32'd0);
        cb_rd(R_CTRL);            check("CTRL_after_write_1", cq, 32'h1);
        check("PROTO_violations_so_far", proto_viol, 32'd0);
        // errors did not disturb the captured data
        cb_rd(R_STATUS);          check("STATUS_after_errors_done", cq[17], 1'b1);

        // ============================================================ end to end through eits_exts_ahb_slave
        $display("PHASE t=%0t  %s", $time, "end to end through eits_exts_ahb_slave");
        rd32(32'hE8020000);  check("AHB_ID", q, 32'h4341_4D31);  check("AHB_ID_err", {31'd0, qerr}, 32'd0);
        rd32(32'hE8020008);  check("AHB_STATUS_done_run", {q[17], q[16], q[3:2]}, {1'b1, 1'b0, 2'd3});
        rd32(32'hE8020010);  check("AHB_MEAS",  q, {16'd200, 16'd320});
        rd32(32'hE8020020);  check("AHB_COUNT", q, 32'd1000);
        rd32(32'hE8020014);  check("AHB_SUM",   q, exp_sum(40, 25));
        rd32(32'hE8020018);  check("AHB_DIM",   q, {16'd90, 16'd160});
        rd32(32'hE802001C);  check("AHB_KHZ_nonzero", (q > 32'd1000), 32'd1);
        rd32(32'hE8021000);  check("AHB_BUF_k0",   q, {u_dvp.pat(8, 0), u_dvp.pat(0, 0)});
        rd32(32'hE8021004);  check("AHB_BUF_k1",   q, {u_dvp.pat(24, 0), u_dvp.pat(16, 0)});
        rd32(32'hE802104C);  check("AHB_BUF_k19",  q, {u_dvp.pat(312, 0), u_dvp.pat(304, 0)});
        rd32(32'hE8021000 + 4 * 80);  check("AHB_BUF_k80_row1", q, {u_dvp.pat(8, 8), u_dvp.pat(0, 8)});
        rd32(32'hE8021000 + 4 * (24 * 80 + 19));  check("AHB_BUF_last_word", q, {u_dvp.pat(312, 192), u_dvp.pat(304, 192)});
        check("AHB_BUF_err0", {31'd0, qerr}, 32'd0);
        rd32(32'hE8020024);  check("AHB_ERR_unmapped_rd", {31'd0, qerr}, 32'd1);
        wr32(32'hE8020000, 32'd1);  check("AHB_ERR_wr_ID", {31'd0, qerr}, 32'd1);
        wr32(32'hE8021000, 32'd1);  check("AHB_ERR_wr_window", {31'd0, qerr}, 32'd1);
        rd32(32'hE8028080);  check("AHB_ERR_window_k7200", {31'd0, qerr}, 32'd1);
        rd32(32'hE8029000);  check("AHB_ERR_9000", {31'd0, qerr}, 32'd1);
        rd32(32'hE8020000);  check("AHB_ID_after_errors", q, 32'h4341_4D31);
        check("AHB_ID_after_errors_err", {31'd0, qerr}, 32'd0);
        // an ARM written through the AHB slave starts a capture
        wr32(32'hE8020004, 32'h3);  check("AHB_ARM_no_error", {31'd0, qerr}, 32'd0);
        rd32(32'hE8020008);  check("AHB_ARM_done_cleared", q[17], 1'b0);
        wait_status(17, 1, 50, 8000);
        check("AHB_ARM_capture_done", {31'd0, wok}, 32'd1);
        rd32(32'hE8020014);  check("AHB_SUM_after_ARM", q, exp_sum(40, 25));
        rd32(32'hE8020010);  check("AHB_MEAS_after_ARM", q, {16'd200, 16'd320});
        check("PROTO_violations_after_AHB", proto_viol, 32'd0);

        // ============================================================ full 1280x720 geometry (14,400 pixels)
        $display("PHASE t=%0t  %s", $time, "full 1280x720 geometry (14,400 pixels)");
        dvp_en = 1'b0;
        repeat (150000) @(posedge hclk);                              // PCLK stops: alive and kHz fall to 0
        cb_rd(R_STATUS);  check("PCLK_stopped_alive0", cq[8], 1'b0);
        cb_rd(R_KHZ);     check("PCLK_stopped_khz0", cq, 32'h0);
        check("LED_pclk_alive_stopped", {31'd0, cam_pclk_alive}, 32'd0);
        set_geo(16'd1280, 16'd720, 16'd64, 32'd2000, 16'd2, 16'd2, 32'd5950);   // 84.03 MHz
        cb_wr(R_CTRL, 32'h3);                                         // ARM first: the capture starts at the first VSYNC of the stream
        cb_rd(R_STATUS);  check("FULL_armed_busy1", cq[16], 1'b1);
        dvp_en = 1'b1;
        wait_status(17, 1, 400, 4000);
        check("FULL_done_reached", {31'd0, wok}, 32'd1);
        verify_results(1280, 720, 160, 90);
        verify_window(160, 90);
        cb_rd(R_COUNT);   check("FULL_COUNT_14400", cq, 32'd14400);
        cb_rd(16'h807C);  check("FULL_last_word_no_error", {31'd0, cqerr}, 32'd0);
        check("FULL_last_word", cq, {u_dvp.pat(1272, 712), u_dvp.pat(1264, 712)});
        cb_rd(16'h8080);  check("FULL_k7200_error", {31'd0, cqerr}, 32'd1);
        check("PROTO_violations_after_full", proto_viol, 32'd0);

        // ============================================================ window limits: x/8 < 160 and y/8 < 90
        $display("PHASE t=%0t  %s", $time, "window limits: x/8 < 160 and y/8 < 90");
        set_geo(16'd1288, 16'd16, 16'd8, 32'd64, 16'd2, 16'd2, 32'd5950);       // 1288 pixels per line, 16 lines
        cb_wr(R_CTRL, 32'h3);
        dvp_en = 1'b1;
        wait_status(17, 1, 100, 4000);
        check("LIMX_done_reached", {31'd0, wok}, 32'd1);
        verify_results(1288, 16, 160, 2);                             // columns 160.. are not stored
        verify_window(160, 2);
        set_geo(16'd16, 16'd724, 16'd8, 32'd64, 16'd2, 16'd2, 32'd5950);        // 16 pixels per line, 724 lines
        cb_wr(R_CTRL, 32'h3);
        dvp_en = 1'b1;
        wait_status(17, 1, 100, 4000);
        check("LIMY_done_reached", {31'd0, wok}, 32'd1);
        verify_results(16, 724, 2, 90);                               // rows 90.. are not stored
        verify_window(2, 90);

        // ============================================================ capture abort by RESTART; ARM outside RUN ignored
        $display("PHASE t=%0t  %s", $time, "capture abort by RESTART; ARM outside RUN ignored");
        set_geo(16'd320, 16'd200, 16'd40, 32'd300, 16'd4, 16'd4, 32'd5950);
        dvp_en = 1'b1;
        repeat (20000) @(posedge hclk);
        cb_wr(R_CTRL, 32'h3);                                         // ARM
        @(posedge cmos_vsync);                                        // the frame that is captured starts here
        repeat (15000) @(posedge hclk);                               // 0.3 ms into the 1.7 ms frame: capture running, frame not finished
        cb_rd(R_STATUS);  check("ABORT_pre_busy1", cq[16], 1'b1);
        cb_wr(R_CTRL, 32'h5);                                         // CAM_EN | RESTART
        dvp_en = 1'b0;                                                // the sensor stays silent until it is configured again
        check("RESTART_write_no_error", {31'd0, cqerr}, 32'd0);
        cb_rd(R_STATUS);
        check("RESTART_power_state_pwdn", cq[3:2], 2'd0);
        check("RESTART_busy_cleared",     cq[16], 1'b0);
        check("RESTART_cfg_done_cleared", cq[0],  1'b0);
        check("RESTART_pin_pwdn", {31'd0, cmos_pwdn},  32'd1);
        check("RESTART_pin_rst_n", {31'd0, cmos_rst_n}, 32'd0);
        cb_rd(R_CTRL);    check("RESTART_ctrl_self_cleared", cq, 32'h1);
        cb_wr(R_CTRL, 32'h3);                                         // ARM while not in RUN: ignored
        check("ARM_outside_RUN_no_error", {31'd0, cqerr}, 32'd0);
        cb_rd(R_STATUS);  check("ARM_outside_RUN_ignored", cq[16], 1'b0);
        // back in RUN, camera still silent (no PCLK)
        wait_pstate(3, 20, 1000);
        check("RUN_again_after_restart", {31'd0, wok}, 32'd1);
        repeat (110000) @(posedge hclk);                              // > 2 measurement windows without PCLK
        cb_rd(R_STATUS);
        check("RUN_again_power_state", cq[3:2], 2'd3);
        check("AFTER_abort_busy0", cq[16], 1'b0);
        check("AFTER_abort_done0", cq[17], 1'b0);
        check("AFTER_abort_no_pclk", cq[8], 1'b0);
        // ARM with no PCLK running: BUSY stays 1, the request waits for the PCLK. The PCLK-domain capture engine
        // was aborted (held in reset) by the RESTART, so the first VSYNC after the camera restarts begins a clean frame.
        cb_wr(R_CTRL, 32'h3);
        cb_rd(R_STATUS);  check("ARM_no_pclk_busy1", cq[16], 1'b1);
        repeat (3000) @(posedge hclk);
        cb_rd(R_STATUS);  check("ARM_no_pclk_still_busy", {cq[17], cq[16]}, 2'b01);
        dvp_en = 1'b1;
        wait_status(17, 1, 50, 8000);
        check("AFTER_abort_capture_done", {31'd0, wok}, 32'd1);
        verify_results(320, 200, 40, 25);                             // one clean full frame, not a stale partial one
        verify_window(40, 25);

        // ============================================================ CFG_ERROR with the NACK slave, retry
        $display("PHASE t=%0t  %s", $time, "CFG_ERROR with the NACK slave, retry");
        sccb_nack = 1'b1;                                             // the next configuration run will fail: no byte is ACKed
        cb_wr(R_CTRL, 32'h5);                                         // RESTART (also cuts the configuration that is still running)
        repeat (60) @(posedge hclk);                                  // PWDN: no SCCB traffic, counters are stable
        nb0 = sccb_n_bytes; nt0 = sccb_n_tx;
        wait_status(1, 1, 200, 3000);
        check("NACK_CFG_ERROR_seen", {31'd0, wok}, 32'd1);
        cb_rd(R_STATUS);
        check("NACK_LED_cfg_done_low", {31'd0, cam_cfg_done}, 32'd0);
        wait_status(0, 1, 500, 4000);
        check("NACK_CFG_DONE_reached", {31'd0, wok}, 32'd1);
        cb_rd(R_STATUS);
        check("NACK_DONE_and_ERROR", cq[1:0], 2'b11);
        check("NACK_still_RUN", cq[3:2], 2'd3);
        check("NACK_LED_cfg_done_low2", {31'd0, cam_cfg_done}, 32'd0);
        check("NACK_table_walked_250_tx", sccb_n_tx - nt0, 32'd250);
        check("NACK_one_byte_per_tx",     sccb_n_bytes - nb0, 32'd250);
        // retry after 50_000 cycles (SIM_FAST): back to PWDN, error / done cleared
        wait_status(3, 0, 200, 2000);                                 // wait for POWER_STATE[1] = 0 (PWDN or RESET)
        cb_rd(R_STATUS);
        check("NACK_retry_left_RUN", (cq[3:2] != 2'd3), 32'd1);
        check("NACK_retry_cfg_done_cleared", cq[0], 1'b0);
        check("NACK_retry_cfg_error_cleared", cq[1], 1'b0);

        // ============================================================ CAM_EN, xclk_ok
        $display("PHASE t=%0t  %s", $time, "CAM_EN, xclk_ok");
        sccb_nack = 1'b0;
        cb_wr(R_CTRL, 32'h0);                                         // CAM_EN = 0
        repeat (10) @(posedge hclk);
        cb_rd(R_STATUS);  check("CAM_EN0_pwdn_state", cq[3:2], 2'd0);
        check("CAM_EN0_pin_pwdn", {31'd0, cmos_pwdn}, 32'd1);
        cb_rd(R_CTRL);    check("CAM_EN0_ctrl", cq, 32'h0);
        repeat (5000) @(posedge hclk);
        cb_rd(R_STATUS);  check("CAM_EN0_stays_pwdn", cq[3:2], 2'd0);
        cb_wr(R_CTRL, 32'h3);                                         // CAM_EN = 1 again, ARM in the same write: ignored (not in RUN)
        cb_rd(R_STATUS);  check("ARM_not_in_RUN_after_enable_ignored", cq[16], 1'b0);
        wait_pstate(3, 20, 1000);
        check("CAM_EN1_RUN_again", {31'd0, wok}, 32'd1);
        xclk_ok = 1'b0;                                               // XCLK lost: sequencer drops to PWDN
        repeat (10) @(posedge hclk);
        cb_rd(R_STATUS);  check("XCLK_lost_pwdn_state", cq[3:2], 2'd0);
        xclk_ok = 1'b1;
        wait_pstate(3, 20, 1000);
        check("XCLK_back_RUN", {31'd0, wok}, 32'd1);
        check("PROTO_violations_total", proto_viol, 32'd0);

        $display("TB_CAM: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end

    initial begin
        #400_000_000;                                                 // 0.4 s of simulated time
        $display("TB_CAM: FAIL watchdog (checks=%0d errors=%0d)", checks, errors);
        $finish;
    end
endmodule
