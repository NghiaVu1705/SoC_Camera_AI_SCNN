`timescale 1ns/1ps
module tb_eits_p10_upsample2x;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    integer checks = 0, errors = 0;
    task check(input cond, input [255:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; $display("FAIL: %0s t=%0t", msg, $time); end
        end
    endtask
    reg [9:0] width, height;
    reg in_valid, in_last;
    wire in_ready;
    reg [7:0] in_data;
    wire out_valid;
    reg out_ready;
    wire [31:0] out_data;
    wire [9:0] out_row, out_col;
    wire out_last;

    eits_p10_upsample2x u_dut (
        .clk(clk), .rst_n(rst_n), .width(width), .height(height),
        .in_valid(in_valid), .in_ready(in_ready), .in_data(in_data),
        .in_last(in_last),
        .out_valid(out_valid), .out_ready(out_ready), .out_data(out_data),
        .out_row(out_row), .out_col(out_col), .out_last(out_last)
    );

    integer i;
    initial begin
        width = 10'd3; height = 10'd2;
        in_valid = 0; in_data = 0; in_last = 0; out_ready = 1;
        repeat (5) @(posedge clk); rst_n = 1; repeat (5) @(posedge clk);

        // row 0: pixels 1,2,3 -> blocks at cols 0,2,4
        for (i = 0; i < 3; i = i + 1) begin
            @(negedge clk);
            in_valid = 1; in_data = i + 8'd1; in_last = (i == 2);
            @(posedge clk);
            while (!in_ready) @(posedge clk);
            @(negedge clk);
            in_valid = 0;
            @(posedge clk);
            while (!out_valid) @(posedge clk);
            check(out_data == {4{(i[7:0] + 8'd1)}}, "block data");
            check(out_row == 10'd0, "row 0");
            check(out_col == (i * 2), "col step");
            check(out_last == 1'b0, "not last row");
        end

        // row 1: pixels 4,5,6 -> row 2, last block on last pixel
        for (i = 0; i < 3; i = i + 1) begin
            @(negedge clk);
            in_valid = 1; in_data = i + 8'd4; in_last = (i == 2);
            @(posedge clk);
            while (!in_ready) @(posedge clk);
            @(negedge clk);
            in_valid = 0;
            @(posedge clk);
            while (!out_valid) @(posedge clk);
            check(out_data == {4{(i[7:0] + 8'd4)}}, "row1 block data");
            check(out_row == 10'd2, "row 2");
            check(out_col == (i * 2), "row1 col step");
            if (i == 2) check(out_last == 1'b1, "last block");
            else        check(out_last == 1'b0, "not last block");
        end

        repeat (5) @(posedge clk);
        $display("TB_P10_UP2X: %0s checks=%0d errors=%0d",
                 (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end
    initial begin #1_000_000; $display("TB_P10_UP2X: FAIL timeout"); $finish; end
endmodule
