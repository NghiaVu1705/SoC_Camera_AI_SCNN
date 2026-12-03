// eits_p10_camring - camera tap -> raw-ring writer -> 512-beat async FIFO -> ring DMA (contract S6.1..S6.3, WP-CAMRING).
//
// Camera clock (cmos_pclk): eits_p10_cam_ring_writer packs RGB565 pixels into 256-bit beats and reserves one whole frame
// per VS.  dma_clk: the beats cross a 512 x 288 gray-pointer FIFO (256-bit payload + the 32-bit R-CW-5 sideband byte
// address / frame_last marker) and eits_p10_cam_ring_dma pops them in groups of 8, issues ONE 8-beat client-3 write
// request at the sideband address, streams the 8 beats (the xing drives mask = all ones for the camera source) and
// counts completions with cam_rsp_done.  neural_clk: the CAMR bundle of S1.7 reads the snapshotted writer/DMA status.
//
// Implemented (see the S1.7 CR bundle names):
//   R-CW-2/4  ring base from CAMR (2-FF into cmos_pclk), whole-frame reservation / wrap + overflow flag in the writer,
//             CAMR_CTRL.ENABLE gates VS.
//   R-CW-3    short frame (a VS in the middle of the pixel stream): the writer keeps the pixels of the partial beat,
//             zero-fills the missing positions of that beat and emits zero beats for the rest of the configured
//             geometry, so the frame occupies exactly CAM_W*CAM_H*2 bytes and the following frames start at beat 0.
//             The camring tracks the pixels of the frame, marks the closed frame bad (cr_bad_seq = its frame_seq) and
//             raises cr_evt_short + cr_evt_pixloss.  cr_evt_pixloss is also raised for a beat the writer had to drop
//             (a frame that ends with fewer than FRAME_BEATS beats) and for a VS dropped while a complete frame is
//             still draining.  The frame that starts at the VS which closed a short frame cannot be captured (the
//             writer is still emitting the zero padding); it is lost and the next accepted VS starts the next frame.
//   R-CW-5    per-beat 32-bit sideband {gen[1:0], bad = 0, frame_last = writer wr_last, grp_first = 0, dest_addr[31:5]};
//             dest_addr is the writer frame_base + 32 * delivered beats.  gen is the RING_RESET generation (the two
//             spare sideband bits, internal to the FIFO payload): after a ring restart the ring DMA drops the beats of
//             the partial frame that were already in the FIFO instead of writing a broken group to DDR.  A group that
//             is not 8 contiguous beats raises cr_rdma_err_evt (the stream is still written at the first address; only
//             the as-built writer's two-beat skid drop, which is not signalled per beat, can cause it).  The per-frame
//             bad marker of R-CW-3 is carried by cr_bad_seq (CAMR BAD_SEQ), not by the unused sideband bad bit (it
//             cannot mark beats already delivered).
//   R-CW-6/7  cumulative ACK: CAMR ACK_TOTAL is transferred to cmos_pclk by a request/acknowledge toggle handshake
//             (data held stable), the writer's rd_ptr advance is checked against the requested length, ack_applied is the
//             cumulative applied length (24-bit, same coordinate as ACK_TOTAL) and an ignored ACK raises cr_evt_ackdrop.
//             wr_off / rd_off / free / frame_seq / frame_eof / busy / cam_stall / FIFO full/empty and done_seq are
//             snapshotted into neural_clk with eits_vid_snap (toggle handshake, never a mix of two values).
//   R-CW-8    dma reset (cam_be_rst_n / drst_n) clears the writer, FIFO and DMA; every output comes from a flop or is a
//             value the writer really holds.
//   R-CW-9    two-level reset.  cam_be_rst_n is the BACKEND reset: it resets the writer (frame sequence, ring pointers,
//             beat stages) and the FIFO write half together, so the frame sequence and the write pointer never
//             disagree.  cam_fe_rst_n is the FRONT-END reset: it gates the tap (vs and de are ignored while it is low)
//             and, when it asserts in the middle of a frame, a one-cycle close pulse is fed to the writer's vs input
//             so the partial frame is zero padded and marked bad, exactly like a short frame.  The writer, the FIFO
//             write half and the backend are NOT reset by cam_fe_rst_n, so the FIFO never sees a phantom beat and the
//             in-flight beats and the DMA keep draining.
//   RING_RESET cr_reset_epoch[7:0] (CAMR_CTRL.RING_RESET increments it) is synchronised into cmos_pclk; a change of
//             value re-initialises the writer through a 4-cycle synchronous reset (partial frame dropped, frame_seq
//             back to 0, ring pointers/free cleared) and clears the camring frame tracking.  The beats of the dropped
//             partial frame that are still in the FIFO are discarded by the ring DMA at the next group boundary
//             (sideband generation), so no stale beat is re-addressed; only the <= 8 beats of an 8-beat client-3
//             burst already issued when the restart arrives are still written, because that burst cannot be aborted.
//             The neural_clk side raises cr_evt_restart in the cycle the epoch changes (CAMR also sets RESTARTED from
//             the write itself).
//   S6.3      one outstanding 8-beat batch, tag 1 (the xing tags camera requests), timeout 4,096 dma cycles reports
//             cr_rdma_err_evt once and keeps waiting for the real completion (a late ack is never re-attributed).
//
// Deviations that remain (no port changes; the SoC top keeps its instantiation):
//   * The per-beat sideband bad bit stays 0 (no consumer reads it; the per-frame marker is cr_bad_seq).
//   * The frame that starts with the VS which closed a short frame is lost (the padding occupies the beat stream); the
//     next accepted VS starts a fresh frame at beat 0 of its own slot.  This is signalled with cr_evt_pixloss.
//   * CAM_STALL is the writer stall level; when it persists the writer drops whole beats (cr_evt_pixloss is raised at
//     the end of that frame because it ends with fewer than FRAME_BEATS beats).
module eits_p10_camring #(
    parameter integer CAM_W = 1280,
    parameter integer CAM_H = 720
) (
    // cmos_pclk side
    input  wire         cmos_pclk,
    input  wire         cam_fe_rst_n,
    input  wire         cam_be_rst_n,
    input  wire         tap_fs,
    input  wire         tap_pv,
    input  wire [15:0]  tap_px,
    // neural_clk side: the CAMR bundle of S1.7
    input  wire         nclk,
    input  wire         nrst_n,
    input  wire [31:5]  cr_ring_base,
    input  wire         cr_enable,
    input  wire [7:0]   cr_reset_epoch,
    input  wire [23:0]  cr_ack_total,
    output wire [31:0]  cr_frame_seq,
    output wire [22:0]  cr_wr_off,
    output wire [22:0]  cr_rd_off,
    output wire [23:0]  cr_free,
    output wire [23:0]  cr_ack_applied,
    output wire [9:0]   cr_flags,
    output wire [31:0]  cr_bad_seq,
    output wire [31:0]  cr_done_seq,
    output wire         cr_evt_ovf,
    output wire         cr_evt_short,
    output wire         cr_evt_pixloss,
    output wire         cr_evt_ackdrop,
    output wire         cr_evt_restart,
    output wire         cr_rdma_err_evt,
    output wire         cr_rdma_busy,
    // dma_clk side: client-3 camera source of eits_p10_eng_xing
    input  wire         dclk,
    input  wire         drst_n,
    output wire         cam_req_valid,
    input  wire         cam_req_ready,
    output wire [31:0]  cam_req_addr,
    output wire [7:0]   cam_req_beats,
    output wire         cam_wdata_valid,
    input  wire         cam_wdata_ready,
    output wire [255:0] cam_wdata,
    input  wire         cam_rsp_done
);
    localparam [31:0] RING_BYTES = 32'h0080_0000;          // Spec D.7: 8 MiB camera raw ring
    localparam [2:0]  D_IDLE = 3'd0, D_REQ = 3'd1, D_DATA = 3'd2, D_WAIT = 3'd3;
    // geometry of the writer (same expression as eits_p10_cam_ring_writer, W_ACTIVE/H_ACTIVE are the low 16 bits)
    localparam [31:0] FRAME_PIX   = {16'd0, CAM_W[15:0]} * {16'd0, CAM_H[15:0]};
    localparam [31:0] FRAME_BYTES = {16'd0, CAM_W[15:0]} * {16'd0, CAM_H[15:0]} * 32'd2;
    localparam [31:0] FRAME_BEATS = FRAME_BYTES >> 5;
    localparam [19:0] FRAME_PIX_20   = FRAME_PIX[19:0];
    localparam [15:0] FRAME_BEATS_16 = FRAME_BEATS[15:0];

    // ------------------------------------------------------------------ resets / configuration crossing
    // CAMR levels are quasi-static (written before ENABLE / before the frame): two flops per bit in cmos_pclk.
    /* verilator lint_off SYNCASYNCNET */
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [26:0] base_s1, base_s2;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg        en_s1,   en_s2;
    always @(posedge cmos_pclk) begin
        base_s1 <= cr_ring_base;
        base_s2 <= base_s1;
        en_s1   <= cr_enable;
        en_s2   <= en_s1;
    end
    /* verilator lint_on SYNCASYNCNET */
    wire [31:0] ring_base_cam = {base_s2, 5'b0};

    // RING_RESET epoch (neural_clk register) -> change detector in cmos_pclk.  A change holds the writer in reset for
    // 4 cmos_pclk cycles; the value is re-armed after that, so a slow multi-bit settling of the synchroniser can at
    // most repeat the re-initialisation (never miss it).
    /* verilator lint_off SYNCASYNCNET */
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [7:0] ep_s1, ep_s2;
    /* verilator lint_on SYNCASYNCNET */
    reg  [7:0] ep_seen;
    reg  [3:0] reinit_cnt;
    wire ep_chg_c    = (ep_s2 != ep_seen);
    wire ring_reinit = (reinit_cnt != 4'd0) || ep_chg_c;
    // Ring restart generation, carried in the spare sideband bits of every beat: the DMA drops the beats of a
    // partial frame that were already in the FIFO when a RING_RESET arrived (they carry the old generation).  Gray
    // coded so that only one bit changes per restart, which makes the 2-FF crossing unambiguous.
    reg  [1:0] gen_bin, gen_gray;
    wire [1:0] gen_next = gen_bin + 2'd1;
    always @(posedge cmos_pclk) begin
        ep_s1 <= cr_reset_epoch;
        ep_s2 <= ep_s1;
        if (!cam_be_rst_n) begin
            ep_seen    <= 8'd0;
            reinit_cnt <= 4'd0;
            gen_bin    <= 2'd0;
            gen_gray   <= 2'd0;
        end else if (ep_chg_c) begin
            ep_seen    <= ep_s2;
            reinit_cnt <= 4'd4;
            gen_bin    <= gen_next;
            gen_gray   <= gen_next ^ (gen_next >> 1);
        end else if (reinit_cnt != 4'd0) begin
            reinit_cnt <= reinit_cnt - 4'd1;
        end
    end

    // Camera front-end reset: already released synchronously in cmos_pclk by the SoC top, but its assertion is
    // asynchronous.  Two flops, then a one-cycle falling-edge pulse.
    /* verilator lint_off SYNCASYNCNET */
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg fe_s1, fe_s2;
    /* verilator lint_on SYNCASYNCNET */
    always @(posedge cmos_pclk) begin
        if (!cam_be_rst_n) begin
            fe_s1 <= 1'b1;
            fe_s2 <= 1'b1;
        end else begin
            fe_s1 <= cam_fe_rst_n;
            fe_s2 <= fe_s1;
        end
    end
    wire fe_fall_c = fe_s2 & ~fe_s1;

    // BACKEND reset (writer + FIFO write half + DMA) and the RING_RESET re-initialisation.  The front-end reset is NOT
    // in this path: a camera-only reset must not reset the frame sequence or the FIFO write half (R-CW-9).
    wire writer_rst_n = cam_be_rst_n & ~ring_reinit;
    // ACK accounting follows the neural reset as well: CAMR ACK_TOTAL is reset by the same rst_n, so ACK_APPLIED must
    // restart at 0 with it (a neural-only reset keeps the camera path and the ring contents running).
    wire nrst_cam_n;
    snn_reset_sync #(.STAGES(2)) u_nrst_cam (.clk(cmos_pclk), .arst_n(nrst_n), .srst_n(nrst_cam_n));
    wire ack_rst_n = cam_be_rst_n & nrst_cam_n;

    // ------------------------------------------------------------------ camera writer (cmos_pclk)
    wire         wr_valid, wr_ready, wr_last;
    wire [255:0] wr_data;
    wire [31:0]  wr_ptr, rd_ptr, free_bytes, frame_base, frame_seq;
    wire         frame_start, frame_eof, overflow, cam_stall, cam_busy;
    wire         wr_ack_valid;
    wire [31:0]  wr_ack_len;

    // frame tracking / event sources (R-CW-3, R-CW-9, RING_RESET)
    reg          tap_fs_d;
    reg          cap_q;          // a frame was reserved and has not been closed/completed yet
    reg          closed_q;       // that frame was closed early (short frame or front-end reset)
    reg  [19:0]  pix_q;          // pixels of that frame accepted by the writer
    reg          pix_lt_q;       // pre-registered (pix_q < FRAME_PIX_20)
    reg          eof_q;          // frame_eof previous value
    reg          in_frame_q;     // a reserved frame is being emitted
    reg  [15:0]  beat_q;         // beats of that frame delivered to the FIFO
    reg          short_tog;      // cr_evt_short event toggle (cmos_pclk)
    reg          pixloss_tog;    // cr_evt_pixloss event toggle (cmos_pclk)
    reg  [31:0]  bad_seq_q;      // frame_seq of the newest frame closed bad

    // Register the camera tap pixel stream on cmos_pclk at entry to u_camring to isolate
    // cross-die IO-to-DDR routing (u_tap -> u_camring) from the 256-bit beat packer cone.
    reg        tap_fs_q, tap_pv_q;
    reg [15:0] tap_px_q;
    always @(posedge cmos_pclk) begin
        if (!cam_be_rst_n) begin
            tap_fs_q <= 1'b0;
            tap_pv_q <= 1'b0;
        end else begin
            tap_fs_q <= tap_fs;
            tap_pv_q <= tap_pv;
        end
        tap_px_q <= tap_px;
    end

    wire pix_in      = tap_pv_q & cam_fe_rst_n;               // front end reset gates the pixel path
    wire vs_cam      = tap_fs_q & en_s2 & cam_fe_rst_n;       // R-CW-4: ENABLE = 0 -> VS ignored
    wire tap_fs_rise = tap_fs_q & ~tap_fs_d;
    wire vs_rise_cam = tap_fs_rise & en_s2 & cam_fe_rst_n;
    wire capturing   = cap_q & ~closed_q & pix_lt_q;
    wire pix_new     = pix_in & cap_q & ~closed_q & pix_lt_q;
    wire beat_fire   = wr_valid & wr_ready;
    wire eof_rise    = frame_eof & ~eof_q;

    wire short_evt     = vs_rise_cam & capturing;                    // R-CW-3: VS in the middle of the pixel stream
    wire fe_close_evt  = fe_fall_c & capturing & cam_busy;           // R-CW-9: front-end only reset closes the frame
    wire vs_drop_evt   = vs_rise_cam & cam_busy & ~capturing;        // VS dropped while the writer is still busy
    wire fe_close_req  = fe_close_evt;                               // one-cycle synthetic VS to the writer

    wire vs_in = vs_cam | fe_close_req;
    wire de_in = pix_in;

    eits_p10_cam_ring_writer #(
        .W_ACTIVE(CAM_W[15:0]), .H_ACTIVE(CAM_H[15:0]), .RING_SIZE(RING_BYTES)
    ) u_writer (
        .clk(cmos_pclk), .rst_n(writer_rst_n),
        .vs(vs_in), .de(de_in), .rgb565(tap_px_q),
        .ring_base(ring_base_cam), .ack_valid(wr_ack_valid), .ack_len(wr_ack_len),
        .wr_ptr(wr_ptr), .rd_ptr(rd_ptr), .free_bytes(free_bytes),
        .frame_start(frame_start), .frame_base(frame_base), .frame_seq(frame_seq),
        .frame_eof(frame_eof), .overflow(overflow),
        .wr_valid(wr_valid), .wr_ready(wr_ready), .wr_data(wr_data), .wr_last(wr_last),
        .cam_stall(cam_stall), .busy(cam_busy)
    );

    // per-beat destination address: frame_base at the reservation, +32 per beat handed to the FIFO.  (The as-built
    // writer does not export a per-beat address; a beat it drops whole in its two-beat skid is not in this stream.)
    reg [31:0] beat_addr_q;
    always @(posedge cmos_pclk) begin
        if (!writer_rst_n)    beat_addr_q <= 32'd0;
        else if (frame_start) beat_addr_q <= frame_base;
        else if (beat_fire)   beat_addr_q[31:5] <= beat_addr_q[31:5] + 27'd1;
    end
    // R-CW-5 sideband {gen[1:0], bad = 0, frame_last, grp_first = 0, addr[31:5]}; gen is the ring restart
    // generation (the spare bits), consumed only by the internal ring DMA to drop pre-RING_RESET beats
    wire [31:0] beat_sb = {gen_gray, 1'b0, wr_last, 1'b0, beat_addr_q[31:5]};

    wire [19:0] pix_inc_nx = pix_q + 20'd1;
    wire [19:0] pix_fs_nx  = (pix_in && !closed_q) ? 20'd1 : 20'd0;

    // ------------------------------------------------------------------ frame tracking and events (R-CW-3 / R-CW-9 / RING_RESET)
    always @(posedge cmos_pclk) begin
        if (!cam_be_rst_n) begin
            tap_fs_d    <= 1'b0;
            cap_q       <= 1'b0;
            closed_q    <= 1'b0;
            pix_q       <= 20'd0;
            pix_lt_q    <= (20'd0 < FRAME_PIX_20);
            eof_q       <= 1'b0;
            in_frame_q  <= 1'b0;
            beat_q      <= 16'd0;
            short_tog   <= 1'b0;
            pixloss_tog <= 1'b0;
            bad_seq_q   <= 32'd0;
        end else if (ring_reinit) begin
            // RING_RESET: the writer is held in reset; drop the partial frame and the frame tracking with it
            tap_fs_d    <= tap_fs_q;
            cap_q       <= 1'b0;
            closed_q    <= 1'b0;
            pix_q       <= 20'd0;
            pix_lt_q    <= (20'd0 < FRAME_PIX_20);
            eof_q       <= 1'b0;
            in_frame_q  <= 1'b0;
            beat_q      <= 16'd0;
            bad_seq_q   <= 32'd0;
        end else begin
            tap_fs_d <= tap_fs_q;
            eof_q    <= frame_eof;

            // end of the previous frame: a frame with fewer beats than the geometry lost a beat in the writer
            if (eof_rise) begin
                in_frame_q <= 1'b0;
                if (beat_q != FRAME_BEATS_16) begin
                    pixloss_tog <= ~pixloss_tog;
                    bad_seq_q   <= frame_seq;
                end
            end

            // short frame: the writer closes it with zero padding, the camring marks it bad
            if (short_evt) begin
                closed_q    <= 1'b1;
                bad_seq_q   <= frame_seq;
                short_tog   <= ~short_tog;
                pixloss_tog <= ~pixloss_tog;
            end
            // front-end only reset: same close, driven by the synthetic VS pulse
            if (fe_close_evt) begin
                closed_q    <= 1'b1;
                bad_seq_q   <= frame_seq;
                short_tog   <= ~short_tog;
                pixloss_tog <= ~pixloss_tog;
            end
            // a VS that cannot start a frame because the writer is still busy loses that frame
            if (vs_drop_evt) pixloss_tog <= ~pixloss_tog;

            // a new frame wins over the end-of-previous-frame bookkeeping of the same clock
            if (frame_start) begin
                cap_q      <= 1'b1;
                closed_q   <= 1'b0;
                pix_q      <= pix_fs_nx;
                pix_lt_q   <= (pix_fs_nx < FRAME_PIX_20);
                in_frame_q <= 1'b1;
                beat_q     <= 16'd0;
            end else if (pix_new) begin
                pix_q    <= pix_inc_nx;
                pix_lt_q <= (pix_inc_nx < FRAME_PIX_20);
            end
            if (beat_fire && in_frame_q) begin
                beat_q <= beat_q + 16'd1;
            end
        end
    end

    // ------------------------------------------------------------------ beat FIFO 512 x 288 (256 data + sideband)
    wire [287:0] fifo_rdata;
    wire         fifo_rd_valid;
    wire         fifo_wr_full;
    wire [9:0]   fifo_level;
    wire         fifo_rd_ready;
    eits_p10_async_fifo #(
        .WIDTH(288), .AW(9), .DEPTH(512), .FOLD_CAMERA(1'b1)
    ) u_fifo (
        .wclk(cmos_pclk), .wrst_n(cam_be_rst_n),
        .wr_valid(wr_valid), .wr_ready(wr_ready), .wr_data({beat_sb, wr_data}),
        .rclk(dclk), .rrst_n(drst_n),
        .rd_valid(fifo_rd_valid), .rd_ready(fifo_rd_ready), .rd_data(fifo_rdata), .rd_level(fifo_level), .wr_full(fifo_wr_full)
    );

    // ------------------------------------------------------------------ cumulative ACK handshake (nclk -> cmos_pclk)
    // nclk sender: hold ACK_TOTAL - last_transferred in a register, toggle the request, wait for the acknowledge toggle.
    reg  [23:0] ack_last_q, ack_delta_q;
    reg         ack_req_q;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [1:0] ack_ack_s1;
    reg         ack_back_tog_c;                           // cmos_pclk acknowledge toggle (source of ack_back_tog)
    wire        ack_back_tog = ack_back_tog_c;            // single-bit level, 2-FF in nclk (ack_ack_s1)
    wire        ack_busy = (ack_req_q != ack_ack_s1[1]);
    wire [23:0] ack_pend = cr_ack_total - ack_last_q;
    always @(posedge nclk) begin
        if (!nrst_n) begin
            ack_last_q  <= 24'd0;
            ack_delta_q <= 24'd0;
            ack_req_q   <= 1'b0;
            ack_ack_s1  <= 2'b00;
        end else begin
            ack_ack_s1 <= {ack_ack_s1[0], ack_back_tog};
            if (!ack_busy && (ack_pend != 24'd0)) begin
                ack_delta_q <= ack_pend;
                ack_last_q  <= cr_ack_total;
                ack_req_q   <= ~ack_req_q;
            end
        end
    end

    // cmos_pclk receiver: one ACK at a time into the writer, then check that rd_ptr really advanced by the length.
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [1:0] ack_req_s1;
    reg         ack_seen_c;
    reg  [1:0]  ack_st;
    reg  [23:0] ack_len_hold, ack_applied_q;
    reg  [22:0] rd_before_q;
    reg         ackdrop_tog;
    localparam [1:0] A_IDLE = 2'd0, A_SEND = 2'd1, A_CHK = 2'd2, A_FIN = 2'd3;
    wire ack_new = (ack_req_s1[1] != ack_seen_c);

    assign wr_ack_valid = (ack_st == A_SEND);
    assign wr_ack_len   = {8'd0, ack_len_hold};

    always @(posedge cmos_pclk) begin
        if (!ack_rst_n) begin
            ack_req_s1   <= 2'b00;
            ack_seen_c   <= 1'b0;
            ack_back_tog_c <= 1'b0;
            ack_st       <= A_IDLE;
            ack_len_hold <= 24'd0;
            ack_applied_q <= 24'd0;
            rd_before_q  <= 23'd0;
            ackdrop_tog  <= 1'b0;
        end else begin
            ack_req_s1 <= {ack_req_s1[0], ack_req_q};
            case (ack_st)
                A_IDLE: if (ack_new) begin
                    ack_len_hold <= ack_delta_q;              // stable since the request toggle (2-FF + hold)
                    rd_before_q  <= rd_ptr[22:0];
                    ack_st       <= A_SEND;
                end
                A_SEND: ack_st <= A_CHK;                      // the writer samples ack_valid / ack_len at this edge
                A_CHK: begin
                    if (rd_ptr[22:0] == (rd_before_q + ack_len_hold[22:0]))
                        ack_applied_q <= ack_applied_q + ack_len_hold;
                    else
                        ackdrop_tog <= ~ackdrop_tog;          // R-CW-6: ACK ignored (stale) -> ACK_DROP, no credit
                    ack_seen_c <= ack_req_s1[1];
                    ack_st     <= A_FIN;
                end
                A_FIN: begin
                    ack_back_tog_c <= ~ack_back_tog_c;
                    ack_st         <= A_IDLE;
                end
                default: ack_st <= A_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------ ring DMA (dma_clk): one 8-beat batch at a time
    reg  [2:0]  dma_st;
    localparam [2:0] D_DROP = 3'd4;
    /* verilator lint_off SYNCASYNCNET */
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [1:0] gen_s1, gen_s2;
    /* verilator lint_on SYNCASYNCNET */

    always @(posedge dclk) begin
        if (!drst_n) begin
            gen_s1 <= 2'd0;
            gen_s2 <= 2'd0;
        end else begin
            gen_s1 <= gen_gray;
            gen_s2 <= gen_s1;
        end
    end

    reg  [31:0] req_addr_q;
    reg  [26:0] exp_addr_q;
    reg  [2:0]  beat_i;
    reg         grp_last_q, tmo_hit;
    reg  [12:0] tmo_cnt;
    reg  [31:0] done_seq_q;
    reg         dma_err_tog;

    wire [26:0] sb_addr5 = fifo_rdata[282:256];                // {2'b0, bad, frame_last, grp_first, addr[31:5]}
    wire        sb_last  = fifo_rdata[284];

    assign cam_req_valid   = (dma_st == D_REQ);
    assign cam_req_addr    = req_addr_q;
    assign cam_req_beats   = 8'd8;
    assign cam_wdata_valid = (dma_st == D_DATA) & fifo_rd_valid;
    assign cam_wdata       = fifo_rdata[255:0];
    assign fifo_rd_ready   = ((dma_st == D_DATA) & cam_wdata_ready) | (dma_st == D_DROP);

    (* syn_keep = 1 *) wire [26:0] exp_addr_inc = exp_addr_q + 27'd1;

    always @(posedge dclk) begin
        if (!drst_n) begin
            dma_st      <= D_IDLE;
            req_addr_q  <= 32'd0;
            exp_addr_q  <= 27'd0;
            beat_i      <= 3'd0;
            grp_last_q  <= 1'b0;
            tmo_hit     <= 1'b0;
            tmo_cnt     <= 13'd0;
            done_seq_q  <= 32'd0;
            dma_err_tog <= 1'b0;
        end else begin
            case (dma_st)
                D_IDLE: if (fifo_rd_valid && (fifo_rdata[287:286] != gen_s2)) begin
                    dma_st <= D_DROP;                                  // beat of a pre-RING_RESET partial frame
                end else if (fifo_rd_valid && fifo_level >= 10'd8) begin
                    req_addr_q <= {sb_addr5, 5'b0};
                    exp_addr_q <= sb_addr5;
                    beat_i     <= 3'd0;
                    grp_last_q <= 1'b0;
                    dma_st     <= D_REQ;
                end
                D_DROP: dma_st <= D_IDLE;                              // one stale beat popped, never written
                D_REQ: if (cam_req_ready) dma_st <= D_DATA;
                D_DATA: if (fifo_rd_valid && cam_wdata_ready) begin
                    if (sb_addr5 != exp_addr_q) dma_err_tog <= ~dma_err_tog;   // group not contiguous
                    grp_last_q <= grp_last_q | sb_last;
                    exp_addr_q <= exp_addr_inc;
                    if (beat_i == 3'd7) begin
                        dma_st     <= D_WAIT;
                        tmo_cnt    <= 13'd4095;
                        tmo_hit    <= 1'b0;
                    end else begin
                        beat_i <= beat_i + 3'd1;
                    end
                end
                D_WAIT: begin
                    if (!tmo_hit) begin
                        if (tmo_cnt == 13'd0) begin
                            dma_err_tog <= ~dma_err_tog;               // RDMA_ERR, completion still awaited
                            tmo_hit     <= 1'b1;
                        end else begin
                            tmo_cnt <= tmo_cnt - 13'd1;
                        end
                    end
                    if (cam_rsp_done) begin
                        if (grp_last_q) done_seq_q <= done_seq_q + 32'd1;
                        dma_st <= D_IDLE;
                    end
                end
                default: dma_st <= D_IDLE;
            endcase
        end
    end

    wire dma_busy = (dma_st != D_IDLE);

    // ------------------------------------------------------------------ status snapshots into neural_clk
    wire [3:0] cam_flags = {fifo_wr_full, cam_stall, frame_eof, cam_busy};    // {FIFO_FULL, CAM_STALL, FRAME_EOF, BUSY}
    wire [161:0] cam_stat_src = {bad_seq_q, frame_seq, wr_ptr[22:0], rd_ptr[22:0], free_bytes[23:0],
                                 ack_applied_q, cam_flags};
    wire [161:0] cam_stat;
    /* verilator lint_off PINCONNECTEMPTY */
    eits_vid_snap #(.WIDTH(162)) u_snap_cam (
        .src_clk(cmos_pclk), .src_data(cam_stat_src), .dst_clk(nclk), .dst_data(cam_stat), .dst_valid()
    );
    /* verilator lint_on PINCONNECTEMPTY */

    wire [33:0] dma_stat_src = {done_seq_q, (fifo_level == 10'd0), dma_busy};     // {DONE_SEQ, FIFO_EMPTY, RDMA_BUSY}
    wire [33:0] dma_stat;
    /* verilator lint_off PINCONNECTEMPTY */
    eits_vid_snap #(.WIDTH(34)) u_snap_dma (
        .src_clk(dclk), .src_data(dma_stat_src), .dst_clk(nclk), .dst_data(dma_stat), .dst_valid()
    );
    /* verilator lint_on PINCONNECTEMPTY */

    // ------------------------------------------------------------------ event pulses (toggle + 2-FF edge detect)
    reg         ovf_tog, ovf_d;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg ovf_s1,   ovf_s2;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg short_s1, short_s2;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg pix_s1,   pix_s2;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg ackd_s1,  ackd_s2;
    reg         ovf_s3, short_s3, pix_s3, ackd_s3;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg dma_err_s1, dma_err_s2;
    reg         dma_err_s3;
    always @(posedge cmos_pclk) begin
        if (!cam_be_rst_n) begin
            ovf_d   <= 1'b0;
            ovf_tog <= 1'b0;
        end else begin
            ovf_d <= overflow;
            if (overflow & ~ovf_d) ovf_tog <= ~ovf_tog;
        end
    end
    always @(posedge nclk) begin
        ovf_s1     <= ovf_tog;     ovf_s2     <= ovf_s1;     ovf_s3     <= ovf_s2;
        short_s1   <= short_tog;   short_s2   <= short_s1;   short_s3   <= short_s2;
        pix_s1     <= pixloss_tog; pix_s2     <= pix_s1;     pix_s3     <= pix_s2;
        ackd_s1    <= ackdrop_tog; ackd_s2    <= ackd_s1;    ackd_s3    <= ackd_s2;
        dma_err_s1 <= dma_err_tog; dma_err_s2 <= dma_err_s1; dma_err_s3 <= dma_err_s2;
    end
    assign cr_evt_ovf       = ovf_s2     ^ ovf_s3;
    assign cr_evt_ackdrop   = ackd_s2    ^ ackd_s3;
    assign cr_evt_short     = short_s2   ^ short_s3;
    assign cr_evt_pixloss   = pix_s2     ^ pix_s3;
    assign cr_rdma_err_evt  = dma_err_s2 ^ dma_err_s3;

    // RING_RESET: the epoch change itself is the RESTARTED event (neural_clk, one pulse)
    reg [7:0] epoch_q;
    always @(posedge nclk) begin
        if (!nrst_n) epoch_q <= 8'd0;
        else         epoch_q <= cr_reset_epoch;
    end
    assign cr_evt_restart = |(cr_reset_epoch ^ epoch_q);

    // ------------------------------------------------------------------ CAMR bundle outputs (all from flops/snapshots)
    assign cr_frame_seq   = cam_stat[129:98];
    assign cr_wr_off      = cam_stat[97:75];
    assign cr_rd_off      = cam_stat[74:52];
    assign cr_free        = cam_stat[51:28];
    assign cr_ack_applied = cam_stat[27:4];
    assign cr_bad_seq     = cam_stat[161:130];
    assign cr_flags[0]    = cam_stat[0];              // BUSY
    assign cr_flags[1]    = cam_stat[1];              // FRAME_EOF
    assign cr_flags[2]    = 1'b0;                     // unused by eits_p10_regs_camr
    assign cr_flags[3]    = cam_stat[2];              // CAM_STALL
    assign cr_flags[4]    = cam_stat[3];              // FIFO_FULL (write side)
    assign cr_flags[5]    = dma_stat[1];              // FIFO_EMPTY (read side)
    assign cr_flags[9:6]  = 4'd0;
    assign cr_done_seq    = dma_stat[33:2];
    assign cr_rdma_busy   = dma_stat[0];

    // The unused upper pointer/free bits and the sideband spare / bad / grp_first bits are carried by the busses but
    // not consumed (the per-frame bad marker of R-CW-3 goes through cr_bad_seq).
    /* verilator lint_off UNUSEDSIGNAL */
    wire unused_ok = &{1'b0,
                       wr_ptr[31:23], rd_ptr[31:23], free_bytes[31:24],
                       fifo_rdata[285], fifo_rdata[283]};
    /* verilator lint_on UNUSEDSIGNAL */
endmodule
