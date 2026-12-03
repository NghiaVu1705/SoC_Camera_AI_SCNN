// Signed INT32 x unsigned24, RNE shift0..55 and S8/ReLU saturation.
// Five registered stages. Native synthesis maps the product to MULT27X36;
// whole-chip routed timing and independent functional DV remain unqualified.
// rst_n is synchronous here; the enclosing clock domain must synchronize it.
//
// VARIANT AR4+NS (07/11/2026, hardware un-parked; NS = no stall network, V0 slice contract, see eits_dot16_ns.v)
// VARIANT AR4 (07/11/2026, hardware un-parked): the RNE rounding decision of the original
// (56-bit mask subtract, 56-bit AND, two 56-bit magnitude comparisons in ONE stage; the worst path
// of the array after fmax4: shift1 -> round_up) is replaced by guard/sticky logic whose one-hot
// masks are registered one stage earlier from shift0. Ports, parameters, latency (5) and every
// output value are identical to the original (differential simulation: sim/tb_requant_ar4.v).
//   guard  = bit (shift-1) of the magnitude          sticky = OR of bits (shift-2 .. 0)
//   lsb    = bit (shift) of the magnitude = quotient[0]
//   round_up = guard & (sticky | lsb)   (== remainder > half || (remainder == half && quotient odd))
// For shift = 0 all three masks are zero (no rounding), for shift > 55 they are zero as well (the
// error flag forces the outputs to 0 exactly as in the original).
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
    // NS: no stall (see eits_dot16_ns.v): out_ready is intentionally unused, in_ready is constant 1
    wire advance = 1'b1;
    assign in_ready = 1'b1;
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
    reg [55:0] hmask1, lmask1, smask1;   // AR4: guard bit, bits below the guard, lsb bit (one-hot / thermometer)
    reg [3:0] relu;
    reg [4:0] error;
    reg [TAG_W-1:0] tag [0:4];
    wire signed [26:0] multiplier27 = $signed({3'b000,in_multiplier});
    wire signed [35:0] accumulator36 = $signed({{4{in_acc[31]}},in_acc});
    wire [63:0] extended_product = {product[62],product};
    // Upper eight magnitude bits are zero by the product bound above.
    wire [63:0] unused_upper_magnitude = product[62] ? (~extended_product + 64'd1) : extended_product;
    wire [55:0] hmask_w, lmask_w, smask_w;
    genvar gk;
    generate
        for (gk = 0; gk < 56; gk = gk + 1) begin : g_masks
            assign hmask_w[gk] = (shift0 <= 6'd55) && ((gk + 1) == shift0);
            assign lmask_w[gk] = (shift0 <= 6'd55) && ((gk + 1) <  shift0);
            assign smask_w[gk] = (shift0 <= 6'd55) && (gk == shift0);
        end
    endgenerate
    wire [55:0] shifted_magnitude = magnitude1 >> shift1;
    // AR4 rounding decision from the pre-registered masks (replaces remainder/halfway compares)
    wire guard_bit  = |(magnitude1 & hmask1);
    wire sticky_bit = |(magnitude1 & lmask1);
    wire lsb_bit    = |(magnitude1 & smask1);
    wire round_condition = guard_bit && (sticky_bit || lsb_bit);
    wire [55:0] rounded_magnitude = quotient + {55'b0,round_up};
    wire scaled32_fits = rounded[63:32] == {32{rounded[31]}};
    assign out_value = value;
    assign out_error = error[4];
    assign out_tag = tag[4];
    assign out_scaled32 = scaled32;
    assign out_scaled32_error = scaled32_error;
    integer i;
    always @(posedge clk) begin
        // NS: valid has the reset, the data path below has neither reset nor enable
        if (!rst_n) valid <= 5'b0;
        else        valid <= {valid[3:0],in_valid};
    end
    always @(posedge clk) begin
        begin
            product <= multiplier27 * accumulator36;
            shift0 <= in_shift;
            magnitude1 <= unused_upper_magnitude[55:0];
            shift1 <= shift0;
            hmask1 <= hmask_w;
            lmask1 <= lmask_w;
            smask1 <= smask_w;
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
