`timescale 1ns/1ps
// Expected runner status: PASS.  Needs the vendor BSRAM model: the runner must add prim_sim.v on demand
// (GSR instance in the TB top, as every BSRAM TB of the project does).
module tb_st_prim;
    reg clk = 0;
    always #5 clk = ~clk;
    GSR GSR (.GSRI(1'b1));
    reg  [13:0] ada;
    reg  [15:0] dia;
    reg         wrea;
    wire [15:0] doa, dob;
    integer checks = 0, errors = 0;
    DPB #(.BIT_WIDTH_0(16), .BIT_WIDTH_1(16)) u_ram (
        .DOA(doa), .DOB(dob), .DIA(dia), .DIB(16'h0), .BLKSELA(3'b000), .BLKSELB(3'b000),
        .ADA(ada), .ADB(14'd0), .WREA(wrea), .WREB(1'b0), .CLKA(clk), .CLKB(clk),
        .CEA(1'b1), .CEB(1'b1), .OCEA(1'b1), .OCEB(1'b1), .RESETA(1'b0), .RESETB(1'b0));
    initial begin
        // ADA[1:0] are the byte enables of the x16 port: 2'b11 writes both bytes (the retired sim/DPB.v ignored them)
        ada = 14'd3; dia = 16'hA55A; wrea = 1'b1;
        @(posedge clk); #1; wrea = 1'b0;
        @(posedge clk); @(posedge clk); #1;
        checks = checks + 1; if (doa !== 16'hA55A) errors = errors + 1;
        $display("TB_ST_PRIM: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end
endmodule
