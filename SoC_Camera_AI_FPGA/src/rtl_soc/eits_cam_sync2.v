// eits_cam_sync2 - two-flip-flop level synchroniser (single bit) of the camera front-end.
// No reset on the data path: the chain is flushed by the destination clock within two edges and the
// flip-flops power up at INIT_VAL. Use it only for single-bit levels / toggles, never for buses.
module eits_cam_sync2 #(
    parameter INIT_VAL = 1'b0
) (
    input  wire clk,
    input  wire d,
    output wire q
);
    reg s1 = INIT_VAL;
    reg s2 = INIT_VAL;
    always @(posedge clk) begin
        s1 <= d;
        s2 <= s1;
    end
    assign q = s2;
endmodule
