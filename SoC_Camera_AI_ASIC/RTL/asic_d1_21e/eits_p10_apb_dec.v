// eits_p10_apb_dec - ENGINE-slot APB decoder (design contract S5.1 / S5.2, WP-REGS).
//
// Sits between eits_apb_cdc (the APB master, neural_clk, 12-bit offset inside the ENGINE slot 0xE800_0000) and the
// slaves of the engine island.  It decodes paddr[11:6] (64-byte granules) into one PSEL per slave, registers the block
// select in the SETUP cycle (psel & ~penable) and multiplexes PRDATA / PREADY / PSLVERR of the slaves with that
// registered select (one-hot AND-OR, a mux select that does not depend on the live address in the ACCESS cycle).
//
//   0x000..0x0FF  csr   ENGINE CSR (inside eits_engine_top_full, paddr[11:8] == 0; the CSR receives the full paddr)
//   0x100..0x1FF  pre   PRE_* of eits_p10_preprocess (paddr[7:0]; 0x100..0x147 defined, the rest reads 0 there)
//   0x200..0x23F  --    DMA table: ABSENT (HAS_DMA = 0, D-01): reads 0, writes ignored, no PSEL
//   0x240..0x27F  camr  eits_p10_regs_camr
//   0x280..0x2BF  outr  eits_p10_regs_outr
//   0x2C0..0x2FF  traf  eits_p10_regs_traf
//   0x300..0x33F  ddrx  eits_p10_regs_ddrx
//   0x340..0x37F  irqx  eits_p10_regs_irqx
//   0x380..0xFFF  --    reserved: reads 0, writes ignored, pslverr 0
//
// The decoder is purely combinational for the PSEL outputs (psel & address decode, valid in the SETUP and the ACCESS
// cycle: paddr is held by the master for the whole transfer) and registered only for the read return path.  Writes act
// in the slaves in the cycle psel & penable & pwrite.  penable / pwrite / paddr / pwdata are NOT re-driven: the
// island wires the same nets of the APB master to every slave (the slaves only react while their own PSEL is high).
// Unmapped reads return 0, PREADY = 1, PSLVERR = 0 (S5.2: no block ever inserts a wait state or signals an error; the
// PREADY/PSLVERR inputs of all slaves are still multiplexed, so a slave that stretches the access would be honoured).
// One clock domain (neural_clk), synchronous reset.
module eits_p10_apb_dec (
    input  wire        clk,
    input  wire        rst_n,

    // upstream APB (eits_apb_cdc, destination side)
    input  wire        psel,
    input  wire        penable,
    input  wire [11:0] paddr,
    output wire [31:0] prdata,
    output wire        pready,
    output wire        pslverr,

    // downstream PSEL (one per slave)
    output wire        csr_psel,
    output wire        pre_psel,
    output wire        camr_psel,
    output wire        outr_psel,
    output wire        traf_psel,
    output wire        ddrx_psel,
    output wire        irqx_psel,

    // downstream returns
    input  wire [31:0] csr_prdata,
    input  wire        csr_pready,
    input  wire        csr_pslverr,
    input  wire [31:0] pre_prdata,
    input  wire        pre_pready,
    input  wire        pre_pslverr,
    input  wire [31:0] camr_prdata,
    input  wire        camr_pready,
    input  wire        camr_pslverr,
    input  wire [31:0] outr_prdata,
    input  wire        outr_pready,
    input  wire        outr_pslverr,
    input  wire [31:0] traf_prdata,
    input  wire        traf_pready,
    input  wire        traf_pslverr,
    input  wire [31:0] ddrx_prdata,
    input  wire        ddrx_pready,
    input  wire        ddrx_pslverr,
    input  wire [31:0] irqx_prdata,
    input  wire        irqx_pready,
    input  wire        irqx_pslverr
);
    // ---------------------------------------------------------------- block decode (64-byte granules)
    wire [5:0] gran = paddr[11:6];
    wire d_csr  = (paddr[11:8] == 4'h0);                 // granules 0..3
    wire d_pre  = (paddr[11:8] == 4'h1);                 // granules 4..7
    wire d_camr = (gran == 6'd9);                        // 0x240
    wire d_outr = (gran == 6'd10);                       // 0x280
    wire d_traf = (gran == 6'd11);                       // 0x2C0
    wire d_ddrx = (gran == 6'd12);                       // 0x300
    wire d_irqx = (gran == 6'd13);                       // 0x340
    // granule 8 (0x200..0x23F, DMA table) and granules 14.. (0x380..0xFFF) select nothing

    assign csr_psel  = psel & d_csr;
    assign pre_psel  = psel & d_pre;
    assign camr_psel = psel & d_camr;
    assign outr_psel = psel & d_outr;
    assign traf_psel = psel & d_traf;
    assign ddrx_psel = psel & d_ddrx;
    assign irqx_psel = psel & d_irqx;

    // ---------------------------------------------------------------- registered select (SETUP phase)
    reg [6:0] sel_q;                                      // {irqx, ddrx, traf, outr, camr, pre, csr}
    always @(posedge clk) begin
        if (!rst_n) begin
            sel_q <= 7'd0;
        end else if (psel && !penable) begin
            sel_q <= {d_irqx, d_ddrx, d_traf, d_outr, d_camr, d_pre, d_csr};
        end
    end

    // ---------------------------------------------------------------- return multiplexers (one-hot AND-OR)
    assign prdata = ({32{sel_q[0]}} & csr_prdata)  | ({32{sel_q[1]}} & pre_prdata)  |
                    ({32{sel_q[2]}} & camr_prdata) | ({32{sel_q[3]}} & outr_prdata) |
                    ({32{sel_q[4]}} & traf_prdata) | ({32{sel_q[5]}} & ddrx_prdata) |
                    ({32{sel_q[6]}} & irqx_prdata);

    // a selected slave that is not ready stretches the access; an unmapped address is always ready
    assign pready  = ~(|(sel_q & ~{irqx_pready, ddrx_pready, traf_pready, outr_pready,
                                   camr_pready, pre_pready, csr_pready}));
    assign pslverr = |(sel_q & {irqx_pslverr, ddrx_pslverr, traf_pslverr, outr_pslverr,
                                camr_pslverr, pre_pslverr, csr_pslverr});

    // the decode granule is paddr[11:6]; the byte offset inside the block is decoded by the slaves
    wire _unused_ok = &{1'b0, paddr[5:0]};
endmodule
