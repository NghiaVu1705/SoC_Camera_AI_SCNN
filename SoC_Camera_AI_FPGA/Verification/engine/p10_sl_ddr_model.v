// p10_sl_ddr_model - engine-master DDR read model of the independent source-loader testbench
// (block SL, contract S7.1 "same-author engine-master DDR model" for module TBs, S2.1/S2.2 R2 port).
//
// Written from the contract only.  It plays the part of ddr_mux requester R2 + the DDR behind it:
//   * request channel rq_valid/rq_ready/rq_addr/rq_beats (valid/ready, up to CAP requests outstanding, random
//     stalls, protocol sniffer: 32 B alignment, 1..16 beats, address window, valid held until accepted);
//   * in-order return channel rd_valid/rd_ready/rd_data/rd_last/rd_error: beats of the oldest request are
//     returned one per cycle starting LAT cycles after the request handshake (+ random 0..JIT cycles per request,
//     + random idle gaps between beats = beats of other requesters on the shared in-order path); backpressure from
//     rd_ready is honoured (data and valid stay stable until accepted);
//   * error injection (rd_error with all beats of request number ERRREQ) and no-return injection (request number
//     HOLEREQ is never answered: DMA timeout test);
//   * content: pseudo-random hash of the byte address (no memory) or a small memory image (mem mode, loaded by the
//     testbench with $readmemh into mem[]):  mode 0 hash(addr ^ seed), 1 0xFF, 2 0x00, 3 low address byte.
//     The hash is the one of Verification/oracle/p10_sl_ref.py (hword/hbyte: byte a&3 of hash(a>>2)).
// A reset (rst_n low) drops every outstanding request without returning data (ddr_mux orphan behaviour: the
// requester never sees the data of a request issued before the reset).
// All configuration inputs may change at any time; they are sampled every cycle.
`timescale 1ns/1ps
module p10_sl_ddr_model #(
    parameter integer QD         = 64,
    parameter integer MEM_BEATS  = 1024,
    parameter [31:0]  MEM_BASE   = 32'h1000_0000,
    parameter [31:0]  WIN_LO     = 32'h1000_0000,
    parameter [31:0]  WIN_HI     = 32'h1040_0000
) (
    input  wire         clk,
    input  wire         rst_n,
    // R2 port (the DUT is the master)
    input  wire         rq_valid,
    output reg          rq_ready,
    input  wire [31:0]  rq_addr,
    input  wire [7:0]   rq_beats,
    output reg          rd_valid,
    input  wire         rd_ready,
    output reg  [255:0] rd_data,
    output reg          rd_last,
    output reg          rd_error,
    // configuration
    input  wire [31:0]  cfg_seed,
    input  wire [3:0]   cfg_dmode,
    input  wire         cfg_mem,         // 1: content from mem[]
    input  wire [31:0]  cfg_lat,         // cycles from the request handshake to the first beat (>= 1)
    input  wire [31:0]  cfg_jit,         // extra random latency 0..cfg_jit per request
    input  wire [31:0]  cfg_cap,         // outstanding request cap (R2: 24)
    input  wire [7:0]   cfg_rq_stall,    // percent of cycles with rq_ready low
    input  wire [7:0]   cfg_gap,         // percent of cycles without a beat
    input  wire [31:0]  cfg_err_req,     // request index (since reset) answered with rd_error, 32'hFFFFFFFF none
    input  wire [31:0]  cfg_hole_req,    // request index never answered, 32'hFFFFFFFF none
    input  wire [31:0]  cfg_rnd,         // random seed (loaded at every reset)
    // observation
    output reg  [31:0]  n_req,           // requests accepted since reset
    output reg  [31:0]  n_beats,         // beats accepted by the requester since reset
    output reg  [31:0]  n_done,          // requests completely returned since reset
    output reg  [31:0]  outstanding,
    output reg  [31:0]  max_outst,
    output reg  [31:0]  n_bad,           // sniffer / protocol violations
    output reg  [7:0]   bad_kind,        // first violation: 1 align, 2 beats, 3 window, 4 valid dropped, 5 payload changed, 6 mem range
    output reg  [31:0]  bad_addr,
    output reg  [31:0]  cycle            // free running cycle counter (reset at power-up only)
);
    reg [255:0] mem [0:MEM_BEATS-1];

    reg [31:0] q_addr [0:QD-1];
    reg [7:0]  q_beats [0:QD-1];
    reg [31:0] q_rt   [0:QD-1];
    reg        q_err  [0:QD-1];
    reg        q_hole [0:QD-1];
    integer    q_wr, q_rd, q_cnt, bi;
    reg [31:0] rng;
    reg        prev_pend;                 // rq_valid && !rq_ready in the previous cycle
    reg [31:0] prev_addr;
    reg [7:0]  prev_beats;
    integer    k;
    reg        have_hole;

    function [31:0] xs(input [31:0] s);
        reg [31:0] x;
        begin
            x = s;
            x = x ^ (x << 13);
            x = x ^ (x >> 17);
            x = x ^ (x << 5);
            xs = x;
        end
    endfunction

    function [31:0] hword(input [31:0] wa);
        reg [31:0] x;
        begin
            x = (wa ^ cfg_seed) * 32'h9E3779B1;
            x = x ^ (x >> 15);
            x = x * 32'h85EBCA6B;
            x = x ^ (x >> 13);
            hword = x;
        end
    endfunction

    function [7:0] fetch_byte(input [31:0] a);
        reg [31:0] off;
        reg [31:0] w;
        integer bidx;
        begin
            if (cfg_mem) begin
                off = a - MEM_BASE;
                bidx = off >> 5;
                if (a < MEM_BASE || bidx >= MEM_BEATS) fetch_byte = 8'hEE;
                else fetch_byte = mem[bidx] >> (8 * off[4:0]);
            end else begin
                case (cfg_dmode)
                    4'd0: begin
                        w = hword(a >> 2);
                        fetch_byte = w >> (8 * a[1:0]);
                    end
                    4'd1: fetch_byte = 8'hFF;
                    4'd2: fetch_byte = 8'h00;
                    default: fetch_byte = a[7:0];
                endcase
            end
        end
    endfunction

    // one 256-bit beat at a 32 B aligned address
    function [255:0] beat_data(input [31:0] a);
        integer i;
        reg [255:0] d;
        begin
            d = 256'd0;
            if (!cfg_mem && cfg_dmode == 4'd0) begin
                for (i = 0; i < 8; i = i + 1) d[32 * i +: 32] = hword((a >> 2) + i);
            end else begin
                for (i = 0; i < 32; i = i + 1) d[8 * i +: 8] = fetch_byte(a + i);
            end
            beat_data = d;
        end
    endfunction

    reg        start_beat;
    reg [31:0] r1, r2, r3;
    reg [31:0] ready_t;

    initial begin
        cycle = 0;
        q_wr = 0; q_rd = 0; q_cnt = 0; bi = 0;
        rq_ready = 1'b0; rd_valid = 1'b0; rd_data = 256'd0; rd_last = 1'b0; rd_error = 1'b0;
        n_req = 0; n_beats = 0; n_done = 0; outstanding = 0; max_outst = 0; n_bad = 0; bad_kind = 0; bad_addr = 0;
        prev_pend = 1'b0; prev_addr = 0; prev_beats = 0; rng = 32'h12345678;
    end

    task flag_bad(input [7:0] kind, input [31:0] a);
        begin
            n_bad = n_bad + 1;
            if (bad_kind == 0) begin bad_kind = kind; bad_addr = a; end
        end
    endtask

    always @(posedge clk) begin
        cycle = cycle + 1;
        if (!rst_n) begin
            q_wr = 0; q_rd = 0; q_cnt = 0; bi = 0;
            rq_ready <= 1'b0; rd_valid <= 1'b0; rd_last <= 1'b0; rd_error <= 1'b0;
            n_req = 0; n_beats = 0; n_done = 0; outstanding = 0; prev_pend = 1'b0;
            rng = (cfg_rnd == 0) ? 32'h2545F491 : cfg_rnd;
        end else begin
            // ---- protocol sniffer on the request channel (valid held, payload stable until ready)
            if (prev_pend) begin
                if (!rq_valid) flag_bad(8'd4, prev_addr);
                else if (rq_addr !== prev_addr || rq_beats !== prev_beats) flag_bad(8'd5, rq_addr);
            end
            prev_pend = rq_valid && !rq_ready;
            prev_addr = rq_addr;
            prev_beats = rq_beats;
            // ---- the beat presented in this cycle was accepted
            if (rd_valid && rd_ready) begin
                n_beats = n_beats + 1;
                if (rd_last) begin
                    q_rd = (q_rd + 1) % QD;
                    q_cnt = q_cnt - 1;
                    bi = 0;
                    n_done = n_done + 1;
                end else begin
                    bi = bi + 1;
                end
            end
            // ---- request accepted in this cycle
            if (rq_valid && rq_ready) begin
                if (rq_addr[4:0] != 5'd0) flag_bad(8'd1, rq_addr);
                if (rq_beats == 8'd0 || rq_beats > 8'd16) flag_bad(8'd2, rq_addr);
                if (rq_addr < WIN_LO || (rq_addr + 32 * rq_beats) > WIN_HI) flag_bad(8'd3, rq_addr);
                rng = xs(rng);
                r1 = rng;
                ready_t = cycle + cfg_lat + ((cfg_jit == 0) ? 0 : (r1 % (cfg_jit + 1)));
                q_addr[q_wr] = rq_addr;
                q_beats[q_wr] = rq_beats;
                q_rt[q_wr] = ready_t;
                q_err[q_wr] = (n_req == cfg_err_req);
                q_hole[q_wr] = (n_req == cfg_hole_req);
                q_wr = (q_wr + 1) % QD;
                q_cnt = q_cnt + 1;
                n_req = n_req + 1;
            end
            outstanding = q_cnt;
            if (q_cnt > max_outst) max_outst = q_cnt;
            // ---- next beat (visible in the next cycle)
            rng = xs(rng); r2 = rng;
            rng = xs(rng); r3 = rng;
            start_beat = 1'b0;
            if ((!rd_valid || rd_ready) && q_cnt > 0 && !q_hole[q_rd] && (cycle + 1 >= q_rt[q_rd]) &&
                !((r2 % 100) < cfg_gap)) begin
                start_beat = 1'b1;
            end
            if (rd_valid && !rd_ready) begin
                // hold: valid, data, last and error stay as they are
            end else begin
                rd_valid <= start_beat;
                if (start_beat) begin
                    rd_data <= beat_data(q_addr[q_rd] + 32 * bi);
                    rd_last <= (bi == q_beats[q_rd] - 1);
                    rd_error <= q_err[q_rd];
                end else begin
                    rd_last <= 1'b0;
                    rd_error <= 1'b0;
                end
            end
            rq_ready <= (q_cnt < cfg_cap) && !((r3 % 100) < cfg_rq_stall);
        end
    end
endmodule
