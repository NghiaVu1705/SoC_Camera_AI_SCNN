// Paired ADD numeric boundary, C3 M1B44.
// The caller supplies two already joined S32 operands in common output units.
// This module does not perform RNE, ReLU, pairing, provenance or lease checks.
// Lane0 occupies the least-significant input/output slices and mask bits.
// Input ACK0 has earliest output ACK1; an old output ACK may share an edge
// with the next input ACK. Common synchronous reset clears validity only.
module eits_add_vector (
    input wire clk,
    input wire rst_n,
    input wire in_valid,
    output wire in_ready,
    input wire [383:0] in_a,
    input wire [383:0] in_b,
    input wire [11:0] in_lane_mask,
    input wire [11:0] in_error_a,
    input wire [11:0] in_error_b,
    input wire [31:0] in_tag,
    output reg out_valid,
    input wire out_ready,
    output reg [95:0] out_value,
    output reg [11:0] out_lane_mask,
    output reg [11:0] out_error,
    output reg [11:0] out_saturated,
    output reg [31:0] out_tag
);
    localparam signed [32:0] CLAMP_MIN = -33'sd128;
    localparam signed [32:0] CLAMP_MAX = 33'sd127;

    wire [95:0] next_value;
    wire [11:0] next_saturated;
    wire [11:0] next_error = (in_error_a | in_error_b) & in_lane_mask;

    // Only the registered output validity and the consumer's ready determine
    // capacity. Payload/valid never bypass the register to the output.
    assign in_ready = rst_n && (!out_valid || out_ready);
    wire input_accept = in_valid && in_ready;

    genvar lane;
    generate
        for (lane = 0; lane < 12; lane = lane + 1) begin : g_lane
            wire signed [32:0] a_extended;
            wire signed [32:0] b_extended;
            wire signed [32:0] lane_sum;
            wire above_max;
            wire below_min;
            wire [7:0] clamped_value;

            // Extend BEFORE addition: even two S32 extrema sum exactly in S33.
            assign a_extended = {in_a[lane*32+31], in_a[lane*32 +: 32]};
            assign b_extended = {in_b[lane*32+31], in_b[lane*32 +: 32]};
            assign lane_sum = a_extended + b_extended;
            assign above_max = lane_sum > CLAMP_MAX;
            assign below_min = lane_sum < CLAMP_MIN;
            // 7f/80 are the raw two's-complement S8 endpoint encodings.
            assign clamped_value = above_max ? 8'h7f
                : below_min ? 8'h80 : lane_sum[7:0];
            assign next_value[lane*8 +: 8] = in_lane_mask[lane]
                ? clamped_value : 8'b0;
            // Clipping is diagnostic; input errors are forwarded separately.
            assign next_saturated[lane] = in_lane_mask[lane]
                && (above_max || below_min);
        end
    endgenerate

    always @(posedge clk) begin
        if (!rst_n) begin
            out_valid <= 1'b0;
        end else begin
            if (in_ready)
                out_valid <= in_valid;
            if (input_accept) begin
                out_value <= next_value;
                out_lane_mask <= in_lane_mask;
                out_error <= next_error;
                out_saturated <= next_saturated;
                out_tag <= in_tag;
            end
        end
    end
endmodule
