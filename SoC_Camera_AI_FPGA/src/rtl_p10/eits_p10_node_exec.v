// eits_p10_node_exec - Phase 12 node executor (RTL Plan P12-05, Verification Plan VM-16, contract S3.3 / S4).
//
// Replaces the node FSM of the engine skeleton.  For every CONV / SPIKE / HEAD node it runs the T x G commands of
// the node (tile raster outer, group inner), patches the node template of the record loader into the 3,312-bit
// command of every (tile, group), drives the weight loader, the source loader, the output-store control port and
// the tensor writer, and reports node_done only after every acknowledge.  ADD / UP2X / MEAN / LIF nodes are
// handed to the non-conv executors (S1.7); node_exec keeps dispatch, record handling, page table, perf counter,
// fault collection and node_done for them.
//
// ---------------------------------------------------------------------------------------------------------------
// DISPATCH (S1.4, S4.1).  The descriptor is latched in the first cycle of disp_valid while idle.  disp_ready is a
// registered LEVEL, high from the next cycle until disp_valid has fallen (the sequencer gates disp_ready with
// !layer_mismatch; a pulse would be lost).  wload_done is a registered echo of wload_req (one cycle later); the
// weight load itself is started by node_exec after dispatch.  node_done is a one-cycle pulse raised only after
// disp_valid fell, together with output_retired (level, cleared at the next dispatch) and perf_valid
// (perf_cycles = cycles from the dispatch latch to node_done, the live counter in the perf_valid cycle).
// Dispatch checks (0x02, ~9 cycles after the latch, they gate every request): K / G / T derived from the
// descriptor and parameter words (S5.1) == disp_k / disp_g / disp_tile_count, rows = G*K <= 512 and == param
// word 2 rows, STEM tiles 8x16, OCR tw in {8,16}, strides in {1,2}, profile <= 3 for conv-like ops, C/H/W limits.
//
// RECORD (W17, S4.1).  The record of node n+1 is requested right after the record of node n was consumed (the
// first node of a job at job_start); at most one request is outstanding.  rl_req_layer is tied to 0: the layer of
// a prefetched node is not known before its dispatch (the loader only carries it along), the META layer is
// checked against disp_layer at capture.  A bundle is accepted (rl_bundle_ready)
// only for the node being dispatched: conv-like nodes copy the 3,312-bit command into the template register
// (once the dispatch checks passed, so a malformed descriptor is a 0x02 shape fault and not a record mismatch),
// LIF keeps the frame section, ADD / UP2X / MEAN discard it; a bundle for the NEXT node waits in the loader until
// its dispatch.  A mismatching or missing pending request is not a fault: a stale bundle is dropped and the
// record of the dispatched node is requested (fallback).  Checks at capture (0x09): record node id == requested
// node, META layer == disp_layer, template C/H/W == descriptor, conv_kind == profile, format == (op == HEAD),
// k_blocks == K, weight_rows == param word 2 rows, META op == disp_op.
//
// COMMAND (S5.6).  Command c = (tile c div G, group c mod G); OCR tiles are 1 x 16 (one 1 x 8 edge tile), the
// other kinds th <= 8, tw <= 16, ty / tx are output-plane pixel coordinates.  Patched fields:
// weight_row_base [1723:1714] = g*K, lane_mask [2459:2448], pixels [2445:2437], tile_w [2420:2405], tile_h
// [2404:2389], tile_x [2388:2373], tile_y [2372:2357], channel_base [2324:2309] = 12g, drain_tag_base
// [2555:2524] = template + (region << 8), ocr_edge8 [1897] (OCR only), source_pool [1763] = unit mod 2,
// source_generation [1827:1764] = {31'd0, load_seq, 1'b1} (one value per load unit, load_seq counts loads since
// the datapath reset), output_claim [2188:2157] = template + region, weight lease / corr_a / corr_b
// [1639:1576] / [1671:1640] / [1703:1672] = node identity (W15), numeric bias / mult / shift / relu
// [3311:2556] = template for g == 0 and the PARAM_FETCH record for g > 0 (bias / M / SH forced to 0 outside the
// lane mask, relu = flags.RELU & lane & format 0).  Everything else is the template.  par_plane_words (not in
// contract S3.3: eits_p10_conv_parent reads proof_record[1709:1698] at the latch edge) is plane_words = th *
// words_row of the patched DENSE tile (0 for the other kinds, the parent has no plan for them); the top maps it
// to proof_record[1709:1698] and ties the rest of the proof to 0.
//
// SCHEDULE (S4.1).  Concurrent engines: REC (record), WS (weight LOAD_ARM / PARAM_FETCH / RELEASE), L (cursor L:
// one source-loader job per load unit, <= 2 in flight; pool free pulses: the initial 2'b11 of a node is given once
// sl_init_done is high, the init sweep of the loader after a datapath reset, then one per completed unit), X
// (cursor X: setup pulse, wait release_ready, release pulse; one command at a time), R (cursor C claims, cursor R
// retire: BANK_BIND and the two first CLAIMs once the template is captured, then per command SEAL -> tensor writer
// -> RETIRE -> RELEASE -> CLAIM(c+2), finally BANK_RELEASE; one store control op in flight).  X starts a command
// when its unit is loaded, its region is claimed (FILL), the weights are in COMPUTE, the group parameters are
// present and the parent is idle.  Store ops wait for the legal region / bank phase seen on os_owner_*.
//
// FAULTS (S3.3).  First fault wins then holds: canon_fault / record loader (0x07 for the DMA error and timeout
// kinds, else 0x09) / parent (0x09) / record capture checks (0x09) / weight loader / source loader / tensor
// writer / non-conv (their code) / dispatch checks (0x02) / internal illegal state (0x0B: unexpected store reply
// or load completion, a done error without a fault).  node_fault is a registered level, every request valid is
// dropped within two cycles and nothing new is issued; recovery is the datapath reset only (dp_rst_n on rst_n).
// A node that faults never raises output_retired; nx_idle ignores a fault latched while idle so that the sequencer
// reaches S_DISPATCH and reports the real cause.
//
// Reset: rst_n is dp_rst_n.  Only control state is reset; the template, frame, page table and the cursor data
// registers are never reset.  engine_progress is a registered pulse for every real handshake of this block and
// of the progress inputs of its children (the top ORs in the DDR beat events of the record loader).
// nc_state_valid: the LIF state of job_model is warm once an LIF node of that model completed since the reset.
//
// Parameters: HEAP_BASE (tensor heap, page = 4 KiB), WSTAGE_BASE (weight stage, PARAM_FETCH addresses).

