// eits_p10_requant_lane_r2 - CR-P0-03 P10 RQ variant.
//
// Same numerical behavior and ports as the pinned eits_requant_lane, with one
// extra pipeline stage in the rounding decision.  The canonical file is not
// modified.  Latency is 6 clocks (canonical is 5); valid/tag/error pipelines
// are extended to six stages so stall behavior is preserved.
//
// Stage map:
//   0 input/product
//   1 magnitude/shift/sign
//   2 shifted magnitude + remainder + halfway
//   3 RNE round decision (registered)
//   4 rounded magnitude (registered)
//   5 clamp/scaled32/output registers
module eits_p10_requant_lane_r2 #(
    parameter TAG_W = 32
) (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               in_valid,
    output wire               in_ready,
    input  wire signed [31:0] in_acc,
    input  wire [23:0]        in_multiplier,
    input  wire [5:0]         in_shift,
    input  wire               in_relu,
    input  wire [TAG_W-1:0]   in_tag,
    output wire               out_valid,
    input  wire               out_ready,
    output wire signed [7:0]  out_value,
    output wire               out_error,
    output wire [TAG_W-1:0]   out_tag,
    output wire signed [31:0] out_scaled32,
    output wire               out_scaled32_error
);
    reg [5:0] valid;
    wire advance = !valid[5] || out_ready;
    assign in_ready = advance;
    assign out_valid = valid[5];

    // stage 0
    /* verilator lint_off UNUSEDSIGNAL */
    reg signed [62:0] product;   // bits 61:56 are sign/guard only
    /* verilator lint_on UNUSEDSIGNAL */
    reg [5:0] shift0;
    reg relu0, err0;
    reg [TAG_W-1:0] tag0;

    // stage 1
    reg [55:0] magnitude1;
    reg [5:0] shift1;
    reg sign1, relu1, err1;
    reg [TAG_W-1:0] tag1;

    // stage 2
    reg [55:0] shifted2;
    reg        guard2, sticky2;
    reg [2:0]  shift_lo2;
    reg sign2, relu2, err2;
    reg [TAG_W-1:0] tag2;

    // stage 3
    reg round_up3;
    reg [55:0] shifted3;
    reg negative3, relu3, err3;
    reg [TAG_W-1:0] tag3;

    // stage 4
    reg [55:0] magnitude_rounded4;
    reg negative4, relu4, err4;
    reg [TAG_W-1:0] tag4;

    // stage 5
    reg signed [7:0] value5;
    reg signed [31:0] scaled32_5;
    reg scaled32_error5, err5;
    reg [TAG_W-1:0] tag5;

    wire signed [26:0] multiplier27 = $signed({3'b000, in_multiplier});
    wire signed [35:0] accumulator36 = $signed({{4{in_acc[31]}}, in_acc});
    wire [55:0] absolute_product = product[62] ? (~product[55:0] + 56'd1)
                                               : product[55:0];

    // stage-2 combinational sticky right-shifter for upper shift[5:3] (32,16,8)
    reg [55:0] s2_v_c;
    reg        s2_g_c, s2_st_c;
    always @* begin
        s2_v_c  = magnitude1;
        s2_g_c  = 1'b0;
        s2_st_c = 1'b0;
        if (shift1[5]) begin
            s2_st_c = |s2_v_c[30:0];
            s2_g_c  = s2_v_c[31];
            s2_v_c  = {32'd0, s2_v_c[55:32]};
        end
        if (shift1[4]) begin
            s2_st_c = s2_st_c | s2_g_c | (|s2_v_c[14:0]);
            s2_g_c  = s2_v_c[15];
            s2_v_c  = {16'd0, s2_v_c[55:16]};
        end
        if (shift1[3]) begin
            s2_st_c = s2_st_c | s2_g_c | (|s2_v_c[6:0]);
            s2_g_c  = s2_v_c[7];
            s2_v_c  = {8'd0, s2_v_c[55:8]};
        end
    end

    // stage-3 combinational sticky right-shifter for lower shift[2:0] (4,2,1)
    reg [55:0] s3_v_c;
    reg        s3_g_c, s3_st_c;
    always @* begin
        s3_v_c  = shifted2;
        s3_g_c  = guard2;
        s3_st_c = sticky2;
        if (shift_lo2[2]) begin
            s3_st_c = s3_st_c | s3_g_c | (|s3_v_c[2:0]);
            s3_g_c  = s3_v_c[3];
            s3_v_c  = {4'd0, s3_v_c[55:4]};
        end
        if (shift_lo2[1]) begin
            s3_st_c = s3_st_c | s3_g_c | s3_v_c[0];
            s3_g_c  = s3_v_c[1];
            s3_v_c  = {2'd0, s3_v_c[55:2]};
        end
        if (shift_lo2[0]) begin
            s3_st_c = s3_st_c | s3_g_c;
            s3_g_c  = s3_v_c[0];
            s3_v_c  = {1'b0, s3_v_c[55:1]};
        end
    end
    wire round_c = s3_g_c && (s3_st_c || s3_v_c[0]);

    // stage-4/5 combinational (magnitude_rounded4 is non-negative 56-bit)
    wire [55:0] rounded_mag_c = shifted3 + {55'b0, round_up3};
    wire [31:0] mag_signed32_c = negative4 ? (~magnitude_rounded4[31:0] + 32'd1)
                                           : magnitude_rounded4[31:0];
    wire        hi25_zero_c  = (magnitude_rounded4[55:31] == 25'd0);
    wire        is_min_s32_c = negative4 && (magnitude_rounded4[55:31] == 25'd1)
                                         && (magnitude_rounded4[30:0] == 31'd0);
    wire        scaled32_fits = hi25_zero_c || is_min_s32_c;
    wire        pos_ovf8_c   = !negative4 && (magnitude_rounded4[55:7] != 49'd0);
    wire        neg_ovf8_c   = negative4 && ((magnitude_rounded4[55:8] != 48'd0)
                                          || (magnitude_rounded4[7] && (magnitude_rounded4[6:0] != 7'd0)));

    assign out_value = value5;
    assign out_error = err5;
    assign out_tag = tag5;
    assign out_scaled32 = scaled32_5;
    assign out_scaled32_error = scaled32_error5;

    always @(posedge clk) begin
        if (!rst_n) begin
            valid <= 6'b0;
        end else if (advance) begin
            valid <= {valid[4:0], in_valid};

            // stage 0
            product <= multiplier27 * accumulator36;
            shift0  <= in_shift;
            relu0   <= in_relu;
            err0    <= (in_shift > 6'd55);
            tag0    <= in_tag;

            // stage 1
            magnitude1 <= absolute_product;
            shift1     <= shift0;
            sign1      <= product[62];
            relu1      <= relu0;
            err1       <= err0;
            tag1       <= tag0;

            // stage 2
            shifted2  <= s2_v_c;
            guard2    <= s2_g_c;
            sticky2   <= s2_st_c;
            shift_lo2 <= shift1[2:0];
            sign2     <= sign1;
            relu2     <= relu1;
            err2      <= err1;
            tag2      <= tag1;

            // stage 3
            round_up3 <= round_c;
            shifted3  <= s3_v_c;
            negative3 <= sign2;
            relu3     <= relu2;
            err3      <= err2;
            tag3      <= tag2;

            // stage 4
            magnitude_rounded4 <= rounded_mag_c;
            negative4          <= negative3;
            relu4              <= relu3;
            err4               <= err3;
            tag4               <= tag3;

            // stage 5
            scaled32_error5 <= err4 || !scaled32_fits;
            if (err4 || !scaled32_fits) scaled32_5 <= 32'sd0;
            else                        scaled32_5 <= $signed(mag_signed32_c);
            if (err4)                         value5 <= 8'sd0;
            else if (relu4 && negative4)      value5 <= 8'sd0;
            else if (pos_ovf8_c)              value5 <= 8'sd127;
            else if (neg_ovf8_c)              value5 <= 8'sh80;
            else                              value5 <= $signed(mag_signed32_c[7:0]);
            err5 <= err4;
            tag5 <= tag4;
        end
    end
endmodule
