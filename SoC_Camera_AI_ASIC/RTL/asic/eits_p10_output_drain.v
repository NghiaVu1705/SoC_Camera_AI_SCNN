// eits_p10_output_drain - P8-05 output head record + tile payload drain.
//
// P0 head record is 32 B:
//   word0 magic 0x45484452 ('EHDR')
//   word1 {flags[7:0], dtype[7:0], model[7:0], version=1}
//   word2 frame_id[31:0]
//   word3 {C[15:0], 8'h00, node_id[7:0]}
//   word4 {W[15:0], H[15:0]}
//   word5 byte_len[31:0]
//   word6 ddr_offset[31:0]  (absolute DDR address of the payload)
//   word7 crc32[31:0]       (Ethernet reflected CRC-32 over the payload)
//
// The payload tile is written first at head_addr+32, then the head is written
// with the final CRC.  This lets the CRC be computed while the tile streams
// without a second head write.  Payload <= 6144 B and a multiple of 32 B;
// otherwise the drain raises fault 0x08 (output overflow/ring full).
module eits_p10_output_drain #(
    parameter [31:0] RING_SIZE = 32'h0010_0000
) (
    input  wire         clk,
    input  wire         rst_n,

    input  wire [31:0]  ring_base,
    input  wire         ack_valid,
    input  wire [31:0]  ack_len,
    output wire [31:0]  wr_ptr,
    output wire [31:0]  rd_ptr,
    output wire [31:0]  free_bytes,

    // head descriptor input
    input  wire         head_valid,
    output wire         head_ready,
    input  wire [7:0]   head_model,
    input  wire [31:0]  head_frame_id,
    input  wire [7:0]   head_node_id,
    input  wire [7:0]   head_dtype,
    input  wire [7:0]   head_flags,
    input  wire [15:0]  head_c,
    input  wire [15:0]  head_h,
    input  wire [15:0]  head_w,
    input  wire [31:0]  head_byte_len,

    // tile payload stream (256-bit beats)
    input  wire         tile_valid,
    output wire         tile_ready,
    input  wire [255:0] tile_data,
    input  wire         tile_last,

    // DDR write port (one 256-bit beat per request)
    output reg          wr_valid,
    input  wire         wr_ready,
    output reg  [31:0]  wr_addr,
    output reg  [255:0] wr_data,
    output reg          wr_last,

    // commit to the CPU
    output reg          commit_valid,
    output reg  [31:0]  commit_addr,
    output reg  [31:0]  commit_len,

    output reg          fault,
    output reg  [7:0]   fault_code,
    output wire         busy
);
    localparam [2:0] O_IDLE = 3'd0, O_CAPTURE = 3'd1, O_CRC = 3'd2,
                     O_WRITE = 3'd3, O_HEAD = 3'd4, O_FAULT = 3'd5;

    reg [2:0]   state;
    reg         wr_issued;
    reg [31:0]  r_wr, r_rd;
    reg [31:0]  head_addr;
    reg [31:0]  payload_addr;
    reg [31:0]  next_wr;
    reg [31:0]  byte_len_r;
    reg [7:0]   model_r, node_r, dtype_r, flags_r;
    reg [31:0]  frame_r;
    reg [15:0]  c_r, h_r, w_r;
    reg [31:0]  beat_total, beat_cnt;
    reg [255:0] beat_r;
    reg [31:0]  crc_r;
    reg [5:0]   crc_idx;

    assign head_ready = (state == O_IDLE);
    assign busy = (state != O_IDLE);
    assign wr_ptr = r_wr;
    assign rd_ptr = r_rd;
    localparam [31:0] RING_MASK = RING_SIZE - 32'd1;
    wire [31:0] used_bytes = (r_wr - r_rd) & RING_MASK;
    assign free_bytes = RING_SIZE - used_bytes;

    function [31:0] crc32_byte(input [31:0] c, input [7:0] b);
        integer i;
        reg [31:0] x;
        reg [7:0]  y;
        begin
            x = c;
            y = b;
            for (i = 0; i < 8; i = i + 1) begin
                if (x[0] ^ y[0]) x = (x >> 1) ^ 32'hEDB8_8320;
                else                x = x >> 1;
                y = y >> 1;
            end
            crc32_byte = x;
        end
    endfunction

    wire [255:0] head_beat = {
        32'hFFFF_FFFF ^ crc_r,                 // word7 crc32
        ring_base + head_addr + 32'd32,        // word6 absolute payload address
        byte_len_r,                            // word5
        {w_r, h_r},                            // word4
        {c_r, 8'h00, node_r},                  // word3
        frame_r,                               // word2
        {flags_r, dtype_r, model_r, 8'h01},    // word1
        32'h4548_4452                          // word0 'EHDR'
    };

    always @(posedge clk) begin
        if (!rst_n) begin
            state       <= O_IDLE;
            r_wr        <= 32'd0;
            r_rd        <= 32'd0;
            head_addr   <= 32'd0;
            payload_addr<= 32'd0;
            next_wr     <= 32'd0;
            byte_len_r  <= 32'd0;
            model_r     <= 8'd0;
            node_r      <= 8'd0;
            dtype_r     <= 8'd0;
            flags_r     <= 8'd0;
            frame_r     <= 32'd0;
            c_r         <= 16'd0;
            h_r         <= 16'd0;
            w_r         <= 16'd0;
            beat_total  <= 32'd0;
            beat_cnt    <= 32'd0;
            beat_r      <= 256'd0;
            crc_r       <= 32'hFFFF_FFFF;
            crc_idx     <= 6'd0;
            wr_valid    <= 1'b0;
            wr_issued   <= 1'b0;
            wr_addr     <= 32'd0;
            wr_data     <= 256'd0;
            wr_last     <= 1'b0;
            commit_valid<= 1'b0;
            commit_addr <= 32'd0;
            commit_len  <= 32'd0;
            fault       <= 1'b0;
            fault_code  <= 8'd0;
        end else begin
            commit_valid<= 1'b0;
            wr_valid    <= 1'b0;
            wr_last     <= 1'b0;

            // ring release
            if (ack_valid) begin
                if (ack_len <= used_bytes) r_rd <= (r_rd + ack_len) & RING_MASK;
            end

            case (state)
                O_IDLE: begin
                    if (head_valid && head_ready) begin
                        fault <= 1'b0;
                        if ((head_byte_len == 32'd0) || (head_byte_len > 32'd6144) ||
                            (head_byte_len[4:0] != 5'd0)) begin
                            fault <= 1'b1;
                            fault_code <= 8'h08;
                            state <= O_FAULT;
                        end else if (free_bytes < (head_byte_len + 32'd32)) begin
                            fault <= 1'b1;
                            fault_code <= 8'h08;
                            state <= O_FAULT;
                        end else begin
                            head_addr    <= r_wr;
                            payload_addr <= (r_wr + 32'd32) & RING_MASK;
                            next_wr      <= (r_wr + 32'd32 + head_byte_len) & RING_MASK;
                            byte_len_r   <= head_byte_len;
                            model_r      <= head_model;
                            frame_r      <= head_frame_id;
                            node_r       <= head_node_id;
                            dtype_r      <= head_dtype;
                            flags_r      <= head_flags;
                            c_r          <= head_c;
                            h_r          <= head_h;
                            w_r          <= head_w;
                            beat_total   <= head_byte_len >> 5;
                            beat_cnt     <= 32'd0;
                            crc_r        <= 32'hFFFF_FFFF;
                            crc_idx      <= 6'd0;
                            state        <= O_CAPTURE;
                        end
                    end
                end

                O_CAPTURE: begin
                    if (tile_valid && tile_ready) begin
                        if (tile_last != (beat_cnt + 32'd1 == beat_total)) begin
                            fault <= 1'b1;
                            fault_code <= 8'h08;
                            state <= O_FAULT;
                        end else begin
                            beat_r   <= tile_data;
                            crc_idx  <= 6'd0;
                            state    <= O_CRC;
                        end
                    end
                end

                O_CRC: begin
                    crc_r   <= crc32_byte(crc_r, beat_r[crc_idx*8 +: 8]);
                    crc_idx <= crc_idx + 6'd1;
                    if (crc_idx == 6'd31) begin
                        state <= O_WRITE;
                        wr_issued <= 1'b0;
                    end
                end

                O_WRITE: begin
                    wr_valid <= 1'b1;
                    wr_addr  <= ring_base + payload_addr;
                    wr_data  <= beat_r;
                    wr_last  <= (beat_cnt + 32'd1 == beat_total);
                    if (!wr_issued) begin
                        wr_issued <= 1'b1;
                    end else if (wr_ready) begin
                        wr_valid <= 1'b0;
                        wr_issued <= 1'b0;
                        payload_addr <= (payload_addr + 32'd32) & RING_MASK;
                        beat_cnt <= beat_cnt + 32'd1;
                        if (beat_cnt + 32'd1 == beat_total) begin
                            state <= O_HEAD;
                            wr_issued <= 1'b0;
                        end else begin
                            state <= O_CAPTURE;
                        end
                    end
                end

                O_HEAD: begin
                    wr_valid <= 1'b1;
                    wr_addr  <= ring_base + head_addr;
                    wr_data  <= head_beat;
                    wr_last  <= 1'b1;
                    if (!wr_issued) begin
                        wr_issued <= 1'b1;
                    end else if (wr_ready) begin
                        wr_valid    <= 1'b0;
                        wr_issued   <= 1'b0;
                        commit_valid<= 1'b1;
                        commit_addr <= ring_base + head_addr;
                        commit_len  <= byte_len_r + 32'd32;
                        r_wr        <= next_wr;
                        state       <= O_IDLE;
                    end
                end

                O_FAULT: begin
                    state <= O_IDLE;
                end

                default: state <= O_IDLE;
            endcase
        end
    end

    assign tile_ready = (state == O_CAPTURE);
endmodule
