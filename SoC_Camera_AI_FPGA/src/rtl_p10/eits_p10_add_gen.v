// eits_p10_add_gen - P8-06 general ADD profile.
//
// 12 lanes, two RNE stages (left and right branch) and one S33 add/clamp.
// The two RNE stages use the CR-P0-03 P10 r2 variant (one extra rounding
// pipeline stage); the add/clamp reuses the pinned eits_add_vector.  C=24/48/128 and the 12x20, 24x40, 48x80 and
// 96x160 planes are handled by the caller's element count; the datapath is
// 12 elements per cycle.
module eits_p10_add_gen (
    input  wire         clk,
    input  wire         rst_n,

    input  wire         in_valid,
    output wire         in_ready,
    input  wire [383:0] in_a,        // 12 lanes x S32
    input  wire [383:0] in_b,        // 12 lanes x S32
    input  wire [23:0]  mult_a,
    input  wire [23:0]  mult_b,
    input  wire [5:0]   shift_a,
    input  wire [5:0]   shift_b,
    input  wire [11:0]  lane_mask,
    input  wire [31:0]  in_tag,

    output wire         out_valid,
    input  wire         out_ready,
    output wire [95:0]  out_value,
    output wire [11:0]  out_mask,
    output wire [11:0]  out_error,
    output wire [11:0]  out_saturated,
    output wire [31:0]  out_tag
);
    wire [11:0] a_ready, b_ready;
    wire [11:0] a_valid, b_valid;
    wire [11:0] a_error, b_error;
    wire [383:0] a_scaled, b_scaled;
    wire [383:0] add_a, add_b;
    wire         add_in_ready;
    wire         add_in_valid;
    wire [11:0]  add_error;

    assign in_ready = (&a_ready) && (&b_ready);
    wire rq_in_valid = in_valid && in_ready;

    genvar lane;
    /* verilator lint_off PINCONNECTEMPTY */
    generate
        for (lane = 0; lane < 12; lane = lane + 1) begin : g_lane
            eits_p10_requant_lane_r2 #(.TAG_W(32)) u_rq_a (
                .clk(clk), .rst_n(rst_n),
                .in_valid(rq_in_valid), .in_ready(a_ready[lane]),
                .in_acc(in_a[lane*32 +: 32]),
                .in_multiplier(mult_a), .in_shift(shift_a), .in_relu(1'b0),
                .in_tag(in_tag),
                .out_valid(a_valid[lane]), .out_ready(add_in_ready),
                .out_value(), .out_error(a_error[lane]), .out_tag(),
                .out_scaled32(a_scaled[lane*32 +: 32]),
                .out_scaled32_error()
            );

            eits_p10_requant_lane_r2 #(.TAG_W(32)) u_rq_b (
                .clk(clk), .rst_n(rst_n),
                .in_valid(rq_in_valid), .in_ready(b_ready[lane]),
                .in_acc(in_b[lane*32 +: 32]),
                .in_multiplier(mult_b), .in_shift(shift_b), .in_relu(1'b0),
                .in_tag(in_tag),
                .out_valid(b_valid[lane]), .out_ready(add_in_ready),
                .out_value(), .out_error(b_error[lane]), .out_tag(),
                .out_scaled32(b_scaled[lane*32 +: 32]),
                .out_scaled32_error()
            );

            assign add_a[lane*32 +: 32] = a_scaled[lane*32 +: 32];
            assign add_b[lane*32 +: 32] = b_scaled[lane*32 +: 32];
        end
    endgenerate
    /* verilator lint_on PINCONNECTEMPTY */

    assign add_in_valid = (&a_valid) && (&b_valid);
    assign add_error = a_error | b_error;

    eits_add_vector u_add (
        .clk(clk), .rst_n(rst_n),
        .in_valid(add_in_valid), .in_ready(add_in_ready),
        .in_a(add_a), .in_b(add_b), .in_lane_mask(lane_mask),
        .in_error_a(add_error), .in_error_b(12'd0), .in_tag(in_tag),
        .out_valid(out_valid), .out_ready(out_ready),
        .out_value(out_value), .out_lane_mask(out_mask),
        .out_error(out_error), .out_saturated(out_saturated),
        .out_tag(out_tag)
    );
endmodule
