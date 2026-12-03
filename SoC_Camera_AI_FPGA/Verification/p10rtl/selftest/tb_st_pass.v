`timescale 1ns/1ps
// Expected runner status: PASS (checks=3).
module tb_st_pass;
    reg clk = 0;
    always #5 clk = ~clk;
    reg  [7:0] a;
    wire [7:0] y;
    integer checks = 0, errors = 0;
    st_dut u (.clk(clk), .a(a), .y(y));
    initial begin
        a = 8'd5;   @(posedge clk); @(posedge clk); #1;
        checks = checks + 1; if (y !== 8'd6)  errors = errors + 1;
        a = 8'd9;   @(posedge clk); @(posedge clk); #1;
        checks = checks + 1; if (y !== 8'd10) errors = errors + 1;
        a = 8'hFF;  @(posedge clk); @(posedge clk); #1;
        checks = checks + 1; if (y !== 8'd0)  errors = errors + 1;
        $display("TB_ST_PASS: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end
endmodule
