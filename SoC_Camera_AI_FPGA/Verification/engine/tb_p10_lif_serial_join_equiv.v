// Self-checking unit TB for eits_lif_serial_join (A5.8 serial join, 7 phases, 1 vector in flight).
// Written 10/11/2026 for the Q5 review (reset made synchronous). Five partner sides are modelled
// behaviourally: (1) hub dense source request/response, (2) state store read/old-state/update,
// (3) RQ shim request/response, (4) LIF lane in/out, (5) spike-store sink; plus the parent
// (cfg/session/done handshake, reservation, ownership receipts).
// Independence: ownership counters fed to the DUT (hub requests/responses, state completed, RQ credits,
// state phase) come from TB counters built from observed handshakes, never from DUT outputs.
// Honest limits: (a) word-address constants (A/B bases, selector, raw tail masks, byte gather) are
// transcribed from the RTL table, so they prove self-consistency only, not an independent oracle;
// (b) RQ/LIF arithmetic is modelled by a deterministic hash and only the join/pass-through is checked;
// the arithmetic is covered by TB_REQUANT / TB_LIF. Seeds are fixed (LFSR constant). No plusargs.
`timescale 1ns/1ps
`define CHK(c, m) begin checks = checks + 1; if (!(c)) begin errors = errors + 1; if (errors <= 40) $display("TB_P10_LJ_EQ: FAIL t=%0t %0s", $time, m); end end
`define CHKI(c, m) begin inv_checks = inv_checks + 1; if (!(c)) begin errors = errors + 1; if (errors <= 40) $display("TB_P10_LJ_EQ: FAIL(inv) t=%0t %0s", $time, m); end end

module tb_p10_lif_serial_join_equiv #(parameter CFG_PT = 1'b0);
    parameter GG = 0;
    localparam [2:0] S_IDLE=3'd0, S_GATHER=3'd1, S_SRC=3'd2, S_LEGS=3'd3, S_JOIN=3'd4, S_LIF=3'd5, S_DONE=3'd6;

    reg clk = 0;
    always #5 clk = ~clk;

    integer checks = 0, inv_checks = 0, errors = 0, inv_cycles = 0, retires_total = 0;
    integer sessions_done = 0, resets_done = 0, glitches_done = 0, faults_done = 0;
    integer stall_hreq = 0, stall_leg = 0, stall_lifin = 0, stall_ret = 0;
    reg [31:0] lfsr = 32'h1BADCAFE;
    function [31:0] urand(input [31:0] n);   // 0..n-1, fixed-seed xorshift
        begin
            lfsr = lfsr ^ (lfsr << 13); lfsr = lfsr ^ (lfsr >> 17); lfsr = lfsr ^ (lfsr << 5);
            urand = lfsr % n;
        end
    endfunction

    // ---------------- DUT inputs driven by the sequencer ----------------
    reg rst_n = 0, guard_failed = 0, guard_kill = 0;
    reg cfg_valid = 0; reg [31:0] cfg_tag = 0; reg [2943:0] cfg_values = 0; reg cfg_registry_valid = 1;
    reg session_valid = 0; reg done_ready = 0;
    // ---------------- DUT inputs driven by the partner models ----------------
    reg hub_dense_req_ready = 0, hub_candidate_dense_ready = 0;
    reg hub_candidate_rsp_valid = 0, hub_rsp_valid = 0; reg [1:0] hub_rsp_kind = 0; reg hub_rsp_pool = 0;
    reg [63:0] hub_rsp_lease = 0, hub_rsp_job = 0; reg [127:0] hub_rsp_shared = 0;
    reg [15:0] hub_rsp_dense_tail_valid = 0; reg [31:0] hub_rsp_tag = 0;
    reg state_req_ready = 0, state_candidate_req_ready = 0, state_candidate_old_valid = 0, state_old_valid = 0;
    reg [191:0] state_old_state = 0; reg [2:0] state_old_group = 0; reg [9:0] state_old_pixel = 0;
    reg [31:0] state_old_tag = 0; reg [11:0] state_old_tail_mask = 0;
    reg state_candidate_update_ready = 0, state_update_ready = 0;
    reg rq_candidate_req_ready = 0, rq_req_ready = 0, rq_candidate_rsp_valid = 0, rq_rsp_valid = 0;
    reg [189:0] rq_rsp_metadata = 0; reg [383:0] rq_rsp_payload = 0; reg [11:0] rq_rsp_error = 0;
    reg lif_in_ready = 0, lif_out_valid = 0; reg [191:0] lif_out_state = 0;
    reg [11:0] lif_out_spike = 0, lif_out_saturated = 0, lif_out_error = 0;
    reg [31:0] lif_out_tag = 0; reg [383:0] lif_out_lane_tag = 0; reg lif_coherence_fault = 0;
    reg spike_candidate_ready = 0, spike_ready = 0;

    // ---------------- parent / session model ----------------
    reg own_en = 0, lease_flip = 0, corr_flip = 0, res_valid = 0;
    reg [873:0] sess_setup = 0;
    reg [31:0] jbase = 0, tbase = 0, sess_salt = 0;
    reg [2943:0] cfg_acc = 0;
    integer retired = 0, hub_req_cnt = 0, hub_rsp_cnt = 0, st_completed = 0, rq_credits = 0;
    reg [1:0] st_phase = 0;
    wire [873:0] session_setup = sess_setup;
    wire pub_source_started = own_en, pub_source_materialization_valid = own_en, pub_state_begin_acked = own_en;
    wire pub_state_warm = sess_setup[873];
    wire pub_rq_context_valid = own_en; wire [1:0] pub_rq_producer = 2'd2;
    wire [31:0] pub_rq_context_tag = sess_setup[159:128], pub_rq_destination_tag = sess_setup[191:160];
    wire [7:0] pub_rq_channels = 8'd64; wire [15:0] pub_rq_plane = 16'd960;
    wire pub_spike_claim_acked = own_en, pub_spike_layout_valid = own_en;
    wire pub_numeric_continuity_valid = own_en, pub_lif_drained = own_en;
    wire reservation_valid = res_valid;
    wire [31:0] reservation_tag = jbase + retired;
    wire [31:0] reservation_spike_claim = sess_setup[127:96];
    wire hub_owner_valid = own_en; wire [1:0] hub_owner_kind = 2'd0;
    wire hub_owner_pool = sess_setup[192];
    wire [63:0] hub_owner_lease = sess_setup[256:193] ^ {63'd0, lease_flip};
    wire [63:0] hub_owner_job = sess_setup[320:257];
    wire [31:0] hub_owner_corr = sess_setup[352:321] ^ {31'd0, corr_flip};
    wire [15:0] hub_owner_expected = 16'd5760;
    wire [15:0] hub_owner_requests = hub_req_cnt[15:0], hub_owner_responses = hub_rsp_cnt[15:0];
    wire state_owner_active = own_en;
    wire [31:0] state_owner_epoch = sess_setup[384:353];
    wire [63:0] state_owner_frame = sess_setup[448:385];
    wire [1:0] state_owner_phase = st_phase;
    wire [12:0] state_owner_completed = st_completed[12:0];
    wire spike_owner_valid = own_en;
    wire [63:0] spike_owner_lease = sess_setup[704:641], spike_owner_job = sess_setup[320:257];
    wire [31:0] spike_owner_claim = sess_setup[127:96];
    wire [2:0] rq_credits_used = rq_credits[2:0];
    wire state_old_state_valid = sess_setup[873];

    // ---------------- DUT outputs ----------------
    wire cfg_ready, session_ready, done_valid; wire [873:0] done_setup; wire [12:0] done_count;
    wire retire_pulse;
    wire hub_dense_req_valid, hub_dense_req_pool; wire [63:0] hub_dense_req_lease, hub_dense_req_job;
    wire [1:0] hub_dense_req_depth_a, hub_dense_req_depth_b; wire [9:0] hub_dense_req_row_a, hub_dense_req_row_b;
    wire [3:0] hub_dense_req_selector; wire hub_dense_req_packed_s1; wire [15:0] hub_dense_req_tail_valid;
    wire [31:0] hub_dense_req_tag; wire hub_rsp_ready;
    wire state_req_valid; wire [2:0] state_req_group; wire [9:0] state_req_pixel; wire [31:0] state_req_tag;
    wire state_old_ready, state_update_valid; wire [191:0] state_update_state; wire [31:0] state_update_tag;
    wire [11:0] state_update_error;
    wire rq_req_valid; wire [1:0] rq_req_kind; wire [31:0] rq_req_transaction_tag, rq_req_source_tag;
    wire [11:0] rq_req_lane_mask; wire [15:0] rq_req_pixel_index; wire [7:0] rq_req_channel_base;
    wire [383:0] rq_req_acc; wire [287:0] rq_req_multiplier; wire [71:0] rq_req_shift;
    wire [11:0] rq_req_relu, rq_req_source_error; wire rq_rsp_ready;
    wire lif_in_valid, lif_in_state_valid; wire [191:0] lif_in_old_state; wire [383:0] lif_in_current;
    wire [191:0] lif_in_threshold; wire [31:0] lif_in_tag; wire lif_out_ready;
    wire spike_valid; wire [31:0] spike_tag; wire [2:0] spike_group; wire [9:0] spike_pixel;
    wire [11:0] spike_lane_mask, spike_value, spike_saturated, spike_error;
    wire [63:0] spike_lease, spike_job; wire [31:0] spike_claim, spike_cfg_tag, spike_context_tag, spike_destination_tag;
    wire [511:0] spike_reference_bundle; wire [6:0] spike_reference_available; wire spike_reference_valid;
    wire obs_W, obs_O, obs_local_sticky; wire [7:0] obs_current_code; wire [1:0] obs_record_origin;
    wire [4:0] obs_record_available; wire [31:0] obs_transaction_tag, obs_context_tag, obs_source_tag, obs_destination_tag;
    wire [11:0] obs_lane_error; wire [31:0] obs_expected_tag; wire obs_expected_tag_available;
    wire candidate_cfg_ready, candidate_session_ready, candidate_done_valid, candidate_source_req_fire;
    wire candidate_source_capture, candidate_old_capture, candidate_rq_admit, candidate_lif_admit, candidate_retire;
    wire owner_cfg_valid; wire [31:0] owner_cfg_tag; wire owner_active; wire [2:0] owner_phase; wire [873:0] owner_setup;
    wire [2:0] owner_group; wire [9:0] owner_pixel; wire [12:0] owner_count; wire [31:0] owner_j, owner_t;
    wire [11:0] owner_lane_mask; wire [511:0] owner_reference_bundle; wire [6:0] owner_reference_available;
    wire owner_reference_valid, current_valid; wire [95:0] current_s8_96; wire old_held; wire [191:0] old_state;
    wire state_leg_sent, rq_leg_sent, reserved; wire [383:0] rq_to_lif_current;
    wire busy, empty, fault, diagnostic_valid; wire [7:0] diagnostic_code; wire [31:0] diagnostic_tag, diagnostic_expected_tag;

    wire cfg_ready_v;
    wire session_ready_v;
    wire done_valid_v;
    wire [873:0] done_setup_v;
    wire [12:0] done_count_v;
    wire retire_pulse_v;
    wire hub_dense_req_valid_v;
    wire hub_dense_req_pool_v;
    wire [63:0] hub_dense_req_lease_v;
    wire [63:0] hub_dense_req_job_v;
    wire [1:0] hub_dense_req_depth_a_v;
    wire [1:0] hub_dense_req_depth_b_v;
    wire [9:0] hub_dense_req_row_a_v;
    wire [9:0] hub_dense_req_row_b_v;
    wire [3:0] hub_dense_req_selector_v;
    wire hub_dense_req_packed_s1_v;
    wire [15:0] hub_dense_req_tail_valid_v;
    wire [31:0] hub_dense_req_tag_v;
    wire hub_rsp_ready_v;
    wire state_req_valid_v;
    wire [2:0] state_req_group_v;
    wire [9:0] state_req_pixel_v;
    wire [31:0] state_req_tag_v;
    wire state_old_ready_v;
    wire state_update_valid_v;
    wire [191:0] state_update_state_v;
    wire [31:0] state_update_tag_v;
    wire [11:0] state_update_error_v;
    wire rq_req_valid_v;
    wire [1:0] rq_req_kind_v;
    wire [31:0] rq_req_transaction_tag_v;
    wire [31:0] rq_req_source_tag_v;
    wire [11:0] rq_req_lane_mask_v;
    wire [15:0] rq_req_pixel_index_v;
    wire [7:0] rq_req_channel_base_v;
    wire [383:0] rq_req_acc_v;
    wire [287:0] rq_req_multiplier_v;
    wire [71:0] rq_req_shift_v;
    wire [11:0] rq_req_relu_v;
    wire [11:0] rq_req_source_error_v;
    wire rq_rsp_ready_v;
    wire lif_in_valid_v;
    wire lif_in_state_valid_v;
    wire [191:0] lif_in_old_state_v;
    wire [383:0] lif_in_current_v;
    wire [191:0] lif_in_threshold_v;
    wire [31:0] lif_in_tag_v;
    wire lif_out_ready_v;
    wire spike_valid_v;
    wire [31:0] spike_tag_v;
    wire [2:0] spike_group_v;
    wire [9:0] spike_pixel_v;
    wire [11:0] spike_lane_mask_v;
    wire [11:0] spike_value_v;
    wire [11:0] spike_saturated_v;
    wire [11:0] spike_error_v;
    wire [63:0] spike_lease_v;
    wire [63:0] spike_job_v;
    wire [31:0] spike_claim_v;
    wire [31:0] spike_cfg_tag_v;
    wire [31:0] spike_context_tag_v;
    wire [31:0] spike_destination_tag_v;
    wire [511:0] spike_reference_bundle_v;
    wire [6:0] spike_reference_available_v;
    wire spike_reference_valid_v;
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
    wire [31:0] obs_expected_tag_v;
    wire obs_expected_tag_available_v;
    wire candidate_cfg_ready_v;
    wire candidate_session_ready_v;
    wire candidate_done_valid_v;
    wire candidate_source_req_fire_v;
    wire candidate_source_capture_v;
    wire candidate_old_capture_v;
    wire candidate_rq_admit_v;
    wire candidate_lif_admit_v;
    wire candidate_retire_v;
    wire owner_cfg_valid_v;
    wire [31:0] owner_cfg_tag_v;
    wire owner_active_v;
    wire [2:0] owner_phase_v;
    wire [873:0] owner_setup_v;
    wire [2:0] owner_group_v;
    wire [9:0] owner_pixel_v;
    wire [12:0] owner_count_v;
    wire [31:0] owner_j_v;
    wire [31:0] owner_t_v;
    wire [11:0] owner_lane_mask_v;
    wire [511:0] owner_reference_bundle_v;
    wire [6:0] owner_reference_available_v;
    wire owner_reference_valid_v;
    wire current_valid_v;
    wire [95:0] current_s8_96_v;
    wire old_held_v;
    wire [191:0] old_state_v;
    wire state_leg_sent_v;
    wire rq_leg_sent_v;
    wire reserved_v;
    wire [383:0] rq_to_lif_current_v;
    wire busy_v;
    wire empty_v;
    wire fault_v;
    wire diagnostic_valid_v;
    wire [7:0] diagnostic_code_v;
    wire [31:0] diagnostic_tag_v;
    wire [31:0] diagnostic_expected_tag_v;
    eits_lif_serial_join #(.GLOBAL_GUARD(GG)) dut (.*);
    eits_p10_lif_serial_join #(.GLOBAL_GUARD(1'b0), .CFG_PASS_THROUGH(CFG_PT), .GROUP_CFG_MODE(1'b0)) dut_var (
        .clk(clk),
        .rst_n(rst_n),
        .guard_failed(guard_failed),
        .guard_kill(guard_kill),
        .cfg_valid(cfg_valid),
        .cfg_tag(cfg_tag),
        .cfg_values(cfg_values),
        .cfg_registry_valid(cfg_registry_valid),
        .cfg_ready(cfg_ready_v),
        .session_valid(session_valid),
        .session_setup(session_setup),
        .done_ready(done_ready),
        .session_ready(session_ready_v),
        .done_valid(done_valid_v),
        .done_setup(done_setup_v),
        .done_count(done_count_v),
        .pub_source_started(pub_source_started),
        .pub_source_materialization_valid(pub_source_materialization_valid),
        .pub_state_begin_acked(pub_state_begin_acked),
        .pub_state_warm(pub_state_warm),
        .pub_rq_context_valid(pub_rq_context_valid),
        .pub_rq_producer(pub_rq_producer),
        .pub_rq_context_tag(pub_rq_context_tag),
        .pub_rq_destination_tag(pub_rq_destination_tag),
        .pub_rq_channels(pub_rq_channels),
        .pub_rq_plane(pub_rq_plane),
        .pub_spike_claim_acked(pub_spike_claim_acked),
        .pub_spike_layout_valid(pub_spike_layout_valid),
        .pub_numeric_continuity_valid(pub_numeric_continuity_valid),
        .pub_lif_drained(pub_lif_drained),
        .reservation_valid(reservation_valid),
        .reservation_tag(reservation_tag),
        .reservation_spike_claim(reservation_spike_claim),
        .retire_pulse(retire_pulse_v),
        .hub_owner_valid(hub_owner_valid),
        .hub_owner_kind(hub_owner_kind),
        .hub_owner_pool(hub_owner_pool),
        .hub_owner_lease(hub_owner_lease),
        .hub_owner_job(hub_owner_job),
        .hub_owner_corr(hub_owner_corr),
        .hub_owner_expected(hub_owner_expected),
        .hub_owner_requests(hub_owner_requests),
        .hub_owner_responses(hub_owner_responses),
        .state_owner_active(state_owner_active),
        .state_owner_epoch(state_owner_epoch),
        .state_owner_frame(state_owner_frame),
        .state_owner_phase(state_owner_phase),
        .state_owner_completed(state_owner_completed),
        .spike_owner_valid(spike_owner_valid),
        .spike_owner_lease(spike_owner_lease),
        .spike_owner_job(spike_owner_job),
        .spike_owner_claim(spike_owner_claim),
        .rq_credits_used(rq_credits_used),
        .hub_dense_req_ready(hub_dense_req_ready),
        .hub_candidate_dense_ready(hub_candidate_dense_ready),
        .hub_dense_req_valid(hub_dense_req_valid_v),
        .hub_dense_req_pool(hub_dense_req_pool_v),
        .hub_dense_req_lease(hub_dense_req_lease_v),
        .hub_dense_req_job(hub_dense_req_job_v),
        .hub_dense_req_depth_a(hub_dense_req_depth_a_v),
        .hub_dense_req_depth_b(hub_dense_req_depth_b_v),
        .hub_dense_req_row_a(hub_dense_req_row_a_v),
        .hub_dense_req_row_b(hub_dense_req_row_b_v),
        .hub_dense_req_selector(hub_dense_req_selector_v),
        .hub_dense_req_packed_s1(hub_dense_req_packed_s1_v),
        .hub_dense_req_tail_valid(hub_dense_req_tail_valid_v),
        .hub_dense_req_tag(hub_dense_req_tag_v),
        .hub_candidate_rsp_valid(hub_candidate_rsp_valid),
        .hub_rsp_valid(hub_rsp_valid),
        .hub_rsp_kind(hub_rsp_kind),
        .hub_rsp_pool(hub_rsp_pool),
        .hub_rsp_lease(hub_rsp_lease),
        .hub_rsp_job(hub_rsp_job),
        .hub_rsp_shared(hub_rsp_shared),
        .hub_rsp_dense_tail_valid(hub_rsp_dense_tail_valid),
        .hub_rsp_tag(hub_rsp_tag),
        .hub_rsp_ready(hub_rsp_ready_v),
        .state_req_ready(state_req_ready),
        .state_candidate_req_ready(state_candidate_req_ready),
        .state_req_valid(state_req_valid_v),
        .state_req_group(state_req_group_v),
        .state_req_pixel(state_req_pixel_v),
        .state_req_tag(state_req_tag_v),
        .state_candidate_old_valid(state_candidate_old_valid),
        .state_old_valid(state_old_valid),
        .state_old_state(state_old_state),
        .state_old_group(state_old_group),
        .state_old_pixel(state_old_pixel),
        .state_old_tag(state_old_tag),
        .state_old_tail_mask(state_old_tail_mask),
        .state_old_state_valid(state_old_state_valid),
        .state_old_ready(state_old_ready_v),
        .state_candidate_update_ready(state_candidate_update_ready),
        .state_update_ready(state_update_ready),
        .state_update_valid(state_update_valid_v),
        .state_update_state(state_update_state_v),
        .state_update_tag(state_update_tag_v),
        .state_update_error(state_update_error_v),
        .rq_candidate_req_ready(rq_candidate_req_ready),
        .rq_req_ready(rq_req_ready),
        .rq_req_valid(rq_req_valid_v),
        .rq_req_kind(rq_req_kind_v),
        .rq_req_transaction_tag(rq_req_transaction_tag_v),
        .rq_req_source_tag(rq_req_source_tag_v),
        .rq_req_lane_mask(rq_req_lane_mask_v),
        .rq_req_pixel_index(rq_req_pixel_index_v),
        .rq_req_channel_base(rq_req_channel_base_v),
        .rq_req_acc(rq_req_acc_v),
        .rq_req_multiplier(rq_req_multiplier_v),
        .rq_req_shift(rq_req_shift_v),
        .rq_req_relu(rq_req_relu_v),
        .rq_req_source_error(rq_req_source_error_v),
        .rq_candidate_rsp_valid(rq_candidate_rsp_valid),
        .rq_rsp_valid(rq_rsp_valid),
        .rq_rsp_metadata(rq_rsp_metadata),
        .rq_rsp_payload(rq_rsp_payload),
        .rq_rsp_error(rq_rsp_error),
        .rq_rsp_ready(rq_rsp_ready_v),
        .lif_in_ready(lif_in_ready),
        .lif_in_valid(lif_in_valid_v),
        .lif_in_state_valid(lif_in_state_valid_v),
        .lif_in_old_state(lif_in_old_state_v),
        .lif_in_current(lif_in_current_v),
        .lif_in_threshold(lif_in_threshold_v),
        .lif_in_tag(lif_in_tag_v),
        .lif_out_valid(lif_out_valid),
        .lif_out_state(lif_out_state),
        .lif_out_spike(lif_out_spike),
        .lif_out_saturated(lif_out_saturated),
        .lif_out_error(lif_out_error),
        .lif_out_tag(lif_out_tag),
        .lif_out_lane_tag(lif_out_lane_tag),
        .lif_coherence_fault(lif_coherence_fault),
        .lif_out_ready(lif_out_ready_v),
        .spike_candidate_ready(spike_candidate_ready),
        .spike_ready(spike_ready),
        .spike_valid(spike_valid_v),
        .spike_tag(spike_tag_v),
        .spike_group(spike_group_v),
        .spike_pixel(spike_pixel_v),
        .spike_lane_mask(spike_lane_mask_v),
        .spike_value(spike_value_v),
        .spike_saturated(spike_saturated_v),
        .spike_error(spike_error_v),
        .spike_lease(spike_lease_v),
        .spike_job(spike_job_v),
        .spike_claim(spike_claim_v),
        .spike_cfg_tag(spike_cfg_tag_v),
        .spike_context_tag(spike_context_tag_v),
        .spike_destination_tag(spike_destination_tag_v),
        .spike_reference_bundle(spike_reference_bundle_v),
        .spike_reference_available(spike_reference_available_v),
        .spike_reference_valid(spike_reference_valid_v),
        .obs_W(obs_W_v),
        .obs_O(obs_O_v),
        .obs_local_sticky(obs_local_sticky_v),
        .obs_current_code(obs_current_code_v),
        .obs_record_origin(obs_record_origin_v),
        .obs_record_available(obs_record_available_v),
        .obs_transaction_tag(obs_transaction_tag_v),
        .obs_context_tag(obs_context_tag_v),
        .obs_source_tag(obs_source_tag_v),
        .obs_destination_tag(obs_destination_tag_v),
        .obs_lane_error(obs_lane_error_v),
        .obs_expected_tag(obs_expected_tag_v),
        .obs_expected_tag_available(obs_expected_tag_available_v),
        .candidate_cfg_ready(candidate_cfg_ready_v),
        .candidate_session_ready(candidate_session_ready_v),
        .candidate_done_valid(candidate_done_valid_v),
        .candidate_source_req_fire(candidate_source_req_fire_v),
        .candidate_source_capture(candidate_source_capture_v),
        .candidate_old_capture(candidate_old_capture_v),
        .candidate_rq_admit(candidate_rq_admit_v),
        .candidate_lif_admit(candidate_lif_admit_v),
        .candidate_retire(candidate_retire_v),
        .owner_cfg_valid(owner_cfg_valid_v),
        .owner_cfg_tag(owner_cfg_tag_v),
        .owner_active(owner_active_v),
        .owner_phase(owner_phase_v),
        .owner_setup(owner_setup_v),
        .owner_group(owner_group_v),
        .owner_pixel(owner_pixel_v),
        .owner_count(owner_count_v),
        .owner_j(owner_j_v),
        .owner_t(owner_t_v),
        .owner_lane_mask(owner_lane_mask_v),
        .owner_reference_bundle(owner_reference_bundle_v),
        .owner_reference_available(owner_reference_available_v),
        .owner_reference_valid(owner_reference_valid_v),
        .current_valid(current_valid_v),
        .current_s8_96(current_s8_96_v),
        .old_held(old_held_v),
        .old_state(old_state_v),
        .state_leg_sent(state_leg_sent_v),
        .rq_leg_sent(rq_leg_sent_v),
        .reserved(reserved_v),
        .rq_to_lif_current(rq_to_lif_current_v),
        .busy(busy_v),
        .empty(empty_v),
        .fault(fault_v),
        .diagnostic_valid(diagnostic_valid_v),
        .diagnostic_code(diagnostic_code_v),
        .diagnostic_tag(diagnostic_tag_v),
        .diagnostic_expected_tag(diagnostic_expected_tag_v)
    );

    // DUT-vs-DUT comparison every cycle (P10 variant equivalence, D1 / VM-03); NOTE-4: X-aware
    always @(posedge clk) begin
        if (rst_n) begin
            checks = checks + 1;
            if (!$isunknown(cfg_ready) && (cfg_ready !== cfg_ready_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH cfg_ready ref=%h var=%h (t=%0t)", cfg_ready, cfg_ready_v, $time); end
            checks = checks + 1;
            if (!$isunknown(session_ready) && (session_ready !== session_ready_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH session_ready ref=%h var=%h (t=%0t)", session_ready, session_ready_v, $time); end
            checks = checks + 1;
            if (!$isunknown(done_valid) && (done_valid !== done_valid_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH done_valid ref=%h var=%h (t=%0t)", done_valid, done_valid_v, $time); end
            checks = checks + 1;
            if (!$isunknown(done_setup) && (done_setup !== done_setup_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH done_setup ref=%h var=%h (t=%0t)", done_setup, done_setup_v, $time); end
            checks = checks + 1;
            if (!$isunknown(done_count) && (done_count !== done_count_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH done_count ref=%h var=%h (t=%0t)", done_count, done_count_v, $time); end
            checks = checks + 1;
            if (!$isunknown(retire_pulse) && (retire_pulse !== retire_pulse_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH retire_pulse ref=%h var=%h (t=%0t)", retire_pulse, retire_pulse_v, $time); end
            checks = checks + 1;
            if (!$isunknown(hub_dense_req_valid) && (hub_dense_req_valid !== hub_dense_req_valid_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH hub_dense_req_valid ref=%h var=%h (t=%0t)", hub_dense_req_valid, hub_dense_req_valid_v, $time); end
            checks = checks + 1;
            if (!$isunknown(hub_dense_req_pool) && (hub_dense_req_pool !== hub_dense_req_pool_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH hub_dense_req_pool ref=%h var=%h (t=%0t)", hub_dense_req_pool, hub_dense_req_pool_v, $time); end
            checks = checks + 1;
            if (!$isunknown(hub_dense_req_lease) && (hub_dense_req_lease !== hub_dense_req_lease_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH hub_dense_req_lease ref=%h var=%h (t=%0t)", hub_dense_req_lease, hub_dense_req_lease_v, $time); end
            checks = checks + 1;
            if (!$isunknown(hub_dense_req_job) && (hub_dense_req_job !== hub_dense_req_job_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH hub_dense_req_job ref=%h var=%h (t=%0t)", hub_dense_req_job, hub_dense_req_job_v, $time); end
            checks = checks + 1;
            if (!$isunknown(hub_dense_req_depth_a) && (hub_dense_req_depth_a !== hub_dense_req_depth_a_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH hub_dense_req_depth_a ref=%h var=%h (t=%0t)", hub_dense_req_depth_a, hub_dense_req_depth_a_v, $time); end
            checks = checks + 1;
            if (!$isunknown(hub_dense_req_depth_b) && (hub_dense_req_depth_b !== hub_dense_req_depth_b_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH hub_dense_req_depth_b ref=%h var=%h (t=%0t)", hub_dense_req_depth_b, hub_dense_req_depth_b_v, $time); end
            checks = checks + 1;
            if (!$isunknown(hub_dense_req_row_a) && (hub_dense_req_row_a !== hub_dense_req_row_a_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH hub_dense_req_row_a ref=%h var=%h (t=%0t)", hub_dense_req_row_a, hub_dense_req_row_a_v, $time); end
            checks = checks + 1;
            if (!$isunknown(hub_dense_req_row_b) && (hub_dense_req_row_b !== hub_dense_req_row_b_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH hub_dense_req_row_b ref=%h var=%h (t=%0t)", hub_dense_req_row_b, hub_dense_req_row_b_v, $time); end
            checks = checks + 1;
            if (!$isunknown(hub_dense_req_selector) && (hub_dense_req_selector !== hub_dense_req_selector_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH hub_dense_req_selector ref=%h var=%h (t=%0t)", hub_dense_req_selector, hub_dense_req_selector_v, $time); end
            checks = checks + 1;
            if (!$isunknown(hub_dense_req_packed_s1) && (hub_dense_req_packed_s1 !== hub_dense_req_packed_s1_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH hub_dense_req_packed_s1 ref=%h var=%h (t=%0t)", hub_dense_req_packed_s1, hub_dense_req_packed_s1_v, $time); end
            checks = checks + 1;
            if (!$isunknown(hub_dense_req_tail_valid) && (hub_dense_req_tail_valid !== hub_dense_req_tail_valid_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH hub_dense_req_tail_valid ref=%h var=%h (t=%0t)", hub_dense_req_tail_valid, hub_dense_req_tail_valid_v, $time); end
            checks = checks + 1;
            if (!$isunknown(hub_dense_req_tag) && (hub_dense_req_tag !== hub_dense_req_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH hub_dense_req_tag ref=%h var=%h (t=%0t)", hub_dense_req_tag, hub_dense_req_tag_v, $time); end
            checks = checks + 1;
            if (!$isunknown(hub_rsp_ready) && (hub_rsp_ready !== hub_rsp_ready_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH hub_rsp_ready ref=%h var=%h (t=%0t)", hub_rsp_ready, hub_rsp_ready_v, $time); end
            checks = checks + 1;
            if (!$isunknown(state_req_valid) && (state_req_valid !== state_req_valid_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH state_req_valid ref=%h var=%h (t=%0t)", state_req_valid, state_req_valid_v, $time); end
            checks = checks + 1;
            if (!$isunknown(state_req_group) && (state_req_group !== state_req_group_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH state_req_group ref=%h var=%h (t=%0t)", state_req_group, state_req_group_v, $time); end
            checks = checks + 1;
            if (!$isunknown(state_req_pixel) && (state_req_pixel !== state_req_pixel_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH state_req_pixel ref=%h var=%h (t=%0t)", state_req_pixel, state_req_pixel_v, $time); end
            checks = checks + 1;
            if (!$isunknown(state_req_tag) && (state_req_tag !== state_req_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH state_req_tag ref=%h var=%h (t=%0t)", state_req_tag, state_req_tag_v, $time); end
            checks = checks + 1;
            if (!$isunknown(state_old_ready) && (state_old_ready !== state_old_ready_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH state_old_ready ref=%h var=%h (t=%0t)", state_old_ready, state_old_ready_v, $time); end
            checks = checks + 1;
            if (!$isunknown(state_update_valid) && (state_update_valid !== state_update_valid_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH state_update_valid ref=%h var=%h (t=%0t)", state_update_valid, state_update_valid_v, $time); end
            checks = checks + 1;
            if (!$isunknown(state_update_state) && (state_update_state !== state_update_state_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH state_update_state ref=%h var=%h (t=%0t)", state_update_state, state_update_state_v, $time); end
            checks = checks + 1;
            if (!$isunknown(state_update_tag) && (state_update_tag !== state_update_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH state_update_tag ref=%h var=%h (t=%0t)", state_update_tag, state_update_tag_v, $time); end
            checks = checks + 1;
            if (!$isunknown(state_update_error) && (state_update_error !== state_update_error_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH state_update_error ref=%h var=%h (t=%0t)", state_update_error, state_update_error_v, $time); end
            checks = checks + 1;
            if (!$isunknown(rq_req_valid) && (rq_req_valid !== rq_req_valid_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH rq_req_valid ref=%h var=%h (t=%0t)", rq_req_valid, rq_req_valid_v, $time); end
            checks = checks + 1;
            if (!$isunknown(rq_req_kind) && (rq_req_kind !== rq_req_kind_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH rq_req_kind ref=%h var=%h (t=%0t)", rq_req_kind, rq_req_kind_v, $time); end
            checks = checks + 1;
            if (!$isunknown(rq_req_transaction_tag) && (rq_req_transaction_tag !== rq_req_transaction_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH rq_req_transaction_tag ref=%h var=%h (t=%0t)", rq_req_transaction_tag, rq_req_transaction_tag_v, $time); end
            checks = checks + 1;
            if (!$isunknown(rq_req_source_tag) && (rq_req_source_tag !== rq_req_source_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH rq_req_source_tag ref=%h var=%h (t=%0t)", rq_req_source_tag, rq_req_source_tag_v, $time); end
            checks = checks + 1;
            if (!$isunknown(rq_req_lane_mask) && (rq_req_lane_mask !== rq_req_lane_mask_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH rq_req_lane_mask ref=%h var=%h (t=%0t)", rq_req_lane_mask, rq_req_lane_mask_v, $time); end
            checks = checks + 1;
            if (!$isunknown(rq_req_pixel_index) && (rq_req_pixel_index !== rq_req_pixel_index_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH rq_req_pixel_index ref=%h var=%h (t=%0t)", rq_req_pixel_index, rq_req_pixel_index_v, $time); end
            checks = checks + 1;
            if (!$isunknown(rq_req_channel_base) && (rq_req_channel_base !== rq_req_channel_base_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH rq_req_channel_base ref=%h var=%h (t=%0t)", rq_req_channel_base, rq_req_channel_base_v, $time); end
            checks = checks + 1;
            if (!$isunknown(rq_req_acc) && (rq_req_acc !== rq_req_acc_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH rq_req_acc ref=%h var=%h (t=%0t)", rq_req_acc, rq_req_acc_v, $time); end
            checks = checks + 1;
            if (!$isunknown(rq_req_multiplier) && (rq_req_multiplier !== rq_req_multiplier_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH rq_req_multiplier ref=%h var=%h (t=%0t)", rq_req_multiplier, rq_req_multiplier_v, $time); end
            checks = checks + 1;
            if (!$isunknown(rq_req_shift) && (rq_req_shift !== rq_req_shift_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH rq_req_shift ref=%h var=%h (t=%0t)", rq_req_shift, rq_req_shift_v, $time); end
            checks = checks + 1;
            if (!$isunknown(rq_req_relu) && (rq_req_relu !== rq_req_relu_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH rq_req_relu ref=%h var=%h (t=%0t)", rq_req_relu, rq_req_relu_v, $time); end
            checks = checks + 1;
            if (!$isunknown(rq_req_source_error) && (rq_req_source_error !== rq_req_source_error_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH rq_req_source_error ref=%h var=%h (t=%0t)", rq_req_source_error, rq_req_source_error_v, $time); end
            checks = checks + 1;
            if (!$isunknown(rq_rsp_ready) && (rq_rsp_ready !== rq_rsp_ready_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH rq_rsp_ready ref=%h var=%h (t=%0t)", rq_rsp_ready, rq_rsp_ready_v, $time); end
            checks = checks + 1;
            if (!$isunknown(lif_in_valid) && (lif_in_valid !== lif_in_valid_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH lif_in_valid ref=%h var=%h (t=%0t)", lif_in_valid, lif_in_valid_v, $time); end
            checks = checks + 1;
            if (!$isunknown(lif_in_state_valid) && (lif_in_state_valid !== lif_in_state_valid_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH lif_in_state_valid ref=%h var=%h (t=%0t)", lif_in_state_valid, lif_in_state_valid_v, $time); end
            checks = checks + 1;
            if (!$isunknown(lif_in_old_state) && (lif_in_old_state !== lif_in_old_state_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH lif_in_old_state ref=%h var=%h (t=%0t)", lif_in_old_state, lif_in_old_state_v, $time); end
            checks = checks + 1;
            if (!$isunknown(lif_in_current) && (lif_in_current !== lif_in_current_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH lif_in_current ref=%h var=%h (t=%0t)", lif_in_current, lif_in_current_v, $time); end
            checks = checks + 1;
            if (!$isunknown(lif_in_threshold) && (lif_in_threshold !== lif_in_threshold_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH lif_in_threshold ref=%h var=%h (t=%0t)", lif_in_threshold, lif_in_threshold_v, $time); end
            checks = checks + 1;
            if (!$isunknown(lif_in_tag) && (lif_in_tag !== lif_in_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH lif_in_tag ref=%h var=%h (t=%0t)", lif_in_tag, lif_in_tag_v, $time); end
            checks = checks + 1;
            if (!$isunknown(lif_out_ready) && (lif_out_ready !== lif_out_ready_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH lif_out_ready ref=%h var=%h (t=%0t)", lif_out_ready, lif_out_ready_v, $time); end
            checks = checks + 1;
            if (!$isunknown(spike_valid) && (spike_valid !== spike_valid_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH spike_valid ref=%h var=%h (t=%0t)", spike_valid, spike_valid_v, $time); end
            checks = checks + 1;
            if (!$isunknown(spike_tag) && (spike_tag !== spike_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH spike_tag ref=%h var=%h (t=%0t)", spike_tag, spike_tag_v, $time); end
            checks = checks + 1;
            if (!$isunknown(spike_group) && (spike_group !== spike_group_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH spike_group ref=%h var=%h (t=%0t)", spike_group, spike_group_v, $time); end
            checks = checks + 1;
            if (!$isunknown(spike_pixel) && (spike_pixel !== spike_pixel_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH spike_pixel ref=%h var=%h (t=%0t)", spike_pixel, spike_pixel_v, $time); end
            checks = checks + 1;
            if (!$isunknown(spike_lane_mask) && (spike_lane_mask !== spike_lane_mask_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH spike_lane_mask ref=%h var=%h (t=%0t)", spike_lane_mask, spike_lane_mask_v, $time); end
            checks = checks + 1;
            if (!$isunknown(spike_value) && (spike_value !== spike_value_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH spike_value ref=%h var=%h (t=%0t)", spike_value, spike_value_v, $time); end
            checks = checks + 1;
            if (!$isunknown(spike_saturated) && (spike_saturated !== spike_saturated_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH spike_saturated ref=%h var=%h (t=%0t)", spike_saturated, spike_saturated_v, $time); end
            checks = checks + 1;
            if (!$isunknown(spike_error) && (spike_error !== spike_error_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH spike_error ref=%h var=%h (t=%0t)", spike_error, spike_error_v, $time); end
            checks = checks + 1;
            if (!$isunknown(spike_lease) && (spike_lease !== spike_lease_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH spike_lease ref=%h var=%h (t=%0t)", spike_lease, spike_lease_v, $time); end
            checks = checks + 1;
            if (!$isunknown(spike_job) && (spike_job !== spike_job_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH spike_job ref=%h var=%h (t=%0t)", spike_job, spike_job_v, $time); end
            checks = checks + 1;
            if (!$isunknown(spike_claim) && (spike_claim !== spike_claim_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH spike_claim ref=%h var=%h (t=%0t)", spike_claim, spike_claim_v, $time); end
            checks = checks + 1;
            if (!$isunknown(spike_cfg_tag) && (spike_cfg_tag !== spike_cfg_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH spike_cfg_tag ref=%h var=%h (t=%0t)", spike_cfg_tag, spike_cfg_tag_v, $time); end
            checks = checks + 1;
            if (!$isunknown(spike_context_tag) && (spike_context_tag !== spike_context_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH spike_context_tag ref=%h var=%h (t=%0t)", spike_context_tag, spike_context_tag_v, $time); end
            checks = checks + 1;
            if (!$isunknown(spike_destination_tag) && (spike_destination_tag !== spike_destination_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH spike_destination_tag ref=%h var=%h (t=%0t)", spike_destination_tag, spike_destination_tag_v, $time); end
            checks = checks + 1;
            if (!$isunknown(spike_reference_bundle) && (spike_reference_bundle !== spike_reference_bundle_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH spike_reference_bundle ref=%h var=%h (t=%0t)", spike_reference_bundle, spike_reference_bundle_v, $time); end
            checks = checks + 1;
            if (!$isunknown(spike_reference_available) && (spike_reference_available !== spike_reference_available_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH spike_reference_available ref=%h var=%h (t=%0t)", spike_reference_available, spike_reference_available_v, $time); end
            checks = checks + 1;
            if (!$isunknown(spike_reference_valid) && (spike_reference_valid !== spike_reference_valid_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH spike_reference_valid ref=%h var=%h (t=%0t)", spike_reference_valid, spike_reference_valid_v, $time); end
            checks = checks + 1;
            if (!$isunknown(obs_W) && (obs_W !== obs_W_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH obs_W ref=%h var=%h (t=%0t)", obs_W, obs_W_v, $time); end
            checks = checks + 1;
            if (!$isunknown(obs_O) && (obs_O !== obs_O_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH obs_O ref=%h var=%h (t=%0t)", obs_O, obs_O_v, $time); end
            checks = checks + 1;
            if (!$isunknown(obs_local_sticky) && (obs_local_sticky !== obs_local_sticky_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH obs_local_sticky ref=%h var=%h (t=%0t)", obs_local_sticky, obs_local_sticky_v, $time); end
            checks = checks + 1;
            if (!$isunknown(obs_current_code) && (obs_current_code !== obs_current_code_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH obs_current_code ref=%h var=%h (t=%0t)", obs_current_code, obs_current_code_v, $time); end
            checks = checks + 1;
            if (!$isunknown(obs_record_origin) && (obs_record_origin !== obs_record_origin_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH obs_record_origin ref=%h var=%h (t=%0t)", obs_record_origin, obs_record_origin_v, $time); end
            checks = checks + 1;
            if (!$isunknown(obs_record_available) && (obs_record_available !== obs_record_available_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH obs_record_available ref=%h var=%h (t=%0t)", obs_record_available, obs_record_available_v, $time); end
            checks = checks + 1;
            if (!$isunknown(obs_transaction_tag) && (obs_transaction_tag !== obs_transaction_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH obs_transaction_tag ref=%h var=%h (t=%0t)", obs_transaction_tag, obs_transaction_tag_v, $time); end
            checks = checks + 1;
            if (!$isunknown(obs_context_tag) && (obs_context_tag !== obs_context_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH obs_context_tag ref=%h var=%h (t=%0t)", obs_context_tag, obs_context_tag_v, $time); end
            checks = checks + 1;
            if (!$isunknown(obs_source_tag) && (obs_source_tag !== obs_source_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH obs_source_tag ref=%h var=%h (t=%0t)", obs_source_tag, obs_source_tag_v, $time); end
            checks = checks + 1;
            if (!$isunknown(obs_destination_tag) && (obs_destination_tag !== obs_destination_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH obs_destination_tag ref=%h var=%h (t=%0t)", obs_destination_tag, obs_destination_tag_v, $time); end
            checks = checks + 1;
            if (!$isunknown(obs_lane_error) && (obs_lane_error !== obs_lane_error_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH obs_lane_error ref=%h var=%h (t=%0t)", obs_lane_error, obs_lane_error_v, $time); end
            checks = checks + 1;
            if (!$isunknown(obs_expected_tag) && (obs_expected_tag !== obs_expected_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH obs_expected_tag ref=%h var=%h (t=%0t)", obs_expected_tag, obs_expected_tag_v, $time); end
            checks = checks + 1;
            if (!$isunknown(obs_expected_tag_available) && (obs_expected_tag_available !== obs_expected_tag_available_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH obs_expected_tag_available ref=%h var=%h (t=%0t)", obs_expected_tag_available, obs_expected_tag_available_v, $time); end
            checks = checks + 1;
            if (!$isunknown(candidate_cfg_ready) && (candidate_cfg_ready !== candidate_cfg_ready_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH candidate_cfg_ready ref=%h var=%h (t=%0t)", candidate_cfg_ready, candidate_cfg_ready_v, $time); end
            checks = checks + 1;
            if (!$isunknown(candidate_session_ready) && (candidate_session_ready !== candidate_session_ready_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH candidate_session_ready ref=%h var=%h (t=%0t)", candidate_session_ready, candidate_session_ready_v, $time); end
            checks = checks + 1;
            if (!$isunknown(candidate_done_valid) && (candidate_done_valid !== candidate_done_valid_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH candidate_done_valid ref=%h var=%h (t=%0t)", candidate_done_valid, candidate_done_valid_v, $time); end
            checks = checks + 1;
            if (!$isunknown(candidate_source_req_fire) && (candidate_source_req_fire !== candidate_source_req_fire_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH candidate_source_req_fire ref=%h var=%h (t=%0t)", candidate_source_req_fire, candidate_source_req_fire_v, $time); end
            checks = checks + 1;
            if (!$isunknown(candidate_source_capture) && (candidate_source_capture !== candidate_source_capture_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH candidate_source_capture ref=%h var=%h (t=%0t)", candidate_source_capture, candidate_source_capture_v, $time); end
            checks = checks + 1;
            if (!$isunknown(candidate_old_capture) && (candidate_old_capture !== candidate_old_capture_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH candidate_old_capture ref=%h var=%h (t=%0t)", candidate_old_capture, candidate_old_capture_v, $time); end
            checks = checks + 1;
            if (!$isunknown(candidate_rq_admit) && (candidate_rq_admit !== candidate_rq_admit_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH candidate_rq_admit ref=%h var=%h (t=%0t)", candidate_rq_admit, candidate_rq_admit_v, $time); end
            checks = checks + 1;
            if (!$isunknown(candidate_lif_admit) && (candidate_lif_admit !== candidate_lif_admit_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH candidate_lif_admit ref=%h var=%h (t=%0t)", candidate_lif_admit, candidate_lif_admit_v, $time); end
            checks = checks + 1;
            if (!$isunknown(candidate_retire) && (candidate_retire !== candidate_retire_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH candidate_retire ref=%h var=%h (t=%0t)", candidate_retire, candidate_retire_v, $time); end
            checks = checks + 1;
            if (!$isunknown(owner_cfg_valid) && (owner_cfg_valid !== owner_cfg_valid_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH owner_cfg_valid ref=%h var=%h (t=%0t)", owner_cfg_valid, owner_cfg_valid_v, $time); end
            checks = checks + 1;
            if (!$isunknown(owner_cfg_tag) && (owner_cfg_tag !== owner_cfg_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH owner_cfg_tag ref=%h var=%h (t=%0t)", owner_cfg_tag, owner_cfg_tag_v, $time); end
            checks = checks + 1;
            if (!$isunknown(owner_active) && (owner_active !== owner_active_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH owner_active ref=%h var=%h (t=%0t)", owner_active, owner_active_v, $time); end
            checks = checks + 1;
            if (!$isunknown(owner_phase) && (owner_phase !== owner_phase_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH owner_phase ref=%h var=%h (t=%0t)", owner_phase, owner_phase_v, $time); end
            checks = checks + 1;
            if (!$isunknown(owner_setup) && (owner_setup !== owner_setup_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH owner_setup ref=%h var=%h (t=%0t)", owner_setup, owner_setup_v, $time); end
            checks = checks + 1;
            if (!$isunknown(owner_group) && (owner_group !== owner_group_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH owner_group ref=%h var=%h (t=%0t)", owner_group, owner_group_v, $time); end
            checks = checks + 1;
            if (!$isunknown(owner_pixel) && (owner_pixel !== owner_pixel_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH owner_pixel ref=%h var=%h (t=%0t)", owner_pixel, owner_pixel_v, $time); end
            checks = checks + 1;
            if (!$isunknown(owner_count) && (owner_count !== owner_count_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH owner_count ref=%h var=%h (t=%0t)", owner_count, owner_count_v, $time); end
            checks = checks + 1;
            if (!$isunknown(owner_j) && (owner_j !== owner_j_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH owner_j ref=%h var=%h (t=%0t)", owner_j, owner_j_v, $time); end
            checks = checks + 1;
            if (!$isunknown(owner_t) && (owner_t !== owner_t_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH owner_t ref=%h var=%h (t=%0t)", owner_t, owner_t_v, $time); end
            checks = checks + 1;
            if (!$isunknown(owner_lane_mask) && (owner_lane_mask !== owner_lane_mask_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH owner_lane_mask ref=%h var=%h (t=%0t)", owner_lane_mask, owner_lane_mask_v, $time); end
            checks = checks + 1;
            if (!$isunknown(owner_reference_bundle) && (owner_reference_bundle !== owner_reference_bundle_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH owner_reference_bundle ref=%h var=%h (t=%0t)", owner_reference_bundle, owner_reference_bundle_v, $time); end
            checks = checks + 1;
            if (!$isunknown(owner_reference_available) && (owner_reference_available !== owner_reference_available_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH owner_reference_available ref=%h var=%h (t=%0t)", owner_reference_available, owner_reference_available_v, $time); end
            checks = checks + 1;
            if (!$isunknown(owner_reference_valid) && (owner_reference_valid !== owner_reference_valid_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH owner_reference_valid ref=%h var=%h (t=%0t)", owner_reference_valid, owner_reference_valid_v, $time); end
            checks = checks + 1;
            if (!$isunknown(current_valid) && (current_valid !== current_valid_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH current_valid ref=%h var=%h (t=%0t)", current_valid, current_valid_v, $time); end
            checks = checks + 1;
            if (!$isunknown(current_s8_96) && (current_s8_96 !== current_s8_96_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH current_s8_96 ref=%h var=%h (t=%0t)", current_s8_96, current_s8_96_v, $time); end
            checks = checks + 1;
            if (!$isunknown(old_held) && (old_held !== old_held_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH old_held ref=%h var=%h (t=%0t)", old_held, old_held_v, $time); end
            checks = checks + 1;
            if (!$isunknown(old_state) && (old_state !== old_state_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH old_state ref=%h var=%h (t=%0t)", old_state, old_state_v, $time); end
            checks = checks + 1;
            if (!$isunknown(state_leg_sent) && (state_leg_sent !== state_leg_sent_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH state_leg_sent ref=%h var=%h (t=%0t)", state_leg_sent, state_leg_sent_v, $time); end
            checks = checks + 1;
            if (!$isunknown(rq_leg_sent) && (rq_leg_sent !== rq_leg_sent_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH rq_leg_sent ref=%h var=%h (t=%0t)", rq_leg_sent, rq_leg_sent_v, $time); end
            checks = checks + 1;
            if (!$isunknown(reserved) && (reserved !== reserved_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH reserved ref=%h var=%h (t=%0t)", reserved, reserved_v, $time); end
            checks = checks + 1;
            if (!$isunknown(rq_to_lif_current) && (rq_to_lif_current !== rq_to_lif_current_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH rq_to_lif_current ref=%h var=%h (t=%0t)", rq_to_lif_current, rq_to_lif_current_v, $time); end
            checks = checks + 1;
            if (!$isunknown(busy) && (busy !== busy_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH busy ref=%h var=%h (t=%0t)", busy, busy_v, $time); end
            checks = checks + 1;
            if (!$isunknown(empty) && (empty !== empty_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH empty ref=%h var=%h (t=%0t)", empty, empty_v, $time); end
            checks = checks + 1;
            if (!$isunknown(fault) && (fault !== fault_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH fault ref=%h var=%h (t=%0t)", fault, fault_v, $time); end
            checks = checks + 1;
            if (!$isunknown(diagnostic_valid) && (diagnostic_valid !== diagnostic_valid_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH diagnostic_valid ref=%h var=%h (t=%0t)", diagnostic_valid, diagnostic_valid_v, $time); end
            checks = checks + 1;
            if (!$isunknown(diagnostic_code) && (diagnostic_code !== diagnostic_code_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH diagnostic_code ref=%h var=%h (t=%0t)", diagnostic_code, diagnostic_code_v, $time); end
            checks = checks + 1;
            if (!$isunknown(diagnostic_tag) && (diagnostic_tag !== diagnostic_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH diagnostic_tag ref=%h var=%h (t=%0t)", diagnostic_tag, diagnostic_tag_v, $time); end
            checks = checks + 1;
            if (!$isunknown(diagnostic_expected_tag) && (diagnostic_expected_tag !== diagnostic_expected_tag_v)) begin errors = errors + 1; $display("TB_P10_LJ_EQ: MISMATCH diagnostic_expected_tag ref=%h var=%h (t=%0t)", diagnostic_expected_tag, diagnostic_expected_tag_v, $time); end
        end
    end


    // Every output that depends combinationally on rst_n (36 ports, 214 bits). The list is established from the
    // Yosys netlist by cdc_rdc_check.py (which also verifies this list against the netlist).
    wire [213:0] gated_all = {candidate_cfg_ready, candidate_done_valid, candidate_lif_admit, candidate_old_capture, candidate_retire,
        candidate_rq_admit, candidate_session_ready, candidate_source_capture, candidate_source_req_fire, cfg_ready, done_valid, fault,
        hub_dense_req_valid, hub_rsp_ready, lif_in_valid, lif_out_ready, obs_O, obs_W, obs_context_tag, obs_current_code,
        obs_destination_tag, obs_expected_tag, obs_expected_tag_available, obs_lane_error, obs_record_available, obs_record_origin,
        obs_source_tag, obs_transaction_tag, retire_pulse, rq_req_valid, rq_rsp_ready, session_ready, spike_valid, state_old_ready,
        state_req_valid, state_update_valid};

    // ---------------- deterministic data generators (hash model of RQ/LIF/hub/state) ----------------
    function [31:0] mix(input [31:0] x, input [31:0] s);
        reg [31:0] y;
        begin
            y = x * 32'h9E3779B1 + (s + 32'd1) * 32'h85EBCA6B;
            y = y ^ (y >> 15); y = y * 32'h2C1B3C6D;
            y = y ^ (y >> 12); y = y * 32'h297A2D39;
            mix = y ^ (y >> 15);
        end
    endfunction
    function [127:0] hub_data(input [31:0] v); hub_data = {mix(v,1), mix(v,2), mix(v,3), mix(v,4)}; endfunction
    function [191:0] old_raw(input [31:0] v);
        old_raw = {mix(v,5), mix(v,6), mix(v,7), mix(v,8), mix(v,9), mix(v,10)};
    endfunction
    function [383:0] rq_data(input [31:0] v);
        rq_data = {mix(v,11), mix(v,12), mix(v,13), mix(v,14), mix(v,15), mix(v,16),
                   mix(v,17), mix(v,18), mix(v,19), mix(v,20), mix(v,21), mix(v,22)};
    endfunction
    function [191:0] lif_st(input [31:0] v);
        lif_st = {mix(v,23), mix(v,24), mix(v,25), mix(v,26), mix(v,27), mix(v,28)};
    endfunction
    // geometry transcribed from the RTL table (consistency check only, see header)
    function [2:0] grp_of(input integer v); grp_of = v / 960; endfunction
    function [9:0] pix_of(input integer v); pix_of = v % 960; endfunction
    function [11:0] lmask(input [2:0] g); lmask = (g == 3'd5) ? 12'h00f : 12'hfff; endfunction
    function [15:0] rmask(input [2:0] g); rmask = (g == 3'd5) ? 16'hf000 : (g[0] ? 16'hf0ff : 16'h0fff); endfunction
    function [7:0] chb(input [2:0] g); chb = g * 12; endfunction
    function [11:0] wa(input [2:0] g);
        case (g) 3'd0: wa = 12'd0; 3'd1: wa = 12'd960; 3'd2: wa = 12'd1440; 3'd3: wa = 12'd2400;
                 3'd4: wa = 12'd2880; default: wa = 12'd0; endcase
    endfunction
    function [11:0] wb(input [2:0] g);
        case (g) 3'd0: wb = 12'd480; 3'd1: wb = 12'd480; 3'd2: wb = 12'd1920; 3'd3: wb = 12'd1920;
                 3'd4: wb = 12'd3360; 3'd5: wb = 12'd3360; default: wb = 12'd480; endcase
    endfunction
    function [95:0] gather(input [2:0] g, input [127:0] sh);
        gather = (g == 3'd5) ? {64'd0, sh[127:96]} : (g[0] ? {sh[63:0], sh[127:96]} : sh[95:0]);
    endfunction
    // 64 configuration triples: {threshold U16, shift U6, multiplier U24}; edge==1 forces boundary values
    function [2943:0] build_cfg(input [31:0] salt, input edge_vals);
        integer ch; reg [2943:0] c; reg [23:0] m; reg [5:0] sh; reg [15:0] th; reg [31:0] t0, t1, t2;
        begin
            c = 0;
            for (ch = 0; ch < 64; ch = ch + 1) begin
                t0 = mix(ch, salt); t1 = mix(ch, salt + 1); t2 = mix(ch, salt + 2);
                m = t0[23:0]; sh = t1 % 56; th = 1 + (t2 % 32767);
                if (edge_vals && ch == 0) begin m = 24'd0; sh = 6'd0; th = 16'd1; end
                if (edge_vals && ch == 1) begin m = 24'hFFFFFF; sh = 6'd55; th = 16'd32767; end
                if (edge_vals && ch == 63) begin m = 24'h800001; sh = 6'd55; th = 16'd32767; end
                c[ch*46 +: 46] = {th, sh, m};
            end
            build_cfg = c;
        end
    endfunction

    // ---------------- model state and knobs ----------------
    reg [2:0] exp_phase = 0;                       // shadow FSM built from observed handshakes only
    reg t_cur = 0, t_old = 0, t_sent = 0, t_rq = 0, t_res = 0;
    integer hub_cd = -1, sd_cd = -1, rq_cd = -1, lif_cd = -1;
    integer stall_pct = 0, inj_kind = 0, inj_v = -1;
    reg hold_hreq = 0, hold_hrsp = 0, hold_leg = 0, hold_old = 0, hold_rqrsp = 0, hold_lifin = 0, hold_lifout = 0, hold_ret = 0;
    reg inv_en = 0, glitch_req = 0, gl_en = 0;
    integer gl_idx = 0, sp_cnt = 0, su_cnt = 0, done_cnt = 0;
    integer gl_v [0:11]; reg [2:0] gl_ph [0:11]; integer gl_hist [0:7]; integer gcnt [0:5];
    reg [31:0] cfg_tag_acc = 0;
    integer ii;
    initial begin
        gl_v[0]=2;    gl_ph[0]=3'd1;  gl_v[1]=40;   gl_ph[1]=3'd2;  gl_v[2]=155;  gl_ph[2]=3'd3;
        gl_v[3]=420;  gl_ph[3]=3'd4;  gl_v[4]=777;  gl_ph[4]=3'd5;  gl_v[5]=1200; gl_ph[5]=3'd1;
        gl_v[6]=1900; gl_ph[6]=3'd2;  gl_v[7]=2500; gl_ph[7]=3'd3;  gl_v[8]=3333; gl_ph[8]=3'd4;
        gl_v[9]=4100; gl_ph[9]=3'd5;  gl_v[10]=5000; gl_ph[10]=3'd5; gl_v[11]=5758; gl_ph[11]=3'd3;
        for (ii = 0; ii < 8; ii = ii + 1) gl_hist[ii] = 0;
        for (ii = 0; ii < 6; ii = ii + 1) gcnt[ii] = 0;
    end

    // ---------------- five partner models + independent scoreboard (one clocked process) ----------------
    always @(posedge clk) begin : model
        reg ok, ev_cfg, ev_sess, ev_hreq, ev_hrsp, ev_sreq, ev_rreq, ev_old, ev_lif, ev_ret, ev_done, ev_sp, ev_su, exp_ret, rdy, sup_n, spk_n;
        reg [31:0] jc, tc, vh, r, latn, jexp, texp;
        reg [2:0] g, eg2; reg [9:0] p, ep2; reg [11:0] lm, wA, wB, errb; reg [15:0] rm, e16; reg [3:0] e4; reg [31:0] accx;
        reg [95:0] gcur; reg [127:0] hd; reg [191:0] oraw, oexp, lst; reg [383:0] rqd;
        reg [45:0] trip; reg [189:0] meta;
        integer lane, ci;
        if (rst_n !== 1'b1) begin
            // the world around the DUT restarts together with it (sampled reset => synchronous semantics)
            retired <= 0; hub_req_cnt <= 0; hub_rsp_cnt <= 0; st_completed <= 0; rq_credits <= 0; st_phase <= 2'd0;
            res_valid <= 1'b0; exp_phase <= S_IDLE; t_cur <= 1'b0; t_old <= 1'b0; t_sent <= 1'b0; t_rq <= 1'b0; t_res <= 1'b0;
            hub_cd <= -1; sd_cd <= -1; rq_cd <= -1; lif_cd <= -1; corr_flip <= 1'b0;
            hub_rsp_valid <= 1'b0; hub_candidate_rsp_valid <= 1'b0; state_old_valid <= 1'b0; state_candidate_old_valid <= 1'b0;
            rq_rsp_valid <= 1'b0; rq_candidate_rsp_valid <= 1'b0; lif_out_valid <= 1'b0; lif_coherence_fault <= 1'b0;
            hub_dense_req_ready <= 1'b0; hub_candidate_dense_ready <= 1'b0; state_req_ready <= 1'b0; state_candidate_req_ready <= 1'b0;
            rq_req_ready <= 1'b0; rq_candidate_req_ready <= 1'b0; lif_in_ready <= 1'b0;
            state_update_ready <= 1'b0; state_candidate_update_ready <= 1'b0; spike_ready <= 1'b0; spike_candidate_ready <= 1'b0;
        end else begin
            ok = (fault === 1'b0);
            jc = jbase + retired; tc = tbase + retired; vh = retired + sess_salt;
            g = grp_of(retired); p = pix_of(retired); lm = lmask(g); rm = rmask(g);
            hd = hub_data(vh); gcur = gather(g, hd); oraw = old_raw(vh); rqd = rq_data(vh); lst = lif_st(vh);
            oexp = (g == 3'd5) ? {128'd0, oraw[63:0]} : oraw;
            wA = wa(g) + {3'd0, p[9:1]}; wB = wb(g) + {3'd0, p[9:1]};

            // events are derived only from handshake signals (pre-edge values)
            ev_cfg  = (cfg_valid === 1'b1) && (cfg_ready === 1'b1);
            ev_sess = (session_valid === 1'b1) && (session_ready === 1'b1);
            ev_hreq = ok && (hub_dense_req_valid === 1'b1) && hub_dense_req_ready && hub_candidate_dense_ready;
            ev_hrsp = ok && (hub_rsp_ready === 1'b1) && hub_rsp_valid && hub_candidate_rsp_valid;
            ev_sreq = ok && (state_req_valid === 1'b1) && state_req_ready && state_candidate_req_ready;
            ev_rreq = ok && (rq_req_valid === 1'b1) && rq_req_ready && rq_candidate_req_ready;
            ev_old  = ok && (state_old_ready === 1'b1) && state_old_valid && state_candidate_old_valid;
            ev_lif  = ok && (lif_in_valid === 1'b1) && lif_in_ready && (rq_rsp_ready === 1'b1) && rq_rsp_valid;
            ev_ret  = (retire_pulse === 1'b1);
            ev_done = (done_valid === 1'b1) && done_ready;
            ev_sp   = ok && (spike_valid === 1'b1) && spike_ready;
            ev_su   = ok && (state_update_valid === 1'b1) && state_update_ready;
            exp_ret = ok && lif_out_valid && (lif_out_ready === 1'b1) && ev_su && ev_sp;

            // ---------------- scoreboard (expected values computed here, not read from the DUT) ----------------
            if (ev_cfg) begin cfg_acc <= cfg_values; cfg_tag_acc <= cfg_tag; end
            if (ev_hreq) begin
                e4 = {3'd0, p[0]};
                `CHK(hub_dense_req_pool === sess_setup[192], "hreq pool")
                `CHK(hub_dense_req_lease === sess_setup[256:193], "hreq lease")
                `CHK(hub_dense_req_job === sess_setup[320:257], "hreq job")
                `CHK(hub_dense_req_tag === jc, "hreq tag")
                `CHK(hub_dense_req_depth_a === ((g == 3'd5) ? 2'd0 : wA[11:10]), "hreq depth_a")
                `CHK(hub_dense_req_row_a === ((g == 3'd5) ? 10'd0 : wA[9:0]), "hreq row_a")
                `CHK(hub_dense_req_depth_b === wB[11:10], "hreq depth_b")
                `CHK(hub_dense_req_row_b === wB[9:0], "hreq row_b")
                `CHK(hub_dense_req_selector === e4, "hreq selector")
                `CHK(hub_dense_req_packed_s1 === 1'b0, "hreq packed_s1")
                `CHK(hub_dense_req_tail_valid === rm, "hreq tail_valid")
            end
            if (ev_sreq) begin
                `CHK(state_req_group === g, "sreq group")
                `CHK(state_req_pixel === p, "sreq pixel")
                `CHK(state_req_tag === jc, "sreq tag")
            end
            if (ev_rreq) begin
                e16 = {6'd0, p};
                `CHK(rq_req_kind === 2'd3, "rreq kind")
                `CHK(rq_req_transaction_tag === tc, "rreq transaction tag")
                `CHK(rq_req_source_tag === jc, "rreq source tag")
                `CHK(rq_req_lane_mask === lm, "rreq lane mask")
                `CHK(rq_req_pixel_index === e16, "rreq pixel index")
                `CHK(rq_req_channel_base === chb(g), "rreq channel base")
                `CHK(rq_req_relu === 12'd0, "rreq relu")
                `CHK(rq_req_source_error === 12'd0, "rreq source error")
                for (lane = 0; lane < 12; lane = lane + 1) begin
                    if (lm[lane]) begin
                        ci = g * 12 + lane; trip = cfg_acc[ci*46 +: 46];
                        accx = {{24{gcur[lane*8+7]}}, gcur[lane*8 +: 8]};
                        `CHK(rq_req_acc[lane*32 +: 32] === accx, "rreq acc lane")
                        `CHK(rq_req_multiplier[lane*24 +: 24] === trip[23:0], "rreq mult lane")
                        `CHK(rq_req_shift[lane*6 +: 6] === trip[29:24], "rreq shift lane")
                    end else begin
                        `CHK(rq_req_acc[lane*32 +: 32] === 32'd0, "rreq acc masked")
                        `CHK(rq_req_multiplier[lane*24 +: 24] === 24'd0, "rreq mult masked")
                        `CHK(rq_req_shift[lane*6 +: 6] === 6'd0, "rreq shift masked")
                    end
                end
            end
            if (ev_lif) begin
                for (lane = 0; lane < 12; lane = lane + 1) begin
                    ci = g * 12 + lane; trip = cfg_acc[ci*46 +: 46];
                    `CHK(lif_in_old_state[lane*16 +: 16] === (lm[lane] ? oexp[lane*16 +: 16] : 16'd0), "lif in old")
                    `CHK(lif_in_current[lane*32 +: 32] === (lm[lane] ? rqd[lane*32 +: 32] : 32'd0), "lif in current")
                    `CHK(lif_in_threshold[lane*16 +: 16] === (lm[lane] ? trip[45:30] : 16'd1), "lif in threshold")
                end
                `CHK(lif_in_tag === jc, "lif in tag")
                `CHK(lif_in_state_valid === sess_setup[873], "lif in state_valid")
                `CHK(rq_to_lif_current === lif_in_current, "rq_to_lif alias")
            end
            if (ev_ret) begin
                `CHK(state_update_valid === 1'b1, "ret state_update_valid")
                `CHK(spike_valid === 1'b1, "ret spike_valid")
                for (lane = 0; lane < 12; lane = lane + 1) begin
                    `CHK(state_update_state[lane*16 +: 16] === (lm[lane] ? lst[lane*16 +: 16] : 16'd0), "state update lane")
                end
                `CHK(state_update_tag === jc, "state update tag")
                `CHK(state_update_error === 12'd0, "state update error (masked lanes ignored)")
                `CHK(spike_tag === jc, "spike tag")
                `CHK(spike_group === g, "spike group")
                `CHK(spike_pixel === p, "spike pixel")
                `CHK(spike_lane_mask === lm, "spike lane mask")
                `CHK(spike_value === (lif_out_spike & lm), "spike value")
                `CHK(spike_saturated === (lif_out_saturated & lm), "spike saturated")
                `CHK(spike_error === 12'd0, "spike error")
                `CHK(spike_lease === sess_setup[704:641], "spike lease")
                `CHK(spike_job === sess_setup[320:257], "spike job")
                `CHK(spike_claim === sess_setup[127:96], "spike claim")
                `CHK(spike_cfg_tag === sess_setup[95:64], "spike cfg tag")
                `CHK(spike_context_tag === sess_setup[159:128], "spike context")
                `CHK(spike_destination_tag === sess_setup[191:160], "spike destination")
                `CHK(spike_reference_bundle === sess_setup[864:353], "spike reference bundle")
                `CHK(spike_reference_available === 7'h77, "spike reference available")
                `CHK(spike_reference_valid === 1'b1, "spike reference valid")
                retires_total = retires_total + 1;
            end
            if (ev_done) begin
                `CHK(done_count === 13'd5760, "done_count")
                `CHK(done_setup === sess_setup, "done_setup")
            end

            // ---------------- per-cycle invariants (shadow FSM vs DUT-visible state, protocol gating) ----------------
            if (inv_en) begin
                inv_cycles = inv_cycles + 1;
                `CHKI(fault === 1'b0, "fault")
                `CHKI(obs_W === 1'b0 && obs_O === 1'b0, "obs_W/obs_O")
                `CHKI(diagnostic_valid === 1'b0 && obs_local_sticky === 1'b0, "diagnostic/sticky")
                `CHKI(owner_phase === exp_phase, "owner_phase vs shadow FSM")
                `CHKI(busy === (exp_phase != S_IDLE), "busy")
                `CHKI(current_valid === t_cur, "current_valid")
                `CHKI(old_held === t_old, "old_held")
                `CHKI(state_leg_sent === t_sent, "state_leg_sent")
                `CHKI(rq_leg_sent === t_rq, "rq_leg_sent")
                `CHKI(reserved === t_res, "reserved")
                `CHKI(hub_dense_req_valid === (exp_phase == S_GATHER), "hub req valid only in GATHER")
                `CHKI(hub_rsp_ready === (exp_phase == S_SRC), "hub rsp ready only in SOURCE_WAIT")
                `CHKI(state_req_valid === (exp_phase == S_LEGS && !t_sent), "state req valid")
                `CHKI(rq_req_valid === (exp_phase == S_LEGS && !t_rq), "rq req valid")
                `CHKI(state_old_ready === ((exp_phase == S_LEGS || exp_phase == S_JOIN) && t_sent && !t_old), "state old ready")
                `CHKI(rq_rsp_ready === (exp_phase == S_JOIN && t_old && lif_in_ready), "rq rsp ready")
                `CHKI(lif_out_ready === (exp_phase == S_LIF && state_candidate_update_ready && spike_candidate_ready), "lif_out_ready needs both candidate readies")
                `CHKI(done_valid === (exp_phase == S_DONE), "done valid only in DONE")
                `CHKI(ev_ret === exp_ret, "retire_pulse == unanimous state+spike+lif acks")
                `CHKI(retire_pulse === 1'b0 || exp_phase == S_LIF, "retire only in LIF_WAIT")
                if (exp_phase != S_IDLE) begin
                    jexp = (exp_phase == S_DONE) ? jbase + 32'd5759 : jbase + retired;
                    texp = (exp_phase == S_DONE) ? tbase + 32'd5759 : tbase + retired;
                    eg2 = (exp_phase == S_DONE) ? 3'd5 : g; ep2 = (exp_phase == S_DONE) ? 10'd959 : p;
                    `CHKI(owner_count === retired[12:0], "owner_count vs TB retire counter")
                    `CHKI(owner_j === jexp, "owner_j")
                    `CHKI(owner_t === texp, "owner_t")
                    `CHKI(owner_group === eg2, "owner_group")
                    `CHKI(owner_pixel === ep2, "owner_pixel")
                    `CHKI(owner_setup === sess_setup, "setup payload retained")
                    `CHKI(owner_cfg_valid === 1'b1, "owner_cfg_valid")
                    if (t_cur) `CHKI(current_s8_96 === gcur, "current payload")
                    if (t_old) `CHKI(old_state === oexp, "old-state payload (tail canonical zero)")
                end else begin
                    `CHKI(empty === 1'b1, "empty at IDLE")
                    `CHKI(cfg_ready === 1'b1, "cfg_ready at IDLE")
                end
            end

            // ---------------- shadow FSM + counters (updated from events only) ----------------
            if (ev_hreq) hub_req_cnt <= hub_req_cnt + 1;
            if (ev_hrsp) hub_rsp_cnt <= hub_rsp_cnt + 1;
            if (ev_sp) sp_cnt <= sp_cnt + 1;
            if (ev_su) su_cnt <= su_cnt + 1;
            if (ev_sreq) t_sent <= 1'b1;
            if (ev_rreq) t_rq <= 1'b1;
            if (ev_old) t_old <= 1'b1;
            if (ev_sess) begin exp_phase <= S_GATHER; res_valid <= 1'b1; end
            else begin
                case (exp_phase)
                    S_GATHER: if (ev_hreq) begin exp_phase <= S_SRC; t_res <= 1'b1; end
                    S_SRC:    if (ev_hrsp) begin exp_phase <= S_LEGS; t_cur <= 1'b1; end
                    S_LEGS:   if ((t_sent || ev_sreq) && (t_rq || ev_rreq)) exp_phase <= S_JOIN;
                    S_JOIN:   if (ev_lif) exp_phase <= S_LIF;
                    S_LIF:    if (ev_ret) begin
                                  retired <= retired + 1; gcnt[g] <= gcnt[g] + 1;
                                  t_cur <= 1'b0; t_old <= 1'b0; t_sent <= 1'b0; t_rq <= 1'b0; t_res <= 1'b0;
                                  st_completed <= st_completed + 1;
                                  exp_phase <= (retired == 5759) ? S_DONE : S_GATHER;
                              end
                    S_DONE:   if (ev_done) begin
                                  exp_phase <= S_IDLE; retired <= 0; hub_req_cnt <= 0; hub_rsp_cnt <= 0; st_completed <= 0;
                                  res_valid <= 1'b0; done_cnt <= done_cnt + 1; sessions_done = sessions_done + 1;
                              end
                    default: ;
                endcase
            end

            // ---------------- partner models: stimulus for the next cycle ----------------
            // (1) hub: respond only after the request fired (DUT is then in SOURCE_WAIT)
            latn = (stall_pct > 0) ? urand(3) : 0;
            if (ev_hreq) hub_cd <= 1 + latn;
            else if (hub_cd > 1) hub_cd <= hub_cd - 1;
            else if (hub_cd == 1 && !hold_hrsp) begin
                hub_rsp_valid <= 1'b1; hub_candidate_rsp_valid <= 1'b1; hub_rsp_kind <= 2'd0;
                hub_rsp_pool <= sess_setup[192]; hub_rsp_lease <= sess_setup[256:193]; hub_rsp_job <= sess_setup[320:257];
                hub_rsp_shared <= hd; hub_rsp_dense_tail_valid <= rm;
                hub_rsp_tag <= (inj_kind == 1 && retired == inj_v) ? jc + 32'd1 : jc;
                hub_cd <= 0;
            end
            if (ev_hrsp) begin hub_rsp_valid <= 1'b0; hub_candidate_rsp_valid <= 1'b0; hub_cd <= -1; end
            if (ev_hreq && inj_kind == 10 && retired == inj_v) corr_flip <= 1'b1;
            // (2) state store: old-state reply after the read request fired
            latn = (stall_pct > 0) ? urand(3) : 0;
            if (ev_sreq) begin sd_cd <= 1 + latn; st_phase <= 2'd1; end
            else if (sd_cd > 1) sd_cd <= sd_cd - 1;
            else if (sd_cd == 1 && !hold_old) begin
                state_old_valid <= 1'b1; state_candidate_old_valid <= 1'b1; state_old_state <= oraw;
                state_old_group <= (inj_kind == 6 && retired == inj_v) ? g + 3'd1 : g;
                state_old_pixel <= p; state_old_tag <= jc; state_old_tail_mask <= lm;
                st_phase <= 2'd2; sd_cd <= 0;
            end
            if (ev_old) begin state_old_valid <= 1'b0; state_candidate_old_valid <= 1'b0; sd_cd <= -1; st_phase <= 2'd3; end
            if (ev_ret) st_phase <= 2'd0;
            if (ev_done) st_phase <= 2'd0;
            // (3) RQ shim: response after the request fired; credits track outstanding requests
            latn = (stall_pct > 0) ? urand(3) : 0;
            if (ev_rreq) begin rq_cd <= 1 + latn; rq_credits <= rq_credits + 1; end
            else if (rq_cd > 1) rq_cd <= rq_cd - 1;
            else if (rq_cd == 1 && !hold_rqrsp) begin
                meta = {8'd64, 16'd960, chb(g), 6'd0, p, lm, 2'd3, jc, sess_setup[191:160], sess_setup[159:128], tc};
                if (inj_kind == 8 && retired == inj_v) meta = meta ^ 190'd1;
                errb = (g == 3'd5) ? 12'hff0 : 12'h000;          // errors in masked lanes must be ignored
                if (inj_kind == 2 && retired == inj_v) errb = errb | 12'h001;
                rq_rsp_metadata <= meta; rq_rsp_payload <= rqd; rq_rsp_error <= errb;
                rq_rsp_valid <= 1'b1; rq_candidate_rsp_valid <= 1'b1; rq_cd <= 0;
            end
            if (ev_lif) begin rq_rsp_valid <= 1'b0; rq_candidate_rsp_valid <= 1'b0; rq_cd <= -1; rq_credits <= rq_credits - 1; end
            // (4) LIF lane: output after the input was admitted
            latn = (stall_pct > 0) ? urand(3) : 0;
            if (ev_lif) lif_cd <= 1 + latn;
            else if (lif_cd > 1) lif_cd <= lif_cd - 1;
            else if (lif_cd == 1 && !hold_lifout) begin
                lif_out_state <= lst;
                r = mix(vh, 29); lif_out_spike <= r[11:0];
                r = mix(vh, 30); lif_out_saturated <= r[11:0];
                errb = (g == 3'd5) ? 12'hff0 : 12'h000;
                if (inj_kind == 3 && retired == inj_v) errb = errb | 12'h001;
                lif_out_error <= errb;
                lif_out_tag <= (inj_kind == 9 && retired == inj_v) ? jc + 32'd1 : jc;
                lif_out_lane_tag <= {12{jc}};
                lif_coherence_fault <= (inj_kind == 5 && retired == inj_v);
                lif_out_valid <= 1'b1; lif_cd <= 0;
            end
            if (ev_ret) begin lif_out_valid <= 1'b0; lif_cd <= -1; end
            // (5) spike store + state-store update readiness, plus all other readies (seeded random backpressure).
            //     candidate == actual on every channel (the DUT's promise) except in the deliberate inj_kind==4 case;
            //     state update and spike readiness are drawn independently on purpose.
            r = urand(100); rdy = !hold_hreq && (r >= stall_pct); hub_dense_req_ready <= rdy; hub_candidate_dense_ready <= rdy;
            r = urand(100); rdy = !hold_leg && (r >= stall_pct); state_req_ready <= rdy; state_candidate_req_ready <= rdy;
            r = urand(100); rdy = !hold_leg && (r >= stall_pct); rq_req_ready <= rdy; rq_candidate_req_ready <= rdy;
            r = urand(100); lif_in_ready <= !hold_lifin && (r >= stall_pct);
            r = urand(100); sup_n = !hold_ret && (r >= stall_pct);
            r = urand(100); spk_n = !hold_ret && (r >= stall_pct);
            state_update_ready <= sup_n; state_candidate_update_ready <= sup_n;
            spike_ready <= spk_n; spike_candidate_ready <= spk_n;
            if (inj_kind == 4 && retired == inj_v) begin   // promise break: candidate_ready=1 but actual ready=0
                state_candidate_update_ready <= 1'b1; state_update_ready <= 1'b0;
                spike_candidate_ready <= 1'b1; spike_ready <= 1'b1;
            end
            if (hub_dense_req_valid === 1'b1 && !(hub_dense_req_ready && hub_candidate_dense_ready)) stall_hreq = stall_hreq + 1;
            if ((state_req_valid === 1'b1 && !state_req_ready) || (rq_req_valid === 1'b1 && !rq_req_ready)) stall_leg = stall_leg + 1;
            if (lif_in_valid === 1'b1 && !lif_in_ready) stall_lifin = stall_lifin + 1;
            if (lif_out_valid && (lif_out_ready === 1'b0)) stall_ret = stall_ret + 1;

            // scheduled rst_n glitches (consumed by the negedge process below)
            if (gl_en && gl_idx < 12 && retired == gl_v[gl_idx] && exp_phase == gl_ph[gl_idx]) begin
                glitch_req = 1'b1; gl_idx = gl_idx + 1;
            end
        end
    end

    // ---------------- rst_n glitch: low pulse strictly between two clock edges ----------------
    // Expectation: combinational outputs gated by rst_n (via private_run / fault) drop immediately and are
    // restored exactly after release; registered state/control does NOT change (it can only change at a clock edge).
    reg [213:0] g_all0; reg [10:0] g_vec0; reg [2:0] g_ph0; reg [12:0] g_cnt0; reg g_cur0, g_old0, g_sent0, g_rq0, g_res0, g_cfg0;
    reg [873:0] g_setup0; reg [95:0] g_curp0; reg [191:0] g_oldp0;
    always @(negedge clk) if (glitch_req) begin
        glitch_req = 1'b0;
        g_vec0 = {hub_dense_req_valid, state_req_valid, rq_req_valid, spike_valid, state_update_valid, lif_out_ready,
                  hub_rsp_ready, state_old_ready, rq_rsp_ready, retire_pulse, done_valid};
        g_all0 = gated_all;
        g_ph0 = owner_phase; g_cnt0 = owner_count; g_cur0 = current_valid; g_old0 = old_held; g_sent0 = state_leg_sent;
        g_rq0 = rq_leg_sent; g_res0 = reserved; g_cfg0 = owner_cfg_valid; g_setup0 = owner_setup;
        g_curp0 = current_s8_96; g_oldp0 = old_state;
        #2 rst_n = 1'b0;
        #1;
        `CHK(hub_dense_req_valid === 1'b0 && state_req_valid === 1'b0 && rq_req_valid === 1'b0, "glitch: request valids gated")
        `CHK(spike_valid === 1'b0 && state_update_valid === 1'b0 && lif_out_ready === 1'b0 && retire_pulse === 1'b0, "glitch: retire path gated")
        `CHK(hub_rsp_ready === 1'b0 && state_old_ready === 1'b0 && rq_rsp_ready === 1'b0 && lif_in_valid === 1'b0, "glitch: ready/valid inputs-side gated")
        `CHK(cfg_ready === 1'b0 && session_ready === 1'b0 && done_valid === 1'b0 && fault === 1'b0, "glitch: control handshakes gated")
        `CHK(gated_all === 214'd0, "glitch: all 36 rst_n-dependent outputs (214 bits) are 0 while rst_n is low")
        `CHK(owner_phase === g_ph0 && owner_count === g_cnt0, "glitch: phase/count unchanged without a clock edge (sync reset)")
        `CHK(current_valid === g_cur0 && old_held === g_old0 && state_leg_sent === g_sent0 && rq_leg_sent === g_rq0 && reserved === g_res0 && owner_cfg_valid === g_cfg0, "glitch: control flags unchanged")
        `CHK(owner_setup === g_setup0 && current_s8_96 === g_curp0 && old_state === g_oldp0, "glitch: payloads unchanged")
        #1 rst_n = 1'b1;
        #0.5;
        `CHK({hub_dense_req_valid, state_req_valid, rq_req_valid, spike_valid, state_update_valid, lif_out_ready,
              hub_rsp_ready, state_old_ready, rq_rsp_ready, retire_pulse, done_valid} === g_vec0, "glitch: outputs restored exactly after release")
        `CHK(gated_all === g_all0, "glitch: all 36 rst_n-dependent outputs restored exactly after release")
        gl_hist[g_ph0] = gl_hist[g_ph0] + 1; glitches_done = glitches_done + 1;
    end

    // ======================================================================
    // Sequencer
    // ======================================================================
    integer tmo = 0;
    reg [31:0] cur_ctag = 0;
    integer rp_hist [0:7];
    reg [2:0] rp_ph0; reg [12:0] rp_cnt0; reg rp_cfg0; reg [873:0] rp_setup0; reg [95:0] rp_cur0; reg [191:0] rp_old0;
    initial for (ii = 0; ii < 8; ii = ii + 1) rp_hist[ii] = 0;

    task make_session(input [31:0] jb, input [31:0] tb_, input warm_in, input [31:0] salt);
        reg [873:0] s; reg [31:0] claim, ctx, dst, corr, epoch, ctag, rnd;
        reg [63:0] frame, lease, job, slease;
        begin
            ctag = mix(salt, 60); claim = mix(salt, 40); ctx = mix(salt, 41); dst = mix(salt, 42);
            corr = mix(salt, 43); epoch = mix(salt, 44); rnd = mix(salt, 53);
            frame = {mix(salt,45), mix(salt,46)}; lease = {mix(salt,47), mix(salt,48)};
            job = {mix(salt,49), mix(salt,50)}; slease = {mix(salt,51), mix(salt,52)};
            s = 874'd0;
            s[31:0] = jb; s[63:32] = tb_; s[95:64] = ctag; s[127:96] = claim; s[159:128] = ctx; s[191:160] = dst;
            s[192] = rnd[0]; s[256:193] = lease; s[320:257] = job; s[352:321] = corr;
            s[384:353] = epoch; s[448:385] = frame; s[512:449] = job;
            s[576:513] = {mix(salt,54), mix(salt,55)};          // unconstrained bits, random filler
            s[640:577] = 64'd0; s[704:641] = slease; s[736:705] = epoch; s[800:737] = frame;
            s[832:801] = claim; s[864:833] = 32'd0;
            s[871:865] = 7'h77; s[872] = 1'b1; s[873] = warm_in;
            sess_setup = s; jbase = jb; tbase = tb_; sess_salt = salt; cur_ctag = ctag; own_en = 1'b1;
        end
    endtask

    task send_cfg(input [2943:0] vals, input registry_ok);
        reg fired;
        begin
            cfg_tag = cur_ctag; cfg_values = vals; cfg_registry_valid = registry_ok; cfg_valid = 1'b1;
            fired = 1'b0; tmo = 0;
            while (!fired && tmo < 2000) begin @(posedge clk); fired = (cfg_ready === 1'b1); tmo = tmo + 1; end
            `CHK(fired, "cfg accepted")
            #1 cfg_valid = 1'b0; cfg_registry_valid = 1'b1;
        end
    endtask

    task send_session;
        reg fired;
        begin
            session_valid = 1'b1; fired = 1'b0; tmo = 0;
            while (!fired && tmo < 2000) begin @(posedge clk); fired = (session_ready === 1'b1); tmo = tmo + 1; end
            `CHK(fired, "session accepted")
            #1 session_valid = 1'b0;
        end
    endtask

    task begin_counters;
        begin
            sp_cnt = 0; su_cnt = 0;
            for (ii = 0; ii < 6; ii = ii + 1) gcnt[ii] = 0;
        end
    endtask

    task finish_session(input integer delay_cycles);
        integer d0;
        begin
            d0 = done_cnt;
            wait (exp_phase == S_DONE);
            repeat (delay_cycles) @(posedge clk);
            #1 done_ready = 1'b1;
            tmo = 0; while (done_cnt == d0 && tmo < 100) begin @(posedge clk); tmo = tmo + 1; end
            `CHK(done_cnt != d0, "done accepted")
            #1 done_ready = 1'b0;
            @(posedge clk); #1;
        end
    endtask

    task check_totals(input integer r0);
        begin
            `CHK(retires_total - r0 == 5760, "session retired exactly 5760 vectors")
            `CHK(sp_cnt == 5760, "5760 spike acks")
            `CHK(su_cnt == 5760, "5760 state-update acks")
            `CHK(gcnt[0] == 960 && gcnt[1] == 960 && gcnt[2] == 960 && gcnt[3] == 960 && gcnt[4] == 960 && gcnt[5] == 960, "960 retires per group")
            `CHK(owner_phase === S_IDLE && empty === 1'b1, "session ends IDLE and empty")
        end
    endtask

    // reset asserted away from clock edges and held over >=1 posedge
    task reset_across_edge(input integer hold_cycles);
        begin
            @(negedge clk);
            rp_ph0 = owner_phase; rp_cnt0 = owner_count; rp_cfg0 = owner_cfg_valid;
            rp_setup0 = owner_setup; rp_cur0 = current_s8_96; rp_old0 = old_state;
            rp_hist[rp_ph0] = rp_hist[rp_ph0] + 1;
            #2 rst_n = 1'b0;
            #1;   // 3 ns after negedge, 2 ns before the next posedge: no clock edge yet
            `CHK(hub_dense_req_valid === 1'b0 && state_req_valid === 1'b0 && rq_req_valid === 1'b0, "reset: request valids gated at once")
            `CHK(spike_valid === 1'b0 && state_update_valid === 1'b0 && lif_out_ready === 1'b0 && retire_pulse === 1'b0, "reset: retire path gated at once")
            `CHK(cfg_ready === 1'b0 && session_ready === 1'b0 && done_valid === 1'b0 && fault === 1'b0, "reset: control handshakes and fault gated at once")
            `CHK(gated_all === 214'd0, "reset: all 36 rst_n-dependent outputs are 0 before the edge")
        `CHK(owner_phase === rp_ph0 && owner_count === rp_cnt0 && owner_cfg_valid === rp_cfg0, "reset: control state unchanged until the clock edge (synchronous)")
            @(posedge clk); #1;
            `CHK(owner_phase === 3'd0 && owner_count === 13'd0 && owner_group === 3'd0 && owner_pixel === 10'd0, "reset: phase/count/group/pixel cleared at the edge")
            `CHK(owner_j === 32'd0 && owner_t === 32'd0 && owner_cfg_valid === 1'b0, "reset: j/t/cfg_valid cleared")
            `CHK(current_valid === 1'b0 && old_held === 1'b0 && state_leg_sent === 1'b0 && rq_leg_sent === 1'b0 && reserved === 1'b0, "reset: flags cleared")
            `CHK(busy === 1'b0 && empty === 1'b1, "reset: busy/empty")
            `CHK(diagnostic_valid === 1'b0 && obs_local_sticky === 1'b0 && diagnostic_code === 8'd0 && diagnostic_tag === 32'd0 && diagnostic_expected_tag === 32'd0, "reset: sticky and diagnostics cleared")
            `CHK(owner_setup === rp_setup0 && current_s8_96 === rp_cur0 && old_state === rp_old0, "reset: setup/current/old-state payloads NOT erased")
            repeat (hold_cycles - 1) @(posedge clk);
            @(negedge clk); #2 rst_n = 1'b1;
            resets_done = resets_done + 1;
            hold_hreq = 0; hold_hrsp = 0; hold_leg = 0; hold_old = 0; hold_rqrsp = 0; hold_lifin = 0; hold_lifout = 0; hold_ret = 0;
            lease_flip = 0; inj_kind = 0; inj_v = -1;
        end
    endtask

    task neg_session_after_reset;     // cfg_valid_q was cleared by the reset, so a session must not be accepted
        integer k;
        begin
            session_valid = 1'b1;
            for (k = 0; k < 4; k = k + 1) begin
                @(posedge clk);
                `CHK(session_ready === 1'b0, "after reset: session refused until cfg is sent again")
                `CHK(fault === 1'b0 && obs_W === 1'b0, "after reset: refusal is not a fault")
            end
            #1 session_valid = 1'b0;
        end
    endtask

    task phase_reset_test(input [2:0] ph, input [31:0] salt);
        integer stable;
        begin
            inv_en = 1'b1; stall_pct = 10;
            make_session(32'h0003_0000 + salt, 32'h0004_0000 + salt, ph[0], salt);
            send_cfg(build_cfg(salt, 1'b0), 1'b1);
            send_session;
            wait (retired >= 3);
            case (ph)
                3'd1: hold_hreq = 1'b1;     // stall in GATHER: request valid, no ready
                3'd2: hold_hrsp = 1'b1;     // stall in SOURCE_WAIT: response withheld
                3'd3: hold_leg = 1'b1;      // stall in LEGS: state/RQ requests not ready
                3'd4: hold_lifin = 1'b1;    // stall in JOIN: LIF not ready
                3'd5: hold_ret = 1'b1;      // stall in LIF_WAIT: state/spike not ready
                default: ;
            endcase
            // wait until the DUT has stayed in the target phase for 3 consecutive cycles (the hold is then effective)
            stable = 0; tmo = 0;
            while (stable < 3 && tmo < 5000) begin
                @(posedge clk); tmo = tmo + 1;
                if (owner_phase === ph) stable = stable + 1; else stable = 0;
            end
            `CHK(stable >= 3, "phase-reset test: DUT parked in the target phase")
            repeat (2) @(posedge clk);
            reset_across_edge(2);
            `CHK(rp_ph0 === ph, "phase-reset test: reset was applied in the intended phase")
            neg_session_after_reset;
        end
    endtask

    task fault_case(input integer kind, input [7:0] code, input integer at_v, input warm_in, input [31:0] salt);
        integer rc0;
        begin
            inv_en = 1'b0; stall_pct = 5;
            make_session(32'h0005_0000 + salt, 32'h0006_0000 + salt, warm_in, salt);
            send_cfg(build_cfg(salt, 1'b0), 1'b1);
            inj_kind = kind; inj_v = at_v;
            send_session;
            tmo = 0; while (fault !== 1'b1 && tmo < 20000) begin @(posedge clk); tmo = tmo + 1; end
            `CHK(fault === 1'b1, "fault case: fault asserted")
            #1;
            `CHK(diagnostic_valid === 1'b1 && obs_local_sticky === 1'b1, "fault case: diagnostic captured and sticky")
            `CHK(diagnostic_code === code, "fault case: diagnostic code")
            `CHK(retired == at_v, "fault case: no retire of the faulty vector")
            if (kind == 1) begin
                `CHK(diagnostic_tag === jbase + at_v + 32'd1, "fault case: diagnostic tag is the wrong response tag")
                `CHK(diagnostic_expected_tag === jbase + at_v, "fault case: diagnostic expected tag")
            end
            rc0 = retired;
            repeat (30) @(posedge clk);
            `CHK(fault === 1'b1 && diagnostic_code === code, "fault case: sticky until reset")
            `CHK(retired == rc0 && retire_pulse === 1'b0, "fault case: nothing retires after the fault")
            `CHK(hub_dense_req_valid === 1'b0 && state_req_valid === 1'b0 && rq_req_valid === 1'b0 && spike_valid === 1'b0 && state_update_valid === 1'b0, "fault case: request/commit outputs frozen")
            `CHK(cfg_ready === 1'b0 && session_ready === 1'b0 && done_valid === 1'b0, "fault case: control handshakes gated")
            reset_across_edge(2);
            faults_done = faults_done + 1;
            @(posedge clk); #1;
            `CHK(fault === 1'b0 && cfg_ready === 1'b1, "fault case: reset recovers")
        end
    endtask

    task cfg_fault_case(input integer variant);
        reg [2943:0] v; reg [45:0] t; reg regok;
        begin
            inv_en = 1'b0; regok = 1'b1;
            make_session(32'h0007_0000, 32'h0008_0000, 1'b1, 32'h7000 + variant);
            v = build_cfg(32'h77, 1'b0);
            case (variant)
                0: begin t = v[17*46 +: 46]; t[29:24] = 6'd56; v[17*46 +: 46] = t; end     // shift 56 > 55
                1: begin t = v[40*46 +: 46]; t[45:30] = 16'd0; v[40*46 +: 46] = t; end     // threshold 0
                2: begin t = v[63*46 +: 46]; t[45:30] = 16'd32768; v[63*46 +: 46] = t; end // threshold 32768
                default: regok = 1'b0;                                                      // registry not valid
            endcase
            @(negedge clk);
            cfg_tag = cur_ctag; cfg_values = v; cfg_registry_valid = regok; cfg_valid = 1'b1;
            @(posedge clk);
            `CHK(fault === 1'b1 && obs_W === 1'b1 && obs_current_code === 8'd1, "cfg fault: combinational detection, code 1")
            #1 cfg_valid = 1'b0; cfg_registry_valid = 1'b1;
            `CHK(diagnostic_valid === 1'b1 && diagnostic_code === 8'd1 && diagnostic_tag === cfg_tag, "cfg fault: diagnostic captured")
            `CHK(owner_cfg_valid === 1'b0, "cfg fault: bad cfg not accepted")
            repeat (5) @(posedge clk);
            `CHK(fault === 1'b1 && cfg_ready === 1'b0, "cfg fault: sticky and gated")
            reset_across_edge(2);
            faults_done = faults_done + 1;
        end
    endtask

    task session_fault_case(input integer variant);
        begin
            inv_en = 1'b0;
            if (variant == 0) make_session(32'h0009_0000, 32'h000A_0000, 1'b1, 32'h9000);
            else make_session(32'hFFFF_E981, 32'h000B_0000, 1'b0, 32'h9001);      // j + 5759 overflows 32 bits
            send_cfg(build_cfg(32'h99, 1'b0), 1'b1);
            @(negedge clk);
            if (variant == 0) lease_flip = 1'b1;                                    // hub lease receipt disagrees
            session_valid = 1'b1;
            @(posedge clk);
            `CHK(fault === 1'b1 && obs_W === 1'b1 && obs_current_code === 8'd2, "session fault: combinational detection, code 2")
            #1 session_valid = 1'b0;
            `CHK(diagnostic_valid === 1'b1 && diagnostic_code === 8'd2, "session fault: diagnostic captured")
            `CHK(owner_active === 1'b0, "session fault: session not accepted")
            repeat (5) @(posedge clk);
            `CHK(fault === 1'b1 && session_ready === 1'b0, "session fault: sticky and gated")
            reset_across_edge(2);
            faults_done = faults_done + 1;
        end
    endtask

    task guard_test;
        begin
            inv_en = 1'b0;
            @(negedge clk); guard_failed = 1'b1; #2;
            if (GG == 0) begin `CHK(fault === 1'b0 && cfg_ready === 1'b1, "GG=0: guard_failed is ignored") end
            else begin `CHK(fault === 1'b1 && cfg_ready === 1'b0, "GG=1: guard_failed gates and faults") end
            repeat (2) @(posedge clk); #1;
            `CHK(diagnostic_valid === 1'b0 && obs_local_sticky === 1'b0, "guard_failed does not set the local sticky")
            @(negedge clk); guard_failed = 1'b0; #2;
            `CHK(fault === 1'b0 && cfg_ready === 1'b1, "guard_failed release restores operation")
            @(negedge clk); guard_kill = 1'b1; #2;
            if (GG == 0) begin `CHK(fault === 1'b0 && cfg_ready === 1'b1, "GG=0: guard_kill is ignored") end
            else begin `CHK(fault === 1'b1 && cfg_ready === 1'b0, "GG=1: guard_kill faults") end
            repeat (2) @(posedge clk); #1;
            `CHK(diagnostic_valid === 1'b0, "guard_kill does not capture a diagnostic")
            @(negedge clk); guard_kill = 1'b0; #2;
            `CHK(fault === 1'b0 && cfg_ready === 1'b1, "guard_kill release restores operation")
        end
    endtask

    integer r0, q;
    initial begin : main
        rst_n = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk); #2 rst_n = 1'b1;
        repeat (3) @(posedge clk); #1;
        `CHK(owner_phase === 3'd0 && empty === 1'b1 && busy === 1'b0 && cfg_ready === 1'b1, "power-up reset state")
        guard_test;

        // ---- S1: warm, 25% seeded backpressure, 12 scheduled rst_n glitches ----
        inv_en = 1'b1; stall_pct = 25; gl_en = 1'b1; gl_idx = 0; begin_counters; r0 = retires_total;
        make_session(32'h0001_0000, 32'h0002_0000, 1'b1, 32'h1001);
        send_cfg(build_cfg(32'h11, 1'b0), 1'b1);
        send_session;
        finish_session(7);
        gl_en = 1'b0;
        check_totals(r0);
        `CHK(glitches_done == 12, "S1: all 12 glitches executed")
        `CHK(gl_hist[1] > 0 && gl_hist[2] > 0 && gl_hist[3] > 0 && gl_hist[4] > 0 && gl_hist[5] > 0, "S1: glitches hit every active phase 1..5")
        `CHK(stall_hreq > 0 && stall_leg > 0 && stall_lifin > 0 && stall_ret > 0, "S1: backpressure exercised on every channel")

        // ---- S2: cold (warm=0), no stalls, new cfg with boundary triples, j window ending at 0xFFFFFFFF ----
        stall_pct = 0; begin_counters; r0 = retires_total;
        make_session(32'hFFFF_E980, 32'h8000_0000, 1'b0, 32'h2002);
        send_cfg(build_cfg(32'h22, 1'b1), 1'b1);
        send_session;
        finish_session(0);
        check_totals(r0);

        // ---- reset in the middle of a transaction, phases 1..5 (both warm values), then recovery ----
        phase_reset_test(3'd1, 32'h4101);
        phase_reset_test(3'd2, 32'h4102);
        phase_reset_test(3'd3, 32'h4103);
        phase_reset_test(3'd4, 32'h4104);
        phase_reset_test(3'd5, 32'h4105);

        // ---- diagnostic codes 1..10 (each followed by a sticky check and a reset) ----
        for (q = 0; q < 4; q = q + 1) cfg_fault_case(q);                       // code 1 (four variants)
        for (q = 0; q < 2; q = q + 1) session_fault_case(q);                   // code 2 (two variants)
        fault_case(4, 8'd3, 5, 1'b1, 32'h5004);      // promise break: candidate_ready != ready -> atomic_mismatch -> code 3
        fault_case(10, 8'd3, 6, 1'b0, 32'h5010);     // hub receipt corr changes mid-session -> code 3
        fault_case(1, 8'd4, 2, 1'b1, 32'h5001);      // wrong hub response tag -> code 4
        fault_case(6, 8'd5, 7, 1'b0, 32'h5006);      // wrong old-state group -> code 5
        fault_case(8, 8'd6, 8, 1'b1, 32'h5008);      // wrong RQ response metadata -> code 6
        fault_case(2, 8'd7, 3, 1'b0, 32'h5002);      // RQ lane error -> code 7
        fault_case(5, 8'd8, 9, 1'b1, 32'h5005);      // LIF coherence fault -> code 8
        fault_case(9, 8'd9, 10, 1'b0, 32'h5009);     // wrong LIF output tag -> code 9
        fault_case(3, 8'd10, 4, 1'b1, 32'h5003);     // LIF lane error -> code 10

        // ---- S3: warm, 40% backpressure; reset while the session sits in DONE ----
        inv_en = 1'b1; stall_pct = 40; begin_counters; r0 = retires_total;
        make_session(32'h3000_0000, 32'h3100_0000, 1'b1, 32'h3003);
        send_cfg(build_cfg(32'h33, 1'b0), 1'b1);
        send_session;
        wait (exp_phase == S_DONE);
        repeat (6) @(posedge clk); #1;
        `CHK(done_valid === 1'b1 && owner_phase === S_DONE && owner_count === 13'd5760, "S3: DONE held while done_ready is low")
        `CHK(retires_total - r0 == 5760, "S3: 5760 retires before DONE")
        `CHK(sp_cnt == 5760 && su_cnt == 5760, "S3: 5760 spike and state acks")
        reset_across_edge(2);
        neg_session_after_reset;

        // ---- S4: warm, 10% backpressure, full session after all the resets (no residual state) ----
        stall_pct = 10; begin_counters; r0 = retires_total;
        make_session(32'h0004_0000, 32'h0005_0000, 1'b1, 32'h4004);
        send_cfg(build_cfg(32'h44, 1'b0), 1'b1);
        send_session;
        finish_session(3);
        check_totals(r0);

        guard_test;
        repeat (5) @(posedge clk);
        // ---- coverage of the reset tests ----
        `CHK(rp_hist[0] > 0 && rp_hist[1] > 0 && rp_hist[2] > 0 && rp_hist[3] > 0 && rp_hist[4] > 0 && rp_hist[5] > 0 && rp_hist[6] > 0, "reset applied in IDLE and in every phase 1..6")
        `CHK(sessions_done == 3, "S1, S2, S4 completed the done handshake (S3 was reset in DONE)")
        `CHK(retires_total >= 4 * 5760, "at least four full sessions retired")
        `CHK(faults_done == 15, "15 fault cases executed")
        $display("TB_P10_LJ_EQ: info sessions_done=%0d retires=%0d inv_cycles=%0d inv_checks=%0d scoreboard_checks=%0d resets=%0d glitches=%0d faults=%0d",
                 sessions_done, retires_total, inv_cycles, inv_checks, checks, resets_done, glitches_done, faults_done);
        $display("TB_P10_LJ_EQ: info stalls hreq=%0d leg=%0d lifin=%0d ret=%0d glitch_phase_hist(1..5)=%0d/%0d/%0d/%0d/%0d reset_phase_hist(0..6)=%0d/%0d/%0d/%0d/%0d/%0d/%0d GG=%0d",
                 stall_hreq, stall_leg, stall_lifin, stall_ret, gl_hist[1], gl_hist[2], gl_hist[3], gl_hist[4], gl_hist[5],
                 rp_hist[0], rp_hist[1], rp_hist[2], rp_hist[3], rp_hist[4], rp_hist[5], rp_hist[6], GG);
        if (errors == 0) $display("TB_P10_LJ_EQ: PASS checks=%0d errors=0", checks + inv_checks);
        else begin
            $display("TB_P10_LJ_EQ: FAIL checks=%0d errors=%0d", checks + inv_checks, errors);
            $fatal(1, "TB_LIFJOIN failed");
        end
        $finish;
    end

    // watchdog: a passing run ends at ~3.0 ms of simulated time; 12 ms leaves a 4x margin
    initial begin #12000000; $display("TB_P10_LJ_EQ: FAIL watchdog checks=%0d errors=%0d", checks + inv_checks, errors); $fatal(1, "TB_LIFJOIN watchdog"); end
    // fail fast: a broken DUT must not run on (and must not hang) after the scoreboard has already lost sync
    always @(posedge clk) if (errors >= 200) begin
        $display("TB_P10_LJ_EQ: FAIL checks=%0d errors=%0d (aborted after 200 errors)", checks + inv_checks, errors);
        $fatal(1, "TB_LIFJOIN aborted: too many errors");
    end
endmodule
