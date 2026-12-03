// Self-checking unit TB for eits_output_store (wrapper with 32 native DPBs).
// Covers A5.2/A6.8:  BANK_BIND/TILE_CLAIM/FILL/SEAL/DRAIN/RETIRE/RELEASE,
// RAW_CLAIM/RAW_WRITE/RAW_READ/RAW_RELEASE, typed format 0/1, four regions,
// error codes 1..12, GG=0/GG=1. Uses the installed Gowin DPB model.
`timescale 1ns/1ps
module tb_p10_output_store_equiv #(parameter GG = 0);
    reg clk = 0, rst_n = 0;
    reg guard_failed = 0, guard_kill = 0;
    reg ctl_valid = 0;
    reg [2: 0] ctl_op = 0;
    reg [1: 0] ctl_target = 0;
    reg [63: 0] ctl_lease = 0, ctl_job = 0;
    reg [31: 0] ctl_bank_corr = 0, ctl_tag = 0, ctl_descriptor_tag = 0;
    reg [334: 0] ctl_descriptor = 0;
    reg ctl_registry_valid = 0, ctl_backend_done = 0, ctl_backend_error = 0;
    reg [31: 0] ctl_backend_useful_bytes = 0;
    reg ctl_external_refs_zero = 0;
    wire ctl_ready;
    reg ctl_rsp_ready = 0;
    wire ctl_rsp_valid;
    wire [2: 0] ctl_rsp_op;
    wire [1: 0] ctl_rsp_target;
    wire [31: 0] ctl_rsp_tag, ctl_rsp_bank_corr, ctl_rsp_descriptor_tag;
    wire [63: 0] ctl_rsp_lease, ctl_rsp_job;
    reg [1: 0] write_target = 0;
    reg [63: 0] write_lease = 0, write_job = 0;
    reg [31: 0] write_bank_corr = 0, write_descriptor_tag = 0;
    reg write_valid = 0;
    reg [31: 0] write_tag = 0;
    reg [7: 0] write_local_pixel = 0;
    reg [15: 0] write_global_pixel = 0;
    reg [1: 0] write_format = 0;
    reg [11: 0] write_lane_mask = 0;
    reg [31: 0] write_context_tag = 0, write_destination_tag = 0;
    reg [383: 0] write_value = 0;
    reg [11: 0] write_error = 0;
    wire write_ready;
    reg [1: 0] drain_target = 0;
    reg [63: 0] drain_lease = 0, drain_job = 0;
    reg [31: 0] drain_bank_corr = 0, drain_descriptor_tag = 0;
    reg drain_valid = 0;
    reg [7: 0] drain_local_pixel = 0;
    reg [31: 0] drain_tag = 0;
    wire drain_ready;
    reg [1: 0] raw_write_target = 0;
    reg [63: 0] raw_write_lease = 0, raw_write_job = 0;
    reg [31: 0] raw_write_bank_corr = 0, raw_write_descriptor_tag = 0;
    reg raw_write_valid = 0;
    reg [31: 0] raw_write_tag = 0;
    reg [4: 0] raw_write_unit = 0;
    reg [9: 0] raw_write_row = 0;
    reg [1: 0] raw_write_byte_enable = 0;
    reg [15: 0] raw_write_data = 0;
    wire raw_write_ready;
    reg [1: 0] raw_read_target = 0;
    reg [63: 0] raw_read_lease = 0, raw_read_job = 0;
    reg [31: 0] raw_read_bank_corr = 0, raw_read_descriptor_tag = 0;
    reg raw_read_valid = 0;
    reg [31: 0] raw_read_tag = 0;
    reg [4: 0] raw_read_unit = 0;
    reg [9: 0] raw_read_row = 0;
    wire raw_read_ready;
    reg rsp_ready = 0;
    wire rsp_valid, rsp_is_raw;
    wire [1: 0] rsp_target, rsp_format;
    wire [63: 0] rsp_lease, rsp_job;
    wire [31: 0] rsp_bank_corr, rsp_descriptor_tag, rsp_tag, rsp_context_tag, rsp_destination_tag;
    wire [11: 0] rsp_lane_mask;
    wire [7: 0] rsp_local_pixel;
    wire [15: 0] rsp_global_pixel;
    wire [383: 0] rsp_payload;
    wire [4: 0] rsp_raw_unit;
    wire [9: 0] rsp_raw_row;
    wire obs_W, obs_O, obs_local_sticky;
    wire [7: 0] obs_current_code;
    wire [1: 0] obs_record_origin;
    wire [4: 0] obs_record_available;
    wire [31: 0] obs_transaction_tag, obs_context_tag, obs_source_tag, obs_destination_tag;
    wire [11: 0] obs_lane_error;
    wire [1: 0] obs_target;
    wire [31: 0] obs_descriptor_tag, obs_expected_descriptor_tag;
    wire obs_descriptor_available, obs_expected_descriptor_available;
    wire candidate_ctl_ready, candidate_ctl_fire, candidate_write_ready, candidate_drain_ready;
    wire candidate_raw_write_ready, candidate_raw_read_ready, candidate_rsp_valid;
    wire candidate_fifo_pop, candidate_fifo_space, candidate_pending_push;
    wire candidate_write_fire, candidate_read_fire, candidate_write_is_raw, candidate_read_is_raw;
    wire [1: 0] candidate_write_target, candidate_read_target;
    wire [31: 0] candidate_native_a_ce, candidate_native_a_write_enable, candidate_native_b_ce;
    wire [319: 0] candidate_native_a_row, candidate_native_b_row;
    wire [63: 0] candidate_native_a_byte_enable;
    wire [511: 0] candidate_native_a_write_data;
    wire [1: 0] owner_bank_phase;
    wire [63: 0] owner_lease, owner_job;
    wire [31: 0] owner_corr;
    wire [15: 0] owner_region_phases;
    wire [127: 0] owner_descriptor_tags;
    wire [669: 0] owner_typed_descriptors;
    wire [17: 0] owner_written, owner_issued, owner_acked;
    wire [7: 0] owner_read_refs;
    wire [1: 0] read_credits;
    wire empty, fault, diagnostic_valid;
    wire [7: 0] diagnostic_code;
    wire [31: 0] diagnostic_tag, diagnostic_descriptor_tag;

    integer errors = 0, checks = 0, rnd = 0, max_credits = 0;
    integer i, lane;
    reg [31: 0] tagv;

    localparam [63: 0] LEASE = 64'h1111_2222_3333_4444;
    localparam [63: 0] JOB   = 64'h5555_6666_7777_8888;
    localparam [31: 0] CORR  = 32'h9999_aaaa;
    localparam [31: 0] CTX   = 32'hc0de_0001;
    localparam [31: 0] DST   = 32'hc0de_0002;

    // geometry model for the currently claimed typed region
    integer g_origin = 0, g_tile_w = 1, g_w = 1;

    always #5 clk = ~clk;
    GSR GSR (.GSRI(1'b1));
    always @(posedge clk) if (read_credits > max_credits) max_credits = read_credits;

    wire ctl_ready_v;
    wire ctl_rsp_valid_v;
    wire [2:0] ctl_rsp_op_v;
    wire [1:0] ctl_rsp_target_v;
    wire [31:0] ctl_rsp_tag_v;
    wire [63:0] ctl_rsp_lease_v;
    wire [63:0] ctl_rsp_job_v;
    wire [31:0] ctl_rsp_bank_corr_v;
    wire [31:0] ctl_rsp_descriptor_tag_v;
    wire write_ready_v;
    wire drain_ready_v;
    wire raw_write_ready_v;
    wire raw_read_ready_v;
    wire rsp_valid_v;
    wire rsp_is_raw_v;
    wire [1:0] rsp_target_v;
    wire [63:0] rsp_lease_v;
    wire [63:0] rsp_job_v;
    wire [31:0] rsp_bank_corr_v;
    wire [31:0] rsp_descriptor_tag_v;
    wire [31:0] rsp_tag_v;
    wire [1:0] rsp_format_v;
    wire [11:0] rsp_lane_mask_v;
    wire [7:0] rsp_local_pixel_v;
    wire [15:0] rsp_global_pixel_v;
    wire [31:0] rsp_context_tag_v;
    wire [31:0] rsp_destination_tag_v;
    wire [383:0] rsp_payload_v;
    wire [4:0] rsp_raw_unit_v;
    wire [9:0] rsp_raw_row_v;
    wire obs_W_v;
    wire obs_O_v;
    wire obs_local_sticky_v;
    wire [7:0] obs_current_code_v;
    wire [1:0] obs_record_origin_v;
    wire [4:0] obs_record_available_v;
    wire [31:0] obs_transaction_tag_v;
    wire [31:0] obs_context_tag_v;
    wire [31:0] obs_source_tag_v;
    wire [31:0] obs_destination_tag_v;
    wire [11:0] obs_lane_error_v;
    wire [1:0] obs_target_v;
    wire [31:0] obs_descriptor_tag_v;
    wire obs_descriptor_available_v;
    wire [31:0] obs_expected_descriptor_tag_v;
    wire obs_expected_descriptor_available_v;
    wire candidate_ctl_ready_v;
    wire candidate_ctl_fire_v;
    wire candidate_write_ready_v;
    wire candidate_drain_ready_v;
    wire candidate_raw_write_ready_v;
    wire candidate_raw_read_ready_v;
    wire candidate_rsp_valid_v;
    wire candidate_fifo_pop_v;
    wire candidate_fifo_space_v;
    wire candidate_pending_push_v;
    wire candidate_write_fire_v;
    wire candidate_read_fire_v;
    wire candidate_write_is_raw_v;
    wire candidate_read_is_raw_v;
    wire [1:0] candidate_write_target_v;
    wire [1:0] candidate_read_target_v;
    wire [31:0] candidate_native_a_ce_v;
    wire [31:0] candidate_native_a_write_enable_v;
    wire [319:0] candidate_native_a_row_v;
    wire [63:0] candidate_native_a_byte_enable_v;
    wire [511:0] candidate_native_a_write_data_v;
    wire [31:0] candidate_native_b_ce_v;
    wire [319:0] candidate_native_b_row_v;
    wire [1:0] owner_bank_phase_v;
    wire [63:0] owner_lease_v;
    wire [63:0] owner_job_v;
    wire [31:0] owner_corr_v;
    wire [15:0] owner_region_phases_v;
    wire [127:0] owner_descriptor_tags_v;
    wire [669:0] owner_typed_descriptors_v;
    wire [17:0] owner_written_v;
    wire [17:0] owner_issued_v;
    wire [17:0] owner_acked_v;
    wire [7:0] owner_read_refs_v;
    wire [1:0] read_credits_v;
    wire empty_v;
    wire fault_v;
    wire diagnostic_valid_v;
    wire [7:0] diagnostic_code_v;
    wire [31:0] diagnostic_tag_v;
    wire [31:0] diagnostic_descriptor_tag_v;
    eits_output_store #(.GLOBAL_GUARD(GG)) u_dut (
        .clk(clk), .rst_n(rst_n),
        .guard_failed(guard_failed), .guard_kill(guard_kill),
        .ctl_valid(ctl_valid), .ctl_op(ctl_op), .ctl_target(ctl_target),
        .ctl_lease(ctl_lease), .ctl_job(ctl_job), .ctl_bank_corr(ctl_bank_corr),
        .ctl_tag(ctl_tag), .ctl_descriptor_tag(ctl_descriptor_tag),
        .ctl_descriptor(ctl_descriptor), .ctl_registry_valid(ctl_registry_valid),
        .ctl_backend_done(ctl_backend_done), .ctl_backend_error(ctl_backend_error),
        .ctl_backend_useful_bytes(ctl_backend_useful_bytes),
        .ctl_external_refs_zero(ctl_external_refs_zero),
        .ctl_ready(ctl_ready), .ctl_rsp_ready(ctl_rsp_ready),
        .ctl_rsp_valid(ctl_rsp_valid), .ctl_rsp_op(ctl_rsp_op),
        .ctl_rsp_target(ctl_rsp_target), .ctl_rsp_tag(ctl_rsp_tag),
        .ctl_rsp_lease(ctl_rsp_lease), .ctl_rsp_job(ctl_rsp_job),
        .ctl_rsp_bank_corr(ctl_rsp_bank_corr),
        .ctl_rsp_descriptor_tag(ctl_rsp_descriptor_tag),
        .write_target(write_target), .write_lease(write_lease), .write_job(write_job),
        .write_bank_corr(write_bank_corr), .write_descriptor_tag(write_descriptor_tag),
        .write_valid(write_valid), .write_tag(write_tag),
        .write_local_pixel(write_local_pixel), .write_global_pixel(write_global_pixel),
        .write_format(write_format), .write_lane_mask(write_lane_mask),
        .write_context_tag(write_context_tag),
        .write_destination_tag(write_destination_tag),
        .write_value(write_value), .write_error(write_error),
        .write_ready(write_ready),
        .drain_target(drain_target), .drain_lease(drain_lease), .drain_job(drain_job),
        .drain_bank_corr(drain_bank_corr),
        .drain_descriptor_tag(drain_descriptor_tag), .drain_valid(drain_valid),
        .drain_local_pixel(drain_local_pixel), .drain_tag(drain_tag),
        .drain_ready(drain_ready),
        .raw_write_target(raw_write_target), .raw_write_lease(raw_write_lease),
        .raw_write_job(raw_write_job), .raw_write_bank_corr(raw_write_bank_corr),
        .raw_write_descriptor_tag(raw_write_descriptor_tag),
        .raw_write_valid(raw_write_valid), .raw_write_tag(raw_write_tag),
        .raw_write_unit(raw_write_unit), .raw_write_row(raw_write_row),
        .raw_write_byte_enable(raw_write_byte_enable),
        .raw_write_data(raw_write_data), .raw_write_ready(raw_write_ready),
        .raw_read_target(raw_read_target), .raw_read_lease(raw_read_lease),
        .raw_read_job(raw_read_job), .raw_read_bank_corr(raw_read_bank_corr),
        .raw_read_descriptor_tag(raw_read_descriptor_tag),
        .raw_read_valid(raw_read_valid), .raw_read_tag(raw_read_tag),
        .raw_read_unit(raw_read_unit), .raw_read_row(raw_read_row),
        .raw_read_ready(raw_read_ready),
        .rsp_ready(rsp_ready), .rsp_valid(rsp_valid), .rsp_is_raw(rsp_is_raw),
        .rsp_target(rsp_target), .rsp_lease(rsp_lease), .rsp_job(rsp_job),
        .rsp_bank_corr(rsp_bank_corr),
        .rsp_descriptor_tag(rsp_descriptor_tag), .rsp_tag(rsp_tag),
        .rsp_format(rsp_format), .rsp_lane_mask(rsp_lane_mask),
        .rsp_local_pixel(rsp_local_pixel), .rsp_global_pixel(rsp_global_pixel),
        .rsp_context_tag(rsp_context_tag),
        .rsp_destination_tag(rsp_destination_tag), .rsp_payload(rsp_payload),
        .rsp_raw_unit(rsp_raw_unit), .rsp_raw_row(rsp_raw_row),
        .obs_W(obs_W), .obs_O(obs_O), .obs_local_sticky(obs_local_sticky),
        .obs_current_code(obs_current_code),
        .obs_record_origin(obs_record_origin),
        .obs_record_available(obs_record_available),
        .obs_transaction_tag(obs_transaction_tag),
        .obs_context_tag(obs_context_tag),
        .obs_source_tag(obs_source_tag),
        .obs_destination_tag(obs_destination_tag),
        .obs_lane_error(obs_lane_error), .obs_target(obs_target),
        .obs_descriptor_tag(obs_descriptor_tag),
        .obs_descriptor_available(obs_descriptor_available),
        .obs_expected_descriptor_tag(obs_expected_descriptor_tag),
        .obs_expected_descriptor_available(obs_expected_descriptor_available),
        .candidate_ctl_ready(candidate_ctl_ready),
        .candidate_ctl_fire(candidate_ctl_fire),
        .candidate_write_ready(candidate_write_ready),
        .candidate_drain_ready(candidate_drain_ready),
        .candidate_raw_write_ready(candidate_raw_write_ready),
        .candidate_raw_read_ready(candidate_raw_read_ready),
        .candidate_rsp_valid(candidate_rsp_valid),
        .candidate_fifo_pop(candidate_fifo_pop),
        .candidate_fifo_space(candidate_fifo_space),
        .candidate_pending_push(candidate_pending_push),
        .candidate_write_fire(candidate_write_fire),
        .candidate_read_fire(candidate_read_fire),
        .candidate_write_is_raw(candidate_write_is_raw),
        .candidate_read_is_raw(candidate_read_is_raw),
        .candidate_write_target(candidate_write_target),
        .candidate_read_target(candidate_read_target),
        .candidate_native_a_ce(candidate_native_a_ce),
        .candidate_native_a_write_enable(candidate_native_a_write_enable),
        .candidate_native_a_row(candidate_native_a_row),
        .candidate_native_a_byte_enable(candidate_native_a_byte_enable),
        .candidate_native_a_write_data(candidate_native_a_write_data),
        .candidate_native_b_ce(candidate_native_b_ce),
        .candidate_native_b_row(candidate_native_b_row),
        .owner_bank_phase(owner_bank_phase), .owner_lease(owner_lease),
        .owner_job(owner_job), .owner_corr(owner_corr),
        .owner_region_phases(owner_region_phases),
        .owner_descriptor_tags(owner_descriptor_tags),
        .owner_typed_descriptors(owner_typed_descriptors),
        .owner_written(owner_written), .owner_issued(owner_issued),
        .owner_acked(owner_acked), .owner_read_refs(owner_read_refs),
        .read_credits(read_credits), .empty(empty), .fault(fault),
        .diagnostic_valid(diagnostic_valid), .diagnostic_code(diagnostic_code),
        .diagnostic_tag(diagnostic_tag),
        .diagnostic_descriptor_tag(diagnostic_descriptor_tag));
    eits_p10_output_store u_var (
        .clk(clk), .rst_n(rst_n),
        .guard_failed(guard_failed), .guard_kill(guard_kill),
        .ctl_valid(ctl_valid), .ctl_op(ctl_op), .ctl_target(ctl_target),
        .ctl_lease(ctl_lease), .ctl_job(ctl_job), .ctl_bank_corr(ctl_bank_corr),
        .ctl_tag(ctl_tag), .ctl_descriptor_tag(ctl_descriptor_tag),
        .ctl_descriptor(ctl_descriptor), .ctl_registry_valid(ctl_registry_valid),
        .ctl_backend_done(ctl_backend_done), .ctl_backend_error(ctl_backend_error),
        .ctl_backend_useful_bytes(ctl_backend_useful_bytes),
        .ctl_external_refs_zero(ctl_external_refs_zero),
        .ctl_ready(ctl_ready_v), .ctl_rsp_ready(ctl_rsp_ready),
        .ctl_rsp_valid(ctl_rsp_valid_v), .ctl_rsp_op(ctl_rsp_op_v),
        .ctl_rsp_target(ctl_rsp_target_v), .ctl_rsp_tag(ctl_rsp_tag_v),
        .ctl_rsp_lease(ctl_rsp_lease_v), .ctl_rsp_job(ctl_rsp_job_v),
        .ctl_rsp_bank_corr(ctl_rsp_bank_corr_v),
        .ctl_rsp_descriptor_tag(ctl_rsp_descriptor_tag_v),
        .write_target(write_target), .write_lease(write_lease), .write_job(write_job),
        .write_bank_corr(write_bank_corr), .write_descriptor_tag(write_descriptor_tag),
        .write_valid(write_valid), .write_tag(write_tag),
        .write_local_pixel(write_local_pixel), .write_global_pixel(write_global_pixel),
        .write_format(write_format), .write_lane_mask(write_lane_mask),
        .write_context_tag(write_context_tag),
        .write_destination_tag(write_destination_tag),
        .write_value(write_value), .write_error(write_error),
        .write_ready(write_ready_v),
        .drain_target(drain_target), .drain_lease(drain_lease), .drain_job(drain_job),
        .drain_bank_corr(drain_bank_corr),
        .drain_descriptor_tag(drain_descriptor_tag), .drain_valid(drain_valid),
        .drain_local_pixel(drain_local_pixel), .drain_tag(drain_tag),
        .drain_ready(drain_ready_v),
        .raw_write_target(raw_write_target), .raw_write_lease(raw_write_lease),
        .raw_write_job(raw_write_job), .raw_write_bank_corr(raw_write_bank_corr),
        .raw_write_descriptor_tag(raw_write_descriptor_tag),
        .raw_write_valid(raw_write_valid), .raw_write_tag(raw_write_tag),
        .raw_write_unit(raw_write_unit), .raw_write_row(raw_write_row),
        .raw_write_byte_enable(raw_write_byte_enable),
        .raw_write_data(raw_write_data), .raw_write_ready(raw_write_ready_v),
        .raw_read_target(raw_read_target), .raw_read_lease(raw_read_lease),
        .raw_read_job(raw_read_job), .raw_read_bank_corr(raw_read_bank_corr),
        .raw_read_descriptor_tag(raw_read_descriptor_tag),
        .raw_read_valid(raw_read_valid), .raw_read_tag(raw_read_tag),
        .raw_read_unit(raw_read_unit), .raw_read_row(raw_read_row),
        .raw_read_ready(raw_read_ready_v),
        .rsp_ready(rsp_ready), .rsp_valid(rsp_valid_v), .rsp_is_raw(rsp_is_raw_v),
        .rsp_target(rsp_target_v), .rsp_lease(rsp_lease_v), .rsp_job(rsp_job_v),
        .rsp_bank_corr(rsp_bank_corr_v),
        .rsp_descriptor_tag(rsp_descriptor_tag_v), .rsp_tag(rsp_tag_v),
        .rsp_format(rsp_format_v), .rsp_lane_mask(rsp_lane_mask_v),
        .rsp_local_pixel(rsp_local_pixel_v), .rsp_global_pixel(rsp_global_pixel_v),
        .rsp_context_tag(rsp_context_tag_v),
        .rsp_destination_tag(rsp_destination_tag_v), .rsp_payload(rsp_payload_v),
        .rsp_raw_unit(rsp_raw_unit_v), .rsp_raw_row(rsp_raw_row_v),
        .obs_W(obs_W_v), .obs_O(obs_O_v), .obs_local_sticky(obs_local_sticky_v),
        .obs_current_code(obs_current_code_v),
        .obs_record_origin(obs_record_origin_v),
        .obs_record_available(obs_record_available_v),
        .obs_transaction_tag(obs_transaction_tag_v),
        .obs_context_tag(obs_context_tag_v),
        .obs_source_tag(obs_source_tag_v),
        .obs_destination_tag(obs_destination_tag_v),
        .obs_lane_error(obs_lane_error_v), .obs_target(obs_target_v),
        .obs_descriptor_tag(obs_descriptor_tag_v),
        .obs_descriptor_available(obs_descriptor_available_v),
        .obs_expected_descriptor_tag(obs_expected_descriptor_tag_v),
        .obs_expected_descriptor_available(obs_expected_descriptor_available_v),
        .candidate_ctl_ready(candidate_ctl_ready_v),
        .candidate_ctl_fire(candidate_ctl_fire_v),
        .candidate_write_ready(candidate_write_ready_v),
        .candidate_drain_ready(candidate_drain_ready_v),
        .candidate_raw_write_ready(candidate_raw_write_ready_v),
        .candidate_raw_read_ready(candidate_raw_read_ready_v),
        .candidate_rsp_valid(candidate_rsp_valid_v),
        .candidate_fifo_pop(candidate_fifo_pop_v),
        .candidate_fifo_space(candidate_fifo_space_v),
        .candidate_pending_push(candidate_pending_push_v),
        .candidate_write_fire(candidate_write_fire_v),
        .candidate_read_fire(candidate_read_fire_v),
        .candidate_write_is_raw(candidate_write_is_raw_v),
        .candidate_read_is_raw(candidate_read_is_raw_v),
        .candidate_write_target(candidate_write_target_v),
        .candidate_read_target(candidate_read_target_v),
        .candidate_native_a_ce(candidate_native_a_ce_v),
        .candidate_native_a_write_enable(candidate_native_a_write_enable_v),
        .candidate_native_a_row(candidate_native_a_row_v),
        .candidate_native_a_byte_enable(candidate_native_a_byte_enable_v),
        .candidate_native_a_write_data(candidate_native_a_write_data_v),
        .candidate_native_b_ce(candidate_native_b_ce_v),
        .candidate_native_b_row(candidate_native_b_row_v),
        .owner_bank_phase(owner_bank_phase_v), .owner_lease(owner_lease_v),
        .owner_job(owner_job_v), .owner_corr(owner_corr_v),
        .owner_region_phases(owner_region_phases_v),
        .owner_descriptor_tags(owner_descriptor_tags_v),
        .owner_typed_descriptors(owner_typed_descriptors_v),
        .owner_written(owner_written_v), .owner_issued(owner_issued_v),
        .owner_acked(owner_acked_v), .owner_read_refs(owner_read_refs_v),
        .read_credits(read_credits_v), .empty(empty_v), .fault(fault_v),
        .diagnostic_valid(diagnostic_valid_v), .diagnostic_code(diagnostic_code_v),
        .diagnostic_tag(diagnostic_tag_v),
        .diagnostic_descriptor_tag(diagnostic_descriptor_tag_v));

    // DUT-vs-DUT comparison every cycle (P10 variant equivalence, D1 / VM-03)
    reg cmp_en = 1'b1;
    always @(posedge clk) begin
        if (rst_n && cmp_en) begin
            checks = checks + 1;
            if (ctl_ready !== ctl_ready_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH ctl_ready ref=%h var=%h (t=%0t)", ctl_ready, ctl_ready_v, $time); end
            checks = checks + 1;
            if (ctl_rsp_valid !== ctl_rsp_valid_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH ctl_rsp_valid ref=%h var=%h (t=%0t)", ctl_rsp_valid, ctl_rsp_valid_v, $time); end
            // Each valid is checked separately, even under backpressure.
            if (ctl_rsp_valid === 1'b1) begin
                checks = checks + 1;
                if (ctl_rsp_op !== ctl_rsp_op_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH ctl_rsp_op ref=%h var=%h (t=%0t)", ctl_rsp_op, ctl_rsp_op_v, $time); end
                checks = checks + 1;
                if (ctl_rsp_target !== ctl_rsp_target_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH ctl_rsp_target ref=%h var=%h (t=%0t)", ctl_rsp_target, ctl_rsp_target_v, $time); end
                checks = checks + 1;
                if (ctl_rsp_tag !== ctl_rsp_tag_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH ctl_rsp_tag ref=%h var=%h (t=%0t)", ctl_rsp_tag, ctl_rsp_tag_v, $time); end
                checks = checks + 1;
                if (ctl_rsp_lease !== ctl_rsp_lease_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH ctl_rsp_lease ref=%h var=%h (t=%0t)", ctl_rsp_lease, ctl_rsp_lease_v, $time); end
                checks = checks + 1;
                if (ctl_rsp_job !== ctl_rsp_job_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH ctl_rsp_job ref=%h var=%h (t=%0t)", ctl_rsp_job, ctl_rsp_job_v, $time); end
                checks = checks + 1;
                if (ctl_rsp_bank_corr !== ctl_rsp_bank_corr_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH ctl_rsp_bank_corr ref=%h var=%h (t=%0t)", ctl_rsp_bank_corr, ctl_rsp_bank_corr_v, $time); end
                checks = checks + 1;
                if (ctl_rsp_descriptor_tag !== ctl_rsp_descriptor_tag_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH ctl_rsp_descriptor_tag ref=%h var=%h (t=%0t)", ctl_rsp_descriptor_tag, ctl_rsp_descriptor_tag_v, $time); end
            end
            checks = checks + 1;
            if (write_ready !== write_ready_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH write_ready ref=%h var=%h (t=%0t)", write_ready, write_ready_v, $time); end
            checks = checks + 1;
            if (drain_ready !== drain_ready_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH drain_ready ref=%h var=%h (t=%0t)", drain_ready, drain_ready_v, $time); end
            checks = checks + 1;
            if (raw_write_ready !== raw_write_ready_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH raw_write_ready ref=%h var=%h (t=%0t)", raw_write_ready, raw_write_ready_v, $time); end
            checks = checks + 1;
            if (raw_read_ready !== raw_read_ready_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH raw_read_ready ref=%h var=%h (t=%0t)", raw_read_ready, raw_read_ready_v, $time); end
            checks = checks + 1;
            if (rsp_valid !== rsp_valid_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH rsp_valid ref=%h var=%h (t=%0t)", rsp_valid, rsp_valid_v, $time); end
            if (rsp_valid === 1'b1) begin
                checks = checks + 1;
                if (rsp_is_raw !== rsp_is_raw_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH rsp_is_raw ref=%h var=%h (t=%0t)", rsp_is_raw, rsp_is_raw_v, $time); end
                checks = checks + 1;
                if (rsp_target !== rsp_target_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH rsp_target ref=%h var=%h (t=%0t)", rsp_target, rsp_target_v, $time); end
                checks = checks + 1;
                if (rsp_lease !== rsp_lease_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH rsp_lease ref=%h var=%h (t=%0t)", rsp_lease, rsp_lease_v, $time); end
                checks = checks + 1;
                if (rsp_job !== rsp_job_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH rsp_job ref=%h var=%h (t=%0t)", rsp_job, rsp_job_v, $time); end
                checks = checks + 1;
                if (rsp_bank_corr !== rsp_bank_corr_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH rsp_bank_corr ref=%h var=%h (t=%0t)", rsp_bank_corr, rsp_bank_corr_v, $time); end
                checks = checks + 1;
                if (rsp_descriptor_tag !== rsp_descriptor_tag_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH rsp_descriptor_tag ref=%h var=%h (t=%0t)", rsp_descriptor_tag, rsp_descriptor_tag_v, $time); end
                checks = checks + 1;
                if (rsp_tag !== rsp_tag_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH rsp_tag ref=%h var=%h (t=%0t)", rsp_tag, rsp_tag_v, $time); end
                checks = checks + 1;
                if (rsp_format !== rsp_format_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH rsp_format ref=%h var=%h (t=%0t)", rsp_format, rsp_format_v, $time); end
                checks = checks + 1;
                if (rsp_lane_mask !== rsp_lane_mask_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH rsp_lane_mask ref=%h var=%h (t=%0t)", rsp_lane_mask, rsp_lane_mask_v, $time); end
                checks = checks + 1;
                if (rsp_local_pixel !== rsp_local_pixel_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH rsp_local_pixel ref=%h var=%h (t=%0t)", rsp_local_pixel, rsp_local_pixel_v, $time); end
                checks = checks + 1;
                if (rsp_global_pixel !== rsp_global_pixel_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH rsp_global_pixel ref=%h var=%h (t=%0t)", rsp_global_pixel, rsp_global_pixel_v, $time); end
                checks = checks + 1;
                if (rsp_context_tag !== rsp_context_tag_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH rsp_context_tag ref=%h var=%h (t=%0t)", rsp_context_tag, rsp_context_tag_v, $time); end
                checks = checks + 1;
                if (rsp_destination_tag !== rsp_destination_tag_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH rsp_destination_tag ref=%h var=%h (t=%0t)", rsp_destination_tag, rsp_destination_tag_v, $time); end
                checks = checks + 1;
                if (rsp_payload !== rsp_payload_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH rsp_payload ref=%h var=%h (t=%0t)", rsp_payload, rsp_payload_v, $time); end
                checks = checks + 1;
                if (rsp_raw_unit !== rsp_raw_unit_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH rsp_raw_unit ref=%h var=%h (t=%0t)", rsp_raw_unit, rsp_raw_unit_v, $time); end
                checks = checks + 1;
                if (rsp_raw_row !== rsp_raw_row_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH rsp_raw_row ref=%h var=%h (t=%0t)", rsp_raw_row, rsp_raw_row_v, $time); end
            end
            checks = checks + 1;
            if (obs_W !== obs_W_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH obs_W ref=%h var=%h (t=%0t)", obs_W, obs_W_v, $time); end
            checks = checks + 1;
            if (obs_O !== obs_O_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH obs_O ref=%h var=%h (t=%0t)", obs_O, obs_O_v, $time); end
            checks = checks + 1;
            if (obs_local_sticky !== obs_local_sticky_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH obs_local_sticky ref=%h var=%h (t=%0t)", obs_local_sticky, obs_local_sticky_v, $time); end
            checks = checks + 1;
            if (obs_current_code !== obs_current_code_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH obs_current_code ref=%h var=%h (t=%0t)", obs_current_code, obs_current_code_v, $time); end
            checks = checks + 1;
            if (obs_record_origin !== obs_record_origin_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH obs_record_origin ref=%h var=%h (t=%0t)", obs_record_origin, obs_record_origin_v, $time); end
            checks = checks + 1;
            if (obs_record_available !== obs_record_available_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH obs_record_available ref=%h var=%h (t=%0t)", obs_record_available, obs_record_available_v, $time); end
            checks = checks + 1;
            if (obs_transaction_tag !== obs_transaction_tag_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH obs_transaction_tag ref=%h var=%h (t=%0t)", obs_transaction_tag, obs_transaction_tag_v, $time); end
            checks = checks + 1;
            if (obs_context_tag !== obs_context_tag_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH obs_context_tag ref=%h var=%h (t=%0t)", obs_context_tag, obs_context_tag_v, $time); end
            checks = checks + 1;
            if (obs_source_tag !== obs_source_tag_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH obs_source_tag ref=%h var=%h (t=%0t)", obs_source_tag, obs_source_tag_v, $time); end
            checks = checks + 1;
            if (obs_destination_tag !== obs_destination_tag_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH obs_destination_tag ref=%h var=%h (t=%0t)", obs_destination_tag, obs_destination_tag_v, $time); end
            checks = checks + 1;
            if (obs_lane_error !== obs_lane_error_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH obs_lane_error ref=%h var=%h (t=%0t)", obs_lane_error, obs_lane_error_v, $time); end
            checks = checks + 1;
            if (obs_target !== obs_target_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH obs_target ref=%h var=%h (t=%0t)", obs_target, obs_target_v, $time); end
            checks = checks + 1;
            if (obs_descriptor_tag !== obs_descriptor_tag_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH obs_descriptor_tag ref=%h var=%h (t=%0t)", obs_descriptor_tag, obs_descriptor_tag_v, $time); end
            checks = checks + 1;
            if (obs_descriptor_available !== obs_descriptor_available_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH obs_descriptor_available ref=%h var=%h (t=%0t)", obs_descriptor_available, obs_descriptor_available_v, $time); end
            checks = checks + 1;
            if (obs_expected_descriptor_tag !== obs_expected_descriptor_tag_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH obs_expected_descriptor_tag ref=%h var=%h (t=%0t)", obs_expected_descriptor_tag, obs_expected_descriptor_tag_v, $time); end
            checks = checks + 1;
            if (obs_expected_descriptor_available !== obs_expected_descriptor_available_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH obs_expected_descriptor_available ref=%h var=%h (t=%0t)", obs_expected_descriptor_available, obs_expected_descriptor_available_v, $time); end
            checks = checks + 1;
            if (candidate_ctl_ready !== candidate_ctl_ready_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_ctl_ready ref=%h var=%h (t=%0t)", candidate_ctl_ready, candidate_ctl_ready_v, $time); end
            checks = checks + 1;
            if (candidate_ctl_fire !== candidate_ctl_fire_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_ctl_fire ref=%h var=%h (t=%0t)", candidate_ctl_fire, candidate_ctl_fire_v, $time); end
            checks = checks + 1;
            if (candidate_write_ready !== candidate_write_ready_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_write_ready ref=%h var=%h (t=%0t)", candidate_write_ready, candidate_write_ready_v, $time); end
            checks = checks + 1;
            if (candidate_drain_ready !== candidate_drain_ready_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_drain_ready ref=%h var=%h (t=%0t)", candidate_drain_ready, candidate_drain_ready_v, $time); end
            checks = checks + 1;
            if (candidate_raw_write_ready !== candidate_raw_write_ready_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_raw_write_ready ref=%h var=%h (t=%0t)", candidate_raw_write_ready, candidate_raw_write_ready_v, $time); end
            checks = checks + 1;
            if (candidate_raw_read_ready !== candidate_raw_read_ready_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_raw_read_ready ref=%h var=%h (t=%0t)", candidate_raw_read_ready, candidate_raw_read_ready_v, $time); end
            checks = checks + 1;
            if (candidate_rsp_valid !== candidate_rsp_valid_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_rsp_valid ref=%h var=%h (t=%0t)", candidate_rsp_valid, candidate_rsp_valid_v, $time); end
            checks = checks + 1;
            if (candidate_fifo_pop !== candidate_fifo_pop_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_fifo_pop ref=%h var=%h (t=%0t)", candidate_fifo_pop, candidate_fifo_pop_v, $time); end
            checks = checks + 1;
            if (candidate_fifo_space !== candidate_fifo_space_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_fifo_space ref=%h var=%h (t=%0t)", candidate_fifo_space, candidate_fifo_space_v, $time); end
            checks = checks + 1;
            if (candidate_pending_push !== candidate_pending_push_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_pending_push ref=%h var=%h (t=%0t)", candidate_pending_push, candidate_pending_push_v, $time); end
            checks = checks + 1;
            if (candidate_write_fire !== candidate_write_fire_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_write_fire ref=%h var=%h (t=%0t)", candidate_write_fire, candidate_write_fire_v, $time); end
            checks = checks + 1;
            if (candidate_read_fire !== candidate_read_fire_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_read_fire ref=%h var=%h (t=%0t)", candidate_read_fire, candidate_read_fire_v, $time); end
            checks = checks + 1;
            if (candidate_write_is_raw !== candidate_write_is_raw_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_write_is_raw ref=%h var=%h (t=%0t)", candidate_write_is_raw, candidate_write_is_raw_v, $time); end
            checks = checks + 1;
            if (candidate_read_is_raw !== candidate_read_is_raw_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_read_is_raw ref=%h var=%h (t=%0t)", candidate_read_is_raw, candidate_read_is_raw_v, $time); end
            checks = checks + 1;
            if (candidate_write_target !== candidate_write_target_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_write_target ref=%h var=%h (t=%0t)", candidate_write_target, candidate_write_target_v, $time); end
            checks = checks + 1;
            if (candidate_read_target !== candidate_read_target_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_read_target ref=%h var=%h (t=%0t)", candidate_read_target, candidate_read_target_v, $time); end
            checks = checks + 1;
            if (candidate_native_a_ce !== candidate_native_a_ce_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_native_a_ce ref=%h var=%h (t=%0t)", candidate_native_a_ce, candidate_native_a_ce_v, $time); end
            checks = checks + 1;
            if (candidate_native_a_write_enable !== candidate_native_a_write_enable_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_native_a_write_enable ref=%h var=%h (t=%0t)", candidate_native_a_write_enable, candidate_native_a_write_enable_v, $time); end
            checks = checks + 1;
            if (candidate_native_a_row !== candidate_native_a_row_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_native_a_row ref=%h var=%h (t=%0t)", candidate_native_a_row, candidate_native_a_row_v, $time); end
            checks = checks + 1;
            if (candidate_native_a_byte_enable !== candidate_native_a_byte_enable_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_native_a_byte_enable ref=%h var=%h (t=%0t)", candidate_native_a_byte_enable, candidate_native_a_byte_enable_v, $time); end
            checks = checks + 1;
            if (candidate_native_a_write_data !== candidate_native_a_write_data_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_native_a_write_data ref=%h var=%h (t=%0t)", candidate_native_a_write_data, candidate_native_a_write_data_v, $time); end
            checks = checks + 1;
            if (candidate_native_b_ce !== candidate_native_b_ce_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_native_b_ce ref=%h var=%h (t=%0t)", candidate_native_b_ce, candidate_native_b_ce_v, $time); end
            checks = checks + 1;
            if (candidate_native_b_row !== candidate_native_b_row_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH candidate_native_b_row ref=%h var=%h (t=%0t)", candidate_native_b_row, candidate_native_b_row_v, $time); end
            checks = checks + 1;
            if (owner_bank_phase !== owner_bank_phase_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH owner_bank_phase ref=%h var=%h (t=%0t)", owner_bank_phase, owner_bank_phase_v, $time); end
            checks = checks + 1;
            if (owner_lease !== owner_lease_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH owner_lease ref=%h var=%h (t=%0t)", owner_lease, owner_lease_v, $time); end
            checks = checks + 1;
            if (owner_job !== owner_job_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH owner_job ref=%h var=%h (t=%0t)", owner_job, owner_job_v, $time); end
            checks = checks + 1;
            if (owner_corr !== owner_corr_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH owner_corr ref=%h var=%h (t=%0t)", owner_corr, owner_corr_v, $time); end
            checks = checks + 1;
            if (owner_region_phases !== owner_region_phases_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH owner_region_phases ref=%h var=%h (t=%0t)", owner_region_phases, owner_region_phases_v, $time); end
            checks = checks + 1;
            if (owner_descriptor_tags !== owner_descriptor_tags_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH owner_descriptor_tags ref=%h var=%h (t=%0t)", owner_descriptor_tags, owner_descriptor_tags_v, $time); end
            checks = checks + 1;
            if (owner_typed_descriptors !== owner_typed_descriptors_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH owner_typed_descriptors ref=%h var=%h (t=%0t)", owner_typed_descriptors, owner_typed_descriptors_v, $time); end
            checks = checks + 1;
            if (owner_written !== owner_written_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH owner_written ref=%h var=%h (t=%0t)", owner_written, owner_written_v, $time); end
            checks = checks + 1;
            if (owner_issued !== owner_issued_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH owner_issued ref=%h var=%h (t=%0t)", owner_issued, owner_issued_v, $time); end
            checks = checks + 1;
            if (owner_acked !== owner_acked_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH owner_acked ref=%h var=%h (t=%0t)", owner_acked, owner_acked_v, $time); end
            checks = checks + 1;
            if (owner_read_refs !== owner_read_refs_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH owner_read_refs ref=%h var=%h (t=%0t)", owner_read_refs, owner_read_refs_v, $time); end
            checks = checks + 1;
            if (read_credits !== read_credits_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH read_credits ref=%h var=%h (t=%0t)", read_credits, read_credits_v, $time); end
            checks = checks + 1;
            if (empty !== empty_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH empty ref=%h var=%h (t=%0t)", empty, empty_v, $time); end
            checks = checks + 1;
            if (fault !== fault_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH fault ref=%h var=%h (t=%0t)", fault, fault_v, $time); end
            checks = checks + 1;
            if (diagnostic_valid !== diagnostic_valid_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH diagnostic_valid ref=%h var=%h (t=%0t)", diagnostic_valid, diagnostic_valid_v, $time); end
            checks = checks + 1;
            if (diagnostic_code !== diagnostic_code_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH diagnostic_code ref=%h var=%h (t=%0t)", diagnostic_code, diagnostic_code_v, $time); end
            checks = checks + 1;
            if (diagnostic_tag !== diagnostic_tag_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH diagnostic_tag ref=%h var=%h (t=%0t)", diagnostic_tag, diagnostic_tag_v, $time); end
            checks = checks + 1;
            if (diagnostic_descriptor_tag !== diagnostic_descriptor_tag_v) begin errors = errors + 1; $display("TB_P10_OST_EQ: MISMATCH diagnostic_descriptor_tag ref=%h var=%h (t=%0t)", diagnostic_descriptor_tag, diagnostic_descriptor_tag_v, $time); end
        end
    end


    function [7: 0] f0byte;
        input integer px;
        input integer ln;
        begin
            f0byte = (px*29 + ln*11 + 8'h37) & 8'hff;
        end
    endfunction

    function [31: 0] wval;
        input integer px;
        input integer ln;
        input integer fmt;
        reg [7: 0] b;
        reg [15: 0] lo, hi;
        begin
            if (fmt == 0) begin
                b = f0byte(px,ln);
                wval = {{24{b[7]}}, b};
            end else begin
                hi = 16'hA500 + px[15: 0]*16'd3 + ln[15: 0];
                lo = 16'hB000 + px[15: 0]*16'd7 + ln[15: 0]*16'd13;
                wval = {hi, lo};
            end
        end
    endfunction

    function [15: 0] gpx_of;
        input integer px;
        begin
            gpx_of = g_origin + (px / g_tile_w) * g_w + (px % g_tile_w);
        end
    endfunction

    function [334: 0] mkdesc;
        input [15: 0] channels, base, hh, ww, yy, xx, th, tw, plane;
        input [8: 0] pixels;
        input [1: 0] fmt;
        input [11: 0] mask;
        input [31: 0] ctx, dst, drain_base;
        begin
            mkdesc = 335'd0;
            mkdesc[87: 72] = channels;
            mkdesc[103: 88] = base;
            mkdesc[119: 104] = hh;
            mkdesc[135: 120] = ww;
            mkdesc[151: 136] = yy;
            mkdesc[167: 152] = xx;
            mkdesc[183: 168] = th;
            mkdesc[199: 184] = tw;
            mkdesc[215: 200] = plane;
            mkdesc[224: 216] = pixels;
            mkdesc[226: 225] = fmt;
            mkdesc[238: 227] = mask;
            mkdesc[270: 239] = ctx;
            mkdesc[302: 271] = dst;
            mkdesc[334: 303] = drain_base;
        end
    endfunction

    task fail_msg(input [1023: 0] msg);
        begin
            errors = errors + 1;
            $display("TB_P10_OST_EQ:  MISMATCH %0s (t=%0t)", msg, $time);
        end
    endtask

    task reset_dut;
        begin
            @(negedge clk);
            rst_n = 0; ctl_valid = 0; ctl_rsp_ready = 0;
            write_valid = 0; drain_valid = 0; raw_write_valid = 0; raw_read_valid = 0;
            rsp_ready = 0; guard_failed = 0; guard_kill = 0;
            ctl_registry_valid = 0; ctl_backend_done = 0; ctl_backend_error = 0;
            ctl_external_refs_zero = 0;
            repeat (3) @(posedge clk); @(negedge clk); rst_n = 1;
            repeat (2) @(posedge clk);
        end
    endtask

    // exp_ok=1:  legal command with reply. exp_ok=0:  malformed -> fault, no reply.
    task ctl_send(input [2: 0] op, input [1: 0] tgt, input [63: 0] lease, input [63: 0] job,
                  input [31: 0] corr, input [31: 0] tag, input [31: 0] dtag,
                  input [334: 0] desc, input regv, input bdone, input berr,
                  input [31: 0] useful, input extz, input exp_ok, input [7: 0] exp_code);
        integer w;
        begin
            @(negedge clk);
            ctl_valid = 1; ctl_op = op; ctl_target = tgt;
            ctl_lease = lease; ctl_job = job; ctl_bank_corr = corr;
            ctl_tag = tag; ctl_descriptor_tag = dtag; ctl_descriptor = desc;
            ctl_registry_valid = regv; ctl_backend_done = bdone;
            ctl_backend_error = berr; ctl_backend_useful_bytes = useful;
            ctl_external_refs_zero = extz;
            #1;
            if (!exp_ok) begin
                checks = checks + 1;
                if (ctl_ready !== 1'b0) fail_msg("malformed ctl_ready");
                @(posedge clk);
                checks = checks + 1;
                if (obs_W !== 1'b1 && diagnostic_valid !== 1'b1) fail_msg("malformed obs_W");
                @(negedge clk); ctl_valid = 0;
                repeat (2) @(posedge clk); @(negedge clk);
                checks = checks + 1;
                if (fault !== 1'b1) fail_msg("malformed no fault");
                checks = checks + 1;
                if (diagnostic_code !== exp_code) begin
                    $display("TB_P10_OST_EQ:  diag code=%0d exp=%0d op=%0d", diagnostic_code, exp_code, op);
                    fail_msg("malformed diagnostic code");
                end
                checks = checks + 1;
                if (ctl_rsp_valid !== 1'b0) fail_msg("malformed reply");
            end else begin
                w = 0;
                while ((ctl_ready !== 1'b1) && (w < 30)) begin @(posedge clk); w = w + 1; end
                checks = checks + 1;
                if (ctl_ready !== 1'b1) begin
                    fail_msg("ctl_ready timeout");
                    @(negedge clk); ctl_valid = 0;
                end else begin
                    @(posedge clk); @(negedge clk); ctl_valid = 0;
                    w = 0;
                    while ((ctl_rsp_valid !== 1'b1) && (w < 30)) begin
                        @(posedge clk); w = w + 1;
                    end
                    @(negedge clk);
                    checks = checks + 1;
                    if (ctl_rsp_valid !== 1'b1) fail_msg("ctl reply timeout");
                    else begin
                        checks = checks + 1;
                        if (ctl_rsp_op !== op || ctl_rsp_target !== tgt || ctl_rsp_tag !== tag)
                            fail_msg("ctl reply identity");
                        checks = checks + 1;
                        if (ctl_rsp_lease !== lease || ctl_rsp_job !== job ||
                            ctl_rsp_bank_corr !== corr ||
                            ctl_rsp_descriptor_tag !== dtag)
                            fail_msg("ctl reply owner");
                        repeat ($unsigned($random(rnd)) % 2) @(negedge clk);
                        ctl_rsp_ready = 1; @(posedge clk); @(negedge clk);
                        ctl_rsp_ready = 0;
                    end
                end
            end
        end
    endtask

    task bind_bank(input [31: 0] tag);
        begin
            ctl_send(3'd0, 2'd0, LEASE, JOB, CORR, tag, 32'd0, 335'd0,
                     1'b1, 1'b0, 1'b0, 32'd0, 1'b0, 1'b1, 8'd0);
            checks = checks + 1;
            if (owner_bank_phase !== 2'd2) fail_msg("bank not ACTIVE");
            checks = checks + 1;
            if (owner_lease !== LEASE || owner_job !== JOB || owner_corr !== CORR)
                fail_msg("bank owner retained");
        end
    endtask

    task claim_typed(input integer tgt, input [334: 0] desc, input [31: 0] dtag,
                     input [31: 0] tag, input exp_ok, input [7: 0] exp_code);
        begin
            ctl_send(3'd1, tgt[1: 0], LEASE, JOB, CORR, tag, dtag, desc,
                     1'b1, 1'b0, 1'b0, 32'd0, 1'b0, exp_ok, exp_code);
            if (exp_ok) begin
                checks = checks + 1;
                if (owner_region_phases[tgt*4 +:  4] !== 4'd2) fail_msg("claim not FILL");
                checks = checks + 1;
                if (owner_descriptor_tags[tgt*32 +:  32] !== dtag) fail_msg("region tag");
            end
        end
    endtask

    task seal(input integer tgt, input [31: 0] dtag, input [31: 0] tag,
              input exp_ok, input [7: 0] exp_code);
        begin
            ctl_send(3'd2, tgt[1: 0], LEASE, JOB, CORR, tag, dtag, 335'd0,
                     1'b0, 1'b0, 1'b0, 32'd0, 1'b0, exp_ok, exp_code);
            if (exp_ok) begin
                checks = checks + 1;
                if (owner_region_phases[tgt*4 +:  4] !== 4'd5) fail_msg("seal not DRAIN");
            end
        end
    endtask

    task retire(input integer tgt, input [31: 0] dtag, input [31: 0] tag,
                input bdone, input berr, input [31: 0] useful,
                input exp_ok, input [7: 0] exp_code);
        begin
            ctl_send(3'd3, tgt[1: 0], LEASE, JOB, CORR, tag, dtag, 335'd0,
                     1'b0, bdone, berr, useful, 1'b0, exp_ok, exp_code);
            if (exp_ok) begin
                checks = checks + 1;
                if (owner_region_phases[tgt*4 +:  4] !== 4'd7) fail_msg("retire not RETIRED");
            end
        end
    endtask

    task release_region(input integer tgt, input [31: 0] dtag, input [31: 0] tag,
                        input exp_ok, input [7: 0] exp_code);
        begin
            ctl_send(3'd4, tgt[1: 0], LEASE, JOB, CORR, tag, dtag, 335'd0,
                     1'b0, 1'b0, 1'b0, 32'd0, 1'b0, exp_ok, exp_code);
            if (exp_ok) begin
                checks = checks + 1;
                if (owner_region_phases[tgt*4 +:  4] !== 4'd0) fail_msg("release not FREE");
            end
        end
    endtask

    task claim_raw(input integer tgt, input [31: 0] dtag, input [31: 0] tag,
                   input exp_ok, input [7: 0] exp_code);
        begin
            ctl_send(3'd5, tgt[1: 0], LEASE, JOB, CORR, tag, dtag, 335'd0,
                     1'b1, 1'b0, 1'b0, 32'd0, 1'b0, exp_ok, exp_code);
            if (exp_ok) begin
                checks = checks + 1;
                if (owner_region_phases[tgt*4 +:  4] !== 4'd10) fail_msg("raw claim not RAW_ACTIVE");
            end
        end
    endtask

    task release_raw(input integer tgt, input [31: 0] dtag, input [31: 0] tag,
                     input extz, input exp_ok, input [7: 0] exp_code);
        begin
            ctl_send(3'd6, tgt[1: 0], LEASE, JOB, CORR, tag, dtag, 335'd0,
                     1'b0, 1'b0, 1'b0, 32'd0, extz, exp_ok, exp_code);
            if (exp_ok) begin
                checks = checks + 1;
                if (owner_region_phases[tgt*4 +:  4] !== 4'd0) fail_msg("raw release not FREE");
            end
        end
    endtask

    task release_bank(input extz, input [31: 0] tag, input exp_ok, input [7: 0] exp_code);
        begin
            ctl_send(3'd7, 2'd0, LEASE, JOB, CORR, tag, 32'd0, 335'd0,
                     1'b0, 1'b0, 1'b0, 32'd0, extz, exp_ok, exp_code);
            if (exp_ok) begin
                checks = checks + 1;
                if (owner_bank_phase !== 2'd0) fail_msg("bank release not UNBOUND");
            end
        end
    endtask

    task typed_write(input integer tgt, input integer px, input [31: 0] tag,
                     input [1: 0] fmt, input [11: 0] mask, input [31: 0] ctx,
                     input [31: 0] dst, input [383: 0] value, input [11: 0] werr,
                     input exp_ready);
        integer w;
        begin
            @(negedge clk);
            write_valid = 1; write_target = tgt[1: 0];
            write_lease = LEASE; write_job = JOB; write_bank_corr = CORR;
            write_descriptor_tag = owner_descriptor_tags[tgt*32 +:  32];
            write_tag = tag; write_local_pixel = px[7: 0];
            write_global_pixel = gpx_of(px); write_format = fmt;
            write_lane_mask = mask; write_context_tag = ctx;
            write_destination_tag = dst; write_value = value; write_error = werr;
            #1;
            checks = checks + 1;
            if (write_ready !== exp_ready) begin
                $display("TB_P10_OST_EQ:  write pix=%0d ready=%0d exp=%0d", px, write_ready, exp_ready);
                fail_msg("write_ready mismatch");
            end
            if (write_ready) begin
                @(posedge clk); @(negedge clk); write_valid = 0;
            end else begin
                @(posedge clk); @(negedge clk); write_valid = 0;
            end
        end
    endtask

    task typed_write_good(input integer tgt, input integer px, input [31: 0] tag,
                          input integer fmt, input [11: 0] mask, input [383: 0] value,
                          input exp_ready);
        begin
            typed_write(tgt, px, tag, fmt[1: 0], mask, CTX, DST, value, 12'd0, exp_ready);
        end
    endtask

    function [383: 0] mkval;
        input integer px;
        input integer fmt;
        integer ln;
        begin
            mkval = 384'd0;
            for (ln = 0; ln < 12; ln = ln + 1)
                mkval[ln*32 +:  32] = wval(px, ln, fmt);
        end
    endfunction

    task typed_drain_good(input integer tgt, input integer px, input [31: 0] tag,
                          input integer fmt);
        integer w, ln;
        reg [31: 0] exp32;
        begin
            @(negedge clk);
            drain_valid = 1; drain_target = tgt[1: 0];
            drain_lease = LEASE; drain_job = JOB; drain_bank_corr = CORR;
            drain_descriptor_tag = owner_descriptor_tags[tgt*32 +:  32];
            drain_local_pixel = px[7: 0]; drain_tag = tag;
            #1;
            w = 0;
            while ((drain_ready !== 1'b1) && (w < 20)) begin @(posedge clk); w = w + 1; end
            checks = checks + 1;
            if (drain_ready !== 1'b1) fail_msg("drain_ready timeout");
            @(posedge clk); @(negedge clk); drain_valid = 0;
            w = 0;
            while ((rsp_valid !== 1'b1) && (w < 30)) begin @(posedge clk); w = w + 1; end
            @(negedge clk);
            checks = checks + 1;
            if (rsp_valid !== 1'b1) fail_msg("drain response timeout");
            else begin
                checks = checks + 1;
                if (rsp_is_raw !== 1'b0) fail_msg("typed rsp is_raw");
                checks = checks + 1;
                if (rsp_target !== tgt[1: 0] || rsp_tag !== tag ||
                    rsp_local_pixel !== px[7: 0] || rsp_global_pixel !== gpx_of(px))
                    fail_msg("typed rsp identity");
                checks = checks + 1;
                if (rsp_format !== fmt[1: 0] || rsp_lane_mask !== 12'hfff)
                    fail_msg("typed rsp geometry");
                checks = checks + 1;
                if (rsp_lease !== LEASE || rsp_job !== JOB || rsp_bank_corr !== CORR)
                    fail_msg("typed rsp owner");
                checks = checks + 1;
                if (rsp_context_tag !== CTX || rsp_destination_tag !== DST)
                    fail_msg("typed rsp ctx/dst");
                for (ln = 0; ln < 12; ln = ln + 1) begin
                    checks = checks + 1;
                    exp32 = wval(px, ln, fmt);
                    if (rsp_payload[ln*32 +:  32] !== exp32) begin
                        $display("TB_P10_OST_EQ:  rsp px=%0d lane=%0d got=%h exp=%h",
                                 px, ln, rsp_payload[ln*32 +:  32], exp32);
                        fail_msg("typed payload");
                    end
                end
                rsp_ready = 1; @(posedge clk); @(negedge clk); rsp_ready = 0;
            end
        end
    endtask

    task raw_write_word(input integer tgt, input integer unit, input integer row,
                        input [1: 0] be, input [15: 0] data, input [31: 0] tag,
                        input exp_ready);
        integer w;
        begin
            @(negedge clk);
            raw_write_valid = 1; raw_write_target = tgt[1: 0];
            raw_write_lease = LEASE; raw_write_job = JOB; raw_write_bank_corr = CORR;
            raw_write_descriptor_tag = owner_descriptor_tags[tgt*32 +:  32];
            raw_write_tag = tag; raw_write_unit = unit[4: 0];
            raw_write_row = row[9: 0]; raw_write_byte_enable = be; raw_write_data = data;
            #1;
            checks = checks + 1;
            if (raw_write_ready !== exp_ready) fail_msg("raw write_ready mismatch");
            if (raw_write_ready) @(posedge clk);
            @(negedge clk); raw_write_valid = 0;
        end
    endtask

    task raw_read_word(input integer tgt, input integer unit, input integer row,
                       input [31: 0] tag, input [15: 0] exp_data, input exp_ok);
        integer w;
        begin
            @(negedge clk);
            raw_read_valid = 1; raw_read_target = tgt[1: 0];
            raw_read_lease = LEASE; raw_read_job = JOB; raw_read_bank_corr = CORR;
            raw_read_descriptor_tag = owner_descriptor_tags[tgt*32 +:  32];
            raw_read_tag = tag; raw_read_unit = unit[4: 0]; raw_read_row = row[9: 0];
            #1;
            if (exp_ok) begin
                w = 0;
                while ((raw_read_ready !== 1'b1) && (w < 20)) begin @(posedge clk); w = w + 1; end
                checks = checks + 1;
                if (raw_read_ready !== 1'b1) fail_msg("raw read_ready timeout");
                @(posedge clk); @(negedge clk); raw_read_valid = 0;
                w = 0;
                while ((rsp_valid !== 1'b1) && (w < 30)) begin @(posedge clk); w = w + 1; end
                @(negedge clk);
                checks = checks + 1;
                if (rsp_valid !== 1'b1) fail_msg("raw response timeout");
                else begin
                    checks = checks + 1;
                    if (rsp_is_raw !== 1'b1 || rsp_target !== tgt[1: 0] ||
                        rsp_tag !== tag || rsp_raw_unit !== unit[4: 0] ||
                        rsp_raw_row !== row[9: 0]) fail_msg("raw rsp identity");
                    checks = checks + 1;
                    if (rsp_payload[15: 0] !== exp_data) begin
                        $display("TB_P10_OST_EQ:  raw unit=%0d row=%0d got=%h exp=%h",
                                 unit, row, rsp_payload[15: 0], exp_data);
                        fail_msg("raw payload");
                    end
                    rsp_ready = 1; @(posedge clk); @(negedge clk); rsp_ready = 0;
                end
            end else begin
                @(posedge clk);
                checks = checks + 1;
                if (obs_W !== 1'b1 && diagnostic_valid !== 1'b1) fail_msg("raw read obs");
                @(negedge clk); raw_read_valid = 0;
            end
        end
    endtask

    task setup_bind;
        begin
            reset_dut();
            bind_bank(32'hB1);
        end
    endtask

    initial begin
        rnd = 32'h0bad_c0de;
        $display("TB_P10_OST_EQ:  enter GG=%0d", GG);
        setup_bind();
        // ---------- region 0:  typed format 0, tile 1x4 ----------
        g_origin = 0; g_tile_w = 4; g_w = 4;
        claim_typed(0, mkdesc(16'd12, 16'd0, 16'd2, 16'd4, 16'd0, 16'd0,
                              16'd1, 16'd4, 16'd8, 9'd4, 2'd0, 12'hfff,
                              CTX, DST, 32'h100), 32'hD0, 32'hC1, 1'b1, 8'd0);
        for (i = 0; i < 4; i = i + 1)
            typed_write_good(0, i, 32'hE000 + i, 0, 12'hfff, mkval(i, 0), 1'b1);
        checks = checks + 1;
        if (owner_region_phases[0 +:  4] !== 4'd3) fail_msg("region0 not FULL");
        checks = checks + 1;
        if (owner_written[0 +:  9] !== 9'd4) fail_msg("region0 written");
        seal(0, 32'hD0, 32'hC2, 1'b1, 8'd0);
        for (i = 0; i < 4; i = i + 1)
            typed_drain_good(0, i, 32'h100 + i, 0);
        checks = checks + 1;
        if (owner_region_phases[0 +:  4] !== 4'd6) fail_msg("region0 not WAIT_DDR");
        checks = checks + 1;
        if (owner_read_refs[0 +:  2] !== 2'd0) fail_msg("region0 refs");
        retire(0, 32'hD0, 32'hC3, 1'b1, 1'b0, 32'd48, 1'b1, 8'd0);
        release_region(0, 32'hD0, 32'hC4, 1'b1, 8'd0);
        // ---------- region 1:  typed format 1, tile 2x2 ----------
        g_origin = 9; g_tile_w = 2; g_w = 8;
        claim_typed(1, mkdesc(16'd48, 16'd12, 16'd4, 16'd8, 16'd1, 16'd1,
                              16'd2, 16'd2, 16'd32, 9'd4, 2'd1, 12'hfff,
                              CTX, DST, 32'h200), 32'hD2, 32'hC5, 1'b1, 8'd0);
        for (i = 0; i < 4; i = i + 1)
            typed_write_good(1, i, 32'hF000 + i, 1, 12'hfff, mkval(i, 1), 1'b1);
        seal(1, 32'hD2, 32'hC6, 1'b1, 8'd0);
        for (i = 0; i < 4; i = i + 1)
            typed_drain_good(1, i, 32'h200 + i, 1);
        retire(1, 32'hD2, 32'hC7, 1'b1, 1'b0, 32'd192, 1'b1, 8'd0);
        release_region(1, 32'hD2, 32'hC8, 1'b1, 8'd0);
        // ---------- region 2:  raw byte enables ----------
        claim_raw(2, 32'hD3, 32'hC9, 1'b1, 8'd0);
        raw_write_word(2, 12, 256, 2'b01, 16'h1234, 32'h6001, 1'b1);
        raw_write_word(2, 12, 256, 2'b10, 16'hABCD, 32'h6002, 1'b1);
        raw_write_word(2, 13, 300, 2'b11, 16'hBEEF, 32'h6003, 1'b1);
        raw_read_word(2, 12, 256, 32'h6010, 16'hAB34, 1'b1);
        raw_read_word(2, 13, 300, 32'h6011, 16'hBEEF, 1'b1);
        release_raw(2, 32'hD3, 32'hCA, 1'b1, 1'b1, 8'd0);
        release_bank(32'hD3, 32'hCB0, 1'b1, 8'd0);
        bind_bank(32'hB2);
        // ---------- region 3:  raw + collision code 12 ----------
        claim_raw(3, 32'hD4, 32'hCB, 1'b1, 8'd0);
        raw_write_word(3, 24, 384, 2'b11, 16'h1111, 32'h6020, 1'b1);
        raw_read_word(3, 24, 384, 32'h6021, 16'h1111, 1'b1);
        // simultaneous raw write and raw read on the same word
        @(negedge clk);
        raw_write_valid = 1; raw_write_target = 2'd3;
        raw_write_lease = LEASE; raw_write_job = JOB; raw_write_bank_corr = CORR;
        raw_write_descriptor_tag = 32'hD4; raw_write_tag = 32'h6030;
        raw_write_unit = 5'd24; raw_write_row = 10'd400;
        raw_write_byte_enable = 2'b11; raw_write_data = 16'h2222;
        raw_read_valid = 1; raw_read_target = 2'd3;
        raw_read_lease = LEASE; raw_read_job = JOB; raw_read_bank_corr = CORR;
        raw_read_descriptor_tag = 32'hD4; raw_read_tag = 32'h6031;
        raw_read_unit = 5'd24; raw_read_row = 10'd400;
        @(posedge clk);
        checks = checks + 1;
        if (fault !== 1'b1) fail_msg("collision no fault");
        @(negedge clk); raw_write_valid = 0; raw_read_valid = 0;
        repeat (2) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (diagnostic_code !== 8'd12) begin
            $display("TB_P10_OST_EQ:  collision code=%0d", diagnostic_code);
            fail_msg("collision code");
        end
        // ---------- error code 2:  bad claim mask ----------
        setup_bind();
        claim_typed(0, mkdesc(16'd12, 16'd0, 16'd2, 16'd4, 16'd0, 16'd0,
                              16'd1, 16'd4, 16'd8, 9'd4, 2'd0, 12'h0ff,
                              CTX, DST, 32'h100), 32'hE0, 32'hD1, 1'b0, 8'd2);
        // ---------- error code 1:  claim before bind ----------
        reset_dut();
        claim_typed(0, mkdesc(16'd12, 16'd0, 16'd2, 16'd4, 16'd0, 16'd0,
                              16'd1, 16'd4, 16'd8, 9'd4, 2'd0, 12'hfff,
                              CTX, DST, 32'h100), 32'hE1, 32'hD2, 1'b0, 8'd1);
        // ---------- error code 3:  typed write owner mismatch ----------
        setup_bind();
        g_origin = 0; g_tile_w = 1; g_w = 4;
        claim_typed(0, mkdesc(16'd12, 16'd0, 16'd1, 16'd4, 16'd0, 16'd0,
                              16'd1, 16'd1, 16'd4, 9'd1, 2'd0, 12'hfff,
                              CTX, DST, 32'h100), 32'hE2, 32'hD3, 1'b1, 8'd0);
        @(negedge clk);
        write_valid = 1; write_target = 2'd0;
        write_lease = LEASE; write_job = JOB; write_bank_corr = CORR;
        write_descriptor_tag = 32'hDEAD; // mismatch
        write_tag = 32'hE300; write_local_pixel = 8'd0;
        write_global_pixel = 16'd0; write_format = 2'd0; write_lane_mask = 12'hfff;
        write_context_tag = CTX; write_destination_tag = DST;
        write_value = mkval(0, 0); write_error = 12'd0;
        @(posedge clk);
        checks = checks + 1;
        if (fault !== 1'b1) fail_msg("write owner no fault");
        @(negedge clk); write_valid = 0;
        repeat (2) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (diagnostic_code !== 8'd3) fail_msg("write owner code");
        // ---------- error code 4:  typed write order ----------
        setup_bind();
        g_origin = 0; g_tile_w = 1; g_w = 4;
        claim_typed(0, mkdesc(16'd12, 16'd0, 16'd1, 16'd4, 16'd0, 16'd0,
                              16'd1, 16'd1, 16'd4, 9'd1, 2'd0, 12'hfff,
                              CTX, DST, 32'h100), 32'hE4, 32'hD4, 1'b1, 8'd0);
        typed_write_good(0, 1, 32'hE400, 0, 12'hfff, mkval(0, 0), 1'b0);
        repeat (3) @(posedge clk);
        checks = checks + 1;
        if (diagnostic_code !== 8'd4) fail_msg("write order code");
        // ---------- error code 5:  lane error ----------
        setup_bind();
        g_origin = 0; g_tile_w = 1; g_w = 4;
        claim_typed(0, mkdesc(16'd12, 16'd0, 16'd1, 16'd4, 16'd0, 16'd0,
                              16'd1, 16'd1, 16'd4, 9'd1, 2'd0, 12'hfff,
                              CTX, DST, 32'h100), 32'hE5, 32'hD5, 1'b1, 8'd0);
        typed_write(0, 0, 32'hE500, 2'd0, 12'hfff, CTX, DST, mkval(0, 0),
                    12'h001, 1'b0);
        repeat (3) @(posedge clk);
        checks = checks + 1;
        if (diagnostic_code !== 8'd5) fail_msg("lane error code");
        // ---------- error code 6:  format0 extension ----------
        setup_bind();
        g_origin = 0; g_tile_w = 1; g_w = 4;
        claim_typed(0, mkdesc(16'd12, 16'd0, 16'd1, 16'd4, 16'd0, 16'd0,
                              16'd1, 16'd1, 16'd4, 9'd1, 2'd0, 12'hfff,
                              CTX, DST, 32'h100), 32'hE6, 32'hD6, 1'b1, 8'd0);
        typed_write(0, 0, 32'hE600, 2'd0, 12'hfff, CTX, DST,
                    {12{32'h0000_017f}}, 12'd0, 1'b0);
        repeat (3) @(posedge clk);
        checks = checks + 1;
        if (diagnostic_code !== 8'd6) fail_msg("extension code");
        // ---------- error code 7:  drain owner mismatch ----------
        setup_bind();
        g_origin = 0; g_tile_w = 1; g_w = 4;
        claim_typed(0, mkdesc(16'd12, 16'd0, 16'd1, 16'd4, 16'd0, 16'd0,
                              16'd1, 16'd1, 16'd4, 9'd1, 2'd0, 12'hfff,
                              CTX, DST, 32'h100), 32'hE7, 32'hD7, 1'b1, 8'd0);
        typed_write_good(0, 0, 32'hE700, 0, 12'hfff, mkval(0, 0), 1'b1);
        seal(0, 32'hE7, 32'hE7A, 1'b1, 8'd0);
        @(negedge clk);
        drain_valid = 1; drain_target = 2'd0;
        drain_lease = LEASE; drain_job = JOB; drain_bank_corr = CORR;
        drain_descriptor_tag = 32'hBAD0; drain_local_pixel = 8'd0;
        drain_tag = 32'h100;
        @(posedge clk);
        checks = checks + 1;
        if (fault !== 1'b1) fail_msg("drain owner no fault");
        @(negedge clk); drain_valid = 0;
        repeat (2) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (diagnostic_code !== 8'd7) fail_msg("drain owner code");
        // ---------- error code 8:  drain order/tag ----------
        setup_bind();
        g_origin = 0; g_tile_w = 1; g_w = 4;
        claim_typed(0, mkdesc(16'd12, 16'd0, 16'd1, 16'd4, 16'd0, 16'd0,
                              16'd1, 16'd1, 16'd4, 9'd1, 2'd0, 12'hfff,
                              CTX, DST, 32'h100), 32'hE8, 32'hD8, 1'b1, 8'd0);
        typed_write_good(0, 0, 32'hE800, 0, 12'hfff, mkval(0, 0), 1'b1);
        seal(0, 32'hE8, 32'hE8A, 1'b1, 8'd0);
        @(negedge clk);
        drain_valid = 1; drain_target = 2'd0;
        drain_lease = LEASE; drain_job = JOB; drain_bank_corr = CORR;
        drain_descriptor_tag = 32'hE8; drain_local_pixel = 8'd0;
        drain_tag = 32'h101; // expected 0x100
        @(posedge clk);
        checks = checks + 1;
        if (fault !== 1'b1) fail_msg("drain order no fault");
        @(negedge clk); drain_valid = 0;
        repeat (2) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (diagnostic_code !== 8'd8) fail_msg("drain order code");
        // ---------- error code 11:  RETIRE certificate ----------
        setup_bind();
        g_origin = 0; g_tile_w = 1; g_w = 4;
        claim_typed(0, mkdesc(16'd12, 16'd0, 16'd1, 16'd4, 16'd0, 16'd0,
                              16'd1, 16'd1, 16'd4, 9'd1, 2'd0, 12'hfff,
                              CTX, DST, 32'h100), 32'hE9, 32'hD9, 1'b1, 8'd0);
        typed_write_good(0, 0, 32'hE900, 0, 12'hfff, mkval(0, 0), 1'b1);
        seal(0, 32'hE9, 32'hE9A, 1'b1, 8'd0);
        typed_drain_good(0, 0, 32'h100, 0);
        retire(0, 32'hE9, 32'hE9B, 1'b1, 1'b0, 32'd47, 1'b0, 8'd11);
        // ---------- error code 9:  raw write payload ----------
        setup_bind();
        claim_raw(2, 32'hEA, 32'hDA, 1'b1, 8'd0);
        raw_write_word(2, 12, 256, 2'b00, 16'h1234, 32'hEA00, 1'b0);
        repeat (2) @(posedge clk);
        checks = checks + 1;
        if (diagnostic_code !== 8'd9) fail_msg("raw write payload code");
        // ---------- error code 10:  raw read payload ----------
        setup_bind();
        claim_raw(2, 32'hEB, 32'hDB, 1'b1, 8'd0);
        raw_read_word(2, 0, 0, 32'hEB00, 16'h0, 1'b0);
        repeat (2) @(posedge clk);
        checks = checks + 1;
        if (diagnostic_code !== 8'd10) fail_msg("raw read payload code");
        // ---------- error code 1:  BANK_RELEASE with budgeted region ----------
        setup_bind();
        claim_typed(0, mkdesc(16'd12, 16'd0, 16'd1, 16'd4, 16'd0, 16'd0,
                              16'd1, 16'd1, 16'd4, 9'd1, 2'd0, 12'hfff,
                              CTX, DST, 32'h100), 32'hEC, 32'hDC, 1'b1, 8'd0);
        release_bank(1'b1, 32'hEC0, 1'b0, 8'd1);
        // ---------- GG1 guard freeze ----------
        if (GG == 1) begin
            setup_bind();
            claim_raw(2, 32'hED, 32'hDD, 1'b1, 8'd0);
            guard_failed = 1;
            repeat (2) @(posedge clk); @(negedge clk);
            checks = checks + 1;
            if (ctl_ready !== 1'b0 || write_ready !== 1'b0 || raw_write_ready !== 1'b0)
                fail_msg("guard F not freezing");
            guard_failed = 0;
            repeat (2) @(posedge clk); @(negedge clk);
            checks = checks + 1;
            if (raw_write_ready !== 1'b1) fail_msg("guard F no resume");
            guard_kill = 1;
            repeat (2) @(posedge clk); @(negedge clk);
            checks = checks + 1;
            if (rsp_valid !== 1'b0 || ctl_ready !== 1'b0 || raw_write_ready !== 1'b0)
                fail_msg("guard K not gating");
            reset_dut();
        end
        checks = checks + 1;
        if (max_credits > 3) begin
            $display("TB_P10_OST_EQ:  max_credits=%0d", max_credits);
            fail_msg("read_credits exceeded 3");
        end
        if (errors == 0)
            $display("TB_P10_OST_EQ:  PASS checks=%0d errors=0 (GG=%0d)", checks, GG);
        else
            $display("TB_P10_OST_EQ:  FAIL checks=%0d errors=%0d (GG=%0d)", checks, errors, GG);
        $finish;
    end

    initial begin
        #50000000;
        $display("TB_P10_OST_EQ:  FAIL watchdog");
        $fatal(1);
    end
endmodule
