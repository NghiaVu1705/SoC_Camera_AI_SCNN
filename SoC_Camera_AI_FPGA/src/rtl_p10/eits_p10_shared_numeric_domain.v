// C3 M1B131/M1B133: one shared fixed numeric domain, source-aware prototype.
// One unchanged array (12 SIMD16 MAC PEs + 12 RQ lanes), one guarded transport.
// No automatic MAC->RQ path, numerical stage/FIFO, graph controller or DMA.
// Inputs/certificates are defined binary after initial common synchronous reset.
// The owner command arm snapshot is not a grant. Only actual ACK grants/releases.
// All semantic ownership/publication records freeze at first local/global K.
// Numeric children may progress privately at first K; failed sessions never resume.
// Common reset requires external DMA quarantine and does not erase payload storage.
// Parent must publish RQ context BEFORE quantized MAC work / join admission;
// raw S32 heads need no RQ context. Fresh MAC bias ACK must precede any MAC input.
// Candidate/raw sink capacities and current-cause resolvers must be independent K.
// Component screening is not functional, service, timing or whole-chip signoff.
module eits_p10_shared_numeric_domain #(
    parameter ENABLE_OBS = 1'b1,
    parameter OMIT_REF_BUNDLE = 1'b0,
    parameter CHECK_OWNER_PIPE = 1'b0,
    parameter FOLD_RQ = 1'b0,
    parameter SLIM_ADD_4LANE = 1'b0,
    parameter TRUSTED_BUS = 1'b0
) (
    input wire clk,
    input wire rst_n,
    input wire guard_failed,
    input wire guard_kill,
    input wire mac_ctx_valid,
    output wire mac_ctx_ready,
    input wire [383:0] mac_ctx_bias,
    input wire mac_in_valid,
    output wire mac_in_ready,
    input wire [1535:0] mac_in_activation,
    input wire [1535:0] mac_in_weight,
    input wire mac_in_first,
    input wire mac_in_last,
    input wire [31:0] mac_in_tag,
    output wire mac_out_valid,
    input wire mac_out_ready,
    output wire [383:0] mac_out_acc,
    output wire [11:0] mac_out_error,
    output wire [383:0] mac_out_lane_tag,
    output wire [31:0] mac_out_tag,
    output wire mac_busy,
    output wire mac_coherence_fault,
    output wire candidate_mac_ctx_ready,
    output wire candidate_mac_in_ready,
    output wire candidate_mac_out_valid,
    input wire owner_cmd_valid,
    output wire owner_cmd_ready,
    output wire owner_cmd_ready_nonconv,
    input wire [1:0] owner_cmd_op,
    input wire [1:0] owner_cmd_producer,
    input wire [63:0] owner_cmd_numeric_lease,
    input wire [63:0] owner_cmd_job,
    input wire [31:0] owner_cmd_tag,
    input wire owner_cmd_registry_valid,
    input wire owner_cmd_quiescent,
    input wire [511:0] owner_cmd_reference_bundle,
    input wire [6:0] owner_cmd_reference_available,
    input wire owner_cmd_reference_valid,
    input wire conv_join_drained,
    input wire add_join_drained,
    input wire lif_join_drained,
    input wire ctx_valid,
    output wire ctx_ready,
    output wire ctx_ready_nonconv,
    input wire [1:0] ctx_producer,
    input wire [31:0] ctx_context_tag,
    input wire [31:0] ctx_destination_lease_tag,
    input wire [7:0] ctx_channels,
    input wire [15:0] ctx_plane_elements,
    output wire candidate_ctx_ready,
    input wire rq_upstream_fault,
    output wire owner_valid,
    output wire [1:0] owner_producer,
    output wire [63:0] owner_numeric_lease,
    output wire [63:0] owner_job,
    output wire [31:0] owner_command_tag,
    output wire [511:0] owner_reference_bundle,
    output wire [6:0] owner_reference_available,
    output wire owner_reference_valid,
    output wire published_ctx_valid,
    output wire [1:0] published_ctx_producer,
    output wire [31:0] published_context_tag,
    output wire [31:0] published_destination_lease_tag,
    output wire [7:0] published_channels,
    output wire [15:0] published_plane_elements,
    output wire [2:0] rq_credits_used,
    output wire rq_empty,
    output wire rq_fault,
    output wire rq_coherence_fault,
    output wire rq_diagnostic_valid,
    output wire [7:0] rq_diagnostic_code,
    output wire [31:0] rq_diagnostic_transaction_tag,
    output wire [31:0] rq_diagnostic_context_tag,
    output wire [31:0] rq_diagnostic_source_tag,
    output wire [11:0] rq_diagnostic_lane_error,
    input wire conv_rq_req_valid,
    output wire conv_rq_req_ready,
    output wire conv_rq_candidate_req_ready,
    input wire [1:0] conv_rq_req_kind,
    input wire [31:0] conv_rq_req_transaction_tag,
    input wire [31:0] conv_rq_req_source_tag,
    input wire [11:0] conv_rq_req_lane_mask,
    input wire [15:0] conv_rq_req_pixel_index,
    input wire [7:0] conv_rq_req_channel_base,
    input wire [383:0] conv_rq_req_acc,
    input wire [287:0] conv_rq_req_multiplier,
    input wire [71:0] conv_rq_req_shift,
    input wire [11:0] conv_rq_req_relu,
    input wire [11:0] conv_rq_req_source_error,
    output wire conv_rq_candidate_rsp_valid,
    output wire conv_rq_rsp_valid,
    input wire conv_rq_rsp_ready,
    output wire [189:0] conv_rq_rsp_metadata,
    output wire [383:0] conv_rq_rsp_payload,
    output wire [11:0] conv_rq_rsp_error,
    input wire add_rq_req_valid,
    output wire add_rq_req_ready,
    output wire add_rq_candidate_req_ready,
    input wire [1:0] add_rq_req_kind,
    input wire [31:0] add_rq_req_transaction_tag,
    input wire [31:0] add_rq_req_source_tag,
    input wire [11:0] add_rq_req_lane_mask,
    input wire [15:0] add_rq_req_pixel_index,
    input wire [7:0] add_rq_req_channel_base,
    input wire [383:0] add_rq_req_acc,
    input wire [287:0] add_rq_req_multiplier,
    input wire [71:0] add_rq_req_shift,
    input wire [11:0] add_rq_req_relu,
    input wire [11:0] add_rq_req_source_error,
    output wire add_rq_candidate_rsp_valid,
    output wire add_rq_rsp_valid,
    input wire add_rq_rsp_ready,
    output wire [189:0] add_rq_rsp_metadata,
    output wire [383:0] add_rq_rsp_payload,
    output wire [11:0] add_rq_rsp_error,
    input wire lif_rq_req_valid,
    output wire lif_rq_req_ready,
    output wire lif_rq_candidate_req_ready,
    input wire [1:0] lif_rq_req_kind,
    input wire [31:0] lif_rq_req_transaction_tag,
    input wire [31:0] lif_rq_req_source_tag,
    input wire [11:0] lif_rq_req_lane_mask,
    input wire [15:0] lif_rq_req_pixel_index,
    input wire [7:0] lif_rq_req_channel_base,
    input wire [383:0] lif_rq_req_acc,
    input wire [287:0] lif_rq_req_multiplier,
    input wire [71:0] lif_rq_req_shift,
    input wire [11:0] lif_rq_req_relu,
    input wire [11:0] lif_rq_req_source_error,
    output wire lif_rq_candidate_rsp_valid,
    output wire lif_rq_rsp_valid,
    input wire lif_rq_rsp_ready,
    output wire [189:0] lif_rq_rsp_metadata,
    output wire [383:0] lif_rq_rsp_payload,
    output wire [11:0] lif_rq_rsp_error,
    output wire owner_obs_W,
    output wire owner_obs_O,
    output wire owner_obs_local_sticky,
    output reg [7:0] owner_obs_current_code,
    output reg [1:0] owner_obs_record_origin,
    output reg [4:0] owner_obs_record_available,
    output reg [31:0] owner_obs_transaction_tag,
    output reg [31:0] owner_obs_context_tag,
    output reg [31:0] owner_obs_source_tag,
    output reg [31:0] owner_obs_destination_tag,
    output reg [11:0] owner_obs_lane_error,
    output wire owner_obs_reference_valid,
    output wire [6:0] owner_obs_reference_available,
    output wire [511:0] owner_obs_reference_bundle,
    output wire rq_obs_W,
    output wire rq_obs_O,
    output wire rq_obs_local_sticky,
    output wire [7:0] rq_obs_current_code,
    output wire [1:0] rq_obs_record_origin,
    output wire [4:0] rq_obs_record_available,
    output wire [31:0] rq_obs_transaction_tag,
    output wire [31:0] rq_obs_context_tag,
    output wire [31:0] rq_obs_source_tag,
    output wire [31:0] rq_obs_destination_tag,
    output wire [11:0] rq_obs_lane_error,
    output wire rq_obs_reference_valid,
    output wire [6:0] rq_obs_reference_available,
    output wire [511:0] rq_obs_reference_bundle,
    input wire owner_resolved_reference_valid,
    input wire [6:0] owner_resolved_reference_available,
    input wire [511:0] owner_resolved_reference_bundle,
    input wire rq_resolved_reference_valid,
    input wire [6:0] rq_resolved_reference_available,
    input wire [511:0] rq_resolved_reference_bundle,
    output reg owner_obs_command_record_valid,
    output reg [1:0] owner_obs_command_op,
    output reg [1:0] owner_obs_command_producer,
    output reg [63:0] owner_obs_command_numeric_lease,
    output reg [63:0] owner_obs_command_job,
    output reg [31:0] owner_obs_command_tag,
    output reg owner_obs_command_registry_valid,
    output reg owner_obs_command_quiescent,
    output reg [511:0] owner_obs_command_reference_bundle,
    output reg [6:0] owner_obs_command_reference_available,
    output reg owner_obs_command_reference_valid,
    output wire published_mac_context_valid,
    input wire owner_pipe_w2, owner_pipe_w3
);

    localparam [1:0] CONV=2'd0, ADD=2'd1, LIF=2'd2;
    localparam [1:0] ACQUIRE=2'd0, RELEASE=2'd1;
    reg owner_valid_q, owner_reference_valid_q;
    reg [1:0] owner_producer_q;
    (* syn_preserve = 1 *) reg select_conv_ctl_q,   select_add_ctl_q,   select_lif_ctl_q;
    (* syn_preserve = 1 *) reg select_conv_meta0_q, select_add_meta0_q, select_lif_meta0_q;
    (* syn_preserve = 1 *) reg select_conv_tag0_q,  select_add_tag0_q,  select_lif_tag0_q;
    (* syn_preserve = 1 *) reg select_conv_tag1_q,  select_add_tag1_q,  select_lif_tag1_q;
    (* syn_preserve = 1 *) reg select_conv_shlo_q,  select_add_shlo_q;
    (* syn_preserve = 1 *) reg select_conv_acc0_q,  select_add_acc0_q;
    (* syn_preserve = 1 *) reg select_conv_acc1_q,  select_add_acc1_q;
    (* syn_preserve = 1 *) reg select_conv_mul0_q,  select_add_mul0_q;
    (* syn_preserve = 1 *) reg select_conv_mul1_q,  select_add_mul1_q;
    (* syn_preserve = 1 *) reg       select_lif_shhi_q;
    (* syn_preserve = 1 *) reg [3:0] select_lif_acch_q;
    (* syn_preserve = 1 *) reg [2:0] select_lif_mulh_q;
    reg [63:0] owner_numeric_lease_q, owner_job_q;
    reg [31:0] owner_command_tag_q;
    reg [6:0] owner_reference_available_q;
    reg armed_q;
    reg published_valid_q, fresh_mac_q;
    reg [1:0] published_producer_q;
    reg [31:0] published_context_q, published_destination_q;
    reg [7:0] published_channels_q;
    reg [15:0] published_plane_q;
    reg owner_sticky_q;

    // M67 canonical fields only. These helpers neither resolve a registry nor
    // impose nonzero lease/tag restrictions: zero can be a certified identity.
    function reference_schema_valid;
        input [1:0] producer;
        input [63:0] job;
        input [511:0] bundle;
        input [6:0] available;
        input valid;
        reg family_schema;
        begin
            case (producer)
                CONV: family_schema=(available==7'h57)||(available==7'h77);
                ADD: family_schema=(available==7'h5f)||(available==7'h7f);
                LIF: family_schema=available==7'h77;
                default: family_schema=1'b0;
            endcase
            reference_schema_valid=valid && family_schema
                && (&(~(bundle[511:480] ^ 32'd0)))
                && (&(~(bundle[159:96] ^ job)))
                && (available[0] || (&(~(bundle[95:0] ^ 96'd0))))
                && (available[1] || (&(~(bundle[159:96] ^ 64'd0))))
                && (available[2] || (&(~(bundle[223:160] ^ 64'd0))))
                && (available[3] || (&(~(bundle[287:224] ^ 64'd0))))
                && (available[4] || (&(~(bundle[351:288] ^ 64'd0))))
                && (available[5] || (&(~(bundle[447:352] ^ 96'd0))))
                && (available[6] || (&(~(bundle[479:448] ^ 32'd0))))
                && (!available[5] || (&(~(bundle[447:352] ^ bundle[95:0]))));
        end
    endfunction

    function [511:0] canonical_reference;
        input [511:0] bundle;
        input [6:0] available;
        reg [31:0] unused_reserved_reference;
        begin
            // Reserved input bits are deliberately discarded, never published.
            unused_reserved_reference=bundle[511:480];
            canonical_reference={32'd0,
                available[6] ? bundle[479:448] : 32'd0,
                available[5] ? bundle[447:352] : 96'd0,
                available[4] ? bundle[351:288] : 64'd0,
                available[3] ? bundle[287:224] : 64'd0,
                available[2] ? bundle[223:160] : 64'd0,
                available[1] ? bundle[159:96] : 64'd0,
                available[0] ? bundle[95:0] : 96'd0};
        end
    endfunction

    assign owner_valid=owner_valid_q;
    assign owner_producer=owner_producer_q;
    assign owner_numeric_lease=owner_numeric_lease_q;
    assign owner_job=owner_job_q;
    assign owner_command_tag=owner_command_tag_q;
    assign owner_reference_available=owner_reference_available_q;
    assign owner_reference_valid=owner_reference_valid_q;
    assign published_ctx_valid=published_valid_q;
    assign published_ctx_producer=published_producer_q;
    assign published_context_tag=published_context_q;
    assign published_destination_lease_tag=published_destination_q;
    assign published_channels=published_channels_q;
    assign published_plane_elements=published_plane_q;
    assign published_mac_context_valid=fresh_mac_q;
    assign owner_obs_local_sticky=owner_sticky_q;

    // rst_n is already registered synchronously in owner_valid_q/sticky/select_*_q.
    wire private_run=!owner_sticky_q
        && !rq_obs_local_sticky && !guard_failed;
    wire select_conv=select_conv_ctl_q;
    wire select_add=select_add_ctl_q;
    wire select_lif=select_lif_ctl_q;
    wire selected_join_drained=(select_conv && conv_join_drained)
        || (select_add && add_join_drained) || (select_lif && lif_join_drained);
    wire selected_request_valid=(select_conv && conv_rq_req_valid)
        || (select_add && add_rq_req_valid) || (select_lif && lif_rq_req_valid);
    wire publication_matches=published_valid_q && owner_valid_q
        && (published_producer_q==owner_producer_q);
    wire raw_drain_fast=!mac_busy && (rq_credits_used==3'd0)
        && add_join_drained && lif_join_drained
        && !ctx_valid && !mac_ctx_valid
        && !conv_rq_req_valid && !add_rq_req_valid && !lif_rq_req_valid;
    wire raw_drain_nomac=raw_drain_fast && conv_join_drained;
    wire raw_drain=raw_drain_nomac && !mac_in_valid;
    wire raw_drain_nonconv=(rq_credits_used==3'd0)
        && add_join_drained && lif_join_drained
        && !ctx_valid && !mac_ctx_valid
        && !conv_rq_req_valid && !add_rq_req_valid && !lif_rq_req_valid;

    wire snapshot_match;
    wire snapshot_match_norel;
    wire release_match;
    wire command_intrinsic_bad;
    wire retained_schema_bad;
    wire [682:0] obs_snap_w;
    wire snap_en;
    wire ref_acq_en;

    generate
        if (OMIT_REF_BUNDLE) begin : g_omit_ref
            reg [1:0] snap_op_q;
            wire [137:0] rel138_bits = {owner_cmd_producer, owner_cmd_numeric_lease,
                owner_cmd_job, owner_cmd_reference_available,
                owner_cmd_reference_valid};
            wire [137:0] ret138_bits = {owner_producer_q, owner_numeric_lease_q,
                owner_job_q, owner_reference_available_q,
                owner_reference_valid_q};
            wire family_schema_fast =
                ((owner_cmd_producer == CONV) && ((owner_cmd_reference_available == 7'h57) || (owner_cmd_reference_available == 7'h77))) ||
                ((owner_cmd_producer == ADD)  && ((owner_cmd_reference_available == 7'h5f) || (owner_cmd_reference_available == 7'h7f))) ||
                ((owner_cmd_producer == LIF)  &&  (owner_cmd_reference_available == 7'h77));
            always @(posedge clk) begin
                if (snap_en)
                    snap_op_q <= owner_cmd_op;
            end
            assign snapshot_match_norel = (owner_cmd_op == snap_op_q);
            assign snapshot_match = snapshot_match_norel && (!owner_valid_q || release_match);
            wire [68:0] rel_pair_m;
            wire [17:0] rel_grp4_m;
            wire [4:0]  rel_grp16_m;
            genvar rp_i, rg_i, r16_i;
            for (rp_i = 0; rp_i < 69; rp_i = rp_i + 1) begin : g_rel_p
                assign rel_pair_m[rp_i] = ~(rel138_bits[rp_i*2] ^ ret138_bits[rp_i*2])
                                        & ~(rel138_bits[rp_i*2+1] ^ ret138_bits[rp_i*2+1]);
            end
            wire [71:0] rel_pair_pad = {3'b111, rel_pair_m};
            for (rg_i = 0; rg_i < 18; rg_i = rg_i + 1) begin : g_rel_4
                assign rel_grp4_m[rg_i] = &rel_pair_pad[rg_i*4 +: 4];
            end
            wire [19:0] rel_grp4_pad = {2'b11, rel_grp4_m};
            for (r16_i = 0; r16_i < 5; r16_i = r16_i + 1) begin : g_rel_16
                assign rel_grp16_m[r16_i] = &rel_grp4_pad[r16_i*4 +: 4];
            end
            assign release_match = (&rel_grp16_m[3:0]) & rel_grp16_m[4];
            assign command_intrinsic_bad = (owner_cmd_op > RELEASE) || !(owner_cmd_reference_valid && family_schema_fast);
            assign retained_schema_bad   = 1'b0;
            assign owner_reference_bundle = 512'd0;
            assign obs_snap_w = 683'd0;
            /* verilator lint_off UNUSEDSIGNAL */
            wire [511:0] unused_cmd_ref_bundle = owner_cmd_reference_bundle;
            wire         unused_ref_acq_en     = ref_acq_en;
            /* verilator lint_on UNUSEDSIGNAL */
        end else begin : g_full_ref
            reg [682:0] command_snapshot_q;
            reg [511:0] owner_reference_bundle_q;
            wire [682:0] command_bits = {owner_cmd_op, owner_cmd_producer,
                owner_cmd_numeric_lease, owner_cmd_job, owner_cmd_tag,
                owner_cmd_reference_bundle, owner_cmd_reference_available};
            // RELEASE identity excludes its new command TX, but its arm snapshot
            // includes that TX. Every identity bit participates in the kept tree.
            wire [649:0] release_bits = {owner_cmd_producer, owner_cmd_numeric_lease,
                owner_cmd_job, owner_cmd_reference_bundle,
                owner_cmd_reference_available, owner_cmd_reference_valid};
            wire [649:0] retained_bits = {owner_producer_q, owner_numeric_lease_q,
                owner_job_q, owner_reference_bundle_q,
                owner_reference_available_q, owner_reference_valid_q};
            always @(posedge clk) begin
                if (snap_en)
                    command_snapshot_q <= command_bits;
                if (ref_acq_en)
                    owner_reference_bundle_q <= owner_cmd_reference_bundle;
            end
            assign snapshot_match = &(~(command_bits ^ command_snapshot_q));
            assign snapshot_match_norel = snapshot_match;
            assign release_match  = &(~(release_bits ^ retained_bits));
            assign command_intrinsic_bad = (owner_cmd_op > RELEASE)
                || !reference_schema_valid(owner_cmd_producer, owner_cmd_job,
                    owner_cmd_reference_bundle, owner_cmd_reference_available,
                    owner_cmd_reference_valid);
            assign retained_schema_bad = owner_valid_q
                && !reference_schema_valid(owner_producer_q, owner_job_q,
                    owner_reference_bundle_q, owner_reference_available_q,
                    owner_reference_valid_q);
            assign owner_reference_bundle = owner_reference_bundle_q;
            assign obs_snap_w = command_snapshot_q;
        end
    endgenerate
    // With no pipeline these parameters disconnect the optional ports.
    wire pipe_release_bad = CHECK_OWNER_PIPE && owner_pipe_w2;
    wire pipe_hold_bad = CHECK_OWNER_PIPE && owner_pipe_w3;
    wire command_state_bad_core_norel = ((owner_cmd_op==ACQUIRE) && owner_valid_q)
        || ((owner_cmd_op==RELEASE) && !owner_valid_q);
    wire command_state_bad_core=pipe_release_bad || ((owner_cmd_op==ACQUIRE) && owner_valid_q)
        || ((owner_cmd_op==RELEASE) && (!owner_valid_q || !release_match));
    wire command_state_bad_norel = command_state_bad_core_norel
        || ((owner_cmd_op==RELEASE) && !armed_q && !raw_drain);
    wire command_state_bad=command_state_bad_core
        || ((owner_cmd_op==RELEASE) && !armed_q && !raw_drain);
    wire command_state_bad_fast=command_state_bad_core
        || ((owner_cmd_op==RELEASE) && !armed_q && !raw_drain_fast);
    wire command_state_bad_nonconv=command_state_bad_core
        || ((owner_cmd_op==RELEASE) && !armed_q && !raw_drain_nonconv);
    wire held_cmd_core_bad_norel = armed_q && (!owner_cmd_valid || !snapshot_match_norel
        || !owner_cmd_registry_valid || !owner_cmd_quiescent
        || !owner_cmd_reference_valid);
    wire held_cmd_core_bad=pipe_hold_bad || (armed_q && (!owner_cmd_valid || !snapshot_match
        || !owner_cmd_registry_valid || !owner_cmd_quiescent
        || !owner_cmd_reference_valid));
    wire held_command_bad=held_cmd_core_bad || (armed_q && !raw_drain);
    wire held_command_bad_fast=held_cmd_core_bad || (armed_q && !raw_drain_fast);
    wire w3_nonconv=private_run && held_cmd_core_bad;
    wire rq_publication_bad=published_valid_q && (!owner_valid_q
        || (published_producer_q!=owner_producer_q));
    wire mac_publication_bad=fresh_mac_q && !select_conv;
    wire wrong_mac_context=mac_ctx_valid && !select_conv;
    wire wrong_mac_input=mac_in_valid && (!select_conv || !fresh_mac_q);
    wire w1=private_run && owner_cmd_valid && command_intrinsic_bad;
    wire w2=private_run && owner_cmd_valid && command_state_bad;
    wire w3=private_run && held_command_bad;
    wire w4=private_run && ((conv_rq_req_valid && !select_conv)
        || (add_rq_req_valid && !select_add) || (lif_rq_req_valid && !select_lif));
    wire w5=private_run && ctx_valid && (!owner_valid_q
        || (ctx_producer!=owner_producer_q));
    wire w6=private_run && (wrong_mac_context || wrong_mac_input);
    wire w7=private_run && selected_request_valid && !publication_matches;
    wire w8=private_run && (retained_schema_bad
        || rq_publication_bad || mac_publication_bad);

    wire raw_mac_ctx_ready, raw_mac_in_ready, raw_mac_out_valid;
    wire raw_candidate_ctx_ready, raw_candidate_req_ready, raw_candidate_rsp_valid;
    wire [189:0] raw_rsp_metadata;
    wire [383:0] raw_rsp_payload;
    wire [11:0] raw_rsp_error;
    wire raw_head_kind_matches=(select_conv && (raw_rsp_metadata[129:128]==2'd0))
        || (select_add && ((raw_rsp_metadata[129:128]==2'd1)
            || (raw_rsp_metadata[129:128]==2'd2)))
        || (select_lif && (raw_rsp_metadata[129:128]==2'd3));
    // Serial context ACK requires raw credits0 + actual join drain. Thus an
    // old healthy head cannot survive publication replacement. This observation
    // NEVER selects response owner, modifies raw pop or supplies capacity.
    wire o8_fields_bad = OMIT_REF_BUNDLE ? 1'b0 : (
           !(&(~(raw_rsp_metadata[63:32] ^ published_context_q)))
        || !(&(~(raw_rsp_metadata[95:64] ^ published_destination_q)))
        || (raw_rsp_metadata[189:182] != published_channels_q)
        || !(&(~(raw_rsp_metadata[181:166] ^ published_plane_q))));
    wire o8=private_run && raw_candidate_rsp_valid
        && (!owner_valid_q || !publication_matches || !raw_head_kind_matches || o8_fields_bad);
    wire o9=private_run && mac_coherence_fault;
    wire o10=private_run && raw_mac_out_valid && (|mac_out_error);
    assign owner_obs_W=w1||w2||w3||w4||w5||w6||w7||w8;
    assign owner_obs_O=o8||o9||o10;

    // Current causes terminate semantic work, but do not fan back into child
    // valid/capacity/validator/current-owner selection. Registered F/stickies
    // stop private work on later cycles. No current resolver is a cause input.
    // Factor combinational mac_in_valid (from u_tc -> u_hub), rq_obs (from u_rq_transport),
    // and owner_obs_O (o8/o9/o10 including mac_coherence_fault) to the root of effective_kill
    // so none of them enters deep inside effective_kill_nomac or tangles with effective_kill_nonconv.
    // Share the heavy command/owner comparator tree (w1, w2_core, w3_nonconv, w4_nonconv,
    // w5, w7, w8) between effective_kill_nomac and effective_kill_nonconv while preserving
    // the exact conv vs nonconv kill isolation at the root.
    wire w2_core_norel = private_run && owner_cmd_valid && command_state_bad_core_norel;
    wire w3_nonconv_norel = private_run && held_cmd_core_bad_norel;
    wire rel_bad_kill = (private_run && pipe_hold_bad) || (private_run && !release_match
        && ((owner_cmd_valid && (owner_cmd_op == RELEASE))
            || (OMIT_REF_BUNDLE && armed_q && owner_valid_q)));
    wire rel_bad_kill_k = rel_bad_kill;
    wire nd_late_ok_k = !(rq_fault || rel_bad_kill_k);
    wire w4_nonconv = private_run && ((add_rq_req_valid && !select_add)
        || (lif_rq_req_valid && !select_lif));
    wire nd_kill_shared_norel = guard_failed || guard_kill
        || owner_sticky_q || rq_obs_local_sticky
        || w1 || w2_core_norel || w3_nonconv_norel || w4_nonconv || w5
        || (private_run && wrong_mac_context) || w7 || w8;
    wire effective_kill_nomac_fast = nd_kill_shared_norel
        || (private_run && owner_cmd_valid && (owner_cmd_op==RELEASE) && !armed_q && !raw_drain_fast)
        || (private_run && armed_q && !raw_drain_fast)
        || (private_run && conv_rq_req_valid && !select_conv);
    wire mac_in_kill_cond = private_run
        && (!select_conv || !fresh_mac_q || armed_q
            || (owner_cmd_valid && (owner_cmd_op==RELEASE)));
    wire drain_kill_cond = private_run
        && (armed_q || (owner_cmd_valid && (owner_cmd_op==RELEASE)));
    wire conv_nocdrain_base_ok_k = !(effective_kill_nomac_fast || owner_obs_O);
    wire mac_in_kill_cond_k        = mac_in_kill_cond;
    wire drain_kill_cond_k         = drain_kill_cond;
    wire ctx_mac_kill_cond_k       = select_conv && mac_in_kill_cond_k;
    wire mac_in_kill = TRUSTED_BUS ? 1'b0 : (mac_in_valid && mac_in_kill_cond_k);
    wire conv_drain_kill = TRUSTED_BUS ? 1'b0 : (!conv_join_drained && drain_kill_cond_k);
    wire conv_late_term_ok_k = TRUSTED_BUS ? 1'b1
        : ((!mac_in_valid || !mac_in_kill_cond_k)
        && (conv_join_drained || !drain_kill_cond_k));
    wire conv_fast_ok_k = conv_nocdrain_base_ok_k && conv_late_term_ok_k;
    wire effective_kill_nocdrain_fast = effective_kill_nomac_fast || owner_obs_O || mac_in_kill;
    wire effective_kill_fast = effective_kill_nocdrain_fast || conv_drain_kill;
    wire effective_kill_nocdrain = effective_kill_nocdrain_fast || !nd_late_ok_k;
    wire effective_kill = effective_kill_fast || !nd_late_ok_k;
    // Decouple combinational wrong_mac_input / mac_busy / mac_in_valid / CONV-MAC O/W (CONV path)
    // from ADD/LIF handshakes; w2/w3/w4/w6/o9/o10 still raise obs_W/O, owner_sticky_q, and next-cycle guard_any_q.
    wire effective_kill_nonconv_fast = nd_kill_shared_norel
        || (private_run && owner_cmd_valid && (owner_cmd_op==RELEASE) && !armed_q && !raw_drain_nonconv)
        || o8;
    wire effective_kill_nonconv = effective_kill_nonconv_fast || !nd_late_ok_k;
    wire nonconv_owner_kill_fast = (owner_valid_q ? !select_conv : (owner_cmd_producer!=CONV))
        ? effective_kill_nonconv_fast : effective_kill_fast;
    wire nonconv_owner_kill = nonconv_owner_kill_fast || !nd_late_ok_k;
    wire registered_stop=guard_failed || owner_sticky_q;
    wire candidate_owner_ready=private_run && armed_q;
    wire owner_ack_fast = owner_cmd_valid && candidate_owner_ready && !nonconv_owner_kill_fast;
    wire arm_command_fast = private_run && !effective_kill_fast && !armed_q
        && owner_cmd_valid && !command_intrinsic_bad && !command_state_bad_norel
        && owner_cmd_registry_valid && owner_cmd_quiescent && raw_drain;
    wire owner_is_nonconv_k = owner_valid_q ? !select_conv : (owner_cmd_producer!=CONV);
    wire owner_nonconv_ok_k = candidate_owner_ready && owner_is_nonconv_k && !effective_kill_nonconv_fast;
    wire owner_conv_base_k  = candidate_owner_ready && !owner_is_nonconv_k && conv_nocdrain_base_ok_k;
    wire owner_cmd_ready_pre_k = owner_nonconv_ok_k
        || (owner_conv_base_k && conv_late_term_ok_k);
    wire owner_ack = owner_ack_fast && nd_late_ok_k;
    wire arm_command = arm_command_fast && nd_late_ok_k;
    assign owner_cmd_ready=owner_cmd_ready_pre_k && nd_late_ok_k;
    assign owner_cmd_ready_nonconv=candidate_owner_ready && !effective_kill_nonconv_fast && nd_late_ok_k;

    assign candidate_mac_ctx_ready=private_run && select_conv && raw_mac_ctx_ready;
    (* syn_keep = 1 *) wire cand_mac_in_rdy_k = private_run && select_conv
        && fresh_mac_q && raw_mac_in_ready;
    assign candidate_mac_in_ready=cand_mac_in_rdy_k;
    assign candidate_mac_out_valid=private_run && select_conv && raw_mac_out_valid;
    wire mac_ctx_ready_pre_k = candidate_mac_ctx_ready && conv_fast_ok_k;
    wire mac_in_ready_pre_k  = candidate_mac_in_ready  && conv_fast_ok_k;
    wire mac_out_valid_pre_k = candidate_mac_out_valid && conv_fast_ok_k;
    // Under TRUSTED_BUS=1, data-plane handshakes gate directly on registered private_run
    // (breaking the cross-die u_tc -> u_fold -> rq_fault/owner_obs_O -> mac_in_ready -> u_tc
    // combinational round-trip); all W/O/rq_fault detectors still latch terminal sticky faults.
    assign mac_ctx_ready=TRUSTED_BUS ? candidate_mac_ctx_ready : (mac_ctx_ready_pre_k && nd_late_ok_k);
    assign mac_in_ready=TRUSTED_BUS  ? candidate_mac_in_ready  : (mac_in_ready_pre_k && nd_late_ok_k);
    assign mac_out_valid=TRUSTED_BUS ? candidate_mac_out_valid : (mac_out_valid_pre_k && nd_late_ok_k);
    wire mac_context_ack=mac_ctx_valid && mac_ctx_ready;
    wire context_ack=ctx_valid && ctx_ready;
    wire context_owner_matches=owner_valid_q && (ctx_producer==owner_producer_q);
    assign candidate_ctx_ready=private_run && context_owner_matches
        && raw_candidate_ctx_ready;
    wire ctx_ready_nomac_k = candidate_ctx_ready
        && (select_conv ? conv_nocdrain_base_ok_k : !effective_kill_nonconv_fast);
    wire ctx_ready_pre_k = ctx_ready_nomac_k && !(ctx_mac_kill_cond_k && mac_in_valid);
    assign ctx_ready=ctx_ready_pre_k && nd_late_ok_k;
    assign ctx_ready_nonconv=candidate_ctx_ready && !effective_kill_nonconv_fast && nd_late_ok_k;
    wire nonconv_join_drained_k = (select_add && add_join_drained) || (select_lif && lif_join_drained);
    wire sel_join_drained_k = (select_conv && conv_join_drained) || nonconv_join_drained_k;
    wire serial_idle_nojoin_k = (rq_credits_used==3'd0)
        && !mac_ctx_valid && !owner_cmd_valid && !armed_q
        && (!select_conv || !mac_busy);
    wire serial_context_idle_shim_k = serial_idle_nojoin_k
        && ((select_conv && conv_join_drained) || nonconv_join_drained_k);
    wire serial_context_idle_nomac=!mac_busy && (rq_credits_used==3'd0)
        && selected_join_drained && !mac_ctx_valid
        && !owner_cmd_valid && !armed_q;
    wire serial_context_idle=serial_context_idle_nomac && !mac_in_valid;
    wire serial_context_idle_nonconv=(rq_credits_used==3'd0)
        && (select_add ? add_join_drained : lif_join_drained) && !mac_ctx_valid
        && !owner_cmd_valid && !armed_q;
    wire serial_context_idle_shim=serial_context_idle_shim_k;

    // Original raw RQ head is broadcast. Only registered owner selects validity
    // and raw sink capacity. Neither head validation nor public ACK is capacity.
    wire selected_rsp_ready=(select_conv && conv_rq_rsp_ready)
        || (select_add && add_rq_rsp_ready) || (select_lif && lif_rq_rsp_ready);
    assign conv_rq_candidate_req_ready=private_run && select_conv
        && publication_matches && raw_candidate_req_ready;
    wire conv_rq_req_ready_pre_k = conv_rq_candidate_req_ready && conv_fast_ok_k;
    wire conv_rq_rsp_valid_pre_k = conv_rq_candidate_rsp_valid && conv_fast_ok_k;
    assign conv_rq_req_ready=TRUSTED_BUS ? conv_rq_candidate_req_ready : (conv_rq_req_ready_pre_k && nd_late_ok_k);
    assign conv_rq_candidate_rsp_valid=select_conv && raw_candidate_rsp_valid;
    assign conv_rq_rsp_valid=TRUSTED_BUS ? (private_run && conv_rq_candidate_rsp_valid) : (conv_rq_rsp_valid_pre_k && nd_late_ok_k);
    assign conv_rq_rsp_metadata=raw_rsp_metadata;
    assign conv_rq_rsp_payload=raw_rsp_payload;
    assign conv_rq_rsp_error=raw_rsp_error;
    assign add_rq_candidate_req_ready=private_run && select_add
        && publication_matches && raw_candidate_req_ready;
    assign add_rq_req_ready=TRUSTED_BUS ? add_rq_candidate_req_ready : (add_rq_candidate_req_ready && !effective_kill_nonconv_fast && nd_late_ok_k);
    assign add_rq_candidate_rsp_valid=select_add && raw_candidate_rsp_valid;
    assign add_rq_rsp_valid=TRUSTED_BUS ? (private_run && add_rq_candidate_rsp_valid) : (add_rq_candidate_rsp_valid && !effective_kill_nonconv_fast && nd_late_ok_k);
    assign add_rq_rsp_metadata=raw_rsp_metadata;
    assign add_rq_rsp_payload=raw_rsp_payload;
    assign add_rq_rsp_error=raw_rsp_error;
    assign lif_rq_candidate_req_ready=private_run && select_lif
        && publication_matches && raw_candidate_req_ready;
    assign lif_rq_req_ready=TRUSTED_BUS ? lif_rq_candidate_req_ready : (lif_rq_candidate_req_ready && !effective_kill_nonconv_fast && nd_late_ok_k);
    assign lif_rq_candidate_rsp_valid=select_lif && raw_candidate_rsp_valid;
    assign lif_rq_rsp_valid=TRUSTED_BUS ? (private_run && lif_rq_candidate_rsp_valid) : (lif_rq_candidate_rsp_valid && !effective_kill_nonconv_fast && nd_late_ok_k);
    assign lif_rq_rsp_metadata=raw_rsp_metadata;
    assign lif_rq_rsp_payload=raw_rsp_payload;
    assign lif_rq_rsp_error=raw_rsp_error;
    wire [1:0] selected_req_kind=select_conv_meta0_q ? conv_rq_req_kind
        : select_add_meta0_q ? add_rq_req_kind : select_lif_meta0_q ? lif_rq_req_kind : 2'd0;
    wire [31:0] selected_req_transaction_tag=
          ({32{select_conv_tag0_q}} & conv_rq_req_transaction_tag)
        | ({32{select_add_tag0_q}} & add_rq_req_transaction_tag)
        | ({32{select_lif_tag0_q}} & lif_rq_req_transaction_tag);
    wire [31:0] selected_req_source_tag=select_conv_tag1_q ? conv_rq_req_source_tag
        : select_add_tag1_q ? add_rq_req_source_tag : select_lif_tag1_q ? lif_rq_req_source_tag : 32'd0;
    wire [11:0] selected_req_lane_mask=select_conv_meta0_q ? conv_rq_req_lane_mask
        : select_add_meta0_q ? add_rq_req_lane_mask : select_lif_meta0_q ? lif_rq_req_lane_mask : 12'd0;
    wire [15:0] selected_req_pixel_index=select_conv_meta0_q ? conv_rq_req_pixel_index
        : select_add_meta0_q ? add_rq_req_pixel_index : select_lif_meta0_q ? lif_rq_req_pixel_index : 16'd0;
    wire [7:0] selected_req_channel_base=select_conv_meta0_q ? conv_rq_req_channel_base
        : select_add_meta0_q ? add_rq_req_channel_base : select_lif_meta0_q ? lif_rq_req_channel_base : 8'd0;
    wire [383:0] selected_req_acc;
    wire [287:0] selected_req_multiplier;
    wire [71:0]  selected_req_shift;
    wire [11:0]  selected_req_relu;
    generate
        if (OMIT_REF_BUNDLE && SLIM_ADD_4LANE) begin : g_slim_req_mux_add4
            // P10 4-lane ADD only drives lanes 0..3 ([127:0] acc, [95:0] mult, [23:0] shift),
            // and both ADD and LIF pass sign-extended 8-bit inputs (bits [31:8] == {24{bit[7]}}).
            // Pre-muxing the 4-bit nonconv sign on lanes 0..3 reduces 96 upper acc bits from 3:1 to 2:1.
            wire [3:0] nc_sign_lo_w;
            assign nc_sign_lo_w[0] = select_add_acc0_q ? add_rq_req_acc[7]   : lif_rq_req_acc[7];
            assign nc_sign_lo_w[1] = select_add_acc0_q ? add_rq_req_acc[39]  : lif_rq_req_acc[39];
            assign nc_sign_lo_w[2] = select_add_acc1_q ? add_rq_req_acc[71]  : lif_rq_req_acc[71];
            assign nc_sign_lo_w[3] = select_add_acc1_q ? add_rq_req_acc[103] : lif_rq_req_acc[103];
            assign selected_req_acc[7:0]     = select_conv_acc0_q ? conv_rq_req_acc[7:0]
                : select_add_acc0_q ? add_rq_req_acc[7:0]   : lif_rq_req_acc[7:0];
            assign selected_req_acc[31:8]    = select_conv_acc0_q ? conv_rq_req_acc[31:8]   : {24{nc_sign_lo_w[0]}};
            assign selected_req_acc[39:32]   = select_conv_acc0_q ? conv_rq_req_acc[39:32]
                : select_add_acc0_q ? add_rq_req_acc[39:32] : lif_rq_req_acc[39:32];
            assign selected_req_acc[63:40]   = select_conv_acc0_q ? conv_rq_req_acc[63:40]  : {24{nc_sign_lo_w[1]}};
            assign selected_req_acc[71:64]   = select_conv_acc1_q ? conv_rq_req_acc[71:64]
                : select_add_acc1_q ? add_rq_req_acc[71:64] : lif_rq_req_acc[71:64];
            assign selected_req_acc[95:72]   = select_conv_acc1_q ? conv_rq_req_acc[95:72]  : {24{nc_sign_lo_w[2]}};
            assign selected_req_acc[103:96]  = select_conv_acc1_q ? conv_rq_req_acc[103:96]
                : select_add_acc1_q ? add_rq_req_acc[103:96] : lif_rq_req_acc[103:96];
            assign selected_req_acc[127:104] = select_conv_acc1_q ? conv_rq_req_acc[127:104] : {24{nc_sign_lo_w[3]}};
            assign selected_req_acc[135:128] = select_lif_acch_q[0] ? lif_rq_req_acc[135:128] : conv_rq_req_acc[135:128];
            assign selected_req_acc[159:136] = select_lif_acch_q[0] ? {24{lif_rq_req_acc[135]}} : conv_rq_req_acc[159:136];
            assign selected_req_acc[167:160] = select_lif_acch_q[0] ? lif_rq_req_acc[167:160] : conv_rq_req_acc[167:160];
            assign selected_req_acc[191:168] = select_lif_acch_q[0] ? {24{lif_rq_req_acc[167]}} : conv_rq_req_acc[191:168];
            assign selected_req_acc[199:192] = select_lif_acch_q[1] ? lif_rq_req_acc[199:192] : conv_rq_req_acc[199:192];
            assign selected_req_acc[223:200] = select_lif_acch_q[1] ? {24{lif_rq_req_acc[199]}} : conv_rq_req_acc[223:200];
            assign selected_req_acc[231:224] = select_lif_acch_q[1] ? lif_rq_req_acc[231:224] : conv_rq_req_acc[231:224];
            assign selected_req_acc[255:232] = select_lif_acch_q[1] ? {24{lif_rq_req_acc[231]}} : conv_rq_req_acc[255:232];
            assign selected_req_acc[263:256] = select_lif_acch_q[2] ? lif_rq_req_acc[263:256] : conv_rq_req_acc[263:256];
            assign selected_req_acc[287:264] = select_lif_acch_q[2] ? {24{lif_rq_req_acc[263]}} : conv_rq_req_acc[287:264];
            assign selected_req_acc[295:288] = select_lif_acch_q[2] ? lif_rq_req_acc[295:288] : conv_rq_req_acc[295:288];
            assign selected_req_acc[319:296] = select_lif_acch_q[2] ? {24{lif_rq_req_acc[295]}} : conv_rq_req_acc[319:296];
            assign selected_req_acc[327:320] = select_lif_acch_q[3] ? lif_rq_req_acc[327:320] : conv_rq_req_acc[327:320];
            assign selected_req_acc[351:328] = select_lif_acch_q[3] ? {24{lif_rq_req_acc[327]}} : conv_rq_req_acc[351:328];
            assign selected_req_acc[359:352] = select_lif_acch_q[3] ? lif_rq_req_acc[359:352] : conv_rq_req_acc[359:352];
            assign selected_req_acc[383:360] = select_lif_acch_q[3] ? {24{lif_rq_req_acc[359]}} : conv_rq_req_acc[383:360];
            assign selected_req_multiplier[47:0]   = select_conv_mul0_q ? conv_rq_req_multiplier[47:0]
                : select_add_mul0_q ? add_rq_req_multiplier[47:0] : lif_rq_req_multiplier[47:0];
            assign selected_req_multiplier[95:48]  = select_conv_mul1_q ? conv_rq_req_multiplier[95:48]
                : select_add_mul1_q ? add_rq_req_multiplier[95:48] : lif_rq_req_multiplier[95:48];
            assign selected_req_multiplier[159:96]  = select_lif_mulh_q[0] ? lif_rq_req_multiplier[159:96]  : conv_rq_req_multiplier[159:96];
            assign selected_req_multiplier[223:160] = select_lif_mulh_q[1] ? lif_rq_req_multiplier[223:160] : conv_rq_req_multiplier[223:160];
            assign selected_req_multiplier[287:224] = select_lif_mulh_q[2] ? lif_rq_req_multiplier[287:224] : conv_rq_req_multiplier[287:224];
            assign selected_req_shift[23:0]  = select_conv_shlo_q ? conv_rq_req_shift[23:0]
                : select_add_shlo_q ? add_rq_req_shift[23:0] : lif_rq_req_shift[23:0];
            assign selected_req_shift[71:24] = select_lif_shhi_q ? lif_rq_req_shift[71:24] : conv_rq_req_shift[71:24];
            assign selected_req_relu = select_conv_shlo_q ? conv_rq_req_relu : 12'd0;
            /* verilator lint_off UNUSEDSIGNAL */
            wire [11:0]  unused_nonconv_relu = add_rq_req_relu | lif_rq_req_relu;
            wire         unused_add_hi_lanes = |{add_rq_req_acc, lif_rq_req_acc, add_rq_req_multiplier[287:96], add_rq_req_shift[71:24]};
            /* verilator lint_on UNUSEDSIGNAL */
        end else if (OMIT_REF_BUNDLE) begin : g_slim_req_mux
            // P10 ADD uses lanes 0..11 and forces relu=0; LIF also forces relu=0.
            assign selected_req_acc[63:0]    = select_conv_acc0_q ? conv_rq_req_acc[63:0]
                : select_add_acc0_q ? add_rq_req_acc[63:0] : lif_rq_req_acc[63:0];
            assign selected_req_acc[127:64]  = select_conv_acc1_q ? conv_rq_req_acc[127:64]
                : select_add_acc1_q ? add_rq_req_acc[127:64] : lif_rq_req_acc[127:64];
            assign selected_req_acc[191:128] = select_add_acc0_q ? add_rq_req_acc[191:128] : select_lif_acch_q[0] ? lif_rq_req_acc[191:128]
                : conv_rq_req_acc[191:128];
            assign selected_req_acc[255:192] = select_add_acc1_q ? add_rq_req_acc[255:192] : select_lif_acch_q[1] ? lif_rq_req_acc[255:192]
                : conv_rq_req_acc[255:192];
            assign selected_req_acc[319:256] = select_add_acc0_q ? add_rq_req_acc[319:256] : select_lif_acch_q[2] ? lif_rq_req_acc[319:256]
                : conv_rq_req_acc[319:256];
            assign selected_req_acc[383:320] = select_add_acc1_q ? add_rq_req_acc[383:320] : select_lif_acch_q[3] ? lif_rq_req_acc[383:320]
                : conv_rq_req_acc[383:320];
            assign selected_req_multiplier[47:0]   = select_conv_mul0_q ? conv_rq_req_multiplier[47:0]
                : select_add_mul0_q ? add_rq_req_multiplier[47:0] : lif_rq_req_multiplier[47:0];
            assign selected_req_multiplier[95:48]  = select_conv_mul1_q ? conv_rq_req_multiplier[95:48]
                : select_add_mul1_q ? add_rq_req_multiplier[95:48] : lif_rq_req_multiplier[95:48];
            assign selected_req_multiplier[159:96]  = select_add_mul0_q ? add_rq_req_multiplier[159:96] : select_lif_mulh_q[0] ? lif_rq_req_multiplier[159:96]
                : conv_rq_req_multiplier[159:96];
            assign selected_req_multiplier[223:160] = select_add_mul1_q ? add_rq_req_multiplier[223:160] : select_lif_mulh_q[1] ? lif_rq_req_multiplier[223:160]
                : conv_rq_req_multiplier[223:160];
            assign selected_req_multiplier[287:224] = select_add_mul1_q ? add_rq_req_multiplier[287:224] : select_lif_mulh_q[2] ? lif_rq_req_multiplier[287:224]
                : conv_rq_req_multiplier[287:224];
            assign selected_req_shift[23:0]  = select_conv_shlo_q ? conv_rq_req_shift[23:0]
                : select_add_shlo_q ? add_rq_req_shift[23:0] : lif_rq_req_shift[23:0];
            assign selected_req_shift[71:24] = select_add_shlo_q ? add_rq_req_shift[71:24] : select_lif_shhi_q ? lif_rq_req_shift[71:24]
                : conv_rq_req_shift[71:24];
            assign selected_req_relu = select_conv_shlo_q ? conv_rq_req_relu : 12'd0;
            /* verilator lint_off UNUSEDSIGNAL */
            wire [11:0]  unused_nonconv_relu = add_rq_req_relu | lif_rq_req_relu;
            /* verilator lint_on UNUSEDSIGNAL */
        end else begin : g_full_req_mux
            assign selected_req_acc[63:0]    = select_conv_acc0_q ? conv_rq_req_acc[63:0]
                : select_add_acc0_q ? add_rq_req_acc[63:0] : select_lif_ctl_q ? lif_rq_req_acc[63:0] : 64'd0;
            assign selected_req_acc[127:64]  = select_conv_acc1_q ? conv_rq_req_acc[127:64]
                : select_add_acc1_q ? add_rq_req_acc[127:64] : select_lif_ctl_q ? lif_rq_req_acc[127:64] : 64'd0;
            assign selected_req_acc[191:128] = select_conv ? conv_rq_req_acc[191:128]
                : select_add ? add_rq_req_acc[191:128] : select_lif_acch_q[0] ? lif_rq_req_acc[191:128] : 64'd0;
            assign selected_req_acc[255:192] = select_conv ? conv_rq_req_acc[255:192]
                : select_add ? add_rq_req_acc[255:192] : select_lif_acch_q[1] ? lif_rq_req_acc[255:192] : 64'd0;
            assign selected_req_acc[319:256] = select_conv ? conv_rq_req_acc[319:256]
                : select_add ? add_rq_req_acc[319:256] : select_lif_acch_q[2] ? lif_rq_req_acc[319:256] : 64'd0;
            assign selected_req_acc[383:320] = select_conv ? conv_rq_req_acc[383:320]
                : select_add ? add_rq_req_acc[383:320] : select_lif_acch_q[3] ? lif_rq_req_acc[383:320] : 64'd0;
            assign selected_req_multiplier[47:0]   = select_conv_mul0_q ? conv_rq_req_multiplier[47:0]
                : select_add_mul0_q ? add_rq_req_multiplier[47:0] : select_lif_ctl_q ? lif_rq_req_multiplier[47:0] : 48'd0;
            assign selected_req_multiplier[95:48]  = select_conv_mul1_q ? conv_rq_req_multiplier[95:48]
                : select_add_mul1_q ? add_rq_req_multiplier[95:48] : select_lif_ctl_q ? lif_rq_req_multiplier[95:48] : 48'd0;
            assign selected_req_multiplier[159:96]  = select_conv ? conv_rq_req_multiplier[159:96]
                : select_add ? add_rq_req_multiplier[159:96] : select_lif_mulh_q[0] ? lif_rq_req_multiplier[159:96] : 64'd0;
            assign selected_req_multiplier[223:160] = select_conv ? conv_rq_req_multiplier[223:160]
                : select_add ? add_rq_req_multiplier[223:160] : select_lif_mulh_q[1] ? lif_rq_req_multiplier[223:160] : 64'd0;
            assign selected_req_multiplier[287:224] = select_conv ? conv_rq_req_multiplier[287:224]
                : select_add ? add_rq_req_multiplier[287:224] : select_lif_mulh_q[2] ? lif_rq_req_multiplier[287:224] : 64'd0;
            assign selected_req_shift[23:0]  = select_conv_shlo_q ? conv_rq_req_shift[23:0]
                : select_add_shlo_q ? add_rq_req_shift[23:0] : select_lif_ctl_q ? lif_rq_req_shift[23:0] : 24'd0;
            assign selected_req_shift[71:24] = select_conv ? conv_rq_req_shift[71:24]
                : select_add ? add_rq_req_shift[71:24] : select_lif_shhi_q ? lif_rq_req_shift[71:24] : 48'd0;
            assign selected_req_relu=select_conv ? conv_rq_req_relu
                : select_add ? add_rq_req_relu : select_lif ? lif_rq_req_relu : 12'd0;
        end
    endgenerate
    wire [11:0] selected_req_source_error=select_conv_meta0_q ? conv_rq_req_source_error
        : select_add_meta0_q ? add_rq_req_source_error : select_lif_meta0_q ? lif_rq_req_source_error : 12'd0;

    wire rq_in_valid, rq_in_ready, rq_out_valid, rq_out_ready, rq_vector_due;
    wire [383:0] rq_in_acc, rq_out_scaled32, rq_out_lane_tag;
    wire [287:0] rq_in_multiplier;
    wire [71:0] rq_in_shift;
    wire [11:0] rq_in_relu, rq_out_error, rq_out_scaled32_error;
    wire [95:0] rq_out_value;
    wire [31:0] rq_in_tag, rq_out_tag;
    wire unused_shim_ctx_ready, unused_shim_req_ready, unused_shim_rsp_valid;
    wire unused_candidate_fifo_pop, unused_candidate_fifo_space;
    wire unused_candidate_stage4_valid;
    wire [189:0] unused_candidate_stage4_metadata;

    eits_p10_compute_array #(.FOLD_RQ(FOLD_RQ), .TRUSTED_NOCTX_READY(TRUSTED_BUS)) u_array (
        .clk(clk), .rst_n(rst_n),
        .mac_ctx_valid(private_run && select_conv && mac_ctx_valid),
        .mac_ctx_ready(raw_mac_ctx_ready), .mac_ctx_bias(mac_ctx_bias),
        .mac_in_valid(private_run && select_conv && fresh_mac_q && mac_in_valid),
        .mac_in_ready(raw_mac_in_ready),
        .mac_in_activation(mac_in_activation), .mac_in_weight(mac_in_weight),
        .mac_in_first(mac_in_first), .mac_in_last(mac_in_last), .mac_in_tag(mac_in_tag),
        .mac_out_valid(raw_mac_out_valid),
        .mac_out_ready(private_run && select_conv && mac_out_ready),
        .mac_out_acc(mac_out_acc), .mac_out_error(mac_out_error),
        .mac_out_lane_tag(mac_out_lane_tag), .mac_out_tag(mac_out_tag),
        .mac_busy(mac_busy), .mac_coherence_fault(mac_coherence_fault),
        .rq_in_valid(rq_in_valid), .rq_in_ready(rq_in_ready), .rq_in_acc(rq_in_acc),
        .rq_in_multiplier(rq_in_multiplier), .rq_in_shift(rq_in_shift),
        .rq_in_relu(rq_in_relu), .rq_in_tag(rq_in_tag),
        .rq_out_valid(rq_out_valid), .rq_out_ready(rq_out_ready),
        .rq_out_value(rq_out_value), .rq_out_error(rq_out_error),
        .rq_out_scaled32(rq_out_scaled32), .rq_out_scaled32_error(rq_out_scaled32_error),
        .rq_out_lane_tag(rq_out_lane_tag), .rq_out_tag(rq_out_tag),
        .rq_coherence_fault(rq_coherence_fault), .rq_vector_due(rq_vector_due)
    );

    wire [71:0] selected_req_shift_fast;
    generate
        if (OMIT_REF_BUNDLE && SLIM_ADD_4LANE) begin : g_shift_add4
            assign selected_req_shift_fast = selected_req_shift;
        end else begin : g_shift_legacy
            wire [71:0] req_sh_conv_lif_k =
                (select_conv_shlo_q ? conv_rq_req_shift : 72'd0) |
                (select_lif_shhi_q  ? lif_rq_req_shift  : 72'd0);
            wire [71:0] req_sh_add_only_k =
                select_add_shlo_q ? add_rq_req_shift : 72'd0;
            assign selected_req_shift_fast = req_sh_conv_lif_k | req_sh_add_only_k;
        end
    endgenerate

    eits_p10_rq_transaction_shim #(.GLOBAL_GUARD(1'b1), .ENABLE_OBS(ENABLE_OBS), .SLIM_META(OMIT_REF_BUNDLE), .VARIABLE_RQ(FOLD_RQ), .TRUSTED_BUS(TRUSTED_BUS)) u_rq_transport (
        .rq_vector_due(rq_vector_due),
        .clk(clk), .rst_n(rst_n),
        .mac_idle(serial_context_idle_shim_k), .producer_join_idle(sel_join_drained_k),
        .upstream_fault(rq_upstream_fault),
        .ctx_valid(private_run && context_owner_matches && ctx_valid),
        .ctx_ready(unused_shim_ctx_ready), .ctx_producer(ctx_producer),
        .ctx_context_tag(ctx_context_tag),
        .ctx_destination_lease_tag(ctx_destination_lease_tag),
        .ctx_channels(ctx_channels), .ctx_plane_elements(ctx_plane_elements),
        .req_valid(private_run && publication_matches && selected_request_valid),
        .req_ready(unused_shim_req_ready), .req_kind(selected_req_kind),
        .req_transaction_tag(selected_req_transaction_tag),
        .req_source_tag(selected_req_source_tag), .req_lane_mask(selected_req_lane_mask),
        .req_pixel_index(selected_req_pixel_index), .req_channel_base(selected_req_channel_base),
        .req_acc(selected_req_acc), .req_multiplier(selected_req_multiplier),
        .req_shift(selected_req_shift_fast), .req_relu(selected_req_relu),
        .req_source_error(selected_req_source_error),
        .rsp_valid(unused_shim_rsp_valid), .rsp_ready(selected_rsp_ready),
        .rsp_metadata(raw_rsp_metadata), .rsp_payload(raw_rsp_payload), .rsp_error(raw_rsp_error),
        .rq_in_valid(rq_in_valid), .rq_in_ready(rq_in_ready), .rq_in_acc(rq_in_acc),
        .rq_in_multiplier(rq_in_multiplier), .rq_in_shift(rq_in_shift),
        .rq_in_relu(rq_in_relu), .rq_in_tag(rq_in_tag),
        .rq_out_valid(rq_out_valid), .rq_out_ready(rq_out_ready),
        .rq_out_value(rq_out_value), .rq_out_error(rq_out_error),
        .rq_out_scaled32(rq_out_scaled32), .rq_out_scaled32_error(rq_out_scaled32_error),
        .rq_out_lane_tag(rq_out_lane_tag), .rq_out_tag(rq_out_tag),
        .rq_coherence_fault(rq_coherence_fault),
        .credits_used(rq_credits_used), .empty(rq_empty), .fault(rq_fault),
        .diagnostic_valid(rq_diagnostic_valid), .diagnostic_code(rq_diagnostic_code),
        .diagnostic_transaction_tag(rq_diagnostic_transaction_tag),
        .diagnostic_context_tag(rq_diagnostic_context_tag),
        .diagnostic_source_tag(rq_diagnostic_source_tag),
        .diagnostic_lane_error(rq_diagnostic_lane_error),
        .guard_failed(registered_stop), .guard_kill((select_conv ? effective_kill_fast : effective_kill_nonconv_fast) || rel_bad_kill),
        .obs_W(rq_obs_W), .obs_O(rq_obs_O), .obs_local_sticky(rq_obs_local_sticky),
        .obs_current_code(rq_obs_current_code), .obs_record_origin(rq_obs_record_origin),
        .obs_record_available(rq_obs_record_available),
        .obs_transaction_tag(rq_obs_transaction_tag), .obs_context_tag(rq_obs_context_tag),
        .obs_source_tag(rq_obs_source_tag), .obs_destination_tag(rq_obs_destination_tag),
        .obs_lane_error(rq_obs_lane_error),
        .candidate_ctx_ready(raw_candidate_ctx_ready),
        .candidate_req_ready(raw_candidate_req_ready),
        .candidate_rsp_valid(raw_candidate_rsp_valid),
        .candidate_fifo_pop(unused_candidate_fifo_pop),
        .candidate_fifo_space(unused_candidate_fifo_space),
        .candidate_stage4_valid(unused_candidate_stage4_valid),
        .candidate_stage4_metadata(unused_candidate_stage4_metadata)
    );

    generate
        if (ENABLE_OBS) begin : g_obs_dec
            assign owner_obs_reference_valid=(owner_obs_W || owner_obs_O)
                && owner_resolved_reference_valid;
            assign owner_obs_reference_available=(owner_obs_W || owner_obs_O)
                ? owner_resolved_reference_available : 7'd0;
            assign owner_obs_reference_bundle=(owner_obs_W || owner_obs_O)
                ? canonical_reference(owner_resolved_reference_bundle,
                    owner_resolved_reference_available) : 512'd0;
            assign rq_obs_reference_valid=(rq_obs_W || rq_obs_O)
                && rq_resolved_reference_valid;
            assign rq_obs_reference_available=(rq_obs_W || rq_obs_O)
                ? rq_resolved_reference_available : 7'd0;
            assign rq_obs_reference_bundle=(rq_obs_W || rq_obs_O)
                ? canonical_reference(rq_resolved_reference_bundle,
                    rq_resolved_reference_available) : 512'd0;

            wire [4:0] owner_available=owner_valid_q ? 5'h10 : 5'h00;
            always @* begin
                owner_obs_current_code=8'd0;
                owner_obs_record_origin=2'd0;
                owner_obs_record_available=5'd0;
                owner_obs_transaction_tag=32'd0;
                owner_obs_context_tag=32'd0;
                owner_obs_source_tag=32'd0;
                owner_obs_destination_tag=32'd0;
                owner_obs_lane_error=12'd0;
                if (w1 || w2) begin
                    owner_obs_current_code=w1 ? 8'd1 : 8'd2;
                    owner_obs_record_origin=2'd1;
                    owner_obs_record_available=5'h01 | owner_available;
                    owner_obs_transaction_tag=owner_cmd_tag;
                end else if (w3) begin
                    owner_obs_current_code=8'd3;
                    owner_obs_record_origin=owner_cmd_valid ? 2'd1 : 2'd3;
                    owner_obs_record_available=5'h01 | owner_available;
                    owner_obs_transaction_tag=owner_cmd_valid
                        ? owner_cmd_tag : obs_snap_w[550:519];
                end else if (w4) begin
                    owner_obs_current_code=8'd4;
                    owner_obs_record_origin=2'd1;
                    owner_obs_record_available=5'h05 | owner_available;
                    if (conv_rq_req_valid && !select_conv) begin
                        owner_obs_transaction_tag=conv_rq_req_transaction_tag;
                        owner_obs_source_tag=conv_rq_req_source_tag;
                        owner_obs_lane_error=conv_rq_req_source_error & conv_rq_req_lane_mask;
                    end else if (add_rq_req_valid && !select_add) begin
                        owner_obs_transaction_tag=add_rq_req_transaction_tag;
                        owner_obs_source_tag=add_rq_req_source_tag;
                        owner_obs_lane_error=add_rq_req_source_error & add_rq_req_lane_mask;
                    end else begin
                        owner_obs_transaction_tag=lif_rq_req_transaction_tag;
                        owner_obs_source_tag=lif_rq_req_source_tag;
                        owner_obs_lane_error=lif_rq_req_source_error & lif_rq_req_lane_mask;
                    end
                end else if (w5) begin
                    owner_obs_current_code=8'd5;
                    owner_obs_record_origin=2'd1;
                    owner_obs_record_available=5'h0a | owner_available;
                    owner_obs_context_tag=ctx_context_tag;
                    owner_obs_destination_tag=ctx_destination_lease_tag;
                end else if (w6) begin
                    owner_obs_current_code=8'd6;
                    owner_obs_record_origin=2'd1;
                    owner_obs_record_available=owner_available;
                    if (!wrong_mac_context) begin
                        owner_obs_record_available=5'h01 | owner_available;
                        owner_obs_transaction_tag=mac_in_tag;
                    end
                end else if (w7) begin
                    owner_obs_current_code=8'd7;
                    owner_obs_record_origin=2'd1;
                    owner_obs_record_available=5'h05 | owner_available;
                    owner_obs_transaction_tag=selected_req_transaction_tag;
                    owner_obs_source_tag=selected_req_source_tag;
                    owner_obs_lane_error=selected_req_source_error & selected_req_lane_mask;
                    if (published_valid_q) begin
                        owner_obs_record_available=5'h0f | owner_available;
                        owner_obs_context_tag=published_context_q;
                        owner_obs_destination_tag=published_destination_q;
                    end
                end else if (w8) begin
                    owner_obs_current_code=8'd8;
                    owner_obs_record_origin=2'd2;
                    owner_obs_record_available=owner_available;
                    if (retained_schema_bad) begin
                        owner_obs_record_available=5'h01 | owner_available;
                        owner_obs_transaction_tag=owner_command_tag_q;
                    end else if (rq_publication_bad) begin
                        owner_obs_record_available=5'h0a | owner_available;
                        owner_obs_context_tag=published_context_q;
                        owner_obs_destination_tag=published_destination_q;
                    end
                end else if (o8) begin
                    owner_obs_current_code=8'd8;
                    owner_obs_record_origin=2'd1;
                    owner_obs_record_available=5'h0f | owner_available;
                    owner_obs_transaction_tag=raw_rsp_metadata[31:0];
                    owner_obs_context_tag=raw_rsp_metadata[63:32];
                    owner_obs_destination_tag=raw_rsp_metadata[95:64];
                    owner_obs_source_tag=raw_rsp_metadata[127:96];
                end else if (o9) begin
                    owner_obs_current_code=8'd9;
                    owner_obs_record_origin=2'd0;
                    owner_obs_record_available=owner_available;
                end else if (o10) begin
                    owner_obs_current_code=8'd10;
                    owner_obs_record_origin=2'd1;
                    owner_obs_record_available=5'h01 | owner_available;
                    owner_obs_transaction_tag=mac_out_tag;
                    owner_obs_lane_error=mac_out_error;
                    if (published_valid_q) begin
                        owner_obs_record_available=5'h0b | owner_available;
                        owner_obs_context_tag=published_context_q;
                        owner_obs_destination_tag=published_destination_q;
                    end
                end
            end

            always @* begin
                owner_obs_command_record_valid=1'b0;
                owner_obs_command_op=2'd0;
                owner_obs_command_producer=2'd0;
                owner_obs_command_numeric_lease=64'd0;
                owner_obs_command_job=64'd0;
                owner_obs_command_tag=32'd0;
                owner_obs_command_registry_valid=1'b0;
                owner_obs_command_quiescent=1'b0;
                owner_obs_command_reference_bundle=512'd0;
                owner_obs_command_reference_available=7'd0;
                owner_obs_command_reference_valid=1'b0;
                if ((owner_obs_current_code==8'd1) || (owner_obs_current_code==8'd2)
                    || ((owner_obs_current_code==8'd3) && owner_cmd_valid)) begin
                    owner_obs_command_record_valid=1'b1;
                    owner_obs_command_op=owner_cmd_op;
                    owner_obs_command_producer=owner_cmd_producer;
                    owner_obs_command_numeric_lease=owner_cmd_numeric_lease;
                    owner_obs_command_job=owner_cmd_job;
                    owner_obs_command_tag=owner_cmd_tag;
                    owner_obs_command_registry_valid=owner_cmd_registry_valid;
                    owner_obs_command_quiescent=owner_cmd_quiescent;
                    owner_obs_command_reference_bundle=owner_cmd_reference_bundle;
                    owner_obs_command_reference_available=owner_cmd_reference_available;
                    owner_obs_command_reference_valid=owner_cmd_reference_valid;
                end else if (owner_obs_current_code==8'd3) begin
                    owner_obs_command_record_valid=1'b1;
                    owner_obs_command_op=obs_snap_w[682:681];
                    owner_obs_command_producer=obs_snap_w[680:679];
                    owner_obs_command_numeric_lease=obs_snap_w[678:615];
                    owner_obs_command_job=obs_snap_w[614:551];
                    owner_obs_command_tag=obs_snap_w[550:519];
                    owner_obs_command_registry_valid=1'b1;
                    owner_obs_command_quiescent=1'b1;
                    owner_obs_command_reference_bundle=obs_snap_w[518:7];
                    owner_obs_command_reference_available=obs_snap_w[6:0];
                    owner_obs_command_reference_valid=1'b1;
                end
            end
        end else begin : g_obs_stub
            assign owner_obs_reference_valid=1'b0;
            assign owner_obs_reference_available=7'd0;
            assign owner_obs_reference_bundle=512'd0;
            assign rq_obs_reference_valid=1'b0;
            assign rq_obs_reference_available=7'd0;
            assign rq_obs_reference_bundle=512'd0;
            always @* begin
                owner_obs_current_code=8'd0; owner_obs_record_origin=2'd0;
                owner_obs_record_available=5'd0; owner_obs_transaction_tag=32'd0;
                owner_obs_context_tag=32'd0; owner_obs_source_tag=32'd0;
                owner_obs_destination_tag=32'd0; owner_obs_lane_error=12'd0;
                owner_obs_command_record_valid=1'b0; owner_obs_command_op=2'd0;
                owner_obs_command_producer=2'd0; owner_obs_command_numeric_lease=64'd0;
                owner_obs_command_job=64'd0; owner_obs_command_tag=32'd0;
                owner_obs_command_registry_valid=1'b0; owner_obs_command_quiescent=1'b0;
                owner_obs_command_reference_bundle=512'd0;
                owner_obs_command_reference_available=7'd0;
                owner_obs_command_reference_valid=1'b0;
                if (!rst_n) begin end
            end
        end
    endgenerate

    // Local sticky belongs to this observer, even if an external K already
    // blocks semantic transfers. Never overwrite/reset it except common reset.
    always @(posedge clk) begin
        if (!rst_n)
            owner_sticky_q<=1'b0;
        else if (!guard_failed && !owner_sticky_q && (owner_obs_W || owner_obs_O))
            owner_sticky_q<=1'b1;
    end

    // No payload reset/zeroization claim. Invalid old owner/snapshot/publication
    // payloads are nonsemantic; every access is guarded by its control validity.
    // All semantic writes, including arm capture and publications, freeze K.
    // Snapshot capture lives inside the OMIT_REF_BUNDLE generate block above.
    wire owner_ack_fast_go = private_run && !effective_kill_fast && owner_ack_fast;
    wire owner_acq_fast_go = owner_ack_fast_go && (owner_cmd_op == ACQUIRE);
    wire snap_fast_go      = private_run && !effective_kill_fast && !owner_ack_fast && arm_command_fast;
    wire [5:0] nd_late_ok_v = {6{nd_late_ok_k}};
    assign snap_en = snap_fast_go && nd_late_ok_v[0];
    assign ref_acq_en = owner_acq_fast_go && nd_late_ok_v[1];

    wire acq_is_conv = (owner_cmd_producer == CONV);
    wire acq_is_add  = (owner_cmd_producer == ADD);
    wire acq_is_lif  = (owner_cmd_producer == LIF);
    wire [6:0] owner_ack_run_v = {7{owner_ack_fast_go && nd_late_ok_v[2]}};
    wire [4:0] owner_acq_v     = {5{owner_acq_fast_go && nd_late_ok_v[3]}};
    wire [3:0] ctx_ack_run_v   = {4{private_run && !effective_kill_fast && !owner_ack_fast && context_ack && nd_late_ok_v[4]}};
    always @(posedge clk) begin
        if (!rst_n) begin
            owner_valid_q<=1'b0;
            owner_reference_valid_q<=1'b0;
            owner_producer_q<=CONV;
            select_conv_ctl_q<=1'b0;   select_add_ctl_q<=1'b0;   select_lif_ctl_q<=1'b0;
            select_conv_meta0_q<=1'b0; select_add_meta0_q<=1'b0; select_lif_meta0_q<=1'b0;
            select_conv_tag0_q<=1'b0;  select_add_tag0_q<=1'b0;  select_lif_tag0_q<=1'b0;
            select_conv_tag1_q<=1'b0;  select_add_tag1_q<=1'b0;  select_lif_tag1_q<=1'b0;
            select_conv_shlo_q<=1'b0;  select_add_shlo_q<=1'b0;
            select_conv_acc0_q<=1'b0;  select_add_acc0_q<=1'b0;
            select_conv_acc1_q<=1'b0;  select_add_acc1_q<=1'b0;
            select_conv_mul0_q<=1'b0;  select_add_mul0_q<=1'b0;
            select_conv_mul1_q<=1'b0;  select_add_mul1_q<=1'b0;
            select_lif_shhi_q<=1'b0;
            select_lif_acch_q<=4'd0;
            select_lif_mulh_q<=3'd0;
            armed_q<=1'b0;
            published_valid_q<=1'b0;
            published_producer_q<=CONV;
            fresh_mac_q<=1'b0;
        end else begin
            if (owner_ack_run_v[0]) begin
                armed_q<=1'b0;
                published_valid_q<=1'b0;
                fresh_mac_q<=1'b0;
                if (owner_cmd_op==ACQUIRE) begin
                    owner_valid_q<=1'b1;
                    owner_producer_q<=owner_cmd_producer;
                    select_conv_ctl_q<=acq_is_conv;   select_add_ctl_q<=acq_is_add;   select_lif_ctl_q<=acq_is_lif;
                    select_conv_meta0_q<=acq_is_conv; select_add_meta0_q<=acq_is_add; select_lif_meta0_q<=acq_is_lif;
                    select_conv_tag0_q<=acq_is_conv;  select_add_tag0_q<=acq_is_add;  select_lif_tag0_q<=acq_is_lif;
                    select_conv_tag1_q<=acq_is_conv;  select_add_tag1_q<=acq_is_add;  select_lif_tag1_q<=acq_is_lif;
                    select_conv_shlo_q<=acq_is_conv;  select_add_shlo_q<=acq_is_add;
                    select_conv_acc0_q<=acq_is_conv;  select_add_acc0_q<=acq_is_add;
                    select_conv_acc1_q<=acq_is_conv;  select_add_acc1_q<=acq_is_add;
                    select_conv_mul0_q<=acq_is_conv;  select_add_mul0_q<=acq_is_add;
                    select_conv_mul1_q<=acq_is_conv;  select_add_mul1_q<=acq_is_add;
                    select_lif_shhi_q<=acq_is_lif;
                    select_lif_acch_q<={4{acq_is_lif}};
                    select_lif_mulh_q<={3{acq_is_lif}};
                end else begin
                    owner_valid_q<=1'b0;
                    select_conv_ctl_q<=1'b0;   select_add_ctl_q<=1'b0;   select_lif_ctl_q<=1'b0;
                    select_conv_meta0_q<=1'b0; select_add_meta0_q<=1'b0; select_lif_meta0_q<=1'b0;
                    select_conv_tag0_q<=1'b0;  select_add_tag0_q<=1'b0;  select_lif_tag0_q<=1'b0;
                    select_conv_tag1_q<=1'b0;  select_add_tag1_q<=1'b0;  select_lif_tag1_q<=1'b0;
                    select_conv_shlo_q<=1'b0;  select_add_shlo_q<=1'b0;
                    select_conv_acc0_q<=1'b0;  select_add_acc0_q<=1'b0;
                    select_conv_acc1_q<=1'b0;  select_add_acc1_q<=1'b0;
                    select_conv_mul0_q<=1'b0;  select_add_mul0_q<=1'b0;
                    select_conv_mul1_q<=1'b0;  select_add_mul1_q<=1'b0;
                    select_lif_shhi_q<=1'b0;
                    select_lif_acch_q<=4'd0;
                    select_lif_mulh_q<=3'd0;
                end
            end else if (private_run && !effective_kill_fast && nd_late_ok_v[5]) begin
                if (arm_command)
                    armed_q<=1'b1;
                if (context_ack)
                    published_valid_q<=1'b1;
                if (mac_context_ack)
                    fresh_mac_q<=1'b1;
            end
            if (owner_acq_v[0]) owner_numeric_lease_q[31:0]  <= owner_cmd_numeric_lease[31:0];
            if (owner_acq_v[1]) owner_numeric_lease_q[63:32] <= owner_cmd_numeric_lease[63:32];
            if (owner_acq_v[2]) owner_job_q[31:0]            <= owner_cmd_job[31:0];
            if (owner_acq_v[3]) owner_job_q[63:32]           <= owner_cmd_job[63:32];
            if (owner_acq_v[4]) begin
                owner_command_tag_q<=owner_cmd_tag;
                owner_reference_available_q<=owner_cmd_reference_available;
                owner_reference_valid_q<=owner_cmd_reference_valid;
            end
            if (ctx_ack_run_v[0]) begin
                published_producer_q<=ctx_producer;
                published_channels_q<=ctx_channels;
                published_plane_q<=ctx_plane_elements;
            end
            if (ctx_ack_run_v[1]) published_context_q     <= ctx_context_tag;
            if (ctx_ack_run_v[2]) published_destination_q <= ctx_destination_lease_tag;
        end
    end
endmodule
