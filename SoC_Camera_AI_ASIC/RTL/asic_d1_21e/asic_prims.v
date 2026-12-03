// =============================================================================
// asic_prims.v - ASIC (Yosys/OpenROAD) behavioural models of Gowin primitives
// used by the EyeInTheSky engine RTL. Copied verbatim into RTL/asic/ by
// scripts/make_asic_rtl.sh; never edited in RTL/asic/.
//
// asic_dpb : model of the Gowin DPB "full64DPB" (1024x16 dual-port, independent
//            clocks, byte-enable writes on ADA[1:0], registered (sync) read,
//            synchronous active-high output reset).  The port list/parameter
//            names are identical to the vendor primitive so the RTL
//            instantiations are unchanged except for the module name.
//
// Semantics implemented (same as src/rtl_p10/eits_p10_sim_prim.v and the vendor
// prim_sim.v reference model):
//   - BLKSELA/BLKSELB compare against BLK_SEL_0/1; mismatch disables the port.
//   - CEA/CEB gate the whole port (write and read-register update).
//   - WREA/WREB write DIA/DIB into the word addressed by ADA/ADB.
//   - ADA[1:0] / ADB[1:0] are the per-byte write enables (bit1 = high byte,
//     bit0 = low byte); the array row is ADA[13:4].
//   - OCEA/OCEB gate the output register; the read returns the word present at
//     the clock edge (read-during-write returns the old word).
//   - RESETA/RESETB are synchronous and clear the output register only; they
//     never clear array contents (matches the vendor model and the RTL
//     contract "reset aborts validity, never memory contents").
//
// ASIC_MEMORY strategy knob: DEPTH is a parameter so a tier can trade real
// memory depth for flip-flops (see designs/<tier>/config.mk:
// VERILOG_DEFINES = -DASIC_DPB_DEPTH=<n>).  Row addressing is fixed to the
// vendor layout ADA[13:4]; a reduced DEPTH therefore aliases the upper row
// bits, exactly like a smaller RAM built from the same address field.
// The array is shared by both ports (true dual-port RAM).  With byte enables on
// both ports Yosys sees four narrow write ports; memory_map supports that and
// expands each word to (write mux + DFF), which is what an ASIC built without
// SRAM macros would have to do anyway.
// =============================================================================

`ifndef ASIC_DPB_DEPTH
`define ASIC_DPB_DEPTH 1024
`endif

module asic_dpb (
    DOA, DOB, DIA, DIB, BLKSELA, BLKSELB, ADA, ADB,
    WREA, WREB, CLKA, CLKB, CEA, CEB, OCEA, OCEB, RESETA, RESETB
);
    parameter READ_MODE0  = 1'b0;
    parameter READ_MODE1  = 1'b0;
    parameter WRITE_MODE0 = 2'b00;
    parameter WRITE_MODE1 = 2'b00;
    parameter BIT_WIDTH_0 = 16;
    parameter BIT_WIDTH_1 = 16;
    parameter BLK_SEL_0   = 3'b000;
    parameter BLK_SEL_1   = 3'b000;
    parameter RESET_MODE  = "SYNC";
    parameter DEPTH       = `ASIC_DPB_DEPTH;

    input  wire        CLKA, CEA, CLKB, CEB;
    input  wire        OCEA, OCEB;
    input  wire        RESETA, RESETB;
    input  wire        WREA, WREB;
    input  wire [13:0] ADA, ADB;
    input  wire [2:0]  BLKSELA, BLKSELB;
    input  wire [15:0] DIA, DIB;
    output wire [15:0] DOA, DOB;

    localparam integer AWD = (DEPTH > 1) ? $clog2(DEPTH) : 1;

    wire port_a = CEA && (BLKSELA == BLK_SEL_0);
    wire port_b = CEB && (BLKSELB == BLK_SEL_1);

    wire [AWD-1:0] row_a = ADA[4 +: AWD];
    wire [AWD-1:0] row_b = ADB[4 +: AWD];

    // ONE shared array: the vendor DPB is a true dual-port RAM, port B must
    // observe the words written by port A (and vice versa).
    reg [15:0] mem [0:DEPTH-1];

    reg [15:0] doa_q, dob_q;
    assign DOA = doa_q;
    assign DOB = dob_q;

    always @(posedge CLKA) begin
        if (RESETA) begin
            doa_q <= 16'd0;
        end else if (port_a) begin
            if (WREA) begin
                if (ADA[1]) mem[row_a][15:8] <= DIA[15:8];
                if (ADA[0]) mem[row_a][7:0] <= DIA[7:0];
            end
            if (OCEA) doa_q <= mem[row_a];
        end
    end

    always @(posedge CLKB) begin
        if (RESETB) begin
            dob_q <= 16'd0;
        end else if (port_b) begin
            if (WREB) begin
                if (ADB[1]) mem[row_b][15:8] <= DIB[15:8];
                if (ADB[0]) mem[row_b][7:0] <= DIB[7:0];
            end
            if (OCEB) dob_q <= mem[row_b];
        end
    end
