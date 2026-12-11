// eits_p10_head_writer - Phase 12 head-record writer (RTL Plan P12-06 / P8-05b, Spec D.8, CR-P0-09).
// Replaces the role of eits_p10_output_drain (which keeps its own TB and is retired by the
// coordinator when the engine integrates).  It owns the output ring and turns one head
// descriptor + a stream of 256-bit payload beats into ONE head record v2 (a record per command,
// tile x group):
//
//   record (32 B, little endian)           byte 0..3   magic 0x45484452  (u32 LE)
//     4 version = 2   5 model   6 dtype (DTYPE, 1 = S32)   7 flags (bit0 LAST, bit1 FIRST)
//     8..11 frame_id (zero extended)   12 node_id   13 group   14..15 C   16..17 H   18..19 W
//     20..23 byte_len (true bytes = pixels*lanes*4)   24..25 tile_y   26..27 tile_x
//     28..31 crc32 (reflected 0xEDB88320, init 0xFFFFFFFF, final XOR) over the PADDED payload
//   payload  = byte_len bytes padded with zeros to a multiple of 32 B (<= 6144 B), written FIRST at
//              ring offset (wr_ptr + 32) modulo RING_SIZE (every beat is wrapped on its own),
//   head     = written LAST at ring offset wr_ptr, only after every payload request was acknowledged
//              (the head is the commit marker the firmware polls);
//   ACK from firmware = 32 + padded payload length.
//
// Ring.  wr_ptr/rd_ptr are monotonic 32-bit byte counters (never masked): used = wr_ptr - rd_ptr,
// free = RING_SIZE - used, so a full ring (used == RING_SIZE) is distinguishable from an empty one.
// The ring offset of a pointer is ptr & (RING_SIZE-1); RING_SIZE must be a power of two >= 8192.
// An ack larger than the used bytes is ignored (never corrupts the pointers).
//
// Space wait.  A record needs 32 + padded bytes free.  If not enough is free the writer WAITS
// (the descriptor is accepted, tile_ready stays 0: backpressure on the producer, no fault).  While
// waiting it counts the cycles since the wait began or since the last ack_valid and
//   * raises FAULT 0x08 when that count reaches wd_limit (= the CSR WATCHDOG register),
//   * emits one `progress` heartbeat pulse every 64 waiting cycles, so the CSR watchdog (0x04, which
//     counts cycles without engine progress) cannot pre-empt the 0x08.
// Other faults: invalid length (0 or > 6144, or a record that cannot fit the ring) and a payload
// stream whose tile_last disagrees with the descriptor beat count -> 0x08; a write error (wr_err)
// or no write ack for DMA_TIMEOUT cycles while writes are outstanding -> 0x07.  Faults are sticky
// until rst_n (the dp reset); after a fault the module issues nothing more.
//
// DDR write port W1 (S2.2): single-beat requests (wq_last = 1), wq_mask = all ones (byte enable,
// 1 = write), at most MAX_OUT unacknowledged requests, valid/payload held until ready, wr_done =
// one pulse per request.  Payload beats are accepted at up to 1 beat/cycle; the CRC-32 is computed
// in parallel over all 256 bits of a beat (one beat per cycle, input registered).
// Reset: rst_n clears control state and the ring pointers only; data registers are never reset.
// Synthesis notes: no latches, no # delays, no memories; one 256-bit data register shared by the
// payload and the head beat.
module eits_p10_head_writer #(
    parameter [31:0] RING_SIZE    = 32'h0010_0000,  // power of two >= 8192
    parameter [7:0]  DTYPE        = 8'd1,           // record byte 6 (1 = S32)
    parameter [31:0] DMA_TIMEOUT  = 32'd1024,       // cycles without a write ack -> 0x07
    parameter [5:0]  MAX_OUT      = 6'd32           // max unacknowledged write requests (1..62)
) (
    input  wire         clk,
    input  wire         rst_n,

    // ring (T-04 register block)
    input  wire [31:0]  ring_base,
    input  wire         ack_valid,
    input  wire [31:0]  ack_len,
    output wire [31:0]  wr_ptr,
    output wire [31:0]  rd_ptr,
    output wire [31:0]  free_bytes,
    input  wire [31:0]  wd_limit,

    // head descriptor (one per record)
    input  wire         head_valid,
    output wire         head_ready,
    input  wire [7:0]   head_model,
    input  wire [15:0]  head_frame_id,
    input  wire [7:0]   head_node_id,
    input  wire [7:0]   head_group,
    input  wire [7:0]   head_flags,
    input  wire [15:0]  head_c,
    input  wire [15:0]  head_h,
    input  wire [15:0]  head_w,
    input  wire [15:0]  head_tile_y,
    input  wire [15:0]  head_tile_x,
    input  wire [31:0]  head_byte_len,

    // payload stream: exactly ceil(byte_len/32) beats, the last one zero padded, tile_last on it
    input  wire         tile_valid,
    output wire         tile_ready,
    input  wire [255:0] tile_data,
    input  wire         tile_last,

    // DDR write requester W1
    output wire         wq_valid,
    input  wire         wq_ready,
    output wire [31:0]  wq_addr,
    output wire [255:0] wq_data,
    output wire [31:0]  wq_mask,
    output wire         wq_last,
    input  wire         wr_done,
    input  wire         wr_err,

    // commit towards the CPU / CSR
    output wire         commit_valid,
    output wire [31:0]  commit_addr,
    output wire [31:0]  commit_len,

    output wire         fault,
    output wire [7:0]   fault_code,
    output wire         progress,
    output wire         busy
);
    localparam integer RING_AW   = $clog2(RING_SIZE);
    localparam integer TOW       = $clog2(DMA_TIMEOUT) + 1;          // width of the write-ack timeout counter
    localparam [31:0]  RING_MASK = RING_SIZE - 32'd1;
    localparam [31:0]  MAX_PAYLOAD = 32'd6144;
    /* verilator lint_off UNUSEDPARAM */
    localparam [31:0]  CRC_M = 32'hEDB8_8320;
    /* verilator lint_on UNUSEDPARAM */

    localparam [2:0] H_IDLE = 3'd0, H_SPACE = 3'd1, H_PAY = 3'd2, H_PWAIT = 3'd3,
                     H_HEAD = 3'd4, H_HWAIT = 3'd5, H_FAULT = 3'd6;

    // ------------------------------------------------------------------ state
    reg [2:0]  state_q;
    reg [31:0] wr_q, rd_q;                    // monotonic ring counters
    reg [7:0]  model_q, node_q, group_q, flags_q;
    reg [15:0] frame_q, c_q, h_q, w_q, ty_q, tx_q;
    reg [12:0] blen_q;                        // true byte length (1..6144)
    reg [12:0] pad_q;                         // padded length (multiple of 32)
    reg [7:0]  beats_q;                       // payload beats of this record (1..192)
    reg [7:0]  beats_m1_q;                    // precomputed beats_q - 1
    reg [7:0]  bcnt_q;                        // payload beats accepted so far
    reg [RING_AW-1:0] poff_q;                 // ring offset of the next payload beat
    reg [31:0] crc_q;
    reg [3:0]  crc_cnt_q;                     // >0 while wd_q is being folded in 32-bit steps
    reg [2:0]  crc_idx_q;
    reg        fault_q;
    reg [7:0]  fcode_q;
    reg [31:0] wait_q;                        // space-wait counter (cycles since wait start / last ack)
    reg        commit_q;
    reg [31:0] commit_addr_q;
    reg        progress_q;

    // write request register (one beat)
    reg         wv_q;
    reg [31:0]  wa_q;
    reg [255:0] wd_q;
    reg [5:0]   out_q;                        // accepted, unacknowledged requests
    reg [TOW-1:0] to_q;                       // cycles without an ack while writes are outstanding
    // Replicated control flops for upper 128b of wd_q so the 288-FF CE never exceeds 160 loads
    // (prevents Gowin PnR from promoting u_hw CE onto LW ahead of dp_rst_rep[4]).
    (* syn_preserve = 1 *) reg [2:0] state_hi_q;
    (* syn_preserve = 1 *) reg       wv_hi_q;
    (* syn_preserve = 1 *) reg [5:0] out_hi_q;
    (* syn_preserve = 1 *) reg       fault_hi_q;
    (* syn_preserve = 1 *) reg [3:0] crc_cnt_hi_q;

    // ------------------------------------------------------------------ ring bookkeeping
    // used_q and free_q stay in [0, RING_SIZE]; keep RING_AW+1 bit accumulators and update free_q directly.
    localparam [RING_AW:0] RING_SIZE_AW = RING_SIZE[RING_AW:0];
    localparam [RING_AW-1:0] OFFSET_32  = 32;
    reg  [RING_AW:0] used_lo_q, free_lo_q;
    wire [31:0] used_w = {{(31-RING_AW){1'b0}}, used_lo_q};
    wire [31:0] free_w = {{(31-RING_AW){1'b0}}, free_lo_q};
    assign wr_ptr     = wr_q;
    assign rd_ptr     = rd_q;
    assign free_bytes = free_w;
    wire ack_ok = ack_valid && !(|ack_len[31:RING_AW+1]) && (ack_len[RING_AW:0] <= used_lo_q);

    // ------------------------------------------------------------------ descriptor checks
    wire        len_zero = (head_byte_len == 32'd0);
    wire        len_big  = (head_byte_len > MAX_PAYLOAD);
    wire [12:0] len_in   = head_byte_len[12:0];
    wire [12:0] pad_in   = {len_in[12:5], 5'd0} + ((len_in[4:0] != 5'd0) ? 13'd32 : 13'd0);
    wire [13:0] need_in  = {1'b0, pad_in} + 14'd32;
    wire        ring_small = ({18'd0, need_in} > RING_SIZE);
    wire        desc_bad = len_zero || len_big || ring_small;

    wire [13:0] need_q   = {1'b0, pad_q} + 14'd32;
    wire [31:0] need_q32 = {18'd0, need_q};
    wire        space_ok = !(|need_q32[31:RING_AW+1]) && (free_lo_q >= need_q32[RING_AW:0]);

    // ------------------------------------------------------------------ DDR request side
    wire        wq_accept = wv_q && wq_ready;
    wire [5:0]  out_eff   = out_q + {5'd0, wv_q};
    wire        can_load  = (!wv_q || wq_ready) && (out_eff < MAX_OUT) && !fault_q && (crc_cnt_q == 4'd0);
    wire        in_pay    = (state_q == H_PAY);
    wire        pay_take  = in_pay && tile_valid && can_load;
    wire        head_load = (state_q == H_HEAD) && can_load;
    wire [5:0]  out_eff_hi   = out_hi_q + {5'd0, wv_hi_q};
    (* syn_keep = 1 *) wire can_load_hi  = (!wv_hi_q || wq_ready) && (out_eff_hi < MAX_OUT) && !fault_hi_q && (crc_cnt_hi_q == 4'd0);
    (* syn_keep = 1 *) wire pay_take_hi  = (state_hi_q == H_PAY) && tile_valid && can_load_hi;
    (* syn_keep = 1 *) wire head_load_hi = (state_hi_q == H_HEAD) && can_load_hi;
    assign tile_ready = in_pay && can_load;
    assign head_ready = (state_q == H_IDLE) && !fault_q;

    assign wq_valid = wv_q;
    assign wq_addr  = wa_q;
    assign wq_data  = wd_q;
    assign wq_mask  = 32'hFFFF_FFFF;
    assign wq_last  = 1'b1;

    // ------------------------------------------------------------------ 32-bit serialized IEEE 802.3 CRC-32 (8 cycles / 256-bit beat)
    function [31:0] crc32_32;
        input [31:0] crc_in;
        input [31:0] d32;
        reg   [31:0] c;
        integer      b, i;
        begin
            c = crc_in;
            for (b = 0; b < 4; b = b + 1) begin
                c = c ^ {24'd0, d32[8*b +: 8]};
                for (i = 0; i < 8; i = i + 1)
                    c = c[0] ? ({1'b0, c[31:1]} ^ 32'hEDB88320) : {1'b0, c[31:1]};
            end
            crc32_32 = c;
        end
    endfunction

    // head record beat
    wire [255:0] head_beat = {
        ~crc_q,                                            // 28..31 crc32
        tx_q, ty_q,                                        // 26..27 tile_x, 24..25 tile_y
        19'd0, blen_q,                                     // 20..23 byte_len
        w_q, h_q,                                          // 18..19 W, 16..17 H
        c_q, group_q, node_q,                              // 14..15 C, 13 group, 12 node
        16'd0, frame_q,                                    // 8..11 frame_id
        flags_q, DTYPE, model_q, 8'd2,                     // 7 flags, 6 dtype, 5 model, 4 version
        32'h4548_4452                                      // 0..3 magic
    };

    wire [31:0] pay_addr  = ring_base + {{(32-RING_AW){1'b0}}, poff_q};
    wire [31:0] head_addr = ring_base + (wr_q & RING_MASK);

    // ------------------------------------------------------------------ fault events (first wins)
    wire last_beat  = (bcnt_q == beats_m1_q);
    wire ev_last    = pay_take && (tile_last != last_beat);
    wire ev_space   = (state_q == H_SPACE) && !space_ok && (wait_q >= wd_limit);
    wire ev_desc    = (state_q == H_IDLE) && head_valid && desc_bad;
    wire ev_dma     = wr_err || (((out_q != 6'd0) || wv_q) && ({{(32-TOW){1'b0}}, to_q} >= DMA_TIMEOUT));
    wire ev_size    = ev_last || ev_space || ev_desc;
    wire flt_ev     = !fault_q && (ev_dma || ev_size);
    wire [7:0] flt_code = ev_dma ? 8'h07 : 8'h08;
    wire all_acked  = (out_q == 6'd0) && !wv_q;
    // In H_HWAIT && all_acked, ev_last/ev_space/ev_desc are 0 and ((out_q!=0)||wv_q) is 0, so flt_ev == (!fault_q && wr_err).
    wire wr_inc_en  = !fault_q && !wr_err && (state_q == H_HWAIT) && all_acked;
    wire [RING_AW:0] wr_inc_v  = wr_inc_en ? need_q32[RING_AW:0] : {(RING_AW+1){1'b0}};
    wire [RING_AW:0] ack_dec_v = ack_ok    ? ack_len[RING_AW:0]  : {(RING_AW+1){1'b0}};

    // ------------------------------------------------------------------ control
    always @(posedge clk) begin
        if (!rst_n) begin
            state_q      <= H_IDLE;
            state_hi_q   <= H_IDLE;
            wr_q         <= 32'd0;
            rd_q         <= 32'd0;
            used_lo_q    <= {(RING_AW+1){1'b0}};
            free_lo_q    <= RING_SIZE_AW;
            bcnt_q       <= 8'd0;
            crc_cnt_q    <= 4'd0;
            crc_cnt_hi_q <= 4'd0;
            crc_idx_q    <= 3'd0;
            fault_q      <= 1'b0;
            fault_hi_q   <= 1'b0;
            fcode_q      <= 8'd0;
            wait_q       <= 32'd0;
            commit_q     <= 1'b0;
            progress_q   <= 1'b0;
            wv_q         <= 1'b0;
            wv_hi_q      <= 1'b0;
            out_q        <= 6'd0;
            out_hi_q     <= 6'd0;
            to_q         <= {TOW{1'b0}};
        end else begin
            commit_q   <= 1'b0;
            progress_q <= 1'b0;

            // ---- ring release (works in every state, also after a fault)
            if (ack_ok) rd_q <= rd_q + ack_len;
            used_lo_q <= used_lo_q + wr_inc_v - ack_dec_v;
            free_lo_q <= free_lo_q - wr_inc_v + ack_dec_v;

            // ---- write bookkeeping
            if (wq_accept) begin wv_q <= 1'b0; wv_hi_q <= 1'b0; end
            if (wq_accept && !wr_done) begin out_q <= out_q + 6'd1; out_hi_q <= out_hi_q + 6'd1; end
            else if (!wq_accept && wr_done && (out_q != 6'd0)) begin out_q <= out_q - 6'd1; out_hi_q <= out_hi_q - 6'd1; end
            if (wr_done) progress_q <= 1'b1;
            if (wr_done || ((out_q == 6'd0) && !wv_q)) to_q <= {TOW{1'b0}};
            else to_q <= to_q + 1'b1;

            if (flt_ev) begin
                fault_q    <= 1'b1;
                fault_hi_q <= 1'b1;
                fcode_q    <= flt_code;
                state_q    <= H_FAULT;
                state_hi_q <= H_FAULT;
                wv_q       <= 1'b0;
                wv_hi_q    <= 1'b0;
            end else if (!fault_q) begin
                case (state_q)
                    H_IDLE: begin
                        if (head_valid) begin           // desc_bad is caught by ev_desc
                            state_q    <= H_SPACE;
                            state_hi_q <= H_SPACE;
                            wait_q     <= 32'd0;
                        end
                    end
                    H_SPACE: begin
                        if (space_ok) begin
                            state_q    <= H_PAY;
                            state_hi_q <= H_PAY;
                            bcnt_q     <= 8'd0;
                        end else if (ack_valid) begin
                            wait_q <= 32'd0;
                        end else begin
                            wait_q <= wait_q + 32'd1;
                            // heartbeat: one progress pulse per 64 waiting cycles
                            if (wait_q[5:0] == 6'd63) progress_q <= 1'b1;
                        end
                    end
                    H_PAY: begin
                        if (pay_take) begin
                            bcnt_q       <= bcnt_q + 8'd1;
                            crc_cnt_q    <= 4'd8;
                            crc_cnt_hi_q <= 4'd8;
                            crc_idx_q    <= 3'd0;
                            progress_q   <= 1'b1;
                            wv_q         <= 1'b1;
                            wv_hi_q      <= 1'b1;
                            if (last_beat) begin state_q <= H_PWAIT; state_hi_q <= H_PWAIT; end
                        end
                    end
                    H_PWAIT: begin
                        if (all_acked && (crc_cnt_q == 4'd0)) begin state_q <= H_HEAD; state_hi_q <= H_HEAD; end
                    end
                    H_HEAD: begin
                        if (head_load) begin
                            wv_q       <= 1'b1;
                            wv_hi_q    <= 1'b1;
                            state_q    <= H_HWAIT;
                            state_hi_q <= H_HWAIT;
                        end
                    end
                    H_HWAIT: begin
                        if (all_acked) begin
                            state_q       <= H_IDLE;
                            state_hi_q    <= H_IDLE;
                            wr_q          <= wr_q + {18'd0, need_q};
                            commit_q      <= 1'b1;
                            commit_addr_q <= head_addr;
                            progress_q    <= 1'b1;
                        end
                    end
                    default: begin state_q <= H_IDLE; state_hi_q <= H_IDLE; end
                endcase
            end
            if (!flt_ev && !fault_q && (crc_cnt_q != 4'd0)) begin
                crc_idx_q    <= crc_idx_q + 3'd1;
                crc_cnt_q    <= crc_cnt_q - 4'd1;
                crc_cnt_hi_q <= crc_cnt_hi_q - 4'd1;
            end
        end
    end

    // ---- datapath registers (never reset)
    always @(posedge clk) begin
        if (state_q == H_IDLE && head_valid && !desc_bad) begin
            model_q  <= head_model;
            frame_q  <= head_frame_id;
            node_q   <= head_node_id;
            group_q  <= head_group;
            flags_q  <= head_flags;
            c_q      <= head_c;
            h_q      <= head_h;
            w_q      <= head_w;
            ty_q     <= head_tile_y;
            tx_q     <= head_tile_x;
            blen_q     <= len_in;
            pad_q      <= pad_in;
            beats_q    <= pad_in[12:5];
            beats_m1_q <= pad_in[12:5] - 8'd1;
        end
        if (state_q == H_SPACE)
            poff_q <= wr_q[RING_AW-1:0] + OFFSET_32;
        else if (pay_take)
            poff_q <= poff_q + OFFSET_32;
        if (pay_take) begin
            wd_q[127:0] <= tile_data[127:0];
            wa_q        <= pay_addr;
        end else if (head_load) begin
            wd_q[127:0] <= head_beat[127:0];
            wa_q        <= head_addr;
        end
        if (pay_take_hi) begin
            wd_q[255:128] <= tile_data[255:128];
        end else if (head_load_hi) begin
            wd_q[255:128] <= head_beat[255:128];
        end
        if (state_q == H_SPACE)
            crc_q <= 32'hFFFF_FFFF;
        else if (crc_cnt_q != 4'd0)
            crc_q <= crc32_32(crc_q, wd_q[{crc_idx_q, 5'd0} +: 32]);
    end

    assign commit_valid = commit_q;
    assign commit_addr  = commit_addr_q;
    assign commit_len   = {18'd0, need_q};        // stable during the commit pulse (descriptor registers change later)
    assign fault        = fault_q;
    assign fault_code   = fcode_q;
    assign progress     = progress_q;
    assign busy         = (state_q != H_IDLE);
endmodule
