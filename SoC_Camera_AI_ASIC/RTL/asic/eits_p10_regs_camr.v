// eits_p10_regs_camr - CAMR camera raw ring register block, ENGINE slot 0x240..0x27F (contract S5.3, S6.2, D-09/D-27/D-29).
//
// Lives in neural_clk next to the APB slave side.  Every value that comes from the camera / DDR clock domains arrives
// here ALREADY in neural_clk (eits_vid_snap destinations of eits_p10_camring, S1.7); this block never inserts wait
// states and reads those snapshot registers directly.  Only levels and cumulative counters cross towards the camera
// domain (ring base, enable, reset epoch, cumulative ACK total); every sticky / W1C bit lives HERE, in the neural
// domain, and is set from the 1-cycle event pulses of the camring (which regenerates them from its wrapping 8-bit
// event counters, S2.6 #12).  The pre-check of ACK uses the conservative form of S6.2 R-CW-6.
//
//   off   name        acc      reset        notes
//   0x240 RING_BASE   RW       0x2000_0000  [31:5] stored, [4:0] read 0 and ignore writes
//   0x244 ACK         WO       -            write n: n <= used_eff -> ack_total += n (24-bit wrap), else ACK_DROP; reads 0
//   0x248 STATUS      RO/W1C   0x0000_0020  [0] BUSY [1] FRAME_EOF [2] OVERFLOW(W1C) [3] CAM_STALL [4] FIFO_FULL
//                                           [5] FIFO_EMPTY [6] SHORT_FRAME(W1C) [7] PIX_LOSS(W1C) [8] ACK_DROP(W1C)
//                                           [9] 0 [10] RDMA_BUSY [11] RDMA_ERR(W1C) [12] RESTARTED(W1C)
//   0x24C FRAME_BASE  RO       0            byte address of the newest reserved frame, 0 = none
//   0x250 FRAME_SEQ   RO       0            count of reserved frames
//   0x254 WR_PTR      RO       0            [22:0]
//   0x258 RD_PTR      RO       0            [22:0]
//   0x25C FREE_BYTES  RO       0x0080_0000  [23:0]
//   0x260 DONE_SEQ    RO       0            sequence of the newest frame completely written to DDR
//   0x264 CTRL        RW       0x0000_0001  [0] ENABLE (reset 1) [1] RING_RESET (WO pulse: epoch += 1) [2] CLR (WO pulse)
//   0x268 OVF_CNT     RO       0            saturating count of OVERFLOW events
//   0x26C BAD_SEQ     RO       0            FRAME_SEQ of the newest frame closed bad
//
// cr_flags[9:0] (level bits of the camring bundle A, positions = CAMR_STATUS[9:0] of the firmware proposal): [0] BUSY,
// [1] FRAME_EOF, [3] CAM_STALL, [4] FIFO_FULL, [5] FIFO_EMPTY (camera FIFO holds no beat); [2], [6], [7], [8], [9] are
// not used here (the sticky bits are produced from the cr_evt_* pulses).  STATUS[5] = cr_flags[5] & (DONE_SEQ == FRAME_SEQ).
// FRAME_BASE is derived (contract gap: S1.7 has no frame-base signal): when FRAME_SEQ changes, the frame offset is
// cr_wr_off - FRAME_BYTES modulo RING_SIZE (the writer advances wr_off by one frame at the reservation, R-CW-2) and
// FRAME_BASE = RING_BASE + offset; FRAME_SEQ == 0 gives 0.
// RESTARTED (W1C) is set by cr_evt_restart, by the falling edge of link_ok (DDR restart, S2.4 item 3) and by the
// RING_RESET write itself.  ext_cam_frame (to the engine CSR, IRQ_STATUS[4]) is a 1-cycle pulse: DONE_SEQ change, or a
// new OVERFLOW / SHORT_FRAME / PIX_LOSS / RESTARTED event.  prdata is a combinational function of paddr and the
// registers (no read side effects); pready = 1, pslverr = 0.
module eits_p10_regs_camr #(
    parameter [31:0] RING_BASE_RESET = 32'h2000_0000,
    parameter [31:0] RING_SIZE       = 32'h0080_0000,   // camera ring bytes, power of two <= 2^23 (Spec D.7: 8 MiB)
    parameter [31:0] FRAME_BYTES     = 32'd1843200      // CAM_W * CAM_H * 2
) (
    input  wire        clk,
    input  wire        rst_n,

    // APB slave (eits_p10_apb_dec camr_psel; paddr = block offset)
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [5:0]  paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
    output wire        pready,
    output wire        pslverr,

    // camring bundle, towards the camera domain (levels / cumulative counter)
    output wire [31:5] cr_ring_base,
    output wire        cr_enable,
    output wire [7:0]  cr_reset_epoch,
    output wire [23:0] cr_ack_total,

    // camring bundle, from the camera / DDR domains (already in neural_clk)
    input  wire [31:0] cr_frame_seq,
    input  wire [22:0] cr_wr_off,
    input  wire [22:0] cr_rd_off,
    input  wire [23:0] cr_free,
    input  wire [23:0] cr_ack_applied,
    input  wire [9:0]  cr_flags,
    input  wire [31:0] cr_bad_seq,
    input  wire [31:0] cr_done_seq,
    input  wire        cr_evt_ovf,
    input  wire        cr_evt_short,
    input  wire        cr_evt_pixloss,
    input  wire        cr_evt_ackdrop,
    input  wire        cr_evt_restart,
    input  wire        cr_rdma_err_evt,
    input  wire        cr_rdma_busy,

    // DDR link level (x_link_ok of the xing, neural_clk): a falling edge is a DDR restart
    input  wire        link_ok,

    // interrupt source for IRQ_STATUS[4] (ext_cam_frame of the engine top)
    output wire        ext_cam_frame
);
    // local offsets (paddr = ENGINE offset - 0x240)
    localparam [5:0] A_RING_BASE = 6'h00, A_ACK = 6'h04, A_STATUS = 6'h08, A_FRAME_BASE = 6'h0C,
                     A_FRAME_SEQ = 6'h10, A_WR_PTR = 6'h14, A_RD_PTR = 6'h18, A_FREE = 6'h1C,
                     A_DONE_SEQ = 6'h20, A_CTRL = 6'h24, A_OVF_CNT = 6'h28, A_BAD_SEQ = 6'h2C;

    assign pready  = 1'b1;
    assign pslverr = 1'b0;

    wire wr_en = psel & penable & pwrite;
    wire wr_ring_base = wr_en & (paddr == A_RING_BASE);
    wire wr_ack       = wr_en & (paddr == A_ACK);
    wire wr_status    = wr_en & (paddr == A_STATUS);
    wire wr_ctrl      = wr_en & (paddr == A_CTRL);

    reg  [26:0] ring_base_r;      // RING_BASE[31:5]
    reg         enable_r;
    reg  [7:0]  epoch_r;
    reg  [23:0] ack_total_r;
    reg  [5:0]  sticky_r;         // {RESTARTED, RDMA_ERR, ACK_DROP, PIX_LOSS, SHORT_FRAME, OVERFLOW}
    reg  [31:0] ovf_cnt_r;
    reg  [26:0] frame_base_r;     // FRAME_BASE[31:5]
    reg  [31:0] done_q, fseq_q;   // previous values (change detection)
    reg         link_q;
    reg         cam_evt_q;

    assign cr_ring_base   = ring_base_r;
    assign cr_enable      = enable_r;
    assign cr_reset_epoch = epoch_r;
    assign cr_ack_total   = ack_total_r;

    // ---------------------------------------------------------------- ACK pre-check (S6.2 R-CW-6)
    // used_eff = (RING_SIZE - free) - (ack_total - ack_applied), saturated at 0: a stale snapshot can only reject.
    wire [23:0] ring_sz   = RING_SIZE[23:0];
    wire [23:0] used      = (cr_free >= ring_sz) ? 24'd0 : (ring_sz - cr_free);
    wire [23:0] pend      = ack_total_r - cr_ack_applied;
    wire [23:0] used_eff  = (pend >= used) ? 24'd0 : (used - pend);
    wire        ack_ok    = (pwdata <= {8'd0, used_eff});
    wire        ack_drop_local = wr_ack & ~ack_ok;

    // ---------------------------------------------------------------- command pulses and sticky events
    wire ring_reset = wr_ctrl & pwdata[1];
    wire clr        = wr_ctrl & pwdata[2];
    wire link_down  = link_q & ~link_ok;
    wire restart_evt = cr_evt_restart | link_down | ring_reset;
    wire [5:0] ev   = {restart_evt, cr_rdma_err_evt, (cr_evt_ackdrop | ack_drop_local),
                       cr_evt_pixloss, cr_evt_short, cr_evt_ovf};
    wire [5:0] w1c  = wr_status ? {pwdata[12], pwdata[11], pwdata[8], pwdata[7], pwdata[6], pwdata[2]} : 6'd0;

    // saturating OVERFLOW counter (cleared by CLR, an event in the same cycle counts)
    wire [31:0] ovf_base = clr ? 32'd0 : ovf_cnt_r;
    wire [31:0] ovf_next = (cr_evt_ovf && !(&ovf_base)) ? (ovf_base + 32'd1) : ovf_base;

    // frame base: RING_BASE + ((wr_off - FRAME_BYTES) mod RING_SIZE) when a new frame has been reserved
    wire [22:0] ring_mask = RING_SIZE[22:0] - 23'd1;
    wire [22:0] fb_off    = (cr_wr_off - FRAME_BYTES[22:0]) & ring_mask;
    wire [26:0] fb_next   = (cr_frame_seq == 32'd0) ? 27'd0 : (ring_base_r + {9'd0, fb_off[22:5]});
    wire        fseq_chg  = (cr_frame_seq != fseq_q);

    wire done_chg = (cr_done_seq != done_q);

    always @(posedge clk) begin
        if (!rst_n) begin
            ring_base_r  <= RING_BASE_RESET[31:5];
            enable_r     <= 1'b1;
            epoch_r      <= 8'd0;
            ack_total_r  <= 24'd0;
            sticky_r     <= 6'd0;
            ovf_cnt_r    <= 32'd0;
            frame_base_r <= 27'd0;
            done_q       <= cr_done_seq;
            fseq_q       <= cr_frame_seq;
            link_q       <= link_ok;
            cam_evt_q    <= 1'b0;
        end else begin
            done_q    <= cr_done_seq;
            fseq_q    <= cr_frame_seq;
            link_q    <= link_ok;
            cam_evt_q <= done_chg | cr_evt_ovf | cr_evt_short | cr_evt_pixloss | restart_evt;

            if (wr_ring_base) ring_base_r <= pwdata[31:5];
            if (wr_ctrl)      enable_r    <= pwdata[0];
            if (ring_reset)   epoch_r     <= epoch_r + 8'd1;
            if (wr_ack && ack_ok) ack_total_r <= ack_total_r + pwdata[23:0];

            sticky_r  <= (sticky_r & ~(w1c | {6{clr}})) | ev;
            ovf_cnt_r <= ovf_next;
            if (fseq_chg) frame_base_r <= fb_next;
        end
    end

    assign ext_cam_frame = cam_evt_q;

    // ---------------------------------------------------------------- read mux
    wire fifo_empty = cr_flags[5] & (cr_done_seq == cr_frame_seq);
    wire [31:0] status = {19'd0, sticky_r[5], sticky_r[4], cr_rdma_busy, 1'b0, sticky_r[3], sticky_r[2],
                          sticky_r[1], fifo_empty, cr_flags[4], cr_flags[3], sticky_r[0], cr_flags[1], cr_flags[0]};

    always @(*) begin
        prdata = 32'd0;
        case (paddr)
            A_RING_BASE:  prdata = {ring_base_r, 5'd0};
            A_STATUS:     prdata = status;
            A_FRAME_BASE: prdata = {frame_base_r, 5'd0};
            A_FRAME_SEQ:  prdata = cr_frame_seq;
            A_WR_PTR:     prdata = {9'd0, cr_wr_off};
            A_RD_PTR:     prdata = {9'd0, cr_rd_off};
            A_FREE:       prdata = {8'd0, cr_free};
            A_DONE_SEQ:   prdata = cr_done_seq;
            A_CTRL:       prdata = {31'd0, enable_r};
            A_OVF_CNT:    prdata = ovf_cnt_r;
            A_BAD_SEQ:    prdata = cr_bad_seq;
            default:      prdata = 32'd0;
        endcase
    end

    // the camring flag bits that carry no level here (the sticky bits come from the cr_evt_* pulses)
    wire _unused_ok = &{1'b0, cr_flags[9:6], cr_flags[2], fb_off[4:0]};
endmodule
