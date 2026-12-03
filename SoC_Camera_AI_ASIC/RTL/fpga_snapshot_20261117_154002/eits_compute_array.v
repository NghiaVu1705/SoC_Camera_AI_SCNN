// C3 staged fixed array: 12 SIMD16 MAC PEs and 12 independent RNE lanes.
// Lane0 occupies the least-significant packed slice. S32/S8 values are carried
// as raw signed bit patterns in packed vectors; arithmetic remains in helpers.
// Per-PE activation and weight vectors are independent (including depthwise).
// MAC raw INT32 results are not automatically sent through the RNE boundary.
//
// Every context/input/response transfer is atomic across all twelve children.
// An admissible all-idle MAC context command takes priority over an input block;
// a context request waiting for idle does not block the current block stream.
// Per-lane arithmetic errors may differ; they are forwarded, not coherence
// faults. Unexpected validity/tag/control divergence latches a separate fault.
// Faults block new transactions and result acknowledgement; retained child
// results are not fabricated, partially consumed or silently discarded.
// Recovery is synchronous common reset only. Reset aborts in-flight work;
// handshakes are not meaningful while rst_n is low or before initial reset.
//
// No graph controller, weight DMA/formatter, LIF map, CDC, SoC or physical ABI.
// Source/synthesis screening does not qualify functional or routed timing.
module eits_compute_array (
    input wire clk,
    input wire rst_n,

    input wire mac_ctx_valid,
    output wire mac_ctx_ready,
    input wire [383:0] mac_ctx_bias,
    input wire mac_in_valid,
    output wire mac_in_ready,
    input wire [1535:0] mac_in_activation,
    input wire [1535:0] mac_in_weight,
    input wire mac_in_first,
    input wire mac_in_last,
    input wire [31:0] mac_in_tag,
    output wire mac_out_valid,
    input wire mac_out_ready,
    output wire [383:0] mac_out_acc,
    output wire [11:0] mac_out_error,
    output wire [383:0] mac_out_lane_tag,
    output wire [31:0] mac_out_tag,
    output wire mac_busy,
    output wire mac_coherence_fault,

    input wire rq_in_valid,
    output wire rq_in_ready,
    input wire [383:0] rq_in_acc,
    input wire [287:0] rq_in_multiplier,
    input wire [71:0] rq_in_shift,
    input wire [11:0] rq_in_relu,
    input wire [31:0] rq_in_tag,
    output wire rq_out_valid,
    input wire rq_out_ready,
    output wire [95:0] rq_out_value,
    output wire [11:0] rq_out_error,
    output wire [383:0] rq_out_scaled32,
    output wire [11:0] rq_out_scaled32_error,
    output wire [383:0] rq_out_lane_tag,
    output wire [31:0] rq_out_tag,
    output wire rq_coherence_fault
);
    wire [11:0] mac_lane_ctx_ready;
    wire [11:0] unused_mac_lane_in_ready;
    wire [11:0] mac_lane_out_valid;
    wire [11:0] mac_lane_busy;
    wire [11:0] mac_lane_context_loaded;
    wire [11:0] mac_lane_waiting_result_ack;
    wire [11:0] mac_lane_tag_equal;
    wire [11:0] unused_rq_lane_in_ready;
    wire [11:0] rq_lane_out_valid;
    wire [11:0] rq_lane_tag_equal;
    reg mac_fault_q;
    reg rq_fault_q;

    wire mac_all_results = &mac_lane_out_valid;
    wire rq_all_results = &rq_lane_out_valid;
    wire mac_partial_result = (|mac_lane_out_valid) && !mac_all_results;
    wire rq_partial_result = (|rq_lane_out_valid) && !rq_all_results;
    wire mac_tag_mismatch = mac_all_results && !(&mac_lane_tag_equal);
    wire rq_tag_mismatch = rq_all_results && !(&rq_lane_tag_equal);
    wire mac_result_mismatch = mac_partial_result || mac_tag_mismatch;
    wire rq_result_mismatch = rq_partial_result || rq_tag_mismatch;

    // Immediate result guards prevent a bad aggregate ACK at the detection
    // edge. Control-ready checks below only latch faults: in_ready depends on
    // child out_ready, so putting it in this guard would create feedback.
    assign mac_coherence_fault = mac_fault_q || mac_result_mismatch;
    assign rq_coherence_fault = rq_fault_q || rq_result_mismatch;
    assign mac_ctx_ready = (&mac_lane_ctx_ready) && !mac_coherence_fault;
    wire mac_ctx_fire = mac_ctx_valid && mac_ctx_ready;
    // Child ready is context_enabled && (!waiting_result_ack || guarded_ACK).
    // Without a coherence fault, any waiting child implies all results valid
    // and tags coherent, hence guarded_ACK == mac_out_ready. Factoring the
    // shared ACK avoids a serial tag -> ACK -> twelve child readies -> FIRE
    // cone; original child-ready divergence monitoring remains below.
    assign mac_in_ready = (&mac_lane_context_loaded)
        && (!(|mac_lane_waiting_result_ack) || mac_out_ready)
        && !mac_ctx_fire && !mac_coherence_fault;
    wire mac_in_fire = mac_in_valid && mac_in_ready;
    assign mac_out_valid = mac_all_results && !mac_coherence_fault;
    wire mac_out_ack = mac_out_valid && mac_out_ready;
    assign mac_out_tag = mac_out_lane_tag[31:0];
    assign mac_busy = (|mac_lane_busy) || mac_coherence_fault;

    // Without a fault the result-valid vector is all-zero or all-one.
    // This is the factored AND of the original child elastic readies.
    assign rq_in_ready = (!rq_all_results || rq_out_ready) && !rq_coherence_fault;
    wire rq_in_fire = rq_in_valid && rq_in_ready;
    assign rq_out_valid = rq_all_results && !rq_coherence_fault;
    wire rq_out_ack = rq_out_valid && rq_out_ready;
    assign rq_out_tag = rq_out_lane_tag[31:0];

    wire mac_ctx_diverged = (|mac_lane_ctx_ready) && !(&mac_lane_ctx_ready);
    // Monitor the same child-ready equations without their guarded-ACK tag
    // cone. With no current/sticky result fault, guarded ACK equals external
    // ready whenever a child needs it. A result fault already forces the
    // sticky latch, so a monitor difference under that fault is immaterial.
    // A common all-idle context command inhibits every child ready. Its
    // tag-free form is exact when no fault is present, including unequal
    // context_loaded bits; omitting this inhibit would add a false fault.
    wire mac_context_inhibit = mac_ctx_valid && (&mac_lane_ctx_ready);
    wire [11:0] mac_monitor_ready = mac_lane_context_loaded
        & (~mac_lane_waiting_result_ack | {12{mac_out_ready}});
    wire mac_ready_diverged = !mac_context_inhibit
        && (|mac_monitor_ready) && !(&mac_monitor_ready);
    wire mac_busy_diverged = (|mac_lane_busy) && !(&mac_lane_busy);
    wire [11:0] rq_monitor_ready = ~rq_lane_out_valid | {12{rq_out_ready}};
    wire rq_ready_diverged = (|rq_monitor_ready) && !(&rq_monitor_ready);

    always @(posedge clk) begin
        if (!rst_n) begin
            mac_fault_q <= 1'b0;
            rq_fault_q <= 1'b0;
        end else begin
            if (mac_result_mismatch || mac_ctx_diverged || mac_ready_diverged || mac_busy_diverged)
                mac_fault_q <= 1'b1;
            if (rq_result_mismatch || rq_ready_diverged)
                rq_fault_q <= 1'b1;
        end
    end

    genvar lane;
    generate
        for (lane=0; lane<12; lane=lane+1) begin : g_mac
            assign mac_lane_tag_equal[lane] =
                mac_out_lane_tag[lane*32 +: 32] == mac_out_lane_tag[31:0];
            eits_mac_pe #(.TAG_W(32), .MAX_BLOCKS(64)) mac (
                .clk(clk), .rst_n(rst_n),
                .ctx_valid(mac_ctx_fire), .ctx_ready(mac_lane_ctx_ready[lane]),
                .ctx_bias(mac_ctx_bias[lane*32 +: 32]),
                .in_valid(mac_in_fire), .in_ready(unused_mac_lane_in_ready[lane]),
                .in_activation(mac_in_activation[lane*128 +: 128]),
                .in_weight(mac_in_weight[lane*128 +: 128]),
                .in_first(mac_in_first), .in_last(mac_in_last), .in_tag(mac_in_tag),
                .out_valid(mac_lane_out_valid[lane]), .out_ready(mac_out_ack),
                .out_acc(mac_out_acc[lane*32 +: 32]),
                .out_error(mac_out_error[lane]), .out_tag(mac_out_lane_tag[lane*32 +: 32]),
                .busy(mac_lane_busy[lane]),
                .input_context_loaded(mac_lane_context_loaded[lane]),
                .input_waiting_result_ack(mac_lane_waiting_result_ack[lane])
            );
        end
        for (lane=0; lane<12; lane=lane+1) begin : g_rq
            assign rq_lane_tag_equal[lane] =
                rq_out_lane_tag[lane*32 +: 32] == rq_out_lane_tag[31:0];
            eits_requant_lane #(.TAG_W(32)) rq (
                .clk(clk), .rst_n(rst_n),
                .in_valid(rq_in_fire), .in_ready(unused_rq_lane_in_ready[lane]),
                .in_acc(rq_in_acc[lane*32 +: 32]),
                .in_multiplier(rq_in_multiplier[lane*24 +: 24]),
                .in_shift(rq_in_shift[lane*6 +: 6]), .in_relu(rq_in_relu[lane]),
                .in_tag(rq_in_tag), .out_valid(rq_lane_out_valid[lane]),
                .out_ready(rq_out_ack), .out_value(rq_out_value[lane*8 +: 8]),
                .out_error(rq_out_error[lane]), .out_tag(rq_out_lane_tag[lane*32 +: 32]),
                .out_scaled32(rq_out_scaled32[lane*32 +: 32]),
                .out_scaled32_error(rq_out_scaled32_error[lane])
            );
        end
    endgenerate
endmodule
