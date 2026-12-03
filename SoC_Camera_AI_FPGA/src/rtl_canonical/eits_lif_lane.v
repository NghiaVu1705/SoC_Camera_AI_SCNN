// One channel's scalar update; map ownership/epoch/atomic commit are external.
// Leak3, S16 clipping before threshold comparison, then soft reset.
// Widen update to33bits so arbitrary valid INT32 current cannot wrap.
module eits_lif_lane #(
    parameter TAG_W = 32
) (
    input wire clk,
    input wire rst_n,
    input wire in_valid,
    output wire in_ready,
    input wire in_state_valid,
    input wire signed [15:0] in_old_state,
    input wire signed [31:0] in_current,
    input wire [15:0] in_threshold,
    input wire [TAG_W-1:0] in_tag,
    output wire out_valid,
    input wire out_ready,
    output wire signed [15:0] out_state,
    output wire out_spike,
    output wire out_saturated,
    output wire out_error,
    output wire [TAG_W-1:0] out_tag
);
    reg [2:0] valid;
    wire advance = !valid[2] || out_ready;
    assign in_ready = advance;
    assign out_valid = valid[2];
    wire signed [15:0] old_value = in_state_valid ? in_old_state : 16'sd0;
    wire signed [32:0] old_wide = $signed({{17{old_value[15]}},old_value});
    wire signed [32:0] current_wide = $signed({in_current[31],in_current});
    reg signed [32:0] update_value;
    reg signed [15:0] clipped;
    reg signed [15:0] state_value;
    reg saturated1, saturated2, spike_value;
    reg [15:0] threshold [0:1];
    reg [2:0] error;
    reg [TAG_W-1:0] tag [0:2];
    assign out_state = state_value;
    assign out_spike = spike_value;
    assign out_saturated = saturated2;
    assign out_error = error[2];
    assign out_tag = tag[2];
    integer i;
    always @(posedge clk) begin
        if (!rst_n) begin
            valid <= 3'b0;
        end else if (advance) begin
            valid <= {valid[1:0],in_valid};
            update_value <= old_wide - (old_wide >>> 3) + current_wide;
            threshold[0] <= in_threshold;
            threshold[1] <= threshold[0];
            error <= {error[1:0],(in_threshold == 16'd0 || in_threshold[15])};
            tag[0] <= in_tag;
            for (i=1; i<3; i=i+1) tag[i] <= tag[i-1];
            if (update_value > 33'sd32767) begin
                clipped <= 16'sd32767;
                saturated1 <= 1'b1;
            end else if (update_value < -33'sd32768) begin
                clipped <= 16'sh8000;
                saturated1 <= 1'b1;
            end else begin
                clipped <= update_value[15:0];
                saturated1 <= 1'b0;
            end
            saturated2 <= saturated1;
            if (!error[1] && clipped >= $signed(threshold[1])) begin
                state_value <= clipped - $signed(threshold[1]);
                spike_value <= 1'b1;
            end else begin
                state_value <= clipped;
                spike_value <= 1'b0;
            end
        end
    end
endmodule
