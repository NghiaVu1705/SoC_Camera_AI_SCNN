// Self-test DUT of the runner: y = a + 1, registered.
module st_dut (
    input  wire       clk,
    input  wire [7:0] a,
    output reg  [7:0] y
);
    always @(posedge clk) y <= a + 8'd1;
endmodule
