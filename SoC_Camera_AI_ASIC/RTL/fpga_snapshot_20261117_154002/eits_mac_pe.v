// One finite SIMD16 PE. Context is loaded only while every transaction is idle.
// A first/last tagged block stream forms each INT32 convolution output.
// Accumulation is widened to33bits; overflow is an error, never a valid wrap.
// Staged numeric helper. Native synthesis is scoped mapping evidence only;
// independent functional DV and whole-chip routed timing remain open.
module eits_mac_pe #(
    parameter TAG_W = 32,
    parameter MAX_BLOCKS = 64
) (
    input wire clk,
    input wire rst_n,
    input wire ctx_valid,
    output wire ctx_ready,
    input wire signed [31:0] ctx_bias,
    input wire in_valid,
    output wire in_ready,
    input wire [127:0] in_activation,
    input wire [127:0] in_weight,
    input wire in_first,
    input wire in_last,
    input wire [TAG_W-1:0] in_tag,
    output wire out_valid,
    input wire out_ready,
    output wire signed [31:0] out_acc,
    output wire out_error,
    output wire [TAG_W-1:0] out_tag,
    output wire busy,
    // Pure control status for the enclosing atomic array's factored ready.
    // No new state, transaction, numeric result or external numeric ABI.
    output wire input_context_loaded,
    output wire input_waiting_result_ack
);
    reg context_loaded;
    reg signed [31:0] bias;
    reg active;
    reg signed [31:0] accumulator;
    reg [TAG_W-1:0] work_tag;
    reg work_error;
    reg [7:0] block_count;
    reg result_valid;
    reg signed [31:0] result_acc;
    reg result_error;
    reg [TAG_W-1:0] result_tag;
    wire dot_in_ready, dot_valid, dot_ready;
    wire dot_pipeline_busy;
    wire signed [31:0] dot_sum;
    wire [TAG_W+1:0] dot_tag;
    wire dot_first = dot_tag[TAG_W+1];
    wire dot_last = dot_tag[TAG_W];
    wire [TAG_W-1:0] dot_id = dot_tag[TAG_W-1:0];
    wire retired = dot_valid && dot_ready;
    // Dot's registered validity contains every accepted/unretired block.
    // This removes redundant occupancy-counter state and its ready cone.
    assign busy = dot_pipeline_busy || active || result_valid;
    assign ctx_ready = !busy;
    wire context_loading = ctx_valid && ctx_ready;
    assign in_ready = dot_in_ready && context_loaded && !context_loading;
    assign dot_ready = !result_valid || out_ready;
    assign out_valid = result_valid;
    assign out_acc = result_acc;
    assign out_error = result_error;
    assign out_tag = result_tag;
    assign input_context_loaded = context_loaded;
    assign input_waiting_result_ack = dot_valid && result_valid;

    eits_dot16 #(.TAG_W(TAG_W+2)) dot (
        .clk(clk), .rst_n(rst_n),
        .in_valid(in_valid && context_loaded && !context_loading),
        .in_ready(dot_in_ready), .in_activation(in_activation),
        .in_weight(in_weight), .in_tag({in_first,in_last,in_tag}),
        .out_valid(dot_valid), .out_ready(dot_ready),
        .out_sum(dot_sum), .out_tag(dot_tag), .pipeline_busy(dot_pipeline_busy)
    );

    wire signed [31:0] base = dot_first ? bias : (active ? accumulator : 32'sd0);
    wire signed [32:0] total = $signed({base[31],base}) + $signed({dot_sum[31],dot_sum});
    wire overflow = total[32] != total[31];
    wire [8:0] next_count = dot_first ? 9'd1 : ({1'b0,block_count} + 9'd1);
    wire sequence_error = dot_first ? active : (!active || dot_id != work_tag);
    wire accumulated_error = (dot_first ? 1'b0 : work_error)
                           || sequence_error || overflow || (next_count > MAX_BLOCKS);

    always @(posedge clk) begin
        if (!rst_n) begin
            context_loaded <= 1'b0;
            active <= 1'b0;
            work_error <= 1'b0;
            block_count <= 8'd0;
            result_valid <= 1'b0;
        end else begin
            if (ctx_valid && ctx_ready) begin
                bias <= ctx_bias;
                context_loaded <= 1'b1;
            end
            if (result_valid && out_ready) result_valid <= 1'b0;
            if (retired) begin
                if (dot_last) begin
                    result_acc <= total[31:0];
                    result_error <= accumulated_error;
                    result_tag <= dot_id;
                    result_valid <= 1'b1;
                    active <= 1'b0;
                    work_error <= 1'b0;
                    block_count <= 8'd0;
                end else begin
                    accumulator <= total[31:0];
                    work_tag <= dot_id;
                    work_error <= accumulated_error;
                    block_count <= next_count[7:0];
                    active <= 1'b1;
                end
            end
        end
    end
endmodule
