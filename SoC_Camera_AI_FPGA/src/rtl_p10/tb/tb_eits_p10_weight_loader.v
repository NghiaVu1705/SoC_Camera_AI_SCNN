// Author smoke testbench of eits_p10_weight_loader (RTL Plan P12-03, Verification Plan VM-14,
// contract S3.1 test plan).  Self-checking, fixed seeds, prints
//   TB_P10_WEIGHT_LOADER: PASS checks=N errors=0      or      TB_P10_WEIGHT_LOADER: FAIL ...
// and ends every failure with $fatal (non-zero exit status).
//
// DUT environment:
//   * the REAL canonical eits_weight_bank_core (BULK256 mode, or LEGACY32 with -P ...BULK=0) on the
//     vendor BSRAM model prim_sim.v (GSR instance below), no behavioural bank;
//   * an engine-master DDR model written here: the weight stage image 0x1020_0000 (stage.hex256 of
//     gen_p10_program.py) in a 16 K x 256-bit array, random request ready, random first-beat latency,
//     random gaps between beats, in-order return, rd_error/rd_last/hang injection, 4 KiB straddling
//     requests accepted, and a sniffer that checks every request (32-B alignment, 1..16 beats, inside the
//     stage image, exact address/length sequence of the job, at most 4 requests outstanding, nothing
//     after a fault);
//   * a thin bank shim (error / stall injection between loader and bank) that is transparent unless a
//     directed test switches it on.
//
// Test programme (each part prints its result lines):
//   A  ideal DDR (first beat after 12 cycles, 1 beat/cycle): all 70 conv-like layers = LOAD_ARM, every
//      row read back through the bank rd port and compared with the rows192 slice of the program bundle
//      (2,040 rows, 391,680 B), all 411 PARAM_FETCH groups compared with params_g12 (during the read-back),
//      RELEASE; cycle bounds LOAD_ARM <= 6*rows+24+L_first (48*rows with BULK=0), PARAM <= 5+L_first+6,
//      RELEASE <= 8, RELEASE->LOAD_ARM gap <= 12; request statistics against the vector tool
//      (1,548 requests, 46 crossing 4 KiB; 13 of 411 param requests crossing)
//   B  random DDR (latency 0..24, request ready 50 %, beat gaps, random bank bulk gate): same read-back
//   C  directed: non-FREE bank (0x0B, no bank command), rd_error (0x07 within 4 cycles; also with a request
//      pending and a bank load error in the middle of the stream), no-return timeout (0x07 at 1,024; also when
//      the mux never accepts the request), bulk delayed 40 cycles / refused 100 cycles, bank reply/load_done/
//      command stalls, bank error replies, RELEASE refused by the bank, bad jobs (rows 0/513/1023, misaligned
//      PARAM, reserved op), wrong rd_last position, stray beat, long legal latency, done held, request while
//      busy (payload scrambled after the handshake), 1..9/512-row and last-row loads, 440-row layer bound
//   D  reset in every FSM state (8-cycle and 1-cycle reset, with the DDR model aborted like ddr_mux does),
//      clean recovery job after each
//
// Parameters: BULK (default 1; iverilog -P tb_eits_p10_weight_loader.BULK=0 selects the LEGACY32 serialiser),
// BASE_OFFSET (default 0; moves the weight stage by a multiple of 4 KiB to prove the WSTAGE_BASE parameter).
//
// Required plusarg: +VECDIR=<dir> written by tools/weight_loader_vectors.py (wl_stage.hex256, wl_exp_rows.hex,
// wl_layers.hex, wl_pf_addr.hex, wl_exp_pf.hex, wl_meta.hex).  No default: a missing plusarg or file is a FAIL.
// Optional: +SEED=<n> (default 1), +NLAYERS=<n> (limit the layers of phases A/B, default all),
// +QUICK (skip phase B and the 1-cycle reset repeat), +STOPFAIL (stop at the first failing check), +VERBOSE.

