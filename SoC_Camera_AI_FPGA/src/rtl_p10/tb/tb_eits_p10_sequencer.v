`timescale 1ns/1ps
// Self-checking TB for eits_p10_sequencer: two-node job, layer-change weight
// reload on both nodes, output_retired commit gating, scoreboard and done IRQ.
//
// P8-02b additions (end of the test): the weight-bank "loaded" key is
// {WROW_BASE, layer_id}, so a job of another model whose first layer id is
// also 0 reloads the weights; CTRL.SOFT_RESET invalidates the weights and
// abandons an in-flight reload (a late wload_done is ignored); the per-dispatch
// absolute weight row address follows WROW_BASE.
//
// Build against the legacy (pre-P8-02b) RTL with +define+EITS_TB_LEGACY_RTL:
// the new output ports are then not connected and the checks that read them
// are compiled out (every other check stays active).
//
// Fix round / WP6 (end of the test): disp_dep_a/b, disp_next, wd_limit and the
// perf_* store pass through the sequencer; a node_exec-like environment (disp_ready
// held as a level until disp_valid falls, registered wload echo, node_done after
// disp_valid fell: contract S1.4) completes a job with weight reloads; the commit
// waits for output_retired for as long as it takes; S_OWNER waits for quiescent;
// weight_valid drops with a reload error.  Build against the RTL of the campaign
// wave A with +define+EITS_TB_PRE_WP6: only the WP6 ports are then left unconnected.
`ifdef EITS_TB_LEGACY_RTL
 `define EITS_TB_NO_WP6
`endif
`ifdef EITS_TB_PRE_WP6
 `define EITS_TB_NO_WP6
