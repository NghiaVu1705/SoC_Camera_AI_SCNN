// p10_nx_stub_sl - source loader model for the independent node_exec testbench
// (block NX, contract S3.2 job port, S1.3 reset sweep, S4.1 LDR, S4.3 pool ping-pong).
//
// Contract behaviour modelled: after every datapath reset an init sweep runs (sl_init_done = 0, no job accepted); the loader owns
// free_q[p] (set by sl_pool_free_pulse[p], cleared when a job on pool p starts); sl_req_ready is high while fewer than two
// jobs are in flight (depth 2, in-order completion); a job for a pool that is not free WAITS inside the loader; the same pool
// requested twice without a free pulse while the first job is not complete is the 0x0B case (TB ERROR + sl_fault 0x0B); a job
// completion is announced with sl_done_valid (held until sl_done_ready) in request order.
// TESTBENCH ERRORS (DUT protocol violations): free pulse for a pool while a command that uses the pool is between setup and done
// (tc_active / tc_pool from the parent stub), free pulse for a pool whose job is still streaming, geometry outside the limits
// (hp <= 24, wp <= 40, nchan <= 128, layout <= 6).
`timescale 1ns/1ps
module p10_nx_stub_sl #(
    parameter [31:0] SEED = 32'h2468ACE1,
    parameter integer INIT_CYCLES = 64
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         sl_req_valid,
    output wire         sl_req_ready,
    input  wire [2:0]   sl_layout,
    input  wire         sl_pool,
    input  wire [63:0]  sl_gen,
    input  wire [31:0]  sl_src_base,
    input  wire [9:0]   sl_in_h,
    input  wire [9:0]   sl_in_w,
    input  wire [7:0]   sl_cbase,
    input  wire [7:0]   sl_nchan,
    input  wire [5:0]   sl_hp,
    input  wire [5:0]   sl_wp,
    input  wire [15:0]  sl_oy,
    input  wire [15:0]  sl_ox,
    output wire         sl_done_valid,
    input  wire         sl_done_ready,
    input  wire [1:0]   sl_pool_free_pulse,
    output wire         sl_init_done,
    output wire         sl_fault,
    output wire [7:0]   sl_fault_code,
    output wire         sl_progress,
    // parent stub
    input  wire         tc_active,
    input  wire         tc_pool,
    // knobs
    input  wire [15:0]  lat_min,
    input  wire [15:0]  lat_max,
    input  wire [7:0]   lat_div,      // + hp*wp*nchan/lat_div cycles (0 = off)
    input  wire         rnd_ready,
    input  wire         hang,
    input  wire         inj_fault,
    input  wire [7:0]   inj_code,
    input  wire         silent,
    input  wire [15:0]  init_len,     // init sweep length in cycles (the real sweep is 2,048 cycles; default of the testbench 64)
    // status
    output wire [1:0]   pool_loaded,
    output wire [63:0]  pool_gen0,
    output wire [63:0]  pool_gen1,
    output wire [1:0]   pool_free,
    output wire         idle,
    output reg  [31:0]  errs,
    output reg  [31:0]  checks,
    output reg  [31:0]  n_job,
    output reg  [31:0]  n_free,
    output reg          pop_pulse,
    output reg          accept_pulse,
    output reg          free_pulse_seen
);
    // pending jobs (not yet complete), depth 2 circular FIFO
    reg         pl_pool [0:1];
    reg [63:0]  pl_gen [0:1];
    reg [15:0]  pl_lat [0:1];
    reg         p_head;
    reg [1:0]   p_cnt;
    reg         started;
    reg [15:0]  tmr;
    // done fifo, depth 2 circular FIFO
    reg [63:0]  dn_gen [0:1];
    reg         d_head;
    reg [1:0]   d_cnt;
    reg [1:0]   free_q;
    reg [1:0]   loaded_q;
    reg [63:0]  gen_q0, gen_q1;
    reg [31:0]  init_cnt;
    reg         init_ok;
    reg         fault_q;
    reg [7:0]   code_q;
    reg         prog_q;
    reg [31:0]  rng;
    reg [3:0]   pcnt;

    assign sl_init_done = init_ok;
    assign sl_req_ready = init_ok && (p_cnt < 2'd2) && !fault_q && (!rnd_ready || rng[5]);
    assign sl_done_valid = (d_cnt != 2'd0) && !fault_q;
    assign sl_fault = fault_q;
    assign sl_fault_code = code_q;
    assign sl_progress = prog_q;
    assign pool_loaded = loaded_q;
    assign pool_gen0 = gen_q0;
    assign pool_gen1 = gen_q1;
    assign pool_free = free_q;
    assign idle = init_ok && (p_cnt == 2'd0);

    function [31:0] xs;
        input [31:0] s;
        reg [31:0] t;
        begin
            t = s;
            t = t ^ (t << 13);
            t = t ^ (t >> 17);
            t = t ^ (t << 5);
            xs = t;
        end
    endfunction

    reg bad;
    reg [31:0] lat_c;
    integer wi;
    reg acc_f, cmp_f, pop_f;
    reg p_tail, d_tail;
    always @(posedge clk) begin
        prog_q <= 1'b0;
        pop_pulse <= 1'b0;
        accept_pulse <= 1'b0;
        free_pulse_seen <= 1'b0;
        rng <= xs(rng);
        if (!rst_n) begin
            init_cnt <= 32'd0;
            init_ok <= 1'b0;
            p_head <= 1'b0;
            p_cnt <= 2'd0;
            started <= 1'b0;
            tmr <= 16'd0;
            d_head <= 1'b0;
            d_cnt <= 2'd0;
            free_q <= 2'b00;
            loaded_q <= 2'b00;
            gen_q0 <= 64'd1;
            gen_q1 <= 64'd1;
            fault_q <= 1'b0;
            code_q <= 8'd0;
            pcnt <= 4'd0;
        end else begin
            if (inj_fault && !fault_q) begin
                fault_q <= 1'b1;
                code_q <= inj_code;
            end
            acc_f = sl_req_valid && sl_req_ready;
            pop_f = sl_done_valid && sl_done_ready;
            cmp_f = (p_cnt != 2'd0) && started && !hang && (tmr <= 16'd1);
            p_tail = p_head + p_cnt[0];
            d_tail = d_head + d_cnt[0];
            // ---- init sweep
            if (!init_ok) begin
                if (init_cnt >= {16'd0, init_len}) begin
                    init_ok <= 1'b1;
                    free_q <= 2'b11;
                end else begin
                    init_cnt <= init_cnt + 32'd1;
                    if (!silent && init_cnt[2:0] == 3'd7) prog_q <= 1'b1;
                end
            end
            // ---- pool free pulses
            if (|sl_pool_free_pulse) begin
                free_pulse_seen <= 1'b1;
                checks = checks + 1;
                n_free = n_free + 1;
                for (wi = 0; wi < 2; wi = wi + 1) begin
                    if (sl_pool_free_pulse[wi]) begin
                        if (tc_active && tc_pool == wi[0]) begin
                            errs = errs + 1;
                            $display("TB: ERROR [%m] t=%0t sl_pool_free_pulse[%0d] while a command that uses pool %0d is still running", $time, wi, wi);
                        end
                        if (started && p_cnt != 0 && pl_pool[p_head] == wi[0]) begin
                            errs = errs + 1;
                            $display("TB: ERROR [%m] t=%0t sl_pool_free_pulse[%0d] while the job streaming into pool %0d is not complete", $time, wi, wi);
                        end
                        if (init_ok) free_q[wi] <= 1'b1;
                    end
                end
            end
            // ---- accept a job
            if (acc_f) begin
                bad = 1'b0;
                checks = checks + 1;
                n_job = n_job + 1;
                accept_pulse <= 1'b1;
                if (!silent) prog_q <= 1'b1;
                if (sl_hp > 24 || sl_wp > 40 || sl_nchan > 128 || sl_layout > 3'd6 || sl_hp == 0 || sl_wp == 0) begin
                    bad = 1'b1;
                    $display("TB: ERROR [%m] t=%0t job geometry outside the limits: layout %0d hp %0d wp %0d nchan %0d", $time, sl_layout, sl_hp, sl_wp, sl_nchan);
                end
                if (sl_gen == 64'd0) begin
                    bad = 1'b1;
                    $display("TB: ERROR [%m] t=%0t job generation 0 (never 0, contract W15)", $time);
                end
                if ((p_cnt >= 2'd1 && pl_pool[p_head] == sl_pool) || (p_cnt == 2'd2 && pl_pool[~p_head] == sl_pool)) begin
                    bad = 1'b1;
                    $display("TB: ERROR [%m] t=%0t pool %0d requested again while its previous job is not complete (no free pulse in between)", $time, sl_pool);
                end
                lat_c = lat_min + ((lat_max > lat_min) ? (rng[27:12] % (lat_max - lat_min + 1)) : 0);
                if (lat_div != 0) lat_c = lat_c + (sl_hp * sl_wp * sl_nchan) / lat_div;
                if (lat_c > 32'h0000FFFF) lat_c = 32'h0000FFFF;
                pl_pool[p_tail] <= sl_pool;
                pl_gen[p_tail] <= sl_gen;
                pl_lat[p_tail] <= lat_c[15:0];
                if (bad) begin
                    errs = errs + 1;
                    fault_q <= 1'b1;
                    code_q <= 8'h0B;
                end
            end
            // ---- job processing (in order)
            if (p_cnt != 2'd0) begin
                if (!started) begin
                    if (init_ok && free_q[pl_pool[p_head]]) begin
                        started <= 1'b1;
                        tmr <= pl_lat[p_head];
                        free_q[pl_pool[p_head]] <= 1'b0;
                        loaded_q[pl_pool[p_head]] <= 1'b0;
                        if (pl_pool[p_head]) gen_q1 <= pl_gen[p_head]; else gen_q0 <= pl_gen[p_head];
                    end
                end else if (!hang) begin
                    if (tmr != 16'd0) tmr <= tmr - 16'd1;
                    pcnt <= pcnt + 4'd1;
                    if (!silent && pcnt[2:0] == 3'd7) prog_q <= 1'b1;
                end
            end
            if (cmp_f) begin
                started <= 1'b0;
                loaded_q[pl_pool[p_head]] <= 1'b1;
                dn_gen[d_tail] <= pl_gen[p_head];
                p_head <= ~p_head;
                if (!silent) prog_q <= 1'b1;
            end
            p_cnt <= p_cnt + {1'b0, acc_f} - {1'b0, cmp_f};
            d_cnt <= d_cnt + {1'b0, cmp_f} - {1'b0, pop_f};
            if (pop_f) begin
                pop_pulse <= 1'b1;
                d_head <= ~d_head;
                if (!silent) prog_q <= 1'b1;
            end
        end
    end

    initial begin
        errs = 0; checks = 0; n_job = 0; n_free = 0;
        rng = SEED;
    end
endmodule
