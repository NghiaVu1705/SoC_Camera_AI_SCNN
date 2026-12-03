// eits_p10_clk_rst - clock generation and reset sequencing of the EyeInTheSky SoC.
//
// Clocks (reference: 50 MHz oscillator on EMCCLK/P16):
//   PLL_AE  (vendor EITS_AE350_PLL_800_50_50): CORE 800 MHz, DDR_CLK 50 MHz, AHB/APB 50 MHz
//           (the AHB and APB inputs of the AE350 are the SAME net; MUG1031 requires 1:1)
//   PLL_NEU (EITS_NEURAL_PLL): 100 / 50 / 25 / 80 / 66.67 MHz; ENGINE_MHZ (100, 50, 25, 80, 67) selects which one
//           becomes clk_neural (67 = 66.67 MHz).
//           This is the "dual strategy" switch: 100 = product target, 50 = prototype, 25 = fallback for
//           the existing stage RTL whose measured Fmax is below 50 MHz.
//   rtc_clk_32k: divided from 50 MHz by 1526 (32 765 Hz, -0.008 %), always on. Replaces the 10 MHz
//           net of the old reference design (MUG1031 wants 32.768 kHz). RTC stays disabled in firmware.
//
// Resets: pushbutton rst_n (K16, pull-up) is debounced (2 ms) and the debouncer powers up in reset,
// so every power-on gets >= 2 ms of reset. AE350 POR/HW reset = debounced reset AND 3-edge-synchronised
// PLL lock. clk_neural reset asserts asynchronously and releases synchronously (2 flip-flops).
module eits_p10_clk_rst #(
    parameter integer ENGINE_MHZ = 50
) (
    input  wire clk50,
    input  wire rst_n_pin,

    output wire ae_core_clk,
    output wire ae_ddr_clk,
    output wire ae_ahb_clk,
    output wire ae_por_rstn,

    output wire neural_clk,
    output wire neural_rst_n,

    output wire ae_lock,
    output wire neu_lock,

    output wire rtc_clk_32k,
    output wire clk50_rst_n,
    output wire por_ok          // debounced reset released (clk50 domain level); V1 main PLL reset = ~por_ok
);
    // ---------------------------------------------------------------- debounce (powers up in reset)
    reg [1:0]  pin_s   = 2'b00;
    reg [17:0] deb_cnt = 18'd0;
    reg        rst_ok  = 1'b0;
    always @(posedge clk50) begin
        pin_s <= {pin_s[0], rst_n_pin};
        if (!pin_s[1]) begin
            deb_cnt <= 18'd0;
            rst_ok  <= 1'b0;
        end else if (deb_cnt != 18'd100000) begin   // 100 000 x 20 ns = 2 ms
            deb_cnt <= deb_cnt + 18'd1;
        end else begin
            rst_ok  <= 1'b1;
        end
    end

    // ---------------------------------------------------------------- PLLs
    wire pll_ae_lock, pll_neu_lock;
    wire neu_c0, neu_c2, neu_c3, neu_c4;

    EITS_AE350_PLL_800_50_50 u_pll_ae350 (
        .clkin    (clk50),
        .init_clk (clk50),
        .enclk0   (1'b1),
        .enclk1   (1'b1),
        .enclk2   (1'b1),
        .clkout0  (ae_ddr_clk),
        .clkout1  (ae_core_clk),
        .clkout2  (ae_ahb_clk),
        .lock     (pll_ae_lock),
        .reset    (~rst_ok)
    );

    /* verilator lint_off PINCONNECTEMPTY */
    EITS_NEURAL_PLL u_pll_neural (
        .clkin    (clk50),
        .init_clk (clk50),
        .enclk0   (1'b1),
        .enclk1   (1'b1),
        .enclk2   (1'b1),
        .clkout0  (neu_c0),
        .clkout1  (),
        .clkout2  (neu_c2),
        .clkout3  (neu_c3),
        .clkout4  (neu_c4),
        .lock     (pll_neu_lock),
        .reset    (~rst_ok)
    );

    /* verilator lint_on PINCONNECTEMPTY */
    generate
        if (ENGINE_MHZ == 100)      assign neural_clk = neu_c0;
        else if (ENGINE_MHZ == 80)  assign neural_clk = neu_c3;
        else if (ENGINE_MHZ == 67)  assign neural_clk = neu_c4;   // 66.67 MHz
        else if (ENGINE_MHZ == 50)  assign neural_clk = ae_ahb_clk;
        else                        assign neural_clk = neu_c2;   // 25 MHz
    endgenerate

    // ---------------------------------------------------------------- lock qualification
    reg [2:0] ae_lock_sh  = 3'b000;
    reg [2:0] neu_lock_sh = 3'b000;
    reg       ae_por_q    = 1'b0;
    always @(posedge clk50) begin
        if (!rst_ok) begin
            ae_lock_sh  <= 3'b000;
            neu_lock_sh <= 3'b000;
            ae_por_q    <= 1'b0;
        end else begin
            ae_lock_sh  <= {ae_lock_sh[1:0],  pll_ae_lock};
            neu_lock_sh <= {neu_lock_sh[1:0], pll_neu_lock};
            ae_por_q    <= ae_lock_sh[2];
        end
    end
    assign ae_por_rstn = ae_por_q & rst_ok;
    assign ae_lock     = ae_lock_sh[2];
    assign neu_lock    = neu_lock_sh[2];

    // clk50 domain synchronous reset (release only)
    reg [1:0] c50_rs = 2'b00;
    always @(posedge clk50) c50_rs <= {c50_rs[0], rst_ok};
    assign clk50_rst_n = c50_rs[1];
    assign por_ok      = rst_ok;

    // clk_neural reset: async assert, sync release
    // D1 uses the AE PLL for the clock. Retain the neural lock qualification
    // for the public lock-loss contract and require the actual clock source.
    wire neu_rst_async_n = rst_ok & neu_lock_sh[2] &
                           ((ENGINE_MHZ != 50) || ae_lock_sh[2]);
    reg [1:0] neu_rs;
    always @(posedge neural_clk or negedge neu_rst_async_n) begin
        if (!neu_rst_async_n) neu_rs <= 2'b00;
        else                  neu_rs <= {neu_rs[0], 1'b1};
    end
    assign neural_rst_n = neu_rs[1];

    // ---------------------------------------------------------------- RTC clock 50 MHz / 1526
    reg [9:0] rtc_cnt = 10'd0;
    reg       rtc_q   = 1'b0;
    always @(posedge clk50) begin
        if (rtc_cnt == 10'd762) begin
            rtc_cnt <= 10'd0;
            rtc_q   <= ~rtc_q;
        end else begin
            rtc_cnt <= rtc_cnt + 10'd1;
        end
    end
    assign rtc_clk_32k = rtc_q;
endmodule
