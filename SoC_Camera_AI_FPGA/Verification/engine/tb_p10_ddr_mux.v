// tb_p10_ddr_mux.v - INDEPENDENT self-checking testbench of eits_p10_ddr_mux and eits_p10_dp_reset (block DM, WP4).
//
// Written by the DV engineer from the Phase 12 contract (S1.3, S1.7, S2, S7.1, S8) and the Spec only, without reading the
// DUT body, the author testbench or the author tools (contract S7.1).  Expected values come from the Python reference
// Verification/engine/p10_dm_ref.py (vector files in +VECDIR) and from the transaction scoreboard of p10_dm_tb_mon.vh, which
// derives every expectation from the interface handshakes of the requesters / write sources and from the master port.
//
// Structure
//   p10_dm_mem_model.v   engine-master DDR model (random ready / latency / bubbles, in-order return, error injection, masked
//                        write window with checksum, stray beat / stray completion injection)
//   p10_dm_tb_dut.vh     DUT instance (96 ports)           p10_dm_funcs.vh   hash / chain / mask functions (KAT-checked)
//   this file            wiring, probe and mutation layers, requester / consumer / write agents, dp_reset instance
//   p10_dm_tb_mon.vh     scoreboard and protocol monitors  p10_dm_tb_phases.vh  test phases and the verdict
// Plusargs: +VECDIR=<dir> (required)  +NBEATS=<n> (beats per big phase, must equal the generator's value)  +SEED=<n>
//           +MAXERR=<n>  +PHASES=<hex mask>  +MUT=<id> (port-level mutation, the testbench must FAIL)  +NOPROBE  +VERBOSE
// Verdict:  TB_P10_DDR_MUX: PASS checks=N errors=0   or   TB_P10_DDR_MUX: FAIL ...   (exit status via $fatal)
//
// COVERAGE NOTES (check code = 'code=' of the ERROR lines, names in ename() of p10_dm_tb_mon.vh; phases = +PHASES bits)
//   S2.2 requester protocol, one grant per cycle ........ 2 10 19 20 33 41            phases DIR BIG (all)
//   S2.3 master request order / alignment / beats ....... 6 7 8 9, 4 KiB straddles     DIR (directed), REAL (46/1548, 13/411, 19/504)
//   S2.3 in-order return, data, last, error per beat .... 14 15 16 17 + Python chains 50 51 (loss, duplication, order)   DIR BIG ERR REAL
//   S2.3 caps R0 1 / R1 8 / R2 24 / R3 16 / R4 8, TAG ... 4 5 62 69 (round-robin bound)  CAPS (reached exactly), BIG
//   S2.2 R0 absorb FIFO (16 beats, 33 cycle/beat) ....... 13 58 64                      HOL R0ADV REAL (mutant 25)
//   S2.1 write mask / order / done / error routing ...... 39 44 45 46 47 48 49 52 53    DIR BIG ERR (window image checksum)
//   S1.3 abort, orphans, cut write + termination beat ... 3 37 14 42 43 21 22 23 57 30   ABORT (3,873 aborts at 10^6), FAULT
//   S1.3 sticky fault, code 0x0B ........................ 27 28 29 30 61 65 66 78       FAULT, every other phase (no spurious fault)
//   S1.3 dp reset (stretch >= 8, power-up) .............. 70-76                          background stimulus from p10_dm_ref.py
//   S1.7 slices a/b/e, rq_ready = f(rq_valid, regs) ..... 59 (mid-cycle probe), 9 18 40 (exact latencies), 1 (X)  PROBE, DIR, XDRIVE
//   S1.4 progress ....................................... 31 32                          every phase
//   S2.3 throughput (12 cycle latency, 1 beat/cycle) .... 63                             THR
//   S8 acceptance: 10^6 random beats per direction, caps, R0 absorb, abort/orphan, errors, no loss/duplication   BIG ABORT ERR HOL
// NOT COVERED: GowinSynthesis timing/area (yosys numbers only, run_ddr_mux_tb.sh area); the structural proof of the combinational
//   cones (the author's cone tool; here only the dynamic probe); X robustness only in the 4-state iverilog run (XDRIVE); the
//   behaviour after a protocol violation beyond 'fault rises, is sticky, clears with the abort' (unspecified by the contract);
//   exhaustive wr_sel / abort alignments (random, 3,873 aborts); CDC and the SoC glue (outside the block).
`timescale 1ns/1ps
`ifndef DUT_MOD
`define DUT_MOD eits_p10_ddr_mux
`endif
`ifndef DPR_MOD
`define DPR_MOD eits_p10_dp_reset
`endif

module tb_p10_ddr_mux;
  parameter integer CAP0          = 1;
  parameter integer CAP1          = 8;
  parameter integer CAP2          = 24;
  parameter integer CAP3          = 16;
  parameter integer CAP4          = 8;
  parameter integer TAG_DEPTH     = 32;
  parameter integer R0_FIFO_DEPTH = 16;
  parameter integer MAX_BEATS     = 16;
  parameter integer WR_CAP        = 32;
  parameter integer CHECK_PROTO   = 1;
  parameter integer DPR_STRETCH   = 8;
  parameter integer RD_MAXREQ     = 262144;
  parameter integer WR_MAXREQ     = 1048576;

`include "p10_dm_funcs.vh"

  // ------------------------------------------------------------------------------------------------ clock and reset
  reg clk = 1'b0;
  always #5 clk = ~clk;
  reg rst_n = 1'b0;                          // environment reset: DUT, memory model, agents, monitor

  // ------------------------------------------------------------------------------------------------ agent outputs
  reg           a_abort_req = 1'b0;
  reg  [4:0]    a_rq_valid  = 5'd0;
  reg  [159:0]  a_rq_addr   = 160'd0;
  reg  [39:0]   a_rq_beats  = 40'd0;
  reg  [4:0]    a_rd_ready  = 5'd0;          // [0] = rd_ready_0
  reg  [1:0]    a_wr_sel    = 2'd0;
  reg  [3:0]    a_wq_valid  = 4'd0;
  reg  [127:0]  a_wq_addr   = 128'd0;
  reg  [1023:0] a_wq_data   = 1024'd0;
  reg  [127:0]  a_wq_mask   = 128'd0;
  reg  [3:0]    a_wq_last   = 4'd0;

  // ------------------------------------------------------------------------------------------------ memory model
  wire          m_rd_req_ready, m_rd_data_valid, m_rd_data_last, m_rd_data_error;
  wire [255:0]  m_rd_data;
  wire          m_wr_ready, m_wr_rsp_done, m_wr_rsp_error;
  wire [63:0]   m_img_sum, m_img_xor;
  wire [31:0]   m_st_rd_req, m_st_rd_beat, m_st_wr_beat, m_st_wr_req, m_st_oob, m_st_stray;
  wire [15:0]   m_rdq_cnt, m_wrq_cnt;
  reg  [8:0]    c_req_p = 9'd256;
  reg  [7:0]    c_lat_min = 8'd0, c_lat_max = 8'd0;
  reg  [8:0]    c_gap_p = 9'd0;
  reg           c_rd_hold = 1'b0;
  reg  [8:0]    c_wr_p = 9'd256;
  reg  [7:0]    c_done_min = 8'd0, c_done_max = 8'd0;
  reg           c_wr_hold = 1'b0;
  reg  [15:0]   c_rd_thr = 16'd0, c_wr_thr = 16'd0;
  reg           c_win_strict = 1'b0, c_store_en = 1'b0;
  reg  [63:0]   c_seed = 64'd1;
  reg           c_inj_rd_beat = 1'b0, c_inj_rd_last = 1'b0, c_inj_wr_done = 1'b0, c_inj_wr_err = 1'b0;
  reg           c_img_init = 1'b0, c_img_calc = 1'b0;
  reg           c_badlast = 1'b0;

  // ------------------------------------------------------------------------------------------------ probe layer (DUT inputs)
  // pr_act[k] flips every bit of an input group for the mid-cycle combinational-dependency probe (see phases)
  reg  [15:0]   pr_act = 16'd0;
  wire          i_abort_req = a_abort_req ^ pr_act[0];
  wire [4:0]    i_rq_valid  = a_rq_valid ^ {5{pr_act[1]}};
  wire [4:0]    i_rd_ready  = a_rd_ready ^ {5{pr_act[3]}};
  wire [1:0]    i_wr_sel    = a_wr_sel ^ {2{pr_act[4]}};
  wire [3:0]    i_wq_valid  = a_wq_valid ^ {4{pr_act[5]}};
  reg           cf_xdrive = 1'b0;                  // drive X on the payload of channels whose valid is low (X robustness)
  wire [159:0]  i_rq_addr;
  wire [39:0]   i_rq_beats;
  wire [127:0]  i_wq_addr;
  wire [1023:0] i_wq_data;
  wire [127:0]  i_wq_mask;
  wire [3:0]    i_wq_last;
  wire [255:0]  i_mem_rd_data;
  wire          i_mem_rd_data_last, i_mem_rd_data_error;
  genvar gi;
  generate
    for (gi = 0; gi < 160; gi = gi + 1) begin : g_rqa
      assign i_rq_addr[gi] = (cf_xdrive && !a_rq_valid[gi / 32]) ? 1'bx : (a_rq_addr[gi] ^ pr_act[2]);
    end
    for (gi = 0; gi < 40; gi = gi + 1) begin : g_rqb
      assign i_rq_beats[gi] = (cf_xdrive && !a_rq_valid[gi / 8]) ? 1'bx : (a_rq_beats[gi] ^ pr_act[2]);
    end
    for (gi = 0; gi < 128; gi = gi + 1) begin : g_wqa
      assign i_wq_addr[gi] = (cf_xdrive && !a_wq_valid[gi / 32]) ? 1'bx : (a_wq_addr[gi] ^ pr_act[6]);
      assign i_wq_mask[gi] = (cf_xdrive && !a_wq_valid[gi / 32]) ? 1'bx : (a_wq_mask[gi] ^ pr_act[6]);
    end
    for (gi = 0; gi < 1024; gi = gi + 1) begin : g_wqd
      assign i_wq_data[gi] = (cf_xdrive && !a_wq_valid[gi / 256]) ? 1'bx : (a_wq_data[gi] ^ pr_act[6]);
    end
    for (gi = 0; gi < 4; gi = gi + 1) begin : g_wql
      assign i_wq_last[gi] = (cf_xdrive && !a_wq_valid[gi]) ? 1'bx : (a_wq_last[gi] ^ pr_act[6]);
    end
    for (gi = 0; gi < 256; gi = gi + 1) begin : g_mrd
      assign i_mem_rd_data[gi] = (cf_xdrive && !m_rd_data_valid) ? 1'bx : (m_rd_data[gi] ^ pr_act[8]);
    end
  endgenerate
  assign i_mem_rd_data_last  = (cf_xdrive && !m_rd_data_valid) ? 1'bx : (m_rd_data_last ^ pr_act[8]);
  assign i_mem_rd_data_error = (cf_xdrive && !m_rd_data_valid) ? 1'bx : (m_rd_data_error ^ pr_act[8]);
  wire          i_mem_rd_req_ready   = m_rd_req_ready ^ pr_act[7];
  wire          i_mem_rd_data_valid  = m_rd_data_valid ^ pr_act[8];
  wire          i_mem_wr_ready       = m_wr_ready ^ pr_act[9];
  wire          i_mem_wr_rsp_done    = m_wr_rsp_done ^ pr_act[10];
  wire          i_mem_wr_rsp_error   = m_wr_rsp_error ^ pr_act[10];

  // ------------------------------------------------------------------------------------------------ raw DUT outputs
  wire [4:0]    u_rq_ready;
  wire [4:0]    u_rd_valid;                  // [0] = rd_valid_0
  wire [255:0]  u_rd0_data, u_rd_data;
  wire          u_rd0_last, u_rd0_error, u_rd_last, u_rd_error;
  wire [3:0]    u_wq_ready, u_wr_done, u_wr_err;
  wire          u_mem_rd_req_valid, u_mem_rd_data_ready;
  wire [31:0]   u_mem_rd_req_addr;
  wire [15:0]   u_mem_rd_req_beats;
  wire          u_mem_wr_valid, u_mem_wr_last;
  wire [31:0]   u_mem_wr_addr, u_mem_wr_mask;
  wire [255:0]  u_mem_wr_data;
  wire [5:0]    u_rd_outstanding, u_wr_outstanding;
  wire          u_idle, u_r0_idle, u_fault, u_progress;
  wire [7:0]    u_fault_code;

