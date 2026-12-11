// C3 M1B82: finite seven-pair ADD controller, always F/K guarded.
// One unchanged eits_add_vector is the only instantiated numeric block.
// Shared source/RQ/output services and their raw capacities are external.
// The parent publishes immutable layout/numeric/full-reference records and
// owns all LOAD, hub/context/claim commands, DDR retirement and quarantine.
// Numeric DONE is not a source/output/DDR lease release or a frame commit.
// First K may advance private numeric work; every semantic record freezes,
// alignment is then invalid and common reset is mandatory. No retry/abort.
// Reset clears validity/control only; raw/scaled/config payload is not erased.
// II2 and warm16/cold>=5 are conditional schedules, not timing/service proofs.
module eits_add_pair_controller (
    input wire clk,
    input wire rst_n,
    input wire guard_failed,
    input wire guard_kill,
    input wire cmd_valid,
    input wire [1961:0] cmd_config,
    input wire trusted_tag_block_reserved,
    output wire cmd_ready,
    output wire candidate_cmd_ready,
    input wire done_ready,
    output wire done_valid,
    output wire candidate_done_valid,
    output wire [1241:0] done_header,
    output wire [7:0] done_pairs,
    output wire [31:0] done_useful_bytes,
    input wire [247:0] trusted_source_status,
    input wire [91:0] trusted_rq_status,
    input wire [529:0] trusted_output_status,
    input wire src_req_ready,
    input wire src_candidate_req_ready,
    output wire src_req_valid,
    output wire src_req_pool,
    output wire [63:0] src_req_lease,
    output wire [63:0] src_req_job,
    output wire [1:0] src_req_depth_a,
    output wire [1:0] src_req_depth_b,
    output wire [9:0] src_req_row_a,
    output wire [9:0] src_req_row_b,
    output wire [3:0] src_req_selector,
    output wire src_req_packed_s1,
    output wire [15:0] src_req_tail,
    output wire [31:0] src_req_tag,
    input wire src_rsp_valid,
    input wire src_candidate_rsp_valid,
    input wire [1:0] src_rsp_kind,
    input wire src_rsp_pool,
    input wire [63:0] src_rsp_lease,
    input wire [63:0] src_rsp_job,
    input wire [127:0] src_rsp_shared,
    input wire [15:0] src_rsp_dense_tail,
    input wire [31:0] src_rsp_tag,
    output wire src_rsp_ready,
    input wire rq_req_ready,
    input wire rq_candidate_req_ready,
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
    input wire rq_rsp_valid,
    input wire rq_candidate_rsp_valid,
    input wire [189:0] rq_rsp_metadata,
    input wire [383:0] rq_rsp_payload,
    input wire [11:0] rq_rsp_error,
    input wire [2:0] rq_credits_used,
    output wire rq_rsp_ready,
    input wire write_ready,
    input wire candidate_write_ready,
    output wire write_valid,
    output wire [1:0] write_target,
    output wire [63:0] write_lease,
    output wire [63:0] write_job,
    output wire [31:0] write_bank_corr,
    output wire [31:0] write_descriptor_tag,
    output wire [31:0] write_tag,
    output wire [7:0] write_local_pixel,
    output wire [15:0] write_global_pixel,
    output wire [1:0] write_format,
    output wire [11:0] write_lane_mask,
    output wire [31:0] write_context_tag,
    output wire [31:0] write_destination_tag,
    output wire [383:0] write_value,
    output wire [11:0] write_error,
    output wire candidate_add_in_valid,
    output wire candidate_add_in_ready,
    output wire candidate_add_out_valid,
    output wire [95:0] candidate_add_out_value,
    output wire [11:0] candidate_add_out_lane_mask,
    output wire [11:0] candidate_add_out_error,
    output wire [11:0] candidate_add_out_saturated,
    output wire [31:0] candidate_add_out_tag,
    output wire obs_W,
    output wire obs_O,
    output wire obs_local_sticky,
    output reg [7:0] obs_current_code,
    output reg [1:0] obs_record_origin,
    output reg [4:0] obs_record_available,
    output reg [31:0] obs_transaction_tag,
    output reg [31:0] obs_context_tag,
    output reg [31:0] obs_source_tag,
    output reg [31:0] obs_destination_tag,
    output reg [11:0] obs_lane_error,
    output reg obs_reference_valid,
    output reg [6:0] obs_reference_available,
    output reg [511:0] obs_reference_bundle,
    output wire [2:0] phase,
    output wire [2:0] pairs_used,
    output wire [7:0] allocated_pairs,
    output wire [8:0] source_requests,
    output wire [8:0] source_responses,
    output wire [8:0] rq_requests,
    output wire [8:0] rq_responses,
    output wire [7:0] output_writes,
    output wire producer_join_idle,
    output wire numeric_empty,
    output wire fault
);
    localparam [2:0] P_IDLE=3'd0, P_ARMED=3'd1, P_RUN=3'd2,
        P_DRAIN=3'd3, P_DONE=3'd4;
    reg [2:0] phase_q;
    reg local_sticky;
    reg group_valid;
    reg [1961:0] config_q;
    reg [32:0] tag_highwater_q;
    reg [31:0] next_tags_q;
    reg [15:0] next_global_q;
    reg [7:0] allocated_q, written_q;
    reg [8:0] source_req_q, source_rsp_q, rq_req_q, rq_rsp_q;
    reg [2:0] alloc_ptr_q, source_req_ptr_q, source_rsp_ptr_q;
    reg [2:0] rq_req_ptr_q, rq_rsp_ptr_q;
    reg add_meta_valid_q;
    reg [2:0] add_meta_slot_q;
    reg [6:0] live_q, sent_g0_q, sent_g1_q, got_g0_q, got_g1_q;
    reg [6:0] sent_a_q, sent_b_q, held_a_q, joined_b_q;
    reg [6:0] pixel_q [0:6];
    reg [15:0] global_pixel_q [0:6];
    reg [31:0] s0_q [0:6], s1_q [0:6], j_q [0:6];
    reg [31:0] ta_q [0:6], tb_q [0:6];
    reg [95:0] raw_a_q [0:6], raw_b_q [0:6];
    reg [383:0] scaled_a_q [0:6];
    reg [11:0] a_error_q [0:6];

    // All seven records are physically exposed by constant connections.
    // Literal case arms select OLD heads; these are combinational aliases,
    // not an inferred RAM, a copy register, or an additional payload stage.
    // Record bits: flags[8:0], p[15:9], global[31:16], five tags[191:32],
    // rawA[287:192], rawB[383:288], wideA[767:384], Aerror[779:768].
    wire [779:0] record_bus [0:6];
    genvar record_read;
    generate for (record_read=0;record_read<7;record_read=record_read+1) begin : g_record_read
        assign record_bus[record_read]={a_error_q[record_read],scaled_a_q[record_read],
            raw_b_q[record_read],raw_a_q[record_read],tb_q[record_read],ta_q[record_read],
            j_q[record_read],s1_q[record_read],s0_q[record_read],global_pixel_q[record_read],
            pixel_q[record_read],joined_b_q[record_read],held_a_q[record_read],
            sent_b_q[record_read],sent_a_q[record_read],got_g1_q[record_read],
            got_g0_q[record_read],sent_g1_q[record_read],sent_g0_q[record_read],live_q[record_read]};
    end endgenerate
    reg [779:0] source_req_head;
    always @* begin
        case (source_req_ptr_q)
            3'd0: source_req_head=record_bus[0];
            3'd1: source_req_head=record_bus[1];
            3'd2: source_req_head=record_bus[2];
            3'd3: source_req_head=record_bus[3];
            3'd4: source_req_head=record_bus[4];
            3'd5: source_req_head=record_bus[5];
            3'd6: source_req_head=record_bus[6];
            default: source_req_head=780'd0;
        endcase
    end
    reg [779:0] source_rsp_head;
    always @* begin
        case (source_rsp_ptr_q)
            3'd0: source_rsp_head=record_bus[0];
            3'd1: source_rsp_head=record_bus[1];
            3'd2: source_rsp_head=record_bus[2];
            3'd3: source_rsp_head=record_bus[3];
            3'd4: source_rsp_head=record_bus[4];
            3'd5: source_rsp_head=record_bus[5];
            3'd6: source_rsp_head=record_bus[6];
            default: source_rsp_head=780'd0;
        endcase
    end
    reg [779:0] rq_req_head;
    always @* begin
        case (rq_req_ptr_q)
            3'd0: rq_req_head=record_bus[0];
            3'd1: rq_req_head=record_bus[1];
            3'd2: rq_req_head=record_bus[2];
            3'd3: rq_req_head=record_bus[3];
            3'd4: rq_req_head=record_bus[4];
            3'd5: rq_req_head=record_bus[5];
            3'd6: rq_req_head=record_bus[6];
            default: rq_req_head=780'd0;
        endcase
    end
    reg [779:0] rq_rsp_head;
    always @* begin
        case (rq_rsp_ptr_q)
            3'd0: rq_rsp_head=record_bus[0];
            3'd1: rq_rsp_head=record_bus[1];
            3'd2: rq_rsp_head=record_bus[2];
            3'd3: rq_rsp_head=record_bus[3];
            3'd4: rq_rsp_head=record_bus[4];
            3'd5: rq_rsp_head=record_bus[5];
            3'd6: rq_rsp_head=record_bus[6];
            default: rq_rsp_head=780'd0;
        endcase
    end
    reg [779:0] add_head;
    always @* begin
        case (add_meta_slot_q)
            3'd0: add_head=record_bus[0];
            3'd1: add_head=record_bus[1];
            3'd2: add_head=record_bus[2];
            3'd3: add_head=record_bus[3];
            3'd4: add_head=record_bus[4];
            3'd5: add_head=record_bus[5];
            3'd6: add_head=record_bus[6];
            default: add_head=780'd0;
        endcase
    end

    function [2:0] ring_next;
        input [2:0] ptr;
        begin ring_next=(ptr==3'd6)?3'd0:ptr+3'd1; end
    endfunction
    function [511:0] mask_references;
        input [511:0] bundle;
        input [6:0] available;
        reg [31:0] unused_bundle_reserved;
        begin
            unused_bundle_reserved=bundle[511:480];
            mask_references=512'd0;
            if (available[0]) mask_references[95:0]=bundle[95:0];
            if (available[1]) mask_references[159:96]=bundle[159:96];
            if (available[2]) mask_references[223:160]=bundle[223:160];
            if (available[3]) mask_references[287:224]=bundle[287:224];
            if (available[4]) mask_references[351:288]=bundle[351:288];
            if (available[5]) mask_references[447:352]=bundle[447:352];
            if (available[6]) mask_references[479:448]=bundle[479:448];
        end
    endfunction

    wire private_run=rst_n && !local_sticky && !guard_failed;
    wire [334:0] c_desc=cmd_config[334:0];
    wire [15:0] c_channels=c_desc[87:72], c_base=c_desc[103:88];
    wire [15:0] c_h=c_desc[119:104], c_w=c_desc[135:120];
    wire [15:0] c_y=c_desc[151:136], c_x=c_desc[167:152];
    wire [15:0] c_th=c_desc[183:168], c_tw=c_desc[199:184];
    wire [15:0] c_plane=c_desc[215:200];
    wire [8:0] c_t=c_desc[224:216];
    wire [11:0] c_mask=c_desc[238:227];
    wire [511:0] c_refs=cmd_config[1241:730];
    wire [6:0] c_ref_available=cmd_config[729:723];
    wire [32:0] c_tag_count=({24'd0,c_t}<<2)+{24'd0,c_t};
    wire [32:0] c_tag_end={1'b0,cmd_config[721:690]}+c_tag_count;
    wire [32:0] c_drain_end={1'b0,c_desc[334:303]}+{24'd0,c_t}-33'd1;
    wire [16:0] c_remaining_w={1'b0,c_w}-{1'b0,c_x};
    wire [15:0] c_expected_tw=(c_remaining_w>=17'd16)?16'd16:c_remaining_w[15:0];
    wire [11:0] c_expected_mask=(c_base==16'd24)?12'h0ff:12'hfff;
    wire c_shape=(c_h==16'd24 && c_w==16'd40 && c_plane==16'd960)
        || (c_h==16'd48 && c_w==16'd80 && c_plane==16'd3840)
        || (c_h==16'd96 && c_w==16'd160 && c_plane==16'd15360);
    wire c_schema_bad=!c_shape || c_channels!=16'd32
        || cmd_config[529:528]>=2'd2
        || !(c_base==16'd0 || c_base==16'd12 || c_base==16'd24)
        || c_mask!=c_expected_mask || c_desc[226:225]!=2'd0
        || c_y[15] || c_x[15] || c_y[2:0]!=3'd0 || c_x[3:0]!=4'd0
        || c_y>=c_h || c_x>=c_w || ({1'b0,c_y}+17'd8)>{1'b0,c_h}
        || c_th!=16'd8 || c_tw!=c_expected_tw
        || !(c_tw==16'd8 || c_tw==16'd16)
        || ({1'b0,c_x}+{1'b0,c_tw})>{1'b0,c_w}
        || c_t!=({1'b0,c_tw[7:0]}<<3) || !(c_t==9'd64 || c_t==9'd128)
        || c_drain_end[32];
    wire [11:0] c_numeric_bad;
    genvar numeric_lane;
    generate for (numeric_lane=0;numeric_lane<12;numeric_lane=numeric_lane+1) begin : g_cmd_numeric
        assign c_numeric_bad[numeric_lane]=c_mask[numeric_lane]
            ? (cmd_config[1530+numeric_lane*6 +: 6]>6'd55
                || cmd_config[1890+numeric_lane*6 +: 6]>6'd55)
            : (cmd_config[1242+numeric_lane*24 +: 24]!=24'd0
                || cmd_config[1602+numeric_lane*24 +: 24]!=24'd0
                || cmd_config[1530+numeric_lane*6 +: 6]!=6'd0
                || cmd_config[1890+numeric_lane*6 +: 6]!=6'd0);
    end endgenerate
    wire c_numeric_ref_bad=(|c_numeric_bad) || !cmd_config[722]
        || !(c_ref_available==7'h5f || c_ref_available==7'h7f)
        || c_refs!=mask_references(c_refs,c_ref_available)
        || c_refs[479:448]!=cmd_config[657:626]
        || {1'b0,cmd_config[721:690]}<tag_highwater_q
        || c_tag_end>33'h100000000;
    // Frozen widths permit exact constant-coefficient first-pixel arithmetic.
    // No generic input-width multiplier or added setup pipeline is used.
    wire [31:0] c_y32={16'd0,c_y};
    wire [31:0] c_row_base=(c_w==16'd40)?((c_y32<<5)+(c_y32<<3)):
        ((c_w==16'd80)?((c_y32<<6)+(c_y32<<4)):((c_y32<<7)+(c_y32<<5)));
    wire [31:0] c_first_global=c_row_base+{16'd0,c_x};

    wire [334:0] desc=config_q[334:0];
    wire [8:0] total_pairs=desc[224:216];
    wire [8:0] request_limit=total_pairs<<1;
    wire [11:0] lane_mask=desc[238:227];
    wire [15:0] plane_elements=desc[215:200];
    wire [15:0] plane_width=desc[135:120], tile_width=desc[199:184];
    wire [31:0] context_tag=desc[270:239], destination_tag=desc[302:271];
    wire [511:0] refs=config_q[1241:730];
    wire [6:0] ref_available=config_q[729:723];
    wire [63:0] group_job=refs[159:96];

    // These parent snapshots are promises for the offered command in IDLE,
    // and retained raw current-owner records while numeric work depends on it.
    wire c_source_match=trusted_source_status[3] && trusted_source_status[4]
        && trusted_source_status[6:5]==2'd0
        && trusted_source_status[7]==cmd_config[335]
        && trusted_source_status[71:8]==cmd_config[399:336]
        && trusted_source_status[135:72]==c_refs[159:96]
        && trusted_source_status[167:136]==cmd_config[689:658]
        && trusted_source_status[183:168]=={7'd0,(c_t<<1)}
        && trusted_source_status[215:184]==cmd_config[431:400]
        && trusted_source_status[231:216]==16'd0
        && trusted_source_status[247:232]==16'd0 && !trusted_source_status[2];
    wire c_rq_match=trusted_rq_status[91] && trusted_rq_status[2:1]==2'd1
        && trusted_rq_status[34:3]==c_desc[270:239]
        && trusted_rq_status[66:35]==c_desc[302:271]
        && trusted_rq_status[74:67]==8'd32
        && trusted_rq_status[90:75]==c_plane;
    // M116: both complete 335-bit descriptors, without carry or new stage.
    wire [167:0] command_desc_pairs /* synthesis syn_keep=1 */;
    wire [167:0] live_desc_pairs /* synthesis syn_keep=1 */;
    wire [41:0] command_desc_groups /* synthesis syn_keep=1 */;
    wire [41:0] live_desc_groups /* synthesis syn_keep=1 */;
    wire [10:0] command_desc_blocks /* synthesis syn_keep=1 */;
    wire [10:0] live_desc_blocks /* synthesis syn_keep=1 */;
    wire [2:0] command_desc_roots /* synthesis syn_keep=1 */;
    wire [2:0] live_desc_roots /* synthesis syn_keep=1 */;
    wire command_desc_equal /* synthesis syn_keep=1 */;
    wire live_desc_equal /* synthesis syn_keep=1 */;
    genvar descriptor_pair, descriptor_group, descriptor_block;
    generate
        for (descriptor_pair=0; descriptor_pair<167; descriptor_pair=descriptor_pair+1) begin : g_descriptor_pair
            assign command_desc_pairs[descriptor_pair]=
                ~(trusted_output_status[195+2*descriptor_pair]^c_desc[2*descriptor_pair])
                & ~(trusted_output_status[196+2*descriptor_pair]^c_desc[2*descriptor_pair+1]);
            assign live_desc_pairs[descriptor_pair]=
                ~(trusted_output_status[195+2*descriptor_pair]^desc[2*descriptor_pair])
                & ~(trusted_output_status[196+2*descriptor_pair]^desc[2*descriptor_pair+1]);
        end
        for (descriptor_group=0; descriptor_group<42; descriptor_group=descriptor_group+1) begin : g_descriptor_group
            assign command_desc_groups[descriptor_group]=&command_desc_pairs[4*descriptor_group +: 4];
            assign live_desc_groups[descriptor_group]=&live_desc_pairs[4*descriptor_group +: 4];
        end
        for (descriptor_block=0; descriptor_block<10; descriptor_block=descriptor_block+1) begin : g_descriptor_block
            assign command_desc_blocks[descriptor_block]=&command_desc_groups[4*descriptor_block +: 4];
            assign live_desc_blocks[descriptor_block]=&live_desc_groups[4*descriptor_block +: 4];
        end
    endgenerate
    assign command_desc_pairs[167]=~(trusted_output_status[529]^c_desc[334]);
    assign live_desc_pairs[167]=~(trusted_output_status[529]^desc[334]);
    assign command_desc_blocks[10]=&command_desc_groups[41:40];
    assign live_desc_blocks[10]=&live_desc_groups[41:40];
    assign command_desc_roots[0]=&command_desc_blocks[3:0];
    assign command_desc_roots[1]=&command_desc_blocks[7:4];
    assign command_desc_roots[2]=&command_desc_blocks[10:8];
    assign live_desc_roots[0]=&live_desc_blocks[3:0];
    assign live_desc_roots[1]=&live_desc_blocks[7:4];
    assign live_desc_roots[2]=&live_desc_blocks[10:8];
    assign command_desc_equal=&command_desc_roots;
    assign live_desc_equal=&live_desc_roots;

    wire c_output_match=trusted_output_status[2:1]==cmd_config[529:528]
        && trusted_output_status[66:3]==cmd_config[593:530]
        && trusted_output_status[130:67]==c_refs[159:96]
        && trusted_output_status[162:131]==cmd_config[625:594]
        && trusted_output_status[194:163]==cmd_config[657:626]
        && command_desc_equal && cmd_config[529:528]<2'd2;
    wire preview_bad=cmd_valid && phase_q==P_IDLE
        && ((trusted_source_status[0] && !c_source_match)
            || (trusted_rq_status[0] && !c_rq_match)
            || (trusted_output_status[0] && !c_output_match));
    wire prerequisites=trusted_source_status[0] && trusted_source_status[3]
        && trusted_source_status[4] && c_source_match
        && trusted_rq_status[0] && trusted_rq_status[91] && c_rq_match
        && trusted_output_status[0] && c_output_match && trusted_tag_block_reserved;
    wire numeric_work_needed=group_valid && {1'b0,written_q}<total_pairs;
    wire live_source_match=trusted_source_status[0] && trusted_source_status[3]
        && trusted_source_status[4] && trusted_source_status[6:5]==2'd0
        && trusted_source_status[7]==config_q[335]
        && trusted_source_status[71:8]==config_q[399:336]
        && trusted_source_status[135:72]==group_job
        && trusted_source_status[167:136]==config_q[689:658]
        && trusted_source_status[183:168]=={7'd0,request_limit}
        && trusted_source_status[215:184]==config_q[431:400]
        && trusted_source_status[231:216]=={7'd0,source_req_q}
        && trusted_source_status[247:232]=={7'd0,source_rsp_q}
        && !(phase_q==P_RUN && source_req_q<request_limit && !trusted_source_status[1])
        && (!trusted_source_status[2] || (source_req_q==request_limit && source_rsp_q==request_limit));
    wire live_rq_match=trusted_rq_status[0] && trusted_rq_status[91]
        && trusted_rq_status[2:1]==2'd1 && trusted_rq_status[34:3]==context_tag
        && trusted_rq_status[66:35]==destination_tag && trusted_rq_status[74:67]==8'd32
        && trusted_rq_status[90:75]==plane_elements;
    wire live_output_match=trusted_output_status[0]
        && trusted_output_status[2:1]==config_q[529:528]
        && trusted_output_status[66:3]==config_q[593:530]
        && trusted_output_status[130:67]==group_job
        && trusted_output_status[162:131]==config_q[625:594]
        && trusted_output_status[194:163]==config_q[657:626]
        && live_desc_equal;
    wire owner_bad=preview_bad || (numeric_work_needed
        && !(live_source_match && live_rq_match && live_output_match));
    wire w1=private_run && cmd_valid && c_schema_bad;
    wire w2=private_run && cmd_valid && c_numeric_ref_bad;
    wire w3=private_run && owner_bad;

    // Independent heads refer only to OLD reserved records. Missing/free
    // records never become a fabricated response or same-edge allocation.
    wire source_req_owned=source_req_ptr_q<3'd7 && source_req_head[0]
        && {1'b0,source_req_head[15:9]}==source_req_q[8:1];
    wire source_rsp_owned=source_rsp_ptr_q<3'd7 && source_rsp_head[0]
        && {1'b0,source_rsp_head[15:9]}==source_rsp_q[8:1];
    wire rq_req_owned=rq_req_ptr_q<3'd7 && rq_req_head[0]
        && {1'b0,rq_req_head[15:9]}==rq_req_q[8:1];
    wire rq_rsp_owned=rq_rsp_ptr_q<3'd7 && rq_rsp_head[0]
        && {1'b0,rq_rsp_head[15:9]}==rq_rsp_q[8:1];
    wire add_owned=add_meta_valid_q && add_meta_slot_q<3'd7 && add_head[0]
        && {1'b0,add_head[15:9]}==written_q && add_head[8];
    wire source_issued=source_rsp_q[0]?source_rsp_head[2]:source_rsp_head[1];
    wire source_uncaptured=source_rsp_q[0]?!source_rsp_head[4]:!source_rsp_head[3];
    wire [15:0] expected_source_tail=(source_rsp_q[0] && desc[103:88]==16'd24)
        ?16'h00f0:16'h0fff;
    wire [31:0] expected_source_tag=source_rsp_q[0]?source_rsp_head[95:64]:source_rsp_head[63:32];
    wire source_key=group_valid && source_rsp_q<request_limit && source_rsp_owned
        && source_issued && src_rsp_kind==2'd0 && src_rsp_pool==config_q[335]
        && src_rsp_lease==config_q[399:336] && src_rsp_job==group_job
        && src_rsp_tag==expected_source_tag && src_rsp_dense_tail==expected_source_tail;
    wire o4=private_run && src_candidate_rsp_valid && !(source_key && source_uncaptured);
    wire [1:0] expected_rq_kind=rq_rsp_q[0]?2'd2:2'd1;
    wire [31:0] expected_rq_tag=rq_rsp_q[0]?rq_rsp_head[191:160]:rq_rsp_head[159:128];
    wire [189:0] expected_rq_metadata={8'd32,plane_elements,desc[95:88],
        rq_rsp_head[31:16],lane_mask,expected_rq_kind,rq_rsp_head[127:96],
        destination_tag,context_tag,expected_rq_tag};
    wire rq_was_admitted=rq_rsp_q[0]?rq_rsp_head[6]:rq_rsp_head[5];
    wire rq_key=group_valid && rq_rsp_q<request_limit && rq_rsp_owned
        && rq_was_admitted && rq_rsp_metadata==expected_rq_metadata;
    wire rq_phase_allowed=rq_rsp_q[0]
        ?(rq_rsp_head[7] && !rq_rsp_head[8])
        :!rq_rsp_head[7];
    wire o5=private_run && rq_candidate_rsp_valid && !(rq_key && rq_phase_allowed);
    wire [11:0] live_rq_error=rq_rsp_error & lane_mask;
    wire o6=private_run && rq_candidate_rsp_valid && rq_key && rq_phase_allowed && (|live_rq_error);
    wire add_alignment=(candidate_add_out_valid!=add_meta_valid_q)
        || (candidate_add_out_valid && add_meta_valid_q
            && (!add_owned || candidate_add_out_tag!=add_head[127:96]
                || candidate_add_out_lane_mask!=lane_mask));
    wire o7=private_run && add_alignment;
    wire [11:0] live_add_error=candidate_add_out_error & lane_mask;
    wire o8=private_run && candidate_add_out_valid && add_owned && !add_alignment && (|live_add_error);

    reg [2:0] live_count, joined_count;
    reg record_invariant_bad;
    integer inv;
    always @* begin
        live_count=3'd0;
        joined_count=3'd0;
        record_invariant_bad=1'b0;
        for (inv=0;inv<7;inv=inv+1) begin
            if (live_q[inv]) begin
                live_count=live_count+3'd1;
                if (joined_b_q[inv]) joined_count=joined_count+3'd1;
                if ({2'd0,pixel_q[inv]}>=total_pairs || {1'b0,pixel_q[inv]}>=allocated_q
                    || {1'b0,pixel_q[inv]}<written_q || global_pixel_q[inv]>=plane_elements
                    || (sent_g1_q[inv] && !sent_g0_q[inv])
                    || (got_g0_q[inv] && !sent_g0_q[inv])
                    || (got_g1_q[inv] && !sent_g1_q[inv])
                    || (sent_a_q[inv] && !(got_g0_q[inv] && got_g1_q[inv]))
                    || (sent_b_q[inv] && !sent_a_q[inv])
                    || (held_a_q[inv] && !sent_a_q[inv])
                    || (joined_b_q[inv] && !(sent_b_q[inv] && held_a_q[inv])))
                    record_invariant_bad=1'b1;
            end
        end
    end
    wire [8:0] unretired_pairs={1'b0,allocated_q}-{1'b0,written_q};
    wire [8:0] source_outstanding=source_req_q-source_rsp_q;
    wire [8:0] rq_outstanding=rq_req_q-rq_rsp_q;
    wire invariant_bad=phase_q>P_DONE || alloc_ptr_q>3'd6 || source_req_ptr_q>3'd6
        || source_rsp_ptr_q>3'd6 || rq_req_ptr_q>3'd6 || rq_rsp_ptr_q>3'd6
        || (add_meta_valid_q && add_meta_slot_q>3'd6)
        || record_invariant_bad || unretired_pairs!={6'd0,live_count}
        || joined_count!={2'd0,add_meta_valid_q}
        || (group_valid && ({1'b0,allocated_q}>total_pairs || written_q>allocated_q
            || source_req_q>request_limit || source_rsp_q>source_req_q
            || rq_req_q>source_rsp_q || rq_rsp_q>rq_req_q
            || written_q>rq_rsp_q[8:1]
            || source_outstanding>9'd3 || rq_outstanding>9'd7
            || rq_outstanding!={6'd0,rq_credits_used}));
    wire o9=private_run && invariant_bad;
    assign obs_W=w1 || w2 || w3;
    assign obs_O=o4 || o5 || o6 || o7 || o8 || o9;
    assign obs_local_sticky=local_sticky;
    wire final_kill=guard_failed || guard_kill || local_sticky || obs_W || obs_O;

    assign numeric_empty=live_count==3'd0 && !candidate_add_out_valid
        && !add_meta_valid_q && rq_credits_used==3'd0 && source_req_q==source_rsp_q;
    assign producer_join_idle=phase_q==P_IDLE && numeric_empty;
    assign candidate_cmd_ready=private_run && phase_q==P_IDLE && prerequisites && numeric_empty;
    assign cmd_ready=candidate_cmd_ready && !final_kill;
    wire command_fire=cmd_valid && cmd_ready;
    assign candidate_done_valid=private_run && phase_q==P_DONE;
    assign done_valid=candidate_done_valid && !final_kill;
    wire done_fire=done_valid && done_ready;
    assign done_header=config_q[1241:0];
    assign done_pairs=total_pairs[7:0];
    wire [31:0] total32={23'd0,total_pairs};
    assign done_useful_bytes=(lane_mask==12'h0ff)?(total32<<3):((total32<<3)+(total32<<2));

    assign src_req_valid=private_run && group_valid
        && (phase_q==P_ARMED || phase_q==P_RUN) && trusted_source_status[1]
        && source_req_q<request_limit && source_req_owned
        && (source_req_q[0]?(source_req_head[1] && !source_req_head[2])
            :!source_req_head[1]);
    assign src_req_pool=config_q[335];
    assign src_req_lease=config_q[399:336];
    assign src_req_job=group_job;
    assign src_req_depth_a=2'd0;
    assign src_req_depth_b=2'd0;
    wire [9:0] source_b={4'd0,source_req_head[15:10]};
    wire [9:0] t10={1'b0,total_pairs};
    assign src_req_row_a=source_req_q[0]?(t10>>1)+source_b:source_b;
    assign src_req_row_b=source_req_q[0]?t10+(t10>>1)+source_b:t10+source_b;
    assign src_req_selector={3'd0,source_req_head[9]};
    assign src_req_packed_s1=1'b0;
    assign src_req_tail=(source_req_q[0] && desc[103:88]==16'd24)?16'h00f0:16'h0fff;
    assign src_req_tag=source_req_q[0]?source_req_head[95:64]:source_req_head[63:32];
    wire source_request_fire=src_req_valid && src_req_ready && !final_kill;
    assign src_rsp_ready=private_run && group_valid && source_rsp_q<request_limit
        && source_rsp_owned && source_issued && source_uncaptured;
    wire source_capture=src_rsp_valid && src_rsp_ready && !final_kill;

    assign rq_req_valid=private_run && group_valid && phase_q!=P_IDLE && phase_q!=P_DONE
        && rq_req_q<request_limit && rq_req_owned && rq_req_head[3] && rq_req_head[4]
        && (rq_req_q[0]?(rq_req_head[5] && !rq_req_head[6]):!rq_req_head[5]);
    assign rq_req_kind=rq_req_q[0]?2'd2:2'd1;
    assign rq_req_transaction_tag=rq_req_q[0]?rq_req_head[191:160]:rq_req_head[159:128];
    assign rq_req_source_tag=rq_req_head[127:96];
    assign rq_req_lane_mask=lane_mask;
    assign rq_req_pixel_index=rq_req_head[31:16];
    assign rq_req_channel_base=desc[95:88];
    assign rq_req_multiplier=rq_req_q[0]?config_q[1889:1602]:config_q[1529:1242];
    assign rq_req_shift=rq_req_q[0]?config_q[1961:1890]:config_q[1601:1530];
    assign rq_req_relu=12'd0;
    assign rq_req_source_error=12'd0;
    genvar acc_lane;
    generate for (acc_lane=0;acc_lane<12;acc_lane=acc_lane+1) begin : g_acc
        wire [7:0] byte_value=rq_req_q[0]?rq_req_head[288+acc_lane*8 +: 8]:
            rq_req_head[192+acc_lane*8 +: 8];
        assign rq_req_acc[acc_lane*32 +: 32]=lane_mask[acc_lane]
            ?{{24{byte_value[7]}},byte_value}:32'd0;
    end endgenerate
    wire rq_request_fire=rq_req_valid && rq_req_ready && !final_kill;
    wire companion_capacity=!add_meta_valid_q || candidate_write_ready;
    assign rq_rsp_ready=private_run && group_valid && rq_rsp_q<request_limit && rq_rsp_owned
        && (rq_rsp_q[0]?(rq_rsp_head[7] && !rq_rsp_head[8]
            && candidate_add_in_ready && companion_capacity):!rq_rsp_head[7]);
    wire rq_capture=rq_rsp_valid && rq_rsp_ready && !final_kill;
    wire b_join=rq_capture && rq_rsp_q[0];
    assign candidate_add_in_valid=private_run && rq_candidate_rsp_valid && group_valid
        && rq_rsp_q[0] && rq_rsp_q<request_limit && rq_rsp_owned && rq_rsp_head[7];
    eits_add_vector u_add (
        .clk(clk),.rst_n(rst_n),.in_valid(candidate_add_in_valid),.in_ready(candidate_add_in_ready),
        .in_a(rq_rsp_head[767:384]),.in_b(rq_rsp_payload),.in_lane_mask(lane_mask),
        .in_error_a(rq_rsp_head[779:768]),.in_error_b(rq_rsp_error),.in_tag(rq_rsp_head[127:96]),
        .out_valid(candidate_add_out_valid),.out_ready(candidate_write_ready),
        .out_value(candidate_add_out_value),.out_lane_mask(candidate_add_out_lane_mask),
        .out_error(candidate_add_out_error),.out_saturated(candidate_add_out_saturated),
        .out_tag(candidate_add_out_tag)
    );
    assign write_valid=private_run && candidate_add_out_valid && add_meta_valid_q && add_owned;
    assign write_target=config_q[529:528];
    assign write_lease=config_q[593:530];
    assign write_job=group_job;
    assign write_bank_corr=config_q[625:594];
    assign write_descriptor_tag=config_q[657:626];
    assign write_tag=candidate_add_out_tag;
    assign write_local_pixel={1'b0,add_head[15:9]};
    assign write_global_pixel=add_head[31:16];
    assign write_format=2'd0;
    assign write_lane_mask=lane_mask;
    assign write_context_tag=context_tag;
    assign write_destination_tag=destination_tag;
    assign write_error=candidate_add_out_error;
    genvar output_lane;
    generate for (output_lane=0;output_lane<12;output_lane=output_lane+1) begin : g_write
        wire [7:0] value_byte=candidate_add_out_value[output_lane*8 +: 8];
        assign write_value[output_lane*32 +: 32]=lane_mask[output_lane]
            ?{{24{value_byte[7]}},value_byte}:32'd0;
    end endgenerate
    wire write_fire=write_valid && write_ready && !final_kill;

    // A blocked ring may finish its already-reserved G1, then reserve the
    // next pair later. This is backpressure, not overwrite or a drop.
    wire after_g1=source_request_fire && source_req_q[0];
    wire needs_next=source_req_q[0]==1'b0 && source_req_q[8:1]==allocated_q;
    wire allocate_later=private_run && group_valid && (phase_q==P_ARMED || phase_q==P_RUN)
        && {1'b0,allocated_q}<total_pairs && alloc_ptr_q<3'd7 && !live_q[alloc_ptr_q]
        && (after_g1 || needs_next) && !final_kill;
    wire allocation_row_end=(tile_width==16'd8)?allocated_q[2:0]==3'd7:allocated_q[3:0]==4'd15;
    wire [16:0] global_step={1'b0,plane_width}-{1'b0,tile_width}+17'd1;
    wire publish_done=private_run && group_valid && phase_q==P_DRAIN
        && {1'b0,written_q}==total_pairs && source_rsp_q==request_limit
        && rq_rsp_q==request_limit && numeric_empty && !final_kill;

    // W3/O9 select a genuinely registered expected ownership record, not an
    // inferred binding for an unrelated presented response packet.
    reg diagnostic_owner_pair;
    reg [31:0] diagnostic_owner_j;
    reg [31:0] diagnostic_owner_transaction;
    always @* begin
        diagnostic_owner_pair=1'b0;
        diagnostic_owner_j=32'd0;
        diagnostic_owner_transaction=32'd0;
        if (source_rsp_owned && source_rsp_q<source_req_q) begin
            diagnostic_owner_pair=1'b1;
            diagnostic_owner_j=source_rsp_head[127:96];
            diagnostic_owner_transaction=expected_source_tag;
        end else if (rq_rsp_owned && rq_rsp_q<rq_req_q) begin
            diagnostic_owner_pair=1'b1;
            diagnostic_owner_j=rq_rsp_head[127:96];
            diagnostic_owner_transaction=expected_rq_tag;
        end else if (add_owned) begin
            diagnostic_owner_pair=1'b1;
            diagnostic_owner_j=add_head[127:96];
            diagnostic_owner_transaction=add_head[127:96];
        end else if (source_req_owned) begin
            diagnostic_owner_pair=1'b1;
            diagnostic_owner_j=source_req_head[127:96];
            diagnostic_owner_transaction=src_req_tag;
        end else if (rq_req_owned && rq_req_q<request_limit) begin
            diagnostic_owner_pair=1'b1;
            diagnostic_owner_j=rq_req_head[127:96];
            diagnostic_owner_transaction=rq_req_transaction_tag;
        end
    end
    always @* begin
        obs_current_code=8'd0;
        obs_record_origin=2'd0;
        obs_record_available=5'd0;
        obs_transaction_tag=32'd0;
        obs_context_tag=32'd0;
        obs_source_tag=32'd0;
        obs_destination_tag=32'd0;
        obs_lane_error=12'd0;
        obs_reference_valid=1'b0;
        obs_reference_available=7'd0;
        obs_reference_bundle=512'd0;
        if (w1 || w2) begin
            obs_current_code=w1?8'd1:8'd2;
            obs_record_origin=2'd1;
            obs_record_available=5'h0f;
            obs_transaction_tag=w1?cmd_config[689:658]:cmd_config[721:690];
            obs_context_tag=c_desc[270:239];
            obs_source_tag=cmd_config[431:400];
            obs_destination_tag=c_desc[302:271];
            obs_reference_available=c_ref_available;
            obs_reference_bundle=mask_references(c_refs,c_ref_available);
        end else if (w3 || (o9 && !(o4 || o5 || o6 || o7 || o8))) begin
            obs_current_code=w3?8'd3:8'd9;
            if (group_valid) begin
                obs_record_origin=2'd2;
                obs_record_available=diagnostic_owner_pair?5'h1f:5'h1a;
                obs_transaction_tag=diagnostic_owner_transaction;
                obs_context_tag=context_tag;
                obs_source_tag=diagnostic_owner_pair?diagnostic_owner_j:32'd0;
                obs_destination_tag=destination_tag;
                obs_reference_valid=config_q[722];
                obs_reference_available=ref_available;
                obs_reference_bundle=mask_references(refs,ref_available);
            end else if (w3) begin
                // No accepted owner exists in an IDLE preview failure.
                obs_record_origin=2'd1;
                obs_record_available=5'h0f;
                obs_transaction_tag=cmd_config[689:658];
                obs_context_tag=c_desc[270:239];
                obs_source_tag=cmd_config[431:400];
                obs_destination_tag=c_desc[302:271];
                obs_reference_available=c_ref_available;
                obs_reference_bundle=mask_references(c_refs,c_ref_available);
            end
        end else if (o4) begin
            obs_current_code=8'd4;
            obs_record_origin=source_key?2'd2:2'd1;
            obs_record_available=source_key?5'h1f:5'h01;
            obs_transaction_tag=src_rsp_tag;
            if (source_key) begin
                obs_context_tag=context_tag;
                obs_source_tag=source_rsp_head[127:96];
                obs_destination_tag=destination_tag;
                obs_reference_valid=config_q[722];
                obs_reference_available=ref_available;
                obs_reference_bundle=mask_references(refs,ref_available);
            end
        end else if (o5 || o6) begin
            obs_current_code=o5?8'd5:8'd6;
            obs_record_origin=rq_key?2'd2:2'd1;
            obs_record_available=rq_key?5'h1f:5'h0f;
            obs_transaction_tag=rq_rsp_metadata[31:0];
            obs_context_tag=rq_rsp_metadata[63:32];
            obs_source_tag=rq_rsp_metadata[127:96];
            obs_destination_tag=rq_rsp_metadata[95:64];
            if (!o5) obs_lane_error=live_rq_error;
            if (rq_key) begin
                obs_reference_valid=config_q[722];
                obs_reference_available=ref_available;
                obs_reference_bundle=mask_references(refs,ref_available);
            end
        end else if (o7) begin
            obs_current_code=8'd7;
            obs_record_origin=2'd1;
            obs_record_available=5'h01;
            obs_transaction_tag=candidate_add_out_tag;
        end else if (o8) begin
            obs_current_code=8'd8;
            obs_record_origin=2'd2;
            obs_record_available=5'h1f;
            obs_transaction_tag=candidate_add_out_tag;
            obs_context_tag=context_tag;
            obs_source_tag=add_head[127:96];
            obs_destination_tag=destination_tag;
            obs_lane_error=live_add_error;
            obs_reference_valid=config_q[722];
            obs_reference_available=ref_available;
            obs_reference_bundle=mask_references(refs,ref_available);
        end
    end

    assign phase=phase_q;
    assign pairs_used=live_count;
    assign allocated_pairs=allocated_q;
    assign source_requests=source_req_q;
    assign source_responses=source_rsp_q;
    assign rq_requests=rq_req_q;
    assign rq_responses=rq_rsp_q;
    assign output_writes=written_q;
    assign fault=rst_n && (local_sticky || obs_W || obs_O || guard_failed || guard_kill);

    always @(posedge clk) begin
        if (!rst_n) begin
            phase_q<=P_IDLE;
            local_sticky<=1'b0;
            group_valid<=1'b0;
            tag_highwater_q<=33'd0;
            allocated_q<=8'd0;
            written_q<=8'd0;
            source_req_q<=9'd0;
            source_rsp_q<=9'd0;
            rq_req_q<=9'd0;
            rq_rsp_q<=9'd0;
            alloc_ptr_q<=3'd0;
            source_req_ptr_q<=3'd0;
            source_rsp_ptr_q<=3'd0;
            rq_req_ptr_q<=3'd0;
            rq_rsp_ptr_q<=3'd0;
            add_meta_valid_q<=1'b0;
        end else begin
            if (!guard_failed && !local_sticky && (obs_W || obs_O)) local_sticky<=1'b1;
            if (!final_kill) begin
                if (command_fire) begin
                    config_q<=cmd_config;
                    group_valid<=1'b1;
                    phase_q<=P_ARMED;
                    tag_highwater_q<=c_tag_end;
                    next_tags_q<=cmd_config[721:690]+32'd5;
                    next_global_q<=c_first_global[15:0]+16'd1;
                    allocated_q<=8'd1;
                    alloc_ptr_q<=3'd1;
                end
                if (source_request_fire) begin
                    source_req_q<=source_req_q+9'd1;
                    if (source_req_q[0]) source_req_ptr_q<=ring_next(source_req_ptr_q);
                    if (source_req_q+9'd1==request_limit) phase_q<=P_DRAIN;
                    else phase_q<=P_RUN;
                end
                if (source_capture) begin
                    source_rsp_q<=source_rsp_q+9'd1;
                    if (source_rsp_q[0]) source_rsp_ptr_q<=ring_next(source_rsp_ptr_q);
                end
                if (rq_request_fire) begin
                    rq_req_q<=rq_req_q+9'd1;
                    if (rq_req_q[0]) rq_req_ptr_q<=ring_next(rq_req_ptr_q);
                end
                if (rq_capture) begin
                    rq_rsp_q<=rq_rsp_q+9'd1;
                    if (rq_rsp_q[0]) rq_rsp_ptr_q<=ring_next(rq_rsp_ptr_q);
                end
                if (write_fire) begin
                    written_q<=written_q+8'd1;
                    add_meta_valid_q<=1'b0;
                end
                if (b_join) begin
                    add_meta_valid_q<=1'b1;
                    add_meta_slot_q<=rq_rsp_ptr_q;
                end
                if (allocate_later) begin
                    allocated_q<=allocated_q+8'd1;
                    alloc_ptr_q<=ring_next(alloc_ptr_q);
                    if ({1'b0,allocated_q}+9'd1<total_pairs) begin
                        next_tags_q<=next_tags_q+32'd5;
                        next_global_q<=allocation_row_end
                            ?next_global_q+global_step[15:0]:next_global_q+16'd1;
                    end
                end
                if (publish_done) phase_q<=P_DONE;
                if (done_fire) begin
                    phase_q<=P_IDLE;
                    group_valid<=1'b0;
                    allocated_q<=8'd0;
                    written_q<=8'd0;
                    source_req_q<=9'd0;
                    source_rsp_q<=9'd0;
                    rq_req_q<=9'd0;
                    rq_rsp_q<=9'd0;
                    alloc_ptr_q<=3'd0;
                    source_req_ptr_q<=3'd0;
                    source_rsp_ptr_q<=3'd0;
                    rq_req_ptr_q<=3'd0;
                    rq_rsp_ptr_q<=3'd0;
                end
            end
        end
    end

    genvar slot;
    generate for (slot=0;slot<7;slot=slot+1) begin : g_record
        localparam [2:0] SLOT=slot;
        wire slot_allocate=(command_fire && SLOT==3'd0) || (allocate_later && alloc_ptr_q==SLOT);
        wire [31:0] allocated_tags=command_fire?cmd_config[721:690]:next_tags_q;
        wire [6:0] allocated_pixel=command_fire?7'd0:allocated_q[6:0];
        wire [15:0] allocated_global=command_fire?c_first_global[15:0]:next_global_q;
        always @(posedge clk) begin
            if (!rst_n) begin
                live_q[slot]<=1'b0;
                sent_g0_q[slot]<=1'b0;
                sent_g1_q[slot]<=1'b0;
                got_g0_q[slot]<=1'b0;
                got_g1_q[slot]<=1'b0;
                sent_a_q[slot]<=1'b0;
                sent_b_q[slot]<=1'b0;
                held_a_q[slot]<=1'b0;
                joined_b_q[slot]<=1'b0;
            end else if (!final_kill) begin
                if (slot_allocate) begin
                    live_q[slot]<=1'b1;
                    pixel_q[slot]<=allocated_pixel;
                    global_pixel_q[slot]<=allocated_global;
                    s0_q[slot]<=allocated_tags;
                    s1_q[slot]<=allocated_tags+32'd1;
                    j_q[slot]<=allocated_tags+32'd2;
                    ta_q[slot]<=allocated_tags+32'd3;
                    tb_q[slot]<=allocated_tags+32'd4;
                    sent_g0_q[slot]<=1'b0;
                    sent_g1_q[slot]<=1'b0;
                    got_g0_q[slot]<=1'b0;
                    got_g1_q[slot]<=1'b0;
                    sent_a_q[slot]<=1'b0;
                    sent_b_q[slot]<=1'b0;
                    held_a_q[slot]<=1'b0;
                    joined_b_q[slot]<=1'b0;
                end else begin
                    if (source_request_fire && source_req_ptr_q==SLOT) begin
                        if (source_req_q[0]) sent_g1_q[slot]<=1'b1;
                        else sent_g0_q[slot]<=1'b1;
                    end
                    if (source_capture && source_rsp_ptr_q==SLOT) begin
                        if (source_rsp_q[0]) got_g1_q[slot]<=1'b1;
                        else got_g0_q[slot]<=1'b1;
                    end
                    if (rq_request_fire && rq_req_ptr_q==SLOT) begin
                        if (rq_req_q[0]) sent_b_q[slot]<=1'b1;
                        else sent_a_q[slot]<=1'b1;
                    end
                    if (rq_capture && rq_rsp_ptr_q==SLOT) begin
                        if (rq_rsp_q[0]) joined_b_q[slot]<=1'b1;
                        else begin
                            held_a_q[slot]<=1'b1;
                            a_error_q[slot]<=live_rq_error;
                        end
                    end
                    if (write_fire && add_meta_slot_q==SLOT) begin
                        live_q[slot]<=1'b0;
                        sent_g0_q[slot]<=1'b0;
                        sent_g1_q[slot]<=1'b0;
                        got_g0_q[slot]<=1'b0;
                        got_g1_q[slot]<=1'b0;
                        sent_a_q[slot]<=1'b0;
                        sent_b_q[slot]<=1'b0;
                        held_a_q[slot]<=1'b0;
                        joined_b_q[slot]<=1'b0;
                    end
                end
            end
        end
        genvar data_lane;
        for (data_lane=0;data_lane<12;data_lane=data_lane+1) begin : g_payload
            if (data_lane<8) begin : g_a_g0
                always @(posedge clk) if (rst_n && !final_kill && source_capture
                    && source_rsp_ptr_q==SLOT && !source_rsp_q[0])
                    raw_a_q[slot][data_lane*8 +: 8]<=src_rsp_shared[data_lane*8 +: 8];
            end else begin : g_a_g1
                always @(posedge clk) if (rst_n && !final_kill && source_capture
                    && source_rsp_ptr_q==SLOT && source_rsp_q[0])
                    raw_a_q[slot][data_lane*8 +: 8]<=lane_mask[data_lane]
                        ?src_rsp_shared[(data_lane-8)*8 +: 8]:8'd0;
            end
            if (data_lane<4) begin : g_b_g0
                always @(posedge clk) if (rst_n && !final_kill && source_capture
                    && source_rsp_ptr_q==SLOT && !source_rsp_q[0])
                    raw_b_q[slot][data_lane*8 +: 8]<=src_rsp_shared[(data_lane+8)*8 +: 8];
            end else begin : g_b_g1
                always @(posedge clk) if (rst_n && !final_kill && source_capture
                    && source_rsp_ptr_q==SLOT && source_rsp_q[0])
                    raw_b_q[slot][data_lane*8 +: 8]<=lane_mask[data_lane]
                        ?src_rsp_shared[data_lane*8 +: 8]:8'd0;
            end
            always @(posedge clk) if (rst_n && !final_kill && rq_capture
                && rq_rsp_ptr_q==SLOT && !rq_rsp_q[0])
                scaled_a_q[slot][data_lane*32 +: 32]<=lane_mask[data_lane]
                    ?rq_rsp_payload[data_lane*32 +: 32]:32'd0;
        end
    end endgenerate

    // Raw child-ready observations are inputs to the contract, not semantic
    // ACKs. Their literal availability is retained without making validators
    // depend on final-K ready or speculative future acceptance.
    wire [31:0] unused_source_union_tail=src_rsp_shared[127:96];
    wire [31:0] unused_drain_end_low=c_drain_end[31:0];
    wire [15:0] unused_first_global_high=c_first_global[31:16];
    wire unused_global_step_carry=global_step[16];
    wire unused_src_candidate_capacity=src_candidate_req_ready;
    wire unused_rq_candidate_capacity=rq_candidate_req_ready;
    // Every head names the same complete record. Unselected fields have no
    // semantic use at that cursor; these aliases explicitly mark those bits.
    wire [673:0] unused_source_req_fields={source_req_head[779:128],
        source_req_head[31:16],source_req_head[8:3]};
    wire [671:0] unused_source_rsp_fields={source_rsp_head[779:128],
        source_rsp_head[31:16],source_rsp_head[8:5]};
    wire [463:0] unused_rq_req_fields={rq_req_head[779:384],rq_req_head[95:32],
        rq_req_head[8:7],rq_req_head[2:1]};
    wire [259:0] unused_rq_rsp_fields={rq_rsp_head[383:192],rq_rsp_head[95:32],
        rq_rsp_head[4:1]};
    wire [722:0] unused_add_fields={add_head[779:128],add_head[95:32],add_head[7:1]};
endmodule
