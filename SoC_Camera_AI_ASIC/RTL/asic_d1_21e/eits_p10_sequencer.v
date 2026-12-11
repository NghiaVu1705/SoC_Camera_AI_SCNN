// eits_p10_sequencer - P8-02 graph sequencer wrapper.
//
// Owns the 84-node descriptor/parameter store and the P10 CSR/job engine.
// Adds the P8-02 policies on top of eits_p10_csr:
//   * weight-bank reload when the node layer changes or weight_valid drops:
//     LOAD -> LOADED -> COMPUTE is enforced by holding disp_ready low until
//     the weight bank returns wload_done;
//   * output commit: commit_ready is driven by output_retired, so a node is
//     marked done only after the output drain has retired its head;
//   * owner/epoch and the 84-bit scoreboard are exposed unchanged from CSR.
//
// CR-P0-07/10: the job context latched by eits_p10_csr at JOB_SUBMIT
// (START_NODE, MODEL, FRAME_ID, WROW_BASE, WPARAM_BASE, job id) and the
// per-dispatch absolute weight addressing are re-exported for the datapath.
// The weight-bank "loaded" key is {WROW_BASE, layer_id} (layer ids restart at 0
// in every model) and CTRL.SOFT_RESET invalidates the weights and abandons a
// pending reload, so a job of another model never runs on stale weights.  The
// key of a reload in flight is the live dispatch key: it cannot change while the
// reload is pending (the descriptor and the job context are stable from the
// dispatch until the job ends or SOFT_RESET abandons the reload).
//
// WP6 (contract S1.4): disp_dep_a / disp_dep_b / disp_next / wd_limit and the
// perf_* per-node cycle report are passed through to eits_p10_csr (additions
// only).
//
// The wrapper is intentionally thin; the 12-state job FSM lives in
// eits_p10_csr so it can be verified independently.
module eits_p10_sequencer #(
    parameter integer CLK_MHZ = 100,
    parameter integer JOB_START_HOLD = 16,      // see eits_p10_csr
    parameter integer OMIT_SCORE_BUSY_FAULT = 0
) (
    input  wire         clk,
    input  wire         rst_n,

    // APB
    input  wire         psel,
    input  wire         penable,
    input  wire         pwrite,
    input  wire [11:0]  paddr,
    input  wire [31:0]  pwdata,
    output wire [31:0]  prdata,
    output wire         pready,
    output wire         pslverr,

    // program/parameter table host load
    input  wire         host_valid,
    input  wire         host_is_param,
    input  wire [6:0]   host_index,
    input  wire [127:0] host_wdata,
    output wire [83:0]  desc_written,
    output wire [83:0]  param_written,
    output wire         param_all_valid,

    // node dispatch to the numeric engine
    output wire         disp_valid,
    input  wire         disp_ready,
    output wire [7:0]   disp_node,
    output wire [7:0]   disp_layer,
    output wire [3:0]   disp_op,
    output wire [3:0]   disp_profile,
    output wire [7:0]   disp_flags,
    output wire         disp_src_arena,
    output wire         disp_dst_arena,
    output wire         disp_src_b_arena,
    output wire [7:0]   disp_c,
    output wire [9:0]   disp_h,
    output wire [9:0]   disp_w,
    output wire [6:0]   disp_k,
    output wire [4:0]   disp_g,
    output wire [9:0]   disp_tile_count,
    output wire [7:0]   disp_param_idx,
    output wire [31:0]  disp_param_w0,
    output wire [31:0]  disp_param_w1,
    output wire [31:0]  disp_param_w2,
    output wire [31:0]  disp_param_w3,
    input  wire         node_done,
    input  wire         node_fault,
    input  wire [7:0]   ext_fault_code,
    input  wire         engine_progress,

    // weight bank reload handshake
    output wire         wload_req,
    output wire [7:0]   wload_layer,
    output wire [7:0]   wload_param_idx,
    output wire [9:0]   wload_row_base,
    output wire [9:0]   wload_rows,
    input  wire         wload_done,
    input  wire         wload_error,
    output wire         weight_valid,

    // output drain commit
    input  wire         output_retired,

    // owner / quiescence
    input  wire         owner_grant,
    input  wire         quiescent,
    output wire         owner_req,
    output wire         owner_active,

    // status / IRQ
    input  wire         dma_owner,
    input  wire         output_pending,
    input  wire [31:0]  dma_status,
    input  wire         dma_done,
    input  wire         dma_error,
    input  wire         cam_frame,
    input  wire         vid_shell,
    input  wire         spool_event,
    output wire         irq,
    output wire         irq_done,
    output wire         irq_fault,
    output wire         irq_watchdog,
    output wire [7:0]   plic_irq,

    output wire [14:0]  fault_info,
    output wire [7:0]   cur_node,
    output wire [83:0]  score_done,
    output wire [83:0]  score_busy,
    output wire [83:0]  score_fault,
    output wire [31:0]  owner_status,
    output wire [31:0]  prog_base,
    output wire [31:0]  param_base,
    output wire [7:0]   prog_count,
    output wire [7:0]   param_count,
    output wire         busy,

    // CR-P0-07 / CR-P0-10 job context (see eits_p10_csr)
    output wire         job_start,
    output wire [7:0]   job_start_node,
    output wire [1:0]   job_model,
    output wire [15:0]  job_frame_id,
    output wire [11:0]  job_wrow_base,
    output wire [19:0]  job_wparam_base,
    output wire [31:0]  job_id,
    output wire [12:0]  disp_wrow_abs,
    output wire [20:0]  disp_wparam_off,
    output wire         ctrl_soft_reset,

    // WP6 / contract S1.4 additions (see eits_p10_csr)
    output wire [7:0]   disp_dep_a,
    output wire [7:0]   disp_dep_b,
    output wire [7:0]   disp_next,
    output wire [31:0]  wd_limit,
    input  wire         perf_valid,
    input  wire [7:0]   perf_node,
    input  wire [31:0]  perf_cycles
);
    wire         desc_req, desc_ready, desc_valid;
    wire [6:0]   desc_idx;
    wire [127:0] desc_data;
    wire         param_req, param_ready, param_valid;
    wire [6:0]   param_idx;
    wire [127:0] param_data;

    // CR-P0-01: APB host-load window wins over the legacy external port.
    wire         csr_host_valid, csr_host_is_param;
    wire [6:0]   csr_host_index;
    wire [127:0] csr_host_wdata;
    wire         store_host_valid = csr_host_valid | host_valid;
    wire         store_host_is_param = csr_host_valid ? csr_host_is_param : host_is_param;
    wire [6:0]   store_host_index = csr_host_valid ? csr_host_index : host_index;
    wire [127:0] store_host_wdata = csr_host_valid ? csr_host_wdata : host_wdata;

    // {WROW_BASE, layer_id} of the weights the bank holds.
    reg  [19:0]  loaded_key;
    reg          weight_ok;
    reg          wload_pending;
    reg          wload_fault;

    wire [11:0]  job_wrow_w;
    wire         csr_soft_reset;
    wire [19:0]  disp_key = {job_wrow_w, disp_layer};

    wire layer_mismatch = (disp_key != loaded_key) || !weight_ok;
    wire need_reload = disp_valid && layer_mismatch && !wload_pending && !wload_fault;

    assign wload_req       = need_reload;
    assign wload_layer     = disp_layer;
    assign wload_param_idx = disp_param_idx;
    assign wload_row_base  = disp_param_w2[9:0];
    assign wload_rows      = disp_param_w2[19:10];
    assign weight_valid    = weight_ok;
    assign job_wrow_base   = job_wrow_w;
    assign ctrl_soft_reset = csr_soft_reset;

    // Hold dispatch until the weight bank has acknowledged the layer.
    wire disp_ready_gated = disp_ready && !layer_mismatch;

    // The CSR's disp_ready is the external ready gated by the weight state.
    wire   commit_ready = output_retired;
    wire   node_fault_csr = node_fault | wload_fault;

    always @(posedge clk) begin
        if (!rst_n) begin
            loaded_key   <= 20'hFFFFF;
            weight_ok    <= 1'b0;
            wload_pending<= 1'b0;
            wload_fault  <= 1'b0;
        end else begin
            if (need_reload) begin
                wload_pending <= 1'b1;
                weight_ok     <= 1'b0;
            end
            if (wload_pending && wload_done) begin
                loaded_key    <= disp_key;
                weight_ok     <= 1'b1;
                wload_pending <= 1'b0;
            end
            if (wload_pending && wload_error) begin
                weight_ok     <= 1'b0;
                wload_pending <= 1'b0;
                wload_fault   <= 1'b1;
            end
            if (wload_fault && !disp_valid) wload_fault <= 1'b0;
            // CTRL.SOFT_RESET: the bank content is no longer trusted and an
            // in-flight reload is abandoned (the datapath aborts its loader on
            // the same ctrl_soft_reset pulse; a late done/error is ignored).
            if (csr_soft_reset) begin
                weight_ok     <= 1'b0;
                wload_pending <= 1'b0;
            end
        end
    end

    eits_p10_prog_store u_store (
        .clk(clk), .rst_n(rst_n),
        .host_valid(store_host_valid), .host_is_param(store_host_is_param),
        .host_index(store_host_index), .host_wdata(store_host_wdata),
        .desc_written(desc_written), .param_written(param_written),
        .param_all_valid(param_all_valid),
        .desc_req(desc_req), .desc_ready(desc_ready), .desc_idx(desc_idx),
        .desc_valid(desc_valid), .desc_data(desc_data),
        .param_req(param_req), .param_ready(param_ready), .param_idx(param_idx),
        .param_valid(param_valid), .param_data(param_data)
    );

    eits_p10_csr #(.CLK_MHZ(CLK_MHZ), .JOB_START_HOLD(JOB_START_HOLD), .OMIT_SCORE_BUSY_FAULT(OMIT_SCORE_BUSY_FAULT)) u_csr (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr),
        .pwdata(pwdata), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .desc_req(desc_req), .desc_ready(desc_ready), .desc_idx(desc_idx),
        .desc_valid(desc_valid), .desc_data(desc_data), .desc_written(desc_written),
        .param_req(param_req), .param_ready(param_ready), .param_idx(param_idx),
        .param_valid(param_valid), .param_data(param_data),
        .param_written(param_written), .param_all_valid(param_all_valid),
        .disp_valid(disp_valid), .disp_ready(disp_ready_gated), .disp_node(disp_node),
        .disp_layer(disp_layer), .disp_op(disp_op), .disp_profile(disp_profile),
        .disp_flags(disp_flags), .disp_src_arena(disp_src_arena),
        .disp_dst_arena(disp_dst_arena), .disp_src_b_arena(disp_src_b_arena),
        .disp_c(disp_c), .disp_h(disp_h), .disp_w(disp_w), .disp_k(disp_k),
        .disp_g(disp_g), .disp_tile_count(disp_tile_count),
        .disp_param_idx(disp_param_idx), .disp_param_w0(disp_param_w0),
        .disp_param_w1(disp_param_w1), .disp_param_w2(disp_param_w2),
        .disp_param_w3(disp_param_w3),
        .node_done(node_done), .node_fault(node_fault_csr),
        .ext_fault_code(wload_fault ? 8'h09 : ext_fault_code),
        .engine_progress(engine_progress), .commit_ready(commit_ready),
        .owner_grant(owner_grant), .quiescent(quiescent),
        .owner_req(owner_req), .owner_active(owner_active),
        .weight_valid(weight_ok), .dma_owner(dma_owner),
        .output_pending(output_pending), .dma_status(dma_status),
        .dma_done(dma_done), .dma_error(dma_error), .cam_frame(cam_frame),
        .vid_shell(vid_shell), .spool_event(spool_event),
        .irq(irq), .irq_done(irq_done), .irq_fault(irq_fault),
        .irq_watchdog(irq_watchdog), .plic_irq(plic_irq),
        .fault_info(fault_info), .cur_node(cur_node),
        .score_done(score_done), .score_busy(score_busy), .score_fault(score_fault),
        .owner_status(owner_status), .prog_base(prog_base), .param_base(param_base),
        .prog_count(prog_count), .param_count(param_count), .busy(busy),
        .host_valid(csr_host_valid), .host_is_param(csr_host_is_param),
        .host_index(csr_host_index), .host_wdata(csr_host_wdata),
        .job_start(job_start), .job_start_node(job_start_node),
        .job_model(job_model), .job_frame_id(job_frame_id),
        .job_wrow_base(job_wrow_w), .job_wparam_base(job_wparam_base),
        .job_id(job_id), .disp_wrow_abs(disp_wrow_abs),
        .disp_wparam_off(disp_wparam_off), .ctrl_soft_reset(csr_soft_reset),
        .disp_dep_a(disp_dep_a), .disp_dep_b(disp_dep_b), .disp_next(disp_next),
        .wd_limit(wd_limit),
        .perf_valid(perf_valid), .perf_node(perf_node), .perf_cycles(perf_cycles)
    );

endmodule
