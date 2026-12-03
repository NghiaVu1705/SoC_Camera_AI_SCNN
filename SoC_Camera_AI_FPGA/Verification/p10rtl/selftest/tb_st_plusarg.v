`timescale 1ns/1ps
// Expected runner status: PASS.  The runner must hand over +HEXDIR (directory with x.hex).
module tb_st_plusarg;
    string hexdir;
    reg [63:0] m [0:0];
    initial begin
        if (!$value$plusargs("HEXDIR=%s", hexdir)) begin
            $display("TB_ST_PLUSARG: FAIL missing +HEXDIR");
            $fatal(1, "missing +HEXDIR");
        end
        $readmemh({hexdir, "/x.hex"}, m);
        if (m[0] === 64'h1)
            $display("TB_ST_PLUSARG: PASS checks=1 errors=0");
        else
            $display("TB_ST_PLUSARG: FAIL checks=1 errors=1");
        $finish;
    end
endmodule
