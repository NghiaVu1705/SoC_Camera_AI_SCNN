// p10_wl_ddr_model.v - own engine-master DDR model for the independent testbench of the P10 weight
// loader (contract S7.1 "engine-master DDR model"; BLOCK WL, tb_p10_weight_loader.v).
//
// Written from the Phase-12 contract S2.1-S2.3 and S3.1 only (no DUT source).  It plays the role of
// eits_p10_ddr_mux + SoC glue as seen by ONE read requester (R1: rq_*/rd_*):
//   rq_valid/rq_ready/rq_addr/rq_beats   request channel (1..16 beats of 32 B at consecutive byte
//                                        addresses, 32 B aligned, NO 4 KiB rule: every request is accepted)
//   rd_valid/rd_ready/rd_data/rd_last/rd_error   return channel, beats IN REQUEST ORDER, a beat is
//                                        transferred when rd_valid && rd_ready; payload is stable while
//                                        rd_valid && !rd_ready; with k_junk the shared bus carries random
//                                        junk (also rd_last / rd_error) while rd_valid = 0, as the beats of
//                                        another requester would
// Timing knobs (the testbench writes them hierarchically):
//   random request-ready (k_rq_pct/256), random first-beat latency k_lat_min..k_lat_max (cycles from the
//   request handshake edge to the sample edge of its first beat; 1 = the very next cycle), random gaps
//   between beats, freeze (k_hold), stop forever after N presented beats (k_stop_after), one long silence
//   at beat N (k_slow_at/k_slow_len), per-request error injection (rd_error with the beats of a failing
//   request), rd_last violations (early last / missing last).
// Sniffer (the DUT is the one being checked): alignment, beats 1..16, request inside the memory window, X on
// the request channel; counters for the coverage report.  A flush (rst_n low) drops every queued request and
// beat: it models the ddr_mux orphaning outstanding reads on a dp reset / abort (S1.3), so the loader never
// sees stale beats after a reset.
// Memory: MEM_BEATS x 256 bit starting at MEM_BASE; reads outside return a poison pattern and count a violation.
`timescale 1ns/1ps
module p10_wl_ddr_model #(
    parameter [31:0]  MEM_BASE  = 32'h1020_0000,
    parameter integer MEM_BEATS = 16384,           // 512 KiB window
    parameter integer MAXQ      = 8,               // S2.3: R1 outstanding-request cap
    parameter [31:0]  SEED      = 32'h1D872B41
) (
    input  wire         clk,
    input  wire         rst_n,             // low = flush
    input  wire         rq_valid,
    output reg          rq_ready,
    input  wire [31:0]  rq_addr,
    input  wire [7:0]   rq_beats,
    output reg          rd_valid,
    input  wire         rd_ready,
    output reg  [255:0] rd_data,
    output reg          rd_last,
    output reg          rd_error
);
    // ------------------------------------------------------------------ memory
    reg [255:0] mem [0:MEM_BEATS-1];

    // ------------------------------------------------------------------ knobs (testbench writes them)
    integer k_rq_pct;          // request-ready probability in 1/256 (256 = always)
    integer k_lat_min;         // request handshake -> first beat sample edge (cycles, >= 1)
    integer k_lat_max;
    integer k_gap_pct;         // probability (1/256) that a gap follows a transferred beat
    integer k_gap_max;         // gap length 1..k_gap_max
    reg     k_junk;            // junk on the shared bus while rd_valid = 0
    reg     k_hold;            // freeze: no NEW beat is presented
    reg     k_rq_hold;         // freeze: rq_ready held low
    integer k_stop_after;      // stop presenting beats once this many were presented (-1 never)
    integer k_slow_at;         // when this many beats were presented insert k_slow_len idle cycles (-1 never)
    integer k_slow_len;
    integer k_err_req;         // request index (0-based since clr) whose beats fail; -1 none
    integer k_err_beat;        // first failing beat inside that request
    integer k_err_mode;        // 0 only that beat, 1 that beat through the end of the request, 2 whole request
    integer k_lv_req;          // request index with an rd_last violation; -1 none
    integer k_lv_beat;         // beat index (early last) of that request
    integer k_lv_mode;         // 1 early rd_last at k_lv_beat, 2 final beat of the request without rd_last

    // ------------------------------------------------------------------ statistics (testbench reads them)
    integer s_req;             // requests accepted
    integer s_beats;           // beats transferred
    integer s_maxq;            // max requests queued
    integer s_cross;           // accepted requests that cross a 4 KiB boundary
    integer s_viol;            // sniffer violations (cleared by clr)
    integer s_viol_tot;        // sniffer violations since time 0 (never cleared)
    integer s_pres;            // beats presented (first time) since clr
    integer s_idx;             // request index of the next accepted request (since clr)

    // ------------------------------------------------------------------ internals
    reg [31:0] rs;
    integer    ecnt;
    integer    q_n, q_h;
    reg [31:0] q_addr [0:MAXQ-1];
    reg [7:0]  q_beats [0:MAXQ-1];
    integer    q_rt   [0:MAXQ-1];
    integer    q_idx  [0:MAXQ-1];
    integer    cur_beat;
    integer    gap_cnt;
    integer    slow_cnt;
    reg        slow_done;
    reg        xfer;
    reg        acc;
    integer    off, tl, hd, nq;
    reg        lastf, errf;

    function [31:0] xs32;
        input [31:0] s;
        reg [31:0] x;
        begin
            x = s;
            x = x ^ (x << 13);
            x = x ^ (x >> 17);
            x = x ^ (x << 5);
            xs32 = x;
        end
    endfunction

    task clr;
        begin
            s_req = 0; s_beats = 0; s_maxq = 0; s_cross = 0; s_viol = 0; s_pres = 0; s_idx = 0;
            slow_done = 1'b0;
        end
    endtask

    initial begin : init
        integer i;
        for (i = 0; i < MEM_BEATS; i = i + 1)
            mem[i] = {8{32'hA5C3_5A3C}} ^ {8{i[31:0]}};     // poison: never equals real data
        k_rq_pct = 256; k_lat_min = 1; k_lat_max = 1; k_gap_pct = 0; k_gap_max = 1;
        k_junk = 1'b0; k_hold = 1'b0; k_rq_hold = 1'b0; k_stop_after = -1;
        k_slow_at = -1; k_slow_len = 0; k_err_req = -1; k_err_beat = 0; k_err_mode = 0;
        k_lv_req = -1; k_lv_beat = 0; k_lv_mode = 0;
        s_viol_tot = 0;
        rs = SEED; ecnt = 0; q_n = 0; q_h = 0; cur_beat = 0; gap_cnt = 0; slow_cnt = 0;
        rq_ready = 1'b0; rd_valid = 1'b0; rd_data = 256'd0; rd_last = 1'b0; rd_error = 1'b0;
        clr;
    end

    always @(posedge clk) begin : model
        integer lat, i;
        reg [255:0] junk;
        ecnt = ecnt + 1;
        if (!rst_n) begin
            q_n = 0; q_h = 0; cur_beat = 0; gap_cnt = 0; slow_cnt = 0;
            rq_ready <= 1'b0;
            rd_valid <= 1'b0; rd_data <= 256'd0; rd_last <= 1'b0; rd_error <= 1'b0;
        end else begin
            // (a) gap / silence timers
            if (gap_cnt > 0) gap_cnt = gap_cnt - 1;
            if (slow_cnt > 0) slow_cnt = slow_cnt - 1;
            // (b) the beat presented in the previous cycle: transferred this edge?
            xfer = rd_valid && rd_ready;
            if (xfer) begin
                s_beats = s_beats + 1;
                cur_beat = cur_beat + 1;
                if (cur_beat == q_beats[q_h]) begin
                    q_h = (q_h + 1) % MAXQ;
                    q_n = q_n - 1;
                    cur_beat = 0;
                end
                rs = xs32(rs);
                if (k_gap_pct > 0 && (rs[7:0] < k_gap_pct)) begin
                    rs = xs32(rs);
                    gap_cnt = 1 + (rs[15:0] % ((k_gap_max < 1) ? 1 : k_gap_max));
                end
            end
            // (c) a request accepted at this edge
            acc = rq_valid && rq_ready;
            if (acc) begin
                // sniffer
                if (^rq_addr === 1'bx || ^rq_beats === 1'bx) begin
                    s_viol = s_viol + 1; s_viol_tot = s_viol_tot + 1; $display("DDR: VIOLATION X on request channel @%0t", $time);
                end else begin
                    if (rq_addr[4:0] != 5'd0) begin
                        s_viol = s_viol + 1; s_viol_tot = s_viol_tot + 1; $display("DDR: VIOLATION unaligned request addr %08h @%0t", rq_addr, $time);
                    end
                    if (rq_beats == 8'd0 || rq_beats > 8'd16) begin
                        s_viol = s_viol + 1; s_viol_tot = s_viol_tot + 1; $display("DDR: VIOLATION request beats %0d @%0t", rq_beats, $time);
                    end
                    if (rq_addr < MEM_BASE || (rq_addr - MEM_BASE) + {24'd0, rq_beats} * 32 > MEM_BEATS * 32) begin
                        s_viol = s_viol + 1; s_viol_tot = s_viol_tot + 1; $display("DDR: VIOLATION request outside window addr %08h beats %0d @%0t",
                                                      rq_addr, rq_beats, $time);
                    end
                    if (rq_addr[31:12] != ((rq_addr + {24'd0, rq_beats} * 32 - 1) >> 12)) s_cross = s_cross + 1;
                end
                tl = (q_h + q_n) % MAXQ;
                rs = xs32(rs);
                lat = k_lat_min;
                if (k_lat_max > k_lat_min) lat = k_lat_min + (rs[23:8] % (k_lat_max - k_lat_min + 1));
                if (lat < 1) lat = 1;
                q_addr[tl] = rq_addr;
                q_beats[tl] = rq_beats;
                q_rt[tl] = ecnt + lat;
                q_idx[tl] = s_idx;
                s_idx = s_idx + 1;
                s_req = s_req + 1;
                q_n = q_n + 1;
                if (q_n > s_maxq) s_maxq = q_n;
            end
            // (d) choose the next beat (sampled by the requester at the next edge)
            if (!rd_valid || xfer) begin
                if (slow_cnt == 0 && !slow_done && k_slow_at >= 0 && s_pres == k_slow_at && q_n > 0) begin
                    slow_done = 1'b1;
                    slow_cnt = k_slow_len;
                end
                if (q_n > 0 && (ecnt + 1) >= q_rt[q_h] && gap_cnt == 0 && slow_cnt == 0 && !k_hold &&
                    !(k_stop_after >= 0 && s_pres >= k_stop_after)) begin
                    hd = q_h;
                    off = q_addr[hd] - MEM_BASE + 32 * cur_beat;
                    if (off >= 0 && off < MEM_BEATS * 32) rd_data <= mem[off / 32];
                    else begin
                        rd_data <= {8{32'hDEAD_BEEF}};
                        s_viol = s_viol + 1; s_viol_tot = s_viol_tot + 1; $display("DDR: VIOLATION read beat outside window @%0t", $time);
                    end
                    lastf = (cur_beat == q_beats[hd] - 1);
                    if (k_lv_mode == 1 && q_idx[hd] == k_lv_req && cur_beat == k_lv_beat && !lastf) lastf = 1'b1;
                    if (k_lv_mode == 2 && q_idx[hd] == k_lv_req && (cur_beat == q_beats[hd] - 1)) lastf = 1'b0;
                    errf = 1'b0;
                    if (k_err_req >= 0 && q_idx[hd] == k_err_req) begin
                        if (k_err_mode == 0 && cur_beat == k_err_beat) errf = 1'b1;
                        if (k_err_mode == 1 && cur_beat >= k_err_beat) errf = 1'b1;
                        if (k_err_mode == 2) errf = 1'b1;
                    end
                    rd_last <= lastf;
                    rd_error <= errf;
                    rd_valid <= 1'b1;
                    s_pres = s_pres + 1;
                end else begin
                    rd_valid <= 1'b0;
                    if (k_junk) begin
                        junk = 256'd0;
                        for (i = 0; i < 8; i = i + 1) begin
                            rs = xs32(rs);
                            junk[32*i +: 32] = rs;
                        end
                        rd_data <= junk;
                        rs = xs32(rs);
                        rd_last <= rs[3];
                        rd_error <= rs[9];
                    end else begin
                        rd_data <= 256'd0; rd_last <= 1'b0; rd_error <= 1'b0;
                    end
                end
            end
            // (e) request-ready for the next cycle (registered, independent of rq_valid)
            rs = xs32(rs);
            nq = q_n;
            rq_ready <= (nq < MAXQ) && !k_rq_hold && ((rs[31:24] < k_rq_pct) || (k_rq_pct >= 256));
        end
    end
endmodule
