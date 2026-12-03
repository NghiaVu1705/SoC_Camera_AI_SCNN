// rg_wrap - scratch wrapper for the GowinSynthesis OOC run of the WP-REGS lane (not part of the design):
// eits_p10_apb_dec + CAMR + OUTR + TRAF (+ eits_p10_traffic core) + DDRX + IRQX (with its vid_err synchroniser).
// Every input of the blocks is a port of the wrapper and every output is a port, so nothing is optimised away; the engine CSR
// and PRE returns of the decoder are wrapper inputs.  Production parameters: CLK_MHZ = 50, TIME_DIV = 1.
module rg_wrap (
    input  wire        clk,
    input  wire        rst_n,
    // upstream APB (eits_apb_cdc)
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    output wire [31:0] prdata,
    output wire        pready,
    output wire        pslverr,
    // csr / pre side of the decoder
    output wire        csr_psel,
    output wire        pre_psel,
    input  wire [31:0] csr_prdata,
    input  wire        csr_pready,
    input  wire        csr_pslverr,
    input  wire [31:0] pre_prdata,
    input  wire        pre_pready,
    input  wire        pre_pslverr,
    // camring bundle
    output wire [31:5] cr_ring_base,
    output wire        cr_enable,
    output wire [7:0]  cr_reset_epoch,
    output wire [23:0] cr_ack_total,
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
    // engine head ring
    input  wire [31:0] ring_wr_ptr,
    input  wire [31:0] ring_rd_ptr,
    input  wire [31:0] ring_free_bytes,
    output wire        ring_ack_valid,
    output wire [31:0] ring_ack_len,
    // xing / hub status
    input  wire        x_link_ok,
    input  wire [6:0]  x_rd_out,
    input  wire [6:0]  x_wr_out,
    input  wire        x_flush_rd,
    input  wire        x_flush_wr,
    input  wire        x_oob,
    input  wire        x_drain,
    input  wire        x_errinc,
    input  wire [4:0]  hub_busy,
    input  wire [4:0]  hub_err,
    input  wire        cal_ok,
    input  wire [7:0]  win_err_cnt,
    input  wire        pre_busy,
    input  wire        eng_busy,
    input  wire        pre_done_pulse,
    input  wire        pre_error_pulse,
    output wire        rc_en,
    output wire        rd_ahead,
    // interrupts
    input  wire [7:0]  plic_irq,
    output wire [7:0]  plic_irq_o,
    input  wire        vid_err_in,
    output wire        ext_dma_done,
    output wire        ext_dma_error,
    output wire        ext_cam_frame,
    output wire        ext_vid_shell,
    output wire        ext_spool_event,
    // traffic core (lamp / request side)
    output wire        req_valid,
    output wire [1:0]  req_phase,
    output wire [2:0]  lamp_ns,
    output wire [2:0]  lamp_ew
);
    wire        camr_psel, outr_psel, traf_psel, ddrx_psel, irqx_psel;
    wire [31:0] camr_prdata, outr_prdata, traf_prdata, ddrx_prdata, irqx_prdata;
    wire        camr_pready, outr_pready, traf_pready, ddrx_pready, irqx_pready;
    wire        camr_pslverr, outr_pslverr, traf_pslverr, ddrx_pslverr, irqx_pslverr;

    eits_p10_apb_dec u_dec (
        .clk(clk), .rst_n(rst_n), .psel(psel), .penable(penable), .paddr(paddr),
        .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .csr_psel(csr_psel), .pre_psel(pre_psel), .camr_psel(camr_psel), .outr_psel(outr_psel),
        .traf_psel(traf_psel), .ddrx_psel(ddrx_psel), .irqx_psel(irqx_psel),
        .csr_prdata(csr_prdata), .csr_pready(csr_pready), .csr_pslverr(csr_pslverr),
        .pre_prdata(pre_prdata), .pre_pready(pre_pready), .pre_pslverr(pre_pslverr),
        .camr_prdata(camr_prdata), .camr_pready(camr_pready), .camr_pslverr(camr_pslverr),
        .outr_prdata(outr_prdata), .outr_pready(outr_pready), .outr_pslverr(outr_pslverr),
        .traf_prdata(traf_prdata), .traf_pready(traf_pready), .traf_pslverr(traf_pslverr),
        .ddrx_prdata(ddrx_prdata), .ddrx_pready(ddrx_pready), .ddrx_pslverr(ddrx_pslverr),
        .irqx_prdata(irqx_prdata), .irqx_pready(irqx_pready), .irqx_pslverr(irqx_pslverr));

    eits_p10_regs_camr u_camr (
        .clk(clk), .rst_n(rst_n), .psel(camr_psel), .penable(penable), .pwrite(pwrite), .paddr(paddr[5:0]), .pwdata(pwdata),
        .prdata(camr_prdata), .pready(camr_pready), .pslverr(camr_pslverr),
        .cr_ring_base(cr_ring_base), .cr_enable(cr_enable), .cr_reset_epoch(cr_reset_epoch), .cr_ack_total(cr_ack_total),
        .cr_frame_seq(cr_frame_seq), .cr_wr_off(cr_wr_off), .cr_rd_off(cr_rd_off), .cr_free(cr_free),
        .cr_ack_applied(cr_ack_applied), .cr_flags(cr_flags), .cr_bad_seq(cr_bad_seq), .cr_done_seq(cr_done_seq),
        .cr_evt_ovf(cr_evt_ovf), .cr_evt_short(cr_evt_short), .cr_evt_pixloss(cr_evt_pixloss),
        .cr_evt_ackdrop(cr_evt_ackdrop), .cr_evt_restart(cr_evt_restart), .cr_rdma_err_evt(cr_rdma_err_evt),
        .cr_rdma_busy(cr_rdma_busy), .link_ok(x_link_ok), .ext_cam_frame(ext_cam_frame));

    wire head_commit_evt;
    eits_p10_regs_outr u_outr (
        .clk(clk), .rst_n(rst_n), .psel(outr_psel), .penable(penable), .pwrite(pwrite), .paddr(paddr[5:0]), .pwdata(pwdata),
        .prdata(outr_prdata), .pready(outr_pready), .pslverr(outr_pslverr),
        .ring_wr_ptr(ring_wr_ptr), .ring_rd_ptr(ring_rd_ptr), .ring_free_bytes(ring_free_bytes),
        .ring_ack_valid(ring_ack_valid), .ring_ack_len(ring_ack_len), .head_commit_evt(head_commit_evt));

    wire        t_enable, t_dvalid, t_dphase, t_fclr, t_ack, t_fault, t_stale;
    wire [31:0] t_green, t_yellow, t_allred, t_ackto;
    wire [3:0]  t_state;
    eits_p10_regs_traf u_trafr (
        .clk(clk), .rst_n(rst_n), .psel(traf_psel), .penable(penable), .pwrite(pwrite), .paddr(paddr[5:0]), .pwdata(pwdata),
        .prdata(traf_prdata), .pready(traf_pready), .pslverr(traf_pslverr),
        .traf_enable(t_enable), .traf_demand_valid(t_dvalid), .traf_demand_phase(t_dphase),
        .traf_green_cycles(t_green), .traf_yellow_cycles(t_yellow), .traf_allred_cycles(t_allred),
        .traf_ack_timeout_cycles(t_ackto), .traf_fault_clear(t_fclr), .traf_ack(t_ack),
        .traf_state(t_state), .traf_fault(t_fault), .traf_stale(t_stale), .traf_req_valid(req_valid),
        .traf_req_phase(req_phase), .traf_lamp_ns(lamp_ns), .traf_lamp_ew(lamp_ew));
    eits_p10_traffic u_traffic (
        .clk(clk), .rst_n(rst_n), .enable(t_enable), .demand_valid(t_dvalid), .demand_phase(t_dphase),
        .req_valid(req_valid), .req_phase(req_phase), .ack(t_ack),
        .green_cycles(t_green), .yellow_cycles(t_yellow), .allred_cycles(t_allred),
        .ack_timeout_cycles(t_ackto), .fault_clear(t_fclr),
        .lamp_ns(lamp_ns), .lamp_ew(lamp_ew), .fault(t_fault), .stale(t_stale), .state(t_state));

    eits_p10_regs_ddrx u_ddrx (
        .clk(clk), .rst_n(rst_n), .psel(ddrx_psel), .penable(penable), .pwrite(pwrite), .paddr(paddr[5:0]), .pwdata(pwdata),
        .prdata(ddrx_prdata), .pready(ddrx_pready), .pslverr(ddrx_pslverr),
        .x_link_ok(x_link_ok), .x_rd_out(x_rd_out), .x_wr_out(x_wr_out), .x_flush_rd(x_flush_rd),
        .x_flush_wr(x_flush_wr), .x_oob(x_oob), .x_drain(x_drain), .x_errinc(x_errinc),
        .hub_busy(hub_busy), .hub_err(hub_err), .cal_ok(cal_ok), .win_err_cnt(win_err_cnt),
        .pre_busy(pre_busy), .eng_busy(eng_busy), .pre_done_pulse(pre_done_pulse), .pre_error_pulse(pre_error_pulse),
        .rc_en(rc_en), .rd_ahead(rd_ahead), .ext_dma_done(ext_dma_done), .ext_dma_error(ext_dma_error));

    eits_p10_regs_irqx u_irqx (
        .clk(clk), .rst_n(rst_n), .psel(irqx_psel), .penable(penable), .pwrite(pwrite), .paddr(paddr[5:0]), .pwdata(pwdata),
        .prdata(irqx_prdata), .pready(irqx_pready), .pslverr(irqx_pslverr),
        .plic_irq(plic_irq), .plic_irq_o(plic_irq_o),
        .head_commit_evt(head_commit_evt), .traf_fault(t_fault), .vid_err_in(vid_err_in),
        .ext_vid_shell(ext_vid_shell), .ext_spool_event(ext_spool_event));
endmodule
