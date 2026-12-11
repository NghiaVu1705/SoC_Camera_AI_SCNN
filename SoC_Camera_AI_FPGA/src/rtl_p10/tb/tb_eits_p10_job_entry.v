`timescale 1ns/1ps
// P8-02b TB: job entry points of eits_p10_sequencer (CR-P0-07 / CR-P0-10).
//
//  * The four model graphs start at START_NODE = 0 / 47 / 60 / 72 (coarse,
//    helmet, plate, OCR).  Each job runs the next_node chain of its model:
//    the dispatch order, the dispatched descriptor/parameter fields, the
//    scoreboard, CUR_NODE, JOB_DONE_ID, IRQ, CYCLES and the epoch are checked.
//  * JOB_DESC {FRAME_ID[31:16], 6'b0, MODEL[9:8], START_NODE[7:0]}, WROW_BASE
//    and WPARAM_BASE are latched at JOB_SUBMIT: the exported job context and the
//    per-dispatch absolute weight addressing must follow the latched values even
//    when firmware rewrites the registers while the job runs.
//  * Spec D.11: the `done` bit of a node is cleared when the job starts
//    executing it and set at COMMIT; the bits of every other node (also of the
//    other three models) keep their value.  A held engine lets the TB probe the
//    scoreboard while a node executes.
//  * START_NODE >= PROG_COUNT -> FAULT 0x01 at submit, scoreboard untouched.
//
// Tables: a synthetic 84-node program with the real chain topology (four chains,
// backward dependencies including two-input ADD nodes) is built in this file.
// With +VECDIR=<dir> the real 84-node bundle <dir>/p10_bundle.bin (written by
// firmware/target/ae350_smoke/tools/gen_p10_program.py) is loaded as well and the
// four jobs are repeated on it, with WROW_BASE/WPARAM_BASE taken from the
// bundle's model table.  Without +VECDIR that second phase is reported as
// skipped in the final line.
//
// Build against the legacy (pre-P8-02b) RTL with +define+EITS_TB_LEGACY_RTL: the
// new output ports are then not connected and the checks that read them are
// compiled out; every APB-visible check stays active.
//
// Fix round / WP6: every dispatched node's disp_dep_a/b and disp_next are compared with
// its descriptor; the engine model reports the cycles of every node through perf_*
// (dispatch handshake to node_done, one unique value per node and job) and the 84 x 32 bit
// store behind PERF_IDX / PERF_DATA is checked after every job and after every phase;
// the scoreboard monitor now also requires done[CUR_NODE] = 0 in every clock in which the
// job is busy (the clear happens in the clock CUR_NODE moves); a START_NODE that FAULTs at
// submit emits no job_start; a dropped submit leaves OWNER_STATUS.owner_tag.  Build against
// the RTL of the campaign wave A with +define+EITS_TB_PRE_WP6: only the WP6 ports are then
// left unconnected.
`ifdef EITS_TB_LEGACY_RTL
 `define EITS_TB_NO_WP6
`endif
`ifdef EITS_TB_PRE_WP6
 `define EITS_TB_NO_WP6
`endif
module tb_eits_p10_job_entry;
    reg clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;

    integer checks = 0;
    integer errors = 0;

    // A check passes only when `cond` is exactly 1 (an X result is a failure).
    // Only the first 40 failures are printed; all are counted.
    task check(input cond, input [1023:0] msg);
        begin
            checks = checks + 1;
            if (cond !== 1'b1) begin
                errors = errors + 1;
                if (errors <= 40) $display("FAIL: %0s at t=%0t", msg, $time);
            end
        end
    endtask

    // ---------------------------------------------------------------- helpers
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

    // deterministic pseudo-random generator (no simulator-dependent $random)
    function [31:0] lcg(input [31:0] x);
        lcg = x * 32'd1664525 + 32'd1013904223;
    endfunction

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

    // index of the lowest set bit of a node bitmap (255 if none)
    function [7:0] low_bit(input [83:0] v);
        integer i;
        reg found;
        begin
            low_bit = 8'hFF; found = 1'b0;
            for (i = 0; i < 84; i = i + 1)
                if (!found && v[i]) begin low_bit = i[7:0]; found = 1'b1; end
        end
    endfunction

    // model layout of the delivered program (Spec Appendix E)
    function integer m_first(input integer m);
        case (m) 0: m_first = 0; 1: m_first = 47; 2: m_first = 60; default: m_first = 72; endcase
    endfunction
    function integer m_count(input integer m);
        case (m) 0: m_count = 47; 1: m_count = 13; 2: m_count = 12; default: m_count = 12; endcase
    endfunction
    function integer model_of(input integer node);
        model_of = (node < 47) ? 0 : (node < 60) ? 1 : (node < 72) ? 2 : 3;
    endfunction

    // ---------------------------------------------------------------- DUT
    reg         psel, penable, pwrite;
    reg  [11:0] paddr;
    reg  [31:0] pwdata;
    wire [31:0] prdata;
    wire        pready, pslverr;

    wire [83:0] desc_written, param_written;
    wire        param_all_valid;

    wire        disp_valid;
    wire [7:0]  disp_node, disp_layer, disp_flags, disp_c, disp_param_idx;
    wire [3:0]  disp_op, disp_profile;
    wire [9:0]  disp_h, disp_w, disp_tile_count;
    wire [6:0]  disp_k;
    wire [4:0]  disp_g;
    wire        disp_src_arena, disp_dst_arena, disp_src_b_arena;
    wire [31:0] disp_param_w0, disp_param_w1, disp_param_w2, disp_param_w3;
    reg         node_done;
    reg         node_fault;
    reg  [7:0]  ext_fault_code;

    wire        wload_req;
    wire [7:0]  wload_layer, wload_param_idx;
    wire [9:0]  wload_row_base, wload_rows;
    reg         wload_done;
    wire        weight_valid;

    reg         output_retired;
    wire        irq, irq_done, irq_fault, irq_watchdog;
    wire [7:0]  plic_irq;
    wire [14:0] fault_info;
    wire [7:0]  cur_node;
    wire [83:0] score_done, score_busy, score_fault;
    wire [31:0] owner_status, prog_base, param_base;
    wire [7:0]  prog_count, param_count;
    wire        busy;

    // WP6 ports (contract S1.4)
    wire [7:0]  disp_dep_a, disp_dep_b, disp_next;
    wire [31:0] wd_limit;
    reg         perf_valid = 1'b0;
    reg  [7:0]  perf_node = 8'd0;
    reg  [31:0] perf_cycles = 32'd0;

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

    eits_p10_sequencer #(.CLK_MHZ(50)) u_seq (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr),
        .pwdata(pwdata), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .host_valid(1'b0), .host_is_param(1'b0), .host_index(7'd0),
        .host_wdata(128'd0),
        .desc_written(desc_written), .param_written(param_written),
        .param_all_valid(param_all_valid),
        .disp_valid(disp_valid), .disp_ready(1'b1),
        .disp_node(disp_node), .disp_layer(disp_layer), .disp_op(disp_op),
        .disp_profile(disp_profile), .disp_flags(disp_flags),
        .disp_src_arena(disp_src_arena), .disp_dst_arena(disp_dst_arena),
        .disp_src_b_arena(disp_src_b_arena), .disp_c(disp_c),
        .disp_h(disp_h), .disp_w(disp_w), .disp_k(disp_k), .disp_g(disp_g),
        .disp_tile_count(disp_tile_count), .disp_param_idx(disp_param_idx),
        .disp_param_w0(disp_param_w0), .disp_param_w1(disp_param_w1),
        .disp_param_w2(disp_param_w2), .disp_param_w3(disp_param_w3),
        .node_done(node_done), .node_fault(node_fault),
        .ext_fault_code(ext_fault_code), .engine_progress(1'b0),
        .wload_req(wload_req), .wload_layer(wload_layer),
        .wload_param_idx(wload_param_idx), .wload_row_base(wload_row_base),
        .wload_rows(wload_rows), .wload_done(wload_done),
        .wload_error(1'b0), .weight_valid(weight_valid),
        .output_retired(output_retired),
        .owner_grant(1'b1), .quiescent(1'b1),
        .owner_req(), .owner_active(),
        .dma_owner(1'b0), .output_pending(1'b0),
        .dma_status(32'd0), .dma_done(1'b0), .dma_error(1'b0),
        .cam_frame(1'b0), .vid_shell(1'b0), .spool_event(1'b0),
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

    // ---------------------------------------------------------------- APB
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

    // one-clock export pulses (stay 0 for legacy RTL)
    integer job_start_cnt = 0;
    integer soft_pulse_cnt = 0;
`ifndef EITS_TB_LEGACY_RTL
    always @(posedge clk) begin
        if (job_start) job_start_cnt = job_start_cnt + 1;
        if (ctrl_soft_reset) soft_pulse_cnt = soft_pulse_cnt + 1;
    end
