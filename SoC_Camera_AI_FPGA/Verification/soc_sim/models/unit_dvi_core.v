`timescale 1ns/1ps
// unit_dvi_core - mô hình hành vi thay cho lõi mã hoá EITS_DVI_TX_720P60 của Gowin (DVI TX 3.0, cùng tên module và cùng 13 cổng như
// eits_dvi_tx_720p60_tmp.v), chỉ để mô phỏng đơn vị eits_dvi_tx_wrapper và eits_vid_csr. Lõi thật được mã hoá nên không mô phỏng được.
// Mô hình không mã hoá TMDS: các đầu ra là hàm đăng ký của đầu vào, đủ để testbench kiểm đường nối thẳng của wrapper; các đầu vào
// (I_rst_n, I_rgb_*) được testbench đọc trực tiếp bằng tên phân cấp (u_exact_dvi_tx.I_rst_n, ...).
// Lõi có reset bất đồng bộ tích cực thấp I_rst_n: khi I_rst_n = 0 các đầu ra bằng 0.
module EITS_DVI_TX_720P60 (
    input  wire       I_rst_n,
    input  wire       I_serial_clk,
    input  wire       I_rgb_clk,
    input  wire       I_rgb_vs,
    input  wire       I_rgb_hs,
    input  wire       I_rgb_de,
    input  wire [7:0] I_rgb_r,
    input  wire [7:0] I_rgb_g,
    input  wire [7:0] I_rgb_b,
    output wire       O_tmds_clk_p,
    output wire       O_tmds_clk_n,
    output wire [2:0] O_tmds_data_p,
    output wire [2:0] O_tmds_data_n
);
    reg [2:0] d_r = 3'd0;
    reg       c_r = 1'b0;
    always @(posedge I_rgb_clk or negedge I_rst_n) begin
        if (!I_rst_n) begin d_r <= 3'd0; c_r <= 1'b0; end
        else begin
            d_r <= {I_rgb_vs ^ I_rgb_r[0], I_rgb_hs ^ I_rgb_g[0], I_rgb_de ^ I_rgb_b[0]};
            c_r <= ~c_r;
        end
    end
    assign O_tmds_clk_p  = c_r;
    assign O_tmds_clk_n  = ~c_r;
    assign O_tmds_data_p = d_r;
    assign O_tmds_data_n = ~d_r;
endmodule
