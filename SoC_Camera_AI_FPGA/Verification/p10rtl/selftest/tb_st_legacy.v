`timescale 1ns/1ps
// Expected runner status: PASS.  Old-style TB: the vector directory is a parameter whose default
// does not exist; the runner must override it (-P) because the source declares 'parameter SRCDIR'.
module tb_st_legacy;
    parameter SRCDIR = "/nonexistent_p10rtl_selftest";
    reg [1023:0] path;
    reg [63:0] m [0:0];
    initial begin
        $sformat(path, "%s/x.hex", SRCDIR);
        $readmemh(path, m);
        if (m[0] === 64'h1)
            $display("TB_ST_LEGACY: PASS checks=1 errors=0");
        else
            $display("TB_ST_LEGACY: FAIL checks=1 errors=1");
        $finish;
    end
endmodule
