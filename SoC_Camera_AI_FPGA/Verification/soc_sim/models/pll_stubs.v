`timescale 1ns/1ps
// Behavioural stand-ins for the vendor PLL wrappers (EITS_AE350_PLL_800_50_50, EITS_NEURAL_PLL) so the
// SoC top can be simulated without Gowin primitives. Same module names and ports as the wrappers; the
// lock rises 20 us after reset is released. The 800 MHz CORE clock is not generated (unused by logic).
module EITS_AE350_PLL_800_50_50 (input clkin, input init_clk, input enclk0, input enclk1, input enclk2,
                                 output reg clkout0, output reg clkout1, output reg clkout2,
                                 output reg lock, input reset);
    initial begin clkout0 = 0; clkout1 = 0; clkout2 = 0; lock = 0; end
    always #10 clkout0 = ~clkout0;     // 50 MHz (DDR_CLK)
    always #10 clkout2 = ~clkout2;     // 50 MHz (AHB/APB)
    always @(posedge reset or negedge reset)
        if (reset) lock <= 1'b0; else lock <= #20000 1'b1;
endmodule

module EITS_NEURAL_PLL (input clkin, input init_clk, input enclk0, input enclk1, input enclk2,
                        output reg clkout0, output reg clkout1, output reg clkout2,
                        output reg clkout3, output reg clkout4,
                        output reg lock, input reset);
    initial begin clkout0 = 0; clkout1 = 0; clkout2 = 0; clkout3 = 0; clkout4 = 0; lock = 0; end
    always #6.1 clkout3 = ~clkout3;    // ~82 MHz stand-in for 80 MHz
    always #7.7 clkout4 = ~clkout4;    // ~65 MHz stand-in for 66.67 MHz
    always #7 clkout0 = ~clkout0;      // ~71 MHz stand-in for 100 MHz (non-integer phase vs the 50 MHz domains on purpose)
    always #10.3 clkout1 = ~clkout1;   // ~48.5 MHz stand-in for 50 MHz
    always #20.7 clkout2 = ~clkout2;   // ~24 MHz stand-in for 25 MHz
    always @(posedge reset or negedge reset)
        if (reset) lock <= 1'b0; else lock <= #20000 1'b1;
endmodule

// vendor Gowin_PLL (main PLL, 50 -> 24 / 40 / 400 MHz) stand-in for the V1 top
module Gowin_PLL (input clkin, input init_clk, input enclk0, input enclk1, input enclk2,
                  output reg clkout0, output reg clkout1, output reg clkout2,
                  output reg lock, input reset);
    initial begin clkout0 = 0; clkout1 = 0; clkout2 = 0; lock = 0; end
    always #20.833 clkout0 = ~clkout0;     // 24 MHz
    always #12.5   clkout1 = ~clkout1;     // 40 MHz
    always @(posedge reset or negedge reset)
        if (reset) lock <= 1'b0; else lock <= #20000 1'b1;
endmodule
