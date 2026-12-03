// C3 M1B28: finite source transport owner, ONE full64DPB source pool.
// Mandatory common synchronous active-low reset; defined binary inputs.
// No response FIFO/copy stage, private reset/abort, DMA/CRC/layout proof or
// numeric/MAC/output completion is provided here. Trusted flags and generation
// are atomically published upstream and retained through RELEASE_ACK.
//
// W uses public packets/trusted flags/wrapper registers ONLY. W/O suppress
// physical CE/public handshakes immediately and latch a terminal fault.
// Current W/O NEVER drive core inputs; registered fault_q does. First-W/O
// hidden private acceptance/capture/pop is allowed even with physical CE0.
// Failed payload is invalid: no retry/release/resume, mandatory common reset.
// Reset aborts validity, never memory contents. See C3 M1B39T refinement.
// Consumer ready must come from registered capacity, not current public valid.
module eits_p10_source_hub_c3 (
    input wire clk,
    input wire rst_n,
    input wire [1:0] pool_mode_known,
    input wire [1:0] pool_mode_load,
    input wire [1:0] pool_lease_active,
    input wire [1:0] pool_loaded,
    input wire [127:0] pool_generation,

    input wire ctl_valid,
    output wire ctl_ready,
    input wire [1:0] ctl_op,
    input wire ctl_pool,
    input wire [1:0] ctl_kind,
    input wire [63:0] ctl_lease,
    input wire [63:0] ctl_job,
    input wire [31:0] ctl_corr,
    input wire [15:0] ctl_expected_rsp,
    input wire [31:0] ctl_base_tag,
    input wire [3:0] ctl_dw_oh,
    input wire [4:0] ctl_dw_ow,
    input wire ctl_dw_sh2,
    input wire ctl_dw_sw2,
    input wire [11:0] ctl_dw_tail_valid,
    input wire ctl_stem_gray,
    input wire ctl_ocr_edge8,
    input wire ctl_dense_packed_s1,
    output wire ctl_rsp_valid,
    input wire ctl_rsp_ready,
    output wire [1:0] ctl_rsp_type,
    output wire ctl_rsp_pool,
    output wire [1:0] ctl_rsp_kind,
    output wire [63:0] ctl_rsp_lease,
    output wire [63:0] ctl_rsp_job,
    output wire [31:0] ctl_rsp_corr,

    input wire dense_req_valid,
    output wire dense_req_ready,
    input wire dense_req_pool,
    input wire [63:0] dense_req_lease,
    input wire [63:0] dense_req_job,
    input wire [1:0] dense_req_depth_a,
    input wire [1:0] dense_req_depth_b,
    input wire [9:0] dense_req_row_a,
    input wire [9:0] dense_req_row_b,
    input wire [3:0] dense_req_selector,
    input wire dense_req_packed_s1,
    input wire [15:0] dense_req_tail_valid,
    input wire [31:0] dense_req_tag,

    output wire rsp_valid,
    input wire rsp_ready,
    output wire [1:0] rsp_kind,
    output wire rsp_pool,
    output wire [63:0] rsp_lease,
    output wire [63:0] rsp_job,
    output wire [127:0] rsp_shared,
    output wire [1535:0] rsp_dw,
    output wire [15:0] rsp_dense_tail_valid,
    output wire [11:0] rsp_dw_tail_valid,
    output wire [3:0] rsp_y,
    output wire [4:0] rsp_x,
    output wire [5:0] rsp_k_block,
    output wire rsp_first,
    output wire rsp_last,
    output wire rsp_gray,
    output wire rsp_edge8,
    output wire [31:0] rsp_tag,

    input wire load_valid,
    output wire load_ready,
    input wire load_pool,
    input wire [63:0] load_lease,
    input wire [63:0] load_a_ce,
    input wire [639:0] load_a_row,
    input wire [127:0] load_a_byte_enable,
    input wire [1023:0] load_a_write_data,

    input wire cancel_valid,
    input wire cancel_pool,
    input wire [63:0] cancel_lease,
    input wire [63:0] cancel_job,
    output wire fault,
    output wire [3:0] fault_code,
    // Raw full-pool DO has NO semantic valid/loaded identity. Never consume it
    // in place of rsp; LOAD/reset/unread data remain unqualified.
    output wire [1023:0] raw_native_a_read_data,
    output wire [1023:0] raw_native_b_read_data
);

    wire unused_guard_obs_W;
    wire unused_guard_obs_O;
    wire unused_guard_obs_local_sticky;
    wire [7:0] unused_guard_obs_current_code;
    wire [1:0] unused_guard_obs_record_origin;
    wire [4:0] unused_guard_obs_record_available;
    wire [31:0] unused_guard_obs_transaction_tag;
    wire [31:0] unused_guard_obs_context_tag;
    wire [31:0] unused_guard_obs_source_tag;
    wire [31:0] unused_guard_obs_destination_tag;
    wire [11:0] unused_guard_obs_lane_error;
    wire unused_guard_candidate_ctl_ready;
    wire unused_guard_candidate_ctl_rsp_valid;
    wire unused_guard_candidate_dense_ready;
    wire unused_guard_candidate_rsp_valid;
    wire unused_guard_candidate_load_ready;
    wire [63:0] unused_guard_candidate_native_a_ce;
    wire [63:0] unused_guard_candidate_native_b_ce;
    wire [639:0] unused_guard_candidate_native_a_row;
    wire [639:0] unused_guard_candidate_native_b_row;
    wire [127:0] unused_guard_candidate_native_a_byte_enable;
    wire [63:0] unused_guard_candidate_native_a_write_enable;
    wire unused_guard_owner_valid;
    wire [1:0] unused_guard_owner_kind;
    wire unused_guard_owner_pool;
    wire [63:0] unused_guard_owner_lease;
    wire [63:0] unused_guard_owner_job;
    wire [31:0] unused_guard_owner_corr;
    wire [15:0] unused_guard_owner_expected;
    wire [15:0] unused_guard_owner_requests;
    wire [15:0] unused_guard_owner_responses;
    wire [3:0] unused_guard_client_fault;
    wire [3:0] unused_guard_client_activity;
    wire [7:0] unused_guard_client_pool_busy;
    // C15B9RAW outputs are deliberately unused by the legacy wrapper.
    wire unused_guard_raw_ctl_ready;
    wire unused_guard_raw_ctl_rsp_valid;
    wire [1:0] unused_guard_raw_ctl_rsp_type;
    wire unused_guard_raw_ctl_rsp_pool;
    wire [1:0] unused_guard_raw_ctl_rsp_kind;
    wire [63:0] unused_guard_raw_ctl_rsp_lease;
    wire [63:0] unused_guard_raw_ctl_rsp_job;
    wire [31:0] unused_guard_raw_ctl_rsp_corr;
    wire unused_guard_raw_dense_ready;
    wire unused_guard_raw_rsp_valid;
    wire [1:0] unused_guard_raw_rsp_kind;
    wire unused_guard_raw_rsp_pool;
    wire [63:0] unused_guard_raw_rsp_lease;
    wire [63:0] unused_guard_raw_rsp_job;
    wire [127:0] unused_guard_raw_rsp_shared;
    wire [15:0] unused_guard_raw_rsp_tail;
    wire [31:0] unused_guard_raw_rsp_tag;
    wire unused_guard_raw_load_ready;
    wire [63:0] unused_guard_raw_native_a_ce;
    wire [63:0] unused_guard_raw_native_a_wrea;
    wire [63:0] unused_guard_raw_native_b_ce;
    wire [639:0] unused_guard_raw_native_a_row;
    wire [639:0] unused_guard_raw_native_b_row;
    wire [127:0] unused_guard_raw_native_a_byte_enable;
    wire [1023:0] unused_guard_raw_native_a_write_data;
    wire [63:0] unused_guard_actual_native_a_ce;
    wire [63:0] unused_guard_actual_native_a_wrea;
    wire [63:0] unused_guard_actual_native_b_ce;
    wire [639:0] unused_guard_actual_native_a_row;
    wire [639:0] unused_guard_actual_native_b_row;
    wire [127:0] unused_guard_actual_native_a_byte_enable;
    wire [1023:0] unused_guard_actual_native_a_write_data;
    wire [1:0] unused_guard_actual_mode_known;
    wire [1:0] unused_guard_actual_mode_load;
    wire [895:0] unused_guard_actual_native_a_address;
    wire [895:0] unused_guard_actual_native_b_address;
    eits_p10_source_hub_guarded_c3 #(.GLOBAL_GUARD(1'b0)) u_guarded (
        .clk(clk),
        .rst_n(rst_n),
        .pool_mode_known(pool_mode_known),
        .pool_mode_load(pool_mode_load),
        .pool_lease_active(pool_lease_active),
        .pool_loaded(pool_loaded),
        .pool_generation(pool_generation),
        .ctl_valid(ctl_valid),
        .ctl_ready(ctl_ready),
        .ctl_op(ctl_op),
        .ctl_pool(ctl_pool),
        .ctl_kind(ctl_kind),
        .ctl_lease(ctl_lease),
        .ctl_job(ctl_job),
        .ctl_corr(ctl_corr),
        .ctl_expected_rsp(ctl_expected_rsp),
        .ctl_base_tag(ctl_base_tag),
        .ctl_dw_oh(ctl_dw_oh),
        .ctl_dw_ow(ctl_dw_ow),
        .ctl_dw_sh2(ctl_dw_sh2),
        .ctl_dw_sw2(ctl_dw_sw2),
        .ctl_dw_tail_valid(ctl_dw_tail_valid),
        .ctl_stem_gray(ctl_stem_gray),
        .ctl_ocr_edge8(ctl_ocr_edge8),
        .ctl_dense_packed_s1(ctl_dense_packed_s1),
        .ctl_rsp_valid(ctl_rsp_valid),
        .ctl_rsp_ready(ctl_rsp_ready),
        .ctl_rsp_type(ctl_rsp_type),
        .ctl_rsp_pool(ctl_rsp_pool),
        .ctl_rsp_kind(ctl_rsp_kind),
        .ctl_rsp_lease(ctl_rsp_lease),
        .ctl_rsp_job(ctl_rsp_job),
        .ctl_rsp_corr(ctl_rsp_corr),
        .dense_req_valid(dense_req_valid),
        .dense_req_ready(dense_req_ready),
        .dense_req_pool(dense_req_pool),
        .dense_req_lease(dense_req_lease),
        .dense_req_job(dense_req_job),
        .dense_req_depth_a(dense_req_depth_a),
        .dense_req_depth_b(dense_req_depth_b),
        .dense_req_row_a(dense_req_row_a),
        .dense_req_row_b(dense_req_row_b),
        .dense_req_selector(dense_req_selector),
        .dense_req_packed_s1(dense_req_packed_s1),
        .dense_req_tail_valid(dense_req_tail_valid),
        .dense_req_tag(dense_req_tag),
        .rsp_valid(rsp_valid),
        .rsp_ready(rsp_ready),
        .rsp_kind(rsp_kind),
        .rsp_pool(rsp_pool),
        .rsp_lease(rsp_lease),
        .rsp_job(rsp_job),
        .rsp_shared(rsp_shared),
        .rsp_dw(rsp_dw),
        .rsp_dense_tail_valid(rsp_dense_tail_valid),
        .rsp_dw_tail_valid(rsp_dw_tail_valid),
        .rsp_y(rsp_y),
        .rsp_x(rsp_x),
        .rsp_k_block(rsp_k_block),
        .rsp_first(rsp_first),
        .rsp_last(rsp_last),
        .rsp_gray(rsp_gray),
        .rsp_edge8(rsp_edge8),
        .rsp_tag(rsp_tag),
        .load_valid(load_valid),
        .load_ready(load_ready),
        .load_pool(load_pool),
        .load_lease(load_lease),
        .load_a_ce(load_a_ce),
        .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable),
        .load_a_write_data(load_a_write_data),
        .cancel_valid(cancel_valid),
        .cancel_pool(cancel_pool),
        .cancel_lease(cancel_lease),
        .cancel_job(cancel_job),
        .fault(fault),
        .fault_code(fault_code),
        .raw_native_a_read_data(raw_native_a_read_data),
        .raw_native_b_read_data(raw_native_b_read_data),
        .guard_failed(1'b0),
        .guard_kill(1'b0),
        .obs_W(unused_guard_obs_W),
        .obs_O(unused_guard_obs_O),
        .obs_local_sticky(unused_guard_obs_local_sticky),
        .obs_current_code(unused_guard_obs_current_code),
        .obs_record_origin(unused_guard_obs_record_origin),
        .obs_record_available(unused_guard_obs_record_available),
        .obs_transaction_tag(unused_guard_obs_transaction_tag),
        .obs_context_tag(unused_guard_obs_context_tag),
        .obs_source_tag(unused_guard_obs_source_tag),
        .obs_destination_tag(unused_guard_obs_destination_tag),
        .obs_lane_error(unused_guard_obs_lane_error),
        .candidate_ctl_ready(unused_guard_candidate_ctl_ready),
        .candidate_ctl_rsp_valid(unused_guard_candidate_ctl_rsp_valid),
        .candidate_dense_ready(unused_guard_candidate_dense_ready),
        .candidate_rsp_valid(unused_guard_candidate_rsp_valid),
        .candidate_load_ready(unused_guard_candidate_load_ready),
        .candidate_native_a_ce(unused_guard_candidate_native_a_ce),
        .candidate_native_b_ce(unused_guard_candidate_native_b_ce),
        .candidate_native_a_row(unused_guard_candidate_native_a_row),
        .candidate_native_b_row(unused_guard_candidate_native_b_row),
        .candidate_native_a_byte_enable(unused_guard_candidate_native_a_byte_enable),
        .candidate_native_a_write_enable(unused_guard_candidate_native_a_write_enable),
        .owner_valid(unused_guard_owner_valid),
        .owner_kind(unused_guard_owner_kind),
        .owner_pool(unused_guard_owner_pool),
        .owner_lease(unused_guard_owner_lease),
        .owner_job(unused_guard_owner_job),
        .owner_corr(unused_guard_owner_corr),
        .owner_expected(unused_guard_owner_expected),
        .owner_requests(unused_guard_owner_requests),
        .owner_responses(unused_guard_owner_responses),
        .client_fault(unused_guard_client_fault),
        .client_activity(unused_guard_client_activity),
        .client_pool_busy(unused_guard_client_pool_busy),
        .raw_ctl_ready(unused_guard_raw_ctl_ready),
        .raw_ctl_rsp_valid(unused_guard_raw_ctl_rsp_valid),
        .raw_ctl_rsp_type(unused_guard_raw_ctl_rsp_type),
        .raw_ctl_rsp_pool(unused_guard_raw_ctl_rsp_pool),
        .raw_ctl_rsp_kind(unused_guard_raw_ctl_rsp_kind),
        .raw_ctl_rsp_lease(unused_guard_raw_ctl_rsp_lease),
        .raw_ctl_rsp_job(unused_guard_raw_ctl_rsp_job),
        .raw_ctl_rsp_corr(unused_guard_raw_ctl_rsp_corr),
        .raw_dense_ready(unused_guard_raw_dense_ready),
        .raw_rsp_valid(unused_guard_raw_rsp_valid),
        .raw_rsp_kind(unused_guard_raw_rsp_kind),
        .raw_rsp_pool(unused_guard_raw_rsp_pool),
        .raw_rsp_lease(unused_guard_raw_rsp_lease),
        .raw_rsp_job(unused_guard_raw_rsp_job),
        .raw_rsp_shared(unused_guard_raw_rsp_shared),
        .raw_rsp_tail(unused_guard_raw_rsp_tail),
        .raw_rsp_tag(unused_guard_raw_rsp_tag),
        .raw_load_ready(unused_guard_raw_load_ready),
        .raw_native_a_ce(unused_guard_raw_native_a_ce),
        .raw_native_a_wrea(unused_guard_raw_native_a_wrea),
        .raw_native_b_ce(unused_guard_raw_native_b_ce),
        .raw_native_a_row(unused_guard_raw_native_a_row),
        .raw_native_b_row(unused_guard_raw_native_b_row),
        .raw_native_a_byte_enable(unused_guard_raw_native_a_byte_enable),
        .raw_native_a_write_data(unused_guard_raw_native_a_write_data),
        .actual_native_a_ce(unused_guard_actual_native_a_ce),
        .actual_native_a_wrea(unused_guard_actual_native_a_wrea),
        .actual_native_b_ce(unused_guard_actual_native_b_ce),
        .actual_native_a_row(unused_guard_actual_native_a_row),
        .actual_native_b_row(unused_guard_actual_native_b_row),
        .actual_native_a_byte_enable(unused_guard_actual_native_a_byte_enable),
        .actual_native_a_write_data(unused_guard_actual_native_a_write_data),
        .actual_mode_known(unused_guard_actual_mode_known),
        .actual_mode_load(unused_guard_actual_mode_load),
        .actual_native_a_address(unused_guard_actual_native_a_address),
        .actual_native_b_address(unused_guard_actual_native_b_address)
    );
endmodule

// C3 M1B28: finite source transport owner, ONE full64DPB source pool.
// Mandatory common synchronous active-low reset; defined binary inputs.
// No response FIFO/copy stage, private reset/abort, DMA/CRC/layout proof or
// numeric/MAC/output completion is provided here. Trusted flags and generation
// are atomically published upstream and retained through RELEASE_ACK.
//
// W uses public packets/trusted flags/wrapper registers ONLY. W/O suppress
// physical CE/public handshakes immediately and latch a terminal fault.
// Current W/O NEVER drive core inputs; registered fault_q does. First-W/O
// hidden private acceptance/capture/pop is allowed even with physical CE0.
// Failed payload is invalid: no retry/release/resume, mandatory common reset.
// Reset aborts validity, never memory contents. See C3 M1B39T refinement.
// Consumer ready must come from registered capacity, not current public valid.
// C15B9RAW output-only seam; existing legacy ABI and datapath stay unchanged.
// Actual contract docs/contracts.md [491754:502577], 10823B/61LF:
// SHA256 01ea2fcceb4d8f799d5cbe245d77117f8b7560f3f79408a5a8de82a87eadb383.
// Whole contract 502577B/1917LF:
// SHA256 cfc64e66e470054d89c699369c39b378052eca17834797cdd3640d8550651830.
// Hub baseline inverse 52269B/1054LF:
// SHA256 e4c2c540c3ec65e644b95566ed6193c278884969792d0583d5e745e48bb3abbc.
// Raw means before current wrapper W/O/K, not before intrinsic core guards.
// New aliases never drive old logic. Owner-absent and CE0 payload is stale,
// nonsemantic; these ports do not mint identities, loaded proof or leases.
// Unit0 is the LS slice: row10, byte-enable2, data16, native address14.
// Full adapter/registry/publication and delayed O10 accounting remain OPEN.
/* verilator lint_off DECLFILENAME */
module eits_p10_source_hub_guarded_c3 #(parameter GLOBAL_GUARD = 1'b0) (
    input wire clk,
    input wire rst_n,
    input wire [1:0] pool_mode_known,
    input wire [1:0] pool_mode_load,
    input wire [1:0] pool_lease_active,
    input wire [1:0] pool_loaded,
    input wire [127:0] pool_generation,

    input wire ctl_valid,
    output wire ctl_ready,
    input wire [1:0] ctl_op,
    input wire ctl_pool,
    input wire [1:0] ctl_kind,
    input wire [63:0] ctl_lease,
    input wire [63:0] ctl_job,
    input wire [31:0] ctl_corr,
    input wire [15:0] ctl_expected_rsp,
    input wire [31:0] ctl_base_tag,
    input wire [3:0] ctl_dw_oh,
    input wire [4:0] ctl_dw_ow,
    input wire ctl_dw_sh2,
    input wire ctl_dw_sw2,
    input wire [11:0] ctl_dw_tail_valid,
    input wire ctl_stem_gray,
    input wire ctl_ocr_edge8,
    input wire ctl_dense_packed_s1,
    output wire ctl_rsp_valid,
    input wire ctl_rsp_ready,
    output wire [1:0] ctl_rsp_type,
    output wire ctl_rsp_pool,
    output wire [1:0] ctl_rsp_kind,
    output wire [63:0] ctl_rsp_lease,
    output wire [63:0] ctl_rsp_job,
    output wire [31:0] ctl_rsp_corr,

    input wire dense_req_valid,
    output wire dense_req_ready,
    input wire dense_req_pool,
    input wire [63:0] dense_req_lease,
    input wire [63:0] dense_req_job,
    input wire [1:0] dense_req_depth_a,
    input wire [1:0] dense_req_depth_b,
    input wire [9:0] dense_req_row_a,
    input wire [9:0] dense_req_row_b,
    input wire [3:0] dense_req_selector,
    input wire dense_req_packed_s1,
    input wire [15:0] dense_req_tail_valid,
    input wire [31:0] dense_req_tag,

    output wire rsp_valid,
    input wire rsp_ready,
    output wire [1:0] rsp_kind,
    output wire rsp_pool,
    output wire [63:0] rsp_lease,
    output wire [63:0] rsp_job,
    output reg [127:0] rsp_shared,
    output reg [1535:0] rsp_dw,
    output reg [15:0] rsp_dense_tail_valid,
    output reg [11:0] rsp_dw_tail_valid,
    output reg [3:0] rsp_y,
    output reg [4:0] rsp_x,
    output reg [5:0] rsp_k_block,
    output reg rsp_first,
    output reg rsp_last,
    output reg rsp_gray,
    output reg rsp_edge8,
    output reg [31:0] rsp_tag,

    input wire load_valid,
    output wire load_ready,
    input wire load_pool,
    input wire [63:0] load_lease,
    input wire [63:0] load_a_ce,
    input wire [639:0] load_a_row,
    input wire [127:0] load_a_byte_enable,
    input wire [1023:0] load_a_write_data,

    input wire cancel_valid,
    input wire cancel_pool,
    input wire [63:0] cancel_lease,
    input wire [63:0] cancel_job,
    output wire fault,
    output wire [3:0] fault_code,
    // Raw full-pool DO has NO semantic valid/loaded identity. Never consume it
    // in place of rsp; LOAD/reset/unread data remain unqualified.
    output wire [1023:0] raw_native_a_read_data,
    output wire [1023:0] raw_native_b_read_data,
    input wire guard_failed,
    input wire guard_kill,
    output wire obs_W,
    output wire obs_O,
    output wire obs_local_sticky,
    output wire [7:0] obs_current_code,
    output reg [1:0] obs_record_origin,
    output reg [4:0] obs_record_available,
    output reg [31:0] obs_transaction_tag,
    output reg [31:0] obs_context_tag,
    output reg [31:0] obs_source_tag,
    output reg [31:0] obs_destination_tag,
    output wire [11:0] obs_lane_error,
    output wire candidate_ctl_ready,
    output wire candidate_ctl_rsp_valid,
    output wire candidate_dense_ready,
    output wire candidate_rsp_valid,
    output wire candidate_load_ready,
    output wire [63:0] candidate_native_a_ce,
    output wire [63:0] candidate_native_b_ce,
    output wire [639:0] candidate_native_a_row,
    output wire [639:0] candidate_native_b_row,
    output wire [127:0] candidate_native_a_byte_enable,
    output wire [63:0] candidate_native_a_write_enable,
    output wire owner_valid,
    output wire [1:0] owner_kind,
    output wire owner_pool,
    output wire [63:0] owner_lease,
    output wire [63:0] owner_job,
    output wire [31:0] owner_corr,
    output wire [15:0] owner_expected,
    output wire [15:0] owner_requests,
    output wire [15:0] owner_responses,
    output wire [3:0] client_fault,
    output wire [3:0] client_activity,
    output wire [7:0] client_pool_busy,
    // EXACT36 appended C15B9RAW outputs; order follows the actual table.
    output wire raw_ctl_ready,
    output wire raw_ctl_rsp_valid,
    output wire [1:0] raw_ctl_rsp_type,
    output wire raw_ctl_rsp_pool,
    output wire [1:0] raw_ctl_rsp_kind,
    output wire [63:0] raw_ctl_rsp_lease,
    output wire [63:0] raw_ctl_rsp_job,
    output wire [31:0] raw_ctl_rsp_corr,
    output wire raw_dense_ready,
    output wire raw_rsp_valid,
    output wire [1:0] raw_rsp_kind,
    output wire raw_rsp_pool,
    output wire [63:0] raw_rsp_lease,
    output wire [63:0] raw_rsp_job,
    output wire [127:0] raw_rsp_shared,
    output wire [15:0] raw_rsp_tail,
    output wire [31:0] raw_rsp_tag,
    output wire raw_load_ready,
    output wire [63:0] raw_native_a_ce,
    output wire [63:0] raw_native_a_wrea,
    output wire [63:0] raw_native_b_ce,
    output wire [639:0] raw_native_a_row,
    output wire [639:0] raw_native_b_row,
    output wire [127:0] raw_native_a_byte_enable,
    output wire [1023:0] raw_native_a_write_data,
    output wire [63:0] actual_native_a_ce,
    output wire [63:0] actual_native_a_wrea,
    output wire [63:0] actual_native_b_ce,
    output wire [639:0] actual_native_a_row,
    output wire [639:0] actual_native_b_row,
    output wire [127:0] actual_native_a_byte_enable,
    output wire [1023:0] actual_native_a_write_data,
    output wire [1:0] actual_mode_known,
    output wire [1:0] actual_mode_load,
    output wire [895:0] actual_native_a_address,
    output wire [895:0] actual_native_b_address
);
/* verilator lint_on DECLFILENAME */    localparam [2:0] P_EMPTY=3'd0, P_BOUND=3'd1, P_RUN=3'd2,
        P_DRAIN=3'd3, P_DONE_ACK=3'd4, P_RELEASE=3'd5, P_RELEASE_ACK=3'd6;
    localparam [1:0] K_DENSE=2'd0, K_DW=2'd1, K_STEM=2'd2, K_OCR=2'd3;
    localparam [1:0] C_BIND=2'd0, C_START=2'd1, C_RELEASE=2'd2;
    localparam [1:0] R_DONE=2'd2, R_RELEASE=2'd3;
    reg [2:0] phase_q;
    reg owner_valid_q;
    reg [1:0] kind_q;
    reg pool_q;
    reg [63:0] lease_q, job_q;
    reg [15:0] expected_q;
    reg [31:0] corr_q, base_q;
    reg [3:0] oh_q;
    reg [4:0] ow_q;
    reg sh2_q, sw2_q, gray_q, edge8_q, packed_s1_q;
    reg [11:0] dw_tail_q;
    reg [15:0] requests_q, responses_q;
    reg reply_valid_q;
    reg [1:0] reply_type_q, reply_kind_q;
    reg reply_pool_q;
    reg [63:0] reply_lease_q, reply_job_q;
    reg [31:0] reply_corr_q;
    reg fault_q;
    reg [3:0] fault_code_q;

    wire [1:0] owner_mask = owner_valid_q ? (pool_q ? 2'b10 : 2'b01) : 2'b00;
    wire [63:0] owner_unit_mask = pool_q ? 64'hffffffff00000000 : 64'h00000000ffffffff;
    wire [63:0] owner_generation = pool_q ? pool_generation[127:64] : pool_generation[63:0];
    wire [63:0] bind_generation = ctl_pool ? pool_generation[127:64] : pool_generation[63:0];
    wire [63:0] load_generation = load_pool ? pool_generation[127:64] : pool_generation[63:0];
    wire [1:0] trusted_compute = pool_mode_known & ~pool_mode_load;
    wire [1:0] trusted_load = pool_mode_known & pool_mode_load;
    wire owner_generation_match, bind_generation_match, load_generation_match;
    wire ctl_lease_match, ctl_job_match, ctl_corr_match;
    wire dense_lease_match, dense_job_match, cancel_lease_match, cancel_job_match;
    eits_p10_identity_equal_c3 #(.PAIR_TREE(GLOBAL_GUARD)) owner_generation_cmp (.lhs(owner_generation), .rhs(lease_q), .equal(owner_generation_match));
    eits_p10_identity_equal_c3 #(.PAIR_TREE(GLOBAL_GUARD)) bind_generation_cmp (.lhs(bind_generation), .rhs(ctl_lease), .equal(bind_generation_match));
    eits_p10_identity_equal_c3 #(.PAIR_TREE(GLOBAL_GUARD)) load_generation_cmp (.lhs(load_generation), .rhs(load_lease), .equal(load_generation_match));
    eits_p10_identity_equal_c3 #(.PAIR_TREE(GLOBAL_GUARD)) ctl_lease_cmp (.lhs(ctl_lease), .rhs(lease_q), .equal(ctl_lease_match));
    eits_p10_identity_equal_c3 #(.PAIR_TREE(GLOBAL_GUARD)) ctl_job_cmp (.lhs(ctl_job), .rhs(job_q), .equal(ctl_job_match));
    eits_p10_identity_equal_c3 #(.WIDTH(32), .PAIR_TREE(GLOBAL_GUARD)) ctl_corr_cmp (.lhs(ctl_corr), .rhs(corr_q), .equal(ctl_corr_match));
    eits_p10_identity_equal_c3 #(.PAIR_TREE(GLOBAL_GUARD)) dense_lease_cmp (.lhs(dense_req_lease), .rhs(lease_q), .equal(dense_lease_match));
    eits_p10_identity_equal_c3 #(.PAIR_TREE(GLOBAL_GUARD)) dense_job_cmp (.lhs(dense_req_job), .rhs(job_q), .equal(dense_job_match));
    eits_p10_identity_equal_c3 #(.PAIR_TREE(GLOBAL_GUARD)) cancel_lease_cmp (.lhs(cancel_lease), .rhs(lease_q), .equal(cancel_lease_match));
    eits_p10_identity_equal_c3 #(.PAIR_TREE(GLOBAL_GUARD)) cancel_job_cmp (.lhs(cancel_job), .rhs(job_q), .equal(cancel_job_match));
    wire owner_bad /* synthesis syn_keep = 1 */ = owner_valid_q && (!pool_lease_active[pool_q]
        || !pool_loaded[pool_q] || !trusted_compute[pool_q] || !owner_generation_match);
    wire ctl_matches = owner_valid_q && ctl_pool==pool_q && ctl_kind==kind_q
        && ctl_lease_match && ctl_job_match && ctl_corr_match;

    // Bounded shift/add count. Legal DW N1..128 permits a short equivalent
    // no-wrap predicate; OH/OW checks below still reject malformed geometry.
    wire [8:0] bind_dw_pixels =
        (ctl_dw_oh[0] ? {4'b0,ctl_dw_ow} : 9'd0)
        + (ctl_dw_oh[1] ? {3'b0,ctl_dw_ow,1'b0} : 9'd0)
        + (ctl_dw_oh[2] ? {2'b0,ctl_dw_ow,2'b0} : 9'd0)
        + (ctl_dw_oh[3] ? {1'b0,ctl_dw_ow,3'b0} : 9'd0);
    wire [7:0] bind_dw_tag_room = 8'd128-bind_dw_pixels[7:0];
    wire bind_dw_tag_valid = !( &ctl_base_tag[31:7])
        || ({1'b0,ctl_base_tag[6:0]} <= bind_dw_tag_room);
    wire bind_stem_tag_valid = ctl_base_tag<=32'hffffff80;
    wire bind_ocr_tag_valid = ctl_base_tag
        <= (ctl_ocr_edge8 ? 32'hfffffff8 : 32'hfffffff0);
    wire bind_shape_ok = ctl_kind==K_DENSE
        || (ctl_kind==K_DW && ctl_dw_oh>=4'd1 && ctl_dw_oh<=4'd8
            && ctl_dw_ow>=5'd1 && ctl_dw_ow<=5'd16
            && ctl_expected_rsp=={7'b0,bind_dw_pixels} && bind_dw_tag_valid)
        || (ctl_kind==K_STEM && ctl_expected_rsp==(ctl_stem_gray ? 16'd128 : 16'd256)
            && bind_stem_tag_valid)
        || (ctl_kind==K_OCR && ctl_expected_rsp==(ctl_ocr_edge8 ? 16'd320 : 16'd640)
            && bind_ocr_tag_valid);
    wire bind_ok = ctl_expected_rsp!=16'd0 && bind_shape_ok
        && pool_lease_active[ctl_pool] && pool_loaded[ctl_pool]
        && trusted_compute[ctl_pool] && bind_generation_match;
    reg ctl_bad /* synthesis syn_keep = 1 */;
    generate if (GLOBAL_GUARD) begin : g_ctl_parallel
        // Full identity is independent of phase/BIND selection. This preserves
        // every malformed binary packet and the original code2 priority.
        (* syn_keep=1 *) wire ctl_identity_bad=ctl_valid
            && ((ctl_op==C_START)||(ctl_op==C_RELEASE)) && !ctl_matches;
        (* syn_keep=1 *) wire ctl_lifecycle_bad=ctl_valid && (
               ((ctl_op==C_BIND)
                && (phase_q!=P_EMPTY || owner_valid_q || !bind_ok))
            || ((ctl_op==C_START) && phase_q!=P_BOUND)
            || ((ctl_op==C_RELEASE) && phase_q!=P_RELEASE)
            || (ctl_op==2'd3));
        always @* begin
            ctl_bad=ctl_identity_bad || ctl_lifecycle_bad;
        end
    end else begin : g_ctl_legacy
    always @* begin
        ctl_bad=1'b0;
        if (ctl_valid) begin
            case (ctl_op)
                C_BIND: ctl_bad=phase_q!=P_EMPTY || owner_valid_q || !bind_ok;
                C_START: ctl_bad=phase_q!=P_BOUND || !ctl_matches;
                C_RELEASE: ctl_bad=phase_q!=P_RELEASE || !ctl_matches;
                default: ctl_bad=1'b1;
            endcase
        end
    end
    end endgenerate
    wire [16:0] requests_next = {1'b0,requests_q}+17'd1;
    wire unused_requests_next_carry=requests_next[16];
    wire [16:0] responses_next = {1'b0,responses_q}+17'd1;
    wire dense_selector_ok = packed_s1_q || dense_req_selector<=4'd1;
    wire dense_bad;
    generate
        if (GLOBAL_GUARD) begin : g_dense_guard_tree
            // M1B105T: full unsigned16 ordering; high two-bit group wins.
            // q<e iff widened(q+1)<=e and no carry. Counter update stays17.
            wire [7:0] count_eq_pair /* synthesis syn_keep = 1 */;
            wire [7:0] count_lt_pair /* synthesis syn_keep = 1 */;
            wire [3:0] count_eq4 /* synthesis syn_keep = 1 */;
            wire [3:0] count_lt4 /* synthesis syn_keep = 1 */;
            wire [1:0] count_eq8 /* synthesis syn_keep = 1 */;
            wire [1:0] count_lt8 /* synthesis syn_keep = 1 */;
            wire count_ok /* synthesis syn_keep = 1 */;
            genvar count_pair, count_merge4, count_merge8;
            for (count_pair=0;count_pair<8;count_pair=count_pair+1) begin : g_count_pair
                assign count_eq_pair[count_pair]=requests_q[count_pair*2 +: 2]
                    ==expected_q[count_pair*2 +: 2];
                assign count_lt_pair[count_pair]=requests_q[count_pair*2 +: 2]
                    <expected_q[count_pair*2 +: 2];
            end
            for (count_merge4=0;count_merge4<4;count_merge4=count_merge4+1) begin : g_count_merge4
                assign count_eq4[count_merge4]=count_eq_pair[count_merge4*2+1]
                    && count_eq_pair[count_merge4*2];
                assign count_lt4[count_merge4]=count_lt_pair[count_merge4*2+1]
                    ||(count_eq_pair[count_merge4*2+1] && count_lt_pair[count_merge4*2]);
            end
            for (count_merge8=0;count_merge8<2;count_merge8=count_merge8+1) begin : g_count_merge8
                assign count_eq8[count_merge8]=count_eq4[count_merge8*2+1]
                    && count_eq4[count_merge8*2];
                assign count_lt8[count_merge8]=count_lt4[count_merge8*2+1]
                    ||(count_eq4[count_merge8*2+1] && count_lt4[count_merge8*2]);
            end
            assign count_ok=count_lt8[1]||(count_eq8[1] && count_lt8[0]);
            wire unused_count_low_eq=count_eq8[0];
            wire [6:0] dense_field_leaves /* synthesis syn_keep = 1 */;
            wire [1:0] dense_field_groups /* synthesis syn_keep = 1 */;
            wire dense_fields_ok /* synthesis syn_keep = 1 */;
            wire dense_ids_ok /* synthesis syn_keep = 1 */;
            wire dense_packet_bad /* synthesis syn_keep = 1 */;
            assign dense_field_leaves[0]=phase_q==P_RUN;
            assign dense_field_leaves[1]=owner_valid_q;
            assign dense_field_leaves[2]=kind_q==K_DENSE;
            assign dense_field_leaves[3]=dense_req_pool==pool_q;
            assign dense_field_leaves[4]=dense_req_packed_s1==packed_s1_q;
            assign dense_field_leaves[5]=dense_selector_ok;
            assign dense_field_leaves[6]=count_ok;
            assign dense_field_groups[0]=&dense_field_leaves[3:0];
            assign dense_field_groups[1]=&dense_field_leaves[6:4];
            assign dense_fields_ok=&dense_field_groups;
            assign dense_ids_ok=dense_lease_match && dense_job_match;
            assign dense_packet_bad=dense_req_valid && !(dense_fields_ok && dense_ids_ok);
            assign dense_bad=dense_packet_bad;
        end else begin : g_dense_guard_legacy
            assign dense_bad=dense_req_valid && (phase_q!=P_RUN || !owner_valid_q
                || kind_q!=K_DENSE || dense_req_pool!=pool_q || !dense_lease_match
                || !dense_job_match || dense_req_packed_s1!=packed_s1_q
                || !dense_selector_ok || requests_next>{1'b0,expected_q} || requests_next[16]);
        end
    endgenerate
    wire [63:0] load_unit_mask = load_pool ? 64'hffffffff00000000 : 64'h00000000ffffffff;
    wire [63:0] load_masks_ok;
    genvar mask_unit;
    generate for (mask_unit=0; mask_unit<64; mask_unit=mask_unit+1) begin : g_load_mask
        assign load_masks_ok[mask_unit]=!load_a_ce[mask_unit]
            || (|load_a_byte_enable[mask_unit*2 +: 2]);
    end endgenerate
    wire load_packet_ok = pool_lease_active[load_pool] && trusted_load[load_pool]
        && !pool_loaded[load_pool] && load_generation_match
        && !(owner_valid_q && load_pool==pool_q)
        && (|load_a_ce) && !(|(load_a_ce & ~load_unit_mask)) && (&load_masks_ok);
    wire load_bad /* synthesis syn_keep = 1 */ = load_valid ? !load_packet_ok : (|load_a_ce);
    wire cancel_matches = owner_valid_q && cancel_pool==pool_q
        && cancel_lease_match && cancel_job_match;
    wire W_now /* synthesis syn_keep = 1 */;
    generate
        if (GLOBAL_GUARD) begin : g_public_cause_tree
            wire packet_cause_group /* synthesis syn_keep = 1 */;
            assign packet_cause_group=owner_bad||ctl_bad||dense_bad||load_bad;
            assign W_now=packet_cause_group||cancel_valid;
        end else begin : g_public_cause_legacy
            assign W_now=owner_bad||ctl_bad||dense_bad||load_bad||cancel_valid;
        end
    endgenerate
    wire G = fault_q || W_now;
    wire wrapper_run = rst_n && !G;
    wire external_failed = GLOBAL_GUARD && guard_failed;
    wire external_stop = GLOBAL_GUARD && (guard_failed || guard_kill);
    wire core_run = rst_n && !fault_q && !external_failed;

    // This candidate is independent of client outputs/O/public-ready. Its
    // selected formatter may issue first CE on this same START edge.
    wire start_candidate = core_run && ctl_valid && ctl_op==C_START
        && phase_q==P_BOUND && owner_valid_q && !reply_valid_q;
    wire dense_core_valid = core_run && dense_req_valid && phase_q==P_RUN
        && owner_valid_q && kind_q==K_DENSE;
    wire [1:0] core_mode_known = pool_mode_known & {2{!fault_q && !external_failed}};
    wire [1:0] core_mode_load = pool_mode_load;
    wire [3:0] c_fault, c_rsp_valid, c_rsp_pool, c_busy, unused_cmd_ready;
    wire [1:0] c_pool_busy [0:3];
    wire [63:0] c_a_ce [0:3], c_b_ce [0:3];
    wire [639:0] c_a_row [0:3], c_b_row [0:3];
    wire [127:0] c_a_be [0:3];
    wire [1023:0] c_a_data [0:3];
    wire [1:0] unused_effective_known [0:3], unused_effective_load [0:3];
    wire [3:0] core_rsp_ready;
    genvar client;
    generate for (client=0; client<4; client=client+1) begin : g_ready
        assign core_rsp_ready[client]=core_run && owner_valid_q
            && phase_q==P_RUN && kind_q==client[1:0] && rsp_ready;
    end endgenerate
    wire reader_req_ready;
    wire [127:0] reader_vector, stem_vector, ocr_vector;
    wire [15:0] reader_tail;
    wire [31:0] reader_tag, dw_tag, stem_tag, ocr_tag;
    wire [1535:0] dw_vector;
    wire [11:0] dw_tail;
    wire [3:0] dw_y;
    wire [4:0] dw_x;
    wire stem_gray, stem_k, stem_first, stem_last;
    wire [2:0] stem_y;
    wire [3:0] stem_x;
    wire ocr_edge8, ocr_first, ocr_last;
    wire [3:0] ocr_x;
    wire [5:0] ocr_k;
    assign c_busy[0]=|c_pool_busy[0];
    assign unused_cmd_ready[0]=1'b1; // Dense START has no core command.

    eits_source_vector_reader_core u_reader (
        .clk(clk), .rst_n(rst_n), .pool_mode_known(core_mode_known), .pool_mode_load(core_mode_load),
        .load_a_ce(64'b0), .load_a_row(640'b0), .load_a_byte_enable(128'b0), .load_a_write_data(1024'b0),
        .req_valid(dense_core_valid), .req_ready(reader_req_ready), .req_pool(dense_req_pool),
        .req_depth_a(dense_req_depth_a), .req_depth_b(dense_req_depth_b),
        .req_row_a(dense_req_row_a), .req_row_b(dense_req_row_b), .req_selector(dense_req_selector),
        .req_packed_s1(packed_s1_q), .req_tail_valid(dense_req_tail_valid), .req_tag(dense_req_tag),
        .rsp_valid(c_rsp_valid[0]), .rsp_ready(core_rsp_ready[0]), .rsp_vector(reader_vector),
        .rsp_pool(c_rsp_pool[0]), .rsp_tail_valid(reader_tail), .rsp_tag(reader_tag),
        .pool_busy(c_pool_busy[0]), .fault(c_fault[0]),
        .effective_mode_known(unused_effective_known[0]), .effective_mode_load(unused_effective_load[0]),
        .native_a_ce(c_a_ce[0]), .native_a_row(c_a_row[0]), .native_a_byte_enable(c_a_be[0]),
        .native_a_write_data(c_a_data[0]), .native_a_read_data(raw_native_a_read_data),
        .native_b_ce(c_b_ce[0]), .native_b_row(c_b_row[0]), .native_b_read_data(raw_native_b_read_data)
    );
    // Accepted DW BIND already validates and freezes all command fields.
    eits_p10_dw_row_formatter_core_c3 #(.TRUSTED_CAPTURED_COMMAND(1'b1)) u_dw (
        .clk(clk), .rst_n(rst_n), .pool_mode_known(core_mode_known), .pool_mode_load(core_mode_load),
        .load_a_ce(64'b0), .load_a_row(640'b0), .load_a_byte_enable(128'b0), .load_a_write_data(1024'b0),
        .cmd_valid(start_candidate && kind_q==K_DW), .cmd_ready(unused_cmd_ready[1]), .cmd_pool(pool_q),
        .cmd_oh(oh_q), .cmd_ow(ow_q), .cmd_stride_h2(sh2_q), .cmd_stride_w2(sw2_q),
        .cmd_tail_valid(dw_tail_q), .cmd_base_tag(base_q),
        .rsp_valid(c_rsp_valid[1]), .rsp_ready(core_rsp_ready[1]), .rsp_activation(dw_vector),
        .rsp_pool(c_rsp_pool[1]), .rsp_pixel_y(dw_y), .rsp_pixel_x(dw_x),
        .rsp_tail_valid(dw_tail), .rsp_tag(dw_tag), .pool_busy(c_pool_busy[1]),
        .busy(c_busy[1]), .fault(c_fault[1]),
        .effective_mode_known(unused_effective_known[1]), .effective_mode_load(unused_effective_load[1]),
        .native_a_ce(c_a_ce[1]), .native_a_row(c_a_row[1]), .native_a_byte_enable(c_a_be[1]),
        .native_a_write_data(c_a_data[1]), .native_a_read_data(raw_native_a_read_data),
        .native_b_ce(c_b_ce[1]), .native_b_row(c_b_row[1]), .native_b_read_data(raw_native_b_read_data)
    );
    eits_stem_row_formatter_core u_stem (
        .clk(clk), .rst_n(rst_n), .pool_mode_known(core_mode_known), .pool_mode_load(core_mode_load),
        .load_a_ce(64'b0), .load_a_row(640'b0), .load_a_byte_enable(128'b0), .load_a_write_data(1024'b0),
        .cmd_valid(start_candidate && kind_q==K_STEM), .cmd_ready(unused_cmd_ready[2]),
        .cmd_pool(pool_q), .cmd_gray(gray_q), .cmd_base_tag(base_q),
        .rsp_valid(c_rsp_valid[2]), .rsp_ready(core_rsp_ready[2]), .rsp_activation(stem_vector),
        .rsp_pool(c_rsp_pool[2]), .rsp_gray(stem_gray), .rsp_pixel_y(stem_y), .rsp_pixel_x(stem_x),
        .rsp_k_block(stem_k), .rsp_first(stem_first), .rsp_last(stem_last), .rsp_tag(stem_tag),
        .pool_busy(c_pool_busy[2]), .busy(c_busy[2]), .fault(c_fault[2]),
        .effective_mode_known(unused_effective_known[2]), .effective_mode_load(unused_effective_load[2]),
        .native_a_ce(c_a_ce[2]), .native_a_row(c_a_row[2]), .native_a_byte_enable(c_a_be[2]),
        .native_a_write_data(c_a_data[2]), .native_a_read_data(raw_native_a_read_data),
        .native_b_ce(c_b_ce[2]), .native_b_row(c_b_row[2]), .native_b_read_data(raw_native_b_read_data)
    );
    eits_ocr_chunk_formatter_core u_ocr (
        .clk(clk), .rst_n(rst_n), .pool_mode_known(core_mode_known), .pool_mode_load(core_mode_load),
        .load_a_ce(64'b0), .load_a_row(640'b0), .load_a_byte_enable(128'b0), .load_a_write_data(1024'b0),
        .cmd_valid(start_candidate && kind_q==K_OCR), .cmd_ready(unused_cmd_ready[3]),
        .cmd_pool(pool_q), .cmd_edge8(edge8_q), .cmd_base_tag(base_q),
        .rsp_valid(c_rsp_valid[3]), .rsp_ready(core_rsp_ready[3]), .rsp_activation(ocr_vector),
        .rsp_pool(c_rsp_pool[3]), .rsp_edge8(ocr_edge8), .rsp_pixel(ocr_x), .rsp_k_block(ocr_k),
        .rsp_first(ocr_first), .rsp_last(ocr_last), .rsp_tag(ocr_tag),
        .pool_busy(c_pool_busy[3]), .busy(c_busy[3]), .fault(c_fault[3]),
        .effective_mode_known(unused_effective_known[3]), .effective_mode_load(unused_effective_load[3]),
        .native_a_ce(c_a_ce[3]), .native_a_row(c_a_row[3]), .native_a_byte_enable(c_a_be[3]),
        .native_a_write_data(c_a_data[3]), .native_a_read_data(raw_native_a_read_data),
        .native_b_ce(c_b_ce[3]), .native_b_row(c_b_row[3]), .native_b_read_data(raw_native_b_read_data)
    );

    reg [63:0] selected_a_ce, selected_b_ce;
    reg [639:0] selected_a_row, selected_b_row;
    reg selected_rsp_valid, selected_rsp_pool, selected_cmd_idle;
    always @* begin
        selected_a_ce=64'b0; selected_b_ce=64'b0;
        selected_a_row=640'b0; selected_b_row=640'b0;
        selected_rsp_valid=1'b0; selected_rsp_pool=1'b0; selected_cmd_idle=1'b0;
        rsp_shared=128'b0; rsp_dw=1536'b0;
        rsp_dense_tail_valid=16'b0; rsp_dw_tail_valid=12'b0;
        rsp_y=4'b0; rsp_x=5'b0; rsp_k_block=6'b0;
        rsp_first=1'b0; rsp_last=1'b0; rsp_gray=1'b0; rsp_edge8=1'b0; rsp_tag=32'b0;
        case (kind_q)
            K_DENSE: begin
                selected_a_ce=c_a_ce[0]; selected_b_ce=c_b_ce[0];
                selected_a_row=c_a_row[0]; selected_b_row=c_b_row[0];
                selected_rsp_valid=c_rsp_valid[0]; selected_rsp_pool=c_rsp_pool[0];
                selected_cmd_idle=1'b1;
                rsp_shared=reader_vector; rsp_dense_tail_valid=reader_tail; rsp_tag=reader_tag;
            end
            K_DW: begin
                selected_a_ce=c_a_ce[1]; selected_b_ce=c_b_ce[1];
                selected_a_row=c_a_row[1]; selected_b_row=c_b_row[1];
                selected_rsp_valid=c_rsp_valid[1]; selected_rsp_pool=c_rsp_pool[1];
                selected_cmd_idle=!(|c_pool_busy[1]);
                rsp_dw=dw_vector; rsp_dw_tail_valid=dw_tail; rsp_y=dw_y; rsp_x=dw_x; rsp_tag=dw_tag;
            end
            K_STEM: begin
                selected_a_ce=c_a_ce[2]; selected_b_ce=c_b_ce[2];
                selected_a_row=c_a_row[2]; selected_b_row=c_b_row[2];
                selected_rsp_valid=c_rsp_valid[2]; selected_rsp_pool=c_rsp_pool[2];
                selected_cmd_idle=!(|c_pool_busy[2]);
                rsp_shared=stem_vector; rsp_y={1'b0,stem_y}; rsp_x={1'b0,stem_x};
                rsp_k_block={5'b0,stem_k}; rsp_first=stem_first; rsp_last=stem_last;
                rsp_gray=stem_gray; rsp_tag=stem_tag;
            end
            K_OCR: begin
                selected_a_ce=c_a_ce[3]; selected_b_ce=c_b_ce[3];
                selected_a_row=c_a_row[3]; selected_b_row=c_b_row[3];
                selected_rsp_valid=c_rsp_valid[3]; selected_rsp_pool=c_rsp_pool[3];
                selected_cmd_idle=!(|c_pool_busy[3]);
                rsp_shared=ocr_vector; rsp_x={1'b0,ocr_x}; rsp_k_block=ocr_k;
                rsp_first=ocr_first; rsp_last=ocr_last; rsp_edge8=ocr_edge8; rsp_tag=ocr_tag;
            end
            default: begin end
        endcase
    end
    // No observation below is consumed by G or any current core input.
    wire [3:0] c_activity, c_observation_bad;
    wire client_phase_allowed = phase_q==P_RUN || phase_q==P_DRAIN || start_candidate;
    generate for (client=0; client<4; client=client+1) begin : g_observe
        wire allowed = owner_valid_q && kind_q==client[1:0] && client_phase_allowed;
        assign c_activity[client]=c_busy[client] || (|c_pool_busy[client])
            || c_rsp_valid[client] || (|c_a_ce[client]) || (|c_b_ce[client]);
        assign c_observation_bad[client]=c_fault[client] || (!allowed && c_activity[client])
            || (allowed && ((|(c_pool_busy[client] & ~owner_mask))
                || (|(c_a_ce[client] & ~owner_unit_mask))
                || (|(c_b_ce[client] & ~owner_unit_mask)) || (|c_a_be[client])));
    end endgenerate
    wire response_bad = owner_valid_q && selected_rsp_valid
        && (phase_q!=P_RUN || selected_rsp_pool!=pool_q
            || responses_next>{1'b0,expected_q} || responses_next[16]
            || (kind_q==K_DENSE && responses_q>=requests_q));
    wire O_now = (|c_observation_bad) || response_bad;
    wire local_public_run = wrapper_run && !O_now;
    wire public_run = local_public_run && !external_stop;
    // The declared idle statuses imply no CE in these held cores. Include
    // the original CE explicitly: an observed read edge is never completion.
    // No activity implies formatter active=0; public_run also implies every
    // core fault=0. Do not send duplicated cmd_ready fault cones into control.
    wire all_quiescent = rst_n && !(|c_fault) && !(|c_activity);
    assign fault=rst_n && (G || O_now || external_stop);
    wire [3:0] immediate_code = owner_bad ? 4'd1 : ctl_bad ? 4'd2
        : dense_bad ? 4'd3 : load_bad ? 4'd4
        : cancel_valid ? (cancel_matches ? 4'd5 : 4'd6) : O_now ? 4'd7 : 4'd0;
    assign fault_code=!rst_n ? 4'd0 : (fault_q ? fault_code_q : immediate_code);

    reg ctl_eligible;
    always @* begin
        ctl_eligible=1'b0;
        case (ctl_op)
            C_BIND: ctl_eligible=phase_q==P_EMPTY && !owner_valid_q && bind_ok && all_quiescent;
            C_START: ctl_eligible=phase_q==P_BOUND && ctl_matches && selected_cmd_idle;
            C_RELEASE: ctl_eligible=phase_q==P_RELEASE && ctl_matches && all_quiescent;
            default: begin end
        endcase
    end
    assign ctl_ready=public_run && !reply_valid_q && ctl_eligible;
    wire ctl_accept=ctl_valid && ctl_ready;
    // Under EMPTY/owner0/BIND/bind_ok/all_quiescent, owner_bad, ctl_bad,
    // response_bad and O are zero, and dense_bad equals dense_req_valid.
    // This is exactly ctl_accept&&BIND without an old-owner identity cone.
    wire bind_fire=rst_n && !fault_q && ctl_valid && ctl_op==C_BIND
        && phase_q==P_EMPTY && !owner_valid_q && !reply_valid_q
        && bind_ok && all_quiescent && !dense_req_valid && !load_bad && !cancel_valid;
    wire start_fire=ctl_accept && ctl_op==C_START;
    wire release_fire=ctl_accept && ctl_op==C_RELEASE;
    assign ctl_rsp_valid=public_run && reply_valid_q;
    assign ctl_rsp_type=reply_type_q;
    assign ctl_rsp_pool=reply_pool_q;
    assign ctl_rsp_kind=reply_kind_q;
    assign ctl_rsp_lease=reply_lease_q;
    assign ctl_rsp_job=reply_job_q;
    assign ctl_rsp_corr=reply_corr_q;
    wire reply_pop=ctl_rsp_valid && ctl_rsp_ready;
    assign dense_req_ready=public_run && owner_valid_q && kind_q==K_DENSE
        && phase_q==P_RUN && requests_q<expected_q && reader_req_ready;
    wire dense_accept=dense_req_valid && dense_req_ready;
    assign rsp_valid=public_run && owner_valid_q && phase_q==P_RUN && selected_rsp_valid;
    assign rsp_kind=kind_q;
    assign rsp_pool=pool_q;
    assign rsp_lease=lease_q;
    assign rsp_job=job_q;
    wire response_accept=rsp_valid && rsp_ready;
    wire publish_done=public_run && phase_q==P_DRAIN && responses_q==expected_q
        && (kind_q!=K_DENSE || requests_q==expected_q)
        && all_quiescent && !reply_valid_q;

    // Central LOAD: candidate does not use O or public ready. Observations
    // see original client CE; the final physical CE alone consumes O.
    wire load_candidate=wrapper_run && load_valid && load_packet_ok;
    assign load_ready=public_run && load_packet_ok;
    wire [63:0] candidate_a_ce, candidate_b_ce;
    wire [639:0] physical_a_row, physical_b_row;
    wire [127:0] physical_a_be;
    wire [1023:0] physical_a_data;
    genvar physical_pool;
    genvar physical_unit;
    generate for (physical_pool=0; physical_pool<2; physical_pool=physical_pool+1) begin : g_physical_pool
        for (physical_unit=0; physical_unit<32; physical_unit=physical_unit+1) begin : g_unit
            localparam integer INDEX=physical_pool*32+physical_unit;
            wire read_owner=owner_valid_q && pool_q==physical_pool[0];
            wire write_loader=load_candidate && load_pool==physical_pool[0];
            assign candidate_a_ce[INDEX]=read_owner ? selected_a_ce[INDEX]
                : (write_loader && load_a_ce[INDEX]);
            assign candidate_b_ce[INDEX]=read_owner && selected_b_ce[INDEX];
            assign physical_a_row[INDEX*10 +: 10]=read_owner ? selected_a_row[INDEX*10 +: 10]
                : load_a_row[INDEX*10 +: 10];
            assign physical_b_row[INDEX*10 +: 10]=selected_b_row[INDEX*10 +: 10];
            assign physical_a_be[INDEX*2 +: 2]=read_owner ? 2'b0 : load_a_byte_enable[INDEX*2 +: 2];
            assign physical_a_data[INDEX*16 +: 16]=load_a_write_data[INDEX*16 +: 16];
        end
    end endgenerate
    // Owner mode remains COMPUTE even during a fault/reply. Actual CE is off
    // on every fault; idle unowned mode is the independently trusted mode.
    wire [1:0] physical_mode_known=pool_mode_known | owner_mask;
    wire [1:0] physical_mode_load=pool_mode_load & ~owner_mask;
    eits_source_pool u_source_pool (
        .clk(clk), .rst_n(rst_n), .pool_mode_known(physical_mode_known), .pool_mode_load(physical_mode_load),
        .port_a_ce(candidate_a_ce & {64{public_run}}), .port_a_row(physical_a_row),
        .port_a_byte_enable(physical_a_be), .port_a_write_data(physical_a_data),
        .port_a_read_data(raw_native_a_read_data),
        .port_b_ce(candidate_b_ce & {64{public_run}}), .port_b_row(physical_b_row),
        .port_b_read_data(raw_native_b_read_data)
    );

    // C15B9RAW parallel aliases only. R has no current W/O/guard_kill input.
    // ctl_eligible and reader_req_ready retain their documented intrinsic
    // eligibility/fault checks; this is not an unconditional capacity bypass.
    wire raw_export_run=rst_n && !fault_q && !external_failed;
    wire raw_export_loader=raw_export_run && load_valid && load_packet_ok;
    assign raw_ctl_ready=raw_export_run && !reply_valid_q && ctl_eligible;
    assign raw_ctl_rsp_valid=raw_export_run && reply_valid_q;
    assign raw_ctl_rsp_type=reply_type_q;
    assign raw_ctl_rsp_pool=reply_pool_q;
    assign raw_ctl_rsp_kind=reply_kind_q;
    assign raw_ctl_rsp_lease=reply_lease_q;
    assign raw_ctl_rsp_job=reply_job_q;
    assign raw_ctl_rsp_corr=reply_corr_q;
    assign raw_dense_ready=raw_export_run && owner_valid_q && kind_q==K_DENSE
        && phase_q==P_RUN && requests_q<expected_q && reader_req_ready;
    // Observe the original selected response, including wrong-phase/pool
    // packets. Payload identity is available only with the retained owner.
    assign raw_rsp_valid=rst_n && owner_valid_q && selected_rsp_valid;
    assign raw_rsp_kind=kind_q;
    assign raw_rsp_pool=selected_rsp_pool;
    assign raw_rsp_lease=lease_q;
    assign raw_rsp_job=job_q;
    assign raw_rsp_shared=rsp_shared;
    assign raw_rsp_tail=rsp_dense_tail_valid;
    assign raw_rsp_tag=rsp_tag;
    assign raw_load_ready=raw_export_run && load_packet_ok;
    assign raw_native_a_row=physical_a_row;
    assign raw_native_b_row=physical_b_row;
    assign raw_native_a_write_data=physical_a_data;
    assign actual_native_a_row=physical_a_row;
    assign actual_native_b_row=physical_b_row;
    assign actual_native_a_write_data=physical_a_data;
    assign actual_mode_known=physical_mode_known;
    assign actual_mode_load=physical_mode_load;

    // These are exactly the existing pool input vectors, not new routing.
    // Actual exports consume final qualification; raw producers do not.
    wire [63:0] export_actual_q_a=candidate_a_ce & {64{public_run}};
    wire [63:0] export_actual_q_b=candidate_b_ce & {64{public_run}};
    genvar export_pool, export_unit;
    generate for (export_pool=0; export_pool<2; export_pool=export_pool+1) begin : g_raw_export_pool
        for (export_unit=0; export_unit<32; export_unit=export_unit+1) begin : g_raw_export_unit
            localparam integer INDEX=export_pool*32+export_unit;
            wire read_owner=owner_valid_q && pool_q==export_pool[0];
            // Parallel loader deliberately does not alias load_candidate,
            // whose unchanged old producer includes the current wrapper W.
            wire write_loader=raw_export_loader && load_pool==export_pool[0];
            wire raw_a_intent=read_owner ? selected_a_ce[INDEX]
                : (write_loader && load_a_ce[INDEX]);
            wire raw_b_intent=read_owner && selected_b_ce[INDEX];
            assign raw_native_a_ce[INDEX]=rst_n
                && physical_mode_known[export_pool] && raw_a_intent;
            assign raw_native_a_wrea[INDEX]=raw_native_a_ce[INDEX]
                && physical_mode_load[export_pool];
            assign raw_native_b_ce[INDEX]=rst_n
                && physical_mode_known[export_pool]
                && !physical_mode_load[export_pool] && raw_b_intent;
            assign raw_native_a_byte_enable[INDEX*2 +: 2]=raw_native_a_wrea[INDEX]
                ? physical_a_be[INDEX*2 +: 2] : 2'b00;

            // Literal unchanged pool/DPB equations. WREA does not test BE-any.
            assign actual_native_a_ce[INDEX]=rst_n
                && physical_mode_known[export_pool] && export_actual_q_a[INDEX];
            assign actual_native_a_wrea[INDEX]=actual_native_a_ce[INDEX]
                && physical_mode_load[export_pool];
            assign actual_native_b_ce[INDEX]=rst_n
                && physical_mode_known[export_pool]
                && !physical_mode_load[export_pool] && export_actual_q_b[INDEX];
            assign actual_native_a_byte_enable[INDEX*2 +: 2]=actual_native_a_wrea[INDEX]
                ? physical_a_be[INDEX*2 +: 2] : 2'b00;
            assign actual_native_a_address[INDEX*14 +: 14]=
                {physical_a_row[INDEX*10 +: 10],2'b00,
                 actual_native_a_byte_enable[INDEX*2 +: 2]};
            assign actual_native_b_address[INDEX*14 +: 14]=
                {physical_b_row[INDEX*10 +: 10],4'b0000};
        end
    end endgenerate
    // Core data/write-DI is tied to zero by the core loader inputs and never
    // consumed as physical write payload. These aliases retain lint intent.
    wire [4095:0] unused_core_write_data={c_a_data[3],c_a_data[2],c_a_data[1],c_a_data[0]};


    // Candidate aliases never use current external K. Public buses retain
    // payload identity; only their semantic valid/ACK is finally guarded.
    assign candidate_ctl_ready=local_public_run && !reply_valid_q && ctl_eligible;
    assign candidate_ctl_rsp_valid=local_public_run && reply_valid_q;
    assign candidate_dense_ready=local_public_run && owner_valid_q && kind_q==K_DENSE
        && phase_q==P_RUN && requests_q<expected_q && reader_req_ready;
    assign candidate_rsp_valid=local_public_run && owner_valid_q && phase_q==P_RUN && selected_rsp_valid;
    assign candidate_load_ready=local_public_run && load_packet_ok;
    assign candidate_native_a_ce=candidate_a_ce & {64{local_public_run}};
    assign candidate_native_b_ce=candidate_b_ce & {64{local_public_run}};
    assign candidate_native_a_row=physical_a_row;
    assign candidate_native_b_row=physical_b_row;
    assign candidate_native_a_byte_enable=physical_a_be;
    genvar observed_unit;
    generate for (observed_unit=0; observed_unit<64; observed_unit=observed_unit+1) begin : g_observed_write
        assign candidate_native_a_write_enable[observed_unit]=candidate_native_a_ce[observed_unit]
            && physical_mode_known[observed_unit/32] && physical_mode_load[observed_unit/32]
            && (|physical_a_be[observed_unit*2 +: 2]);
    end endgenerate
    assign owner_valid=owner_valid_q;
    assign owner_kind=kind_q;
    assign owner_pool=pool_q;
    assign owner_lease=lease_q;
    assign owner_job=job_q;
    assign owner_corr=corr_q;
    assign owner_expected=expected_q;
    assign owner_requests=requests_q;
    assign owner_responses=responses_q;
    assign client_fault=c_fault;
    assign client_activity=c_activity;
    assign client_pool_busy={c_pool_busy[3],c_pool_busy[2],c_pool_busy[1],c_pool_busy[0]};
    assign obs_W=rst_n && W_now;
    assign obs_O=rst_n && O_now;
    assign obs_local_sticky=fault_q;
    assign obs_current_code=rst_n ? {4'b0,immediate_code} : 8'b0;
    assign obs_lane_error=12'b0;
    always @* begin
        obs_record_origin=2'd0;
        obs_record_available=5'b0;
        obs_transaction_tag=32'b0;
        obs_context_tag=32'b0;
        obs_source_tag=32'b0;
        obs_destination_tag=32'b0;
        if (rst_n) begin
            case (immediate_code)
                4'd1: begin
                    obs_record_origin=2'd2;
                    obs_record_available=5'b10110;
                    obs_context_tag=corr_q;
                    obs_source_tag=base_q;
                end
                4'd2: begin
                    obs_record_origin=2'd1;
                    obs_record_available=5'b00011 | (owner_valid_q ? 5'b10100 : 5'b0);
                    obs_transaction_tag=ctl_corr;
                    obs_context_tag=ctl_corr;
                    obs_source_tag=owner_valid_q ? base_q : 32'b0;
                end
                4'd3: begin
                    obs_record_origin=2'd1;
                    obs_record_available=5'b00101 | (owner_valid_q ? 5'b10010 : 5'b0);
                    obs_transaction_tag=dense_req_tag;
                    obs_context_tag=owner_valid_q ? corr_q : 32'b0;
                    obs_source_tag=dense_req_tag;
                end
                4'd4: begin
                    // LOAD has a literal lease, but no job/tag in this ABI.
                    // Parent captures its full public lease; never invent one.
                    obs_record_origin=2'd1;
                end
                4'd5,4'd6: begin
                    obs_record_origin=2'd1;
                    obs_record_available=owner_valid_q ? 5'b10010 : 5'b0;
                    obs_context_tag=owner_valid_q ? corr_q : 32'b0;
                end
                4'd7: begin
                    obs_record_origin=owner_valid_q ? 2'd2 : 2'd0;
                    obs_record_available=owner_valid_q ? 5'b10110 : 5'b0;
                    obs_context_tag=owner_valid_q ? corr_q : 32'b0;
                    obs_source_tag=owner_valid_q ? base_q : 32'b0;
                    if (owner_valid_q && selected_rsp_valid) begin
                        obs_record_available=5'b10111;
                        obs_transaction_tag=rsp_tag;
                    end
                end
                default: begin end
            endcase
        end
    end

    // These immutable BIND payload fields have no reset assignments. The
    // equivalent bind_fire implies no W/O; fault still freezes every field.
    always @(posedge clk) begin
        if (bind_fire && !external_stop) begin
            kind_q<=ctl_kind; pool_q<=ctl_pool; lease_q<=ctl_lease; job_q<=ctl_job;
            expected_q<=ctl_expected_rsp; corr_q<=ctl_corr; base_q<=ctl_base_tag;
            oh_q<=ctl_dw_oh; ow_q<=ctl_dw_ow; sh2_q<=ctl_dw_sh2; sw2_q<=ctl_dw_sw2;
            dw_tail_q<=ctl_dw_tail_valid; gray_q<=ctl_stem_gray;
            edge8_q<=ctl_ocr_edge8; packed_s1_q<=ctl_dense_packed_s1;
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            phase_q<=P_EMPTY;
            owner_valid_q<=1'b0;
            reply_valid_q<=1'b0;
            requests_q<=16'd0;
            responses_q<=16'd0;
            fault_q<=1'b0;
            fault_code_q<=4'd0;
        end else if (!fault_q && !external_failed && (W_now || O_now)) begin
            // Owner/reply/count records freeze even if a private core made
            // hidden progress on this first observation edge.
            fault_q<=1'b1;
            fault_code_q<=immediate_code;
        end else if (!fault_q && !external_stop) begin
            if (reply_pop) begin
                reply_valid_q<=1'b0;
                if (reply_type_q==R_DONE)
                    phase_q<=P_RELEASE;
                else if (reply_type_q==R_RELEASE) begin
                    owner_valid_q<=1'b0;
                    phase_q<=P_EMPTY;
                end
            end
            if (dense_accept)
                requests_q<=requests_next[15:0];
            if (response_accept) begin
                responses_q<=responses_next[15:0];
                if (responses_next=={1'b0,expected_q})
                    phase_q<=P_DRAIN;
            end
            // Both publishers require OLD reply_valid_q=0. A pop cannot be
            // reused on its edge; no empty fallthrough or metadata overwrite.
            if (bind_fire || start_fire || release_fire || publish_done) begin
                reply_valid_q<=1'b1;
                reply_type_q<={publish_done || release_fire,start_fire || release_fire};
                if (bind_fire) begin
                    reply_pool_q<=ctl_pool; reply_kind_q<=ctl_kind;
                    reply_lease_q<=ctl_lease; reply_job_q<=ctl_job; reply_corr_q<=ctl_corr;
                end else begin
                    reply_pool_q<=pool_q; reply_kind_q<=kind_q;
                    reply_lease_q<=lease_q; reply_job_q<=job_q; reply_corr_q<=corr_q;
                end
            end
            if (bind_fire) begin
                owner_valid_q<=1'b1;
                requests_q<=16'd0; responses_q<=16'd0; phase_q<=P_BOUND;
            end else if (start_fire)
                phase_q<=P_RUN;
            else if (release_fire)
                phase_q<=P_RELEASE_ACK;
            else if (publish_done)
                phase_q<=P_DONE_ACK;
        end
    end
endmodule

// Private combinational identity helper. Only WIDTH32/64 are instantiated.
// Kept leaf/group nets preserve all bits; no identity hashing or pipeline.
/* verilator lint_off DECLFILENAME */
module eits_p10_identity_equal_c3 #(
    parameter WIDTH = 64,
    parameter PAIR_TREE = 0
) (
    input wire [WIDTH-1:0] lhs,
    input wire [WIDTH-1:0] rhs,
    output wire equal
);
/* verilator lint_on DECLFILENAME */
    genvar pair_index, pair_group4, pair_group16;
    generate
        if (PAIR_TREE) begin : g_pair_tree
            wire [WIDTH/2-1:0] pair_match /* synthesis syn_keep = 1 */;
            wire [WIDTH/8-1:0] group4_match /* synthesis syn_keep = 1 */;
            wire [WIDTH/32-1:0] group16_match /* synthesis syn_keep = 1 */;
            for (pair_index=0; pair_index<WIDTH/2; pair_index=pair_index+1) begin : g_pair
                assign pair_match[pair_index]=~(lhs[pair_index*2]^rhs[pair_index*2])
                    & ~(lhs[pair_index*2+1]^rhs[pair_index*2+1]);
            end
            for (pair_group4=0; pair_group4<WIDTH/8; pair_group4=pair_group4+1) begin : g_group4
                assign group4_match[pair_group4]=&pair_match[pair_group4*4 +: 4];
            end
            for (pair_group16=0; pair_group16<WIDTH/32; pair_group16=pair_group16+1) begin : g_group16
                assign group16_match[pair_group16]=&group4_match[pair_group16*4 +: 4];
            end
            assign equal=&group16_match;
        end else begin : g_legacy_tree
            wire [WIDTH/4-1:0] leaf_match;
            wire [WIDTH/16-1:0] group_match;
            genvar leaf;
            genvar group_index;
                for (leaf=0; leaf<WIDTH/4; leaf=leaf+1) begin : g_leaf
                    wire kept_leaf /* synthesis syn_keep = 1 */;
                    assign kept_leaf = lhs[leaf*4 +: 4] == rhs[leaf*4 +: 4];
                    assign leaf_match[leaf] = kept_leaf;
                end
                for (group_index=0; group_index<WIDTH/16; group_index=group_index+1) begin : g_group
                    wire kept_group /* synthesis syn_keep = 1 */;
                    assign kept_group = &leaf_match[group_index*4 +: 4];
                    assign group_match[group_index] = kept_group;
                end
            assign equal = &group_match;
        end
    endgenerate
endmodule