`endif
module tb_eits_p10_sequencer;
    reg clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;

    integer checks = 0;
    integer errors = 0;
    // A check passes only when `cond` is exactly 1 (an X result is a failure).
    task check(input cond, input [1023:0] msg);
        begin
            checks = checks + 1;
            if (cond !== 1'b1) begin
                errors = errors + 1;
                $display("FAIL: %0s at t=%0t", msg, $time);
            end
        end
    endtask

    function [7:0] crc8_120(input [119:0] d);
        integer i;
        reg [7:0] c;
        reg b;
        begin
            c = 8'hFF;
            for (i = 119; i >= 0; i = i - 1) begin
                b = d[i] ^ c[7];
                c = {c[6:0], 1'b0};
                if (b) c = c ^ 8'h07;
            end
            crc8_120 = c;
        end
    endfunction

    reg         psel, penable, pwrite;
    reg  [11:0] paddr;
    reg  [31:0] pwdata;
    wire [31:0] prdata;
    wire        pready, pslverr;

    reg         host_valid, host_is_param;
    reg  [6:0]  host_index;
    reg  [127:0] host_wdata;
    wire [83:0] desc_written, param_written;
    wire        param_all_valid;

    wire        disp_valid;
    reg         disp_ready;
    wire [7:0]  disp_node, disp_layer;
    wire [3:0]  disp_op, disp_profile;
    wire [7:0]  disp_flags, disp_c, disp_param_idx;
    wire        disp_src_arena, disp_dst_arena, disp_src_b_arena;
    wire [9:0]  disp_h, disp_w, disp_tile_count;
    wire [6:0]  disp_k;
    wire [4:0]  disp_g;
    wire [31:0] disp_param_w0, disp_param_w1, disp_param_w2, disp_param_w3;

    reg         node_done, node_fault;
    reg  [7:0]  ext_fault_code;
    reg         engine_progress;

    wire        wload_req;
    wire [7:0]  wload_layer, wload_param_idx;
    wire [9:0]  wload_row_base, wload_rows;
    reg         wload_done, wload_error;
    wire        weight_valid;

    reg         output_retired;
    reg         owner_grant, quiescent, dma_owner, output_pending;
    reg  [31:0] dma_status;
    reg         dma_done, dma_error, cam_frame, vid_shell, spool_event;
    wire        irq, irq_done, irq_fault, irq_watchdog;
    wire [7:0]  plic_irq;
    wire [14:0] fault_info;
    wire [7:0]  cur_node;
    wire [83:0] score_done, score_busy, score_fault;
    wire [31:0] owner_status, prog_base, param_base;
    wire [7:0]  prog_count, param_count;

    // CR-P0-07 / CR-P0-10 exports (not driven when EITS_TB_LEGACY_RTL is set)
    wire        job_start, ctrl_soft_reset;
    wire [7:0]  job_start_node;
    wire [1:0]  job_model;
    wire [15:0] job_frame_id;
    wire [11:0] job_wrow_base;
    wire [19:0] job_wparam_base;
    wire [31:0] job_id;
    wire [12:0] disp_wrow_abs;
    wire [20:0] disp_wparam_off;

    wire        owner_req_w, owner_active_w;
    // WP6 ports (contract S1.4)
    reg         perf_valid = 1'b0;
    reg  [7:0]  perf_node = 8'd0;
    reg  [31:0] perf_cycles = 32'd0;
    wire [7:0]  disp_dep_a, disp_dep_b, disp_next;
    wire [31:0] wd_limit;

    eits_p10_sequencer #(.CLK_MHZ(100)) u_seq (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr),
        .pwdata(pwdata), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .host_valid(host_valid), .host_is_param(host_is_param),
        .host_index(host_index), .host_wdata(host_wdata),
        .desc_written(desc_written), .param_written(param_written),
        .param_all_valid(param_all_valid),
        .disp_valid(disp_valid), .disp_ready(disp_ready),
        .disp_node(disp_node), .disp_layer(disp_layer), .disp_op(disp_op),
        .disp_profile(disp_profile), .disp_flags(disp_flags),
        .disp_src_arena(disp_src_arena), .disp_dst_arena(disp_dst_arena),
        .disp_src_b_arena(disp_src_b_arena), .disp_c(disp_c),
        .disp_h(disp_h), .disp_w(disp_w), .disp_k(disp_k), .disp_g(disp_g),
        .disp_tile_count(disp_tile_count), .disp_param_idx(disp_param_idx),
        .disp_param_w0(disp_param_w0), .disp_param_w1(disp_param_w1),
        .disp_param_w2(disp_param_w2), .disp_param_w3(disp_param_w3),
        .node_done(node_done), .node_fault(node_fault),
        .ext_fault_code(ext_fault_code), .engine_progress(engine_progress),
        .wload_req(wload_req), .wload_layer(wload_layer),
        .wload_param_idx(wload_param_idx), .wload_row_base(wload_row_base),
        .wload_rows(wload_rows), .wload_done(wload_done),
        .wload_error(wload_error), .weight_valid(weight_valid),
        .output_retired(output_retired),
        .owner_grant(owner_grant), .quiescent(quiescent),
        .owner_req(owner_req_w), .owner_active(owner_active_w),
        .dma_owner(dma_owner), .output_pending(output_pending),
        .dma_status(dma_status), .dma_done(dma_done), .dma_error(dma_error),
        .cam_frame(cam_frame), .vid_shell(vid_shell), .spool_event(spool_event),
        .irq(irq), .irq_done(irq_done), .irq_fault(irq_fault),
        .irq_watchdog(irq_watchdog), .plic_irq(plic_irq),
        .fault_info(fault_info), .cur_node(cur_node),
        .score_done(score_done), .score_busy(score_busy), .score_fault(score_fault),
        .owner_status(owner_status), .prog_base(prog_base), .param_base(param_base),
        .prog_count(prog_count), .param_count(param_count)
`ifndef EITS_TB_LEGACY_RTL
        ,
        .job_start(job_start), .job_start_node(job_start_node),
        .job_model(job_model), .job_frame_id(job_frame_id),
        .job_wrow_base(job_wrow_base), .job_wparam_base(job_wparam_base),
        .job_id(job_id), .disp_wrow_abs(disp_wrow_abs),
        .disp_wparam_off(disp_wparam_off), .ctrl_soft_reset(ctrl_soft_reset)
`endif
`ifndef EITS_TB_NO_WP6
        ,
        .disp_dep_a(disp_dep_a), .disp_dep_b(disp_dep_b), .disp_next(disp_next),
        .wd_limit(wd_limit),
        .perf_valid(perf_valid), .perf_node(perf_node), .perf_cycles(perf_cycles)
