// eits_p10_requant_lane_r2 - CR-P0-03 P10 RQ variant.
//
// Same numerical behavior and ports as the pinned eits_requant_lane, with one
// extra pipeline stage in the rounding decision.  The canonical file is not
// modified.  Latency is 6 clocks (canonical is 5); valid/tag/error pipelines
// are extended to six stages so stall behavior is preserved.
//
// Stage map:
//   0 input/product
//   1 magnitude/shift/sign
//   2 shifted magnitude + remainder + halfway
//   3 RNE round decision (registered)
//   4 rounded magnitude (registered)
//   5 clamp/scaled32/output registers
module eits_p10_requant_lane_r2 #(
    parameter TAG_W = 32
) (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               in_valid,
    output wire               in_ready,
    input  wire signed [31:0] in_acc,
    input  wire [23:0]        in_multiplier,
    input  wire [5:0]         in_shift,
    input  wire               in_relu,
    input  wire [TAG_W-1:0]   in_tag,
    output wire               out_valid,
    input  wire               out_ready,
    output wire signed [7:0]  out_value,
    output wire               out_error,
    output wire [TAG_W-1:0]   out_tag,
    output wire signed [31:0] out_scaled32,
    output wire               out_scaled32_error
);
    reg [5:0] valid;
    wire advance = !valid[5] || out_ready;
    assign in_ready = advance;
    assign out_valid = valid[5];

    // stage 0
    /* verilator lint_off UNUSEDSIGNAL */
    reg signed [62:0] product;   // bits 61:56 are sign/guard only
    /* verilator lint_on UNUSEDSIGNAL */
    reg [5:0] shift0;
    reg relu0, err0;
    reg [TAG_W-1:0] tag0;

    // stage 1
    reg [55:0] magnitude1;
    reg [5:0] shift1;
    reg sign1, relu1, err1;
    reg [TAG_W-1:0] tag1;

    // stage 2
    reg [55:0] shifted2, rem2, half2;
    reg [5:0] shift1_2;
    reg sign2, relu2, err2;
    reg [TAG_W-1:0] tag2;

    // stage 3
    reg round_up3;
    reg [55:0] shifted3;
    reg negative3, relu3, err3;
    reg [TAG_W-1:0] tag3;

    // stage 4
    reg [55:0] magnitude_rounded4;
    reg negative4, relu4, err4;
    reg [TAG_W-1:0] tag4;

    // stage 5
    reg signed [7:0] value5;
    reg signed [31:0] scaled32_5;
    reg scaled32_error5, err5;
    reg [TAG_W-1:0] tag5;

    wire signed [26:0] multiplier27 = $signed({3'b000, in_multiplier});
    wire signed [35:0] accumulator36 = $signed({{4{in_acc[31]}}, in_acc});
    wire [55:0] absolute_product = product[62] ? (~product[55:0] + 56'd1)
                                               : product[55:0];

    // stage-2 combinational helpers (inputs are registered at stage 1)
    wire [55:0] shifted_c = magnitude1 >> shift1;
    wire [55:0] rem_mask_c = (56'd1 << shift1) - 56'd1;
    wire [55:0] rem_c = magnitude1 & rem_mask_c;
    wire [55:0] half_c = (shift1 == 6'd0) ? 56'd0 : (56'd1 << (shift1 - 6'd1));

    // stage-3 combinational decision (inputs are registered at stage 2)
    wire round_c = (shift1_2 != 6'd0) &&
                   ((rem2 > half2) || ((rem2 == half2) && shifted2[0]));

    // stage-4/5 combinational
    wire [55:0] rounded_mag_c = shifted3 + {55'b0, round_up3};
    wire signed [63:0] rounded_c = negative4
        ? -$signed({8'b0, magnitude_rounded4})
        :  $signed({8'b0, magnitude_rounded4});
    wire scaled32_fits = rounded_c[63:32] == {32{rounded_c[31]}};

    assign out_value = value5;
    assign out_error = err5;
    assign out_tag = tag5;
    assign out_scaled32 = scaled32_5;
    assign out_scaled32_error = scaled32_error5;

    always @(posedge clk) begin
        if (!rst_n) begin
            valid <= 6'b0;
        end else if (advance) begin
            valid <= {valid[4:0], in_valid};

            // stage 0
            product <= multiplier27 * accumulator36;
            shift0  <= in_shift;
            relu0   <= in_relu;
            err0    <= (in_shift > 6'd55);
            tag0    <= in_tag;

            // stage 1
            magnitude1 <= absolute_product;
            shift1     <= shift0;
            sign1      <= product[62];
            relu1      <= relu0;
            err1       <= err0;
            tag1       <= tag0;

            // stage 2
            shifted2  <= shifted_c;
            rem2      <= rem_c;
            half2     <= half_c;
            shift1_2  <= shift1;
            sign2     <= sign1;
            relu2     <= relu1;
            err2      <= err1;
            tag2      <= tag1;

            // stage 3
            round_up3 <= round_c;
            shifted3  <= shifted2;
            negative3 <= sign2;
            relu3     <= relu2;
            err3      <= err2;
            tag3      <= tag2;

            // stage 4
            magnitude_rounded4 <= rounded_mag_c;
            negative4          <= negative3;
            relu4              <= relu3;
            err4               <= err3;
            tag4               <= tag3;

            // stage 5
            scaled32_error5 <= err4 || !scaled32_fits;
            if (err4 || !scaled32_fits) scaled32_5 <= 32'sd0;
            else                        scaled32_5 <= rounded_c[31:0];
            if (err4)                         value5 <= 8'sd0;
            else if (relu4 && rounded_c < 0)  value5 <= 8'sd0;
            else if (rounded_c > 64'sd127)    value5 <= 8'sd127;
            else if (rounded_c < -64'sd128)   value5 <= 8'sh80;
            else                              value5 <= rounded_c[7:0];
            err5 <= err4;
            tag5 <= tag4;
        end
    end
endmodule
