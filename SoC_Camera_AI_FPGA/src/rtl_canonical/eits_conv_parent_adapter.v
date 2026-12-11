// M1B173 full512 two-call reference mapping trial SHA256:
// 578fbd65a73ed032b279f54b17ea5d542f7e633cd185a3244312588ce72ca506
// M1B172 dual full-proof mapping trial SHA256:
// 1e4519e64b57e866b66ca02b64f79f55c37c8c2b2f3e664aa62ac18e7e071277
// C3 M1B162 metadata publication/native PLAN parent; always F/K guarded.
// Frozen M1B162 chapter SHA256 (exact leading LF, before M1S4):
// c698715a40c97524cd0a569017b9c0464b55b978357bb7f31373ef4f78c9b8f5
// Frozen M1B165 cause-specific diagnostic amendment SHA256 (before M1S5):
// 13f5a40b07fa66c55e3f2acd70c6c0e48d6ea5648b67ecf6063c686db4049007
// M1B167 registered registry lifetime SHA256:
// afb4de2089e3aff289fb9d5787479f718998e12911b48af1f37b2a703edf6d15
// Exactly one PROOF2549 and 75 control bits; no COMMAND/payload snapshot,
// child, RAM, numerical stage, per-pixel ring or speculative PLAN advance.
// Parent COMMAND immutability, finite/package/full-command verification,
// physical publication and retirement flags are trusted upstream promises.
// Private valids/registry/candidates/causes never use current global K.
// First K freezes all semantic state; own first cause may set sticky at F0.
// Common reset clears control only, after external DMA/CDC quarantine.
// Static source is not functional, routed, service or whole-chip signoff.
module eits_conv_parent_adapter (
    input wire clk,
    input wire rst_n,
    input wire guard_failed,
    input wire guard_kill,
    input wire setup_valid,
    input wire [3311:0] setup_command,
    input wire proof_valid,
    input wire [2548:0] proof_record,
    input wire conv_cmd_ready,
    input wire conv_candidate_cmd_ready,
    input wire [3311:0] conv_retained_command,
    input wire conv_plan_ready,
    input wire conv_candidate_plan_ready,
    input wire conv_done_valid,
    input wire conv_candidate_done_valid,
    input wire conv_done_ready,
    input wire [148:0] conv_done_record,
    input wire [135:0] parent_source_status,
    input wire [142:0] parent_weight_bind,
    input wire [532:0] parent_output_bind,
    input wire parent_weight_read_reserved,
    input wire parent_output_fill_reserved,
    input wire parent_numeric_registry_verified,
    input wire parent_numeric_quiescent,
    input wire parent_hub_empty_raw,
    input wire parent_weight_read_idle_raw,
    input wire release_valid,
    input wire [2586:0] release_record,
    output wire setup_ready,
    output wire candidate_setup_ready,
    output wire conv_cmd_valid,
    output wire [3311:0] conv_cmd_record,
    output wire conv_cmd_registry_valid,
    output wire conv_plan_valid,
    output wire [284:0] conv_plan_record,
    output wire conv_plan_certified,
    output wire release_ready,
    output wire candidate_release_ready,
    output wire retained_publication_valid,
    output wire command_accepted,
    output wire [2548:0] retained_proof,
    output wire [1:0] adapter_phase,
    output wire plan_exhausted,
    output wire [10:0] plan_index,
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
    output wire [11:0] obs_lane_error,
    output reg [3311:0] observed_command,
    output reg [2548:0] observed_proof,
    output reg [2586:0] observed_release,
    output reg [817:0] observed_parent_bindings,
    output reg [148:0] observed_done,
    output reg [4:0] observed_extension_available,
    output reg [511:0] observed_reference_bundle,
    output reg [6:0] observed_reference_available,
    output reg observed_reference_valid
);
    localparam [1:0] EMPTY=2'd0, ARMED=2'd1, ACTIVE=2'd2, RETENTION=2'd3;
    reg [2548:0] proof_q;
    reg [1:0] phase_q;
    reg [3:0] px_q;
    reg [2:0] py_q, k_q;
    reg [12:0] row_base_q, pixel_word_q, k_word_q;
    reg [10:0] index_q, limit_q;
    reg exhausted_q, sticky_q;

    function [511:0] canonical_reference;
        input [511:0] bundle;
        input [6:0] available;
        reg [31:0] unused_reference_reserved;
        begin
            unused_reference_reserved=bundle[511:480];
            canonical_reference={32'd0,
                available[6]?bundle[479:448]:32'd0,
                available[5]?bundle[447:352]:96'd0,
                available[4]?bundle[351:288]:64'd0,
                available[3]?bundle[287:224]:64'd0,
                available[2]?bundle[223:160]:64'd0,
                available[1]?bundle[159:96]:64'd0,
                available[0]?bundle[95:0]:96'd0};
        end
    endfunction
    function [3:0] channel_groups;
        input [15:0] channels;
        begin
            channel_groups=(channels<=16'd12)?4'd1:
                (channels<=16'd24)?4'd2:(channels<=16'd36)?4'd3:
                (channels<=16'd48)?4'd4:(channels<=16'd60)?4'd5:
                (channels<=16'd72)?4'd6:(channels<=16'd84)?4'd7:
                (channels<=16'd96)?4'd8:(channels<=16'd108)?4'd9:
                (channels<=16'd120)?4'd10:4'd11;
        end
    endfunction
    function [3:0] channel_group_index;
        input [15:0] base;
        begin
            case (base)
                16'd0: channel_group_index=4'd0;
                16'd12: channel_group_index=4'd1;
                16'd24: channel_group_index=4'd2;
                16'd36: channel_group_index=4'd3;
                16'd48: channel_group_index=4'd4;
                16'd60: channel_group_index=4'd5;
                16'd72: channel_group_index=4'd6;
                16'd84: channel_group_index=4'd7;
                16'd96: channel_group_index=4'd8;
                16'd108: channel_group_index=4'd9;
                16'd120: channel_group_index=4'd10;
                default: channel_group_index=4'd15;
            endcase
        end
    endfunction

    // Positive ARM also validates the complete intrinsic COMMAND admission.
    // With no proof, EMPTY still forwards literal bad commands to the child.
    function command_intrinsic_bad;
        input [3311:0] c;
        reg [334:0] d;
        reg [511:0] refs;
        reg [6:0] available, kb;
        reg [15:0] channels, base, h, w, y, x, th, tw, cin, tail, live;
        reg [8:0] pixels;
        reg [1:0] kind, fmt;
        reg [3:0] groups, group_index;
        reg [11:0] mask, expected_mask;
        reg [15:0] expected_tail;
        reg [31:0] plane, tile, inputs, rows, row_base, last_row, cin_round;
        reg [32:0] mac_end, rq_end, weight_end, source_end, drain_end;
        reg geometry_bad, profile_bad, numeric_bad, reference_bad, counts_bad;
        reg [31:0] unused_end_low;
        integer lane;
        reg [71:0] unused_descriptor_identity;
        begin
            d=c[2555:2221]; refs=c[607:96]; available=c[614:608];
            channels=d[87:72]; base=d[103:88]; h=d[119:104]; w=d[135:120];
            y=d[151:136]; x=d[167:152]; th=d[183:168]; tw=d[199:184];
            pixels=d[224:216]; fmt=d[226:225]; mask=d[238:227];
            cin=c[1739:1724]; kb=c[1746:1740]; tail=c[1762:1747];
            kind=c[1861:1860]; groups=channel_groups(channels);
            group_index=channel_group_index(base); live=channels-base;
            expected_mask=(live>=16'd12)?12'hfff:(12'hfff>>(16'd12-live));
            expected_tail=(cin[3:0]==4'd0)?16'hffff:
                (16'hffff>>(16'd16-{12'd0,cin[3:0]}));
            plane={16'd0,h}*{16'd0,w}; tile={16'd0,th}*{16'd0,tw};
            inputs={23'd0,pixels}*{25'd0,kb};
            rows={28'd0,groups}*{25'd0,kb};
            row_base={28'd0,group_index}*{25'd0,kb};
            last_row={22'd0,c[1723:1714]}+{25'd0,kb}-32'd1;
            cin_round={16'd0,cin}+32'd15;
            mac_end={1'b0,c[1930:1899]}+{24'd0,pixels}-33'd1;
            rq_end={1'b0,c[1962:1931]}+{24'd0,pixels}-33'd1;
            weight_end={1'b0,c[1994:1963]}+{1'b0,inputs}-33'd1;
            source_end=(kind==2'd0)
                ?({1'b0,c[2026:1995]}+{1'b0,inputs}-33'd1)
                :({1'b0,c[1893:1862]}+{24'd0,pixels}-33'd1);
            drain_end={1'b0,d[334:303]}+{24'd0,pixels}-33'd1;
            unused_end_low=mac_end[31:0]^rq_end[31:0]^weight_end[31:0]
                ^source_end[31:0]^drain_end[31:0];
            reference_bad=!c[615] || !(available==7'h57||available==7'h77)
                || refs!=canonical_reference(refs,available)
                || refs[159:96]!=c[63:0]
                || (available[5]&&refs[447:352]!=refs[95:0])
                || refs[479:448]!=c[2220:2189];
            geometry_bad=channels==16'd0||channels>16'd128
                || group_index==4'd15||base>=channels||mask!=expected_mask
                || h==16'd0||w==16'd0||plane==32'd0||plane>32'd61440
                || plane!={16'd0,d[215:200]}||y[15]||x[15]||y>=h||x>=w
                || th==16'd0||th>16'd8||tw==16'd0||tw>16'd16
                || tile==32'd0||tile>32'd128||tile!={23'd0,pixels}
                || ({1'b0,y}+{1'b0,th}>{1'b0,h})
                || ({1'b0,x}+{1'b0,tw}>{1'b0,w})
                || fmt>2'd1||c[2092:2091]>2'd1
                || c[2058:2027]!=d[270:239]||c[2090:2059]!=d[302:271];
            case (kind)
                2'd0: profile_bad=cin==16'd0||cin>16'd128
                    || {25'd0,kb}!=(cin_round>>4)||tail!=expected_tail
                    || c[1893:1862]!=32'd0||(|c[1897:1894]);
                2'd1: profile_bad=cin!=channels||kb!=7'd1||tail!=16'h01ff
                    || (|c[1898:1896])||c[2026:1995]!=32'd0;
                2'd2: profile_bad=(c[1896]
                    ?(cin!=16'd1||kb!=7'd1||tail!=16'h01ff)
                    :(cin!=16'd3||kb!=7'd2||tail!=16'h07ff))
                    || th!=16'd8||tw!=16'd16||pixels!=9'd128
                    || c[1894]||c[1895]||c[1897]||c[1898]
                    || c[2026:1995]!=32'd0;
                default: profile_bad=cin!=16'd128||kb!=7'd40||tail!=16'hffff
                    || th!=16'd1||tw!=(c[1897]?16'd8:16'd16)
                    || (|c[1896:1894])||c[1898]||c[2026:1995]!=32'd0;
            endcase
            numeric_bad=1'b0;
            for (lane=0;lane<12;lane=lane+1) begin
                if ((!mask[lane]&&c[2556+32*lane +:32]!=32'd0)
                    || ((fmt==2'd1||!mask[lane])
                        &&(c[2940+24*lane +:24]!=24'd0
                            || c[3228+6*lane +:6]!=6'd0||c[3300+lane]))
                    || ((fmt==2'd0&&mask[lane])&&c[3228+6*lane +:6]>6'd55))
                    numeric_bad=1'b1;
            end
            counts_bad=kb==7'd0||inputs==32'd0||inputs>32'd5120
                || rows>32'd512||rows!={22'd0,c[1713:1704]}
                || row_base!={22'd0,c[1723:1714]}
                || last_row>={22'd0,c[1713:1704]}
                || mac_end[32]||(fmt==2'd0&&rq_end[32])
                || weight_end[32]||source_end[32]||drain_end[32];
            command_intrinsic_bad=reference_bad||geometry_bad||profile_bad
                || numeric_bad||counts_bad;
            unused_descriptor_identity={d[71:0]};
        end
    endfunction

    // All full identities, hashes and literal reference/reserved bits compare.
    // Logical tensor leases are not replaced with physical bank leases.
    function proof_binding_bad;
        input [2548:0] p;
        input [3311:0] c;
        input reference_equal;
        reg [334:0] d;
        reg [1023:0] unused_binding_reference;
        reg [455:0] unused_proof_nonbinding;
        reg [955:0] unused_command_nonbinding;
        reg [262:0] unused_descriptor_nonbinding;
        begin
            d=c[2555:2221];
            proof_binding_bad=p[103:72]!=c[95:64]||p[167:104]!=c[63:0]
                || !reference_equal||p[686:680]!=c[614:608]
                || p[687]!=c[615]||p[943:688]!=c[871:616]
                || p[1199:944]!=c[1127:872]||p[1455:1200]!=c[1383:1128]
                || p[1463:1456]!=d[7:0]||p[1479:1464]!=d[23:8]
                || p[1511:1480]!=d[71:40]||p[1527:1512]!=d[39:24]
                || p[1559:1544]!=c[1739:1724]
                || p[1745]!=c[1763]||p[1809:1746]!=c[1827:1764]
                || p[1841:1810]!=c[1859:1828]
                || p[1945:1882]!=c[1575:1512]||p[2009:1946]!=c[1639:1576]
                || p[2041:2010]!=c[1671:1640]||p[2073:2042]!=c[1703:1672]
                || p[2083:2074]!=c[1713:1704]
                || p[2253:2190]!=c[1447:1384]||p[2285:2254]!=c[1479:1448]
                || p[2317:2286]!=c[1511:1480]||p[2349:2318]!=c[2058:2027]
                || p[2381:2350]!=c[2090:2059]||p[2383:2382]!=c[2092:2091]
                || p[2447:2384]!=c[2156:2093]||p[2479:2448]!=c[2188:2157]
                || p[2511:2480]!=c[2220:2189];
            unused_binding_reference={p[679:168],c[607:96]};
            unused_proof_nonbinding={p[2548:2512],p[2189:2084],p[1881:1842],p[1744:1560],p[1543:1528],p[71:0]};
            unused_command_nonbinding={c[3311:2556],c[2026:1860],c[1762:1740],c[1723:1714]};
            unused_descriptor_nonbinding={d[334:72]};
        end
    endfunction

    // Publisher flags attest bytes/coverage/package membership; this checker
    // verifies the exact public metadata/profile arithmetic, not numeric truth.
    function proof_intrinsic_bad;
        input [2548:0] p;
        input [3311:0] c;
        reg [334:0] d;
        reg [511:0] refs;
        reg [6:0] available;
        reg [2:0] layout, kh, kw, pt, pb, pl, pr;
        reg [1:0] sh, sw;
        reg [15:0] ih, iw, cin, channels, base, th, tw, live;
        reg [7:0] materialized, materialized_live;
        reg [31:0] patch_h, patch_w, words_row, plane, source_words;
        reg [31:0] padded_h, padded_w, out_h, out_w, rows, weight_words;
        reg [31:0] expected_layout, expected_materialized, expected_live;
        reg [31:0] expected_base, maximum_word, dense_planes;
        reg signed [33:0] origin_y, origin_x, supplied_y, supplied_x;
        reg reference_bad, profile_bad, shape_bad, native_bad;
        reg [1658:0] unused_proof_nonintrinsic;
        reg [2962:0] unused_command_nonintrinsic;
        reg [206:0] unused_descriptor_nonintrinsic;
        begin
            d=c[2555:2221]; refs=p[679:168]; available=p[686:680];
            layout=p[1680:1678]; kh=p[1594:1592]; kw=p[1597:1595];
            sh=p[1599:1598]; sw=p[1601:1600];
            pt=p[1604:1602]; pb=p[1607:1605]; pl=p[1610:1608]; pr=p[1613:1611];
            cin=p[1559:1544]; ih=p[1575:1560]; iw=p[1591:1576];
            materialized=p[1621:1614]; materialized_live=p[1629:1622];
            channels=d[87:72]; base=d[103:88]; th=d[183:168]; tw=d[199:184];
            live=channels-base;
            expected_live=(live>=16'd12)?32'd12:{16'd0,live};
            expected_base=32'd0; expected_materialized={16'd0,cin};
            profile_bad=1'b0;
            case (c[1861:1860])
                2'd0: begin
                    expected_layout=c[1898]?32'd1:32'd0;
                    expected_live={16'd0,cin};
                    profile_bad=kh!=3'd1||kw!=3'd1||sh!=2'd1||sw!=2'd1
                        || pt!=3'd0||pb!=3'd0||pl!=3'd0||pr!=3'd0;
                end
                2'd1: begin
                    expected_layout=32'd2; expected_materialized=32'd12;
                    expected_base={16'd0,base};
                    profile_bad=kh!=3'd3||kw!=3'd3
                        || sh!=(c[1894]?2'd2:2'd1)
                        || sw!=(c[1895]?2'd2:2'd1)||cin!=channels;
                end
                2'd2: begin
                    expected_layout=c[1896]?32'd4:32'd3;
                    expected_materialized=c[1896]?32'd1:32'd3;
                    expected_live=expected_materialized;
                    profile_bad=kh!=3'd3||kw!=3'd3||sh!=2'd2||sw!=2'd2
                        || th!=16'd8||tw!=16'd16;
                end
                default: begin
                    expected_layout=c[1897]?32'd6:32'd5;
                    expected_materialized=32'd128; expected_live=32'd128;
                    profile_bad=kh!=3'd1||kw!=3'd5||sh!=2'd1||sw!=2'd1
                        || th!=16'd1||tw!=(c[1897]?16'd8:16'd16);
                end
            endcase
            patch_h=({16'd0,th}-32'd1)*{30'd0,sh}+{29'd0,kh};
            patch_w=({16'd0,tw}-32'd1)*{30'd0,sw}+{29'd0,kw};
            words_row=(layout==3'd1)?((patch_w+32'd15)>>4):((patch_w+32'd1)>>1);
            plane=patch_h*words_row; source_words={24'd0,materialized}*plane;
            padded_h={16'd0,ih}+{29'd0,pt}+{29'd0,pb};
            padded_w={16'd0,iw}+{29'd0,pl}+{29'd0,pr};
            out_h=((padded_h-{29'd0,kh})>>(sh==2'd2 ? 1 : 0))+32'd1;
            out_w=((padded_w-{29'd0,kw})>>(sw==2'd2 ? 1 : 0))+32'd1;
            origin_y=$signed({18'd0,d[151:136]})*$signed({32'd0,sh})
                -$signed({31'd0,pt});
            origin_x=$signed({18'd0,d[167:152]})*$signed({32'd0,sw})
                -$signed({31'd0,pl});
            supplied_y={{18{p[1661]}},p[1661:1646]};
            supplied_x={{18{p[1677]}},p[1677:1662]};
            rows={28'd0,channel_groups(channels)}*{25'd0,c[1746:1740]};
            weight_words=32'd48*rows;
            dense_planes=({24'd0,materialized}+32'd7)>>3;
            if (layout<=3'd1) maximum_word=dense_planes*plane-32'd1;
            else if (layout==3'd2)
                maximum_word=((patch_h-32'd1)>>1)*words_row+((patch_w-32'd1)>>1);
            else if (layout==3'd3||layout==3'd4) maximum_word=32'd288;
            else maximum_word=32'd16*words_row-32'd1;
            native_bad=(layout<=3'd1)?(maximum_word>=32'd4096)
                :(maximum_word>=32'd1024);
            reference_bad=!p[687]||!(available==7'h57||available==7'h77)
                || refs!=canonical_reference(refs,available)||refs[159:96]!=p[167:104]
                || (available[5]&&refs[447:352]!=refs[95:0])
                || refs[479:448]!=p[2511:2480];
            shape_bad=ih==16'd0||iw==16'd0||cin==16'd0||cin>16'd128
                || layout>3'd6||{29'd0,layout}!=expected_layout
                || {24'd0,materialized}!=expected_materialized
                || {24'd0,materialized_live}!=expected_live
                || {16'd0,p[1645:1630]}!=expected_base
                || patch_h==32'd0||patch_h>32'd63||patch_w==32'd0||patch_w>32'd63
                || patch_h!={26'd0,p[1686:1681]}||patch_w!={26'd0,p[1692:1687]}
                || words_row!={27'd0,p[1697:1693]}||plane!={19'd0,p[1710:1698]}
                || source_words==32'd0||source_words>32'd131071
                || source_words!={15'd0,p[1727:1711]}
                || p[1744:1728]!=p[1727:1711]
                || padded_h<{29'd0,kh}||padded_w<{29'd0,kw}
                || out_h!={16'd0,d[119:104]}||out_w!={16'd0,d[135:120]}
                || origin_y< -34'sd32768||origin_y>34'sd32767
                || origin_x< -34'sd32768||origin_x>34'sd32767
                || origin_y!=supplied_y||origin_x!=supplied_x
                || rows==32'd0||rows>32'd512||rows!={22'd0,p[2083:2074]}
                || weight_words!={15'd0,p[2100:2084]}
                || p[2117:2101]!=p[2100:2084];
            proof_intrinsic_bad=p[7:0]!=8'd1||p[1881:1874]!=8'hff
                || p[2189:2182]!=8'hff||p[2545:2544]!=2'b11
                || p[2548:2546]!=3'b111||reference_bad||profile_bad||shape_bad||native_bad;
            unused_proof_nonintrinsic={p[2543:2512],p[2479:2190],p[2181:2118],p[2073:1882],p[1873:1745],p[1543:688],p[103:8]};
            unused_command_nonintrinsic={c[3311:2556],c[2220:1899],c[1893:1862],c[1859:1747],c[1739:0]};
            unused_descriptor_nonintrinsic={d[334:200],d[71:0]};
        end
    endfunction

    wire P=rst_n&&!guard_failed&&!sticky_q;
    wire publication_exists=phase_q!=EMPTY;
    wire accepted=(phase_q==ACTIVE)||(phase_q==RETENTION);
    wire [334:0] descriptor=conv_retained_command[2555:2221];
    wire [259:0] unused_descriptor_nonplan={descriptor[334:227],descriptor[215:200],descriptor[167:104],descriptor[71:0]};
    wire dense=proof_q[1680:1678]<=3'd1;
    wire s1=proof_q[1680:1678]==3'd1;
    wire [15:0] tile_h=descriptor[183:168], tile_w=descriptor[199:184];
    wire [6:0] k_blocks=conv_retained_command[1746:1740];
    wire [8:0] pixels=descriptor[224:216];
    wire [4:0] words_per_row=proof_q[1697:1693];
    wire [12:0] plane_words=proof_q[1710:1698];
    wire [31:0] dense_limit_wide={23'd0,pixels}*{25'd0,k_blocks};
    wire [31:0] setup_limit_wide={23'd0,setup_command[2445:2437]}
        *{25'd0,setup_command[1746:1740]};
    wire [15:0] output_live=descriptor[87:72]-descriptor[103:88];
    wire [4:0] live_lanes=(output_live>=16'd12)?5'd12:output_live[4:0];
    wire [31:0] useful_bytes_wide=({23'd0,pixels}*{27'd0,live_lanes})
        << (descriptor[226:225]==2'd1 ? 2'd2 : 2'd0);
    wire [817:0] parent_bindings={parent_weight_read_idle_raw,parent_hub_empty_raw,
        parent_numeric_quiescent,parent_numeric_registry_verified,
        parent_output_fill_reserved,parent_weight_read_reserved,
        parent_output_bind,parent_weight_bind,parent_source_status};
    wire [2548:0] binding_proof=(phase_q==EMPTY)?proof_record:proof_q;
    wire binding_pool=binding_proof[1745];
    wire [63:0] binding_generation=binding_pool
        ?parent_source_status[135:72]:parent_source_status[71:8];
    wire source_binding_bad=!parent_source_status[{7'd0,binding_pool}]
        || parent_source_status[8'd2+{7'd0,binding_pool}]
        || !parent_source_status[8'd4+{7'd0,binding_pool}]
        || !parent_source_status[8'd6+{7'd0,binding_pool}]
        || binding_generation!=binding_proof[1809:1746]||!parent_hub_empty_raw;
    wire weight_binding_bad=parent_weight_bind[2:0]!=3'd3||!parent_weight_bind[3]
        || parent_weight_bind[35:4]!=binding_proof[2041:2010]
        || parent_weight_bind[67:36]!=binding_proof[2073:2042]
        || !parent_weight_bind[68]||parent_weight_bind[78:69]!=binding_proof[2083:2074]
        || parent_weight_bind[142:79]!=binding_proof[2009:1946]
        || !parent_weight_read_reserved||!parent_weight_read_idle_raw;
    wire output_binding_bad=parent_output_bind[1:0]!=2'd2
        || parent_output_bind[5:2]!=4'd2
        || parent_output_bind[69:6]!=binding_proof[2447:2384]
        || parent_output_bind[133:70]!=binding_proof[167:104]
        || parent_output_bind[165:134]!=binding_proof[2479:2448]
        || parent_output_bind[197:166]!=binding_proof[2511:2480]
        || parent_output_bind[532:198]!=setup_command[2555:2221]
        || !parent_output_fill_reserved;
    wire raw_binding_bad=source_binding_bad||weight_binding_bad||output_binding_bad
        || !parent_numeric_registry_verified||!parent_numeric_quiescent;

    // Address/raster arithmetic is widened before low address fields are sliced.
    wire [31:0] raster_pixel={29'd0,py_q}*{16'd0,tile_w}+{28'd0,px_q};
    wire [31:0] expected_index=raster_pixel*{25'd0,k_blocks}+{29'd0,k_q};
    wire [31:0] expected_row_base={29'd0,py_q}*{27'd0,words_per_row};
    wire [31:0] expected_pixel_word=expected_row_base
        +(s1?({28'd0,px_q}>>4):({28'd0,px_q}>>1));
    wire [31:0] expected_k_word=32'd2*{29'd0,k_q}*{19'd0,plane_words};
    wire [13:0] word_a={1'b0,k_word_q}+{1'b0,pixel_word_q};
    wire [13:0] word_b=word_a+{1'b0,plane_words};
    wire [15:0] plan_tail=({4'd0,k_q}+7'd1==k_blocks)
        ?conv_retained_command[1762:1747]:16'hffff;
    wire [1:0] depth_a=(|plan_tail[7:0])?word_a[11:10]:2'd0;
    wire [1:0] depth_b=(|plan_tail[15:8])?word_b[11:10]:2'd0;
    wire [9:0] row_a=(|plan_tail[7:0])?word_a[9:0]:10'd0;
    wire [9:0] row_b=(|plan_tail[15:8])?word_b[9:0]:10'd0;
    wire [3:0] selector=s1?px_q:{3'd0,px_q[0]};
    wire [13:0] next_row_base={1'b0,row_base_q}+{9'd0,words_per_row};
    wire [13:0] next_k_word={1'b0,k_word_q}+({1'b0,plane_words}<<1);
    wire word_boundary=s1?(px_q==4'd15):px_q[0];
    wire [13:0] next_pixel_word={1'b0,pixel_word_q}+14'd1;
    wire [2:0] unused_cursor_carries={next_row_base[13],next_k_word[13],next_pixel_word[13]};
    wire [11:0] next_index={1'b0,index_q}+12'd1;
    wire last_pixel=({28'd0,px_q}+32'd1=={16'd0,tile_w})
        &&({29'd0,py_q}+32'd1=={16'd0,tile_h});
    wire last_k={4'd0,k_q}+7'd1==k_blocks;
    wire cursor_zero=px_q==4'd0&&py_q==3'd0&&k_q==3'd0
        &&row_base_q==13'd0&&pixel_word_q==13'd0&&k_word_q==13'd0
        &&index_q==11'd0&&limit_q==11'd0&&exhausted_q;
    wire dense_cursor_bad=dense_limit_wide==32'd0||dense_limit_wide>32'd1024
        || {21'd0,limit_q}!=dense_limit_wide
        || {28'd0,px_q}>={16'd0,tile_w}||{29'd0,py_q}>={16'd0,tile_h}
        || {4'd0,k_q}>=k_blocks||k_blocks==7'd0||k_blocks>7'd8
        || {19'd0,row_base_q}!=expected_row_base
        || {19'd0,pixel_word_q}!=expected_pixel_word
        || {19'd0,k_word_q}!=expected_k_word
        || expected_row_base>32'd8191||expected_pixel_word>32'd8191
        || expected_k_word>32'd8191
        || ((|plan_tail[7:0])&&word_a>=14'd4096)
        || ((|plan_tail[15:8])&&word_b>=14'd4096)
        || (exhausted_q
            ?(index_q!=limit_q||!last_pixel||!last_k
                || expected_index+32'd1!=dense_limit_wide)
            :({21'd0,index_q}!=expected_index||index_q>=limit_q));

    // M173: full literal setup_binding_reference reference, independent function-call binding.
    (* syn_keep=1 *) wire [255:0] setup_binding_reference_l0;
    (* syn_keep=1 *) wire [63:0] setup_binding_reference_l1;
    (* syn_keep=1 *) wire [15:0] setup_binding_reference_l2;
    (* syn_keep=1 *) wire [3:0] setup_binding_reference_l3;
    (* syn_keep=1 *) wire setup_binding_reference_equal;
    genvar setup_binding_reference_g0, setup_binding_reference_g1, setup_binding_reference_g2, setup_binding_reference_g3;
    generate
        for (setup_binding_reference_g0=0; setup_binding_reference_g0<256; setup_binding_reference_g0=setup_binding_reference_g0+1) begin: setup_binding_reference_leaf
            assign setup_binding_reference_l0[setup_binding_reference_g0]=
                ~( proof_record[168+2*setup_binding_reference_g0] ^ setup_command[96+2*setup_binding_reference_g0])
                & ~( proof_record[169+2*setup_binding_reference_g0] ^ setup_command[97+2*setup_binding_reference_g0]);
        end
        for (setup_binding_reference_g1=0; setup_binding_reference_g1<64; setup_binding_reference_g1=setup_binding_reference_g1+1) begin: setup_binding_reference_reduce1
            assign setup_binding_reference_l1[setup_binding_reference_g1]=&setup_binding_reference_l0[4*setup_binding_reference_g1 +: 4];
        end
        for (setup_binding_reference_g2=0; setup_binding_reference_g2<16; setup_binding_reference_g2=setup_binding_reference_g2+1) begin: setup_binding_reference_reduce2
            assign setup_binding_reference_l2[setup_binding_reference_g2]=&setup_binding_reference_l1[4*setup_binding_reference_g2 +: 4];
        end
        for (setup_binding_reference_g3=0; setup_binding_reference_g3<4; setup_binding_reference_g3=setup_binding_reference_g3+1) begin: setup_binding_reference_reduce3
            assign setup_binding_reference_l3[setup_binding_reference_g3]=&setup_binding_reference_l2[4*setup_binding_reference_g3 +: 4];
        end
    endgenerate
    assign setup_binding_reference_equal=&setup_binding_reference_l3;
    // End M173 setup_binding_reference mapping block.

    // M173: full literal retained_binding_reference reference, independent function-call binding.
    (* syn_keep=1 *) wire [255:0] retained_binding_reference_l0;
    (* syn_keep=1 *) wire [63:0] retained_binding_reference_l1;
    (* syn_keep=1 *) wire [15:0] retained_binding_reference_l2;
    (* syn_keep=1 *) wire [3:0] retained_binding_reference_l3;
    (* syn_keep=1 *) wire retained_binding_reference_equal;
    genvar retained_binding_reference_g0, retained_binding_reference_g1, retained_binding_reference_g2, retained_binding_reference_g3;
    generate
        for (retained_binding_reference_g0=0; retained_binding_reference_g0<256; retained_binding_reference_g0=retained_binding_reference_g0+1) begin: retained_binding_reference_leaf
            assign retained_binding_reference_l0[retained_binding_reference_g0]=
                ~( proof_q[168+2*retained_binding_reference_g0] ^ conv_retained_command[96+2*retained_binding_reference_g0])
                & ~( proof_q[169+2*retained_binding_reference_g0] ^ conv_retained_command[97+2*retained_binding_reference_g0]);
        end
        for (retained_binding_reference_g1=0; retained_binding_reference_g1<64; retained_binding_reference_g1=retained_binding_reference_g1+1) begin: retained_binding_reference_reduce1
            assign retained_binding_reference_l1[retained_binding_reference_g1]=&retained_binding_reference_l0[4*retained_binding_reference_g1 +: 4];
        end
        for (retained_binding_reference_g2=0; retained_binding_reference_g2<16; retained_binding_reference_g2=retained_binding_reference_g2+1) begin: retained_binding_reference_reduce2
            assign retained_binding_reference_l2[retained_binding_reference_g2]=&retained_binding_reference_l1[4*retained_binding_reference_g2 +: 4];
        end
        for (retained_binding_reference_g3=0; retained_binding_reference_g3<4; retained_binding_reference_g3=retained_binding_reference_g3+1) begin: retained_binding_reference_reduce3
            assign retained_binding_reference_l3[retained_binding_reference_g3]=&retained_binding_reference_l2[4*retained_binding_reference_g3 +: 4];
        end
    endgenerate
    assign retained_binding_reference_equal=&retained_binding_reference_l3;
    // End M173 retained_binding_reference mapping block.

    // M172: full literal publication proof, shared by its cause and diagnostic.
    // 2549 bits exactly once, including odd2548; no receipt/flags in tree.
    (* syn_keep=1 *) wire [1274:0] publication_proof_l0;
    (* syn_keep=1 *) wire [318:0] publication_proof_l1;
    (* syn_keep=1 *) wire [79:0] publication_proof_l2;
    (* syn_keep=1 *) wire [19:0] publication_proof_l3;
    (* syn_keep=1 *) wire [4:0] publication_proof_l4;
    (* syn_keep=1 *) wire [1:0] publication_proof_l5;
    (* syn_keep=1 *) wire publication_proof_equal;
    genvar publication_proof_l0_i;
    genvar publication_proof_l1_i;
    genvar publication_proof_l2_i;
    genvar publication_proof_l3_i;
    genvar publication_proof_l4_i;
    assign publication_proof_l0[1274]=proof_record[2548] ~^ proof_q[2548];
    generate
        for (publication_proof_l0_i=0; publication_proof_l0_i<1274;
             publication_proof_l0_i=publication_proof_l0_i+1) begin: g_publication_proof_l0
            assign publication_proof_l0[publication_proof_l0_i]=
                (proof_record[2*publication_proof_l0_i]
                    ~^ proof_q[2*publication_proof_l0_i])
                & (proof_record[1+2*publication_proof_l0_i]
                    ~^ proof_q[1+2*publication_proof_l0_i]);
        end
        for (publication_proof_l1_i=0; publication_proof_l1_i<318;
             publication_proof_l1_i=publication_proof_l1_i+1) begin: g_publication_proof_l1
            assign publication_proof_l1[publication_proof_l1_i]=
                &publication_proof_l0[4*publication_proof_l1_i+:4];
        end
        for (publication_proof_l2_i=0; publication_proof_l2_i<79;
             publication_proof_l2_i=publication_proof_l2_i+1) begin: g_publication_proof_l2
            assign publication_proof_l2[publication_proof_l2_i]=
                &publication_proof_l1[4*publication_proof_l2_i+:4];
        end
        for (publication_proof_l3_i=0; publication_proof_l3_i<20;
             publication_proof_l3_i=publication_proof_l3_i+1) begin: g_publication_proof_l3
            assign publication_proof_l3[publication_proof_l3_i]=
                &publication_proof_l2[4*publication_proof_l3_i+:4];
        end
        for (publication_proof_l4_i=0; publication_proof_l4_i<5;
             publication_proof_l4_i=publication_proof_l4_i+1) begin: g_publication_proof_l4
            assign publication_proof_l4[publication_proof_l4_i]=
                &publication_proof_l3[4*publication_proof_l4_i+:4];
        end
    endgenerate
    assign publication_proof_l1[318]=&publication_proof_l0[1274:1272];
    assign publication_proof_l2[79]=&publication_proof_l1[318:316];
    assign publication_proof_l5[0]=&publication_proof_l4[3:0];
    assign publication_proof_l5[1]=publication_proof_l4[4];
    assign publication_proof_equal=&publication_proof_l5;
    // End M172 publication_proof mapping block.

    // M172: full literal RELEASE mirror, shared by its cause and diagnostic.
    // 2549 bits exactly once, including odd2548; no receipt/flags in tree.
    (* syn_keep=1 *) wire [1274:0] release_mirror_l0;
    (* syn_keep=1 *) wire [318:0] release_mirror_l1;
    (* syn_keep=1 *) wire [79:0] release_mirror_l2;
    (* syn_keep=1 *) wire [19:0] release_mirror_l3;
    (* syn_keep=1 *) wire [4:0] release_mirror_l4;
    (* syn_keep=1 *) wire [1:0] release_mirror_l5;
    (* syn_keep=1 *) wire release_mirror_equal;
    genvar release_mirror_l0_i;
    genvar release_mirror_l1_i;
    genvar release_mirror_l2_i;
    genvar release_mirror_l3_i;
    genvar release_mirror_l4_i;
    assign release_mirror_l0[1274]=release_record[2548] ~^ proof_q[2548];
    generate
        for (release_mirror_l0_i=0; release_mirror_l0_i<1274;
             release_mirror_l0_i=release_mirror_l0_i+1) begin: g_release_mirror_l0
            assign release_mirror_l0[release_mirror_l0_i]=
                (release_record[2*release_mirror_l0_i]
                    ~^ proof_q[2*release_mirror_l0_i])
                & (release_record[1+2*release_mirror_l0_i]
                    ~^ proof_q[1+2*release_mirror_l0_i]);
        end
        for (release_mirror_l1_i=0; release_mirror_l1_i<318;
             release_mirror_l1_i=release_mirror_l1_i+1) begin: g_release_mirror_l1
            assign release_mirror_l1[release_mirror_l1_i]=
                &release_mirror_l0[4*release_mirror_l1_i+:4];
        end
        for (release_mirror_l2_i=0; release_mirror_l2_i<79;
             release_mirror_l2_i=release_mirror_l2_i+1) begin: g_release_mirror_l2
            assign release_mirror_l2[release_mirror_l2_i]=
                &release_mirror_l1[4*release_mirror_l2_i+:4];
        end
        for (release_mirror_l3_i=0; release_mirror_l3_i<20;
             release_mirror_l3_i=release_mirror_l3_i+1) begin: g_release_mirror_l3
            assign release_mirror_l3[release_mirror_l3_i]=
                &release_mirror_l2[4*release_mirror_l3_i+:4];
        end
        for (release_mirror_l4_i=0; release_mirror_l4_i<5;
             release_mirror_l4_i=release_mirror_l4_i+1) begin: g_release_mirror_l4
            assign release_mirror_l4[release_mirror_l4_i]=
                &release_mirror_l3[4*release_mirror_l4_i+:4];
        end
    endgenerate
    assign release_mirror_l1[318]=&release_mirror_l0[1274:1272];
    assign release_mirror_l2[79]=&release_mirror_l1[318:316];
    assign release_mirror_l5[0]=&release_mirror_l4[3:0];
    assign release_mirror_l5[1]=release_mirror_l4[4];
    assign release_mirror_equal=&release_mirror_l5;
    // End M172 release_mirror mapping block.

    // Each cause is raw/positive and independent of matching readiness and K.
    wire W1=P&&((setup_valid&&accepted)
        || (phase_q==EMPTY&&proof_valid&&!setup_valid));
    // Admission geometry uses supplied C only during setup. After acceptance,
    // changed V is W4 and offending retained Q is O2, rather than blaming V.
    wire W2=P&&((phase_q==EMPTY)||(phase_q==ARMED))&&setup_valid&&proof_valid
        &&(proof_intrinsic_bad(proof_record,setup_command)
            || command_intrinsic_bad(setup_command));
    wire W3=P&&((phase_q==EMPTY)||(phase_q==ARMED))&&setup_valid&&proof_valid
        &&proof_binding_bad(proof_record,setup_command,setup_binding_reference_equal);
    wire W4=P&&publication_exists
        &&(!proof_valid||!publication_proof_equal||(phase_q==ARMED&&!setup_valid));
    wire W5=P&&(((phase_q==EMPTY)&&setup_valid&&proof_valid)||(phase_q==ARMED))
        &&raw_binding_bad;
    wire W6=P&&release_valid
        &&(phase_q!=RETENTION||!release_mirror_equal
            || release_record[2586:2581]!=6'b111111);
    wire W7=P&&(((phase_q==EMPTY||phase_q==ARMED)&&!cursor_zero)
        || (accepted&&(dense?dense_cursor_bad:!cursor_zero))
        || (phase_q==RETENTION&&dense&&!exhausted_q));
    wire O1=P&&conv_candidate_done_valid
        &&(phase_q!=ACTIVE||conv_done_record[63:0]!=proof_q[167:104]
            || conv_done_record[95:64]!=proof_q[103:72]
            || {16'd0,conv_done_record[111:96]}!=dense_limit_wide
            || {16'd0,conv_done_record[127:112]}!=dense_limit_wide
            || {1'b0,conv_done_record[135:128]}!=pixels
            || {19'd0,conv_done_record[148:136]}!=useful_bytes_wide
            || (dense&&(!exhausted_q||index_q!=limit_q)));
    wire O2=P&&accepted
        &&(proof_binding_bad(proof_q,conv_retained_command,retained_binding_reference_equal)
            || proof_intrinsic_bad(proof_q,conv_retained_command)
            || command_intrinsic_bad(conv_retained_command));
    assign obs_W=W1||W2||W3||W4||W5||W6||W7;
    assign obs_O=O1||O2;
    assign obs_local_sticky=sticky_q;
    wire effective_kill=guard_failed||guard_kill||obs_W||obs_O||sticky_q;
    wire arm_candidate=P&&phase_q==EMPTY&&setup_valid&&proof_valid;
    wire arm_ack=arm_candidate&&!effective_kill;

    assign conv_cmd_valid=P&&((phase_q==EMPTY&&setup_valid)||(phase_q==ARMED));
    assign conv_cmd_record=accepted?conv_retained_command:setup_command;
    assign conv_cmd_registry_valid=publication_exists;
    assign candidate_setup_ready=P&&phase_q==ARMED&&conv_candidate_cmd_ready;
    assign setup_ready=P&&phase_q==ARMED&&conv_cmd_ready&&!effective_kill;
    wire command_ack=setup_valid&&setup_ready&&conv_cmd_valid;
    assign conv_plan_valid=P&&phase_q==ACTIVE&&dense&&!exhausted_q;
    assign conv_plan_certified=phase_q==ACTIVE&&dense&&!exhausted_q;
    assign conv_plan_record=(phase_q==ACTIVE&&dense)?{
        plan_tail,s1,selector,row_b,row_a,depth_b,depth_a,{5'd0,index_q},
        proof_q[1945:1882],proof_q[1809:1746],proof_q[167:104],proof_q[103:72]}:285'd0;
    // Informational ABI pin: candidate capacity cannot advance a PLAN cursor.
    // The parent has no candidate-PLAN output and uses actual PUBLIC ready only.
    wire unused_conv_candidate_plan_ready=conv_candidate_plan_ready;
    wire plan_ack=conv_plan_valid&&conv_plan_ready&&!effective_kill;
    wire done_ack=P&&phase_q==ACTIVE&&conv_done_valid&&conv_done_ready&&!effective_kill;
    assign candidate_release_ready=P&&phase_q==RETENTION;
    assign release_ready=candidate_release_ready&&!effective_kill;
    wire release_ack=release_valid&&release_ready;
    assign retained_publication_valid=publication_exists;
    assign command_accepted=accepted;
    assign retained_proof=proof_q;
    assign adapter_phase=phase_q;
    assign plan_exhausted=exhausted_q;
    assign plan_index=index_q;
    assign obs_lane_error=12'd0;

    // Payload has no reset writer; stale bits are nonsemantic when EMPTY.
    always @(posedge clk) begin
        if (rst_n&&arm_ack) proof_q<=proof_record;
    end
    always @(posedge clk) begin
        if (!rst_n) begin
            phase_q<=EMPTY; px_q<=4'd0; py_q<=3'd0; k_q<=3'd0;
            row_base_q<=13'd0; pixel_word_q<=13'd0; k_word_q<=13'd0;
            index_q<=11'd0; limit_q<=11'd0; exhausted_q<=1'b1; sticky_q<=1'b0;
        end else begin
            // Capture first own cause even if an independent external K is high.
            if (!guard_failed&&!sticky_q&&(obs_W||obs_O)) sticky_q<=1'b1;
            if (!effective_kill) begin
                if (arm_ack) phase_q<=ARMED;
                else if (command_ack) begin
                    phase_q<=ACTIVE;
                    px_q<=4'd0; py_q<=3'd0; k_q<=3'd0;
                    row_base_q<=13'd0; pixel_word_q<=13'd0; k_word_q<=13'd0;
                    index_q<=11'd0;
                    if (dense) begin
                        // Before CMD_ACK Q is not owned: use the held setup C.
                        limit_q<=setup_limit_wide[10:0];
                        exhausted_q<=1'b0;
                    end else begin limit_q<=11'd0; exhausted_q<=1'b1; end
                end else if (phase_q==ACTIVE) begin
                    if (plan_ack) begin
                        index_q<=next_index[10:0];
                        if (next_index=={1'b0,limit_q}) exhausted_q<=1'b1;
                        else if (last_k) begin
                            k_q<=3'd0; k_word_q<=13'd0;
                            if ({28'd0,px_q}+32'd1=={16'd0,tile_w}) begin
                                px_q<=4'd0; py_q<=py_q+3'd1;
                                row_base_q<=next_row_base[12:0];
                                pixel_word_q<=next_row_base[12:0];
                            end else begin
                                px_q<=px_q+4'd1;
                                if (word_boundary) pixel_word_q<=next_pixel_word[12:0];
                            end
                        end else begin k_q<=k_q+3'd1; k_word_q<=next_k_word[12:0]; end
                    end
                    if (done_ack) phase_q<=RETENTION;
                end else if (release_ack) begin
                    phase_q<=EMPTY; px_q<=4'd0; py_q<=3'd0; k_q<=3'd0;
                    row_base_q<=13'd0; pixel_word_q<=13'd0; k_word_q<=13'd0;
                    index_q<=11'd0; limit_q<=11'd0; exhausted_q<=1'b1;
                end
            end
        end
    end

    // M165 selected current records: no diagnostic payload registers.
    reg [2548:0] diagnostic_proof;
    reg [3311:0] diagnostic_command;
    wire [2664:0] unused_diagnostic_command_noncommon={diagnostic_command[3311:2524],diagnostic_command[2491:2059],diagnostic_command[2026:1860],diagnostic_command[1827:615],diagnostic_command[63:0]};
    reg [1:0] diagnostic_kind; // 0 none, 1 proof/mirror, 2 COMMAND, 3 DONE
    reg diagnostic_proof_trusted;
    wire done_identity_matches=accepted&&conv_done_record[63:0]==proof_q[167:104]
        &&conv_done_record[95:64]==proof_q[103:72];
    always @* begin
        obs_current_code=8'd0; obs_record_origin=2'd0; obs_record_available=5'd0;
        obs_transaction_tag=32'd0; obs_context_tag=32'd0;
        obs_source_tag=32'd0; obs_destination_tag=32'd0;
        observed_command=3312'd0; observed_proof=2549'd0;
        observed_release=2587'd0; observed_parent_bindings=818'd0;
        observed_done=149'd0; observed_extension_available=5'd0;
        observed_reference_bundle=512'd0; observed_reference_available=7'd0;
        observed_reference_valid=1'b0;
        diagnostic_proof=2549'd0; diagnostic_command=3312'd0;
        diagnostic_kind=2'd0; diagnostic_proof_trusted=1'b0;
        if (W1) begin
            obs_current_code=8'd1;
            if (setup_valid) begin
                diagnostic_kind=2'd2; diagnostic_command=setup_command; obs_record_origin=2'd1;
                observed_command=setup_command; observed_extension_available[0]=1'b1;
            end else if (proof_valid) begin
                diagnostic_kind=2'd1; diagnostic_proof=proof_record; obs_record_origin=2'd1;
            end
            if (proof_valid) begin observed_proof=proof_record; observed_extension_available[1]=1'b1; end
        end else if (W2||W3) begin
            obs_current_code=W2?8'd2:8'd3;
            diagnostic_kind=2'd1; diagnostic_proof=proof_record; obs_record_origin=2'd1;
            if (setup_valid) begin observed_command=setup_command; observed_extension_available[0]=1'b1; end
            if (proof_valid) begin observed_proof=proof_record; observed_extension_available[1]=1'b1; end
        end else if (W4) begin
            obs_current_code=8'd4; diagnostic_kind=2'd1;
            if (proof_valid&&!publication_proof_equal) begin
                diagnostic_proof=proof_record; obs_record_origin=2'd1;
            end else begin
                diagnostic_proof=proof_q; obs_record_origin=2'd2;
                diagnostic_proof_trusted=accepted;
            end
            observed_proof=diagnostic_proof; observed_extension_available[1]=1'b1;
            if (accepted) begin observed_command=conv_retained_command; observed_extension_available[0]=1'b1; end
            else if (setup_valid) begin observed_command=setup_command; observed_extension_available[0]=1'b1; end
        end else if (W5) begin
            obs_current_code=8'd5; diagnostic_kind=2'd1;
            diagnostic_proof=binding_proof; obs_record_origin=(phase_q==EMPTY)?2'd1:2'd2;
            observed_proof=binding_proof; observed_extension_available[1]=1'b1;
            if (setup_valid) begin observed_command=setup_command; observed_extension_available[0]=1'b1; end
            observed_parent_bindings=parent_bindings; observed_extension_available[3]=1'b1;
        end else if (W6) begin
            obs_current_code=8'd6; diagnostic_kind=2'd1; obs_record_origin=2'd1;
            diagnostic_proof=release_record[2548:0];
            diagnostic_proof_trusted=accepted&&phase_q==RETENTION
                &&release_mirror_equal;
            observed_release=release_record; observed_extension_available[2]=1'b1;
            if (publication_exists) begin observed_proof=proof_q; observed_extension_available[1]=1'b1; end
        end else if (W7) begin
            obs_current_code=8'd7;
            if (publication_exists) begin
                diagnostic_kind=2'd1; diagnostic_proof=proof_q; obs_record_origin=2'd2;
                diagnostic_proof_trusted=accepted;
                observed_proof=proof_q; observed_extension_available[1]=1'b1;
            end
            if (accepted) begin observed_command=conv_retained_command; observed_extension_available[0]=1'b1; end
        end else if (O1) begin
            obs_current_code=8'd8; diagnostic_kind=2'd3; obs_record_origin=2'd1;
            observed_done=conv_done_record; observed_extension_available[4]=1'b1;
            if (publication_exists) begin observed_proof=proof_q; observed_extension_available[1]=1'b1; end
            if (done_identity_matches) begin
                observed_reference_available=proof_q[686:680];
                observed_reference_bundle=canonical_reference(proof_q[679:168],proof_q[686:680]);
                observed_reference_valid=proof_q[687];
            end
        end else if (O2) begin
            obs_current_code=8'd9; diagnostic_kind=2'd2;
            diagnostic_command=conv_retained_command;
            obs_record_origin=2'd2;
            observed_command=conv_retained_command; observed_extension_available[0]=1'b1;
            observed_proof=proof_q; observed_extension_available[1]=1'b1;
        end
        if (obs_current_code!=8'd0) begin
            obs_record_available[4]=accepted;
            case (diagnostic_kind)
                2'd1: begin
                    obs_record_available[3:0]=4'hf;
                    obs_transaction_tag=diagnostic_proof[103:72];
                    obs_context_tag=diagnostic_proof[2349:2318];
                    obs_source_tag=diagnostic_proof[1873:1842];
                    obs_destination_tag=diagnostic_proof[2511:2480];
                    observed_reference_available=diagnostic_proof[686:680];
                    observed_reference_bundle=canonical_reference(
                        diagnostic_proof[679:168],diagnostic_proof[686:680]);
                    observed_reference_valid=diagnostic_proof_trusted&&diagnostic_proof[687];
                end
                2'd2: begin
                    obs_record_available[3:0]=4'hf;
                    obs_transaction_tag=diagnostic_command[95:64];
                    obs_context_tag=diagnostic_command[2058:2027];
                    obs_source_tag=diagnostic_command[1859:1828];
                    obs_destination_tag=diagnostic_command[2523:2492];
                    observed_reference_available=diagnostic_command[614:608];
                    observed_reference_bundle=canonical_reference(
                        diagnostic_command[607:96],diagnostic_command[614:608]);
                    // Literal C and offending Q never promote reference validity.
                    observed_reference_valid=1'b0;
                end
                2'd3: begin
                    obs_record_available[0]=1'b1; obs_transaction_tag=conv_done_record[95:64];
                end
                default: begin end
            endcase
        end
    end
    wire [20:0] unused_validated_setup_limit_high=setup_limit_wide[31:11];
endmodule
