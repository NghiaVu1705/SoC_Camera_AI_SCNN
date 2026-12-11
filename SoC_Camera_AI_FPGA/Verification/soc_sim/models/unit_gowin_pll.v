`timescale 1ns/1ps
// unit_gowin_pll - mô hình hành vi thay cho Gowin_PLL (PLL_ADV 50 -> 24 / 40 / 400 MHz kèm PLL_INIT, cùng tên module và cùng 10 cổng như
// gowin_pll_400M_tmp.v), chỉ để mô phỏng đơn vị biến thể MIN của vỏ DDR3 (eits_ddr3_exact_shell) và eits_ddr_seq_min.
// Ba clock đầu ra chạy với chu kỳ rẻ để mô phỏng (clkout0 41,666 ns, clkout1 25 ns, clkout2 12,5 ns: không phải tần số thật, chỉ để kiểm đường nối
// khác nhau); chúng chỉ chạy khi reset = 0. Chân lock do testbench lái bằng tên phân cấp (tb_lock); mô hình ghi lại reset / enclk để testbench kiểm.
module Gowin_PLL (
    input  wire clkin,
    input  wire init_clk,
    input  wire enclk0,
    input  wire enclk1,
    input  wire enclk2,
    output reg  clkout0,
    output reg  clkout1,
    output reg  clkout2,
    output wire lock,
    input  wire reset
);
    reg tb_lock = 1'b0;                   // testbench lái LOCK
    assign lock = tb_lock;
    initial begin clkout0 = 1'b0; clkout1 = 1'b0; clkout2 = 1'b0; end
    always begin #20.833; if (!reset) clkout0 = ~clkout0; end
    always begin #12.5;   if (!reset) clkout1 = ~clkout1; end
    always begin #6.25;   if (!reset) clkout2 = ~clkout2; end
endmodule
