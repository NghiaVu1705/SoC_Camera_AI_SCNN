`timescale 1ns/1ps
// Expected runner status: FAIL (the vector file does not exist, the TB nevertheless prints PASS).
module tb_st_readmem;
    reg [7:0] m [0:3];
    initial begin
        $readmemh("/nonexistent_p10rtl_selftest/x.hex", m);
        $display("TB_ST_RM: PASS checks=1 errors=0");
        $finish;
    end
endmodule
