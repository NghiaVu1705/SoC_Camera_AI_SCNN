`ifdef VERILATOR
    `ifndef EITS_DOT16_BEHAV
        `define EITS_DOT16_BEHAV 1
    `endif
`endif

// P10 variant of eits_dot16: preserves exact cycle-by-cycle INT8xINT8 SIMD16 dot
// product and 5-stage registered reduction tree using DSP MULTADDALU12X12
// (PREG0/PREG1 on ce0 + OREG on ce1, cutting fabric sp_q registers/ALUs).
module eits_p10_dot16 #(
    parameter TAG_W = 32
) (
    input wire clk,
    input wire rst_n,
    input wire in_valid,
    output wire in_ready,
    input wire [127:0] in_activation,
    input wire [127:0] in_weight,
    input wire [TAG_W-1:0] in_tag,
    output wire out_valid,
    input wire out_ready,
    output wire signed [31:0] out_sum,
    output wire [TAG_W-1:0] out_tag,
    output wire pipeline_busy
);
    reg [4:0] valid;
    wire signed [16:0] sum_pair [0:7];
    (* syn_ramstyle = "registers" *) reg signed [17:0] sum_four [0:3];
    (* syn_ramstyle = "registers" *) reg signed [18:0] sum_eight [0:1];
    reg signed [19:0] sum_sixteen;
    (* syn_ramstyle = "registers" *) reg [TAG_W-1:0] tag [0:4];
    wire advance = !valid[4] || out_ready;
    assign in_ready = advance;
    assign out_valid = valid[4];
    assign pipeline_busy = |valid;
    assign out_tag = tag[4];
    assign out_sum = {{12{sum_sixteen[19]}}, sum_sixteen};

    wire ce0 = advance && in_valid;
    wire ce1 = advance && valid[0];
    wire ce2 = advance && valid[1];
    wire ce3 = advance && valid[2];
    wire ce4 = advance && valid[3];

    integer i;
    always @(posedge clk) begin
        if (!rst_n) begin
            valid <= 5'b0;
        end else if (advance) begin
            valid <= {valid[3:0], in_valid};
        end
    end

    always @(posedge clk) if (ce0) begin
        tag[0] <= in_tag;
    end

    always @(posedge clk) if (ce1) begin
        tag[1] <= tag[0];
    end

    genvar gp;
    generate
`ifdef EITS_DOT16_BEHAV
        for (gp = 0; gp < 8; gp = gp + 1) begin : g_p
            reg signed [15:0] pq0, pq1;
            reg signed [16:0] sp_q;
            always @(posedge clk) if (ce0) begin
                pq0 <= $signed(in_activation[(2*gp)*8 +: 8]) * $signed(in_weight[(2*gp)*8 +: 8]);
                pq1 <= $signed(in_activation[(2*gp+1)*8 +: 8]) * $signed(in_weight[(2*gp+1)*8 +: 8]);
            end
            always @(posedge clk) if (ce1) begin
                sp_q <= $signed({pq0[15], pq0}) + $signed({pq1[15], pq1});
            end
            assign sum_pair[gp] = sp_q;
        end
`else
        for (gp = 0; gp < 8; gp = gp + 1) begin : g_p
            wire [7:0] a0 = in_activation[(2*gp)*8 +: 8];
            wire [7:0] b0 = in_weight[(2*gp)*8 +: 8];
            wire [7:0] a1 = in_activation[(2*gp+1)*8 +: 8];
            wire [7:0] b1 = in_weight[(2*gp+1)*8 +: 8];
            wire [11:0] ma_a0, ma_b0, ma_a1, ma_b1;
`ifdef __ICARUS__
            // Force one transition from impossible pattern 12'h555 on first clk edge
            // so prim_sim Verilog-95 always @(A0/B0) latches constant-zero inputs regardless of timescale.
            reg ic_sim_edge = 1'b0;
            always @(posedge clk) ic_sim_edge <= 1'b1;
            assign ma_a0 = ic_sim_edge ? {{4{a0[7]}}, a0} : 12'h555;
            assign ma_b0 = ic_sim_edge ? {{4{b0[7]}}, b0} : 12'h555;
            assign ma_a1 = ic_sim_edge ? {{4{a1[7]}}, a1} : 12'h555;
            assign ma_b1 = ic_sim_edge ? {{4{b1[7]}}, b1} : 12'h555;
`else
            assign ma_a0 = {{4{a0[7]}}, a0};
            assign ma_b0 = {{4{b0[7]}}, b0};
            assign ma_a1 = {{4{a1[7]}}, a1};
            assign ma_b1 = {{4{b1[7]}}, b1};
`endif
            wire [47:0] dout;
            wire [47:0] unused_caso;
            MULTADDALU12X12 #(
                .A0REG_CLK("BYPASS"), .A1REG_CLK("BYPASS"),
                .B0REG_CLK("BYPASS"), .B1REG_CLK("BYPASS"),
                .ACCSEL_IREG_CLK("BYPASS"), .CASISEL_IREG_CLK("BYPASS"),
                .ADDSUB0_IREG_CLK("BYPASS"), .ADDSUB1_IREG_CLK("BYPASS"),
                .PREG0_CLK("CLK0"), .PREG0_CE("CE0"), .PREG0_RESET("RESET0"),
                .PREG1_CLK("CLK0"), .PREG1_CE("CE0"), .PREG1_RESET("RESET0"),
                .FB_PREG_EN("FALSE"),
                .ACCSEL_PREG_CLK("BYPASS"), .CASISEL_PREG_CLK("BYPASS"),
                .ADDSUB0_PREG_CLK("BYPASS"), .ADDSUB1_PREG_CLK("BYPASS"),
                .OREG_CLK("CLK0"), .OREG_CE("CE1"), .OREG_RESET("RESET0"),
                .MULT_RESET_MODE("SYNC"),
                .DYN_ADD_SUB_0("FALSE"), .ADD_SUB_0(1'b0),
                .DYN_ADD_SUB_1("FALSE"), .ADD_SUB_1(1'b0),
                .DYN_CASI_SEL("FALSE"), .CASI_SEL(1'b0),
                .DYN_ACC_SEL("FALSE"), .ACC_SEL(1'b0)
            ) u_ma (
                .DOUT(dout), .CASO(unused_caso),
                .A0(ma_a0), .B0(ma_b0),
                .A1(ma_a1), .B1(ma_b1),
                .CASI(48'd0), .ACCSEL(1'b0), .CASISEL(1'b0), .ADDSUB(2'b00),
                .CLK({1'b0, clk}), .CE({ce1, ce0}), .RESET({1'b0, 1'b0})
            );
            assign sum_pair[gp] = $signed(dout[16:0]);
        end
`endif
    endgenerate

    always @(posedge clk) if (ce2) begin
        tag[2] <= tag[1];
        for (i = 0; i < 4; i = i + 1)
            sum_four[i] <= $signed({sum_pair[2*i][16], sum_pair[2*i]})
                         + $signed({sum_pair[2*i+1][16], sum_pair[2*i+1]});
    end

    always @(posedge clk) if (ce3) begin
        tag[3] <= tag[2];
        for (i = 0; i < 2; i = i + 1)
            sum_eight[i] <= $signed({sum_four[2*i][17], sum_four[2*i]})
                          + $signed({sum_four[2*i+1][17], sum_four[2*i+1]});
    end

    always @(posedge clk) if (ce4) begin
        tag[4] <= tag[3];
        sum_sixteen <= $signed({sum_eight[0][18], sum_eight[0]})
                     + $signed({sum_eight[1][18], sum_eight[1]});
    end
endmodule
