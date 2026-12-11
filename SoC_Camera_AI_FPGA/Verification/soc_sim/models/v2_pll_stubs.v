`timescale 1ns/1ps
// v2_pll_stubs - mô hình thay thế của ba PLL mà top V2 (eits_soc_top_v2) dùng, thay thế HOÀN TOÀN sim/models/pll_stubs.v (không biên dịch
// chung hai tệp: cả hai định nghĩa Gowin_PLL). Danh sách cổng đúng như các wrapper thật:
//   EITS_AE350_PLL_800_50_50  (clkin, init_clk, enclk0..2, clkout0..2, lock, reset)   ip/gowin/ae350_pll_800_50_50_fpg676
//   EITS_NEURAL_PLL           (clkin, init_clk, enclk0..2, clkout0..4, lock, reset)   eits_neural_pll.v (module do dự án viết)
//   Gowin_PLL                 (clkin, init_clk, enclk0..2, clkout0..2, lock, reset)   ip/gowin/main_pll_24_40_400_fpg676 (PLL chính trong vỏ DDR3)
//
// Khác với pll_stubs.v của V0/V1: (1) các clock chỉ chạy SAU khi reset thả và đến CLK_START_CYC chu kỳ init_clk (PLL bị reset thì không có
// xung, nên mô phỏng không tốn CPU cho 2 ms đầu và mạch reset bất đồng bộ được thử khi không có clock); (2) clock AHB/DDR_H của AE350 lệch pha
// PHASE_NS so với dao động 50 MHz của testbench (trên bo hai clock cùng nguồn nhưng lệch pha, nên các giao cắt miền clk <-> exts_hclk thấy cạnh
// KHÔNG trùng nhau); (3) Gowin_PLL có clkout2 = 400 MHz (memory_clk) bị cổng bởi enclk2 (pll_stop của lõi DDR3 không đảo) và có lock theo đồng
// hồ init_clk; (4) móc kiểm thử.
//
// Tần số (độ phân giải 1 ps của timescale làm tròn nửa chu kỳ):
//   AE350: clkout0 (DDR_CLK) và clkout2 (AHB/APB) 50,000 MHz; clkout1 (CORE 800 MHz) KHÔNG phát (logic không dùng) - giữ 0
//   NEURAL: clkout0 ~71,4 MHz (đại diện cho 100), clkout1 ~48,5 (50), clkout2 ~24,15 (25), clkout3 ~82 (80), clkout4 ~64,9 (66,67):
//           giống pll_stubs.v, tần số KHÔNG nguyên so với miền 50 MHz có chủ ý
//   Gowin_PLL: clkout0 24,00 MHz (XCLK camera), clkout1 40 MHz (không dùng ở V2), clkout2 400 MHz (memory_clk, cổng bởi enclk2)
// Thời gian khoá: lock lên LOCK_CYC chu kỳ init_clk sau khi reset thả (mặc định 1000 = 20 us; luồng PLL_INIT thật ~13-16 ms (ước tính, chưa đo trên board) nên kịch bản "pll_real"
// đặt LOCK_CYC = 650000 = 13 ms cho PLL chính và 789000 = 15,78 ms cho PLL TMDS), lock về 0 ngay (bất đồng bộ) khi reset lên.
// Móc kiểm thử (reg, ghi qua tên phân cấp): lock_kill (mọi PLL: 1 = lock giả về 0), clk_en (NEURAL, AE350: 0 = dừng mọi clock ra; dùng để đóng băng
//   engine V2B khi chỉ còn cần đường video và để tiết kiệm CPU), ddr_clk_en / ahb_clk_en (AE350: dừng riêng clock DDR_H hoặc clock AHB/APB).
// KHÔNG phải hành vi PLL thật.

module EITS_AE350_PLL_800_50_50 #(
    parameter integer CLK_START_CYC = 20,
    parameter integer LOCK_CYC      = 1000,
    parameter real    PHASE_NS      = 3.7
) (
    input  wire clkin,
    input  wire init_clk,
    input  wire enclk0,
    input  wire enclk1,
    input  wire enclk2,
    output wire clkout0,
    output wire clkout1,
    output wire clkout2,
    output wire lock,
    input  wire reset
);
    reg run = 1'b0, lock_r = 1'b0, clk_en = 1'b1, lock_kill = 1'b0, ddr_clk_en = 1'b1, ahb_clk_en = 1'b1;
    integer cnt = 0;
    always @(posedge init_clk or posedge reset) begin
        if (reset) begin cnt <= 0; run <= 1'b0; lock_r <= 1'b0; end
        else begin
            if (cnt < 1_000_000_000) cnt <= cnt + 1;
            if (cnt == CLK_START_CYC) run    <= 1'b1;
            if (cnt == LOCK_CYC)      lock_r <= 1'b1;
        end
    end
    assign lock = lock_r & ~lock_kill;
    wire go0 = run & clk_en & ddr_clk_en;      // DDR_CLK (clkout0 -> ddr_hclk của AE350)
    wire go2 = run & clk_en & ahb_clk_en;      // AHB/APB (clkout2 -> exts_hclk)
    reg c0 = 1'b0, c2 = 1'b0;
    always begin @(posedge go0); #(PHASE_NS); while (go0) begin #10 c0 = ~c0; end c0 = 1'b0; end
    always begin @(posedge go2); #(PHASE_NS); while (go2) begin #10 c2 = ~c2; end c2 = 1'b0; end
    assign clkout0 = c0 & enclk0;
    assign clkout1 = 1'b0;
    assign clkout2 = c2 & enclk2;
    wire unused_ok = &{1'b0, clkin, enclk1};
endmodule

module EITS_NEURAL_PLL #(
    parameter integer CLK_START_CYC = 20,
    parameter integer LOCK_CYC      = 1000
) (
    input  wire clkin,
    input  wire init_clk,
    input  wire enclk0,
    input  wire enclk1,
    input  wire enclk2,
    output wire clkout0,
    output wire clkout1,
    output wire clkout2,
    output wire clkout3,
    output wire clkout4,
    output wire lock,
    input  wire reset
);
    reg run = 1'b0, lock_r = 1'b0, clk_en = 1'b1, lock_kill = 1'b0;
    integer cnt = 0;
    always @(posedge init_clk or posedge reset) begin
        if (reset) begin cnt <= 0; run <= 1'b0; lock_r <= 1'b0; end
        else begin
            if (cnt < 1_000_000_000) cnt <= cnt + 1;
            if (cnt == CLK_START_CYC) run    <= 1'b1;
            if (cnt == LOCK_CYC)      lock_r <= 1'b1;
        end
    end
    assign lock = lock_r & ~lock_kill;
    wire go = run & clk_en;
    reg c0 = 1'b0, c1 = 1'b0, c2 = 1'b0, c3 = 1'b0, c4 = 1'b0;
    always begin @(posedge go); while (go) begin #7    c0 = ~c0; end c0 = 1'b0; end   // ~71,4 MHz (100)
    always begin @(posedge go); while (go) begin #10.3 c1 = ~c1; end c1 = 1'b0; end   // ~48,5 MHz (50)
    always begin @(posedge go); while (go) begin #20.7 c2 = ~c2; end c2 = 1'b0; end   // ~24,15 MHz (25)
    always begin @(posedge go); while (go) begin #6.1  c3 = ~c3; end c3 = 1'b0; end   // ~82 MHz (80)
    always begin @(posedge go); while (go) begin #7.7  c4 = ~c4; end c4 = 1'b0; end   // ~64,9 MHz (66,67)
    assign clkout0 = c0 & enclk0;
    assign clkout1 = c1 & enclk1;
    assign clkout2 = c2 & enclk2;
    assign clkout3 = c3;
    assign clkout4 = c4;
    wire unused_ok = &{1'b0, clkin};
endmodule

// PLL chính trong vỏ DDR3 (eits_ddr3_exact_shell: u_main_pll). enclk0/1 cổng clkout0/1; enclk2 cổng clkout2 (memory_clk) không có glitch.
module Gowin_PLL #(
    parameter integer CLK_START_CYC = 20,
    parameter integer LOCK_CYC      = 1000
) (
    input  wire clkin,
    input  wire init_clk,
    input  wire enclk0,
    input  wire enclk1,
    input  wire enclk2,
    output wire clkout0,
    output wire clkout1,
    output wire clkout2,
    output wire lock,
    input  wire reset
);
    reg run = 1'b0, lock_r = 1'b0, lock_kill = 1'b0;
    integer cnt = 0;
    always @(posedge init_clk or posedge reset) begin
        if (reset) begin cnt <= 0; run <= 1'b0; lock_r <= 1'b0; end
        else begin
            if (cnt < 1_000_000_000) cnt <= cnt + 1;
            if (cnt == CLK_START_CYC) run    <= 1'b1;
            if (cnt == LOCK_CYC)      lock_r <= 1'b1;
        end
    end
    assign lock = lock_r & ~lock_kill;

    reg c0 = 1'b0, c1 = 1'b0, c2 = 1'b0;
    always begin @(posedge run); while (run) begin #20.833 c0 = ~c0; end c0 = 1'b0; end   // 24 MHz
    always begin @(posedge run); while (run) begin #12.5   c1 = ~c1; end c1 = 1'b0; end   // 40 MHz
    always begin @(posedge run); while (run) begin #1.25   c2 = ~c2; end c2 = 1'b0; end   // 400 MHz
    // cổng clkout2 bằng chốt trong suốt khi c2 thấp (không tạo xung cụt khi enclk2 đổi)
    reg en2_l = 1'b0;
    always @(c2 or enclk2 or run) if (!c2) en2_l = enclk2 & run;
    assign clkout0 = c0 & enclk0;
    assign clkout1 = c1 & enclk1;
    assign clkout2 = c2 & en2_l;
    wire unused_ok = &{1'b0, clkin};
endmodule
