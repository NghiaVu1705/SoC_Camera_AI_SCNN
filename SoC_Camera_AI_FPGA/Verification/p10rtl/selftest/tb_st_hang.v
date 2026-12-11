`timescale 1ns/1ps
// Expected runner status: TIMEOUT (never finishes; deliberately not listed in the synthetic tb.f).
module tb_st_hang;
    reg clk = 0;
    always #5 clk = ~clk;
    initial begin
        $display("TB_ST_HANG: started");
    end
endmodule
