// eits_p10_tensor_writer - Phase 12 tensor writer (RTL Plan P12-06, contract S3.4 / S3.5 / S5.5).
//
// After the output store region of one tile command was SEALed this block
//   (S8,   tw_fmt = 0) drains the typed region (<= 128 pixels x 12 lanes) and writes the 12 channel
//                      planes into the destination tensor in DDR (CHW, 1 byte per element, byte masks),
//   (HEAD, tw_fmt = 1) drains the S32 lanes and gives them to eits_p10_head_writer (u_hw), which writes
//                      one head record v2 into the output ring (Spec D.8 / CR-P0-09),
// and produces the RETIRE certificate (useful bytes counted from the actual drain responses) only after
// every DDR write was acknowledged (HEAD: after the record was committed).
//
// Drain.  drain_valid/drain_local_pixel/drain_tag are presented in raster order (tag = tw_drain_tag_base+i,
// identity = tw_id_*, descriptor tag = tw_claim_tag, target = {0, tw_region}); every response is popped
// (1 pixel/cycle sustained: the store gives 3 credits).  drain_valid is low before tw_done, as the store's
// RELEASE requires.  Each response is checked (target, local pixel order, lane mask == tw_lane_mask,
// format) -> FAULT 0x0B on a mismatch.  The lane mask must be a non-empty prefix mask.
//
// S8 data path.  Pixel i of the tile has x = i mod tw, row yy = i / tw and in-plane offset
// rsp_global_pixel = (ty+yy)*W + tx + x (the store's own bookkeeping, tile-row stride W).  The lane bytes
// of a pixel (rsp_payload[32*l +: 8]) are written into column x of a 16-column x 12-lane staging row; when
// the row is complete (x = tw-1) it is copied into a shadow bank (so the next row drains while this one
// flushes) and flushed lane by lane: one 12:1 lane select, one 16-byte rotator, one beat register.
// Lane l (channel 12*group + l) of row yy goes to byte address
//        A = tw_dst_base + (12*group + l)*H*W + rsp_global_pixel(first pixel of the row)
// in 1 beat (A & ~31, mask = tw bytes at offset A & 31) or 2 beats (A & ~31 and +32 when offset + tw > 32;
// 5.4 % of the real segments).  Both beats carry the same 256-bit word {R,R}: R is the 16-byte segment
// rotated left by (A & 15) bytes, so byte p of a beat holds segment byte (p - o) mod 16 and the byte mask
// selects exactly the bytes of the segment.  Mask polarity: 1 = write (byte enable).  H*W is computed
// once per node (cached by H,W) with a serial multiplier; 12*group*H*W + tw_dst_base is computed per job
// while the first row drains.
//
// HEAD data path.  The 12 lane words (32 bit, little endian) of each pixel, lanes 0..live-1, are packed in
// element order (pixel raster, lane inside the pixel) into 256-bit beats by a word funnel (12 words shifted
// by the fill count into a one-beat accumulator, at most two beats per pixel, one beat per cycle) and
// handed to u_hw as tile_valid/tile_ready/tile_data/tile_last (zero padded last beat).  The head
// descriptor (model, frame_id, node, group, flags, C/H/W, tile_y/x, byte_len = pixels*live*4) goes to u_hw
// at job start.  Ring pointers, ACK, wd_limit and the ring-full wait belong to u_hw.  The funnel relies on
// the store returning zero in the lanes outside the mask (eits_output_store_core: payload = mask ? value : 0).
//
// DDR writer W0 (tensor beats): single-beat requests (wq_last_w0 = 1), wq_mask_w0 byte enable (1 = write),
// at most MAX_OUT unacknowledged requests, registered outputs, wr_done_w0 = one pulse per request.
// DDR writer W1 (head record): see eits_p10_head_writer.
// Faults (sticky until rst_n = dp reset; after a fault nothing more is issued):
//   0x02 job shape (pixels/tw/th/mask/group/H/W), 0x07 wr_err or no ack for DMA_TIMEOUT cycles (W0),
//   0x0B response mismatch / unexpected response, plus u_hw faults (0x07 W1 error/timeout, 0x08 size,
//   ring-full wait beyond wd_limit).
// progress: one pulse per unit of real work (drain issue, response, DDR beat, DDR ack) plus the u_hw
// heartbeat while the ring is full.  Reset: control state only; data registers (banks, funnel) are never
// reset.  Synthesis: no latches, no # delays, no memories (explicit flip-flop banks).
module eits_p10_tensor_writer #(
    parameter [31:0] RING_SIZE   = 32'h0010_0000,   // output ring, power of two >= 8192
    parameter [31:0] DMA_TIMEOUT = 32'd1024,        // cycles without a W0 ack -> 0x07
    parameter [5:0]  MAX_OUT     = 6'd32            // max unacknowledged W0 requests (1..62)
) (
    input  wire         clk,
    input  wire         rst_n,

    // ---------------------------------------------------------------- job (node_exec -> writer)
    input  wire         tw_req_valid,
    output wire         tw_req_ready,
    input  wire         tw_fmt,                   // 0 S8, 1 S32 HEAD
    input  wire         tw_region,                // output store typed region 0/1
    input  wire [8:0]   tw_pixels,
    input  wire [3:0]   tw_th,
    input  wire [4:0]   tw_tw,
    input  wire [15:0]  tw_ty,
    input  wire [15:0]  tw_tx,
    input  wire [15:0]  tw_H,
    input  wire [15:0]  tw_W,
    input  wire [7:0]   tw_C,
    input  wire [3:0]   tw_group,
    input  wire [11:0]  tw_lane_mask,
    input  wire [31:0]  tw_dst_base,
    input  wire [31:0]  tw_claim_tag,
    input  wire [31:0]  tw_drain_tag_base,
    input  wire [63:0]  tw_id_lease,
    input  wire [63:0]  tw_id_job,
    input  wire [31:0]  tw_id_corr,
    input  wire [1:0]   tw_model,                 // HEAD record fields
    input  wire [15:0]  tw_frame_id,
    input  wire [7:0]   tw_node,
    input  wire [7:0]   tw_hflags,                // bit0 LAST, bit1 FIRST
    output wire         tw_done_valid,
    input  wire         tw_done_ready,
    output wire [31:0]  tw_done_useful_bytes,
    output wire         tw_done_error,

    // ---------------------------------------------------------------- output store drain port
    output wire [1:0]   drain_target,
    output wire [63:0]  drain_lease,
    output wire [63:0]  drain_job,
    output wire [31:0]  drain_bank_corr,
    output wire [31:0]  drain_descriptor_tag,
    output wire         drain_valid,
    output wire [7:0]   drain_local_pixel,
    output wire [31:0]  drain_tag,
    input  wire         drain_ready,
    input  wire         rsp_valid,
    output wire         rsp_ready,
    input  wire [1:0]   rsp_target,
    input  wire [63:0]  rsp_lease,
    input  wire [63:0]  rsp_job,
    input  wire [31:0]  rsp_bank_corr,
    input  wire [31:0]  rsp_descriptor_tag,
    input  wire [31:0]  rsp_tag,
    input  wire [1:0]   rsp_format,
    input  wire [11:0]  rsp_lane_mask,
    input  wire [7:0]   rsp_local_pixel,
    input  wire [15:0]  rsp_global_pixel,
    input  wire [383:0] rsp_payload,

    // ---------------------------------------------------------------- DDR writer W0 (tensor beats)
    output wire         wq_valid_w0,
    input  wire         wq_ready_w0,
    output wire [31:0]  wq_addr_w0,
    output wire [255:0] wq_data_w0,
    output wire [31:0]  wq_mask_w0,
    output wire         wq_last_w0,
    input  wire         wr_done_w0,
    input  wire         wr_err_w0,

    // ---------------------------------------------------------------- DDR writer W1 (head records)
    output wire         wq_valid_w1,
    input  wire         wq_ready_w1,
    output wire [31:0]  wq_addr_w1,
    output wire [255:0] wq_data_w1,
    output wire [31:0]  wq_mask_w1,
    output wire         wq_last_w1,
    input  wire         wr_done_w1,
    input  wire         wr_err_w1,

    // ---------------------------------------------------------------- output ring (T-04 register block)
    input  wire [31:0]  ring_base,
    input  wire         ack_valid,
    input  wire [31:0]  ack_len,
    output wire [31:0]  wr_ptr,
    output wire [31:0]  rd_ptr,
    output wire [31:0]  free_bytes,
    input  wire [31:0]  wd_limit,
    output wire         head_commit_valid,
    output wire [31:0]  head_commit_addr,
    output wire [31:0]  head_commit_len,

    output wire         fault,
    output wire [7:0]   fault_code,
    output wire         progress,
    output wire         busy
);
    localparam [1:0] T_IDLE = 2'd0, T_RUN = 2'd1, T_DONE = 2'd2, T_FAULT = 2'd3;
    localparam integer TOW   = $clog2(DMA_TIMEOUT) + 1;          // width of the write-ack timeout counter
    localparam [2:0] SU_IDLE = 3'd0, SU_P = 3'd1, SU_Q = 3'd2, SU_B = 3'd3, SU_DONE = 3'd4;

    // ------------------------------------------------------------------ helper functions
    function [3:0] popcnt12;
        input [11:0] m;
        integer      k;
        reg [3:0]    n;
        begin
            n = 4'd0;
            for (k = 0; k < 12; k = k + 1) n = n + {3'd0, m[k]};
            popcnt12 = n;
        end
    endfunction

    // ------------------------------------------------------------------ job registers
    reg [1:0]   st_q;
    reg         j_fmt_q, j_region_q;
    reg [7:0]   j_pixels_q;
    reg [4:0]   j_tw_q;
    reg [11:0]  j_mask_q;
    reg [3:0]   j_live_q;
    reg [3:0]   j_group_q;
    reg [31:0]  j_base_q;
    reg [31:0]  j_dtag_q;
    reg [63:0]  j_lease_q, j_job_q;
    reg [31:0]  j_corr_q;
    reg [15:0]  j_h_q, j_w_q, j_ty_q, j_tx_q;
    reg [7:0]   j_c_q, j_node_q;
    reg [1:0]   j_hflags_q;                        // bit0 LAST, bit1 FIRST (bits 7:2 of the record flags are 0)
    reg [1:0]   j_model_q;
    reg [15:0]  j_frame_q;
    reg [15:0]  j_tmask_q;                         // (1 << tw) - 1
    reg [12:0]  j_blen_q;                          // HEAD byte_len = pixels * live * 4

    reg         fault_q;
    reg [7:0]   fcode_q;
    reg         progress_q;
    reg [12:0]  useful_q;

    // ------------------------------------------------------------------ job accept / shape check
    wire        job_idle = (st_q == T_IDLE) && !fault_q;
    assign tw_req_ready = job_idle;
    wire        job_acc = tw_req_valid && job_idle;
    wire [3:0]  live_in = popcnt12(tw_lane_mask);
    wire [11:0] mask_p1 = tw_lane_mask + 12'd1;
    wire        mask_ok = (tw_lane_mask != 12'd0) && ((tw_lane_mask & mask_p1) == 12'd0);
    wire [8:0]  px_chk  = (tw_th[0] ? {4'd0, tw_tw}       : 9'd0)
                        + (tw_th[1] ? {3'd0, tw_tw, 1'b0} : 9'd0)
                        + (tw_th[2] ? {2'd0, tw_tw, 2'b0} : 9'd0)
                        + (tw_th[3] ? {1'd0, tw_tw, 3'b0} : 9'd0);
    wire        shape_ok = mask_ok && (tw_pixels != 9'd0) && (tw_pixels <= 9'd128) &&
                           (tw_tw != 5'd0) && (tw_tw <= 5'd16) && (tw_th != 4'd0) && (tw_th <= 4'd8) &&
                           (px_chk == tw_pixels) && (tw_group <= 4'd10) &&
                           (tw_H != 16'd0) && (tw_W != 16'd0);
    wire        job_go  = job_acc && shape_ok;
    wire [15:0] tmask_in = (16'd1 << tw_tw) - 16'd1;
    wire [10:0] pxl_in  = tw_pixels * {7'd0, live_in};

    // ------------------------------------------------------------------ drain issue / response intake
    reg         dr_v_q;
    reg [7:0]   dr_idx_q;
    reg [31:0]  dr_tag_q;
    reg [7:0]   resp_q;                            // responses taken
    wire        dr_fire = dr_v_q && drain_ready;
    assign drain_target         = {1'b0, j_region_q};
    assign drain_lease          = j_lease_q;
    assign drain_job            = j_job_q;
    assign drain_bank_corr      = j_corr_q;
    assign drain_descriptor_tag = j_dtag_q;
    assign drain_valid          = dr_v_q;
    assign drain_local_pixel    = dr_idx_q;
    assign drain_tag            = dr_tag_q;

    wire        job_run   = (st_q == T_RUN);
    wire        all_taken = (resp_q == j_pixels_q);

    // ------------------------------------------------------------------ S8: staging / shadow / flush
    localparam [1:0] FL_IDLE = 2'd0, FL_EMIT = 2'd1, FL_RD0 = 2'd2, FL_GATH = 2'd3;
    reg  [3:0]   px_x_q;                           // column of the next pixel
    reg          stg_pend_q;                       // a complete row waits in the staging bank
    reg  [15:0]  stg_gp_q;                         // rsp_global_pixel of the first pixel of the staged row
    reg          fl_act_q;                         // flush engine owns the staging RAM
    reg  [3:0]   fl_lane_q;
    reg  [2:0]   fl_sub_q;                         // 0..5 index into the 6 shift registers
    reg  [1:0]   fl_st_q;
    (* syn_preserve = 1 *) reg fl_gath_01_q, fl_gath_23_q, fl_gath_45_q;
    reg  [3:0]   fl_col_q;
    reg  [3:0]   fl_rem_q;
    reg  [127:0] fl_seg0_q, fl_seg1_q, fl_seg2_q, fl_seg3_q, fl_seg4_q, fl_seg5_q;
    reg  [31:0]  lane_addr_q;
    reg          addr_rdy_q;
    wire         copy_start = stg_pend_q && !fl_act_q && addr_rdy_q;
    wire         s8_ready   = job_run && !j_fmt_q && !fault_q && !all_taken &&
                              !stg_pend_q && !fl_act_q;

    // ------------------------------------------------------------------ HEAD funnel (serialized word-by-word)
    // S8 (j_fmt_q==0) and HEAD (j_fmt_q==1) are strictly mutually exclusive per job:
    // alias pk_sh_q (384b) onto {fl_seg2_q, fl_seg1_q, fl_seg0_q} and
    // pk_acc_q (224b) onto {fl_seg4_q[95:0], fl_seg3_q}, reclaiming 608 FFs at 0 cycle cost.
    wire [223:0] pk_acc_q = {fl_seg4_q[95:0], fl_seg3_q};
    wire [383:0] pk_sh_q  = {fl_seg2_q, fl_seg1_q, fl_seg0_q};
    reg  [3:0]   pk_widx_q;
    reg  [3:0]   pk_rem_q;
    reg          pk_last_px_q;
    reg  [2:0]   pk_r_q;                           // words in pk_acc_q (0..7)
    reg          pk_flush_q;                       // residue of the last pixel waits to be flushed
    reg          tb_v_q;
    reg  [255:0] tb_d_q;
    reg          tb_l_q;
    wire [511:0] pk_sh_pad_w = {128'd0, pk_sh_q};
    wire [31:0]  pk_word_w   = pk_sh_pad_w[{pk_widx_q, 5'd0} +: 32];
    wire         tile_ready;
    wire         tb_free  = !tb_v_q || tile_ready;
    wire         pk_busy  = (pk_rem_q != 4'd0);
    wire         last_px  = (resp_q + 8'd1 == j_pixels_q);
    wire         hd_act   = job_run && j_fmt_q && !fault_q && !pk_flush_q && !all_taken;
    wire         hd_take  = hd_act && !pk_busy;
    wire         hd_adv   = hd_take && rsp_valid;               // pixel latched into pk_sh_q
    wire         pk_step  = pk_busy && !fault_q && ((pk_r_q != 3'd7) || tb_free);
    wire         hd_emit  = pk_step && (pk_r_q == 3'd7);
    wire         fl_emit  = pk_flush_q && tb_free && !fault_q;
    assign rsp_ready = (s8_ready || hd_take || (!job_run && !fault_q)) && !(job_run && all_taken);
    wire         rsp_take = rsp_valid && rsp_ready && job_run;
    wire         s8_take  = rsp_take && !j_fmt_q;
    wire         rsp_bad  = rsp_take &&
                            ((rsp_target != {1'b0, j_region_q}) || (rsp_local_pixel != resp_q) ||
                             (rsp_lane_mask != j_mask_q) || (rsp_format != {1'b0, j_fmt_q}));
    wire         rsp_stray = rsp_valid && (!job_run || all_taken);

    // pixel bytes of the 12 lanes (S8: low byte of each 32-bit lane word)
    wire [95:0] pix_bytes = {rsp_payload[352 +: 8], rsp_payload[320 +: 8], rsp_payload[288 +: 8],
                             rsp_payload[256 +: 8], rsp_payload[224 +: 8], rsp_payload[192 +: 8],
                             rsp_payload[160 +: 8], rsp_payload[128 +: 8], rsp_payload[ 96 +: 8],
                             rsp_payload[ 64 +: 8], rsp_payload[ 32 +: 8], rsp_payload[  0 +: 8]};

    // staging bank: Single-Port SP BSRAM for upper 6 lanes (16 columns x 48 bit -> 2 x SP)
    (* syn_ramstyle = "block_ram" *) reg [47:0] stg_ram [0:15];
    reg  [47:0]  stg_rdata_q;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [4:0]   tw_m1_w        = j_tw_q - 5'd1;
    /* verilator lint_on UNUSEDSIGNAL */
    wire [3:0]   stg_ram_addr_w = s8_take ? px_x_q : fl_col_q;
    always @(posedge clk) begin
        if (s8_take) stg_ram[stg_ram_addr_w] <= pix_bytes[95:48];
        else         stg_rdata_q             <= stg_ram[stg_ram_addr_w];
    end

    // stage A (one lane segment) and W0 output register
    reg          a_v_q;
    reg          a_ph_q;
    reg          a_two_q;
    reg  [127:0] a_seg_q;
    reg  [31:0]  a_addr_q;
    reg  [3:0]   a_q4_q;
    reg          w0_v_q;
    reg  [31:0]  w0_a_q;
    reg  [127:0] w0_r_q;
    reg  [31:0]  w0_m_q;
    reg  [5:0]   w0_out_q;
    reg  [TOW-1:0] w0_to_q;

    wire [5:0]   w0_eff    = w0_out_q + {5'd0, w0_v_q};
    wire         out_ok    = (!w0_v_q || wq_ready_w0) && (w0_eff < MAX_OUT) && !fault_q;
    wire         a_consume = a_v_q && out_ok && (a_ph_q || !a_two_q);
    wire         a_free    = !a_v_q || a_consume;
    wire         cap       = fl_act_q && (fl_st_q == FL_EMIT) && a_free && !fault_q;
    wire         cap_last  = cap && ({1'b0, fl_lane_q} + 5'd1 == {1'b0, j_live_q});
    wire         cap_half  = cap && !cap_last && (fl_sub_q == 3'd5);
    wire         w0_load   = a_v_q && out_ok;
    wire         w0_acc    = w0_v_q && wq_ready_w0;

    reg [127:0]  fl_cur_seg_w;
    always @* begin
        case (fl_sub_q)
            3'd0:    fl_cur_seg_w = fl_seg0_q;
            3'd1:    fl_cur_seg_w = fl_seg1_q;
            3'd2:    fl_cur_seg_w = fl_seg2_q;
            3'd3:    fl_cur_seg_w = fl_seg3_q;
            3'd4:    fl_cur_seg_w = fl_seg4_q;
            default: fl_cur_seg_w = fl_seg5_q;
        endcase
    end

    // rotate the 16-byte segment left by (A & 15) + tw bytes (pixels are right-aligned in fl_seg*_q)
    wire [3:0]   a_q4  = a_q4_q;
    wire [127:0] rot0  = a_q4[0] ? {a_seg_q[119:0], a_seg_q[127:120]} : a_seg_q;
    wire [127:0] rot1  = a_q4[1] ? {rot0[111:0], rot0[127:112]} : rot0;
    wire [127:0] rot2  = a_q4[2] ? {rot1[95:0],  rot1[127:96]}  : rot1;
    wire [127:0] rot3  = a_q4[3] ? {rot2[63:0],  rot2[127:64]}  : rot2;
    wire [47:0]  m48   = {32'd0, j_tmask_q} << a_addr_q[4:0];
    wire [31:0]  beat_mask = a_ph_q ? {16'd0, m48[47:32]} : m48[31:0];
    wire [31:0]  beat_addr = {a_addr_q[31:5] + {26'd0, a_ph_q}, 5'd0};
    wire [5:0]   cap_two_sum = {1'b0, lane_addr_q[4:0]} + {1'b0, j_tw_q};     // offset + tw (<= 47)
    wire         cap_two   = cap_two_sum > 6'd32;

    assign wq_valid_w0 = w0_v_q;
    assign wq_addr_w0  = w0_a_q;
    assign wq_data_w0  = {w0_r_q, w0_r_q};
    assign wq_mask_w0  = w0_m_q;
    assign wq_last_w0  = 1'b1;

    // ------------------------------------------------------------------ S8 address set-up (serial multiplier)
    reg  [2:0]   su_q;
    reg  [31:0]  su_a_q, su_acc_q, p_q, base12_q;
    reg  [15:0]  su_b_q;
    reg  [15:0]  pc_h_q, pc_w_q;
    reg          pc_v_q;
    wire [6:0]   g12_in = {tw_group, 3'b000} + {1'b0, tw_group, 2'b00};
    wire [6:0]   g12_j  = {j_group_q, 3'b000} + {1'b0, j_group_q, 2'b00};
    wire         pc_hit = pc_v_q && (tw_H == pc_h_q) && (tw_W == pc_w_q);
    wire [31:0]  su_sum = su_acc_q + ((su_q == SU_B) ? j_base_q : su_a_q);

    // ------------------------------------------------------------------ HEAD descriptor / writer
    reg          hd_v_q;
    wire         hd_ready;
    wire         hw_commit;
    wire         hw_fault;
    wire [7:0]   hw_fcode;
    wire         hw_progress;
    wire         hw_busy;

    eits_p10_head_writer #(.RING_SIZE(RING_SIZE), .DMA_TIMEOUT(DMA_TIMEOUT), .MAX_OUT(MAX_OUT)) u_hw (
        .clk(clk), .rst_n(rst_n),
        .ring_base(ring_base), .ack_valid(ack_valid), .ack_len(ack_len),
        .wr_ptr(wr_ptr), .rd_ptr(rd_ptr), .free_bytes(free_bytes), .wd_limit(wd_limit),
        .head_valid(hd_v_q), .head_ready(hd_ready),
        .head_model({6'd0, j_model_q}), .head_frame_id(j_frame_q), .head_node_id(j_node_q),
        .head_group({4'd0, j_group_q}), .head_flags({6'd0, j_hflags_q}),
        .head_c({8'd0, j_c_q}), .head_h(j_h_q), .head_w(j_w_q),
        .head_tile_y(j_ty_q), .head_tile_x(j_tx_q), .head_byte_len({19'd0, j_blen_q}),
        .tile_valid(tb_v_q), .tile_ready(tile_ready), .tile_data(tb_d_q), .tile_last(tb_l_q),
        .wq_valid(wq_valid_w1), .wq_ready(wq_ready_w1), .wq_addr(wq_addr_w1), .wq_data(wq_data_w1),
        .wq_mask(wq_mask_w1), .wq_last(wq_last_w1), .wr_done(wr_done_w1), .wr_err(wr_err_w1),
        .commit_valid(hw_commit), .commit_addr(head_commit_addr), .commit_len(head_commit_len),
        .fault(hw_fault), .fault_code(hw_fcode), .progress(hw_progress), .busy(hw_busy)
    );
    assign head_commit_valid = hw_commit;

    // ------------------------------------------------------------------ done / faults
    wire s8_idle_all = all_taken && !stg_pend_q && !fl_act_q && !a_v_q && !w0_v_q && (w0_out_q == 6'd0);
    wire job_fin     = job_run && (j_fmt_q ? hw_commit : s8_idle_all);
    wire ev_shape    = job_acc && !shape_ok;
    wire ev_w0       = wr_err_w0 || (((w0_out_q != 6'd0) || w0_v_q) && ({{(32-TOW){1'b0}}, w0_to_q} >= DMA_TIMEOUT));
    wire ev_rsp      = rsp_bad || rsp_stray;
    wire flt_ev      = !fault_q && (ev_shape || ev_w0 || ev_rsp || hw_fault);
    wire [7:0] flt_code = hw_fault ? hw_fcode : ev_w0 ? 8'h07 : ev_rsp ? 8'h0B : 8'h02;

    assign tw_done_valid        = (st_q == T_DONE);
    assign tw_done_useful_bytes = {19'd0, useful_q};
    assign tw_done_error        = fault_q;
    assign fault      = fault_q;
    assign fault_code = fcode_q;
    assign progress   = progress_q | hw_progress;
    assign busy       = (st_q == T_RUN) || (st_q == T_DONE) || hw_busy || w0_v_q || (w0_out_q != 6'd0);

    (* syn_preserve = 1 *) reg tw_idle_d1_q, tw_idle_d2_q, tw_idle_d3_q;
    (* syn_preserve = 1 *) reg pk_r7_d1_q,   pk_r7_d2_q,   pk_r7_d3_q;
    (* syn_preserve = 1 *) reg pk_busy_d1_q, pk_busy_d2_q, pk_busy_d3_q;
    // ------------------------------------------------------------------ control
    always @(posedge clk) begin
        if (!rst_n) begin
            st_q       <= T_IDLE;
            tw_idle_d1_q <= 1'b1; tw_idle_d2_q <= 1'b1; tw_idle_d3_q <= 1'b1;
            pk_r7_d1_q   <= 1'b0; pk_r7_d2_q   <= 1'b0; pk_r7_d3_q   <= 1'b0;
            pk_busy_d1_q <= 1'b0; pk_busy_d2_q <= 1'b0; pk_busy_d3_q <= 1'b0;
            fault_q    <= 1'b0;
            fcode_q    <= 8'd0;
            progress_q <= 1'b0;
            dr_v_q     <= 1'b0;
            resp_q     <= 8'd0;
            px_x_q     <= 4'd0;
            stg_pend_q <= 1'b0;
            fl_act_q   <= 1'b0;
            fl_st_q    <= FL_IDLE;
            fl_gath_01_q <= 1'b0; fl_gath_23_q <= 1'b0; fl_gath_45_q <= 1'b0;
            a_v_q      <= 1'b0;
            a_ph_q     <= 1'b0;
            w0_v_q     <= 1'b0;
            w0_out_q   <= 6'd0;
            w0_to_q    <= {TOW{1'b0}};
            hd_v_q       <= 1'b0;
            pk_r_q       <= 3'd0;
            pk_rem_q     <= 4'd0;
            pk_last_px_q <= 1'b0;
            pk_flush_q   <= 1'b0;
            tb_v_q       <= 1'b0;
        end else begin
            progress_q <= dr_fire || rsp_take || w0_acc || wr_done_w0;

            // ---- W0 write bookkeeping
            if (w0_acc) w0_v_q <= 1'b0;
            if (w0_acc && !wr_done_w0) w0_out_q <= w0_out_q + 6'd1;
            else if (!w0_acc && wr_done_w0 && (w0_out_q != 6'd0)) w0_out_q <= w0_out_q - 6'd1;
            if (wr_done_w0 || ((w0_out_q == 6'd0) && !w0_v_q)) w0_to_q <= {TOW{1'b0}};
            else w0_to_q <= w0_to_q + 1'b1;

            if (flt_ev) begin
                fault_q    <= 1'b1;
                fcode_q    <= flt_code;
                st_q       <= T_FAULT;
                tw_idle_d1_q <= 1'b0; tw_idle_d2_q <= 1'b0; tw_idle_d3_q <= 1'b0;
                pk_busy_d1_q <= 1'b0; pk_busy_d2_q <= 1'b0; pk_busy_d3_q <= 1'b0;
                dr_v_q     <= 1'b0;
                w0_v_q     <= 1'b0;
                hd_v_q     <= 1'b0;
                tb_v_q     <= 1'b0;
                pk_rem_q   <= 4'd0;
                a_v_q      <= 1'b0;
                fl_act_q   <= 1'b0;
                fl_st_q    <= FL_IDLE;
                fl_gath_01_q <= 1'b0; fl_gath_23_q <= 1'b0; fl_gath_45_q <= 1'b0;
            end else if (!fault_q) begin
                // ---- job accept
                if (job_go) begin
                    st_q       <= T_RUN;
                    tw_idle_d1_q <= 1'b0; tw_idle_d2_q <= 1'b0; tw_idle_d3_q <= 1'b0;
                    pk_r7_d1_q   <= 1'b0; pk_r7_d2_q   <= 1'b0; pk_r7_d3_q   <= 1'b0;
                    pk_busy_d1_q <= 1'b0; pk_busy_d2_q <= 1'b0; pk_busy_d3_q <= 1'b0;
                    dr_v_q     <= 1'b1;
                    resp_q     <= 8'd0;
                    px_x_q     <= 4'd0;
                    stg_pend_q <= 1'b0;
                    fl_act_q   <= 1'b0;
                    fl_st_q    <= FL_IDLE;
                    fl_gath_01_q <= 1'b0; fl_gath_23_q <= 1'b0; fl_gath_45_q <= 1'b0;
                    a_v_q      <= 1'b0;
                    a_ph_q     <= 1'b0;
                    pk_r_q       <= 3'd0;
                    pk_rem_q     <= 4'd0;
                    pk_last_px_q <= 1'b0;
                    pk_flush_q   <= 1'b0;
                    tb_v_q       <= 1'b0;
                    hd_v_q       <= tw_fmt;
                end

                // ---- drain issue
                if (dr_fire && (dr_idx_q + 8'd1 == j_pixels_q)) dr_v_q <= 1'b0;

                // ---- head descriptor handshake
                if (hd_v_q && hd_ready) hd_v_q <= 1'b0;

                // ---- response intake bookkeeping
                if (rsp_take) resp_q <= resp_q + 8'd1;
                if (s8_take) begin
                    if ({1'b0, px_x_q} + 5'd1 == j_tw_q) begin
                        px_x_q     <= 4'd0;
                        stg_pend_q <= 1'b1;
                    end else begin
                        px_x_q <= px_x_q + 4'd1;
                    end
                end

                // ---- S8 flush start / 6-lane direct emit + upper-6-lane gather (Single-Port stg_ram)
                if (copy_start) begin
                    fl_act_q   <= 1'b1;
                    stg_pend_q <= 1'b0;
                    fl_st_q    <= FL_EMIT;
                    fl_gath_01_q <= 1'b0; fl_gath_23_q <= 1'b0; fl_gath_45_q <= 1'b0;
                end else if (fl_act_q) begin
                    case (fl_st_q)
                        FL_EMIT: if (cap) begin
                            if (cap_last) begin
                                fl_act_q <= 1'b0;
                                fl_st_q  <= FL_IDLE;
                            end else if (cap_half) begin
                                fl_st_q  <= FL_RD0;
                            end
                        end
                        FL_RD0: begin
                            fl_st_q      <= FL_GATH;
                            fl_gath_01_q <= 1'b1;
                            fl_gath_23_q <= 1'b1;
                            fl_gath_45_q <= 1'b1;
                        end
                        FL_GATH: if (fl_rem_q == 4'd0) begin
                            fl_st_q      <= FL_EMIT;
                            fl_gath_01_q <= 1'b0;
                            fl_gath_23_q <= 1'b0;
                            fl_gath_45_q <= 1'b0;
                        end
                        default: fl_st_q <= FL_IDLE;
                    endcase
                end

                // ---- stage A
                if (a_consume) begin
                    a_v_q  <= 1'b0;
                    a_ph_q <= 1'b0;
                end else if (w0_load) begin
                    a_ph_q <= 1'b1;               // first beat of a two-beat segment is out
                end
                if (cap) begin
                    a_v_q  <= 1'b1;
                    a_ph_q <= 1'b0;
                end

                // ---- W0 request register
                if (w0_load) w0_v_q <= 1'b1;

                // ---- HEAD funnel
                if (hd_adv) begin
                    pk_rem_q     <= j_live_q;
                    pk_busy_d1_q <= (j_live_q != 4'd0);
                    pk_busy_d2_q <= (j_live_q != 4'd0);
                    pk_busy_d3_q <= (j_live_q != 4'd0);
                    pk_last_px_q <= last_px;
                end else if (pk_step) begin
                    pk_rem_q <= pk_rem_q - 4'd1;
                    pk_busy_d1_q <= (pk_rem_q != 4'd1);
                    pk_busy_d2_q <= (pk_rem_q != 4'd1);
                    pk_busy_d3_q <= (pk_rem_q != 4'd1);
                    pk_r7_d1_q <= (pk_r_q == 3'd6); pk_r7_d2_q <= (pk_r_q == 3'd6); pk_r7_d3_q <= (pk_r_q == 3'd6);
                    if (pk_r_q == 3'd7) begin
                        pk_r_q <= 3'd0;
                    end else begin
                        pk_r_q <= pk_r_q + 3'd1;
                        if ((pk_rem_q == 4'd1) && pk_last_px_q) pk_flush_q <= 1'b1;
                    end
                end
                if (hd_emit) tb_v_q <= 1'b1;
                else if (tb_v_q && tile_ready) tb_v_q <= 1'b0;
                if (fl_emit) begin
                    tb_v_q     <= 1'b1;
                    pk_flush_q <= 1'b0;
                    pk_r_q     <= 3'd0;
                    pk_r7_d1_q <= 1'b0; pk_r7_d2_q <= 1'b0; pk_r7_d3_q <= 1'b0;
                end

                // ---- completion
                if (job_fin) begin
                    st_q <= T_DONE;
                    tw_idle_d1_q <= 1'b0; tw_idle_d2_q <= 1'b0; tw_idle_d3_q <= 1'b0;
                end
                if (st_q == T_DONE && tw_done_ready) begin
                    st_q <= T_IDLE;
                    tw_idle_d1_q <= 1'b1; tw_idle_d2_q <= 1'b1; tw_idle_d3_q <= 1'b1;
                end
            end
        end
    end

    // ------------------------------------------------------------------ job registers (not reset)
    always @(posedge clk) begin
        if (job_go) begin
            j_fmt_q    <= tw_fmt;
            j_region_q <= tw_region;
            j_pixels_q <= tw_pixels[7:0];
            j_tw_q     <= tw_tw;
            j_mask_q   <= tw_lane_mask;
            j_live_q   <= live_in;
            j_group_q  <= tw_group;
            j_base_q   <= tw_dst_base;
            j_dtag_q   <= tw_claim_tag;
            j_lease_q  <= tw_id_lease;
            j_job_q    <= tw_id_job;
            j_corr_q   <= tw_id_corr;
            j_h_q      <= tw_H;
            j_w_q      <= tw_W;
            j_ty_q     <= tw_ty;
            j_tx_q     <= tw_tx;
            j_c_q      <= tw_C;
            j_node_q   <= tw_node;
            j_hflags_q <= tw_hflags[1:0];
            j_model_q  <= tw_model;
            j_frame_q  <= tw_frame_id;
            j_tmask_q  <= tmask_in;
            j_blen_q   <= {pxl_in, 2'b00};
        end
    end

    // drain issue registers
    always @(posedge clk) begin
        if (job_go) begin
            dr_idx_q <= 8'd0;
            dr_tag_q <= tw_drain_tag_base;
        end else if (dr_fire) begin
            dr_idx_q <= dr_idx_q + 8'd1;
            dr_tag_q <= dr_tag_q + 32'd1;
        end
    end

    // useful-byte certificate (counted from the actual responses)
    always @(posedge clk) begin
        if (job_go) useful_q <= 13'd0;
        else if (rsp_take) useful_q <= useful_q + (j_fmt_q ? {7'd0, popcnt12(rsp_lane_mask), 2'b00}
                                                          : {9'd0, popcnt12(rsp_lane_mask)});
    end

    // staging row: in-plane offset of the first pixel of the row
    always @(posedge clk) begin
        if (s8_take && (px_x_q == 4'd0)) stg_gp_q <= rsp_global_pixel;
    end

    // flush engine datapath shared with mutually-exclusive HEAD pk_sh_q/pk_acc_q
    // (preserves <=128-FF CE branches so enables stay off LW/PRIMARY).
    wire fl_sh_01_w = s8_take || fl_gath_01_q;
    wire fl_sh_23_w = s8_take || fl_gath_23_q;
    wire fl_sh_45_w = s8_take || fl_gath_45_q;
    wire pk_clr_0_k = job_go || hd_emit;
    wire pk_clr_1_k = (tw_req_valid && tw_idle_d1_q && !fault_q && shape_ok) || (pk_step && pk_r7_d1_q);
    wire pk_clr_2_k = (tw_req_valid && tw_idle_d2_q && !fault_q && shape_ok) || (pk_step && pk_r7_d2_q);
    wire pk_clr_3_k = (tw_req_valid && tw_idle_d3_q && !fault_q && shape_ok) || (pk_step && pk_r7_d3_q);
    wire hd_adv_1   = hd_act && !pk_busy_d1_q && rsp_valid;
    wire hd_adv_2   = hd_act && !pk_busy_d2_q && rsp_valid;

    always @(posedge clk) begin
        if (fl_sh_01_w)      fl_seg0_q <= {(s8_take ? pix_bytes[ 7: 0] : stg_rdata_q[ 7: 0]), fl_seg0_q[127:8]};
        else if (hd_adv)     fl_seg0_q <= rsp_payload[127:0];

        if (fl_sh_01_w)      fl_seg1_q <= {(s8_take ? pix_bytes[15: 8] : stg_rdata_q[15: 8]), fl_seg1_q[127:8]};
        else if (hd_adv_1)   fl_seg1_q <= rsp_payload[255:128];

        if (fl_sh_23_w)      fl_seg2_q <= {(s8_take ? pix_bytes[23:16] : stg_rdata_q[23:16]), fl_seg2_q[127:8]};
        else if (hd_adv_2)   fl_seg2_q <= rsp_payload[383:256];

        if (fl_sh_23_w)      fl_seg3_q[63:0] <= {fl_seg3_q[71:64], fl_seg3_q[63:8]};
        else if (pk_clr_0_k) fl_seg3_q[63:0] <= 64'd0;
        else if (pk_step) begin
            case (pk_r_q)
                3'd0: fl_seg3_q[ 31:  0] <= pk_word_w;
                3'd1: fl_seg3_q[ 63: 32] <= pk_word_w;
                default: ;
            endcase
        end

        if (fl_sh_23_w)      fl_seg3_q[127:64] <= {(s8_take ? pix_bytes[31:24] : stg_rdata_q[31:24]), fl_seg3_q[127:72]};
        else if (pk_clr_1_k) fl_seg3_q[127:64] <= 64'd0;
        else if (pk_step) begin
            case (pk_r_q)
                3'd2: fl_seg3_q[ 95: 64] <= pk_word_w;
                3'd3: fl_seg3_q[127: 96] <= pk_word_w;
                default: ;
            endcase
        end

        if (fl_sh_45_w)      fl_seg4_q[63:0] <= {fl_seg4_q[71:64], fl_seg4_q[63:8]};
        else if (pk_clr_2_k) fl_seg4_q[63:0] <= 64'd0;
        else if (pk_step) begin
            case (pk_r_q)
                3'd4: fl_seg4_q[ 31:  0] <= pk_word_w;
                3'd5: fl_seg4_q[ 63: 32] <= pk_word_w;
                default: ;
            endcase
        end

        if (fl_sh_45_w)      fl_seg4_q[95:64] <= {fl_seg4_q[103:96], fl_seg4_q[95:72]};
        else if (pk_clr_3_k) fl_seg4_q[95:64] <= 32'd0;
        else if (pk_step && (pk_r_q == 3'd6)) fl_seg4_q[95:64] <= pk_word_w;

        if (fl_sh_45_w) begin
            fl_seg4_q[127:96] <= {(s8_take ? pix_bytes[39:32] : stg_rdata_q[39:32]), fl_seg4_q[127:104]};
            fl_seg5_q         <= {(s8_take ? pix_bytes[47:40] : stg_rdata_q[47:40]), fl_seg5_q[127:8]};
        end
    end

    always @(posedge clk) begin
        if (copy_start) begin
            fl_lane_q   <= 4'd0;
            fl_sub_q    <= 3'd0;
            lane_addr_q <= base12_q + {16'd0, stg_gp_q};
        end else if (fl_act_q) begin
            if (fl_st_q == FL_EMIT) begin
                if (cap && !cap_last) begin
                    fl_lane_q   <= fl_lane_q + 4'd1;
                    lane_addr_q <= lane_addr_q + p_q;
                    if (cap_half) begin
                        fl_sub_q <= 3'd0;
                        fl_col_q <= 4'd0;
                        fl_rem_q <= tw_m1_w[3:0];
                    end else begin
                        fl_sub_q <= fl_sub_q + 3'd1;
                    end
                end
            end else if (fl_st_q == FL_RD0) begin
                fl_col_q <= fl_col_q + 4'd1;
            end else if (fl_st_q == FL_GATH) begin
                fl_col_q <= fl_col_q + 4'd1;
                if (fl_rem_q != 4'd0) fl_rem_q <= fl_rem_q - 4'd1;
            end
        end
        if (cap) begin
            a_seg_q  <= fl_cur_seg_w;
            a_addr_q <= lane_addr_q;
            a_q4_q   <= lane_addr_q[3:0] + j_tw_q[3:0];
            a_two_q  <= cap_two;
        end
        if (w0_load) begin
            w0_a_q <= beat_addr;
            w0_r_q <= rot3;
            w0_m_q <= beat_mask;
        end
    end

    // ------------------------------------------------------------------ S8 address set-up unit
    always @(posedge clk) begin
        if (!rst_n) begin
            su_q       <= SU_IDLE;
            addr_rdy_q <= 1'b0;
            pc_v_q     <= 1'b0;
        end else begin
            if (job_go) begin
                addr_rdy_q <= 1'b0;
                su_q       <= tw_fmt ? SU_IDLE : (pc_hit ? SU_Q : SU_P);
            end else begin
                case (su_q)
                    SU_P: if (su_b_q == 16'd0) begin
                        su_q   <= SU_Q;
                        pc_v_q <= 1'b1;
                    end
                    SU_Q: if (su_b_q == 16'd0) su_q <= SU_B;
                    SU_B: begin
                        su_q       <= SU_DONE;
                        addr_rdy_q <= 1'b1;
                    end
                    default: begin end
                endcase
            end
            if (flt_ev) su_q <= SU_IDLE;
        end
    end

    always @(posedge clk) begin
        if (job_go && !tw_fmt) begin
            su_acc_q <= 32'd0;
            if (pc_hit) begin
                su_a_q <= p_q;
                su_b_q <= {9'd0, g12_in};
            end else begin
                su_a_q <= {16'd0, tw_W};
                su_b_q <= tw_H;
            end
        end else begin
            case (su_q)
                SU_P: begin
                    if (su_b_q == 16'd0) begin
                        p_q      <= su_acc_q;
                        pc_h_q   <= j_h_q;
                        pc_w_q   <= j_w_q;
                        su_a_q   <= su_acc_q;
                        su_b_q   <= {9'd0, g12_j};
                        su_acc_q <= 32'd0;
                    end else begin
                        if (su_b_q[0]) su_acc_q <= su_sum;
                        su_a_q <= {su_a_q[30:0], 1'b0};
                        su_b_q <= {1'b0, su_b_q[15:1]};
                    end
                end
                SU_Q: begin
                    if (su_b_q != 16'd0) begin
                        if (su_b_q[0]) su_acc_q <= su_sum;
                        su_a_q <= {su_a_q[30:0], 1'b0};
                        su_b_q <= {1'b0, su_b_q[15:1]};
                    end
                end
                SU_B: base12_q <= su_sum;
                default: begin end
            endcase
        end
    end

    // Split high-fanout tb_d_q[255:0] clock-enable (256 -> 2x128) to stay off PRIMARY.
    (* syn_keep = 1 *) wire tb_d_ce_lo = fl_emit || hd_emit;
    (* syn_keep = 1 *) wire tb_d_ce_hi = fl_emit || hd_emit;

    // ------------------------------------------------------------------ HEAD funnel datapath (pk_sh_q/pk_acc_q shared above)
    always @(posedge clk) begin
        if (hd_adv)       pk_widx_q <= 4'd0;
        else if (pk_step) pk_widx_q <= pk_widx_q + 4'd1;

        if (tb_d_ce_lo) tb_d_q[127:0] <= pk_acc_q[127:0];
        if (tb_d_ce_hi) tb_d_q[255:128] <= {(fl_emit ? 32'd0 : pk_word_w), pk_acc_q[223:128]};
        if (fl_emit)      tb_l_q <= 1'b1;
        else if (hd_emit) tb_l_q <= pk_last_px_q && (pk_rem_q == 4'd1);
    end

    // ---- unused response fields (identity is checked by the store itself)
    wire unused_ok = &{1'b0, rsp_lease, rsp_job, rsp_bank_corr, rsp_descriptor_tag, rsp_tag, tw_hflags[7:2]};
endmodule
