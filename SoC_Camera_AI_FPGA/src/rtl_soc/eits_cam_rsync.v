// eits_cam_rsync - reset synchroniser: asynchronous assertion, synchronous release in the destination clock
// (the idiom of the predecessor's snn_reset_sync, 2 stages). The output is an active-low reset that may itself
// be used as an asynchronous clear by flip-flops of the destination domain, so the domain is reset even when its
// clock is not running (the camera PCLK is off until the sensor is configured).
module eits_cam_rsync (
    input  wire clk,
    input  wire arst_n,     // asynchronous, active low (asserts immediately)
    output wire srst_n      // active low, released synchronously to clk
);
    reg r1 = 1'b0;
    reg r2 = 1'b0;
    always @(posedge clk or negedge arst_n) begin
        if (!arst_n) begin
            r1 <= 1'b0;
            r2 <= 1'b0;
        end else begin
            r1 <= 1'b1;
            r2 <= r1;
        end
    end
    assign srst_n = r2;
endmodule
