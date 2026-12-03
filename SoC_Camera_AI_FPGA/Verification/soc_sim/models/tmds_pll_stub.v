`timescale 1ns/1ps
// tmds_pll_stub - mô hình thay thế của wrapper EITS_TMDS_PLL1 (PLL_ADV + PLL_INIT, ip/gowin/tmds_pll1_fpg676/eits_tmds_pll1.v):
// 50 MHz -> clkout0 = 370,83 MHz (xung nối tiếp TMDS, 5x) và clkout1 = 74,16 MHz (xung điểm ảnh). Danh sách cổng đúng như
// wrapper thật: clkin, init_clk, clkout0, clkout1, lock, reset (reset tích cực CAO, vào PLL_INIT.I_RST).
//
// Hành vi
//   * reset = 1: lock = 0 ngay (bất đồng bộ) và cả hai clock dừng (giữ ở mức thấp), như PLL đang bị giữ reset.
//   * reset thả: đồng hồ thời gian là init_clk (50 MHz, như PLL_INIT thật): sau CLK_START_CYC chu kỳ init_clk hai clock bắt đầu chạy,
//     sau LOCK_CYC chu kỳ lock lên 1. Mặc định LOCK_CYC = 1000 (20 us) để mô phỏng ngắn; kịch bản "pll_real" dùng LOCK_CYC = 789000 (15,78 ms):
//     lock của cả wrapper EITS_TMDS_PLL1 với pll_init.v sau khi thả reset, theo một mô phỏng scratch (wrapper + pll_init) mà tệp không được giữ trong repo;
//     tb_tmds_pll1.v của IP chỉ mô phỏng EITS_TMDS_PLL1_MOD (không có PLL_INIT; reset = 0 từ đầu): mô hình hãng cho lock lên sau 2.500 chu kỳ clkin (50 us; bench đo 50,19 us).
//   * chu kỳ: nửa chu kỳ nối tiếp 1348 ps (370,92 MHz) và nửa chu kỳ điểm ảnh 6742 ps (74,16 MHz): làm tròn theo độ phân giải 1 ps của
//     timescale (sai số +0,02 %, tỉ lệ 5,0015 thay vì 5), thời gian khung 16,686 ms thay vì 16,685 ms. Hai clock độc lập pha với nhau
//     (logic của dự án không có đường nào giữa miền nối tiếp và miền điểm ảnh: I_serial_clk chỉ nối vào lõi DVI TX của hãng trong
//     rtl/vid/eits_dvi_tx_wrapper_nosclk.v; ống serial_release_pipe / serial_ready_rgb_pipe chỉ còn ở rtl_variants/eits_dvi_tx_wrapper_pred.v).
// Móc kiểm thử (reg, testbench ghi qua tên phân cấp, vd dut.u_tmds_pll.lock_kill = 1):
//   lock_kill   1: lock = 0 (mất khoá) trong khi clock vẫn chạy; về 0: lock lên lại ngay (luật 2 ms của eits_lock_qual tự tính lại)
//   stop_clks   1: clkout0/clkout1 dừng ở mức thấp (PLL chết), lock không đổi
// KHÔNG phải hành vi PLL thật (chỉ số học tần số được kiểm bằng mô hình hãng trong tb_tmds_pll1 của IP).
module EITS_TMDS_PLL1 #(
    parameter integer CLK_START_CYC = 250,
    parameter integer LOCK_CYC      = 1000
) (
    input  wire clkin,
    input  wire init_clk,
    output wire clkout0,
    output wire clkout1,
    output wire lock,
    input  wire reset
);
    reg run      = 1'b0;
    reg lock_r   = 1'b0;
    reg lock_kill = 1'b0;
    reg stop_clks = 1'b0;
    integer cnt  = 0;

    always @(posedge init_clk or posedge reset) begin
        if (reset) begin
            cnt    <= 0;
            run    <= 1'b0;
            lock_r <= 1'b0;
        end else begin
            if (cnt < 1_000_000_000) cnt <= cnt + 1;
            if (cnt == CLK_START_CYC) run    <= 1'b1;
            if (cnt == LOCK_CYC)      lock_r <= 1'b1;
        end
    end
    assign lock = lock_r & ~lock_kill;

    reg c0 = 1'b0;
    reg c1 = 1'b0;
    wire go = run & ~stop_clks;
    always begin
        @(posedge go);
        while (go) begin #1.348 c0 = ~c0; end
        c0 = 1'b0;
    end
    always begin
        @(posedge go);
        while (go) begin #6.742 c1 = ~c1; end
        c1 = 1'b0;
    end
    assign clkout0 = c0;
    assign clkout1 = c1;

    wire unused_ok = &{1'b0, clkin};
endmodule
