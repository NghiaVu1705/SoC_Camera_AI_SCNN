`default_nettype none

// C15B9 / C15B9C1: separate, UNLINKED, DECLARED_PROPOSAL frontend.
// Contract: docs/contracts.md [475248:488805], SHA256
// 83604a62179c668a7efd936c7541cbcbe5c3d60411b0e387b0a30ae28678f515;
// C1 [488805:491754], SHA256
// d12ae16bf08ee67548711b6172adff5f998b75205e8bd45c138b5b97bf5d7019.
// No instantiated memory, mean, MAC, DSP, or extra numeric pipeline.
// Existing source-hub / mean aliases were read only. Their source is unchanged.
// No top/loader/graph/production integration or physical timing claim is made.
//
// ALL RECORDS: first-listed field occupies least-significant bits.
// Identity[1663:0]: graph_sha256[255:0], package_sha256[511:256],
// numeric_sha256[767:512], source_layout_sha256[1023:768],
// destination_layout_sha256[1279:1024], epoch[1343:1280],
// frame_id[1407:1344], head_job_id[1471:1408], invocation_id[1535:1472],
// source_tensor_lease[1599:1536], destination_tensor_lease[1663:1600].
// BankBinding[224:0]: pool[0], physical_generation[64:1], bank_job[128:65],
// bind_corr[160:129], publication_ref[224:161]. Logical != physical leases.
// Begin[2279:0]: kind[1:0], scope[3:2], policy[5:4], transaction_tag[37:6],
// identity[1701:38], source[1926:1702], destination[2151:1927],
// dense_tag_base[2183:2152], mean_group_tag_base[2215:2184],
// registry_ref[2279:2216]. kind/scope/policy are all zero only.
// Certificate uses separate valid, Begin, facts[15:0]. Facts in listed order:
// 0 registry_match,1 source_known_compute,2 destination_known_load,
// 3 source_generation_valid,4 destination_generation_valid,
// 5 source_loaded_all_3456,6 destination_loaded_clear,
// 7 destination_capacity_96_words,8 source_immutable,9 producer_closed,
// 10 source_publication_live,11 destination_publication_reserved,
// 12 destination_publication_live,13 source_exclusive,14 destination_exclusive,
// 15 source_live_error. Before publication ACK: 6fff; after: 77bf.
// Store[1929:0]: destination[224:0], identity[1888:225], group[1891:1889],
// lane[1895:1892], ABSOLUTE unit[1901:1896] (U6), row[1911:1902],
// word[1927:1912], byte_enable[1929:1928]. All words BE=3 / high byte=0.
// Publication[1984:0]: identity[1663:0], destination[1888:1664],
// written_word_mask[1984:1889].
// Result[2285:0]: status[1:0],scope[3:2],transaction_tag[35:4],
// identity[1699:36],source[1924:1700],destination[2149:1925],
// dense_request_ACKs[2158:2150],dense_response_ACKs[2167:2159],
// mean_input_ACKs[2176:2168],mean_output_ACKs[2180:2177],
// destination_store_ACKs[2187:2181],written_word_mask[2283:2188],
// source_done_reply_ACK[2284],source_session_release_reply_ACK[2285].
// Diagnostic[3543:0]: code[7:0],stage[11:8],packet_kind[15:12],
// actual_tag[47:16],actual_tag_available[48],expected_tag[80:49],
// expected_tag_available[81],actual_pool[82],actual_pool_available[83],
// actual_generation[147:84],actual_generation_available[148],
// actual_bank_job[212:149],actual_bank_job_available[213],
// offending_identity[1877:214],offending_identity_available[1878],
// owner_record_present[1879],owner_identity[3543:1880].
// Stages0 BEGIN,1 BIND,2 START,3 GATHER,4 MEAN,5 STORE,6 PUBLICATION,
// 7 SOURCE_DONE,8 SOURCE_RELEASE,9 RESULT. Packet kinds0 BEGIN,1 CERT,
// 2 HUB_REPLY,3 DENSE_RESPONSE,4 MEAN_OUTPUT,5 STORE,6 PUBLICATION,
// 7 RESULT,8 NONE. Unavailable diagnostic fields are zero.
//
// Child aliases (direction is FROM THIS FRONTEND): hub_ctl_* = source-hub
// ctl_*, hub_dense_req_* = dense_req_*, hub_rsp_* = rsp_*; mean_in_* =
// mean in_*, mean_out_* = mean out_*. Candidate inputs below are ORIGINAL
// K-independent adapter observations, not already-killed public child outputs.
// Source hub has no such candidate ports itself: an integration adapter MUST
// supply them and suppress winning CE/ACK/state effects with kill. This file
// does not manufacture that adapter or certify directly wiring the hub.
// Private hub/mean intents and response-ready are independent current kill.
// The existing mean guard_kill connects to kill; guard_failed is registered F.
// Store/publication/result have both candidate-valid and killed public-valid;
// ready is raw registered capacity, never derived from current public-valid/K.
// Adapter packet/observed faults inspect original candidate packets/CE.
// Publication ready ACK atomically updates trusted facts on that edge; the
// post-publication facts are required only from the following edge.
// Failed ownership/quarantine lives in the supervisor beyond common reset.
module eits_mean96_service_frontend (
    input wire clk,
    input wire rst_n,
    input wire guard_failed,
    input wire guard_kill,
    input wire begin_valid,
    input wire [2279:0] begin_record,
    output wire candidate_begin_ready,
    output wire begin_ready,
    input wire certificate_valid,
    input wire [2279:0] certificate_begin,
    input wire [15:0] certificate_facts,

    output wire hub_ctl_valid,
    input wire hub_candidate_ctl_ready,
    output wire [1:0] hub_ctl_op,
    output wire hub_ctl_pool,
    output wire [1:0] hub_ctl_kind,
    output wire [63:0] hub_ctl_lease,
    output wire [63:0] hub_ctl_job,
    output wire [31:0] hub_ctl_corr,
    output wire [15:0] hub_ctl_expected_rsp,
    output wire [31:0] hub_ctl_base_tag,
    output wire [3:0] hub_ctl_dw_oh,
    output wire [4:0] hub_ctl_dw_ow,
    output wire hub_ctl_dw_sh2,
    output wire hub_ctl_dw_sw2,
    output wire [11:0] hub_ctl_dw_tail_valid,
    output wire hub_ctl_stem_gray,
    output wire hub_ctl_ocr_edge8,
    output wire hub_ctl_dense_packed_s1,
    input wire hub_candidate_ctl_rsp_valid,
    output wire hub_ctl_rsp_ready,
    input wire [1:0] hub_ctl_rsp_type,
    input wire hub_ctl_rsp_pool,
    input wire [1:0] hub_ctl_rsp_kind,
    input wire [63:0] hub_ctl_rsp_lease,
    input wire [63:0] hub_ctl_rsp_job,
    input wire [31:0] hub_ctl_rsp_corr,

    output wire hub_dense_req_valid,
    input wire hub_candidate_dense_req_ready,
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
    output wire hub_rsp_ready,
    input wire [1:0] hub_rsp_kind,
    input wire hub_rsp_pool,
    input wire [63:0] hub_rsp_lease,
    input wire [63:0] hub_rsp_job,
    input wire [127:0] hub_rsp_shared,
    input wire [15:0] hub_rsp_dense_tail_valid,
    input wire [31:0] hub_rsp_tag,
    input wire hub_packet_fault_now,
    input wire hub_local_fault_sticky,
    input wire hub_observed_collision,

    output wire mean_in_valid,
    input wire mean_candidate_in_ready,
    output wire [1:0] mean_in_kind,
    output wire mean_in_first,
    output wire mean_in_last,
    output wire [5:0] mean_in_sample_index,
    output wire [95:0] mean_in_value,
    output wire [11:0] mean_in_lane_mask,
    output wire [11:0] mean_in_source_error,
    output wire [31:0] mean_in_tag,
    input wire mean_candidate_out_valid,
    output wire mean_out_ready,
    input wire [1:0] mean_out_kind,
    input wire [95:0] mean_out_value,
    input wire [11:0] mean_out_lane_mask,
    input wire [11:0] mean_out_error,
    input wire [31:0] mean_out_tag,
    input wire [5:0] mean_out_count,
    input wire mean_packet_fault_now,
    input wire mean_local_fault_sticky,

    output wire candidate_store_valid,
    output wire store_valid,
    input wire store_ready,
    output wire [1929:0] store_record,
    input wire store_packet_fault_now,
    input wire store_observed_collision,
    output wire candidate_publication_valid,
    output wire publication_valid,
    input wire publication_ready,
    output wire [1984:0] publication_record,
    input wire publication_packet_fault_now,
    output wire candidate_result_valid,
    output wire result_valid,
    input wire result_ready,
    output wire [2285:0] result_record,
    input wire result_packet_fault_now,

    output wire parent_cause,
    output wire parent_observed_cause,
    output wire fault,
    output wire kill,
    output wire diagnostic_valid,
    output wire [3543:0] diagnostic_record
);
    localparam [3:0] IDLE=4'd0, BIND_REQ=4'd1, BIND_RSP=4'd2,
        START_REQ=4'd3, START_RSP=4'd4, GATHER_REQ=4'd5,
        GATHER_RSP=4'd6, MEAN_INPUT=4'd7, MEAN_OUTPUT=4'd8,
        SCATTER=4'd9, PUBLISH=4'd10, SOURCE_DONE=4'd11,
        RELEASE_REQ=4'd12, RELEASE_RSP=4'd13, RESULT=4'd14;
    reg [3:0] phase_q;
    reg [2279:0] owner_q;
    reg fault_q, diagnostic_valid_q;
    reg [3543:0] diagnostic_q;
    reg [2:0] group_q;
    reg [5:0] pixel_q;
    reg second_q;
    reg [3:0] lane_q;
    reg [8:0] request_count_q, response_count_q, mean_input_count_q;
    reg [3:0] mean_output_count_q;
    reg [6:0] store_count_q;
    reg [95:0] written_q;
    reg publication_done_q, source_done_q, source_released_q;
    reg [31:0] pending_tag_q;
    // C1 transfers the acknowledged final packet directly into assembly.
    // Only the first packet of a double gather needs a full retained capture;
    // the B8 32-byte pair-capture reservation is an upper bound, not fit credit.
    reg [127:0] first_capture_q;
    reg [95:0] assembly_q, scatter_q;
    // Payload is not reset/zeroized. Phase/count validity owns every record.
    reg reply_held_q;
    reg [164:0] reply_hold_q;

    wire owned = phase_q != IDLE;
    wire private_run = rst_n && !guard_failed && !fault_q;
    wire [1663:0] identity = owner_q[1701:38];
    wire [224:0] source = owner_q[1926:1702];
    wire [224:0] destination = owner_q[2151:1927];
    wire [31:0] dense_base = owner_q[2183:2152];
    wire [31:0] mean_base = owner_q[2215:2184];
    wire [31:0] group_tag = mean_base + {29'd0,group_q};
    wire [32:0] new_dense_end = {1'b0,begin_record[2183:2152]}+33'd431;
    wire [32:0] new_mean_end = {1'b0,begin_record[2215:2184]}+33'd7;
    wire begin_known = (^begin_record === 1'b0) || (^begin_record === 1'b1);
    wire certificate_known = (^certificate_facts === 1'b0) ||
                             (^certificate_facts === 1'b1);
    wire [15:0] expected_facts = owned && publication_done_q ? 16'h77bf : 16'h6fff;
    wire [2279:0] expected_begin = owned ? owner_q : begin_record;
    wire checking_certificate = owned || begin_valid;
    wire lease_facts_ok = certificate_facts[4:1] === 4'b1111 &&
                         certificate_facts[14:13] === 2'b11;
    wire [164:0] reply_packet = {hub_ctl_rsp_corr,hub_ctl_rsp_job,
        hub_ctl_rsp_lease,hub_ctl_rsp_kind,hub_ctl_rsp_pool,hub_ctl_rsp_type};
    wire source_binding_ok = hub_ctl_rsp_kind === 2'd0 &&
        hub_ctl_rsp_pool === source[0] && hub_ctl_rsp_lease === source[64:1] &&
        hub_ctl_rsp_job === source[128:65] && hub_ctl_rsp_corr === source[160:129];
    wire dense_binding_ok = hub_rsp_kind === 2'd0 &&
        hub_rsp_pool === source[0] && hub_rsp_lease === source[64:1] &&
        hub_rsp_job === source[128:65] && hub_rsp_tag === pending_tag_q &&
        hub_rsp_dense_tail_valid === 16'hffff;
    wire dense_counts_done = request_count_q==9'd432 && response_count_q==9'd432;
    wire early_done_phase = dense_counts_done &&
        ((phase_q==MEAN_INPUT && group_q==3'd7 && pixel_q==6'd35) ||
         (phase_q==MEAN_OUTPUT && group_q==3'd7) ||
         (phase_q==SCATTER && group_q==3'd7) || phase_q==PUBLISH ||
         phase_q==SOURCE_DONE);
    wire reply_phase_ok = (phase_q==BIND_RSP && hub_ctl_rsp_type===2'd0) ||
        (phase_q==START_RSP && hub_ctl_rsp_type===2'd1) ||
        (early_done_phase && hub_ctl_rsp_type===2'd2) ||
        (phase_q==RELEASE_RSP && hub_ctl_rsp_type===2'd3);

    reg [2:0] block_base;
    reg [3:0] offset16;
    always @* begin
        case (group_q)
            3'd0: begin block_base=3'd0; offset16=4'd0; end
            3'd1: begin block_base=3'd0; offset16=4'd12; end
            3'd2: begin block_base=3'd1; offset16=4'd8; end
            3'd3: begin block_base=3'd2; offset16=4'd4; end
            3'd4: begin block_base=3'd3; offset16=4'd0; end
            3'd5: begin block_base=3'd3; offset16=4'd12; end
            3'd6: begin block_base=3'd4; offset16=4'd8; end
            default: begin block_base=3'd5; offset16=4'd4; end
        endcase
    end
    wire double_sample = offset16==4'd8 || offset16==4'd12;
    // Address constants use shifts/adds, not a multiplier/DSP datapath.
    wire [3:0] row_block = {1'b0,block_base}+{3'd0,second_q};
    wire [9:0] request_row = {2'd0,row_block,4'd0} +
                            {5'd0,row_block,1'b0} + {5'd0,pixel_q[5:1]};
    wire [6:0] scatter_channel = {1'd0,group_q,3'd0} +
                                {2'd0,group_q,2'd0} + {3'd0,lane_q};
    wire [5:0] scatter_unit = {destination[0],5'd0} +
        {1'b0,scatter_channel[2:0],2'd0} + {5'd0,scatter_channel[3]};
    wire [9:0] scatter_row = {7'd0,scatter_channel[6:4]};
    wire [15:0] scatter_word = {8'd0,scatter_q[lane_q*8 +: 8]};
    reg [95:0] assembled_response;
    reg response_nonnegative, mean_nonnegative;
    integer j, selected_byte;
    always @* begin
        assembled_response=96'd0;
        response_nonnegative=1'b1;
        mean_nonnegative=1'b1;
        for (j=0;j<16;j=j+1)
            if (hub_rsp_shared[j*8+7] !== 1'b0)
                response_nonnegative=1'b0;
        if (!((^hub_rsp_shared === 1'b0) || (^hub_rsp_shared === 1'b1)))
            response_nonnegative=1'b0;
        for (j=0;j<12;j=j+1) begin
            if (mean_out_value[j*8+7] !== 1'b0)
                mean_nonnegative=1'b0;
            selected_byte={28'd0,offset16}+j;
            if (double_sample && second_q && selected_byte<16)
                assembled_response[j*8 +: 8]=first_capture_q[selected_byte*8 +: 8];
            else if (double_sample && second_q)
                assembled_response[j*8 +: 8]=hub_rsp_shared[(selected_byte-16)*8 +: 8];
            else if (!double_sample)
                assembled_response[j*8 +: 8]=hub_rsp_shared[selected_byte*8 +: 8];
        end
    end

    assign candidate_begin_ready=private_run && phase_q==IDLE;
    assign begin_ready=candidate_begin_ready && !kill;
    assign hub_ctl_valid=private_run &&
        (phase_q==BIND_REQ || phase_q==START_REQ || phase_q==RELEASE_REQ);
    assign hub_ctl_op=phase_q==BIND_REQ ? 2'd0 : phase_q==START_REQ ? 2'd1 : 2'd2;
    assign hub_ctl_pool=source[0];
    assign hub_ctl_kind=2'd0;
    assign hub_ctl_lease=source[64:1];
    assign hub_ctl_job=source[128:65];
    assign hub_ctl_corr=source[160:129];
    assign hub_ctl_expected_rsp=16'd432;
    assign hub_ctl_base_tag=32'd0;
    assign hub_ctl_dw_oh=4'd0;
    assign hub_ctl_dw_ow=5'd0;
    assign hub_ctl_dw_sh2=1'b0;
    assign hub_ctl_dw_sw2=1'b0;
    assign hub_ctl_dw_tail_valid=12'd0;
    assign hub_ctl_stem_gray=1'b0;
    assign hub_ctl_ocr_edge8=1'b0;
    assign hub_ctl_dense_packed_s1=1'b0;
    assign hub_ctl_rsp_ready=private_run &&
        (phase_q==BIND_RSP || phase_q==START_RSP ||
         (phase_q==SOURCE_DONE && publication_done_q) || phase_q==RELEASE_RSP);
    assign hub_dense_req_valid=private_run && phase_q==GATHER_REQ;
    assign hub_dense_req_pool=source[0];
    assign hub_dense_req_lease=source[64:1];
    assign hub_dense_req_job=source[128:65];
    assign hub_dense_req_depth_a=2'd0;
    assign hub_dense_req_depth_b=2'd1;
    assign hub_dense_req_row_a=request_row;
    assign hub_dense_req_row_b=request_row;
    assign hub_dense_req_selector={3'd0,pixel_q[0]};
    assign hub_dense_req_packed_s1=1'b0;
    assign hub_dense_req_tail_valid=16'hffff;
    assign hub_dense_req_tag=dense_base+{23'd0,request_count_q};
    assign hub_rsp_ready=private_run && phase_q==GATHER_RSP;
    assign mean_in_valid=private_run && phase_q==MEAN_INPUT;
    assign mean_in_kind=2'd0;
    assign mean_in_first=pixel_q==6'd0;
    assign mean_in_last=pixel_q==6'd35;
    assign mean_in_sample_index=pixel_q;
    assign mean_in_value=assembly_q;
    assign mean_in_lane_mask=12'hfff;
    assign mean_in_source_error=12'd0;
    assign mean_in_tag=group_tag;
    assign mean_out_ready=private_run && phase_q==MEAN_OUTPUT;
    assign candidate_store_valid=private_run && phase_q==SCATTER;
    assign store_valid=candidate_store_valid && !kill;
    assign store_record={2'b11,scatter_word,scatter_row,scatter_unit,lane_q,
        group_q,identity,destination};
    assign candidate_publication_valid=private_run && phase_q==PUBLISH;
    assign publication_valid=candidate_publication_valid && !kill;
    assign publication_record={written_q,destination,identity};
    assign candidate_result_valid=private_run && phase_q==RESULT;
    assign result_valid=candidate_result_valid && !kill;
    assign result_record={source_released_q,source_done_q,written_q,
        store_count_q,mean_output_count_q,mean_input_count_q,response_count_q,
        request_count_q,destination,source,identity,owner_q[37:6],2'd0,2'd0};

    // The observation graph ends in fault_now -> kill. No raw intent,
    // candidate capacity, packet predicate, or literal diagnostic reads kill.
    reg [7:0] w_code, o_code;
    reg [3:0] w_kind, o_kind, stage;
    reg [3543:0] w_diag, o_diag;
    wire pick_w=w_code!=0 && (o_code==0 || w_code<=o_code);
    wire [7:0] fault_code_now=pick_w ? w_code : o_code;
    wire [3543:0] fault_diag_now=pick_w ? w_diag : o_diag;
    wire fault_now=private_run && fault_code_now!=0;
    assign parent_cause=private_run && w_code!=0;
    assign parent_observed_cause=private_run && o_code!=0;
    assign fault=fault_q;
    assign kill=guard_kill || guard_failed || fault_q || fault_now;
    assign diagnostic_valid=diagnostic_valid_q;
    assign diagnostic_record=diagnostic_valid_q ? diagnostic_q : 3544'd0;
    wire begin_fire=begin_valid && begin_ready;
    wire ctl_fire=hub_ctl_valid && hub_candidate_ctl_ready && !kill;
    wire reply_fire=hub_candidate_ctl_rsp_valid && hub_ctl_rsp_ready && !kill;
    wire dense_request_fire=hub_dense_req_valid && hub_candidate_dense_req_ready && !kill;
    wire dense_response_fire=hub_candidate_rsp_valid && hub_rsp_ready && !kill;
    wire mean_input_fire=mean_in_valid && mean_candidate_in_ready && !kill;
    wire mean_output_fire=mean_candidate_out_valid && mean_out_ready && !kill;
    wire store_fire=store_valid && store_ready;
    wire publication_fire=publication_valid && publication_ready;
    wire result_fire=result_valid && result_ready;

    // Highest-priority parent family wins. Child original observations remain
    // a separate O output, never the guard-derived child fault signal.
    always @* begin
        case (phase_q)
            BIND_REQ,BIND_RSP: stage=4'd1;
            START_REQ,START_RSP: stage=4'd2;
            GATHER_REQ,GATHER_RSP: stage=4'd3;
            MEAN_INPUT,MEAN_OUTPUT: stage=4'd4;
            SCATTER: stage=4'd5;
            PUBLISH: stage=4'd6;
            SOURCE_DONE: stage=4'd7;
            RELEASE_REQ,RELEASE_RSP: stage=4'd8;
            RESULT: stage=4'd9;
            default: stage=4'd0;
        endcase
        w_code=8'd0; w_kind=4'd8;
        if (begin_valid && (owned || !begin_known || begin_record[5:0]!==6'd0))
            begin w_code=8'd1; w_kind=4'd0; end
        else if (checking_certificate &&
            (certificate_valid!==1'b1 || !certificate_known ||
             certificate_begin!==expected_begin || certificate_facts[0]!==1'b1))
            begin w_code=8'd2; w_kind=4'd1; end
        else if (checking_certificate && (!lease_facts_ok ||
            expected_begin[1702]===expected_begin[1927] ||
            expected_begin[1830:1767]!==expected_begin[1509:1446] ||
            expected_begin[2055:1992]!==expected_begin[1509:1446]))
            begin w_code=8'd3; w_kind=4'd1; end
        else if (checking_certificate &&
            certificate_facts[14:0]!==expected_facts[14:0])
            begin w_code=8'd4; w_kind=4'd1; end
        else if (begin_valid && (new_dense_end[32] || new_mean_end[32]))
            begin w_code=8'd5; w_kind=4'd0; end
        else if ((hub_candidate_rsp_valid &&
            (phase_q!=GATHER_RSP || !dense_binding_ok || response_count_q>=request_count_q)))
            begin w_code=8'd6; w_kind=4'd3; end
        else if ((mean_candidate_out_valid &&
            (phase_q!=MEAN_OUTPUT || mean_out_kind!==2'd0 ||
             mean_out_tag!==group_tag || mean_out_lane_mask!==12'hfff ||
             mean_out_count!==6'd36 || mean_output_count_q>={1'b0,group_q}+4'd1)))
            begin w_code=8'd7; w_kind=4'd4; end
        else if (checking_certificate && certificate_facts[15]!==1'b0)
            begin w_code=8'd8; w_kind=4'd1; end
        else if (hub_candidate_rsp_valid && !response_nonnegative)
            begin w_code=8'd8; w_kind=4'd3; end
        else if (mean_candidate_out_valid &&
            (mean_out_error!==12'd0 || !mean_nonnegative ||
             !((^mean_out_value===1'b0)||(^mean_out_value===1'b1))))
            begin w_code=8'd8; w_kind=4'd4; end
        else if (phase_q==SCATTER &&
            (lane_q>4'd11 || store_count_q>7'd95 || written_q[scatter_channel] ||
             scatter_channel!=store_count_q || scatter_word[15:8]!=8'd0))
            begin w_code=8'd9; w_kind=4'd5; end
        else if ((hub_candidate_ctl_rsp_valid && (!owned || !source_binding_ok || !reply_phase_ok)) ||
            (reply_held_q && (!hub_candidate_ctl_rsp_valid || reply_packet!==reply_hold_q)))
            begin w_code=8'd10; w_kind=4'd2; end
        else if (phase_q==PUBLISH &&
            (!dense_counts_done || mean_input_count_q!=9'd288 ||
             mean_output_count_q!=4'd8 || store_count_q!=7'd96 || written_q!={96{1'b1}}))
            begin w_code=8'd10; w_kind=4'd6; end
        else if (phase_q==RESULT &&
            (!publication_done_q || !source_done_q || !source_released_q))
            begin w_code=8'd10; w_kind=4'd7; end
        o_code=8'd0; o_kind=4'd8;
        if (hub_packet_fault_now || hub_local_fault_sticky || hub_observed_collision)
            begin o_code=8'd6; o_kind=hub_candidate_rsp_valid ? 4'd3 : 4'd8; end
        else if (mean_packet_fault_now || mean_local_fault_sticky)
            begin o_code=8'd7; o_kind=mean_candidate_out_valid ? 4'd4 : 4'd8; end
        else if (store_packet_fault_now || store_observed_collision)
            begin o_code=8'd9; o_kind=candidate_store_valid ? 4'd5 : 4'd8; end
        else if (publication_packet_fault_now)
            begin o_code=8'd10; o_kind=candidate_publication_valid ? 4'd6 : 4'd8; end
        else if (result_packet_fault_now)
            begin o_code=8'd10; o_kind=candidate_result_valid ? 4'd7 : 4'd8; end

        w_diag=3544'd0;
        w_diag[7:0]=w_code; w_diag[11:8]=stage; w_diag[15:12]=w_kind;
        w_diag[1879]=owned;
        if (owned) w_diag[3543:1880]=identity;
        case (w_kind)
            4'd0: begin
                w_diag[47:16]=begin_record[37:6]; w_diag[48]=1'b1;
                w_diag[82]=begin_record[1702]; w_diag[83]=1'b1;
                w_diag[147:84]=begin_record[1766:1703]; w_diag[148]=1'b1;
                w_diag[212:149]=begin_record[1830:1767]; w_diag[213]=1'b1;
                w_diag[1877:214]=begin_record[1701:38]; w_diag[1878]=1'b1;
            end
            4'd1: begin
                if (certificate_valid) begin
                    w_diag[47:16]=certificate_begin[37:6]; w_diag[48]=1'b1;
                    w_diag[82]=certificate_begin[1702]; w_diag[83]=1'b1;
                    w_diag[147:84]=certificate_begin[1766:1703]; w_diag[148]=1'b1;
                    w_diag[212:149]=certificate_begin[1830:1767]; w_diag[213]=1'b1;
                    w_diag[1877:214]=certificate_begin[1701:38]; w_diag[1878]=1'b1;
                end
            end
            4'd2: begin
                if (hub_candidate_ctl_rsp_valid) begin
                    w_diag[47:16]=hub_ctl_rsp_corr; w_diag[48]=1'b1;
                    w_diag[82]=hub_ctl_rsp_pool; w_diag[83]=1'b1;
                    w_diag[147:84]=hub_ctl_rsp_lease; w_diag[148]=1'b1;
                    w_diag[212:149]=hub_ctl_rsp_job; w_diag[213]=1'b1;
                end
                if (owned) begin w_diag[80:49]=source[160:129]; w_diag[81]=1'b1; end
            end
            4'd3: begin
                if (hub_candidate_rsp_valid) begin
                    w_diag[47:16]=hub_rsp_tag; w_diag[48]=1'b1;
                    w_diag[82]=hub_rsp_pool; w_diag[83]=1'b1;
                    w_diag[147:84]=hub_rsp_lease; w_diag[148]=1'b1;
                    w_diag[212:149]=hub_rsp_job; w_diag[213]=1'b1;
                end
                if (phase_q==GATHER_RSP) begin w_diag[80:49]=pending_tag_q; w_diag[81]=1'b1; end
            end
            4'd4: begin
                if (mean_candidate_out_valid) begin w_diag[47:16]=mean_out_tag; w_diag[48]=1'b1; end
                if (owned) begin w_diag[80:49]=group_tag; w_diag[81]=1'b1; end
            end
            4'd5,4'd6,4'd7: begin
                if (owned) begin
                    w_diag[47:16]=owner_q[37:6]; w_diag[48]=1'b1;
                    w_diag[82]=destination[0]; w_diag[83]=1'b1;
                    w_diag[147:84]=destination[64:1]; w_diag[148]=1'b1;
                    w_diag[212:149]=destination[128:65]; w_diag[213]=1'b1;
                    w_diag[1877:214]=identity; w_diag[1878]=1'b1;
                end
            end
            default: begin end
        endcase
        // Reuse literal extraction for the independent child O record by kind.
        // O can coincide with a parent W of another kind, so do not substitute
        // W's literals: explicitly select each raw observed packet below.
        o_diag=3544'd0;
        o_diag[7:0]=o_code; o_diag[11:8]=stage; o_diag[15:12]=o_kind;
        o_diag[1879]=owned;
        if (owned) o_diag[3543:1880]=identity;
        if (o_kind==4'd3 && hub_candidate_rsp_valid) begin
            o_diag[47:16]=hub_rsp_tag; o_diag[48]=1'b1;
            o_diag[82]=hub_rsp_pool; o_diag[83]=1'b1;
            o_diag[147:84]=hub_rsp_lease; o_diag[148]=1'b1;
            o_diag[212:149]=hub_rsp_job; o_diag[213]=1'b1;
        end
        if (o_kind==4'd3 && phase_q==GATHER_RSP) begin
            o_diag[80:49]=pending_tag_q; o_diag[81]=1'b1;
        end
        if (o_kind==4'd4 && mean_candidate_out_valid) begin
            o_diag[47:16]=mean_out_tag; o_diag[48]=1'b1;
        end
        if (o_kind==4'd4 && owned) begin o_diag[80:49]=group_tag; o_diag[81]=1'b1; end
        if (o_kind>=4'd5 && o_kind<=4'd7 && owned) begin
            o_diag[47:16]=owner_q[37:6]; o_diag[48]=1'b1;
            o_diag[82]=destination[0]; o_diag[83]=1'b1;
            o_diag[147:84]=destination[64:1]; o_diag[148]=1'b1;
            o_diag[212:149]=destination[128:65]; o_diag[213]=1'b1;
            o_diag[1877:214]=identity; o_diag[1878]=1'b1;
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            phase_q<=IDLE; fault_q<=1'b0; diagnostic_valid_q<=1'b0;
            group_q<=3'd0; pixel_q<=6'd0; second_q<=1'b0; lane_q<=4'd0;
            request_count_q<=9'd0; response_count_q<=9'd0; mean_input_count_q<=9'd0;
            mean_output_count_q<=4'd0; store_count_q<=7'd0; written_q<=96'd0;
            publication_done_q<=1'b0; source_done_q<=1'b0; source_released_q<=1'b0;
            reply_held_q<=1'b0;
        end else begin
            if (!fault_q && !guard_failed && fault_now) begin
                fault_q<=1'b1; diagnostic_valid_q<=1'b1; diagnostic_q<=fault_diag_now;
            end
            if (private_run && !kill) begin
                if (reply_fire) reply_held_q<=1'b0;
                else if (hub_candidate_ctl_rsp_valid && !reply_held_q) begin
                    reply_held_q<=1'b1; reply_hold_q<=reply_packet;
                end
                case (phase_q)
                    IDLE: if (begin_fire) begin
                        owner_q<=begin_record; phase_q<=BIND_REQ;
                        group_q<=3'd0; pixel_q<=6'd0; second_q<=1'b0; lane_q<=4'd0;
                        request_count_q<=9'd0; response_count_q<=9'd0; mean_input_count_q<=9'd0;
                        mean_output_count_q<=4'd0; store_count_q<=7'd0; written_q<=96'd0;
                        publication_done_q<=1'b0; source_done_q<=1'b0; source_released_q<=1'b0;
                    end
                    BIND_REQ: if (ctl_fire) phase_q<=BIND_RSP;
                    BIND_RSP: if (reply_fire) phase_q<=START_REQ;
                    START_REQ: if (ctl_fire) phase_q<=START_RSP;
                    START_RSP: if (reply_fire) phase_q<=GATHER_REQ;
                    GATHER_REQ: if (dense_request_fire) begin
                        pending_tag_q<=hub_dense_req_tag;
                        request_count_q<=request_count_q+9'd1; phase_q<=GATHER_RSP;
                    end
                    GATHER_RSP: if (dense_response_fire) begin
                        response_count_q<=response_count_q+9'd1;
                        if (double_sample && !second_q) begin
                            first_capture_q<=hub_rsp_shared; second_q<=1'b1; phase_q<=GATHER_REQ;
                        end else begin
                            assembly_q<=assembled_response; phase_q<=MEAN_INPUT;
                        end
                    end
                    MEAN_INPUT: if (mean_input_fire) begin
                        mean_input_count_q<=mean_input_count_q+9'd1; second_q<=1'b0;
                        if (pixel_q==6'd35) phase_q<=MEAN_OUTPUT;
                        else begin pixel_q<=pixel_q+6'd1; phase_q<=GATHER_REQ; end
                    end
                    MEAN_OUTPUT: if (mean_output_fire) begin
                        scatter_q<=mean_out_value; mean_output_count_q<=mean_output_count_q+4'd1;
                        lane_q<=4'd0; phase_q<=SCATTER;
                    end
                    SCATTER: if (store_fire) begin
                        written_q[scatter_channel]<=1'b1; store_count_q<=store_count_q+7'd1;
                        if (lane_q==4'd11) begin
                            if (group_q==3'd7) phase_q<=PUBLISH;
                            else begin
                                group_q<=group_q+3'd1; pixel_q<=6'd0; second_q<=1'b0;
                                phase_q<=GATHER_REQ;
                            end
                        end else lane_q<=lane_q+4'd1;
                    end
                    PUBLISH: if (publication_fire) begin publication_done_q<=1'b1; phase_q<=SOURCE_DONE; end
                    SOURCE_DONE: if (reply_fire) begin source_done_q<=1'b1; phase_q<=RELEASE_REQ; end
                    RELEASE_REQ: if (ctl_fire) phase_q<=RELEASE_RSP;
                    RELEASE_RSP: if (reply_fire) begin source_released_q<=1'b1; phase_q<=RESULT; end
                    RESULT: if (result_fire) phase_q<=IDLE;
                    default: phase_q<=phase_q;
                endcase
            end
        end
    end
endmodule
`default_nettype wire
