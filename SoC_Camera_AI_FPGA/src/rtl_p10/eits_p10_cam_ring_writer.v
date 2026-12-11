// eits_p10_cam_ring_writer - CR-P0-02 camera raw ring writer.
//
// Taps the RGB565 pixel stream after eits_camera_vfb_line_bridge (before the
// VFB) and packs 16 pixels into one 256-bit beat for the camera raw ring at
// 0x2000_0000.  The beat stream is intended for the ODMA write channel
// (arbiter client 3); the descriptor address is programmed by firmware from
// frame_base.  The writer reserves one whole frame at VS and exposes ring
// free space/ACK.
//
// Pixel path (Spec 7.4 T-08, RTL Plan P8-04b): the camera cannot be stopped, so a
// pixel with de=1 is accepted in EVERY clock, back to back, also across line
// boundaries.  The packer (shift register) never waits for the beat stages: a
// completed beat moves packer -> hold register -> output register
// (wr_valid/wr_data/wr_last, valid/ready hold rule), so two complete beats wait for
// a sink that is not ready.  If a third beat completes while both are occupied
// (a sink stalled for more than about 32 pixel clocks) THAT beat is dropped as a
// whole: the pixels already delivered keep their order, none is repeated, the
// 16-pixel alignment of the following beats is kept, and the frame still ends.
// cam_stall is high while a beat is pending (hold or output register occupied): a
// source that can honour it loses nothing, one that cannot is still lossless as
// long as the sink takes a beat within ~32 pixel clocks (the async FIFO behind the
// bridge adds 512 beats).
//
// Frame handling:
//  * VS rising edge: the frame is accepted when no frame is active and the ring
//    can hold it (frame_start pulse, frame_base, frame_seq + 1, frame_eof cleared,
//    busy high); otherwise the VS is dropped and the sticky overflow flag is set.
//  * A frame ends by PIXEL count: the last pixel completes beat FRAME_BEATS-1
//    whatever happened to the earlier beats.  frame_eof (level, cleared by the next
//    accepted VS) rises and busy drops when that has happened AND every beat of the
//    frame has left the writer (handed to the sink or dropped).  Pixels after the
//    last one are ignored until the next accepted VS.
//  * R-CW-3 short frame: a VS that arrives while a frame is still being received
//    (fewer lines than H_ACTIVE, or a last line with fewer beats than W_ACTIVE)
//    closes the frame instead of being ignored.  The pixels of the partial beat in
//    the packer are kept and the missing positions of that beat are filled with
//    zero pixels; every remaining beat up to FRAME_BEATS-1 is then emitted as an
//    all-zero beat.  The frame therefore occupies exactly its reservation (its
//    whole ring slot), wr_last stays on beat FRAME_BEATS-1, the following frames
//    start at beat 0 again and the VS that closed the frame does not reserve a new
//    slot (the next accepted VS does).  The camring derives the per-frame bad
//    marker (cr_bad_seq) from the same event.  A VS that arrives while a COMPLETE
//    frame is still draining is still dropped and flagged with overflow.
//  * W_ACTIVE * H_ACTIVE must be a multiple of 16 pixels and RING_SIZE a power of
//    two that holds at least one frame; otherwise every VS is dropped (overflow=1).
//
// Ring (Spec ICD D.7: "the fifth frame must come back to the start of the ring and
// must not straddle its end"): frames are FRAME_BYTES long, NSLOT = RING_SIZE /
// FRAME_BYTES of them fit one lap.  After the last slot the next frame goes back to
// the ring base; the unused ring tail (TAIL = RING_SIZE - NSLOT * FRAME_BYTES) is
// charged to THAT frame: it counts as used (free_bytes) until an ACK covers it.
// ACK is plain byte counting in ring coordinates: ack_len <= used releases ack_len
// bytes (rd_ptr advances, wrapping at the ring end), a longer ACK is ignored.  An ACK
// of FRAME_BYTES per frame frees the ring; the ACK that releases the wrapped frame has
// to include TAIL (or the ACK that releases the frame in front of it), which is what
// ack = (frame_base - rd_ptr) mod RING_SIZE of the firmware driver produces.
//   wr_ptr     ring offset of the end of the newest frame (masked)
//   rd_ptr     ring offset of the oldest byte not yet released (masked)
//   free_bytes RING_SIZE - bytes in use (frames + charged tail)
//
// Reset: the single rst_n resets the whole writer (frame sequence, ring pointers and
// the beat stages).  The camring drives it from the BACKEND reset and from a
// RING_RESET epoch change only; a camera front-end only reset must not reset the
// writer (R-CW-9) - it is turned into a VS close pulse by the camring instead, so the
// partial frame is zero padded and marked bad while the FIFO write half keeps running.
module eits_p10_cam_ring_writer #(
    parameter [15:0] W_ACTIVE = 16'd1280,
    parameter [15:0] H_ACTIVE = 16'd720,
    parameter [31:0] RING_SIZE = 32'h0080_0000
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         vs,
    input  wire         de,
    input  wire [15:0]  rgb565,

    input  wire [31:0]  ring_base,
    input  wire         ack_valid,
    input  wire [31:0]  ack_len,
    output wire [31:0]  wr_ptr,
    output wire [31:0]  rd_ptr,
    output wire [31:0]  free_bytes,

    output reg          frame_start,
    output reg  [31:0]  frame_base,
    output reg  [31:0]  frame_seq,
    output reg          frame_eof,
    output reg          overflow,

    output reg          wr_valid,
    input  wire         wr_ready,
    output reg  [255:0] wr_data,
    output reg          wr_last,
    output wire         cam_stall,
    output wire         busy
);
    // ------------------------------------------------------------------ geometry
    localparam [31:0] FRAME_BYTES = {16'd0, W_ACTIVE} * {16'd0, H_ACTIVE} * 32'd2;
    localparam [31:0] FRAME_BEATS = FRAME_BYTES >> 5;
    localparam integer RW = $clog2(RING_SIZE);               // ring offset width
    localparam integer BW = (FRAME_BEATS > 32'd1) ? $clog2(FRAME_BEATS) : 1;

    localparam [31:0] NSLOT    = (FRAME_BYTES == 32'd0) ? 32'd0 : (RING_SIZE / FRAME_BYTES);
    localparam [31:0] SLOT_END = NSLOT * FRAME_BYTES;        // end of the last whole frame of a lap
    localparam [31:0] TAIL     = RING_SIZE - SLOT_END;       // ring bytes behind it, too short for a frame
    localparam        HAS_TAIL = (TAIL != 32'd0);
    localparam        GEOM_OK  = (RING_SIZE != 32'd0) && ((RING_SIZE & (RING_SIZE - 32'd1)) == 32'd0) &&
                                 (NSLOT != 32'd0) && ((FRAME_BYTES & 32'h0000_001F) == 32'd0);

    localparam [31:0] NEED_FIT  = FRAME_BYTES;                            // bytes a frame takes from the ring
    localparam [31:0] NEED_WRAP = FRAME_BYTES + TAIL;                     // ... a frame that wraps: plus the skipped ring tail
    localparam [31:0] LIM_FIT   = RING_SIZE - FRAME_BYTES;                // largest 'used' that still admits a frame
    localparam [31:0] LIM_WRAP  = RING_SIZE - FRAME_BYTES - TAIL;         // ... a frame that wraps
    localparam [31:0] FRAME_OFF = FRAME_BYTES % RING_SIZE;                // frame length modulo the ring
    localparam [31:0] LAST_END  = SLOT_END % RING_SIZE;                   // wr_ptr after the last slot of a lap
    localparam [31:0] LAST_BEAT        = FRAME_BEATS - 32'd1;
    localparam [BW:0] FRAME_BEATS_E    = FRAME_BEATS[BW:0];                  // remaining-beat counter (BW+1 bits)
    localparam integer PL_LO           = (BW + 1) / 2;
    localparam [31:0] ONE32            = 32'd1;
    localparam [BW:0] FRAME_BEATS_M1_E = FRAME_BEATS_E - ONE32[BW:0];

    // ------------------------------------------------------------------ state
    reg           vs_d;
    reg           active;        // VS accepted ... last beat of the frame left the writer
    reg           fin;           // no more pixels are accepted for this frame
    reg           closing;       // the frame was closed early: zero beats are being emitted (R-CW-3)
    reg  [BW:0]   pad_left;      // beats (the partial packer beat included) still to emit
    reg           pad_lo_z_q;    // pre-registered (pad_left[PL_LO-1:0] == 0)
    reg           pad_nz_q;      // pre-registered (pad_left != 0)
    reg           pad_first;     // the next zero beat carries the partial packer pixels
    reg  [3:0]    align_left;    // pixel positions the partial packer still has to shift down before that beat
    reg  [3:0]    pix_cnt;       // pixels in the packer
    reg  [239:0]  shift_data;    // packer: 15 pixels, the 16th completes the beat
    reg           beat_full;     // hold register occupied
    reg  [255:0]  beat_data;
    reg           beat_last;
    reg  [BW-1:0] beat_cnt;      // beats completed in this frame (delivered or dropped)
    reg  [RW-1:0] wr_end;        // end of the newest frame
    reg  [RW-1:0] rd_off;        // oldest byte not yet released
    reg  [RW:0]   used;          // bytes in use: frames + charged ring tail

    wire vs_rise   = vs && !vs_d;
    wire pix_ok    = active && !fin && !closing && de;        // pixel accepted in this clock
    wire beat_new  = pix_ok && (pix_cnt == 4'd15);            // it is the 16th: a beat completes
    wire last_beat = (beat_cnt == LAST_BEAT[BW-1:0]);
    wire short_vs  = vs_rise && active && !fin;               // R-CW-3: close the partial frame
    wire out_free  = !wr_valid || wr_ready;                   // output register empty or leaving now
    wire hold_free = !beat_full || out_free;                  // hold register empty or leaving now

    // partial-beat alignment (R-CW-3): the packer keeps the pixels of an incomplete beat in its UPPER positions
    // (pixel 1 at [239:224], the 16th position is the one the missing pixel would take).  After a close the packer
    // is shifted right by one pixel position per clock, zero entering at the top, until pixel 1 sits at [15:0]:
    // that same shift is the zero padding of the missing pixels, and it reuses the normal packer shift path.
    wire [4:0] pix_after  = beat_new ? 5'd0 : ({1'b0, pix_cnt} + {4'd0, pix_ok});
    wire [3:0] align_calc = (pix_after == 5'd0) ? 4'd0 : (4'd15 - pix_after[3:0]);
    wire       align_shift = closing && pad_first && (align_left != 4'd0);
    wire       pad_ready   = !pad_first || (align_left == 4'd0);

    // beats of this frame already created if the close happens in this clock
    wire [BW:0]   pad_calc       = (beat_new ? FRAME_BEATS_M1_E : FRAME_BEATS_E) - {1'b0, beat_cnt};
    wire          pad_nz_short   = beat_new ? ({1'b0, beat_cnt} != LAST_BEAT[BW:0]) : ({1'b0, beat_cnt} != FRAME_BEATS_E);
    wire          pad_emit       = closing && pad_nz_q && hold_free && pad_ready;
    wire          pad_end        = (pad_left == {{BW{1'b0}}, 1'b1});

    localparam        WRAP_INIT        = HAS_TAIL && ({RW{1'b0}} == LAST_END[RW-1:0]);
    localparam [RW:0] NEED_INIT        = WRAP_INIT ? NEED_WRAP[RW:0] : NEED_FIT[RW:0];
    localparam [RW:0] LIM_NO_INIT      = WRAP_INIT ? LIM_WRAP[RW:0]  : LIM_FIT[RW:0];
    localparam [RW-1:0] WR_END_RES_INIT = FRAME_OFF[RW-1:0];
    localparam        WRAP_RES_INIT    = HAS_TAIL && (WR_END_RES_INIT == LAST_END[RW-1:0]);
    localparam [RW:0] LIM_RES_INIT     = WRAP_RES_INIT ? LIM_WRAP[RW:0] : LIM_FIT[RW:0];
    localparam [RW:0] LIM_RSUB_INIT    = LIM_RES_INIT - NEED_INIT;
    localparam        RES_OK_INIT      = (LIM_RES_INIT >= NEED_INIT);

    reg           wrap_q;
    reg  [RW:0]   need_q;
    reg  [RW:0]   lim_no_q;
    reg  [RW-1:0] wr_end_res_q;
    reg  [RW:0]   lim_rsub_q;
    reg           res_ok_geom_q;
    reg           fit_q;
    wire          reserve        = vs_rise && !active && fit_q;
    wire [RW+1:0] used_sub_ack   = {1'b0, used} - {1'b0, ack_len[RW:0]};
    wire          ack_ok         = ack_valid && !(|ack_len[31:RW+1]) && !used_sub_ack[RW+1];
    wire [RW:0]   csa_op_b       = reserve ? need_q : {(RW+1){1'b0}};
    wire [RW:0]   csa_op_c       = ~ack_len[RW:0];
    wire [RW:0] csa_sum = used ^ csa_op_b ^ csa_op_c;
    wire [RW:0] csa_cry = (used & csa_op_b) | (used & csa_op_c) | (csa_op_b & csa_op_c);
    wire [RW:0] used_with_ack = csa_sum + {csa_cry[RW-1:0], 1'b1};
    wire [RW:0] used_no_ack   = reserve ? (used + need_q) : used;
    wire [RW:0]   used_nx        = ack_ok ? used_with_ack : used_no_ack;
    wire [RW-1:0] wr_end_nx      = reserve ? wr_end_res_q : wr_end;
    wire          w_post_wrap    = HAS_TAIL && (wr_end_res_q == LAST_END[RW-1:0]);
    wire [RW:0]   w_post_need    = w_post_wrap ? NEED_WRAP[RW:0] : NEED_FIT[RW:0];
    wire [RW:0]   w_post_lim_no  = w_post_wrap ? LIM_WRAP[RW:0]  : LIM_FIT[RW:0];
    wire [RW-1:0] w_post_end_res = (w_post_wrap ? {RW{1'b0}} : wr_end_res_q) + FRAME_OFF[RW-1:0];
    wire          w_post_wrap_res = HAS_TAIL && (w_post_end_res == LAST_END[RW-1:0]);
    wire [RW:0]   w_post_lim_res = w_post_wrap_res ? LIM_WRAP[RW:0] : LIM_FIT[RW:0];
    wire [RW:0]   w_post_rsub    = w_post_lim_res - w_post_need;
    wire          w_post_ok_geom = (w_post_lim_res >= w_post_need);
    wire [RW:0]   lim_sel        = reserve ? lim_rsub_q : lim_no_q;
    wire [RW+1:0] lim_sub_used   = {1'b0, lim_sel} - {1'b0, used};
    wire [RW:0]   excess_sel     = used - lim_sel;
    wire [RW+1:0] ack_cmp        = {1'b0, ack_len[RW:0]} - {1'b0, excess_sel};
    wire          plain_fit      = !lim_sub_used[RW+1] && (!reserve || res_ok_geom_q);
    wire          ack_fit        = (!reserve || res_ok_geom_q) && (!lim_sub_used[RW+1] || !ack_cmp[RW+1]);
    wire          fit_nx         = GEOM_OK && (ack_ok ? ack_fit : plain_fit);

    // 4-bit chunked borrow-lookahead subtraction keeps free_bytes under 5 LUT levels
    localparam integer FB_NCH = (RW + 4) / 4;
    localparam integer FB_W   = FB_NCH * 4;
    wire [FB_W-1:0] fb_rs_p = {{(FB_W-RW-1){1'b0}}, RING_SIZE[RW:0]};
    wire [FB_W-1:0] fb_us_p = {{(FB_W-RW-1){1'b0}}, used};
    wire [FB_W-1:0] fb_s0, fb_s1;
    wire [FB_NCH-1:0] fb_c0;
    wire [FB_NCH-1:0] fb_c1;
    genvar fbi;
    generate for (fbi = 0; fbi < FB_NCH; fbi = fbi + 1) begin : g_fb_sub
        wire [4:0] sum0 = {1'b0, fb_rs_p[fbi*4 +: 4]} + {1'b0, ~fb_us_p[fbi*4 +: 4]} + 5'd1;
        wire [4:0] sum1 = {1'b0, fb_rs_p[fbi*4 +: 4]} + {1'b0, ~fb_us_p[fbi*4 +: 4]};
        assign fb_s0[fbi*4 +: 4] = sum0[3:0];
        assign fb_s1[fbi*4 +: 4] = sum1[3:0];
        assign fb_c0[fbi] = sum0[4];
        assign fb_c1[fbi] = sum1[4];
    end endgenerate
    reg [FB_NCH-1:0] fb_cin;
    reg [FB_W-1:0]   fb_diff_w;
    integer fbk;
    always @* begin
        fb_cin[0] = 1'b1;
        for (fbk = 1; fbk < FB_NCH; fbk = fbk + 1)
            fb_cin[fbk] = fb_cin[fbk-1] ? fb_c0[fbk-1] : fb_c1[fbk-1];
        for (fbk = 0; fbk < FB_NCH; fbk = fbk + 1)
            fb_diff_w[fbk*4 +: 4] = fb_cin[fbk] ? fb_s0[fbk*4 +: 4] : fb_s1[fbk*4 +: 4];
    end

    assign wr_ptr     = {{(32-RW){1'b0}}, wr_end};
    assign rd_ptr     = {{(32-RW){1'b0}}, rd_off};
    /* verilator lint_off UNUSEDSIGNAL */
    wire [FB_W-1:0] fb_diff_used_w = fb_diff_w;
    /* verilator lint_on UNUSEDSIGNAL */
    generate
        if (RW >= 31) begin : g_fb_full
            assign free_bytes = fb_diff_used_w[31:0];
        end else begin : g_fb_pad
            assign free_bytes = {{(31-RW){1'b0}}, fb_diff_used_w[RW:0]};
        end
    endgenerate
    assign busy       = active;
    assign cam_stall  = beat_full || wr_valid;

    // ------------------------------------------------------------------ control
    always @(posedge clk) begin
        if (!rst_n) begin
            vs_d        <= 1'b0;
            active      <= 1'b0;
            fin         <= 1'b0;
            closing     <= 1'b0;
            pad_left    <= {(BW+1){1'b0}};
            pad_lo_z_q  <= 1'b1;
            pad_nz_q    <= 1'b0;
            pad_first   <= 1'b0;
            align_left  <= 4'd0;
            pix_cnt     <= 4'd0;
            beat_full   <= 1'b0;
            beat_last   <= 1'b0;
            beat_cnt    <= {BW{1'b0}};
            wr_end        <= {RW{1'b0}};
            rd_off        <= {RW{1'b0}};
            used          <= {(RW+1){1'b0}};
            wrap_q        <= WRAP_INIT;
            need_q        <= NEED_INIT;
            lim_no_q      <= LIM_NO_INIT;
            wr_end_res_q  <= WR_END_RES_INIT;
            lim_rsub_q    <= LIM_RSUB_INIT;
            res_ok_geom_q <= RES_OK_INIT;
            fit_q         <= GEOM_OK && ({(RW+1){1'b0}} <= LIM_NO_INIT);
            frame_start <= 1'b0;
            frame_base  <= 32'd0;
            frame_seq   <= 32'd0;
            frame_eof   <= 1'b0;
            overflow    <= 1'b0;
            wr_valid    <= 1'b0;
            wr_last     <= 1'b0;
        end else begin
            vs_d        <= vs;
            frame_start <= 1'b0;

            // ring accounting: reservation and ACK may fall in the same clock
            if (ack_ok) rd_off <= rd_off + ack_len[RW-1:0];
            used   <= used_nx;
            wr_end <= wr_end_nx;
            fit_q  <= fit_nx;

            // VS rising edge: reserve one frame, close a short frame, or drop the VS
            if (vs_rise) begin
                if (!active) begin
                    if (!fit_q) overflow <= 1'b1;                 // ring full / unusable geometry
                end else if (fin) begin
                    overflow <= 1'b1;                             // a complete frame is still draining
                end
            end
            if (reserve) begin
                frame_base    <= ring_base + {{(32-RW){1'b0}}, (wrap_q ? {RW{1'b0}} : wr_end)};
                wrap_q        <= w_post_wrap;
                need_q        <= w_post_need;
                lim_no_q      <= w_post_lim_no;
                wr_end_res_q  <= w_post_end_res;
                lim_rsub_q    <= w_post_rsub;
                res_ok_geom_q <= w_post_ok_geom;
                frame_seq   <= frame_seq + 32'd1;
                frame_start <= 1'b1;
                frame_eof   <= 1'b0;
                active      <= 1'b1;
                fin         <= 1'b0;
                closing     <= 1'b0;
                pad_left    <= {(BW+1){1'b0}};
                pad_lo_z_q  <= 1'b1;
                pad_nz_q    <= 1'b0;
                pad_first   <= 1'b0;
                align_left  <= 4'd0;
                pix_cnt     <= 4'd0;
                beat_cnt    <= {BW{1'b0}};
            end

            // R-CW-3: a VS during the pixel stream closes the partial frame.  The pixels of the
            // partial beat stay in the packer; the rest of the geometry is emitted as zero beats.
            if (short_vs) begin
                fin        <= 1'b1;
                pad_left   <= pad_calc;
                pad_lo_z_q <= (pad_calc[PL_LO-1:0] == {PL_LO{1'b0}});
                pad_nz_q   <= pad_nz_short;
                pad_first  <= (pix_after != 5'd0);
                align_left <= align_calc;
                closing    <= pad_nz_short;
            end

            // packer: one pixel per clock, never blocked by the beat stages
            if (pix_ok) pix_cnt <= pix_cnt + 4'd1;
            if (beat_new) begin
                if (last_beat) begin
                    fin      <= 1'b1;                             // the configured geometry is complete
                    beat_cnt <= {BW{1'b0}};
                end else begin
                    beat_cnt <= beat_cnt + {{(BW-1){1'b0}}, 1'b1};
                end
            end else if (pad_emit) begin
                beat_cnt <= beat_cnt + {{(BW-1){1'b0}}, 1'b1};
                pad_left[PL_LO-1:0] <= pad_left[PL_LO-1:0] - ONE32[PL_LO-1:0];
                if (pad_lo_z_q)
                    pad_left[BW:PL_LO] <= pad_left[BW:PL_LO] - ONE32[BW-PL_LO:0];
                pad_lo_z_q <= (pad_left[PL_LO-1:0] == ONE32[PL_LO-1:0]);
                pad_nz_q <= !pad_end;
                pad_first <= 1'b0;
                if (pad_end) closing <= 1'b0;                     // last zero beat handed to the hold register
            end
            if (align_shift) align_left <= align_left - 4'd1;

            // beat stages: packer -> hold -> output; a beat completing with both occupied is dropped
            if (out_free) begin
                wr_valid <= beat_full;
                if (beat_full) wr_last <= beat_last;
            end
            if (hold_free) begin
                beat_full <= beat_new || pad_emit;
                if (beat_new)      beat_last <= last_beat;
                else if (pad_emit) beat_last <= pad_end;
            end

            // end of frame: every pixel received (or the frame closed) and nothing of it left in the stages
            if (active && fin && !closing && !beat_full && !wr_valid) begin
                active    <= 1'b0;
                fin       <= 1'b0;
                frame_eof <= 1'b1;
            end
        end
    end

    // Replicate wr_valid and beat_full across 8x 32-bit banks so Gowin cannot CSE-merge beat_en/wr_en
    // and every bank enable stays <=32 fanout (meets 84.03 MHz cmos_pclk with margin).
    (* syn_preserve = 1 *) reg [7:0] wr_valid_rep_q;
    (* syn_preserve = 1 *) reg [7:0] beat_full_rep_q;
    always @(posedge clk) begin
        if (!rst_n) begin
            wr_valid_rep_q  <= 8'd0;
            beat_full_rep_q <= 8'd0;
        end else begin
            if (out_free)  wr_valid_rep_q  <= {8{beat_full}};
            if (hold_free) beat_full_rep_q <= {8{beat_new || pad_emit}};
        end
    end

    // Split 240-FF shift enable into <=80-FF banks and drop synchronous sr_clr on beat_new:
    // full beats rewrite all 15 slots via pix_ok; short_vs shifts zeros down via align_shift.
    (* syn_keep = 1 *) wire sr_sh0     = pix_ok || align_shift;
    (* syn_keep = 1 *) wire sr_sh1     = pix_ok || align_shift;
    (* syn_keep = 1 *) wire sr_sh2     = pix_ok || align_shift;
    wire [7:0] hold_free_b_v = ~beat_full_rep_q | ~wr_valid_rep_q | {8{wr_ready}};
    (* syn_keep = 1 *) wire [7:0] beat_en_v   = (hold_free_b_v & {8{beat_new}}) | {8{pad_emit}};
    (* syn_keep = 1 *) wire [7:0] hold_new_v  = hold_free_b_v & {8{beat_new}};
    (* syn_keep = 1 *) wire [7:0] pad_first_v = {8{pad_first}};
    (* syn_keep = 1 *) wire [7:0] wr_en_v     = (~wr_valid_rep_q | {8{wr_ready}}) & beat_full_rep_q;
    wire [255:0] beat_src = {rgb565, shift_data};
    wire [255:0] pad_src  = {16'd0,  shift_data};

    // data registers carry no reset: they are qualified by pix_cnt / beat_full / wr_valid and a beat
    // is complete only after all 16 pixel positions were rewritten
    integer k;
    always @(posedge clk) begin
        if (sr_sh0)         shift_data[79:0]    <= shift_data[95:16];
        if (sr_sh1)         shift_data[159:80]  <= shift_data[175:96];
        if (sr_sh2)         shift_data[239:160] <= {pix_ok ? rgb565 : 16'd0, shift_data[239:176]};
        for (k = 0; k < 8; k = k + 1) begin
            if (beat_en_v[k])
                beat_data[32*k +: 32] <= hold_new_v[k] ? beat_src[32*k +: 32]
                                                       : (pad_first_v[k] ? pad_src[32*k +: 32] : 32'd0);
            if (wr_en_v[k])
                wr_data[32*k +: 32] <= beat_data[32*k +: 32];
        end
    end
endmodule
