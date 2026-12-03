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
module eits_shared_numeric_domain (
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
    output wire published_mac_context_valid
);

    localparam [1:0] CONV=2'd0, ADD=2'd1, LIF=2'd2;
    localparam [1:0] ACQUIRE=2'd0, RELEASE=2'd1;
    reg owner_valid_q, owner_reference_valid_q;
    reg [1:0] owner_producer_q;
    reg [63:0] owner_numeric_lease_q, owner_job_q;
    reg [31:0] owner_command_tag_q;
    reg [511:0] owner_reference_bundle_q;
    reg [6:0] owner_reference_available_q;
    reg armed_q;
    reg [682:0] command_snapshot_q;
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
                && (bundle[511:480]==32'd0)
                && (bundle[159:96]==job)
                && (available[0] || (bundle[95:0]==96'd0))
                && (available[1] || (bundle[159:96]==64'd0))
                && (available[2] || (bundle[223:160]==64'd0))
                && (available[3] || (bundle[287:224]==64'd0))
                && (available[4] || (bundle[351:288]==64'd0))
                && (available[5] || (bundle[447:352]==96'd0))
                && (available[6] || (bundle[479:448]==32'd0))
                && (!available[5] || (bundle[447:352]==bundle[95:0]));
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
    assign owner_reference_bundle=owner_reference_bundle_q;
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

    wire private_run=rst_n && !owner_sticky_q
        && !rq_obs_local_sticky && !guard_failed;
    wire select_conv=owner_valid_q && (owner_producer_q==CONV);
    wire select_add=owner_valid_q && (owner_producer_q==ADD);
    wire select_lif=owner_valid_q && (owner_producer_q==LIF);
    wire selected_join_drained=(select_conv && conv_join_drained)
        || (select_add && add_join_drained) || (select_lif && lif_join_drained);
    wire selected_request_valid=(select_conv && conv_rq_req_valid)
        || (select_add && add_rq_req_valid) || (select_lif && lif_rq_req_valid);
    wire publication_matches=published_valid_q && owner_valid_q
        && (published_producer_q==owner_producer_q);
    wire raw_drain=!mac_busy && (rq_credits_used==3'd0)
        && conv_join_drained && add_join_drained && lif_join_drained
        && !ctx_valid && !mac_ctx_valid && !mac_in_valid
        && !conv_rq_req_valid && !add_rq_req_valid && !lif_rq_req_valid;

    wire [682:0] command_bits={owner_cmd_op,owner_cmd_producer,
        owner_cmd_numeric_lease,owner_cmd_job,owner_cmd_tag,
        owner_cmd_reference_bundle,owner_cmd_reference_available};
    // RELEASE identity excludes its new command TX, but its arm snapshot
    // includes that TX. Every identity bit participates in the kept tree.
    wire [649:0] release_bits={owner_cmd_producer,owner_cmd_numeric_lease,
        owner_cmd_job,owner_cmd_reference_bundle,
        owner_cmd_reference_available,owner_cmd_reference_valid};
    wire [649:0] retained_bits={owner_producer_q,owner_numeric_lease_q,
        owner_job_q,owner_reference_bundle_q,
        owner_reference_available_q,owner_reference_valid_q};
    (* syn_keep=1 *) wire [341:0] snapshot_pair;
    genvar snapshot_i;
    generate for (snapshot_i=0; snapshot_i<342; snapshot_i=snapshot_i+1) begin : g_snapshot_pair
        if (2*snapshot_i+1<683) begin : g_two
            assign snapshot_pair[snapshot_i]=(command_bits[2*snapshot_i] ~^ command_snapshot_q[2*snapshot_i])
                && (command_bits[2*snapshot_i+1] ~^ command_snapshot_q[2*snapshot_i+1]);
        end else begin : g_one
            assign snapshot_pair[snapshot_i]=command_bits[2*snapshot_i] ~^ command_snapshot_q[2*snapshot_i];
        end
    end endgenerate
    (* syn_keep=1 *) wire [85:0] snapshot_s0;
    assign snapshot_s0[0]=&snapshot_pair[3:0];
    assign snapshot_s0[1]=&snapshot_pair[7:4];
    assign snapshot_s0[2]=&snapshot_pair[11:8];
    assign snapshot_s0[3]=&snapshot_pair[15:12];
    assign snapshot_s0[4]=&snapshot_pair[19:16];
    assign snapshot_s0[5]=&snapshot_pair[23:20];
    assign snapshot_s0[6]=&snapshot_pair[27:24];
    assign snapshot_s0[7]=&snapshot_pair[31:28];
    assign snapshot_s0[8]=&snapshot_pair[35:32];
    assign snapshot_s0[9]=&snapshot_pair[39:36];
    assign snapshot_s0[10]=&snapshot_pair[43:40];
    assign snapshot_s0[11]=&snapshot_pair[47:44];
    assign snapshot_s0[12]=&snapshot_pair[51:48];
    assign snapshot_s0[13]=&snapshot_pair[55:52];
    assign snapshot_s0[14]=&snapshot_pair[59:56];
    assign snapshot_s0[15]=&snapshot_pair[63:60];
    assign snapshot_s0[16]=&snapshot_pair[67:64];
    assign snapshot_s0[17]=&snapshot_pair[71:68];
    assign snapshot_s0[18]=&snapshot_pair[75:72];
    assign snapshot_s0[19]=&snapshot_pair[79:76];
    assign snapshot_s0[20]=&snapshot_pair[83:80];
    assign snapshot_s0[21]=&snapshot_pair[87:84];
    assign snapshot_s0[22]=&snapshot_pair[91:88];
    assign snapshot_s0[23]=&snapshot_pair[95:92];
    assign snapshot_s0[24]=&snapshot_pair[99:96];
    assign snapshot_s0[25]=&snapshot_pair[103:100];
    assign snapshot_s0[26]=&snapshot_pair[107:104];
    assign snapshot_s0[27]=&snapshot_pair[111:108];
    assign snapshot_s0[28]=&snapshot_pair[115:112];
    assign snapshot_s0[29]=&snapshot_pair[119:116];
    assign snapshot_s0[30]=&snapshot_pair[123:120];
    assign snapshot_s0[31]=&snapshot_pair[127:124];
    assign snapshot_s0[32]=&snapshot_pair[131:128];
    assign snapshot_s0[33]=&snapshot_pair[135:132];
    assign snapshot_s0[34]=&snapshot_pair[139:136];
    assign snapshot_s0[35]=&snapshot_pair[143:140];
    assign snapshot_s0[36]=&snapshot_pair[147:144];
    assign snapshot_s0[37]=&snapshot_pair[151:148];
    assign snapshot_s0[38]=&snapshot_pair[155:152];
    assign snapshot_s0[39]=&snapshot_pair[159:156];
    assign snapshot_s0[40]=&snapshot_pair[163:160];
    assign snapshot_s0[41]=&snapshot_pair[167:164];
    assign snapshot_s0[42]=&snapshot_pair[171:168];
    assign snapshot_s0[43]=&snapshot_pair[175:172];
    assign snapshot_s0[44]=&snapshot_pair[179:176];
    assign snapshot_s0[45]=&snapshot_pair[183:180];
    assign snapshot_s0[46]=&snapshot_pair[187:184];
    assign snapshot_s0[47]=&snapshot_pair[191:188];
    assign snapshot_s0[48]=&snapshot_pair[195:192];
    assign snapshot_s0[49]=&snapshot_pair[199:196];
    assign snapshot_s0[50]=&snapshot_pair[203:200];
    assign snapshot_s0[51]=&snapshot_pair[207:204];
    assign snapshot_s0[52]=&snapshot_pair[211:208];
    assign snapshot_s0[53]=&snapshot_pair[215:212];
    assign snapshot_s0[54]=&snapshot_pair[219:216];
    assign snapshot_s0[55]=&snapshot_pair[223:220];
    assign snapshot_s0[56]=&snapshot_pair[227:224];
    assign snapshot_s0[57]=&snapshot_pair[231:228];
    assign snapshot_s0[58]=&snapshot_pair[235:232];
    assign snapshot_s0[59]=&snapshot_pair[239:236];
    assign snapshot_s0[60]=&snapshot_pair[243:240];
    assign snapshot_s0[61]=&snapshot_pair[247:244];
    assign snapshot_s0[62]=&snapshot_pair[251:248];
    assign snapshot_s0[63]=&snapshot_pair[255:252];
    assign snapshot_s0[64]=&snapshot_pair[259:256];
    assign snapshot_s0[65]=&snapshot_pair[263:260];
    assign snapshot_s0[66]=&snapshot_pair[267:264];
    assign snapshot_s0[67]=&snapshot_pair[271:268];
    assign snapshot_s0[68]=&snapshot_pair[275:272];
    assign snapshot_s0[69]=&snapshot_pair[279:276];
    assign snapshot_s0[70]=&snapshot_pair[283:280];
    assign snapshot_s0[71]=&snapshot_pair[287:284];
    assign snapshot_s0[72]=&snapshot_pair[291:288];
    assign snapshot_s0[73]=&snapshot_pair[295:292];
    assign snapshot_s0[74]=&snapshot_pair[299:296];
    assign snapshot_s0[75]=&snapshot_pair[303:300];
    assign snapshot_s0[76]=&snapshot_pair[307:304];
    assign snapshot_s0[77]=&snapshot_pair[311:308];
    assign snapshot_s0[78]=&snapshot_pair[315:312];
    assign snapshot_s0[79]=&snapshot_pair[319:316];
    assign snapshot_s0[80]=&snapshot_pair[323:320];
    assign snapshot_s0[81]=&snapshot_pair[327:324];
    assign snapshot_s0[82]=&snapshot_pair[331:328];
    assign snapshot_s0[83]=&snapshot_pair[335:332];
    assign snapshot_s0[84]=&snapshot_pair[339:336];
    assign snapshot_s0[85]=&snapshot_pair[341:340];
    (* syn_keep=1 *) wire [21:0] snapshot_s1;
    assign snapshot_s1[0]=&snapshot_s0[3:0];
    assign snapshot_s1[1]=&snapshot_s0[7:4];
    assign snapshot_s1[2]=&snapshot_s0[11:8];
    assign snapshot_s1[3]=&snapshot_s0[15:12];
    assign snapshot_s1[4]=&snapshot_s0[19:16];
    assign snapshot_s1[5]=&snapshot_s0[23:20];
    assign snapshot_s1[6]=&snapshot_s0[27:24];
    assign snapshot_s1[7]=&snapshot_s0[31:28];
    assign snapshot_s1[8]=&snapshot_s0[35:32];
    assign snapshot_s1[9]=&snapshot_s0[39:36];
    assign snapshot_s1[10]=&snapshot_s0[43:40];
    assign snapshot_s1[11]=&snapshot_s0[47:44];
    assign snapshot_s1[12]=&snapshot_s0[51:48];
    assign snapshot_s1[13]=&snapshot_s0[55:52];
    assign snapshot_s1[14]=&snapshot_s0[59:56];
    assign snapshot_s1[15]=&snapshot_s0[63:60];
    assign snapshot_s1[16]=&snapshot_s0[67:64];
    assign snapshot_s1[17]=&snapshot_s0[71:68];
    assign snapshot_s1[18]=&snapshot_s0[75:72];
    assign snapshot_s1[19]=&snapshot_s0[79:76];
    assign snapshot_s1[20]=&snapshot_s0[83:80];
    assign snapshot_s1[21]=&snapshot_s0[85:84];
    (* syn_keep=1 *) wire [5:0] snapshot_s2;
    assign snapshot_s2[0]=&snapshot_s1[3:0];
    assign snapshot_s2[1]=&snapshot_s1[7:4];
    assign snapshot_s2[2]=&snapshot_s1[11:8];
    assign snapshot_s2[3]=&snapshot_s1[15:12];
    assign snapshot_s2[4]=&snapshot_s1[19:16];
    assign snapshot_s2[5]=&snapshot_s1[21:20];
    (* syn_keep=1 *) wire [1:0] snapshot_s3;
    assign snapshot_s3[0]=&snapshot_s2[3:0];
    assign snapshot_s3[1]=&snapshot_s2[5:4];
    (* syn_keep=1 *) wire [0:0] snapshot_s4;
    assign snapshot_s4[0]=&snapshot_s3[1:0];
    wire snapshot_match=snapshot_s4[0];
    (* syn_keep=1 *) wire [324:0] release_pair;
    genvar release_i;
    generate for (release_i=0; release_i<325; release_i=release_i+1) begin : g_release_pair
        if (2*release_i+1<650) begin : g_two
            assign release_pair[release_i]=(release_bits[2*release_i] ~^ retained_bits[2*release_i])
                && (release_bits[2*release_i+1] ~^ retained_bits[2*release_i+1]);
        end else begin : g_one
            assign release_pair[release_i]=release_bits[2*release_i] ~^ retained_bits[2*release_i];
        end
    end endgenerate
    (* syn_keep=1 *) wire [81:0] release_s0;
    assign release_s0[0]=&release_pair[3:0];
    assign release_s0[1]=&release_pair[7:4];
    assign release_s0[2]=&release_pair[11:8];
    assign release_s0[3]=&release_pair[15:12];
    assign release_s0[4]=&release_pair[19:16];
    assign release_s0[5]=&release_pair[23:20];
    assign release_s0[6]=&release_pair[27:24];
    assign release_s0[7]=&release_pair[31:28];
    assign release_s0[8]=&release_pair[35:32];
    assign release_s0[9]=&release_pair[39:36];
    assign release_s0[10]=&release_pair[43:40];
    assign release_s0[11]=&release_pair[47:44];
    assign release_s0[12]=&release_pair[51:48];
    assign release_s0[13]=&release_pair[55:52];
    assign release_s0[14]=&release_pair[59:56];
    assign release_s0[15]=&release_pair[63:60];
    assign release_s0[16]=&release_pair[67:64];
    assign release_s0[17]=&release_pair[71:68];
    assign release_s0[18]=&release_pair[75:72];
    assign release_s0[19]=&release_pair[79:76];
    assign release_s0[20]=&release_pair[83:80];
    assign release_s0[21]=&release_pair[87:84];
    assign release_s0[22]=&release_pair[91:88];
    assign release_s0[23]=&release_pair[95:92];
    assign release_s0[24]=&release_pair[99:96];
    assign release_s0[25]=&release_pair[103:100];
    assign release_s0[26]=&release_pair[107:104];
    assign release_s0[27]=&release_pair[111:108];
    assign release_s0[28]=&release_pair[115:112];
    assign release_s0[29]=&release_pair[119:116];
    assign release_s0[30]=&release_pair[123:120];
    assign release_s0[31]=&release_pair[127:124];
    assign release_s0[32]=&release_pair[131:128];
    assign release_s0[33]=&release_pair[135:132];
    assign release_s0[34]=&release_pair[139:136];
    assign release_s0[35]=&release_pair[143:140];
    assign release_s0[36]=&release_pair[147:144];
    assign release_s0[37]=&release_pair[151:148];
    assign release_s0[38]=&release_pair[155:152];
    assign release_s0[39]=&release_pair[159:156];
    assign release_s0[40]=&release_pair[163:160];
    assign release_s0[41]=&release_pair[167:164];
    assign release_s0[42]=&release_pair[171:168];
    assign release_s0[43]=&release_pair[175:172];
    assign release_s0[44]=&release_pair[179:176];
    assign release_s0[45]=&release_pair[183:180];
    assign release_s0[46]=&release_pair[187:184];
    assign release_s0[47]=&release_pair[191:188];
    assign release_s0[48]=&release_pair[195:192];
    assign release_s0[49]=&release_pair[199:196];
    assign release_s0[50]=&release_pair[203:200];
    assign release_s0[51]=&release_pair[207:204];
    assign release_s0[52]=&release_pair[211:208];
    assign release_s0[53]=&release_pair[215:212];
    assign release_s0[54]=&release_pair[219:216];
    assign release_s0[55]=&release_pair[223:220];
    assign release_s0[56]=&release_pair[227:224];
    assign release_s0[57]=&release_pair[231:228];
    assign release_s0[58]=&release_pair[235:232];
    assign release_s0[59]=&release_pair[239:236];
    assign release_s0[60]=&release_pair[243:240];
    assign release_s0[61]=&release_pair[247:244];
    assign release_s0[62]=&release_pair[251:248];
    assign release_s0[63]=&release_pair[255:252];
    assign release_s0[64]=&release_pair[259:256];
    assign release_s0[65]=&release_pair[263:260];
    assign release_s0[66]=&release_pair[267:264];
    assign release_s0[67]=&release_pair[271:268];
    assign release_s0[68]=&release_pair[275:272];
    assign release_s0[69]=&release_pair[279:276];
    assign release_s0[70]=&release_pair[283:280];
    assign release_s0[71]=&release_pair[287:284];
    assign release_s0[72]=&release_pair[291:288];
    assign release_s0[73]=&release_pair[295:292];
    assign release_s0[74]=&release_pair[299:296];
    assign release_s0[75]=&release_pair[303:300];
    assign release_s0[76]=&release_pair[307:304];
    assign release_s0[77]=&release_pair[311:308];
    assign release_s0[78]=&release_pair[315:312];
    assign release_s0[79]=&release_pair[319:316];
    assign release_s0[80]=&release_pair[323:320];
    assign release_s0[81]=&release_pair[324:324];
    (* syn_keep=1 *) wire [20:0] release_s1;
    assign release_s1[0]=&release_s0[3:0];
    assign release_s1[1]=&release_s0[7:4];
    assign release_s1[2]=&release_s0[11:8];
    assign release_s1[3]=&release_s0[15:12];
    assign release_s1[4]=&release_s0[19:16];
    assign release_s1[5]=&release_s0[23:20];
    assign release_s1[6]=&release_s0[27:24];
    assign release_s1[7]=&release_s0[31:28];
    assign release_s1[8]=&release_s0[35:32];
    assign release_s1[9]=&release_s0[39:36];
    assign release_s1[10]=&release_s0[43:40];
    assign release_s1[11]=&release_s0[47:44];
    assign release_s1[12]=&release_s0[51:48];
    assign release_s1[13]=&release_s0[55:52];
    assign release_s1[14]=&release_s0[59:56];
    assign release_s1[15]=&release_s0[63:60];
    assign release_s1[16]=&release_s0[67:64];
    assign release_s1[17]=&release_s0[71:68];
    assign release_s1[18]=&release_s0[75:72];
    assign release_s1[19]=&release_s0[79:76];
    assign release_s1[20]=&release_s0[81:80];
    (* syn_keep=1 *) wire [5:0] release_s2;
    assign release_s2[0]=&release_s1[3:0];
    assign release_s2[1]=&release_s1[7:4];
    assign release_s2[2]=&release_s1[11:8];
    assign release_s2[3]=&release_s1[15:12];
    assign release_s2[4]=&release_s1[19:16];
    assign release_s2[5]=&release_s1[20:20];
    (* syn_keep=1 *) wire [1:0] release_s3;
    assign release_s3[0]=&release_s2[3:0];
    assign release_s3[1]=&release_s2[5:4];
    (* syn_keep=1 *) wire [0:0] release_s4;
    assign release_s4[0]=&release_s3[1:0];
    wire release_match=release_s4[0];

    wire command_intrinsic_bad=(owner_cmd_op>RELEASE)
        || !reference_schema_valid(owner_cmd_producer,owner_cmd_job,
            owner_cmd_reference_bundle,owner_cmd_reference_available,
            owner_cmd_reference_valid);
    wire command_state_bad=((owner_cmd_op==ACQUIRE) && owner_valid_q)
        || ((owner_cmd_op==RELEASE) && (!owner_valid_q || !release_match
            || (!armed_q && !raw_drain)));
    wire held_command_bad=armed_q && (!owner_cmd_valid || !snapshot_match
        || !owner_cmd_registry_valid || !owner_cmd_quiescent
        || !owner_cmd_reference_valid || !raw_drain);
    wire retained_schema_bad=owner_valid_q
        && !reference_schema_valid(owner_producer_q,owner_job_q,
            owner_reference_bundle_q,owner_reference_available_q,
            owner_reference_valid_q);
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
    wire o8=private_run && raw_candidate_rsp_valid
        && (!owner_valid_q || !publication_matches || !raw_head_kind_matches
            || (raw_rsp_metadata[63:32]!=published_context_q)
            || (raw_rsp_metadata[95:64]!=published_destination_q)
            || (raw_rsp_metadata[189:182]!=published_channels_q)
            || (raw_rsp_metadata[181:166]!=published_plane_q));
    wire o9=private_run && mac_coherence_fault;
    wire o10=private_run && raw_mac_out_valid && (|mac_out_error);
    assign owner_obs_W=w1||w2||w3||w4||w5||w6||w7||w8;
    assign owner_obs_O=o8||o9||o10;

    // Current causes terminate semantic work, but do not fan back into child
    // valid/capacity/validator/current-owner selection. Registered F/stickies
    // stop private work on later cycles. No current resolver is a cause input.
    wire effective_kill=guard_failed || guard_kill
        || owner_sticky_q || rq_obs_local_sticky
        || owner_obs_W || owner_obs_O || rq_obs_W || rq_obs_O;
    wire registered_stop=guard_failed || owner_sticky_q;
    wire owner_ack=owner_cmd_valid && owner_cmd_ready;
    wire arm_command=private_run && !effective_kill && !armed_q
        && owner_cmd_valid && !command_intrinsic_bad && !command_state_bad
        && owner_cmd_registry_valid && owner_cmd_quiescent && raw_drain;
    wire candidate_owner_ready=private_run && armed_q;
    assign owner_cmd_ready=candidate_owner_ready && !effective_kill;

    assign candidate_mac_ctx_ready=private_run && select_conv && raw_mac_ctx_ready;
    assign candidate_mac_in_ready=private_run && select_conv
        && fresh_mac_q && raw_mac_in_ready;
    assign candidate_mac_out_valid=private_run && select_conv && raw_mac_out_valid;
    assign mac_ctx_ready=candidate_mac_ctx_ready && !effective_kill;
    assign mac_in_ready=candidate_mac_in_ready && !effective_kill;
    assign mac_out_valid=candidate_mac_out_valid && !effective_kill;
    wire mac_context_ack=mac_ctx_valid && mac_ctx_ready;
    wire context_ack=ctx_valid && ctx_ready;
    wire context_owner_matches=owner_valid_q && (ctx_producer==owner_producer_q);
    assign candidate_ctx_ready=private_run && context_owner_matches
        && raw_candidate_ctx_ready;
    assign ctx_ready=candidate_ctx_ready && !effective_kill;
    wire serial_context_idle=!mac_busy && (rq_credits_used==3'd0)
        && selected_join_drained && !mac_ctx_valid && !mac_in_valid
        && !owner_cmd_valid && !armed_q;

    // Original raw RQ head is broadcast. Only registered owner selects validity
    // and raw sink capacity. Neither head validation nor public ACK is capacity.
    wire selected_rsp_ready=(select_conv && conv_rq_rsp_ready)
        || (select_add && add_rq_rsp_ready) || (select_lif && lif_rq_rsp_ready);
    assign conv_rq_candidate_req_ready=private_run && select_conv
        && publication_matches && raw_candidate_req_ready;
    assign conv_rq_req_ready=conv_rq_candidate_req_ready && !effective_kill;
    assign conv_rq_candidate_rsp_valid=select_conv && raw_candidate_rsp_valid;
    assign conv_rq_rsp_valid=rst_n && conv_rq_candidate_rsp_valid && !effective_kill;
    assign conv_rq_rsp_metadata=raw_rsp_metadata;
    assign conv_rq_rsp_payload=raw_rsp_payload;
    assign conv_rq_rsp_error=raw_rsp_error;
    assign add_rq_candidate_req_ready=private_run && select_add
        && publication_matches && raw_candidate_req_ready;
    assign add_rq_req_ready=add_rq_candidate_req_ready && !effective_kill;
    assign add_rq_candidate_rsp_valid=select_add && raw_candidate_rsp_valid;
    assign add_rq_rsp_valid=rst_n && add_rq_candidate_rsp_valid && !effective_kill;
    assign add_rq_rsp_metadata=raw_rsp_metadata;
    assign add_rq_rsp_payload=raw_rsp_payload;
    assign add_rq_rsp_error=raw_rsp_error;
    assign lif_rq_candidate_req_ready=private_run && select_lif
        && publication_matches && raw_candidate_req_ready;
    assign lif_rq_req_ready=lif_rq_candidate_req_ready && !effective_kill;
    assign lif_rq_candidate_rsp_valid=select_lif && raw_candidate_rsp_valid;
    assign lif_rq_rsp_valid=rst_n && lif_rq_candidate_rsp_valid && !effective_kill;
    assign lif_rq_rsp_metadata=raw_rsp_metadata;
    assign lif_rq_rsp_payload=raw_rsp_payload;
    assign lif_rq_rsp_error=raw_rsp_error;
    wire [1:0] selected_req_kind=select_conv ? conv_rq_req_kind
        : select_add ? add_rq_req_kind : select_lif ? lif_rq_req_kind : 2'd0;
    wire [31:0] selected_req_transaction_tag=
          ({32{select_conv}} & conv_rq_req_transaction_tag)
        | ({32{select_add}} & add_rq_req_transaction_tag)
        | ({32{select_lif}} & lif_rq_req_transaction_tag);
    wire [31:0] selected_req_source_tag=select_conv ? conv_rq_req_source_tag
        : select_add ? add_rq_req_source_tag : select_lif ? lif_rq_req_source_tag : 32'd0;
    wire [11:0] selected_req_lane_mask=select_conv ? conv_rq_req_lane_mask
        : select_add ? add_rq_req_lane_mask : select_lif ? lif_rq_req_lane_mask : 12'd0;
    wire [15:0] selected_req_pixel_index=select_conv ? conv_rq_req_pixel_index
        : select_add ? add_rq_req_pixel_index : select_lif ? lif_rq_req_pixel_index : 16'd0;
    wire [7:0] selected_req_channel_base=select_conv ? conv_rq_req_channel_base
        : select_add ? add_rq_req_channel_base : select_lif ? lif_rq_req_channel_base : 8'd0;
    wire [383:0] selected_req_acc=select_conv ? conv_rq_req_acc
        : select_add ? add_rq_req_acc : select_lif ? lif_rq_req_acc : 384'd0;
    wire [287:0] selected_req_multiplier=select_conv ? conv_rq_req_multiplier
        : select_add ? add_rq_req_multiplier : select_lif ? lif_rq_req_multiplier : 288'd0;
    wire [71:0] selected_req_shift=select_conv ? conv_rq_req_shift
        : select_add ? add_rq_req_shift : select_lif ? lif_rq_req_shift : 72'd0;
    wire [11:0] selected_req_relu=select_conv ? conv_rq_req_relu
        : select_add ? add_rq_req_relu : select_lif ? lif_rq_req_relu : 12'd0;
    wire [11:0] selected_req_source_error=select_conv ? conv_rq_req_source_error
        : select_add ? add_rq_req_source_error : select_lif ? lif_rq_req_source_error : 12'd0;

    wire rq_in_valid, rq_in_ready, rq_out_valid, rq_out_ready;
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

    eits_compute_array u_array (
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
        .rq_coherence_fault(rq_coherence_fault)
    );

    eits_rq_transaction_shim_guarded #(.GLOBAL_GUARD(1'b1)) u_rq_transport (
        .clk(clk), .rst_n(rst_n),
        .mac_idle(serial_context_idle), .producer_join_idle(selected_join_drained),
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
        .req_shift(selected_req_shift), .req_relu(selected_req_relu),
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
        .guard_failed(registered_stop), .guard_kill(effective_kill),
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

    // Current record: W before O, ascending code in each class. Owner bit is
    // field availability, never proof a literal offending packet belongs here.
    // First-record capture, class4 subordering and command-extension retention
    // belong to the external M67 parent; there is no silent local resolver.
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
                ? owner_cmd_tag : command_snapshot_q[550:519];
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
            // The array suppresses valid on partial/tag/control/sticky fault.
            // Neither the literal lane0 tag nor lane errors certify a result.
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

    // Preserve the whole literal malformed packet, including unavailable raw
    // fields and disagreeing job/bundle.job. This is evidence, NOT a qualified
    // reference bundle. Withdrawal uses the unaccepted pending arm snapshot.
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
            owner_obs_command_op=command_snapshot_q[682:681];
            owner_obs_command_producer=command_snapshot_q[680:679];
            owner_obs_command_numeric_lease=command_snapshot_q[678:615];
            owner_obs_command_job=command_snapshot_q[614:551];
            owner_obs_command_tag=command_snapshot_q[550:519];
            owner_obs_command_registry_valid=1'b1;
            owner_obs_command_quiescent=1'b1;
            owner_obs_command_reference_bundle=command_snapshot_q[518:7];
            owner_obs_command_reference_available=command_snapshot_q[6:0];
            owner_obs_command_reference_valid=1'b1;
        end
    end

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
    always @(posedge clk) begin
        if (!rst_n) begin
            owner_valid_q<=1'b0;
            owner_reference_valid_q<=1'b0;
            owner_producer_q<=CONV;
            armed_q<=1'b0;
            published_valid_q<=1'b0;
            published_producer_q<=CONV;
            fresh_mac_q<=1'b0;
        end else if (private_run && !effective_kill) begin
            if (owner_ack) begin
                armed_q<=1'b0;
                published_valid_q<=1'b0;
                fresh_mac_q<=1'b0;
                if (owner_cmd_op==ACQUIRE) begin
                    owner_valid_q<=1'b1;
                    owner_producer_q<=owner_cmd_producer;
                    owner_numeric_lease_q<=owner_cmd_numeric_lease;
                    owner_job_q<=owner_cmd_job;
                    owner_command_tag_q<=owner_cmd_tag;
                    owner_reference_bundle_q<=owner_cmd_reference_bundle;
                    owner_reference_available_q<=owner_cmd_reference_available;
                    owner_reference_valid_q<=owner_cmd_reference_valid;
                end else begin
                    owner_valid_q<=1'b0;
                end
            end else begin
                if (arm_command) begin
                    command_snapshot_q<=command_bits;
                    armed_q<=1'b1;
                end
                if (context_ack) begin
                    published_valid_q<=1'b1;
                    published_producer_q<=ctx_producer;
                    published_context_q<=ctx_context_tag;
                    published_destination_q<=ctx_destination_lease_tag;
                    published_channels_q<=ctx_channels;
                    published_plane_q<=ctx_plane_elements;
                end
                if (mac_context_ack)
                    fresh_mac_q<=1'b1;
            end
        end
    end
endmodule
