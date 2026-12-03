// C3 M149: ordered overlapped CONV tile x OC12 controller, always F/K guarded.
// Frozen M1B145 chapter SHA256:
// 2b20c8b7fba110b5a5b694d768d3faa065aad398732b0e40db22e3c31ac5452c
// M1B150 clarification SHA256:
// dbee928b683709bee1d7182d564f77e9a9fcbd99605bbb832fd287e099cbf03b
// M1B152 lifetime clarification SHA256:
// 6bfa2ca594be65a3f69ac1bbad6ac99d6638d191a94ab57baf4149894d7a423e
// M1B155 unconditional lifetime invariant SHA256:
// dcd67a812350ad15f1b731931ea7c5fb4ec1d84faf36d328ab0b3d7d142cdef2
// M1B160 packed-S1 PLAN selector amendment SHA256:
// 469c94d18a1680b2cedd36c7b37a3ca4db5728985cb836d8ef749a42d535a637
// M1B161 full512 combinational reference tree SHA256:
// 11739d9826db5426cb4cca1858b67c1ac3d34b03ee67113bff894cb9953267e0
// M1B163 full335 combinational accepted-output descriptor tree SHA256:
// 1d1066ae1f04fd42630da6742a64b73c714f3d29040826ab87af3760f99a578b
// M1B164 descriptor alias strict-lint disposition SHA256:
// 2d4d76c28be8d9c6f182bd6e34e3012e619586fe2ed25eef3bc0cc67c2cc00b3
// R18C private comparison operand amendment SHA256:
// 1b013ca21b57bda78fafc15cd3777760cf74886384072eb2ac6b10a921c1589d
// One immutable command and finite control cursors; no child instance,
// numerical helper, payload stage/FIFO, or per-pixel association ring.
// Parent owns registry/native PLAN proofs, source patch, resident weights,
// exclusive reservations, output claim, backend retirement and quarantine.
// Candidate capacities/private requests never depend on current K or matches.
// First K freezes all semantic state; failed sessions require common reset.
// Reset clears control validity only and does not erase command/payload bytes.
// Static source is not functional, service, timing, power or whole-chip signoff.
module eits_p10_conv_tile_controller #(
    parameter CMD_PASS_THROUGH = 1'b0,
    parameter ENABLE_OBS = 1'b1,
    parameter TRUSTED_BUS = 1'b0,
    parameter PASSTHROUGH_ACT = 1'b0
) (
    input wire clk,
    input wire rst_n,
    input wire guard_failed,
    input wire guard_kill,
    input wire cmd_valid,
    output wire cmd_ready,
    output wire candidate_cmd_ready,
    input wire [3311:0] cmd_config,
    input wire cmd_registry_valid,
    input wire plan_valid,
    output wire plan_ready,
    output wire candidate_plan_ready,
    input wire [284:0] plan_record,
    input wire plan_certified,
    input wire [135:0] source_pool_status,
    input wire [142:0] weight_binding,
    input wire [532:0] output_binding,
    input wire weight_read_reserved,
    input wire output_fill_reserved,
    input wire numeric_command_registry_valid,
    input wire numeric_command_quiescent,
    output wire src_ctl_valid,
    input wire src_ctl_ready,
    input wire src_candidate_ctl_ready,
    output wire [238:0] src_ctl_record,
    input wire src_ctl_rsp_valid,
    input wire src_candidate_ctl_rsp_valid,
    output wire src_ctl_rsp_ready,
    input wire [164:0] src_ctl_rsp_record,
    output wire src_dense_valid,
    input wire src_dense_ready,
    input wire src_candidate_dense_ready,
    output wire [205:0] src_dense_record,
    input wire src_rsp_valid,
    input wire src_candidate_rsp_valid,
    output wire src_rsp_ready,
    input wire [1873:0] src_rsp_record,
    output wire wt_rd_valid,
    input wire wt_rd_ready,
    input wire wt_candidate_rd_ready,
    output wire [105:0] wt_rd_record,
    input wire wt_rsp_valid,
    input wire wt_candidate_rsp_valid,
    output wire wt_rsp_ready,
    input wire [1645:0] wt_rsp_record,
    output wire num_owner_cmd_valid,
    input wire num_owner_cmd_ready,
    output wire [1:0] num_owner_cmd_op,
    output wire [1:0] num_owner_cmd_producer,
    output wire [63:0] num_owner_cmd_numeric_lease,
    output wire [63:0] num_owner_cmd_job,
    output wire [31:0] num_owner_cmd_tag,
    output wire num_owner_cmd_registry_valid,
    output wire num_owner_cmd_quiescent,
    output wire [511:0] num_owner_cmd_reference_bundle,
    output wire [6:0] num_owner_cmd_reference_available,
    output wire num_owner_cmd_reference_valid,
    input wire [682:0] num_owner_status,
    input wire [90:0] num_publication,
    input wire num_mac_fresh,
    input wire [2:0] num_rq_credits,
    output wire conv_join_drained,
    output wire num_ctx_valid,
    input wire num_ctx_ready,
    output wire [1:0] num_ctx_producer,
    output wire [31:0] num_ctx_context_tag,
    output wire [31:0] num_ctx_destination_lease_tag,
    output wire [7:0] num_ctx_channels,
    output wire [15:0] num_ctx_plane_elements,
    input wire num_candidate_ctx_ready,
    output wire num_rq_upstream_fault,
    output wire num_mac_ctx_valid,
    input wire num_mac_ctx_ready,
    output wire [383:0] num_mac_ctx_bias,
    output wire num_mac_in_valid,
    input wire num_mac_in_ready,
    output wire [1535:0] num_mac_in_activation,
    output wire [1535:0] num_mac_in_weight,
    output wire num_mac_in_first,
    output wire num_mac_in_last,
    output wire [31:0] num_mac_in_tag,
    input wire num_mac_out_valid,
    output wire num_mac_out_ready,
    input wire [383:0] num_mac_out_acc,
    input wire [11:0] num_mac_out_error,
    input wire [383:0] num_mac_out_lane_tag,
    input wire [31:0] num_mac_out_tag,
    input wire num_mac_busy,
    input wire num_mac_coherence_fault,
    input wire num_candidate_mac_ctx_ready,
    input wire num_candidate_mac_in_ready,
    input wire num_candidate_mac_out_valid,
    output wire num_conv_rq_req_valid,
    input wire num_conv_rq_req_ready,
    input wire num_conv_rq_candidate_req_ready,
    output wire [1:0] num_conv_rq_req_kind,
    output wire [31:0] num_conv_rq_req_transaction_tag,
    output wire [31:0] num_conv_rq_req_source_tag,
    output wire [11:0] num_conv_rq_req_lane_mask,
    output wire [15:0] num_conv_rq_req_pixel_index,
    output wire [7:0] num_conv_rq_req_channel_base,
    output wire [383:0] num_conv_rq_req_acc,
    output wire [287:0] num_conv_rq_req_multiplier,
    output wire [71:0] num_conv_rq_req_shift,
    output wire [11:0] num_conv_rq_req_relu,
    output wire [11:0] num_conv_rq_req_source_error,
    input wire num_conv_rq_candidate_rsp_valid,
    input wire num_conv_rq_rsp_valid,
    output wire num_conv_rq_rsp_ready,
    input wire [189:0] num_conv_rq_rsp_metadata,
    input wire [383:0] num_conv_rq_rsp_payload,
    input wire [11:0] num_conv_rq_rsp_error,
    output wire out_write_valid,
    input wire out_write_ready,
    input wire out_candidate_write_ready,
    output wire [723:0] out_write_record,
    output wire weight_retire_valid,
    output wire candidate_weight_retire_valid,
    input wire weight_retire_ready,
    output wire [287:0] weight_retire_record,
    output wire done_valid,
    output wire candidate_done_valid,
    input wire done_ready,
    output wire [148:0] done_record,
    output wire [3311:0] retained_command,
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
    input wire resolved_reference_valid,
    input wire [6:0] resolved_reference_available,
    input wire [511:0] resolved_reference_bundle,
    output wire obs_reference_valid,
    output wire [6:0] obs_reference_available,
    output wire [511:0] obs_reference_bundle,
    output reg obs_command_valid,
    output reg [3311:0] obs_command_config,
    output reg obs_plan_valid,
    output reg [284:0] obs_plan_record
);
    localparam [4:0] IDLE=5'd0, WAIT_NUM_PERMIT=5'd1,
        NUM_ACQUIRE=5'd2, RQ_CTX=5'd3, MAC_CTX=5'd4,
        SRC_BIND=5'd5, SRC_BIND_REPLY=5'd6, SRC_START=5'd7,
        SRC_START_REPLY=5'd8, RUN=5'd9, DRAIN=5'd10,
        SRC_DONE_REPLY=5'd11, SRC_RELEASE=5'd12,
        SRC_RELEASE_REPLY=5'd13, WEIGHT_RETIRE=5'd14,
        WAIT_NUM_RELEASE_PERMIT=5'd15, NUM_RELEASE=5'd16, DONE=5'd17;
    localparam [1:0] DENSE=2'd0, DW=2'd1, STEM=2'd2, OCR=2'd3;
    reg [4:0] phase_q;
    reg local_sticky_q, command_valid_q, numeric_owned_q;
    reg source_live_q, weight_live_q;
    reg rq_published_q, mac_bias_q, source_started_q;
    wire [3311:0] command_q;
    reg [15:0] s_issue_q, w_issue_q, m_issue_q;
    reg [7:0] m_result_q, wr_q, input_pixel_q;
    reg [5:0] s_k_q, w_k_q, m_k_q;
    reg [4:0] input_x_q, result_x_q, write_x_q;
    reg [3:0] input_y_q, result_y_q, write_y_q;
    reg [15:0] result_global_q, write_global_q;
    reg [15:0] input_limit_q;
    reg [12:0] useful_bytes_q;
    reg        s_lt_limit_q, w_lt_limit_q, m_lt_limit_q;
    reg        s_eq_limit_q, w_eq_limit_q, m_eq_limit_q;
    reg        s_p1_lt_limit_q, w_p1_lt_limit_q, m_p1_lt_limit_q;
    reg        m_p1_eq_limit_q;
    reg        w_lt_s_q, m_lt_s_q, m_lt_w_q, m_eq_s_q, m_eq_w_q;
    reg        wr_eq_m_res_q;

    // Canonical M67 reference schema. Physical leases are distinct fields.
    function [511:0] canonical_reference;
        input [511:0] bundle;
        input [6:0] available;
        reg [31:0] unused_reserved_reference;
        begin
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
    function [3:0] channel_groups;
        input [15:0] channels;
        reg [7:0] ch;
        reg c1, c2, c3, c4, c5, c6, c7, c8, c9, c10;
        reg g1, g2, g3, g4, g5, g6, g7, g8, g9, g10, g11;
        begin
            ch = (|channels[15:8]) ? 8'd255 : channels[7:0];
            c1  = (ch > 8'd12);  c2  = (ch > 8'd24);
            c3  = (ch > 8'd36);  c4  = (ch > 8'd48);
            c5  = (ch > 8'd60);  c6  = (ch > 8'd72);
            c7  = (ch > 8'd84);  c8  = (ch > 8'd96);
            c9  = (ch > 8'd108); c10 = (ch > 8'd120);
            g1  = !c1;         g2  = c1  && !c2;  g3  = c2  && !c3;  g4  = c3  && !c4;
            g5  = c4  && !c5;  g6  = c5  && !c6;  g7  = c6  && !c7;  g8  = c7  && !c8;
            g9  = c8  && !c9;  g10 = c9  && !c10; g11 = c10;
            channel_groups = {
                (g8 || g9 || g10 || g11),
                (g4 || g5 || g6  || g7),
                (g2 || g3 || g6  || g7  || g10 || g11),
                (g1 || g3 || g5  || g7  || g9  || g11)
            };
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

    (* syn_keep = 1 *) wire P     = rst_n && !guard_failed && !local_sticky_q;
    (* syn_keep = 1 *) wire P_out = rst_n && !guard_failed && !local_sticky_q;
    (* syn_keep = 1 *) wire P_src = rst_n && !guard_failed && !local_sticky_q;
    (* syn_keep = 1 *) wire P_wt  = rst_n && !guard_failed && !local_sticky_q;
    (* syn_keep = 1 *) wire P_num = rst_n && !guard_failed && !local_sticky_q;
    wire data_run=(phase_q==RUN)||(phase_q==DRAIN);
    wire [334:0] c_desc=cmd_config[2555:2221];
    wire [15:0] c_channels=c_desc[87:72], c_base=c_desc[103:88];
    wire [15:0] c_h=c_desc[119:104], c_w=c_desc[135:120];
    wire [15:0] c_y=c_desc[151:136], c_x=c_desc[167:152];
    wire [15:0] c_th=c_desc[183:168], c_tw=c_desc[199:184];
    wire [8:0] c_t=c_desc[224:216];
    wire [1:0] c_format=c_desc[226:225], c_kind=cmd_config[1861:1860];
    wire [11:0] c_mask=c_desc[238:227];
    wire [15:0] c_cin=cmd_config[1739:1724];
    wire [6:0] c_k=cmd_config[1746:1740];
    wire [15:0] c_tail=cmd_config[1762:1747];
    wire [511:0] c_refs=cmd_config[607:96];
    wire [6:0] c_available=cmd_config[614:608];
    wire [3:0] c_groups=channel_groups(c_channels);
    wire [3:0] c_group=channel_group_index(c_base);
    wire [31:0] c_plane_wide={16'd0,c_h}*{16'd0,c_w};
    wire [8:0]  c_tile_prod9={5'd0,c_th[3:0]}*{4'd0,c_tw[4:0]};
    wire [15:0] c_inputs={7'd0,c_t}*{9'd0,c_k};
    wire [10:0] c_group_rows = {7'd0, c_groups} * {4'd0, c_k};
    function wrow_bad_fn;
        input [10:0] wr_val;
        input [9:0]  exp_wrows;
        begin
            wrow_bad_fn = wr_val[10] || (wr_val[9] && (|wr_val[8:0]))
                          || (|(wr_val[9:0] ^ exp_wrows));
        end
    endfunction
    wire [9:0] c_exp_wrows = cmd_config[1713:1704];
    wire c_wrows_bad = (c_groups == 4'd0) || (c_groups > 4'd11)
                     || wrow_bad_fn(c_group_rows, c_exp_wrows);
    wire [10:0] c_row_base={7'd0,c_group}*{4'd0,c_k};
    wire [10:0] c_last_row={1'b0,cmd_config[1723:1714]}+{4'd0,c_k}-11'd1;
    wire [16:0] c_cin_plus={1'b0,c_cin}+17'd15;
    wire [12:0] c_dense_k=c_cin_plus[16:4];
    wire [3:0] unused_c_cin_round_low=c_cin_plus[3:0];
    wire [31:0] c_first_global={16'd0,c_y}*{16'd0,c_w}+{16'd0,c_x};
    wire [32:0] c_mac_end={1'b0,cmd_config[1930:1899]}+{24'd0,c_t}-33'd1;
    wire [32:0] c_rq_end={1'b0,cmd_config[1962:1931]}+{24'd0,c_t}-33'd1;
    wire [32:0] c_weight_end={1'b0,cmd_config[1994:1963]}+{17'd0,c_inputs}-33'd1;
    wire [32:0] c_source_end=(c_kind==DENSE)
        ? ({1'b0,cmd_config[2026:1995]}+{17'd0,c_inputs}-33'd1)
        : ({1'b0,cmd_config[1893:1862]}+{24'd0,c_t}-33'd1);
    wire [127:0] unused_validated_tag_low={c_mac_end[31:0],c_rq_end[31:0],
        c_weight_end[31:0],c_source_end[31:0]};
    wire [15:0] unused_validated_first_global_high=c_first_global[31:16];
    wire [15:0] c_live_channels=c_channels-c_base;
    wire [4:0]  c_live_count=(c_live_channels>=16'd12)?5'd12:c_live_channels[4:0];
    wire [12:0] c_useful_bytes=({5'd0,c_desc[223:216]}*{8'd0,c_live_count})<<((c_format==2'd0)?2'd0:2'd2);
    wire [11:0] c_expected_mask;
    wire [15:0] c_expected_tail;
    wire [11:0] c_numeric_bad;
    genvar lane;
    generate for (lane=0; lane<12; lane=lane+1) begin : g_cmd_lane
        localparam [4:0] LANE=lane;
        assign c_expected_mask[lane]=(LANE < c_live_count);
        assign c_numeric_bad[lane]=
            (!c_mask[lane] && (|cmd_config[2556+32*lane +: 32]))
            || ((c_format==2'd1 || !c_mask[lane])
                && ((|cmd_config[2940+24*lane +: 24])
                    || (|cmd_config[3228+6*lane +: 6])
                    || cmd_config[3300+lane]))
            || ((c_format==2'd0 && c_mask[lane])
                && (&cmd_config[3228+6*lane+3 +: 3]));
    end endgenerate
    genvar tap;
    // The four-bit remainder cannot exceed tap15; full-prefix case sets it.
    assign c_expected_tail[15]=(c_cin[3:0]==4'd0);
    generate for (tap=0; tap<15; tap=tap+1) begin : g_cmd_tail
        localparam [3:0] TAP=tap;
        assign c_expected_tail[tap]=(c_cin[3:0]==4'd0)
            || (c_cin[3:0]>TAP);
    end endgenerate
    wire c_ref_bad=!cmd_config[615]
        || !(c_available==7'h57 || c_available==7'h77)
        || !(&(~(c_refs ^ canonical_reference(c_refs,c_available))))
        || !(&(~(c_refs[159:96] ^ cmd_config[63:0])))
        || (c_available[5] && !(&(~(c_refs[447:352] ^ c_refs[95:0]))))
        || !(&(~(c_refs[479:448] ^ cmd_config[2220:2189])));
    wire c_geometry_bad=(c_channels==16'd0) || c_channels>16'd128
        || c_group==4'd15 || c_base>=c_channels || !(&(~(c_mask ^ c_expected_mask)))
        || (c_h==16'd0) || (c_w==16'd0) || !(|c_plane_wide)
        || c_plane_wide>32'd61440 || !(&(~(c_plane_wide ^ {16'd0,c_desc[215:200]})))
        || c_y[15] || c_x[15] || c_y>=c_h || c_x>=c_w
        || (c_th==16'd0) || c_th>16'd8 || (c_tw==16'd0) || c_tw>16'd16
        || !(|c_tile_prod9) || c_tile_prod9>9'd128
        || !(&(~(c_tile_prod9 ^ c_t)))
        || ({1'b0,c_y}+{1'b0,c_th}>{1'b0,c_h})
        || ({1'b0,c_x}+{1'b0,c_tw}>{1'b0,c_w})
        || c_format>2'd1 || cmd_config[2092:2091]>2'd1
        || !(&(~(cmd_config[2058:2027] ^ c_desc[270:239])))
        || !(&(~(cmd_config[2090:2059] ^ c_desc[302:271])));
    wire c_dense_bad=(c_cin==16'd0) || c_cin>16'd128
        || !(&(~({6'd0,c_k} ^ c_dense_k))) || !(&(~(c_tail ^ c_expected_tail)))
        || (|cmd_config[1893:1862]) || (|cmd_config[1897:1894]);
    wire c_dw_bad=!(&(~(c_cin ^ c_channels))) || c_k!=7'd1 || !(&(~(c_tail ^ 16'h01ff)))
        || (|cmd_config[1898:1896]) || (|cmd_config[2026:1995]);
    wire c_stem_bad=(cmd_config[1896]
            ? (c_cin!=16'd1 || c_k!=7'd1 || !(&(~(c_tail ^ 16'h01ff))))
            : (c_cin!=16'd3 || c_k!=7'd2 || !(&(~(c_tail ^ 16'h07ff)))))
        || c_th!=16'd8 || c_tw!=16'd16 || c_t!=9'd128
        || cmd_config[1894] || cmd_config[1895] || cmd_config[1897]
        || cmd_config[1898] || (|cmd_config[2026:1995]);
    wire c_ocr_bad=c_cin!=16'd128 || c_k!=7'd40 || !(&(~(c_tail ^ 16'hffff)))
        || c_th!=16'd1 || c_tw!=(cmd_config[1897]?16'd8:16'd16)
        || (|cmd_config[1896:1894]) || cmd_config[1898]
        || (|cmd_config[2026:1995]);
    wire c_profile_bad=(c_kind==DENSE && c_dense_bad)
        || (c_kind==DW && c_dw_bad) || (c_kind==STEM && c_stem_bad)
        || (c_kind==OCR && c_ocr_bad);
    wire c_weight_tag_late_bad = !(|c_inputs) || (c_inputs > 16'd5120)
        || c_weight_end[32] || c_source_end[32]
        || !(&(~(c_row_base ^ {1'b0,cmd_config[1723:1714]})));
    wire c_count_tag_fast_bad=(c_k==7'd0)
        || c_last_row>={1'b0,cmd_config[1713:1704]}
        || c_mac_end[32] || (c_format==2'd0 && c_rq_end[32]);
    wire c_count_tag_bad=c_count_tag_fast_bad || c_weight_tag_late_bad;
    wire c_wt_late_eff = TRUSTED_BUS ? 1'b0 : c_weight_tag_late_bad;
    wire c_intrinsic_fast_bad = TRUSTED_BUS ? 1'b0 : (c_ref_bad || c_geometry_bad || c_profile_bad
        || c_count_tag_fast_bad || c_wrows_bad || (|c_numeric_bad));
    wire c_intrinsic_bad = TRUSTED_BUS ? 1'b0 : (c_intrinsic_fast_bad || c_wt_late_eff);

    wire [334:0] desc=command_q[2555:2221];
    wire [15:0] channels=desc[87:72], channel_base=desc[103:88];
    wire [15:0] plane_width=desc[135:120], tile_h=desc[183:168], tile_w=desc[199:184];
    wire [7:0] total_pixels=desc[223:216]; // Valid T=128 is retained in bit7.
    wire [6:0] k_blocks=command_q[1746:1740];
    wire [15:0] input_limit=input_limit_q;
    wire [11:0] lane_mask=desc[238:227];
    wire [1:0] kind=command_q[1861:1860];
    wire dense=kind==DENSE;
    wire quant=desc[226:225]==2'd0;
    wire [63:0] job=command_q[63:0];
    wire pool=command_q[1763];
    wire [63:0] source_lease=command_q[1827:1764];
    wire [31:0] source_corr=command_q[1859:1828];
    wire [31:0] ctx=command_q[2058:2027], dst=command_q[2090:2059];
    wire [31:0] mac_base=command_q[1930:1899], rq_base=command_q[1962:1931];
    wire [31:0] weight_base=command_q[1994:1963], dense_base=command_q[2026:1995];
    wire [15:0] last_k_mask=command_q[1762:1747];
    wire [7:0] completed_pixels=m_eq_limit_q?total_pixels:input_pixel_q;
    wire [15:0] input_ordinal=m_issue_q;
    wire [15:0] input_raster_ordinal={8'd0,input_pixel_q};
    wire [15:0] result_raster_ordinal=(m_result_q==total_pixels)?({8'd0,total_pixels}-16'd1):{8'd0,m_result_q};
    wire [15:0] write_raster_ordinal=(wr_q==total_pixels)?({8'd0,total_pixels}-16'd1):{8'd0,wr_q};
    wire [31:0] result_raster_global={16'd0,result_global_q};
    wire [31:0] write_raster_global={16'd0,write_global_q};
    wire [16:0] row_step={1'b0,plane_width}-{1'b0,tile_w}+17'd1;
    wire unused_validated_row_step_carry=row_step[16];
    wire [12:0] useful_bytes=useful_bytes_q;

    wire c_pool=cmd_config[1763];
    wire [63:0] c_pool_generation=c_pool?source_pool_status[135:72]:source_pool_status[71:8];
    wire [63:0] live_pool_generation=pool?source_pool_status[135:72]:source_pool_status[71:8];
    wire c_pool_gen_eq;
    wire c_wt_id_eq;
    wire c_out_eq_lo;
    wire c_out_eq_hi;
    wire src_lease_eq;
    wire wt_id_eq;
    wire out_eq_lo;
    wire out_eq_hi;
    wire c_source_match;
    wire c_weight_match;
    wire c_output_match;
    wire source_match;
    wire weight_match;
    wire output_descriptor_equal;
    wire output_match;
    generate
        if (CMD_PASS_THROUGH) begin : g_cmd_eq_shared
            // CMD_PASS_THROUGH=1 aliases command_q directly to cmd_config, so
            // live match checks reuse the accept comparators.
            eits_p10_tc_eq64_lut u_eq_c_pool_gen (.a(c_pool_generation),      .b(cmd_config[1827:1764]), .eq(c_pool_gen_eq));
            eits_p10_tc_eq64_lut u_eq_c_wt_id    (.a(weight_binding[142:79]), .b(cmd_config[1639:1576]), .eq(c_wt_id_eq));
            eits_p10_tc_eq64_lut u_eq_c_out_lo   (.a(output_binding[69:6]),   .b(cmd_config[2156:2093]), .eq(c_out_eq_lo));
            eits_p10_tc_eq64_lut u_eq_c_out_hi   (.a(output_binding[133:70]), .b(cmd_config[63:0]),      .eq(c_out_eq_hi));
            assign src_lease_eq = c_pool_gen_eq;
            assign wt_id_eq     = c_wt_id_eq;
            assign out_eq_lo    = c_out_eq_lo;
            assign out_eq_hi    = c_out_eq_hi;
            assign c_source_match = source_pool_status[{7'd0,c_pool}]
                && !source_pool_status[2+c_pool] && source_pool_status[4+c_pool]
                && source_pool_status[6+c_pool] && c_pool_gen_eq;
            assign c_weight_match = weight_binding[2:0]==3'd3 && weight_binding[3]
                && (&(~(weight_binding[35:4] ^ cmd_config[1671:1640])))
                && (&(~(weight_binding[67:36] ^ cmd_config[1703:1672]))) && weight_binding[68]
                && weight_binding[78:69]==cmd_config[1713:1704]
                && c_wt_id_eq && weight_read_reserved;
            assign output_descriptor_equal = TRUSTED_BUS ? 1'b1 : &(~(output_binding[532:198] ^ c_desc));
            wire output_common_match = output_binding[1:0]==2'd2
                && c_out_eq_lo && c_out_eq_hi
                && (&(~(output_binding[165:134] ^ cmd_config[2188:2157])))
                && (&(~(output_binding[197:166] ^ cmd_config[2220:2189])))
                && output_descriptor_equal && output_fill_reserved;
            assign c_output_match = output_common_match && output_binding[5:2]==4'd2;
            assign source_match   = c_source_match;
            assign weight_match   = c_weight_match;
            assign output_match   = output_common_match
                && output_binding[5:2]==((wr_q<total_pixels)?4'd2:4'd3);
        end else begin : g_cmd_eq_sep
            eits_p10_tc_eq64_lut u_eq_c_pool_gen (.a(c_pool_generation),      .b(cmd_config[1827:1764]), .eq(c_pool_gen_eq));
            eits_p10_tc_eq64_lut u_eq_c_wt_id    (.a(weight_binding[142:79]), .b(cmd_config[1639:1576]), .eq(c_wt_id_eq));
            eits_p10_tc_eq64_lut u_eq_c_out_lo   (.a(output_binding[69:6]),   .b(cmd_config[2156:2093]), .eq(c_out_eq_lo));
            eits_p10_tc_eq64_lut u_eq_c_out_hi   (.a(output_binding[133:70]), .b(cmd_config[63:0]),      .eq(c_out_eq_hi));
            eits_p10_tc_eq64_lut u_eq_src_lease  (.a(live_pool_generation),   .b(source_lease),          .eq(src_lease_eq));
            eits_p10_tc_eq64_lut u_eq_wt_id      (.a(weight_binding[142:79]), .b(command_q[1639:1576]),  .eq(wt_id_eq));
            eits_p10_tc_eq64_lut u_eq_out_lo     (.a(output_binding[69:6]),   .b(command_q[2156:2093]),  .eq(out_eq_lo));
            eits_p10_tc_eq64_lut u_eq_out_hi     (.a(output_binding[133:70]), .b(job),                   .eq(out_eq_hi));
            assign c_source_match = source_pool_status[{7'd0,c_pool}]
                && !source_pool_status[2+c_pool] && source_pool_status[4+c_pool]
                && source_pool_status[6+c_pool] && c_pool_gen_eq;
            assign c_weight_match = weight_binding[2:0]==3'd3 && weight_binding[3]
                && (&(~(weight_binding[35:4] ^ cmd_config[1671:1640])))
                && (&(~(weight_binding[67:36] ^ cmd_config[1703:1672]))) && weight_binding[68]
                && weight_binding[78:69]==cmd_config[1713:1704]
                && c_wt_id_eq && weight_read_reserved;
            assign c_output_match = output_binding[1:0]==2'd2 && output_binding[5:2]==4'd2
                && c_out_eq_lo
                && c_out_eq_hi
                && (&(~(output_binding[165:134] ^ cmd_config[2188:2157])))
                && (&(~(output_binding[197:166] ^ cmd_config[2220:2189])))
                && (&(~(output_binding[532:198] ^ c_desc))) && output_fill_reserved;
            assign source_match = source_pool_status[{7'd0,pool}] && !source_pool_status[2+pool]
                && source_pool_status[4+pool] && source_pool_status[6+pool]
                && src_lease_eq;
            assign weight_match = weight_binding[2:0]==3'd3 && weight_binding[3]
                && (&(~(weight_binding[35:4] ^ command_q[1671:1640])))
                && (&(~(weight_binding[67:36] ^ command_q[1703:1672]))) && weight_binding[68]
                && weight_binding[78:69]==command_q[1713:1704]
                && wt_id_eq && weight_read_reserved;
            // Preserve all 335 accepted descriptor bits via LUT4 XNOR-AND tree.
            assign output_descriptor_equal = TRUSTED_BUS ? 1'b1 : &(~(output_binding[532:198] ^ desc));
            assign output_match = output_binding[1:0]==2'd2
                && output_binding[5:2]==((wr_q<total_pixels)?4'd2:4'd3)
                && out_eq_lo
                && out_eq_hi
                && (&(~(output_binding[165:134] ^ command_q[2188:2157])))
                && (&(~(output_binding[197:166] ^ command_q[2220:2189])))
                && output_descriptor_equal && output_fill_reserved;
        end
    endgenerate
    // Keep every reference bit via LUT4 XNOR-AND tree (avoids 512-ALU carry chain).
    wire numeric_reference_equal = TRUSTED_BUS ? 1'b1 : &(~(num_owner_status[674:163] ^ command_q[607:96]));

    wire numeric_match=num_owner_status[0] && num_owner_status[2:1]==2'd0
        && (&(~(num_owner_status[66:3] ^ command_q[1447:1384])))
        && (&(~(num_owner_status[130:67] ^ job)))
        && (&(~(num_owner_status[162:131] ^ command_q[1479:1448])))
        && numeric_reference_equal
        && num_owner_status[681:675]==command_q[614:608]
        && num_owner_status[682]==command_q[615];
    wire publication_match=num_publication[0] && num_publication[2:1]==2'd0
        && (&(~(num_publication[34:3] ^ ctx))) && (&(~(num_publication[66:35] ^ dst)))
        && num_publication[74:67]==channels[7:0] && (&(~(num_publication[90:75] ^ desc[215:200])));

    // Accepted reservations define observation eligibility. A later owner may
    // reuse a retired source/read lease before this command's public DONE.
    wire source_live=source_live_q;
    wire weight_live=weight_live_q;
    wire output_live=command_valid_q;

    // This certificate reports exhausted actual references, including setup
    // and cleanup. It does not require IDLE or prohibit future unissued work.
    wire [7:0] comp_bit_eq = ~(m_result_q ^ (m_eq_limit_q ? total_pixels : input_pixel_q));
    wire       comp_px_eq  = (&comp_bit_eq[3:0]) && (&comp_bit_eq[7:4]);
    wire conv_join_rest_ok = m_eq_w_q
        && (!dense || m_eq_s_q)
        && (!weight_live || !wt_candidate_rsp_valid)
        && comp_px_eq && wr_eq_m_res_q
        && !num_candidate_mac_out_valid && !num_conv_rq_candidate_rsp_valid
        && !num_mac_busy && num_rq_credits==3'd0;
    wire conv_join_early_k   = !command_valid_q || !numeric_owned_q;
    wire conv_join_rest_ok_k = conv_join_rest_ok;
    wire conv_join_drained_k = conv_join_early_k
        || (conv_join_rest_ok_k && (!source_live || !src_candidate_rsp_valid));
    assign conv_join_drained = conv_join_drained_k;
    wire source_weight_empty=m_eq_w_q
        && (!dense || m_eq_s_q)
        && (!source_live || !src_candidate_rsp_valid)
        && (!weight_live || !wt_candidate_rsp_valid);
    wire numeric_refs_empty=comp_px_eq && wr_eq_m_res_q
        && !num_candidate_mac_out_valid && !num_conv_rq_candidate_rsp_valid
        && !num_mac_busy && num_rq_credits==3'd0;
    wire acquire_permit=!num_owner_status[0] && !num_mac_busy
        && num_rq_credits==3'd0 && conv_join_drained
        && numeric_command_registry_valid && numeric_command_quiescent;
    wire release_permit=conv_join_drained && !num_mac_busy
        && num_rq_credits==3'd0 && numeric_command_registry_valid
        && numeric_command_quiescent;
    assign num_owner_cmd_valid=P_num && ((phase_q==NUM_ACQUIRE)||(phase_q==NUM_RELEASE));
    assign num_owner_cmd_op=(phase_q==NUM_RELEASE)?2'd1:2'd0;
    assign num_owner_cmd_producer=2'd0;
    assign num_owner_cmd_numeric_lease=command_q[1447:1384];
    assign num_owner_cmd_job=job;
    assign num_owner_cmd_tag=(phase_q==NUM_RELEASE)?command_q[1511:1480]:command_q[1479:1448];
    assign num_owner_cmd_registry_valid=numeric_command_registry_valid;
    assign num_owner_cmd_quiescent=numeric_command_quiescent;
    assign num_owner_cmd_reference_bundle=command_q[607:96];
    assign num_owner_cmd_reference_available=command_q[614:608];
    assign num_owner_cmd_reference_valid=command_q[615];
    assign num_ctx_valid=P_num && phase_q==RQ_CTX;
    assign num_ctx_producer=2'd0;
    assign num_ctx_context_tag=ctx;
    assign num_ctx_destination_lease_tag=dst;
    assign num_ctx_channels=channels[7:0];
    assign num_ctx_plane_elements=desc[215:200];
    assign num_rq_upstream_fault=1'b0;
    assign num_mac_ctx_valid=P_num && phase_q==MAC_CTX;
    assign num_mac_ctx_bias=command_q[2939:2556];

    wire [1:0] ctl_op=(phase_q==SRC_START)?2'd1:
        ((phase_q==SRC_RELEASE)?2'd2:2'd0);
    assign src_ctl_valid=P_src && ((phase_q==SRC_BIND)||(phase_q==SRC_START)||(phase_q==SRC_RELEASE));
    assign src_ctl_record={command_q[1898],command_q[1897],command_q[1896],
        lane_mask,command_q[1895],command_q[1894],tile_w[4:0],tile_h[3:0],
        command_q[1893:1862],input_limit,source_corr,job,source_lease,kind,pool,ctl_op};
    assign src_ctl_rsp_ready=P_src && ((phase_q==SRC_BIND_REPLY)
        || (phase_q==SRC_START_REPLY) || (phase_q==SRC_DONE_REPLY)
        || (phase_q==SRC_RELEASE_REPLY));
    assign candidate_plan_ready=P_src && phase_q==RUN && dense && src_candidate_dense_ready;
    assign src_dense_valid=P_src && phase_q==RUN && dense && plan_valid && s_lt_limit_q;
    wire [31:0] dense_issue_tag=s_lt_limit_q
        ? dense_base+{16'd0,s_issue_q}:32'd0;
    assign src_dense_record={dense_issue_tag,plan_record[284:269],plan_record[268],
        plan_record[267:264],plan_record[263:254],plan_record[253:244],
        plan_record[243:242],plan_record[241:240],job,source_lease,pool};
    assign wt_rd_valid=P_wt && phase_q==RUN && w_lt_limit_q
        && (!dense || w_lt_s_q);
    wire [10:0] weight_issue_row={1'b0,command_q[1723:1714]}+{5'd0,w_k_q};
    wire [31:0] weight_issue_tag=w_lt_limit_q
        ? weight_base+{16'd0,w_issue_q}:32'd0;
    assign wt_rd_record={weight_issue_tag,weight_issue_row[9:0],
        command_q[1703:1672],command_q[1671:1640]};

    // The OLD source and weight heads form one admission. No metadata check
    // or public ACK is allowed to create raw capacity or child private-valid.
    wire mac_in_pre_k = P_num && data_run && m_lt_limit_q && wt_candidate_rsp_valid;
    wire num_mac_in_valid_k = mac_in_pre_k && src_candidate_rsp_valid;
    assign num_mac_in_valid = num_mac_in_valid_k;
    assign src_rsp_ready=P_src && data_run && wt_candidate_rsp_valid && num_candidate_mac_in_ready;
    assign wt_rsp_ready=P_wt && data_run && src_candidate_rsp_valid && num_candidate_mac_in_ready;
    genvar activation_lane;
    generate for (activation_lane=0; activation_lane<12; activation_lane=activation_lane+1) begin : g_activation
        assign num_mac_in_activation[128*activation_lane +: 128]=PASSTHROUGH_ACT
            ? src_rsp_record[259+128*activation_lane +: 128]
            : ((kind==DW) ? src_rsp_record[259+128*activation_lane +: 128] : src_rsp_record[258:131]);
    end endgenerate
    assign num_mac_in_weight=wt_rsp_record[1645:110];
    assign num_mac_in_first=m_k_q==6'd0;
    assign num_mac_in_last={1'b0,m_k_q}+7'd1==k_blocks;
    assign num_mac_in_tag=m_lt_limit_q
        ? mac_base+{24'd0,input_pixel_q}:32'd0;
    assign num_conv_rq_req_valid=P_num && data_run && quant && num_candidate_mac_out_valid;
    assign num_mac_out_ready=P_num && data_run
        && (quant?num_conv_rq_candidate_req_ready:out_candidate_write_ready);
    assign num_conv_rq_rsp_ready=P_out && data_run && quant && out_candidate_write_ready;
    assign num_conv_rq_req_kind=2'd0;
    wire allocated_mac=(m_result_q<total_pixels)&&(m_result_q<completed_pixels);
    // P10 timing cut: drive rq_base + m_result_q directly without gating on
    // input_limit_q -> completed_pixels -> allocated_mac; o4 separately checks allocation.
    assign num_conv_rq_req_transaction_tag=rq_base+{24'd0,m_result_q};
    assign num_conv_rq_req_source_tag=num_mac_out_tag;
    assign num_conv_rq_req_lane_mask=lane_mask;
    assign num_conv_rq_req_pixel_index=result_global_q;
    assign num_conv_rq_req_channel_base=channel_base[7:0];
    assign num_conv_rq_req_acc=num_mac_out_acc;
    assign num_conv_rq_req_multiplier=command_q[3227:2940];
    assign num_conv_rq_req_shift=command_q[3299:3228];
    assign num_conv_rq_req_relu=command_q[3311:3300];
    assign num_conv_rq_req_source_error=num_mac_out_error;
    assign out_write_valid=P_out && data_run
        && (quant?num_conv_rq_candidate_rsp_valid:num_candidate_mac_out_valid);
    wire [383:0] write_value;
    wire [11:0] write_error=(quant?num_conv_rq_rsp_error:num_mac_out_error)&lane_mask;
    genvar write_lane;
    generate for (write_lane=0; write_lane<12; write_lane=write_lane+1) begin : g_write
        // Under TRUSTED_BUS=1, u_os only reads bits [7:0] when quant=1 (S8 format)
        // and already masks writes with write_lane_mask.
        assign write_value[32*write_lane +: 8]=(!TRUSTED_BUS && !lane_mask[write_lane])?8'd0:
            (quant?num_conv_rq_rsp_payload[32*write_lane +: 8]:num_mac_out_acc[32*write_lane +: 8]);
        assign write_value[32*write_lane + 8 +: 24]=(!TRUSTED_BUS && !lane_mask[write_lane])?24'd0:
            ((!TRUSTED_BUS && quant)?num_conv_rq_rsp_payload[32*write_lane + 8 +: 24]:num_mac_out_acc[32*write_lane + 8 +: 24]);
    end endgenerate
    wire [31:0] write_tag=quant?num_conv_rq_rsp_metadata[31:0]:num_mac_out_tag;
    assign out_write_record={write_error,write_value,dst,ctx,lane_mask,desc[226:225],
        write_global_q,wr_q,write_tag,command_q[2220:2189],command_q[2188:2157],
        job,command_q[2156:2093],command_q[2092:2091]};
    assign candidate_weight_retire_valid=P && phase_q==WEIGHT_RETIRE;
    assign weight_retire_record={command_q[1703:1672],command_q[1671:1640],
        command_q[95:64],job,command_q[1639:1576],command_q[1575:1512]};
    assign candidate_done_valid=P && phase_q==DONE;
    // Source responses and MAC admissions retire in the same actual ACK.
    assign done_record={useful_bytes,wr_q,m_issue_q,m_issue_q,command_q[95:64],job};
    assign retained_command=command_q;

    wire [15:0] plan_tail=({1'b0,s_k_q}+7'd1==k_blocks)?last_k_mask:16'hffff;
    wire plan_owner_bad=!command_valid_q || !dense
        || !(&(~(plan_record[31:0] ^ command_q[95:64])))
        || !(&(~(plan_record[95:32] ^ job)))
        || !(&(~(plan_record[159:96] ^ source_lease)))
        || !(&(~(plan_record[223:160] ^ command_q[1575:1512])))
        || !(&(~(plan_record[239:224] ^ s_issue_q))) || plan_record[239:224]>=input_limit
        || plan_record[268]!=command_q[1898] || !(&(~(plan_record[284:269] ^ plan_tail)));
    wire w1=P && cmd_valid && c_intrinsic_bad;
    wire w2=P && phase_q==IDLE && cmd_valid && cmd_registry_valid
        && !(c_source_match && c_weight_match && c_output_match);
    wire w3=P && plan_valid && !plan_record[268] && plan_record[267:264]>4'd1;
    wire w4 = TRUSTED_BUS ? 1'b0 : (P && plan_valid && plan_owner_bad);
    wire w5=P && plan_valid && !plan_certified;
    wire w6=TRUSTED_BUS ? 1'b0 : (P && command_valid_q && (!cmd_registry_valid
        || (source_live && !source_match) || (weight_live && !weight_match)
        || (output_live && !output_match)));
    wire w7=TRUSTED_BUS ? 1'b0 : (P && numeric_owned_q && (!numeric_match
        || (rq_published_q && !publication_match) || (mac_bias_q && !num_mac_fresh)));
    wire invariant_bad=TRUSTED_BUS ? 1'b0 : (phase_q>DONE || ((phase_q==IDLE)==command_valid_q)
        || source_live_q!=((phase_q>=WAIT_NUM_PERMIT)&&(phase_q<=SRC_RELEASE_REPLY))
        || weight_live_q!=((phase_q>=WAIT_NUM_PERMIT)&&(phase_q<=WEIGHT_RETIRE))
        || numeric_owned_q!=((phase_q>=RQ_CTX)&&(phase_q<=NUM_RELEASE))
        || rq_published_q!=(quant&&(phase_q>=MAC_CTX)&&(phase_q<=NUM_RELEASE))
        || mac_bias_q!=((phase_q>=SRC_BIND)&&(phase_q<=NUM_RELEASE))
        || source_started_q!=((phase_q>=SRC_START_REPLY)&&(phase_q<=SRC_RELEASE_REPLY))
        || (command_valid_q && (s_issue_q>input_limit || w_issue_q>input_limit
            || m_issue_q>input_limit || m_result_q>completed_pixels
            || completed_pixels>total_pixels || wr_q>m_result_q
            || (!quant && |(wr_q^m_result_q)) || input_pixel_q>=total_pixels
            || {1'b0,m_k_q}>=k_blocks || {1'b0,w_k_q}>=k_blocks
            || {1'b0,s_k_q}>=k_blocks || m_issue_q>w_issue_q
            || (dense && (m_issue_q>s_issue_q || w_issue_q>s_issue_q))
            || (m_issue_q<input_limit && |(m_issue_q^input_ordinal))
            || (!(|(m_issue_q^input_limit)) && (|((input_pixel_q+8'd1)^total_pixels)
                || |(({1'b0,m_k_q}+7'd1)^k_blocks)))
            || |(input_raster_ordinal^{8'd0,input_pixel_q})
            || {11'd0,input_x_q}>=tile_w
            || {12'd0,input_y_q}>=tile_h
            || {11'd0,result_x_q}>=tile_w || {12'd0,result_y_q}>=tile_h
            || {11'd0,write_x_q}>=tile_w || {12'd0,write_y_q}>=tile_h
            || |(result_raster_ordinal^((!(|(m_result_q^total_pixels)))
                ? ({8'd0,total_pixels}-16'd1):{8'd0,m_result_q}))
            || |(write_raster_ordinal^((!(|(wr_q^total_pixels)))
                ? ({8'd0,total_pixels}-16'd1):{8'd0,wr_q}))
            || |(result_raster_global^{16'd0,result_global_q})
            || |(write_raster_global^{16'd0,write_global_q})
            || weight_issue_row>=11'd512
            || (phase_q>=DRAIN && (|(m_issue_q^input_limit) || |(w_issue_q^input_limit)
                || (dense && |(s_issue_q^input_limit))))
            || (phase_q>=SRC_DONE_REPLY && (|(wr_q^total_pixels)
                || (numeric_owned_q && !numeric_refs_empty))))));
    wire w8=TRUSTED_BUS ? 1'b0 : (P && invariant_bad);

    // A source DONE reply may legitimately wait in RUN or DRAIN; capacity
    // stays zero until SRC_DONE_REPLY so the hub retains its ownership token.
    wire ctl_reply_interval=(phase_q==SRC_BIND_REPLY && src_ctl_rsp_record[1:0]==2'd0)
        || (phase_q==SRC_START_REPLY && src_ctl_rsp_record[1:0]==2'd1)
        || ((phase_q==RUN || phase_q==DRAIN || phase_q==SRC_DONE_REPLY)
            && src_ctl_rsp_record[1:0]==2'd2)
        || (phase_q==SRC_RELEASE_REPLY && src_ctl_rsp_record[1:0]==2'd3);
    wire ctl_reply_match=command_valid_q && ctl_reply_interval
        && src_ctl_rsp_record[2]==pool && src_ctl_rsp_record[4:3]==kind
        && (&(~(src_ctl_rsp_record[68:5] ^ source_lease)))
        && (&(~(src_ctl_rsp_record[132:69] ^ job)))
        && (&(~(src_ctl_rsp_record[164:133] ^ source_corr)));
    wire allocated_src=m_lt_limit_q
        && (dense?m_lt_s_q:source_started_q);
    wire allocated_wt=m_lt_limit_q&&m_lt_w_q;
    wire allocated_rq=(wr_q<total_pixels)&&(wr_q<m_result_q);
    wire [31:0] expected_source_tag=allocated_src
        ? (dense?dense_base+{16'd0,m_issue_q}:command_q[1893:1862]+{24'd0,input_pixel_q})
        :32'd0;
    wire [15:0] expected_dense_tail=({1'b0,m_k_q}+7'd1==k_blocks)?last_k_mask:16'hffff;
    wire source_defined_match=src_rsp_record[1:0]==kind && src_rsp_record[2]==pool
        && (&(~(src_rsp_record[66:3] ^ source_lease)))
        && (&(~(src_rsp_record[130:67] ^ job)))
        && (&(~(src_rsp_record[1873:1842] ^ expected_source_tag)))
        && ((kind!=DENSE) || (&(~(src_rsp_record[1810:1795] ^ expected_dense_tail))))
        && ((kind!=DW) || (src_rsp_record[1822:1811]==lane_mask
            && src_rsp_record[1826:1823]==input_y_q && src_rsp_record[1831:1827]==input_x_q))
        && ((kind!=STEM) || (src_rsp_record[1826:1823]==input_y_q
            && src_rsp_record[1831:1827]==input_x_q && src_rsp_record[1837:1832]==m_k_q
            && src_rsp_record[1838]==(m_k_q==6'd0)
            && src_rsp_record[1839]==({1'b0,m_k_q}+7'd1==k_blocks)
            && src_rsp_record[1840]==command_q[1896]))
        && ((kind!=OCR) || (src_rsp_record[1831:1827]==input_x_q
            && src_rsp_record[1837:1832]==m_k_q && src_rsp_record[1838]==(m_k_q==6'd0)
            && src_rsp_record[1839]==({1'b0,m_k_q}+7'd1==k_blocks)
            && src_rsp_record[1841]==command_q[1897]));
    wire [31:0] expected_weight_tag=allocated_wt?weight_base+{16'd0,m_issue_q}:32'd0;
    wire [10:0] expected_weight_row=allocated_wt
        ? {1'b0,command_q[1723:1714]}+{5'd0,m_k_q}:11'd0;
    wire weight_head_match=(&(~(wt_rsp_record[31:0] ^ command_q[1671:1640])))
        && (&(~(wt_rsp_record[63:32] ^ command_q[1703:1672])))
        && {1'b0,wt_rsp_record[73:64]}==expected_weight_row
        && (&(~(wt_rsp_record[105:74] ^ expected_weight_tag))) && wt_rsp_record[109:106]==4'd0;
    wire [31:0] expected_mac_tag=mac_base+{24'd0,m_result_q};
    wire [11:0] mac_lane_match;
    genvar mac_lane;
    generate
        if (ENABLE_OBS) begin : g_mac_tag_full
            for (mac_lane=0; mac_lane<12; mac_lane=mac_lane+1) begin : g_mac_tag
                assign mac_lane_match[mac_lane]=(&(~(num_mac_out_lane_tag[32*mac_lane +: 32] ^ expected_mac_tag)));
            end
        end else begin : g_mac_tag_opt
            assign mac_lane_match=12'hfff;
        end
    endgenerate
    wire [189:0] expected_rq_metadata=allocated_rq
        ? {channels[7:0],desc[215:200],channel_base[7:0],write_global_q,lane_mask,2'd0,
            mac_base+{24'd0,wr_q},dst,ctx,rq_base+{24'd0,wr_q}}:190'd0;
    wire o1=TRUSTED_BUS ? 1'b0 : (P && source_live && src_candidate_ctl_rsp_valid && !ctl_reply_match);
    wire o2 = TRUSTED_BUS ? 1'b0 : (P && source_live && src_candidate_rsp_valid
        && (!command_valid_q || !allocated_src || !source_defined_match));
    wire o3 = TRUSTED_BUS ? 1'b0 : (P && weight_live && wt_candidate_rsp_valid
        && (!command_valid_q || !allocated_wt || !weight_head_match));
    wire o4=P && numeric_owned_q && num_candidate_mac_out_valid
        && (TRUSTED_BUS ? (|num_mac_out_error)
            : (!allocated_mac || !(&(~(num_mac_out_tag ^ expected_mac_tag))) || !(&mac_lane_match)
                || (|num_mac_out_error)));
    wire rq_meta_mismatch = TRUSTED_BUS ? 1'b0 : !(&(~(num_conv_rq_rsp_metadata ^ expected_rq_metadata)));
    wire o5=P && numeric_owned_q && num_conv_rq_candidate_rsp_valid
        && (!quant || (!TRUSTED_BUS && (!allocated_rq || rq_meta_mismatch))
            || (|(num_conv_rq_rsp_error&lane_mask)));

    // Candidate fire comparisons do not use a semantic ACK or current K.
    wire raw_src_pop=P && src_candidate_rsp_valid && src_rsp_ready;
    wire raw_wt_pop=P && wt_candidate_rsp_valid && wt_rsp_ready;
    wire raw_mac_admit=num_mac_in_valid && num_candidate_mac_in_ready;
    wire raw_mac_pop=P && num_candidate_mac_out_valid && num_mac_out_ready;
    wire raw_rq_req=num_conv_rq_req_valid && num_conv_rq_candidate_req_ready;
    wire raw_rq_pop=P && num_conv_rq_candidate_rsp_valid && num_conv_rq_rsp_ready;
    wire raw_write=out_write_valid && out_candidate_write_ready;
    wire raw_ctl_fire=src_ctl_valid && src_candidate_ctl_ready;
    wire raw_wt_issue=wt_rd_valid && wt_candidate_rd_ready;
    wire raw_ctx_fire=num_ctx_valid && num_candidate_ctx_ready;
    wire raw_bias_fire=num_mac_ctx_valid && num_candidate_mac_ctx_ready;
    wire [8:0] rq_refs={1'b0,m_result_q}-{1'b0,wr_q};
    wire o6=TRUSTED_BUS ? (P && numeric_owned_q && num_mac_coherence_fault)
        : (P && (raw_src_pop!=raw_mac_admit || raw_wt_pop!=raw_mac_admit
            || (quant && (raw_rq_pop!=raw_write))
            || (!quant && raw_mac_pop!=raw_write)
            || (numeric_owned_q && (num_mac_coherence_fault
                || (quant && (rq_refs>9'd7 || {6'd0,num_rq_credits}!=rq_refs))
                || (!quant && num_rq_credits!=3'd0)))
            || (raw_ctx_fire && !conv_join_drained)
            || (raw_bias_fire && (!numeric_owned_q || (quant && !rq_published_q)))
            || (raw_ctl_fire && ((phase_q!=SRC_RELEASE && m_issue_q!=16'd0)
                || (phase_q==SRC_RELEASE && !numeric_refs_empty)))
            || (raw_wt_issue && (weight_issue_row>={1'b0,command_q[1713:1704]}
                || (dense && !w_lt_s_q)))));
    assign obs_W=w1||w2||w3||w4||w5||w6||w7||w8;
    assign obs_O=o1||o2||o3||o4||o5||o6;
    assign obs_local_sticky=local_sticky_q;
    wire Ktotal=guard_failed || guard_kill || local_sticky_q || obs_W || obs_O;
    // In IDLE (when state-consistency w8_idle_bad holds), o1..o6, w6, w7, and
    // command_valid_q&&(...) runtime invariants are identically zero; decouple
    // cmd_ready / tc_cmd_fire from runtime hub/wb/nd/mac combinational paths.
    wire w8_idle_bad=TRUSTED_BUS ? 1'b0 : ((phase_q>DONE) || ((phase_q==IDLE)==command_valid_q)
        || source_live_q || weight_live_q || numeric_owned_q
        || rq_published_q || mac_bias_q || source_started_q);
    wire Ktotal_idle_fast=guard_failed || guard_kill || local_sticky_q
        || (P && cmd_valid && c_intrinsic_fast_bad) || w2 || w3 || w4 || w5 || w8_idle_bad;
    wire Ktotal_idle=Ktotal_idle_fast || (P && cmd_valid && c_wt_late_eff);
    assign candidate_cmd_ready=P && phase_q==IDLE && cmd_registry_valid;
    assign cmd_ready=candidate_cmd_ready && !Ktotal_idle;
    assign plan_ready=candidate_plan_ready && !guard_kill;
    assign weight_retire_valid=candidate_weight_retire_valid && !guard_kill;
    assign done_valid=candidate_done_valid && !guard_kill;

    // Current-only diagnostics: the parent captures the matching full record
    // at the first edge. No additional diagnostic payload snapshot is stored.
    generate
        if (ENABLE_OBS) begin : g_obs_dec
            always @* begin
                obs_current_code=8'd0;
                obs_record_origin=2'd0;
                obs_record_available=5'd0;
                obs_transaction_tag=32'd0;
                obs_context_tag=32'd0;
                obs_source_tag=32'd0;
                obs_destination_tag=32'd0;
                obs_lane_error=12'd0;
                obs_command_valid=1'b0;
                obs_command_config=3312'd0;
                obs_plan_valid=1'b0;
                obs_plan_record=285'd0;
                if (obs_W) begin
                    obs_current_code=w1?8'd1:w2?8'd2:w3?8'd3:w4?8'd4:
                        w5?8'd5:w6?8'd6:w7?8'd7:8'd8;
                    if (w1 || w2) begin
                        obs_record_origin=2'd1;
                        obs_record_available=5'h0f | (command_valid_q?5'h10:5'd0);
                        obs_transaction_tag=cmd_config[95:64];
                        obs_context_tag=cmd_config[2058:2027];
                        obs_source_tag=cmd_config[1859:1828];
                        obs_destination_tag=cmd_config[2090:2059];
                        obs_command_valid=1'b1;
                        obs_command_config=cmd_config;
                    end else if (w3 || w4 || w5) begin
                        obs_record_origin=2'd1;
                        obs_record_available=5'h01 | (command_valid_q?5'h10:5'd0);
                        obs_transaction_tag=plan_record[31:0];
                        obs_plan_valid=1'b1;
                        obs_plan_record=plan_record;
                    end else if (command_valid_q) begin
                        obs_record_origin=2'd2;
                        obs_record_available=5'h1f;
                        obs_transaction_tag=command_q[95:64];
                        obs_context_tag=ctx;
                        obs_source_tag=source_corr;
                        obs_destination_tag=dst;
                        obs_command_valid=1'b1;
                        obs_command_config=command_q;
                    end
                end else if (obs_O) begin
                    obs_current_code=o1?8'd9:o2?8'd10:o3?8'd11:o4?8'd12:o5?8'd13:8'd14;
                    if (o1 || o2) begin
                        obs_record_origin=2'd1;
                        obs_record_available=5'h01 | (command_valid_q?5'h10:5'd0);
                        obs_transaction_tag=o1?src_ctl_rsp_record[164:133]:src_rsp_record[1873:1842];
                    end else if (o3) begin
                        obs_record_origin=2'd1;
                        obs_record_available=5'h07 | (command_valid_q?5'h10:5'd0);
                        obs_transaction_tag=wt_rsp_record[105:74];
                        obs_context_tag=wt_rsp_record[63:32];
                        obs_source_tag=wt_rsp_record[31:0];
                    end else if (o4) begin
                        obs_record_origin=2'd1;
                        obs_record_available=5'h01 | (command_valid_q?5'h10:5'd0);
                        obs_transaction_tag=num_mac_out_tag;
                        obs_lane_error=num_mac_out_error;
                    end else if (o5) begin
                        obs_record_origin=2'd3;
                        obs_record_available=5'h0f | (command_valid_q?5'h10:5'd0);
                        obs_transaction_tag=num_conv_rq_rsp_metadata[31:0];
                        obs_context_tag=num_conv_rq_rsp_metadata[63:32];
                        obs_source_tag=num_conv_rq_rsp_metadata[127:96];
                        obs_destination_tag=num_conv_rq_rsp_metadata[95:64];
                        obs_lane_error=num_conv_rq_rsp_error&lane_mask;
                    end else if (command_valid_q) begin
                        obs_record_origin=2'd2;
                        obs_record_available=5'h1f;
                        obs_transaction_tag=command_q[95:64];
                        obs_context_tag=ctx;
                        obs_source_tag=source_corr;
                        obs_destination_tag=dst;
                    end
                end
            end
            assign obs_reference_valid=(obs_W || obs_O) && resolved_reference_valid;
            assign obs_reference_available=obs_reference_valid?resolved_reference_available:7'd0;
            assign obs_reference_bundle=obs_reference_valid
                ? canonical_reference(resolved_reference_bundle,resolved_reference_available):512'd0;
        end else begin : g_obs_stub
            always @* begin
                obs_current_code=8'd0; obs_record_origin=2'd0; obs_record_available=5'd0;
                obs_transaction_tag=32'd0; obs_context_tag=32'd0; obs_source_tag=32'd0;
                obs_destination_tag=32'd0; obs_lane_error=12'd0; obs_command_valid=1'b0;
                obs_command_config=3312'd0; obs_plan_valid=1'b0; obs_plan_record=285'd0;
                if (!rst_n) begin end
            end
            assign obs_reference_valid=1'b0;
            assign obs_reference_available=7'd0;
            assign obs_reference_bundle=512'd0;
        end
    endgenerate

    wire cmd_ack=cmd_valid && cmd_ready;
    wire plan_ack=plan_valid && plan_ready && src_dense_valid && src_dense_ready && !guard_kill;
    wire weight_issue_ack=wt_rd_valid && wt_rd_ready && !guard_kill;
    wire owner_ack_pre_k = num_owner_cmd_valid && !guard_kill;
    wire ctx_ack_pre_k   = num_ctx_valid && !guard_kill;
    wire bias_ack_pre_k  = num_mac_ctx_valid && !guard_kill;
    wire input_ack_pre_k = (mac_in_pre_k && !guard_kill)
        && src_rsp_valid && wt_rsp_valid;
    wire mac_result_ack_pre_k = num_mac_out_ready && !guard_kill;
    wire write_ack_pre_k      = out_write_valid && out_write_ready && !guard_kill;
    wire owner_ack=owner_ack_pre_k && num_owner_cmd_ready;
    wire ctx_ack=ctx_ack_pre_k && num_ctx_ready;
    wire bias_ack=bias_ack_pre_k && num_mac_ctx_ready;
    wire ctl_ack=src_ctl_valid && src_ctl_ready && !guard_kill;
    wire ctl_reply_ack=src_ctl_rsp_valid && src_ctl_rsp_ready && !guard_kill;
    wire input_ack=input_ack_pre_k && num_mac_in_ready;
    wire mac_result_ack=mac_result_ack_pre_k && num_mac_out_valid
        && (!quant || num_conv_rq_req_ready);
    wire write_ack=write_ack_pre_k
        && (quant?num_conv_rq_rsp_valid:num_mac_out_valid);
    wire weight_retire_ack=weight_retire_valid && weight_retire_ready && !guard_kill;
    wire done_ack=done_valid && done_ready && !guard_kill;
    wire all_data_done=m_eq_limit_q && w_eq_limit_q
        && (!dense || s_eq_limit_q) && wr_q==total_pixels
        && source_weight_empty && numeric_refs_empty;

    wire        lim_chg      =  P && (phase_q == IDLE) && cmd_ack;
    wire [15:0] limit_nx     = lim_chg ? c_inputs : input_limit_q;
    wire        clr_issue    =  P && (phase_q == DONE) && done_ack;
    wire        inc_s        =  P && plan_ack;
    wire        inc_w        =  P && weight_issue_ack;
    wire        inc_m        =  P && input_ack;
    wire        inc_res      =  P && mac_result_ack;
    wire        inc_wr       =  P && write_ack;
    wire        res_p1_eq_wr = ((m_result_q + 8'd1) == wr_q);
    wire        wr_p1_eq_res = ((wr_q + 8'd1) == m_result_q);
    wire        ci_nz  = (|c_inputs);
    wire        ci_ge2 = (|c_inputs[15:1]);
    wire        ci_eq1 = (c_inputs == 16'd1);

    // FF-only lookahead predicates so ack/u_nd signals enter a single LUT4 before comparator FFs
    wire [15:0] s_q_p1 = s_issue_q + 16'd1;
    wire [15:0] w_q_p1 = w_issue_q + 16'd1;
    wire [15:0] m_q_p1 = m_issue_q + 16'd1;
    wire [15:0] s_q_p2 = s_issue_q + 16'd2;
    wire [15:0] w_q_p2 = w_issue_q + 16'd2;
    wire [15:0] m_q_p2 = m_issue_q + 16'd2;

    wire lim_nz  = (input_limit_q != 16'd0);
    wire lim_ge2 = (input_limit_q >= 16'd2);
    wire lim_ge3 = (input_limit_q >= 16'd3);
    wire lim_eq1 = (input_limit_q == 16'd1);
    wire lim_eq2 = (input_limit_q == 16'd2);

    wire s_p1_eq_lim = (s_q_p1 == input_limit_q);
    wire w_p1_eq_lim = (w_q_p1 == input_limit_q);
    wire m_p1_eq_lim = (m_q_p1 == input_limit_q);
    wire s_p2_lt_lim = (s_q_p2 <  input_limit_q);
    wire w_p2_lt_lim = (w_q_p2 <  input_limit_q);
    wire m_p2_lt_lim = (m_q_p2 <  input_limit_q);
    wire m_p2_eq_lim = (m_q_p2 == input_limit_q);

    // Exact 1-bit differential trackers eliminate all 16-bit '<' magnitude comparators
    // from w_lt_s_q / m_lt_s_q / m_lt_w_q; only +/-2 equality checks remain for p1 trackers.
    reg        w_eq_s_q, w_p1_eq_s_q, s_p1_eq_w_q;
    reg        m_p1_eq_s_q, s_p1_eq_m_q;
    reg        m_p1_eq_w_q, w_p1_eq_m_q;
    wire       ws_eq_20 = (w_q_p2 == s_issue_q);
    wire       ws_eq_02 = (w_issue_q == s_q_p2);
    wire       ms_eq_20 = (m_q_p2 == s_issue_q);
    wire       ms_eq_02 = (m_issue_q == s_q_p2);
    wire       mw_eq_20 = (m_q_p2 == w_issue_q);
    wire       mw_eq_02 = (m_issue_q == w_q_p2);

    wire m_lt_val0_k    = lim_chg ? ci_nz  : (clr_issue ? lim_nz  : m_lt_limit_q);
    wire m_lt_val1_k    = lim_chg ? ci_nz  : (clr_issue ? lim_ge2 : m_p1_lt_limit_q);
    wire m_eq_val0_k    = lim_chg ? !ci_nz : (clr_issue ? !lim_nz : m_eq_limit_q);
    wire m_eq_val1_k    = lim_chg ? !ci_nz : (clr_issue ? lim_eq1 : m_p1_eq_lim);
    wire m_p1_lt_val0_k = lim_chg ? ci_ge2 : (clr_issue ? lim_ge2 : m_p1_lt_limit_q);
    wire m_p1_lt_val1_k = lim_chg ? ci_ge2 : (clr_issue ? lim_ge3 : m_p2_lt_lim);
    wire m_p1_eq_val0_k = lim_chg ? ci_eq1 : (clr_issue ? lim_eq1 : m_p1_eq_limit_q);
    wire m_p1_eq_val1_k = lim_chg ? ci_eq1 : (clr_issue ? lim_eq2 : m_p2_eq_lim);
    wire       res_more_k     = (m_result_q + 8'd1) < total_pixels;
    wire       res_x_wrap_k   = ({11'd0, result_x_q} + 16'd1) == tile_w;
    wire [4:0]  res_x_nx_k = res_more_k ? (res_x_wrap_k ? 5'd0 : (result_x_q + 5'd1)) : result_x_q;
    wire [3:0]  res_y_nx_k = (res_more_k && res_x_wrap_k) ? (result_y_q + 4'd1) : result_y_q;
    wire [15:0] res_g_nx_k = res_more_k ? (res_x_wrap_k ? (result_global_q + row_step[15:0]) : (result_global_q + 16'd1)) : result_global_q;

    generate
        if (CMD_PASS_THROUGH) begin : g_cmd_pass
            assign command_q = cmd_config;
        end else begin : g_cmd_reg
            reg [3311:0] command_reg_q;
            always @(posedge clk) begin
                if (rst_n && P && (phase_q == IDLE) && cmd_ack)
                    command_reg_q <= cmd_config;
            end
            assign command_q = command_reg_q;
        end
    endgenerate

    wire nd_st_acq_k = (phase_q == NUM_ACQUIRE);
    wire nd_st_ctx_k = (phase_q == RQ_CTX);
    wire nd_st_bia_k = (phase_q == MAC_CTX);
    wire nd_st_run_k = (phase_q == RUN) && m_p1_eq_limit_q;
    wire nd_st_rel_k = (phase_q == NUM_RELEASE);
    (* syn_keep = 1 *) wire [4:0] phase_nd_tgt_k = nd_st_acq_k ? (quant ? RQ_CTX : MAC_CTX)
        : nd_st_ctx_k ? MAC_CTX
        : nd_st_bia_k ? SRC_BIND
        : nd_st_run_k ? DRAIN
        : DONE;
    wire st_run_pre_k = P && nd_st_run_k && input_ack_pre_k;
    wire phase_nd_other_adv_k = owner_ack || bias_ack || (st_run_pre_k && num_mac_in_ready);
    (* syn_keep = 1 *) wire phase_nd_adv_k = phase_nd_other_adv_k || ctx_ack;

    reg [4:0] phase_other_nx_r;
    always @* begin
        phase_other_nx_r = phase_q;
        case (phase_q)
            IDLE:                    if (cmd_ack)                       phase_other_nx_r = WAIT_NUM_PERMIT;
            WAIT_NUM_PERMIT:         if (!guard_kill && acquire_permit) phase_other_nx_r = NUM_ACQUIRE;
            SRC_BIND:                if (ctl_ack)                       phase_other_nx_r = SRC_BIND_REPLY;
            SRC_BIND_REPLY:          if (ctl_reply_ack)                 phase_other_nx_r = SRC_START;
            SRC_START:               if (ctl_ack)                       phase_other_nx_r = SRC_START_REPLY;
            SRC_START_REPLY:         if (ctl_reply_ack)                 phase_other_nx_r = RUN;
            DRAIN:                   if (!guard_kill && all_data_done)  phase_other_nx_r = SRC_DONE_REPLY;
            SRC_DONE_REPLY:          if (ctl_reply_ack)                 phase_other_nx_r = SRC_RELEASE;
            SRC_RELEASE:             if (ctl_ack)                       phase_other_nx_r = SRC_RELEASE_REPLY;
            SRC_RELEASE_REPLY:       if (ctl_reply_ack)                 phase_other_nx_r = WEIGHT_RETIRE;
            WEIGHT_RETIRE:           if (weight_retire_ack)             phase_other_nx_r = WAIT_NUM_RELEASE_PERMIT;
            WAIT_NUM_RELEASE_PERMIT: if (!guard_kill && release_permit) phase_other_nx_r = NUM_RELEASE;
            DONE:                    if (done_ack)                      phase_other_nx_r = IDLE;
            default:                 begin end
        endcase
    end
    (* syn_keep = 1 *) wire [4:0] phase_other_nx_k = phase_other_nx_r;
    wire [4:0] phase_nx_p_k     = phase_nd_adv_k ? phase_nd_tgt_k : phase_other_nx_k;

    always @(posedge clk) begin
        if (!rst_n) begin
            phase_q<=IDLE;
            local_sticky_q<=1'b0;
            command_valid_q<=1'b0;
            numeric_owned_q<=1'b0;
            source_live_q<=1'b0;
            weight_live_q<=1'b0;
            rq_published_q<=1'b0;
            mac_bias_q<=1'b0;
            source_started_q<=1'b0;
            s_issue_q<=16'd0; w_issue_q<=16'd0; m_issue_q<=16'd0;
            m_result_q<=8'd0; wr_q<=8'd0; input_pixel_q<=8'd0;
            s_k_q<=6'd0; w_k_q<=6'd0; m_k_q<=6'd0;
            input_x_q<=5'd0; input_y_q<=4'd0;
            result_x_q<=5'd0; result_y_q<=4'd0;
            write_x_q<=5'd0; write_y_q<=4'd0;
            result_global_q<=16'd0; write_global_q<=16'd0;
            input_limit_q<=16'd0; useful_bytes_q<=13'd0;
            s_lt_limit_q<=1'b0; w_lt_limit_q<=1'b0; m_lt_limit_q<=1'b0;
            s_eq_limit_q<=1'b1; w_eq_limit_q<=1'b1; m_eq_limit_q<=1'b1; wr_eq_m_res_q<=1'b1;
            s_p1_lt_limit_q<=1'b0; w_p1_lt_limit_q<=1'b0; m_p1_lt_limit_q<=1'b0;
            m_p1_eq_limit_q<=1'b0;
            w_lt_s_q<=1'b0; m_lt_s_q<=1'b0; m_lt_w_q<=1'b0;
            w_eq_s_q<=1'b1; w_p1_eq_s_q<=1'b0; s_p1_eq_w_q<=1'b0;
            m_eq_s_q<=1'b1; m_p1_eq_s_q<=1'b0; s_p1_eq_m_q<=1'b0;
            m_eq_w_q<=1'b1; m_p1_eq_w_q<=1'b0; w_p1_eq_m_q<=1'b0;
        end else begin
            s_lt_limit_q    <= lim_chg ? ci_nz   : (clr_issue ? (inc_s ? lim_ge2 : lim_nz)  : (inc_s ? s_p1_lt_limit_q : s_lt_limit_q));
            w_lt_limit_q    <= lim_chg ? ci_nz   : (clr_issue ? (inc_w ? lim_ge2 : lim_nz)  : (inc_w ? w_p1_lt_limit_q : w_lt_limit_q));
            m_lt_limit_q    <= inc_m ? m_lt_val1_k    : m_lt_val0_k;
            s_eq_limit_q    <= lim_chg ? !ci_nz  : (clr_issue ? (inc_s ? lim_eq1 : !lim_nz) : (inc_s ? s_p1_eq_lim     : s_eq_limit_q));
            w_eq_limit_q    <= lim_chg ? !ci_nz  : (clr_issue ? (inc_w ? lim_eq1 : !lim_nz) : (inc_w ? w_p1_eq_lim     : w_eq_limit_q));
            m_eq_limit_q    <= inc_m ? m_eq_val1_k    : m_eq_val0_k;
            s_p1_lt_limit_q <= lim_chg ? ci_ge2  : (clr_issue ? (inc_s ? lim_ge3 : lim_ge2) : (inc_s ? s_p2_lt_lim : s_p1_lt_limit_q));
            w_p1_lt_limit_q <= lim_chg ? ci_ge2  : (clr_issue ? (inc_w ? lim_ge3 : lim_ge2) : (inc_w ? w_p2_lt_lim : w_p1_lt_limit_q));
            m_p1_lt_limit_q <= inc_m ? m_p1_lt_val1_k : m_p1_lt_val0_k;
            m_p1_eq_limit_q <= inc_m ? m_p1_eq_val1_k : m_p1_eq_val0_k;
            w_lt_s_q        <= clr_issue ? (!inc_w && inc_s) : ((inc_w == inc_s) ? w_lt_s_q    : (inc_w ? (w_lt_s_q && !w_p1_eq_s_q) : (w_lt_s_q || w_eq_s_q)));
            w_eq_s_q        <= clr_issue ? (inc_w == inc_s)  : ((inc_w == inc_s) ? w_eq_s_q    : (inc_w ? w_p1_eq_s_q : s_p1_eq_w_q));
            w_p1_eq_s_q     <= clr_issue ? (!inc_w && inc_s) : ((inc_w == inc_s) ? w_p1_eq_s_q : (inc_w ? ws_eq_20    : w_eq_s_q));
            s_p1_eq_w_q     <= clr_issue ? (inc_w && !inc_s) : ((inc_w == inc_s) ? s_p1_eq_w_q : (inc_w ? w_eq_s_q    : ws_eq_02));
            m_lt_s_q        <= clr_issue ? (!inc_m && inc_s) : ((inc_m == inc_s) ? m_lt_s_q    : (inc_m ? (m_lt_s_q && !m_p1_eq_s_q) : (m_lt_s_q || m_eq_s_q)));
            m_eq_s_q        <= clr_issue ? (inc_m == inc_s)  : ((inc_m == inc_s) ? m_eq_s_q    : (inc_m ? m_p1_eq_s_q : s_p1_eq_m_q));
            m_p1_eq_s_q     <= clr_issue ? (!inc_m && inc_s) : ((inc_m == inc_s) ? m_p1_eq_s_q : (inc_m ? ms_eq_20    : m_eq_s_q));
            s_p1_eq_m_q     <= clr_issue ? (inc_m && !inc_s) : ((inc_m == inc_s) ? s_p1_eq_m_q : (inc_m ? m_eq_s_q    : ms_eq_02));
            m_lt_w_q        <= clr_issue ? (!inc_m && inc_w) : ((inc_m == inc_w) ? m_lt_w_q    : (inc_m ? (m_lt_w_q && !m_p1_eq_w_q) : (m_lt_w_q || m_eq_w_q)));
            m_eq_w_q        <= clr_issue ? (inc_m == inc_w)  : ((inc_m == inc_w) ? m_eq_w_q    : (inc_m ? m_p1_eq_w_q : w_p1_eq_m_q));
            m_p1_eq_w_q     <= clr_issue ? (!inc_m && inc_w) : ((inc_m == inc_w) ? m_p1_eq_w_q : (inc_m ? mw_eq_20    : m_eq_w_q));
            w_p1_eq_m_q     <= clr_issue ? (inc_m && !inc_w) : ((inc_m == inc_w) ? w_p1_eq_m_q : (inc_m ? m_eq_w_q    : mw_eq_02));
            wr_eq_m_res_q   <= clr_issue ? 1'b1              : ((inc_res == inc_wr) ? wr_eq_m_res_q : (inc_res ? res_p1_eq_wr : wr_p1_eq_res));
            if (!guard_failed && !local_sticky_q && (obs_W || obs_O))
                local_sticky_q<=1'b1;
            if (P) begin
                phase_q <= phase_nx_p_k;
                case (phase_q)
                    IDLE: if (cmd_ack) begin
                        command_valid_q<=1'b1;
                        numeric_owned_q<=1'b0;
                        source_live_q<=1'b1;
                        weight_live_q<=1'b1;
                        rq_published_q<=1'b0;
                        mac_bias_q<=1'b0;
                        source_started_q<=1'b0;
                        result_global_q<=c_first_global[15:0];
                        write_global_q<=c_first_global[15:0];
                        input_limit_q<=c_inputs;
                        useful_bytes_q<=c_useful_bytes;
                    end
                    NUM_ACQUIRE: if (owner_ack) numeric_owned_q<=1'b1;
                    RQ_CTX: if (ctx_ack) rq_published_q<=1'b1;
                    MAC_CTX: if (bias_ack) mac_bias_q<=1'b1;
                    SRC_START: if (ctl_ack) source_started_q<=1'b1;
                    SRC_RELEASE_REPLY: if (ctl_reply_ack) begin
                        source_started_q<=1'b0;
                        source_live_q<=1'b0;
                    end
                    WEIGHT_RETIRE: if (weight_retire_ack) weight_live_q<=1'b0;
                    NUM_RELEASE: if (owner_ack) begin
                        numeric_owned_q<=1'b0;
                        rq_published_q<=1'b0;
                        mac_bias_q<=1'b0;
                    end
                    DONE: if (done_ack) begin
                        command_valid_q<=1'b0;
                        s_issue_q<=16'd0; w_issue_q<=16'd0; m_issue_q<=16'd0;
                        m_result_q<=8'd0; wr_q<=8'd0; input_pixel_q<=8'd0;
                        s_k_q<=6'd0; w_k_q<=6'd0; m_k_q<=6'd0;
                        input_x_q<=5'd0; input_y_q<=4'd0;
                        result_x_q<=5'd0; result_y_q<=4'd0;
                        write_x_q<=5'd0; write_y_q<=4'd0;
                    end
                    default: begin end
                endcase
                    if (plan_ack) begin
                        s_issue_q<=s_issue_q+16'd1;
                        if (s_p1_lt_limit_q)
                            s_k_q<=({1'b0,s_k_q}+7'd1==k_blocks)?6'd0:s_k_q+6'd1;
                    end
                    if (weight_issue_ack) begin
                        w_issue_q<=w_issue_q+16'd1;
                        if (w_p1_lt_limit_q)
                            w_k_q<=({1'b0,w_k_q}+7'd1==k_blocks)?6'd0:w_k_q+6'd1;
                    end
                    if (input_ack) begin
                        m_issue_q<=m_issue_q+16'd1;
                        if (m_p1_lt_limit_q) begin
                            if ({1'b0,m_k_q}+7'd1==k_blocks) begin
                                m_k_q<=6'd0;
                                input_pixel_q<=input_pixel_q+8'd1;
                                if ({11'd0,input_x_q}+16'd1==tile_w) begin
                                    input_x_q<=5'd0; input_y_q<=input_y_q+4'd1;
                                end else input_x_q<=input_x_q+5'd1;
                            end else m_k_q<=m_k_q+6'd1;
                        end
                    end
                    if (mac_result_ack) begin
                        m_result_q<=m_result_q+8'd1;
                        result_x_q<=res_x_nx_k;
                        result_y_q<=res_y_nx_k;
                        result_global_q<=res_g_nx_k;
                    end
                    if (write_ack) begin
                        wr_q<=wr_q+8'd1;
                        if (wr_q+8'd1<total_pixels) begin
                            if ({11'd0,write_x_q}+16'd1==tile_w) begin
                                write_x_q<=5'd0; write_y_q<=write_y_q+4'd1;
                                write_global_q<=write_global_q+row_step[15:0];
                            end else begin
                                write_x_q<=write_x_q+5'd1;
                                write_global_q<=write_global_q+16'd1;
                            end
                        end
                    end
            end
        end
    end
endmodule

/* verilator lint_off DECLFILENAME */
// 64-bit equality comparator built as a 4-level LUT4 XNOR-AND tree (0 ALUs).
module eits_p10_tc_eq64_lut (
    input  wire [63:0] a,
    input  wire [63:0] b,
    output wire        eq
);
    wire [31:0] pair_match;
    wire [7:0]  group4_match;
    wire [1:0]  group16_match;
    wire        eq_keep;

    genvar gi;
    generate
        for (gi = 0; gi < 32; gi = gi + 1) begin : g_pair
            assign pair_match[gi] = &(~(a[gi*2 +: 2] ^ b[gi*2 +: 2]));
        end
        for (gi = 0; gi < 8; gi = gi + 1) begin : g_g4
            assign group4_match[gi] = &pair_match[gi*4 +: 4];
        end
        for (gi = 0; gi < 2; gi = gi + 1) begin : g_g16
            assign group16_match[gi] = &group4_match[gi*4 +: 4];
        end
    endgenerate

    assign eq_keep = &group16_match;
    assign eq = eq_keep;
endmodule
/* verilator lint_on DECLFILENAME */
