// Independent P8-07 mean2 frontend TB (DV-owned).
// 11 groups x 40 columns x 2 samples, 12 lanes; last group uses mask 0x0FF.
// Positive half-up mean2: (sum+1)>>1. 880 input beats, 440 output beats.
`timescale 1ns/1ps
module tb_p10_mean2;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    integer checks = 0, errors = 0;
    task check(input cond, input [1023:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("TB_P10_MEAN2: MISMATCH %0s", msg);
            end
        end
    endtask

    reg start = 0, in_valid = 0;
    wire in_ready;
    reg [95:0] in_data = 0;
    reg [11:0] in_lane_mask = 12'hfff;
    reg [31:0] in_tag = 0;
    wire out_valid;
    reg out_ready = 1;
    wire [95:0] out_data;
    wire [3:0] out_group;
    wire [5:0] out_col;
    wire [11:0] out_mask, out_error;
    wire [31:0] out_tag;
    wire busy, done, fault;

    eits_p10_mean2_frontend u_dut (
        .clk(clk), .rst_n(rst_n), .start(start), .in_valid(in_valid),
        .in_ready(in_ready), .in_data(in_data), .in_lane_mask(in_lane_mask),
        .in_tag(in_tag), .out_valid(out_valid), .out_ready(out_ready),
        .out_data(out_data), .out_group(out_group), .out_col(out_col),
        .out_mask(out_mask), .out_error(out_error), .out_tag(out_tag),
        .busy(busy), .done(done), .fault(fault));

    integer sum [0:10][0:39][0:11];
    integer got = 0;
    integer g, c, s, l, n;
    reg [7:0] val;
    reg [7:0] d0, d1;
    reg [3:0] eg;
    reg [5:0] ec;

    always @(posedge clk) if (rst_n && out_valid && out_ready) begin
        eg = got / 40;
        ec = got % 40;
        checks = checks + 1;
        if (out_group !== eg || out_col !== ec) begin
            errors = errors + 1;
            $display("TB_P10_MEAN2: MISMATCH group/col g=%0d c=%0d exp g=%0d c=%0d",
                out_group, out_col, eg, ec);
        end
        for (l = 0; l < 12; l = l + 1) begin
            if (eg == 10 && l >= 8) val = 8'd0;   // last group inactive lanes
            else val = (sum[eg][ec][l] + 1) >> 1;
            checks = checks + 1;
            if (out_data[l*8 +: 8] !== val) begin
                errors = errors + 1;
                $display("TB_P10_MEAN2: MISMATCH g=%0d c=%0d lane=%0d got=%0d exp=%0d sum=%0d",
                    eg, ec, l, out_data[l*8 +: 8], val, sum[eg][ec][l]);
            end
        end
        checks = checks + 1;
        if (out_mask !== ((eg == 10) ? 12'h0FF : 12'hFFF)) begin
            errors = errors + 1;
            $display("TB_P10_MEAN2: MISMATCH mask %h g=%0d", out_mask, eg);
        end
        checks = checks + 1;
        if (out_error !== 12'd0 || out_tag !== (32'h7000_0000 + got)) begin
            errors = errors + 1;
            $display("TB_P10_MEAN2: MISMATCH error/tag %h/%h exp tag=%h",
                out_error, out_tag, 32'h7000_0000 + got);
        end
        got = got + 1;
    end

    initial begin
        for (g = 0; g < 11; g = g + 1)
            for (c = 0; c < 40; c = c + 1)
                for (l = 0; l < 12; l = l + 1) sum[g][c][l] = 0;
        repeat (4) @(posedge clk); rst_n = 1; repeat (2) @(posedge clk);

        @(negedge clk); start = 1; @(negedge clk); start = 0;
        for (g = 0; g < 11; g = g + 1) begin
            for (c = 0; c < 40; c = c + 1) begin
                @(negedge clk); in_tag = 32'h7000_0000 + g * 40 + c;
                for (s = 0; s < 2; s = s + 1) begin
                    @(negedge clk);
                    in_valid = 1;
                    for (l = 0; l < 12; l = l + 1) begin
                        val = (g * 11 + c * 5 + s * 3 + l * 7 + 1) & 8'h7F;
                        in_data[l*8 +: 8] = val;
                        sum[g][c][l] = sum[g][c][l] + val;
                    end
                    while (!in_ready) @(negedge clk);
                    @(posedge clk);
                end
            end
        end
        @(negedge clk); in_valid = 0;
        n = 0;
        while (!done && n < 2000) begin @(posedge clk); n = n + 1; end
        check(n < 2000, "MEAN2 done");
        check(got == 440, "MEAN2 output count 440");
        check(busy === 1'b0, "MEAN2 not busy after done");
        check(fault === 1'b0, "MEAN2 no fault");

        repeat (4) @(posedge clk);
        if (errors == 0) $display("TB_P10_MEAN2: PASS checks=%0d errors=0", checks);
        else $display("TB_P10_MEAN2: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #4000000; $display("TB_P10_MEAN2: FAIL watchdog"); $fatal(1); end
endmodule
