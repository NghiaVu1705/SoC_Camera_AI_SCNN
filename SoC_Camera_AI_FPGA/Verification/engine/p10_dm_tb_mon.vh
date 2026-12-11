// p10_dm_tb_mon.vh - scoreboard and protocol monitors of tb_p10_ddr_mux (included inside the module body).
//
// Everything here is derived from the interface handshakes (requester / source side) and from the master port, i.e. from the
// contract and not from the DUT: per-requester order and data, global request order at the master, in-order return,
// per-requester and total outstanding caps, rd_outstanding / wr_outstanding, head-of-line rule, valid/payload hold rules,
// write atomicity / done routing / mask pass-through, abort semantics (S1.3), fault and progress outputs.
// All checks sample at posedge clk (values of the cycle that just ended).  A check on a state output compares the DUT value of
// cycle t with the model state of the events up to cycle t-1.

  // ------------------------------------------------------------------------------------------------ bookkeeping
  integer cyc = 0;
  integer n_chk = 0, n_err = 0, max_err = 12, cur_phase = 0, verbose = 0;
  reg     mon_on = 1'b0, rst_prev = 1'b0;
  reg     mon_strict = 1'b0, mon_lenient = 1'b0, wd_en = 1'b1;
  integer stray_ok = 0;
  reg     viol_expected = 1'b0;
  reg     auth_off = 1'b0;                         // 1: author-declared (non-contract) timing/atomicity checks off

  function [8*44-1:0] ename(input integer c);
    begin
      case (c)
        1:  ename = "X on a control output";
        2:  ename = "two request handshakes in one cycle";
        3:  ename = "grant or write beat during abort";
        4:  ename = "per-requester outstanding cap exceeded";
        5:  ename = "total outstanding above TAG_DEPTH";
        6:  ename = "unexpected master read request";
        7:  ename = "master read address mismatch";
        8:  ename = "master read beats mismatch";
        9:  ename = "master read request latency";
        10: ename = "master read request not held";
        11: ename = "TB model self-check (read data)";
        12: ename = "unexpected stray beat at the master";
        13: ename = "return stall without a blocked slice";
        14: ename = "beat delivered but none expected";
        15: ename = "delivered data mismatch";
        16: ename = "delivered last mismatch";
        17: ename = "delivered error mismatch";
        18: ename = "return latency";
        19: ename = "return valid/payload not held";
        20: ename = "two return valids on the shared bus";
        21: ename = "rd_outstanding mismatch";
        22: ename = "wr_outstanding mismatch";
        23: ename = "idle high while busy";
        24: ename = "idle low when quiet";
        25: ename = "r0_idle high while busy";
        26: ename = "r0_idle low when quiet";
        27: ename = "fault without cause";
        28: ename = "fault_code is not 0x0B";
        29: ename = "fault dropped without abort";
        30: ename = "fault not cleared after abort";
        31: ename = "progress pulse missing";
        32: ename = "progress pulse without event";
        33: ename = "two write source handshakes";
        34: ename = "beat from a source that is not selected";
        35: ename = "write request interleaved";
        36: ename = "WR_CAP exceeded";
        37: ename = "write beat accepted during abort";
        38: ename = "unexpected master write beat";
        39: ename = "master write beat mismatch";
        40: ename = "write path latency";
        41: ename = "master write payload not held";
        42: ename = "termination beat wrong";
        43: ename = "master write framing left open";
        44: ename = "wr_done without completion";
        45: ename = "wr_done missing";
        46: ename = "wr_done to the wrong source";
        47: ename = "two wr_done in one cycle";
        48: ename = "wr_err wrong";
        49: ename = "wr_done late";
        50: ename = "end-of-phase chain mismatch";
        51: ename = "end-of-phase count mismatch";
        52: ename = "write image mismatch";
        53: ename = "write outside the window";
        54: ename = "known-answer mismatch (TB vs Python)";
        55: ename = "vector file problem";
        56: ename = "timeout / deadlock";
        57: ename = "abort sequence does not end";
        58: ename = "R0 granted before previous consumed";
        59: ename = "combinational dependency";
        60: ename = "coverage goal not reached";
        61: ename = "expected fault did not rise";
        62: ename = "outstanding cap not reached";
        63: ename = "throughput below bound";
        64: ename = "R0 consumer delayed other requesters";
        65: ename = "illegal request forwarded";
        66: ename = "stray delivered";
        67: ename = "reset state wrong";
        68: ename = "idle/state after abort wrong";
        69: ename = "requester starved";
        70: ename = "dp_rst is not ~dp_rst_n";
        71: ename = "dp_rst_n high while it must be low";
        72: ename = "dp_rst_n low while it must be high";
        73: ename = "dp_rst_n differs from the exact timing";
        74: ename = "dp_rst_busy wrong";
        75: ename = "dp_rst_n low run shorter than STRETCH";
        76: ename = "X on dp_reset output";
        77: ename = "write ready for non-selected / early";
        78: ename = "unexpected fault after the sequence";
        default: ename = "check";
      endcase
    end
  endfunction

  task err;
    input integer code;
    input [63:0] a;
    input [63:0] b;
    begin
      n_err = n_err + 1;
      if (n_err <= max_err) begin
        $display("TB_P10_DDR_MUX ERROR #%0d cyc=%0d phase=%0d code=%0d (%0s) a=%h b=%h", n_err, cyc, cur_phase, code, ename(code), a, b);
        if (n_err == 1) trace_dump;
      end
      if (n_err == max_err) begin
        $display("TB_P10_DDR_MUX: FAIL checks=%0d errors=%0d (stopped after %0d errors)", n_chk, n_err, max_err);
        $fatal(1, "TB_P10_DDR_MUX stopped");
      end
    end
  endtask

  task chk;
    input cond;
    input integer code;
    input [63:0] a;
    input [63:0] b;
    begin
      n_chk = n_chk + 1;
      if (cond !== 1'b1) err(code, a, b);
    end
  endtask

  // ------------------------------------------------------------------------------------------------ trace ring
  reg [255:0] trc [0:63];
  integer     trc_wp = 0;
  task trace_dump;
    integer i;
    begin
      $display("  last cycles (cyc | rq_v rq_r | rd_v rd_rdy | mrq v r | mrd v r l e | wq_v wq_r | mw v r l | rsp d e | wdone | abort | rdout wrout idle fault):");
      for (i = 0; i < 64; i = i + 1)
        $display("  %0d: %h", (trc_wp + i) % 64, trc[(trc_wp + i) % 64]);
    end
  endtask

  // ------------------------------------------------------------------------------------------------ read side state
  localparam integer RQN = 256;
  reg [2:0]   rec_r     [0:RQN-1];
  reg [31:0]  rec_addr  [0:RQN-1];
  integer     rec_beats [0:RQN-1];
  integer     rec_gcyc  [0:RQN-1];
  reg         rec_orph  [0:RQN-1];
  integer     rec_got   [0:RQN-1];
  integer     p_grant = 0, p_fwd = 0, p_ret = 0;
  integer     out_r [0:4];
  integer     out_tot = 0;
  localparam integer DQN = 64;
  reg [255:0] dq_data [0:5*DQN-1];
  reg         dq_last [0:5*DQN-1];
  reg         dq_err  [0:5*DQN-1];
  integer     dq_cyc  [0:5*DQN-1];
  integer     dq_wp [0:4];
  integer     dq_rp [0:4];
  localparam integer CAPV0 = CAP0, CAPV1 = CAP1, CAPV2 = CAP2, CAPV3 = CAP3, CAPV4 = CAP4;

  // ------------------------------------------------------------------------------------------------ write side state
  localparam integer WQN = 256;
  reg [31:0]  wqb_addr [0:WQN-1];
  reg [255:0] wqb_data [0:WQN-1];
  reg [31:0]  wqb_mask [0:WQN-1];
  reg         wqb_last [0:WQN-1];
  reg [1:0]   wqb_src  [0:WQN-1];
  integer     wqb_cyc  [0:WQN-1];
  integer     wqb_wp = 0, wqb_rp = 0;
  localparam integer OQN = 256;
  reg [1:0]   oq_src  [0:OQN-1];
  reg         oq_orph [0:OQN-1];
  integer     oq_wp = 0, oq_rp = 0;
  integer     wr_out = 0;
  reg         w_open = 1'b0;
  integer     w_open_src = 0, w_open_cnt = 0;
  reg [31:0]  w_last_addr = 32'd0, term_addr = 32'd0;
  reg         term_pend = 1'b0, mw_open = 1'b0;
  integer     pd_src [0:63], pd_cyc [0:63], pd_wp = 0, pd_rp = 0;
  integer     pe_src [0:63], pe_cyc [0:63], pe_wp = 0, pe_rp = 0;

  // ------------------------------------------------------------------------------------------------ status / abort model
  reg         abort_prev = 1'b0, abort_win = 1'b0, fault_prev = 1'b0, fault_seen = 1'b0, abort_after_fault = 1'b0;
  integer     abort_age = 0, abort_clr_age = 100, quiet_cnt = 0, r0q_cnt = 0, wd_cnt = 0, fault_age = 0;
  integer     abort_len = 0;
  integer     wait_g [0:4];
  reg [4:0]   elig_v;
  integer     cov_fair_max = 0;
  reg [1:0]   prev_wr_sel = 2'd0;
  integer     prog_due = 0;
  reg [2:0]   ev_hist = 3'd0;
  // previous-cycle snapshots (hold checks)
  reg         p_mrq_valid = 1'b0, p_mrq_ready = 1'b0, p_mw_valid = 1'b0, p_mw_ready = 1'b0, p_fault = 1'b0;
  reg [31:0]  p_mrq_addr = 32'd0, p_mw_addr = 32'd0, p_mw_mask = 32'd0;
  reg [15:0]  p_mrq_beats = 16'd0;
  reg [255:0] p_mw_data = 256'd0;
  reg         p_mw_last = 1'b0;
  reg [4:0]   p_rv = 5'd0, p_rrdy = 5'd0;
  reg [255:0] p_rdata [0:4];
  reg         p_rlast [0:4];
  reg         p_rerr  [0:4];

  // ------------------------------------------------------------------------------------------------ accumulators (per phase)
  reg [63:0]  acc_rd_chain [0:4];
  integer     acc_rd_beats [0:4], acc_rd_errb [0:4], acc_rd_reqs [0:4];
  reg [63:0]  acc_wr_chain [0:3];
  integer     acc_wr_beats [0:3], acc_wr_reqs [0:3], acc_wr_errq [0:3];
  integer     lat_rd [0:63];                       // [r*8 + min(lat,7)]
  integer     lat_wr [0:7];
  integer     lat_done [0:7];
  integer     lat_mrq [0:7];
  integer     st_stall = 0, st_stall_bad = 0;
  integer     n_grants = 0, n_deliv = 0, n_mw = 0, n_done = 0;
  // coverage
  integer     cov_cap_hit [0:4];
  integer     cov_tag_full = 0, cov_wcap_full = 0, cov_abort = 0, cov_abort_rd = 0, cov_abort_r0 = 0, cov_abort_cut = 0;
  integer     cov_abort_wout = 0, cov_abort_idle = 0, cov_abort_level = 0, cov_abort_retrig = 0, cov_term = 0;
  integer     cov_err_beats = 0, cov_werr = 0, cov_r0max = 0, cov_illegal = 0, cov_stray = 0, cov_sel_change = 0;
  integer     cov_fault_rise = 0, cov_abort_drop = 0, cov_reset_mid = 0, cov_grant_wait = 0, cov_probe = 0;
  integer     cov_hol_r0 = 0, cov_wsel_midreq = 0;

  function integer dq_cnt(input integer r);
    begin
      dq_cnt = dq_wp[r] - dq_rp[r];
    end
  endfunction

  task mon_reset_state;
    integer r;
    begin
      p_grant = 0; p_fwd = 0; p_ret = 0; out_tot = 0;
      for (r = 0; r < 5; r = r + 1) wait_g[r] = 0;
      for (r = 0; r < 5; r = r + 1) begin out_r[r] = 0; dq_wp[r] = 0; dq_rp[r] = 0; end
      wqb_wp = 0; wqb_rp = 0; oq_wp = 0; oq_rp = 0; wr_out = 0; w_open = 1'b0; term_pend = 1'b0; mw_open = 1'b0;
      pd_wp = 0; pd_rp = 0; pe_wp = 0; pe_rp = 0;
      abort_prev = 1'b0; abort_win = 1'b0; fault_prev = 1'b0; fault_seen = 1'b0; abort_after_fault = 1'b0;
      abort_clr_age = 100; quiet_cnt = 0; r0q_cnt = 0; wd_cnt = 0; prog_due = 0; ev_hist = 3'd0; abort_len = 0;
      stray_ok = 0;
      p_mrq_valid = 1'b0; p_mw_valid = 1'b0; p_rv = 5'd0; p_rrdy = 5'd0; p_mrq_ready = 1'b0; p_mw_ready = 1'b0;
      pub_wr_quiet <= 1'b1;
    end
  endtask

  task acc_clear;
    integer r;
    begin
      for (r = 0; r < 5; r = r + 1) begin
        acc_rd_chain[r] = 64'h1111111111111111 * (r + 1);
        acc_rd_beats[r] = 0; acc_rd_errb[r] = 0; acc_rd_reqs[r] = 0;
      end
      for (r = 0; r < 4; r = r + 1) begin
        acc_wr_chain[r] = 64'h2222222222222222 * (r + 1);
        acc_wr_beats[r] = 0; acc_wr_reqs[r] = 0; acc_wr_errq[r] = 0;
      end
    end
  endtask

  initial begin : init_arrays
    integer r;
    for (r = 0; r < 5; r = r + 1) begin out_r[r] = 0; dq_wp[r] = 0; dq_rp[r] = 0; cov_cap_hit[r] = 0; wait_g[r] = 0; end
    for (r = 0; r < 64; r = r + 1) lat_rd[r] = 0;
    for (r = 0; r < 8; r = r + 1) begin lat_wr[r] = 0; lat_done[r] = 0; lat_mrq[r] = 0; end
    for (r = 0; r < 5; r = r + 1) begin p_rdata[r] = 256'd0; p_rlast[r] = 1'b0; p_rerr[r] = 1'b0; end
    acc_clear;
  end

  function integer capof(input integer r);
    begin
      case (r)
        0: capof = CAPV0;
        1: capof = CAPV1;
        2: capof = CAPV2;
        3: capof = CAPV3;
        default: capof = CAPV4;
      endcase
    end
  endfunction

  task mon_snap;
    integer r;
    begin
      p_mrq_valid = (o_mem_rd_req_valid === 1'b1); p_mrq_ready = m_rd_req_ready; p_mrq_addr = o_mem_rd_req_addr; p_mrq_beats = o_mem_rd_req_beats;
      p_mw_valid = (o_mem_wr_valid === 1'b1); p_mw_ready = m_wr_ready; p_mw_addr = o_mem_wr_addr; p_mw_data = o_mem_wr_data;
      p_mw_mask = o_mem_wr_mask; p_mw_last = o_mem_wr_last;
      for (r = 0; r < 5; r = r + 1) begin
        p_rv[r] = (o_rd_valid[r] === 1'b1); p_rrdy[r] = a_rd_ready[r];
        if (r == 0) begin p_rdata[r] = o_rd0_data; p_rlast[r] = o_rd0_last; p_rerr[r] = o_rd0_error; end
        else begin p_rdata[r] = o_rd_data; p_rlast[r] = o_rd_last; p_rerr[r] = o_rd_error; end
      end
    end
  endtask

  // ------------------------------------------------------------------------------------------------ the per-cycle monitor
  task mon_cycle;
    integer r, w, i, idx, nv, src, lat, sn, gr, k;
    reg [255:0] dd;
    reg ll, ee, vld, rdy, gf, ok, legal, ev_any, ev_mb, busy_rd, busy_wr, busy_ab, must_busy, busy_r0, hsd;
    reg [31:0] aa;
    reg [26:0] ln;
    begin
      ev_any = 1'b0;
      ev_mb = 1'b0;
      gf = abort_prev || (abort_win && (out_tot > 0 || wr_out > 0));
      // ---------------------------------------------------------------- X check (control outputs)
      chk(((^{u_rq_ready, u_rd_valid, u_wq_ready, u_wr_done, u_wr_err, u_mem_rd_req_valid, u_mem_rd_data_ready,
              u_mem_wr_valid, u_rd_outstanding, u_wr_outstanding, u_idle, u_r0_idle, u_fault, u_progress}) !== 1'bx), 1, 0, 0);
      // ---------------------------------------------------------------- state outputs vs the model (through the previous cycle)
      chk(o_rd_outstanding == out_tot, 21, o_rd_outstanding, out_tot);
      chk(o_wr_outstanding == wr_out, 22, o_wr_outstanding, wr_out);
      busy_rd = (out_r[1] + out_r[2] + out_r[3] + out_r[4] > 0) || (dq_cnt(1) + dq_cnt(2) + dq_cnt(3) + dq_cnt(4) > 0);
      busy_wr = (wr_out > 0) || (wqb_wp != wqb_rp);
      busy_ab = abort_prev || (abort_win && (out_tot > 0 || wr_out > 0));
      must_busy = busy_rd || busy_wr || busy_ab;
      if (must_busy) quiet_cnt = 0; else quiet_cnt = quiet_cnt + 1;
      if (o_idle === 1'b1) chk(!must_busy, 23, busy_rd, busy_wr);
      if (quiet_cnt > 4) chk(o_idle === 1'b1, 24, quiet_cnt, 0);
      busy_r0 = (out_r[0] > 0) || (dq_cnt(0) > 0);
      if (busy_r0) r0q_cnt = 0; else r0q_cnt = r0q_cnt + 1;
      if (o_r0_idle === 1'b1) chk(!busy_r0, 25, out_r[0], dq_cnt(0));
      if (r0q_cnt > 4 && !abort_win && !abort_prev) chk(o_r0_idle === 1'b1, 26, r0q_cnt, 0);
      // fault
      if (o_fault === 1'b1) begin
        chk(o_fault_code == 8'h0B, 28, o_fault_code, 0);
        if (!viol_expected && !fault_seen) err(27, 0, 0);
        if (!fault_prev) cov_fault_rise = cov_fault_rise + 1;
        fault_seen = 1'b1;
        fault_age = fault_age + 1;
      end else begin
        if (fault_prev && !abort_win && !abort_prev && abort_clr_age > 2) err(29, 0, 0);
        fault_age = 0;
      end
      fault_prev = (o_fault === 1'b1);
      if (abort_clr_age < 100) abort_clr_age = abort_clr_age + 1;
      if (abort_after_fault && abort_clr_age == 6) begin
        chk(o_fault !== 1'b1, 30, 0, 0);
        fault_seen = 1'b0;
        abort_after_fault = 1'b0;
      end
      // ---------------------------------------------------------------- 1. master write beat (before the new source beats)
      if (o_mem_wr_valid === 1'b1 && m_wr_ready) begin
        ev_any = 1'b1; ev_mb = 1'b1; n_mw = n_mw + 1;
        if (wqb_rp != wqb_wp) begin
          idx = wqb_rp % WQN;
          chk(o_mem_wr_addr == wqb_addr[idx], 39, o_mem_wr_addr, wqb_addr[idx]);
          chk(o_mem_wr_data == wqb_data[idx], 39, o_mem_wr_data[63:0], wqb_data[idx][63:0]);
          chk(o_mem_wr_mask == wqb_mask[idx], 39, o_mem_wr_mask, wqb_mask[idx]);
          chk(o_mem_wr_last == wqb_last[idx], 39, o_mem_wr_last, wqb_last[idx]);
          lat = cyc - wqb_cyc[idx];
          chk(lat >= 1, 40, lat, 0);
          if (mon_strict) chk(lat == 1, 40, lat, 1);
          lat_wr[(lat > 7) ? 7 : lat] = lat_wr[(lat > 7) ? 7 : lat] + 1;
          src = wqb_src[idx];
          acc_wr_chain[src] = f_chain(acc_wr_chain[src], f_fold_wr(o_mem_wr_addr, o_mem_wr_data, o_mem_wr_mask, o_mem_wr_last));
          acc_wr_beats[src] = acc_wr_beats[src] + 1;
          mw_open = !o_mem_wr_last;
          wqb_rp = wqb_rp + 1;
        end else if (term_pend) begin
          chk(o_mem_wr_mask == 32'd0, 42, o_mem_wr_mask, 0);
          chk(o_mem_wr_last === 1'b1, 42, o_mem_wr_last, 1);
          if (!auth_off) chk(o_mem_wr_addr == term_addr, 42, o_mem_wr_addr, term_addr);
          term_pend = 1'b0;
          mw_open = 1'b0;
          cov_term = cov_term + 1;
        end else err(38, o_mem_wr_addr, o_mem_wr_mask);
      end
      if (p_mw_valid && !p_mw_ready)
        chk(o_mem_wr_valid === 1'b1 && o_mem_wr_addr == p_mw_addr && o_mem_wr_data == p_mw_data && o_mem_wr_mask == p_mw_mask &&
            o_mem_wr_last == p_mw_last, 41, o_mem_wr_addr, p_mw_addr);
      // ---------------------------------------------------------------- 2. master write completions (done / error at the master)
      if (m_wr_rsp_error === 1'b1) begin
        ev_any = 1'b1;
        if (oq_rp != oq_wp) begin
          idx = oq_rp % OQN;
          if (!oq_orph[idx]) begin
            pe_src[pe_wp % 64] = oq_src[idx]; pe_cyc[pe_wp % 64] = cyc; pe_wp = pe_wp + 1;
            cov_werr = cov_werr + 1;
          end
        end
      end
      if (m_wr_rsp_done === 1'b1) begin
        ev_any = 1'b1;
        if (oq_rp != oq_wp) begin
          idx = oq_rp % OQN;
          if (!oq_orph[idx]) begin
            pd_src[pd_wp % 64] = oq_src[idx]; pd_cyc[pd_wp % 64] = cyc; pd_wp = pd_wp + 1;
          end
          oq_rp = oq_rp + 1;
          wr_out = wr_out - 1;
        end
      end
      // delivered completions
      nv = o_wr_done[0] + o_wr_done[1] + o_wr_done[2] + o_wr_done[3];
      chk(nv <= 1, 47, o_wr_done, 0);
      for (w = 0; w < 4; w = w + 1) begin
        if (o_wr_done[w] === 1'b1) begin
          ev_any = 1'b1; n_done = n_done + 1;
          if (pd_rp != pd_wp) begin
            idx = pd_rp % 64;
            chk(pd_src[idx] == w, 46, w, pd_src[idx]);
            lat = cyc - pd_cyc[idx];
            chk(lat <= 2, 49, lat, 0);
            lat_done[(lat > 7) ? 7 : lat] = lat_done[(lat > 7) ? 7 : lat] + 1;
            if (mon_strict && !auth_off) chk(lat == 0, 49, lat, 0);
            pd_rp = pd_rp + 1;
          end else err(44, w, 0);
        end
        if (o_wr_err[w] === 1'b1) begin
          ev_any = 1'b1;
          if (pe_rp != pe_wp) begin
            idx = pe_rp % 64;
            chk(pe_src[idx] == w, 48, w, pe_src[idx]);
            lat = cyc - pe_cyc[idx];
            chk(lat <= 2, 49, lat, 1);
            acc_wr_errq[w] = acc_wr_errq[w] + 1;
            pe_rp = pe_rp + 1;
          end else err(48, w, 99);
        end
      end
      if (pd_rp != pd_wp) begin
        idx = pd_rp % 64;
        if (cyc - pd_cyc[idx] > 2) begin err(45, pd_src[idx], cyc - pd_cyc[idx]); pd_rp = pd_rp + 1; end
      end
      if (pe_rp != pe_wp) begin
        idx = pe_rp % 64;
        if (cyc - pe_cyc[idx] > 2) begin err(48, pe_src[idx], 98); pe_rp = pe_rp + 1; end
      end
      // ---------------------------------------------------------------- 3. master read request (before the new grants)
      if (o_mem_rd_req_valid === 1'b1 && m_rd_req_ready) begin
        ev_any = 1'b1;
        if (p_fwd == p_grant) err(6, o_mem_rd_req_addr, o_mem_rd_req_beats);
        else begin
          idx = p_fwd % RQN;
          chk(o_mem_rd_req_addr == rec_addr[idx], 7, o_mem_rd_req_addr, rec_addr[idx]);
          chk(o_mem_rd_req_beats == rec_beats[idx], 8, o_mem_rd_req_beats, rec_beats[idx]);
          lat = cyc - rec_gcyc[idx];
          chk(lat >= 1, 9, lat, 0);
          if (mon_strict) chk(lat == 1, 9, lat, 1);
          lat_mrq[(lat > 7) ? 7 : lat] = lat_mrq[(lat > 7) ? 7 : lat] + 1;
          p_fwd = p_fwd + 1;
        end
      end
      if (p_mrq_valid && !p_mrq_ready)
        chk(o_mem_rd_req_valid === 1'b1 && o_mem_rd_req_addr == p_mrq_addr && o_mem_rd_req_beats == p_mrq_beats, 10, o_mem_rd_req_addr, p_mrq_addr);
      // ---------------------------------------------------------------- 4. deliveries to the requesters (before the new master beat)
      nv = o_rd_valid[1] + o_rd_valid[2] + o_rd_valid[3] + o_rd_valid[4] + ((R0_FIFO_DEPTH == 0) ? o_rd_valid[0] : 1'b0);
      chk(nv <= 1, 20, o_rd_valid, 0);
      for (r = 0; r < 5; r = r + 1) begin
        vld = o_rd_valid[r];
        rdy = a_rd_ready[r];
        if (r == 0) begin dd = o_rd0_data; ll = o_rd0_last; ee = o_rd0_error; end
        else begin dd = o_rd_data; ll = o_rd_last; ee = o_rd_error; end
        if (vld === 1'b1) chk(((^{dd, ll, ee}) !== 1'bx), 1, r, 1);
        if (p_rv[r] && !p_rrdy[r] && !abort_prev && !mon_lenient)
          chk(vld === 1'b1 && dd == p_rdata[r] && ll == p_rlast[r] && ee == p_rerr[r], 19, r, dd[63:0]);
        if (vld === 1'b1 && rdy) begin
          ev_any = 1'b1; n_deliv = n_deliv + 1;
          if (dq_rp[r] == dq_wp[r]) begin
            if (!mon_lenient) err(14, r, dd[63:0]);
          end else begin
            idx = r * DQN + (dq_rp[r] % DQN);
            if (!mon_lenient) begin
              chk(dd == dq_data[idx], 15, dd[63:0], dq_data[idx][63:0]);
              chk(ll == dq_last[idx], 16, ll, dq_last[idx]);
              chk(ee == dq_err[idx], 17, ee, dq_err[idx]);
              lat = cyc - dq_cyc[idx];
              if (mon_strict) begin
                if (r != 0 || R0_FIFO_DEPTH == 0) chk(lat == 1, 18, lat, r);
                else chk(lat >= 2 && lat <= 3, 18, lat, r);
              end
              lat_rd[r * 8 + ((lat > 7) ? 7 : lat)] = lat_rd[r * 8 + ((lat > 7) ? 7 : lat)] + 1;
            end
            dq_rp[r] = dq_rp[r] + 1;
          end
          acc_rd_chain[r] = f_chain(acc_rd_chain[r], f_fold_rd(dd, ll, ee));
          acc_rd_beats[r] = acc_rd_beats[r] + 1;
          if (ee === 1'b1) begin acc_rd_errb[r] = acc_rd_errb[r] + 1; cov_err_beats = cov_err_beats + 1; end
        end
      end
      // ---------------------------------------------------------------- 5. master read data
      if (m_rd_data_valid === 1'b1 && !(o_mem_rd_data_ready === 1'b1)) begin
        st_stall = st_stall + 1;
        ok = 1'b0;
        for (r = 1; r < 5; r = r + 1) if (o_rd_valid[r] === 1'b1 && !a_rd_ready[r]) ok = 1'b1;
        if (R0_FIFO_DEPTH == 0 && o_rd_valid[0] === 1'b1 && !a_rd_ready[0]) ok = 1'b1;
        if (!ok && !mon_lenient) begin st_stall_bad = st_stall_bad + 1; err(13, st_stall, 0); end
      end
      if (m_rd_data_valid === 1'b1 && o_mem_rd_data_ready === 1'b1) begin
        ev_any = 1'b1; ev_mb = 1'b1;
        if (p_ret == p_fwd) begin
          if (stray_ok > 0) begin stray_ok = stray_ok - 1; cov_stray = cov_stray + 1; end
          else err(12, m_rd_data[63:0], 0);
        end else begin
          idx = p_ret % RQN;
          src = rec_r[idx];
          k = rec_got[idx];
          ln = rec_addr[idx][31:5] + k;
          chk(m_rd_data == f_rd_word(ln), 11, m_rd_data[63:0], k);
          chk(m_rd_data_error == f_rd_err_beat(rec_addr[idx][31:5], k, rec_beats[idx], c_rd_thr), 11, k, 1);
          if (k < rec_beats[idx] - 1 || !mon_lenient) chk(m_rd_data_last == (k == rec_beats[idx] - 1), 11, k, 2);
          if (!rec_orph[idx] && !mon_lenient) begin
            i = src * DQN + (dq_wp[src] % DQN);
            dq_data[i] = m_rd_data;
            dq_last[i] = m_rd_data_last;
            dq_err[i] = m_rd_data_error;
            dq_cyc[i] = cyc;
            dq_wp[src] = dq_wp[src] + 1;
            if (src == 0 && dq_cnt(0) > cov_r0max) cov_r0max = dq_cnt(0);
          end
          rec_got[idx] = k + 1;
          if (m_rd_data_last === 1'b1) begin
            out_r[src] = out_r[src] - 1;
            out_tot = out_tot - 1;
            p_ret = p_ret + 1;
          end
        end
      end
      // ---------------------------------------------------------------- 6. read grants
      elig_v = 5'd0;
      for (r = 0; r < 5; r = r + 1)
        if (a_rq_valid[r] && out_r[r] < capof(r) && out_tot < TAG_DEPTH && !gf && !mon_lenient &&
            !(r == 0 && R0_FIFO_DEPTH > 0 && (dq_cnt(0) > 0 || out_r[0] > 0))) elig_v[r] = 1'b1;
      nv = 0;
      for (r = 0; r < 5; r = r + 1) if (a_rq_valid[r] && o_rq_ready[r]) nv = nv + 1;
      chk(nv <= 1, 2, a_rq_valid, o_rq_ready);
      for (r = 0; r < 5; r = r + 1) begin
        if (a_rq_valid[r] && o_rq_ready[r] === 1'b1) begin
          ev_any = 1'b1; n_grants = n_grants + 1;
          sn = a_rq_beats[8*r +: 8];
          aa = a_rq_addr[32*r +: 32];
          legal = (sn >= 1) && (sn <= MAX_BEATS) && !(r == 0 && R0_FIFO_DEPTH > 0 && sn > R0_FIFO_DEPTH);
          if (verbose) $display("  [%0d] grant R%0d addr=%h beats=%0d legal=%0d", cyc, r, aa, sn, legal);
          if (gf) err(3, r, 1);
          if (r == 0 && R0_FIFO_DEPTH > 0 && legal && !auth_off) chk(dq_cnt(0) == 0 && out_r[0] == 0, 58, dq_cnt(0), out_r[0]);
          if (legal) begin
            idx = p_grant % RQN;
            rec_r[idx] = r; rec_addr[idx] = {aa[31:5], 5'd0}; rec_beats[idx] = sn; rec_gcyc[idx] = cyc;
            rec_orph[idx] = 1'b0; rec_got[idx] = 0;
            p_grant = p_grant + 1;
            out_r[r] = out_r[r] + 1;
            out_tot = out_tot + 1;
            chk(out_r[r] <= capof(r), 4, out_r[r], capof(r));
            chk(out_tot <= TAG_DEPTH, 5, out_tot, TAG_DEPTH);
            if (out_r[r] == capof(r)) cov_cap_hit[r] = cov_cap_hit[r] + 1;
            if (out_tot == TAG_DEPTH) cov_tag_full = cov_tag_full + 1;
            acc_rd_reqs[r] = acc_rd_reqs[r] + 1;
          end else cov_illegal = cov_illegal + 1;
        end
      end
      // fairness (S2.3 round robin): a continuously eligible requester is overtaken at most once by every other requester
      gr = -1;
      for (r = 0; r < 5; r = r + 1) if (a_rq_valid[r] && o_rq_ready[r] === 1'b1) gr = r;
      for (r = 0; r < 5; r = r + 1) begin
        if (r == gr || !elig_v[r]) wait_g[r] = 0;
        else if (gr >= 0) begin
          wait_g[r] = wait_g[r] + 1;
          if (wait_g[r] > cov_fair_max) cov_fair_max = wait_g[r];
          if (wait_g[r] > 5) begin err(69, r, wait_g[r]); wait_g[r] = 0; end
        end
      end
      // ---------------------------------------------------------------- 7. write source handshakes
      nv = 0;
      for (w = 0; w < 4; w = w + 1) if (a_wq_valid[w] && o_wq_ready[w]) nv = nv + 1;
      chk(nv <= 1, 33, a_wq_valid, o_wq_ready);
      for (w = 0; w < 4; w = w + 1) begin
        if (a_wq_valid[w] && o_wq_ready[w] === 1'b1) begin
          ev_any = 1'b1;
          aa = a_wq_addr[32*w +: 32];
          if (verbose) $display("  [%0d] wbeat W%0d addr=%h last=%0d mask=%h", cyc, w, aa, a_wq_last[w], a_wq_mask[32*w +: 32]);
          if (gf) err(37, w, 1);
          if (!w_open) begin
            if (!auth_off) chk(w == prev_wr_sel, 34, w, prev_wr_sel);
            wr_out = wr_out + 1;
            chk(wr_out <= WR_CAP, 36, wr_out, WR_CAP);
            if (wr_out == WR_CAP) cov_wcap_full = cov_wcap_full + 1;
            oq_src[oq_wp % OQN] = w; oq_orph[oq_wp % OQN] = 1'b0; oq_wp = oq_wp + 1;
            acc_wr_reqs[w] = acc_wr_reqs[w] + 1;
            w_open = !a_wq_last[w]; w_open_src = w; w_open_cnt = 1;
          end else begin
            chk(w == w_open_src, 35, w, w_open_src);
            w_open_cnt = w_open_cnt + 1;
            if (a_wq_last[w]) w_open = 1'b0;
          end
          idx = wqb_wp % WQN;
          wqb_addr[idx] = {aa[31:5], 5'd0};
          wqb_data[idx] = a_wq_data[256*w +: 256];
          wqb_mask[idx] = a_wq_mask[32*w +: 32];
          wqb_last[idx] = a_wq_last[w];
          wqb_src[idx] = w;
          wqb_cyc[idx] = cyc;
          wqb_wp = wqb_wp + 1;
          w_last_addr = {aa[31:5], 5'd0};
        end
      end
      // ---------------------------------------------------------------- 8. abort bookkeeping (the cycle in which abort_req is seen)
      if (a_abort_req) begin
        cov_abort = cov_abort + 1;
        if (out_tot > 0) cov_abort_rd = cov_abort_rd + 1;
        if (dq_cnt(0) > 0) cov_abort_r0 = cov_abort_r0 + 1;
        if (wr_out > 0) cov_abort_wout = cov_abort_wout + 1;
        if (w_open) cov_abort_cut = cov_abort_cut + 1;
        if (out_tot == 0 && wr_out == 0 && !abort_win) cov_abort_idle = cov_abort_idle + 1;
        if (abort_prev) cov_abort_level = cov_abort_level + 1;
        if (abort_win && !abort_prev) cov_abort_retrig = cov_abort_retrig + 1;
        for (i = p_ret; i < p_grant; i = i + 1) rec_orph[i % RQN] = 1'b1;
        for (r = 0; r < 5; r = r + 1) dq_rp[r] = dq_wp[r];
        if (w_open) begin
          term_pend = 1'b1;
          term_addr = w_last_addr + 32'd32;
          w_open = 1'b0;
        end
        for (i = oq_rp; i < oq_wp; i = i + 1) oq_orph[i % OQN] = 1'b1;
        abort_win = 1'b1;
        abort_len = abort_len + 1;
        if (fault_seen) abort_after_fault = 1'b1;
        abort_clr_age = 100;
      end else begin
        abort_len = 0;
        if (abort_win && out_tot == 0 && wr_out == 0) begin
          abort_win = 1'b0;
          abort_clr_age = 0;
          chk(!mw_open || term_pend, 43, mw_open, term_pend);
        end
      end
      if (abort_win && !a_abort_req) begin
        abort_age = abort_age + 1;
        if (abort_age > 4000) begin err(57, out_tot, wr_out); abort_age = 0; end
      end else abort_age = 0;
      // ---------------------------------------------------------------- progress output (S1.4: one pulse per real unit of work)
      ev_hist = {ev_hist[1:0], ev_any};
      if (o_progress === 1'b1) chk(ev_hist[0] || ev_hist[1] || ev_hist[2], 32, ev_hist, 0);
      if (ev_mb) prog_due = 3;
      if (o_progress === 1'b1) prog_due = 0;
      else if (prog_due > 0) begin
        prog_due = prog_due - 1;
        if (prog_due == 0) err(31, 0, 0);
      end
      // ---------------------------------------------------------------- deadlock watchdog
      if (ev_any) wd_cnt = 0;
      else if ((out_tot > 0 || wr_out > 0 || wqb_wp != wqb_rp || dq_cnt(1) + dq_cnt(2) + dq_cnt(3) + dq_cnt(4) > 0) && wd_en && !abort_win) begin
        wd_cnt = wd_cnt + 1;
        if (wd_cnt == 3000) err(56, out_tot, wr_out);
      end
      mon_snap;
      mx_abort_ph = a_abort_req;
      mx_abort_win = abort_win;
      mx_p_fault = (u_fault === 1'b1);
      abort_prev = a_abort_req;
      prev_wr_sel = a_wr_sel;
      pub_wr_quiet <= (wr_out == 0) && (wqb_wp == wqb_rp) && !w_open && !term_pend;
    end
  endtask

  // blind mode (violation tests): the behaviour after a protocol violation is not specified, so only X, fault code, fault
  // stickiness and activity counters are watched; the phase code asserts on the counters
  reg     mon_blind = 1'b0;
  integer bl_deliv = 0, bl_mrq = 0, bl_wdone = 0, bl_grant = 0, bl_mw = 0, bl_fdrop = 0;
  task mon_blind_cycle;
    integer r;
    begin
      chk(((^{u_rq_ready, u_rd_valid, u_wq_ready, u_wr_done, u_wr_err, u_mem_rd_req_valid, u_mem_rd_data_ready,
              u_mem_wr_valid, u_rd_outstanding, u_wr_outstanding, u_idle, u_r0_idle, u_fault, u_progress}) !== 1'bx), 1, 0, 0);
      if (o_fault === 1'b1) begin
        chk(o_fault_code == 8'h0B, 28, o_fault_code, 0);
        if (!fault_prev) cov_fault_rise = cov_fault_rise + 1;
      end else if (fault_prev && !abort_prev) bl_fdrop = bl_fdrop + 1;
      fault_prev = (o_fault === 1'b1);
      for (r = 0; r < 5; r = r + 1) if (o_rd_valid[r] === 1'b1 && a_rd_ready[r]) bl_deliv = bl_deliv + 1;
      if (o_mem_rd_req_valid === 1'b1 && m_rd_req_ready) bl_mrq = bl_mrq + 1;
      if (o_wr_done !== 4'd0) bl_wdone = bl_wdone + 1;
      if ((a_rq_valid & o_rq_ready) !== 5'd0) bl_grant = bl_grant + 1;
      if (o_mem_wr_valid === 1'b1 && m_wr_ready) bl_mw = bl_mw + 1;
      mon_snap;
      mx_abort_ph = a_abort_req;
      mx_abort_win = abort_win;
      mx_p_fault = (u_fault === 1'b1);
      abort_prev = a_abort_req;
      prev_wr_sel = a_wr_sel;
    end
  endtask

  // the monitor process
  always @(posedge clk) begin : mon
    cyc = cyc + 1;
    trc[trc_wp % 64] = {cyc[15:0], a_rq_valid, o_rq_ready, o_rd_valid, a_rd_ready, o_mem_rd_req_valid, m_rd_req_ready, m_rd_data_valid,
                        o_mem_rd_data_ready, m_rd_data_last, m_rd_data_error, a_wq_valid, o_wq_ready, o_mem_wr_valid, m_wr_ready,
                        o_mem_wr_last, m_wr_rsp_done, m_wr_rsp_error, o_wr_done, o_wr_err, a_abort_req, o_rd_outstanding,
                        o_wr_outstanding, o_idle, o_fault, o_progress, a_wr_sel, 5'd0, 8'd0, 68'd0};
    trc_wp = trc_wp + 1;
    if (!rst_n) begin
      mon_reset_state;
      mon_on = 1'b1;
      rst_prev = 1'b1;
    end else if (mon_on) begin
      if (rst_prev) begin
        // first cycle after a reset edge: the DUT must show its reset state
        chk(o_mem_rd_req_valid === 1'b0 && o_mem_wr_valid === 1'b0 && o_rd_valid === 5'd0 && o_rd_outstanding === 6'd0 &&
            o_wr_outstanding === 6'd0 && o_fault === 1'b0 && o_idle === 1'b1 && o_r0_idle === 1'b1 && o_wr_done === 4'd0, 67,
            o_rd_outstanding, o_wr_outstanding);
      end
      rst_prev = 1'b0;
      if (mon_blind) mon_blind_cycle;
      else mon_cycle;
    end
  end
