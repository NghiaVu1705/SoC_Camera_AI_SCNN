// P10 Stage-2 area variant of eits_mean_vector (canonical C3 M1B60).
// Preserves exact ports, latency, protocol/numeric semantics, and bit-exact
// rounding of eits_mean_vector while offloading MEAN36 product1821 (11b x 11b)
// to DSP MULT12X12 via syn_multstyle="dsp" (eliminating ~1,080 soft ALUs in u_fe).
module eits_p10_mean_vector #(
    parameter integer USE_DSP_MUL = 1
) (
    input wire clk,
    input wire rst_n,
    input wire guard_failed,
    input wire guard_kill,
    input wire in_valid,
    output wire in_ready,
    input wire [1:0] in_kind,
    input wire in_first,
    input wire in_last,
    input wire [5:0] in_sample_index,
    input wire [95:0] in_value,
    input wire [11:0] in_lane_mask,
    input wire [11:0] in_source_error,
    input wire [31:0] in_tag,
    output wire out_valid,
    input wire out_ready,
    output reg [1:0] out_kind,
    output reg [95:0] out_value,
    output reg [11:0] out_lane_mask,
    output reg [11:0] out_error,
    output reg [31:0] out_tag,
    output reg [5:0] out_count,
    output wire candidate_in_ready,
    output wire candidate_out_valid,
    output wire [1:0] credits_used,
    output wire empty,
    output wire fault,
    output wire packet_fault_now,
    output wire local_fault_sticky,
    output reg diagnostic_valid,
    output reg [7:0] diagnostic_code,
    output reg [31:0] diagnostic_tag,
    output reg [31:0] diagnostic_expected_tag,
    output reg [5:0] diagnostic_sample_index
);
    localparam [1:0] KIND_MEAN36 = 2'd0;
    localparam [1:0] KIND_MEAN2 = 2'd1;

    reg active_q;
    reg [155:0] accumulator_q;
    reg [1:0] active_kind_q;
    reg [11:0] active_mask_q;
    reg [11:0] active_error_q;
    reg [31:0] active_tag_q;
    reg [5:0] sample_count_q;

    reg s0_valid_q;
    reg [155:0] s0_biased_sum_q;
    reg [1:0] s0_kind_q;
    reg [11:0] s0_mask_q;
    reg [11:0] s0_error_q;
    reg [31:0] s0_tag_q;
    reg [5:0] s0_count_q;
    reg output_valid_q;
    reg sticky_fault_q;

    wire expected_last = sample_count_q ==
        ((active_kind_q == KIND_MEAN36) ? 6'd35 : 6'd1);
    wire sequence_bad = active_q
        ? (in_first || (in_sample_index != sample_count_q)
            || (in_last != expected_last))
        : (!in_first || (in_sample_index != 6'd0) || in_last);
    wire continuation_bad = active_q && ((in_kind != active_kind_q)
        || (in_tag != active_tag_q) || (in_lane_mask != active_mask_q));
    wire duplicate_first_tag = in_first &&
        ((active_q && (in_tag == active_tag_q))
        || (s0_valid_q && (in_tag == s0_tag_q))
        || (output_valid_q && (in_tag == out_tag)));

    wire [11:0] negative_lane;
    genvar check_lane;
    generate
        for (check_lane=0; check_lane<12; check_lane=check_lane+1) begin : g_check
            assign negative_lane[check_lane] = in_lane_mask[check_lane]
                && in_value[check_lane*8+7];
        end
    endgenerate

    reg [7:0] packet_code;
    always @* begin
        packet_code = 8'd0;
        if ((in_kind != KIND_MEAN36) && (in_kind != KIND_MEAN2))
            packet_code = 8'd1;
        else if (sequence_bad)
            packet_code = 8'd2;
        else if (continuation_bad)
            packet_code = 8'd3;
        else if (duplicate_first_tag)
            packet_code = 8'd4;
        else if (|negative_lane)
            packet_code = 8'd5;
    end
    assign packet_fault_now = rst_n && in_valid && (packet_code != 8'd0);
    assign local_fault_sticky = sticky_fault_q;
    wire local_fault = sticky_fault_q || packet_fault_now;
    assign fault = rst_n && (guard_failed || guard_kill || local_fault);

    wire pipeline_advance = !output_valid_q || out_ready;
    wire input_capacity = !active_q || !expected_last || pipeline_advance;
    assign candidate_in_ready = rst_n && input_capacity;
    assign candidate_out_valid = rst_n && output_valid_q;
    wire semantic_run = rst_n && !guard_failed && !guard_kill && !local_fault;
    assign in_ready = candidate_in_ready && semantic_run;
    assign out_valid = candidate_out_valid && semantic_run;
    wire input_accept = in_valid && in_ready;
    wire final_accept = input_accept && in_last;

    assign credits_used = {1'b0,active_q} + {1'b0,s0_valid_q}
        + {1'b0,output_valid_q};
    assign empty = semantic_run && (credits_used == 2'd0);

    wire [11:0] live_source_error = in_source_error & in_lane_mask;
    wire [11:0] next_error = in_first ? live_source_error
        : (active_error_q | live_source_error);
    wire [155:0] next_accumulator;
    wire [155:0] next_biased_sum;
    wire [95:0] finalized_value;
    genvar lane;
    generate
        for (lane=0; lane<12; lane=lane+1) begin : g_mean
            wire [12:0] sample_unsigned = {5'b0,in_value[lane*8 +: 8]};
            wire [12:0] sum_with_sample = in_first ? sample_unsigned
                : (accumulator_q[lane*13 +: 13] + sample_unsigned);
            assign next_accumulator[lane*13 +: 13] = in_lane_mask[lane]
                ? sum_with_sample : 13'd0;
            assign next_biased_sum[lane*13 +: 13] = in_lane_mask[lane]
                ? (sum_with_sample + ((in_kind == KIND_MEAN36) ? 13'd18 : 13'd1))
                : 13'd0;

            wire [10:0] t = s0_biased_sum_q[lane*13+2 +: 11];
            /* verilator lint_off UNUSEDSIGNAL */
            wire unused_rounding_bit = s0_biased_sum_q[lane*13];
            wire unused_bit1 = s0_biased_sum_q[lane*13+1];
            /* verilator lint_on UNUSEDSIGNAL */
            wire [20:0] product1821;
            if (USE_DSP_MUL != 0) begin : g_dsp_mul
                (* syn_multstyle = "dsp" *) wire [21:0] prod22_w = {11'd0, t} * 22'd1821;
                /* verilator lint_off UNUSEDSIGNAL */
                wire unused_p21 = prod22_w[21];
                /* verilator lint_on UNUSEDSIGNAL */
                assign product1821 = prod22_w[20:0];
            end else begin : g_alu_mul
                wire [20:0] t21 = {10'b0,t};
                wire [20:0] term_pair0 = (t21 << 10) + (t21 << 9);
                wire [20:0] term_pair1 = (t21 << 8) + (t21 << 4);
                wire [20:0] term_pair2 = (t21 << 3) + (t21 << 2);
                wire [20:0] branch0 = term_pair0 + term_pair1;
                wire [20:0] branch1 = term_pair2 + t21;
                assign product1821 = branch0 + branch1;
            end
            /* verilator lint_off UNUSEDSIGNAL */
            wire [13:0] unused_division_fraction = product1821[13:0];
            /* verilator lint_on UNUSEDSIGNAL */
            wire [7:0] mean36_value = {1'b0,product1821[20:14]};
            wire [7:0] mean2_value = s0_biased_sum_q[lane*13+1 +: 8];
            assign finalized_value[lane*8 +: 8] = !s0_mask_q[lane]
                ? 8'd0 : ((s0_kind_q == KIND_MEAN36) ? mean36_value : mean2_value);
        end
    endgenerate

    always @(posedge clk) begin
        if (!rst_n) begin
            active_q <= 1'b0;
            sample_count_q <= 6'd0;
            s0_valid_q <= 1'b0;
            output_valid_q <= 1'b0;
            sticky_fault_q <= 1'b0;
            diagnostic_valid <= 1'b0;
            diagnostic_code <= 8'd0;
            diagnostic_tag <= 32'd0;
            diagnostic_expected_tag <= 32'd0;
            diagnostic_sample_index <= 6'd0;
        end else begin
            if (!guard_failed && packet_fault_now && !sticky_fault_q) begin
                sticky_fault_q <= 1'b1;
                diagnostic_valid <= 1'b1;
                diagnostic_code <= packet_code;
                diagnostic_tag <= in_tag;
                diagnostic_expected_tag <= active_q ? active_tag_q : 32'd0;
                diagnostic_sample_index <= in_sample_index;
            end

            if (semantic_run) begin
                if (pipeline_advance) begin
                    output_valid_q <= s0_valid_q;
                    if (s0_valid_q) begin
                        out_kind <= s0_kind_q;
                        out_value <= finalized_value;
                        out_lane_mask <= s0_mask_q;
                        out_error <= s0_error_q;
                        out_tag <= s0_tag_q;
                        out_count <= s0_count_q;
                    end
                    s0_valid_q <= final_accept;
                    if (final_accept) begin
                        s0_biased_sum_q <= next_biased_sum;
                        s0_kind_q <= in_kind;
                        s0_mask_q <= in_lane_mask;
                        s0_error_q <= next_error & in_lane_mask;
                        s0_tag_q <= in_tag;
                        s0_count_q <= (in_kind == KIND_MEAN36) ? 6'd36 : 6'd2;
                    end
                end

                if (input_accept) begin
                    accumulator_q <= next_accumulator;
                    active_error_q <= next_error & in_lane_mask;
                    if (in_first) begin
                        active_q <= 1'b1;
                        active_kind_q <= in_kind;
                        active_mask_q <= in_lane_mask;
                        active_tag_q <= in_tag;
                        sample_count_q <= 6'd1;
                    end else if (in_last) begin
                        active_q <= 1'b0;
                    end else begin
                        sample_count_q <= sample_count_q + 6'd1;
                    end
                end
            end
        end
    end
endmodule