`endif
    );

    // ---------------------------------------------------------------- APB tasks
    task apb_write(input [11:0] a, input [31:0] d);
        begin
            @(negedge clk);
            psel = 1; penable = 0; pwrite = 1; paddr = a; pwdata = d;
            @(negedge clk);
            penable = 1;
            @(negedge clk);
            psel = 0; penable = 0; pwrite = 0;
            @(negedge clk);
        end
    endtask

    task apb_read(input [11:0] a, output [31:0] d);
        begin
            @(negedge clk);
            psel = 1; penable = 0; pwrite = 0; paddr = a;
            @(negedge clk);
            penable = 1;
            #1 d = prdata;
            @(negedge clk);
            psel = 0; penable = 0;
            @(negedge clk);
        end
    endtask

    function [127:0] make_desc(
        input [7:0] node, input [7:0] layer, input [3:0] op, input [3:0] profile,
        input [7:0] flags, input [7:0] dep_a, input [7:0] dep_b,
        input [7:0] param_idx, input [7:0] c, input [9:0] h, input [9:0] w,
        input [5:0] kf, input [3:0] g, input [9:0] tile, input [7:0] nxt
    );
        reg [127:0] d;
        begin
            d = {node, layer, op, profile, flags, 1'b0, 1'b0, dep_a, dep_b,
                 1'b0, param_idx, 5'd0, c, h, w, kf, g, tile, nxt, 8'd0};
            d[7:0] = crc8_120(d[127:8]);
            make_desc = d;
        end
    endfunction

    function [127:0] make_param(
        input [7:0] cin, input [3:0] sh, input [3:0] sw,
        input [7:0] pt, input [7:0] pl,
        input [9:0] ih, input [9:0] iw, input [3:0] kh, input [3:0] kw,
        input [9:0] wbase, input [9:0] wrows, input [11:0] pbase,
        input [9:0] srows, input [1:0] halo, input [9:0] scols
    );
        begin
            make_param = {{10'd0, scols, halo, srows},
                          {pbase, wrows, wbase},
                          {4'd0, kw, kh, iw, ih},
                          {pl, pt, sw, sh, cin}};
        end
    endfunction

    task load_desc(input [6:0] idx, input [127:0] d);
        begin
            @(negedge clk);
            host_valid = 1; host_is_param = 0; host_index = idx; host_wdata = d;
            @(negedge clk);
            host_valid = 0;
            @(negedge clk);
        end
    endtask

    task load_param(input [6:0] idx, input [127:0] d);
        begin
            @(negedge clk);
            host_valid = 1; host_is_param = 1; host_index = idx; host_wdata = d;
            @(negedge clk);
            host_valid = 0;
            @(negedge clk);
        end
    endtask

    // ---------------------------------------------------------------- responders
    reg       ne_mode = 1'b0;       // node_exec-like environment (fix round, see below)
    integer wload_count = 0;
    integer done_count = 0;
    reg [7:0] wload_layers [0:63];
    reg       inject_wload_error = 0;
    reg       wload_hold = 0;       // P8-02b hook: delay the weight-bank answer

    always @(posedge clk) begin
        if (!ne_mode) begin
            wload_done <= 1'b0;
            wload_error <= 1'b0;
        end
        if (wload_req && !ne_mode) begin
            wload_layers[wload_count] = wload_layer;
            wload_count = wload_count + 1;
            repeat (4) @(posedge clk);
            while (wload_hold) @(posedge clk);
            if (inject_wload_error) wload_error <= 1'b1;
            else                   wload_done <= 1'b1;
            @(posedge clk);
            wload_done <= 1'b0;
            wload_error <= 1'b0;
        end
    end

    always @(posedge clk) begin
        if (!ne_mode) begin
            node_done <= 1'b0;
            node_fault <= 1'b0;
        end
        if (disp_valid && disp_ready && weight_valid && !ne_mode) begin
            repeat (12) @(posedge clk);
            node_done <= 1'b1;
            done_count = done_count + 1;
            @(posedge clk);
            node_done <= 1'b0;
        end
    end

    // node_exec-like environment (contract S1.4 'dispatch handshake rule'): the descriptor is
    // latched in the first clock of disp_valid while idle, disp_ready is then held as a LEVEL
    // until disp_valid falls, wload_done is a registered echo of wload_req (one clock later,
    // also for rows = 0) and node_done is raised only after disp_valid fell.
    reg [1:0]  ne_st = 2'd0;
    integer    ne_cnt = 0;
    integer    ne_nodes = 0;
    integer    ne_reloads = 0;
    reg [7:0]  ne_da [0:7];
    reg [7:0]  ne_db [0:7];
    reg [7:0]  ne_nx [0:7];
    always @(posedge clk) begin
        if (ne_mode) begin
            wload_done <= wload_req;
            if (wload_req) ne_reloads = ne_reloads + 1;
            node_done <= 1'b0;
            case (ne_st)
                2'd0: if (disp_valid) begin
                          ne_st <= 2'd1;
                          disp_ready <= 1'b1;
`ifndef EITS_TB_NO_WP6
                          ne_da[ne_nodes[2:0]] <= disp_dep_a;
                          ne_db[ne_nodes[2:0]] <= disp_dep_b;
                          ne_nx[ne_nodes[2:0]] <= disp_next;
