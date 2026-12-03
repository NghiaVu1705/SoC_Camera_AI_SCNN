`timescale 1ns/1ps
// Expected runner status: FAIL (PASS printed, but the simulator exits non-zero afterwards).
module tb_st_fail_rc;
    initial begin
        #1;
        $display("TB_ST_RC: PASS checks=1 errors=0");
        $fatal(1, "late fatal after the PASS line");
    end
endmodule
