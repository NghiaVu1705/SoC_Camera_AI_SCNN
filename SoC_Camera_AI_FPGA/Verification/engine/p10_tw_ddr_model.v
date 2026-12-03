// p10_tw_ddr_model.v - own engine-master WRITE model for the independent testbenches of the P10 tensor writer and
// head writer (contract S7.1 "engine-master DDR model"; block TW, tb_p10_tensor_writer.v / tb_p10_head_writer.v).
//
// Written from the Phase-12 contract S2.1, S2.2, S2.7 and S3.4/S3.5 only (no DUT source).  It plays the role of
// eits_p10_ddr_mux + SoC glue as seen by ONE write source (W0 tensor writer or W1 head writer):
//   wq_valid/wq_ready/wq_addr/wq_data/wq_mask/wq_last   request channel: a request is 1..16 beats at consecutive 32 B
//                      addresses, wq_last marks its last beat, wq_mask is a BYTE ENABLE (1 = byte is written: the
//                      arbiter wmask convention of contract S2.1/R6; the model never inverts it); no 4 KiB rule
//   wr_done/wr_err     one done pulse per REQUEST, strictly in request order; wr_err accompanies the done pulse of a
//                      failing request (k_err_mode 0) or is pulsed alone, without a done pulse (k_err_mode 1)
// Memory semantic: the bytes of a request become VISIBLE when its done pulse is generated (S2.1: rsp_done means the
// data was accepted by the DDR IP; the engine relies on visibility only after the ack) - a DUT that reports done or
// commits before the last ack therefore shows up as a missing byte in the image.
// Timing knobs (the testbench writes them hierarchically):
//   k_rdy_pct (0..256, 256 = ready always), k_lat_min/k_lat_max (cycles from the request handshake edge to the done
//   pulse being visible: 0 = the cycle right after the handshake), k_hold (ready held low), k_stop_acks (stop
//   acknowledging once this many requests were acked; -1 never), k_err_beat (0-based beat index since clr_beats: the
//   request that contains this beat fails; -1 none), k_err_mode, k_req1 (1 = every beat must carry wq_last = 1: one
//   request per beat, tensor port)
// Sniffer (the DUT is the one being checked; every hit increments s_viol and prints one line):
//   alignment (addr[4:0] = 0), address window, X on valid/last/addr/mask and on the DATA BYTES THAT ARE ENABLED,
//   last-beat position (k_req1, request <= 16 beats, consecutive addresses inside a request), empty mask,
//   valid dropped or payload changed while ready was low, more than MAXOUT unacknowledged requests (S2.7 glue FIFO),
//   a write byte covered twice since the last clear_marks (TRACK = 1: tensor window, every byte exactly once)
// A reset (rst_n low) flushes every queued request: it models the ddr_mux orphaning outstanding writes on a dp reset
// (S1.3), so the writer never sees a stale done pulse after a reset.
`timescale 1ns/1ps
module p10_tw_ddr_model #(
    parameter [31:0]  MEM_BASE  = 32'h1000_0000,
    parameter integer MEM_BEATS = 65536,          // 2 MiB window
    parameter integer MAXOUT    = 32,
    parameter integer TRACK     = 1,
    parameter [31:0]  SEED      = 32'h2545F491,
    parameter         NAME      = "W"
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         wq_valid,
    output reg          wq_ready,
    input  wire [31:0]  wq_addr,
    input  wire [255:0] wq_data,
    input  wire [31:0]  wq_mask,
    input  wire         wq_last,
    input  wire         dut_fault,         // the source's fault output: a faulted source may retract a pending request
    output reg          wr_done,
    output reg          wr_err
);
    // ------------------------------------------------------------------ memory
    reg [255:0] mem   [0:MEM_BEATS-1];
    reg [31:0]  wmark [0:MEM_BEATS-1];            // bytes written since clear_marks (TRACK = 1)

    // ------------------------------------------------------------------ knobs
    integer k_rdy_pct;
    integer k_lat_min;
    integer k_lat_max;
    reg     k_hold;
    integer k_stop_acks;
    integer k_err_beat;
    integer k_err_mode;
    reg     k_req1;
    reg     k_print;                              // print violations

    // ------------------------------------------------------------------ statistics (testbench reads them)
    integer cyc;
    integer s_req, s_beats, s_acks, s_viol, s_viol_tot, s_double, s_zmask, s_maxout, b_idx, req_first_b;
    integer s_wbytes;                              // enabled bytes of all ACKed beats since clr_stats
    integer s_last_ack_cyc, s_last_acc_cyc, s_first_unacked_cyc;
    integer outst;                                // accepted requests not yet acknowledged
    integer nq_beats;                             // beats queued
    reg [31:0] s_last_addr;

    // ------------------------------------------------------------------ queues
    localparam integer BQ = 4096;
    localparam integer RQ = 1024;
    reg [31:0]  bq_addr [0:BQ-1];
    reg [255:0] bq_data [0:BQ-1];
    reg [31:0]  bq_mask [0:BQ-1];
    integer     bq_wr, bq_rd;
    integer     rq_nb  [0:RQ-1];
    integer     rq_due [0:RQ-1];
    reg         rq_err [0:RQ-1];
    integer     rq_wr, rq_rd;
    integer     cur_beats;                        // beats of the request being collected
    reg [31:0]  cur_next;
    integer     prev_due;

    reg [31:0]  rs;
    reg         p_stall;                          // valid && !ready in the previous cycle
    reg [31:0]  p_addr, p_mask;
    reg [255:0] p_data;
    reg         p_last;
    integer     nprint;

    function [31:0] nxt(input [31:0] x);
        reg [31:0] y;
        begin
            y = x;
            y = y ^ (y << 13);
            y = y ^ (y >> 17);
            y = y ^ (y << 5);
            nxt = y;
        end
    endfunction

    function [255:0] bm(input [31:0] m);
        begin
            bm = {{8{m[31]}}, {8{m[30]}}, {8{m[29]}}, {8{m[28]}}, {8{m[27]}}, {8{m[26]}}, {8{m[25]}}, {8{m[24]}},
                  {8{m[23]}}, {8{m[22]}}, {8{m[21]}}, {8{m[20]}}, {8{m[19]}}, {8{m[18]}}, {8{m[17]}}, {8{m[16]}},
                  {8{m[15]}}, {8{m[14]}}, {8{m[13]}}, {8{m[12]}}, {8{m[11]}}, {8{m[10]}}, {8{m[9]}},  {8{m[8]}},
                  {8{m[7]}},  {8{m[6]}},  {8{m[5]}},  {8{m[4]}},  {8{m[3]}},  {8{m[2]}},  {8{m[1]}},  {8{m[0]}}};
        end
    endfunction

    task viol(input [8*72-1:0] what);
        begin
            s_viol = s_viol + 1;
            s_viol_tot = s_viol_tot + 1;
            if (k_print && nprint < 40) begin
                nprint = nprint + 1;
                $display("DDR(%0s): VIOLATION %0s (t=%0t addr=%h mask=%h)", NAME, what, $time, wq_addr, wq_mask);
            end
        end
    endtask

    task clr_beats;
        begin
            b_idx = 0; req_first_b = 0;
        end
    endtask

    task clr_stats;
        begin
            s_req = 0; s_beats = 0; s_acks = 0; s_viol = 0; s_double = 0; s_zmask = 0; s_maxout = 0; s_wbytes = 0;
            nprint = 0;
        end
    endtask

    task clear_marks(input integer first, input integer last);
        integer i;
        begin
            for (i = first; i <= last; i = i + 1) wmark[i] = 32'h0;
        end
    endtask

    task fill(input integer first, input integer last, input [255:0] v);
        integer i;
        begin
            for (i = first; i <= last; i = i + 1) mem[i] = v;
        end
    endtask

    integer i0;
    initial begin
        k_rdy_pct = 256; k_lat_min = 0; k_lat_max = 0; k_hold = 0; k_stop_acks = -1; k_err_beat = -1;
        k_err_mode = 0; k_req1 = 1; k_print = 1;
        cyc = 0; outst = 0; nq_beats = 0; s_last_ack_cyc = 0; s_last_acc_cyc = 0; s_first_unacked_cyc = 0;
        s_last_addr = 32'h0;
        bq_wr = 0; bq_rd = 0; rq_wr = 0; rq_rd = 0; cur_beats = 0; cur_next = 32'h0; prev_due = 0;
        rs = SEED; p_stall = 0; p_addr = 0; p_mask = 0; p_data = 0; p_last = 0; nprint = 0;
        s_viol_tot = 0; b_idx = 0; req_first_b = 0;
        clr_stats;
        wq_ready = 0; wr_done = 0; wr_err = 0;
        for (i0 = 0; i0 < MEM_BEATS; i0 = i0 + 1) begin mem[i0] = 256'h0; wmark[i0] = 32'h0; end
    end

    // ------------------------------------------------------------------ the clocked model
    integer idx, nb, b, j, lat;
    reg [31:0] ba;
    reg        ack_now;
    always @(posedge clk) begin
        cyc = cyc + 1;
        rs = nxt(rs);
        if (!rst_n) begin
            bq_wr = 0; bq_rd = 0; rq_wr = 0; rq_rd = 0; cur_beats = 0; outst = 0; nq_beats = 0; prev_due = 0;
            p_stall = 0;
            wr_done <= 1'b0;
            wr_err  <= 1'b0;
            wq_ready <= 1'b0;
        end else begin
            // ---------------- sniff the request channel (values of the cycle that ends at this edge)
            if ((^{wq_valid, wq_last}) === 1'bx) viol("X on wq_valid/wq_last");
            if (p_stall && wq_valid !== 1'b1 && dut_fault !== 1'b1) viol("wq_valid dropped before ready");
            else if (p_stall && wq_valid === 1'b1 && (wq_addr !== p_addr || wq_mask !== p_mask || wq_last !== p_last ||
                                 (wq_data & bm(wq_mask)) !== (p_data & bm(p_mask))))
                viol("request payload changed while ready was low");
            p_stall = (wq_valid === 1'b1) && !wq_ready;
            p_addr = wq_addr; p_mask = wq_mask; p_data = wq_data; p_last = wq_last;
            // ---------------- accept
            if (wq_valid === 1'b1 && wq_ready) begin
                if ((^{wq_addr, wq_mask}) === 1'bx) viol("X on wq_addr/wq_mask");
                if (wq_addr[4:0] !== 5'd0) viol("address not 32 B aligned");
                if (wq_addr < MEM_BASE || wq_addr >= MEM_BASE + 32 * MEM_BEATS) viol("address outside the window");
                if (wq_mask === 32'h0) begin s_zmask = s_zmask + 1; viol("empty byte mask (extra beat)"); end
                if (k_req1 && wq_last !== 1'b1) viol("wq_last = 0 on a one-beat-request port");
                if (cur_beats > 0 && wq_addr !== cur_next) viol("beats of one request not at consecutive addresses");
                if (cur_beats >= 16) viol("request longer than 16 beats");
                if ((^(wq_data & bm(wq_mask))) === 1'bx) viol("X in an enabled data byte");
                bq_addr[bq_wr % BQ] = wq_addr;
                bq_data[bq_wr % BQ] = wq_data;
                bq_mask[bq_wr % BQ] = wq_mask;
                if (cur_beats == 0) req_first_b = b_idx;
                b_idx = b_idx + 1;
                bq_wr = bq_wr + 1;
                nq_beats = nq_beats + 1;
                s_beats = s_beats + 1;
                s_last_addr = wq_addr;
                s_last_acc_cyc = cyc;
                cur_beats = cur_beats + 1;
                cur_next = wq_addr + 32;
                if (wq_last === 1'b1) begin
                    if (outst == 0) s_first_unacked_cyc = cyc;
                    outst = outst + 1;
                    if (outst > MAXOUT) viol("more than MAXOUT unacknowledged requests");
                    if (outst > s_maxout) s_maxout = outst;
                    lat = k_lat_min;
                    if (k_lat_max > k_lat_min) lat = k_lat_min + (rs[23:8] % (k_lat_max - k_lat_min + 1));
                    rq_nb[rq_wr % RQ] = cur_beats;
                    rq_due[rq_wr % RQ] = (cyc + lat > prev_due) ? cyc + lat : prev_due;
                    prev_due = rq_due[rq_wr % RQ];
                    rq_err[rq_wr % RQ] = (k_err_beat >= 0) && (k_err_beat >= req_first_b) && (k_err_beat < b_idx);
                    rq_wr = rq_wr + 1;
                    s_req = s_req + 1;
                    cur_beats = 0;
                end
            end
            // ---------------- acknowledge (visible in the next cycle)
            wr_done <= 1'b0;
            wr_err  <= 1'b0;
            if (rq_wr != rq_rd && !(k_stop_acks >= 0 && s_acks >= k_stop_acks) && rq_due[rq_rd % RQ] <= cyc) begin
                nb = rq_nb[rq_rd % RQ];
                for (j = 0; j < nb; j = j + 1) begin
                    ba  = bq_addr[bq_rd % BQ];
                    idx = (ba - MEM_BASE) >> 5;
                    if (idx >= 0 && idx < MEM_BEATS) begin
                        mem[idx] = (mem[idx] & ~bm(bq_mask[bq_rd % BQ])) | (bq_data[bq_rd % BQ] & bm(bq_mask[bq_rd % BQ]));
                        s_wbytes = s_wbytes + $countones(bq_mask[bq_rd % BQ]);
                        if (TRACK != 0) begin
                            if ((wmark[idx] & bq_mask[bq_rd % BQ]) !== 32'h0) s_double = s_double + 1;
                            wmark[idx] = wmark[idx] | bq_mask[bq_rd % BQ];
                        end
                    end
                    bq_rd = bq_rd + 1;
                    nq_beats = nq_beats - 1;
                end
                if (rq_err[rq_rd % RQ] && k_err_mode == 1) begin
                    wr_err <= 1'b1;                    // error pulse without a done pulse
                end else begin
                    wr_done <= 1'b1;
                    wr_err  <= rq_err[rq_rd % RQ];
                end
                rq_rd = rq_rd + 1;
                outst = outst - 1;
                s_acks = s_acks + 1;
                s_last_ack_cyc = cyc;
                if (outst > 0) s_first_unacked_cyc = cyc;
            end
            // ---------------- next ready (registered)
            wq_ready <= !k_hold && (k_rdy_pct >= 256 || (rs[31:24] < k_rdy_pct));
        end
    end
endmodule