`timescale 1ns/1ps

module tb_eits_p10_weight_loader;

    parameter integer BULK = 1;
    parameter [31:0]  BASE_OFFSET = 32'd0;      // moves the weight stage (multiple of 4 KiB): proves the WSTAGE_BASE parameter

    localparam [31:0] WSTAGE_BASE = 32'h1020_0000 + BASE_OFFSET;
    localparam integer DMA_TO     = 1024;
    localparam integer BANK_TO    = 64;
    localparam integer MEMBEATS   = 16384;
    localparam integer NROWS_ALL  = 2040;
    localparam integer NGRP_ALL   = 411;
    localparam integer NLAY_ALL   = 70;
    localparam integer MAXCYC     = 80000000;

    // encodings of the DUT FSM (hierarchical probes only)
    localparam [3:0] S_IDLE = 4'd0, S_CHK = 4'd1, S_CMD = 4'd2, S_RSP = 4'd3, S_STREAM = 4'd4,
                     S_LDONE = 4'd5, S_PARAM = 4'd6, S_DONE = 4'd7, S_HALT = 4'd8;

    // ------------------------------------------------------------------ clock, reset, counters
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst_n = 1'b0;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;
    GSR GSR (.GSRI(1'b1));
    integer fault_cyc, stall_cnt, stall_len, gate_at, gate_len, gate_cnt, gate_off_cyc;
    reg     gate_arm, stall_wait_ldone;
    integer cov_skid, cov_rdy_low, cov_rq_stall, cov_bulk_stall, cov_ddr_gap;
    integer n_row_ok, n_pf_ok, n_rst_done;
    integer pf_ov_min, pf_ov_max, rel_min, rel_max;

    integer checks = 0;
    integer errors = 0;
    reg     stop_on_fail = 1'b0;                // +STOPFAIL: end the run at the first failing check (mutation runs)
    task automatic ck(input c, input string what);
        begin
            checks = checks + 1;
            if (c !== 1'b1) begin
                errors = errors + 1;
                if (errors <= 60) $display("TB_P10_WEIGHT_LOADER: CHECK FAIL (%0s) at cycle %0d", what, cyc);
                if (stop_on_fail) begin
                    $display("TB_P10_WEIGHT_LOADER: FAIL checks=%0d errors=%0d (stopped at the first failure)", checks, errors);
                    $fatal(1, "TB_P10_WEIGHT_LOADER: first failure");
                end
            end
        end
    endtask
    task automatic ckv(input c, input string what, input [63:0] got, input [63:0] exp);
        begin
            checks = checks + 1;
            if (c !== 1'b1) begin
                errors = errors + 1;
                if (errors <= 60)
                    $display("TB_P10_WEIGHT_LOADER: CHECK FAIL (%0s) got=%0d (0x%0h) exp=%0d (0x%0h) at cycle %0d",
                             what, got, got, exp, exp, cyc);
                if (stop_on_fail) begin
                    $display("TB_P10_WEIGHT_LOADER: FAIL checks=%0d errors=%0d (stopped at the first failure)", checks, errors);
                    $fatal(1, "TB_P10_WEIGHT_LOADER: first failure");
                end
            end
        end
    endtask
    task automatic fatal_fail(input string why);
        begin
            $display("TB_P10_WEIGHT_LOADER: FAIL %0s (checks=%0d errors=%0d)", why, checks, errors + 1);
            $fatal(1, "TB_P10_WEIGHT_LOADER: %0s", why);
        end
    endtask

    function [31:0] xs(input [31:0] s0);
        reg [31:0] s;
        begin
            s = s0;
            s = s ^ (s << 13);
            s = s ^ (s >> 17);
            s = s ^ (s << 5);
            xs = s;
        end
    endfunction

    // ------------------------------------------------------------------ vectors
    reg [255:0]  ddr_mem   [0:MEMBEATS-1];
    reg [1535:0] exp_row   [0:NROWS_ALL-1];
    reg [743:0]  exp_pf    [0:NGRP_ALL-1];
    reg [31:0]   pf_addr   [0:NGRP_ALL-1];
    reg [95:0]   layer_tab [0:NLAY_ALL-1];
    reg [31:0]   meta      [0:7];
    integer stage_beats;
    string  vecdir;
    integer seed_arg;
    integer nlayers_run;
    reg     quick, verbose;

    task automatic require_file(input string p);
        integer f;
        begin
            f = $fopen(p, "r");
            if (f == 0) begin
                $display("TB_P10_WEIGHT_LOADER: FAIL cannot open vector file %0s", p);
                $fatal(1, "TB_P10_WEIGHT_LOADER: cannot open vector file");
            end
            $fclose(f);
        end
    endtask

    // ------------------------------------------------------------------ DUT and bank wiring
    reg          wl_req_valid;
    wire         wl_req_ready;
    reg  [1:0]   wl_req_op;
    reg  [11:0]  wl_req_row0;
    reg  [9:0]   wl_req_rows;
    reg  [31:0]  wl_req_owner, wl_req_layer, wl_req_paddr;
    wire         wl_done_valid, wl_done_error, wl_fault, wl_progress;
    reg          wl_done_ready;
    wire [743:0] wl_pf_data;
    wire [7:0]   wl_fault_code;

    wire         d_cmd_valid, d_cmd_ready, d_rsp_valid, d_rsp_ready, d_bulk_valid, d_bulk_ready;
    wire [1:0]   d_cmd_op, d_cmd_mode, d_rsp_op;
    wire [31:0]  d_cmd_owner, d_cmd_layer, d_bulk_owner, d_bulk_layer, d_bulk_keep;
    wire [9:0]   d_cmd_rows;
    wire [15:0]  d_cmd_words, d_bulk_idx;
    wire [3:0]   d_rsp_err, d_ld_err;
    wire [255:0] d_bulk_data;
    wire         d_bulk_last, d_load_valid, d_load_ready, d_load_last, d_ld_valid, d_ld_ready;
    wire [31:0]  d_load_owner, d_load_layer, d_load_data;
    wire [15:0]  d_load_idx;
    wire [2:0]   d_bank_state;

    wire         bk_cmd_valid, bk_cmd_ready, bk_rsp_valid, bk_rsp_ready, bk_bulk_valid, bk_bulk_ready;
    wire         bk_load_valid, bk_load_ready, bk_ld_valid, bk_ld_ready;
    wire [1:0]   bk_rsp_op;
    wire [3:0]   bk_rsp_err, bk_ld_err;

    wire         rq_valid, rd_ready;
    reg          rq_ready, rd_valid, rd_last, rd_error;
    wire [31:0]  rq_addr;
    wire [7:0]   rq_beats;
    reg  [255:0] rd_data;

    // bank read port driven by the testbench (stands in for the tile controller)
    reg          rb_valid;
    wire         rb_ready;
    reg  [31:0]  rb_owner, rb_layer, rb_tag;
    reg  [9:0]   rb_row;
    wire         rb_rsp_valid;
    reg          rb_rsp_ready;
    wire [31:0]  rb_rsp_owner, rb_rsp_layer, rb_rsp_tag;
    wire [9:0]   rb_rsp_row;
    wire [3:0]   rb_rsp_err;
    wire [1535:0] rb_rsp_w;
    wire         b_owned, b_layer_valid;
    wire [31:0]  b_owner, b_layer;
    wire [9:0]   b_alloc;
    wire [15:0]  b_expw, b_ldw;
    wire [3:0]   b_fcode;

    eits_p10_weight_loader #(.BULK(BULK), .WSTAGE_BASE(WSTAGE_BASE), .DMA_TIMEOUT(DMA_TO),
                             .BANK_TIMEOUT(BANK_TO), .MAX_OUT(4)) dut (
        .clk(clk), .rst_n(rst_n),
        .wl_req_valid(wl_req_valid), .wl_req_ready(wl_req_ready), .wl_req_op(wl_req_op),
        .wl_req_row0(wl_req_row0), .wl_req_rows(wl_req_rows), .wl_req_owner(wl_req_owner),
        .wl_req_layer(wl_req_layer), .wl_req_paddr(wl_req_paddr),
        .wl_done_valid(wl_done_valid), .wl_done_ready(wl_done_ready), .wl_done_error(wl_done_error),
        .wl_pf_data(wl_pf_data), .wl_fault(wl_fault), .wl_fault_code(wl_fault_code),
        .wl_progress(wl_progress),
        .wb_cmd_valid(d_cmd_valid), .wb_cmd_ready(d_cmd_ready), .wb_cmd_op(d_cmd_op),
        .wb_cmd_owner_tag(d_cmd_owner), .wb_cmd_layer_tag(d_cmd_layer), .wb_cmd_rows(d_cmd_rows),
        .wb_cmd_words(d_cmd_words), .wb_cmd_load_mode(d_cmd_mode),
        .wb_cmd_rsp_valid(d_rsp_valid), .wb_cmd_rsp_ready(d_rsp_ready), .wb_cmd_rsp_op(d_rsp_op),
        .wb_cmd_rsp_error(d_rsp_err),
        .wb_bulk_valid(d_bulk_valid), .wb_bulk_ready(d_bulk_ready), .wb_bulk_owner_tag(d_bulk_owner),
        .wb_bulk_layer_tag(d_bulk_layer), .wb_bulk_word_index(d_bulk_idx), .wb_bulk_data(d_bulk_data),
        .wb_bulk_keep(d_bulk_keep), .wb_bulk_last(d_bulk_last),
        .wb_load_valid(d_load_valid), .wb_load_ready(d_load_ready), .wb_load_owner_tag(d_load_owner),
        .wb_load_layer_tag(d_load_layer), .wb_load_word_index(d_load_idx), .wb_load_data(d_load_data),
        .wb_load_last(d_load_last),
        .wb_load_done_valid(d_ld_valid), .wb_load_done_ready(d_ld_ready), .wb_load_done_error(d_ld_err),
        .wb_bank_state(d_bank_state),
        .rq_valid(rq_valid), .rq_ready(rq_ready), .rq_addr(rq_addr), .rq_beats(rq_beats),
        .rd_valid(rd_valid), .rd_ready(rd_ready), .rd_data(rd_data), .rd_last(rd_last),
        .rd_error(rd_error)
    );

    // ------------------------------------------------------------------ bank shim (transparent by default)
    reg shim_block_cmd, shim_hide_rsp, shim_hide_ld, shim_gate_off, shim_gate_rand;
    reg shim_rsp_err_en, shim_rsp_op_en, shim_ld_err_en;
    reg [1:0] shim_rsp_err_bop, shim_rsp_op_bop;
    integer gate_pct, rng_gate;
    reg gate_rnd;
    wire gate = ~shim_gate_off & gate_rnd;
    // one corrupted stream beat: keep mask (BULK256) or word_index (LEGACY32) of beat `badkeep_at`; the real bank then
    // ends the load with a terminal error while the stream is still running
    reg  shim_badkeep_en;
    integer badkeep_at, bad_cyc;
    wire shim_badkeep_fire = shim_badkeep_en && (dut.pop_cnt_q == badkeep_at);
    wire [31:0] bk_bulk_keep = (shim_badkeep_fire && BULK != 0) ? (d_bulk_keep ^ 32'h0000_0001) : d_bulk_keep;
    wire [15:0] bk_load_idx  = (shim_badkeep_fire && BULK == 0) ? (d_load_idx ^ 16'h0001) : d_load_idx;
    always @(posedge clk)
        if (shim_badkeep_fire && ((d_bulk_valid && bk_bulk_ready) || (d_load_valid && bk_load_ready)) && bad_cyc < 0)
            bad_cyc = cyc;
    wire inj_rsp_err = shim_rsp_err_en && (dut.bop_q == shim_rsp_err_bop);
    wire inj_rsp_op  = shim_rsp_op_en  && (dut.bop_q == shim_rsp_op_bop);
    assign bk_cmd_valid  = d_cmd_valid & ~shim_block_cmd;
    assign d_cmd_ready   = bk_cmd_ready & ~shim_block_cmd;
    assign d_rsp_valid   = bk_rsp_valid & ~shim_hide_rsp;
    assign bk_rsp_ready  = d_rsp_ready & ~shim_hide_rsp;
    assign d_rsp_err     = bk_rsp_err | (inj_rsp_err ? 4'd1 : 4'd0);
    assign d_rsp_op      = inj_rsp_op ? (bk_rsp_op ^ 2'd3) : bk_rsp_op;
    assign bk_bulk_valid = d_bulk_valid & gate;
    assign d_bulk_ready  = bk_bulk_ready & gate;
    assign bk_load_valid = d_load_valid & gate;
    assign d_load_ready  = bk_load_ready & gate;
    assign d_ld_valid    = bk_ld_valid & ~shim_hide_ld;
    assign bk_ld_ready   = d_ld_ready & ~shim_hide_ld;
    assign d_ld_err      = bk_ld_err | (shim_ld_err_en ? 4'd1 : 4'd0);

    always @(posedge clk) begin
        rng_gate = xs(rng_gate);
        gate_rnd <= !shim_gate_rand || ((rng_gate[23:8] % 100) < gate_pct);
    end

    // the real canonical weight bank (LOAD mode from the loader), vendor SP model underneath
    eits_weight_bank_core u_bank (
        .clk(clk), .rst_n(rst_n),
        .cmd_valid(bk_cmd_valid), .cmd_ready(bk_cmd_ready), .cmd_op(d_cmd_op),
        .cmd_owner_tag(d_cmd_owner), .cmd_layer_tag(d_cmd_layer), .cmd_rows(d_cmd_rows),
        .cmd_words(d_cmd_words), .cmd_load_mode(d_cmd_mode),
        .cmd_rsp_valid(bk_rsp_valid), .cmd_rsp_ready(bk_rsp_ready), .cmd_rsp_op(bk_rsp_op),
        .cmd_rsp_owner_tag(), .cmd_rsp_layer_tag(), .cmd_rsp_error(bk_rsp_err),
        .load_valid(bk_load_valid), .load_ready(bk_load_ready), .load_owner_tag(d_load_owner),
        .load_layer_tag(d_load_layer), .load_word_index(bk_load_idx), .load_data(d_load_data),
        .load_last(d_load_last),
        .bulk_valid(bk_bulk_valid), .bulk_ready(bk_bulk_ready), .bulk_owner_tag(d_bulk_owner),
        .bulk_layer_tag(d_bulk_layer), .bulk_word_index(d_bulk_idx), .bulk_data(d_bulk_data),
        .bulk_keep(bk_bulk_keep), .bulk_last(d_bulk_last),
        .load_done_valid(bk_ld_valid), .load_done_ready(bk_ld_ready), .load_done_owner_tag(),
        .load_done_layer_tag(), .load_done_error(bk_ld_err),
        .rd_valid(rb_valid), .rd_ready(rb_ready), .rd_owner_tag(rb_owner), .rd_layer_tag(rb_layer),
        .rd_row(rb_row), .rd_tag(rb_tag),
        .rd_rsp_valid(rb_rsp_valid), .rd_rsp_ready(rb_rsp_ready), .rd_rsp_owner_tag(rb_rsp_owner),
        .rd_rsp_layer_tag(rb_rsp_layer), .rd_rsp_row(rb_rsp_row), .rd_rsp_tag(rb_rsp_tag),
        .rd_rsp_error(rb_rsp_err), .rd_rsp_weights(rb_rsp_w),
        .bank_state(d_bank_state), .owned(b_owned), .owner_tag(b_owner), .layer_tag(b_layer),
        .layer_valid(b_layer_valid), .allocated_rows(b_alloc), .expected_words(b_expw),
        .loaded_words(b_ldw), .fault_code(b_fcode)
    );

    // ------------------------------------------------------------------ engine-master DDR model
    integer cfg_lat_min, cfg_lat_max, cfg_rdy_pct, cfg_gap_pct, cfg_gap_max;
    integer inj_err_req, inj_err_beat, inj_hang_after, inj_last_mode;
    integer job_req_cnt, job_beat_cnt;
    reg     ddr_flush, stray_req;
    integer rng_ddr;
    reg [31:0] q_addr  [0:15];
    integer    q_beats [0:15];
    integer    q_due   [0:15];
    reg        q_err   [0:15];
    integer    q_reqno [0:15];
    integer    q_head, q_tail, q_cnt, cur_idx, gap_cnt;
    reg        ex_en, ex_param;
    reg [31:0] ex_addr;
    integer    ex_left;
    integer    n_req_w, n_req_p, n_cross_w, n_cross_p, n_beats_ret, max_out;
    integer    first_rq_cyc, first_beat_cyc, last_beat_cyc, last_rq_cyc, err_cyc, stray_cyc;
    integer    n_rq_total;
    reg        ov;
    reg [31:0] m_addr;
    integer    m_beats, m_i, m_lat, m_exp;
    reg        m_cross;
    reg [255:0] poison;

    always @(posedge clk) begin : ddr_model
        if (!rst_n || ddr_flush) begin
            q_head = 0; q_tail = 0; q_cnt = 0; cur_idx = 0; gap_cnt = 0;
            rd_valid <= 1'b0; rd_last <= 1'b0; rd_error <= 1'b0; rq_ready <= 1'b0;
        end else begin
            // ---- 1. request handshake (pre-edge values) with the sniffer
            if (rq_valid && rq_ready) begin
                m_addr = rq_addr; m_beats = rq_beats;
                n_rq_total = n_rq_total + 1;
                ck(m_addr[4:0] === 5'd0, "rq: address 32-B aligned");
                ck(m_beats >= 1 && m_beats <= 16, "rq: 1..16 beats");
                ck(m_addr >= WSTAGE_BASE && (m_addr + 32 * m_beats) <= (WSTAGE_BASE + 32 * stage_beats),
                   "rq: inside the weight stage image");
                m_cross = ((m_addr >> 12) != ((m_addr + 32 * m_beats - 1) >> 12));
                if (!ex_en) begin
                    ck(1'b0, "rq: unexpected DDR request (none allowed here)");
                end else if (ex_param) begin
                    ck(m_addr === ex_addr && m_beats == 5, "rq: PARAM request (1 x 5 beats at paddr & ~31)");
                    ex_en = 1'b0;
                    n_req_p = n_req_p + 1;
                    if (m_cross) n_cross_p = n_cross_p + 1;
                end else begin
                    m_exp = (ex_left >= 8) ? 8 : ex_left;
                    ck(m_addr === ex_addr && m_beats == m_exp, "rq: LOAD request sequence (addr, beats)");
                    ex_addr = ex_addr + 256;
                    ex_left = ex_left - m_exp;
                    if (ex_left == 0) ex_en = 1'b0;
                    n_req_w = n_req_w + 1;
                    if (m_cross) n_cross_w = n_cross_w + 1;
                end
                ck(!wl_fault || (cyc <= fault_cyc), "rq: no request after a fault");
                rng_ddr = xs(rng_ddr);
                m_lat = cfg_lat_min + (rng_ddr[23:8] % (cfg_lat_max - cfg_lat_min + 1));
                job_req_cnt = job_req_cnt + 1;
                q_addr[q_tail]  = m_addr;
                q_beats[q_tail] = m_beats;
                q_due[q_tail]   = cyc + m_lat;
                q_err[q_tail]   = (inj_err_req != 0) && (job_req_cnt == inj_err_req);
                q_reqno[q_tail] = job_req_cnt;
                q_tail = (q_tail + 1) % 16;
                q_cnt = q_cnt + 1;
                if (q_cnt > max_out) max_out = q_cnt;
                ck(q_cnt <= 4, "rq: at most 4 requests outstanding");
                if (first_rq_cyc < 0) first_rq_cyc = cyc;
                last_rq_cyc = cyc;
            end
            // ---- 2. beat return (valid held until accepted)
            ov = rd_valid;
            if (ov && rd_ready) begin
                n_beats_ret = n_beats_ret + 1;
                job_beat_cnt = job_beat_cnt + 1;
                if (first_beat_cyc < 0) first_beat_cyc = cyc;
                last_beat_cyc = cyc;
                if (q_cnt > 0) begin
                    if (cur_idx == q_beats[q_head] - 1) begin
                        q_head = (q_head + 1) % 16; q_cnt = q_cnt - 1; cur_idx = 0;
                    end else begin
                        cur_idx = cur_idx + 1;
                    end
                end
                ov = 1'b0;
                if (cfg_gap_pct > 0) begin
                    rng_ddr = xs(rng_ddr);
                    if ((rng_ddr[23:8] % 100) < cfg_gap_pct) begin
                        rng_ddr = xs(rng_ddr);
                        gap_cnt = 1 + (rng_ddr[23:8] % cfg_gap_max);
                    end
                end
            end
            if (!ov) begin
                if (gap_cnt > 0) begin
                    gap_cnt = gap_cnt - 1;
                end else if (q_cnt > 0 && cyc >= q_due[q_head] &&
                             !(inj_hang_after >= 0 && job_beat_cnt >= inj_hang_after)) begin
                    ov = 1'b1;
                    m_i = (q_addr[q_head] - WSTAGE_BASE) >> 5;
                    rd_data <= ((m_i + cur_idx) < MEMBEATS) ? ddr_mem[m_i + cur_idx] : poison;
                    rd_last <= (cur_idx == q_beats[q_head] - 1);
                    if (inj_last_mode == 1 && q_reqno[q_head] == 2 && cur_idx == 3) rd_last <= 1'b1;
                    if (inj_last_mode == 2 && q_reqno[q_head] == 1 && cur_idx == q_beats[q_head] - 1)
                        rd_last <= 1'b0;
                    rd_error <= q_err[q_head] && (inj_err_beat < 0 || cur_idx >= inj_err_beat);
                    if (q_err[q_head] && (inj_err_beat < 0 || cur_idx >= inj_err_beat) && err_cyc < 0)
                        err_cyc = cyc + 1;
                end else if (stray_req && q_cnt == 0) begin
                    ov = 1'b1;
                    rd_data <= poison;
                    rd_last <= 1'b1;
                    rd_error <= 1'b0;
                    stray_req = 1'b0;
                    stray_cyc = cyc + 1;
                end
            end
            rd_valid <= ov;
            // ---- 3. request ready of the next cycle
            rng_ddr = xs(rng_ddr);
            rq_ready <= (q_cnt < 12) && ((rng_ddr[23:8] % 100) < cfg_rdy_pct);
        end
    end

    // ------------------------------------------------------------------ monitors
    reg     fault_seen, p_fault;
    reg     mon_en;
    reg     p_rqv, p_rqr, p_dv, p_dr, p_derr, p_cv, p_cr, p_bv, p_br, p_blast, p_lv, p_lr, p_llast;
    reg [31:0]  p_rqa, p_cown, p_clay, p_ldata;
    reg [7:0]   p_rqb;
    reg [743:0] p_dpf;
    reg [1:0]   p_cop;
    reg [9:0]   p_crows;
    reg [15:0]  p_cwords, p_bidx, p_lidx;
    reg [255:0] p_bdata;
    integer n_cmd_load, n_cmd_comp, n_cmd_rel, n_cmd_hs;
    integer last_rel_hs_cyc, load_cmd_cyc, last_load_cmd_cyc;
    integer beat_exp, word_exp, prog_cnt, quiet_cnt, idle_prog;
    reg     job_active;
    // job registers
    reg [1:0]  j_op;
    reg [11:0] j_row0;
    reg [9:0]  j_rows;
    reg [31:0] j_owner, j_layer, j_paddr;
    reg        bulk_chk_en;

    integer bi;
    always @(posedge clk) begin
        if (!rst_n) begin
            mon_en <= 1'b0;
            p_rqv <= 1'b0; p_dv <= 1'b0; p_cv <= 1'b0; p_bv <= 1'b0; p_lv <= 1'b0; p_fault <= 1'b0;
            quiet_cnt <= 0;
        end else begin
            mon_en <= 1'b1;
            // fault stamp, stickiness
            if (wl_fault && !p_fault) begin
                fault_cyc = cyc;
                fault_seen = 1'b1;
            end
            if (mon_en) ck(!(p_fault && !wl_fault), "wl_fault is sticky until reset");
            p_fault <= wl_fault;
            // request channel (loader -> mux) stable until ready
            if (mon_en && p_rqv && !p_rqr && !wl_fault)
                ck(rq_valid === 1'b1 && rq_addr === p_rqa && rq_beats === p_rqb, "rq payload stable until ready");
            p_rqv <= rq_valid; p_rqr <= rq_ready; p_rqa <= rq_addr; p_rqb <= rq_beats;
            // done channel stable until popped
            if (mon_en && p_dv && !p_dr)
                ck(wl_done_valid === 1'b1 && wl_done_error === p_derr && wl_pf_data === p_dpf,
                   "wl_done payload stable until popped");
            p_dv <= wl_done_valid; p_dr <= wl_done_ready; p_derr <= wl_done_error; p_dpf <= wl_pf_data;
            // bank command stable until ready, never together with a stream beat
            if (mon_en && p_cv && !p_cr && !wl_fault)
                ck(d_cmd_valid === 1'b1 && d_cmd_op === p_cop && d_cmd_owner === p_cown && d_cmd_layer === p_clay &&
                   d_cmd_rows === p_crows && d_cmd_words === p_cwords, "wb_cmd payload stable until ready");
            p_cv <= d_cmd_valid; p_cr <= d_cmd_ready; p_cop <= d_cmd_op; p_cown <= d_cmd_owner;
            p_clay <= d_cmd_layer; p_crows <= d_cmd_rows; p_cwords <= d_cmd_words;
            ck(!(d_cmd_valid && (d_bulk_valid || d_load_valid)) && !(d_bulk_valid && d_load_valid) &&
               ((BULK != 0) ? (d_load_valid === 1'b0) : (d_bulk_valid === 1'b0)),
               "bank port: wb_cmd_valid never together with a stream beat, unused stream tied low");
            if (mon_en && p_bv && !p_br && !wl_fault)
                ck(d_bulk_valid === 1'b1 && d_bulk_data === p_bdata && d_bulk_idx === p_bidx && d_bulk_last === p_blast,
                   "wb_bulk beat stable until accepted");
            p_bv <= d_bulk_valid; p_br <= d_bulk_ready; p_bdata <= d_bulk_data; p_bidx <= d_bulk_idx; p_blast <= d_bulk_last;
            if (mon_en && p_lv && !p_lr && !wl_fault)
                ck(d_load_valid === 1'b1 && d_load_data === p_ldata && d_load_idx === p_lidx && d_load_last === p_llast,
                   "wb_load word stable until accepted");
            p_lv <= d_load_valid; p_lr <= d_load_ready; p_ldata <= d_load_data; p_lidx <= d_load_idx; p_llast <= d_load_last;
            // bank command handshakes
            if (d_cmd_valid && d_cmd_ready) begin
                n_cmd_hs = n_cmd_hs + 1;
                case (d_cmd_op)
                    2'd0: begin
                        n_cmd_load = n_cmd_load + 1; last_load_cmd_cyc = cyc;
                        ck(d_cmd_mode === ((BULK != 0) ? 2'b01 : 2'b00), "LOAD command mode");
                        if (bulk_chk_en) begin
                            ck(d_cmd_rows === j_rows, "LOAD command rows");
                            ck(d_cmd_words === 48 * j_rows, "LOAD command words = 48*rows");
                            ck(d_cmd_owner === j_owner && d_cmd_layer === j_layer, "LOAD command tags");
                        end
                    end
                    2'd1: begin
                        n_cmd_comp = n_cmd_comp + 1;
                        if (bulk_chk_en) ck(d_cmd_owner === j_owner && d_cmd_layer === j_layer, "COMPUTE command tags");
                    end
                    2'd2: begin
                        n_cmd_rel = n_cmd_rel + 1;
                        if (bulk_chk_en) ck(d_cmd_owner === j_owner && d_cmd_layer === j_layer, "RELEASE command tags");
                    end
                    default: ck(1'b0, "bank command op is 0/1/2");
                endcase
            end
            // bulk beats as seen by the bank: index, tags, keep, last and the data itself
            if (bulk_chk_en && bk_bulk_valid && d_bulk_ready) begin
                ck(d_bulk_idx === 8 * beat_exp, "bulk word_index = 8*beat");
                ck(d_bulk_keep === 32'hFFFF_FFFF, "bulk keep all ones");
                ck(d_bulk_owner === j_owner && d_bulk_layer === j_layer, "bulk tags");
                ck(d_bulk_last === (beat_exp == 6 * j_rows - 1), "bulk last only on the final beat");
                ck(d_bulk_data === ddr_mem[6 * j_row0 + beat_exp], "bulk data = DDR beat (order and content)");
                beat_exp = beat_exp + 1;
            end
            if (bulk_chk_en && bk_load_valid && d_load_ready) begin
                ck(d_load_idx === word_exp, "legacy word_index sequence");
                ck(d_load_owner === j_owner && d_load_layer === j_layer, "legacy tags");
                ck(d_load_last === (word_exp == 48 * j_rows - 1), "legacy last only on the final word");
                bi = 6 * j_row0 + (word_exp / 8);
                ck(d_load_data === ddr_mem[bi][32 * (word_exp % 8) +: 32], "legacy data = DDR word");
                word_exp = word_exp + 1;
            end
            // coverage of the stress modes
            if (dut.s_valid_q === 1'b1) cov_skid = cov_skid + 1;
            if (rd_valid === 1'b1 && rd_ready === 1'b0) cov_rdy_low = cov_rdy_low + 1;
            if (rq_valid === 1'b1 && rq_ready === 1'b0) cov_rq_stall = cov_rq_stall + 1;
            if ((d_bulk_valid === 1'b1 && d_bulk_ready === 1'b0) || (d_load_valid === 1'b1 && d_load_ready === 1'b0))
                cov_bulk_stall = cov_bulk_stall + 1;
            if (rd_valid === 1'b0 && dut.out_cnt_q != 3'd0 && dut.state_q == S_STREAM) cov_ddr_gap = cov_ddr_gap + 1;
            // progress pulses only for real work
            if (wl_progress) prog_cnt = prog_cnt + 1;
            if (wl_req_valid || wl_done_valid || rq_valid || rd_valid || d_cmd_valid || d_bulk_valid ||
                d_load_valid || d_rsp_valid || d_ld_valid || !(dut.state_q == S_IDLE))
                quiet_cnt <= 0;
            else
                quiet_cnt <= quiet_cnt + 1;
            if (quiet_cnt > 6 && wl_progress) idle_prog = idle_prog + 1;
        end
    end

    // ------------------------------------------------------------------ helpers: configuration, reset
    task cfg_ideal;
        begin
            cfg_lat_min = 11; cfg_lat_max = 11; cfg_rdy_pct = 100; cfg_gap_pct = 0; cfg_gap_max = 3;
            shim_gate_rand = 1'b0; gate_pct = 100;
        end
    endtask
    task cfg_random;
        begin
            cfg_lat_min = 0; cfg_lat_max = 24; cfg_rdy_pct = 50; cfg_gap_pct = 20; cfg_gap_max = 3;
            shim_gate_rand = 1'b1; gate_pct = 75;
        end
    endtask
    task clear_injections;
        begin
            shim_block_cmd = 1'b0; shim_hide_rsp = 1'b0; shim_hide_ld = 1'b0; shim_gate_off = 1'b0;
            shim_rsp_err_en = 1'b0; shim_rsp_op_en = 1'b0; shim_ld_err_en = 1'b0; shim_badkeep_en = 1'b0;
            shim_rsp_err_bop = 2'd0; shim_rsp_op_bop = 2'd0; stall_cnt = 0; stall_wait_ldone = 1'b0; stall_len = 0;
            inj_err_req = 0; inj_err_beat = -1; inj_hang_after = -1; inj_last_mode = 0;
            stray_req = 1'b0; gate_arm = 1'b0; gate_cnt = 0;
        end
    endtask
    task stats_clear;
        begin
            n_req_w = 0; n_req_p = 0; n_cross_w = 0; n_cross_p = 0; n_beats_ret = 0; max_out = 0;
            n_cmd_load = 0; n_cmd_comp = 0; n_cmd_rel = 0; n_cmd_hs = 0; idle_prog = 0; n_rq_total = 0;
            cov_skid = 0; cov_rdy_low = 0; cov_rq_stall = 0; cov_bulk_stall = 0; cov_ddr_gap = 0;
            n_row_ok = 0; n_pf_ok = 0;
        end
    endtask

    // dp reset as the engine does it: loader and bank reset together, the DDR side aborted (ddr_mux orphans)
    task do_reset(input integer len);
        begin
            @(negedge clk);
            rst_n = 1'b0; ddr_flush = 1'b1;
            wl_req_valid <= 1'b0; rb_valid <= 1'b0; wl_done_ready <= 1'b1;
            clear_injections;
            ex_en = 1'b0;
            repeat (len) @(posedge clk);
            @(negedge clk);
            rst_n = 1'b1; ddr_flush = 1'b0;
            fault_seen = 1'b0; fault_cyc = 0; err_cyc = -1; stray_cyc = -1;
            @(posedge clk);
            ck(rd_ready === 1'b1, "rd_ready is high in the first cycle after the reset");
        end
    endtask

    integer ic_i;
    task idle_checks(input string who);
        begin
            repeat (4) @(posedge clk);
            // a quiet window: an idle loader neither pulses wl_progress nor drives any request, command or beat
            for (ic_i = 0; ic_i < 12; ic_i = ic_i + 1) begin
                @(posedge clk);
                ck(wl_progress === 1'b0 && rq_valid === 1'b0 && d_cmd_valid === 1'b0 && d_bulk_valid === 1'b0 &&
                   d_load_valid === 1'b0 && wl_done_valid === 1'b0, {who, ": idle loader is quiet (no wl_progress, no request/command/beat)"});
            end
            ck(wl_req_ready === 1'b1, {who, ": wl_req_ready after reset"});
            ck(wl_done_valid === 1'b0, {who, ": no done after reset"});
            ck(wl_fault === 1'b0 && wl_fault_code === 8'h00, {who, ": no fault after reset"});
            ck(rq_valid === 1'b0 && d_cmd_valid === 1'b0 && d_bulk_valid === 1'b0 && d_load_valid === 1'b0,
               {who, ": no request/command/beat after reset"});
            ck(rd_ready === 1'b1, {who, ": rd_ready high when idle"});
            ck(d_bank_state === 3'd0, {who, ": bank FREE after reset"});
            ck(dut.state_q === S_IDLE && dut.out_cnt_q === 3'd0 && dut.m_valid_q === 1'b0 &&
               dut.s_valid_q === 1'b0 && dut.rq_left_q === 12'd0 && dut.ret_left_q === 12'd0 &&
               dut.cmd_v_q === 1'b0 && dut.rq_valid_q === 1'b0 && dut.rdy_q === 1'b1,
               {who, ": control state clean after reset"});
        end
    endtask

    // ------------------------------------------------------------------ job driver
    integer r_lat, r_lf, r_hs, r_done, r_prog;
    reg     r_err, r_timeout;
    reg [743:0] r_pf;
    integer rj_t;
    reg     rj_noaccept_ok;
    task run_job;
        begin
            r_timeout = 1'b0;
            beat_exp = 0; word_exp = 0; prog_cnt = 0;
            first_rq_cyc = -1; first_beat_cyc = -1; job_req_cnt = 0; job_beat_cnt = 0; err_cyc = -1;
            case (j_op)
                2'd0: begin ex_en = 1'b1; ex_param = 1'b0; ex_addr = WSTAGE_BASE + 192 * j_row0; ex_left = 6 * j_rows; end
                2'd2: begin ex_en = 1'b1; ex_param = 1'b1; ex_addr = {j_paddr[31:5], 5'd0}; ex_left = 5; end
                default: ex_en = 1'b0;
            endcase
            bulk_chk_en = (j_op != 2'd2);
            wl_req_op <= j_op; wl_req_row0 <= j_row0; wl_req_rows <= j_rows;
            wl_req_owner <= j_owner; wl_req_layer <= j_layer; wl_req_paddr <= j_paddr;
            wl_req_valid <= 1'b1;
            @(posedge clk);
            rj_t = 0;
            while (!(wl_req_valid && wl_req_ready) && rj_t < (rj_noaccept_ok ? 20 : 200)) begin @(posedge clk); rj_t = rj_t + 1; end
            r_hs = cyc;
            if (rj_t >= (rj_noaccept_ok ? 20 : 200)) begin
                if (!rj_noaccept_ok) ck(1'b0, "job request accepted");
                r_timeout = 1'b1;
            end
            wl_req_valid <= 1'b0;
            // the payload must have been captured in the handshake cycle: scramble every field afterwards
            wl_req_op <= ~j_op; wl_req_row0 <= ~j_row0; wl_req_rows <= ~j_rows; wl_req_owner <= ~j_owner;
            wl_req_layer <= ~j_layer; wl_req_paddr <= ~j_paddr;
            rj_t = 0;
            if (!r_timeout) begin
                @(posedge clk);
                while (!(wl_done_valid && wl_done_ready) && rj_t < 120000) begin @(posedge clk); rj_t = rj_t + 1; end
                if (rj_t >= 120000) begin ck(1'b0, "job done within the timeout"); r_timeout = 1'b1; end
            end
            r_done = cyc;
            r_err = wl_done_error;
            r_pf = wl_pf_data;
            r_lat = r_done - r_hs;
            r_lf = (first_beat_cyc >= 0 && first_rq_cyc >= 0) ? (first_beat_cyc - first_rq_cyc) : 0;
            r_prog = prog_cnt;
            if (j_op == 2'd1) last_rel_hs_cyc = r_hs;
        end
    endtask

    // ------------------------------------------------------------------ bank read-back
    integer rr_t;
    reg [1535:0] rr_w;
    task read_row(input integer r, input [31:0] owner, input [31:0] layer, input integer abs_row);
        integer bpos;
        begin
            rb_owner <= owner; rb_layer <= layer; rb_row <= r[9:0]; rb_tag <= {8'hA5, 14'd0, r[9:0]};
            rb_valid <= 1'b1;
            @(posedge clk);
            rr_t = 0;
            while (!(rb_valid && rb_ready) && rr_t < 100) begin @(posedge clk); rr_t = rr_t + 1; end
            ck(rr_t < 100, "bank read accepted");
            rb_valid <= 1'b0;
            @(posedge clk);
            rr_t = 0;
            while (!(rb_rsp_valid && rb_rsp_ready) && rr_t < 100) begin @(posedge clk); rr_t = rr_t + 1; end
            ck(rr_t < 100, "bank read response");
            rr_w = rb_rsp_w;
            ck(rb_rsp_err === 4'd0, "read response error is 0");
            ck(rb_rsp_row === r[9:0] && rb_rsp_tag === {8'hA5, 14'd0, r[9:0]}, "read response row/tag");
            if (rr_w !== exp_row[abs_row]) begin
                bpos = 0;
                while (bpos < 192 && rr_w[8 * bpos +: 8] === exp_row[abs_row][8 * bpos +: 8]) bpos = bpos + 1;
                ck(1'b0, "row data equals the rows192 slice");
                if (errors <= 60)
                    $display("TB_P10_WEIGHT_LOADER:   row %0d (abs %0d) first differing byte %0d got=%0h exp=%0h",
                             r, abs_row, bpos, rr_w[8 * bpos +: 8], exp_row[abs_row][8 * bpos +: 8]);
            end else begin
                ck(1'b1, "row data equals the rows192 slice");
                n_row_ok = n_row_ok + 1;
            end
        end
    endtask

    // out-of-range read: proves the bank was loaded with exactly `rows` rows
    task read_row_oob(input integer r, input [31:0] owner, input [31:0] layer);
        begin
            rb_owner <= owner; rb_layer <= layer; rb_row <= r[9:0]; rb_tag <= 32'h0BAD0BAD;
            rb_valid <= 1'b1;
            @(posedge clk);
            rr_t = 0;
            while (!(rb_valid && rb_ready) && rr_t < 100) begin @(posedge clk); rr_t = rr_t + 1; end
            rb_valid <= 1'b0;
            @(posedge clk);
            rr_t = 0;
            while (!(rb_rsp_valid && rb_rsp_ready) && rr_t < 100) begin @(posedge clk); rr_t = rr_t + 1; end
            ck(rb_rsp_err === 4'd8, "read of row == rows returns E_ADDRESS");
        end
    endtask

    // ------------------------------------------------------------------ one layer: LOAD_ARM, read-back || PARAM_FETCH, RELEASE
    integer pass_cnt_load_over, pass_min_over, pass_max_over, pass_s0, pass_s1, pass_pf_late, pass_gap_max;
    integer pass_prog_miss;
    integer lay_row0, lay_rows, lay_node, lay_ngrp, lay_pff, lay_g, lay_r, lay_bound, lay_gap;
    reg [31:0] lay_owner, lay_layer;
    reg [95:0] lay_t;
    task run_layer(input integer li, input integer check_bounds);
        begin
            lay_t = layer_tab[li];
            lay_row0 = lay_t[15:0]; lay_rows = lay_t[31:16]; lay_node = lay_t[47:32];
            lay_ngrp = lay_t[63:48]; lay_pff = lay_t[79:64];
            lay_owner = {16'h5741, 8'h00, lay_node[7:0]};
            lay_layer = {16'h5742, 8'h00, lay_node[7:0]};
            j_op = 2'd0; j_row0 = lay_row0[11:0]; j_rows = lay_rows[9:0]; j_owner = lay_owner; j_layer = lay_layer;
            j_paddr = 32'd0;
            run_job;
            ck(!r_timeout && !r_err, "LOAD_ARM completes without error");
            ck(!wl_fault, "no fault during the layer");
            // RELEASE -> LOAD_ARM gap of this layer pair
            if (last_rel_hs_cyc >= 0 && load_cmd_cyc >= 0) begin end
            if (check_bounds) begin
                lay_bound = ((BULK != 0) ? 6 : 48) * lay_rows + 24 + r_lf;
                ckv(r_lat <= lay_bound, "LOAD_ARM cycles <= rows*beats + 24 + L_first", r_lat, lay_bound);
                ckv(r_lf == cfg_lat_min + 1, "L_first = programmed latency + 1", r_lf, cfg_lat_min + 1);
                if (r_lat - ((BULK != 0) ? 6 : 48) * lay_rows - r_lf > pass_max_over)
                    pass_max_over = r_lat - ((BULK != 0) ? 6 : 48) * lay_rows - r_lf;
                if (r_lat - ((BULK != 0) ? 6 : 48) * lay_rows - r_lf < pass_min_over)
                    pass_min_over = r_lat - ((BULK != 0) ? 6 : 48) * lay_rows - r_lf;
                // the 2,700-cycle figure of the contract is the BULK256 one (the LEGACY32 bound, 48 cycles/row, is checked above)
                if (lay_rows == 440 && BULK != 0) ckv(r_lat <= 2700, "440-row layer LOAD_ARM <= 2,700 cycles", r_lat, 2700);
                if (verbose || li < 3 || lay_rows == 440)
                    $display("TB_P10_WEIGHT_LOADER: layer %0d node %0d rows %0d LOAD_ARM %0d cycles (bound %0d, L_first %0d)",
                             li, lay_node, lay_rows, r_lat, lay_bound, r_lf);
            end
            ck(r_prog >= 6 * lay_rows, "wl_progress pulses >= one per DDR beat");
            ckv(beat_exp == ((BULK != 0) ? 6 : 0) * lay_rows, "bulk beats handed to the bank = 6*rows", beat_exp, 6 * lay_rows);
            ckv(word_exp == ((BULK != 0) ? 0 : 48) * lay_rows, "legacy words handed to the bank = 48*rows", word_exp, 48 * lay_rows);
            ck(d_bank_state === 3'b011, "bank in COMPUTE after LOAD_ARM");
            ckv(b_alloc === lay_rows[9:0], "bank allocated_rows = rows", b_alloc, lay_rows);
            ck(b_owner === lay_owner && b_layer === lay_layer && b_owned === 1'b1 && b_layer_valid === 1'b1,
               "bank owner/layer tags and layer_valid");
            // read-back of every row in parallel with the PARAM_FETCH jobs
            fork
                begin : rb_thread
                    for (lay_r = 0; lay_r < lay_rows; lay_r = lay_r + 1)
                        read_row(lay_r, lay_owner, lay_layer, lay_row0 + lay_r);
                    read_row_oob(lay_rows, lay_owner, lay_layer);
                end
                begin : pf_thread
                    for (lay_g = 0; lay_g < lay_ngrp; lay_g = lay_g + 1) begin
                        j_op = 2'd2; j_paddr = pf_addr[lay_pff + lay_g] + BASE_OFFSET; j_rows = 10'd0; j_row0 = 12'd0;
                        run_job;
                        ck(!r_timeout && !r_err, "PARAM_FETCH completes without error");
                        if (r_pf !== exp_pf[lay_pff + lay_g]) begin
                            ck(1'b0, "PARAM_FETCH data equals params_g12 group");
                            if (errors <= 60)
                                $display("TB_P10_WEIGHT_LOADER:   group %0d (node %0d g %0d) paddr %08h\n  got %0h\n  exp %0h",
                                         lay_pff + lay_g, lay_node, lay_g, j_paddr, r_pf, exp_pf[lay_pff + lay_g]);
                        end else begin
                            ck(1'b1, "PARAM_FETCH data equals params_g12 group");
                            n_pf_ok = n_pf_ok + 1;
                        end
                        if (j_paddr[4]) pass_s1 = pass_s1 + 1; else pass_s0 = pass_s0 + 1;
                        if (check_bounds) begin
                            ckv(r_lat <= 5 + r_lf + 6, "PARAM_FETCH cycles <= 5 + L_first + 6", r_lat, 5 + r_lf + 6);
                            if (r_lat - r_lf < pf_ov_min) pf_ov_min = r_lat - r_lf;
                            if (r_lat - r_lf > pf_ov_max) pf_ov_max = r_lat - r_lf;
                        end
                        ck(r_prog >= 5, "PARAM_FETCH progress pulses >= beats");
                    end
                end
            join
            // RELEASE (the next layer's LOAD_ARM follows immediately)
            j_op = 2'd1; j_rows = lay_rows[9:0]; j_row0 = lay_row0[11:0]; j_owner = lay_owner; j_layer = lay_layer;
            run_job;
            ck(!r_timeout && !r_err, "RELEASE completes without error");
            if (check_bounds) begin
                ckv(r_lat <= 8, "RELEASE cycles <= 8", r_lat, 8);
                if (r_lat < rel_min) rel_min = r_lat;
                if (r_lat > rel_max) rel_max = r_lat;
            end
            ck(!wl_fault, "no fault after the layer");
        end
    endtask

    // measure the RELEASE -> LOAD_ARM gap between two consecutive layers (request to LOAD command)
    task run_gap_pair(input integer la, input integer lb);
        begin
            run_layer(la, 1);
            // run_layer ended with RELEASE; now the next LOAD_ARM immediately
            lay_t = layer_tab[lb];
            j_op = 2'd0; j_row0 = lay_t[11:0]; j_rows = lay_t[25:16]; j_paddr = 32'd0;
            j_owner = {16'h5741, 8'h00, lay_t[39:32]}; j_layer = {16'h5742, 8'h00, lay_t[39:32]};
            load_cmd_cyc = -1;
            run_job;
            ck(!r_err, "gap pair: second LOAD_ARM");
            lay_gap = last_load_cmd_cyc - last_rel_hs_cyc;
            ckv(lay_gap <= 12, "RELEASE request -> next LOAD command <= 12 cycles", lay_gap, 12);
            if (lay_gap > pass_gap_max) pass_gap_max = lay_gap;
            // leave the bank clean
            j_op = 2'd1;
            run_job;
            ck(!r_err, "gap pair: closing RELEASE");
        end
    endtask

    // ------------------------------------------------------------------ gate arming (bulk refusal at a chosen beat)
    always @(negedge clk) begin
        if (gate_arm && dut.state_q == S_STREAM && dut.pop_cnt_q >= gate_at && dut.m_valid_q) begin
            shim_gate_off = 1'b1; gate_off_cyc = cyc; gate_arm = 1'b0; gate_cnt = gate_len;
        end else if (gate_cnt > 0) begin
            gate_cnt = gate_cnt - 1;
            if (gate_cnt == 0) shim_gate_off = 1'b0;
        end
    end

    // release of the bank-handshake stalls after a given number of cycles
    always @(negedge clk) begin
        if (stall_wait_ldone && dut.state_q == S_LDONE) begin
            stall_cnt = stall_len; stall_wait_ldone = 1'b0;
        end else if (stall_cnt > 0) begin
            stall_cnt = stall_cnt - 1;
            if (stall_cnt == 0) begin shim_block_cmd = 1'b0; shim_hide_rsp = 1'b0; shim_hide_ld = 1'b0; end
        end
    end

    // ------------------------------------------------------------------ reset-in-state watcher (negedge: same cycle as the state)
    reg     rs_arm, rs_fired;
    integer rs_kind;
    function rs_eval(input integer kind);
        begin
            case (kind)
                0:  rs_eval = wl_req_valid && wl_req_ready;
                1:  rs_eval = (dut.state_q == S_CHK);
                2:  rs_eval = (dut.state_q == S_CMD)  && (dut.bop_q == 2'd0);
                3:  rs_eval = (dut.state_q == S_RSP)  && (dut.bop_q == 2'd0);
                4:  rs_eval = (dut.state_q == S_STREAM) && dut.pop_cnt_q == 12'd0 && dut.m_valid_q;
                5:  rs_eval = (dut.state_q == S_STREAM) && dut.pop_cnt_q == 12'd37;
                6:  rs_eval = (dut.state_q == S_STREAM) && dut.s_valid_q;
                7:  rs_eval = (dut.state_q == S_LDONE);
                8:  rs_eval = (dut.state_q == S_CMD)  && (dut.bop_q == 2'd1);
                9:  rs_eval = (dut.state_q == S_RSP)  && (dut.bop_q == 2'd1);
                10: rs_eval = (dut.state_q == S_DONE) && (dut.op_q == 2'd0);
                11: rs_eval = (dut.state_q == S_PARAM) && (dut.pf_beat_q == 3'd2);
                12: rs_eval = (dut.state_q == S_CMD)  && (dut.bop_q == 2'd2);
                13: rs_eval = (dut.state_q == S_RSP)  && (dut.bop_q == 2'd2);
                14: rs_eval = (dut.state_q == S_DONE) && (dut.op_q == 2'd2);
                15: rs_eval = (dut.state_q == S_HALT);
                16: rs_eval = (dut.state_q == S_DONE) && dut.done_err_q;
                17: rs_eval = (dut.state_q == S_STREAM) && (dut.out_cnt_q == 3'd4);
                18: rs_eval = (dut.state_q == S_PARAM) && (dut.out_cnt_q == 3'd1) && (dut.pf_beat_q == 3'd0) && (rd_valid === 1'b1);
                default: rs_eval = 1'b0;
            endcase
        end
    endfunction
    always @(negedge clk) begin
        if (rs_arm && rs_eval(rs_kind)) begin
            rst_n = 1'b0; ddr_flush = 1'b1; rs_fired = 1'b1; rs_arm = 1'b0;
        end
    end

    // ------------------------------------------------------------------ directed tests
    integer t_i, t_j, t_k, t_n, t_row0, t_rows, rec_li;
    reg [31:0] t_own, t_lay;

    // a layer with a moderate size, used as victim / recovery job
    task pick_recovery;
        integer q;
        begin
            rec_li = 1;
            for (q = NLAY_ALL - 1; q >= 0; q = q - 1)
                if (layer_tab[q][31:16] >= 20 && layer_tab[q][31:16] <= 30) rec_li = q;
        end
    endtask

    task set_job_layer(input integer li);
        begin
            lay_t = layer_tab[li];
            t_row0 = lay_t[15:0]; t_rows = lay_t[31:16]; lay_node = lay_t[47:32];
            j_op = 2'd0; j_row0 = t_row0[11:0]; j_rows = t_rows[9:0]; j_paddr = 32'd0;
            j_owner = {16'h5741, 8'h00, lay_node[7:0]}; j_layer = {16'h5742, 8'h00, lay_node[7:0]};
        end
    endtask

    // C1: LOAD_ARM on a non-FREE bank
    integer c1_cmds, c1_rqs;
    task test_nonfree;
        begin
            do_reset(8); cfg_ideal;
            set_job_layer(rec_li); stats_clear;
            run_job;
            ck(!r_err && !wl_fault, "C1: first LOAD_ARM ok");
            ck(d_bank_state === 3'b011, "C1: bank is in COMPUTE");
            c1_cmds = n_cmd_hs; c1_rqs = n_rq_total;
            set_job_layer(0);
            run_job;                          // no RELEASE in between: upstream protocol bug
            ck(fault_seen, "C1: fault raised");
            ck(wl_fault === 1'b1 && wl_fault_code === 8'h0B, "C1: non-FREE bank -> 0x0B");
            ckv(fault_cyc - r_hs <= 4, "C1: fault within 4 cycles of the request", fault_cyc - r_hs, 4);
            $display("TB_P10_WEIGHT_LOADER: C1 non-FREE bank: 0x%02h %0d cycles after the request, bank commands %0d, DDR requests %0d",
                     wl_fault_code, fault_cyc - r_hs, n_cmd_hs - c1_cmds, n_rq_total - c1_rqs);
            ck(n_cmd_hs == c1_cmds, "C1: no bank command issued");
            ck(n_rq_total == c1_rqs, "C1: no DDR request issued");
            ck(r_err === 1'b1, "C1: the job completes with wl_done_error");
            repeat (6) @(posedge clk);
            ck(wl_req_ready === 1'b0 && wl_fault === 1'b1, "C1: faulted loader accepts no new job");
            ck(d_bank_state === 3'b011, "C1: bank untouched");
            j_op = 2'd1; rj_noaccept_ok = 1'b1; run_job; rj_noaccept_ok = 1'b0;   // a RELEASE request is not accepted either
            ck(r_timeout === 1'b1, "C1: faulted loader does not accept RELEASE");
        end
    endtask

    // after a fault the loader must flush its skid FIFO and keep rd_ready high so that the DDR side can drain
    task check_drained(input string who);
        begin
            t_n = 0;
            while (q_cnt != 0 && t_n < 3000) begin @(posedge clk); t_n = t_n + 1; end
            ck(q_cnt == 0 && rd_ready === 1'b1, {who, ": leftover DDR beats are drained and dropped after the fault"});
            ck(dut.m_valid_q === 1'b0 && dut.s_valid_q === 1'b0, {who, ": skid FIFO flushed by the fault"});
        end
    endtask

    // C2: rd_error injected mid-stream / first beat / PARAM
    integer c2_rq_after;
    task test_rderr(input integer req_no, input integer is_param);
        begin
            do_reset(8); cfg_ideal; stats_clear;
            if (is_param) begin
                j_op = 2'd2; j_paddr = pf_addr[7] + BASE_OFFSET; j_rows = 10'd0; j_row0 = 12'd0;
                inj_err_req = 1;
            end else begin
                set_job_layer(rec_li);
                inj_err_req = req_no;
            end
            // a PARAM job needs the bank only for nothing: no LOAD before it
            run_job;
            ck(fault_seen && wl_fault_code === 8'h07, "C2: rd_error -> 0x07");
            ck(err_cyc >= 0, "C2: error beat was presented");
            ckv(fault_cyc - err_cyc <= 4, "C2: fault within 4 cycles of the error beat", fault_cyc - err_cyc, 4);
            $display("TB_P10_WEIGHT_LOADER: C2 rd_error (request %0d, %0s): 0x%02h %0d cycle(s) after the error beat",
                     inj_err_req, is_param ? "PARAM" : "LOAD", wl_fault_code, fault_cyc - err_cyc);
            ck(r_err === 1'b1, "C2: job completes with wl_done_error");
            ck(!r_timeout, "C2: done raised");
            c2_rq_after = n_rq_total;
            t_n = 0;
            while (q_cnt != 0 && t_n < 2000) begin @(posedge clk); t_n = t_n + 1; end
            ck(q_cnt == 0, "C2: leftover DDR beats are drained and dropped");
            ck(rd_ready === 1'b1, "C2: rd_ready stays high after the fault (drain)");
            ck(n_rq_total == c2_rq_after, "C2: no DDR request after the fault");
            if (!is_param) ck(n_cmd_comp == 0, "C2: no COMPUTE after the fault");
        end
    endtask

    // C2b: rd_error while a request is pending (slow request ready): nothing may be accepted after the fault
    task test_rderr_pending;
        begin
            do_reset(8); cfg_ideal; stats_clear;
            cfg_rdy_pct = 20; cfg_gap_pct = 10; cfg_gap_max = 3;
            set_job_layer(rec_li);
            inj_err_req = 2;
            run_job;
            ck(fault_seen && wl_fault_code === 8'h07, "C2b: rd_error with a pending request -> 0x07");
            ck(r_err === 1'b1 && !r_timeout, "C2b: done with error");
            c2_rq_after = n_rq_total;
            repeat (400) @(posedge clk);
            ck(n_rq_total == c2_rq_after, "C2b: no DDR request is accepted after the fault");
            ck(rq_valid === 1'b0, "C2b: rq_valid dropped after the fault");
            cfg_ideal;
        end
    endtask

    // C2c: the bank ends the load with an error in the middle of the stream (corrupted keep mask of one beat)
    task test_bad_beat;
        begin
            do_reset(8); cfg_ideal; stats_clear;
            set_job_layer(rec_li);
            shim_badkeep_en = 1'b1; badkeep_at = 10;
            run_job;
            ck(fault_seen && wl_fault_code === 8'h09, "C2c: bank load error during the stream -> 0x09");
            ck(bad_cyc >= 0, "C2c: the corrupted beat was presented");
            ckv(fault_cyc - bad_cyc <= 6, "C2c: fault within 6 cycles of the bad beat (not the 64-cycle timeout)", fault_cyc - bad_cyc, 6);
            ck(r_err === 1'b1 && !r_timeout, "C2c: done with error");
            ck(n_cmd_comp == 0, "C2c: no COMPUTE after the fault");
            check_drained("C2c");
        end
    endtask

    // C3: no-return timeout
    integer c3_ref;
    task test_timeout(input integer after_beats);
        begin
            do_reset(8); cfg_ideal; stats_clear;
            set_job_layer(rec_li);
            inj_hang_after = after_beats;
            run_job;
            ck(fault_seen && wl_fault_code === 8'h07, "C3: no beat for DMA_TIMEOUT -> 0x07");
            c3_ref = (after_beats == 0) ? first_rq_cyc : last_beat_cyc;
            ckv(fault_cyc - c3_ref >= DMA_TO - 2 && fault_cyc - c3_ref <= DMA_TO + 4,
                "C3: timeout at DMA_TIMEOUT cycles", fault_cyc - c3_ref, DMA_TO);
            $display("TB_P10_WEIGHT_LOADER: C3 hang after %0d beats: 0x07 after %0d cycles (DMA_TIMEOUT %0d)",
                     after_beats, fault_cyc - c3_ref, DMA_TO);
            ck(r_err === 1'b1 && !r_timeout, "C3: done with error");
        end
    endtask

    // C3b: the mux never accepts the request (rq_ready stays low): the same 1,024-cycle watchdog fires
    task test_noaccept_timeout;
        begin
            do_reset(8); cfg_ideal; stats_clear;
            cfg_rdy_pct = 0;
            set_job_layer(rec_li);
            run_job;
            ck(fault_seen && wl_fault_code === 8'h07, "C3b: request never accepted -> 0x07");
            ckv(fault_cyc - r_hs >= DMA_TO - 2 && fault_cyc - r_hs <= DMA_TO + 6,
                "C3b: watchdog fires at DMA_TIMEOUT cycles after the job start", fault_cyc - r_hs, DMA_TO);
            $display("TB_P10_WEIGHT_LOADER: C3b request never accepted: 0x%02h after %0d cycles", wl_fault_code, fault_cyc - r_hs);
            ck(r_err === 1'b1 && !r_timeout && n_rq_total == 0, "C3b: done with error, no request was accepted");
            cfg_ideal;
        end
    endtask

    // C4: long but legal latency (no fault)
    task test_long_latency;
        begin
            do_reset(8); stats_clear;
            cfg_lat_min = 900; cfg_lat_max = 900; cfg_rdy_pct = 100; cfg_gap_pct = 0;
            set_job_layer(rec_li);
            run_job;
            ck(!r_err && !r_timeout && !wl_fault, "C4: a 900-cycle first-beat latency is not a fault");
            cfg_ideal;
            j_op = 2'd1; run_job;
        end
    endtask

    // C5: bulk gate (bank refuses / delays beats)
    task test_gate(input integer len, input integer expect_fault);
        begin
            do_reset(8); cfg_ideal; stats_clear;
            set_job_layer(rec_li);
            gate_at = 20; gate_len = len; gate_arm = 1'b1;
            run_job;
            if (expect_fault) begin
                ck(fault_seen && wl_fault_code === 8'h09, "C5: bulk refused > BANK_TIMEOUT -> 0x09");
                ckv(fault_cyc - gate_off_cyc >= BANK_TO - 2 && fault_cyc - gate_off_cyc <= BANK_TO + 6,
                    "C5: refusal timeout at BANK_TIMEOUT cycles", fault_cyc - gate_off_cyc, BANK_TO);
                ck(r_err === 1'b1, "C5: done with error");
                check_drained("C5");
            end else begin
                ck(!r_err && !wl_fault && !r_timeout, "C5: a bulk stall shorter than BANK_TIMEOUT is waited out");
                ck(d_bank_state === 3'b011, "C5: bank reached COMPUTE");
                for (t_i = 0; t_i < t_rows; t_i = t_i + 1) read_row(t_i, j_owner, j_layer, t_row0 + t_i);
                j_op = 2'd1; run_job; ck(!r_err, "C5: RELEASE");
            end
        end
    endtask

    // C6: bank-side handshake stalls (command, reply, load_done) of a given length
    task test_stall(input integer which, input integer len, input integer expect_fault);
        begin
            if (verbose) $display("TB_P10_WEIGHT_LOADER: C6 stall which=%0d len=%0d expect_fault=%0d", which, len, expect_fault);
            do_reset(8); cfg_ideal; stats_clear;
            set_job_layer(rec_li);
            case (which)
                0: shim_block_cmd = 1'b1;
                1: shim_hide_rsp  = 1'b1;
                2: shim_hide_ld   = 1'b1;
            endcase
            if (which == 2) begin stall_len = len; stall_wait_ldone = 1'b1; end   // count from the LDONE state
            else            stall_cnt = len;
            run_job;
            if (expect_fault) begin
                ck(fault_seen && wl_fault_code === 8'h09, "C6: bank handshake stall > BANK_TIMEOUT -> 0x09");
                ck(r_err === 1'b1, "C6: done with error");
            end else begin
                ck(!r_err && !wl_fault && !r_timeout, "C6: a bank stall shorter than BANK_TIMEOUT is waited out");
                ck(d_bank_state === 3'b011, "C6: bank reached COMPUTE");
            end
        end
    endtask

    // C7: bank error replies
    task test_bank_err(input integer which);
        begin
            do_reset(8); cfg_ideal; stats_clear;
            set_job_layer(rec_li);
            case (which)
                0: begin shim_rsp_err_en = 1'b1; shim_rsp_err_bop = 2'd0; end   // LOAD reply error
                1: begin shim_rsp_op_en  = 1'b1; shim_rsp_op_bop  = 2'd0; end   // LOAD reply with the wrong op
                2: begin shim_ld_err_en  = 1'b1; end                             // load_done error
                3: begin shim_rsp_err_en = 1'b1; shim_rsp_err_bop = 2'd1; end   // COMPUTE reply error
                4: begin shim_rsp_op_en  = 1'b1; shim_rsp_op_bop  = 2'd1; end   // COMPUTE reply with the wrong op
            endcase
            run_job;
            ck(fault_seen && wl_fault_code === 8'h09, "C7: bank error -> 0x09");
            ck(r_err === 1'b1 && !r_timeout, "C7: done with error");
            if (which <= 1) ck(beat_exp == 0 && word_exp == 0, "C7: no data streamed after a bad LOAD reply");
            if (which <= 2) ck(n_cmd_comp == 0, "C7: no COMPUTE after the fault");
            check_drained("C7");
        end
    endtask

    // C8: RELEASE rejected by the real bank (FREE bank / wrong tags)
    task test_release_err(input integer which);
        begin
            do_reset(8); cfg_ideal; stats_clear;
            set_job_layer(rec_li);
            if (which == 1) begin
                run_job; ck(!r_err, "C8: LOAD_ARM ok");
                j_owner = j_owner ^ 32'h0000_0100;   // foreign owner tag
            end
            j_op = 2'd1;
            run_job;
            ck(fault_seen && wl_fault_code === 8'h09, "C8: RELEASE refused by the bank -> 0x09");
            ck(r_err === 1'b1, "C8: done with error");
        end
    endtask

    // C9: bad jobs
    task test_badjob(input integer which);
        begin
            do_reset(8); cfg_ideal; stats_clear;
            set_job_layer(rec_li);
            ex_en = 1'b0;
            case (which)
                0: begin j_op = 2'd0; j_rows = 10'd0; end
                1: begin j_op = 2'd0; j_rows = 10'd513; end
                2: begin j_op = 2'd0; j_rows = 10'd1023; end
                3: begin j_op = 2'd2; j_paddr = pf_addr[3] + BASE_OFFSET + 32'd4; end
                4: begin j_op = 2'd2; j_paddr = pf_addr[3] + BASE_OFFSET + 32'd8; end
                5: begin j_op = 2'd3; end
                6: begin j_op = 2'd2; j_paddr = pf_addr[3] + BASE_OFFSET + 32'd1; end
            endcase
            // run_job would arm the DDR expectation; none must be issued
            r_timeout = 1'b0;
            wl_req_op <= j_op; wl_req_row0 <= j_row0; wl_req_rows <= j_rows; wl_req_owner <= j_owner;
            wl_req_layer <= j_layer; wl_req_paddr <= j_paddr; wl_req_valid <= 1'b1;
            @(posedge clk);
            rj_t = 0;
            while (!(wl_req_valid && wl_req_ready) && rj_t < 50) begin @(posedge clk); rj_t = rj_t + 1; end
            r_hs = cyc;
            wl_req_valid <= 1'b0;
            @(posedge clk);
            rj_t = 0;
            while (!(wl_done_valid && wl_done_ready) && rj_t < 50) begin @(posedge clk); rj_t = rj_t + 1; end
            ck(rj_t < 50 && wl_done_error === 1'b1, "C9: bad job completes with wl_done_error");
            ck(wl_fault === 1'b1, "C9: bad job faults");
            ck(wl_fault_code === ((which == 5) ? 8'h0B : 8'h02), "C9: fault code 0x02 (limit) / 0x0B (reserved op)");
            ckv(fault_cyc - r_hs <= 4, "C9: fault within 4 cycles", fault_cyc - r_hs, 4);
            ck(n_cmd_hs == 0 && n_rq_total == 0, "C9: no bank command and no DDR request for a bad job");
        end
    endtask

    // C10: wrong rd_last position, stray beat
    task test_lastpos(input integer mode);
        begin
            do_reset(8); cfg_ideal; stats_clear;
            set_job_layer(rec_li);
            inj_last_mode = mode;
            run_job;
            ck(fault_seen && wl_fault_code === 8'h0B, "C10: rd_last at an unexpected position -> 0x0B");
            ck(r_err === 1'b1 && !r_timeout, "C10: done with error");
        end
    endtask
    task test_stray;
        begin
            do_reset(8); cfg_ideal; stats_clear;
            ex_en = 1'b0;
            repeat (3) @(posedge clk);
            stray_req = 1'b1;
            t_n = 0;
            while (!fault_seen && t_n < 20) begin @(posedge clk); t_n = t_n + 1; end
            ck(fault_seen && wl_fault_code === 8'h0B, "C10: a beat without an outstanding request -> 0x0B");
            ckv(stray_cyc >= 0 && fault_cyc - stray_cyc <= 4, "C10: stray beat flagged within 4 cycles", fault_cyc - stray_cyc, 4);
            repeat (4) @(posedge clk);
            ck(wl_done_valid === 1'b0 && wl_req_ready === 1'b0, "C10: idle loader halts (no done, no new job)");
        end
    endtask

    // C11: done held, request presented while busy
    task test_done_hold;
        integer t_hs1, t_hs2, t_d;
        begin
            do_reset(8); cfg_ideal; stats_clear;
            // PARAM job so that it is short; hold the done for 40 cycles and keep a second request presented
            j_op = 2'd2; j_paddr = pf_addr[5] + BASE_OFFSET; j_rows = 10'd0; j_row0 = 12'd0;
            ex_en = 1'b1; ex_param = 1'b1; ex_addr = {j_paddr[31:5], 5'd0}; ex_left = 5;
            first_rq_cyc = -1; first_beat_cyc = -1; job_req_cnt = 0; job_beat_cnt = 0;
            wl_done_ready <= 1'b0;
            wl_req_op <= 2'd2; wl_req_paddr <= pf_addr[5] + BASE_OFFSET; wl_req_row0 <= 12'd0; wl_req_rows <= 10'd0;
            wl_req_owner <= 32'd0; wl_req_layer <= 32'd0; wl_req_valid <= 1'b1;
            @(posedge clk);
            t_n = 0; while (!(wl_req_valid && wl_req_ready) && t_n < 50) begin @(posedge clk); t_n = t_n + 1; end
            t_hs1 = cyc;
            // keep presenting the request: it must not be accepted until the first done is popped
            t_n = 0;
            while (!(wl_done_valid) && t_n < 200) begin
                @(posedge clk); t_n = t_n + 1;
                ck(!(wl_req_valid && wl_req_ready), "C11: no second request accepted while busy");
            end
            ck(wl_done_valid === 1'b1, "C11: done raised");
            ck(wl_pf_data === exp_pf[5], "C11: PARAM data valid with done");
            repeat (40) begin
                @(posedge clk);
                ck(wl_done_valid === 1'b1 && !(wl_req_valid && wl_req_ready), "C11: done held, still busy");
            end
            ck(wl_pf_data === exp_pf[5], "C11: PARAM data stable while done is held");
            ex_en = 1'b1; ex_param = 1'b1; ex_addr = {j_paddr[31:5], 5'd0}; ex_left = 5;   // the second request repeats the first
            wl_done_ready <= 1'b1;
            @(posedge clk);
            // the pending request is accepted now; wait for its done
            t_n = 0; while (!(wl_req_valid && wl_req_ready) && t_n < 20) begin @(posedge clk); t_n = t_n + 1; end
            t_hs2 = cyc;
            ck(t_n < 20, "C11: the pending request is accepted after the done was popped");
            wl_req_valid <= 1'b0;
            @(posedge clk);
            t_n = 0; while (!(wl_done_valid && wl_done_ready) && t_n < 200) begin @(posedge clk); t_n = t_n + 1; end
            ck(wl_pf_data === exp_pf[5] && !wl_done_error, "C11: second PARAM job ok");
            ck(t_hs2 > t_hs1, "C11: accept order");
        end
    endtask

    // C12: PARAM_FETCH of every distinct alignment (records at offset 0 and 16 of the beat) back to back, random DDR
    task test_param_only(input integer n_groups);
        begin
            do_reset(8); cfg_random; stats_clear;
            for (t_i = 0; t_i < n_groups; t_i = t_i + 1) begin
                t_j = (t_i * 37) % NGRP_ALL;
                j_op = 2'd2; j_paddr = pf_addr[t_j] + BASE_OFFSET; j_rows = 10'd0; j_row0 = 12'd0;
                run_job;
                ck(!r_err && r_pf === exp_pf[t_j], "C12: PARAM_FETCH data (no bank loaded)");
            end
            cfg_ideal;
        end
    endtask

    // C13: LOAD_ARM edge sizes: 1 row, 2 rows, 3 rows (beat counts 6, 12, 18; requests 1, 2, 3), max 512 rows if present
    task test_sizes;
        begin
            do_reset(8); cfg_random; stats_clear;
            for (t_i = 1; t_i <= 9; t_i = t_i + 1) begin
                j_op = 2'd0; j_row0 = 12'd100 + 7 * t_i; j_rows = t_i[9:0]; j_owner = 32'h5741_0000 + t_i;
                j_layer = 32'h5742_0000 + t_i; j_paddr = 32'd0;
                run_job;
                ck(!r_err && !r_timeout, "C13: LOAD_ARM of 1..9 rows");
                for (t_k = 0; t_k < t_i; t_k = t_k + 1) read_row(t_k, j_owner, j_layer, j_row0 + t_k);
                j_op = 2'd1; run_job; ck(!r_err, "C13: RELEASE");
            end
            // legal maximum 512 rows (rows 1400..1911 of the stage) and the very last row of the stage
            j_op = 2'd0; j_row0 = 12'd1400; j_rows = 10'd512; j_owner = 32'h5741_0200; j_layer = 32'h5742_0200;
            run_job;
            ck(!r_err && !r_timeout && d_bank_state === 3'b011, "C13: LOAD_ARM of 512 rows");
            ck(b_alloc === 10'd512, "C13: bank allocated 512 rows");
            for (t_k = 0; t_k < 512; t_k = t_k + 1) read_row(t_k, j_owner, j_layer, 1400 + t_k);
            j_op = 2'd1; run_job; ck(!r_err, "C13: RELEASE of 512 rows");
            j_op = 2'd0; j_row0 = 12'd2039; j_rows = 10'd1; j_owner = 32'h5741_0201; j_layer = 32'h5742_0201;
            run_job;
            ck(!r_err && !r_timeout, "C13: LOAD_ARM of the last row of the stage");
            read_row(0, j_owner, j_layer, 2039);
            j_op = 2'd1; run_job; ck(!r_err, "C13: RELEASE");
            // the largest block of the program (440 rows) under random timing
            for (t_i = 0; t_i < NLAY_ALL; t_i = t_i + 1) if (layer_tab[t_i][31:16] == 16'd440) t_k = t_i;
            run_layer(t_k, 0);
            cfg_ideal;
        end
    endtask

    // D: reset in every state
    integer d_len;
    task test_reset_state(input integer kind, input integer rlen);
        begin
            do_reset(8); cfg_ideal; stats_clear;
            pick_recovery;
            set_job_layer(rec_li);
            rs_kind = kind; rs_fired = 1'b0;
            // pre-steps and victim set-up
            case (kind)
                6:  shim_gate_off = 1'b1;
                10: wl_done_ready <= 1'b0;
                14: wl_done_ready <= 1'b0;
                16: begin wl_done_ready <= 1'b0; inj_err_req = 2; end
                15: inj_err_req = 2;
                17: begin cfg_lat_min = 24; cfg_lat_max = 24; end
                default: ;
            endcase
            if (kind == 12 || kind == 13) begin
                run_job; ck(!r_err, "D: pre-step LOAD_ARM");
                j_op = 2'd1;
            end
            if (kind == 11 || kind == 14 || kind == 18) begin
                j_op = 2'd2; j_paddr = pf_addr[40] + BASE_OFFSET; j_rows = 10'd0; j_row0 = 12'd0;
            end
            // arm and start the victim job without waiting for its end
            if (!(kind == 12 || kind == 13)) begin end
            case (j_op)
                2'd0: begin ex_en = 1'b1; ex_param = 1'b0; ex_addr = WSTAGE_BASE + 192 * j_row0; ex_left = 6 * j_rows; end
                2'd2: begin ex_en = 1'b1; ex_param = 1'b1; ex_addr = {j_paddr[31:5], 5'd0}; ex_left = 5; end
                default: ex_en = 1'b0;
            endcase
            bulk_chk_en = 1'b0;
            job_req_cnt = 0; job_beat_cnt = 0; first_rq_cyc = -1; first_beat_cyc = -1;
            rs_arm = 1'b1;
            @(posedge clk);
            wl_req_op <= j_op; wl_req_row0 <= j_row0; wl_req_rows <= j_rows; wl_req_owner <= j_owner;
            wl_req_layer <= j_layer; wl_req_paddr <= j_paddr; wl_req_valid <= 1'b1;
            t_n = 0;
            while (!rs_fired && t_n < 30000) begin @(posedge clk); t_n = t_n + 1; end
            ck(rs_fired, "D: reset condition reached");
            // the negedge watcher has asserted rst_n = 0 in the cycle of the state; hold it, then release
            if (rs_fired) begin
                repeat (rlen - 1) @(posedge clk);
                @(negedge clk);
                wl_req_valid <= 1'b0; rb_valid <= 1'b0; wl_done_ready <= 1'b1;
                clear_injections;
                rst_n = 1'b1; ddr_flush = 1'b0;
                ex_en = 1'b0;
                fault_seen = 1'b0; err_cyc = -1;
                @(posedge clk);
                idle_checks("D reset state");
                // clean recovery: complete read-back flow of the recovery layer and a PARAM group
                bulk_chk_en = 1'b0;
                cfg_ideal;
                run_layer(rec_li, 1);
                ck(!wl_fault && d_bank_state === 3'd0, "D: recovery layer completed, bank FREE");
                n_rst_done = n_rst_done + 1;
            end else begin
                rs_arm = 1'b0;
                do_reset(8);
            end
        end
    endtask

    // ------------------------------------------------------------------ phases
    integer ph_i;
    task run_phase(input string name, input integer check_bounds);
        begin
            stats_clear;
            pass_min_over = 100000; pass_max_over = -100000; pass_s0 = 0; pass_s1 = 0; pass_gap_max = 0;
            pf_ov_min = 100000; pf_ov_max = -100000; rel_min = 100000; rel_max = -100000;
            for (ph_i = 0; ph_i < nlayers_run; ph_i = ph_i + 1) run_layer(ph_i, check_bounds);
            if (check_bounds)
                $display("TB_P10_WEIGHT_LOADER: phase %0s done: %0d layers, %0d PARAM_FETCH (%0d at offset 0, %0d at 16), LOAD overhead beyond rows*beats + L_first: min %0d max %0d cycles",
                         name, nlayers_run, pass_s0 + pass_s1, pass_s0, pass_s1, pass_min_over, pass_max_over);
            else
                $display("TB_P10_WEIGHT_LOADER: phase %0s done: %0d layers, %0d PARAM_FETCH (%0d at offset 0, %0d at 16)",
                         name, nlayers_run, pass_s0 + pass_s1, pass_s0, pass_s1);
            if (check_bounds)
                $display("TB_P10_WEIGHT_LOADER: phase %0s latencies: PARAM_FETCH = L_first + [%0d..%0d] cycles (bound L_first + 11), RELEASE = [%0d..%0d] cycles (bound 8)",
                         name, pf_ov_min, pf_ov_max, rel_min, rel_max);
            $display("TB_P10_WEIGHT_LOADER: phase %0s stress coverage (cycles): skid FIFO full %0d, rd_valid & !rd_ready %0d, rq_valid & !rq_ready %0d, bank refusing a beat %0d, DDR gap while streaming %0d",
                     name, cov_skid, cov_rdy_low, cov_rq_stall, cov_bulk_stall, cov_ddr_gap);
            if (!check_bounds) begin
                ck(cov_skid > 0 && cov_rdy_low > 0 && cov_rq_stall > 0 && cov_bulk_stall > 0 && cov_ddr_gap > 0,
                   {name, ": every stress mode was exercised"});
            end
            $display("TB_P10_WEIGHT_LOADER: phase %0s: %0d rows read back identical to the rows192 slice (%0d B), %0d PARAM_FETCH groups identical to params_g12",
                     name, n_row_ok, 192 * n_row_ok, n_pf_ok);
            if (nlayers_run == NLAY_ALL) begin
                ckv(n_row_ok == meta[3], {name, ": every row of the 70 layers compared (2,040 rows)"}, n_row_ok, meta[3]);
                ckv(n_pf_ok == meta[2], {name, ": every PARAM group compared (411)"}, n_pf_ok, meta[2]);
                ckv(n_req_w == meta[4], {name, ": weight requests of all layers"}, n_req_w, meta[4]);
                ckv(n_cross_w == meta[5], {name, ": weight requests crossing 4 KiB"}, n_cross_w, meta[5]);
                ckv(n_cross_p == meta[6], {name, ": param requests crossing 4 KiB"}, n_cross_p, meta[6]);
                ckv(n_req_p == meta[2], {name, ": PARAM_FETCH count"}, n_req_p, meta[2]);
                ckv(pass_s1 == meta[7], {name, ": records at offset 16 mod 32"}, pass_s1, meta[7]);
                ckv(n_beats_ret == 6 * meta[3] + 5 * meta[2], {name, ": DDR beats of the pass"}, n_beats_ret, 6 * meta[3] + 5 * meta[2]);
                ckv(n_cmd_load == meta[1] && n_cmd_comp == meta[1] && n_cmd_rel == meta[1],
                    {name, ": bank commands per layer (LOAD, COMPUTE, RELEASE)"}, n_cmd_load, meta[1]);
            end
            ck(max_out <= 4, {name, ": at most 4 requests outstanding"});
            ckv(idle_prog == 0, {name, ": no wl_progress pulse while idle"}, idle_prog, 0);
            $display("TB_P10_WEIGHT_LOADER: phase %0s: %0d requests (%0d weight, %0d param; %0d / %0d cross 4 KiB), max outstanding %0d",
                     name, n_req_w + n_req_p, n_req_w, n_req_p, n_cross_w, n_cross_p, max_out);
        end
    endtask

    // global watchdog
    initial begin
        #(10 * MAXCYC);
        $display("TB_P10_WEIGHT_LOADER: FAIL global timeout (checks=%0d errors=%0d)", checks, errors);
        $fatal(1, "TB_P10_WEIGHT_LOADER: global timeout");
    end

    integer kk;
    initial begin
        // ---- defaults of every driven signal
        wl_req_valid = 1'b0; wl_req_op = 2'd0; wl_req_row0 = 12'd0; wl_req_rows = 10'd0;
        wl_req_owner = 32'd0; wl_req_layer = 32'd0; wl_req_paddr = 32'd0; wl_done_ready = 1'b1;
        rb_valid = 1'b0; rb_owner = 32'd0; rb_layer = 32'd0; rb_tag = 32'd0; rb_row = 10'd0; rb_rsp_ready = 1'b1;
        rq_ready = 1'b0; rd_valid = 1'b0; rd_last = 1'b0; rd_error = 1'b0; rd_data = 256'd0;
        poison = {8{32'hDEAD_BEEF}};
        ddr_flush = 1'b1; rst_n = 1'b0; ex_en = 1'b0; ex_param = 1'b0; ex_addr = 32'd0; ex_left = 0;
        q_head = 0; q_tail = 0; q_cnt = 0; cur_idx = 0; gap_cnt = 0; job_req_cnt = 0; job_beat_cnt = 0;
        first_rq_cyc = -1; first_beat_cyc = -1; last_beat_cyc = -1; last_rq_cyc = -1; err_cyc = -1; stray_cyc = -1;
        n_rq_total = 0; fault_cyc = 0; fault_seen = 1'b0; p_fault = 1'b0; mon_en = 1'b0;
        beat_exp = 0; word_exp = 0; prog_cnt = 0; quiet_cnt = 0; idle_prog = 0; bulk_chk_en = 1'b0;
        last_rel_hs_cyc = -1; load_cmd_cyc = -1; last_load_cmd_cyc = -1;
        rs_arm = 1'b0; rs_fired = 1'b0; rs_kind = 99; rj_noaccept_ok = 1'b0; stall_cnt = 0; bad_cyc = -1; badkeep_at = 0;
        n_rst_done = 0;
        cov_skid = 0; cov_rdy_low = 0; cov_rq_stall = 0; cov_bulk_stall = 0; cov_ddr_gap = 0; gate_arm = 1'b0; gate_cnt = 0; gate_at = 0; gate_len = 0;
        gate_off_cyc = 0; gate_rnd = 1'b1;
        rng_ddr = 32'h1234_5679; rng_gate = 32'h0BAD_CAFE;
        j_op = 2'd0; j_row0 = 12'd0; j_rows = 10'd0; j_owner = 32'd0; j_layer = 32'd0; j_paddr = 32'd0;
        clear_injections; cfg_ideal; stats_clear;
        pass_min_over = 0; pass_max_over = 0; pass_s0 = 0; pass_s1 = 0; pass_gap_max = 0;
        // ---- plusargs and vectors
        if (!$value$plusargs("VECDIR=%s", vecdir)) begin
            $display("TB_P10_WEIGHT_LOADER: FAIL missing +VECDIR=<dir> (tools/weight_loader_vectors.py output)");
            $fatal(1, "TB_P10_WEIGHT_LOADER: missing +VECDIR");
        end
        if (!$value$plusargs("SEED=%d", seed_arg)) seed_arg = 1;
        rng_ddr = 32'h1234_5679 + 7919 * seed_arg;
        rng_gate = 32'h0BAD_CAFE + 104729 * seed_arg;
        quick = $test$plusargs("QUICK");
        stop_on_fail = $test$plusargs("STOPFAIL");
        verbose = $test$plusargs("VERBOSE");
        require_file({vecdir, "/wl_stage.hex256"});
        require_file({vecdir, "/wl_exp_rows.hex"});
        require_file({vecdir, "/wl_layers.hex"});
        require_file({vecdir, "/wl_pf_addr.hex"});
        require_file({vecdir, "/wl_exp_pf.hex"});
        require_file({vecdir, "/wl_meta.hex"});
        $readmemh({vecdir, "/wl_meta.hex"}, meta);
        stage_beats = meta[0];
        if (stage_beats < 1 || stage_beats > MEMBEATS) fatal_fail("wl_meta.hex: bad stage size");
        for (kk = 0; kk < MEMBEATS; kk = kk + 1) ddr_mem[kk] = poison;
        $readmemh({vecdir, "/wl_stage.hex256"}, ddr_mem, 0, stage_beats - 1);
        $readmemh({vecdir, "/wl_exp_rows.hex"}, exp_row, 0, NROWS_ALL - 1);
        $readmemh({vecdir, "/wl_layers.hex"}, layer_tab, 0, NLAY_ALL - 1);
        $readmemh({vecdir, "/wl_pf_addr.hex"}, pf_addr, 0, NGRP_ALL - 1);
        $readmemh({vecdir, "/wl_exp_pf.hex"}, exp_pf, 0, NGRP_ALL - 1);
        if (stage_beats > MEMBEATS || meta[1] != NLAY_ALL || meta[2] != NGRP_ALL || meta[3] != NROWS_ALL)
            fatal_fail("wl_meta.hex does not describe the 70 layer / 2,040 row / 411 group program");
        if (ddr_mem[stage_beats - 1] === poison) fatal_fail("wl_stage.hex256 shorter than wl_meta.hex says");
        nlayers_run = NLAY_ALL;
        if ($value$plusargs("NLAYERS=%d", kk)) begin
            if (kk >= 1 && kk <= NLAY_ALL) nlayers_run = kk;
        end
        $display("TB_P10_WEIGHT_LOADER: BULK=%0d, weight stage base 0x%08h, %0d beats stage image, %0d layers, %0d groups, seed %0d",
                 BULK, WSTAGE_BASE, stage_beats, nlayers_run, NGRP_ALL, seed_arg);
        if (BASE_OFFSET[11:0] != 12'd0) fatal_fail("BASE_OFFSET must be a multiple of 4 KiB");
        pick_recovery;

        // ---- reset and idle state
        repeat (3) @(posedge clk);
        do_reset(8);
        idle_checks("power-up");

        // ---- A: ideal DDR, bounds
        cfg_ideal;
        run_phase("A (ideal DDR, L_first 12)", 1);
        // the RELEASE -> LOAD_ARM gap
        pass_gap_max = 0;
        run_gap_pair(3, 4);
        run_gap_pair(nlayers_run - 1, 0);
        $display("TB_P10_WEIGHT_LOADER: RELEASE request -> next LOAD command: %0d cycles (limit 12)", pass_gap_max);

        // ---- B: random DDR and bank gate
        if (!quick) begin
            cfg_random;
            run_phase("B (random DDR latency 0..24, ready 50%, gaps, bank gate 75%)", 0);
            cfg_ideal;
        end

        // ---- C: directed
        test_nonfree;
        test_rderr(1, 0);
        test_rderr(7, 0);
        test_rderr(0, 1);
        test_rderr_pending;
        test_bad_beat;
        test_timeout(0);
        test_noaccept_timeout;
        test_timeout(25);
        test_long_latency;
        test_gate(40, 0);
        test_gate(100, 1);
        test_stall(0, 30, 0);  test_stall(0, 100, 1);
        test_stall(1, 30, 0);  test_stall(1, 100, 1);
        test_stall(2, 30, 0);  test_stall(2, 100, 1);
        for (kk = 0; kk <= 4; kk = kk + 1) test_bank_err(kk);
        test_release_err(0);
        test_release_err(1);
        for (kk = 0; kk <= 6; kk = kk + 1) test_badjob(kk);
        test_lastpos(1);
        test_lastpos(2);
        test_stray;
        test_done_hold;
        test_param_only(60);
        test_sizes;
        $display("TB_P10_WEIGHT_LOADER: C directed tests done (C1 non-FREE, C2 rd_error x3, C2b/C2c, C3/C3b timeouts, C4 long latency, C5 bulk gate, C6 stalls x6, C7 bank errors x5, C8 RELEASE refused x2, C9 bad jobs x7, C10 rd_last/stray x3, C11 done hold, C12 PARAM only, C13 sizes): checks so far %0d, errors %0d",
                 checks, errors);

        // ---- D: reset in every state
        for (kk = 0; kk <= 18; kk = kk + 1) test_reset_state(kk, 8);
        if (!quick) for (kk = 0; kk <= 18; kk = kk + 1) test_reset_state(kk, 1);
        $display("TB_P10_WEIGHT_LOADER: D reset in every FSM situation: %0d reset-in-state tests completed (19 situations x %0d reset length(s)), each followed by a clean recovery layer: checks so far %0d, errors %0d",
                 n_rst_done, quick ? 1 : 2, checks, errors);
        ckv(n_rst_done == (quick ? 19 : 38), "D: all reset-in-state tests completed", n_rst_done, quick ? 19 : 38);

        // ---- verdict
        do_reset(8);
        idle_checks("final");
        $display("TB_P10_WEIGHT_LOADER: %0d cycles simulated, BULK=%0d", cyc, BULK);
        if (errors == 0) begin
            $display("TB_P10_WEIGHT_LOADER: PASS checks=%0d errors=%0d", checks, errors);
            $finish;
        end else begin
            $display("TB_P10_WEIGHT_LOADER: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_WEIGHT_LOADER: %0d check(s) failed", errors);
        end
    end

endmodule
