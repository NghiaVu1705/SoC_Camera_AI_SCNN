// Author TB of the whole ENGINE-slot register map (WP-REGS): eits_p10_apb_dec + the five new blocks + the REAL engine CSR
// (eits_p10_csr) + the REAL eits_p10_preprocess register block + the real eits_p10_traffic core, driven through the
// 12-bit APB of eits_apb_cdc (SETUP / ACCESS).  Two parts.
//
// Part 1 - oracle walk: the register table is generated from Verification/oracle/p10_engine_regmap.json (tools/run_regs_tbs.sh
// converts it; the file is given by +REGTAB=<path>).  For every register: reset value (idle inputs), reserved bits read 0,
// write/read-back of the RW bits with patterns, RW_CLAMP / RW_CONST registers, W1C bits do not set from a write, read-only
// registers ignore writes, write-only registers read 0.  Then every unlisted word of every block, the absent DMA table
// 0x200..0x23F and the reserved range 0x380..0xFFF read 0 and ignore writes (all registers re-read: no change).
// PREADY = 1 and PSLVERR = 0 are checked on every access.
//
// Part 2 - interrupt chain with the real CSR (S5.5): ext_dma_done / ext_dma_error / ext_cam_frame / ext_vid_shell /
// ext_spool_event set IRQ_STATUS[2..5,7], plic_irq = IRQ_STATUS & IRQ_MASK, IRQX_FORCE ORed in, IRQX_RAW, W1C, rising-edge
// behaviour of the level sources, CTRL.IRQ_EN gates only the aggregate irq, traffic fault and head commit through IRQX.
// Prints  TB_P10_REGS_MAP: PASS checks=N errors=0  (or FAIL), exit status 0 / 1.
`timescale 1ns/1ps
module tb_eits_p10_regs_map;
    reg clk = 1'b0;
    always #10 clk = ~clk;
    reg rst_n = 1'b0;

    integer checks = 0, errors = 0;
    task check(input cond, input [8*72-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("FAIL: %0s t=%0t", msg, $time);
            end
        end
    endtask
    task check_eq(input [31:0] got, input [31:0] exp, input [8*72-1:0] msg);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("FAIL: %0s got=%08h exp=%08h t=%0t", msg, got, exp, $time);
            end
        end
    endtask
    task tick(input integer n);
        begin
            repeat (n) @(posedge clk);
            #1;
        end
    endtask

    // ------------------------------------------------------------ APB bus (master side = eits_apb_cdc destination)
    reg         psel = 1'b0, penable = 1'b0, pwrite = 1'b0;
    reg  [11:0] paddr = 12'd0;
    reg  [31:0] pwdata = 32'd0;
    wire [31:0] prdata;
    wire        pready, pslverr;
    wire        csr_psel, pre_psel, camr_psel, outr_psel, traf_psel, ddrx_psel, irqx_psel;
    wire [31:0] csr_prdata, pre_prdata, camr_prdata, outr_prdata, traf_prdata, ddrx_prdata, irqx_prdata;
    wire        csr_pready, csr_pslverr, pre_pready, pre_pslverr, camr_pready, camr_pslverr, outr_pready, outr_pslverr;
    wire        traf_pready, traf_pslverr, ddrx_pready, ddrx_pslverr, irqx_pready, irqx_pslverr;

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

    // ------------------------------------------------------------ engine CSR (real) and preprocess (real)
    wire        ext_dma_done, ext_dma_error, ext_cam_frame, ext_vid_shell, ext_spool_event;
    wire [7:0]  plic_irq, plic_irq_o;
    wire        csr_irq;
    eits_p10_csr #(.CLK_MHZ(50)) u_csr (
        .clk(clk), .rst_n(rst_n),
        .psel(csr_psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(csr_prdata), .pready(csr_pready), .pslverr(csr_pslverr),
        .desc_req(), .desc_ready(1'b1), .desc_idx(), .desc_valid(1'b0), .desc_data(128'd0), .desc_written(84'd0),
        .param_req(), .param_ready(1'b1), .param_idx(), .param_valid(1'b0), .param_data(128'd0), .param_written(84'd0),
        .param_all_valid(1'b0),
        .disp_valid(), .disp_ready(1'b1), .disp_node(), .disp_layer(), .disp_op(), .disp_profile(), .disp_flags(),
        .disp_src_arena(), .disp_dst_arena(), .disp_src_b_arena(), .disp_c(), .disp_h(), .disp_w(), .disp_k(), .disp_g(),
        .disp_tile_count(), .disp_param_idx(), .disp_param_w0(), .disp_param_w1(), .disp_param_w2(), .disp_param_w3(),
        .node_done(1'b0), .node_fault(1'b0), .ext_fault_code(8'd0), .engine_progress(1'b0), .commit_ready(1'b0),
        .owner_grant(1'b0), .quiescent(1'b1), .owner_req(), .owner_active(),
        .weight_valid(1'b0), .dma_owner(1'b0), .output_pending(1'b0), .dma_status(32'd0),
        .dma_done(ext_dma_done), .dma_error(ext_dma_error), .cam_frame(ext_cam_frame), .vid_shell(ext_vid_shell),
        .spool_event(ext_spool_event),
        .irq(csr_irq), .irq_done(), .irq_fault(), .irq_watchdog(), .plic_irq(plic_irq),
        .fault_info(), .cur_node(), .score_done(), .score_busy(), .score_fault(), .owner_status(), .prog_base(),
        .param_base(), .prog_count(), .param_count(), .busy(),
        .host_valid(), .host_is_param(), .host_index(), .host_wdata(),
        .job_start(), .job_start_node(), .job_model(), .job_frame_id(), .job_wrow_base(), .job_wparam_base(), .job_id(),
        .disp_wrow_abs(), .disp_wparam_off(), .ctrl_soft_reset(),
        .disp_dep_a(), .disp_dep_b(), .disp_next(), .wd_limit(), .perf_valid(1'b0), .perf_node(8'd0), .perf_cycles(32'd0));

    eits_p10_preprocess u_pre (
        .clk(clk), .rst_n(rst_n),
        .psel(pre_psel), .penable(penable), .pwrite(pwrite), .paddr(paddr[7:0]), .pwdata(pwdata),
        .prdata(pre_prdata), .pready(pre_pready), .pslverr(pre_pslverr),
        .src_req_valid(), .src_req_ready(1'b1), .src_req_addr(), .src_req_beats(), .src_req_tag(),
        .src_rdata_valid(1'b0), .src_rdata(256'd0), .src_rdata_last(1'b0), .src_rdata_tag(8'd0), .src_rsp_done(1'b0),
        .dst_req_valid(), .dst_req_ready(1'b1), .dst_req_addr(), .dst_req_beats(), .dst_req_tag(),
        .dst_wdata_valid(), .dst_wdata_ready(1'b1), .dst_wdata(), .dst_wmask(), .dst_rsp_done(1'b0),
        .busy(), .done(), .error(), .done_pulse(), .error_pulse());

    // ------------------------------------------------------------ the five new blocks and the traffic core
    // camring side
    reg  [31:0] cr_frame_seq = 32'd0, cr_bad_seq = 32'd0, cr_done_seq = 32'd0;
    reg  [22:0] cr_wr_off = 23'd0, cr_rd_off = 23'd0;
    reg  [23:0] cr_free = 24'h80_0000, cr_ack_applied = 24'd0;
    reg  [9:0]  cr_flags = 10'h020;
    reg         cr_evt_ovf = 1'b0, cr_evt_short = 1'b0, cr_evt_pixloss = 1'b0, cr_evt_ackdrop = 1'b0;
    reg         cr_evt_restart = 1'b0, cr_rdma_err_evt = 1'b0, cr_rdma_busy = 1'b0;
    wire [31:5] cr_ring_base;
    wire        cr_enable;
    wire [7:0]  cr_reset_epoch;
    wire [23:0] cr_ack_total;
    // engine head ring
    reg  [31:0] ring_wr_ptr = 32'd0, ring_rd_ptr = 32'd0;
    wire [31:0] ring_free_bytes = 32'h0010_0000 - (ring_wr_ptr - ring_rd_ptr);
    wire        ring_ack_valid;
    wire [31:0] ring_ack_len;
    // xing / hub status and preprocess activity
    reg         x_link_ok = 1'b0, x_flush_rd = 1'b0, x_flush_wr = 1'b0, x_oob = 1'b0, x_drain = 1'b0, x_errinc = 1'b0;
    reg  [6:0]  x_rd_out = 7'd0, x_wr_out = 7'd0;
    reg  [4:0]  hub_busy = 5'd0, hub_err = 5'd0;
    reg         cal_ok = 1'b0;
    reg  [7:0]  win_err_cnt = 8'd0;
    reg         pre_busy = 1'b0, eng_busy = 1'b0, pre_done_pulse = 1'b0, pre_error_pulse = 1'b0;
    reg         vid_err_in = 1'b0;
    wire        rc_en, rd_ahead, head_commit_evt;
    // traffic
    wire        t_enable, t_dvalid, t_dphase, t_fclr, t_ack, t_rvalid, t_fault, t_stale;
    wire [31:0] t_green, t_yellow, t_allred, t_ackto;
    wire [3:0]  t_state;
    wire [1:0]  t_rphase;
    wire [2:0]  t_lns, t_lew;

    eits_p10_regs_camr u_camr (
        .clk(clk), .rst_n(rst_n),
        .psel(camr_psel), .penable(penable), .pwrite(pwrite), .paddr(paddr[5:0]), .pwdata(pwdata),
        .prdata(camr_prdata), .pready(camr_pready), .pslverr(camr_pslverr),
        .cr_ring_base(cr_ring_base), .cr_enable(cr_enable), .cr_reset_epoch(cr_reset_epoch), .cr_ack_total(cr_ack_total),
        .cr_frame_seq(cr_frame_seq), .cr_wr_off(cr_wr_off), .cr_rd_off(cr_rd_off), .cr_free(cr_free),
        .cr_ack_applied(cr_ack_applied), .cr_flags(cr_flags), .cr_bad_seq(cr_bad_seq), .cr_done_seq(cr_done_seq),
        .cr_evt_ovf(cr_evt_ovf), .cr_evt_short(cr_evt_short), .cr_evt_pixloss(cr_evt_pixloss),
        .cr_evt_ackdrop(cr_evt_ackdrop), .cr_evt_restart(cr_evt_restart), .cr_rdma_err_evt(cr_rdma_err_evt),
        .cr_rdma_busy(cr_rdma_busy), .link_ok(x_link_ok), .ext_cam_frame(ext_cam_frame));

    eits_p10_regs_outr u_outr (
        .clk(clk), .rst_n(rst_n),
        .psel(outr_psel), .penable(penable), .pwrite(pwrite), .paddr(paddr[5:0]), .pwdata(pwdata),
        .prdata(outr_prdata), .pready(outr_pready), .pslverr(outr_pslverr),
        .ring_wr_ptr(ring_wr_ptr), .ring_rd_ptr(ring_rd_ptr), .ring_free_bytes(ring_free_bytes),
        .ring_ack_valid(ring_ack_valid), .ring_ack_len(ring_ack_len), .head_commit_evt(head_commit_evt));

    eits_p10_regs_traf #(.CLK_MHZ(50), .TIME_DIV(250000)) u_traf (
        .clk(clk), .rst_n(rst_n),
        .psel(traf_psel), .penable(penable), .pwrite(pwrite), .paddr(paddr[5:0]), .pwdata(pwdata),
        .prdata(traf_prdata), .pready(traf_pready), .pslverr(traf_pslverr),
        .traf_enable(t_enable), .traf_demand_valid(t_dvalid), .traf_demand_phase(t_dphase),
        .traf_green_cycles(t_green), .traf_yellow_cycles(t_yellow), .traf_allred_cycles(t_allred),
        .traf_ack_timeout_cycles(t_ackto), .traf_fault_clear(t_fclr), .traf_ack(t_ack),
        .traf_state(t_state), .traf_fault(t_fault), .traf_stale(t_stale), .traf_req_valid(t_rvalid),
        .traf_req_phase(t_rphase), .traf_lamp_ns(t_lns), .traf_lamp_ew(t_lew));
    eits_p10_traffic #(.CLK_MHZ(50), .TIME_DIV(250000)) u_core (
        .clk(clk), .rst_n(rst_n), .enable(t_enable), .demand_valid(t_dvalid), .demand_phase(t_dphase),
        .req_valid(t_rvalid), .req_phase(t_rphase), .ack(t_ack),
        .green_cycles(t_green), .yellow_cycles(t_yellow), .allred_cycles(t_allred),
        .ack_timeout_cycles(t_ackto), .fault_clear(t_fclr),
        .lamp_ns(t_lns), .lamp_ew(t_lew), .fault(t_fault), .stale(t_stale), .state(t_state));

    eits_p10_regs_ddrx u_ddrx (
        .clk(clk), .rst_n(rst_n),
        .psel(ddrx_psel), .penable(penable), .pwrite(pwrite), .paddr(paddr[5:0]), .pwdata(pwdata),
        .prdata(ddrx_prdata), .pready(ddrx_pready), .pslverr(ddrx_pslverr),
        .x_link_ok(x_link_ok), .x_rd_out(x_rd_out), .x_wr_out(x_wr_out), .x_flush_rd(x_flush_rd),
        .x_flush_wr(x_flush_wr), .x_oob(x_oob), .x_drain(x_drain), .x_errinc(x_errinc),
        .hub_busy(hub_busy), .hub_err(hub_err), .cal_ok(cal_ok), .win_err_cnt(win_err_cnt),
        .pre_busy(pre_busy), .eng_busy(eng_busy), .pre_done_pulse(pre_done_pulse), .pre_error_pulse(pre_error_pulse),
        .rc_en(rc_en), .rd_ahead(rd_ahead), .ext_dma_done(ext_dma_done), .ext_dma_error(ext_dma_error));

    eits_p10_regs_irqx u_irqx (
        .clk(clk), .rst_n(rst_n),
        .psel(irqx_psel), .penable(penable), .pwrite(pwrite), .paddr(paddr[5:0]), .pwdata(pwdata),
        .prdata(irqx_prdata), .pready(irqx_pready), .pslverr(irqx_pslverr),
        .plic_irq(plic_irq), .plic_irq_o(plic_irq_o),
        .head_commit_evt(head_commit_evt), .traf_fault(t_fault), .vid_err_in(vid_err_in),
        .ext_vid_shell(ext_vid_shell), .ext_spool_event(ext_spool_event));

    // ------------------------------------------------------------ APB master tasks (pready / pslverr checked on every access)
    reg [31:0] rd;
    integer n_bad_ready = 0, n_bad_err = 0;
    task apb_wr(input [11:0] a, input [31:0] d);
        begin
            @(posedge clk); #1; psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = a; pwdata = d;
            @(posedge clk); #1; penable = 1'b1;
            @(negedge clk); if (pready !== 1'b1) n_bad_ready = n_bad_ready + 1; if (pslverr !== 1'b0) n_bad_err = n_bad_err + 1;
            @(posedge clk); #1; psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
        end
    endtask
    task apb_rd(input [11:0] a);
        begin
            @(posedge clk); #1; psel = 1'b1; penable = 1'b0; pwrite = 1'b0; paddr = a;
            @(posedge clk); #1; penable = 1'b1;
            @(negedge clk); rd = prdata;
            if (pready !== 1'b1) n_bad_ready = n_bad_ready + 1;
            if (pslverr !== 1'b0) n_bad_err = n_bad_err + 1;
            @(posedge clk); #1; psel = 1'b0; penable = 1'b0;
        end
    endtask

    // ------------------------------------------------------------ the register table of the oracle
    localparam integer MAXR = 128;
    integer nreg = 0;
    reg [11:0] t_off [0:MAXR-1];
    integer    t_walk [0:MAXR-1];
    integer    t_mode [0:MAXR-1];
    reg [31:0] t_rst  [0:MAXR-1];
    reg [31:0] t_rstm [0:MAXR-1];
    reg [31:0] t_rdm  [0:MAXR-1];
    reg [31:0] t_wrm  [0:MAXR-1];
    reg [31:0] t_w1c  [0:MAXR-1];
    reg [31:0] t_pls  [0:MAXR-1];
    integer    t_cmin [0:MAXR-1];
    integer    t_cmax [0:MAXR-1];
    reg [8*32-1:0] t_name [0:MAXR-1];
    reg [4095:0] tabpath;
    integer fd, nf;
    reg [11:0] f_off; integer f_walk, f_mode, f_cmin, f_cmax;
    reg [31:0] f_rst, f_rstm, f_rdm, f_wrm, f_w1c, f_pls;
    reg [8*32-1:0] f_name;

    task load_table;
        begin
            if (!$value$plusargs("REGTAB=%s", tabpath)) begin
                $display("TB_P10_REGS_MAP: FAIL no +REGTAB=<file> (run tools/run_regs_tbs.sh map)");
                $fatal(1, "no register table");
            end
            fd = $fopen(tabpath, "r");
            if (fd == 0) begin
                $display("TB_P10_REGS_MAP: FAIL cannot open the register table");
                $fatal(1, "cannot open the register table");
            end
            nf = 12;
            while (nf == 12) begin
                nf = $fscanf(fd, "%h %d %d %h %h %h %h %h %h %d %d %s\n", f_off, f_walk, f_mode, f_rst, f_rstm, f_rdm,
                             f_wrm, f_w1c, f_pls, f_cmin, f_cmax, f_name);
                if (nf == 12) begin
                    t_off[nreg] = f_off; t_walk[nreg] = f_walk; t_mode[nreg] = f_mode; t_rst[nreg] = f_rst;
                    t_rstm[nreg] = f_rstm; t_rdm[nreg] = f_rdm; t_wrm[nreg] = f_wrm; t_w1c[nreg] = f_w1c;
                    t_pls[nreg] = f_pls; t_cmin[nreg] = f_cmin; t_cmax[nreg] = f_cmax; t_name[nreg] = f_name;
                    nreg = nreg + 1;
                end
            end
            $fclose(fd);
            check(nreg > 80, "register table loaded (more than 80 registers)");
        end
    endtask

    function listed(input [11:0] a);
        integer k;
        begin
            listed = 1'b0;
            for (k = 0; k < nreg; k = k + 1) if (t_off[k] == a) listed = 1'b1;
        end
    endfunction

    // clamp model of RW_CLAMP registers
    function [31:0] clampv(input [31:0] v, input integer lo, input integer hi);
        begin
            if (v < lo) clampv = lo; else if (v > hi) clampv = hi; else clampv = v;
        end
    endfunction

    // ------------------------------------------------------------ walker
    integer r;
    reg [31:0] rd_pre;
    reg [31:0] snap [0:MAXR-1];
    integer i, j;
    reg [11:0] a;

    task walk_register(input integer k);
        reg [31:0] patv;
        reg [31:0] wv;
        integer q;
        begin
            // read the register first: reserved / write-only bits read 0
            apb_rd(t_off[k]); rd_pre = rd;
            check_eq(rd_pre & ~t_rdm[k], 32'd0, "reserved / write-only bits read 0");
            if (t_walk[k] == 2) begin
                if (t_mode[k] == 1) begin
                    // RW_CLAMP: the written value is clamped to min..max
                    for (q = 0; q < 8; q = q + 1) begin
                        case (q)
                            0: wv = 32'd0;
                            1: wv = t_cmin[k] - 1;
                            2: wv = t_cmin[k];
                            3: wv = (t_cmin[k] + t_cmax[k]) / 2;
                            4: wv = t_cmax[k];
                            5: wv = t_cmax[k] + 1;
                            6: wv = 32'hFFFF_FFFF;
                            default: wv = 32'h8000_0000 | t_cmin[k];
                        endcase
                        apb_wr(t_off[k], wv); apb_rd(t_off[k]);
                        check_eq(rd, clampv(wv, t_cmin[k], t_cmax[k]), "RW_CLAMP register reads the clamped value");
                    end
                    apb_wr(t_off[k], t_rst[k]);
                end else if (t_mode[k] == 2) begin
                    // RW_CONST: writes are ignored
                    for (q = 0; q < 4; q = q + 1) begin
                        case (q)
                            0: wv = 32'd0;  1: wv = 32'hFFFF_FFFF;  2: wv = t_cmin[k] + 1;  default: wv = t_cmin[k];
                        endcase
                        apb_wr(t_off[k], wv); apb_rd(t_off[k]);
                        check_eq(rd, t_cmin[k], "RW_CONST register keeps its constant");
                    end
                end else if (t_wrm[k] != 32'd0) begin
                    // RW bits: patterns written only into the RW bits (pulse bits never written)
                    for (q = 0; q < 4; q = q + 1) begin
                        case (q)
                            0: patv = 32'hA5A5_A5A5;  1: patv = 32'h5A5A_5A5A;  2: patv = 32'hFFFF_FFFF;  default: patv = 32'h0;
                        endcase
                        apb_wr(t_off[k], patv & t_wrm[k]); apb_rd(t_off[k]);
                        check_eq(rd & t_wrm[k], patv & t_wrm[k], "RW bits read back as written");
                        check_eq(rd & ~t_rdm[k], 32'd0, "reserved bits still read 0");
                    end
                    apb_wr(t_off[k], t_rst[k] & t_wrm[k]);
                    apb_rd(t_off[k]);
                    check_eq(rd & t_wrm[k], t_rst[k] & t_wrm[k], "RW bits restored to the reset value");
                end else if (t_w1c[k] != 32'd0) begin
                    // W1C bits: a write of ones with no pending event does not set anything
                    apb_wr(t_off[k], t_w1c[k]); apb_rd(t_off[k]);
                    check_eq(rd & t_w1c[k], 32'd0, "W1C bits stay 0 after writing ones with no event");
                end else if (t_rdm[k] != 32'd0) begin
                    // read-only register: a write of ones changes nothing
                    apb_wr(t_off[k], 32'hFFFF_FFFF); apb_rd(t_off[k]);
                    check_eq(rd, rd_pre, "read-only register ignores a write of all-ones");
                end
            end
        end
    endtask

    // ------------------------------------------------------------ interrupt chain helpers
    localparam [11:0] A_IRQ_STATUS = 12'h00C, A_IRQ_MASK = 12'h074, A_CSR_CTRL = 12'h004;
    localparam [11:0] A_IRQX_RAW = 12'h340, A_IRQX_FORCE = 12'h344, A_IRQX_CAUSE = 12'h348, A_IRQX_EN = 12'h34C;
    task irq_check(input [7:0] exp_status, input [8*72-1:0] msg);
        begin
            apb_rd(A_IRQ_STATUS);
            check_eq(rd, {24'd0, exp_status}, msg);
        end
    endtask
    task pulse_reg_1(input integer which);   // one-cycle pulse of a TB-driven event input
        begin
            @(posedge clk); #1;
            case (which)
                0: pre_done_pulse = 1'b1;   1: pre_error_pulse = 1'b1;  2: cr_evt_ovf = 1'b1;
                3: cr_evt_ackdrop = 1'b1;   4: cr_rdma_err_evt = 1'b1;  5: cr_evt_short = 1'b1;
                6: cr_evt_pixloss = 1'b1;   default: cr_evt_restart = 1'b1;
            endcase
            @(posedge clk); #1;
            pre_done_pulse = 1'b0; pre_error_pulse = 1'b0; cr_evt_ovf = 1'b0; cr_evt_ackdrop = 1'b0;
            cr_rdma_err_evt = 1'b0; cr_evt_short = 1'b0; cr_evt_pixloss = 1'b0; cr_evt_restart = 1'b0;
        end
    endtask

    integer plic_changes;
    reg [7:0] plic_prev = 8'd0;
    always @(posedge clk) begin
        plic_prev <= plic_irq_o;
    end

    initial begin
        load_table;
        repeat (4) @(posedge clk); #1;
        rst_n = 1'b1;
        tick(6);

        // ============================================================ PART 1: oracle walk
        // pass 1: reset values with idle inputs (before anything is written)
        for (r = 0; r < nreg; r = r + 1) begin
            if (t_walk[r] >= 1) begin
                apb_rd(t_off[r]);
                check_eq(rd & ~t_rdm[r], 32'd0, "pass 1: reserved bits read 0");
                if (t_rstm[r] != 32'd0)
                    check_eq(rd & t_rstm[r], t_rst[r] & t_rstm[r], t_name[r]);
            end
        end
        // pass 2: access types
        for (r = 0; r < nreg; r = r + 1) begin
            if (t_walk[r] >= 1) walk_register(r);
        end
        // pass 3: every unlisted word of the blocks, the DMA table and the reserved range reads 0
        for (a = 12'h000; a < 12'h380; a = a + 12'd4) begin
            if (!listed(a)) begin
                apb_rd(a);
                check_eq(rd, 32'd0, "unlisted word inside the decoded range reads 0");
            end
        end
        for (a = 12'h380; a < 12'hFFC; a = a + 12'd4) begin
            apb_rd(a);
            check_eq(rd, 32'd0, "reserved range reads 0");
        end
        apb_rd(12'hFFC); check_eq(rd, 32'd0, "0xFFC reads 0");
        // unaligned addresses read 0 as well
        for (a = 12'h001; a < 12'h380; a = a + 12'd37) begin
            if (a[1:0] != 2'b00) begin
                apb_rd(a);
                check_eq(rd, 32'd0, "unaligned address reads 0");
            end
        end
        // pass 4: writes to unlisted words, the DMA table and the reserved range change nothing
        for (r = 0; r < nreg; r = r + 1) begin
            if (t_rstm[r] != 32'd0) begin apb_rd(t_off[r]); snap[r] = rd; end
        end
        for (a = 12'h000; a < 12'h380; a = a + 12'd4) begin
            if (!listed(a)) apb_wr(a, 32'hFFFF_FFFF);
        end
        for (a = 12'h380; a < 12'hFFC; a = a + 12'd4) apb_wr(a, 32'hA5A5_A5A5);
        apb_wr(12'hFFC, 32'hFFFF_FFFF);
        for (a = 12'h001; a < 12'h380; a = a + 12'd37) begin
            if (a[1:0] != 2'b00) apb_wr(a, 32'hFFFF_FFFF);
        end
        for (r = 0; r < nreg; r = r + 1) begin
            if (t_rstm[r] != 32'd0) begin
                apb_rd(t_off[r]);
                check_eq(rd, snap[r], t_name[r]);
            end
        end
        check(n_bad_ready == 0, "PREADY was 1 on every access");
        check(n_bad_err == 0, "PSLVERR was 0 on every access");

        // ============================================================ PART 2: interrupt chain with the real CSR
        // start from a clean state: clear the IRQX / DDRX / CAMR sticky bits and the IRQ_STATUS
        apb_wr(A_IRQ_STATUS, 32'hFF); apb_wr(12'h304, 32'h1FF); apb_wr(12'h248, 32'hFFFF_FFFF);
        apb_wr(A_IRQX_CAUSE, 32'h3); apb_wr(A_IRQX_FORCE, 32'h0); apb_wr(A_IRQX_EN, 32'h0);
        apb_wr(A_IRQ_MASK, 32'hFF);
        tick(4);
        irq_check(8'h00, "IRQ_STATUS clean");
        check(plic_irq_o == 8'd0, "plic_irq_o clean");

        // [2] DMA_DONE <- pre_done_pulse
        pulse_reg_1(0); tick(3);
        irq_check(8'h04, "pre_done_pulse sets IRQ_STATUS[2]");
        check(plic_irq_o == 8'h04, "plic_irq_o[2] follows IRQ_STATUS & IRQ_MASK");
        apb_rd(A_IRQX_RAW); check_eq(rd, 32'h04, "IRQX_RAW shows plic_irq before FORCE");
        apb_wr(A_IRQ_STATUS, 32'h04); tick(2);
        irq_check(8'h00, "W1C clears IRQ_STATUS[2]");
        check(plic_irq_o == 8'd0, "plic_irq_o[2] low after W1C");

        // [3] DMA_ERROR <- pre_error_pulse, and every DDRX sticky event
        pulse_reg_1(1); tick(3);
        irq_check(8'h08, "pre_error_pulse sets IRQ_STATUS[3]");
        apb_wr(A_IRQ_STATUS, 32'h08);
        x_oob = 1'b1; tick(4);
        irq_check(8'h08, "a DDRX sticky event (OOB) sets IRQ_STATUS[3]");
        apb_rd(12'h304); check_eq(rd, 32'h08, "DDRX_STICKY[3] (OOB) set");
        apb_wr(A_IRQ_STATUS, 32'h08); apb_wr(12'h304, 32'h08); x_oob = 1'b0; tick(4);
        irq_check(8'h00, "no new DMA_ERROR after the clear");
        pre_busy = 1'b1; eng_busy = 1'b1; tick(4);
        irq_check(8'h08, "OVERLAP (preprocess busy while the engine is busy) sets IRQ_STATUS[3]");
        apb_rd(12'h304); check_eq(rd, 32'h100, "DDRX_STICKY[8] (OVERLAP) set");
        apb_wr(A_IRQ_STATUS, 32'h08); apb_wr(12'h304, 32'h100); pre_busy = 1'b0; eng_busy = 1'b0; tick(4);
        x_link_ok = 1'b1; tick(4); x_link_ok = 1'b0; tick(4);                // link up then down
        irq_check(8'h18, "link down: DMA_ERROR (DDRX LINK_DOWN) and CAM_FRAME (RESTARTED)");
        apb_wr(A_IRQ_STATUS, 32'h18); apb_wr(12'h304, 32'h1FF); apb_wr(12'h248, 32'hFFFF_FFFF);
        tick(2);

        // [4] CAM_FRAME <- DONE_SEQ change, OVERFLOW / SHORT / PIX_LOSS / RESTARTED; not ACK_DROP / RDMA_ERR
        cr_done_seq = 32'd1; tick(4);
        irq_check(8'h10, "DONE_SEQ change sets IRQ_STATUS[4]");
        apb_wr(A_IRQ_STATUS, 32'h10);
        pulse_reg_1(2); tick(3);  irq_check(8'h10, "OVERFLOW event sets IRQ_STATUS[4]");  apb_wr(A_IRQ_STATUS, 32'h10);
        pulse_reg_1(5); tick(3);  irq_check(8'h10, "SHORT_FRAME event sets IRQ_STATUS[4]"); apb_wr(A_IRQ_STATUS, 32'h10);
        pulse_reg_1(6); tick(3);  irq_check(8'h10, "PIX_LOSS event sets IRQ_STATUS[4]");  apb_wr(A_IRQ_STATUS, 32'h10);
        pulse_reg_1(7); tick(3);  irq_check(8'h10, "RESTARTED event sets IRQ_STATUS[4]"); apb_wr(A_IRQ_STATUS, 32'h10);
        pulse_reg_1(3); tick(3);  irq_check(8'h00, "ACK_DROP event does not set IRQ_STATUS[4]");
        pulse_reg_1(4); tick(3);  irq_check(8'h00, "RDMA_ERR event does not set IRQ_STATUS[4]");
        apb_rd(12'h248); check_eq(rd & 32'h1DC4, 32'h0900 | 32'h0004 | 32'h0040 | 32'h0080 | 32'h1000, "CAMR_STATUS sticky bits from the events");
        apb_wr(12'h248, 32'hFFFF_FFFF);
        // a frame counter that keeps changing every cycle gives one interrupt per change only
        cr_done_seq = 32'd2; tick(4);
        irq_check(8'h10, "second DONE_SEQ change");
        apb_wr(A_IRQ_STATUS, 32'h10); tick(6);
        irq_check(8'h00, "no event without a change");

        // [5] VID_SHELL <- vid_err_in through the 2-FF synchroniser, rising edge only
        vid_err_in = 1'b1; tick(5);
        irq_check(8'h20, "vid_err_in level sets IRQ_STATUS[5]");
        apb_wr(A_IRQ_STATUS, 32'h20); tick(12);
        irq_check(8'h00, "a vid_err level that stays high cannot re-set IRQ_STATUS[5] after the clear");
        vid_err_in = 1'b0; tick(5); vid_err_in = 1'b1; tick(5);
        irq_check(8'h20, "a new rising edge of vid_err sets IRQ_STATUS[5] again");
        apb_wr(A_IRQ_STATUS, 32'h20); vid_err_in = 1'b0; tick(5);

        // [7] source |(IRQX_CAUSE & IRQX_EN): head commit and traffic fault
        ring_wr_ptr = 32'h0000_0040; tick(6);                                    // one committed head record
        apb_rd(A_IRQX_CAUSE); check_eq(rd, 32'h1, "IRQX_CAUSE[0] HEAD_COMMIT set by the ring_wr_ptr change");
        apb_rd(12'h29C); check_eq(rd, 32'h1, "OUTR_COMMITS counts the record");
        irq_check(8'h00, "EN = 0: no IRQ_STATUS[7]");
        apb_wr(A_IRQX_EN, 32'h1); tick(6);
        irq_check(8'h80, "EN[0]: HEAD_COMMIT raises IRQ_STATUS[7]");
        check(plic_irq_o == 8'h80, "plic_irq_o[7] high");
        apb_wr(A_IRQ_STATUS, 32'h80); tick(10);
        irq_check(8'h00, "CAUSE still set: no new event after the IRQ_STATUS clear");
        apb_wr(A_IRQX_CAUSE, 32'h1); tick(4);
        ring_wr_ptr = 32'h0000_00C0; tick(6);
        irq_check(8'h80, "a new head commit raises IRQ_STATUS[7] again");
        apb_wr(A_IRQ_STATUS, 32'h80); apb_wr(A_IRQX_CAUSE, 32'h3); apb_wr(A_IRQX_EN, 32'h2); tick(4);
        // traffic fault: ENABLE with ACK_LOOP_DIS: the first request is never acknowledged
        apb_wr(12'h2C0, 32'h0); tick(4);
        apb_wr(12'h2C0, 32'h5);
        guard_wait_fault;
        apb_rd(A_IRQX_CAUSE); check_eq(rd, 32'h2, "IRQX_CAUSE[1] TRAF_FAULT set by the traffic fault");
        tick(4);
        irq_check(8'h80, "EN[1]: TRAF_FAULT raises IRQ_STATUS[7]");
        apb_rd(12'h2D4); check_eq(rd & 32'h7FF, 32'h438, "TRAF_STATUS shows the fault (state 8, fault, stale, both red)");
        apb_wr(A_IRQ_STATUS, 32'h80); apb_wr(A_IRQX_CAUSE, 32'h2); apb_wr(A_IRQX_EN, 32'h0);
        apb_wr(12'h2C0, 32'h0);                                                   // disable: fault cleared
        tick(4);
        apb_rd(12'h2D4); check_eq(rd & 32'h7FF, 32'h400, "controller disabled: IDLE, both red");

        // IRQ_MASK, FORCE and CTRL.IRQ_EN
        cr_done_seq = 32'd3; pulse_reg_1(0); tick(5);
        irq_check(8'h14, "DMA_DONE and CAM_FRAME pending");
        check(plic_irq_o == 8'h14, "plic_irq_o = IRQ_STATUS & IRQ_MASK (mask 0xFF)");
        apb_wr(A_IRQ_MASK, 32'h04); tick(2);
        check(plic_irq_o == 8'h04, "IRQ_MASK hides CAM_FRAME on plic_irq_o");
        irq_check(8'h14, "IRQ_STATUS keeps both bits whatever the mask says");
        apb_wr(A_IRQX_FORCE, 32'h40); tick(2);
        check(plic_irq_o == 8'h44, "FORCE bit 6 appears on plic_irq_o");
        apb_rd(A_IRQX_RAW); check_eq(rd, 32'h04, "IRQX_RAW is before FORCE");
        check(csr_irq === 1'b0, "aggregate irq gated by CTRL.IRQ_EN = 0 although plic_irq_o is high (D-11)");
        apb_wr(A_CSR_CTRL, 32'h4); tick(2);
        check(csr_irq === 1'b1, "aggregate irq high with CTRL.IRQ_EN = 1");
        apb_wr(A_IRQ_STATUS, 32'h14); apb_wr(A_IRQX_FORCE, 32'h0); apb_wr(A_IRQ_MASK, 32'hFF); tick(2);
        check(plic_irq_o == 8'd0 && csr_irq === 1'b0, "all clear again");
        apb_wr(A_CSR_CTRL, 32'h0);
        // FORCE all lines, one at a time, reaches plic_irq_o without any source
        for (i = 0; i < 8; i = i + 1) begin
            apb_wr(A_IRQX_FORCE, 32'd1 << i); tick(1);
            check(plic_irq_o == (8'd1 << i), "FORCE bit n drives plic_irq_o[n] alone");
        end
        apb_wr(A_IRQX_FORCE, 32'h0);
        irq_check(8'h00, "IRQ_STATUS untouched by FORCE");

        tick(3);
        $display("TB_P10_REGS_MAP: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        if (errors != 0) $fatal(1, "tb_eits_p10_regs_map failed");
        $finish;
    end

    // wait for the traffic fault (scaled time: IDLE hold 200 cycles, REQ 40 cycles)
    integer gw;
    task guard_wait_fault;
        begin
            gw = 0;
            while (t_fault !== 1'b1 && gw < 4000) begin @(posedge clk); #1; gw = gw + 1; end
            check(gw < 4000, "the traffic core raised its fault");
            tick(3);
        end
    endtask

    initial begin
        #200_000_000;
        $display("TB_P10_REGS_MAP: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $fatal(1, "timeout");
    end
endmodule
