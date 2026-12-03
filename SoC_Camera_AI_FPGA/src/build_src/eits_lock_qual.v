// eits_lock_qual - qualifier of a raw PLL LOCK level (EyeInTheSky V2 video/HDMI chain, ARCH_fast 5.1).
//
// A PLL LOCK output may glitch while the PLL acquires: UG306 section 5.1 (as quoted in the comments of the
// predecessor's eits_ddr_reset_ctrl.v) asks for LOCK to be monitored continuously for at least 2 ms, and that
// controller implements the rule with 100,000 samples at 50 MHz (pre-edge counter 99,999 at the 100,000th
// consecutive high sample). The single generated TMDS PLL wrapper has no such rule (the old cascade wrapper had
// it), so this block adds it: lock_q rises only after LOCK was seen high for LIMIT+1 consecutive clk samples,
// and ANY low clears it at once.
//
// Ports
//   clk       in   continuously running reference clock (the 50 MHz oscillator); clock domain of lock_q
//   raw_lock  in   raw LOCK pin of the PLL; asynchronous to clk (no phase relation); used only as the
//                  asynchronous clear of the two synchroniser flip-flops (reset-synchroniser topology)
//   lock_q    out  qualified lock; clk domain, plain flip-flop output (clean level, no glitches)
// Parameter
//   LIMIT     [16:0] default 17'd99999. lock_q is set at the clk edge where the counter, BEFORE the edge,
//             equals LIMIT, i.e. at the (LIMIT+1)-th consecutive edge that sees the synchronised lock high.
//             Default: 100,000 samples = 2.000 ms at 50 MHz. Override only for simulation.
//
// Clock domain: everything runs in clk. raw_lock is asynchronous. No external reset input.
// Reset:  none needed. Power-up values are 0 (declaration initialisers), and LOCK is low while the PLL has not
//         locked, which keeps lock_q low. A rising raw_lock is synchronised by two clk edges (the reset-
//         synchroniser idiom: asynchronous assertion = LOCK low, synchronous release = LOCK high).
//
// Behaviour
//   LOCK low (any width, even shorter than one clk period)   lock_sync1 / lock_sync2 clear at once (asynchronous),
//                                                            and through lock_sync2 cnt and lock_q clear at once
//                                                            (asynchronous; no clk edge is needed).
//   LOCK high                                                lock_sync1, lock_sync2 follow after two clk edges;
//                                                            then cnt counts one per clk edge; the edge with
//                                                            cnt == LIMIT sets lock_q and the counter stops.
// Latency
//   Let E0 be the first clk edge after raw_lock rose (setup met). lock_sync1 = 1 after E0, lock_sync2 = 1 after
//   E1, the first counted sample is E2 and lock_q = 1 after E(LIMIT+2), i.e. LIMIT+3 clk periods after the rise
//   (100,002 periods = 2.00004 ms for the default). Fall: lock_q = 0 within a few ns of raw_lock going low.
//
// SDC / constraint hooks (instance-relative names): the first stage is lock_sync1 (D tied 1, asynchronous clear
// by raw_lock); treat raw_lock -> lock_sync1/lock_sync2 clear pins as an asynchronous crossing (the PLL output
// has no launching clock), the SoC clock groups already cut the PLL clocks from clk.
module eits_lock_qual #(
    parameter [16:0] LIMIT = 17'd99999
) (
    input  wire clk,
    input  wire raw_lock,
    output wire lock_q
);
    // The declaration initialisers are the FPGA power-up values; they are kept in addition to the
    // asynchronous clears so that simulation never starts with X (same convention as eits_cam_sync2/rsync).
    /* verilator lint_off PROCASSINIT */
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg lock_sync1 = 1'b0;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg lock_sync2 = 1'b0;
    reg [16:0] cnt    = 17'd0;
    reg        lock_r = 1'b0;
    /* verilator lint_on PROCASSINIT */

    // Reset synchroniser: LOCK low clears both flops immediately, LOCK high is passed on after two clk edges.
    always @(posedge clk or negedge raw_lock) begin
        if (!raw_lock) begin
            lock_sync1 <= 1'b0;
            lock_sync2 <= 1'b0;
        end else begin
            lock_sync1 <= 1'b1;
            lock_sync2 <= lock_sync1;
        end
    end

    // Consecutive-high counter and qualified output. lock_sync2 is a flip-flop of the clk domain, so its
    // release is synchronous to clk (no recovery/removal hazard here); its assertion (LOCK low) clears the
    // counter and the output asynchronously.
    always @(posedge clk or negedge lock_sync2) begin
        if (!lock_sync2) begin
            cnt    <= 17'd0;
            lock_r <= 1'b0;
        end else if (!lock_r) begin
            if (cnt == LIMIT)
                lock_r <= 1'b1;
            else
                cnt <= cnt + 17'd1;
        end
    end

    assign lock_q = lock_r;
endmodule
