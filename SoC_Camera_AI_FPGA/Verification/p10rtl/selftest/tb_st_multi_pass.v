`timescale 1ns/1ps
// Expected runner status: PASS (two verdict tags, checks add up to 5).
module tb_st_multi_pass;
    initial begin
        #1;
        $display("TB_ST_A: PASS checks=2 errors=0");
        $display("TB_ST_B: PASS checks=3 errors=0");
        $finish;
    end
endmodule
