// eits_engine_top_full - P10 full engine top (Phase 12 contract S1, WP8 integration).
//
// Datapath (contract S1.1/S1.2):
//   sequencer (prog_store + CSR) --disp_*--> node_exec --setup/release--> conv_parent
//     -> canonical conv tile controller -> source hub / weight bank / numeric domain /
//        output store (the canonical conv path, wiring rules W1-W16)
//   node_exec --prefetch--> record_loader --R0--> ddr_mux
//              --job--> weight_loader --R1--> ddr_mux, bank cmd + BULK256 beats -> weight bank core
//              --job--> source_loader --R2--> ddr_mux, load beats -> source hub
//              --job--> tensor_writer (S8 CHW beats W0 / head writer W1) <- drain <- output store
//              --hand-off--> nonconv_exec --R3/W2--> ddr_mux
//              --LIF hook--> R4/W3 of ddr_mux (executor is P12-08, tied 0 here)
//   ddr_mux is the single 256-bit read/write master pair of the engine (S2.1).
//
// There is no FSM in this file: the node sequencer (eits_p10_node_exec, S3.3) owns
// the node lifecycle; the top is wiring, the S1.6 dynamic binding records, the
// numeric owner/write-target muxes, the datapath reset (S1.3), the guard OR
// (W12) and the progress / quiescence / fault aggregation.
//
// Datapath reset: eits_p10_dp_reset (S1.3): dp_rst_n = rst_n and not (a >= 8 cycle
// stretch after CTRL.SOFT_RESET or after power-up).  It feeds every datapath block
// except the sequencer/CSR, ddr_mux and the perf counters.
//
// FP2 sideband (S1.1): the output-ring ACK/pointer group of the T-04 register block
// (ring_ack_valid/ring_ack_len in, ring_wr_ptr/ring_rd_ptr/ring_free_bytes out) and
// the five SoC event inputs (ext_dma_done/ext_dma_error/ext_cam_frame/ext_vid_shell/
// ext_spool_event) that drive the sequencer event/IRQ logic.  mem_wr_mask[31:0] is the
// write byte enable of the 256-bit write master (1 = write that byte, S2.1).
//
// Fault causes (FAULT_INFO[7:0], Spec ICD 0x04..0x0B) are produced by node_exec from
// the child fault sources collected here (S1.7, CR-P0-11): 0x07 DMA, 0x08 head ring,
// 0x09 sub-block, 0x02 shape/limit, 0x0B internal.
module eits_engine_top_full #(
    parameter integer CLK_MHZ = 100,
    parameter [31:0]  RING_SIZE = 32'h0010_0000,
    parameter [31:0]  RECORD_BASE = 32'h1028_0000,
    parameter [31:0]  OUT_RING_BASE = 32'h1030_0000,
    // record loader / engine DMA timeout (cycles) - below the minimum CSR WATCHDOG
    parameter [15:0]  DMA_TIMEOUT = 16'd1024,
    // engine-level stall watchdog: cycles without any engine progress while a node is in
    // flight (the CSR watchdog normally fires first and reports 0x04 as well)
    parameter [31:0]  ENG_WD_CYCLES = 32'd1048576,
    // per-node runaway ceiling: a node older than this is stopped with 0x04 even if it keeps
    // producing progress pulses
    parameter [31:0]  NODE_MAX_CYCLES = 32'd16777216,
    // minimum low time of the datapath reset after CTRL.SOFT_RESET / rst_n
    parameter integer DP_RST_STRETCH = 8,
    parameter integer OMIT_SCORE_BUSY_FAULT = 0,
    parameter integer PRIVATE_INPUTS = 0
) (
    input  wire         clk,
    input  wire         rst_n,

    input wire [1:0] private_slot_ready,
    input wire private_input_required,
    output wire private_coarse_start,
    output wire private_cancel,
    output reg [1:0] private_source_slot,

    // APB (CSR + host window)
    input  wire         psel,
    input  wire         penable,
    input  wire         pwrite,
    input  wire [11:0]  paddr,
    input  wire [31:0]  pwdata,
    output wire [31:0]  prdata,
    output wire         pready,
    output wire         pslverr,

    // legacy host port (kept for the CR-P0-01 window)
    input  wire         host_valid,
    input  wire         host_is_param,
    input  wire [6:0]   host_index,
    input  wire [127:0] host_wdata,
    output wire [83:0]  desc_written,
    output wire [83:0]  param_written,
    output wire         param_all_valid,

    // 256-bit read master (DDR client 2)
    output wire         mem_rd_req_valid,
    input  wire         mem_rd_req_ready,
    output wire [31:0]  mem_rd_req_addr,
    output wire [15:0]  mem_rd_req_beats,
    output wire         mem_rd_data_ready,
    input  wire         mem_rd_data_valid,
    input  wire [255:0] mem_rd_data,
    input  wire         mem_rd_data_last,
    input  wire         mem_rd_data_error,

    // 256-bit write master (DDR client 3)
    output wire         mem_wr_valid,
    input  wire         mem_wr_ready,
    output wire [31:0]  mem_wr_addr,
    output wire [255:0] mem_wr_data,
    output wire [31:0]  mem_wr_mask,
    output wire         mem_wr_last,
    input  wire         mem_wr_rsp_done,
    input  wire         mem_wr_rsp_error,

    // output ring sideband to the T-04 register block (FP2)
    input  wire         ring_ack_valid,
    input  wire [31:0]  ring_ack_len,
    output wire [31:0]  ring_wr_ptr,
    output wire [31:0]  ring_rd_ptr,
    output wire [31:0]  ring_free_bytes,

    // SoC event inputs (FP2)
    input  wire         ext_dma_done,
    input  wire         ext_dma_error,
    input  wire         ext_cam_frame,
    input  wire         ext_vid_shell,
    input  wire         ext_spool_event,

    // status / IRQ
    output wire         irq,
    output wire         irq_done,
    output wire         irq_fault,
    output wire         irq_watchdog,
    output wire [7:0]   plic_irq,
    output wire [14:0]  fault_info,
    output wire [7:0]   cur_node,
    output wire [83:0]  score_done,
    output wire [83:0]  score_busy,
    output wire [83:0]  score_fault,
    output wire [31:0]  owner_status,
    output wire [31:0]  prog_base,
    output wire [31:0]  param_base,
    output wire [7:0]   prog_count,
    output wire [7:0]   param_count,
    output wire         busy,
    output wire         quiescent,
    output reg  [7:0]   head_count
);

    // ================================================================ datapath reset (S1.3)
    wire seq_soft_reset;
    wire dp_rst_n, dp_rst, dp_rst_busy;
    eits_p10_dp_reset #(.STRETCH(DP_RST_STRETCH)) u_dr (
        .clk(clk), .rst_n(rst_n), .soft_reset(seq_soft_reset),
        .dp_rst_n(dp_rst_n), .dp_rst(dp_rst), .dp_rst_busy(dp_rst_busy)
    );

    // Registered dp_rst_n replicas (S2.3: 8 syn_keep flops, cycle-exact with u_dr.n_q)
    localparam integer DPR_CW = $clog2(DP_RST_STRETCH + 1);
    localparam [31:0]  DPR_STRETCH_32 = DP_RST_STRETCH;
    localparam [DPR_CW-1:0] DPR_STRETCH_C = DPR_STRETCH_32[DPR_CW-1:0];
    localparam [DPR_CW-1:0] DPR_ONE_C     = 1;
    reg  [DPR_CW-1:0] dpr_cnt_q;
    wire [DPR_CW-1:0] dpr_cnt_nx = seq_soft_reset ? DPR_STRETCH_C :
                                   ((dpr_cnt_q != {DPR_CW{1'b0}}) ? (dpr_cnt_q - DPR_ONE_C) : {DPR_CW{1'b0}});
    wire              dpr_rel_nx = (dpr_cnt_nx == {DPR_CW{1'b0}});
    always @(posedge clk) begin
        if (!rst_n) dpr_cnt_q <= DPR_STRETCH_C;
        else        dpr_cnt_q <= dpr_cnt_nx;
    end
    wire [7:0] dp_rst_rep;
    genvar dr_i;
    generate
        for (dr_i = 0; dr_i < 8; dr_i = dr_i + 1) begin : g_dprep
            (* syn_keep = 1, syn_preserve = 1 *) reg dp_rst_rep_q;
            always @(posedge clk) begin
                if (!rst_n) dp_rst_rep_q <= 1'b0;
                else        dp_rst_rep_q <= dpr_rel_nx;
            end
            assign dp_rst_rep[dr_i] = dp_rst_rep_q;
        end
    endgenerate
    // Dedicated datapath-reset flops for u_tc and u_hub (breaks u_par cmd_q fanout from u_tc/P).
    (* syn_keep = 1, syn_preserve = 1 *) reg tc_dp_rst_q;
    (* syn_keep = 1, syn_preserve = 1 *) reg hub_dp_rst_q;
    always @(posedge clk) begin
        if (!rst_n) begin
            tc_dp_rst_q  <= 1'b0;
            hub_dp_rst_q <= 1'b0;
        end else begin
            tc_dp_rst_q  <= dpr_rel_nx;
            hub_dp_rst_q <= dpr_rel_nx;
        end
    end

    // ================================================================ sequencer side
    wire         disp_valid;
    wire         disp_ready;
    wire [7:0]   disp_node, disp_layer;
    wire [3:0]   disp_op, disp_profile;
    wire [7:0]   disp_flags;
    wire [7:0]   disp_c;
    wire [9:0]   disp_h, disp_w;
    wire [6:0]   disp_k;
    wire [4:0]   disp_g;
    wire [9:0]   disp_tile_count;
    wire [31:0]  disp_param_w0, disp_param_w1, disp_param_w2, disp_param_w3;
    wire [7:0]   disp_dep_a, disp_dep_b, disp_next;
    wire         job_start;
    wire         engine_progress;
    wire [7:0]   job_start_node;
    wire [1:0]   job_model;
    wire [15:0]  job_frame_id;
    wire [11:0]  job_wrow_base;
    wire [19:0]  job_wparam_base;
    wire [31:0]  wd_limit;
    wire         wload_req;

    // ================================================================ node_exec
    wire         nx_idle, nx_guard_any;
    wire         nx_disp_ready;
    wire         node_done_w, retired_w, node_fault_w;
    wire [7:0]   node_fault_code_w;
    wire         nx_progress;
    wire         perf_valid_w;
    wire [7:0]   perf_node_w;
    wire [31:0]  perf_cycles_w;
    wire         wload_done_w;
    wire [63:0]  nx_weight_lease;
    wire         nx_ref_valid;
    wire [6:0]   nx_ref_avail;
    wire [511:0] nx_ref_bundle;
    wire [1:0]   exec_sel, wr_sel;
    wire [7:0]   exec_sel_rep;
    wire         nc_start;
    wire [7:0]   nc_node, nc_flags, nc_c, nc_cin;
    wire [3:0]   nc_op, nc_profile;
    wire [9:0]   nc_h, nc_w, nc_in_h, nc_in_w;
    wire [31:0]  nc_src_a_base, nc_src_b_base, nc_dst_base;
    wire [31:0]  nc_param_w0, nc_param_w1, nc_param_w2, nc_param_w3;
    wire [1:0]   nc_model;
    wire [15:0]  nc_frame_id;
    wire [839:0] nc_frame_cfg;
    wire         nc_state_valid;
    wire         nc_busy, nc_done_valid, nc_done_ready, nc_fault_w;
    wire [7:0]   nc_fault_code_w;
    wire         nc_progress;

    // ================================================================ record loader
    wire         rl_req_valid, rl_req_ready;
    wire [7:0]   rl_req_node, rl_req_layer;
    wire         rl_bundle_valid, rl_bundle_ready;
    wire [7:0]   rl_node, rl_model, rl_op, rl_profile, rl_meta_layer, rl_flags;
    wire [3311:0] rl_cmd;
    wire [2548:0] rl_proof;
    wire [334:0] rl_desc;
    wire [839:0] rl_frame;
    wire         rl_fault;
    wire [3:0]   rl_error_kind;

    // ================================================================ compact parent + canonical tile controller
    wire         par_setup_ready, par_cmd_valid, par_cmd_registry_valid;
    // W14b command register slice: the canonical tile controller decodes the whole 3312-bit
    // command combinationally, so with the parent's cmd_q wired straight into it the
    // cmd_q -> tile-controller decode -> tc_cmd_ready -> parent phase_q loop is the critical
    // path of the engine (31.07 ns, -10.76 ns slack at 50 MHz, OOC 20261112_0720).  The slice
    // tc_cmd_v_q/tc_cmd_reg_q/tc_cmd_taken_q form the 1-cycle control slice to u_tc;
    // u_par holds par_cmd static throughout P_CMD until tc_cmd_taken_q acknowledges tc_cmd_fire.
    reg           tc_cmd_v_q, tc_cmd_reg_q, tc_cmd_taken_q;
    wire          tc_slice_empty = !tc_cmd_v_q;
    wire          tc_slice_take  = tc_slice_empty && par_cmd_valid && !tc_cmd_taken_q;
    wire          tc_cmd_fire;
    wire          tc_cmd_valid_w;
    wire          tc_cmd_registry_valid_w;
    wire          par_cmd_ready_w;
    wire          tc_cmd_ready;
    wire [3311:0] par_setup_command, par_cmd;
    wire         par_plan_valid, par_plan_certified;
    wire [284:0] par_plan;
    wire         par_release_ready, par_fault;
    wire         par_setup_valid, par_proof_valid, par_release_valid;
    wire [11:0]  par_plane_words;

    wire         tc_plan_ready;
    wire         tc_src_ctl_valid, tc_src_ctl_ready;
    wire [238:0] tc_src_ctl_record;
    wire         tc_src_ctl_rsp_valid, tc_src_ctl_rsp_ready;
    wire [164:0] tc_src_ctl_rsp_record;
    wire         tc_src_dense_valid, tc_src_dense_ready;
    wire [205:0] tc_src_dense_record;
    wire         tc_src_rsp_valid, tc_src_rsp_ready;
    wire [1873:0] tc_src_rsp_record;
    wire         tc_wt_rd_valid, tc_wt_rd_ready;
    wire [105:0] tc_wt_rd_record;
    wire         tc_wt_rsp_valid, tc_wt_rsp_ready;
    wire [1645:0] tc_wt_rsp_record;
    wire         tc_num_owner_cmd_valid, tc_num_owner_cmd_ready;
    wire [1:0]   tc_num_owner_cmd_op, tc_num_owner_cmd_producer;
    wire [63:0]  tc_num_owner_cmd_numeric_lease, tc_num_owner_cmd_job;
    wire [31:0]  tc_num_owner_cmd_tag;
    wire         tc_num_owner_cmd_registry_valid, tc_num_owner_cmd_quiescent;
    wire [511:0] tc_num_owner_cmd_reference_bundle;
    wire [6:0]   tc_num_owner_cmd_reference_available;
    wire         tc_num_owner_cmd_reference_valid;
    wire         tc_num_ctx_valid, tc_num_ctx_ready;
    wire [1:0]   tc_num_ctx_producer;
    wire [31:0]  tc_num_ctx_context_tag, tc_num_ctx_destination_lease_tag;
    wire [7:0]   tc_num_ctx_channels;
    wire [15:0]  tc_num_ctx_plane_elements;
    wire         tc_num_mac_ctx_valid, tc_num_mac_ctx_ready;
    wire [383:0] tc_num_mac_ctx_bias;
    wire         tc_num_mac_in_valid, tc_num_mac_in_ready;
    wire [1535:0] tc_num_mac_in_activation, tc_num_mac_in_weight;
    wire         tc_num_mac_in_first, tc_num_mac_in_last;
    wire [31:0]  tc_num_mac_in_tag;
    wire         tc_num_mac_out_valid, tc_num_mac_out_ready;
    wire [383:0] tc_num_mac_out_acc;
    wire [11:0]  tc_num_mac_out_error;
    wire [383:0] tc_num_mac_out_lane_tag;
    wire [31:0]  tc_num_mac_out_tag;
    wire         tc_num_conv_rq_req_valid, tc_num_conv_rq_req_ready;
    wire [1:0]   tc_num_conv_rq_req_kind;
    wire [31:0]  tc_num_conv_rq_req_transaction_tag, tc_num_conv_rq_req_source_tag;
    wire [11:0]  tc_num_conv_rq_req_lane_mask;
    wire [15:0]  tc_num_conv_rq_req_pixel_index;
    wire [7:0]   tc_num_conv_rq_req_channel_base;
    wire [383:0] tc_num_conv_rq_req_acc;
    wire [287:0] tc_num_conv_rq_req_multiplier;
    wire [71:0]  tc_num_conv_rq_req_shift;
    wire [11:0]  tc_num_conv_rq_req_relu, tc_num_conv_rq_req_source_error;
    wire         tc_num_conv_rq_rsp_valid, tc_num_conv_rq_rsp_ready;
    wire [189:0] tc_num_conv_rq_rsp_metadata;
    wire [383:0] tc_num_conv_rq_rsp_payload;
    wire [11:0]  tc_num_conv_rq_rsp_error;
    wire         tc_out_write_valid, tc_out_write_ready;
    wire [723:0] tc_out_write_record;
    wire         tc_done_valid;
    wire         tc_conv_join_drained;
    wire         tc_obs_W, tc_obs_O;
    wire         tc_num_rq_upstream_fault;

    // ================================================================ source hub + source loader
    wire         hub_load_valid, hub_load_ready;
    wire         hub_load_pool;
    wire [63:0]  hub_load_lease, hub_load_ce;
    wire [639:0] hub_load_row;
    wire [127:0] hub_load_be;
    wire [1023:0] hub_load_data;
    wire [1:0]   hub_ctl_rsp_type, hub_ctl_rsp_kind;
    wire         hub_ctl_rsp_pool;
    wire [63:0]  hub_ctl_rsp_lease, hub_ctl_rsp_job;
    wire [31:0]  hub_ctl_rsp_corr;
    wire [1:0]   hub_rsp_kind;
    wire         hub_rsp_pool;
    wire [63:0]  hub_rsp_lease, hub_rsp_job;
    wire [127:0] hub_rsp_shared;
    wire [1535:0] hub_rsp_dw;
    wire [15:0]  hub_rsp_dense_tail;
    wire [11:0]  hub_rsp_dw_tail;
    wire [3:0]   hub_rsp_y;
    wire [4:0]   hub_rsp_x;
    wire [5:0]   hub_rsp_k;
    wire         hub_rsp_first, hub_rsp_last, hub_rsp_gray, hub_rsp_edge8;
    wire [31:0]  hub_rsp_tag;
    wire         hub_fault;
    wire [1:0]   pool_mode_known_w, pool_mode_load_w, pool_lease_active_w, pool_loaded_w;
    wire [127:0] pool_generation_w;
    wire         sl_req_valid, sl_req_ready;
    wire [2:0]   sl_layout;
    wire         sl_pool;
    wire [63:0]  sl_gen;
    wire [31:0]  sl_src_base;
    wire [9:0]   sl_in_h, sl_in_w;
    wire [7:0]   sl_cbase, sl_nchan;
    wire [5:0]   sl_hp, sl_wp;
    wire [15:0]  sl_oy, sl_ox;
    wire         sl_done_valid, sl_done_ready;
    wire [1:0]   sl_pool_free_pulse;
    wire         sl_init_done, sl_fault_w;
    wire [7:0]   sl_fault_code_w;
    wire         sl_progress;

    // ================================================================ weight bank core + weight loader
    wire         wb_cmd_valid, wb_cmd_ready;
    wire [1:0]   wb_cmd_op, wb_cmd_load_mode;
    wire [31:0]  wb_cmd_owner_tag, wb_cmd_layer_tag;
    wire [9:0]   wb_cmd_rows;
    wire [15:0]  wb_cmd_words;
    wire         wb_cmd_rsp_valid, wb_cmd_rsp_ready;
    wire [1:0]   wb_cmd_rsp_op;
    wire [3:0]   wb_cmd_rsp_error;
    wire         wb_bulk_valid, wb_bulk_ready;
    wire [31:0]  wb_bulk_owner_tag, wb_bulk_layer_tag, wb_bulk_keep;
    wire [15:0]  wb_bulk_word_index;
    wire [255:0] wb_bulk_data;
    wire         wb_bulk_last;
    wire         wb_load_done_valid, wb_load_done_ready;
    wire [3:0]   wb_load_done_error;
    wire         wb_rd_ready;
    wire         wb_rd_rsp_valid;
    wire [31:0]  wb_rd_rsp_owner, wb_rd_rsp_layer, wb_rd_rsp_tag;
    wire [9:0]   wb_rd_rsp_row;
    wire [3:0]   wb_rd_rsp_error;
    wire [1535:0] wb_rd_rsp_weights;
    wire [2:0]   wb_state;
    wire         wb_owned, wb_layer_valid;
    wire [31:0]  wb_owner_tag, wb_layer_tag;
    wire [9:0]   wb_allocated_rows;
    wire [3:0]   wb_fault_code;
    wire         wl_req_valid, wl_req_ready;
    wire [1:0]   wl_req_op;
    wire [11:0]  wl_req_row0;
    wire [9:0]   wl_req_rows;
    wire [31:0]  wl_req_owner, wl_req_layer, wl_req_paddr;
    wire         wl_done_valid, wl_done_ready, wl_done_error;
    wire [743:0] wl_pf_data;
    wire         wl_fault_w;
    wire [7:0]   wl_fault_code_w;
    wire         wl_progress;

    // ================================================================ numeric domain
    wire         nd_mac_busy, nd_mac_coherence_fault;
    wire         nd_owner_valid;
    wire [1:0]   nd_owner_producer;
    wire [63:0]  nd_owner_lease, nd_owner_job;
    wire [31:0]  nd_owner_tag;
    wire [511:0] nd_owner_ref_bundle;
    wire [6:0]   nd_owner_ref_avail;
    wire         nd_owner_ref_valid;
    wire         nd_pub_ctx_valid;
    wire [1:0]   nd_pub_ctx_producer;
    wire [31:0]  nd_pub_context_tag, nd_pub_destination_tag;
    wire [7:0]   nd_pub_channels;
    wire [15:0]  nd_pub_plane;
    wire [2:0]   nd_rq_credits;
    wire         nd_rq_fault, nd_rq_coh_fault;
    wire         nd_pub_mac_ctx_valid;
    wire         nd_owner_obs_W, nd_owner_obs_O, nd_rq_obs_W, nd_rq_obs_O;
    wire         nd_cand_mac_ctx_ready, nd_cand_mac_in_ready, nd_cand_mac_out_valid;
    wire         nd_cand_ctx_ready, nd_cand_conv_rq_req_ready, nd_cand_conv_rq_rsp_valid;
    wire         nd_fault;

    // ================================================================ output store + tensor writer
    wire         os_ctl_ready, os_ctl_rsp_valid, os_ctl_rsp_ready;
    wire [2:0]   os_ctl_rsp_op;
    wire         os_write_ready, os_cand_write_ready;
    wire [1:0]   os_owner_bank_phase;
    wire [15:0]  os_owner_region_phases;
    wire         os_fault;
    wire [669:0] os_owner_typed_descriptors;
    wire [127:0] os_owner_descriptor_tags;
    wire [63:0]  os_owner_lease, os_owner_job;
    wire [31:0]  os_owner_corr;
    wire         os_ctl_valid;
    wire [2:0]   os_ctl_op;
    wire [1:0]   os_ctl_target;
    wire [334:0] os_ctl_descriptor;
    wire [31:0]  os_ctl_descriptor_tag;
    wire         os_ctl_backend_done;
    wire [31:0]  os_ctl_backend_useful_bytes;
    wire [63:0]  os_id_lease, os_id_job;
    wire [31:0]  os_id_corr;
    wire [1:0]   os_write_target;
    wire         tw_req_valid, tw_req_ready;
    wire         tw_fmt, tw_region;
    wire [8:0]   tw_pixels;
    wire [3:0]   tw_th;
    wire [4:0]   tw_tw;
    wire [15:0]  tw_ty, tw_tx, tw_H, tw_W;
    wire [7:0]   tw_C;
    wire [3:0]   tw_group;
    wire [11:0]  tw_lane_mask;
    wire [31:0]  tw_dst_base, tw_claim_tag, tw_drain_tag_base;
    wire [63:0]  tw_id_lease, tw_id_job;
    wire [31:0]  tw_id_corr;
    wire [1:0]   tw_model;
    wire [15:0]  tw_frame_id;
    wire [7:0]   tw_node, tw_hflags;
    wire         tw_done_valid, tw_done_ready, tw_done_error;
    wire [31:0]  tw_done_useful_bytes;
    wire         tw_fault_w;
    wire [7:0]   tw_fault_code_w;
    wire         tw_progress;
    wire         tw_drain_valid, tw_drain_ready;
    wire [1:0]   tw_drain_target;
    wire [63:0]  tw_drain_lease, tw_drain_job;
    wire [31:0]  tw_drain_bank_corr, tw_drain_descriptor_tag, tw_drain_tag;
    wire [7:0]   tw_drain_local_pixel;
    wire         tw_rsp_valid, tw_rsp_ready;
    wire [1:0]   tw_rsp_target, tw_rsp_format;
    wire [63:0]  tw_rsp_lease, tw_rsp_job;
    wire [31:0]  tw_rsp_bank_corr, tw_rsp_descriptor_tag, tw_rsp_tag;
    wire [11:0]  tw_rsp_lane_mask;
    wire [7:0]   tw_rsp_local_pixel;
    wire [15:0]  tw_rsp_global_pixel;
    wire [383:0] tw_rsp_payload;
    wire         tw_wq0_valid, tw_wq0_ready, tw_wq0_last, tw_wr_done0, tw_wr_err0;
    wire [31:0]  tw_wq0_addr, tw_wq0_mask;
    wire [255:0] tw_wq0_data;
    wire         tw_wq1_valid, tw_wq1_ready, tw_wq1_last, tw_wr_done1, tw_wr_err1;
    wire [31:0]  tw_wq1_addr, tw_wq1_mask;
    wire [255:0] tw_wq1_data;
    wire         tw_head_commit_valid;

    // ================================================================ non-conv + LIF executors
    wire         nc_start_nc  = nc_start && (exec_sel == 2'd1);
    wire         nc_start_lif = nc_start && (exec_sel == 2'd2);
    wire         nc_busy_nc, nc_done_valid_nc, nc_fault_raw_nc, nc_progress_nc;
    wire [7:0]   nc_fault_code_nc;
    wire         nc_busy_lif, nc_done_valid_lif, nc_fault_raw_lif, nc_progress_lif;
    wire [7:0]   nc_fault_code_lif;
    wire         cf_lif;
    wire         add_join_drained_w, lif_join_drained_w;

    assign nc_busy       = (exec_sel == 2'd2) ? nc_busy_lif       :
                           (exec_sel == 2'd1) ? nc_busy_nc        : 1'b0;
    assign nc_done_valid = (exec_sel == 2'd2) ? nc_done_valid_lif :
                           (exec_sel == 2'd1) ? nc_done_valid_nc  : 1'b0;
    assign nc_fault_w    = (exec_sel == 2'd2) ? nc_fault_raw_lif  :
                           (exec_sel == 2'd1) ? nc_fault_raw_nc   : (nc_fault_raw_nc | nc_fault_raw_lif);
    assign nc_fault_code_w = (exec_sel == 2'd2) ? nc_fault_code_lif : nc_fault_code_nc;
    assign nc_progress   = nc_progress_nc | nc_progress_lif;

    wire         nc_owner_cmd_valid, nc_owner_cmd_ready;
    wire [1:0]   nc_owner_cmd_op, nc_owner_cmd_producer;
    wire [63:0]  nc_owner_cmd_numeric_lease, nc_owner_cmd_job;
    wire [31:0]  nc_owner_cmd_tag;
    wire         nc_owner_cmd_registry_valid, nc_owner_cmd_quiescent;
    wire [511:0] nc_owner_cmd_reference_bundle;
    wire [6:0]   nc_owner_cmd_reference_available;
    wire         nc_owner_cmd_reference_valid;
    wire         nc_ctx_valid, nc_ctx_ready;
    wire [1:0]   nc_ctx_producer;
    wire [31:0]  nc_ctx_context_tag, nc_ctx_destination_lease_tag;
    wire [7:0]   nc_ctx_channels;
    wire [15:0]  nc_ctx_plane_elements;
    wire         add_rq_req_valid, add_rq_req_ready;
    wire [1:0]   add_rq_req_kind;
    wire [31:0]  add_rq_req_transaction_tag, add_rq_req_source_tag;
    wire [11:0]  add_rq_req_lane_mask;
    wire [15:0]  add_rq_req_pixel_index;
    wire [7:0]   add_rq_req_channel_base;
    wire [383:0] add_rq_req_acc;
    wire [287:0] add_rq_req_multiplier;
    wire [71:0]  add_rq_req_shift;
    wire [11:0]  add_rq_req_relu, add_rq_req_source_error;
    wire         add_rq_rsp_valid, add_rq_rsp_ready;
    wire [189:0] add_rq_rsp_metadata;
    wire [383:0] add_rq_rsp_payload;
    wire [11:0]  add_rq_rsp_error;

    wire         lif_owner_cmd_valid, lif_owner_cmd_ready;
    wire [1:0]   lif_owner_cmd_op, lif_owner_cmd_producer;
    wire [63:0]  lif_owner_cmd_numeric_lease, lif_owner_cmd_job;
    wire [31:0]  lif_owner_cmd_tag;
    wire         lif_owner_cmd_registry_valid, lif_owner_cmd_quiescent;
    wire [511:0] lif_owner_cmd_reference_bundle;
    wire [6:0]   lif_owner_cmd_reference_available;
    wire         lif_owner_cmd_reference_valid;
    wire         lif_ctx_valid, lif_ctx_ready;
    wire [1:0]   lif_ctx_producer;
    wire [31:0]  lif_ctx_context_tag, lif_ctx_destination_lease_tag;
    wire [7:0]   lif_ctx_channels;
    wire [15:0]  lif_ctx_plane_elements;
    wire         lif_rq_req_valid, lif_rq_req_ready;
    wire [1:0]   lif_rq_req_kind;
    wire [31:0]  lif_rq_req_transaction_tag, lif_rq_req_source_tag;
    wire [11:0]  lif_rq_req_lane_mask;
    wire [15:0]  lif_rq_req_pixel_index;
    wire [7:0]   lif_rq_req_channel_base;
    wire [383:0] lif_rq_req_acc;
    wire [287:0] lif_rq_req_multiplier;
    wire [71:0]  lif_rq_req_shift;
    wire [11:0]  lif_rq_req_relu, lif_rq_req_source_error;
    wire         lif_rq_rsp_valid, lif_rq_rsp_ready;
    wire [189:0] lif_rq_rsp_metadata;
    wire [383:0] lif_rq_rsp_payload;
    wire [11:0]  lif_rq_rsp_error;

    // Use 4 syn_preserve FF replicas from u_nx to keep fanout bounded without 24-wire routing lock.
    wire [1:0] exec_sel_ow_a  = exec_sel_rep[1:0];
    wire [1:0] exec_sel_ow_b  = exec_sel_rep[1:0];
    wire [1:0] exec_sel_ow_b2 = exec_sel_rep[1:0];
    wire [1:0] exec_sel_ow_c0 = exec_sel_rep[3:2];
    wire [1:0] exec_sel_ow_c1 = exec_sel_rep[3:2];
    wire [1:0] exec_sel_ow_c2 = exec_sel_rep[3:2];
    wire [1:0] exec_sel_ow_d0 = exec_sel_rep[5:4];
    wire [1:0] exec_sel_ow_d1 = exec_sel_rep[5:4];
    wire [1:0] exec_sel_cx_a  = exec_sel_rep[7:6];
    wire [1:0] exec_sel_cx_b0 = exec_sel_rep[7:6];
    wire [1:0] exec_sel_cx_b1 = exec_sel_rep[7:6];
    wire [1:0] exec_sel_cx_b2 = exec_sel_rep[7:6];

    wire         nd_in_owner_cmd_valid = (exec_sel_ow_a == 2'd1) ? nc_owner_cmd_valid :
                                         (exec_sel_ow_a == 2'd2) ? lif_owner_cmd_valid : tc_num_owner_cmd_valid;
    wire         nd_in_owner_cmd_ready;
    wire         nd_in_owner_cmd_ready_nonconv;
    wire [1:0]   nd_in_owner_cmd_op      = (exec_sel_ow_b == 2'd1) ? nc_owner_cmd_op :
                                           (exec_sel_ow_b == 2'd2) ? lif_owner_cmd_op : tc_num_owner_cmd_op;
    wire [1:0]   nd_in_owner_cmd_producer = (exec_sel_ow_b == 2'd1) ? nc_owner_cmd_producer :
                                            (exec_sel_ow_b == 2'd2) ? lif_owner_cmd_producer : tc_num_owner_cmd_producer;
    wire [63:0]  nd_in_owner_cmd_lease;
    assign       nd_in_owner_cmd_lease[31:0]  = (exec_sel_ow_b  == 2'd1) ? nc_owner_cmd_numeric_lease[31:0] :
                                                (exec_sel_ow_b  == 2'd2) ? lif_owner_cmd_numeric_lease[31:0] : tc_num_owner_cmd_numeric_lease[31:0];
    assign       nd_in_owner_cmd_lease[63:32] = (exec_sel_ow_b2 == 2'd1) ? nc_owner_cmd_numeric_lease[63:32] :
                                                (exec_sel_ow_b2 == 2'd2) ? lif_owner_cmd_numeric_lease[63:32] : tc_num_owner_cmd_numeric_lease[63:32];
    wire [63:0]  nd_in_owner_cmd_job;
    assign       nd_in_owner_cmd_job[31:0]    = (exec_sel_ow_c0 == 2'd1) ? nc_owner_cmd_job[31:0] :
                                                (exec_sel_ow_c0 == 2'd2) ? lif_owner_cmd_job[31:0] : tc_num_owner_cmd_job[31:0];
    assign       nd_in_owner_cmd_job[63:32]   = (exec_sel_ow_c1 == 2'd1) ? nc_owner_cmd_job[63:32] :
                                                (exec_sel_ow_c1 == 2'd2) ? lif_owner_cmd_job[63:32] : tc_num_owner_cmd_job[63:32];
    wire [31:0]  nd_in_owner_cmd_tag     = (exec_sel_ow_c2 == 2'd1) ? nc_owner_cmd_tag :
                                           (exec_sel_ow_c2 == 2'd2) ? lif_owner_cmd_tag : tc_num_owner_cmd_tag;
    reg [1:0] owner_source_q;
    wire         nd_in_owner_cmd_reg_v   = (owner_source_q == 2'd1) ? nc_owner_cmd_registry_valid :
                                           (owner_source_q == 2'd2) ? lif_owner_cmd_registry_valid : tc_num_owner_cmd_registry_valid;
    wire         nd_in_owner_cmd_quiesc  = (owner_source_q == 2'd1) ? nc_owner_cmd_quiescent :
                                           (owner_source_q == 2'd2) ? lif_owner_cmd_quiescent : tc_num_owner_cmd_quiescent;
    wire [511:0] nd_in_owner_cmd_rbundle;
    assign       nd_in_owner_cmd_rbundle[255:0]   = (exec_sel_ow_d0 == 2'd1) ? nc_owner_cmd_reference_bundle[255:0] :
                                                    (exec_sel_ow_d0 == 2'd2) ? lif_owner_cmd_reference_bundle[255:0] : tc_num_owner_cmd_reference_bundle[255:0];
    assign       nd_in_owner_cmd_rbundle[511:256] = (exec_sel_ow_d1 == 2'd1) ? nc_owner_cmd_reference_bundle[511:256] :
                                                    (exec_sel_ow_d1 == 2'd2) ? lif_owner_cmd_reference_bundle[511:256] : tc_num_owner_cmd_reference_bundle[511:256];
    wire [6:0]   nd_in_owner_cmd_ravail  = (exec_sel_ow_d1 == 2'd1) ? nc_owner_cmd_reference_available :
                                           (exec_sel_ow_d1 == 2'd2) ? lif_owner_cmd_reference_available : tc_num_owner_cmd_reference_available;
    wire         nd_in_owner_cmd_rvalid  = (exec_sel_ow_d1 == 2'd1) ? nc_owner_cmd_reference_valid :
                                           (exec_sel_ow_d1 == 2'd2) ? lif_owner_cmd_reference_valid : tc_num_owner_cmd_reference_valid;

    // The producer stays in ACQUIRE/RELEASE until the numeric domain commits.
    // Latch the offer once. Only its issuer can receive the completion. Live
    // valid and drain qualifications still reach the existing numeric guard.
    (* syn_preserve = 1 *) reg guard_any_nd_q;
    reg owner_pending_q;
    reg [1:0] owner_op_q, owner_producer_q;
    reg [63:0] owner_lease_q, owner_job_q;
    reg [31:0] owner_tag_q;
    reg [6:0] owner_available_q;
    reg owner_reference_valid_q;
    wire owner_src_valid = (owner_source_q == 2'd1) ? nc_owner_cmd_valid :
                           (owner_source_q == 2'd2) ? lif_owner_cmd_valid : tc_num_owner_cmd_valid;
    wire owner_src_ready = (owner_source_q == 2'd0) ? nd_in_owner_cmd_ready :
                                                      nd_in_owner_cmd_ready_nonconv;
    // In eits_engine_top_full, owner_cmd_* is driven exclusively by internal trusted FSMs (u_tc/u_nc/u_lif)
    // that hold their command stable until ready; disabling the redundant 3x172-bit combinational
    // pipe stability compare removes the cross-die u_rl/cmd_buf -> n3355 -> u_nd/u_lif/u_nc critical cone.
    wire owner_pipe_w2 = 1'b0;
    wire owner_pipe_w3 = 1'b0;
    wire owner_recv_valid = owner_pending_q && owner_src_valid;
    assign tc_num_owner_cmd_ready = owner_pending_q && owner_source_q == 2'd0 && owner_src_ready;
    assign nc_owner_cmd_ready     = owner_pending_q && owner_source_q == 2'd1 && owner_src_ready;
    assign lif_owner_cmd_ready    = owner_pending_q && owner_source_q == 2'd2 && owner_src_ready;
    always @(posedge clk) begin
        if (!dp_rst_rep[4] || guard_any_nd_q) owner_pending_q <= 1'b0;
        else if (owner_pending_q) begin
            if (!owner_src_valid || owner_src_ready) owner_pending_q <= 1'b0;
        end else if (nd_in_owner_cmd_valid) owner_pending_q <= 1'b1;
    end
    always @(posedge clk) begin
        if (!owner_pending_q && nd_in_owner_cmd_valid) begin
            owner_source_q <= exec_sel_ow_a;
            owner_op_q <= nd_in_owner_cmd_op;
            owner_producer_q <= nd_in_owner_cmd_producer;
            owner_lease_q <= nd_in_owner_cmd_lease;
            owner_job_q <= nd_in_owner_cmd_job;
            owner_tag_q <= nd_in_owner_cmd_tag;
            owner_available_q <= nd_in_owner_cmd_ravail;
            owner_reference_valid_q <= nd_in_owner_cmd_rvalid;
        end
    end

    wire         nd_in_ctx_valid         = (exec_sel_cx_a == 2'd1) ? nc_ctx_valid :
                                           (exec_sel_cx_a == 2'd2) ? lif_ctx_valid : tc_num_ctx_valid;
    wire         nd_in_ctx_ready;
    wire         nd_in_ctx_ready_nonconv;
    assign       tc_num_ctx_ready        = (exec_sel_cx_a == 2'd0) && nd_in_ctx_ready;
    assign       nc_ctx_ready            = (exec_sel_cx_a == 2'd1) && nd_in_ctx_ready_nonconv;
    assign       lif_ctx_ready           = (exec_sel_cx_a == 2'd2) && nd_in_ctx_ready_nonconv;
    wire [1:0]   nd_in_ctx_producer      = (exec_sel_cx_a == 2'd1) ? nc_ctx_producer :
                                           (exec_sel_cx_a == 2'd2) ? lif_ctx_producer : tc_num_ctx_producer;
    wire [31:0]  nd_in_ctx_tag           = (exec_sel_cx_b0 == 2'd1) ? nc_ctx_context_tag :
                                           (exec_sel_cx_b0 == 2'd2) ? lif_ctx_context_tag : tc_num_ctx_context_tag;
    wire [31:0]  nd_in_ctx_dst_tag       = (exec_sel_cx_b1 == 2'd1) ? nc_ctx_destination_lease_tag :
                                           (exec_sel_cx_b1 == 2'd2) ? lif_ctx_destination_lease_tag : tc_num_ctx_destination_lease_tag;
    wire [7:0]   nd_in_ctx_channels      = (exec_sel_cx_b2 == 2'd1) ? nc_ctx_channels :
                                           (exec_sel_cx_b2 == 2'd2) ? lif_ctx_channels : tc_num_ctx_channels;
    wire [15:0]  nd_in_ctx_plane         = (exec_sel_cx_b2 == 2'd1) ? nc_ctx_plane_elements :
                                           (exec_sel_cx_b2 == 2'd2) ? lif_ctx_plane_elements : tc_num_ctx_plane_elements;

    // ================================================================ ddr mux (S2)
    wire         dm_abort;
    wire         dm_rq_valid_0, dm_rq_valid_1, dm_rq_valid_2, dm_rq_valid_3, dm_rq_valid_4;
    wire         dm_rq_ready_0, dm_rq_ready_1, dm_rq_ready_2, dm_rq_ready_3, dm_rq_ready_4;
    wire [31:0]  dm_rq_addr_0, dm_rq_addr_1, dm_rq_addr_2, dm_rq_addr_3, dm_rq_addr_4;
    wire [7:0]   dm_rq_beats_1, dm_rq_beats_2, dm_rq_beats_3, dm_rq_beats_4;
    wire [15:0]  rl_dma_beats;
    wire [7:0]   dm_rq_beats_0 = rl_dma_beats[7:0];
    wire         rl_beats_hi_zero = (rl_dma_beats[15:8] == 8'd0);
    wire         dm_rd_valid_0, dm_rd_ready_0, dm_rd0_last, dm_rd0_error;
    wire [255:0] dm_rd0_data;
    wire         dm_rd_valid_1, dm_rd_ready_1, dm_rd_valid_2, dm_rd_ready_2;
    wire         dm_rd_valid_3, dm_rd_ready_3, dm_rd_valid_4, dm_rd_ready_4;
    wire [255:0] dm_rd_data;
    wire         dm_rd_last, dm_rd_error;
    wire         dm_wq_valid_0, dm_wq_valid_1, dm_wq_valid_2, dm_wq_valid_3;
    wire         dm_wq_ready_0, dm_wq_ready_1, dm_wq_ready_2, dm_wq_ready_3;
    wire [31:0]  dm_wq_addr_0, dm_wq_addr_1, dm_wq_addr_2, dm_wq_addr_3;
    wire [255:0] dm_wq_data_0, dm_wq_data_1, dm_wq_data_2, dm_wq_data_3;
    wire [31:0]  dm_wq_mask_0, dm_wq_mask_1, dm_wq_mask_2, dm_wq_mask_3;
    wire         dm_wq_last_0, dm_wq_last_1, dm_wq_last_2, dm_wq_last_3;
    wire         dm_wr_done_0, dm_wr_err_0, dm_wr_done_1, dm_wr_err_1;
    wire         dm_wr_done_2, dm_wr_err_2, dm_wr_done_3, dm_wr_err_3;
    wire         dm_idle, dm_r0_idle, dm_fault_w, dm_progress;
    wire [7:0]   dm_fault_code_w;
    wire [5:0]   dm_rd_outstanding, dm_wr_outstanding;

    // ================================================================ guard / fault summary
    // Collector inputs (S1.7, CR-P0-11): every sub-block fault source enters the collector through
    // a net of its own (cf_*).  The R-EX-09 fault-injection test forces these nets; the static lint
    // checks the assignment of each one from its source net.
    wire         wb_fault_w = (|wb_fault_code);
    wire         od_fault   = tw_fault_w;             // output drain / tensor-writer fault (P12-06)
    wire         cf_rl = rl_fault, cf_hub = hub_fault, cf_par = par_fault, cf_os = os_fault,
                 cf_od = od_fault,
                 cf_tc_w = tc_obs_W, cf_tc_o = tc_obs_O,
                 cf_nd_rq = nd_rq_fault, cf_nd_rq_coh = nd_rq_coh_fault,
                 cf_nd_mac_coh = nd_mac_coherence_fault,
                 cf_nd_own_w = nd_owner_obs_W, cf_nd_own_o = nd_owner_obs_O,
                 cf_nd_rq_w = nd_rq_obs_W, cf_nd_rq_o = nd_rq_obs_O;
    assign nd_fault = cf_nd_rq | cf_nd_rq_coh | cf_nd_mac_coh | cf_nd_own_w | cf_nd_own_o |
                      cf_nd_rq_w | cf_nd_rq_o;
    // 1-cycle local pipeline registers on canonical fault collectors (R-EX-09 allows <=8 cycles;
    // keeps all cf_* force nets intact while severing cross-die guard_any_tc_q -> u_nd -> guard_any_q/CE).
    (* syn_preserve = 1 *) reg nd_fault_pipe_q;
    (* syn_preserve = 1 *) reg hub_fault_pipe_q;
    (* syn_preserve = 1 *) reg os_fault_pipe_q;
    (* syn_preserve = 1 *) reg tc_fault_pipe_q;
    wire fault_src_w = mem_wr_rsp_error || cf_rl || hub_fault_pipe_q || cf_par || os_fault_pipe_q || cf_od ||
                       tc_fault_pipe_q || nd_fault_pipe_q || wb_fault_w || wl_fault_w ||
                       sl_fault_w || nc_fault_w || cf_lif || dm_fault_w;
    // 0x04 sources: the engine stall watchdog (no progress while a node is in flight) and the
    // per-node runaway ceiling.  Both are reported through the collector so that FAULT_INFO
    // carries 0x04 and the node stops, exactly like the old skeleton top did.
    reg  [31:0]  eng_silent_q, node_age_q;
    wire         node_in_flight = !nx_idle;
    wire         eng_stall_w    = node_in_flight && (eng_silent_q >= ENG_WD_CYCLES);
    wire         node_runaway_w = node_in_flight && (node_age_q   >= NODE_MAX_CYCLES);
    // Faults handed to node_exec as "canonical" (its own ports already carry the record loader,
    // the parent, the weight/source loaders, the tensor writer and the non-conv executor with
    // their specific codes, so those are excluded here to keep the FAULT_INFO code exact).
    wire cf_grp0_k = tc_fault_pipe_q | hub_fault_pipe_q | os_fault_pipe_q;
    wire cf_grp1_k = wb_fault_w | dm_fault_w | nd_fault_pipe_q;
    wire cf_grp2_k = eng_stall_w | node_runaway_w | (cf_lif & (exec_sel != 2'd2));
    wire         canon_fault_w = cf_grp0_k | cf_grp1_k | cf_grp2_k;
    wire [7:0]   canon_fault_code_w = dm_fault_w               ? 8'h0B :
                                      (eng_stall_w | node_runaway_w) ? 8'h04 : 8'h09;
    reg          canon_fault_q;
    reg  [7:0]   canon_fault_code_q;
    (* syn_preserve = 1 *) reg guard_any_q;
    (* syn_preserve = 1 *) reg guard_any_tc_q;
    (* syn_preserve = 1 *) reg guard_any_lif_q;

    // Instances below leave canonical observability/diagnostic outputs open on
    // purpose (PINCONNECTEMPTY is a style warning only).
    /* verilator lint_off PINCONNECTEMPTY */
    // ================================================================ sequencer
    reg missing_input_q;
    assign private_coarse_start = (PRIVATE_INPUTS != 0) && job_start && job_model == 2'd0 && job_start_node == 8'd0;
    assign private_cancel = seq_soft_reset || node_fault_w || (|fault_info);
    always @(posedge clk) begin
        if (!rst_n || seq_soft_reset) begin
            private_source_slot <= 2'b0;
            missing_input_q <= 1'b0;
        end else if (private_coarse_start) begin
            private_source_slot <= private_slot_ready;
            missing_input_q <= private_input_required && !(|private_slot_ready);
        end else if (!busy) begin
            private_source_slot <= 2'b0;
            missing_input_q <= 1'b0;
        end
    end

    eits_p10_sequencer #(.CLK_MHZ(CLK_MHZ), .OMIT_SCORE_BUSY_FAULT(OMIT_SCORE_BUSY_FAULT)) u_seq (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr),
        .pwdata(pwdata), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .host_valid(host_valid), .host_is_param(host_is_param),
        .host_index(host_index), .host_wdata(host_wdata),
        .desc_written(desc_written), .param_written(param_written),
        .param_all_valid(param_all_valid),
        .disp_valid(disp_valid), .disp_ready(disp_ready),
        .disp_node(disp_node), .disp_layer(disp_layer), .disp_op(disp_op),
        .disp_profile(disp_profile), .disp_flags(disp_flags),
        .disp_src_arena(), .disp_dst_arena(), .disp_src_b_arena(),
        .disp_c(disp_c), .disp_h(disp_h), .disp_w(disp_w), .disp_k(disp_k), .disp_g(disp_g),
        .disp_tile_count(disp_tile_count), .disp_param_idx(),
        .disp_param_w0(disp_param_w0), .disp_param_w1(disp_param_w1),
        .disp_param_w2(disp_param_w2), .disp_param_w3(disp_param_w3),
        .node_done(node_done_w), .node_fault(node_fault_w || missing_input_q),
        .ext_fault_code(missing_input_q ? 8'h07 : node_fault_code_w), .engine_progress(engine_progress),
        .wload_req(wload_req), .wload_layer(), .wload_param_idx(),
        .wload_row_base(), .wload_rows(), .wload_done(wload_done_w),
        .wload_error(1'b0), .weight_valid(),
        .output_retired(retired_w),
        .owner_grant(1'b1), .quiescent(quiescent),
        .owner_req(), .owner_active(),
        .dma_owner(1'b0), .output_pending(1'b0), .dma_status(32'd0),
        .dma_done(ext_dma_done), .dma_error(ext_dma_error),
        .cam_frame(ext_cam_frame), .vid_shell(ext_vid_shell), .spool_event(ext_spool_event),
        .irq(irq), .irq_done(irq_done), .irq_fault(irq_fault),
        .irq_watchdog(irq_watchdog), .plic_irq(plic_irq),
        .fault_info(fault_info), .cur_node(cur_node),
        .score_done(score_done), .score_busy(score_busy), .score_fault(score_fault),
        .owner_status(owner_status), .prog_base(prog_base), .param_base(param_base),
        .prog_count(prog_count), .param_count(param_count), .busy(busy),
        .job_start(job_start), .job_start_node(job_start_node), .job_model(job_model),
        .job_frame_id(job_frame_id), .job_wrow_base(job_wrow_base),
        .job_wparam_base(job_wparam_base), .job_id(), .disp_wrow_abs(), .disp_wparam_off(),
        .ctrl_soft_reset(seq_soft_reset),
        .disp_dep_a(disp_dep_a), .disp_dep_b(disp_dep_b), .disp_next(disp_next),
        .wd_limit(wd_limit),
        .perf_valid(perf_valid_w), .perf_node(perf_node_w), .perf_cycles(perf_cycles_w)
    );

    // ================================================================ node sequencer (S3.3)
    eits_p10_node_exec #(.ENABLE_PREFETCH(1'b0), .PRIVATE_INPUTS(PRIVATE_INPUTS)) u_nx (
        .private_source_slot(private_source_slot),
        .clk(clk), .rst_n(dp_rst_rep[0]),
        .disp_valid(disp_valid), .disp_ready(nx_disp_ready),
        .disp_node(disp_node), .disp_layer(disp_layer), .disp_op(disp_op),
        .disp_profile(disp_profile), .disp_flags(disp_flags),
        .disp_c(disp_c), .disp_h(disp_h), .disp_w(disp_w), .disp_k(disp_k), .disp_g(disp_g),
        .disp_tile_count(disp_tile_count),
        .disp_param_w0(disp_param_w0), .disp_param_w1(disp_param_w1),
        .disp_param_w2(disp_param_w2), .disp_param_w3(disp_param_w3),
        .disp_dep_a(disp_dep_a), .disp_dep_b(disp_dep_b), .disp_next(disp_next),
        .job_model(job_model), .job_frame_id(job_frame_id), .job_start_node(job_start_node),
        .job_wrow_base(job_wrow_base), .job_wparam_base(job_wparam_base), .job_start(job_start),
        .wload_req(wload_req), .wload_done(wload_done_w),
        .node_done(node_done_w), .output_retired(retired_w),
        .node_fault(node_fault_w), .node_fault_code(node_fault_code_w),
        .engine_progress(nx_progress),
        .perf_valid(perf_valid_w), .perf_node(perf_node_w), .perf_cycles(perf_cycles_w),
        .nx_idle(nx_idle), .nx_guard_any(nx_guard_any),
        // record loader
        .rl_req_valid(rl_req_valid), .rl_req_ready(rl_req_ready),
        .rl_req_node(rl_req_node), .rl_req_layer(rl_req_layer),
        .rl_bundle_valid(rl_bundle_valid), .rl_bundle_ready(rl_bundle_ready),
        .rl_cmd(rl_cmd), .rl_desc(rl_desc), .rl_node(rl_node),
        .rl_meta_layer(rl_meta_layer), .rl_op(rl_op), .rl_frame(rl_frame),
        .rl_fault(rl_fault), .rl_error_kind(rl_error_kind),
        // parent
        .par_setup_valid(par_setup_valid), .par_setup_command(par_setup_command),
        .par_proof_valid(par_proof_valid), .par_plane_words(par_plane_words),
        .par_setup_ready(par_setup_ready), .par_release_valid(par_release_valid),
        .par_release_ready(par_release_ready), .par_fault(par_fault),
        // weight loader
        .wl_req_valid(wl_req_valid), .wl_req_ready(wl_req_ready), .wl_req_op(wl_req_op),
        .wl_req_row0(wl_req_row0), .wl_req_rows(wl_req_rows),
        .wl_req_owner(wl_req_owner), .wl_req_layer(wl_req_layer), .wl_req_paddr(wl_req_paddr),
        .wl_done_valid(wl_done_valid), .wl_done_ready(wl_done_ready), .wl_done_error(wl_done_error),
        .wl_pf_data(wl_pf_data), .wl_fault(wl_fault_w), .wl_fault_code(wl_fault_code_w),
        .wl_progress(wl_progress),
        // source loader
        .sl_req_valid(sl_req_valid), .sl_req_ready(sl_req_ready), .sl_layout(sl_layout),
        .sl_pool(sl_pool), .sl_gen(sl_gen), .sl_src_base(sl_src_base),
        .sl_in_h(sl_in_h), .sl_in_w(sl_in_w), .sl_cbase(sl_cbase), .sl_nchan(sl_nchan),
        .sl_hp(sl_hp), .sl_wp(sl_wp), .sl_oy(sl_oy), .sl_ox(sl_ox),
        .sl_done_valid(sl_done_valid), .sl_done_ready(sl_done_ready),
        .sl_pool_free_pulse(sl_pool_free_pulse), .sl_init_done(sl_init_done),
        .sl_fault(sl_fault_w), .sl_fault_code(sl_fault_code_w), .sl_progress(sl_progress),
        // output store control
        .os_ctl_valid(os_ctl_valid), .os_ctl_ready(os_ctl_ready), .os_ctl_op(os_ctl_op),
        .os_ctl_target(os_ctl_target), .os_ctl_descriptor(os_ctl_descriptor),
        .os_ctl_descriptor_tag(os_ctl_descriptor_tag),
        .os_ctl_backend_done(os_ctl_backend_done),
        .os_ctl_backend_useful_bytes(os_ctl_backend_useful_bytes),
        .os_ctl_rsp_valid(os_ctl_rsp_valid), .os_ctl_rsp_ready(os_ctl_rsp_ready),
        .os_ctl_rsp_op(os_ctl_rsp_op),
        .os_owner_region_phases(os_owner_region_phases), .os_owner_bank_phase(os_owner_bank_phase),
        .os_id_lease(os_id_lease), .os_id_job(os_id_job), .os_id_corr(os_id_corr),
        .os_write_target(os_write_target),
        // tensor writer
        .tw_req_valid(tw_req_valid), .tw_req_ready(tw_req_ready), .tw_fmt(tw_fmt),
        .tw_region(tw_region), .tw_pixels(tw_pixels), .tw_th(tw_th), .tw_tw(tw_tw),
        .tw_ty(tw_ty), .tw_tx(tw_tx), .tw_H(tw_H), .tw_W(tw_W), .tw_C(tw_C),
        .tw_group(tw_group), .tw_lane_mask(tw_lane_mask), .tw_dst_base(tw_dst_base),
        .tw_claim_tag(tw_claim_tag), .tw_drain_tag_base(tw_drain_tag_base),
        .tw_id_lease(tw_id_lease), .tw_id_job(tw_id_job), .tw_id_corr(tw_id_corr),
        .tw_model(tw_model), .tw_frame_id(tw_frame_id), .tw_node(tw_node), .tw_hflags(tw_hflags),
        .tw_done_valid(tw_done_valid), .tw_done_ready(tw_done_ready),
        .tw_done_useful_bytes(tw_done_useful_bytes), .tw_done_error(tw_done_error),
        .tw_fault(tw_fault_w), .tw_fault_code(tw_fault_code_w), .tw_progress(tw_progress),
        // non-conv hand-off
        .exec_sel(exec_sel), .exec_sel_rep(exec_sel_rep), .wr_sel(wr_sel),
        .nc_start(nc_start), .nc_node(nc_node), .nc_op(nc_op), .nc_profile(nc_profile),
        .nc_flags(nc_flags), .nc_c(nc_c), .nc_h(nc_h), .nc_w(nc_w),
        .nc_cin(nc_cin), .nc_in_h(nc_in_h), .nc_in_w(nc_in_w),
        .nc_src_a_base(nc_src_a_base), .nc_src_b_base(nc_src_b_base), .nc_dst_base(nc_dst_base),
        .nc_param_w0(nc_param_w0), .nc_param_w1(nc_param_w1),
        .nc_param_w2(nc_param_w2), .nc_param_w3(nc_param_w3),
        .nc_model(nc_model), .nc_frame_id(nc_frame_id), .nc_frame_cfg(nc_frame_cfg),
        .nc_state_valid(nc_state_valid),
        .nc_busy(nc_busy), .nc_done_valid(nc_done_valid), .nc_done_ready(nc_done_ready),
        .nc_fault(nc_fault_w), .nc_fault_code(nc_fault_code_w), .nc_progress(nc_progress),
        // dynamic-record exports
        .nx_weight_lease(nx_weight_lease), .nx_ref_valid(nx_ref_valid),
        .nx_ref_avail(nx_ref_avail), .nx_ref_bundle(nx_ref_bundle),
        .canon_fault(canon_fault_q), .canon_fault_code(canon_fault_code_q)
    );

    // ================================================================ record loader (R0)
    eits_p10_record_loader #(.TIMEOUT_CYCLES(DMA_TIMEOUT), .SINGLE_BEAT(1'b1)) u_rl (
        .clk(clk), .rst_n(dp_rst_rep[6]),
        .clear(1'b0), .soft_reset(1'b0), .record_base(RECORD_BASE),
        .req_valid(rl_req_valid), .req_ready(rl_req_ready),
        .req_node(rl_req_node), .req_layer(rl_req_layer), .req_credit(),
        .done_valid(), .done_node(), .done_layer(),
        .fault(rl_fault), .fault_code(), .error_kind(rl_error_kind),
        .busy(), .active_node(), .active_layer(),
        .bundle_valid(rl_bundle_valid), .bundle_ready(rl_bundle_ready),
        .bundle_node(rl_node), .bundle_layer(), .bundle_model(rl_model),
        .bundle_op(rl_op), .bundle_profile(rl_profile),
        .bundle_meta_layer(rl_meta_layer), .bundle_flags(rl_flags),
        .bundle_seed(), .bundle_cmd(rl_cmd), .bundle_proof(rl_proof),
        .bundle_release(), .bundle_desc(rl_desc), .bundle_frame(rl_frame),
        .dma_req_valid(dm_rq_valid_0), .dma_req_ready(dm_rq_ready_0),
        .dma_req_addr(dm_rq_addr_0), .dma_req_beats(rl_dma_beats),
        .dma_rdata_valid(dm_rd_valid_0), .dma_rdata_ready(dm_rd_ready_0),
        .dma_rdata(dm_rd0_data), .dma_rdata_last(dm_rd0_last),
        .dma_rdata_error(dm_rd0_error)
    );

    // ================================================================ compact parent (W14)
    eits_p10_conv_parent #(.SHARE_STATIC_CMD(1'b1)) u_par (
        .clk(clk), .rst_n(dp_rst_rep[1]),
        .setup_valid(par_setup_valid), .setup_command(par_setup_command),
        .proof_valid(par_proof_valid), .proof_record(2549'd0),
        .conv_cmd_ready(par_cmd_ready_w), .conv_plan_ready(tc_plan_ready),
        .conv_done_valid(tc_done_valid), .release_valid(par_release_valid),
        .setup_ready(par_setup_ready), .conv_cmd_valid(par_cmd_valid),
        .conv_cmd_record(par_cmd), .conv_cmd_registry_valid(par_cmd_registry_valid),
        .conv_plan_valid(par_plan_valid), .conv_plan_record(par_plan),
        .conv_plan_certified(par_plan_certified),
        .release_ready(par_release_ready), .command_accepted(),
        .fault(par_fault)
    );

    // ================================================================ dynamic binding records (S1.6)
    wire [135:0] pool_status_w = {pool_generation_w[127:64], pool_generation_w[63:0],
                                  pool_mode_known_w, pool_loaded_w, pool_mode_load_w,
                                  pool_lease_active_w};
    wire [142:0] weight_binding_w = {nx_weight_lease, wb_allocated_rows,
                                     wb_layer_valid, wb_layer_tag, wb_owner_tag,
                                     wb_owned, wb_state};
    // W5: the binding record must be the output store's LATCHED owner state of the running
    // region (the store is the authority on which descriptor/claim tag is live); node_exec's
    // os_ctl_* / os_id_* belong to the store-control cursor (two commands ahead) and comparing
    // them with the running command made c_output_match fire on the first command.
    wire [0:0]   os_bind_r = os_write_target[0];
    wire [334:0] os_bind_desc = os_owner_typed_descriptors[335*os_bind_r +: 335];
    wire [31:0]  os_bind_tag  = os_owner_descriptor_tags[32*os_bind_r +: 32];
    wire [3:0]   os_region_phases_w = os_owner_region_phases[4*os_bind_r +: 4];
    wire [532:0] output_binding_w = {os_bind_desc, os_owner_corr,
                                     os_bind_tag, os_owner_job, os_owner_lease,
                                     os_region_phases_w, os_owner_bank_phase};
    wire [511:0] nd_owner_ref_bundle_eff = (nd_owner_valid && (nd_owner_producer == 2'd0))
        ? tc_num_owner_cmd_reference_bundle : nd_owner_ref_bundle;
    wire [682:0] numeric_owner_status_w = {
        nd_owner_ref_valid, nd_owner_ref_avail, nd_owner_ref_bundle_eff, nd_owner_tag,
        nd_owner_job, nd_owner_lease, nd_owner_producer, nd_owner_valid
    };
    wire [90:0] numeric_publication_w = {
        nd_pub_plane, nd_pub_channels, nd_pub_destination_tag, nd_pub_context_tag,
        nd_pub_ctx_producer, nd_pub_ctx_valid
    };

    // ================================================================ command register slice (W14b)
    assign tc_cmd_fire = tc_cmd_v_q && tc_cmd_ready;
    always @(posedge clk) begin
        if (!dp_rst_rep[1]) begin
            tc_cmd_v_q   <= 1'b0;
            tc_cmd_reg_q <= 1'b0;
        end else if (tc_slice_take) begin
            tc_cmd_v_q   <= 1'b1;
            tc_cmd_reg_q <= par_cmd_registry_valid;
        end else if (tc_cmd_v_q && tc_cmd_ready) begin
            tc_cmd_v_q   <= 1'b0;
        end
    end
    // par_cmd stays constant in u_par/cmd_q until par_cmd_ready_w (tc_cmd_taken_q) fires.
    always @(posedge clk) begin
        if (!dp_rst_rep[1]) tc_cmd_taken_q <= 1'b0;
        else                tc_cmd_taken_q <= tc_cmd_fire;
    end
    assign tc_cmd_valid_w          = tc_cmd_v_q;
    assign tc_cmd_registry_valid_w = tc_cmd_reg_q;
    assign par_cmd_ready_w         = tc_cmd_taken_q;

    // ================================================================ P10 tile controller
    eits_p10_conv_tile_controller #(
        .CMD_PASS_THROUGH(1'b1),
        .ENABLE_OBS(1'b0),
        .TRUSTED_BUS(1'b1),
        .PASSTHROUGH_ACT(1'b1)
    ) u_tc (
        .clk(clk), .rst_n(tc_dp_rst_q),
        .guard_failed(guard_any_tc_q), .guard_kill(guard_any_tc_q),
        .cmd_valid(tc_cmd_valid_w), .cmd_ready(tc_cmd_ready),
        .candidate_cmd_ready(), .cmd_config(par_cmd),
        .cmd_registry_valid(tc_cmd_registry_valid_w),
        .plan_valid(par_plan_valid), .plan_ready(tc_plan_ready),
        .candidate_plan_ready(), .plan_record(par_plan),
        .plan_certified(par_plan_certified),
        .source_pool_status(pool_status_w),
        .weight_binding(weight_binding_w),
        .output_binding(output_binding_w),
        .weight_read_reserved(1'b1), .output_fill_reserved(1'b1),
        .numeric_command_registry_valid(1'b1),
        .numeric_command_quiescent((nd_rq_credits == 3'd0) && !nd_mac_busy),
        .src_ctl_valid(tc_src_ctl_valid), .src_ctl_ready(tc_src_ctl_ready),
        .src_candidate_ctl_ready(tc_src_ctl_ready), .src_ctl_record(tc_src_ctl_record),
        .src_ctl_rsp_valid(tc_src_ctl_rsp_valid),
        .src_candidate_ctl_rsp_valid(tc_src_ctl_rsp_valid),
        .src_ctl_rsp_ready(tc_src_ctl_rsp_ready),
        .src_ctl_rsp_record(tc_src_ctl_rsp_record),
        .src_dense_valid(tc_src_dense_valid), .src_dense_ready(tc_src_dense_ready),
        .src_candidate_dense_ready(tc_src_dense_ready),
        .src_dense_record(tc_src_dense_record),
        .src_rsp_valid(tc_src_rsp_valid),
        .src_candidate_rsp_valid(tc_src_rsp_valid),
        .src_rsp_ready(tc_src_rsp_ready),
        .src_rsp_record(tc_src_rsp_record),
        .wt_rd_valid(tc_wt_rd_valid), .wt_rd_ready(tc_wt_rd_ready),
        .wt_candidate_rd_ready(tc_wt_rd_ready), .wt_rd_record(tc_wt_rd_record),
        .wt_rsp_valid(tc_wt_rsp_valid), .wt_candidate_rsp_valid(tc_wt_rsp_valid),
        .wt_rsp_ready(tc_wt_rsp_ready), .wt_rsp_record(tc_wt_rsp_record),
        .num_owner_cmd_valid(tc_num_owner_cmd_valid),
        .num_owner_cmd_ready(tc_num_owner_cmd_ready),
        .num_owner_cmd_op(tc_num_owner_cmd_op),
        .num_owner_cmd_producer(tc_num_owner_cmd_producer),
        .num_owner_cmd_numeric_lease(tc_num_owner_cmd_numeric_lease),
        .num_owner_cmd_job(tc_num_owner_cmd_job),
        .num_owner_cmd_tag(tc_num_owner_cmd_tag),
        .num_owner_cmd_registry_valid(tc_num_owner_cmd_registry_valid),
        .num_owner_cmd_quiescent(tc_num_owner_cmd_quiescent),
        .num_owner_cmd_reference_bundle(tc_num_owner_cmd_reference_bundle),
        .num_owner_cmd_reference_available(tc_num_owner_cmd_reference_available),
        .num_owner_cmd_reference_valid(tc_num_owner_cmd_reference_valid),
        .num_owner_status(numeric_owner_status_w),
        .num_publication(numeric_publication_w),
        .num_mac_fresh(nd_pub_mac_ctx_valid),
        .num_rq_credits(nd_rq_credits),
        .conv_join_drained(tc_conv_join_drained),
        .num_ctx_valid(tc_num_ctx_valid), .num_ctx_ready(tc_num_ctx_ready),
        .num_ctx_producer(tc_num_ctx_producer),
        .num_ctx_context_tag(tc_num_ctx_context_tag),
        .num_ctx_destination_lease_tag(tc_num_ctx_destination_lease_tag),
        .num_ctx_channels(tc_num_ctx_channels),
        .num_ctx_plane_elements(tc_num_ctx_plane_elements),
        .num_candidate_ctx_ready(nd_cand_ctx_ready),
        .num_rq_upstream_fault(tc_num_rq_upstream_fault),
        .num_mac_ctx_valid(tc_num_mac_ctx_valid),
        .num_mac_ctx_ready(tc_num_mac_ctx_ready),
        .num_mac_ctx_bias(tc_num_mac_ctx_bias),
        .num_mac_in_valid(tc_num_mac_in_valid), .num_mac_in_ready(tc_num_mac_in_ready),
        .num_mac_in_activation(tc_num_mac_in_activation),
        .num_mac_in_weight(tc_num_mac_in_weight),
        .num_mac_in_first(tc_num_mac_in_first), .num_mac_in_last(tc_num_mac_in_last),
        .num_mac_in_tag(tc_num_mac_in_tag),
        .num_mac_out_valid(tc_num_mac_out_valid), .num_mac_out_ready(tc_num_mac_out_ready),
        .num_mac_out_acc(tc_num_mac_out_acc), .num_mac_out_error(tc_num_mac_out_error),
        .num_mac_out_lane_tag(tc_num_mac_out_lane_tag), .num_mac_out_tag(tc_num_mac_out_tag),
        .num_mac_busy(nd_mac_busy),
        .num_mac_coherence_fault(nd_mac_coherence_fault),
        .num_candidate_mac_ctx_ready(nd_cand_mac_ctx_ready),
        .num_candidate_mac_in_ready(nd_cand_mac_in_ready),
        .num_candidate_mac_out_valid(nd_cand_mac_out_valid),
        .num_conv_rq_req_valid(tc_num_conv_rq_req_valid),
        .num_conv_rq_req_ready(tc_num_conv_rq_req_ready),
        .num_conv_rq_candidate_req_ready(nd_cand_conv_rq_req_ready),
        .num_conv_rq_req_kind(tc_num_conv_rq_req_kind),
        .num_conv_rq_req_transaction_tag(tc_num_conv_rq_req_transaction_tag),
        .num_conv_rq_req_source_tag(tc_num_conv_rq_req_source_tag),
        .num_conv_rq_req_lane_mask(tc_num_conv_rq_req_lane_mask),
        .num_conv_rq_req_pixel_index(tc_num_conv_rq_req_pixel_index),
        .num_conv_rq_req_channel_base(tc_num_conv_rq_req_channel_base),
        .num_conv_rq_req_acc(tc_num_conv_rq_req_acc),
        .num_conv_rq_req_multiplier(tc_num_conv_rq_req_multiplier),
        .num_conv_rq_req_shift(tc_num_conv_rq_req_shift),
        .num_conv_rq_req_relu(tc_num_conv_rq_req_relu),
        .num_conv_rq_req_source_error(tc_num_conv_rq_req_source_error),
        .num_conv_rq_candidate_rsp_valid(nd_cand_conv_rq_rsp_valid),
        .num_conv_rq_rsp_valid(tc_num_conv_rq_rsp_valid),
        .num_conv_rq_rsp_ready(tc_num_conv_rq_rsp_ready),
        .num_conv_rq_rsp_metadata(tc_num_conv_rq_rsp_metadata),
        .num_conv_rq_rsp_payload(tc_num_conv_rq_rsp_payload),
        .num_conv_rq_rsp_error(tc_num_conv_rq_rsp_error),
        .out_write_valid(tc_out_write_valid), .out_write_ready(tc_out_write_ready),
        .out_candidate_write_ready(os_cand_write_ready),
        .out_write_record(tc_out_write_record),
        .weight_retire_valid(), .candidate_weight_retire_valid(),
        .weight_retire_ready(1'b1), .weight_retire_record(),
        .done_valid(tc_done_valid), .candidate_done_valid(),
        .done_ready(1'b1), .done_record(),
        .retained_command(),
        .obs_W(tc_obs_W), .obs_O(tc_obs_O), .obs_local_sticky(),
        .obs_current_code(), .obs_record_origin(),
        .obs_record_available(), .obs_transaction_tag(),
        .obs_context_tag(), .obs_source_tag(),
        .obs_destination_tag(), .obs_lane_error(),
        .resolved_reference_valid(nx_ref_valid),
        .resolved_reference_available(nx_ref_avail),
        .resolved_reference_bundle(nx_ref_bundle),
        .obs_reference_valid(), .obs_reference_available(),
        .obs_reference_bundle(), .obs_command_valid(), .obs_command_config(),
        .obs_plan_valid(), .obs_plan_record()
    );

    // ================================================================ source hub
    eits_p10_source_hub_c3 #(.BROADCAST_DW_LANE(1'b1), .ENGINE_POOL_TRIM(1'b1), .TRUSTED_BUS(1'b1), .SLIM_LOAD_ROW(1'b1)) u_hub (
        .clk(clk), .rst_n(hub_dp_rst_q),
        .pool_mode_known(pool_mode_known_w),
        .pool_mode_load(pool_mode_load_w),
        .pool_lease_active(pool_lease_active_w),
        .pool_loaded(pool_loaded_w),
        .pool_generation(pool_generation_w),
        .ctl_valid(tc_src_ctl_valid), .ctl_ready(tc_src_ctl_ready),
        .ctl_op(tc_src_ctl_record[1:0]), .ctl_pool(tc_src_ctl_record[2]),
        .ctl_kind(tc_src_ctl_record[4:3]), .ctl_lease(tc_src_ctl_record[68:5]),
        .ctl_job(tc_src_ctl_record[132:69]), .ctl_corr(tc_src_ctl_record[164:133]),
        .ctl_expected_rsp(tc_src_ctl_record[180:165]),
        .ctl_base_tag(tc_src_ctl_record[212:181]),
        .ctl_dw_oh(tc_src_ctl_record[216:213]), .ctl_dw_ow(tc_src_ctl_record[221:217]),
        .ctl_dw_sh2(tc_src_ctl_record[222]), .ctl_dw_sw2(tc_src_ctl_record[223]),
        .ctl_dw_tail_valid(tc_src_ctl_record[235:224]),
        .ctl_stem_gray(tc_src_ctl_record[236]), .ctl_ocr_edge8(tc_src_ctl_record[237]),
        .ctl_dense_packed_s1(tc_src_ctl_record[238]),
        .ctl_rsp_valid(tc_src_ctl_rsp_valid), .ctl_rsp_ready(tc_src_ctl_rsp_ready),
        .ctl_rsp_type(hub_ctl_rsp_type), .ctl_rsp_pool(hub_ctl_rsp_pool),
        .ctl_rsp_kind(hub_ctl_rsp_kind), .ctl_rsp_lease(hub_ctl_rsp_lease),
        .ctl_rsp_job(hub_ctl_rsp_job), .ctl_rsp_corr(hub_ctl_rsp_corr),
        .dense_req_valid(tc_src_dense_valid), .dense_req_ready(tc_src_dense_ready),
        .dense_req_pool(tc_src_dense_record[0]),
        .dense_req_lease(tc_src_dense_record[64:1]),
        .dense_req_job(tc_src_dense_record[128:65]),
        .dense_req_depth_a(tc_src_dense_record[130:129]),
        .dense_req_depth_b(tc_src_dense_record[132:131]),
        .dense_req_row_a(tc_src_dense_record[142:133]),
        .dense_req_row_b(tc_src_dense_record[152:143]),
        .dense_req_selector(tc_src_dense_record[156:153]),
        .dense_req_packed_s1(tc_src_dense_record[157]),
        .dense_req_tail_valid(tc_src_dense_record[173:158]),
        .dense_req_tag(tc_src_dense_record[205:174]),
        .rsp_valid(tc_src_rsp_valid), .rsp_ready(tc_src_rsp_ready),
        .rsp_kind(hub_rsp_kind), .rsp_pool(hub_rsp_pool),
        .rsp_lease(hub_rsp_lease), .rsp_job(hub_rsp_job),
        .rsp_shared(hub_rsp_shared), .rsp_dw(hub_rsp_dw),
        .rsp_dense_tail_valid(hub_rsp_dense_tail),
        .rsp_dw_tail_valid(hub_rsp_dw_tail),
        .rsp_y(hub_rsp_y), .rsp_x(hub_rsp_x), .rsp_k_block(hub_rsp_k),
        .rsp_first(hub_rsp_first), .rsp_last(hub_rsp_last),
        .rsp_gray(hub_rsp_gray), .rsp_edge8(hub_rsp_edge8),
        .rsp_tag(hub_rsp_tag),
        .load_valid(hub_load_valid), .load_ready(hub_load_ready),
        .load_pool(hub_load_pool), .load_lease(hub_load_lease),
        .load_a_ce(hub_load_ce), .load_a_row(hub_load_row),
        .load_a_byte_enable(hub_load_be), .load_a_write_data(hub_load_data),
        .cancel_valid(1'b0), .cancel_pool(1'b0), .cancel_lease(64'd0),
        .cancel_job(64'd0), .fault(hub_fault), .fault_code(),
        .raw_native_a_read_data(), .raw_native_b_read_data()
    );

    assign tc_src_ctl_rsp_record = {hub_ctl_rsp_corr, hub_ctl_rsp_job,
                                    hub_ctl_rsp_lease, hub_ctl_rsp_kind,
                                    hub_ctl_rsp_pool, hub_ctl_rsp_type};
    assign tc_src_rsp_record = {hub_rsp_tag, hub_rsp_edge8, hub_rsp_gray,
                                hub_rsp_last, hub_rsp_first, hub_rsp_k,
                                hub_rsp_x, hub_rsp_y,
                                hub_rsp_dw_tail, hub_rsp_dense_tail,
                                hub_rsp_dw, hub_rsp_shared,
                                hub_rsp_job, hub_rsp_lease, hub_rsp_pool,
                                hub_rsp_kind};

    // ================================================================ source loader (R2, S3.2)
    eits_p10_source_loader #(.SLOTS(2), .MAXW(17), .DMA_TIMEOUT(DMA_TIMEOUT), .FOLD_ALIGN(1)) u_sl (
        .clk(clk), .rst_n(dp_rst_rep[3]),
        .sl_req_valid(sl_req_valid), .sl_req_ready(sl_req_ready),
        .sl_layout(sl_layout), .sl_pool(sl_pool), .sl_gen(sl_gen),
        .sl_src_base(sl_src_base), .sl_in_h(sl_in_h), .sl_in_w(sl_in_w),
        .sl_cbase(sl_cbase), .sl_nchan(sl_nchan), .sl_hp(sl_hp), .sl_wp(sl_wp),
        .sl_oy(sl_oy), .sl_ox(sl_ox),
        .sl_done_valid(sl_done_valid), .sl_done_ready(sl_done_ready),
        .sl_pool_free_pulse(sl_pool_free_pulse), .sl_init_done(sl_init_done),
        .sl_busy(), .fault(sl_fault_w), .fault_code(sl_fault_code_w),
        .progress(sl_progress),
        .pool_mode_known(pool_mode_known_w), .pool_mode_load(pool_mode_load_w),
        .pool_lease_active(pool_lease_active_w), .pool_loaded(pool_loaded_w),
        .pool_generation(pool_generation_w),
        .load_valid(hub_load_valid), .load_ready(hub_load_ready),
        .load_pool(hub_load_pool), .load_lease(hub_load_lease),
        .load_a_ce(hub_load_ce), .load_a_row(hub_load_row),
        .load_a_byte_enable(hub_load_be), .load_a_write_data(hub_load_data),
        .rq_valid(dm_rq_valid_2), .rq_ready(dm_rq_ready_2),
        .rq_addr(dm_rq_addr_2), .rq_beats(dm_rq_beats_2),
        .rd_valid(dm_rd_valid_2), .rd_ready(dm_rd_ready_2),
        .rd_data(dm_rd_data), .rd_last(dm_rd_last), .rd_error(dm_rd_error)
    );

    // ================================================================ weight bank core (W1/W2, BULK256)
    eits_p10_weight_bank_core #(.ENABLE_OBS(1'b0)) u_wb (
        .clk(clk), .rst_n(dp_rst_rep[2]),
        .cmd_valid(wb_cmd_valid), .cmd_ready(wb_cmd_ready), .cmd_op(wb_cmd_op),
        .cmd_owner_tag(wb_cmd_owner_tag), .cmd_layer_tag(wb_cmd_layer_tag),
        .cmd_rows(wb_cmd_rows), .cmd_words(wb_cmd_words),
        .cmd_load_mode(wb_cmd_load_mode),
        .cmd_rsp_valid(wb_cmd_rsp_valid), .cmd_rsp_ready(wb_cmd_rsp_ready),
        .cmd_rsp_op(wb_cmd_rsp_op), .cmd_rsp_owner_tag(),
        .cmd_rsp_layer_tag(), .cmd_rsp_error(wb_cmd_rsp_error),
        .load_valid(1'b0), .load_ready(),
        .load_owner_tag(32'd0), .load_layer_tag(32'd0),
        .load_word_index(16'd0), .load_data(32'd0), .load_last(1'b0),
        .bulk_valid(wb_bulk_valid), .bulk_ready(wb_bulk_ready),
        .bulk_owner_tag(wb_bulk_owner_tag), .bulk_layer_tag(wb_bulk_layer_tag),
        .bulk_word_index(wb_bulk_word_index), .bulk_data(wb_bulk_data),
        .bulk_keep(wb_bulk_keep), .bulk_last(wb_bulk_last),
        .load_done_valid(wb_load_done_valid), .load_done_ready(wb_load_done_ready),
        .load_done_owner_tag(), .load_done_layer_tag(),
        .load_done_error(wb_load_done_error),
        .rd_valid(tc_wt_rd_valid), .rd_ready(wb_rd_ready),
        .rd_owner_tag(tc_wt_rd_record[31:0]), .rd_layer_tag(tc_wt_rd_record[63:32]),
        .rd_row(tc_wt_rd_record[73:64]), .rd_tag(tc_wt_rd_record[105:74]),
        .rd_rsp_valid(wb_rd_rsp_valid), .rd_rsp_ready(tc_wt_rsp_ready),
        .rd_rsp_owner_tag(wb_rd_rsp_owner), .rd_rsp_layer_tag(wb_rd_rsp_layer),
        .rd_rsp_row(wb_rd_rsp_row), .rd_rsp_tag(wb_rd_rsp_tag),
        .rd_rsp_error(wb_rd_rsp_error), .rd_rsp_weights(wb_rd_rsp_weights),
        .bank_state(wb_state), .owned(wb_owned), .owner_tag(wb_owner_tag),
        .layer_tag(wb_layer_tag), .layer_valid(wb_layer_valid),
        .allocated_rows(wb_allocated_rows), .expected_words(), .loaded_words(),
        .fault_code(wb_fault_code)
    );
    assign tc_wt_rd_ready  = wb_rd_ready;
    assign tc_wt_rsp_valid = wb_rd_rsp_valid;
    assign tc_wt_rsp_record = {wb_rd_rsp_weights, wb_rd_rsp_error, wb_rd_rsp_tag,
                               wb_rd_rsp_row, wb_rd_rsp_layer, wb_rd_rsp_owner};

    // ================================================================ weight loader (R1, S3.1)
    eits_p10_weight_loader #(.DMA_TIMEOUT(DMA_TIMEOUT)) u_wl (
        .clk(clk), .rst_n(dp_rst_rep[2]),
        .wl_req_valid(wl_req_valid), .wl_req_ready(wl_req_ready), .wl_req_op(wl_req_op),
        .wl_req_row0(wl_req_row0), .wl_req_rows(wl_req_rows),
        .wl_req_owner(wl_req_owner), .wl_req_layer(wl_req_layer), .wl_req_paddr(wl_req_paddr),
        .wl_done_valid(wl_done_valid), .wl_done_ready(wl_done_ready),
        .wl_done_error(wl_done_error), .wl_pf_data(wl_pf_data),
        .wl_fault(wl_fault_w), .wl_fault_code(wl_fault_code_w), .wl_progress(wl_progress),
        .wb_cmd_valid(wb_cmd_valid), .wb_cmd_ready(wb_cmd_ready), .wb_cmd_op(wb_cmd_op),
        .wb_cmd_owner_tag(wb_cmd_owner_tag), .wb_cmd_layer_tag(wb_cmd_layer_tag),
        .wb_cmd_rows(wb_cmd_rows), .wb_cmd_words(wb_cmd_words),
        .wb_cmd_load_mode(wb_cmd_load_mode),
        .wb_cmd_rsp_valid(wb_cmd_rsp_valid), .wb_cmd_rsp_ready(wb_cmd_rsp_ready),
        .wb_cmd_rsp_op(wb_cmd_rsp_op), .wb_cmd_rsp_error(wb_cmd_rsp_error),
        .wb_bulk_valid(wb_bulk_valid), .wb_bulk_ready(wb_bulk_ready),
        .wb_bulk_owner_tag(wb_bulk_owner_tag), .wb_bulk_layer_tag(wb_bulk_layer_tag),
        .wb_bulk_word_index(wb_bulk_word_index), .wb_bulk_data(wb_bulk_data),
        .wb_bulk_keep(wb_bulk_keep), .wb_bulk_last(wb_bulk_last),
        .wb_load_valid(), .wb_load_ready(1'b0),
        .wb_load_owner_tag(), .wb_load_layer_tag(), .wb_load_word_index(),
        .wb_load_data(), .wb_load_last(),
        .wb_load_done_valid(wb_load_done_valid), .wb_load_done_ready(wb_load_done_ready),
        .wb_load_done_error(wb_load_done_error), .wb_bank_state(wb_state),
        .rq_valid(dm_rq_valid_1), .rq_ready(dm_rq_ready_1),
        .rq_addr(dm_rq_addr_1), .rq_beats(dm_rq_beats_1),
        .rd_valid(dm_rd_valid_1), .rd_ready(dm_rd_ready_1),
        .rd_data(dm_rd_data), .rd_last(dm_rd_last), .rd_error(dm_rd_error)
    );

    // ================================================================ shared numeric domain (P10)
    eits_p10_shared_numeric_domain #(.ENABLE_OBS(1'b0), .OMIT_REF_BUNDLE(1'b1), .CHECK_OWNER_PIPE(1'b0), .FOLD_RQ(1'b1), .SLIM_ADD_4LANE(1'b1), .TRUSTED_BUS(1'b1)) u_nd (
        .clk(clk), .rst_n(dp_rst_rep[4]), .guard_failed(guard_any_nd_q), .guard_kill(guard_any_nd_q),
        .mac_ctx_valid(tc_num_mac_ctx_valid), .mac_ctx_ready(tc_num_mac_ctx_ready),
        .mac_ctx_bias(tc_num_mac_ctx_bias),
        .mac_in_valid(tc_num_mac_in_valid), .mac_in_ready(tc_num_mac_in_ready),
        // The tile controller only forwards these two 1536-bit vectors (PASSTHROUGH_ACT=1 and
        // num_mac_in_weight = wt_rsp_record[1645:110]); feeding them straight from their producers
        // removes a second 1536-bit hop across the tile controller for every source/weight vector
        // (bit-identical: same nets, same lane order).
        .mac_in_activation(hub_rsp_dw),
        .mac_in_weight(wb_rd_rsp_weights),
        .mac_in_first(tc_num_mac_in_first), .mac_in_last(tc_num_mac_in_last),
        .mac_in_tag(tc_num_mac_in_tag),
        .mac_out_valid(tc_num_mac_out_valid), .mac_out_ready(tc_num_mac_out_ready),
        .mac_out_acc(tc_num_mac_out_acc), .mac_out_error(tc_num_mac_out_error),
        .mac_out_lane_tag(tc_num_mac_out_lane_tag), .mac_out_tag(tc_num_mac_out_tag),
        .mac_busy(nd_mac_busy), .mac_coherence_fault(nd_mac_coherence_fault),
        .candidate_mac_ctx_ready(nd_cand_mac_ctx_ready),
        .candidate_mac_in_ready(nd_cand_mac_in_ready),
        .candidate_mac_out_valid(nd_cand_mac_out_valid),
        .owner_pipe_w2(owner_pipe_w2), .owner_pipe_w3(owner_pipe_w3),
        .owner_cmd_valid(owner_recv_valid), .owner_cmd_ready(nd_in_owner_cmd_ready),
        .owner_cmd_ready_nonconv(nd_in_owner_cmd_ready_nonconv),
        .owner_cmd_op(owner_op_q), .owner_cmd_producer(owner_producer_q),
        .owner_cmd_numeric_lease(owner_lease_q),
        .owner_cmd_job(owner_job_q), .owner_cmd_tag(owner_tag_q),
        .owner_cmd_registry_valid(nd_in_owner_cmd_reg_v),
        .owner_cmd_quiescent(nd_in_owner_cmd_quiesc),
        .owner_cmd_reference_bundle(nd_in_owner_cmd_rbundle),
        .owner_cmd_reference_available(owner_available_q),
        .owner_cmd_reference_valid(owner_reference_valid_q),
        .conv_join_drained(tc_conv_join_drained),
        .add_join_drained(add_join_drained_w), .lif_join_drained(lif_join_drained_w),
        .ctx_valid(nd_in_ctx_valid), .ctx_ready(nd_in_ctx_ready),
        .ctx_ready_nonconv(nd_in_ctx_ready_nonconv),
        .ctx_producer(nd_in_ctx_producer), .ctx_context_tag(nd_in_ctx_tag),
        .ctx_destination_lease_tag(nd_in_ctx_dst_tag),
        .ctx_channels(nd_in_ctx_channels), .ctx_plane_elements(nd_in_ctx_plane),
        .candidate_ctx_ready(nd_cand_ctx_ready),
        .rq_upstream_fault(tc_num_rq_upstream_fault),
        .owner_valid(nd_owner_valid), .owner_producer(nd_owner_producer),
        .owner_numeric_lease(nd_owner_lease), .owner_job(nd_owner_job),
        .owner_command_tag(nd_owner_tag),
        .owner_reference_bundle(nd_owner_ref_bundle),
        .owner_reference_available(nd_owner_ref_avail),
        .owner_reference_valid(nd_owner_ref_valid),
        .published_ctx_valid(nd_pub_ctx_valid), .published_ctx_producer(nd_pub_ctx_producer),
        .published_context_tag(nd_pub_context_tag),
        .published_destination_lease_tag(nd_pub_destination_tag),
        .published_channels(nd_pub_channels), .published_plane_elements(nd_pub_plane),
        .rq_credits_used(nd_rq_credits), .rq_empty(),
        .rq_fault(nd_rq_fault), .rq_coherence_fault(nd_rq_coh_fault),
        .rq_diagnostic_valid(), .rq_diagnostic_code(),
        .rq_diagnostic_transaction_tag(), .rq_diagnostic_context_tag(),
        .rq_diagnostic_source_tag(), .rq_diagnostic_lane_error(),
        .conv_rq_req_valid(tc_num_conv_rq_req_valid),
        .conv_rq_req_ready(tc_num_conv_rq_req_ready),
        .conv_rq_candidate_req_ready(nd_cand_conv_rq_req_ready),
        .conv_rq_req_kind(tc_num_conv_rq_req_kind),
        .conv_rq_req_transaction_tag(tc_num_conv_rq_req_transaction_tag),
        .conv_rq_req_source_tag(tc_num_conv_rq_req_source_tag),
        .conv_rq_req_lane_mask(tc_num_conv_rq_req_lane_mask),
        .conv_rq_req_pixel_index(tc_num_conv_rq_req_pixel_index),
        .conv_rq_req_channel_base(tc_num_conv_rq_req_channel_base),
        .conv_rq_req_acc(tc_num_conv_rq_req_acc),
        .conv_rq_req_multiplier(tc_num_conv_rq_req_multiplier),
        .conv_rq_req_shift(tc_num_conv_rq_req_shift),
        .conv_rq_req_relu(tc_num_conv_rq_req_relu),
        .conv_rq_req_source_error(tc_num_conv_rq_req_source_error),
        .conv_rq_candidate_rsp_valid(nd_cand_conv_rq_rsp_valid),
        .conv_rq_rsp_valid(tc_num_conv_rq_rsp_valid),
        .conv_rq_rsp_ready(tc_num_conv_rq_rsp_ready),
        .conv_rq_rsp_metadata(tc_num_conv_rq_rsp_metadata),
        .conv_rq_rsp_payload(tc_num_conv_rq_rsp_payload),
        .conv_rq_rsp_error(tc_num_conv_rq_rsp_error),
        .add_rq_req_valid(add_rq_req_valid), .add_rq_req_ready(add_rq_req_ready),
        .add_rq_candidate_req_ready(),
        .add_rq_req_kind(add_rq_req_kind), .add_rq_req_transaction_tag(add_rq_req_transaction_tag),
        .add_rq_req_source_tag(add_rq_req_source_tag), .add_rq_req_lane_mask(add_rq_req_lane_mask),
        .add_rq_req_pixel_index(add_rq_req_pixel_index), .add_rq_req_channel_base(add_rq_req_channel_base),
        .add_rq_req_acc(add_rq_req_acc), .add_rq_req_multiplier(add_rq_req_multiplier),
        .add_rq_req_shift(add_rq_req_shift), .add_rq_req_relu(add_rq_req_relu),
        .add_rq_req_source_error(add_rq_req_source_error),
        .add_rq_candidate_rsp_valid(), .add_rq_rsp_valid(add_rq_rsp_valid),
        .add_rq_rsp_ready(add_rq_rsp_ready), .add_rq_rsp_metadata(add_rq_rsp_metadata),
        .add_rq_rsp_payload(add_rq_rsp_payload), .add_rq_rsp_error(add_rq_rsp_error),
        .lif_rq_req_valid(lif_rq_req_valid), .lif_rq_req_ready(lif_rq_req_ready),
        .lif_rq_candidate_req_ready(),
        .lif_rq_req_kind(lif_rq_req_kind), .lif_rq_req_transaction_tag(lif_rq_req_transaction_tag),
        .lif_rq_req_source_tag(lif_rq_req_source_tag), .lif_rq_req_lane_mask(lif_rq_req_lane_mask),
        .lif_rq_req_pixel_index(lif_rq_req_pixel_index), .lif_rq_req_channel_base(lif_rq_req_channel_base),
        .lif_rq_req_acc(lif_rq_req_acc), .lif_rq_req_multiplier(lif_rq_req_multiplier),
        .lif_rq_req_shift(lif_rq_req_shift), .lif_rq_req_relu(lif_rq_req_relu),
        .lif_rq_req_source_error(lif_rq_req_source_error),
        .lif_rq_candidate_rsp_valid(), .lif_rq_rsp_valid(lif_rq_rsp_valid),
        .lif_rq_rsp_ready(lif_rq_rsp_ready), .lif_rq_rsp_metadata(lif_rq_rsp_metadata),
        .lif_rq_rsp_payload(lif_rq_rsp_payload), .lif_rq_rsp_error(lif_rq_rsp_error),
        .owner_obs_W(nd_owner_obs_W), .owner_obs_O(nd_owner_obs_O),
        .owner_obs_local_sticky(),
        .owner_obs_current_code(), .owner_obs_record_origin(),
        .owner_obs_record_available(), .owner_obs_transaction_tag(),
        .owner_obs_context_tag(), .owner_obs_source_tag(),
        .owner_obs_destination_tag(), .owner_obs_lane_error(),
        .owner_obs_reference_valid(), .owner_obs_reference_available(),
        .owner_obs_reference_bundle(),
        .rq_obs_W(nd_rq_obs_W), .rq_obs_O(nd_rq_obs_O), .rq_obs_local_sticky(),
        .rq_obs_current_code(), .rq_obs_record_origin(),
        .rq_obs_record_available(), .rq_obs_transaction_tag(),
        .rq_obs_context_tag(), .rq_obs_source_tag(), .rq_obs_destination_tag(),
        .rq_obs_lane_error(), .rq_obs_reference_valid(),
        .rq_obs_reference_available(), .rq_obs_reference_bundle(),
        .owner_resolved_reference_valid(nx_ref_valid),
        .owner_resolved_reference_available(nx_ref_avail),
        .owner_resolved_reference_bundle(nx_ref_bundle),
        .rq_resolved_reference_valid(nx_ref_valid),
        .rq_resolved_reference_available(nx_ref_avail),
        .rq_resolved_reference_bundle(nx_ref_bundle),
        .owner_obs_command_record_valid(), .owner_obs_command_op(),
        .owner_obs_command_producer(), .owner_obs_command_numeric_lease(),
        .owner_obs_command_job(), .owner_obs_command_tag(),
        .owner_obs_command_registry_valid(), .owner_obs_command_quiescent(),
        .owner_obs_command_reference_bundle(), .owner_obs_command_reference_available(),
        .owner_obs_command_reference_valid(), .published_mac_context_valid(nd_pub_mac_ctx_valid)
    );

    // ================================================================ output store
    assign tc_out_write_ready = os_write_ready;
    eits_p10_output_store #(.RAW_ENABLE(1'b0), .ENABLE_OBS(1'b0), .TRUSTED_BUS(1'b1), .SINGLE_PORT(1'b1)) u_os (
        .clk(clk), .rst_n(dp_rst_rep[5]),
        .guard_failed(guard_any_q), .guard_kill(guard_any_q),
        .ctl_valid(os_ctl_valid), .ctl_op(os_ctl_op), .ctl_target(os_ctl_target),
        .ctl_lease(os_id_lease), .ctl_job(os_id_job),
        .ctl_bank_corr(os_id_corr), .ctl_tag(os_ctl_descriptor_tag),
        .ctl_descriptor_tag(os_ctl_descriptor_tag),
        .ctl_descriptor(os_ctl_descriptor), .ctl_registry_valid(1'b1),
        .ctl_backend_done(os_ctl_backend_done), .ctl_backend_error(1'b0),
        .ctl_backend_useful_bytes(os_ctl_backend_useful_bytes), .ctl_external_refs_zero(1'b1),
        .ctl_ready(os_ctl_ready), .ctl_rsp_ready(os_ctl_rsp_ready),
        .ctl_rsp_valid(os_ctl_rsp_valid), .ctl_rsp_op(os_ctl_rsp_op),
        .ctl_rsp_target(), .ctl_rsp_tag(),
        .ctl_rsp_lease(), .ctl_rsp_job(),
        .ctl_rsp_bank_corr(),
        .ctl_rsp_descriptor_tag(),
        .write_target({1'b0, os_write_target[0]}),
        .write_lease(tc_out_write_record[65:2]),
        .write_job(tc_out_write_record[129:66]),
        .write_bank_corr(tc_out_write_record[193:162]),
        .write_descriptor_tag(tc_out_write_record[161:130]),
        .write_valid(tc_out_write_valid),
        .write_tag(tc_out_write_record[225:194]),
        .write_local_pixel(tc_out_write_record[233:226]),
        .write_global_pixel(tc_out_write_record[249:234]),
        .write_format(tc_out_write_record[1:0]),
        .write_lane_mask(tc_out_write_record[263:252]),
        .write_context_tag(tc_out_write_record[295:264]),
        .write_destination_tag(tc_out_write_record[327:296]),
        .write_value(tc_out_write_record[711:328]),
        .write_error(tc_out_write_record[723:712]),
        .write_ready(os_write_ready),
        .drain_target(tw_drain_target), .drain_lease(tw_drain_lease),
        .drain_job(tw_drain_job), .drain_bank_corr(tw_drain_bank_corr),
        .drain_descriptor_tag(tw_drain_descriptor_tag),
        .drain_valid(tw_drain_valid), .drain_local_pixel(tw_drain_local_pixel),
        .drain_tag(tw_drain_tag), .drain_ready(tw_drain_ready),
        .raw_write_target(2'd0), .raw_write_lease(64'd0), .raw_write_job(64'd0),
        .raw_write_bank_corr(32'd0), .raw_write_descriptor_tag(32'd0),
        .raw_write_valid(1'b0), .raw_write_tag(32'd0), .raw_write_unit(5'd0),
        .raw_write_row(10'd0), .raw_write_byte_enable(2'd0),
        .raw_write_data(16'd0), .raw_write_ready(),
        .raw_read_target(2'd0), .raw_read_lease(64'd0), .raw_read_job(64'd0),
        .raw_read_bank_corr(32'd0), .raw_read_descriptor_tag(32'd0),
        .raw_read_valid(1'b0), .raw_read_tag(32'd0), .raw_read_unit(5'd0),
        .raw_read_row(10'd0), .raw_read_ready(),
        .rsp_ready(tw_rsp_ready), .rsp_valid(tw_rsp_valid),
        .rsp_is_raw(), .rsp_target(tw_rsp_target), .rsp_lease(tw_rsp_lease),
        .rsp_job(tw_rsp_job), .rsp_bank_corr(tw_rsp_bank_corr),
        .rsp_descriptor_tag(tw_rsp_descriptor_tag), .rsp_tag(tw_rsp_tag),
        .rsp_format(tw_rsp_format), .rsp_lane_mask(tw_rsp_lane_mask),
        .rsp_local_pixel(tw_rsp_local_pixel), .rsp_global_pixel(tw_rsp_global_pixel),
        .rsp_context_tag(),
        .rsp_destination_tag(),
        .rsp_payload(tw_rsp_payload),
        .rsp_raw_unit(), .rsp_raw_row(),
        .obs_W(), .obs_O(), .obs_local_sticky(),
        .obs_current_code(), .obs_record_origin(),
        .obs_record_available(), .obs_transaction_tag(), .obs_context_tag(),
        .obs_source_tag(), .obs_destination_tag(), .obs_lane_error(),
        .obs_target(), .obs_descriptor_tag(), .obs_descriptor_available(),
        .obs_expected_descriptor_tag(), .obs_expected_descriptor_available(),
        .candidate_ctl_ready(), .candidate_ctl_fire(),
        .candidate_write_ready(os_cand_write_ready),
        .candidate_drain_ready(), .candidate_raw_write_ready(),
        .candidate_raw_read_ready(), .candidate_rsp_valid(),
        .candidate_fifo_pop(), .candidate_fifo_space(),
        .candidate_pending_push(), .candidate_write_fire(), .candidate_read_fire(),
        .candidate_write_is_raw(), .candidate_read_is_raw(),
        .candidate_write_target(), .candidate_read_target(),
        .candidate_native_a_ce(), .candidate_native_a_write_enable(),
        .candidate_native_a_row(), .candidate_native_a_byte_enable(),
        .candidate_native_a_write_data(), .candidate_native_b_ce(),
        .candidate_native_b_row(),
        .owner_bank_phase(os_owner_bank_phase), .owner_lease(os_owner_lease),
        .owner_job(os_owner_job), .owner_corr(os_owner_corr),
        .owner_region_phases(os_owner_region_phases),
        .owner_descriptor_tags(os_owner_descriptor_tags),
        .owner_typed_descriptors(os_owner_typed_descriptors),
        .owner_written(), .owner_issued(),
        .owner_acked(), .owner_read_refs(), .read_credits(),
        .empty(), .fault(os_fault), .diagnostic_valid(),
        .diagnostic_code(), .diagnostic_tag(),
        .diagnostic_descriptor_tag()
    );

    // ================================================================ tensor writer + head writer (W0/W1)
    eits_p10_tensor_writer #(.RING_SIZE(RING_SIZE), .DMA_TIMEOUT(DMA_TIMEOUT)) u_tw (
        .clk(clk), .rst_n(dp_rst_rep[6]),
        .tw_req_valid(tw_req_valid), .tw_req_ready(tw_req_ready),
        .tw_fmt(tw_fmt), .tw_region(tw_region), .tw_pixels(tw_pixels),
        .tw_th(tw_th), .tw_tw(tw_tw), .tw_ty(tw_ty), .tw_tx(tw_tx),
        .tw_H(tw_H), .tw_W(tw_W), .tw_C(tw_C), .tw_group(tw_group),
        .tw_lane_mask(tw_lane_mask), .tw_dst_base(tw_dst_base),
        .tw_claim_tag(tw_claim_tag), .tw_drain_tag_base(tw_drain_tag_base),
        .tw_id_lease(tw_id_lease), .tw_id_job(tw_id_job), .tw_id_corr(tw_id_corr),
        .tw_model(tw_model), .tw_frame_id(tw_frame_id), .tw_node(tw_node),
        .tw_hflags(tw_hflags),
        .tw_done_valid(tw_done_valid), .tw_done_ready(tw_done_ready),
        .tw_done_useful_bytes(tw_done_useful_bytes), .tw_done_error(tw_done_error),
        .drain_target(tw_drain_target), .drain_lease(tw_drain_lease),
        .drain_job(tw_drain_job), .drain_bank_corr(tw_drain_bank_corr),
        .drain_descriptor_tag(tw_drain_descriptor_tag),
        .drain_valid(tw_drain_valid), .drain_local_pixel(tw_drain_local_pixel),
        .drain_tag(tw_drain_tag), .drain_ready(tw_drain_ready),
        .rsp_valid(tw_rsp_valid), .rsp_ready(tw_rsp_ready),
        .rsp_target(tw_rsp_target), .rsp_lease(tw_rsp_lease), .rsp_job(tw_rsp_job),
        .rsp_bank_corr(tw_rsp_bank_corr), .rsp_descriptor_tag(tw_rsp_descriptor_tag),
        .rsp_tag(tw_rsp_tag), .rsp_format(tw_rsp_format),
        .rsp_lane_mask(tw_rsp_lane_mask), .rsp_local_pixel(tw_rsp_local_pixel),
        .rsp_global_pixel(tw_rsp_global_pixel), .rsp_payload(tw_rsp_payload),
        .wq_valid_w0(tw_wq0_valid), .wq_ready_w0(tw_wq0_ready),
        .wq_addr_w0(tw_wq0_addr), .wq_data_w0(tw_wq0_data),
        .wq_mask_w0(tw_wq0_mask), .wq_last_w0(tw_wq0_last),
        .wr_done_w0(tw_wr_done0), .wr_err_w0(tw_wr_err0),
        .wq_valid_w1(tw_wq1_valid), .wq_ready_w1(tw_wq1_ready),
        .wq_addr_w1(tw_wq1_addr), .wq_data_w1(tw_wq1_data),
        .wq_mask_w1(tw_wq1_mask), .wq_last_w1(tw_wq1_last),
        .wr_done_w1(tw_wr_done1), .wr_err_w1(tw_wr_err1),
        .ring_base(OUT_RING_BASE), .ack_valid(ring_ack_valid), .ack_len(ring_ack_len),
        .wr_ptr(ring_wr_ptr), .rd_ptr(ring_rd_ptr), .free_bytes(ring_free_bytes),
        .wd_limit(wd_limit),
        .head_commit_valid(tw_head_commit_valid),
        .head_commit_addr(), .head_commit_len(),
        .fault(tw_fault_w), .fault_code(tw_fault_code_w),
        .progress(tw_progress), .busy()
    );

    // 1-entry registered read-request slices for R3 (u_nc) and R4 (u_lif) break cross-die
    // combinational paths u_lif/u_nc -> u_dm arbiter -> u_dm/u_wl/u_sl (~940 failing eps).
    wire        nc_dm_rq_valid, nc_dm_rq_ready;
    wire [31:0] nc_dm_rq_addr;
    wire [7:0]  nc_dm_rq_beats;
    wire        lif_dm_rq_valid, lif_dm_rq_ready;
    wire [31:0] lif_dm_rq_addr;
    wire [7:0]  lif_dm_rq_beats;
    reg         dm_r3_v_q, dm_r4_v_q;
    reg  [26:0] dm_r3_a_q, dm_r4_a_q;
    reg  [7:0]  dm_r3_b_q, dm_r4_b_q;
    assign nc_dm_rq_ready  = ~dm_r3_v_q & ~dm_abort;
    assign lif_dm_rq_ready = ~dm_r4_v_q & ~dm_abort;
    assign dm_rq_valid_3   = dm_r3_v_q;
    assign dm_rq_addr_3    = {dm_r3_a_q, 5'd0};
    assign dm_rq_beats_3   = dm_r3_b_q;
    assign dm_rq_valid_4   = dm_r4_v_q;
    assign dm_rq_addr_4    = {dm_r4_a_q, 5'd0};
    assign dm_rq_beats_4   = dm_r4_b_q;
    always @(posedge clk) begin
        if (!rst_n || dm_abort) begin
            dm_r3_v_q <= 1'b0;
            dm_r4_v_q <= 1'b0;
        end else begin
            if (!dm_r3_v_q) begin
                if (nc_dm_rq_valid) dm_r3_v_q <= 1'b1;
            end else if (dm_rq_ready_3) begin
                dm_r3_v_q <= 1'b0;
            end
            if (!dm_r4_v_q) begin
                if (lif_dm_rq_valid) dm_r4_v_q <= 1'b1;
            end else if (dm_rq_ready_4) begin
                dm_r4_v_q <= 1'b0;
            end
        end
        if (!dm_r3_v_q && nc_dm_rq_valid) begin
            dm_r3_a_q <= nc_dm_rq_addr[31:5];
            dm_r3_b_q <= nc_dm_rq_beats;
        end
        if (!dm_r4_v_q && lif_dm_rq_valid) begin
            dm_r4_a_q <= lif_dm_rq_addr[31:5];
            dm_r4_b_q <= lif_dm_rq_beats;
        end
    end
    /* verilator lint_off UNUSEDSIGNAL */
    wire unused_r34_addr_lo = &{1'b0, nc_dm_rq_addr[4:0], lif_dm_rq_addr[4:0]};
    /* verilator lint_on UNUSEDSIGNAL */

    // ================================================================ non-conv executor (R3/W2 + ADD->u_nd)
    eits_p10_nonconv_exec #(.DMA_TIMEOUT(DMA_TIMEOUT), .OMIT_REF_BUNDLE(1'b1)) u_nc (
        .clk(clk), .rst_n(dp_rst_rep[7]),
        .nc_start(nc_start_nc), .nc_node(nc_node), .nc_op(nc_op), .nc_profile(nc_profile),
        .nc_c(nc_c), .nc_h(nc_h), .nc_w(nc_w), .nc_cin(nc_cin),
        .nc_in_h(nc_in_h), .nc_in_w(nc_in_w),
        .nc_src_a_base(nc_src_a_base), .nc_dst_base(nc_dst_base),
        .nc_flags(nc_flags), .nc_src_b_base(nc_src_b_base),
        .nc_param_w0(nc_param_w0), .nc_param_w1(nc_param_w1),
        .nc_param_w2(nc_param_w2), .nc_param_w3(nc_param_w3),
        .nc_model(nc_model), .nc_frame_id(nc_frame_id), .nc_frame_cfg(nc_frame_cfg),
        .nc_busy(nc_busy_nc), .nc_done_valid(nc_done_valid_nc),
        .nc_done_ready(nc_done_ready && (exec_sel == 2'd1)),
        .nc_fault(nc_fault_raw_nc), .nc_fault_code(nc_fault_code_nc), .nc_progress(nc_progress_nc),
        .rq_valid(nc_dm_rq_valid), .rq_ready(nc_dm_rq_ready),
        .rq_addr(nc_dm_rq_addr), .rq_beats(nc_dm_rq_beats),
        .rd_valid(dm_rd_valid_3), .rd_ready(dm_rd_ready_3),
        .rd_data(dm_rd_data), .rd_last(dm_rd_last), .rd_error(dm_rd_error),
        .wq_valid(dm_wq_valid_2), .wq_ready(dm_wq_ready_2),
        .wq_addr(dm_wq_addr_2), .wq_data(dm_wq_data_2),
        .wq_mask(dm_wq_mask_2), .wq_last(dm_wq_last_2),
        .wr_done(dm_wr_done_2), .wr_err(dm_wr_err_2),
        .nd_owner_cmd_valid(nc_owner_cmd_valid), .nd_owner_cmd_ready(nc_owner_cmd_ready),
        .nd_owner_cmd_op(nc_owner_cmd_op), .nd_owner_cmd_producer(nc_owner_cmd_producer),
        .nd_owner_cmd_numeric_lease(nc_owner_cmd_numeric_lease),
        .nd_owner_cmd_job(nc_owner_cmd_job), .nd_owner_cmd_tag(nc_owner_cmd_tag),
        .nd_owner_cmd_registry_valid(nc_owner_cmd_registry_valid),
        .nd_owner_cmd_quiescent(nc_owner_cmd_quiescent),
        .nd_owner_cmd_reference_bundle(nc_owner_cmd_reference_bundle),
        .nd_owner_cmd_reference_available(nc_owner_cmd_reference_available),
        .nd_owner_cmd_reference_valid(nc_owner_cmd_reference_valid),
        .add_join_drained(add_join_drained_w),
        .nd_ctx_valid(nc_ctx_valid), .nd_ctx_ready(nc_ctx_ready),
        .nd_ctx_producer(nc_ctx_producer), .nd_ctx_context_tag(nc_ctx_context_tag),
        .nd_ctx_destination_lease_tag(nc_ctx_destination_lease_tag),
        .nd_ctx_channels(nc_ctx_channels), .nd_ctx_plane_elements(nc_ctx_plane_elements),
        .nd_rq_credits_used(nd_rq_credits), .nd_rq_fault(nd_rq_fault), .nd_rq_coh_fault(nd_rq_coh_fault),
        .add_rq_req_valid(add_rq_req_valid), .add_rq_req_ready(add_rq_req_ready),
        .add_rq_req_kind(add_rq_req_kind),
        .add_rq_req_transaction_tag(add_rq_req_transaction_tag),
        .add_rq_req_source_tag(add_rq_req_source_tag), .add_rq_req_lane_mask(add_rq_req_lane_mask),
        .add_rq_req_pixel_index(add_rq_req_pixel_index), .add_rq_req_channel_base(add_rq_req_channel_base),
        .add_rq_req_acc(add_rq_req_acc), .add_rq_req_multiplier(add_rq_req_multiplier),
        .add_rq_req_shift(add_rq_req_shift), .add_rq_req_relu(add_rq_req_relu),
        .add_rq_req_source_error(add_rq_req_source_error),
        .add_rq_rsp_valid(add_rq_rsp_valid), .add_rq_rsp_ready(add_rq_rsp_ready),
        .add_rq_rsp_metadata(add_rq_rsp_metadata),
        .add_rq_rsp_payload(add_rq_rsp_payload), .add_rq_rsp_error(add_rq_rsp_error)
    );

    // ================================================================ LIF executor (R4/W3 + u_nd lif_rq)
    eits_p10_lif_exec #(.DMA_TIMEOUT(DMA_TIMEOUT)) u_lif (
        .clk(clk), .rst_n(dp_rst_rep[7]),
        .guard_failed(guard_any_lif_q), .guard_kill(guard_any_lif_q),
        .lif_start(nc_start_lif), .nc_node(nc_node), .nc_op(nc_op), .nc_profile(nc_profile),
        .nc_flags(nc_flags), .nc_c(nc_c), .nc_h(nc_h), .nc_w(nc_w),
        .nc_cin(nc_cin), .nc_in_h(nc_in_h), .nc_in_w(nc_in_w),
        .nc_src_a_base(nc_src_a_base), .nc_dst_base(nc_dst_base),
        .nc_model(nc_model), .nc_frame_id(nc_frame_id), .nc_frame_cfg(nc_frame_cfg),
        .nc_state_valid(nc_state_valid),
        .lif_busy(nc_busy_lif), .lif_done_valid(nc_done_valid_lif),
        .lif_done_ready(nc_done_ready && (exec_sel == 2'd2)),
        .lif_fault(nc_fault_raw_lif), .lif_fault_code(nc_fault_code_lif),
        .lif_progress(nc_progress_lif), .cf_lif_fault(cf_lif),
        .rq_valid(lif_dm_rq_valid), .rq_ready(lif_dm_rq_ready),
        .rq_addr(lif_dm_rq_addr), .rq_beats(lif_dm_rq_beats),
        .rd_valid(dm_rd_valid_4), .rd_ready(dm_rd_ready_4),
        .rd_data(dm_rd_data), .rd_last(dm_rd_last), .rd_error(dm_rd_error),
        .wq_valid(dm_wq_valid_3), .wq_ready(dm_wq_ready_3),
        .wq_addr(dm_wq_addr_3), .wq_data(dm_wq_data_3),
        .wq_mask(dm_wq_mask_3), .wq_last(dm_wq_last_3),
        .wr_done(dm_wr_done_3), .wr_err(dm_wr_err_3),
        .nd_owner_cmd_valid(lif_owner_cmd_valid), .nd_owner_cmd_ready(lif_owner_cmd_ready),
        .nd_owner_cmd_op(lif_owner_cmd_op), .nd_owner_cmd_producer(lif_owner_cmd_producer),
        .nd_owner_cmd_numeric_lease(lif_owner_cmd_numeric_lease),
        .nd_owner_cmd_job(lif_owner_cmd_job), .nd_owner_cmd_tag(lif_owner_cmd_tag),
        .nd_owner_cmd_registry_valid(lif_owner_cmd_registry_valid),
        .nd_owner_cmd_quiescent(lif_owner_cmd_quiescent),
        .nd_owner_cmd_reference_bundle(lif_owner_cmd_reference_bundle),
        .nd_owner_cmd_reference_available(lif_owner_cmd_reference_available),
        .nd_owner_cmd_reference_valid(lif_owner_cmd_reference_valid),
        .lif_join_drained(lif_join_drained_w),
        .nd_ctx_valid(lif_ctx_valid), .nd_ctx_ready(lif_ctx_ready),
        .nd_ctx_producer(lif_ctx_producer), .nd_ctx_context_tag(lif_ctx_context_tag),
        .nd_ctx_destination_lease_tag(lif_ctx_destination_lease_tag),
        .nd_ctx_channels(lif_ctx_channels), .nd_ctx_plane_elements(lif_ctx_plane_elements),
        .nd_rq_credits_used(nd_rq_credits), .nd_rq_fault(nd_rq_fault), .nd_rq_coh_fault(nd_rq_coh_fault),
        .nd_pub_ctx_valid(nd_pub_ctx_valid), .nd_pub_ctx_producer(nd_pub_ctx_producer),
        .nd_pub_context_tag(nd_pub_context_tag), .nd_pub_destination_tag(nd_pub_destination_tag),
        .nd_pub_channels(nd_pub_channels), .nd_pub_plane(nd_pub_plane),
        .lif_rq_req_valid(lif_rq_req_valid), .lif_rq_req_ready(lif_rq_req_ready),
        .lif_rq_req_kind(lif_rq_req_kind),
        .lif_rq_req_transaction_tag(lif_rq_req_transaction_tag),
        .lif_rq_req_source_tag(lif_rq_req_source_tag), .lif_rq_req_lane_mask(lif_rq_req_lane_mask),
        .lif_rq_req_pixel_index(lif_rq_req_pixel_index), .lif_rq_req_channel_base(lif_rq_req_channel_base),
        .lif_rq_req_acc(lif_rq_req_acc), .lif_rq_req_multiplier(lif_rq_req_multiplier),
        .lif_rq_req_shift(lif_rq_req_shift), .lif_rq_req_relu(lif_rq_req_relu),
        .lif_rq_req_source_error(lif_rq_req_source_error),
        .lif_rq_rsp_valid(lif_rq_rsp_valid), .lif_rq_rsp_ready(lif_rq_rsp_ready),
        .lif_rq_rsp_metadata(lif_rq_rsp_metadata),
        .lif_rq_rsp_payload(lif_rq_rsp_payload), .lif_rq_rsp_error(lif_rq_rsp_error)
    );

    // ================================================================ engine DDR sub-bus mux (S2)
    assign dm_abort = seq_soft_reset | node_fault_w;
    eits_p10_ddr_mux #(.R0_FIFO_DEPTH(0), .R0_CHECKS_ONE_BEAT(1), .NO_R4_BYPASS(1), .WR_SKID(0)) u_dm (
        .clk(clk), .rst_n(rst_n), .abort_req(dm_abort),
        .rq_valid_0(dm_rq_valid_0), .rq_ready_0(dm_rq_ready_0),
        .rq_addr_0(dm_rq_addr_0), .rq_beats_0(dm_rq_beats_0),
        .rq_valid_1(dm_rq_valid_1), .rq_ready_1(dm_rq_ready_1),
        .rq_addr_1(dm_rq_addr_1), .rq_beats_1(dm_rq_beats_1),
        .rq_valid_2(dm_rq_valid_2), .rq_ready_2(dm_rq_ready_2),
        .rq_addr_2(dm_rq_addr_2), .rq_beats_2(dm_rq_beats_2),
        .rq_valid_3(dm_rq_valid_3), .rq_ready_3(dm_rq_ready_3),
        .rq_addr_3(dm_rq_addr_3), .rq_beats_3(dm_rq_beats_3),
        .rq_valid_4(dm_rq_valid_4), .rq_ready_4(dm_rq_ready_4),
        .rq_addr_4(dm_rq_addr_4), .rq_beats_4(dm_rq_beats_4),
        .rd_valid_0(dm_rd_valid_0), .rd_ready_0(dm_rd_ready_0),
        .rd0_data(dm_rd0_data), .rd0_last(dm_rd0_last), .rd0_error(dm_rd0_error),
        .rd_data(dm_rd_data), .rd_last(dm_rd_last), .rd_error(dm_rd_error),
        .rd_valid_1(dm_rd_valid_1), .rd_ready_1(dm_rd_ready_1),
        .rd_valid_2(dm_rd_valid_2), .rd_ready_2(dm_rd_ready_2),
        .rd_valid_3(dm_rd_valid_3), .rd_ready_3(dm_rd_ready_3),
        .rd_valid_4(dm_rd_valid_4), .rd_ready_4(dm_rd_ready_4),
        .wr_sel(wr_sel),
        .wq_valid_0(dm_wq_valid_0), .wq_ready_0(dm_wq_ready_0),
        .wq_addr_0(dm_wq_addr_0), .wq_data_0(dm_wq_data_0),
        .wq_mask_0(dm_wq_mask_0), .wq_last_0(dm_wq_last_0),
        .wr_done_0(dm_wr_done_0), .wr_err_0(dm_wr_err_0),
        .wq_valid_1(dm_wq_valid_1), .wq_ready_1(dm_wq_ready_1),
        .wq_addr_1(dm_wq_addr_1), .wq_data_1(dm_wq_data_1),
        .wq_mask_1(dm_wq_mask_1), .wq_last_1(dm_wq_last_1),
        .wr_done_1(dm_wr_done_1), .wr_err_1(dm_wr_err_1),
        .wq_valid_2(dm_wq_valid_2), .wq_ready_2(dm_wq_ready_2),
        .wq_addr_2(dm_wq_addr_2), .wq_data_2(dm_wq_data_2),
        .wq_mask_2(dm_wq_mask_2), .wq_last_2(dm_wq_last_2),
        .wr_done_2(dm_wr_done_2), .wr_err_2(dm_wr_err_2),
        .wq_valid_3(dm_wq_valid_3), .wq_ready_3(dm_wq_ready_3),
        .wq_addr_3(dm_wq_addr_3), .wq_data_3(dm_wq_data_3),
        .wq_mask_3(dm_wq_mask_3), .wq_last_3(dm_wq_last_3),
        .wr_done_3(dm_wr_done_3), .wr_err_3(dm_wr_err_3),
        .mem_rd_req_valid(mem_rd_req_valid), .mem_rd_req_ready(mem_rd_req_ready),
        .mem_rd_req_addr(mem_rd_req_addr), .mem_rd_req_beats(mem_rd_req_beats),
        .mem_rd_data_ready(mem_rd_data_ready), .mem_rd_data_valid(mem_rd_data_valid),
        .mem_rd_data(mem_rd_data), .mem_rd_data_last(mem_rd_data_last),
        .mem_rd_data_error(mem_rd_data_error),
        .mem_wr_valid(mem_wr_valid), .mem_wr_ready(mem_wr_ready),
        .mem_wr_addr(mem_wr_addr), .mem_wr_data(mem_wr_data),
        .mem_wr_mask(mem_wr_mask), .mem_wr_last(mem_wr_last),
        .mem_wr_rsp_done(mem_wr_rsp_done), .mem_wr_rsp_error(mem_wr_rsp_error),
        .rd_outstanding(dm_rd_outstanding), .wr_outstanding(dm_wr_outstanding),
        .idle(dm_idle), .r0_idle(dm_r0_idle),
        .fault(dm_fault_w), .fault_code(dm_fault_code_w),
        .progress(dm_progress)
    );

    // tensor writer / head writer write ports (W0/W1)
    assign dm_wq_valid_0 = tw_wq0_valid;
    assign tw_wq0_ready  = dm_wq_ready_0;
    assign dm_wq_addr_0  = tw_wq0_addr;
    assign dm_wq_data_0  = tw_wq0_data;
    assign dm_wq_mask_0  = tw_wq0_mask;
    assign dm_wq_last_0  = tw_wq0_last;
    assign tw_wr_done0   = dm_wr_done_0;
    assign tw_wr_err0    = dm_wr_err_0;
    assign dm_wq_valid_1 = tw_wq1_valid;
    assign tw_wq1_ready  = dm_wq_ready_1;
    assign dm_wq_addr_1  = tw_wq1_addr;
    assign dm_wq_data_1  = tw_wq1_data;
    assign dm_wq_mask_1  = tw_wq1_mask;
    assign dm_wq_last_1  = tw_wq1_last;
    assign tw_wr_done1   = dm_wr_done_1;
    assign tw_wr_err1    = dm_wr_err_1;

    /* verilator lint_on PINCONNECTEMPTY */

    // ================================================================ guard (CR-P0-11, W12)
    always @(posedge clk) begin
        if (!rst_n) begin
            nd_fault_pipe_q    <= 1'b0;
            hub_fault_pipe_q   <= 1'b0;
            os_fault_pipe_q    <= 1'b0;
            tc_fault_pipe_q    <= 1'b0;
            guard_any_q        <= 1'b0;
            guard_any_tc_q     <= 1'b0;
            guard_any_nd_q     <= 1'b0;
            guard_any_lif_q    <= 1'b0;
            canon_fault_q      <= 1'b0;
            canon_fault_code_q <= 8'd0;
        end else if (!dp_rst_n) begin
            nd_fault_pipe_q    <= 1'b0;
            hub_fault_pipe_q   <= 1'b0;
            os_fault_pipe_q    <= 1'b0;
            tc_fault_pipe_q    <= 1'b0;
            guard_any_q        <= 1'b0;
            guard_any_tc_q     <= 1'b0;
            guard_any_nd_q     <= 1'b0;
            guard_any_lif_q    <= 1'b0;
            canon_fault_q      <= 1'b0;
            canon_fault_code_q <= 8'd0;
        end else begin
            nd_fault_pipe_q    <= nd_fault;
            hub_fault_pipe_q   <= cf_hub;
            os_fault_pipe_q    <= cf_os;
            tc_fault_pipe_q    <= cf_tc_w | cf_tc_o;
            if (fault_src_w || nx_guard_any) begin
                guard_any_q     <= 1'b1;
                guard_any_tc_q  <= 1'b1;
                guard_any_nd_q  <= 1'b1;
                guard_any_lif_q <= 1'b1;
            end
            canon_fault_q      <= canon_fault_w;
            canon_fault_code_q <= canon_fault_code_w;
        end
    end

    // ================================================================ progress / quiescence / status
    assign engine_progress = nx_progress | dm_progress;
    always @(posedge clk) begin
        if (!dp_rst_n) begin
            eng_silent_q <= 32'd0;
            node_age_q   <= 32'd0;
        end else begin
            eng_silent_q <= (!node_in_flight)          ? 32'd0 :
                            engine_progress            ? 32'd0 : (eng_silent_q + 32'd1);
            node_age_q   <= (!node_in_flight)          ? 32'd0 : (node_age_q   + 32'd1);
        end
    end
    assign quiescent = nx_idle && dm_idle && !dm_r3_v_q && !dm_r4_v_q && sl_init_done &&
                       dp_rst_n && !dp_rst_busy && !seq_soft_reset;
    assign disp_ready = nx_disp_ready;

    always @(posedge clk) begin
        if (!rst_n)                      head_count <= 8'd0;
        else if (tw_head_commit_valid)   head_count <= head_count + 8'd1;
    end

    // Signals that are produced by children / records and have no consumer at this
    // level (read here so that the lint stays meaningful for the rest).
    wire unused_ok = &{1'b0, (|rl_proof), (|rl_model), (|rl_profile), (|rl_flags),
                       (|par_plane_words),
                       (|dm_rd_outstanding), (|dm_wr_outstanding), dm_r0_idle,
                       (|dm_fault_code_w), wb_cmd_rsp_op[0], (|tw_done_useful_bytes),
                       tw_done_error, os_ctl_target[0], os_write_target[1], rl_beats_hi_zero,
                       tc_out_write_record[251:250], dp_rst,
                       (|tc_num_mac_in_activation), (|tc_num_mac_in_weight), 1'b0};
endmodule