`endif
                      end
                2'd1: if (!disp_valid) begin
                          disp_ready <= 1'b0;
                          ne_cnt <= 8;
                          ne_st <= 2'd2;
                      end
                default: begin
                          if (ne_cnt == 0) begin
                              node_done <= 1'b1;
                              ne_nodes = ne_nodes + 1;
                              ne_st <= 2'd0;
                          end else begin
                              ne_cnt <= ne_cnt - 1;
                          end
                      end
            endcase
        end
    end

`ifndef EITS_TB_LEGACY_RTL
    // job_start against the datapath reset window of S1.3 (dp_rst_n low 8 clocks after ctrl_soft_reset)
    integer sq_tcyc = 0;
    always @(negedge clk) sq_tcyc = sq_tcyc + 1;
    reg [4:0] sq_dpw = 5'd0;
    integer sq_js_in_window = 0, sq_js_total = 0, sq_soft_clk = 0, sq_js_clk = 0;
    always @(posedge clk) begin
        if (ctrl_soft_reset) sq_dpw <= 5'd8;
        else if (sq_dpw != 5'd0) sq_dpw <= sq_dpw - 5'd1;
        if (job_start && sq_dpw != 5'd0) sq_js_in_window = sq_js_in_window + 1;
        if (job_start) begin sq_js_total = sq_js_total + 1; sq_js_clk = sq_tcyc; end
        if (ctrl_soft_reset) sq_soft_clk = sq_tcyc;
    end
`endif

    // wload_req is a one-clock pulse (contract S1.4)
    reg     wr_q = 1'b0;
    integer wr_viol = 0;
    always @(posedge clk) begin
        wr_q <= wload_req;
        if (wload_req && wr_q) wr_viol = wr_viol + 1;
    end

    reg [31:0] rd;
    reg [127:0] d0, d1, d2, p0, p1;
    integer i, dc;
    integer wc;
    reg     job_ok;

    // last absolute weight row seen while a node was being dispatched
    reg [12:0] last_wrow_abs;
`ifndef EITS_TB_LEGACY_RTL
    always @(posedge clk) if (disp_valid) last_wrow_abs <= disp_wrow_abs;
`endif

    // submit a job and wait for JOB_DONE_ID == id (or time out)
    task run_job(input [31:0] id, output ok);
        integer k;
        reg [31:0] r;
        begin
            apb_write(12'h014, id);
            k = 0; r = 32'd0;
            while (r != id && k < 400) begin
                repeat (20) @(posedge clk);
                apb_read(12'h018, r);
                k = k + 1;
            end
            ok = (r == id);
        end
    endtask

    initial begin
        psel = 0; penable = 0; pwrite = 0; paddr = 0; pwdata = 0;
        host_valid = 0; host_is_param = 0; host_index = 0; host_wdata = 0;
        disp_ready = 1; node_done = 0; node_fault = 0; ext_fault_code = 0;
        engine_progress = 0; output_retired = 0;
        owner_grant = 1; quiescent = 1; dma_owner = 0; output_pending = 0;
        dma_status = 0; dma_done = 0; dma_error = 0; cam_frame = 0;
        vid_shell = 0; spool_event = 0;

        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (5) @(posedge clk);

        d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd0, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'd1);
        d1 = make_desc(8'd1, 8'd1, 4'd1, 4'd4, 8'h00, 8'd0, 8'hFF,
                       8'd1, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        p0 = make_param(8'd24, 4'd1, 4'd1, 8'd0, 8'd0, 10'd12, 10'd20,
                        4'd3, 4'd3, 10'd0, 10'd16, 12'd0, 10'd12, 2'd0, 10'd20);
        p1 = make_param(8'd24, 4'd1, 4'd1, 8'd0, 8'd0, 10'd12, 10'd20,
                        4'd3, 4'd3, 10'd16, 10'd16, 12'd0, 10'd12, 2'd0, 10'd20);
        load_desc(7'd0, d0);
        load_desc(7'd1, d1);
        for (i = 0; i < 84; i = i + 1) load_param(i[6:0], p0);
        load_param(7'd1, p1);

        apb_write(12'h004, 32'h0000_0005);
        apb_write(12'h050, 32'h1000_0000);
        apb_write(12'h078, 32'h1020_0000);
        apb_write(12'h014, 32'h0000_0001);

        // Wait for the first node_done, then verify COMMIT is gated by
        // output_retired before releasing it.
        i = 0;
        while (done_count < 1 && i < 8000) begin
            @(posedge clk);
            i = i + 1;
        end
        check(i < 8000, "first node done");
        repeat (20) @(posedge clk);
        apb_read(12'h018, rd);
        check(rd == 32'd0, "JOB_DONE held while output_retired=0");
        output_retired = 1;

        i = 0;
        apb_read(12'h018, rd);
        while (rd != 32'd1 && i < 8000) begin
            repeat (20) @(posedge clk);
            apb_read(12'h018, rd);
            i = i + 1;
        end
        check(i < 8000, "job completes");
        check(rd == 32'd1, "JOB_DONE_ID=1");
        check(wload_count == 2, "two weight reloads");
        check(wload_layers[0] == 8'd0, "first reload layer 0");
        check(wload_layers[1] == 8'd1, "second reload layer 1");
        check(weight_valid == 1'b1, "weight_valid set");
        check(score_done[1:0] == 2'b11, "both scoreboard bits done");
        check(cur_node == 8'd1, "cur_node=1");
        apb_read(12'h00C, rd);
        check(rd[0] == 1'b1, "JOB_DONE IRQ status");
        check(irq_done == 1'b1, "PLIC source 4");
        apb_read(12'h068, rd);
        check(rd[4] == 1'b1, "OWNER_STATUS.PARAM_VALID");

        // Soft reset and a weight reload error -> FAULT 0x09.
        apb_write(12'h004, 32'h0000_0007);
        repeat (5) @(posedge clk);
        inject_wload_error = 1;
        d0 = make_desc(8'd0, 8'd2, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd0, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        load_desc(7'd0, d0);
        apb_write(12'h014, 32'h0000_0002);
        i = 0;
        apb_read(12'h01C, rd);
        while (rd[7:0] != 8'h09 && i < 4000) begin
            repeat (20) @(posedge clk);
            apb_read(12'h01C, rd);
            i = i + 1;
        end
        check(i < 4000, "weight reload fault reached");
        check(rd[7:0] == 8'h09, "FAULT cause 0x09");
        check(weight_valid === 1'b0, "weight_valid is 0 after a weight reload error");
        inject_wload_error = 0;

        // ============================================================
        // P8-02b: weight-bank policy across jobs and models
        // ============================================================
        apb_write(12'h004, 32'h0000_0007);            // SOFT_RESET + ENABLE + IRQ_EN
        repeat (5) @(posedge clk);
        output_retired = 1;
        // two single-node programs, both with layer id 0 and no dependency
        d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd0, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        d1 = make_desc(8'd1, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd1, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        load_desc(7'd0, d0);
        load_desc(7'd1, d1);
        apb_write(12'h010, 32'h0000_0000);
        apb_write(12'h090, 32'h0000_0000);

        wc = wload_count;
        run_job(32'h101, job_ok);
        check(job_ok, "first job after SOFT_RESET completes");
        check(wload_count == wc + 1, "first job after SOFT_RESET reloads the weights");
        run_job(32'h102, job_ok);
        check(job_ok, "repeated job completes");
        check(wload_count == wc + 1, "same WROW_BASE and layer id: no second reload");

        // another model: WROW_BASE differs, first layer id is 0 again
        apb_write(12'h090, 32'h0000_03FA);                  // 1018
        apb_write(12'h010, {16'h0001, 6'd0, 2'd1, 8'd1});    // MODEL 1, START_NODE 1
        run_job(32'h103, job_ok);
        check(job_ok, "job of another model completes");
        check(wload_count == wc + 2,
              "another model with the same layer id 0 reloads the weights");
        check(wload_layers[wload_count - 1] == 8'd0, "reload requests layer 0");
`ifndef EITS_TB_LEGACY_RTL
        check(last_wrow_abs == 13'd1034, "disp_wrow_abs = WROW_BASE 1018 + weight_row_base 16");
        check(job_wrow_base == 12'd1018 && job_model == 2'd1 && job_frame_id == 16'h0001 &&
              job_start_node == 8'd1, "sequencer re-exports the latched job context");
`endif

        // SOFT_RESET invalidates the loaded weights
        check(weight_valid == 1'b1, "weights valid after a completed job");
        apb_write(12'h004, 32'h0000_0007);
        repeat (3) @(posedge clk);
        check(weight_valid == 1'b0, "SOFT_RESET invalidates the loaded weights");
        wc = wload_count;
        run_job(32'h104, job_ok);
        check(job_ok, "job after SOFT_RESET completes");
        check(wload_count == wc + 1, "weights are reloaded after SOFT_RESET");

        // SOFT_RESET while a reload is in flight: the reload is abandoned
        apb_write(12'h004, 32'h0000_0007);
        repeat (3) @(posedge clk);
        wload_hold = 1;
        wc = wload_count;
        apb_write(12'h014, 32'h0000_0110);
        i = 0;
        while (wload_count == wc && i < 400) begin @(posedge clk); i = i + 1; end
        check(i < 400, "reload requested for the job that is aborted");
        apb_write(12'h004, 32'h0000_0007);
        repeat (3) @(posedge clk);
        wload_hold = 0;                                    // the late answer arrives now
        repeat (10) @(posedge clk);
        check(weight_valid == 1'b0, "late wload_done after SOFT_RESET is ignored");
        wc = wload_count;
        run_job(32'h111, job_ok);
        check(job_ok, "job after an abandoned reload completes");
        check(wload_count == wc + 1, "an abandoned reload is requested again");

        // ============================================================
        // Fix round / WP6
        // ============================================================
        apb_write(12'h004, 32'h0000_0007);
        repeat (5) @(posedge clk);
        output_retired = 1;
        // three-node chain 0 -> 1 -> 2, layer ids 0, 1, 2 (a reload per node), dependencies 0 <- 1 <- 2
        d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd0, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'd1);
        d1 = make_desc(8'd1, 8'd1, 4'd0, 4'd0, 8'h00, 8'd0, 8'hFF,
                       8'd1, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'd2);
        d2 = make_desc(8'd2, 8'd2, 4'd0, 4'd0, 8'h00, 8'd1, 8'd0,
                       8'd2, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        load_desc(7'd0, d0); load_desc(7'd1, d1); load_desc(7'd2, d2);
        apb_write(12'h010, 32'h0000_0000);
        apb_write(12'h090, 32'h0000_0000);
        apb_write(12'h06C, 32'd4096);

        // S_OWNER waits for quiescent (the engine is not quiescent: no dispatch, owner request stays up)
        quiescent = 0; dc = done_count;
        apb_write(12'h014, 32'h0000_0201);
        repeat (400) @(posedge clk);
        check(done_count == dc, "quiescent low: no node is dispatched");
        check(owner_req_w === 1'b1 && owner_active_w === 1'b1, "quiescent low: the owner request stays up");
        quiescent = 1;
        i = 0; rd = 32'd0;
        while (rd != 32'h0000_0201 && i < 400) begin
            repeat (20) @(posedge clk);
            apb_read(12'h018, rd);
            i = i + 1;
        end
        check(rd == 32'h0000_0201, "the job completes when quiescent rises");

        // the commit waits for output_retired for as long as it takes (longer than the next node's CRC phase)
        apb_write(12'h004, 32'h0000_0007);
        repeat (5) @(posedge clk);
        output_retired = 0; dc = done_count;
        apb_write(12'h014, 32'h0000_0202);
        repeat (700) @(posedge clk);
        apb_read(12'h018, rd);
        check(rd != 32'h0000_0202, "JOB_DONE_ID is not updated while output_retired is low");
        check(done_count == dc + 1 && cur_node == 8'd0, "only node 0 was dispatched; the chain waits in COMMIT");
        check(score_done[2:0] == 3'b000, "no done bit is set while output_retired is low");
        output_retired = 1;
        i = 0; rd = 32'd0;
        while (rd != 32'h0000_0202 && i < 400) begin
            repeat (20) @(posedge clk);
            apb_read(12'h018, rd);
            i = i + 1;
        end
        check(rd == 32'h0000_0202 && score_done[2:0] == 3'b111, "the chain completes when output_retired rises");

        // node_exec-like environment: level-held disp_ready, registered wload echo, node_done after disp_valid fell
        apb_write(12'h004, 32'h0000_0007);
        repeat (5) @(posedge clk);
        disp_ready = 0; ne_mode = 1; ne_nodes = 0; ne_reloads = 0;
        apb_write(12'h014, 32'h0000_0203);
        i = 0; rd = 32'd0;
        while (rd != 32'h0000_0203 && i < 400) begin
            repeat (20) @(posedge clk);
            apb_read(12'h018, rd);
            i = i + 1;
        end
        check(rd == 32'h0000_0203, "level-held disp_ready: the 3-node job with a reload per node completes");
        check(ne_nodes == 3 && ne_reloads == 3, "three nodes dispatched, three reloads answered by the registered echo");
        apb_read(12'h01C, rd); check(rd == 32'd0, "no FAULT with the level-held handshake");
`ifndef EITS_TB_NO_WP6
        check(ne_da[0] === 8'hFF && ne_db[0] === 8'hFF && ne_nx[0] === 8'd1,
              "node 0: disp_dep_a/b 0xFF, disp_next 1 pass through the sequencer");
        check(ne_da[1] === 8'd0 && ne_db[1] === 8'hFF && ne_nx[1] === 8'd2,
              "node 1: disp_dep_a 0, disp_dep_b 0xFF, disp_next 2");
        check(ne_da[2] === 8'd1 && ne_db[2] === 8'd0 && ne_nx[2] === 8'hFF,
              "node 2: disp_dep_a 1, disp_dep_b 0, disp_next 0xFF (last node)");
`endif
        ne_mode = 0; disp_ready = 1;
        check(wr_viol == 0, "wload_req was a one-clock pulse throughout");

`ifndef EITS_TB_LEGACY_RTL
        // CTRL.SOFT_RESET followed at once by JOB_SUBMIT: job_start stays out of the datapath reset window
        i = sq_js_total;
        apb_write(12'h004, 32'h0000_0007);
        apb_write(12'h014, 32'h0000_0204);
        i = 0; rd = 32'd0;
        while (rd != 32'h0000_0204 && i < 400) begin
            repeat (20) @(posedge clk);
            apb_read(12'h018, rd);
            i = i + 1;
        end
        check(rd == 32'h0000_0204, "SOFT_RESET then JOB_SUBMIT at once: the job completes");
        check(sq_js_in_window == 0, "no job_start pulse falls inside the datapath reset window");
        check(sq_js_clk - sq_soft_clk >= 9, "job_start comes at least 9 clocks after ctrl_soft_reset");
`endif

`ifndef EITS_TB_NO_WP6
        // wd_limit follows WATCHDOG; the perf_* report reaches PERF_DATA through the sequencer
        check(wd_limit === 32'd4096, "wd_limit = WATCHDOG (4096)");
        apb_write(12'h06C, 32'h0102_0304);
        check(wd_limit === 32'h0102_0304, "wd_limit = WATCHDOG (32 bit)");
        apb_write(12'h06C, 32'd4096);
        @(negedge clk); perf_valid = 1'b1; perf_node = 8'd2; perf_cycles = 32'hA5A5_5A5A;
        @(negedge clk); perf_valid = 1'b0; perf_node = 8'd0; perf_cycles = 32'd0;
        repeat (2) @(negedge clk);
        apb_write(12'h098, 32'd2);
        apb_read(12'h09C, rd);
        check(rd === 32'hA5A5_5A5A, "perf_valid/perf_node/perf_cycles reach PERF_DATA through the sequencer");
`endif

        repeat (10) @(posedge clk);
        if (errors == 0) begin
            $display("TB_P10_SEQ: PASS checks=%0d errors=%0d", checks, errors);
            $finish;
        end else begin
            $display("TB_P10_SEQ: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_SEQ failed");
        end
    end

    initial begin
        #30_000_000;
        $display("TB_P10_SEQ: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $fatal(1, "TB_P10_SEQ timeout");
    end
endmodule
