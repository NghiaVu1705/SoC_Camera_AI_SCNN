`timescale 1ns/1ps
// tb_eits_p10_dp_reset - author TB of eits_p10_dp_reset (Phase 12 contract S1.3, work package WP4).
//
// Self-checking, fixed seed.  Prints "TB_P10_DPRESET: PASS checks=N errors=0" or "TB_P10_DPRESET: FAIL ..." and ends
// with $fatal on a failure.  Reference: a window model written from the contract sentence
//   "dp_rst_n = rst_n & ~(soft reset stretched >= 8 cycles, also 8 cycles after power-up)":
// cycle c is a reset cycle iff some cycle of c-STRETCH .. c-1 had rst_n = 0 or soft_reset = 1 (the output is a register,
// so an event of cycle j shows in cycles j+1 .. j+STRETCH).  The model is compared with the DUT in every cycle of the
// directed and the random phase.  Because the model itself must be right, the directed phase also measures the length of
// the low intervals with simple formulas (isolated pulse: STRETCH cycles, two pulses d <= STRETCH apart: d + STRETCH,
// soft reset level of k cycles and reset of k cycles: k + STRETCH - 1, power-up: STRETCH cycles with rst_n high) and
// checks dp_rst = ~dp_rst_n and dp_rst_busy = dp_rst | soft_reset.
// Parameter STRETCH can be overridden (-P) to run the variants (contract value 8).
module tb_eits_p10_dp_reset;
    parameter integer STRETCH = 8;
    parameter integer NRAND   = 400000;

    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst_n = 1'b0;
    reg soft_reset = 1'b0;
    wire dp_rst_n, dp_rst, dp_rst_busy;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    eits_p10_dp_reset #(.STRETCH(STRETCH)) dut (
        .clk(clk), .rst_n(rst_n), .soft_reset(soft_reset), .dp_rst_n(dp_rst_n), .dp_rst(dp_rst), .dp_rst_busy(dp_rst_busy)
    );

    integer checks = 0;
    integer errors = 0;
    task check(input cond, input [8*72-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                if (errors < 30) $display("FAIL: %0s at cyc=%0d", msg, cyc);
            end
        end
    endtask

    // ---------------------------------------------------------------- window model + monitor (samples at the clock edge)
    reg  [STRETCH-1:0] hist;                 // hist[k] = event (rst_n low or soft_reset high) k+1 cycles ago
    integer            started;
    integer            low_run;              // consecutive reset cycles seen so far
    integer            last_low_len;         // length of the last completed run of reset cycles
    integer            n_low_cycles, n_events;
    always @(posedge clk) begin : mon
        reg ev;
        reg exp_low;
        ev = (!rst_n) | soft_reset;
        if (started == 0) hist = {STRETCH{1'b1}};     // the design powers up inside its reset
        if (started >= 1) begin
            exp_low = |hist;
            check(dp_rst_n === ~exp_low, "dp_rst_n equals the window model");
            check(dp_rst === exp_low, "dp_rst is the active-high copy");
            check(dp_rst_busy === (exp_low | soft_reset), "dp_rst_busy = dp_rst | soft_reset");
            check((^{dp_rst_n, dp_rst, dp_rst_busy}) !== 1'bx, "outputs are not X");
            if (!dp_rst_n) begin low_run = low_run + 1; n_low_cycles = n_low_cycles + 1; end
            else begin
                if (low_run != 0) last_low_len = low_run;
                low_run = 0;
            end
        end
        if (ev) n_events = n_events + 1;
        hist = {hist, ev};                            // oldest event drops out at the top
        started = started + 1;
    end

    // ---------------------------------------------------------------- directed phase + random phase
    integer i, k, d, len;
    reg [31:0] st;
    function [31:0] xs(input [31:0] x);
        reg [31:0] y;
        begin y = x; y = y ^ (y << 13); y = y ^ (y >> 17); y = y ^ (y << 5); xs = y; end
    endfunction
    task quiet(input integer n);
        begin repeat (n) @(negedge clk); end
    endtask
    // low negedge samples from the current falling edge on (inclusive) until dp_rst_n is high again
    task count_low(output integer n);
        begin
            n = 0;
            while (!dp_rst_n && n < 400) begin n = n + 1; @(negedge clk); end
        end
    endtask

    initial begin : main
        started = 0; low_run = 0; last_low_len = 0; n_low_cycles = 0; n_events = 0;
        st = 32'h0BAD_5EED;
        rst_n = 1'b0; soft_reset = 1'b0;
        quiet(5);
        // ---- power-up: after rst_n goes high the reset lasts STRETCH more cycles
        rst_n = 1'b1;
        count_low(len);
        check(len == STRETCH, "power-up: dp reset lasts exactly STRETCH cycles after rst_n went high");
        $display("TB_P10_DPRESET: power-up stretch after the release of rst_n = %0d cycles (STRETCH %0d)", len, STRETCH);
        quiet(STRETCH + 4);
        check(dp_rst_n && !dp_rst && !dp_rst_busy, "idle: dp reset inactive");

        // ---- isolated one-cycle soft reset pulse: exactly STRETCH reset cycles, the first one right after the pulse
        for (k = 0; k < 4; k = k + 1) begin
            quiet(STRETCH + 3 + k);
            soft_reset = 1'b1;
            #1;
            check(dp_rst_busy === 1'b1 && dp_rst_n === 1'b1, "pulse cycle: busy already high while dp_rst_n is still 1");
            @(negedge clk);
            soft_reset = 1'b0;
            check(!dp_rst_n && dp_rst, "pulse: dp reset is active in the cycle after the pulse");
            quiet(STRETCH + 3);
            check(last_low_len == STRETCH, "pulse: exactly STRETCH reset cycles after an isolated soft reset pulse");
            if (k == 0) $display("TB_P10_DPRESET: soft reset pulse -> %0d reset cycles (STRETCH %0d)", last_low_len, STRETCH);
        end

        // ---- two pulses d cycles apart (d <= STRETCH): one reset interval of d + STRETCH cycles
        for (d = 1; d <= STRETCH; d = d + 1) begin
            quiet(STRETCH + 4);
            soft_reset = 1'b1; @(negedge clk); soft_reset = 1'b0;
            repeat (d - 1) @(negedge clk);
            soft_reset = 1'b1; @(negedge clk); soft_reset = 1'b0;
            quiet(STRETCH + 3);
            check(last_low_len == d + STRETCH, "retrigger: two pulses d apart give d + STRETCH reset cycles");
        end
        // distance STRETCH + 1: two separate intervals of STRETCH cycles
        quiet(STRETCH + 4);
        soft_reset = 1'b1; @(negedge clk); soft_reset = 1'b0;
        repeat (STRETCH) @(negedge clk);
        soft_reset = 1'b1; @(negedge clk); soft_reset = 1'b0;
        quiet(STRETCH + 3);
        check(last_low_len == STRETCH, "retrigger: pulses STRETCH+1 apart give two separate intervals");

        // ---- soft reset held for k cycles: k + STRETCH - 1 reset cycles
        for (k = 1; k <= 20; k = k + 3) begin
            quiet(STRETCH + 4);
            soft_reset = 1'b1;
            repeat (k) @(negedge clk);
            soft_reset = 1'b0;
            quiet(STRETCH + 3);
            check(last_low_len == k + STRETCH - 1, "level: soft_reset held k cycles gives k + STRETCH - 1 reset cycles");
        end

        // ---- global reset of k cycles: k + STRETCH - 1 reset cycles
        for (k = 1; k <= 6; k = k + 1) begin
            quiet(STRETCH + 4);
            rst_n = 1'b0;
            repeat (k) @(negedge clk);
            rst_n = 1'b1;
            quiet(STRETCH + 3);
            check(last_low_len == k + STRETCH - 1, "reset: rst_n low k cycles gives k + STRETCH - 1 reset cycles");
        end
        // rst_n and soft_reset together, one cycle
        quiet(STRETCH + 4);
        rst_n = 1'b0; soft_reset = 1'b1;
        @(negedge clk);
        rst_n = 1'b1; soft_reset = 1'b0;
        quiet(STRETCH + 3);
        check(last_low_len == STRETCH, "rst_n and soft_reset together for one cycle: STRETCH reset cycles");
        // a soft reset pulse in the middle of the power-up stretch extends it
        quiet(STRETCH + 4);
        rst_n = 1'b0; @(negedge clk); rst_n = 1'b1;
        repeat (STRETCH / 2) @(negedge clk);
        soft_reset = 1'b1; @(negedge clk); soft_reset = 1'b0;
        quiet(STRETCH + 3);
        check(last_low_len == STRETCH / 2 + 1 + STRETCH, "soft reset inside the power-up stretch restarts the stretch");

        // ---- random events (bursts and quiet periods): the window model is the judge
        for (i = 0; i < NRAND; i = i + 1) begin
            st = xs(st);
            case (st[27:24])
                4'd0, 4'd1: begin soft_reset = (st[15:8] < 8'd6); rst_n = ~(st[7:0] < 8'd1); end
                4'd2: begin soft_reset = (st[10:8] == 3'd0); rst_n = (st[14:11] != 4'd0); end
                default: begin soft_reset = (st[15:8] < 8'd2); rst_n = ~(st[7:0] < 8'd1); end
            endcase
            @(negedge clk);
        end
        soft_reset = 1'b0; rst_n = 1'b1;
        quiet(STRETCH + 5);
        check(dp_rst_n && !dp_rst, "end: released after quiet cycles");
        $display("TB_P10_DPRESET: %0d events, %0d reset cycles of dp_rst_n in %0d cycles", n_events, n_low_cycles, cyc);
        check(n_events > 1000 && n_low_cycles > 1000, "random phase produced events");
        if (errors == 0) begin
            $display("TB_P10_DPRESET: PASS checks=%0d errors=0", checks);
            $finish;
        end else begin
            $display("TB_P10_DPRESET: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_DPRESET: %0d check(s) failed", errors);
        end
    end

    initial begin
        #2_000_000_000;
        $display("TB_P10_DPRESET: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $fatal(1, "TB_P10_DPRESET: global timeout");
    end
endmodule
