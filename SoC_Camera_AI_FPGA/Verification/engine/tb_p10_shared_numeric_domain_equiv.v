// Self-checking unit TB for eits_shared_numeric_domain:  ACQUIRE/RELEASE
// lifecycle, errors while ARMED, MAC pass-through, guard freeze.
`timescale 1ns/1ps
module tb_p10_shared_numeric_domain_equiv;
    reg clk = 0, rst_n = 0;
    reg guard_failed = 0, guard_kill = 0;
    reg mac_ctx_valid = 0;
    wire mac_ctx_ready;
    reg [383: 0] mac_ctx_bias = 0;
    reg mac_in_valid = 0;
    wire mac_in_ready;
    reg [1535: 0] mac_in_activation = 0, mac_in_weight = 0;
    reg mac_in_first = 0, mac_in_last = 0;
    reg [31: 0] mac_in_tag = 0;
    wire mac_out_valid;
    reg mac_out_ready = 1;
    wire [383: 0] mac_out_acc;
    wire [11: 0] mac_out_error;
    wire [383: 0] mac_out_lane_tag;
    wire [31: 0] mac_out_tag;
    wire mac_busy, mac_coherence_fault;
    wire candidate_mac_ctx_ready, candidate_mac_in_ready, candidate_mac_out_valid;
    reg owner_cmd_valid = 0;
    wire owner_cmd_ready;
    reg [1: 0] owner_cmd_op = 0, owner_cmd_producer = 0;
    reg [63: 0] owner_cmd_numeric_lease = 0, owner_cmd_job = 0;
    reg [31: 0] owner_cmd_tag = 0;
    reg owner_cmd_registry_valid = 0, owner_cmd_quiescent = 0;
    reg [511: 0] owner_cmd_reference_bundle = 0;
    reg [6: 0] owner_cmd_reference_available = 0;
    reg owner_cmd_reference_valid = 0;
    reg conv_join_drained = 1, add_join_drained = 1, lif_join_drained = 1;
    reg ctx_valid = 0;
    wire ctx_ready;
    reg [1: 0] ctx_producer = 0;
    reg [31: 0] ctx_context_tag = 0, ctx_destination_lease_tag = 0;
    reg [7: 0] ctx_channels = 0;
    reg [15: 0] ctx_plane_elements = 0;
    wire candidate_ctx_ready;
    reg rq_upstream_fault = 0;
    wire owner_valid;
    wire [1: 0] owner_producer;
    wire [63: 0] owner_numeric_lease, owner_job;
    wire [31: 0] owner_command_tag;
    wire [511: 0] owner_reference_bundle;
    wire [6: 0] owner_reference_available;
    wire owner_reference_valid;
    wire published_ctx_valid;
    wire [1: 0] published_ctx_producer;
    wire [31: 0] published_context_tag, published_destination_lease_tag;
    wire [7: 0] published_channels;
    wire [15: 0] published_plane_elements;
    wire [2: 0] rq_credits_used;
    wire rq_empty, rq_fault, rq_coherence_fault;
    wire rq_diagnostic_valid;
    wire [7: 0] rq_diagnostic_code;
    wire [31: 0] rq_diag_txn, rq_diag_ctx, rq_diag_src;
    wire [11: 0] rq_diag_lane;
    reg conv_rq_req_valid = 0;
    wire conv_rq_req_ready, conv_rq_candidate_req_ready;
    reg [1: 0] conv_rq_req_kind = 0;
    reg [31: 0] conv_rq_req_transaction_tag = 0, conv_rq_req_source_tag = 0;
    reg [11: 0] conv_rq_req_lane_mask = 0;
    reg [15: 0] conv_rq_req_pixel_index = 0;
    reg [7: 0] conv_rq_req_channel_base = 0;
    reg [383: 0] conv_rq_req_acc = 0;
    reg [287: 0] conv_rq_req_multiplier = 0;
    reg [71: 0] conv_rq_req_shift = 0;
    reg [11: 0] conv_rq_req_relu = 0, conv_rq_req_source_error = 0;
    wire conv_rq_candidate_rsp_valid, conv_rq_rsp_valid;
    reg conv_rq_rsp_ready = 1;
    wire [189: 0] conv_rq_rsp_metadata;
    wire [383: 0] conv_rq_rsp_payload;
    wire [11: 0] conv_rq_rsp_error;
    wire add_rq_req_ready, add_rq_candidate_req_ready;
    wire lif_rq_req_ready, lif_rq_candidate_req_ready;
    wire owner_obs_W, owner_obs_O, owner_obs_local_sticky;
    wire [7: 0] owner_obs_current_code;
    wire [1: 0] owner_obs_record_origin;
    wire [4: 0] owner_obs_record_available;
    wire [31: 0] owner_obs_txn, owner_obs_ctx, owner_obs_src, owner_obs_dst;
    wire [11: 0] owner_obs_lane;
    wire owner_obs_ref_valid;
    wire [6: 0] owner_obs_ref_avail;
    wire [511: 0] owner_obs_ref_bundle;
    wire rq_obs_W, rq_obs_O, rq_obs_sticky;
    wire [7: 0] rq_obs_code;
    wire [1: 0] rq_obs_origin;
    wire [4: 0] rq_obs_avail;
    wire [31: 0] rq_obs_txn, rq_obs_ctx, rq_obs_src, rq_obs_dst;
    wire [11: 0] rq_obs_lane;
    wire rq_obs_ref_valid;
    wire [6: 0] rq_obs_ref_avail;
    wire [511: 0] rq_obs_ref_bundle;
    wire owner_obs_command_record_valid;
    wire [1: 0] owner_obs_command_op, owner_obs_command_producer;
    wire [63: 0] owner_obs_command_numeric_lease, owner_obs_command_job;
    wire [31: 0] owner_obs_command_tag;
    wire owner_obs_command_registry_valid, owner_obs_command_quiescent;
    wire [511: 0] owner_obs_command_reference_bundle;
    wire [6: 0] owner_obs_command_reference_available;
    wire owner_obs_command_reference_valid;
    wire published_mac_context_valid;
    reg [63: 0] test_job = 64'h1234_5678_9ABC_DEF0;
    integer i, l, errors = 0, checks = 0;
    integer dot, total64;
    reg [31: 0] e_acc [0: 11];
    reg [1535: 0] act, wgt;

    always #5 clk = ~clk;

    wire mac_ctx_ready_v;
    wire mac_in_ready_v;
    wire mac_out_valid_v;
    wire [383:0] mac_out_acc_v;
    wire [11:0] mac_out_error_v;
    wire [383:0] mac_out_lane_tag_v;
    wire [31:0] mac_out_tag_v;
    wire mac_busy_v;
    wire mac_coherence_fault_v;
    wire candidate_mac_ctx_ready_v;
    wire candidate_mac_in_ready_v;
    wire candidate_mac_out_valid_v;
    wire owner_cmd_ready_v;
    wire ctx_ready_v;
    wire candidate_ctx_ready_v;
    wire owner_valid_v;
    wire [1:0] owner_producer_v;
    wire [63:0] owner_numeric_lease_v;
    wire [63:0] owner_job_v;
    wire [31:0] owner_command_tag_v;
    wire [511:0] owner_reference_bundle_v;
    wire [6:0] owner_reference_available_v;
    wire owner_reference_valid_v;
    wire published_ctx_valid_v;
    wire [1:0] published_ctx_producer_v;
    wire [31:0] published_context_tag_v;
    wire [31:0] published_destination_lease_tag_v;
    wire [7:0] published_channels_v;
    wire [15:0] published_plane_elements_v;
    wire [2:0] rq_credits_used_v;
    wire rq_empty_v;
    wire rq_fault_v;
    wire rq_coherence_fault_v;
    wire rq_diagnostic_valid_v;
    wire [7:0] rq_diagnostic_code_v;
    wire [31:0] rq_diag_txn_v;
    wire [31:0] rq_diag_ctx_v;
    wire [31:0] rq_diag_src_v;
    wire [11:0] rq_diag_lane_v;
    wire conv_rq_req_ready_v;
    wire conv_rq_candidate_req_ready_v;
    wire conv_rq_candidate_rsp_valid_v;
    wire conv_rq_rsp_valid_v;
    wire [189:0] conv_rq_rsp_metadata_v;
    wire [383:0] conv_rq_rsp_payload_v;
    wire [11:0] conv_rq_rsp_error_v;
    wire add_rq_req_ready_v;
    wire add_rq_candidate_req_ready_v;
    wire lif_rq_req_ready_v;
    wire lif_rq_candidate_req_ready_v;
    wire owner_obs_W_v;
    wire owner_obs_O_v;
    wire owner_obs_local_sticky_v;
    wire [7:0] owner_obs_current_code_v;
    wire [1:0] owner_obs_record_origin_v;
    wire [4:0] owner_obs_record_available_v;
    wire [31:0] owner_obs_txn_v;
    wire [31:0] owner_obs_ctx_v;
    wire [31:0] owner_obs_src_v;
    wire [31:0] owner_obs_dst_v;
    wire [11:0] owner_obs_lane_v;
    wire owner_obs_ref_valid_v;
    wire [6:0] owner_obs_ref_avail_v;
    wire [511:0] owner_obs_ref_bundle_v;
    wire rq_obs_W_v;
    wire rq_obs_O_v;
    wire rq_obs_sticky_v;
    wire [7:0] rq_obs_code_v;
    wire [1:0] rq_obs_origin_v;
    wire [4:0] rq_obs_avail_v;
    wire [31:0] rq_obs_txn_v;
    wire [31:0] rq_obs_ctx_v;
    wire [31:0] rq_obs_src_v;
    wire [31:0] rq_obs_dst_v;
    wire [11:0] rq_obs_lane_v;
    wire rq_obs_ref_valid_v;
    wire [6:0] rq_obs_ref_avail_v;
    wire [511:0] rq_obs_ref_bundle_v;
    wire owner_obs_command_record_valid_v;
    wire [1:0] owner_obs_command_op_v;
    wire [1:0] owner_obs_command_producer_v;
    wire [63:0] owner_obs_command_numeric_lease_v;
    wire [63:0] owner_obs_command_job_v;
    wire [31:0] owner_obs_command_tag_v;
    wire owner_obs_command_registry_valid_v;
    wire owner_obs_command_quiescent_v;
    wire [511:0] owner_obs_command_reference_bundle_v;
    wire [6:0] owner_obs_command_reference_available_v;
    wire owner_obs_command_reference_valid_v;
    wire published_mac_context_valid_v;
    eits_shared_numeric_domain u (
        .clk(clk), .rst_n(rst_n), .guard_failed(guard_failed), .guard_kill(guard_kill),
        .mac_ctx_valid(mac_ctx_valid), .mac_ctx_ready(mac_ctx_ready),
        .mac_ctx_bias(mac_ctx_bias), .mac_in_valid(mac_in_valid),
        .mac_in_ready(mac_in_ready), .mac_in_activation(mac_in_activation),
        .mac_in_weight(mac_in_weight), .mac_in_first(mac_in_first),
        .mac_in_last(mac_in_last), .mac_in_tag(mac_in_tag), .mac_out_valid(mac_out_valid),
        .mac_out_ready(mac_out_ready), .mac_out_acc(mac_out_acc),
        .mac_out_error(mac_out_error), .mac_out_lane_tag(mac_out_lane_tag),
        .mac_out_tag(mac_out_tag), .mac_busy(mac_busy), .mac_coherence_fault(mac_coherence_fault),
        .candidate_mac_ctx_ready(candidate_mac_ctx_ready),
        .candidate_mac_in_ready(candidate_mac_in_ready),
        .candidate_mac_out_valid(candidate_mac_out_valid),
        .owner_cmd_valid(owner_cmd_valid), .owner_cmd_ready(owner_cmd_ready),
        .owner_cmd_op(owner_cmd_op), .owner_cmd_producer(owner_cmd_producer),
        .owner_cmd_numeric_lease(owner_cmd_numeric_lease), .owner_cmd_job(owner_cmd_job),
        .owner_cmd_tag(owner_cmd_tag), .owner_cmd_registry_valid(owner_cmd_registry_valid),
        .owner_cmd_quiescent(owner_cmd_quiescent),
        .owner_cmd_reference_bundle(owner_cmd_reference_bundle),
        .owner_cmd_reference_available(owner_cmd_reference_available),
        .owner_cmd_reference_valid(owner_cmd_reference_valid),
        .conv_join_drained(conv_join_drained), .add_join_drained(add_join_drained),
        .lif_join_drained(lif_join_drained), .ctx_valid(ctx_valid), .ctx_ready(ctx_ready),
        .ctx_producer(ctx_producer), .ctx_context_tag(ctx_context_tag),
        .ctx_destination_lease_tag(ctx_destination_lease_tag), .ctx_channels(ctx_channels),
        .ctx_plane_elements(ctx_plane_elements), .candidate_ctx_ready(candidate_ctx_ready),
        .rq_upstream_fault(rq_upstream_fault), .owner_valid(owner_valid),
        .owner_producer(owner_producer), .owner_numeric_lease(owner_numeric_lease),
        .owner_job(owner_job), .owner_command_tag(owner_command_tag),
        .owner_reference_bundle(owner_reference_bundle),
        .owner_reference_available(owner_reference_available),
        .owner_reference_valid(owner_reference_valid),
        .published_ctx_valid(published_ctx_valid),
        .published_ctx_producer(published_ctx_producer),
        .published_context_tag(published_context_tag),
        .published_destination_lease_tag(published_destination_lease_tag),
        .published_channels(published_channels),
        .published_plane_elements(published_plane_elements),
        .rq_credits_used(rq_credits_used), .rq_empty(rq_empty), .rq_fault(rq_fault),
        .rq_coherence_fault(rq_coherence_fault),
        .rq_diagnostic_valid(rq_diagnostic_valid), .rq_diagnostic_code(rq_diagnostic_code),
        .rq_diagnostic_transaction_tag(rq_diag_txn), .rq_diagnostic_context_tag(rq_diag_ctx),
        .rq_diagnostic_source_tag(rq_diag_src), .rq_diagnostic_lane_error(rq_diag_lane),
        .conv_rq_req_valid(conv_rq_req_valid), .conv_rq_req_ready(conv_rq_req_ready),
        .conv_rq_candidate_req_ready(conv_rq_candidate_req_ready),
        .conv_rq_req_kind(conv_rq_req_kind),
        .conv_rq_req_transaction_tag(conv_rq_req_transaction_tag),
        .conv_rq_req_source_tag(conv_rq_req_source_tag),
        .conv_rq_req_lane_mask(conv_rq_req_lane_mask),
        .conv_rq_req_pixel_index(conv_rq_req_pixel_index),
        .conv_rq_req_channel_base(conv_rq_req_channel_base),
        .conv_rq_req_acc(conv_rq_req_acc),
        .conv_rq_req_multiplier(conv_rq_req_multiplier),
        .conv_rq_req_shift(conv_rq_req_shift), .conv_rq_req_relu(conv_rq_req_relu),
        .conv_rq_req_source_error(conv_rq_req_source_error),
        .conv_rq_candidate_rsp_valid(conv_rq_candidate_rsp_valid),
        .conv_rq_rsp_valid(conv_rq_rsp_valid), .conv_rq_rsp_ready(conv_rq_rsp_ready),
        .conv_rq_rsp_metadata(conv_rq_rsp_metadata), .conv_rq_rsp_payload(conv_rq_rsp_payload),
        .conv_rq_rsp_error(conv_rq_rsp_error),
        .add_rq_req_valid(1'b0), .add_rq_req_ready(add_rq_req_ready),
        .add_rq_candidate_req_ready(add_rq_candidate_req_ready),
        .add_rq_req_kind(2'd0), .add_rq_req_transaction_tag(32'd0),
        .add_rq_req_source_tag(32'd0), .add_rq_req_lane_mask(12'd0),
        .add_rq_req_pixel_index(16'd0), .add_rq_req_channel_base(8'd0),
        .add_rq_req_acc(384'd0), .add_rq_req_multiplier(288'd0),
        .add_rq_req_shift(72'd0), .add_rq_req_relu(12'd0),
        .add_rq_req_source_error(12'd0), .add_rq_candidate_rsp_valid(),
        .add_rq_rsp_valid(), .add_rq_rsp_ready(1'b1), .add_rq_rsp_metadata(),
        .add_rq_rsp_payload(), .add_rq_rsp_error(),
        .lif_rq_req_valid(1'b0), .lif_rq_req_ready(lif_rq_req_ready),
        .lif_rq_candidate_req_ready(lif_rq_candidate_req_ready),
        .lif_rq_req_kind(2'd0), .lif_rq_req_transaction_tag(32'd0),
        .lif_rq_req_source_tag(32'd0), .lif_rq_req_lane_mask(12'd0),
        .lif_rq_req_pixel_index(16'd0), .lif_rq_req_channel_base(8'd0),
        .lif_rq_req_acc(384'd0), .lif_rq_req_multiplier(288'd0),
        .lif_rq_req_shift(72'd0), .lif_rq_req_relu(12'd0),
        .lif_rq_req_source_error(12'd0), .lif_rq_candidate_rsp_valid(),
        .lif_rq_rsp_valid(), .lif_rq_rsp_ready(1'b1), .lif_rq_rsp_metadata(),
        .lif_rq_rsp_payload(), .lif_rq_rsp_error(),
        .owner_obs_W(owner_obs_W), .owner_obs_O(owner_obs_O),
        .owner_obs_local_sticky(owner_obs_local_sticky),
        .owner_obs_current_code(owner_obs_current_code),
        .owner_obs_record_origin(owner_obs_record_origin),
        .owner_obs_record_available(owner_obs_record_available),
        .owner_obs_transaction_tag(owner_obs_txn), .owner_obs_context_tag(owner_obs_ctx),
        .owner_obs_source_tag(owner_obs_src), .owner_obs_destination_tag(owner_obs_dst),
        .owner_obs_lane_error(owner_obs_lane),
        .owner_obs_reference_valid(owner_obs_ref_valid),
        .owner_obs_reference_available(owner_obs_ref_avail),
        .owner_obs_reference_bundle(owner_obs_ref_bundle),
        .rq_obs_W(rq_obs_W), .rq_obs_O(rq_obs_O), .rq_obs_local_sticky(rq_obs_sticky),
        .rq_obs_current_code(rq_obs_code), .rq_obs_record_origin(rq_obs_origin),
        .rq_obs_record_available(rq_obs_avail), .rq_obs_transaction_tag(rq_obs_txn),
        .rq_obs_context_tag(rq_obs_ctx), .rq_obs_source_tag(rq_obs_src),
        .rq_obs_destination_tag(rq_obs_dst), .rq_obs_lane_error(rq_obs_lane),
        .rq_obs_reference_valid(rq_obs_ref_valid),
        .rq_obs_reference_available(rq_obs_ref_avail),
        .rq_obs_reference_bundle(rq_obs_ref_bundle),
        .owner_resolved_reference_valid(1'b0), .owner_resolved_reference_available(7'd0),
        .owner_resolved_reference_bundle(512'd0),
        .rq_resolved_reference_valid(1'b0), .rq_resolved_reference_available(7'd0),
        .rq_resolved_reference_bundle(512'd0),
        .owner_obs_command_record_valid(owner_obs_command_record_valid),
        .owner_obs_command_op(owner_obs_command_op),
        .owner_obs_command_producer(owner_obs_command_producer),
        .owner_obs_command_numeric_lease(owner_obs_command_numeric_lease),
        .owner_obs_command_job(owner_obs_command_job),
        .owner_obs_command_tag(owner_obs_command_tag),
        .owner_obs_command_registry_valid(owner_obs_command_registry_valid),
        .owner_obs_command_quiescent(owner_obs_command_quiescent),
        .owner_obs_command_reference_bundle(owner_obs_command_reference_bundle),
        .owner_obs_command_reference_available(owner_obs_command_reference_available),
        .owner_obs_command_reference_valid(owner_obs_command_reference_valid),
        .published_mac_context_valid(published_mac_context_valid));
    eits_p10_shared_numeric_domain u_var (
        .clk(clk), .rst_n(rst_n), .guard_failed(guard_failed), .guard_kill(guard_kill),
        .mac_ctx_valid(mac_ctx_valid), .mac_ctx_ready(mac_ctx_ready_v),
        .mac_ctx_bias(mac_ctx_bias), .mac_in_valid(mac_in_valid),
        .mac_in_ready(mac_in_ready_v), .mac_in_activation(mac_in_activation),
        .mac_in_weight(mac_in_weight), .mac_in_first(mac_in_first),
        .mac_in_last(mac_in_last), .mac_in_tag(mac_in_tag), .mac_out_valid(mac_out_valid_v),
        .mac_out_ready(mac_out_ready), .mac_out_acc(mac_out_acc_v),
        .mac_out_error(mac_out_error_v), .mac_out_lane_tag(mac_out_lane_tag_v),
        .mac_out_tag(mac_out_tag_v), .mac_busy(mac_busy_v), .mac_coherence_fault(mac_coherence_fault_v),
        .candidate_mac_ctx_ready(candidate_mac_ctx_ready_v),
        .candidate_mac_in_ready(candidate_mac_in_ready_v),
        .candidate_mac_out_valid(candidate_mac_out_valid_v),
        .owner_cmd_valid(owner_cmd_valid), .owner_cmd_ready(owner_cmd_ready_v),
        .owner_cmd_op(owner_cmd_op), .owner_cmd_producer(owner_cmd_producer),
        .owner_cmd_numeric_lease(owner_cmd_numeric_lease), .owner_cmd_job(owner_cmd_job),
        .owner_cmd_tag(owner_cmd_tag), .owner_cmd_registry_valid(owner_cmd_registry_valid),
        .owner_cmd_quiescent(owner_cmd_quiescent),
        .owner_cmd_reference_bundle(owner_cmd_reference_bundle),
        .owner_cmd_reference_available(owner_cmd_reference_available),
        .owner_cmd_reference_valid(owner_cmd_reference_valid),
        .conv_join_drained(conv_join_drained), .add_join_drained(add_join_drained),
        .lif_join_drained(lif_join_drained), .ctx_valid(ctx_valid), .ctx_ready(ctx_ready_v),
        .ctx_producer(ctx_producer), .ctx_context_tag(ctx_context_tag),
        .ctx_destination_lease_tag(ctx_destination_lease_tag), .ctx_channels(ctx_channels),
        .ctx_plane_elements(ctx_plane_elements), .candidate_ctx_ready(candidate_ctx_ready_v),
        .rq_upstream_fault(rq_upstream_fault), .owner_valid(owner_valid_v),
        .owner_producer(owner_producer_v), .owner_numeric_lease(owner_numeric_lease_v),
        .owner_job(owner_job_v), .owner_command_tag(owner_command_tag_v),
        .owner_reference_bundle(owner_reference_bundle_v),
        .owner_reference_available(owner_reference_available_v),
        .owner_reference_valid(owner_reference_valid_v),
        .published_ctx_valid(published_ctx_valid_v),
        .published_ctx_producer(published_ctx_producer_v),
        .published_context_tag(published_context_tag_v),
        .published_destination_lease_tag(published_destination_lease_tag_v),
        .published_channels(published_channels_v),
        .published_plane_elements(published_plane_elements_v),
        .rq_credits_used(rq_credits_used_v), .rq_empty(rq_empty_v), .rq_fault(rq_fault_v),
        .rq_coherence_fault(rq_coherence_fault_v),
        .rq_diagnostic_valid(rq_diagnostic_valid_v), .rq_diagnostic_code(rq_diagnostic_code_v),
        .rq_diagnostic_transaction_tag(rq_diag_txn_v), .rq_diagnostic_context_tag(rq_diag_ctx_v),
        .rq_diagnostic_source_tag(rq_diag_src_v), .rq_diagnostic_lane_error(rq_diag_lane_v),
        .conv_rq_req_valid(conv_rq_req_valid), .conv_rq_req_ready(conv_rq_req_ready_v),
        .conv_rq_candidate_req_ready(conv_rq_candidate_req_ready_v),
        .conv_rq_req_kind(conv_rq_req_kind),
        .conv_rq_req_transaction_tag(conv_rq_req_transaction_tag),
        .conv_rq_req_source_tag(conv_rq_req_source_tag),
        .conv_rq_req_lane_mask(conv_rq_req_lane_mask),
        .conv_rq_req_pixel_index(conv_rq_req_pixel_index),
        .conv_rq_req_channel_base(conv_rq_req_channel_base),
        .conv_rq_req_acc(conv_rq_req_acc),
        .conv_rq_req_multiplier(conv_rq_req_multiplier),
        .conv_rq_req_shift(conv_rq_req_shift), .conv_rq_req_relu(conv_rq_req_relu),
        .conv_rq_req_source_error(conv_rq_req_source_error),
        .conv_rq_candidate_rsp_valid(conv_rq_candidate_rsp_valid_v),
        .conv_rq_rsp_valid(conv_rq_rsp_valid_v), .conv_rq_rsp_ready(conv_rq_rsp_ready),
        .conv_rq_rsp_metadata(conv_rq_rsp_metadata_v), .conv_rq_rsp_payload(conv_rq_rsp_payload_v),
        .conv_rq_rsp_error(conv_rq_rsp_error_v),
        .add_rq_req_valid(1'b0), .add_rq_req_ready(add_rq_req_ready_v),
        .add_rq_candidate_req_ready(add_rq_candidate_req_ready_v),
        .add_rq_req_kind(2'd0), .add_rq_req_transaction_tag(32'd0),
        .add_rq_req_source_tag(32'd0), .add_rq_req_lane_mask(12'd0),
        .add_rq_req_pixel_index(16'd0), .add_rq_req_channel_base(8'd0),
        .add_rq_req_acc(384'd0), .add_rq_req_multiplier(288'd0),
        .add_rq_req_shift(72'd0), .add_rq_req_relu(12'd0),
        .add_rq_req_source_error(12'd0), .add_rq_candidate_rsp_valid(),
        .add_rq_rsp_valid(), .add_rq_rsp_ready(1'b1), .add_rq_rsp_metadata(),
        .add_rq_rsp_payload(), .add_rq_rsp_error(),
        .lif_rq_req_valid(1'b0), .lif_rq_req_ready(lif_rq_req_ready_v),
        .lif_rq_candidate_req_ready(lif_rq_candidate_req_ready_v),
        .lif_rq_req_kind(2'd0), .lif_rq_req_transaction_tag(32'd0),
        .lif_rq_req_source_tag(32'd0), .lif_rq_req_lane_mask(12'd0),
        .lif_rq_req_pixel_index(16'd0), .lif_rq_req_channel_base(8'd0),
        .lif_rq_req_acc(384'd0), .lif_rq_req_multiplier(288'd0),
        .lif_rq_req_shift(72'd0), .lif_rq_req_relu(12'd0),
        .lif_rq_req_source_error(12'd0), .lif_rq_candidate_rsp_valid(),
        .lif_rq_rsp_valid(), .lif_rq_rsp_ready(1'b1), .lif_rq_rsp_metadata(),
        .lif_rq_rsp_payload(), .lif_rq_rsp_error(),
        .owner_obs_W(owner_obs_W_v), .owner_obs_O(owner_obs_O_v),
        .owner_obs_local_sticky(owner_obs_local_sticky_v),
        .owner_obs_current_code(owner_obs_current_code_v),
        .owner_obs_record_origin(owner_obs_record_origin_v),
        .owner_obs_record_available(owner_obs_record_available_v),
        .owner_obs_transaction_tag(owner_obs_txn_v), .owner_obs_context_tag(owner_obs_ctx_v),
        .owner_obs_source_tag(owner_obs_src_v), .owner_obs_destination_tag(owner_obs_dst_v),
        .owner_obs_lane_error(owner_obs_lane_v),
        .owner_obs_reference_valid(owner_obs_ref_valid_v),
        .owner_obs_reference_available(owner_obs_ref_avail_v),
        .owner_obs_reference_bundle(owner_obs_ref_bundle_v),
        .rq_obs_W(rq_obs_W_v), .rq_obs_O(rq_obs_O_v), .rq_obs_local_sticky(rq_obs_sticky_v),
        .rq_obs_current_code(rq_obs_code_v), .rq_obs_record_origin(rq_obs_origin_v),
        .rq_obs_record_available(rq_obs_avail_v), .rq_obs_transaction_tag(rq_obs_txn_v),
        .rq_obs_context_tag(rq_obs_ctx_v), .rq_obs_source_tag(rq_obs_src_v),
        .rq_obs_destination_tag(rq_obs_dst_v), .rq_obs_lane_error(rq_obs_lane_v),
        .rq_obs_reference_valid(rq_obs_ref_valid_v),
        .rq_obs_reference_available(rq_obs_ref_avail_v),
        .rq_obs_reference_bundle(rq_obs_ref_bundle_v),
        .owner_resolved_reference_valid(1'b0), .owner_resolved_reference_available(7'd0),
        .owner_resolved_reference_bundle(512'd0),
        .rq_resolved_reference_valid(1'b0), .rq_resolved_reference_available(7'd0),
        .rq_resolved_reference_bundle(512'd0),
        .owner_obs_command_record_valid(owner_obs_command_record_valid_v),
        .owner_obs_command_op(owner_obs_command_op_v),
        .owner_obs_command_producer(owner_obs_command_producer_v),
        .owner_obs_command_numeric_lease(owner_obs_command_numeric_lease_v),
        .owner_obs_command_job(owner_obs_command_job_v),
        .owner_obs_command_tag(owner_obs_command_tag_v),
        .owner_obs_command_registry_valid(owner_obs_command_registry_valid_v),
        .owner_obs_command_quiescent(owner_obs_command_quiescent_v),
        .owner_obs_command_reference_bundle(owner_obs_command_reference_bundle_v),
        .owner_obs_command_reference_available(owner_obs_command_reference_available_v),
        .owner_obs_command_reference_valid(owner_obs_command_reference_valid_v),
        .published_mac_context_valid(published_mac_context_valid_v));

    // DUT-vs-DUT comparison every cycle (P10 variant equivalence, D1 / VM-03)
    reg cmp_en = 1'b1;
    always @(posedge clk) begin
        if (rst_n && cmp_en) begin
            checks = checks + 1;
            if (mac_ctx_ready !== mac_ctx_ready_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH mac_ctx_ready ref=%h var=%h (t=%0t)", mac_ctx_ready, mac_ctx_ready_v, $time); end
            checks = checks + 1;
            if (mac_in_ready !== mac_in_ready_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH mac_in_ready ref=%h var=%h (t=%0t)", mac_in_ready, mac_in_ready_v, $time); end
            checks = checks + 1;
            if (mac_out_valid !== mac_out_valid_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH mac_out_valid ref=%h var=%h (t=%0t)", mac_out_valid, mac_out_valid_v, $time); end
            checks = checks + 1;
            if (mac_out_acc !== mac_out_acc_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH mac_out_acc ref=%h var=%h (t=%0t)", mac_out_acc, mac_out_acc_v, $time); end
            checks = checks + 1;
            if (mac_out_error !== mac_out_error_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH mac_out_error ref=%h var=%h (t=%0t)", mac_out_error, mac_out_error_v, $time); end
            checks = checks + 1;
            if (mac_out_lane_tag !== mac_out_lane_tag_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH mac_out_lane_tag ref=%h var=%h (t=%0t)", mac_out_lane_tag, mac_out_lane_tag_v, $time); end
            checks = checks + 1;
            if (mac_out_tag !== mac_out_tag_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH mac_out_tag ref=%h var=%h (t=%0t)", mac_out_tag, mac_out_tag_v, $time); end
            checks = checks + 1;
            if (mac_busy !== mac_busy_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH mac_busy ref=%h var=%h (t=%0t)", mac_busy, mac_busy_v, $time); end
            checks = checks + 1;
            if (mac_coherence_fault !== mac_coherence_fault_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH mac_coherence_fault ref=%h var=%h (t=%0t)", mac_coherence_fault, mac_coherence_fault_v, $time); end
            checks = checks + 1;
            if (candidate_mac_ctx_ready !== candidate_mac_ctx_ready_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH candidate_mac_ctx_ready ref=%h var=%h (t=%0t)", candidate_mac_ctx_ready, candidate_mac_ctx_ready_v, $time); end
            checks = checks + 1;
            if (candidate_mac_in_ready !== candidate_mac_in_ready_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH candidate_mac_in_ready ref=%h var=%h (t=%0t)", candidate_mac_in_ready, candidate_mac_in_ready_v, $time); end
            checks = checks + 1;
            if (candidate_mac_out_valid !== candidate_mac_out_valid_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH candidate_mac_out_valid ref=%h var=%h (t=%0t)", candidate_mac_out_valid, candidate_mac_out_valid_v, $time); end
            checks = checks + 1;
            if (owner_cmd_ready !== owner_cmd_ready_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_cmd_ready ref=%h var=%h (t=%0t)", owner_cmd_ready, owner_cmd_ready_v, $time); end
            checks = checks + 1;
            if (owner_valid !== owner_valid_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_valid ref=%h var=%h (t=%0t)", owner_valid, owner_valid_v, $time); end
            checks = checks + 1;
            if (owner_producer !== owner_producer_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_producer ref=%h var=%h (t=%0t)", owner_producer, owner_producer_v, $time); end
            checks = checks + 1;
            if (owner_numeric_lease !== owner_numeric_lease_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_numeric_lease ref=%h var=%h (t=%0t)", owner_numeric_lease, owner_numeric_lease_v, $time); end
            checks = checks + 1;
            if (owner_job !== owner_job_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_job ref=%h var=%h (t=%0t)", owner_job, owner_job_v, $time); end
            checks = checks + 1;
            if (owner_command_tag !== owner_command_tag_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_command_tag ref=%h var=%h (t=%0t)", owner_command_tag, owner_command_tag_v, $time); end
            checks = checks + 1;
            if (owner_reference_bundle !== owner_reference_bundle_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_reference_bundle ref=%h var=%h (t=%0t)", owner_reference_bundle, owner_reference_bundle_v, $time); end
            checks = checks + 1;
            if (owner_reference_available !== owner_reference_available_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_reference_available ref=%h var=%h (t=%0t)", owner_reference_available, owner_reference_available_v, $time); end
            checks = checks + 1;
            if (owner_reference_valid !== owner_reference_valid_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_reference_valid ref=%h var=%h (t=%0t)", owner_reference_valid, owner_reference_valid_v, $time); end
            checks = checks + 1;
            if (published_ctx_valid !== published_ctx_valid_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH published_ctx_valid ref=%h var=%h (t=%0t)", published_ctx_valid, published_ctx_valid_v, $time); end
            checks = checks + 1;
            if (published_ctx_producer !== published_ctx_producer_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH published_ctx_producer ref=%h var=%h (t=%0t)", published_ctx_producer, published_ctx_producer_v, $time); end
            checks = checks + 1;
            if (published_context_tag !== published_context_tag_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH published_context_tag ref=%h var=%h (t=%0t)", published_context_tag, published_context_tag_v, $time); end
            checks = checks + 1;
            if (published_destination_lease_tag !== published_destination_lease_tag_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH published_destination_lease_tag ref=%h var=%h (t=%0t)", published_destination_lease_tag, published_destination_lease_tag_v, $time); end
            checks = checks + 1;
            if (published_channels !== published_channels_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH published_channels ref=%h var=%h (t=%0t)", published_channels, published_channels_v, $time); end
            checks = checks + 1;
            if (published_plane_elements !== published_plane_elements_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH published_plane_elements ref=%h var=%h (t=%0t)", published_plane_elements, published_plane_elements_v, $time); end
            checks = checks + 1;
            if (rq_credits_used !== rq_credits_used_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_credits_used ref=%h var=%h (t=%0t)", rq_credits_used, rq_credits_used_v, $time); end
            checks = checks + 1;
            if (rq_empty !== rq_empty_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_empty ref=%h var=%h (t=%0t)", rq_empty, rq_empty_v, $time); end
            checks = checks + 1;
            if (rq_fault !== rq_fault_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_fault ref=%h var=%h (t=%0t)", rq_fault, rq_fault_v, $time); end
            checks = checks + 1;
            if (rq_coherence_fault !== rq_coherence_fault_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_coherence_fault ref=%h var=%h (t=%0t)", rq_coherence_fault, rq_coherence_fault_v, $time); end
            checks = checks + 1;
            if (rq_diagnostic_valid !== rq_diagnostic_valid_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_diagnostic_valid ref=%h var=%h (t=%0t)", rq_diagnostic_valid, rq_diagnostic_valid_v, $time); end
            checks = checks + 1;
            if (rq_diagnostic_code !== rq_diagnostic_code_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_diagnostic_code ref=%h var=%h (t=%0t)", rq_diagnostic_code, rq_diagnostic_code_v, $time); end
            checks = checks + 1;
            if (rq_diag_txn !== rq_diag_txn_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_diag_txn ref=%h var=%h (t=%0t)", rq_diag_txn, rq_diag_txn_v, $time); end
            checks = checks + 1;
            if (rq_diag_ctx !== rq_diag_ctx_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_diag_ctx ref=%h var=%h (t=%0t)", rq_diag_ctx, rq_diag_ctx_v, $time); end
            checks = checks + 1;
            if (rq_diag_src !== rq_diag_src_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_diag_src ref=%h var=%h (t=%0t)", rq_diag_src, rq_diag_src_v, $time); end
            checks = checks + 1;
            if (rq_diag_lane !== rq_diag_lane_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_diag_lane ref=%h var=%h (t=%0t)", rq_diag_lane, rq_diag_lane_v, $time); end
            checks = checks + 1;
            if (conv_rq_req_ready !== conv_rq_req_ready_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH conv_rq_req_ready ref=%h var=%h (t=%0t)", conv_rq_req_ready, conv_rq_req_ready_v, $time); end
            checks = checks + 1;
            if (conv_rq_candidate_req_ready !== conv_rq_candidate_req_ready_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH conv_rq_candidate_req_ready ref=%h var=%h (t=%0t)", conv_rq_candidate_req_ready, conv_rq_candidate_req_ready_v, $time); end
            checks = checks + 1;
            if (conv_rq_candidate_rsp_valid !== conv_rq_candidate_rsp_valid_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH conv_rq_candidate_rsp_valid ref=%h var=%h (t=%0t)", conv_rq_candidate_rsp_valid, conv_rq_candidate_rsp_valid_v, $time); end
            checks = checks + 1;
            if (conv_rq_rsp_valid !== conv_rq_rsp_valid_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH conv_rq_rsp_valid ref=%h var=%h (t=%0t)", conv_rq_rsp_valid, conv_rq_rsp_valid_v, $time); end
            checks = checks + 1;
            if (conv_rq_rsp_metadata !== conv_rq_rsp_metadata_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH conv_rq_rsp_metadata ref=%h var=%h (t=%0t)", conv_rq_rsp_metadata, conv_rq_rsp_metadata_v, $time); end
            checks = checks + 1;
            if (conv_rq_rsp_payload !== conv_rq_rsp_payload_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH conv_rq_rsp_payload ref=%h var=%h (t=%0t)", conv_rq_rsp_payload, conv_rq_rsp_payload_v, $time); end
            checks = checks + 1;
            if (conv_rq_rsp_error !== conv_rq_rsp_error_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH conv_rq_rsp_error ref=%h var=%h (t=%0t)", conv_rq_rsp_error, conv_rq_rsp_error_v, $time); end
            checks = checks + 1;
            if (add_rq_req_ready !== add_rq_req_ready_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH add_rq_req_ready ref=%h var=%h (t=%0t)", add_rq_req_ready, add_rq_req_ready_v, $time); end
            checks = checks + 1;
            if (add_rq_candidate_req_ready !== add_rq_candidate_req_ready_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH add_rq_candidate_req_ready ref=%h var=%h (t=%0t)", add_rq_candidate_req_ready, add_rq_candidate_req_ready_v, $time); end
            checks = checks + 1;
            if (lif_rq_req_ready !== lif_rq_req_ready_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH lif_rq_req_ready ref=%h var=%h (t=%0t)", lif_rq_req_ready, lif_rq_req_ready_v, $time); end
            checks = checks + 1;
            if (lif_rq_candidate_req_ready !== lif_rq_candidate_req_ready_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH lif_rq_candidate_req_ready ref=%h var=%h (t=%0t)", lif_rq_candidate_req_ready, lif_rq_candidate_req_ready_v, $time); end
            checks = checks + 1;
            if (owner_obs_W !== owner_obs_W_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_W ref=%h var=%h (t=%0t)", owner_obs_W, owner_obs_W_v, $time); end
            checks = checks + 1;
            if (owner_obs_O !== owner_obs_O_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_O ref=%h var=%h (t=%0t)", owner_obs_O, owner_obs_O_v, $time); end
            checks = checks + 1;
            if (owner_obs_local_sticky !== owner_obs_local_sticky_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_local_sticky ref=%h var=%h (t=%0t)", owner_obs_local_sticky, owner_obs_local_sticky_v, $time); end
            checks = checks + 1;
            if (owner_obs_current_code !== owner_obs_current_code_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_current_code ref=%h var=%h (t=%0t)", owner_obs_current_code, owner_obs_current_code_v, $time); end
            checks = checks + 1;
            if (owner_obs_record_origin !== owner_obs_record_origin_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_record_origin ref=%h var=%h (t=%0t)", owner_obs_record_origin, owner_obs_record_origin_v, $time); end
            checks = checks + 1;
            if (owner_obs_record_available !== owner_obs_record_available_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_record_available ref=%h var=%h (t=%0t)", owner_obs_record_available, owner_obs_record_available_v, $time); end
            checks = checks + 1;
            if (owner_obs_txn !== owner_obs_txn_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_txn ref=%h var=%h (t=%0t)", owner_obs_txn, owner_obs_txn_v, $time); end
            checks = checks + 1;
            if (owner_obs_ctx !== owner_obs_ctx_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_ctx ref=%h var=%h (t=%0t)", owner_obs_ctx, owner_obs_ctx_v, $time); end
            checks = checks + 1;
            if (owner_obs_src !== owner_obs_src_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_src ref=%h var=%h (t=%0t)", owner_obs_src, owner_obs_src_v, $time); end
            checks = checks + 1;
            if (owner_obs_dst !== owner_obs_dst_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_dst ref=%h var=%h (t=%0t)", owner_obs_dst, owner_obs_dst_v, $time); end
            checks = checks + 1;
            if (owner_obs_lane !== owner_obs_lane_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_lane ref=%h var=%h (t=%0t)", owner_obs_lane, owner_obs_lane_v, $time); end
            checks = checks + 1;
            if (owner_obs_ref_valid !== owner_obs_ref_valid_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_ref_valid ref=%h var=%h (t=%0t)", owner_obs_ref_valid, owner_obs_ref_valid_v, $time); end
            checks = checks + 1;
            if (owner_obs_ref_avail !== owner_obs_ref_avail_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_ref_avail ref=%h var=%h (t=%0t)", owner_obs_ref_avail, owner_obs_ref_avail_v, $time); end
            checks = checks + 1;
            if (owner_obs_ref_bundle !== owner_obs_ref_bundle_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_ref_bundle ref=%h var=%h (t=%0t)", owner_obs_ref_bundle, owner_obs_ref_bundle_v, $time); end
            checks = checks + 1;
            if (rq_obs_W !== rq_obs_W_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_obs_W ref=%h var=%h (t=%0t)", rq_obs_W, rq_obs_W_v, $time); end
            checks = checks + 1;
            if (rq_obs_O !== rq_obs_O_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_obs_O ref=%h var=%h (t=%0t)", rq_obs_O, rq_obs_O_v, $time); end
            checks = checks + 1;
            if (rq_obs_sticky !== rq_obs_sticky_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_obs_sticky ref=%h var=%h (t=%0t)", rq_obs_sticky, rq_obs_sticky_v, $time); end
            checks = checks + 1;
            if (rq_obs_code !== rq_obs_code_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_obs_code ref=%h var=%h (t=%0t)", rq_obs_code, rq_obs_code_v, $time); end
            checks = checks + 1;
            if (rq_obs_origin !== rq_obs_origin_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_obs_origin ref=%h var=%h (t=%0t)", rq_obs_origin, rq_obs_origin_v, $time); end
            checks = checks + 1;
            if (rq_obs_avail !== rq_obs_avail_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_obs_avail ref=%h var=%h (t=%0t)", rq_obs_avail, rq_obs_avail_v, $time); end
            checks = checks + 1;
            if (rq_obs_txn !== rq_obs_txn_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_obs_txn ref=%h var=%h (t=%0t)", rq_obs_txn, rq_obs_txn_v, $time); end
            checks = checks + 1;
            if (rq_obs_ctx !== rq_obs_ctx_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_obs_ctx ref=%h var=%h (t=%0t)", rq_obs_ctx, rq_obs_ctx_v, $time); end
            checks = checks + 1;
            if (rq_obs_src !== rq_obs_src_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_obs_src ref=%h var=%h (t=%0t)", rq_obs_src, rq_obs_src_v, $time); end
            checks = checks + 1;
            if (rq_obs_dst !== rq_obs_dst_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_obs_dst ref=%h var=%h (t=%0t)", rq_obs_dst, rq_obs_dst_v, $time); end
            checks = checks + 1;
            if (rq_obs_lane !== rq_obs_lane_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_obs_lane ref=%h var=%h (t=%0t)", rq_obs_lane, rq_obs_lane_v, $time); end
            checks = checks + 1;
            if (rq_obs_ref_valid !== rq_obs_ref_valid_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_obs_ref_valid ref=%h var=%h (t=%0t)", rq_obs_ref_valid, rq_obs_ref_valid_v, $time); end
            checks = checks + 1;
            if (rq_obs_ref_avail !== rq_obs_ref_avail_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_obs_ref_avail ref=%h var=%h (t=%0t)", rq_obs_ref_avail, rq_obs_ref_avail_v, $time); end
            checks = checks + 1;
            if (rq_obs_ref_bundle !== rq_obs_ref_bundle_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH rq_obs_ref_bundle ref=%h var=%h (t=%0t)", rq_obs_ref_bundle, rq_obs_ref_bundle_v, $time); end
            checks = checks + 1;
            if (owner_obs_command_record_valid !== owner_obs_command_record_valid_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_command_record_valid ref=%h var=%h (t=%0t)", owner_obs_command_record_valid, owner_obs_command_record_valid_v, $time); end
            checks = checks + 1;
            if (owner_obs_command_op !== owner_obs_command_op_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_command_op ref=%h var=%h (t=%0t)", owner_obs_command_op, owner_obs_command_op_v, $time); end
            checks = checks + 1;
            if (owner_obs_command_producer !== owner_obs_command_producer_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_command_producer ref=%h var=%h (t=%0t)", owner_obs_command_producer, owner_obs_command_producer_v, $time); end
            checks = checks + 1;
            if (owner_obs_command_numeric_lease !== owner_obs_command_numeric_lease_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_command_numeric_lease ref=%h var=%h (t=%0t)", owner_obs_command_numeric_lease, owner_obs_command_numeric_lease_v, $time); end
            checks = checks + 1;
            if (owner_obs_command_job !== owner_obs_command_job_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_command_job ref=%h var=%h (t=%0t)", owner_obs_command_job, owner_obs_command_job_v, $time); end
            checks = checks + 1;
            if (owner_obs_command_tag !== owner_obs_command_tag_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_command_tag ref=%h var=%h (t=%0t)", owner_obs_command_tag, owner_obs_command_tag_v, $time); end
            checks = checks + 1;
            if (owner_obs_command_registry_valid !== owner_obs_command_registry_valid_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_command_registry_valid ref=%h var=%h (t=%0t)", owner_obs_command_registry_valid, owner_obs_command_registry_valid_v, $time); end
            checks = checks + 1;
            if (owner_obs_command_quiescent !== owner_obs_command_quiescent_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_command_quiescent ref=%h var=%h (t=%0t)", owner_obs_command_quiescent, owner_obs_command_quiescent_v, $time); end
            checks = checks + 1;
            if (owner_obs_command_reference_bundle !== owner_obs_command_reference_bundle_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_command_reference_bundle ref=%h var=%h (t=%0t)", owner_obs_command_reference_bundle, owner_obs_command_reference_bundle_v, $time); end
            checks = checks + 1;
            if (owner_obs_command_reference_available !== owner_obs_command_reference_available_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_command_reference_available ref=%h var=%h (t=%0t)", owner_obs_command_reference_available, owner_obs_command_reference_available_v, $time); end
            checks = checks + 1;
            if (owner_obs_command_reference_valid !== owner_obs_command_reference_valid_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH owner_obs_command_reference_valid ref=%h var=%h (t=%0t)", owner_obs_command_reference_valid, owner_obs_command_reference_valid_v, $time); end
            checks = checks + 1;
            if (published_mac_context_valid !== published_mac_context_valid_v) begin errors = errors + 1; $display("TB_P10_SND_EQ: MISMATCH published_mac_context_valid ref=%h var=%h (t=%0t)", published_mac_context_valid, published_mac_context_valid_v, $time); end
        end
    end


    function integer dot_ref(input [127: 0] a, input [127: 0] b);
        integer t, q;
        begin
            t = 0;
            for (q = 0; q < 16; q = q + 1)
                t = t + $signed(a[q*8 +:  8]) * $signed(b[q*8 +:  8]);
            dot_ref = t;
        end
    endfunction

    task set_cmd(input [1: 0] op, input [1: 0] prod, input [31: 0] tag);
        begin
            owner_cmd_op = op; owner_cmd_producer = prod;
            owner_cmd_numeric_lease = 64'hA5A5_5A5A_1234_5678; owner_cmd_job = test_job;
            owner_cmd_tag = tag; owner_cmd_registry_valid = 1'b1;
            owner_cmd_quiescent = 1'b1; owner_cmd_reference_valid = 1'b1;
            owner_cmd_reference_available = (prod == 2'd1) ? 7'h5f :  7'h57;
            owner_cmd_reference_bundle = 512'd0;
            owner_cmd_reference_bundle[159: 96] = test_job;
            owner_cmd_reference_bundle[95: 0] = 32'hDEADBEEF;
        end
    endtask

    task reset_dut;
        begin
            @(negedge clk); rst_n = 0; guard_failed = 0; guard_kill = 0;
            owner_cmd_valid = 0; mac_ctx_valid = 0; mac_in_valid = 0; ctx_valid = 0;
            conv_rq_req_valid = 0; mac_out_ready = 1; conv_rq_rsp_ready = 1;
            conv_join_drained = 1; add_join_drained = 1; lif_join_drained = 1;
            repeat (2) @(posedge clk); @(negedge clk); rst_n = 1; repeat (2) @(posedge clk);
        end
    endtask

    task acquire(input [1: 0] prod, input [31: 0] tag);
        begin
            set_cmd(2'd0, prod, tag);
            @(negedge clk); owner_cmd_valid = 1;
            @(posedge clk); // arm
            @(posedge clk); // ack
            @(negedge clk); owner_cmd_valid = 0;
            @(posedge clk);
        end
    endtask

    initial begin
        reset_dut();
        // ACQUIRE for CONV
        acquire(2'd0, 32'hA001);
        checks = checks + 1;
        if (owner_valid !== 1 || owner_producer !== 2'd0 ||
            owner_numeric_lease !== 64'hA5A5_5A5A_1234_5678 || owner_job !== test_job ||
            owner_command_tag !== 32'hA001) begin
            errors = errors + 1;
            $display("TB_P10_SND_EQ:  MISMATCH acquire valid=%0d prod=%0d job=%h tag=%h",
                owner_valid, owner_producer, owner_job, owner_command_tag);
        end
        // publish RQ context for CONV
        @(negedge clk); ctx_valid = 1; ctx_producer = 2'd0;
        ctx_context_tag = 32'hC0; ctx_destination_lease_tag = 32'hD0;
        ctx_channels = 8'd32; ctx_plane_elements = 16'd960;
        @(posedge clk); while (!ctx_ready) @(posedge clk);
        @(negedge clk); ctx_valid = 0; @(posedge clk);
        checks = checks + 1;
        if (published_ctx_valid !== 1 || published_context_tag !== 32'hC0 ||
            published_channels !== 8'd32) begin
            errors = errors + 1;
            $display("TB_P10_SND_EQ:  MISMATCH published ctx valid=%0d tag=%h ch=%0d",
                published_ctx_valid, published_context_tag, published_channels);
        end
        // MAC pass-through:  context + two blocks
        for (l = 0; l < 12; l = l + 1) mac_ctx_bias[l*32 +:  32] = $random;
        @(negedge clk); mac_ctx_valid = 1;
        @(posedge clk); while (!mac_ctx_ready) @(posedge clk);
        @(negedge clk); mac_ctx_valid = 0; repeat (2) @(posedge clk);
        act = 0; wgt = 0;
        for (l = 0; l < 12; l = l + 1) begin
            for (i = 0; i < 16; i = i + 1) begin
                act[l*128 + i*8 +:  8] = $random;
                wgt[l*128 + i*8 +:  8] = $random;
            end
            e_acc[l] = mac_ctx_bias[l*32 +:  32] + dot_ref(act[l*128 +:  128], wgt[l*128 +:  128]);
        end
        @(negedge clk); mac_in_valid = 1; mac_in_activation = act; mac_in_weight = wgt;
        mac_in_first = 1; mac_in_last = 0; mac_in_tag = 32'hA0;
        @(posedge clk); while (!mac_in_ready) @(posedge clk);
        @(negedge clk); mac_in_valid = 0;
        act = 0; wgt = 0;
        for (l = 0; l < 12; l = l + 1) begin
            for (i = 0; i < 16; i = i + 1) begin
                act[l*128 + i*8 +:  8] = $random;
                wgt[l*128 + i*8 +:  8] = $random;
            end
            e_acc[l] = e_acc[l] + dot_ref(act[l*128 +:  128], wgt[l*128 +:  128]);
        end
        @(negedge clk); mac_in_valid = 1; mac_in_activation = act; mac_in_weight = wgt;
        mac_in_first = 0; mac_in_last = 1; mac_in_tag = 32'hA0;
        @(posedge clk); while (!mac_in_ready) @(posedge clk);
        @(negedge clk); mac_in_valid = 0;
        while (!mac_out_valid) @(posedge clk);
        @(negedge clk);
        checks = checks + 1;
        for (l = 0; l < 12; l = l + 1) begin
            if (mac_out_acc[l*32 +:  32] !== e_acc[l]) begin errors = errors + 1;
                $display("TB_P10_SND_EQ:  MISMATCH mac lane=%0d acc=%0d exp=%0d", l, mac_out_acc[l*32 +:  32], e_acc[l]); end
        end
        @(posedge clk);
        // wait for the domain to drain before RELEASE
        while (mac_busy || rq_credits_used != 0) @(posedge clk);
        // RELEASE
        set_cmd(2'd1, 2'd0, 32'hE001);
        @(negedge clk); owner_cmd_valid = 1;
        @(posedge clk); @(posedge clk);
        @(negedge clk); owner_cmd_valid = 0; @(posedge clk);
        checks = checks + 1;
        if (owner_valid !== 0) begin errors = errors + 1;
            $display("TB_P10_SND_EQ:  MISMATCH release owner_valid=%0d", owner_valid); end
        // error while ARMED:  arm then deassert valid before ack
        reset_dut();
        set_cmd(2'd0, 2'd0, 32'hB001);
        @(negedge clk); owner_cmd_valid = 1;
        @(posedge clk); // arm
        @(negedge clk); owner_cmd_valid = 0;
        @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (!owner_obs_local_sticky || owner_valid) begin errors = errors + 1;
            $display("TB_P10_SND_EQ:  MISMATCH armed drop sticky=%0d valid=%0d",
                owner_obs_local_sticky, owner_valid); end
        checks = checks + 1;
        if (owner_cmd_ready !== 0) begin errors = errors + 1;
            $display("TB_P10_SND_EQ:  MISMATCH ready after fault"); end
        // ACQUIRE while already owned
        reset_dut();
        acquire(2'd0, 32'hA002);
        @(negedge clk); set_cmd(2'd0, 2'd0, 32'hA003); owner_cmd_valid = 1;
        #1;
        checks = checks + 1;
        if (!owner_obs_W) begin errors = errors + 1;
            $display("TB_P10_SND_EQ:  MISMATCH acquire while owned"); end
        @(negedge clk); owner_cmd_valid = 0;
        // wrong MAC context for ADD owner
        reset_dut();
        acquire(2'd1, 32'hD001);
        @(negedge clk); mac_ctx_valid = 1;
        #1;
        checks = checks + 1;
        if (!owner_obs_W) begin errors = errors + 1;
            $display("TB_P10_SND_EQ:  MISMATCH wrong mac ctx producer"); end
        @(negedge clk); mac_ctx_valid = 0;
        // guard F freezes semantic work but keeps owner valid
        reset_dut();
        acquire(2'd0, 32'hA004);
        guard_failed = 1;
        @(negedge clk); mac_ctx_valid = 1; #1;
        checks = checks + 1;
        if (mac_ctx_ready !== 0 || owner_cmd_ready !== 0 || owner_valid !== 1) begin errors = errors + 1;
            $display("TB_P10_SND_EQ:  MISMATCH guardF ctxr=%0d cmdr=%0d own=%0d",
                mac_ctx_ready, owner_cmd_ready, owner_valid); end
        @(negedge clk); mac_ctx_valid = 0; guard_failed = 0;
        @(posedge clk);
        if (errors == 0) $display("TB_P10_SND_EQ:  PASS checks=%0d errors=0", checks);
        else $display("TB_P10_SND_EQ:  FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #20000000; $display("TB_P10_SND_EQ:  FAIL watchdog"); $fatal(1); end
endmodule