`endif

    task soft_reset;
        integer sp_before;
        begin
            sp_before = soft_pulse_cnt;
            apb_write(12'h004, 32'h0000_0005 | 32'h0000_0002);   // ENABLE|SOFT_RESET|IRQ_EN
            repeat (3) @(posedge clk);
`ifndef EITS_TB_LEGACY_RTL
            check(soft_pulse_cnt == sp_before + 1, "ctrl_soft_reset pulses once per CTRL.SOFT_RESET");
`endif
        end
    endtask

    // ---------------------------------------------------------------- tables
    reg [127:0] tb_desc  [0:83];
    reg [127:0] tb_param [0:83];

    task build_synthetic;
        integer n, m, f, c, j;
        reg [7:0] dep_a, dep_b, nxt, flags, layer;
        reg [3:0] op, prof;
        reg [31:0] r0, r1, r3;
        reg [9:0] rbase, rrows;
        reg [11:0] pbase;
        begin
            for (n = 0; n < 84; n = n + 1) begin
                m = model_of(n); f = m_first(m); c = m_count(m); j = n - f;
                dep_a = (j == 0) ? 8'hFF : (n - 1);
                dep_b = 8'hFF;
                op = 4'd0; prof = 4'd0;
                if (j > 2 && (j % 5) == 4) begin      // two-input ADD with a skip dependency
                    op = 4'd1; prof = 4'd4; dep_b = n - 3;
                end else if (j > 0 && (j % 7) == 3) begin
                    op = 4'd3; prof = 4'd5;
                end
                nxt = (j == c - 1) ? 8'hFF : (n + 1);
                flags = (j == 0) ? 8'h41 : (j == c - 1) ? 8'h80 : 8'h01;
                layer = j;
                tb_desc[n] = make_desc(n, layer, op, prof, flags, dep_a, dep_b, n,
                                       1 + ((n * 37) % 128), 1 + ((n * 13) % 192),
                                       1 + ((n * 29) % 320), (n * 5) % 64,
                                       1 + (n % 11), 1 + ((n * 53) % 480), nxt);
                r0 = lcg(32'h1000 + n); r1 = lcg(r0); r3 = lcg(r1);
                rbase = (n * 13 + 7) % 1000;
                rrows = 1 + (n % 50);
                pbase = (n * 37) % 4096;
                tb_param[n] = {r3, {pbase, rrows, rbase}, r1, r0};
            end
        end
    endtask

    // real bundle (Phase B)
    reg [7:0]  bundle [0:3199];
    reg [31:0] real_first [0:3];
    reg [31:0] real_wrow  [0:3];
    reg [31:0] real_wparam [0:3];
    reg        real_loaded;

    function [31:0] rd32(input integer off);
        rd32 = {bundle[off + 3], bundle[off + 2], bundle[off + 1], bundle[off]};
    endfunction

    task load_bundle(input [2047:0] path, output ok);
        integer fd, n, i, b;
        reg [127:0] w;
        reg [31:0] weights_bytes;
        begin
            ok = 1'b0;
            fd = $fopen(path, "rb");
            if (fd != 0) begin
                n = $fread(bundle, fd, 0, 3200);
                $fclose(fd);
                if (n == 3200 && rd32(0) == 32'h4230_3150 && rd32(12) == 32'd84) begin
                    for (i = 0; i < 84; i = i + 1) begin
                        w = 128'd0;
                        for (b = 15; b >= 0; b = b - 1) w = {w[119:0], bundle[512 + 16 * i + b]};
                        tb_desc[i] = w;
                        w = 128'd0;
                        for (b = 15; b >= 0; b = b - 1) w = {w[119:0], bundle[1856 + 16 * i + b]};
                        tb_param[i] = w;
                    end
                    weights_bytes = rd32(32'h54 + 2 * 40 + 4);
                    for (i = 0; i < 4; i = i + 1) begin
                        real_first[i]  = rd32(32'h11C + 32 * i);
                        real_wrow[i]   = rd32(32'h11C + 32 * i + 8) / 32'd192;
                        real_wparam[i] = weights_bytes + rd32(32'h11C + 32 * i + 16);
                    end
                    ok = 1'b1;
                end
            end
        end
    endtask

    task host_load_tables;
        integer i;
        begin
            apb_write(12'h08C, 32'h0000_0004);              // host window soft reset
            apb_write(12'h080, 32'h0000_0100);              // index 0, descriptors, auto_inc
            for (i = 0; i < 84; i = i + 1) begin
                apb_write(12'h084, tb_desc[i][31:0]);
                apb_write(12'h084, tb_desc[i][63:32]);
                apb_write(12'h084, tb_desc[i][95:64]);
                apb_write(12'h084, tb_desc[i][127:96]);
            end
            apb_write(12'h080, 32'h0000_0180);              // index 0, parameters, auto_inc
            for (i = 0; i < 84; i = i + 1) begin
                apb_write(12'h084, tb_param[i][31:0]);
                apb_write(12'h084, tb_param[i][63:32]);
                apb_write(12'h084, tb_param[i][95:64]);
                apb_write(12'h084, tb_param[i][127:96]);
            end
        end
    endtask

    // ---------------------------------------------------------------- expected job
    reg [7:0]  exp_seq [0:127];
    integer    exp_n;
    integer    seq_n;
    reg [7:0]  exp_start;
    reg [1:0]  exp_model;
    reg [15:0] exp_frame;
    reg [11:0] exp_wrow;
    reg [19:0] exp_wparam;
    reg [31:0] exp_id;
    reg [83:0] exp_done;              // TB model of the done scoreboard

    task build_chain(input [7:0] start);
        reg [7:0] cur;
        integer guard;
        begin
            exp_n = 0; cur = start; guard = 0;
            while (cur != 8'hFF && guard < 100) begin
                exp_seq[exp_n] = cur;
                exp_n = exp_n + 1;
                cur = tb_desc[cur][15:8];
                guard = guard + 1;
            end
        end
    endtask

    // ---------------------------------------------------------------- engine model
    integer node_delay   = 6;        // clocks from dispatch to node_done
    integer retire_delay = 3;        // clocks from node_done to output_retired
    integer wload_delay  = 4;        // clocks from wload_req to wload_done
    integer hold_at      = -1;       // node index at which the engine holds
    reg     holding      = 1'b0;     // the engine is held at hold_at
    integer wl_count     = 0;        // weight reloads requested
    integer fault_at     = -1;       // node index at which the engine reports a fault
    reg [7:0] fault_code_cfg = 8'h09;

    reg [7:0]  cap_node, cap_layer, cap_flags, cap_c, cap_pidx;
    reg [3:0]  cap_op, cap_prof;
    reg [9:0]  cap_h, cap_w, cap_tile;
    reg [6:0]  cap_k;
    reg [4:0]  cap_g;
    reg [31:0] cap_w0, cap_w1, cap_w2, cap_w3;
    reg [12:0] cap_wrow_abs;
    reg [20:0] cap_wparam_off;
    reg [7:0]  cap_dep_a, cap_dep_b, cap_next;
    reg [31:0] exp_perf [0:83];         // cycles the engine model reported per node (0 = never)
    integer    perf_cnt = 0;            // clocks since the dispatch handshake
    reg [7:0]  perf_bn = 8'd0;
    reg [83:0] busy_q;
    reg        node_busy = 1'b0;
    integer    node_timer = 0;
    integer    retire_cnt = 0;
    integer    wl_timer = 0;
    reg        wl_busy = 1'b0;
    reg [7:0]  bn;
    reg [127:0] ed;
    reg [127:0] ep;
    reg [12:0] e_wrow_abs;
    reg [20:0] e_wparam_off;
    wire       busy_new = |(score_busy & ~busy_q);

    always @(posedge clk) begin
        busy_q <= score_busy;
        node_done <= 1'b0;
        node_fault <= 1'b0;
        perf_valid <= 1'b0;
        if (node_busy) perf_cnt <= perf_cnt + 1;
        // the CSR presents a node: remember its fields (the handshake follows)
        if (disp_valid) begin
            cap_node <= disp_node; cap_layer <= disp_layer; cap_flags <= disp_flags;
            cap_c <= disp_c; cap_pidx <= disp_param_idx; cap_op <= disp_op;
            cap_prof <= disp_profile; cap_h <= disp_h; cap_w <= disp_w;
            cap_tile <= disp_tile_count; cap_k <= disp_k; cap_g <= disp_g;
            cap_w0 <= disp_param_w0; cap_w1 <= disp_param_w1;
            cap_w2 <= disp_param_w2; cap_w3 <= disp_param_w3;
`ifndef EITS_TB_LEGACY_RTL
            cap_wrow_abs <= disp_wrow_abs; cap_wparam_off <= disp_wparam_off;
