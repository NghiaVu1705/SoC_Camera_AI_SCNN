`timescale 1ns/1ps
// Self-checking TB for eits_p10_crc8_120 + eits_p10_prog_store + eits_p10_csr.
// Covers: table load/readback, CRC engine, a two-node job, scoreboard/IRQ,
// and the descriptor/shape/watchdog/owner fault paths.
//
// P8-01b / P8-02b additions (sections 11..20 below): SCOREBOARD2 layout
// (ICD D.3), dependency-not-done -> FAULT 0x05 without a hang, C <= 128,
// JOB_DESC/WROW_BASE/WPARAM_BASE, job entry at START_NODE, the scoreboard
// `done` rule of Spec D.11, START_NODE >= PROG_COUNT, next_node loop guard,
// and CTRL.SOFT_RESET against a coincident watchdog expiry.
//
// Build against the legacy (pre-P8-01b) RTL with +define+EITS_TB_LEGACY_RTL:
// the new output ports are then not connected and the checks that read them
// are compiled out; every APB-visible check stays active, so the run shows
// which as-built behaviours the new checks catch.
//
// Fix round / WP6 additions (sections 21..35 at the end of the test): the
// S1.4 ports (wd_limit, disp_dep_a/b, disp_next, perf_*) and PERF_IDX/PERF_DATA,
// job_start against the datapath reset window, job id / owner_tag only for an
// accepted submit, node_fault in every active state, exact watchdog timing and its
// coincidence with FSM events, descriptor limit boundaries, owner gating, busy
// bit at faults, IRQ details and the status bits.  Build against the RTL of the
// campaign wave A (before the fix round) with +define+EITS_TB_PRE_WP6: the WP6
// ports are then not connected and only the checks that read them are compiled
// out, so every behavioural fix of the round shows up as a failing check.
`ifdef EITS_TB_LEGACY_RTL
 `define EITS_TB_NO_WP6
`endif
`ifdef EITS_TB_PRE_WP6
 `define EITS_TB_NO_WP6
`endif
module tb_eits_p10_csr;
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

    // ---------------------------------------------------------------- CRC golden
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

    // ---------------------------------------------------------------- DUT signals
    reg         psel, penable, pwrite;
    reg  [11:0] paddr;
    reg  [31:0] pwdata;
    wire [31:0] prdata;
    wire        pready, pslverr;

    wire        desc_req, param_req;
    wire        desc_ready_w, param_ready_w;
    wire [6:0]  desc_idx, param_idx;
    wire        desc_valid, param_valid;
    wire [127:0] desc_data, param_data;
    wire [83:0] desc_written, param_written;
    wire        param_all_valid;

    wire        disp_valid;
    reg         disp_ready;
    wire [7:0]  disp_node, disp_layer, disp_flags, disp_c, disp_param_idx;
    wire [3:0]  disp_op, disp_profile;
    wire [9:0]  disp_h, disp_w, disp_tile_count;
    wire [6:0]  disp_k;
    wire [4:0]  disp_g;
    wire        disp_src_arena, disp_dst_arena, disp_src_b_arena;
    wire [31:0] disp_param_w0, disp_param_w1, disp_param_w2, disp_param_w3;

    reg         owner_grant, quiescent, weight_valid, dma_owner, output_pending;
    reg         dma_done, dma_error, cam_frame, vid_shell, spool_event;
    reg         engine_progress, commit_ready;
    reg         node_done, node_fault;
    reg  [7:0]  ext_fault_code;
    // fix-round hooks: node_done / node_fault driven straight from the stimulus
    // (the responder registers node_done / node_fault one clock later)
    reg         nd_direct = 1'b0, nf_direct = 1'b0;
    // WP6 ports (contract S1.4)
    reg         perf_valid = 1'b0;
    reg  [7:0]  perf_node = 8'd0;
    reg  [31:0] perf_cycles = 32'd0;
    wire [7:0]  disp_dep_a, disp_dep_b, disp_next;
    wire [31:0] wd_limit;

    wire        irq, irq_done, irq_fault, irq_watchdog;
    wire [7:0]  plic_irq;
    wire [14:0] fault_info;
    wire [7:0]  cur_node;
    wire [83:0] score_done, score_busy, score_fault;
    wire [31:0] owner_status, prog_base, param_base;
    wire [7:0]  prog_count, param_count;
    wire        owner_req, owner_active;
    wire        busy;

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

    // host load
    reg         host_valid;
    reg         host_is_param;
    reg  [6:0]  host_index;
    reg  [127:0] host_wdata;

    eits_p10_prog_store u_store (
        .clk(clk), .rst_n(rst_n),
        .host_valid(host_valid), .host_is_param(host_is_param),
        .host_index(host_index), .host_wdata(host_wdata),
        .desc_written(desc_written), .param_written(param_written),
        .param_all_valid(param_all_valid),
        .desc_req(desc_req), .desc_ready(desc_ready_w), .desc_idx(desc_idx),
        .desc_valid(desc_valid), .desc_data(desc_data),
        .param_req(param_req), .param_ready(param_ready_w), .param_idx(param_idx),
        .param_valid(param_valid), .param_data(param_data)
    );

    eits_p10_csr #(.CLK_MHZ(100)) u_csr (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr),
        .pwdata(pwdata), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .desc_req(desc_req), .desc_ready(desc_ready_w), .desc_idx(desc_idx),
        .desc_valid(desc_valid), .desc_data(desc_data), .desc_written(desc_written),
        .param_req(param_req), .param_ready(param_ready_w), .param_idx(param_idx),
        .param_valid(param_valid), .param_data(param_data),
        .param_written(param_written), .param_all_valid(param_all_valid),
        .disp_valid(disp_valid), .disp_ready(disp_ready), .disp_node(disp_node),
        .disp_layer(disp_layer), .disp_op(disp_op), .disp_profile(disp_profile),
        .disp_flags(disp_flags), .disp_src_arena(disp_src_arena),
        .disp_dst_arena(disp_dst_arena), .disp_src_b_arena(disp_src_b_arena),
        .disp_c(disp_c), .disp_h(disp_h), .disp_w(disp_w), .disp_k(disp_k),
        .disp_g(disp_g), .disp_tile_count(disp_tile_count),
        .disp_param_idx(disp_param_idx), .disp_param_w0(disp_param_w0),
        .disp_param_w1(disp_param_w1), .disp_param_w2(disp_param_w2),
        .disp_param_w3(disp_param_w3),
        .node_done(node_done | nd_direct), .node_fault(node_fault | nf_direct),
        .ext_fault_code(ext_fault_code), .engine_progress(engine_progress),
        .commit_ready(commit_ready),
        .owner_grant(owner_grant), .quiescent(quiescent),
        .owner_req(owner_req), .owner_active(owner_active),
        .weight_valid(weight_valid), .dma_owner(dma_owner),
        .output_pending(output_pending), .dma_status(32'h0000_0003),
        .dma_done(dma_done), .dma_error(dma_error), .cam_frame(cam_frame),
        .vid_shell(vid_shell), .spool_event(spool_event),
        .irq(irq), .irq_done(irq_done), .irq_fault(irq_fault),
        .irq_watchdog(irq_watchdog), .plic_irq(plic_irq),
        .fault_info(fault_info), .cur_node(cur_node),
        .score_done(score_done), .score_busy(score_busy), .score_fault(score_fault),
        .owner_status(owner_status), .prog_base(prog_base), .param_base(param_base),
        .prog_count(prog_count), .param_count(param_count), .busy(busy)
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

    // ---------------------------------------------------------------- CRC unit check
    reg         crc_tb_start;
    wire        crc_tb_busy, crc_tb_done;
    wire [7:0]  crc_tb_value;
    reg  [119:0] crc_tb_data;

    eits_p10_crc8_120 u_crc_tb (
        .clk(clk), .rst_n(rst_n), .start(crc_tb_start), .data(crc_tb_data),
        .busy(crc_tb_busy), .done(crc_tb_done), .crc(crc_tb_value)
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

    // ---------------------------------------------------------------- descriptor builder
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

    task soft_reset;
        begin
            apb_write(12'h004, 32'h0000_0007);
            repeat (3) @(posedge clk);
        end
    endtask

    // ---------------------------------------------------------------- dispatch responder
    // done_req / fault_req are one-shot hooks for the P8-01b tests: a test
    // raises them for one clock to deliver node_done / node_fault by hand
    // (e.g. to release an engine that is held with respond_dispatch = 0).
    reg respond_dispatch;
    reg done_req = 1'b0;
    reg fault_req = 1'b0;
    integer dispatch_count;
    always @(posedge clk) begin
        node_done <= done_req;
        node_fault <= fault_req;
        if (disp_valid && disp_ready && respond_dispatch) begin
            dispatch_count = dispatch_count + 1;
            repeat (12) @(posedge clk);
            node_done <= 1'b1;
            @(posedge clk);
            node_done <= 1'b0;
        end
    end

    // ---------------------------------------------------------------- P8-01b helpers
    reg [31:0] wf_fault, wf_done;       // result of wait_fault_or_done
    integer    wf_polls;

    // pulse counters for the exported one-cycle pulses (always 0 for legacy RTL)
    integer job_start_cnt = 0;
    integer soft_pulse_cnt = 0;
    // job context as seen in the clock of the job_start pulse
    reg [7:0]  snap_start;
    reg [1:0]  snap_model;
    reg [15:0] snap_frame;
    reg [11:0] snap_wrow;
    reg [19:0] snap_wparam;
    reg [31:0] snap_id;
`ifndef EITS_TB_LEGACY_RTL
    always @(posedge clk) begin
        if (job_start) begin
            job_start_cnt = job_start_cnt + 1;
            snap_start <= job_start_node; snap_model <= job_model; snap_frame <= job_frame_id;
            snap_wrow <= job_wrow_base; snap_wparam <= job_wparam_base; snap_id <= job_id;
        end
        if (ctrl_soft_reset) soft_pulse_cnt = soft_pulse_cnt + 1;
    end
