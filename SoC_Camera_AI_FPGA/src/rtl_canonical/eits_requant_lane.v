// Signed INT32 x unsigned24, RNE shift0..55 and S8/ReLU saturation.
// Five registered stages. Native synthesis maps the product to MULT27X36;
// whole-chip routed timing and independent functional DV remain unqualified.
// rst_n is synchronous here; the enclosing clock domain must synchronize it.
module eits_requant_lane #(
    parameter TAG_W = 32
) (
    input wire clk,
    input wire rst_n,
    input wire in_valid,
    output wire in_ready,
    input wire signed [31:0] in_acc,
    input wire [23:0] in_multiplier,
    input wire [5:0] in_shift,
    input wire in_relu,
    input wire [TAG_W-1:0] in_tag,
    output wire out_valid,
    input wire out_ready,
    output wire signed [7:0] out_value,
    output wire out_error,
    output wire [TAG_W-1:0] out_tag,
    // Unclipped-to-S8 RNE for state-current service. Out-of-S32 range is
    // zero/error, not wrapped or silently narrowed. ReLU does not apply here.
    output wire signed [31:0] out_scaled32,
    output wire out_scaled32_error
);
    reg [4:0] valid;
    wire advance = !valid[4] || out_ready;
    assign in_ready = advance;
    assign out_valid = valid[4];
    reg signed [62:0] product;
    // |S32 * U24| <= 2^55 - 2^31. 56 bits retain magnitude plus a guard bit;
    // this is exact arithmetic width reduction, not precision reduction.
    reg [55:0] magnitude1;
    reg sign1;
    reg [55:0] quotient;
    reg round_up;
    reg negative;
    reg signed [63:0] rounded;
    reg signed [7:0] value;
    reg signed [31:0] scaled32;
    reg scaled32_error;
    reg [5:0] shift0, shift1;
    reg [3:0] relu;
    reg [4:0] error;
    reg [TAG_W-1:0] tag [0:4];
    wire signed [26:0] multiplier27 = $signed({3'b000,in_multiplier});
    wire signed [35:0] accumulator36 = $signed({{4{in_acc[31]}},in_acc});
    wire [63:0] extended_product = {product[62],product};
    // Upper eight magnitude bits are zero by the product bound above.
    wire [63:0] unused_upper_magnitude = product[62] ? (~extended_product + 64'd1) : extended_product;
    wire [55:0] shifted_magnitude = magnitude1 >> shift1;
    wire [55:0] remainder_mask = (56'd1 << shift1) - 56'd1;
    wire [55:0] remainder_value = magnitude1 & remainder_mask;
    wire [55:0] halfway = (shift1 == 0) ? 56'd0 : (56'd1 << (shift1-6'd1));
    wire round_condition = (shift1 != 0)
        && ((remainder_value > halfway)
        || ((remainder_value == halfway) && shifted_magnitude[0]));
    wire [55:0] rounded_magnitude = quotient + {55'b0,round_up};
    wire scaled32_fits = rounded[63:32] == {32{rounded[31]}};
    assign out_value = value;
    assign out_error = error[4];
    assign out_tag = tag[4];
    assign out_scaled32 = scaled32;
    assign out_scaled32_error = scaled32_error;
    integer i;
    always @(posedge clk) begin
        if (!rst_n) begin
            valid <= 5'b0;
        end else if (advance) begin
            valid <= {valid[3:0],in_valid};
            product <= multiplier27 * accumulator36;
            shift0 <= in_shift;
            magnitude1 <= unused_upper_magnitude[55:0];
            shift1 <= shift0;
            sign1 <= product[62];
            relu <= {relu[2:0],in_relu};
            error <= {error[3:0],(in_shift > 6'd55)};
            tag[0] <= in_tag;
            for (i=1; i<5; i=i+1) tag[i] <= tag[i-1];
            quotient <= shifted_magnitude;
            round_up <= round_condition;
            negative <= sign1;
            rounded <= negative ? -$signed({8'b0,rounded_magnitude}) : $signed({8'b0,rounded_magnitude});
            scaled32_error <= error[3] || !scaled32_fits;
            if (error[3] || !scaled32_fits) scaled32 <= 32'sd0;
            else scaled32 <= rounded[31:0];
            if (error[3]) value <= 8'sd0;
            else if (relu[3] && rounded < 64'sd0) value <= 8'sd0;
            else if (rounded > 64'sd127) value <= 8'sd127;
            else if (rounded < -64'sd128) value <= 8'sh80;
            else value <= rounded[7:0];
        end
    end
endmodule
