// eits_p10_mean2_frontend - P8-07 128-channel height-mean2 frontend.
//
// 128 channels are arranged as 11 groups x 12 lanes (the last group has only
// 8 valid lanes).  Each of the 40 columns is a MEAN2 operation over two
// samples.  The frontend feeds the pinned eits_mean_vector MEAN2 engine and
// emits 11 groups x 40 columns = 440 output beats.
module eits_p10_mean2_frontend (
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
    output wire [3:0]  out_group,
    output wire [5:0]  out_col,
    output wire [11:0] out_mask,
    output wire [11:0] out_error,
    output wire [31:0] out_tag,
    output wire        busy,
    output wire        done,
    output wire        fault
);
    reg [3:0] group;
    reg [5:0] col;
    reg       samp;
    reg       wait_out;
    reg       busy_r;
    reg       done_r;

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
    assign out_col   = col;
    assign out_mask  = mv_out_mask;
    assign out_error = mv_out_error;
    assign out_tag   = mv_out_tag;

    wire [11:0] active_mask = in_lane_mask & ((group == 4'd10) ? 12'h0FF : 12'hFFF);

    /* verilator lint_off PINCONNECTEMPTY */
    eits_mean_vector u_mean (
        .clk(clk), .rst_n(rst_n),
        .guard_failed(1'b0), .guard_kill(1'b0),
        .in_valid(mv_in_valid), .in_ready(mv_in_ready),
        .in_kind(2'd1), .in_first(!samp),
        .in_last(samp), .in_sample_index({5'd0, samp}),
        .in_value(in_data), .in_lane_mask(active_mask),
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
            group    <= 4'd0;
            col      <= 6'd0;
            samp     <= 1'b0;
            wait_out <= 1'b0;
            busy_r   <= 1'b0;
            done_r   <= 1'b0;
        end else begin
            if (start && !busy_r) begin
                group    <= 4'd0;
                col      <= 6'd0;
                samp     <= 1'b0;
                wait_out <= 1'b0;
                busy_r   <= 1'b1;
                done_r   <= 1'b0;
            end else if (busy_r) begin
                if (mv_in_valid) begin
                    if (samp) begin
                        samp     <= 1'b0;
                        wait_out <= 1'b1;
                    end else begin
                        samp <= 1'b1;
                    end
                end
                if (mv_out_valid && out_ready) begin
                    wait_out <= 1'b0;
                    if (col == 6'd39) begin
                        col <= 6'd0;
                        if (group == 4'd10) begin
                            busy_r <= 1'b0;
                            done_r <= 1'b1;
                        end else begin
                            group <= group + 4'd1;
                        end
                    end else begin
                        col <= col + 6'd1;
                    end
                end
            end
        end
    end
endmodule
