`timescale 1ns/1ps
// Expected runner status: PASS.  The helper model lives in tb_st_helper_model.v, which must not be run as a TB.
module tb_st_uses_helper;
    reg  [7:0] a;
    wire [7:0] y;
    integer checks = 0, errors = 0;
    st_helper_model u (.a(a), .y(y));
    initial begin
        a = 8'h0F; #1; checks = checks + 1; if (y !== 8'hF0) errors = errors + 1;
        a = 8'hAA; #1; checks = checks + 1; if (y !== 8'h55) errors = errors + 1;
        $display("TB_ST_HELPER: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end
endmodule
