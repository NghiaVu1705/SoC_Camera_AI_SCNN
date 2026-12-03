`timescale 1ns/1ps
// P6-01b (VC-01b): Full self-checking testbench for eits_conv_tile_controller (canonical)
// and eits_p10_conv_tile_controller (P10 variant) using real records from gen_p10_records.py:
//   - Covers all 18 FSM phases (IDLE=0 .. DONE=17)
//   - Covers all 4 profiles (DENSE, DW, STEM, OCR) and all 4 models (coarse, helmet, plate, ocr),
//     including both quant (format=0) and non-quant (format=1) commands
//   - Exercises RQ credit backpressure up to RQ == 7 (never > 7)
//   - Verifies cycle-by-cycle lockstep equivalence between canonical and P10 RTL + fault/kill check.
module tb_p10_conv_tile_controller_full;
    localparam integer NUM_CMDS = 8;
    reg clk = 1'b0;
    always #5 clk = ~clk;

    integer checks = 0;
    integer errors = 0;
    integer max_rq_seen = 0;
    reg [17:0] phases_dut_seen = 18'd0;
    reg [17:0] phases_var_seen = 18'd0;
    reg [3:0]  kinds_seen      = 4'd0;
    reg        nonquant_seen   = 1'b0;

    // ------------------------------------------------------------------ DUT & VAR I/O
    reg         rst_n = 1'b0;
    reg         guard_failed = 1'b0;
    reg         guard_kill = 1'b0;
    reg         cmd_valid = 1'b0;
    wire        cmd_ready, candidate_cmd_ready;
    wire        cmd_ready_v, candidate_cmd_ready_v;
    reg  [3311:0] cmd_config = 3312'd0;
    reg         cmd_registry_valid = 1'b1;

    reg         plan_valid = 1'b0;
    wire        plan_ready, candidate_plan_ready;
    wire        plan_ready_v, candidate_plan_ready_v;
    reg  [284:0] plan_record = 285'd0;
    reg         plan_certified = 1'b1;

    reg  [135:0] source_pool_status = 136'd0;
    reg  [142:0] weight_binding = 143'd0;
    reg  [532:0] output_binding = 533'd0;
    reg         weight_read_reserved = 1'b0;
    reg         output_fill_reserved = 1'b0;
    reg         numeric_command_registry_valid = 1'b1;
    reg         numeric_command_quiescent = 1'b1;

    wire        src_ctl_valid, src_ctl_valid_v;
    reg         src_ctl_ready = 1'b0, src_candidate_ctl_ready = 1'b0;
    wire [238:0] src_ctl_record, src_ctl_record_v;
    reg         src_ctl_rsp_valid = 1'b0, src_candidate_ctl_rsp_valid = 1'b0;
    wire        src_ctl_rsp_ready, src_ctl_rsp_ready_v;
    reg  [164:0] src_ctl_rsp_record = 165'd0;

    wire        src_dense_valid, src_dense_valid_v;
    reg         src_dense_ready = 1'b0, src_candidate_dense_ready = 1'b0;
    wire [205:0] src_dense_record, src_dense_record_v;
    reg         src_rsp_valid = 1'b0, src_candidate_rsp_valid = 1'b0;
    wire        src_rsp_ready, src_rsp_ready_v;
    reg  [1873:0] src_rsp_record = 1874'd0;

    wire        wt_rd_valid, wt_rd_valid_v;
    reg         wt_rd_ready = 1'b0, wt_candidate_rd_ready = 1'b0;
    wire [105:0] wt_rd_record, wt_rd_record_v;
    reg         wt_rsp_valid = 1'b0, wt_candidate_rsp_valid = 1'b0;
    wire        wt_rsp_ready, wt_rsp_ready_v;
    reg  [1645:0] wt_rsp_record = 1646'd0;

    wire        num_owner_cmd_valid, num_owner_cmd_valid_v;
    reg         num_owner_cmd_ready = 1'b1;
    wire [1:0]  num_owner_cmd_op, num_owner_cmd_op_v;
    wire [1:0]  num_owner_cmd_producer, num_owner_cmd_producer_v;
    wire [63:0] num_owner_cmd_numeric_lease, num_owner_cmd_numeric_lease_v;
    wire [63:0] num_owner_cmd_job, num_owner_cmd_job_v;
    wire [31:0] num_owner_cmd_tag, num_owner_cmd_tag_v;
    wire        num_owner_cmd_registry_valid, num_owner_cmd_registry_valid_v;
    wire        num_owner_cmd_quiescent, num_owner_cmd_quiescent_v;
    wire [511:0] num_owner_cmd_reference_bundle, num_owner_cmd_reference_bundle_v;
    wire [6:0]  num_owner_cmd_reference_available, num_owner_cmd_reference_available_v;
    wire        num_owner_cmd_reference_valid, num_owner_cmd_reference_valid_v;

    reg  [682:0] num_owner_status = 683'd0;
    reg  [90:0]  num_publication = 91'd0;
    reg         num_mac_fresh = 1'b0;
    reg  [2:0]  num_rq_credits = 3'd0;
    wire        conv_join_drained, conv_join_drained_v;

    wire        num_ctx_valid, num_ctx_valid_v;
    reg         num_ctx_ready = 1'b1, num_candidate_ctx_ready = 1'b1;
    wire [1:0]  num_ctx_producer, num_ctx_producer_v;
    wire [31:0] num_ctx_context_tag, num_ctx_context_tag_v;
    wire [31:0] num_ctx_destination_lease_tag, num_ctx_destination_lease_tag_v;
    wire [7:0]  num_ctx_channels, num_ctx_channels_v;
    wire [15:0] num_ctx_plane_elements, num_ctx_plane_elements_v;
    wire        num_rq_upstream_fault, num_rq_upstream_fault_v;

    wire        num_mac_ctx_valid, num_mac_ctx_valid_v;
    reg         num_mac_ctx_ready = 1'b1, num_candidate_mac_ctx_ready = 1'b1;
    wire [383:0] num_mac_ctx_bias, num_mac_ctx_bias_v;
    wire        num_mac_in_valid, num_mac_in_valid_v;
    reg         num_mac_in_ready = 1'b0, num_candidate_mac_in_ready = 1'b0;
    wire [1535:0] num_mac_in_activation, num_mac_in_activation_v;
    wire [1535:0] num_mac_in_weight, num_mac_in_weight_v;
    wire        num_mac_in_first, num_mac_in_first_v;
    wire        num_mac_in_last, num_mac_in_last_v;
    wire [31:0] num_mac_in_tag, num_mac_in_tag_v;

    reg         num_mac_out_valid = 1'b0, num_candidate_mac_out_valid = 1'b0;
    wire        num_mac_out_ready, num_mac_out_ready_v;
    reg  [383:0] num_mac_out_acc = 384'd0;
    reg  [11:0]  num_mac_out_error = 12'd0;
    reg  [383:0] num_mac_out_lane_tag = 384'd0;
    reg  [31:0]  num_mac_out_tag = 32'd0;
    reg         num_mac_busy = 1'b0;
    reg         num_mac_coherence_fault = 1'b0;

    wire        num_conv_rq_req_valid, num_conv_rq_req_valid_v;
    reg         num_conv_rq_req_ready = 1'b0, num_conv_rq_candidate_req_ready = 1'b0;
    wire [1:0]  num_conv_rq_req_kind, num_conv_rq_req_kind_v;
    wire [31:0] num_conv_rq_req_transaction_tag, num_conv_rq_req_transaction_tag_v;
    wire [31:0] num_conv_rq_req_source_tag, num_conv_rq_req_source_tag_v;
    wire [11:0] num_conv_rq_req_lane_mask, num_conv_rq_req_lane_mask_v;
    wire [15:0] num_conv_rq_req_pixel_index, num_conv_rq_req_pixel_index_v;
    wire [7:0]  num_conv_rq_req_channel_base, num_conv_rq_req_channel_base_v;
    wire [383:0] num_conv_rq_req_acc, num_conv_rq_req_acc_v;
    wire [287:0] num_conv_rq_req_multiplier, num_conv_rq_req_multiplier_v;
    wire [71:0]  num_conv_rq_req_shift, num_conv_rq_req_shift_v;
    wire [11:0]  num_conv_rq_req_relu, num_conv_rq_req_relu_v;
    wire [11:0]  num_conv_rq_req_source_error, num_conv_rq_req_source_error_v;

    reg         num_conv_rq_candidate_rsp_valid = 1'b0, num_conv_rq_rsp_valid = 1'b0;
    wire        num_conv_rq_rsp_ready, num_conv_rq_rsp_ready_v;
    reg  [189:0] num_conv_rq_rsp_metadata = 190'd0;
    reg  [383:0] num_conv_rq_rsp_payload = 384'd0;
    reg  [11:0]  num_conv_rq_rsp_error = 12'd0;

    wire        out_write_valid, out_write_valid_v;
    reg         out_write_ready = 1'b0, out_candidate_write_ready = 1'b0;
    wire [723:0] out_write_record, out_write_record_v;
    wire        weight_retire_valid, candidate_weight_retire_valid;
    wire        weight_retire_valid_v, candidate_weight_retire_valid_v;
    reg         weight_retire_ready = 1'b1;
    wire [287:0] weight_retire_record, weight_retire_record_v;
    wire        done_valid, candidate_done_valid;
    wire        done_valid_v, candidate_done_valid_v;
    reg         done_ready = 1'b1;
    wire [148:0] done_record, done_record_v;
    wire [3311:0] retained_command, retained_command_v;
    wire        obs_W, obs_O, obs_local_sticky;
    wire        obs_W_v, obs_O_v, obs_local_sticky_v;
    wire [7:0]  obs_current_code, obs_current_code_v;
    wire [1:0]  obs_record_origin, obs_record_origin_v;
    wire [4:0]  obs_record_available, obs_record_available_v;
    wire [31:0] obs_transaction_tag, obs_transaction_tag_v;
    wire [31:0] obs_context_tag, obs_context_tag_v;
    wire [31:0] obs_source_tag, obs_source_tag_v;
    wire [31:0] obs_destination_tag, obs_destination_tag_v;
    wire [11:0] obs_lane_error, obs_lane_error_v;
    reg         resolved_reference_valid = 1'b1;
    reg  [6:0]  resolved_reference_available = 7'h57;
    reg  [511:0] resolved_reference_bundle = 512'd0;
    wire        obs_reference_valid, obs_reference_valid_v;
    wire [6:0]  obs_reference_available, obs_reference_available_v;
    wire [511:0] obs_reference_bundle, obs_reference_bundle_v;
    wire        obs_command_valid, obs_command_valid_v;
    wire [3311:0] obs_command_config, obs_command_config_v;
    wire        obs_plan_valid, obs_plan_valid_v;
    wire [284:0] obs_plan_record, obs_plan_record_v;

    eits_conv_tile_controller u_dut (
        .clk(clk), .rst_n(rst_n), .guard_failed(guard_failed), .guard_kill(guard_kill),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .candidate_cmd_ready(candidate_cmd_ready),
        .cmd_config(cmd_config), .cmd_registry_valid(cmd_registry_valid),
        .plan_valid(plan_valid), .plan_ready(plan_ready), .candidate_plan_ready(candidate_plan_ready),
        .plan_record(plan_record), .plan_certified(plan_certified),
        .source_pool_status(source_pool_status), .weight_binding(weight_binding),
        .output_binding(output_binding), .weight_read_reserved(weight_read_reserved),
        .output_fill_reserved(output_fill_reserved),
        .numeric_command_registry_valid(numeric_command_registry_valid),
        .numeric_command_quiescent(numeric_command_quiescent),
        .src_ctl_valid(src_ctl_valid), .src_ctl_ready(src_ctl_ready),
        .src_candidate_ctl_ready(src_candidate_ctl_ready), .src_ctl_record(src_ctl_record),
        .src_ctl_rsp_valid(src_ctl_rsp_valid), .src_candidate_ctl_rsp_valid(src_candidate_ctl_rsp_valid),
        .src_ctl_rsp_ready(src_ctl_rsp_ready), .src_ctl_rsp_record(src_ctl_rsp_record),
        .src_dense_valid(src_dense_valid), .src_dense_ready(src_dense_ready),
        .src_candidate_dense_ready(src_candidate_dense_ready), .src_dense_record(src_dense_record),
        .src_rsp_valid(src_rsp_valid), .src_candidate_rsp_valid(src_candidate_rsp_valid),
        .src_rsp_ready(src_rsp_ready), .src_rsp_record(src_rsp_record),
        .wt_rd_valid(wt_rd_valid), .wt_rd_ready(wt_rd_ready),
        .wt_candidate_rd_ready(wt_candidate_rd_ready), .wt_rd_record(wt_rd_record),
        .wt_rsp_valid(wt_rsp_valid), .wt_candidate_rsp_valid(wt_candidate_rsp_valid),
        .wt_rsp_ready(wt_rsp_ready), .wt_rsp_record(wt_rsp_record),
        .num_owner_cmd_valid(num_owner_cmd_valid), .num_owner_cmd_ready(num_owner_cmd_ready),
        .num_owner_cmd_op(num_owner_cmd_op), .num_owner_cmd_producer(num_owner_cmd_producer),
        .num_owner_cmd_numeric_lease(num_owner_cmd_numeric_lease), .num_owner_cmd_job(num_owner_cmd_job),
        .num_owner_cmd_tag(num_owner_cmd_tag), .num_owner_cmd_registry_valid(num_owner_cmd_registry_valid),
        .num_owner_cmd_quiescent(num_owner_cmd_quiescent),
        .num_owner_cmd_reference_bundle(num_owner_cmd_reference_bundle),
        .num_owner_cmd_reference_available(num_owner_cmd_reference_available),
        .num_owner_cmd_reference_valid(num_owner_cmd_reference_valid),
        .num_owner_status(num_owner_status), .num_publication(num_publication),
        .num_mac_fresh(num_mac_fresh), .num_rq_credits(num_rq_credits),
        .conv_join_drained(conv_join_drained), .num_ctx_valid(num_ctx_valid),
        .num_ctx_ready(num_ctx_ready), .num_ctx_producer(num_ctx_producer),
        .num_ctx_context_tag(num_ctx_context_tag),
        .num_ctx_destination_lease_tag(num_ctx_destination_lease_tag),
        .num_ctx_channels(num_ctx_channels), .num_ctx_plane_elements(num_ctx_plane_elements),
        .num_candidate_ctx_ready(num_candidate_ctx_ready),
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
        .num_candidate_mac_ctx_ready(num_candidate_mac_ctx_ready),
        .num_candidate_mac_in_ready(num_candidate_mac_in_ready),
        .num_candidate_mac_out_valid(num_candidate_mac_out_valid),
        .num_conv_rq_req_valid(num_conv_rq_req_valid), .num_conv_rq_req_ready(num_conv_rq_req_ready),
        .num_conv_rq_candidate_req_ready(num_conv_rq_candidate_req_ready),
        .num_conv_rq_req_kind(num_conv_rq_req_kind),
        .num_conv_rq_req_transaction_tag(num_conv_rq_req_transaction_tag),
        .num_conv_rq_req_source_tag(num_conv_rq_req_source_tag),
        .num_conv_rq_req_lane_mask(num_conv_rq_req_lane_mask),
        .num_conv_rq_req_pixel_index(num_conv_rq_req_pixel_index),
        .num_conv_rq_req_channel_base(num_conv_rq_req_channel_base),
        .num_conv_rq_req_acc(num_conv_rq_req_acc), .num_conv_rq_req_multiplier(num_conv_rq_req_multiplier),
        .num_conv_rq_req_shift(num_conv_rq_req_shift), .num_conv_rq_req_relu(num_conv_rq_req_relu),
        .num_conv_rq_req_source_error(num_conv_rq_req_source_error),
        .num_conv_rq_candidate_rsp_valid(num_conv_rq_candidate_rsp_valid),
        .num_conv_rq_rsp_valid(num_conv_rq_rsp_valid), .num_conv_rq_rsp_ready(num_conv_rq_rsp_ready),
        .num_conv_rq_rsp_metadata(num_conv_rq_rsp_metadata),
        .num_conv_rq_rsp_payload(num_conv_rq_rsp_payload),
        .num_conv_rq_rsp_error(num_conv_rq_rsp_error),
        .out_write_valid(out_write_valid), .out_write_ready(out_write_ready),
        .out_candidate_write_ready(out_candidate_write_ready), .out_write_record(out_write_record),
        .weight_retire_valid(weight_retire_valid),
        .candidate_weight_retire_valid(candidate_weight_retire_valid),
        .weight_retire_ready(weight_retire_ready), .weight_retire_record(weight_retire_record),
        .done_valid(done_valid), .candidate_done_valid(candidate_done_valid),
        .done_ready(done_ready), .done_record(done_record), .retained_command(retained_command),
        .obs_W(obs_W), .obs_O(obs_O), .obs_local_sticky(obs_local_sticky),
        .obs_current_code(obs_current_code), .obs_record_origin(obs_record_origin),
        .obs_record_available(obs_record_available), .obs_transaction_tag(obs_transaction_tag),
        .obs_context_tag(obs_context_tag), .obs_source_tag(obs_source_tag),
        .obs_destination_tag(obs_destination_tag), .obs_lane_error(obs_lane_error),
        .resolved_reference_valid(resolved_reference_valid),
        .resolved_reference_available(resolved_reference_available),
        .resolved_reference_bundle(resolved_reference_bundle),
        .obs_reference_valid(obs_reference_valid), .obs_reference_available(obs_reference_available),
        .obs_reference_bundle(obs_reference_bundle),
        .obs_command_valid(obs_command_valid), .obs_command_config(obs_command_config),
        .obs_plan_valid(obs_plan_valid), .obs_plan_record(obs_plan_record)
    );

    eits_p10_conv_tile_controller u_var (
        .clk(clk), .rst_n(rst_n), .guard_failed(guard_failed), .guard_kill(guard_kill),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready_v), .candidate_cmd_ready(candidate_cmd_ready_v),
        .cmd_config(cmd_config), .cmd_registry_valid(cmd_registry_valid),
        .plan_valid(plan_valid), .plan_ready(plan_ready_v), .candidate_plan_ready(candidate_plan_ready_v),
        .plan_record(plan_record), .plan_certified(plan_certified),
        .source_pool_status(source_pool_status), .weight_binding(weight_binding),
        .output_binding(output_binding), .weight_read_reserved(weight_read_reserved),
        .output_fill_reserved(output_fill_reserved),
        .numeric_command_registry_valid(numeric_command_registry_valid),
        .numeric_command_quiescent(numeric_command_quiescent),
        .src_ctl_valid(src_ctl_valid_v), .src_ctl_ready(src_ctl_ready),
        .src_candidate_ctl_ready(src_candidate_ctl_ready), .src_ctl_record(src_ctl_record_v),
        .src_ctl_rsp_valid(src_ctl_rsp_valid), .src_candidate_ctl_rsp_valid(src_candidate_ctl_rsp_valid),
        .src_ctl_rsp_ready(src_ctl_rsp_ready_v), .src_ctl_rsp_record(src_ctl_rsp_record),
        .src_dense_valid(src_dense_valid_v), .src_dense_ready(src_dense_ready),
        .src_candidate_dense_ready(src_candidate_dense_ready), .src_dense_record(src_dense_record_v),
        .src_rsp_valid(src_rsp_valid), .src_candidate_rsp_valid(src_candidate_rsp_valid),
        .src_rsp_ready(src_rsp_ready_v), .src_rsp_record(src_rsp_record),
        .wt_rd_valid(wt_rd_valid_v), .wt_rd_ready(wt_rd_ready),
        .wt_candidate_rd_ready(wt_candidate_rd_ready), .wt_rd_record(wt_rd_record_v),
        .wt_rsp_valid(wt_rsp_valid), .wt_candidate_rsp_valid(wt_candidate_rsp_valid),
        .wt_rsp_ready(wt_rsp_ready_v), .wt_rsp_record(wt_rsp_record),
        .num_owner_cmd_valid(num_owner_cmd_valid_v), .num_owner_cmd_ready(num_owner_cmd_ready),
        .num_owner_cmd_op(num_owner_cmd_op_v), .num_owner_cmd_producer(num_owner_cmd_producer_v),
        .num_owner_cmd_numeric_lease(num_owner_cmd_numeric_lease_v), .num_owner_cmd_job(num_owner_cmd_job_v),
        .num_owner_cmd_tag(num_owner_cmd_tag_v), .num_owner_cmd_registry_valid(num_owner_cmd_registry_valid_v),
        .num_owner_cmd_quiescent(num_owner_cmd_quiescent_v),
        .num_owner_cmd_reference_bundle(num_owner_cmd_reference_bundle_v),
        .num_owner_cmd_reference_available(num_owner_cmd_reference_available_v),
        .num_owner_cmd_reference_valid(num_owner_cmd_reference_valid_v),
        .num_owner_status(num_owner_status), .num_publication(num_publication),
        .num_mac_fresh(num_mac_fresh), .num_rq_credits(num_rq_credits),
        .conv_join_drained(conv_join_drained_v), .num_ctx_valid(num_ctx_valid_v),
        .num_ctx_ready(num_ctx_ready), .num_ctx_producer(num_ctx_producer_v),
        .num_ctx_context_tag(num_ctx_context_tag_v),
        .num_ctx_destination_lease_tag(num_ctx_destination_lease_tag_v),
        .num_ctx_channels(num_ctx_channels_v), .num_ctx_plane_elements(num_ctx_plane_elements_v),
        .num_candidate_ctx_ready(num_candidate_ctx_ready),
        .num_rq_upstream_fault(num_rq_upstream_fault_v),
        .num_mac_ctx_valid(num_mac_ctx_valid_v), .num_mac_ctx_ready(num_mac_ctx_ready),
        .num_mac_ctx_bias(num_mac_ctx_bias_v),
        .num_mac_in_valid(num_mac_in_valid_v), .num_mac_in_ready(num_mac_in_ready),
        .num_mac_in_activation(num_mac_in_activation_v), .num_mac_in_weight(num_mac_in_weight_v),
        .num_mac_in_first(num_mac_in_first_v), .num_mac_in_last(num_mac_in_last_v),
        .num_mac_in_tag(num_mac_in_tag_v),
        .num_mac_out_valid(num_mac_out_valid), .num_mac_out_ready(num_mac_out_ready_v),
        .num_mac_out_acc(num_mac_out_acc), .num_mac_out_error(num_mac_out_error),
        .num_mac_out_lane_tag(num_mac_out_lane_tag), .num_mac_out_tag(num_mac_out_tag),
        .num_mac_busy(num_mac_busy), .num_mac_coherence_fault(num_mac_coherence_fault),
        .num_candidate_mac_ctx_ready(num_candidate_mac_ctx_ready),
        .num_candidate_mac_in_ready(num_candidate_mac_in_ready),
        .num_candidate_mac_out_valid(num_candidate_mac_out_valid),
        .num_conv_rq_req_valid(num_conv_rq_req_valid_v), .num_conv_rq_req_ready(num_conv_rq_req_ready),
        .num_conv_rq_candidate_req_ready(num_conv_rq_candidate_req_ready),
        .num_conv_rq_req_kind(num_conv_rq_req_kind_v),
        .num_conv_rq_req_transaction_tag(num_conv_rq_req_transaction_tag_v),
        .num_conv_rq_req_source_tag(num_conv_rq_req_source_tag_v),
        .num_conv_rq_req_lane_mask(num_conv_rq_req_lane_mask_v),
        .num_conv_rq_req_pixel_index(num_conv_rq_req_pixel_index_v),
        .num_conv_rq_req_channel_base(num_conv_rq_req_channel_base_v),
        .num_conv_rq_req_acc(num_conv_rq_req_acc_v), .num_conv_rq_req_multiplier(num_conv_rq_req_multiplier_v),
        .num_conv_rq_req_shift(num_conv_rq_req_shift_v), .num_conv_rq_req_relu(num_conv_rq_req_relu_v),
        .num_conv_rq_req_source_error(num_conv_rq_req_source_error_v),
        .num_conv_rq_candidate_rsp_valid(num_conv_rq_candidate_rsp_valid),
        .num_conv_rq_rsp_valid(num_conv_rq_rsp_valid), .num_conv_rq_rsp_ready(num_conv_rq_rsp_ready_v),
        .num_conv_rq_rsp_metadata(num_conv_rq_rsp_metadata),
        .num_conv_rq_rsp_payload(num_conv_rq_rsp_payload),
        .num_conv_rq_rsp_error(num_conv_rq_rsp_error),
        .out_write_valid(out_write_valid_v), .out_write_ready(out_write_ready),
        .out_candidate_write_ready(out_candidate_write_ready), .out_write_record(out_write_record_v),
        .weight_retire_valid(weight_retire_valid_v),
        .candidate_weight_retire_valid(candidate_weight_retire_valid_v),
        .weight_retire_ready(weight_retire_ready), .weight_retire_record(weight_retire_record_v),
        .done_valid(done_valid_v), .candidate_done_valid(candidate_done_valid_v),
        .done_ready(done_ready), .done_record(done_record_v), .retained_command(retained_command_v),
        .obs_W(obs_W_v), .obs_O(obs_O_v), .obs_local_sticky(obs_local_sticky_v),
        .obs_current_code(obs_current_code_v), .obs_record_origin(obs_record_origin_v),
        .obs_record_available(obs_record_available_v), .obs_transaction_tag(obs_transaction_tag_v),
        .obs_context_tag(obs_context_tag_v), .obs_source_tag(obs_source_tag_v),
        .obs_destination_tag(obs_destination_tag_v), .obs_lane_error(obs_lane_error_v),
        .resolved_reference_valid(resolved_reference_valid),
        .resolved_reference_available(resolved_reference_available),
        .resolved_reference_bundle(resolved_reference_bundle),
        .obs_reference_valid(obs_reference_valid_v), .obs_reference_available(obs_reference_available_v),
        .obs_reference_bundle(obs_reference_bundle_v),
        .obs_command_valid(obs_command_valid_v), .obs_command_config(obs_command_config_v),
        .obs_plan_valid(obs_plan_valid_v), .obs_plan_record(obs_plan_record_v)
    );

    // ------------------------------------------------------------------ Lockstep + invariant monitor
    reg cmp_en = 1'b1;
    reg expect_fault = 1'b0;
    always @(posedge clk) begin
        if (rst_n && cmp_en) begin
            phases_dut_seen[u_dut.phase_q] = 1'b1;
            phases_var_seen[u_var.phase_q] = 1'b1;
            checks = checks + 1;
            if (u_dut.phase_q !== u_var.phase_q) begin
                errors = errors + 1;
                $display("FAIL phase mismatch dut=%0d var=%0d t=%0t", u_dut.phase_q, u_var.phase_q, $time);
            end
            if (num_rq_credits > 3'd7) begin
                errors = errors + 1;
                $display("FAIL RQ credits > 7 (%0d)", num_rq_credits);
            end
            if (num_rq_credits > max_rq_seen) max_rq_seen = num_rq_credits;
            if (!expect_fault && (obs_W || obs_O || obs_local_sticky)) begin
                errors = errors + 1;
                if (errors <= 10)
                    $display("FAIL unexpected fault obs_W=%b obs_O=%b sticky=%b code=%0d phase=%0d t=%0t",
                             obs_W, obs_O, obs_local_sticky, obs_current_code, u_dut.phase_q, $time);
                if (errors >= 20) begin
                    $display("TB_P10_CONV_TC_FULL: FAIL ABORT early errors=%0d", errors);
                    $finish;
                end
            end
            if (cmd_ready !== cmd_ready_v || plan_ready !== plan_ready_v ||
                src_ctl_valid !== src_ctl_valid_v ||
                (src_ctl_valid && (src_ctl_record !== src_ctl_record_v)) ||
                src_dense_valid !== src_dense_valid_v ||
                (src_dense_valid && (src_dense_record !== src_dense_record_v)) ||
                wt_rd_valid !== wt_rd_valid_v ||
                (wt_rd_valid && (wt_rd_record !== wt_rd_record_v)) ||
                num_owner_cmd_valid !== num_owner_cmd_valid_v ||
                num_ctx_valid !== num_ctx_valid_v || num_mac_ctx_valid !== num_mac_ctx_valid_v ||
                num_mac_in_valid !== num_mac_in_valid_v ||
                (num_mac_in_valid && (num_mac_in_tag !== num_mac_in_tag_v)) ||
                num_conv_rq_req_valid !== num_conv_rq_req_valid_v ||
                out_write_valid !== out_write_valid_v ||
                (out_write_valid && (out_write_record !== out_write_record_v)) ||
                weight_retire_valid !== weight_retire_valid_v ||
                done_valid !== done_valid_v ||
                (done_valid && (done_record !== done_record_v)) ||
                obs_W !== obs_W_v || obs_O !== obs_O_v) begin
                errors = errors + 1;
                if (errors <= 10)
                    $display("FAIL lockstep mismatch phase=%0d/%0d cmd=%b/%b wrv=%b/%b obsW=%b/%b obsO=%b/%b t=%0t",
                             u_dut.phase_q, u_var.phase_q, cmd_ready, cmd_ready_v, out_write_valid, out_write_valid_v, obs_W, obs_W_v, obs_O, obs_O_v, $time);
            end
        end
    end

    // ------------------------------------------------------------------ Vector storage
    reg [3311:0] vec_cmds [0:NUM_CMDS-1];
    reg [255:0]  vec_info [0:NUM_CMDS-1];
    reg [1023:0] vecdir;

    initial begin
        if (!$value$plusargs("VECDIR=%s", vecdir)) begin
            $display("TB_P10_CONV_TC_FULL: FAIL missing +VECDIR");
            $finish;
        end
        $readmemh({vecdir, "/sel_cmds.hex"}, vec_cmds);
        $readmemh({vecdir, "/sel_info.hex"}, vec_info);
    end

    // ------------------------------------------------------------------ Run one full command
    task automatic run_one_cmd(input integer idx);
        reg [3311:0] c;
        reg [334:0]  d;
        reg [15:0]   ch, cbase, ph, pw, th, tw, cin, tail;
        reg [6:0]    k_blocks;
        reg [7:0]    tot_pix;
        reg [1:0]    kind, fmt;
        reg          quant, pool;
        reg [15:0]   in_limit;
        reg [63:0]   job, wlease, olease, slease;
        reg [31:0]   mac_b, rq_b, wt_b, dns_b, s_corr, ctx_t, dst_t;

        integer s_issued, w_issued, m_issued, m_res, wr_done, wr_exp;
        integer cyc, stall_cnt;
        reg     ctl_rsp_pend, need_done_rsp;
        reg [1:0] ctl_rsp_t;

        // simple weight / source / mac / rq queues
        reg        wt_pend;
        reg [31:0] wt_tag_q;
        reg [9:0]  wt_row_q;

        reg        src_pend;
        reg [15:0] src_idx;
        reg [5:0]  src_k;
        reg [4:0]  src_x;
        reg [3:0]  src_y;
        reg [7:0]  src_pix;
        reg [15:0] src_dns_tail;

        reg        mac_pend;
        reg [31:0] mac_tag_q;

        // 8-entry RQ queue (depth 7 used max)
        reg [189:0] rq_meta_q [0:7];
        integer rq_hd, rq_tl, rq_cnt;

        reg [15:0] tmp_m_k;
        reg [7:0]  tmp_m_pix;
        reg [4:0]  tmp_m_x;
        reg [3:0]  tmp_m_y;
        reg [15:0] m_tail;
        reg [511:0] full_ref;
        reg        do_pop_mac, do_push_mac, do_pop_rq, do_push_rq;
        integer    next_rq_cnt;
        integer    hold_rq_until;
        begin
            c      = vec_cmds[idx];
            d      = c[2555:2221];
            ch     = d[87:72];
            cbase  = d[103:88];
            pw     = d[135:120];
            th     = d[183:168];
            tw     = d[199:184];
            tot_pix= d[223:216];
            fmt    = d[226:225];
            quant  = (fmt == 2'd0);
            kind   = c[1861:1860];
            cin    = c[1739:1724];
            k_blocks = c[1746:1740];
            tail   = c[1762:1747];
            pool   = c[1763];
            slease = c[1827:1764];
            s_corr = c[1859:1828];
            job    = c[63:0];
            wlease = c[1639:1576];
            olease = c[2156:2093];
            mac_b  = c[1930:1899];
            rq_b   = c[1962:1931];
            wt_b   = c[1994:1963];
            dns_b  = c[2026:1995];
            ctx_t  = c[2058:2027];
            dst_t  = c[2090:2059];
            in_limit = tot_pix * k_blocks;
            kinds_seen[kind] = 1'b1;
            if (!quant) nonquant_seen = 1'b1;

            // Reset cleanly between independent real commands
            @(negedge clk);
            rst_n = 1'b0;
            expect_fault = 1'b0;
            guard_failed = 1'b0; guard_kill = 1'b0;
            cmd_valid = 1'b0; cmd_config = c; cmd_registry_valid = 1'b1;
            plan_valid = 1'b0; plan_record = 285'd0; plan_certified = 1'b1;
            source_pool_status = 136'd0;
            if (pool == 1'b0) begin
                source_pool_status[0] = 1'b1; source_pool_status[2] = 1'b0;
                source_pool_status[4] = 1'b1; source_pool_status[6] = 1'b1;
                source_pool_status[71:8] = slease;
            end else begin
                source_pool_status[1] = 1'b1; source_pool_status[3] = 1'b0;
                source_pool_status[5] = 1'b1; source_pool_status[7] = 1'b1;
                source_pool_status[135:72] = slease;
            end
            weight_binding = {wlease, c[1713:1704], 1'b1, c[1703:1672], c[1671:1640], 1'b1, 3'd3};
            weight_read_reserved = 1'b1;
            output_binding = {d, c[2220:2189], c[2188:2157], job, olease, 4'd2, 2'd2};
            output_fill_reserved = 1'b1;
            resolved_reference_valid = c[615];
            resolved_reference_available = c[614:608];
            resolved_reference_bundle = c[607:96];
            num_owner_status = 683'd0;
            num_publication  = 91'd0;
            num_mac_fresh    = 1'b0;
            num_rq_credits   = 3'd0;
            num_mac_busy     = 1'b0;
            num_mac_out_valid = 1'b0; num_candidate_mac_out_valid = 1'b0;
            num_conv_rq_rsp_valid = 1'b0; num_conv_rq_candidate_rsp_valid = 1'b0;
            src_ctl_rsp_valid = 1'b0; src_candidate_ctl_rsp_valid = 1'b0;
            src_rsp_valid = 1'b0; src_candidate_rsp_valid = 1'b0;
            wt_rsp_valid = 1'b0; wt_candidate_rsp_valid = 1'b0;
            src_ctl_ready = 1'b1; src_candidate_ctl_ready = 1'b1;
            src_dense_ready = 1'b1; src_candidate_dense_ready = 1'b1;
            wt_rd_ready = 1'b1; wt_candidate_rd_ready = 1'b1;
            num_owner_cmd_ready = 1'b1;
            num_ctx_ready = 1'b1; num_candidate_ctx_ready = 1'b1;
            num_mac_ctx_ready = 1'b1; num_candidate_mac_ctx_ready = 1'b1;
            num_mac_in_ready = 1'b1; num_candidate_mac_in_ready = 1'b1;
            num_conv_rq_req_ready = 1'b1; num_conv_rq_candidate_req_ready = 1'b1;
            out_write_ready = 1'b1; out_candidate_write_ready = 1'b1;
            weight_retire_ready = 1'b1; done_ready = 1'b1;

            repeat (3) @(negedge clk);
            rst_n = 1'b1;
            @(negedge clk);
            cmd_valid = 1'b1;
            @(posedge clk);
            while (!(cmd_valid && cmd_ready)) @(posedge clk);
            @(negedge clk);
            cmd_valid = 1'b0;

            s_issued = 0; w_issued = 0; m_issued = 0; m_res = 0; wr_done = 0;
            ctl_rsp_pend = 0; need_done_rsp = 1;
            wt_pend = 0; src_pend = 0;
            src_idx = 0; src_k = 0; src_x = 0; src_y = 0; src_pix = 0;
            tmp_m_k = 0; tmp_m_pix = 0; tmp_m_x = 0; tmp_m_y = 0;
            mac_pend = 0;
            rq_hd = 0; rq_tl = 0; rq_cnt = 0;
            cyc = 0;
            hold_rq_until = (quant && tot_pix >= 8) ? 7 : 0;

            while (cyc < 200000 && !(done_valid && done_ready)) begin
                @(negedge clk);
                cyc = cyc + 1;

                // Backpressure MAC input & weight issue so unconsumed responses are never overwritten
                num_mac_in_ready = !mac_pend;
                num_candidate_mac_in_ready = num_mac_in_ready;
                wt_rd_ready = !wt_pend;
                wt_candidate_rd_ready = wt_rd_ready;

                // Update num_mac_out and num_conv_rq_rsp before posedge
                num_mac_out_valid = mac_pend;
                num_candidate_mac_out_valid = mac_pend;
                num_mac_out_tag = mac_tag_q;
                num_mac_out_lane_tag = {12{mac_tag_q}};
                num_mac_out_acc = {12{32'h00000042 + mac_tag_q}};
                num_mac_out_error = 12'd0;
                num_mac_busy = mac_pend;

                // Backpressure out_write_ready when building up RQ=7
                if (hold_rq_until > 0 && rq_cnt < hold_rq_until && quant) begin
                    out_write_ready = 1'b0;
                    out_candidate_write_ready = 1'b0;
                end else begin
                    if (rq_cnt >= hold_rq_until) hold_rq_until = 0;
                    // Toggle backpressure occasionally
                    out_write_ready = ((cyc % 5) != 0);
                    out_candidate_write_ready = out_write_ready;
                end

                num_conv_rq_req_ready = (rq_cnt < 7) && ((cyc % 11) != 0);
                num_conv_rq_candidate_req_ready = num_conv_rq_req_ready;

                num_conv_rq_rsp_valid = (rq_cnt > 0);
                num_conv_rq_candidate_rsp_valid = num_conv_rq_rsp_valid;
                if (rq_cnt > 0) begin
                    num_conv_rq_rsp_metadata = rq_meta_q[rq_hd];
                    num_conv_rq_rsp_payload  = {12{32'h00000011}};
                    num_conv_rq_rsp_error    = 12'd0;
                end

                // DENSE PLAN driver (wait !src_pend so we don't overwrite unconsumed src_rsp_record)
                if (kind == 2'd0 && s_issued < in_limit && u_dut.phase_q == 5'd9 && !src_pend) begin : blk_plan
                    reg [5:0] sk;
                    reg [15:0] ptail;
                    sk = s_issued % k_blocks;
                    ptail = (sk + 1 == k_blocks) ? tail : 16'hffff;
                    plan_valid = 1'b1;
                    plan_record = {ptail, c[1898], 4'd0, 10'd0, 10'd0, 2'd0, 2'd0,
                                   s_issued[15:0], c[1575:1512], slease, job, c[95:64]};
                end else begin
                    plan_valid = 1'b0;
                end

                // Output fill reservation transitions to stage=3 as soon as all pixels are written (wr_q == tot_pix)
                if (u_dut.wr_q >= tot_pix || u_dut.phase_q >= 5'd11) begin
                    output_binding[5:2] = 4'd3;
                end

                // non-DENSE source streamer (runs while source_started & src_idx < in_limit)
                if (kind != 2'd0 && !src_pend && u_dut.source_started_q && src_idx < in_limit) begin : blk_nd_src
                    reg [31:0] stag;
                    stag = c[1893:1862] + {24'd0, src_pix};
                    src_pend = 1'b1;
                    src_rsp_valid = 1'b1;
                    src_candidate_rsp_valid = 1'b1;
                    src_rsp_record = 1874'd0;
                    src_rsp_record[1:0]     = kind;
                    src_rsp_record[2]       = pool;
                    src_rsp_record[66:3]    = slease;
                    src_rsp_record[130:67]  = job;
                    src_rsp_record[1822:1811] = (kind == 2'd1) ? d[238:227] : 12'd0;
                    src_rsp_record[1826:1823] = (kind != 2'd3) ? src_y : 4'd0;
                    src_rsp_record[1831:1827] = src_x;
                    src_rsp_record[1837:1832] = (kind >= 2'd2) ? src_k : 6'd0;
                    src_rsp_record[1838]      = (kind >= 2'd2) ? (src_k == 6'd0) : 1'b0;
                    src_rsp_record[1839]      = (kind >= 2'd2) ? ({1'b0, src_k} + 7'd1 == k_blocks) : 1'b0;
                    src_rsp_record[1840]      = (kind == 2'd2) ? c[1896] : 1'b0;
                    src_rsp_record[1841]      = (kind == 2'd3) ? c[1897] : 1'b0;
                    src_rsp_record[1873:1842] = stag;
                end

                @(posedge clk);
                // Observe fires on posedge
                if (num_owner_cmd_valid && num_owner_cmd_ready) begin
                    if (num_owner_cmd_op == 2'd0) begin
                        num_owner_status = {c[615], c[614:608], c[607:96], c[1479:1448], job, c[1447:1384], 2'd0, 1'b1};
                    end else begin
                        num_owner_status = 683'd0;
                        num_publication  = 91'd0;
                        num_mac_fresh    = 1'b0;
                    end
                end
                if (num_ctx_valid && num_ctx_ready) begin
                    num_publication = {d[215:200], ch[7:0], dst_t, ctx_t, 2'd0, 1'b1};
                end
                if (num_mac_ctx_valid && num_mac_ctx_ready) begin
                    num_mac_fresh = 1'b1;
                end

                // Clear completed ctl reply
                if (src_ctl_rsp_valid && src_ctl_rsp_ready) begin
                    src_ctl_rsp_valid <= 1'b0;
                    src_candidate_ctl_rsp_valid <= 1'b0;
                    ctl_rsp_pend = 0;
                end
                if (src_ctl_valid && src_ctl_ready) begin
                    ctl_rsp_pend = 1;
                    if (src_ctl_record[1:0] == 2'd0) ctl_rsp_t = 2'd0;
                    else if (src_ctl_record[1:0] == 2'd1) ctl_rsp_t = 2'd1;
                    else ctl_rsp_t = 2'd3;
                    src_ctl_rsp_valid <= 1'b1;
                    src_candidate_ctl_rsp_valid <= 1'b1;
                    src_ctl_rsp_record <= {s_corr, job, slease, kind, pool, ctl_rsp_t};
                end else if (u_dut.phase_q == 5'd11 && need_done_rsp && !ctl_rsp_pend) begin
                    ctl_rsp_pend = 1;
                    need_done_rsp = 0;
                    src_ctl_rsp_valid <= 1'b1;
                    src_candidate_ctl_rsp_valid <= 1'b1;
                    src_ctl_rsp_record <= {s_corr, job, slease, kind, pool, 2'd2};
                end

                // Weight consume + issue
                if (wt_rsp_valid && wt_rsp_ready) begin
                    wt_rsp_valid <= 1'b0;
                    wt_candidate_rsp_valid <= 1'b0;
                    wt_pend = 0;
                end
                if (wt_rd_valid && wt_rd_ready) begin
                    w_issued = w_issued + 1;
                    wt_pend = 1;
                    wt_rsp_valid <= 1'b1;
                    wt_candidate_rsp_valid <= 1'b1;
                    wt_rsp_record <= {1536'h1234, 4'd0, wt_rd_record[105:74], wt_rd_record[73:64],
                                      wt_rd_record[63:32], wt_rd_record[31:0]};
                end

                // Source consume + DENSE plan issue
                if (src_rsp_valid && src_rsp_ready) begin
                    src_rsp_valid <= 1'b0;
                    src_candidate_rsp_valid <= 1'b0;
                    src_pend = 0;
                    src_idx = src_idx + 1;
                    if (src_k + 1 == k_blocks) begin
                        src_k = 0;
                        src_pix = src_pix + 1;
                        if (src_x + 1 == tw) begin
                            src_x = 0; src_y = src_y + 1;
                        end else src_x = src_x + 1;
                    end else begin
                        src_k = src_k + 1;
                    end
                end
                if (kind == 2'd0 && plan_valid && plan_ready && src_dense_valid && src_dense_ready) begin : blk_dns_issue
                    reg [5:0] sk2;
                    reg [15:0] dtail;
                    sk2 = s_issued % k_blocks;
                    dtail = (sk2 + 1 == k_blocks) ? tail : 16'hffff;
                    s_issued = s_issued + 1;
                    src_pend = 1;
                    src_rsp_valid <= 1'b1;
                    src_candidate_rsp_valid <= 1'b1;
                    src_rsp_record <= 1874'd0;
                    src_rsp_record[1:0]       <= kind;
                    src_rsp_record[2]         <= pool;
                    src_rsp_record[66:3]      <= slease;
                    src_rsp_record[130:67]    <= job;
                    src_rsp_record[1810:1795] <= dtail;
                    src_rsp_record[1873:1842] <= src_dense_record[205:174];
                end

                // MAC response generation
                do_pop_mac  = (num_mac_out_valid && num_mac_out_ready && (!quant || num_conv_rq_req_ready));
                do_push_mac = (num_mac_in_valid && num_mac_in_ready && num_mac_in_last);
                if (do_pop_mac) mac_pend = 0;
                if (do_push_mac) begin
                    mac_pend = 1;
                    mac_tag_q = num_mac_in_tag;
                end

                // RQ scoreboard queue (max 7)
                do_push_rq = quant && num_conv_rq_req_valid && num_conv_rq_req_ready;
                do_pop_rq  = quant && num_conv_rq_rsp_valid && num_conv_rq_rsp_ready;
                if (do_push_rq) begin
                    rq_meta_q[rq_tl] = {ch[7:0], d[215:200], num_conv_rq_req_channel_base,
                                        num_conv_rq_req_pixel_index, num_conv_rq_req_lane_mask, 2'd0,
                                        num_conv_rq_req_source_tag, dst_t, ctx_t, num_conv_rq_req_transaction_tag};
                    rq_tl = (rq_tl + 1) & 7;
                end
                if (do_pop_rq) begin
                    rq_hd = (rq_hd + 1) & 7;
                end
                next_rq_cnt = rq_cnt + (do_push_rq ? 1 : 0) - (do_pop_rq ? 1 : 0);
                rq_cnt = next_rq_cnt;
                num_rq_credits <= next_rq_cnt[2:0];

                if (out_write_valid && out_write_ready) wr_done = wr_done + 1;
            end

            if (!(done_valid && done_ready)) begin
                errors = errors + 1;
                $display("FAIL cmd idx=%0d timed out in phase=%0d (wr=%0d/%0d)", idx, u_dut.phase_q, wr_done, tot_pix);
            end else begin
                $display("INFO cmd idx=%0d kind=%0d quant=%0d tot_pix=%0d k=%0d cycles=%0d max_rq=%0d",
                         idx, kind, quant, tot_pix, k_blocks, cyc, max_rq_seen);
            end
            @(posedge clk);
        end
    endtask

    integer k;
    initial begin
        // Watchdog timer
        fork
            begin : blk_wdog
                #200000000;
                $display("TB_P10_CONV_TC_FULL: FAIL WATCHDOG");
                $finish;
            end
        join_none

        for (k = 0; k < NUM_CMDS; k = k + 1) begin
            run_one_cmd(k);
        end

        // Negative + kill check: invalid cmd triggers w1 (obs_W=1), guard_kill gates cmd_ready
        @(negedge clk);
        expect_fault = 1'b1;
        cmd_valid = 1'b1;
        cmd_config = 3312'd0; // c_intrinsic_bad -> w1
        guard_kill = 1'b1;
        @(posedge clk);
        checks = checks + 1;
        if (obs_W !== 1'b1 || cmd_ready !== 1'b0) begin
            errors = errors + 1;
            $display("FAIL fault/kill check obs_W=%b cmd_ready=%b", obs_W, cmd_ready);
        end
        @(negedge clk);
        cmd_valid = 1'b0;
        guard_kill = 1'b0;

        checks = checks + 3;
        if (phases_dut_seen !== 18'h3FFFF || phases_var_seen !== 18'h3FFFF) begin
            errors = errors + 1;
            $display("FAIL phases incomplete dut=%h var=%h", phases_dut_seen, phases_var_seen);
        end
        if (kinds_seen !== 4'b1111 || !nonquant_seen) begin
            errors = errors + 1;
            $display("FAIL profiles incomplete kinds=%b nonquant=%b", kinds_seen, nonquant_seen);
        end
        if (max_rq_seen != 7) begin
            errors = errors + 1;
            $display("FAIL max_rq_seen=%0d (expected 7)", max_rq_seen);
        end

        if (errors == 0)
            $display("TB_P10_CONV_TC_FULL: PASS checks=%0d errors=0 phases=18/18 profiles=4/4 max_rq=%0d", checks, max_rq_seen);
        else
            $display("TB_P10_CONV_TC_FULL: FAIL checks=%0d errors=%0d phases_dut=%h kinds=%b max_rq=%0d", checks, errors, phases_dut_seen, kinds_seen, max_rq_seen);
        $finish;
    end
endmodule
