// VW-01 + VW-04: Functional coverage & positive/negative FAULT_INFO (0x01..0x0B) monitor for P10.
// Synthesizable/Verilator-compatible SV assertions using native `cover` directives (--coverage-user)
// plus final summary check.
module p10_func_cov_engine (
    input wire        clk,
    input wire        rst_n,
    input wire        psel,
    input wire        penable,
    input wire        pwrite,
    input wire        host_valid,
    input wire        host_is_param,
    input wire        param_all_valid,
    input wire        mem_rd_req_valid,
    input wire        mem_rd_req_ready,
    input wire        mem_rd_data_valid,
    input wire        mem_rd_data_ready,
    input wire        mem_rd_data_last,
    input wire        mem_rd_data_error,
    input wire        mem_wr_valid,
    input wire        mem_wr_ready,
    input wire [31:0] mem_wr_mask,
    input wire        mem_wr_last,
    input wire        mem_wr_rsp_done,
    input wire        mem_wr_rsp_error,
    input wire        ring_ack_valid,
    input wire        ext_dma_done,
    input wire        ext_dma_error,
    input wire        ext_cam_frame,
    input wire        ext_vid_shell,
    input wire        ext_spool_event,
    input wire        irq_done,
    input wire        irq_fault,
    input wire        irq_watchdog,
    input wire [7:0]  plic_irq,
    input wire [14:0] fault_info,
    input wire        busy,
    input wire        quiescent,
    input wire [7:0]  head_count
);
    reg       prev_busy_q = 1'b0;
    reg       saw_fault_q = 1'b0;
    reg [7:0] prev_head_q = 8'd0;

    // Bin hit flags for self-reporting at simulation end (persisted across multi-run coverage merge via `cover`)
    integer cov_hits [0:39];
    integer bi;
    initial for (bi = 0; bi < 40; bi = bi + 1) cov_hits[bi] = 0;

    always @(posedge clk) begin
        if (rst_n) begin
            prev_busy_q <= busy;
            prev_head_q <= head_count;
            if (fault_info[7:0] != 8'd0) saw_fault_q <= 1'b1;
            else if (irq_done)           saw_fault_q <= 1'b0;

            // VW-04: Positive + all 11 FAULT_INFO codes 0x01..0x0B + recovery
            if (irq_done && fault_info == 15'd0) begin
                cover (1'b1); cov_hits[0] = cov_hits[0] + 1;
            end
            if (fault_info[7:0] == 8'h01) begin cover (1'b1); cov_hits[1]  = cov_hits[1]  + 1; end
            if (fault_info[7:0] == 8'h02) begin cover (1'b1); cov_hits[2]  = cov_hits[2]  + 1; end
            if (fault_info[7:0] == 8'h03) begin cover (1'b1); cov_hits[3]  = cov_hits[3]  + 1; end
            if (fault_info[7:0] == 8'h04 && fault_info[9:8] == 2'd2) begin
                cover (1'b1); cov_hits[4] = cov_hits[4] + 1; // CSR watchdog
            end
            if (fault_info[7:0] == 8'h04 && fault_info[9:8] == 2'd0) begin
                cover (1'b1); cov_hits[5] = cov_hits[5] + 1; // Engine stall / ceiling watchdog
            end
            if (fault_info[7:0] == 8'h05) begin cover (1'b1); cov_hits[6]  = cov_hits[6]  + 1; end
            if (fault_info[7:0] == 8'h06) begin cover (1'b1); cov_hits[7]  = cov_hits[7]  + 1; end
            if (fault_info[7:0] == 8'h07) begin cover (1'b1); cov_hits[8]  = cov_hits[8]  + 1; end
            if (fault_info[7:0] == 8'h08) begin cover (1'b1); cov_hits[9]  = cov_hits[9]  + 1; end
            if (fault_info[7:0] == 8'h09) begin cover (1'b1); cov_hits[10] = cov_hits[10] + 1; end
            if (fault_info[7:0] == 8'h0A) begin cover (1'b1); cov_hits[11] = cov_hits[11] + 1; end
            if (fault_info[7:0] == 8'h0B) begin cover (1'b1); cov_hits[12] = cov_hits[12] + 1; end
            if (saw_fault_q && irq_done && fault_info[7:0] == 8'd0) begin
                cover (1'b1); cov_hits[13] = cov_hits[13] + 1; // Post-fault recovery to clean job completion
            end

            // VW-01: Engine FSM, APB, Host-Load, DDR RD/WR handshake + backpressure, Ring, Events, PLIC
            if (!prev_busy_q && busy)            begin cover (1'b1); cov_hits[14] = cov_hits[14] + 1; end
            if (prev_busy_q && !busy && quiescent) begin cover (1'b1); cov_hits[15] = cov_hits[15] + 1; end
            if (psel && penable && pwrite)       begin cover (1'b1); cov_hits[16] = cov_hits[16] + 1; end
            if (psel && penable && !pwrite)      begin cover (1'b1); cov_hits[17] = cov_hits[17] + 1; end
            if (host_valid && !host_is_param)    begin cover (1'b1); cov_hits[18] = cov_hits[18] + 1; end
            if (host_valid && host_is_param)     begin cover (1'b1); cov_hits[19] = cov_hits[19] + 1; end
            if (param_all_valid)                 begin cover (1'b1); cov_hits[20] = cov_hits[20] + 1; end
            if (mem_rd_req_valid && mem_rd_req_ready)   begin cover (1'b1); cov_hits[21] = cov_hits[21] + 1; end
            if (mem_rd_req_valid && !mem_rd_req_ready)  begin cover (1'b1); cov_hits[22] = cov_hits[22] + 1; end
            if (mem_rd_data_valid && mem_rd_data_ready) begin cover (1'b1); cov_hits[23] = cov_hits[23] + 1; end
            if (mem_rd_data_valid && !mem_rd_data_ready)begin cover (1'b1); cov_hits[24] = cov_hits[24] + 1; end
            if (mem_rd_data_valid && mem_rd_data_last)  begin cover (1'b1); cov_hits[25] = cov_hits[25] + 1; end
            if (mem_rd_data_valid && mem_rd_data_error) begin cover (1'b1); cov_hits[26] = cov_hits[26] + 1; end
            if (mem_wr_valid && mem_wr_ready)           begin cover (1'b1); cov_hits[27] = cov_hits[27] + 1; end
            if (mem_wr_valid && !mem_wr_ready)          begin cover (1'b1); cov_hits[28] = cov_hits[28] + 1; end
            if (mem_wr_valid && (mem_wr_mask != 32'hFFFF_FFFF) && (mem_wr_mask != 32'd0)) begin
                cover (1'b1); cov_hits[29] = cov_hits[29] + 1; // partial byte enable
            end
            if (mem_wr_valid && mem_wr_last)            begin cover (1'b1); cov_hits[30] = cov_hits[30] + 1; end
            if (mem_wr_rsp_done && !mem_wr_rsp_error)   begin cover (1'b1); cov_hits[31] = cov_hits[31] + 1; end
            if (mem_wr_rsp_error)                       begin cover (1'b1); cov_hits[32] = cov_hits[32] + 1; end
            if (ring_ack_valid)                         begin cover (1'b1); cov_hits[33] = cov_hits[33] + 1; end
            if (head_count != prev_head_q)              begin cover (1'b1); cov_hits[34] = cov_hits[34] + 1; end
            if (irq_fault && irq_watchdog)              begin cover (1'b1); cov_hits[35] = cov_hits[35] + 1; end
            if (|plic_irq[7:0])                         begin cover (1'b1); cov_hits[36] = cov_hits[36] + 1; end
            if (ext_dma_done || ext_dma_error || ext_cam_frame || ext_vid_shell || ext_spool_event) begin
                cover (1'b1); cov_hits[37] = cov_hits[37] + 1;
            end
        end
    end

    final begin
        integer hit_cnt;
        hit_cnt = 0;
        for (bi = 0; bi < 38; bi = bi + 1) if (cov_hits[bi] > 0) hit_cnt = hit_cnt + 1;
        $display("P10_ENG_FUNC_COV: bins_hit=%0d/38 faults_01_0B=%0d%0d%0d%0d%0d%0d%0d%0d%0d%0d%0d clean=%0d rec=%0d",
                 hit_cnt,
                 (cov_hits[1]>0), (cov_hits[2]>0), (cov_hits[3]>0),
                 ((cov_hits[4]>0)||(cov_hits[5]>0)),
                 (cov_hits[6]>0), (cov_hits[7]>0), (cov_hits[8]>0), (cov_hits[9]>0),
                 (cov_hits[10]>0), (cov_hits[11]>0), (cov_hits[12]>0),
                 (cov_hits[0]>0), (cov_hits[13]>0));
    end
endmodule

`ifdef P10_BIND_FUNC_COV
bind eits_engine_top_full p10_func_cov_engine u_p10_func_cov (
    .clk(clk), .rst_n(rst_n),
    .psel(psel), .penable(penable), .pwrite(pwrite),
    .host_valid(host_valid), .host_is_param(host_is_param), .param_all_valid(param_all_valid),
    .mem_rd_req_valid(mem_rd_req_valid), .mem_rd_req_ready(mem_rd_req_ready),
    .mem_rd_data_valid(mem_rd_data_valid), .mem_rd_data_ready(mem_rd_data_ready),
    .mem_rd_data_last(mem_rd_data_last), .mem_rd_data_error(mem_rd_data_error),
    .mem_wr_valid(mem_wr_valid), .mem_wr_ready(mem_wr_ready),
    .mem_wr_mask(mem_wr_mask), .mem_wr_last(mem_wr_last),
    .mem_wr_rsp_done(mem_wr_rsp_done), .mem_wr_rsp_error(mem_wr_rsp_error),
    .ring_ack_valid(ring_ack_valid),
    .ext_dma_done(ext_dma_done), .ext_dma_error(ext_dma_error),
    .ext_cam_frame(ext_cam_frame), .ext_vid_shell(ext_vid_shell), .ext_spool_event(ext_spool_event),
    .irq_done(irq_done), .irq_fault(irq_fault), .irq_watchdog(irq_watchdog),
    .plic_irq(plic_irq), .fault_info(fault_info),
    .busy(busy), .quiescent(quiescent), .head_count(head_count)
);
`endif

// SoC/Subsystem functional coverpoint monitors (VW-01 + VW-04)
module p10_func_cov_apbdec (
    input wire clk,
    input wire rst_n,
    input wire psel,
    input wire penable,
    input wire csr_psel,
    input wire pre_psel,
    input wire camr_psel,
    input wire outr_psel,
    input wire traf_psel,
    input wire ddrx_psel,
    input wire irqx_psel,
    input wire pready,
    input wire pslverr
);
    integer apb_bins [0:7];
    integer ai;
    initial for (ai = 0; ai < 8; ai = ai + 1) apb_bins[ai] = 0;

    always @(posedge clk) begin
        if (rst_n && psel && penable && pready) begin
            if (csr_psel)  begin cover (1'b1); apb_bins[0] = apb_bins[0] + 1; end
            if (pre_psel)  begin cover (1'b1); apb_bins[1] = apb_bins[1] + 1; end
            if (camr_psel) begin cover (1'b1); apb_bins[2] = apb_bins[2] + 1; end
            if (outr_psel) begin cover (1'b1); apb_bins[3] = apb_bins[3] + 1; end
            if (traf_psel) begin cover (1'b1); apb_bins[4] = apb_bins[4] + 1; end
            if (ddrx_psel) begin cover (1'b1); apb_bins[5] = apb_bins[5] + 1; end
            if (irqx_psel) begin cover (1'b1); apb_bins[6] = apb_bins[6] + 1; end
            if (pslverr || !(csr_psel || pre_psel || camr_psel || outr_psel || traf_psel || ddrx_psel || irqx_psel)) begin
                cover (1'b1); apb_bins[7] = apb_bins[7] + 1; // Negative bin: unmapped APB slot / slave error
            end
        end
    end

    final begin
        integer h;
        h = 0;
        for (ai = 0; ai < 8; ai = ai + 1) if (apb_bins[ai] > 0) h = h + 1;
        $display("P10_APB_FUNC_COV: bins_hit=%0d/8 csr=%0d pre=%0d camr=%0d outr=%0d traf=%0d ddrx=%0d irqx=%0d unmap_err=%0d",
                 h, apb_bins[0]>0, apb_bins[1]>0, apb_bins[2]>0, apb_bins[3]>0,
                 apb_bins[4]>0, apb_bins[5]>0, apb_bins[6]>0, apb_bins[7]>0);
    end
endmodule

module p10_func_cov_guard (
    input wire       hclk,
    input wire       hresetn,
    input wire [1:0] htrans,
    input wire [1:0] b_htrans,
    input wire       hready,
    input wire       hresp,
    input wire       st_window_err
);
    integer gd_bins [0:1];
    initial begin gd_bins[0] = 0; gd_bins[1] = 0; end

    always @(posedge hclk) begin
        if (hresetn) begin
            if (b_htrans[1] && !hresp && hready) begin
                cover (1'b1); gd_bins[0] = gd_bins[0] + 1; // Positive: legal 1 GiB DDR window access
            end
            if (st_window_err) begin
                cover (1'b1); gd_bins[1] = gd_bins[1] + 1; // Negative: OOB window error
            end
        end
    end

    final begin
        $display("P10_GUARD_FUNC_COV: legal=%0d oob_err=%0d", (gd_bins[0]>0), (gd_bins[1]>0));
    end
endmodule

module p10_func_cov_pre (
    input wire clk,
    input wire rst_n,
    input wire busy,
    input wire done_pulse,
    input wire error_pulse
);
    integer pre_bins [0:2];
    initial begin pre_bins[0] = 0; pre_bins[1] = 0; pre_bins[2] = 0; end

    always @(posedge clk) begin
        if (rst_n) begin
            if (busy)        begin cover (1'b1); pre_bins[0] = pre_bins[0] + 1; end
            if (done_pulse)  begin cover (1'b1); pre_bins[1] = pre_bins[1] + 1; end // Positive: frame/ROI done
            if (error_pulse) begin cover (1'b1); pre_bins[2] = pre_bins[2] + 1; end // Negative: PRE config/addr error
        end
    end

    final begin
        $display("P10_PRE_FUNC_COV: busy=%0d done=%0d err=%0d", (pre_bins[0]>0), (pre_bins[1]>0), (pre_bins[2]>0));
    end
endmodule

`ifdef P10_BIND_SOC_FUNC_COV
bind eits_p10_apb_dec p10_func_cov_apbdec u_p10_cov_apbdec (
    .clk(clk), .rst_n(rst_n), .psel(psel), .penable(penable),
    .csr_psel(csr_psel), .pre_psel(pre_psel), .camr_psel(camr_psel), .outr_psel(outr_psel),
    .traf_psel(traf_psel), .ddrx_psel(ddrx_psel), .irqx_psel(irqx_psel),
    .pready(pready), .pslverr(pslverr)
);
bind eits_p10_ddr_h_guard p10_func_cov_guard u_p10_cov_guard (
    .hclk(hclk), .hresetn(hresetn), .htrans(htrans), .b_htrans(b_htrans),
    .hready(hready), .hresp(hresp), .st_window_err(st_window_err)
);
`endif
`ifdef P10_BIND_PRE_FUNC_COV
bind eits_p10_preprocess p10_func_cov_pre u_p10_cov_pre (
    .clk(clk), .rst_n(rst_n), .busy(busy), .done_pulse(done_pulse), .error_pulse(error_pulse)
);
`endif
