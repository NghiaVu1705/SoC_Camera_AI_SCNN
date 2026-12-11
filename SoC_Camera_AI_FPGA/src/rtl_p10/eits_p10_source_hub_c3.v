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
module eits_p10_source_hub_c3 #(
    parameter BROADCAST_DW_LANE = 1'b0,
    parameter ENGINE_POOL_TRIM  = 1'b0,
    parameter TRUSTED_BUS       = 1'b0,
    parameter SLIM_LOAD_ROW     = 1'b0
) (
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
    eits_p10_source_hub_guarded_c3 #(
        .GLOBAL_GUARD(1'b0),
        .BROADCAST_DW_LANE(BROADCAST_DW_LANE),
        .ENGINE_POOL_TRIM(ENGINE_POOL_TRIM),
        .TRUSTED_BUS(TRUSTED_BUS),
        .SLIM_LOAD_ROW(SLIM_LOAD_ROW)
    ) u_guarded (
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
module eits_p10_source_hub_guarded_c3 #(
    parameter GLOBAL_GUARD = 1'b0,
    parameter BROADCAST_DW_LANE = 1'b0,
    parameter ENGINE_POOL_TRIM = 1'b0,
    parameter TRUSTED_BUS = 1'b0,
    parameter SLIM_LOAD_ROW = 1'b0
) (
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
    (* syn_preserve = 1 *) reg pool_a_lo_q, pool_a_hi_q, pool_b_lo_q, pool_b_hi_q;
    reg [63:0] lease_q, job_q;
    reg [15:0] expected_q;
    reg [31:0] corr_q, base_q;
    reg [3:0] oh_q;
    reg [4:0] ow_q;
    reg sh2_q, sw2_q, gray_q, edge8_q, packed_s1_q;
    reg [11:0] dw_tail_q;
    reg [15:0] requests_q, responses_q;
    reg req_lt_exp_q, rsp_ge_exp_q, rsp_ge_req_q;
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
    wire [1:0] trusted_compute = pool_mode_known & ~pool_mode_load;
    wire [1:0] trusted_load = pool_mode_known & pool_mode_load;
    wire owner_generation_match, bind_generation_match, load_generation_match;
    wire ctl_lease_match, ctl_job_match, ctl_corr_match;
    wire dense_lease_match, dense_job_match, cancel_lease_match, cancel_job_match;
    wire [3:0] load_gen_w_eq_k;
    generate
        if (TRUSTED_BUS) begin : g_trusted_id
            assign owner_generation_match = 1'b1;
            assign bind_generation_match  = 1'b1;
            assign load_generation_match  = 1'b1;
            assign load_gen_w_eq_k        = 4'b1111;
            assign ctl_lease_match        = 1'b1;
            assign ctl_job_match          = 1'b1;
            assign ctl_corr_match         = 1'b1;
            assign dense_lease_match      = 1'b1;
            assign dense_job_match        = 1'b1;
            assign cancel_lease_match     = 1'b1;
            assign cancel_job_match       = 1'b1;
            /* verilator lint_off UNUSEDSIGNAL */
            wire unused_trusted_ids = &{1'b0, owner_generation, dense_req_lease, dense_req_job,
                                        cancel_lease, cancel_job, load_lease, pool_generation};
            /* verilator lint_on UNUSEDSIGNAL */
        end else begin : g_full_id
            eits_p10_identity_equal_c3 #(.PAIR_TREE(1'b1)) owner_generation_cmp (.lhs(owner_generation), .rhs(lease_q), .equal(owner_generation_match));
            // Fuse pool mux + XNOR into LUT4s and keep a 4-level balanced AND tree for bind/load_generation_match.
            (* syn_keep = 1 *) wire [15:0] bind_gen_nib_eq_k;
            (* syn_keep = 1 *) wire [15:0] load_gen_nib_eq_k;
            genvar gen_n, gen_b;
            for (gen_n = 0; gen_n < 16; gen_n = gen_n + 1) begin : g_gen_eq
                wire [3:0] bind_bit_eq;
                wire [3:0] load_bit_eq;
                for (gen_b = 0; gen_b < 4; gen_b = gen_b + 1) begin : g_b
                    localparam integer GI = gen_n * 4 + gen_b;
                    assign bind_bit_eq[gen_b] = ((ctl_pool  ? pool_generation[64+GI] : pool_generation[GI]) == ctl_lease[GI]);
                    assign load_bit_eq[gen_b] = ((load_pool ? pool_generation[64+GI] : pool_generation[GI]) == load_lease[GI]);
                end
                assign bind_gen_nib_eq_k[gen_n] = &bind_bit_eq;
                assign load_gen_nib_eq_k[gen_n] = &load_bit_eq;
            end
            wire [3:0] bind_gen_w_eq_k = {
                &bind_gen_nib_eq_k[15:12], &bind_gen_nib_eq_k[11:8], &bind_gen_nib_eq_k[7:4], &bind_gen_nib_eq_k[3:0]
            };
            assign load_gen_w_eq_k = {
                &load_gen_nib_eq_k[15:12], &load_gen_nib_eq_k[11:8], &load_gen_nib_eq_k[7:4], &load_gen_nib_eq_k[3:0]
            };
            assign bind_generation_match = &bind_gen_w_eq_k;
            assign load_generation_match = &load_gen_w_eq_k;
            eits_p10_identity_equal_c3 #(.PAIR_TREE(1'b1)) ctl_lease_cmp (.lhs(ctl_lease), .rhs(lease_q), .equal(ctl_lease_match));
            eits_p10_identity_equal_c3 #(.PAIR_TREE(1'b1)) ctl_job_cmp (.lhs(ctl_job), .rhs(job_q), .equal(ctl_job_match));
            eits_p10_identity_equal_c3 #(.WIDTH(32), .PAIR_TREE(1'b1)) ctl_corr_cmp (.lhs(ctl_corr), .rhs(corr_q), .equal(ctl_corr_match));
            eits_p10_identity_equal_c3 #(.PAIR_TREE(1'b1)) dense_lease_cmp (.lhs(dense_req_lease), .rhs(lease_q), .equal(dense_lease_match));
            eits_p10_identity_equal_c3 #(.PAIR_TREE(1'b1)) dense_job_cmp (.lhs(dense_req_job), .rhs(job_q), .equal(dense_job_match));
            eits_p10_identity_equal_c3 #(.PAIR_TREE(1'b1)) cancel_lease_cmp (.lhs(cancel_lease), .rhs(lease_q), .equal(cancel_lease_match));
            eits_p10_identity_equal_c3 #(.PAIR_TREE(1'b1)) cancel_job_cmp (.lhs(cancel_job), .rhs(job_q), .equal(cancel_job_match));
        end
    endgenerate
    wire owner_bad = owner_valid_q && (!pool_lease_active[pool_q]
        || !pool_loaded[pool_q] || !trusted_compute[pool_q] || !owner_generation_match);
    wire ctl_matches = owner_valid_q && ctl_pool==pool_q && ctl_kind==kind_q
        && ctl_lease_match && ctl_job_match && ctl_corr_match;

    // Bounded balanced 2+2 shift/add count. Since bind_shape_ok requires
    // ctl_expected_rsp == {7'b0, bind_dw_pixels}, tag room can use
    // ctl_expected_rsp[7:0] directly in parallel instead of chaining after bind_dw_pixels.
    wire [6:0] bind_dw_sum01 = (ctl_dw_oh[0] ? {2'b0,ctl_dw_ow} : 7'd0)
        + (ctl_dw_oh[1] ? {1'b0,ctl_dw_ow,1'b0} : 7'd0);
    wire [8:0] bind_dw_sum23 = (ctl_dw_oh[2] ? {2'b0,ctl_dw_ow,2'b0} : 9'd0)
        + (ctl_dw_oh[3] ? {1'b0,ctl_dw_ow,3'b0} : 9'd0);
    wire [8:0] bind_dw_pixels = {2'b0, bind_dw_sum01} + bind_dw_sum23;
    wire [7:0] bind_dw_tag_room = 8'd128-ctl_expected_rsp[7:0];
    wire bind_dw_tag_valid = !( &ctl_base_tag[31:7])
        || ({1'b0,ctl_base_tag[6:0]} <= bind_dw_tag_room);
    wire bind_stem_tag_valid = ctl_base_tag<=32'hffffff80;
    wire bind_ocr_tag_valid = ctl_base_tag
        <= (ctl_ocr_edge8 ? 32'hfffffff8 : 32'hfffffff0);
    wire bind_dw_eq_k = &(~(ctl_expected_rsp[8:0] ^ bind_dw_pixels));
    wire bind_dw_shape_fast = ctl_kind==K_DW && ctl_dw_oh>=4'd1 && ctl_dw_oh<=4'd8
        && ctl_dw_ow>=5'd1 && ctl_dw_ow<=5'd16 && (ctl_expected_rsp[15:9]==7'd0)
        && bind_dw_tag_valid;
    wire bind_shape_ok = ctl_kind==K_DENSE
        || (bind_dw_shape_fast && bind_dw_eq_k)
        || (ctl_kind==K_STEM && ctl_expected_rsp==(ctl_stem_gray ? 16'd128 : 16'd256)
            && bind_stem_tag_valid)
        || (ctl_kind==K_OCR && ctl_expected_rsp==(ctl_ocr_edge8 ? 16'd320 : 16'd640)
            && bind_ocr_tag_valid);
    wire bind_ok = ctl_expected_rsp!=16'd0 && bind_shape_ok
        && pool_lease_active[ctl_pool] && pool_loaded[ctl_pool]
        && trusted_compute[ctl_pool] && bind_generation_match;
    reg ctl_bad;
    generate if (GLOBAL_GUARD) begin : g_ctl_parallel
        // Full identity is independent of phase/BIND selection. This preserves
        // every malformed binary packet and the original code2 priority.
        wire ctl_identity_bad=ctl_valid
            && ((ctl_op==C_START)||(ctl_op==C_RELEASE)) && !ctl_matches;
        wire ctl_lifecycle_bad=ctl_valid && (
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
    wire req_p1_eq_exp_w = &(~(requests_next[15:0] ^ expected_q));
    wire rsp_p1_eq_exp_w = &(~(responses_next[15:0] ^ expected_q));
    wire rsp_eq_req_w    = &(~(responses_q ^ requests_q));
    wire rsp_p1_eq_req_w = &(~(responses_next[15:0] ^ requests_q));
    wire dense_selector_ok = packed_s1_q || dense_req_selector<=4'd1;
    wire dense_bad;
    generate
        if (GLOBAL_GUARD) begin : g_dense_guard_tree
            // P10 timing cut: req_lt_exp_q pre-registers (requests_q < expected_q) on
            // bind/dense_accept edges so dense_bad/public_run_p_run never carry a 16-bit borrow tree.
            wire count_ok = req_lt_exp_q;
            wire [6:0] dense_field_leaves;
            wire [1:0] dense_field_groups;
            wire dense_fields_ok;
            wire dense_ids_ok;
            wire dense_packet_bad;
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
                || !dense_selector_ok || !req_lt_exp_q);
        end
    endgenerate
    wire [63:0] load_masks_ok;
    genvar mask_unit;
    generate for (mask_unit=0; mask_unit<64; mask_unit=mask_unit+1) begin : g_load_mask
        assign load_masks_ok[mask_unit]=!load_a_ce[mask_unit]
            || (|load_a_byte_enable[mask_unit*2 +: 2]);
    end endgenerate
    // Pre-split lower/upper 32-bit CE & mask reductions so half-scope + nonzero
    // share the 32-bit trees instead of chaining two 64-bit ORs through load_bad.
    wire lo_ce_nz = |load_a_ce[31:0];
    wire hi_ce_nz = |load_a_ce[63:32];
    wire lo_masks_ok = &load_masks_ok[31:0];
    wire hi_masks_ok = &load_masks_ok[63:32];
    wire load_ce_nonzero = lo_ce_nz || hi_ce_nz;
    wire load_ce_half_ok = load_pool ? (hi_ce_nz && !lo_ce_nz && hi_masks_ok)
                                     : (lo_ce_nz && !hi_ce_nz && lo_masks_ok);
    wire load_state_ok_nogen = pool_lease_active[load_pool] && trusted_load[load_pool]
        && !pool_loaded[load_pool] && !(owner_valid_q && load_pool==pool_q);
    wire load_packet_ok = load_state_ok_nogen && load_ce_half_ok && load_generation_match;
    wire load_bad = load_valid ? !load_packet_ok : load_ce_nonzero;
    wire cancel_matches = owner_valid_q && cancel_pool==pool_q
        && cancel_lease_match && cancel_job_match;
    wire W_now;
    generate
        if (GLOBAL_GUARD) begin : g_public_cause_tree
            wire packet_cause_group;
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
    wire [3:0] c_fault_state_only, c_rsp_valid_raw, c_busy_raw;
    wire reader_req_ready_raw;
    wire [1:0] c_pool_busy [0:3];
    wire [63:0] c_a_ce [0:3], c_b_ce [0:3];
    /* verilator lint_off UNUSEDSIGNAL */
    wire [639:0] unused_c_a_row [0:3], unused_c_b_row [0:3];
    wire reader_req_ready;
    /* verilator lint_on UNUSEDSIGNAL */
    wire [9:0] rdr_thin_a_row, rdr_thin_b_row;
    wire [9:0] dw_thin_a_row_even, dw_thin_a_row_odd, dw_thin_b_row;
    wire [9:0] stem_thin_a_row, stem_thin_b_row;
    wire [9:0] ocr_thin_a_row, ocr_thin_b_row;
    wire [127:0] c_a_be [0:3];
    wire [1023:0] c_a_data [0:3];
    wire [1:0] unused_effective_known [0:3], unused_effective_load [0:3];
    wire [3:0] core_rsp_ready;
    genvar client;
    generate for (client=0; client<4; client=client+1) begin : g_ready
        assign core_rsp_ready[client]=core_run && owner_valid_q
            && phase_q==P_RUN && kind_q==client[1:0] && rsp_ready;
    end endgenerate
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
    assign c_busy_raw[0]=|c_pool_busy[0];
    assign unused_cmd_ready[0]=1'b1; // Dense START has no core command.

    (* syn_keep = 1 *) wire [255:0] active_a_lo = pool_a_lo_q ? raw_native_a_read_data[767:512] : raw_native_a_read_data[255:0];
    (* syn_keep = 1 *) wire [255:0] active_b_lo = pool_b_lo_q ? raw_native_b_read_data[767:512] : raw_native_b_read_data[255:0];
    wire [255:0] active_a_hi;
    wire [255:0] active_b_hi;
    generate
        if (ENGINE_POOL_TRIM) begin : g_trim_hi_mux
            // Units 25,26,27 ([191:144]) and 29,30,31 ([255:208]) are tied off at 0; avoid syn_keep on dead slices.
            (* syn_keep = 1 *) wire [143:0] active_a_hi_0 = pool_a_hi_q ? raw_native_a_read_data[911:768] : raw_native_a_read_data[399:256];
            (* syn_keep = 1 *) wire [15:0]  active_a_hi_1 = pool_a_hi_q ? raw_native_a_read_data[975:960] : raw_native_a_read_data[463:448];
            (* syn_keep = 1 *) wire [143:0] active_b_hi_0 = pool_b_hi_q ? raw_native_b_read_data[911:768] : raw_native_b_read_data[399:256];
            (* syn_keep = 1 *) wire [15:0]  active_b_hi_1 = pool_b_hi_q ? raw_native_b_read_data[975:960] : raw_native_b_read_data[463:448];
            /* verilator lint_off UNUSEDSIGNAL */
            wire [47:0] unused_trim_a_0 = pool_a_hi_q ? raw_native_a_read_data[959:912]   : raw_native_a_read_data[447:400];
            wire [47:0] unused_trim_a_1 = pool_a_hi_q ? raw_native_a_read_data[1023:976]  : raw_native_a_read_data[511:464];
            wire [47:0] unused_trim_b_0 = pool_b_hi_q ? raw_native_b_read_data[959:912]   : raw_native_b_read_data[447:400];
            wire [47:0] unused_trim_b_1 = pool_b_hi_q ? raw_native_b_read_data[1023:976]  : raw_native_b_read_data[511:464];
            /* verilator lint_on UNUSEDSIGNAL */
            assign active_a_hi = {48'd0, active_a_hi_1, 48'd0, active_a_hi_0};
            assign active_b_hi = {48'd0, active_b_hi_1, 48'd0, active_b_hi_0};
        end else begin : g_full_hi_mux
            (* syn_keep = 1 *) wire [255:0] full_a_hi = pool_a_hi_q ? raw_native_a_read_data[1023:768] : raw_native_a_read_data[511:256];
            (* syn_keep = 1 *) wire [255:0] full_b_hi = pool_b_hi_q ? raw_native_b_read_data[1023:768] : raw_native_b_read_data[511:256];
            assign active_a_hi = full_a_hi;
            assign active_b_hi = full_b_hi;
        end
    endgenerate
    wire [511:0] active_a_data = {active_a_hi, active_a_lo};
    wire [511:0] active_b_data = {active_b_hi, active_b_lo};
    wire [1023:0] client_a_read_data = {active_a_data, active_a_data};
    wire [1023:0] client_b_read_data = {active_b_data, active_b_data};

    eits_p10_source_vector_reader_core #(.OMIT_ROW_BUSES(1'b1), .POOL_PREMUXED(1'b1), .DEPTH0_ONLY(ENGINE_POOL_TRIM)) u_reader (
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
        .native_a_ce(c_a_ce[0]), .native_a_row(unused_c_a_row[0]), .native_a_byte_enable(c_a_be[0]),
        .native_a_write_data(c_a_data[0]), .native_a_read_data(client_a_read_data),
        .native_b_ce(c_b_ce[0]), .native_b_row(unused_c_b_row[0]), .native_b_read_data(client_b_read_data),
        .thin_a_row(rdr_thin_a_row), .thin_b_row(rdr_thin_b_row),
        .fault_state_only(c_fault_state_only[0]), .rsp_valid_raw(c_rsp_valid_raw[0]), .req_ready_raw(reader_req_ready_raw)
    );
    // Accepted DW BIND already validates and freezes all command fields.
    eits_p10_dw_row_formatter_core_c3 #(.TRUSTED_CAPTURED_COMMAND(1'b1), .OMIT_ROW_BUSES(1'b1), .POOL_PREMUXED(1'b1)) u_dw (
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
        .native_a_ce(c_a_ce[1]), .native_a_row(unused_c_a_row[1]), .native_a_byte_enable(c_a_be[1]),
        .native_a_write_data(c_a_data[1]), .native_a_read_data(client_a_read_data),
        .native_b_ce(c_b_ce[1]), .native_b_row(unused_c_b_row[1]), .native_b_read_data(client_b_read_data),
        .thin_a_row_even(dw_thin_a_row_even), .thin_a_row_odd(dw_thin_a_row_odd), .thin_b_row(dw_thin_b_row),
        .fault_state_only(c_fault_state_only[1]), .rsp_valid_raw(c_rsp_valid_raw[1]), .busy_raw(c_busy_raw[1])
    );
    eits_p10_stem_row_formatter_core_c3 #(.OMIT_ROW_BUSES(1'b1), .POOL_PREMUXED(1'b1)) u_stem (
        .clk(clk), .rst_n(rst_n), .pool_mode_known(core_mode_known), .pool_mode_load(core_mode_load),
        .load_a_ce(64'b0), .load_a_row(640'b0), .load_a_byte_enable(128'b0), .load_a_write_data(1024'b0),
        .cmd_valid(start_candidate && kind_q==K_STEM), .cmd_ready(unused_cmd_ready[2]),
        .cmd_pool(pool_q), .cmd_gray(gray_q), .cmd_base_tag(base_q),
        .rsp_valid(c_rsp_valid[2]), .rsp_ready(core_rsp_ready[2]), .rsp_activation(stem_vector),
        .rsp_pool(c_rsp_pool[2]), .rsp_gray(stem_gray), .rsp_pixel_y(stem_y), .rsp_pixel_x(stem_x),
        .rsp_k_block(stem_k), .rsp_first(stem_first), .rsp_last(stem_last), .rsp_tag(stem_tag),
        .pool_busy(c_pool_busy[2]), .busy(c_busy[2]), .fault(c_fault[2]),
        .effective_mode_known(unused_effective_known[2]), .effective_mode_load(unused_effective_load[2]),
        .native_a_ce(c_a_ce[2]), .native_a_row(unused_c_a_row[2]), .native_a_byte_enable(c_a_be[2]),
        .native_a_write_data(c_a_data[2]), .native_a_read_data(client_a_read_data),
        .native_b_ce(c_b_ce[2]), .native_b_row(unused_c_b_row[2]), .native_b_read_data(client_b_read_data),
        .thin_a_row(stem_thin_a_row), .thin_b_row(stem_thin_b_row),
        .fault_state_only(c_fault_state_only[2]), .rsp_valid_raw(c_rsp_valid_raw[2]), .busy_raw(c_busy_raw[2])
    );
    eits_p10_ocr_chunk_formatter_core #(.OMIT_ROW_BUSES(1'b1), .POOL_PREMUXED(1'b1), .CACHE_SLOTS(2), .FOLD_PACK(1'b1)) u_ocr (
        .clk(clk), .rst_n(rst_n), .pool_mode_known(core_mode_known), .pool_mode_load(core_mode_load),
        .load_a_ce(64'b0), .load_a_row(640'b0), .load_a_byte_enable(128'b0), .load_a_write_data(1024'b0),
        .cmd_valid(start_candidate && kind_q==K_OCR), .cmd_ready(unused_cmd_ready[3]),
        .cmd_pool(pool_q), .cmd_edge8(edge8_q), .cmd_base_tag(base_q),
        .rsp_valid(c_rsp_valid[3]), .rsp_ready(core_rsp_ready[3]), .rsp_activation(ocr_vector),
        .rsp_pool(c_rsp_pool[3]), .rsp_edge8(ocr_edge8), .rsp_pixel(ocr_x), .rsp_k_block(ocr_k),
        .rsp_first(ocr_first), .rsp_last(ocr_last), .rsp_tag(ocr_tag),
        .pool_busy(c_pool_busy[3]), .busy(c_busy[3]), .fault(c_fault[3]),
        .effective_mode_known(unused_effective_known[3]), .effective_mode_load(unused_effective_load[3]),
        .native_a_ce(c_a_ce[3]), .native_a_row(unused_c_a_row[3]), .native_a_byte_enable(c_a_be[3]),
        .native_a_write_data(c_a_data[3]), .native_a_read_data(client_a_read_data),
        .native_b_ce(c_b_ce[3]), .native_b_row(unused_c_b_row[3]), .native_b_read_data(client_b_read_data),
        .thin_a_row(ocr_thin_a_row), .thin_b_row(ocr_thin_b_row),
        .fault_state_only(c_fault_state_only[3]), .rsp_valid_raw(c_rsp_valid_raw[3]), .busy_raw(c_busy_raw[3])
    );

    // Share one 4:1 mux on the low 72 bits of rsp_shared before DW lane broadcast so
    // GowinSynthesis does not replicate the dense/stem/ocr mux 12x across hub_rsp_dw,
    // and let the DW lane mux handle bits [71:0] without gating DW against !K_DW.
    (* syn_keep = 1 *) wire [71:0] rsp_shared_lo_k =
        (kind_q == K_DENSE) ? reader_vector[71:0] :
        (kind_q == K_STEM)  ? stem_vector[71:0]   :
        (kind_q == K_OCR)   ? ocr_vector[71:0]    : 72'd0;
    wire [55:0] rsp_shared_hi_w =
        (kind_q == K_DENSE) ? reader_vector[127:72] :
        (kind_q == K_STEM)  ? stem_vector[127:72]   :
        (kind_q == K_OCR)   ? ocr_vector[127:72]    : 56'd0;

    reg [63:0] selected_a_ce, selected_b_ce;
    reg [9:0] selected_a_row_even, selected_a_row_odd, selected_b_row_10;
    reg selected_rsp_valid, selected_rsp_pool, selected_cmd_idle;
    integer b_lane;
    always @* begin
        selected_a_ce=64'b0; selected_b_ce=64'b0;
        selected_a_row_even=10'b0; selected_a_row_odd=10'b0; selected_b_row_10=10'b0;
        selected_rsp_valid=1'b0; selected_rsp_pool=1'b0; selected_cmd_idle=1'b0;
        rsp_shared=128'b0; rsp_dw=1536'b0;
        rsp_dense_tail_valid=16'b0; rsp_dw_tail_valid=12'b0;
        rsp_y=4'b0; rsp_x=5'b0; rsp_k_block=6'b0;
        rsp_first=1'b0; rsp_last=1'b0; rsp_gray=1'b0; rsp_edge8=1'b0; rsp_tag=32'b0;
        case (kind_q)
            K_DENSE: begin
                selected_a_ce=c_a_ce[0]; selected_b_ce=c_b_ce[0];
                selected_a_row_even=rdr_thin_a_row; selected_a_row_odd=rdr_thin_a_row; selected_b_row_10=rdr_thin_b_row;
                selected_rsp_valid=c_rsp_valid[0]; selected_rsp_pool=c_rsp_pool[0];
                selected_cmd_idle=1'b1;
                rsp_dense_tail_valid=reader_tail; rsp_tag=reader_tag;
            end
            K_DW: begin
                selected_a_ce=c_a_ce[1]; selected_b_ce=c_b_ce[1];
                selected_a_row_even=dw_thin_a_row_even; selected_a_row_odd=dw_thin_a_row_odd; selected_b_row_10=dw_thin_b_row;
                selected_rsp_valid=c_rsp_valid[1]; selected_rsp_pool=c_rsp_pool[1];
                selected_cmd_idle=!(|c_pool_busy[1]);
                rsp_dw_tail_valid=dw_tail; rsp_y=dw_y; rsp_x=dw_x; rsp_tag=dw_tag;
            end
            K_STEM: begin
                selected_a_ce=c_a_ce[2]; selected_b_ce=c_b_ce[2];
                selected_a_row_even=stem_thin_a_row; selected_a_row_odd=stem_thin_a_row; selected_b_row_10=stem_thin_b_row;
                selected_rsp_valid=c_rsp_valid[2]; selected_rsp_pool=c_rsp_pool[2];
                selected_cmd_idle=!(|c_pool_busy[2]);
                rsp_y={1'b0,stem_y}; rsp_x={1'b0,stem_x};
                rsp_k_block={5'b0,stem_k}; rsp_first=stem_first; rsp_last=stem_last;
                rsp_gray=stem_gray; rsp_tag=stem_tag;
            end
            K_OCR: begin
                selected_a_ce=c_a_ce[3]; selected_b_ce=c_b_ce[3];
                selected_a_row_even=ocr_thin_a_row; selected_a_row_odd=ocr_thin_a_row; selected_b_row_10=ocr_thin_b_row;
                selected_rsp_valid=c_rsp_valid[3]; selected_rsp_pool=c_rsp_pool[3];
                selected_cmd_idle=!(|c_pool_busy[3]);
                rsp_x={1'b0,ocr_x}; rsp_k_block=ocr_k;
                rsp_first=ocr_first; rsp_last=ocr_last; rsp_edge8=ocr_edge8; rsp_tag=ocr_tag;
            end
            default: begin end
        endcase
        rsp_shared = {rsp_shared_hi_w, rsp_shared_lo_k};
        if (BROADCAST_DW_LANE) begin
            for (b_lane = 0; b_lane < 12; b_lane = b_lane + 1) begin
                rsp_dw[b_lane*128 +: 72]      = (kind_q == K_DW) ? dw_vector[b_lane*128 +: 72] : rsp_shared_lo_k;
                rsp_dw[b_lane*128 + 72 +: 56] = rsp_shared_hi_w;
            end
        end else if (kind_q == K_DW) begin
            rsp_dw = dw_vector;
        end
    end
    // No observation below is consumed by G or any current core input.
    wire [3:0] c_activity, c_observation_bad;
    wire client_phase_allowed = phase_q==P_RUN || phase_q==P_DRAIN || start_candidate;
    wire [3:0] obs_ce_bad_client;
    wire [3:0] obs_early_bad_client;
    generate for (client=0; client<4; client=client+1) begin : g_observe
        wire allowed = owner_valid_q && kind_q==client[1:0] && client_phase_allowed;
        wire p0_ce_wires = (|c_a_ce[client][31:0]) || (|c_b_ce[client][31:0]);
        wire p1_ce_wires = (|c_a_ce[client][63:32]) || (|c_b_ce[client][63:32]);
        wire p0_ce = p0_ce_wires || c_pool_busy[client][0];
        wire p1_ce = p1_ce_wires || c_pool_busy[client][1];
        assign c_activity[client]=c_busy[client] || c_rsp_valid[client] || p0_ce || p1_ce;
        assign obs_early_bad_client[client] = c_fault[client]
            || (!allowed && (c_busy[client] || c_rsp_valid[client]))
            || ((!allowed || pool_q) && c_pool_busy[client][0])
            || ((!allowed || !pool_q) && c_pool_busy[client][1]);
        assign obs_ce_bad_client[client] = ((!allowed || pool_q) && p0_ce_wires)
            || ((!allowed || !pool_q) && p1_ce_wires);
        assign c_observation_bad[client]=obs_early_bad_client[client] || obs_ce_bad_client[client];
    end endgenerate
    wire response_bad = owner_valid_q && selected_rsp_valid
        && (phase_q!=P_RUN || selected_rsp_pool!=pool_q
            || rsp_ge_exp_q
            || (kind_q==K_DENSE && rsp_ge_req_q));
    // Exact P_RUN specialization: under (rst_n && !fault_q && !external_stop && phase_q==P_RUN
    // && owner_valid_q && !owner_bad && !dense_bad), start_candidate==0 so formatter command_fault/
    // command_accept==0 and CE implies pool_busy; reader request_fault==0 and CE is always in pool_q.
    // This severs the dead u_tc/P -> formatter/reader fault_now & CE -> rsp_valid combinational loop.
    wire selected_rsp_valid_raw = (kind_q == K_DENSE) ? c_rsp_valid_raw[0] :
                                  (kind_q == K_DW)    ? c_rsp_valid_raw[1] :
                                  (kind_q == K_STEM)  ? c_rsp_valid_raw[2] :
                                                        c_rsp_valid_raw[3];
    wire response_bad_p_run = selected_rsp_valid_raw
        && (selected_rsp_pool != pool_q || rsp_ge_exp_q
            || (kind_q == K_DENSE && rsp_ge_req_q));
    wire [3:0] obs_p_run_client;
    generate for (client=0; client<4; client=client+1) begin : g_observe_prun
        wire allowed_pr = (kind_q == client[1:0]);
        assign obs_p_run_client[client] = c_fault_state_only[client]
            || (!allowed_pr && (c_busy_raw[client] || c_rsp_valid_raw[client]))
            || ((!allowed_pr || pool_q) && c_pool_busy[client][0])
            || ((!allowed_pr || !pool_q) && c_pool_busy[client][1]);
    end endgenerate
    wire obs_bad_p_run = (|obs_p_run_client) || response_bad_p_run;

    // Isolate slow u_reader (client 0) CE OR-tree from clients 1..3, W_now_p_run, and bind_fire
    // so Gowin places the client-0 observation term near the root of public_run_p_run/O_now.
    wire obs_bad_no_c0_ce = (|obs_early_bad_client) || (|obs_ce_bad_client[3:1]) || response_bad;
    wire obs_bad_c0_ce = obs_ce_bad_client[0];
    wire O_now = obs_bad_no_c0_ce || obs_bad_c0_ce;
    wire local_public_run = wrapper_run && !O_now;
    wire public_run = local_public_run && !external_stop;
    // In P_RUN every ctl_op fails ctl_lifecycle_bad (BIND/START/RELEASE belong to
    // P_EMPTY/P_BOUND/P_RELEASE), so ctl_bad == ctl_valid; decoupling bind_ok keeps
    // bind_dw_pixels out of the P_RUN data-handshake cone.
    wire W_now_p_run = owner_bad || ctl_valid || dense_bad || load_bad || cancel_valid;
    wire local_public_run_p_run = rst_n && !fault_q && !W_now_p_run && !obs_bad_p_run;
    wire public_run_p_run = local_public_run_p_run && !external_stop;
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
    // Under TRUSTED_BUS=1, keep fault/fault_q catching all W_now/O_now causes on the clock edge
    // while keeping ctl_ready/ctl_rsp_valid/load_ready/pool CE purely flop-based so u_tc -> u_stem/u_ocr
    // fault_now/CE trees never loop combinationally back into u_tc/phase_q or BSRAM CE/ADA.
    (* syn_keep = 1 *) wire trusted_run_k = rst_n && !fault_q && !external_stop;
    assign ctl_ready = (TRUSTED_BUS ? trusted_run_k : public_run) && !reply_valid_q && ctl_eligible;
    wire ctl_accept=ctl_valid && ctl_ready;
    // Under EMPTY/owner0/BIND/bind_ok/all_quiescent, owner_bad, ctl_bad,
    // response_bad and O are zero, and dense_bad equals dense_req_valid.
    // This is exactly ctl_accept&&BIND without an old-owner identity cone.
    wire bind_fire=rst_n && !fault_q && ctl_valid && ctl_op==C_BIND
        && phase_q==P_EMPTY && !owner_valid_q && !reply_valid_q
        && bind_ok && all_quiescent && !dense_req_valid && !load_bad && !cancel_valid;
    wire start_fire=ctl_accept && ctl_op==C_START;
    wire release_fire=ctl_accept && ctl_op==C_RELEASE;
    wire ctl_bind_fire=ctl_accept && ctl_op==C_BIND;
    assign ctl_rsp_valid = (TRUSTED_BUS ? trusted_run_k : public_run) && reply_valid_q;
    assign ctl_rsp_type=reply_type_q;
    assign ctl_rsp_pool=reply_pool_q;
    assign ctl_rsp_kind=reply_kind_q;
    assign ctl_rsp_lease=reply_lease_q;
    assign ctl_rsp_job=reply_job_q;
    assign ctl_rsp_corr=reply_corr_q;
    wire reply_pop=ctl_rsp_valid && ctl_rsp_ready;
    // Under TRUSTED_BUS=1 (internal engine bus), fault/fault_q still catches all
    // W_now/O_now causes on the clock edge, while P_RUN data handshakes (dense_req_ready
    // and rsp_valid) stay purely flop-based so u_rl/u_par/u_reader fault trees never chain
    // combinationally into u_wb/fire_r or u_nd/snap_en.
    (* syn_keep = 1 *) wire dense_rdy_trusted_k = rst_n && !fault_q && !external_stop
        && owner_valid_q && (kind_q == K_DENSE) && (phase_q == P_RUN)
        && req_lt_exp_q && reader_req_ready_raw;
    (* syn_keep = 1 *) wire rsp_valid_trusted_k = rst_n && !fault_q && !external_stop
        && owner_valid_q && (phase_q == P_RUN) && selected_rsp_valid_raw;
    assign dense_req_ready = TRUSTED_BUS ? dense_rdy_trusted_k
        : (public_run_p_run && owner_valid_q && kind_q==K_DENSE
            && phase_q==P_RUN && req_lt_exp_q && reader_req_ready_raw);
    wire dense_accept=dense_req_valid && dense_req_ready;
    wire load_gen_all_eq_k = &load_gen_w_eq_k;
    wire rsp_pre_nolgen_k = rst_n && !fault_q
        && !owner_bad && !ctl_valid && !dense_bad && !cancel_valid
        && !obs_bad_p_run && !external_stop
        && owner_valid_q && (phase_q==P_RUN) && selected_rsp_valid_raw
        && (!load_valid ? !load_ce_nonzero : (load_state_ok_nogen && load_ce_half_ok));
    assign rsp_valid = TRUSTED_BUS ? rsp_valid_trusted_k
        : (rsp_pre_nolgen_k && (!load_valid || load_gen_all_eq_k));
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
    assign load_ready=(TRUSTED_BUS ? trusted_run_k : public_run) && load_packet_ok;
    wire [63:0] candidate_a_ce, candidate_b_ce;
    wire [639:0] physical_a_row, physical_b_row;
    wire [127:0] physical_a_be;
    wire [1023:0] physical_a_data;
    genvar physical_pool;
    genvar physical_unit;
    generate
        if (SLIM_LOAD_ROW) begin : g_slim_load_row_unused
            /* verilator lint_off UNUSEDSIGNAL */
            wire unused_load_a_row_slim = |load_a_row;
            /* verilator lint_on UNUSEDSIGNAL */
        end
        for (physical_pool=0; physical_pool<2; physical_pool=physical_pool+1) begin : g_physical_pool
        wire read_owner_p = owner_valid_q && (pool_q == physical_pool[0]);
        wire [9:0] row_p_even_s0;
        wire [9:0] row_p_odd_s0;
        wire [9:0] row_p_even_s1;
        wire [9:0] row_p_odd_s1;
        wire [9:0] row_p_even_d1w0;
        if (SLIM_LOAD_ROW) begin : g_slim_pool_rows
            // Under SLOTS=2 source loader, all 26 live units share 3 unique 10-bit loader rows
            // (unit 0 = s0, unit 2 = s1, unit 4 = d1w0); factor the 2:1 read/load mux to 5x10b/pool.
            (* syn_keep = 1 *) wire [9:0] p_even_s0_k   = read_owner_p ? selected_a_row_even : load_a_row[0*10 +: 10];
            (* syn_keep = 1 *) wire [9:0] p_odd_s0_k    = read_owner_p ? selected_a_row_odd  : load_a_row[0*10 +: 10];
            (* syn_keep = 1 *) wire [9:0] p_even_s1_k   = read_owner_p ? selected_a_row_even : load_a_row[2*10 +: 10];
            (* syn_keep = 1 *) wire [9:0] p_odd_s1_k    = read_owner_p ? selected_a_row_odd  : load_a_row[2*10 +: 10];
            (* syn_keep = 1 *) wire [9:0] p_even_d1w0_k = read_owner_p ? selected_a_row_even : load_a_row[4*10 +: 10];
            assign row_p_even_s0   = p_even_s0_k;
            assign row_p_odd_s0    = p_odd_s0_k;
            assign row_p_even_s1   = p_even_s1_k;
            assign row_p_odd_s1    = p_odd_s1_k;
            assign row_p_even_d1w0 = p_even_d1w0_k;
        end else begin : g_full_pool_rows
            assign row_p_even_s0   = 10'd0;
            assign row_p_odd_s0    = 10'd0;
            assign row_p_even_s1   = 10'd0;
            assign row_p_odd_s1    = 10'd0;
            assign row_p_even_d1w0 = 10'd0;
            /* verilator lint_off UNUSEDSIGNAL */
            wire unused_pool_rows = |{read_owner_p, row_p_even_s0, row_p_odd_s0, row_p_even_s1, row_p_odd_s1, row_p_even_d1w0};
            /* verilator lint_on UNUSEDSIGNAL */
        end
        for (physical_unit=0; physical_unit<32; physical_unit=physical_unit+1) begin : g_unit
            localparam integer INDEX=physical_pool*32+physical_unit;
            localparam [0:0] TRIM_UNIT = ENGINE_POOL_TRIM &&
                ((physical_unit == 25) || (physical_unit == 26) || (physical_unit == 27) ||
                 (physical_unit == 29) || (physical_unit == 30) || (physical_unit == 31));
            localparam [0:0] IS_D1W0 = ((physical_unit == 4) || (physical_unit == 12) || (physical_unit == 20));
            localparam [0:0] IS_S1   = ((physical_unit == 2)  || (physical_unit == 3)  ||
                                        (physical_unit == 6)  || (physical_unit == 7)  ||
                                        (physical_unit == 10) || (physical_unit == 11) ||
                                        (physical_unit == 14) || (physical_unit == 15) ||
                                        (physical_unit == 18) || (physical_unit == 19) ||
                                        (physical_unit == 22) || (physical_unit == 23) ||
                                        (physical_unit == 28));
            wire read_owner=owner_valid_q && pool_q==physical_pool[0];
            wire write_loader=load_candidate && load_pool==physical_pool[0];
            if (TRIM_UNIT) begin : g_trim
                assign candidate_a_ce[INDEX]=1'b0;
                assign candidate_b_ce[INDEX]=1'b0;
                assign physical_a_row[INDEX*10 +: 10]=10'd0;
                assign physical_b_row[INDEX*10 +: 10]=10'd0;
                assign physical_a_be[INDEX*2 +: 2]=2'd0;
                assign physical_a_data[INDEX*16 +: 16]=16'd0;
            end else begin : g_keep
                assign candidate_a_ce[INDEX]=read_owner ? selected_a_ce[INDEX]
                    : (write_loader && load_a_ce[INDEX]);
                assign candidate_b_ce[INDEX]=read_owner && selected_b_ce[INDEX];
                if (SLIM_LOAD_ROW) begin : g_row_slim
                    assign physical_a_row[INDEX*10 +: 10] = IS_D1W0 ? row_p_even_d1w0 :
                        (IS_S1 ? (physical_unit[0] ? row_p_odd_s1 : row_p_even_s1)
                               : (physical_unit[0] ? row_p_odd_s0 : row_p_even_s0));
                end else begin : g_row_full
                    assign physical_a_row[INDEX*10 +: 10]=read_owner
                        ? ((physical_unit[0]) ? selected_a_row_odd : selected_a_row_even)
                        : load_a_row[INDEX*10 +: 10];
                end
                assign physical_b_row[INDEX*10 +: 10]=selected_b_row_10;
                assign physical_a_be[INDEX*2 +: 2]=read_owner ? 2'b0 : load_a_byte_enable[INDEX*2 +: 2];
                assign physical_a_data[INDEX*16 +: 16]=load_a_write_data[INDEX*16 +: 16];
            end
        end
    end endgenerate
    // Owner mode remains COMPUTE even during a fault/reply. Actual CE is off
    // on every fault; idle unowned mode is the independently trusted mode.
    wire [1:0] physical_mode_known=pool_mode_known | owner_mask;
    wire [1:0] physical_mode_load=pool_mode_load & ~owner_mask;
    wire pool_ce_en = TRUSTED_BUS ? trusted_run_k : public_run;
    eits_p10_source_pool_c3 #(.TRIM_UNUSED_12(ENGINE_POOL_TRIM)) u_source_pool (
        .clk(clk), .rst_n(rst_n), .pool_mode_known(physical_mode_known), .pool_mode_load(physical_mode_load),
        .port_a_ce(candidate_a_ce & {64{pool_ce_en}}), .port_a_row(physical_a_row),
        .port_a_byte_enable(physical_a_be), .port_a_write_data(physical_a_data),
        .port_a_read_data(raw_native_a_read_data),
        .port_b_ce(candidate_b_ce & {64{pool_ce_en}}), .port_b_row(physical_b_row),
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
    wire [4607:0] unused_core_write_data={c_a_data[3],c_a_data[2],c_a_data[1],c_a_data[0],
        c_a_be[3],c_a_be[2],c_a_be[1],c_a_be[0]};


    // Candidate aliases never use current external K. Public buses retain
    // payload identity; only their semantic valid/ACK is finally guarded.
    assign candidate_ctl_ready=local_public_run && !reply_valid_q && ctl_eligible;
    assign candidate_ctl_rsp_valid=local_public_run && reply_valid_q;
    assign candidate_dense_ready=local_public_run_p_run && owner_valid_q && kind_q==K_DENSE
        && phase_q==P_RUN && req_lt_exp_q && reader_req_ready;
    assign candidate_rsp_valid=local_public_run_p_run && owner_valid_q && phase_q==P_RUN && selected_rsp_valid;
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
            kind_q<=ctl_kind; pool_q<=ctl_pool;
            pool_a_lo_q<=ctl_pool; pool_a_hi_q<=ctl_pool;
            pool_b_lo_q<=ctl_pool; pool_b_hi_q<=ctl_pool;
            lease_q<=ctl_lease; job_q<=ctl_job;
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
            req_lt_exp_q<=1'b0;
            rsp_ge_exp_q<=1'b1;
            rsp_ge_req_q<=1'b1;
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
            if (dense_accept) begin
                requests_q<=requests_next[15:0];
                if (req_p1_eq_exp_w)
                    req_lt_exp_q<=1'b0;
            end
            if (response_accept) begin
                responses_q<=responses_next[15:0];
                if (rsp_p1_eq_exp_w) begin
                    rsp_ge_exp_q<=1'b1;
                    phase_q<=P_DRAIN;
                end
            end
            if (dense_accept || response_accept)
                rsp_ge_req_q<=rsp_ge_req_q
                    ? !(rsp_eq_req_w && dense_accept && !response_accept)
                    :  (rsp_p1_eq_req_w && response_accept && !dense_accept);
            // Both publishers require OLD reply_valid_q=0. A pop cannot be
            // reused on its edge; no empty fallthrough or metadata overwrite.
            if (ctl_accept || publish_done) begin
                reply_valid_q<=1'b1;
                reply_type_q<={publish_done || release_fire,start_fire || release_fire};
                if (ctl_bind_fire) begin
                    reply_pool_q<=ctl_pool; reply_kind_q<=ctl_kind;
                    reply_lease_q<=ctl_lease; reply_job_q<=ctl_job; reply_corr_q<=ctl_corr;
                end else begin
                    reply_pool_q<=pool_q; reply_kind_q<=kind_q;
                    reply_lease_q<=lease_q; reply_job_q<=job_q; reply_corr_q<=corr_q;
                end
            end
            // P10 timing cut (cand_d1_15): the per-owner counters are re-armed
            // on every unfaulted P_EMPTY edge instead of on ctl_bind_fire, so the
            // u_rl/u_par -> bind_fire cone never drives the counter CE. BIND only
            // fires in P_EMPTY and requires bind_ok (ctl_expected_rsp != 0), and
            // dense_accept/response_accept only fire in P_RUN, so the values seen
            // in P_BOUND/P_RUN are identical (0, 0, 1, 0, 1).
            if (phase_q==P_EMPTY) begin
                requests_q<=16'd0; responses_q<=16'd0;
                req_lt_exp_q<=1'b1;
                rsp_ge_exp_q<=1'b0;
                rsp_ge_req_q<=1'b1;
            end
            if (ctl_bind_fire) begin
                owner_valid_q<=1'b1;
                phase_q<=P_BOUND;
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
    parameter PAIR_TREE = 1
) (
    input wire [WIDTH-1:0] lhs,
    input wire [WIDTH-1:0] rhs,
    output wire equal
);
/* verilator lint_on DECLFILENAME */
    genvar pair_index, pair_group4, pair_group16;
    generate
        if (PAIR_TREE) begin : g_pair_tree
            // Zero-syn_keep XNOR-reduction maps to LUT4 trees without ALU_MODE=3 or routing barriers.
            assign equal = &(~(lhs ^ rhs));
        end else begin : g_legacy_tree
            wire [WIDTH/4-1:0] leaf_match;
            wire [WIDTH/16-1:0] group_match;
            genvar leaf;
            genvar group_index;
                for (leaf=0; leaf<WIDTH/4; leaf=leaf+1) begin : g_leaf
                    wire kept_leaf;
                    assign kept_leaf = lhs[leaf*4 +: 4] == rhs[leaf*4 +: 4];
                    assign leaf_match[leaf] = kept_leaf;
                end
                for (group_index=0; group_index<WIDTH/16; group_index=group_index+1) begin : g_group
                    wire kept_group;
                    assign kept_group = &leaf_match[group_index*4 +: 4];
                    assign group_match[group_index] = kept_group;
                end
            assign equal = &group_match;
        end
    endgenerate
endmodule

/* verilator lint_off DECLFILENAME */
module eits_p10_source_pool_c3 #(
    parameter TRIM_UNUSED_12 = 1'b0
) (
    input wire clk,
    input wire rst_n,
    input wire [1:0] pool_mode_known,
    input wire [1:0] pool_mode_load,

    input wire [63:0] port_a_ce,
    input wire [639:0] port_a_row,
    input wire [127:0] port_a_byte_enable,
    input wire [1023:0] port_a_write_data,
    output wire [1023:0] port_a_read_data,

    input wire [63:0] port_b_ce,
    input wire [639:0] port_b_row,
    output wire [1023:0] port_b_read_data
);
/* verilator lint_on DECLFILENAME */
    wire native_reset = !rst_n;

    genvar pool;
    genvar unit;
    generate
        for (pool=0; pool<2; pool=pool+1) begin : g_pool
            wire pool_enabled = rst_n && pool_mode_known[pool];
            wire load_mode = pool_mode_load[pool];
            for (unit=0; unit<32; unit=unit+1) begin : g_unit
                localparam integer INDEX = pool*32 + unit;
                localparam [0:0] TRIM_THIS = TRIM_UNUSED_12 &&
                    ((unit == 25) || (unit == 26) || (unit == 27) ||
                     (unit == 29) || (unit == 30) || (unit == 31));
                if (TRIM_THIS) begin : g_trimmed
                    /* verilator lint_off UNUSEDSIGNAL */
                    wire unused_trim_sigs = port_a_ce[INDEX] | port_b_ce[INDEX]
                                          | (|port_a_row[INDEX*10 +: 10])
                                          | (|port_b_row[INDEX*10 +: 10])
                                          | (|port_a_byte_enable[INDEX*2 +: 2])
                                          | (|port_a_write_data[INDEX*16 +: 16]);
                    /* verilator lint_on UNUSEDSIGNAL */
                    assign port_a_read_data[INDEX*16 +: 16] = 16'd0;
                    assign port_b_read_data[INDEX*16 +: 16] = 16'd0;
                end else begin : g_dpb
                    wire native_a_ce = pool_enabled && port_a_ce[INDEX];
                    wire native_a_write = native_a_ce && load_mode;
                    wire native_b_ce = pool_enabled && !load_mode && port_b_ce[INDEX];
                    wire [1:0] native_a_mask = native_a_write
                        ? port_a_byte_enable[INDEX*2 +: 2] : 2'b00;
                    wire [13:0] native_a_address =
                        {port_a_row[INDEX*10 +: 10], 2'b00, native_a_mask};
                    wire [13:0] native_b_address =
                        {port_b_row[INDEX*10 +: 10], 4'b0000};

                    DPB #(
                        .READ_MODE0(1'b0),
                        .READ_MODE1(1'b0),
                        .WRITE_MODE0(2'b00),
                        .WRITE_MODE1(2'b00),
                        .BIT_WIDTH_0(16),
                        .BIT_WIDTH_1(16),
                        .BLK_SEL_0(3'b000),
                        .BLK_SEL_1(3'b000),
                        .RESET_MODE("SYNC")
                    ) u_source_dpb (
                        .DOA(port_a_read_data[INDEX*16 +: 16]),
                        .DOB(port_b_read_data[INDEX*16 +: 16]),
                        .DIA(port_a_write_data[INDEX*16 +: 16]),
                        .DIB(16'b0),
                        .BLKSELA(3'b000),
                        .BLKSELB(3'b000),
                        .ADA(native_a_address),
                        .ADB(native_b_address),
                        .WREA(native_a_write),
                        .WREB(1'b0),
                        .CLKA(clk),
                        .CLKB(clk),
                        .CEA(native_a_ce),
                        .CEB(native_b_ce),
                        .OCEA(1'b1),
                        .OCEB(1'b1),
                        .RESETA(native_reset),
                        .RESETB(native_reset)
                    );
                end
            end
        end
    endgenerate
endmodule
