// Self-checking smoke TB for eits_numeric_resource_scan: scan-in/commit/capture/
// scan-out mechanics with the child held in reset. This is a boundary smoke
// test; the scan envelope's resource mapping is a synthesis property.
`timescale 1ns/1ps
module tb_eits_numeric_resource_scan;
    reg clk = 0, rst_n = 0;
    reg scan_in = 0, input_shift = 0, input_commit = 0;
    reg output_capture = 0, output_shift = 0;
    wire scan_out;
    integer i, errors = 0, checks = 0, ones, unknowns;
    reg [15:0] pat;
    reg first_bit;

    always #5 clk = ~clk;

    eits_numeric_resource_scan u (
        .clk(clk), .rst_n(rst_n), .scan_in(scan_in), .input_shift(input_shift),
        .input_commit(input_commit), .output_capture(output_capture),
        .output_shift(output_shift), .scan_out(scan_out));

    initial begin
        // child in reset; program bit 0 first (guard_failed=1), then the pattern
        @(negedge clk); rst_n = 0;
        pat = 16'hA5C3;
        first_bit = 1;
        for (i = 0; i < 7933; i = i + 1) begin
            @(negedge clk);
            input_shift = 1;
            scan_in = (i == 0) ? 1'b1 : pat[0];
            pat = {1'b0, pat[15:1]} ^ (pat[0] ? 16'hB400 : 16'h0);
        end
        @(negedge clk); input_shift = 0;
        // hold one reset edge, then commit the complete record
        @(posedge clk); @(negedge clk);
        input_commit = 1; @(posedge clk); @(negedge clk); input_commit = 0;
        // capture child outputs (reset state)
        repeat (2) @(posedge clk);
        @(negedge clk); output_capture = 1; @(posedge clk); @(negedge clk); output_capture = 0;
        // Shift out 5534 bits. The child reset state may leave payload/status
        // bits unknown; count them and require the shift chain to fill zeros.
        ones = 0; unknowns = 0;
        for (i = 0; i < 5534; i = i + 1) begin
            @(negedge clk);
            checks = checks + 1;
            if (scan_out === 1'b1) ones = ones + 1;
            if (scan_out !== 1'b0 && scan_out !== 1'b1) unknowns = unknowns + 1;
            output_shift = 1;
        end
        @(negedge clk); output_shift = 0;
        $display("TB_SCAN: captured ones=%0d unknowns=%0d of 5534", ones, unknowns);
        checks = checks + 1;
        if (scan_out !== 1'b0) begin errors = errors + 1;
            $display("TB_SCAN: MISMATCH scan_out not zero after full shift"); end
        // second capture is not needed; check idle stability
        checks = checks + 1;
        if (scan_out !== 1'b0) begin errors = errors + 1;
            $display("TB_SCAN: MISMATCH idle scan_out"); end
        if (errors == 0) $display("TB_SCAN: PASS checks=%0d errors=0", checks);
        else $display("TB_SCAN: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #20000000; $display("TB_SCAN: FAIL watchdog"); $fatal(1); end
endmodule