`include "p10_dm_tb_dut.vh"

  // ------------------------------------------------------------------------------------------------ output layer (mutations)
  // mx_* are zero in a normal run; +MUT=<id> activates exactly one port-level mutation to prove the checks are live.
  reg           mx_rd_data = 1'b0, mx_rd0_data = 1'b0, mx_rd_last = 1'b0, mx_rd_err_clr = 1'b0, mx_rd_valid_swap = 1'b0;
  reg           mx_rd_valid_drop = 1'b0, mx_rd_valid_dup = 1'b0, mx_mrq_addr = 1'b0, mx_mrq_beats = 1'b0;
  reg           mx_mw_data = 1'b0, mx_mw_mask = 1'b0, mx_mw_addr = 1'b0, mx_mw_last = 1'b0;
  reg           mx_done_swap = 1'b0, mx_done_drop = 1'b0, mx_done_dup = 1'b0, mx_err_clr = 1'b0;
  reg           mx_rdout = 1'b0, mx_wrout = 1'b0, mx_idle_hi = 1'b0, mx_fault_clr = 1'b0, mx_prog_zero = 1'b0;
  reg           mx_ready_dbl = 1'b0, mx_stall_r0 = 1'b0, mx_rd0_valid_drop = 1'b0, mx_wq_ready_all = 1'b0;
  reg           mx_term_mask = 1'b0, mx_stale_after_abort = 1'b0, mx_rd_err_set = 1'b0, mx_r0_last = 1'b0;
  reg           mx_grant_abort = 1'b0, mx_wr_abort = 1'b0, mx_comb_rq = 1'b0, mx_comb_rdr = 1'b0, mx_term_drop = 1'b0;
  reg           mx_done_orphan = 1'b0, mx_fault_flick = 1'b0, mx_abort_ph = 1'b0, mx_abort_win = 1'b0, mx_p_fault = 1'b0;
  reg  [4:0]    o_rd_valid_dupreg = 5'd0;
  reg  [3:0]    o_done_dupreg = 4'd0;

  wire [4:0]    o_rq_ready = (mx_ready_dbl ? (a_rq_valid & 5'h1F) : (u_rq_ready & (mx_comb_rq ? {5{i_mem_rd_req_ready}} : 5'h1F))) |
                             ((mx_grant_abort && mx_abort_ph) ? a_rq_valid : 5'd0);
  wire [4:0]    o_rd_valid_b = {u_rd_valid[4:1] & {4{~mx_rd_valid_drop}}, u_rd_valid[0] & ~mx_rd0_valid_drop};
  wire [4:0]    o_rd_valid = (mx_rd_valid_swap ? {o_rd_valid_b[1], o_rd_valid_b[4:2], o_rd_valid_b[0]} : o_rd_valid_b)
                             | (mx_rd_valid_dup ? o_rd_valid_dupreg : 5'd0);
  wire [255:0]  o_rd0_data = u_rd0_data ^ {255'd0, mx_rd0_data};
  wire          o_rd0_last = u_rd0_last ^ mx_r0_last;
  wire          o_rd0_error = u_rd0_error;
  wire [255:0]  o_rd_data = u_rd_data ^ {255'd0, mx_rd_data};
  wire          o_rd_last = u_rd_last ^ mx_rd_last;
  wire          o_rd_error = (u_rd_error & ~mx_rd_err_clr) | mx_rd_err_set;
  wire [3:0]    o_wq_ready = u_wq_ready | {4{mx_wq_ready_all}} | ((mx_wr_abort && mx_abort_ph) ? a_wq_valid : 4'd0);
  wire [3:0]    o_wr_done = (mx_done_drop ? 4'd0 : (mx_done_swap ? {u_wr_done[2:0], u_wr_done[3]} : u_wr_done))
                            | (mx_done_dup ? o_done_dupreg : 4'd0) | ((mx_done_orphan && mx_abort_win && m_wr_rsp_done) ? 4'b0001 : 4'd0);
  wire [3:0]    o_wr_err = u_wr_err & {4{~mx_err_clr}};
  wire          o_mem_rd_req_valid = u_mem_rd_req_valid;
  wire [31:0]   o_mem_rd_req_addr = u_mem_rd_req_addr ^ {28'd0, mx_mrq_addr, 3'd0};
  wire [15:0]   o_mem_rd_req_beats = u_mem_rd_req_beats + {15'd0, mx_mrq_beats};
  wire          o_mem_rd_data_ready = u_mem_rd_data_ready & ~mx_stall_r0 & (mx_comb_rdr ? i_mem_rd_data_valid : 1'b1);
  wire          o_mem_wr_valid = u_mem_wr_valid & ~(mx_term_drop & (u_mem_wr_mask == 32'd0) & u_mem_wr_last);
  wire [31:0]   o_mem_wr_addr = u_mem_wr_addr + (mx_mw_addr ? 32'd32 : 32'd0);
  wire [255:0]  o_mem_wr_data = u_mem_wr_data ^ {255'd0, mx_mw_data};
  wire [31:0]   o_mem_wr_mask = u_mem_wr_mask ^ {31'd0, mx_mw_mask} | {32{mx_term_mask & ~u_mem_wr_mask[0] & u_mem_wr_last}};
  wire          o_mem_wr_last = u_mem_wr_last & ~mx_mw_last;
  wire [5:0]    o_rd_outstanding = u_rd_outstanding + {5'd0, mx_rdout};
  wire [5:0]    o_wr_outstanding = u_wr_outstanding + {5'd0, mx_wrout};
  wire          o_idle = u_idle | mx_idle_hi;
  wire          o_r0_idle = u_r0_idle;
  wire          o_fault = u_fault & ~mx_fault_clr & ~(mx_fault_flick & mx_p_fault);
  wire [7:0]    o_fault_code = u_fault_code;
  wire          o_progress = u_progress & ~mx_prog_zero;

  // ------------------------------------------------------------------------------------------------ memory model instance
  p10_dm_mem_model #(.WIN_LINES(32768), .WIN_BASE(32'h1030_0000)) u_mem (
    .clk(clk), .rst_n(rst_n),
    .mem_rd_req_valid(o_mem_rd_req_valid), .mem_rd_req_ready(m_rd_req_ready),
    .mem_rd_req_addr(o_mem_rd_req_addr), .mem_rd_req_beats(o_mem_rd_req_beats),
    .mem_rd_data_ready(o_mem_rd_data_ready), .mem_rd_data_valid(m_rd_data_valid),
    .mem_rd_data(m_rd_data), .mem_rd_data_last(m_rd_data_last), .mem_rd_data_error(m_rd_data_error),
    .mem_wr_valid(o_mem_wr_valid), .mem_wr_ready(m_wr_ready), .mem_wr_addr(o_mem_wr_addr),
    .mem_wr_data(o_mem_wr_data), .mem_wr_mask(o_mem_wr_mask), .mem_wr_last(o_mem_wr_last),
    .mem_wr_rsp_done(m_wr_rsp_done), .mem_wr_rsp_error(m_wr_rsp_error),
    .cfg_req_p(c_req_p), .cfg_lat_min(c_lat_min), .cfg_lat_max(c_lat_max), .cfg_gap_p(c_gap_p),
    .cfg_rd_hold(c_rd_hold), .cfg_wr_p(c_wr_p), .cfg_done_min(c_done_min), .cfg_done_max(c_done_max),
    .cfg_wr_hold(c_wr_hold), .cfg_rd_thr(c_rd_thr), .cfg_wr_thr(c_wr_thr), .cfg_win_strict(c_win_strict),
    .cfg_store_en(c_store_en), .cfg_seed(c_seed),
    .inj_rd_beat(c_inj_rd_beat), .inj_rd_last(c_inj_rd_last), .inj_wr_done(c_inj_wr_done), .inj_wr_err(c_inj_wr_err), .cfg_badlast(c_badlast),
    .img_init(c_img_init), .img_calc(c_img_calc),
    .img_sum(m_img_sum), .img_xor(m_img_xor),
    .st_rd_req(m_st_rd_req), .st_rd_beat(m_st_rd_beat), .st_wr_beat(m_st_wr_beat), .st_wr_req(m_st_wr_req),
    .st_oob(m_st_oob), .st_stray(m_st_stray), .st_rdq_cnt(m_rdq_cnt), .st_wrq_cnt(m_wrq_cnt)
  );

  // ------------------------------------------------------------------------------------------------ agent configuration
  reg           ag_rst = 1'b0;                       // reset the agents (pulse set at the falling edge)
  reg  [4:0]    cf_ren = 5'd0;
  reg           cf_wen = 1'b0;
  reg           cf_wrap = 1'b0;
  reg           cf_r0_serial = 1'b1;
  reg           cf_gap_en = 1'b1;
  integer       cf_pause_p = 0;
  integer       cf_rdy_mode [0:4];                   // 0 always, 1 random, 2 serial, 3 stalled, 4 burst
  integer       cf_rdy_p [0:4];
  integer       cf_rdy_ser [0:4];
  integer       cf_rdy_on [0:4];
  integer       cf_rdy_off [0:4];
  integer       cf_wbub_p = 0;
  integer       cf_decoy_p = 0;
  reg           cf_wsel_robust = 1'b1;
  integer       cf_glitch_p = 0;
  reg           cf_drop [0:4];                       // abort policy of the requesters: drop the pending request
  reg           cf_wdrop_pending = 1'b1;             // abort policy of the write agent for a not yet started request
  reg           pub_wr_quiet = 1'b1;                 // published by the monitor (NBA)

  // scripts
  reg  [63:0]   rd_mem [0:5*RD_MAXREQ-1];
  reg  [63:0]   wr_mem [0:WR_MAXREQ-1];
  reg  [63:0]   exp_mem [0:63];
  integer       rp [0:4];
  integer       rcnt [0:4];
  integer       r_gap [0:4];
  reg  [63:0]   r_rs [0:4];
  reg           inj_v [0:4];
  reg  [31:0]   inj_a [0:4];
  reg  [7:0]    inj_b [0:4];
  integer       r0_sent = 0, r0_got = 0;
  integer       wp = 1, wcnt = 0, w_gap = 0;
  reg  [63:0]   w_rs = 64'd1;
  integer       w_ph = 0;                            // 0 between, 1 presenting, 2 bubble, 3 wait for wr_sel
  integer       w_src = 0, w_n = 1, w_k = 0, w_mm = 0, w_bub = 0, w_sd = 0, w_next_src = 0, w_nsm = 0;
  reg  [31:0]   w_a0 = 32'd0, w_idx = 32'd0;
  reg           w_nc = 1'b0;
  reg  [1:0]    w_sel_intent = 2'd0;
  reg           w_gl_pend = 1'b0;
  // one-shot write injection (violation tests)
  reg           winj_v = 1'b0, winj_nc = 1'b0;
  integer       winj_src = 0, winj_n = 1, winj_mm = 0;
  reg  [31:0]   winj_a = 32'd0, winj_idx = 32'd0;
  // consumers
  integer       c_cnt [0:4];
  integer       c_ph [0:4];
  reg  [63:0]   c_rs [0:4];
  reg           c_done_flag;
  integer       dcy_cool [0:3];
  integer       cov_decoy = 0;

  integer       ii;
  initial begin
    for (ii = 0; ii < 5; ii = ii + 1) begin
      cf_rdy_mode[ii] = 0; cf_rdy_p[ii] = 256; cf_rdy_ser[ii] = 0; cf_rdy_on[ii] = 8; cf_rdy_off[ii] = 8;
      cf_drop[ii] = 1'b0; rp[ii] = 1; rcnt[ii] = 0; r_gap[ii] = 0; inj_v[ii] = 1'b0; inj_a[ii] = 32'd0; inj_b[ii] = 8'd0;
      r_rs[ii] = 64'h1234567 + ii; c_rs[ii] = 64'h7654321 + 3 * ii; c_cnt[ii] = 0; c_ph[ii] = 0;
    end
    for (ii = 0; ii < 4; ii = ii + 1) dcy_cool[ii] = 0;
  end

  function automatic [63:0] xs(input [63:0] s);
    reg [63:0] t;
    begin
      t = s ^ (s << 13);
      t = t ^ (t >> 7);
      t = t ^ (t << 17);
      xs = t;
    end
  endfunction

  // ------------------------------------------------------------------------------------------------ read requester agents
  always @(posedge clk) begin : rd_agent
    integer r, nxt;
    reg hs, slot, drop_now, pause_ok;
    reg [63:0] ent, ent2;
    for (r = 0; r < 5; r = r + 1) begin
      r_rs[r] = xs(r_rs[r]);
      if (!rst_n || ag_rst) begin
        a_rq_valid[r] <= 1'b0;
        a_rq_addr[32*r +: 32] <= 32'd0;
        a_rq_beats[8*r +: 8] <= 8'd0;
        if (ag_rst && rst_n) begin
          rp[r] = 1;
          ent = (rcnt[r] >= 1) ? rd_mem[r*RD_MAXREQ + 1] : 64'd0;
          r_gap[r] = cf_gap_en ? ent[63:48] : 0;
        end
        if (r == 0) begin r0_sent = 0; r0_got = 0; end
      end else begin
        hs = a_rq_valid[r] && o_rq_ready[r];
        drop_now = 1'b0;
        if (r == 0 && o_rd_valid[0] && a_rd_ready[0]) r0_got = r0_got + 1;
        if (hs) begin
          a_rq_valid[r] <= 1'b0;
          if (r == 0) r0_sent = r0_sent + a_rq_beats[7:0];
        end
        if (a_abort_req) begin
          if (r == 0) r0_sent = r0_got;
          if (cf_drop[r]) begin
            a_rq_valid[r] <= 1'b0;
            drop_now = 1'b1;
          end
        end
        slot = !a_rq_valid[r] || hs;
        pause_ok = (cf_pause_p == 0) || (r_rs[r][15:8] >= cf_pause_p);
        if (slot && !drop_now) begin
          if (inj_v[r]) begin
            a_rq_valid[r] <= 1'b1;
            a_rq_addr[32*r +: 32] <= inj_a[r];
            a_rq_beats[8*r +: 8] <= inj_b[r];
            inj_v[r] = 1'b0;
          end else if (cf_ren[r] && (r != 0 || !cf_r0_serial || r0_sent == r0_got)) begin
            if (r_gap[r] > 0) r_gap[r] = r_gap[r] - 1;
            else if (pause_ok && (rp[r] <= rcnt[r] || (cf_wrap && rcnt[r] > 0))) begin
              if (rp[r] > rcnt[r]) rp[r] = 1;
              ent = rd_mem[r*RD_MAXREQ + rp[r]];
              a_rq_valid[r] <= 1'b1;
              a_rq_addr[32*r +: 32] <= ent[31:0];
              a_rq_beats[8*r +: 8] <= ent[39:32];
              rp[r] = rp[r] + 1;
              nxt = (rp[r] > rcnt[r] && cf_wrap) ? 1 : rp[r];
              if (nxt <= rcnt[r]) begin
                ent2 = rd_mem[r*RD_MAXREQ + nxt];
                r_gap[r] = cf_gap_en ? ent2[63:48] : 0;
              end else r_gap[r] = 0;
            end
          end
        end
      end
    end
  end

  // ------------------------------------------------------------------------------------------------ read consumers (rd_ready registers)
  always @(posedge clk) begin : cons_agent
    integer r;
    reg hs;
    for (r = 0; r < 5; r = r + 1) begin
      c_rs[r] = xs(c_rs[r]);
      if (!rst_n || ag_rst) begin
        a_rd_ready[r] <= (cf_rdy_mode[r] == 0);
        c_cnt[r] = 0;
        c_ph[r] = 0;
      end else begin
        hs = o_rd_valid[r] && a_rd_ready[r];
        case (cf_rdy_mode[r])
          0: a_rd_ready[r] <= 1'b1;
          1: a_rd_ready[r] <= (cf_rdy_p[r] >= 256) ? 1'b1 : (c_rs[r][23:16] < cf_rdy_p[r]);
          2: begin
            if (hs) begin
              a_rd_ready[r] <= 1'b0;
              c_cnt[r] = cf_rdy_ser[r];
              if (cf_rdy_ser[r] == 0) a_rd_ready[r] <= 1'b1;
            end else if (!a_rd_ready[r]) begin
              if (c_cnt[r] > 0) c_cnt[r] = c_cnt[r] - 1;
              if (c_cnt[r] == 0) a_rd_ready[r] <= 1'b1;
            end
          end
          3: a_rd_ready[r] <= 1'b0;
          default: begin
            if (c_ph[r] == 0) begin
              a_rd_ready[r] <= 1'b1;
              c_cnt[r] = c_cnt[r] + 1;
              if (c_cnt[r] >= cf_rdy_on[r]) begin c_ph[r] = 1; c_cnt[r] = 0; end
            end else begin
              a_rd_ready[r] <= 1'b0;
              c_cnt[r] = c_cnt[r] + 1;
              if (c_cnt[r] >= cf_rdy_off[r]) begin c_ph[r] = 0; c_cnt[r] = 0; end
            end
          end
        endcase
      end
    end
  end

  // ------------------------------------------------------------------------------------------------ write agent
  task w_present_beat;
    reg [31:0] aa;
    begin
      aa = ((w_a0 & 32'hFFFFFFE0) + 32 * w_k) | (w_a0 & 32'h0000001F);
      if (w_nc && w_k >= 1) aa = aa + 32'h40;
      a_wq_valid[w_src] <= 1'b1;
      a_wq_addr[32*w_src +: 32] <= aa;
      a_wq_data[256*w_src +: 256] <= f_wr_word(w_idx, w_k[7:0]);
      a_wq_mask[32*w_src +: 32] <= f_mask(w_mm[3:0], w_idx, w_k[7:0]);
      a_wq_last[w_src] <= (w_k == w_n - 1);
    end
  endtask

  always @(posedge clk) begin : wr_agent
    integer w, nsrc, nsm_l, rem;
    reg hs, ok, need_sw, have_next, early;
    reg [63:0] ent, nent;
    w_rs = xs(w_rs);
    if (!rst_n || ag_rst) begin
      a_wq_valid <= 4'd0;
      w_ph = 0;
      w_gl_pend = 1'b0;
      if (ag_rst && rst_n) begin
        wp = 1;
        ent = (wcnt >= 1) ? wr_mem[1] : 64'd0;
        w_gap = cf_gap_en ? ent[63:48] : 0;
      end
    end else begin
      // peek at the next script entry (source and select mode) for the decoy exclusion
      have_next = (wp <= wcnt) || (cf_wrap && wcnt > 0);
      nent = have_next ? wr_mem[(wp <= wcnt) ? wp : 1] : 64'd0;
      w_next_src = nent[45:44];
      w_nsm = nent[47:46];
      if (winj_v) w_next_src = winj_src;
      // glitch restore
      if (w_gl_pend) begin
        a_wr_sel <= w_sel_intent;
        w_gl_pend = 1'b0;
      end
      hs = (w_ph == 1) && a_wq_valid[w_src] && o_wq_ready[w_src];
      if (hs) begin
        a_wq_valid[w_src] <= 1'b0;
        if (w_k == w_n - 1) begin
          w_ph = 0;
        end else begin
          w_k = w_k + 1;
          rem = w_n - w_k;
          if (cf_wsel_robust && cf_glitch_p > 0 && rem >= 2 && !w_gl_pend && (w_rs[15:8] < cf_glitch_p)) begin
            a_wr_sel <= w_rs[17:16];
            w_gl_pend = 1'b1;
          end
          if (cf_wsel_robust && w_nsm == 2 && have_next && rem >= 1 && w_rs[31:24] < 80) begin
            a_wr_sel <= w_next_src[1:0];
            w_sel_intent = w_next_src[1:0];
            w_gl_pend = 1'b0;
          end
          if (cf_wbub_p > 0 && w_rs[39:32] < cf_wbub_p) begin
            w_ph = 2;
            w_bub = 1 + w_rs[43:40] % 6;
          end else begin
            w_present_beat;
          end
        end
      end else if (w_ph == 2) begin
        w_bub = w_bub - 1;
        if (w_bub <= 0) begin
          w_present_beat;
          w_ph = 1;
        end
      end else if (w_ph == 3) begin
        w_sd = w_sd - 1;
        if (w_sd <= 0) begin
          w_present_beat;
          w_ph = 1;
        end
      end
      // abort: the writer drops the request in flight (datapath reset); a request not started yet may stay
      if (a_abort_req) begin
        if (w_ph != 0 && (w_k > 0 || a_wq_valid[w_src] == 1'b0 || !cf_wdrop_pending || 1'b1)) begin
          if (!(hs && w_k == w_n - 1 && w_ph == 0)) begin
            a_wq_valid[w_src] <= 1'b0;
            w_ph = 0;
          end
        end
      end
      // start the next request
      if (w_ph == 0 && cf_wen && !a_abort_req && (winj_v || have_next)) begin
        if (!winj_v && w_gap > 0) w_gap = w_gap - 1;
        else begin
          if (winj_v) begin
            nsrc = winj_src; nsm_l = 0;
            w_a0 = winj_a; w_mm = winj_mm; w_n = winj_n; w_idx = winj_idx; w_nc = winj_nc;
          end else begin
            if (wp > wcnt) wp = 1;
            ent = wr_mem[wp];
            nsrc = ent[45:44]; nsm_l = ent[47:46];
            w_a0 = ent[31:0]; w_n = ent[39:32]; w_mm = ent[43:40]; w_idx = wp - 1; w_nc = 1'b0;
          end
          if (!cf_wsel_robust) nsm_l = 0;
          need_sw = (w_sel_intent != nsrc[1:0]);
          ok = 1'b1;
          if (need_sw && nsm_l == 0 && !pub_wr_quiet) ok = 1'b0;
          if (ok) begin
            if (winj_v) winj_v = 1'b0;
            else begin
              wp = wp + 1;
              if (wp > wcnt && !cf_wrap) w_gap = 0;
              else begin
                nent = wr_mem[(wp > wcnt) ? 1 : wp];
                w_gap = cf_gap_en ? nent[63:48] : 0;
              end
            end
            w_src = nsrc;
            w_k = 0;
            if (need_sw) begin
              a_wr_sel <= nsrc[1:0];
              w_sel_intent = nsrc[1:0];
              w_gl_pend = 1'b0;
            end
            if (need_sw && w_rs[47:44] % 3 != 0) begin
              a_wq_valid[w_src] <= 1'b0;
              w_ph = 3;
              w_sd = 1 + w_rs[49:48] % 2;
            end else begin
              w_present_beat;
              w_ph = 1;
            end
          end else begin
            if (w_gap == 0) w_gap = 0;
          end
        end
      end
      // decoys: sources that are not (and were not recently) selected toggle with random payload; the source of the request in
      // flight, the next source and every source selected by wr_sel within the last cycles stay quiet (the DUT may still use the
      // registered selection)
      for (w = 0; w < 4; w = w + 1) begin
        if (w == a_wr_sel || w == w_sel_intent) dcy_cool[w] = 5;
        else if (dcy_cool[w] > 0) dcy_cool[w] = dcy_cool[w] - 1;
        early = (w == w_src && w_ph != 0);
        if (!early) begin
          if (w == w_next_src && (cf_wen || winj_v)) begin
            a_wq_valid[w] <= 1'b0;
            dcy_cool[w] = 5;
          end else if (dcy_cool[w] > 0 || w == w_src) begin
            a_wq_valid[w] <= 1'b0;
          end else if (cf_decoy_p > 0 && w_rs[7:0] < cf_decoy_p) begin
            a_wq_valid[w] <= w_rs[50];
            a_wq_addr[32*w +: 32] <= w_rs[63:32] ^ (w_rs[31:0] << 3);
            a_wq_data[256*w +: 256] <= {w_rs, ~w_rs, w_rs ^ 64'hDEADBEEFCAFEF00D, ~w_rs ^ 64'h0123456789ABCDEF};
            a_wq_mask[32*w +: 32] <= w_rs[55:24];
            a_wq_last[w] <= w_rs[52];
            cov_decoy = cov_decoy + 1;
          end else if (cf_decoy_p == 0) begin
            a_wq_valid[w] <= 1'b0;
          end
        end
      end
    end
  end

`include "p10_dm_tb_mon.vh"
`include "p10_dm_tb_phases.vh"
`include "p10_dm_tb_phases2.vh"
`include "p10_dm_tb_main.vh"

endmodule
