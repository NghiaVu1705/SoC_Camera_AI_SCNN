// eits_p10_sim_prim - simulation-only models of the two Gowin BSRAM primitives that the P10 top closure needs
// (DPB 1024x16 dual-port and SP 512x32 single-port), written so that the top-level elaboration / lint closure is
// self-contained without the vendor library.
//
// AUTHORITY: for functional simulation the Gowin file <IDE>/simlib/gw5a/prim_sim.v is the reference model and the
// engine testbenches append it (run_engine_smoke.sh, run_p10_tb.sh, ...).  This file exists because the P10 top
// elaboration and Verilator lint scripts resolve a module closure from src/ only; it is NEVER read by the synthesis
// filelists (rtl.f / engine.f list files explicitly) and its DPB/SP definitions must not be mixed with prim_sim.v in
// one compilation unit.  Semantics implemented: bypass read, normal write, SP retains its registered output on write edges,
// DPB byte enables on ADA[1:0] (bit1 = high byte, bit0 = low byte, exactly as prim_sim.v), synchronous reset of the
// output register.  Only the parameterisations used by the EITS canonical blocks are modelled (DPB BIT_WIDTH 16,
// SP BIT_WIDTH 32); INIT_RAM_* contents are not modelled (they are all zero in the EITS instantiations).

// --------------------------------------------------------------------------------------------------------------- DPB
// The parameter set mirrors the vendor primitive so existing instantiations keep working; only the 16-bit bypass-read
// configuration is modelled.  Address bits below the word boundary are the byte enables (ADA[1:0]) or unused.
/* verilator lint_off UNUSEDPARAM */
/* verilator lint_off UNUSEDSIGNAL */
module DPB (DOA, DOB, DIA, DIB, BLKSELA, BLKSELB, ADA, ADB, WREA, WREB, CLKA, CLKB, CEA, CEB, OCEA, OCEB, RESETA, RESETB);
    parameter READ_MODE0 = 1'b0;
    parameter READ_MODE1 = 1'b0;
    parameter WRITE_MODE0 = 2'b00;
    parameter WRITE_MODE1 = 2'b00;
    parameter BIT_WIDTH_0 = 16;
    parameter BIT_WIDTH_1 = 16;
    parameter BLK_SEL_0 = 3'b000;
    parameter BLK_SEL_1 = 3'b000;
    parameter RESET_MODE = "SYNC";

    input  wire        CLKA, CEA, CLKB, CEB;
    input  wire        OCEA, OCEB;
    input  wire        RESETA, RESETB;
    input  wire        WREA, WREB;
    input  wire [13:0] ADA, ADB;
    input  wire [2:0]  BLKSELA, BLKSELB;
    input  wire [15:0] DIA, DIB;
    output wire [15:0] DOA, DOB;

    (* syn_ramstyle = "block_ram" *) reg [15:0] mem [0:1023];
    reg [15:0] doa_q, dob_q;
    assign DOA = doa_q;
    assign DOB = dob_q;

    wire cea = CEA && (BLKSELA == BLK_SEL_0);
    wire ceb = CEB && (BLKSELB == BLK_SEL_1);

    always @(posedge CLKA) begin
        if (RESETA) begin
            doa_q <= 16'd0;
        end else if (cea) begin
            if (WREA) begin
                if (ADA[1]) mem[ADA[13:4]][15:8] <= DIA[15:8];
                if (ADA[0]) mem[ADA[13:4]][7:0]  <= DIA[7:0];
            end
            if (OCEA) doa_q <= mem[ADA[13:4]];
        end
    end

    always @(posedge CLKB) begin
        if (RESETB) begin
            dob_q <= 16'd0;
        end else if (ceb) begin
            if (WREB) begin
                if (ADB[1]) mem[ADB[13:4]][15:8] <= DIB[15:8];
                if (ADB[0]) mem[ADB[13:4]][7:0]  <= DIB[7:0];
            end
            if (OCEB) dob_q <= mem[ADB[13:4]];
        end
    end
endmodule
/* verilator lint_on UNUSEDSIGNAL */
/* verilator lint_on UNUSEDPARAM */

