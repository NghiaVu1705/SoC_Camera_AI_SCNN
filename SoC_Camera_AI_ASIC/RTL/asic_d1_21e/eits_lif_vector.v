// Twelve scalar LIF lanes with one atomic numeric admission/retirement.
// Lane 0 is the least-significant packed slice. All lanes participate; an
// upstream tail uses old/current zero and threshold one, and its retirement
// mask remains in the upstream copied descriptor, outside this wrapper.
// The unchanged scalar implements Leak3, a widened S33 update, S16 clipping,
// threshold comparison and soft reset in three globally stalled stages.
// Saturation is forwarded as a clipping diagnostic, separately from error.
//
// Common synchronous reset clears lane validity and sticky coherence only;
// it does not zero numeric payload, state RAM, frame ownership or leases.
// A fault blocks public admission and aggregate ACK until common reset.
// FMAX_20261017: [DE XUAT fmax2 = fmax1 + C2] lanes take the tag-free child
// ACK rst_n && out_ready && !fault_q and the tag-free child admission
// in_valid && rst_n && (!lane0_out_valid || out_ready) && !fault_q instead of
// the guarded aggregate ACKs. Both equal the public ACKs in every state
// without an immediate result mismatch; only on the detection edge may
// result-holding lanes drain once and empty lanes take one input that the
// public handshake did not accept, while both public ACKs stay blocked and
// the sticky latch sets. Common reset clears that unpublished lane validity.
// Empty-output scalar stages may still move internally after a fault: this
// is not a hard freeze/resume or a state/RQ/spike join or frame-commit unit.
// The external bridge/controller must invalidate and quarantine the frame.
module eits_lif_vector (
    input wire clk,
    input wire rst_n,
    input wire in_valid,
    output wire in_ready,
    input wire in_state_valid,
    input wire [191:0] in_old_state,
    input wire [383:0] in_current,
    input wire [191:0] in_threshold,
    input wire [31:0] in_tag,
    output wire out_valid,
    input wire out_ready,
    output wire [191:0] out_state,
    output wire [11:0] out_spike,
    output wire [11:0] out_saturated,
    output wire [11:0] out_error,
    output wire [31:0] out_tag,
    output wire [383:0] out_lane_tag,
    output wire coherence_fault
);
    wire [11:0] unused_lane_in_ready;
    wire [11:0] lane_out_valid;
    wire [11:0] lane_tag_equal;
    reg fault_q;

    wire all_results = &lane_out_valid;
    wire partial_result = (|lane_out_valid) && !all_results;
    wire tag_mismatch = all_results && !(&lane_tag_equal);
    wire result_mismatch = partial_result || tag_mismatch;

    // Immediate result guards prevent a partial or mismatched aggregate ACK
    // at the detection edge, independently of the following sticky latch.
    assign coherence_fault = fault_q || result_mismatch;
    // In a healthy reset-reachable binary state the lane valid vector is
    // all zero or all one. This factors the AND of the scalar elastic readies
    // without feeding their guarded ACK/tag cone back into admission.
    assign in_ready = rst_n && (!all_results || out_ready)
        && !coherence_fault;
    // FMAX_20261017: the public input ACK (in_valid && in_ready) is no longer
    // the lane in_valid. Lane 0 stands for all_results (equal in healthy
    // states), so the tag compare leaves the 12 lane valid[0] D inputs too.
    wire lane_in_valid = in_valid && rst_n && (!lane_out_valid[0] || out_ready)
        && !fault_q;
    assign out_valid = rst_n && all_results && !coherence_fault;
    // FMAX_20261017: the guarded aggregate ACK (out_valid && out_ready) is no
    // longer the lane out_ready, so the 11x32-bit tag compare and the 12-valid
    // AND leave the lane stall/CE cone (route1 worst path, WNS -1.494 ns).
    wire lane_out_ready = rst_n && out_ready && !fault_q;
    assign out_tag = out_lane_tag[31:0];

    // Tag-free readiness is a sequential divergence monitor only.
    // FMAX_20261017: with no result fault and no sticky fault, a valid child
    // sees lane_out_ready == out_ready == the aggregate ACK. A result
    // fault already sets the sticky latch; its monitor difference is then
    // immaterial. Never use guarded child in_ready as a current fault guard.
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
        for (lane=0; lane<12; lane=lane+1) begin : g_lif
            assign lane_tag_equal[lane] =
                out_lane_tag[lane*32 +: 32] == out_lane_tag[31:0];
            eits_lif_lane #(.TAG_W(32)) lif (
                .clk(clk), .rst_n(rst_n),
                // FMAX_20261017: was .in_valid(input_ack)
                .in_valid(lane_in_valid), .in_ready(unused_lane_in_ready[lane]),
                .in_state_valid(in_state_valid),
                .in_old_state(in_old_state[lane*16 +: 16]),
                .in_current(in_current[lane*32 +: 32]),
                .in_threshold(in_threshold[lane*16 +: 16]),
                .in_tag(in_tag),
                // FMAX_20261017: was .out_ready(output_ack)
                .out_valid(lane_out_valid[lane]), .out_ready(lane_out_ready),
                .out_state(out_state[lane*16 +: 16]),
                .out_spike(out_spike[lane]),
                .out_saturated(out_saturated[lane]),
                .out_error(out_error[lane]),
                .out_tag(out_lane_tag[lane*32 +: 32])
            );
        end
    endgenerate
endmodule
