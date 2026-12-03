// eits_p10_crc8_120 - CRC-8 (poly 0x07, init 0xFF) over a 120-bit message.
//
// The P10 descriptor stores its checksum in bits [7:0] of the 128-bit word.
// The protected field is bits [127:8].  This engine processes that field
// MSB-first, one bit per clock, so the long XOR chain is not in a single
// combinational path.  A new `start` is ignored while `busy` is high.
module eits_p10_crc8_120 (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         start,
    input  wire [119:0] data,
    output reg          busy,
    output reg          done,
    output reg  [7:0]   crc
);
    reg [119:0] sh;
    reg [6:0]   bit_idx;
    reg [7:0]   c;
    wire        msb = sh[119];
    wire [7:0]  c_next = {c[6:0], 1'b0} ^ ((c[7] ^ msb) ? 8'h07 : 8'h00);

    always @(posedge clk) begin
        if (!rst_n) begin
            sh      <= 120'd0;
            bit_idx <= 7'd0;
            c       <= 8'hFF;
            busy    <= 1'b0;
            done    <= 1'b0;
            crc     <= 8'hFF;
        end else begin
            done <= 1'b0;
            if (start && !busy) begin
                sh      <= data;
                bit_idx <= 7'd119;
                c       <= 8'hFF;
                busy    <= 1'b1;
            end else if (busy) begin
                c  <= c_next;
                sh <= {sh[118:0], 1'b0};
                if (bit_idx == 7'd0) begin
                    busy <= 1'b0;
                    done <= 1'b1;
                    crc  <= c_next;
                end else begin
                    bit_idx <= bit_idx - 7'd1;
                end
            end
        end
    end
endmodule
