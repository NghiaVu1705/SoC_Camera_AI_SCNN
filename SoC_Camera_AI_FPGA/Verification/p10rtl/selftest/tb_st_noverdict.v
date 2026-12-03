`timescale 1ns/1ps
// Expected runner status: NO_VERDICT (finishes without a verdict line).
module tb_st_noverdict;
    initial begin
        #1;
        $display("nothing to see here");
        $finish;
    end
endmodule
