// Self-checking unit TB for eits_spike_store (wrapper with 4 native DPBs).
// Covers A5.9: CLAIM/FILL 5760 spikes/SEAL/DRAIN 3840 words/RETIRE/RELEASE,
// channel-word-bit mapping, error codes 1..10, GG=0/GG=1.
// Uses the installed Gowin DPB model with GSR released.
`timescale 1ns/1ps
module tb_p10_spike_store_equiv #(parameter GG = 0);
    reg clk = 0, rst_n = 0;
    reg guard_failed = 0, guard_kill = 0;
    reg ctl_valid = 0;
    reg [1:0] ctl_op = 0;
    reg [31:0] ctl_tag = 0;
    reg [63:0] ctl_physical_lease = 0, ctl_job = 0;
    reg [31:0] ctl_bank_corr = 0, ctl_claim = 0;
    reg [839:0] ctl_frame_config = 0;
    reg ctl_registry_valid = 0, ctl_layout_valid = 0;
    reg ctl_backend_done = 0, ctl_backend_error = 0;
    reg [31:0] ctl_backend_useful_bytes = 0;
    reg ctl_external_refs_zero = 0;
    wire ctl_ready, candidate_ctl_ready;
    reg ctl_rsp_ready = 0;
    wire ctl_rsp_valid, candidate_ctl_rsp_valid;
    wire [1:0] ctl_rsp_op;
    wire [31:0] ctl_rsp_tag, ctl_rsp_bank_corr, ctl_rsp_claim;
    wire [63:0] ctl_rsp_physical_lease, ctl_rsp_job;
    reg spike_valid = 0;
    reg [31:0] spike_tag = 0;
    reg [2:0] spike_group = 0;
    reg [9:0] spike_pixel = 0;
    reg [11:0] spike_lane_mask = 0;
    reg [11:0] spike_value = 0, spike_saturated = 0, spike_error = 0;
    reg [63:0] spike_lease = 0, spike_job = 0;
    reg [31:0] spike_claim = 0, spike_cfg_tag = 0, spike_context_tag = 0,
               spike_destination_tag = 0;
    reg [511:0] spike_reference_bundle = 0;
    reg [6:0] spike_reference_available = 0;
    reg spike_reference_valid = 0;
    wire spike_ready, candidate_spike_ready;
    reg drain_valid = 0;
    reg [31:0] drain_tag = 0;
    reg [11:0] drain_word_index = 0;
    reg [63:0] drain_physical_lease = 0, drain_job = 0;
    reg [31:0] drain_bank_corr = 0, drain_claim = 0;
    wire drain_ready, candidate_drain_ready;
    reg read_rsp_ready = 0;
    wire read_rsp_valid, candidate_read_rsp_valid;
    wire [15:0] read_rsp_data;
    wire [235:0] read_rsp_metadata;
    wire owner_valid;
    wire [3:0] owner_phase;
    wire [839:0] owner_frame_config;
    wire [63:0] owner_lease, owner_job;
    wire [31:0] owner_claim;
    wire [63:0] owner_physical_lease;
    wire [31:0] owner_bank_corr;
    wire [12:0] accepted_vectors;
    wire [11:0] native_words_written, drain_words_issued, drain_words_acked;
    wire [1:0] credits_used;
    wire flush_busy, packed_complete, ddr_committed, fault;
    wire obs_W, obs_O, obs_local_sticky;
    wire [7:0] obs_current_code;
    wire [1:0] obs_record_origin;
    wire [4:0] obs_record_available;
    wire [31:0] obs_transaction_tag, obs_context_tag, obs_source_tag, obs_destination_tag;
    wire [11:0] obs_lane_error;
    wire [31:0] obs_expected_tag;
    wire obs_expected_tag_available, obs_reference_valid;
    wire [6:0] obs_reference_available;
    wire [511:0] obs_reference_bundle;
    wire diagnostic_valid;
    wire [7:0] diagnostic_code;
    wire [31:0] diagnostic_tag;
    wire [3:0] candidate_native_a_ce, candidate_native_a_write_enable, candidate_native_b_ce;
    wire [39:0] candidate_native_a_row, candidate_native_b_row;
    wire [7:0] candidate_native_a_byte_enable;
    wire [63:0] candidate_native_a_write_data;

    integer errors = 0, checks = 0, rnd = 0;
    integer i, g, p, n;
    reg [15:0] exp_word [0:3839];

    localparam [63:0] LEASE = 64'h1a1a_2b2b_3c3c_4d4d;
    localparam [63:0] JOB   = 64'h5e5e_6f6f_7070_8181;
    localparam [31:0] CLAIM = 32'hc1a1_0001;
    localparam [31:0] CFG   = 32'hc1a1_0002;
    localparam [31:0] CTX   = 32'hc1a1_0003;
    localparam [31:0] DST   = 32'hc1a1_0004;
    localparam [31:0] JBASE = 32'h0000_1000;
    localparam [31:0] DBASE = 32'h0000_7000;

    always #5 clk = ~clk;
    GSR GSR (.GSRI(1'b1));

    wire ctl_ready_v;
    wire candidate_ctl_ready_v;
    wire ctl_rsp_valid_v;
    wire candidate_ctl_rsp_valid_v;
    wire [1:0] ctl_rsp_op_v;
    wire [31:0] ctl_rsp_tag_v;
    wire [63:0] ctl_rsp_physical_lease_v;
    wire [63:0] ctl_rsp_job_v;
    wire [31:0] ctl_rsp_bank_corr_v;
    wire [31:0] ctl_rsp_claim_v;
    wire spike_ready_v;
    wire candidate_spike_ready_v;
    wire drain_ready_v;
    wire candidate_drain_ready_v;
    wire read_rsp_valid_v;
    wire candidate_read_rsp_valid_v;
    wire [15:0] read_rsp_data_v;
    wire [235:0] read_rsp_metadata_v;
    wire owner_valid_v;
    wire [3:0] owner_phase_v;
    wire [839:0] owner_frame_config_v;
    wire [63:0] owner_lease_v;
    wire [63:0] owner_job_v;
    wire [31:0] owner_claim_v;
    wire [63:0] owner_physical_lease_v;
    wire [31:0] owner_bank_corr_v;
    wire [12:0] accepted_vectors_v;
    wire [11:0] native_words_written_v;
    wire [11:0] drain_words_issued_v;
    wire [11:0] drain_words_acked_v;
    wire [1:0] credits_used_v;
    wire flush_busy_v;
    wire packed_complete_v;
    wire ddr_committed_v;
    wire fault_v;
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
    wire obs_reference_valid_v;
    wire [6:0] obs_reference_available_v;
    wire [511:0] obs_reference_bundle_v;
    wire diagnostic_valid_v;
    wire [7:0] diagnostic_code_v;
    wire [31:0] diagnostic_tag_v;
    wire [3:0] candidate_native_a_ce_v;
    wire [3:0] candidate_native_a_write_enable_v;
    wire [39:0] candidate_native_a_row_v;
    wire [7:0] candidate_native_a_byte_enable_v;
    wire [63:0] candidate_native_a_write_data_v;
    wire [3:0] candidate_native_b_ce_v;
    wire [39:0] candidate_native_b_row_v;
    eits_spike_store #(.GLOBAL_GUARD(1'b0)) u_dut (
        .clk(clk), .rst_n(rst_n),
        .guard_failed(guard_failed), .guard_kill(guard_kill),
        .ctl_valid(ctl_valid), .ctl_op(ctl_op), .ctl_tag(ctl_tag),
        .ctl_physical_lease(ctl_physical_lease), .ctl_job(ctl_job),
        .ctl_bank_corr(ctl_bank_corr), .ctl_claim(ctl_claim),
        .ctl_frame_config(ctl_frame_config), .ctl_registry_valid(ctl_registry_valid),
        .ctl_layout_valid(ctl_layout_valid), .ctl_backend_done(ctl_backend_done),
        .ctl_backend_error(ctl_backend_error),
        .ctl_backend_useful_bytes(ctl_backend_useful_bytes),
        .ctl_external_refs_zero(ctl_external_refs_zero),
        .ctl_ready(ctl_ready), .candidate_ctl_ready(candidate_ctl_ready),
        .ctl_rsp_ready(ctl_rsp_ready), .ctl_rsp_valid(ctl_rsp_valid),
        .candidate_ctl_rsp_valid(candidate_ctl_rsp_valid),
        .ctl_rsp_op(ctl_rsp_op), .ctl_rsp_tag(ctl_rsp_tag),
        .ctl_rsp_physical_lease(ctl_rsp_physical_lease),
        .ctl_rsp_job(ctl_rsp_job), .ctl_rsp_bank_corr(ctl_rsp_bank_corr),
        .ctl_rsp_claim(ctl_rsp_claim),
        .spike_valid(spike_valid), .spike_tag(spike_tag),
        .spike_group(spike_group), .spike_pixel(spike_pixel),
        .spike_lane_mask(spike_lane_mask), .spike_value(spike_value),
        .spike_saturated(spike_saturated), .spike_error(spike_error),
        .spike_lease(spike_lease), .spike_job(spike_job),
        .spike_claim(spike_claim), .spike_cfg_tag(spike_cfg_tag),
        .spike_context_tag(spike_context_tag),
        .spike_destination_tag(spike_destination_tag),
        .spike_reference_bundle(spike_reference_bundle),
        .spike_reference_available(spike_reference_available),
        .spike_reference_valid(spike_reference_valid),
        .spike_ready(spike_ready), .candidate_spike_ready(candidate_spike_ready),
        .drain_valid(drain_valid), .drain_tag(drain_tag),
        .drain_word_index(drain_word_index),
        .drain_physical_lease(drain_physical_lease), .drain_job(drain_job),
        .drain_bank_corr(drain_bank_corr), .drain_claim(drain_claim),
        .drain_ready(drain_ready), .candidate_drain_ready(candidate_drain_ready),
        .read_rsp_ready(read_rsp_ready), .read_rsp_valid(read_rsp_valid),
        .candidate_read_rsp_valid(candidate_read_rsp_valid),
        .read_rsp_data(read_rsp_data), .read_rsp_metadata(read_rsp_metadata),
        .owner_valid(owner_valid), .owner_phase(owner_phase),
        .owner_frame_config(owner_frame_config), .owner_lease(owner_lease),
        .owner_job(owner_job), .owner_claim(owner_claim),
        .owner_physical_lease(owner_physical_lease),
        .owner_bank_corr(owner_bank_corr), .accepted_vectors(accepted_vectors),
        .native_words_written(native_words_written),
        .drain_words_issued(drain_words_issued),
        .drain_words_acked(drain_words_acked), .credits_used(credits_used),
        .flush_busy(flush_busy), .packed_complete(packed_complete),
        .ddr_committed(ddr_committed), .fault(fault),
        .obs_W(obs_W), .obs_O(obs_O), .obs_local_sticky(obs_local_sticky),
        .obs_current_code(obs_current_code),
        .obs_record_origin(obs_record_origin),
        .obs_record_available(obs_record_available),
        .obs_transaction_tag(obs_transaction_tag),
        .obs_context_tag(obs_context_tag),
        .obs_source_tag(obs_source_tag),
        .obs_destination_tag(obs_destination_tag),
        .obs_lane_error(obs_lane_error), .obs_expected_tag(obs_expected_tag),
        .obs_expected_tag_available(obs_expected_tag_available),
        .obs_reference_valid(obs_reference_valid),
        .obs_reference_available(obs_reference_available),
        .obs_reference_bundle(obs_reference_bundle),
        .diagnostic_valid(diagnostic_valid), .diagnostic_code(diagnostic_code),
        .diagnostic_tag(diagnostic_tag),
        .candidate_native_a_ce(candidate_native_a_ce),
        .candidate_native_a_write_enable(candidate_native_a_write_enable),
        .candidate_native_a_row(candidate_native_a_row),
        .candidate_native_a_byte_enable(candidate_native_a_byte_enable),
        .candidate_native_a_write_data(candidate_native_a_write_data),
        .candidate_native_b_ce(candidate_native_b_ce),
        .candidate_native_b_row(candidate_native_b_row));
    eits_p10_spike_store u_var (
        .clk(clk), .rst_n(rst_n),
        .guard_failed(guard_failed), .guard_kill(guard_kill),
        .ctl_valid(ctl_valid), .ctl_op(ctl_op), .ctl_tag(ctl_tag),
        .ctl_physical_lease(ctl_physical_lease), .ctl_job(ctl_job),
        .ctl_bank_corr(ctl_bank_corr), .ctl_claim(ctl_claim),
        .ctl_frame_config(ctl_frame_config), .ctl_registry_valid(ctl_registry_valid),
        .ctl_layout_valid(ctl_layout_valid), .ctl_backend_done(ctl_backend_done),
        .ctl_backend_error(ctl_backend_error),
        .ctl_backend_useful_bytes(ctl_backend_useful_bytes),
        .ctl_external_refs_zero(ctl_external_refs_zero),
        .ctl_ready(ctl_ready_v), .candidate_ctl_ready(candidate_ctl_ready_v),
        .ctl_rsp_ready(ctl_rsp_ready), .ctl_rsp_valid(ctl_rsp_valid_v),
        .candidate_ctl_rsp_valid(candidate_ctl_rsp_valid_v),
        .ctl_rsp_op(ctl_rsp_op_v), .ctl_rsp_tag(ctl_rsp_tag_v),
        .ctl_rsp_physical_lease(ctl_rsp_physical_lease_v),
        .ctl_rsp_job(ctl_rsp_job_v), .ctl_rsp_bank_corr(ctl_rsp_bank_corr_v),
        .ctl_rsp_claim(ctl_rsp_claim_v),
        .spike_valid(spike_valid), .spike_tag(spike_tag),
        .spike_group(spike_group), .spike_pixel(spike_pixel),
        .spike_lane_mask(spike_lane_mask), .spike_value(spike_value),
        .spike_saturated(spike_saturated), .spike_error(spike_error),
        .spike_lease(spike_lease), .spike_job(spike_job),
        .spike_claim(spike_claim), .spike_cfg_tag(spike_cfg_tag),
        .spike_context_tag(spike_context_tag),
        .spike_destination_tag(spike_destination_tag),
        .spike_reference_bundle(spike_reference_bundle),
        .spike_reference_available(spike_reference_available),
        .spike_reference_valid(spike_reference_valid),
        .spike_ready(spike_ready_v), .candidate_spike_ready(candidate_spike_ready_v),
        .drain_valid(drain_valid), .drain_tag(drain_tag),
        .drain_word_index(drain_word_index),
        .drain_physical_lease(drain_physical_lease), .drain_job(drain_job),
        .drain_bank_corr(drain_bank_corr), .drain_claim(drain_claim),
        .drain_ready(drain_ready_v), .candidate_drain_ready(candidate_drain_ready_v),
        .read_rsp_ready(read_rsp_ready), .read_rsp_valid(read_rsp_valid_v),
        .candidate_read_rsp_valid(candidate_read_rsp_valid_v),
        .read_rsp_data(read_rsp_data_v), .read_rsp_metadata(read_rsp_metadata_v),
        .owner_valid(owner_valid_v), .owner_phase(owner_phase_v),
        .owner_frame_config(owner_frame_config_v), .owner_lease(owner_lease_v),
        .owner_job(owner_job_v), .owner_claim(owner_claim_v),
        .owner_physical_lease(owner_physical_lease_v),
        .owner_bank_corr(owner_bank_corr_v), .accepted_vectors(accepted_vectors_v),
        .native_words_written(native_words_written_v),
        .drain_words_issued(drain_words_issued_v),
        .drain_words_acked(drain_words_acked_v), .credits_used(credits_used_v),
        .flush_busy(flush_busy_v), .packed_complete(packed_complete_v),
        .ddr_committed(ddr_committed_v), .fault(fault_v),
        .obs_W(obs_W_v), .obs_O(obs_O_v), .obs_local_sticky(obs_local_sticky_v),
        .obs_current_code(obs_current_code_v),
        .obs_record_origin(obs_record_origin_v),
        .obs_record_available(obs_record_available_v),
        .obs_transaction_tag(obs_transaction_tag_v),
        .obs_context_tag(obs_context_tag_v),
        .obs_source_tag(obs_source_tag_v),
        .obs_destination_tag(obs_destination_tag_v),
        .obs_lane_error(obs_lane_error_v), .obs_expected_tag(obs_expected_tag_v),
        .obs_expected_tag_available(obs_expected_tag_available_v),
        .obs_reference_valid(obs_reference_valid_v),
        .obs_reference_available(obs_reference_available_v),
        .obs_reference_bundle(obs_reference_bundle_v),
        .diagnostic_valid(diagnostic_valid_v), .diagnostic_code(diagnostic_code_v),
        .diagnostic_tag(diagnostic_tag_v),
        .candidate_native_a_ce(candidate_native_a_ce_v),
        .candidate_native_a_write_enable(candidate_native_a_write_enable_v),
        .candidate_native_a_row(candidate_native_a_row_v),
        .candidate_native_a_byte_enable(candidate_native_a_byte_enable_v),
        .candidate_native_a_write_data(candidate_native_a_write_data_v),
        .candidate_native_b_ce(candidate_native_b_ce_v),
        .candidate_native_b_row(candidate_native_b_row_v));

    // DUT-vs-DUT comparison every cycle (P10 variant equivalence, D1 / VM-03).
    // NOTE: the fault-injection section of the source TB FORCES internals of the reference DUT only
    // (`force u_dut.*`), so the comparator is disabled there -- the canonical oracle checks still run.
    reg cmp_en = 1'b1;
    always @(posedge clk) begin
        if (rst_n && cmp_en) begin
            checks = checks + 1;
            if (ctl_ready !== ctl_ready_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH ctl_ready ref=%h var=%h (t=%0t)", ctl_ready, ctl_ready_v, $time); end
            checks = checks + 1;
            if (candidate_ctl_ready !== candidate_ctl_ready_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH candidate_ctl_ready ref=%h var=%h (t=%0t)", candidate_ctl_ready, candidate_ctl_ready_v, $time); end
            checks = checks + 1;
            if (ctl_rsp_valid !== ctl_rsp_valid_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH ctl_rsp_valid ref=%h var=%h (t=%0t)", ctl_rsp_valid, ctl_rsp_valid_v, $time); end
            checks = checks + 1;
            if (candidate_ctl_rsp_valid !== candidate_ctl_rsp_valid_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH candidate_ctl_rsp_valid ref=%h var=%h (t=%0t)", candidate_ctl_rsp_valid, candidate_ctl_rsp_valid_v, $time); end
            checks = checks + 1;
            if (ctl_rsp_op !== ctl_rsp_op_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH ctl_rsp_op ref=%h var=%h (t=%0t)", ctl_rsp_op, ctl_rsp_op_v, $time); end
            checks = checks + 1;
            if (ctl_rsp_tag !== ctl_rsp_tag_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH ctl_rsp_tag ref=%h var=%h (t=%0t)", ctl_rsp_tag, ctl_rsp_tag_v, $time); end
            checks = checks + 1;
            if (ctl_rsp_physical_lease !== ctl_rsp_physical_lease_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH ctl_rsp_physical_lease ref=%h var=%h (t=%0t)", ctl_rsp_physical_lease, ctl_rsp_physical_lease_v, $time); end
            checks = checks + 1;
            if (ctl_rsp_job !== ctl_rsp_job_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH ctl_rsp_job ref=%h var=%h (t=%0t)", ctl_rsp_job, ctl_rsp_job_v, $time); end
            checks = checks + 1;
            if (ctl_rsp_bank_corr !== ctl_rsp_bank_corr_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH ctl_rsp_bank_corr ref=%h var=%h (t=%0t)", ctl_rsp_bank_corr, ctl_rsp_bank_corr_v, $time); end
            checks = checks + 1;
            if (ctl_rsp_claim !== ctl_rsp_claim_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH ctl_rsp_claim ref=%h var=%h (t=%0t)", ctl_rsp_claim, ctl_rsp_claim_v, $time); end
            checks = checks + 1;
            if (spike_ready !== spike_ready_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH spike_ready ref=%h var=%h (t=%0t)", spike_ready, spike_ready_v, $time); end
            checks = checks + 1;
            if (candidate_spike_ready !== candidate_spike_ready_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH candidate_spike_ready ref=%h var=%h (t=%0t)", candidate_spike_ready, candidate_spike_ready_v, $time); end
            checks = checks + 1;
            if (drain_ready !== drain_ready_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH drain_ready ref=%h var=%h (t=%0t)", drain_ready, drain_ready_v, $time); end
            checks = checks + 1;
            if (candidate_drain_ready !== candidate_drain_ready_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH candidate_drain_ready ref=%h var=%h (t=%0t)", candidate_drain_ready, candidate_drain_ready_v, $time); end
            checks = checks + 1;
            if (read_rsp_valid !== read_rsp_valid_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH read_rsp_valid ref=%h var=%h (t=%0t)", read_rsp_valid, read_rsp_valid_v, $time); end
            checks = checks + 1;
            if (candidate_read_rsp_valid !== candidate_read_rsp_valid_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH candidate_read_rsp_valid ref=%h var=%h (t=%0t)", candidate_read_rsp_valid, candidate_read_rsp_valid_v, $time); end
            checks = checks + 1;
            if (read_rsp_data !== read_rsp_data_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH read_rsp_data ref=%h var=%h (t=%0t)", read_rsp_data, read_rsp_data_v, $time); end
            checks = checks + 1;
            if (read_rsp_metadata !== read_rsp_metadata_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH read_rsp_metadata ref=%h var=%h (t=%0t)", read_rsp_metadata, read_rsp_metadata_v, $time); end
            checks = checks + 1;
            if (owner_valid !== owner_valid_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH owner_valid ref=%h var=%h (t=%0t)", owner_valid, owner_valid_v, $time); end
            checks = checks + 1;
            if (owner_phase !== owner_phase_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH owner_phase ref=%h var=%h (t=%0t)", owner_phase, owner_phase_v, $time); end
            checks = checks + 1;
            if (owner_frame_config !== owner_frame_config_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH owner_frame_config ref=%h var=%h (t=%0t)", owner_frame_config, owner_frame_config_v, $time); end
            checks = checks + 1;
            if (owner_lease !== owner_lease_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH owner_lease ref=%h var=%h (t=%0t)", owner_lease, owner_lease_v, $time); end
            checks = checks + 1;
            if (owner_job !== owner_job_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH owner_job ref=%h var=%h (t=%0t)", owner_job, owner_job_v, $time); end
            checks = checks + 1;
            if (owner_claim !== owner_claim_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH owner_claim ref=%h var=%h (t=%0t)", owner_claim, owner_claim_v, $time); end
            checks = checks + 1;
            if (owner_physical_lease !== owner_physical_lease_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH owner_physical_lease ref=%h var=%h (t=%0t)", owner_physical_lease, owner_physical_lease_v, $time); end
            checks = checks + 1;
            if (owner_bank_corr !== owner_bank_corr_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH owner_bank_corr ref=%h var=%h (t=%0t)", owner_bank_corr, owner_bank_corr_v, $time); end
            checks = checks + 1;
            if (accepted_vectors !== accepted_vectors_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH accepted_vectors ref=%h var=%h (t=%0t)", accepted_vectors, accepted_vectors_v, $time); end
            checks = checks + 1;
            if (native_words_written !== native_words_written_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH native_words_written ref=%h var=%h (t=%0t)", native_words_written, native_words_written_v, $time); end
            checks = checks + 1;
            if (drain_words_issued !== drain_words_issued_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH drain_words_issued ref=%h var=%h (t=%0t)", drain_words_issued, drain_words_issued_v, $time); end
            checks = checks + 1;
            if (drain_words_acked !== drain_words_acked_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH drain_words_acked ref=%h var=%h (t=%0t)", drain_words_acked, drain_words_acked_v, $time); end
            checks = checks + 1;
            if (credits_used !== credits_used_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH credits_used ref=%h var=%h (t=%0t)", credits_used, credits_used_v, $time); end
            checks = checks + 1;
            if (flush_busy !== flush_busy_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH flush_busy ref=%h var=%h (t=%0t)", flush_busy, flush_busy_v, $time); end
            checks = checks + 1;
            if (packed_complete !== packed_complete_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH packed_complete ref=%h var=%h (t=%0t)", packed_complete, packed_complete_v, $time); end
            checks = checks + 1;
            if (ddr_committed !== ddr_committed_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH ddr_committed ref=%h var=%h (t=%0t)", ddr_committed, ddr_committed_v, $time); end
            checks = checks + 1;
            if (fault !== fault_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH fault ref=%h var=%h (t=%0t)", fault, fault_v, $time); end
            checks = checks + 1;
            if (obs_W !== obs_W_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH obs_W ref=%h var=%h (t=%0t)", obs_W, obs_W_v, $time); end
            checks = checks + 1;
            if (obs_O !== obs_O_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH obs_O ref=%h var=%h (t=%0t)", obs_O, obs_O_v, $time); end
            checks = checks + 1;
            if (obs_local_sticky !== obs_local_sticky_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH obs_local_sticky ref=%h var=%h (t=%0t)", obs_local_sticky, obs_local_sticky_v, $time); end
            checks = checks + 1;
            if (obs_current_code !== obs_current_code_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH obs_current_code ref=%h var=%h (t=%0t)", obs_current_code, obs_current_code_v, $time); end
            checks = checks + 1;
            if (obs_record_origin !== obs_record_origin_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH obs_record_origin ref=%h var=%h (t=%0t)", obs_record_origin, obs_record_origin_v, $time); end
            checks = checks + 1;
            if (obs_record_available !== obs_record_available_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH obs_record_available ref=%h var=%h (t=%0t)", obs_record_available, obs_record_available_v, $time); end
            checks = checks + 1;
            if (obs_transaction_tag !== obs_transaction_tag_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH obs_transaction_tag ref=%h var=%h (t=%0t)", obs_transaction_tag, obs_transaction_tag_v, $time); end
            checks = checks + 1;
            if (obs_context_tag !== obs_context_tag_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH obs_context_tag ref=%h var=%h (t=%0t)", obs_context_tag, obs_context_tag_v, $time); end
            checks = checks + 1;
            if (obs_source_tag !== obs_source_tag_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH obs_source_tag ref=%h var=%h (t=%0t)", obs_source_tag, obs_source_tag_v, $time); end
            checks = checks + 1;
            if (obs_destination_tag !== obs_destination_tag_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH obs_destination_tag ref=%h var=%h (t=%0t)", obs_destination_tag, obs_destination_tag_v, $time); end
            checks = checks + 1;
            if (obs_lane_error !== obs_lane_error_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH obs_lane_error ref=%h var=%h (t=%0t)", obs_lane_error, obs_lane_error_v, $time); end
            checks = checks + 1;
            if (obs_expected_tag !== obs_expected_tag_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH obs_expected_tag ref=%h var=%h (t=%0t)", obs_expected_tag, obs_expected_tag_v, $time); end
            checks = checks + 1;
            if (obs_expected_tag_available !== obs_expected_tag_available_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH obs_expected_tag_available ref=%h var=%h (t=%0t)", obs_expected_tag_available, obs_expected_tag_available_v, $time); end
            checks = checks + 1;
            if (obs_reference_valid !== obs_reference_valid_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH obs_reference_valid ref=%h var=%h (t=%0t)", obs_reference_valid, obs_reference_valid_v, $time); end
            checks = checks + 1;
            if (obs_reference_available !== obs_reference_available_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH obs_reference_available ref=%h var=%h (t=%0t)", obs_reference_available, obs_reference_available_v, $time); end
            checks = checks + 1;
            if (obs_reference_bundle !== obs_reference_bundle_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH obs_reference_bundle ref=%h var=%h (t=%0t)", obs_reference_bundle, obs_reference_bundle_v, $time); end
            checks = checks + 1;
            if (diagnostic_valid !== diagnostic_valid_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH diagnostic_valid ref=%h var=%h (t=%0t)", diagnostic_valid, diagnostic_valid_v, $time); end
            checks = checks + 1;
            if (diagnostic_code !== diagnostic_code_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH diagnostic_code ref=%h var=%h (t=%0t)", diagnostic_code, diagnostic_code_v, $time); end
            checks = checks + 1;
            if (diagnostic_tag !== diagnostic_tag_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH diagnostic_tag ref=%h var=%h (t=%0t)", diagnostic_tag, diagnostic_tag_v, $time); end
            checks = checks + 1;
            if (candidate_native_a_ce !== candidate_native_a_ce_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH candidate_native_a_ce ref=%h var=%h (t=%0t)", candidate_native_a_ce, candidate_native_a_ce_v, $time); end
            checks = checks + 1;
            if (candidate_native_a_write_enable !== candidate_native_a_write_enable_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH candidate_native_a_write_enable ref=%h var=%h (t=%0t)", candidate_native_a_write_enable, candidate_native_a_write_enable_v, $time); end
            checks = checks + 1;
            if (candidate_native_a_row !== candidate_native_a_row_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH candidate_native_a_row ref=%h var=%h (t=%0t)", candidate_native_a_row, candidate_native_a_row_v, $time); end
            checks = checks + 1;
            if (candidate_native_a_byte_enable !== candidate_native_a_byte_enable_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH candidate_native_a_byte_enable ref=%h var=%h (t=%0t)", candidate_native_a_byte_enable, candidate_native_a_byte_enable_v, $time); end
            checks = checks + 1;
            if (candidate_native_a_write_data !== candidate_native_a_write_data_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH candidate_native_a_write_data ref=%h var=%h (t=%0t)", candidate_native_a_write_data, candidate_native_a_write_data_v, $time); end
            checks = checks + 1;
            if (candidate_native_b_ce !== candidate_native_b_ce_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH candidate_native_b_ce ref=%h var=%h (t=%0t)", candidate_native_b_ce, candidate_native_b_ce_v, $time); end
            checks = checks + 1;
            if (candidate_native_b_row !== candidate_native_b_row_v) begin errors = errors + 1; $display("TB_P10_SPK_EQ: MISMATCH candidate_native_b_row ref=%h var=%h (t=%0t)", candidate_native_b_row, candidate_native_b_row_v, $time); end
        end
    end


    function [511:0] mbref;
        begin
            mbref = 512'd0;
            mbref[95:0]     = 96'h0123_4567_89ab_cdef_fedc_ba98;
            mbref[447:352]  = 96'h0123_4567_89ab_cdef_fedc_ba98;
            mbref[159:96]   = JOB;
            mbref[351:288]  = LEASE;
            mbref[479:448]  = CLAIM;
            mbref[223:160]  = 96'h1111_2222_3333_4444_5555_6666;
        end
    endfunction

    function [839:0] mkframe;
        begin
            mkframe = 840'd0;
            mkframe[31:0]   = JBASE;
            mkframe[95:32]  = LEASE;
            mkframe[159:96] = JOB;
            mkframe[191:160] = CLAIM;
            mkframe[223:192] = CFG;
            mkframe[255:224] = CTX;
            mkframe[287:256] = DST;
            mkframe[319:288] = DBASE;
            mkframe[831:320] = mbref();
            mkframe[838:832] = 7'h77;
            mkframe[839]     = 1'b1;
        end
    endfunction

    function [11:0] sval;
        input integer gg;
        input integer px;
        integer ln;
        begin
            sval = 12'd0;
            for (ln = 0; ln < 12; ln = ln + 1) begin
                if (!((gg == 5) && (ln > 3)))
                    sval[ln] = (((px + ln*5 + gg*17) % 3) == 0);
            end
        end
    endfunction

    function integer word_of;
        input integer gg;
        input integer px;
        input integer ln;
        begin
            word_of = 60*(12*gg + ln) + (px / 16);
        end
    endfunction

    task fail_msg(input [1023:0] msg);
        begin
            errors = errors + 1;
            $display("TB_P10_SPK_EQ: MISMATCH %0s (t=%0t)", msg, $time);
        end
    endtask

    task reset_dut;
        begin
            @(negedge clk);
            rst_n = 0; ctl_valid = 0; ctl_rsp_ready = 0; spike_valid = 0;
            drain_valid = 0; read_rsp_ready = 0; guard_failed = 0; guard_kill = 0;
            ctl_registry_valid = 0; ctl_layout_valid = 0;
            ctl_backend_done = 0; ctl_backend_error = 0; ctl_external_refs_zero = 0;
            repeat (3) @(posedge clk); @(negedge clk); rst_n = 1;
            repeat (2) @(posedge clk);
        end
    endtask

    task ctl_send(input [1:0] op, input [31:0] tag, input [63:0] pl, input [63:0] job,
                  input [31:0] corr, input [31:0] claim, input [839:0] fcfg,
                  input regv, input layv, input bdone, input berr, input [31:0] useful,
                  input extz, input exp_ok, input [7:0] exp_code);
        integer w;
        begin
            @(negedge clk);
            ctl_valid = 1; ctl_op = op; ctl_tag = tag;
            ctl_physical_lease = pl; ctl_job = job; ctl_bank_corr = corr;
            ctl_claim = claim; ctl_frame_config = fcfg;
            ctl_registry_valid = regv; ctl_layout_valid = layv;
            ctl_backend_done = bdone; ctl_backend_error = berr;
            ctl_backend_useful_bytes = useful; ctl_external_refs_zero = extz;
            #1;
            if (!exp_ok) begin
                checks = checks + 1;
                if (ctl_ready !== 1'b0) fail_msg("malformed ctl_ready");
                @(posedge clk);
                checks = checks + 1;
                if (obs_W !== 1'b1 && diagnostic_valid !== 1'b1)
                    fail_msg("malformed obs_W");
                @(negedge clk); ctl_valid = 0;
                repeat (2) @(posedge clk); @(negedge clk);
                checks = checks + 1;
                if (fault !== 1'b1) fail_msg("malformed no fault");
                checks = checks + 1;
                if (diagnostic_code !== exp_code) begin
                    $display("TB_P10_SPK_EQ: diag code=%0d exp=%0d op=%0d",
                             diagnostic_code, exp_code, op);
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
                        if (ctl_rsp_op !== op || ctl_rsp_tag !== tag ||
                            ctl_rsp_physical_lease !== pl || ctl_rsp_job !== job ||
                            ctl_rsp_bank_corr !== corr || ctl_rsp_claim !== claim)
                            fail_msg("ctl reply identity");
                        repeat ($unsigned($random(rnd)) % 2) @(negedge clk);
                        ctl_rsp_ready = 1; @(posedge clk); @(negedge clk);
                        ctl_rsp_ready = 0;
                    end
                end
            end
        end
    endtask

    task claim_good(input [31:0] tag);
        begin
            ctl_send(2'd0, tag, LEASE, JOB, 32'h1234_0001, CLAIM, mkframe(),
                     1'b1, 1'b1, 1'b0, 1'b0, 32'd0, 1'b0, 1'b1, 8'd0);
            checks = checks + 1;
            if (owner_phase !== 4'd2 || owner_valid !== 1'b1)
                fail_msg("claim did not reach FILL");
        end
    endtask

    task seal_good(input [31:0] tag, input exp_ok, input [7:0] exp_code);
        begin
            ctl_send(2'd1, tag, LEASE, JOB, 32'h1234_0001, CLAIM, 840'd0,
                     1'b0, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, exp_ok, exp_code);
            if (exp_ok) begin
                checks = checks + 1;
                if (owner_phase !== 4'd5) fail_msg("seal did not reach DRAIN");
            end
        end
    endtask

    task retire_cmd(input [31:0] tag, input bdone, input berr, input [31:0] useful,
                    input exp_ok, input [7:0] exp_code);
        begin
            ctl_send(2'd2, tag, LEASE, JOB, 32'h1234_0001, CLAIM, 840'd0,
                     1'b0, 1'b0, bdone, berr, useful, 1'b0, exp_ok, exp_code);
            if (exp_ok) begin
                checks = checks + 1;
                if (owner_phase !== 4'd8) fail_msg("retire not RETIRED");
                checks = checks + 1;
                if (ddr_committed !== 1'b1) fail_msg("retire not ddr_committed");
            end
        end
    endtask

    task release_cmd(input [31:0] tag, input extz, input exp_ok, input [7:0] exp_code);
        begin
            ctl_send(2'd3, tag, LEASE, JOB, 32'h1234_0001, CLAIM, 840'd0,
                     1'b0, 1'b0, 1'b0, 1'b0, 32'd0, extz, exp_ok, exp_code);
            if (exp_ok) begin
                checks = checks + 1;
                if (owner_phase !== 4'd0 || owner_valid !== 1'b0)
                    fail_msg("release not FREE");
            end
        end
    endtask

    task spike_beat(input integer gg, input integer px, input integer idx,
                    input [11:0] value, input [11:0] sat, input [11:0] err,
                    input exp_ready, input model);
        integer w, ln;
        reg [11:0] mask;
        begin
            mask = (gg == 5) ? 12'h00f : 12'hfff;
            @(negedge clk);
            spike_valid = 1; spike_tag = JBASE + idx;
            spike_group = gg[2:0]; spike_pixel = px[9:0];
            spike_lane_mask = mask; spike_value = value;
            spike_saturated = sat; spike_error = err;
            spike_lease = LEASE; spike_job = JOB; spike_claim = CLAIM;
            spike_cfg_tag = CFG; spike_context_tag = CTX;
            spike_destination_tag = DST;
            spike_reference_bundle = mbref();
            spike_reference_available = 7'h77; spike_reference_valid = 1'b1;
            #1;
            if (!exp_ready) begin
                checks = checks + 1;
                if (spike_ready !== 1'b0) fail_msg("faulting spike_ready");
                @(posedge clk); @(negedge clk); spike_valid = 0;
            end else begin
                w = 0;
                while ((spike_ready !== 1'b1) && (w < 40)) begin
                    @(negedge clk); w = w + 1;
                end
                checks = checks + 1;
                if (spike_ready !== 1'b1) begin
                    $display("TB_P10_SPK_EQ: spike g=%0d p=%0d ready timeout flush=%0d",
                             gg, px, flush_busy);
                    fail_msg("spike_ready timeout");
                end
                @(posedge clk); @(negedge clk); spike_valid = 0;
                if (model) begin
                    for (ln = 0; ln < 12; ln = ln + 1) begin
                        if (!((gg == 5) && (ln > 3))) begin
                            w = word_of(gg, px, ln);
                            if (value[ln])
                                exp_word[w] = exp_word[w] | (16'd1 << px[3:0]);
                            else
                                exp_word[w] = exp_word[w] & ~(16'd1 << px[3:0]);
                        end
                    end
                end
            end
        end
    endtask

    task fill_all(input model);
        integer vg, vp, cnt;
        begin
            cnt = 0;
            for (vg = 0; vg < 6; vg = vg + 1) begin
                for (vp = 0; vp < 960; vp = vp + 1) begin
                    spike_beat(vg, vp, cnt, sval(vg, vp), 12'd0, 12'd0, 1'b1, model);
                    cnt = cnt + 1;
                    if ((cnt % 960) == 0) begin
                        checks = checks + 1;
                        if (accepted_vectors !== cnt[12:0])
                            fail_msg("accepted_vectors group boundary");
                    end
                end
            end
            while ((flush_busy === 1'b1) || (native_words_written !== 12'd3840))
                @(posedge clk);
            @(negedge clk);
            checks = checks + 1;
            if (accepted_vectors !== 13'd5760) fail_msg("accepted_vectors final");
            checks = checks + 1;
            if (native_words_written !== 12'd3840) fail_msg("written final");
            checks = checks + 1;
            if (packed_complete !== 1'b1) fail_msg("packed_complete");
        end
    endtask

    task drain_word(input integer idx, input exp_ok, input [11:0] wrong_index);
        integer w;
        reg [11:0] widx;
        reg [31:0] mtags;
        begin
            widx = exp_ok ? idx[11:0] : wrong_index;
            @(negedge clk);
            drain_valid = 1; drain_tag = DBASE + widx;
            drain_word_index = widx;
            drain_physical_lease = LEASE; drain_job = JOB;
            drain_bank_corr = 32'h1234_0001; drain_claim = CLAIM;
            #1;
            if (!exp_ok) begin
                @(posedge clk);
                checks = checks + 1;
                if (fault !== 1'b1) fail_msg("bad drain no fault");
                @(negedge clk); drain_valid = 0;
            end else begin
                w = 0;
                while ((drain_ready !== 1'b1) && (w < 20)) begin @(posedge clk); w = w + 1; end
                checks = checks + 1;
                if (drain_ready !== 1'b1) fail_msg("drain_ready timeout");
                @(posedge clk); @(negedge clk); drain_valid = 0;
                w = 0;
                while ((read_rsp_valid !== 1'b1) && (w < 30)) begin
                    @(posedge clk); w = w + 1;
                end
                @(negedge clk);
                checks = checks + 1;
                if (read_rsp_valid !== 1'b1) fail_msg("drain response timeout");
                else begin
                    mtags = read_rsp_metadata[43:12];
                    checks = checks + 1;
                    if (read_rsp_metadata[11:0] !== idx[11:0])
                        fail_msg("response word index");
                    checks = checks + 1;
                    if (mtags !== (DBASE + idx)) fail_msg("response tag");
                    checks = checks + 1;
                    if (read_rsp_data !== exp_word[idx]) begin
                        if (errors < 6)
                            $display("TB_P10_SPK_EQ: word %0d got=%h exp=%h",
                                     idx, read_rsp_data, exp_word[idx]);
                        fail_msg("response data");
                    end
                    repeat ($unsigned($random(rnd)) % 2) @(negedge clk);
                    read_rsp_ready = 1; @(posedge clk); @(negedge clk);
                    read_rsp_ready = 0;
                end
            end
        end
    endtask

    task drain_all;
        integer d;
        begin
            for (d = 0; d < 3840; d = d + 1)
                drain_word(d, 1'b1, 12'd0);
            checks = checks + 1;
            if (owner_phase !== 4'd6) fail_msg("drain did not reach WAIT_DDR");
            checks = checks + 1;
            if (drain_words_issued !== 12'd3840 || drain_words_acked !== 12'd3840)
                fail_msg("drain counters");
            checks = checks + 1;
            if (credits_used !== 2'd0) fail_msg("credits not empty");
        end
    endtask

    initial begin
        rnd = 32'h5eed_5eed;
        $display("TB_P10_SPK_EQ: enter GG=%0d", GG);
        for (i = 0; i < 3840; i = i + 1) exp_word[i] = 16'd0;
        reset_dut();
        // ---------- main session ----------
        claim_good(32'hA001);
        fill_all(1'b1);
        seal_good(32'hA002, 1'b1, 8'd0);
        drain_all();
        retire_cmd(32'hA003, 1'b1, 1'b0, 32'd7680, 1'b1, 8'd0);
        release_cmd(32'hA004, 1'b1, 1'b1, 8'd0);
        // ---------- error 1: bad claim schema ----------
        reset_dut();
        ctl_send(2'd0, 32'hB001, LEASE, JOB, 32'h1234_0001, CLAIM, mkframe(),
                 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 8'd1);
        // ---------- error 2: SEAL before FULL ----------
        reset_dut();
        claim_good(32'hB002);
        seal_good(32'hB003, 1'b0, 8'd2);
        // ---------- error 4: spike owner mismatch ----------
        reset_dut();
        claim_good(32'hB004);
        @(negedge clk);
        spike_valid = 1; spike_tag = JBASE; spike_group = 3'd0;
        spike_pixel = 10'd0; spike_lane_mask = 12'hfff; spike_value = sval(0,0);
        spike_saturated = 12'd0; spike_error = 12'd0;
        spike_lease = LEASE + 64'd1; spike_job = JOB; spike_claim = CLAIM;
        spike_cfg_tag = CFG; spike_context_tag = CTX; spike_destination_tag = DST;
        spike_reference_bundle = mbref(); spike_reference_available = 7'h77;
        spike_reference_valid = 1'b1;
        @(posedge clk);
        checks = checks + 1;
        if (fault !== 1'b1) fail_msg("spike owner no fault");
        @(negedge clk); spike_valid = 0;
        repeat (2) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (diagnostic_code !== 8'd4) fail_msg("spike owner code");
        // ---------- error 5: spike order/tag ----------
        reset_dut();
        claim_good(32'hB005);
        spike_beat(0, 0, 1, sval(0,0), 12'd0, 12'd0, 1'b0, 1'b0);
        repeat (2) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (diagnostic_code !== 8'd5) fail_msg("spike order code");
        // ---------- error 6: spike lane error ----------
        reset_dut();
        claim_good(32'hB006);
        spike_beat(0, 0, 0, 12'd0, 12'd0, 12'h001, 1'b0, 1'b0);
        repeat (2) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (diagnostic_code !== 8'd6) fail_msg("spike error code");
        // ---------- error 7: drain owner in FILL ----------
        reset_dut();
        claim_good(32'hB007);
        @(negedge clk);
        drain_valid = 1; drain_tag = DBASE; drain_word_index = 12'd0;
        drain_physical_lease = LEASE; drain_job = JOB;
        drain_bank_corr = 32'h1234_0001; drain_claim = CLAIM;
        @(posedge clk);
        checks = checks + 1;
        if (fault !== 1'b1) fail_msg("drain owner no fault");
        @(negedge clk); drain_valid = 0;
        repeat (2) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (diagnostic_code !== 8'd7) fail_msg("drain owner code");
        // ---------- error 9: forced native collision ----------
        cmp_en = 1'b0;   // the forces below target the reference DUT only
        reset_dut();
        claim_good(32'hB009);
        force u_dut.native_collision = 4'b0001;
        @(posedge clk);
        checks = checks + 1;
        if (fault !== 1'b1) fail_msg("collision no fault");
        @(negedge clk); release u_dut.native_collision;
        repeat (2) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (diagnostic_code !== 8'd9) fail_msg("collision code");
        // ---------- error 10: forced invariant ----------
        reset_dut();
        claim_good(32'hB010);
        force u_dut.u_core.issued_q = 12'd3841;
        @(posedge clk);
        @(negedge clk); release u_dut.u_core.issued_q;
        repeat (2) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (fault !== 1'b1) fail_msg("invariant no fault");
        checks = checks + 1;
        if (diagnostic_code !== 8'd10) fail_msg("invariant code");
        // ---------- error 8: drain order after a full fill ----------
        reset_dut();
        for (i = 0; i < 3840; i = i + 1) exp_word[i] = 16'd0;
        claim_good(32'hB008);
        fill_all(1'b0);
        seal_good(32'hB008A, 1'b1, 8'd0);
        drain_word(0, 1'b0, 12'd1);
        repeat (2) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (diagnostic_code !== 8'd8) fail_msg("drain order code");
        // ---------- error 3: RETIRE certificate ----------
        reset_dut();
        for (i = 0; i < 3840; i = i + 1) exp_word[i] = 16'd0;
        claim_good(32'hB011);
        fill_all(1'b1);
        seal_good(32'hB012, 1'b1, 8'd0);
        drain_all();
        retire_cmd(32'hB013, 1'b1, 1'b0, 32'd7679, 1'b0, 8'd3);
        // ---------- GG1 guard freeze ----------
        if (GG == 1) begin
            reset_dut();
            claim_good(32'hB014);
            guard_failed = 1;
            repeat (2) @(posedge clk); @(negedge clk);
            checks = checks + 1;
            if (ctl_ready !== 1'b0 || spike_ready !== 1'b0 || drain_ready !== 1'b0)
                fail_msg("guard F not freezing");
            guard_failed = 0;
            repeat (2) @(posedge clk); @(negedge clk);
            checks = checks + 1;
            if (spike_ready !== 1'b1) fail_msg("guard F no resume");
            guard_kill = 1;
            repeat (2) @(posedge clk); @(negedge clk);
            checks = checks + 1;
            if (ctl_ready !== 1'b0 || spike_ready !== 1'b0 || read_rsp_valid !== 1'b0)
                fail_msg("guard K not gating");
            reset_dut();
        end
        if (errors == 0)
            $display("TB_P10_SPK_EQ: PASS checks=%0d errors=0 (GG=%0d)", checks, GG);
        else
            $display("TB_P10_SPK_EQ: FAIL checks=%0d errors=%0d (GG=%0d)", checks, errors, GG);
        $finish;
    end

    initial begin
        #100000000;
        $display("TB_P10_SPK_EQ: FAIL watchdog");
        $fatal(1);
    end
endmodule
