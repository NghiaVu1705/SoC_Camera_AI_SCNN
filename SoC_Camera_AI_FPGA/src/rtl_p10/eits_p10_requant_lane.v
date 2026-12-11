// eits_p10_requant_lane - P10 Stage-2 area/timing variant of eits_requant_lane.
// Preserves exact ports, 5-clock pipeline latency, and bit-exact RNE + S32/S8 clamp.
// Replaces triple 56-bit barrel operations and 56/64-bit comparators with one
// sticky-bit right-shifter in stage 2 and 32-bit/zero-compare clamping in stage 4.
module eits_p10_requant_lane #(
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
    (* syn_preserve = 1 *) reg [4:0] valid;
    wire advance = !valid[4] || out_ready;
    assign in_ready  = advance;
    assign out_valid = valid[4];

    /* verilator lint_off UNUSEDSIGNAL */
    reg signed [62:0] product;
    /* verilator lint_on UNUSEDSIGNAL */
    reg [55:0] prod1_q;
    reg [32:0] quotient;
    reg        quot_hi_nz;
    reg        quot_sign;
    reg        round_up;
    reg [31:0] rounded_q;
    reg        rounded_hi32_nz;
    reg        rounded_neg;
    reg signed [7:0]  value;
    reg signed [31:0] scaled32;
    reg               scaled32_error;
    reg [5:0] shift0, shift1;
    reg [3:0] relu;
    reg [4:0] error;
    (* syn_ramstyle = "registers" *) reg [TAG_W-1:0] tag [0:4];

    // Feed signed in_acc directly into MULT27X36 (no input abs cone before DSP),
    // keeping select_conv_acc0_q mux outside the DSP from being duplicated into acc_abs_w LUTs.
    wire signed [26:0] multiplier27  = $signed({3'b000, in_multiplier});
    wire signed [35:0] accumulator36 = $signed({{4{in_acc[31]}}, in_acc});

    function neq3;
        input [2:0] v;
        input       s;
        begin
            neq3 = s ? !(&v) : (|v);
        end
    endfunction
    function neq2;
        input [1:0] v;
        input       s;
        begin
            neq2 = s ? !(&v) : (|v);
        end
    endfunction

    // Stage 2: signed arithmetic sticky-bit right-shifter (32,16,8,4,2,1) directly on
    // two's-complement prod1_q[55:0] (|product| < 2^55 so prod1_q[55] == sign).
    wire sign1_w = prod1_q[55];
    reg [55:0] s5_v_c;
    reg [47:0] s4_v_c;
    reg [39:0] s3_v_c;
    reg [35:0] s2_v_c;
    reg [33:0] s1_v_c;
    reg [32:0] sh_v_c;
    reg        sh_g_c, sh_st_c, sh_hi_c;
    reg        s4_hi_c, s3_hi_c, s2_hi_c, s1_hi_c;
    always @* begin
        sh_g_c  = 1'b0;
        sh_st_c = 1'b0;
        if (shift1[5]) begin
            sh_st_c = |prod1_q[30:0];
            sh_g_c  = prod1_q[31];
            s5_v_c  = {{32{sign1_w}}, prod1_q[55:32]};
        end else begin
            s5_v_c  = prod1_q;
        end

        if (shift1[4]) begin
            sh_st_c = sh_st_c | sh_g_c | (|s5_v_c[14:0]);
            sh_g_c  = s5_v_c[15];
            s4_v_c  = {{8{sign1_w}}, s5_v_c[55:16]};
            s4_hi_c = 1'b0;
        end else begin
            s4_v_c  = s5_v_c[47:0];
            s4_hi_c = neq3(s5_v_c[55:53], sign1_w) | neq3(s5_v_c[52:50], sign1_w) | neq2(s5_v_c[49:48], sign1_w);
        end

        if (shift1[3]) begin
            sh_st_c = sh_st_c | sh_g_c | (|s4_v_c[6:0]);
            sh_g_c  = s4_v_c[7];
            s3_v_c  = s4_v_c[47:8];
            s3_hi_c = s4_hi_c;
        end else begin
            s3_v_c  = s4_v_c[39:0];
            s3_hi_c = s4_hi_c | neq3(s4_v_c[47:45], sign1_w) | neq3(s4_v_c[44:42], sign1_w) | neq2(s4_v_c[41:40], sign1_w);
        end

        if (shift1[2]) begin
            sh_st_c = sh_st_c | sh_g_c | (|s3_v_c[2:0]);
            sh_g_c  = s3_v_c[3];
            s2_v_c  = s3_v_c[39:4];
            s2_hi_c = s3_hi_c;
        end else begin
            s2_v_c  = s3_v_c[35:0];
            s2_hi_c = s3_hi_c | neq3(s3_v_c[39:37], sign1_w) | (s3_v_c[36] ^ sign1_w);
        end

        if (shift1[1]) begin
            sh_st_c = sh_st_c | sh_g_c | s2_v_c[0];
            sh_g_c  = s2_v_c[1];
            s1_v_c  = s2_v_c[35:2];
            s1_hi_c = s2_hi_c;
        end else begin
            s1_v_c  = s2_v_c[33:0];
            s1_hi_c = s2_hi_c | neq2(s2_v_c[35:34], sign1_w);
        end

        if (shift1[0]) begin
            sh_st_c = sh_st_c | sh_g_c;
            sh_g_c  = s1_v_c[0];
            sh_v_c  = s1_v_c[33:1];
            sh_hi_c = s1_hi_c;
        end else begin
            sh_v_c  = s1_v_c[32:0];
            sh_hi_c = s1_hi_c | (s1_v_c[33] ^ sign1_w);
        end
    end
    // Two's-complement RNE directly on floor(X / 2^s) == {sign1_w, sh_v_c}:
    // round toward +inf when f > 0.5 or (f == 0.5 and LSB is odd), for all signs.
    wire round_condition = sh_g_c && (sh_st_c || sh_v_c[0]);

    // Stage 3 & Stage 4 range checks directly on two's-complement rounded_q[31:0]
    wire [33:0] rounded_s34 = {quot_sign, quotient} + {33'd0, round_up};
    wire        rounded_neg_c = quot_sign && (quot_hi_nz || !((&quotient) && round_up));
    wire        rounded_hi32_nz_c = quot_hi_nz || (rounded_s34[33:32] != {2{rounded_s34[31]}});
    wire        scaled32_fits = !rounded_hi32_nz;
    wire [7:0]  ovf8_g_c;
    genvar      og;
    generate
        for (og = 0; og < 8; og = og + 1) begin : g_ovf8
            assign ovf8_g_c[og] = neq3(rounded_q[7 + og*3 +: 3], rounded_neg);
        end
    endgenerate
    wire        ovf8_c = rounded_hi32_nz || (rounded_q[31] ^ rounded_neg) || (|ovf8_g_c);

    assign out_value          = value;
    assign out_error          = error[4];
    assign out_tag            = tag[4];
    assign out_scaled32       = scaled32;
    assign out_scaled32_error = scaled32_error;

    // Preserve per-lane valid[4:0] and group pipeline enables into 3 CE nets/lane
    // to cut control-set fragmentation without merging enables across 12 lanes onto LW.
    (* syn_keep = 1 *) wire adv_s01_k = advance;
    (* syn_keep = 1 *) wire adv_s23_k = advance && (valid[1] || valid[2]);
    (* syn_keep = 1 *) wire adv_s4_k  = advance && (valid[3] || valid[4]);

    always @(posedge clk) begin
        if (!rst_n) begin
            valid <= 5'b0;
        end else if (advance) begin
            valid <= {valid[3:0], in_valid};
        end
    end

    always @(posedge clk) if (adv_s01_k) begin
        // Stage 0
        product <= multiplier27 * accumulator36;
        shift0  <= in_shift;
        relu[0] <= in_relu;
        error[0]<= (in_shift[5:3] == 3'b111);
        tag[0]  <= in_tag;
    end

    always @(posedge clk) if (adv_s01_k) begin
        // Stage 1
        prod1_q <= product[55:0];
        shift1  <= shift0;
        relu[1] <= relu[0];
        error[1]<= error[0];
        tag[1]  <= tag[0];
    end

    always @(posedge clk) if (adv_s23_k) begin
        // Stage 2
        quotient   <= sh_v_c;
        quot_hi_nz <= sh_hi_c;
        quot_sign  <= sign1_w;
        round_up   <= round_condition;
        relu[2]    <= relu[1];
        error[2]   <= error[1];
        tag[2]     <= tag[1];
    end

    always @(posedge clk) if (adv_s23_k) begin
        // Stage 3
        rounded_q       <= rounded_s34[31:0];
        rounded_hi32_nz <= rounded_hi32_nz_c;
        rounded_neg     <= rounded_neg_c;
        relu[3]         <= relu[2];
        error[3]        <= error[2];
        tag[3]          <= tag[2];
    end

    always @(posedge clk) if (adv_s4_k) begin
        scaled32[23:0] <= (error[3] || !scaled32_fits) ? 24'sd0 : $signed(rounded_q[23:0]);
    end

    always @(posedge clk) if (adv_s4_k) begin
        tag[4]   <= tag[3];
        error[4] <= error[3];

        // Stage 4
        scaled32_error <= error[3] || !scaled32_fits;
        if (error[3] || !scaled32_fits) scaled32[31:24] <= 8'sd0;
        else                            scaled32[31:24] <= $signed(rounded_q[31:24]);

        if (error[3])                    value <= 8'sd0;
        else if (relu[3] && rounded_neg) value <= 8'sd0;
        else if (ovf8_c)                 value <= rounded_neg ? 8'sh80 : 8'sd127;
        else                             value <= $signed(rounded_q[7:0]);
    end
endmodule
