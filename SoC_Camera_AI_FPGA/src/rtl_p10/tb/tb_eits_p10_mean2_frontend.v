`timescale 1ns/1ps
module tb_eits_p10_mean2_frontend;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    integer checks = 0, errors = 0;
    task check(input cond, input [255:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; $display("FAIL: %0s t=%0t", msg, $time); end
        end
    endtask

    reg start, in_valid, out_ready;
    wire in_ready;
    reg [95:0] in_data;
    reg [11:0] in_lane_mask;
    reg [31:0] in_tag;
    wire out_valid;
    wire [95:0] out_data;
    wire [3:0] out_group;
    wire [5:0] out_col;
    wire [11:0] out_mask, out_error;
    wire [31:0] out_tag;
    wire busy, done, fault;

    eits_p10_mean2_frontend u_dut (
        .clk(clk), .rst_n(rst_n), .start(start),
        .in_valid(in_valid), .in_ready(in_ready), .in_data(in_data),
        .in_lane_mask(in_lane_mask), .in_tag(in_tag),
        .out_valid(out_valid), .out_ready(out_ready), .out_data(out_data),
        .out_group(out_group), .out_col(out_col), .out_mask(out_mask),
        .out_error(out_error), .out_tag(out_tag), .busy(busy), .done(done),
        .fault(fault)
    );

    integer g, c, s, lane;
    reg [31:0] tag;
    reg [95:0] val;
    initial begin
        start = 0; in_valid = 0; in_data = 0; in_lane_mask = 12'hFFF;
        in_tag = 0; out_ready = 1;
        repeat (5) @(posedge clk); rst_n = 1; repeat (5) @(posedge clk);
        @(negedge clk); start = 1; @(negedge clk); start = 0;

        for (g = 0; g < 11; g = g + 1) begin
            for (c = 0; c < 40; c = c + 1) begin
                tag = {22'd0, g[3:0], c[5:0]};
                for (s = 0; s < 2; s = s + 1) begin
                    val = {12{(s == 0) ? 8'd10 : 8'd20}};
                    @(negedge clk);
                    in_valid = 1; in_data = val; in_lane_mask = 12'hFFF;
                    in_tag = tag;
                    @(posedge clk);
                    while (!in_ready) @(posedge clk);
                    @(negedge clk);
                    in_valid = 0;
                end
                @(posedge clk);
                while (!out_valid) @(posedge clk);
                check(out_group == g[3:0], "group");
                check(out_col == c[5:0], "col");
                check(out_tag == tag, "tag");
                if (g == 10) begin
                    check(out_mask == 12'h0FF, "last group mask");
                    for (lane = 0; lane < 8; lane = lane + 1)
                        check(out_data[lane*8 +: 8] == 8'd15, "mean2 value lane");
                end else begin
                    check(out_mask == 12'hFFF, "group mask");
                    for (lane = 0; lane < 12; lane = lane + 1)
                        check(out_data[lane*8 +: 8] == 8'd15, "mean2 value lane");
                end
                check(out_error == 12'd0, "no error");
            end
        end
        repeat (2) @(posedge clk);
        check(done == 1'b1, "done");
        check(busy == 1'b0, "not busy");
        check(fault == 1'b0, "no fault");

        repeat (5) @(posedge clk);
        $display("TB_P10_MEAN2: %0s checks=%0d errors=%0d",
                 (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end
    initial begin #20_000_000; $display("TB_P10_MEAN2: FAIL timeout checks=%0d errors=%0d", checks, errors+1); $finish; end
endmodule
