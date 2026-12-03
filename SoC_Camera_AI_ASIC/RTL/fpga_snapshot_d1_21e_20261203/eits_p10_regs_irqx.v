// eits_p10_regs_irqx - IRQX interrupt bring-up register block, ENGINE slot 0x340..0x37F (contract S5.3, S5.5, D-10, D-11).
//
// IRQ_STATUS / IRQ_MASK / plic_irq live in the engine CSR (plic_irq[7:0] = IRQ_STATUS & IRQ_MASK[7:0]); this block adds
//   - IRQX_FORCE: plic_irq_o = plic_irq | FORCE, the 8 levels that the top synchronises (eits_vid_sync1 per bit on
//     exts_hclk) into EXT_INT[7:0] (board bring-up test of the EXT_INT[n] -> PLIC mapping, which is only ASSUMED),
//   - the opt-in "head commit / traffic fault" source of IRQ_STATUS[7]: ext_spool_event = |(CAUSE & EN) (level; the
//     engine CSR detects its rising edge; the spool itself is firmware-owned, CR-P0-13),
//   - the 2-FF synchroniser of the VID shell error (vid_err_in, a level of the exts_hclk domain) into neural_clk:
//     ext_vid_shell for IRQ_STATUS[5] (the level stays until the VID block is cleared).
//
//   off   name   acc  reset  notes
//   0x340 RAW    RO   -      [7:0] plic_irq levels as sent to EXT_INT before FORCE
//   0x344 FORCE  RW   0      [7:0] ORed into the EXT_INT levels
//   0x348 CAUSE  W1C  0      [0] HEAD_COMMIT (head_commit_evt pulse) [1] TRAF_FAULT (rising edge of the traffic fault latch)
//   0x34C EN     RW   0      [1:0]: IRQ_STATUS[7] source = |(CAUSE & EN)
//
// CAUSE bits are sticky in the neural domain; an event in the same cycle as a W1C clear wins.  prdata is a combinational
// function of paddr and the registers; pready = 1, pslverr = 0.
module eits_p10_regs_irqx (
    input  wire        clk,
    input  wire        rst_n,

    // APB slave (eits_p10_apb_dec irqx_psel; paddr = block offset)
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [5:0]  paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
    output wire        pready,
    output wire        pslverr,

    // engine CSR plic_irq (levels after IRQ_MASK) and the forced copy
    input  wire [7:0]  plic_irq,
    output wire [7:0]  plic_irq_o,

    // event sources
    input  wire        head_commit_evt,    // eits_p10_regs_outr
    input  wire        traf_fault,         // eits_p10_traffic fault latch (level)

    // VID shell error: level of the exts_hclk domain (2-FF synchroniser inside)
    input  wire        vid_err_in,

    // interrupt sources for the engine CSR
    output wire        ext_vid_shell,
    output wire        ext_spool_event
);
    localparam [5:0] A_RAW = 6'h00, A_FORCE = 6'h04, A_CAUSE = 6'h08, A_EN = 6'h0C;

    assign pready  = 1'b1;
    assign pslverr = 1'b0;

    // Isolate local paddr decode so synthesis never shares u_csr's paddr LUT across the die
    // on the APB readback path u_cdc/paddr -> u_irqx -> u_apbdec/prdata -> u_cdc/d_rdata.
    (* syn_keep = 1 *) wire [5:0] paddr_loc = paddr;
    wire wr_en    = psel & penable & pwrite;
    wire wr_force = wr_en & (paddr_loc == A_FORCE);
    wire wr_cause = wr_en & (paddr_loc == A_CAUSE);
    wire wr_enreg = wr_en & (paddr_loc == A_EN);

    reg [7:0] force_r;
    reg [1:0] cause_r;
    reg [1:0] en_r;
    reg       fault_q;

    wire [1:0] ev  = {traf_fault & ~fault_q, head_commit_evt};
    wire [1:0] w1c = wr_cause ? pwdata[1:0] : 2'd0;

    always @(posedge clk) begin
        if (!rst_n) begin
            force_r <= 8'd0;
            cause_r <= 2'd0;
            en_r    <= 2'd0;
            fault_q <= traf_fault;
        end else begin
            fault_q <= traf_fault;
            if (wr_force) force_r <= pwdata[7:0];
            if (wr_enreg) en_r    <= pwdata[1:0];
            cause_r <= (cause_r & ~w1c) | ev;           // an event wins over a simultaneous clear
        end
    end

    assign plic_irq_o      = plic_irq | force_r;
    assign ext_spool_event = |(cause_r & en_r);

    // VID shell error level into neural_clk (project two-flop synchroniser)
    eits_vid_sync1 u_vid_sync (.clk(clk), .d(vid_err_in), .q(ext_vid_shell));

    always @(*) begin
        prdata = 32'd0;
        case (paddr_loc)
            A_RAW:   prdata = {24'd0, plic_irq};
            A_FORCE: prdata = {24'd0, force_r};
            A_CAUSE: prdata = {30'd0, cause_r};
            A_EN:    prdata = {30'd0, en_r};
            default: prdata = 32'd0;
        endcase
    end

    wire _unused_ok = &{1'b0, pwdata[31:8]};
endmodule
