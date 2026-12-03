// p10_dm_tb_main.vh - verdict and main sequence of tb_p10_ddr_mux (included last, inside the module body).

  task cov_goal(input cond, input integer id);
    begin
      n_chk = n_chk + 1;
      if (cond !== 1'b1) begin
        $display("TB_P10_DDR_MUX: coverage goal %0d not reached", id);
        err(60, id, 0);
      end
    end
  endtask

  task final_verdict;
    integer r;
    begin
      cur_phase = 99;
      chk(dpr_done, 55, dpr_t, dpr_n);
      chk(dpr_checks > 1000, 60, dpr_checks, 0);
      if (phase_mask & 32'h0100) cov_goal(cov_reset_mid > 5, 1);
      if (phase_mask & 32'h0080) begin
        cov_goal(cov_abort >= 100, 2);
        cov_goal(cov_abort_rd > 20, 3);
        cov_goal(cov_abort_r0 > 0 || R0_FIFO_DEPTH == 0, 4);
        cov_goal(cov_abort_cut > 5 && cov_term > 5, 5);
        cov_goal(cov_abort_wout > 20, 6);
        cov_goal(cov_abort_level > 5, 7);
        cov_goal(cov_abort_idle > 0, 8);
        cov_goal(cov_abort_retrig > 0, 9);
      end
      if (phase_mask & 32'h0040) cov_goal(cov_fault_rise >= 10, 10);
      if (phase_mask & 32'h0200) cov_goal(cov_probe > 500, 11);
      if (phase_mask & 32'h0010) cov_goal(cov_err_beats > 100 && cov_werr > 100, 12);
      $display("  fairness: largest number of grants a continuously eligible requester waited = %0d (round robin bound 4)", cov_fair_max);
      if (phase_mask & 32'h0004) begin
        for (r = 1; r < 5; r = r + 1) cov_goal(cov_cap_hit[r] > 0 || capof(r) >= TAG_DEPTH, 13 + r);   // the effective limit is min(cap, TAG_DEPTH)
        cov_goal(cov_tag_full > 0 && cov_wcap_full > 0, 18);
      end
      $display("  statistics: grants %0d deliveries %0d master write beats %0d completions %0d  stalls %0d (unjustified %0d)",
               n_grants, n_deliv, n_mw, n_done, st_stall, st_stall_bad);
      $display("  coverage: cap hits R0..R4 = %0d %0d %0d %0d %0d  tag_full %0d  wr_cap_full %0d  decoy beats %0d  probes %0d  resets %0d",
               cov_cap_hit[0], cov_cap_hit[1], cov_cap_hit[2], cov_cap_hit[3], cov_cap_hit[4], cov_tag_full, cov_wcap_full, cov_decoy, cov_probe, cov_reset_mid);
      $display("  coverage: aborts %0d (rd out %0d, R0 fifo %0d, write cut %0d, wr out %0d, idle %0d, level %0d, retrig %0d) termination beats %0d",
               cov_abort, cov_abort_rd, cov_abort_r0, cov_abort_cut, cov_abort_wout, cov_abort_idle, cov_abort_level, cov_abort_retrig, cov_term);
      $display("  coverage: err beats %0d, write errors %0d, illegal requests %0d, stray beats %0d, fault rises %0d, dp checks %0d",
               cov_err_beats, cov_werr, cov_illegal, cov_stray, cov_fault_rise, dpr_checks);
      $display("  latency rd R1 [1..7+]: %0d %0d %0d %0d %0d %0d %0d  R0: %0d %0d %0d %0d %0d %0d %0d", lat_rd[9], lat_rd[10], lat_rd[11], lat_rd[12], lat_rd[13],
               lat_rd[14], lat_rd[15], lat_rd[1], lat_rd[2], lat_rd[3], lat_rd[4], lat_rd[5], lat_rd[6], lat_rd[7]);
      $display("  latency master-request [0..3]: %0d %0d %0d %0d  write path [0..3]: %0d %0d %0d %0d  done [0..3]: %0d %0d %0d %0d",
               lat_mrq[0], lat_mrq[1], lat_mrq[2], lat_mrq[3], lat_wr[0], lat_wr[1], lat_wr[2], lat_wr[3],
               lat_done[0], lat_done[1], lat_done[2], lat_done[3]);
      if (n_err == 0) begin
        $display("TB_P10_DDR_MUX: PASS checks=%0d errors=0", n_chk);
        $finish;
      end else begin
        $display("TB_P10_DDR_MUX: FAIL checks=%0d errors=%0d", n_chk, n_err);
        $fatal(1, "TB_P10_DDR_MUX failed");
      end
    end
  endtask

  initial begin : plusargs_and_dpr
    integer v;
    if (!$value$plusargs("VECDIR=%s", vecdir)) begin
      $display("TB_P10_DDR_MUX: FAIL checks=0 errors=1 (missing +VECDIR)");
      $fatal(1, "missing +VECDIR");
    end
    if ($value$plusargs("NBEATS=%d", v)) nbeats = v;
    if ($value$plusargs("SEED=%d", v)) seed_arg = v;
    if ($value$plusargs("MAXERR=%d", v)) max_err = v;
    if ($value$plusargs("PHASES=%h", v)) phase_mask = v;
    if ($value$plusargs("MUT=%d", v)) mut_id = v;
    if ($value$plusargs("MUTN=%d", v)) mut_n = v;
    if ($test$plusargs("NOPROBE")) no_probe = 1'b1;
    if ($test$plusargs("NOAUTH")) auth_off = 1'b1;
    if ($test$plusargs("VERBOSE")) verbose = 1;
    dpr_load;
    dpr_rst_n_in = dpr_stim[0][0];
    dpr_soft = dpr_stim[0][1];
    c_seed = {32'd0, seed_arg[31:0]} ^ 64'h5DEECE66D;
    dpr_run = 1'b1;
  end

  // global watchdog: a hung simulation must end with a FAIL verdict, never silently
  initial begin : sim_watchdog
    #4000000000;
    $display("TB_P10_DDR_MUX: FAIL checks=%0d errors=%0d (simulation time limit reached in phase %0d)", n_chk, n_err + 1, cur_phase);
    $fatal(1, "TB_P10_DDR_MUX watchdog");
  end

  initial begin : main
    integer nab;
    #1;
    rst_n = 1'b0;
    wait_n(6);
    rst_n = 1'b1;
    wait_n(4);
    run_kat;
    // the generator wrote cfg.hex with its NBEATS: the testbench must run with the same value (the expectations depend on it)
    chk(cfg_mem[4] == nbeats, 55, cfg_mem[4], nbeats);
    nab = (nbeats >= 1000000) ? 600 : 200;
    if (phase_mask & 32'h001) ph_dir;
    if ((phase_mask & 32'h002) && R0_FIFO_DEPTH > 0) ph_hol;
    if (phase_mask & 32'h004) ph_caps;
    if ((phase_mask & 32'h008) && TAG_DEPTH >= 24 && CAP2 >= 16 && CAP1 >= 4 && WR_CAP >= 16) ph_thr;
    if (phase_mask & 32'h010) ph_err;
    if (phase_mask & 32'h040) ph_fault;
    if (phase_mask & 32'h080) ph_abort(nab);
    if (phase_mask & 32'h100) ph_reset(nab / 5);
    if (phase_mask & 32'h200) ph_probe(nab * 100);
    if (phase_mask & 32'h400) ph_xdrive(nab * 50);
    if ((phase_mask & 32'h800) && R0_FIFO_DEPTH > 0) ph_r0adv;
    if ((phase_mask & 32'h1000) && R0_FIFO_DEPTH > 0) ph_real;
    if (phase_mask & 32'h020) ph_big;
    wait_n(10);
    while (!dpr_done) wait_n(100);
    final_verdict;
  end
