// P10 variant of canonical eits_spike_store / eits_spike_store_core (adds ENABLE_OBS, removes syn_keep XNOR tree).
// C3 M1B106 native wrapper: exactly four full 1024x16 DPB primitives.
// Core PUBLIC105 ports are passed literally; only actual native ports are local.
// Collision observes ORIGINAL pre-kill candidate write/read addresses.
// READ_MODE0 has no extra output stage; reset never initializes RAM contents.
module eits_p10_spike_store #(
    parameter GLOBAL_GUARD = 1'b0,
    parameter ENABLE_OBS = 1'b1
) (
    input wire clk,
    input wire rst_n,
    input wire guard_failed,
    input wire guard_kill,
    input wire ctl_valid,
    input wire [1:0] ctl_op,
    input wire [31:0] ctl_tag,
    input wire [63:0] ctl_physical_lease,
    input wire [63:0] ctl_job,
    input wire [31:0] ctl_bank_corr,
    input wire [31:0] ctl_claim,
    input wire [839:0] ctl_frame_config,
    input wire ctl_registry_valid,
    input wire ctl_layout_valid,
    input wire ctl_backend_done,
    input wire ctl_backend_error,
    input wire [31:0] ctl_backend_useful_bytes,
    input wire ctl_external_refs_zero,
    output wire ctl_ready,
    output wire candidate_ctl_ready,
    input wire ctl_rsp_ready,
    output wire ctl_rsp_valid,
    output wire candidate_ctl_rsp_valid,
    output wire [1:0] ctl_rsp_op,
    output wire [31:0] ctl_rsp_tag,
    output wire [63:0] ctl_rsp_physical_lease,
    output wire [63:0] ctl_rsp_job,
    output wire [31:0] ctl_rsp_bank_corr,
    output wire [31:0] ctl_rsp_claim,
    input wire spike_valid,
    input wire [31:0] spike_tag,
    input wire [2:0] spike_group,
    input wire [9:0] spike_pixel,
    input wire [11:0] spike_lane_mask,
    input wire [11:0] spike_value,
    input wire [11:0] spike_saturated,
    input wire [11:0] spike_error,
    input wire [63:0] spike_lease,
    input wire [63:0] spike_job,
    input wire [31:0] spike_claim,
    input wire [31:0] spike_cfg_tag,
    input wire [31:0] spike_context_tag,
    input wire [31:0] spike_destination_tag,
    input wire [511:0] spike_reference_bundle,
    input wire [6:0] spike_reference_available,
    input wire spike_reference_valid,
    output wire spike_ready,
    output wire candidate_spike_ready,
    input wire drain_valid,
    input wire [31:0] drain_tag,
    input wire [11:0] drain_word_index,
    input wire [63:0] drain_physical_lease,
    input wire [63:0] drain_job,
    input wire [31:0] drain_bank_corr,
    input wire [31:0] drain_claim,
    output wire drain_ready,
    output wire candidate_drain_ready,
    input wire read_rsp_ready,
    output wire read_rsp_valid,
    output wire candidate_read_rsp_valid,
    output wire [15:0] read_rsp_data,
    output wire [235:0] read_rsp_metadata,
    output wire owner_valid,
    output wire [3:0] owner_phase,
    output wire [839:0] owner_frame_config,
    output wire [63:0] owner_lease,
    output wire [63:0] owner_job,
    output wire [31:0] owner_claim,
    output wire [63:0] owner_physical_lease,
    output wire [31:0] owner_bank_corr,
    output wire [12:0] accepted_vectors,
    output wire [11:0] native_words_written,
    output wire [11:0] drain_words_issued,
    output wire [11:0] drain_words_acked,
    output wire [1:0] credits_used,
    output wire flush_busy,
    output wire packed_complete,
    output wire ddr_committed,
    output wire fault,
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
    output wire obs_reference_valid,
    output wire [6:0] obs_reference_available,
    output wire [511:0] obs_reference_bundle,
    output wire diagnostic_valid,
    output wire [7:0] diagnostic_code,
    output wire [31:0] diagnostic_tag,
    output wire [3:0] candidate_native_a_ce,
    output wire [3:0] candidate_native_a_write_enable,
    output wire [39:0] candidate_native_a_row,
    output wire [7:0] candidate_native_a_byte_enable,
    output wire [63:0] candidate_native_a_write_data,
    output wire [3:0] candidate_native_b_ce,
    output wire [39:0] candidate_native_b_row
);

    wire [63:0] native_b_read_data;
    wire [3:0] native_collision;
    wire [3:0] native_a_ce;
    wire [3:0] native_a_write_enable;
    wire [39:0] native_a_row;
    wire [7:0] native_a_byte_enable;
    wire [63:0] native_a_write_data;
    wire [3:0] native_b_ce;
    wire [39:0] native_b_row;

    eits_p10_spike_store_core #(.GLOBAL_GUARD(GLOBAL_GUARD), .ENABLE_OBS(ENABLE_OBS)) u_core (
        .clk(clk),
        .rst_n(rst_n),
        .guard_failed(guard_failed),
        .guard_kill(guard_kill),
        .ctl_valid(ctl_valid),
        .ctl_op(ctl_op),
        .ctl_tag(ctl_tag),
        .ctl_physical_lease(ctl_physical_lease),
        .ctl_job(ctl_job),
        .ctl_bank_corr(ctl_bank_corr),
        .ctl_claim(ctl_claim),
        .ctl_frame_config(ctl_frame_config),
        .ctl_registry_valid(ctl_registry_valid),
        .ctl_layout_valid(ctl_layout_valid),
        .ctl_backend_done(ctl_backend_done),
        .ctl_backend_error(ctl_backend_error),
        .ctl_backend_useful_bytes(ctl_backend_useful_bytes),
        .ctl_external_refs_zero(ctl_external_refs_zero),
        .ctl_ready(ctl_ready),
        .candidate_ctl_ready(candidate_ctl_ready),
        .ctl_rsp_ready(ctl_rsp_ready),
        .ctl_rsp_valid(ctl_rsp_valid),
        .candidate_ctl_rsp_valid(candidate_ctl_rsp_valid),
        .ctl_rsp_op(ctl_rsp_op),
        .ctl_rsp_tag(ctl_rsp_tag),
        .ctl_rsp_physical_lease(ctl_rsp_physical_lease),
        .ctl_rsp_job(ctl_rsp_job),
        .ctl_rsp_bank_corr(ctl_rsp_bank_corr),
        .ctl_rsp_claim(ctl_rsp_claim),
        .spike_valid(spike_valid),
        .spike_tag(spike_tag),
        .spike_group(spike_group),
        .spike_pixel(spike_pixel),
        .spike_lane_mask(spike_lane_mask),
        .spike_value(spike_value),
        .spike_saturated(spike_saturated),
        .spike_error(spike_error),
        .spike_lease(spike_lease),
        .spike_job(spike_job),
        .spike_claim(spike_claim),
        .spike_cfg_tag(spike_cfg_tag),
        .spike_context_tag(spike_context_tag),
        .spike_destination_tag(spike_destination_tag),
        .spike_reference_bundle(spike_reference_bundle),
        .spike_reference_available(spike_reference_available),
        .spike_reference_valid(spike_reference_valid),
        .spike_ready(spike_ready),
        .candidate_spike_ready(candidate_spike_ready),
        .drain_valid(drain_valid),
        .drain_tag(drain_tag),
        .drain_word_index(drain_word_index),
        .drain_physical_lease(drain_physical_lease),
        .drain_job(drain_job),
        .drain_bank_corr(drain_bank_corr),
        .drain_claim(drain_claim),
        .drain_ready(drain_ready),
        .candidate_drain_ready(candidate_drain_ready),
        .read_rsp_ready(read_rsp_ready),
        .read_rsp_valid(read_rsp_valid),
        .candidate_read_rsp_valid(candidate_read_rsp_valid),
        .read_rsp_data(read_rsp_data),
        .read_rsp_metadata(read_rsp_metadata),
        .owner_valid(owner_valid),
        .owner_phase(owner_phase),
        .owner_frame_config(owner_frame_config),
        .owner_lease(owner_lease),
        .owner_job(owner_job),
        .owner_claim(owner_claim),
        .owner_physical_lease(owner_physical_lease),
        .owner_bank_corr(owner_bank_corr),
        .accepted_vectors(accepted_vectors),
        .native_words_written(native_words_written),
        .drain_words_issued(drain_words_issued),
        .drain_words_acked(drain_words_acked),
        .credits_used(credits_used),
        .flush_busy(flush_busy),
        .packed_complete(packed_complete),
        .ddr_committed(ddr_committed),
        .fault(fault),
        .obs_W(obs_W),
        .obs_O(obs_O),
        .obs_local_sticky(obs_local_sticky),
        .obs_current_code(obs_current_code),
        .obs_record_origin(obs_record_origin),
        .obs_record_available(obs_record_available),
        .obs_transaction_tag(obs_transaction_tag),
        .obs_context_tag(obs_context_tag),
        .obs_source_tag(obs_source_tag),
        .obs_destination_tag(obs_destination_tag),
        .obs_lane_error(obs_lane_error),
        .obs_expected_tag(obs_expected_tag),
        .obs_expected_tag_available(obs_expected_tag_available),
        .obs_reference_valid(obs_reference_valid),
        .obs_reference_available(obs_reference_available),
        .obs_reference_bundle(obs_reference_bundle),
        .diagnostic_valid(diagnostic_valid),
        .diagnostic_code(diagnostic_code),
        .diagnostic_tag(diagnostic_tag),
        .candidate_native_a_ce(candidate_native_a_ce),
        .candidate_native_a_write_enable(candidate_native_a_write_enable),
        .candidate_native_a_row(candidate_native_a_row),
        .candidate_native_a_byte_enable(candidate_native_a_byte_enable),
        .candidate_native_a_write_data(candidate_native_a_write_data),
        .candidate_native_b_ce(candidate_native_b_ce),
        .candidate_native_b_row(candidate_native_b_row),
        .native_b_read_data(native_b_read_data),
        .native_collision(native_collision),
        .native_a_ce(native_a_ce),
        .native_a_write_enable(native_a_write_enable),
        .native_a_row(native_a_row),
        .native_a_byte_enable(native_a_byte_enable),
        .native_a_write_data(native_a_write_data),
        .native_b_ce(native_b_ce),
        .native_b_row(native_b_row)
    );

    genvar unit;
    generate
        for (unit=0; unit<4; unit=unit+1) begin : g_native_unit
            wire [15:0] unused_a_read_data;
            assign native_collision[unit]=candidate_native_a_ce[unit]
                && candidate_native_a_write_enable[unit] && candidate_native_b_ce[unit]
                && (candidate_native_a_row[unit*10 +: 10]
                    ==candidate_native_b_row[unit*10 +: 10]);
            DPB #(
                .READ_MODE0(1'b0), .READ_MODE1(1'b0),
                .WRITE_MODE0(2'b00), .WRITE_MODE1(2'b00),
                .BIT_WIDTH_0(16), .BIT_WIDTH_1(16),
                .BLK_SEL_0(3'b000), .BLK_SEL_1(3'b000),
                .RESET_MODE("SYNC")
            ) u_spike_dpb (
                .DOA(unused_a_read_data),
                .DOB(native_b_read_data[unit*16 +: 16]),
                .DIA(native_a_write_data[unit*16 +: 16]), .DIB(16'd0),
                .BLKSELA(3'b000), .BLKSELB(3'b000),
                .ADA({native_a_row[unit*10 +: 10],2'b00,
                      native_a_byte_enable[unit*2 +: 2]}),
                .ADB({native_b_row[unit*10 +: 10],4'b0000}),
                .WREA(native_a_write_enable[unit]), .WREB(1'b0),
                .CLKA(clk), .CLKB(clk),
                .CEA(native_a_ce[unit]), .CEB(native_b_ce[unit]),
                .OCEA(1'b1), .OCEB(1'b1),
                .RESETA(!rst_n), .RESETB(!rst_n)
            );
        end
    endgenerate
endmodule

// C3 M1B106 dedicated S1 frame store, native-port-only implementation.
// One physical 8192-byte owner; 7680 semantic bytes and 512 reserved padding.
// Logical destination lease != physical bank generation. Parent certificates
// bind full frame/numeric/layout/DDR provenance and retain it through retire.
// Defined binary inputs after common reset; failed sessions are reset-only.
// Raw candidates/validation NEVER consume current K or final public ACKs.
// Integrated parent selects GLOBAL_GUARD=1 and guards every physical endpoint.
// No RAM, numeric child, DDR engine, ping-pong, RMW or payload zeroization.
module eits_p10_spike_store_core #(
    parameter GLOBAL_GUARD = 1'b0,
    parameter ENABLE_OBS = 1'b1
) (
    input wire clk,
    input wire rst_n,
    input wire guard_failed,
    input wire guard_kill,
    input wire ctl_valid,
    input wire [1:0] ctl_op,
    input wire [31:0] ctl_tag,
    input wire [63:0] ctl_physical_lease,
    input wire [63:0] ctl_job,
    input wire [31:0] ctl_bank_corr,
    input wire [31:0] ctl_claim,
    input wire [839:0] ctl_frame_config,
    input wire ctl_registry_valid,
    input wire ctl_layout_valid,
    input wire ctl_backend_done,
    input wire ctl_backend_error,
    input wire [31:0] ctl_backend_useful_bytes,
    input wire ctl_external_refs_zero,
    output wire ctl_ready,
    output wire candidate_ctl_ready,
    input wire ctl_rsp_ready,
    output wire ctl_rsp_valid,
    output wire candidate_ctl_rsp_valid,
    output wire [1:0] ctl_rsp_op,
    output wire [31:0] ctl_rsp_tag,
    output wire [63:0] ctl_rsp_physical_lease,
    output wire [63:0] ctl_rsp_job,
    output wire [31:0] ctl_rsp_bank_corr,
    output wire [31:0] ctl_rsp_claim,
    input wire spike_valid,
    input wire [31:0] spike_tag,
    input wire [2:0] spike_group,
    input wire [9:0] spike_pixel,
    input wire [11:0] spike_lane_mask,
    input wire [11:0] spike_value,
    input wire [11:0] spike_saturated,
    input wire [11:0] spike_error,
    input wire [63:0] spike_lease,
    input wire [63:0] spike_job,
    input wire [31:0] spike_claim,
    input wire [31:0] spike_cfg_tag,
    input wire [31:0] spike_context_tag,
    input wire [31:0] spike_destination_tag,
    input wire [511:0] spike_reference_bundle,
    input wire [6:0] spike_reference_available,
    input wire spike_reference_valid,
    output wire spike_ready,
    output wire candidate_spike_ready,
    input wire drain_valid,
    input wire [31:0] drain_tag,
    input wire [11:0] drain_word_index,
    input wire [63:0] drain_physical_lease,
    input wire [63:0] drain_job,
    input wire [31:0] drain_bank_corr,
    input wire [31:0] drain_claim,
    output wire drain_ready,
    output wire candidate_drain_ready,
    input wire read_rsp_ready,
    output wire read_rsp_valid,
    output wire candidate_read_rsp_valid,
    output wire [15:0] read_rsp_data,
    output wire [235:0] read_rsp_metadata,
    output wire owner_valid,
    output wire [3:0] owner_phase,
    output wire [839:0] owner_frame_config,
    output wire [63:0] owner_lease,
    output wire [63:0] owner_job,
    output wire [31:0] owner_claim,
    output wire [63:0] owner_physical_lease,
    output wire [31:0] owner_bank_corr,
    output wire [12:0] accepted_vectors,
    output wire [11:0] native_words_written,
    output wire [11:0] drain_words_issued,
    output wire [11:0] drain_words_acked,
    output wire [1:0] credits_used,
    output wire flush_busy,
    output wire packed_complete,
    output wire ddr_committed,
    output wire fault,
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
    output wire obs_reference_valid,
    output wire [6:0] obs_reference_available,
    output wire [511:0] obs_reference_bundle,
    output wire diagnostic_valid,
    output wire [7:0] diagnostic_code,
    output wire [31:0] diagnostic_tag,
    output wire [3:0] candidate_native_a_ce,
    output wire [3:0] candidate_native_a_write_enable,
    output wire [39:0] candidate_native_a_row,
    output wire [7:0] candidate_native_a_byte_enable,
    output wire [63:0] candidate_native_a_write_data,
    output wire [3:0] candidate_native_b_ce,
    output wire [39:0] candidate_native_b_row,
    input wire [63:0] native_b_read_data,
    input wire [3:0] native_collision,
    output wire [3:0] native_a_ce,
    output wire [3:0] native_a_write_enable,
    output wire [39:0] native_a_row,
    output wire [7:0] native_a_byte_enable,
    output wire [63:0] native_a_write_data,
    output wire [3:0] native_b_ce,
    output wire [39:0] native_b_row
);

    localparam [3:0] FREE=4'd0, CLAIM_WAIT=4'd1, FILL=4'd2, FULL=4'd3,
        SEAL_WAIT=4'd4, DRAIN=4'd5, WAIT_DDR=4'd6, RETIRE_WAIT=4'd7,
        RETIRED=4'd8, RELEASE_WAIT=4'd9;
    localparam [1:0] C_CLAIM=2'd0, C_SEAL=2'd1, C_RETIRE=2'd2, C_RELEASE=2'd3;
    reg [3:0] phase_q;
    reg published_q;
    reg [839:0] frame_q;
    reg [63:0] physical_lease_q;
    reg [31:0] bank_corr_q;
    reg reply_valid_q;
    reg [225:0] reply_q;
    reg [2:0] group_q;
    reg [9:0] pixel_q;
    reg [31:0] j_q;
    reg [12:0] accepted_q;
    reg [11:0] written_q, issued_q, acked_q;
    reg flush_q;
    reg [2:0] flush_group_q;
    reg [5:0] flush_k_q;
    reg [3:0] flush_lane_q;
    reg [191:0] packer_q;
    reg pending_valid_q;
    reg [235:0] pending_q;
    reg [251:0] fifo0_q, fifo1_q;
    reg fifo_read_q, fifo_write_q;
    reg [1:0] fifo_count_q;
    reg sticky_q, diagnostic_valid_q;
    reg [7:0] diagnostic_code_q;
    reg [31:0] diagnostic_tag_q;

    wire external_failed=GLOBAL_GUARD && guard_failed;
    wire external_kill=GLOBAL_GUARD && guard_kill;
    wire private_run=rst_n && !sticky_q && !external_failed;
    wire claimed=(phase_q!=FREE);
    wire [511:0] held_reference=frame_q[831:320];
    wire [511:0] literal_reference=ctl_frame_config[831:320];
    wire [6:0] literal_available=ctl_frame_config[838:832];
    wire [511:0] masked_literal_reference={32'd0,
        (literal_available[6] ? literal_reference[479:448] : 32'd0),
        (literal_available[5] ? literal_reference[447:352] : 96'd0),
        (literal_available[4] ? literal_reference[351:288] : 64'd0),
        (literal_available[3] ? literal_reference[287:224] : 64'd0),
        (literal_available[2] ? literal_reference[223:160] : 64'd0),
        (literal_available[1] ? literal_reference[159:96] : 64'd0),
        (literal_available[0] ? literal_reference[95:0] : 96'd0)};
    wire [12:0] references={1'b0,issued_q}-{1'b0,acked_q};
    wire [2:0] occupancy={1'b0,fifo_count_q}+{2'd0,pending_valid_q};
    wire [251:0] fifo_head=fifo_read_q ? fifo1_q : fifo0_q;
    wire raw_fifo_valid=(fifo_count_q!=2'd0);
    assign candidate_ctl_ready=private_run && !reply_valid_q;
    wire candidate_ctl_fire=ctl_valid && candidate_ctl_ready;
    assign candidate_ctl_rsp_valid=private_run && reply_valid_q;
    assign candidate_read_rsp_valid=private_run && raw_fifo_valid;
    wire raw_pop=candidate_read_rsp_valid && read_rsp_ready;
    wire raw_space=(fifo_count_q<2'd2)||raw_pop;
    wire raw_pending_push=private_run && pending_valid_q && raw_space;
    wire pending_credit=!pending_valid_q||raw_pending_push;

    // CLAIM keeps all logical reference bits and physical generation bits.
    // Only unavailable logical sourceB and reserved fields must be zero.
    wire [32:0] last_j={1'b0,ctl_frame_config[31:0]}+33'd5759;
    wire [32:0] last_drain_tag={1'b0,ctl_frame_config[319:288]}+33'd3839;
    wire [31:0] unused_last_j_low=last_j[31:0];
    wire [31:0] unused_last_drain_tag_low=last_drain_tag[31:0];
    wire claim_schema_bad=!ctl_registry_valid||!ctl_layout_valid
        ||!ctl_frame_config[839]||(literal_available!=7'h77)
        ||(literal_reference[287:224]!=64'd0)
        ||(literal_reference[511:480]!=32'd0)
        ||(literal_reference[95:0]!=literal_reference[447:352])
        ||(literal_reference[159:96]!=ctl_frame_config[159:96])
        ||(literal_reference[479:448]!=ctl_frame_config[191:160])
        ||(literal_reference[351:288]!=ctl_frame_config[95:32])
        ||(ctl_job!=ctl_frame_config[159:96])
        ||(ctl_claim!=ctl_frame_config[191:160])
        ||last_j[32]||last_drain_tag[32];
    wire control_key_match=claimed && (ctl_physical_lease==physical_lease_q)
        &&(ctl_job==frame_q[159:96])&&(ctl_bank_corr==bank_corr_q)
        &&(ctl_claim==frame_q[191:160]);
    reg control_phase_bad;
    always @* begin
        control_phase_bad=1'b0;
        case (ctl_op)
            C_CLAIM: control_phase_bad=(phase_q!=FREE)||(references!=13'd0);
            C_SEAL: control_phase_bad=!control_key_match||(phase_q!=FULL)
                ||(written_q!=12'd3840)||(accepted_q!=13'd5760)
                ||flush_q||(references!=13'd0);
            C_RETIRE: control_phase_bad=!control_key_match||(phase_q!=WAIT_DDR)
                ||(issued_q!=12'd3840)||(acked_q!=12'd3840)||(references!=13'd0);
            C_RELEASE: control_phase_bad=!control_key_match||(phase_q!=RETIRED)
                ||(references!=13'd0);
            default: control_phase_bad=1'b1;
        endcase
    end
    wire bad_claim=candidate_ctl_fire && (ctl_op==C_CLAIM) && claim_schema_bad;
    wire bad_control=candidate_ctl_fire && control_phase_bad;
    wire bad_certificate=candidate_ctl_fire
        &&(((ctl_op==C_RETIRE)&&(!ctl_backend_done||ctl_backend_error
                ||(ctl_backend_useful_bytes!=32'd7680)))
            ||((ctl_op==C_RELEASE)&&!ctl_external_refs_zero));

    wire data_eligible=private_run && !candidate_ctl_fire;
    wire [11:0] expected_mask=(group_q==3'd5) ? 12'h00f : 12'hfff;
    wire spike_key_match;
    genvar spike_key_pair_index;
    genvar spike_key_reduce1_index;
    genvar spike_key_reduce2_index;
    genvar spike_key_reduce3_index;
    genvar spike_key_reduce4_index;
    generate
        if (1'b1) begin : g_spike_key_tree
            wire [775:0] literal_key={spike_lease,spike_job,spike_claim,
                spike_cfg_tag,spike_context_tag,spike_destination_tag,
                spike_reference_bundle,spike_reference_available,spike_reference_valid};
            wire [775:0] held_key={frame_q[95:32],frame_q[159:96],frame_q[191:160],
                frame_q[223:192],frame_q[255:224],frame_q[287:256],
                held_reference,frame_q[838:832],frame_q[839]};
            wire [387:0] pair_equal;
            (* syn_keep = 1 *) wire [96:0] reduce1;
            wire [24:0] reduce2;
            wire [6:0] reduce3;
            wire [1:0] reduce4;
            for (spike_key_pair_index=0;spike_key_pair_index<388;
                 spike_key_pair_index=spike_key_pair_index+1) begin : g_pair
                assign pair_equal[spike_key_pair_index]=
                    (literal_key[spike_key_pair_index*2] ~^ held_key[spike_key_pair_index*2])
                    &(literal_key[spike_key_pair_index*2+1] ~^ held_key[spike_key_pair_index*2+1]);
            end
            for (spike_key_reduce1_index=0;spike_key_reduce1_index<97;
                 spike_key_reduce1_index=spike_key_reduce1_index+1) begin : g_reduce1
                assign reduce1[spike_key_reduce1_index]=&pair_equal[spike_key_reduce1_index*4 +: 4];
            end
            for (spike_key_reduce2_index=0;spike_key_reduce2_index<25;
                 spike_key_reduce2_index=spike_key_reduce2_index+1) begin : g_reduce2
                if (spike_key_reduce2_index<24) begin : g_four
                    assign reduce2[spike_key_reduce2_index]=&reduce1[spike_key_reduce2_index*4 +: 4];
                end else begin : g_one
                    assign reduce2[spike_key_reduce2_index]=reduce1[96];
                end
            end
            for (spike_key_reduce3_index=0;spike_key_reduce3_index<7;
                 spike_key_reduce3_index=spike_key_reduce3_index+1) begin : g_reduce3
                if (spike_key_reduce3_index<6) begin : g_four
                    assign reduce3[spike_key_reduce3_index]=&reduce2[spike_key_reduce3_index*4 +: 4];
                end else begin : g_one
                    assign reduce3[spike_key_reduce3_index]=reduce2[24];
                end
            end
            for (spike_key_reduce4_index=0;spike_key_reduce4_index<2;
                 spike_key_reduce4_index=spike_key_reduce4_index+1) begin : g_reduce4
                if (spike_key_reduce4_index==0) begin : g_four
                    assign reduce4[spike_key_reduce4_index]=&reduce3[3:0];
                end else begin : g_three
                    assign reduce4[spike_key_reduce4_index]=&reduce3[6:4];
                end
            end
            assign spike_key_match=claimed&&(&reduce4);
        end else begin : g_spike_key_legacy
            assign spike_key_match=claimed && (spike_lease==frame_q[95:32])
                &&(spike_job==frame_q[159:96])&&(spike_claim==frame_q[191:160])
                &&(spike_cfg_tag==frame_q[223:192])&&(spike_context_tag==frame_q[255:224])
                &&(spike_destination_tag==frame_q[287:256])
                &&(spike_reference_bundle==held_reference)
                &&(spike_reference_available==frame_q[838:832])
                &&(spike_reference_valid==frame_q[839]);
        end
    endgenerate
    wire bad_spike_owner=data_eligible && spike_valid
        &&(!spike_key_match||((phase_q!=CLAIM_WAIT)&&(phase_q!=FILL))
            ||(accepted_q>=13'd5760));
    wire bad_spike_order=data_eligible && spike_valid
        &&((spike_group!=group_q)||(spike_pixel!=pixel_q)||(spike_tag!=j_q)
            ||(spike_lane_mask!=expected_mask)
            ||(|((spike_value|spike_saturated|spike_error)&~expected_mask)));
    wire [11:0] live_spike_error=spike_error & expected_mask;
    wire bad_spike_error=data_eligible && spike_valid && (|live_spike_error);
    assign candidate_spike_ready=private_run && (phase_q==FILL) && !flush_q
        &&(accepted_q<13'd5760) && !candidate_ctl_fire;

    wire drain_key_match=claimed && (drain_physical_lease==physical_lease_q)
        &&(drain_job==frame_q[159:96])&&(drain_bank_corr==bank_corr_q)
        &&(drain_claim==frame_q[191:160]);
    wire [32:0] next_drain_tag={1'b0,frame_q[319:288]}+{21'd0,issued_q};
    wire bad_drain_owner=data_eligible && drain_valid
        &&(!drain_key_match||(phase_q!=DRAIN));
    wire bad_drain_order=data_eligible && drain_valid
        &&((issued_q>=12'd3840)||(drain_word_index!=issued_q)
            ||(drain_tag!=next_drain_tag[31:0])||next_drain_tag[32]);
    assign candidate_drain_ready=private_run && (phase_q==DRAIN)
        &&(issued_q<12'd3840) && pending_credit && !candidate_ctl_fire;
    wire candidate_flush=private_run && (phase_q==FILL) && flush_q && !candidate_ctl_fire;
    wire candidate_read=drain_valid && candidate_drain_ready;

    // Constant group/lane offsets, including channels crossing native units.
    // OLD flush metadata is independent of the NEXT input validation cursor.
    reg [11:0] flush_group_base, flush_lane_offset;
    reg [15:0] flush_data;
    reg [12:0] input_group_offset;
    always @* begin
        flush_group_base=12'd0;
        case (flush_group_q)
            3'd0: flush_group_base=12'd0;
            3'd1: flush_group_base=12'd720;
            3'd2: flush_group_base=12'd1440;
            3'd3: flush_group_base=12'd2160;
            3'd4: flush_group_base=12'd2880;
            3'd5: flush_group_base=12'd3600;
            default: begin end
        endcase
        flush_lane_offset=12'd0;
        flush_data=16'd0;
        case (flush_lane_q)
            4'd0: begin flush_lane_offset=12'd0; flush_data=packer_q[15:0]; end
            4'd1: begin flush_lane_offset=12'd60; flush_data=packer_q[31:16]; end
            4'd2: begin flush_lane_offset=12'd120; flush_data=packer_q[47:32]; end
            4'd3: begin flush_lane_offset=12'd180; flush_data=packer_q[63:48]; end
            4'd4: begin flush_lane_offset=12'd240; flush_data=packer_q[79:64]; end
            4'd5: begin flush_lane_offset=12'd300; flush_data=packer_q[95:80]; end
            4'd6: begin flush_lane_offset=12'd360; flush_data=packer_q[111:96]; end
            4'd7: begin flush_lane_offset=12'd420; flush_data=packer_q[127:112]; end
            4'd8: begin flush_lane_offset=12'd480; flush_data=packer_q[143:128]; end
            4'd9: begin flush_lane_offset=12'd540; flush_data=packer_q[159:144]; end
            4'd10: begin flush_lane_offset=12'd600; flush_data=packer_q[175:160]; end
            4'd11: begin flush_lane_offset=12'd660; flush_data=packer_q[191:176]; end
            default: begin end
        endcase
        input_group_offset=13'd0;
        case (group_q)
            3'd0: input_group_offset=13'd0;
            3'd1: input_group_offset=13'd960;
            3'd2: input_group_offset=13'd1920;
            3'd3: input_group_offset=13'd2880;
            3'd4: input_group_offset=13'd3840;
            3'd5: input_group_offset=13'd4800;
            default: begin end
        endcase
    end
    wire [11:0] flush_word=flush_group_base+flush_lane_offset+{6'd0,flush_k_q};
    wire [3:0] flush_last_lane=(flush_group_q==3'd5) ? 4'd3 : 4'd11;
    wire [12:0] input_index=input_group_offset+{3'd0,pixel_q};
    wire [12:0] expected_input_index=(accepted_q==13'd5760) ? 13'd5759 : accepted_q;
    wire [32:0] expected_j={1'b0,frame_q[31:0]}+{20'd0,input_index};
    reg [15:0] pending_data;
    always @* begin
        pending_data=16'd0;
        case (pending_q[11:10])
            2'd0: pending_data=native_b_read_data[15:0];
            2'd1: pending_data=native_b_read_data[31:16];
            2'd2: pending_data=native_b_read_data[47:32];
            2'd3: pending_data=native_b_read_data[63:48];
            default: begin end
        endcase
    end

    genvar native_unit;
    generate
        for (native_unit=0; native_unit<4; native_unit=native_unit+1) begin : g_native_candidate
            assign candidate_native_a_ce[native_unit]=candidate_flush
                &&(flush_word[11:10]==native_unit[1:0]);
            assign candidate_native_a_write_enable[native_unit]=candidate_native_a_ce[native_unit];
            assign candidate_native_a_row[native_unit*10 +: 10]=flush_word[9:0];
            assign candidate_native_a_byte_enable[native_unit*2 +: 2]=
                candidate_native_a_ce[native_unit] ? 2'b11 : 2'b00;
            assign candidate_native_a_write_data[native_unit*16 +: 16]=flush_data;
            assign candidate_native_b_ce[native_unit]=candidate_read
                &&(drain_word_index[11:10]==native_unit[1:0]);
            assign candidate_native_b_row[native_unit*10 +: 10]=drain_word_index[9:0];
        end
    endgenerate

    // Current private invariant checks never use an actual/final ACK.
    // Payloads which have no valid/claimed identity after reset are ignored.
    wire cursor_bad=claimed && ((group_q>3'd5)||(pixel_q>10'd959)
        ||(input_index!=expected_input_index)||expected_j[32]||(j_q!=expected_j[31:0]));
    wire phase_publication_bad=(phase_q==FREE)||(phase_q==CLAIM_WAIT)
        ? published_q : !published_q;
    wire before_drain=(phase_q==CLAIM_WAIT)||(phase_q==FILL)
        ||(phase_q==FULL)||(phase_q==SEAL_WAIT);
    wire after_pack=(phase_q>=FULL)&&(phase_q<=RELEASE_WAIT);
    wire after_drain=(phase_q>=WAIT_DDR)&&(phase_q<=RELEASE_WAIT);
    wire flush_record_bad=flush_q && ((phase_q!=FILL)||(flush_group_q>3'd5)
        ||(flush_k_q>6'd59)||(flush_lane_q>flush_last_lane)||(flush_word>=12'd3840)
        ||(written_q>=12'd3840)||(accepted_q==13'd0)||(accepted_q[3:0]!=4'd0));
    wire wait_phase=(phase_q==CLAIM_WAIT)||(phase_q==SEAL_WAIT)
        ||(phase_q==RETIRE_WAIT)||(phase_q==RELEASE_WAIT);
    wire reply_phase_bad=(wait_phase!=reply_valid_q)
        ||(reply_valid_q&&(((phase_q==CLAIM_WAIT)&&(reply_q[1:0]!=C_CLAIM))
            ||((phase_q==SEAL_WAIT)&&(reply_q[1:0]!=C_SEAL))
            ||((phase_q==RETIRE_WAIT)&&(reply_q[1:0]!=C_RETIRE))
            ||((phase_q==RELEASE_WAIT)&&(reply_q[1:0]!=C_RELEASE))));
    wire phase_count_bad=((phase_q==FREE)
            &&(flush_q||pending_valid_q||(fifo_count_q!=2'd0)))
        ||((phase_q==CLAIM_WAIT)&&((accepted_q!=13'd0)||(written_q!=12'd0)||flush_q))
        ||((phase_q==FILL)&&(accepted_q==13'd5760)&&!flush_q)
        ||(after_pack&&((accepted_q!=13'd5760)||(written_q!=12'd3840)||flush_q))
        ||(before_drain&&((issued_q!=12'd0)||(acked_q!=12'd0)
            ||pending_valid_q||(fifo_count_q!=2'd0)))
        ||((phase_q==DRAIN)&&(acked_q==12'd3840))
        ||(after_drain&&((issued_q!=12'd3840)||(acked_q!=12'd3840)
            ||pending_valid_q||(fifo_count_q!=2'd0)));
    wire invariant_bad=private_run && ((phase_q>RELEASE_WAIT)||(accepted_q>13'd5760)
        ||(written_q>12'd3840)||(issued_q>12'd3840)||(acked_q>issued_q)
        ||(fifo_count_q>2'd2)||(occupancy>3'd3)||(references>13'd3)
        ||(references!={10'd0,occupancy})||cursor_bad||phase_publication_bad
        ||flush_record_bad||phase_count_bad||reply_phase_bad);
    wire collision_bad=private_run && (|native_collision);

    wire int_W=bad_claim||bad_control||bad_certificate||bad_spike_owner
        ||bad_spike_order||bad_spike_error||bad_drain_owner||bad_drain_order;
    wire int_O=collision_bad||invariant_bad;
    assign obs_W = ENABLE_OBS ? int_W : 1'b0;
    assign obs_O = ENABLE_OBS ? int_O : 1'b0;
    assign obs_local_sticky = ENABLE_OBS ? sticky_q : 1'b0;
    wire local_cause = int_W || int_O;
    wire effective_kill=sticky_q||local_cause||external_failed||external_kill;
    assign ctl_ready=candidate_ctl_ready && !effective_kill;
    assign ctl_rsp_valid=candidate_ctl_rsp_valid && !effective_kill;
    assign spike_ready=candidate_spike_ready && !effective_kill;
    assign drain_ready=candidate_drain_ready && !effective_kill;
    assign read_rsp_valid=candidate_read_rsp_valid && !effective_kill;
    assign native_a_ce=candidate_native_a_ce & {4{!effective_kill}};
    assign native_a_write_enable=candidate_native_a_write_enable & {4{!effective_kill}};
    assign native_a_row=candidate_native_a_row;
    assign native_a_byte_enable=candidate_native_a_byte_enable;
    assign native_a_write_data=candidate_native_a_write_data;
    assign native_b_ce=candidate_native_b_ce & {4{!effective_kill}};
    assign native_b_row=candidate_native_b_row;
    wire ctl_fire=ctl_valid && ctl_ready;
    wire reply_pop=ctl_rsp_valid && ctl_rsp_ready;
    wire spike_fire=spike_valid && spike_ready;
    wire flush_fire=candidate_flush && !effective_kill;
    wire drain_fire=drain_valid && drain_ready;
    wire fifo_pop=read_rsp_valid && read_rsp_ready;
    wire fifo_push=raw_pending_push && !effective_kill;

    assign ctl_rsp_op=reply_q[1:0];
    assign ctl_rsp_tag=reply_q[33:2];
    assign ctl_rsp_physical_lease=reply_q[97:34];
    assign ctl_rsp_job=reply_q[161:98];
    assign ctl_rsp_bank_corr=reply_q[193:162];
    assign ctl_rsp_claim=reply_q[225:194];
    assign read_rsp_data=fifo_head[15:0];
    assign read_rsp_metadata=fifo_head[251:16];
    assign owner_valid=published_q;
    assign owner_phase=phase_q;
    assign owner_frame_config = ENABLE_OBS ? frame_q : 840'd0;
    assign owner_lease=frame_q[95:32];
    assign owner_job=frame_q[159:96];
    assign owner_claim=frame_q[191:160];
    assign owner_physical_lease=physical_lease_q;
    assign owner_bank_corr=bank_corr_q;
    assign accepted_vectors=accepted_q;
    assign native_words_written=written_q;
    assign drain_words_issued=issued_q;
    assign drain_words_acked=acked_q;
    assign credits_used=occupancy[1:0];
    assign flush_busy=flush_q;
    assign packed_complete=after_pack && (accepted_q==13'd5760)
        &&(written_q==12'd3840) && !flush_q;
    assign ddr_committed=(phase_q==RETIRED)||(phase_q==RELEASE_WAIT);
    assign fault=rst_n && effective_kill;
    assign diagnostic_valid = ENABLE_OBS ? diagnostic_valid_q : 1'b0;
    assign diagnostic_code  = ENABLE_OBS ? diagnostic_code_q  : 8'd0;
    assign diagnostic_tag   = ENABLE_OBS ? diagnostic_tag_q   : 32'd0;


    // Current literal diagnostics are independent of final K and actual ACK.
    // A rejected CLAIM never resolves to the unrelated old physical owner.
    reg [7:0] current_code;
    reg [1:0] current_origin;
    reg [4:0] current_available;
    reg [31:0] current_transaction, current_context, current_source, current_destination;
    reg [11:0] current_error;
    reg [31:0] current_expected;
    reg current_expected_available, current_reference_valid;
    reg [6:0] current_reference_available;
    reg [511:0] current_reference;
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
                current_reference_valid=1'b0;
                current_reference_available=7'd0;
                current_reference=512'd0;
                if (bad_claim || (bad_control && (ctl_op==C_CLAIM))) begin
                    current_code=bad_claim ? 8'd1 : 8'd2;
                    current_origin=2'd1;
                    current_available=5'h0f;
                    current_transaction=ctl_tag;
                    current_context=ctl_frame_config[255:224];
                    current_source=ctl_claim;
                    current_destination=ctl_frame_config[287:256];
                    current_reference_available=literal_available;
                    current_reference=masked_literal_reference;
                end else if (bad_control || bad_certificate) begin
                    current_code=bad_control ? 8'd2 : 8'd3;
                    current_origin=2'd1;
                    current_available=5'h05;
                    current_transaction=ctl_tag;
                    current_source=ctl_claim;
                    if (control_key_match) begin
                        current_origin=2'd2;
                        current_available=5'h1f;
                        current_context=frame_q[255:224];
                        current_destination=frame_q[287:256];
                        current_reference_valid=frame_q[839];
                        current_reference_available=frame_q[838:832];
                        current_reference=held_reference;
                    end
                end else if (bad_spike_owner || bad_spike_order || bad_spike_error) begin
                    current_code=bad_spike_owner ? 8'd4 : (bad_spike_order ? 8'd5 : 8'd6);
                    current_origin=2'd1;
                    current_available=5'h0f;
                    current_transaction=spike_tag;
                    current_context=spike_context_tag;
                    current_source=spike_claim;
                    current_destination=spike_destination_tag;
                    if (spike_key_match) begin
                        current_origin=2'd2;
                        current_available=5'h1f;
                        current_reference_valid=frame_q[839];
                        current_reference_available=frame_q[838:832];
                        current_reference=held_reference;
                    end
                    if (!bad_spike_owner && bad_spike_order && claimed) begin
                        current_expected=j_q;
                        current_expected_available=1'b1;
                    end
                    if (!bad_spike_owner && !bad_spike_order) current_error=live_spike_error;
                end else if (bad_drain_owner || bad_drain_order) begin
                    current_code=bad_drain_owner ? 8'd7 : 8'd8;
                    current_origin=2'd1;
                    current_available=5'h05;
                    current_transaction=drain_tag;
                    current_source=drain_claim;
                    if (drain_key_match) begin
                        current_origin=2'd2;
                        current_available=5'h1f;
                        current_context=frame_q[255:224];
                        current_destination=frame_q[287:256];
                        current_reference_valid=frame_q[839];
                        current_reference_available=frame_q[838:832];
                        current_reference=held_reference;
                    end
                    // An extra packet after the last allocated word has NO expected
                    // next transaction; never publish a wrapped placeholder tag.
                    if (!bad_drain_owner && (issued_q<12'd3840) && !next_drain_tag[32]) begin
                        current_expected=next_drain_tag[31:0];
                        current_expected_available=1'b1;
                    end
                end else if (collision_bad || invariant_bad) begin
                    current_code=collision_bad ? 8'd9 : 8'd10;
                    if (claimed) begin
                        current_origin=2'd2;
                        current_available=5'h1a;
                        current_context=frame_q[255:224];
                        current_destination=frame_q[287:256];
                        current_reference_valid=frame_q[839];
                        current_reference_available=frame_q[838:832];
                        current_reference=held_reference;
                    end
                end
            end
        end else begin : g_obs_stub
            always @* begin
                current_code=8'd0; current_origin=2'd0; current_available=5'd0;
                current_transaction=32'd0; current_context=32'd0;
                current_source=32'd0; current_destination=32'd0;
                current_error=12'd0; current_expected=32'd0;
                current_expected_available=1'b0; current_reference_valid=1'b0;
                current_reference_available=7'd0; current_reference=512'd0;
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
    assign obs_reference_valid=current_reference_valid;
    assign obs_reference_available=current_reference_available;
    assign obs_reference_bundle=current_reference;

    // Twelve constant 16-bit register writers. There is no dynamic memory
    // array/LHS or extra data stage. The first accepted bit of every window
    // initializes the remaining bits; reset need not zeroize packer payload.
    wire [15:0] bit_mask=16'h0001<<pixel_q[3:0];
    genvar pack_lane;
    generate
        for (pack_lane=0; pack_lane<12; pack_lane=pack_lane+1) begin : g_pack_register
            always @(posedge clk) begin
                if (private_run && !effective_kill && spike_fire) begin
                    if (!expected_mask[pack_lane])
                        packer_q[pack_lane*16 +: 16]<=16'd0;
                    else if (pixel_q[3:0]==4'd0)
                        packer_q[pack_lane*16 +: 16]<={15'd0,spike_value[pack_lane]};
                    else
                        packer_q[pack_lane*16 +: 16]<=
                            (packer_q[pack_lane*16 +: 16]&~bit_mask)
                            |({15'd0,spike_value[pack_lane]}<<pixel_q[3:0]);
                end
            end
        end
    endgenerate

    // Common synchronous reset invalidates control only. Owner/reply/FIFO/
    // pending/packer payload is not zeroized; external DMA quarantine is
    // mandatory before reset/reuse. No operational diagnostic ACK releases it.
    always @(posedge clk) begin
        if (!rst_n) begin
            phase_q<=FREE;
            published_q<=1'b0;
            reply_valid_q<=1'b0;
            group_q<=3'd0;
            pixel_q<=10'd0;
            j_q<=32'd0;
            accepted_q<=13'd0;
            written_q<=12'd0;
            issued_q<=12'd0;
            acked_q<=12'd0;
            flush_q<=1'b0;
            flush_group_q<=3'd0;
            flush_k_q<=6'd0;
            flush_lane_q<=4'd0;
            pending_valid_q<=1'b0;
            fifo_read_q<=1'b0;
            fifo_write_q<=1'b0;
            fifo_count_q<=2'd0;
            sticky_q<=1'b0;
            diagnostic_valid_q<=1'b0;
            diagnostic_code_q<=8'd0;
            diagnostic_tag_q<=32'd0;
        end else begin
            // Own first cause still captures on first K while F=0. It does
            // not permit any owner/cursor/FIFO/physical semantic progress.
            if (!external_failed && !sticky_q && local_cause) begin
                sticky_q<=1'b1;
                diagnostic_valid_q<=1'b1;
                diagnostic_code_q<=current_code;
                diagnostic_tag_q<=current_transaction;
            end
            if (private_run && !effective_kill) begin
                if (reply_pop) begin
                    reply_valid_q<=1'b0;
                    case (reply_q[1:0])
                        C_CLAIM: begin published_q<=1'b1; phase_q<=FILL; end
                        C_SEAL: phase_q<=DRAIN;
                        C_RETIRE: phase_q<=RETIRED;
                        C_RELEASE: begin published_q<=1'b0; phase_q<=FREE; end
                        default: begin end
                    endcase
                end
                if (ctl_fire) begin
                    reply_valid_q<=1'b1;
                    reply_q<={ctl_claim,ctl_bank_corr,ctl_job,ctl_physical_lease,ctl_tag,ctl_op};
                    case (ctl_op)
                        C_CLAIM: begin
                            frame_q<=ctl_frame_config;
                            physical_lease_q<=ctl_physical_lease;
                            bank_corr_q<=ctl_bank_corr;
                            phase_q<=CLAIM_WAIT;
                            published_q<=1'b0;
                            group_q<=3'd0;
                            pixel_q<=10'd0;
                            j_q<=ctl_frame_config[31:0];
                            accepted_q<=13'd0;
                            written_q<=12'd0;
                            issued_q<=12'd0;
                            acked_q<=12'd0;
                            flush_q<=1'b0;
                            flush_group_q<=3'd0;
                            flush_k_q<=6'd0;
                            flush_lane_q<=4'd0;
                            pending_valid_q<=1'b0;
                            fifo_count_q<=2'd0;
                            fifo_read_q<=1'b0;
                            fifo_write_q<=1'b0;
                        end
                        C_SEAL: phase_q<=SEAL_WAIT;
                        C_RETIRE: phase_q<=RETIRE_WAIT;
                        C_RELEASE: phase_q<=RELEASE_WAIT;
                        default: begin end
                    endcase
                end

                if (spike_fire) begin
                    accepted_q<=accepted_q+13'd1;
                    if (pixel_q[3:0]==4'd15) begin
                        flush_q<=1'b1;
                        flush_group_q<=group_q;
                        flush_k_q<=pixel_q[9:4];
                        flush_lane_q<=4'd0;
                    end
                    // The final cursor holds its last valid allocated J.
                    if (accepted_q!=13'd5759) begin
                        j_q<=j_q+32'd1;
                        if (pixel_q==10'd959) begin
                            pixel_q<=10'd0;
                            group_q<=group_q+3'd1;
                        end else begin
                            pixel_q<=pixel_q+10'd1;
                        end
                    end
                end
                if (flush_fire) begin
                    written_q<=written_q+12'd1;
                    if (flush_lane_q==flush_last_lane) begin
                        flush_q<=1'b0;
                        if (written_q==12'd3839) phase_q<=FULL;
                    end else begin
                        flush_lane_q<=flush_lane_q+4'd1;
                    end
                end

                // Pack OLD native DO before a simultaneous new issue changes
                // that primitive output after the edge. Literal FIFO slots.
                if (fifo_push) begin
                    if (fifo_write_q) fifo1_q<={pending_q,pending_data};
                    else fifo0_q<={pending_q,pending_data};
                    fifo_write_q<=!fifo_write_q;
                    pending_valid_q<=1'b0;
                end
                if (fifo_pop) begin
                    fifo_read_q<=!fifo_read_q;
                    acked_q<=acked_q+12'd1;
                    // No final-ACK/RETIRE edge reuse. Current invariant gives
                    // exactly one remaining ref and no pending/new issue.
                    if ((phase_q==DRAIN)&&(acked_q==12'd3839)
                        &&(issued_q==12'd3840)&&(references==13'd1))
                        phase_q<=WAIT_DDR;
                end
                case ({fifo_push,fifo_pop})
                    2'b10: fifo_count_q<=fifo_count_q+2'd1;
                    2'b01: fifo_count_q<=fifo_count_q-2'd1;
                    default: begin end
                endcase
                if (drain_fire) begin
                    issued_q<=issued_q+12'd1;
                    pending_valid_q<=1'b1;
                    pending_q<={drain_claim,drain_bank_corr,drain_job,
                        drain_physical_lease,drain_tag,drain_word_index};
                end
            end
        end
    end
endmodule
