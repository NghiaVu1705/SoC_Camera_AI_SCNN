// p10_dm_tb_phases.vh - test phases, dp_reset checker and verdict of tb_p10_ddr_mux (included inside the module body).

  // ------------------------------------------------------------------------------------------------ globals
  string  vecdir;
  integer nbeats = 1000000;
  integer seed_arg = 1;
  integer phase_mask = 32'hFFFFFFFF;
  integer mut_id = 0;
  reg     no_probe = 1'b0;
  integer i_g;

  task nedge;
    begin
      @(negedge clk);
    end
  endtask

  task wait_n(input integer n);
    integer i;
    begin
      for (i = 0; i < n; i = i + 1) @(negedge clk);
    end
  endtask

  // ------------------------------------------------------------------------------------------------ timing configurations
  task cfg_ideal;
    integer r;
    begin
      c_req_p = 9'd256; c_lat_min = 8'd0; c_lat_max = 8'd0; c_gap_p = 9'd0; c_rd_hold = 1'b0;
      c_wr_p = 9'd256; c_done_min = 8'd0; c_done_max = 8'd0; c_wr_hold = 1'b0;
      for (r = 0; r < 5; r = r + 1) begin cf_rdy_mode[r] = 0; cf_drop[r] = 1'b0; end
      cf_pause_p = 0; cf_wbub_p = 0; cf_decoy_p = 0; cf_glitch_p = 0; cf_gap_en = 1'b1; cf_wrap = 1'b0; cf_r0_serial = 1'b1;
      cf_wsel_robust = 1'b1;
    end
  endtask

  // profile 1 moderate random, 2 heavy back-pressure, 3 bursty consumers
  task cfg_rand(input integer prof);
    integer r;
    begin
      cfg_ideal;
      case (prof)
        1: begin
          c_req_p = 9'd200; c_lat_max = 8'd24; c_gap_p = 9'd40; c_wr_p = 9'd200; c_done_max = 8'd24;
          for (r = 1; r < 5; r = r + 1) begin cf_rdy_mode[r] = 1; cf_rdy_p[r] = 200; end
          cf_rdy_mode[0] = 2; cf_rdy_ser[0] = 2;
          cf_pause_p = 16; cf_wbub_p = 40; cf_decoy_p = 60; cf_glitch_p = 20;
        end
        2: begin
          c_req_p = 9'd64; c_lat_max = 8'd24; c_gap_p = 9'd128; c_wr_p = 9'd64; c_done_max = 8'd24;
          for (r = 1; r < 5; r = r + 1) begin cf_rdy_mode[r] = 1; cf_rdy_p[r] = 60; end
          cf_rdy_mode[0] = 1; cf_rdy_p[0] = 40;
          cf_pause_p = 60; cf_wbub_p = 120; cf_decoy_p = 120; cf_glitch_p = 60;
        end
        default: begin
          c_req_p = 9'd256; c_lat_min = 8'd4; c_lat_max = 8'd16; c_gap_p = 9'd0; c_wr_p = 9'd256; c_done_min = 8'd2; c_done_max = 8'd30;
          cf_rdy_mode[1] = 4; cf_rdy_on[1] = 5; cf_rdy_off[1] = 3;
          cf_rdy_mode[2] = 4; cf_rdy_on[2] = 2; cf_rdy_off[2] = 9;
          cf_rdy_mode[3] = 4; cf_rdy_on[3] = 20; cf_rdy_off[3] = 20;
          cf_rdy_mode[4] = 1; cf_rdy_p[4] = 128;
          cf_rdy_mode[0] = 4; cf_rdy_on[0] = 1; cf_rdy_off[0] = 20;
          cf_pause_p = 0; cf_wbub_p = 0; cf_decoy_p = 30; cf_glitch_p = 0;
        end
      endcase
    end
  endtask

  // ------------------------------------------------------------------------------------------------ vector files
  task chk_file(input string fn);
    integer fd;
    begin
      fd = $fopen(fn, "r");
      if (fd == 0) begin
        $display("TB_P10_DDR_MUX: missing vector file %0s", fn);
        err(55, 0, 0);
      end else begin
        $fclose(fd);
      end
    end
  endtask

  task load_phase(input integer p);
    integer r;
    string fn;
    reg [63:0] w0;
    begin
      for (r = 0; r < 5; r = r + 1) begin
        fn = $sformatf("%0s/rd_p%0d_r%0d.hex", vecdir, p, r);
        chk_file(fn);
        $readmemh(fn, rd_mem, r * RD_MAXREQ);
        w0 = rd_mem[r * RD_MAXREQ];
        rcnt[r] = w0[31:0];
        chk(w0 !== 64'bx && rcnt[r] < RD_MAXREQ - 1, 55, r, rcnt[r]);
        if (rcnt[r] > 0) chk(rd_mem[r * RD_MAXREQ + rcnt[r]] !== 64'bx, 55, r, rcnt[r]);
      end
      fn = $sformatf("%0s/wr_p%0d.hex", vecdir, p);
      chk_file(fn);
      $readmemh(fn, wr_mem, 0);
      w0 = wr_mem[0];
      wcnt = w0[31:0];
      chk(w0 !== 64'bx && wcnt < WR_MAXREQ - 1, 55, wcnt, 0);
      if (wcnt > 0) chk(wr_mem[wcnt] !== 64'bx, 55, wcnt, 1);
      fn = $sformatf("%0s/exp_p%0d.hex", vecdir, p);
      chk_file(fn);
      $readmemh(fn, exp_mem, 0);
      chk(exp_mem[47] !== 64'bx && exp_mem[0] !== 64'bx, 55, p, 2);
    end
  endtask

  // ------------------------------------------------------------------------------------------------ waiting / checking helpers
  function integer dq_all;
    input integer dummy;
    begin
      dq_all = dq_cnt(0) + dq_cnt(1) + dq_cnt(2) + dq_cnt(3) + dq_cnt(4);
    end
  endfunction

  function mon_drained;
    input integer dummy;
    begin
      mon_drained = (out_tot == 0) && (wr_out == 0) && (wqb_wp == wqb_rp) && (dq_all(0) == 0) && (pd_rp == pd_wp) &&
                    (pe_rp == pe_wp) && !abort_win && !term_pend && !w_open;
    end
  endfunction

  task wait_quiet(input integer maxc);
    integer t;
    begin
      t = 0;
      while (!(mon_drained(0) && o_idle === 1'b1) && t < maxc) begin
        @(negedge clk);
        t = t + 1;
      end
      if (t >= maxc) err(56, 9999, t);
      wait_n(6);
    end
  endtask

  function scripts_done;
    input [4:0] rmask;
    input wmask;
    integer r;
    reg ok;
    begin
      ok = 1'b1;
      for (r = 0; r < 5; r = r + 1)
        if (rmask[r] && !(rp[r] > rcnt[r] && !a_rq_valid[r] && !inj_v[r])) ok = 1'b0;
      if (wmask && !(wp > wcnt && w_ph == 0 && !winj_v)) ok = 1'b0;
      scripts_done = ok && mon_drained(0);
    end
  endfunction

  task start_scripts(input [4:0] rmask, input wmask);
    begin
      ag_rst = 1'b1; cf_ren = 5'd0; cf_wen = 1'b0;
      @(negedge clk);
      ag_rst = 1'b0;
      wp = 1;
      cf_ren = rmask; cf_wen = wmask;
    end
  endtask

  // run the scripts of phase p on the requesters in rmask and (wmask) the write agent; wait for completion
  task run_scripts(input integer p, input [4:0] rmask, input wmask, input integer maxc);
    integer t;
    reg ok;
    begin
      cur_phase = p;
      wait_quiet(20000);
      load_phase(p);
      acc_clear;
      c_rd_thr = exp_mem[38][15:0];
      c_wr_thr = exp_mem[39][15:0];
      c_win_strict = exp_mem[41][0];
      c_store_en = 1'b1;
      c_img_init = 1'b1; @(negedge clk); c_img_init = 1'b0;
      start_scripts(rmask, wmask);
      t = 0; ok = 1'b0;
      while (!ok && t < maxc) begin
        @(negedge clk);
        t = t + 1;
        ok = scripts_done(rmask, wmask);
      end
      if (!ok) begin err(56, p, t); end
      cf_ren = 5'd0; cf_wen = 1'b0;
      wait_quiet(20000);
      chk(m_st_oob == 0 || !c_win_strict, 53, m_st_oob, p);
    end
  endtask

  task check_reads(input [4:0] rmask);
    integer r;
    begin
      for (r = 0; r < 5; r = r + 1)
        if (rmask[r]) begin
          chk(acc_rd_chain[r] == exp_mem[0 + r], 50, acc_rd_chain[r], exp_mem[0 + r]);
          chk(acc_rd_beats[r] == exp_mem[5 + r], 51, acc_rd_beats[r], exp_mem[5 + r]);
          chk(acc_rd_errb[r] == exp_mem[10 + r], 51, acc_rd_errb[r], exp_mem[10 + r]);
          chk(acc_rd_reqs[r] == exp_mem[15 + r], 51, acc_rd_reqs[r], exp_mem[15 + r]);
        end
    end
  endtask

  task check_writes(input img);
    integer w;
    begin
      for (w = 0; w < 4; w = w + 1) begin
        chk(acc_wr_chain[w] == exp_mem[20 + w], 50, acc_wr_chain[w], exp_mem[20 + w]);
        chk(acc_wr_beats[w] == exp_mem[24 + w], 51, acc_wr_beats[w], exp_mem[24 + w]);
        chk(acc_wr_reqs[w] == exp_mem[28 + w], 51, acc_wr_reqs[w], exp_mem[28 + w]);
        chk(acc_wr_errq[w] == exp_mem[32 + w], 51, acc_wr_errq[w], exp_mem[32 + w]);
      end
      if (img) begin
        c_img_calc = 1'b1; @(negedge clk); c_img_calc = 1'b0; @(negedge clk);
        chk(m_img_sum == exp_mem[36], 52, m_img_sum, exp_mem[36]);
        chk(m_img_xor == exp_mem[37], 52, m_img_xor, exp_mem[37]);
      end
    end
  endtask

  // ------------------------------------------------------------------------------------------------ known answers (TB vs Python)
  reg [31:0]  kat_line [0:15];
  reg [255:0] kat_rd [0:15];
  reg [255:0] kat_wi [0:15];
  reg [255:0] kat_wr [0:7];
  reg [31:0]  kat_mask [0:23];
  reg [63:0]  kat_misc [0:8];
  task run_kat;
    integer i, mm, j;
    reg [63:0] h;
    reg [255:0] d;
    reg [31:0] pi [0:3];
    reg [31:0] pk [0:3];
    reg [31:0] wi [0:7];
    reg [7:0]  wk [0:7];
    reg [15:0] bm;
    reg [66:0] e;
    string fn;
    begin
      cur_phase = 0;
      fn = $sformatf("%0s/kat_line.hex", vecdir); chk_file(fn); $readmemh(fn, kat_line);
      fn = $sformatf("%0s/kat_rd.hex", vecdir); chk_file(fn); $readmemh(fn, kat_rd);
      fn = $sformatf("%0s/kat_wi.hex", vecdir); chk_file(fn); $readmemh(fn, kat_wi);
      fn = $sformatf("%0s/kat_wr.hex", vecdir); chk_file(fn); $readmemh(fn, kat_wr);
      fn = $sformatf("%0s/kat_mask.hex", vecdir); chk_file(fn); $readmemh(fn, kat_mask);
      fn = $sformatf("%0s/kat_misc.hex", vecdir); chk_file(fn); $readmemh(fn, kat_misc);
      for (i = 0; i < 16; i = i + 1) begin
        chk(f_rd_word(kat_line[i][26:0]) == kat_rd[i], 54, i, 1);
        chk(f_wi_word(kat_line[i][26:0]) == kat_wi[i], 54, i, 2);
      end
      wi[0] = 0; wk[0] = 0; wi[1] = 1; wk[1] = 0; wi[2] = 0; wk[2] = 1; wi[3] = 123456; wk[3] = 7;
      wi[4] = 32'hFFFFFFFF; wk[4] = 255; wi[5] = 77; wk[5] = 15; wi[6] = 5; wk[6] = 3; wi[7] = 9; wk[7] = 9;
      for (i = 0; i < 8; i = i + 1) chk(f_wr_word(wi[i], wk[i]) == kat_wr[i], 54, i, 3);
      pi[0] = 0; pk[0] = 0; pi[1] = 7; pk[1] = 3; pi[2] = 123456; pk[2] = 15; pi[3] = 99999; pk[3] = 1;
      for (mm = 0; mm < 6; mm = mm + 1)
        for (j = 0; j < 4; j = j + 1) chk(f_mask(mm[3:0], pi[j], pk[j][7:0]) == kat_mask[mm * 4 + j], 54, mm, j);
      chk(f_smix(64'd0) == kat_misc[0], 54, 0, 4);
      chk(f_smix(64'd1) == kat_misc[1], 54, 1, 4);
      h = 64'h1234;
      for (i = 0; i < 8; i = i + 1) h = f_chain(h, 64'h0123456789ABCDEF * (i + 1));
      chk(h == kat_misc[2], 54, h, kat_misc[2]);
      d = f_rd_word(27'd77);
      chk(f_fold_rd(d, 1'b1, 1'b0) == kat_misc[3], 54, 3, 5);
      chk(f_fold_rd(d, 1'b0, 1'b1) == kat_misc[4], 54, 4, 5);
      chk(f_fold_wr(32'h10300040, d, 32'h00FF00F0, 1'b1) == kat_misc[5], 54, 5, 5);
      e = f_rd_err_req(27'h123456, 16'd0);
      chk(e[63:0] == kat_misc[6], 54, 6, 5);
      h = f_smix({8'hE2, 56'd0} ^ 64'h2222);
      chk(h == kat_misc[7], 54, 7, 5);
      for (i = 0; i < 12; i = i + 1) bm[i] = f_rd_err_beat(27'h4321, i, 12, 16'hFFFF);
      chk(bm[11:0] == kat_misc[8][11:0], 54, bm, kat_misc[8]);
    end
  endtask

  // ------------------------------------------------------------------------------------------------ phase 1: directed
  task ph_dir;
    integer r, prof;
    begin
      $display("PHASE DIR: directed requests, ideal timing with exact latency checks, then random timing");
      cfg_ideal;
      mon_strict = 1'b1;
      for (r = 0; r < 5; r = r + 1) begin
        run_scripts(1, 5'b1 << r, 1'b0, 600000);
        check_reads(5'b1 << r);
      end
      cf_wsel_robust = 1'b0;
      run_scripts(1, 5'b0, 1'b1, 600000);
      check_writes(1'b1);
      mon_strict = 1'b0;
      for (prof = 1; prof <= 3; prof = prof + 1) begin
        cfg_rand(prof);
        run_scripts(1, 5'b11111, 1'b1, 2000000);
        check_reads(5'b11111);
        check_writes(1'b1);
      end
      cfg_ideal;
      mon_strict = 1'b0;
    end
  endtask

  // ------------------------------------------------------------------------------------------------ phase 2: big random
  task ph_big;
    begin
      $display("PHASE BIG: %0d random beats per direction, reads and writes together", nbeats);
      cfg_rand(1);
      run_scripts(2, 5'b11111, 1'b1, 400000000);
      check_reads(5'b11111);
      check_writes(1'b1);
      $display("  BIG done: read beats %0d, write beats %0d, cycles %0d", acc_rd_beats[0] + acc_rd_beats[1] + acc_rd_beats[2] + acc_rd_beats[3] + acc_rd_beats[4],
               acc_wr_beats[0] + acc_wr_beats[1] + acc_wr_beats[2] + acc_wr_beats[3], cyc);
      cfg_ideal;
    end
  endtask

  // ------------------------------------------------------------------------------------------------ phase 4: error propagation
  task ph_err;
    begin
      $display("PHASE ERR: heavy error injection (read beats and write responses), heavy back-pressure");
      cfg_rand(2);
      run_scripts(4, 5'b11111, 1'b1, 100000000);
      check_reads(5'b11111);
      check_writes(1'b1);
      chk(cov_err_beats > 100, 60, cov_err_beats, 100);
      chk(cov_werr > 100, 60, cov_werr, 101);
      cfg_rand(3);
      run_scripts(4, 5'b11111, 1'b1, 100000000);
      check_reads(5'b11111);
      check_writes(1'b1);
      cfg_ideal;
    end
  endtask

  // ------------------------------------------------------------------------------------------------ phase 5: R0 absorb FIFO
  task ph_hol;
    integer t, t_oth, got0_oth, r0_total;
    reg oth_done;
    begin
      $display("PHASE HOL: 16-beat R0 requests with a 33 cycle/beat consumer must not block R1..R4 (S8)");
      cur_phase = 5;
      wait_quiet(20000);
      load_phase(5);
      acc_clear;
      cfg_ideal;
      c_lat_min = 8'd12; c_lat_max = 8'd12;
      c_rd_thr = 16'd0; c_wr_thr = 16'd0; c_store_en = 1'b1; c_win_strict = 1'b0;
      cf_rdy_mode[0] = 3;                              // R0 consumer stalled at first
      st_stall = 0; st_stall_bad = 0; cov_r0max = 0;
      start_scripts(5'b11111, 1'b1);
      r0_total = exp_mem[5];
      t = 0; t_oth = -1; got0_oth = -1;
      while (!scripts_done(5'b11111, 1'b1) && t < 400000) begin
        @(negedge clk);
        t = t + 1;
        if (t == 700) begin
          chk(acc_rd_beats[1] + acc_rd_beats[2] + acc_rd_beats[3] + acc_rd_beats[4] >= 500, 64, acc_rd_beats[1] + acc_rd_beats[2], acc_rd_beats[0]);
          chk(acc_rd_beats[0] == 0, 64, acc_rd_beats[0], 0);
          if (R0_FIFO_DEPTH > 0) chk(cov_r0max == ((R0_FIFO_DEPTH < 16) ? ((R0_FIFO_DEPTH < MAX_BEATS) ? R0_FIFO_DEPTH : MAX_BEATS) : ((MAX_BEATS < 16) ? MAX_BEATS : 16)), 64, cov_r0max, R0_FIFO_DEPTH);
          cf_rdy_mode[0] = 2; cf_rdy_ser[0] = 32;     // the byte-serial record loader: 33 cycles per beat
        end
        oth_done = 1'b1;
        for (i_g = 1; i_g < 5; i_g = i_g + 1)
          if (!(rp[i_g] > rcnt[i_g] && !a_rq_valid[i_g] && out_r[i_g] == 0 && dq_cnt(i_g) == 0)) oth_done = 1'b0;
        if (oth_done && t_oth < 0) begin t_oth = t; got0_oth = acc_rd_beats[0]; end
      end
      if (t >= 400000) err(56, 5, t);
      cf_ren = 5'd0; cf_wen = 1'b0;
      chk(t_oth > 0 && t_oth < 12000, 64, t_oth, 12000);
      // the R0 consumer needs 33 cycles per beat: R1..R4 (about 7,000 beats) can only finish first when R0 has more than ~9,000
      // cycles of work, i.e. with the contract size of the R0 requests (up to 16 beats); with a smaller R0 FIFO the R0 script is shorter
      if (r0_total * 33 > 10000) chk(got0_oth >= 0 && got0_oth < r0_total, 64, got0_oth, r0_total);
      chk(st_stall == 0, 64, st_stall, 0);
      $display("  HOL: R1..R4 finished at cycle %0d with R0 at %0d of %0d beats, return stalls %0d, R0 FIFO max %0d",
               t_oth, got0_oth, r0_total, st_stall, cov_r0max);
      wait_quiet(20000);
      check_reads(5'b11111);
      check_writes(1'b0);
      cfg_ideal;
    end
  endtask

  // ------------------------------------------------------------------------------------------------ phase 6: caps
  task ph_caps;
    integer r, n, ex, tot, fm, sumcap;
    begin
      $display("PHASE CAPS: per-requester and total outstanding limits, WR_CAP");
      cur_phase = 6;
      wait_quiet(20000);
      load_phase(5);
      acc_clear;
      cfg_ideal;
      wd_en = 1'b0;
      cf_r0_serial = 1'b0;
      cf_gap_en = 1'b0;
      c_rd_hold = 1'b1;
      c_rd_thr = 16'd0; c_wr_thr = 16'd0; c_store_en = 1'b1; c_win_strict = 1'b0;
      for (r = 0; r < 5; r = r + 1) begin
        start_scripts(5'b1 << r, 1'b0);
        wait_n(300);
        n = out_r[r];
        ex = capof(r);
        if (ex > TAG_DEPTH) ex = TAG_DEPTH;
        chk(n == ex, 62, n, ex);
        chk(o_rd_outstanding == n, 21, o_rd_outstanding, n);
        chk(o_idle !== 1'b1 || r == 0, 23, r, 0);
        cf_ren = 5'd0;
        c_rd_hold = 1'b0;
        wait_n(20);
        wait_quiet(60000);
        c_rd_hold = 1'b1;
        $display("  cap R%0d: accepted %0d outstanding requests (cap %0d, TAG_DEPTH %0d)", r, n, capof(r), TAG_DEPTH);
      end
      // all requesters together
      start_scripts(5'b11111, 1'b0);
      wait_n(600);
      tot = out_tot;
      sumcap = CAP0 + CAP1 + CAP2 + CAP3 + CAP4;
      chk(tot == ((sumcap < TAG_DEPTH) ? sumcap : TAG_DEPTH), 62, tot, TAG_DEPTH);
      fm = (TAG_DEPTH - 1) / 5;
      for (r = 1; r < 5; r = r + 1) begin
        ex = capof(r);
        if (ex > fm) ex = fm;
        chk(out_r[r] >= ex, 69, out_r[r], ex);
      end
      $display("  caps together: total %0d  R0..R4 = %0d %0d %0d %0d %0d", tot, out_r[0], out_r[1], out_r[2], out_r[3], out_r[4]);
      cf_ren = 5'd0;
      c_rd_hold = 1'b0;
      wait_n(20);
      wait_quiet(100000);
      // master request port stalled for a long time while all requesters keep requesting: grants stop after the request slice
      // is full (back-pressure is not a fault), nothing is lost or reordered afterwards (the scoreboard checks every beat)
      cfg_ideal;
      cf_gap_en = 1'b0;
      cf_r0_serial = 1'b1;
      c_req_p = 9'd0;
      load_phase(5);
      start_scripts(5'b11111, 1'b0);
      wait_n(200);
      n = p_grant - p_fwd;
      $display("  request stall: %0d requests granted but not yet forwarded while mem_rd_req_ready stayed low (slice depth)", n);
      chk(n >= 1 && n <= 4, 62, n, 4);
      chk(o_fault !== 1'b1, 78, 0, 1);
      c_req_p = 9'd256;
      wait_n(300);
      cf_ren = 5'd0;
      wait_quiet(100000);
      // master write port stalled
      cf_gap_en = 1'b0;
      c_wr_p = 9'd0;
      start_scripts(5'b0, 1'b1);
      wait_n(200);
      n = wqb_wp - wqb_rp;
      $display("  write stall: %0d write beats accepted but not yet at the master while mem_wr_ready stayed low", n);
      chk(n >= 1 && n <= 4, 62, n, 5);
      c_wr_p = 9'd256;
      wait_n(100);
      cf_wen = 1'b0;
      wait_quiet(100000);
      // write cap
      cfg_ideal;
      cf_gap_en = 1'b0;
      c_wr_hold = 1'b1;
      start_scripts(5'b0, 1'b1);
      wait_n(400);
      chk(wr_out == WR_CAP, 62, wr_out, WR_CAP);
      chk(o_wr_outstanding == WR_CAP, 22, o_wr_outstanding, WR_CAP);
      cf_wen = 1'b0;
      c_wr_hold = 1'b0;
      wait_n(10);
      wait_quiet(100000);
      $display("  write cap: %0d outstanding write requests accepted (WR_CAP %0d)", WR_CAP, WR_CAP);
      wd_en = 1'b1;
      cf_gap_en = 1'b1;
      cf_r0_serial = 1'b1;
      cfg_ideal;
    end
  endtask

  // ------------------------------------------------------------------------------------------------ phase 7: throughput
  task thr_run(input [4:0] rmask, input wmask, input integer min_beats_pm, input integer latmax);
    integer t0, b0, w0, t1, tt, bb;
    begin
      cfg_ideal;
      c_lat_min = latmax[7:0]; c_lat_max = latmax[7:0]; c_done_min = latmax[7:0]; c_done_max = latmax[7:0];
      cf_gap_en = 1'b0;
      load_phase(5);
      acc_clear;
      c_store_en = 1'b1; c_rd_thr = 16'd0; c_wr_thr = 16'd0; c_win_strict = 1'b0;
      start_scripts(rmask, wmask);
      wait_n(80);
      t0 = cyc;
      b0 = acc_rd_beats[0] + acc_rd_beats[1] + acc_rd_beats[2] + acc_rd_beats[3] + acc_rd_beats[4];
      w0 = acc_wr_beats[0] + acc_wr_beats[1] + acc_wr_beats[2] + acc_wr_beats[3];
      wait_n(1000);
      tt = cyc - t0;
      bb = acc_rd_beats[0] + acc_rd_beats[1] + acc_rd_beats[2] + acc_rd_beats[3] + acc_rd_beats[4] - b0 +
           acc_wr_beats[0] + acc_wr_beats[1] + acc_wr_beats[2] + acc_wr_beats[3] - w0;
      chk(bb * 1000 >= min_beats_pm * tt, 63, bb, tt);
      $display("  throughput: %0d beats in %0d cycles (read mask %b write %b latency %0d)", bb, tt, rmask, wmask, latmax);
      cf_ren = 5'd0; cf_wen = 1'b0;
      wait_quiet(100000);
      cfg_ideal;
    end
  endtask

  task ph_thr;
    begin
      $display("PHASE THR: sustained 1 beat/cycle with 12 cycle memory latency (S2.3 latency need)");
      cur_phase = 7;
      wait_quiet(20000);
      thr_run(5'b00100, 1'b0, 950, 12);      // R2: single/dual-beat source requests
      thr_run(5'b00010, 1'b0, 950, 12);      // R1: 8-beat weight requests
      thr_run(5'b00000, 1'b1, 950, 12);      // W0: single-beat tensor writes
      thr_run(5'b00110, 1'b1, 1900, 12);     // R1+R2 and the write port together: 2 beats/cycle (one read + one write)
      cfg_ideal;
    end
  endtask

  // ------------------------------------------------------------------------------------------------ dp_reset checker
  parameter integer DPR_MAX = 200000;
  reg  [7:0] dpr_stim [0:DPR_MAX];
  reg  [7:0] dpr_exp  [0:DPR_MAX];
  reg        dpr_rst_n_in = 1'b0, dpr_soft = 1'b0, dpr_run = 1'b0, dpr_done = 1'b0;
  integer    dpr_t = 0, dpr_n = 0, dpr_lowrun = 0, dpr_checks = 0;
  wire       dpr_dp_rst_n, dpr_dp_rst, dpr_dp_rst_busy;
  reg        dpr_p_low = 1'b1;
  // mutation layer of the dp_reset outputs (+MUT=30..33 must make the run fail)
  reg        mxd_short = 1'b0, mxd_flip = 1'b0, mxd_busy0 = 1'b0, mxd_stuck = 1'b0;
  integer    dpr_run_len = 0;
  wire       dpr_o_rst_n = dpr_dp_rst_n | mxd_short | mxd_stuck;
  wire       dpr_o_rst = dpr_dp_rst ^ mxd_flip;
  wire       dpr_o_busy = dpr_dp_rst_busy & ~mxd_busy0;

  `DPR_MOD #(.STRETCH(DPR_STRETCH)) u_dpr (
    .clk(clk), .rst_n(dpr_rst_n_in), .soft_reset(dpr_soft),
    .dp_rst_n(dpr_dp_rst_n), .dp_rst(dpr_dp_rst), .dp_rst_busy(dpr_dp_rst_busy)
  );

  reg [31:0] cfg_mem [0:5];
  task dpr_load;
    string fn;
    begin
      fn = $sformatf("%0s/cfg.hex", vecdir); chk_file(fn); $readmemh(fn, cfg_mem, 0);
      dpr_n = cfg_mem[5];
      chk(cfg_mem[0] == 32'hD0C0FFEE && cfg_mem[1] == MAX_BEATS && cfg_mem[2] == R0_FIFO_DEPTH && dpr_n >= 2000 && dpr_n < DPR_MAX, 55, cfg_mem[1], cfg_mem[2]);
      fn = $sformatf("%0s/dpr_stim.hex", vecdir); chk_file(fn); $readmemh(fn, dpr_stim, 0);
      fn = $sformatf("%0s/dpr_exp.hex", vecdir); chk_file(fn); $readmemh(fn, dpr_exp, 0);
      chk(dpr_stim[dpr_n - 1] !== 8'bx && dpr_exp[dpr_n - 1] !== 8'bx, 55, dpr_n, 3);
    end
  endtask

  always @(posedge clk) begin : dpr_chk
    reg [7:0] e;
    reg lowv;
    if (dpr_run) begin
      // outputs of cycle dpr_t (entries are shifted by one: entry 0 of the files holds the length)
      if (dpr_t >= 1) begin
        e = dpr_exp[dpr_t];
        lowv = (dpr_o_rst_n === 1'b0);
        dpr_checks = dpr_checks + 1;
        n_chk = n_chk + 1;
        if ((^{dpr_o_rst_n, dpr_o_rst, dpr_o_busy}) === 1'bx) err(76, dpr_t, 0);
        if (dpr_o_rst !== ~dpr_o_rst_n) err(70, dpr_t, 0);
        if (e[1] && dpr_o_rst_n !== 1'b0) err(71, dpr_t, 0);
        if (e[2] && dpr_o_rst_n !== 1'b1) err(72, dpr_t, 0);
        if (e[0] != lowv) err(73, dpr_t, e[0]);
        if (dpr_o_busy !== e[3]) err(74, dpr_t, e[3]);
        if ((dpr_stim[dpr_t][1] || !dpr_o_rst_n) && dpr_o_busy !== 1'b1) err(74, dpr_t, 99);
        dpr_run_len = (dpr_dp_rst_n === 1'b0) ? dpr_run_len + 1 : 0;
        // width of every completed low run (the power-up run is longer by construction)
        if (lowv) dpr_lowrun = dpr_lowrun + 1;
        else begin
          if (dpr_p_low && dpr_lowrun > 0) begin
            n_chk = n_chk + 1;
            if (dpr_lowrun < DPR_STRETCH) err(75, dpr_lowrun, dpr_t);
          end
          dpr_lowrun = 0;
        end
        dpr_p_low = lowv;
      end
      dpr_t = dpr_t + 1;
      if (dpr_t < dpr_n) begin
        dpr_rst_n_in <= dpr_stim[dpr_t][0];
        dpr_soft <= dpr_stim[dpr_t][1];
      end else begin
        dpr_rst_n_in <= 1'b1;
        dpr_soft <= 1'b0;
        dpr_run = 1'b0;
        dpr_done = 1'b1;
      end
    end
  end

