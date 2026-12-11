`timescale 1ns/1ps
// unit_ddr3_core - mô hình hành vi thay cho lõi Gowin DDR3 (EITS_DDR3_HYNIX_400M, IP DDR3 6.0 native UI, cùng tên module và cùng 40 cổng như
// eits_ddr3_hynix_400m_tmp.v), chỉ để mô phỏng đơn vị biến thể MIN của vỏ DDR3. Lõi thật được mã hoá nên không mô phỏng được.
// Mô hình không có chức năng DDR3. Đầu ra quan sát của lõi (pll_stop, ddr_rst, init_calib_complete) và mọi đầu ra native UI / chân DDR3 là các thanh ghi
// do testbench lái bằng tên phân cấp (tb_*), để testbench kiểm (1) bộ tuần tự phản ứng đúng với ba tín hiệu quan sát, (2) mọi cổng của vỏ được nối đúng
// cổng của lõi (kiểm bằng đọc trực tiếp các cổng vào của lõi: u_ddr3_exact.cmd, ...). clk_out chạy 100 MHz liên tục (ddr_clk).
module EITS_DDR3_HYNIX_400M (
    input  wire         clk,
    output wire         pll_stop,
    input  wire         memory_clk,
    input  wire         pll_lock,
    input  wire         rst_n,
    output reg          clk_out,
    output wire         ddr_rst,
    output wire         init_calib_complete,
    output wire         cmd_ready,
    input  wire [2:0]   cmd,
    input  wire         cmd_en,
    input  wire [28:0]  addr,
    output wire         wr_data_rdy,
    input  wire [255:0] wr_data,
    input  wire         wr_data_en,
    input  wire         wr_data_end,
    input  wire [31:0]  wr_data_mask,
    output wire [255:0] rd_data,
    output wire         rd_data_valid,
    output wire         rd_data_end,
    input  wire         sr_req,
    input  wire         ref_req,
    output wire         sr_ack,
    output wire         ref_ack,
    input  wire         burst,
    output wire [14:0]  O_ddr_addr,
    output wire [2:0]   O_ddr_ba,
    output wire         O_ddr_cs_n,
    output wire         O_ddr_ras_n,
    output wire         O_ddr_cas_n,
    output wire         O_ddr_we_n,
    output wire         O_ddr_clk,
    output wire         O_ddr_clk_n,
    output wire         O_ddr_cke,
    output wire         O_ddr_odt,
    output wire         O_ddr_reset_n,
    output wire [3:0]   O_ddr_dqm,
    inout  wire [31:0]  IO_ddr_dq,
    inout  wire [3:0]   IO_ddr_dqs,
    inout  wire [3:0]   IO_ddr_dqs_n
);
    // ---- các tín hiệu quan sát do testbench lái (mức cấp nguồn: pll_stop = 1 như lõi thật khi PLL chạy bình thường, ddr_rst = 0, calib = 0)
    reg tb_pll_stop = 1'b1;
    reg tb_ddr_rst  = 1'b0;
    reg tb_calib    = 1'b0;
    assign pll_stop            = tb_pll_stop;
    assign ddr_rst             = tb_ddr_rst;
    assign init_calib_complete = tb_calib;

    initial clk_out = 1'b0;
    always #5 clk_out = ~clk_out;                     // 100 MHz

    // ---- các đầu ra native UI / chân DDR3 do testbench lái (để kiểm đường nối thẳng)
    reg         tb_cmd_ready = 1'b0, tb_wr_data_rdy = 1'b0, tb_rd_data_valid = 1'b0, tb_rd_data_end = 1'b0, tb_sr_ack = 1'b0, tb_ref_ack = 1'b0;
    reg [255:0] tb_rd_data = 256'd0;
    reg [14:0]  tb_addr = 15'd0;
    reg [2:0]   tb_ba = 3'd0;
    reg         tb_cs_n = 1'b1, tb_ras_n = 1'b1, tb_cas_n = 1'b1, tb_we_n = 1'b1, tb_ck = 1'b0, tb_ck_n = 1'b1, tb_cke = 1'b0, tb_odt = 1'b0, tb_rst_n = 1'b0;
    reg [3:0]   tb_dqm = 4'd0;
    reg [31:0]  tb_dq = 32'd0;
    reg         tb_dq_oe = 1'b0;
    reg [3:0]   tb_dqs = 4'd0, tb_dqs_n = 4'd0;
    reg         tb_dqs_oe = 1'b0;
    assign cmd_ready     = tb_cmd_ready;
    assign wr_data_rdy   = tb_wr_data_rdy;
    assign rd_data       = tb_rd_data;
    assign rd_data_valid = tb_rd_data_valid;
    assign rd_data_end   = tb_rd_data_end;
    assign sr_ack        = tb_sr_ack;
    assign ref_ack       = tb_ref_ack;
    assign O_ddr_addr    = tb_addr;
    assign O_ddr_ba      = tb_ba;
    assign O_ddr_cs_n    = tb_cs_n;
    assign O_ddr_ras_n   = tb_ras_n;
    assign O_ddr_cas_n   = tb_cas_n;
    assign O_ddr_we_n    = tb_we_n;
    assign O_ddr_clk     = tb_ck;
    assign O_ddr_clk_n   = tb_ck_n;
    assign O_ddr_cke     = tb_cke;
    assign O_ddr_odt     = tb_odt;
    assign O_ddr_reset_n = tb_rst_n;
    assign O_ddr_dqm     = tb_dqm;
    assign IO_ddr_dq     = tb_dq_oe  ? tb_dq   : 32'bz;
    assign IO_ddr_dqs    = tb_dqs_oe ? tb_dqs  : 4'bz;
    assign IO_ddr_dqs_n  = tb_dqs_oe ? tb_dqs_n : 4'bz;
endmodule
