// eits_p10_regs_traf - TRAF traffic-light register block, ENGINE slot 0x2C0..0x2FF (contract S5.3, CR-P0-15, D-09).
//
// The only light controller is the RTL core eits_p10_traffic (a safety core that keeps running when the firmware
// hangs); this block supplies its configuration (enable, demand, durations in ms converted to cycles), closes the
// req/ack loop inside the island (no lamp pins in this campaign, D4) and reads the state back.  The values written
// here are clamped (defence in depth: the core clamps again): GREEN_MS 10000..30000, YELLOW_MS exactly 3000,
// ALLRED_MS exactly 1000, ACK_TIMEOUT_MS 50..2000; the read-back shows the clamped value.
//
//   off   name            acc  reset  notes
//   0x2C0 CTRL            RW   0      [0] ENABLE [1] FAULT_CLEAR (WO pulse, reads 0) [2] ACK_LOOP_DIS
//                                     (0: ack = req_valid registered, the loop is closed; 1: ack tied 0, tests the missing-ack fault)
//   0x2C4 DEMAND          RW   0      [0] DEMAND_PHASE (0 NS, 1 EW) [1] DEMAND_VALID
//   0x2C8 GREEN_MS        RW   10000  clamped to 10000..30000 at the write
//   0x2CC YELLOW_MS       RW   3000   clamped to exactly 3000 (a write has no effect)
//   0x2D0 ALLRED_MS       RW   1000   clamped to exactly 1000 (a write has no effect)
//   0x2D4 STATUS          RO   0      [3:0] STATE (7 REQ, 8 FAULT) [4] FAULT [5] STALE [6] REQ_VALID
//                                     [10:8] LAMP_NS [14:12] LAMP_EW (bit0 green, bit1 yellow, bit2 red) [17:16] REQ_PHASE
//   0x2D8 ACK_TIMEOUT_MS  RW   200    clamped to 50..2000
//
// cycles = ms * CYC_PER_S / 1000 with CYC_PER_S = CLK_MHZ*1e6/TIME_DIV (the same parameters as the core; production:
// CLK_MHZ = ENGINE_MHZ, TIME_DIV = 1, so cycles = ms * CLK_MHZ * 1000, an exact constant multiplication; the divide is
// only elaborated when CYC_PER_S is not a multiple of 1000, i.e. in scaled-time testbenches).  The two converted values
// are registered.  prdata is a combinational function of paddr and the registers; pready = 1, pslverr = 0.
module eits_p10_regs_traf #(
    parameter integer CLK_MHZ  = 50,
    parameter integer TIME_DIV = 1
) (
    input  wire        clk,
    input  wire        rst_n,

    // APB slave (eits_p10_apb_dec traf_psel; paddr = block offset)
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [5:0]  paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
    output wire        pready,
    output wire        pslverr,

    // configuration towards eits_p10_traffic
    output wire        traf_enable,
    output wire        traf_demand_valid,
    output wire        traf_demand_phase,
    output wire [31:0] traf_green_cycles,
    output wire [31:0] traf_yellow_cycles,
    output wire [31:0] traf_allred_cycles,
    output wire [31:0] traf_ack_timeout_cycles,
    output wire        traf_fault_clear,
    output wire        traf_ack,

    // state from eits_p10_traffic
    input  wire [3:0]  traf_state,
    input  wire        traf_fault,
    input  wire        traf_stale,
    input  wire        traf_req_valid,
    input  wire [1:0]  traf_req_phase,
    input  wire [2:0]  traf_lamp_ns,
    input  wire [2:0]  traf_lamp_ew
);
    localparam [5:0] A_CTRL = 6'h00, A_DEMAND = 6'h04, A_GREEN = 6'h08, A_YELLOW = 6'h0C, A_ALLRED = 6'h10,
                     A_STATUS = 6'h14, A_ACKTO = 6'h18;

    assign pready  = 1'b1;
    assign pslverr = 1'b0;

    // ---------------------------------------------------------------- time base (same arithmetic as the core)
    localparam [63:0] CLK_W = {32'd0, CLK_MHZ[31:0]};
    localparam [63:0] DIV_W = {32'd0, TIME_DIV[31:0]};
    localparam [63:0] CPS_W = (64'd1000000 * CLK_W) / DIV_W;              // cycles per second
    localparam        EXACT = ((CPS_W % 64'd1000) == 64'd0);              // cycles per ms is an integer
    localparam [63:0] KMS_W = CPS_W / 64'd1000;
    localparam [31:0] K_MS  = KMS_W[31:0];
    localparam [63:0] YEL_W = 64'd3 * CPS_W;
    localparam [63:0] GDEF_W = 64'd10 * CPS_W;                            // 10000 ms
    localparam [63:0] ADEF_W = (64'd200 * CPS_W) / 64'd1000;              // 200 ms
    localparam [31:0] YEL_CYC = YEL_W[31:0];
    localparam [31:0] AR_CYC  = CPS_W[31:0];
    localparam [31:0] G_DEF_CYC = GDEF_W[31:0];
    localparam [31:0] A_DEF_CYC = ADEF_W[31:0];

    // ---------------------------------------------------------------- registers
    wire wr_en     = psel & penable & pwrite;
    wire wr_ctrl   = wr_en & (paddr == A_CTRL);
    wire wr_demand = wr_en & (paddr == A_DEMAND);
    wire wr_green  = wr_en & (paddr == A_GREEN);
    wire wr_ackto  = wr_en & (paddr == A_ACKTO);

    reg        enable_r;
    reg        ack_dis_r;
    reg        fclr_r;                  // FAULT_CLEAR pulse
    reg [1:0]  demand_r;                // {valid, phase}
    reg [14:0] green_ms_r;              // 10000..30000
    reg [10:0] ackto_ms_r;              // 50..2000
    reg [31:0] green_cyc_r, ackto_cyc_r;
    reg        ack_r;

    // clamp of the written value
    wire [14:0] green_cl = (pwdata < 32'd10000) ? 15'd10000 : (pwdata > 32'd30000) ? 15'd30000 : pwdata[14:0];
    wire [10:0] ackto_cl = (pwdata < 32'd50)    ? 11'd50    : (pwdata > 32'd2000)  ? 11'd2000  : pwdata[10:0];

    // ms -> cycles
    wire [31:0] green_ms32 = {17'd0, green_ms_r};
    wire [31:0] ackto_ms32 = {21'd0, ackto_ms_r};
    wire [31:0] green_cyc_w, ackto_cyc_w;
    generate
        if (EXACT) begin : g_exact
            assign green_cyc_w = green_ms32 * K_MS;
            assign ackto_cyc_w = ackto_ms32 * K_MS;
        end else begin : g_scaled
            wire [63:0] gp = {32'd0, green_ms32} * CPS_W;
            wire [63:0] ap = {32'd0, ackto_ms32} * CPS_W;
            wire [63:0] gq = gp / 64'd1000;
            wire [63:0] aq = ap / 64'd1000;
            assign green_cyc_w = gq[31:0];
            assign ackto_cyc_w = aq[31:0];
            wire _unused_ok = &{1'b0, gq[63:32], aq[63:32]};
        end
    endgenerate

    always @(posedge clk) begin
        if (!rst_n) begin
            enable_r    <= 1'b0;
            ack_dis_r   <= 1'b0;
            fclr_r      <= 1'b0;
            demand_r    <= 2'd0;
            green_ms_r  <= 15'd10000;
            ackto_ms_r  <= 11'd200;
            green_cyc_r <= G_DEF_CYC;
            ackto_cyc_r <= A_DEF_CYC;
            ack_r       <= 1'b0;
        end else begin
            fclr_r      <= wr_ctrl & pwdata[1];
            green_cyc_r <= green_cyc_w;
            ackto_cyc_r <= ackto_cyc_w;
            // the closed req/ack loop: ack = req_valid registered (ACK_LOOP_DIS = 1 ties it to 0)
            ack_r       <= traf_req_valid & ~ack_dis_r;
            if (wr_ctrl) begin
                enable_r  <= pwdata[0];
                ack_dis_r <= pwdata[2];
            end
            if (wr_demand) demand_r   <= pwdata[1:0];
            if (wr_green)  green_ms_r <= green_cl;
            if (wr_ackto)  ackto_ms_r <= ackto_cl;
        end
    end

    assign traf_enable             = enable_r;
    assign traf_demand_valid       = demand_r[1];
    assign traf_demand_phase       = demand_r[0];
    assign traf_green_cycles       = green_cyc_r;
    assign traf_yellow_cycles      = YEL_CYC;
    assign traf_allred_cycles      = AR_CYC;
    assign traf_ack_timeout_cycles = ackto_cyc_r;
    assign traf_fault_clear        = fclr_r;
    assign traf_ack                = ack_r;

    // ---------------------------------------------------------------- read mux
    wire [31:0] status = {14'd0, traf_req_phase, 1'b0, traf_lamp_ew, 1'b0, traf_lamp_ns, 1'b0,
                          traf_req_valid, traf_stale, traf_fault, traf_state};

    always @(*) begin
        prdata = 32'd0;
        case (paddr)
            A_CTRL:   prdata = {29'd0, ack_dis_r, 1'b0, enable_r};
            A_DEMAND: prdata = {30'd0, demand_r};
            A_GREEN:  prdata = {17'd0, green_ms_r};
            A_YELLOW: prdata = 32'd3000;
            A_ALLRED: prdata = 32'd1000;
            A_STATUS: prdata = status;
            A_ACKTO:  prdata = {21'd0, ackto_ms_r};
            default:  prdata = 32'd0;
        endcase
    end
endmodule
