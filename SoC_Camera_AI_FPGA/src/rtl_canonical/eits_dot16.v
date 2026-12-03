// Sixteen independent signed INT8 products and a registered reduction tree.
// Five registered stages; no accumulation across kernel blocks in this module.
// Global pipeline stall preserves data/tag/valid when the receiver is blocked.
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
    wire advance = !valid[4] || out_ready;
    assign in_ready = advance;
    assign out_valid = valid[4];
    assign pipeline_busy = |valid;
    assign out_tag = tag[4];
    assign out_sum = {{12{sum_sixteen[19]}}, sum_sixteen};
    integer i;
    always @(posedge clk) begin
        if (!rst_n) begin
            valid <= 5'b0;
        end else if (advance) begin
            valid <= {valid[3:0], in_valid};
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
