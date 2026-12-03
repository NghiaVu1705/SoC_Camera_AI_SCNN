// tb_p10_weight_loader.v - INDEPENDENT testbench of eits_p10_weight_loader (RTL Plan P12-03, Verification
// Plan VM-14, contract S3.1 / S2.2 / S1.5 W1-W3,W15 / S5.5 / S8; BLOCK WL, work package WP1).
// Written from the Phase-12 contract, the Spec and the Python reference Verification/oracle/p10_wl_ref.py only;
// the DUT source (beyond its port list) and the author's testbench/tools were not read.
//
// Environment: the REAL canonical eits_weight_bank_core on the vendor BSRAM model (prim_sim.v), an own
// engine-master DDR model (p10_wl_ddr_model.v: random request-ready, random first-beat latency 1..24, random
// gaps, junk on the shared return bus, 4 KiB-straddling requests accepted, alignment/range sniffer, error /
// rd_last / silence injection), an interposer between DUT and bank (random gating of cmd/reply/bulk/load_done
// handshakes, error and bank_state injection) and a read-back master on the bank's rd port.  Expected values come
// only from the Python reference (+VECDIR files wli_*.hex).  Every protocol rule below is a per-cycle monitor.
//
// Verdict: 'TB_P10_WEIGHT_LOADER: PASS checks=N errors=0' / 'TB_P10_WEIGHT_LOADER: FAIL checks=N errors=M' (+ $fatal).
// plusargs: +VECDIR=<dir> (alias +HEXDIR; REQUIRED, vector directory of p10_wl_ref.py), +SEED=n, +NLAYERS=n (layer
//           sample of the sweeps, default 70), +QUICK, +STOPFAIL, +VERBOSE, +NOGLITCH, +PHASES=<hex bit mask, default 1ff>
// parameters: BULK (1 BULK256 / 0 LEGACY32 variant of the DUT), WSTAGE (weight stage base), TOTAL_CYC (global limit).
//
// PHASES (bit): 0 ideal sweep L=1 + bounds, 1 ideal sweep L=16 + bounds, 2 random sweep, 3 PARAM sweeps (bank FREE,
//   random addresses), 4 corner/random LOAD jobs, 5 back-to-back + handshake corners, 6 fault tests, 7 reset sweeps,
//   8 random soak (random scenario, random profile, resets / DDR errors at random cycles)
//
// CONTRACT REQUIREMENT -> CHECK (coverage map; task / monitor that covers it):
//  S3.1 LOAD_ARM (1) FREE precondition: non-FREE -> 0x0B <= 4 cycles, no bank command, no DDR      ft_nonfree_forced (states 1..7), ft_nonfree_real
//  S3.1 (2) LOAD op0/rows/words=48*rows/mode01, pop reply, cmd_valid low while streaming          monitor: cmd handshake + phase checks
//  S3.1 (3) addr = WSTAGE+192*row0, 6*rows beats, requests of 8 beats, <=4 outstanding            monitor: exact request sequence (all phases)
//           bulk_word_index = 8*beat, keep all ones, last on the final beat, owner/layer tags      monitor: bulk/legacy beat checks (+ bank read-back)
//           skid FIFO / bulk refused or delayed; no acceptance for 64 cycles -> 0x09               ft_bank_block, ft_bank_duty, random profile
//  S3.1 (4) pop load_done, (5) COMPUTE op1 + reply op/err, (6) done after COMPUTE reply popped     monitor: phase checks, done checks
//  S3.1 bound <= 6*rows+24+L_first, RELEASE <= 8, PARAM <= 5+L_first+6 (ideal profile, L=1,16)    monitor bound checks (phases 0,1)
//  S3.1 RELEASE op2 tags/reply/done; back-to-back RELEASE->LOAD_ARM gap <= 12                      phase 5 (b2b_phase)
//  S3.1 PARAM_FETCH addr&~31, 5 beats, 144 B -> bias/mult/shift of 12 lanes (411 groups + random) monitor PARAM checks, phases 0-4, 8
//  S3.1 faults: rd_error -> 0x07 <= 4 cycles (ft_ddr_err_*), no beat for 1,024 -> 0x07 (ft_timeout),
//       slow-but-legal DDR (ft_slow_ok), bank errors -> 0x09 (ft_bank_err, ft_release_err),
//       unexpected rd_last -> 0x0B (ft_last), illegal job fields (ft_illegal), first cause held
//       (ft_double_fault), stays faulted and issues nothing more (monitor post-fault rule, ft_finish)
//  S3.1 reset in every state clean (reset at every cycle offset of LOAD/PARAM/RELEASE/fault/done)  phase 7 (reset_sweep, reset_special), phase 8
//  S3.1 BULK=0 variant (LEGACY32 8-word serialiser, 48 cycles/row), same external behaviour        runner variant 'legacy'
//  S1.4 engine_progress: one pulse per unit of real work, NO synthetic pulses                       monitor progress rules, idle soak
//  S2.2/S1.7(b) rq_valid / rd_ready registered, valid never depends on ready                        glitch_check (mid-cycle input pulse probe)
//  S3 common: valid/ready stability of job/cmd/bulk/rq/done channels, done held until popped,
//       fault sticky + first code held, only control state reset, no X on control outputs          monitor stability / X rules
//  S5.5 weight addresses (WROW_BASE, 192*row), 46/1,548 requests cross 4 KiB (accepted)             sweeps (all 70 layers) + meta cross-check
//  handshake robustness: request channel stalled 300 cycles (ft_rq_stall), bank replies delayed 40 cycles (ft_reply_delay),
//       periodic bank acceptance (ft_bank_duty), random gating/latency/gaps/junk bus (prof_random), don't-care request
//       fields randomised, request payload scrambled after the handshake
// NOT covered (reason): area/timing (synthesis), toggling of the optional PARAM_CACHE (default off, not in the
//  contract port list), several jobs queued inside the DUT (the job channel is used one job at a time, as node_exec does),
//  a bank that never replies (the contract defines no time-out for it), DMA time-out of a request that is never accepted.
`timescale 1ns/1ps
`ifndef DUT_MODULE
`define DUT_MODULE eits_p10_weight_loader
`endif

