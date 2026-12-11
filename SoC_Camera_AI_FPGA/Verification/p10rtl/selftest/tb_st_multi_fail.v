`timescale 1ns/1ps
// Expected runner status: FAIL (one of two verdict tags fails, exit status 0).
module tb_st_multi_fail;
    initial begin
        #1;
        $display("TB_ST_A: PASS checks=2 errors=0");
        $display("TB_ST_B: FAIL checks=3 errors=1");
        $finish;
    end
endmodule
