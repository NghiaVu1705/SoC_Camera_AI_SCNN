`timescale 1ns/1ps
// Expected runner status: COMPILE_FAIL (syntax error on purpose).
module tb_st_compile_err;
    initial begin
        $display("TB_ST_CE: PASS checks=1 errors=0")
        $finish;
    end
endmodule
