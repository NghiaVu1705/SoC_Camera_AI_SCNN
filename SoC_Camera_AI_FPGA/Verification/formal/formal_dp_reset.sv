// Formal SVA wrapper for eits_p10_dp_reset (black-box I/O + ghost counter, Yosys + yosys-smtbmc -s z3).
module formal_dp_reset (
    input wire clk,
    input wire rst_n,
    input wire soft_reset
);
    localparam integer STRETCH = 8;

    wire dp_rst_n, dp_rst, dp_rst_busy;
    eits_p10_dp_reset #(.STRETCH(STRETCH)) dut (
        .clk(clk), .rst_n(rst_n), .soft_reset(soft_reset),
        .dp_rst_n(dp_rst_n), .dp_rst(dp_rst), .dp_rst_busy(dp_rst_busy)
    );

    reg f_past_valid = 1'b0;
    reg [3:0] g_cnt = 4'd8;
    reg       g_n   = 1'b0;

    wire [3:0] g_cnt_nx = soft_reset ? 4'd8 : ((g_cnt != 4'd0) ? (g_cnt - 4'd1) : 4'd0);
    wire       g_rel_nx = (g_cnt_nx == 4'd0);

    always @(posedge clk) begin
        f_past_valid <= 1'b1;
        if (!rst_n) begin
            g_cnt <= 4'd8;
            g_n   <= 1'b0;
        end else begin
            g_cnt <= g_cnt_nx;
            g_n   <= g_rel_nx;
        end
    end

    always @(*) begin
        if (!f_past_valid) assume (!rst_n);
        assert (g_cnt <= 4'd8);
        assert (g_n == (g_cnt == 4'd0));
        if (f_past_valid) begin
            assert (dp_rst_n == g_n);
            assert (dp_rst == ~dp_rst_n);
            assert (dp_rst_busy == (dp_rst | soft_reset));
        end
    end

    always @(posedge clk) begin
        if (f_past_valid && $past(!rst_n || soft_reset)) begin
            assert (!dp_rst_n && dp_rst);
        end
    end
endmodule
