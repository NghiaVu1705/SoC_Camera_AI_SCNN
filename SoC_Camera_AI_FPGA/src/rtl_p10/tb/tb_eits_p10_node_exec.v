`timescale 1ns/1ps
// tb_eits_p10_node_exec - author smoke / acceptance TB of eits_p10_node_exec (RTL Plan P12-05, Verification Plan
// VM-16, contract S3.3 test plan (a)-(g), S8 acceptance).
//
// Environment: the REAL eits_p10_sequencer (prog_store + CSR: dispatch handshake with layer_mismatch gating,
// scoreboard, watchdog, FAULT_INFO, IRQ), the REAL eits_p10_dp_reset, the REAL reduced parent eits_p10_conv_parent
// and the REAL canonical eits_output_store (vendor BSRAM model) driven by behavioural stand-ins of the blocks the
// other lanes write: record loader, weight loader, source loader, tensor writer, tile controller (it consumes the
// parent's plan stream, writes the store through the real write port), non-conv executors
// (tb_eits_p10_nx_stub_*.v, written from the contract ports).  disp_next / disp_dep_a / disp_dep_b / perf_* (CSR
// additions of S1.4) are wired to the real sequencer: its dispatch fields are compared with the program image and
// PERF_IDX / PERF_DATA are read back through the APB after every job.
//
// Vectors (+VECDIR=<dir>, made by run_node_exec_tb.sh / tools/node_exec_vectors.py): desc.hex, param.hex,
// stage.hex256, exp_*.hex (record bundle sections), nx_*.hex (expected patched commands in issue order).
// Scenarios (+SCEN=a,b,c ; default all): smoke handshake prefetch order realrl random faults pending init resets full
// Verdict line: 'TB_P10_NODE_EXEC: PASS checks=N errors=0' / 'TB_P10_NODE_EXEC: FAIL ...' ($fatal on failure).
module tb_eits_p10_node_exec;
    // ------------------------------------------------------------------------------------------ clock / reset
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg  rst_n = 1'b0;
    wire dp_rst_n, dp_rst, dp_rst_busy;
    reg  tb_rst_inj = 1'b0;
    wire dp_rst_n_eff = dp_rst_n & ~tb_rst_inj;
    reg  seen_rst = 1'b0;                      // the first datapath reset has been applied (2-state simulators start random)
    always @(posedge clk) if (dp_rst_n_eff === 1'b0) seen_rst <= 1'b1;
    wire rok = seen_rst && (dp_rst_n_eff === 1'b1);
    GSR GSR (.GSRI(1'b1));

    integer checks = 0;
    integer errors = 0;
    integer shown  = 0;
    task check;
        input cond;
        input [1023:0] msg;
        begin
            checks = checks + 1;
            if (cond !== 1'b1) begin
                errors = errors + 1;
                if (shown < 40) begin
                    shown = shown + 1;
                    $display("FAIL: %0s at t=%0t", msg, $time);
                end
            end
        end
    endtask

    integer cyc = 0;
    integer prog_cnt = 0;
    integer lif_done_m [0:3];
    integer lm;
    reg     dbg_info = 1'b0;
    initial if ($test$plusargs("DBG")) dbg_info = 1'b1;
    integer cur_node;
    integer cmd_in_node, tw_seq, sl_seq, pf_seq, rel_seq, unit_done_cnt, free_cnt, os_seq;
    integer node_cmds_total, node_start_cyc, ndone_cnt;
    always @(posedge clk) cyc <= cyc + 1;

    // ------------------------------------------------------------------------------------------ vectors
    string vecdir;
    reg [127:0]  desc_mem  [0:83];
    reg [127:0]  param_mem [0:83];
    reg [3311:0] x_cmd   [0:3938];
    reg [2548:0] x_proof [0:3938];
    reg [127:0]  x_info  [0:3938];
    reg [63:0]   nodetab [0:83];
    reg [3311:0] x_mask  [0:0];
    reg [3311:0] exp_cmd_n [0:83];
    reg [255:0]  exp_meta_n [0:83];
    reg [839:0]  exp_frame_n [0:83];
    reg [9:0]    exp_page [0:83];
    initial begin
        if (!$value$plusargs("VECDIR=%s", vecdir)) begin
            $display("TB_P10_NODE_EXEC: FAIL missing +VECDIR");
            $fatal(1, "TB_P10_NODE_EXEC: FAIL missing +VECDIR");
        end
        $readmemh({vecdir, "/desc.hex"},     desc_mem);
        $readmemh({vecdir, "/param.hex"},    param_mem);
        $readmemh({vecdir, "/nx_cmd.hex"},   x_cmd);
        $readmemh({vecdir, "/nx_proof.hex"}, x_proof);
        $readmemh({vecdir, "/nx_info.hex"},  x_info);
        $readmemh({vecdir, "/nx_node.hex"},  nodetab);
        $readmemh({vecdir, "/nx_mask.hex"},  x_mask);
        $readmemh({vecdir, "/exp_cmd.hex"},  exp_cmd_n);
        $readmemh({vecdir, "/exp_meta.hex"}, exp_meta_n);
        $readmemh({vecdir, "/exp_frame.hex"}, exp_frame_n);
        if ((^desc_mem[83] === 1'bx) || (^param_mem[83] === 1'bx) || (^x_cmd[3938] === 1'bx) ||
            (^x_proof[3938] === 1'bx) || (^x_info[3938] === 1'bx) || (^nodetab[83] === 1'bx) ||
            (^x_mask[0] === 1'bx) || (^exp_cmd_n[83] === 1'bx)) begin
            $display("TB_P10_NODE_EXEC: FAIL vector files missing or short in %0s", vecdir);
            $fatal(1, "TB_P10_NODE_EXEC: FAIL vector files");
        end
    end
    // program-image helpers (descriptor 128 b, ICD D.1; parameter words)
    function [7:0] dsc_op;    input integer n; begin dsc_op = {4'd0, desc_mem[n][111:108]}; end endfunction
    function       n_conv;    input integer n; reg [3:0] o; begin o = desc_mem[n][111:108]; n_conv = (o == 4'd0) || (o == 4'd5) || (o == 4'd6); end endfunction
    function [7:0] dsc_next;  input integer n; begin dsc_next = desc_mem[n][15:8]; end endfunction
    function [7:0] dsc_depa;  input integer n; begin dsc_depa = desc_mem[n][93:86]; end endfunction
    function [7:0] dsc_depb;  input integer n; begin dsc_depb = desc_mem[n][85:78]; end endfunction
    function [31:0] prm_w;    input integer n; input integer i; begin prm_w = param_mem[n] >> (32 * i); end endfunction
    function integer nt_base; input integer n; begin nt_base = nodetab[n][15:0]; end endfunction
    function integer nt_n;    input integer n; begin nt_n = nodetab[n][31:16]; end endfunction
    function integer nt_units; input integer n; begin nt_units = nodetab[n][47:32]; end endfunction
    function integer nt_kind; input integer n; begin nt_kind = nodetab[n][55:48]; end endfunction
    function integer nt_g;    input integer n; begin nt_g = nodetab[n][63:56]; end endfunction
    function [31:0] heap_of;  input [9:0] page; begin heap_of = 32'h1000_0000 + {10'd0, page, 12'd0}; end endfunction
    integer ii;
    initial begin
        #1;
        for (ii = 0; ii < 84; ii = ii + 1) exp_page[ii] = prm_w(ii, 3) >> 22;
    end

    // ------------------------------------------------------------------------------------------ sequencer
    reg         psel, penable, pwrite;
    reg  [11:0] paddr;
    reg  [31:0] pwdata;
    wire [31:0] prdata;
    wire        pready, pslverr;
    reg         host_valid, host_is_param;
    reg  [6:0]  host_index;
    reg  [127:0] host_wdata;
    wire [83:0] desc_written, param_written;
    wire        param_all_valid;
    wire        seq_disp_valid;
    wire [7:0]  seq_disp_node, seq_disp_layer, seq_disp_flags, seq_disp_c, seq_disp_param_idx;
    wire [3:0]  seq_disp_op, seq_disp_profile;
    wire        seq_src_a, seq_dst_a, seq_src_b_a;
    wire [9:0]  seq_disp_h, seq_disp_w, seq_disp_tile_count;
    wire [6:0]  seq_disp_k;
    wire [4:0]  seq_disp_g;
    wire [31:0] seq_pw0, seq_pw1, seq_pw2, seq_pw3;
    wire        nx_node_done, nx_node_fault, nx_engine_progress, nx_output_retired;
    wire [7:0]  nx_node_fault_code;
    wire        seq_wload_req;
    wire [7:0]  seq_wload_layer, seq_wload_pidx;
    wire [9:0]  seq_wload_rb, seq_wload_rows;
    wire        seq_weight_valid;
    wire        owner_req, owner_active;
    wire        irq, irq_done, irq_fault, irq_watchdog;
    wire [7:0]  plic_irq;
    wire [14:0] fault_info;
    wire [7:0]  seq_cur_node;
    wire [83:0] score_done, score_busy, score_fault;
    wire [31:0] owner_status, prog_base, param_base;
    wire [7:0]  prog_count, param_count;
    wire        seq_busy;
    wire        job_start, ctrl_soft_reset;
    wire [7:0]  job_start_node;
    wire [1:0]  job_model;
    wire [15:0] job_frame_id;
    wire [11:0] job_wrow_base;
    wire [19:0] job_wparam_base;
    wire [31:0] job_id;
    wire [12:0] disp_wrow_abs;
    wire [20:0] disp_wparam_off;
    wire        quiescent;
    wire        disp_ready;
    reg         jstart_mask;
    reg         jstart_ovr_en;
    reg  [7:0]  jstart_ovr;
    reg  [5:0]  echo_delay;
    wire        dut_wload_done;
    reg  [63:0] echo_sr;
    always @(posedge clk) echo_sr <= {echo_sr[62:0], dut_wload_done};
    wire        seq_wload_done = (echo_delay == 6'd0) ? dut_wload_done : echo_sr[echo_delay - 6'd1];
    wire        rl_beat;
    wire        seq_progress = nx_engine_progress | rl_beat;
    // CSR additions of S1.4, taken from the REAL sequencer: dispatch dependencies / next node, watchdog limit, and the
    // per-node cycle report of node_exec (perf_*) that the CSR stores for PERF_IDX / PERF_DATA
    wire [7:0]  disp_dep_a, disp_dep_b, disp_next;
    wire [31:0] seq_wd_limit;
    wire        perf_valid;
    wire [7:0]  perf_node;
    wire [31:0] perf_cycles;

    eits_p10_sequencer #(.CLK_MHZ(50)) u_seq (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .host_valid(host_valid), .host_is_param(host_is_param), .host_index(host_index), .host_wdata(host_wdata),
        .desc_written(desc_written), .param_written(param_written), .param_all_valid(param_all_valid),
        .disp_valid(seq_disp_valid), .disp_ready(disp_ready),
        .disp_node(seq_disp_node), .disp_layer(seq_disp_layer), .disp_op(seq_disp_op),
        .disp_profile(seq_disp_profile), .disp_flags(seq_disp_flags),
        .disp_src_arena(seq_src_a), .disp_dst_arena(seq_dst_a), .disp_src_b_arena(seq_src_b_a),
        .disp_c(seq_disp_c), .disp_h(seq_disp_h), .disp_w(seq_disp_w), .disp_k(seq_disp_k), .disp_g(seq_disp_g),
        .disp_tile_count(seq_disp_tile_count), .disp_param_idx(seq_disp_param_idx),
        .disp_param_w0(seq_pw0), .disp_param_w1(seq_pw1), .disp_param_w2(seq_pw2), .disp_param_w3(seq_pw3),
        .node_done(nx_node_done), .node_fault(nx_node_fault), .ext_fault_code(nx_node_fault_code),
        .engine_progress(seq_progress),
        .wload_req(seq_wload_req), .wload_layer(seq_wload_layer), .wload_param_idx(seq_wload_pidx),
        .wload_row_base(seq_wload_rb), .wload_rows(seq_wload_rows), .wload_done(seq_wload_done),
        .wload_error(1'b0), .weight_valid(seq_weight_valid),
        .output_retired(nx_output_retired),
        .owner_grant(1'b1), .quiescent(quiescent), .owner_req(owner_req), .owner_active(owner_active),
        .dma_owner(1'b0), .output_pending(1'b0), .dma_status(32'd0), .dma_done(1'b0), .dma_error(1'b0),
        .cam_frame(1'b0), .vid_shell(1'b0), .spool_event(1'b0),
        .irq(irq), .irq_done(irq_done), .irq_fault(irq_fault), .irq_watchdog(irq_watchdog), .plic_irq(plic_irq),
        .fault_info(fault_info), .cur_node(seq_cur_node), .score_done(score_done), .score_busy(score_busy),
        .score_fault(score_fault), .owner_status(owner_status), .prog_base(prog_base), .param_base(param_base),
        .prog_count(prog_count), .param_count(param_count), .busy(seq_busy),
        .job_start(job_start), .job_start_node(job_start_node), .job_model(job_model),
        .job_frame_id(job_frame_id), .job_wrow_base(job_wrow_base), .job_wparam_base(job_wparam_base),
        .job_id(job_id), .disp_wrow_abs(disp_wrow_abs), .disp_wparam_off(disp_wparam_off),
        .ctrl_soft_reset(ctrl_soft_reset),
        .disp_dep_a(disp_dep_a), .disp_dep_b(disp_dep_b), .disp_next(disp_next), .wd_limit(seq_wd_limit),
        .perf_valid(perf_valid), .perf_node(perf_node), .perf_cycles(perf_cycles)
    );
    eits_p10_dp_reset #(.STRETCH(8)) u_dpr (
        .clk(clk), .rst_n(rst_n), .soft_reset(ctrl_soft_reset), .dp_rst_n(dp_rst_n), .dp_rst(dp_rst),
        .dp_rst_busy(dp_rst_busy)
    );

    // the descriptor image decode that the real sequencer outputs are compared with + dispatch field overrides for
    // the negative tests
    wire [7:0] img_dep_a = (seq_disp_node < 8'd84) ? desc_mem[seq_disp_node][93:86] : 8'hFF;
    wire [7:0] img_dep_b = (seq_disp_node < 8'd84) ? desc_mem[seq_disp_node][85:78] : 8'hFF;
    wire [7:0] img_next  = (seq_disp_node < 8'd84) ? desc_mem[seq_disp_node][15:8]  : 8'hFF;
    reg  [3:0] ovr_mode;
    reg  [7:0] ovr_node;
    wire       ovr_hit = (ovr_mode != 4'd0) && (seq_disp_node == ovr_node);
    wire [6:0]  disp_k          = (ovr_hit && ovr_mode == 4'd1) ? seq_disp_k + 7'd1 : seq_disp_k;
    wire [4:0]  disp_g          = (ovr_hit && ovr_mode == 4'd2) ? seq_disp_g + 5'd1 : seq_disp_g;
    wire [9:0]  disp_tile_count = (ovr_hit && ovr_mode == 4'd3) ? seq_disp_tile_count + 10'd1 : seq_disp_tile_count;
    wire [31:0] disp_param_w2   = (ovr_hit && ovr_mode == 4'd4) ? seq_pw2 + 32'h0000_0400 : seq_pw2;
    wire [9:0]  disp_h          = (ovr_hit && ovr_mode == 4'd5) ? seq_disp_h + 10'd1 : seq_disp_h;
    wire [9:0]  disp_w          = (ovr_hit && ovr_mode == 4'd6) ? seq_disp_w + 10'd1 : seq_disp_w;
    wire [31:0] disp_param_w0   = (ovr_hit && ovr_mode == 4'd7) ? ((seq_pw0 & 32'hFFFF_F0FF) | 32'h0000_0300) : seq_pw0;
    wire [3:0]  disp_profile    = (ovr_hit && ovr_mode == 4'd8) ? 4'd5 : seq_disp_profile;

    // ------------------------------------------------------------------------------------------ DUT
    wire        rl_req_valid, rl_req_ready, rl_bundle_valid, rl_bundle_ready;
    wire [7:0]  rl_req_node, rl_req_layer;
    wire [3311:0] rl_cmd;
    wire [334:0] rl_desc;
    wire [7:0]  rl_node, rl_meta_layer, rl_op;
    wire [839:0] rl_frame;
    wire        rl_fault;
    wire [3:0]  rl_error_kind;
    // record loader: behavioural stand-in (rls_*) or the REAL eits_p10_record_loader behind a DDR model (rlr_*)
    reg         rl_sel = 1'b0;                 // 0 stand-in, 1 real loader (scenario realrl)
    wire        rls_req_ready, rls_bundle_valid, rls_fault;
    wire [3311:0] rls_cmd;
    wire [334:0] rls_desc;
    wire [7:0]  rls_node, rls_meta_layer, rls_op, rls_flags;
    wire [839:0] rls_frame;
    wire [3:0]  rls_kind;
    wire        rlr_req_ready, rlr_bundle_valid, rlr_fault;
    wire [3311:0] rlr_cmd;
    wire [334:0] rlr_desc;
    wire [7:0]  rlr_node, rlr_meta_layer, rlr_op;
    wire [839:0] rlr_frame;
    wire [3:0]  rlr_kind;
    wire        rls_beat, ddr_beat;
    assign rl_req_ready     = rl_sel ? rlr_req_ready     : rls_req_ready;
    assign rl_bundle_valid  = rl_sel ? rlr_bundle_valid  : rls_bundle_valid;
    assign rl_cmd           = rl_sel ? rlr_cmd           : rls_cmd;
    assign rl_desc          = rl_sel ? rlr_desc          : rls_desc;
    assign rl_node          = rl_sel ? rlr_node          : rls_node;
    assign rl_meta_layer    = rl_sel ? rlr_meta_layer    : rls_meta_layer;
    assign rl_op            = rl_sel ? rlr_op            : rls_op;
    assign rl_frame         = rl_sel ? rlr_frame         : rls_frame;
    assign rl_fault         = rl_sel ? rlr_fault         : rls_fault;
    assign rl_error_kind    = rl_sel ? rlr_kind          : rls_kind;
    assign rl_beat          = rl_sel ? ddr_beat          : rls_beat;
    wire        par_setup_valid, par_proof_valid, par_setup_ready, par_release_valid, par_release_ready, par_fault;
    wire [3311:0] par_setup_command;
    wire [11:0] par_plane_words;
    wire        wl_req_valid, wl_req_ready, wl_done_valid, wl_done_ready, wl_done_error, wl_fault, wl_progress;
    wire [1:0]  wl_req_op;
    wire [11:0] wl_req_row0;
    wire [9:0]  wl_req_rows;
    wire [31:0] wl_req_owner, wl_req_layer, wl_req_paddr;
    wire [743:0] wl_pf_data;
    wire [7:0]  wl_fault_code;
    wire        sl_req_valid, sl_req_ready, sl_pool, sl_done_valid, sl_done_ready, sl_init_done, sl_fault, sl_progress;
    wire [2:0]  sl_layout;
    wire [63:0] sl_gen;
    wire [31:0] sl_src_base;
    wire [9:0]  sl_in_h, sl_in_w;
    wire [7:0]  sl_cbase, sl_nchan, sl_fault_code;
    wire [5:0]  sl_hp, sl_wp;
    wire [15:0] sl_oy, sl_ox;
    wire [1:0]  sl_pool_free_pulse;
    // pending-fault runs: the ready of one request channel is held low for good (bit 0 wl, 1 sl, 2 tw, 3 rl, 4 os
    // store control: the store does not see the request), so a request of that channel can only leave through the
    // fault drop of node_exec
    reg [4:0]  fp_hold;
    initial fp_hold = 5'd0;
    wire        os_ctl_valid, os_ctl_ready, os_ctl_backend_done, os_ctl_rsp_valid, os_ctl_rsp_ready;
    wire        os_ctl_ready_st;                       // ready of the store; the DUT sees it unless the os channel is held
    assign      os_ctl_ready = os_ctl_ready_st && !fp_hold[4];
    wire [2:0]  os_ctl_op, os_ctl_rsp_op;
    wire [1:0]  os_ctl_target, os_owner_bank_phase, os_write_target;
    wire [334:0] os_ctl_descriptor;
    wire [31:0] os_ctl_descriptor_tag, os_ctl_backend_useful_bytes, os_id_corr;
    wire [15:0] os_owner_region_phases;
    wire [63:0] os_id_lease, os_id_job;
    wire        tw_req_valid, tw_req_ready, tw_fmt, tw_region, tw_done_valid, tw_done_ready, tw_done_error, tw_fault, tw_progress;
    wire [8:0]  tw_pixels;
    wire [3:0]  tw_th, tw_group;
    wire [4:0]  tw_tw;
    wire [15:0] tw_ty, tw_tx, tw_H, tw_W, tw_frame_id;
    wire [7:0]  tw_C, tw_node, tw_hflags, tw_fault_code;
    wire [11:0] tw_lane_mask;
    wire [31:0] tw_dst_base, tw_claim_tag, tw_drain_tag_base, tw_id_corr, tw_done_useful_bytes;
    wire [63:0] tw_id_lease, tw_id_job;
    wire [1:0]  tw_model;
    wire [1:0]  exec_sel, wr_sel;
    wire        nc_start, nc_busy, nc_done_valid, nc_done_ready, nc_fault, nc_progress, nc_state_valid;
    wire [7:0]  nc_node, nc_flags, nc_c, nc_cin, nc_fault_code;
    wire [3:0]  nc_op, nc_profile;
    wire [9:0]  nc_h, nc_w, nc_in_h, nc_in_w;
    wire [31:0] nc_src_a_base, nc_src_b_base, nc_dst_base, nc_param_w0, nc_param_w1, nc_param_w2, nc_param_w3;
    wire [1:0]  nc_model;
    wire [15:0] nc_frame_id;
    wire [839:0] nc_frame_cfg;
    wire [63:0] nx_weight_lease;
    wire        nx_ref_valid;
    wire [6:0]  nx_ref_avail;
    wire [511:0] nx_ref_bundle;
    wire        nx_idle, nx_guard_any;
    reg         inj_canon, inj_par;
    wire        os_fault_w, os_obs_w, os_obs_o, parent_fault_w;
    wire [7:0]  os_obs_code, os_diag_code;
    wire [31:0] os_diag_tag;
    wire        canon_fault = os_fault_w | os_obs_w | os_obs_o | inj_canon;
    wire [7:0]  canon_fault_code = 8'h09;
    assign par_fault = parent_fault_w | inj_par;

    eits_p10_node_exec u_nx (
        .clk(clk), .rst_n(dp_rst_n_eff),
        .disp_valid(seq_disp_valid), .disp_ready(disp_ready), .disp_node(seq_disp_node), .disp_layer(seq_disp_layer),
        .disp_op(seq_disp_op), .disp_profile(disp_profile), .disp_flags(seq_disp_flags), .disp_c(seq_disp_c),
        .disp_h(disp_h), .disp_w(disp_w), .disp_k(disp_k), .disp_g(disp_g), .disp_tile_count(disp_tile_count),
        .disp_param_w0(disp_param_w0), .disp_param_w1(seq_pw1), .disp_param_w2(disp_param_w2), .disp_param_w3(seq_pw3),
        .disp_dep_a(disp_dep_a), .disp_dep_b(disp_dep_b), .disp_next(disp_next),
        .job_model(job_model), .job_frame_id(job_frame_id), .job_start_node(jstart_ovr_en ? jstart_ovr : job_start_node),
        .job_wrow_base(job_wrow_base), .job_wparam_base(job_wparam_base), .job_start(job_start & ~jstart_mask),
        .wload_req(seq_wload_req), .wload_done(dut_wload_done),
        .node_done(nx_node_done), .output_retired(nx_output_retired), .node_fault(nx_node_fault),
        .node_fault_code(nx_node_fault_code), .engine_progress(nx_engine_progress),
        .perf_valid(perf_valid), .perf_node(perf_node), .perf_cycles(perf_cycles),
        .nx_idle(nx_idle), .nx_guard_any(nx_guard_any),
        .rl_req_valid(rl_req_valid), .rl_req_ready(rl_req_ready), .rl_req_node(rl_req_node), .rl_req_layer(rl_req_layer),
        .rl_bundle_valid(rl_bundle_valid), .rl_bundle_ready(rl_bundle_ready), .rl_cmd(rl_cmd), .rl_desc(rl_desc),
        .rl_node(rl_node), .rl_meta_layer(rl_meta_layer), .rl_op(rl_op), .rl_frame(rl_frame),
        .rl_fault(rl_fault), .rl_error_kind(rl_error_kind),
        .par_setup_valid(par_setup_valid), .par_setup_command(par_setup_command), .par_proof_valid(par_proof_valid),
        .par_plane_words(par_plane_words), .par_setup_ready(par_setup_ready), .par_release_valid(par_release_valid),
        .par_release_ready(par_release_ready), .par_fault(par_fault),
        .wl_req_valid(wl_req_valid), .wl_req_ready(wl_req_ready), .wl_req_op(wl_req_op), .wl_req_row0(wl_req_row0),
        .wl_req_rows(wl_req_rows), .wl_req_owner(wl_req_owner), .wl_req_layer(wl_req_layer), .wl_req_paddr(wl_req_paddr),
        .wl_done_valid(wl_done_valid), .wl_done_ready(wl_done_ready), .wl_done_error(wl_done_error),
        .wl_pf_data(wl_pf_data), .wl_fault(wl_fault), .wl_fault_code(wl_fault_code), .wl_progress(wl_progress),
        .sl_req_valid(sl_req_valid), .sl_req_ready(sl_req_ready), .sl_layout(sl_layout), .sl_pool(sl_pool),
        .sl_gen(sl_gen), .sl_src_base(sl_src_base), .sl_in_h(sl_in_h), .sl_in_w(sl_in_w), .sl_cbase(sl_cbase),
        .sl_nchan(sl_nchan), .sl_hp(sl_hp), .sl_wp(sl_wp), .sl_oy(sl_oy), .sl_ox(sl_ox),
        .sl_done_valid(sl_done_valid), .sl_done_ready(sl_done_ready), .sl_pool_free_pulse(sl_pool_free_pulse),
        .sl_init_done(sl_init_done), .sl_fault(sl_fault), .sl_fault_code(sl_fault_code), .sl_progress(sl_progress),
        .os_ctl_valid(os_ctl_valid), .os_ctl_ready(os_ctl_ready), .os_ctl_op(os_ctl_op), .os_ctl_target(os_ctl_target),
        .os_ctl_descriptor(os_ctl_descriptor), .os_ctl_descriptor_tag(os_ctl_descriptor_tag),
        .os_ctl_backend_done(os_ctl_backend_done), .os_ctl_backend_useful_bytes(os_ctl_backend_useful_bytes),
        .os_ctl_rsp_valid(os_ctl_rsp_valid), .os_ctl_rsp_ready(os_ctl_rsp_ready), .os_ctl_rsp_op(os_ctl_rsp_op),
        .os_owner_region_phases(os_owner_region_phases), .os_owner_bank_phase(os_owner_bank_phase),
        .os_id_lease(os_id_lease), .os_id_job(os_id_job), .os_id_corr(os_id_corr), .os_write_target(os_write_target),
        .tw_req_valid(tw_req_valid), .tw_req_ready(tw_req_ready), .tw_fmt(tw_fmt), .tw_region(tw_region),
        .tw_pixels(tw_pixels), .tw_th(tw_th), .tw_tw(tw_tw), .tw_ty(tw_ty), .tw_tx(tw_tx), .tw_H(tw_H), .tw_W(tw_W),
        .tw_C(tw_C), .tw_group(tw_group), .tw_lane_mask(tw_lane_mask), .tw_dst_base(tw_dst_base),
        .tw_claim_tag(tw_claim_tag), .tw_drain_tag_base(tw_drain_tag_base), .tw_id_lease(tw_id_lease),
        .tw_id_job(tw_id_job), .tw_id_corr(tw_id_corr), .tw_model(tw_model), .tw_frame_id(tw_frame_id),
        .tw_node(tw_node), .tw_hflags(tw_hflags), .tw_done_valid(tw_done_valid), .tw_done_ready(tw_done_ready),
        .tw_done_useful_bytes(tw_done_useful_bytes), .tw_done_error(tw_done_error), .tw_fault(tw_fault),
        .tw_fault_code(tw_fault_code), .tw_progress(tw_progress),
        .exec_sel(exec_sel), .wr_sel(wr_sel), .nc_start(nc_start), .nc_node(nc_node), .nc_op(nc_op),
        .nc_profile(nc_profile), .nc_flags(nc_flags), .nc_c(nc_c), .nc_h(nc_h), .nc_w(nc_w), .nc_cin(nc_cin),
        .nc_in_h(nc_in_h), .nc_in_w(nc_in_w), .nc_src_a_base(nc_src_a_base), .nc_src_b_base(nc_src_b_base),
        .nc_dst_base(nc_dst_base), .nc_param_w0(nc_param_w0), .nc_param_w1(nc_param_w1), .nc_param_w2(nc_param_w2),
        .nc_param_w3(nc_param_w3), .nc_model(nc_model), .nc_frame_id(nc_frame_id), .nc_frame_cfg(nc_frame_cfg),
        .nc_state_valid(nc_state_valid), .nc_busy(nc_busy), .nc_done_valid(nc_done_valid),
        .nc_done_ready(nc_done_ready), .nc_fault(nc_fault), .nc_fault_code(nc_fault_code), .nc_progress(nc_progress),
        .nx_weight_lease(nx_weight_lease), .nx_ref_valid(nx_ref_valid), .nx_ref_avail(nx_ref_avail),
        .nx_ref_bundle(nx_ref_bundle), .canon_fault(canon_fault), .canon_fault_code(canon_fault_code)
    );

    // ------------------------------------------------------------------------------------------ stubs (knobs)
    reg [3:0]  k_corrupt;
    reg [15:0] k_rl_hdr, k_rl_min, k_rl_max;
    reg [15:0] k_wl_per_row, k_wl_rnd;
    reg [15:0] k_sl_min, k_sl_max;
    reg [15:0] k_tw_ack_min, k_tw_ack_max;
    reg [15:0] k_tc_tail, k_tc_other, k_tc_pix, k_tc_stall, k_tc_acc;
    reg [15:0] k_nc_min, k_nc_max;
    reg [15:0] k_rdy;
    reg [15:0] k_init;                  // init sweep length of the source loader stub (0: its default)
    reg        k_q_ign_init;            // engine_quiescent ignores sl_init_done (scenario init)
    // pending-fault runs: see fp_hold above
    wire [15:0] k_rdy_wl = fp_hold[0] ? 16'd100 : k_rdy;
    wire [15:0] k_rdy_sl = fp_hold[1] ? 16'd100 : k_rdy;
    wire [15:0] k_rdy_tw = fp_hold[2] ? 16'd100 : k_rdy;
    wire [15:0] k_rdy_rl = fp_hold[3] ? 16'd100 : k_rdy;
    reg        inj_rl, inj_wl, inj_sl, inj_tw, inj_nc, inj_sl_spur, inj_wl_err;
    // garbage in the inactive lanes of every fetched group record: lanes outside the lane mask of the command
    // that will use the record (the next command to be issued); the node must force them to 0
    reg        k_pollute;
    reg  [11:0] wl_poll_mask;
    integer     nb_w;
    always @* begin
        nb_w = nt_base(cur_node);
        wl_poll_mask = k_pollute ? ~x_cmd[(nb_w + cmd_in_node) % 3939][2459:2448] : 12'd0;
    end
    reg [3:0]  inj_rl_kind;
    reg [7:0]  inj_wl_code, inj_sl_code, inj_tw_code, inj_nc_code;
    wire       rl_idle, wl_idle, tw_idle, sl_busy_w, tc_busy;
    wire [31:0] rl_n_req, rl_n_bundle;
    wire [7:0] rl_last_layer;
    wire [2:0] wl_bank_state;
    wire [31:0] wl_n_load, wl_n_param, wl_n_rel, wl_last_paddr, wl_last_owner, wl_last_layer;
    wire [11:0] wl_last_row0;
    wire [9:0]  wl_last_rows;
    wire [1:0]  wl_last_op;
    wire [1:0]  sl_loaded, sl_mload, sl_freeflags;
    wire [127:0] sl_pgen;
    wire        sl_start_evt, sl_start_pool, sl_done_evt;
    wire [31:0] sl_n_jobs;
    wire [31:0] tw_n_jobs, tw_n_bad;
    wire [31:0] nc_n_jobs;
    wire        nc_bad_start;
    wire [31:0] tc_cmd_cnt, tc_plan_bad, tc_plan_cnt;
    wire [3311:0] tc_last_cmd;
    wire [7:0]  nc_l_node;
    wire [3:0]  nc_l_op, nc_l_profile;
    wire [7:0]  nc_l_flags, nc_l_c, nc_l_cin;
    wire [9:0]  nc_l_h, nc_l_w, nc_l_in_h, nc_l_in_w;
    wire [31:0] nc_l_src_a, nc_l_src_b, nc_l_dst, nc_l_w0, nc_l_w1, nc_l_w2, nc_l_w3;
    wire [1:0]  nc_l_model, nc_l_exec_sel, nc_l_wr_sel;
    wire [15:0] nc_l_frame;
    wire [839:0] nc_l_cfg;
    wire        nc_l_warm;

    tb_eits_p10_nx_stub_rl u_rl (
        .clk(clk), .rst_n(dp_rst_n_eff), .req_valid(rl_req_valid && !rl_sel), .req_ready(rls_req_ready), .req_node(rl_req_node),
        .req_layer(rl_req_layer), .bundle_valid(rls_bundle_valid), .bundle_ready(rl_bundle_ready && !rl_sel),
        .bundle_cmd(rls_cmd), .bundle_desc(rls_desc), .bundle_node(rls_node), .bundle_meta_layer(rls_meta_layer),
        .bundle_op(rls_op), .bundle_flags(rls_flags), .bundle_frame(rls_frame), .fault(rls_fault),
        .error_kind(rls_kind), .beat_pulse(rls_beat), .inj_fault(inj_rl), .inj_kind(inj_rl_kind),
        .corrupt(k_corrupt), .idle(rl_idle), .last_req_layer(rl_last_layer), .n_req(rl_n_req), .n_bundle(rl_n_bundle),
        .hdr_lat(k_rl_hdr), .lat_min(k_rl_min), .lat_max(k_rl_max), .k_rdy(k_rdy_rl));

    // the real record loader + DDR model of the bundle
    wire        ddr_req_valid, ddr_req_ready, ddr_rvalid, ddr_rready, ddr_rlast, ddr_rerr, ddr_bad;
    wire [31:0] ddr_req_addr, ddr_n_req, ddr_n_beats;
    wire [15:0] ddr_req_beats;
    wire [255:0] ddr_rdata;
    reg  [15:0] k_ddr_lat;
    eits_p10_record_loader #(.TIMEOUT_CYCLES(16'hFFFF)) u_rlr (
        .clk(clk), .rst_n(dp_rst_n_eff), .clear(1'b0), .soft_reset(1'b0), .record_base(32'h1028_0000),
        .req_valid(rl_req_valid && rl_sel), .req_ready(rlr_req_ready), .req_node(rl_req_node), .req_layer(rl_req_layer),
        .req_credit(), .done_valid(), .done_node(), .done_layer(), .fault(rlr_fault), .fault_code(),
        .error_kind(rlr_kind), .busy(), .active_node(), .active_layer(),
        .bundle_valid(rlr_bundle_valid), .bundle_ready(rl_bundle_ready && rl_sel), .bundle_node(rlr_node),
        .bundle_layer(), .bundle_model(), .bundle_op(rlr_op), .bundle_profile(), .bundle_meta_layer(rlr_meta_layer),
        .bundle_flags(), .bundle_seed(), .bundle_cmd(rlr_cmd), .bundle_proof(), .bundle_release(),
        .bundle_desc(rlr_desc), .bundle_frame(rlr_frame),
        .dma_req_valid(ddr_req_valid), .dma_req_ready(ddr_req_ready), .dma_req_addr(ddr_req_addr),
        .dma_req_beats(ddr_req_beats), .dma_rdata_valid(ddr_rvalid), .dma_rdata_ready(ddr_rready),
        .dma_rdata(ddr_rdata), .dma_rdata_last(ddr_rlast), .dma_rdata_error(ddr_rerr));
    tb_eits_p10_nx_stub_ddr u_ddr (
        .clk(clk), .rst_n(dp_rst_n_eff), .dma_req_valid(ddr_req_valid), .dma_req_ready(ddr_req_ready),
        .dma_req_addr(ddr_req_addr), .dma_req_beats(ddr_req_beats), .dma_rdata_valid(ddr_rvalid),
        .dma_rdata_ready(ddr_rready), .dma_rdata(ddr_rdata), .dma_rdata_last(ddr_rlast), .dma_rdata_error(ddr_rerr),
        .k_lat(k_ddr_lat), .beat_evt(ddr_beat), .n_req(ddr_n_req), .n_beats(ddr_n_beats), .bad_req(ddr_bad));
    tb_eits_p10_nx_stub_wl u_wl (
        .clk(clk), .rst_n(dp_rst_n_eff), .wl_req_valid(wl_req_valid), .wl_req_ready(wl_req_ready), .wl_req_op(wl_req_op),
        .wl_req_row0(wl_req_row0), .wl_req_rows(wl_req_rows), .wl_req_owner(wl_req_owner), .wl_req_layer(wl_req_layer),
        .wl_req_paddr(wl_req_paddr), .wl_done_valid(wl_done_valid), .wl_done_ready(wl_done_ready),
        .wl_done_error(wl_done_error), .wl_pf_data(wl_pf_data), .wl_fault(wl_fault), .wl_fault_code(wl_fault_code),
        .wl_progress(wl_progress), .inj_fault(inj_wl), .inj_code(inj_wl_code), .bank_state(wl_bank_state), .idle(wl_idle),
        .n_load(wl_n_load), .n_param(wl_n_param), .n_rel(wl_n_rel), .last_row0(wl_last_row0), .last_rows(wl_last_rows),
        .last_owner(wl_last_owner), .last_layer(wl_last_layer), .last_paddr(wl_last_paddr), .last_op(wl_last_op),
        .k_per_row(k_wl_per_row), .k_rnd(k_wl_rnd), .k_rdy(k_rdy_wl), .inj_err_done(inj_wl_err), .pollute_mask(wl_poll_mask));
    tb_eits_p10_nx_stub_sl u_sl (
        .clk(clk), .rst_n(dp_rst_n_eff), .sl_req_valid(sl_req_valid), .sl_req_ready(sl_req_ready), .sl_layout(sl_layout),
        .sl_pool(sl_pool), .sl_gen(sl_gen), .sl_src_base(sl_src_base), .sl_in_h(sl_in_h), .sl_in_w(sl_in_w),
        .sl_cbase(sl_cbase), .sl_nchan(sl_nchan), .sl_hp(sl_hp), .sl_wp(sl_wp), .sl_oy(sl_oy), .sl_ox(sl_ox),
        .sl_done_valid(sl_done_valid), .sl_done_ready(sl_done_ready), .sl_pool_free_pulse(sl_pool_free_pulse),
        .sl_init_done(sl_init_done), .sl_fault(sl_fault), .sl_fault_code(sl_fault_code), .sl_progress(sl_progress),
        .inj_fault(inj_sl), .inj_code(inj_sl_code), .pool_loaded(sl_loaded), .pool_mode_load(sl_mload),
        .pool_generation(sl_pgen), .free_flags(sl_freeflags), .busy(sl_busy_w), .start_evt(sl_start_evt),
        .start_pool(sl_start_pool), .done_evt(sl_done_evt), .n_jobs(sl_n_jobs), .k_min(k_sl_min), .k_max(k_sl_max), .inj_spurious(inj_sl_spur), .k_rdy(k_rdy_sl), .k_init(k_init));

    // output store + store-side glue
    wire        st_write_valid, st_write_ready;
    wire [31:0] st_write_tag, st_write_ctx, st_write_dst, st_write_dtag, st_write_corr;
    wire [7:0]  st_write_lp;
    wire [15:0] st_write_gp;
    wire [1:0]  st_write_fmt;
    wire [11:0] st_write_mask, st_write_err;
    wire [383:0] st_write_val;
    wire [63:0] st_write_lease, st_write_job;
    wire        st_drain_valid, st_drain_ready, st_rsp_valid, st_rsp_ready;
    wire [1:0]  st_drain_target, st_rsp_target, st_rsp_format;
    wire [63:0] st_drain_lease, st_drain_job;
    wire [31:0] st_drain_corr, st_drain_dtag, st_drain_tag;
    wire [7:0]  st_drain_lp, st_rsp_lp;
    wire [11:0] st_rsp_mask;
    wire [383:0] st_rsp_payload;
    wire [669:0] st_owner_typed;

    tb_eits_p10_nx_stub_tw u_tw (
        .clk(clk), .rst_n(dp_rst_n_eff), .tw_req_valid(tw_req_valid), .tw_req_ready(tw_req_ready), .tw_fmt(tw_fmt),
        .tw_region(tw_region), .tw_pixels(tw_pixels), .tw_th(tw_th), .tw_tw(tw_tw), .tw_ty(tw_ty), .tw_tx(tw_tx),
        .tw_H(tw_H), .tw_W(tw_W), .tw_C(tw_C), .tw_group(tw_group), .tw_lane_mask(tw_lane_mask),
        .tw_dst_base(tw_dst_base), .tw_claim_tag(tw_claim_tag), .tw_drain_tag_base(tw_drain_tag_base),
        .tw_id_lease(tw_id_lease), .tw_id_job(tw_id_job), .tw_id_corr(tw_id_corr), .tw_model(tw_model),
        .tw_frame_id(tw_frame_id), .tw_node(tw_node), .tw_hflags(tw_hflags), .tw_done_valid(tw_done_valid),
        .tw_done_ready(tw_done_ready), .tw_done_useful_bytes(tw_done_useful_bytes), .tw_done_error(tw_done_error),
        .tw_fault(tw_fault), .tw_fault_code(tw_fault_code), .tw_progress(tw_progress),
        .drain_target(st_drain_target), .drain_lease(st_drain_lease), .drain_job(st_drain_job),
        .drain_bank_corr(st_drain_corr), .drain_descriptor_tag(st_drain_dtag), .drain_valid(st_drain_valid),
        .drain_local_pixel(st_drain_lp), .drain_tag(st_drain_tag), .drain_ready(st_drain_ready),
        .rsp_valid(st_rsp_valid), .rsp_ready(st_rsp_ready), .rsp_target(st_rsp_target), .rsp_lane_mask(st_rsp_mask),
        .rsp_local_pixel(st_rsp_lp), .rsp_format(st_rsp_format), .rsp_payload(st_rsp_payload),
        .inj_fault(inj_tw), .inj_code(inj_tw_code), .idle(tw_idle), .n_jobs(tw_n_jobs), .n_bad(tw_n_bad),
        .k_ack_min(k_tw_ack_min), .k_ack_max(k_tw_ack_max), .k_rdy(k_rdy_tw));

    wire [3311:0] par_cmd_record;
    wire          par_cmd_valid, tc_cmd_ready, par_plan_valid, tc_plan_ready, tc_done;
    wire [284:0]  par_plan_record;
    reg  [12:0]   exp_plane_q;
    reg  [4:0]    exp_wrow_q;
    eits_p10_conv_parent u_par (
        .clk(clk), .rst_n(dp_rst_n_eff), .setup_valid(par_setup_valid), .setup_command(par_setup_command),
        .proof_valid(par_proof_valid), .proof_record({839'd0, par_plane_words, 1698'd0}),
        .conv_cmd_ready(tc_cmd_ready), .conv_plan_ready(tc_plan_ready), .conv_done_valid(tc_done),
        .release_valid(par_release_valid), .setup_ready(par_setup_ready), .conv_cmd_valid(par_cmd_valid),
        .conv_cmd_record(par_cmd_record), .conv_cmd_registry_valid(), .conv_plan_valid(par_plan_valid),
        .conv_plan_record(par_plan_record), .conv_plan_certified(), .release_ready(par_release_ready),
        .command_accepted(), .fault(parent_fault_w));
    tb_eits_p10_nx_stub_tc u_tc (
        .clk(clk), .rst_n(dp_rst_n_eff), .conv_cmd_valid(par_cmd_valid), .conv_cmd_record(par_cmd_record),
        .conv_cmd_ready(tc_cmd_ready), .conv_plan_valid(par_plan_valid), .conv_plan_record(par_plan_record),
        .conv_plan_ready(tc_plan_ready), .done_valid(tc_done), .exp_plane_words(exp_plane_q), .exp_words_row(exp_wrow_q),
        .wr_target(os_write_target), .write_lease(st_write_lease), .write_job(st_write_job),
        .write_bank_corr(st_write_corr), .write_descriptor_tag(st_write_dtag), .write_valid(st_write_valid),
        .write_tag(st_write_tag), .write_local_pixel(st_write_lp), .write_global_pixel(st_write_gp),
        .write_format(st_write_fmt), .write_lane_mask(st_write_mask), .write_context_tag(st_write_ctx),
        .write_destination_tag(st_write_dst), .write_value(st_write_val), .write_error(st_write_err),
        .write_ready(st_write_ready), .busy(tc_busy), .cmd_cnt(tc_cmd_cnt), .plan_bad(tc_plan_bad),
        .plan_cnt(tc_plan_cnt), .last_cmd(tc_last_cmd),
        .k_tail(k_tc_tail), .k_other(k_tc_other), .k_pix(k_tc_pix), .k_stall(k_tc_stall), .k_acc(k_tc_acc));

    eits_output_store #(.GLOBAL_GUARD(1'b0)) u_os (
        .clk(clk), .rst_n(dp_rst_n_eff), .guard_failed(nx_guard_any), .guard_kill(nx_guard_any),
        .ctl_valid(os_ctl_valid && !fp_hold[4]), .ctl_op(os_ctl_op), .ctl_target(os_ctl_target), .ctl_lease(os_id_lease),
        .ctl_job(os_id_job), .ctl_bank_corr(os_id_corr), .ctl_tag(32'd0), .ctl_descriptor_tag(os_ctl_descriptor_tag),
        .ctl_descriptor(os_ctl_descriptor), .ctl_registry_valid(1'b1), .ctl_backend_done(os_ctl_backend_done),
        .ctl_backend_error(1'b0), .ctl_backend_useful_bytes(os_ctl_backend_useful_bytes),
        .ctl_external_refs_zero(1'b1), .ctl_ready(os_ctl_ready_st), .ctl_rsp_ready(os_ctl_rsp_ready),
        .ctl_rsp_valid(os_ctl_rsp_valid), .ctl_rsp_op(os_ctl_rsp_op), .ctl_rsp_target(), .ctl_rsp_tag(),
        .ctl_rsp_lease(), .ctl_rsp_job(), .ctl_rsp_bank_corr(), .ctl_rsp_descriptor_tag(),
        .write_target(os_write_target), .write_lease(st_write_lease), .write_job(st_write_job),
        .write_bank_corr(st_write_corr), .write_descriptor_tag(st_write_dtag), .write_valid(st_write_valid),
        .write_tag(st_write_tag), .write_local_pixel(st_write_lp), .write_global_pixel(st_write_gp),
        .write_format(st_write_fmt), .write_lane_mask(st_write_mask), .write_context_tag(st_write_ctx),
        .write_destination_tag(st_write_dst), .write_value(st_write_val), .write_error(st_write_err),
        .write_ready(st_write_ready),
        .drain_target(st_drain_target), .drain_lease(st_drain_lease), .drain_job(st_drain_job),
        .drain_bank_corr(st_drain_corr), .drain_descriptor_tag(st_drain_dtag), .drain_valid(st_drain_valid),
        .drain_local_pixel(st_drain_lp), .drain_tag(st_drain_tag), .drain_ready(st_drain_ready),
        .raw_write_target(2'd0), .raw_write_lease(64'd0), .raw_write_job(64'd0), .raw_write_bank_corr(32'd0),
        .raw_write_descriptor_tag(32'd0), .raw_write_valid(1'b0), .raw_write_tag(32'd0), .raw_write_unit(5'd0),
        .raw_write_row(10'd0), .raw_write_byte_enable(2'd0), .raw_write_data(16'd0), .raw_write_ready(),
        .raw_read_target(2'd0), .raw_read_lease(64'd0), .raw_read_job(64'd0), .raw_read_bank_corr(32'd0),
        .raw_read_descriptor_tag(32'd0), .raw_read_valid(1'b0), .raw_read_tag(32'd0), .raw_read_unit(5'd0),
        .raw_read_row(10'd0), .raw_read_ready(),
        .rsp_ready(st_rsp_ready), .rsp_valid(st_rsp_valid), .rsp_is_raw(), .rsp_target(st_rsp_target), .rsp_lease(),
        .rsp_job(), .rsp_bank_corr(), .rsp_descriptor_tag(), .rsp_tag(), .rsp_format(st_rsp_format),
        .rsp_lane_mask(st_rsp_mask), .rsp_local_pixel(st_rsp_lp), .rsp_global_pixel(), .rsp_context_tag(),
        .rsp_destination_tag(), .rsp_payload(st_rsp_payload), .rsp_raw_unit(), .rsp_raw_row(),
        .obs_W(os_obs_w), .obs_O(os_obs_o), .obs_local_sticky(), .obs_current_code(os_obs_code), .obs_record_origin(),
        .obs_record_available(), .obs_transaction_tag(), .obs_context_tag(), .obs_source_tag(),
        .obs_destination_tag(), .obs_lane_error(), .obs_target(), .obs_descriptor_tag(),
        .obs_descriptor_available(), .obs_expected_descriptor_tag(), .obs_expected_descriptor_available(),
        .candidate_ctl_ready(), .candidate_ctl_fire(), .candidate_write_ready(), .candidate_drain_ready(),
        .candidate_raw_write_ready(), .candidate_raw_read_ready(), .candidate_rsp_valid(), .candidate_fifo_pop(),
        .candidate_fifo_space(), .candidate_pending_push(), .candidate_write_fire(), .candidate_read_fire(),
        .candidate_write_is_raw(), .candidate_read_is_raw(), .candidate_write_target(), .candidate_read_target(),
        .candidate_native_a_ce(), .candidate_native_a_write_enable(), .candidate_native_a_row(),
        .candidate_native_a_byte_enable(), .candidate_native_a_write_data(), .candidate_native_b_ce(),
        .candidate_native_b_row(),
        .owner_bank_phase(os_owner_bank_phase), .owner_lease(), .owner_job(), .owner_corr(),
        .owner_region_phases(os_owner_region_phases), .owner_descriptor_tags(), .owner_typed_descriptors(st_owner_typed),
        .owner_written(), .owner_issued(), .owner_acked(), .owner_read_refs(), .read_credits(), .empty(),
        .fault(os_fault_w), .diagnostic_valid(), .diagnostic_code(os_diag_code), .diagnostic_tag(os_diag_tag), .diagnostic_descriptor_tag());

    tb_eits_p10_nx_stub_nc u_nc (
        .clk(clk), .rst_n(dp_rst_n_eff), .nc_start(nc_start), .nc_node(nc_node), .nc_op(nc_op), .nc_profile(nc_profile),
        .nc_flags(nc_flags), .nc_c(nc_c), .nc_h(nc_h), .nc_w(nc_w), .nc_cin(nc_cin), .nc_in_h(nc_in_h),
        .nc_in_w(nc_in_w), .nc_src_a_base(nc_src_a_base), .nc_src_b_base(nc_src_b_base), .nc_dst_base(nc_dst_base),
        .nc_param_w0(nc_param_w0), .nc_param_w1(nc_param_w1), .nc_param_w2(nc_param_w2), .nc_param_w3(nc_param_w3),
        .nc_model(nc_model), .nc_frame_id(nc_frame_id), .nc_frame_cfg(nc_frame_cfg), .nc_state_valid(nc_state_valid),
        .exec_sel(exec_sel), .wr_sel(wr_sel), .nc_busy(nc_busy), .nc_done_valid(nc_done_valid),
        .nc_done_ready(nc_done_ready), .nc_fault(nc_fault), .nc_fault_code(nc_fault_code), .nc_progress(nc_progress),
        .inj_fault(inj_nc), .inj_code(inj_nc_code), .n_jobs(nc_n_jobs), .l_node(nc_l_node), .l_op(nc_l_op),
        .l_profile(nc_l_profile), .l_flags(nc_l_flags), .l_c(nc_l_c), .l_h(nc_l_h), .l_w(nc_l_w), .l_cin(nc_l_cin),
        .l_in_h(nc_l_in_h), .l_in_w(nc_l_in_w), .l_src_a(nc_l_src_a), .l_src_b(nc_l_src_b), .l_dst(nc_l_dst),
        .l_w0(nc_l_w0), .l_w1(nc_l_w1), .l_w2(nc_l_w2), .l_w3(nc_l_w3), .l_model(nc_l_model), .l_frame(nc_l_frame),
        .l_cfg(nc_l_cfg), .l_warm(nc_l_warm), .l_exec_sel(nc_l_exec_sel), .l_wr_sel(nc_l_wr_sel),
        .bad_start(nc_bad_start), .k_min(k_nc_min), .k_max(k_nc_max));

    assign quiescent = nx_idle && (sl_init_done || k_q_ign_init) && wl_idle && tw_idle && !tc_busy && !dp_rst_busy && !tb_rst_inj;

    reg canon_d;
    always @(posedge clk) begin
        canon_d <= canon_fault;
        if (canon_fault && !canon_d && rok && dbg_info)
            $display("INFO canon fault at cyc %0d: store fault=%b obsW=%b obsO=%b obs_code=%0d diag_code=%0d diag_tag=%h phases=%h bank=%0d inj=%b",
                     cyc, os_fault_w, os_obs_w, os_obs_o, os_obs_code, os_diag_code, os_diag_tag, os_owner_region_phases, os_owner_bank_phase, inj_canon);
    end
    // ------------------------------------------------------------------------------------------ APB / program BFM
    task apb_write;
        input [11:0] a;
        input [31:0] d;
        begin
            @(posedge clk); #1;
            psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = a; pwdata = d;
            @(posedge clk); #1;
            penable = 1'b1;
            @(posedge clk); #1;
            psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
        end
    endtask
    task apb_read;
        input  [11:0] a;
        output [31:0] d;
        begin
            @(posedge clk); #1;
            psel = 1'b1; penable = 1'b0; pwrite = 1'b0; paddr = a;
            @(posedge clk); #1;
            penable = 1'b1;
            @(posedge clk);
            d = prdata;
            #1;
            psel = 1'b0; penable = 1'b0;
        end
    endtask
    integer pi;
    task load_program;
        begin
            for (pi = 0; pi < 84; pi = pi + 1) begin
                @(posedge clk); #1;
                host_valid = 1'b1; host_is_param = 1'b0; host_index = pi[6:0]; host_wdata = desc_mem[pi];
                @(posedge clk); #1;
                host_valid = 1'b0;
                @(posedge clk); #1;
                host_valid = 1'b1; host_is_param = 1'b1; host_index = pi[6:0]; host_wdata = param_mem[pi];
                @(posedge clk); #1;
                host_valid = 1'b0;
            end
            @(posedge clk); #1;
            check(desc_written === {84{1'b1}}, "program: all 84 descriptors written");
            check(param_written === {84{1'b1}}, "program: all 84 parameter rows written");
        end
    endtask
    task csr_enable;
        begin
            apb_write(12'h004, 32'h0000_0005);          // enable + irq enable
        end
    endtask
    task soft_reset;
        begin
            apb_write(12'h004, 32'h0000_0007);          // enable + soft reset + irq enable
            repeat (14) @(posedge clk);
            apb_write(12'h00C, 32'h0000_00FF);          // clear sticky irq status
        end
    endtask
    reg [31:0] rd32;
    integer    job_serial = 0;
    task submit_job;
        input [1:0]  model;
        input [7:0]  start;
        input [15:0] frame;
        input [11:0] wrow;
        input [19:0] wparam;
        begin
            job_serial = job_serial + 1;
            apb_write(12'h00C, 32'h0000_00FF);
            apb_write(12'h090, {20'd0, wrow});
            apb_write(12'h094, {12'd0, wparam});
            apb_write(12'h010, {frame, 6'd0, model, start});
            apb_write(12'h014, job_serial);
        end
    endtask
    // model table (WROW_BASE / WPARAM_BASE of the program image, spec D.3)
    function [7:0]  m_start; input integer m; begin case (m) 0: m_start = 8'd0; 1: m_start = 8'd47; 2: m_start = 8'd60; default: m_start = 8'd72; endcase end endfunction
    function [11:0] m_wrow;  input integer m; begin case (m) 0: m_wrow = 12'd0; 1: m_wrow = 12'd1018; 2: m_wrow = 12'd1198; default: m_wrow = 12'd1347; endcase end endfunction
    function [19:0] m_wpar;  input integer m; begin case (m) 0: m_wpar = 20'h5FA00; 1: m_wpar = 20'h67140; 2: m_wpar = 20'h694B0; default: m_wpar = 20'h6B3A0; endcase end endfunction
    function integer m_last; input integer m; begin case (m) 0: m_last = 46; 1: m_last = 59; 2: m_last = 71; default: m_last = 83; endcase end endfunction
    function integer m_cmds; input integer m; begin case (m) 0: m_cmds = 3182; 1: m_cmds = 145; 2: m_cmds = 348; default: m_cmds = 264; endcase end endfunction

    // wait for the job outcome: 1 done IRQ, 2 fault IRQ, 0 timeout
    integer job_status;
    integer jw;
    task wait_job;
        input integer timeout;
        begin
            job_status = 0;
            jw = 0;
            while (job_status == 0 && jw < timeout) begin
                @(posedge clk);
                jw = jw + 1;
                if (irq_done)  job_status = 1;
                if (irq_fault) job_status = 2;
            end
            repeat (4) @(posedge clk);
            if (job_status != 1 && dbg_info)
                $display("INFO job status %0d at cyc %0d: fault_info=%h node_fault=%b code=%h node_q=%0d cur_node=%0d seq_cur=%0d | canon=%b rl=%b par=%b wl=%b sl=%b tw=%b nc=%b | x_q=%0d r_q=%0d ws_q=%0d rs_q=%0d cs_q=%0d",
                         job_status, cyc, fault_info, nx_node_fault, nx_node_fault_code, u_nx.node_q, cur_node, seq_cur_node,
                         canon_fault, rl_fault, par_fault, wl_fault, sl_fault, tw_fault, nc_fault,
                         u_nx.x_q, u_nx.r_q, u_nx.ws_q, u_nx.rs_q, u_nx.cs_q);
        end
    endtask

    // ------------------------------------------------------------------------------------------ monitors
    // dispatch tracking (independent of the DUT): node id of the running dispatch, command counters
    reg         dv_d;
    reg         in_node;
    reg         mon_fault_mode;           // fault tests: a fault may stop the node
    reg         seen_fault;
    reg         mon_off;                  // disables compare monitors (negative tests with corrupted inputs)
    always @(posedge clk) begin
        dv_d <= seq_disp_valid;
    end
    wire disp_rise = seq_disp_valid && !dv_d && rok;
    always @(posedge clk) begin
        if (!rok) begin
            in_node <= 1'b0;
        end else if (disp_rise) begin
            cur_node       <= seq_disp_node;
            cmd_in_node    <= 0;
            tw_seq         <= 0;
            sl_seq         <= 0;
            pf_seq         <= 0;
            rel_seq        <= 0;
            unit_done_cnt  <= 0;
            free_cnt       <= 0;
            os_seq         <= 0;
            node_start_cyc <= cyc;
            in_node        <= 1'b1;
        end
    end

    always @(posedge clk) if (rok && nx_engine_progress) prog_cnt <= prog_cnt + 1;

    // ---- X-check on the control outputs of the DUT
    reg x_chk_en;
    wire [63:0] ctl_bundle = {disp_ready, nx_node_done, nx_output_retired, nx_node_fault, nx_engine_progress,
        perf_valid, nx_idle, nx_guard_any, rl_req_valid, rl_bundle_ready, par_setup_valid, par_proof_valid,
        par_release_valid, wl_req_valid, wl_done_ready, sl_req_valid, sl_done_ready, os_ctl_valid, os_ctl_rsp_ready,
        os_ctl_backend_done, tw_req_valid, tw_done_ready, nc_start, nc_done_ready, dut_wload_done,
        exec_sel, wr_sel, sl_pool_free_pulse, os_write_target, nc_state_valid, 1'b0, 1'b0, 1'b0, 1'b0};
    always @(posedge clk) begin
        if (x_chk_en && rok) check((^ctl_bundle) !== 1'bx, "no X on DUT control outputs");
    end

    // ---- parent handshake rules (W14) and pulse shapes
    reg setup_d, release_d;
    reg cmd_inflight;
    always @(posedge clk) begin
        setup_d   <= par_setup_valid && rok;
        release_d <= par_release_valid && rok;
        if (!rok) cmd_inflight <= 1'b0;
        else begin
            if (par_setup_valid) begin
                check(par_setup_ready && !par_release_ready, "W14: setup only while the parent is idle (setup_ready && !release_ready)");
                check(par_proof_valid === 1'b1, "W14: proof_valid with setup_valid");
                check(!setup_d, "W14: setup_valid is a one-cycle pulse");
                check(!cmd_inflight, "no setup while a command is in flight");
                cmd_inflight <= 1'b1;
            end else begin
                check(par_proof_valid === 1'b0, "proof_valid only with setup_valid");
            end
            if (par_release_valid) begin
                check(par_release_ready, "W14: release_valid only while release_ready");
                check(!release_d, "W14: release_valid is a one-cycle pulse");
                check(cmd_inflight, "release only for a command in flight");
                cmd_inflight <= 1'b0;
            end
        end
    end

    // ---- dispatch handshake: level semantics, ready within 3 cycles
    integer dr_t0;
    reg     dr_pend;
    reg     dr_d;
    always @(posedge clk) begin
        dr_d <= disp_ready;
        if (!rok) begin
            dr_pend <= 1'b0;
        end else begin
            if (disp_rise) begin dr_pend <= 1'b1; dr_t0 <= cyc; end
            if (dr_pend && disp_ready) begin
                check(cyc - dr_t0 <= 3, "dispatch -> disp_ready within 3 cycles");
                dr_pend <= 1'b0;
            end
            if (dr_d && !disp_ready) check(!seq_disp_valid, "disp_ready held as a level until disp_valid has fallen");
            if (disp_ready && !seq_disp_valid && !dr_d) check(1'b0, "disp_ready rose without a dispatch");
            if (nx_node_done) check(!seq_disp_valid && !disp_ready, "node_done only after disp_valid fell");
        end
    end
    // output_retired: low from the dispatch until node_done, high with node_done and until the next dispatch
    reg ret_seen, disp_rise_d;
    always @(posedge clk) begin
        disp_rise_d <= disp_rise;
        if (!rok) begin ret_seen <= 1'b0; end
        else begin
            if (disp_rise) ret_seen <= 1'b0;
            if (nx_node_done) ret_seen <= 1'b1;
            if (in_node && !disp_rise && !disp_rise_d && !nx_node_done && !nx_node_fault)
                check(nx_output_retired === ret_seen, "output_retired low until node_done, high after it");
        end
    end

    // ---- command compare against the Python patch (masked) and the overlay formulas
    integer  ei, ci_reg, nb, nn;
    reg [3311:0] xc;
    reg [63:0]   gen_seen [0:511];
    integer  uidx;
    reg [31:0] e_claim, e_drain;
    integer  cmd_total;
    integer  rel_t0;
    reg      cmd_run;
    integer  cmd_pool;
    integer  cmds_checked;
    always @(posedge clk) begin
        if (rok && par_setup_valid && !mon_off) begin
            nb = nt_base(cur_node);
            nn = nt_n(cur_node);
            check(nb != 16'hFFFF && n_conv(cur_node), "setup only for a conv-like node");
            check(cmd_in_node < nn, "command count of the node does not exceed T*G");
            ei = nb + cmd_in_node;
            xc = x_cmd[ei];
            check((par_setup_command & x_mask[0]) === (xc & x_mask[0]), "patched command equals the Python patch (masked)");
            // overlay fields, checked against their formulas
            ci_reg = x_info[ei][127:112];
            uidx   = x_info[ei][111:96];
            check(par_setup_command[1639:1576] === {32'h574C_4541, 24'd0, cur_node[7:0]}, "weight lease = node identity");
            check(par_setup_command[1671:1640] === {16'h5741, 8'h00, cur_node[7:0]}, "weight corr_a = node identity");
            check(par_setup_command[1703:1672] === {16'h5742, 8'h00, cur_node[7:0]}, "weight corr_b = node identity");
            check(par_setup_command[1763] === uidx[0], "source_pool = unit mod 2");
            check(par_setup_command[1827:1764] === gen_seen[uidx[8:0]],
                  "source generation equals the generation of the load of the unit");
            e_claim = xc[2188:2157] + {31'd0, ci_reg[0]};
            e_drain = xc[2555:2524] + {23'd0, ci_reg[0], 8'd0};
            check(par_setup_command[2188:2157] === e_claim, "output_claim = template + region");
            check(par_setup_command[2555:2524] === e_drain, "drain_tag_base = template + (region << 8)");
            check(os_write_target === {1'b0, ci_reg[0]}, "os_write_target = region of the command");
            check(os_owner_region_phases[{1'b0, ci_reg[0], 2'b00} +: 4] === 4'd2, "store region is in FILL when the command starts");
            check(wl_bank_state === 3'd3, "weight bank is in COMPUTE when the command starts");
            check(exec_sel === 2'd0, "exec_sel = CONV for a conv-like node");
            check(wr_sel === ((dsc_op(cur_node) == 8'd6) ? 2'd1 : 2'd0), "wr_sel = head writer for HEAD nodes, tensor writer otherwise");
            if (nt_kind(cur_node) == 0)    // plane_words matters for the DENSE plan stream only
                check({1'b0, par_plane_words} === x_proof[ei][1710:1698], "par_plane_words = patched plane_words (DENSE)");
            // expectation for the tile controller stub's plan check
            exp_plane_q <= x_proof[ei][1710:1698];
            exp_wrow_q  <= x_proof[ei][1697:1693];
            cmd_in_node <= cmd_in_node + 1;
            cmd_total   <= cmd_total + 1;
            cmds_checked <= cmds_checked + 1;
        end
    end
    initial begin cmd_total = 0; cmds_checked = 0; end

    // ---- source loader requests: geometry from the generator's patched proof of the first command of the unit
    reg [2548:0] pr;
    integer  uu, c0;
    integer  nb2;
    reg [63:0] sl_gen_prev;
    reg        sl_hold_chk;
    reg [160:0] sl_pl_prev;
    wire [160:0] sl_pl = {sl_layout, sl_pool, sl_src_base, sl_in_h, sl_in_w, sl_cbase, sl_nchan, sl_hp, sl_wp, sl_oy, sl_ox, sl_gen[32:1]};
    reg  [15:0] unit_seen;
    always @(posedge clk) begin
        if (rok) begin
            sl_hold_chk <= sl_req_valid && !sl_req_ready;
            sl_pl_prev  <= sl_pl;
            if (sl_hold_chk && sl_req_valid) check(sl_pl === sl_pl_prev, "sl_req payload stable while valid and not ready");
            if (sl_req_valid && sl_req_ready && !mon_off) begin
                uu  = sl_seq;
                nb2 = nt_base(cur_node);
                c0  = nb2 + ((nt_kind(cur_node) == 1) ? uu : uu * nt_g(cur_node));
                check(uu < nt_units(cur_node), "source load unit within the node");
                pr = x_proof[c0];
                check({1'b0, sl_layout} === {1'b0, pr[1680:1678]}, "sl layout = patched proof layout");
                check(sl_pool === uu[0], "sl pool = unit mod 2");
                check(sl_hp === pr[1686:1681], "sl hp = patch_h");
                check(sl_wp === pr[1692:1687], "sl wp = patch_w");
                check(sl_oy === pr[1661:1646], "sl oy = origin_y");
                check(sl_ox === pr[1677:1662], "sl ox = origin_x");
                if (nt_kind(cur_node) == 1) begin
                    check({8'd0, sl_cbase} === pr[1645:1630], "sl cbase = channel_base (DW)");
                    check(sl_nchan === pr[1629:1622], "sl nchan = live lanes of the group (DW)");
                end else begin
                    check(sl_cbase === 8'd0, "sl cbase = 0");
                    check(sl_nchan === pr[1621:1614], "sl nchan = materialized channels");
                end
                check(sl_src_base === heap_of((dsc_depa(cur_node) == 8'hFF) ? 10'd0 : exp_page[dsc_depa(cur_node)]), "sl src_base = heap + page(dep_a)");
                check(sl_in_h === prm_w(cur_node, 1) % 1024, "sl in_h = param in_H");
                check(sl_in_w === ((prm_w(cur_node, 1) >> 10) % 1024), "sl in_w = param in_W");
                check(sl_gen[63:33] === 31'd0 && sl_gen[0] === 1'b1, "sl gen = {31'd0, seq, 1'b1}");
                gen_seen[uu[8:0]] <= sl_gen;
                sl_seq <= sl_seq + 1;
            end
        end
    end

    // ---- weight loader requests
    reg [31:0] pw2_tb;
    reg [11:0] wl_row_prev;
    integer   gq;
    always @(posedge clk) begin
        if (rok && wl_req_valid && wl_req_ready && !mon_off) begin
            case (wl_req_op)
                2'd0: begin
                    check(wl_req_owner === {16'h5741, 8'h00, cur_node[7:0]}, "wl LOAD owner = corr_a identity");
                    check(wl_req_layer === {16'h5742, 8'h00, cur_node[7:0]}, "wl LOAD layer = corr_b identity");
                    pw2_tb = prm_w(cur_node, 2);
                    check(wl_req_row0 === (job_wrow_base + pw2_tb[9:0]), "wl LOAD row0 = WROW_BASE + weight_base");
                    check(wl_req_rows === pw2_tb[19:10], "wl LOAD rows = G*K = param rows");
                    check(wl_req_rows === nt_g(cur_node) * ((x_cmd[nt_base(cur_node)][1746:1740])), "wl LOAD rows = G*K of the template");
                end
                2'd1: begin
                    check(wl_req_owner === {16'h5741, 8'h00, cur_node[7:0]}, "wl RELEASE owner");
                    check(wl_req_layer === {16'h5742, 8'h00, cur_node[7:0]}, "wl RELEASE layer");
                end
                2'd2: begin
                    pw2_tb = prm_w(cur_node, 2);
                    check(nt_g(cur_node) > 1, "PARAM_FETCH only for nodes with more than one group");
                    gq = 1 + (pf_seq % ((nt_g(cur_node) > 1) ? (nt_g(cur_node) - 1) : 1));
                    check(wl_req_paddr === (32'h1020_0000 + {12'd0, job_wparam_base} + {16'd0, pw2_tb[31:20], 4'd0} + 144 * gq),
                          "wl PARAM address = WSTAGE + WPARAM_BASE + 16*param_base + 144*g");
                    pf_seq <= pf_seq + 1;
                end
                default: check(1'b0, "wl op is LOAD_ARM, RELEASE or PARAM_FETCH");
            endcase
        end
    end
    reg        wl_hold;
    reg [111:0] wl_prev;
    wire [111:0] wl_pl = {wl_req_op, wl_req_row0, wl_req_rows, wl_req_owner, wl_req_layer, wl_req_paddr[15:0]};
    always @(posedge clk) begin
        if (rok) begin
            wl_hold <= wl_req_valid && !wl_req_ready;
            wl_prev <= wl_pl;
            if (wl_hold && wl_req_valid) check(wl_pl === wl_prev, "wl_req payload stable while valid and not ready");
        end
    end

    // ---- tensor writer requests (retire order = command order)
    reg [334:0] td;
    integer     tn;
    reg [31:0]  e_tclaim, e_tdrain;
    reg         tw_hold;
    reg [260:0] tw_prev;
    wire [260:0] tw_pl = {tw_fmt, tw_region, tw_pixels, tw_th, tw_tw, tw_ty, tw_tx, tw_group, tw_lane_mask, tw_claim_tag, tw_drain_tag_base, tw_hflags, tw_node, 2'd0};
    always @(posedge clk) begin
        if (rok) begin
            tw_hold <= tw_req_valid && !tw_req_ready;
            tw_prev <= tw_pl;
            if (tw_hold && tw_req_valid) check(tw_pl === tw_prev, "tw_req payload stable while valid and not ready");
            if (tw_req_valid && tw_req_ready && !mon_off) begin
                tn = nt_base(cur_node) + tw_seq;
                td = x_cmd[tn][2555:2221];
                e_tclaim = x_cmd[tn][2188:2157] + {31'd0, tw_seq[0]};
                e_tdrain = x_cmd[tn][2555:2524] + {23'd0, tw_seq[0], 8'd0};
                check(tw_seq < nt_n(cur_node), "tw job count within T*G");
                check(tw_fmt === (dsc_op(cur_node) == 8'd6), "tw_fmt = HEAD");
                check(tw_region === tw_seq[0], "tw_region = command mod 2");
                check(tw_pixels === td[224:216], "tw pixels");
                check({1'b0, tw_th} === td[183:168], "tw th");
                check({1'b0, tw_tw} === td[199:184], "tw tw");
                check(tw_ty === td[151:136], "tw ty");
                check(tw_tx === td[167:152], "tw tx");
                check(tw_H === td[119:104], "tw H");
                check(tw_W === td[135:120], "tw W");
                check({8'd0, tw_C} === td[87:72], "tw C");
                check(tw_lane_mask === td[238:227], "tw lane mask");
                check(tw_group === x_info[tn][15:8], "tw group");
                check(tw_dst_base === heap_of(exp_page[cur_node]), "tw dst_base = heap + dst_page");
                check(tw_claim_tag === e_tclaim, "tw claim tag");
                check(tw_drain_tag_base === e_tdrain, "tw drain tag base");
                check(tw_id_lease === x_cmd[tn][2156:2093] && tw_id_job === x_cmd[tn][63:0] && tw_id_corr === x_cmd[tn][2220:2189],
                      "tw identity = template output lease/job/corr");
                check(tw_node === cur_node[7:0], "tw node");
                check(tw_model === job_model && tw_frame_id === job_frame_id, "tw model / frame id");
                check(tw_hflags[1:0] === {(tw_seq == 0), (tw_seq == nt_n(cur_node) - 1)}, "tw head flags FIRST/LAST");
                tw_seq <= tw_seq + 1;
            end
        end
    end

    // ---- store control sequence (W16) and one op in flight
    integer  os_c, os_ph;
    reg      os_fire;
    reg [2:0] os_op_chk;
    reg      os_inflight;
    always @(posedge clk) begin
        if (!rok) begin
            os_inflight <= 1'b0;
        end else begin
            if (os_ctl_valid && os_ctl_ready) begin
                check(!os_inflight, "one store control op in flight");
                os_inflight <= 1'b1;
                if (!mon_off) begin
                    // expected sequence: BIND, CLAIM 0, CLAIM 1, then per command SEAL RETIRE RELEASE [CLAIM] ; BANK_RELEASE
                    nn = nt_n(cur_node);
                    if (os_seq == 0) begin
                        check(os_ctl_op === 3'd0, "store seq: BANK_BIND first");
                        os_c <= 0; os_ph <= 0;
                    end else if (os_seq == 1) begin
                        check(os_ctl_op === 3'd1 && os_ctl_target === 2'd0, "store seq: CLAIM region 0");
                    end else if (os_seq == 2 && nn > 1) begin
                        check(os_ctl_op === 3'd1 && os_ctl_target === 2'd1, "store seq: CLAIM region 1");
                    end else begin
                        if (os_c >= nn) begin
                            check(os_ctl_op === 3'd7, "store seq: BANK_RELEASE after the last command");
                        end else begin
                            case (os_ph)
                                0: begin check(os_ctl_op === 3'd2 && os_ctl_target === {1'b0, os_c[0]}, "store seq: SEAL(region of command)"); os_ph <= 1; end
                                1: begin check(os_ctl_op === 3'd3 && os_ctl_target === {1'b0, os_c[0]}, "store seq: RETIRE"); check(os_ctl_backend_done === 1'b1, "RETIRE with backend_done"); os_ph <= 2; end
                                2: begin
                                    check(os_ctl_op === 3'd4 && os_ctl_target === {1'b0, os_c[0]}, "store seq: RELEASE");
                                    if (os_c + 2 < nn) os_ph <= 3; else begin os_ph <= 0; os_c <= os_c + 1; end
                                end
                                default: begin
                                    check(os_ctl_op === 3'd1 && os_ctl_target === {1'b0, os_c[0]}, "store seq: CLAIM(c+2)");
                                    os_ph <= 0; os_c <= os_c + 1;
                                end
                            endcase
                        end
                    end
                    os_seq <= os_seq + 1;
                end
            end
            if (os_ctl_rsp_valid && os_ctl_rsp_ready) os_inflight <= 1'b0;
        end
    end

    // ---- pool flags during a command, free pulses, regions alternate
    integer  pool_active_cnt;
    reg      pa_pool;
    reg      pa_valid;
    reg [63:0] pa_gen;
    always @(posedge clk) begin
        if (!rok) begin
            pa_valid <= 1'b0;
        end else begin
            if (par_setup_valid && !mon_off) begin
                pa_valid <= 1'b1;
                pa_pool  <= par_setup_command[1763];
                pa_gen   <= par_setup_command[1827:1764];
                check(sl_loaded[par_setup_command[1763]] === 1'b1, "pool loaded when a command starts");
                check(sl_mload[par_setup_command[1763]] === 1'b0, "pool not in load mode when a command starts");
                check(sl_pgen[par_setup_command[1763] * 64 +: 64] === par_setup_command[1827:1764], "pool generation = command generation");
            end
            if (pa_valid) begin
                check(!(sl_start_evt && sl_start_pool === pa_pool), "no load starts on the pool of the running command");
                check(sl_loaded[pa_pool] === 1'b1 && sl_pgen[pa_pool * 64 +: 64] === pa_gen, "pool flags unchanged during a command");
                if (par_release_valid) pa_valid <= 1'b0;
            end
            if (sl_pool_free_pulse != 2'b00 && !mon_off) begin
                if (free_cnt == 0) check(sl_pool_free_pulse === 2'b11, "first free pulse = both pools at node start");
                else check(sl_pool_free_pulse === (((free_cnt - 1) % 2 == 1) ? 2'b10 : 2'b01), "free pulse of the pool of the completed unit");
                free_cnt <= free_cnt + 1;
            end
        end
    end
    // units completed: commands released so far / G (DW: every command)
    wire unit_last_rel = par_release_valid && (nt_kind(cur_node) == 1 || ((rel_seq % nt_g(cur_node)) == nt_g(cur_node) - 1));
    always @(posedge clk) begin
        if (rok && par_release_valid) begin
            rel_seq <= rel_seq + 1;
            if (unit_last_rel) unit_done_cnt <= unit_done_cnt + 1;
        end
    end

    // ---- timing requirements (S3.3): measured whenever the neighbours are not the bottleneck
    integer rr_t0, rv_cnt;
    reg     rr_seen;
    integer seal_t0;
    reg     seal_pend, seal_idle_ok;
    integer sealrsp_t0;
    reg     twreq_pend;
    integer lastwr_t;
    reg     rdy_d;
    integer idle_t0;
    reg     gap_pend;
    reg     gap_ok;
    integer max_rel, max_seal, max_tw, max_gap, max_done;
    initial begin max_rel = 0; max_seal = 0; max_tw = 0; max_gap = 0; max_done = 0; end
    always @(posedge clk) begin
        rdy_d <= par_release_ready;
        if (rok && !mon_off) begin
            // done (release_ready first high) -> release_valid <= 2 cycles
            if (par_release_ready && !rdy_d) begin rr_t0 <= cyc; rr_seen <= 1'b1; seal_t0 <= cyc; seal_pend <= (u_nx.r_q == 5'd7); end
            if (par_release_valid && rr_seen) begin
                check(cyc - rr_t0 <= 2, "release_ready -> release_valid within 2 cycles");
                if (cyc - rr_t0 > max_rel) max_rel <= cyc - rr_t0;
                rr_seen <= 1'b0;
            end
            // done -> SEAL fire within 3 cycles (store control idle in R_LOOP)
            if (os_ctl_valid && os_ctl_ready && os_ctl_op == 3'd2) begin
                if (seal_pend) begin
                    check(cyc - seal_t0 <= 3, "done -> SEAL within 3 cycles");
                    if (cyc - seal_t0 > max_seal) max_seal <= cyc - seal_t0;
                end
                seal_pend <= 1'b0;
            end
            // SEAL reply -> writer job <= 3 cycles
            if (os_ctl_rsp_valid && os_ctl_rsp_ready && u_nx.r_q == 5'd8) begin sealrsp_t0 <= cyc; twreq_pend <= 1'b1; end
            if (tw_req_valid && twreq_pend) begin
                check(cyc - sealrsp_t0 <= 3, "SEAL reply -> writer job within 3 cycles");
                if (cyc - sealrsp_t0 > max_tw) max_tw <= cyc - sealrsp_t0;
                twreq_pend <= 1'b0;
            end
            // parent idle again (all prerequisites ready) -> next setup <= 3 cycles
            if (u_nx.x_q == 3'd1 && par_setup_ready && !par_release_ready && !gap_pend && u_nx.x_valid && !u_nx.x_end &&
                u_nx.tmpl_ok_q && u_nx.wgt_ok_q && u_nx.unit_ok && u_nx.rg_rdy_q[u_nx.x_idx[0]] &&
                ((u_nx.x_g == 4'd0) || u_nx.pf_ready_q)) begin
                gap_pend <= 1'b1; idle_t0 <= cyc;
            end
            if (par_setup_valid && gap_pend) begin
                check(cyc - idle_t0 <= 3, "parent idle with every prerequisite -> setup within 3 cycles");
                if (cyc - idle_t0 > max_gap) max_gap <= cyc - idle_t0;
                gap_pend <= 1'b0;
            end
        end else begin
            gap_pend <= 1'b0; seal_pend <= 1'b0; twreq_pend <= 1'b0; rr_seen <= 1'b0;
        end
        if (!rdy_d && !par_release_ready) seal_pend <= seal_pend;
    end
    // node_done <= 40 cycles after the last write ack (tw_done pop) and the last RELEASE reply
    integer last_ack_t;
    always @(posedge clk) begin
        if (rok && !mon_off) begin
            if (tw_done_valid && tw_done_ready) last_ack_t <= cyc;
            if (os_ctl_rsp_valid && os_ctl_rsp_ready) last_ack_t <= cyc;
            if (wl_done_valid && wl_done_ready && wl_req_op === 2'd1) last_ack_t <= cyc;
            if (nx_node_done && n_conv(cur_node)) begin
                check(cyc - last_ack_t <= 40, "node_done within 40 cycles of the last ack");
                if (cyc - last_ack_t > max_done) max_done <= cyc - last_ack_t;
            end
        end
    end

    // ---- node_done: every command, drain, store release and bank release done
    reg [3:0] ph0, ph1;
    always @(posedge clk) begin
        if (rok && nx_node_done && !mon_off) begin
            if (n_conv(cur_node)) begin
                check(cmd_in_node === nt_n(cur_node), "node_done: all T*G commands issued");
                check(tw_seq === nt_n(cur_node), "node_done: all T*G drains retired");
                check(os_owner_region_phases === 16'd0, "node_done: all store regions FREE");
                check(os_owner_bank_phase === 2'd0, "node_done: store bank released");
                check(wl_bank_state === 3'd0, "node_done: weight bank released");
                check(unit_done_cnt === nt_units(cur_node), "node_done: every load unit completed");
                check(free_cnt === nt_units(cur_node) + 1, "node_done: one free pulse per unit plus the node-start pulse");
                check(sl_start_evt === 1'b0, "node_done: no load running");
                check(tw_n_bad === 32'd0, "tw stub: every drained response matched its pattern");
                check(tc_plan_bad === 32'd0, "tc stub: every plan record matched the plan formula");
            end
            ndone_cnt <= ndone_cnt + 1;
        end
    end
    initial ndone_cnt = 0;

    // ---- non-conv hand-off fields
    always @(posedge clk) begin
        if (rok && nc_start && !mon_off) begin
            check(!n_conv(cur_node), "nc_start only for non-conv nodes");
            check(nc_node === cur_node[7:0] && {4'd0, nc_op} === dsc_op(cur_node), "nc node / op");
            check(nc_profile === desc_mem[cur_node][107:104], "nc profile");
            check(nc_flags === desc_mem[cur_node][103:96], "nc flags");
            check(nc_c === desc_mem[cur_node][63:56] && nc_h === desc_mem[cur_node][55:46] && nc_w === desc_mem[cur_node][45:36], "nc C/H/W");
            check(nc_param_w0 === prm_w(cur_node, 0) && nc_param_w1 === prm_w(cur_node, 1) &&
                  nc_param_w2 === prm_w(cur_node, 2) && nc_param_w3 === prm_w(cur_node, 3), "nc param words");
            check(nc_dst_base === heap_of(exp_page[cur_node]), "nc dst_base = heap + dst_page");
            check(nc_src_a_base === heap_of((dsc_depa(cur_node) == 8'hFF) ? 10'd0 : exp_page[dsc_depa(cur_node)]), "nc src_a_base");
            check(nc_src_b_base === heap_of((dsc_depb(cur_node) == 8'hFF) ? 10'd0 : exp_page[dsc_depb(cur_node)]), "nc src_b_base");
            check(nc_model === job_model && nc_frame_id === job_frame_id, "nc model / frame id");
            check(exec_sel === ((dsc_op(cur_node) == 8'd2) ? 2'd1 + 2'd1 : 2'd1), "exec_sel for the non-conv op");
            check(wr_sel === ((dsc_op(cur_node) == 8'd2) ? 2'd3 : 2'd2), "wr_sel for the non-conv op");
            check(nc_cin === prm_w(cur_node, 0) % 256 && nc_in_h === prm_w(cur_node, 1) % 1024 &&
                  nc_in_w === ((prm_w(cur_node, 1) >> 10) % 1024), "nc cin / in_h / in_w");
            if (dsc_op(cur_node) == 8'd2) begin
                check(nc_frame_cfg === exp_frame_n[cur_node], "LIF frame section handed over");
                check(nc_state_valid === (lif_done_m[job_model] != 0), "LIF state: cold in the first frame of the model, warm afterwards");
            end
        end
    end

    // ---- LIF state: cold in the first frame of a model after reset, warm afterwards (per-model frame flag)
    always @(posedge clk) begin
        if (!rok) begin for (lm = 0; lm < 4; lm = lm + 1) lif_done_m[lm] <= 0; end
        else if (nx_node_done && dsc_op(cur_node) == 8'd2) lif_done_m[job_model] <= lif_done_m[job_model] + 1;
    end

    // ---- prefetch: the record of a node is requested before its dispatch (first node: at job_start)
    integer js_seen;
    always @(posedge clk) begin
        if (!seen_rst) js_seen <= 0;
        else if (job_start) js_seen <= js_seen + 1;
    end
    reg     rq_seen [0:83];
    integer rq_i;
    reg     chk_pf_en;
    initial chk_pf_en = 1'b1;
    always @(posedge clk) begin
        if (!rok) begin for (rq_i = 0; rq_i < 84; rq_i = rq_i + 1) rq_seen[rq_i] <= 1'b0; end
        else begin
            if (rl_req_valid && rl_req_ready) rq_seen[rl_req_node] <= 1'b1;
            if (disp_rise) begin
                if (chk_pf_en && (rq_seen[seq_disp_node] !== 1'b1))
                    $display("INFO prefetch miss: dispatch of node %0d at cycle %0d, %0d job_start pulses since reset", seq_disp_node, cyc, js_seen);
                if (chk_pf_en) check(rq_seen[seq_disp_node] === 1'b1, "the record of a node is requested before its dispatch (prefetch)");
                rq_seen[seq_disp_node] <= 1'b0;
            end
        end
    end

    // ---- per-node cycle counter (perf port): dispatch -> node_done
    integer node_dur [0:83];
    always @(posedge clk) begin
        if (rok && nx_node_done) begin
            node_dur[cur_node] <= cyc - node_start_cyc;
            check(perf_valid === 1'b1, "perf_valid with node_done");
        end
        if (rok && perf_valid) begin
            check(perf_node === cur_node[7:0], "perf_node = node of the node_done");
            check((perf_cycles + 5 >= cyc - node_start_cyc) && (perf_cycles <= cyc - node_start_cyc + 5),
                  "perf_cycles = dispatch -> node_done within 5 cycles");
        end
    end

    // ---- the CSR additions of S1.4 come from the real sequencer: they equal the descriptor image
    always @(posedge clk) begin
        if (rok && seq_disp_valid) begin
            check(disp_dep_a === img_dep_a, "sequencer disp_dep_a = descriptor[93:86]");
            check(disp_dep_b === img_dep_b, "sequencer disp_dep_b = descriptor[85:78]");
            check(disp_next  === img_next,  "sequencer disp_next = descriptor[15:8]");
        end
    end
    // ---- what node_exec reported with perf_valid (read back through PERF_DATA after the job)
    reg [31:0] perf_rec [0:83];
    integer    perf_rec_job [0:83];
    always @(posedge clk) begin
        if (rok && perf_valid && (perf_node < 8'd84)) begin
            perf_rec[perf_node]     <= perf_cycles;
            perf_rec_job[perf_node] <= job_serial;
        end
    end

    // ---- guard_failed / guard_kill source is the registered OR of the faults (same register as node_fault)
    always @(posedge clk) if (rok) check(nx_guard_any === nx_node_fault, "nx_guard_any = node_fault (one registered OR of every fault)");

    // ---- source loader protocol seen from node_exec: at most two jobs in flight (accepted, completion not yet
    // popped; one per pool) and the pool free pulses only once the init sweep is done (sl_init_done)
    integer sl_infl;
    always @(posedge clk) begin
        if (!rok) sl_infl <= 0;
        else begin
            sl_infl <= sl_infl + ((sl_req_valid && sl_req_ready) ? 1 : 0) - ((sl_done_valid && sl_done_ready) ? 1 : 0);
            check(sl_infl + (sl_req_valid ? 1 : 0) <= 2, "source loader: at most two jobs issued and not completed");
            check(!(|sl_pool_free_pulse) || sl_init_done, "source loader: pool free pulses only after sl_init_done");
        end
    end

    // ---- fault behaviour: nothing issued after node_fault (the injection latency is counted in the fault tasks:
    // the child fault is applied at the falling clock edge, so that no race with the DUT's sampling edge exists)
    reg [2:0] fq_d;
    always @(posedge clk) begin
        fq_d <= {fq_d[1:0], nx_node_fault};
        if (!rok) begin fq_d <= 3'd0; end
        else begin
            if (fq_d[1]) begin
                check(!par_setup_valid && !par_release_valid, "no parent pulse after node_fault");
                check(!wl_req_valid && !sl_req_valid && !os_ctl_valid && !tw_req_valid && !rl_req_valid,
                      "every request valid dropped after node_fault");
                check(!nc_start, "no nc_start after node_fault");
            end
        end
    end

    // ------------------------------------------------------------------------------------------ scenarios
    reg [255:0] scen_list;
    integer scen_checks0, scen_errors0;
    task scen_begin;
        input [255:0] name;
        begin
            scen_checks0 = checks;
            scen_errors0 = errors;
            $display("SCEN %0s: start", name);
        end
    endtask
    task scen_end;
        input [255:0] name;
        begin
            $display("SCEN %0s: %0s checks=%0d errors=%0d", name, (errors == scen_errors0) ? "PASS" : "FAIL",
                     checks - scen_checks0, errors - scen_errors0);
        end
    endtask
    task knobs_fast;
        begin
            k_corrupt = 4'd0;
            k_rl_hdr = 16'd0; k_rl_min = 16'd8; k_rl_max = 16'd60;
            k_wl_per_row = 16'd1; k_wl_rnd = 16'd0;
            k_sl_min = 16'd20; k_sl_max = 16'd90;
            k_tw_ack_min = 16'd0; k_tw_ack_max = 16'd8;
            k_tc_tail = 16'd33; k_tc_other = 16'd30; k_tc_pix = 16'd1; k_tc_stall = 16'd0; k_tc_acc = 16'd2;
            k_nc_min = 16'd30; k_nc_max = 16'd140;
            k_pollute = 1'b1; k_rdy = 16'd0; k_ddr_lat = 16'd12; k_init = 16'd0; k_q_ign_init = 1'b0;
        end
    endtask
    task knobs_random;
        begin
            k_corrupt = 4'd0;
            k_rl_hdr = 16'd300; k_rl_min = 16'd10; k_rl_max = 16'd900;
            k_wl_per_row = 16'd3; k_wl_rnd = 16'd40;
            k_sl_min = 16'd10; k_sl_max = 16'd400;
            k_tw_ack_min = 16'd0; k_tw_ack_max = 16'd60;
            k_tc_tail = 16'd33; k_tc_other = 16'd30; k_tc_pix = 16'd2; k_tc_stall = 16'd35; k_tc_acc = 16'd5;
            k_nc_min = 16'd10; k_nc_max = 16'd500;
            k_pollute = 1'b1; k_rdy = 16'd45; k_ddr_lat = 16'd30; k_init = 16'd0; k_q_ign_init = 1'b0;
        end
    endtask
    task clear_inj;
        begin
            inj_rl = 1'b0; inj_wl = 1'b0; inj_sl = 1'b0; inj_tw = 1'b0; inj_nc = 1'b0;
            inj_canon = 1'b0; inj_par = 1'b0; ovr_mode = 4'd0; jstart_mask = 1'b0;
            inj_sl_spur = 1'b0; inj_wl_err = 1'b0; jstart_ovr_en = 1'b0; jstart_ovr = 8'd0; k_corrupt = 4'd0;
            inj_rl_kind = 4'd2; inj_wl_code = 8'h09; inj_sl_code = 8'h09; inj_tw_code = 8'h08; inj_nc_code = 8'h09;
        end
    endtask
    task run_model_job;
        input integer m;
        input integer timeout;
        begin
            submit_job(m[1:0], m_start(m), 16'h1000 + m, m_wrow(m), m_wpar(m));
            wait_job(timeout);
            check(job_status == 1, "job completes (done IRQ)");
            check(fault_info === 15'd0, "FAULT_INFO stays 0");
            check(irq_fault === 1'b0, "no fault IRQ");
        end
    endtask
    integer mm, nd;
    reg [31:0] pd32;
    task check_chain_done;
        input integer m;
        begin
            for (nd = m_start(m); nd <= m_last(m); nd = nd + 1)
                check(score_done[nd] === 1'b1, "scoreboard done bit of every node of the chain");
            // the CSR's per-node cycle store returns what node_exec reported at node_done
            for (nd = m_start(m); nd <= m_last(m); nd = nd + 1) begin
                apb_write(12'h098, nd);
                apb_read(12'h09C, pd32);
                check(perf_rec_job[nd] == job_serial, "perf: node_exec reported every node of this job");
                check(pd32 === perf_rec[nd], "PERF_DATA = perf_cycles reported with the node_done");
            end
        end
    endtask

    integer cmds_before;
    task scen_smoke;
        begin
            scen_begin("smoke");
            knobs_fast;
            cmds_before = cmd_total;
            run_model_job(1, 400000);       // helmet: 13 nodes, 145 commands, one HEAD, MEAN36
            check_chain_done(1);
            check(cmd_total - cmds_before == m_cmds(1), "helmet: 145 commands issued");
            check(ndone_cnt >= 13, "helmet: 13 node_done pulses");
            scen_end("smoke");
        end
    endtask

    task scen_full;
        begin
            scen_begin("full");
            knobs_fast;
            for (mm = 0; mm < 4; mm = mm + 1) begin
                cmds_before = cmd_total;
                run_model_job(mm, 6000000);
                check_chain_done(mm);
                check(cmd_total - cmds_before == m_cmds(mm), "model: commands issued = T*G sum");
                $display("INFO full model %0d: %0d commands, cycle %0d", mm, cmd_total - cmds_before, cyc);
            end
            check(cmd_total >= 3939, "all 3,939 commands compared");
            check(cmds_checked >= 3939, "3,939 patched commands equal the Python patch");
            // second coarse frame: the LIF state of the model is warm now
            cmds_before = cmd_total;
            run_model_job(0, 6000000);
            check_chain_done(0);
            check(cmd_total - cmds_before == m_cmds(0), "second coarse frame: commands issued");
            scen_end("full");
        end
    endtask

    task scen_handshake;
        begin
            scen_begin("handshake");
            knobs_fast;
            for (mm = 0; mm < 6; mm = mm + 1) begin
                echo_delay = (mm == 0) ? 6'd0 : (mm == 1) ? 6'd1 : (mm == 2) ? 6'd2 : (mm == 3) ? 6'd5 : (mm == 4) ? 6'd17 : 6'd40;
                cmds_before = cmd_total;
                run_model_job(2, 400000);        // plate: 12 nodes
                check_chain_done(2);
                check(cmd_total - cmds_before == m_cmds(2), "plate: commands issued");
            end
            // a node shorter than the dispatch gating: the scoreboard of the helmet chain is done, a new job starts
            // at the MEAN36 node (non-conv, tiny executor time) while the sequencer holds the handshake back for
            // 40 cycles (slow wload echo): node_done must wait for the handshake, disp_ready stays a level
            knobs_fast;
            k_nc_min = 16'd1; k_nc_max = 16'd2;
            echo_delay = 6'd40;
            run_model_job(1, 400000);
            cmds_before = cmd_total;
            for (mm = 0; mm < 3; mm = mm + 1) begin
                echo_delay = (mm == 0) ? 6'd40 : (mm == 1) ? 6'd33 : 6'd9;
                submit_job(2'd1, 8'd58, 16'h5000 + mm, m_wrow(1), m_wpar(1));
                wait_job(100000);
                check(job_status == 1, "job from the MEAN36 node completes");
                check(fault_info === 15'd0, "no fault in the short-node job");
            end
            check(cmd_total - cmds_before == 3, "short-node jobs: one HEAD command each");
            echo_delay = 6'd0;
            scen_end("handshake");
        end
    endtask

    task scen_random;
        begin
            scen_begin("random");
            knobs_random;
            chk_pf_en = 1'b0;
            for (mm = 1; mm <= 3; mm = mm + 1) begin
                cmds_before = cmd_total;
                run_model_job(mm, 6000000);
                check_chain_done(mm);
                check(cmd_total - cmds_before == m_cmds(mm), "random latencies: commands issued");
            end
            chk_pf_en = 1'b1;
            scen_end("random");
        end
    endtask

    // directed prefetch cases (g)
    integer pf0, pf1;
    task scen_prefetch;
        begin
            scen_begin("prefetch");
            // (1) first node waits for a slow record (header + 1.3k cycles): no false watchdog; short nodes wait too
            knobs_fast;
            k_rl_hdr = 16'd1500; k_rl_min = 16'd1300; k_rl_max = 16'd1400;
            chk_pf_en = 1'b0;
            cmds_before = cmd_total;
            run_model_job(1, 3000000);
            chk_pf_en = 1'b1;
            check_chain_done(1);
            check(cmd_total - cmds_before == m_cmds(1), "slow record loader: commands issued");
            soft_reset;
            // (2) lost job_start pulse: the record of the first node is requested at dispatch (fallback)
            knobs_fast;
            jstart_mask = 1'b1;
            chk_pf_en = 1'b0;
            cmds_before = cmd_total;
            run_model_job(3, 1000000);
            chk_pf_en = 1'b1;
            check_chain_done(3);
            check(cmd_total - cmds_before == m_cmds(3), "lost job_start: commands issued");
            jstart_mask = 1'b0;
            soft_reset;
            // (3) one record request per node, discarded records for the non-conv nodes
            knobs_fast;
            pf0 = rl_n_req;
            pf1 = rl_n_bundle;
            run_model_job(1, 400000);
            check(rl_n_req - pf0 == 13, "helmet: one record request per node (13)");
            check(rl_n_bundle - pf1 == 13, "helmet: every requested record consumed (13)");
            soft_reset;
            // (4) a pending request for another node (wrong start node): stale bundle dropped, fallback, no fault
            knobs_fast;
            jstart_ovr_en = 1'b1; jstart_ovr = 8'd48;
            chk_pf_en = 1'b0;
            pf0 = rl_n_req;
            pf1 = rl_n_bundle;
            cmds_before = cmd_total;
            run_model_job(1, 400000);
            jstart_ovr_en = 1'b0;
            chk_pf_en = 1'b1;
            check_chain_done(1);
            check(cmd_total - cmds_before == m_cmds(1), "stale prefetch: commands issued");
            check(rl_n_req - pf0 == 14, "stale prefetch: one extra record request (14)");
            check(rl_n_bundle - pf1 == 14, "stale prefetch: stale bundle dropped, all consumed (14)");
            soft_reset;
            // (5) records served much later than the nodes need them (nodes shorter than the fetch)
            knobs_fast;
            k_rl_min = 16'd400; k_rl_max = 16'd900;
            k_tc_tail = 16'd10; k_sl_min = 16'd8; k_sl_max = 16'd20; k_nc_min = 16'd5; k_nc_max = 16'd30;
            chk_pf_en = 1'b0;
            cmds_before = cmd_total;
            run_model_job(2, 3000000);
            chk_pf_en = 1'b1;
            check_chain_done(2);
            check(cmd_total - cmds_before == m_cmds(2), "records slower than the nodes: commands issued");
            scen_end("prefetch");
        end
    endtask

    // ------------------------------------------------------------------ start conditions of a command (S3.3 (b))
    // the command may only start when its unit is loaded, its region is claimed (FILL) and the bank is in COMPUTE;
    // each condition is made the last one to arrive in turn (the checks are in the setup monitor)
    task scen_order;
        begin
            scen_begin("order");
            // (1) weights slow (12 cycles per row), everything else fast
            knobs_fast;
            k_wl_per_row = 16'd12; k_sl_min = 16'd2; k_sl_max = 16'd6; k_tc_tail = 16'd12;
            cmds_before = cmd_total;
            run_model_job(1, 3000000);
            check_chain_done(1);
            check(cmd_total - cmds_before == m_cmds(1), "slow weights: helmet commands issued");
            // (2) loads and weights instantaneous, record slow: the store claims are the last condition
            knobs_fast;
            k_wl_per_row = 16'd0; k_sl_min = 16'd1; k_sl_max = 16'd2; k_rl_min = 16'd60; k_rl_max = 16'd140;
            k_tc_tail = 16'd12; k_tw_ack_max = 16'd2;
            chk_pf_en = 1'b0;
            cmds_before = cmd_total;
            run_model_job(2, 3000000);
            chk_pf_en = 1'b1;
            check_chain_done(2);
            check(cmd_total - cmds_before == m_cmds(2), "fast loads, slow records: plate commands issued");
            // (3) tile loads slow (400 cycles), everything else fast: the pool is the last condition
            knobs_fast;
            k_wl_per_row = 16'd0; k_sl_min = 16'd300; k_sl_max = 16'd420; k_tc_tail = 16'd12;
            cmds_before = cmd_total;
            run_model_job(1, 3000000);
            check_chain_done(1);
            check(cmd_total - cmds_before == m_cmds(1), "slow tile loads: helmet commands issued");
            scen_end("order");
        end
    endtask

    // ------------------------------------------------------------------ the REAL record loader (byte-serial CRC)
    integer rr_req0, rr_beat0;
    task scen_realrl;
        begin
            scen_begin("realrl");
            soft_reset;
            knobs_fast;
            rl_sel = 1'b1;
            chk_pf_en = 1'b0;
            rr_req0 = ddr_n_req;
            rr_beat0 = ddr_n_beats;
            cmds_before = cmd_total;
            run_model_job(1, 3000000);              // helmet: 13 records of 1,350 cycles each behind the prefetch
            check_chain_done(1);
            check(cmd_total - cmds_before == m_cmds(1), "real loader: helmet commands issued");
            check((ddr_n_req - rr_req0 == 13 * 6) || (ddr_n_req - rr_req0 == 13 * 6 + 1), "real loader: six section requests per node (+ the header once)");
            check((ddr_n_beats - rr_beat0 == 13 * 41) || (ddr_n_beats - rr_beat0 == 13 * 41 + 16), "real loader: 41 beats per node (+ 16 header beats once)");
            check(ddr_bad === 1'b0, "real loader: every DMA request inside the record bundle");
            check(rlr_fault === 1'b0, "real loader: no fault");
            // second job with the header already loaded: the prefetch hides most of the fetch behind the node
            rr_req0 = ddr_n_req;
            cmds_before = cmd_total;
            run_model_job(3, 3000000);              // OCR: 12 nodes
            check_chain_done(3);
            check(cmd_total - cmds_before == m_cmds(3), "real loader: OCR commands issued");
            check(ddr_n_req - rr_req0 == 12 * 6, "real loader: six section requests per node, no second header");
            rl_sel = 1'b0;
            chk_pf_en = 1'b1;
            scen_end("realrl");
        end
    endtask

    // ------------------------------------------------------------------ fault injection per source (R-EX-09)
    integer f_src, f_node, f_off, f_k, f_iter, f_model;
    reg [7:0] f_code;
    reg       f_runtime;
    integer   nfaults_ok;
    reg [31:0] fi;
    task fault_apply;               // runtime injection of source f_src
        begin
            case (f_src)
                1:  inj_canon = 1'b1;
                2:  inj_par = 1'b1;
                3:  begin inj_rl_kind = 4'd2; inj_rl = 1'b1; end
                4:  begin inj_rl_kind = 4'd6; inj_rl = 1'b1; end
                5:  begin inj_rl_kind = 4'd4; inj_rl = 1'b1; end
                6:  begin inj_rl_kind = 4'd1; inj_rl = 1'b1; end
                7:  begin inj_wl_code = 8'h09; inj_wl = 1'b1; end
                8:  begin inj_wl_code = 8'h07; inj_wl = 1'b1; end
                9:  begin inj_wl_code = 8'h0B; inj_wl = 1'b1; end
                10: begin inj_wl_code = 8'h02; inj_wl = 1'b1; end
                11: begin inj_sl_code = 8'h09; inj_sl = 1'b1; end
                12: begin inj_sl_code = 8'h07; inj_sl = 1'b1; end
                13: begin inj_sl_code = 8'h02; inj_sl = 1'b1; end
                14: begin inj_sl_code = 8'h0B; inj_sl = 1'b1; end
                15: begin inj_tw_code = 8'h08; inj_tw = 1'b1; end
                16: begin inj_tw_code = 8'h07; inj_tw = 1'b1; end
                17: begin inj_tw_code = 8'h0B; inj_tw = 1'b1; end
                18: begin inj_nc_code = 8'h09; inj_nc = 1'b1; end
                19: inj_sl_spur = 1'b1;
                20: inj_wl_err = 1'b1;
                default: ;
            endcase
        end
    endtask
    function [7:0] fault_code_of;
        input integer src;
        begin
            case (src)
                1: fault_code_of = 8'h09;  2: fault_code_of = 8'h09;  3: fault_code_of = 8'h07;
                4: fault_code_of = 8'h07;  5: fault_code_of = 8'h09;  6: fault_code_of = 8'h09;
                7: fault_code_of = 8'h09;  8: fault_code_of = 8'h07;  9: fault_code_of = 8'h0B;
                10: fault_code_of = 8'h02; 11: fault_code_of = 8'h09; 12: fault_code_of = 8'h07;
                13: fault_code_of = 8'h02; 14: fault_code_of = 8'h0B; 15: fault_code_of = 8'h08;
                16: fault_code_of = 8'h07; 17: fault_code_of = 8'h0B; 18: fault_code_of = 8'h09;
                19: fault_code_of = 8'h0B; 20: fault_code_of = 8'h0B; default: fault_code_of = 8'h00;
            endcase
        end
    endfunction
    integer wcnt;
    // one runtime fault run: arm at the dispatch of node f_node, inject f_off cycles later
    task fault_run;
        begin
            soft_reset;
            clear_inj;
            knobs_fast;
            f_code = fault_code_of(f_src);
            submit_job(f_model[1:0], m_start(f_model), 16'h2000 + f_src, m_wrow(f_model), m_wpar(f_model));
            // wait for the dispatch of f_node
            wcnt = 0;
            while (!(in_node && cur_node == f_node && !nx_node_done) && wcnt < 400000) begin @(posedge clk); wcnt = wcnt + 1; end
            check(wcnt < 400000, "fault run: target node reached");
            repeat (f_off) @(posedge clk);
            @(negedge clk);
            fault_apply;
            wcnt = 0;
            while (!nx_node_fault && wcnt < ((f_src == 20) ? 20000 : 200)) begin @(posedge clk); wcnt = wcnt + 1; end
            check(nx_node_fault === 1'b1, "fault run: node_fault raised");
            if (f_src != 20) check(wcnt <= 8, "fault run: node_fault within 8 cycles of the child fault");
            check(nx_node_fault_code === f_code, "fault run: cause code per the table");
            wait_job(20000);
            check(job_status == 2, "fault run: fault IRQ, job stopped");
            apb_read(12'h01C, rd32);
            check(rd32[7:0] === f_code, "fault run: FAULT_INFO cause");
            check(rd32[14:13] === 2'd2, "fault run: FAULT_INFO source = engine node fault");
            check(irq_fault === 1'b1, "fault run: interrupt raised");
            check(score_fault != 84'd0, "fault run: score_fault set for the node");
            clear_inj;
            repeat (30) @(posedge clk);
            nfaults_ok = nfaults_ok + 1;
        end
    endtask
    // a child fault in the gap after a node_done (output_retired is high then): it must be latched and held
    task fault_gap_run;
        begin
            soft_reset;
            clear_inj;
            knobs_fast;
            f_code = fault_code_of(f_src);
            submit_job(f_model[1:0], m_start(f_model), 16'h2800 + f_src, m_wrow(f_model), m_wpar(f_model));
            wcnt = 0;
            while (!(nx_node_done && cur_node == f_node) && wcnt < 400000) begin @(posedge clk); wcnt = wcnt + 1; end
            check(wcnt < 400000, "gap fault: target node completed");
            repeat (2) @(posedge clk);
            check(nx_output_retired === 1'b1, "gap fault: output_retired high after node_done");
            @(negedge clk);
            fault_apply;
            wcnt = 0;
            while (!nx_node_fault && wcnt < 200) begin @(posedge clk); wcnt = wcnt + 1; end
            check(nx_node_fault === 1'b1, "gap fault: node_fault raised in the idle gap");
            check(wcnt <= 8, "gap fault: node_fault within 8 cycles");
            repeat (3) @(posedge clk);
            check(nx_output_retired === 1'b1, "gap fault: output_retired stays high for the completed node");
            check(nx_idle === 1'b1, "gap fault: node_exec idle, so engine_quiescent lets the sequencer reach S_DISPATCH");
            // the sequencer sees the held fault at the next dispatch
            wait_job(100000);
            check(job_status == 2, "gap fault: fault IRQ at the next dispatch");
            apb_read(12'h01C, rd32);
            if (rd32[7:0] !== f_code) $display("INFO gap fault src=%0d node=%0d: FAULT_INFO=%h node_fault_code=%h seq_state=%0d cur=%0d", f_src, f_node, rd32, nx_node_fault_code, u_seq.u_csr.state, seq_cur_node);
            check(rd32[7:0] === f_code, "gap fault: FAULT_INFO cause");
            clear_inj;
            repeat (30) @(posedge clk);
            nfaults_ok = nfaults_ok + 1;
        end
    endtask
    // a child fault while a request of node_exec waits for ready (stalled channel): the valid must be dropped.  The
    // ready of the channel under test is held low for good (fp_hold), so only the fault drop of node_exec can end
    // the request (neither an accept nor the datapath reset, which the sequencer applies a few cycles later).
    integer fp_ch, fp_n;
    reg     fp_cond;
    always @* begin
        case (fp_ch)
            0: fp_cond = wl_req_valid && !wl_req_ready;
            1: fp_cond = sl_req_valid && !sl_req_ready;
            2: fp_cond = tw_req_valid && !tw_req_ready;
            3: fp_cond = rl_req_valid && !rl_req_ready;
            4: fp_cond = os_ctl_valid && !os_ctl_ready;
            default: fp_cond = 1'b0;
        endcase
    end
    task fault_pending_run;
        begin
            fp_hold = 5'd0;
            soft_reset;
            clear_inj;
            knobs_fast;
            fp_hold = 5'd1 << fp_ch;
            f_code = 8'h09;
            submit_job(2'd1, 8'd47, 16'h2C00 + fp_ch, 12'd1018, 20'h67140);
            wcnt = 0;
            while (!fp_cond && wcnt < 400000) begin @(posedge clk); wcnt = wcnt + 1; end
            check(wcnt < 400000, "pending fault: a stalled request was found");
            for (fp_n = 0; fp_n < 12; fp_n = fp_n + 1) begin
                @(posedge clk);
                check(fp_cond === 1'b1, "pending fault: the request stays pending on the held channel");
            end
            @(negedge clk);
            inj_canon = 1'b1;
            wcnt = 0;
            while (!nx_node_fault && wcnt < 200) begin @(posedge clk); wcnt = wcnt + 1; end
            check(nx_node_fault === 1'b1, "pending fault: node_fault raised");
            check(wcnt <= 8, "pending fault: node_fault within 8 cycles");
            repeat (2) @(posedge clk);
            check(!wl_req_valid && !sl_req_valid && !tw_req_valid && !rl_req_valid && !os_ctl_valid && !par_setup_valid,
                  "pending fault: the held request valid is dropped within two cycles of node_fault");
            wait_job(20000);
            check(job_status == 2, "pending fault: job stopped");
            clear_inj;
            fp_hold = 5'd0;
            knobs_fast;
            repeat (30) @(posedge clk);
            nfaults_ok = nfaults_ok + 1;
        end
    endtask
    // pre-armed faults: dispatch overrides (0x02) and record corruption (0x09)
    task fault_armed;
        input integer kind;        // 1 ovr_mode, 2 corrupt
        input integer val;
        input integer node;
        input integer model;
        input [7:0] code;
        begin
            soft_reset;
            clear_inj;
            knobs_fast;
            if (kind == 1) begin ovr_mode = val[3:0]; ovr_node = node[7:0]; end
            else           k_corrupt = val[3:0];
            submit_job(model[1:0], m_start(model), 16'h3000 + val, m_wrow(model), m_wpar(model));
            wait_job(100000);
            check(job_status == 2, "armed fault: fault IRQ");
            apb_read(12'h01C, rd32);
            if (rd32[7:0] !== code) $display("INFO armed fault kind=%0d val=%0d node=%0d: FAULT_INFO=%h node_fault_code=%h expected %h", kind, val, node, rd32, nx_node_fault_code, code);
            check(rd32[7:0] === code, "armed fault: FAULT_INFO cause");
            check(nx_node_fault === 1'b1 && nx_node_fault_code === code, "armed fault: node_fault code");
            clear_inj;
            repeat (30) @(posedge clk);
            nfaults_ok = nfaults_ok + 1;
        end
    endtask
    task recovery_job;
        begin
            soft_reset;
            clear_inj;
            knobs_fast;
            cmds_before = cmd_total;
            run_model_job(1, 600000);
            check_chain_done(1);
            check(cmd_total - cmds_before == m_cmds(1), "recovery after the fault: helmet job issues 145 commands");
        end
    endtask
    task scen_faults;
        begin
            scen_begin("faults");
            nfaults_ok = 0;
            // baseline durations of the helmet nodes
            knobs_fast;
            run_model_job(1, 600000);
            f_model = 1;
            fi = 32'h1234_5679;
            for (f_src = 1; f_src <= 20; f_src = f_src + 1) begin
                for (f_k = 0; f_k < 4; f_k = f_k + 1) begin
                    fi = fi ^ (fi << 13); fi = fi ^ (fi >> 17); fi = fi ^ (fi << 5);
                    if (f_src == 18) f_node = 58;
                    else case (f_k) 0: f_node = 47; 1: f_node = 50 + (fi % 4); 2: f_node = 54 + (fi % 4); default: f_node = 59; endcase
                    // offset inside the node: leave 30 cycles before the node end, at least 2 cycles in
                    f_off = 2 + (fi % ((node_dur[f_node] > 40) ? (node_dur[f_node] - 36) : 4));
                    fault_run;
                end
                if (f_src == 2 || f_src == 6 || f_src == 10 || f_src == 14 || f_src == 18 || f_src == 20) recovery_job;
            end
            // gap faults (after node_done, output_retired high), three sources
            for (f_k = 0; f_k < 3; f_k = f_k + 1) begin
                case (f_k) 0: begin f_src = 1; f_node = 50; end 1: begin f_src = 11; f_node = 53; end default: begin f_src = 7; f_node = 56; end endcase
                fault_gap_run;
            end
            // dispatch checks (0x02) on conv nodes of the helmet chain; OCR W check on the OCR chain
            fault_armed(1, 1, 49, 1, 8'h02);   // K
            fault_armed(1, 2, 49, 1, 8'h02);   // G
            fault_armed(1, 3, 49, 1, 8'h02);   // tile count
            fault_armed(1, 4, 49, 1, 8'h02);   // weight rows
            fault_armed(1, 5, 47, 1, 8'h02);   // STEM H not a multiple of 8
            fault_armed(1, 6, 82, 3, 8'h02);   // OCR W
            fault_armed(1, 7, 48, 1, 8'h02);   // stride
            fault_armed(1, 8, 50, 1, 8'h02);   // profile
            // record capture checks (0x09): node id, META layer, C/H/W, kind, K, rows, op
            fault_armed(2, 1, 0, 1, 8'h09);
            fault_armed(2, 2, 0, 1, 8'h09);
            fault_armed(2, 3, 0, 1, 8'h09);
            fault_armed(2, 4, 0, 1, 8'h09);
            fault_armed(2, 5, 0, 1, 8'h09);
            fault_armed(2, 6, 0, 1, 8'h09);
            fault_armed(2, 7, 0, 1, 8'h09);
            recovery_job;
            check(nfaults_ok == 20 * 4 + 3 + 8 + 7, "all fault runs executed");
            $display("INFO faults: %0d runs", nfaults_ok);
            scen_end("faults");
        end
    endtask
    // the first node is dispatched while the source loader is still in its init sweep (quiescent ignores it here; in
    // the system engine_quiescent includes sl_init_done): no pool free pulse and no load before sl_init_done (the
    // global source loader monitor), the job completes
    task scen_init;
        begin
            scen_begin("init");
            knobs_fast;
            k_init = 16'd1500; k_q_ign_init = 1'b1;
            soft_reset;
            cmds_before = cmd_total;
            submit_job(2'd1, m_start(1), 16'h5000, m_wrow(1), m_wpar(1));
            wcnt = 0;
            while (!seq_disp_valid && wcnt < 1000) begin @(posedge clk); wcnt = wcnt + 1; end
            check(seq_disp_valid === 1'b1, "init sweep: the first node is dispatched");
            check(sl_init_done === 1'b0, "init sweep: the dispatch happens while the loader is still sweeping");
            wait_job(600000);
            check(job_status == 1, "init sweep: the job completes");
            check(fault_info === 15'd0, "init sweep: no fault");
            check_chain_done(1);
            check(cmd_total - cmds_before == m_cmds(1), "init sweep: helmet commands issued");
            knobs_fast;
            scen_end("init");
        end
    endtask
    // a child fault while a request waits for ready on each stalled channel (wl, sl, tw, rl, os store control)
    task scen_pending;
        begin
            scen_begin("pending");
            nfaults_ok = 0;
            for (fp_ch = 0; fp_ch < 5; fp_ch = fp_ch + 1) fault_pending_run;
            recovery_job;
            check(nfaults_ok == 5, "all pending-fault runs executed");
            $display("INFO pending: %0d runs", nfaults_ok);
            scen_end("pending");
        end
    endtask

    // ------------------------------------------------------------------ datapath reset in every FSM state
    integer  rs_fsm, rs_state, rs_skip, rs_k;
    reg      rs_arm;
    reg      rs_hit;
    integer  rs_cnt;
    reg [31:0] cov_x, cov_r, cov_ws, cov_cs, cov_oc, cov_rs, cov_pg;
    reg [4:0] probe;
    always @* begin
        case (rs_fsm)
            0: probe = {2'd0, u_nx.x_q};
            1: probe = u_nx.r_q;
            2: probe = {1'b0, u_nx.ws_q};
            3: probe = {2'd0, u_nx.cs_q};
            4: probe = {3'd0, u_nx.oc_q};
            5: probe = {3'd0, u_nx.rs_q};
            default: probe = {3'd0, u_nx.pg_st_q};
        endcase
    end
    integer rst_hold;
    always @(negedge clk) begin
        if (rs_arm && !rs_hit && rok && (probe === rs_state[4:0])) begin
            if (rs_cnt >= rs_skip) begin
                tb_rst_inj <= 1'b1;
                rs_hit     <= 1'b1;
                rst_hold   <= 10;
                case (rs_fsm)
                    0: cov_x[rs_state]  <= 1'b1;
                    1: cov_r[rs_state]  <= 1'b1;
                    2: cov_ws[rs_state] <= 1'b1;
                    3: cov_cs[rs_state] <= 1'b1;
                    4: cov_oc[rs_state] <= 1'b1;
                    5: cov_rs[rs_state] <= 1'b1;
                    default: cov_pg[rs_state] <= 1'b1;
                endcase
            end
            rs_cnt <= rs_cnt + 1;
        end
        if (rst_hold > 0) begin
            rst_hold <= rst_hold - 1;
            if (rst_hold == 1) tb_rst_inj <= 1'b0;
        end
    end
    task reset_at_state;           // run a helmet job, hit a datapath reset in (fsm, state), check, recover
        input integer fsm;
        input integer state;
        input integer skip;
        input integer variant;     // 0 normal, 1 wrong start node (stale), 2 lost job_start
        begin
            soft_reset;
            clear_inj;
            knobs_fast;
            // the variants provoke the no-prefetch / stale-prefetch paths on purpose: no prefetch check in these runs
            if (variant == 1) begin jstart_ovr_en = 1'b1; jstart_ovr = 8'd48; chk_pf_en = 1'b0; end
            if (variant == 2) begin jstart_mask = 1'b1; chk_pf_en = 1'b0; end
            rs_fsm = fsm; rs_state = state; rs_skip = skip; rs_cnt = 0; rs_hit = 1'b0; rs_arm = 1'b1;
            submit_job(2'd1, 8'd47, 16'h4000 + state, 12'd1018, 20'h67140);
            wcnt = 0;
            while (!rs_hit && wcnt < 200000) begin @(posedge clk); wcnt = wcnt + 1; end
            check(rs_hit, "reset scenario: the state was reached");
            rs_arm = 1'b0;
            repeat (6) @(posedge clk);
            // inside the reset window every control output is at its reset value
            check(!disp_ready && !rl_req_valid && !wl_req_valid && !sl_req_valid && !os_ctl_valid && !tw_req_valid &&
                  !par_setup_valid && !par_release_valid && !nc_start && !nx_node_fault && !nx_output_retired &&
                  !nx_node_done && !nx_engine_progress && !perf_valid, "reset: every control output at its reset value");
            check(nx_idle === 1'b1, "reset: node_exec idle inside the reset window");
            check(u_nx.x_q == 3'd0 && u_nx.r_q == 5'd0 && u_nx.ws_q == 4'd0 && u_nx.cs_q == 3'd0 && u_nx.oc_q == 2'd0 &&
                  u_nx.rs_q == 2'd0 && u_nx.act_q === 1'b0, "reset: every engine in its idle state");
            repeat (8) @(posedge clk);
            clear_inj;
            chk_pf_en = 1'b1;
            // the sequencer still runs the old job: reset it as well and run a clean job
            soft_reset;
            cmds_before = cmd_total;
            run_model_job(1, 600000);
            check_chain_done(1);
            check(cmd_total - cmds_before == m_cmds(1), "reset: recovery job issues 145 commands");
        end
    endtask
    task scen_resets;
        begin
            scen_begin("resets");
            cov_x = 0; cov_r = 0; cov_ws = 0; cov_cs = 0; cov_oc = 0; cov_rs = 0; cov_pg = 0; rst_hold = 0;
            rs_arm = 1'b0; rs_hit = 1'b0; rs_cnt = 0;
            knobs_fast;
            // X engine (6), R engine (20), WS (10), checks (5), store op (3), record (4), page table (4)
            for (rs_k = 0; rs_k < 6; rs_k = rs_k + 1)  reset_at_state(0, rs_k, rs_k % 3, 0);
            for (rs_k = 0; rs_k < 21; rs_k = rs_k + 1) if (rs_k != 18) reset_at_state(1, rs_k, rs_k % 3, 0);
            for (rs_k = 0; rs_k < 10; rs_k = rs_k + 1) reset_at_state(2, rs_k, rs_k % 2, 0);
            for (rs_k = 0; rs_k < 5; rs_k = rs_k + 1)  reset_at_state(3, rs_k, 0, 0);
            for (rs_k = 0; rs_k < 3; rs_k = rs_k + 1)  reset_at_state(4, rs_k, rs_k % 4, 0);
            reset_at_state(5, 0, 5, 0);
            reset_at_state(5, 1, 0, 0);
            reset_at_state(5, 2, 0, 2);
            reset_at_state(5, 3, 0, 1);
            for (rs_k = 0; rs_k < 4; rs_k = rs_k + 1)  reset_at_state(6, rs_k, 0, 0);
            $display("INFO reset coverage: x=%b r=%b ws=%b cs=%b oc=%b rs=%b pg=%b", cov_x[5:0], cov_r[20:0], cov_ws[9:0], cov_cs[4:0], cov_oc[2:0], cov_rs[3:0], cov_pg[3:0]);
            check(cov_x[5:0] === 6'b111111, "reset coverage: every X engine state");
            check((cov_r[20:0] | 21'h040000) === 21'h1FFFFF, "reset coverage: every R engine state");
            check(cov_ws[9:0] === 10'h3FF, "reset coverage: every WS state");
            check(cov_cs[4:0] === 5'h1F, "reset coverage: every dispatch-check state");
            check(cov_oc[2:0] === 3'h7, "reset coverage: every store-op state");
            check(cov_rs[3:0] === 4'hF, "reset coverage: every record state");
            check(cov_pg[3:0] === 4'hF, "reset coverage: every page-table state");
            scen_end("resets");
        end
    endtask

    initial begin : main_seq
        reg [255:0] dummy;
        psel = 0; penable = 0; pwrite = 0; paddr = 0; pwdata = 0;
        host_valid = 0; host_is_param = 0; host_index = 0; host_wdata = 0;
        jstart_mask = 0; echo_delay = 0; ovr_mode = 0; ovr_node = 0; k_corrupt = 0;
        x_chk_en = 1'b0; mon_off = 1'b0; mon_fault_mode = 1'b0; seen_fault = 1'b0;
        cur_node = 0; cmd_in_node = 0; tw_seq = 0; sl_seq = 0; pf_seq = 0; rel_seq = 0; unit_done_cnt = 0; free_cnt = 0; os_seq = 0;
        clear_inj;
        knobs_fast;
        repeat (6) @(posedge clk);
        #1 rst_n = 1'b1;
        repeat (20) @(posedge clk);
        csr_enable;
        load_program;
        x_chk_en = 1'b1;
        // engine_progress is real work only: silent while the engine is idle
        pf0 = prog_cnt;
        repeat (3000) @(posedge clk);
        check(prog_cnt == pf0, "engine_progress: no synthetic pulses while idle (3000 cycles)");
        run_scenarios;
        repeat (20) @(posedge clk);
        $display("INFO stats: commands compared=%0d tc_cmds=%0d tw_jobs=%0d sl_jobs=%0d wl_load=%0d wl_param=%0d wl_rel=%0d nc_jobs=%0d rl_req=%0d rl_bundle=%0d node_done=%0d cycles=%0d",
                 cmds_checked, tc_cmd_cnt, tw_n_jobs, sl_n_jobs, wl_n_load, wl_n_param, wl_n_rel, nc_n_jobs, rl_n_req, rl_n_bundle, ndone_cnt, cyc);
        $display("INFO timing maxima (cycles): release_ready->release_valid %0d (req 2), done->SEAL %0d (req 3), SEAL reply->tw job %0d (req 3), idle->setup %0d (req 3), last ack->node_done %0d (req 40)",
                 max_rel, max_seal, max_tw, max_gap, max_done);
        if (errors == 0) begin
            $display("TB_P10_NODE_EXEC: PASS checks=%0d errors=0", checks);
            $finish;
        end else begin
            $display("TB_P10_NODE_EXEC: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_NODE_EXEC: FAIL");
        end
    end

    reg [511:0] scen_arg;
    reg         have_scen;
    function has;
        input [255:0] name;
        integer i, j, nl, hl;
        reg ok;
        begin
            has = !have_scen;
            nl = 0;
            for (i = 0; i < 32; i = i + 1) if (name[8 * i +: 8] != 8'd0) nl = i + 1;
            hl = 64;
            for (i = 0; i + nl <= hl; i = i + 1) begin
                ok = 1'b1;
                for (j = 0; j < nl; j = j + 1)
                    if (scen_arg[8 * (i + nl - 1 - j) +: 8] != name[8 * (nl - 1 - j) +: 8]) ok = 1'b0;
                if (ok) has = 1'b1;
            end
        end
    endfunction
    task run_scenarios;
        begin
            have_scen = $value$plusargs("SCEN=%s", scen_arg);
            if (has("smoke"))     scen_smoke;
            if (has("handshake")) scen_handshake;
            if (has("prefetch"))  scen_prefetch;
            if (has("random"))    scen_random;
            if (has("order"))     scen_order;
            if (has("realrl"))    scen_realrl;
            if (has("faults"))    scen_faults;
            if (has("pending"))   scen_pending;
            if (has("init"))      scen_init;
            if (has("resets"))    scen_resets;
            if (has("full"))      scen_full;
        end
    endtask

    // global watchdog
    initial begin
        #2000000000;
        $display("TB_P10_NODE_EXEC: FAIL global timeout");
        $fatal(1, "TB_P10_NODE_EXEC: FAIL timeout");
    end
endmodule
