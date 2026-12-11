// eits_p10_regs_ddrx - DDRX DDR-path register block, ENGINE slot 0x300..0x33F (contract S5.3, D-34, D-22, D-20).
//
// Status of the DDR glue (eits_p10_eng_xing / eits_p10_ddr_hub / the AHB window guard) as seen from the engine clock.
// Every input is ALREADY in neural_clk: the xing status (x_*) is produced by the neural half of the xing, hub_busy /
// hub_err / cal_ok are single flops in dma_clk followed by eits_vid_sync1 in the top, win_err_cnt is the guard counter
// through eits_vid_snap.  Sticky events are captured HERE in the neural domain on edges (a W1C bit must not re-set from a
// level that stays high; the arbiter / guard flags have no clear of their own, so their sticky bit means "first
// occurrence since the neural reset or the last clear").
//
//   off   name      acc  reset  notes
//   0x300 STATUS    RO   -      [0] LINK_OK [1] FLUSH_OR_DRAIN (x_flush_rd | x_flush_wr | x_drain) [2] RD_PEND (x_rd_out != 0)
//                               [3] WR_PEND [4] HUB_BUSY (any client) [5] CAL_OK [11:8] ARB_ERR (hub_err[3:0] levels)
//                               [12] VFB_BADCMD (hub_err[4] level) [22:16] RD_OUT [30:24] WR_OUT
//   0x304 STICKY    W1C  0      [0] LINK_DOWN (falling edge of x_link_ok) [1] FLUSH_RD [2] FLUSH_WR (rising edges)
//                               [3] OOB (rising edge of x_oob) [4] ARB_ERR (rising edge of |hub_err[3:0])
//                               [5] VFB_BADCMD (rising edge of hub_err[4]) [6] WINDOW_ERR (win_err_cnt changed)
//                               [7] DRAIN (rising edge of x_drain) [8] OVERLAP (rising edge of pre_busy & eng_busy: the
//                               D-22 firmware rule "PRE and the engine job never overlap" is detected, not enforced)
//   0x308 CTRL      RW   0x4    [0] RD_AHEAD (bridge_rc prefetch, default 0) [1] reserved, reads 0 [2] RC_EN (read combining,
//                               default 1); other bits read 0.  rd_ahead / rc_en are quasi-static levels towards the hub
//                               (the hub synchronises them into ddr_hclk)
//   0x30C ERR_CNT   RO   0      saturating count of x_errinc cycles (fabricated responses)
//
// Interrupt sources (ENGINE CSR, S5.5): ext_dma_done = pre_done_pulse; ext_dma_error = pre_error_pulse OR a 1-cycle
// pulse for every sticky event above (the CSR rising-edge-detects the input and keeps IRQ_STATUS[3] sticky).  The edge
// detectors take their reference from the input levels during reset, so a level that is already high at reset release
// does not create an event.  prdata is a combinational function of paddr and the registers; pready = 1, pslverr = 0.
module eits_p10_regs_ddrx (
    input  wire        clk,
    input  wire        rst_n,

    // APB slave (eits_p10_apb_dec ddrx_psel; paddr = block offset)
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [5:0]  paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
    output wire        pready,
    output wire        pslverr,

    // eits_p10_eng_xing status (neural_clk)
    input  wire        x_link_ok,
    input  wire [6:0]  x_rd_out,
    input  wire [6:0]  x_wr_out,
    input  wire        x_flush_rd,
    input  wire        x_flush_wr,
    input  wire        x_oob,
    input  wire        x_drain,
    input  wire        x_errinc,

    // eits_p10_ddr_hub / guard status (neural_clk, after the crossing)
    input  wire [4:0]  hub_busy,
    input  wire [4:0]  hub_err,
    input  wire        cal_ok,
    input  wire [7:0]  win_err_cnt,

    // engine / preprocess activity and events
    input  wire        pre_busy,
    input  wire        eng_busy,
    input  wire        pre_done_pulse,
    input  wire        pre_error_pulse,

    // towards the hub (DDRX_CTRL)
    output wire        rc_en,
    output wire        rd_ahead,

    // interrupt sources for the engine CSR (ext_dma_done / ext_dma_error)
    output wire        ext_dma_done,
    output wire        ext_dma_error
);
    localparam [5:0] A_STATUS = 6'h00, A_STICKY = 6'h04, A_CTRL = 6'h08, A_ERRCNT = 6'h0C;

    assign pready  = 1'b1;
    assign pslverr = 1'b0;

    wire wr_en     = psel & penable & pwrite;
    wire wr_sticky = wr_en & (paddr == A_STICKY);
    wire wr_ctrl   = wr_en & (paddr == A_CTRL);

    reg [8:0]  sticky_r;
    reg [1:0]  ctrl_r;                // {RC_EN, RD_AHEAD}
    reg [31:0] errcnt_r;
    reg        link_q, flush_rd_q, flush_wr_q, oob_q, drain_q, arb_q, vfb_q, ovl_q;
    reg [7:0]  win_q;
    reg        evt_q;                 // registered "any sticky event"

    // ---------------------------------------------------------------- events (edges / changes)
    wire arb_any = |hub_err[3:0];
    wire overlap = pre_busy & eng_busy;
    wire [8:0] ev = {overlap & ~ovl_q,                       // [8] OVERLAP
                     x_drain & ~drain_q,                     // [7] DRAIN
                     (win_err_cnt != win_q),                 // [6] WINDOW_ERR
                     hub_err[4] & ~vfb_q,                    // [5] VFB_BADCMD
                     arb_any & ~arb_q,                       // [4] ARB_ERR
                     x_oob & ~oob_q,                         // [3] OOB
                     x_flush_wr & ~flush_wr_q,               // [2] FLUSH_WR
                     x_flush_rd & ~flush_rd_q,               // [1] FLUSH_RD
                     link_q & ~x_link_ok};                   // [0] LINK_DOWN

    wire [8:0] w1c = wr_sticky ? pwdata[8:0] : 9'd0;

    always @(posedge clk) begin
        if (!rst_n) begin
            sticky_r   <= 9'd0;
            ctrl_r     <= 2'b10;            // RC_EN = 1, RD_AHEAD = 0
            errcnt_r   <= 32'd0;
            link_q     <= x_link_ok;
            flush_rd_q <= x_flush_rd;
            flush_wr_q <= x_flush_wr;
            oob_q      <= x_oob;
            drain_q    <= x_drain;
            arb_q      <= arb_any;
            vfb_q      <= hub_err[4];
            ovl_q      <= overlap;
            win_q      <= win_err_cnt;
            evt_q      <= 1'b0;
        end else begin
            link_q     <= x_link_ok;
            flush_rd_q <= x_flush_rd;
            flush_wr_q <= x_flush_wr;
            oob_q      <= x_oob;
            drain_q    <= x_drain;
            arb_q      <= arb_any;
            vfb_q      <= hub_err[4];
            ovl_q      <= overlap;
            win_q      <= win_err_cnt;
            evt_q      <= |ev;
            sticky_r   <= (sticky_r & ~w1c) | ev;           // an event wins over a simultaneous clear
            if (wr_ctrl) ctrl_r <= {pwdata[2], pwdata[0]};
            if (x_errinc && !(&errcnt_r)) errcnt_r <= errcnt_r + 32'd1;
        end
    end

    assign rc_en         = ctrl_r[1];
    assign rd_ahead      = ctrl_r[0];
    assign ext_dma_done  = pre_done_pulse;
    assign ext_dma_error = pre_error_pulse | evt_q;

    // ---------------------------------------------------------------- read mux
    wire [31:0] status = {1'b0, x_wr_out, 1'b0, x_rd_out, 3'd0, hub_err[4], hub_err[3:0], 2'd0, cal_ok,
                          (|hub_busy), (|x_wr_out), (|x_rd_out), (x_flush_rd | x_flush_wr | x_drain), x_link_ok};

    always @(*) begin
        prdata = 32'd0;
        case (paddr)
            A_STATUS: prdata = status;
            A_STICKY: prdata = {23'd0, sticky_r};
            A_CTRL:   prdata = {29'd0, ctrl_r[1], 1'b0, ctrl_r[0]};
            A_ERRCNT: prdata = errcnt_r;
            default:  prdata = 32'd0;
        endcase
    end

    // unused write data bits (STICKY uses [8:0], CTRL uses [2] and [0])
    wire _unused_ok = &{1'b0, pwdata[31:9]};
endmodule
