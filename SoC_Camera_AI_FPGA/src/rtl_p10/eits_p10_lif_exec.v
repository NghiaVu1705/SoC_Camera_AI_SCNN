// eits_p10_lif_exec.v - P12-08 LIF executor integrating canonical LIF cluster
// (eits_lif_serial_join, eits_lif_vector, eits_lif_state_store_guarded,
//  eits_spike_store) with DDR R4 (LIF cfg + p4_current) / W3 (7,680B S1
//  spikes) and u_nd (eits_shared_numeric_domain) lif_rq_* lanes.
//
// Contract (Spec 6.5 R-EX-08, App E node 9):
//   - Shape: C=64, H=24, W=40, Cin=64, in_H=24, in_W=40, 32B-aligned bases.
//   - Config: 2944 bits (368 bytes = 12 DDR beats) at LIF_CFG_ADDR loaded once
//     per dp_rst_n epoch via R4, then re-bound with cfg_tag = nc_frame_cfg[223:192]
//     at start of each LIF job.
//   - Cold/Warm state: controlled by nc_state_valid -> cmd_force_cold = !nc_state_valid,
//     with monotonic frame counter across OP_COMMIT -> OP_BEGIN warm transitions.
//   - Output: 7,680 bytes packed S1 spikes (3840 x 16b words = 240 x 256b beats)
//     drained from eits_spike_store via W3 to nc_dst_base for DENSE-S1 node 10.
module eits_p10_lif_exec #(
    parameter integer     DMA_TIMEOUT  = 1024,
    parameter integer     MAX_WR_OUT   = 3,
    parameter [31:0]      LIF_CFG_ADDR = 32'h1026_E140
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         guard_failed,
    input  wire         guard_kill,

    // P10 node_exec hand-off
    input  wire         lif_start,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [7:0]   nc_node,
    input  wire [7:0]   nc_flags,
    input  wire [1:0]   nc_model,
    input  wire [15:0]  nc_frame_id,
    input  wire [839:0] nc_frame_cfg,
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire [3:0]   nc_op,
    input  wire [3:0]   nc_profile,
    input  wire [7:0]   nc_c,
    input  wire [9:0]   nc_h,
    input  wire [9:0]   nc_w,
    input  wire [7:0]   nc_cin,
    input  wire [9:0]   nc_in_h,
    input  wire [9:0]   nc_in_w,
    input  wire [31:0]  nc_src_a_base,
    input  wire [31:0]  nc_dst_base,
    input  wire         nc_state_valid,
    output wire         lif_busy,
    output wire         lif_done_valid,
    input  wire         lif_done_ready,
    output wire         lif_fault,
    output wire [7:0]   lif_fault_code,
    output wire         lif_progress,
    output wire         cf_lif_fault,

    // DDR read requester R4
    output wire         rq_valid,
    input  wire         rq_ready,
    output wire [31:0]  rq_addr,
    output wire [7:0]   rq_beats,
    input  wire         rd_valid,
    output wire         rd_ready,
    input  wire [255:0] rd_data,
    input  wire         rd_last,
    input  wire         rd_error,

    // DDR write requester W3
    output wire         wq_valid,
    input  wire         wq_ready,
    output wire [31:0]  wq_addr,
    output wire [255:0] wq_data,
    output wire [31:0]  wq_mask,
    output wire         wq_last,
    input  wire         wr_done,
    input  wire         wr_err,

    // Shared Numeric Domain (u_nd) owner/context + lif_rq_* + publication
    output wire         nd_owner_cmd_valid,
    input  wire         nd_owner_cmd_ready,
    output wire [1:0]   nd_owner_cmd_op,
    output wire [1:0]   nd_owner_cmd_producer,
    output wire [63:0]  nd_owner_cmd_numeric_lease,
    output wire [63:0]  nd_owner_cmd_job,
    output wire [31:0]  nd_owner_cmd_tag,
    output wire         nd_owner_cmd_registry_valid,
    output wire         nd_owner_cmd_quiescent,
    output wire [511:0] nd_owner_cmd_reference_bundle,
    output wire [6:0]   nd_owner_cmd_reference_available,
    output wire         nd_owner_cmd_reference_valid,
    output wire         lif_join_drained,
    output wire         nd_ctx_valid,
    input  wire         nd_ctx_ready,
    output wire [1:0]   nd_ctx_producer,
    output wire [31:0]  nd_ctx_context_tag,
    output wire [31:0]  nd_ctx_destination_lease_tag,
    output wire [7:0]   nd_ctx_channels,
    output wire [15:0]  nd_ctx_plane_elements,
    input  wire [2:0]   nd_rq_credits_used,
    input  wire         nd_rq_fault,
    input  wire         nd_rq_coh_fault,
    input  wire         nd_pub_ctx_valid,
    input  wire [1:0]   nd_pub_ctx_producer,
    input  wire [31:0]  nd_pub_context_tag,
    input  wire [31:0]  nd_pub_destination_tag,
    input  wire [7:0]   nd_pub_channels,
    input  wire [15:0]  nd_pub_plane,

    output wire         lif_rq_req_valid,
    input  wire         lif_rq_req_ready,
    output wire [1:0]   lif_rq_req_kind,
    output wire [31:0]  lif_rq_req_transaction_tag,
    output wire [31:0]  lif_rq_req_source_tag,
    output wire [11:0]  lif_rq_req_lane_mask,
    output wire [15:0]  lif_rq_req_pixel_index,
    output wire [7:0]   lif_rq_req_channel_base,
    output wire [383:0] lif_rq_req_acc,
    output wire [287:0] lif_rq_req_multiplier,
    output wire [71:0]  lif_rq_req_shift,
    output wire [11:0]  lif_rq_req_relu,
    output wire [11:0]  lif_rq_req_source_error,
    input  wire         lif_rq_rsp_valid,
    output wire         lif_rq_rsp_ready,
    input  wire [189:0] lif_rq_rsp_metadata,
    input  wire [383:0] lif_rq_rsp_payload,
    input  wire [11:0]  lif_rq_rsp_error
);
    localparam integer TMO_I = (DMA_TIMEOUT < 1) ? 1 : DMA_TIMEOUT;
    localparam integer TW    = $clog2(TMO_I + 1);
    localparam integer WRL_I = (MAX_WR_OUT < 1) ? 1 : ((MAX_WR_OUT > 3) ? 3 : MAX_WR_OUT);
    localparam [1:0]   WR_LIM = WRL_I[1:0];

    localparam [3:0] OP_LIF   = 4'd2;
    localparam [7:0] FC_SHAPE = 8'h02,
                     FC_DMA   = 8'h07,
                     FC_NUM   = 8'h09,
                     FC_LIF   = 8'h0A,
                     FC_INT   = 8'h0B;

    localparam [3:0] ST_IDLE       = 4'd0,
                     ST_CFG_RD     = 4'd1,
                     ST_CFG_PUSH   = 4'd2,
                     ST_ND_ACQ     = 4'd3,
                     ST_ND_CTX     = 4'd4,
                     ST_ST_BEGIN   = 4'd5,
                     ST_SPK_CLAIM  = 4'd6,
                     ST_SESS_START = 4'd7,
                     ST_RUN        = 4'd8,
                     ST_ST_COMMIT  = 4'd9,
                     ST_SPK_SEAL   = 4'd10,
                     ST_DRAIN      = 4'd11,
                     ST_WAIT_WR    = 4'd12,
                     ST_SPK_RETIRE = 4'd13,
                     ST_SPK_REL    = 4'd14,
                     ST_ND_REL     = 4'd15;
    // Note: ST_DONE and ST_FAULT use extra sub-state registers (done_q / fault_q)
    // so 4-bit state_q covers all active pipeline steps cleanly.

    localparam [63:0] HUB_LEASE = 64'h4C49_4648_0000_0001;
    localparam [31:0] HUB_CORR  = 32'h4C49_4330;
    localparam [31:0] SPK_BCORR = 32'h5350_4B30;
    localparam [31:0] LIF_EPOCH = 32'h0000_0001;

    // ------------------------------------------------------------------ state & latched config
    reg [3:0]    state_q;
    reg          done_q;
    reg          fault_q;
    reg [7:0]    fault_code_q;
    reg          prog_q;
    reg [TW-1:0] tmo_cnt_q;

    reg [31:0]   src_a_q, dst_q;
    reg          warm_req_q;
    reg          warm_actual_q;
    reg [31:0]   j_base_q, drain_tag_base_q;
    reg [63:0]   lease_q, job_q;
    reg [31:0]   claim_q, num_tag_q, ctx_tag_q, dst_tag_q;
    reg [63:0]   lif_frame_q;

    // 2944-bit LIF config cache in 2 SP BSRAMs (64 x 46b, loaded once per dp_rst_n)
    reg          cfg_loaded_q;
    (* syn_ramstyle = "block_ram" *) reg [45:0] cfg_ram [0:63];
    reg [45:0]   cfg_ram_rdata_q;
    reg [59:0]   cfg_acc_q;
    reg [8:0]    cfg_rd_bits_q;
    reg [5:0]    cfg_acc_bits_q;
    reg [6:0]    cfg_wr_ch_q;
    reg          cfg_beats_done_q;
    // Split 552-bit config into twelve 46-bit slots so each slot CE fans out to only 46 FFs (never LW)
    (* syn_ramstyle = "registers" *) reg  [45:0]  grp_cfg_slot_q [0:11];
    wire [551:0] grp_cfg_q = {
        grp_cfg_slot_q[11], grp_cfg_slot_q[10], grp_cfg_slot_q[9], grp_cfg_slot_q[8],
        grp_cfg_slot_q[7],  grp_cfg_slot_q[6],  grp_cfg_slot_q[5], grp_cfg_slot_q[4],
        grp_cfg_slot_q[3],  grp_cfg_slot_q[2],  grp_cfg_slot_q[1], grp_cfg_slot_q[0]
    };
    reg [2:0]    grp_loaded_id_q;
    reg          grp_ld_done_q;
    reg          grp_ld_active_q;
    reg [2:0]    grp_ld_grp_q;
    reg [3:0]    grp_ld_i_q;
    reg [3:0]    cfg_beat_q;
    reg          cfg_rq_sent_q;
    reg          cfg_bad_q;
    reg          nd_rq_fault_q;
    reg          child_lif_fault_q, st_ddr_dma_err_q, st_ddr_proto_err_q;
    reg          lif_tmo_hit_q;
    reg          lif_tmo_clr_q;
    reg          nd_credits_zero_q;
    reg          cfg_range_bad_q;

    // Session status flags for u_lif_join
    reg          sess_valid_q;
    reg          sess_active_q;
    reg          nd_owns_q;
    reg          nd_rel_q;
    reg          nd_cmd_tag0_q;
    reg          pub_st_begin_q;
    reg          pub_spk_claim_q;
    reg [15:0]   hub_reqs_q, hub_rsps_q;

    // Current tensor 32-pixel slice buffer across 12 channels (12 x 256b scalars -> 0 BSRAMs)
    reg [255:0]  s_ch0_q, s_ch1_q, s_ch2_q,  s_ch3_q,  s_ch4_q,  s_ch5_q;
    reg [255:0]  s_ch6_q, s_ch7_q, s_ch8_q,  s_ch9_q,  s_ch10_q, s_ch11_q;
    reg          slice_valid_q;
    reg [2:0]    slice_grp_q;
    reg [4:0]    slice_beat_q;
    reg [3:0]    slice_ch_q;
    reg          slice_rq_pend_q;
    reg          slice_rd_pend_q;

    reg          hub_rsp_valid_q;
    reg [127:0]  hub_rsp_shared_q;
    reg [15:0]   hub_rsp_tail_q;
    reg [31:0]   hub_rsp_tag_q;
    reg          hub_rsp_pix31_q;

    // Spike drain / DDR W3
    reg [11:0]   dr_req_word_q;
    reg [11:0]   dr_cap_word_q;
    reg [255:0]  dr_beat_buf_q;
    reg [7:0]    dr_beat_idx_q;
    reg          dr_beat_full_q;
    reg [1:0]    wr_out_q;
    reg          wr_hold_q;
    reg [31:0]   wq_addr_q;
    reg [255:0]  wq_data_q;
    (* syn_preserve = 1 *) reg [7:0] dr_act_q;
    reg          wq_last_q;
    reg          settle_q;

    // ------------------------------------------------------------------ overlaid effective 840b frame config & 874b session setup
    wire [95:0] eff_ref_a_w = {lif_frame_q, LIF_EPOCH};
    wire [511:0] eff_ref_bundle_w = {
        32'd0,          // [511:480] reserved = 0
        claim_q,        // [479:448] output_claim
        eff_ref_a_w,    // [447:352] mirror ref_a
        lease_q,        // [351:288] lease
        64'd0,          // [287:224] reserved = 0
        64'd0,          // [223:160] srcB unavailable (avail[2]? note ref_a[63:0] unused here -> 0)
        job_q,          // [159:96] job
        eff_ref_a_w     // [95:0] ref_a
    };
    wire [839:0] eff_frame_cfg_w = {
        1'b1,               // [839] ref valid
        7'h77,              // [838:832] ref available
        eff_ref_bundle_w,   // [831:320]
        drain_tag_base_q,   // [319:288]
        dst_tag_q,          // [287:256]
        ctx_tag_q,          // [255:224]
        num_tag_q,          // [223:192]
        claim_q,            // [191:160]
        job_q,              // [159:96]
        lease_q,            // [95:32]
        j_base_q            // [31:0]
    };

    wire [873:0] sess_setup_w = {
        warm_actual_q,      // [873]
        1'b1,               // [872]
        7'h77,              // [871:865]
        32'd0,              // [864:833]
        claim_q,            // [832:801]
        eff_ref_a_w,        // [800:705]
        lease_q,            // [704:641]
        64'd0,              // [640:577]
        64'd0,              // [576:513]
        job_q,              // [512:449]
        eff_ref_a_w,        // [448:353]
        HUB_CORR,           // [352:321]
        job_q,              // [320:257]
        HUB_LEASE,          // [256:193]
        1'b0,               // [192] pool
        dst_tag_q,          // [191:160]
        ctx_tag_q,          // [159:128]
        claim_q,            // [127:96]
        num_tag_q,          // [95:64] cfg_tag
        j_base_q,           // [63:32] t_base
        j_base_q            // [31:0] j_base
    };

    // ------------------------------------------------------------------ Canonical child blocks
    // 1. eits_p10_lif_state_ddr (DDR-backed LIF state at 0x1040_0000, 0 BSRAM)
    reg         st_cmd_valid_q;
    reg  [1:0]  st_cmd_op_q;
    reg  [31:0] st_cmd_tag_q;
    reg         st_cmd_force_cold_q;
    wire        st_cmd_ready_w;
    wire        st_cmd_reply_valid_w;
    reg         st_cmd_reply_ready_q;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [1:0]  st_cmd_reply_op_w;
    wire [31:0] st_cmd_reply_tag_w;
    /* verilator lint_on UNUSEDSIGNAL */
    wire [2:0]  st_cmd_reply_error_w;
    wire        st_cmd_reply_warm_w;

    wire        st_req_valid_w, st_req_ready_w, st_cand_req_ready_w;
    wire [2:0]  st_req_group_w;
    wire [9:0]  st_req_pixel_w;
    wire [31:0] st_req_tag_w;
    wire        st_old_valid_w, st_cand_old_valid_w, st_old_ready_w;
    wire [191:0] st_old_state_w;
    wire [2:0]  st_old_group_w;
    wire [9:0]  st_old_pixel_w;
    wire [31:0] st_old_tag_w;
    wire [11:0] st_old_tail_mask_w;
    wire        st_old_state_valid_w;
    wire        st_upd_valid_w, st_upd_ready_w, st_cand_upd_ready_w;
    wire [191:0] st_upd_state_w;
    wire [31:0] st_upd_tag_w;
    wire [11:0] st_upd_error_w;
    wire        st_owner_active_w, st_fault_w;
    wire [31:0] st_owner_epoch_w;
    wire [63:0] st_owner_frame_w;
    wire [1:0]  st_owner_phase_w;
    wire [12:0] st_owner_completed_w;
    wire        st_ddr_rq_valid_w, st_ddr_rq_ready_w;
    wire [31:0] st_ddr_rq_addr_w;
    wire [7:0]  st_ddr_rq_beats_w;
    wire        st_ddr_rd_valid_w, st_ddr_rd_ready_w;
    wire        st_ddr_wq_valid_w, st_ddr_wq_ready_w;
    wire [31:0] st_ddr_wq_addr_w, st_ddr_wq_mask_w;
    wire [255:0] st_ddr_wq_data_w;
    wire        st_ddr_wq_last_w;
    wire        st_ddr_wr_done_w, st_ddr_wr_err_w;
    wire        st_ddr_busy_w, st_ddr_dma_err_w, st_ddr_proto_err_w;
    /* verilator lint_off UNUSEDSIGNAL */
    wire        st_tx_warm_w;
    wire        st_global_valid_w, st_tx_active_w;
    wire [12:0] st_completed_vec_w;
    /* verilator lint_on UNUSEDSIGNAL */

    eits_p10_lif_state_ddr #(
        .GLOBAL_GUARD(1'b1),
        .LIF_SHADOW_BASE(32'h1040_0000)
    ) u_lif_state (
        .clk(clk), .rst_n(rst_n),
        .guard_failed(guard_failed), .guard_kill(guard_kill),
        .cmd_valid(st_cmd_valid_q), .cmd_ready(st_cmd_ready_w),
        .cmd_op(st_cmd_op_q), .cmd_tag(st_cmd_tag_q),
        .cmd_epoch(LIF_EPOCH), .cmd_frame(lif_frame_q),
        .cmd_force_cold(st_cmd_force_cold_q),
        .cmd_reply_valid(st_cmd_reply_valid_w), .cmd_reply_ready(st_cmd_reply_ready_q),
        .cmd_reply_op(st_cmd_reply_op_w), .cmd_reply_tag(st_cmd_reply_tag_w),
        .cmd_reply_error(st_cmd_reply_error_w), .cmd_reply_warm(st_cmd_reply_warm_w),
        .req_valid(st_req_valid_w), .req_ready(st_req_ready_w),
        .req_group(st_req_group_w), .req_pixel(st_req_pixel_w), .req_tag(st_req_tag_w),
        .old_valid(st_old_valid_w), .old_ready(st_old_ready_w),
        .old_state(st_old_state_w), .old_group(st_old_group_w), .old_pixel(st_old_pixel_w),
        .old_tag(st_old_tag_w), .old_tail_mask(st_old_tail_mask_w),
        .old_state_valid(st_old_state_valid_w),
        .update_valid(st_upd_valid_w), .update_ready(st_upd_ready_w),
        .update_state(st_upd_state_w), .update_tag(st_upd_tag_w), .update_error(st_upd_error_w),
        .global_state_valid(st_global_valid_w), .transaction_active(st_tx_active_w),
        .transaction_warm(st_tx_warm_w), .completed_vectors(st_completed_vec_w),
        .fault(st_fault_w),
        .candidate_req_ready(st_cand_req_ready_w), .candidate_old_valid(st_cand_old_valid_w),
        .candidate_update_ready(st_cand_upd_ready_w),
        .owner_active(st_owner_active_w), .owner_epoch(st_owner_epoch_w),
        .owner_frame(st_owner_frame_w), .owner_phase(st_owner_phase_w),
        .owner_completed(st_owner_completed_w),
        .ddr_rq_valid(st_ddr_rq_valid_w), .ddr_rq_ready(st_ddr_rq_ready_w),
        .ddr_rq_addr(st_ddr_rq_addr_w), .ddr_rq_beats(st_ddr_rq_beats_w),
        .ddr_rd_valid(st_ddr_rd_valid_w), .ddr_rd_ready(st_ddr_rd_ready_w),
        .ddr_rd_data(rd_data), .ddr_rd_last(rd_last), .ddr_rd_error(rd_error),
        .ddr_wq_valid(st_ddr_wq_valid_w), .ddr_wq_ready(st_ddr_wq_ready_w),
        .ddr_wq_addr(st_ddr_wq_addr_w), .ddr_wq_data(st_ddr_wq_data_w),
        .ddr_wq_mask(st_ddr_wq_mask_w), .ddr_wq_last(st_ddr_wq_last_w),
        .ddr_wr_done(st_ddr_wr_done_w), .ddr_wr_err(st_ddr_wr_err_w),
        .ddr_busy(st_ddr_busy_w), .ddr_dma_err(st_ddr_dma_err_w), .ddr_proto_err(st_ddr_proto_err_w)
    );

    // 2. eits_spike_store (4 DPBs)
    reg         sp_ctl_valid_q;
    reg  [1:0]  sp_ctl_op_q;
    reg  [31:0] sp_ctl_tag_q;
    reg         sp_ctl_backend_done_q, sp_ctl_ext_zero_q;
    reg  [31:0] sp_ctl_useful_q;
    wire        sp_ctl_ready_w;
    wire        sp_ctl_rsp_valid_w;
    reg         sp_ctl_rsp_ready_q;
    wire        sp_spk_valid_w, sp_spk_ready_w, sp_cand_spk_ready_w;
    wire [31:0] sp_spk_tag_w, sp_spk_claim_w, sp_spk_cfg_tag_w, sp_spk_ctx_tag_w, sp_spk_dst_tag_w;
    wire [2:0]  sp_spk_group_w;
    wire [9:0]  sp_spk_pixel_w;
    wire [11:0] sp_spk_mask_w, sp_spk_val_w, sp_spk_sat_w, sp_spk_err_w;
    wire [63:0] sp_spk_lease_w, sp_spk_job_w;
    wire [511:0] sp_spk_ref_bundle_w;
    wire [6:0]  sp_spk_ref_avail_w;
    wire        sp_spk_ref_valid_w;
    wire        sp_drain_valid_w, sp_drain_ready_w;
    wire        sp_rsp_valid_w, sp_rsp_ready_w;
    wire [15:0] sp_rsp_data_w;
    wire        sp_owner_valid_w, sp_fault_w;
    wire [63:0] sp_owner_lease_w, sp_owner_job_w;
    wire [31:0] sp_owner_claim_w;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [235:0] sp_rsp_meta_w;
    /* verilator lint_on UNUSEDSIGNAL */

    /* verilator lint_off PINCONNECTEMPTY */
    eits_p10_spike_store #(.GLOBAL_GUARD(1'b1), .ENABLE_OBS(1'b0)) u_spike_store (
        .clk(clk), .rst_n(rst_n),
        .guard_failed(guard_failed), .guard_kill(guard_kill),
        .ctl_valid(sp_ctl_valid_q), .ctl_op(sp_ctl_op_q), .ctl_tag(sp_ctl_tag_q),
        .ctl_physical_lease(lease_q), .ctl_job(job_q),
        .ctl_bank_corr(SPK_BCORR), .ctl_claim(claim_q),
        .ctl_frame_config(eff_frame_cfg_w),
        .ctl_registry_valid(1'b1), .ctl_layout_valid(1'b1),
        .ctl_backend_done(sp_ctl_backend_done_q), .ctl_backend_error(1'b0),
        .ctl_backend_useful_bytes(sp_ctl_useful_q),
        .ctl_external_refs_zero(sp_ctl_ext_zero_q),
        .ctl_ready(sp_ctl_ready_w), .candidate_ctl_ready(),
        .ctl_rsp_valid(sp_ctl_rsp_valid_w), .candidate_ctl_rsp_valid(),
        .ctl_rsp_ready(sp_ctl_rsp_ready_q),
        .ctl_rsp_op(), .ctl_rsp_tag(), .ctl_rsp_physical_lease(),
        .ctl_rsp_job(), .ctl_rsp_bank_corr(), .ctl_rsp_claim(),
        .spike_valid(sp_spk_valid_w), .spike_tag(sp_spk_tag_w),
        .spike_group(sp_spk_group_w), .spike_pixel(sp_spk_pixel_w),
        .spike_lane_mask(sp_spk_mask_w), .spike_value(sp_spk_val_w),
        .spike_saturated(sp_spk_sat_w), .spike_error(sp_spk_err_w),
        .spike_lease(sp_spk_lease_w), .spike_job(sp_spk_job_w),
        .spike_claim(sp_spk_claim_w), .spike_cfg_tag(sp_spk_cfg_tag_w),
        .spike_context_tag(sp_spk_ctx_tag_w), .spike_destination_tag(sp_spk_dst_tag_w),
        .spike_reference_bundle(sp_spk_ref_bundle_w),
        .spike_reference_available(sp_spk_ref_avail_w),
        .spike_reference_valid(sp_spk_ref_valid_w),
        .spike_ready(sp_spk_ready_w), .candidate_spike_ready(sp_cand_spk_ready_w),
        .drain_valid(sp_drain_valid_w), .drain_tag(drain_tag_base_q + {20'd0, dr_req_word_q}),
        .drain_word_index(dr_req_word_q),
        .drain_physical_lease(lease_q), .drain_job(job_q),
        .drain_bank_corr(SPK_BCORR), .drain_claim(claim_q),
        .drain_ready(sp_drain_ready_w), .candidate_drain_ready(),
        .read_rsp_valid(sp_rsp_valid_w), .candidate_read_rsp_valid(),
        .read_rsp_ready(sp_rsp_ready_w),
        .read_rsp_data(sp_rsp_data_w), .read_rsp_metadata(sp_rsp_meta_w),
        .owner_valid(sp_owner_valid_w), .owner_phase(), .owner_frame_config(),
        .owner_lease(sp_owner_lease_w), .owner_job(sp_owner_job_w),
        .owner_claim(sp_owner_claim_w),
        .owner_physical_lease(), .owner_bank_corr(),
        .accepted_vectors(), .native_words_written(),
        .drain_words_issued(), .drain_words_acked(), .credits_used(),
        .flush_busy(), .packed_complete(), .ddr_committed(), .fault(sp_fault_w),
        .obs_W(), .obs_O(), .obs_local_sticky(), .obs_current_code(),
        .obs_record_origin(), .obs_record_available(), .obs_transaction_tag(),
        .obs_context_tag(), .obs_source_tag(), .obs_destination_tag(), .obs_lane_error(),
        .obs_expected_tag(), .obs_expected_tag_available(),
        .obs_reference_valid(), .obs_reference_available(), .obs_reference_bundle(),
        .diagnostic_valid(), .diagnostic_code(), .diagnostic_tag(),
        .candidate_native_a_ce(), .candidate_native_a_write_enable(),
        .candidate_native_a_row(), .candidate_native_a_byte_enable(),
        .candidate_native_a_write_data(), .candidate_native_b_ce(), .candidate_native_b_row()
    );
    /* verilator lint_on PINCONNECTEMPTY */

    // 3. eits_lif_vector + eits_lif_serial_join
    wire        lv_in_valid_w, lv_in_ready_w, lv_in_sv_w;
    wire [191:0] lv_in_old_w, lv_in_thr_w;
    wire [383:0] lv_in_cur_w;
    wire [31:0]  lv_in_tag_w;
    wire        lv_out_valid_w, lv_out_ready_w;
    wire [191:0] lv_out_state_w;
    wire [11:0]  lv_out_spike_w, lv_out_sat_w, lv_out_err_w;
    wire [31:0]  lv_out_tag_w;
    wire [383:0] lv_out_ltag_w;
    wire         lv_coh_fault_w;

    eits_p10_lif_vector #(.TAG_OPT(1'b1)) u_lif_vec (
        .clk(clk), .rst_n(rst_n),
        .in_valid(lv_in_valid_w), .in_ready(lv_in_ready_w),
        .in_state_valid(lv_in_sv_w), .in_old_state(lv_in_old_w),
        .in_current(lv_in_cur_w), .in_threshold(lv_in_thr_w),
        .in_tag(lv_in_tag_w),
        .out_valid(lv_out_valid_w), .out_ready(lv_out_ready_w),
        .out_state(lv_out_state_w), .out_spike(lv_out_spike_w),
        .out_saturated(lv_out_sat_w), .out_error(lv_out_err_w),
        .out_tag(lv_out_tag_w), .out_lane_tag(lv_out_ltag_w),
        .coherence_fault(lv_coh_fault_w)
    );

    reg         jn_cfg_valid_q;
    wire        jn_cfg_ready_w;
    wire        jn_sess_ready_w;
    wire        jn_done_valid_w;
    reg         jn_done_ready_q;
    wire [31:0] jn_owner_j_w;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [873:0] jn_done_setup_w;
    wire [12:0]  jn_done_count_w;
    /* verilator lint_on UNUSEDSIGNAL */
    wire        jn_retire_pulse_w;
    wire        jn_hub_req_valid_w, jn_hub_req_ready_w;
    wire [2:0]  jn_owner_grp_w;
    wire [9:0]  jn_owner_pix_w;
    wire        jn_hub_req_pool_w;
    wire [63:0] jn_hub_req_lease_w, jn_hub_req_job_w;
    wire [15:0] jn_hub_req_tail_w;
    wire [31:0] jn_hub_req_tag_w;
    wire        jn_hub_rsp_ready_w;
    wire        jn_fault_w;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [1:0]  jn_hub_req_da_w, jn_hub_req_db_w;
    wire [9:0]  jn_hub_req_ra_w, jn_hub_req_rb_w;
    wire [3:0]  jn_hub_req_sel_w;
    wire        jn_hub_req_ps1_w;
    /* verilator lint_on UNUSEDSIGNAL */

    /* verilator lint_off PINCONNECTEMPTY */
    eits_p10_lif_serial_join #(
        .GLOBAL_GUARD(1'b1),
        .CFG_PASS_THROUGH(1'b1),
        .GROUP_CFG_MODE(1'b1),
        .ENABLE_OBS(1'b0),
        .TRUSTED_META(1'b1)
    ) u_lif_join (
        .clk(clk), .rst_n(rst_n),
        .guard_failed(guard_failed), .guard_kill(guard_kill),
        .cfg_valid(jn_cfg_valid_q), .cfg_tag(num_tag_q),
        .cfg_values({2392'd0, grp_cfg_q}), .cfg_registry_valid(1'b1),
        .cfg_ready(jn_cfg_ready_w),
        .session_valid(sess_valid_q), .session_setup(sess_setup_w),
        .done_ready(jn_done_ready_q),
        .session_ready(jn_sess_ready_w), .done_valid(jn_done_valid_w),
        .done_setup(jn_done_setup_w), .done_count(jn_done_count_w),
        .pub_source_started(sess_active_q || sess_valid_q),
        .pub_source_materialization_valid(sess_active_q || sess_valid_q),
        .pub_state_begin_acked(pub_st_begin_q),
        .pub_state_warm(warm_actual_q),
        .pub_rq_context_valid(nd_pub_ctx_valid),
        .pub_rq_producer(nd_pub_ctx_producer),
        .pub_rq_context_tag(nd_pub_context_tag),
        .pub_rq_destination_tag(nd_pub_destination_tag),
        .pub_rq_channels(nd_pub_channels),
        .pub_rq_plane(nd_pub_plane),
        .pub_spike_claim_acked(pub_spk_claim_q),
        .pub_spike_layout_valid(pub_spk_claim_q),
        .pub_numeric_continuity_valid(sess_active_q || sess_valid_q),
        .pub_lif_drained(1'b1),
        .reservation_valid(sess_valid_q || sess_active_q),
        .reservation_tag(jn_owner_j_w),
        .reservation_spike_claim(claim_q),
        .retire_pulse(jn_retire_pulse_w),
        .hub_owner_valid(sess_valid_q || sess_active_q),
        .hub_owner_kind(2'd0),
        .hub_owner_pool(1'b0),
        .hub_owner_lease(HUB_LEASE),
        .hub_owner_job(job_q),
        .hub_owner_corr(HUB_CORR),
        .hub_owner_expected(16'd5760),
        .hub_owner_requests(hub_reqs_q),
        .hub_owner_responses(hub_rsps_q),
        .state_owner_active(st_owner_active_w),
        .state_owner_epoch(st_owner_epoch_w),
        .state_owner_frame(st_owner_frame_w),
        .state_owner_phase(st_owner_phase_w),
        .state_owner_completed(st_owner_completed_w),
        .spike_owner_valid(sp_owner_valid_w),
        .spike_owner_lease(sp_owner_lease_w),
        .spike_owner_job(sp_owner_job_w),
        .spike_owner_claim(sp_owner_claim_w),
        .rq_credits_used(nd_rq_credits_used),
        .hub_dense_req_ready(jn_hub_req_ready_w),
        .hub_candidate_dense_ready(jn_hub_req_ready_w),
        .hub_dense_req_valid(jn_hub_req_valid_w),
        .hub_dense_req_pool(jn_hub_req_pool_w),
        .hub_dense_req_lease(jn_hub_req_lease_w),
        .hub_dense_req_job(jn_hub_req_job_w),
        .hub_dense_req_depth_a(jn_hub_req_da_w),
        .hub_dense_req_depth_b(jn_hub_req_db_w),
        .hub_dense_req_row_a(jn_hub_req_ra_w),
        .hub_dense_req_row_b(jn_hub_req_rb_w),
        .hub_dense_req_selector(jn_hub_req_sel_w),
        .hub_dense_req_packed_s1(jn_hub_req_ps1_w),
        .hub_dense_req_tail_valid(jn_hub_req_tail_w),
        .hub_dense_req_tag(jn_hub_req_tag_w),
        .hub_candidate_rsp_valid(hub_rsp_valid_q),
        .hub_rsp_valid(hub_rsp_valid_q),
        .hub_rsp_kind(2'd0),
        .hub_rsp_pool(1'b0),
        .hub_rsp_lease(HUB_LEASE),
        .hub_rsp_job(job_q),
        .hub_rsp_shared(hub_rsp_shared_q),
        .hub_rsp_dense_tail_valid(hub_rsp_tail_q),
        .hub_rsp_tag(hub_rsp_tag_q),
        .hub_rsp_ready(jn_hub_rsp_ready_w),
        .state_req_ready(st_req_ready_w),
        .state_candidate_req_ready(st_cand_req_ready_w),
        .state_req_valid(st_req_valid_w),
        .state_req_group(st_req_group_w),
        .state_req_pixel(st_req_pixel_w),
        .state_req_tag(st_req_tag_w),
        .state_candidate_old_valid(st_cand_old_valid_w),
        .state_old_valid(st_old_valid_w),
        .state_old_state(st_old_state_w),
        .state_old_group(st_old_group_w),
        .state_old_pixel(st_old_pixel_w),
        .state_old_tag(st_old_tag_w),
        .state_old_tail_mask(st_old_tail_mask_w),
        .state_old_state_valid(st_old_state_valid_w),
        .state_old_ready(st_old_ready_w),
        .state_candidate_update_ready(st_cand_upd_ready_w),
        .state_update_ready(st_upd_ready_w),
        .state_update_valid(st_upd_valid_w),
        .state_update_state(st_upd_state_w),
        .state_update_tag(st_upd_tag_w),
        .state_update_error(st_upd_error_w),
        .rq_candidate_req_ready(lif_rq_req_ready),
        .rq_req_ready(lif_rq_req_ready),
        .rq_req_valid(lif_rq_req_valid),
        .rq_req_kind(lif_rq_req_kind),
        .rq_req_transaction_tag(lif_rq_req_transaction_tag),
        .rq_req_source_tag(lif_rq_req_source_tag),
        .rq_req_lane_mask(lif_rq_req_lane_mask),
        .rq_req_pixel_index(lif_rq_req_pixel_index),
        .rq_req_channel_base(lif_rq_req_channel_base),
        .rq_req_acc(lif_rq_req_acc),
        .rq_req_multiplier(lif_rq_req_multiplier),
        .rq_req_shift(lif_rq_req_shift),
        .rq_req_relu(lif_rq_req_relu),
        .rq_req_source_error(lif_rq_req_source_error),
        .rq_candidate_rsp_valid(lif_rq_rsp_valid),
        .rq_rsp_valid(lif_rq_rsp_valid),
        .rq_rsp_metadata(lif_rq_rsp_metadata),
        .rq_rsp_payload(lif_rq_rsp_payload),
        .rq_rsp_error(lif_rq_rsp_error),
        .rq_rsp_ready(lif_rq_rsp_ready),
        .lif_in_ready(lv_in_ready_w),
        .lif_in_valid(lv_in_valid_w),
        .lif_in_state_valid(lv_in_sv_w),
        .lif_in_old_state(lv_in_old_w),
        .lif_in_current(lv_in_cur_w),
        .lif_in_threshold(lv_in_thr_w),
        .lif_in_tag(lv_in_tag_w),
        .lif_out_valid(lv_out_valid_w),
        .lif_out_state(lv_out_state_w),
        .lif_out_spike(lv_out_spike_w),
        .lif_out_saturated(lv_out_sat_w),
        .lif_out_error(lv_out_err_w),
        .lif_out_tag(lv_out_tag_w),
        .lif_out_lane_tag(lv_out_ltag_w),
        .lif_coherence_fault(lv_coh_fault_w),
        .lif_out_ready(lv_out_ready_w),
        .spike_candidate_ready(sp_cand_spk_ready_w),
        .spike_ready(sp_spk_ready_w),
        .spike_valid(sp_spk_valid_w),
        .spike_tag(sp_spk_tag_w),
        .spike_group(sp_spk_group_w),
        .spike_pixel(sp_spk_pixel_w),
        .spike_lane_mask(sp_spk_mask_w),
        .spike_value(sp_spk_val_w),
        .spike_saturated(sp_spk_sat_w),
        .spike_error(sp_spk_err_w),
        .spike_lease(sp_spk_lease_w),
        .spike_job(sp_spk_job_w),
        .spike_claim(sp_spk_claim_w),
        .spike_cfg_tag(sp_spk_cfg_tag_w),
        .spike_context_tag(sp_spk_ctx_tag_w),
        .spike_destination_tag(sp_spk_dst_tag_w),
        .spike_reference_bundle(sp_spk_ref_bundle_w),
        .spike_reference_available(sp_spk_ref_avail_w),
        .spike_reference_valid(sp_spk_ref_valid_w),
        .obs_W(), .obs_O(), .obs_local_sticky(), .obs_current_code(),
        .obs_record_origin(), .obs_record_available(), .obs_transaction_tag(),
        .obs_context_tag(), .obs_source_tag(), .obs_destination_tag(), .obs_lane_error(),
        .obs_expected_tag(), .obs_expected_tag_available(),
        .candidate_cfg_ready(), .candidate_session_ready(), .candidate_done_valid(),
        .candidate_source_req_fire(), .candidate_source_capture(), .candidate_old_capture(),
        .candidate_rq_admit(), .candidate_lif_admit(), .candidate_retire(),
        .owner_cfg_valid(), .owner_cfg_tag(), .owner_active(), .owner_phase(),
        .owner_setup(), .owner_group(jn_owner_grp_w), .owner_pixel(jn_owner_pix_w), .owner_count(),
        .owner_j(jn_owner_j_w), .owner_t(), .owner_lane_mask(), .owner_reference_bundle(),
        .owner_reference_available(), .owner_reference_valid(),
        .current_valid(), .current_s8_96(), .old_held(), .old_state(),
        .state_leg_sent(), .rq_leg_sent(), .reserved(), .rq_to_lif_current(),
        .busy(), .empty(), .fault(jn_fault_w),
        .diagnostic_valid(), .diagnostic_code(), .diagnostic_tag(), .diagnostic_expected_tag()
    );
    /* verilator lint_on PINCONNECTEMPTY */

    // ------------------------------------------------------------------ top-level control wires
    wire [5:0]  ch_idx_full_w    = ({3'd0, slice_grp_q} * 6'd12) + {2'd0, slice_ch_q};
    wire [31:0] slice_rd_addr_w  = src_a_q + ({26'd0, ch_idx_full_w} * 32'd960) + {22'd0, slice_beat_q, 5'd0};
    wire [3:0]  slice_nch_w      = (slice_grp_q == 3'd5) ? 4'd4 : 4'd12;

    assign lif_busy       = (state_q != ST_IDLE) || done_q || fault_q;
    assign lif_done_valid = done_q;
    assign lif_fault      = fault_q;
    assign lif_fault_code = fault_q ? fault_code_q : 8'd0;
    assign lif_progress   = prog_q;

    wire child_lif_fault_w = st_fault_w || sp_fault_w || jn_fault_w || lv_coh_fault_w;
    assign cf_lif_fault    = (state_q != ST_IDLE) && child_lif_fault_w;

    // R4 read requester (CFG -> SLICE -> DDR LIF state cache)
    wire cfg_unpack_has46_w = (cfg_acc_bits_q >= 6'd46);
    reg  [45:0] cfg_ch_word_r;
    always @* begin
        case (cfg_acc_bits_q)
            6'd60:   cfg_ch_word_r = cfg_acc_q[45:0];
            6'd58:   cfg_ch_word_r = cfg_acc_q[47:2];
            6'd56:   cfg_ch_word_r = cfg_acc_q[49:4];
            6'd54:   cfg_ch_word_r = cfg_acc_q[51:6];
            6'd52:   cfg_ch_word_r = cfg_acc_q[53:8];
            6'd50:   cfg_ch_word_r = cfg_acc_q[55:10];
            6'd48:   cfg_ch_word_r = cfg_acc_q[57:12];
            default: cfg_ch_word_r = cfg_acc_q[59:14];
        endcase
    end
    wire cfg_want_rq   = (state_q == ST_CFG_RD) && !cfg_rq_sent_q;
    wire cfg_want_rd_w = (state_q == ST_CFG_RD) && (cfg_rd_bits_q == 9'd0) && !cfg_unpack_has46_w && !cfg_beats_done_q;
    wire [15:0] cfg_beat_word_w = dr_beat_buf_q[15:0];
    wire slice_want_rq = (state_q == ST_RUN) && !slice_valid_q && !slice_rq_pend_q && !slice_rd_pend_q && (slice_grp_q <= 3'd5);
    wire st_r4_sel_w   = (state_q == ST_RUN) && !slice_want_rq && !slice_rd_pend_q;
    assign st_ddr_rq_ready_w = !fault_q && st_r4_sel_w && rq_ready;
    assign st_ddr_rd_valid_w = !fault_q && rd_valid && st_r4_sel_w;
    assign rq_valid = !fault_q && (cfg_want_rq || slice_want_rq || (st_r4_sel_w && st_ddr_rq_valid_w));
    assign rq_addr  = cfg_want_rq ? LIF_CFG_ADDR : (slice_want_rq ? slice_rd_addr_w : st_ddr_rq_addr_w);
    assign rq_beats = cfg_want_rq ? 8'd12 : (slice_want_rq ? 8'd1 : st_ddr_rq_beats_w);
    assign rd_ready = !fault_q && (cfg_want_rd_w || ((state_q == ST_RUN) && (slice_rd_pend_q || (st_r4_sel_w && st_ddr_rd_ready_w))));

    // W3 write requester (DDR LIF state flush during ST_RUN, spike drain during ST_DRAIN)
    wire st_w3_sel_w = (state_q == ST_RUN);
    assign st_ddr_wq_ready_w = !fault_q && st_w3_sel_w && wq_ready;
    assign st_ddr_wr_done_w  = !fault_q && st_w3_sel_w && wr_done;
    assign st_ddr_wr_err_w   = !fault_q && st_w3_sel_w && wr_err;
    assign wq_valid = !fault_q && (st_w3_sel_w ? st_ddr_wq_valid_w : wr_hold_q);
    assign wq_addr  = st_w3_sel_w ? st_ddr_wq_addr_w : wq_addr_q;
    assign wq_data  = st_w3_sel_w ? st_ddr_wq_data_w : wq_data_q;
    assign wq_mask  = st_w3_sel_w ? st_ddr_wq_mask_w : 32'hFFFF_FFFF;
    assign wq_last  = st_w3_sel_w ? st_ddr_wq_last_w : wq_last_q;

    // Hub handshake to u_lif_join
    assign jn_hub_req_ready_w = (state_q == ST_RUN) && slice_valid_q && grp_ld_done_q && (grp_loaded_id_q == jn_owner_grp_w) && !hub_rsp_valid_q && !fault_q;

    // Spike drain handshakes
    assign sp_drain_valid_w = (state_q == ST_DRAIN) && (dr_req_word_q < 12'd3840) && !dr_beat_full_q && !fault_q;
    assign sp_rsp_ready_w   = (state_q == ST_DRAIN) && !dr_beat_full_q && !fault_q;

    // u_nd owner/ctx/drained
    assign lif_join_drained = !((state_q == ST_SESS_START) || (state_q == ST_RUN));
    assign nd_owner_cmd_valid  = !fault_q && ((state_q == ST_ND_ACQ) || ((state_q == ST_ND_REL) && nd_credits_zero_q));
    assign nd_owner_cmd_op     = {1'b0, nd_rel_q};
    assign nd_owner_cmd_producer = 2'd2; // LIF
    assign nd_owner_cmd_numeric_lease = lease_q;
    assign nd_owner_cmd_job    = job_q;
    assign nd_owner_cmd_tag    = {num_tag_q[31:1], nd_cmd_tag0_q};
    assign nd_owner_cmd_registry_valid = 1'b1;
    assign nd_owner_cmd_quiescent = 1'b1;
    assign nd_owner_cmd_reference_bundle = eff_ref_bundle_w;
    assign nd_owner_cmd_reference_available = 7'h77;
    assign nd_owner_cmd_reference_valid = 1'b1;

    assign nd_ctx_valid               = !fault_q && (state_q == ST_ND_CTX);
    assign nd_ctx_producer            = 2'd2;
    assign nd_ctx_context_tag         = ctx_tag_q;
    assign nd_ctx_destination_lease_tag = dst_tag_q;
    assign nd_ctx_channels            = 8'd64;
    assign nd_ctx_plane_elements      = 16'd960;

    // Current pixel byte selector from s_ch0..11_q[poff*8 +: 8] -> hub_rsp_shared[127:0]
    function [127:0] pack_hub_shared;
        input [2:0] grp;
        input [4:0] poff;
        reg [95:0] vec96;
        begin
            vec96 = {
                s_ch11_q[{poff, 3'd0} +: 8], s_ch10_q[{poff, 3'd0} +: 8],
                s_ch9_q[{poff, 3'd0} +: 8],  s_ch8_q[{poff, 3'd0} +: 8],
                s_ch7_q[{poff, 3'd0} +: 8],  s_ch6_q[{poff, 3'd0} +: 8],
                s_ch5_q[{poff, 3'd0} +: 8],  s_ch4_q[{poff, 3'd0} +: 8],
                s_ch3_q[{poff, 3'd0} +: 8],  s_ch2_q[{poff, 3'd0} +: 8],
                s_ch1_q[{poff, 3'd0} +: 8],  s_ch0_q[{poff, 3'd0} +: 8]
            };
            if (grp == 3'd5)
                pack_hub_shared = {vec96[31:0], 96'd0};
            else if (grp[0])
                pack_hub_shared = {vec96[31:0], 32'd0, vec96[95:32]};
            else
                pack_hub_shared = {32'd0, vec96};
        end
    endfunction

    // Single-port LIF config BSRAM (64 x 46b -> 2 SP BSRAMs, no P&R blowup)
    wire       cfg_ram_we_w    = (state_q == ST_CFG_RD) && !fault_q && cfg_unpack_has46_w && (cfg_wr_ch_q < 7'd64);
    wire [5:0] grp_ld_off_w    = ({3'd0, grp_ld_grp_q} * 6'd12) + {2'd0, grp_ld_i_q};
    wire [5:0] cfg_ram_raddr_w = ((grp_ld_grp_q == 3'd5) && (grp_ld_i_q >= 4'd4)) ? 6'd63 : grp_ld_off_w;
    wire [5:0] cfg_ram_addr_w  = cfg_ram_we_w ? cfg_wr_ch_q[5:0] : cfg_ram_raddr_w;
    always @(posedge clk) begin
        if (cfg_ram_we_w)
            cfg_ram[cfg_ram_addr_w] <= cfg_ch_word_r;
        else
            cfg_ram_rdata_q <= cfg_ram[cfg_ram_addr_w];
    end

    wire rq_acc  = rq_valid && rq_ready;
    wire rd_take = rd_valid && rd_ready;
    wire wq_acc  = wq_valid && wq_ready;

    // Non-reset pure slice datapath (3,072 DFFE): load 256-bit channel beat
    always @(posedge clk) begin
        if (!fault_q && (state_q == ST_RUN) && rd_take && slice_rd_pend_q) begin
            case (slice_ch_q)
                4'd0:    s_ch0_q  <= rd_data;
                4'd1:    s_ch1_q  <= rd_data;
                4'd2:    s_ch2_q  <= rd_data;
                4'd3:    s_ch3_q  <= rd_data;
                4'd4:    s_ch4_q  <= rd_data;
                4'd5:    s_ch5_q  <= rd_data;
                4'd6:    s_ch6_q  <= rd_data;
                4'd7:    s_ch7_q  <= rd_data;
                4'd8:    s_ch8_q  <= rd_data;
                4'd9:    s_ch9_q  <= rd_data;
                4'd10:   s_ch10_q <= rd_data;
                default: s_ch11_q <= rd_data;
            endcase
        end
    end

    wire waiting_ext = (rq_valid && !rq_ready)
                    || ((state_q == ST_CFG_RD) && cfg_rq_sent_q && (cfg_rd_bits_q == 9'd0) && !cfg_unpack_has46_w && !cfg_beats_done_q)
                    || ((state_q == ST_RUN) && (slice_rd_pend_q || st_ddr_busy_w))
                    || (wr_hold_q && !wq_ready)
                    || (wr_out_q != 2'd0)
                    || (nd_owner_cmd_valid && !nd_owner_cmd_ready)
                    || (nd_ctx_valid && !nd_ctx_ready);

    wire prog_ev = rq_acc || rd_take || wq_acc || wr_done
                || (nd_owner_cmd_valid && nd_owner_cmd_ready)
                || (nd_ctx_valid && nd_ctx_ready)
                || (jn_hub_req_valid_w && jn_hub_req_ready_w)
                || jn_retire_pulse_w
                || (sp_rsp_valid_w && sp_rsp_ready_w);

    // Unused helper wires silenced
    /* verilator lint_off UNUSEDSIGNAL */
    wire       unused_hpool = jn_hub_req_pool_w;
    wire [9:5] unused_opix_hi = jn_owner_pix_w[9:5];
    wire [63:0] unused_hl = jn_hub_req_lease_w;
    wire [63:0] unused_hj = jn_hub_req_job_w;
    /* verilator lint_on UNUSEDSIGNAL */

    wire lif_tmo_clr_raw = (state_q == ST_IDLE) || done_q || fault_q || prog_ev || !waiting_ext;
    wire lif_tmo_clr_eff = (TMO_I > 4) ? lif_tmo_clr_q : lif_tmo_clr_raw;

    // Pre-factor fatal conditions + step predicates so u_lif_join ready signals
    // enter right at the root of state_q updates without 5-LUT nested branching.
    wire fatal_start_w = ((state_q != ST_IDLE) || done_q) && lif_start;
    wire fatal_wr_w    = (state_q != ST_IDLE) && wr_err && ((wr_out_q != 2'd0) || (wq_acc && wq_last_q) || (state_q == ST_WAIT_WR));
    wire fatal_rd_w    = (state_q != ST_IDLE) && rd_take && (rd_error || (((state_q == ST_CFG_RD) && (rd_last != (cfg_beat_q == 4'd11))) || ((state_q == ST_RUN) && slice_rd_pend_q && !rd_last)));
    wire fatal_lat_w   = (state_q != ST_IDLE) && (lif_tmo_hit_q || nd_rq_fault_q || child_lif_fault_q);
    wire fatal_any_w   = fatal_start_w || fatal_wr_w || fatal_rd_w || fatal_lat_w;
    wire jn_cfg_step_ok_k  = !fault_q && !fatal_any_w && (state_q == ST_CFG_PUSH) && !cfg_range_bad_q && grp_ld_done_q && jn_cfg_valid_q;
    wire jn_sess_step_ok_k = !fault_q && !fatal_any_w && (state_q == ST_SESS_START) && sess_valid_q;

    // ------------------------------------------------------------------ sequential state machine
    always @(posedge clk) begin
        // Command, response and write metadata are captured together with the corresponding valid strobe.
        if (!rst_n) begin
            state_q         <= ST_IDLE;
            done_q          <= 1'b0;
            fault_q         <= 1'b0;
            fault_code_q    <= 8'd0;
            prog_q          <= 1'b0;
            tmo_cnt_q       <= {TW{1'b0}};
            lif_frame_q     <= 64'd1;
            cfg_loaded_q    <= 1'b0;
            cfg_beat_q      <= 4'd0;
            cfg_rq_sent_q   <= 1'b0;
            cfg_bad_q       <= 1'b0;
            nd_rq_fault_q   <= 1'b0;
            child_lif_fault_q <= 1'b0;
            st_ddr_dma_err_q  <= 1'b0;
            st_ddr_proto_err_q <= 1'b0;
            lif_tmo_hit_q   <= 1'b0;
            lif_tmo_clr_q     <= 1'b1;
            nd_credits_zero_q <= 1'b1;
            cfg_range_bad_q   <= 1'b0;
            cfg_acc_q         <= 60'd0;
            cfg_rd_bits_q     <= 9'd0;
            cfg_acc_bits_q    <= 6'd0;
            cfg_wr_ch_q       <= 7'd0;
            cfg_beats_done_q  <= 1'b0;
            grp_loaded_id_q   <= 3'd0;
            grp_ld_done_q     <= 1'b0;
            grp_ld_active_q   <= 1'b0;
            grp_ld_grp_q      <= 3'd0;
            grp_ld_i_q        <= 4'd0;
            jn_cfg_valid_q  <= 1'b0;
            sess_valid_q    <= 1'b0;
            sess_active_q   <= 1'b0;
            nd_owns_q       <= 1'b0;
            nd_rel_q        <= 1'b0;
            nd_cmd_tag0_q   <= 1'b0;
            pub_st_begin_q  <= 1'b0;
            pub_spk_claim_q <= 1'b0;
            warm_actual_q   <= 1'b0;
            jn_done_ready_q <= 1'b0;
            st_cmd_valid_q  <= 1'b0;
            st_cmd_op_q     <= 2'd0;

            st_cmd_force_cold_q <= 1'b0;
            st_cmd_reply_ready_q <= 1'b0;
            sp_ctl_valid_q  <= 1'b0;
            sp_ctl_op_q     <= 2'd0;

            sp_ctl_backend_done_q <= 1'b0;
            sp_ctl_ext_zero_q <= 1'b0;

            sp_ctl_rsp_ready_q <= 1'b0;
            hub_reqs_q      <= 16'd0;
            hub_rsps_q      <= 16'd0;
            slice_valid_q   <= 1'b0;
            slice_grp_q     <= 3'd0;
            slice_beat_q    <= 5'd0;
            slice_ch_q      <= 4'd0;
            slice_rq_pend_q <= 1'b0;
            slice_rd_pend_q <= 1'b0;
            hub_rsp_valid_q <= 1'b0;


            hub_rsp_pix31_q <= 1'b0;
            dr_req_word_q   <= 12'd0;
            dr_cap_word_q   <= 12'd0;
            dr_beat_idx_q   <= 8'd0;
            dr_beat_full_q  <= 1'b0;
            wr_out_q        <= 2'd0;
            wr_hold_q       <= 1'b0;

            wq_last_q       <= 1'b0;
            settle_q        <= 1'b0;
            warm_req_q <= 1'b0;
            dr_act_q        <= 8'b0000_0000;
        end else begin
            dr_act_q          <= {8{(state_q != ST_IDLE)}};
            prog_q            <= prog_ev;
            lif_tmo_clr_q     <= lif_tmo_clr_raw;
            nd_credits_zero_q <= (nd_rq_credits_used == 3'd0);
            nd_rq_fault_q <= (state_q != ST_IDLE) && nd_owns_q && (nd_rq_fault || nd_rq_coh_fault);
            child_lif_fault_q <= (state_q != ST_IDLE) && child_lif_fault_w;
            st_ddr_dma_err_q  <= st_ddr_dma_err_w;
            st_ddr_proto_err_q <= st_ddr_proto_err_w;
            lif_tmo_hit_q <= (state_q != ST_IDLE) && !lif_tmo_clr_eff && (tmo_cnt_q == TMO_I[TW-1:0]);

            // Sequential 12-channel active group config loader from cfg_ram
            if (!fault_q && grp_ld_active_q) begin
                if (grp_ld_i_q == 4'd0) begin
                    grp_ld_i_q <= 4'd1;
                end else begin
                    case (grp_ld_i_q)
                        4'd1:  grp_cfg_slot_q[0]  <= cfg_ram_rdata_q;
                        4'd2:  grp_cfg_slot_q[1]  <= cfg_ram_rdata_q;
                        4'd3:  grp_cfg_slot_q[2]  <= cfg_ram_rdata_q;
                        4'd4:  grp_cfg_slot_q[3]  <= cfg_ram_rdata_q;
                        4'd5:  grp_cfg_slot_q[4]  <= cfg_ram_rdata_q;
                        4'd6:  grp_cfg_slot_q[5]  <= cfg_ram_rdata_q;
                        4'd7:  grp_cfg_slot_q[6]  <= cfg_ram_rdata_q;
                        4'd8:  grp_cfg_slot_q[7]  <= cfg_ram_rdata_q;
                        4'd9:  grp_cfg_slot_q[8]  <= cfg_ram_rdata_q;
                        4'd10: grp_cfg_slot_q[9]  <= cfg_ram_rdata_q;
                        4'd11: grp_cfg_slot_q[10] <= cfg_ram_rdata_q;
                        4'd12: grp_cfg_slot_q[11] <= cfg_ram_rdata_q;
                        default: ;
                    endcase
                    if (grp_ld_i_q == 4'd12) begin
                        grp_ld_active_q <= 1'b0;
                        grp_ld_done_q   <= 1'b1;
                        grp_loaded_id_q <= grp_ld_grp_q;
                    end else begin
                        grp_ld_i_q <= grp_ld_i_q + 4'd1;
                    end
                end
            end

            if (!fault_q) begin
                if ((wq_acc && wq_last_q) && !wr_done)
                    wr_out_q <= wr_out_q + 2'd1;
                else if (!(wq_acc && wq_last_q) && wr_done && (wr_out_q != 2'd0))
                    wr_out_q <= wr_out_q - 2'd1;
                if (wq_acc) wr_hold_q <= 1'b0;
            end

            if (lif_tmo_clr_eff)
                tmo_cnt_q <= {TW{1'b0}};
            else if (tmo_cnt_q != TMO_I[TW-1:0])
                tmo_cnt_q <= tmo_cnt_q + {{(TW-1){1'b0}}, 1'b1};

            // Global fatal errors & main FSM
            if (!fault_q) begin
                if (((state_q != ST_IDLE) || done_q) && lif_start) begin
                    fault_q      <= 1'b1;
                    fault_code_q <= FC_INT;
                    done_q       <= 1'b0;
                    wr_hold_q    <= 1'b0;
                end else if ((state_q != ST_IDLE) && wr_err && ((wr_out_q != 2'd0) || (wq_acc && wq_last_q) || (state_q == ST_WAIT_WR))) begin
                    fault_q      <= 1'b1;
                    fault_code_q <= FC_DMA;
                    wr_hold_q    <= 1'b0;
                end else if ((state_q != ST_IDLE) && rd_take && rd_error) begin
                    fault_q      <= 1'b1;
                    fault_code_q <= FC_DMA;
                end else if ((state_q != ST_IDLE) && rd_take && (((state_q == ST_CFG_RD) && (rd_last != (cfg_beat_q == 4'd11))) || ((state_q == ST_RUN) && slice_rd_pend_q && !rd_last))) begin
                    fault_q      <= 1'b1;
                    fault_code_q <= FC_INT;
                end else if ((state_q != ST_IDLE) && lif_tmo_hit_q) begin
                    fault_q      <= 1'b1;
                    fault_code_q <= FC_DMA;
                    wr_hold_q    <= 1'b0;
                end else if ((state_q != ST_IDLE) && nd_rq_fault_q) begin
                    fault_q      <= 1'b1;
                    fault_code_q <= FC_NUM;
                end else if ((state_q != ST_IDLE) && child_lif_fault_q) begin
                    fault_q      <= 1'b1;
                    fault_code_q <= st_ddr_dma_err_q ? FC_DMA : (st_ddr_proto_err_q ? FC_INT : (cfg_bad_q ? FC_NUM : FC_LIF));
                end else begin
                    if (done_q && lif_done_ready)
                        done_q <= 1'b0;
                    case (state_q)
                    ST_IDLE: begin
                        if (lif_start) begin
                            if ((nc_op != OP_LIF) || (nc_profile != 4'd0) ||
                                (nc_c != 8'd64) || (nc_cin != 8'd64) ||
                                (nc_h != 10'd24) || (nc_w != 10'd40) ||
                                (nc_in_h != 10'd24) || (nc_in_w != 10'd40) ||
                                (nc_src_a_base[4:0] != 5'd0) || (nc_dst_base[4:0] != 5'd0)) begin
                                fault_q      <= 1'b1;
                                fault_code_q <= FC_SHAPE;
                            end else begin
                                warm_req_q       <= nc_state_valid;
                                nd_cmd_tag0_q    <= nc_frame_cfg[192];
                                pub_st_begin_q   <= 1'b0;
                                pub_spk_claim_q  <= 1'b0;
                                nd_owns_q        <= 1'b0;
                                nd_rel_q         <= 1'b0;
                                sess_valid_q     <= 1'b0;
                                sess_active_q    <= 1'b0;
                                cfg_bad_q        <= 1'b0;
                                hub_reqs_q       <= 16'd0;
                                hub_rsps_q       <= 16'd0;
                                slice_valid_q    <= 1'b0;
                                slice_grp_q      <= 3'd0;
                                slice_beat_q     <= 5'd0;
                                slice_ch_q       <= 4'd0;
                                slice_rq_pend_q  <= 1'b0;
                                slice_rd_pend_q  <= 1'b0;
                                hub_rsp_valid_q  <= 1'b0;
                                dr_req_word_q    <= 12'd0;
                                dr_cap_word_q    <= 12'd0;
                                dr_beat_idx_q    <= 8'd0;
                                dr_beat_full_q   <= 1'b0;
                                settle_q         <= 1'b0;

                                if (!cfg_loaded_q) begin
                                    cfg_beat_q       <= 4'd0;
                                    cfg_rq_sent_q    <= 1'b0;
                                    cfg_rd_bits_q    <= 9'd0;
                                    cfg_acc_bits_q   <= 6'd0;
                                    cfg_wr_ch_q      <= 7'd0;
                                    cfg_beats_done_q <= 1'b0;
                                    cfg_range_bad_q  <= 1'b0;
                                    grp_ld_done_q    <= 1'b0;
                                    grp_ld_active_q  <= 1'b0;
                                    state_q          <= ST_CFG_RD;
                                end else begin
                                    grp_ld_grp_q     <= 3'd0;
                                    grp_ld_i_q       <= 4'd0;
                                    grp_ld_done_q    <= 1'b0;
                                    grp_ld_active_q  <= 1'b1;
                                    jn_cfg_valid_q   <= 1'b0;
                                    state_q          <= ST_CFG_PUSH;
                                end
                            end
                        end
                    end

                    ST_CFG_RD: begin
                        if (rq_acc) cfg_rq_sent_q <= 1'b1;
                        if (rd_take) begin
                            cfg_rd_bits_q <= 9'd256;
                            if (cfg_beat_q == 4'd11)
                                cfg_beats_done_q <= 1'b1;
                            else
                                cfg_beat_q <= cfg_beat_q + 4'd1;
                        end else if (cfg_unpack_has46_w) begin
                            if ((&cfg_ch_word_r[29:27]) || !(|cfg_ch_word_r[44:30]) || cfg_ch_word_r[45])
                                cfg_range_bad_q <= 1'b1;
                            cfg_wr_ch_q    <= cfg_wr_ch_q + 7'd1;
                            cfg_acc_bits_q <= cfg_acc_bits_q - 6'd46;
                            if (cfg_wr_ch_q == 7'd63) begin
                                cfg_loaded_q    <= 1'b1;
                                cfg_rq_sent_q   <= 1'b0;
                                cfg_rd_bits_q   <= 9'd0;
                                grp_ld_grp_q    <= 3'd0;
                                grp_ld_i_q      <= 4'd0;
                                grp_ld_done_q   <= 1'b0;
                                grp_ld_active_q <= 1'b1;
                                state_q         <= ST_CFG_PUSH;
                            end
                        end else if (cfg_rd_bits_q != 9'd0) begin
                            cfg_acc_q      <= {cfg_beat_word_w, cfg_acc_q[59:16]};
                            cfg_acc_bits_q <= cfg_acc_bits_q + 6'd16;
                            cfg_rd_bits_q  <= cfg_rd_bits_q - 9'd16;
                        end
                    end

                    ST_CFG_PUSH: begin
                        if (cfg_range_bad_q) begin
                            fault_q      <= 1'b1;
                            fault_code_q <= FC_NUM;
                            cfg_bad_q    <= 1'b1;
                        end else if (grp_ld_done_q) begin
                            if (!jn_cfg_valid_q) begin
                                jn_cfg_valid_q <= 1'b1;
                            end
                        end
                    end

                    ST_ND_ACQ: begin
                        if (nd_owner_cmd_valid && nd_owner_cmd_ready) begin
                            nd_owns_q <= 1'b1;
                            state_q   <= ST_ND_CTX;
                        end
                    end

                    ST_ND_CTX: begin
                        if (nd_ctx_valid && nd_ctx_ready) begin
                            st_cmd_valid_q      <= 1'b1;
                            st_cmd_op_q         <= 2'd0; // OP_BEGIN
                            st_cmd_tag_q        <= 32'h4C53_0000 ^ num_tag_q;
                            st_cmd_force_cold_q <= !warm_req_q;
                            st_cmd_reply_ready_q <= 1'b1;
                            state_q             <= ST_ST_BEGIN;
                        end
                    end

                    ST_ST_BEGIN: begin
                        if (st_cmd_valid_q && st_cmd_ready_w)
                            st_cmd_valid_q <= 1'b0;
                        if (st_cmd_reply_valid_w && st_cmd_reply_ready_q) begin
                            st_cmd_reply_ready_q <= 1'b0;
                            if (st_cmd_reply_error_w != 3'd0) begin
                                fault_q      <= 1'b1;
                                fault_code_q <= FC_LIF;
                            end else begin
                                warm_actual_q     <= st_cmd_reply_warm_w;
                                pub_st_begin_q    <= 1'b1;
                                sp_ctl_valid_q    <= 1'b1;
                                sp_ctl_op_q       <= 2'd0; // C_CLAIM
                                sp_ctl_tag_q      <= 32'h5343_0000 ^ claim_q;
                                sp_ctl_rsp_ready_q <= 1'b1;
                                state_q           <= ST_SPK_CLAIM;
                            end
                        end
                    end

                    ST_SPK_CLAIM: begin
                        if (sp_ctl_valid_q && sp_ctl_ready_w)
                            sp_ctl_valid_q <= 1'b0;
                        if (sp_ctl_rsp_valid_w && sp_ctl_rsp_ready_q) begin
                            sp_ctl_rsp_ready_q <= 1'b0;
                            pub_spk_claim_q    <= 1'b1;
                            sess_valid_q       <= 1'b1;
                            state_q            <= ST_SESS_START;
                        end
                    end

                    ST_SESS_START: begin
                    end

                    ST_RUN: begin
                        // 0. Reload grp_cfg_q only AFTER u_lif_join finishes previous group
                        //    (i.e. when jn_owner_grp_w steps to a new group).
                        if (!grp_ld_active_q && (jn_owner_grp_w <= 3'd5) &&
                            (!grp_ld_done_q || (grp_loaded_id_q != jn_owner_grp_w))) begin
                            grp_ld_grp_q    <= jn_owner_grp_w;
                            grp_ld_i_q      <= 4'd0;
                            grp_ld_done_q   <= 1'b0;
                            grp_ld_active_q <= 1'b1;
                        end
                        // 1. Prefetch 1 beat (= 32 pixels) per channel in active group
                        if (rq_acc && slice_want_rq) begin
                            slice_rq_pend_q <= 1'b1;
                            slice_rd_pend_q <= 1'b1;
                        end
                        if (rd_take && slice_rd_pend_q) begin
                            slice_rq_pend_q <= 1'b0;
                            slice_rd_pend_q <= 1'b0;
                            if ((slice_ch_q + 4'd1) == slice_nch_w) begin
                                slice_valid_q <= 1'b1;
                                slice_ch_q    <= 4'd0;
                            end else begin
                                slice_ch_q <= slice_ch_q + 4'd1;
                            end
                        end

                        // 2. Answer eits_lif_serial_join hub requests for (group, pixel)
                        if (jn_hub_req_valid_w && jn_hub_req_ready_w) begin
                            hub_reqs_q       <= hub_reqs_q + 16'd1;
                            hub_rsp_shared_q <= pack_hub_shared(jn_owner_grp_w, jn_owner_pix_w[4:0]);
                            hub_rsp_tail_q   <= jn_hub_req_tail_w;
                            hub_rsp_tag_q    <= jn_hub_req_tag_w;
                            hub_rsp_pix31_q  <= (jn_owner_pix_w[4:0] == 5'd31);
                            hub_rsp_valid_q  <= 1'b1;
                        end
                        if (hub_rsp_valid_q && jn_hub_rsp_ready_w) begin
                            hub_rsps_q      <= hub_rsps_q + 16'd1;
                            hub_rsp_valid_q <= 1'b0;
                            if (hub_rsp_pix31_q) begin
                                slice_valid_q <= 1'b0;
                                if (slice_beat_q == 5'd29) begin
                                    slice_beat_q <= 5'd0;
                                    slice_grp_q  <= slice_grp_q + 3'd1;
                                end else begin
                                    slice_beat_q <= slice_beat_q + 5'd1;
                                end
                            end
                        end

                        // 3. Done from join (wait until final 8-vector LIF state block flush completes)
                        if (!st_ddr_busy_w && jn_done_valid_w && !jn_done_ready_q) begin
                            jn_done_ready_q <= 1'b1;
                        end else if (jn_done_ready_q) begin
                            jn_done_ready_q <= 1'b0;
                            sess_active_q   <= 1'b0;
                            st_cmd_valid_q  <= 1'b1;
                            st_cmd_op_q     <= 2'd1; // OP_COMMIT
                            st_cmd_tag_q    <= 32'h4C53_1000 ^ num_tag_q;
                            st_cmd_reply_ready_q <= 1'b1;
                            state_q         <= ST_ST_COMMIT;
                        end
                    end

                    ST_ST_COMMIT: begin
                        if (st_cmd_valid_q && st_cmd_ready_w)
                            st_cmd_valid_q <= 1'b0;
                        if (st_cmd_reply_valid_w && st_cmd_reply_ready_q) begin
                            st_cmd_reply_ready_q <= 1'b0;
                            if (st_cmd_reply_error_w != 3'd0) begin
                                fault_q      <= 1'b1;
                                fault_code_q <= FC_LIF;
                            end else begin
                                sp_ctl_valid_q     <= 1'b1;
                                sp_ctl_op_q        <= 2'd1; // C_SEAL
                                sp_ctl_tag_q       <= 32'h5343_1000 ^ claim_q;
                                sp_ctl_rsp_ready_q <= 1'b1;
                                state_q            <= ST_SPK_SEAL;
                            end
                        end
                    end

                    ST_SPK_SEAL: begin
                        if (sp_ctl_valid_q && sp_ctl_ready_w)
                            sp_ctl_valid_q <= 1'b0;
                        if (sp_ctl_rsp_valid_w && sp_ctl_rsp_ready_q) begin
                            sp_ctl_rsp_ready_q <= 1'b0;
                            dr_req_word_q      <= 12'd0;
                            dr_cap_word_q      <= 12'd0;
                            dr_beat_idx_q      <= 8'd0;
                            dr_beat_full_q     <= 1'b0;
                            state_q            <= ST_DRAIN;
                        end
                    end

                    ST_DRAIN: begin
                        if (sp_drain_valid_w && sp_drain_ready_w)
                            dr_req_word_q <= dr_req_word_q + 12'd1;
                        if (sp_rsp_valid_w && sp_rsp_ready_w) begin
                            dr_cap_word_q <= dr_cap_word_q + 12'd1;
                            if (dr_cap_word_q[3:0] == 4'hF)
                                dr_beat_full_q <= 1'b1;
                        end
                        if (dr_beat_full_q && !wr_hold_q && ((dr_beat_idx_q[3:0] != 4'd0) || (wr_out_q < WR_LIM))) begin
                            wr_hold_q      <= 1'b1;
                            wq_addr_q      <= dst_q + {19'd0, dr_beat_idx_q, 5'd0};
                            wq_last_q      <= (dr_beat_idx_q[3:0] == 4'hF);
                            dr_beat_full_q <= 1'b0;
                            if (dr_beat_idx_q == 8'd239) begin
                                settle_q <= 1'b0;
                                state_q  <= ST_WAIT_WR;
                            end else begin
                                dr_beat_idx_q <= dr_beat_idx_q + 8'd1;
                            end
                        end
                    end

                    ST_WAIT_WR: begin
                        if (!wr_hold_q && (wr_out_q == 2'd0)) begin
                            if (!settle_q) begin
                                settle_q <= 1'b1;
                            end else begin
                                sp_ctl_valid_q        <= 1'b1;
                                sp_ctl_op_q           <= 2'd2; // C_RETIRE
                                sp_ctl_tag_q          <= 32'h5343_2000 ^ claim_q;
                                sp_ctl_backend_done_q <= 1'b1;
                                sp_ctl_useful_q       <= 32'd7680;
                                sp_ctl_rsp_ready_q    <= 1'b1;
                                state_q               <= ST_SPK_RETIRE;
                            end
                        end else begin
                            settle_q <= 1'b0;
                        end
                    end

                    ST_SPK_RETIRE: begin
                        if (sp_ctl_valid_q && sp_ctl_ready_w) begin
                            sp_ctl_valid_q        <= 1'b0;
                            sp_ctl_backend_done_q <= 1'b0;
                            sp_ctl_useful_q       <= 32'd0;
                        end
                        if (sp_ctl_rsp_valid_w && sp_ctl_rsp_ready_q) begin
                            sp_ctl_rsp_ready_q <= 1'b0;
                            sp_ctl_valid_q     <= 1'b1;
                            sp_ctl_op_q        <= 2'd3; // C_RELEASE
                            sp_ctl_tag_q       <= 32'h5343_3000 ^ claim_q;
                            sp_ctl_ext_zero_q  <= 1'b1;
                            sp_ctl_rsp_ready_q <= 1'b1;
                            state_q            <= ST_SPK_REL;
                        end
                    end

                    ST_SPK_REL: begin
                        if (sp_ctl_valid_q && sp_ctl_ready_w) begin
                            sp_ctl_valid_q    <= 1'b0;
                            sp_ctl_ext_zero_q <= 1'b0;
                        end
                        if (sp_ctl_rsp_valid_w && sp_ctl_rsp_ready_q) begin
                            sp_ctl_rsp_ready_q <= 1'b0;
                            state_q            <= ST_ND_REL;
                            nd_rel_q           <= 1'b1;
                            nd_cmd_tag0_q      <= ~num_tag_q[0];
                        end
                    end

                    ST_ND_REL: begin
                        if (nd_owner_cmd_valid && nd_owner_cmd_ready) begin
                            nd_owns_q     <= 1'b0;
                            nd_rel_q      <= 1'b0;
                            nd_cmd_tag0_q <= num_tag_q[0];
                            lif_frame_q   <= lif_frame_q + 64'd1;
                            done_q        <= 1'b1;
                            state_q       <= ST_IDLE;
                        end
                    end

                    default: state_q <= ST_IDLE;
                endcase
                end
            end
            if (jn_cfg_step_ok_k && jn_cfg_ready_w) begin
                jn_cfg_valid_q <= 1'b0;
                state_q        <= ST_ND_ACQ;
            end
            if (jn_sess_step_ok_k && jn_sess_ready_w) begin
                sess_valid_q  <= 1'b0;
                sess_active_q <= 1'b1;
                state_q       <= ST_RUN;
            end
        end
    end

    // Partition 256-bit dr_beat_buf_q and wq_data_q clock-enables into 4x 64-FF slices (off LW).
    wire dr_buf_ld_w    = !fault_q && !fatal_any_w && (state_q == ST_CFG_RD) && rd_take;
    wire dr_buf_sh16_w  = !fault_q && !fatal_any_w && (state_q == ST_CFG_RD) && !rd_take &&
                          !cfg_unpack_has46_w && (cfg_rd_bits_q != 9'd0);
    wire dr_buf_drain_w = !fault_q && !fatal_any_w && (state_q == ST_DRAIN) &&
                          sp_rsp_valid_w && sp_rsp_ready_w;
    wire dr_buf_en_w    = dr_buf_ld_w || dr_buf_sh16_w || dr_buf_drain_w;
    wire [255:0] dr_buf_nx_w = dr_buf_ld_w   ? rd_data :
                               dr_buf_sh16_w ? {16'd0, dr_beat_buf_q[255:16]} :
                                               {sp_rsp_data_w, dr_beat_buf_q[255:16]};
    wire wq_data_en_w = !fault_q && !fatal_any_w && (state_q == ST_DRAIN) &&
                        dr_beat_full_q && !wr_hold_q &&
                        ((dr_beat_idx_q[3:0] != 4'd0) || (wr_out_q < WR_LIM));
    always @(posedge clk) begin
        if (dr_buf_en_w && dr_act_q[0]) dr_beat_buf_q[ 31:  0] <= dr_buf_nx_w[ 31:  0];
        if (dr_buf_en_w && dr_act_q[1]) dr_beat_buf_q[ 63: 32] <= dr_buf_nx_w[ 63: 32];
        if (dr_buf_en_w && dr_act_q[2]) dr_beat_buf_q[ 95: 64] <= dr_buf_nx_w[ 95: 64];
        if (dr_buf_en_w && dr_act_q[3]) dr_beat_buf_q[127: 96] <= dr_buf_nx_w[127: 96];
        if (dr_buf_en_w && dr_act_q[4]) dr_beat_buf_q[159:128] <= dr_buf_nx_w[159:128];
        if (dr_buf_en_w && dr_act_q[5]) dr_beat_buf_q[191:160] <= dr_buf_nx_w[191:160];
        if (dr_buf_en_w && dr_act_q[6]) dr_beat_buf_q[223:192] <= dr_buf_nx_w[223:192];
        if (dr_buf_en_w && dr_act_q[7]) dr_beat_buf_q[255:224] <= dr_buf_nx_w[255:224];
        if (wq_data_en_w && dr_act_q[0]) wq_data_q[ 63:  0] <= dr_beat_buf_q[ 63:  0];
        if (wq_data_en_w && dr_act_q[1]) wq_data_q[127: 64] <= dr_beat_buf_q[127: 64];
        if (wq_data_en_w && dr_act_q[2]) wq_data_q[191:128] <= dr_beat_buf_q[191:128];
        if (wq_data_en_w && dr_act_q[3]) wq_data_q[255:192] <= dr_beat_buf_q[255:192];
    end

    // Dedicated ST_IDLE job-capture block decoupled from nc_op/shape comparators (FSM checks
    // shape and transitions to ST_FAULT without consuming these registers) and split into 3
    // genuinely independent <=96-FF enables via syn_preserve reset replicas.
    (* syn_preserve = 1 *) reg lif_cap_en_a_q, lif_cap_en_b_q, lif_cap_en_c_q;
    always @(posedge clk) begin
        if (!rst_n) begin
            lif_cap_en_a_q <= 1'b0;
            lif_cap_en_b_q <= 1'b0;
            lif_cap_en_c_q <= 1'b0;
        end else begin
            lif_cap_en_a_q <= 1'b1;
            lif_cap_en_b_q <= 1'b1;
            lif_cap_en_c_q <= 1'b1;
        end
    end
    wire lif_job_cap_core = rst_n && !fault_q && (state_q == ST_IDLE) && !done_q && lif_start;
    (* syn_keep = 1 *) wire lif_job_cap_a = lif_cap_en_a_q && lif_job_cap_core;
    (* syn_keep = 1 *) wire lif_job_cap_b = lif_cap_en_b_q && lif_job_cap_core;
    (* syn_keep = 1 *) wire lif_job_cap_c = lif_cap_en_c_q && lif_job_cap_core;
    always @(posedge clk) begin
        if (lif_job_cap_a) begin
            src_a_q  <= nc_src_a_base;
            dst_q    <= nc_dst_base;
            j_base_q <= nc_frame_cfg[31:0];
        end
        if (lif_job_cap_b) begin
            lease_q <= nc_frame_cfg[95:32];
            job_q   <= nc_frame_cfg[159:96];
        end
        if (lif_job_cap_c) begin
            claim_q          <= nc_frame_cfg[191:160];
            drain_tag_base_q <= nc_frame_cfg[319:288];
            num_tag_q        <= nc_frame_cfg[223:192];
            ctx_tag_q        <= nc_frame_cfg[255:224];
            dst_tag_q        <= nc_frame_cfg[287:256];
        end
    end

endmodule
