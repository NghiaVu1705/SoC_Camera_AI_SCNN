// eits_p10_mean6x6_frontend - P8-07 96-channel 6x6 mean frontend.
//
// 96 channels are arranged as 8 groups x 12 lanes.  The frontend feeds 36
// samples per group into the pinned eits_mean_vector MEAN36 engine and emits
// one 12-lane mean per group.  Total 288 input beats and 8 output beats.
module eits_p10_mean6x6_frontend (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,
    input  wire        in_valid,
    output wire        in_ready,
    input  wire [95:0] in_data,
    input  wire [11:0] in_lane_mask,
    input  wire [31:0] in_tag,
    output wire        out_valid,
    input  wire        out_ready,
    output wire [95:0] out_data,
    output wire [2:0]  out_group,
    output wire [11:0] out_mask,
    output wire [11:0] out_error,
    output wire [31:0] out_tag,
    output wire        busy,
    output wire        done,
    output wire        fault
);
    reg [2:0]  group;
    reg [5:0]  sample;
    reg        wait_out;
    reg        busy_r;
    reg        done_r;

    wire        mv_in_ready;
    wire        mv_out_valid;
    wire [95:0] mv_out_value;
    wire [11:0] mv_out_mask;
    wire [11:0] mv_out_error;
    wire [31:0] mv_out_tag;

    assign busy = busy_r;
    assign done = done_r;
    assign in_ready = busy_r && !wait_out && mv_in_ready;
    wire mv_in_valid = in_valid && busy_r && !wait_out;

    assign out_valid = mv_out_valid;
    assign out_data  = mv_out_value;
    assign out_group = group;
    assign out_mask  = mv_out_mask;
    assign out_error = mv_out_error;
    assign out_tag   = mv_out_tag;

    /* verilator lint_off PINCONNECTEMPTY */
    eits_p10_mean_vector #(.USE_DSP_MUL(1)) u_mean (
        .clk(clk), .rst_n(rst_n),
        .guard_failed(1'b0), .guard_kill(1'b0),
        .in_valid(mv_in_valid), .in_ready(mv_in_ready),
        .in_kind(2'd0), .in_first(sample == 6'd0),
        .in_last(sample == 6'd35), .in_sample_index(sample),
        .in_value(in_data), .in_lane_mask(in_lane_mask),
        .in_source_error(12'd0), .in_tag(in_tag),
        .out_valid(mv_out_valid), .out_ready(out_ready),
        .out_kind(), .out_value(mv_out_value), .out_lane_mask(mv_out_mask),
        .out_error(mv_out_error), .out_tag(mv_out_tag), .out_count(),
        .candidate_in_ready(), .candidate_out_valid(), .credits_used(),
        .empty(), .fault(fault), .packet_fault_now(), .local_fault_sticky(),
        .diagnostic_valid(), .diagnostic_code(), .diagnostic_tag(),
        .diagnostic_expected_tag(), .diagnostic_sample_index()
    );
    /* verilator lint_on PINCONNECTEMPTY */

    always @(posedge clk) begin
        if (!rst_n) begin
            group     <= 3'd0;
            sample    <= 6'd0;
            wait_out  <= 1'b0;
            busy_r    <= 1'b0;
            done_r    <= 1'b0;
        end else begin
            if (start && !busy_r) begin
                group    <= 3'd0;
                sample   <= 6'd0;
                wait_out <= 1'b0;
                busy_r   <= 1'b1;
                done_r   <= 1'b0;
            end else if (busy_r) begin
                if (mv_in_valid) begin
                    if (sample == 6'd35) begin
                        sample   <= 6'd0;
                        wait_out <= 1'b1;
                    end else begin
                        sample <= sample + 6'd1;
                    end
                end
                if (mv_out_valid && out_ready) begin
                    if (group == 3'd7) begin
                        busy_r <= 1'b0;
                        done_r <= 1'b1;
                    end else begin
                        group    <= group + 3'd1;
                        wait_out <= 1'b0;
                    end
                end
            end
        end
    end
endmodule
