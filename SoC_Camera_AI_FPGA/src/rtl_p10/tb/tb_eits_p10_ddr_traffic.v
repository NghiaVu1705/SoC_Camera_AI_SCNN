`timescale 1ns/1ps
// tb_eits_p10_ddr_traffic - throughput replay of one coarse-model lap plus the video load (P8-03d).
//
// Replays, against eits_p10_ddr_arb and the unmodified ddr3_native_model.v (default ready probabilities
// P_CMD = P_DATA = 200/256 and refresh, read latency forced to +LAT cycles):
//   engine reads  (client 2): 241 508 chains, 384 023 beats   (ddr_traffic_estimate.json, coarse, tensor CHW)
//   engine writes (client 3): 223 376 chains, 266 720 beats   (same file)
//   VFB display read  (client 0): 3.45 M beat/s = one 32-beat burst of single-beat commands every 928 cycles
//   VFB write         (client 1): 1.73 M beat/s = one 32-beat burst every 1 856 cycles
//   camera raw ring   (client 3, highest priority inside the client-3 stream): 1.73 M beat/s, 512-beat FIFO
// Chain lengths are 1..8 beats, generated with a fixed seed so the sums are exact; addresses are random
// beat addresses inside the 6 MiB window of the model.
// Pass: every request completes, no native-UI protocol error, the camera FIFO never exceeds 512 beats,
// no VFB burst overruns its period, and (LAT = 16) the whole lap finishes within 1 000 000 UI cycles.
// The measured numbers are printed as MEASURE lines.
module tb_eits_p10_ddr_traffic;
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst_n = 1'b0;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    integer checks = 0, errors = 0;
    task automatic check(input cond, input [8*72-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; if (errors < 30) $display("FAIL: %0s at cyc=%0d", msg, cyc); end
        end
    endtask

    localparam integer NR = 241508, BR = 384023;     // engine read chains / beats
    localparam integer NW = 223376, BW = 266720;     // engine write chains / beats
    localparam integer RD_PERIOD = 928, WR_PERIOD = 1856, CAM_PERIOD = 58;
    localparam integer BURST = 32;

    integer lat_arg;
    integer t_end = -1;
    initial begin
        if (!$value$plusargs("LAT=%d", lat_arg)) lat_arg = 16;
    end

    // ---------------------------------------------------------------- DUT and model
    reg  [4:0]    req_valid = 5'd0;
    wire [4:0]    req_ready;
    reg  [4:0]    req_write = 5'b01010;
    reg  [159:0]  req_addr = 160'd0;
    reg  [39:0]   req_beats = 40'd0, req_tag = 40'd0;
    reg  [4:0]    wdata_valid = 5'd0;
    wire [4:0]    wdata_ready;
    reg  [1279:0] wdata = 1280'd0;
    reg  [159:0]  wmask = {5{32'hFFFF_FFFF}};
    wire [4:0]    rdata_valid;
    reg  [4:0]    rdata_ready = 5'h1F;
    wire [1279:0] rdata;
    wire [4:0]    rdata_last;
    wire [39:0]   rdata_tag;
    wire [4:0]    rsp_done;
    wire [39:0]   rsp_tag;
    wire [2:0]    mi_cmd;
    wire          mi_cmd_en, mi_cmd_ready, mi_wr_data_rdy, mi_wr_data_en, mi_wr_data_end, mi_rd_data_valid, mi_rd_data_end, mi_burst;
    wire [28:0]   mi_addr;
    wire [255:0]  mi_wr_data, mi_rd_data;
    wire [31:0]   mi_wr_data_mask;
    wire [4:0]    busy, grant;
    wire [39:0]   credits;
    wire [3:0]    err;

    eits_p10_ddr_arb #(.RSP4_AW(1)) u_dut (
        .clk(clk), .rst_n(rst_n),
        .req_valid(req_valid), .req_ready(req_ready), .req_write(req_write),
        .req_addr(req_addr), .req_beats(req_beats), .req_tag(req_tag),
        .wdata_valid(wdata_valid), .wdata_ready(wdata_ready), .wdata(wdata), .wmask(wmask),
        .rdata_valid(rdata_valid), .rdata_ready(rdata_ready), .rdata(rdata),
        .rdata_last(rdata_last), .rdata_tag(rdata_tag),
        .rsp_done(rsp_done), .rsp_tag(rsp_tag),
        .mi_cmd(mi_cmd), .mi_cmd_en(mi_cmd_en), .mi_addr(mi_addr), .mi_cmd_ready(mi_cmd_ready),
        .mi_wr_data_rdy(mi_wr_data_rdy), .mi_wr_data(mi_wr_data), .mi_wr_data_en(mi_wr_data_en),
        .mi_wr_data_end(mi_wr_data_end), .mi_wr_data_mask(mi_wr_data_mask),
        .mi_rd_data(mi_rd_data), .mi_rd_data_valid(mi_rd_data_valid), .mi_rd_data_end(mi_rd_data_end),
        .mi_burst(mi_burst), .busy(busy), .grant(grant), .credits(credits), .err(err));

    ddr3_native_model #(.SEED(32'h7A11_C0DE), .P_CMD(200), .P_DATA(200), .LAT_MIN(9), .LAT_MAX(21),
                        .REF_PERIOD(780), .REF_LEN(26), .MEM_BEATS(196608)) u_model (
        .clk(clk), .rst_n(rst_n),
        .cmd(mi_cmd), .cmd_en(mi_cmd_en), .addr(mi_addr), .cmd_ready(mi_cmd_ready),
        .wr_data_rdy(mi_wr_data_rdy), .wr_data(mi_wr_data), .wr_data_en(mi_wr_data_en),
        .wr_data_end(mi_wr_data_end), .wr_data_mask(mi_wr_data_mask),
        .rd_data(mi_rd_data), .rd_data_valid(mi_rd_data_valid), .rd_data_end(mi_rd_data_end));

    // ---------------------------------------------------------------- chain tables
    reg [3:0]  rlen [0:NR-1];
    reg [3:0]  wlen [0:NW-1];
    reg [31:0] rng = 32'h2545F491;
    function automatic [31:0] nxt(input [31:0] x);
        reg [31:0] y;
        begin y = x ^ (x << 13); y = y ^ (y >> 17); y = y ^ (y << 5); nxt = y; end
    endfunction
    integer ii, extra, idx;
    task automatic build_chains;
        begin
            for (ii = 0; ii < NR; ii = ii + 1) rlen[ii] = 4'd1;
            extra = BR - NR;
            while (extra > 0) begin
                rng = nxt(rng); idx = (rng >> 3) % NR;
                if (rlen[idx] < 8) begin rlen[idx] = rlen[idx] + 4'd1; extra = extra - 1; end
            end
            for (ii = 0; ii < NW; ii = ii + 1) wlen[ii] = 4'd1;
            extra = BW - NW;
            while (extra > 0) begin
                rng = nxt(rng); idx = (rng >> 3) % NW;
                if (wlen[idx] < 8) begin wlen[idx] = wlen[idx] + 4'd1; extra = extra - 1; end
            end
        end
    endtask

    // ---------------------------------------------------------------- generators (one clocked block, NBA outputs)
    integer run = 0;
    integer t0;
    // engine read (client 2)
    integer r_next = 0, r_beats_got = 0, r_done_cnt = 0;
    reg [31:0] r_rng = 32'h1234567;
    reg [25:0] r_ad;
    // client 3: camera ring (priority) and engine write chains; tags: 3 = camera beat, 4 = engine chain
    integer w_next = 0, w_done_cnt = 0, cam_done = 0, cam_gen = 0, cam_acc = 0, cam_cnt = 0;
    integer cam_pending = 0, cam_fifo_max = 0;
    reg [31:0] w_rng = 32'h89ABCDE;
    reg        w_is_cam = 1'b0;
    // VFB display read (client 0)
    integer v_rd_left = 0, v_rd_t = 0, v_rd_cnt = 0, v_rd_got = 0, v_rd_overrun = 0, v_rd_lat_max = 0;
    integer v_rd_q_t [0:255];
    integer v_rd_q_h = 0, v_rd_q_w = 0;
    reg [25:0] v_rd_ad = 26'd0;
    // VFB write (client 1)
    integer v_wr_left = 0, v_wr_t = 0, v_wr_cnt = 0, v_wr_done = 0, v_wr_overrun = 0;
    reg [25:0] v_wr_ad = 26'h08000;
    integer n_cmd_acc = 0;
    always @(posedge clk) if (rst_n && mi_cmd_en && mi_cmd_ready) n_cmd_acc = n_cmd_acc + 1;
    // depth probes (hierarchical reads of DUT internals, for the report only)
    integer max_rq = 0, max_used0 = 0, max_used2 = 0, max_cq = 0, max_dq = 0;
    always @(posedge clk) if (rst_n && run) begin
        if (u_dut.rq_level > max_rq) max_rq = u_dut.rq_level;
        if (u_dut.used0 > max_used0) max_used0 = u_dut.used0;
        if (u_dut.used2 > max_used2) max_used2 = u_dut.used2;
        if (u_dut.cq_level > max_cq) max_cq = u_dut.cq_level;
        if (u_dut.dq_cnt > max_dq) max_dq = u_dut.dq_cnt;
    end

    integer rd_chain_len, wr_chain_len;
    reg slot_free;
    always @(posedge clk) begin : gen
        if (!rst_n || !run) begin
            req_valid <= 5'd0; wdata_valid <= 5'd0;
        end else begin
            // ================= engine read chains (client 2)
            slot_free = !req_valid[2] || req_ready[2];
            if (slot_free && r_next < NR) begin
                r_rng = nxt(r_rng); rd_chain_len = rlen[r_next];
                r_ad = 26'h10000 + ((r_rng >> 4) % 26'h0E000);
                req_valid[2] <= 1'b1; req_addr[2*32 +: 32] <= {r_ad, 5'd0}; req_beats[2*8 +: 8] <= rd_chain_len[7:0];
                req_tag[2*8 +: 8] <= 8'd2;
                r_next = r_next + 1;
            end else if (slot_free) begin
                req_valid[2] <= 1'b0;
            end
            if (rdata_valid[2]) r_beats_got = r_beats_got + 1;
            if (rsp_done[2]) r_done_cnt = r_done_cnt + 1;

            // ================= client 3: camera ring beats first, then engine write chains
            cam_cnt = cam_cnt + 1;
            if (cam_cnt >= CAM_PERIOD) begin cam_cnt = 0; cam_gen = cam_gen + 1; cam_pending = cam_pending + 1; end
            if (cam_pending > cam_fifo_max) cam_fifo_max = cam_pending;
            if (req_valid[3] && req_ready[3] && w_is_cam) begin cam_acc = cam_acc + 1; cam_pending = cam_pending - 1; end
            if (rsp_done[3]) begin
                if (rsp_tag[3*8 +: 8] == 8'd3) cam_done = cam_done + 1; else w_done_cnt = w_done_cnt + 1;
            end
            slot_free = !req_valid[3] || req_ready[3];
            if (slot_free) begin
                if (cam_pending > 0) begin                       // not yet accepted camera beats (the one just accepted is already removed)
                    req_valid[3] <= 1'b1; w_is_cam = 1'b1;
                    req_addr[3*32 +: 32] <= {26'h2A000 + (cam_acc % 26'h2000), 5'd0}; req_beats[3*8 +: 8] <= 8'd1; req_tag[3*8 +: 8] <= 8'd3;
                end else if (w_next < NW) begin
                    w_rng = nxt(w_rng); wr_chain_len = wlen[w_next];
                    req_valid[3] <= 1'b1; w_is_cam = 1'b0;
                    req_addr[3*32 +: 32] <= {26'h20000 + ((w_rng >> 4) % 26'h08000), 5'd0}; req_beats[3*8 +: 8] <= wr_chain_len[7:0]; req_tag[3*8 +: 8] <= 8'd4;
                    w_next = w_next + 1;
                end else begin
                    req_valid[3] <= 1'b0;
                end
            end
            wdata_valid[3] <= 1'b1;                                // the producer always has a beat (not the limit here)
            wdata[3*256 +: 256] <= {8{cyc[31:0]}};

            // ================= VFB display read (client 0): a burst of 32 single-beat commands every RD_PERIOD
            if (v_rd_t == 0) begin
                if (v_rd_left != 0) v_rd_overrun = v_rd_overrun + 1;          // previous burst not even issued in time
                v_rd_left = BURST;
            end
            v_rd_t = (v_rd_t + 1) % RD_PERIOD;
            if (req_valid[0] && req_ready[0]) begin
                v_rd_cnt = v_rd_cnt + 1;
                v_rd_q_t[v_rd_q_w % 256] = cyc; v_rd_q_w = v_rd_q_w + 1;
            end
            if (v_rd_left > 0 && (!req_valid[0] || req_ready[0])) begin
                req_valid[0] <= 1'b1; req_addr[0*32 +: 32] <= {v_rd_ad, 5'd0}; req_beats[0*8 +: 8] <= 8'd1;
                v_rd_ad = (v_rd_ad + 26'd1) & 26'h01FFF; v_rd_left = v_rd_left - 1;
            end else if (!req_valid[0] || req_ready[0]) begin
                req_valid[0] <= 1'b0;
            end
            if (rdata_valid[0]) begin
                v_rd_got = v_rd_got + 1;
                if ((cyc - v_rd_q_t[v_rd_q_h % 256]) > v_rd_lat_max) v_rd_lat_max = cyc - v_rd_q_t[v_rd_q_h % 256];
                v_rd_q_h = v_rd_q_h + 1;
            end

            // ================= VFB camera write (client 1): a burst of 32 single-beat writes every WR_PERIOD
            if (v_wr_t == 0) begin
                if (v_wr_left != 0) v_wr_overrun = v_wr_overrun + 1;
                v_wr_left = BURST;
            end
            v_wr_t = (v_wr_t + 1) % WR_PERIOD;
            if (req_valid[1] && req_ready[1]) v_wr_cnt = v_wr_cnt + 1;
            if (rsp_done[1]) v_wr_done = v_wr_done + 1;
            if (v_wr_left > 0 && (!req_valid[1] || req_ready[1])) begin
                req_valid[1] <= 1'b1; req_addr[1*32 +: 32] <= {v_wr_ad, 5'd0}; req_beats[1*8 +: 8] <= 8'd1;
                v_wr_ad = 26'h08000 + ((v_wr_ad + 26'd1) & 26'h01FFF); v_wr_left = v_wr_left - 1;
            end else if (!req_valid[1] || req_ready[1]) begin
                req_valid[1] <= 1'b0;
            end
            wdata_valid[1] <= 1'b1; wdata[1*256 +: 256] <= {8{cyc[31:0] ^ 32'h5555}};
        end
    end

    // ---------------------------------------------------------------- sequence
    initial begin
        build_chains;
        #1;
        repeat (8) @(posedge clk);
        u_model.lat_min = lat_arg; u_model.lat_max = lat_arg;                  // read latency forced to +LAT (the model clamps to >= 1)
        rst_n = 1'b1;
        repeat (20) @(posedge clk);
        t0 = cyc; run = 1;
        while ((r_done_cnt < NR || w_done_cnt < NW) && (cyc - t0) < 3000000) @(posedge clk);
        t_end = cyc - t0;
        run = 0;
        repeat (200) @(posedge clk);
        $display("MEASURE traffic LAT=%0d: coarse lap (%0d read beats / %0d write beats) + video load finished in %0d UI cycles (%0d.%03d ms at 100 MHz)",
                 lat_arg, BR, BW, t_end, t_end / 100000, (t_end % 100000) / 100);
        $display("MEASURE   commands accepted by the IP: %0d in %0d cycles = %0d.%02d per cycle (default IP model: ready probability 200/256 and refresh => about 0.75)",
                 n_cmd_acc, t_end, n_cmd_acc / t_end, ((n_cmd_acc * 100) / t_end) % 100);
        $display("MEASURE   engine reads: %0d chains / %0d beats; writes: %0d chains; camera beats: %0d accepted, %0d done, FIFO max %0d of 512; VFB read beats %0d (worst latency %0d cycles), VFB write beats %0d",
                 r_done_cnt, r_beats_got, w_done_cnt, cam_acc, cam_done, cam_fifo_max, v_rd_got, v_rd_lat_max, v_wr_cnt);
        $display("MEASURE   outstanding depth: reads in flight at the IP (route queue) max %0d of 64; client-2 response slots in use max %0d of 32; VFB reads in flight max %0d; command queue max %0d of 4; write data queue max %0d of 4",
                 max_rq, max_used2, max_used0, max_cq, max_dq);
        check(r_done_cnt == NR && r_beats_got == BR, "all engine read chains and beats returned");
        check(w_done_cnt == NW, "all engine write chains completed");
        check(cam_fifo_max <= 512, "camera ring FIFO never exceeds 512 beats");
        check(v_rd_overrun == 0 && v_wr_overrun == 0, "VFB bursts are issued within their period");
        check(u_model.n_bad_cmd == 0 && u_model.n_oob == 0 && u_model.n_misal == 0 && u_model.n_end_bad == 0 &&
              u_model.n_wc_over == 0 && u_model.n_wd_over == 0, "native model protocol counters clean");
        check(err === 4'd0, "arbiter sticky flags clean");
        check(t_end <= 1000000, "coarse lap + video load within 1 000 000 UI cycles");
        $display("TB_P10_TRAFFIC: %0s checks=%0d errors=%0d (LAT=%0d, %0d cycles)", (errors == 0) ? "PASS" : "FAIL", checks, errors, lat_arg, t_end);
        $finish;
    end
    initial begin
        #40_000_000_000;
        $display("TB_P10_TRAFFIC: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $finish;
    end
endmodule