`endif

    // Poll FAULT_INFO and JOB_DONE_ID until a fault cause appears, the job id
    // completes, or max_polls polls (about 28 clocks each) have elapsed.
    task wait_fault_or_done(input [31:0] id, input integer max_polls);
        integer k;
        reg [31:0] r1, r2;
        begin
            k = 0; r1 = 32'd0; r2 = 32'd0;
            while (r1[7:0] == 8'h00 && r2 != id && k < max_polls) begin
                repeat (20) @(posedge clk);
                apb_read(12'h01C, r1);
                apb_read(12'h018, r2);
                k = k + 1;
            end
            wf_polls = k; wf_fault = r1; wf_done = r2;
        end
    endtask

    // One clock pulse of node_done / node_fault delivered through the hooks.
    task pulse_done;
        begin
            @(negedge clk); done_req = 1'b1;
            @(negedge clk); done_req = 1'b0;
            repeat (3) @(posedge clk);
        end
    endtask

    task pulse_fault(input [7:0] code);
        begin
            ext_fault_code = code;
            @(negedge clk); fault_req = 1'b1;
            @(negedge clk); fault_req = 1'b0;
            repeat (3) @(posedge clk);
        end
    endtask

    // wait until some node is busy (dispatched and executing)
    task wait_busy;
        integer k;
        begin
            k = 0;
            while (score_busy == 84'd0 && k < 3000) begin @(posedge clk); k = k + 1; end
            check(k < 3000, "a node reaches DISPATCH and becomes busy");
        end
    endtask

    // ---------------------------------------------------------------- test
    reg [31:0] rd, rd2, rd_before;
    reg [127:0] d0, d1, p0, p1;
    reg [127:0] d2, d3, d70, d83, d1b, p5;
    integer i, wait_cnt;
    reg [7:0] crc_expected;
    integer disp_before, wd_hits, sweep;

    // ---------------------------------------------------------------- fix-round helpers
    integer tcyc = 0;                   // TB time in clocks (negedge count)
    always @(negedge clk) tcyc = tcyc + 1;

`ifndef EITS_TB_LEGACY_RTL
    // F-02: model of the datapath reset window of eits_p10_dp_reset (STRETCH = 8):
    // dp_rst_n is low in the 8 clocks that follow the clock in which ctrl_soft_reset
    // is 1; a job_start pulse that falls in it is lost.
    reg [4:0] dpw = 5'd0;
    integer   js_in_window = 0;         // job_start pulses inside that window
    integer   js_total = 0;             // all job_start pulses
    integer   soft_clk = 0;             // TB clock of the last ctrl_soft_reset pulse
    integer   js_clk = 0;               // TB clock of the last job_start pulse
    always @(posedge clk) begin
        if (ctrl_soft_reset) dpw <= 5'd8;
        else if (dpw != 5'd0) dpw <= dpw - 5'd1;
        if (job_start && dpw != 5'd0) js_in_window = js_in_window + 1;
        if (job_start) begin js_total = js_total + 1; js_clk = tcyc; end
        if (ctrl_soft_reset) soft_clk = tcyc;
    end
`endif

    // F-06: the done bit of the node CUR_NODE moves to is clear in the very clock
    // CUR_NODE shows it (sampled at every negedge while the job executes)
    reg [7:0]  mon_cn_q = 8'd0;
    reg [83:0] mon_done_q = 84'd0;
    integer    mon_move_cases = 0;      // moves onto a node whose done bit was set
    integer    mon_move_bad = 0;
    always @(negedge clk) begin
        if (rst_n) begin
            if (busy === 1'b1 && cur_node !== mon_cn_q && cur_node < 8'd84) begin
                if (mon_done_q[cur_node] === 1'b1) mon_move_cases = mon_move_cases + 1;
                if (score_done[cur_node] !== 1'b0) mon_move_bad = mon_move_bad + 1;
            end
            mon_cn_q <= cur_node;
            mon_done_q <= score_done;
        end
    end

    // single-node (or chained) descriptor + parameter row `idx` (param_idx = idx)
    task ld_node(input [6:0] idx, input [7:0] nxt, input [7:0] da, input [7:0] db);
        begin
            load_desc(idx, make_desc({1'b0, idx}, 8'd0, 4'd0, 4'd0, 8'h00, da, db, {1'b0, idx},
                                     8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, nxt));
            load_param(idx, p0);
        end
    endtask

    // program START_NODE, submit and wait for completion / fault (result in wf_*)
    task run_node(input [7:0] start, input [31:0] id);
        begin
            apb_write(12'h010, {16'd0, 8'd0, start});
            apb_write(12'h014, id);
            wait_fault_or_done(id, 100);
        end
    endtask

    // first clock of a state: we return at the negedge of that clock
    task wait_owner_req;
        integer k;
        begin
            k = 0;
            @(negedge clk);
            while (owner_req !== 1'b1 && k < 4000) begin @(negedge clk); k = k + 1; end
            check(k < 4000, "the job reaches S_OWNER");
        end
    endtask

    task wait_disp_valid;
        integer k;
        begin
            k = 0;
            @(negedge clk);
            while (disp_valid !== 1'b1 && k < 4000) begin @(negedge clk); k = k + 1; end
            check(k < 4000, "the job reaches S_DISPATCH");
        end
    endtask

    integer j, nbad, ncase, dur, t_a, t_b, js0b, dsp0;
    reg [31:0] r1, r2, r3, cyc1, cyc2;
    reg [7:0]  tag0;
    reg [6:0]  ep0b;
    reg        exp_act;
    reg [127:0] dd;

    // check with the sweep value printed on failure
    task checkj(input cond, input [1023:0] msg, input integer v);
        begin
            if (cond !== 1'b1) $display("      (sweep value %0d)", v);
            check(cond, msg);
        end
    endtask

    // number of clocks owner_req stays high while the job waits (no grant) under WATCHDOG w
    task meas_owner(input integer w, output integer d);
        begin
            env_default; owner_grant = 0;
            bnd_begin(32'h0000_0410 + w, w, 8'd2);
            wait_owner_req;
            d = 1;
            @(negedge clk);
            while (owner_req === 1'b1 && d < 3000) begin d = d + 1; @(negedge clk); end
            bnd_finish(32'h0000_0410 + w);
            env_default;
        end
    endtask

    // restore the default environment (responder on, everything granted and ready)
    task env_default;
        begin
            respond_dispatch = 1; owner_grant = 1; quiescent = 1; disp_ready = 1;
            commit_ready = 1; engine_progress = 0; weight_valid = 1;
            nd_direct = 1'b0; nf_direct = 1'b0;
        end
    endtask

    // boundary-sweep runs: the watchdog is W, an event of the given kind arrives
    // `off` clocks after the first clock of the waiting state; the event is in time
    // for off <= W and late for off > W (the expiry decision is taken in clock t0+W)
    reg [31:0] bd_fault, bd_done, bd_ist;

    task bnd_begin(input [31:0] id, input integer w, input [7:0] start);
        begin
            soft_reset();
            apb_write(12'h06C, w);
            apb_write(12'h010, {16'd0, 8'd0, start});
            apb_write(12'h014, id);
        end
    endtask

    task bnd_finish(input [31:0] id);
        begin
            wait_fault_or_done(id, 60);
            bd_fault = wf_fault; bd_done = wf_done;
            apb_read(12'h00C, bd_ist);
            apb_write(12'h06C, 32'd4096);
        end
    endtask

    // kind 0: owner_grant pulse, 1: engine node_fault pulse (code 0x08)
    task bnd_owner(input [31:0] id, input integer w, input integer off, input integer kind);
        begin
            env_default; owner_grant = 0;
            bnd_begin(id, w, 8'd2);
            wait_owner_req;
            repeat (off) @(negedge clk);
            if (kind == 0) owner_grant = 1;
            else begin ext_fault_code = 8'h08; nf_direct = 1; end
            @(negedge clk);
            owner_grant = 0; nf_direct = 0;
            bnd_finish(id);
            env_default;
        end
    endtask

    // S_OWNER stalls (no grant); a second JOB_SUBMIT is written so that its busy fault is raised in
    // clock t0+off (the APB access is in clock t0+off-1): FAULT 0x06 up to the expiry clock, 0x04 after
    task bnd_owner_sub(input [31:0] id, input integer w, input integer off);
        begin
            env_default; owner_grant = 0;
            bnd_begin(id, w, 8'd2);
            wait_owner_req;
            repeat (off - 2) @(negedge clk);
            psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = 12'h014; pwdata = id + 32'h0000_1000;
            @(negedge clk);
            penable = 1'b1;
            @(negedge clk);
            psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
            @(negedge clk);
            bnd_finish(id);
            env_default;
        end
    endtask

    // S_OWNER stalls (no grant); CTRL.SOFT_RESET is written so that ctrl_soft_reset is high in clock t0+off
    // (the APB access is in clock t0+off-1): the reset must win over an expiry in the same clock, and an
    // expiry before it is cleared by it; either way the engine is idle afterwards, without FAULT
    reg [31:0] rs_status, rs_fault, rs_ist;
    task bnd_owner_rst(input [31:0] id, input integer w, input integer off);
        begin
            env_default; owner_grant = 0;
            bnd_begin(id, w, 8'd2);
            wait_owner_req;
            repeat (off - 2) @(negedge clk);
            psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = 12'h004; pwdata = 32'h0000_0007;
            @(negedge clk);
            penable = 1'b1;
            @(negedge clk);
            psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
            repeat (6) @(negedge clk);
            apb_read(12'h008, rs_status);
            apb_read(12'h01C, rs_fault);
            apb_read(12'h00C, rs_ist);
            apb_write(12'h06C, 32'd4096);
            env_default;
        end
    endtask

    // DISPATCH: a one-clock disp_ready (handshake) `off` clocks after the first clock,
    // then node_done 2 clocks later
    task bnd_disp(input [31:0] id, input integer w, input integer off);
        begin
            env_default; disp_ready = 0; respond_dispatch = 0;
            bnd_begin(id, w, 8'd2);
            wait_disp_valid;
            repeat (off) @(negedge clk);
            disp_ready = 1;
            @(negedge clk);
            disp_ready = 0;
            @(negedge clk);
            nd_direct = 1;
            @(negedge clk);
            nd_direct = 0;
            bnd_finish(id);
            env_default;
        end
    endtask

    // node_done `off` clocks after the clock of the dispatch handshake
    task bnd_done(input [31:0] id, input integer w, input integer off);
        begin
            env_default; disp_ready = 0; respond_dispatch = 0;
            bnd_begin(id, w, 8'd2);
            wait_disp_valid;
            disp_ready = 1;                 // the handshake clock
            @(negedge clk);
            disp_ready = 0;
            repeat (off - 1) @(negedge clk);
            nd_direct = 1;
            @(negedge clk);
            nd_direct = 0;
            bnd_finish(id);
            env_default;
        end
    endtask

    // commit_ready pulse `off` clocks after the first COMMIT clock
    task bnd_commit(input [31:0] id, input integer w, input integer off);
        integer k;
        begin
            env_default; respond_dispatch = 0; commit_ready = 0;
            bnd_begin(id, w, 8'd2);
            k = 0;
            @(negedge clk);
            while (score_busy === 84'd0 && k < 4000) begin @(negedge clk); k = k + 1; end
            nd_direct = 1;                  // node_done in the first busy clock
            @(negedge clk);                 // first COMMIT clock
            nd_direct = 0;
            repeat (off) @(negedge clk);
            commit_ready = 1;
            @(negedge clk);
            commit_ready = 0;
            bnd_finish(id);
            env_default;
        end
    endtask

    task perf_pulse(input [7:0] n, input [31:0] c);
        begin
            @(negedge clk);
            perf_valid = 1'b1; perf_node = n; perf_cycles = c;
            @(negedge clk);
            perf_valid = 1'b0; perf_node = 8'h5A; perf_cycles = 32'hDEAD_BEEF;
            @(negedge clk);
        end
    endtask

    task perf_read(input [6:0] idx, output [31:0] v);
        begin
            apb_write(12'h098, {25'd0, idx});
            apb_read(12'h09C, v);
        end
    endtask

    initial begin
        psel = 0; penable = 0; pwrite = 0; paddr = 0; pwdata = 0;
        host_valid = 0; host_is_param = 0; host_index = 0; host_wdata = 0;
        disp_ready = 1; owner_grant = 1; quiescent = 1; weight_valid = 1;
        dma_owner = 0; output_pending = 0; commit_ready = 1;
        engine_progress = 0; ext_fault_code = 0;
        dma_done = 0; dma_error = 0; cam_frame = 0; vid_shell = 0; spool_event = 0;
        respond_dispatch = 1; dispatch_count = 0;
        crc_tb_start = 0; crc_tb_data = 120'd0;

        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (5) @(posedge clk);

        // 1. CRC unit: known vector
        crc_tb_data = 120'h12_3456_789A_BCDE_0011_2233_4455_6677;
        crc_expected = crc8_120(crc_tb_data);
        @(posedge clk); crc_tb_start = 1;
        @(posedge clk); crc_tb_start = 0;
        wait_cnt = 0;
        while (!crc_tb_done && wait_cnt < 300) begin
            @(posedge clk);
            wait_cnt = wait_cnt + 1;
        end
        check(wait_cnt < 300, "CRC engine finishes within 300 cycles");
        check(crc_tb_value == crc_expected, "CRC engine matches bit-serial golden");

        // 2. program store load/readback
        d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd0, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'd1);
        d1 = make_desc(8'd1, 8'd0, 4'd1, 4'd4, 8'h00, 8'd0, 8'hFF,
                       8'd1, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        p0 = make_param(8'd24, 4'd1, 4'd1, 8'd0, 8'd0,
                        10'd12, 10'd20, 4'd3, 4'd3, 10'd0, 10'd16, 12'd0,
                        10'd12, 2'd0, 10'd20);
        p1 = make_param(8'd24, 4'd1, 4'd1, 8'd0, 8'd0,
                        10'd12, 10'd20, 4'd3, 4'd3, 10'd16, 10'd16, 12'd0,
                        10'd12, 2'd0, 10'd20);
        check(crc8_120(d0[127:8]) == d0[7:0], "descriptor 0 CRC is valid");
        check(crc8_120(d1[127:8]) == d1[7:0], "descriptor 1 CRC is valid");

        load_desc(7'd0, d0);
        load_desc(7'd1, d1);
        load_param(7'd0, p0);
        load_param(7'd1, p1);
        @(posedge clk);
        check(desc_written[0] && desc_written[1], "descriptor written bitmap");
        check(param_written[0] && param_written[1], "parameter written bitmap");
        check(!param_all_valid, "param_all_valid correctly not all 84");

        // 3. CSR identity and defaults
        apb_read(12'h000, rd); check(rd == 32'h4549_5453, "ID");
        apb_read(12'h024, rd); check(rd == 32'h0001_1000, "VERSION");
        apb_read(12'h028, rd); check(rd[2:1] == 2'b11, "CAPS full_graph+dma");
        apb_read(12'h02C, rd); check(rd[15:0] == 16'd100, "CLK_INFO");
        apb_read(12'h054, rd); check(rd[7:0] == 8'd84, "PROG_COUNT default");
        apb_read(12'h06C, rd); check(rd == 32'd4096, "WATCHDOG default");
        apb_read(12'h074, rd); check(rd[7:0] == 8'hFF, "IRQ_MASK default");

        // 4. two-node job
        apb_write(12'h004, 32'h0000_0005);      // ENABLE + IRQ_EN
        apb_write(12'h050, 32'h1000_0000);      // PROG_BASE
        apb_write(12'h078, 32'h1020_0000);      // PARAM_BASE
        apb_write(12'h014, 32'h0000_0001);      // job id 1
        wait_cnt = 0;
        apb_read(12'h018, rd);
        while (rd != 32'd1 && wait_cnt < 4000) begin
            repeat (20) @(posedge clk);
            apb_read(12'h018, rd);
            wait_cnt = wait_cnt + 1;
        end
        check(wait_cnt < 4000, "job 1 completes");
        apb_read(12'h018, rd); check(rd == 32'd1, "JOB_DONE_ID=1");
        apb_read(12'h058, rd); check(rd[7:0] == 8'd1, "CUR_NODE ends at 1");
        apb_read(12'h05C, rd); check(rd[1:0] == 2'b11, "both nodes done");
        apb_read(12'h00C, rd); check(rd[0] == 1'b1, "JOB_DONE IRQ status");
        check(irq_done == 1'b1, "PLIC source 4 asserted");
        apb_read(12'h020, rd); check(rd != 0, "CYCLES nonzero");
        check(dispatch_count == 2, "two dispatches observed");

        // 5. W1C
        apb_write(12'h00C, 32'h0000_0001);
        apb_read(12'h00C, rd); check(rd[0] == 1'b0, "JOB_DONE W1C");
        check(irq_done == 1'b0, "PLIC source 4 clears");

        // 6. external IRQ sources and mask
        // (the one-clock pulse is driven on the falling edge so that it does not
        // race the DUT's sampling edge: same result on Icarus and Verilator)
        @(negedge clk); dma_done = 1;
        @(negedge clk); dma_done = 0;
        @(negedge clk);
        apb_read(12'h00C, rd); check(rd[2] == 1'b1, "DMA done sticky");
        check(plic_irq[2] == 1'b1, "PLIC source 6 asserted");
        apb_write(12'h074, 32'h0000_0000);
        check(plic_irq == 8'd0, "IRQ_MASK clears PLIC sources");
        apb_write(12'h074, 32'h0000_00FF);
        apb_write(12'h00C, 32'h0000_0004);
        apb_read(12'h00C, rd); check(rd[2] == 1'b0, "DMA done W1C");

        // 7. bad checksum -> fault 0x03
        d0[7:0] = d0[7:0] ^ 8'h01;
        load_desc(7'd0, d0);
        apb_write(12'h014, 32'h0000_0002);
        wait_cnt = 0;
        apb_read(12'h01C, rd);
        while (rd[7:0] != 8'h03 && wait_cnt < 2000) begin
            repeat (20) @(posedge clk);
            apb_read(12'h01C, rd);
            wait_cnt = wait_cnt + 1;
        end
        check(wait_cnt < 2000, "checksum fault reached");
        check(rd[7:0] == 8'h03, "FAULT cause 0x03");
        apb_read(12'h00C, rd); check(rd[1] == 1'b1, "FAULT IRQ status");
        soft_reset();

        // 8. bad shape -> fault 0x02
        d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd0, 8'd24, 10'd0, 10'd20, 6'd3, 4'd2, 10'd1, 8'd1);
        load_desc(7'd0, d0);
        apb_write(12'h014, 32'h0000_0003);
        wait_cnt = 0;
        apb_read(12'h01C, rd);
        while (rd[7:0] != 8'h02 && wait_cnt < 2000) begin
            repeat (20) @(posedge clk);
            apb_read(12'h01C, rd);
            wait_cnt = wait_cnt + 1;
        end
        check(wait_cnt < 2000, "shape fault reached");
        check(rd[7:0] == 8'h02, "FAULT cause 0x02");
        soft_reset();

        // 9. watchdog -> fault 0x04
        d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd0, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'd1);
        load_desc(7'd0, d0);
        apb_write(12'h06C, 32'd64);
        owner_grant = 0;                    // never grant owner, never progress
        apb_write(12'h014, 32'h0000_0004);
        wait_cnt = 0;
        apb_read(12'h01C, rd);
        while (rd[7:0] != 8'h04 && wait_cnt < 3000) begin
            repeat (20) @(posedge clk);
            apb_read(12'h01C, rd);
            wait_cnt = wait_cnt + 1;
        end
        check(wait_cnt < 3000, "watchdog fault reached");
        check(rd[7:0] == 8'h04, "FAULT cause 0x04");
        check(irq_watchdog == 1'b1 || plic_irq[6] == 1'b1, "watchdog PLIC source");
        soft_reset();
        owner_grant = 1;
        apb_write(12'h06C, 32'd4096);

        // 10. submit while busy -> fault 0x06
        apb_write(12'h014, 32'h0000_0005);
        repeat (6) @(posedge clk);
        apb_write(12'h014, 32'h0000_0006);
        wait_cnt = 0;
        apb_read(12'h01C, rd);
        while (rd[7:0] != 8'h06 && wait_cnt < 2000) begin
            repeat (20) @(posedge clk);
            apb_read(12'h01C, rd);
            wait_cnt = wait_cnt + 1;
        end
        check(wait_cnt < 2000, "owner violation fault reached");
        check(rd[7:0] == 8'h06, "FAULT cause 0x06");
        soft_reset();

        // ============================================================
        // P8-01b / P8-02b: ICD fixes and job entry
        // ============================================================
        respond_dispatch = 1;
        owner_grant = 1;
        p1 = make_param(8'd24, 4'd1, 4'd1, 8'd0, 8'd0,
                        10'd12, 10'd20, 4'd3, 4'd3, 10'd16, 10'd16, 12'd0,
                        10'd12, 2'd0, 10'd20);

        // 11. reset values and field masks of JOB_DESC / WROW_BASE / WPARAM_BASE
        apb_read(12'h010, rd); check(rd == 32'd0, "JOB_DESC reset value 0");
        apb_read(12'h090, rd); check(rd == 32'd0, "WROW_BASE reset value 0");
        apb_read(12'h094, rd); check(rd == 32'd0, "WPARAM_BASE reset value 0");
        apb_write(12'h010, 32'hFFFF_FFFF);
        apb_read(12'h010, rd);
        check(rd == 32'hFFFF_03FF, "JOB_DESC [15:10] are reserved and read 0");
        apb_write(12'h090, 32'hFFFF_FFFF);
        apb_read(12'h090, rd); check(rd == 32'h0000_0FFF, "WROW_BASE is a 12-bit register");
        apb_write(12'h094, 32'hFFFF_FFFF);
        apb_read(12'h094, rd); check(rd == 32'h000F_FFFF, "WPARAM_BASE is a 20-bit register");
        apb_write(12'h010, 32'd0); apb_write(12'h090, 32'd0); apb_write(12'h094, 32'd0);
        apb_read(12'h010, rd); check(rd == 32'd0, "JOB_DESC cleared");
        apb_read(12'h090, rd); check(rd == 32'd0, "WROW_BASE cleared");
        apb_read(12'h094, rd); check(rd == 32'd0, "WPARAM_BASE cleared");

        // 12. SCOREBOARD2 layout (ICD D.3): [19:0] done[83:64], [27:20]
        //     busy_count, [28] busy_any, [29] fault_any, [31:30] 0
        respond_dispatch = 0;                       // hold the engine at node 0
        apb_write(12'h014, 32'h0000_0011);
        wait_busy;
        apb_read(12'h064, rd);
        check(rd[28] == 1'b1, "SCOREBOARD2 busy_any is bit 28");
        check(rd[27:20] == 8'd1, "SCOREBOARD2 busy_count = 1 with one busy node");
        check(rd[29] == 1'b0, "SCOREBOARD2 fault_any (bit 29) clear while busy");
        check(rd[19:0] == 20'd0, "SCOREBOARD2 done[83:64] clear");
        check(rd[31:30] == 2'b00, "SCOREBOARD2 [31:30] read 0");
        apb_read(12'h068, rd);
        check(rd[7] == 1'b1 && rd[8] == 1'b0, "OWNER_STATUS busy_any set, fault_any clear");
        pulse_fault(8'h09);                         // the engine reports a numeric fault
        apb_read(12'h01C, rd);
        check(rd[7:0] == 8'h09, "engine node_fault latches FAULT 0x09");
        apb_read(12'h064, rd);
        check(rd[29] == 1'b1, "SCOREBOARD2 fault_any is bit 29");
        check(rd[28] == 1'b0, "SCOREBOARD2 busy_any clear after node_fault");
        check(rd[27:20] == 8'd0, "SCOREBOARD2 busy_count 0 after node_fault");
        check(score_fault[0] == 1'b1 && score_busy == 84'd0,
              "score_fault[0] set and busy cleared after node_fault");
        apb_read(12'h068, rd);
        check(rd[8] == 1'b1 && rd[7] == 1'b0, "OWNER_STATUS fault_any set, busy_any clear");
        soft_reset();
        apb_read(12'h064, rd); check(rd == 32'd0, "SCOREBOARD2 clears on SOFT_RESET");
        // SOFT_RESET while a node executes clears its busy bit as well
        apb_write(12'h014, 32'h0000_0013);
        wait_busy;
        soft_reset();
        check(score_busy == 84'd0, "SOFT_RESET clears the busy bit of an executing node");
        apb_read(12'h064, rd); check(rd == 32'd0, "SCOREBOARD2 clear after SOFT_RESET of a busy engine");
        respond_dispatch = 1;

        // 12b. done[83:64] live in SCOREBOARD2[19:0]: chain 0 -> 70 -> 83
        d0  = make_desc(8'd0,  8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                        8'd0,  8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'd70);
        d70 = make_desc(8'd70, 8'd0, 4'd0, 4'd0, 8'h00, 8'd0,   8'hFF,
                        8'd70, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'd83);
        d83 = make_desc(8'd83, 8'd0, 4'd0, 4'd0, 8'h00, 8'd70,  8'hFF,
                        8'd83, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        load_desc(7'd0, d0); load_desc(7'd70, d70); load_desc(7'd83, d83);
        load_param(7'd70, p0); load_param(7'd83, p0);
        apb_write(12'h014, 32'h0000_0012);
        wait_fault_or_done(32'h12, 200);
        check(wf_done == 32'h12, "chain 0->70->83 completes");
        apb_read(12'h064, rd);
        check(rd[19:0] == ((20'd1 << 6) | (20'd1 << 19)),
              "SCOREBOARD2 done bits for nodes 70 and 83");
        apb_read(12'h05C, rd); check(rd == 32'h0000_0001, "SCOREBOARD0 holds only node 0");
        apb_read(12'h060, rd); check(rd == 32'h0000_0000, "SCOREBOARD1 empty");
        apb_read(12'h058, rd); check(rd[7:0] == 8'd83, "CUR_NODE ends at the last node");

        // 13. a dependency that is not done raises FAULT 0x05 at once: no hang,
        //     and the watchdog (set far away) is not what stops the job
        d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd0, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'd1);
        load_desc(7'd0, d0);
        soft_reset();
        // node 1 depends on node 5, which this job never executes
        d1b = make_desc(8'd1, 8'd0, 4'd1, 4'd4, 8'h00, 8'd5, 8'hFF,
                        8'd1, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        load_desc(7'd1, d1b);
        apb_write(12'h06C, 32'd100000);
        disp_before = dispatch_count;
        apb_write(12'h014, 32'h0000_0020);
        wait_fault_or_done(32'h20, 100);
        check(wf_polls < 100, "unmet dependency raises a fault (no hang)");
        check(wf_fault[7:0] == 8'h05, "unmet dependency -> FAULT cause 0x05");
        check(wf_fault[9:8] == 2'd2 && wf_fault[14:13] == 2'd1,
              "FAULT 0x05 source CSR, type protocol/dependency");
        check(wf_fault[12:10] == 3'd1, "FAULT 0x05 slot = node 1");
        apb_read(12'h00C, rd);
        check(rd[1] == 1'b1 && rd[6] == 1'b0, "FAULT IRQ set, WATCHDOG IRQ not set");
        check(irq_fault == 1'b1 && irq_watchdog == 1'b0 && irq == 1'b1,
              "PLIC fault source and irq up, watchdog source quiet");
        apb_read(12'h008, rd);
        check(rd[5] == 1'b1 && rd[0] == 1'b0, "STATUS GUARD_FAILED set and not BUSY");
        apb_read(12'h064, rd);
        check(rd[29] == 1'b1 && rd[28] == 1'b0 && rd[27:20] == 8'd0,
              "SCOREBOARD2 fault_any set after a dependency fault, nothing busy");
        apb_read(12'h068, rd);
        check(rd[8] == 1'b1 && rd[7] == 1'b0, "OWNER_STATUS fault_any set after a dependency fault");
        apb_read(12'h058, rd); check(rd[7:0] == 8'd1, "CUR_NODE = node whose dependency failed");
        apb_read(12'h05C, rd); check(rd[1:0] == 2'b01, "node 0 done, node 1 not done");
        apb_read(12'h018, rd); check(rd == 32'h12, "JOB_DONE_ID not updated by a faulted job");
        check(dispatch_count == disp_before + 1, "node 1 is never dispatched");
        soft_reset();
        apb_read(12'h01C, rd); check(rd == 32'd0, "SOFT_RESET clears FAULT_INFO");
        // dep_b unmet while dep_a is met (node 0 was committed by this job)
        d1b = make_desc(8'd1, 8'd0, 4'd1, 4'd4, 8'h00, 8'd0, 8'd7,
                        8'd1, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        load_desc(7'd1, d1b);
        apb_write(12'h014, 32'h0000_0021);
        wait_fault_or_done(32'h21, 100);
        check(wf_polls < 100 && wf_fault[7:0] == 8'h05, "unmet dep_b -> FAULT 0x05");
        soft_reset();
        // dependency on a node index outside the program (as-built behaviour kept)
        d1b = make_desc(8'd1, 8'd0, 4'd1, 4'd4, 8'h00, 8'd90, 8'hFF,
                        8'd1, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        load_desc(7'd1, d1b);
        apb_write(12'h014, 32'h0000_0022);
        wait_fault_or_done(32'h22, 100);
        check(wf_polls < 100 && wf_fault[7:0] == 8'h05, "dep index >= PROG_COUNT -> FAULT 0x05");
        soft_reset();
        // dependency on itself (as-built behaviour kept)
        d1b = make_desc(8'd1, 8'd0, 4'd1, 4'd4, 8'h00, 8'hFF, 8'd1,
                        8'd1, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        load_desc(7'd1, d1b);
        apb_write(12'h014, 32'h0000_0023);
        wait_fault_or_done(32'h23, 100);
        check(wf_polls < 100 && wf_fault[7:0] == 8'h05, "self dependency -> FAULT 0x05");
        soft_reset();
        // met dependency: node 1 depends on node 0, committed earlier in the same job
        d1b = make_desc(8'd1, 8'd0, 4'd1, 4'd4, 8'h00, 8'd0, 8'hFF,
                        8'd1, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        load_desc(7'd1, d1b);
        apb_write(12'h014, 32'h0000_0024);
        wait_fault_or_done(32'h24, 100);
        check(wf_done == 32'h24 && wf_fault[7:0] == 8'h00, "met dependency: job completes");
        apb_read(12'h05C, rd); check(rd[1:0] == 2'b11, "both nodes done after a met dependency");
        apb_write(12'h06C, 32'd4096);

        // 14. C > 128 -> FAULT 0x02 (ICD D.1: C = 1..128); C = 128 is accepted
        for (i = 0; i < 3; i = i + 1) begin
            soft_reset();
            case (i)
                0: d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                                  8'd0, 8'd129, 10'd12, 10'd20, 6'd3, 4'd11, 10'd1, 8'hFF);
                1: d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                                  8'd0, 8'd255, 10'd12, 10'd20, 6'd3, 4'd11, 10'd1, 8'hFF);
                default:
                   d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                                  8'd0, 8'd128, 10'd12, 10'd20, 6'd3, 4'd11, 10'd1, 8'hFF);
            endcase
            load_desc(7'd0, d0);
            disp_before = dispatch_count;
            apb_write(12'h014, 32'h0000_0030 + i);
            wait_fault_or_done(32'h30 + i, 100);
            if (i < 2) begin
                check(wf_fault[7:0] == 8'h02, "C > 128 -> FAULT cause 0x02");
                check(wf_fault[9:8] == 2'd2 && wf_fault[14:13] == 2'd0 && wf_fault[12:10] == 3'd0,
                      "FAULT 0x02 source CSR, type descriptor/limit, slot 0");
                check(dispatch_count == disp_before, "C > 128 node is not dispatched");
            end else begin
                check(wf_done == 32'h32 && wf_fault[7:0] == 8'h00, "C = 128 is accepted");
                check(dispatch_count == disp_before + 1, "C = 128 node is dispatched");
            end
        end
        d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd0, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'd1);
        load_desc(7'd0, d0);
        d1 = make_desc(8'd1, 8'd0, 4'd1, 4'd4, 8'h00, 8'd0, 8'hFF,
                       8'd1, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        load_desc(7'd1, d1);

        // 15. JOB_DESC job entry: START_NODE 1 runs only node 1
        soft_reset();
        apb_write(12'h014, 32'h0000_0040);              // from node 0: nodes 0 and 1
        wait_fault_or_done(32'h40, 200);
        check(wf_done == 32'h40, "job from node 0 completes");
        apb_read(12'h05C, rd); check(rd[1:0] == 2'b11, "nodes 0 and 1 done");
        disp_before = dispatch_count;
        apb_write(12'h010, {16'hBEEF, 6'd0, 2'd1, 8'd1}); // FRAME_ID BEEF, MODEL 1, START_NODE 1
        apb_write(12'h014, 32'h0000_0041);
        wait_fault_or_done(32'h41, 200);
        check(wf_done == 32'h41 && wf_fault[7:0] == 8'h00, "job from START_NODE 1 completes");
        check(dispatch_count == disp_before + 1, "START_NODE 1 dispatches exactly one node");
        apb_read(12'h058, rd); check(rd[7:0] == 8'd1, "CUR_NODE ends at node 1");
        apb_read(12'h05C, rd);
        check(rd[1:0] == 2'b11, "done bits of both nodes survive a job from START_NODE 1");
        apb_read(12'h010, rd);
        check(rd == {16'hBEEF, 6'd0, 2'd1, 8'd1}, "JOB_DESC reads back what was written");

        // 16. Spec D.11: the done bit is cleared when the job starts executing
        //     the node (not at submit) and set again at COMMIT
        apb_write(12'h010, 32'h0000_0000);
        respond_dispatch = 0;
        apb_write(12'h014, 32'h0000_0050);
        wait_busy;
        apb_read(12'h05C, rd);
        check(rd[0] == 1'b0, "done bit of the executing node 0 is clear");
        check(rd[1] == 1'b1, "done bit of node 1 (not reached yet) keeps its value");
        pulse_done;                                    // node 0 retires
        i = 0;
        while (!score_busy[1] && i < 3000) begin @(posedge clk); i = i + 1; end
        check(i < 3000, "node 1 becomes busy after node 0 commits");
        apb_read(12'h05C, rd);
        check(rd[1:0] == 2'b01, "node 0 committed (done), node 1 executing (clear)");
        pulse_done;                                    // node 1 retires
        wait_fault_or_done(32'h50, 100);
        check(wf_done == 32'h50, "held job completes after the deliveries");
        apb_read(12'h05C, rd); check(rd[1:0] == 2'b11, "both done bits set at the end");
        respond_dispatch = 1;
        // the bit is cleared as soon as CUR_NODE moves to the node, i.e. already
        // while the node waits for the owner grant (before any dispatch)
        owner_grant = 0;
        apb_write(12'h014, 32'h0000_0051);
        repeat (400) @(posedge clk);
        apb_read(12'h008, rd); check(rd[7] == 1'b0 && rd[5] == 1'b0 && rd[0] == 1'b1, "job waits for the owner grant (BUSY)");
        apb_read(12'h05C, rd);
        check(rd[0] == 1'b0, "done bit of node 0 is clear while it waits for the owner grant");
        check(rd[1] == 1'b1, "done bit of node 1 keeps its value while node 0 waits");
        owner_grant = 1;
        wait_fault_or_done(32'h51, 100);
        check(wf_done == 32'h51, "job completes after the owner grant");

        // 17. START_NODE >= PROG_COUNT -> FAULT 0x01 at submit; scoreboard untouched
        apb_read(12'h05C, rd_before);
        disp_before = dispatch_count;
        apb_write(12'h010, 32'h0000_0054);              // START_NODE 84 = PROG_COUNT
        apb_write(12'h014, 32'h0000_0061);
        wait_fault_or_done(32'h61, 60);
        check(wf_fault[7:0] == 8'h01, "START_NODE = PROG_COUNT -> FAULT cause 0x01");
        check(wf_fault[9:8] == 2'd2 && wf_fault[14:13] == 2'd0 && wf_fault[12:10] == 3'd4,
              "FAULT 0x01 source CSR, type descriptor/limit, slot START_NODE[2:0]");
        check(dispatch_count == disp_before, "no node is dispatched for an invalid START_NODE");
        apb_read(12'h05C, rd);
        check(rd == rd_before, "a rejected START_NODE leaves the scoreboard untouched");
        apb_read(12'h00C, rd); check(rd[1] == 1'b1, "FAULT IRQ status set for an invalid START_NODE");
        apb_read(12'h064, rd);
        check(rd[29] == 1'b1 && rd[28] == 1'b0, "SCOREBOARD2 fault_any set after an invalid START_NODE");
        soft_reset();
        apb_write(12'h010, 32'h0000_00FF);              // START_NODE 255
        apb_write(12'h014, 32'h0000_0062);
        wait_fault_or_done(32'h62, 60);
        check(wf_fault[7:0] == 8'h01, "START_NODE 255 -> FAULT cause 0x01");
        soft_reset();
        apb_write(12'h054, 32'd2);                      // PROG_COUNT = 2
        apb_write(12'h010, 32'h0000_0002);
        apb_write(12'h014, 32'h0000_0063);
        wait_fault_or_done(32'h63, 60);
        check(wf_fault[7:0] == 8'h01, "START_NODE = PROG_COUNT (2) -> FAULT cause 0x01");
        soft_reset();
        // node 0 first (sets its done bit), then the last valid START_NODE: node 1
        // depends on node 0, which a job from START_NODE 1 finds done from before
        apb_write(12'h010, 32'h0000_0000);
        apb_write(12'h014, 32'h0000_0065);
        wait_fault_or_done(32'h65, 200);
        check(wf_done == 32'h65, "job from node 0 completes with PROG_COUNT = 2");
        apb_write(12'h010, 32'h0000_0001);              // last valid START_NODE
        apb_write(12'h014, 32'h0000_0064);
        wait_fault_or_done(32'h64, 200);
        check(wf_done == 32'h64 && wf_fault[7:0] == 8'h00,
              "START_NODE = PROG_COUNT-1 is accepted");
        apb_write(12'h054, 32'd84);
        apb_write(12'h010, 32'h0000_0000);

        // 18. a next_node loop (2 -> 3 -> 2 ...) is stopped after PROG_COUNT
        //     nodes with FAULT 0x01 instead of running forever
        soft_reset();
        d2 = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd2, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'd3);
        d3 = make_desc(8'd3, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd3, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'd2);
        load_desc(7'd2, d2); load_desc(7'd3, d3);
        load_param(7'd2, p0); load_param(7'd3, p0);
        apb_write(12'h054, 32'd4);
        apb_write(12'h010, 32'h0000_0002);
        disp_before = dispatch_count;
        apb_write(12'h014, 32'h0000_0070);
        wait_fault_or_done(32'h70, 100);
        check(wf_polls < 100 && wf_fault[7:0] == 8'h01, "next_node loop -> FAULT cause 0x01");
        check(dispatch_count == disp_before + 4, "a loop runs PROG_COUNT nodes, then stops");
        soft_reset();
        apb_write(12'h054, 32'd84);
        apb_write(12'h010, 32'h0000_0000);

        // 19. a SOFT_RESET that coincides with the watchdog expiry must win
        //     (sweep the reset over the expiry; the 120-clock CRC phase
        //     produces no progress event, so a 40-clock watchdog expires in it)
        apb_write(12'h06C, 32'd40);
        wd_hits = 0;
        for (sweep = 0; sweep < 90; sweep = sweep + 1) begin
            apb_write(12'h014, 32'h0000_0080 + sweep);
            repeat (sweep) @(posedge clk);
            apb_write(12'h004, 32'h0000_0007);
            repeat (6) @(posedge clk);
            apb_read(12'h008, rd);
            apb_read(12'h01C, rd2);
            if (rd[5] == 1'b1 || rd[0] == 1'b1 || rd2[7:0] != 8'h00) wd_hits = wd_hits + 1;
            repeat (130) @(posedge clk);       // let an aborted CRC finish: every iteration
                                               // then has the same timeline
        end
        check(wd_hits == 0, "SOFT_RESET returns to IDLE even at the watchdog expiry clock");
        apb_write(12'h06C, 32'd4096);

        // 19a. SOFT_RESET during the CRC, then an immediate resubmit with another
        //      descriptor: the CRC engine may still be finishing the aborted
        //      computation and its late result must not be taken for the new node
        soft_reset();
        d2 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd0, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        d3 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd0, 8'd40, 10'd30, 10'd50, 6'd7, 4'd4, 10'd9, 8'hFF);
        check(d2[7:0] != d3[7:0], "the two descriptors of this test have different checksums");
        load_desc(7'd0, d2);
        apb_write(12'h014, 32'h0000_00E0);              // job A: CRC starts, runs 120 clocks
        repeat (30) @(posedge clk);
        apb_write(12'h004, 32'h0000_0007);              // SOFT_RESET in the middle of the CRC
        load_desc(7'd0, d3);
        disp_before = dispatch_count;
        apb_write(12'h014, 32'h0000_00E1);              // job B right away
        wait_fault_or_done(32'hE1, 100);
        check(wf_done == 32'hE1 && wf_fault[7:0] == 8'h00,
              "resubmit after SOFT_RESET during the CRC completes (no stale checksum fault)");
        check(dispatch_count == disp_before + 1, "the resubmitted node is dispatched once");
        d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd0, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'd1);
        load_desc(7'd0, d0);

        // 19b. the parameter word is read through the descriptor's param_idx (ICD D.1)
        soft_reset();
        p5 = make_param(8'd7, 4'd2, 4'd2, 8'd1, 8'd1, 10'd33, 10'd44, 4'd5, 4'd5,
                        10'd77, 10'd88, 12'h2A5, 10'd99, 2'd1, 10'd55);
        load_param(7'd5, p5);
        d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd5, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        load_desc(7'd0, d0);
        respond_dispatch = 0;
        apb_write(12'h014, 32'h0000_00E2);
        wait_busy;
        check({disp_param_w3, disp_param_w2, disp_param_w1, disp_param_w0} == p5,
              "dispatched parameter words come from param_idx 5 (not from node 0)");
        check(disp_param_idx == 8'd5, "disp_param_idx = descriptor param_idx");
        pulse_done;
        wait_fault_or_done(32'hE2, 100);
        check(wf_done == 32'hE2 && wf_fault[7:0] == 8'h00, "job with param_idx != node index completes");
        respond_dispatch = 1;
        // param_idx addressing a parameter row that was never written -> FAULT 0x01
        soft_reset();
        d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd9, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        load_desc(7'd0, d0);
        disp_before = dispatch_count;
        apb_write(12'h014, 32'h0000_00E3);
        wait_fault_or_done(32'hE3, 100);
        check(wf_polls < 100 && wf_fault[7:0] == 8'h01, "param_idx of an unwritten row -> FAULT 0x01");
        check(dispatch_count == disp_before, "no dispatch for an unwritten parameter row");
        soft_reset();
        // param_idx >= PARAM_COUNT -> FAULT 0x01
        apb_write(12'h07C, 32'd5);                      // PARAM_COUNT = 5, rows 0..4 valid
        d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd5, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        load_desc(7'd0, d0);
        apb_write(12'h014, 32'h0000_00E4);
        wait_fault_or_done(32'hE4, 100);
        check(wf_polls < 100 && wf_fault[7:0] == 8'h01, "param_idx >= PARAM_COUNT -> FAULT 0x01");
        soft_reset();
        apb_write(12'h07C, 32'd84);
        d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd0, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'd1);
        load_desc(7'd0, d0);

`ifndef EITS_TB_LEGACY_RTL
        // 20. job context exports (CR-P0-07 / CR-P0-10): latched at the accepted
        //     JOB_SUBMIT, stable while registers change, one start pulse per job
        soft_reset();
        d1 = make_desc(8'd1, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                       8'd1, 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF);
        load_desc(7'd1, d1);
        p1 = make_param(8'd24, 4'd1, 4'd1, 8'd0, 8'd0, 10'd12, 10'd20, 4'd3, 4'd3,
                        10'd16, 10'd16, 12'h123, 10'd12, 2'd0, 10'd20);
        load_param(7'd1, p1);
        respond_dispatch = 0;
        apb_write(12'h090, 32'h0000_03FA);
        apb_write(12'h094, 32'h0006_7140);
        apb_write(12'h010, {16'hC0DE, 6'd0, 2'd2, 8'd1});
        wd_hits = job_start_cnt;
        i = soft_pulse_cnt;
        apb_write(12'h014, 32'hA5A5_0090);
        wait_busy;
        check(job_start_cnt == wd_hits + 1, "exactly one job_start pulse for an accepted submit");
        check(job_start_node == 8'd1 && job_model == 2'd2 && job_frame_id == 16'hC0DE,
              "job_start_node/job_model/job_frame_id latched from JOB_DESC");
        check(job_wrow_base == 12'h3FA && job_wparam_base == 20'h67140,
              "job_wrow_base/job_wparam_base latched");
        check(job_id == 32'hA5A5_0090, "job_id is the JOB_SUBMIT code");
        check(snap_start == 8'd1 && snap_model == 2'd2 && snap_frame == 16'hC0DE &&
              snap_wrow == 12'h3FA && snap_wparam == 20'h67140 && snap_id == 32'hA5A5_0090,
              "the job context is already valid in the clock of the job_start pulse");
        check(disp_wrow_abs == 13'd1034, "disp_wrow_abs = WROW_BASE + weight_row_base (1018+16)");
        check(disp_wparam_off == (21'h67140 + 21'h1230),
              "disp_wparam_off = WPARAM_BASE + 16 * param_base");
        // registers may change during the job; the latched context must not
        apb_write(12'h010, {16'h1111, 6'd0, 2'd3, 8'd0});
        apb_write(12'h090, 32'h0000_0001);
        apb_write(12'h094, 32'h0000_0020);
        check(job_start_node == 8'd1 && job_model == 2'd2 && job_frame_id == 16'hC0DE &&
              job_wrow_base == 12'h3FA && job_wparam_base == 20'h67140,
              "job context ignores register writes made while the job runs");
        check(disp_wrow_abs == 13'd1034 && disp_wparam_off == (21'h67140 + 21'h1230),
              "dispatch weight addressing uses the latched WROW/WPARAM");
        pulse_done;
        wait_fault_or_done(32'hA5A5_0090, 100);
        check(wf_done == 32'hA5A5_0090, "job with latched context completes");
        // a dropped submit (CTRL.ENABLE = 0) does not touch the context
        apb_write(12'h004, 32'h0000_0000);
        apb_write(12'h014, 32'h0000_0091);
        repeat (20) @(posedge clk);
        check(job_start_cnt == wd_hits + 1, "no job_start pulse when ENABLE=0 drops the submit");
        check(job_start_node == 8'd1 && job_model == 2'd2 && job_frame_id == 16'hC0DE,
              "a dropped submit leaves the job context unchanged");
        apb_write(12'h004, 32'h0000_0005);
        // the next accepted submit picks up the registers written during the job
        apb_write(12'h014, 32'h0000_0092);
        wait_busy;
        check(job_start_cnt == wd_hits + 2, "second accepted submit gives a second job_start pulse");
        check(job_start_node == 8'd0 && job_model == 2'd3 && job_frame_id == 16'h1111 &&
              job_wrow_base == 12'h001 && job_wparam_base == 20'h00020,
              "next submit latches the registers written meanwhile");
        soft_reset();
        check(soft_pulse_cnt == i + 1, "ctrl_soft_reset pulses once per CTRL.SOFT_RESET");
        respond_dispatch = 1;
`endif

        // ============================================================
        // Fix round (review of lane C, F-01..F-12) and WP6 (contract S1.4)
        // ============================================================
        env_default;
        apb_write(12'h004, 32'h0000_0007);              // ENABLE | SOFT_RESET | IRQ_EN
        repeat (3) @(posedge clk);
        apb_write(12'h06C, 32'd4096);
        apb_write(12'h054, 32'd84); apb_write(12'h07C, 32'd84);
        apb_write(12'h010, 32'd0); apb_write(12'h090, 32'd0); apb_write(12'h094, 32'd0);
        apb_write(12'h074, 32'h0000_00FF);
        // chain 0 -> 1 and single nodes 2, 3, 5 (parameter row = node index)
        ld_node(7'd0, 8'd1, 8'hFF, 8'hFF);
        ld_node(7'd1, 8'hFF, 8'd0, 8'hFF);
        ld_node(7'd2, 8'hFF, 8'hFF, 8'hFF);
        ld_node(7'd3, 8'hFF, 8'hFF, 8'hFF);
        ld_node(7'd5, 8'hFF, 8'hFF, 8'hFF);

        // 21. WATCHDOG / PROG_COUNT / PARAM_COUNT registers, wd_limit (S1.4)
        apb_read(12'h06C, rd); check(rd === 32'd4096, "WATCHDOG is 4096 before the fix-round tests");
        apb_write(12'h06C, 32'h8765_4321);
        apb_read(12'h06C, rd); check(rd === 32'h8765_4321, "WATCHDOG is a 32-bit register");
`ifndef EITS_TB_NO_WP6
        check(wd_limit === 32'h8765_4321, "wd_limit = the WATCHDOG register (all 32 bits)");
`endif
        apb_write(12'h06C, 32'd0);
        apb_read(12'h06C, rd); check(rd === 32'd1, "a WATCHDOG write of 0 reads back 1");
`ifndef EITS_TB_NO_WP6
        check(wd_limit === 32'd1, "wd_limit = 1 after a WATCHDOG write of 0 (clamp)");
`endif
        apb_write(12'h06C, 32'd4096);
`ifndef EITS_TB_NO_WP6
        check(wd_limit === 32'd4096, "wd_limit = 4096 again");
`endif
        apb_write(12'h054, 32'd0);   apb_read(12'h054, rd); check(rd === 32'd1,  "PROG_COUNT 0 clamps to 1");
        apb_write(12'h054, 32'd200); apb_read(12'h054, rd); check(rd === 32'd84, "PROG_COUNT 200 clamps to 84");
        apb_write(12'h054, 32'd47);  apb_read(12'h054, rd); check(rd === 32'd47, "PROG_COUNT 47 is kept");
        apb_write(12'h054, 32'd84);
        apb_write(12'h07C, 32'd0);   apb_read(12'h07C, rd); check(rd === 32'd1,  "PARAM_COUNT 0 clamps to 1");
        apb_write(12'h07C, 32'd255); apb_read(12'h07C, rd); check(rd === 32'd84, "PARAM_COUNT 255 clamps to 84");
        apb_write(12'h07C, 32'd84);

`ifndef EITS_TB_NO_WP6
        // 22. disp_dep_a/b and disp_next carry descriptor bits 93:86 / 85:78 / 15:8 and are
        //     valid with the other disp_* fields (sampled in the first DISPATCH clock)
        ld_node(7'd8, 8'd9, 8'hFF, 8'hFF);
        ld_node(7'd9, 8'd10, 8'd8, 8'hFF);
        ld_node(7'd10, 8'hFF, 8'd9, 8'd8);
        respond_dispatch = 0;
        apb_write(12'h010, 32'd8);
        apb_write(12'h014, 32'h0000_0220);
        wait_disp_valid;
        check(disp_node === 8'd8 && disp_dep_a === 8'hFF && disp_dep_b === 8'hFF && disp_next === 8'd9,
              "node 8: dep_a/dep_b 0xFF, next_node 9");
        pulse_done;
        wait_disp_valid;
        check(disp_node === 8'd9 && disp_dep_a === 8'd8 && disp_dep_b === 8'hFF && disp_next === 8'd10,
              "node 9: dep_a 8, dep_b 0xFF, next_node 10");
        pulse_done;
        wait_disp_valid;
        check(disp_node === 8'd10 && disp_dep_a === 8'd9 && disp_dep_b === 8'd8 && disp_next === 8'hFF,
              "node 10: dep_a 9, dep_b 8, next_node 0xFF (last node of the chain)");
        pulse_done;
        wait_fault_or_done(32'h0000_0220, 100);
        check(wf_done == 32'h0000_0220 && wf_fault[7:0] == 8'h00, "the 3-node chain with two dependencies completes");
        respond_dispatch = 1;

        // 23. per-node cycle store behind PERF_IDX (0x098) / PERF_DATA (0x09C), R-EX-10
        perf_read(7'd5, rd);   check(rd === 32'd0, "PERF_DATA of a node that was never measured reads 0");
        perf_read(7'd0, rd);   check(rd === 32'd0, "PERF_DATA[0] reads 0 after reset");
        perf_read(7'd83, rd);  check(rd === 32'd0, "PERF_DATA[83] reads 0 after reset");
        apb_write(12'h098, 32'hFFFF_FFFF);
        apb_read(12'h098, rd); check(rd === 32'h0000_007F, "PERF_IDX is a 7-bit register");
        apb_write(12'h098, 32'd5);
        apb_read(12'h098, rd); check(rd === 32'd5, "PERF_IDX reads back");
        apb_write(12'h09C, 32'h1234_5678);
        apb_read(12'h09C, rd); check(rd === 32'd0, "PERF_DATA is read-only (the write is ignored)");
        apb_read(12'h098, rd); check(rd === 32'd5, "a PERF_DATA write does not touch PERF_IDX");
        perf_pulse(8'd5, 32'd1000);
        perf_pulse(8'd0, 32'hFFFF_FFFF);
        perf_pulse(8'd83, 32'd7);
        perf_pulse(8'd17, 32'd123456);
        perf_read(7'd5, rd);   check(rd === 32'd1000, "PERF_DATA[5] holds the reported cycles");
        perf_read(7'd0, rd);   check(rd === 32'hFFFF_FFFF, "PERF_DATA[0] keeps all 32 bits");
        perf_read(7'd83, rd);  check(rd === 32'd7, "PERF_DATA[83] (last node of the program)");
        perf_read(7'd17, rd);  check(rd === 32'd123456, "PERF_DATA[17]");
        perf_read(7'd6, rd);   check(rd === 32'd0, "an unmeasured neighbour stays 0");
        perf_pulse(8'd5, 32'd2000);
        perf_read(7'd5, rd);   check(rd === 32'd2000, "a new measurement overwrites the entry of the node");
        perf_read(7'd17, rd);  check(rd === 32'd123456, "other entries are unchanged by an overwrite");
        // node ids outside the 84-node program are ignored, also with bit 7 set (no alias onto id[6:0])
        perf_pulse(8'd84, 32'd111);
        perf_pulse(8'd127, 32'd222);
        perf_pulse(8'd133, 32'd333);                    // 128 + 5
        perf_pulse(8'd255, 32'd444);
        perf_read(7'd5, rd);   check(rd === 32'd2000, "perf_node 133 does not alias onto node 5");
        perf_read(7'd83, rd);  check(rd === 32'd7, "perf_node 255 does not alias onto node 83");
        perf_read(7'd84, rd);  check(rd === 32'd0, "PERF_IDX 84 (outside the program) reads 0");
        perf_read(7'd127, rd); check(rd === 32'd0, "PERF_IDX 127 reads 0");
        perf_read(7'd0, rd);   check(rd === 32'hFFFF_FFFF, "node 0 is unchanged by the rejected ids");
        // perf_node / perf_cycles are only sampled together with perf_valid
        @(negedge clk); perf_node = 8'd5; perf_cycles = 32'h0BAD_0BAD;
        repeat (4) @(negedge clk);
        perf_read(7'd5, rd);   check(rd === 32'd2000, "no store without perf_valid");
        // two reports in consecutive clocks
        @(negedge clk); perf_valid = 1'b1; perf_node = 8'd30; perf_cycles = 32'd301;
        @(negedge clk); perf_node = 8'd31; perf_cycles = 32'd311;
        @(negedge clk); perf_valid = 1'b0;
        perf_read(7'd30, rd);  check(rd === 32'd301, "back-to-back reports: first node stored");
        perf_read(7'd31, rd);  check(rd === 32'd311, "back-to-back reports: second node stored");
        // the store is measurement data: CTRL.SOFT_RESET does not clear it
        soft_reset();
        perf_read(7'd5, rd);   check(rd === 32'd2000, "PERF_DATA[5] survives CTRL.SOFT_RESET");
        perf_read(7'd0, rd);   check(rd === 32'hFFFF_FFFF, "PERF_DATA[0] survives CTRL.SOFT_RESET");
`endif

`ifndef EITS_TB_LEGACY_RTL
        // 24. F-02: job_start never falls inside the datapath reset window of S1.3
        //     (dp_rst_n low for 8 clocks after CTRL.SOFT_RESET)
        env_default;
        apb_write(12'h010, 32'd2);
        repeat (40) @(negedge clk);                       // no reset window is open any more
        t_a = js_total;
        apb_write(12'h014, 32'h0000_0240);
        check(job_start === 1'b1, "outside a reset window job_start follows the accepted submit without delay");
        wait_fault_or_done(32'h0000_0240, 100);
        check(wf_done == 32'h0000_0240 && js_total == t_a + 1, "that job completes with exactly one job_start");
        t_a = js_total; j = js_in_window;
        apb_write(12'h004, 32'h0000_0007);                // CTRL.SOFT_RESET ...
        apb_write(12'h014, 32'h0000_0241);                // ... JOB_SUBMIT right behind it
        wait_fault_or_done(32'h0000_0241, 100);
        check(wf_done == 32'h0000_0241 && wf_fault[7:0] == 8'h00, "SOFT_RESET followed at once by JOB_SUBMIT: the job completes");
        check(js_total == t_a + 1, "exactly one job_start for the job submitted right behind SOFT_RESET");
        check(js_in_window == j, "that job_start does not fall inside the datapath reset window");
        check(js_clk - soft_clk >= 9, "job_start comes at least 9 clocks after ctrl_soft_reset (dp reset low 8 clocks)");
        // a job that SOFT_RESET aborts inside the window never emits job_start
        t_a = js_total;
        apb_write(12'h004, 32'h0000_0007);
        apb_write(12'h014, 32'h0000_0242);
        apb_write(12'h004, 32'h0000_0007);                // SOFT_RESET again, job_start still pending
        repeat (100) @(negedge clk);
        check(js_total == t_a, "a job aborted by SOFT_RESET inside the window never emits job_start");
        t_a = js_total;
        apb_write(12'h014, 32'h0000_0243);                // the next job (window over) starts normally
        wait_fault_or_done(32'h0000_0243, 100);
        check(wf_done == 32'h0000_0243 && js_total == t_a + 1, "the job after an aborted one: one job_start");
        // a job that faults before the window ends never emits job_start (the pending pulse is dropped)
        t_a = js_total;
        apb_write(12'h004, 32'h0000_0007);
        apb_write(12'h014, 32'h0000_0245);                // accepted inside the window, job_start pending
        ext_fault_code = 8'h09; nf_direct = 1'b1;         // engine fault in the first FETCH clock
        @(negedge clk);
        nf_direct = 1'b0;
        repeat (60) @(negedge clk);
        apb_read(12'h01C, rd); check(rd[7:0] === 8'h09, "an engine fault in the first clock of a job inside the window ends in FAULT 0x09");
        check(js_total == t_a, "a job that faults before the window ends never emits job_start");
        // ... also when the fault becomes visible in the very clock in which the window ends (hold counter 0)
        t_a = js_total;
        apb_write(12'h004, 32'h0000_0007);
        apb_write(12'h014, 32'h0000_0246);
        while (tcyc < soft_clk + 16) begin @(negedge clk); #1; end   // clock c+16 (tcyc settled): the fault is sampled at its end
        ext_fault_code = 8'h09; nf_direct = 1'b1;
        @(negedge clk);
        nf_direct = 1'b0;
        repeat (60) @(negedge clk);
        apb_read(12'h01C, rd); check(rd[7:0] === 8'h09, "an engine fault in the clock before the window ends -> FAULT 0x09");
        check(js_total == t_a, "no job_start for a job that faults in the clock in which the reset window ends");
        // a START_NODE that FAULTs at submit emits no job_start (also right after SOFT_RESET)
        t_a = js_total;
        apb_write(12'h004, 32'h0000_0007);
        apb_write(12'h010, 32'd90);
        apb_write(12'h014, 32'h0000_0244);
        repeat (60) @(negedge clk);
        apb_read(12'h01C, rd); check(rd[7:0] === 8'h01, "START_NODE 90 -> FAULT 0x01 right after SOFT_RESET");
        check(js_total == t_a, "no job_start for a START_NODE that FAULTs at submit");
        apb_write(12'h010, 32'd2);
        soft_reset();
`endif

`ifndef EITS_TB_LEGACY_RTL
        // 25. F-12 / VM01B-F1: job id and OWNER_STATUS.owner_tag change only when a submit is accepted
        env_default; soft_reset(); apb_write(12'h010, 32'd2);
        apb_write(12'h014, 32'h0000_0A11);
        wait_fault_or_done(32'h0000_0A11, 100);
        check(wf_done == 32'h0000_0A11, "the reference job completes");
        apb_read(12'h068, rd); tag0 = rd[23:16]; ep0b = rd[15:9];
        check(tag0 === 8'h11, "owner_tag = low byte of the accepted JOB_SUBMIT code");
        check(job_id === 32'h0000_0A11, "job_id port = the accepted code");
        // (a) dropped: CTRL.ENABLE = 0
        apb_write(12'h004, 32'h0000_0004);
        apb_write(12'h014, 32'h0000_0B22);
        repeat (10) @(posedge clk);
        apb_read(12'h068, rd);
        check(rd[23:16] === tag0 && rd[15:9] === ep0b, "a submit dropped by ENABLE=0 leaves owner_tag and epoch");
        check(job_id === 32'h0000_0A11, "a submit dropped by ENABLE=0 leaves the job_id port");
        apb_write(12'h004, 32'h0000_0005);
        // (b) code 0 is not a submit
        apb_write(12'h014, 32'd0);
        repeat (10) @(posedge clk);
        apb_read(12'h068, rd);
        check(rd[23:16] === tag0 && rd[15:9] === ep0b, "JOB_SUBMIT 0 changes neither owner_tag nor epoch");
        apb_read(12'h008, rd);
        check(rd[0] === 1'b0 && rd[5] === 1'b0, "JOB_SUBMIT 0 starts nothing and raises nothing");
        // (c) an accepted submit updates both
        apb_write(12'h014, 32'h0000_0C33);
        wait_fault_or_done(32'h0000_0C33, 100);
        apb_read(12'h068, rd);
        check(rd[23:16] === 8'h33 && ((rd[15:9] + 128 - ep0b) % 128) == 1, "an accepted submit updates owner_tag and advances epoch once");
        // (d) refused as busy (FAULT 0x06): the running job keeps its tag; slot = CUR_NODE[2:0] (5)
        respond_dispatch = 0;
        apb_write(12'h010, 32'd5);
        apb_write(12'h014, 32'h0000_0D44);
        wait_busy;
        apb_write(12'h014, 32'h0000_0E55);
        repeat (6) @(posedge clk);
        apb_read(12'h01C, rd);
        check(rd[7:0] === 8'h06 && rd[9:8] === 2'd2 && rd[14:13] === 2'd1 && rd[12:10] === 3'd5,
              "busy submit: FAULT 0x06, source CSR, type protocol, slot = CUR_NODE[2:0]");
        apb_read(12'h068, rd);
        check(rd[23:16] === 8'h44, "a submit refused as busy keeps the owner_tag of the running job");
        check(job_id === 32'h0000_0D44, "a submit refused as busy keeps the job_id port");
        // F-07: the FSM fault clears the busy bit of the dispatched node
        apb_read(12'h064, rd);
        check(rd[28] === 1'b0 && rd[27:20] === 8'd0 && rd[29] === 1'b1,
              "FAULT 0x06 after the dispatch: busy_any 0, busy_count 0, fault_any 1");
        check(score_busy === 84'd0, "FAULT 0x06 after the dispatch clears the busy bit");
        apb_read(12'h068, rd);
        check(rd[7] === 1'b0 && rd[8] === 1'b1, "OWNER_STATUS busy_any 0, fault_any 1 after FAULT 0x06");
        // (e) ignored while FAULT: no change, no new interrupt, tag kept
        apb_read(12'h01C, r1);
        apb_write(12'h00C, 32'h0000_0002);
        apb_write(12'h014, 32'h0000_0F66);
        repeat (6) @(posedge clk);
        apb_read(12'h01C, r2); apb_read(12'h00C, r3); apb_read(12'h068, rd);
        check(r2 === r1 && r1[7:0] === 8'h06, "a submit while FAULT is latched leaves FAULT_INFO unchanged");
        check(r3[1:0] === 2'b00, "a submit while FAULT is latched raises no interrupt");
        check(rd[23:16] === 8'h44, "a submit ignored in FAULT keeps the owner_tag");
        soft_reset(); respond_dispatch = 1;
        // (f) START_NODE >= PROG_COUNT: the submit is accepted (job id taken), FAULT 0x01, no job_start
        t_a = js_total;
        apb_write(12'h010, 32'd90);
        apb_write(12'h014, 32'h0000_0166);
        repeat (20) @(posedge clk);
        apb_read(12'h01C, rd); check(rd[7:0] === 8'h01, "START_NODE 90 -> FAULT 0x01");
        apb_read(12'h068, rd); check(rd[23:16] === 8'h66, "a START_NODE-rejected submit is accepted: owner_tag follows its code");
        check(js_total == t_a, "no job_start pulse for a START_NODE-rejected submit");
        soft_reset(); apb_write(12'h010, 32'd2);
`endif

        // 26. F-03 / R-EX-09: an engine node_fault is taken in every active state (FETCH..COMMIT),
        //     attributed to CUR_NODE; outside a job (IDLE/DONE) it is ignored
        env_default; soft_reset(); apb_write(12'h010, 32'd2);
        nbad = 0; ncase = 0;
        for (sweep = 0; sweep < 175; sweep = sweep + 1) begin
            soft_reset();
            apb_write(12'h014, 32'h0000_0300 + sweep);
            repeat (sweep) @(negedge clk);
            exp_act = (busy === 1'b1);
            ext_fault_code = 8'h09; nf_direct = 1'b1;
            @(negedge clk);
            nf_direct = 1'b0;
            repeat (4) @(negedge clk);
            apb_read(12'h01C, r1); apb_read(12'h058, r2);
            if (exp_act) begin
                ncase = ncase + 1;
                if (r1[7:0] !== 8'h09 || r1[9:8] !== 2'd0 || r1[14:13] !== 2'd2 ||
                    r1[12:10] !== 3'd2 || r2[7:0] !== 8'd2) begin
                    nbad = nbad + 1;
                    if (nbad <= 4) $display("      node_fault %0d clocks after the submit: FAULT_INFO %h CUR_NODE %0d", sweep, r1, r2[7:0]);
                end
            end else if (r1[7:0] !== 8'h00) begin
                nbad = nbad + 1;
                if (nbad <= 4) $display("      node_fault %0d clocks after the submit (job over): FAULT_INFO %h", sweep, r1);
            end
        end
        check(ncase >= 140, "the node_fault sweep covered every state of a running job");
        check(nbad == 0, "node_fault pulse at every clock of a job: taken (FAULT 0x09, source engine, node 2) while active, ignored when idle/done");
        // an engine fault with code 0 is reported as cause 0x0B (internal)
        env_default; soft_reset(); apb_write(12'h010, 32'd2);
        apb_write(12'h014, 32'h0000_0320);
        repeat (20) @(negedge clk);
        ext_fault_code = 8'h00; nf_direct = 1'b1;
        @(negedge clk);
        nf_direct = 1'b0;
        repeat (4) @(negedge clk);
        apb_read(12'h01C, rd);
        check(rd[7:0] === 8'h0B && rd[9:8] === 2'd0 && rd[14:13] === 2'd2, "an engine fault with code 0 is reported as cause 0x0B");
        soft_reset();
        // a sticky fault level that rises while node 0 waits in COMMIT belongs to node 0, not to node 1
        env_default; soft_reset(); commit_ready = 0;
        apb_write(12'h010, 32'd0);
        dsp0 = dispatch_count;
        apb_write(12'h014, 32'h0000_0310);
        i = 0;
        while (dispatch_count == dsp0 && i < 3000) begin @(posedge clk); i = i + 1; end
        repeat (60) @(posedge clk);
        check(score_busy === 84'd0 && busy === 1'b1, "node 0 waits in COMMIT (node_done delivered, commit_ready low)");
        ext_fault_code = 8'h08; nf_direct = 1'b1;
        repeat (3) @(negedge clk);
        apb_read(12'h01C, r1); apb_read(12'h058, r2);
        check(r1[7:0] === 8'h08 && r1[12:10] === 3'd0 && r2[7:0] === 8'd0,
              "a sticky engine fault raised in COMMIT of node 0 is attributed to node 0");
        nf_direct = 1'b0;
        apb_read(12'h05C, rd);
        check(rd[0] === 1'b0 && score_fault[0] === 1'b1, "the node that faulted in COMMIT is not done and carries score_fault");
        soft_reset(); env_default;

        // 27. F-04 / F-05 / M29-M33: watchdog timing
        // (a) a WATCHDOG far below the 120-clock CRC time passes a legal job (the CRC engine is progress)
        bnd_begin(32'h0000_0400, 20, 8'd2);
        bnd_finish(32'h0000_0400);
        check(bd_done == 32'h0000_0400 && bd_fault[7:0] === 8'h00 && bd_ist[6] === 1'b0,
              "WATCHDOG 20: a legal job passes the 120-clock CRC phase");
        // (b) SOFT_RESET in the middle of the CRC, immediate resubmit: FETCH waits for the aborted CRC
        soft_reset(); apb_write(12'h06C, 32'd60);
        apb_write(12'h010, 32'd2);
        apb_write(12'h014, 32'h0000_0401);
        repeat (30) @(posedge clk);
        apb_write(12'h004, 32'h0000_0007);
        apb_write(12'h014, 32'h0000_0402);
        wait_fault_or_done(32'h0000_0402, 100);
        check(wf_done == 32'h0000_0402 && wf_fault[7:0] === 8'h00,
              "WATCHDOG 60: FETCH waiting for the CRC engine of an aborted job is not a stall");
        apb_write(12'h06C, 32'd4096);
        // (c) the watchdog fires after exactly W quiet clocks (owner_req stays up W+1 clocks)
        for (j = 0; j < 4; j = j + 1) begin
            case (j) 0: t_a = 1; 1: t_a = 2; 2: t_a = 24; default: t_a = 100; endcase
            meas_owner(t_a, dur);
            checkj(dur == t_a + 1, "S_OWNER without a grant lasts exactly WATCHDOG + 1 clocks before FAULT 0x04", t_a);
            checkj(bd_fault[7:0] === 8'h04 && bd_ist[6] === 1'b1 && bd_ist[1] === 1'b1, "the expiry raises FAULT 0x04 with the watchdog and fault status", t_a);
        end
        // (d) engine_progress pulses restart the count: a stall with a pulse every 20 clocks (W = 24) survives
        env_default; owner_grant = 0;
        bnd_begin(32'h0000_0600, 24, 8'd2);
        wait_owner_req;
        for (j = 0; j < 10; j = j + 1) begin
            repeat (19) @(negedge clk);
            engine_progress = 1'b1;
            @(negedge clk);
            engine_progress = 1'b0;
        end
        check(owner_req === 1'b1, "engine_progress pulses every 20 clocks keep the watchdog (W=24) from firing");
        dur = 1;
        @(negedge clk);
        while (owner_req === 1'b1 && dur < 200) begin dur = dur + 1; @(negedge clk); end
        check(dur == 24, "after the last engine_progress pulse the watchdog fires after exactly W quiet clocks");
        bnd_finish(32'h0000_0600);
        check(bd_fault[7:0] === 8'h04, "the stall ends in FAULT 0x04");
        env_default;
        // (e) boundary sweeps: an event in the expiry clock is in time, one clock later is late (W = 24)
        for (j = 22; j <= 26; j = j + 1) begin
            bnd_owner(32'h0000_0500 + j, 24, j, 0);
            if (j <= 24) checkj(bd_done == 32'h0000_0500 + j && bd_fault[7:0] === 8'h00,
                                "owner_grant up to the expiry clock is in time (no FAULT 0x04)", j);
            else         checkj(bd_fault[7:0] === 8'h04, "owner_grant after the expiry clock is late: FAULT 0x04", j);
            bnd_owner(32'h0000_0520 + j, 24, j, 1);
            if (j <= 24) checkj(bd_fault[7:0] === 8'h08 && bd_ist[6] === 1'b0,
                                "an engine fault up to the expiry clock keeps its cause (0x08), no watchdog interrupt", j);
            else         checkj(bd_fault[7:0] === 8'h04 && bd_ist[6] === 1'b1, "an engine fault after the expiry clock finds FAULT 0x04", j);
            bnd_owner_rst(32'h0000_05C0 + j, 24, j);
            checkj(rs_status[0] === 1'b0 && rs_status[5] === 1'b0 && rs_fault[7:0] === 8'h00 && rs_ist[1] === 1'b0 && rs_ist[6] === 1'b0,
                   "SOFT_RESET in the expiry clock (or around it) leaves the engine idle without FAULT", j);
            bnd_owner_sub(32'h0000_05A0 + j, 24, j);
            if (j <= 24) checkj(bd_fault[7:0] === 8'h06 && bd_ist[6] === 1'b0,
                                "a busy submit up to the expiry clock keeps its cause (FAULT 0x06), no watchdog interrupt", j);
            else         checkj(bd_fault[7:0] === 8'h04 && bd_ist[6] === 1'b1, "a busy submit after the expiry clock finds FAULT 0x04", j);
            bnd_disp(32'h0000_0540 + j, 24, j);
            if (j <= 24) checkj(bd_done == 32'h0000_0540 + j && bd_fault[7:0] === 8'h00,
                                "the dispatch handshake up to the expiry clock is in time", j);
            else         checkj(bd_fault[7:0] === 8'h04, "the dispatch handshake after the expiry clock is late", j);
            bnd_done(32'h0000_0560 + j, 24, j);
            if (j <= 24) checkj(bd_done == 32'h0000_0560 + j && bd_fault[7:0] === 8'h00,
                                "node_done up to the expiry clock after the handshake is in time", j);
            else         checkj(bd_fault[7:0] === 8'h04, "node_done after the expiry clock is late", j);
            bnd_commit(32'h0000_0580 + j, 24, j);
            if (j <= 24) checkj(bd_done == 32'h0000_0580 + j && bd_fault[7:0] === 8'h00,
                                "commit_ready up to the expiry clock is in time", j);
            else         checkj(bd_fault[7:0] === 8'h04, "commit_ready after the expiry clock is late", j);
        end
        // (f) busy bit cleared by the watchdog FAULT of a dispatched node (F-07)
        env_default; respond_dispatch = 0;
        bnd_begin(32'h0000_0700, 30, 8'd2);
        wait_busy;
        apb_read(12'h064, rd);
        check(rd[28] === 1'b1 && rd[27:20] === 8'd1 && rd[29] === 1'b0, "node executing: busy_any 1, busy_count 1, fault_any 0");
        apb_read(12'h068, rd); check(rd[7] === 1'b1 && rd[8] === 1'b0, "OWNER_STATUS busy_any 1 while a node executes");
        repeat (60) @(posedge clk);
        bnd_finish(32'h0000_0700);
        check(bd_fault[7:0] === 8'h04, "a dispatched node that never completes ends in FAULT 0x04");
        apb_read(12'h064, rd);
        check(rd[28] === 1'b0 && rd[27:20] === 8'd0 && rd[29] === 1'b1, "watchdog FAULT after the dispatch: busy_any 0, busy_count 0, fault_any 1");
        check(score_busy === 84'd0, "watchdog FAULT after the dispatch clears the busy bit");
        apb_read(12'h068, rd); check(rd[7] === 1'b0 && rd[8] === 1'b1, "OWNER_STATUS busy_any 0, fault_any 1 after the watchdog FAULT");
        apb_read(12'h008, rd); check(rd[0] === 1'b0 && rd[5] === 1'b1, "STATUS BUSY 0, GUARD_FAILED 1 after the watchdog FAULT");
        soft_reset(); env_default;

        // 28. M04: busy_any / busy_count come from the dispatch handshake, not from the FSM state
        env_default; disp_ready = 0; respond_dispatch = 0;
        soft_reset(); apb_write(12'h010, 32'd2);
        apb_write(12'h014, 32'h0000_0800);
        wait_disp_valid;
        repeat (3) @(negedge clk);
        apb_read(12'h064, rd); check(rd[28] === 1'b0 && rd[27:20] === 8'd0, "before the dispatch handshake no node is busy (busy_any/busy_count 0)");
        apb_read(12'h068, rd); check(rd[7] === 1'b0 && rd[0] === 1'b1, "OWNER_STATUS busy_any 0 and engine owner 1 while the node waits for the datapath");
        apb_read(12'h008, rd); check(rd[0] === 1'b1, "STATUS.BUSY while the job waits for the engine");
        disp_ready = 1; wait_busy;
        apb_read(12'h064, rd); check(rd[28] === 1'b1 && rd[27:20] === 8'd1, "after the handshake busy_any / busy_count are 1");
        pulse_done;
        wait_fault_or_done(32'h0000_0800, 100);
        check(wf_done == 32'h0000_0800, "the held node completes after node_done");
        apb_read(12'h064, rd); check(rd[28] === 1'b0 && rd[27:20] === 8'd0, "busy clears at node_done");
        env_default;

        // 29. descriptor limits (ICD D.1): the boundary value is accepted, one beyond -> FAULT 0x02 (0x01 for op/profile)
        //     fields: op profile C H W K G tile
        for (i = 0; i < 20; i = i + 1) begin
            case (i)
                0:  dd = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd128, 10'd960, 10'd960, 6'd63, 4'd11, 10'd480, 8'hFF);
                1:  dd = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd0,   10'd12,  10'd20,  6'd3,  4'd2,  10'd1,   8'hFF);
                2:  dd = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd129, 10'd12,  10'd20,  6'd3,  4'd2,  10'd1,   8'hFF);
                3:  dd = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd24,  10'd0,   10'd20,  6'd3,  4'd2,  10'd1,   8'hFF);
                4:  dd = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd24,  10'd961, 10'd20,  6'd3,  4'd2,  10'd1,   8'hFF);
                5:  dd = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd24,  10'd12,  10'd0,   6'd3,  4'd2,  10'd1,   8'hFF);
                6:  dd = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd24,  10'd12,  10'd961, 6'd3,  4'd2,  10'd1,   8'hFF);
                7:  dd = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd24,  10'd12,  10'd20,  6'd3,  4'd0,  10'd1,   8'hFF);
                8:  dd = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd24,  10'd12,  10'd20,  6'd3,  4'd12, 10'd1,   8'hFF);
                9:  dd = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd24,  10'd12,  10'd20,  6'd3,  4'd15, 10'd1,   8'hFF);
                10: dd = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd24,  10'd12,  10'd20,  6'd3,  4'd2,  10'd0,   8'hFF);
                11: dd = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd24,  10'd12,  10'd20,  6'd3,  4'd2,  10'd481, 8'hFF);
                12: dd = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd24,  10'd12,  10'd20,  6'd3,  4'd2,  10'd1023,8'hFF);
                13: dd = make_desc(8'd2, 8'd0, 4'd7, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd24,  10'd12,  10'd20,  6'd3,  4'd2,  10'd1,   8'hFF);
                14: dd = make_desc(8'd2, 8'd0, 4'd0, 4'd8, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd24,  10'd12,  10'd20,  6'd3,  4'd2,  10'd1,   8'hFF);
                15: dd = make_desc(8'd2, 8'd0, 4'd6, 4'd7, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd24,  10'd12,  10'd20,  6'd3,  4'd2,  10'd1,   8'hFF);
                16: dd = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd1,   10'd1,   10'd1,   6'd0,  4'd1,  10'd1,   8'hFF);
                17: dd = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd24,  10'd12,  10'd960, 6'd3,  4'd2,  10'd1,   8'hFF);
                18: dd = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd24,  10'd960, 10'd20,  6'd3,  4'd2,  10'd1,   8'hFF);
                default: dd = make_desc(8'd2, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd2, 8'd24, 10'd12, 10'd20, 6'd3, 4'd11, 10'd480, 8'hFF);
            endcase
            soft_reset();
            load_desc(7'd2, dd);
            dsp0 = dispatch_count;
            run_node(8'd2, 32'h0000_0900 + i);
            if (i == 0 || i == 15 || i == 16 || i >= 17) begin
                checkj(wf_done == 32'h0000_0900 + i && wf_fault[7:0] === 8'h00 && dispatch_count == dsp0 + 1,
                       "a descriptor at the upper/lower limit is accepted and dispatched", i);
            end else if (i == 13 || i == 14) begin
                checkj(wf_fault[7:0] === 8'h01 && dispatch_count == dsp0, "op > 6 / profile > 7 -> FAULT 0x01, nothing dispatched", i);
            end else begin
                checkj(wf_fault[7:0] === 8'h02 && dispatch_count == dsp0, "a field beyond its ICD D.1 limit -> FAULT 0x02, nothing dispatched", i);
            end
        end
        soft_reset();
        ld_node(7'd2, 8'hFF, 8'hFF, 8'hFF);

        // 30. next_node and dependency range checks (M37, M39, M40)
        ld_node(7'd6, 8'd6, 8'hFF, 8'hFF);                // next_node == the node itself
        soft_reset(); dsp0 = dispatch_count;
        run_node(8'd6, 32'h0000_0A20);
        check(wf_fault[7:0] === 8'h01 && dispatch_count == dsp0, "next_node == current node -> FAULT 0x01 before any dispatch");
        ld_node(7'd6, 8'd90, 8'hFF, 8'hFF);               // next_node >= PROG_COUNT (84)
        soft_reset(); dsp0 = dispatch_count;
        run_node(8'd6, 32'h0000_0A21);
        check(wf_fault[7:0] === 8'h01 && dispatch_count == dsp0, "next_node 90 >= PROG_COUNT -> FAULT 0x01 before any dispatch");
        ld_node(7'd6, 8'd10, 8'hFF, 8'hFF);               // next_node == PROG_COUNT of a 10-node program
        soft_reset(); apb_write(12'h054, 32'd10); dsp0 = dispatch_count;
        run_node(8'd6, 32'h0000_0A22);
        check(wf_fault[7:0] === 8'h01 && dispatch_count == dsp0, "next_node == PROG_COUNT -> FAULT 0x01 before any dispatch");
        soft_reset(); apb_write(12'h054, 32'd84);
        ld_node(7'd6, 8'hFF, 8'hFF, 8'hFF);
        // stale done bit of node 5 from an earlier job must not satisfy a dependency outside the program
        run_node(8'd5, 32'h0000_0A23);
        check(wf_done == 32'h0000_0A23, "node 5 completes (its done bit stays set afterwards)");
        apb_read(12'h05C, rd); check(rd[5] === 1'b1, "done bit of node 5 is set");
        ld_node(7'd3, 8'hFF, 8'd5, 8'hFF);
        run_node(8'd3, 32'h0000_0A24);
        check(wf_done == 32'h0000_0A24 && wf_fault[7:0] === 8'h00, "dep_a 5 inside the program: satisfied by the done bit of node 5");
        apb_write(12'h054, 32'd5);                        // nodes >= 5 are now outside the program
        run_node(8'd3, 32'h0000_0A25);
        check(wf_fault[7:0] === 8'h05, "dep_a 5 >= PROG_COUNT -> FAULT 0x05 although done[5] is set");
        soft_reset(); apb_write(12'h054, 32'd84);
        run_node(8'd5, 32'h0000_0A26);
        ld_node(7'd3, 8'hFF, 8'hFF, 8'd5);
        apb_write(12'h054, 32'd5);
        run_node(8'd3, 32'h0000_0A27);
        check(wf_fault[7:0] === 8'h05, "dep_b 5 >= PROG_COUNT -> FAULT 0x05 although done[5] is set");
        soft_reset(); apb_write(12'h054, 32'd84);
        ld_node(7'd3, 8'hFF, 8'hFF, 8'hFF);

        // 31. S_OWNER waits for owner_grant AND quiescent; owner_req / owner_active stay up (M43, M44, E13, E14)
        env_default; soft_reset(); apb_write(12'h010, 32'd2);
        owner_grant = 1; quiescent = 0; dsp0 = dispatch_count;
        apb_write(12'h014, 32'h0000_0B00);
        repeat (400) @(posedge clk);
        check(dispatch_count == dsp0 && owner_req === 1'b1 && owner_active === 1'b1,
              "quiescent low: the job waits in S_OWNER (owner_req and owner_active stay up with owner_grant high)");
        apb_read(12'h068, rd); check(rd[0] === 1'b1 && rd[2] === 1'b0, "OWNER_STATUS: engine owner 1, cpu 0 while the job waits in S_OWNER");
        quiescent = 1;
        wait_fault_or_done(32'h0000_0B00, 100);
        check(wf_done == 32'h0000_0B00 && wf_fault[7:0] === 8'h00, "the job proceeds when quiescent rises");
        soft_reset(); owner_grant = 0; quiescent = 1; dsp0 = dispatch_count;
        apb_write(12'h014, 32'h0000_0B01);
        repeat (400) @(posedge clk);
        check(dispatch_count == dsp0 && owner_req === 1'b1, "owner_grant low: the job waits in S_OWNER");
        owner_grant = 1;
        wait_fault_or_done(32'h0000_0B01, 100);
        check(wf_done == 32'h0000_0B01, "the job proceeds when owner_grant rises");
        env_default;

        // 32. the commit waits for commit_ready for as long as it takes (M42)
        soft_reset(); commit_ready = 0; apb_write(12'h010, 32'd2);
        apb_write(12'h014, 32'h0000_0B10);
        repeat (600) @(posedge clk);
        apb_read(12'h018, rd); check(rd !== 32'h0000_0B10, "JOB_DONE_ID is not updated while commit_ready is low");
        apb_read(12'h05C, rd); check(rd[2] === 1'b0, "the done bit of node 2 stays clear while commit_ready is low");
        apb_read(12'h00C, rd); check(rd[0] === 1'b0, "no JOB_DONE interrupt while commit_ready is low");
        apb_read(12'h008, rd); check(rd[0] === 1'b1 && rd[7] === 1'b0, "STATUS: BUSY, not DONE, while commit_ready is low");
        commit_ready = 1;
        wait_fault_or_done(32'h0000_0B10, 100);
        check(wf_done == 32'h0000_0B10 && wf_fault[7:0] === 8'h00, "the job completes when commit_ready rises");
        apb_read(12'h05C, rd); check(rd[2] === 1'b1, "the done bit of node 2 is set at COMMIT");
        env_default;

        // 33. interrupt details (M63, M70, M71, E01, E02, E16, E17)
        soft_reset();
        apb_write(12'h074, 32'h0000_00FF);
        apb_write(12'h004, 32'h0000_0001);                // ENABLE, IRQ_EN = 0
        apb_write(12'h00C, 32'h0000_00FF);
        @(negedge clk); dma_done = 1'b1;
        @(negedge clk); dma_done = 1'b0;
        @(negedge clk);
        check(plic_irq[2] === 1'b1 && irq === 1'b0, "CTRL.IRQ_EN = 0: the PLIC source is up but the irq output is gated");
        apb_write(12'h004, 32'h0000_0005);
        check(irq === 1'b1, "CTRL.IRQ_EN = 1: the irq output is asserted");
        apb_write(12'h00C, 32'h0000_0004);
        check(irq === 1'b0, "the irq output drops after the W1C");
        // a dma_done level sets the status bit once (edge sensitive)
        @(negedge clk); dma_done = 1'b1;
        repeat (6) @(negedge clk);
        apb_read(12'h00C, rd); check(rd[2] === 1'b1, "a dma_done level sets IRQ_STATUS[2]");
        apb_write(12'h00C, 32'h0000_0004);
        repeat (4) @(negedge clk);
        apb_read(12'h00C, rd); check(rd[2] === 1'b0, "IRQ_STATUS[2] is not set again while dma_done stays high (edge sensitive)");
        dma_done = 1'b0; repeat (3) @(negedge clk);
        // an event in the clock of a W1C write is not lost
        @(negedge clk); psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = 12'h00C; pwdata = 32'h0000_0004;
        @(negedge clk); penable = 1'b1; dma_done = 1'b1;
        @(negedge clk); psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
        @(negedge clk); dma_done = 1'b0;
        @(negedge clk);
        apb_read(12'h00C, rd); check(rd[2] === 1'b1, "an interrupt event in the clock of a W1C write is not lost");
        apb_write(12'h00C, 32'h0000_0004);
        // IRQ_MASK: 32-bit register, bit 0 gates JOB_DONE
        apb_write(12'h074, 32'h1234_56A5); apb_read(12'h074, rd); check(rd === 32'h1234_56A5, "IRQ_MASK is a 32-bit register");
        apb_write(12'h074, 32'h0000_0001); apb_read(12'h074, rd); check(rd === 32'h0000_0001, "IRQ_MASK bit 0 is stored");
        apb_write(12'h074, 32'h0000_00FF);
        run_node(8'd2, 32'h0000_0C00);
        check(wf_done == 32'h0000_0C00, "interrupt reference job completes");
        check(irq_done === 1'b1 && plic_irq[0] === 1'b1, "JOB_DONE source up with IRQ_MASK = 0xFF");
        apb_write(12'h074, 32'h0000_00FE);
        check(irq_done === 1'b0 && plic_irq[0] === 1'b0, "IRQ_MASK bit 0 = 0 masks the JOB_DONE source");
        apb_write(12'h074, 32'h0000_0001);
        check(irq_done === 1'b1, "IRQ_MASK bit 0 = 1 unmasks the JOB_DONE source");
        apb_write(12'h074, 32'h0000_00FF);
        apb_write(12'h00C, 32'h0000_0001);
        // FAULT / WATCHDOG sources: strict port checks, W1C of the FAULT bit, SOFT_RESET clears both
        env_default; owner_grant = 0;
        bnd_begin(32'h0000_0C10, 30, 8'd2);
        bnd_finish(32'h0000_0C10);
        check(bd_fault[7:0] === 8'h04, "watchdog expiry in S_OWNER -> FAULT 0x04");
        check(irq_fault === 1'b1 && plic_irq[1] === 1'b1, "irq_fault is PLIC source bit 1 and is up after a FAULT");
        check(irq_watchdog === 1'b1 && plic_irq[6] === 1'b1, "irq_watchdog is PLIC source bit 6 and is up after a watchdog FAULT");
        apb_write(12'h00C, 32'h0000_0002);
        apb_read(12'h00C, rd); check(rd[1] === 1'b0 && rd[6] === 1'b1, "W1C clears the FAULT status bit, the WATCHDOG bit stays");
        soft_reset();
        apb_read(12'h00C, rd); check(rd[1] === 1'b0 && rd[6] === 1'b0, "SOFT_RESET clears the FAULT and WATCHDOG status bits");
        check(plic_irq[1] === 1'b0 && plic_irq[6] === 1'b0, "SOFT_RESET drops the FAULT and WATCHDOG PLIC sources");
        // JOB_DONE_ID of a faulted job stays, FAULT status of an engine fault is cleared by SOFT_RESET too
        env_default;
        bnd_owner(32'h0000_0C20, 24, 3, 1);
        check(bd_fault[7:0] === 8'h08 && bd_ist[1] === 1'b1, "engine fault: cause 0x08 and FAULT status");
        soft_reset();
        apb_read(12'h00C, rd); check(rd[1] === 1'b0, "SOFT_RESET clears the FAULT status of an engine fault");
        env_default;

        // 34. STATUS / OWNER_STATUS bits, CYCLES (E03, E07, E12, E15)
        soft_reset();
        weight_valid = 1'b0;
        apb_read(12'h008, rd); check(rd[3] === 1'b0, "STATUS.WEIGHT_OWNED follows weight_valid (0)");
        apb_read(12'h068, rd); check(rd[5] === 1'b0, "OWNER_STATUS.weight_valid follows weight_valid (0)");
        weight_valid = 1'b1;
        apb_read(12'h008, rd); check(rd[3] === 1'b1, "STATUS.WEIGHT_OWNED follows weight_valid (1)");
        apb_read(12'h068, rd); check(rd[5] === 1'b1, "OWNER_STATUS.weight_valid follows weight_valid (1)");
        output_pending = 1'b1; apb_read(12'h068, rd); check(rd[6] === 1'b1, "OWNER_STATUS.output_pending (1)");
        output_pending = 1'b0; apb_read(12'h068, rd); check(rd[6] === 1'b0, "OWNER_STATUS.output_pending (0)");
        dma_owner = 1'b1; apb_read(12'h068, rd); check(rd[1] === 1'b1 && rd[2] === 1'b0, "OWNER_STATUS: dma owner 1, cpu 0");
        dma_owner = 1'b0; apb_read(12'h068, rd); check(rd[1] === 1'b0 && rd[2] === 1'b1 && rd[3] === 1'b1, "OWNER_STATUS: idle -> cpu 1, quiescent 1");
        apb_read(12'h008, rd);
        check(rd[0] === 1'b0 && rd[1] === 1'b1 && rd[5] === 1'b0 && rd[6] === 1'b1 && rd[7] === 1'b0,
              "STATUS idle: BUSY 0, QUIESCENT 1, GUARD_FAILED 0, ENABLED 1, DONE 0");
        apb_read(12'h068, rd); check(rd[4] === 1'b0, "OWNER_STATUS.PARAM_VALID is 0 while parameter rows are missing");
        check(param_all_valid === 1'b0, "param_all_valid is 0 while parameter rows are missing");
        // SOFT_RESET of a dispatched node leaves the engine quiescent again
        respond_dispatch = 0;
        apb_write(12'h010, 32'd2);
        apb_write(12'h014, 32'h0000_0D00);
        wait_busy;
        apb_read(12'h008, rd); check(rd[1] === 1'b0 && rd[0] === 1'b1, "STATUS: QUIESCENT low and BUSY high while a node executes");
        soft_reset();
        apb_read(12'h008, rd); check(rd[1] === 1'b1 && rd[0] === 1'b0, "STATUS.QUIESCENT high again after SOFT_RESET of a busy node");
        apb_read(12'h068, rd); check(rd[3] === 1'b1, "OWNER_STATUS quiescent bit high after SOFT_RESET of a busy node");
        respond_dispatch = 1;
        // CYCLES restarts for every job
        run_node(8'd2, 32'h0000_0D10); apb_read(12'h020, cyc1);
        run_node(8'd2, 32'h0000_0D11); apb_read(12'h020, cyc2);
        check(cyc1 > 120 && cyc1 < 400, "CYCLES of a one-node job covers the CRC and is plausible");
        check(cyc2 === cyc1, "CYCLES restarts for every job (identical jobs give identical cycles)");
        // all 84 parameter rows written -> PARAM_VALID
        for (j = 0; j < 84; j = j + 1) load_param(j[6:0], p0);
        apb_read(12'h068, rd); check(rd[4] === 1'b1, "OWNER_STATUS.PARAM_VALID is 1 with all 84 parameter rows written");
        check(param_all_valid === 1'b1, "param_all_valid is 1 with all 84 parameter rows written");

        // 35. F-06 / F-02 results of the monitors that ran through the whole test
        check(mon_move_bad == 0, "the done bit of the node CUR_NODE moves to is clear in the clock CUR_NODE shows it");
        check(mon_move_cases >= 4, "the same-clock done-bit clear was exercised on nodes whose done bit was set");
`ifndef EITS_TB_LEGACY_RTL
        check(js_in_window == 0, "no job_start pulse ever fell inside a datapath reset window");
`endif
`ifndef EITS_TB_NO_WP6
        // the per-node cycle store is cleared by reset (valid bits), not by SOFT_RESET
        perf_pulse(8'd5, 32'd4242);
        perf_read(7'd5, rd); check(rd === 32'd4242, "PERF_DATA[5] stored before the reset");
        @(negedge clk); rst_n = 1'b0;
        repeat (3) @(negedge clk);
        rst_n = 1'b1;
        repeat (3) @(negedge clk);
        apb_read(12'h098, rd); check(rd === 32'd0, "PERF_IDX resets to 0");
        perf_read(7'd5, rd); check(rd === 32'd0, "reset clears the per-node cycle store (PERF_DATA reads 0 again)");
`endif

        repeat (10) @(posedge clk);
        if (errors == 0) begin
            $display("TB_P10_CSR: PASS checks=%0d errors=%0d", checks, errors);
            $finish;
        end else begin
            $display("TB_P10_CSR: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_CSR failed");
        end
    end

    // watchdog for the testbench itself
    initial begin
        #30_000_000;
        $display("TB_P10_CSR: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $fatal(1, "TB_P10_CSR timeout");
    end
endmodule
