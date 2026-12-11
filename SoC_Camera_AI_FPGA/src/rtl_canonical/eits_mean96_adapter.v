`default_nettype none
// C15B9AP: UNLINKED Mean96 adapter, no production authority publisher.
// docs/contracts.md [502577:532482], 29905B/164LF, SHA256
// a40b193ae916b14cc593b50dd5301ea161ba6477b85642b1a72476811665a86a.
// First listed fields occupy LS bits. Unit/lane zero is the LS slice.
// All shared hub/mean/pool inputs must be literal observations of the SAME
// external instances and common fault domain. No allocator, loaded-coverage,
// DMA closure, registry membership or reservation is minted by this module.
// O10 reads OLD PreviousEdge only. Current actual transfers never cause K.
// Validation holds are not queues: they cannot replay, accept or release work.
// Reset aborts validity only; the external supervisor retains failed leases,
// partial destination and diagnostics before reset, then quarantines them.
module eits_mean96_adapter (
    input wire clk,
    input wire rst_n,
    input wire guard_failed,
    input wire guard_kill,
    input wire begin_valid,
    input wire [2279:0] begin_record,
    output wire candidate_begin_ready,
    output wire begin_ready,
    input wire authority_valid,
    input wire [2279:0] authority_begin,
    input wire [23:0] authority_facts,
    input wire [1:0] pool_lease_active,
    input wire [1:0] pool_loaded,
    input wire [127:0] pool_generation,
    output wire hub_ctl_valid,
    output wire [238:0] hub_ctl_request,
    input wire hub_raw_ctl_ready,
    input wire hub_actual_ctl_ready,
    input wire hub_raw_reply_valid,
    input wire hub_actual_reply_valid,
    input wire [164:0] hub_reply,
    output wire hub_reply_ready,
    output wire hub_dense_valid,
    output wire [205:0] hub_dense_request,
    input wire hub_raw_dense_ready,
    input wire hub_actual_dense_ready,
    input wire hub_raw_response_valid,
    input wire hub_actual_response_valid,
    input wire [306:0] hub_response,
    output wire hub_response_ready,
    output wire hub_load_valid,
    output wire hub_load_pool,
    output wire [63:0] hub_load_lease,
    output reg [63:0] hub_load_a_ce,
    output reg [639:0] hub_load_a_row,
    output reg [127:0] hub_load_a_be,
    output reg [1023:0] hub_load_a_data,
    input wire hub_raw_load_ready,
    input wire hub_actual_load_ready,
    input wire hub_owner_valid,
    input wire [210:0] hub_owner_record,
    input wire [173:0] hub_observation,
    input wire [3:0] hub_fault_code,
    input wire [2623:0] hub_raw_native,
    input wire [4419:0] hub_actual_native,
    output wire hub_guard_failed,
    output wire hub_guard_kill,
    output wire mean_in_valid,
    output wire [161:0] mean_input,
    input wire mean_raw_in_ready,
    input wire mean_actual_in_ready,
    input wire mean_raw_out_valid,
    input wire mean_actual_out_valid,
    input wire [159:0] mean_output,
    output wire mean_out_ready,
    input wire [1:0] mean_credits_used,
    input wire [80:0] mean_observation,
    output wire mean_guard_failed,
    output wire mean_guard_kill,
    output wire publication_valid,
    output wire [1984:0] publication_record,
    input wire publication_reserved_ready,
    output wire candidate_result_valid,
    output wire result_valid,
    output wire [2285:0] result_record,
    input wire result_reserved_ready,
    output wire owner_present,
    output wire [2279:0] owner_begin,
    output wire [95:0] written_mask,
    output wire fault,
    output wire kill,
    output wire diagnostic_valid,
    output wire [24:0] diagnostic_header,
    output wire [2623:0] diagnostic_packet,
    output wire [9311:0] diagnostic_previous_edge,
    output wire frontend_diagnostic_valid,
    output wire [3543:0] frontend_diagnostic_record,
    output wire hub_diagnostic_valid,
    output wire [173:0] hub_diagnostic_record,
    output wire mean_diagnostic_valid,
    output wire [80:0] mean_diagnostic_record
);
    localparam [3:0] S_BEGIN=4'd0, S_BIND=4'd1, S_START=4'd2,
        S_GATHER=4'd3, S_MEAN=4'd4, S_STORE=4'd5, S_PUBLICATION=4'd6,
        S_DONE=4'd7, S_RELEASE=4'd8, S_RESULT=4'd9;
    reg owner_q, fault_q;
    reg [2279:0] registry_q;
    reg [3:0] stage_q;
    reg ctl_wait_q;
    reg [2:0] group_q;
    reg [5:0] pixel_q;
    reg part_q;
    reg [3:0] lane_q;
    reg [8:0] requests_q, responses_q, mean_inputs_q;
    reg [3:0] mean_outputs_q;
    reg [6:0] stores_q;
    reg [95:0] written_q;
    reg publication_done_q, source_done_q, source_release_q;
    reg dense_ticket_valid_q, mean_ticket_valid_q, audit_valid_q;
    reg [384:0] dense_ticket_q;
    reg [214:0] mean_ticket_q;
    reg [95:0] audit_q;
    reg [9311:0] previous_q;
    // Private OLD-edge frontend Store ACK bookkeeping; this bit is absent
    // from the public 9312-bit PreviousEdge diagnostic snapshot. It adds no
    // ACK or numeric pipeline stage and is never a current-edge K cause.
    reg previous_frontend_store_ack_q;
    // No ready/capacity is gained by these validator-only held copies.
    reg begin_held_q, reply_held_q, response_held_q, mean_held_q, output_held_q;
    reg [2279:0] begin_hold_q;
    reg [164:0] reply_hold_q;
    reg [306:0] response_hold_q;
    reg [159:0] mean_hold_q;
    reg [2623:0] output_hold_q;
    reg [3:0] output_kind_hold_q;
    reg diagnostic_valid_q;
    reg [24:0] diagnostic_header_q;
    reg [2623:0] diagnostic_packet_q;
    reg [9311:0] diagnostic_previous_q;
    reg fe_diag_valid_q, hub_diag_valid_q, mean_diag_valid_q;
    reg [3543:0] fe_diag_q;
    reg [173:0] hub_diag_q;
    reg [80:0] mean_diag_q;

    wire private_run=rst_n && !fault_q && !guard_failed;
    wire [1663:0] identity=registry_q[1701:38];
    wire [224:0] source=registry_q[1926:1702];
    wire [224:0] destination=registry_q[2151:1927];
    wire [63:0] registry_ref=registry_q[2279:2216];
    wire [63:0] invocation=identity[1535:1472];
    wire [31:0] transaction=registry_q[37:6];
    wire [31:0] dense_base=registry_q[2183:2152];
    wire [31:0] mean_base=registry_q[2215:2184];
    wire [31:0] group_tag=mean_base+{29'd0,group_q};
    wire [2279:0] checking_begin=owner_q ? registry_q : begin_record;
    wire checking=owner_q || begin_valid;
    wire source_pool=checking_begin[1702];
    wire destination_pool=checking_begin[1927];
    wire [63:0] source_generation=source_pool ? pool_generation[127:64] : pool_generation[63:0];
    wire [63:0] destination_generation=destination_pool ? pool_generation[127:64] : pool_generation[63:0];
    wire [15:0] expected_facts=owner_q && publication_done_q ? 16'h77bf : 16'h6fff;
    wire begin_known=(^begin_record===1'b0) || (^begin_record===1'b1);
    wire authority_known=(^authority_facts===1'b0) || (^authority_facts===1'b1);
    wire [32:0] begin_dense_end={1'b0,begin_record[2183:2152]}+33'd431;
    wire [32:0] begin_mean_end={1'b0,begin_record[2215:2184]}+33'd7;

    wire fe_candidate_begin_ready, fe_begin_ready;
    wire fe_candidate_store_valid, fe_store_valid;
    wire [1929:0] store_record;
    wire fe_candidate_publication_valid, fe_publication_valid;
    wire fe_candidate_result_valid, fe_result_valid;
    wire fe_parent_w, fe_parent_o;
    wire fe_diagnostic_valid;
    wire [3543:0] fe_diagnostic_record;
    // Registered external reservations, not current mean.empty or current K.
    wire admission_capacity=!owner_q && !dense_ticket_valid_q &&
        !mean_ticket_valid_q && !audit_valid_q && !reply_held_q &&
        !response_held_q && !mean_held_q && !output_held_q &&
        !(previous_q[0] && previous_q[1]) && !hub_owner_valid &&
        !hub_raw_reply_valid && hub_observation[165:162]==4'd0 &&
        hub_observation[173:166]==8'd0 && mean_credits_used==2'd0;
    wire forwarded_begin_valid=begin_valid && admission_capacity;
    assign candidate_begin_ready=fe_candidate_begin_ready && admission_capacity;
    assign begin_ready=fe_begin_ready && admission_capacity && !kill;
    assign owner_present=owner_q;
    assign owner_begin=registry_q;
    assign written_mask=written_q;
    assign fault=fault_q;
    assign diagnostic_valid=diagnostic_valid_q;
    assign diagnostic_header=diagnostic_valid_q ? diagnostic_header_q : 25'd0;
    assign diagnostic_packet=diagnostic_valid_q ? diagnostic_packet_q : 2624'd0;
    assign diagnostic_previous_edge=diagnostic_valid_q ? diagnostic_previous_q : 9312'd0;
    assign frontend_diagnostic_valid=fe_diag_valid_q;
    assign frontend_diagnostic_record=fe_diag_valid_q ? fe_diag_q : 3544'd0;
    assign hub_diagnostic_valid=hub_diag_valid_q;
    assign hub_diagnostic_record=hub_diag_valid_q ? hub_diag_q : 174'd0;
    assign mean_diagnostic_valid=mean_diag_valid_q;
    assign mean_diagnostic_record=mean_diag_valid_q ? mean_diag_q : 81'd0;

    wire [1:0] ctl_op, ctl_kind;
    wire ctl_pool;
    wire [63:0] ctl_lease, ctl_job;
    wire [31:0] ctl_corr, ctl_base;
    wire [15:0] ctl_expected;
    wire [3:0] ctl_oh;
    wire [4:0] ctl_ow;
    wire ctl_sh2, ctl_sw2, ctl_gray, ctl_edge, ctl_packed;
    wire [11:0] ctl_tail;
    assign hub_ctl_request={ctl_packed,ctl_edge,ctl_gray,ctl_tail,ctl_sw2,
        ctl_sh2,ctl_ow,ctl_oh,ctl_base,ctl_expected,ctl_corr,ctl_job,
        ctl_lease,ctl_kind,ctl_pool,ctl_op};
    wire dense_pool, dense_packed;
    wire [63:0] dense_lease, dense_job;
    wire [1:0] dense_depth_a, dense_depth_b;
    wire [9:0] dense_row_a, dense_row_b;
    wire [3:0] dense_selector;
    wire [15:0] dense_tail;
    wire [31:0] dense_tag;
    assign hub_dense_request={dense_tag,dense_tail,dense_packed,dense_selector,
        dense_row_b,dense_row_a,dense_depth_b,dense_depth_a,dense_job,dense_lease,dense_pool};
    wire [1:0] mean_kind;
    wire mean_first, mean_last;
    wire [5:0] mean_index;
    wire [95:0] mean_value;
    wire [11:0] mean_mask, mean_error;
    wire [31:0] mean_tag;
    assign mean_input={mean_tag,mean_error,mean_mask,mean_value,mean_index,
        mean_last,mean_first,mean_kind};
    assign hub_load_valid=private_run && fe_candidate_store_valid;
    assign hub_load_pool=store_record[0];
    assign hub_load_lease=store_record[64:1];
    integer load_unit;
    always @* begin
        hub_load_a_ce=64'd0; hub_load_a_row=640'd0;
        hub_load_a_be=128'd0; hub_load_a_data=1024'd0;
        for (load_unit=0;load_unit<64;load_unit=load_unit+1)
            if (hub_load_valid && store_record[1901:1896]==load_unit[5:0]) begin
                hub_load_a_ce[load_unit]=1'b1;
                hub_load_a_row[load_unit*10 +: 10]=store_record[1911:1902];
                hub_load_a_be[load_unit*2 +: 2]=store_record[1929:1928];
                hub_load_a_data[load_unit*16 +: 16]=store_record[1927:1912];
            end
    end
    assign publication_valid=fe_publication_valid;
    assign candidate_result_valid=fe_candidate_result_valid;
    assign result_valid=fe_result_valid;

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
    wire double_sample=offset16==4'd8 || offset16==4'd12;
    wire [3:0] row_block={1'b0,block_base}+{3'd0,part_q};
    wire [9:0] expected_row={2'd0,row_block,4'd0}+{5'd0,row_block,1'b0}+{5'd0,pixel_q[5:1]};
    wire [6:0] channel={1'b0,group_q,3'd0}+{2'd0,group_q,2'd0}+{3'd0,lane_q};
    wire [5:0] expected_unit={destination[0],5'd0}+{1'b0,channel[2:0],2'd0}+{5'd0,channel[3]};
    wire [9:0] expected_store_row={7'd0,channel[6:4]};
    wire [205:0] expected_dense={dense_base+{23'd0,requests_q},16'hffff,
        1'b0,{3'd0,pixel_q[0]},expected_row,expected_row,2'd1,2'd0,
        source[128:65],source[64:1],source[0]};
    wire [238:0] expected_ctl={26'd0,32'd0,16'd432,source[160:129],
        source[128:65],source[64:1],2'd0,source[0],
        (stage_q==S_BIND ? 2'd0 : stage_q==S_START ? 2'd1 : 2'd2)};
    wire dense_ref_ok=dense_ticket_q[63:0]===registry_ref &&
        dense_ticket_q[127:64]===invocation && dense_ticket_q[159:128]===transaction &&
        dense_ticket_q[168:160]===responses_q && dense_ticket_q[171:169]===group_q &&
        dense_ticket_q[177:172]===pixel_q && dense_ticket_q[178]===part_q;
    wire mean_ref_ok=mean_ticket_q[63:0]===registry_ref &&
        mean_ticket_q[127:64]===invocation && mean_ticket_q[159:128]===transaction &&
        mean_ticket_q[162:160]===group_q && mean_ticket_q[194:163]===group_tag &&
        mean_ticket_q[196:195]===2'd0 && mean_ticket_q[208:197]===12'hfff;
    wire dense_done=requests_q==9'd432 && responses_q==9'd432;
    wire early_done=dense_done && group_q==3'd7 &&
        (stage_q==S_MEAN || stage_q==S_STORE || stage_q==S_PUBLICATION || stage_q==S_DONE);
    wire reply_identity_ok=hub_reply[4:3]===2'd0 && hub_reply[2]===source[0] &&
        hub_reply[68:5]===source[64:1] && hub_reply[132:69]===source[128:65] &&
        hub_reply[164:133]===source[160:129];
    wire reply_phase_ok=(stage_q==S_BIND && ctl_wait_q && hub_reply[1:0]===2'd0) ||
        (stage_q==S_START && ctl_wait_q && hub_reply[1:0]===2'd1) ||
        (early_done && hub_reply[1:0]===2'd2) ||
        (stage_q==S_RELEASE && ctl_wait_q && hub_reply[1:0]===2'd3);
    reg dense_positive, input_positive, output_positive;
    integer positive_lane;
    always @* begin
        dense_positive=(^hub_response[258:131]===1'b0) || (^hub_response[258:131]===1'b1);
        input_positive=(^mean_input===1'b0) || (^mean_input===1'b1);
        output_positive=(^mean_output===1'b0) || (^mean_output===1'b1);
        for (positive_lane=0;positive_lane<16;positive_lane=positive_lane+1)
            if (hub_response[138+positive_lane*8]!==1'b0) dense_positive=1'b0;
        for (positive_lane=0;positive_lane<12;positive_lane=positive_lane+1) begin
            if (mean_input[17+positive_lane*8]!==1'b0) input_positive=1'b0;
            if (mean_output[9+positive_lane*8]!==1'b0) output_positive=1'b0;
        end
    end
    wire dense_response_bad=owner_q && hub_raw_response_valid && (
        stage_q!=S_GATHER || !dense_ticket_valid_q || !dense_ref_ok ||
        hub_response[1:0]!==2'd0 || hub_response[2]!==dense_ticket_q[179] ||
        hub_response[66:3]!==dense_ticket_q[243:180] ||
        hub_response[130:67]!==dense_ticket_q[307:244] ||
        hub_response[306:275]!==dense_ticket_q[384:353] ||
        hub_response[274:259]!==16'hffff || !dense_positive);
    wire mean_input_bad=mean_in_valid && (!owner_q || stage_q!=S_MEAN ||
        audit_valid_q || dense_ticket_valid_q || mean_input[1:0]!==2'd0 ||
        mean_input[2]!== (pixel_q==6'd0) || mean_input[3]!== (pixel_q==6'd35) ||
        mean_input[9:4]!==pixel_q || mean_input[117:106]!==12'hfff ||
        mean_input[129:118]!==12'd0 || mean_input[161:130]!==group_tag || !input_positive ||
        (pixel_q==6'd0 ? mean_ticket_valid_q : (!mean_ticket_valid_q || !mean_ref_ok ||
        mean_ticket_q[214:209]!==pixel_q)));
    wire mean_output_bad=owner_q && mean_raw_out_valid && (stage_q!=S_MEAN ||
        !mean_ticket_valid_q || !mean_ref_ok || mean_ticket_q[214:209]!==6'd36 ||
        audit_valid_q || mean_output[1:0]!==2'd0 || mean_output[109:98]!==12'hfff ||
        mean_output[121:110]!==12'd0 || mean_output[153:122]!==group_tag ||
        mean_output[159:154]!==6'd36 || !output_positive);
    wire store_bad=fe_candidate_store_valid && (!owner_q || stage_q!=S_STORE ||
        !audit_valid_q || lane_q>4'd11 || channel>7'd95 || stores_q!==channel ||
        written_q[channel]!==1'b0 || store_record[224:0]!==destination ||
        store_record[1888:225]!==identity || store_record[1891:1889]!==group_q ||
        store_record[1895:1892]!==lane_q || store_record[1901:1896]!==expected_unit ||
        store_record[1911:1902]!==expected_store_row ||
        store_record[1927:1912]!=={8'd0,audit_q[lane_q*8 +: 8]} ||
        store_record[1929:1928]!==2'b11);
    wire publication_bad=fe_candidate_publication_valid && (!owner_q ||
        stage_q!=S_PUBLICATION || publication_done_q || audit_valid_q ||
        dense_ticket_valid_q || mean_ticket_valid_q || !dense_done ||
        mean_inputs_q!=9'd288 || mean_outputs_q!=4'd8 || stores_q!=7'd96 ||
        written_q!={96{1'b1}} || publication_record!=={written_q,destination,identity});
    wire [2285:0] expected_result={1'b1,1'b1,{96{1'b1}},7'd96,4'd8,
        9'd288,9'd432,9'd432,destination,source,identity,transaction,2'd0,2'd0};
    wire result_bad=fe_candidate_result_valid && (!owner_q || stage_q!=S_RESULT ||
        !publication_done_q || !source_done_q || !source_release_q ||
        dense_ticket_valid_q || mean_ticket_valid_q || audit_valid_q ||
        result_record!==expected_result || hub_owner_valid || hub_raw_reply_valid);

    // Current collision uses ORIGINAL winning raw byte-write/read intentions.
    reg collision_now;
    integer collision_unit;
    always @* begin
        collision_now=1'b0;
        for (collision_unit=0;collision_unit<64;collision_unit=collision_unit+1)
            if (hub_raw_native[64+collision_unit] &&
                (|hub_raw_native[1472+collision_unit*2 +: 2]) &&
                hub_raw_native[128+collision_unit] &&
                hub_raw_native[192+collision_unit*10 +: 10]===
                hub_raw_native[832+collision_unit*10 +: 10]) collision_now=1'b1;
    end
    wire [9:0] expected_acks={fe_candidate_result_valid && result_reserved_ready,
        fe_candidate_publication_valid && publication_reserved_ready,
        fe_candidate_store_valid && hub_raw_load_ready,
        mean_raw_out_valid && mean_out_ready,mean_in_valid && mean_raw_in_ready,
        hub_raw_response_valid && hub_response_ready,hub_dense_valid && hub_raw_dense_ready,
        hub_raw_reply_valid && hub_reply_ready,hub_ctl_valid && hub_raw_ctl_ready,
        begin_valid && candidate_begin_ready};
    wire fe_store_ack=fe_store_valid && hub_raw_load_ready;
    wire [9:0] actual_acks={result_valid && result_reserved_ready,
        publication_valid && publication_reserved_ready,
        hub_load_valid && hub_actual_load_ready,
        mean_actual_out_valid && mean_out_ready,mean_in_valid && mean_actual_in_ready,
        hub_actual_response_valid && hub_response_ready,hub_dense_valid && hub_actual_dense_ready,
        hub_actual_reply_valid && hub_reply_ready,hub_ctl_valid && hub_actual_ctl_ready,
        begin_valid && begin_ready};

    // OLD snapshot only: inactive CE payload/address is not compared.
    wire [2623:0] old_raw=previous_q[4891:2268];
    wire [4419:0] old_actual=previous_q[9311:4892];
    wire [1929:0] old_store=previous_q[2139:210];
    wire [5:0] old_store_unit=old_store[1901:1896];
    wire [6:0] old_channel={1'b0,old_store[1891:1889],3'd0}+
        {2'd0,old_store[1891:1889],2'd0}+{3'd0,old_store[1895:1892]};
    reg previous_bad, old_owned_write;
    integer native_unit;
    reg old_a, old_b, old_w;
    reg [1:0] old_be;
    always @* begin
        previous_bad=1'b0; old_owned_write=1'b0;
        old_a=1'b0; old_b=1'b0; old_w=1'b0; old_be=2'd0;
        if (previous_q[0]) begin
            if (previous_q[206] !== previous_frontend_store_ack_q) previous_bad=1'b1;
            if (previous_q[208:199] !== (previous_q[188] ? previous_q[198:189] : 10'd0))
                previous_bad=1'b1;
            for (native_unit=0;native_unit<64;native_unit=native_unit+1) begin
                old_a=old_actual[native_unit]; old_w=old_actual[64+native_unit];
                old_b=old_actual[128+native_unit];
                old_be=old_actual[1472+native_unit*2 +: 2];
                if (old_a !== (previous_q[188] && old_raw[native_unit]) ||
                    old_b !== (previous_q[188] && old_raw[128+native_unit]) ||
                    old_w !== (previous_q[188] && old_raw[64+native_unit])) previous_bad=1'b1;
                if (old_raw[64+native_unit] !==
                    (old_raw[native_unit] && old_actual[2626+native_unit/32]) ||
                    (old_raw[native_unit] && old_actual[2624+native_unit/32]!==1'b1) ||
                    (old_raw[128+native_unit] &&
                        (old_actual[2624+native_unit/32]!==1'b1 ||
                         old_actual[2626+native_unit/32]!==1'b0)) ||
                    (!old_raw[64+native_unit] &&
                        old_raw[1472+native_unit*2 +: 2]!==2'd0)) previous_bad=1'b1;
                if (old_w !== (old_a && old_actual[2626+native_unit/32]) ||
                    (old_a && old_actual[2624+native_unit/32]!==1'b1) ||
                    (old_b && (old_actual[2624+native_unit/32]!==1'b1 ||
                        old_actual[2626+native_unit/32]!==1'b0))) previous_bad=1'b1;
                if (old_be !== (old_w ? old_raw[1472+native_unit*2 +: 2] : 2'd0)) previous_bad=1'b1;
                if (old_a && (old_actual[192+native_unit*10 +: 10] !==
                    old_raw[192+native_unit*10 +: 10] ||
                    old_actual[2628+native_unit*14 +: 14] !==
                    {old_actual[192+native_unit*10 +: 10],2'd0,old_be})) previous_bad=1'b1;
                if (old_b && (old_actual[832+native_unit*10 +: 10] !==
                    old_raw[832+native_unit*10 +: 10] ||
                    old_actual[3524+native_unit*14 +: 14] !==
                    {old_actual[832+native_unit*10 +: 10],4'd0})) previous_bad=1'b1;
                if (old_w && old_actual[1600+native_unit*16 +: 16] !==
                    old_raw[1600+native_unit*16 +: 16]) previous_bad=1'b1;
                if (previous_q[1] && old_w) begin
                    // Literal WREA is not BE-any. Even a zero-byte unauthorized
                    // WREA is rejected; ACK equivalence uses the byte event.
                    if (|old_be) old_owned_write=1'b1;
                    if (!previous_q[209] || !previous_q[206] ||
                        native_unit[5:0]!=old_store_unit || old_be!==old_store[1929:1928] ||
                        old_actual[192+native_unit*10 +: 10]!==old_store[1911:1902] ||
                        old_actual[1600+native_unit*16 +: 16]!==old_store[1927:1912])
                        previous_bad=1'b1;
                end
            end
            if (previous_q[1]) begin
                if (previous_q[65:2]!==registry_ref || previous_q[129:66]!==invocation ||
                    previous_q[161:130]!==transaction || previous_q[2267:2140]!==pool_generation)
                    previous_bad=1'b1;
                if (previous_q[206]!==old_owned_write) previous_bad=1'b1;
                // Actual transfer, then registered receipt. These predicates
                // read no current ACK/CE and cannot feed a current-K loop.
                if (previous_q[202] && (stage_q!=S_GATHER || !dense_ticket_valid_q ||
                    requests_q!==previous_q[178:170]+9'd1 ||
                    dense_ticket_q[63:0]!==registry_ref ||
                    dense_ticket_q[127:64]!==invocation ||
                    dense_ticket_q[159:128]!==transaction ||
                    dense_ticket_q[168:160]!==previous_q[178:170] ||
                    dense_ticket_q[171:169]!==previous_q[181:179] ||
                    dense_ticket_q[177:172]!==pixel_q)) previous_bad=1'b1;
                if (previous_q[203] && (dense_ticket_valid_q ||
                    responses_q!==previous_q[178:170])) previous_bad=1'b1;
                if (previous_q[202] && previous_q[203]) previous_bad=1'b1;
                if (previous_q[204] && (!mean_ticket_valid_q || !mean_ref_ok ||
                    mean_ticket_q[214:209]!==previous_q[187:182]+6'd1 ||
                    mean_inputs_q!==({1'b0,previous_q[181:179],5'd0}+
                        {4'd0,previous_q[181:179],2'd0}+
                        {3'd0,previous_q[187:182]}+9'd1))) previous_bad=1'b1;
                if (previous_q[205] && (mean_ticket_valid_q || !audit_valid_q ||
                    stage_q!=S_STORE || lane_q!=4'd0 ||
                    mean_outputs_q!=={1'b0,previous_q[181:179]}+4'd1)) previous_bad=1'b1;
                if (previous_q[200] && !ctl_wait_q) previous_bad=1'b1;
                if (previous_q[201] && (ctl_wait_q ||
                    (previous_q[169:168]==2'd0 && stage_q!=S_START) ||
                    (previous_q[169:168]==2'd1 && stage_q!=S_GATHER) ||
                    (previous_q[169:168]==2'd2 && (stage_q!=S_RELEASE || !source_done_q)) ||
                    (previous_q[169:168]==2'd3 && (stage_q!=S_RESULT || !source_release_q))))
                    previous_bad=1'b1;
                if (previous_q[209] && (old_store[224:0]!==destination ||
                    old_store[1888:225]!==identity || old_store[1895:1892]>4'd11 ||
                    old_channel>7'd95 || old_store[1929:1928]!==2'b11 ||
                    old_store[1927:1920]!==8'd0)) previous_bad=1'b1;
                if (previous_q[206] && (stores_q!==old_channel+7'd1 ||
                    written_q[old_channel]!==1'b1)) previous_bad=1'b1;
                if (previous_q[207] && (!publication_done_q || stores_q!=7'd96 ||
                    written_q!={96{1'b1}} || audit_valid_q)) previous_bad=1'b1;
                if (previous_q[208] && (owner_q || !publication_done_q ||
                    !source_done_q || !source_release_q || requests_q!=9'd432 ||
                    responses_q!=9'd432 || mean_inputs_q!=9'd288 ||
                    mean_outputs_q!=4'd8 || stores_q!=7'd96 || written_q!={96{1'b1}}))
                    previous_bad=1'b1;
            end
        end
    end

    // There is at most one frontend output channel at a time. Early DONE has
    // an independent reply validator hold and can coexist with final scatter.
    reg output_present;
    reg [3:0] output_kind;
    reg [2623:0] output_packet;
    reg output_ack;
    always @* begin
        output_present=1'b0; output_kind=4'd13; output_packet=2624'd0; output_ack=1'b0;
        if (hub_ctl_valid) begin output_present=1'b1; output_kind=4'd2;
            output_packet[238:0]=hub_ctl_request; output_ack=actual_acks[1]; end
        else if (hub_dense_valid) begin output_present=1'b1; output_kind=4'd4;
            output_packet[205:0]=hub_dense_request; output_ack=actual_acks[3]; end
        else if (mean_in_valid) begin output_present=1'b1; output_kind=4'd6;
            output_packet[161:0]=mean_input; output_ack=actual_acks[5]; end
        else if (fe_candidate_store_valid) begin output_present=1'b1; output_kind=4'd8;
            output_packet[1929:0]=store_record; output_ack=actual_acks[7]; end
        else if (fe_candidate_publication_valid) begin output_present=1'b1; output_kind=4'd9;
            output_packet[1984:0]=publication_record; output_ack=actual_acks[8]; end
        else if (fe_candidate_result_valid) begin output_present=1'b1; output_kind=4'd10;
            output_packet[2285:0]=result_record; output_ack=actual_acks[9]; end
    end
    wire stalled_bad=(begin_held_q && (!begin_valid || begin_record!==begin_hold_q)) ||
        (reply_held_q && (!hub_raw_reply_valid || hub_reply!==reply_hold_q)) ||
        (response_held_q && (!hub_raw_response_valid || hub_response!==response_hold_q)) ||
        (mean_held_q && (!mean_raw_out_valid || mean_output!==mean_hold_q)) ||
        (output_held_q && (!output_present || output_kind!==output_kind_hold_q ||
            output_packet!==output_hold_q));
    wire registry_bad=checking && (authority_valid!==1'b1 || !authority_known ||
        authority_begin!==checking_begin || authority_facts[0]!==1'b1 ||
        authority_facts[23:16]!==8'hff);
    wire lease_bad=checking && (source_pool===destination_pool ||
        checking_begin[1830:1767]!==checking_begin[1509:1446] ||
        checking_begin[2055:1992]!==checking_begin[1509:1446] ||
        pool_lease_active[source_pool]!==1'b1 || pool_lease_active[destination_pool]!==1'b1 ||
        source_generation!==checking_begin[1766:1703] ||
        destination_generation!==checking_begin[1991:1928] ||
        authority_facts[4:1]!==4'hf || authority_facts[14:13]!==2'b11 ||
        hub_actual_native[2624+source_pool]!==1'b1 ||
        hub_actual_native[2626+source_pool]!==1'b0 ||
        hub_actual_native[2624+destination_pool]!==1'b1 ||
        hub_actual_native[2626+destination_pool]!==1'b1);
    wire coverage_bad=checking && (authority_facts[15:0]!==expected_facts ||
        pool_loaded[source_pool]!==1'b1 || pool_loaded[destination_pool]!==expected_facts[12]);
    wire hub_owner_bad=owner_q && hub_owner_valid &&
        (hub_owner_record[1:0]!==2'd0 || hub_owner_record[2]!==source[0] ||
        hub_owner_record[66:3]!==source[64:1] || hub_owner_record[130:67]!==source[128:65] ||
        hub_owner_record[162:131]!==source[160:129] || hub_owner_record[178:163]!==16'd432 ||
        hub_owner_record[194:179]!=={7'd0,requests_q} ||
        hub_owner_record[210:195]!=={7'd0,responses_q});
    wire ctl_request_bad=hub_ctl_valid && (!owner_q || ctl_wait_q ||
        (stage_q!=S_BIND && stage_q!=S_START && stage_q!=S_RELEASE) ||
        hub_ctl_request!==expected_ctl);
    wire dense_request_bad=hub_dense_valid && (!owner_q || stage_q!=S_GATHER || dense_ticket_valid_q ||
        audit_valid_q || requests_q>=9'd432 || hub_dense_request!==expected_dense);
    wire reply_bad=owner_q && hub_raw_reply_valid && (!reply_identity_ok || !reply_phase_ok);
    wire missing_owner_bad=owner_q && (stage_q!=S_BIND || ctl_wait_q) && stage_q!=S_RESULT &&
        !hub_owner_valid;
    wire route_bad=ctl_request_bad || dense_request_bad || reply_bad ||
        dense_response_bad || mean_input_bad || mean_output_bad || hub_owner_bad || missing_owner_bad;
    wire schema_bad=begin_valid && (owner_q || !begin_known || begin_record[5:0]!==6'd0);
    wire literal_bad=(begin_valid && (begin_dense_end[32] || begin_mean_end[32])) ||
        (owner_q && (stage_q>S_RESULT || pixel_q>6'd35 ||
            requests_q>9'd432 || responses_q>requests_q || mean_inputs_q>9'd288 ||
            mean_outputs_q>4'd8 || stores_q>7'd96));
    reg [7:0] w_code;
    reg [3:0] w_kind;
    reg [2623:0] w_packet;
    reg w_available;
    always @* begin
        w_code=8'd0; w_kind=4'd13; w_packet=2624'd0; w_available=1'b0;
        if (schema_bad) begin w_code=8'd1; w_kind=4'd0;
            w_packet[2279:0]=begin_record; w_available=1'b1; end
        else if (registry_bad) begin w_code=8'd2; w_kind=4'd1;
            w_packet[2303:0]={authority_facts,authority_begin}; w_available=authority_valid; end
        else if (lease_bad) begin w_code=8'd3; w_kind=4'd1;
            w_packet[2303:0]={authority_facts,authority_begin}; w_available=authority_valid; end
        else if (coverage_bad) begin w_code=8'd4; w_kind=4'd1;
            w_packet[2303:0]={authority_facts,authority_begin}; w_available=authority_valid; end
        else if (route_bad) begin
            w_code=8'd5;
            // Deterministic failing-predicate priority: CTL request, dense
            // request, reply, response, mean input, mean output, then owner.
            // A legal early SOURCE_DONE is not evidence of a mean failure;
            // owner-only failures retain NONE/unavailable, not a fabricated packet.
            if (ctl_request_bad) begin w_kind=4'd2; w_packet[238:0]=hub_ctl_request; w_available=1'b1; end
            else if (dense_request_bad) begin w_kind=4'd4; w_packet[205:0]=hub_dense_request; w_available=1'b1; end
            else if (reply_bad) begin w_kind=4'd3; w_packet[164:0]=hub_reply; w_available=1'b1; end
            else if (dense_response_bad) begin w_kind=4'd5; w_packet[306:0]=hub_response; w_available=1'b1; end
            else if (mean_input_bad) begin w_kind=4'd6; w_packet[161:0]=mean_input; w_available=1'b1; end
            else if (mean_output_bad) begin w_kind=4'd7; w_packet[159:0]=mean_output; w_available=1'b1; end
        end else if (stalled_bad) begin
            w_code=8'd6;
            if (begin_held_q && (!begin_valid || begin_record!==begin_hold_q)) begin
                w_kind=4'd0; w_available=begin_valid; w_packet[2279:0]=begin_record; end
            else if (reply_held_q && (!hub_raw_reply_valid || hub_reply!==reply_hold_q)) begin
                w_kind=4'd3; w_available=hub_raw_reply_valid; w_packet[164:0]=hub_reply; end
            else if (response_held_q && (!hub_raw_response_valid || hub_response!==response_hold_q)) begin
                w_kind=4'd5; w_available=hub_raw_response_valid; w_packet[306:0]=hub_response; end
            else if (mean_held_q && (!mean_raw_out_valid || mean_output!==mean_hold_q)) begin
                w_kind=4'd7; w_available=mean_raw_out_valid; w_packet[159:0]=mean_output; end
            else begin w_kind=output_kind_hold_q; w_available=output_present; w_packet=output_packet; end
        end else if (store_bad) begin w_code=8'd7; w_kind=4'd8;
            w_packet[1929:0]=store_record; w_available=1'b1; end
        else if (publication_bad) begin w_code=8'd9; w_kind=4'd9;
            w_packet[1984:0]=publication_record; w_available=1'b1; end
        else if (result_bad) begin w_code=8'd11; w_kind=4'd10;
            w_packet[2285:0]=result_record; w_available=1'b1; end
        else if (literal_bad) begin w_code=8'd12;
            if (begin_valid) begin w_kind=4'd0; w_packet[2279:0]=begin_record; w_available=1'b1; end
        end
        if (!w_available) w_packet=2624'd0;
    end
    wire adapter_w=private_run && w_code!=8'd0;
    wire adapter_o=private_run && (collision_now || previous_bad);
    wire hub_w=hub_observation[0] || hub_observation[2];
    wire hub_o=hub_observation[1];
    wire mean_w=mean_observation[0] || mean_observation[1];
    wire current_cause=adapter_w || fe_parent_w || hub_w || mean_w ||
        adapter_o || fe_parent_o || hub_o;
    assign kill=guard_failed || guard_kill || fault_q || current_cause;
    assign hub_guard_failed=guard_failed || fault_q;
    assign hub_guard_kill=kill;
    assign mean_guard_failed=guard_failed || fault_q;
    assign mean_guard_kill=kill;
    wire qualification=private_run && !kill;

    function [3:0] frontend_packet_kind;
        input [3:0] child_kind;
        begin
            case (child_kind)
                4'd0: frontend_packet_kind=4'd0;
                4'd1: frontend_packet_kind=4'd1;
                4'd2: frontend_packet_kind=4'd3;
                4'd3: frontend_packet_kind=4'd5;
                4'd4: frontend_packet_kind=4'd7;
                4'd5: frontend_packet_kind=4'd8;
                4'd6: frontend_packet_kind=4'd9;
                4'd7: frontend_packet_kind=4'd10;
                default: frontend_packet_kind=4'd13;
            endcase
        end
    endfunction
    reg [24:0] first_header;
    reg [2623:0] first_packet;
    reg first_eligible;
    always @* begin
        first_header=25'd0; first_packet=2624'd0;
        first_header[16:13]=stage_q;
        first_header[17]=owner_q || begin_valid;
        first_header[21:18]=4'd13;
        first_header[23]=owner_q;
        first_header[24]=previous_q[0];
        first_eligible=current_cause || guard_failed || guard_kill;
        if (adapter_w) begin
            first_header[1:0]=2'd0; first_header[4:2]=3'd0;
            first_header[12:5]=w_code; first_header[21:18]=w_kind;
            first_header[22]=w_available; first_packet=w_packet;
        end else if (fe_parent_w) begin
            first_header[1:0]=2'd0; first_header[4:2]=3'd1;
            if (fe_diagnostic_valid) begin
                first_header[12:5]=fe_diagnostic_record[7:0];
                first_header[21:18]=frontend_packet_kind(fe_diagnostic_record[15:12]);
            end
        end else if (hub_w) begin
            first_header[1:0]=2'd0; first_header[4:2]=3'd2;
            first_header[12:5]=hub_observation[0] ? hub_observation[10:3] : {4'd0,hub_fault_code};
            first_header[21:18]=4'd13;
        end else if (mean_w) begin
            first_header[1:0]=2'd0; first_header[4:2]=3'd3;
            if (mean_observation[2]) first_header[12:5]=mean_observation[10:3];
            first_header[21:18]=mean_in_valid ? 4'd6 : 4'd13;
            first_header[22]=mean_in_valid;
            if (mean_in_valid) first_packet[161:0]=mean_input;
        end else if (adapter_o) begin
            first_header[1:0]=2'd1; first_header[4:2]=3'd0;
            if (collision_now) begin first_header[12:5]=8'd8;
                first_header[21:18]=4'd11; first_header[22]=1'b1; first_packet=hub_raw_native; end
            else begin first_header[12:5]=8'd10; first_header[21:18]=4'd12; end
        end else if (fe_parent_o) begin
            first_header[1:0]=2'd1; first_header[4:2]=3'd1;
            if (fe_diagnostic_valid) begin
                first_header[12:5]=fe_diagnostic_record[7:0];
                first_header[21:18]=frontend_packet_kind(fe_diagnostic_record[15:12]);
            end
        end else if (hub_o) begin
            first_header[1:0]=2'd1; first_header[4:2]=3'd2;
            first_header[12:5]=hub_observation[10:3];
        end else begin
            first_header[1:0]=2'd2; first_header[4:2]=3'd4;
        end
    end

    // One and only one unchanged numeric frontend. No private-state access.
    // Registered owner routing limits this consumer's response envelope; it
    // does not hide shared hub/mean original W/O/sticky observations. Legitimate
    // other shared clients while unowned are not asserted to be Mean96 work.
    eits_mean96_service_frontend u_frontend (
        .clk(clk),.rst_n(rst_n),.guard_failed(guard_failed || fault_q),.guard_kill(kill),
        .begin_valid(forwarded_begin_valid),.begin_record(begin_record),
        .candidate_begin_ready(fe_candidate_begin_ready),.begin_ready(fe_begin_ready),
        .certificate_valid(authority_valid),.certificate_begin(authority_begin),
        .certificate_facts(authority_facts[15:0]),
        .hub_ctl_valid(hub_ctl_valid),.hub_candidate_ctl_ready(hub_raw_ctl_ready),
        .hub_ctl_op(ctl_op),.hub_ctl_pool(ctl_pool),.hub_ctl_kind(ctl_kind),
        .hub_ctl_lease(ctl_lease),.hub_ctl_job(ctl_job),.hub_ctl_corr(ctl_corr),
        .hub_ctl_expected_rsp(ctl_expected),.hub_ctl_base_tag(ctl_base),
        .hub_ctl_dw_oh(ctl_oh),.hub_ctl_dw_ow(ctl_ow),.hub_ctl_dw_sh2(ctl_sh2),
        .hub_ctl_dw_sw2(ctl_sw2),.hub_ctl_dw_tail_valid(ctl_tail),
        .hub_ctl_stem_gray(ctl_gray),.hub_ctl_ocr_edge8(ctl_edge),.hub_ctl_dense_packed_s1(ctl_packed),
        .hub_candidate_ctl_rsp_valid(owner_q && hub_raw_reply_valid),.hub_ctl_rsp_ready(hub_reply_ready),
        .hub_ctl_rsp_type(hub_reply[1:0]),.hub_ctl_rsp_pool(hub_reply[2]),
        .hub_ctl_rsp_kind(hub_reply[4:3]),.hub_ctl_rsp_lease(hub_reply[68:5]),
        .hub_ctl_rsp_job(hub_reply[132:69]),.hub_ctl_rsp_corr(hub_reply[164:133]),
        .hub_dense_req_valid(hub_dense_valid),.hub_candidate_dense_req_ready(hub_raw_dense_ready),
        .hub_dense_req_pool(dense_pool),.hub_dense_req_lease(dense_lease),.hub_dense_req_job(dense_job),
        .hub_dense_req_depth_a(dense_depth_a),.hub_dense_req_depth_b(dense_depth_b),
        .hub_dense_req_row_a(dense_row_a),.hub_dense_req_row_b(dense_row_b),
        .hub_dense_req_selector(dense_selector),.hub_dense_req_packed_s1(dense_packed),
        .hub_dense_req_tail_valid(dense_tail),.hub_dense_req_tag(dense_tag),
        .hub_candidate_rsp_valid(owner_q && hub_raw_response_valid),.hub_rsp_ready(hub_response_ready),
        .hub_rsp_kind(hub_response[1:0]),.hub_rsp_pool(hub_response[2]),
        .hub_rsp_lease(hub_response[66:3]),.hub_rsp_job(hub_response[130:67]),
        .hub_rsp_shared(hub_response[258:131]),.hub_rsp_dense_tail_valid(hub_response[274:259]),
        .hub_rsp_tag(hub_response[306:275]),.hub_packet_fault_now(hub_observation[0]),
        .hub_local_fault_sticky(hub_observation[2]),.hub_observed_collision(collision_now),
        .mean_in_valid(mean_in_valid),.mean_candidate_in_ready(mean_raw_in_ready),
        .mean_in_kind(mean_kind),.mean_in_first(mean_first),.mean_in_last(mean_last),
        .mean_in_sample_index(mean_index),.mean_in_value(mean_value),
        .mean_in_lane_mask(mean_mask),.mean_in_source_error(mean_error),.mean_in_tag(mean_tag),
        .mean_candidate_out_valid(owner_q && mean_raw_out_valid),.mean_out_ready(mean_out_ready),
        .mean_out_kind(mean_output[1:0]),.mean_out_value(mean_output[97:2]),
        .mean_out_lane_mask(mean_output[109:98]),.mean_out_error(mean_output[121:110]),
        .mean_out_tag(mean_output[153:122]),.mean_out_count(mean_output[159:154]),
        .mean_packet_fault_now(mean_observation[0]),.mean_local_fault_sticky(mean_observation[1]),
        .candidate_store_valid(fe_candidate_store_valid),.store_valid(fe_store_valid),
        .store_ready(hub_raw_load_ready),.store_record(store_record),
        .store_packet_fault_now(store_bad),.store_observed_collision(collision_now),
        .candidate_publication_valid(fe_candidate_publication_valid),.publication_valid(fe_publication_valid),
        .publication_ready(publication_reserved_ready),.publication_record(publication_record),
        .publication_packet_fault_now(publication_bad),
        .candidate_result_valid(fe_candidate_result_valid),.result_valid(fe_result_valid),
        .result_ready(result_reserved_ready),.result_record(result_record),.result_packet_fault_now(result_bad),
        .parent_cause(fe_parent_w),.parent_observed_cause(fe_parent_o),.fault(),.kill(),
        .diagnostic_valid(fe_diagnostic_valid),.diagnostic_record(fe_diagnostic_record)
    );

    // Every public side effect below uses actual qualified ACK. The frontend's
    // raw-based semantic transfer is independently checked on the next edge.
    always @(posedge clk) begin
        if (!rst_n) begin
            owner_q<=1'b0; fault_q<=1'b0; stage_q<=S_BEGIN; ctl_wait_q<=1'b0;
            group_q<=3'd0; pixel_q<=6'd0; part_q<=1'b0; lane_q<=4'd0;
            requests_q<=9'd0; responses_q<=9'd0; mean_inputs_q<=9'd0;
            mean_outputs_q<=4'd0; stores_q<=7'd0; written_q<=96'd0;
            publication_done_q<=1'b0; source_done_q<=1'b0; source_release_q<=1'b0;
            dense_ticket_valid_q<=1'b0; mean_ticket_valid_q<=1'b0; audit_valid_q<=1'b0;
            previous_q[0]<=1'b0; previous_frontend_store_ack_q<=1'b0;
            begin_held_q<=1'b0; reply_held_q<=1'b0; response_held_q<=1'b0;
            mean_held_q<=1'b0; output_held_q<=1'b0;
            diagnostic_valid_q<=1'b0; fe_diag_valid_q<=1'b0;
            hub_diag_valid_q<=1'b0; mean_diag_valid_q<=1'b0;
        end else begin
            // Secondary ORIGINAL child evidence can arrive after the first
            // common fault. No combined child fault or prevalid mean payload.
            if (!fe_diag_valid_q && fe_diagnostic_valid) begin
                fe_diag_valid_q<=1'b1; fe_diag_q<=fe_diagnostic_record;
            end
            if (!hub_diag_valid_q && (hub_observation[0] || hub_observation[1] || hub_observation[2])) begin
                hub_diag_valid_q<=1'b1;
                if (hub_observation[0] || hub_observation[1]) hub_diag_q<=hub_observation;
                else begin
                    // Projection of sticky fault_code4, NOT literal current
                    // obs_code/origin/available/tags (which are unavailable).
                    hub_diag_q<=174'd0; hub_diag_q[2]<=1'b1;
                    hub_diag_q[10:3]<={4'd0,hub_fault_code};
                end
            end
            if (!mean_diag_valid_q && mean_observation[2]) begin
                mean_diag_valid_q<=1'b1; mean_diag_q<=mean_observation;
            end
            if (!fault_q && first_eligible) begin
                fault_q<=1'b1; diagnostic_valid_q<=1'b1;
                diagnostic_header_q<=first_header; diagnostic_packet_q<=first_packet;
                diagnostic_previous_q<=previous_q[0] ? previous_q : 9312'd0;
            end
            // The first diagnostic retains the OLD checking snapshot. This
            // edge is also sampled once; later F freezes it for quarantine.
            // Neither snapshot rolls back or cancels prior native effects.
            if (!fault_q && !guard_failed) begin
                previous_q<={hub_actual_native,hub_raw_native,pool_generation,
                    store_record,fe_candidate_store_valid,actual_acks,expected_acks,
                    qualification,mean_index,group_q,requests_q,hub_reply[1:0],ctl_op,
                    stage_q,transaction,invocation,registry_ref,owner_q,1'b1};
                previous_frontend_store_ack_q<=fe_store_ack;
            end
            if (qualification) begin
                if (actual_acks[0]) begin_held_q<=1'b0;
                else if (begin_valid && !begin_held_q) begin
                    begin_held_q<=1'b1; begin_hold_q<=begin_record;
                end
                if (actual_acks[2]) reply_held_q<=1'b0;
                else if (owner_q && hub_raw_reply_valid && !reply_held_q) begin reply_held_q<=1'b1; reply_hold_q<=hub_reply; end
                if (actual_acks[4]) response_held_q<=1'b0;
                else if (owner_q && hub_raw_response_valid && !response_held_q) begin response_held_q<=1'b1; response_hold_q<=hub_response; end
                if (actual_acks[6]) mean_held_q<=1'b0;
                else if (owner_q && mean_raw_out_valid && !mean_held_q) begin mean_held_q<=1'b1; mean_hold_q<=mean_output; end
                if (output_ack) output_held_q<=1'b0;
                else if (output_present && !output_held_q) begin
                    output_held_q<=1'b1; output_hold_q<=output_packet; output_kind_hold_q<=output_kind;
                end
                if (actual_acks[0]) begin
                    owner_q<=1'b1; registry_q<=begin_record; stage_q<=S_BIND; ctl_wait_q<=1'b0;
                    group_q<=3'd0; pixel_q<=6'd0; part_q<=1'b0; lane_q<=4'd0;
                    requests_q<=9'd0; responses_q<=9'd0; mean_inputs_q<=9'd0;
                    mean_outputs_q<=4'd0; stores_q<=7'd0; written_q<=96'd0;
                    publication_done_q<=1'b0; source_done_q<=1'b0; source_release_q<=1'b0;
                end
                if (actual_acks[1]) ctl_wait_q<=1'b1;
                if (actual_acks[2]) begin
                    ctl_wait_q<=1'b0;
                    case (hub_reply[1:0])
                        2'd0: stage_q<=S_START;
                        2'd1: stage_q<=S_GATHER;
                        2'd2: begin source_done_q<=1'b1; stage_q<=S_RELEASE; end
                        2'd3: begin source_release_q<=1'b1; stage_q<=S_RESULT; end
                    endcase
                end
                if (actual_acks[3]) begin
                    dense_ticket_valid_q<=1'b1;
                    dense_ticket_q<={hub_dense_request,part_q,pixel_q,group_q,
                        requests_q,transaction,invocation,registry_ref};
                    requests_q<=requests_q+9'd1;
                end
                if (actual_acks[4]) begin
                    dense_ticket_valid_q<=1'b0; responses_q<=responses_q+9'd1;
                    if (double_sample && !part_q) part_q<=1'b1;
                    else stage_q<=S_MEAN;
                end
                if (actual_acks[5]) begin
                    mean_inputs_q<=mean_inputs_q+9'd1; part_q<=1'b0;
                    if (!mean_ticket_valid_q) begin
                        mean_ticket_valid_q<=1'b1;
                        mean_ticket_q<={6'd1,mean_mask,mean_kind,mean_tag,group_q,
                            transaction,invocation,registry_ref};
                    end else mean_ticket_q[214:209]<=mean_ticket_q[214:209]+6'd1;
                    if (pixel_q!=6'd35) begin pixel_q<=pixel_q+6'd1; stage_q<=S_GATHER; end
                end
                if (actual_acks[6]) begin
                    mean_ticket_valid_q<=1'b0; audit_valid_q<=1'b1; audit_q<=mean_output[97:2];
                    mean_outputs_q<=mean_outputs_q+4'd1; lane_q<=4'd0; stage_q<=S_STORE;
                end
                if (actual_acks[7]) begin
                    stores_q<=stores_q+7'd1; written_q[channel]<=1'b1;
                    if (lane_q==4'd11) begin
                        audit_valid_q<=1'b0;
                        if (group_q==3'd7) stage_q<=S_PUBLICATION;
                        else begin group_q<=group_q+3'd1; pixel_q<=6'd0; part_q<=1'b0; stage_q<=S_GATHER; end
                    end else lane_q<=lane_q+4'd1;
                end
                if (actual_acks[8]) begin publication_done_q<=1'b1; stage_q<=S_DONE; end
                if (actual_acks[9]) begin owner_q<=1'b0; stage_q<=S_BEGIN; ctl_wait_q<=1'b0; end
            end
        end
    end
    // The combined frontend fault/kill outputs are deliberately unconsumed.
    // Current causes come only from its original parent W/O observations.
endmodule
`default_nettype wire
