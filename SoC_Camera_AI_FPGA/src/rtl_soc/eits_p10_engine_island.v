// eits_p10_engine_island - neural_clk cluster of the P10 ENGINE slot (design contract S1.7, WP-TOP).
//
// Wiring only: APB decode (lane RG), the REAL eits_engine_top_full, eits_p10_preprocess and the CAMR / OUTR / TRAF /
// DDRX / IRQX register blocks plus the eits_p10_traffic lamp core.  Ports are frozen by S1.7 (identical to the WP-TOP
// shell used while the engine closure was being completed), including the two coordinator gap-closure outputs
// ddrx_rc_en / ddrx_rd_ahead of the hub.
//
// Engine glue after WP8 (Phase-12 S1.1 + FP2):
//   * mem_wr_mask is an engine port: the tensor writer / head writer / non-conv executor drive a real byte enable
//     (1 = write that byte) through eits_p10_ddr_mux, so the island passes e_wr_mask straight through.
//   * the FP2 output-ring group is wired: OUTR drives ring_ack_valid / ring_ack_len, the engine head writer drives
//     ring_wr_ptr / ring_rd_ptr / ring_free_bytes back to OUTR (real accounting, R-CW-7 style monotonic counters).
//   * the FP2 event inputs are wired: ext_dma_done / ext_dma_error from DDRX, ext_cam_frame from CAMR.  The
//     video-shell and spool-event producers are not in the P10 top yet (P11 items) and are tied low here.
// No other module is changed.
module eits_p10_engine_island #(
    parameter integer ENGINE_MHZ = 50
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         psel, input wire penable, input wire pwrite, input wire [11:0] paddr, input wire [31:0] pwdata,
    output wire [31:0]  prdata, output wire pready, output wire pslverr,
    output wire         e_rd_req_valid, input wire e_rd_req_ready, output wire [31:0] e_rd_req_addr, output wire [15:0] e_rd_req_beats,
    input  wire         e_rd_data_valid, output wire e_rd_data_ready, input wire [255:0] e_rd_data, input wire e_rd_data_last, input wire e_rd_data_error,
    output wire         e_wr_valid, input wire e_wr_ready, output wire [31:0] e_wr_addr, output wire [255:0] e_wr_data, output wire [31:0] e_wr_mask, output wire e_wr_last,
    input  wire         e_wr_rsp_done, input wire e_wr_rsp_error,
    output wire         src_req_valid, input wire src_req_ready, output wire [31:0] src_req_addr, output wire [7:0] src_req_beats,
    input  wire         src_rdata_valid, input wire [255:0] src_rdata, input wire src_rdata_last, input wire src_rsp_done,
    output wire         dst_req_valid, input wire dst_req_ready, output wire [31:0] dst_req_addr, output wire [7:0] dst_req_beats,
    output wire         dst_wdata_valid, input wire dst_wdata_ready, output wire [255:0] dst_wdata, output wire [31:0] dst_wmask,
    input  wire         dst_rsp_done,
    input  wire         x_link_ok, input wire [6:0] x_rd_out, input wire [6:0] x_wr_out, input wire x_flush_rd, input wire x_flush_wr, input wire x_oob, input wire x_drain, input wire x_errinc,
    input  wire [4:0]   hub_busy, input wire [4:0] hub_err, input wire cal_ok, input wire [7:0] win_err_cnt,
    output wire         ddrx_rc_en, output wire ddrx_rd_ahead,
    output wire [31:5]  cr_ring_base, output wire cr_enable, output wire [7:0] cr_reset_epoch, output wire [23:0] cr_ack_total,
    input  wire [31:0]  cr_frame_seq, input wire [22:0] cr_wr_off, input wire [22:0] cr_rd_off, input wire [23:0] cr_free, input wire [23:0] cr_ack_applied,
    input  wire [9:0]   cr_flags, input wire [31:0] cr_bad_seq, input wire [31:0] cr_done_seq,
    input  wire         cr_evt_ovf, input wire cr_evt_short, input wire cr_evt_pixloss, input wire cr_evt_ackdrop, input wire cr_evt_restart, input wire cr_rdma_err_evt, input wire cr_rdma_busy,
    output wire [7:0]   plic_irq_o,
    input  wire         vid_err_in
);
    // ---------------------------------------------------------------- local neural_clk reset replicas (R-RST, <= 3000 loads each)
    /* verilator lint_off SYNCASYNCNET */
    (* syn_keep = 1, syn_preserve = 1 *) reg neu_rst_eng_n;
    (* syn_keep = 1, syn_preserve = 1 *) reg neu_rst_per_n;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            neu_rst_eng_n <= 1'b0;
            neu_rst_per_n <= 1'b0;
        end else begin
            neu_rst_eng_n <= 1'b1;
            neu_rst_per_n <= 1'b1;
        end
    end
    /* verilator lint_on SYNCASYNCNET */

    // ---------------------------------------------------------------- APB pipeline & decode (lane RG)
    // Register APB request inputs into 3 isolated replicas (engine CSR, CAMR, other peripherals)
    // to sever cross-die u_cdc -> slave paths AND prevent synthesis from CSE-merging pwdata==0
    // comparators across u_csr, u_trafr, and u_camr.  On reads, register each slave's prdata
    // locally before u_apbdec's 7:1 mux, then register the muxed return.
    // Standard APB3 handshaking (IDLE -> SETUP -> ACCESS -> [MUX ->] DONE) keeps all slave
    // protocols and u_apbdec port signatures unchanged (0 read side-effects; +2..3 neural cycles
    // on slow CPU CSR accesses only).
    localparam [2:0] APB_IDLE = 3'd0, APB_SETUP = 3'd1, APB_ACCESS = 3'd2, APB_MUX = 3'd3, APB_DONE = 3'd4;
    reg  [2:0]  apb_st_q;
    (* syn_preserve = 1 *) reg  [11:0] apb_addr_eng_q;
    (* syn_preserve = 1 *) reg  [31:0] apb_wdata_eng_q;
    (* syn_preserve = 1 *) reg         apb_write_eng_q;
    (* syn_preserve = 1 *) reg  [11:0] apb_addr_per_q;
    (* syn_preserve = 1 *) reg  [31:0] apb_wdata_per_q;
    (* syn_preserve = 1 *) reg         apb_write_per_q;
    (* syn_preserve = 1 *) reg  [5:0]  apb_addr_camr_q;
    (* syn_preserve = 1 *) reg  [31:0] apb_wdata_camr_q;
    (* syn_preserve = 1 *) reg         apb_write_camr_q;
    (* syn_preserve = 1 *) reg  [31:0] csr_rd_q, pre_rd_q, camr_rd_q, outr_rd_q, traf_rd_q, ddrx_rd_q, irqx_rd_q;
    reg  [31:0] apb_rd_data_q;
    reg         apb_err_q;

    wire apb_psel_i    = (apb_st_q == APB_SETUP) || (apb_st_q == APB_ACCESS);
    wire apb_penable_i = (apb_st_q == APB_ACCESS);

    wire csr_psel, pre_psel, camr_psel, outr_psel, traf_psel, ddrx_psel, irqx_psel;
    wire [31:0] csr_prdata, pre_prdata, camr_prdata, outr_prdata, traf_prdata, ddrx_prdata, irqx_prdata;
    wire csr_pready, pre_pready, camr_pready, outr_pready, traf_pready, ddrx_pready, irqx_pready;
    wire csr_pslverr, pre_pslverr, camr_pslverr, outr_pslverr, traf_pslverr, ddrx_pslverr, irqx_pslverr;
    wire [31:0] dec_prdata;
    wire        dec_pready, dec_pslverr;
    eits_p10_apb_dec u_apbdec (
        .clk(clk), .rst_n(neu_rst_per_n), .psel(apb_psel_i), .penable(apb_penable_i), .paddr(apb_addr_per_q),
        .prdata(dec_prdata), .pready(dec_pready), .pslverr(dec_pslverr),
        .csr_psel(csr_psel), .pre_psel(pre_psel), .camr_psel(camr_psel), .outr_psel(outr_psel), .traf_psel(traf_psel), .ddrx_psel(ddrx_psel), .irqx_psel(irqx_psel),
        .csr_prdata(csr_rd_q), .csr_pready(csr_pready), .csr_pslverr(csr_pslverr),
        .pre_prdata(pre_rd_q), .pre_pready(pre_pready), .pre_pslverr(pre_pslverr),
        .camr_prdata(camr_rd_q), .camr_pready(camr_pready), .camr_pslverr(camr_pslverr),
        .outr_prdata(outr_rd_q), .outr_pready(outr_pready), .outr_pslverr(outr_pslverr),
        .traf_prdata(traf_rd_q), .traf_pready(traf_pready), .traf_pslverr(traf_pslverr),
        .ddrx_prdata(ddrx_rd_q), .ddrx_pready(ddrx_pready), .ddrx_pslverr(ddrx_pslverr),
        .irqx_prdata(irqx_rd_q), .irqx_pready(irqx_pready), .irqx_pslverr(irqx_pslverr));

    always @(posedge clk) begin
        if (!neu_rst_per_n) begin
            apb_st_q         <= APB_IDLE;
            apb_addr_eng_q   <= 12'd0;
            apb_wdata_eng_q  <= 32'd0;
            apb_write_eng_q  <= 1'b0;
            apb_addr_per_q   <= 12'd0;
            apb_wdata_per_q  <= 32'd0;
            apb_write_per_q  <= 1'b0;
            apb_addr_camr_q  <= 6'd0;
            apb_wdata_camr_q <= 32'd0;
            apb_write_camr_q <= 1'b0;
            csr_rd_q         <= 32'd0;
            pre_rd_q         <= 32'd0;
            camr_rd_q        <= 32'd0;
            outr_rd_q        <= 32'd0;
            traf_rd_q        <= 32'd0;
            ddrx_rd_q        <= 32'd0;
            irqx_rd_q        <= 32'd0;
            apb_rd_data_q    <= 32'd0;
            apb_err_q        <= 1'b0;
        end else begin
            case (apb_st_q)
                APB_IDLE: begin
                    if (psel) begin
                        apb_addr_eng_q   <= paddr;
                        apb_wdata_eng_q  <= pwdata;
                        apb_write_eng_q  <= pwrite;
                        apb_addr_per_q   <= paddr;
                        apb_wdata_per_q  <= pwdata;
                        apb_write_per_q  <= pwrite;
                        apb_addr_camr_q  <= paddr[5:0];
                        apb_wdata_camr_q <= pwdata;
                        apb_write_camr_q <= pwrite;
                        apb_st_q         <= APB_SETUP;
                    end
                end
                APB_SETUP: begin
                    apb_st_q <= APB_ACCESS;
                end
                APB_ACCESS: begin
                    if (dec_pready) begin
                        apb_err_q <= dec_pslverr;
                        if (apb_write_per_q) begin
                            apb_st_q <= APB_DONE;
                        end else begin
                            csr_rd_q  <= csr_prdata;
                            pre_rd_q  <= pre_prdata;
                            camr_rd_q <= camr_prdata;
                            outr_rd_q <= outr_prdata;
                            traf_rd_q <= traf_prdata;
                            ddrx_rd_q <= ddrx_prdata;
                            irqx_rd_q <= irqx_prdata;
                            apb_st_q  <= APB_MUX;
                        end
                    end
                end
                APB_MUX: begin
                    apb_rd_data_q <= dec_prdata;
                    apb_st_q      <= APB_DONE;
                end
                APB_DONE: begin
                    apb_st_q <= APB_IDLE;
                end
                default: apb_st_q <= APB_IDLE;
            endcase
        end
    end
    assign prdata  = apb_write_per_q ? 32'd0 : apb_rd_data_q;
    assign pready  = (apb_st_q == APB_DONE);
    assign pslverr = apb_err_q;
    /* verilator lint_off UNUSEDSIGNAL */
    wire _unused_apb_penable = penable;
    /* verilator lint_on UNUSEDSIGNAL */

    // ---------------------------------------------------------------- engine (REAL eits_engine_top_full) + ring / interrupt plumbing
    localparam [31:0] ENG_RING_SIZE = 32'h0010_0000;      // output ring of the engine (S1.2)

    wire         eng_busy_w;
    wire [7:0]   eng_plic;
    wire [31:0]  ring_wr_ptr, ring_rd_ptr, ring_free_bytes, ring_ack_len;
    wire         ring_ack_valid;
    wire         ext_dma_done, ext_dma_error, ext_cam_frame, ext_vid_shell, ext_spool_event;
    /* verilator lint_off PINCONNECTEMPTY */
    wire [1:0] slot_filling, slot_ready, slot_in_use, slot_free;
    wire legacy_start, coarse_start, cancel_slots, private_mode;
    wire pre_busy, pre_done_pulse, pre_error_pulse;

    eits_p10_input_slots u_input_slots (
        .clk(clk), .rst_n(neu_rst_eng_n && neu_rst_per_n), .cancel(cancel_slots),
        .pre_error(pre_error_pulse), .pre_done(pre_done_pulse), .pre_start(slot_filling),
        .legacy_start(legacy_start), .take(coarse_start), .consuming(slot_in_use),
        .free_slots(slot_free), .ready(slot_ready), .private_mode(private_mode));
    eits_engine_top_full #(.CLK_MHZ(ENGINE_MHZ), .RING_SIZE(ENG_RING_SIZE), .RECORD_BASE(32'h1028_0000), .OUT_RING_BASE(32'h1030_0000), .OMIT_SCORE_BUSY_FAULT(1), .PRIVATE_INPUTS(1)) u_eng (
        .private_slot_ready(slot_ready), .private_input_required(private_mode),
        .private_coarse_start(coarse_start), .private_source_slot(slot_in_use), .private_cancel(cancel_slots),
        .clk(clk), .rst_n(neu_rst_eng_n),
        .psel(csr_psel), .penable(apb_penable_i), .pwrite(apb_write_eng_q), .paddr(apb_addr_eng_q), .pwdata(apb_wdata_eng_q), .prdata(csr_prdata), .pready(csr_pready), .pslverr(csr_pslverr),
        .host_valid(1'b0), .host_is_param(1'b0), .host_index(7'd0), .host_wdata(128'd0), .desc_written(), .param_written(), .param_all_valid(),
        .mem_rd_req_valid(e_rd_req_valid), .mem_rd_req_ready(e_rd_req_ready), .mem_rd_req_addr(e_rd_req_addr), .mem_rd_req_beats(e_rd_req_beats),
        .mem_rd_data_ready(e_rd_data_ready), .mem_rd_data_valid(e_rd_data_valid), .mem_rd_data(e_rd_data), .mem_rd_data_last(e_rd_data_last), .mem_rd_data_error(e_rd_data_error),
        .mem_wr_valid(e_wr_valid), .mem_wr_ready(e_wr_ready), .mem_wr_addr(e_wr_addr), .mem_wr_data(e_wr_data), .mem_wr_mask(e_wr_mask), .mem_wr_last(e_wr_last),
        .mem_wr_rsp_done(e_wr_rsp_done), .mem_wr_rsp_error(e_wr_rsp_error),
        .ring_ack_valid(ring_ack_valid), .ring_ack_len(ring_ack_len),
        .ring_wr_ptr(ring_wr_ptr), .ring_rd_ptr(ring_rd_ptr), .ring_free_bytes(ring_free_bytes),
        .ext_dma_done(ext_dma_done), .ext_dma_error(ext_dma_error), .ext_cam_frame(ext_cam_frame),
        .ext_vid_shell(ext_vid_shell), .ext_spool_event(ext_spool_event),
        .irq(), .irq_done(), .irq_fault(), .irq_watchdog(), .plic_irq(eng_plic), .fault_info(), .cur_node(), .score_done(), .score_busy(), .score_fault(),
        .owner_status(), .prog_base(), .param_base(), .prog_count(), .param_count(), .busy(eng_busy_w), .quiescent(), .head_count()
    );
    /* verilator lint_on PINCONNECTEMPTY */

    // FP2 sideband (contract S1.1 / SoC T-04): the output-ring ACK group is DRIVEN by eits_p10_regs_outr and
    // consumed by the engine head writer, which drives the three monotonic ring pointers back to OUTR.
    // ext_dma_done / ext_dma_error come from DDRX, ext_cam_frame from CAMR, ext_vid_shell (VID error level)
    // and ext_spool_event (CAUSE & EN) from IRQX.

    // ---------------------------------------------------------------- preprocess (tags tied / left open, D-39)
    /* verilator lint_off PINCONNECTEMPTY */
    eits_p10_preprocess #(.PRIVATE_INPUTS(1)) u_pre (
        .private_slot_free(slot_free), .private_slot_start(slot_filling), .legacy_input_start(legacy_start),
        .clk(clk), .rst_n(neu_rst_per_n), .psel(pre_psel), .penable(apb_penable_i), .pwrite(apb_write_per_q), .paddr(apb_addr_per_q[7:0]), .pwdata(apb_wdata_per_q),
        .prdata(pre_prdata), .pready(pre_pready), .pslverr(pre_pslverr),
        .src_req_valid(src_req_valid), .src_req_ready(src_req_ready), .src_req_addr(src_req_addr), .src_req_beats(src_req_beats), .src_req_tag(),
        .src_rdata_valid(src_rdata_valid), .src_rdata(src_rdata), .src_rdata_last(src_rdata_last), .src_rdata_tag(8'd0), .src_rsp_done(src_rsp_done),
        .dst_req_valid(dst_req_valid), .dst_req_ready(dst_req_ready), .dst_req_addr(dst_req_addr), .dst_req_beats(dst_req_beats), .dst_req_tag(),
        .dst_wdata_valid(dst_wdata_valid), .dst_wdata_ready(dst_wdata_ready), .dst_wdata(dst_wdata), .dst_wmask(dst_wmask), .dst_rsp_done(dst_rsp_done),
        .busy(pre_busy), .done(), .error(), .done_pulse(pre_done_pulse), .error_pulse(pre_error_pulse));
    /* verilator lint_on PINCONNECTEMPTY */

    // ---------------------------------------------------------------- register blocks (lane RG)
    wire head_commit_evt;
    eits_p10_regs_camr u_camr (
        .clk(clk), .rst_n(neu_rst_per_n), .psel(camr_psel), .penable(apb_penable_i), .pwrite(apb_write_camr_q), .paddr(apb_addr_camr_q), .pwdata(apb_wdata_camr_q),
        .prdata(camr_prdata), .pready(camr_pready), .pslverr(camr_pslverr),
        .cr_ring_base(cr_ring_base), .cr_enable(cr_enable), .cr_reset_epoch(cr_reset_epoch), .cr_ack_total(cr_ack_total),
        .cr_frame_seq(cr_frame_seq), .cr_wr_off(cr_wr_off), .cr_rd_off(cr_rd_off), .cr_free(cr_free), .cr_ack_applied(cr_ack_applied),
        .cr_flags(cr_flags), .cr_bad_seq(cr_bad_seq), .cr_done_seq(cr_done_seq),
        .cr_evt_ovf(cr_evt_ovf), .cr_evt_short(cr_evt_short), .cr_evt_pixloss(cr_evt_pixloss), .cr_evt_ackdrop(cr_evt_ackdrop),
        .cr_evt_restart(cr_evt_restart), .cr_rdma_err_evt(cr_rdma_err_evt), .cr_rdma_busy(cr_rdma_busy),
        .link_ok(x_link_ok), .ext_cam_frame(ext_cam_frame));
    // Register ring status buses into u_outr in neural_clk to sever cross-chip u_hw <-> u_apbdec combinational paths.
    (* syn_preserve = 1 *) reg [31:0] ring_wr_ptr_apb_q, ring_rd_ptr_apb_q, ring_free_bytes_apb_q;
    always @(posedge clk) begin
        if (!neu_rst_per_n) begin
            ring_wr_ptr_apb_q     <= 32'd0;
            ring_rd_ptr_apb_q     <= 32'd0;
            ring_free_bytes_apb_q <= 32'd0;
        end else begin
            ring_wr_ptr_apb_q     <= ring_wr_ptr;
            ring_rd_ptr_apb_q     <= ring_rd_ptr;
            ring_free_bytes_apb_q <= ring_free_bytes;
        end
    end

    eits_p10_regs_outr u_outr (
        .clk(clk), .rst_n(neu_rst_per_n), .psel(outr_psel), .penable(apb_penable_i), .pwrite(apb_write_per_q), .paddr(apb_addr_per_q[5:0]), .pwdata(apb_wdata_per_q),
        .prdata(outr_prdata), .pready(outr_pready), .pslverr(outr_pslverr),
        .ring_wr_ptr(ring_wr_ptr_apb_q), .ring_rd_ptr(ring_rd_ptr_apb_q), .ring_free_bytes(ring_free_bytes_apb_q), .ring_ack_valid(ring_ack_valid), .ring_ack_len(ring_ack_len),
        .head_commit_evt(head_commit_evt));
    wire        t_en, t_dv, t_dp, t_fc, t_ack, t_rv, t_fault, t_stale;
    wire [31:0] t_g, t_y, t_a, t_to;
    wire [1:0]  t_rp;
    wire [2:0]  t_lns, t_lew;
    wire [3:0]  t_state;
    eits_p10_regs_traf #(.CLK_MHZ(ENGINE_MHZ)) u_trafr (
        .clk(clk), .rst_n(neu_rst_per_n), .psel(traf_psel), .penable(apb_penable_i), .pwrite(apb_write_per_q), .paddr(apb_addr_per_q[5:0]), .pwdata(apb_wdata_per_q),
        .prdata(traf_prdata), .pready(traf_pready), .pslverr(traf_pslverr),
        .traf_enable(t_en), .traf_demand_valid(t_dv), .traf_demand_phase(t_dp), .traf_green_cycles(t_g), .traf_yellow_cycles(t_y), .traf_allred_cycles(t_a),
        .traf_ack_timeout_cycles(t_to), .traf_fault_clear(t_fc), .traf_ack(t_ack),
        .traf_state(t_state), .traf_fault(t_fault), .traf_stale(t_stale), .traf_req_valid(t_rv), .traf_req_phase(t_rp), .traf_lamp_ns(t_lns), .traf_lamp_ew(t_lew));
    eits_p10_traffic #(.CLK_MHZ(ENGINE_MHZ)) u_traffic (
        .clk(clk), .rst_n(neu_rst_per_n), .enable(t_en), .demand_valid(t_dv), .demand_phase(t_dp), .req_valid(t_rv), .req_phase(t_rp), .ack(t_ack),
        .green_cycles(t_g), .yellow_cycles(t_y), .allred_cycles(t_a), .ack_timeout_cycles(t_to), .fault_clear(t_fc),
        .lamp_ns(t_lns), .lamp_ew(t_lew), .fault(t_fault), .stale(t_stale), .state(t_state));
    eits_p10_regs_ddrx u_ddrx (
        .clk(clk), .rst_n(neu_rst_per_n), .psel(ddrx_psel), .penable(apb_penable_i), .pwrite(apb_write_per_q), .paddr(apb_addr_per_q[5:0]), .pwdata(apb_wdata_per_q),
        .prdata(ddrx_prdata), .pready(ddrx_pready), .pslverr(ddrx_pslverr),
        .x_link_ok(x_link_ok), .x_rd_out(x_rd_out), .x_wr_out(x_wr_out), .x_flush_rd(x_flush_rd), .x_flush_wr(x_flush_wr), .x_oob(x_oob), .x_drain(x_drain), .x_errinc(x_errinc),
        .hub_busy(hub_busy), .hub_err(hub_err), .cal_ok(cal_ok), .win_err_cnt(win_err_cnt),
        .pre_busy(pre_busy), .eng_busy(eng_busy_w), .pre_done_pulse(pre_done_pulse), .pre_error_pulse(pre_error_pulse),
        .rc_en(ddrx_rc_en), .rd_ahead(ddrx_rd_ahead), .ext_dma_done(ext_dma_done), .ext_dma_error(ext_dma_error));
    eits_p10_regs_irqx u_irqx (
        .clk(clk), .rst_n(neu_rst_per_n), .psel(irqx_psel), .penable(apb_penable_i), .pwrite(apb_write_per_q), .paddr(apb_addr_per_q[5:0]), .pwdata(apb_wdata_per_q),
        .prdata(irqx_prdata), .pready(irqx_pready), .pslverr(irqx_pslverr),
        .plic_irq(eng_plic), .plic_irq_o(plic_irq_o), .head_commit_evt(head_commit_evt), .traf_fault(t_fault), .vid_err_in(vid_err_in),
        .ext_vid_shell(ext_vid_shell), .ext_spool_event(ext_spool_event));

    // No FP2 net is left dangling: every sideband signal above now has an engine-side consumer or driver.
endmodule

module eits_p10_input_slots (
    input wire clk, rst_n, cancel, pre_error, pre_done, legacy_start, take,
    input wire [1:0] pre_start, consuming,
    output wire [1:0] free_slots,
    output reg [1:0] ready,
    output reg private_mode
);
    reg [1:0] filling;
    reg legacy_fill;
    assign free_slots = (!rst_n || cancel || pre_error || legacy_fill || (|ready) || (|filling))
                      ? 2'b00 : ~consuming;
    always @(posedge clk) begin
        if (!rst_n) begin
            ready <= 0;
            filling <= 0;
            legacy_fill <= 0;
            private_mode <= 0;
        end else if (cancel || pre_error) begin
            ready <= 0;
            filling <= 0;
            legacy_fill <= 0;
        end else begin
            if (take) ready <= 0;
            if (|pre_start) begin
                filling <= pre_start;
                private_mode <= 1;
            end
            if (legacy_start) begin
                ready <= 0;
                legacy_fill <= 1;
            end
            if (pre_done) begin
                if (|filling) ready <= filling;
                if (legacy_fill) private_mode <= 0;
                filling <= 0;
                legacy_fill <= 0;
            end
        end
    end
endmodule
