// Independent P10 sequencer TB (DV-owned) — P8-02 scope.
// Checks the LOAD->LOADED->COMPUTE weight-reload gate, the output_retired
// commit gate, the wload layer/row request, and wload_error -> fault 0x09.
`timescale 1ns/1ps
module tb_p10_seq;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    integer checks = 0, errors = 0;
    task check(input cond, input [1023:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("TB_P10_SEQ: MISMATCH %0s", msg);
            end
        end
    endtask

    // APB / host
    reg psel = 0, penable = 0, pwrite = 0;
    reg [11:0] paddr = 0;
    reg [31:0] pwdata = 0;
    wire [31:0] prdata;
    wire pready, pslverr;
    reg host_valid = 0, host_is_param = 0;
    reg [6:0] host_index = 0;
    reg [127:0] host_wdata = 0;
    wire [83:0] desc_written, param_written;
    wire param_all_valid;
    // dispatch
    wire disp_valid;
    reg disp_ready = 1;
    wire [7:0] disp_node, disp_layer, disp_flags, disp_c, disp_param_idx;
    wire [3:0] disp_op, disp_profile;
    wire [9:0] disp_h, disp_w, disp_tile_count;
    wire [6:0] disp_k;
    wire [4:0] disp_g;
    wire disp_src_arena, disp_dst_arena, disp_src_b_arena;
    wire [31:0] disp_param_w0, disp_param_w1, disp_param_w2, disp_param_w3;
    reg node_done = 0, node_fault = 0;
    reg [7:0] ext_fault_code = 0;
    reg engine_progress = 0;
    // weight reload
    wire wload_req;
    wire [7:0] wload_layer, wload_param_idx;
    wire [9:0] wload_row_base, wload_rows;
    reg wload_done = 0, wload_error = 0;
    wire weight_valid;
    // commit / owner
    reg output_retired = 0;
    reg owner_grant = 1, quiescent = 1;
    wire owner_req, owner_active;
    reg dma_owner = 0, output_pending = 0;
    reg [31:0] dma_status = 0;
    reg dma_done = 0, dma_error = 0, cam_frame = 0, vid_shell = 0, spool_event = 0;
    wire irq, irq_done, irq_fault, irq_watchdog;
    wire [7:0] plic_irq;
    wire [14:0] fault_info;
    wire [7:0] cur_node;
    wire [83:0] score_done, score_busy, score_fault;
    wire [31:0] owner_status, prog_base, param_base;
    wire [7:0] prog_count, param_count;
    wire busy;

    eits_p10_sequencer #(.CLK_MHZ(100)) u_dut (
        .clk(clk), .rst_n(rst_n), .psel(psel), .penable(penable),
        .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata), .prdata(prdata),
        .pready(pready), .pslverr(pslverr), .host_valid(host_valid),
        .host_is_param(host_is_param), .host_index(host_index),
        .host_wdata(host_wdata), .desc_written(desc_written),
        .param_written(param_written), .param_all_valid(param_all_valid),
        .disp_valid(disp_valid), .disp_ready(disp_ready), .disp_node(disp_node),
        .disp_layer(disp_layer), .disp_op(disp_op), .disp_profile(disp_profile),
        .disp_flags(disp_flags), .disp_src_arena(disp_src_arena),
        .disp_dst_arena(disp_dst_arena), .disp_src_b_arena(disp_src_b_arena),
        .disp_c(disp_c), .disp_h(disp_h), .disp_w(disp_w), .disp_k(disp_k),
        .disp_g(disp_g), .disp_tile_count(disp_tile_count),
        .disp_param_idx(disp_param_idx), .disp_param_w0(disp_param_w0),
        .disp_param_w1(disp_param_w1), .disp_param_w2(disp_param_w2),
        .disp_param_w3(disp_param_w3), .node_done(node_done),
        .node_fault(node_fault), .ext_fault_code(ext_fault_code),
        .engine_progress(engine_progress), .wload_req(wload_req),
        .wload_layer(wload_layer), .wload_param_idx(wload_param_idx),
        .wload_row_base(wload_row_base), .wload_rows(wload_rows),
        .wload_done(wload_done), .wload_error(wload_error),
        .weight_valid(weight_valid), .output_retired(output_retired),
        .owner_grant(owner_grant), .quiescent(quiescent), .owner_req(owner_req),
        .owner_active(owner_active), .dma_owner(dma_owner),
        .output_pending(output_pending), .dma_status(dma_status),
        .dma_done(dma_done), .dma_error(dma_error), .cam_frame(cam_frame),
        .vid_shell(vid_shell), .spool_event(spool_event), .irq(irq),
        .irq_done(irq_done), .irq_fault(irq_fault), .irq_watchdog(irq_watchdog),
        .plic_irq(plic_irq), .fault_info(fault_info), .cur_node(cur_node),
        .score_done(score_done), .score_busy(score_busy),
        .score_fault(score_fault), .owner_status(owner_status),
        .prog_base(prog_base), .param_base(param_base), .prog_count(prog_count),
        .param_count(param_count), .busy(busy));

    function [7:0] crc8_ref(input [119:0] d);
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
            crc8_ref = c;
        end
    endfunction

    function [127:0] make_desc(input [7:0] node, layer, op, profile, flags,
                               dep_a, dep_b, param_idx, c, input [9:0] h, w,
                               input [5:0] kf, input [3:0] g, input [9:0] tile,
                               input [7:0] nxt);
        reg [127:0] d;
        begin
            d = {node, layer, op[3:0], profile[3:0], flags, 1'b0, 1'b0, dep_a,
                 dep_b, 1'b0, param_idx, 5'd0, c, h, w, kf, g, tile, nxt, 8'd0};
            d[7:0] = crc8_ref(d[127:8]);
            make_desc = d;
        end
    endfunction

    function [127:0] make_param(input [7:0] cin, input [3:0] sh, sw,
                                input [7:0] pt, pl, input [9:0] ih, iw,
                                input [3:0] kh, kw, input [9:0] wbase, wrows,
                                input [11:0] pbase, input [9:0] srows,
                                input [1:0] halo, input [9:0] scols);
        begin
            make_param = {{10'd0, scols, halo, srows}, {pbase, wrows, wbase},
                          {4'd0, kw, kh, iw, ih}, {pl, pt, sw, sh, cin}};
        end
    endfunction

    task apb_write(input [11:0] a, input [31:0] d);
        begin
            @(negedge clk); psel = 1; penable = 0; pwrite = 1; paddr = a; pwdata = d;
            @(negedge clk); penable = 1;
            @(negedge clk); psel = 0; penable = 0; pwrite = 0;
            @(negedge clk);
        end
    endtask

    task apb_read(input [11:0] a, output [31:0] d);
        begin
            @(negedge clk); psel = 1; penable = 0; pwrite = 0; paddr = a;
            @(negedge clk); penable = 1; #1 d = prdata;
            @(negedge clk); psel = 0; penable = 0;
            @(negedge clk);
        end
    endtask

    task load_desc(input [6:0] idx, input [127:0] d);
        begin
            @(negedge clk); host_valid = 1; host_is_param = 0;
            host_index = idx; host_wdata = d;
            @(negedge clk); host_valid = 0; @(negedge clk);
        end
    endtask

    task load_param(input [6:0] idx, input [127:0] d);
        begin
            @(negedge clk); host_valid = 1; host_is_param = 1;
            host_index = idx; host_wdata = d;
            @(negedge clk); host_valid = 0; @(negedge clk);
        end
    endtask

    reg [31:0] rd;
    reg [127:0] d0, p0, p1;
    integer i, n, wload_count = 0;
    reg [7:0] seen_layer = 0;
    reg [9:0] seen_rows = 0, seen_base = 0;
    reg [7:0] seen_param = 0;
    integer dispatch_count = 0;

    // weight bank model: acknowledge after one cycle unless error is injected
    always @(posedge clk) begin
        wload_done <= 0;
        if (wload_req) begin
            wload_count = wload_count + 1;
            seen_layer = wload_layer; seen_rows = wload_rows;
            seen_base = wload_row_base; seen_param = wload_param_idx;
            @(posedge clk);
            wload_done <= 1;
            @(posedge clk);
            wload_done <= 0;
        end
    end

    // dispatch responder: only when the sequencer has released the gate
    always @(posedge clk) begin
        node_done <= 0;
        if (disp_valid && weight_valid && disp_layer == seen_layer) begin
            dispatch_count = dispatch_count + 1;
            @(posedge clk);
            node_done <= 1;
            @(posedge clk);
            node_done <= 0;
        end
    end

    initial begin
        d0 = make_desc(8'd1, 8'd5, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd0,
                       8'd24, 10'd12, 10'd20, 6'd0, 4'd2, 10'd1, 8'hFF);
        p0 = make_param(8'd24, 4'd1, 4'd1, 8'd0, 8'd0, 10'd12, 10'd20,
                        4'd3, 4'd3, 10'd7, 10'd16, 12'd0, 10'd12, 2'd0, 10'd20);
        p1 = make_param(8'd24, 4'd1, 4'd1, 8'd0, 8'd0, 10'd12, 10'd20,
                        4'd3, 4'd3, 10'd7, 10'd16, 12'd0, 10'd12, 2'd0, 10'd20);
        repeat (4) @(posedge clk); rst_n = 1; repeat (4) @(posedge clk);
        load_desc(7'd0, d0);
        load_param(7'd0, p0);
        apb_write(12'h004, 32'h0000_0003);   // ENABLE + IRQ_EN
        apb_write(12'h014, 32'h0000_0001);   // job 1

        // weight reload must be requested before any dispatch
        n = 0;
        while (wload_count == 0 && n < 200) begin @(posedge clk); n = n + 1; end
        check(n < 200, "weight reload requested");
        check(seen_layer == 8'd5, "wload layer = descriptor layer");
        check(seen_base == 10'd7 && seen_rows == 10'd16, "wload row base/rows from param");
        check(seen_param == 8'd0, "wload param idx");
        check(dispatch_count == 0, "no dispatch before LOADED");

        // after wload_done the sequencer dispatches
        n = 0; while (dispatch_count == 0 && n < 400) begin @(posedge clk); n = n + 1; end
        check(n < 400, "dispatch after weight reload");
        check(disp_layer == 8'd5 && disp_node == 8'd1, "dispatch descriptor fields");
        check(disp_param_w2[9:0] == 10'd7 && disp_param_w2[19:10] == 10'd16,
              "dispatch param w2 row fields");

        // output_retired gates JOB_DONE
        repeat (20) @(posedge clk);
        apb_read(12'h018, rd);
        check(rd == 32'd0, "JOB_DONE_ID held while output_retired=0");
        check(irq_done == 1'b0, "done IRQ held while output_retired=0");
        output_retired = 1;
        n = 0; while (rd != 32'd1 && n < 400) begin
            repeat (8) @(posedge clk); apb_read(12'h018, rd); n = n + 1;
        end
        check(rd == 32'd1, "JOB_DONE_ID=1 after output_retired");
        check(score_done[0] == 1'b1, "scoreboard done bit 0");
        check(irq_done == 1'b1, "done IRQ after output_retired");

        // second job: layer change -> reload; inject wload_error -> fault 0x09
        d0 = make_desc(8'd0, 8'd6, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd0,
                       8'd24, 10'd12, 10'd20, 6'd0, 4'd2, 10'd1, 8'hFF);
        load_desc(7'd0, d0);
        load_param(7'd0, p1);
        wload_error = 1;
        apb_write(12'h014, 32'h0000_0002);
        n = 0; rd = 0;
        while (rd[7:0] != 8'h09 && n < 2000) begin
            repeat (8) @(posedge clk); apb_read(12'h01C, rd); n = n + 1;
        end
        check(rd[7:0] == 8'h09, "wload_error -> fault 0x09");
        wload_error = 0;

        repeat (5) @(posedge clk);
        if (errors == 0) $display("TB_P10_SEQ: PASS checks=%0d errors=0", checks);
        else $display("TB_P10_SEQ: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #2000000; $display("TB_P10_SEQ: FAIL watchdog"); $fatal(1); end
endmodule
