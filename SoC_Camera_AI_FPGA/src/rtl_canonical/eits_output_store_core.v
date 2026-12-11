// C3 M1B76 native output-store boundary. Inputs must be known binary after
// common reset. Tags are correlations, not DDR addresses or full provenance.
// Only the parent may certify immutable registry membership, external refs,
// and backend useful-byte retirement. No DMA/frame/numeric proof is supplied.
// GLOBAL_GUARD=1 adds registered failed/private-stop F and final-only K.
// Candidate validators/capacity never consume current K or actual public ACK.
// Local faults freeze semantic state in BOTH modes until common reset.
// Reset invalidates protocol state; payloads and native RAM are not cleared.
module eits_output_store_core #(parameter GLOBAL_GUARD = 1'b0) (
    input wire clk,
    input wire rst_n,
    input wire guard_failed,
    input wire guard_kill,
    input wire ctl_valid,
    input wire [2:0] ctl_op,
    input wire [1:0] ctl_target,
    input wire [63:0] ctl_lease,
    input wire [63:0] ctl_job,
    input wire [31:0] ctl_bank_corr,
    input wire [31:0] ctl_tag,
    input wire [31:0] ctl_descriptor_tag,
    input wire [334:0] ctl_descriptor,
    input wire ctl_registry_valid,
    input wire ctl_backend_done,
    input wire ctl_backend_error,
    input wire [31:0] ctl_backend_useful_bytes,
    input wire ctl_external_refs_zero,
    output wire ctl_ready,
    input wire ctl_rsp_ready,
    output wire ctl_rsp_valid,
    output wire [2:0] ctl_rsp_op,
    output wire [1:0] ctl_rsp_target,
    output wire [31:0] ctl_rsp_tag,
    output wire [63:0] ctl_rsp_lease,
    output wire [63:0] ctl_rsp_job,
    output wire [31:0] ctl_rsp_bank_corr,
    output wire [31:0] ctl_rsp_descriptor_tag,
    input wire [1:0] write_target,
    input wire [63:0] write_lease,
    input wire [63:0] write_job,
    input wire [31:0] write_bank_corr,
    input wire [31:0] write_descriptor_tag,
    input wire write_valid,
    input wire [31:0] write_tag,
    input wire [7:0] write_local_pixel,
    input wire [15:0] write_global_pixel,
    input wire [1:0] write_format,
    input wire [11:0] write_lane_mask,
    input wire [31:0] write_context_tag,
    input wire [31:0] write_destination_tag,
    input wire [383:0] write_value,
    input wire [11:0] write_error,
    output wire write_ready,
    input wire [1:0] drain_target,
    input wire [63:0] drain_lease,
    input wire [63:0] drain_job,
    input wire [31:0] drain_bank_corr,
    input wire [31:0] drain_descriptor_tag,
    input wire drain_valid,
    input wire [7:0] drain_local_pixel,
    input wire [31:0] drain_tag,
    output wire drain_ready,
    input wire [1:0] raw_write_target,
    input wire [63:0] raw_write_lease,
    input wire [63:0] raw_write_job,
    input wire [31:0] raw_write_bank_corr,
    input wire [31:0] raw_write_descriptor_tag,
    input wire raw_write_valid,
    input wire [31:0] raw_write_tag,
    input wire [4:0] raw_write_unit,
    input wire [9:0] raw_write_row,
    input wire [1:0] raw_write_byte_enable,
    input wire [15:0] raw_write_data,
    output wire raw_write_ready,
    input wire [1:0] raw_read_target,
    input wire [63:0] raw_read_lease,
    input wire [63:0] raw_read_job,
    input wire [31:0] raw_read_bank_corr,
    input wire [31:0] raw_read_descriptor_tag,
    input wire raw_read_valid,
    input wire [31:0] raw_read_tag,
    input wire [4:0] raw_read_unit,
    input wire [9:0] raw_read_row,
    output wire raw_read_ready,
    input wire rsp_ready,
    output wire rsp_valid,
    output wire rsp_is_raw,
    output wire [1:0] rsp_target,
    output wire [63:0] rsp_lease,
    output wire [63:0] rsp_job,
    output wire [31:0] rsp_bank_corr,
    output wire [31:0] rsp_descriptor_tag,
    output wire [31:0] rsp_tag,
    output wire [1:0] rsp_format,
    output wire [11:0] rsp_lane_mask,
    output wire [7:0] rsp_local_pixel,
    output wire [15:0] rsp_global_pixel,
    output wire [31:0] rsp_context_tag,
    output wire [31:0] rsp_destination_tag,
    output wire [383:0] rsp_payload,
    output wire [4:0] rsp_raw_unit,
    output wire [9:0] rsp_raw_row,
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
    output wire [1:0] obs_target,
    output wire [31:0] obs_descriptor_tag,
    output wire obs_descriptor_available,
    output wire [31:0] obs_expected_descriptor_tag,
    output wire obs_expected_descriptor_available,
    output wire candidate_ctl_ready,
    output wire candidate_ctl_fire,
    output wire candidate_write_ready,
    output wire candidate_drain_ready,
    output wire candidate_raw_write_ready,
    output wire candidate_raw_read_ready,
    output wire candidate_rsp_valid,
    output wire candidate_fifo_pop,
    output wire candidate_fifo_space,
    output wire candidate_pending_push,
    output wire candidate_write_fire,
    output wire candidate_read_fire,
    output wire candidate_write_is_raw,
    output wire candidate_read_is_raw,
    output wire [1:0] candidate_write_target,
    output wire [1:0] candidate_read_target,
    output wire [31:0] candidate_native_a_ce,
    output wire [31:0] candidate_native_a_write_enable,
    output wire [319:0] candidate_native_a_row,
    output wire [63:0] candidate_native_a_byte_enable,
    output wire [511:0] candidate_native_a_write_data,
    output wire [31:0] candidate_native_b_ce,
    output wire [319:0] candidate_native_b_row,
    output wire [1:0] owner_bank_phase,
    output wire [63:0] owner_lease,
    output wire [63:0] owner_job,
    output wire [31:0] owner_corr,
    output wire [15:0] owner_region_phases,
    output wire [127:0] owner_descriptor_tags,
    output wire [669:0] owner_typed_descriptors,
    output wire [17:0] owner_written,
    output wire [17:0] owner_issued,
    output wire [17:0] owner_acked,
    output wire [7:0] owner_read_refs,
    output wire [1:0] read_credits,
    output wire empty,
    output wire fault,
    output wire diagnostic_valid,
    output wire [7:0] diagnostic_code,
    output wire [31:0] diagnostic_tag,
    output wire [31:0] diagnostic_descriptor_tag,
    input wire [511:0] native_b_read_data,
    output wire [31:0] native_a_ce,
    output wire [31:0] native_a_write_enable,
    output wire [319:0] native_a_row,
    output wire [63:0] native_a_byte_enable,
    output wire [511:0] native_a_write_data,
    output wire [31:0] native_b_ce,
    output wire [319:0] native_b_row
);

    localparam [1:0] BANK_UNBOUND=2'd0, BANK_BIND_WAIT=2'd1,
        BANK_ACTIVE=2'd2, BANK_RELEASE_WAIT=2'd3;
    localparam [3:0] REGION_FREE=4'd0, CLAIM_WAIT=4'd1, FILL=4'd2,
        FULL=4'd3, SEAL_WAIT=4'd4, DRAIN=4'd5, WAIT_DDR=4'd6,
        RETIRED=4'd7, RELEASE_WAIT=4'd8, RAW_WAIT=4'd9,
        RAW_ACTIVE=4'd10, RAW_RELEASE_WAIT=4'd11;
    localparam [2:0] BANK_BIND=3'd0, TILE_CLAIM=3'd1, SEAL=3'd2,
        RETIRE=3'd3, RELEASE=3'd4, RAW_CLAIM=3'd5,
        RAW_RELEASE=3'd6, BANK_RELEASE=3'd7;

    reg [1:0] bank_phase_q;
    reg [63:0] lease_q, job_q;
    reg [31:0] bank_corr_q;
    reg [3:0] region_phase_q [0:3];
    reg [31:0] region_tag_q [0:3];
    reg [1:0] region_refs_q [0:3];
    reg [334:0] typed_descriptor_q [0:1];
    reg [8:0] written_q [0:1], issued_q [0:1], acked_q [0:1];
    reg [12:0] useful_bytes_q [0:1];
    reg [15:0] write_x_q [0:1], drain_x_q [0:1];
    reg [15:0] write_global_q [0:1], drain_global_q [0:1];

    reg ctl_rsp_valid_q;
    reg [2:0] ctl_rsp_op_q;
    reg [1:0] ctl_rsp_target_q;
    reg [31:0] ctl_rsp_tag_q, ctl_rsp_bank_corr_q, ctl_rsp_descriptor_tag_q;
    reg [63:0] ctl_rsp_lease_q, ctl_rsp_job_q;
    reg pending_valid_q;
    reg [343:0] pending_metadata_q;
    reg [727:0] fifo0_q, fifo1_q;
    reg fifo_head_q, fifo_tail_q;
    reg [1:0] fifo_count_q;
    reg sticky_q, diagnostic_valid_q;
    reg [7:0] diagnostic_code_q;
    reg [31:0] diagnostic_tag_q, diagnostic_descriptor_tag_q;

    // The four regions together cover every native word, including typed
    // holes/tails and all unused S8 rows/high halves. There is no borrowing.
    function region_contains;
        input [1:0] target;
        input [4:0] unit_index;
        input [9:0] row_index;
        begin
            case (target)
                2'd0: region_contains=(unit_index<5'd24)&&(row_index<10'd128);
                2'd1: region_contains=(unit_index<5'd24)
                    &&(row_index>=10'd128)&&(row_index<10'd256);
                2'd2: region_contains=(unit_index<5'd24)
                    &&(row_index>=10'd256)&&(row_index<10'd384);
                2'd3: region_contains=(unit_index>=5'd24)||(row_index>=10'd384);
            endcase
        end
    endfunction

    function [11:0] prefix_mask;
        input [4:0] live;
        begin
            case (live)
                5'd1: prefix_mask=12'h001;
                5'd2: prefix_mask=12'h003;
                5'd3: prefix_mask=12'h007;
                5'd4: prefix_mask=12'h00f;
                5'd5: prefix_mask=12'h01f;
                5'd6: prefix_mask=12'h03f;
                5'd7: prefix_mask=12'h07f;
                5'd8: prefix_mask=12'h0ff;
                5'd9: prefix_mask=12'h1ff;
                5'd10: prefix_mask=12'h3ff;
                5'd11: prefix_mask=12'h7ff;
                5'd12: prefix_mask=12'hfff;
                default: prefix_mask=12'd0;
            endcase
        end
    endfunction

    function [4:0] mask_count;
        input [11:0] mask;
        integer bit_index;
        begin
            mask_count=5'd0;
            for (bit_index=0; bit_index<12; bit_index=bit_index+1)
                mask_count=mask_count+{4'd0,mask[bit_index]};
        end
    endfunction

    wire external_failed=GLOBAL_GUARD && guard_failed;
    wire external_kill=GLOBAL_GUARD && guard_kill;
    wire private_run=rst_n && !sticky_q && !external_failed;
    wire [11:0] write_mask=typed_descriptor_q[write_target[0]][238:227];
    wire [1:0] write_stored_format=typed_descriptor_q[write_target[0]][226:225];
    wire [11:0] drain_mask=typed_descriptor_q[drain_target[0]][238:227];
    wire [1:0] drain_stored_format=typed_descriptor_q[drain_target[0]][226:225];

    // All geometry products and additions have explicit widened operands.
    // These checks may infer arithmetic/DSP logic; no resource bound is made.
    wire [15:0] claim_channels=ctl_descriptor[87:72];
    wire [15:0] claim_base=ctl_descriptor[103:88];
    wire [15:0] claim_h=ctl_descriptor[119:104];
    wire [15:0] claim_w=ctl_descriptor[135:120];
    wire [15:0] claim_y=ctl_descriptor[151:136];
    wire [15:0] claim_x=ctl_descriptor[167:152];
    wire [15:0] claim_tile_h=ctl_descriptor[183:168];
    wire [15:0] claim_tile_w=ctl_descriptor[199:184];
    wire [15:0] claim_plane=ctl_descriptor[215:200];
    wire [8:0] claim_pixels=ctl_descriptor[224:216];
    wire [1:0] claim_format=ctl_descriptor[226:225];
    wire [11:0] claim_mask=ctl_descriptor[238:227];
    wire [31:0] claim_drain_base=ctl_descriptor[334:303];
    wire [16:0] claim_remaining={1'b0,claim_channels}-{1'b0,claim_base};
    wire [4:0] claim_live=(claim_remaining>=17'd12)
        ? 5'd12 : claim_remaining[4:0];
    wire claim_base_legal=(claim_base==16'd0)||(claim_base==16'd12)
        ||(claim_base==16'd24)||(claim_base==16'd36)
        ||(claim_base==16'd48)||(claim_base==16'd60)
        ||(claim_base==16'd72)||(claim_base==16'd84)
        ||(claim_base==16'd96)||(claim_base==16'd108)
        ||(claim_base==16'd120);
    wire [31:0] claim_plane_product={16'd0,claim_h}*{16'd0,claim_w};
    wire [31:0] claim_tile_product={16'd0,claim_tile_h}*{16'd0,claim_tile_w};
    wire [16:0] claim_y_end={1'b0,claim_y}+{1'b0,claim_tile_h};
    wire [16:0] claim_x_end={1'b0,claim_x}+{1'b0,claim_tile_w};
    wire [31:0] claim_origin_product={16'd0,claim_y}*{16'd0,claim_w};
    wire [31:0] claim_origin=claim_origin_product+{16'd0,claim_x};
    wire [32:0] claim_last_tag={1'b0,claim_drain_base}
        +{24'd0,claim_pixels}-33'd1;
    wire claim_geometry_bad=(claim_channels==16'd0)||(claim_channels>16'd128)
        ||!claim_base_legal||(claim_base>=claim_channels)
        ||(claim_mask!=prefix_mask(claim_live))
        ||(claim_h==16'd0)||(claim_w==16'd0)
        ||(claim_plane_product!={16'd0,claim_plane})
        ||(claim_plane_product>32'd61440)
        ||claim_y[15]||claim_x[15]
        ||(claim_tile_h==16'd0)||(claim_tile_h>16'd8)
        ||(claim_tile_w==16'd0)||(claim_tile_w>16'd16)
        ||(claim_y_end>{1'b0,claim_h})||(claim_x_end>{1'b0,claim_w})
        ||(claim_pixels==9'd0)||(claim_pixels>9'd128)
        ||(claim_tile_product!={23'd0,claim_pixels})
        ||(claim_origin>={16'd0,claim_plane})
        ||(claim_format>2'd1)||(claim_last_tag>{1'b0,32'hffff_ffff});

    wire bank_match;
    wire write_bank_match, drain_bank_match, raw_write_bank_match, raw_read_bank_match;
    generate
        if (GLOBAL_GUARD) begin : g_owner_identity_tree
            eits_output_bank_identity_equal ctl_identity (
                .lhs({ctl_bank_corr,ctl_job,ctl_lease}),
                .rhs({bank_corr_q,job_q,lease_q}),.equal(bank_match));
            eits_output_bank_identity_equal write_identity (
                .lhs({write_bank_corr,write_job,write_lease}),
                .rhs({bank_corr_q,job_q,lease_q}),.equal(write_bank_match));
            eits_output_bank_identity_equal drain_identity (
                .lhs({drain_bank_corr,drain_job,drain_lease}),
                .rhs({bank_corr_q,job_q,lease_q}),.equal(drain_bank_match));
            eits_output_bank_identity_equal raw_write_identity (
                .lhs({raw_write_bank_corr,raw_write_job,raw_write_lease}),
                .rhs({bank_corr_q,job_q,lease_q}),.equal(raw_write_bank_match));
            eits_output_bank_identity_equal raw_read_identity (
                .lhs({raw_read_bank_corr,raw_read_job,raw_read_lease}),
                .rhs({bank_corr_q,job_q,lease_q}),.equal(raw_read_bank_match));
        end else begin : g_owner_identity_legacy
            assign bank_match=(ctl_lease==lease_q)&&(ctl_job==job_q)
                &&(ctl_bank_corr==bank_corr_q);
            assign write_bank_match=(write_lease==lease_q)&&(write_job==job_q)
                &&(write_bank_corr==bank_corr_q);
            assign drain_bank_match=(drain_lease==lease_q)&&(drain_job==job_q)
                &&(drain_bank_corr==bank_corr_q);
            assign raw_write_bank_match=(raw_write_lease==lease_q)&&(raw_write_job==job_q)
                &&(raw_write_bank_corr==bank_corr_q);
            assign raw_read_bank_match=(raw_read_lease==lease_q)&&(raw_read_job==job_q)
                &&(raw_read_bank_corr==bank_corr_q);
        end
    endgenerate
    wire control_claim_match=(ctl_descriptor_tag==region_tag_q[ctl_target]);
    wire new_claim_duplicate=((region_phase_q[0]!=REGION_FREE)
            &&(ctl_descriptor_tag==region_tag_q[0]))
        ||((region_phase_q[1]!=REGION_FREE)&&(ctl_descriptor_tag==region_tag_q[1]))
        ||((region_phase_q[2]!=REGION_FREE)&&(ctl_descriptor_tag==region_tag_q[2]))
        ||((region_phase_q[3]!=REGION_FREE)&&(ctl_descriptor_tag==region_tag_q[3]));
    wire all_regions_free=(region_phase_q[0]==REGION_FREE)
        &&(region_phase_q[1]==REGION_FREE)&&(region_phase_q[2]==REGION_FREE)
        &&(region_phase_q[3]==REGION_FREE);
    wire all_refs_zero=(region_refs_q[0]==2'd0)&&(region_refs_q[1]==2'd0)
        &&(region_refs_q[2]==2'd0)&&(region_refs_q[3]==2'd0);
    wire any_data_valid=write_valid||drain_valid||raw_write_valid||raw_read_valid;
    wire presented_data_target=(write_valid&&(write_target==ctl_target))
        ||(drain_valid&&(drain_target==ctl_target))
        ||(raw_write_valid&&(raw_write_target==ctl_target))
        ||(raw_read_valid&&(raw_read_target==ctl_target));
    wire presented_write_target=(write_valid&&(write_target==ctl_target))
        ||(raw_write_valid&&(raw_write_target==ctl_target));

    assign candidate_ctl_ready=private_run && !ctl_rsp_valid_q;
    assign candidate_ctl_fire=ctl_valid && candidate_ctl_ready;
    reg legacy_control_bad, registry_bad, certificate_bad;
    always @* begin
        legacy_control_bad=1'b0;
        registry_bad=1'b0;
        certificate_bad=1'b0;
        if (candidate_ctl_fire) begin
            case (ctl_op)
                BANK_BIND: begin
                    legacy_control_bad=(bank_phase_q!=BANK_UNBOUND);
                    registry_bad=!ctl_registry_valid;
                end
                TILE_CLAIM: begin
                    legacy_control_bad=(bank_phase_q!=BANK_ACTIVE)||!bank_match
                        ||ctl_target[1]||(region_phase_q[ctl_target]!=REGION_FREE)
                        ||new_claim_duplicate;
                    registry_bad=!ctl_registry_valid||claim_geometry_bad;
                end
                SEAL: begin
                    legacy_control_bad=(bank_phase_q!=BANK_ACTIVE)||!bank_match
                        ||ctl_target[1]||!control_claim_match
                        ||(region_phase_q[ctl_target]!=FULL)||presented_write_target;
                end
                RETIRE: begin
                    legacy_control_bad=(bank_phase_q!=BANK_ACTIVE)||!bank_match
                        ||ctl_target[1]||!control_claim_match
                        ||(region_phase_q[ctl_target]!=WAIT_DDR);
                    certificate_bad=!ctl_backend_done||ctl_backend_error
                        ||(ctl_backend_useful_bytes!={19'd0,useful_bytes_q[ctl_target[0]]});
                end
                RELEASE: begin
                    legacy_control_bad=(bank_phase_q!=BANK_ACTIVE)||!bank_match
                        ||ctl_target[1]||!control_claim_match
                        ||(region_phase_q[ctl_target]!=RETIRED)
                        ||(region_refs_q[ctl_target]!=2'd0)||presented_data_target;
                end
                RAW_CLAIM: begin
                    legacy_control_bad=(bank_phase_q!=BANK_ACTIVE)||!bank_match
                        ||(region_phase_q[ctl_target]!=REGION_FREE)||new_claim_duplicate;
                    registry_bad=!ctl_registry_valid;
                end
                RAW_RELEASE: begin
                    legacy_control_bad=(bank_phase_q!=BANK_ACTIVE)||!bank_match
                        ||!control_claim_match||(region_phase_q[ctl_target]!=RAW_ACTIVE)
                        ||(region_refs_q[ctl_target]!=2'd0)||presented_data_target;
                    certificate_bad=!ctl_external_refs_zero;
                end
                BANK_RELEASE: begin
                    legacy_control_bad=(bank_phase_q!=BANK_ACTIVE)||!bank_match
                        ||!all_regions_free||!all_refs_zero||any_data_valid;
                    certificate_bad=!ctl_external_refs_zero;
                end
            endcase
        end
    end

    // M1B104T: exact opcode partition. The common bank identity cause
    // avoids the lifecycle case mux; every original predicate is retained.
    wire control_bad /* synthesis syn_keep = 1 */;
    generate
        if (GLOBAL_GUARD) begin : g_control_predicate_tree
            wire [9:0] control_leaves /* synthesis syn_keep = 1 */;
            wire [2:0] control_groups /* synthesis syn_keep = 1 */;
            assign control_leaves[0]=candidate_ctl_fire && ctl_op==BANK_BIND
                && bank_phase_q!=BANK_UNBOUND;
            assign control_leaves[1]=candidate_ctl_fire && ctl_op!=BANK_BIND
                && ((bank_phase_q!=BANK_ACTIVE)||!bank_match);
            assign control_leaves[2]=candidate_ctl_fire
                && (ctl_op==TILE_CLAIM || ctl_op==SEAL || ctl_op==RETIRE || ctl_op==RELEASE)
                && ctl_target[1];
            assign control_leaves[3]=candidate_ctl_fire
                && (ctl_op==SEAL || ctl_op==RETIRE || ctl_op==RELEASE || ctl_op==RAW_RELEASE)
                && !control_claim_match;
            assign control_leaves[4]=candidate_ctl_fire
                && (ctl_op==TILE_CLAIM || ctl_op==RAW_CLAIM)
                && ((region_phase_q[ctl_target]!=REGION_FREE)||new_claim_duplicate);
            assign control_leaves[5]=candidate_ctl_fire && ctl_op==SEAL
                && ((region_phase_q[ctl_target]!=FULL)||presented_write_target);
            assign control_leaves[6]=candidate_ctl_fire && ctl_op==RETIRE
                && region_phase_q[ctl_target]!=WAIT_DDR;
            assign control_leaves[7]=candidate_ctl_fire && ctl_op==RELEASE
                && ((region_phase_q[ctl_target]!=RETIRED)
                    ||(region_refs_q[ctl_target]!=2'd0)||presented_data_target);
            assign control_leaves[8]=candidate_ctl_fire && ctl_op==RAW_RELEASE
                && ((region_phase_q[ctl_target]!=RAW_ACTIVE)
                    ||(region_refs_q[ctl_target]!=2'd0)||presented_data_target);
            assign control_leaves[9]=candidate_ctl_fire && ctl_op==BANK_RELEASE
                && (!all_regions_free||!all_refs_zero||any_data_valid);
            assign control_groups[0]=|control_leaves[3:0];
            assign control_groups[1]=|control_leaves[7:4];
            assign control_groups[2]=|control_leaves[9:8];
            assign control_bad=|control_groups;
        end else begin : g_control_predicate_legacy
            assign control_bad=legacy_control_bad;
        end
    endgenerate
    wire unused_legacy_control_predicate=legacy_control_bad;

    // Data validation is eligible even before BANK_ACTIVE. A captured wait
    // phase may hold future data; unowned/non-ACTIVE packets are terminal.
    // Control candidates exclude every new A/B grant and data validator.
    wire data_eligible=private_run && !candidate_ctl_fire;
    wire write_owner_match=write_bank_match
        &&(write_descriptor_tag==region_tag_q[write_target]);
    wire drain_owner_match=drain_bank_match
        &&(drain_descriptor_tag==region_tag_q[drain_target]);
    wire raw_write_owner_match=raw_write_bank_match
        &&(raw_write_descriptor_tag==region_tag_q[raw_write_target]);
    wire raw_read_owner_match=raw_read_bank_match
        &&(raw_read_descriptor_tag==region_tag_q[raw_read_target]);
    wire write_owner_bad=data_eligible && write_valid
        &&((bank_phase_q!=BANK_ACTIVE)||write_target[1]||!write_owner_match
            ||((region_phase_q[write_target]!=FILL)
                &&(region_phase_q[write_target]!=CLAIM_WAIT)));
    wire drain_owner_bad=data_eligible && drain_valid
        &&((bank_phase_q!=BANK_ACTIVE)||drain_target[1]||!drain_owner_match
            ||((region_phase_q[drain_target]!=DRAIN)
                &&(region_phase_q[drain_target]!=SEAL_WAIT)));
    wire raw_write_owner_bad=data_eligible && raw_write_valid
        &&((bank_phase_q!=BANK_ACTIVE)||!raw_write_owner_match
            ||((region_phase_q[raw_write_target]!=RAW_ACTIVE)
                &&(region_phase_q[raw_write_target]!=RAW_WAIT)));
    wire raw_read_owner_bad=data_eligible && raw_read_valid
        &&((bank_phase_q!=BANK_ACTIVE)||!raw_read_owner_match
            ||((region_phase_q[raw_read_target]!=RAW_ACTIVE)
                &&(region_phase_q[raw_read_target]!=RAW_WAIT)));
    wire write_payload_eligible=data_eligible && write_valid && !write_target[1]
        &&(region_phase_q[write_target]==FILL);
    wire drain_payload_eligible=data_eligible && drain_valid && !drain_target[1]
        &&(region_phase_q[drain_target]==DRAIN);
    wire write_order_bad=write_payload_eligible
        &&((written_q[write_target[0]]>=typed_descriptor_q[write_target[0]][224:216])
            ||({1'b0,write_local_pixel}!=written_q[write_target[0]])
            ||(write_global_pixel!=write_global_q[write_target[0]])
            ||(write_format!=write_stored_format)||(write_lane_mask!=write_mask)
            ||(write_context_tag!=typed_descriptor_q[write_target[0]][270:239])
            ||(write_destination_tag!=typed_descriptor_q[write_target[0]][302:271]));
    wire [11:0] live_write_error=write_error & write_mask;
    wire write_error_bad=write_payload_eligible && (|live_write_error);
    wire [11:0] extension_bad;
    genvar extension_lane;
    generate
        for (extension_lane=0; extension_lane<12; extension_lane=extension_lane+1)
        begin : g_extension_check
            assign extension_bad[extension_lane]=write_mask[extension_lane]
                &&(write_value[extension_lane*32+8 +: 24]
                    !={24{write_value[extension_lane*32+7]}});
        end
    endgenerate
    wire write_extension_bad=write_payload_eligible && (write_stored_format==2'd0)
        &&(|extension_bad);

    wire [727:0] fifo_head=fifo_head_q ? fifo1_q : fifo0_q;
    wire [343:0] fifo_head_metadata=fifo_head[727:384];
    wire fifo0_live=(fifo_count_q==2'd2)
        ||((fifo_count_q==2'd1)&&!fifo_head_q);
    wire fifo1_live=(fifo_count_q==2'd2)
        ||((fifo_count_q==2'd1)&&fifo_head_q);
    wire drain_tag_duplicate=(pending_valid_q&&(drain_tag==pending_metadata_q[34:3]))
        ||(fifo0_live&&(drain_tag==fifo0_q[418:387]))
        ||(fifo1_live&&(drain_tag==fifo1_q[418:387]));
    wire raw_tag_duplicate=(pending_valid_q&&(raw_read_tag==pending_metadata_q[34:3]))
        ||(fifo0_live&&(raw_read_tag==fifo0_q[418:387]))
        ||(fifo1_live&&(raw_read_tag==fifo1_q[418:387]));
    wire [31:0] expected_drain_tag=typed_descriptor_q[drain_target[0]][334:303]
        +{23'd0,issued_q[drain_target[0]]};
    wire drain_order_bad=drain_payload_eligible
        &&((issued_q[drain_target[0]]>=typed_descriptor_q[drain_target[0]][224:216])
            ||({1'b0,drain_local_pixel}!=issued_q[drain_target[0]])
            ||(drain_tag!=expected_drain_tag)||drain_tag_duplicate);
    wire raw_write_payload_bad=data_eligible && raw_write_valid
        &&(region_phase_q[raw_write_target]==RAW_ACTIVE)
        &&(!region_contains(raw_write_target,raw_write_unit,raw_write_row)
            ||(raw_write_byte_enable==2'b00));
    wire raw_read_payload_bad=data_eligible && raw_read_valid
        &&(region_phase_q[raw_read_target]==RAW_ACTIVE)
        &&(!region_contains(raw_read_target,raw_read_unit,raw_read_row)
            ||raw_tag_duplicate);

    // Three credits: two FIFO entries plus one native return. Old raw ready
    // supplies candidate capacity; current K and actual public pop do not.
    assign candidate_rsp_valid=private_run && (fifo_count_q!=2'd0);
    assign candidate_fifo_pop=candidate_rsp_valid && rsp_ready;
    assign candidate_fifo_space=(fifo_count_q<2'd2)||candidate_fifo_pop;
    assign candidate_pending_push=private_run && pending_valid_q && candidate_fifo_space;
    wire native_credit=!pending_valid_q||candidate_pending_push;
    wire data_grant_allowed=data_eligible && (bank_phase_q==BANK_ACTIVE);
    wire typed_write_eligible=data_grant_allowed && !write_target[1]
        &&(region_phase_q[write_target]==FILL);
    wire typed_drain_eligible=data_grant_allowed && !drain_target[1]
        &&(region_phase_q[drain_target]==DRAIN);
    assign candidate_write_ready=typed_write_eligible;
    assign candidate_raw_write_ready=data_grant_allowed
        &&(region_phase_q[raw_write_target]==RAW_ACTIVE)
        &&!(write_valid&&typed_write_eligible);
    assign candidate_drain_ready=typed_drain_eligible && native_credit;
    assign candidate_raw_read_ready=data_grant_allowed
        &&(region_phase_q[raw_read_target]==RAW_ACTIVE) && native_credit
        &&!(drain_valid&&typed_drain_eligible);
    wire candidate_typed_write=write_valid && candidate_write_ready;
    wire candidate_raw_write=raw_write_valid && candidate_raw_write_ready;
    wire candidate_typed_read=drain_valid && candidate_drain_ready;
    wire candidate_raw_read=raw_read_valid && candidate_raw_read_ready;
    assign candidate_write_fire=candidate_typed_write||candidate_raw_write;
    assign candidate_read_fire=candidate_typed_read||candidate_raw_read;
    assign candidate_write_is_raw=candidate_raw_write;
    assign candidate_read_is_raw=candidate_raw_read;
    assign candidate_write_target=candidate_raw_write ? raw_write_target : write_target;
    assign candidate_read_target=candidate_raw_read ? raw_read_target : drain_target;

    wire [9:0] typed_write_base=write_target[0] ? 10'd128 : 10'd0;
    wire [9:0] typed_drain_base=drain_target[0] ? 10'd128 : 10'd0;
    wire [9:0] typed_write_row=typed_write_base+((write_stored_format==2'd0)
        ? {3'd0,write_local_pixel[7:1]} : {2'd0,write_local_pixel});
    wire [9:0] typed_drain_row=typed_drain_base+((drain_stored_format==2'd0)
        ? {3'd0,drain_local_pixel[7:1]} : {2'd0,drain_local_pixel});
    wire [1:0] typed_write_be=(write_stored_format==2'd0)
        ? (write_local_pixel[0] ? 2'b10 : 2'b01) : 2'b11;
    wire [31:0] native_collision;
    genvar native_unit;
    generate
        for (native_unit=0; native_unit<32; native_unit=native_unit+1)
        begin : g_native_decode
            // Only constant generated part selects occur in native buses.
            localparam integer UNIT=native_unit;
            wire raw_a=candidate_raw_write && (raw_write_unit==UNIT[4:0]);
            wire raw_b=candidate_raw_read && (raw_read_unit==UNIT[4:0]);
            wire typed_a, typed_b;
            wire [15:0] typed_data;
            if (native_unit<12) begin : g_low
                assign typed_a=candidate_typed_write && write_mask[native_unit];
                assign typed_b=candidate_typed_read && drain_mask[native_unit];
                assign typed_data=(write_stored_format==2'd0)
                    ? {2{write_value[native_unit*32 +: 8]}}
                    : write_value[native_unit*32 +: 16];
            end else if (native_unit<24) begin : g_high
                localparam integer LANE=native_unit-12;
                assign typed_a=candidate_typed_write && (write_stored_format==2'd1)
                    && write_mask[LANE];
                assign typed_b=candidate_typed_read && (drain_stored_format==2'd1)
                    && drain_mask[LANE];
                assign typed_data=write_value[LANE*32+16 +: 16];
            end else begin : g_raw_only
                assign typed_a=1'b0;
                assign typed_b=1'b0;
                assign typed_data=16'd0;
            end
            assign candidate_native_a_ce[native_unit]=raw_a||typed_a;
            assign candidate_native_a_write_enable[native_unit]=raw_a||typed_a;
            assign candidate_native_a_row[native_unit*10 +: 10]=candidate_raw_write
                ? raw_write_row : typed_write_row;
            assign candidate_native_a_byte_enable[native_unit*2 +: 2]=candidate_raw_write
                ? raw_write_byte_enable : typed_write_be;
            assign candidate_native_a_write_data[native_unit*16 +: 16]=candidate_raw_write
                ? raw_write_data : typed_data;
            assign candidate_native_b_ce[native_unit]=raw_b||typed_b;
            assign candidate_native_b_row[native_unit*10 +: 10]=candidate_raw_read
                ? raw_read_row : typed_drain_row;
            assign native_collision[native_unit]=(raw_a||typed_a)&&(raw_b||typed_b)
                &&(candidate_native_a_row[native_unit*10 +: 10]
                    ==candidate_native_b_row[native_unit*10 +: 10]);
        end
    endgenerate

    // Priority is a public diagnostic convention, not control admission.
    // All presented eligible families are checked even if they lose a grant.
    reg [7:0] current_code;
    reg [31:0] current_tag, current_context, current_destination, current_claim;
    reg [1:0] current_target;
    reg current_typed_fields, current_claim_available;
    reg [11:0] current_lane_error;
    always @* begin
        current_code=8'd0;
        if (control_bad) current_code=8'd1;
        else if (registry_bad) current_code=8'd2;
        else if (certificate_bad) current_code=8'd11;
        else if (write_owner_bad) current_code=8'd3;
        else if (write_order_bad) current_code=8'd4;
        else if (write_error_bad) current_code=8'd5;
        else if (write_extension_bad) current_code=8'd6;
        else if (raw_write_owner_bad||raw_write_payload_bad) current_code=8'd9;
        else if (drain_owner_bad) current_code=8'd7;
        else if (drain_order_bad) current_code=8'd8;
        else if (raw_read_owner_bad||raw_read_payload_bad) current_code=8'd10;
        else if (|native_collision) current_code=8'd12;

        current_tag=32'd0;
        current_context=32'd0;
        current_destination=32'd0;
        current_claim=32'd0;
        current_target=2'd0;
        current_typed_fields=1'b0;
        current_claim_available=1'b0;
        current_lane_error=12'd0;
        case (current_code)
            8'd1,8'd2,8'd11: begin
                current_tag=ctl_tag;
                current_target=ctl_target;
                current_claim_available=(ctl_op!=BANK_BIND)&&(ctl_op!=BANK_RELEASE);
                if (current_claim_available) current_claim=ctl_descriptor_tag;
                if (ctl_op==TILE_CLAIM) begin
                    current_context=ctl_descriptor[270:239];
                    current_destination=ctl_descriptor[302:271];
                    current_typed_fields=1'b1;
                end else if (((ctl_op==SEAL)||(ctl_op==RETIRE)||(ctl_op==RELEASE))
                    &&!ctl_target[1]
                    &&(region_phase_q[ctl_target]>=CLAIM_WAIT)
                    &&(region_phase_q[ctl_target]<=RELEASE_WAIT)) begin
                    current_context=typed_descriptor_q[ctl_target[0]][270:239];
                    current_destination=typed_descriptor_q[ctl_target[0]][302:271];
                    current_typed_fields=1'b1;
                end
            end
            8'd3,8'd4,8'd5,8'd6: begin
                current_tag=write_tag;
                current_target=write_target;
                current_claim=write_descriptor_tag;
                current_claim_available=1'b1;
                current_context=write_context_tag;
                current_destination=write_destination_tag;
                current_typed_fields=1'b1;
                if (current_code==8'd5) current_lane_error=live_write_error;
            end
            8'd9: begin
                current_tag=raw_write_tag;
                current_target=raw_write_target;
                current_claim=raw_write_descriptor_tag;
                current_claim_available=1'b1;
            end
            8'd7,8'd8: begin
                current_tag=drain_tag;
                current_target=drain_target;
                current_claim=drain_descriptor_tag;
                current_claim_available=1'b1;
                if (!drain_target[1]
                    &&(region_phase_q[drain_target]>=CLAIM_WAIT)
                    &&(region_phase_q[drain_target]<=RELEASE_WAIT)) begin
                    current_context=typed_descriptor_q[drain_target[0]][270:239];
                    current_destination=typed_descriptor_q[drain_target[0]][302:271];
                    current_typed_fields=1'b1;
                end
            end
            8'd10: begin
                current_tag=raw_read_tag;
                current_target=raw_read_target;
                current_claim=raw_read_descriptor_tag;
                current_claim_available=1'b1;
            end
            8'd12: begin
                // The winning A packet is primary; candidate B exposes the
                // paired collision reference for the parent's full snapshot.
                current_target=candidate_write_target;
                current_claim_available=1'b1;
                if (candidate_raw_write) begin
                    current_tag=raw_write_tag;
                    current_claim=raw_write_descriptor_tag;
                end else begin
                    current_tag=write_tag;
                    current_claim=write_descriptor_tag;
                    current_context=write_context_tag;
                    current_destination=write_destination_tag;
                    current_typed_fields=1'b1;
                end
            end
            default: begin end
        endcase
    end
    // M1B94T: control observes the exact cause OR, independently of the
    // priority diagnostic encoder above. All malformed eligible families,
    // including stalled arbitration losers, remain terminal.
    wire [3:0] packet_cause_groups /* synthesis syn_keep = 1 */;
    assign packet_cause_groups[0]=control_bad||registry_bad||certificate_bad||write_owner_bad;
    assign packet_cause_groups[1]=write_order_bad||write_error_bad||write_extension_bad||raw_write_owner_bad;
    assign packet_cause_groups[2]=raw_write_payload_bad||drain_owner_bad||drain_order_bad||raw_read_owner_bad;
    assign packet_cause_groups[3]=raw_read_payload_bad;
    wire packet_cause /* synthesis syn_keep = 1 */;
    assign packet_cause=|packet_cause_groups;
    wire own_cause=packet_cause||(|native_collision);
    assign obs_W=packet_cause;
    // Collision observation remains independent of diagnostic priority.
    assign obs_O=|native_collision;
    wire effective_kill=sticky_q||own_cause||external_failed||external_kill;
    assign obs_local_sticky=sticky_q;
    assign obs_current_code=current_code;
    assign obs_record_origin=own_cause ? 2'd1 : 2'd0;
    assign obs_record_available=own_cause
        ? {(bank_phase_q!=BANK_UNBOUND),current_typed_fields,1'b0,
            current_typed_fields,1'b1} : 5'd0;
    assign obs_transaction_tag=current_tag;
    assign obs_context_tag=current_context;
    assign obs_source_tag=32'd0;
    assign obs_destination_tag=current_destination;
    assign obs_lane_error=current_lane_error;
    assign obs_target=current_target;
    assign obs_descriptor_tag=current_claim;
    assign obs_descriptor_available=current_claim_available;
    assign obs_expected_descriptor_available=own_cause && current_claim_available
        &&(region_phase_q[current_target]!=REGION_FREE);
    assign obs_expected_descriptor_tag=obs_expected_descriptor_available
        ? region_tag_q[current_target] : 32'd0;

    assign ctl_ready=candidate_ctl_ready && !effective_kill;
    assign ctl_rsp_valid=private_run && ctl_rsp_valid_q && !effective_kill;
    assign ctl_rsp_op=ctl_rsp_op_q;
    assign ctl_rsp_target=ctl_rsp_target_q;
    assign ctl_rsp_tag=ctl_rsp_tag_q;
    assign ctl_rsp_lease=ctl_rsp_lease_q;
    assign ctl_rsp_job=ctl_rsp_job_q;
    assign ctl_rsp_bank_corr=ctl_rsp_bank_corr_q;
    assign ctl_rsp_descriptor_tag=ctl_rsp_descriptor_tag_q;
    assign write_ready=candidate_write_ready && !effective_kill;
    assign drain_ready=candidate_drain_ready && !effective_kill;
    assign raw_write_ready=candidate_raw_write_ready && !effective_kill;
    assign raw_read_ready=candidate_raw_read_ready && !effective_kill;
    assign rsp_valid=candidate_rsp_valid && !effective_kill;
    assign rsp_payload=fifo_head[383:0];
    assign rsp_is_raw=fifo_head_metadata[0];
    assign rsp_target=fifo_head_metadata[2:1];
    assign rsp_tag=fifo_head_metadata[34:3];
    assign rsp_lease=fifo_head_metadata[98:35];
    assign rsp_job=fifo_head_metadata[162:99];
    assign rsp_bank_corr=fifo_head_metadata[194:163];
    assign rsp_descriptor_tag=fifo_head_metadata[226:195];
    assign rsp_format=fifo_head_metadata[228:227];
    assign rsp_lane_mask=fifo_head_metadata[240:229];
    assign rsp_local_pixel=fifo_head_metadata[248:241];
    assign rsp_global_pixel=fifo_head_metadata[264:249];
    assign rsp_context_tag=fifo_head_metadata[296:265];
    assign rsp_destination_tag=fifo_head_metadata[328:297];
    assign rsp_raw_unit=fifo_head_metadata[333:329];
    assign rsp_raw_row=fifo_head_metadata[343:334];
    assign native_a_ce=candidate_native_a_ce & {32{rst_n && !effective_kill}};
    assign native_a_write_enable=candidate_native_a_write_enable
        & {32{rst_n && !effective_kill}};
    assign native_b_ce=candidate_native_b_ce & {32{rst_n && !effective_kill}};
    assign native_a_row=candidate_native_a_row;
    assign native_a_byte_enable=candidate_native_a_byte_enable;
    assign native_a_write_data=candidate_native_a_write_data;
    assign native_b_row=candidate_native_b_row;

    wire control_fire=candidate_ctl_fire && !effective_kill;
    wire control_reply_pop=ctl_rsp_valid && ctl_rsp_ready;
    wire typed_write_fire=candidate_typed_write && !effective_kill;
    wire read_fire=candidate_read_fire && !effective_kill;
    wire typed_read_fire=candidate_typed_read && !effective_kill;
    wire fifo_pop=rsp_valid && rsp_ready;
    wire pending_push=candidate_pending_push && !effective_kill;
    wire [343:0] read_metadata=candidate_raw_read
        ? {raw_read_row,raw_read_unit,32'd0,32'd0,16'd0,8'd0,12'd0,2'd0,
            raw_read_descriptor_tag,raw_read_bank_corr,raw_read_job,raw_read_lease,
            raw_read_tag,raw_read_target,1'b1}
        : {10'd0,5'd0,typed_descriptor_q[drain_target[0]][302:271],typed_descriptor_q[drain_target[0]][270:239],
            drain_global_q[drain_target[0]],drain_local_pixel,drain_mask,
            drain_stored_format,drain_descriptor_tag,drain_bank_corr,drain_job,
            drain_lease,drain_tag,drain_target,1'b0};

    wire [383:0] packed_typed_payload;
    genvar pack_lane;
    generate
        for (pack_lane=0; pack_lane<12; pack_lane=pack_lane+1) begin : g_pack_lane
            wire [15:0] low_word=native_b_read_data[pack_lane*16 +: 16];
            wire [15:0] high_word=native_b_read_data[(pack_lane+12)*16 +: 16];
            wire [7:0] byte_value=pending_metadata_q[241] ? low_word[15:8] : low_word[7:0];
            wire [31:0] lane_value=(pending_metadata_q[228:227]==2'd0)
                ? {{24{byte_value[7]}},byte_value} : {high_word,low_word};
            assign packed_typed_payload[pack_lane*32 +: 32]=pending_metadata_q[229+pack_lane]
                ? lane_value : 32'd0;
        end
    endgenerate
    wire [15:0] packed_raw_word;
    assign packed_raw_word=
        ((pending_metadata_q[333:329]==5'd0) ? native_b_read_data[0 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd1) ? native_b_read_data[16 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd2) ? native_b_read_data[32 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd3) ? native_b_read_data[48 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd4) ? native_b_read_data[64 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd5) ? native_b_read_data[80 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd6) ? native_b_read_data[96 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd7) ? native_b_read_data[112 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd8) ? native_b_read_data[128 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd9) ? native_b_read_data[144 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd10) ? native_b_read_data[160 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd11) ? native_b_read_data[176 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd12) ? native_b_read_data[192 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd13) ? native_b_read_data[208 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd14) ? native_b_read_data[224 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd15) ? native_b_read_data[240 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd16) ? native_b_read_data[256 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd17) ? native_b_read_data[272 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd18) ? native_b_read_data[288 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd19) ? native_b_read_data[304 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd20) ? native_b_read_data[320 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd21) ? native_b_read_data[336 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd22) ? native_b_read_data[352 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd23) ? native_b_read_data[368 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd24) ? native_b_read_data[384 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd25) ? native_b_read_data[400 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd26) ? native_b_read_data[416 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd27) ? native_b_read_data[432 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd28) ? native_b_read_data[448 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd29) ? native_b_read_data[464 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd30) ? native_b_read_data[480 +: 16] : 16'd0)
        |         ((pending_metadata_q[333:329]==5'd31) ? native_b_read_data[496 +: 16] : 16'd0);

    wire [383:0] packed_pending_payload=pending_metadata_q[0]
        ? {368'd0,packed_raw_word} : packed_typed_payload;

    assign owner_bank_phase=bank_phase_q;
    assign owner_lease=lease_q;
    assign owner_job=job_q;
    assign owner_corr=bank_corr_q;
    assign read_credits=fifo_count_q+{1'b0,pending_valid_q};
    // Empty is transport occupancy only; region/bank ownership is separate.
    assign empty=!ctl_rsp_valid_q && !pending_valid_q && (fifo_count_q==2'd0);
    assign fault=rst_n && effective_kill;
    assign diagnostic_valid=diagnostic_valid_q;
    assign diagnostic_code=diagnostic_code_q;
    assign diagnostic_tag=diagnostic_tag_q;
    assign diagnostic_descriptor_tag=diagnostic_descriptor_tag_q;
    genvar status_region;
    generate
        for (status_region=0; status_region<4; status_region=status_region+1)
        begin : g_status_region
            assign owner_region_phases[status_region*4 +: 4]=region_phase_q[status_region];
            assign owner_descriptor_tags[status_region*32 +: 32]=region_tag_q[status_region];
            assign owner_read_refs[status_region*2 +: 2]=region_refs_q[status_region];
        end
        for (status_region=0; status_region<2; status_region=status_region+1)
        begin : g_status_typed
            assign owner_typed_descriptors[status_region*335 +: 335]=typed_descriptor_q[status_region];
            assign owner_written[status_region*9 +: 9]=written_q[status_region];
            assign owner_issued[status_region*9 +: 9]=issued_q[status_region];
            assign owner_acked[status_region*9 +: 9]=acked_q[status_region];
        end
    endgenerate

    // Combined read-reference next values account for a new native issue
    // and an actual old reply ACK together. Moving pending into FIFO does
    // not retire a reference. The three global credits bound each region.
    wire [7:0] next_region_refs;
    genvar reference_region;
    generate
        for (reference_region=0; reference_region<4; reference_region=reference_region+1)
        begin : g_reference_next
            localparam integer TARGET=reference_region;
            wire add_reference=read_fire&&(candidate_read_target==TARGET[1:0]);
            wire remove_reference=fifo_pop&&(fifo_head_metadata[2:1]==TARGET[1:0]);
            assign next_region_refs[reference_region*2 +: 2]=
                region_refs_q[reference_region]+{1'b0,add_reference}
                    -{1'b0,remove_reference};
        end
    endgenerate
    wire [4:0] write_live_count=mask_count(write_mask);
    wire [12:0] write_useful_increment=(write_stored_format==2'd1)
        ? {6'd0,write_live_count,2'd0} : {8'd0,write_live_count};

    integer region_index;
    integer typed_index;
    always @(posedge clk) begin
        if (!rst_n) begin
            bank_phase_q<=BANK_UNBOUND;
            ctl_rsp_valid_q<=1'b0;
            pending_valid_q<=1'b0;
            fifo_head_q<=1'b0;
            fifo_tail_q<=1'b0;
            fifo_count_q<=2'd0;
            sticky_q<=1'b0;
            diagnostic_valid_q<=1'b0;
            for (region_index=0; region_index<4; region_index=region_index+1) begin
                region_phase_q[region_index]<=REGION_FREE;
                region_refs_q[region_index]<=2'd0;
            end
            for (typed_index=0; typed_index<2; typed_index=typed_index+1) begin
                written_q[typed_index]<=9'd0;
                issued_q[typed_index]<=9'd0;
                acked_q[typed_index]<=9'd0;
                useful_bytes_q[typed_index]<=13'd0;
                write_x_q[typed_index]<=16'd0;
                drain_x_q[typed_index]<=16'd0;
                write_global_q[typed_index]<=16'd0;
                drain_global_q[typed_index]<=16'd0;
            end
            // No resets for RAM, descriptors, owner payloads, FIFO payloads,
            // pending metadata, control-reply payloads or diagnostic payloads.
        end else begin
            // Own first observation is retained even if parent K kills this
            // edge. Registered F excludes secondary records. Mode0 ignores F.
            if (!sticky_q && !external_failed && own_cause) begin
                sticky_q<=1'b1;
                diagnostic_valid_q<=1'b1;
                diagnostic_code_q<=current_code;
                diagnostic_tag_q<=current_tag;
                diagnostic_descriptor_tag_q<=current_claim;
            end
            if (private_run && !effective_kill) begin
                if (control_fire) begin
                    ctl_rsp_valid_q<=1'b1;
                    ctl_rsp_op_q<=ctl_op;
                    ctl_rsp_target_q<=ctl_target;
                    ctl_rsp_tag_q<=ctl_tag;
                    ctl_rsp_lease_q<=ctl_lease;
                    ctl_rsp_job_q<=ctl_job;
                    ctl_rsp_bank_corr_q<=ctl_bank_corr;
                    ctl_rsp_descriptor_tag_q<=ctl_descriptor_tag;
                    case (ctl_op)
                        BANK_BIND: begin
                            lease_q<=ctl_lease;
                            job_q<=ctl_job;
                            bank_corr_q<=ctl_bank_corr;
                            bank_phase_q<=BANK_BIND_WAIT;
                        end
                        TILE_CLAIM: begin
                            region_phase_q[ctl_target]<=CLAIM_WAIT;
                            region_tag_q[ctl_target]<=ctl_descriptor_tag;
                            typed_descriptor_q[ctl_target[0]]<=ctl_descriptor;
                            written_q[ctl_target[0]]<=9'd0;
                            issued_q[ctl_target[0]]<=9'd0;
                            acked_q[ctl_target[0]]<=9'd0;
                            useful_bytes_q[ctl_target[0]]<=13'd0;
                            write_x_q[ctl_target[0]]<=claim_x;
                            drain_x_q[ctl_target[0]]<=claim_x;
                            write_global_q[ctl_target[0]]<=claim_origin[15:0];
                            drain_global_q[ctl_target[0]]<=claim_origin[15:0];
                        end
                        SEAL: region_phase_q[ctl_target]<=SEAL_WAIT;
                        RETIRE: region_phase_q[ctl_target]<=RETIRED;
                        RELEASE: region_phase_q[ctl_target]<=RELEASE_WAIT;
                        RAW_CLAIM: begin
                            region_phase_q[ctl_target]<=RAW_WAIT;
                            region_tag_q[ctl_target]<=ctl_descriptor_tag;
                        end
                        RAW_RELEASE: region_phase_q[ctl_target]<=RAW_RELEASE_WAIT;
                        BANK_RELEASE: bank_phase_q<=BANK_RELEASE_WAIT;
                    endcase
                end
                // Old reply capacity is deliberately not recycled until the
                // next edge. Phase activation/owner release occurs ONLY ACK.
                if (control_reply_pop) begin
                    ctl_rsp_valid_q<=1'b0;
                    case (ctl_rsp_op_q)
                        BANK_BIND: bank_phase_q<=BANK_ACTIVE;
                        TILE_CLAIM: region_phase_q[ctl_rsp_target_q]<=FILL;
                        SEAL: region_phase_q[ctl_rsp_target_q]<=DRAIN;
                        RETIRE: begin end
                        RELEASE,RAW_RELEASE: begin
                            region_phase_q[ctl_rsp_target_q]<=REGION_FREE;
                            region_tag_q[ctl_rsp_target_q]<=32'd0;
                        end
                        RAW_CLAIM: region_phase_q[ctl_rsp_target_q]<=RAW_ACTIVE;
                        BANK_RELEASE: begin
                            bank_phase_q<=BANK_UNBOUND;
                            lease_q<=64'd0;
                            job_q<=64'd0;
                            bank_corr_q<=32'd0;
                        end
                    endcase
                end

                // Pending raw DO is consumed before a same-edge new B read;
                // NBA/native-edge ordering preserves the OLD pending return.
                if (pending_push) begin
                    if (fifo_tail_q)
                        fifo1_q<={pending_metadata_q,packed_pending_payload};
                    else
                        fifo0_q<={pending_metadata_q,packed_pending_payload};
                    fifo_tail_q<=!fifo_tail_q;
                end
                if (fifo_pop) fifo_head_q<=!fifo_head_q;
                case ({pending_push,fifo_pop})
                    2'b10: fifo_count_q<=fifo_count_q+2'd1;
                    2'b01: fifo_count_q<=fifo_count_q-2'd1;
                    default: begin end
                endcase
                if (read_fire) begin
                    pending_valid_q<=1'b1;
                    pending_metadata_q<=read_metadata;
                end else if (pending_push) pending_valid_q<=1'b0;

                for (region_index=0; region_index<4; region_index=region_index+1)
                    region_refs_q[region_index]<=next_region_refs[region_index*2 +: 2];

                for (typed_index=0; typed_index<2; typed_index=typed_index+1) begin
                    if (typed_write_fire && (write_target==typed_index[1:0])) begin
                        written_q[typed_index]<=written_q[typed_index]+9'd1;
                        useful_bytes_q[typed_index]<=useful_bytes_q[typed_index]
                            +write_useful_increment;
                        if ((written_q[typed_index]+9'd1)==typed_descriptor_q[typed_index][224:216])
                            region_phase_q[typed_index]<=FULL;
                        else if (({1'b0,write_x_q[typed_index]}+17'd1)
                            ==({1'b0,typed_descriptor_q[typed_index][167:152]}
                                +{1'b0,typed_descriptor_q[typed_index][199:184]})) begin
                            write_x_q[typed_index]<=typed_descriptor_q[typed_index][167:152];
                            write_global_q[typed_index]<=write_global_q[typed_index]
                                +typed_descriptor_q[typed_index][135:120]
                                -typed_descriptor_q[typed_index][199:184]+16'd1;
                        end else begin
                            write_x_q[typed_index]<=write_x_q[typed_index]+16'd1;
                            write_global_q[typed_index]<=write_global_q[typed_index]+16'd1;
                        end
                    end
                    if (typed_read_fire && (drain_target==typed_index[1:0])) begin
                        issued_q[typed_index]<=issued_q[typed_index]+9'd1;
                        if ((issued_q[typed_index]+9'd1)<typed_descriptor_q[typed_index][224:216]) begin
                            if (({1'b0,drain_x_q[typed_index]}+17'd1)
                                ==({1'b0,typed_descriptor_q[typed_index][167:152]}
                                    +{1'b0,typed_descriptor_q[typed_index][199:184]})) begin
                                drain_x_q[typed_index]<=typed_descriptor_q[typed_index][167:152];
                                drain_global_q[typed_index]<=drain_global_q[typed_index]
                                    +typed_descriptor_q[typed_index][135:120]
                                    -typed_descriptor_q[typed_index][199:184]+16'd1;
                            end else begin
                                drain_x_q[typed_index]<=drain_x_q[typed_index]+16'd1;
                                drain_global_q[typed_index]<=drain_global_q[typed_index]+16'd1;
                            end
                        end
                    end
                    if (fifo_pop && !fifo_head_metadata[0]
                        &&(fifo_head_metadata[2:1]==typed_index[1:0])) begin
                        acked_q[typed_index]<=acked_q[typed_index]+9'd1;
                        if (((acked_q[typed_index]+9'd1)==typed_descriptor_q[typed_index][224:216])
                            &&(next_region_refs[typed_index*2 +: 2]==2'd0))
                            region_phase_q[typed_index]<=WAIT_DDR;
                    end
                end
            end
        end
    end
endmodule

// Private full160-bit equality. No retained state or partial/hash identity.
/* verilator lint_off DECLFILENAME */
module eits_output_bank_identity_equal (
    input wire [159:0] lhs,
    input wire [159:0] rhs,
    output wire equal
);
/* verilator lint_on DECLFILENAME */
    wire [79:0] pair_match /* synthesis syn_keep = 1 */;
    wire [19:0] group4_match /* synthesis syn_keep = 1 */;
    wire [4:0] group16_match /* synthesis syn_keep = 1 */;
    wire [1:0] final_match /* synthesis syn_keep = 1 */;
    genvar pair_index, group4_index, group16_index;
    generate
        for (pair_index=0;pair_index<80;pair_index=pair_index+1) begin : g_pair
            assign pair_match[pair_index]=~(lhs[pair_index*2]^rhs[pair_index*2])
                & ~(lhs[pair_index*2+1]^rhs[pair_index*2+1]);
        end
        for (group4_index=0;group4_index<20;group4_index=group4_index+1) begin : g_group4
            assign group4_match[group4_index]=&pair_match[group4_index*4 +: 4];
        end
        for (group16_index=0;group16_index<5;group16_index=group16_index+1) begin : g_group16
            assign group16_match[group16_index]=&group4_match[group16_index*4 +: 4];
        end
    endgenerate
    assign final_match[0]=&group16_match[3:0];
    assign final_match[1]=group16_match[4];
    assign equal=&final_match;
endmodule
