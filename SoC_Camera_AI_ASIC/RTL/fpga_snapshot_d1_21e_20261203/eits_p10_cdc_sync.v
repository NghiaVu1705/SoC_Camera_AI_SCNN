// eits_p10_cdc_sync - two-flip-flop synchronizer for single-bit level crossings.
//
// W independent bits, each through its own 2-FF chain in the destination
// domain.  Use it only for levels that change at most once per few
// destination cycles (handshake levels, reset levels); multi-bit values must
// travel as a bundle that is stable while the controlling level is observed.
// No reset: the chain flushes within two destination clock cycles.
module eits_p10_cdc_sync #(
    parameter integer W = 1
) (
    input  wire         clk,
    input  wire [W-1:0] d,
    output wire [W-1:0] q
);
    (* async_reg = "true" *) reg [W-1:0] s1 /* synthesis syn_preserve=1 */;
    (* async_reg = "true" *) reg [W-1:0] s2 /* synthesis syn_preserve=1 */;
    initial begin
        s1 = {W{1'b0}};
        s2 = {W{1'b0}};
    end
    always @(posedge clk) begin
        s1 <= d;
        s2 <= s1;
    end
    assign q = s2;
endmodule
