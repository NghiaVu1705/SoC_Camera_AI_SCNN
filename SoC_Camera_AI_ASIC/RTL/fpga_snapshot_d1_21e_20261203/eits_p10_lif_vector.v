// eits_p10_lif_vector - P10 timing/area variant of eits_lif_vector (RTL Plan Stage 2).
//
// Preserves exact ports, 12 x eits_lif_lane #(.TAG_W(32)) instances, coherence fault,
// ready divergence, and hierarchical testability (`out_lane_tag` force) while
// replacing the 11 x 32-bit `==` ripple-carry ALU comparators with LUT4 XNOR-AND trees.
module eits_p10_lif_vector #(
    parameter TAG_OPT = 1'b0
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         in_valid,
    output wire         in_ready,
    input  wire         in_state_valid,
    input  wire [191:0] in_old_state,
    input  wire [383:0] in_current,
    input  wire [191:0] in_threshold,
    input  wire [31:0]  in_tag,
    output wire         out_valid,
    input  wire         out_ready,
    output wire [191:0] out_state,
    output wire [11:0]  out_spike,
    output wire [11:0]  out_saturated,
    output wire [11:0]  out_error,
    output wire [31:0]  out_tag,
    output wire [383:0] out_lane_tag,
    output wire         coherence_fault
);
    wire [11:0] unused_lane_in_ready;
    wire [11:0] lane_out_valid;
    wire [11:0] lane_tag_equal;
    reg         fault_q;

    wire all_results     = &lane_out_valid;
    wire partial_result  = (|lane_out_valid) && !all_results;
    wire tag_mismatch    = all_results && !(&lane_tag_equal);
    wire result_mismatch = partial_result || tag_mismatch;

    assign coherence_fault = fault_q || result_mismatch;
    assign in_ready = rst_n && (!all_results || out_ready) && !coherence_fault;

    wire lane_in_valid  = in_valid && rst_n && (!lane_out_valid[0] || out_ready) && !fault_q;
    assign out_valid    = rst_n && all_results && !coherence_fault;
    wire lane_out_ready = rst_n && out_ready && !fault_q;
    assign out_tag      = out_lane_tag[31:0];

    wire [11:0] monitor_ready = ~lane_out_valid | {12{out_ready}};
    wire ready_diverged = (|monitor_ready) && !(&monitor_ready);
    always @(posedge clk) begin
        if (!rst_n)
            fault_q <= 1'b0;
        else if (result_mismatch || ready_diverged)
            fault_q <= 1'b1;
    end

    genvar lane;
    generate
        for (lane = 0; lane < 12; lane = lane + 1) begin : g_lif
            if (lane == 0 || !TAG_OPT) begin : g_full
                if (lane == 0) begin : g_t0
                    assign lane_tag_equal[lane] = 1'b1;
                end else begin : g_tn
                    // LUT4 XNOR-AND equality tree (0 ALU carry cells)
                    assign lane_tag_equal[lane] = &(~(out_lane_tag[lane*32 +: 32] ^ out_lane_tag[31:0]));
                end
                eits_lif_lane #(.TAG_W(32)) lif (
                    .clk(clk), .rst_n(rst_n),
                    .in_valid(lane_in_valid), .in_ready(unused_lane_in_ready[lane]),
                    .in_state_valid(in_state_valid),
                    .in_old_state(in_old_state[lane*16 +: 16]),
                    .in_current(in_current[lane*32 +: 32]),
                    .in_threshold(in_threshold[lane*16 +: 16]),
                    .in_tag(in_tag),
                    .out_valid(lane_out_valid[lane]), .out_ready(lane_out_ready),
                    .out_state(out_state[lane*16 +: 16]),
                    .out_spike(out_spike[lane]),
                    .out_saturated(out_saturated[lane]),
                    .out_error(out_error[lane]),
                    .out_tag(out_lane_tag[lane*32 +: 32])
                );
            end else begin : g_slim
                wire unused_slim_tag;
                assign lane_tag_equal[lane] = 1'b1;
                assign out_lane_tag[lane*32 +: 32] = out_lane_tag[31:0];
                eits_lif_lane #(.TAG_W(1)) lif (
                    .clk(clk), .rst_n(rst_n),
                    .in_valid(lane_in_valid), .in_ready(unused_lane_in_ready[lane]),
                    .in_state_valid(in_state_valid),
                    .in_old_state(in_old_state[lane*16 +: 16]),
                    .in_current(in_current[lane*32 +: 32]),
                    .in_threshold(in_threshold[lane*16 +: 16]),
                    .in_tag(in_tag[0]),
                    .out_valid(lane_out_valid[lane]), .out_ready(lane_out_ready),
                    .out_state(out_state[lane*16 +: 16]),
                    .out_spike(out_spike[lane]),
                    .out_saturated(out_saturated[lane]),
                    .out_error(out_error[lane]),
                    .out_tag(unused_slim_tag)
                );
            end
        end
    endgenerate
endmodule
