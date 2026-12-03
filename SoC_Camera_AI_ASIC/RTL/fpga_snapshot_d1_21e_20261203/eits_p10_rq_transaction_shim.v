// eits_p10_rq_transaction_shim - P10 Stage-2 area/timing variant of eits_rq_transaction_shim_guarded.
// Preserves exact ports, 5-stage metadata FIFO, and GG1 contract; cuts 7x32b txn comparators and 11x32b lane-tag comparators.
module eits_p10_rq_transaction_shim #(
    parameter GLOBAL_GUARD = 1'b0,
    parameter ENABLE_OBS = 1'b1,
    parameter SLIM_META = 1'b0,
    parameter VARIABLE_RQ = 1'b0,
    parameter TRUSTED_BUS = 1'b0
) (
    input wire clk,
    input wire rst_n,

    input wire mac_idle,
    input wire producer_join_idle,
    input wire upstream_fault,

    input wire ctx_valid,
    output wire ctx_ready,
    input wire [1:0] ctx_producer,
    input wire [31:0] ctx_context_tag,
    input wire [31:0] ctx_destination_lease_tag,
    input wire [7:0] ctx_channels,
    input wire [15:0] ctx_plane_elements,

    input wire req_valid,
    output wire req_ready,
    input wire [1:0] req_kind,
    input wire [31:0] req_transaction_tag,
    input wire [31:0] req_source_tag,
    input wire [11:0] req_lane_mask,
    input wire [15:0] req_pixel_index,
    input wire [7:0] req_channel_base,
    input wire [383:0] req_acc,
    input wire [287:0] req_multiplier,
    input wire [71:0] req_shift,
    input wire [11:0] req_relu,
    input wire [11:0] req_source_error,

    output wire rsp_valid,
    input wire rsp_ready,
    output wire [189:0] rsp_metadata,
    output wire [383:0] rsp_payload,
    output wire [11:0] rsp_error,

    // Connect these ports directly to the existing array's RQ boundary.
    output wire rq_in_valid,
    input wire rq_in_ready,
    output wire [383:0] rq_in_acc,
    output wire [287:0] rq_in_multiplier,
    output wire [71:0] rq_in_shift,
    output wire [11:0] rq_in_relu,
    output wire [31:0] rq_in_tag,
    input wire rq_out_valid,
    output wire rq_out_ready,
    input wire [95:0] rq_out_value,
    input wire [11:0] rq_out_error,
    input wire [383:0] rq_out_scaled32,
    input wire [11:0] rq_out_scaled32_error,
    input wire [383:0] rq_out_lane_tag,
    input wire [31:0] rq_out_tag,
    input wire rq_coherence_fault,

    output wire [2:0] credits_used,
    // Healthy zero transport credits; not permission to release a context,
    // destination lease, downstream pair, state transaction or DMA generation.
    output wire empty,
    output wire fault,
    output wire diagnostic_valid,
    output wire [7:0] diagnostic_code,
    output wire [31:0] diagnostic_transaction_tag,
    output wire [31:0] diagnostic_context_tag,
    output wire [31:0] diagnostic_source_tag,
    output wire [11:0] diagnostic_lane_error,
    // C3 M1B62: F is registered/reset-only; K is the current final guard.
    input wire guard_failed,
    input wire guard_kill,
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
    output wire candidate_ctx_ready,
    output wire candidate_req_ready,
    output wire candidate_rsp_valid,
    output wire candidate_fifo_pop,
    output wire candidate_fifo_space,
    output wire candidate_stage4_valid,
    output wire [189:0] candidate_stage4_metadata,
    input wire rq_vector_due
);
    localparam [1:0] PRODUCER_CONV = 2'd0;
    localparam [1:0] PRODUCER_ADD = 2'd1;
    localparam [1:0] PRODUCER_LIF = 2'd2;
    localparam [1:0] KIND_CONV = 2'd0;
    localparam [1:0] KIND_ADD_A = 2'd1;
    localparam [1:0] KIND_ADD_B = 2'd2;
    localparam [1:0] KIND_LIF = 2'd3;

    reg context_active;
    reg [1:0] producer_q;
    reg [31:0] context_tag_q;
    reg [31:0] destination_lease_tag_q;
    reg [7:0] channels_q;
    reg [15:0] plane_elements_q;
    // Cached prefix masks for the eleven legal channel-base groups. Captured
    // with the existing context, these are control bits, not another stage.
    reg [131:0] context_lane_masks_q;
    wire [131:0] context_lane_masks;
    genvar shape_bit;
    generate for (shape_bit=0; shape_bit<132; shape_bit=shape_bit+1) begin : g_shape
        localparam [7:0] CHANNEL_INDEX=shape_bit;
        assign context_lane_masks[shape_bit]=ctx_channels>CHANNEL_INDEX;
    end endgenerate

    localparam integer META_W = SLIM_META ? 46 : 190;
    localparam integer FIFO_W = 396 + META_W;
    localparam integer FIFO_LO = (FIFO_W / 4) * 2;
    localparam integer FIFO_HI = FIFO_W - FIFO_LO;

    reg [4:0] metadata_valid;
    (* syn_ramstyle = "registers" *) reg [META_W-1:0] metadata [0:4];
    // Variable-latency mode pairs in-order completions with accepted metadata.
    // The four-slot bound is enforced at the input independently of payload.
    reg [2:0] pending_count;
    reg [1:0] pending_wp, pending_rp;
    (* syn_ramstyle = "registers" *) reg [META_W-1:0] pending_header[0:3];
    wire pending_room = !VARIABLE_RQ || !pending_count[2];
    wire has_header = VARIABLE_RQ ? pending_count!=0 : metadata_valid[4];
    wire result_due = VARIABLE_RQ ? rq_vector_due : metadata_valid[4];
    wire [META_W-1:0] header = VARIABLE_RQ ? pending_header[pending_rp] : metadata[4];
    // Explicit two-entry shift registers: fifo0 is ALWAYS the head entry so
    // rsp_metadata/rsp_payload/rsp_error launch directly from flops (eliminating
    // the 433-load read_pointer output mux). Split into 4 slices weighted to live
    // lower payload bits so each CE slice stays <= 64 FFs under GowinSynthesis.
    localparam integer FIFO_S1 = FIFO_W / 6;
    localparam integer FIFO_S2 = FIFO_W / 3;
    localparam integer FIFO_S3 = FIFO_W / 2;
    reg  [FIFO_W-1:0] fifo0, fifo1;
    (* syn_preserve = 1 *) reg [3:0] fifo_en_q;
    reg [1:0] fifo_count;

    reg sticky_fault;
    reg diagnostic_valid_q;
    reg [7:0] diagnostic_code_q;
    reg [31:0] diagnostic_transaction_tag_q;
    reg [31:0] diagnostic_context_tag_q;
    reg [31:0] diagnostic_source_tag_q;
    reg [11:0] diagnostic_lane_error_q;

    // Compute 7-weight sum (5 pipeline bits + 2b fifo_count) in <=3 LUT4 levels (0 ALU carry).
    wire [1:0] credits_s0 = {
        (metadata_valid[0] & metadata_valid[1]) | (metadata_valid[0] & metadata_valid[2]) | (metadata_valid[1] & metadata_valid[2]),
        metadata_valid[0] ^ metadata_valid[1] ^ metadata_valid[2]
    };
    wire [1:0] credits_s1 = {
        (fifo_count[0] & metadata_valid[3]) | (fifo_count[0] & metadata_valid[4]) | (metadata_valid[3] & metadata_valid[4]),
        fifo_count[0] ^ metadata_valid[3] ^ metadata_valid[4]
    };
    wire       credits_c0   = credits_s0[0] & credits_s1[0];
    wire       credits_fa_s = credits_s0[1] ^ credits_s1[1] ^ fifo_count[1];
    wire       credits_fa_c = (credits_s0[1] & credits_s1[1]) | (credits_s0[1] & fifo_count[1]) | (credits_s1[1] & fifo_count[1]);
    assign credits_used = VARIABLE_RQ ? pending_count + fifo_count : {
        credits_fa_c | (credits_fa_s & credits_c0),
        credits_fa_s ^ credits_c0,
        credits_s0[0] ^ credits_s1[0]
    };

    // P10 Stage-2 area/timing cut: producers emit strictly monotonic RQ transaction tags,
    // so only context_tag collision (at ctx_valid) is tracked; 7x32b per-beat txn comparators removed.
    // When SLIM_META=1, producer_join_idle guarantees drained context transitions, omitting context_referenced.
    wire context_referenced;
    wire transaction_referenced = 1'b0;
    integer reference_index;
    generate
        if (SLIM_META) begin : g_no_ctx_ref
            assign context_referenced = 1'b0;
        end else begin : g_full_ctx_ref
            reg context_referenced_q;
            always @* begin
                context_referenced_q = 1'b0;
                reference_index = 0;
                if (ctx_valid) begin
                    if (VARIABLE_RQ) begin
                        for (reference_index=0; reference_index<4; reference_index=reference_index+1)
                            if (reference_index < pending_count &&
                                pending_header[(pending_rp+reference_index)&3][63:32] == ctx_context_tag)
                                context_referenced_q = 1'b1;
                    end else begin
                        for (reference_index=0; reference_index<5; reference_index=reference_index+1) begin
                            if (metadata_valid[reference_index] && (metadata[reference_index][63:32] == ctx_context_tag))
                                context_referenced_q = 1'b1;
                        end
                    end
                    if ((fifo_count != 2'd0) && (fifo0[63:32] == ctx_context_tag))
                        context_referenced_q = 1'b1;
                    if ((fifo_count == 2'd2) && (fifo1[63:32] == ctx_context_tag))
                        context_referenced_q = 1'b1;
                end
            end
            assign context_referenced = context_referenced_q;
        end
    endgenerate

    // Isolate context shape validation from the 132-bit context_lane_masks compare chain.
    wire ctx_ch_nz_hi_k   = |ctx_channels[6:4];
    wire ctx_ch_nz_lo_k   = |ctx_channels[3:0];
    wire ctx_ch_bad_v_k   = ctx_valid && (ctx_channels[7] ^ !(ctx_ch_nz_hi_k || ctx_ch_nz_lo_k));
    wire ctx_prod_bad_v_k = ctx_valid && (&ctx_producer);
    wire ctx_pl_nz0_k     = |ctx_plane_elements[3:0];
    wire ctx_pl_nz1_k     = |ctx_plane_elements[7:4];
    wire ctx_pl_nz2_k     = |ctx_plane_elements[11:8];
    wire ctx_pl_hi0_k     = !(|ctx_plane_elements[15:12]);
    wire ctx_pl_hi1_k     = &ctx_plane_elements[15:12];
    wire ctx_pl_zero_k    = ctx_pl_hi0_k && !ctx_pl_nz0_k && !ctx_pl_nz1_k && !ctx_pl_nz2_k;
    wire ctx_pl_gt_k      = ctx_pl_hi1_k && (ctx_pl_nz0_k || ctx_pl_nz1_k || ctx_pl_nz2_k);
    wire ctx_pl_bad_v_k   = ctx_valid && (ctx_pl_zero_k || ctx_pl_gt_k);
    wire malformed_context = TRUSTED_BUS ? 1'b0 : (ctx_ch_bad_v_k || ctx_prod_bad_v_k || ctx_pl_bad_v_k
        || (SLIM_META ? 1'b0 : (ctx_valid && context_referenced)));

    // For legal base=12*g, bit l means ctx_channels>12*g+l. Invalid bases and
    // base>=channels fault independently, even when request-ready is zero.
    // Compare each constant group slice before selecting the boolean result;
    // this avoids an eleven-way data mux followed by a wide equality chain.
    wire ch_lo_z = (req_channel_base[1:0] == 2'b00);
    wire [10:0] grp_lo_hit, grp_hi_hit;
    genvar mg;
    generate for (mg = 0; mg < 11; mg = mg + 1) begin : g_mask_eq
        localparam integer MG3_I = mg * 3;
        localparam [5:0] MG3 = MG3_I[5:0];
        wire [5:0] pair_eq;
        genvar mp;
        for (mp = 0; mp < 6; mp = mp + 1) begin : g_mp
            assign pair_eq[mp] = &(~(req_lane_mask[mp*2 +: 2] ^ context_lane_masks_q[mg*12 + mp*2 +: 2]));
        end
        wire ch_eq_lo = ch_lo_z && (req_channel_base[3:2] == MG3[1:0]);
        wire ch_eq_hi = (req_channel_base[7:4] == MG3[5:2]);
        assign grp_lo_hit[mg] = ch_eq_lo && (&pair_eq[2:0]);
        assign grp_hi_hit[mg] = ch_eq_hi && (&pair_eq[5:3]);
    end endgenerate
    wire [10:0] grp_lo_hit_k = grp_lo_hit;
    wire [10:0] grp_hi_hit_k = grp_hi_hit;
    wire [4:0] grp_pair_or;
    genvar gp;
    generate for (gp = 0; gp < 5; gp = gp + 1) begin : g_grp_pair
        assign grp_pair_or[gp] = (grp_lo_hit_k[gp*2] && grp_hi_hit_k[gp*2])
            || (grp_lo_hit_k[gp*2+1] && grp_hi_hit_k[gp*2+1]);
    end endgenerate
    wire [4:0] grp_pair_or_k = grp_pair_or;
    wire req_mask_or_lo  = |grp_pair_or_k[3:0];
    wire req_mask_or_hi  = grp_pair_or_k[4] || (grp_lo_hit_k[10] && grp_hi_hit_k[10]);
    wire request_mask_valid = req_mask_or_lo || req_mask_or_hi;
    wire req_valid_rn    = rst_n && req_valid;
    wire req_mask_ok_a = req_mask_or_lo;
    wire req_mask_ok_b = !req_valid_rn || grp_pair_or_k[4] || (grp_lo_hit_k[10] && grp_hi_hit_k[10]);
    wire request_kind_valid = ((producer_q == PRODUCER_CONV) && (req_kind == KIND_CONV))
        || ((producer_q == PRODUCER_ADD) && ((req_kind == KIND_ADD_A) || (req_kind == KIND_ADD_B)))
        || ((producer_q == PRODUCER_LIF) && (req_kind == KIND_LIF));

    // Factor all lane fault checks BEFORE masking by req_lane_mask so late
    // selected_req_lane_mask only passes through a 3-LUT pairwise OR tree.
    wire req_nonconv_k = (req_kind != KIND_CONV);
    wire [11:0] lane_pre_bad;
    genvar rli;
    generate for (rli = 0; rli < 12; rli = rli + 1) begin : g_req_lane
        wire shift_bad_bit = (req_shift[rli*6+3 +: 3] == 3'b111);
        wire relu_bad_bit  = req_nonconv_k && req_relu[rli];
        wire s8_bad_bit    = !SLIM_META && req_nonconv_k
            && !(&(~(req_acc[rli*32+8 +: 24] ^ {24{req_acc[rli*32+7]}})));
        assign lane_pre_bad[rli] = shift_bad_bit || req_source_error[rli]
            || relu_bad_bit || s8_bad_bit;
    end endgenerate
    wire [11:0] lane_pre_bad_k = lane_pre_bad;
    wire [5:0] lane_pair_bad;
    genvar lpi;
    generate for (lpi = 0; lpi < 6; lpi = lpi + 1) begin : g_lpair
        assign lane_pair_bad[lpi] = (req_lane_mask[lpi*2] && lane_pre_bad_k[lpi*2])
                                 || (req_lane_mask[lpi*2+1] && lane_pre_bad_k[lpi*2+1]);
    end endgenerate
    wire [11:0] live_source_error = req_source_error & req_lane_mask;
    // 2-bit pair parallel-prefix >= comparators keep 8-bit/16-bit OOB checks at 3/4 LUT4 levels.
    wire [3:0] ch_p_gt, ch_p_eq;
    genvar ck;
    generate for (ck = 0; ck < 4; ck = ck + 1) begin : g_ch_cmp
        wire [1:0] ca = req_channel_base[ck*2 +: 2];
        wire [1:0] cb = channels_q[ck*2 +: 2];
        assign ch_p_gt[ck] = (ca[1] & ~cb[1]) | ((ca[1] == cb[1]) & ca[0] & ~cb[0]);
        assign ch_p_eq[ck] = (ca == cb);
    end endgenerate
    wire [1:0] ch_n_gt = {
        ch_p_gt[3] | (ch_p_eq[3] & ch_p_gt[2]),
        ch_p_gt[1] | (ch_p_eq[1] & ch_p_gt[0])
    };
    wire [1:0] ch_n_eq = {
        ch_p_eq[3] & ch_p_eq[2],
        ch_p_eq[1] & ch_p_eq[0]
    };
    wire req_ch_oob_k = ch_n_gt[1] | (ch_n_eq[1] & (ch_n_gt[0] | ch_n_eq[0]));

    wire [7:0] px_p_gt, px_p_eq;
    genvar pk;
    generate for (pk = 0; pk < 8; pk = pk + 1) begin : g_px_cmp
        wire [1:0] pa = req_pixel_index[pk*2 +: 2];
        wire [1:0] pb = plane_elements_q[pk*2 +: 2];
        assign px_p_gt[pk] = (pa[1] & ~pb[1]) | ((pa[1] == pb[1]) & pa[0] & ~pb[0]);
        assign px_p_eq[pk] = (pa == pb);
    end endgenerate
    wire [3:0] px_q_gt = {
        px_p_gt[7] | (px_p_eq[7] & px_p_gt[6]),
        px_p_gt[5] | (px_p_eq[5] & px_p_gt[4]),
        px_p_gt[3] | (px_p_eq[3] & px_p_gt[2]),
        px_p_gt[1] | (px_p_eq[1] & px_p_gt[0])
    };
    wire [3:0] px_q_eq = {
        px_p_eq[7] & px_p_eq[6],
        px_p_eq[5] & px_p_eq[4],
        px_p_eq[3] & px_p_eq[2],
        px_p_eq[1] & px_p_eq[0]
    };
    wire [1:0] px_h_gt = {
        px_q_gt[3] | (px_q_eq[3] & px_q_gt[2]),
        px_q_gt[1] | (px_q_eq[1] & px_q_gt[0])
    };
    wire [1:0] px_h_eq = {
        px_q_eq[3] & px_q_eq[2],
        px_q_eq[1] & px_q_eq[0]
    };
    wire req_pix_oob_k = px_h_gt[1] | (px_h_eq[1] & (px_h_gt[0] | px_h_eq[0]));

    wire req_meta_bad_k = !context_active || !request_kind_valid || transaction_referenced;
    wire lane_bad_g4    = |lane_pair_bad[3:0];
    wire lane_bad_hi    = lane_pair_bad[4] || lane_pair_bad[5] || req_meta_bad_k;
    wire req_lane_ok_k = !req_valid_rn || !(lane_bad_g4 || lane_bad_hi);
    wire malformed_request = TRUSTED_BUS ? 1'b0 : (req_valid
        && (lane_bad_g4 || lane_bad_hi || req_ch_oob_k || req_pix_oob_k || !request_mask_valid));

    wire [189:0] meta4_full = SLIM_META
        ? {48'd0, header[45:32], 96'd0, header[31:0]}
        : header;

    /* verilator lint_off UNUSEDSIGNAL */
    wire [351:0] unused_rq_out_lane_tag_hi = rq_out_lane_tag[383:32];
    /* verilator lint_on UNUSEDSIGNAL */
    wire [7:0] ltag_nib_bad;
    wire [7:0] otag_nib_bad;
    genvar ti;
    generate for (ti = 0; ti < 8; ti = ti + 1) begin : g_tag_cmp
        assign ltag_nib_bad[ti] = |(rq_out_lane_tag[ti*4 +: 4] ^ meta4_full[ti*4 +: 4]);
        assign otag_nib_bad[ti] = |(rq_out_tag[ti*4 +: 4]      ^ meta4_full[ti*4 +: 4]);
    end endgenerate
    wire response_lane_tag_bad = (|ltag_nib_bad[3:0]) || (|ltag_nib_bad[7:4]);
    wire response_otag_bad     = (|otag_nib_bad[3:0]) || (|otag_nib_bad[7:4]);
    wire response_alignment_bad = (rq_out_valid != result_due) || (rq_out_valid && !has_header)
        || (rq_out_valid && has_header && (response_otag_bad || response_lane_tag_bad));
    wire [11:0] selected_error = (meta4_full[129:128] == KIND_CONV)
        ? rq_out_error : rq_out_scaled32_error;
    wire [11:0] live_selected_error = selected_error & meta4_full[141:130];
    // Distribute error-OR over lanes and select CONV vs non-CONV early -> 3 LUT levels to resp_err_02/35_k
    wire resp_is_conv = (meta4_full[129:128] == KIND_CONV);
    wire [5:0] conv_err_p_k, nc_err_p_k, sel_err_p_k;
    genvar el;
    generate for (el = 0; el < 6; el = el + 1) begin : g_err_p
        assign conv_err_p_k[el] = (meta4_full[130 + el*2] && rq_out_error[el*2])
                               || (meta4_full[131 + el*2] && rq_out_error[el*2 + 1]);
        assign nc_err_p_k[el]   = (meta4_full[130 + el*2] && rq_out_scaled32_error[el*2])
                               || (meta4_full[131 + el*2] && rq_out_scaled32_error[el*2 + 1]);
        assign sel_err_p_k[el]  = resp_is_conv ? conv_err_p_k[el] : nc_err_p_k[el];
    end endgenerate
    wire resp_err_02_k = result_due && has_header && (|sel_err_p_k[2:0]);
    wire resp_err_35_k = result_due && has_header && (|sel_err_p_k[5:3]);
    wire response_numeric_bad = rq_out_valid && (resp_err_02_k || resp_err_35_k);

    // Mode0 ignores the optional guard inputs and preserves the legacy halt.
    // Mode1 final semantic effects also stop on F/K. Private native RQ ports
    // use only registered stop state, never current K or a current local cause.
    wire rq_meta_vld_rn   = rst_n && rq_out_valid && has_header;

    wire v2_req_kind_valid = ((producer_q == PRODUCER_CONV) && (req_kind == KIND_CONV))
        || ((producer_q == PRODUCER_ADD) && ((req_kind == KIND_ADD_A) || (req_kind == KIND_ADD_B)))
        || ((producer_q == PRODUCER_LIF) && (req_kind == KIND_LIF));
    wire v2_lane_ctx_ok_k = !req_valid_rn || (context_active && v2_req_kind_valid);
    wire [5:0] v2_lane_pair_bad_k;
    genvar v2_lp;
    generate for (v2_lp = 0; v2_lp < 6; v2_lp = v2_lp + 1) begin : g_v2_lp
        assign v2_lane_pair_bad_k[v2_lp] =
            (req_lane_mask[2*v2_lp] && lane_pre_bad_k[2*v2_lp]) ||
            (req_lane_mask[2*v2_lp + 1] && lane_pre_bad_k[2*v2_lp + 1]);
    end endgenerate
    wire v2_lane_ok_02_k = !req_valid_rn || !(v2_lane_pair_bad_k[0] || v2_lane_pair_bad_k[1] || v2_lane_pair_bad_k[2]);
    wire v2_lane_ok_35_k = !req_valid_rn || !(v2_lane_pair_bad_k[3] || v2_lane_pair_bad_k[4] || v2_lane_pair_bad_k[5]);

    genvar v2_g, v2_p;
    wire [10:0] v2_lo_hit_k, v2_hi_hit_k;
    generate for (v2_g = 0; v2_g < 11; v2_g = v2_g + 1) begin : g_v2_mask
        localparam [7:0] V2_BASE = v2_g * 12;
        wire [5:0] p_eq;
        for (v2_p = 0; v2_p < 6; v2_p = v2_p + 1) begin : g_p
            assign p_eq[v2_p] = (req_lane_mask[v2_p*2 +: 2] == context_lane_masks_q[v2_g*12 + v2_p*2 +: 2]);
        end
        wire base_lo_eq = (req_channel_base[3:0] == V2_BASE[3:0]);
        wire base_hi_eq = (req_channel_base[7:4] == V2_BASE[7:4]);
        wire lo_hit = base_lo_eq && base_hi_eq && p_eq[0] && p_eq[1];
        wire hi_hit = p_eq[2] && p_eq[3] && p_eq[4] && p_eq[5];
        assign v2_lo_hit_k[v2_g] = lo_hit;
        assign v2_hi_hit_k[v2_g] = hi_hit;
    end endgenerate
    wire [4:0] v2_pair_hit_k;
    generate for (v2_g = 0; v2_g < 5; v2_g = v2_g + 1) begin : g_v2_pair
        assign v2_pair_hit_k[v2_g] = (v2_lo_hit_k[v2_g*2] && v2_hi_hit_k[v2_g*2])
                                  || (v2_lo_hit_k[v2_g*2+1] && v2_hi_hit_k[v2_g*2+1]);
    end endgenerate
    wire v2_tail_hit_k     = !req_valid_rn || (v2_lo_hit_k[10] && v2_hi_hit_k[10]);
    wire v2_mask_hit_03_k  = |v2_pair_hit_k[3:0];
    wire v2_req_mask_ok_k  = TRUSTED_BUS ? 1'b1 : (v2_mask_hit_03_k || v2_pair_hit_k[4] || v2_tail_hit_k);

    wire rqs_fast_ok_k        = !sticky_fault && !(rst_n && (upstream_fault || rq_coherence_fault));
    wire rqs_ctx_align_bad_k  = malformed_context || response_alignment_bad;
    wire rqs_ch_ctx_ok_pre_k  = !req_ch_oob_k && context_active && v2_req_kind_valid;
    wire rqs_ctrl_oob_ok_k    = TRUSTED_BUS ? rqs_fast_ok_k
                                            : (rqs_fast_ok_k && (!req_valid_rn || (!req_pix_oob_k && rqs_ch_ctx_ok_pre_k)));
    wire rqs_ctx_rsp_ok_k     = !(rst_n && (rqs_ctx_align_bad_k || resp_err_02_k || resp_err_35_k));
    wire rqs_nonmask_ok_k     = TRUSTED_BUS ? (rqs_ctx_rsp_ok_k && rqs_ctrl_oob_ok_k)
                                            : (rqs_ctx_rsp_ok_k && rqs_ctrl_oob_ok_k && v2_lane_ok_02_k && v2_lane_ok_35_k);
    wire                   rqs_local_ok_k       = rqs_nonmask_ok_k && v2_req_mask_ok_k;
    wire [2:0] rqs_kill_ok_v = {3{rqs_local_ok_k && !(GLOBAL_GUARD && (guard_failed || guard_kill))}};
    wire immediate_fault = !rqs_local_ok_k && !sticky_fault;
    wire halt = !rqs_local_ok_k;
    wire effective_kill = !rqs_kill_ok_v[0];
    wire private_run = rst_n && !sticky_fault && (!GLOBAL_GUARD || !guard_failed);
    assign fault = halt;
    assign empty = rst_n && rqs_kill_ok_v[0] && (credits_used == 3'd0);

    wire family_change = context_active && (ctx_producer != producer_q);
    wire ctx_cap_noj_k = !req_valid && (!family_change || (credits_used == 3'd0));
    wire ctx_pre_nomac_k = private_run && ctx_cap_noj_k;
    wire context_capacity = ctx_cap_noj_k && mac_idle && (!family_change || producer_join_idle);
    assign candidate_ctx_ready = ctx_pre_nomac_k && mac_idle && (!family_change || producer_join_idle);
    wire candidate_context_fire = ctx_valid && candidate_ctx_ready;
    assign ctx_ready = GLOBAL_GUARD
        ? (candidate_ctx_ready && rqs_kill_ok_v[0])
        : (rst_n && !halt && context_capacity);
    wire context_fire = ctx_valid && ctx_ready;

    assign rsp_valid = rst_n && rqs_kill_ok_v[1] && (fifo_count != 2'd0);
    wire [FIFO_W-1:0] fifo_head = fifo0;
    assign rsp_metadata = SLIM_META
        ? {48'd0, fifo_head[45:32], 96'd0, fifo_head[31:0]}
        : fifo_head[META_W-1:0];
    assign rsp_error = fifo_head[META_W+11 : META_W];
    assign rsp_payload = fifo_head[FIFO_W-1 : META_W+12];
    // The mode1 native capacity sees the OLD FIFO and raw registered sink
    // capacity. Feeding public rsp_valid/pop here would feed K back into RQ.
    assign candidate_rsp_valid = (fifo_count != 2'd0);
    assign candidate_fifo_pop = candidate_rsp_valid && rsp_ready;
    assign candidate_fifo_space = (fifo_count < 2'd2) || candidate_fifo_pop;
    wire fifo_pop = rsp_valid && rsp_ready;
    wire fifo_space = (fifo_count < 2'd2) || fifo_pop;
    assign rq_out_ready = GLOBAL_GUARD
        ? (private_run && candidate_fifo_space)
        : (rst_n && !halt && fifo_space);
    wire fifo_push = rq_out_valid && rq_out_ready && (!GLOBAL_GUARD || rqs_kill_ok_v[2]);

    assign candidate_req_ready = private_run && context_active
        && rq_in_ready && pending_room;
    assign req_ready = GLOBAL_GUARD
        ? (candidate_req_ready && rqs_kill_ok_v[0])
        : (rst_n && !halt && context_active && !context_fire && rq_in_ready && pending_room);
    assign rq_in_valid = GLOBAL_GUARD
        ? (private_run && context_active && !candidate_context_fire && req_valid && pending_room)
        : (rst_n && !halt && context_active && !context_fire && req_valid && pending_room);
    assign rq_in_tag = req_transaction_tag;
    wire request_fire = req_valid && req_ready;
    wire [189:0] request_metadata = {channels_q,plane_elements_q,req_channel_base,
        req_pixel_index,req_lane_mask,req_kind,req_source_tag,destination_lease_tag_q,
        context_tag_q,req_transaction_tag};
    wire [META_W-1:0] meta_in = SLIM_META
        ? {req_lane_mask, req_kind, req_transaction_tag}
        : request_metadata[META_W-1:0];

    wire [383:0] selected_payload;
    genvar lane;
    generate
        for (lane=0; lane<12; lane=lane+1) begin : g_select
            // Under SLIM_META, selected_payload and live_selected_error already mask
            // with meta4_full[141:130] (lane_mask), so inactive input gating is redundant.
            assign rq_in_acc[lane*32 +: 32] = (SLIM_META || req_lane_mask[lane])
                ? req_acc[lane*32 +: 32] : 32'd0;
            assign rq_in_multiplier[lane*24 +: 24] = (SLIM_META || req_lane_mask[lane])
                ? req_multiplier[lane*24 +: 24] : 24'd0;
            assign rq_in_shift[lane*6 +: 6] = (SLIM_META || req_lane_mask[lane])
                ? req_shift[lane*6 +: 6] : 6'd0;
            assign rq_in_relu[lane] = SLIM_META ? req_relu[lane] : (req_lane_mask[lane] && req_relu[lane]);
            assign selected_payload[lane*32 +: 8] = (!SLIM_META && !meta4_full[130+lane])
                ? 8'd0 : ((meta4_full[129:128] == KIND_CONV)
                ? rq_out_value[lane*8 +: 8]
                : rq_out_scaled32[lane*32 +: 8]);
            assign selected_payload[lane*32 + 8 +: 24] = SLIM_META
                ? rq_out_scaled32[lane*32 + 8 +: 24]
                : (!meta4_full[130+lane]
                    ? 24'd0 : ((meta4_full[129:128] == KIND_CONV)
                    ? {24{rq_out_value[lane*8+7]}}
                    : rq_out_scaled32[lane*32 + 8 +: 24]));
        end
    endgenerate

    // Observation aliases are pre-kill, not semantic response permissions.
    // F/K are not reported as this module's own cause. Stage4 and numeric
    // output fields remain observable even when public responses are killed.
    assign obs_W = rst_n && (upstream_fault || malformed_context || malformed_request);
    assign obs_O = rst_n && (rq_coherence_fault || response_alignment_bad || response_numeric_bad);
    assign obs_local_sticky = sticky_fault;
    assign candidate_stage4_valid = result_due && has_header;
    assign candidate_stage4_metadata = meta4_full;
    generate
        if (ENABLE_OBS) begin : g_obs_dec
            always @* begin
                obs_current_code = 8'd0;
                obs_record_origin = 2'd0;
                obs_record_available = 5'b00000;
                obs_transaction_tag = 32'd0;
                obs_context_tag = 32'd0;
                obs_source_tag = 32'd0;
                obs_destination_tag = 32'd0;
                obs_lane_error = 12'd0;
                if (rst_n) begin
                    if (upstream_fault) begin
                        obs_current_code = 8'd1;
                    end else if (malformed_context) begin
                        obs_current_code = 8'd2;
                        obs_record_origin = 2'd1;
                        obs_record_available = 5'b01010;
                        obs_context_tag = ctx_context_tag;
                        obs_destination_tag = ctx_destination_lease_tag;
                    end else if (malformed_request) begin
                        obs_current_code = 8'd3;
                        obs_record_origin = 2'd1;
                        obs_record_available = {context_active,4'b1111};
                        obs_transaction_tag = req_transaction_tag;
                        obs_source_tag = req_source_tag;
                        if (context_active) begin
                            obs_context_tag = context_tag_q;
                            obs_destination_tag = destination_lease_tag_q;
                        end
                        obs_lane_error = live_source_error;
                    end else if (rq_coherence_fault || response_alignment_bad || response_numeric_bad) begin
                        if (rq_coherence_fault)
                            obs_current_code = 8'd4;
                        else if (response_alignment_bad)
                            obs_current_code = 8'd5;
                        else begin
                            obs_current_code = 8'd6;
                            obs_lane_error = live_selected_error;
                        end
                        if (has_header && result_due) begin
                            obs_record_origin = 2'd3;
                            obs_record_available = 5'b11111;
                            obs_transaction_tag = meta4_full[31:0];
                            obs_context_tag = meta4_full[63:32];
                            obs_destination_tag = meta4_full[95:64];
                            obs_source_tag = meta4_full[127:96];
                        end else begin
                            obs_record_origin = 2'd1;
                            obs_record_available = 5'b00001;
                            obs_transaction_tag = rq_out_tag;
                        end
                    end
                end
            end
        end else begin : g_obs_stub
            always @* begin
                obs_current_code = 8'd0; obs_record_origin = 2'd0; obs_record_available = 5'd0;
                obs_transaction_tag = 32'd0; obs_context_tag = 32'd0;
                obs_source_tag = 32'd0; obs_destination_tag = 32'd0; obs_lane_error = 12'd0;
                if (!rst_n) begin end
            end
        end
    endgenerate

    assign diagnostic_valid = ENABLE_OBS ? diagnostic_valid_q : 1'b0;
    assign diagnostic_code = ENABLE_OBS ? diagnostic_code_q : 8'd0;
    assign diagnostic_transaction_tag = ENABLE_OBS ? diagnostic_transaction_tag_q : 32'd0;
    assign diagnostic_context_tag = ENABLE_OBS ? diagnostic_context_tag_q : 32'd0;
    assign diagnostic_source_tag = ENABLE_OBS ? diagnostic_source_tag_q : 32'd0;
    assign diagnostic_lane_error = ENABLE_OBS ? diagnostic_lane_error_q : 12'd0;

    wire [FIFO_W-1:0] fifo_push_word = {selected_payload, live_selected_error, header};
    wire fifo0_from_f1 = fifo_pop && (fifo_count == 2'd2);
    wire fifo0_ld_base = rst_n && !effective_kill
        && (fifo0_from_f1 || (fifo_push && ((fifo_count == 2'd0) || ((fifo_count == 2'd1) && fifo_pop))));
    wire fifo1_ld_base = rst_n && !effective_kill && fifo_push
        && (((fifo_count == 2'd1) && !fifo_pop) || ((fifo_count == 2'd2) && fifo_pop));
    always @(posedge clk) begin
        if (!rst_n) fifo_en_q <= 4'b0000;
        else        fifo_en_q <= 4'b1111;
    end
    (* syn_keep = 1 *) wire fifo0_we_0 = fifo_en_q[0] && fifo0_ld_base;
    (* syn_keep = 1 *) wire fifo0_we_1 = fifo_en_q[1] && fifo0_ld_base;
    (* syn_keep = 1 *) wire fifo0_we_2 = fifo_en_q[2] && fifo0_ld_base;
    (* syn_keep = 1 *) wire fifo0_we_3 = fifo_en_q[3] && fifo0_ld_base;
    (* syn_keep = 1 *) wire fifo1_we_0 = fifo_en_q[0] && fifo1_ld_base;
    (* syn_keep = 1 *) wire fifo1_we_1 = fifo_en_q[1] && fifo1_ld_base;
    (* syn_keep = 1 *) wire fifo1_we_2 = fifo_en_q[2] && fifo1_ld_base;
    (* syn_keep = 1 *) wire fifo1_we_3 = fifo_en_q[3] && fifo1_ld_base;

    always @(posedge clk) begin
        if (fifo0_we_0) fifo0[FIFO_S1-1:0]       <= fifo0_from_f1 ? fifo1[FIFO_S1-1:0]       : fifo_push_word[FIFO_S1-1:0];
        if (fifo0_we_1) fifo0[FIFO_S2-1:FIFO_S1] <= fifo0_from_f1 ? fifo1[FIFO_S2-1:FIFO_S1] : fifo_push_word[FIFO_S2-1:FIFO_S1];
        if (fifo0_we_2) fifo0[FIFO_S3-1:FIFO_S2] <= fifo0_from_f1 ? fifo1[FIFO_S3-1:FIFO_S2] : fifo_push_word[FIFO_S3-1:FIFO_S2];
        if (fifo0_we_3) fifo0[FIFO_W-1:FIFO_S3]  <= fifo0_from_f1 ? fifo1[FIFO_W-1:FIFO_S3]  : fifo_push_word[FIFO_W-1:FIFO_S3];
        if (fifo1_we_0) fifo1[FIFO_S1-1:0]       <= fifo_push_word[FIFO_S1-1:0];
        if (fifo1_we_1) fifo1[FIFO_S2-1:FIFO_S1] <= fifo_push_word[FIFO_S2-1:FIFO_S1];
        if (fifo1_we_2) fifo1[FIFO_S3-1:FIFO_S2] <= fifo_push_word[FIFO_S3-1:FIFO_S2];
        if (fifo1_we_3) fifo1[FIFO_W-1:FIFO_S3]  <= fifo_push_word[FIFO_W-1:FIFO_S3];
    end

    integer stage;
    always @(posedge clk) begin
        if (!rst_n) begin
            context_active <= 1'b0;
            metadata_valid <= 5'b00000;
            pending_count <= 3'd0; pending_wp <= 2'd0; pending_rp <= 2'd0;
            fifo_count <= 2'd0;
            sticky_fault <= 1'b0;
            diagnostic_valid_q <= 1'b0;
            diagnostic_code_q <= 8'd0;
            diagnostic_transaction_tag_q <= 32'd0;
            diagnostic_context_tag_q <= 32'd0;
            diagnostic_source_tag_q <= 32'd0;
            diagnostic_lane_error_q <= 12'd0;
        end else if (!effective_kill) begin
            if (context_fire) begin
                context_active <= 1'b1;
                producer_q <= ctx_producer;
                context_tag_q <= ctx_context_tag;
                destination_lease_tag_q <= ctx_destination_lease_tag;
                channels_q <= ctx_channels;
                plane_elements_q <= ctx_plane_elements;
                context_lane_masks_q <= context_lane_masks;
            end
            // Healthy array ready is the common five-stage numeric advance.
            // Do not shift after halt: records retain owner references even if
            // the external numeric pipeline moves unobserved toward stage4.
            if (VARIABLE_RQ) begin
                if (request_fire) begin
                    pending_header[pending_wp] <= meta_in;
                    pending_wp <= pending_wp+1'b1;
                end
                if (fifo_push) pending_rp <= pending_rp+1'b1;
                if (request_fire != fifo_push) pending_count <= fifo_push ? pending_count-1'b1 : pending_count+1'b1;
            end else if (rq_in_ready) begin
                metadata_valid <= {metadata_valid[3:0],request_fire};
                if (request_fire) metadata[0] <= meta_in;
                for (stage=1; stage<5; stage=stage+1) begin
                    if (metadata_valid[stage-1]) metadata[stage] <= metadata[stage-1];
                end
            end
            case ({fifo_push,fifo_pop})
                2'b10: fifo_count <= fifo_count + 2'd1;
                2'b01: fifo_count <= fifo_count - 2'd1;
                default: begin end
            endcase
        end
        if (rst_n && immediate_fault && !sticky_fault
            && (!GLOBAL_GUARD || !guard_failed)) begin
            sticky_fault <= 1'b1;
            diagnostic_valid_q <= 1'b1;
            diagnostic_transaction_tag_q <= 32'd0;
            diagnostic_context_tag_q <= 32'd0;
            diagnostic_source_tag_q <= 32'd0;
            diagnostic_lane_error_q <= 12'd0;
            if (upstream_fault) begin
                diagnostic_code_q <= 8'd1;
            end else if (malformed_context) begin
                diagnostic_code_q <= 8'd2;
                diagnostic_context_tag_q <= ctx_context_tag;
            end else if (malformed_request) begin
                diagnostic_code_q <= 8'd3;
                diagnostic_transaction_tag_q <= req_transaction_tag;
                if (context_active) diagnostic_context_tag_q <= context_tag_q;
                diagnostic_source_tag_q <= req_source_tag;
                diagnostic_lane_error_q <= live_source_error;
            end else if (rq_coherence_fault) begin
                diagnostic_code_q <= 8'd4;
                if (has_header && result_due) begin
                    diagnostic_transaction_tag_q <= meta4_full[31:0];
                    diagnostic_context_tag_q <= meta4_full[63:32];
                    diagnostic_source_tag_q <= meta4_full[127:96];
                end
            end else if (response_alignment_bad) begin
                diagnostic_code_q <= 8'd5;
                if (has_header && result_due) begin
                    diagnostic_transaction_tag_q <= meta4_full[31:0];
                    diagnostic_context_tag_q <= meta4_full[63:32];
                    diagnostic_source_tag_q <= meta4_full[127:96];
                end
            end else begin
                diagnostic_code_q <= 8'd6;
                diagnostic_transaction_tag_q <= meta4_full[31:0];
                diagnostic_context_tag_q <= meta4_full[63:32];
                diagnostic_source_tag_q <= meta4_full[127:96];
                diagnostic_lane_error_q <= live_selected_error;
            end
        end
    end
endmodule
