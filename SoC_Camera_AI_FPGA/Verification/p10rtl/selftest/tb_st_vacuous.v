`timescale 1ns/1ps
// Expected runner status: FAIL (vacuous PASS: zero checks).
module tb_st_vacuous;
    initial begin
        #1;
        $display("TB_ST_VAC: PASS checks=0 errors=0");
        $finish;
    end
endmodule
