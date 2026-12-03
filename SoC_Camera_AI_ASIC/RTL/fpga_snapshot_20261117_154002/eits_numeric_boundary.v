// Staged external boundary for the production numeric helper sources.
// It is neither the neural graph engine nor the complete traffic SoC.
// The opaque runner drives only these ports; no internal observables are exported.
module eits_numeric_boundary (
    input wire clk, rst_n,
    input wire dot_in_valid, dot_out_ready,
    output wire dot_in_ready, dot_out_valid,
    input wire [127:0] dot_activation, dot_weight,
    input wire [31:0] dot_in_tag,
    output wire signed [31:0] dot_sum,
    output wire [31:0] dot_out_tag,
    input wire pe_ctx_valid,
    output wire pe_ctx_ready,
    input wire signed [31:0] pe_bias,
    input wire pe_in_valid, pe_in_first, pe_in_last, pe_out_ready,
    output wire pe_in_ready, pe_out_valid, pe_out_error, pe_busy,
    input wire [127:0] pe_activation, pe_weight,
    input wire [31:0] pe_in_tag,
    output wire signed [31:0] pe_acc,
    output wire [31:0] pe_out_tag,
    input wire rq_in_valid, rq_out_ready, rq_relu,
    output wire rq_in_ready, rq_out_valid, rq_out_error,
    input wire signed [31:0] rq_acc,
    input wire [23:0] rq_multiplier,
    input wire [5:0] rq_shift,
    input wire [31:0] rq_in_tag,
    output wire signed [7:0] rq_value,
    output wire [31:0] rq_out_tag,
    output wire signed [31:0] rq_scaled32,
    output wire rq_scaled32_error,
    input wire lif_in_valid, lif_out_ready, lif_state_valid,
    output wire lif_in_ready, lif_out_valid, lif_out_error,
    input wire signed [15:0] lif_old_state,
    input wire signed [31:0] lif_current,
    input wire [15:0] lif_threshold,
    input wire [31:0] lif_in_tag,
    output wire signed [15:0] lif_state,
    output wire lif_spike, lif_saturated,
    output wire [31:0] lif_out_tag
);
    wire unused_pe_context_loaded;
    wire unused_pe_waiting_result_ack;
    wire unused_dot_pipeline_busy;
    eits_dot16 dot (
        .clk(clk), .rst_n(rst_n), .in_valid(dot_in_valid), .in_ready(dot_in_ready),
        .in_activation(dot_activation), .in_weight(dot_weight), .in_tag(dot_in_tag),
        .out_valid(dot_out_valid), .out_ready(dot_out_ready), .out_sum(dot_sum), .out_tag(dot_out_tag),
        .pipeline_busy(unused_dot_pipeline_busy)
    );
    eits_mac_pe pe (
        .clk(clk), .rst_n(rst_n), .ctx_valid(pe_ctx_valid), .ctx_ready(pe_ctx_ready), .ctx_bias(pe_bias),
        .in_valid(pe_in_valid), .in_ready(pe_in_ready), .in_activation(pe_activation), .in_weight(pe_weight),
        .in_first(pe_in_first), .in_last(pe_in_last), .in_tag(pe_in_tag), .out_valid(pe_out_valid),
        .out_ready(pe_out_ready), .out_acc(pe_acc), .out_error(pe_out_error), .out_tag(pe_out_tag), .busy(pe_busy),
        .input_context_loaded(unused_pe_context_loaded),
        .input_waiting_result_ack(unused_pe_waiting_result_ack)
    );
    eits_requant_lane rq (
        .clk(clk), .rst_n(rst_n), .in_valid(rq_in_valid), .in_ready(rq_in_ready),
        .in_acc(rq_acc), .in_multiplier(rq_multiplier), .in_shift(rq_shift), .in_relu(rq_relu),
        .in_tag(rq_in_tag), .out_valid(rq_out_valid), .out_ready(rq_out_ready),
        .out_value(rq_value), .out_error(rq_out_error), .out_tag(rq_out_tag),
        .out_scaled32(rq_scaled32), .out_scaled32_error(rq_scaled32_error)
    );
    eits_lif_lane lif (
        .clk(clk), .rst_n(rst_n), .in_valid(lif_in_valid), .in_ready(lif_in_ready),
        .in_state_valid(lif_state_valid), .in_old_state(lif_old_state), .in_current(lif_current),
        .in_threshold(lif_threshold), .in_tag(lif_in_tag), .out_valid(lif_out_valid), .out_ready(lif_out_ready),
        .out_state(lif_state), .out_spike(lif_spike), .out_saturated(lif_saturated),
        .out_error(lif_out_error), .out_tag(lif_out_tag)
    );
endmodule
