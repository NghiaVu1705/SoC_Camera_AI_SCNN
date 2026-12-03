// p10_dm_tb_phases2.vh - violation, abort, reset and probe phases, mutation controller (included inside tb_p10_ddr_mux).

  // ------------------------------------------------------------------------------------------------ helpers
  task do_abort_pulse(input integer n);
    begin
      a_abort_req = 1'b1;
      wait_n(n);
      a_abort_req = 1'b0;
    end
  endtask

  task wait_abort_end(input integer maxc);
    integer t;
    begin
      t = 0;
      while ((abort_win || abort_prev) && t < maxc) begin
        @(negedge clk);
        t = t + 1;
      end
      if (t >= maxc) err(57, t, 0);
    end
  endtask

  task global_reset(input integer n);
    begin
      rst_n = 1'b0;
      wait_n(n);
      rst_n = 1'b1;
      wait_n(3);
    end
  endtask

  integer rcnt_save [0:4];
  integer wcnt_save = 0;
  reg     scr_off = 1'b0;
  task scripts_off;
    integer r;
    begin
      if (!scr_off) begin
        for (r = 0; r < 5; r = r + 1) begin rcnt_save[r] = rcnt[r]; rcnt[r] = 0; end
        wcnt_save = wcnt;
        wcnt = 0;
        scr_off = 1'b1;
      end
    end
  endtask
  task scripts_on;
    integer r;
    begin
      if (scr_off) begin
        for (r = 0; r < 5; r = r + 1) rcnt[r] = rcnt_save[r];
        wcnt = wcnt_save;
        scr_off = 1'b0;
      end
    end
  endtask

  task blind_clear;
    begin
      bl_deliv = 0; bl_mrq = 0; bl_wdone = 0; bl_grant = 0; bl_mw = 0; bl_fdrop = 0;
    end
  endtask

  // after a violation: sticky fault check, abort sequence, return to the normal monitor, sanity traffic
  task fault_recover(input integer tag);
    integer t;
    begin
      wait_n(12);
      chk(o_fault === 1'b1, 29, tag, 1);
      chk(bl_fdrop == 0, 29, tag, 2);
      do_abort_pulse(1);
      t = 0;
      while (!(o_idle === 1'b1 && o_fault !== 1'b1) && t < 600) begin
        @(negedge clk);
        t = t + 1;
      end
      chk(t < 600 && o_idle === 1'b1, 68, tag, t);
      chk(o_fault !== 1'b1, 30, tag, 3);
      wait_n(8);
      chk(o_fault !== 1'b1 && o_idle === 1'b1 && o_rd_outstanding == 0 && o_wr_outstanding == 0, 68, tag, 4);
      if (!(o_idle === 1'b1 && o_fault !== 1'b1)) begin
        mon_blind = 1'b0;
        global_reset(3);                   // do not let one failure cascade into the next test
      end
      // back to full monitoring; the DUT must work normally after fault + abort
      mon_blind = 1'b0;
      viol_expected = 1'b0;
      fault_seen = 1'b0;
      abort_after_fault = 1'b0;
      abort_win = 1'b0;
      abort_clr_age = 100;
      scripts_on;
      cfg_ideal;
      cfg_rand(1 + (tag % 3));
      cf_wrap = 1'b1;
      start_scripts(5'b11111, 1'b1);
      wait_n(400);
      cf_ren = 5'd0; cf_wen = 1'b0;
      wait_quiet(100000);
      scripts_off;
    end
  endtask

  task fault_begin;
    begin
      cfg_ideal;
      wait_quiet(100000);
      scripts_off;
      mon_blind = 1'b1;
      viol_expected = 1'b1;
      blind_clear;
      wait_n(3);
    end
  endtask

  task wait_fault(input integer maxc, output integer t_out);
    integer t;
    begin
      t = 0;
      while (!(o_fault === 1'b1) && t < maxc) begin
        @(negedge clk);
        t = t + 1;
      end
      t_out = t;
    end
  endtask

  // ------------------------------------------------------------------------------------------------ phase: faults
  task flt_illegal(input integer r, input integer b);
    integer t, k;
    begin
      fault_begin;
      for (k = 0; k < 1 + (b % 3); k = k + 1) begin
        inj_a[r] = 32'h1000_0000 + 32'h40 * k;
        inj_b[r] = b[7:0];
        inj_v[r] = 1'b1;
        wait_n(2);
      end
      wait_fault(30, t);
      chk(t < 30, 61, r, b);
      chk(o_fault_code == 8'h0B, 28, o_fault_code, r);
      wait_n(10);
      chk(bl_mrq == 0, 65, bl_mrq, r);
      chk(o_rd_outstanding == 0 && o_wr_outstanding == 0, 65, o_rd_outstanding, r);
      chk(bl_deliv == 0, 66, bl_deliv, r);
      cov_illegal = cov_illegal + 1;
      cf_drop[r] = 1'b1;
      fault_recover(r * 16 + b);
      cf_drop[r] = 1'b0;
    end
  endtask

  task flt_stray_rd;
    integer t;
    begin
      fault_begin;
      c_inj_rd_beat = 1'b1; c_inj_rd_last = 1'b1;
      wait_n(2);
      c_inj_rd_beat = 1'b0;
      wait_fault(40, t);
      chk(t < 40, 61, 1, 1);
      t = 0;
      while (m_rd_data_valid === 1'b1 && t < 30) begin @(negedge clk); t = t + 1; end
      chk(t < 30, 66, t, 1);                         // the stray beat must be consumed (dropped), not left hanging
      wait_n(10);
      chk(bl_deliv == 0, 66, bl_deliv, 2);
      fault_recover(200);
    end
  endtask

  task flt_early_last(input integer r);
    integer t;
    begin
      fault_begin;
      c_badlast = 1'b1;
      wait_n(2);
      inj_a[r] = 32'h1000_8000;
      inj_b[r] = 8'd4;
      inj_v[r] = 1'b1;
      wait_fault(80, t);
      chk(t < 80, 61, r, 2);
      c_badlast = 1'b0;
      wait_n(40);
      chk(bl_fdrop == 0, 29, r, 5);
      fault_recover(210 + r);
    end
  endtask

  task flt_stray_done;
    integer t;
    begin
      fault_begin;
      c_inj_wr_done = 1'b1;
      wait_n(2);
      c_inj_wr_done = 1'b0;
      wait_fault(40, t);
      chk(t < 40, 61, 3, 3);
      wait_n(10);
      chk(bl_wdone == 0, 66, bl_wdone, 3);
      fault_recover(220);
    end
  endtask

  task flt_write(input integer w, input integer kind);
    integer t;
    begin
      fault_begin;
      cf_wsel_robust = 1'b0;
      winj_src = w;
      winj_a = 32'h1030_4000;
      winj_mm = 0;
      winj_idx = 32'd7;
      winj_nc = (kind == 1);
      winj_n = (kind == 0) ? MAX_BEATS + 1 : 3;
      winj_v = 1'b1;
      cf_wen = 1'b1;
      wait_fault(200, t);
      chk(t < 200, 61, w, 4 + kind);
      cf_wen = 1'b0;
      winj_nc = 1'b0;
      fault_recover(230 + 4 * w + kind);
      cf_wsel_robust = 1'b1;
    end
  endtask

  task ph_fault;
    integer r, k, t;
    begin
      $display("PHASE FAULT: illegal beat counts, stray beat/completion, early last, write protocol, fault clear by abort and reset");
      cur_phase = 10;
      wait_quiet(100000);
      load_phase(3);
      acc_clear;
      c_rd_thr = 16'd0; c_wr_thr = 16'd0; c_win_strict = 1'b0; c_store_en = 1'b0;
      cf_gap_en = 1'b0;
      scripts_off;
      for (r = 0; r < 5; r = r + 1) begin
        flt_illegal(r, 0);
        flt_illegal(r, MAX_BEATS + 1);
        if (MAX_BEATS < 255) flt_illegal(r, 255);
        if (r == 0 && R0_FIFO_DEPTH > 0 && R0_FIFO_DEPTH + 1 <= MAX_BEATS) flt_illegal(r, R0_FIFO_DEPTH + 1);
      end
      flt_stray_rd;
      if (CHECK_PROTO) begin
        flt_early_last(1);
        flt_early_last(2);
        flt_stray_done;
        for (k = 0; k < 4; k = k + 1) begin
          flt_write(k, 0);
          flt_write(k, 1);
        end
      end
      // the fault is also cleared by the global reset
      fault_begin;
      inj_a[2] = 32'h1000_0000; inj_b[2] = 8'd0; inj_v[2] = 1'b1;
      wait_fault(30, t);
      chk(t < 30, 61, 9, 9);
      mon_blind = 1'b0;
      global_reset(3);
      chk(o_fault !== 1'b1 && o_idle === 1'b1, 68, 9, 10);
      viol_expected = 1'b0; fault_seen = 1'b0;
      scripts_on;
      cf_gap_en = 1'b1;
      cfg_ideal;
      wait_n(10);
      // a legal request of every size after all this: no fault
      chk(o_fault !== 1'b1, 78, 0, 0);
    end
  endtask

  // ------------------------------------------------------------------------------------------------ phase: abort / orphan
  task ph_abort(input integer nev);
    integer ev, trig, style, t, r, prof;
    reg [63:0] ar;
    begin
      $display("PHASE ABORT: %0d abort events (pulse / level / double, requests and write beats in flight, R0 FIFO non-empty, cut write requests)", nev);
      cur_phase = 3;
      wait_quiet(100000);
      load_phase(3);
      acc_clear;
      c_rd_thr = exp_mem[38][15:0]; c_wr_thr = exp_mem[39][15:0]; c_win_strict = 1'b0; c_store_en = 1'b0;
      ar = 64'h9E3779B97F4A7C15 ^ {32'd0, seed_arg[31:0]};
      cfg_rand(1);
      cf_wrap = 1'b1;
      start_scripts(5'b11111, 1'b1);
      for (ev = 0; ev < nev; ev = ev + 1) begin
        ar = xs(ar);
        prof = ar[3:2];
        case (prof)
          0: cfg_rand(1);
          1: cfg_rand(2);
          2: cfg_rand(3);
          default: begin cfg_ideal; c_lat_max = 8'd12; cf_rdy_mode[0] = 2; cf_rdy_ser[0] = 5; end
        endcase
        cf_wrap = 1'b1;
        for (r = 0; r < 5; r = r + 1) cf_drop[r] = ar[8 + r];
        trig = ev % 8;
        t = 0;
        case (trig)
          0: wait_n(1 + ar[20:12] % 300);
          1: begin while (dq_cnt(0) < 3 && t < 3000) begin @(negedge clk); t = t + 1; end end
          2: begin while (!w_open && t < 3000) begin @(negedge clk); t = t + 1; end end
          3: begin while (out_tot < 10 && t < 3000) begin @(negedge clk); t = t + 1; end end
          4: begin while (wr_out < 6 && t < 3000) begin @(negedge clk); t = t + 1; end end
          5: begin
            cf_ren = 5'd0; cf_wen = 1'b0;
            wait_quiet(100000);
          end
          6: begin while (!(out_tot > 0 && wr_out > 0 && w_open) && t < 4000) begin @(negedge clk); t = t + 1; end end
          default: wait_n(ar[14:12] % 4);
        endcase
        style = ar[25:24];
        case (style)
          0: do_abort_pulse(1);
          1: do_abort_pulse(2 + ar[34:30] % 39);
          2: begin do_abort_pulse(1); wait_n(1 + ar[40:38] % 6); do_abort_pulse(1); end
          default: begin do_abort_pulse(1); wait_n(5 + ar[46:42] % 30); do_abort_pulse(1 + ar[48:47] % 2); end
        endcase
        if (trig == 5) begin cf_ren = 5'b11111; cf_wen = 1'b1; end
        wait_abort_end(6000);
        wait_n(5 + ar[56:50] % 60);
      end
      cf_ren = 5'd0; cf_wen = 1'b0;
      wait_quiet(200000);
      cf_wrap = 1'b0;
      for (r = 0; r < 5; r = r + 1) cf_drop[r] = 1'b0;
      // after all aborts the block still moves data bit-exactly
      cfg_ideal;
      run_scripts(1, 5'b11111, 1'b1, 2000000);
      check_reads(5'b11111);
      check_writes(1'b1);
      cfg_ideal;
    end
  endtask

  // ------------------------------------------------------------------------------------------------ phase: global reset in traffic
  task ph_reset(input integer nev);
    integer ev, r;
    reg [63:0] ar;
    begin
      $display("PHASE RESET: %0d global resets in the middle of traffic", nev);
      cur_phase = 11;
      wait_quiet(100000);
      load_phase(3);
      acc_clear;
      c_rd_thr = exp_mem[38][15:0]; c_wr_thr = exp_mem[39][15:0]; c_win_strict = 1'b0; c_store_en = 1'b0;
      ar = 64'hA5A5A5A5DEADBEEF ^ {32'd0, seed_arg[31:0]};
      cfg_rand(1);
      cf_wrap = 1'b1;
      start_scripts(5'b11111, 1'b1);
      for (ev = 0; ev < nev; ev = ev + 1) begin
        ar = xs(ar);
        case (ar[3:2])
          0: cfg_rand(1);
          1: cfg_rand(2);
          2: cfg_rand(3);
          default: begin cfg_ideal; c_lat_max = 8'd12; end
        endcase
        cf_wrap = 1'b1;
        wait_n(5 + ar[20:12] % 400);
        rst_n = 1'b0;
        wait_n(1 + ar[26:24] % 4);
        rst_n = 1'b1;
        cov_reset_mid = cov_reset_mid + 1;
        wait_n(20 + ar[40:32] % 60);
      end
      cf_ren = 5'd0; cf_wen = 1'b0;
      wait_quiet(200000);
      cf_wrap = 1'b0;
      cfg_ideal;
      run_scripts(1, 5'b11111, 1'b1, 2000000);
      check_reads(5'b11111);
      check_writes(1'b1);
      cfg_ideal;
    end
  endtask

  // ------------------------------------------------------------------------------------------------ combinational-dependency probe
  // At the falling edge a whole input group is inverted for 1 ns; every DUT output that the contract does not allow to depend
  // combinationally on that group (S1.7 slices a, b, e; S2.3 rq_ready = f(rq_valid, registers)) must not move.
  reg         probe_en = 1'b0;
  reg [63:0]  pr_rs = 64'hFEEDFACE12345;
  reg [4:0]   s_rq_ready, s_rd_valid;
  reg [257:0] s_rd0, s_rdb;
  reg [3:0]   s_wq_ready, s_wr_done, s_wr_err;
  reg [48:0]  s_mrq;
  reg         s_mrd_ready;
  reg [321:0] s_mw;
  reg [23:0]  s_st0;

  function [15:0] probe_diff;
    input dummy;
    reg [15:0] d;
    begin
      d = 16'd0;
      d[0] = (s_rq_ready !== o_rq_ready);
      d[1] = (s_rd_valid !== o_rd_valid);
      d[2] = (s_rd0 !== {o_rd0_data, o_rd0_last, o_rd0_error});
      d[3] = (s_rdb !== {o_rd_data, o_rd_last, o_rd_error});
      d[4] = (s_wq_ready !== o_wq_ready);
      d[5] = (s_wr_done !== o_wr_done);
      d[6] = (s_wr_err !== o_wr_err);
      d[7] = (s_mrq !== {o_mem_rd_req_valid, o_mem_rd_req_addr, o_mem_rd_req_beats});
      d[8] = (s_mrd_ready !== o_mem_rd_data_ready);
      d[9] = (s_mw !== {o_mem_wr_valid, o_mem_wr_addr, o_mem_wr_data, o_mem_wr_mask, o_mem_wr_last});
      d[10] = (s_st0 !== {o_rd_outstanding, o_wr_outstanding, o_idle, o_r0_idle, o_fault, o_progress, o_fault_code});
      probe_diff = d;
    end
  endfunction

  task probe_snap;
    begin
      s_rq_ready = o_rq_ready; s_rd_valid = o_rd_valid;
      s_rd0 = {o_rd0_data, o_rd0_last, o_rd0_error};
      s_rdb = {o_rd_data, o_rd_last, o_rd_error};
      s_wq_ready = o_wq_ready; s_wr_done = o_wr_done; s_wr_err = o_wr_err;
      s_mrq = {o_mem_rd_req_valid, o_mem_rd_req_addr, o_mem_rd_req_beats};
      s_mrd_ready = o_mem_rd_data_ready;
      s_mw = {o_mem_wr_valid, o_mem_wr_addr, o_mem_wr_data, o_mem_wr_mask, o_mem_wr_last};
      s_st0 = {o_rd_outstanding, o_wr_outstanding, o_idle, o_r0_idle, o_fault, o_progress, o_fault_code};
    end
  endtask

  always @(negedge clk) begin : probe_proc
    integer k;
    reg [15:0] allow, pd, pd2;
    #2;
    if (probe_en && !no_probe && rst_n && mon_on && !mon_blind) begin
      pr_rs = xs(pr_rs);
      if (pr_rs[2:0] < 3) begin
        k = pr_rs[15:8] % 11;
        allow = 16'd0;
        case (k)
          1:  allow = 16'h0001;                 // rq_valid -> rq_ready
          3:  allow = 16'h0100;                 // rd_ready -> mem_rd_data_ready
          9:  allow = 16'h0010;                 // mem_wr_ready -> wq_ready
          10: allow = 16'h0060;                 // mem_wr_rsp -> wr_done / wr_err
          default: allow = 16'd0;
        endcase
        probe_snap;
        pr_act[k] = 1'b1;
        #1;
        pd = probe_diff(0);
        pr_act[k] = 1'b0;
        #1;
        pd2 = probe_diff(0);
        cov_probe = cov_probe + 1;
        n_chk = n_chk + 2;
        if ((pd & ~allow) !== 16'd0) err(59, k, pd);
        if (pd2 !== 16'd0) err(59, k + 100, pd2);
      end
    end
  end

  task ph_probe(input integer ncyc);
    integer r;
    begin
      $display("PHASE PROBE: mid-cycle input inversion, combinational paths of the contract only (%0d cycles)", ncyc);
      cur_phase = 12;
      wait_quiet(100000);
      load_phase(3);
      acc_clear;
      c_rd_thr = 16'd262; c_wr_thr = 16'd262; c_win_strict = 1'b0; c_store_en = 1'b0;
      cfg_rand(1);
      cf_wrap = 1'b1;
      start_scripts(5'b11111, 1'b1);
      probe_en = 1'b1;
      wait_n(ncyc / 2);
      for (r = 0; r < 5; r = r + 1) cf_drop[r] = 1'b0;
      repeat (8) begin
        wait_n(ncyc / 16);
        do_abort_pulse(1);
        wait_abort_end(6000);
      end
      probe_en = 1'b0;
      cf_ren = 5'd0; cf_wen = 1'b0;
      wait_quiet(200000);
      cf_wrap = 1'b0;
      cfg_ideal;
    end
  endtask

  // ------------------------------------------------------------------------------------------------ mutation controller
  // +MUT=<id>: one port-level fault is injected into the DUT outputs after MUTN events; the run must FAIL.
  integer mut_evt = 0, mut_n = 300;
  reg     mut_on = 1'b0;
  always @(posedge clk) begin : mut_ctl
    if (mut_id != 0 && rst_n) begin
      if ((a_rq_valid & o_rq_ready) !== 5'd0 || (u_rd_valid !== 5'd0) || (u_wq_ready & a_wq_valid) !== 4'd0) mut_evt = mut_evt + 1;
      if (mut_evt >= mut_n) mut_on = 1'b1;
      o_rd_valid_dupreg <= u_rd_valid & a_rd_ready;
      o_done_dupreg <= u_wr_done;
    end
  end
  always @* begin
    mx_rd_data = 1'b0; mx_rd0_data = 1'b0; mx_rd_last = 1'b0; mx_rd_err_clr = 1'b0; mx_rd_valid_swap = 1'b0;
    mx_rd_valid_drop = 1'b0; mx_rd_valid_dup = 1'b0; mx_mrq_addr = 1'b0; mx_mrq_beats = 1'b0;
    mx_mw_data = 1'b0; mx_mw_mask = 1'b0; mx_mw_addr = 1'b0; mx_mw_last = 1'b0;
    mx_done_swap = 1'b0; mx_done_drop = 1'b0; mx_done_dup = 1'b0; mx_err_clr = 1'b0;
    mx_rdout = 1'b0; mx_wrout = 1'b0; mx_idle_hi = 1'b0; mx_fault_clr = 1'b0; mx_prog_zero = 1'b0;
    mx_ready_dbl = 1'b0; mx_stall_r0 = 1'b0; mx_rd0_valid_drop = 1'b0; mx_wq_ready_all = 1'b0;
    mx_term_mask = 1'b0; mx_stale_after_abort = 1'b0; mx_rd_err_set = 1'b0; mx_r0_last = 1'b0;
    mx_grant_abort = 1'b0; mx_wr_abort = 1'b0; mx_comb_rq = 1'b0; mx_comb_rdr = 1'b0; mx_term_drop = 1'b0; mx_done_orphan = 1'b0; mx_fault_flick = 1'b0;
    if (mut_on) begin
      case (mut_id)
        1:  mx_rd_data = (u_rd_valid[4:1] !== 4'd0);
        2:  mx_rd0_data = u_rd_valid[0];
        3:  mx_rd_last = (u_rd_valid[4:1] !== 4'd0);
        4:  mx_rd_err_clr = 1'b1;
        5:  mx_rd_err_set = (u_rd_valid[4:1] !== 4'd0);
        6:  mx_rd_valid_swap = 1'b1;
        7:  mx_rd_valid_drop = 1'b1;
        8:  mx_rd_valid_dup = 1'b1;
        9:  mx_mrq_addr = 1'b1;
        10: mx_mrq_beats = 1'b1;
        11: mx_mw_data = u_mem_wr_valid;
        12: mx_mw_mask = u_mem_wr_valid;
        13: mx_mw_addr = u_mem_wr_valid;
        14: mx_mw_last = u_mem_wr_valid;
        15: mx_done_swap = 1'b1;
        16: mx_done_drop = 1'b1;
        17: mx_done_dup = 1'b1;
        18: mx_err_clr = 1'b1;
        19: mx_rdout = 1'b1;
        20: mx_wrout = 1'b1;
        21: mx_idle_hi = 1'b1;
        22: mx_fault_clr = 1'b1;
        23: mx_prog_zero = 1'b1;
        24: mx_ready_dbl = 1'b1;
        25: mx_stall_r0 = !a_rd_ready[0];
        26: mx_rd0_valid_drop = 1'b1;
        27: mx_wq_ready_all = 1'b1;
        28: mx_term_mask = 1'b1;
        29: mx_r0_last = u_rd_valid[0];
        34: mx_grant_abort = 1'b1;
        35: mx_wr_abort = 1'b1;
        36: mx_comb_rq = 1'b1;
        37: mx_comb_rdr = 1'b1;
        38: mx_term_drop = 1'b1;
        39: mx_done_orphan = 1'b1;
        40: mx_fault_flick = 1'b1;
        default: ;
      endcase
    end
  end

  // dp_reset output mutations (+MUT=30..33)
  always @* begin
    mxd_short = 1'b0; mxd_flip = 1'b0; mxd_busy0 = 1'b0; mxd_stuck = 1'b0;
    case (mut_id)
      30: mxd_short = (dpr_t > 200) && (dpr_run_len == 7);
      31: mxd_flip = (dpr_t > 200);
      32: mxd_busy0 = (dpr_t > 200);
      33: mxd_stuck = (dpr_t > 1000);
      default: ;
    endcase
  end

  // ------------------------------------------------------------------------------------------------ phase: X robustness
  task ph_xdrive(input integer ncyc);
    begin
      $display("PHASE XDRIVE: X on the payload of every idle channel (%0d cycles), control outputs must stay known", ncyc);
      cur_phase = 13;
      wait_quiet(100000);
      load_phase(3);
      acc_clear;
      c_rd_thr = 16'd262; c_wr_thr = 16'd262; c_win_strict = 1'b0; c_store_en = 1'b0;
      cfg_rand(1);
      cf_wrap = 1'b1;
      cf_xdrive = 1'b1;
      start_scripts(5'b11111, 1'b1);
      wait_n(ncyc / 2);
      repeat (4) begin
        wait_n(ncyc / 8);
        do_abort_pulse(1);
        wait_abort_end(6000);
      end
      cf_ren = 5'd0; cf_wen = 1'b0;
      wait_quiet(200000);
      cf_xdrive = 1'b0;
      cf_wrap = 1'b0;
      cfg_ideal;
    end
  endtask

  // ------------------------------------------------------------------------------------------------ phase: adversarial R0
  task ph_r0adv;
    begin
      $display("PHASE R0ADV: R0 requests issued back-to-back (no wait for consumption) with a slow consumer: no overflow, no loss");
      cur_phase = 14;
      wait_quiet(100000);
      cfg_ideal;
      c_lat_min = 8'd12; c_lat_max = 8'd12;
      cf_r0_serial = 1'b0;
      cf_rdy_mode[0] = 2; cf_rdy_ser[0] = 20;
      st_stall = 0;
      run_scripts(5, 5'b11111, 1'b1, 800000);
      check_reads(5'b11111);
      check_writes(1'b0);
      chk(st_stall == 0, 64, st_stall, 7);
      cf_r0_serial = 1'b1;
      cfg_ideal;
    end
  endtask

  // ------------------------------------------------------------------------------------------------ phase: real request sequences
  task ph_real;
    begin
      $display("PHASE REAL: request sequences of the real program (record bundle, weight/param fetches, source patches), 33 cycle/beat record consumer");
      cur_phase = 15;
      wait_quiet(100000);
      cfg_ideal;
      c_lat_min = 8'd12; c_lat_max = 8'd12;
      cf_rdy_mode[0] = 2; cf_rdy_ser[0] = 32;
      st_stall = 0;
      run_scripts(6, 5'b11111, 1'b1, 20000000);
      check_reads(5'b11111);
      check_writes(1'b0);
      chk(st_stall == 0, 64, st_stall, 8);
      cfg_ideal;
    end
  endtask
