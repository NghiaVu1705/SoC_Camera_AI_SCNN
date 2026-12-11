// Self-checking unit TB for eits_add_vector (A6.5): S33 add, S8 clip, lane mask.
`timescale 1ns/1ps
module tb_eits_add_vector;
    reg clk = 0, rst_n = 0;
    reg in_valid = 0;
    wire in_ready;
    reg [383:0] in_a = 0, in_b = 0;
    reg [11:0] in_lane_mask = 0, in_error_a = 0, in_error_b = 0;
    reg [31:0] in_tag = 0;
    wire out_valid;
    reg out_ready = 1;
    wire [95:0] out_value;
    wire [11:0] out_lane_mask, out_error, out_saturated;
    wire [31:0] out_tag;
    integer i, l, errors = 0, checks = 0, seed;
    reg [95:0] e_val;
    reg [11:0] e_mask, e_err, e_sat;
    reg signed [32:0] sa, sb, sum;
    reg [383:0] a, b;
    reg [11:0] mask, ea, eb;

    always #5 clk = ~clk;

    eits_add_vector u (
        .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .in_ready(in_ready),
        .in_a(in_a), .in_b(in_b), .in_lane_mask(in_lane_mask),
        .in_error_a(in_error_a), .in_error_b(in_error_b), .in_tag(in_tag),
        .out_valid(out_valid), .out_ready(out_ready), .out_value(out_value),
        .out_lane_mask(out_lane_mask), .out_error(out_error),
        .out_saturated(out_saturated), .out_tag(out_tag));

    task check_vector;
        begin
            e_val = 0; e_sat = 0;
            for (l = 0; l < 12; l = l + 1) begin
                sa = $signed({a[l*32+31], a[l*32 +: 32]});
                sb = $signed({b[l*32+31], b[l*32 +: 32]});
                sum = sa + sb;
                if (mask[l]) begin
                    if (sum > 127) begin e_val[l*8 +: 8] = 8'h7f; e_sat[l] = 1; end
                    else if (sum < -128) begin e_val[l*8 +: 8] = 8'h80; e_sat[l] = 1; end
                    else e_val[l*8 +: 8] = sum[7:0];
                end
            end
            e_mask = mask;
            e_err = (ea | eb) & mask;
            @(negedge clk); in_valid = 1; in_a = a; in_b = b; in_lane_mask = mask;
            in_error_a = ea; in_error_b = eb; in_tag = in_tag + 1;
            @(posedge clk); while (!in_ready) @(posedge clk);
            @(negedge clk); in_valid = 0;
            while (!out_valid) @(posedge clk);
            @(negedge clk);
            checks = checks + 1;
            if (out_value !== e_val) begin errors = errors + 1;
                $display("TB_ADD: MISMATCH value=%h exp=%h", out_value, e_val); end
            if (out_lane_mask !== e_mask) begin errors = errors + 1;
                $display("TB_ADD: MISMATCH mask=%h exp=%h", out_lane_mask, e_mask); end
            if (out_error !== e_err) begin errors = errors + 1;
                $display("TB_ADD: MISMATCH error=%h exp=%h", out_error, e_err); end
            if (out_saturated !== e_sat) begin errors = errors + 1;
                $display("TB_ADD: MISMATCH sat=%h exp=%h", out_saturated, e_sat); end
        end
    endtask

    initial begin
        if (!$value$plusargs("SEED=%d", seed)) seed = 11;
        @(negedge clk); rst_n = 0; repeat (2) @(posedge clk);
        @(negedge clk); rst_n = 1;
        // directed corners
        a = 0; b = 0; mask = 12'hFFF; ea = 0; eb = 0;
        for (l = 0; l < 12; l = l + 1) begin a[l*32 +: 32] = 32'sd127; b[l*32 +: 32] = 32'sd127; end
        check_vector();
        for (l = 0; l < 12; l = l + 1) begin a[l*32 +: 32] = -32'sd128; b[l*32 +: 32] = -32'sd128; end
        check_vector();
        for (l = 0; l < 12; l = l + 1) begin a[l*32 +: 32] = 32'h7fffffff; b[l*32 +: 32] = 32'h7fffffff; end
        check_vector();
        for (l = 0; l < 12; l = l + 1) begin a[l*32 +: 32] = 32'h80000000; b[l*32 +: 32] = 32'h80000000; end
        check_vector();
        mask = 12'h000; check_vector();
        // random vectors
        for (i = 0; i < 6000; i = i + 1) begin
            a = {12{$random(seed)}}; b = {12{$random(seed)}};
            mask = $random(seed); ea = $random(seed); eb = $random(seed);
            check_vector();
            if (errors > 10) begin $display("TB_ADD: FAIL too many errors"); $fatal(1); end
        end
        // stall: reset, then hold out_ready low from the start
        @(negedge clk); rst_n = 0; in_valid = 0; out_ready = 0;
        repeat (2) @(posedge clk); @(negedge clk); rst_n = 1;
        a = 384'd1; b = 384'd2; mask = 12'h001; ea = 0; eb = 0;
        in_a = a; in_b = b; in_lane_mask = mask; in_error_a = ea; in_error_b = eb;
        @(negedge clk); in_valid = 1;
        @(posedge clk); while (!in_ready) @(posedge clk);
        @(negedge clk); in_valid = 0;
        repeat (3) @(posedge clk);
        checks = checks + 1;
        if (!out_valid || out_value[7:0] !== 8'd3) begin errors = errors + 1;
            $display("TB_ADD: MISMATCH stall valid=%0d value=%0d", out_valid, out_value[7:0]); end
        @(negedge clk); out_ready = 1; @(posedge clk);
        if (errors == 0) $display("TB_ADD: PASS checks=%0d errors=0", checks);
        else $display("TB_ADD: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #10000000; $display("TB_ADD: FAIL watchdog"); $fatal(1); end
endmodule
