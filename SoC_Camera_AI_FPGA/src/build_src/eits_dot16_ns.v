// Sixteen independent signed INT8 products and a registered reduction tree.
// Five registered stages; no accumulation across kernel blocks in this module.
//
// VARIANT NS (07/11/2026, SoC V0 slice): the global pipeline stall of the original (advance = !valid[4] ||
// out_ready, a clock enable on ~700 flip-flops per PE) is removed. This is bit- and cycle-identical to the
// original whenever the stage-4 result is consumed in the cycle it appears (advance == 1 in every cycle),
// which is the contract of the V0 slice: one pixel in flight, the next block is only fed after the previous
// result was acknowledged (eits_engine_top). out_ready is ignored and in_ready is constant 1. Not valid for
// a streaming engine that can back-pressure the array.
module eits_dot16 #(
    parameter TAG_W = 32
) (
    input wire clk,
    input wire rst_n,
    input wire in_valid,
    output wire in_ready,
    input wire [127:0] in_activation,
    input wire [127:0] in_weight,
    input wire [TAG_W-1:0] in_tag,
    output wire out_valid,
    input wire out_ready,
    output wire signed [31:0] out_sum,
    output wire [TAG_W-1:0] out_tag,
    // Occupancy of accepted, unretired blocks; existing validity only.
    output wire pipeline_busy
);
    reg [4:0] valid;
    reg signed [15:0] product [0:15];
    reg signed [16:0] sum_pair [0:7];
    reg signed [17:0] sum_four [0:3];
    reg signed [18:0] sum_eight [0:1];
    reg signed [19:0] sum_sixteen;
    reg [TAG_W-1:0] tag [0:4];
    // NS: no stall; out_ready is intentionally unused
    wire advance = 1'b1;
    assign in_ready = 1'b1;
    assign out_valid = valid[4];
    assign pipeline_busy = |valid;
    assign out_tag = tag[4];
    assign out_sum = {{12{sum_sixteen[19]}}, sum_sixteen};
    integer i;
    always @(posedge clk) begin
        // NS: valid has the reset, the data path below has neither reset nor enable
        if (!rst_n) valid <= 5'b0;
        else        valid <= {valid[3:0], in_valid};
    end
    always @(posedge clk) begin
        begin
            tag[0] <= in_tag;
            for (i=1; i<5; i=i+1) tag[i] <= tag[i-1];
            for (i=0; i<16; i=i+1)
                product[i] <= $signed(in_activation[i*8 +: 8]) * $signed(in_weight[i*8 +: 8]);
            for (i=0; i<8; i=i+1)
                sum_pair[i] <= $signed({product[2*i][15],product[2*i]})
                             + $signed({product[2*i+1][15],product[2*i+1]});
            for (i=0; i<4; i=i+1)
                sum_four[i] <= $signed({sum_pair[2*i][16],sum_pair[2*i]})
                             + $signed({sum_pair[2*i+1][16],sum_pair[2*i+1]});
            for (i=0; i<2; i=i+1)
                sum_eight[i] <= $signed({sum_four[2*i][17],sum_four[2*i]})
                              + $signed({sum_four[2*i+1][17],sum_four[2*i+1]});
            sum_sixteen <= $signed({sum_eight[0][18],sum_eight[0]})
                         + $signed({sum_eight[1][18],sum_eight[1]});
        end
    end
endmodule
