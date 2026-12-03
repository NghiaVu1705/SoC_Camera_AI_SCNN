// eits_compute_array, variant fmax4 (AR1 + LL1 + LT1): control-plane timing fix, ports/latency/II identical to rtl/eits_compute_array.v.
// Source: git 20dcbfab hardware/fpga/rtl_experimental/fmax_20261017/shared_numeric/fmax4/eits_compute_array.v (Oct 2026 campaign: formal control-plane
// proof vs the original + 160 M-cycle differential simulation, routed 100.493 MHz WNS +0.049 ns). Re-checked 07/11/2026 with sim/tb_engine_top.v (3557 checks, same cycle counts).
// Equivalence is from reset only; after an injected fault the internal state may differ (see timing_analysis.md D.1).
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
//
// FMAX_20261017: experimental copy (Plan GD5 5.5, stage shared_numeric/array,
// variant AR1) [DE XUAT]; not the pinned c9555a3f source. Only the immediate
// coherence guard changes: a lane-tag-only divergence (all twelve results
// valid, tags unequal) still latches mac_fault_q/rq_fault_q at the detection
// edge, but it blocks valid/ready/ACK from the following cycle instead of the
// same edge. Partial-validity and sticky guards stay immediate. From common
// reset every child receives identical control/tag inputs, so lane tags never
// diverge and every port sequence equals the original one; the difference is
// visible only after internal state corruption. Ports, latency and II unchanged.
//
// FMAX_20261017 fmax4: experimental copy of the fmax3/fmax1 array (Plan GD5 5.5,
// stage array, variant AR1 + LL1 + LT1) [DE XUAT]. Built on the AR1 copy above;
// module name, parameters, 36 ports, latency and II are unchanged (0 added
// cycles, 0 added flip-flops). Routed array stage before this change (run
// shared_numeric_fmax1_arrayreg_20261018T002113Z): 97.841 MHz, WNS -0.221 ns,
// 50 violating endpoints = lane-tag compare -> mac_fault_q CE (-0.221) and
// result_valid gather -> aggregate ACK -> dot16 advance -> CE of 692 flip-flops
// (-0.168..-0.042, three of twelve PEs). Two structural edits:
//  LL1 lane-local control. The children no longer see the aggregate (12-way
//      gathered) acknowledge / context-fire; each lane sees the sticky-gated
//      external signal only (mac_ack_lane, mac_ctx_lane, rq_ack_lane). The
//      aggregates stay exact where they define the ports (out_valid, in_ready,
//      ctx_ready, busy, coherence_fault) and in the divergence detectors.
//      From common reset the twelve lanes run in lockstep (proof F1: equal
//      valid vectors, tags, result_valid, active, context_loaded), so the
//      aggregate and the lane-local signal are equal at every cycle and every
//      port sequence equals the original one. A lane can only see a different
//      value in a cycle in which the original already latches the sticky fault
//      (partial result / ctx_ready divergence / rq partial), i.e. after internal
//      state corruption; from the next cycle every control port is held
//      (ready=0, valid=0, busy=1, coherence_fault=1) in both designs; only the
//      lane-internal state and the data behind out_valid=0 may differ.
//  LT1 late tag compare. The lane-tag equality uses neighbour lanes (lane k vs
//      k-1, fan-out 3 instead of 13 on the lane-0 tag bits; all-equal is an
//      equivalence relation, so the AND over neighbours equals the AND over
//      lane 0) and enters the sticky condition at the last LUT level through
//      three kept groups: cond = (early | all) & !(g0 & g1 & g2n), g2n = !early & ..
//      Same function as the original sticky condition at the same edge (AR1
//      timing kept).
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
    // FMAX_20261017 fmax4: LT1 neighbour compare; bit k = (tag of lane k == tag of lane k-1).
    wire [11:1] mac_lane_tag_equal;
    wire [11:0] unused_rq_lane_in_ready;
    wire [11:0] rq_lane_out_valid;
    wire [11:1] rq_lane_tag_equal;
    reg mac_fault_q;
    reg rq_fault_q;

    wire mac_all_results = &mac_lane_out_valid;
    wire rq_all_results = &rq_lane_out_valid;
    wire mac_partial_result = (|mac_lane_out_valid) && !mac_all_results;
    wire rq_partial_result = (|rq_lane_out_valid) && !rq_all_results;
    // FMAX_20261017 fmax4: mac_tag_mismatch / rq_tag_mismatch / mac_result_mismatch /
    // rq_result_mismatch (original wires, kept above AR1) are folded into the
    // restructured sticky condition mac_fault_set / rq_fault_set further below.
    // Original: wire mac_tag_mismatch = mac_all_results && !(&mac_lane_tag_equal);
    // Original: wire mac_result_mismatch = mac_partial_result || mac_tag_mismatch;

    // Immediate result guards prevent a bad aggregate ACK at the detection
    // edge. Control-ready checks below only latch faults: in_ready depends on
    // child out_ready, so putting it in this guard would create feedback.
    // FMAX_20261017: AR1 removes the 32-bit lane-tag equality (and its 12-way
    // AND) from the same-edge guard, i.e. from the aggregate valid/ACK cone that
    // drives every PE/RQ stall enable (array worst path result_tag_3 -> n904..n932
    // -> ack -> retired/advance CE, -5.820 ns). Partial validity stays immediate;
    // mac_tag_mismatch/rq_tag_mismatch still set the sticky fault at the same edge
    // through mac_result_mismatch/rq_result_mismatch below.
    // Original: assign mac_coherence_fault = mac_fault_q || mac_result_mismatch;
    // Original: assign rq_coherence_fault = rq_fault_q || rq_result_mismatch;
    assign mac_coherence_fault = mac_fault_q || mac_partial_result; // FMAX_20261017: AR1
    assign rq_coherence_fault = rq_fault_q || rq_partial_result;    // FMAX_20261017: AR1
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
    // FMAX_20261017 fmax4: LL1 - the aggregate ACK (mac_out_valid && mac_out_ready, a
    // 12-way gather in front of every PE stall/retire enable) is replaced for the
    // children by the lane-local acknowledge below. Equal while the lanes are in
    // lockstep (all result_valid equal, so all-valid == this lane valid).
    // Original: wire mac_out_ack = mac_out_valid && mac_out_ready;   (drove .out_ready of all PEs)
    wire mac_ack_lane = mac_out_ready && !mac_fault_q;      // FMAX_20261017 fmax4: LL1
    // FMAX_20261017 fmax4: LL1 - lane-local context command (the 12-way all-idle gather
    // of mac_ctx_fire is not needed by a PE: it checks its own ctx_ready). Equal to
    // mac_ctx_fire while the lanes are in lockstep (all idle == this lane idle).
    // Original: .ctx_valid(mac_ctx_fire) on every PE.
    wire mac_ctx_lane = mac_ctx_valid && !mac_fault_q;      // FMAX_20261017 fmax4: LL1
    assign mac_out_tag = mac_out_lane_tag[31:0];
    assign mac_busy = (|mac_lane_busy) || mac_coherence_fault;

    // Without a fault the result-valid vector is all-zero or all-one.
    // This is the factored AND of the original child elastic readies.
    assign rq_in_ready = (!rq_all_results || rq_out_ready) && !rq_coherence_fault;
    wire rq_in_fire = rq_in_valid && rq_in_ready;
    assign rq_out_valid = rq_all_results && !rq_coherence_fault;
    // FMAX_20261017 fmax4: LL1 for the RQ lanes (same argument as mac_ack_lane).
    // Original: wire rq_out_ack = rq_out_valid && rq_out_ready;   (drove .out_ready of all lanes)
    wire rq_ack_lane = rq_out_ready && !rq_fault_q;         // FMAX_20261017 fmax4: LL1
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

    // FMAX_20261017 fmax4: LT1 - sticky set condition, same function as the original
    //   mac_result_mismatch || mac_ctx_diverged || mac_ready_diverged || mac_busy_diverged
    // with mac_result_mismatch = partial || (all_results && !(&tag_equal)).
    // early = every term that does not need the 32-bit tag compare; the compare
    // (ALU chains, latest arrival) reaches the sticky enable through one kept
    // 4-input group level plus the final 4-input LUT:
    //   cond = early | (all & !E)           E = &tag_equal
    //        = (early | all) & !(!early & E)   (distributive law; checked exhaustively)
    // Group g2n folds !early in, so every kept net is a 4-input function.
    (* syn_keep = 1 *) wire mac_fault_early = mac_partial_result || mac_ctx_diverged
        || mac_ready_diverged || mac_busy_diverged;
    (* syn_keep = 1 *) wire mac_fault_armed = mac_fault_early || mac_all_results;
    (* syn_keep = 1 *) wire [2:0] mac_tag_grp;
    assign mac_tag_grp[0] = &mac_lane_tag_equal[4:1];
    assign mac_tag_grp[1] = &mac_lane_tag_equal[8:5];
    assign mac_tag_grp[2] = !mac_fault_early && (&mac_lane_tag_equal[11:9]);
    wire mac_fault_set = mac_fault_armed && !(&mac_tag_grp);

    (* syn_keep = 1 *) wire rq_fault_early = rq_partial_result || rq_ready_diverged;
    (* syn_keep = 1 *) wire rq_fault_armed = rq_fault_early || rq_all_results;
    (* syn_keep = 1 *) wire [2:0] rq_tag_grp;
    assign rq_tag_grp[0] = &rq_lane_tag_equal[4:1];
    assign rq_tag_grp[1] = &rq_lane_tag_equal[8:5];
    assign rq_tag_grp[2] = !rq_fault_early && (&rq_lane_tag_equal[11:9]);
    wire rq_fault_set = rq_fault_armed && !(&rq_tag_grp);

    always @(posedge clk) begin
        if (!rst_n) begin
            mac_fault_q <= 1'b0;
            rq_fault_q <= 1'b0;
        end else begin
            // Original: if (mac_result_mismatch || mac_ctx_diverged || mac_ready_diverged || mac_busy_diverged)
            if (mac_fault_set)      // FMAX_20261017 fmax4: LT1
                mac_fault_q <= 1'b1;
            // Original: if (rq_result_mismatch || rq_ready_diverged)
            if (rq_fault_set)       // FMAX_20261017 fmax4: LT1
                rq_fault_q <= 1'b1;
        end
    end

    genvar lane;
    generate
        for (lane=0; lane<12; lane=lane+1) begin : g_mac
            // FMAX_20261017 fmax4: LT1 neighbour compare (lane 0 is the chain head, no compare).
            // Original: assign mac_lane_tag_equal[lane] = mac_out_lane_tag[lane*32 +: 32] == mac_out_lane_tag[31:0];
            if (lane > 0) begin : g_cmp
                assign mac_lane_tag_equal[lane] =
                    mac_out_lane_tag[lane*32 +: 32] == mac_out_lane_tag[(lane-1)*32 +: 32];
            end
            eits_mac_pe #(.TAG_W(32), .MAX_BLOCKS(64)) mac (
                .clk(clk), .rst_n(rst_n),
                .ctx_valid(mac_ctx_lane), .ctx_ready(mac_lane_ctx_ready[lane]),    // FMAX_20261017 fmax4: LL1 (was mac_ctx_fire)
                .ctx_bias(mac_ctx_bias[lane*32 +: 32]),
                .in_valid(mac_in_fire), .in_ready(unused_mac_lane_in_ready[lane]),
                .in_activation(mac_in_activation[lane*128 +: 128]),
                .in_weight(mac_in_weight[lane*128 +: 128]),
                .in_first(mac_in_first), .in_last(mac_in_last), .in_tag(mac_in_tag),
                .out_valid(mac_lane_out_valid[lane]), .out_ready(mac_ack_lane),    // FMAX_20261017 fmax4: LL1 (was mac_out_ack)
                .out_acc(mac_out_acc[lane*32 +: 32]),
                .out_error(mac_out_error[lane]), .out_tag(mac_out_lane_tag[lane*32 +: 32]),
                .busy(mac_lane_busy[lane]),
                .input_context_loaded(mac_lane_context_loaded[lane]),
                .input_waiting_result_ack(mac_lane_waiting_result_ack[lane])
            );
        end
        for (lane=0; lane<12; lane=lane+1) begin : g_rq
            // FMAX_20261017 fmax4: LT1 neighbour compare.
            // Original: assign rq_lane_tag_equal[lane] = rq_out_lane_tag[lane*32 +: 32] == rq_out_lane_tag[31:0];
            if (lane > 0) begin : g_cmp
                assign rq_lane_tag_equal[lane] =
                    rq_out_lane_tag[lane*32 +: 32] == rq_out_lane_tag[(lane-1)*32 +: 32];
            end
            eits_requant_lane #(.TAG_W(32)) rq (
                .clk(clk), .rst_n(rst_n),
                .in_valid(rq_in_fire), .in_ready(unused_rq_lane_in_ready[lane]),
                .in_acc(rq_in_acc[lane*32 +: 32]),
                .in_multiplier(rq_in_multiplier[lane*24 +: 24]),
                .in_shift(rq_in_shift[lane*6 +: 6]), .in_relu(rq_in_relu[lane]),
                .in_tag(rq_in_tag), .out_valid(rq_lane_out_valid[lane]),
                .out_ready(rq_ack_lane), .out_value(rq_out_value[lane*8 +: 8]),    // FMAX_20261017 fmax4: LL1 (was rq_out_ack)
                .out_error(rq_out_error[lane]), .out_tag(rq_out_lane_tag[lane*32 +: 32]),
                .out_scaled32(rq_out_scaled32[lane*32 +: 32]),
                .out_scaled32_error(rq_out_scaled32_error[lane])
            );
        end
    endgenerate
endmodule
