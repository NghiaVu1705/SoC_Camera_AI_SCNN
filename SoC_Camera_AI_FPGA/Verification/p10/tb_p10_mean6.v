// Independent P8-07 mean6x6 frontend TB (DV-owned).
// 8 groups x 36 samples of 12 lanes; positive half-up mean36; output group/mask/
// tag; 288 input beats, 8 output beats; done/busy. The TB computes the mean
// independently as (sum+18)/36 (the RTL comment's exact legal range).
`timescale 1ns/1ps
module tb_p10_mean6;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    integer checks = 0, errors = 0;
    task check(input cond, input [1023:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("TB_P10_MEAN6: MISMATCH %0s", msg);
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
    wire [2:0] out_group;
    wire [11:0] out_mask, out_error;
    wire [31:0] out_tag;
    wire busy, done, fault;

    eits_p10_mean6x6_frontend u_dut (
        .clk(clk), .rst_n(rst_n), .start(start), .in_valid(in_valid),
        .in_ready(in_ready), .in_data(in_data), .in_lane_mask(in_lane_mask),
        .in_tag(in_tag), .out_valid(out_valid), .out_ready(out_ready),
        .out_data(out_data), .out_group(out_group), .out_mask(out_mask),
        .out_error(out_error), .out_tag(out_tag), .busy(busy), .done(done),
        .fault(fault));

    integer sum [0:7][0:11];
    integer got = 0;
    integer g, s, l, n;
    reg [7:0] val;

    always @(posedge clk) if (rst_n && out_valid && out_ready) begin
        checks = checks + 1;
        if (out_group !== got[2:0]) begin
            errors = errors + 1;
            $display("TB_P10_MEAN6: MISMATCH group %0d exp %0d", out_group, got);
        end
        for (l = 0; l < 12; l = l + 1) begin
            val = (sum[got][l] + 18) / 36;
            checks = checks + 1;
            if (out_data[l*8 +: 8] !== val) begin
                errors = errors + 1;
                $display("TB_P10_MEAN6: MISMATCH g=%0d lane=%0d got=%0d exp=%0d sum=%0d",
                    got, l, out_data[l*8 +: 8], val, sum[got][l]);
            end
        end
        checks = checks + 1;
        if (out_mask !== 12'hFFF) begin errors = errors + 1;
            $display("TB_P10_MEAN6: MISMATCH mask %h got=%0d", out_mask, got); end
        checks = checks + 1;
        if (out_error !== 12'd0) begin errors = errors + 1;
            $display("TB_P10_MEAN6: MISMATCH error %h got=%0d", out_error, got); end
        checks = checks + 1;
        if (out_tag !== (32'h6000_0000 + got)) begin errors = errors + 1;
            $display("TB_P10_MEAN6: MISMATCH tag %h exp %h got=%0d",
                out_tag, 32'h6000_0000 + got, got); end
        got = got + 1;
    end

    initial begin
        for (g = 0; g < 8; g = g + 1)
            for (l = 0; l < 12; l = l + 1) sum[g][l] = 0;
        repeat (4) @(posedge clk); rst_n = 1; repeat (2) @(posedge clk);

        @(negedge clk); start = 1; @(negedge clk); start = 0;
        for (g = 0; g < 8; g = g + 1) begin
            @(negedge clk); in_tag = 32'h6000_0000 + g;
            for (s = 0; s < 36; s = s + 1) begin
                @(negedge clk);
                in_valid = 1;
                for (l = 0; l < 12; l = l + 1) begin
                    val = (g * 13 + s * 7 + l * 3 + 1) & 8'h7F; // 0..127 legal
                    in_data[l*8 +: 8] = val;
                    sum[g][l] = sum[g][l] + val;
                end
                while (!in_ready) @(negedge clk);
                @(posedge clk);
            end
        end
        @(negedge clk); in_valid = 0;
        n = 0;
        while (!done && n < 500) begin @(posedge clk); n = n + 1; end
        check(n < 500, "MEAN6 done");
        check(got == 8, "MEAN6 output count 8");
        check(busy === 1'b0, "MEAN6 not busy after done");
        check(fault === 1'b0, "MEAN6 no fault");

        repeat (4) @(posedge clk);
        if (errors == 0) $display("TB_P10_MEAN6: PASS checks=%0d errors=0", checks);
        else $display("TB_P10_MEAN6: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #2000000; $display("TB_P10_MEAN6: FAIL watchdog"); $fatal(1); end
endmodule
