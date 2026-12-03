// eits_p10_compute_array - P10 variant of eits_compute_array (RTL Plan Stage 2).
//
// Preserves the exact 12 SIMD16 MAC PEs, 12 5-stage RNE RQ lanes, atomic lockstep
// handshakes, partial-valid/ready divergence coherence monitoring, and hierarchy names
// (g_mac[i].mac, g_rq[i].rq) of canonical eits_compute_array.v.
// Area optimization: lane 0 keeps TAG_W=32 while lanes 1..11 use TAG_W=1,
// eliminating 11 x 31-bit x 7-stage redundant tag registers and 22 x 32-bit tag
// comparators while preserving full per-lane valid/ready/busy coherence monitoring.
module eits_p10_compute_array #(
    parameter FOLD_RQ             = 1'b0,
    parameter TRUSTED_NOCTX_READY = 1'b0
) (
    input  wire         clk,
    input  wire         rst_n,

    input  wire         mac_ctx_valid,
    output wire         mac_ctx_ready,
    input  wire [383:0] mac_ctx_bias,
    input  wire         mac_in_valid,
    output wire         mac_in_ready,
    input  wire [1535:0] mac_in_activation,
    input  wire [1535:0] mac_in_weight,
    input  wire         mac_in_first,
    input  wire         mac_in_last,
    input  wire [31:0]  mac_in_tag,
    output wire         mac_out_valid,
    input  wire         mac_out_ready,
    output wire [383:0] mac_out_acc,
    output wire [11:0]  mac_out_error,
    output wire [383:0] mac_out_lane_tag,
    output wire [31:0]  mac_out_tag,
    output wire         mac_busy,
    output wire         mac_coherence_fault,

    input  wire         rq_in_valid,
    output wire         rq_in_ready,
    input  wire [383:0] rq_in_acc,
    input  wire [287:0] rq_in_multiplier,
    input  wire [71:0]  rq_in_shift,
    input  wire [11:0]  rq_in_relu,
    input  wire [31:0]  rq_in_tag,
    output wire         rq_out_valid,
    input  wire         rq_out_ready,
    output wire [95:0]  rq_out_value,
    output wire [11:0]  rq_out_error,
    output wire [383:0] rq_out_scaled32,
    output wire [11:0]  rq_out_scaled32_error,
    output wire [383:0] rq_out_lane_tag,
    output wire [31:0]  rq_out_tag,
    output wire         rq_coherence_fault,
    output wire         rq_vector_due
);
    wire  full_rq_in_ready;
    wire  full_rq_out_valid;
    wire [95:0] full_rq_out_value;
    wire [11:0] full_rq_out_error;
    wire [383:0] full_rq_out_scaled32;
    wire [11:0] full_rq_out_scaled32_error;
    wire [383:0] full_rq_out_lane_tag;
    wire [31:0] full_rq_out_tag;
    wire  full_rq_coherence_fault;
    wire [11:0] mac_lane_ctx_ready;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [11:0] unused_mac_lane_in_ready;
    wire [11:0] unused_rq_lane_in_ready;
    /* verilator lint_on UNUSEDSIGNAL */
    wire [11:0] mac_lane_out_valid;
    wire [383:0] g_mac_out_acc;
    wire [11:0]  g_mac_out_error;
    reg          mac_skid_valid_q;
    (* syn_preserve = 1 *) reg mac_skid_valid_rdy_q;
    reg [383:0]  mac_skid_acc_q;
    reg [11:0]   mac_skid_error_q;
    reg [31:0]   mac_skid_tag_q;
    wire [11:0] mac_lane_busy;
    wire [11:0] mac_lane_context_loaded;
    wire [11:0] mac_lane_waiting_result_ack;
    wire [11:0] rq_lane_out_valid;
    wire [95:0] g_rq_out_value;
    wire [11:0] g_rq_out_error;
    wire [383:0] g_rq_out_scaled32;
    wire [11:0] g_rq_out_scaled32_error;
    reg         rq_skid_valid_q;
    reg [95:0]  rq_skid_value_q;
    reg [11:0]  rq_skid_error_q;
    reg [383:0] rq_skid_scaled32_q;
    reg [11:0]  rq_skid_scaled32_error_q;
    reg [31:0]  rq_skid_tag_q;
    reg         mac_fault_q;
    reg         rq_fault_q;

    wire mac_all_results     = &mac_lane_out_valid;
    wire rq_all_results      = &rq_lane_out_valid;
    wire mac_partial_result  = (|mac_lane_out_valid) && !mac_all_results;
    wire rq_partial_result   = (|rq_lane_out_valid)  && !rq_all_results;

    assign mac_coherence_fault = mac_fault_q || mac_partial_result;
    assign full_rq_coherence_fault  = rq_fault_q  || rq_partial_result;
    assign mac_ctx_ready       = (&mac_lane_ctx_ready) && !mac_coherence_fault;
    wire   mac_ctx_fire        = mac_ctx_valid && mac_ctx_ready;
    // Under TRUSTED_NOCTX_READY=1 (internal engine array), all 12 MAC lanes receive identical
    // ctx/in/ack strobes while mac_coherence_fault still monitors all 12 lanes on every cycle.
    // Using lane-0 status + mac_fault_q severs the 12-lane reduction tree from mac_in_ready -> u_hub -> u_par/u_dw.
    wire   g_mac_out_ready     = !mac_skid_valid_q && (TRUSTED_NOCTX_READY ? !mac_fault_q : !mac_coherence_fault);
    assign mac_in_ready        = TRUSTED_NOCTX_READY
                              ? (mac_lane_context_loaded[0]
                                 && (!mac_lane_waiting_result_ack[0] || !mac_skid_valid_rdy_q)
                                 && !mac_fault_q)
                              : ((&mac_lane_context_loaded)
                                 && (!(|mac_lane_waiting_result_ack) || !mac_skid_valid_rdy_q)
                                 && !mac_ctx_fire && !mac_coherence_fault);
    wire   mac_in_fire         = mac_in_valid && mac_in_ready;
    assign mac_out_valid       = TRUSTED_NOCTX_READY
                              ? ((mac_skid_valid_q || mac_lane_out_valid[0]) && !mac_fault_q)
                              : ((mac_skid_valid_q || mac_all_results) && !mac_coherence_fault);
    wire   g_mac_out_ack       = mac_all_results && g_mac_out_ready;
    wire [31:0] mac_tag0_w;
    assign mac_out_acc         = mac_skid_valid_q ? mac_skid_acc_q   : g_mac_out_acc;
    assign mac_out_error       = mac_skid_valid_q ? mac_skid_error_q : g_mac_out_error;
    assign mac_out_tag         = mac_skid_valid_q ? mac_skid_tag_q   : mac_tag0_w;
    assign mac_out_lane_tag    = {12{mac_out_tag}};
    assign mac_busy            = (|mac_lane_busy) || mac_skid_valid_q || mac_coherence_fault;

    wire   g_rq_out_ready      = !rq_skid_valid_q && !full_rq_coherence_fault;
    assign full_rq_in_ready         = (!rq_all_results || !rq_skid_valid_q) && !full_rq_coherence_fault;
    wire   rq_in_fire          = rq_in_valid && full_rq_in_ready;
    assign full_rq_out_valid        = (rq_skid_valid_q || rq_all_results) && !full_rq_coherence_fault;
    wire   g_rq_out_ack        = rq_all_results && g_rq_out_ready;
    wire [31:0] rq_tag0_w;
    assign full_rq_out_value          = rq_skid_valid_q ? rq_skid_value_q          : g_rq_out_value;
    assign full_rq_out_error          = rq_skid_valid_q ? rq_skid_error_q          : g_rq_out_error;
    assign full_rq_out_scaled32       = rq_skid_valid_q ? rq_skid_scaled32_q       : g_rq_out_scaled32;
    assign full_rq_out_scaled32_error = rq_skid_valid_q ? rq_skid_scaled32_error_q : g_rq_out_scaled32_error;
    assign full_rq_out_tag            = rq_skid_valid_q ? rq_skid_tag_q            : rq_tag0_w;
    assign full_rq_out_lane_tag       = {12{full_rq_out_tag}};

    wire        mac_ctx_diverged    = (|mac_lane_ctx_ready) && !(&mac_lane_ctx_ready);
    wire        mac_context_inhibit = mac_ctx_valid && (&mac_lane_ctx_ready);
    wire [11:0] mac_monitor_ready   = mac_lane_context_loaded
                                    & (~mac_lane_waiting_result_ack | {12{!mac_skid_valid_q}});
    wire        mac_ready_diverged  = !mac_context_inhibit
                                    && (|mac_monitor_ready) && !(&mac_monitor_ready);
    wire        mac_busy_diverged   = (|mac_lane_busy) && !(&mac_lane_busy);
    wire [11:0] rq_monitor_ready    = ~rq_lane_out_valid | {12{!rq_skid_valid_q}};
    wire        rq_ready_diverged   = (|rq_monitor_ready) && !(&rq_monitor_ready);

    always @(posedge clk) begin
        if (!rst_n) begin
            mac_fault_q          <= 1'b0;
            rq_fault_q           <= 1'b0;
            mac_skid_valid_q     <= 1'b0;
            mac_skid_valid_rdy_q <= 1'b0;
            rq_skid_valid_q      <= 1'b0;
        end else begin
            if (mac_partial_result || mac_ctx_diverged || mac_ready_diverged || mac_busy_diverged)
                mac_fault_q <= 1'b1;
            if (rq_partial_result || rq_ready_diverged)
                rq_fault_q <= 1'b1;
            if (!mac_coherence_fault) begin
                if (mac_skid_valid_q) begin
                    if (mac_out_ready) begin
                        mac_skid_valid_q     <= 1'b0;
                        mac_skid_valid_rdy_q <= 1'b0;
                    end
                end else if (mac_all_results && !mac_out_ready) begin
                    mac_skid_valid_q     <= 1'b1;
                    mac_skid_valid_rdy_q <= 1'b1;
                end
            end
            if (!full_rq_coherence_fault) begin
                if (rq_skid_valid_q) begin
                    if (rq_out_ready)
                        rq_skid_valid_q <= 1'b0;
                end else if (rq_all_results && !rq_out_ready) begin
                    rq_skid_valid_q <= 1'b1;
                end
            end
        end
    end

    (* syn_preserve = 1 *) reg mac_skid_v1_q, mac_skid_v2_q, mac_skid_v3_q;
    (* syn_preserve = 1 *) reg rq_skid_v1_q, rq_skid_v2_q;
    always @(posedge clk) begin
        if (!rst_n) begin
            mac_skid_v1_q <= 1'b0;
            mac_skid_v2_q <= 1'b0;
            mac_skid_v3_q <= 1'b0;
            rq_skid_v1_q  <= 1'b0;
            rq_skid_v2_q  <= 1'b0;
        end else begin
            if (!mac_coherence_fault) begin
                if (mac_skid_valid_q) begin
                    if (mac_out_ready) begin
                        mac_skid_v1_q <= 1'b0;
                        mac_skid_v2_q <= 1'b0;
                        mac_skid_v3_q <= 1'b0;
                    end
                end else if (mac_all_results && !mac_out_ready) begin
                    mac_skid_v1_q <= 1'b1;
                    mac_skid_v2_q <= 1'b1;
                    mac_skid_v3_q <= 1'b1;
                end
            end
            if (!full_rq_coherence_fault) begin
                if (rq_skid_valid_q) begin
                    if (rq_out_ready) begin
                        rq_skid_v1_q <= 1'b0;
                        rq_skid_v2_q <= 1'b0;
                    end
                end else if (rq_all_results && !rq_out_ready) begin
                    rq_skid_v1_q <= 1'b1;
                    rq_skid_v2_q <= 1'b1;
                end
            end
        end
    end

    // Distinct preserved skid-valid FFs keep every slice enable <=128 FFs
    // so GowinSynthesis cannot merge them onto PRIMARY/LW.
    wire mac_cap_en = !mac_coherence_fault && mac_all_results && !mac_out_ready;
    (* syn_keep = 1 *) wire mac_cap_0 = mac_cap_en && !mac_skid_valid_q;
    (* syn_keep = 1 *) wire mac_cap_1 = mac_cap_en && !mac_skid_v1_q;
    (* syn_keep = 1 *) wire mac_cap_2 = mac_cap_en && !mac_skid_v2_q;
    (* syn_keep = 1 *) wire mac_cap_3 = mac_cap_en && !mac_skid_v3_q;
    always @(posedge clk) begin
        if (mac_cap_0) mac_skid_acc_q[95:0]    <= g_mac_out_acc[95:0];
        if (mac_cap_1) mac_skid_acc_q[191:96]  <= g_mac_out_acc[191:96];
        if (mac_cap_2) mac_skid_acc_q[287:192] <= g_mac_out_acc[287:192];
        if (mac_cap_3) begin
            mac_skid_acc_q[383:288] <= g_mac_out_acc[383:288];
            mac_skid_error_q        <= g_mac_out_error;
            mac_skid_tag_q          <= mac_tag0_w;
        end
    end

    wire rq_cap_en = !full_rq_coherence_fault && rq_all_results && !rq_out_ready;
    (* syn_keep = 1 *) wire rq_skid_cap_a = rq_cap_en && !rq_skid_valid_q;
    (* syn_keep = 1 *) wire rq_skid_cap_b = rq_cap_en && !rq_skid_v1_q;
    (* syn_keep = 1 *) wire rq_skid_cap_c = rq_cap_en && !rq_skid_v2_q;
    always @(posedge clk) begin
        if (rq_skid_cap_a) begin
            rq_skid_scaled32_q[127:0] <= g_rq_out_scaled32[127:0];
            rq_skid_value_q           <= g_rq_out_value;
        end
        if (rq_skid_cap_b) begin
            rq_skid_scaled32_q[255:128] <= g_rq_out_scaled32[255:128];
            rq_skid_error_q             <= g_rq_out_error;
            rq_skid_scaled32_error_q    <= g_rq_out_scaled32_error;
        end
        if (rq_skid_cap_c) begin
            rq_skid_scaled32_q[383:256] <= g_rq_out_scaled32[383:256];
            rq_skid_tag_q               <= rq_tag0_w;
        end
    end

    genvar lane;
    generate
        for (lane = 0; lane < 12; lane = lane + 1) begin : g_mac
            localparam integer TW_L = (lane == 0) ? 32 : 1;
            /* verilator lint_off UNUSEDSIGNAL */
            wire [TW_L-1:0] l_tag_out;
            /* verilator lint_on UNUSEDSIGNAL */
            wire [TW_L-1:0] l_tag_in = (lane == 0) ? mac_in_tag[TW_L-1:0] : {TW_L{1'b0}};
            if (lane == 0) begin : g_mac_t0
                assign mac_tag0_w = l_tag_out;
            end
            eits_p10_mac_pe #(.TAG_W(TW_L), .MAX_BLOCKS(64)) mac (
                .clk(clk), .rst_n(rst_n),
                .ctx_valid(mac_ctx_fire), .ctx_ready(mac_lane_ctx_ready[lane]),
                .ctx_bias(mac_ctx_bias[lane*32 +: 32]),
                .in_valid(mac_in_fire), .in_ready(unused_mac_lane_in_ready[lane]),
                .in_activation(mac_in_activation[lane*128 +: 128]),
                .in_weight(mac_in_weight[lane*128 +: 128]),
                .in_first(mac_in_first), .in_last(mac_in_last), .in_tag(l_tag_in),
                .out_valid(mac_lane_out_valid[lane]), .out_ready(g_mac_out_ack),
                .out_acc(g_mac_out_acc[lane*32 +: 32]),
                .out_error(g_mac_out_error[lane]), .out_tag(l_tag_out),
                .busy(mac_lane_busy[lane]),
                .input_context_loaded(mac_lane_context_loaded[lane]),
                .input_waiting_result_ack(mac_lane_waiting_result_ack[lane])
            );
        end

        for (lane = 0; lane < (FOLD_RQ ? 0 : 12); lane = lane + 1) begin : g_rq
            localparam integer TW_R = (lane == 0) ? 32 : 1;
            /* verilator lint_off UNUSEDSIGNAL */
            wire [TW_R-1:0] r_tag_out;
            /* verilator lint_on UNUSEDSIGNAL */
            wire [TW_R-1:0] r_tag_in = (lane == 0) ? rq_in_tag[TW_R-1:0] : {TW_R{1'b0}};
            if (lane == 0) begin : g_rq_t0
                assign rq_tag0_w = r_tag_out;
            end
            eits_p10_requant_lane #(.TAG_W(TW_R)) rq (
                .clk(clk), .rst_n(rst_n),
                .in_valid(rq_in_fire), .in_ready(unused_rq_lane_in_ready[lane]),
                .in_acc(rq_in_acc[lane*32 +: 32]),
                .in_multiplier(rq_in_multiplier[lane*24 +: 24]),
                .in_shift(rq_in_shift[lane*6 +: 6]), .in_relu(rq_in_relu[lane]),
                .in_tag(r_tag_in), .out_valid(rq_lane_out_valid[lane]),
                .out_ready(g_rq_out_ack), .out_value(g_rq_out_value[lane*8 +: 8]),
                .out_error(g_rq_out_error[lane]), .out_tag(r_tag_out),
                .out_scaled32(g_rq_out_scaled32[lane*32 +: 32]),
                .out_scaled32_error(g_rq_out_scaled32_error[lane])
            );
        end
    endgenerate
    generate if (FOLD_RQ) begin : g_four_lane
        assign rq_lane_out_valid = 12'd0;
        assign unused_rq_lane_in_ready = 12'd0;
        assign g_rq_out_value = 96'd0;
        assign g_rq_out_error = 12'd0;
        assign g_rq_out_scaled32 = 384'd0;
        assign g_rq_out_scaled32_error = 12'd0;
        assign rq_tag0_w = 32'd0;
        eits_p10_grouped_rq u_fold (
            .clk(clk),
            .rst_n(rst_n),
            .rq_in_valid(rq_in_valid),
            .rq_in_acc(rq_in_acc),
            .rq_in_multiplier(rq_in_multiplier),
            .rq_in_shift(rq_in_shift),
            .rq_in_relu(rq_in_relu),
            .rq_in_tag(rq_in_tag),
            .rq_out_ready(rq_out_ready),
            .rq_in_ready(rq_in_ready),
            .rq_out_valid(rq_out_valid),
            .rq_out_value(rq_out_value),
            .rq_out_error(rq_out_error),
            .rq_out_scaled32(rq_out_scaled32),
            .rq_out_scaled32_error(rq_out_scaled32_error),
            .rq_out_lane_tag(rq_out_lane_tag),
            .rq_out_tag(rq_out_tag),
            .rq_coherence_fault(rq_coherence_fault), .rq_vector_due(rq_vector_due)
        );
    end else begin : g_twelve_lane
        assign rq_vector_due = full_rq_out_valid;
        assign rq_in_ready = full_rq_in_ready;
        assign rq_out_valid = full_rq_out_valid;
        assign rq_out_value = full_rq_out_value;
        assign rq_out_error = full_rq_out_error;
        assign rq_out_scaled32 = full_rq_out_scaled32;
        assign rq_out_scaled32_error = full_rq_out_scaled32_error;
        assign rq_out_lane_tag = full_rq_out_lane_tag;
        assign rq_out_tag = full_rq_out_tag;
        assign rq_coherence_fault = full_rq_coherence_fault;
    end endgenerate
endmodule

// Two RNE lanes execute a twelve-lane vector in six successive groups.
// Each physical lane retains the proven signed multiplier, RNE and clamp.
// Held input vectors and completed output vectors use independent storage.
// A stalled consumer stops the two lanes together when the next result reaches their outputs.
module eits_p10_grouped_rq (
    input wire clk, rst_n, rq_in_valid, rq_out_ready,
    output wire rq_in_ready, rq_out_valid,
    input wire [383:0] rq_in_acc,
    input wire [287:0] rq_in_multiplier,
    input wire [71:0] rq_in_shift,
    input wire [11:0] rq_in_relu,
    input wire [31:0] rq_in_tag,
    output reg [95:0] rq_out_value,
    output reg [11:0] rq_out_error,
    output reg [383:0] rq_out_scaled32,
    output reg [11:0] rq_out_scaled32_error,
    output reg [31:0] rq_out_tag,
    output wire [383:0] rq_out_lane_tag,
    output wire rq_coherence_fault, rq_vector_due
);
    reg issuing, completed, sticky_fault;
    reg [2:0] give, take;
    // Replicate issuing across 4 banks so 788-FF input capture (acc/mul/shift/relu/tag)
    // splits into <=200-FF fanout groups and never steals a global LW clock/reset spine.
    (* syn_preserve = 1 *) reg       issuing_r0, issuing_r1, issuing_r2, issuing_r3;
    reg [31:0] tag;
    reg [383:0] acc;
    reg [287:0] mul;
    reg [71:0] shift;
    reg [11:0] relu;
    wire [1:0] lane_ready, lane_valid;
    wire [15:0] returned_value;
    wire [63:0] returned_scaled;
    wire [1:0] returned_error, returned_scaled_error;
    wire [34:0] returned_tag;
    wire [1:0] bad_group;
    // Independent issue scoreboard, including the final group of each vector.
    // It follows the launch stream, not the returned lane tags or output valid.
    (* syn_preserve = 1 *) reg [4:0] expected_pipeline;
    reg [4:0] expected_tail;
    (* syn_preserve = 1 *) reg expected_completed;
    wire all_valid = &lane_valid;
    wire all_ready = &lane_ready;
    wire partial_result = (|lane_valid) && !all_valid;
    wire partial_ready = (|lane_ready) && !all_ready;
    wire wrong_group = all_valid && (|bad_group);
    // partial_ready is sampled on the edge. The RNE input-ready function depends
    // on out_ready; feeding partial_ready back here would create a ready loop.
    wire lost_token = expected_pipeline[4] != all_valid || expected_completed != completed;
    assign rq_coherence_fault = sticky_fault || partial_result || wrong_group || lost_token;
    wire release_result = !completed || rq_out_ready;
    wire retire = all_valid && release_result && !rq_coherence_fault;
    wire launch = issuing && all_ready && !rq_coherence_fault;
    // Timing cut (cand_d1_16): decouple rq_in_ready from all_ready/retire/rq_out_ready so
    // u_os/write_ready never chains combinationally into u_lif_join -> u_tc -> mac_skid_acc_q/CE
    // (-0.432 ns path 17-18 in d1_13). Accept and launch become strictly mutually exclusive.
    assign rq_in_ready = !issuing && !rq_coherence_fault;
    wire accept   = rq_in_valid && rq_in_ready;
    wire accept_0 = rq_in_valid && !issuing_r0 && !rq_coherence_fault;
    wire accept_1 = rq_in_valid && !issuing_r1 && !rq_coherence_fault;
    wire accept_2 = rq_in_valid && !issuing_r2 && !rq_coherence_fault;
    wire accept_3 = rq_in_valid && !issuing_r3 && !rq_coherence_fault;
    assign rq_vector_due = expected_completed;
    assign rq_out_valid = completed && !rq_coherence_fault;
    assign rq_out_lane_tag = {12{rq_out_tag}};

    genvar p;
    generate for (p=0; p<2; p=p+1) begin : g_phys
        localparam integer TW = (p==0) ? 35 : 3;
        wire [TW-1:0] lane_tag_in, lane_tag_out;
        if (p==0) begin : g_full_tag
            assign lane_tag_in = {tag,give};
            assign returned_tag = lane_tag_out;
        end else begin : g_group_tag
            assign lane_tag_in = give;
        end
        assign bad_group[p] = lane_tag_out[2:0] != take;
        reg [31:0] a;
        reg [23:0] m;
        reg [5:0]  s;
        reg        r;
        always @* begin
            case (give)
                3'd0: begin a = acc[(0+p)*32+:32];  m = mul[(0+p)*24+:24];  s = shift[(0+p)*6+:6];  r = relu[0+p];  end
                3'd1: begin a = acc[(2+p)*32+:32];  m = mul[(2+p)*24+:24];  s = shift[(2+p)*6+:6];  r = relu[2+p];  end
                3'd2: begin a = acc[(4+p)*32+:32];  m = mul[(4+p)*24+:24];  s = shift[(4+p)*6+:6];  r = relu[4+p];  end
                3'd3: begin a = acc[(6+p)*32+:32];  m = mul[(6+p)*24+:24];  s = shift[(6+p)*6+:6];  r = relu[6+p];  end
                3'd4: begin a = acc[(8+p)*32+:32];  m = mul[(8+p)*24+:24];  s = shift[(8+p)*6+:6];  r = relu[8+p];  end
                default: begin a = acc[(10+p)*32+:32]; m = mul[(10+p)*24+:24]; s = shift[(10+p)*6+:6]; r = relu[10+p]; end
            endcase
        end
        eits_p10_requant_lane #(.TAG_W(TW)) rq (
            .clk(clk), .rst_n(rst_n), .in_valid(launch), .in_ready(lane_ready[p]),
            .in_acc(a), .in_multiplier(m), .in_shift(s), .in_relu(r), .in_tag(lane_tag_in),
            .out_valid(lane_valid[p]), .out_ready(retire),
            .out_value(returned_value[p*8+:8]), .out_error(returned_error[p]),
            .out_scaled32(returned_scaled[p*32+:32]), .out_scaled32_error(returned_scaled_error[p]),
            .out_tag(lane_tag_out));
    end endgenerate

    always @(posedge clk) begin
        if (!rst_n) begin
            issuing <= 1'b0;
            issuing_r0 <= 1'b0; issuing_r1 <= 1'b0; issuing_r2 <= 1'b0; issuing_r3 <= 1'b0;
            completed <= 1'b0;
            sticky_fault <= 1'b0;
            expected_pipeline <= 5'd0;
            expected_tail <= 5'd0;
            expected_completed <= 1'b0;
            take <= 3'd0;
            give <= 3'd0;
        end else begin
            if (!expected_pipeline[4] || !expected_completed || rq_out_ready) begin
                expected_pipeline <= {expected_pipeline[3:0], launch};
                expected_tail <= {expected_tail[3:0], give == 3'd5};
            end
            if (!expected_completed || rq_out_ready)
                expected_completed <= expected_pipeline[4] && expected_tail[4];
            if (partial_ready || partial_result || wrong_group || lost_token) sticky_fault <= 1'b1;
            if (accept) begin
                issuing <= 1'b1;
                issuing_r0 <= 1'b1; issuing_r1 <= 1'b1; issuing_r2 <= 1'b1; issuing_r3 <= 1'b1;
                give <= 3'd0;
            end else if (launch) begin
                if (give == 3'd5) begin
                    issuing <= 1'b0;
                    issuing_r0 <= 1'b0; issuing_r1 <= 1'b0; issuing_r2 <= 1'b0; issuing_r3 <= 1'b0;
                end else begin
                    give <= give + 3'd1;
                end
            end
            if (rq_out_valid && rq_out_ready) completed <= 1'b0;
            if (retire) begin
                if (take==3'd5) begin
                    completed <= 1'b1;
                    take <= 3'd0;
                end else take <= take + 3'd1;
            end
        end
    end
    always @(posedge clk) begin
        if (accept_0) acc[191:0]   <= rq_in_acc[191:0];
        if (accept_1) acc[383:192] <= rq_in_acc[383:192];
        if (accept_2) mul[191:0]   <= rq_in_multiplier[191:0];
        if (accept_3) begin
            mul[287:192] <= rq_in_multiplier[287:192];
            shift        <= rq_in_shift;
            relu         <= rq_in_relu;
            tag          <= rq_in_tag;
        end
        if (retire && take==3'd5) rq_out_tag <= returned_tag[34:3];
    end
    genvar g;
    generate for (g=0; g<6; g=g+1) begin : g_collect
        always @(posedge clk) if (retire && take==g[2:0]) begin
            rq_out_value[g*16+:16] <= returned_value;
            rq_out_scaled32[g*64+:64] <= returned_scaled;
            rq_out_error[g*2+:2] <= returned_error;
            rq_out_scaled32_error[g*2+:2] <= returned_scaled_error;
        end
    end endgenerate
endmodule
