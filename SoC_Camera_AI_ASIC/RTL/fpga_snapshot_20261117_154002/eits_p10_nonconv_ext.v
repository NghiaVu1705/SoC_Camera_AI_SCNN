// eits_p10_nonconv_ext.v - P12-07 executor extension for ADD, UP2X, and MEAN2.
//
// Shares the R3 read / W2 write DDR ports and u_nd shared numeric domain
// interface with eits_p10_nonconv_exec (which keeps the pinned MEAN36 path).
// - ADD  (op=1, profile=4): streams src_a and src_b beats through u_nd
//        (KIND_ADD_A_S32 / KIND_ADD_B_S32 on the 12 shared RQ lanes) and
//        eits_add_vector -> S8 dst, no ReLU, no new BSRAM.
// - UP2X (op=4, profile=7): streams CHW input through eits_p10_upsample2x and
//        packs even/odd rows into two 256-bit beat assemblers -> W2 masked
//        writes, no BSRAM, every read beat and written byte touched once.
// - MEAN2(op=3, profile=6): reads one channel-group (12ch x 2 x 40 = 960B,
//        last group 8ch = 640B) into one 2048x8 SP BSRAM (m2_ram), streams
//        through eits_p10_mean2_frontend (negative input -> fault 0x09),
//        collects 480B CHW output in m2_ram[1024..], flushes via W2 burst.
module eits_p10_nonconv_ext #(
    parameter integer DMA_TIMEOUT = 1024,
    parameter integer MAX_WR_OUT  = 3
) (
    input  wire         clk,
    input  wire         rst_n,

    // Task interface (latched when ext_start && !ext_busy)
    input  wire         ext_start,
    input  wire         ext_start_bad,
    input  wire [3:0]   nc_op,
    input  wire [3:0]   nc_profile,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [7:0]   nc_flags,
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire [7:0]   nc_c,
    input  wire [9:0]   nc_h,
    input  wire [9:0]   nc_w,
    input  wire [7:0]   nc_cin,
    input  wire [9:0]   nc_in_h,
    input  wire [9:0]   nc_in_w,
    input  wire [31:0]  nc_src_a_base,
    input  wire [31:0]  nc_src_b_base,
    input  wire [31:0]  nc_dst_base,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [31:0]  nc_param_w0,
    input  wire [31:0]  nc_param_w1,
    input  wire [839:0] nc_frame_cfg,
    /* verilator lint_on UNUSEDSIGNAL */
    output wire         ext_busy,
    output wire         ext_done_valid,
    input  wire         ext_done_ready,
    output wire         ext_fault,
    output wire [7:0]   ext_fault_code,
    output wire         ext_progress,

    // DDR R3 / W2 ports (muxed with MEAN36 in parent)
    output wire         rq_valid,
    input  wire         rq_ready,
    output wire [31:0]  rq_addr,
    output wire [7:0]   rq_beats,
    input  wire         rd_valid,
    output wire         rd_ready,
    input  wire [255:0] rd_data,
    input  wire         rd_last,
    input  wire         rd_error,
    output wire         wq_valid,
    input  wire         wq_ready,
    output wire [31:0]  wq_addr,
    output wire [255:0] wq_data,
    output wire [31:0]  wq_mask,
    output wire         wq_last,
    input  wire         wr_done,
    input  wire         wr_err,

    // Shared Numeric Domain (u_nd) owner/context + add_rq port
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
    output wire         add_join_drained,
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
    output wire         add_rq_req_valid,
    input  wire         add_rq_req_ready,
    output wire [1:0]   add_rq_req_kind,
    output wire [31:0]  add_rq_req_transaction_tag,
    output wire [31:0]  add_rq_req_source_tag,
    output wire [11:0]  add_rq_req_lane_mask,
    output wire [15:0]  add_rq_req_pixel_index,
    output wire [7:0]   add_rq_req_channel_base,
    output wire [383:0] add_rq_req_acc,
    output wire [287:0] add_rq_req_multiplier,
    output wire [71:0]  add_rq_req_shift,
    output wire [11:0]  add_rq_req_relu,
    output wire [11:0]  add_rq_req_source_error,
    input  wire         add_rq_rsp_valid,
    output wire         add_rq_rsp_ready,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [189:0] add_rq_rsp_metadata,
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire [383:0] add_rq_rsp_payload,
    input  wire [11:0]  add_rq_rsp_error
);
    localparam integer TMO_I = (DMA_TIMEOUT < 1) ? 1 : DMA_TIMEOUT;
    localparam integer TW    = $clog2(TMO_I + 1);
    localparam integer WRL_I = (MAX_WR_OUT < 1) ? 1 : ((MAX_WR_OUT > 3) ? 3 : MAX_WR_OUT);
    localparam [1:0]   WR_LIM = WRL_I[1:0];

    localparam [3:0] OP_ADD   = 4'd1,
                     OP_MEAN  = 4'd3,
                     OP_UP2X  = 4'd4;
    localparam [3:0] PF_ADD   = 4'd4,
                     PF_MEAN2 = 4'd6,
                     PF_UP2X  = 4'd7;
    localparam [7:0] FC_SHAPE = 8'h02,
                     FC_DMA   = 8'h07,
                     FC_NUM   = 8'h09,
                     FC_INT   = 8'h0B;

    localparam [3:0] ST_IDLE     = 4'd0,
                     ST_INIT     = 4'd1,
                     ST_ND_ACQ   = 4'd2,
                     ST_ND_CTX   = 4'd3,
                     ST_ADD_RD   = 4'd4,
                     ST_ADD_RQ   = 4'd5,
                     ST_ADD_WR   = 4'd6,
                     ST_UP_RUN   = 4'd7,
                     ST_M2_RD    = 4'd8,
                     ST_M2_FE    = 4'd9,
                     ST_M2_WR    = 4'd10,
                     ST_WAIT_WR  = 4'd11,
                     ST_ND_REL   = 4'd12,
                     ST_DONE     = 4'd13,
                     ST_FAULT    = 4'd14;

    localparam [1:0] MODE_ADD   = 2'd0,
                     MODE_UP2X  = 2'd1,
                     MODE_MEAN2 = 2'd2,
                     MODE_BAD   = 2'd3;

    // ------------------------------------------------------------------ control / latched params
    reg [3:0]   state_q;
    reg [1:0]   mode_q;
    reg [7:0]   fault_code_q;
    reg         prog_q;
    reg [TW-1:0] tmo_cnt_q;

    reg [7:0]   c_q, cin_q;
    reg         flags_relu_q;
    reg [9:0]   h_q, w_q, inh_q, inw_q;
    reg [31:0]  src_a_q, src_b_q, dst_q;
    reg [23:0]  m_a_q, m_b_q;
    reg [5:0]   sh_a_q, sh_b_q;
    reg [19:0]  plane_q;
    reg [23:0]  rem_bytes_q;
    reg [18:0]  beat_idx_q;
    reg [18:0]  total_beats_q;

    // u_nd session metadata (from nc_frame_cfg)
    reg [63:0]  nd_job_q, nd_lease_q;
    reg [31:0]  nd_tag_q, nd_ctx_tag_q, nd_dst_tag_q;
    reg [95:0]  nd_ref_a_q;
    reg [191:0] nd_ref_mid_q;
    reg [31:0]  nd_claim_q;
    reg [11:0]  g0_mask_q;
    reg [4:0]   eff_lanes_q;
    reg         nd_owns_q;

    // ------------------------------------------------------------------ shared beat buffers (no BSRAM)
    reg [255:0] buf_a_q;
    reg [255:0] buf_b_q;
    reg [255:0] buf_c_q;

    // ------------------------------------------------------------------ DDR read/write trackers
    reg [1:0]   wr_out_q;
    reg         wr_hold_q;
    reg [31:0]  wq_addr_q;
    reg [255:0] wq_data_q;
    reg [31:0]  wq_mask_q;
    reg         wq_last_q;
    reg         settle_q;

    reg         rd_burst_active_q;
    reg [4:0]   rd_beats_pend_q;
    reg [1:0]   add_rq_step_q;
    reg [1:0]   add_rd_step_q;

    // ------------------------------------------------------------------ ADD RQ + eits_add_vector state
    reg [5:0]   nvalid_q;
    reg [5:0]   issue_pos_q;
    reg [5:0]   ret_pos_q;
    reg         leg_q;
    reg [1:0]   inflight_pairs_q;
    reg [30:0]  tx_seq_q;
    reg [383:0] a_scaled_q;
    reg [11:0]  a_err_q;

    wire        add_in_ready_w;
    wire        add_out_valid_w;
    wire [95:0] add_out_value_w;
    wire [11:0] add_out_mask_w;
    wire [11:0] add_out_err_w;
    wire [11:0] add_out_sat_w;
    wire [31:0] add_out_tag_w;
    reg         add_in_valid_q;
    reg [383:0] add_in_b_q;
    reg [11:0]  add_in_err_b_q;

    reg         sub_clr_q;
    wire        sub_rst_n = rst_n && !sub_clr_q;

    /* verilator lint_off UNUSEDSIGNAL */
    wire        unused_add_sat = |add_out_sat_w;
    wire [31:0] unused_add_tag = add_out_tag_w;
    wire        unused_add_rdy = add_in_ready_w;
    wire [11:0] unused_add_omask = add_out_mask_w;
    /* verilator lint_on UNUSEDSIGNAL */

    eits_add_vector u_add (
        .clk(clk), .rst_n(sub_rst_n),
        .in_valid(add_in_valid_q), .in_ready(add_in_ready_w),
        .in_a(a_scaled_q), .in_b(add_in_b_q),
        .in_lane_mask(g0_mask_q),
        .in_error_a(a_err_q), .in_error_b(add_in_err_b_q),
        .in_tag(32'd0),
        .out_valid(add_out_valid_w), .out_ready(1'b1),
        .out_value(add_out_value_w), .out_lane_mask(add_out_mask_w),
        .out_error(add_out_err_w), .out_saturated(add_out_sat_w),
        .out_tag(add_out_tag_w)
    );

    // ------------------------------------------------------------------ UP2X state + eits_p10_upsample2x
    reg         up_has_beat_q;
    reg [4:0]   up_rd_byte_q;
    reg [5:0]   up_rd_valid_bytes_q;
    reg [18:0]  up_rd_beats_rem_q;
    reg [31:0]  up_rd_addr_q;
    reg [9:0]   up_x_in_q;
    reg [10:0]  up_w_out_q;
    reg [23:0]  up_ptr0_q, up_ptr1_q;
    reg [31:0]  b0_mask_q, b1_mask_q;
    reg [31:5]  b0_addr_q, b1_addr_q;
    reg         b0_pend_q, b1_pend_q;
    // reuse buf_b_q for beat0 data and buf_c_q for beat1 data

    wire        up_in_valid_w;
    wire        up_in_ready_w;
    wire        up_in_last_w;
    wire [7:0]  up_in_data_w;
    wire        up_out_valid_w;
    wire        up_out_ready_w;
    wire [31:0] up_out_data_w;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [9:0]  up_out_row_w, up_out_col_w;
    wire        up_out_last_w;
    /* verilator lint_on UNUSEDSIGNAL */

    eits_p10_upsample2x u_up2x (
        .clk(clk), .rst_n(sub_rst_n),
        .width(inw_q), .height(inh_q),
        .in_valid(up_in_valid_w), .in_ready(up_in_ready_w),
        .in_data(up_in_data_w), .in_last(up_in_last_w),
        .out_valid(up_out_valid_w), .out_ready(up_out_ready_w),
        .out_data(up_out_data_w), .out_row(up_out_row_w), .out_col(up_out_col_w),
        .out_last(up_out_last_w)
    );

    // ------------------------------------------------------------------ MEAN2 state + m2_ram (1x 2048x8 SP BSRAM) + eits_p10_mean2_frontend
    (* syn_ramstyle = "block_ram" *) reg [7:0] m2_ram [0:2047];
    reg         m2_ram_we_q;
    reg [10:0]  m2_ram_waddr_q;
    reg [7:0]   m2_ram_wdata_q;
    reg [10:0]  m2_ram_raddr_q;
    reg [7:0]   m2_ram_rdata_q;

    always @(posedge clk) begin
        if (m2_ram_we_q) m2_ram[m2_ram_waddr_q] <= m2_ram_wdata_q;
        m2_ram_rdata_q <= m2_ram[m2_ram_raddr_q];
    end

    reg         m2_fe_start_q;
    reg         m2_in_valid_q;
    wire        m2_in_ready_w;
    reg [95:0]  m2_in_data_q;
    wire        m2_out_valid_w;
    reg         m2_out_ready_q;
    wire [95:0] m2_out_data_w;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [3:0]  m2_out_group_w;
    wire [31:0] m2_out_tag_w;
    wire        m2_busy_w, m2_done_w;
    /* verilator lint_on UNUSEDSIGNAL */
    wire [5:0]  m2_out_col_w;
    wire [11:0] m2_out_mask_w;
    wire [11:0] m2_out_error_w;
    wire        m2_fe_fault_w;

    eits_p10_mean2_frontend u_m2 (
        .clk(clk), .rst_n(sub_rst_n),
        .start(m2_fe_start_q),
        .in_valid(m2_in_valid_q), .in_ready(m2_in_ready_w),
        .in_data(m2_in_data_q), .in_lane_mask(12'hFFF), .in_tag(32'd0),
        .out_valid(m2_out_valid_w), .out_ready(m2_out_ready_q),
        .out_data(m2_out_data_w), .out_group(m2_out_group_w),
        .out_col(m2_out_col_w), .out_mask(m2_out_mask_w),
        .out_error(m2_out_error_w), .out_tag(m2_out_tag_w),
        .busy(m2_busy_w), .done(m2_done_w), .fault(m2_fe_fault_w)
    );

    reg [3:0]   m2_grp_q;
    reg [2:0]   m2_sub_q;       // phase inside ST_M2_RD / ST_M2_FE / ST_M2_WR
    reg [4:0]   m2_beat_q;
    reg [5:0]   m2_byte_q;
    reg [5:0]   m2_col_q;
    reg         m2_samp_q;
    reg [3:0]   m2_lane_q;
    reg [3:0]   m2_nch_q;
    reg [95:0]  m2_cap_q;
    reg [5:0]   m2_cap_col_q;
    reg [1:0]   m2_rd_req_step_q; // 0=need req0, 1=need req1, 2=done reqs
    reg [4:0]   m2_beats_target_q;
    reg [4:0]   m2_beats_got_q;

    // ------------------------------------------------------------------ handshakes & port mappings
    wire rq_acc  = rq_valid && rq_ready;
    wire rd_take = rd_valid && rd_ready;
    wire wq_acc  = wq_valid && wq_ready;

    assign ext_busy       = (state_q != ST_IDLE);
    assign ext_done_valid = (state_q == ST_DONE);
    assign ext_fault      = (state_q == ST_FAULT);
    assign ext_fault_code = ext_fault ? fault_code_q : 8'd0;
    assign ext_progress   = prog_q;

    // Read request driving
    reg         rq_valid_r;
    reg [31:0]  rq_addr_r;
    reg [7:0]   rq_beats_r;
    always @* begin
        rq_valid_r = 1'b0;
        rq_addr_r  = 32'd0;
        rq_beats_r = 8'd0;
        if (state_q == ST_ADD_RD) begin
            if (add_rq_step_q == 2'd0 && !rd_burst_active_q && add_rd_step_q == 2'd0) begin
                rq_valid_r = 1'b1;
                rq_addr_r  = src_a_q + {10'd0, beat_idx_q[16:0], 5'd0};
                rq_beats_r = 8'd1;
            end else if (add_rq_step_q == 2'd1 && !rd_burst_active_q && add_rd_step_q == 2'd1) begin
                rq_valid_r = 1'b1;
                rq_addr_r  = src_b_q + {10'd0, beat_idx_q[16:0], 5'd0};
                rq_beats_r = 8'd1;
            end
        end else if (state_q == ST_UP_RUN) begin
            if (!rd_burst_active_q && !up_has_beat_q && (up_rd_beats_rem_q != 19'd0)) begin
                rq_valid_r = 1'b1;
                rq_addr_r  = up_rd_addr_q;
                rq_beats_r = (up_rd_beats_rem_q >= 19'd16) ? 8'd16 : {3'd0, up_rd_beats_rem_q[4:0]};
            end
        end else if (state_q == ST_M2_RD) begin
            if (!rd_burst_active_q && (m2_sub_q == 3'd0) && (m2_rd_req_step_q != 2'd2)) begin
                rq_valid_r = 1'b1;
                if (m2_rd_req_step_q == 2'd0) begin
                    rq_addr_r  = src_a_q + ({28'd0, m2_grp_q} * 32'd960);
                    rq_beats_r = 8'd16;
                end else begin
                    rq_addr_r  = src_a_q + ({28'd0, m2_grp_q} * 32'd960) + 32'd512;
                    rq_beats_r = (m2_grp_q == 4'd10) ? 8'd4 : 8'd14;
                end
            end
        end
    end
    assign rq_valid = rq_valid_r;
    assign rq_addr  = rq_addr_r;
    assign rq_beats = rq_beats_r;

    assign rd_ready = ((state_q == ST_ADD_RD) && rd_burst_active_q && (add_rd_step_q != 2'd2))
                   || ((state_q == ST_UP_RUN) && rd_burst_active_q && !up_has_beat_q)
                   || ((state_q == ST_M2_RD)  && rd_burst_active_q && (m2_sub_q == 3'd0));

    // Write port driven solely by wr_hold_q registers for strict stability
    assign wq_valid = wr_hold_q;
    assign wq_addr  = wq_addr_q;
    assign wq_data  = wq_data_q;
    assign wq_mask  = wq_mask_q;
    assign wq_last  = wq_last_q;

    // UP2X combinational links
    assign up_in_valid_w  = (state_q == ST_UP_RUN) && up_has_beat_q && (rem_bytes_q != 24'd0) && !b0_pend_q && !b1_pend_q;
    assign up_in_data_w   = buf_a_q[{up_rd_byte_q, 3'd0} +: 8];
    assign up_in_last_w   = (up_x_in_q == (inw_q - 10'd1));
    assign up_out_ready_w = (state_q == ST_UP_RUN) && !b0_pend_q && !b1_pend_q;

    // u_nd owner/context/RQ links (active for ADD only)
    assign nd_owner_cmd_valid  = (state_q == ST_ND_ACQ) ||
                                 ((state_q == ST_ND_REL) && (nd_rq_credits_used == 3'd0) && !add_in_valid_q && !add_out_valid_w && (wr_out_q == 2'd0) && settle_q);
    assign nd_owner_cmd_op     = (state_q == ST_ND_REL) ? 2'd1 : 2'd0;
    assign nd_owner_cmd_producer = 2'd1; // ADD
    assign nd_owner_cmd_numeric_lease = nd_lease_q;
    assign nd_owner_cmd_job    = nd_job_q;
    assign nd_owner_cmd_tag    = (state_q == ST_ND_REL) ? (nd_tag_q ^ 32'd1) : nd_tag_q;
    assign nd_owner_cmd_registry_valid = 1'b1;
    assign nd_owner_cmd_quiescent = 1'b1;
    assign nd_owner_cmd_reference_bundle = {32'd0, nd_claim_q, nd_ref_a_q, nd_ref_mid_q, nd_job_q, nd_ref_a_q};
    assign nd_owner_cmd_reference_available = 7'h7f;
    assign nd_owner_cmd_reference_valid = 1'b1;

    assign add_join_drained = (state_q == ST_IDLE) || (state_q == ST_ND_ACQ) || (state_q == ST_ND_CTX)
                           || (state_q == ST_WAIT_WR)
                           || ((state_q == ST_ND_REL) && !add_in_valid_q && !add_out_valid_w)
                           || (state_q == ST_DONE) || (state_q == ST_FAULT);

    assign nd_ctx_valid               = (state_q == ST_ND_CTX);
    assign nd_ctx_producer            = 2'd1;
    assign nd_ctx_context_tag         = nd_ctx_tag_q;
    assign nd_ctx_destination_lease_tag = nd_dst_tag_q;
    assign nd_ctx_channels            = c_q;
    assign nd_ctx_plane_elements      = plane_q[15:0];

    wire add_can_issue = (state_q == ST_ADD_RQ) && (issue_pos_q < nvalid_q)
                      && ((inflight_pairs_q < 2'd3) || leg_q);
    assign add_rq_req_valid = add_can_issue;
    assign add_rq_req_kind  = leg_q ? 2'd2 : 2'd1;
    assign add_rq_req_transaction_tag = {tx_seq_q, leg_q};
    assign add_rq_req_source_tag = 32'd0;
    assign add_rq_req_lane_mask  = g0_mask_q;
    assign add_rq_req_pixel_index = 16'd0;
    assign add_rq_req_channel_base = 8'd0;
    assign add_rq_req_relu       = 12'd0;
    assign add_rq_req_source_error = 12'd0;
    assign add_rq_rsp_ready      = (state_q == ST_ADD_RQ);

    reg [383:0] add_req_acc_r;
    reg [287:0] add_req_mult_r;
    reg [71:0]  add_req_sh_r;
    integer     l_c;
    reg [5:0]   bidx_c;
    reg [7:0]   sb_c;
    always @* begin
        add_req_acc_r  = 384'd0;
        add_req_mult_r = 288'd0;
        add_req_sh_r   = 72'd0;
        for (l_c = 0; l_c < 12; l_c = l_c + 1) begin
            sb_c   = 8'd0;
            bidx_c = issue_pos_q + l_c[5:0];
            if ((l_c[4:0] < eff_lanes_q) && (bidx_c < nvalid_q)) begin
                sb_c = leg_q ? buf_b_q[{bidx_c[4:0], 3'd0} +: 8] : buf_a_q[{bidx_c[4:0], 3'd0} +: 8];
                add_req_acc_r[l_c*32 +: 32]  = {{24{sb_c[7]}}, sb_c};
                add_req_mult_r[l_c*24 +: 24] = leg_q ? m_b_q : m_a_q;
                add_req_sh_r[l_c*6 +: 6]     = leg_q ? sh_b_q : sh_a_q;
            end
        end
    end
    assign add_rq_req_acc        = add_req_acc_r;
    assign add_rq_req_multiplier = add_req_mult_r;
    assign add_rq_req_shift      = add_req_sh_r;

    // ------------------------------------------------------------------ timeout condition
    wire waiting_ddr = (rq_valid && !rq_ready)
                    || rd_burst_active_q
                    || (wr_hold_q && !wq_ready)
                    || (wr_out_q != 2'd0)
                    || (nd_owner_cmd_valid && !nd_owner_cmd_ready)
                    || (nd_ctx_valid && !nd_ctx_ready)
                    || (add_rq_req_valid && !add_rq_req_ready);
    wire ddr_prog_ev = rq_acc || rd_take || wq_acc || wr_done
                    || (nd_owner_cmd_valid && nd_owner_cmd_ready)
                    || (nd_ctx_valid && nd_ctx_ready)
                    || (add_rq_req_valid && add_rq_req_ready)
                    || (add_rq_rsp_valid && add_rq_rsp_ready);

    // ------------------------------------------------------------------ helpers
    wire [5:0]  add_nvalid_w = (rem_bytes_q >= 24'd32) ? 6'd32 : rem_bytes_q[5:0];
    wire        wr_err_fatal = wr_err && ((wr_out_q != 2'd0) || (wq_acc && wq_last_q) || (state_q == ST_WAIT_WR));

    // ------------------------------------------------------------------ main sequential logic
    wire [23:0] tb_init_w          = {16'd0, c_q} * {4'd0, plane_q};
    wire [10:0] wo_init_w          = {inw_q, 1'b0};
    wire [5:0]  add_next_issue_w   = issue_pos_q + {1'b0, eff_lanes_q};
    wire        add_pair_issued_w  = add_rq_req_valid && add_rq_req_ready && leg_q;
    wire        add_pair_retired_w = add_out_valid_w && !(|(add_out_err_w & g0_mask_q));
    wire [10:0] m2_ra_w            = ({7'd0, m2_lane_q} * 11'd80) + (m2_samp_q ? 11'd40 : 11'd0) + {5'd0, m2_col_q};
    integer     seq_l;
    always @(posedge clk) begin
        if (!rst_n) begin
            state_q           <= ST_IDLE;
            mode_q            <= MODE_ADD;
            fault_code_q      <= 8'd0;
            prog_q            <= 1'b0;
            tmo_cnt_q         <= {TW{1'b0}};
            sub_clr_q         <= 1'b0;
            nd_owns_q         <= 1'b0;
            wr_out_q          <= 2'd0;
            wr_hold_q         <= 1'b0;
            wq_addr_q         <= 32'd0;
            wq_data_q         <= 256'd0;
            wq_mask_q         <= 32'd0;
            wq_last_q         <= 1'b0;
            settle_q          <= 1'b0;
            rd_burst_active_q <= 1'b0;
            rd_beats_pend_q   <= 5'd0;
            add_rq_step_q     <= 2'd0;
            add_rd_step_q     <= 2'd0;
            nvalid_q          <= 6'd0;
            issue_pos_q       <= 6'd0;
            ret_pos_q         <= 6'd0;
            leg_q             <= 1'b0;
            inflight_pairs_q  <= 2'd0;
            tx_seq_q          <= 31'd0;
            add_in_valid_q    <= 1'b0;
            add_in_b_q        <= 384'd0;
            add_in_err_b_q    <= 12'd0;
            a_scaled_q        <= 384'd0;
            a_err_q           <= 12'd0;
            up_has_beat_q     <= 1'b0;
            up_rd_byte_q      <= 5'd0;
            up_rd_valid_bytes_q <= 6'd0;
            up_rd_beats_rem_q <= 19'd0;
            up_rd_addr_q      <= 32'd0;
            up_x_in_q         <= 10'd0;
            up_w_out_q        <= 11'd0;
            up_ptr0_q         <= 24'd0;
            up_ptr1_q         <= 24'd0;
            b0_mask_q         <= 32'd0;
            b1_mask_q         <= 32'd0;
            b0_addr_q         <= 27'd0;
            b1_addr_q         <= 27'd0;
            b0_pend_q         <= 1'b0;
            b1_pend_q         <= 1'b0;
            m2_ram_we_q       <= 1'b0;
            m2_ram_waddr_q    <= 11'd0;
            m2_ram_wdata_q    <= 8'd0;
            m2_ram_raddr_q    <= 11'd0;
            m2_fe_start_q     <= 1'b0;
            m2_in_valid_q     <= 1'b0;
            m2_in_data_q      <= 96'd0;
            m2_out_ready_q    <= 1'b0;
            m2_grp_q          <= 4'd0;
            m2_sub_q          <= 3'd0;
            m2_beat_q         <= 5'd0;
            m2_byte_q         <= 6'd0;
            m2_col_q          <= 6'd0;
            m2_samp_q         <= 1'b0;
            m2_lane_q         <= 4'd0;
            m2_nch_q          <= 4'd0;
            m2_cap_q          <= 96'd0;
            m2_cap_col_q      <= 6'd0;
            m2_rd_req_step_q  <= 2'd0;
            m2_beats_target_q <= 5'd0;
            m2_beats_got_q    <= 5'd0;
        end else begin
            // Defaults
            prog_q        <= 1'b0;
            sub_clr_q     <= 1'b0;
            m2_ram_we_q   <= 1'b0;
            m2_fe_start_q <= 1'b0;
            add_in_valid_q <= 1'b0;

            // Outstanding write tracking
            if (state_q != ST_FAULT) begin
                if ((wq_acc && wq_last_q) && !wr_done)
                    wr_out_q <= wr_out_q + 2'd1;
                else if (!(wq_acc && wq_last_q) && wr_done && (wr_out_q != 2'd0))
                    wr_out_q <= wr_out_q - 2'd1;

                if (wq_acc)
                    wr_hold_q <= 1'b0;
            end

            // Timeout counter
            if (state_q == ST_IDLE || state_q == ST_DONE || state_q == ST_FAULT || ddr_prog_ev || !waiting_ddr)
                tmo_cnt_q <= {TW{1'b0}};
            else if (tmo_cnt_q != TMO_I[TW-1:0])
                tmo_cnt_q <= tmo_cnt_q + {{(TW-1){1'b0}}, 1'b1};

            // Read request accepted
            if (rq_acc && state_q != ST_FAULT) begin
                rd_burst_active_q <= 1'b1;
                rd_beats_pend_q   <= rq_beats_r[4:0];
                prog_q            <= 1'b1;
                if (state_q == ST_ADD_RD)
                    add_rq_step_q <= add_rq_step_q + 2'd1;
                else if (state_q == ST_UP_RUN) begin
                    up_rd_addr_q      <= up_rd_addr_q + {19'd0, rq_beats_r, 5'd0};
                    up_rd_beats_rem_q <= up_rd_beats_rem_q - {11'd0, rq_beats_r};
                end else if (state_q == ST_M2_RD)
                    m2_rd_req_step_q <= m2_rd_req_step_q + 2'd1;
            end

            if (wq_acc || wr_done || rd_take)
                prog_q <= 1'b1;

            // Global fatal errors while running
            if ((state_q != ST_IDLE) && (state_q != ST_FAULT)) begin
                if (ext_start_bad) begin
                    state_q      <= ST_FAULT;
                    fault_code_q <= FC_INT;
                    wr_hold_q    <= 1'b0;
                end else if ((state_q != ST_DONE) && wr_err_fatal) begin
                    state_q      <= ST_FAULT;
                    fault_code_q <= FC_DMA;
                    wr_hold_q    <= 1'b0;
                end else if ((state_q != ST_DONE) && rd_take && rd_error) begin
                    state_q      <= ST_FAULT;
                    fault_code_q <= FC_DMA;
                    wr_hold_q    <= 1'b0;
                end else if ((state_q != ST_DONE) && rd_take && (rd_last != (rd_beats_pend_q == 5'd1))) begin
                    state_q      <= ST_FAULT;
                    fault_code_q <= FC_INT;
                    wr_hold_q    <= 1'b0;
                end else if ((state_q != ST_DONE) && waiting_ddr && (tmo_cnt_q == TMO_I[TW-1:0])) begin
                    state_q      <= ST_FAULT;
                    fault_code_q <= FC_DMA;
                    wr_hold_q    <= 1'b0;
                end else if ((state_q != ST_DONE) && nd_owns_q && (nd_rq_fault || nd_rq_coh_fault)) begin
                    state_q      <= ST_FAULT;
                    fault_code_q <= FC_NUM;
                    wr_hold_q    <= 1'b0;
                end
            end

            // Beat completion bookkeeping (when not faulting)
            if (rd_take && !rd_error && (rd_last == (rd_beats_pend_q == 5'd1)) && (state_q != ST_FAULT) && !ext_start_bad) begin
                if (rd_beats_pend_q == 5'd1)
                    rd_burst_active_q <= 1'b0;
                rd_beats_pend_q <= rd_beats_pend_q - 5'd1;
            end

            // FSM transitions (only if not entering fault above)
            if (!((state_q != ST_IDLE) && (state_q != ST_FAULT) &&
                  (ext_start_bad ||
                   ((state_q != ST_DONE) &&
                    (wr_err_fatal ||
                     (rd_take && (rd_error || (rd_last != (rd_beats_pend_q == 5'd1)))) ||
                     (waiting_ddr && (tmo_cnt_q == TMO_I[TW-1:0])) ||
                     (nd_owns_q && (nd_rq_fault || nd_rq_coh_fault))))))) begin
                case (state_q)
                    ST_IDLE: begin
                        if (ext_start) begin
                            c_q          <= nc_c;
                            h_q          <= nc_h;
                            w_q          <= nc_w;
                            cin_q        <= nc_cin;
                            inh_q        <= nc_in_h;
                            inw_q        <= nc_in_w;
                            flags_relu_q <= nc_flags[0];
                            src_a_q      <= nc_src_a_base;
                            src_b_q      <= nc_src_b_base;
                            dst_q        <= nc_dst_base;
                            m_a_q        <= nc_param_w0[23:0];
                            sh_a_q       <= nc_param_w0[29:24];
                            m_b_q        <= nc_param_w1[23:0];
                            sh_b_q       <= nc_param_w1[29:24];
                            nd_job_q     <= nc_frame_cfg[159:96];
                            nd_lease_q   <= nc_frame_cfg[95:32];
                            nd_tag_q     <= nc_frame_cfg[223:192];
                            nd_ctx_tag_q <= nc_frame_cfg[255:224];
                            nd_dst_tag_q <= nc_frame_cfg[287:256];
                            nd_ref_a_q   <= nc_frame_cfg[415:320];
                            nd_ref_mid_q <= nc_frame_cfg[671:480];
                            nd_claim_q   <= nc_frame_cfg[799:768];
                            sub_clr_q    <= 1'b1;
                            wr_hold_q    <= 1'b0;
                            settle_q     <= 1'b0;
                            rd_burst_active_q <= 1'b0;
                            nd_owns_q    <= 1'b0;

                            if (nc_op == OP_ADD && nc_profile == PF_ADD) begin
                                mode_q  <= MODE_ADD;
                                plane_q <= {10'd0, nc_h} * {10'd0, nc_w};
                            end else if (nc_op == OP_UP2X && nc_profile == PF_UP2X) begin
                                mode_q  <= MODE_UP2X;
                                plane_q <= {10'd0, nc_in_h} * {10'd0, nc_in_w};
                            end else if (nc_op == OP_MEAN && nc_profile == PF_MEAN2) begin
                                mode_q  <= MODE_MEAN2;
                                plane_q <= 20'd80;
                            end else begin
                                mode_q  <= MODE_BAD;
                                plane_q <= 20'd0;
                            end
                            state_q <= ST_INIT;
                        end
                    end

                    ST_INIT: begin
                        if (mode_q == MODE_ADD) begin
                            if ((c_q == 8'd0) || (c_q > 8'd128) ||
                                (h_q == 10'd0) || (h_q > 10'd960) ||
                                (w_q == 10'd0) || (w_q > 10'd960) ||
                                (plane_q == 20'd0) || (plane_q > 20'd61440) ||
                                (src_a_q[4:0] != 5'd0) || (src_b_q[4:0] != 5'd0) || (dst_q[4:0] != 5'd0) ||
                                flags_relu_q) begin
                                state_q      <= ST_FAULT;
                                fault_code_q <= FC_SHAPE;
                            end else if ((sh_a_q > 6'd55) || (sh_b_q > 6'd55)) begin
                                state_q      <= ST_FAULT;
                                fault_code_q <= FC_NUM;
                            end else begin
                                rem_bytes_q   <= tb_init_w;
                                total_beats_q <= (tb_init_w[23:5] + {18'd0, |tb_init_w[4:0]});
                                beat_idx_q    <= 19'd0;
                                eff_lanes_q   <= (c_q >= 8'd12) ? 5'd12 : {1'b0, c_q[3:0]};
                                g0_mask_q     <= (c_q >= 8'd12) ? 12'hFFF : ((12'd1 << c_q[3:0]) - 12'd1);
                                state_q       <= ST_ND_ACQ;
                            end
                        end else if (mode_q == MODE_UP2X) begin
                            if ((c_q == 8'd0) || (c_q > 8'd128) || (cin_q != c_q) ||
                                (inh_q == 10'd0) || (inh_q > 10'd480) ||
                                (inw_q == 10'd0) || (inw_q > 10'd480) ||
                                (h_q != {inh_q[8:0], 1'b0}) || (w_q != {inw_q[8:0], 1'b0}) ||
                                (plane_q == 20'd0) || (plane_q > 20'd15360) ||
                                (src_a_q[4:0] != 5'd0) || (dst_q[4:0] != 5'd0)) begin
                                state_q      <= ST_FAULT;
                                fault_code_q <= FC_SHAPE;
                            end else begin
                                rem_bytes_q       <= tb_init_w;
                                up_rd_beats_rem_q <= (tb_init_w[23:5] + {18'd0, |tb_init_w[4:0]});
                                up_rd_addr_q      <= src_a_q;
                                up_has_beat_q     <= 1'b0;
                                up_rd_byte_q      <= 5'd0;
                                up_x_in_q         <= 10'd0;
                                up_w_out_q        <= wo_init_w;
                                up_ptr0_q         <= 24'd0;
                                up_ptr1_q         <= {13'd0, wo_init_w};
                                b0_mask_q         <= 32'd0;
                                b1_mask_q         <= 32'd0;
                                b0_pend_q         <= 1'b0;
                                b1_pend_q         <= 1'b0;
                                state_q           <= ST_UP_RUN;
                            end
                        end else if (mode_q == MODE_MEAN2) begin
                            if ((c_q != 8'd128) || (cin_q != 8'd128) ||
                                (h_q != 10'd1) || (w_q != 10'd40) ||
                                (inh_q != 10'd2) || (inw_q != 10'd40) ||
                                (src_a_q[4:0] != 5'd0) || (dst_q[4:0] != 5'd0)) begin
                                state_q      <= ST_FAULT;
                                fault_code_q <= FC_SHAPE;
                            end else begin
                                m2_grp_q          <= 4'd0;
                                m2_nch_q          <= 4'd12;
                                m2_beats_target_q <= 5'd30;
                                m2_beats_got_q    <= 5'd0;
                                m2_rd_req_step_q  <= 2'd0;
                                m2_sub_q          <= 3'd0;
                                m2_fe_start_q     <= 1'b1;
                                m2_in_valid_q     <= 1'b0;
                                m2_out_ready_q    <= 1'b1;
                                state_q           <= ST_M2_RD;
                            end
                        end else begin
                            state_q      <= ST_FAULT;
                            fault_code_q <= FC_SHAPE;
                        end
                    end

                    // ---------------- ADD session & loop
                    ST_ND_ACQ: begin
                        if (nd_owner_cmd_ready) begin
                            nd_owns_q <= 1'b1;
                            state_q   <= ST_ND_CTX;
                        end
                    end

                    ST_ND_CTX: begin
                        if (nd_ctx_ready) begin
                            add_rq_step_q <= 2'd0;
                            add_rd_step_q <= 2'd0;
                            state_q       <= ST_ADD_RD;
                        end
                    end

                    ST_ADD_RD: begin
                        if (rd_take) begin
                            if (add_rd_step_q == 2'd0) begin
                                buf_a_q       <= rd_data;
                                add_rd_step_q <= 2'd1;
                            end else if (add_rd_step_q == 2'd1) begin
                                buf_b_q       <= rd_data;
                                add_rd_step_q <= 2'd2;
                                buf_c_q       <= 256'd0;
                                nvalid_q      <= add_nvalid_w;
                                issue_pos_q   <= 6'd0;
                                ret_pos_q     <= 6'd0;
                                leg_q         <= 1'b0;
                                inflight_pairs_q <= 2'd0;
                                state_q       <= ST_ADD_RQ;
                            end
                        end
                    end

                    ST_ADD_RQ: begin
                        if (add_rq_req_valid && add_rq_req_ready) begin
                            prog_q <= 1'b1;
                            if (!leg_q) begin
                                leg_q <= 1'b1;
                            end else begin
                                leg_q       <= 1'b0;
                                tx_seq_q    <= tx_seq_q + 31'd1;
                                issue_pos_q <= (add_next_issue_w >= nvalid_q) ? nvalid_q : add_next_issue_w;
                            end
                        end
                        if (add_rq_rsp_valid && add_rq_rsp_ready) begin
                            prog_q <= 1'b1;
                            if (add_rq_rsp_metadata[129:128] == 2'd1) begin
                                a_scaled_q <= add_rq_rsp_payload;
                                a_err_q    <= add_rq_rsp_error;
                            end else if (add_rq_rsp_metadata[129:128] == 2'd2) begin
                                add_in_valid_q <= 1'b1;
                                add_in_b_q     <= add_rq_rsp_payload;
                                add_in_err_b_q <= add_rq_rsp_error;
                            end
                        end
                        if (add_out_valid_w) begin
                            if (|(add_out_err_w & g0_mask_q)) begin
                                state_q      <= ST_FAULT;
                                fault_code_q <= FC_NUM;
                            end else begin
                                for (seq_l = 0; seq_l < 12; seq_l = seq_l + 1) begin
                                    if ((seq_l[4:0] < eff_lanes_q) && ((ret_pos_q + seq_l[5:0]) < nvalid_q))
                                        buf_c_q[{(ret_pos_q[4:0] + seq_l[4:0]), 3'd0} +: 8] <= add_out_value_w[seq_l*8 +: 8];
                                end
                                ret_pos_q <= (ret_pos_q + {1'b0, eff_lanes_q} >= nvalid_q) ? nvalid_q : (ret_pos_q + {1'b0, eff_lanes_q});
                            end
                        end
                        inflight_pairs_q <= inflight_pairs_q + {1'b0, add_pair_issued_w} - {1'b0, add_pair_retired_w};

                        if (!add_out_valid_w || !(|(add_out_err_w & g0_mask_q))) begin
                            if ((issue_pos_q >= nvalid_q) && (ret_pos_q >= nvalid_q) &&
                                (inflight_pairs_q == 2'd0) && !add_in_valid_q && (nd_rq_credits_used == 3'd0)) begin
                                state_q <= ST_ADD_WR;
                            end
                        end
                    end

                    ST_ADD_WR: begin
                        if (!wr_hold_q && (wr_out_q < WR_LIM)) begin
                            wr_hold_q <= 1'b1;
                            wq_addr_q <= dst_q + {10'd0, beat_idx_q[16:0], 5'd0};
                            wq_data_q <= buf_c_q;
                            wq_mask_q <= (nvalid_q == 6'd32) ? 32'hFFFF_FFFF : ((32'd1 << nvalid_q[4:0]) - 32'd1);
                            wq_last_q <= 1'b1;
                            if ((beat_idx_q + 19'd1) < total_beats_q) begin
                                beat_idx_q    <= beat_idx_q + 19'd1;
                                rem_bytes_q   <= rem_bytes_q - 24'd32;
                                add_rq_step_q <= 2'd0;
                                add_rd_step_q <= 2'd0;
                                state_q       <= ST_ADD_RD;
                            end else begin
                                settle_q <= 1'b0;
                                state_q  <= ST_WAIT_WR;
                            end
                        end
                    end

                    // ---------------- UP2X streaming
                    ST_UP_RUN: begin
                        // Receive next input beat into buf_a_q when free
                        if (rd_take) begin
                            buf_a_q             <= rd_data;
                            up_has_beat_q       <= 1'b1;
                            up_rd_byte_q        <= 5'd0;
                            up_rd_valid_bytes_q <= (rem_bytes_q >= 24'd32) ? 6'd32 : rem_bytes_q[5:0];
                        end
                        // Feed one byte into eits_p10_upsample2x
                        if (up_in_valid_w && up_in_ready_w) begin
                            prog_q      <= 1'b1;
                            rem_bytes_q <= rem_bytes_q - 24'd1;
                            if (up_in_last_w)
                                up_x_in_q <= 10'd0;
                            else
                                up_x_in_q <= up_x_in_q + 10'd1;

                            if ({1'b0, up_rd_byte_q} + 6'd1 >= up_rd_valid_bytes_q)
                                up_has_beat_q <= 1'b0;
                            else
                                up_rd_byte_q <= up_rd_byte_q + 5'd1;
                        end
                        // Capture {even, odd} row pairs into beat0 (buf_b_q) and beat1 (buf_c_q)
                        if (up_out_valid_w && up_out_ready_w) begin
                            buf_b_q[{up_ptr0_q[4:1], 4'd0} +: 16]  <= up_out_data_w[15:0];
                            b0_mask_q[{up_ptr0_q[4:1], 1'b0} +: 2] <= 2'b11;
                            b0_addr_q                              <= dst_q[31:5] + {8'd0, up_ptr0_q[23:5]};
                            buf_c_q[{up_ptr1_q[4:1], 4'd0} +: 16]  <= up_out_data_w[31:16];
                            b1_mask_q[{up_ptr1_q[4:1], 1'b0} +: 2] <= 2'b11;
                            b1_addr_q                              <= dst_q[31:5] + {8'd0, up_ptr1_q[23:5]};

                            if ({1'b0, up_out_col_w[9:1]} == (inw_q - 10'd1)) begin
                                b0_pend_q <= 1'b1;
                                b1_pend_q <= 1'b1;
                                up_ptr0_q <= up_ptr0_q + 24'd2 + {13'd0, up_w_out_q};
                                up_ptr1_q <= up_ptr1_q + 24'd2 + {13'd0, up_w_out_q};
                            end else begin
                                b0_pend_q <= (up_ptr0_q[4:1] == 4'd15);
                                b1_pend_q <= (up_ptr1_q[4:1] == 4'd15);
                                up_ptr0_q <= up_ptr0_q + 24'd2;
                                up_ptr1_q <= up_ptr1_q + 24'd2;
                            end
                        end
                        // Flush pending beats to W2 (one 1-beat write per pending beat)
                        if (!wr_hold_q && (wr_out_q < WR_LIM)) begin
                            if (b0_pend_q) begin
                                wr_hold_q <= 1'b1;
                                wq_addr_q <= {b0_addr_q, 5'd0};
                                wq_data_q <= buf_b_q;
                                wq_mask_q <= b0_mask_q;
                                wq_last_q <= 1'b1;
                                b0_pend_q <= 1'b0;
                                b0_mask_q <= 32'd0;
                            end else if (b1_pend_q) begin
                                wr_hold_q <= 1'b1;
                                wq_addr_q <= {b1_addr_q, 5'd0};
                                wq_data_q <= buf_c_q;
                                wq_mask_q <= b1_mask_q;
                                wq_last_q <= 1'b1;
                                b1_pend_q <= 1'b0;
                                b1_mask_q <= 32'd0;
                            end
                        end
                        // Completion check when all input consumed, upsample2x drained, both beat buffers flushed
                        if ((rem_bytes_q == 24'd0) && !up_has_beat_q && !up_out_valid_w && !b0_pend_q && !b1_pend_q && !wr_hold_q) begin
                            settle_q <= 1'b0;
                            state_q  <= ST_WAIT_WR;
                        end
                    end

                    // ---------------- MEAN2 per-group read -> frontend -> m2_ram -> write
                    ST_M2_RD: begin
                        if (m2_sub_q == 3'd0) begin
                            if (rd_take) begin
                                buf_a_q  <= rd_data;
                                m2_byte_q <= 6'd0;
                                m2_sub_q  <= 3'd1;
                            end
                        end else begin
                            // Write 32 bytes from buf_a_q sequentially into m2_ram[beat*32 + byte]
                            m2_ram_we_q    <= 1'b1;
                            m2_ram_waddr_q <= {1'b0, m2_beats_got_q, m2_byte_q[4:0]};
                            m2_ram_wdata_q <= buf_a_q[{m2_byte_q[4:0], 3'd0} +: 8];
                            if (m2_byte_q[4:0] == 5'd31) begin
                                m2_sub_q <= 3'd0;
                                if ((m2_beats_got_q + 5'd1) == m2_beats_target_q) begin
                                    // Start feeding col 0..39 for this group
                                    m2_col_q  <= 6'd0;
                                    m2_samp_q <= 1'b0;
                                    m2_lane_q <= 4'd0;
                                    m2_sub_q  <= 3'd0;
                                    state_q   <= ST_M2_FE;
                                end else begin
                                    m2_beats_got_q <= m2_beats_got_q + 5'd1;
                                end
                            end else begin
                                m2_byte_q <= m2_byte_q + 6'd1;
                            end
                        end
                    end

                    ST_M2_FE: begin
                        // Capture frontend outputs cleanly and check for negative-sample error/fault
                        if (m2_fe_fault_w || (m2_out_valid_w && (|(m2_out_error_w & m2_out_mask_w)))) begin
                            state_q      <= ST_FAULT;
                            fault_code_q <= FC_NUM;
                        end else begin
                            case (m2_sub_q)
                                3'd0: begin // Issue read address to m2_ram: lane*80 + samp*40 + col
                                    m2_ram_raddr_q <= m2_ra_w;
                                    m2_sub_q       <= 3'd1;
                                end
                                3'd1: begin // 1-cycle BSRAM read latency wait
                                    m2_sub_q <= 3'd2;
                                end
                                3'd2: begin
                                    m2_in_data_q[{m2_lane_q, 3'd0} +: 8] <= m2_ram_rdata_q;
                                    if ((m2_lane_q + 4'd1) == m2_nch_q) begin
                                        if (m2_nch_q == 4'd8)
                                            m2_in_data_q[95:64] <= 32'd0;
                                        m2_in_valid_q <= 1'b1;
                                        m2_sub_q      <= 3'd3;
                                    end else begin
                                        m2_lane_q <= m2_lane_q + 4'd1;
                                        m2_sub_q  <= 3'd0;
                                    end
                                end
                                3'd3: begin // Wait m2_in_valid & m2_in_ready
                                    if (m2_in_valid_q && m2_in_ready_w) begin
                                        m2_in_valid_q <= 1'b0;
                                        if (!m2_samp_q) begin
                                            m2_samp_q <= 1'b1;
                                            m2_lane_q <= 4'd0;
                                            m2_sub_q  <= 3'd0;
                                        end else begin
                                            m2_sub_q <= 3'd4;
                                        end
                                    end
                                end
                                3'd4: begin // Wait m2_out_valid_w for this column
                                    if (m2_out_valid_w && m2_out_ready_q) begin
                                        m2_cap_q       <= m2_out_data_w;
                                        m2_cap_col_q   <= m2_out_col_w;
                                        m2_out_ready_q <= 1'b0;
                                        m2_lane_q      <= 4'd0;
                                        m2_sub_q       <= 3'd5;
                                    end
                                end
                                3'd5: begin // Write m2_nch bytes of m2_cap_q to m2_ram[1024 + lane*40 + col]
                                    m2_ram_we_q    <= 1'b1;
                                    m2_ram_waddr_q <= 11'd1024 + ({7'd0, m2_lane_q} * 11'd40) + {5'd0, m2_cap_col_q};
                                    m2_ram_wdata_q <= m2_cap_q[{m2_lane_q, 3'd0} +: 8];
                                    if ((m2_lane_q + 4'd1) == m2_nch_q) begin
                                        m2_out_ready_q <= 1'b1;
                                        if (m2_col_q == 6'd39) begin
                                            // Ready to flush output burst for this group
                                            m2_beat_q          <= 5'd0;
                                            m2_byte_q          <= 6'd0;
                                            m2_beats_target_q  <= (m2_grp_q == 4'd10) ? 5'd10 : 5'd15;
                                            m2_sub_q           <= 3'd0;
                                            state_q            <= ST_M2_WR;
                                        end else begin
                                            m2_col_q  <= m2_col_q + 6'd1;
                                            m2_samp_q <= 1'b0;
                                            m2_lane_q <= 4'd0;
                                            m2_sub_q  <= 3'd0;
                                        end
                                    end else begin
                                        m2_lane_q <= m2_lane_q + 4'd1;
                                    end
                                end
                                default: m2_sub_q <= 3'd0;
                            endcase
                        end
                    end

                    ST_M2_WR: begin
                        case (m2_sub_q)
                            3'd0: begin // Issue read address 1024 + m2_beat_q*32 + m2_byte_q[4:0]
                                m2_ram_raddr_q <= 11'd1024 + {1'b0, m2_beat_q, m2_byte_q[4:0]};
                                m2_sub_q       <= 3'd1;
                            end
                            3'd1: begin
                                m2_sub_q <= 3'd2;
                            end
                            3'd2: begin
                                buf_c_q[{m2_byte_q[4:0], 3'd0} +: 8] <= m2_ram_rdata_q;
                                if (m2_byte_q[4:0] == 5'd31) begin
                                    m2_sub_q <= 3'd3;
                                end else begin
                                    m2_byte_q <= m2_byte_q + 6'd1;
                                    m2_sub_q  <= 3'd0;
                                end
                            end
                            3'd3: begin // Push beat into W2 burst (15 or 10 beats in 1 burst)
                                if (!wr_hold_q && ((m2_beat_q != 5'd0) || (wr_out_q < WR_LIM))) begin
                                    wr_hold_q <= 1'b1;
                                    wq_addr_q <= dst_q + ({28'd0, m2_grp_q} * 32'd480) + {22'd0, m2_beat_q, 5'd0};
                                    wq_data_q <= buf_c_q;
                                    wq_mask_q <= 32'hFFFF_FFFF;
                                    wq_last_q <= ((m2_beat_q + 5'd1) == m2_beats_target_q);
                                    if ((m2_beat_q + 5'd1) == m2_beats_target_q) begin
                                        if (m2_grp_q == 4'd10) begin
                                            settle_q <= 1'b0;
                                            state_q  <= ST_WAIT_WR;
                                        end else begin
                                            m2_grp_q          <= m2_grp_q + 4'd1;
                                            m2_nch_q          <= ((m2_grp_q + 4'd1) == 4'd10) ? 4'd8 : 4'd12;
                                            m2_beats_target_q <= ((m2_grp_q + 4'd1) == 4'd10) ? 5'd20 : 5'd30;
                                            m2_beats_got_q    <= 5'd0;
                                            m2_rd_req_step_q  <= 2'd0;
                                            m2_sub_q          <= 3'd0;
                                            state_q           <= ST_M2_RD;
                                        end
                                    end else begin
                                        m2_beat_q <= m2_beat_q + 5'd1;
                                        m2_byte_q <= 6'd0;
                                        m2_sub_q  <= 3'd0;
                                    end
                                end
                            end
                            default: m2_sub_q <= 3'd0;
                        endcase
                    end

                    // ---------------- Wait for all outstanding DDR writes & settle wr_err
                    ST_WAIT_WR: begin
                        if (!wr_hold_q && (wr_out_q == 2'd0)) begin
                            if (!settle_q) begin
                                settle_q <= 1'b1;
                            end else begin
                                if (mode_q == MODE_ADD)
                                    state_q <= ST_ND_REL;
                                else
                                    state_q <= ST_DONE;
                            end
                        end else begin
                            settle_q <= 1'b0;
                        end
                    end

                    ST_ND_REL: begin
                        if (nd_owner_cmd_valid && nd_owner_cmd_ready) begin
                            nd_owns_q <= 1'b0;
                            state_q   <= ST_DONE;
                        end
                    end

                    ST_DONE: begin
                        if (ext_done_ready)
                            state_q <= ST_IDLE;
                    end

                    ST_FAULT: begin
                        // Sticky fault until rst_n == 0
                    end

                    default: state_q <= ST_IDLE;
                endcase
            end
        end
    end

endmodule
