// eits_vid_sync1 - two-flip-flop synchroniser of a single-bit level (EyeInTheSky V2 VID block, ARCH_fast 7.1).
// Use it for single-bit flags and levels crossing into a clock domain (lock levels, "alive", sticky flags,
// state bits); NEVER for buses (use eits_vid_snap) and not for pulses shorter than two destination clocks.
//
// Ports
//   clk   in   destination clock (the domain of q)
//   d     in   source level, asynchronous to clk (from a flip-flop of another domain, or from a PLL lock pin)
//   q     out  d seen in the clk domain, delayed by two clk edges
// Parameter
//   INIT_VAL  power-up value of both flip-flops (default 0); there is no reset: the chain is flushed by clk
//             within two edges, like eits_cam_sync2.
//
// Clock domain: clk only. Latency: q follows d after two clk edges (one edge more or less depending on the phase
// between the two domains: the first flip-flop may resolve either way, which is the point of the second one).
// SDC / constraint hooks: the first stage register is sync_s1 (D from another clock domain: false path / async group).
module eits_vid_sync1 #(
    parameter INIT_VAL = 1'b0
) (
    input  wire clk,
    input  wire d,
    output wire q
);
    /* verilator lint_off PROCASSINIT */
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg sync_s1 = INIT_VAL;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg sync_s2 = INIT_VAL;
    /* verilator lint_on PROCASSINIT */

    always @(posedge clk) begin
        sync_s1 <= d;
        sync_s2 <= sync_s1;
    end

    assign q = sync_s2;
endmodule
