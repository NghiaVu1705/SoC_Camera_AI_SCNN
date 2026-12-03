// eits_p10_event_spool - P8-08 event header + DDR spool ring.
//
// 32-byte header (little-endian words):
//   word0 'EITS' 0x53544945
//   word1 {length[15:0], type[7:0], version[7:0]}
//   word2 seq
//   word3 timestamp[31:0]
//   word4 timestamp[63:32]
//   word5 site
//   word6 track
//   word7 {crc16[15:0], flags[15:0]}
// CRC16 is CCITT (poly 0x1021, init 0xFFFF) over header bytes 0..29.
// The header beat is written first, then the payload beats.  event_len is the
// total packet length (32..512); payload beats = floor((event_len-1)/32).
module eits_p10_event_spool #(
    parameter [31:0] RING_SIZE = 32'h0100_0000
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire [31:0]  ring_base,
    input  wire         event_valid,
    output wire         event_ready,
    input  wire [7:0]   ev_version,
    input  wire [7:0]   ev_type,
    input  wire [15:0]  ev_len,
    input  wire [63:0]  ev_timestamp,
    input  wire [31:0]  ev_site,
    input  wire [31:0]  ev_track,
    input  wire [15:0]  ev_flags,
    input  wire         payload_valid,
    output wire         payload_ready,
    input  wire [255:0] payload_data,
    input  wire         payload_last,
    input  wire         ack_valid,
    input  wire [31:0]  ack_len,
    output reg          wr_valid,
    input  wire         wr_ready,
    output reg  [31:0]  wr_addr,
    output reg  [255:0] wr_data,
    output reg          wr_last,
    output reg          commit_valid,
    output reg  [31:0]  commit_addr,
    output reg  [15:0]  commit_len,
    output reg  [31:0]  seq,
    output wire [31:0]  wr_ptr,
    output wire [31:0]  rd_ptr,
    output wire [31:0]  free_bytes,
    output reg          fault,
    output reg  [7:0]   fault_code,
    output wire         busy
);
    localparam [2:0] E_IDLE = 3'd0, E_CRC = 3'd1, E_HEAD = 3'd2,
                     E_PAYLOAD = 3'd3, E_WRPAY = 3'd4, E_COMMIT = 3'd5,
                     E_FAULT = 3'd6;

    reg [2:0]   state;
    reg [31:0]  r_wr, r_rd;
    reg [31:0]  entry_addr;
    reg [31:0]  pay_addr;
    reg [31:0]  next_wr;
    reg [15:0]  len_r;
    reg [7:0]   version_r, type_r;
    reg [63:0]  ts_r;
    reg [31:0]  site_r, track_r;
    reg [15:0]  flags_r;
    reg [31:0]  seq_r;
    reg [239:0] hdr30;
    reg [15:0]  crc_r;
    reg [5:0]   crc_idx;
    reg [7:0]   pay_beats, pay_cnt;
    reg [255:0] pay_data_r;
    reg         wr_issued;

    assign event_ready = (state == E_IDLE);
    assign payload_ready = (state == E_PAYLOAD);
    assign busy = (state != E_IDLE);
    localparam [31:0] RING_MASK = RING_SIZE - 32'd1;
    assign wr_ptr = r_wr & RING_MASK;
    assign rd_ptr = r_rd & RING_MASK;
    wire [31:0] used_bytes = r_wr - r_rd;
    assign free_bytes = RING_SIZE - used_bytes;

    wire [15:0] ev_beats16 = (ev_len - 16'd1) >> 5;
    wire [31:0] ev_beats32 = {16'd0, ev_beats16};
    wire [31:0] ev_bytes32 = ev_beats32 << 5;

    function [15:0] crc16_byte(input [15:0] c, input [7:0] b);
        integer i;
        reg [15:0] x;
        reg [7:0] y;
        begin
            x = c; y = b;
            for (i = 0; i < 8; i = i + 1) begin
                if ((x[15] ^ y[7]) != 1'b0) x = (x << 1) ^ 16'h1021;
                else                         x = x << 1;
                y = y << 1;
            end
            crc16_byte = x;
        end
    endfunction

    wire [255:0] head_beat = {crc_r[15:0], flags_r, track_r, site_r,
                              ts_r, seq_r,
                              len_r, type_r, version_r,
                              32'h5354_4945};

    always @(posedge clk) begin
        if (!rst_n) begin
            state       <= E_IDLE;
            r_wr        <= 32'd0;
            r_rd        <= 32'd0;
            entry_addr  <= 32'd0;
            pay_addr    <= 32'd0;
            next_wr     <= 32'd0;
            len_r       <= 16'd0;
            version_r   <= 8'd0;
            type_r      <= 8'd0;
            ts_r        <= 64'd0;
            site_r      <= 32'd0;
            track_r     <= 32'd0;
            flags_r     <= 16'd0;
            seq_r       <= 32'd0;
            hdr30       <= 240'd0;
            crc_r       <= 16'hFFFF;
            crc_idx     <= 6'd0;
            pay_beats   <= 8'd0;
            pay_cnt     <= 8'd0;
            pay_data_r  <= 256'd0;
            wr_issued   <= 1'b0;
            wr_valid    <= 1'b0;
            wr_addr     <= 32'd0;
            wr_data     <= 256'd0;
            wr_last     <= 1'b0;
            commit_valid<= 1'b0;
            commit_addr <= 32'd0;
            commit_len  <= 16'd0;
            seq         <= 32'd0;
            fault       <= 1'b0;
            fault_code  <= 8'd0;
        end else begin
            commit_valid <= 1'b0;
            wr_valid     <= 1'b0;
            wr_last      <= 1'b0;

            if (ack_valid) begin
                if (ack_len <= used_bytes) r_rd <= r_rd + ack_len;
            end

            case (state)
                E_IDLE: begin
                    if (event_valid && event_ready) begin
                        fault <= 1'b0;
                        if ((ev_len < 16'd32) || (ev_len > 16'd512) ||
                            (free_bytes < (32'd32 + ev_bytes32))) begin
                            fault <= 1'b1;
                            fault_code <= 8'h08;
                            state <= E_FAULT;
                        end else begin
                            entry_addr <= r_wr & RING_MASK;
                            next_wr    <= r_wr + 32'd32 + ev_bytes32;
                            len_r      <= ev_len;
                            version_r  <= ev_version;
                            type_r     <= ev_type;
                            ts_r       <= ev_timestamp;
                            site_r     <= ev_site;
                            track_r    <= ev_track;
                            flags_r    <= ev_flags;
                            seq_r      <= seq;
                            pay_beats  <= ev_beats16[7:0];
                            pay_cnt    <= 8'd0;
                            crc_r      <= 16'hFFFF;
                            crc_idx    <= 6'd0;
                            hdr30      <= {ev_flags, ev_track, ev_site,
                                           ev_timestamp, seq,
                                           ev_len, ev_type, ev_version,
                                           32'h5354_4945};
                            state      <= E_CRC;
                        end
                    end
                end

                E_CRC: begin
                    crc_r   <= crc16_byte(crc_r[15:0], hdr30[crc_idx*8 +: 8]);
                    crc_idx <= crc_idx + 6'd1;
                    if (crc_idx == 6'd29) begin
                        state <= E_HEAD;
                        wr_issued <= 1'b0;
                    end
                end

                E_HEAD: begin
                    wr_valid <= 1'b1;
                    wr_addr  <= ring_base + entry_addr;
                    wr_data  <= head_beat;
                    wr_last  <= (pay_beats == 8'd0);
                    if (!wr_issued) begin
                        wr_issued <= 1'b1;
                    end else if (wr_ready) begin
                        wr_issued <= 1'b0;
                        wr_valid  <= 1'b0;
                        pay_addr  <= (entry_addr + 32'd32) & RING_MASK;
                        if (pay_beats == 8'd0) state <= E_COMMIT;
                        else                   state <= E_PAYLOAD;
                    end
                end

                E_PAYLOAD: begin
                    if (payload_valid && payload_ready) begin
                        if (payload_last != (pay_cnt + 8'd1 == pay_beats)) begin
                            fault <= 1'b1;
                            fault_code <= 8'h08;
                            state <= E_FAULT;
                        end else begin
                            pay_data_r <= payload_data;
                            state      <= E_WRPAY;
                            wr_issued  <= 1'b0;
                        end
                    end
                end

                E_WRPAY: begin
                    wr_valid <= 1'b1;
                    wr_addr  <= ring_base + pay_addr;
                    wr_data  <= pay_data_r;
                    wr_last  <= (pay_cnt + 8'd1 == pay_beats);
                    if (!wr_issued) begin
                        wr_issued <= 1'b1;
                    end else if (wr_ready) begin
                        wr_issued <= 1'b0;
                        wr_valid  <= 1'b0;
                        pay_addr  <= (pay_addr + 32'd32) & RING_MASK;
                        pay_cnt   <= pay_cnt + 8'd1;
                        if (pay_cnt + 8'd1 == pay_beats) state <= E_COMMIT;
                        else                             state <= E_PAYLOAD;
                    end
                end

                E_COMMIT: begin
                    commit_valid <= 1'b1;
                    commit_addr  <= ring_base + entry_addr;
                    commit_len   <= 16'd32 + ({{8'd0, pay_beats}} << 5);
                    seq          <= seq + 32'd1;
                    r_wr         <= next_wr;
                    state        <= E_IDLE;
                end

                E_FAULT: state <= E_IDLE;

                default: state <= E_IDLE;
            endcase
        end
    end
endmodule