// ---------------------------------------------------------------------------------------------------------------- SP
/* verilator lint_off UNUSEDPARAM */
/* verilator lint_off UNUSEDSIGNAL */
module SP (DO, DI, BLKSEL, AD, WRE, CLK, CE, OCE, RESET);
    parameter READ_MODE = 1'b0;
    parameter WRITE_MODE = 2'b00;
    parameter BIT_WIDTH = 32;
    parameter BLK_SEL = 3'b000;
    parameter RESET_MODE = "SYNC";

    input  wire        CLK, CE, OCE;
    input  wire        RESET;
    input  wire        WRE;
    input  wire [13:0] AD;
    input  wire [2:0]  BLKSEL;
    input  wire [31:0] DI;
    output wire [31:0] DO;

    (* syn_ramstyle = "block_ram" *) reg [31:0] mem [0:511];
    reg [31:0] do_q;
    assign DO = do_q;
    wire ce = CE && (BLKSEL == BLK_SEL);

    always @(posedge CLK) begin
        if (RESET) begin
            do_q <= 32'd0;
        end else if (ce) begin
            if (WRE) begin
                // The low four address pins are byte-write enables in x32 mode.
                // WRITE_MODE 00 holds the previous bypass output on a write.
                if (AD[0]) mem[AD[13:5]][7:0]   <= DI[7:0];
                if (AD[1]) mem[AD[13:5]][15:8]  <= DI[15:8];
                if (AD[2]) mem[AD[13:5]][23:16] <= DI[23:16];
                if (AD[3]) mem[AD[13:5]][31:24] <= DI[31:24];
            end else do_q <= mem[AD[13:5]];
        end
    end
endmodule
/* verilator lint_on UNUSEDSIGNAL */
/* verilator lint_on UNUSEDPARAM */

// -------------------------------------------------------------------------------------------------------------- SDPB
/* verilator lint_off UNUSEDPARAM */
/* verilator lint_off UNUSEDSIGNAL */
module SDPB (DO, DI, BLKSELA, BLKSELB, ADA, ADB, CLKA, CLKB, CEA, CEB, OCE, RESET);
    parameter READ_MODE = 1'b0;
    parameter BIT_WIDTH_0 = 32;
    parameter BIT_WIDTH_1 = 32;
    parameter BLK_SEL_0 = 3'b000;
    parameter BLK_SEL_1 = 3'b000;
    parameter RESET_MODE = "SYNC";

    input  wire        CLKA, CEA, CLKB, CEB;
    input  wire        OCE;
    input  wire        RESET;
    input  wire [13:0] ADA, ADB;
    input  wire [2:0]  BLKSELA, BLKSELB;
    input  wire [31:0] DI;
    output wire [31:0] DO;

    (* syn_ramstyle = "block_ram" *) reg [31:0] mem [0:511];
    reg [31:0] do_q;
    assign DO = do_q;

    wire cea = CEA && (BLKSELA == BLK_SEL_0);
    wire ceb = CEB && (BLKSELB == BLK_SEL_1);

    always @(posedge CLKA) begin
        if (cea) begin
            if (ADA[0]) mem[ADA[13:5]][7:0]   <= DI[7:0];
            if (ADA[1]) mem[ADA[13:5]][15:8]  <= DI[15:8];
            if (ADA[2]) mem[ADA[13:5]][23:16] <= DI[23:16];
            if (ADA[3]) mem[ADA[13:5]][31:24] <= DI[31:24];
        end
    end

    always @(posedge CLKB) begin
        if (RESET) begin
            do_q <= 32'd0;
        end else if (ceb) begin
            if (OCE) do_q <= mem[ADB[13:5]];
        end
    end
endmodule