`default_nettype none

module eits_p10_node_exec #(
    parameter [31:0] HEAP_BASE       = 32'h1000_0000,
    parameter [31:0] WSTAGE_BASE     = 32'h1020_0000,
    parameter        ENABLE_PREFETCH = 1'b1,
    parameter        PRIVATE_INPUTS = 0
) (
    input  wire         clk,
    input  wire         rst_n,                 // dp_rst_n

    // ---- A. sequencer: dispatch (level handshake), job context, completion
    input  wire         disp_valid,
    output wire         disp_ready,
    input  wire [7:0]   disp_node,
    input  wire [7:0]   disp_layer,
    input  wire [3:0]   disp_op,
    input  wire [3:0]   disp_profile,
    input  wire [7:0]   disp_flags,
    input  wire [7:0]   disp_c,
    input  wire [9:0]   disp_h,
    input  wire [9:0]   disp_w,
    input  wire [6:0]   disp_k,
    input  wire [4:0]   disp_g,
    input  wire [9:0]   disp_tile_count,
    input  wire [31:0]  disp_param_w0,
    input  wire [31:0]  disp_param_w1,
    input  wire [31:0]  disp_param_w2,
    input  wire [31:0]  disp_param_w3,
    input  wire [7:0]   disp_dep_a,
    input  wire [7:0]   disp_dep_b,
    input  wire [7:0]   disp_next,
    input  wire [1:0]   job_model,
    input  wire [15:0]  job_frame_id,
    input  wire [7:0]   job_start_node,
    input  wire [11:0]  job_wrow_base,
    input  wire [19:0]  job_wparam_base,
    input  wire         job_start,
    input  wire [1:0]   private_source_slot,
    input  wire         wload_req,
    output wire         wload_done,
    output wire         node_done,
    output wire         output_retired,
    output wire         node_fault,
    output wire [7:0]   node_fault_code,
    output wire         engine_progress,
    output wire         perf_valid,
    output wire [7:0]   perf_node,
    output wire [31:0]  perf_cycles,
    output wire         nx_idle,               // node_exec idle (engine_quiescent term)
    output wire         nx_guard_any,          // registered OR of every fault (guard_failed / guard_kill)

    // ---- B. record loader (prefetch requests, at most one outstanding)
    output wire         rl_req_valid,
    input  wire         rl_req_ready,
    output wire [7:0]   rl_req_node,
    output wire [7:0]   rl_req_layer,
    input  wire         rl_bundle_valid,
    output wire         rl_bundle_ready,
    input  wire [3311:0] rl_cmd,
    input  wire [334:0] rl_desc,
    input  wire [7:0]   rl_node,
    input  wire [7:0]   rl_meta_layer,
    input  wire [7:0]   rl_op,
    input  wire [839:0] rl_frame,
    input  wire         rl_fault,
    input  wire [3:0]   rl_error_kind,

    // ---- C. reduced parent (W14)
    output wire         par_setup_valid,
    output wire [3311:0] par_setup_command,
    output wire         par_proof_valid,
    output wire [11:0]  par_plane_words,
    input  wire         par_setup_ready,
    output wire         par_release_valid,
    input  wire         par_release_ready,
    input  wire         par_fault,

    // ---- D. weight loader job port (S3.1)
    output wire         wl_req_valid,
    input  wire         wl_req_ready,
    output wire [1:0]   wl_req_op,
    output wire [11:0]  wl_req_row0,
    output wire [9:0]   wl_req_rows,
    output wire [31:0]  wl_req_owner,
    output wire [31:0]  wl_req_layer,
    output wire [31:0]  wl_req_paddr,
    input  wire         wl_done_valid,
    output wire         wl_done_ready,
    input  wire         wl_done_error,
    input  wire [743:0] wl_pf_data,
    input  wire         wl_fault,
    input  wire [7:0]   wl_fault_code,
    input  wire         wl_progress,

    // ---- E. source loader job port (S3.2)
    output wire         sl_req_valid,
    input  wire         sl_req_ready,
    output wire [2:0]   sl_layout,
    output wire         sl_pool,
    output wire [63:0]  sl_gen,
    output wire [31:0]  sl_src_base,
    output wire [9:0]   sl_in_h,
    output wire [9:0]   sl_in_w,
    output wire [7:0]   sl_cbase,
    output wire [7:0]   sl_nchan,
    output wire [5:0]   sl_hp,
    output wire [5:0]   sl_wp,
    output wire [15:0]  sl_oy,
    output wire [15:0]  sl_ox,
    input  wire         sl_done_valid,
    output wire         sl_done_ready,
    output wire [1:0]   sl_pool_free_pulse,
    input  wire         sl_init_done,
    input  wire         sl_fault,
    input  wire [7:0]   sl_fault_code,
    input  wire         sl_progress,

    // ---- F. output store control (W12, W16)
    output wire         os_ctl_valid,
    input  wire         os_ctl_ready,
    output wire [2:0]   os_ctl_op,
    output wire [1:0]   os_ctl_target,
    output wire [334:0] os_ctl_descriptor,
    output wire [31:0]  os_ctl_descriptor_tag,
    output wire         os_ctl_backend_done,
    output wire [31:0]  os_ctl_backend_useful_bytes,
    input  wire         os_ctl_rsp_valid,
    output wire         os_ctl_rsp_ready,
    input  wire [2:0]   os_ctl_rsp_op,
    input  wire [15:0]  os_owner_region_phases,
    input  wire [1:0]   os_owner_bank_phase,
    output wire [63:0]  os_id_lease,
    output wire [63:0]  os_id_job,
    output wire [31:0]  os_id_corr,
    output wire [1:0]   os_write_target,

    // ---- G. tensor writer job port (S3.4)
    output wire         tw_req_valid,
    input  wire         tw_req_ready,
    output wire         tw_fmt,
    output wire         tw_region,
    output wire [8:0]   tw_pixels,
    output wire [3:0]   tw_th,
    output wire [4:0]   tw_tw,
    output wire [15:0]  tw_ty,
    output wire [15:0]  tw_tx,
    output wire [15:0]  tw_H,
    output wire [15:0]  tw_W,
    output wire [7:0]   tw_C,
    output wire [3:0]   tw_group,
    output wire [11:0]  tw_lane_mask,
    output wire [31:0]  tw_dst_base,
    output wire [31:0]  tw_claim_tag,
    output wire [31:0]  tw_drain_tag_base,
    output wire [63:0]  tw_id_lease,
    output wire [63:0]  tw_id_job,
    output wire [31:0]  tw_id_corr,
    output wire [1:0]   tw_model,
    output wire [15:0]  tw_frame_id,
    output wire [7:0]   tw_node,
    output wire [7:0]   tw_hflags,
    input  wire         tw_done_valid,
    output wire         tw_done_ready,
    input  wire [31:0]  tw_done_useful_bytes,
    input  wire         tw_done_error,
    input  wire         tw_fault,
    input  wire [7:0]   tw_fault_code,
    input  wire         tw_progress,

    // ---- H. non-conv hand-off (S1.7)
    output wire [1:0]   exec_sel,              // 0 CONV, 1 NONCONV (ADD/UP2X/MEAN), 2 LIF
    output wire [7:0]   exec_sel_rep,          // replicated exec_sel_q FFs (4 x 2b)
    output wire [1:0]   wr_sel,                // DDR write mux: 0 W0 tensor writer, 1 W1 head writer, 2 W2 non-conv, 3 W3 LIF
    output wire         nc_start,
    output wire [7:0]   nc_node,
    output wire [3:0]   nc_op,
    output wire [3:0]   nc_profile,
    output wire [7:0]   nc_flags,
    output wire [7:0]   nc_c,
    output wire [9:0]   nc_h,
    output wire [9:0]   nc_w,
    output wire [7:0]   nc_cin,
    output wire [9:0]   nc_in_h,
    output wire [9:0]   nc_in_w,
    output wire [31:0]  nc_src_a_base,
    output wire [31:0]  nc_src_b_base,
    output wire [31:0]  nc_dst_base,
    output wire [31:0]  nc_param_w0,
    output wire [31:0]  nc_param_w1,
    output wire [31:0]  nc_param_w2,
    output wire [31:0]  nc_param_w3,
    output wire [1:0]   nc_model,
    output wire [15:0]  nc_frame_id,
    output wire [839:0] nc_frame_cfg,
    output wire         nc_state_valid,        // LIF state of this model is warm (a previous frame completed)
    input  wire         nc_busy,
    input  wire         nc_done_valid,
    output wire         nc_done_ready,
    input  wire         nc_fault,
    input  wire [7:0]   nc_fault_code,
    input  wire         nc_progress,

    // ---- I. outputs for the top (dynamic records W3, W11) and canonical fault summary
    output wire [63:0]  nx_weight_lease,
    output wire         nx_ref_valid,
    output wire [6:0]   nx_ref_avail,
    output wire [511:0] nx_ref_bundle,
    input  wire         canon_fault,
    input  wire [7:0]   canon_fault_code
);

    // ============================================================================================ constants
    // descriptor ops: 0 CONV, 1 ADD, 2 LIF, 3 MEAN, 4 UP2X, 5 SPIKE (DENSE_S1), 6 HEAD
    localparam [3:0] OP_CONV = 4'd0, OP_ADD = 4'd1, OP_LIF = 4'd2, OP_SPIKE = 4'd5, OP_HEAD = 4'd6;
    localparam [1:0] K_DENSE = 2'd0, K_DW = 2'd1, K_STEM = 2'd2, K_OCR = 2'd3;
    localparam [2:0] SO_BIND = 3'd0, SO_CLAIM = 3'd1, SO_SEAL = 3'd2, SO_RETIRE = 3'd3, SO_RELEASE = 3'd4,
                     SO_BANKREL = 3'd7;
    localparam [1:0] WO_LOAD = 2'd0, WO_REL = 2'd1, WO_PARAM = 2'd2;
    localparam [3:0] RP_FREE = 4'd0, RP_FULL = 4'd3, RP_WAIT_DDR = 4'd6, RP_RETIRED = 4'd7;
    localparam [1:0] BK_UNBOUND = 2'd0, BK_ACTIVE = 2'd2;
    localparam [1:0] ES_CONV = 2'd0, ES_NONCONV = 2'd1, ES_LIF = 2'd2;
    localparam [7:0] RL_E_DMA = 8'd2, RL_E_TIMEOUT = 8'd6, RL_E_PROTO = 8'd7;   // record loader error kinds that are DMA problems

    // ============================================================================================ node context
    reg         act_q;           // a node is in flight (latched, not yet completed)
    (* syn_preserve = 1 *) reg act_b_q;
    reg         node_done_q;     // one-cycle node_done pulse
    reg         retired_q;       // output_retired level
    reg         perf_valid_q;
    reg  [31:0] perf_cnt_q;          // cycles since the dispatch latch (counts while the node is active)
    reg         ack_q;           // disp_ready level
    reg         d1_q;            // one cycle after the latch (node registers valid)
    reg  [7:0]  node_q, layer_q, flags_q, c_q, dep_a_q, dep_b_q, next_q;
    reg  [3:0]  op_q, prof_q;
    reg  [9:0]  h_q, w_q, dtc_q;
    reg  [6:0]  dk_q;
    reg  [4:0]  dg_q;
    reg  [31:0] pw0_q, pw1_q, pw2_q, pw3_q;

    wire        fault_q_w;                                  // fault latched (declared below)
    wire        ev_latch   = disp_valid && !act_q   && !fault_q_w;
    (* syn_keep = 1 *) wire ev_latch_b = disp_valid && !act_b_q && !fault_q_w;

    always @(posedge clk) begin
        if (ev_latch) begin
            node_q  <= disp_node;   layer_q <= disp_layer;  op_q    <= disp_op;    prof_q  <= disp_profile;
            flags_q <= disp_flags;  c_q     <= disp_c;      h_q     <= disp_h;     w_q     <= disp_w;
            dk_q    <= disp_k;      dg_q    <= disp_g;      dtc_q   <= disp_tile_count;
            dep_a_q <= disp_dep_a;  dep_b_q <= disp_dep_b;  next_q  <= disp_next;
        end
        if (ev_latch_b) begin
            pw0_q   <= disp_param_w0; pw1_q <= disp_param_w1; pw2_q <= disp_param_w2; pw3_q <= disp_param_w3;
        end
    end

    wire conv_like = (op_q == OP_CONV) || (op_q == OP_SPIKE) || (op_q == OP_HEAD);
    wire is_head   = (op_q == OP_HEAD);
    wire is_lif    = (op_q == OP_LIF);
    wire [1:0] kind = prof_q[1:0];
    wire [7:0] cin    = pw0_q[7:0];
    wire [3:0] strd_h = pw0_q[11:8];
    wire [3:0] strd_w = pw0_q[15:12];
    wire [7:0] pad_t  = pw0_q[23:16];
    wire [7:0] pad_l  = pw0_q[31:24];
    wire [9:0] in_h   = pw1_q[9:0];
    wire [9:0] in_w   = pw1_q[19:10];
    wire [3:0] kh_q   = pw1_q[23:20];
    wire [3:0] kw_q   = pw1_q[27:24];
    wire [9:0] wbase  = pw2_q[9:0];
    wire [9:0] wrows  = pw2_q[19:10];
    wire [11:0] pbase = pw2_q[31:20];
    wire [9:0] dst_page = pw3_q[31:22];

    // ============================================================================================ fault collector
    reg         fault_q;
    reg  [7:0]  fcode_q;
    assign fault_q_w = fault_q;
    wire        chk_fail_p;          // dispatch checks failed (0x02), pulse
    wire        cap_fail_p;          // record capture checks failed (0x09), pulse
    wire        int_fail_p;          // internal illegal state (0x0B), pulse
    reg         f_any;
    reg  [7:0]  f_code;
    wire [7:0]  rl_kind8 = {4'd0, rl_error_kind};
    always @* begin
        f_any  = 1'b0;
        f_code = 8'h0B;
        if (canon_fault)         begin f_any = 1'b1; f_code = (canon_fault_code == 8'd0) ? 8'h09 : canon_fault_code; end
        else if (rl_fault)       begin f_any = 1'b1; f_code = ((rl_kind8 == RL_E_DMA) || (rl_kind8 == RL_E_TIMEOUT) || (rl_kind8 == RL_E_PROTO)) ? 8'h07 : 8'h09; end
        else if (par_fault)      begin f_any = 1'b1; f_code = 8'h09; end
        else if (cap_fail_p)     begin f_any = 1'b1; f_code = 8'h09; end
        else if (wl_fault)       begin f_any = 1'b1; f_code = wl_fault_code; end
        else if (sl_fault)       begin f_any = 1'b1; f_code = sl_fault_code; end
        else if (tw_fault)       begin f_any = 1'b1; f_code = tw_fault_code; end
        else if (nc_fault)       begin f_any = 1'b1; f_code = nc_fault_code; end
        else if (chk_fail_p)     begin f_any = 1'b1; f_code = 8'h02; end
        else if (int_fail_p)     begin f_any = 1'b1; f_code = 8'h0B; end
    end
    always @(posedge clk) begin
        if (!rst_n) begin
            fault_q <= 1'b0;
        end else if (!fault_q && f_any) begin
            fault_q <= 1'b1;
        end
    end
    always @(posedge clk) begin
        if (!rst_n)                 fcode_q <= 8'd0;
        else if (!fault_q && f_any) fcode_q <= (f_code == 8'd0) ? 8'h0B : f_code;
    end
    assign node_fault      = fault_q;
    assign node_fault_code = fcode_q;
    assign nx_guard_any    = fault_q;
    wire ok = !fault_q;

    // ============================================================================================ dispatch
    always @(posedge clk) begin
        if (!rst_n) begin
            act_q   <= 1'b0;
            act_b_q <= 1'b0;
            ack_q   <= 1'b0;
            d1_q    <= 1'b0;
        end else begin
            d1_q <= ev_latch;
            if (ev_latch) begin
                act_q   <= 1'b1;
                act_b_q <= 1'b1;
                ack_q   <= 1'b1;
            end else begin
                if (ack_q && !disp_valid) ack_q <= 1'b0;
                if (node_done_q) begin
                    act_q   <= 1'b0;
                    act_b_q <= 1'b0;
                end
            end
        end
    end
    assign disp_ready = ack_q;

    reg wload_done_q;
    always @(posedge clk) wload_done_q <= rst_n && wload_req;
    assign wload_done = wload_done_q;

    // ============================================================================================ page table
    (* syn_ramstyle = "block_ram" *) reg [9:0] page_of [0:127];
    reg [1:0] pg_st_q;                 // 0 idle, 1 read dep_a, 2 read dep_b, 3 done
    reg       pg_ok_q;
    reg [9:0] spa_q, spb_q;            // source pages of dep_a / dep_b (0xFF -> page 0)
    reg [9:0] pg_rd_q;
    wire       pg_we_w  = rst_n && !ev_latch && d1_q;
    wire [6:0] pg_ra_w  = (pg_st_q == 2'd1) ? dep_b_q[6:0] : dep_a_q[6:0];
    always @(posedge clk) begin
        if (pg_we_w)
            page_of[node_q[6:0]] <= dst_page;
        if (d1_q || (pg_st_q == 2'd1))
            pg_rd_q <= page_of[pg_ra_w];
    end
    always @(posedge clk) begin
        if (!rst_n) begin
            pg_st_q <= 2'd0;
            pg_ok_q <= 1'b0;
        end else begin
            if (ev_latch) begin
                pg_st_q <= 2'd0;
                pg_ok_q <= 1'b0;
            end else if (d1_q) begin
                pg_st_q <= 2'd1;
            end else if (pg_st_q == 2'd1) begin
                spa_q   <= (dep_a_q == 8'hFF) ? 10'd0 : pg_rd_q;
                pg_st_q <= 2'd2;
            end else if (pg_st_q == 2'd2) begin
                spb_q   <= (dep_b_q == 8'hFF) ? 10'd0 : pg_rd_q;
                pg_st_q <= 2'd3;
                pg_ok_q <= 1'b1;
            end
        end
    end
    wire [31:0] src_a_base = HEAP_BASE + {10'd0, spa_q, 12'd0};
    wire [31:0] src_b_base = HEAP_BASE + {10'd0, spb_q, 12'd0};
    wire [31:0] dst_base   = HEAP_BASE + {10'd0, dst_page, 12'd0};

    // ============================================================================================ dispatch checks (0x02)
    function [3:0] g_of_c;
        input [7:0] cc;
        begin
            if      (cc > 8'd120) g_of_c = 4'd11;
            else if (cc > 8'd108) g_of_c = 4'd10;
            else if (cc > 8'd96)  g_of_c = 4'd9;
            else if (cc > 8'd84)  g_of_c = 4'd8;
            else if (cc > 8'd72)  g_of_c = 4'd7;
            else if (cc > 8'd60)  g_of_c = 4'd6;
            else if (cc > 8'd48)  g_of_c = 4'd5;
            else if (cc > 8'd36)  g_of_c = 4'd4;
            else if (cc > 8'd24)  g_of_c = 4'd3;
            else if (cc > 8'd12)  g_of_c = 4'd2;
            else if (cc > 8'd0)   g_of_c = 4'd1;
            else                  g_of_c = 4'd0;
        end
    endfunction

    localparam [2:0] CS_IDLE = 3'd0, CS_CALC = 3'd1, CS_MUL = 3'd2, CS_CMP = 3'd3, CS_DONE = 3'd4;
    reg [2:0]  cs_q;
    reg        chk_ok_q;
    reg        chk_fail_q;
    reg        bad_plan_pre_q;
    reg [10:0] rows_der_q;
    reg [3:0]  g_der_q;
    reg [6:0]  k_der_q;
    reg [6:0]  tx_cnt_q;
    reg [12:0] t_acc_q;
    reg [12:0] t_mul_q;
    reg [2:0]  mul_i_q;

    wire [8:0] k_sum_w   = {1'b0, cin} + 9'd15;
    wire [4:0] k_dense_w = k_sum_w[8:4];
    wire [6:0] k_der_w = (kind == K_DENSE) ? {2'd0, k_dense_w} :
                         (kind == K_DW)    ? 7'd1 :
                         (kind == K_STEM)  ? (flags_q[5] ? 7'd1 : 7'd2) : 7'd40;
    wire [10:0] ty_sum_w = {1'b0, h_q} + 11'd7;
    wire [10:0] tx_sum_w = {1'b0, w_q} + 11'd15;
    wire [7:0] ty_w = (kind == K_OCR) ? h_q[7:0] : ty_sum_w[10:3];
    wire [6:0] tx_w = tx_sum_w[10:4];
    // rows = G * K (shift-add, no DSP inference)
    wire [10:0] rows_der = (g_der_q[0] ? {4'd0, k_der_q}        : 11'd0) +
                           (g_der_q[1] ? {3'd0, k_der_q, 1'd0}  : 11'd0) +
                           (g_der_q[2] ? {2'd0, k_der_q, 2'd0}  : 11'd0) +
                           (g_der_q[3] ? {1'd0, k_der_q, 3'd0}  : 11'd0);
    wire stride_ok = ((strd_h == 4'd1) || (strd_h == 4'd2)) && ((strd_w == 4'd1) || (strd_w == 4'd2));
    wire bad_dims  = (h_q == 10'd0) || (w_q == 10'd0) || (c_q == 8'd0) || (h_q > 10'd960) || (w_q > 10'd960) ||
                     (c_q > 8'd128);
    wire bad_stem  = (kind == K_STEM) && ((h_q[2:0] != 3'd0) || (w_q[3:0] != 4'd0));
    wire bad_ocr   = (kind == K_OCR) && !((h_q == 10'd1) && ((w_q[3:0] == 4'd0) || (w_q[3:0] == 4'd8)));
    wire bad_plan_static = (k_der_q == 7'd0) || (k_der_q != dk_q) || ({1'b0, g_der_q} != dg_q) ||
                           (rows_der_q > 11'd512) || (rows_der_q[9:0] != wrows) ||
                           (prof_q > 4'd3) || !stride_ok || bad_dims || bad_stem || bad_ocr;
    wire bad_plan_cmp = bad_plan_pre_q || (t_acc_q != {3'd0, dtc_q});
    always @(posedge clk) begin
        if (!rst_n) begin
            cs_q       <= CS_IDLE;
            chk_ok_q   <= 1'b0;
            chk_fail_q <= 1'b0;
        end else begin
            chk_fail_q <= 1'b0;
            if (ev_latch) begin
                cs_q     <= CS_IDLE;
                chk_ok_q <= 1'b0;
            end else begin
                case (cs_q)
                    CS_IDLE: if (d1_q) begin
                        if (conv_like) cs_q <= CS_CALC;
                        else begin chk_ok_q <= 1'b1; cs_q <= CS_DONE; end
                    end
                    CS_CALC: begin
                        g_der_q  <= g_of_c(c_q);
                        k_der_q  <= k_der_w;
                        tx_cnt_q <= tx_w;
                        t_acc_q  <= 13'd0;
                        mul_i_q  <= 3'd0;
                        cs_q     <= CS_MUL;
                    end
                    CS_MUL: begin
                        // t = ty * tx, shift-add over the 7 bits of tx
                        if (tx_cnt_q[0]) t_acc_q <= t_acc_q + t_mul_q;
                        if (mul_i_q == 3'd0) rows_der_q     <= rows_der;
                        if (mul_i_q == 3'd6) bad_plan_pre_q <= bad_plan_static;
                        tx_cnt_q <= {1'b0, tx_cnt_q[6:1]};
                        t_mul_q  <= {t_mul_q[11:0], 1'b0};
                        mul_i_q  <= mul_i_q + 3'd1;
                        if (mul_i_q == 3'd6) cs_q <= CS_CMP;
                    end
                    CS_CMP: begin
                        if (bad_plan_cmp) chk_fail_q <= 1'b1;
                        else              chk_ok_q   <= 1'b1;
                        cs_q <= CS_DONE;
                    end
                    default: ;
                endcase
                if (cs_q == CS_CALC) t_mul_q <= {5'd0, ty_w};
            end
        end
    end
    assign chk_fail_p = chk_fail_q;

    // ============================================================================================ template register
    wire [3311:0] tmpl_q;
    wire [839:0]  frame_q;
    reg           tmpl_cap_q;     // captured (one cycle before tmpl_ok_q)
    reg           tmpl_ok_q;      // template and derived tags valid
    reg [31:0]    tag1_q;         // output claim tag of region 1  (= template + 1)
    reg [31:0]    drain1_q;       // drain tag base of region 1    (= template + 256)
    wire [31:0]   tag0_w   = tmpl_q[2188:2157];
    wire [31:0]   drain0_w = tmpl_q[2555:2524];

    // ============================================================================================ record engine
    localparam [1:0] RS_DONE = 2'd0, RS_OWN_PEND = 2'd1, RS_OWN_REQ = 2'd2, RS_STALE = 2'd3;
    reg [1:0]  rs_q;
    reg        rq_busy_q;         // a request is outstanding at the loader (or being offered)
    reg [7:0]  rq_node_q;
    reg        rl_req_valid_q;
    reg        nxt_pend_q;
    reg [7:0]  nxt_node_q;

    wire need_cap  = conv_like || is_lif || (op_q == OP_ADD);
    // the own bundle is taken once the dispatch checks passed (a malformed descriptor is a 0x02 shape fault, not a
    // record mismatch), a stale or orphaned bundle at once
    wire own_gate    = !act_q || !need_cap || chk_ok_q;
    wire bundle_take = ((rs_q == RS_OWN_PEND) && own_gate) || (rs_q == RS_STALE);
    assign rl_bundle_ready = rl_bundle_valid && bundle_take;
    wire bundle_ev   = rl_bundle_valid && bundle_take;
    wire cap_ev      = bundle_ev && (rs_q == RS_OWN_PEND) && act_q && need_cap;
    wire node_bad    = bundle_ev && (rl_node != rq_node_q);
    wire cap_meta_bad = (rl_meta_layer != layer_q) ||
                        (rl_desc[87:72]   != {8'd0, c_q}) ||
                        (rl_desc[119:104] != {6'd0, h_q}) ||
                        (rl_desc[135:120] != {6'd0, w_q});
    wire cap_cmd_bad  = conv_like && ((rl_cmd[1861:1860] != kind) ||
                                      (rl_cmd[2092:2091] != {1'b0, is_head}) ||
                                      (rl_cmd[1746:1740] != dk_q) ||
                                      (rl_cmd[1713:1704] != wrows) ||
                                      ({4'd0, rl_op[3:0]} != {4'd0, op_q}) ||
                                      (rl_op[7:4] != 4'd0));
    (* syn_keep = 1 *) wire cap_bad_k = cap_ev && (cap_meta_bad || cap_cmd_bad);
    assign cap_fail_p = node_bad || cap_bad_k;

    wire issue_blk = ev_latch;
    wire iss_own   = (rs_q == RS_OWN_REQ) && !rq_busy_q && act_q && !issue_blk && ok;
    wire iss_next  = ENABLE_PREFETCH && (rs_q == RS_DONE) && !rq_busy_q && nxt_pend_q && !issue_blk && ok && !rl_req_valid_q;
    wire busy_eff  = rq_busy_q && !bundle_ev;

    always @(posedge clk) begin
        if (!rst_n) begin
            rs_q           <= RS_DONE;
            rq_busy_q      <= 1'b0;
            rl_req_valid_q <= 1'b0;
            nxt_pend_q     <= 1'b0;
            tmpl_cap_q     <= 1'b0;
            tmpl_ok_q      <= 1'b0;
        end else begin
            tmpl_cap_q <= 1'b0;
            if (job_start) begin
                nxt_pend_q <= ENABLE_PREFETCH;
                nxt_node_q <= job_start_node;
            end
            if (rl_req_valid_q && rl_req_ready) rl_req_valid_q <= 1'b0;
            if (bundle_ev) begin
                rq_busy_q <= 1'b0;
                rs_q      <= (rs_q == RS_STALE) ? RS_OWN_REQ : RS_DONE;
            end
            if (iss_own && !(rl_req_valid_q && !rl_req_ready)) begin
                rl_req_valid_q <= 1'b1;
                rq_busy_q      <= 1'b1;
                rq_node_q      <= node_q;
                rs_q           <= RS_OWN_PEND;
            end
            if (iss_next) begin
                rl_req_valid_q <= 1'b1;
                rq_busy_q      <= 1'b1;
                rq_node_q      <= nxt_node_q;
                nxt_pend_q     <= 1'b0;
            end
            if (ev_latch) begin
                tmpl_ok_q  <= 1'b0;
                nxt_pend_q <= ENABLE_PREFETCH && (disp_next != 8'hFF);
                nxt_node_q <= disp_next;
                rq_busy_q  <= busy_eff;
                if (busy_eff && (rq_node_q == disp_node)) rs_q <= RS_OWN_PEND;
                else if (busy_eff)                        rs_q <= RS_STALE;
                else                                      rs_q <= RS_OWN_REQ;
            end
            if (cap_ev) tmpl_cap_q <= 1'b1;
            if (tmpl_cap_q) tmpl_ok_q <= 1'b1;
            if (fault_q) rl_req_valid_q <= 1'b0;
        end
    end
    assign rl_req_valid = rl_req_valid_q;
    assign rl_req_node  = rq_node_q;
    assign rl_req_layer = 8'd0;

    generate
        if (ENABLE_PREFETCH) begin : g_prefetch_buf
            reg [3311:0] tmpl_r;
            reg [839:0]  frame_r;
            always @(posedge clk) begin
                if (cap_ev && conv_like)  tmpl_r  <= rl_cmd;
                if (cap_ev && !conv_like) frame_r <= rl_frame;
            end
            assign tmpl_q  = tmpl_r;
            assign frame_q = frame_r;
        end else begin : g_noprefetch_buf
            // With prefetch disabled, record_loader buffers stay untouched until
            // the next node dispatch, so node_exec reads rl_cmd/rl_frame in place.
            assign tmpl_q  = rl_cmd;
            assign frame_q = rl_frame;
        end
    endgenerate

    always @(posedge clk) begin
        if (tmpl_cap_q) begin
            tag1_q   <= tmpl_q[2188:2157] + 32'd1;
            drain1_q <= tmpl_q[2555:2524] + 32'd256;
        end
    end

    // ============================================================================================ cursors L, X, R, C
    // (all four step through the same tile / group sequence; only their advance strobes differ)
    wire        cur_init = d1_q && conv_like;
    wire        l_adv, x_adv, r_adv, c_adv;
    wire        l_valid, x_valid, r_valid, c_valid;
    wire        l_end, x_end, r_end_c, c_end;
    wire [12:0] l_idx, x_idx, r_idx, c_idx;
    wire [3:0]  l_g, x_g, r_g, c_g;
    wire [9:0]  l_tx, l_ty, x_tx, x_ty, r_tx, r_ty, c_tx, c_ty;
    wire [4:0]  l_tw, x_tw, r_tw, c_tw;
    wire [3:0]  l_th, x_th, r_th, c_th;
    wire [8:0]  l_pix, x_pix, r_pix, c_pix;
    wire [11:0] l_mask, x_mask, r_mask, c_mask;
    wire [3:0]  l_live, x_live, r_live, c_live;
    wire [7:0]  l_chb, x_chb, r_chb, c_chb;
    wire [9:0]  l_wrb, x_wrb, r_wrb, c_wrb;
    wire [10:0] l_poff, x_poff, r_poff, c_poff;
    wire        l_edge8, x_edge8, r_edge8, c_edge8;
    wire        l_lastg, x_lastg, r_lastg, c_lastg;
    wire        l_lastc, x_lastc, r_lastc, c_lastc;
    wire        is_dw = (kind == K_DW);
    wire [3:0]  gcnt = dg_q[3:0];

    eits_p10_nx_cursor u_cur_l (
        .clk(clk), .rst_n(rst_n), .kind(kind), .img_h(h_q), .img_w(w_q), .groups(gcnt), .chans(c_q),
        .kblocks(dk_q), .step_groups(is_dw), .init(cur_init), .advance(l_adv),
        .valid(l_valid), .end_q(l_end), .idx(l_idx), .g(l_g), .tx(l_tx), .ty(l_ty), .tw(l_tw), .th(l_th),
        .pix(l_pix), .mask(l_mask), .live(l_live), .chbase(l_chb), .wrb(l_wrb), .poff(l_poff), .edge8(l_edge8),
        .last_group(l_lastg), .last_cmd(l_lastc));
    eits_p10_nx_cursor u_cur_x (
        .clk(clk), .rst_n(rst_n), .kind(kind), .img_h(h_q), .img_w(w_q), .groups(gcnt), .chans(c_q),
        .kblocks(dk_q), .step_groups(1'b1), .init(cur_init), .advance(x_adv),
        .valid(x_valid), .end_q(x_end), .idx(x_idx), .g(x_g), .tx(x_tx), .ty(x_ty), .tw(x_tw), .th(x_th),
        .pix(x_pix), .mask(x_mask), .live(x_live), .chbase(x_chb), .wrb(x_wrb), .poff(x_poff), .edge8(x_edge8),
        .last_group(x_lastg), .last_cmd(x_lastc));
    eits_p10_nx_cursor u_cur_r (
        .clk(clk), .rst_n(rst_n), .kind(kind), .img_h(h_q), .img_w(w_q), .groups(gcnt), .chans(c_q),
        .kblocks(dk_q), .step_groups(1'b1), .init(cur_init), .advance(r_adv),
        .valid(r_valid), .end_q(r_end_c), .idx(r_idx), .g(r_g), .tx(r_tx), .ty(r_ty), .tw(r_tw), .th(r_th),
        .pix(r_pix), .mask(r_mask), .live(r_live), .chbase(r_chb), .wrb(r_wrb), .poff(r_poff), .edge8(r_edge8),
        .last_group(r_lastg), .last_cmd(r_lastc));
    eits_p10_nx_cursor u_cur_c (
        .clk(clk), .rst_n(rst_n), .kind(kind), .img_h(h_q), .img_w(w_q), .groups(gcnt), .chans(c_q),
        .kblocks(dk_q), .step_groups(1'b1), .init(cur_init), .advance(c_adv),
        .valid(c_valid), .end_q(c_end), .idx(c_idx), .g(c_g), .tx(c_tx), .ty(c_ty), .tw(c_tw), .th(c_th),
        .pix(c_pix), .mask(c_mask), .live(c_live), .chbase(c_chb), .wrb(c_wrb), .poff(c_poff), .edge8(c_edge8),
        .last_group(c_lastg), .last_cmd(c_lastc));

    // geometry of a tile for the loaders and the parent (S5.2): hp/wp/origin, layout, words_row, plane_words
    wire        sh2 = strd_h[1];
    wire        sw2 = strd_w[1];
    function [5:0] f_patch;                      // (n-1) * stride + k
        input [4:0] n;
        input       s2;
        input [3:0] k;
        reg   [5:0] m;
        begin
            m = {1'b0, n} - 6'd1;
            f_patch = (s2 ? {m[4:0], 1'b0} : m) + {2'd0, k};
        end
    endfunction
    function [15:0] f_origin;                    // t * stride - pad
        input [9:0] t;
        input       s2;
        input [7:0] pad;
        begin
            f_origin = (s2 ? {5'd0, t, 1'b0} : {6'd0, t}) - {8'd0, pad};
        end
    endfunction
    function [2:0] f_layout;
        input [1:0] kd;
        input       s1;
        input       gray;
        input       edge8;
        begin
            case (kd)
                K_DENSE: f_layout = s1 ? 3'd1 : 3'd0;
                K_DW:    f_layout = 3'd2;
                K_STEM:  f_layout = gray ? 3'd4 : 3'd3;
                default: f_layout = edge8 ? 3'd6 : 3'd5;
            endcase
        end
    endfunction

    // ---- L engine: source loader jobs, pool free pulses
    reg         sl_req_valid_q;
    reg  [2:0]  sl_layout_q;
    reg         sl_pool_q;
    reg  [31:0] sl_gen_q;
    reg  [7:0]  sl_cbase_q, sl_nchan_q;
    reg  [5:0]  sl_hp_q, sl_wp_q;
    reg  [15:0] sl_oy_q, sl_ox_q;
    reg  [31:0] load_seq_q;
    reg  [12:0] l_issued_q, l_done_q;
    reg  [1:0]  l_inflight_q;
    reg         l_init_q;
    reg  [1:0]  free_q;
    wire        ev_free;                          // from X: command released, unit complete
    wire        ev_free_pool;
    wire        sl_done_pop = sl_done_valid && (l_inflight_q != 2'd0);
    wire        l_can = act_q && conv_like && chk_ok_q && l_init_q && l_valid && !l_end && !sl_req_valid_q &&
                        sl_init_done && (l_inflight_q < 2'd2) && ok;
    assign l_adv = l_can;
    always @(posedge clk) begin
        if (!rst_n) begin
            sl_req_valid_q <= 1'b0;
            load_seq_q     <= 32'd0;
            l_issued_q     <= 13'd0;
            l_done_q       <= 13'd0;
            l_inflight_q   <= 2'd0;
            l_init_q       <= 1'b0;
            free_q         <= 2'b00;
        end else begin
            free_q <= 2'b00;
            if (ev_latch) begin
                l_issued_q   <= 13'd0;
                l_done_q     <= 13'd0;
                l_inflight_q <= 2'd0;
                l_init_q     <= 1'b0;
            end else begin
                if (act_q && conv_like && chk_ok_q && !l_init_q && sl_init_done && ok) begin
                    free_q   <= 2'b11;
                    l_init_q <= 1'b1;
                end
                if (ev_free) free_q <= ev_free_pool ? 2'b10 : 2'b01;
                if (sl_req_valid_q && sl_req_ready) sl_req_valid_q <= 1'b0;
                if (l_can) begin
                    sl_req_valid_q <= 1'b1;
                    load_seq_q     <= load_seq_q + 32'd1;
                    l_issued_q     <= l_issued_q + 13'd1;
                end
                if (sl_done_pop) l_done_q <= l_done_q + 13'd1;
                if (l_can && !sl_done_pop)      l_inflight_q <= l_inflight_q + 2'd1;
                else if (!l_can && sl_done_pop) l_inflight_q <= l_inflight_q - 2'd1;
            end
            if (fault_q) sl_req_valid_q <= 1'b0;
        end
    end
    always @(posedge clk) begin
        if (l_can) begin
            sl_layout_q <= f_layout(kind, flags_q[2], flags_q[5], l_edge8);
            sl_pool_q   <= l_idx[0];
            sl_gen_q    <= load_seq_q;
            sl_cbase_q  <= is_dw ? l_chb : 8'd0;
            sl_nchan_q  <= is_dw ? {4'd0, l_live} : cin;
            sl_hp_q     <= f_patch({1'b0, l_th}, sh2, kh_q);
            sl_wp_q     <= f_patch(l_tw, sw2, kw_q);
            sl_oy_q     <= f_origin(l_ty, sh2, pad_t);
            sl_ox_q     <= f_origin(l_tx, sw2, pad_l);
        end
    end
    assign sl_req_valid = sl_req_valid_q;
    assign sl_layout    = sl_layout_q;
    assign sl_pool      = sl_pool_q;
    assign sl_gen       = {31'd0, sl_gen_q, 1'b1};
    // Only the external input of the first coarse node can be redirected.
    // A page-0 intermediate written by a later node remains in the heap.
    wire private_stem = PRIVATE_INPUTS && job_model == 2'd0 && node_q == 8'd0 && dep_a_q == 8'hff;
    assign sl_src_base = private_stem && private_source_slot[0] ? 32'h1060_0000 :
                         private_stem && private_source_slot[1] ? 32'h1070_0000 : src_a_base;
    assign sl_in_h      = in_h;
    assign sl_in_w      = in_w;
    assign sl_cbase     = sl_cbase_q;
    assign sl_nchan     = sl_nchan_q;
    assign sl_hp        = sl_hp_q;
    assign sl_wp        = sl_wp_q;
    assign sl_oy        = sl_oy_q;
    assign sl_ox        = sl_ox_q;
    assign sl_done_ready = (l_inflight_q != 2'd0);
    assign sl_pool_free_pulse = free_q;

    // ---- weight / parameter engine (WS)
    localparam [3:0] WS_IDLE = 4'd0, WS_LREQ = 4'd1, WS_LWAIT = 4'd2, WS_RUN = 4'd3, WS_PREQ = 4'd4, WS_PWAIT = 4'd5,
                     WS_PHOLD = 4'd6, WS_RREQ = 4'd7, WS_RWAIT = 4'd8, WS_FIN = 4'd9;
    reg [3:0]  ws_q;
    reg        wl_req_valid_q;
    reg [1:0]  wl_req_op_q;
    reg [31:0] pf_addr_q;
    reg [31:0] pf_base_q;
    reg        wgt_ok_q;
    reg        pf_ready_q;       // PARAM_FETCH data valid (held in the loader) for the command at cursor X
    reg        pf_have_q;
    reg [12:0] pf_idx_q;
    reg        wl_pop_q;
    reg        pf_pop_q;
    wire       x_fin;            // all commands released (X engine)
    wire       pf_need = (ws_q == WS_RUN) && x_valid && !x_end && (x_g != 4'd0) && !(pf_have_q && (pf_idx_q == x_idx));
    always @(posedge clk) begin
        if (!rst_n) begin
            ws_q           <= WS_IDLE;
            wl_req_valid_q <= 1'b0;
            wgt_ok_q       <= 1'b0;
            pf_ready_q     <= 1'b0;
            pf_have_q      <= 1'b0;
            wl_pop_q       <= 1'b0;
        end else begin
            if (ev_latch_b) begin
                ws_q       <= WS_IDLE;
                wgt_ok_q   <= 1'b0;
                pf_ready_q <= 1'b0;
                pf_have_q  <= 1'b0;
                wl_req_valid_q <= 1'b0;
                wl_pop_q   <= 1'b0;
            end else begin
                case (ws_q)
                    WS_IDLE: if (act_q && conv_like && chk_ok_q && ok) begin
                        wl_req_valid_q <= 1'b1;
                        wl_req_op_q    <= WO_LOAD;
                        ws_q           <= WS_LREQ;
                    end
                    WS_LREQ: if (wl_req_valid_q && wl_req_ready) begin
                        wl_req_valid_q <= 1'b0;
                        wl_pop_q       <= 1'b1;
                        ws_q           <= WS_LWAIT;
                    end
                    WS_LWAIT: if (wl_done_valid && wl_pop_q) begin
                        wl_pop_q <= 1'b0;
                        wgt_ok_q <= 1'b1;
                        ws_q     <= WS_RUN;
                    end
                    WS_RUN: begin
                        if (pf_need && ok) begin
                            wl_req_valid_q <= 1'b1;
                            wl_req_op_q    <= WO_PARAM;
                            pf_addr_q      <= pf_base_q + {21'd0, x_poff};
                            pf_have_q      <= 1'b1;
                            pf_idx_q       <= x_idx;
                            ws_q           <= WS_PREQ;
                        end else if (x_fin && ok) begin
                            wl_req_valid_q <= 1'b1;
                            wl_req_op_q    <= WO_REL;
                            ws_q           <= WS_RREQ;
                        end
                    end
                    WS_PREQ: if (wl_req_valid_q && wl_req_ready) begin
                        wl_req_valid_q <= 1'b0;
                        ws_q           <= WS_PWAIT;
                    end
                    WS_PWAIT: if (wl_done_valid) begin
                        pf_ready_q <= 1'b1;
                        ws_q       <= WS_PHOLD;
                    end
                    WS_PHOLD: if (pf_pop_q) begin
                        pf_ready_q <= 1'b0;
                        ws_q       <= WS_RUN;
                    end
                    WS_RREQ: if (wl_req_valid_q && wl_req_ready) begin
                        wl_req_valid_q <= 1'b0;
                        wl_pop_q       <= 1'b1;
                        ws_q           <= WS_RWAIT;
                    end
                    WS_RWAIT: if (wl_done_valid && wl_pop_q) begin
                        wl_pop_q <= 1'b0;
                        ws_q     <= WS_FIN;
                    end
                    default: ;
                endcase
                if (d1_q && conv_like)
                    pf_base_q <= WSTAGE_BASE + {12'd0, job_wparam_base} + {16'd0, pbase, 4'd0};
            end
            if (fault_q) wl_req_valid_q <= 1'b0;
        end
    end
    wire ws_fin = (ws_q == WS_FIN);
    assign wl_req_valid = wl_req_valid_q;
    assign wl_req_op    = wl_req_op_q;
    assign wl_req_row0  = job_wrow_base + {2'd0, wbase};
    assign wl_req_rows  = wrows;
    assign wl_req_owner = {16'h5741, 8'h00, node_q};
    assign wl_req_layer = {16'h5742, 8'h00, node_q};
    assign wl_req_paddr = pf_addr_q;
    assign wl_done_ready = wl_pop_q || (pf_pop_q && (ws_q == WS_PHOLD));
    assign nx_weight_lease = {32'h574C_4541, 24'd0, node_q};
    wire wl_err_pulse = wl_done_valid && wl_done_error && (wl_pop_q || ws_q == WS_PWAIT);

    // ---- X engine: command setup / release
    localparam [2:0] X_OFF = 3'd0, X_WAIT = 3'd1, X_FIRE = 3'd2, X_BUSY = 3'd3, X_RELP = 3'd4, X_FIN = 3'd5;
    reg [2:0]  x_q;
    reg        setup_valid_q;
    reg        release_valid_q;
    reg [12:0] ux_q;                  // unit of the command at cursor X
    reg [31:0] gen_x_q;               // load sequence number of that unit
    reg [12:0] x_done_cnt_q;          // commands released by the parent
    reg        run_last_unit_q, run_pool_q;
    reg        os_wt_q;               // region of the running command
    wire [1:0] rg_clr;
    wire [1:0] rg_set;
    reg  [1:0] rg_rdy_q;
    wire [12:0] unit_d = l_done_q - ux_q;
    wire       unit_ok = (unit_d != 13'd0) && !unit_d[12];
    wire       par_idle = par_setup_ready && !par_release_ready;
    wire       x_ready = (x_q == X_WAIT) && x_valid && !x_end && tmpl_ok_q && wgt_ok_q && unit_ok &&
                         rg_rdy_q[x_idx[0]] && ((x_g == 4'd0) || pf_ready_q) && par_idle && ok;
    wire       x_adv_unit = is_dw || x_lastg;
    assign x_adv = (x_q == X_FIRE);
    assign rg_clr = {x_ready && x_idx[0], x_ready && !x_idx[0]};
    assign x_fin = (x_q == X_FIN);
    assign ev_free = (x_q == X_BUSY) && par_release_ready && run_last_unit_q && ok;
    assign ev_free_pool = run_pool_q;
    always @(posedge clk) begin
        if (!rst_n) begin
            x_q             <= X_OFF;
            setup_valid_q   <= 1'b0;
            release_valid_q <= 1'b0;
            pf_pop_q        <= 1'b0;
            ux_q            <= 13'd0;
            x_done_cnt_q    <= 13'd0;
            run_last_unit_q <= 1'b0;
            os_wt_q         <= 1'b0;
        end else begin
            setup_valid_q   <= 1'b0;
            release_valid_q <= 1'b0;
            pf_pop_q        <= 1'b0;
            if (ev_latch_b) begin
                x_q          <= X_OFF;
                ux_q         <= 13'd0;
                x_done_cnt_q <= 13'd0;
            end else begin
                case (x_q)
                    X_OFF: if (d1_q && conv_like) begin
                        gen_x_q <= load_seq_q;
                        x_q     <= X_WAIT;
                    end
                    X_WAIT: if (x_ready) begin
                        setup_valid_q   <= 1'b1;
                        pf_pop_q        <= (x_g != 4'd0);
                        run_last_unit_q <= x_adv_unit;
                        run_pool_q      <= ux_q[0];
                        os_wt_q         <= x_idx[0];
                        x_q             <= X_FIRE;
                    end
                    X_FIRE: begin
                        if (x_adv_unit) begin
                            ux_q    <= ux_q + 13'd1;
                            gen_x_q <= gen_x_q + 32'd1;
                        end
                        x_q <= X_BUSY;
                    end
                    X_BUSY: if (par_release_ready && ok) begin
                        release_valid_q <= 1'b1;
                        x_done_cnt_q    <= x_done_cnt_q + 13'd1;
                        x_q             <= X_RELP;
                    end
                    X_RELP: x_q <= x_end ? X_FIN : X_WAIT;
                    default: ;
                endcase
            end
            if (fault_q) begin
                setup_valid_q   <= 1'b0;
                release_valid_q <= 1'b0;
            end
        end
    end
    always @(posedge clk) begin
        if (!rst_n) rg_rdy_q <= 2'b00;
        else if (ev_latch) rg_rdy_q <= 2'b00;
        else rg_rdy_q <= (rg_rdy_q & ~rg_clr) | rg_set;
    end

    // ---- command assembly (S5.6)
    function [334:0] f_desc;
        input [334:0] d;
        input [11:0]  mask;
        input [8:0]   pix;
        input [4:0]   tw;
        input [3:0]   th;
        input [9:0]   tx;
        input [9:0]   ty;
        input [7:0]   chb;
        input [31:0]  drain;
        reg   [334:0] r;
        begin
            r = d;
            r[238:227] = mask;
            r[224:216] = pix;
            r[199:184] = {11'd0, tw};
            r[183:168] = {12'd0, th};
            r[167:152] = {6'd0, tx};
            r[151:136] = {6'd0, ty};
            r[103:88]  = {8'd0, chb};
            r[334:303] = drain;
            f_desc = r;
        end
    endfunction

    wire [31:0] x_drain = x_idx[0] ? drain1_q : drain0_w;
    wire [31:0] x_claim = x_idx[0] ? tag1_q   : tag0_w;
    (* syn_keep = 1 *) wire use_pf_lo  = (x_g[3] | x_g[2] | x_g[1] | x_g[0]);
    (* syn_keep = 1 *) wire use_pf_mid = (x_g[3] | x_g[2] | x_g[1] | x_g[0]);
    (* syn_keep = 1 *) wire use_pf_hi  = (x_g[3] | x_g[2] | x_g[1] | x_g[0]);
    wire [383:0] pf_bias  = wl_pf_data[383:0];
    wire [287:0] pf_mult  = wl_pf_data[671:384];
    wire [71:0]  pf_shift = wl_pf_data[743:672];
    reg  [3311:0] cmd_w;
    integer       li;
    always @* begin
        cmd_w = tmpl_q;
        cmd_w[1639:1576]  = {32'h574C_4541, 24'd0, node_q};
        cmd_w[1671:1640]  = {16'h5741, 8'h00, node_q};
        cmd_w[1703:1672]  = {16'h5742, 8'h00, node_q};
        cmd_w[1723:1714]  = x_wrb;
        cmd_w[1763]       = ux_q[0];
        cmd_w[1827:1764]  = {31'd0, gen_x_q, 1'b1};
        if (kind == K_OCR) cmd_w[1897] = x_edge8;
        cmd_w[2188:2157]  = x_claim;
        cmd_w[2555:2221]  = f_desc(tmpl_q[2555:2221], x_mask, x_pix, x_tw, x_th, x_tx, x_ty, x_chb, x_drain);
        for (li = 0; li < 4; li = li + 1) begin
            if (use_pf_lo) begin
                cmd_w[2556 + 32 * li +: 32] = x_mask[li] ? pf_bias[32 * li +: 32] : 32'd0;
                cmd_w[2940 + 24 * li +: 24] = x_mask[li] ? pf_mult[24 * li +: 24] : 24'd0;
                cmd_w[3228 + 6 * li +: 6]   = x_mask[li] ? pf_shift[6 * li +: 6]  : 6'd0;
                cmd_w[3300 + li]            = x_mask[li] && flags_q[0] && !is_head;
            end
        end
        for (li = 4; li < 8; li = li + 1) begin
            if (use_pf_mid) begin
                cmd_w[2556 + 32 * li +: 32] = x_mask[li] ? pf_bias[32 * li +: 32] : 32'd0;
                cmd_w[2940 + 24 * li +: 24] = x_mask[li] ? pf_mult[24 * li +: 24] : 24'd0;
                cmd_w[3228 + 6 * li +: 6]   = x_mask[li] ? pf_shift[6 * li +: 6]  : 6'd0;
                cmd_w[3300 + li]            = x_mask[li] && flags_q[0] && !is_head;
            end
        end
        for (li = 8; li < 12; li = li + 1) begin
            if (use_pf_hi) begin
                cmd_w[2556 + 32 * li +: 32] = x_mask[li] ? pf_bias[32 * li +: 32] : 32'd0;
                cmd_w[2940 + 24 * li +: 24] = x_mask[li] ? pf_mult[24 * li +: 24] : 24'd0;
                cmd_w[3228 + 6 * li +: 6]   = x_mask[li] ? pf_shift[6 * li +: 6]  : 6'd0;
                cmd_w[3300 + li]            = x_mask[li] && flags_q[0] && !is_head;
            end
        end
    end
    assign par_setup_command = cmd_w;
    assign par_setup_valid   = setup_valid_q;
    assign par_proof_valid   = setup_valid_q;
    assign par_release_valid = release_valid_q;
    assign os_write_target   = {1'b0, os_wt_q};
    // plane_words of the patched geometry (gen_p10_records.patch_proof) for the DENSE plan stream (the only kind
    // with one): patch = th x tw, words_row = (tw + 1) >> 1 (S1 layout: (tw + 15) >> 4), plane_words =
    // th * words_row (shift-add).  Other kinds: 0 (the parent ignores it).
    wire [5:0]  x_tw1  = {1'b0, x_tw} + 6'd1;
    wire [5:0]  x_tw15 = {1'b0, x_tw} + 6'd15;
    wire [3:0]  x_wrow_s1 = {2'd0, x_tw15[5:4]};
    wire [3:0]  x_wrow_s8 = x_tw1[4:1];
    wire [3:0]  x_words_row = flags_q[2] ? x_wrow_s1 : x_wrow_s8;
    wire [6:0]  x_plane = (x_th[0] ? {3'd0, x_words_row}       : 7'd0) +
                          (x_th[1] ? {2'd0, x_words_row, 1'b0} : 7'd0) +
                          (x_th[2] ? {1'd0, x_words_row, 2'b0} : 7'd0) +
                          (x_th[3] ? {x_words_row, 3'b0}       : 7'd0);
    assign par_plane_words = (kind == K_DENSE) ? {5'd0, x_plane} : 12'd0;

    // ---- R engine: store control, retire, tensor writer
    // state 18 is unused (BANK_RELEASE is launched from R_LOOP)
    localparam [4:0] R_OFF = 5'd0, R_TMPL = 5'd1, R_BINDW = 5'd2, R_CL0 = 5'd3, R_CL0W = 5'd4, R_CL1 = 5'd5,
                     R_CL1W = 5'd6, R_LOOP = 5'd7, R_SEALW = 5'd8, R_TWREQ = 5'd9, R_TWWAIT = 5'd10, R_RET = 5'd11,
                     R_RETW = 5'd12, R_REL = 5'd13, R_RELW = 5'd14, R_CLN = 5'd15, R_CLNW = 5'd16, R_ADV = 5'd17,
                     R_BANKW = 5'd19, R_FIN = 5'd20;
    localparam [1:0] OC_IDLE = 2'd0, OC_ISSUE = 2'd1, OC_RSP = 2'd2;
    reg [4:0]  r_q;
    reg [1:0]  oc_q;
    reg        oc_done_q;
    reg        os_ctl_valid_q;
    reg [2:0]  os_ctl_op_q;
    reg        os_tgt_q;
    reg        os_bd_q;
    reg        os_rsp_wait_q;
    reg [31:0] tw_bytes_q;
    reg        tw_req_valid_q;
    reg        tw_pop_q;
    reg [12:0] r_cnt_q;
    reg        r_end_q;
    reg        r_fin_q;

    wire [3:0] ph_r = os_owner_region_phases[{1'b0, r_idx[0], 2'b00} +: 4];
    wire [3:0] ph_c = os_owner_region_phases[{1'b0, c_idx[0], 2'b00} +: 4];
    wire os_phases_zero_k = (os_owner_region_phases == 16'd0);
    wire       oc_idle   = (oc_q == OC_IDLE) && !os_ctl_valid_q && !oc_done_q;
    wire       done_pend = (x_done_cnt_q != r_cnt_q);
    reg        oc_go;
    reg [2:0]  oc_op;
    reg        oc_tgt;
    reg        oc_bd;
    always @* begin
        oc_go  = 1'b0;
        oc_op  = SO_BIND;
        oc_tgt = 1'b0;
        oc_bd  = 1'b0;
        if (ok && oc_idle) begin
            case (r_q)
                R_TMPL:   if (tmpl_ok_q && c_valid && (os_owner_bank_phase == BK_UNBOUND)) begin
                              oc_go = 1'b1; oc_op = SO_BIND; oc_tgt = 1'b0;
                          end
                R_CL0:    if (c_valid && !c_end && (ph_c == RP_FREE)) begin
                              oc_go = 1'b1; oc_op = SO_CLAIM; oc_tgt = c_idx[0];
                          end
                R_CL1:    if (c_valid && !c_end && (ph_c == RP_FREE)) begin
                              oc_go = 1'b1; oc_op = SO_CLAIM; oc_tgt = c_idx[0];
                          end
                R_LOOP:   if (done_pend && r_valid && (ph_r == RP_FULL)) begin
                              oc_go = 1'b1; oc_op = SO_SEAL; oc_tgt = r_idx[0];
                          end else if (r_end_q && (os_owner_bank_phase == BK_ACTIVE) &&
                                       os_phases_zero_k) begin
                              oc_go = 1'b1; oc_op = SO_BANKREL; oc_tgt = 1'b0;
                          end
                R_RET:    if (ph_r == RP_WAIT_DDR) begin
                              oc_go = 1'b1; oc_op = SO_RETIRE; oc_tgt = r_idx[0]; oc_bd = 1'b1;
                          end
                R_REL:    if (ph_r == RP_RETIRED) begin
                              oc_go = 1'b1; oc_op = SO_RELEASE; oc_tgt = r_idx[0];
                          end
                R_CLN:    if (c_valid && !c_end && (ph_c == RP_FREE)) begin
                              oc_go = 1'b1; oc_op = SO_CLAIM; oc_tgt = c_idx[0];
                          end
                default: ;
            endcase
        end
    end
    wire rsp_ok = os_ctl_rsp_valid && os_rsp_wait_q;
    always @(posedge clk) begin
        if (!rst_n) begin
            oc_q           <= OC_IDLE;
            oc_done_q      <= 1'b0;
            os_ctl_valid_q <= 1'b0;
            os_rsp_wait_q  <= 1'b0;
            os_bd_q        <= 1'b0;
            os_ctl_op_q    <= 3'd0;
            os_tgt_q       <= 1'b0;
        end else begin
            oc_done_q <= 1'b0;
            if (ev_latch_b) begin
                oc_q <= OC_IDLE; os_ctl_valid_q <= 1'b0; os_rsp_wait_q <= 1'b0;
            end else begin
                case (oc_q)
                    OC_IDLE: if (oc_go && !oc_done_q) begin
                        os_ctl_valid_q <= 1'b1;
                        os_ctl_op_q    <= oc_op;
                        os_tgt_q       <= oc_tgt;
                        os_bd_q        <= oc_bd;
                        oc_q           <= OC_ISSUE;
                    end
                    OC_ISSUE: if (os_ctl_valid_q && os_ctl_ready) begin
                        os_ctl_valid_q <= 1'b0;
                        os_rsp_wait_q  <= 1'b1;
                        oc_q           <= OC_RSP;
                    end
                    OC_RSP: if (rsp_ok) begin
                        os_rsp_wait_q <= 1'b0;
                        oc_done_q     <= 1'b1;
                        os_bd_q       <= 1'b0;
                        oc_q          <= OC_IDLE;
                    end
                    default: oc_q <= OC_IDLE;
                endcase
            end
            if (fault_q) os_ctl_valid_q <= 1'b0;
        end
    end
    wire oc_rsp_bad = rsp_ok && (os_ctl_rsp_op != os_ctl_op_q);

    // a CLAIM reply: the region becomes ready (FILL) and cursor C moves to the next claim
    wire claim_done = oc_done_q && ((r_q == R_CL0W) || (r_q == R_CL1W) || (r_q == R_CLNW));
    assign rg_set = {claim_done && os_tgt_q, claim_done && !os_tgt_q};
    assign c_adv  = claim_done;
    assign r_adv = (r_q == R_ADV);

    always @(posedge clk) begin
        if (!rst_n) begin
            r_q            <= R_OFF;
            tw_req_valid_q <= 1'b0;
            tw_pop_q       <= 1'b0;
            r_cnt_q        <= 13'd0;
            r_end_q        <= 1'b0;
            r_fin_q        <= 1'b0;
        end else begin
            if (ev_latch_b) begin
                r_q            <= R_OFF;
                tw_req_valid_q <= 1'b0;
                tw_pop_q       <= 1'b0;
                r_cnt_q        <= 13'd0;
                r_end_q        <= 1'b0;
                r_fin_q        <= 1'b0;
            end else begin
                case (r_q)
                    R_OFF: if (d1_q && conv_like) r_q <= R_TMPL;
                    R_TMPL:  if (oc_go && oc_idle) r_q <= R_BINDW;
                    R_BINDW: if (oc_done_q) r_q <= R_CL0;
                    R_CL0:   if (oc_go && oc_idle) r_q <= R_CL0W;
                    R_CL0W:  if (oc_done_q) r_q <= R_CL1;
                    R_CL1:   if (oc_go && oc_idle) r_q <= R_CL1W;
                             else if (c_end) r_q <= R_LOOP;
                    R_CL1W:  if (oc_done_q) r_q <= R_LOOP;
                    R_LOOP:  if (oc_idle) begin
                                 if (done_pend && r_valid && (ph_r == RP_FULL)) r_q <= R_SEALW;
                                 else if (r_end_q && (os_owner_bank_phase == BK_ACTIVE) && os_phases_zero_k) r_q <= R_BANKW;
                             end
                    R_SEALW: if (oc_done_q) begin
                                 tw_req_valid_q <= 1'b1;
                                 r_q            <= R_TWREQ;
                             end
                    R_TWREQ: if (tw_req_valid_q && tw_req_ready) begin
                                 tw_req_valid_q <= 1'b0;
                                 tw_pop_q       <= 1'b1;
                                 r_q            <= R_TWWAIT;
                             end
                    R_TWWAIT: if (tw_done_valid && tw_pop_q) begin
                                 tw_pop_q   <= 1'b0;
                                 tw_bytes_q <= tw_done_useful_bytes;
                                 r_q        <= R_RET;
                             end
                    R_RET:   if (oc_go && oc_idle) r_q <= R_RETW;
                    R_RETW:  if (oc_done_q) r_q <= R_REL;
                    R_REL:   if (oc_go && oc_idle) r_q <= R_RELW;
                    R_RELW:  if (oc_done_q) r_q <= R_CLN;
                    R_CLN:   if (oc_go && oc_idle) r_q <= R_CLNW;
                             else if (c_end) r_q <= R_ADV;
                    R_CLNW:  if (oc_done_q) r_q <= R_ADV;
                    R_ADV: begin
                        r_cnt_q <= r_cnt_q + 13'd1;
                        if (r_lastc) r_end_q <= 1'b1;
                        r_q <= R_LOOP;
                    end
                    R_BANKW: if (oc_done_q) begin
                                 r_fin_q <= 1'b1;
                                 r_q     <= R_FIN;
                             end
                    default: ;
                endcase
            end
            if (fault_q) tw_req_valid_q <= 1'b0;
        end
    end
    assign os_ctl_valid = os_ctl_valid_q;
    assign os_ctl_op    = os_ctl_op_q;
    assign os_ctl_target = {1'b0, os_tgt_q};
    assign os_ctl_descriptor = f_desc(tmpl_q[2555:2221], c_mask, c_pix, c_tw, c_th, c_tx, c_ty, c_chb,
                                      c_idx[0] ? drain1_q : drain0_w);
    assign os_ctl_descriptor_tag = os_tgt_q ? tag1_q : tag0_w;
    assign os_ctl_backend_done = os_bd_q;
    assign os_ctl_backend_useful_bytes = tw_bytes_q;
    assign os_ctl_rsp_ready = os_rsp_wait_q;
    assign os_id_lease = tmpl_q[2156:2093];
    assign os_id_job   = tmpl_q[63:0];
    assign os_id_corr  = tmpl_q[2220:2189];

    assign tw_req_valid = tw_req_valid_q;
    assign tw_fmt       = is_head;
    assign tw_region    = r_idx[0];
    assign tw_pixels    = r_pix;
    assign tw_th        = r_th;
    assign tw_tw        = r_tw;
    assign tw_ty        = {6'd0, r_ty};
    assign tw_tx        = {6'd0, r_tx};
    assign tw_H         = {6'd0, h_q};
    assign tw_W         = {6'd0, w_q};
    assign tw_C         = c_q;
    assign tw_group     = r_g;
    assign tw_lane_mask = r_mask;
    assign tw_dst_base  = dst_base;
    assign tw_claim_tag = r_idx[0] ? tag1_q : tag0_w;
    assign tw_drain_tag_base = r_idx[0] ? drain1_q : drain0_w;
    assign tw_id_lease  = tmpl_q[2156:2093];
    assign tw_id_job    = tmpl_q[63:0];
    assign tw_id_corr   = tmpl_q[2220:2189];
    assign tw_model     = job_model;
    assign tw_frame_id  = job_frame_id;
    assign tw_node      = node_q;
    assign tw_hflags    = {6'd0, (r_idx == 13'd0), r_lastc};
    assign tw_done_ready = tw_pop_q;
    wire tw_err_pulse = tw_done_valid && tw_pop_q && tw_done_error;

    // ---- non-conv engine
    reg        nc_start_q;
    reg        nc_started_q;
    reg        nc_pop_q;
    reg        nc_fin_q;
    reg [1:0]  exec_sel_q;
    (* syn_preserve = 1 *) reg [1:0] exec_sel_r0_q, exec_sel_r1_q, exec_sel_r2_q, exec_sel_r3_q;
    reg [1:0]  wr_sel_q;
    wire       nc_go = act_q && !conv_like && pg_ok_q && (!(is_lif || (op_q == OP_ADD)) || tmpl_ok_q) && !nc_started_q && !nc_busy && ok;
    wire [1:0] exec_sel_nx = (disp_op == OP_LIF) ? ES_LIF :
                             ((disp_op == OP_CONV) || (disp_op == OP_SPIKE) || (disp_op == OP_HEAD)) ? ES_CONV : ES_NONCONV;
    always @(posedge clk) begin
        if (!rst_n) begin
            nc_start_q   <= 1'b0;
            nc_started_q <= 1'b0;
            nc_pop_q     <= 1'b0;
            nc_fin_q     <= 1'b0;
            exec_sel_q   <= ES_CONV;
            exec_sel_r0_q  <= ES_CONV; exec_sel_r1_q  <= ES_CONV; exec_sel_r2_q  <= ES_CONV; exec_sel_r3_q  <= ES_CONV;
            wr_sel_q     <= 2'd0;
        end else begin
            nc_start_q <= 1'b0;
            if (ev_latch_b) begin
                nc_started_q <= 1'b0;
                nc_pop_q     <= 1'b0;
                nc_fin_q     <= 1'b0;
                exec_sel_q   <= exec_sel_nx;
                exec_sel_r0_q  <= exec_sel_nx; exec_sel_r1_q  <= exec_sel_nx; exec_sel_r2_q  <= exec_sel_nx; exec_sel_r3_q  <= exec_sel_nx;
                wr_sel_q     <= (disp_op == OP_LIF) ? 2'd3 :
                                (disp_op == OP_HEAD) ? 2'd1 :
                                ((disp_op == OP_CONV) || (disp_op == OP_SPIKE)) ? 2'd0 : 2'd2;
            end else begin
                if (nc_go) begin
                    nc_start_q   <= 1'b1;
                    nc_started_q <= 1'b1;
                    nc_pop_q     <= 1'b1;
                end
                if (nc_pop_q && nc_done_valid) begin
                    nc_pop_q <= 1'b0;
                    nc_fin_q <= 1'b1;
                end
            end
        end
    end
    assign exec_sel = exec_sel_q;
    assign exec_sel_rep = {exec_sel_r3_q, exec_sel_r2_q, exec_sel_r1_q, exec_sel_r0_q};
    assign wr_sel   = wr_sel_q;
    assign nc_start = nc_start_q;
    assign nc_node  = node_q;
    assign nc_op    = op_q;
    assign nc_profile = prof_q;
    assign nc_flags = flags_q;
    assign nc_c     = c_q;
    assign nc_h     = h_q;
    assign nc_w     = w_q;
    assign nc_cin   = cin;
    assign nc_in_h  = in_h;
    assign nc_in_w  = in_w;
    assign nc_src_a_base = src_a_base;
    assign nc_src_b_base = src_b_base;
    assign nc_dst_base   = dst_base;
    assign nc_param_w0 = pw0_q;
    assign nc_param_w1 = pw1_q;
    assign nc_param_w2 = pw2_q;
    assign nc_param_w3 = pw3_q;
    assign nc_model    = job_model;
    assign nc_frame_id = job_frame_id;
    assign nc_frame_cfg = frame_q;
    assign nc_done_ready = nc_pop_q;

    // LIF state warm flag per model (cleared by the datapath reset like every control flag)
    reg [3:0] lif_warm_q;
    always @(posedge clk) begin
        if (!rst_n) lif_warm_q <= 4'd0;
        else if (node_done_q && is_lif) lif_warm_q[job_model] <= 1'b1;
    end
    assign nc_state_valid = lif_warm_q[job_model];

    // ---- reference bundle and record identity for the top (W11)
    assign nx_ref_valid  = tmpl_q[615];
    assign nx_ref_avail  = tmpl_q[614:608];
    assign nx_ref_bundle = tmpl_q[607:96];

    // ============================================================================================ completion
    wire       body_done = conv_like ? (r_fin_q && ws_fin) : nc_fin_q;
    always @(posedge clk) begin
        if (!rst_n) begin
            node_done_q  <= 1'b0;
            retired_q    <= 1'b0;
            perf_valid_q <= 1'b0;
        end else begin
            node_done_q  <= 1'b0;
            perf_valid_q <= 1'b0;
            if (ev_latch_b) begin
                retired_q <= 1'b0;
                perf_cnt_q <= 32'd0;
            end else begin
                if (act_q) perf_cnt_q <= perf_cnt_q + 32'd1;
                if (act_q && !node_done_q && body_done && !ack_q && !disp_valid && ok) begin
                    node_done_q   <= 1'b1;
                    retired_q     <= 1'b1;
                    perf_valid_q  <= 1'b1;
                end
            end
        end
    end
    assign node_done      = node_done_q;
    // output_retired is the level of the last completed node (cleared at the next dispatch): a node that faults
    // never raises it, and a fault in the gap after a completed node must not hold the sequencer in S_COMMIT
    assign output_retired = retired_q;
    // perf_cycles is the live counter in the perf_valid cycle (it is still counting: act_q falls one cycle later)
    assign perf_valid     = perf_valid_q;
    assign perf_node      = node_q;
    assign perf_cycles    = perf_cnt_q;
    // idle = no node in flight; a fault latched while idle does not hold engine_quiescent low: the sequencer then
    // reaches S_DISPATCH and reports the cause through node_fault / node_fault_code (a low quiescent would end in the
    // generic watchdog cause 0x04)
    assign nx_idle        = !act_q;

    // ============================================================================================ internal faults
    wire sl_done_unexp = sl_done_valid && (l_issued_q == l_done_q);
    wire rsp_unexp     = os_ctl_rsp_valid && !os_rsp_wait_q;
    assign int_fail_p  = oc_rsp_bad || sl_done_unexp || wl_err_pulse || tw_err_pulse || rsp_unexp;

    // ============================================================================================ engine progress
    reg prog_q;
    wire prog_ev = ev_latch ||
                   (rl_req_valid_q && rl_req_ready) || bundle_ev ||
                   (wl_req_valid_q && wl_req_ready) || (wl_done_valid && wl_done_ready) ||
                   (sl_req_valid_q && sl_req_ready) || sl_done_pop ||
                   (os_ctl_valid_q && os_ctl_ready) || rsp_ok ||
                   (tw_req_valid_q && tw_req_ready) || (tw_done_valid && tw_pop_q) ||
                   setup_valid_q || release_valid_q || nc_start_q || (nc_done_valid && nc_pop_q) ||
                   wl_progress || sl_progress || tw_progress || nc_progress || node_done_q;
    always @(posedge clk) begin
        if (!rst_n) prog_q <= 1'b0;
        else        prog_q <= prog_ev;
    end
    assign engine_progress = prog_q;

    // ============================================================================================ lint sink
    // bits and signals that exist for symmetry (four identical cursors, full descriptor buses) but have no consumer
    wire unused_ok = &{1'b0, r_end_c, l_idx[12:1], c_idx[12:1], l_g, c_g, l_pix, l_mask, x_live, r_live, c_live,
                       r_chb, l_wrb, r_wrb, c_wrb, l_poff, r_poff, c_poff, r_edge8, c_edge8, l_lastg, r_lastg,
                       c_lastg, l_lastc, x_lastc, c_lastc, x_tw1[5], x_tw1[0], x_tw15[3:0], k_sum_w[3:0], ty_sum_w[2:0], tx_sum_w[3:0], dep_a_q[7], dep_b_q[7], next_q,
                       rl_desc[334:136], rl_desc[103:88], rl_desc[71:0], rl_desc[223:120], rl_cmd[3311:2557],
                       os_owner_region_phases[3:0], disp_node, job_start_node, op_q[3], 1'b0};
endmodule

// -------------------------------------------------------------------------------------------------------------
// Tile / group cursor.  Stage A holds the position (tile origin, group, running channel / row / param counters,
// command index); stages B and C derive the tile size, live lanes, pixel count and lane mask from it; `valid` is
// high two cycles after init / advance.  step_groups = 1: command stepping (group inner, tile outer);
// step_groups = 0: tile stepping (one load unit per tile).  Only control state is reset.
// -------------------------------------------------------------------------------------------------------------
/* verilator lint_off DECLFILENAME */
module eits_p10_nx_cursor (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [1:0]  kind,
    input  wire [9:0]  img_h,
    input  wire [9:0]  img_w,
    input  wire [3:0]  groups,
    input  wire [7:0]  chans,
    input  wire [6:0]  kblocks,
    input  wire        step_groups,
    input  wire        init,
    input  wire        advance,
    output reg         valid,
    output reg         end_q,
    output reg  [12:0] idx,
    output reg  [3:0]  g,
    output reg  [9:0]  tx,
    output reg  [9:0]  ty,
    output reg  [4:0]  tw,
    output reg  [3:0]  th,
    output reg  [8:0]  pix,
    output reg  [11:0] mask,
    output reg  [3:0]  live,
    output reg  [7:0]  chbase,
    output reg  [9:0]  wrb,
    output reg  [10:0] poff,
    output reg         edge8,
    output wire        last_group,
    output wire        last_cmd
);
    reg [7:0] crem;
    reg [1:0] vst;
    wire [3:0]  thmax = (kind == 2'd3) ? 4'd1 : 4'd8;
    assign last_group = (g == (groups - 4'd1));
    wire [10:0] tx_n  = {1'b0, tx} + 11'd16;
    wire [10:0] ty_n  = {1'b0, ty} + {7'd0, thmax};
    wire lastcol = (tx_n >= {1'b0, img_w});
    wire lastrow = (ty_n >= {1'b0, img_h});
    assign last_cmd = valid && last_group && lastcol && lastrow;
    wire tile_step = !step_groups || last_group;
    wire adv_ok = advance && valid && !end_q;
    wire [10:0] rw = {1'b0, img_w} - {1'b0, tx};
    wire [10:0] rh = {1'b0, img_h} - {1'b0, ty};
    wire [4:0]  tw_b = (rw > 11'd16) ? 5'd16 : rw[4:0];
    wire [3:0]  th_b = (rh > {7'd0, thmax}) ? thmax : rh[3:0];
    wire [3:0]  live_b = (crem >= 8'd12) ? 4'd12 : crem[3:0];
    function [11:0] pmask;
        input [3:0] n;
        begin
            case (n)
                4'd1:  pmask = 12'h001;
                4'd2:  pmask = 12'h003;
                4'd3:  pmask = 12'h007;
                4'd4:  pmask = 12'h00F;
                4'd5:  pmask = 12'h01F;
                4'd6:  pmask = 12'h03F;
                4'd7:  pmask = 12'h07F;
                4'd8:  pmask = 12'h0FF;
                4'd9:  pmask = 12'h1FF;
                4'd10: pmask = 12'h3FF;
                4'd11: pmask = 12'h7FF;
                4'd12: pmask = 12'hFFF;
                default: pmask = 12'h000;
            endcase
        end
    endfunction
    wire [8:0]  pix_w  = (th[0] ? {4'd0, tw}       : 9'd0) +
                         (th[1] ? {3'd0, tw, 1'b0} : 9'd0) +
                         (th[2] ? {2'd0, tw, 2'b0} : 9'd0) +
                         (th[3] ? {1'd0, tw, 3'b0} : 9'd0);

    always @(posedge clk) begin
        if (!rst_n) begin
            valid <= 1'b0;
            end_q <= 1'b0;
            vst   <= 2'd0;
            idx   <= 13'd0;
        end else if (init) begin
            valid <= 1'b0;
            end_q <= 1'b0;
            vst   <= 2'd0;
            idx   <= 13'd0;
        end else if (adv_ok) begin
            valid <= 1'b0;
            vst   <= 2'd0;
            idx   <= idx + 13'd1;
            if (tile_step && lastcol && lastrow) end_q <= 1'b1;
        end else if (!end_q) begin
            if (vst == 2'd0)      vst <= 2'd1;
            else if (vst == 2'd1) begin vst <= 2'd2; valid <= 1'b1; end
        end
    end
    always @(posedge clk) begin
        if (init) begin
            g <= 4'd0; tx <= 10'd0; ty <= 10'd0; crem <= chans; chbase <= 8'd0; wrb <= 10'd0; poff <= 11'd0;
        end else if (adv_ok) begin
            if (tile_step) begin
                g <= 4'd0; crem <= chans; chbase <= 8'd0; wrb <= 10'd0; poff <= 11'd0;
                if (lastcol) begin
                    tx <= 10'd0;
                    ty <= ty_n[9:0];
                end else begin
                    tx <= tx_n[9:0];
                end
            end else begin
                g <= g + 4'd1; crem <= crem - 8'd12; chbase <= chbase + 8'd12; wrb <= wrb + {3'd0, kblocks};
                poff <= poff + 11'd144;
            end
        end
        if (vst == 2'd0) begin
            tw <= tw_b; th <= th_b; live <= live_b;
        end
        if (vst == 2'd1) begin
            pix   <= pix_w;
            mask  <= pmask(live);
            edge8 <= (kind == 2'd3) && (tw == 5'd8);
        end
    end
endmodule
/* verilator lint_on DECLFILENAME */

`default_nettype wire