module tb_p10_weight_loader;
    parameter integer BULK      = 1;
    parameter [31:0]  WSTAGE    = 32'h1020_0000;
    parameter integer TOTAL_CYC = 40000000;

    localparam [31:0]  WSHIFT   = WSTAGE - 32'h1020_0000;   // the vectors are generated for the Spec base 0x1020_0000
    localparam integer DMA_TO   = 1024;      // contract S1.4 / S3.1
    localparam integer BANK_TO  = 64;        // contract S3.1 (3)
    localparam integer MAX_OUT  = 4;         // contract S3.1 (3)
    localparam integer PROG_SLACK = 8;       // cycles between an interface event and a legitimate progress pulse

    // vendor BSRAM models need the global set/reset instance at the TB top (hierarchical GSR.GSRO)
    GSR GSR (.GSRI(1'b1));

    // ------------------------------------------------------------------ clock / reset
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst_dut_n = 1'b0;
    reg rst_bank_n = 1'b0;

    // ------------------------------------------------------------------ DUT job channel (TB drives)
    reg          wl_req_valid;
    wire         wl_req_ready;
    reg  [1:0]   wl_req_op;
    reg  [11:0]  wl_req_row0;
    reg  [9:0]   wl_req_rows;
    reg  [31:0]  wl_req_owner;
    reg  [31:0]  wl_req_layer;
    reg  [31:0]  wl_req_paddr;
    wire         wl_done_valid;
    reg          wl_done_ready;
    wire         wl_done_error;
    wire [743:0] wl_pf_data;
    wire         wl_fault;
    wire [7:0]   wl_fault_code;
    wire         wl_progress;

    // ------------------------------------------------------------------ DUT <-> interposer <-> bank
    wire         wb_cmd_valid;
    wire         wb_cmd_ready;
    wire [1:0]   wb_cmd_op;
    wire [31:0]  wb_cmd_owner_tag, wb_cmd_layer_tag;
    wire [9:0]   wb_cmd_rows;
    wire [15:0]  wb_cmd_words;
    wire [1:0]   wb_cmd_load_mode;
    wire         wb_cmd_rsp_valid;
    wire         wb_cmd_rsp_ready;
    wire [1:0]   wb_cmd_rsp_op;
    wire [3:0]   wb_cmd_rsp_error;
    wire         wb_bulk_valid;
    wire         wb_bulk_ready;
    wire [31:0]  wb_bulk_owner_tag, wb_bulk_layer_tag;
    wire [15:0]  wb_bulk_word_index;
    wire [255:0] wb_bulk_data;
    wire [31:0]  wb_bulk_keep;
    wire         wb_bulk_last;
    wire         wb_load_valid;
    wire         wb_load_ready;
    wire [31:0]  wb_load_owner_tag, wb_load_layer_tag;
    wire [15:0]  wb_load_word_index;
    wire [31:0]  wb_load_data;
    wire         wb_load_last;
    wire         wb_load_done_valid;
    wire         wb_load_done_ready;
    wire [3:0]   wb_load_done_error;
    wire [2:0]   wb_bank_state;

    wire         rq_valid;
    wire         rq_ready;
    wire [31:0]  rq_addr;
    wire [7:0]   rq_beats;
    wire         rd_valid;
    wire         rd_ready;
    wire [255:0] rd_data;
    wire         rd_last;
    wire         rd_error;
    // model side of the DDR return channel (the DUT sees it through the glitch XOR below)
    wire         rq_ready_m, rd_valid_m, rd_last_m, rd_error_m;
    wire [255:0] rd_data_m;
    // glitch levels: a 1 ns pulse in mid-cycle flips every ready/valid INPUT of the DUT; a DUT output that
    // changes during the pulse depends combinationally on that input (contract S1.7(b)/S2.2: rq_valid and
    // rd_ready are registered; valid never depends on ready)
    reg gl_rq = 1'b0, gl_rd = 1'b0, gl_cmd = 1'b0, gl_bulk = 1'b0, gl_done = 1'b0, gl_req = 1'b0;
    reg glitch_en = 1'b1;
    assign rq_ready = rq_ready_m ^ gl_rq;
    assign rd_valid = rd_valid_m ^ gl_rd;
    assign rd_last  = rd_last_m ^ gl_rd;
    assign rd_error = rd_error_m ^ gl_rd;
    assign rd_data  = rd_data_m ^ {256{gl_rd}};

    // bank side of the interposer
    wire         bk_cmd_valid, bk_cmd_ready;
    wire         bk_rsp_valid;
    wire         bk_rsp_ready;
    wire [1:0]   bk_rsp_op;
    wire [3:0]   bk_rsp_error;
    wire         bk_bulk_valid, bk_bulk_ready;
    wire         bk_load_valid, bk_load_ready;
    wire         bk_ld_valid, bk_ld_ready;
    wire [3:0]   bk_ld_error;
    wire [2:0]   bk_state;
    wire         bk_owned, bk_lv;
    wire [9:0]   bk_arows;
    wire [15:0]  bk_lw;
    wire [3:0]   bk_fault;

    // bank read port (read-back master)
    reg          rb_valid;
    wire         rb_ready;
    reg  [31:0]  rb_own, rb_lay, rb_tag;
    reg  [9:0]   rb_row;
    wire         rb_rsp_valid;
    reg          rb_rsp_ready;
    wire [31:0]  rb_rsp_own, rb_rsp_lay, rb_rsp_tag;
    wire [9:0]   rb_rsp_row;
    wire [3:0]   rb_rsp_err;
    wire [1535:0] rb_rsp_w;

    // ------------------------------------------------------------------ interposer controls
    reg g_cmd_pass = 1'b1, g_rsp_pass = 1'b1, g_bulk_pass = 1'b1, g_done_pass = 1'b1;
    reg        ovr_rsp_en = 1'b0;           // override of the reply error / op seen by the DUT
    reg [1:0]  ovr_rsp_sel = 2'd0;          // only for the reply of this bank op
    reg [3:0]  ovr_rsp_err = 4'd0;
    reg        ovr_rsp_opmode = 1'b0;
    reg [1:0]  ovr_rsp_op = 2'd0;
    reg        ovr_ld_en = 1'b0;            // override of the load_done error seen by the DUT
    reg [3:0]  ovr_ld_err = 4'd0;
    reg        ovr_bs_en = 1'b0;            // override of bank_state seen by the DUT
    reg [2:0]  ovr_bs = 3'd0;

    wire ovr_rsp_hit = ovr_rsp_en && (bk_rsp_op == ovr_rsp_sel);
    integer rsp_delay_len = 0;       // directed delay of the bank reply to the command of op rsp_delay_sel
    integer rsp_delay_sel = 0;
    integer rsp_hold_cnt  = 0;
    integer ld_delay_len  = 0;       // directed delay of the load_done reply
    integer ld_hold_cnt   = 0;
    wire rsp_hold = (rsp_hold_cnt > 0);
    wire ld_hold  = (ld_hold_cnt > 0);

    assign bk_cmd_valid       = wb_cmd_valid & g_cmd_pass;
    assign wb_cmd_ready       = (bk_cmd_ready & g_cmd_pass) ^ gl_cmd;
    assign wb_cmd_rsp_valid   = bk_rsp_valid & g_rsp_pass & ~rsp_hold;
    assign bk_rsp_ready       = wb_cmd_rsp_ready & g_rsp_pass & ~rsp_hold;
    assign wb_cmd_rsp_op      = (ovr_rsp_hit && ovr_rsp_opmode) ? ovr_rsp_op : bk_rsp_op;
    assign wb_cmd_rsp_error   = ovr_rsp_hit ? ovr_rsp_err : bk_rsp_error;
    assign bk_bulk_valid      = (BULK != 0) ? (wb_bulk_valid & g_bulk_pass) : 1'b0;
    assign wb_bulk_ready      = (bk_bulk_ready & g_bulk_pass) ^ gl_bulk;
    assign bk_load_valid      = (BULK == 0) ? (wb_load_valid & g_bulk_pass) : 1'b0;
    assign wb_load_ready      = (bk_load_ready & g_bulk_pass) ^ gl_bulk;
    assign wb_load_done_valid = bk_ld_valid & g_done_pass & ~ld_hold;
    assign bk_ld_ready        = wb_load_done_ready & g_done_pass & ~ld_hold;
    assign wb_load_done_error = ovr_ld_en ? ovr_ld_err : bk_ld_error;
    assign wb_bank_state      = ovr_bs_en ? ovr_bs : bk_state;

    // ------------------------------------------------------------------ DUT
    wire wl_req_valid_d  = wl_req_valid ^ gl_req;
    wire wl_done_ready_d = wl_done_ready ^ gl_done;
    `DUT_MODULE #(.BULK(BULK), .WSTAGE_BASE(WSTAGE)) u_dut (
        .clk(clk), .rst_n(rst_dut_n),
        .wl_req_valid(wl_req_valid_d), .wl_req_ready(wl_req_ready), .wl_req_op(wl_req_op),
        .wl_req_row0(wl_req_row0), .wl_req_rows(wl_req_rows), .wl_req_owner(wl_req_owner),
        .wl_req_layer(wl_req_layer), .wl_req_paddr(wl_req_paddr),
        .wl_done_valid(wl_done_valid), .wl_done_ready(wl_done_ready_d), .wl_done_error(wl_done_error),
        .wl_pf_data(wl_pf_data), .wl_fault(wl_fault), .wl_fault_code(wl_fault_code),
        .wl_progress(wl_progress),
        .wb_cmd_valid(wb_cmd_valid), .wb_cmd_ready(wb_cmd_ready), .wb_cmd_op(wb_cmd_op),
        .wb_cmd_owner_tag(wb_cmd_owner_tag), .wb_cmd_layer_tag(wb_cmd_layer_tag),
        .wb_cmd_rows(wb_cmd_rows), .wb_cmd_words(wb_cmd_words), .wb_cmd_load_mode(wb_cmd_load_mode),
        .wb_cmd_rsp_valid(wb_cmd_rsp_valid), .wb_cmd_rsp_ready(wb_cmd_rsp_ready),
        .wb_cmd_rsp_op(wb_cmd_rsp_op), .wb_cmd_rsp_error(wb_cmd_rsp_error),
        .wb_bulk_valid(wb_bulk_valid), .wb_bulk_ready(wb_bulk_ready),
        .wb_bulk_owner_tag(wb_bulk_owner_tag), .wb_bulk_layer_tag(wb_bulk_layer_tag),
        .wb_bulk_word_index(wb_bulk_word_index), .wb_bulk_data(wb_bulk_data),
        .wb_bulk_keep(wb_bulk_keep), .wb_bulk_last(wb_bulk_last),
        .wb_load_valid(wb_load_valid), .wb_load_ready(wb_load_ready),
        .wb_load_owner_tag(wb_load_owner_tag), .wb_load_layer_tag(wb_load_layer_tag),
        .wb_load_word_index(wb_load_word_index), .wb_load_data(wb_load_data), .wb_load_last(wb_load_last),
        .wb_load_done_valid(wb_load_done_valid), .wb_load_done_ready(wb_load_done_ready),
        .wb_load_done_error(wb_load_done_error), .wb_bank_state(wb_bank_state),
        .rq_valid(rq_valid), .rq_ready(rq_ready), .rq_addr(rq_addr), .rq_beats(rq_beats),
        .rd_valid(rd_valid), .rd_ready(rd_ready), .rd_data(rd_data), .rd_last(rd_last), .rd_error(rd_error)
    );

    // ------------------------------------------------------------------ the real canonical weight bank
    eits_weight_bank_core u_bank (
        .clk(clk), .rst_n(rst_bank_n),
        .cmd_valid(bk_cmd_valid), .cmd_ready(bk_cmd_ready), .cmd_op(wb_cmd_op),
        .cmd_owner_tag(wb_cmd_owner_tag), .cmd_layer_tag(wb_cmd_layer_tag),
        .cmd_rows(wb_cmd_rows), .cmd_words(wb_cmd_words), .cmd_load_mode(wb_cmd_load_mode),
        .cmd_rsp_valid(bk_rsp_valid), .cmd_rsp_ready(bk_rsp_ready), .cmd_rsp_op(bk_rsp_op),
        .cmd_rsp_owner_tag(), .cmd_rsp_layer_tag(), .cmd_rsp_error(bk_rsp_error),
        .load_valid(bk_load_valid), .load_ready(bk_load_ready),
        .load_owner_tag(wb_load_owner_tag), .load_layer_tag(wb_load_layer_tag),
        .load_word_index(wb_load_word_index), .load_data(wb_load_data), .load_last(wb_load_last),
        .bulk_valid(bk_bulk_valid), .bulk_ready(bk_bulk_ready),
        .bulk_owner_tag(wb_bulk_owner_tag), .bulk_layer_tag(wb_bulk_layer_tag),
        .bulk_word_index(wb_bulk_word_index), .bulk_data(wb_bulk_data),
        .bulk_keep(wb_bulk_keep), .bulk_last(wb_bulk_last),
        .load_done_valid(bk_ld_valid), .load_done_ready(bk_ld_ready),
        .load_done_owner_tag(), .load_done_layer_tag(), .load_done_error(bk_ld_error),
        .rd_valid(rb_valid), .rd_ready(rb_ready), .rd_owner_tag(rb_own), .rd_layer_tag(rb_lay),
        .rd_row(rb_row), .rd_tag(rb_tag),
        .rd_rsp_valid(rb_rsp_valid), .rd_rsp_ready(rb_rsp_ready),
        .rd_rsp_owner_tag(rb_rsp_own), .rd_rsp_layer_tag(rb_rsp_lay),
        .rd_rsp_row(rb_rsp_row), .rd_rsp_tag(rb_rsp_tag), .rd_rsp_error(rb_rsp_err),
        .rd_rsp_weights(rb_rsp_w),
        .bank_state(bk_state), .owned(bk_owned), .owner_tag(), .layer_tag(), .layer_valid(bk_lv),
        .allocated_rows(bk_arows), .expected_words(), .loaded_words(bk_lw), .fault_code(bk_fault)
    );

    // ------------------------------------------------------------------ own engine-master DDR model
    p10_wl_ddr_model #(.MEM_BASE(WSTAGE), .MEM_BEATS(16384)) u_ddr (
        .clk(clk), .rst_n(rst_dut_n),
        .rq_valid(rq_valid), .rq_ready(rq_ready_m), .rq_addr(rq_addr), .rq_beats(rq_beats),
        .rd_valid(rd_valid_m), .rd_ready(rd_ready), .rd_data(rd_data_m), .rd_last(rd_last_m), .rd_error(rd_error_m)
    );

    // ------------------------------------------------------------------ vector data (from p10_wl_ref.py)
    reg [1535:0] exp_rows [0:2047];
    reg [63:0]   lay_tab  [0:127];
    reg [31:0]   grp_addr [0:511];
    reg [743:0]  grp_pf   [0:511];
    reg [31:0]   rpf_addr [0:511];
    reg [743:0]  rpf_exp  [0:511];
    reg [31:0]   meta     [0:15];
    integer      lay_g0   [0:127];
    integer      n_lay, n_grp, n_rpf, stage_beats, idx_big;

    // ------------------------------------------------------------------ bookkeeping
    integer checks = 0, errors = 0;
    integer cyc = 0;
    integer seed_arg = 1;
    integer nlayers_arg = 70;
    reg     quick = 1'b0, stopfail = 1'b0, verbose = 1'b0;
    reg [31:0] phases = 32'h0000_01ff;
    reg [8*256-1:0] vecdir;
    reg [8*300-1:0] path;
    integer fd;
    reg     vec_ok = 1'b1;

    task fail_now;
        begin
            $display("TB_P10_WEIGHT_LOADER: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_WEIGHT_LOADER FAIL");
        end
    endtask

    task ck;
        input         c;
        input [8*160-1:0] msg;
        begin
            checks = checks + 1;
            if (!c) begin
                errors = errors + 1;
                if (errors <= 80) $display("TB: ERROR cyc=%0d BULK=%0d: %0s", cyc, BULK, msg);
                if (stopfail) fail_now;
            end
        end
    endtask

    // ------------------------------------------------------------------ PARAM word from the DDR image (TB-side decode)
    function [743:0] pf_from_mem;
        input [31:0] a;
        reg [1151:0] rec;
        reg [743:0]  r;
        integer i, bi;
        reg [31:0] aa;
        begin
            for (i = 0; i < 144; i = i + 1) begin
                aa = a + i - WSTAGE;
                bi = aa / 32;
                rec[8*i +: 8] = u_ddr.mem[bi][8*(aa % 32) +: 8];
            end
            r = 744'd0;
            for (i = 0; i < 12; i = i + 1) begin
                r[32*i +: 32]       = rec[32*i +: 32];
                r[384 + 24*i +: 24] = rec[32*(12+i) +: 24];
                r[672 + 6*i +: 6]   = rec[32*(24+i) +: 6];
            end
            pf_from_mem = r;
        end
    endfunction

    // ------------------------------------------------------------------ random sources (one xorshift per consumer)
    function [31:0] xs32;
        input [31:0] s;
        reg [31:0] x;
        begin
            x = s; x = x ^ (x << 13); x = x ^ (x >> 17); x = x ^ (x << 5); xs32 = x;
        end
    endfunction
    reg [31:0] rs_gate = 32'h2545F491;
    reg [31:0] rs_seq  = 32'h9E3779B9;
    reg [31:0] rs_rb   = 32'h7F4A7C15;

    // ------------------------------------------------------------------ profile knobs
    integer g_mode = 0;               // 0 all gates open, 1 random gating
    integer g_pct = 0, g_max = 1;     // burst start probability (1/256) and max burst length of cmd/rsp/done gates
    integer gb_pct = 0, gb_max = 1;   // same for the bulk/load gate
    integer dr_mode = 0;              // wl_done_ready: 0 always 1, 1 random, 2 hold dr_delay cycles after valid
    integer dr_pct = 128, dr_delay = 0;
    integer rr_mode = 0;              // rb_rsp_ready: 0 always, 1 random
    integer rr_pct = 160;
    reg     bound_en = 1'b0;
    integer bound_lat = 1;
    integer bk_block_at = -1;         // gate the bank bulk/load channel after this many accepted beats ...
    integer bk_block_len = 0;         // ... for this many cycles
    integer bk_blk_cnt = 0;
    reg     bk_blk_done = 1'b0;
    integer gc_cnt = 0, gr_cnt = 0, gd_cnt = 0, gbk_cnt = 0;
    integer bk_per = 0, bk_open = 1, bk_phase = 0;   // periodic acceptance pattern: open for bk_open of every bk_per cycles

    integer bulk_cnt;                 // monitor variable
    integer bulk_cnt_n = 0;           // registered copy (the gate generator must not race with the monitor)

    always @(posedge clk) begin : gates
        if (bk_block_at >= 0 && !bk_blk_done && bulk_cnt_n == bk_block_at) begin
            bk_blk_done <= 1'b1;
            bk_blk_cnt = bk_block_len;
        end
        if (g_mode == 0) begin
            g_cmd_pass <= 1'b1; g_rsp_pass <= 1'b1; g_done_pass <= 1'b1; g_bulk_pass <= 1'b1;
        end else begin
            rs_gate = xs32(rs_gate);
            if (gc_cnt > 0) gc_cnt = gc_cnt - 1;
            else if (rs_gate[7:0] < g_pct) begin rs_gate = xs32(rs_gate); gc_cnt = 1 + rs_gate[15:8] % g_max; end
            rs_gate = xs32(rs_gate);
            if (gr_cnt > 0) gr_cnt = gr_cnt - 1;
            else if (rs_gate[7:0] < g_pct) begin rs_gate = xs32(rs_gate); gr_cnt = 1 + rs_gate[15:8] % g_max; end
            rs_gate = xs32(rs_gate);
            if (gd_cnt > 0) gd_cnt = gd_cnt - 1;
            else if (rs_gate[7:0] < g_pct) begin rs_gate = xs32(rs_gate); gd_cnt = 1 + rs_gate[15:8] % g_max; end
            rs_gate = xs32(rs_gate);
            if (gbk_cnt > 0) gbk_cnt = gbk_cnt - 1;
            else if (rs_gate[7:0] < gb_pct) begin rs_gate = xs32(rs_gate); gbk_cnt = 1 + rs_gate[15:8] % gb_max; end
            g_cmd_pass  <= (gc_cnt == 0);
            g_rsp_pass  <= (gr_cnt == 0);
            g_done_pass <= (gd_cnt == 0);
            g_bulk_pass <= (gbk_cnt == 0);
        end
        if (bk_per > 0) begin
            bk_phase = (bk_phase + 1) % bk_per;
            g_bulk_pass <= (bk_phase < bk_open);
        end
        if (bk_blk_cnt > 0) begin
            g_bulk_pass <= 1'b0;
            bk_blk_cnt = bk_blk_cnt - 1;
        end
    end

    // wl_done_ready driver and read-back response ready
    integer dr_wait = 0;
    always @(posedge clk) begin : done_ready_drv
        rs_seq = xs32(rs_seq);
        case (dr_mode)
            0: wl_done_ready <= 1'b1;
            1: wl_done_ready <= (rs_seq[7:0] < dr_pct);
            default: begin
                if (wl_done_valid && !wl_done_ready) begin
                    if (dr_wait >= dr_delay) wl_done_ready <= 1'b1; else dr_wait = dr_wait + 1;
                end else if (!wl_done_valid) begin
                    wl_done_ready <= 1'b0; dr_wait = 0;
                end
            end
        endcase
    end
    always @(posedge clk) begin : rb_rsp_ready_drv
        rs_rb = xs32(rs_rb);
        rb_rsp_ready <= (rr_mode == 0) ? 1'b1 : (rs_rb[7:0] < rr_pct);
    end

    // ------------------------------------------------------------------ read-back collector (bank rd port)
    integer rb_base = 0, rb_got = 0, rb_exp_rows = 0;
    reg [31:0] rb_exp_own = 0, rb_exp_lay = 0;
    integer cov_rows_rb = 0;
    always @(posedge clk) begin : rb_collect
        if (rb_rsp_valid && rb_rsp_ready) begin
            rb_got = rb_got + 1;
            cov_rows_rb = cov_rows_rb + 1;
            ck(rb_rsp_err === 4'd0, "bank read response error");
            ck(rb_rsp_row === rb_rsp_tag[9:0], "bank read response row/tag echo");
            ck(rb_rsp_own === rb_exp_own && rb_rsp_lay === rb_exp_lay, "bank read response owner/layer tags");
            ck(rb_rsp_w === exp_rows[rb_base + rb_rsp_row], "BANK ROW CONTENT MISMATCH (row read back differs from rows192)");
            if (rb_rsp_w !== exp_rows[rb_base + rb_rsp_row]) begin
                $display("   row %0d (abs %0d): got %h", rb_rsp_row, rb_base + rb_rsp_row, rb_rsp_w);
                $display("                       exp %h", exp_rows[rb_base + rb_rsp_row]);
            end
        end
    end

    // =====================================================================================================
    // THE MONITOR (one always block: all rules see one consistent cycle)
    // =====================================================================================================
    reg        act;
    reg [1:0]  act_op;
    reg [11:0] act_row0;
    reg [9:0]  act_rows;
    reg [31:0] act_own, act_lay, act_pad;
    reg [743:0] act_exp_pf;
    integer    ph;
    integer    t_req, t_done, t_pop, t_fault, t_last_ddr, t_event, t_errx, t_bblk, t_cmd0, t_inj, t_firstbeat;
    integer    rq_cnt, rcv_cnt, out_cnt, prog_cnt, cmdhs_cnt, n_rqv_since, n_cmdv_since, n_bulkv_since;
    integer    done_cnt, fault_cnt;
    integer    n_total, n_exp_req;
    reg        fault_seen;
    reg [7:0]  code_first;
    reg        rst_seen;
    integer    rst_cnt;
    reg        p_done_valid, p_done_hold, p_cmd_hold, p_bulk_hold, p_load_hold, p_rq_hold, p_blk;
    reg        p_done_err;
    reg [743:0] p_pf;
    reg [1+2+32+32+10+16+2-1:0] p_cmd_pay;
    reg [32+32+16+256+32+1-1:0] p_bulk_pay;
    reg [32+32+16+32+1-1:0]     p_load_pay;
    reg [32+8-1:0]              p_rq_pay;
    reg        pfv;              // a PARAM word is held stable after its done (author port-fact)
    reg [743:0] pf_snap;
    reg        waive_bank_err;
    reg        exp_inj;          // an injected error is expected (suppresses the 'bank returned error' rule)
    integer    cov_layers, cov_groups, cov_rpf, cov_req_load, cov_req_param, cov_cross_load, cov_cross_param,
               cov_maxout, cov_jobs_load, cov_jobs_param, cov_jobs_rel, cov_bound, cov_beats_bank, cov_prog_cyc,
               cov_resets, cov_faults;
    integer    lat_load_max_over, lat_load_max_over_rows, lat_rel_max, lat_param_max_over;
    reg        lat_valid;
    integer    last_lat;
    integer    t_pop_rel;
    reg        post_fault_quiet_en;
    reg        viol_flag = 1'b0;
    integer    info_done_after_fault, info_rdy_faulted, info_err_lat_max, info_nf_lat_max, info_cmd_lat_max;
    integer    info_rdy_done_pend, info_rdq_idle_low;
    initial begin info_done_after_fault = 0; info_rdy_faulted = 0; info_err_lat_max = -1; info_nf_lat_max = -1; info_cmd_lat_max = -1;
                  info_rdy_done_pend = 0; info_rdq_idle_low = 0; end

    initial begin
        act = 1'b0; ph = 0; fault_seen = 1'b0; code_first = 8'd0; rst_seen = 1'b0; rst_cnt = 0;
        t_req = 0; t_done = 0; t_pop = 0; t_fault = 0; t_last_ddr = 0; t_event = 0; t_errx = -1; t_bblk = 0;
        t_cmd0 = 0; t_inj = 0; t_firstbeat = 0;
        rq_cnt = 0; rcv_cnt = 0; out_cnt = 0; bulk_cnt = 0; prog_cnt = 0; cmdhs_cnt = 0;
        n_rqv_since = 0; n_cmdv_since = 0; n_bulkv_since = 0; done_cnt = 0; fault_cnt = 0;
        p_done_valid = 0; p_done_hold = 0; p_cmd_hold = 0; p_bulk_hold = 0; p_load_hold = 0; p_rq_hold = 0; p_blk = 0;
        p_done_err = 0; p_pf = 0; pfv = 0; pf_snap = 0; waive_bank_err = 0; exp_inj = 0;
        cov_layers = 0; cov_groups = 0; cov_rpf = 0; cov_req_load = 0; cov_req_param = 0; cov_cross_load = 0;
        cov_cross_param = 0; cov_maxout = 0; cov_jobs_load = 0; cov_jobs_param = 0; cov_jobs_rel = 0;
        cov_bound = 0; cov_beats_bank = 0; cov_prog_cyc = 0; cov_resets = 0; cov_faults = 0;
        lat_load_max_over = -1000; lat_load_max_over_rows = 0; lat_rel_max = 0; lat_param_max_over = -1000;
        lat_valid = 0; last_lat = 0; t_pop_rel = 0; post_fault_quiet_en = 1'b1;
        act_op = 0; act_row0 = 0; act_rows = 0; act_own = 0; act_lay = 0; act_pad = 0; act_exp_pf = 0;
        n_total = 0; n_exp_req = 0;
    end

    reg [743:0] cur_exp_pf = 744'd0;   // set by the sequencer before a PARAM job

    function integer imin;
        input integer a, b;
        begin imin = (a < b) ? a : b; end
    endfunction

    always @(posedge clk) begin : monitor
        integer k, row, chunk, bw, exp_n, exp_nreq, lat, bnd, nb, nrw;
        reg [31:0] exp_a;
        reg [255:0] exp_d;
        reg [31:0] exp_w;
        reg hs_cmd, hs_rsp, hs_bulk, hs_ld, hs_done, hs_req, hs_rq, hs_rd;
        cyc = cyc + 1;
        if (cyc > TOTAL_CYC) begin
            $display("TB: global cycle limit %0d reached", TOTAL_CYC);
            errors = errors + 1;
            fail_now;
        end
        if (!rst_dut_n) begin
            // ---- reset: forget the job, the holds and the fault
            act = 1'b0; ph = 0; fault_seen = 1'b0; code_first = 8'd0; rst_seen = 1'b1; rst_cnt = 0;
            rq_cnt = 0; rcv_cnt = 0; out_cnt = 0; bulk_cnt = 0; prog_cnt = 0; cmdhs_cnt = 0;
            n_rqv_since = 0; n_cmdv_since = 0; n_bulkv_since = 0; t_errx = -1;
            p_done_valid = 0; p_done_hold = 0; p_cmd_hold = 0; p_bulk_hold = 0; p_load_hold = 0; p_rq_hold = 0;
            p_blk = 0; pfv = 0; t_event = cyc; t_last_ddr = cyc;
            bulk_cnt_n <= 0;
        end else if (rst_seen) begin
            rst_cnt = rst_cnt + 1;
            hs_req  = wl_req_valid && wl_req_ready;
            hs_cmd  = wb_cmd_valid && wb_cmd_ready;
            hs_rsp  = wb_cmd_rsp_valid && wb_cmd_rsp_ready;
            hs_bulk = (BULK != 0) ? (wb_bulk_valid && wb_bulk_ready) : (wb_load_valid && wb_load_ready);
            hs_ld   = wb_load_done_valid && wb_load_done_ready;
            hs_done = wl_done_valid && wl_done_ready;
            hs_rq   = rq_valid && rq_ready;
            hs_rd   = rd_valid && rd_ready;

            // ---- DDR model sniffer (alignment / beat count / window / X on the request channel)
            if (u_ddr.s_viol_tot != 0 && !viol_flag) begin
                viol_flag = 1'b1;
                ck(1'b0, "DDR model sniffer reported a violation of the request format");
            end
            // ---- X checks on control outputs
            ck(wl_req_ready !== 1'bx && wl_done_valid !== 1'bx && wl_fault !== 1'bx && wl_progress !== 1'bx &&
               wb_cmd_valid !== 1'bx && wb_bulk_valid !== 1'bx && wb_load_valid !== 1'bx && rq_valid !== 1'bx &&
               rd_ready !== 1'bx && wb_cmd_rsp_ready !== 1'bx && wb_load_done_ready !== 1'bx,
               "X/Z on a control output of the DUT");
            // legacy/bulk exclusivity (author port-fact: the unused channel stays 0)
            if (BULK != 0) ck(wb_load_valid === 1'b0, "wb_load_valid asserted in BULK=1 mode");
            else           ck(wb_bulk_valid === 1'b0, "wb_bulk_valid asserted in BULK=0 mode");

            // ---- fault tracking
            if (wl_fault && !fault_seen) begin
                fault_seen = 1'b1; t_fault = cyc; code_first = wl_fault_code; fault_cnt = fault_cnt + 1;
                ck(^wl_fault_code !== 1'bx, "fault code X");
                ck(wl_fault_code != 8'd0, "fault raised with code 0");
            end else if (fault_seen) begin
                ck(wl_fault === 1'b1, "wl_fault dropped (must be sticky until reset)");
                ck(wl_fault_code === code_first, "wl_fault_code changed after the first fault (first cause must be held)");
            end

            // ---- stability of valid/ready channels (suspended after a fault)
            if (!fault_seen) begin
                if (p_cmd_hold) begin
                    ck(wb_cmd_valid === 1'b1, "wb_cmd_valid dropped before wb_cmd_ready");
                    ck({wb_cmd_op, wb_cmd_owner_tag, wb_cmd_layer_tag, wb_cmd_rows, wb_cmd_words, wb_cmd_load_mode} === p_cmd_pay[1+2+32+32+10+16+2-1:1],
                       "wb_cmd payload changed while waiting for ready");
                end
                if (p_bulk_hold) begin
                    ck(wb_bulk_valid === 1'b1, "wb_bulk_valid dropped before wb_bulk_ready");
                    ck({wb_bulk_owner_tag, wb_bulk_layer_tag, wb_bulk_word_index, wb_bulk_data, wb_bulk_keep, wb_bulk_last} === p_bulk_pay,
                       "wb_bulk payload changed while waiting for ready");
                end
                if (p_load_hold) begin
                    ck(wb_load_valid === 1'b1, "wb_load_valid dropped before wb_load_ready");
                    ck({wb_load_owner_tag, wb_load_layer_tag, wb_load_word_index, wb_load_data, wb_load_last} === p_load_pay,
                       "wb_load payload changed while waiting for ready");
                end
                if (p_rq_hold) begin
                    ck(rq_valid === 1'b1, "rq_valid dropped before rq_ready");
                    ck({rq_addr, rq_beats} === p_rq_pay, "rq payload changed while waiting for ready");
                end
            end
            if (p_done_hold) begin
                ck(wl_done_valid === 1'b1, "wl_done_valid dropped before it was popped");
                ck(wl_done_error === p_done_err, "wl_done_error changed while done pending");
                if (act_op == 2'd2) ck(wl_pf_data === p_pf, "wl_pf_data changed while done pending");
            end else if (pfv && !(act && act_op == 2'd2)) begin
                // author port-fact: the PARAM word stays stable after its pop, through any LOAD_ARM / RELEASE job and
                // idle time, until the next PARAM_FETCH job is accepted
                ck(wl_pf_data === pf_snap,
                   "wl_pf_data changed after its done was popped (author port-fact: stable until the next PARAM job)");
            end

            // ---- request handshake: a new job begins
            if (hs_req) begin
                ck(wl_req_op !== 2'bxx && ^wl_req_row0 !== 1'bx, "job request payload X");
                act = 1'b1; act_op = wl_req_op; act_row0 = wl_req_row0; act_rows = wl_req_rows;
                act_own = wl_req_owner; act_lay = wl_req_layer; act_pad = wl_req_paddr; act_exp_pf = cur_exp_pf;
                t_req = cyc; t_event = cyc; t_last_ddr = cyc; ph = 0;
                rq_cnt = 0; rcv_cnt = 0; out_cnt = 0; bulk_cnt = 0; prog_cnt = 0; cmdhs_cnt = 0;
                n_rqv_since = 0; n_cmdv_since = 0; n_bulkv_since = 0; t_errx = -1; t_cmd0 = 0; t_inj = 0; t_firstbeat = 0;
                if (wl_req_op == 2'd0) begin n_total = 6 * wl_req_rows; n_exp_req = (n_total + 7) / 8; end
                else begin n_total = 0; n_exp_req = (wl_req_op == 2'd2) ? 1 : 0; end
            end

            // ---- activity counters since the request (used by the non-FREE test)
            if (act) begin
                if (rq_valid) n_rqv_since = n_rqv_since + 1;
                if (wb_cmd_valid) n_cmdv_since = n_cmdv_since + 1;
                if (wb_bulk_valid || wb_load_valid) n_bulkv_since = n_bulkv_since + 1;
            end

            // ---- DDR request handshake
            if (hs_rq) begin
                t_event = cyc; t_last_ddr = cyc;
                ck(act, "DDR request issued while no job is active");
                if (act && !(fault_seen && cyc - t_fault > 4)) begin
                    if (act_op == 2'd0) begin
                        exp_a = WSTAGE + 192 * act_row0 + 256 * rq_cnt;
                        exp_n = imin(8, n_total - 8 * rq_cnt);
                        ck(rq_cnt < n_exp_req, "more DDR requests than 6*rows/8");
                        ck(rq_addr === exp_a, "LOAD request address != WSTAGE+192*row0+256*k");
                        ck(rq_beats === exp_n[7:0], "LOAD request beat count != min(8, remaining)");
                        if (rq_addr !== exp_a || rq_beats !== exp_n[7:0])
                            $display("   req#%0d got addr %08h beats %0d, exp addr %08h beats %0d", rq_cnt, rq_addr, rq_beats, exp_a, exp_n);
                    end else if (act_op == 2'd2) begin
                        ck(rq_cnt == 0, "PARAM_FETCH issued more than one DDR request");
                        ck(rq_addr === {act_pad[31:5], 5'd0}, "PARAM request address != paddr & ~31");
                        ck(rq_beats === 8'd5, "PARAM request is not 5 beats");
                        if (rq_addr !== {act_pad[31:5], 5'd0}) $display("   got %08h exp %08h", rq_addr, {act_pad[31:5], 5'd0});
                    end else ck(1'b0, "DDR request during a RELEASE job");
                end
                if (act_op == 2'd0) begin
                    cov_req_load = cov_req_load + 1;
                    if (rq_addr[31:12] != ((rq_addr + {24'd0, rq_beats} * 32 - 1) >> 12)) cov_cross_load = cov_cross_load + 1;
                end else begin
                    cov_req_param = cov_req_param + 1;
                    if (rq_addr[31:12] != ((rq_addr + {24'd0, rq_beats} * 32 - 1) >> 12)) cov_cross_param = cov_cross_param + 1;
                end
                rq_cnt = rq_cnt + 1;
                out_cnt = out_cnt + 1;
                if (out_cnt > cov_maxout) cov_maxout = out_cnt;
                ck(out_cnt <= MAX_OUT, "more than 4 DDR requests outstanding");
            end

            // ---- DDR beat transferred to the DUT
            if (hs_rd) begin
                t_event = cyc; t_last_ddr = cyc;
                if (rcv_cnt == 0) t_firstbeat = cyc;
                rcv_cnt = rcv_cnt + 1;
                if (rd_error && t_errx < 0) t_errx = cyc;
                if (rd_last) begin
                    out_cnt = out_cnt - 1;
                    if (out_cnt < 0) out_cnt = 0;
                end
            end

            // (non-blocking: the hold wires feed the DUT/bank inputs, so they must change after the edge)
            if (rsp_hold_cnt > 0) rsp_hold_cnt <= rsp_hold_cnt - 1;
            if (ld_hold_cnt > 0) ld_hold_cnt <= ld_hold_cnt - 1;
            // ---- bank command handshake
            if (hs_cmd) begin
                t_event = cyc;
                if (rsp_delay_len > 0 && wb_cmd_op == rsp_delay_sel) rsp_hold_cnt <= rsp_delay_len;
                cmdhs_cnt = cmdhs_cnt + 1;
                if (cmdhs_cnt == 1) t_cmd0 = cyc;
                ck(act, "bank command issued while no job is active");
                case (wb_cmd_op)
                    2'd0: begin
                        ck(act_op == 2'd0, "bank LOAD command outside a LOAD_ARM job");
                        ck(ph == 0, "bank LOAD command issued twice / not first");
                        ck(wb_cmd_rows === act_rows, "LOAD cmd rows != wl_req_rows");
                        ck(wb_cmd_words === 48 * act_rows, "LOAD cmd words != 48*rows");
                        ck(wb_cmd_owner_tag === act_own && wb_cmd_layer_tag === act_lay, "LOAD cmd owner/layer tags != wl_req_owner/layer");
                        ck(wb_cmd_load_mode === ((BULK != 0) ? 2'b01 : 2'b00), "LOAD cmd load_mode");
                        ph = 1;
                    end
                    2'd1: begin
                        ck(act_op == 2'd0, "bank COMPUTE command outside a LOAD_ARM job");
                        ck(ph == 4, "COMPUTE command before the load completed (all beats + load_done popped)");
                        ck(wb_cmd_owner_tag === act_own && wb_cmd_layer_tag === act_lay, "COMPUTE cmd owner/layer tags");
                        ph = 5;
                    end
                    2'd2: begin
                        ck(act_op == 2'd1, "bank RELEASE command outside a RELEASE job");
                        ck(ph == 0, "RELEASE command issued twice");
                        ck(wb_cmd_owner_tag === act_own && wb_cmd_layer_tag === act_lay, "RELEASE cmd owner/layer tags != wl_req_owner/layer");
                        ph = 10;
                    end
                    default: ck(1'b0, "bank ABORT command issued (silent recovery is removed by contract S3.1)");
                endcase
            end
            // cmd_valid must stay low while the weight stream runs (bulk_ready needs !cmd_valid)
            if (act && act_op == 2'd0 && ph == 2 && !fault_seen)
                ck(wb_cmd_valid === 1'b0, "wb_cmd_valid asserted while streaming (bulk_ready requires !cmd_valid)");

            // ---- bank reply popped
            if (hs_rsp) begin
                t_event = cyc;
                ck(act, "bank reply popped while no job is active");
                if (exp_inj && ovr_rsp_hit) t_inj = cyc;
                if (!waive_bank_err && !exp_inj) ck(bk_rsp_error === 4'd0, "real bank answered a loader command with an error");
                case (ph)
                    1:  begin ck(bk_rsp_op === 2'd0, "reply to LOAD has op != 0"); ph = 2; end
                    5:  begin ck(bk_rsp_op === 2'd1, "reply to COMPUTE has op != 1"); ph = 6; end
                    10: begin ck(bk_rsp_op === 2'd2, "reply to RELEASE has op != 2"); ph = 11; end
                    default: ck(1'b0, "bank reply popped in an unexpected phase");
                endcase
            end

            // ---- weight beat / word accepted by the bank
            if (hs_bulk) begin
                t_event = cyc;
                ck(act && act_op == 2'd0 && ph == 2, "weight beat accepted outside the LOAD stream window");
                if (act && act_op == 2'd0) begin
                    k = bulk_cnt;
                    cov_beats_bank = cov_beats_bank + 1;
                    if (BULK != 0) begin
                        row = act_row0 + k / 6; chunk = k % 6;
                        ck(k < n_total, "more weight beats than 6*rows");
                        exp_d = exp_rows[row][256 * chunk +: 256];
                        ck(wb_bulk_data === exp_d, "WEIGHT BEAT DATA != rows192 slice (bulk beat)");
                        if (wb_bulk_data !== exp_d) begin
                            $display("   beat %0d (row %0d chunk %0d): got %h", k, row, chunk, wb_bulk_data);
                            $display("                              exp %h", exp_d);
                        end
                        ck(wb_bulk_word_index === 8 * k, "bulk_word_index != 8*beat");
                        ck(wb_bulk_keep === 32'hFFFF_FFFF, "bulk_keep != all ones");
                        ck(wb_bulk_last === (k == n_total - 1), "bulk_last not exactly on the final beat");
                        ck(wb_bulk_owner_tag === act_own && wb_bulk_layer_tag === act_lay, "bulk owner/layer tags");
                    end else begin
                        row = act_row0 + k / 48; bw = k % 48;
                        ck(k < 8 * n_total, "more weight words than 48*rows");
                        exp_w = exp_rows[row][32 * bw +: 32];
                        ck(wb_load_data === exp_w, "WEIGHT WORD DATA != rows192 slice (legacy word)");
                        if (wb_load_data !== exp_w) $display("   word %0d (row %0d w %0d): got %h exp %h", k, row, bw, wb_load_data, exp_w);
                        ck(wb_load_word_index === k, "load_word_index != word number");
                        ck(wb_load_last === (k == 8 * n_total - 1), "load_last not exactly on the final word");
                        ck(wb_load_owner_tag === act_own && wb_load_layer_tag === act_lay, "load owner/layer tags");
                    end
                    bulk_cnt = bulk_cnt + 1;
                    if ((BULK != 0 && bulk_cnt == n_total) || (BULK == 0 && bulk_cnt == 8 * n_total)) begin
                        ph = 3;
                        if (ld_delay_len > 0) ld_hold_cnt <= ld_delay_len;
                    end
                end
            end
            // bank refusal run bookkeeping (time of the first refused cycle of the current run)
            if ((BULK != 0 && wb_bulk_valid && !wb_bulk_ready) || (BULK == 0 && wb_load_valid && !wb_load_ready)) begin
                if (!p_blk) t_bblk = cyc;
                p_blk = 1'b1;
            end else p_blk = 1'b0;

            // ---- load_done popped
            if (hs_ld) begin
                t_event = cyc;
                ck(act && act_op == 2'd0 && ph == 3, "load_done popped before every weight beat was accepted");
                if (!waive_bank_err && !exp_inj) ck(bk_ld_error === 4'd0, "real bank load_done carries an error");
                if (ph == 3) ph = 4;
            end

            // ---- completion
            if (wl_done_valid && !p_done_valid) begin
                t_done = cyc;
                ck(act, "wl_done_valid while no job is active");
                ck(wl_done_error !== 1'bx, "wl_done_error X");
                if (fault_seen) ck(wl_done_error === 1'b1, "done after a fault must carry error=1");
                else begin
                    ck(wl_done_error === 1'b0, "wl_done_error set without a fault");
                    case (act_op)
                        2'd0: begin
                            ck(ph == 6, "LOAD_ARM done before the COMPUTE reply was popped");
                            ck(bulk_cnt == ((BULK != 0) ? n_total : 8 * n_total), "LOAD_ARM done before all weight beats");
                            ck(rcv_cnt == n_total && out_cnt == 0, "LOAD_ARM done with DDR beats missing/outstanding");
                            ck(bk_state === 3'd3 && bk_rsp_valid === 1'b0, "bank not in COMPUTE (reply popped) at LOAD_ARM done");
                            ck(bk_arows === act_rows && bk_lv === 1'b1, "bank allocated_rows/layer_valid at LOAD_ARM done");
                            ck(bk_fault === 4'd0, "bank fault_code non-zero after a LOAD_ARM");
                            cov_jobs_load = cov_jobs_load + 1;
                            lat = cyc - t_req;
                            nb = (BULK != 0) ? 6 : 48;
                            nrw = act_rows;
                            if (bound_en && lat - nb * nrw > lat_load_max_over) begin
                                lat_load_max_over = lat - nb * nrw; lat_load_max_over_rows = nrw;
                            end
                            if (bound_en) begin
                                bnd = nb * nrw + 24 + bound_lat;
                                ck(lat <= bnd, "LOAD_ARM latency exceeds 6*rows+24+L_first (contract S3.1/S8)");
                                if (lat > bnd) $display("   LOAD_ARM rows=%0d latency %0d > bound %0d", act_rows, lat, bnd);
                                cov_bound = cov_bound + 1;
                            end
                            ck(prog_cnt >= n_total, "fewer progress pulses than DDR beats (one pulse per unit of real work)");
                        end
                        2'd1: begin
                            ck(ph == 11, "RELEASE done before the bank reply was popped");
                            ck(bk_state === 3'd0, "bank not FREE at RELEASE done");
                            ck(bk_owned === 1'b0, "bank still owned at RELEASE done");
                            lat = cyc - t_req;
                            if (bound_en && lat > lat_rel_max) lat_rel_max = lat;
                            if (bound_en) begin
                                ck(lat <= 8, "RELEASE latency exceeds 8 cycles (contract S3.1)");
                                if (lat > 8) $display("   RELEASE latency %0d", lat);
                                cov_bound = cov_bound + 1;
                            end
                            cov_jobs_rel = cov_jobs_rel + 1;
                        end
                        default: begin
                            ck(rq_cnt == 1 && rcv_cnt == 5 && out_cnt == 0, "PARAM done before its 5 DDR beats");
                            ck(wl_pf_data === act_exp_pf, "PARAM_FETCH DATA != params_g12 record (bias/mult/shift)");
                            if (wl_pf_data !== act_exp_pf) begin
                                $display("   paddr %08h got %h", act_pad, wl_pf_data);
                                $display("                  exp %h", act_exp_pf);
                            end
                            ck(cmdhs_cnt == 0, "PARAM_FETCH issued a bank command");
                            lat = cyc - t_req;
                            if (bound_en && lat - bound_lat > lat_param_max_over) lat_param_max_over = lat - bound_lat;
                            if (bound_en) begin
                                ck(lat <= 5 + bound_lat + 6, "PARAM_FETCH latency exceeds 5+L_first+6 (contract S3.1)");
                                if (lat > 5 + bound_lat + 6) $display("   PARAM latency %0d (L=%0d)", lat, bound_lat);
                                cov_bound = cov_bound + 1;
                            end
                            ck(prog_cnt >= 5, "PARAM_FETCH raised fewer than 5 progress pulses");
                            cov_jobs_param = cov_jobs_param + 1;
                        end
                    endcase
                end
            end
            p_done_valid = wl_done_valid;
            if (wl_done_valid) begin
                p_done_err = wl_done_error;
                p_pf = wl_pf_data;
            end
            p_done_hold = wl_done_valid && !wl_done_ready;
            if (hs_done) begin
                if (fault_seen) info_done_after_fault = info_done_after_fault + 1;
                t_pop = cyc; t_event = cyc;
                if (act_op == 2'd1) t_pop_rel = cyc;
                if (act_op == 2'd2 && !fault_seen) begin pfv = 1'b1; pf_snap = wl_pf_data; end
                else pfv = 1'b0;
                act = 1'b0; done_cnt = done_cnt + 1; ph = 0;
            end

            // ---- progress rules
            if (wl_progress === 1'b1) begin
                prog_cnt = prog_cnt + 1;
                cov_prog_cyc = cov_prog_cyc + 1;
                if (!fault_seen)
                    ck(cyc - t_event <= PROG_SLACK, "synthetic progress pulse (no real work within 8 cycles; S1.4)");
            end

            if (fault_seen && wl_req_ready) info_rdy_faulted = info_rdy_faulted + 1;
            if (wl_done_valid && wl_req_ready) info_rdy_done_pend = info_rdy_done_pend + 1;
            if (!act && !fault_seen && rd_ready === 1'b0) info_rdq_idle_low = info_rdq_idle_low + 1;
            // ---- activity while idle / after a fault
            if (!act && !fault_seen) begin
                ck(!wb_cmd_valid && !wb_bulk_valid && !wb_load_valid && !rq_valid, "DUT drives a request/command while no job is active");
                ck(!wl_done_valid || hs_done, "wl_done_valid without an active job");
            end
            if (fault_seen && cyc - t_fault > 4 && post_fault_quiet_en) begin
                ck(!hs_rq && !hs_cmd && !hs_bulk, "DUT keeps issuing (DDR request / bank command / weight beat) more than 4 cycles after the fault");
            end

            // ---- save for the next cycle
            bulk_cnt_n <= bulk_cnt;
            p_cmd_hold = wb_cmd_valid && !wb_cmd_ready;
            p_cmd_pay[1+2+32+32+10+16+2-1:1] = {wb_cmd_op, wb_cmd_owner_tag, wb_cmd_layer_tag, wb_cmd_rows, wb_cmd_words, wb_cmd_load_mode};
            p_bulk_hold = (BULK != 0) && wb_bulk_valid && !wb_bulk_ready;
            p_bulk_pay = {wb_bulk_owner_tag, wb_bulk_layer_tag, wb_bulk_word_index, wb_bulk_data, wb_bulk_keep, wb_bulk_last};
            p_load_hold = (BULK == 0) && wb_load_valid && !wb_load_ready;
            p_load_pay = {wb_load_owner_tag, wb_load_layer_tag, wb_load_word_index, wb_load_data, wb_load_last};
            p_rq_hold = rq_valid && !rq_ready;
            p_rq_pay = {rq_addr, rq_beats};
        end
    end

    // ------------------------------------------------------------------ combinational-dependence probe
    integer gl_n = 0, gl_bad = 0;
    always @(posedge clk) begin : glitch_check
        reg        a_rqv, a_rdy, a_req, a_cmd, a_blk, a_ld, a_dn;
        reg [39:0] a_rqp;
        if (glitch_en && rst_seen && rst_dut_n && rst_cnt > 3 && (cyc % 4 == 0)) begin
            #2.0;
            a_rqv = rq_valid; a_rqp = {rq_addr, rq_beats}; a_rdy = rd_ready; a_req = wl_req_ready;
            a_cmd = wb_cmd_valid; a_blk = wb_bulk_valid; a_ld = wb_load_valid; a_dn = wl_done_valid;
            #1.0;
            gl_rq = 1'b1; gl_rd = 1'b1; gl_cmd = 1'b1; gl_bulk = 1'b1; gl_done = 1'b1; gl_req = 1'b1;
            #0.5;
            gl_n = gl_n + 1;
            ck(rq_valid === a_rqv && {rq_addr, rq_beats} === a_rqp, "rq_valid/addr/beats depend combinationally on rq_ready (must be registered, S2.2)");
            ck(rd_ready === a_rdy, "rd_ready depends combinationally on rd_valid/rd_data/rd_last/rd_error (must be registered, S1.7(b)/S2.2)");
            ck(wl_req_ready === a_req, "wl_req_ready depends combinationally on wl_req_valid");
            if (wl_req_ready !== a_req) $display("   probe: t=%0t a_req=%b now=%b req_valid=%b glitched=%b rst=%b", $time, a_req, wl_req_ready, wl_req_valid, wl_req_valid_d, rst_dut_n);
            ck(wb_cmd_valid === a_cmd, "wb_cmd_valid depends combinationally on wb_cmd_ready");
            ck(wb_bulk_valid === a_blk && wb_load_valid === a_ld, "wb_bulk_valid/wb_load_valid depend combinationally on their ready");
            ck(wl_done_valid === a_dn, "wl_done_valid depends combinationally on wl_done_ready");
            if (rq_valid !== a_rqv || rd_ready !== a_rdy || wl_req_ready !== a_req || wb_cmd_valid !== a_cmd ||
                wb_bulk_valid !== a_blk || wb_load_valid !== a_ld || wl_done_valid !== a_dn) gl_bad = gl_bad + 1;
            #0.5;
            gl_rq = 1'b0; gl_rd = 1'b0; gl_cmd = 1'b0; gl_bulk = 1'b0; gl_done = 1'b0; gl_req = 1'b0;
        end
    end

    // =====================================================================================================
    // SEQUENCER
    // =====================================================================================================
    task tick;
        begin @(posedge clk); #1; end
    endtask

    task ticks;
        input integer n;
        integer i;
        begin for (i = 0; i < n; i = i + 1) tick; end
    endtask

    // reset the DUT, the bank and the DDR model (dp reset); n cycles low
    task do_reset;
        input integer n;
        begin
            // (every sequencer action happens 1 ns after a clock edge; the combinational-dependence probe owns +2..+4 ns)
            wl_req_valid = 1'b0; rb_valid = 1'b0;
            rst_dut_n = 1'b0; rst_bank_n = 1'b0;
            ticks(n);
            rst_dut_n = 1'b1; rst_bank_n = 1'b1;
            ticks(2);
            cov_resets = cov_resets + 1;
            u_ddr.clr;
        end
    endtask

    task clear_knobs;
        begin
            u_ddr.k_err_req = -1; u_ddr.k_err_beat = 0; u_ddr.k_err_mode = 0;
            u_ddr.k_lv_req = -1; u_ddr.k_lv_beat = 0; u_ddr.k_lv_mode = 0;
            u_ddr.k_stop_after = -1; u_ddr.k_slow_at = -1; u_ddr.k_slow_len = 0; u_ddr.k_hold = 1'b0; u_ddr.k_rq_hold = 1'b0;
            ovr_rsp_en = 1'b0; ovr_ld_en = 1'b0; ovr_bs_en = 1'b0; ovr_rsp_opmode = 1'b0;
            bk_block_at = -1; bk_block_len = 0; bk_blk_cnt = 0; bk_blk_done = 1'b0;
            waive_bank_err = 1'b0; exp_inj = 1'b0;
            rsp_delay_len = 0; rsp_hold_cnt = 0; ld_delay_len = 0; ld_hold_cnt = 0;
            bk_per = 0;
        end
    endtask

    task prof_ideal;
        input integer lat;
        begin
            u_ddr.k_rq_pct = 256; u_ddr.k_lat_min = lat; u_ddr.k_lat_max = lat; u_ddr.k_gap_pct = 0; u_ddr.k_gap_max = 1;
            u_ddr.k_junk = 1'b1;
            g_mode = 0; dr_mode = 0; rr_mode = 0;
            bound_en = 1'b1; bound_lat = lat;
            clear_knobs;
        end
    endtask

    // lvl 1 = mild, 2 = harsh
    task prof_random;
        input integer lvl;
        begin
            u_ddr.k_junk = 1'b1;
            u_ddr.k_lat_min = 1; u_ddr.k_lat_max = 24;
            if (lvl == 1) begin
                u_ddr.k_rq_pct = 176; u_ddr.k_gap_pct = 60; u_ddr.k_gap_max = 5;
                g_pct = 30; g_max = 6; gb_pct = 20; gb_max = 12; dr_pct = 160; rr_pct = 180;
            end else begin
                u_ddr.k_rq_pct = 70; u_ddr.k_gap_pct = 140; u_ddr.k_gap_max = 14;
                g_pct = 64; g_max = 20; gb_pct = 60; gb_max = 30; dr_pct = 90; rr_pct = 100;
            end
            g_mode = 1; dr_mode = 1; rr_mode = 1;
            bound_en = 1'b0;
            clear_knobs;
        end
    endtask

    // present a job request (valid held until ready); returns after the handshake edge
    task issue;
        input [1:0]  op;
        input [11:0] row0;
        input [9:0]  rows;
        input [31:0] own;
        input [31:0] lay;
        input [31:0] pad;
        integer n;
        begin
            wl_req_op = op; wl_req_row0 = row0; wl_req_rows = rows; wl_req_owner = own; wl_req_layer = lay; wl_req_paddr = pad;
            wl_req_valid = 1'b1;
            n = 0;
            @(posedge clk);
            while (!wl_req_ready && n < 4000) begin @(posedge clk); n = n + 1; end
            #1;
            wl_req_valid = 1'b0;
            // payload is scrambled when valid is low: the DUT must have latched it
            rs_seq = xs32(rs_seq); wl_req_op = rs_seq[1:0]; wl_req_row0 = rs_seq[23:12]; wl_req_rows = rs_seq[9:0];
            rs_seq = xs32(rs_seq); wl_req_owner = rs_seq; rs_seq = xs32(rs_seq); wl_req_layer = rs_seq;
            rs_seq = xs32(rs_seq); wl_req_paddr = rs_seq;
            if (n >= 4000) ck(1'b0, "DUT never accepted the job request (wl_req_ready stuck low)");
        end
    endtask

    // wait until the job's done was popped, or a fault, or timeout; result in w_res: 1 done, 2 fault, 3 timeout
    integer w_res;
    task wait_end;
        input integer done0;
        input integer tmo;
        integer n;
        begin
            n = 0;
            while (done_cnt == done0 && !fault_seen && n < tmo) begin tick; n = n + 1; end
            // a fault ends the job even when the DUT still delivers a done (error=1) for it
            if (fault_seen) w_res = 2;
            else if (done_cnt != done0) w_res = 1;
            else begin w_res = 3; ck(1'b0, "job timeout (neither done nor fault)"); end
        end
    endtask

    // bank read-back of rows [0,rows) of the layer loaded at absolute row0
    task readback;
        input [11:0] row0;
        input [9:0]  rows;
        input [31:0] own;
        input [31:0] lay;
        integer r, g0, n;
        begin
            rb_base = row0; rb_exp_own = own; rb_exp_lay = lay;
            g0 = rb_got;
            for (r = 0; r < rows; r = r + 1) begin
                rb_own = own; rb_lay = lay; rb_row = r; rb_tag = r; rb_valid = 1'b1;
                n = 0;
                @(posedge clk);
                while (!rb_ready && n < 2000) begin @(posedge clk); n = n + 1; end
                #1;
                if (n >= 2000) begin ck(1'b0, "bank rd_ready stuck low during read-back"); r = rows; end
            end
            rb_valid = 1'b0;
            n = 0;
            while (rb_got - g0 < rows && n < 4000) begin tick; n = n + 1; end
            ck(rb_got - g0 == rows, "read-back responses missing");
        end
    endtask

    function [31:0] own_of;
        input [7:0] node;
        begin own_of = {16'h5741, 8'h00, node}; end
    endfunction
    function [31:0] lay_of;
        input [7:0] node;
        begin lay_of = {16'h5742, 8'h00, node}; end
    endfunction

    integer jt_load;
    task job_load;
        input [11:0] row0;
        input [9:0]  rows;
        input [31:0] own;
        input [31:0] lay;
        input        rb;
        integer d0;
        begin
            d0 = done_cnt;
            jt_load = (BULK != 0 ? 600 : 3000) * rows + 40000;
            rs_seq = xs32(rs_seq);
            issue(2'd0, row0, rows, own, lay, rs_seq);            // wl_req_paddr is a don't-care for LOAD_ARM
            wait_end(d0, jt_load);
            if (w_res == 1 && rb) readback(row0, rows, own, lay);
        end
    endtask

    task job_release;
        input [31:0] own;
        input [31:0] lay;
        integer d0;
        begin
            d0 = done_cnt;
            rs_seq = xs32(rs_seq);
            issue(2'd1, 12'd0, 10'd0, own, lay, rs_seq);          // wl_req_paddr is a don't-care for RELEASE
            wait_end(d0, 4000);
        end
    endtask

    task job_param;
        input [31:0]  pad;
        input [743:0] expv;
        integer d0;
        begin
            d0 = done_cnt;
            cur_exp_pf = expv;
            rs_seq = xs32(rs_seq); rs_seq = xs32(rs_seq);
            issue(2'd2, 12'd0, 10'd0, rs_seq, ~rs_seq, pad);      // owner/layer are don't-cares for PARAM_FETCH
            wait_end(d0, 4000 + 3000);
        end
    endtask

    // ------------------------------------------------------------------ the layer sweeps
    reg [63:0] le;
    task run_layer;
        input integer li;
        input        do_param;
        reg [7:0] node;
        reg [11:0] row0;
        reg [9:0] rows;
        reg [7:0] ng;
        integer g;
        begin
            le = lay_tab[li];
            node = le[63:56]; ng = le[47:40]; row0 = le[31:16]; rows = le[9:0];
            job_load(row0, rows, own_of(node), lay_of(node), 1'b1);
            if (w_res == 1) begin
                cov_layers = cov_layers + 1;
                if (do_param) begin
                    for (g = 0; g < ng; g = g + 1) begin
                        job_param(grp_addr[lay_g0[li] + g], grp_pf[lay_g0[li] + g]);
                        cov_groups = cov_groups + 1;
                    end
                end
                job_release(own_of(node), lay_of(node));
            end
        end
    endtask

    task sweep;
        input integer nl;
        input         do_param;
        integer i, li;
        begin
            for (i = 0; i < nl; i = i + 1) begin
                li = (nl >= n_lay) ? i : ((i * n_lay) / nl);
                if (nl < n_lay && i == nl - 1) li = idx_big;     // the 440-row layer is always included
                run_layer(li, do_param);
                if (w_res != 1) begin
                    $display("TB: sweep aborted at layer index %0d", li);
                    i = nl;
                end
            end
        end
    endtask

    // all 411 groups with the bank FREE (PARAM_FETCH does not need the bank), plus the random PARAM jobs
    task param_phase;
        input integer ng;
        input integer nr;
        integer i;
        begin
            for (i = 0; i < ng; i = i + 1) begin
                job_param(grp_addr[i], grp_pf[i]);
                cov_groups = cov_groups + 1;
            end
            for (i = 0; i < nr; i = i + 1) begin
                job_param(rpf_addr[i], rpf_exp[i]);
                cov_rpf = cov_rpf + 1;
            end
        end
    endtask

    // known-good job set used after a reset: proves the DUT and the bank are clean
    task recover_check;
        reg [31:0] o, l;
        begin
            prof_ideal(3);
            bound_en = 1'b0;
            o = 32'hC0DE_0001; l = 32'hC0DE_0002;
            job_load(12'd1015, 10'd4, o, l, 1'b1);
            ck(w_res == 1, "recovery LOAD_ARM after reset failed");
            if (w_res == 1) begin
                job_param(grp_addr[3], grp_pf[3]);
                ck(w_res == 1, "recovery PARAM_FETCH after reset failed");
                job_release(o, l);
                ck(w_res == 1, "recovery RELEASE after reset failed");
                ck(wl_fault === 1'b0, "wl_fault set after the recovery jobs");
            end
        end
    endtask

    // ------------------------------------------------------------------ random LOAD jobs
    task random_jobs;
        input integer n;
        integer i, row0, rows, lvl, r, node_i;
        reg [31:0] o, l;
        begin
            for (i = 0; i < n; i = i + 1) begin
                rs_seq = xs32(rs_seq);
                r = rs_seq[7:0];
                if (r < 128) rows = 1 + rs_seq[15:8] % 16;
                else if (r < 220) rows = 17 + rs_seq[23:16] % 104;
                else rows = 121 + (rs_seq[31:24] % 392);
                rs_seq = xs32(rs_seq);
                row0 = rs_seq[15:0] % (2041 - rows);
                rs_seq = xs32(rs_seq);
                o = rs_seq; rs_seq = xs32(rs_seq); l = rs_seq;
                if (i % 16 == 3) begin o = 32'd0; l = 32'd0; end
                if (i % 16 == 5) begin o = 32'hFFFF_FFFF; l = 32'hFFFF_FFFF; end
                lvl = (i % 3 == 2) ? 2 : 1;
                prof_random(lvl);
                job_load(row0[11:0], rows[9:0], o, l, 1'b1);
                if (w_res == 1) begin
                    if (i % 4 == 0) begin
                        node_i = rs_seq[7:0] % n_rpf;
                        job_param(rpf_addr[node_i], rpf_exp[node_i]);
                        cov_rpf = cov_rpf + 1;
                    end
                    job_release(o, l);
                end else i = n;
            end
        end
    endtask

    // =====================================================================================================
    // FAULT TESTS
    // =====================================================================================================
    task ft_prepare;
        input integer lat;
        begin
            do_reset(6);
            prof_ideal(lat);
            bound_en = 1'b0;
        end
    endtask

    // after a fault test: the fault must stay up, the DUT quiet, then reset + recovery
    task ft_finish;
        integer n;
        begin
            ticks(40);
            ck(wl_fault === 1'b1, "fault not sticky after 40 cycles");
            // a new request after the fault must produce no activity
            wl_req_op = 2'd0; wl_req_row0 = 12'd20; wl_req_rows = 10'd2; wl_req_owner = 32'h1; wl_req_layer = 32'h2;
            wl_req_valid = 1'b1;
            ticks(30);
            wl_req_valid = 1'b0;
            ticks(4);
            do_reset(6);
            ck(wl_fault === 1'b0, "wl_fault not cleared by reset");
            recover_check;
        end
    endtask

    // rd_error test on a LOAD_ARM
    task ft_ddr_err_load;
        input integer rows;
        input integer gbeat;
        input integer mode;
        input integer prof;
        integer d0, lt;
        begin
            ft_prepare(3);
            if (prof == 1) prof_random(1);
            u_ddr.k_err_req = gbeat / 8; u_ddr.k_err_beat = gbeat % 8; u_ddr.k_err_mode = mode;
            d0 = done_cnt;
            issue(2'd0, 12'd10, rows[9:0], 32'hE001, 32'hE002, 32'd0);
            wait_end(d0, 3000);
            ck(w_res == 2, "rd_error: no fault raised");
            if (w_res == 2) begin
                ck(code_first == 8'h07, "rd_error must raise fault 0x07");
                if (code_first != 8'h07) $display("   code 0x%02h", code_first);
                if (t_errx >= 0 && t_fault - t_errx > info_err_lat_max) info_err_lat_max = t_fault - t_errx;
                ck(t_errx >= 0 && t_fault - t_errx <= 4 && t_fault - t_errx >= 0,
                   "fault 0x07 not within 4 cycles of the erroneous beat");
                if (!(t_errx >= 0 && t_fault - t_errx <= 4)) $display("   t_errx=%0d t_fault=%0d", t_errx, t_fault);
            end
            ft_finish;
        end
    endtask

    task ft_ddr_err_param;
        input integer beat;
        input integer mode;
        integer d0;
        begin
            ft_prepare(3);
            u_ddr.k_err_req = 0; u_ddr.k_err_beat = beat; u_ddr.k_err_mode = mode;
            d0 = done_cnt;
            cur_exp_pf = grp_pf[10];
            issue(2'd2, 12'd0, 10'd0, 32'd0, 32'd0, grp_addr[10]);
            wait_end(d0, 3000);
            ck(w_res == 2, "PARAM rd_error: no fault raised");
            if (w_res == 2) begin
                ck(code_first == 8'h07, "PARAM rd_error must raise fault 0x07");
                if (t_errx >= 0 && t_fault - t_errx > info_err_lat_max) info_err_lat_max = t_fault - t_errx;
                ck(t_errx >= 0 && t_fault - t_errx <= 4 && t_fault - t_errx >= 0, "PARAM fault 0x07 not within 4 cycles of the erroneous beat");
            end
            ft_finish;
        end
    endtask

    // DDR stops returning beats after nb beats were presented: 0x07 at DMA_TIMEOUT
    task ft_timeout;
        input integer is_param;
        input integer rows;
        input integer nb;
        integer d0, sil;
        begin
            ft_prepare(3);
            u_ddr.k_stop_after = nb;
            d0 = done_cnt;
            if (is_param) begin
                cur_exp_pf = grp_pf[20];
                issue(2'd2, 12'd0, 10'd0, 32'd0, 32'd0, grp_addr[20]);
            end else issue(2'd0, 12'd30, rows[9:0], 32'hE011, 32'hE012, 32'd0);
            wait_end(d0, 3 * DMA_TO + 200);
            ck(w_res == 2, "no-return: no fault raised");
            if (w_res == 2) begin
                sil = t_fault - t_last_ddr;
                ck(code_first == 8'h07, "no-return timeout must raise fault 0x07");
                ck(sil >= DMA_TO - 4 && sil <= DMA_TO + 24, "0x07 timeout not at ~1,024 cycles after the last DDR activity");
                $display("TB: timeout case param=%0d rows=%0d beats_before_stop=%0d: fault after %0d silent cycles code 0x%02h",
                         is_param, rows, nb, sil, code_first);
            end
            ft_finish;
        end
    endtask

    // slow but legal: a long silence below the timeout must NOT fault
    task ft_slow_ok;
        input integer is_param;
        input integer rows;
        input integer at;
        input integer len;
        integer d0;
        begin
            ft_prepare(3);
            u_ddr.k_slow_at = at; u_ddr.k_slow_len = len;
            bound_en = 1'b0;
            d0 = done_cnt;
            if (is_param) begin
                cur_exp_pf = grp_pf[30];
                issue(2'd2, 12'd0, 10'd0, 32'd0, 32'd0, grp_addr[30]);
                wait_end(d0, 3 * DMA_TO + 400);
            end else begin
                issue(2'd0, 12'd40, rows[9:0], 32'hE021, 32'hE022, 32'd0);
                wait_end(d0, 3 * DMA_TO + 40000);
                if (w_res == 1) readback(12'd40, rows[9:0], 32'hE021, 32'hE022);
            end
            ck(w_res == 1, "slow (but legal) DDR silence caused a fault or hang");
            ck(wl_fault === 1'b0, "fault after a legal silence");
            do_reset(6);
            recover_check;
        end
    endtask

    // the bank refuses weight beats for len cycles (after 'at' accepted beats)
    task ft_bank_block;
        input integer rows;
        input integer at;
        input integer len;
        input integer expect_fault;
        integer d0, bw;
        begin
            ft_prepare(2);
            bk_block_at = at; bk_block_len = len;
            d0 = done_cnt;
            issue(2'd0, 12'd50, rows[9:0], 32'hE031, 32'hE032, 32'd0);
            wait_end(d0, 4000 + 60 * rows);
            if (expect_fault) begin
                ck(w_res == 2, "bank refusing weight beats for >64 cycles: no fault raised");
                if (w_res == 2) begin
                    bw = t_fault - t_bblk;
                    ck(code_first == 8'h09, "bulk refused for 64 cycles must raise fault 0x09");
                    ck(bw >= BANK_TO - 2 && bw <= BANK_TO + 16, "0x09 bank-acceptance timeout not at ~64 cycles of refusal");
                    $display("TB: bank-wait case rows=%0d at=%0d len=%0d: fault after %0d refused cycles code 0x%02h", rows, at, len, bw, code_first);
                end
                ft_finish;
            end else begin
                ck(w_res == 1, "bank refusal below the timeout caused a fault/hang");
                if (w_res == 1) readback(12'd50, rows[9:0], 32'hE031, 32'hE032);
                ck(wl_fault === 1'b0, "fault after a legal bank refusal");
                do_reset(6);
                recover_check;
            end
        end
    endtask

    // error injected into a bank reply seen by the DUT: which = 0 LOAD reply, 1 load_done, 2 COMPUTE reply error,
    // 3 COMPUTE reply wrong op, 4 LOAD reply wrong op
    task ft_bank_err;
        input integer which;
        integer d0;
        begin
            ft_prepare(2);
            exp_inj = 1'b1;
            case (which)
                0: begin ovr_rsp_en = 1'b1; ovr_rsp_sel = 2'd0; ovr_rsp_err = 4'd4; end
                1: begin ovr_ld_en = 1'b1; ovr_ld_err = 4'd6; end
                2: begin ovr_rsp_en = 1'b1; ovr_rsp_sel = 2'd1; ovr_rsp_err = 4'd2; end
                3: begin ovr_rsp_en = 1'b1; ovr_rsp_sel = 2'd1; ovr_rsp_err = 4'd0; ovr_rsp_opmode = 1'b1; ovr_rsp_op = 2'd2; end
                default: begin ovr_rsp_en = 1'b1; ovr_rsp_sel = 2'd0; ovr_rsp_err = 4'd0; ovr_rsp_opmode = 1'b1; ovr_rsp_op = 2'd1; end
            endcase
            d0 = done_cnt;
            issue(2'd0, 12'd60, 10'd5, 32'hE041, 32'hE042, 32'd0);
            wait_end(d0, 4000);
            ck(w_res == 2, "bank error reply: no fault raised");
            if (w_res == 2) begin
                if (which == 3 || which == 4) begin
                    $display("TB: bank reply with wrong op (case %0d) -> fault code 0x%02h", which, code_first);
                    ck(code_first == 8'h09 || code_first == 8'h0B, "bank reply with wrong op must raise 0x09 or 0x0B");
                end
                else
                    ck(code_first == 8'h09, "bank error reply must raise fault 0x09");
                if (which == 0) ck(bulk_cnt == 0, "weight beats pushed after a failed LOAD reply");
                if (which <= 2 || which == 3) ck(t_fault - t_inj <= 16 || t_inj == 0, "fault not raised within 16 cycles of the injected reply");
            end
            ft_finish;
        end
    endtask

    // natural bank errors: RELEASE on a FREE bank / with foreign tags
    task ft_release_err;
        input integer which;
        integer d0;
        begin
            ft_prepare(2);
            waive_bank_err = 1'b1;
            if (which == 0) begin
                d0 = done_cnt;
                issue(2'd1, 12'd0, 10'd0, 32'hE051, 32'hE052, 32'd0);      // bank is FREE: E_STATE
                wait_end(d0, 4000);
            end else begin
                job_load(12'd70, 10'd3, 32'hE061, 32'hE062, 1'b0);
                ck(w_res == 1, "setup LOAD_ARM for the foreign-tag RELEASE test failed");
                waive_bank_err = 1'b1;
                d0 = done_cnt;
                issue(2'd1, 12'd0, 10'd0, (which == 1) ? 32'hE0FF : 32'hE061, (which == 1) ? 32'hE062 : 32'hE0FF, 32'd0);
                wait_end(d0, 4000);
            end
            ck(w_res == 2, "RELEASE rejected by the bank: no fault raised");
            if (w_res == 2) ck(code_first == 8'h09, "bank error reply to RELEASE must raise 0x09");
            ft_finish;
        end
    endtask

    // LOAD_ARM on a non-FREE bank: 0x0B within 4 cycles and no bank command / DDR request
    task ft_nonfree_forced;
        input integer st;
        integer d0;
        begin
            ft_prepare(3);
            ovr_bs_en = 1'b1; ovr_bs = st[2:0];
            d0 = done_cnt;
            issue(2'd0, 12'd80, 10'd3, 32'hE071, 32'hE072, 32'd0);
            wait_end(d0, 400);
            ck(w_res == 2, "LOAD_ARM on a non-FREE bank: no fault raised");
            if (w_res == 2) begin
                ck(code_first == 8'h0B, "non-FREE bank must raise 0x0B");
                if (t_fault - t_req > info_nf_lat_max) info_nf_lat_max = t_fault - t_req;
                ck(t_fault - t_req <= 4, "0x0B not within 4 cycles of the request");
                if (t_fault - t_req > 4) $display("   bank_state=%0d: fault after %0d cycles", st, t_fault - t_req);
            end
            ticks(30);
            ck(n_cmdv_since == 0, "bank command presented although the bank was not FREE");
            ck(n_rqv_since == 0, "DDR request issued although the bank was not FREE");
            ft_finish;
        end
    endtask

    // real bank: the previous node was not RELEASEd -> second LOAD_ARM must fault 0x0B, bank content untouched
    task ft_nonfree_real;
        integer d0, i;
        begin
            ft_prepare(3);
            job_load(12'd100, 10'd6, 32'hE081, 32'hE082, 1'b1);
            ck(w_res == 1, "setup LOAD_ARM failed");
            d0 = done_cnt;
            issue(2'd0, 12'd200, 10'd4, 32'hE083, 32'hE084, 32'd0);
            wait_end(d0, 400);
            ck(w_res == 2, "second LOAD_ARM on a COMPUTE bank: no fault raised");
            if (w_res == 2) begin
                ck(code_first == 8'h0B, "non-FREE (COMPUTE) bank must raise 0x0B");
                if (t_fault - t_req > info_nf_lat_max) info_nf_lat_max = t_fault - t_req;
                ck(t_fault - t_req <= 4, "0x0B not within 4 cycles of the request (real bank)");
            end
            ticks(30);
            ck(n_cmdv_since == 0, "bank command presented on a COMPUTE bank");
            ck(bk_state === 3'd3, "bank state disturbed by the refused LOAD_ARM");
            // DUT-only reset: the bank keeps its content; the first layer must still read back identical
            rst_dut_n = 1'b0; ticks(6); rst_dut_n = 1'b1; ticks(3);
            u_ddr.clr;
            readback(12'd100, 10'd6, 32'hE081, 32'hE082);
            job_release(32'hE081, 32'hE082);
            ck(w_res == 1, "RELEASE after the DUT-only reset failed");
            ck(bk_state === 3'd0, "bank not FREE after the RELEASE");
            do_reset(6);
            recover_check;
        end
    endtask

    // unexpected rd_last: mode 1 early last at beat b of request r, 2 missing last at the final beat of request r
    task ft_last;
        input integer is_param;
        input integer rows;
        input integer r;
        input integer b;
        input integer mode;
        integer d0, lat;
        begin
            ft_prepare(3);
            u_ddr.k_lv_req = r; u_ddr.k_lv_beat = b; u_ddr.k_lv_mode = mode;
            d0 = done_cnt;
            if (is_param) begin
                cur_exp_pf = grp_pf[40];
                issue(2'd2, 12'd0, 10'd0, 32'd0, 32'd0, grp_addr[40]);
            end else issue(2'd0, 12'd90, rows[9:0], 32'hE091, 32'hE092, 32'd0);
            wait_end(d0, 3 * DMA_TO + 400);
            ck(w_res == 2, "rd_last violation: no fault raised");
            if (w_res == 2) begin
                ck(code_first == 8'h0B, "unexpected rd_last position must raise 0x0B");
                if (code_first != 8'h0B) $display("   param=%0d mode=%0d req=%0d beat=%0d -> code 0x%02h", is_param, mode, r, b, code_first);
            end
            ft_finish;
        end
    endtask

    // two fault causes in one job: the first cause must stay in wl_fault_code (also after a DMA time-out window)
    // which 0: rd_error at beat 2 (0x07) then an early rd_last in request 1; 1: early rd_last in request 0 (0x0B) then rd_error
    task ft_double_fault;
        input integer which;
        integer d0;
        begin
            ft_prepare(3);
            if (which == 0) begin
                u_ddr.k_err_req = 0; u_ddr.k_err_beat = 2; u_ddr.k_err_mode = 0;
                u_ddr.k_lv_req = 1;  u_ddr.k_lv_beat = 3; u_ddr.k_lv_mode = 1;
            end else begin
                u_ddr.k_lv_req = 0;  u_ddr.k_lv_beat = 1; u_ddr.k_lv_mode = 1;
                u_ddr.k_err_req = 1; u_ddr.k_err_beat = 0; u_ddr.k_err_mode = 2;
            end
            d0 = done_cnt;
            issue(2'd0, 12'd150, 10'd10, 32'hE0F1, 32'hE0F2, 32'd0);
            wait_end(d0, 3000);
            ck(w_res == 2, "double fault: no fault raised");
            if (w_res == 2) ck(code_first == ((which == 0) ? 8'h07 : 8'h0B), "double fault: the first cause is not reported");
            ticks(1200);
            ck(wl_fault_code === code_first && wl_fault === 1'b1, "fault code changed after later fault conditions / a time-out window");
            ft_finish;
        end
    endtask

    // illegal job fields
    task ft_illegal;
        input [1:0]  op;
        input [9:0]  rows;
        input [7:0]  allow_a;
        input [7:0]  allow_b;
        integer d0;
        begin
            ft_prepare(3);
            waive_bank_err = 1'b1;
            d0 = done_cnt;
            issue(op, 12'd5, rows, 32'hE0A1, 32'hE0A2, (op == 2'd2) ? grp_addr[1] : 32'd0);
            wait_end(d0, 600);
            ck(w_res == 2, "illegal job: no fault raised");
            if (w_res == 2) $display("TB: illegal job op=%0d rows=%0d -> fault code 0x%02h", op, rows, code_first);
            if (w_res == 2) ck(code_first == allow_a || code_first == allow_b, "illegal job raised an unexpected fault code");
            if (w_res == 2 && !(code_first == allow_a || code_first == allow_b)) $display("   op=%0d rows=%0d code 0x%02h", op, rows, code_first);
            ck(bulk_cnt == 0, "weight beats pushed for an illegal job");
            ft_finish;
        end
    endtask

    // the bank accepts weight beats only open of every per cycles for the whole job (rd_ready toggles every cycle)
    task ft_bank_duty;
        input integer per;
        input integer open;
        input integer lat;
        input integer rows;
        integer d0;
        begin
            ft_prepare(lat);
            bound_en = 1'b0;
            bk_per = per; bk_open = open; bk_phase = 0;
            job_load(12'd140, rows[9:0], 32'hE0E1, 32'hE0E2, 1'b1);
            ck(w_res == 1, "periodic bank back-pressure caused a fault, a hang or a data error");
            if (w_res == 1) job_release(32'hE0E1, 32'hE0E2);
            ck(wl_fault === 1'b0, "fault under periodic bank back-pressure");
            bk_per = 0;
            do_reset(6);
            recover_check;
        end
    endtask

    // the request channel is stalled (rq_ready low) for len cycles after the job started: valid/payload held, no fault
    task ft_rq_stall;
        input integer is_param;
        input integer len;
        integer d0;
        begin
            ft_prepare(3);
            bound_en = 1'b0;
            u_ddr.k_rq_hold = 1'b1;
            d0 = done_cnt;
            if (is_param) begin
                cur_exp_pf = grp_pf[60];
                issue(2'd2, 12'd0, 10'd0, 32'd0, 32'd0, grp_addr[60]);
            end else issue(2'd0, 12'd130, 10'd6, 32'hE0D1, 32'hE0D2, 32'd0);
            ticks(len);
            u_ddr.k_rq_hold = 1'b0;
            wait_end(d0, 4000);
            ck(w_res == 1, "a stalled DDR request channel caused a fault or hang");
            if (!is_param && w_res == 1) readback(12'd130, 10'd6, 32'hE0D1, 32'hE0D2);
            ck(wl_fault === 1'b0, "fault after a legal request stall");
            do_reset(6);
            recover_check;
        end
    endtask

    // bank replies delayed by a directed number of cycles (below every timeout): the job must wait, not fault
    // which: 0 LOAD reply, 1 COMPUTE reply, 2 RELEASE reply, 3 load_done
    task ft_reply_delay;
        input integer which;
        input integer len;
        integer d0;
        begin
            ft_prepare(2);
            bound_en = 1'b0;
            case (which)
                0: begin rsp_delay_sel = 0; rsp_delay_len = len; end
                1: begin rsp_delay_sel = 1; rsp_delay_len = len; end
                2: begin rsp_delay_sel = 2; rsp_delay_len = len; end
                default: ld_delay_len = len;
            endcase
            job_load(12'd120, 10'd4, 32'hE0C1, 32'hE0C2, 1'b1);
            ck(w_res == 1, "a delayed bank reply caused a fault or hang (LOAD_ARM)");
            if (w_res == 1) begin
                job_release(32'hE0C1, 32'hE0C2);
                ck(w_res == 1, "a delayed bank reply caused a fault or hang (RELEASE)");
            end
            ck(wl_fault === 1'b0, "fault after a delayed (but legal) bank reply");
            do_reset(6);
            recover_check;
        end
    endtask

    // random soak: every iteration starts from a dp reset and runs a random scenario under a random profile
    // (clean job, job cut by a reset at a random cycle, DDR error at a random beat, PARAM cut by a reset)
    task soak;
        input integer n;
        integer i, kind, rows, row0, d0, cut, eb;
        reg [31:0] o, l;
        begin
            for (i = 0; i < n; i = i + 1) begin
                do_reset(4);
                prof_random(1 + (i % 2));
                rs_seq = xs32(rs_seq); kind = rs_seq[3:0];
                rows = 1 + rs_seq[10:4] % 40;
                row0 = rs_seq[27:12] % (2041 - rows);
                rs_seq = xs32(rs_seq); o = rs_seq; rs_seq = xs32(rs_seq); l = rs_seq;
                if (kind < 6) begin
                    job_load(row0[11:0], rows[9:0], o, l, 1'b1);
                    if (w_res == 1) job_release(o, l);
                    ck(w_res == 1, "soak: clean job failed");
                end else if (kind < 10) begin
                    d0 = done_cnt;
                    issue(2'd0, row0[11:0], rows[9:0], o, l, 32'd0);
                    rs_seq = xs32(rs_seq);
                    cut = rs_seq[15:0] % (14 * rows + 90);
                    ticks(cut);
                    do_reset(1 + rs_seq[18:16] % 5);
                    recover_check;
                end else if (kind < 13) begin
                    rs_seq = xs32(rs_seq);
                    eb = rs_seq[15:0] % (6 * rows);
                    u_ddr.k_err_req = eb / 8; u_ddr.k_err_beat = eb % 8; u_ddr.k_err_mode = rs_seq[17:16] % 3;
                    d0 = done_cnt;
                    issue(2'd0, row0[11:0], rows[9:0], o, l, 32'd0);
                    wait_end(d0, 6000 + 400 * rows);
                    ck(w_res == 2 && code_first == 8'h07, "soak: injected rd_error did not raise fault 0x07");
                    ft_finish;
                end else begin
                    rs_seq = xs32(rs_seq);
                    cut = rs_seq[7:0] % (6 + 20);
                    d0 = done_cnt;
                    cur_exp_pf = rpf_exp[rs_seq[15:8] % n_rpf];
                    issue(2'd2, 12'd0, 10'd0, o, l, rpf_addr[rs_seq[15:8] % n_rpf]);
                    ticks(cut);
                    do_reset(1 + rs_seq[18:16] % 5);
                    recover_check;
                end
            end
        end
    endtask

    // =====================================================================================================
    // RESET SWEEPS: reset at every cycle offset k after the handshake (and a few special cases)
    // =====================================================================================================
    // kind: 0 LOAD (rows), 1 PARAM, 2 RELEASE (after a LOAD), 3 LOAD with a rd_error (reset in/after the fault),
    //       4 LOAD with the done held un-popped
    integer rs_t;
    task reset_probe;
        input integer kind;
        input integer rows;
        input integer lat;
        input integer prof;
        input integer k;
        integer d0, tmo;
        reg [31:0] o, l;
        begin
            do_reset(4);
            if (prof == 0) prof_ideal(lat); else prof_random(1);
            bound_en = 1'b0;
            if (kind == 4) begin dr_mode = 2; dr_delay = 60; end
            o = 32'hE0B1; l = 32'hE0B2;
            d0 = done_cnt;
            case (kind)
                0, 3, 4: begin
                    if (kind == 3) begin u_ddr.k_err_req = 0; u_ddr.k_err_beat = 2; u_ddr.k_err_mode = 0; end
                    issue(2'd0, 12'd110, rows[9:0], o, l, 32'd0);
                end
                1: begin cur_exp_pf = grp_pf[50]; issue(2'd2, 12'd0, 10'd0, 32'd0, 32'd0, grp_addr[50]); end
                default: begin
                    // bring the bank to COMPUTE first, then probe the RELEASE
                    job_load(12'd110, rows[9:0], o, l, 1'b0);
                    d0 = done_cnt;
                    issue(2'd1, 12'd0, 10'd0, o, l, 32'd0);
                end
            endcase
            ticks(k);
            rst_dut_n = 1'b0; rst_bank_n = 1'b0;
            ticks(4);
            rst_dut_n = 1'b1; rst_bank_n = 1'b1; ticks(2);
            cov_resets = cov_resets + 1;
            u_ddr.clr;
            // clean state: quiet outputs, no fault, ready again
            ck(wl_fault === 1'b0 && wl_done_valid === 1'b0, "fault/done pending after reset");
            ck(wb_cmd_valid === 1'b0 && wb_bulk_valid === 1'b0 && wb_load_valid === 1'b0 && rq_valid === 1'b0,
               "DUT drives requests/commands right after reset");
            ticks(8);
            ck(wl_req_ready === 1'b1, "wl_req_ready not high 14 cycles after reset");
            recover_check;
        end
    endtask

    task reset_sweep;
        input integer kind;
        input integer rows;
        input integer lat;
        input integer prof;
        input integer kmax;
        integer k;
        begin
            for (k = 0; k <= kmax; k = k + 1) reset_probe(kind, rows, lat, prof, k);
        end
    endtask

    // reset in the same cycle as the request is presented, and while the request is waiting (ready low after fault)
    task reset_special;
        begin
            do_reset(4);
            prof_ideal(4); bound_en = 1'b0;
            wl_req_op = 2'd0; wl_req_row0 = 12'd7; wl_req_rows = 10'd2; wl_req_owner = 32'h11; wl_req_layer = 32'h22;
            wl_req_valid = 1'b1; rst_dut_n = 1'b0; rst_bank_n = 1'b0;
            ticks(3);
            wl_req_valid = 1'b0;
            ck(wl_req_ready === 1'b0, "wl_req_ready high during reset");
            rst_dut_n = 1'b1; rst_bank_n = 1'b1; ticks(10);
            ck(!act && wb_cmd_valid === 1'b0 && rq_valid === 1'b0, "job accepted although the request coincided with reset");
            recover_check;
        end
    endtask

    // =====================================================================================================
    // BACK-TO-BACK / HANDSHAKE CORNERS
    // =====================================================================================================
    task b2b_phase;
        integer i, gap, gap1, d0;
        reg [31:0] o, l;
        begin
            do_reset(6);
            prof_ideal(5);
            for (i = 0; i < 12; i = i + 1) begin
                o = {16'hBB00, 16'(i)}; l = {16'hBB11, 16'(i)};
                job_load(12'd300 + 12'(i * 7), 10'(2 + (i % 5)), o, l, (i % 3 == 0));
                job_release(o, l);
                ck(w_res == 1, "back-to-back RELEASE failed");
                // next LOAD_ARM immediately after the RELEASE done was popped
                job_load(12'd400 + 12'(i * 3), 10'd3, o, l, 1'b1);
                ck(w_res == 1, "back-to-back LOAD_ARM after RELEASE failed");
                gap = t_cmd0 - t_pop_rel;
                gap1 = t_req - t_pop_rel;
                ck(gap <= 12, "RELEASE->LOAD_ARM: first bank command later than 12 cycles after the RELEASE done");
                ck(gap1 <= 12, "RELEASE->LOAD_ARM: request accepted later than 12 cycles after the RELEASE done");
                if (i == 0) $display("TB: RELEASE done -> LOAD request accepted %0d cycles, -> first bank command %0d cycles", gap1, gap);
                job_release(o, l);
            end
            // done held un-popped for a long time: payload stays stable, then pops normally
            dr_mode = 2; dr_delay = 80;
            job_param(grp_addr[7], grp_pf[7]);
            ck(w_res == 1, "PARAM with a slow done pop failed");
            job_load(12'd500, 10'd2, 32'hBB91, 32'hBB92, 1'b1);
            ck(w_res == 1, "LOAD_ARM with a slow done pop failed");
            job_release(32'hBB91, 32'hBB92);
            dr_mode = 1; dr_pct = 40;
            for (i = 0; i < 8; i = i + 1) begin
                job_param(grp_addr[100 + i], grp_pf[100 + i]);
                ck(w_res == 1, "PARAM with random done_ready failed");
            end
            dr_mode = 0;
            // the bank must not be left owned
            ck(bk_state === 3'd0, "bank not FREE after the back-to-back phase");
        end
    endtask

    // =====================================================================================================
    // MAIN PROGRAM
    // =====================================================================================================
    integer i0, nl, nrj, nrpf;
    reg [31:0] seedv;
    initial begin : main
        // ---- plusargs
        if (!$value$plusargs("VECDIR=%s", vecdir)) begin
            if (!$value$plusargs("HEXDIR=%s", vecdir)) begin
                $display("TB: missing +VECDIR=<vector directory of p10_wl_ref.py>");
                $display("TB_P10_WEIGHT_LOADER: FAIL checks=0 errors=1");
                $fatal(1, "missing +VECDIR");
            end
        end
        if (!$value$plusargs("SEED=%d", seed_arg)) seed_arg = 1;
        if (!$value$plusargs("NLAYERS=%d", nlayers_arg)) nlayers_arg = 70;
        if (!$value$plusargs("PHASES=%h", phases)) phases = 32'h0000_01ff;
        quick = $test$plusargs("QUICK");
        stopfail = $test$plusargs("STOPFAIL");
        verbose = $test$plusargs("VERBOSE");
        glitch_en = !$test$plusargs("NOGLITCH");
        seedv = 32'h6A09E667 ^ (seed_arg * 32'h9E3779B1);
        rs_gate = 32'h2545F491 ^ seedv; rs_seq = 32'h9E3779B9 ^ (seedv << 3); rs_rb = 32'h7F4A7C15 ^ (seedv >> 2);
        if (rs_gate == 0) rs_gate = 1; if (rs_seq == 0) rs_seq = 1; if (rs_rb == 0) rs_rb = 1;
        u_ddr.rs = u_ddr.rs ^ seedv; if (u_ddr.rs == 0) u_ddr.rs = 1;

        // ---- idle values
        wl_req_valid = 1'b0; wl_req_op = 2'd0; wl_req_row0 = 12'd0; wl_req_rows = 10'd0; wl_req_owner = 32'd0;
        wl_req_layer = 32'd0; wl_req_paddr = 32'd0; wl_done_ready = 1'b0;
        rb_valid = 1'b0; rb_own = 32'd0; rb_lay = 32'd0; rb_tag = 32'd0; rb_row = 10'd0; rb_rsp_ready = 1'b1;

        // ---- vectors (a missing or short file is a FAIL)
        begin : load_vectors
            integer ii;
            for (ii = 0; ii < 2048; ii = ii + 1) exp_rows[ii] = {1536{1'bx}};
            for (ii = 0; ii < 128; ii = ii + 1) lay_tab[ii] = {64{1'bx}};
            for (ii = 0; ii < 512; ii = ii + 1) begin
                grp_addr[ii] = {32{1'bx}}; grp_pf[ii] = {744{1'bx}}; rpf_addr[ii] = {32{1'bx}}; rpf_exp[ii] = {744{1'bx}};
            end
            for (ii = 0; ii < 16; ii = ii + 1) meta[ii] = {32{1'bx}};
            $sformat(path, "%0s/wli_meta.hex", vecdir);
            fd = $fopen(path, "r"); if (fd == 0) begin vec_ok = 1'b0; $display("TB: cannot open %0s", path); end else $fclose(fd);
            if (vec_ok) $readmemh(path, meta, 0, 13);
            if (vec_ok && (^meta[0] === 1'bx || ^meta[13] === 1'bx)) begin vec_ok = 1'b0; $display("TB: wli_meta.hex short"); end
            if (vec_ok) begin
                n_lay = meta[0]; n_grp = meta[1]; stage_beats = meta[2]; n_rpf = meta[3]; idx_big = meta[9];
                if (meta[8] !== 32'h1020_0000) begin vec_ok = 1'b0; $display("TB: vector stage base %08h != 10200000", meta[8]); end
                $sformat(path, "%0s/wli_rows.hex", vecdir);
                fd = $fopen(path, "r"); if (fd == 0) begin vec_ok = 1'b0; $display("TB: cannot open %0s", path); end else $fclose(fd);
                if (vec_ok) $readmemh(path, exp_rows, 0, 2039);
                $sformat(path, "%0s/wli_layers.hex", vecdir);
                fd = $fopen(path, "r"); if (fd == 0) begin vec_ok = 1'b0; $display("TB: cannot open %0s", path); end else $fclose(fd);
                if (vec_ok) $readmemh(path, lay_tab, 0, n_lay - 1);
                $sformat(path, "%0s/wli_groups.hex", vecdir);
                fd = $fopen(path, "r"); if (fd == 0) begin vec_ok = 1'b0; $display("TB: cannot open %0s", path); end else $fclose(fd);
                if (vec_ok) $readmemh(path, grp_addr, 0, n_grp - 1);
                $sformat(path, "%0s/wli_pf.hex", vecdir);
                fd = $fopen(path, "r"); if (fd == 0) begin vec_ok = 1'b0; $display("TB: cannot open %0s", path); end else $fclose(fd);
                if (vec_ok) $readmemh(path, grp_pf, 0, n_grp - 1);
                $sformat(path, "%0s/wli_rpf_addr.hex", vecdir);
                fd = $fopen(path, "r"); if (fd == 0) begin vec_ok = 1'b0; $display("TB: cannot open %0s", path); end else $fclose(fd);
                if (vec_ok) $readmemh(path, rpf_addr, 0, n_rpf - 1);
                $sformat(path, "%0s/wli_rpf_exp.hex", vecdir);
                fd = $fopen(path, "r"); if (fd == 0) begin vec_ok = 1'b0; $display("TB: cannot open %0s", path); end else $fclose(fd);
                if (vec_ok) $readmemh(path, rpf_exp, 0, n_rpf - 1);
                $sformat(path, "%0s/wli_stage.hex256", vecdir);
                fd = $fopen(path, "r"); if (fd == 0) begin vec_ok = 1'b0; $display("TB: cannot open %0s", path); end else $fclose(fd);
                if (vec_ok) $readmemh(path, u_ddr.mem, 0, stage_beats - 1);
            end
            if (vec_ok) begin
                if (n_lay != 70 || n_grp != 411 || stage_beats != 14102 || n_rpf < 1 || n_rpf > 512) begin
                    vec_ok = 1'b0; $display("TB: meta counts layers=%0d groups=%0d stage_beats=%0d rpf=%0d", n_lay, n_grp, stage_beats, n_rpf);
                end
                if (^exp_rows[2039] === 1'bx || ^lay_tab[n_lay-1] === 1'bx || ^grp_addr[n_grp-1] === 1'bx ||
                    ^grp_pf[n_grp-1] === 1'bx || ^rpf_addr[n_rpf-1] === 1'bx || ^rpf_exp[n_rpf-1] === 1'bx ||
                    ^u_ddr.mem[stage_beats-1] === 1'bx) begin
                    vec_ok = 1'b0; $display("TB: a vector file is shorter than its meta count");
                end
            end
            if (!vec_ok) begin
                $display("TB_P10_WEIGHT_LOADER: FAIL checks=%0d errors=%0d", checks, errors + 1);
                $fatal(1, "vector files missing or short");
            end
        end
        // running group index of every layer
        begin : grp_index
            integer li, acc;
            acc = 0;
            for (li = 0; li < n_lay; li = li + 1) begin
                lay_g0[li] = acc;
                le = lay_tab[li];
                acc = acc + le[47:40];
            end
            ck(acc == n_grp, "group count of the layer table != meta");
        end
        // an alternative weight-stage base moves the image and every absolute PARAM address together
        begin : shift_addr
            integer ii;
            for (ii = 0; ii < n_grp; ii = ii + 1) grp_addr[ii] = grp_addr[ii] + WSHIFT;
            for (ii = 0; ii < n_rpf; ii = ii + 1) rpf_addr[ii] = rpf_addr[ii] + WSHIFT;
        end
        // data-path self-check of the TB: the DDR image must reproduce every expected row and every PARAM word
        begin : selfcheck
            integer r, c, g, bad;
            bad = 0;
            for (r = 0; r < 2040; r = r + 1)
                for (c = 0; c < 6; c = c + 1)
                    if (u_ddr.mem[6*r + c] !== exp_rows[r][256*c +: 256]) bad = bad + 1;
            ck(bad == 0, "TB self-check: DDR image != expected rows");
            bad = 0;
            for (g = 0; g < n_grp; g = g + 1)
                if (pf_from_mem(grp_addr[g]) !== grp_pf[g]) bad = bad + 1;
            ck(bad == 0, "TB self-check: PARAM words decoded from the DDR image != wli_pf.hex");
            bad = 0;
            for (g = 0; g < n_rpf; g = g + 1)
                if (pf_from_mem(rpf_addr[g]) !== rpf_exp[g]) bad = bad + 1;
            ck(bad == 0, "TB self-check: random PARAM words decoded from the image != wli_rpf_exp.hex");
        end

        // ---- reset
        $display("TB: start BULK=%0d WSTAGE=%08h seed=%0d nlayers=%0d phases=%02h quick=%0d vecdir=%0s", BULK, WSTAGE, seed_arg,
                 nlayers_arg, phases, quick, vecdir);
        nl = nlayers_arg; if (nl > n_lay) nl = n_lay; if (nl < 1) nl = 1;
        if (quick && nlayers_arg == 70) nl = 9;
        nrj = quick ? 8 : 40;
        nrpf = quick ? 24 : n_rpf;
        prof_ideal(1);
        rst_dut_n = 1'b0; rst_bank_n = 1'b0;
        ticks(8);
        rst_dut_n = 1'b1; rst_bank_n = 1'b1;
        ticks(8);
        ck(wl_req_ready === 1'b1, "wl_req_ready not high after the power-up reset");
        ck(wl_fault === 1'b0 && wl_done_valid === 1'b0 && wb_cmd_valid === 1'b0 && wb_bulk_valid === 1'b0 &&
           wb_load_valid === 1'b0 && rq_valid === 1'b0 && wl_progress === 1'b0, "outputs not idle after the power-up reset");
        ck(bk_state === 3'd0, "bank not FREE after reset");
        // idle soak: an idle loader raises no progress pulse and drives nothing (monitor rules)
        ticks(300);

        // ---- phase 0: ideal sweep, latency 1, all bounds
        if (phases[0]) begin
            $display("TB: phase 0 ideal sweep (L=1) ...");
            prof_ideal(1);
            sweep(nl, 1'b1);
            ck(w_res == 1, "ideal sweep L=1 incomplete");
            ticks(200);                              // idle soak between jobs
        end
        // ---- phase 1: ideal sweep, latency 16
        if (phases[1]) begin
            $display("TB: phase 1 ideal sweep (L=16) ...");
            prof_ideal(16);
            sweep(nl, 1'b1);
            ck(w_res == 1, "ideal sweep L=16 incomplete");
            // L=24 is outside the envelope of the cycle bound: 4 outstanding requests x 8 beats = 32 beats in flight
            // = L + 8 with zero issue lag; the run is functional only (no bound)
            prof_ideal(24);
            bound_en = 1'b0;
            run_layer(idx_big, 1'b1);
            ck(w_res == 1, "440-row layer with L=24 incomplete");
        end
        // ---- phase 2: random profile sweep (random DDR latency 0..24, request-ready, gaps, bank gating, junk bus)
        if (phases[2]) begin
            $display("TB: phase 2 random sweep ...");
            prof_random(1);
            sweep(nl, 1'b1);
            ck(w_res == 1, "random sweep incomplete");
            prof_random(2);
            run_layer(idx_big, 1'b1);
            ck(w_res == 1, "440-row layer under the harsh random profile incomplete");
        end
        // ---- phase 3: PARAM_FETCH with the bank FREE: all groups + random 16-byte aligned records
        if (phases[3]) begin
            $display("TB: phase 3 PARAM sweeps ...");
            do_reset(6);
            prof_ideal(1);
            param_phase(quick ? 24 : n_grp, quick ? 16 : 0);
            prof_random(1);
            param_phase(quick ? 24 : n_grp, nrpf);
            prof_random(2);
            param_phase(0, nrpf);
        end
        // ---- phase 4: corner and random LOAD jobs
        if (phases[4]) begin
            $display("TB: phase 4 corner/random LOAD jobs ...");
            do_reset(6);
            prof_ideal(1);
            job_load(12'd0, 10'd1, 32'hA001, 32'hA002, 1'b1); ck(w_res == 1, "rows=1 at row 0");
            job_release(32'hA001, 32'hA002);
            job_load(12'd2039, 10'd1, 32'hA003, 32'hA004, 1'b1); ck(w_res == 1, "rows=1 at the last row (2039)");
            job_release(32'hA003, 32'hA004);
            if (!quick) begin
                job_load(12'd0, 10'd512, 32'hA005, 32'hA006, 1'b1); ck(w_res == 1, "rows=512 from row 0");
                job_release(32'hA005, 32'hA006);
                job_load(12'd1528, 10'd512, 32'hA007, 32'hA008, 1'b1); ck(w_res == 1, "rows=512 up to the last row");
                job_release(32'hA007, 32'hA008);
            end
            job_load(12'd1018 - 12'd3, 10'd6, 32'hA009, 32'hA00A, 1'b1); ck(w_res == 1, "rows across a model boundary");
            job_release(32'hA009, 32'hA00A);
            random_jobs(nrj);
            ck(w_res == 1, "random LOAD jobs incomplete");
        end
        // ---- phase 5: back-to-back and handshake corners
        if (phases[5]) begin
            $display("TB: phase 5 back-to-back ...");
            b2b_phase;
        end
        // ---- phase 6: fault tests
        if (phases[6]) begin
            $display("TB: phase 6 fault tests ...");
            // DDR errors: first / mid / last beat of the job, every extent
            ft_ddr_err_load(3, 0, 0, 0);
            ft_ddr_err_load(10, 20, 0, 0);
            ft_ddr_err_load(10, 20, 1, 1);
            ft_ddr_err_load(10, 8, 2, 0);
            ft_ddr_err_load(4, 23, 0, 0);          // the very last beat of the job
            ft_ddr_err_load(4, 7, 0, 1);           // last beat of the first request
            ft_ddr_err_load(1, 5, 0, 0);
            ft_ddr_err_param(0, 0);
            ft_ddr_err_param(2, 1);
            ft_ddr_err_param(4, 0);
            // DDR silence: 0x07 at 1,024
            ft_timeout(0, 4, 0);
            ft_timeout(0, 4, 5);
            ft_timeout(0, 10, 8);
            ft_timeout(0, 4, 23);                  // one beat short
            ft_timeout(1, 0, 0);
            ft_timeout(1, 0, 3);
            ft_slow_ok(0, 4, 0, 990);
            ft_slow_ok(0, 10, 27, 990);
            ft_slow_ok(1, 0, 2, 990);
            // bank refusing weight beats
            ft_bank_block(10, 12, 40, 0);
            ft_bank_block(10, 12, 58, 0);
            ft_bank_block(10, 12, 300, 1);
            ft_bank_block(10, 0, 300, 1);
            // periodic bank acceptance (rd_ready toggles every cycle while the DDR streams at full rate)
            ft_bank_duty(2, 1, 1, 20);
            ft_bank_duty(3, 1, 1, 20);
            ft_bank_duty(4, 3, 2, 20);
            ft_bank_duty(5, 2, 16, 20);
            ft_bank_duty(2, 1, 1, 7);
            // DDR request channel stalled (legal): valid and payload are held
            ft_rq_stall(0, 300);
            ft_rq_stall(1, 300);
            // bank replies delayed (legal): the loader waits
            ft_reply_delay(0, 40);
            ft_reply_delay(1, 40);
            ft_reply_delay(2, 40);
            ft_reply_delay(3, 40);
            // bank errors
            ft_bank_err(0);
            ft_bank_err(1);
            ft_bank_err(2);
            ft_bank_err(3);
            ft_bank_err(4);
            ft_release_err(0);
            ft_release_err(1);
            ft_release_err(2);
            // non-FREE bank
            ft_nonfree_forced(1);
            ft_nonfree_forced(2);
            ft_nonfree_forced(3);
            ft_nonfree_forced(4);
            ft_nonfree_forced(5);
            ft_nonfree_forced(6);
            ft_nonfree_forced(7);
            ft_nonfree_real;
            // rd_last violations
            ft_last(0, 4, 0, 3, 1);
            ft_last(0, 4, 1, 0, 1);
            ft_last(0, 10, 0, 7, 2);
            ft_last(0, 4, 2, 0, 2);
            ft_last(1, 0, 0, 2, 1);
            ft_last(1, 0, 0, 0, 2);
            // two causes in one job: the first one is kept
            ft_double_fault(0);
            ft_double_fault(1);
            // illegal jobs
            ft_illegal(2'd3, 10'd2, 8'h0B, 8'h0B);
            ft_illegal(2'd0, 10'd0, 8'h02, 8'h09);
            ft_illegal(2'd0, 10'd513, 8'h02, 8'h09);
            ft_illegal(2'd0, 10'd1023, 8'h02, 8'h09);
        end
        // ---- phase 7: reset in every state
        if (phases[7]) begin
            $display("TB: phase 7 reset sweeps ...");
            reset_special;
            reset_sweep(0, 2, 1, 0, quick ? 24 : 40);
            reset_sweep(0, 2, 7, 0, quick ? 24 : 70);
            reset_sweep(0, 3, 4, 1, quick ? 20 : 90);
            reset_sweep(1, 0, 2, 0, quick ? 20 : 28);
            reset_sweep(1, 0, 9, 1, quick ? 10 : 50);
            reset_sweep(2, 2, 1, 0, quick ? 14 : 20);
            reset_sweep(3, 4, 2, 0, quick ? 14 : 24);
            reset_sweep(4, 2, 1, 0, quick ? 24 : 80);
        end

        // ---- phase 8: random soak
        if (phases[8]) begin
            $display("TB: phase 8 random soak ...");
            soak(quick ? 24 : 160);
        end

        // ---- final
        ticks(20);
        $display("WL-COV: layers_loaded=%0d rows_readback=%0d groups_fetched=%0d random_param=%0d jobs(load/param/release)=%0d/%0d/%0d",
                 cov_layers, cov_rows_rb, cov_groups, cov_rpf, cov_jobs_load, cov_jobs_param, cov_jobs_rel);
        $display("WL-COV: ddr_requests load=%0d (4KiB-crossing %0d) param=%0d (4KiB-crossing %0d) max_outstanding=%0d bank_beats=%0d bound_checks=%0d resets=%0d faults_seen=%0d",
                 cov_req_load, cov_cross_load, cov_req_param, cov_cross_param, cov_maxout, cov_beats_bank, cov_bound, cov_resets, fault_cnt);
        $display("WL-COV: ddr_model viol=%0d max_queue=%0d progress_cycles=%0d comb_probes=%0d comb_dependencies=%0d",
                 u_ddr.s_viol_tot, u_ddr.s_maxq, cov_prog_cyc, gl_n, gl_bad);
        $display("WL-INFO: done_after_fault=%0d (each checked to carry error=1) wl_req_ready_high_cycles_while_faulted=%0d",
                 info_done_after_fault, info_rdy_faulted);
        $display("WL-INFO: wl_req_ready high while a done is pending = %0d cycles; rd_ready low while idle = %0d cycles",
                 info_rdy_done_pend, info_rdq_idle_low);
        $display("WL-INFO: max latency rd_error beat -> wl_fault = %0d cycles (limit 4); non-FREE request -> wl_fault = %0d cycles (limit 4)",
                 info_err_lat_max, info_nf_lat_max);
        $display("WL-LAT: LOAD_ARM max overhead over %0d*rows = %0d cycles (rows=%0d), RELEASE max %0d cycles, PARAM max overhead over L = %0d cycles",
                 (BULK != 0) ? 6 : 48, lat_load_max_over, lat_load_max_over_rows, lat_rel_max, lat_param_max_over);
        ck(u_ddr.s_viol_tot == 0, "DDR model sniffer reported violations (alignment / beat count / window / X)");
        if (phases[0] && phases[3] && nlayers_arg == 70 && !quick) begin
            ck(cov_cross_load >= 46, "fewer than 46 4-KiB-crossing weight requests were exercised (contract S2.1)");
            ck(cov_maxout == MAX_OUT, "the DUT never used 4 outstanding DDR requests");
        end
        if (errors == 0) begin
            $display("TB_P10_WEIGHT_LOADER: PASS checks=%0d errors=0", checks);
            $finish;
        end else begin
            fail_now;
        end
    end
endmodule
