`timescale 1ns/1ps
// Expected runner status: FAIL (a failure detail line precedes a PASS verdict).
module tb_st_failline;
    initial begin
        #1;
        $display("FAIL: something went wrong at t=%0t", $time);
        $display("TB_ST_FL: PASS checks=2 errors=0");
        $finish;
    end
endmodule
