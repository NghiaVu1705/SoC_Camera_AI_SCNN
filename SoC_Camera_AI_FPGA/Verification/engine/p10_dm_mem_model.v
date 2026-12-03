// p10_dm_mem_model - engine-master DDR model of the independent testbench of eits_p10_ddr_mux (block DM, contract S7.1 (1)).
//
// Sits on the master read/write ports of the DUT (S2.1).  Written from the contract only:
//   READ   mem_rd_req_valid/ready/addr/beats: request-ready is random (cfg_req_p/256 per cycle); accepted requests are queued
//          and answered IN ORDER (S2.1: reads return in request order) with a random latency after the accept (cfg_lat_min ..
//          cfg_lat_max cycles, pipelined: back-to-back requests stream without bubbles when the latency is constant), beats
//          at consecutive 32 B addresses, last on the final beat, optional random bubbles (cfg_gap_p/256), the valid/payload
//          of a beat is held until mem_rd_data_ready.  The content of a beat is a pure function of its line address
//          (f_rd_word, equal to p10_dm_ref.py), so every expected value is known without storing a memory.  Failing requests
//          (cfg_rd_thr, function of the start line) carry mem_rd_data_error on all / the first / the last / a random subset of
//          their beats (p10_dm_ref.py rd_err_beat).  cfg_rd_hold stops the return stream (cap tests).  A stray beat (no
//          request outstanding) can be injected to exercise the DUT fault path.
//   WRITE  mem_wr_valid/ready/addr/data/mask/last: ready is random (cfg_wr_p/256), beats are applied to a 1 MiB window array
//          with the byte enable mask (1 = byte written, the arbiter wmask convention of S2.1), initial content f_wi_word; one
//          mem_wr_rsp_done pulse per request (after its last beat, random delay cfg_done_min..cfg_done_max, in order, one
//          per cycle), mem_wr_rsp_error with the pulse of a failing request (cfg_wr_thr, function of the first line) or one
//          cycle before it (mode 1).  Writes outside the window are counted (st_oob) when cfg_win_strict is set.
//          A stray completion pulse can be injected.
// The model never looks at the DUT, only at the master ports.
`timescale 1ns/1ps
module p10_dm_mem_model #(
    parameter integer QD        = 512,
    parameter integer WIN_LINES = 32768,
    parameter [31:0]  WIN_BASE  = 32'h1030_0000
) (
    input  wire         clk,
    input  wire         rst_n,
    // read master
    input  wire         mem_rd_req_valid,
    output reg          mem_rd_req_ready,
    input  wire [31:0]  mem_rd_req_addr,
    input  wire [15:0]  mem_rd_req_beats,
    input  wire         mem_rd_data_ready,
    output reg          mem_rd_data_valid,
    output reg  [255:0] mem_rd_data,
    output reg          mem_rd_data_last,
    output reg          mem_rd_data_error,
    // write master
    input  wire         mem_wr_valid,
    output reg          mem_wr_ready,
    input  wire [31:0]  mem_wr_addr,
    input  wire [255:0] mem_wr_data,
    input  wire [31:0]  mem_wr_mask,
    input  wire         mem_wr_last,
    output reg          mem_wr_rsp_done,
    output reg          mem_wr_rsp_error,
    // configuration (set by the testbench at the falling clock edge)
    input  wire [8:0]   cfg_req_p,
    input  wire [7:0]   cfg_lat_min,
    input  wire [7:0]   cfg_lat_max,
    input  wire [8:0]   cfg_gap_p,
    input  wire         cfg_rd_hold,
    input  wire [8:0]   cfg_wr_p,
    input  wire [7:0]   cfg_done_min,
    input  wire [7:0]   cfg_done_max,
    input  wire         cfg_wr_hold,
    input  wire [15:0]  cfg_rd_thr,
    input  wire [15:0]  cfg_wr_thr,
    input  wire         cfg_win_strict,
    input  wire         cfg_store_en,
    input  wire [63:0]  cfg_seed,
    input  wire         inj_rd_beat,
    input  wire         inj_rd_last,
    input  wire         inj_wr_done,
    input  wire         inj_wr_err,
    input  wire         cfg_badlast,
    input  wire         img_init,
    input  wire         img_calc,
    // status
    output reg  [63:0]  img_sum,
    output reg  [63:0]  img_xor,
    output reg  [31:0]  st_rd_req,
    output reg  [31:0]  st_rd_beat,
    output reg  [31:0]  st_wr_beat,
    output reg  [31:0]  st_wr_req,
    output reg  [31:0]  st_oob,
    output reg  [31:0]  st_stray,
    output wire [15:0]  st_rdq_cnt,
    output wire [15:0]  st_wrq_cnt
);
`include "p10_dm_funcs.vh"

  function automatic [63:0] xs(input [63:0] s);
    reg [63:0] t;
    begin
      t = s ^ (s << 13);
      t = t ^ (t >> 7);
      t = t ^ (t << 17);
      xs = t;
    end
  endfunction

  // ---------------------------------------------------------------- state
  reg [31:0]  q_addr [0:QD-1];
  reg [15:0]  q_beats [0:QD-1];
  integer     q_rdy [0:QD-1];
  integer     qw, qr, qcnt;
  reg         cur_act;
  reg [31:0]  cur_line;
  integer     cur_n, cur_k;
  reg         stray_pend, stray_last_c;
  reg         inj_rd_q, inj_wr_q;
  reg         wdone_pend, wdone_err_c;
  reg         bl_armed, bl_q, cur_bad;

  reg [31:0]  cq_line [0:QD-1];
  integer     cq_rdy [0:QD-1];
  integer     cqw, cqr, cqcnt;
  reg         wr_first;
  reg [26:0]  wr_first_line;
  reg         err_sent;

  reg [255:0] wmem [0:WIN_LINES-1];
  reg [63:0]  rs;
  integer     now;
  integer     i, b;
  reg [63:0]  r1, r2, r3;
  reg [255:0] tw;
  reg [31:0]  off;
  reg [1:0]   we;
  reg         gap_ok;
  reg [26:0]  lnum;

  assign st_rdq_cnt = qcnt[15:0];
  assign st_wrq_cnt = cqcnt[15:0];

  initial begin
    for (i = 0; i < WIN_LINES; i = i + 1) wmem[i] = f_wi_word(WIN_BASE[31:5] + i);
    now = 0;
    img_sum = 64'd0;
    img_xor = 64'd0;
  end

  always @(posedge clk) begin
    if (img_init) begin
      for (i = 0; i < WIN_LINES; i = i + 1) wmem[i] = f_wi_word(WIN_BASE[31:5] + i);
    end
    if (img_calc) begin
      img_sum = 64'd0;
      img_xor = 64'd0;
      for (i = 0; i < WIN_LINES; i = i + 1) begin
        r1 = f_fold_data(wmem[i]);
        img_sum = img_sum + (r1 * (i + 1));
        img_xor = img_xor ^ r1;
      end
    end
    if (!rst_n) begin
      mem_rd_req_ready <= 1'b0;
      mem_rd_data_valid <= 1'b0;
      mem_wr_ready <= 1'b0;
      mem_wr_rsp_done <= 1'b0;
      mem_wr_rsp_error <= 1'b0;
      qw = 0; qr = 0; qcnt = 0; cqw = 0; cqr = 0; cqcnt = 0;
      cur_act = 1'b0; cur_k = 0; cur_n = 0; cur_line = 0;
      stray_pend = 1'b0; wdone_pend = 1'b0; inj_rd_q = 1'b0; inj_wr_q = 1'b0; bl_armed = 1'b0; bl_q = 1'b0; cur_bad = 1'b0;
      wr_first = 1'b1; err_sent = 1'b0; wr_first_line = 0;
      rs = cfg_seed ^ 64'h0123456789ABCDEF;
      if (rs == 64'd0) rs = 64'h1;
      st_rd_req = 0; st_rd_beat = 0; st_wr_beat = 0; st_wr_req = 0; st_oob = 0; st_stray = 0;
    end else begin
      now = now + 1;
      // ------------------------------------------------ read request channel
      if (mem_rd_req_valid && mem_rd_req_ready) begin
        rs = xs(rs);
        q_addr[qw] = {mem_rd_req_addr[31:5], 5'd0};
        q_beats[qw] = mem_rd_req_beats;
        if (cfg_lat_max > cfg_lat_min)
          q_rdy[qw] = now + cfg_lat_min + ((rs >> 20) % (cfg_lat_max - cfg_lat_min + 1));
        else
          q_rdy[qw] = now + cfg_lat_min;
        qw = (qw + 1) % QD;
        qcnt = qcnt + 1;
        st_rd_req = st_rd_req + 1;
      end
      rs = xs(rs);
      if (cfg_req_p >= 9'd256) mem_rd_req_ready <= (qcnt < QD - 8);
      else mem_rd_req_ready <= ((rs[15:8] < cfg_req_p[7:0]) && (qcnt < QD - 8));

      // ------------------------------------------------ read return channel
      if (cfg_badlast && !bl_q) bl_armed = 1'b1;
      bl_q = cfg_badlast;
      if (inj_rd_beat && !inj_rd_q) begin stray_pend = 1'b1; stray_last_c = inj_rd_last; end
      inj_rd_q = inj_rd_beat;
      if (mem_rd_data_valid && mem_rd_data_ready) begin
        st_rd_beat = st_rd_beat + 1;
        if (cur_act) begin
          if (cur_k + 1 >= cur_n) cur_act = 1'b0;
          else cur_k = cur_k + 1;
        end
      end
      if (!(mem_rd_data_valid && !mem_rd_data_ready)) begin
        mem_rd_data_valid <= 1'b0;
        rs = xs(rs);
        gap_ok = (cfg_gap_p == 9'd0) || ({1'b0, rs[7:0]} >= cfg_gap_p);
        if (!cur_act && qcnt > 0 && !cfg_rd_hold && (now >= q_rdy[qr])) begin
          cur_line = q_addr[qr][31:5];
          cur_n = q_beats[qr];
          cur_k = 0;
          cur_act = 1'b1;
          cur_bad = 1'b0;
          if (bl_armed && cur_n >= 2) begin cur_bad = 1'b1; bl_armed = 1'b0; end
          qr = (qr + 1) % QD;
          qcnt = qcnt - 1;
        end
        if (cur_act && !cfg_rd_hold && gap_ok) begin
          lnum = cur_line + cur_k;
          mem_rd_data_valid <= 1'b1;
          mem_rd_data <= f_rd_word(lnum);
          mem_rd_data_last <= cur_bad ? (cur_k == cur_n - 2) : (cur_k == cur_n - 1);
          mem_rd_data_error <= f_rd_err_beat(cur_line, cur_k, cur_n, cfg_rd_thr);
        end else if (!cur_act && qcnt == 0 && stray_pend && !cfg_rd_hold) begin
          stray_pend = 1'b0;
          mem_rd_data_valid <= 1'b1;
          mem_rd_data <= f_rd_word(27'h5A5A5A5 ^ now[26:0]);
          mem_rd_data_last <= stray_last_c;
          mem_rd_data_error <= 1'b0;
          st_stray = st_stray + 1;
        end
      end

      // ------------------------------------------------ write channel
      rs = xs(rs);
      if (cfg_wr_p >= 9'd256) mem_wr_ready <= 1'b1;
      else mem_wr_ready <= (rs[23:16] < cfg_wr_p[7:0]);
      if (mem_wr_valid && mem_wr_ready) begin
        st_wr_beat = st_wr_beat + 1;
        off = mem_wr_addr - WIN_BASE;
        if (off < WIN_LINES * 32) begin
          if (cfg_store_en) begin
            tw = wmem[off[19:5]];
            for (b = 0; b < 32; b = b + 1) if (mem_wr_mask[b]) tw[8*b +: 8] = mem_wr_data[8*b +: 8];
            wmem[off[19:5]] = tw;
          end
        end else begin
          if (cfg_win_strict && cfg_store_en) st_oob = st_oob + 1;
        end
        if (wr_first) begin
          wr_first_line = mem_wr_addr[31:5];
          wr_first = 1'b0;
        end
        if (mem_wr_last) begin
          rs = xs(rs);
          cq_line[cqw] = {5'd0, wr_first_line};
          if (cfg_done_max > cfg_done_min)
            cq_rdy[cqw] = now + cfg_done_min + ((rs >> 24) % (cfg_done_max - cfg_done_min + 1));
          else
            cq_rdy[cqw] = now + cfg_done_min;
          cqw = (cqw + 1) % QD;
          cqcnt = cqcnt + 1;
          wr_first = 1'b1;
          st_wr_req = st_wr_req + 1;
        end
      end
      if (inj_wr_done && !inj_wr_q) begin wdone_pend = 1'b1; wdone_err_c = inj_wr_err; end
      inj_wr_q = inj_wr_done;
      mem_wr_rsp_done <= 1'b0;
      mem_wr_rsp_error <= 1'b0;
      if (cqcnt > 0 && now >= cq_rdy[cqr] && !cfg_wr_hold) begin
        we = f_wr_err_req(cq_line[cqr][26:0], cfg_wr_thr);
        if (we[1] && we[0] && !err_sent) begin
          mem_wr_rsp_error <= 1'b1;          // mode 1: error alone, one cycle before the done pulse
          err_sent = 1'b1;
        end else begin
          mem_wr_rsp_done <= 1'b1;
          mem_wr_rsp_error <= we[1] && !we[0];
          err_sent = 1'b0;
          cqr = (cqr + 1) % QD;
          cqcnt = cqcnt - 1;
        end
      end else if (wdone_pend && !cfg_wr_hold) begin
        mem_wr_rsp_done <= 1'b1;
        mem_wr_rsp_error <= wdone_err_c;
        wdone_pend = 1'b0;
        st_stray = st_stray + 1;
      end
    end
  end
endmodule