`endif
`ifndef EITS_TB_NO_WP6
            cap_dep_a <= disp_dep_a; cap_dep_b <= disp_dep_b; cap_next <= disp_next;
`endif
        end
        // a new busy bit = the dispatch handshake of the previous clock
        if (busy_new) begin
            bn = low_bit(score_busy & ~busy_q);
            if (seq_n < exp_n) begin
                check(bn == exp_seq[seq_n], "dispatch order follows the next_node chain");
                ed = tb_desc[exp_seq[seq_n]];
                ep = tb_param[exp_seq[seq_n]];
                check(cap_node == ed[127:120] && cap_layer == ed[119:112],
                      "dispatched node_id/layer_id match the descriptor");
                check(cap_op == ed[111:108] && cap_prof == ed[107:104] && cap_flags == ed[103:96],
                      "dispatched op/profile/flags match the descriptor");
                check(cap_c == ed[63:56] && cap_h == ed[55:46] && cap_w == ed[45:36],
                      "dispatched C/H/W match the descriptor");
                check(cap_k == ({1'b0, ed[35:30]} + 7'd1) && cap_g == {1'b0, ed[29:26]} &&
                      cap_tile == ed[25:16], "dispatched K/G/tile match the descriptor");
                check(cap_pidx == ed[76:69], "dispatched param_idx matches the descriptor");
                check({cap_w3, cap_w2, cap_w1, cap_w0} == ep,
                      "dispatched parameter words match the parameter table");
`ifndef EITS_TB_LEGACY_RTL
                e_wrow_abs = {1'b0, exp_wrow} + {3'd0, ep[73:64]};
                e_wparam_off = {1'b0, exp_wparam} + {5'd0, ep[95:84], 4'd0};
                check(cap_wrow_abs == e_wrow_abs,
                      "disp_wrow_abs = WROW_BASE + weight_row_base");
                check(cap_wparam_off == e_wparam_off,
                      "disp_wparam_off = WPARAM_BASE + 16 * param_base");
                check(job_start_node == exp_start && job_model == exp_model &&
                      job_frame_id == exp_frame,
                      "job_start_node/job_model/job_frame_id equal the values latched at submit");
                check(job_wrow_base == exp_wrow && job_wparam_base == exp_wparam &&
                      job_id == exp_id,
                      "job_wrow_base/job_wparam_base/job_id equal the values latched at submit");
`endif
`ifndef EITS_TB_NO_WP6
                check(cap_dep_a == ed[93:86] && cap_dep_b == ed[85:78],
                      "disp_dep_a / disp_dep_b = descriptor dependency fields (bits 93:86, 85:78)");
                check(cap_next == ed[15:8], "disp_next = descriptor next_node field (bits 15:8)");
`endif
            end else begin
                check(1'b0, "no dispatch beyond the end of the chain");
            end
            seq_n = seq_n + 1;
            perf_bn <= bn; perf_cnt <= 1;
            output_retired <= 1'b0;                  // cleared by the next dispatch
            if (fault_at == bn) begin                // the engine reports a fault instead of finishing
                node_fault <= 1'b1;
                ext_fault_code <= fault_code_cfg;
                node_busy <= 1'b0;
            end else begin
                node_busy <= 1'b1;
                node_timer <= node_delay;
            end
            if (hold_at == bn) holding <= 1'b1;
        end else if (node_busy && !holding) begin
            if (node_timer <= 1) begin
                node_busy <= 1'b0;
                node_done <= 1'b1;
                retire_cnt <= retire_delay;
`ifndef EITS_TB_NO_WP6
                // the datapath reports the node's cycles with a one-clock perf_valid
                perf_valid <= 1'b1; perf_node <= perf_bn;
                perf_cycles <= {perf_bn, 8'h00, perf_cnt[15:0]};
                exp_perf[perf_bn[6:0]] = {perf_bn, 8'h00, perf_cnt[15:0]};
`endif
            end else begin
                node_timer <= node_timer - 1;
            end
        end
        if (retire_cnt != 0) begin
            if (retire_cnt == 1) output_retired <= 1'b1;
            retire_cnt <= retire_cnt - 1;
        end
`ifndef EITS_TB_LEGACY_RTL
        // a real engine aborts its node on CTRL.SOFT_RESET
        if (ctrl_soft_reset) begin
            node_busy <= 1'b0;
            holding <= 1'b0;
            retire_cnt <= 0;
        end
`endif
    end

    // weight bank model: one answer per request after wload_delay clocks
    always @(posedge clk) begin
        wload_done <= 1'b0;
        if (wload_req) begin
            wl_count = wl_count + 1;
            wl_busy <= 1'b1;
            wl_timer <= wload_delay;
            check(wload_layer == tb_desc[disp_node][119:112] &&
                  wload_param_idx == tb_desc[disp_node][76:69],
                  "wload_layer/wload_param_idx follow the dispatched descriptor");
            check(wload_row_base == tb_param[disp_node][73:64] &&
                  wload_rows == tb_param[disp_node][83:74],
                  "wload_row_base/wload_rows are the parameter word 2 fields");
        end else if (wl_busy) begin
            if (wl_timer <= 1) begin
                wl_busy <= 1'b0;
                wload_done <= 1'b1;
            end else begin
                wl_timer <= wl_timer - 1;
            end
        end
`ifndef EITS_TB_LEGACY_RTL
        if (ctrl_soft_reset) wl_busy <= 1'b0;       // the weight loader aborts as well
`endif
    end

`ifndef EITS_TB_LEGACY_RTL
    // ---------------------------------------------------------------- scoreboard monitor
    // Every clock of every phase: a done bit is set only for the node CUR_NODE was on (COMMIT),
    // cleared only for the node CUR_NODE is on now (Spec D.11: cleared in the clock CUR_NODE moves
    // to it), or all at once by SOFT_RESET; while the job is busy the done bit of CUR_NODE is
    // clear in every clock (also in the first FETCH clock); at most one node is busy and a busy
    // node is not done.
    reg [83:0] mon_done_q;
    reg [7:0]  mon_cur_q;
    reg        mon_soft_q;
    reg        mon_primed = 1'b0;
    reg [83:0] mon_diff;
    integer    mon_viol = 0;
    integer    mon_clocks = 0;
    integer    mon_moves = 0;         // clocks in which CUR_NODE moved while busy
    always @(posedge clk) begin
        if (rst_n) begin
            mon_done_q <= score_done;
            mon_cur_q <= cur_node;
            mon_soft_q <= ctrl_soft_reset;
            mon_clocks = mon_clocks + 1;
            if (mon_primed) begin
                mon_diff = score_done ^ mon_done_q;
                if (mon_diff != 84'd0) begin
                    if (mon_soft_q) begin
                        if (score_done != 84'd0) begin
                            mon_viol = mon_viol + 1;
                            if (mon_viol <= 5) $display("MONITOR: done bits survive SOFT_RESET at t=%0t", $time);
                        end
                    end else begin
                        if (((score_done & ~mon_done_q) & ~(84'd1 << mon_cur_q)) != 84'd0) begin
                            mon_viol = mon_viol + 1;
                            if (mon_viol <= 5) $display("MONITOR: a done bit was set for a node other than CUR_NODE %0d at t=%0t",
                                                        mon_cur_q, $time);
                        end
                        if (((~score_done & mon_done_q) & ~(84'd1 << cur_node)) != 84'd0) begin
                            mon_viol = mon_viol + 1;
                            if (mon_viol <= 5) $display("MONITOR: a done bit was cleared for a node other than the new CUR_NODE %0d at t=%0t",
                                                        cur_node, $time);
                        end
                    end
                end
                if (busy === 1'b1 && cur_node < 8'd84) begin
                    if (cur_node != mon_cur_q) mon_moves = mon_moves + 1;
                    if (score_done[cur_node] !== 1'b0) begin
                        mon_viol = mon_viol + 1;
                        if (mon_viol <= 5) $display("MONITOR: done bit of the executing node %0d is set at t=%0t", cur_node, $time);
                    end
                end
                if ((score_busy & (score_busy - 84'd1)) != 84'd0) begin
                    mon_viol = mon_viol + 1;
                    if (mon_viol <= 5) $display("MONITOR: more than one busy node at t=%0t", $time);
                end
                if ((score_busy & score_done) != 84'd0) begin
                    mon_viol = mon_viol + 1;
                    if (mon_viol <= 5) $display("MONITOR: a busy node is marked done at t=%0t", $time);
                end
                if ((^score_done) === 1'bx || (^score_busy) === 1'bx) begin
                    mon_viol = mon_viol + 1;
                    if (mon_viol <= 5) $display("MONITOR: X on the scoreboard at t=%0t", $time);
                end
            end
            mon_primed <= 1'b1;
        end
    end
`endif

    // ---------------------------------------------------------------- per-node cycle store (R-EX-10)
    integer pi;
    reg [31:0] pdata;
    task check_perf_node(input [7:0] n);
        begin
            apb_write(12'h098, {24'd0, n});
            apb_read(12'h09C, pdata);
            check(pdata == exp_perf[n[6:0]], "PERF_DATA[node] = the cycles the datapath reported for the node");
        end
    endtask

    task check_perf_all;
        begin
            for (pi = 0; pi < 84; pi = pi + 1) begin
                apb_write(12'h098, pi);
                apb_read(12'h09C, pdata);
                check(pdata == exp_perf[pi], "PERF_DATA of every node equals the reported cycles (0 = never measured)");
            end
        end
    endtask

    // ---------------------------------------------------------------- job runner
    reg     real_phase = 1'b0;      // 0: synthetic program, 1: real bundle
    integer jobno = 0;
    integer wl_before;
    integer js_before;
    reg [31:0] rd, rd2;
    reg [6:0]  epoch_before;
    integer    k_poll;

    function [15:0] frame_of(input integer n);
        frame_of = 16'h1000 + 16'h0101 * n[15:0];
    endfunction

    // program JOB_DESC/WROW/WPARAM, set the expectations and submit one job
    task start_job(input [7:0] start, input [1:0] model, input [11:0] wrow,
                   input [19:0] wparam);
        begin
            jobno = jobno + 1;
            exp_start = start; exp_model = model; exp_frame = frame_of(jobno);
            exp_wrow = wrow; exp_wparam = wparam;
            exp_id = 32'h0000_2000 + jobno;
            build_chain(start);
            seq_n = 0;
            apb_write(12'h090, {20'd0, wrow});
            apb_write(12'h094, {12'd0, wparam});
            apb_write(12'h010, {exp_frame, 6'd0, model, start});
            apb_read(12'h068, rd); epoch_before = rd[15:9];
            wl_before = wl_count;
            js_before = job_start_cnt;
            apb_write(12'h014, exp_id);
        end
    endtask

    task wait_job(input integer max_polls, output ok);
        integer k;
        begin
            k = 0; rd = 32'd0;
            while (rd != exp_id && k < max_polls) begin
                repeat (50) @(posedge clk);
                apb_read(12'h018, rd);
                k = k + 1;
            end
            ok = (rd == exp_id);
        end
    endtask

    integer i;
    reg ok;

    // checks after a completed job; `expect_reloads` = weight reloads of the job
    task check_job_done(input integer expect_reloads);
        reg [31:0] cyc;
        begin
            check(seq_n == exp_n, "the job dispatched exactly the nodes of its chain");
            for (i = 0; i < exp_n; i = i + 1) exp_done[exp_seq[i]] = 1'b1;
            apb_read(12'h058, rd);
            check(rd[7:0] == exp_seq[exp_n - 1], "CUR_NODE = last node of the chain");
            apb_read(12'h05C, rd);  check(rd == exp_done[31:0],  "SCOREBOARD0 = done[31:0]");
            apb_read(12'h060, rd);  check(rd == exp_done[63:32], "SCOREBOARD1 = done[63:32]");
            apb_read(12'h064, rd);
            check(rd == {12'd0, exp_done[83:64]},
                  "SCOREBOARD2 = done[83:64], busy_count 0, busy_any 0, fault_any 0");
            apb_read(12'h00C, rd);
            check(rd[0] == 1'b1 && rd[1] == 1'b0, "IRQ_STATUS: JOB_DONE set, FAULT clear");
            check(irq_done == 1'b1 && irq == 1'b1, "done interrupt asserted");
            apb_write(12'h00C, 32'h0000_0001);
            check(irq_done == 1'b0, "done interrupt cleared by W1C");
            apb_read(12'h01C, rd);  check(rd == 32'd0, "FAULT_INFO clear");
            apb_read(12'h018, rd);  check(rd == exp_id, "JOB_DONE_ID = submitted code");
            apb_read(12'h020, cyc);
            check(cyc >= 125 * exp_n, "CYCLES covers the 120-clock CRC of every node");
            apb_read(12'h068, rd);
            check(rd[15:9] == epoch_before + 7'd1 && rd[23:16] == exp_id[7:0],
                  "OWNER_STATUS epoch advanced once, owner tag = job id");
            check(wl_count - wl_before == expect_reloads,
                  "one weight reload per node (every layer id differs from the loaded one)");
`ifndef EITS_TB_LEGACY_RTL
            check(job_start_cnt == js_before + 1, "exactly one job_start pulse per accepted submit");
`endif
`ifndef EITS_TB_NO_WP6
            for (pi = 0; pi < exp_n; pi = pi + 1) check_perf_node(exp_seq[pi]);
`endif
        end
    endtask

    // one model job (optionally scribbling over the registers while it runs)
    task run_model_job(input integer m, input integer scribble);
        reg [7:0] st;
        reg [11:0] wr;
        reg [19:0] wp;
        begin
            if (real_phase) begin
                st = real_first[m][7:0]; wr = real_wrow[m][11:0]; wp = real_wparam[m][19:0];
            end else begin
                st = m_first(m); wr = wrow_synth(m); wp = wparam_synth(m);
            end
            start_job(st, m[1:0], wr, wp);
            check(exp_n == m_count(m), "next_node chain from START_NODE has the model's node count");
            if (scribble != 0) begin
                k_poll = 0;
                while (seq_n < 1 && k_poll < 4000) begin @(posedge clk); k_poll = k_poll + 1; end
                apb_write(12'h010, 32'hDEAD_03FF);
                apb_write(12'h090, 32'h0000_0ABC);
                apb_write(12'h094, 32'h000D_EF01);
            end
            wait_job(1200, ok);
            check(ok, "job completes");
            if (ok) check_job_done(exp_n);
        end
    endtask

    // WROW_BASE / WPARAM_BASE per model (bundle of 11/11/2026: Spec D.3)
    function [11:0] wrow_synth(input integer m);
        case (m) 0: wrow_synth = 12'd0; 1: wrow_synth = 12'd1018;
                 2: wrow_synth = 12'd1198; default: wrow_synth = 12'd1347; endcase
    endfunction
    function [19:0] wparam_synth(input integer m);
        case (m) 0: wparam_synth = 20'h5FA00; 1: wparam_synth = 20'h67140;
                 2: wparam_synth = 20'h694B0; default: wparam_synth = 20'h6B3A0; endcase
    endfunction

    // the four models with their entry points
    task run_four_models(input integer scribble);
        integer m;
        begin
            for (m = 0; m < 4; m = m + 1) run_model_job(m, scribble);
        end
    endtask

    // hold the engine at `node` of model m's chain and probe the scoreboard
    task run_hold_probe(input integer m, input integer node);
        reg [83:0] exp_pre;
        reg [31:0] sb0, sb1, sb2;
        reg [7:0] st;
        reg [11:0] wr;
        reg [19:0] wp;
        integer k;
        begin
            if (real_phase) begin
                st = real_first[m][7:0]; wr = real_wrow[m][11:0]; wp = real_wparam[m][19:0];
            end else begin
                st = m_first(m); wr = wrow_synth(m); wp = wparam_synth(m);
            end
            hold_at = node; holding = 1'b0;
            exp_pre = exp_done;                 // every node of every model done from an earlier job
            start_job(st, m[1:0], wr, wp);
            k = 0;
            while (!holding && k < 4000) begin repeat (10) @(posedge clk); k = k + 1; end
            check(holding, "the engine reaches the node it is held at");
            exp_pre[node] = 1'b0;               // executing node: done bit cleared
            apb_read(12'h05C, sb0); apb_read(12'h060, sb1); apb_read(12'h064, sb2);
            check(sb0 == exp_pre[31:0] && sb1 == exp_pre[63:32] && sb2[19:0] == exp_pre[83:64],
                  "Spec D.11: executing node clear; other nodes (own chain or other models) keep done");
            check(sb2[27:20] == 8'd1 && sb2[28] == 1'b1 && sb2[29] == 1'b0 && sb2[31:30] == 2'b00,
                  "SCOREBOARD2 busy_count 1, busy_any 1, fault_any 0 while a node executes");
            check(score_busy == (84'd1 << node), "busy bit = the executing node");
            apb_read(12'h058, rd);
            check(rd[7:0] == node[7:0], "CUR_NODE = the executing node");
            hold_at = -1; holding = 1'b0;       // release the engine
            wait_job(1200, ok);
            check(ok, "held job completes after the release");
            if (ok) check_job_done(exp_n);
        end
    endtask

    // START_NODE that the CSR must reject at submit
    task run_bad_start(input [7:0] start, input [1:0] model);
        reg [83:0] prev_done;
        reg [31:0] sb0, sb1, sb2;
        begin
            prev_done = exp_done;
            jobno = jobno + 1;
            exp_id = 32'h0000_2000 + jobno;
            exp_n = 0; seq_n = 0;
            js_before = job_start_cnt;
            apb_write(12'h010, {frame_of(jobno), 6'd0, model, start});
            apb_write(12'h014, exp_id);
            repeat (40) @(posedge clk);
`ifndef EITS_TB_LEGACY_RTL
            // contract S1.4: job_start marks an accepted job that runs; a START_NODE that FAULTs at
            // submit starts nothing, so the datapath must not prefetch a record for it
            check(job_start_cnt == js_before, "a START_NODE that FAULTs at submit emits no job_start pulse");
`endif
            apb_read(12'h01C, rd);
            check(rd[7:0] == 8'h01, "START_NODE >= PROG_COUNT -> FAULT cause 0x01");
            check(rd[9:8] == 2'd2 && rd[14:13] == 2'd0 && rd[12:10] == start[2:0],
                  "FAULT 0x01 source CSR, type descriptor/limit, slot START_NODE[2:0]");
            apb_read(12'h00C, rd2);
            check(rd2[1] == 1'b1 && rd2[0] == 1'b0, "FAULT IRQ set, JOB_DONE clear");
            check(irq_fault == 1'b1 && irq == 1'b1, "fault interrupt asserted");
            apb_read(12'h068, rd);
            check(rd[23:16] == exp_id[7:0], "a START_NODE-rejected submit is accepted: owner_tag follows its code");
            check(seq_n == 0, "no node is dispatched for a rejected START_NODE");
            apb_read(12'h05C, sb0); apb_read(12'h060, sb1); apb_read(12'h064, sb2);
            check(sb0 == prev_done[31:0] && sb1 == prev_done[63:32] && sb2[19:0] == prev_done[83:64],
                  "a rejected submit leaves the done scoreboard untouched");
            check(sb2[28] == 1'b0 && sb2[27:20] == 8'd0, "nothing is busy after a rejected submit");
            check(sb2[29] == 1'b1, "SCOREBOARD2 fault_any set after a rejected submit");
            apb_read(12'h008, rd);
            check(rd[5] == 1'b1 && rd[0] == 1'b0, "STATUS GUARD_FAILED set, not BUSY");
        end
    endtask


`ifndef EITS_TB_LEGACY_RTL
    // ---------------------------------------------------------------- randomized phase
    // Fixed-seed (LCG) mix of normal jobs, SOFT_RESET at a random moment of a
    // running job, engine node faults, descriptor faults (unmet dependency,
    // checksum) and rejected START_NODE values.  Every scenario ends in a known
    // state, every fault is classified, and the scoreboard monitor runs all along.
    reg [31:0] rseed;

    task rnd_next(output integer v, input integer n);
        begin
            rseed = lcg(rseed);
            v = (rseed >> 8) % n;
        end
    endtask

    task pick_model(input integer m, output [7:0] st, output [11:0] wr, output [19:0] wp);
        begin
            if (real_phase) begin
                st = real_first[m][7:0]; wr = real_wrow[m][11:0]; wp = real_wparam[m][19:0];
            end else begin
                st = m_first(m); wr = wrow_synth(m); wp = wparam_synth(m);
            end
        end
    endtask

    // rewrite one descriptor of the DUT through the APB host window
    task host_write_desc(input [6:0] idx, input [127:0] d);
        begin
            apb_write(12'h080, {23'd0, 1'b0, 1'b0, idx});
            apb_write(12'h084, d[31:0]);
            apb_write(12'h084, d[63:32]);
            apb_write(12'h084, d[95:64]);
            apb_write(12'h084, d[127:96]);
        end
    endtask

    task wait_fault(input integer max_polls, output [31:0] fi);
        integer k;
        begin
            k = 0; fi = 32'd0;
            while (fi[7:0] == 8'h00 && k < max_polls) begin
                repeat (40) @(posedge clk);
                apb_read(12'h01C, fi);
                k = k + 1;
            end
        end
    endtask

    // state after a fault at chain position kprefix: the nodes before it are done
    task check_fault_state(input [7:0] cause, input [1:0] src, input [1:0] typ,
                           input [7:0] node, input integer kprefix);
        reg [83:0] expm;
        integer q;
        reg [31:0] fi, sb0, sb1, sb2, stt;
        begin
            expm = 84'd0;
            for (q = 0; q < kprefix; q = q + 1) expm[exp_seq[q]] = 1'b1;
            apb_read(12'h01C, fi);
            check(fi[7:0] == cause && fi[9:8] == src && fi[14:13] == typ && fi[12:10] == node[2:0],
                  "FAULT_INFO cause/source/type/slot of the injected fault");
            apb_read(12'h058, rd);
            check(rd[7:0] == node, "CUR_NODE = the faulting node");
            apb_read(12'h05C, sb0); apb_read(12'h060, sb1); apb_read(12'h064, sb2);
            check(sb0 == expm[31:0] && sb1 == expm[63:32] && sb2[19:0] == expm[83:64],
                  "done bits = committed prefix of the chain, faulting node clear");
            check(sb2[29] == 1'b1 && sb2[28] == 1'b0, "fault_any set, no node busy");
            apb_read(12'h00C, rd);
            check(rd[1] == 1'b1 && rd[0] == 1'b0, "FAULT IRQ set, JOB_DONE clear");
            apb_read(12'h008, stt);
            check(stt[5] == 1'b1 && stt[0] == 1'b0, "STATUS GUARD_FAILED set, not BUSY");
        end
    endtask

    integer rn_job, rn_rst, rn_nf, rn_dep, rn_crc, rn_bad;

    task run_random_phase(input integer iterations);
        integer it, act, m, k, node, cyc, code, other;
        reg [7:0] st;
        reg [11:0] wr;
        reg [19:0] wp;
        reg [127:0] dmod;
        reg [31:0] fi, sb0, sb1, sb2, stt;
        begin
            rn_job = 0; rn_rst = 0; rn_nf = 0; rn_dep = 0; rn_crc = 0; rn_bad = 0;
            rseed = 32'h5EED_C0DE;
            soft_reset; exp_done = 84'd0;
            for (it = 0; it < iterations; it = it + 1) begin
                rnd_next(act, 100);
                rnd_next(m, 4);
                rnd_next(node_delay, 14);   node_delay = node_delay + 1;
                rnd_next(wload_delay, 8);   wload_delay = wload_delay + 1;
                rnd_next(retire_delay, 6);  retire_delay = retire_delay + 1;
                pick_model(m, st, wr, wp);
                if (act < 40) begin
                    // a normal job: its done bits join those of the earlier jobs
                    rnd_next(cyc, 2);
                    run_model_job(m, cyc);
                    rn_job = rn_job + 1;
                end else if (act < 55) begin
                    // SOFT_RESET at a random moment of a running job
                    start_job(st, m[1:0], wr, wp);
                    rnd_next(cyc, 3000);
                    repeat (cyc) @(posedge clk);
                    soft_reset;
                    exp_done = 84'd0;
                    apb_read(12'h008, stt);
                    check(stt[0] == 1'b0 && stt[5] == 1'b0 && stt[7] == 1'b0,
                          "SOFT_RESET mid-job: engine idle, no fault");
                    apb_read(12'h01C, fi);
                    check(fi == 32'd0, "SOFT_RESET mid-job clears FAULT_INFO");
                    apb_read(12'h05C, sb0); apb_read(12'h060, sb1); apb_read(12'h064, sb2);
                    check(sb0 == 32'd0 && sb1 == 32'd0 && sb2 == 32'd0,
                          "SOFT_RESET mid-job clears the scoreboard");
                    check(score_busy == 84'd0, "SOFT_RESET mid-job clears the busy bits");
                    rn_rst = rn_rst + 1;
                end else if (act < 65) begin
                    // the engine reports a fault at a random node of the chain
                    soft_reset; exp_done = 84'd0;
                    build_chain(st);
                    rnd_next(k, exp_n);
                    node = exp_seq[k];
                    rnd_next(code, 4);
                    fault_code_cfg = (code == 0) ? 8'h07 : (code == 1) ? 8'h09 :
                                     (code == 2) ? 8'h0A : 8'h0B;
                    fault_at = node;
                    start_job(st, m[1:0], wr, wp);
                    wait_fault(300, fi);
                    check(fi[7:0] == fault_code_cfg, "engine fault code reaches FAULT_INFO");
                    check_fault_state(fault_code_cfg, 2'd0, 2'd2, node[7:0], k);
                    check(score_fault == (84'd1 << node), "score_fault bit of the faulting node");
                    fault_at = -1;
                    soft_reset; exp_done = 84'd0;
                    rn_nf = rn_nf + 1;
                end else if (act < 75) begin
                    // a dependency that is not done (a node of another chain)
                    soft_reset; exp_done = 84'd0;
                    build_chain(st);
                    rnd_next(k, exp_n);
                    node = exp_seq[k];
                    other = (m_first(m) + m_count(m)) % 84;
                    dmod = tb_desc[node];
                    dmod[85:78] = other[7:0];
                    dmod[7:0] = crc8_120(dmod[127:8]);
                    host_write_desc(node[6:0], dmod);
                    start_job(st, m[1:0], wr, wp);
                    wait_fault(300, fi);
                    check_fault_state(8'h05, 2'd2, 2'd1, node[7:0], k);
                    host_write_desc(node[6:0], tb_desc[node]);
                    soft_reset; exp_done = 84'd0;
                    rn_dep = rn_dep + 1;
                end else if (act < 85) begin
                    // a corrupted descriptor (checksum no longer matches)
                    soft_reset; exp_done = 84'd0;
                    build_chain(st);
                    rnd_next(k, exp_n);
                    node = exp_seq[k];
                    dmod = tb_desc[node];
                    dmod[100] = ~dmod[100];
                    host_write_desc(node[6:0], dmod);
                    start_job(st, m[1:0], wr, wp);
                    wait_fault(300, fi);
                    check_fault_state(8'h03, 2'd2, 2'd0, node[7:0], k);
                    host_write_desc(node[6:0], tb_desc[node]);
                    soft_reset; exp_done = 84'd0;
                    rn_crc = rn_crc + 1;
                end else begin
                    // START_NODE outside the program
                    rnd_next(cyc, 172);
                    run_bad_start(8'd84 + cyc[7:0], m[1:0]);
                    soft_reset; exp_done = 84'd0;
                    rn_bad = rn_bad + 1;
                end
            end
            soft_reset; exp_done = 84'd0;
            $display("TB_P10_JOB: random phase (%0s table): %0d jobs, %0d mid-job resets, %0d engine faults, %0d dependency faults, %0d checksum faults, %0d bad START_NODE",
                     real_phase ? "real" : "synthetic", rn_job, rn_rst, rn_nf, rn_dep, rn_crc, rn_bad);
        end
    endtask
`endif

    // ---------------------------------------------------------------- test
    reg [2047:0] vec_path;
    reg [1023:0] vecdir;
    reg real_ok;
    integer real_checks_before;

    initial begin
        psel = 0; penable = 0; pwrite = 0; paddr = 0; pwdata = 0;
        node_done = 0; node_fault = 0; ext_fault_code = 0; wload_done = 0; output_retired = 0;
        exp_done = 84'd0; busy_q = 84'd0; real_loaded = 1'b0;
        for (i = 0; i < 84; i = i + 1) exp_perf[i] = 32'd0;
        build_synthetic;

        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (5) @(posedge clk);

        // ---------------- registers
        apb_read(12'h010, rd); check(rd == 32'd0, "JOB_DESC reset value 0");
        apb_read(12'h090, rd); check(rd == 32'd0, "WROW_BASE reset value 0");
        apb_read(12'h094, rd); check(rd == 32'd0, "WPARAM_BASE reset value 0");
        apb_write(12'h004, 32'h0000_0005);                    // ENABLE + IRQ_EN
        host_load_tables;
        apb_read(12'h088, rd);
        check(rd[17:10] == 8'd168 && rd[9] == 1'b0, "168 table entries loaded through the host window");
        check(desc_written == {84{1'b1}} && param_written == {84{1'b1}} && param_all_valid,
              "both tables complete");

        // ---------------- phase A: synthetic program, four entry points
        real_phase = 1'b0;
        run_four_models(1);            // scribble over the registers while each job runs
        check(exp_done == {84{1'b1}}, "all 84 done bits set after the four jobs");
`ifndef EITS_TB_NO_WP6
        check_perf_all;                // the 84 x 32 bit per-node cycle store after the four jobs
`endif

        // repeat one model: stale done bits of the other models survive
        run_model_job(1, 0);
        run_model_job(0, 0);
        // held engine: probe the scoreboard while a node executes
        run_hold_probe(1, 47);         // first node of the helmet chain
        run_hold_probe(1, 50);         // a middle node
        run_hold_probe(1, 59);         // the last node
        run_hold_probe(3, 75);         // OCR chain
        run_hold_probe(0, 11);         // coarse node with two inputs (dep 7, 10)

        // rejected START_NODE values (the first one with PROG_COUNT = 84)
        run_bad_start(8'd84, 2'd0);
        soft_reset;
        apb_read(12'h05C, rd); check(rd == 32'd0, "SOFT_RESET clears SCOREBOARD0");
        apb_read(12'h060, rd); check(rd == 32'd0, "SOFT_RESET clears SCOREBOARD1");
        apb_read(12'h064, rd); check(rd == 32'd0, "SOFT_RESET clears SCOREBOARD2");
        exp_done = 84'd0;
        run_bad_start(8'd200, 2'd1);
        soft_reset;
        run_bad_start(8'd255, 2'd3);
        soft_reset;
        // PROG_COUNT below the model start
        apb_write(12'h054, 32'd60);
        run_bad_start(8'd60, 2'd2);
        soft_reset;
        run_bad_start(8'd72, 2'd3);
        soft_reset;
        apb_write(12'h054, 32'd84);

        // after the faults and resets, all four models run again from scratch:
        // a model job starts with an empty scoreboard and builds only its chain
        exp_done = 84'd0;
        run_four_models(0);
        check(exp_done == {84{1'b1}}, "all 84 done bits set again");

        // a first model job after reset leaves the other chains empty
        soft_reset;
        exp_done = 84'd0;
        run_model_job(2, 0);
        check(exp_done[71:60] == 12'hFFF && exp_done[83:72] == 12'd0 && exp_done[59:0] == 60'd0,
              "plate job alone sets exactly nodes 60..71");
        run_model_job(3, 0);
        check(exp_done[83:60] == 24'hFFFFFF && exp_done[59:0] == 60'd0,
              "plate then OCR: nodes 60..83");

        // a job submitted while ENABLE=0 is dropped silently
        wl_before = wl_count;
        js_before = job_start_cnt;
        apb_read(12'h068, rd2);
        apb_write(12'h004, 32'h0000_0000);
        apb_write(12'h010, {16'h0F0F, 6'd0, 2'd1, 8'd47});
        apb_write(12'h014, 32'h0000_3001);
        repeat (400) @(posedge clk);
        check(job_start_cnt == js_before, "ENABLE=0: no job_start pulse for a dropped submit");
        apb_read(12'h068, rd);
        check(rd[23:16] == rd2[23:16] && rd[15:9] == rd2[15:9],
              "ENABLE=0: a dropped submit leaves OWNER_STATUS owner_tag and epoch");
        apb_read(12'h068, rd); check(rd[7] == 1'b0 && busy == 1'b0, "ENABLE=0: submit dropped, engine idle");
        check(wl_count == wl_before, "ENABLE=0: no weight reload for a dropped submit");
        apb_write(12'h004, 32'h0000_0005);

`ifndef EITS_TB_LEGACY_RTL
        // ---------------- phase A2: randomized scenarios on the synthetic program
        run_random_phase(60);
`ifndef EITS_TB_NO_WP6
        check_perf_all;                // jobs aborted by SOFT_RESET / faults leave exactly what was reported
`endif
`endif

        // ---------------- phase B: the real 84-node bundle (optional)
        real_ok = 1'b0;
        if ($value$plusargs("VECDIR=%s", vecdir)) begin
            $sformat(vec_path, "%0s/p10_bundle.bin", vecdir);
            load_bundle(vec_path, real_ok);
            check(real_ok, "real bundle p10_bundle.bin readable (+VECDIR) and valid");
        end
        if (real_ok) begin
            real_checks_before = checks;
            soft_reset;
            host_load_tables;
            apb_read(12'h088, rd);
            check(rd[17:10] == 8'd168 && rd[9] == 1'b0, "real tables loaded through the host window");
            check(real_first[0] == 32'd0 && real_first[1] == 32'd47 &&
                  real_first[2] == 32'd60 && real_first[3] == 32'd72,
                  "real model table: entry nodes 0/47/60/72");
            check(real_wrow[1] == 32'd1018 && real_wrow[2] == 32'd1198 &&
                  real_wrow[3] == 32'd1347 && real_wparam[0] == 32'h5FA00 &&
                  real_wparam[1] == 32'h67140 && real_wparam[2] == 32'h694B0 &&
                  real_wparam[3] == 32'h6B3A0,
                  "real model table: WROW_BASE 0/1018/1198/1347, WPARAM_BASE 5FA00/67140/694B0/6B3A0");
            real_phase = 1'b1;
            exp_done = 84'd0;
            run_four_models(1);
            check(exp_done == {84{1'b1}}, "real bundle: all 84 done bits set after four jobs");
            run_hold_probe(1, 47);
            run_hold_probe(0, 13);
            run_hold_probe(3, 82);
`ifndef EITS_TB_LEGACY_RTL
            run_random_phase(30);                 // randomized scenarios on the real program
`ifndef EITS_TB_NO_WP6
            check_perf_all;
`endif
`endif
            $display("TB_P10_JOB: real bundle phase ran (%0d checks)", checks - real_checks_before);
        end else begin
            $display("TB_P10_JOB: real bundle phase SKIPPED (no +VECDIR)");
        end

        repeat (10) @(posedge clk);
`ifndef EITS_TB_LEGACY_RTL
        check(mon_viol == 0, "scoreboard invariants held in every clock of the run");
        $display("TB_P10_JOB: scoreboard monitor: %0d clocks, %0d violations", mon_clocks, mon_viol);
`endif
        if (errors == 0) begin
            $display("TB_P10_JOB: PASS checks=%0d errors=%0d real_bundle=%0s", checks, errors,
                     real_ok ? "ran" : "skipped");
            $finish;
        end else begin
            $display("TB_P10_JOB: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_JOB failed");
        end
    end

    initial begin
        #400_000_000;
        $display("TB_P10_JOB: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $fatal(1, "TB_P10_JOB timeout");
    end
endmodule
