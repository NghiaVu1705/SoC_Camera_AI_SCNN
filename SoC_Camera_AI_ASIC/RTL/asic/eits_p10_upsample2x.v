// eits_p10_upsample2x - P8-06 nearest 2x2 upsample.
//
// One S8 input sample produces one 2x2 output block (four identical samples)
// per cycle.  The caller consumes out_row/out_col to write the two output
// rows.  No multipliers are used.  `in_last` marks the last pixel of an input
// row; `out_last` marks the final block of the final row.
module eits_p10_upsample2x (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [9:0]  width,
    input  wire [9:0]  height,
    input  wire        in_valid,
    output wire        in_ready,
    input  wire [7:0]  in_data,
    input  wire        in_last,
    output reg         out_valid,
    input  wire        out_ready,
    output reg  [31:0] out_data,
    output reg  [9:0]  out_row,
    output reg  [9:0]  out_col,
    output reg         out_last
);
    reg [9:0] row, col;
    assign in_ready = rst_n && (!out_valid || out_ready);
    wire accept = in_valid && in_ready;

    always @(posedge clk) begin
        if (!rst_n) begin
            row       <= 10'd0;
            col       <= 10'd0;
            out_valid <= 1'b0;
            out_data  <= 32'd0;
            out_row   <= 10'd0;
            out_col   <= 10'd0;
            out_last  <= 1'b0;
        end else begin
            if (in_ready) out_valid <= in_valid;
            if (accept) begin
                out_data <= {4{in_data}};
                out_row  <= {row[8:0], 1'b0};
                out_col  <= {col[8:0], 1'b0};
                out_last <= in_last && (row == (height - 10'd1)) && (col == (width - 10'd1));
                if (in_last) begin
                    col <= 10'd0;
                    if (row == (height - 10'd1)) row <= 10'd0;
                    else                         row <= row + 10'd1;
                end else begin
                    col <= col + 10'd1;
                end
            end
        end
    end
endmodule
