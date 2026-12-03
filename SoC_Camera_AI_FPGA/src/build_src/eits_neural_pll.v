// EITS_NEURAL_PLL - PLL_INIT wrapper around EITS_NEURAL_PLL_MOD (pattern of the vendor-generated wrapper).
module EITS_NEURAL_PLL(
    clkin,
    init_clk,
    enclk0,
    enclk1,
    enclk2,
    clkout0,
    clkout1,
    clkout2,
    clkout3,
    clkout4,
    lock,
    reset
);


input clkin;
input init_clk;
input enclk0;
input enclk1;
input enclk2;
output clkout0;
output clkout1;
output clkout2;
output clkout3;
output clkout4;
output lock;
input reset;
wire [5:0] icpsel;
wire [2:0] lpfres;
wire pll_lock;
wire pll_rst;


    EITS_NEURAL_PLL_MOD u_pll(
        .enclk0(enclk0),
        .enclk1(enclk1),
        .enclk2(enclk2),
        .clkout1(clkout1),
        .clkout2(clkout2),
        .clkout3(clkout3),
        .clkout4(clkout4),
        .clkout0(clkout0),
        .lock(pll_lock),
        .clkin(clkin),
        .reset(pll_rst),
        .icpsel(icpsel),
        .lpfres(lpfres),
        .lpfcap(2'b00)
    );


    PLL_INIT u_pll_init(
        .CLKIN(init_clk),
        .I_RST(reset),
        .O_RST(pll_rst),
        .PLLLOCK(pll_lock),
        .O_LOCK(lock),
        .ICPSEL(icpsel),
        .LPFRES(lpfres)
    );
    defparam u_pll_init.CLK_PERIOD = 20;
    defparam u_pll_init.MULTI_FAC = 16;


endmodule
