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
    localparam [31:0] LAST_BEAT = FRAME_BEATS - 32'd1;
    localparam [BW:0] FRAME_BEATS_E = FRAME_BEATS[BW:0];                  // remaining-beat counter (BW+1 bits)

    // ------------------------------------------------------------------ state
    reg           vs_d;
    reg           active;        // VS accepted ... last beat of the frame left the writer
    reg           fin;           // no more pixels are accepted for this frame
    reg           closing;       // the frame was closed early: zero beats are being emitted (R-CW-3)
    reg  [BW:0]   pad_left;      // beats (the partial packer beat included) still to emit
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
    wire [BW:0] beats_done = {1'b0, beat_cnt} + {{BW{1'b0}}, beat_new};
    wire [BW:0] pad_calc   = FRAME_BEATS_E - beats_done;
    wire        pad_emit   = closing && (pad_left != {(BW+1){1'b0}}) && hold_free && pad_ready;
    wire        pad_end    = (pad_left == {{BW{1'b0}}, 1'b1});

    wire wrap      = HAS_TAIL && (wr_end == LAST_END[RW-1:0]);        // the next frame goes to the ring base
    wire [RW:0] need = wrap ? NEED_WRAP[RW:0] : NEED_FIT[RW:0];           // bytes the next frame takes from the ring
    wire fit       = GEOM_OK && (used <= (wrap ? LIM_WRAP[RW:0] : LIM_FIT[RW:0]));
    wire reserve   = vs_rise && !active && fit;
    wire ack_ok    = ack_valid && (ack_len <= {{(31-RW){1'b0}}, used});

    assign wr_ptr     = {{(32-RW){1'b0}}, wr_end};
    assign rd_ptr     = {{(32-RW){1'b0}}, rd_off};
    assign free_bytes = RING_SIZE - {{(31-RW){1'b0}}, used};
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
            pad_first   <= 1'b0;
            align_left  <= 4'd0;
            pix_cnt     <= 4'd0;
            beat_full   <= 1'b0;
            beat_last   <= 1'b0;
            beat_cnt    <= {BW{1'b0}};
            wr_end      <= {RW{1'b0}};
            rd_off      <= {RW{1'b0}};
            used        <= {(RW+1){1'b0}};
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
            used <= used + (reserve ? need : {(RW+1){1'b0}})
                         - (ack_ok ? ack_len[RW:0] : {(RW+1){1'b0}});

            // VS rising edge: reserve one frame, close a short frame, or drop the VS
            if (vs_rise) begin
                if (!active) begin
                    if (!fit) overflow <= 1'b1;                   // ring full / unusable geometry
                end else if (fin) begin
                    overflow <= 1'b1;                             // a complete frame is still draining
                end
            end
            if (reserve) begin
                frame_base  <= ring_base + {{(32-RW){1'b0}}, (wrap ? {RW{1'b0}} : wr_end)};
                frame_seq   <= frame_seq + 32'd1;
                frame_start <= 1'b1;
                frame_eof   <= 1'b0;
                active      <= 1'b1;
                fin         <= 1'b0;
                closing     <= 1'b0;
                pad_left    <= {(BW+1){1'b0}};
                pad_first   <= 1'b0;
                align_left  <= 4'd0;
                pix_cnt     <= 4'd0;
                beat_cnt    <= {BW{1'b0}};
                wr_end      <= (wrap ? {RW{1'b0}} : wr_end) + FRAME_OFF[RW-1:0];
            end

            // R-CW-3: a VS during the pixel stream closes the partial frame.  The pixels of the
            // partial beat stay in the packer; the rest of the geometry is emitted as zero beats.
            if (short_vs) begin
                fin        <= 1'b1;
                pad_left   <= pad_calc;
                pad_first  <= (pix_after != 5'd0);
                align_left <= align_calc;
                closing    <= (pad_calc != {(BW+1){1'b0}});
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
                pad_left <= pad_left - {{BW{1'b0}}, 1'b1};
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

    // data registers carry no reset: they are qualified by pix_cnt / beat_full / wr_valid and a beat
    // is complete only after all 16 pixel positions were rewritten
    always @(posedge clk) begin
        if (reserve || beat_new)                  shift_data <= 240'd0;   // a beat (and a frame) starts zeroed
        else if (pix_ok || align_shift)           shift_data <= {pix_ok ? rgb565 : 16'd0, shift_data[239:16]};
        if (hold_free && beat_new)                beat_data  <= {rgb565, shift_data};
        if (pad_emit)                             beat_data  <= pad_first ? {16'd0, shift_data} : {256{1'b0}};
        if (out_free && beat_full)                wr_data    <= beat_data;
    end
endmodule