// --------------------------------------------------------------------------------------------------------------- MULTADDALU12X12
// Minimal behavioral model for self-contained top elaboration/simulation (bypass inputs, registered PREG0/PREG1,
// registered OREG). Vendor simulation uses $GOWIN/simlib/gw5a/prim_sim.v instead.
module MULTADDALU12X12 (DOUT, CASO, A0, B0, A1, B1, CASI, ACCSEL, CASISEL, ADDSUB, CLK, CE, RESET);
    parameter A0REG_CLK = "BYPASS";
    parameter A0REG_CE = "CE0";
    parameter A0REG_RESET = "RESET0";
    parameter A1REG_CLK = "BYPASS";
    parameter A1REG_CE = "CE0";
    parameter A1REG_RESET = "RESET0";
    parameter B0REG_CLK = "BYPASS";
    parameter B0REG_CE = "CE0";
    parameter B0REG_RESET = "RESET0";
    parameter B1REG_CLK = "BYPASS";
    parameter B1REG_CE = "CE0";
    parameter B1REG_RESET = "RESET0";
    parameter ACCSEL_IREG_CLK = "BYPASS";
    parameter ACCSEL_IREG_CE = "CE0";
    parameter ACCSEL_IREG_RESET = "RESET0";
    parameter CASISEL_IREG_CLK = "BYPASS";
    parameter CASISEL_IREG_CE = "CE0";
    parameter CASISEL_IREG_RESET = "RESET0";
    parameter ADDSUB0_IREG_CLK = "BYPASS";
    parameter ADDSUB0_IREG_CE = "CE0";
    parameter ADDSUB0_IREG_RESET = "RESET0";
    parameter ADDSUB1_IREG_CLK = "BYPASS";
    parameter ADDSUB1_IREG_CE = "CE0";
    parameter ADDSUB1_IREG_RESET = "RESET0";
    parameter PREG0_CLK = "BYPASS";
    parameter PREG0_CE = "CE0";
    parameter PREG0_RESET = "RESET0";
    parameter PREG1_CLK = "BYPASS";
    parameter PREG1_CE = "CE0";
    parameter PREG1_RESET = "RESET0";
    parameter FB_PREG_EN = "FALSE";
    parameter ACCSEL_PREG_CLK = "BYPASS";
    parameter ACCSEL_PREG_CE = "CE0";
    parameter ACCSEL_PREG_RESET = "RESET0";
    parameter CASISEL_PREG_CLK = "BYPASS";
    parameter CASISEL_PREG_CE = "CE0";
    parameter CASISEL_PREG_RESET = "RESET0";
    parameter ADDSUB0_PREG_CLK = "BYPASS";
    parameter ADDSUB0_PREG_CE = "CE0";
    parameter ADDSUB0_PREG_RESET = "RESET0";
    parameter ADDSUB1_PREG_CLK = "BYPASS";
    parameter ADDSUB1_PREG_CE = "CE0";
    parameter ADDSUB1_PREG_RESET = "RESET0";
    parameter OREG_CLK = "BYPASS";
    parameter OREG_CE = "CE0";
    parameter OREG_RESET = "RESET0";
    parameter MULT_RESET_MODE = "SYNC";
    parameter PRE_LOAD = 48'h000000000000;
    parameter DYN_ADD_SUB_0 = "FALSE";
    parameter ADD_SUB_0 = 1'b0;
    parameter DYN_ADD_SUB_1 = "FALSE";
    parameter ADD_SUB_1 = 1'b0;
    parameter DYN_CASI_SEL = "FALSE";
    parameter CASI_SEL = 1'b0;
    parameter DYN_ACC_SEL = "FALSE";
    parameter ACC_SEL = 1'b0;

    output [47:0] DOUT, CASO;
    input  [11:0] A0, B0, A1, B1;
    input  [47:0] CASI;
    input         ACCSEL, CASISEL;
    input  [1:0]  ADDSUB, CLK, CE, RESET;

    wire signed [23:0] mult0_w = $signed(A0) * $signed(B0);
    wire signed [23:0] mult1_w = $signed(A1) * $signed(B1);
    reg  signed [23:0] p0_q = 24'sd0, p1_q = 24'sd0;
    reg  signed [47:0] o_q  = 48'sd0;

    wire p0_ce  = (PREG0_CE  == "CE1")  ? CE[1]  : CE[0];
    wire p0_rst = (PREG0_RESET == "RESET1") ? RESET[1] : RESET[0];
    wire p1_ce  = (PREG1_CE  == "CE1")  ? CE[1]  : CE[0];
    wire p1_rst = (PREG1_RESET == "RESET1") ? RESET[1] : RESET[0];
    wire o_ce   = (OREG_CE  == "CE1")  ? CE[1]  : CE[0];
    wire o_rst  = (OREG_RESET == "RESET1") ? RESET[1] : RESET[0];

    always @(posedge CLK[0]) begin
        if (p0_rst) p0_q <= 24'sd0;
        else if (p0_ce) p0_q <= mult0_w;
    end
    always @(posedge CLK[0]) begin
        if (p1_rst) p1_q <= 24'sd0;
        else if (p1_ce) p1_q <= mult1_w;
    end

    wire signed [23:0] p0_w = (PREG0_CLK == "BYPASS") ? mult0_w : p0_q;
    wire signed [23:0] p1_w = (PREG1_CLK == "BYPASS") ? mult1_w : p1_q;
    wire signed [47:0] sum_w = {{24{p0_w[23]}}, p0_w} + {{24{p1_w[23]}}, p1_w};

    always @(posedge CLK[0]) begin
        if (o_rst) o_q <= 48'sd0;
        else if (o_ce) o_q <= sum_w;
    end

    assign DOUT = (OREG_CLK == "BYPASS") ? sum_w : o_q;
    assign CASO = DOUT;
endmodule
/* verilator lint_on UNUSEDSIGNAL */
/* verilator lint_on UNUSEDPARAM */
