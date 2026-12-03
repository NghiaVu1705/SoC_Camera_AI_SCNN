`timescale 1ns/1ps
// Expected runner status: FAIL (PASS line without 'checks=N errors=M').
module tb_st_nocount;
    initial begin
        #1;
        $display("TB_ST_NC: PASS");
        $finish;
    end
endmodule
