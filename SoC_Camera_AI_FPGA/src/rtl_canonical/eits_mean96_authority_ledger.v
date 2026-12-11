// C15B10: unlinked LOCAL_LEDGER_ONLY metadata/reservation/custody ledger.
// Public contract: docs/contracts.md [532482:562983], SHA256
// 2f7b59f41f0ca57c46cc6a5a70fcd87a56455ef44f649ea6cbf5d8d745f1e40a.
// Catalogue has exactly zero entries. No authority resolver, physical allocator,
// persistent namespace, genuine-event bridge, memory, mean or numeric pipeline.
// Inputs are observations/declarations, not proof of their hardware origin.
// 74 ordered ports: input20/32030 bits, output54/54498 bits. No parameters.
module eits_mean96_authority_ledger (
    input wire clk,
    input wire rst_n,
    input wire ledger_cold_reset_n,
    input wire guard_failed,
    input wire guard_kill,
    input wire reserve_valid,
    input wire [2279:0] reserve_begin,
    output wire reserve_candidate_ready,
    output wire reserve_ready,
    output wire [63:0] next_registry_ref,
    output wire namespace_exhausted,
    input wire [9739:0] raw_presented,
    input wire [9311:0] ap_sample_now,
    input wire final_qualification,
    input wire [4403:0] ref_observations,
    output wire [5:0] ref_candidate_ready,
    input wire head_bind_valid,
    input wire [2500:0] head_bind_record,
    output wire head_bind_candidate_ready,
    output wire head_bind_ready,
    input wire [1499:0] head_observation,
    output wire head_event_candidate_ready,
    input wire publication_valid,
    input wire result_valid,
    output wire publication_candidate_ready,
    output wire publication_ready,
    output wire result_candidate_ready,
    output wire result_ready,
    output wire published_valid,
    output wire [1984:0] published_record,
    output wire caller_result_candidate_valid,
    output wire caller_result_valid,
    output wire [2285:0] caller_result_record,
    input wire caller_result_ready,
    input wire retire_valid,
    input wire [2279:0] retire_begin,
    output wire retire_candidate_ready,
    output wire retire_ready,
    output wire retire_reply_candidate_valid,
    output wire retire_reply_valid,
    output wire [2283:0] retire_reply_record,
    input wire retire_reply_ready,
    output wire contribution_valid,
    output wire [2353:0] contribution_record,
    output wire [3:0] phase,
    output wire [2:0] head_phase,
    output wire local_W,
    output wire local_O,
    output wire local_sticky,
    output wire failed,
    output wire kill_request,
    output reg diagnostic_valid,
    output reg [28:0] diagnostic_header,
    output reg [2623:0] diagnostic_packet,
    output reg [15216:0] diagnostic_previous,
    output reg [2279:0] diagnostic_owner_begin,
    output wire retention_valid,
    output wire [2279:0] retention_begin,
    output wire [2500:0] retention_head_binding,
    output wire [11:0] retention_ref_valid,
    output wire [4379:0] retention_refs,
    output wire [95:0] retention_written_mask,
    output wire [77:0] retention_counters,
    output wire [15216:0] retention_snapshot,
    output wire retention_dense_valid,
    output wire [384:0] retention_dense_ticket,
    output wire retention_mean_valid,
    output wire [214:0] retention_mean_ticket,
    output wire retention_scatter_valid,
    output wire [159:0] retention_scatter_record,
    output wire [3:0] retention_phase,
    output wire [2:0] retention_head_phase,
    output wire history_unknown,
    output wire [1:0] quarantine_mask
);
    // Inherited LS records: Identity1664 graph/package/numeric/source/dest SHA256,
    // epoch/frame/job/invocation/source/dest logical leases; Bank225 pool/gen/job/
    // corr/publication; Begin2280 kind/scope/policy/txn/Identity/source/dest/bases/ref.
    // New LS records have the exact public offsets; helpers below never shorten
    // a token to its ordinal or a descriptor to its tag.
    localparam [3:0] EMPTY=4'd0, RESERVED=4'd1, ACTIVE=4'd2,
        PUBLISHED=4'd3, RESULT_PENDING=4'd4, HANDED_OFF=4'd5,
        RETIRE_WAIT=4'd6, CHECK_FINAL=4'd7, QUARANTINED=4'd8;
    localparam [2:0] H_SEAL=3'd0, H_DREQ=3'd1, H_DRSP=3'd2,
        H_BACKEND=3'd3, H_RETIRE=3'd4, H_RELEASE=3'd5,
        H_CLOSED=3'd6, H_UNBOUND=3'd7;
    reg owner_q, F_q, history_q, exhausted_q;
    reg [63:0] serial_q;
    reg [3:0] phase_q, ap_stage_q;
    reg [2:0] head_phase_q;
    reg [1:0] quarantine_q;
    reg [2279:0] begin_q;
    reg ap_scope_q, bind_done_q, start_done_q, done_q, released_q;
    reg source_borrowed_q;
    reg ctl_pending_q;
    reg [1:0] ctl_op_q;
    reg pub_q_valid, result_q_valid, handed_q, retire_reply_q_valid;
    reg [1984:0] publication_q;
    reg [2285:0] result_q;
    reg [2283:0] retire_reply_q;
    reg head_bound_q;
    reg [2500:0] head_q;
    reg [8:0] requests_q, responses_q, mean_inputs_q;
    reg [3:0] mean_outputs_q;
    reg [6:0] stores_q;
    reg [9:0] classifier_issues_q, classifier_returns_q;
    reg [9:0] backend_issues_q, backend_returns_q;
    reg [95:0] written_q;
    reg dense_valid_q, mean_valid_q, scatter_valid_q;
    reg [384:0] dense_q;
    reg [214:0] mean_q;
    reg [159:0] scatter_q;
    reg [3:0] scatter_lane_q;
    reg [11:0] refs_valid_q;
    reg [364:0] refs_q [0:11];
    // Return ACK does not make its slot free. This mask is released only AFTER
    // the following healthy OLD check, so no return/checking-edge slot credit.
    reg [11:0] returned_pending_q;
    reg [9:0] held_ap_q;
    reg [2623:0] held_ap_packet_q [0:9];
    reg [5:0] held_ref_q;
    reg [364:0] held_ref_packet_q [0:5];
    reg held_head_q, held_bind_q, held_reserve_q, held_retire_q;
    reg [747:0] held_head_packet_q;
    reg [2500:0] held_bind_packet_q;
    reg [2279:0] held_reserve_packet_q, held_retire_packet_q;
    reg old_valid_q, old_owner_q, old_scope_q, old_checked_q;
    reg [15216:0] old_q;
    reg [2279:0] old_begin_q;
    reg [9:0] old_raw_fire_q, old_allowed_q;
    reg [5:0] old_ref_allowed_q;
    reg old_head_allowed_q;
    reg [1:0] old_sink_acks_q;
    reg [3:0] old_ap_stage_q;
    reg old_begin_valid_q, old_store_valid_q;
    reg [1929:0] old_store_q;
    reg [205:0] old_dense_req_q;
    reg fence_q;
    wire [1663:0] owner_identity=begin_q[1701:38];
    wire [224:0] source_bank=begin_q[1926:1702];
    wire [224:0] destination_bank=begin_q[2151:1927];
    wire [63:0] owner_registry=begin_q[2279:2216];
    wire [63:0] owner_invocation=begin_q[1573:1510];
    wire [31:0] owner_transaction=begin_q[37:6];
    wire [9:0] ap_actual=ap_sample_now[208:199];
    wire [9:0] ap_raw_fire=raw_presented[9:0]&raw_presented[19:10];
    wire [31:0] dense_base=begin_q[2183:2152];
    wire [31:0] mean_base=begin_q[2215:2184];
    wire [9:0] classifier_total=head_q[2362:2353];
    wire [9:0] backend_total=head_q[2372:2363];
    wire [733:0] ro0=ref_observations[733:0];
    wire [733:0] ro1=ref_observations[1467:734];
    wire [733:0] ro2=ref_observations[2201:1468];
    wire [733:0] ro3=ref_observations[2935:2202];
    wire [733:0] ro4=ref_observations[3669:2936];
    wire [733:0] ro5=ref_observations[4403:3670];
    wire [5:0] ref_actual={ro5[367]&ro5[368],ro4[367]&ro4[368],
        ro3[367]&ro3[368],ro2[367]&ro2[368],ro1[367]&ro1[368],
        ro0[367]&ro0[368]};
    wire head_actual=head_observation[750]&head_observation[751];
    wire [8:0] mean_group_word_now=mean_inputs_q/9'd36;
    wire [8:0] mean_index_word_now=mean_inputs_q%9'd36;
    wire [2:0] mean_group_now=mean_group_word_now[2:0];
    wire [5:0] mean_index_now=mean_index_word_now[5:0];
    wire [5:0] ref_take;
    wire head_take;

    // Local generated indices are explicitly narrowed; no observed packet is clipped.
    function [3:0] index4;
        input integer n;
        begin index4=n[3:0]; end
    endfunction
    function begin_shape;
        input [2279:0] b;
        reg [32:0] dt,mt;
        begin
            dt={1'b0,b[2183:2152]}+33'd431;
            mt={1'b0,b[2215:2184]}+33'd7;
            begin_shape=(b[5:0]==6'd0 && b[1702]!=b[1927] &&
                b[1830:1767]==b[1509:1446] &&
                b[2055:1992]==b[1509:1446] && !dt[32] && !mt[32]);
        end
    endfunction
    function [364:0] token;
        input [2279:0] b;
        input [2:0] cl;
        input [8:0] ordinal;
        reg [224:0] bank;
        begin
            if(cl<=3'd2) bank=b[1926:1702]; else bank=b[2151:1927];
            token={ordinal,cl,bank,b[1573:1510],b[2279:2216]};
        end
    endfunction
    function [2:0] dense_group;
        input [8:0] seq;
        begin
            if(seq<9'd36) dense_group=3'd0;
            else if(seq<9'd108) dense_group=3'd1;
            else if(seq<9'd180) dense_group=3'd2;
            else if(seq<9'd216) dense_group=3'd3;
            else if(seq<9'd252) dense_group=3'd4;
            else if(seq<9'd324) dense_group=3'd5;
            else if(seq<9'd396) dense_group=3'd6;
            else dense_group=3'd7;
        end
    endfunction
    function integer group_base;
        input [2:0] g;
        begin
            case(g)
                3'd0:group_base=0; 3'd1:group_base=36;
                3'd2:group_base=108; 3'd3:group_base=180;
                3'd4:group_base=216; 3'd5:group_base=252;
                3'd6:group_base=324; default:group_base=396;
            endcase
        end
    endfunction
    function double_group;
        input [2:0] g;
        begin double_group=(g==1 || g==2 || g==5 || g==6); end
    endfunction
    function [5:0] dense_pixel;
        input [8:0] seq;
        integer remn,pixel_word;
        reg [2:0] g;
        begin
            g=dense_group(seq); remn={23'd0,seq}-group_base(g);
            if(double_group(g)) pixel_word=remn/2; else pixel_word=remn;
            dense_pixel=pixel_word[5:0];
        end
    endfunction
    function dense_part;
        input [8:0] seq;
        integer remn;
        reg [2:0] g;
        begin
            g=dense_group(seq); remn={23'd0,seq}-group_base(g);
            dense_part=double_group(g)&&(remn%2!=0);
        end
    endfunction
    function [205:0] expected_dense;
        input [2279:0] b;
        input [8:0] seq;
        reg [2:0] g;
        reg [5:0] pix;
        reg part;
        reg [9:0] row;
        reg [3:0] sel;
        reg [31:0] tag;
        integer blk;
        reg [31:0] row_word;
        begin
            g=dense_group(seq); pix=dense_pixel(seq); part=dense_part(seq);
            blk=(12*g)/16+part; row_word=18*blk+{26'd0,pix}/32'd2;
            row=row_word[9:0]; sel={3'd0,pix[0]};
            tag=b[2183:2152]+{23'd0,seq};
            expected_dense={tag,16'hffff,1'b0,sel,row,row,2'd1,2'd0,
                b[1830:1767],b[1766:1703],b[1702]};
        end
    endfunction
    function [2623:0] ap_packet;
        input [9739:0] r;
        input integer index;
        begin
            ap_packet=2624'd0;
            case(index)
                0:ap_packet[2279:0]=r[2299:20];
                1:ap_packet[238:0]=r[2538:2300];
                2:ap_packet[164:0]=r[2703:2539];
                3:ap_packet[205:0]=r[2909:2704];
                4:ap_packet[306:0]=r[3216:2910];
                5:ap_packet[161:0]=r[3378:3217];
                6:ap_packet[159:0]=r[3538:3379];
                7:ap_packet[1929:0]=r[5468:3539];
                8:ap_packet[1984:0]=r[7453:5469];
                9:ap_packet[2285:0]=r[9739:7454];
                default:ap_packet=2624'd0;
            endcase
        end
    endfunction
    function [1929:0] expected_store;
        input [2279:0] b;
        input [214:0] m;
        input [159:0] scatter;
        input [3:0] lane;
        integer channeln,row_word;
        reg [31:0] unit_word;
        reg [5:0] unitn;
        reg [9:0] rown;
        reg [7:0] value;
        begin
            channeln=12*m[162:160]+{28'd0,lane};
            unit_word=b[1927]*32+(channeln%8)*4+(channeln%16)/8;
            unitn=unit_word[5:0]; row_word=channeln/16;
            rown=row_word[9:0]; value=8'd0;
            if(lane<12) value=scatter[2+lane*8+:8];
            expected_store={2'b11,8'd0,value,rown,unitn,lane,m[162:160],
                b[1701:38],b[2151:1927]};
        end
    endfunction
    function [1984:0] expected_publication;
        input [2279:0] b;
        begin expected_publication={96'hffffffffffffffffffffffff,b[2151:1927],b[1701:38]}; end
    endfunction
    function [2285:0] expected_result;
        input [2279:0] b;
        begin expected_result={1'b1,1'b1,96'hffffffffffffffffffffffff,
            7'd96,4'd8,9'd288,9'd432,9'd432,b[2151:1927],
            b[1926:1702],b[1701:38],b[37:6],2'd0,2'd0}; end
    endfunction
    function head_binding_shape;
        input [2500:0] h;
        input [2279:0] b;
        reg [1663:0] id;
        reg [528:0] own;
        reg [334:0] d;
        reg [31:0] a,c,e,f,g;
        begin
            id=h[1823:160]; own=h[2352:1824]; d=own[528:194];
            a=h[2404:2373]; c=h[2436:2405]; e=h[2468:2437];
            f=h[2500:2469]; g=d[334:303];
            head_binding_shape=(h[159:0]=={b[37:6],b[1573:1510],b[2279:2216]} &&
                id[767:0]==b[805:38] && id[1471:1280]==b[1509:1318] &&
                id[1023:768]==b[1317:1062] && own[1:0]<=2'd1 &&
                own[129:66]==id[1471:1408] &&
                d[87:72]==16'd3 && d[103:88]==16'd0 &&
                d[119:104]==16'd1 && d[135:120]==16'd1 &&
                d[151:136]==16'd0 && d[167:152]==16'd0 &&
                d[183:168]==16'd1 && d[199:184]==16'd1 &&
                d[215:200]==16'd1 && d[224:216]==9'd1 &&
                d[226:225]==2'd1 && d[238:227]==12'h007 &&
                h[2362:2353]>=10'd1 && h[2362:2353]<=10'd512 &&
                h[2372:2363]>=10'd1 && h[2372:2363]<=10'd512 &&
                a!=c && a!=e && a!=f && a!=g && c!=e && c!=f &&
                c!=g && e!=f && e!=g && f!=g);
        end
    endfunction
    function head_event_shape;
        input [747:0] e;
        input [2500:0] h;
        input [2:0] kind;
        reg [528:0] own;
        reg [334:0] d;
        reg [31:0] tag;
        reg ok;
        begin
            own=h[2352:1824]; d=own[528:194];
            case(kind)
                3'd0:tag=h[2404:2373];
                3'd1,3'd2:tag=d[334:303];
                3'd3:tag=h[2500:2469];
                3'd4:tag=h[2436:2405];
                3'd5:tag=h[2468:2437];
                default:tag=32'd0;
            endcase
            ok=(e[2:0]==kind && e[196:3]==own[193:0] &&
                e[228:197]==tag);
            case(kind)
                3'd0,3'd4,3'd5:ok=ok && e[747:229]==519'd0;
                3'd1,3'd2:begin
                    ok=ok && e[230:229]==2'd1 && e[242:231]==12'h007 &&
                        e[266:243]==24'd0 && e[298:267]==d[270:239] &&
                        e[330:299]==d[302:271] && e[362:331]==32'd0 &&
                        !e[363];
                    if(kind==3'd1) ok=ok && e[747:364]==384'd0;
                    else ok=ok && e[747:460]==288'd0;
                end
                3'd3:ok=ok && e[330:229]==102'd0 &&
                    e[362:331]==32'd12 && !e[363] && e[747:364]==384'd0;
                default:ok=1'b0;
            endcase
            head_event_shape=ok;
        end
    endfunction

    reg [7:0] w_code;
    reg [3:0] w_packet_kind,w_route,w_slot;
    reg [2623:0] w_packet;
    reg w_available;
    reg old_bad;
    reg [9:0] allowed_now;
    reg [5:0] ref_ready_now;
    reg head_ready_now;
    integer class_issue_slot,backend_issue_slot;
    integer class_return_slot,backend_return_slot;
    integer cap_i,w_j,w_k,w_channeln;
    reg [733:0] rob;
    reg [364:0] rt;
    reg [2623:0] packet_tmp;
    reg [238:0] ctl_tmp;
    reg [164:0] reply_tmp;
    reg [306:0] response_tmp;
    reg [161:0] input_tmp;
    reg [159:0] output_tmp;
    reg [1929:0] store_tmp;
    reg [528:0] head_owner_tmp;
    reg [334:0] descriptor_tmp;
    reg [3:0] op_expected;
    reg [63:0] source_a_mask,source_b_mask;
    reg [2623:0] old_raw_native;
    reg [4419:0] old_actual_native;
    reg [9311:0] old_ap;
    reg [733:0] old_ro;
    reg [1499:0] old_head;
    reg old_ref_expected,old_ref_actual;
    reg [5:0] old_ref_effects;
    reg [5:0] old_ref_expected_effects;
    reg [9:0] observable_now;
    reg any_new_owned_obligation;
    wire C5_closed=head_bound_q &&
        classifier_issues_q==classifier_total && classifier_returns_q==classifier_total &&
        refs_valid_q[7:5]==3'd0 && !held_ref_q[2] && !held_ref_q[3];
    wire C6_closed=head_bound_q &&
        backend_issues_q==backend_total && backend_returns_q==backend_total &&
        refs_valid_q[10:8]==3'd0 && !held_ref_q[4] && !held_ref_q[5];
    wire base_custody_closure=owner_q && handed_q && head_bound_q &&
        head_phase_q==H_CLOSED && C5_closed && C6_closed &&
        (refs_valid_q&12'h7ef)==12'd0 && returned_pending_q==12'd0 &&
        !dense_valid_q && !mean_valid_q && !scatter_valid_q &&
        held_ref_q==6'd0 && !held_head_q && !held_bind_q &&
        held_ap_q==10'd0 && old_checked_q;
    wire qualification=ledger_cold_reset_n&&rst_n&&!F_q&&!guard_failed&&
        !guard_kill&&!local_W&&!local_O;
    wire reserve_ack=reserve_valid&&reserve_ready;
    wire bind_ack=head_bind_valid&&head_bind_ready;
    wire pub_ack=publication_valid&&publication_ready;
    wire result_ack=result_valid&&result_ready;
    wire caller_ack=caller_result_valid&&caller_result_ready;
    wire retire_ack=retire_valid&&retire_ready;
    wire retire_reply_ack=retire_reply_valid&&retire_reply_ready;
    wire healthy_old=old_valid_q&&!old_bad;
    assign phase=F_q?QUARANTINED:phase_q;
    assign head_phase=head_phase_q;
    assign local_W=rst_n&&ledger_cold_reset_n&&(w_code!=8'd0);
    assign local_O=rst_n&&ledger_cold_reset_n&&old_valid_q&&old_bad;
    assign local_sticky=F_q;
    assign failed=F_q||guard_failed;
    assign kill_request=rst_n&&(F_q||local_W||local_O);
    assign next_registry_ref=serial_q;
    assign namespace_exhausted=exhausted_q;
    assign reserve_candidate_ready=!F_q&&!owner_q&&phase_q==EMPTY&&!exhausted_q&&
        !held_head_q&&!held_bind_q&&!held_retire_q&&held_ap_q==10'd0&&
        held_ref_q==6'd0&&!retire_reply_q_valid&&!result_q_valid&&!pub_q_valid&&
        refs_valid_q==12'd0&&!fence_q;
    assign reserve_ready=reserve_candidate_ready&&qualification;
    assign ref_candidate_ready=ref_ready_now;
    // Literal effects are recorded regardless. Only matching original transfers
    // can create a valid semantic table entry; mismatch remains an OLD cause.
    assign ref_take[0]=ref_actual[0]&&ref_ready_now[0]&&ro0[0]&&ro0[1]&&ro0[733:369]==ro0[366:2];
    assign ref_take[1]=ref_actual[1]&&ref_ready_now[1]&&ro1[0]&&ro1[1]&&ro1[733:369]==ro1[366:2];
    assign ref_take[2]=ref_actual[2]&&ref_ready_now[2]&&ro2[0]&&ro2[1]&&ro2[733:369]==ro2[366:2];
    assign ref_take[3]=ref_actual[3]&&ref_ready_now[3]&&ro3[0]&&ro3[1]&&ro3[733:369]==ro3[366:2];
    assign ref_take[4]=ref_actual[4]&&ref_ready_now[4]&&ro4[0]&&ro4[1]&&ro4[733:369]==ro4[366:2];
    assign ref_take[5]=ref_actual[5]&&ref_ready_now[5]&&ro5[0]&&ro5[1]&&ro5[733:369]==ro5[366:2];
    assign head_take=head_actual&&head_ready_now&&head_observation[0]&&head_observation[1]&&
        head_observation[1499:752]==head_observation[749:2];
    assign head_bind_candidate_ready=!F_q&&owner_q&&handed_q&&!head_bound_q&&
        head_phase_q==H_UNBOUND&&phase_q==HANDED_OFF;
    assign head_bind_ready=head_bind_candidate_ready&&qualification;
    assign head_event_candidate_ready=head_ready_now;
    assign publication_candidate_ready=!F_q&&owner_q&&ap_scope_q&&
        ap_stage_q==4'd6&&!pub_q_valid&&stores_q==7'd96&&
        written_q==96'hffffffffffffffffffffffff&&!dense_valid_q&&!mean_valid_q&&
        !scatter_valid_q&&!refs_valid_q[2]&&!refs_valid_q[3];
    assign publication_ready=publication_candidate_ready&&qualification;
    assign result_candidate_ready=!F_q&&owner_q&&ap_scope_q&&ap_stage_q==4'd9&&
        pub_q_valid&&done_q&&released_q&&!refs_valid_q[1]&&!result_q_valid&&
        requests_q==9'd432&&responses_q==9'd432&&mean_inputs_q==9'd288&&
        mean_outputs_q==4'd8&&stores_q==7'd96&&
        written_q==96'hffffffffffffffffffffffff;
    assign result_ready=result_candidate_ready&&qualification;
    assign published_valid=pub_q_valid&&qualification;
    assign published_record=publication_q;
    assign caller_result_candidate_valid=result_q_valid&&!handed_q;
    assign caller_result_valid=caller_result_candidate_valid&&qualification;
    assign caller_result_record=result_q;
    assign retire_candidate_ready=!F_q&&phase_q==HANDED_OFF&&
        base_custody_closure&&!retire_reply_q_valid;
    assign retire_ready=retire_candidate_ready&&qualification;
    assign retire_reply_candidate_valid=retire_reply_q_valid;
    assign retire_reply_valid=retire_reply_candidate_valid&&qualification;
    assign retire_reply_record=retire_reply_q;
    // Payload facts are REGISTERED; availability is fail-closed qualification.
    // A future resolver cannot promote this contribution to AP full authority.
    assign contribution_valid=owner_q&&(phase_q>=RESERVED)&&(phase_q<=CHECK_FINAL)&&
        qualification&&!history_unknown&&(quarantine_mask==2'b00);
    assign contribution_record=contribution_valid ?
        {begin_q,(pub_q_valid?24'h6f1000:24'h6f0800),24'h6f1800,24'h6f1800,2'd0} :
        2354'd0;
    assign retention_valid=owner_q||held_reserve_q||held_retire_q||held_bind_q||
        held_head_q||(|held_ap_q)||(|held_ref_q)||diagnostic_valid;
    assign retention_begin=begin_q;
    assign retention_head_binding=head_q;
    assign retention_ref_valid=refs_valid_q;
    generate
        genvar rslot;
        for(rslot=0;rslot<12;rslot=rslot+1) begin: retained_tokens
            assign retention_refs[rslot*365+:365]=refs_q[rslot];
        end
    endgenerate
    assign retention_written_mask=written_q;
    assign retention_counters={backend_returns_q,backend_issues_q,
        classifier_returns_q,classifier_issues_q,stores_q,mean_outputs_q,
        mean_inputs_q,responses_q,requests_q};
    assign retention_snapshot=old_q;
    assign retention_dense_valid=dense_valid_q;
    assign retention_dense_ticket=dense_q;
    assign retention_mean_valid=mean_valid_q;
    assign retention_mean_ticket=mean_q;
    assign retention_scatter_valid=scatter_valid_q;
    assign retention_scatter_record=scatter_q;
    // progress phases are retained even when the public phase is QUARANTINED.
    assign retention_phase=phase_q;
    assign retention_head_phase=head_phase_q;
    assign history_unknown=history_q;
    assign quarantine_mask=history_q?2'b11:quarantine_q;

    task choose_W;
        input [7:0] code;
        input [3:0] pk,route,slot;
        input [2623:0] packet;
        input available;
        begin
            if(w_code==0 || code<w_code ||
                (code==w_code && (pk<w_packet_kind ||
                (pk==w_packet_kind && (route<w_route ||
                (route==w_route && slot<w_slot)))))) begin
                w_code=code; w_packet_kind=pk; w_route=route; w_slot=slot;
                w_packet=available?packet:2624'd0; w_available=available;
            end
        end
    endtask

    always @* begin
        class_issue_slot=-1; backend_issue_slot=-1;
        class_return_slot=-1; backend_return_slot=-1;
        for(cap_i=7;cap_i>=5;cap_i=cap_i-1)
            if(!refs_valid_q[cap_i]) class_issue_slot=cap_i;
        for(cap_i=10;cap_i>=8;cap_i=cap_i-1)
            if(!refs_valid_q[cap_i]) backend_issue_slot=cap_i;
        for(cap_i=5;cap_i<=7;cap_i=cap_i+1)
            if(refs_valid_q[cap_i]&&refs_q[cap_i]==ro3[366:2]) class_return_slot=cap_i;
        for(cap_i=8;cap_i<=10;cap_i=cap_i+1)
            if(refs_valid_q[cap_i]&&refs_q[cap_i]==ro5[366:2]) backend_return_slot=cap_i;
        ref_ready_now=6'd0;
        if(!F_q&&owner_q) begin
            ref_ready_now[0]=(phase_q==RESERVED&&!source_borrowed_q&&!refs_valid_q[0]&&!ap_scope_q);
            ref_ready_now[1]=handed_q&&head_bound_q&&head_phase_q==H_CLOSED&&
                C5_closed&&C6_closed&&!refs_valid_q[1]&&!refs_valid_q[2]&&
                !refs_valid_q[3]&&!dense_valid_q&&!mean_valid_q&&!scatter_valid_q&&
                refs_valid_q[0]&&!returned_pending_q[0]&&old_checked_q;
            ref_ready_now[2]=head_bound_q&&handed_q&&head_phase_q==H_SEAL&&
                classifier_issues_q<classifier_total&&class_issue_slot>=0;
            ref_ready_now[3]=head_bound_q&&classifier_returns_q<classifier_issues_q&&
                class_return_slot>=0&&!returned_pending_q[class_return_slot];
            ref_ready_now[4]=head_bound_q&&handed_q&&head_phase_q==H_BACKEND&&
                backend_issues_q<backend_total&&backend_issue_slot>=0;
            ref_ready_now[5]=head_bound_q&&backend_returns_q<backend_issues_q&&
                backend_return_slot>=0&&!returned_pending_q[backend_return_slot];
        end
        head_ready_now=1'b0;
        if(!F_q&&owner_q&&head_bound_q&&handed_q) begin
            case(head_phase_q)
                H_SEAL,H_DREQ,H_DRSP:head_ready_now=C5_closed&&
                    backend_issues_q==0&&backend_returns_q==0;
                H_BACKEND,H_RETIRE:head_ready_now=C5_closed&&C6_closed;
                H_RELEASE:head_ready_now=C5_closed&&C6_closed&&
                    !refs_valid_q[1]&&!refs_valid_q[2]&&!refs_valid_q[3]&&
                    !ctl_pending_q&&!dense_valid_q&&!mean_valid_q&&!scatter_valid_q;
                default:head_ready_now=1'b0;
            endcase
        end
        allowed_now=10'd0;
        allowed_now[0]=owner_q&&phase_q==RESERVED&&refs_valid_q[0]&&
            !returned_pending_q[0]&&!ap_scope_q;
        if(owner_q&&ap_scope_q) begin
            allowed_now[1]=!ctl_pending_q &&
                ((ap_stage_q==1&&!bind_done_q) ||
                (ap_stage_q==2&&bind_done_q&&!start_done_q) ||
                (ap_stage_q==8&&done_q&&!released_q));
            allowed_now[2]=(ctl_pending_q ||
                (pub_q_valid&&!done_q&&requests_q==9'd432&&responses_q==9'd432));
            allowed_now[3]=ap_stage_q==3&&start_done_q&&requests_q<9'd432&&
                !dense_valid_q&&!refs_valid_q[2];
            allowed_now[4]=ap_stage_q==3&&dense_valid_q&&!returned_pending_q[2];
            allowed_now[5]=ap_stage_q==3&&mean_inputs_q<9'd288&&
                (!mean_valid_q || mean_q[214:209]<6'd36)&&
                !scatter_valid_q &&
                {23'd0,responses_q}>=group_base(mean_group_now)+
                    ({26'd0,mean_index_now}+32'd1)*(double_group(mean_group_now)?2:1);
            allowed_now[6]=ap_stage_q==4&&mean_valid_q&&mean_q[214:209]==6'd36&&
                !scatter_valid_q;
            allowed_now[7]=ap_stage_q==5&&scatter_valid_q&&scatter_lane_q<12;
            allowed_now[8]=publication_candidate_ready;
            allowed_now[9]=result_candidate_ready;
        end
        // Original AP producers are tracked; unrelated raw shared-hub traffic
        // while AP is unowned is not fabricated into a Mean96 stalled packet.
        observable_now=10'b1100000001;
        if(ap_scope_q) observable_now=10'h3ff;
        // Current effects are used ONLY for future-obligation custody, never W/O.
        any_new_owned_obligation=(ap_scope_q&&(|ap_actual))||
            (owner_q&&ap_actual[0])||(|ref_actual)||head_actual||
            bind_ack||pub_ack||result_ack||caller_ack||retire_ack||retire_reply_ack;
        if(owner_q&&ap_sample_now[1]) begin
            for(cap_i=0;cap_i<64;cap_i=cap_i+1)
                if(ap_sample_now[4892+64+cap_i] &&
                    (cap_i/32=={31'd0,source_bank[0]} ||
                     cap_i/32=={31'd0,destination_bank[0]}))
                    any_new_owned_obligation=1'b1;
        end
    end

    always @* begin
        w_code=8'd0; w_packet_kind=4'd13; w_route=4'd0; w_slot=4'd0;
        w_packet=2624'd0; w_available=1'b0;
        packet_tmp=2624'd0; ctl_tmp=239'd0; reply_tmp=165'd0;
        response_tmp=307'd0; input_tmp=162'd0; output_tmp=160'd0;
        store_tmp=1930'd0; rob=734'd0; rt=365'd0;
        op_expected=4'd0; head_owner_tmp=529'd0; descriptor_tmp=335'd0;
        w_channeln=0;
        if(reserve_valid) begin
            packet_tmp=2624'd0; packet_tmp[2279:0]=reserve_begin;
            if(!begin_shape(reserve_begin)||reserve_begin[2279:2216]!=serial_q)
                choose_W(8'd1,4'd0,4'd11,4'd0,packet_tmp,1'b1);
            if(exhausted_q)
                choose_W(8'd11,4'd0,4'd11,4'd0,packet_tmp,1'b1);
        end
        if(held_reserve_q&&(!reserve_valid||reserve_begin!=held_reserve_packet_q)) begin
            packet_tmp=2624'd0; packet_tmp[2279:0]=reserve_begin;
            choose_W(8'd4,reserve_valid?4'd0:4'd13,4'd11,4'd0,packet_tmp,reserve_valid);
        end
        for(w_j=0;w_j<10;w_j=w_j+1) begin
            packet_tmp=ap_packet(raw_presented,w_j);
            if(held_ap_q[w_j]&&(!raw_presented[w_j]||
                packet_tmp!=held_ap_packet_q[w_j]))
                choose_W(8'd4,raw_presented[w_j]?index4(w_j+1):4'd13,
                    4'd0,4'd0,packet_tmp,raw_presented[w_j]);
        end
        if(raw_presented[0]) begin
            packet_tmp=ap_packet(raw_presented,0);
            if(!owner_q||raw_presented[2299:20]!=begin_q)
                choose_W(8'd2,4'd1,4'd0,4'd0,packet_tmp,1'b1);
            if(!begin_shape(raw_presented[2299:20])||ap_scope_q||phase_q!=RESERVED)
                choose_W(8'd3,4'd1,4'd0,4'd0,packet_tmp,1'b1);
        end
        if(ap_scope_q) begin
            ctl_tmp=raw_presented[2538:2300];
            if(raw_presented[1]) begin
                packet_tmp=ap_packet(raw_presented,1);
                if(ctl_tmp[164:2]!={source_bank[160:129],source_bank[128:65],
                    source_bank[64:1],2'd0,source_bank[0]})
                    choose_W(8'd2,4'd2,4'd0,4'd0,packet_tmp,1'b1);
                if(ap_stage_q==1) op_expected=0;
                else if(ap_stage_q==2) op_expected=1;
                else if(ap_stage_q==8) op_expected=2;
                else op_expected=4'd15;
                if({2'd0,ctl_tmp[1:0]}!=op_expected||ctl_pending_q)
                    choose_W(8'd3,4'd2,4'd0,4'd0,packet_tmp,1'b1);
                // Non-BIND unused formatter fields have no invented canonical
                // rule. All239 original bits are still held and captured.
                if(ctl_tmp[1:0]==0 &&
                    (ctl_tmp[238:213]!=26'd0||ctl_tmp[212:181]!=dense_base||
                    ctl_tmp[180:165]!=16'd432))
                    choose_W(8'd3,4'd2,4'd0,4'd0,packet_tmp,1'b1);
            end
            reply_tmp=raw_presented[2703:2539];
            if(raw_presented[2]) begin
                packet_tmp=ap_packet(raw_presented,2);
                if(reply_tmp[164:2]!={source_bank[160:129],source_bank[128:65],
                    source_bank[64:1],2'd0,source_bank[0]})
                    choose_W(8'd2,4'd3,4'd0,4'd0,packet_tmp,1'b1);
                case(reply_tmp[1:0])
                    2'd0:if(!ctl_pending_q||ctl_op_q!=0||bind_done_q)
                        choose_W(8'd3,4'd3,4'd0,4'd0,packet_tmp,1'b1);
                    2'd1:if(!ctl_pending_q||ctl_op_q!=1||start_done_q)
                        choose_W(8'd3,4'd3,4'd0,4'd0,packet_tmp,1'b1);
                    2'd2:if(requests_q!=9'd432||responses_q!=9'd432||done_q)
                        choose_W(8'd3,4'd3,4'd0,4'd0,packet_tmp,1'b1);
                    2'd3:if(!ctl_pending_q||ctl_op_q!=2||!done_q||released_q)
                        choose_W(8'd3,4'd3,4'd0,4'd0,packet_tmp,1'b1);
                endcase
            end
            if(raw_presented[3]) begin
                packet_tmp=ap_packet(raw_presented,3);
                if(requests_q>=9'd432||raw_presented[2909:2704]!=expected_dense(begin_q,requests_q))
                    choose_W(8'd5,4'd4,4'd0,4'd2,packet_tmp,1'b1);
                if(ap_stage_q!=3||!start_done_q)
                    choose_W(8'd3,4'd4,4'd0,4'd2,packet_tmp,1'b1);
            end
            response_tmp=raw_presented[3216:2910];
            if(raw_presented[4]) begin
                packet_tmp=ap_packet(raw_presented,4);
                if(!dense_valid_q||returned_pending_q[2]||
                    response_tmp[1:0]!=0||response_tmp[2]!=source_bank[0]||
                    response_tmp[66:3]!=source_bank[64:1]||
                    response_tmp[130:67]!=source_bank[128:65]||
                    response_tmp[274:259]!=16'hffff||
                    response_tmp[306:275]!=dense_q[384:353])
                    choose_W(8'd5,4'd5,4'd0,4'd2,packet_tmp,1'b1);
                for(w_k=0;w_k<16;w_k=w_k+1)
                    if(response_tmp[131+w_k*8+:8]>8'd127)
                        choose_W(8'd5,4'd5,4'd0,4'd2,packet_tmp,1'b1);
                if(ap_stage_q!=3)
                    choose_W(8'd3,4'd5,4'd0,4'd2,packet_tmp,1'b1);
            end
            input_tmp=raw_presented[3378:3217];
            if(raw_presented[5]) begin
                packet_tmp=ap_packet(raw_presented,5);
                if(mean_inputs_q>=9'd288||input_tmp[1:0]!=0||
                    input_tmp[2]!=(mean_index_now==6'd0)||
                    input_tmp[3]!=(mean_index_now==6'd35)||
                    input_tmp[9:4]!=mean_index_now||input_tmp[117:106]!=12'hfff||
                    input_tmp[129:118]!=0||input_tmp[161:130]!=mean_base+{29'd0,mean_group_now})
                    choose_W(8'd5,4'd6,4'd0,4'd3,packet_tmp,1'b1);
                for(w_k=0;w_k<12;w_k=w_k+1)
                    if(input_tmp[10+w_k*8+:8]>8'd127)
                        choose_W(8'd5,4'd6,4'd0,4'd3,packet_tmp,1'b1);
                if(ap_stage_q!=3)
                    choose_W(8'd3,4'd6,4'd0,4'd3,packet_tmp,1'b1);
            end
            output_tmp=raw_presented[3538:3379];
            if(raw_presented[6]) begin
                packet_tmp=ap_packet(raw_presented,6);
                if(!mean_valid_q||scatter_valid_q||mean_outputs_q>=4'd8||
                    output_tmp[1:0]!=0||output_tmp[109:98]!=12'hfff||
                    output_tmp[121:110]!=0||output_tmp[153:122]!=mean_q[194:163]||
                    output_tmp[159:154]!=6'd36)
                    choose_W(8'd5,4'd7,4'd0,4'd3,packet_tmp,1'b1);
                for(w_k=0;w_k<12;w_k=w_k+1)
                    if(output_tmp[2+w_k*8+:8]>8'd127)
                        choose_W(8'd5,4'd7,4'd0,4'd3,packet_tmp,1'b1);
            end
            store_tmp=raw_presented[5468:3539];
            if(raw_presented[7]) begin
                packet_tmp=ap_packet(raw_presented,7);
                w_channeln=12*store_tmp[1891:1889]+{28'd0,store_tmp[1895:1892]};
                if(!scatter_valid_q||scatter_lane_q>=12||stores_q>=7'd96||
                    store_tmp!=expected_store(begin_q,mean_q,scatter_q,scatter_lane_q)||
                    w_channeln>=96||written_q[w_channeln])
                    choose_W(8'd6,4'd8,4'd0,4'd3,packet_tmp,1'b1);
                if(ap_stage_q!=5)
                    choose_W(8'd3,4'd8,4'd0,4'd3,packet_tmp,1'b1);
            end
        end
        if(raw_presented[8]) begin
            packet_tmp=ap_packet(raw_presented,8);
            if(!owner_q||pub_q_valid||
                raw_presented[7453:5469]!=expected_publication(begin_q))
                choose_W(8'd7,4'd9,4'd0,4'd4,packet_tmp,1'b1);
            if(!ap_scope_q||stores_q!=7'd96||written_q!=96'hffffffffffffffffffffffff)
                choose_W(8'd3,4'd9,4'd0,4'd4,packet_tmp,1'b1);
        end
        if(raw_presented[9]) begin
            packet_tmp=ap_packet(raw_presented,9);
            if(!owner_q||result_q_valid||raw_presented[9739:7454]!=expected_result(begin_q))
                choose_W(8'd8,4'd10,4'd0,4'd4,packet_tmp,1'b1);
            if(!ap_scope_q||!pub_q_valid||!done_q||!released_q)
                choose_W(8'd3,4'd10,4'd0,4'd4,packet_tmp,1'b1);
        end
        for(w_j=0;w_j<6;w_j=w_j+1) begin
            rob=ref_observations[w_j*734+:734]; rt=rob[366:2];
            packet_tmp=2624'd0; packet_tmp[364:0]=rt;
            if(held_ref_q[w_j]&&(!rob[0]||rt!=held_ref_packet_q[w_j])) begin
                choose_W(8'd4,rob[0]?4'd14:4'd13,index4(w_j+1),4'd0,packet_tmp,rob[0]);
            end
            if(rob[0]) begin
                if(!owner_q)
                    choose_W(8'd2,4'd14,index4(w_j+1),4'd0,packet_tmp,1'b1);
                case(w_j)
                    0:if(rt!=token(begin_q,3'd0,9'd0)||source_borrowed_q||refs_valid_q[0]||ap_scope_q)
                        choose_W(8'd5,4'd14,4'd1,4'd0,packet_tmp,1'b1);
                    1:if(rt!=token(begin_q,3'd0,9'd0)||!refs_valid_q[0]||
                        returned_pending_q[0]||!handed_q)
                        choose_W(8'd5,4'd14,4'd2,4'd0,packet_tmp,1'b1);
                    2:begin
                        if(!head_bound_q||head_phase_q!=H_SEAL)
                            choose_W(8'd9,4'd14,4'd3,4'd0,packet_tmp,1'b1);
                        if(classifier_issues_q>=classifier_total||
                            rt!=token(begin_q,3'd5,classifier_issues_q[8:0]))
                            choose_W(8'd5,4'd14,4'd3,4'd0,packet_tmp,1'b1);
                    end
                    3:if(!head_bound_q||class_return_slot<0||
                        classifier_returns_q>=classifier_issues_q||
                        rt!=token(begin_q,3'd5,classifier_returns_q[8:0])||
                        (class_return_slot>=0&&returned_pending_q[class_return_slot]))
                        choose_W(8'd5,4'd14,4'd4,4'd0,packet_tmp,1'b1);
                    4:begin
                        if(!head_bound_q||head_phase_q!=H_BACKEND)
                            choose_W(8'd9,4'd14,4'd5,4'd0,packet_tmp,1'b1);
                        if(backend_issues_q>=backend_total||
                            rt!=token(begin_q,3'd6,backend_issues_q[8:0]))
                            choose_W(8'd5,4'd14,4'd5,4'd0,packet_tmp,1'b1);
                    end
                    5:if(!head_bound_q||backend_return_slot<0||
                        backend_returns_q>=backend_issues_q||
                        rt!=token(begin_q,3'd6,backend_returns_q[8:0])||
                        (backend_return_slot>=0&&returned_pending_q[backend_return_slot]))
                        choose_W(8'd5,4'd14,4'd6,4'd0,packet_tmp,1'b1);
                endcase
            end
        end
        if(head_bind_valid) begin
            packet_tmp=2624'd0; packet_tmp[2500:0]=head_bind_record;
            if(!owner_q||!handed_q||head_bound_q||
                !head_binding_shape(head_bind_record,begin_q))
                choose_W(8'd9,4'd15,4'd7,4'd0,packet_tmp,1'b1);
        end
        if(held_bind_q&&(!head_bind_valid||head_bind_record!=held_bind_packet_q)) begin
            packet_tmp=2624'd0; packet_tmp[2500:0]=head_bind_record;
            choose_W(8'd4,head_bind_valid?4'd15:4'd13,4'd7,4'd0,packet_tmp,head_bind_valid);
        end
        if(head_observation[0]) begin
            packet_tmp=2624'd0; packet_tmp[747:0]=head_observation[749:2];
            if(!owner_q||!head_bound_q||head_phase_q==H_CLOSED||
                !head_event_shape(head_observation[749:2],head_q,head_phase_q))
                choose_W(8'd9,4'd15,4'd8,4'd0,packet_tmp,1'b1);
        end
        if(held_head_q&&(!head_observation[0]||
            head_observation[749:2]!=held_head_packet_q)) begin
            packet_tmp=2624'd0; packet_tmp[747:0]=head_observation[749:2];
            choose_W(8'd4,head_observation[0]?4'd15:4'd13,
                4'd8,4'd0,packet_tmp,head_observation[0]);
        end
        if(retire_valid) begin
            packet_tmp=2624'd0; packet_tmp[2279:0]=retire_begin;
            if(!owner_q||retire_begin!=begin_q||phase_q==RETIRE_WAIT||
                phase_q==CHECK_FINAL)
                choose_W(8'd10,4'd0,4'd9,4'd0,packet_tmp,1'b1);
        end
        if(held_retire_q&&(!retire_valid||retire_begin!=held_retire_packet_q)) begin
            packet_tmp=2624'd0; packet_tmp[2279:0]=retire_begin;
            choose_W(8'd4,retire_valid?4'd0:4'd13,4'd9,4'd0,packet_tmp,retire_valid);
        end
    end

    integer old_i,old_j;
    reg old_store_byte_write;
    reg [63:0] old_write_events;
    reg [63:0] old_source_units,old_destination_units;
    reg old_owned_binding;
    reg [13:0] expected_address;
    always @* begin
        old_bad=1'b0;
        old_ap=old_q[9311:0];
        old_raw_native=old_ap[4891:2268];
        old_actual_native=old_ap[9311:4892];
        old_head=old_q[15215:13716];
        old_ro=734'd0; old_ref_expected=1'b0; old_ref_actual=1'b0;
        old_ref_effects=6'd0; old_ref_expected_effects=6'd0;
        old_store_byte_write=1'b0; old_write_events=64'd0;
        old_source_units=64'd0; old_destination_units=64'd0;
        source_a_mask=64'd0; source_b_mask=64'd0;
        expected_address=14'd0;
        old_owned_binding=old_ap[1]||old_begin_valid_q;
        for(old_i=0;old_i<32;old_i=old_i+1) begin
            old_source_units[old_begin_q[1702]*32+old_i]=1'b1;
            old_destination_units[old_begin_q[1927]*32+old_i]=1'b1;
        end
        for(old_i=0;old_i<8;old_i=old_i+1) begin
            source_a_mask[old_begin_q[1702]*32+old_i*4]=1'b1;
            source_b_mask[old_begin_q[1702]*32+old_i*4+1]=1'b1;
        end
        if(old_valid_q) begin
            if(old_owner_q&&!old_ap[0]) old_bad=1'b1;
            if(old_ap[0]) begin
                if(old_ap[188]!=old_q[15216]) old_bad=1'b1;
                if(old_ap[198:189]!=old_raw_fire_q) old_bad=1'b1;
                if(old_ap[208:199]!=(old_ap[188]?old_ap[198:189]:10'd0))
                    old_bad=1'b1;
                if((old_scope_q||old_begin_valid_q)&&
                    (old_ap[208:199]&~old_allowed_q)!=0) old_bad=1'b1;
                if(old_ap[208:207]!=old_sink_acks_q) old_bad=1'b1;
                if(old_scope_q) begin
                    if(!old_ap[1]||old_ap[65:2]!=old_begin_q[2279:2216]||
                        old_ap[129:66]!=old_begin_q[1573:1510]||
                        old_ap[161:130]!=old_begin_q[37:6]||
                        old_ap[165:162]!=old_ap_stage_q)
                        old_bad=1'b1;
                end else if(old_ap[1]) old_bad=1'b1;
                if(old_owned_binding) begin
                    if(!old_owner_q ||
                        old_ap[2140+old_begin_q[1702]*64+:64]!=old_begin_q[1766:1703]||
                        old_ap[2140+old_begin_q[1927]*64+:64]!=old_begin_q[1991:1928]||
                        !old_actual_native[2624+old_begin_q[1702]]||
                        !old_actual_native[2624+old_begin_q[1927]]||
                        old_actual_native[2626+old_begin_q[1702]]||
                        !old_actual_native[2626+old_begin_q[1927]])
                        old_bad=1'b1;
                end
                // Generic native equations also apply to legitimate unowned
                // shared-hub traffic. CE0 row/data are never compared.
                for(old_i=0;old_i<64;old_i=old_i+1) begin
                    if(old_raw_native[64+old_i] !=
                        (old_raw_native[old_i]&&old_actual_native[2626+old_i/32]))
                        old_bad=1'b1;
                    if(old_raw_native[old_i]&&!old_actual_native[2624+old_i/32])
                        old_bad=1'b1;
                    if(old_raw_native[128+old_i]&&
                        (!old_actual_native[2624+old_i/32]||
                        old_actual_native[2626+old_i/32])) old_bad=1'b1;
                    if(old_actual_native[old_i] !=
                        (old_q[15216]&&old_raw_native[old_i])) old_bad=1'b1;
                    if(old_actual_native[128+old_i] !=
                        (old_q[15216]&&old_raw_native[128+old_i])) old_bad=1'b1;
                    if(old_actual_native[64+old_i] !=
                        (old_actual_native[old_i]&&old_actual_native[2626+old_i/32]))
                        old_bad=1'b1;
                    if(!old_raw_native[64+old_i]&&
                        old_raw_native[1472+old_i*2+:2]!=2'd0) old_bad=1'b1;
                    if(old_actual_native[1472+old_i*2+:2] !=
                        (old_actual_native[64+old_i]?
                        old_raw_native[1472+old_i*2+:2]:2'd0)) old_bad=1'b1;
                    if(old_actual_native[old_i]) begin
                        expected_address={old_raw_native[192+old_i*10+:10],
                            2'b00,old_actual_native[1472+old_i*2+:2]};
                        if(old_actual_native[192+old_i*10+:10]!=
                            old_raw_native[192+old_i*10+:10]||
                            old_actual_native[2628+old_i*14+:14]!=expected_address||
                            old_actual_native[1600+old_i*16+:16]!=
                            old_raw_native[1600+old_i*16+:16]) old_bad=1'b1;
                    end
                    if(old_actual_native[128+old_i]) begin
                        expected_address={old_raw_native[832+old_i*10+:10],4'd0};
                        if(old_actual_native[832+old_i*10+:10]!=
                            old_raw_native[832+old_i*10+:10]||
                            old_actual_native[3524+old_i*14+:14]!=expected_address)
                            old_bad=1'b1;
                    end
                    old_write_events[old_i]=old_actual_native[64+old_i]&&
                        (|old_actual_native[1472+old_i*2+:2]);
                end
                // Conditional native request audit uses ONLY owned AP samples.
                // The producer's full exclusive physical/source proof is OPEN.
                if(old_scope_q) begin
                    if((old_raw_native[63:0]&old_source_units)!=
                        (old_raw_fire_q[3]?source_a_mask:64'd0)||
                        (old_raw_native[191:128]&old_source_units)!=
                        (old_raw_fire_q[3]?source_b_mask:64'd0))
                        old_bad=1'b1;
                    for(old_i=0;old_i<64;old_i=old_i+1) begin
                        if(source_a_mask[old_i]&&old_raw_fire_q[3]&&
                            old_raw_native[192+old_i*10+:10]!=old_dense_req_q[142:133])
                            old_bad=1'b1;
                        if(source_b_mask[old_i]&&old_raw_fire_q[3]&&
                            old_raw_native[832+old_i*10+:10]!=old_dense_req_q[152:143])
                            old_bad=1'b1;
                    end
                    if(old_ap[209]!=old_store_valid_q||
                        (old_store_valid_q&&old_ap[2139:210]!=old_store_q))
                        old_bad=1'b1;
                    if(old_store_valid_q) begin
                        for(old_i=0;old_i<64;old_i=old_i+1) begin
                            if(old_raw_native[64+old_i]!=
                                (old_raw_fire_q[7]&&old_i=={26'd0,old_store_q[1901:1896]}))
                                old_bad=1'b1;
                            if(old_raw_fire_q[7]&&old_i=={26'd0,old_store_q[1901:1896]}) begin
                                if(!old_raw_native[old_i]||old_raw_native[128+old_i]||
                                    old_raw_native[192+old_i*10+:10]!=old_store_q[1911:1902]||
                                    old_raw_native[1472+old_i*2+:2]!=old_store_q[1929:1928]||
                                    old_raw_native[1600+old_i*16+:16]!=old_store_q[1927:1912])
                                    old_bad=1'b1;
                            end
                        end
                        old_store_byte_write=old_write_events[old_store_q[1901:1896]];
                        if(old_store_byte_write!=old_ap[206]) old_bad=1'b1;
                        if((old_write_events&~(64'b1<<old_store_q[1901:1896]))!=0)
                            old_bad=1'b1;
                    end else if(old_raw_native[127:64]!=0||old_write_events!=0)
                        old_bad=1'b1;
                    if((old_raw_native[191:128]&old_destination_units)!=0)
                        old_bad=1'b1;
                end
            end
            for(old_j=0;old_j<6;old_j=old_j+1) begin
                old_ro=old_q[9312+old_j*734+:734];
                old_ref_expected=old_ro[0]&&old_ro[1];
                old_ref_actual=old_ro[367]&&old_ro[368];
                old_ref_effects[old_j]=old_ref_actual;
                old_ref_expected_effects[old_j]=old_ref_expected;
                if(old_ref_actual!=(old_q[15216]&&old_ref_expected))
                    old_bad=1'b1;
                if(old_ref_actual&&(!old_ref_allowed_q[old_j]||
                    old_ro[733:369]!=old_ro[366:2])) old_bad=1'b1;
            end
            if((old_head[750]&&old_head[751]) !=
                (old_q[15216]&&old_head[0]&&old_head[1])) old_bad=1'b1;
            if(old_head[750]&&old_head[751] &&
                (!old_head_allowed_q||old_head[1499:752]!=old_head[749:2]))
                old_bad=1'b1;
        end
    end

    integer seq_i;
    reg diag_stage_available;
    reg [3:0] diag_stage_value;
    reg [28:0] diag_header_value;
    reg [2623:0] diag_packet_value;
    reg [15216:0] diag_previous_value;
    reg [2279:0] diag_owner_value;
    always @* begin
        diag_stage_available=old_valid_q&&old_q[0]&&old_q[165:162]<=4'd9&&
            (old_q[1]||old_begin_valid_q);
        diag_stage_value=diag_stage_available?old_q[165:162]:4'd0;
        diag_header_value=29'd0;
        diag_header_value[16:13]=diag_stage_value;
        diag_header_value[17]=diag_stage_available;
        diag_header_value[23]=owner_q;
        diag_header_value[24]=old_valid_q;
        diag_previous_value=old_valid_q?old_q:15217'd0;
        diag_owner_value=owner_q?begin_q:2280'd0;
        diag_packet_value=2624'd0;
        if(local_W) begin
            diag_header_value[1:0]=2'd0;
            diag_header_value[4:2]=3'd0;
            diag_header_value[12:5]=w_code;
            diag_header_value[21:18]=w_packet_kind;
            diag_header_value[22]=w_available;
            diag_header_value[28:25]=w_route;
            diag_packet_value=w_available?w_packet:2624'd0;
        end else if(local_O) begin
            diag_header_value[1:0]=2'd1;
            diag_header_value[4:2]=3'd0;
            diag_header_value[12:5]=8'd12;
            diag_header_value[21:18]=4'd12;
            diag_header_value[22]=1'b0;
            diag_header_value[24]=1'b1;
        end else begin
            diag_header_value[1:0]=2'd2;
            diag_header_value[4:2]=3'd4;
            diag_header_value[12:5]=8'd0;
            diag_header_value[21:18]=4'd13;
            diag_header_value[22]=1'b0;
        end
    end

    always @(posedge clk) begin
        if(!ledger_cold_reset_n) begin
            // Cold loss clears validity/control only; stale payload arrays are
            // deliberately not zeroized. Local serial1 is NOT persistent proof.
            owner_q<=1'b0; F_q<=1'b0; history_q<=1'b1; exhausted_q<=1'b0;
            serial_q<=64'd1; phase_q<=EMPTY; ap_stage_q<=4'd0;
            head_phase_q<=H_UNBOUND; quarantine_q<=2'b11;
            ap_scope_q<=1'b0; source_borrowed_q<=1'b0; bind_done_q<=1'b0; start_done_q<=1'b0;
            done_q<=1'b0; released_q<=1'b0; ctl_pending_q<=1'b0; ctl_op_q<=2'd0;
            pub_q_valid<=1'b0; result_q_valid<=1'b0; handed_q<=1'b0;
            retire_reply_q_valid<=1'b0; head_bound_q<=1'b0;
            requests_q<=9'd0; responses_q<=9'd0; mean_inputs_q<=9'd0;
            mean_outputs_q<=4'd0; stores_q<=7'd0; written_q<=96'd0;
            classifier_issues_q<=10'd0; classifier_returns_q<=10'd0;
            backend_issues_q<=10'd0; backend_returns_q<=10'd0;
            dense_valid_q<=1'b0; mean_valid_q<=1'b0; scatter_valid_q<=1'b0;
            scatter_lane_q<=4'd0; refs_valid_q<=12'd0; returned_pending_q<=12'd0;
            held_ap_q<=10'd0; held_ref_q<=6'd0; held_head_q<=1'b0;
            held_bind_q<=1'b0; held_reserve_q<=1'b0; held_retire_q<=1'b0;
            old_valid_q<=1'b0; old_owner_q<=1'b0; old_scope_q<=1'b0;
            old_checked_q<=1'b0; old_begin_valid_q<=1'b0; old_store_valid_q<=1'b0;
            fence_q<=1'b0;
            diagnostic_valid<=1'b0; diagnostic_header<=29'd0;
            diagnostic_packet<=2624'd0; diagnostic_previous<=15217'd0;
            diagnostic_owner_begin<=2280'd0;
        end else if(!rst_n) begin
            if(owner_q||held_reserve_q||held_retire_q||held_bind_q||held_head_q||
                (|held_ap_q)||(|held_ref_q)||returned_pending_q!=0||
                (old_valid_q&&(old_owner_q||old_bad))) begin
                F_q<=1'b1;
                if(owner_q) quarantine_q<=(2'b1<<source_bank[0])|
                    (2'b1<<destination_bank[0]);
                // All owner payloads, phases, refs and pending OLD evidence stay.
                // Reset is not a successful OLD check or reclamation certificate.
            end else begin
                phase_q<=EMPTY; ap_stage_q<=4'd0; head_phase_q<=H_UNBOUND;
                ctl_pending_q<=1'b0; old_valid_q<=1'b0; old_checked_q<=1'b0;
                held_ap_q<=10'd0; held_ref_q<=6'd0; held_reserve_q<=1'b0;
                held_retire_q<=1'b0; held_bind_q<=1'b0; held_head_q<=1'b0;
                // Terminal F/history/serial are not cleared by a warm reset.
            end
        end else begin
            // Capture literal current observations BEFORE deciding to quarantine.
            // No current actual effect feeds current W/O or kill_request.
            if(!F_q) begin
                old_q<={final_qualification,head_observation,ref_observations,ap_sample_now};
                old_valid_q<=1'b1;
                // A CHECK_FINAL idle observation is generic, not a new owned
                // reference. Late owned effects still acquire a future check.
                old_owner_q<=owner_q&&(phase_q!=CHECK_FINAL||any_new_owned_obligation);
                old_begin_q<=begin_q;
                old_scope_q<=ap_scope_q;
                old_raw_fire_q<=ap_raw_fire;
                old_allowed_q<=allowed_now;
                old_ref_allowed_q<=ref_ready_now;
                old_head_allowed_q<=head_ready_now;
                old_sink_acks_q<={result_ack,pub_ack};
                old_ap_stage_q<=ap_stage_q;
                old_begin_valid_q<=qualification&&owner_q&&ap_raw_fire[0]&&allowed_now[0]&&
                    raw_presented[2299:20]==begin_q&&ap_actual[0];
                old_store_valid_q<=ap_scope_q&&raw_presented[7]&&scatter_valid_q&&
                    scatter_lane_q<12&&raw_presented[5468:3539]==
                    expected_store(begin_q,mean_q,scatter_q,scatter_lane_q);
                old_store_q<=raw_presented[5468:3539];
                old_dense_req_q<=raw_presented[2909:2704];
                old_checked_q<=healthy_old;
            end
            if(!F_q&&(local_W||local_O||guard_failed||guard_kill)) begin
                F_q<=1'b1;
                if(owner_q) quarantine_q<=(2'b1<<source_bank[0])|
                    (2'b1<<destination_bank[0]);
                if(!diagnostic_valid) begin
                    diagnostic_valid<=1'b1;
                    diagnostic_header<=diag_header_value;
                    diagnostic_packet<=diag_packet_value;
                    diagnostic_previous<=diag_previous_value;
                    diagnostic_owner_begin<=diag_owner_value;
                end
                // There is no cleanup, ACK-clear, retry or quorum shortcut.
            end else if(qualification) begin
                // Healthy OLD checks free returned slots only AFTER this edge.
                // These nonblocking updates cannot credit a current new issue.
                if(healthy_old) begin
                    refs_valid_q<=refs_valid_q&~returned_pending_q;
                    returned_pending_q<=12'd0;
                    if(returned_pending_q[2]) dense_valid_q<=1'b0;
                    if(returned_pending_q[3]) begin
                        mean_valid_q<=1'b0; scatter_valid_q<=1'b0;
                    end
                end
                for(seq_i=0;seq_i<10;seq_i=seq_i+1) begin
                    if(observable_now[seq_i]&&raw_presented[seq_i]&&
                        !held_ap_q[seq_i]) begin
                        held_ap_q[seq_i]<=1'b1;
                        held_ap_packet_q[seq_i]<=ap_packet(raw_presented,seq_i);
                    end
                    if(ap_actual[seq_i]&&allowed_now[seq_i]&&ap_raw_fire[seq_i])
                        held_ap_q[seq_i]<=1'b0;
                end
                for(seq_i=0;seq_i<6;seq_i=seq_i+1) begin
                    if(ref_observations[seq_i*734]&&!held_ref_q[seq_i]) begin
                        held_ref_q[seq_i]<=1'b1;
                        held_ref_packet_q[seq_i]<=ref_observations[seq_i*734+2+:365];
                    end
                    if(ref_take[seq_i])
                        held_ref_q[seq_i]<=1'b0;
                end
                if(reserve_valid&&!held_reserve_q) begin
                    held_reserve_q<=1'b1; held_reserve_packet_q<=reserve_begin;
                end
                if(head_bind_valid&&!held_bind_q) begin
                    held_bind_q<=1'b1; held_bind_packet_q<=head_bind_record;
                end
                if(head_observation[0]&&!held_head_q) begin
                    held_head_q<=1'b1; held_head_packet_q<=head_observation[749:2];
                end
                if(retire_valid&&!held_retire_q) begin
                    held_retire_q<=1'b1; held_retire_packet_q<=retire_begin;
                end
                if(reserve_ack) begin
                    begin_q<=reserve_begin; owner_q<=1'b1; phase_q<=RESERVED;
                    held_reserve_q<=1'b0;
                    if(serial_q==64'hffffffffffffffff) exhausted_q<=1'b1;
                    else serial_q<=serial_q+64'd1;
                    ap_scope_q<=1'b0; ap_stage_q<=4'd0;
                    source_borrowed_q<=1'b0; bind_done_q<=1'b0; start_done_q<=1'b0; done_q<=1'b0;
                    released_q<=1'b0; ctl_pending_q<=1'b0;
                    pub_q_valid<=1'b0; result_q_valid<=1'b0; handed_q<=1'b0;
                    retire_reply_q_valid<=1'b0; head_bound_q<=1'b0;
                    head_phase_q<=H_UNBOUND;
                    requests_q<=9'd0; responses_q<=9'd0; mean_inputs_q<=9'd0;
                    mean_outputs_q<=4'd0; stores_q<=7'd0; written_q<=96'd0;
                    classifier_issues_q<=10'd0; classifier_returns_q<=10'd0;
                    backend_issues_q<=10'd0; backend_returns_q<=10'd0;
                    dense_valid_q<=1'b0; mean_valid_q<=1'b0; scatter_valid_q<=1'b0;
                    scatter_lane_q<=4'd0; refs_valid_q<=12'd0;
                    returned_pending_q<=12'd0; fence_q<=1'b0; old_checked_q<=1'b0;
                end
                if(owner_q&&!refs_valid_q[11]) begin
                    refs_valid_q[11]<=1'b1;
                    refs_q[11]<=token(begin_q,3'd7,9'd0);
                end
                if(ref_take[0]) begin
                    refs_valid_q[0]<=1'b1; refs_q[0]<=ro0[733:369]; source_borrowed_q<=1'b1;
                end
                if(ref_take[1]) returned_pending_q[0]<=1'b1;
                if(ref_take[2]) begin
                    refs_valid_q[class_issue_slot]<=1'b1;
                    refs_q[class_issue_slot]<=ro2[733:369];
                    classifier_issues_q<=classifier_issues_q+10'd1;
                end
                if(ref_take[3]) begin
                    returned_pending_q[class_return_slot]<=1'b1;
                    classifier_returns_q<=classifier_returns_q+10'd1;
                end
                if(ref_take[4]) begin
                    refs_valid_q[backend_issue_slot]<=1'b1;
                    refs_q[backend_issue_slot]<=ro4[733:369];
                    backend_issues_q<=backend_issues_q+10'd1;
                end
                if(ref_take[5]) begin
                    returned_pending_q[backend_return_slot]<=1'b1;
                    backend_returns_q<=backend_returns_q+10'd1;
                end
                if(ap_actual[0]&&allowed_now[0]&&ap_raw_fire[0]) begin
                    ap_scope_q<=1'b1; phase_q<=ACTIVE; ap_stage_q<=4'd1;
                end
                if(ap_actual[1]&&allowed_now[1]&&ap_raw_fire[1]) begin
                    ctl_pending_q<=1'b1; ctl_op_q<=raw_presented[2301:2300];
                end
                if(ap_actual[2]&&allowed_now[2]&&ap_raw_fire[2]) begin
                    case(raw_presented[2540:2539])
                        2'd0:begin
                            bind_done_q<=1'b1; ctl_pending_q<=1'b0; ap_stage_q<=4'd2;
                            refs_valid_q[1]<=1'b1; refs_q[1]<=token(begin_q,3'd1,9'd0);
                        end
                        2'd1:begin
                            start_done_q<=1'b1; ctl_pending_q<=1'b0; ap_stage_q<=4'd3;
                        end
                        2'd2:begin done_q<=1'b1; ap_stage_q<=4'd8; end
                        2'd3:begin
                            released_q<=1'b1; ctl_pending_q<=1'b0; ap_stage_q<=4'd9;
                            returned_pending_q[1]<=1'b1;
                        end
                    endcase
                end
                if(ap_actual[3]&&allowed_now[3]&&ap_raw_fire[3]) begin
                    dense_valid_q<=1'b1;
                    dense_q<={raw_presented[2909:2704],dense_part(requests_q),
                        dense_pixel(requests_q),dense_group(requests_q),requests_q,
                        owner_transaction,owner_invocation,owner_registry};
                    refs_valid_q[2]<=1'b1; refs_q[2]<=token(begin_q,3'd2,requests_q);
                    requests_q<=requests_q+9'd1;
                end
                if(ap_actual[4]&&allowed_now[4]&&ap_raw_fire[4]) begin
                    responses_q<=responses_q+9'd1;
                    returned_pending_q[2]<=1'b1;
                end
                if(ap_actual[5]&&allowed_now[5]&&ap_raw_fire[5]) begin
                    if(!mean_valid_q) begin
                        mean_valid_q<=1'b1;
                        mean_q<={6'd1,12'hfff,2'd0,raw_presented[3378:3347],
                            mean_group_now,owner_transaction,owner_invocation,owner_registry};
                        refs_valid_q[3]<=1'b1;
                        refs_q[3]<=token(begin_q,3'd3,{6'd0,mean_group_now});
                    end else mean_q[214:209]<=mean_q[214:209]+6'd1;
                    mean_inputs_q<=mean_inputs_q+9'd1;
                    if(mean_index_now==6'd35) ap_stage_q<=4'd4;
                end
                if(ap_actual[6]&&allowed_now[6]&&ap_raw_fire[6]) begin
                    scatter_valid_q<=1'b1; scatter_q<=raw_presented[3538:3379];
                    scatter_lane_q<=4'd0; mean_outputs_q<=mean_outputs_q+4'd1;
                    ap_stage_q<=4'd5;
                end
                if(ap_actual[7]&&allowed_now[7]&&ap_raw_fire[7]) begin
                    written_q[12*mean_q[162:160]+scatter_lane_q]<=1'b1;
                    stores_q<=stores_q+7'd1; scatter_lane_q<=scatter_lane_q+4'd1;
                    if(scatter_lane_q==11) begin
                        returned_pending_q[3]<=1'b1;
                        if(mean_q[162:160]==7) ap_stage_q<=4'd6;
                        else ap_stage_q<=4'd3;
                    end
                end
                if(pub_ack&&ap_raw_fire[8]) begin
                    publication_q<=raw_presented[7453:5469]; pub_q_valid<=1'b1;
                    refs_valid_q[4]<=1'b1; refs_q[4]<=token(begin_q,3'd4,9'd0);
                    phase_q<=PUBLISHED; ap_stage_q<=4'd7;
                end
                if(result_ack&&ap_raw_fire[9]) begin
                    result_q<=raw_presented[9739:7454]; result_q_valid<=1'b1;
                    phase_q<=RESULT_PENDING; ap_scope_q<=1'b0; ap_stage_q<=4'd0;
                end
                if(caller_ack) begin handed_q<=1'b1; phase_q<=HANDED_OFF; end
                if(bind_ack) begin
                    head_q<=head_bind_record; head_bound_q<=1'b1;
                    head_phase_q<=H_SEAL; held_bind_q<=1'b0;
                end
                if(head_take) begin
                    head_phase_q<=head_phase_q+3'd1; held_head_q<=1'b0;
                end
                if(retire_ack) begin
                    phase_q<=RETIRE_WAIT; held_retire_q<=1'b0;
                    retire_reply_q<={begin_q,2'd0,2'd0};
                    retire_reply_q_valid<=1'b1;
                end
                if(retire_reply_ack) begin
                    retire_reply_q_valid<=1'b0; phase_q<=CHECK_FINAL; fence_q<=1'b1;
                end
                // E_Q+1 or later: an actual current effect can only defer clear
                // and be captured for a future OLD check. It never changes W/O.
                if(phase_q==CHECK_FINAL&&fence_q&&healthy_old&&
                    !any_new_owned_obligation&&held_ap_q==0&&held_ref_q==0&&
                    !held_head_q&&!held_bind_q&&!held_retire_q&&
                    (refs_valid_q&12'h7ef)==0&&returned_pending_q==0) begin
                    owner_q<=1'b0; phase_q<=EMPTY; fence_q<=1'b0;
                    refs_valid_q[4]<=1'b0; refs_valid_q[11]<=1'b0;
                    pub_q_valid<=1'b0; result_q_valid<=1'b0; handed_q<=1'b0;
                    head_bound_q<=1'b0; head_phase_q<=H_UNBOUND;
                    ap_scope_q<=1'b0; old_owner_q<=1'b0;
                    // No allocator release, bank/gen clear or token reuse output.
                end
            end
        end
    end
endmodule
