// Independent P8-06 UP2X TB (DV-owned): nearest 2x2, row/col/last and
// backpressure. Width/height are runtime inputs, so the TB runs 5x3, 8x6, 1x1.
`timescale 1ns/1ps
module tb_p10_up2x;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    integer checks = 0, errors = 0;
    task check(input cond, input [1023:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("TB_P10_UP2X: MISMATCH %0s", msg);
            end
        end
    endtask

    reg [9:0] width = 0, height = 0;
    reg in_valid = 0, in_last = 0;
    wire in_ready;
    reg [7:0] in_data = 0;
    wire out_valid;
    reg out_ready = 1;
    wire [31:0] out_data;
    wire [9:0] out_row, out_col;
    wire out_last;

    eits_p10_upsample2x u_dut (
        .clk(clk), .rst_n(rst_n), .width(width), .height(height),
        .in_valid(in_valid), .in_ready(in_ready), .in_data(in_data),
        .in_last(in_last), .out_valid(out_valid), .out_ready(out_ready),
        .out_data(out_data), .out_row(out_row), .out_col(out_col),
        .out_last(out_last));

    task reset_dut;
        begin
            @(negedge clk); rst_n = 0; in_valid = 0; out_ready = 1;
            repeat (2) @(posedge clk);
            @(negedge clk); rst_n = 1;
            repeat (2) @(posedge clk);
        end
    endtask

    task run_case(input [9:0] w, input [9:0] h);
        integer i, n;
        reg [7:0] d;
        begin
            reset_dut();
            width = w; height = h;
            n = 0;
            for (i = 0; i < w * h; i = i + 1) begin
                d = (i * 37 + 11) & 8'hFF;
                @(negedge clk);
                in_valid = 1; in_data = d; in_last = ((i % w) == (w - 1));
                while (!in_ready) @(negedge clk);
                @(posedge clk);
                @(negedge clk); in_valid = 0;
                // one registered output per accepted input
                check(out_valid === 1'b1, "UP2X output valid");
                check(out_data === {4{d}}, "UP2X data replicate");
                check(out_row === (2 * (i / w)), "UP2X row");
                check(out_col === (2 * (i % w)), "UP2X col");
                check(out_last === (i == (w * h - 1)), "UP2X last");
                @(posedge clk);
                n = n + 1;
            end
            check(n == w * h, "UP2X output count");
        end
    endtask

    initial begin
        repeat (4) @(posedge clk); rst_n = 1; repeat (2) @(posedge clk);
        run_case(10'd5, 10'd3);
        run_case(10'd8, 10'd6);
        run_case(10'd1, 10'd1);

        // backpressure: output holds while out_ready=0
        reset_dut();
        width = 10'd2; height = 10'd2;
        @(negedge clk); out_ready = 0;
        in_valid = 1; in_data = 8'hA5; in_last = 0;
        @(posedge clk);
        @(negedge clk); in_valid = 0;
        repeat (3) @(posedge clk);
        check(out_valid === 1'b1, "UP2X backpressure valid");
        check(out_data === 32'hA5A5_A5A5, "UP2X backpressure data");
        check(out_row === 10'd0 && out_col === 10'd0, "UP2X backpressure row/col");
        @(negedge clk); out_ready = 1;
        @(posedge clk);

        repeat (4) @(posedge clk);
        if (errors == 0) $display("TB_P10_UP2X: PASS checks=%0d errors=0", checks);
        else $display("TB_P10_UP2X: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #2000000; $display("TB_P10_UP2X: FAIL watchdog"); $fatal(1); end
endmodule
