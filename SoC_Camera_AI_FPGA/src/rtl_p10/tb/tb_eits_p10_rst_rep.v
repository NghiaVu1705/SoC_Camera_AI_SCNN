`timescale 1ns/1ps
// tb_eits_p10_rst_rep - self-checking TB of eits_p10_rst_rep (registered dma_clk reset replica tree, contract S2.3, R-RST-1..3).
//
// Specification checked (not the RTL text):
//   (1) at least 6 replicas (default N_REP), every replica is an independent output bit;
//   (2) assertion is ASYNCHRONOUS: arst_n = 0 drives every replica to 0 at once, also while the clock is stopped;
//   (3) release is SYNCHRONOUS: after arst_n rises a replica stays 0 until the first clk edge after the rise, rises on exactly
//       that edge, all replicas on the same edge, and never glitches high before it (checked just before every edge);
//   (4) the replicas rise on the same edge as the V2 reset flop vfb_rst_q, which hangs on the same root (vfb_rst_a[1]);
//   (5) the fan-out annotation (MAX_LOADS = 300 reset pins per replica) and the replica count are present in the module;
//   (6) random root toggles at random phases (short and long pulses, with and without a running clock).
// Verdict line: TB_P10_RSTREP: PASS checks=N errors=0 | FAIL ...
module tb_eits_p10_rst_rep;
    reg clk = 1'b0;
    reg clk_en = 1'b1;
    always #5 if (clk_en) clk = ~clk;                // 100 MHz, can be stopped (DDR3 restart)

    integer checks = 0, errors = 0;
    task automatic check(input cond, input [8*72-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; if (errors < 40) $display("FAIL: %0s at t=%0t", msg, $time); end
        end
    endtask
    reg [31:0] rng = 32'h1D872B41;
    task automatic rnd(output [31:0] v);
        reg [31:0] x;
        begin x = rng; x = x ^ (x << 13); x = x ^ (x >> 17); x = x ^ (x << 5); rng = x; v = x; end
    endtask

    // ------------------------------------------------------------------ DUTs: default size, a larger one, and one fed like the top
    reg          arst_n = 1'b1;                   // falls at 0.5 ns: a clean negedge for the asynchronous clear
    reg          chk_en = 1'b0;                   // checks start once the first reset has been applied
    wire [5:0]   q6;
    wire [7:0]   q8;
    eits_p10_rst_rep           u6 (.clk(clk), .arst_n(arst_n), .rst_n_rep(q6));
    eits_p10_rst_rep #(.N_REP(8)) u8 (.clk(clk), .arst_n(arst_n), .rst_n_rep(q8));

    // top-like root: raw reset -> vfb_rst_a[1:0] (2-FF async assert) -> vfb_rst_q (V2 recipe) and the replicas
    reg          raw_n = 1'b1;
    reg  [1:0]   vfb_rst_a = 2'b00;
    reg          vfb_rst_q = 1'b0;
    always @(posedge clk or negedge raw_n) begin
        if (!raw_n) vfb_rst_a <= 2'b00;
        else        vfb_rst_a <= {vfb_rst_a[0], 1'b1};
    end
    always @(posedge clk or negedge vfb_rst_a[1]) begin
        if (!vfb_rst_a[1]) vfb_rst_q <= 1'b0;
        else               vfb_rst_q <= 1'b1;
    end
    wire [5:0] qt;
    eits_p10_rst_rep ut (.clk(clk), .arst_n(vfb_rst_a[1]), .rst_n_rep(qt));

    // ------------------------------------------------------------------ independent behavioural expectation of the specification
    reg exp_q = 1'b0;                                 // expected value of every replica fed by arst_n
    always @(negedge arst_n) exp_q = 1'b0;
    always @(posedge clk) if (arst_n) exp_q <= 1'b1;

    // (2)/(3): settled values just after every change and just before every edge
    always @(arst_n or q6 or q8) begin
        #0.01;
        if (chk_en) begin
            check(q6 === {6{exp_q}} && q8 === {8{exp_q}}, "replicas equal the specified value after every event");
            if (arst_n === 1'b0) check(q6 === 6'd0 && q8 === 8'd0, "asynchronous assertion: all replicas 0 while arst_n = 0");
        end
    end
    always @(posedge clk) begin
        #4.99;                                        // just before the next possible edge (clock period 10 ns, half 5 ns)
        if (clk_en && chk_en) check(q6 === {6{exp_q}} && q8 === {8{exp_q}}, "no replica changes between clock edges");
    end

    // (4): replicas hang on the root of the top and rise with vfb_rst_q
    always @(vfb_rst_a or vfb_rst_q or qt) begin
        #0.01;
        if (chk_en) check(qt === {6{vfb_rst_q}}, "replicas equal vfb_rst_q (same recipe, same edge) when fed by vfb_rst_a[1]");
    end

    // ------------------------------------------------------------------ stimulus
    integer i, n;
    reg [31:0] r;
    real d;
    initial begin
        // ---- (1) / (5) structure and annotation
        check($bits(q6) >= 6, "at least 6 replicas by default");
        check(u6.N_REP >= 6 && u6.N_REP == 6, "default N_REP is 6");
        check(u8.N_REP == 8 && $bits(q8) == 8, "N_REP is a parameter");
        check(u6.MAX_LOADS == 300, "fan-out annotation: 300 reset pins per replica");
        // ---- power-up: the flops are unknown until the first assertion, then in reset
        #0.5; arst_n = 1'b0; raw_n = 1'b0;
        #1; chk_en = 1'b1;
        check(q6 === 6'd0 && q8 === 8'd0, "asserted at power-up: all replicas 0 without any clock edge");
        repeat (4) @(posedge clk);
        check(q6 === 6'd0 && q8 === 8'd0, "stays in reset while arst_n = 0 (clock running)");
        // ---- directed release at a known phase: arst_n rises 2 ns after an edge; replicas must rise at the NEXT edge
        @(posedge clk); #2;
        arst_n = 1'b1;
        #0.5;
        check(q6 === 6'd0, "release is synchronous: still 0 just after arst_n rose");
        #5;                                           // t = edge + 7.5 ns, before the next edge (edge + 10)
        check(q6 === 6'd0 && q8 === 8'd0, "release is synchronous: 0 until the next clock edge");
        @(posedge clk); #0.5;
        check(q6 === 6'b111111 && q8 === 8'hFF, "all replicas rise together on the first edge after arst_n rose");
        // ---- directed asynchronous assertion between edges
        #2; arst_n = 1'b0; #0.02;
        check(q6 === 6'd0 && q8 === 8'd0, "asynchronous assertion between edges");
        // ---- a pulse shorter than a clock period between two edges still clears the replicas, release at the next edge
        #1; arst_n = 1'b1; #1;
        check(q6 === 6'd0, "short pulse: replicas stay 0 after a sub-period reset pulse until the edge");
        @(posedge clk); #0.5;
        check(q6 === 6'b111111, "short pulse: replicas rise on the next edge");
        // ---- clock stopped: assertion still works, release waits for the clock
        #3; clk_en = 1'b0; #10;
        arst_n = 1'b0; #0.02;
        check(q6 === 6'd0 && q8 === 8'd0, "assertion with the clock stopped (DDR3 restart)");
        #20; arst_n = 1'b1; #50;
        check(q6 === 6'd0 && q8 === 8'd0, "released root, clock still stopped: replicas stay in reset");
        clk_en = 1'b1;
        @(posedge clk); #0.5;
        check(q6 === 6'b111111 && q8 === 8'hFF, "clock back: replicas rise on the first edge");
        // ---- V2-style root chain: raw reset falls, rises later; replicas follow vfb_rst_q exactly
        #7; raw_n = 1'b0; #0.5;
        check(vfb_rst_q === 1'b0 && qt === 6'd0, "raw reset asserts the root and every replica at once");
        #23; raw_n = 1'b1;
        repeat (4) @(posedge clk);
        #0.5;
        check(vfb_rst_q === 1'b1 && qt === 6'b111111, "replicas up on the same edge as vfb_rst_q, 3rd clock after raw");
        // ---- random soak: random pulses of 0.3..40 ns at random phases, clock sometimes stopped
        for (i = 0; i < 400; i = i + 1) begin
            rnd(r);
            d = 0.3 + (r[15:8] * 0.16);
            clk_en = (r[20:16] != 5'd0);
            #(1.0 + (r[7:0] % 13));
            arst_n = 1'b0;
            if (r[24]) raw_n = 1'b0;
            #(d);
            arst_n = 1'b1;
            if (r[24]) raw_n = 1'b1;
            #(2.0 + (r[27:25] * 3.0));
            clk_en = 1'b1;
        end
        clk_en = 1'b1;
        repeat (6) @(posedge clk);
        #0.5;
        check(q6 === 6'b111111 && q8 === 8'hFF && qt === 6'b111111, "all replicas up after the soak");
        // ---- verdict
        if (errors == 0) begin
            $display("TB_P10_RSTREP: PASS checks=%0d errors=0", checks);
            $finish;
        end else begin
            $display("TB_P10_RSTREP: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_RSTREP FAIL");
        end
    end
    initial begin #20_000_000; $display("TB_P10_RSTREP: FAIL watchdog"); $fatal(1, "TB_P10_RSTREP watchdog"); end
endmodule
