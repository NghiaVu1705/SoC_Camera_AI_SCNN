// eits_p10_rst_rep - registered dma_clk reset replica tree of the P10 SoC glue (contract S2.3, rules R-RST-1..3, D-15).
//
// The root of the dma_clk reset is vfb_rst_a[1] of the top (2-FF async-assert / sync-release of raw = ddr_resetn &
// fresh_calib).  vfb_rst_q (fan-out 406 in V2B) already hangs on it and was the worst clk_x1 path of the V2B run, so NO
// new load may hang on the root except the flops of this module (R-RST-3).  Every consumer of the P10 glue takes one of
// the replicas below instead:
//
//   rst_n_rep[k] = flop, asynchronous clear from arst_n, D = 1, clocked by clk   (same recipe as vfb_rst_q)
//
//   * assertion is asynchronous: arst_n = 0 clears every replica at once, no clock needed (DDR3 restart, dma_clk stopped);
//   * release is synchronous: a replica rises on the first clk edge after arst_n rose, i.e. on the same edge as vfb_rst_q
//     (3rd dma_clk after raw), so a consumer never leaves reset before the VFB side and every Gray-pointer FIFO half in
//     the dma domain restarts as ONE event with the neural half (R-RST-1);
//   * the replicas carry control-state reset loads only (no datapath / FIFO data registers); each drives at most
//     MAX_LOADS = 300 flip-flop reset pins (budget for the consumers, checked by tools/rst_fanout_lint.py).
//
// Replica list (index = bit of rst_n_rep; the default N_REP = 6 is the minimum of the contract):
//   0, 1, 2  hub group       (eits_p10_ddr_hub reset: contract S2.3 lists three replicas; the hub exposes ONE rst_n
//                             port (S3.3), so the top connects replica 0 to it and may keep 1 and 2 as spares, see the
//                             hub header for the measured load of that net)
//   3        eits_p10_eng_xing dma half (drst_n)
//   4        camera ring-DMA + camera FIFO read half (drst_n)
//   5        spare
//   6..      further spares (N_REP may be raised; all replicas are identical)
//
// Synthesis: the N_REP flops are identical (same D, clock and clear), so every one carries syn_keep and syn_preserve to stop
// the tools from merging them into one net (checked in the GowinSynthesis OOC netlist: N_REP flip-flops remain).
module eits_p10_rst_rep #(
    parameter integer N_REP = 6            // number of replicas, >= 6 (contract S2.3)
) (
    input  wire              clk,          // dma_clk
    input  wire              arst_n,       // root reset (vfb_rst_a[1]), asynchronous assertion
    output wire [N_REP-1:0]  rst_n_rep     // registered replicas, async assert / sync release
);
    /* verilator lint_off UNUSEDPARAM */
    localparam integer MAX_LOADS = 300;    // reset-pin budget per replica (annotation for the fan-out lint)
    /* verilator lint_on UNUSEDPARAM */

    // The repeated asynchronous-clear flop is the canonical reset-synchroniser topology: Verilator's SYNCASYNCNET
    // heuristic flags the replicas as "async net used as sync data" at their consumers.
    /* verilator lint_off SYNCASYNCNET */
    genvar k;
    generate
        for (k = 0; k < N_REP; k = k + 1) begin : g_rep
            (* syn_keep = 1, syn_preserve = 1 *) reg rep_q;     // fan-out <= MAX_LOADS reset pins
            always @(posedge clk or negedge arst_n) begin
                if (!arst_n) rep_q <= 1'b0;
                else         rep_q <= 1'b1;
            end
            assign rst_n_rep[k] = rep_q;
        end
    endgenerate
    /* verilator lint_on SYNCASYNCNET */
endmodule
