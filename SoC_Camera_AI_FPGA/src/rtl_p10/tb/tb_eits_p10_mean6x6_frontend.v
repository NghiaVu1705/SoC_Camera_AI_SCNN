`timescale 1ns/1ps
module tb_eits_p10_mean6x6_frontend;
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
    wire [2:0] out_group;
    wire [11:0] out_mask, out_error;
    wire [31:0] out_tag;
    wire busy, done, fault;

    eits_p10_mean6x6_frontend u_dut (
        .clk(clk), .rst_n(rst_n), .start(start),
        .in_valid(in_valid), .in_ready(in_ready), .in_data(in_data),
        .in_lane_mask(in_lane_mask), .in_tag(in_tag),
        .out_valid(out_valid), .out_ready(out_ready), .out_data(out_data),
        .out_group(out_group), .out_mask(out_mask), .out_error(out_error),
        .out_tag(out_tag), .busy(busy), .done(done), .fault(fault)
    );

    integer g, s, lane;
    initial begin
        start = 0; in_valid = 0; in_data = 0; in_lane_mask = 12'hFFF;
        in_tag = 0; out_ready = 1;
        repeat (5) @(posedge clk); rst_n = 1; repeat (5) @(posedge clk);
        @(negedge clk); start = 1; @(negedge clk); start = 0;

        for (g = 0; g < 8; g = g + 1) begin
            for (s = 0; s < 36; s = s + 1) begin
                @(negedge clk);
                in_valid = 1;
                in_data = {12{8'd36}};
                in_lane_mask = 12'hFFF;
                in_tag = g;
                @(posedge clk);
                while (!in_ready) @(posedge clk);
                @(negedge clk);
                in_valid = 0;
            end
            @(posedge clk);
            while (!out_valid) @(posedge clk);
            check(out_group == g[2:0], "group index");
            check(out_tag == g, "tag");
            check(out_mask == 12'hFFF, "output mask");
            check(out_error == 12'd0, "no error");
            for (lane = 0; lane < 12; lane = lane + 1)
                check(out_data[lane*8 +: 8] == 8'd36, "mean36 value");
        end
        repeat (2) @(posedge clk);
        check(done == 1'b1, "done");
        check(busy == 1'b0, "not busy");
        check(fault == 1'b0, "no fault");

        repeat (5) @(posedge clk);
        $display("TB_P10_MEAN6: %0s checks=%0d errors=%0d",
                 (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end
    initial begin #2_000_000; $display("TB_P10_MEAN6: FAIL timeout"); $finish; end
endmodule
