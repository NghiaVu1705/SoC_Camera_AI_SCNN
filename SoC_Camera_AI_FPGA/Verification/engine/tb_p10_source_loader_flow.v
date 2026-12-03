// tb_p10_source_loader_flow - canonical-flow integration test of eits_p10_source_loader (block SL, contract S3.2 test T2,
// S8 acceptance "canonical-flow integration bit-exact on the 21 cases").
//
// Derived from Verification/canonical_flow/tb_flow.v (VC-01b): the canonical modules (conv_parent_adapter,
// conv_tile_controller, source_hub, weight_bank, shared_numeric_domain) are instantiated UNMODIFIED on the vendor BSRAM
// model; the ONLY change is the pool loader: the behavioural loader of tb_flow.v is replaced by the DUT, which fetches the
// source tensor from an engine-master DDR model (p10_sl_ddr_model in memory mode, image written by
// Verification/oracle/p10_sl_flow_gen.py) and drives the real hub load port and the pool flags.  Pass criteria:
//   * every output pixel of every command equals the plain-conv oracle of gen_case.py (bit-exact conv result),
//   * the words written by the DUT for every reload command equal the pool image of the package generator
//     gen_case.Layer.src_image (src.hex: independent anchor of the Spec D.12 placement),
//   * no canonical fault (hub, tile controller, parent, numeric domain), DUT fault = 0, flags/generation accepted by
//     the tile controller (source_pool_match) for every command.
// plusargs: +LAT +JIT +RQSTALL +GAP (DDR model), +DONEDLY=percent.  The vendor model GSR instance is in the TB top.
// Verdict: 'TB_P10_SOURCE_LOADER_FLOW: PASS checks=N errors=0' / 'TB_P10_SOURCE_LOADER_FLOW: FAIL ...' ($fatal).
`timescale 1ns/1ps
`ifndef DUT_MODULE
`define DUT_MODULE eits_p10_source_loader
`endif
module tb_p10_source_loader_flow;
    parameter integer SLOTS = 12;
    parameter integer MAXW = 20;
    parameter integer INIT_SWEEP = 1;
    parameter integer DMA_TIMEOUT = 1024;
    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #5 clk = ~clk;
    GSR GSR (.GSRI(1'b1));

    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    // ------------------------------------------------------------ stimulus
    reg [31:0]   manifest [0:63];
    reg [3311:0] cmd_mem [0:15];
    reg [2551:0] proof_mem [0:15];
    reg [31:0]   wt_mem [0:24575];
    reg [871:0]  src_mem [0:8191];
    reg [127:0]  jobs_mem [0:15];
    reg [31:0]   cfg_w [0:2];
    reg [383:0]  exp_mem [0:4095];
    integer ncmd;
    reg [3:0] cmd_idx;
    wire [3311:0] cur_cmd = cmd_mem[cmd_idx];
    wire [2548:0] cur_proof = proof_mem[cmd_idx][2548:0];
    wire [31:0] cur_src_off = manifest[1 + 3*cmd_idx];
    wire [31:0] cur_src_n   = manifest[2 + 3*cmd_idx];
    wire [31:0] cur_exp_off = manifest[3 + 3*cmd_idx];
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
    wire         src_rsp_valid, src_rsp_ready;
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
    wire [1:0]   pool_mode_known, pool_mode_load, pool_lease_active, pool_loaded;
    wire [127:0] pool_generation;
    wire         hub_load_ready;
    // ---- source loader (DUT) and its DDR model
    reg          sl_req_valid;
    wire         sl_req_ready;
    reg  [2:0]   sl_layout;
    reg          sl_pool;
    reg  [63:0]  sl_gen;
    reg  [31:0]  sl_src_base;
    reg  [9:0]   sl_in_h, sl_in_w;
    reg  [7:0]   sl_cbase, sl_nchan;
    reg  [5:0]   sl_hp, sl_wp;
    reg  [15:0]  sl_oy, sl_ox;
    wire         sl_done_valid;
    reg          sl_done_ready;
    reg  [1:0]   sl_pool_free_pulse;
    wire         sl_init_done, sl_busy, sl_fault, sl_progress;
    wire [7:0]   sl_fault_code;
    wire         d_load_valid, d_load_pool;
    wire [63:0]  d_load_lease, d_load_ce;
    wire [639:0] d_load_row;
    wire [127:0] d_load_be;
    wire [1023:0] d_load_data;
    wire         rq_valid, rq_ready, rd_valid, rd_ready, rd_last, rd_error;
    wire [31:0]  rq_addr;
    wire [7:0]   rq_beats;
    wire [255:0] rd_data;
    wire [31:0]  m_nreq, m_nbeats, m_ndone, m_outst, m_maxo, m_nbad, m_badaddr, m_cycle;
    wire [7:0]   m_badkind;
    reg [31:0]   c_lat, c_jit, c_rqs, c_gap;
    reg [127:0]  cur_jobv;
    integer      pa_ddly;
    reg          init_pulsed;
    `DUT_MODULE #(.SLOTS(SLOTS), .MAXW(MAXW), .INIT_SWEEP(INIT_SWEEP), .DMA_TIMEOUT(DMA_TIMEOUT)) u_sl (
        .clk(clk), .rst_n(rst_n),
        .sl_req_valid(sl_req_valid), .sl_req_ready(sl_req_ready), .sl_layout(sl_layout), .sl_pool(sl_pool),
        .sl_gen(sl_gen), .sl_src_base(sl_src_base), .sl_in_h(sl_in_h), .sl_in_w(sl_in_w), .sl_cbase(sl_cbase),
        .sl_nchan(sl_nchan), .sl_hp(sl_hp), .sl_wp(sl_wp), .sl_oy(sl_oy), .sl_ox(sl_ox),
        .sl_done_valid(sl_done_valid), .sl_done_ready(sl_done_ready), .sl_pool_free_pulse(sl_pool_free_pulse),
        .sl_init_done(sl_init_done), .sl_busy(sl_busy),
        .fault(sl_fault), .fault_code(sl_fault_code), .progress(sl_progress),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load), .pool_lease_active(pool_lease_active),
        .pool_loaded(pool_loaded), .pool_generation(pool_generation),
        .load_valid(d_load_valid), .load_ready(hub_load_ready), .load_pool(d_load_pool), .load_lease(d_load_lease),
        .load_a_ce(d_load_ce), .load_a_row(d_load_row), .load_a_byte_enable(d_load_be), .load_a_write_data(d_load_data),
        .rq_valid(rq_valid), .rq_ready(rq_ready), .rq_addr(rq_addr), .rq_beats(rq_beats),
        .rd_valid(rd_valid), .rd_ready(rd_ready), .rd_data(rd_data), .rd_last(rd_last), .rd_error(rd_error));
    p10_sl_ddr_model #(.MEM_BEATS(2048)) u_ddr (
        .clk(clk), .rst_n(rst_n),
        .rq_valid(rq_valid), .rq_ready(rq_ready), .rq_addr(rq_addr), .rq_beats(rq_beats),
        .rd_valid(rd_valid), .rd_ready(rd_ready), .rd_data(rd_data), .rd_last(rd_last), .rd_error(rd_error),
        .cfg_seed(32'd0), .cfg_dmode(4'd0), .cfg_mem(1'b1), .cfg_lat(c_lat), .cfg_jit(c_jit), .cfg_cap(32'd24),
        .cfg_rq_stall(c_rqs[7:0]), .cfg_gap(c_gap[7:0]), .cfg_err_req(32'hFFFFFFFF), .cfg_hole_req(32'hFFFFFFFF),
        .cfg_rnd(32'h2545F491),
        .n_req(m_nreq), .n_beats(m_nbeats), .n_done(m_ndone), .outstanding(m_outst), .max_outst(m_maxo),
        .n_bad(m_nbad), .bad_kind(m_badkind), .bad_addr(m_badaddr), .cycle(m_cycle));
    // tile controller <-> weight bank
    wire         wt_rd_valid, wt_rd_ready, wt_rsp_valid, wt_rsp_ready;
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
    wire         rq_req_valid, rq_req_ready, rq_cand_req_ready;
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
`ifdef OUTPHASE_CONST
    wire [3:0]   out_phase = 4'd2;   // eits_engine_top_full.v:1130 hardwires FILL
`else
    wire [3:0]   out_phase = (written < cur_pixels) ? 4'd2 : 4'd3;
`endif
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

`ifdef QUIESCENT_EXPR
    // the expression eits_engine_top_full.v:586 intends (K-gated rq_empty)
    wire numeric_quiescent = nd_rq_empty && !num_mac_busy && !nd_rq_fault;
`elsif QUIESCENT_EXPR2
    // K-independent alternative: registered credit count + array busy
    wire numeric_quiescent = (nd_rq_credits == 3'd0) && !num_mac_busy;
`else
    wire numeric_quiescent = 1'b1;
`endif

`ifdef CAND_ZERO
    wire cand_en = 1'b0;   // what eits_engine_top_full.v does today
`else
    wire cand_en = 1'b1;
`endif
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
        .out_write_valid(out_write_valid), .out_write_ready(1'b1),
        .out_candidate_write_ready(cand_en), .out_write_record(out_write_record),
        .weight_retire_valid(weight_retire_valid), .candidate_weight_retire_valid(),
        .weight_retire_ready(1'b1), .weight_retire_record(),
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
`ifdef SWAP_DW_STRIDE
        .ctl_dw_sh2(src_ctl_record[223]), .ctl_dw_sw2(src_ctl_record[222]),
`else
        .ctl_dw_sh2(src_ctl_record[222]), .ctl_dw_sw2(src_ctl_record[223]),
`endif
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
        .rsp_valid(src_rsp_valid), .rsp_ready(src_rsp_ready),
        .rsp_kind(hub_rsp_kind), .rsp_pool(hub_rsp_pool),
        .rsp_lease(hub_rsp_lease), .rsp_job(hub_rsp_job),
        .rsp_shared(hub_rsp_shared), .rsp_dw(hub_rsp_dw),
        .rsp_dense_tail_valid(hub_rsp_dense_tail), .rsp_dw_tail_valid(hub_rsp_dw_tail),
        .rsp_y(hub_rsp_y), .rsp_x(hub_rsp_x), .rsp_k_block(hub_rsp_k),
        .rsp_first(hub_rsp_first), .rsp_last(hub_rsp_last),
        .rsp_gray(hub_rsp_gray), .rsp_edge8(hub_rsp_edge8), .rsp_tag(hub_rsp_tag),
        .load_valid(d_load_valid), .load_ready(hub_load_ready),
        .load_pool(d_load_pool), .load_lease(d_load_lease),
        .load_a_ce(d_load_ce), .load_a_row(d_load_row),
        .load_a_byte_enable(d_load_be),
        .load_a_write_data(d_load_data),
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
        .rd_valid(wt_rd_valid), .rd_ready(wt_rd_ready),
        .rd_owner_tag(wt_rd_record[31:0]), .rd_layer_tag(wt_rd_record[63:32]),
        .rd_row(wt_rd_record[73:64]), .rd_tag(wt_rd_record[105:74]),
        .rd_rsp_valid(wt_rsp_valid), .rd_rsp_ready(wt_rsp_ready),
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
        .conv_rq_req_valid(rq_req_valid), .conv_rq_req_ready(rq_req_ready),
        .conv_rq_candidate_req_ready(rq_cand_req_ready),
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
    integer errors = 0, checks = 0;
    integer t_setup, t_cmd_ack, t_run, t_first_mac, t_last_mac, t_done, t_srcload0;
    integer n_mac, n_wr;
    reg [4:0] tc_phase_d;

    always @(posedge clk) begin
        if (!rst_n) begin
            st <= S_RST; cmd_idx <= 0; wt_idx <= 0;
            setup_valid <= 0; proof_valid <= 0; release_valid <= 0;
            wb_cmd_valid <= 0; wb_cmd_op <= 0; wb_cmd_rsp_ready <= 0;
            wb_load_valid <= 0; wb_load_done_ready <= 0;
            sl_req_valid <= 1'b0; sl_pool_free_pulse <= 2'b00; init_pulsed <= 1'b0;
            weight_lease_r <= 64'd0; written <= 0;
        end else begin
            sl_pool_free_pulse <= 2'b00;
            if (sl_init_done && !init_pulsed) begin sl_pool_free_pulse <= 2'b11; init_pulsed <= 1'b1; end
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
                            $display("TB_P10_SOURCE_LOADER_FLOW: FAIL weight LOAD cmd error %0d", wb_cmd_rsp_error);
                            $fatal(1, "TB_P10_SOURCE_LOADER_FLOW: verdict FAIL");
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
                            $display("TB_P10_SOURCE_LOADER_FLOW: FAIL weight load_done error %0d", wb_load_done_error);
                            $fatal(1, "TB_P10_SOURCE_LOADER_FLOW: verdict FAIL");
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
                            $display("TB_P10_SOURCE_LOADER_FLOW: FAIL weight COMPUTE cmd error %0d", wb_cmd_rsp_error);
                            $fatal(1, "TB_P10_SOURCE_LOADER_FLOW: verdict FAIL");
                        end
                        $display("FLOW: weights loaded rows=%0d words=%0d cyc=%0d state=%0d",
                                 w_rows, w_words, cyc, wb_state);
                        st <= S_SRC_PREP;
                    end
                end
                // ---------------- source loader (DUT): one job = one pool = one tile patch (DW: tile x group)
                S_SRC_PREP: begin
                    if (cur_src_n == 0) begin
                        st <= S_CLAIM;                 // pool content reused (same tile, next group)
                    end else if (!sl_req_valid && init_pulsed && sl_init_done) begin
                        cur_jobv = jobs_mem[cmd_idx];
                        sl_layout <= cur_jobv[2:0]; sl_pool <= cur_pool; sl_src_base <= cur_jobv[35:4];
                        sl_in_h <= cur_jobv[45:36]; sl_in_w <= cur_jobv[55:46]; sl_cbase <= cur_jobv[63:56];
                        sl_nchan <= cur_jobv[71:64]; sl_hp <= cur_jobv[77:72]; sl_wp <= cur_jobv[83:78];
                        sl_oy <= cur_jobv[99:84]; sl_ox <= cur_jobv[115:100];
                        sl_gen <= cur_gen;            // cmd[1827:1764]: the generation the tile controller checks
                        sl_req_valid <= 1'b1;
                        t_srcload0 = cyc;
                        st <= S_SRC_LOAD;
                    end
                end
                S_SRC_LOAD: begin
                    if (sl_req_valid && sl_req_ready) sl_req_valid <= 1'b0;
                    if (sl_done_valid && sl_done_ready) begin
                        $display("FLOW: cmd%0d source pool%0d loaded by the DUT cycles=%0d (tc.phase=%0d during load)",
                                 cmd_idx, cur_pool, cyc - t_srcload0, u_tc.phase_q);
                        st <= S_SRC_COMMIT;
                    end
                end
                S_SRC_COMMIT: st <= S_CLAIM;
                S_CLAIM: begin
                    written <= 0; n_mac = 0; n_wr = 0;
                    st <= S_SETUP; setup_valid <= 1'b1; proof_valid <= 1'b1;
                    t_setup = cyc;
                end
                S_SETUP: begin
                    if (setup_valid && setup_ready) begin
                        setup_valid <= 1'b0; st <= S_RUN; t_cmd_ack = cyc;
                    end
                end
                S_RUN: begin
                    if (tc_done_valid) begin
                        t_done = cyc; st <= S_RELEASE; release_valid <= 1'b1;
                    end
                end
                S_RELEASE: begin
                    if (release_valid && release_ready) begin
                        release_valid <= 1'b0; proof_valid <= 1'b0;
                        sl_pool_free_pulse <= (cur_pool ? 2'b10 : 2'b01);
                        $display("FLOW: cmd%0d DONE kind=%0d T=%0d K=%0d | setup->ack=%0d ack->RUN=%0d RUN(first..last mac_in)=%0d last_mac->done=%0d ack->done=%0d | mac_in=%0d writes=%0d",
                            cmd_idx, cur_cmd[1861:1860], cur_pixels, cur_cmd[1746:1740],
                            t_cmd_ack - t_setup, t_run - t_cmd_ack, t_last_mac - t_first_mac + 1,
                            t_done - t_last_mac, t_done - t_cmd_ack, n_mac, n_wr);
                        if (n_wr != cur_pixels) begin
                            errors = errors + 1;
                            $display("FLOW: MISMATCH write count %0d != %0d", n_wr, cur_pixels);
                        end
                        if (cmd_idx + 1 == ncmd) st <= S_WR_CMD;
                        else begin cmd_idx <= cmd_idx + 1; st <= S_SRC_PREP; end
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
                            $display("FLOW: MISMATCH weight RELEASE error %0d", wb_cmd_rsp_error);
                        end
                        st <= S_FINISH;
                    end
                end
                S_FINISH: begin
                    if (wb_state == 3'd0) begin
                        if (errors == 0) begin
                            $display("TB_P10_SOURCE_LOADER_FLOW: PASS checks=%0d errors=0", checks);
                            $finish;
                        end else begin
                            $display("TB_P10_SOURCE_LOADER_FLOW: FAIL checks=%0d errors=%0d", checks, errors);
                            $fatal(1, "TB_P10_SOURCE_LOADER_FLOW: verdict FAIL");
                        end
                    end
                end
                default: st <= S_RST;
            endcase

            // ---- scoreboard on the output write stream
            if (out_write_valid) begin
                written <= written + 9'd1;
                n_wr = n_wr + 1;
                checks = checks + 1;
                if (out_write_record[233:226] !== written[7:0]
                    || out_write_record[723:712] !== 12'd0
                    || out_write_record[711:328] !== exp_mem[cur_exp_off + written]) begin
                    errors = errors + 1;
                    if (errors < 12)
                        $display("FLOW: MISMATCH cmd%0d pixel=%0d local=%0d err=%h\n   got=%h\n   exp=%h",
                            cmd_idx, written, out_write_record[233:226],
                            out_write_record[723:712], out_write_record[711:328],
                            exp_mem[cur_exp_off + written]);
                end
            end
            if (num_mac_in_valid && num_mac_in_ready) begin
                if (n_mac == 0) t_first_mac = cyc;
                t_last_mac = cyc;
                n_mac = n_mac + 1;
            end
            tc_phase_d <= u_tc.phase_q;
            if (u_tc.phase_q != tc_phase_d) begin
                if (u_tc.phase_q == 5'd9) t_run = cyc;
`ifdef TRACE_PHASE
                $display("FLOW:   cyc=%0d tc.phase %0d -> %0d", cyc, tc_phase_d, u_tc.phase_q);
`endif
            end
            // ---- any canonical fault is fatal for the experiment
            if (hub_fault || tc_obs_W || tc_obs_O || par_obs_W || par_obs_O
                || nd_owner_obs_W || nd_owner_obs_O || nd_rq_obs_W || nd_rq_obs_O
                || nd_rq_fault || num_mac_coherence_fault || sl_fault || (m_nbad != 0)) begin
                $display("FLOW: DUT fault=%b code=0x%02h ddr_sniffer=%0d kind=%0d", sl_fault, sl_fault_code, m_nbad, m_badkind);
                $display("TB_P10_SOURCE_LOADER_FLOW: FAIL canonical fault cyc=%0d st=%0d tc.phase=%0d hub=%b(code %0d) tcW=%b tcO=%b tc_code=%0d parW=%b parO=%b par_code=%0d ndW=%b ndO=%b nd_code=%0d rqW=%b rqO=%b rq_code=%0d rqfault=%b maccoh=%b",
                    cyc, st, u_tc.phase_q, hub_fault, hub_fault_code, tc_obs_W, tc_obs_O,
                    tc_obs_code, par_obs_W, par_obs_O, par_obs_code,
                    nd_owner_obs_W, nd_owner_obs_O, nd_owner_obs_code,
                    nd_rq_obs_W, nd_rq_obs_O, nd_rq_obs_code, nd_rq_fault,
                    num_mac_coherence_fault);
                $fatal(1, "TB_P10_SOURCE_LOADER_FLOW: verdict FAIL");
            end
        end
    end

    // ------------------------------------------------------------ anchor: the words written by the DUT == the pool image of
    // the package generator (src.hex = gen_case.Layer.src_image, the canonical-flow model): set equality per reload command
    reg [15:0]  an_data [0:65535];
    integer     an_tag  [0:65535];
    integer     an_seen [0:65535];
    integer     an_serial, an_exp_n, an_got_n, an_k;
    reg [1:0]   an_p_mload, an_act;
    initial begin an_serial = 0; an_exp_n = 0; an_got_n = 0; an_p_mload = 2'b00; an_act = 2'b00; for (an_k = 0; an_k < 65536; an_k = an_k + 1) begin an_tag[an_k] = 0; an_seen[an_k] = 0; end end
    always @(posedge clk) begin : anchor
        integer p, b, u, idx, nb, off, row;
        reg [871:0] bt;
        reg [31:0]  ce;
        reg [319:0] rows;
        reg [511:0] dat;
        reg [15:0]  wd;
        if (!rst_n) begin
            an_p_mload <= 2'b00; an_act <= 2'b00;
        end else begin
            for (p = 0; p < 2; p = p + 1) begin
                if (sl_init_done && pool_mode_load[p] && !an_p_mload[p]) begin       // activation of pool p
                    an_serial = an_serial + 1; an_exp_n = 0; an_got_n = 0; an_act[p] <= 1'b1;
                    off = manifest[1 + 3*cmd_idx]; nb = manifest[2 + 3*cmd_idx];
                    for (b = 0; b < nb; b = b + 1) begin
                        bt = src_mem[off + b]; ce = bt[863:832]; rows = bt[831:512]; dat = bt[511:0];
                        for (u = 0; u < 32; u = u + 1) if (ce[u]) begin
                            idx = (p*32 + u)*1024 + rows[u*10 +: 10];
                            an_tag[idx] = an_serial; an_data[idx] = dat[u*16 +: 16]; an_exp_n = an_exp_n + 1;
                        end
                    end
                end
                if (sl_init_done && !pool_mode_load[p] && an_p_mload[p] && an_act[p]) begin   // commit of pool p
                    checks = checks + 1;
                    an_act[p] <= 1'b0;
                    if (an_got_n != an_exp_n) begin
                        errors = errors + 1;
                        $display("FLOW: MISMATCH anchor cmd%0d: the DUT wrote %0d distinct words, the generator image has %0d", cmd_idx, an_got_n, an_exp_n);
                    end
                end
            end
            an_p_mload <= pool_mode_load;
            if (d_load_valid && sl_init_done) begin
                p = d_load_pool;
                for (u = 0; u < 32; u = u + 1) if (d_load_ce[p*32 + u]) begin
                    row = d_load_row[(p*32 + u)*10 +: 10];
                    wd  = d_load_data[(p*32 + u)*16 +: 16];
                    idx = (p*32 + u)*1024 + row;
                    checks = checks + 1;
                    if (an_tag[idx] != an_serial) begin
                        errors = errors + 1;
                        if (errors < 12) $display("FLOW: MISMATCH anchor cmd%0d: word (unit %0d,row %0d)=%h is not in the generator image", cmd_idx, p*32 + u, row, wd);
                    end else begin
                        if (an_data[idx] !== wd) begin
                            errors = errors + 1;
                            if (errors < 12) $display("FLOW: MISMATCH anchor cmd%0d: word (unit %0d,row %0d) got %h exp %h", cmd_idx, p*32 + u, row, wd, an_data[idx]);
                        end
                        if (an_seen[idx] == an_serial) begin
                            errors = errors + 1;
                            if (errors < 12) $display("FLOW: MISMATCH anchor cmd%0d: word (unit %0d,row %0d) written twice", cmd_idx, p*32 + u, row);
                        end else begin an_seen[idx] = an_serial; an_got_n = an_got_n + 1; end
                    end
                end
            end
        end
    end

    initial begin
        $readmemh("manifest.hex", manifest);
        $readmemh("cmd.hex", cmd_mem);
        $readmemh("proof.hex", proof_mem);
        $readmemh("wt.hex", wt_mem);
        $readmemh("src.hex", src_mem);
        $readmemh("exp.hex", exp_mem);
        $readmemh("jobs.hex", jobs_mem);
        $readmemh("flow_cfg.hex", cfg_w);
        $readmemh("ddr.hex", u_ddr.mem);
        if (!$value$plusargs("LAT=%d", c_lat)) c_lat = 12;
        if (!$value$plusargs("JIT=%d", c_jit)) c_jit = 0;
        if (!$value$plusargs("RQSTALL=%d", c_rqs)) c_rqs = 0;
        if (!$value$plusargs("GAP=%d", c_gap)) c_gap = 0;
        if (!$value$plusargs("DONEDLY=%d", pa_ddly)) pa_ddly = 0;
        sl_done_ready = 1'b1;
        ncmd = manifest[0];
        repeat (5) @(posedge clk);
        @(negedge clk); rst_n = 1'b1;
    end
    initial begin
`ifdef SHORT_WD
        #300000;
`else
        #400000000;
`endif
        $display("TB_P10_SOURCE_LOADER_FLOW: FAIL watchdog st=%0d tc.phase=%0d par.phase=%0d cyc=%0d", st,
                 u_tc.phase_q, par_phase, cyc);
        $fatal(1, "TB_P10_SOURCE_LOADER_FLOW: verdict FAIL");
    end
endmodule
