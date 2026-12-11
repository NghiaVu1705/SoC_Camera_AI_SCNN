// C3 M1B92 serialized LIF join, port-only. No child/RAM/numeric instance.
// One current96 and old192 slot; original RQ FIFO384 goes directly to LIF.
// Known binary inputs after common reset; parent retains immutable full
// records and owns all context/control, materialization, backend and DMA.
// Source-bank generation and logical sourceA tensor lease are DISTINCT.
// Spike lease here is logical destination lease, not backend bank generation.
// Integrated parent MUST select GLOBAL_GUARD=1 for this and guarded children,
// and route common observations into its acyclic final physical/global guard.
// Raw candidates/publications/capacity never depend on current K/actual ACK.
// First-K private numeric progress is quarantined; failed sessions reset only.
// DONE means 5760 atomic state/spike transfers, not frame/DDR/lease commit.
module eits_p10_lif_serial_join #(
    parameter GLOBAL_GUARD = 1'b0,
    parameter CFG_PASS_THROUGH = 1'b0,
    parameter GROUP_CFG_MODE = 1'b0,
    parameter ENABLE_OBS = 1'b1,
    parameter TRUSTED_META = 1'b0
) (
    input wire clk,
    input wire rst_n,
    input wire guard_failed,
    input wire guard_kill,
    input wire cfg_valid,
    input wire [31:0] cfg_tag,
    input wire [2943:0] cfg_values,
    input wire cfg_registry_valid,
    output wire cfg_ready,
    input wire session_valid,
    input wire [873:0] session_setup,
    input wire done_ready,
    output wire session_ready,
    output wire done_valid,
    output wire [873:0] done_setup,
    output wire [12:0] done_count,
    input wire pub_source_started,
    input wire pub_source_materialization_valid,
    input wire pub_state_begin_acked,
    input wire pub_state_warm,
    input wire pub_rq_context_valid,
    input wire [1:0] pub_rq_producer,
    input wire [31:0] pub_rq_context_tag,
    input wire [31:0] pub_rq_destination_tag,
    input wire [7:0] pub_rq_channels,
    input wire [15:0] pub_rq_plane,
    input wire pub_spike_claim_acked,
    input wire pub_spike_layout_valid,
    input wire pub_numeric_continuity_valid,
    input wire pub_lif_drained,
    input wire reservation_valid,
    input wire [31:0] reservation_tag,
    input wire [31:0] reservation_spike_claim,
    output wire retire_pulse,
    input wire hub_owner_valid,
    input wire [1:0] hub_owner_kind,
    input wire hub_owner_pool,
    input wire [63:0] hub_owner_lease,
    input wire [63:0] hub_owner_job,
    input wire [31:0] hub_owner_corr,
    input wire [15:0] hub_owner_expected,
    input wire [15:0] hub_owner_requests,
    input wire [15:0] hub_owner_responses,
    input wire state_owner_active,
    input wire [31:0] state_owner_epoch,
    input wire [63:0] state_owner_frame,
    input wire [1:0] state_owner_phase,
    input wire [12:0] state_owner_completed,
    input wire spike_owner_valid,
    input wire [63:0] spike_owner_lease,
    input wire [63:0] spike_owner_job,
    input wire [31:0] spike_owner_claim,
    input wire [2:0] rq_credits_used,
    input wire hub_dense_req_ready,
    input wire hub_candidate_dense_ready,
    output wire hub_dense_req_valid,
    output wire hub_dense_req_pool,
    output wire [63:0] hub_dense_req_lease,
    output wire [63:0] hub_dense_req_job,
    output wire [1:0] hub_dense_req_depth_a,
    output wire [1:0] hub_dense_req_depth_b,
    output wire [9:0] hub_dense_req_row_a,
    output wire [9:0] hub_dense_req_row_b,
    output wire [3:0] hub_dense_req_selector,
    output wire hub_dense_req_packed_s1,
    output wire [15:0] hub_dense_req_tail_valid,
    output wire [31:0] hub_dense_req_tag,
    input wire hub_candidate_rsp_valid,
    input wire hub_rsp_valid,
    input wire [1:0] hub_rsp_kind,
    input wire hub_rsp_pool,
    input wire [63:0] hub_rsp_lease,
    input wire [63:0] hub_rsp_job,
    input wire [127:0] hub_rsp_shared,
    input wire [15:0] hub_rsp_dense_tail_valid,
    input wire [31:0] hub_rsp_tag,
    output wire hub_rsp_ready,
    input wire state_req_ready,
    input wire state_candidate_req_ready,
    output wire state_req_valid,
    output wire [2:0] state_req_group,
    output wire [9:0] state_req_pixel,
    output wire [31:0] state_req_tag,
    input wire state_candidate_old_valid,
    input wire state_old_valid,
    input wire [191:0] state_old_state,
    input wire [2:0] state_old_group,
    input wire [9:0] state_old_pixel,
    input wire [31:0] state_old_tag,
    input wire [11:0] state_old_tail_mask,
    input wire state_old_state_valid,
    output wire state_old_ready,
    input wire state_candidate_update_ready,
    input wire state_update_ready,
    output wire state_update_valid,
    output wire [191:0] state_update_state,
    output wire [31:0] state_update_tag,
    output wire [11:0] state_update_error,
    input wire rq_candidate_req_ready,
    input wire rq_req_ready,
    output wire rq_req_valid,
    output wire [1:0] rq_req_kind,
    output wire [31:0] rq_req_transaction_tag,
    output wire [31:0] rq_req_source_tag,
    output wire [11:0] rq_req_lane_mask,
    output wire [15:0] rq_req_pixel_index,
    output wire [7:0] rq_req_channel_base,
    output wire [383:0] rq_req_acc,
    output wire [287:0] rq_req_multiplier,
    output wire [71:0] rq_req_shift,
    output wire [11:0] rq_req_relu,
    output wire [11:0] rq_req_source_error,
    input wire rq_candidate_rsp_valid,
    input wire rq_rsp_valid,
    input wire [189:0] rq_rsp_metadata,
    input wire [383:0] rq_rsp_payload,
    input wire [11:0] rq_rsp_error,
    output wire rq_rsp_ready,
    input wire lif_in_ready,
    output wire lif_in_valid,
    output wire lif_in_state_valid,
    output wire [191:0] lif_in_old_state,
    output wire [383:0] lif_in_current,
    output wire [191:0] lif_in_threshold,
    output wire [31:0] lif_in_tag,
    input wire lif_out_valid,
    input wire [191:0] lif_out_state,
    input wire [11:0] lif_out_spike,
    input wire [11:0] lif_out_saturated,
    input wire [11:0] lif_out_error,
    input wire [31:0] lif_out_tag,
    input wire [383:0] lif_out_lane_tag,
    input wire lif_coherence_fault,
    output wire lif_out_ready,
    input wire spike_candidate_ready,
    input wire spike_ready,
    output wire spike_valid,
    output wire [31:0] spike_tag,
    output wire [2:0] spike_group,
    output wire [9:0] spike_pixel,
    output wire [11:0] spike_lane_mask,
    output wire [11:0] spike_value,
    output wire [11:0] spike_saturated,
    output wire [11:0] spike_error,
    output wire [63:0] spike_lease,
    output wire [63:0] spike_job,
    output wire [31:0] spike_claim,
    output wire [31:0] spike_cfg_tag,
    output wire [31:0] spike_context_tag,
    output wire [31:0] spike_destination_tag,
    output wire [511:0] spike_reference_bundle,
    output wire [6:0] spike_reference_available,
    output wire spike_reference_valid,
    output wire obs_W,
    output wire obs_O,
    output wire obs_local_sticky,
    output wire [7:0] obs_current_code,
    output wire [1:0] obs_record_origin,
    output wire [4:0] obs_record_available,
    output wire [31:0] obs_transaction_tag,
    output wire [31:0] obs_context_tag,
    output wire [31:0] obs_source_tag,
    output wire [31:0] obs_destination_tag,
    output wire [11:0] obs_lane_error,
    output wire [31:0] obs_expected_tag,
    output wire obs_expected_tag_available,
    output wire candidate_cfg_ready,
    output wire candidate_session_ready,
    output wire candidate_done_valid,
    output wire candidate_source_req_fire,
    output wire candidate_source_capture,
    output wire candidate_old_capture,
    output wire candidate_rq_admit,
    output wire candidate_lif_admit,
    output wire candidate_retire,
    output wire owner_cfg_valid,
    output wire [31:0] owner_cfg_tag,
    output wire owner_active,
    output wire [2:0] owner_phase,
    output wire [873:0] owner_setup,
    output wire [2:0] owner_group,
    output wire [9:0] owner_pixel,
    output wire [12:0] owner_count,
    output wire [31:0] owner_j,
    output wire [31:0] owner_t,
    output wire [11:0] owner_lane_mask,
    output wire [511:0] owner_reference_bundle,
    output wire [6:0] owner_reference_available,
    output wire owner_reference_valid,
    output wire current_valid,
    output wire [95:0] current_s8_96,
    output wire old_held,
    output wire [191:0] old_state,
    output wire state_leg_sent,
    output wire rq_leg_sent,
    output wire reserved,
    output wire [383:0] rq_to_lif_current,
    output wire busy,
    output wire empty,
    output wire fault,
    output wire diagnostic_valid,
    output wire [7:0] diagnostic_code,
    output wire [31:0] diagnostic_tag,
    output wire [31:0] diagnostic_expected_tag
);

    localparam [2:0] IDLE=3'd0, GATHER=3'd1, SOURCE_WAIT=3'd2,
        LEGS=3'd3, JOIN=3'd4, LIF_WAIT=3'd5, DONE=3'd6;
    localparam [1:0] STATE_READ=2'd0, STATE_PENDING=2'd1,
        STATE_REPLY=2'd2, STATE_UPDATE=2'd3;
    reg [2:0] phase_q;
    reg cfg_valid_q;
    reg [31:0] cfg_tag_q;
    wire [2943:0] cfg_active_w;
    reg [873:0] setup_q;
    reg [2:0] group_q;
    reg [9:0] pixel_q;
    reg [12:0] count_q;
    reg [31:0] j_q, t_q;
    reg current_valid_q, old_held_q, state_sent_q, rq_sent_q;
    reg reserved_q, lif_admitted_q;
    reg atomic_mismatch_q;
    reg [95:0] current_q;
    reg [191:0] old_q;
    reg sticky_q, diagnostic_valid_q;
    reg [7:0] diagnostic_code_q;
    reg [31:0] diagnostic_tag_q, diagnostic_expected_q;

    wire external_failed=GLOBAL_GUARD && guard_failed;
    wire external_kill=GLOBAL_GUARD && guard_kill;
    wire private_run=rst_n && !sticky_q && !external_failed;
    wire active_q=(phase_q!=IDLE);
    wire [511:0] held_reference=setup_q[864:353];
    wire [11:0] lane_mask=(group_q==3'd5) ? 12'h00f : 12'hfff;
    wire [15:0] raw_mask=(group_q==3'd5) ? 16'hf000
        : (group_q[0] ? 16'hf0ff : 16'h0fff);
    reg [7:0] channel_base;
    reg [11:0] word_base_a, word_base_b;
    reg [12:0] group_offset;
    always @* begin
        channel_base=8'd0;
        word_base_a=12'd0;
        word_base_b=12'd480;
        group_offset=13'd0;
        case (group_q)
            3'd0: begin end
            3'd1: begin channel_base=8'd12; word_base_a=12'd960;
                word_base_b=12'd480; group_offset=13'd960; end
            3'd2: begin channel_base=8'd24; word_base_a=12'd1440;
                word_base_b=12'd1920; group_offset=13'd1920; end
            3'd3: begin channel_base=8'd36; word_base_a=12'd2400;
                word_base_b=12'd1920; group_offset=13'd2880; end
            3'd4: begin channel_base=8'd48; word_base_a=12'd2880;
                word_base_b=12'd3360; group_offset=13'd3840; end
            3'd5: begin channel_base=8'd60; word_base_a=12'd0;
                word_base_b=12'd3360; group_offset=13'd4800; end
            default: begin end
        endcase
    end
    wire [12:0] vector_index=group_offset+{3'd0,pixel_q};
    wire [11:0] word_a=word_base_a+{3'd0,pixel_q[9:1]};
    wire [11:0] word_b=word_base_b+{3'd0,pixel_q[9:1]};
    wire [95:0] gathered_current=(group_q==3'd5)
        ? {64'd0,hub_rsp_shared[127:96]}
        : (group_q[0] ? {hub_rsp_shared[63:0],hub_rsp_shared[127:96]}
            : hub_rsp_shared[95:0]);

    function eq64_lut; input [63:0] a, b; begin eq64_lut = &(~(a ^ b)); end endfunction
    function eq32_lut; input [31:0] a, b; begin eq32_lut = &(~(a ^ b)); end endfunction
    function eq16_lut; input [15:0] a, b; begin eq16_lut = &(~(a ^ b)); end endfunction
    function eq13_lut; input [12:0] a, b; begin eq13_lut = &(~(a ^ b)); end endfunction
    function eq190_lut; input [189:0] a, b; begin eq190_lut = &(~(a ^ b)); end endfunction

    // Atomic configuration ranges: when GROUP_CFG_MODE=1, caller supplies active
    // 12-channel slice (cfg_values[551:0]) after validating all 64 in SP BSRAM.
    localparam integer N_CFG_CHK = GROUP_CFG_MODE ? 12 : 64;
    wire [N_CFG_CHK-1:0] cfg_lane_bad;
    genvar config_channel;
    generate
        for (config_channel=0; config_channel<N_CFG_CHK; config_channel=config_channel+1)
        begin : g_config_range
            assign cfg_lane_bad[config_channel]=
                (&cfg_values[config_channel*46+27 +: 3])
                || cfg_values[config_channel*46+45]
                || !(|cfg_values[config_channel*46+30 +: 15]);
        end
    endgenerate
    assign candidate_cfg_ready=private_run && (phase_q==IDLE);
    assign candidate_session_ready=private_run && (phase_q==IDLE)
        && cfg_valid_q && !cfg_valid;
    assign candidate_done_valid=private_run && (phase_q==DONE);
    wire cfg_packet_bad=cfg_valid && candidate_cfg_ready
        &&(!cfg_registry_valid||(|cfg_lane_bad));
    wire [32:0] incoming_last_j={1'b0,session_setup[31:0]}+33'd5759;
    wire [32:0] incoming_last_t={1'b0,session_setup[63:32]}+33'd5759;
    wire incoming_reference_bad=!session_setup[872]
        ||(session_setup[871:865]!=7'h77)
        ||(|session_setup[640:577])
        ||(|session_setup[864:833])
        ||!eq64_lut(session_setup[512:449],session_setup[320:257])
        ||!eq32_lut(session_setup[832:801],session_setup[127:96])
        ||!eq32_lut(session_setup[384:353],state_owner_epoch)
        ||!eq64_lut(session_setup[448:385],state_owner_frame)
        ||!eq32_lut(session_setup[736:705],state_owner_epoch)
        ||!eq64_lut(session_setup[800:737],state_owner_frame);
    wire incoming_hub_bad=!hub_owner_valid||(hub_owner_kind!=2'd0)
        ||(hub_owner_pool!=session_setup[192])
        ||!eq64_lut(hub_owner_lease,session_setup[256:193])
        ||!eq64_lut(hub_owner_job,session_setup[320:257])
        ||!eq32_lut(hub_owner_corr,session_setup[352:321])
        ||!eq16_lut(hub_owner_expected,16'd5760)||(|hub_owner_requests)
        ||(|hub_owner_responses);
    wire incoming_state_bad=!state_owner_active||(state_owner_phase!=STATE_READ)
        ||(|state_owner_completed)
        ||(pub_state_warm!=session_setup[873])
        ||(state_old_state_valid!=session_setup[873]);
    wire incoming_rq_bad=(rq_credits_used!=3'd0)||!pub_rq_context_valid
        ||(pub_rq_producer!=2'd2)||(pub_rq_channels!=8'd64)
        ||!eq16_lut(pub_rq_plane,16'd960)
        ||!eq32_lut(pub_rq_context_tag,session_setup[159:128])
        ||!eq32_lut(pub_rq_destination_tag,session_setup[191:160]);
    wire incoming_spike_bad=!spike_owner_valid
        ||!eq64_lut(spike_owner_lease,session_setup[704:641])
        ||!eq64_lut(spike_owner_job,session_setup[320:257])
        ||!eq32_lut(spike_owner_claim,session_setup[127:96]);
    wire incoming_publication_bad=!pub_source_started
        ||!pub_source_materialization_valid||!pub_state_begin_acked
        ||!pub_spike_claim_acked||!pub_spike_layout_valid
        ||!pub_numeric_continuity_valid||!pub_lif_drained;
    wire session_packet_bad=session_valid && candidate_session_ready
        &&(!eq32_lut(session_setup[95:64],cfg_tag_q)
            ||incoming_last_j[32]
            ||incoming_last_t[32]
            ||incoming_reference_bad||incoming_hub_bad||incoming_state_bad
            ||incoming_rq_bad||incoming_spike_bad||incoming_publication_bad
            ||lif_coherence_fault||lif_out_valid||hub_candidate_rsp_valid
            ||state_candidate_old_valid||rq_candidate_rsp_valid);

    // Raw current-owner checks use accepted milestones, not current public
    // ACK/candidate-valid/K-gated empty/warm/active signals.
    wire source_requested=(phase_q==SOURCE_WAIT)||(phase_q==LEGS)
        ||(phase_q==JOIN)||(phase_q==LIF_WAIT);
    wire source_captured=(phase_q==LEGS)||(phase_q==JOIN)||(phase_q==LIF_WAIT);
    wire [15:0] expected_source_requests={3'd0,count_q}+{15'd0,source_requested};
    wire [15:0] expected_source_responses={3'd0,count_q}+{15'd0,source_captured};
    wire [2:0] expected_rq_credits=(rq_sent_q&&!lif_admitted_q) ? 3'd1 : 3'd0;
    wire held_hub_bad=!hub_owner_valid||(hub_owner_kind!=2'd0)
        ||(hub_owner_pool!=setup_q[192])||!eq64_lut(hub_owner_lease,setup_q[256:193])
        ||!eq64_lut(hub_owner_job,setup_q[320:257])||!eq32_lut(hub_owner_corr,setup_q[352:321])
        ||!eq16_lut(hub_owner_expected,16'd5760)
        ||!eq16_lut(hub_owner_requests,expected_source_requests)
        ||!eq16_lut(hub_owner_responses,expected_source_responses);
    wire held_state_phase_bad=((phase_q==GATHER)||(phase_q==SOURCE_WAIT)||(phase_q==DONE))
        ? (state_owner_phase!=STATE_READ)
        : (old_held_q ? (state_owner_phase!=STATE_UPDATE)
            : (state_sent_q ? ((state_owner_phase!=STATE_PENDING)
                &&(state_owner_phase!=STATE_REPLY)) : (state_owner_phase!=STATE_READ)));
    wire held_state_bad=!state_owner_active
        ||!eq32_lut(state_owner_epoch,held_reference[383:352])
        ||!eq64_lut(state_owner_frame,held_reference[447:384])
        ||!eq13_lut(state_owner_completed,count_q)||held_state_phase_bad
        ||(state_old_state_valid!=setup_q[873]);
    wire held_spike_bad=!spike_owner_valid
        ||!eq64_lut(spike_owner_lease,held_reference[351:288])
        ||!eq64_lut(spike_owner_job,setup_q[320:257])
        ||!eq32_lut(spike_owner_claim,setup_q[127:96]);
    // These are retained publication receipts/certificates, not current child
    // RUN/empty or numeric-pipeline occupancy. Parent holds them to DONE ACK.
    wire held_publication_bad=!pub_source_started||!pub_source_materialization_valid
        ||!pub_state_begin_acked||(pub_state_warm!=setup_q[873])
        ||!pub_rq_context_valid||(pub_rq_producer!=2'd2)
        ||(pub_rq_channels!=8'd64)||!eq16_lut(pub_rq_plane,16'd960)
        ||!eq32_lut(pub_rq_context_tag,setup_q[159:128])
        ||!eq32_lut(pub_rq_destination_tag,setup_q[191:160])
        ||!pub_spike_claim_acked||!pub_spike_layout_valid
        ||!pub_numeric_continuity_valid||!pub_lif_drained;
    wire reservation_mismatch=reservation_valid
        &&(!eq32_lut(reservation_tag,j_q)||!eq32_lut(reservation_spike_claim,setup_q[127:96]));
    wire reservation_lost=(phase_q!=GATHER)&&(phase_q!=DONE)
        &&(!reserved_q||!reservation_valid);
    wire [12:0] expected_vector_index=(phase_q==DONE) ? 13'd5759 : count_q;
    wire intrinsic_bad=(phase_q>DONE)||(group_q>3'd5)||(pixel_q>10'd959)
        ||(count_q>13'd5760)||!eq13_lut(vector_index,expected_vector_index)
        ||!eq32_lut(j_q,(setup_q[31:0]+{19'd0,expected_vector_index}))
        ||!eq32_lut(t_q,(setup_q[63:32]+{19'd0,expected_vector_index}))
        ||!cfg_valid_q||!eq32_lut(cfg_tag_q,setup_q[95:64])
        ||((phase_q==DONE)&&(count_q!=13'd5760))
        ||((phase_q!=DONE)&&(count_q>=13'd5760))
        ||((phase_q==GATHER)&&(current_valid_q||old_held_q||reserved_q
            ||state_sent_q||rq_sent_q||lif_admitted_q))
        ||((phase_q==SOURCE_WAIT)&&(!reserved_q||current_valid_q||old_held_q
            ||state_sent_q||rq_sent_q||lif_admitted_q))
        ||(((phase_q==LEGS)||(phase_q==JOIN)||(phase_q==LIF_WAIT))
            &&(!current_valid_q||!reserved_q))
        ||((phase_q==JOIN)&&(!state_sent_q||!rq_sent_q||lif_admitted_q))
        ||((phase_q==LIF_WAIT)&&(!state_sent_q||!rq_sent_q
            ||!old_held_q||!lif_admitted_q))
        ||((phase_q==DONE)&&(current_valid_q||old_held_q||reserved_q
            ||state_sent_q||rq_sent_q||lif_admitted_q))
        ||(old_held_q&&!state_sent_q);
    wire live_owner_bad=private_run && active_q
        &&(held_hub_bad||held_state_bad||held_spike_bad||held_publication_bad
            ||(rq_credits_used!=expected_rq_credits)||intrinsic_bad||atomic_mismatch_q
            ||(((phase_q==GATHER)||reserved_q)&&reservation_mismatch)
            ||reservation_lost);

    assign hub_dense_req_valid=private_run && (phase_q==GATHER) && reservation_valid;
    assign hub_dense_req_pool=setup_q[192];
    assign hub_dense_req_lease=setup_q[256:193];
    assign hub_dense_req_job=setup_q[320:257];
    assign hub_dense_req_depth_a=(group_q==3'd5) ? 2'd0 : word_a[11:10];
    assign hub_dense_req_depth_b=word_b[11:10];
    assign hub_dense_req_row_a=(group_q==3'd5) ? 10'd0 : word_a[9:0];
    assign hub_dense_req_row_b=word_b[9:0];
    assign hub_dense_req_selector={3'd0,pixel_q[0]};
    assign hub_dense_req_packed_s1=1'b0;
    assign hub_dense_req_tail_valid=raw_mask;
    assign hub_dense_req_tag=j_q;
    assign hub_rsp_ready=private_run && (phase_q==SOURCE_WAIT)
        && reserved_q && !current_valid_q;
    assign candidate_source_req_fire=hub_dense_req_valid && hub_candidate_dense_ready;
    assign candidate_source_capture=hub_candidate_rsp_valid && hub_rsp_ready;
    wire source_record_match=(hub_rsp_kind==2'd0)&&(hub_rsp_pool==setup_q[192])
        &&eq64_lut(hub_rsp_lease,setup_q[256:193])&&eq64_lut(hub_rsp_job,setup_q[320:257])
        &&eq32_lut(hub_rsp_tag,j_q)&&eq16_lut(hub_rsp_dense_tail_valid,raw_mask);
    wire source_bad=private_run && hub_candidate_rsp_valid
        &&((phase_q!=SOURCE_WAIT)||!reserved_q||current_valid_q||!source_record_match);

    assign state_req_valid=private_run && (phase_q==LEGS)
        && current_valid_q && reserved_q && !state_sent_q;
    assign state_req_group=group_q;
    assign state_req_pixel=pixel_q;
    assign state_req_tag=j_q;
    assign state_old_ready=private_run && ((phase_q==LEGS)||(phase_q==JOIN))
        && reserved_q && state_sent_q && !old_held_q;
    assign candidate_old_capture=state_candidate_old_valid && state_old_ready;
    wire old_record_match=(state_old_group==group_q)&&(state_old_pixel==pixel_q)
        &&eq32_lut(state_old_tag,j_q)&&(state_old_tail_mask==lane_mask)
        &&(state_old_state_valid==setup_q[873]);
    wire old_reply_bad=private_run && state_candidate_old_valid
        &&(((phase_q!=LEGS)&&(phase_q!=JOIN))||!reserved_q
            ||!state_sent_q||old_held_q||!old_record_match);

    assign rq_req_valid=private_run && (phase_q==LEGS)
        && current_valid_q && reserved_q && !rq_sent_q;
    assign rq_req_kind=2'd3;
    assign rq_req_transaction_tag=t_q;
    assign rq_req_source_tag=j_q;
    assign rq_req_lane_mask=lane_mask;
    assign rq_req_pixel_index={6'd0,pixel_q};
    assign rq_req_channel_base=channel_base;
    assign rq_req_relu=12'd0;
    assign rq_req_source_error=12'd0;
    assign candidate_rq_admit=rq_req_valid && rq_candidate_req_ready;
    wire [189:0] expected_rq_metadata={8'd64,16'd960,channel_base,
        6'd0,pixel_q,lane_mask,2'd3,j_q,setup_q[191:160],setup_q[159:128],t_q};
    wire rq_record_match = TRUSTED_META
        ? (eq32_lut(rq_rsp_metadata[31:0], t_q) && eq16_lut({2'b00, rq_rsp_metadata[141:128]}, {2'b00, lane_mask, 2'd3}))
        : eq190_lut(rq_rsp_metadata,expected_rq_metadata);
    wire [11:0] live_rq_error=rq_rsp_error & lane_mask;
    wire rq_bad_meta_early=((phase_q!=LEGS)&&(phase_q!=JOIN)) || !rq_sent_q
        || lif_admitted_q || !rq_record_match || (|live_rq_error);
    wire rq_obs_bad_w=private_run && rq_candidate_rsp_valid && rq_bad_meta_early;
    wire rq_record_bad=private_run && rq_candidate_rsp_valid
        &&(((phase_q!=LEGS)&&(phase_q!=JOIN))||!rq_sent_q
            ||lif_admitted_q||!rq_record_match);
    wire rq_error_bad=private_run && rq_candidate_rsp_valid
        &&(|live_rq_error);

    // Every config select below has a constant channel/slice. There is no
    // variable channel-index multiply and no registered current384 copy.
    genvar lane;
    generate
        for (lane=0; lane<12; lane=lane+1) begin : g_lane
            reg [45:0] triple;
            wire [45:0] final_group_triple;
            if (GROUP_CFG_MODE) begin : g_grp_cfg_lane
                if (lane<4) begin : g_live_final
                    assign final_group_triple=cfg_active_w[lane*46 +: 46];
                end else begin : g_tail_final
                    assign final_group_triple={16'd1,6'd0,24'd0};
                end
                always @* begin
                    if (group_q==3'd5)
                        triple=final_group_triple;
                    else
                        triple=cfg_active_w[lane*46 +: 46];
                end
            end else begin : g_full_cfg_lane
                if (lane<4) begin : g_live_final
                    assign final_group_triple=cfg_active_w[(60+lane)*46 +: 46];
                end else begin : g_tail_final
                    assign final_group_triple={16'd1,6'd0,24'd0};
                end
                always @* begin
                    triple={16'd1,6'd0,24'd0};
                    case (group_q)
                        3'd0: triple=cfg_active_w[(0+lane)*46 +: 46];
                        3'd1: triple=cfg_active_w[(12+lane)*46 +: 46];
                        3'd2: triple=cfg_active_w[(24+lane)*46 +: 46];
                        3'd3: triple=cfg_active_w[(36+lane)*46 +: 46];
                        3'd4: triple=cfg_active_w[(48+lane)*46 +: 46];
                        3'd5: triple=final_group_triple;
                        default: begin end
                    endcase
                end
            end

            assign rq_req_acc[lane*32 +: 32]=lane_mask[lane]
                ? {{24{current_q[lane*8+7]}},current_q[lane*8 +: 8]} : 32'd0;
            assign rq_req_multiplier[lane*24 +: 24]=lane_mask[lane] ? triple[23:0] : 24'd0;
            assign rq_req_shift[lane*6 +: 6]=lane_mask[lane] ? triple[29:24] : 6'd0;
            assign lif_in_threshold[lane*16 +: 16]=lane_mask[lane] ? triple[45:30] : 16'd1;
            assign lif_in_old_state[lane*16 +: 16]=lane_mask[lane]
                ? old_q[lane*16 +: 16] : 16'd0;
            assign lif_in_current[lane*32 +: 32]=lane_mask[lane]
                ? rq_rsp_payload[lane*32 +: 32] : 32'd0;
            assign state_update_state[lane*16 +: 16]=lane_mask[lane]
                ? lif_out_state[lane*16 +: 16] : 16'd0;
        end
    endgenerate
    assign lif_in_state_valid=setup_q[873];
    assign lif_in_tag=j_q;
    wire join_capacity=private_run && (phase_q==JOIN) && old_held_q
        && reserved_q && !lif_admitted_q;
    // Raw FIFO capacity excludes candidate-valid, record validation, errors
    // and current K. Held LIF valid separately excludes its own ready.
    assign rq_rsp_ready=join_capacity && lif_in_ready;
    assign lif_in_valid=join_capacity && rq_candidate_rsp_valid
        && rq_record_match && !(|live_rq_error);
    assign candidate_lif_admit=lif_in_valid && lif_in_ready;
    assign rq_to_lif_current=lif_in_current;

    wire [11:0] lif_lane_tag_bad;
    genvar tag_lane;
    generate
        for (tag_lane=0; tag_lane<12; tag_lane=tag_lane+1) begin : g_lif_tag
            assign lif_lane_tag_bad[tag_lane]=!eq32_lut(lif_out_lane_tag[tag_lane*32 +: 32],j_q);
        end
    endgenerate
    wire known_lif_slot=active_q && (phase_q==LIF_WAIT) && reserved_q
        && current_valid_q && old_held_q && lif_admitted_q;
    wire lif_record_match=known_lif_slot && eq32_lut(lif_out_tag,j_q) && !(|lif_lane_tag_bad);
    wire [11:0] live_lif_error=lif_out_error & lane_mask;
    wire lif_coherence_bad=private_run && lif_coherence_fault;
    wire lif_record_bad=private_run && lif_out_valid && !lif_record_match;
    wire lif_error_bad=private_run && lif_out_valid && known_lif_slot && (|live_lif_error);
    wire retire_capacity=private_run && (phase_q==LIF_WAIT) && reserved_q;
    assign lif_out_ready=retire_capacity && state_candidate_update_ready && spike_candidate_ready;
    assign state_update_valid=retire_capacity && lif_out_valid && lif_record_match
        && !(|live_lif_error) && spike_candidate_ready;
    assign spike_valid=retire_capacity && lif_out_valid && lif_record_match
        && !(|live_lif_error) && state_candidate_update_ready;
    assign candidate_retire=retire_capacity && lif_out_valid && lif_record_match
        && !(|live_lif_error) && state_candidate_update_ready && spike_candidate_ready;
    assign state_update_tag=j_q;
    assign state_update_error=live_lif_error;
    assign spike_tag=j_q;
    assign spike_group=group_q;
    assign spike_pixel=pixel_q;
    assign spike_lane_mask=lane_mask;
    assign spike_value=lif_out_spike & lane_mask;
    assign spike_saturated=lif_out_saturated & lane_mask;
    assign spike_error=live_lif_error;
    assign spike_lease=held_reference[351:288];
    assign spike_job=setup_q[320:257];
    assign spike_claim=setup_q[127:96];
    assign spike_cfg_tag=setup_q[95:64];
    assign spike_context_tag=setup_q[159:128];
    assign spike_destination_tag=setup_q[191:160];
    assign spike_reference_bundle=held_reference;
    assign spike_reference_available=setup_q[871:865];
    assign spike_reference_valid=setup_q[872];


    // Observations use original candidate packets and raw retained ownership.
    // No current public ACK or final-killed validity participates in this cone.
    assign obs_W=cfg_packet_bad || session_packet_bad || live_owner_bad;
    assign obs_O=source_bad || old_reply_bad || rq_record_bad || rq_error_bad
        ||lif_coherence_bad ||lif_record_bad ||lif_error_bad;
    assign obs_local_sticky=sticky_q;
    wire local_cause=obs_W || obs_O;
    wire join_other_ok_k = !sticky_q && !external_failed && !external_kill
        && !(cfg_packet_bad || session_packet_bad || live_owner_bad
             || source_bad || old_reply_bad
             || lif_coherence_bad || lif_record_bad || lif_error_bad);
    wire effective_kill=!(join_other_ok_k && !rq_obs_bad_w);

    reg [7:0] current_code;
    reg [1:0] current_origin;
    reg [4:0] current_available;
    reg [31:0] current_transaction, current_context, current_source, current_destination;
    reg [11:0] current_error;
    reg [31:0] current_expected;
    reg current_expected_available;
    generate
        if (ENABLE_OBS) begin : g_obs_dec
            always @* begin
                current_code=8'd0;
                current_origin=2'd0;
                current_available=5'd0;
                current_transaction=32'd0;
                current_context=32'd0;
                current_source=32'd0;
                current_destination=32'd0;
                current_error=12'd0;
                current_expected=32'd0;
                current_expected_available=1'b0;
                if (cfg_packet_bad) begin
                    current_code=8'd1;
                    current_origin=2'd1;
                    current_available=5'h01;
                    current_transaction=cfg_tag;
                end else if (session_packet_bad) begin
                    current_code=8'd2;
                    current_origin=2'd1;
                    current_available=5'h0f;
                    current_transaction=session_setup[63:32];
                    current_context=session_setup[159:128];
                    current_source=session_setup[31:0];
                    current_destination=session_setup[191:160];
                end else if (live_owner_bad) begin
                    current_code=8'd3;
                    current_origin=2'd2;
                    current_available=5'h1f;
                    current_transaction=t_q;
                    current_context=setup_q[159:128];
                    current_source=j_q;
                    current_destination=setup_q[191:160];
                    current_expected=t_q;
                    current_expected_available=1'b1;
                    if (((phase_q==GATHER)||reserved_q) && reservation_mismatch) begin
                        current_transaction=reservation_tag;
                        current_expected=j_q;
                    end
                end else if (source_bad) begin
                    current_code=8'd4;
                    current_origin=2'd3;
                    current_available=5'h05;
                    current_transaction=hub_rsp_tag;
                    current_source=hub_rsp_tag;
                    current_expected=active_q ? j_q : 32'd0;
                    current_expected_available=active_q;
                    if (active_q && (hub_rsp_tag==j_q)) begin
                        current_available=5'h1f;
                        current_context=setup_q[159:128];
                        current_destination=setup_q[191:160];
                    end
                end else if (old_reply_bad) begin
                    current_code=8'd5;
                    current_origin=2'd3;
                    current_available=5'h05;
                    current_transaction=state_old_tag;
                    current_source=state_old_tag;
                    current_expected=active_q ? j_q : 32'd0;
                    current_expected_available=active_q;
                    if (active_q && (state_old_tag==j_q)) begin
                        current_available=5'h1f;
                        current_context=setup_q[159:128];
                        current_destination=setup_q[191:160];
                    end
                end else if (rq_record_bad || rq_error_bad) begin
                    current_code=rq_record_bad ? 8'd6 : 8'd7;
                    current_origin=2'd3;
                    current_available=(active_q && rq_record_match) ? 5'h1f : 5'h0f;
                    current_transaction=rq_rsp_metadata[31:0];
                    current_context=rq_rsp_metadata[63:32];
                    current_source=rq_rsp_metadata[127:96];
                    current_destination=rq_rsp_metadata[95:64];
                    current_expected=active_q ? t_q : 32'd0;
                    current_expected_available=active_q;
                    if (!rq_record_bad) current_error=live_rq_error;
                end else if (lif_coherence_bad) begin
                    current_code=8'd8;
                    current_origin=2'd3;
                    current_expected=known_lif_slot ? j_q : 32'd0;
                    current_expected_available=known_lif_slot;
                    // A coherence flag without a mappable original output has no
                    // literal transaction/owner fields: do not invent an RQ lookup.
                    if (lif_out_valid && known_lif_slot && (lif_out_tag==j_q)) begin
                        current_available=5'h1f;
                        current_transaction=lif_out_tag;
                        current_context=setup_q[159:128];
                        current_source=lif_out_tag;
                        current_destination=setup_q[191:160];
                    end
                end else if (lif_record_bad || lif_error_bad) begin
                    current_code=lif_record_bad ? 8'd9 : 8'd10;
                    current_origin=2'd3;
                    current_available=5'h05;
                    current_transaction=lif_out_tag;
                    current_source=lif_out_tag;
                    current_expected=known_lif_slot ? j_q : 32'd0;
                    current_expected_available=known_lif_slot;
                    if (known_lif_slot && (lif_out_tag==j_q)) begin
                        current_available=5'h1f;
                        current_context=setup_q[159:128];
                        current_destination=setup_q[191:160];
                    end
                    if (!lif_record_bad) current_error=live_lif_error;
                end
            end
        end else begin : g_obs_stub
            always @* begin
                current_code=8'd0;
                current_origin=2'd0;
                current_available=5'd0;
                current_transaction=32'd0;
                current_context=32'd0;
                current_source=32'd0;
                current_destination=32'd0;
                current_error=12'd0;
                current_expected=32'd0;
                current_expected_available=1'b0;
            end
        end
    endgenerate
    assign obs_current_code=current_code;
    assign obs_record_origin=current_origin;
    assign obs_record_available=current_available;
    assign obs_transaction_tag=current_transaction;
    assign obs_context_tag=current_context;
    assign obs_source_tag=current_source;
    assign obs_destination_tag=current_destination;
    assign obs_lane_error=current_error;
    assign obs_expected_tag=current_expected;
    assign obs_expected_tag_available=current_expected_available;

    // Public control handshakes are final guarded. Private endpoint packets
    // stay pre-kill; their physical/public final guards belong to the parent.
    assign cfg_ready=candidate_cfg_ready && join_other_ok_k && !rq_obs_bad_w;
    assign session_ready=candidate_session_ready && join_other_ok_k && !rq_obs_bad_w;
    assign done_valid=candidate_done_valid && join_other_ok_k && !rq_obs_bad_w;
    assign done_setup=setup_q;
    assign done_count=count_q;
    wire cfg_fire=cfg_valid && cfg_ready;
    wire session_fire=session_valid && session_ready;
    wire done_fire=done_valid && done_ready;
    wire source_req_fire=candidate_source_req_fire && hub_dense_req_ready;
    wire source_capture=candidate_source_capture && hub_rsp_valid;
    wire state_leg_fire=state_req_valid && state_candidate_req_ready && state_req_ready;
    wire rq_leg_fire=candidate_rq_admit && rq_req_ready;
    wire old_capture=candidate_old_capture && state_old_valid;
    wire rq_lif_fire=candidate_lif_admit && rq_rsp_valid && rq_rsp_ready;
    wire actual_state_ack=state_update_valid && state_update_ready;
    wire actual_spike_ack=spike_valid && spike_ready;
    wire actual_lif_ack=lif_out_valid && lif_out_ready;
    wire unanimous_retire=actual_state_ack && actual_spike_ack && actual_lif_ack;
    wire retire_fire=candidate_retire && unanimous_retire && !effective_kill;
    assign retire_pulse=retire_fire;

    generate
        if (CFG_PASS_THROUGH) begin : g_cfg_pass
            assign cfg_active_w = cfg_values;
        end else begin : g_cfg_reg
            reg [2943:0] cfg_values_q;
            always @(posedge clk) begin
                if (!rst_n)
                    cfg_values_q <= 2944'd0;
                else if (private_run && !effective_kill && cfg_fire)
                    cfg_values_q <= cfg_values;
            end
            assign cfg_active_w = cfg_values_q;
        end
    endgenerate

    // These are raw retained aliases, not operational public ACKs. They do
    // not become false merely because current K suppresses an endpoint.
    // Setup/config payload aliases are meaningful only with owner_active /
    // owner_cfg_valid; their payload bits may be uninitialized after reset.
    assign owner_cfg_valid=cfg_valid_q;
    assign owner_cfg_tag=cfg_tag_q;
    assign owner_active=active_q;
    assign owner_phase=phase_q;
    assign owner_setup=setup_q;
    assign owner_group=group_q;
    assign owner_pixel=pixel_q;
    assign owner_count=count_q;
    assign owner_j=j_q;
    assign owner_t=t_q;
    assign owner_lane_mask=lane_mask;
    assign owner_reference_bundle=held_reference;
    assign owner_reference_available=setup_q[871:865];
    assign owner_reference_valid=setup_q[872];
    assign current_valid=current_valid_q;
    assign current_s8_96=current_q;
    assign old_held=old_held_q;
    assign old_state=old_q;
    assign state_leg_sent=state_sent_q;
    assign rq_leg_sent=rq_sent_q;
    assign reserved=reserved_q;
    assign busy=active_q;
    assign empty=(phase_q==IDLE) && !current_valid_q && !old_held_q
        && !state_sent_q && !rq_sent_q && !reserved_q && !lif_admitted_q;
    assign fault=rst_n && effective_kill;
    assign diagnostic_valid=diagnostic_valid_q;
    assign diagnostic_code=diagnostic_code_q;
    assign diagnostic_tag=diagnostic_tag_q;
    assign diagnostic_expected_tag=diagnostic_expected_q;

    // One common reset clears validity/control only. Config, setup, current
    // and old-state payloads are deliberately not zeroized or rolled back.
    // 2026-11-10 (Q5): synchronous active-low reset like every other block;
    // outputs are already gated by rst_n through private_run and fault.
    always @(posedge clk) begin
        if (!rst_n) begin
            phase_q<=IDLE;
            cfg_valid_q<=1'b0;
            group_q<=3'd0;
            pixel_q<=10'd0;
            count_q<=13'd0;
            j_q<=32'd0;
            t_q<=32'd0;
            current_valid_q<=1'b0;
            old_held_q<=1'b0;
            state_sent_q<=1'b0;
            rq_sent_q<=1'b0;
            reserved_q<=1'b0;
            lif_admitted_q<=1'b0;
            atomic_mismatch_q<=1'b0;
            sticky_q<=1'b0;
            diagnostic_valid_q<=1'b0;
            diagnostic_code_q<=8'd0;
            diagnostic_tag_q<=32'd0;
            diagnostic_expected_q<=32'd0;
        end else begin
            // Own first cause may be captured on the same first-K edge.
            // F/sticky stop this exception; no semantic record is released.
            if (!external_failed && !sticky_q && local_cause) begin
                sticky_q<=1'b1;
                diagnostic_valid_q<=1'b1;
                diagnostic_code_q<=current_code;
                diagnostic_tag_q<=current_transaction;
                diagnostic_expected_q<=current_expected;
            end
            if (private_run && !effective_kill) begin
                if (cfg_fire) begin
                    cfg_valid_q<=1'b1;
                    cfg_tag_q<=cfg_tag;
                end
                if (session_fire) begin
                    setup_q<=session_setup;
                    group_q<=3'd0;
                    pixel_q<=10'd0;
                    count_q<=13'd0;
                    j_q<=session_setup[31:0];
                    t_q<=session_setup[63:32];
                    current_valid_q<=1'b0;
                    old_held_q<=1'b0;
                    state_sent_q<=1'b0;
                    rq_sent_q<=1'b0;
                    reserved_q<=1'b0;
                    lif_admitted_q<=1'b0;
                    phase_q<=GATHER;
                end else begin
                    case (phase_q)
                        GATHER: begin
                            if (source_req_fire) begin
                                reserved_q<=1'b1;
                                phase_q<=SOURCE_WAIT;
                            end
                        end
                        SOURCE_WAIT: begin
                            if (source_capture) begin
                                current_q<=gathered_current;
                                current_valid_q<=1'b1;
                                phase_q<=LEGS;
                            end
                        end
                        LEGS: begin
                            if (state_leg_fire) state_sent_q<=1'b1;
                            if (rq_leg_fire) rq_sent_q<=1'b1;
                            if ((state_sent_q || state_leg_fire)
                                &&(rq_sent_q || rq_leg_fire)) phase_q<=JOIN;
                        end
                        JOIN: begin
                            if (rq_lif_fire) begin
                                lif_admitted_q<=1'b1;
                                phase_q<=LIF_WAIT;
                            end
                        end
                        LIF_WAIT: begin
                            // Registered promise monitor only: no actual
                            // ACK -> current observation/capacity feedback.
                            if (candidate_retire && !unanimous_retire)
                                atomic_mismatch_q<=1'b1;
                            if (retire_fire) begin
                                count_q<=count_q+13'd1;
                                current_valid_q<=1'b0;
                                old_held_q<=1'b0;
                                state_sent_q<=1'b0;
                                rq_sent_q<=1'b0;
                                reserved_q<=1'b0;
                                lif_admitted_q<=1'b0;
                                if (count_q==13'd5759) begin
                                    phase_q<=DONE;
                                end else begin
                                    j_q<=j_q+32'd1;
                                    t_q<=t_q+32'd1;
                                    if (pixel_q==10'd959) begin
                                        pixel_q<=10'd0;
                                        group_q<=group_q+3'd1;
                                    end else begin
                                        pixel_q<=pixel_q+10'd1;
                                    end
                                    phase_q<=GATHER;
                                end
                            end
                        end
                        DONE: begin
                            if (done_fire) phase_q<=IDLE;
                        end
                        default: begin end
                    endcase
                    if (old_capture) begin
                        // A tail is canonical zero regardless raw RAM DO.
                        old_q<=group_q==3'd5 ? {128'd0,state_old_state[63:0]}
                            : state_old_state;
                        old_held_q<=1'b1;
                    end
                end
            end
        end
    end
endmodule
