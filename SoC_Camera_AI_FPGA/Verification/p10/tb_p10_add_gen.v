// Independent P8-06 ADD_GEN TB (DV-owned), serial per-beat driver.
// 12 lanes, two RNE branches (shift 0..55, 56..63 error), S33 add + S8 clamp,
// lane mask, backpressure. C=24/48/128 -> 2/4/11 beats; the last group of
// C=128 uses mask 0x0FF. Plane sizes are caller element counts.
`timescale 1ns/1ps
module tb_p10_add_gen;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    integer checks = 0, errors = 0;
    task check(input cond, input [1023:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("TB_P10_ADD_GEN: MISMATCH %0s", msg);
            end
        end
    endtask

    reg in_valid = 0;
    wire in_ready;
    reg [383:0] in_a = 0, in_b = 0;
    reg [23:0] mult_a = 0, mult_b = 0;
    reg [5:0] shift_a = 0, shift_b = 0;
    reg [11:0] lane_mask = 12'hfff;
    reg [31:0] in_tag = 0;
    wire out_valid;
    reg out_ready = 1;
    wire [95:0] out_value;
    wire [11:0] out_mask, out_error, out_saturated;
    wire [31:0] out_tag;

    eits_p10_add_gen u_dut (
        .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .in_ready(in_ready),
        .in_a(in_a), .in_b(in_b), .mult_a(mult_a), .mult_b(mult_b),
        .shift_a(shift_a), .shift_b(shift_b), .lane_mask(lane_mask),
        .in_tag(in_tag), .out_valid(out_valid), .out_ready(out_ready),
        .out_value(out_value), .out_mask(out_mask), .out_error(out_error),
        .out_saturated(out_saturated), .out_tag(out_tag));

    task rne32(input signed [31:0] acc, input [23:0] m, input [5:0] sh,
               output signed [31:0] val, output err);
        reg signed [63:0] p, mag, q, r, h, rounded;
        begin
            p = acc * $signed({1'b0, m});
            err = 1'b0; rounded = 0;
            if (sh > 55) err = 1'b1;
            else begin
                if (sh == 0) rounded = p;
                else begin
                    mag = (p < 0) ? -p : p;
                    q = mag >> sh;
                    r = mag & ((64'd1 << sh) - 1);
                    h = 64'd1 << (sh - 1);
                    if (r > h || (r == h && q[0])) q = q + 1;
                    rounded = (p < 0) ? -q : q;
                end
                if (rounded > 64'sd2147483647 || rounded < -64'sd2147483648)
                    rounded = 0;   // requant S8 path: zero, no error
            end
            val = rounded[31:0];
        end
    endtask

    task one_beat(input [383:0] a, input [383:0] b, input [23:0] ma,
                  input [23:0] mb, input [5:0] sa, input [5:0] sb,
                  input [11:0] mask, input [31:0] tag);
        integer l;
        reg signed [31:0] va, vb, sum;
        reg ea, eb;
        reg signed [32:0] wide;
        reg sat;
        reg [95:0] ev;
        reg [11:0] em, ee, es;
        integer n;
        begin
            // expected
            ev = 96'd0; em = mask; ee = 12'd0; es = 12'd0;
            for (l = 0; l < 12; l = l + 1) begin
                rne32(a[l*32 +: 32], ma, sa, va, ea);
                rne32(b[l*32 +: 32], mb, sb, vb, eb);
                wide = $signed({{1{va[31]}}, va}) + $signed({{1{vb[31]}}, vb});
                sat = 1'b0;
                if (wide > 33'sd127) begin sum = 32'sd127; sat = 1'b1; end
                else if (wide < -33'sd128) begin sum = -32'sd128; sat = 1'b1; end
                else sum = wide[31:0];
                if (mask[l]) begin
                    ev[l*8 +: 8] = sum[7:0];
                    ee[l] = ea | eb;
                    es[l] = sat;
                end
            end
            // drive
            @(negedge clk);
            in_valid = 1; in_a = a; in_b = b; mult_a = ma; mult_b = mb;
            shift_a = sa; shift_b = sb; lane_mask = mask; in_tag = tag;
            while (!in_ready) @(negedge clk);
            @(posedge clk);
            @(negedge clk); in_valid = 0;
            // wait for the result, sample at negedge
            n = 0;
            while (!out_valid && n < 100) begin @(negedge clk); n = n + 1; end
            check(n < 100, "ADD_GEN output arrives");
            check(out_valid === 1'b1 && out_tag === tag, "ADD_GEN tag/valid");
            check(out_value === ev, "ADD_GEN value");
            check(out_mask === em, "ADD_GEN lane mask");
            check(out_error === ee, "ADD_GEN error");
            check(out_saturated === es, "ADD_GEN saturated");
            @(posedge clk);   // consume
        end
    endtask

    reg [383:0] a, b;
    integer i, j, seed = 32'h2468_ace0;

    initial begin
        repeat (4) @(posedge clk); rst_n = 1; repeat (4) @(posedge clk);

        // C=24: 2 beats, all lanes
        for (i = 0; i < 2; i = i + 1) begin
            for (j = 0; j < 12; j = j + 1) begin
                seed = seed * 32'd1103515245 + 32'd12345; a[j*32 +: 32] = seed;
                seed = seed * 32'd1103515245 + 32'd12345; b[j*32 +: 32] = seed;
            end
            one_beat(a, b, 24'hFFFFFF, 24'd7, 6'd1, 6'd3, 12'hFFF, 32'hA000_0000 + i);
        end
        // C=48: 4 beats with shift corners
        for (i = 0; i < 4; i = i + 1) begin
            for (j = 0; j < 12; j = j + 1) begin
                seed = seed * 32'd1103515245 + 32'd12345; a[j*32 +: 32] = seed;
                seed = seed * 32'd1103515245 + 32'd12345; b[j*32 +: 32] = seed;
            end
            one_beat(a, b, 24'd1, 24'd1, i[5:0], 6'd63 - i[5:0], 12'hFFF,
                     32'hA000_0010 + i);
        end
        // clamp corners: +200+0, -200+0, 127+127, -128-128
        a = {12{32'sd200}}; b = {12{32'sd0}};
        one_beat(a, b, 1, 1, 0, 0, 12'hFFF, 32'hA000_0020);
        a = {12{-32'sd200}}; b = {12{32'sd0}};
        one_beat(a, b, 1, 1, 0, 0, 12'hFFF, 32'hA000_0021);
        a = {12{32'sd127}}; b = {12{32'sd127}};
        one_beat(a, b, 1, 1, 0, 0, 12'hFFF, 32'hA000_0022);
        a = {12{-32'sd128}}; b = {12{-32'sd128}};
        one_beat(a, b, 1, 1, 0, 0, 12'hFFF, 32'hA000_0023);
        // C=128: 11 beats, last group 8 lanes
        for (i = 0; i < 11; i = i + 1) begin
            for (j = 0; j < 12; j = j + 1) begin
                seed = seed * 32'd1103515245 + 32'd12345; a[j*32 +: 32] = seed;
                seed = seed * 32'd1103515245 + 32'd12345; b[j*32 +: 32] = seed;
            end
            one_beat(a, b, 24'd3, 24'd5, 6'd7, 6'd9,
                     (i == 10) ? 12'h0FF : 12'hFFF, 32'hA000_0030 + i);
        end
        // error shift 56 / 63
        a = {12{32'sd1}}; b = {12{32'sd2}};
        one_beat(a, b, 1, 1, 6'd56, 6'd63, 12'hFFF, 32'hA000_0040);
        // backpressure: out_ready=0 holds the result
        @(negedge clk); out_ready = 0;
        in_valid = 1; a = {12{32'sd1}}; b = {12{32'sd2}};
        mult_a = 1; mult_b = 1; shift_a = 0; shift_b = 0;
        lane_mask = 12'hFFF; in_tag = 32'hB000_0001;
        @(posedge clk); @(negedge clk); in_valid = 0;
        repeat (8) @(posedge clk);
        check(out_valid === 1'b1, "backpressure output present");
        check(out_value === {12{8'd3}}, "backpressure value");
        @(negedge clk); out_ready = 1;
        @(posedge clk);

        repeat (4) @(posedge clk);
        if (errors == 0) $display("TB_P10_ADD_GEN: PASS checks=%0d errors=0", checks);
        else $display("TB_P10_ADD_GEN: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #2000000; $display("TB_P10_ADD_GEN: FAIL watchdog"); $fatal(1); end
endmodule