endmodule

// =============================================================================
// asic_sp : model of the Gowin SP "512x32" single-port BSRAM.
// Semantics (same as src/rtl_p10/eits_p10_sim_prim.v / vendor prim_sim.v):
//   - BLKSEL compares against BLK_SEL; mismatch disables the port.
//   - CE gates write and read-register update.
//   - WRE writes DI into the word addressed by AD[13:5]; OCE gates the output
//     register; RESET is synchronous and clears only the output register.
//   - read-during-write returns the old word (read before write).
// DEPTH is the same ASIC memory knob as asic_dpb (ASIC_SP_DEPTH).
// =============================================================================

`ifndef ASIC_SP_DEPTH
`define ASIC_SP_DEPTH 512
`endif

module asic_sp (
    DO, DI, BLKSEL, AD, WRE, CLK, CE, OCE, RESET
);
    parameter READ_MODE  = 1'b0;
    parameter WRITE_MODE = 2'b00;
    parameter BIT_WIDTH  = 32;
    parameter BLK_SEL    = 3'b000;
    parameter RESET_MODE = "SYNC";
    parameter DEPTH      = `ASIC_SP_DEPTH;

    input  wire        CLK, CE, OCE;
    input  wire        RESET;
    input  wire        WRE;
    input  wire [13:0] AD;
    input  wire [2:0]  BLKSEL;
    input  wire [31:0] DI;
    output wire [31:0] DO;

    localparam integer AWD = (DEPTH > 1) ? $clog2(DEPTH) : 1;
    wire [AWD-1:0] row = AD[5 +: AWD];
    wire ce = CE && (BLKSEL == BLK_SEL);

    reg [31:0] mem [0:DEPTH-1];
    reg [31:0] do_q;
    assign DO = do_q;

    always @(posedge CLK) begin
        if (RESET) begin
            do_q <= 32'd0;
        end else if (ce) begin
            if (WRE) mem[row] <= DI;
            if (OCE) do_q <= mem[row];
        end
    end
endmodule


// =============================================================================
// asic_sdpb : model of Gowin SDPB "512x32" simple dual-port BSRAM (Port A write
// with 4 byte-enables ADA[3:0], Port B read). Used by d1_21e eits_p10_output_store.
// =============================================================================
`ifndef ASIC_SDPB_DEPTH
`define ASIC_SDPB_DEPTH 512
`endif

module asic_sdpb (
    DO, DI, BLKSELA, BLKSELB, ADA, ADB, CLKA, CLKB, CEA, CEB, OCE, RESET
);
    parameter READ_MODE   = 1'b0;
    parameter BIT_WIDTH_0 = 32;
    parameter BIT_WIDTH_1 = 32;
    parameter BLK_SEL_0   = 3'b000;
    parameter BLK_SEL_1   = 3'b000;
    parameter RESET_MODE  = "SYNC";
    parameter DEPTH       = `ASIC_SDPB_DEPTH;

    input  wire        CLKA, CLKB, CEA, CEB, OCE, RESET;
    input  wire [2:0]  BLKSELA, BLKSELB;
    input  wire [13:0] ADA, ADB;
    input  wire [31:0] DI;
    output wire [31:0] DO;

    localparam integer AWD = (DEPTH > 1) ? $clog2(DEPTH) : 1;
    wire [AWD-1:0] row_a = ADA[5 +: AWD];
    wire [AWD-1:0] row_b = ADB[5 +: AWD];
    wire en_a = CEA && (BLKSELA == BLK_SEL_0);
    wire en_b = CEB && (BLKSELB == BLK_SEL_1);

    reg [31:0] mem [0:DEPTH-1];
    reg [31:0] do_q;
    assign DO = do_q;

    always @(posedge CLKA) begin
        if (en_a) begin
            if (ADA[0]) mem[row_a][7:0]   <= DI[7:0];
            if (ADA[1]) mem[row_a][15:8]  <= DI[15:8];
            if (ADA[2]) mem[row_a][23:16] <= DI[23:16];
            if (ADA[3]) mem[row_a][31:24] <= DI[31:24];
        end
    end

    always @(posedge CLKB) begin
        if (RESET) begin
            do_q <= 32'd0;
        end else if (en_b && OCE) begin
            do_q <= mem[row_b];
        end
    end
endmodule
