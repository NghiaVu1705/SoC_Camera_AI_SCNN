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
    reg [7:0]  bcnt_q;                        // payload beats accepted so far
    reg [RING_AW-1:0] poff_q;                 // ring offset of the next payload beat
    reg [31:0] crc_q;
    reg        crc_go_q;                      // wd_q holds a payload beat whose CRC is not folded yet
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

    // ------------------------------------------------------------------ ring bookkeeping
    wire [31:0] used_w = wr_q - rd_q;
    wire [31:0] free_w = RING_SIZE - used_w;
    assign wr_ptr     = wr_q;
    assign rd_ptr     = rd_q;
    assign free_bytes = free_w;
    wire ack_ok = ack_valid && (ack_len <= used_w);

    // ------------------------------------------------------------------ descriptor checks
    wire        len_zero = (head_byte_len == 32'd0);
    wire        len_big  = (head_byte_len > MAX_PAYLOAD);
    wire [12:0] len_in   = head_byte_len[12:0];
    wire [12:0] pad_in   = {len_in[12:5], 5'd0} + ((len_in[4:0] != 5'd0) ? 13'd32 : 13'd0);
    wire [13:0] need_in  = {1'b0, pad_in} + 14'd32;
    wire        ring_small = ({18'd0, need_in} > RING_SIZE);
    wire        desc_bad = len_zero || len_big || ring_small;

    wire [13:0] need_q   = {1'b0, pad_q} + 14'd32;
    wire        space_ok = (free_w >= {18'd0, need_q});

    // ------------------------------------------------------------------ DDR request side
    wire        wq_accept = wv_q && wq_ready;
    wire [5:0]  out_eff   = out_q + {5'd0, wv_q};
    wire        can_load  = (!wv_q || wq_ready) && (out_eff < MAX_OUT) && !fault_q;
    wire        in_pay    = (state_q == H_PAY);
    wire        pay_take  = in_pay && tile_valid && can_load;
    wire        head_load = (state_q == H_HEAD) && can_load;
    assign tile_ready = in_pay && can_load;
    assign head_ready = (state_q == H_IDLE) && !fault_q;

    assign wq_valid = wv_q;
    assign wq_addr  = wa_q;
    assign wq_data  = wd_q;
    assign wq_mask  = 32'hFFFF_FFFF;
    assign wq_last  = 1'b1;

    // ------------------------------------------------------------------ parallel CRC-32 (256 bit / cycle)
    // CRC mask table, generated and verified by tools/tensor_writer_crc_gen.py (--check this file, --selftest vs zlib):
    // next[j] = ^({crc, d} & CRC_M[288*j +: 288]), d[8*i+b] = bit b of byte i of the beat, byte 0 first.
    localparam [9215:0] CRC_M = 9216'hba241089826880efa40da72d78c17d03f5a36f178bc1851a6378032be771ea80ba241089e73618cdc35cc098760b74bbc4a1c3820f72d89c4e21479752c402be14c91fc0e73618cdc9bf1cefe3c6e0a39f081d709a919cc2f21a0359acd126d1ca1a0274ed156560c9bf1cef64df8e7771e37051cf840eb84d48ce61790d01acd6689368e50d013a768ab2b064df8e77884bd7b2ba9938c743cfa0715e651a334925efc1e0f5ccae11fe83b6dc34b3d8884bd7b2fe01fb50df241c8c05ea7715d7f3f01a513198f77bbb634d6b8742f0896bb36cfe01fb507f00fda86f920e4602f53b8aebf9f80d2898cc7bbdddb1a6b5c3a17844b5d9b67f00fda885a46e5db5a187cca5773ae80d3d810561ef092a552f5dc93999d397c52b065b85a46e5d78f627a7d8b84309f6b63a597e5fbd814554eb82a1562bfeffb4eae005e469ad78f627a7bc7b13d36c5c2184fb5b1d2cbf2fdec0a2aa75c150ab15ff7fda757002f234d6bc7b13d3e4199960b446902dd9a029bb27569263a4f655f723940fe5dc953993e608f0ebe41999604828dc39d84bc8f948ddb3f0eb6a343227d845ec1a0b82e88d329fe2147592f54828dc391e307e95ee4d649300637ed50d74671ae64f4de186c4446e25e14cdaed4b23fa1e307e950f183f4a7726b2498031bf6a86ba338d7327a6f0c362223712f0a66d76a591fd0f183f4a878c1fa53b935924c018dfb5435d19c6b993d37861b1111b89785336bb52c8fe878c1fa543c60fd21dc9ac92600c6fdaa1ae8ce35cc9e9bc30d8888dc4bc299b5da9647f43c60fd21bc717608c8c56a6940b90c028163b725bc79bc993adc15c812617e649a558bf1bc717608de38bb046462b534a05c860140b1db92de3cde4c9d6e0ae40930bf324d2ac5f8de38bb0c6f1c5d8232315a9a502e4300a058edc96f1e6f264eb7057204985f99269562fc6f1c5d8e378e2ec11918ad4d28172180502c76e4b78f3793275b82b9024c2fcc934ab17e378e2ecf1bc717608c8c56a6940b90c028163b725bc79bc993adc15c812617e649a558bf1bc7176f8de38bb046462b534a05c860140b1db92de3cde4c9d6e0ae40930bf324d2ac5f8de38bb464b0cd4805ab1b53e5d896e786125ee3ccc7178ad8f321f117c9b747e577fe2464b0cd4990196e3c245d8353b23639a44f1eff4ebc557abdd061c15ebc64e91d85a5571990196e3cc80cb716122ec1a9d91b1cd2278f7fa75e2abd5ee830e0af5e32748ec2d2ab8cc80cb71664065b83091760d4ec8d8e6913c7bfd3af155eaf74187057af193a47616955c664065b8890422559a203be90369cb5e305f40fd68dbc5e2f0614698de00caf9dc7aa02e890422554482112a4d101df481b4e5af182fa07eb46de2f17830a34c6f00657cee3d50174482112aa241089526880efa40da72d78c17d03f5a36f178bc1851a6378032be771ea80ba2410895d120844a1344077d206d396bc60be81fad1b78bc5e0c28d31bc0195f3b8f5405d120844ae890422509a203be90369cb5e305f40fd68dbc5e2f0614698de00caf9dc7aa02e89042257448211204d101df481b4e5af182fa07eb46de2f17830a34c6f00657cee3d50174482112;
    function [31:0] crc32_256;
        input [31:0]  crc_in;
        input [255:0] d;
        reg [287:0]   v;
        reg [31:0]    r;
        integer       j;
        begin
            v = {crc_in, d};
            for (j = 0; j < 32; j = j + 1)
                r[j] = ^(v & CRC_M[288*j +: 288]);
            crc32_256 = r;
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
    wire last_beat  = (bcnt_q + 8'd1 == beats_q);
    wire ev_last    = pay_take && (tile_last != last_beat);
    wire ev_space   = (state_q == H_SPACE) && !space_ok && (wait_q >= wd_limit);
    wire ev_desc    = (state_q == H_IDLE) && head_valid && desc_bad;
    wire ev_dma     = wr_err || (((out_q != 6'd0) || wv_q) && ({{(32-TOW){1'b0}}, to_q} >= DMA_TIMEOUT));
    wire ev_size    = ev_last || ev_space || ev_desc;
    wire flt_ev     = !fault_q && (ev_dma || ev_size);
    wire [7:0] flt_code = ev_dma ? 8'h07 : 8'h08;
    wire all_acked  = (out_q == 6'd0) && !wv_q;

    // ------------------------------------------------------------------ control
    always @(posedge clk) begin
        if (!rst_n) begin
            state_q    <= H_IDLE;
            wr_q       <= 32'd0;
            rd_q       <= 32'd0;
            bcnt_q     <= 8'd0;
            crc_go_q   <= 1'b0;
            fault_q    <= 1'b0;
            fcode_q    <= 8'd0;
            wait_q     <= 32'd0;
            commit_q   <= 1'b0;
            progress_q <= 1'b0;
            wv_q       <= 1'b0;
            out_q      <= 6'd0;
            to_q       <= {TOW{1'b0}};
        end else begin
            commit_q   <= 1'b0;
            progress_q <= 1'b0;
            crc_go_q   <= 1'b0;

            // ---- ring release (works in every state, also after a fault)
            if (ack_ok) rd_q <= rd_q + ack_len;

            // ---- write bookkeeping
            if (wq_accept) wv_q <= 1'b0;
            if (wq_accept && !wr_done) out_q <= out_q + 6'd1;
            else if (!wq_accept && wr_done && (out_q != 6'd0)) out_q <= out_q - 6'd1;
            if (wr_done) progress_q <= 1'b1;
            if (wr_done || ((out_q == 6'd0) && !wv_q)) to_q <= {TOW{1'b0}};
            else to_q <= to_q + 1'b1;

            if (flt_ev) begin
                fault_q <= 1'b1;
                fcode_q <= flt_code;
                state_q <= H_FAULT;
                wv_q    <= 1'b0;
            end else if (!fault_q) begin
                case (state_q)
                    H_IDLE: begin
                        if (head_valid) begin           // desc_bad is caught by ev_desc
                            state_q <= H_SPACE;
                            wait_q  <= 32'd0;
                        end
                    end
                    H_SPACE: begin
                        if (space_ok) begin
                            state_q <= H_PAY;
                            bcnt_q  <= 8'd0;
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
                            bcnt_q     <= bcnt_q + 8'd1;
                            crc_go_q   <= 1'b1;
                            progress_q <= 1'b1;
                            wv_q       <= 1'b1;
                            if (last_beat) state_q <= H_PWAIT;
                        end
                    end
                    H_PWAIT: begin
                        if (all_acked && !crc_go_q) state_q <= H_HEAD;
                    end
                    H_HEAD: begin
                        if (head_load) begin
                            wv_q    <= 1'b1;
                            state_q <= H_HWAIT;
                        end
                    end
                    H_HWAIT: begin
                        if (all_acked) begin
                            state_q       <= H_IDLE;
                            wr_q          <= wr_q + {18'd0, need_q};
                            commit_q      <= 1'b1;
                            commit_addr_q <= head_addr;
                            progress_q    <= 1'b1;
                        end
                    end
                    default: state_q <= H_IDLE;
                endcase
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
            blen_q   <= len_in;
            pad_q    <= pad_in;
            beats_q  <= pad_in[12:5];
        end
        if (state_q == H_SPACE)
            poff_q <= wr_q[RING_AW-1:0] + 32;
        else if (pay_take)
            poff_q <= poff_q + 32;
        if (pay_take) begin
            wd_q <= tile_data;
            wa_q <= pay_addr;
        end else if (head_load) begin
            wd_q <= head_beat;
            wa_q <= head_addr;
        end
        if (state_q == H_SPACE)
            crc_q <= 32'hFFFF_FFFF;
        else if (crc_go_q)
            crc_q <= crc32_256(crc_q, wd_q);
    end

    assign commit_valid = commit_q;
    assign commit_addr  = commit_addr_q;
    assign commit_len   = {18'd0, need_q};        // stable during the commit pulse (descriptor registers change later)
    assign fault        = fault_q;
    assign fault_code   = fcode_q;
    assign progress     = progress_q;
    assign busy         = (state_q != H_IDLE);
endmodule
