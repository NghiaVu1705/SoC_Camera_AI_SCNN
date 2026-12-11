`timescale 1ns/1ps
// Expected runner status: FAIL (verdict FAIL printed, simulator exit status 0).
module tb_st_fail_verdict;
    initial begin
        #1;
        $display("TB_ST_FV: FAIL checks=3 errors=1");
        $finish;
    end
endmodule
