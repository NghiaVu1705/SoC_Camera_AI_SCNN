// Golden-fed canonical conv-flow TB (Verification plan VC-01b, second part).
// Same wiring as tb_flow.v: the UNMODIFIED canonical parent adapter + tile controller + source hub +
// weight bank + shared numeric domain on the vendor BSRAM model, with a synchronous integration FSM
// (posedge, nonblocking) that plays loader and executor.  What is new here:
//   * the stimulus comes from gen_gold.py: the real command/proof records of the P10 bundle, the real
//     weight rows of the bundle, source patches cut from the golden tensors, expected = golden tensor;
//   * many commands per run (tile x group sweeps), vector directory from +vec=<dir> (a missing plusarg
//     or file is a FAIL), optional +dump=<file> with every output pixel written;
//   * the scoreboard compares the 12 S32 lanes of every pixel with the golden tile AND checks every
//     field of the output record that the output store relies on (local index, plane index, mask,
//     format, destination/context tags, rq/mac tag, job, lease, claim, corr) against the command, the
//     done record (job, plan base, MAC inputs, pixels, useful bytes) and the MAC input count (pixels x K);
//   * runtime variants (plusargs, one compiled image serves all): sink backpressure, source/weight
//     skewed returns (random gaps and start delays on valid/ready pairs), RQ request throttle and
//     sink watermark (RQ credit sweep 0..7), independent credit accounting;
//   * explicit coverage counters: 18 controller phases x 4 profiles, phase arcs, RQ credit histogram,
//     profile flavours (S1 / gray / edge8 / strides), printed as GOLD: COV lines;
//   * the wiring-bug variants of tb_flow.v are kept so the six negative variants can be replayed on real
//     nodes; all of them are runtime plusargs now (+quiesc=1|2 +candzero=1 +outphase=1 +swapdw=1 +pf=1) so
//     one compiled image serves them; BULK256 changes the weight-bank module and stays a compile define.
// Plusargs: +vec=<dir> (manifest.hex cmd.hex proof.hex wt.hex src.hex exp.hex)   +dump=<file>
//   +sink=<m> +src=<m> +wt=<m> +wtreq=<m> +rq=<m> +ret=<m>   gate modes 0 open, 1 random 1/2, 2 random 1/8,
//        3 burst (+blo=<n> closed cycles, +bhi=<n> open cycles), 4 start delay (+srcdly, +wtdly; src/wt only),
//        for rq: 2 = credit ceiling +rqlim=<1..7>; for sink: 5 = watermark +sinkwm=<1..7> (the sink is held until the
//        RQ occupancy reaches the watermark; it also opens after 64 cycles without a new RQ request and in DRAIN)
//        (mode 4: the first response of each command is held for the delay after it first appears)
//   +seed=<n> +wd=<cycles without progress> +maxcyc=<n> +verbose=1
//   wiring variants: +quiesc=1 (K-gated rq_empty, eits_engine_top_full.v:586) +quiesc=2 (credit count + array
//   busy) +candzero=1 (candidate ports tied 0) +outphase=1 (out_phase hardwired FILL) +swapdw=1 (sh2/sw2 swapped)
//   +pf=1 (prefetch the other pool while a command computes)
// Every FAIL verdict ends in $fatal(1); PASS ends in $finish.
`timescale 1ns/1ps
`ifndef NCMD_MAX
`define NCMD_MAX 128
`endif
`ifndef SRC_MAX
`define SRC_MAX 40960
`endif
`ifndef EXP_MAX
`define EXP_MAX 16384
`endif
module tb_flow_gold;
    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #5 clk = ~clk;
    GSR GSR (.GSRI(1'b1));

    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    // ------------------------------------------------------------ plusargs
    string vec_dir, dump_file, path_s;
    integer p_sink, p_src, p_wt, p_wtreq, p_rq, p_ret;
    integer p_srcdly, p_wtdly, p_rqlim, p_sinkwm, p_blo, p_bhi, p_seed, p_wd, p_maxcyc, p_verbose;
    integer p_quiesc, p_candzero, p_outphase, p_swapdw, p_pf;
    integer fd_dump;
    task automatic must_open(input string path);
        integer fd;
        begin
            fd = $fopen(path, "r");
            if (fd == 0) begin
                $display("GOLD: FAIL missing vector file %s", path);
                $fatal(1, "GOLD: verdict FAIL");
            end
            $fclose(fd);
        end
    endtask

    // ------------------------------------------------------------ stimulus
    // manifest: [0]=ncmd [1]=node id [2]=total expected pixels, then per command i (8 + 4*i):
    //           src offset (beats), src beats (0 = reuse the pool), expected offset (pixels), pixels
    reg [31:0]   manifest [0:8+4*`NCMD_MAX-1];
    reg [3311:0] cmd_mem [0:`NCMD_MAX-1];
    reg [2551:0] proof_mem [0:`NCMD_MAX-1];
    reg [31:0]   wt_mem [0:24575];
    reg [871:0]  src_mem [0:`SRC_MAX-1];
    reg [383:0]  exp_mem [0:`EXP_MAX-1];
    integer ncmd, node_id;
    reg [7:0] cmd_idx;
    wire [3311:0] cur_cmd = cmd_mem[cmd_idx];
    wire [2548:0] cur_proof = proof_mem[cmd_idx][2548:0];
    wire [31:0] cur_src_off = manifest[8 + 4*cmd_idx];
    wire [31:0] cur_src_n   = manifest[9 + 4*cmd_idx];
    wire [31:0] cur_exp_off = manifest[10 + 4*cmd_idx];
    wire        cur_pool = cur_cmd[1763];
    wire [63:0] cur_gen  = cur_cmd[1827:1764];
    wire [334:0] cur_desc = cur_cmd[2555:2221];
    wire [8:0]  cur_pixels = cur_desc[224:216];

    // ------------------------------------------------------------ wires
    // parent <-> tile controller
    reg          setup_valid, proof_valid, release_valid;
    wire         setup_ready, release_ready;
    wire         par_cmd_valid, par_cmd_registry_valid, par_plan_valid, par_plan_certified;
    wire [3311:0] par_cmd;
    wire [284:0] par_plan;
    wire         tc_cmd_ready, tc_cand_cmd_ready, tc_plan_ready, tc_cand_plan_ready;
    wire [3311:0] tc_retained;
    wire         tc_done_valid, tc_cand_done_valid;
    wire [148:0] tc_done_record;
    wire         par_obs_W, par_obs_O;
    wire [7:0]   par_obs_code;
    wire [1:0]   par_phase;
    // tile controller <-> hub
    wire         src_ctl_valid, src_ctl_ready, src_ctl_rsp_valid, src_ctl_rsp_ready;
    wire [238:0] src_ctl_record;
    wire [164:0] src_ctl_rsp_record;
    wire         src_dense_valid, src_dense_ready;
    wire [205:0] src_dense_record;
    wire         hub_rsp_valid, hub_rsp_ready;      // hub side of the source response
    wire         src_rsp_valid, src_rsp_ready;      // tile controller side (after the skew gate)
    wire [1873:0] src_rsp_record;
    wire [1:0]   hub_ctl_rsp_type, hub_ctl_rsp_kind, hub_rsp_kind;
    wire         hub_ctl_rsp_pool, hub_rsp_pool;
    wire [63:0]  hub_ctl_rsp_lease, hub_ctl_rsp_job, hub_rsp_lease, hub_rsp_job;
    wire [31:0]  hub_ctl_rsp_corr, hub_rsp_tag;
    wire [127:0] hub_rsp_shared;
    wire [1535:0] hub_rsp_dw;
    wire [15:0]  hub_rsp_dense_tail;
    wire [11:0]  hub_rsp_dw_tail;
    wire [3:0]   hub_rsp_y;
    wire [4:0]   hub_rsp_x;
    wire [5:0]   hub_rsp_k;
    wire         hub_rsp_first, hub_rsp_last, hub_rsp_gray, hub_rsp_edge8;
    wire         hub_fault;
    wire [3:0]   hub_fault_code;
    reg  [1:0]   pool_mode_known, pool_mode_load, pool_lease_active, pool_loaded;
    reg  [127:0] pool_generation;
    reg          hub_load_valid;
    wire         hub_load_ready;
    reg  [31:0]  beat_idx, beat_end;
    wire [871:0] cur_beat = src_mem[beat_idx];
    wire [1:0]   beat_be   = cur_beat[865:864];
    wire [31:0]  beat_ce   = cur_beat[863:832];
    wire [319:0] beat_rows = cur_beat[831:512];
    wire [511:0] beat_data = cur_beat[511:0];
    reg          load_pool_r;
    wire [63:0]  hub_load_ce = !hub_load_valid ? 64'd0
                               : (load_pool_r ? {beat_ce, 32'd0} : {32'd0, beat_ce});
    wire [639:0] hub_load_row = load_pool_r ? {beat_rows, 320'd0} : {320'd0, beat_rows};
    wire [1023:0] hub_load_data = load_pool_r ? {beat_data, 512'd0} : {512'd0, beat_data};
    // tile controller <-> weight bank
    wire         wt_rd_valid, wt_rd_ready, wb_rd_valid_g, wb_rd_ready;
    wire         wt_rsp_valid, wt_rsp_ready, wb_rsp_valid, wb_rsp_ready;
    wire [105:0] wt_rd_record;
    wire [1645:0] wt_rsp_record;
    reg          wb_cmd_valid;
    wire         wb_cmd_ready;
    reg  [1:0]   wb_cmd_op;
    wire         wb_cmd_rsp_valid;
    reg          wb_cmd_rsp_ready;
    wire [1:0]   wb_cmd_rsp_op;
    wire [3:0]   wb_cmd_rsp_error;
    reg          wb_load_valid;
    wire         wb_load_ready;
    reg  [15:0]  wt_idx;
    wire         wb_load_done_valid;
    reg          wb_load_done_ready;
    wire [3:0]   wb_load_done_error;
    wire [31:0]  wb_rd_rsp_owner, wb_rd_rsp_layer, wb_rd_rsp_tag;
    wire [9:0]   wb_rd_rsp_row;
    wire [3:0]   wb_rd_rsp_error;
    wire [1535:0] wb_rd_rsp_weights;
    wire [2:0]   wb_state;
    wire         wb_owned, wb_layer_valid;
    wire [31:0]  wb_owner_tag, wb_layer_tag;
    wire [9:0]   wb_alloc_rows;
    reg  [63:0]  weight_lease_r;
    wire [9:0]   w_rows  = cmd_mem[0][1713:1704];
    wire [15:0]  w_words = {6'd0, w_rows} * 16'd48;
    wire [31:0]  w_owner = cmd_mem[0][1671:1640];
    wire [31:0]  w_layer = cmd_mem[0][1703:1672];
    // tile controller <-> numeric domain
    wire         num_owner_cmd_valid, num_owner_cmd_ready;
    wire [1:0]   num_owner_cmd_op, num_owner_cmd_producer;
    wire [63:0]  num_owner_cmd_lease, num_owner_cmd_job;
    wire [31:0]  num_owner_cmd_tag;
    wire         num_owner_cmd_registry_valid, num_owner_cmd_quiescent;
    wire [511:0] num_owner_cmd_ref_bundle;
    wire [6:0]   num_owner_cmd_ref_avail;
    wire         num_owner_cmd_ref_valid;
    wire         conv_join_drained;
    wire         num_ctx_valid, num_ctx_ready, num_cand_ctx_ready;
    wire [1:0]   num_ctx_producer;
    wire [31:0]  num_ctx_context_tag, num_ctx_dst_tag;
    wire [7:0]   num_ctx_channels;
    wire [15:0]  num_ctx_plane;
    wire         num_rq_upstream_fault;
    wire         num_mac_ctx_valid, num_mac_ctx_ready, num_cand_mac_ctx_ready;
    wire [383:0] num_mac_ctx_bias;
    wire         num_mac_in_valid, num_mac_in_ready, num_cand_mac_in_ready;
    wire [1535:0] num_mac_in_activation, num_mac_in_weight;
    wire         num_mac_in_first, num_mac_in_last;
    wire [31:0]  num_mac_in_tag;
    wire         num_mac_out_valid, num_mac_out_ready, num_cand_mac_out_valid;
    wire [383:0] num_mac_out_acc, num_mac_out_lane_tag;
    wire [11:0]  num_mac_out_error;
    wire [31:0]  num_mac_out_tag;
    wire         num_mac_busy, num_mac_coherence_fault;
    wire         rq_req_valid, rq_req_ready, rq_cand_req_ready;     // tile controller side
    wire         nd_rq_req_valid, nd_rq_req_ready, nd_rq_cand_req_ready;   // numeric domain side
    wire [1:0]   rq_req_kind;
    wire [31:0]  rq_req_txn, rq_req_src;
    wire [11:0]  rq_req_mask, rq_req_relu, rq_req_src_err;
    wire [15:0]  rq_req_pixel;
    wire [7:0]   rq_req_base;
    wire [383:0] rq_req_acc;
    wire [287:0] rq_req_mult;
    wire [71:0]  rq_req_shift;
    wire         rq_rsp_valid, rq_cand_rsp_valid, rq_rsp_ready;
    wire [189:0] rq_rsp_meta;
    wire [383:0] rq_rsp_payload;
    wire [11:0]  rq_rsp_error;
    wire         nd_owner_valid, nd_owner_ref_valid, nd_pub_valid, nd_fresh;
    wire [1:0]   nd_owner_producer, nd_pub_producer;
    wire [63:0]  nd_owner_lease, nd_owner_job;
    wire [31:0]  nd_owner_tag, nd_pub_ctx, nd_pub_dst;
    wire [511:0] nd_owner_ref_bundle;
    wire [6:0]   nd_owner_ref_avail;
    wire [7:0]   nd_pub_channels;
    wire [15:0]  nd_pub_plane;
    wire [2:0]   nd_rq_credits;
    wire         nd_rq_empty, nd_rq_fault, nd_rq_coh;
    wire         nd_owner_obs_W, nd_owner_obs_O, nd_rq_obs_W, nd_rq_obs_O;
    wire [7:0]   nd_owner_obs_code, nd_rq_obs_code;
    // output sink
    wire         out_write_valid;
    wire [723:0] out_write_record;
    wire         weight_retire_valid;
    wire         tc_obs_W, tc_obs_O;
    wire [7:0]   tc_obs_code;
    reg  [8:0]   written;

    // ------------------------------------------------------------ dynamic records
    wire [135:0] pool_status = {pool_generation, pool_mode_known, pool_loaded,
                                pool_mode_load, pool_lease_active};
    wire [142:0] weight_binding = {weight_lease_r, wb_alloc_rows, wb_layer_valid,
                                   wb_layer_tag, wb_owner_tag, wb_owned, wb_state};
    // +outphase=1: eits_engine_top_full.v:1130 hardwires FILL
    wire [3:0]   out_phase = (p_outphase != 0 || written < cur_pixels) ? 4'd2 : 4'd3;
    wire [532:0] output_binding = {cur_desc, cur_cmd[2220:2189], cur_cmd[2188:2157],
                                   cur_cmd[63:0], cur_cmd[2156:2093], out_phase, 2'd2};
    wire [682:0] num_owner_status = {nd_owner_ref_valid, nd_owner_ref_avail,
        nd_owner_ref_bundle, nd_owner_tag, nd_owner_job, nd_owner_lease,
        nd_owner_producer, nd_owner_valid};
    wire [90:0]  num_publication = {nd_pub_plane, nd_pub_channels, nd_pub_dst,
        nd_pub_ctx, nd_pub_producer, nd_pub_valid};

    assign src_ctl_rsp_record = {hub_ctl_rsp_corr, hub_ctl_rsp_job, hub_ctl_rsp_lease,
                                 hub_ctl_rsp_kind, hub_ctl_rsp_pool, hub_ctl_rsp_type};
    assign src_rsp_record = {hub_rsp_tag, hub_rsp_edge8, hub_rsp_gray, hub_rsp_last,
        hub_rsp_first, hub_rsp_k, hub_rsp_x, hub_rsp_y, hub_rsp_dw_tail,
        hub_rsp_dense_tail, hub_rsp_dw, hub_rsp_shared, hub_rsp_job, hub_rsp_lease,
        hub_rsp_pool, hub_rsp_kind};
    assign wt_rsp_record = {wb_rd_rsp_weights, wb_rd_rsp_error, wb_rd_rsp_tag,
                            wb_rd_rsp_row, wb_rd_rsp_layer, wb_rd_rsp_owner};

    // +quiesc=1: the expression eits_engine_top_full.v:586 intends (K-gated rq_empty);
    // +quiesc=2: K-independent alternative, registered credit count + array busy
    wire numeric_quiescent = (p_quiesc == 1) ? (nd_rq_empty && !num_mac_busy && !nd_rq_fault)
                           : (p_quiesc == 2) ? ((nd_rq_credits == 3'd0) && !num_mac_busy) : 1'b1;
    // +candzero=1: what eits_engine_top_full.v does today (candidate ports tied to 0)
    wire cand_en = (p_candzero == 0);

    // ------------------------------------------------------------ gates (backpressure / skew)
    // Every gate is applied identically to the valid/ready pair of one handshake and to its candidate
    // copy, so both sides of the handshake and the controller's own consistency checks see one and
    // the same transfer.  Gates are pure functions of registered TB state and of registered DUT state.
    reg [31:0] lf_sink, lf_src, lf_wt, lf_wtreq, lf_rq, lf_ret;
    reg [15:0] bc_sink, bc_src, bc_wt, bc_wtreq, bc_rq, bc_ret;
    reg [15:0] since_data;
    reg [15:0] since_src, since_wt;      // cycles since the first valid of the source / weight response of this command
    reg        src_seen, wt_seen;
    reg        sink_drain_q;
    reg [7:0]  rq_idle;       // cycles since the last accepted RQ request (saturating); frees the watermark sink
    function [31:0] xs32(input [31:0] x0);
        reg [31:0] x;
        begin
            x = x0;
            x = x ^ (x << 13);
            x = x ^ (x >> 17);
            x = x ^ (x << 5);
            xs32 = x;
        end
    endfunction
    // open(mode, lfsr, burst counter, cycles since data phase start, start delay, burst closed length)
    function gate_open(input integer mode, input [31:0] lf, input [15:0] bc, input [15:0] since,
                       input integer dly, input integer blo);
        begin
            case (mode)
                0: gate_open = 1'b1;
                1: gate_open = (lf[11:8] < 4'd8);
                2: gate_open = (lf[11:8] < 4'd2);
                3: gate_open = (bc >= blo[15:0]);
                4: gate_open = (since >= dly[15:0]);
                default: gate_open = 1'b1;
            endcase
        end
    endfunction
    // mode 4 (start delay): the first response of every command is held back for +srcdly / +wtdly cycles after it
    // first appears, so the delay is exercised for every profile whatever its formatter latency is
    wire g_src    = gate_open(p_src,    lf_src,    bc_src,    since_src,  p_srcdly, p_blo);
    wire g_wt     = gate_open(p_wt,     lf_wt,     bc_wt,     since_wt,   p_wtdly,  p_blo);
    wire g_wtreq  = gate_open(p_wtreq,  lf_wtreq,  bc_wtreq,  since_data, 0,        p_blo);
    wire g_ret    = gate_open(p_ret,    lf_ret,    bc_ret,    since_data, 0,        p_blo);
    // sink mode 5: watermark - hold the sink until the RQ occupancy reaches +sinkwm, then drain it to 0.  The
    // occupancy a request stream can build is limited by its spacing (a stalled five-stage shift register keeps the
    // gaps between its entries: K=1 reaches 7, K=2 reaches 5, K=8 and K=40 reach 3), so the sink is also opened
    // when the producer has been idle for 64 cycles and during DRAIN - a short tile cannot deadlock the run
    wire g_sink   = (p_sink == 5) ? (sink_drain_q || (nd_rq_credits >= p_sinkwm[2:0])
                                     || (u_tc.phase_q == 5'd10) || (rq_idle >= 8'd64))
                                  : gate_open(p_sink, lf_sink, bc_sink, since_data, 0, p_blo);
    // rq mode 2: credit ceiling - the request path closes while the RQ holds +rqlim transactions
    wire g_rq     = (p_rq == 2) ? (nd_rq_credits < p_rqlim[2:0])
                                : gate_open(p_rq, lf_rq, bc_rq, since_data, 0, p_blo);

    // gate state: xorshift32 per gate (fixed seeds from +seed), burst counters with distinct phases
    wire [15:0] burst_period = p_blo[15:0] + p_bhi[15:0];
    always @(posedge clk) begin
        if (!rst_n) begin
            lf_sink  <= (32'h2545F491 ^ (p_seed * 32'h9E3779B1)) | 32'd1;
            lf_src   <= (32'h4F1BBCDC ^ (p_seed * 32'h85EBCA6B)) | 32'd1;
            lf_wt    <= (32'h6C8E9CF5 ^ (p_seed * 32'hC2B2AE35)) | 32'd1;
            lf_wtreq <= (32'h1B873593 ^ (p_seed * 32'h27D4EB2F)) | 32'd1;
            lf_rq    <= (32'hCC9E2D51 ^ (p_seed * 32'h165667B1)) | 32'd1;
            lf_ret   <= (32'hE6546B64 ^ (p_seed * 32'hD3A2646C)) | 32'd1;
            bc_sink <= 16'd0; bc_src <= 16'd5; bc_wt <= 16'd11; bc_wtreq <= 16'd17;
            bc_rq <= 16'd23; bc_ret <= 16'd29;
            since_data <= 16'd0; since_src <= 16'd0; since_wt <= 16'd0; src_seen <= 1'b0; wt_seen <= 1'b0;
            sink_drain_q <= 1'b0; rq_idle <= 8'd0;
        end else begin
            if (nd_rq_req_valid && nd_rq_req_ready) rq_idle <= 8'd0;
            else if (rq_idle != 8'hFF) rq_idle <= rq_idle + 8'd1;
            lf_sink <= xs32(lf_sink); lf_src <= xs32(lf_src); lf_wt <= xs32(lf_wt);
            lf_wtreq <= xs32(lf_wtreq); lf_rq <= xs32(lf_rq); lf_ret <= xs32(lf_ret);
            bc_sink  <= (bc_sink  + 16'd1 >= burst_period) ? 16'd0 : bc_sink  + 16'd1;
            bc_src   <= (bc_src   + 16'd1 >= burst_period) ? 16'd0 : bc_src   + 16'd1;
            bc_wt    <= (bc_wt    + 16'd1 >= burst_period) ? 16'd0 : bc_wt    + 16'd1;
            bc_wtreq <= (bc_wtreq + 16'd1 >= burst_period) ? 16'd0 : bc_wtreq + 16'd1;
            bc_rq    <= (bc_rq    + 16'd1 >= burst_period) ? 16'd0 : bc_rq    + 16'd1;
            bc_ret   <= (bc_ret   + 16'd1 >= burst_period) ? 16'd0 : bc_ret   + 16'd1;
            if (u_tc.phase_q == 5'd9 || u_tc.phase_q == 5'd10) begin
                if (since_data != 16'hFFFF) since_data <= since_data + 16'd1;
                if (hub_rsp_valid) src_seen <= 1'b1;
                if ((src_seen || hub_rsp_valid) && since_src != 16'hFFFF) since_src <= since_src + 16'd1;
                if (wb_rsp_valid) wt_seen <= 1'b1;
                if ((wt_seen || wb_rsp_valid) && since_wt != 16'hFFFF) since_wt <= since_wt + 16'd1;
            end else begin
                since_data <= 16'd0; since_src <= 16'd0; since_wt <= 16'd0; src_seen <= 1'b0; wt_seen <= 1'b0;
            end
            if (nd_rq_credits >= p_sinkwm[2:0]) sink_drain_q <= 1'b1;
            else if (nd_rq_credits == 3'd0) sink_drain_q <= 1'b0;
        end
    end

    // source response: hub -> gate -> tile controller
    assign src_rsp_valid = hub_rsp_valid && g_src;
    assign hub_rsp_ready = src_rsp_ready && g_src;
    // weight response: weight bank -> gate -> tile controller; weight read request: tile controller -> gate -> bank
    assign wt_rsp_valid  = wb_rsp_valid && g_wt;
    assign wb_rsp_ready  = wt_rsp_ready && g_wt;
    assign wb_rd_valid_g = wt_rd_valid && g_wtreq;
    assign wt_rd_ready   = wb_rd_ready && g_wtreq;
    // RQ request: tile controller -> gate -> numeric domain
    assign nd_rq_req_valid = rq_req_valid && g_rq;
    assign rq_req_ready    = nd_rq_req_ready && g_rq;
    assign rq_cand_req_ready = nd_rq_cand_req_ready && g_rq;
    // sink (output write) and weight-retire consumers
    wire sink_rdy = g_sink;
    wire retire_rdy = g_ret;

    // ------------------------------------------------------------ canonical DUTs
    eits_conv_parent_adapter u_par (
        .clk(clk), .rst_n(rst_n), .guard_failed(1'b0), .guard_kill(1'b0),
        .setup_valid(setup_valid), .setup_command(cur_cmd),
        .proof_valid(proof_valid), .proof_record(cur_proof),
        .conv_cmd_ready(tc_cmd_ready), .conv_candidate_cmd_ready(tc_cand_cmd_ready),
        .conv_retained_command(tc_retained),
        .conv_plan_ready(tc_plan_ready), .conv_candidate_plan_ready(tc_cand_plan_ready),
        .conv_done_valid(tc_done_valid), .conv_candidate_done_valid(tc_cand_done_valid),
        .conv_done_ready(1'b1), .conv_done_record(tc_done_record),
        .parent_source_status(pool_status), .parent_weight_bind(weight_binding),
        .parent_output_bind(output_binding),
        .parent_weight_read_reserved(1'b1), .parent_output_fill_reserved(1'b1),
        .parent_numeric_registry_verified(1'b1), .parent_numeric_quiescent(1'b1),
        .parent_hub_empty_raw(1'b1), .parent_weight_read_idle_raw(1'b1),
        .release_valid(release_valid), .release_record({6'h3f, 32'd0, cur_proof}),
        .setup_ready(setup_ready), .candidate_setup_ready(),
        .conv_cmd_valid(par_cmd_valid), .conv_cmd_record(par_cmd),
        .conv_cmd_registry_valid(par_cmd_registry_valid),
        .conv_plan_valid(par_plan_valid), .conv_plan_record(par_plan),
        .conv_plan_certified(par_plan_certified),
        .release_ready(release_ready), .candidate_release_ready(),
        .retained_publication_valid(), .command_accepted(), .retained_proof(),
        .adapter_phase(par_phase), .plan_exhausted(), .plan_index(),
        .obs_W(par_obs_W), .obs_O(par_obs_O), .obs_local_sticky(),
        .obs_current_code(par_obs_code), .obs_record_origin(), .obs_record_available(),
        .obs_transaction_tag(), .obs_context_tag(), .obs_source_tag(),
        .obs_destination_tag(), .obs_lane_error(), .observed_command(),
        .observed_proof(), .observed_release(), .observed_parent_bindings(),
        .observed_done(), .observed_extension_available(),
        .observed_reference_bundle(), .observed_reference_available(),
        .observed_reference_valid()
    );

    eits_conv_tile_controller u_tc (
        .clk(clk), .rst_n(rst_n), .guard_failed(1'b0), .guard_kill(1'b0),
        .cmd_valid(par_cmd_valid), .cmd_ready(tc_cmd_ready),
        .candidate_cmd_ready(tc_cand_cmd_ready), .cmd_config(par_cmd),
        .cmd_registry_valid(par_cmd_registry_valid),
        .plan_valid(par_plan_valid), .plan_ready(tc_plan_ready),
        .candidate_plan_ready(tc_cand_plan_ready), .plan_record(par_plan),
        .plan_certified(par_plan_certified),
        .source_pool_status(pool_status), .weight_binding(weight_binding),
        .output_binding(output_binding),
        .weight_read_reserved(1'b1), .output_fill_reserved(1'b1),
        .numeric_command_registry_valid(1'b1),
        .numeric_command_quiescent(numeric_quiescent),
        .src_ctl_valid(src_ctl_valid), .src_ctl_ready(src_ctl_ready),
        .src_candidate_ctl_ready(cand_en && src_ctl_ready), .src_ctl_record(src_ctl_record),
        .src_ctl_rsp_valid(src_ctl_rsp_valid),
        .src_candidate_ctl_rsp_valid(cand_en && src_ctl_rsp_valid),
        .src_ctl_rsp_ready(src_ctl_rsp_ready), .src_ctl_rsp_record(src_ctl_rsp_record),
        .src_dense_valid(src_dense_valid), .src_dense_ready(src_dense_ready),
        .src_candidate_dense_ready(cand_en && src_dense_ready), .src_dense_record(src_dense_record),
        .src_rsp_valid(src_rsp_valid), .src_candidate_rsp_valid(cand_en && src_rsp_valid),
        .src_rsp_ready(src_rsp_ready), .src_rsp_record(src_rsp_record),
        .wt_rd_valid(wt_rd_valid), .wt_rd_ready(wt_rd_ready),
        .wt_candidate_rd_ready(cand_en && wt_rd_ready), .wt_rd_record(wt_rd_record),
        .wt_rsp_valid(wt_rsp_valid), .wt_candidate_rsp_valid(cand_en && wt_rsp_valid),
        .wt_rsp_ready(wt_rsp_ready), .wt_rsp_record(wt_rsp_record),
        .num_owner_cmd_valid(num_owner_cmd_valid), .num_owner_cmd_ready(num_owner_cmd_ready),
        .num_owner_cmd_op(num_owner_cmd_op), .num_owner_cmd_producer(num_owner_cmd_producer),
        .num_owner_cmd_numeric_lease(num_owner_cmd_lease), .num_owner_cmd_job(num_owner_cmd_job),
        .num_owner_cmd_tag(num_owner_cmd_tag),
        .num_owner_cmd_registry_valid(num_owner_cmd_registry_valid),
        .num_owner_cmd_quiescent(num_owner_cmd_quiescent),
        .num_owner_cmd_reference_bundle(num_owner_cmd_ref_bundle),
        .num_owner_cmd_reference_available(num_owner_cmd_ref_avail),
        .num_owner_cmd_reference_valid(num_owner_cmd_ref_valid),
        .num_owner_status(num_owner_status), .num_publication(num_publication),
        .num_mac_fresh(nd_fresh), .num_rq_credits(nd_rq_credits),
        .conv_join_drained(conv_join_drained),
        .num_ctx_valid(num_ctx_valid), .num_ctx_ready(num_ctx_ready),
        .num_ctx_producer(num_ctx_producer), .num_ctx_context_tag(num_ctx_context_tag),
        .num_ctx_destination_lease_tag(num_ctx_dst_tag),
        .num_ctx_channels(num_ctx_channels), .num_ctx_plane_elements(num_ctx_plane),
        .num_candidate_ctx_ready(cand_en && num_cand_ctx_ready),
        .num_rq_upstream_fault(num_rq_upstream_fault),
        .num_mac_ctx_valid(num_mac_ctx_valid), .num_mac_ctx_ready(num_mac_ctx_ready),
        .num_mac_ctx_bias(num_mac_ctx_bias),
        .num_mac_in_valid(num_mac_in_valid), .num_mac_in_ready(num_mac_in_ready),
        .num_mac_in_activation(num_mac_in_activation), .num_mac_in_weight(num_mac_in_weight),
        .num_mac_in_first(num_mac_in_first), .num_mac_in_last(num_mac_in_last),
        .num_mac_in_tag(num_mac_in_tag),
        .num_mac_out_valid(num_mac_out_valid), .num_mac_out_ready(num_mac_out_ready),
        .num_mac_out_acc(num_mac_out_acc), .num_mac_out_error(num_mac_out_error),
        .num_mac_out_lane_tag(num_mac_out_lane_tag), .num_mac_out_tag(num_mac_out_tag),
        .num_mac_busy(num_mac_busy), .num_mac_coherence_fault(num_mac_coherence_fault),
        .num_candidate_mac_ctx_ready(cand_en && num_cand_mac_ctx_ready),
        .num_candidate_mac_in_ready(cand_en && num_cand_mac_in_ready),
        .num_candidate_mac_out_valid(cand_en && num_cand_mac_out_valid),
        .num_conv_rq_req_valid(rq_req_valid), .num_conv_rq_req_ready(rq_req_ready),
        .num_conv_rq_candidate_req_ready(cand_en && rq_cand_req_ready),
        .num_conv_rq_req_kind(rq_req_kind),
        .num_conv_rq_req_transaction_tag(rq_req_txn), .num_conv_rq_req_source_tag(rq_req_src),
        .num_conv_rq_req_lane_mask(rq_req_mask), .num_conv_rq_req_pixel_index(rq_req_pixel),
        .num_conv_rq_req_channel_base(rq_req_base), .num_conv_rq_req_acc(rq_req_acc),
        .num_conv_rq_req_multiplier(rq_req_mult), .num_conv_rq_req_shift(rq_req_shift),
        .num_conv_rq_req_relu(rq_req_relu), .num_conv_rq_req_source_error(rq_req_src_err),
        .num_conv_rq_candidate_rsp_valid(cand_en && rq_cand_rsp_valid),
        .num_conv_rq_rsp_valid(rq_rsp_valid), .num_conv_rq_rsp_ready(rq_rsp_ready),
        .num_conv_rq_rsp_metadata(rq_rsp_meta), .num_conv_rq_rsp_payload(rq_rsp_payload),
        .num_conv_rq_rsp_error(rq_rsp_error),
        .out_write_valid(out_write_valid), .out_write_ready(sink_rdy),
        .out_candidate_write_ready(cand_en && sink_rdy), .out_write_record(out_write_record),
        .weight_retire_valid(weight_retire_valid), .candidate_weight_retire_valid(),
        .weight_retire_ready(retire_rdy), .weight_retire_record(),
        .done_valid(tc_done_valid), .candidate_done_valid(tc_cand_done_valid),
        .done_ready(1'b1), .done_record(tc_done_record),
        .retained_command(tc_retained),
        .obs_W(tc_obs_W), .obs_O(tc_obs_O), .obs_local_sticky(),
        .obs_current_code(tc_obs_code), .obs_record_origin(), .obs_record_available(),
        .obs_transaction_tag(), .obs_context_tag(), .obs_source_tag(),
        .obs_destination_tag(), .obs_lane_error(),
        .resolved_reference_valid(1'b0), .resolved_reference_available(7'd0),
        .resolved_reference_bundle(512'd0),
        .obs_reference_valid(), .obs_reference_available(), .obs_reference_bundle(),
        .obs_command_valid(), .obs_command_config(), .obs_plan_valid(), .obs_plan_record()
    );

    eits_source_hub u_hub (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
        .pool_lease_active(pool_lease_active), .pool_loaded(pool_loaded),
        .pool_generation(pool_generation),
        .ctl_valid(src_ctl_valid), .ctl_ready(src_ctl_ready),
        .ctl_op(src_ctl_record[1:0]), .ctl_pool(src_ctl_record[2]),
        .ctl_kind(src_ctl_record[4:3]), .ctl_lease(src_ctl_record[68:5]),
        .ctl_job(src_ctl_record[132:69]), .ctl_corr(src_ctl_record[164:133]),
        .ctl_expected_rsp(src_ctl_record[180:165]), .ctl_base_tag(src_ctl_record[212:181]),
        .ctl_dw_oh(src_ctl_record[216:213]), .ctl_dw_ow(src_ctl_record[221:217]),
        .ctl_dw_sh2(p_swapdw != 0 ? src_ctl_record[223] : src_ctl_record[222]),
        .ctl_dw_sw2(p_swapdw != 0 ? src_ctl_record[222] : src_ctl_record[223]),
        .ctl_dw_tail_valid(src_ctl_record[235:224]),
        .ctl_stem_gray(src_ctl_record[236]), .ctl_ocr_edge8(src_ctl_record[237]),
        .ctl_dense_packed_s1(src_ctl_record[238]),
        .ctl_rsp_valid(src_ctl_rsp_valid), .ctl_rsp_ready(src_ctl_rsp_ready),
        .ctl_rsp_type(hub_ctl_rsp_type), .ctl_rsp_pool(hub_ctl_rsp_pool),
        .ctl_rsp_kind(hub_ctl_rsp_kind), .ctl_rsp_lease(hub_ctl_rsp_lease),
        .ctl_rsp_job(hub_ctl_rsp_job), .ctl_rsp_corr(hub_ctl_rsp_corr),
        .dense_req_valid(src_dense_valid), .dense_req_ready(src_dense_ready),
        .dense_req_pool(src_dense_record[0]), .dense_req_lease(src_dense_record[64:1]),
        .dense_req_job(src_dense_record[128:65]),
        .dense_req_depth_a(src_dense_record[130:129]), .dense_req_depth_b(src_dense_record[132:131]),
        .dense_req_row_a(src_dense_record[142:133]), .dense_req_row_b(src_dense_record[152:143]),
        .dense_req_selector(src_dense_record[156:153]),
        .dense_req_packed_s1(src_dense_record[157]),
        .dense_req_tail_valid(src_dense_record[173:158]), .dense_req_tag(src_dense_record[205:174]),
        .rsp_valid(hub_rsp_valid), .rsp_ready(hub_rsp_ready),
        .rsp_kind(hub_rsp_kind), .rsp_pool(hub_rsp_pool),
        .rsp_lease(hub_rsp_lease), .rsp_job(hub_rsp_job),
        .rsp_shared(hub_rsp_shared), .rsp_dw(hub_rsp_dw),
        .rsp_dense_tail_valid(hub_rsp_dense_tail), .rsp_dw_tail_valid(hub_rsp_dw_tail),
        .rsp_y(hub_rsp_y), .rsp_x(hub_rsp_x), .rsp_k_block(hub_rsp_k),
        .rsp_first(hub_rsp_first), .rsp_last(hub_rsp_last),
        .rsp_gray(hub_rsp_gray), .rsp_edge8(hub_rsp_edge8), .rsp_tag(hub_rsp_tag),
        .load_valid(hub_load_valid), .load_ready(hub_load_ready),
        .load_pool(load_pool_r), .load_lease(pool_generation[load_pool_r*64 +: 64]),
        .load_a_ce(hub_load_ce), .load_a_row(hub_load_row),
        .load_a_byte_enable(hub_load_valid ? {64{beat_be}} : 128'd0),
        .load_a_write_data(hub_load_data),
        .cancel_valid(1'b0), .cancel_pool(1'b0), .cancel_lease(64'd0), .cancel_job(64'd0),
        .fault(hub_fault), .fault_code(hub_fault_code),
        .raw_native_a_read_data(), .raw_native_b_read_data()
    );

`ifdef BULK256
    eits_weight_bank_core u_wb (
        .cmd_load_mode(2'b01),
        .bulk_valid(wb_load_valid), .bulk_ready(wb_load_ready),
        .bulk_owner_tag(w_owner), .bulk_layer_tag(w_layer),
        .bulk_word_index(wt_idx),
        .bulk_data({wt_mem[wt_idx+7], wt_mem[wt_idx+6], wt_mem[wt_idx+5], wt_mem[wt_idx+4],
                    wt_mem[wt_idx+3], wt_mem[wt_idx+2], wt_mem[wt_idx+1], wt_mem[wt_idx]}),
        .bulk_keep(32'hffffffff), .bulk_last(wt_idx + 16'd8 == w_words),
        .load_valid(1'b0), .load_ready(),
`else
    eits_weight_bank u_wb (
        .load_valid(wb_load_valid), .load_ready(wb_load_ready),
`endif
        .clk(clk), .rst_n(rst_n),
        .cmd_valid(wb_cmd_valid), .cmd_ready(wb_cmd_ready), .cmd_op(wb_cmd_op),
        .cmd_owner_tag(w_owner), .cmd_layer_tag(w_layer),
        .cmd_rows(w_rows), .cmd_words(w_words),
        .cmd_rsp_valid(wb_cmd_rsp_valid), .cmd_rsp_ready(wb_cmd_rsp_ready),
        .cmd_rsp_op(wb_cmd_rsp_op), .cmd_rsp_owner_tag(), .cmd_rsp_layer_tag(),
        .cmd_rsp_error(wb_cmd_rsp_error),
        .load_owner_tag(w_owner), .load_layer_tag(w_layer),
        .load_word_index(wt_idx), .load_data(wt_mem[wt_idx]),
        .load_last(wt_idx + 16'd1 == w_words),
        .load_done_valid(wb_load_done_valid), .load_done_ready(wb_load_done_ready),
        .load_done_owner_tag(), .load_done_layer_tag(),
        .load_done_error(wb_load_done_error),
        .rd_valid(wb_rd_valid_g), .rd_ready(wb_rd_ready),
        .rd_owner_tag(wt_rd_record[31:0]), .rd_layer_tag(wt_rd_record[63:32]),
        .rd_row(wt_rd_record[73:64]), .rd_tag(wt_rd_record[105:74]),
        .rd_rsp_valid(wb_rsp_valid), .rd_rsp_ready(wb_rsp_ready),
        .rd_rsp_owner_tag(wb_rd_rsp_owner), .rd_rsp_layer_tag(wb_rd_rsp_layer),
        .rd_rsp_row(wb_rd_rsp_row), .rd_rsp_tag(wb_rd_rsp_tag),
        .rd_rsp_error(wb_rd_rsp_error), .rd_rsp_weights(wb_rd_rsp_weights),
        .bank_state(wb_state), .owned(wb_owned), .owner_tag(wb_owner_tag),
        .layer_tag(wb_layer_tag), .layer_valid(wb_layer_valid),
        .allocated_rows(wb_alloc_rows), .expected_words(), .loaded_words(),
        .fault_code()
    );

    eits_shared_numeric_domain u_nd (
        .clk(clk), .rst_n(rst_n), .guard_failed(1'b0), .guard_kill(1'b0),
        .mac_ctx_valid(num_mac_ctx_valid), .mac_ctx_ready(num_mac_ctx_ready),
        .mac_ctx_bias(num_mac_ctx_bias),
        .mac_in_valid(num_mac_in_valid), .mac_in_ready(num_mac_in_ready),
        .mac_in_activation(num_mac_in_activation), .mac_in_weight(num_mac_in_weight),
        .mac_in_first(num_mac_in_first), .mac_in_last(num_mac_in_last),
        .mac_in_tag(num_mac_in_tag),
        .mac_out_valid(num_mac_out_valid), .mac_out_ready(num_mac_out_ready),
        .mac_out_acc(num_mac_out_acc), .mac_out_error(num_mac_out_error),
        .mac_out_lane_tag(num_mac_out_lane_tag), .mac_out_tag(num_mac_out_tag),
        .mac_busy(num_mac_busy), .mac_coherence_fault(num_mac_coherence_fault),
        .candidate_mac_ctx_ready(num_cand_mac_ctx_ready),
        .candidate_mac_in_ready(num_cand_mac_in_ready),
        .candidate_mac_out_valid(num_cand_mac_out_valid),
        .owner_cmd_valid(num_owner_cmd_valid), .owner_cmd_ready(num_owner_cmd_ready),
        .owner_cmd_op(num_owner_cmd_op), .owner_cmd_producer(num_owner_cmd_producer),
        .owner_cmd_numeric_lease(num_owner_cmd_lease), .owner_cmd_job(num_owner_cmd_job),
        .owner_cmd_tag(num_owner_cmd_tag),
        .owner_cmd_registry_valid(num_owner_cmd_registry_valid),
        .owner_cmd_quiescent(num_owner_cmd_quiescent),
        .owner_cmd_reference_bundle(num_owner_cmd_ref_bundle),
        .owner_cmd_reference_available(num_owner_cmd_ref_avail),
        .owner_cmd_reference_valid(num_owner_cmd_ref_valid),
        .conv_join_drained(conv_join_drained), .add_join_drained(1'b1),
        .lif_join_drained(1'b1),
        .ctx_valid(num_ctx_valid), .ctx_ready(num_ctx_ready),
        .ctx_producer(num_ctx_producer), .ctx_context_tag(num_ctx_context_tag),
        .ctx_destination_lease_tag(num_ctx_dst_tag),
        .ctx_channels(num_ctx_channels), .ctx_plane_elements(num_ctx_plane),
        .candidate_ctx_ready(num_cand_ctx_ready),
        .rq_upstream_fault(num_rq_upstream_fault),
        .owner_valid(nd_owner_valid), .owner_producer(nd_owner_producer),
        .owner_numeric_lease(nd_owner_lease), .owner_job(nd_owner_job),
        .owner_command_tag(nd_owner_tag),
        .owner_reference_bundle(nd_owner_ref_bundle),
        .owner_reference_available(nd_owner_ref_avail),
        .owner_reference_valid(nd_owner_ref_valid),
        .published_ctx_valid(nd_pub_valid), .published_ctx_producer(nd_pub_producer),
        .published_context_tag(nd_pub_ctx),
        .published_destination_lease_tag(nd_pub_dst),
        .published_channels(nd_pub_channels), .published_plane_elements(nd_pub_plane),
        .rq_credits_used(nd_rq_credits), .rq_empty(nd_rq_empty),
        .rq_fault(nd_rq_fault), .rq_coherence_fault(nd_rq_coh),
        .rq_diagnostic_valid(), .rq_diagnostic_code(),
        .rq_diagnostic_transaction_tag(), .rq_diagnostic_context_tag(),
        .rq_diagnostic_source_tag(), .rq_diagnostic_lane_error(),
        .conv_rq_req_valid(nd_rq_req_valid), .conv_rq_req_ready(nd_rq_req_ready),
        .conv_rq_candidate_req_ready(nd_rq_cand_req_ready),
        .conv_rq_req_kind(rq_req_kind), .conv_rq_req_transaction_tag(rq_req_txn),
        .conv_rq_req_source_tag(rq_req_src), .conv_rq_req_lane_mask(rq_req_mask),
        .conv_rq_req_pixel_index(rq_req_pixel), .conv_rq_req_channel_base(rq_req_base),
        .conv_rq_req_acc(rq_req_acc), .conv_rq_req_multiplier(rq_req_mult),
        .conv_rq_req_shift(rq_req_shift), .conv_rq_req_relu(rq_req_relu),
        .conv_rq_req_source_error(rq_req_src_err),
        .conv_rq_candidate_rsp_valid(rq_cand_rsp_valid),
        .conv_rq_rsp_valid(rq_rsp_valid), .conv_rq_rsp_ready(rq_rsp_ready),
        .conv_rq_rsp_metadata(rq_rsp_meta), .conv_rq_rsp_payload(rq_rsp_payload),
        .conv_rq_rsp_error(rq_rsp_error),
        .add_rq_req_valid(1'b0), .add_rq_req_ready(), .add_rq_candidate_req_ready(),
        .add_rq_req_kind(2'd0), .add_rq_req_transaction_tag(32'd0),
        .add_rq_req_source_tag(32'd0), .add_rq_req_lane_mask(12'd0),
        .add_rq_req_pixel_index(16'd0), .add_rq_req_channel_base(8'd0),
        .add_rq_req_acc(384'd0), .add_rq_req_multiplier(288'd0),
        .add_rq_req_shift(72'd0), .add_rq_req_relu(12'd0), .add_rq_req_source_error(12'd0),
        .add_rq_candidate_rsp_valid(), .add_rq_rsp_valid(), .add_rq_rsp_ready(1'b0),
        .add_rq_rsp_metadata(), .add_rq_rsp_payload(), .add_rq_rsp_error(),
        .lif_rq_req_valid(1'b0), .lif_rq_req_ready(), .lif_rq_candidate_req_ready(),
        .lif_rq_req_kind(2'd0), .lif_rq_req_transaction_tag(32'd0),
        .lif_rq_req_source_tag(32'd0), .lif_rq_req_lane_mask(12'd0),
        .lif_rq_req_pixel_index(16'd0), .lif_rq_req_channel_base(8'd0),
        .lif_rq_req_acc(384'd0), .lif_rq_req_multiplier(288'd0),
        .lif_rq_req_shift(72'd0), .lif_rq_req_relu(12'd0), .lif_rq_req_source_error(12'd0),
        .lif_rq_candidate_rsp_valid(), .lif_rq_rsp_valid(), .lif_rq_rsp_ready(1'b0),
        .lif_rq_rsp_metadata(), .lif_rq_rsp_payload(), .lif_rq_rsp_error(),
        .owner_obs_W(nd_owner_obs_W), .owner_obs_O(nd_owner_obs_O),
        .owner_obs_local_sticky(), .owner_obs_current_code(nd_owner_obs_code),
        .owner_obs_record_origin(), .owner_obs_record_available(),
        .owner_obs_transaction_tag(), .owner_obs_context_tag(), .owner_obs_source_tag(),
        .owner_obs_destination_tag(), .owner_obs_lane_error(),
        .owner_obs_reference_valid(), .owner_obs_reference_available(),
        .owner_obs_reference_bundle(),
        .rq_obs_W(nd_rq_obs_W), .rq_obs_O(nd_rq_obs_O), .rq_obs_local_sticky(),
        .rq_obs_current_code(nd_rq_obs_code), .rq_obs_record_origin(),
        .rq_obs_record_available(), .rq_obs_transaction_tag(), .rq_obs_context_tag(),
        .rq_obs_source_tag(), .rq_obs_destination_tag(), .rq_obs_lane_error(),
        .rq_obs_reference_valid(), .rq_obs_reference_available(),
        .rq_obs_reference_bundle(),
        .owner_resolved_reference_valid(1'b0), .owner_resolved_reference_available(7'd0),
        .owner_resolved_reference_bundle(512'd0),
        .rq_resolved_reference_valid(1'b0), .rq_resolved_reference_available(7'd0),
        .rq_resolved_reference_bundle(512'd0),
        .owner_obs_command_record_valid(), .owner_obs_command_op(),
        .owner_obs_command_producer(), .owner_obs_command_numeric_lease(),
        .owner_obs_command_job(), .owner_obs_command_tag(),
        .owner_obs_command_registry_valid(), .owner_obs_command_quiescent(),
        .owner_obs_command_reference_bundle(), .owner_obs_command_reference_available(),
        .owner_obs_command_reference_valid(), .published_mac_context_valid(nd_fresh)
    );

    // ------------------------------------------------------------ integration FSM
`ifdef BULK256
    localparam [15:0] WSTEP = 16'd8;
`else
    localparam [15:0] WSTEP = 16'd1;
`endif
    localparam [4:0] S_RST=0, S_WL_CMD=1, S_WL_RSP=2, S_W_DATA=3, S_W_DONE=4,
        S_WC_CMD=5, S_WC_RSP=6, S_SRC_PREP=7, S_SRC_LOAD=8, S_SRC_COMMIT=9,
        S_CLAIM=10, S_SETUP=11, S_RUN=12, S_RELEASE=13, S_WR_CMD=14, S_WR_RSP=15,
        S_FINISH=16;
    reg [4:0] st;
    reg [1:0] ld_st;
    reg [7:0] ld_cmd, pf_cmd;
    reg       pf_valid;
    wire        ld_pool = cmd_mem[ld_cmd][1763];
    wire [63:0] ld_gen  = cmd_mem[ld_cmd][1827:1764];
    wire [31:0] ld_off  = manifest[8 + 4*ld_cmd];
    wire [31:0] ld_n    = manifest[9 + 4*ld_cmd];
    // counters of the scoreboard
    integer errors = 0, checks = 0, elems = 0, elem_errors = 0, rec_errors = 0, data_errors = 0;
    integer cred_errors = 0, cred_checks = 0;
    integer n_wr_total = 0;
    integer t_setup, t_cmd_ack, t_run, t_first_mac, t_last_mac, t_done, t_srcload0;
    integer n_mac, n_wr;
    reg [4:0] tc_phase_d, st_d;
    reg       first_seen;
    integer   first_c, first_y, first_x, first_got, first_exp, first_cmd;
    // coverage
    integer ph_ent [0:71];        // entries into phase p while a command of profile k is retained: k*18+p
    integer ph_cyc [0:71];        // cycles spent in phase p for profile k
    integer arc_cnt [0:323];      // from*18 + to
    integer cred_hist [0:7];
    integer cred_max = 0;
    integer kind_cmds [0:3];
    integer cov_s1 = 0, cov_gray = 0, cov_edge8 = 0, cov_dwsh2 = 0, cov_dwsw2 = 0, cov_raw = 0;
    integer cov_reload = 0, cov_noreload = 0;
    integer par_ent [0:3];        // parent adapter phase entries (adapter_phase 0..3)
    integer par_cyc [0:3];
    reg [1:0] par_phase_d;
    integer stall_sink = 0, stall_src = 0, stall_wt = 0, stall_wtreq = 0, stall_rq = 0, stall_ret = 0;
    // independent RQ credit accounting
    integer rq_acc = 0, rq_cons = 0;
    integer idle_cnt = 0;

    function automatic [31:0] lane_of(input [383:0] v, input integer l);
        lane_of = v[32*l +: 32];
    endfunction

    integer li, lj;
    reg [383:0] got_v, exp_v;
    reg         pix_bad;
    reg [31:0]  exp_tag;
    reg [15:0]  exp_glob;
    integer     pix_y, pix_x, tw_i, th_i;
    integer     kk;

    always @(posedge clk) begin
        if (!rst_n) begin
            st <= S_RST; cmd_idx <= 0; wt_idx <= 0;
            setup_valid <= 0; proof_valid <= 0; release_valid <= 0;
            wb_cmd_valid <= 0; wb_cmd_op <= 0; wb_cmd_rsp_ready <= 0;
            wb_load_valid <= 0; wb_load_done_ready <= 0;
            hub_load_valid <= 0; load_pool_r <= 0; beat_idx <= 0; beat_end <= 0;
            pool_mode_known <= 2'b00; pool_mode_load <= 2'b00;
            pool_lease_active <= 2'b00; pool_loaded <= 2'b00; pool_generation <= 128'd0;
            weight_lease_r <= 64'd0; written <= 0;
            ld_st <= 2'd0; ld_cmd <= 0; pf_cmd <= 0; pf_valid <= 1'b0;
            tc_phase_d <= 5'd0; st_d <= 5'd0; par_phase_d <= 2'd0;
        end else begin
            case (st)
                S_RST: st <= S_WL_CMD;
                // ---------------- weight loader: LOAD -> words -> done -> COMPUTE
                S_WL_CMD: begin
                    wb_cmd_valid <= 1'b1; wb_cmd_op <= 2'd0;
                    if (wb_cmd_valid && wb_cmd_ready) begin
                        wb_cmd_valid <= 1'b0; st <= S_WL_RSP;
                    end
                end
                S_WL_RSP: begin
                    wb_cmd_rsp_ready <= 1'b1;
                    if (wb_cmd_rsp_valid && wb_cmd_rsp_ready) begin
                        wb_cmd_rsp_ready <= 1'b0;
                        if (wb_cmd_rsp_error != 0) begin
                            $display("GOLD: FAIL weight LOAD cmd error %0d", wb_cmd_rsp_error);
                            $fatal(1, "GOLD: verdict FAIL");
                        end
                        wt_idx <= 0; wb_load_valid <= 1'b1; st <= S_W_DATA;
                        weight_lease_r <= cmd_mem[0][1639:1576];
                    end
                end
                S_W_DATA: begin
                    if (wb_load_valid && wb_load_ready) begin
                        wt_idx <= wt_idx + WSTEP;
                        if (wt_idx + WSTEP == w_words) begin
                            wb_load_valid <= 1'b0; st <= S_W_DONE;
                        end
                    end
                end
                S_W_DONE: begin
                    wb_load_done_ready <= 1'b1;
                    if (wb_load_done_valid && wb_load_done_ready) begin
                        wb_load_done_ready <= 1'b0;
                        if (wb_load_done_error != 0) begin
                            $display("GOLD: FAIL weight load_done error %0d", wb_load_done_error);
                            $fatal(1, "GOLD: verdict FAIL");
                        end
                        st <= S_WC_CMD;
                    end
                end
                S_WC_CMD: begin
                    wb_cmd_valid <= 1'b1; wb_cmd_op <= 2'd1;
                    if (wb_cmd_valid && wb_cmd_ready) begin
                        wb_cmd_valid <= 1'b0; st <= S_WC_RSP;
                    end
                end
                S_WC_RSP: begin
                    wb_cmd_rsp_ready <= 1'b1;
                    if (wb_cmd_rsp_valid && wb_cmd_rsp_ready) begin
                        wb_cmd_rsp_ready <= 1'b0;
                        if (wb_cmd_rsp_error != 0) begin
                            $display("GOLD: FAIL weight COMPUTE cmd error %0d", wb_cmd_rsp_error);
                            $fatal(1, "GOLD: verdict FAIL");
                        end
                        if (p_verbose != 0)
                            $display("GOLD: weights loaded rows=%0d words=%0d cyc=%0d state=%0d",
                                     w_rows, w_words, cyc, wb_state);
                        st <= S_SRC_PREP;
                    end
                end
                // ---------------- source loader (one pool = one tile patch)
                S_SRC_PREP: begin
                    if (cur_src_n == 0) begin
                        st <= S_CLAIM;                 // pool content reused
                    end else if (pf_valid && pf_cmd == cmd_idx) begin
                        if (ld_st == 2'd0) begin        // prefetch already committed
                            pf_valid <= 1'b0; st <= S_CLAIM;
                        end
                    end else if (ld_st == 2'd0) begin
                        ld_cmd <= cmd_idx; ld_st <= 2'd1; st <= S_SRC_LOAD;
                    end
                end
                S_SRC_LOAD: if (ld_st == 2'd3) st <= S_SRC_COMMIT;
                S_SRC_COMMIT: st <= S_CLAIM;
                S_CLAIM: begin
                    written <= 0; n_mac = 0; n_wr = 0;
                    st <= S_SETUP; setup_valid <= 1'b1; proof_valid <= 1'b1;
                    t_setup = cyc;
                    kind_cmds[cur_cmd[1861:1860]] = kind_cmds[cur_cmd[1861:1860]] + 1;
                    if (cur_cmd[1861:1860] == 2'd0 && cur_cmd[1898]) cov_s1 = cov_s1 + 1;
                    if (cur_cmd[1861:1860] == 2'd2 && cur_cmd[1896]) cov_gray = cov_gray + 1;
                    if (cur_cmd[1861:1860] == 2'd3 && cur_cmd[1897]) cov_edge8 = cov_edge8 + 1;
                    if (cur_cmd[1861:1860] == 2'd1 && cur_cmd[1894]) cov_dwsh2 = cov_dwsh2 + 1;
                    if (cur_cmd[1861:1860] == 2'd1 && cur_cmd[1895]) cov_dwsw2 = cov_dwsw2 + 1;
                    if (cur_desc[226:225] == 2'd1) cov_raw = cov_raw + 1;
                    if (cur_src_n != 0) cov_reload = cov_reload + 1; else cov_noreload = cov_noreload + 1;
                end
                S_SETUP: begin
                    if (setup_valid && setup_ready) begin
                        setup_valid <= 1'b0; st <= S_RUN; t_cmd_ack = cyc;
                    end
                end
                S_RUN: begin
                    // +pf=1: load the OTHER pool for the next command while this one computes
                    if (p_pf != 0 && !pf_valid && ld_st == 2'd0 && (cmd_idx + 1 < ncmd)
                        && manifest[9 + 4*(cmd_idx+1)] != 0
                        && cmd_mem[cmd_idx+1][1763] != cur_pool) begin
                        pf_valid <= 1'b1; pf_cmd <= cmd_idx + 8'd1;
                        ld_cmd <= cmd_idx + 8'd1; ld_st <= 2'd1;
                    end
                    if (tc_done_valid) begin
                        t_done = cyc; st <= S_RELEASE; release_valid <= 1'b1;
                        // done record against the command: job, plan base, MAC inputs issued (twice), pixels
                        // written, useful bytes (pixels x live lanes, x4 for raw S32)
                        if (tc_done_record[63:0] !== cur_cmd[63:0] || tc_done_record[95:64] !== cur_cmd[95:64]
                            || tc_done_record[111:96] !== cur_pixels * cur_cmd[1746:1740]
                            || tc_done_record[127:112] !== cur_pixels * cur_cmd[1746:1740]
                            || tc_done_record[135:128] !== cur_pixels[7:0]
                            || tc_done_record[148:136] !== cur_pixels * ((cur_desc[87:72] - cur_desc[103:88] >= 16'd12)
                                                    ? 12 : (cur_desc[87:72] - cur_desc[103:88]))
                                                    * ((cur_desc[226:225] == 2'd0) ? 1 : 4)) begin
                            errors = errors + 1;
                            $display("GOLD: MISMATCH done record cmd%0d job/plan %h/%h vs %h/%h inputs %0d/%0d (want %0d) wr %0d (want %0d) useful %0d",
                                cmd_idx, tc_done_record[63:0], tc_done_record[95:64], cur_cmd[63:0], cur_cmd[95:64],
                                tc_done_record[111:96], tc_done_record[127:112], cur_pixels * cur_cmd[1746:1740],
                                tc_done_record[135:128], cur_pixels, tc_done_record[148:136]);
                        end
                    end
                end
                S_RELEASE: begin
                    if (release_valid && release_ready) begin
                        release_valid <= 1'b0; proof_valid <= 1'b0;
                        if (p_verbose != 0)
                            $display("GOLD: cmd%0d DONE kind=%0d T=%0d K=%0d | setup->ack=%0d ack->RUN=%0d RUN(first..last mac_in)=%0d last_mac->done=%0d ack->done=%0d | mac_in=%0d writes=%0d",
                                cmd_idx, cur_cmd[1861:1860], cur_pixels, cur_cmd[1746:1740],
                                t_cmd_ack - t_setup, t_run - t_cmd_ack, t_last_mac - t_first_mac + 1,
                                t_done - t_last_mac, t_done - t_cmd_ack, n_mac, n_wr);
                        if (n_wr != cur_pixels) begin
                            errors = errors + 1;
                            $display("GOLD: MISMATCH write count %0d != %0d (cmd %0d)", n_wr, cur_pixels, cmd_idx);
                        end
                        if (n_mac != cur_pixels * cur_cmd[1746:1740]) begin
                            errors = errors + 1;
                            $display("GOLD: MISMATCH MAC input count %0d != %0d x K %0d (cmd %0d)", n_mac, cur_pixels,
                                     cur_cmd[1746:1740], cmd_idx);
                        end
                        if (cmd_idx + 1 == ncmd) st <= S_WR_CMD;
                        else begin cmd_idx <= cmd_idx + 8'd1; st <= S_SRC_PREP; end
                    end
                end
                // ---------------- weight RELEASE at node end
                S_WR_CMD: begin
                    wb_cmd_valid <= 1'b1; wb_cmd_op <= 2'd2;
                    if (wb_cmd_valid && wb_cmd_ready) begin
                        wb_cmd_valid <= 1'b0; st <= S_WR_RSP;
                    end
                end
                S_WR_RSP: begin
                    wb_cmd_rsp_ready <= 1'b1;
                    if (wb_cmd_rsp_valid && wb_cmd_rsp_ready) begin
                        wb_cmd_rsp_ready <= 1'b0;
                        if (wb_cmd_rsp_error != 0) begin
                            errors = errors + 1;
                            $display("GOLD: MISMATCH weight RELEASE error %0d", wb_cmd_rsp_error);
                        end
                        st <= S_FINISH;
                    end
                end
                S_FINISH: begin
                    if (wb_state == 3'd0) begin
                        // quiescence at the end of the run: tile controller idle, no RQ credit left
                        if (u_tc.phase_q != 5'd0 || nd_rq_credits != 3'd0 || rq_acc != rq_cons) begin
                            errors = errors + 1;
                            $display("GOLD: MISMATCH end of run not quiescent: tc.phase=%0d credits=%0d rq_acc=%0d rq_cons=%0d",
                                     u_tc.phase_q, nd_rq_credits, rq_acc, rq_cons);
                        end
                        if (n_wr_total != manifest[2]) begin
                            errors = errors + 1;
                            $display("GOLD: MISMATCH total pixels written %0d != manifest %0d", n_wr_total, manifest[2]);
                        end
                        report_cov();
                        if (errors == 0 && cred_errors == 0) begin
                            $display("GOLD: PASS node=%0d cmds=%0d checks=%0d elems=%0d errors=0 cyc=%0d",
                                     node_id, ncmd, checks, elems, cyc);
                            if (fd_dump != 0) $fclose(fd_dump);
                            $finish;
                        end else begin
                            $display("GOLD: FAIL node=%0d cmds=%0d checks=%0d elems=%0d errors=%0d data_errors=%0d rec_errors=%0d cred_errors=%0d elem_errors=%0d first=(%0d,%0d,%0d,%0d,%0d,%0d) cyc=%0d",
                                     node_id, ncmd, checks, elems, errors, data_errors, rec_errors, cred_errors, elem_errors,
                                     node_id, first_c, first_y, first_x, first_got, first_exp, cyc);
                            if (fd_dump != 0) $fclose(fd_dump);
                            $fatal(1, "GOLD: verdict FAIL");
                        end
                    end
                end
                default: st <= S_RST;
            endcase

            // ---- source loader sub-FSM: one request = one pool = one tile patch
            case (ld_st)
                2'd1: begin  // publish LOAD mode + generation for the target pool
                    load_pool_r <= ld_pool;
                    pool_lease_active[ld_pool] <= 1'b1;
                    pool_mode_known[ld_pool] <= 1'b1;
                    pool_mode_load[ld_pool] <= 1'b1;
                    pool_loaded[ld_pool] <= 1'b0;
                    pool_generation[ld_pool*64 +: 64] <= ld_gen;
                    beat_idx <= ld_off; beat_end <= ld_off + ld_n;
                    t_srcload0 = cyc;
                    hub_load_valid <= 1'b1;
                    ld_st <= 2'd2;
                end
                2'd2: begin  // one beat per cycle while load_ready
                    if (hub_load_valid && hub_load_ready) begin
                        beat_idx <= beat_idx + 1;
                        if (beat_idx + 1 == beat_end) begin
                            hub_load_valid <= 1'b0; ld_st <= 2'd3;
                        end
                    end
                end
                2'd3: begin  // atomically publish COMPUTE + loaded
                    pool_mode_load[load_pool_r] <= 1'b0;
                    pool_loaded[load_pool_r] <= 1'b1;
                    if (p_verbose != 0)
                        $display("GOLD: cmd%0d source pool%0d loaded beats=%0d cycles=%0d (tc.phase=%0d during load)",
                                 ld_cmd, load_pool_r, ld_n, cyc - t_srcload0, u_tc.phase_q);
                    ld_st <= 2'd0;
                end
                default: begin end
            endcase

            // ---- scoreboard on the output write stream: transfer = valid && sink ready
            if (out_write_valid && sink_rdy) begin
                got_v = out_write_record[711:328];
                exp_v = exp_mem[cur_exp_off + written];
                tw_i = cur_desc[199:184];
                pix_y = cur_desc[151:136] + (written / tw_i);
                pix_x = cur_desc[167:152] + (written % tw_i);
                exp_glob = pix_y * cur_desc[135:120] + pix_x;
                exp_tag = (cur_desc[226:225] == 2'd0) ? (cur_cmd[1962:1931] + written)
                                                      : (cur_cmd[1930:1899] + written);
                written <= written + 9'd1;
                n_wr = n_wr + 1;
                n_wr_total = n_wr_total + 1;
                checks = checks + 1;
                pix_bad = 1'b0;
                // data: 12 S32 lanes against the golden tile
                for (li = 0; li < 12; li = li + 1) begin
                    if (cur_desc[103:88] + li < cur_desc[87:72]) elems = elems + 1;
                    if (lane_of(got_v, li) !== lane_of(exp_v, li)) begin
                        elem_errors = elem_errors + 1;
                        if (!pix_bad) begin
                            pix_bad = 1'b1;
                            data_errors = data_errors + 1;
                            if (!first_seen) begin
                                first_seen = 1'b1;
                                first_c = cur_desc[103:88] + li; first_y = pix_y; first_x = pix_x;
                                first_got = lane_of(got_v, li); first_exp = lane_of(exp_v, li);
                                first_cmd = cmd_idx;
                            end
                            if (data_errors <= 8)
                                $display("GOLD: MISMATCH node=%0d cmd=%0d c=%0d y=%0d x=%0d got=%0d exp=%0d",
                                    node_id, cmd_idx, cur_desc[103:88] + li, pix_y, pix_x,
                                    $signed(lane_of(got_v, li)), $signed(lane_of(exp_v, li)));
                        end
                    end
                end
                // record: every field the output store relies on, from the command record itself
                if (out_write_record[233:226] !== written[7:0]
                    || out_write_record[723:712] !== 12'd0
                    || out_write_record[249:234] !== exp_glob
                    || out_write_record[263:252] !== cur_desc[238:227]
                    || out_write_record[251:250] !== cur_desc[226:225]
                    || out_write_record[327:296] !== cur_cmd[2090:2059]
                    || out_write_record[295:264] !== cur_cmd[2058:2027]
                    || out_write_record[225:194] !== exp_tag
                    || out_write_record[193:162] !== cur_cmd[2220:2189]
                    || out_write_record[161:130] !== cur_cmd[2188:2157]
                    || out_write_record[129:66]  !== cur_cmd[63:0]
                    || out_write_record[65:2]    !== cur_cmd[2156:2093]
                    || out_write_record[1:0]     !== cur_cmd[2092:2091]) begin
                    pix_bad = 1'b1;
                    rec_errors = rec_errors + 1;
                    if (rec_errors <= 8)
                        $display("GOLD: RECORD MISMATCH node=%0d cmd=%0d y=%0d x=%0d local=%0d/%0d glob=%0d/%0d err=%h mask=%h/%h tag=%h/%h",
                            node_id, cmd_idx, pix_y, pix_x, out_write_record[233:226], written[7:0],
                            out_write_record[249:234], exp_glob, out_write_record[723:712],
                            out_write_record[263:252], cur_desc[238:227], out_write_record[225:194], exp_tag);
                end
                if (pix_bad) errors = errors + 1;
                if (fd_dump != 0)
                    $fdisplay(fd_dump, "%0d %0d %096x", cmd_idx, written, got_v);
            end
            if (num_mac_in_valid && num_mac_in_ready) begin
                if (n_mac == 0) t_first_mac = cyc;
                t_last_mac = cyc;
                n_mac = n_mac + 1;
            end
            tc_phase_d <= u_tc.phase_q;
            st_d <= st;
            if (u_tc.phase_q != tc_phase_d) begin
                if (u_tc.phase_q == 5'd9) t_run = cyc;
            end
            // ---- coverage: phases per profile, arcs, RQ credits, flavours
            if (u_tc.phase_q <= 5'd17) begin
                kk = u_tc.command_q[1861:1860];
                if (st >= S_CLAIM && st <= S_RELEASE)
                    ph_cyc[kk*18 + u_tc.phase_q] = ph_cyc[kk*18 + u_tc.phase_q] + 1;
                if (u_tc.phase_q != tc_phase_d && tc_phase_d <= 5'd17) begin
                    ph_ent[kk*18 + u_tc.phase_q] = ph_ent[kk*18 + u_tc.phase_q] + 1;
                    arc_cnt[tc_phase_d*18 + u_tc.phase_q] = arc_cnt[tc_phase_d*18 + u_tc.phase_q] + 1;
                end
            end
            cred_hist[nd_rq_credits] = cred_hist[nd_rq_credits] + 1;
            if (nd_rq_credits > cred_max) cred_max = nd_rq_credits;
            // parent adapter phases and the cycles the gates held a handshake off
            par_phase_d <= par_phase;
            par_cyc[par_phase] = par_cyc[par_phase] + 1;
            if (par_phase != par_phase_d) par_ent[par_phase] = par_ent[par_phase] + 1;
            if (out_write_valid && !sink_rdy) stall_sink = stall_sink + 1;
            if (hub_rsp_valid && !g_src) stall_src = stall_src + 1;
            if (wb_rsp_valid && !g_wt) stall_wt = stall_wt + 1;
            if (wt_rd_valid && !g_wtreq) stall_wtreq = stall_wtreq + 1;
            if (rq_req_valid && !g_rq) stall_rq = stall_rq + 1;
            if (weight_retire_valid && !retire_rdy) stall_ret = stall_ret + 1;
            // ---- independent RQ credit accounting: the DUT counter (state after the previous edge)
            // must equal requests accepted minus responses consumed up to the previous edge
            cred_checks = cred_checks + 1;
            if ((rq_acc - rq_cons) != nd_rq_credits) begin
                cred_errors = cred_errors + 1;
                if (cred_errors <= 4)
                    $display("GOLD: CREDIT MISMATCH cyc=%0d dut=%0d acc-cons=%0d", cyc, nd_rq_credits, rq_acc - rq_cons);
            end
            if (nd_rq_req_valid && nd_rq_req_ready) rq_acc = rq_acc + 1;
            if (rq_rsp_valid && rq_rsp_ready) rq_cons = rq_cons + 1;
            // ---- progress watchdog and absolute cycle cap
            if ((st != st_d) || (u_tc.phase_q != tc_phase_d) || (out_write_valid && sink_rdy)
                || (num_mac_in_valid && num_mac_in_ready) || (hub_load_valid && hub_load_ready)
                || (wb_load_valid && wb_load_ready))
                idle_cnt = 0;
            else
                idle_cnt = idle_cnt + 1;
            if (idle_cnt > p_wd || cyc > p_maxcyc) begin
                $display("GOLD: FAIL watchdog st=%0d tc.phase=%0d par.phase=%0d cyc=%0d", st,
                         u_tc.phase_q, par_phase, cyc);
                $fatal(1, "GOLD: verdict FAIL");
            end
            // ---- any canonical fault is fatal for the experiment
            if (hub_fault || tc_obs_W || tc_obs_O || par_obs_W || par_obs_O
                || nd_owner_obs_W || nd_owner_obs_O || nd_rq_obs_W || nd_rq_obs_O
                || nd_rq_fault || num_mac_coherence_fault) begin
                $display("GOLD: FAIL canonical fault cyc=%0d st=%0d tc.phase=%0d hub=%b(code %0d) tcW=%b tcO=%b tc_code=%0d parW=%b parO=%b par_code=%0d ndW=%b ndO=%b nd_code=%0d rqW=%b rqO=%b rq_code=%0d rqfault=%b maccoh=%b",
                    cyc, st, u_tc.phase_q, hub_fault, hub_fault_code, tc_obs_W, tc_obs_O,
                    tc_obs_code, par_obs_W, par_obs_O, par_obs_code,
                    nd_owner_obs_W, nd_owner_obs_O, nd_owner_obs_code,
                    nd_rq_obs_W, nd_rq_obs_O, nd_rq_obs_code, nd_rq_fault,
                    num_mac_coherence_fault);
                $fatal(1, "GOLD: verdict FAIL");
            end
        end
    end

    // ------------------------------------------------------------ coverage report (machine readable)
    task automatic report_cov;
        integer k, p, f, t;
        begin
            for (k = 0; k < 4; k = k + 1) begin
                $write("GOLD: COV ent k=%0d", k);
                for (p = 0; p < 18; p = p + 1) $write(" %0d", ph_ent[k*18 + p]);
                $write("\n");
            end
            for (k = 0; k < 4; k = k + 1) begin
                $write("GOLD: COV cyc k=%0d", k);
                for (p = 0; p < 18; p = p + 1) $write(" %0d", ph_cyc[k*18 + p]);
                $write("\n");
            end
            $write("GOLD: COV arcs");
            for (f = 0; f < 18; f = f + 1)
                for (t = 0; t < 18; t = t + 1)
                    if (arc_cnt[f*18 + t] != 0) $write(" %0d>%0d=%0d", f, t, arc_cnt[f*18 + t]);
            $write("\n");
            $write("GOLD: COV cred");
            for (k = 0; k < 8; k = k + 1) $write(" %0d", cred_hist[k]);
            $write(" max=%0d checks=%0d errors=%0d\n", cred_max, cred_checks, cred_errors);
            $display("GOLD: COV par ent %0d %0d %0d %0d cyc %0d %0d %0d %0d", par_ent[0], par_ent[1], par_ent[2], par_ent[3],
                     par_cyc[0], par_cyc[1], par_cyc[2], par_cyc[3]);
            $display("GOLD: COV stalls sink=%0d src=%0d wt=%0d wtreq=%0d rq=%0d ret=%0d", stall_sink, stall_src, stall_wt,
                     stall_wtreq, stall_rq, stall_ret);
            $display("GOLD: COV kinds %0d %0d %0d %0d s1=%0d gray=%0d edge8=%0d dwsh2=%0d dwsw2=%0d raw=%0d reload=%0d noreload=%0d",
                     kind_cmds[0], kind_cmds[1], kind_cmds[2], kind_cmds[3], cov_s1, cov_gray, cov_edge8,
                     cov_dwsh2, cov_dwsw2, cov_raw, cov_reload, cov_noreload);
        end
    endtask

    // ------------------------------------------------------------ start-up: plusargs, vectors, reset
    integer ci;
    initial begin
        first_seen = 1'b0; first_c = 0; first_y = 0; first_x = 0; first_got = 0; first_exp = 0; first_cmd = 0;
        for (ci = 0; ci < 72; ci = ci + 1) begin ph_ent[ci] = 0; ph_cyc[ci] = 0; end
        for (ci = 0; ci < 324; ci = ci + 1) arc_cnt[ci] = 0;
        for (ci = 0; ci < 8; ci = ci + 1) cred_hist[ci] = 0;
        for (ci = 0; ci < 4; ci = ci + 1) begin kind_cmds[ci] = 0; par_ent[ci] = 0; par_cyc[ci] = 0; end
        if (!$value$plusargs("vec=%s", vec_dir)) begin
            $display("GOLD: FAIL no +vec=<dir> plusarg (vector directory)");
            $fatal(1, "GOLD: verdict FAIL");
        end
        if (!$value$plusargs("sink=%d", p_sink)) p_sink = 0;
        if (!$value$plusargs("src=%d", p_src)) p_src = 0;
        if (!$value$plusargs("wt=%d", p_wt)) p_wt = 0;
        if (!$value$plusargs("wtreq=%d", p_wtreq)) p_wtreq = 0;
        if (!$value$plusargs("rq=%d", p_rq)) p_rq = 0;
        if (!$value$plusargs("ret=%d", p_ret)) p_ret = 0;
        if (!$value$plusargs("srcdly=%d", p_srcdly)) p_srcdly = 0;
        if (!$value$plusargs("wtdly=%d", p_wtdly)) p_wtdly = 0;
        if (!$value$plusargs("rqlim=%d", p_rqlim)) p_rqlim = 7;
        if (!$value$plusargs("sinkwm=%d", p_sinkwm)) p_sinkwm = p_rqlim;
        if (!$value$plusargs("blo=%d", p_blo)) p_blo = 37;
        if (!$value$plusargs("bhi=%d", p_bhi)) p_bhi = 3;
        if (!$value$plusargs("seed=%d", p_seed)) p_seed = 1;
        if (!$value$plusargs("wd=%d", p_wd)) p_wd = 30000;
        if (!$value$plusargs("maxcyc=%d", p_maxcyc)) p_maxcyc = 2000000000;
        if (!$value$plusargs("verbose=%d", p_verbose)) p_verbose = 0;
        if (!$value$plusargs("quiesc=%d", p_quiesc)) p_quiesc = 0;
        if (!$value$plusargs("candzero=%d", p_candzero)) p_candzero = 0;
        if (!$value$plusargs("outphase=%d", p_outphase)) p_outphase = 0;
        if (!$value$plusargs("swapdw=%d", p_swapdw)) p_swapdw = 0;
        if (!$value$plusargs("pf=%d", p_pf)) p_pf = 0;
        if (p_rqlim < 1 || p_rqlim > 7 || p_sinkwm < 1 || p_sinkwm > 7 || p_blo < 0 || p_bhi < 1) begin
            $display("GOLD: FAIL bad plusarg value (rqlim %0d sinkwm %0d blo %0d bhi %0d)", p_rqlim, p_sinkwm, p_blo, p_bhi);
            $fatal(1, "GOLD: verdict FAIL");
        end
        path_s = {vec_dir, "/manifest.hex"}; must_open(path_s); $readmemh(path_s, manifest, 0, 7);
        if (^manifest[0] === 1'bx || manifest[0] == 0 || manifest[0] > `NCMD_MAX) begin
            $display("GOLD: FAIL manifest ncmd=%0d outside 1..%0d", manifest[0], `NCMD_MAX);
            $fatal(1, "GOLD: verdict FAIL");
        end
        if (manifest[3] > `SRC_MAX || manifest[2] > `EXP_MAX || manifest[4] > 24576 || manifest[4] == 0
            || manifest[3] == 0 || manifest[2] == 0) begin
            $display("GOLD: FAIL manifest sizes src=%0d exp=%0d wt=%0d outside the capacities (%0d, %0d, 24576)",
                     manifest[3], manifest[2], manifest[4], `SRC_MAX, `EXP_MAX);
            $fatal(1, "GOLD: verdict FAIL");
        end
        $readmemh(path_s, manifest, 0, 7 + 4 * manifest[0]);
        path_s = {vec_dir, "/cmd.hex"};      must_open(path_s); $readmemh(path_s, cmd_mem, 0, manifest[0] - 1);
        path_s = {vec_dir, "/proof.hex"};    must_open(path_s); $readmemh(path_s, proof_mem, 0, manifest[0] - 1);
        path_s = {vec_dir, "/wt.hex"};       must_open(path_s); $readmemh(path_s, wt_mem, 0, manifest[4] - 1);
        path_s = {vec_dir, "/src.hex"};      must_open(path_s); $readmemh(path_s, src_mem, 0, manifest[3] - 1);
        path_s = {vec_dir, "/exp.hex"};      must_open(path_s); $readmemh(path_s, exp_mem, 0, manifest[2] - 1);
        ncmd = manifest[0];
        node_id = manifest[1];
        fd_dump = 0;
        if ($value$plusargs("dump=%s", dump_file)) fd_dump = $fopen(dump_file, "w");
        $display("GOLD: cfg node=%0d ncmd=%0d pixels=%0d sink=%0d src=%0d wt=%0d wtreq=%0d rq=%0d ret=%0d srcdly=%0d wtdly=%0d rqlim=%0d sinkwm=%0d blo=%0d bhi=%0d seed=%0d quiesc=%0d candzero=%0d outphase=%0d swapdw=%0d pf=%0d",
                 node_id, ncmd, manifest[2], p_sink, p_src, p_wt, p_wtreq, p_rq, p_ret, p_srcdly, p_wtdly,
                 p_rqlim, p_sinkwm, p_blo, p_bhi, p_seed, p_quiesc, p_candzero, p_outphase, p_swapdw, p_pf);
        repeat (5) @(posedge clk);
        @(negedge clk); rst_n = 1'b1;
    end
endmodule
