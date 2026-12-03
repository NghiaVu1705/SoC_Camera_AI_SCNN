// Independent P10 ABI testbench (DV-owned) — P8-01 scope.
// Covers the frozen P0 ABI: descriptor 128 bit, K stored as K-1, CRC-8 over
// bits 127:8, 84x16 B parameter table, PROG_BASE/PARAM_BASE/COUNT, dispatch
// field decode, FAULT_INFO encoding, scoreboard, PLIC sources 4..11, W1C/mask.
// The CRC golden is an independent bit-serial model, not RTL output.
`timescale 1ns/1ps
module tb_p10_abi;
    reg clk = 0, rst_n = 0;
    integer checks = 0, errors = 0;
    always #5 clk = ~clk;

    // ---- DUT signals
    reg psel, penable, pwrite;
    reg [11:0] paddr;
    reg [31:0] pwdata;
    wire [31:0] prdata;
    wire pready, pslverr;
    wire desc_req, param_req, desc_ready_w, param_ready_w;
    wire [6:0] desc_idx, param_idx;
    wire desc_valid, param_valid;
    wire [127:0] desc_data, param_data;
    wire [83:0] desc_written, param_written;
    wire param_all_valid;
    wire disp_valid;
    reg disp_ready = 1;
    wire [7:0] disp_node, disp_layer, disp_flags, disp_c, disp_param_idx;
    wire [3:0] disp_op, disp_profile;
    wire [9:0] disp_h, disp_w, disp_tile_count;
    wire [6:0] disp_k;
    wire [4:0] disp_g;
    wire disp_src_arena, disp_dst_arena, disp_src_b_arena;
    wire [31:0] disp_param_w0, disp_param_w1, disp_param_w2, disp_param_w3;
    reg owner_grant = 0, quiescent = 1, weight_valid = 1, dma_owner = 0;
    reg output_pending = 0;
    reg dma_done = 0, dma_error = 0, cam_frame = 0, vid_shell = 0, spool_event = 0;
    reg engine_progress = 0, commit_ready = 1;
    reg node_done = 0, node_fault = 0;
    reg [7:0] ext_fault_code = 0;
    wire irq, irq_done, irq_fault, irq_watchdog;
    wire [7:0] plic_irq;
    wire [14:0] fault_info;
    wire [7:0] cur_node;
    wire [83:0] score_done, score_busy, score_fault;
    wire [31:0] owner_status, prog_base, param_base;
    wire [7:0] prog_count, param_count;
    wire owner_req, owner_active;
    reg host_valid = 0, host_is_param = 0;
    reg [6:0] host_index = 0;
    reg [127:0] host_wdata = 0;

    // CRC engine instance for the direct CRC vectors
    reg crc_start = 0;
    reg [119:0] crc_data = 0;
    wire crc_busy, crc_done;
    wire [7:0] crc_value;

    eits_p10_crc8_120 u_crc (
        .clk(clk), .rst_n(rst_n), .start(crc_start), .data(crc_data),
        .busy(crc_busy), .done(crc_done), .crc(crc_value));

    eits_p10_prog_store u_store (
        .clk(clk), .rst_n(rst_n), .host_valid(host_valid),
        .host_is_param(host_is_param), .host_index(host_index),
        .host_wdata(host_wdata), .desc_written(desc_written),
        .param_written(param_written), .param_all_valid(param_all_valid),
        .desc_req(desc_req), .desc_ready(desc_ready_w), .desc_idx(desc_idx),
        .desc_valid(desc_valid), .desc_data(desc_data), .param_req(param_req),
        .param_ready(param_ready_w), .param_idx(param_idx),
        .param_valid(param_valid), .param_data(param_data));

    eits_p10_csr #(.CLK_MHZ(100)) u_csr (
        .clk(clk), .rst_n(rst_n), .psel(psel), .penable(penable),
        .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata), .prdata(prdata),
        .pready(pready), .pslverr(pslverr),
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
        .disp_param_w3(disp_param_w3), .node_done(node_done),
        .node_fault(node_fault), .ext_fault_code(ext_fault_code),
        .engine_progress(engine_progress), .commit_ready(commit_ready),
        .owner_grant(owner_grant), .quiescent(quiescent), .owner_req(owner_req),
        .owner_active(owner_active), .weight_valid(weight_valid),
        .dma_owner(dma_owner), .output_pending(output_pending),
        .dma_status(32'h0000_0003), .dma_done(dma_done), .dma_error(dma_error),
        .cam_frame(cam_frame), .vid_shell(vid_shell), .spool_event(spool_event),
        .irq(irq), .irq_done(irq_done), .irq_fault(irq_fault),
        .irq_watchdog(irq_watchdog), .plic_irq(plic_irq),
        .fault_info(fault_info), .cur_node(cur_node), .score_done(score_done),
        .score_busy(score_busy), .score_fault(score_fault),
        .owner_status(owner_status), .prog_base(prog_base),
        .param_base(param_base), .prog_count(prog_count),
        .param_count(param_count));

    // ------------------------------------------------------------------
    // CR-P0-01 APB host-load window: a second CSR + prog_store instance so the
    // real firmware path is exercised without disturbing the ABI job DUT.
    // ------------------------------------------------------------------
    reg h_psel = 0, h_penable = 0, h_pwrite = 0;
    reg [11:0] h_paddr = 0;
    reg [31:0] h_pwdata = 0;
    wire [31:0] h_prdata;
    wire h_pready, h_pslverr;
    wire h_desc_req, h_param_req;
    wire [6:0] h_desc_idx, h_param_idx;
    reg h_tb_desc_req = 0, h_tb_param_req = 0;
    reg [6:0] h_tb_desc_idx = 0, h_tb_param_idx = 0;
    wire h_desc_req_m = h_tb_desc_req | h_desc_req;
    wire h_param_req_m = h_tb_param_req | h_param_req;
    wire [6:0] h_desc_idx_m = h_tb_desc_req ? h_tb_desc_idx : h_desc_idx;
    wire [6:0] h_param_idx_m = h_tb_param_req ? h_tb_param_idx : h_param_idx;
    wire h_desc_ready, h_param_ready, h_desc_valid, h_param_valid;
    wire [127:0] h_desc_data, h_param_data;
    wire [83:0] h_desc_written, h_param_written;
    wire h_param_all_valid;
    wire h_host_valid, h_host_is_param;
    wire [6:0] h_host_index;
    wire [127:0] h_host_wdata;
    wire h_disp_valid;
    wire [7:0] h_disp_node, h_disp_layer, h_disp_flags, h_disp_c, h_disp_param;
    wire [3:0] h_disp_op, h_disp_prof;
    wire [9:0] h_disp_h, h_disp_w, h_disp_tile;
    wire [6:0] h_disp_k;
    wire [4:0] h_disp_g;
    wire h_disp_sa, h_disp_da, h_disp_sb;
    wire [31:0] h_disp_w0, h_disp_w1, h_disp_w2, h_disp_w3;
    wire h_irq, h_irq_d, h_irq_f, h_irq_w;
    wire [7:0] h_plic;
    wire [14:0] h_fault_info;
    wire [7:0] h_cur_node;
    wire [83:0] h_score_done, h_score_busy, h_score_fault;
    wire [31:0] h_owner, h_prog_base, h_param_base;
    wire [7:0] h_prog_count, h_param_count;
    wire h_busy;

    eits_p10_prog_store u_store_h (
        .clk(clk), .rst_n(rst_n), .host_valid(h_host_valid),
        .host_is_param(h_host_is_param), .host_index(h_host_index),
        .host_wdata(h_host_wdata), .desc_written(h_desc_written),
        .param_written(h_param_written), .param_all_valid(h_param_all_valid),
        .desc_req(h_desc_req_m), .desc_ready(h_desc_ready), .desc_idx(h_desc_idx_m),
        .desc_valid(h_desc_valid), .desc_data(h_desc_data),
        .param_req(h_param_req_m), .param_ready(h_param_ready),
        .param_idx(h_param_idx_m), .param_valid(h_param_valid),
        .param_data(h_param_data));

    eits_p10_csr #(.CLK_MHZ(100)) u_csr_h (
        .clk(clk), .rst_n(rst_n), .psel(h_psel), .penable(h_penable),
        .pwrite(h_pwrite), .paddr(h_paddr), .pwdata(h_pwdata), .prdata(h_prdata),
        .pready(h_pready), .pslverr(h_pslverr), .desc_req(h_desc_req),
        .desc_ready(h_desc_ready), .desc_idx(h_desc_idx), .desc_valid(h_desc_valid),
        .desc_data(h_desc_data), .desc_written(h_desc_written),
        .param_req(h_param_req), .param_ready(h_param_ready),
        .param_idx(h_param_idx), .param_valid(h_param_valid),
        .param_data(h_param_data), .param_written(h_param_written),
        .param_all_valid(h_param_all_valid), .disp_valid(h_disp_valid),
        .disp_ready(1'b1), .disp_node(h_disp_node), .disp_layer(h_disp_layer),
        .disp_op(h_disp_op), .disp_profile(h_disp_prof),
        .disp_flags(h_disp_flags), .disp_src_arena(h_disp_sa),
        .disp_dst_arena(h_disp_da), .disp_src_b_arena(h_disp_sb),
        .disp_c(h_disp_c), .disp_h(h_disp_h), .disp_w(h_disp_w),
        .disp_k(h_disp_k), .disp_g(h_disp_g), .disp_tile_count(h_disp_tile),
        .disp_param_idx(h_disp_param), .disp_param_w0(h_disp_w0),
        .disp_param_w1(h_disp_w1), .disp_param_w2(h_disp_w2),
        .disp_param_w3(h_disp_w3), .node_done(1'b0), .node_fault(1'b0),
        .ext_fault_code(8'd0), .engine_progress(1'b0), .commit_ready(1'b1),
        .owner_grant(1'b1), .quiescent(1'b1), .weight_valid(1'b1),
        .dma_owner(1'b0), .output_pending(1'b0), .dma_status(32'd0),
        .dma_done(1'b0), .dma_error(1'b0), .cam_frame(1'b0), .vid_shell(1'b0),
        .spool_event(1'b0), .irq(h_irq), .irq_done(h_irq_d),
        .irq_fault(h_irq_f), .irq_watchdog(h_irq_w), .plic_irq(h_plic),
        .fault_info(h_fault_info), .cur_node(h_cur_node),
        .score_done(h_score_done), .score_busy(h_score_busy),
        .score_fault(h_score_fault), .owner_status(h_owner),
        .prog_base(h_prog_base), .param_base(h_param_base),
        .prog_count(h_prog_count), .param_count(h_param_count), .busy(h_busy),
        .host_valid(h_host_valid), .host_is_param(h_host_is_param),
        .host_index(h_host_index), .host_wdata(h_host_wdata));

    task check(input cond, input [1023:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("TB_P10_ABI: MISMATCH %0s", msg);
            end
        end
    endtask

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

    function [127:0] make_desc(
        input [7:0] node, input [7:0] layer, input [3:0] op,
        input [3:0] profile, input [7:0] flags, input [7:0] dep_a,
        input [7:0] dep_b, input [7:0] param_idx, input [7:0] c,
        input [9:0] h, input [9:0] w, input [5:0] kf, input [3:0] g,
        input [9:0] tile, input [7:0] nxt);
        reg [127:0] d;
        begin
            d = {node, layer, op, profile, flags, 1'b0, 1'b0, dep_a, dep_b,
                 1'b0, param_idx, 5'd0, c, h, w, kf, g, tile, nxt, 8'd0};
            d[7:0] = crc8_ref(d[127:8]);
            make_desc = d;
        end
    endfunction

    function [127:0] make_param(
        input [7:0] cin, input [3:0] sh, sw, input [7:0] pt, pl,
        input [9:0] ih, iw, input [3:0] kh, kw,
        input [9:0] wbase, wrows, input [11:0] pbase,
        input [9:0] srows, input [1:0] halo, input [9:0] scols);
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

    task soft_reset;
        begin
            apb_write(12'h004, 32'h0000_0007);
            repeat (3) @(posedge clk);
            node_done = 0; node_fault = 0;
        end
    endtask

    // capture dispatch fields, then finish the node
    reg [7:0] cap_node, cap_layer, cap_flags, cap_c, cap_param;
    reg [3:0] cap_op, cap_profile;
    reg [9:0] cap_h, cap_w, cap_tile;
    reg [6:0] cap_k;
    reg [4:0] cap_g;
    reg cap_sa, cap_da, cap_sb;
    reg [31:0] cap_w0, cap_w1, cap_w2, cap_w3;
    integer dispatch_count = 0;
    reg auto_dispatch = 1;
    always @(posedge clk) begin
        if (disp_valid && disp_ready && auto_dispatch) begin
            cap_node <= disp_node; cap_layer <= disp_layer; cap_op <= disp_op;
            cap_profile <= disp_profile; cap_flags <= disp_flags;
            cap_sa <= disp_src_arena; cap_da <= disp_dst_arena;
            cap_sb <= disp_src_b_arena; cap_c <= disp_c; cap_h <= disp_h;
            cap_w <= disp_w; cap_k <= disp_k; cap_g <= disp_g;
            cap_tile <= disp_tile_count; cap_param <= disp_param_idx;
            cap_w0 <= disp_param_w0; cap_w1 <= disp_param_w1;
            cap_w2 <= disp_param_w2; cap_w3 <= disp_param_w3;
            dispatch_count <= dispatch_count + 1;
            node_done <= 1'b1;
        end else if (node_done) node_done <= 1'b0;
    end

    task submit_and_wait(input [31:0] job);
        integer n;
        reg [31:0] rd;
        begin
            apb_write(12'h014, job);
            n = 0; rd = 0;
            while (rd != job && n < 4000) begin
                repeat (8) @(posedge clk);
                apb_read(12'h018, rd);
                n = n + 1;
            end
            check(n < 4000, "job completed without timeout");
        end
    endtask

    task hapb_write(input [11:0] a, input [31:0] d);
        begin
            @(negedge clk); h_psel = 1; h_penable = 0; h_pwrite = 1;
            h_paddr = a; h_pwdata = d;
            @(negedge clk); h_penable = 1;
            @(negedge clk); h_psel = 0; h_penable = 0; h_pwrite = 0;
            @(negedge clk);
        end
    endtask
    task hapb_read(input [11:0] a, output [31:0] d);
        begin
            @(negedge clk); h_psel = 1; h_penable = 0; h_pwrite = 0; h_paddr = a;
            @(negedge clk); h_penable = 1; #1 d = h_prdata;
            @(negedge clk); h_psel = 0; h_penable = 0;
            @(negedge clk);
        end
    endtask
    task host_cfg(input [6:0] idx, input is_param, input auto_inc);
        begin
            hapb_write(12'h080, {23'd0, auto_inc, is_param, idx});
        end
    endtask
    task host_data(input [127:0] d);
        begin
            hapb_write(12'h084, d[31:0]);
            hapb_write(12'h084, d[63:32]);
            hapb_write(12'h084, d[95:64]);
            hapb_write(12'h084, d[127:96]);
        end
    endtask

    reg [31:0] rd;
    reg [127:0] d0, p0, hd, hp;
    integer i, n;
    reg [7:0] crc_exp;

    initial begin
        psel = 0; penable = 0; pwrite = 0; paddr = 0; pwdata = 0;
        repeat (4) @(posedge clk); rst_n = 1; repeat (4) @(posedge clk);

        // ================= CR-P0-01 APB host-load window =================
        // 84 descriptors + 84 parameters through HOST_IDX/HOST_DATA, readback
        // through the store read port, CRC, auto-inc, index error, flush.
        host_cfg(7'd0, 1'b0, 1'b1);
        for (i = 0; i < 84; i = i + 1) begin
            hd = make_desc(i[7:0], i[7:0], 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                           i[7:0], 8'd12, 10'd8, 10'd16, 6'd0, 4'd1, 10'd1, 8'hFF);
            host_data(hd);
        end
        host_cfg(7'd0, 1'b1, 1'b1);
        for (i = 0; i < 84; i = i + 1) begin
            hp = make_param(8'd12, 4'd1, 4'd1, 8'd0, 8'd0, 10'd8, 10'd16,
                            4'd3, 4'd3, i[9:0], 10'd4, 12'd0, 10'd8, 2'd0, 10'd16);
            host_data(hp);
        end
        hapb_read(12'h088, rd);
        check(rd[17:10] == 8'd168, "HOST_STAT written_count 168");
        check(rd[8] == 1'b0 && rd[9] == 1'b0, "HOST_STAT idle no error");
        check(rd[6:0] == 7'd0 && rd[7] == 1'b1, "HOST_STAT index wrap to 0/param");
        check(h_param_all_valid == 1'b1, "host load param_all_valid");

        for (i = 0; i < 84; i = i + 1) begin
            @(negedge clk); h_tb_desc_req = 1; h_tb_desc_idx = i[6:0];
            @(posedge clk); @(negedge clk); h_tb_desc_req = 0;
            check(h_desc_valid === 1'b1, "host desc read valid");
            hd = make_desc(i[7:0], i[7:0], 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF,
                           i[7:0], 8'd12, 10'd8, 10'd16, 6'd0, 4'd1, 10'd1, 8'hFF);
            check(h_desc_data === hd, "host desc readback");
            check(crc8_ref(h_desc_data[127:8]) == h_desc_data[7:0], "host desc CRC");
            @(negedge clk); h_tb_param_req = 1; h_tb_param_idx = i[6:0];
            @(posedge clk); @(negedge clk); h_tb_param_req = 0;
            check(h_param_valid === 1'b1, "host param read valid");
            hp = make_param(8'd12, 4'd1, 4'd1, 8'd0, 8'd0, 10'd8, 10'd16,
                            4'd3, 4'd3, i[9:0], 10'd4, 12'd0, 10'd8, 2'd0, 10'd16);
            check(h_param_data === hp, "host param readback");
        end

        host_cfg(7'd84, 1'b0, 1'b0);
        host_data(128'h0);
        hapb_read(12'h088, rd);
        check(rd[9] == 1'b1, "HOST_STAT error for index 84");
        hapb_write(12'h08C, 32'h0000_0001);
        hapb_read(12'h088, rd);
        check(rd[9] == 1'b0, "HOST_CTRL flush clears error");

        host_cfg(7'd5, 1'b0, 1'b0);
        hapb_write(12'h084, 32'h1111_1111);
        hapb_write(12'h084, 32'h2222_2222);
        hapb_write(12'h08C, 32'h0000_0001);
        hd = make_desc(8'd5, 8'd5, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd5,
                       8'd12, 10'd8, 10'd16, 6'd0, 4'd1, 10'd1, 8'hFF);
        host_data(hd);
        @(negedge clk); h_tb_desc_req = 1; h_tb_desc_idx = 7'd5;
        @(posedge clk); @(negedge clk); h_tb_desc_req = 0;
        check(h_desc_data === hd, "host flush drops partial word");

        hapb_write(12'h08C, 32'h0000_0002);   // irq_en stored-only per CR-P0-01
        hapb_write(12'h08C, 32'h0000_0004);
        hapb_read(12'h088, rd);
        check(rd[6:0] == 7'd0 && rd[8] == 1'b0 && rd[9] == 1'b0,
              "HOST_CTRL soft reset index/state");
        owner_grant = 0;

        // ---- 1. reset values
        apb_read(12'h000, rd); check(rd == 32'h4549_5453, "ID reset");
        apb_read(12'h024, rd); check(rd == 32'h0001_1000, "VERSION reset");
        apb_read(12'h028, rd); check(rd[2:1] == 2'b11, "CAPS dma+full");
        apb_read(12'h02C, rd); check(rd[15:0] == 16'd100, "CLK_MHZ=100");
        apb_read(12'h054, rd); check(rd[7:0] == 8'd84, "PROG_COUNT reset 84");
        apb_read(12'h07C, rd); check(rd[7:0] == 8'd84, "PARAM_COUNT reset 84");
        apb_read(12'h06C, rd); check(rd == 32'd4096, "WATCHDOG reset 4096");
        apb_read(12'h074, rd); check(rd[7:0] == 8'hFF, "IRQ_MASK reset 0xFF");
        apb_read(12'h050, rd); check(rd == 32'd0, "PROG_BASE reset");
        apb_read(12'h078, rd); check(rd == 32'd0, "PARAM_BASE reset");
        apb_read(12'h008, rd); check(rd[0] == 1'b0 && rd[1] == 1'b1, "STATUS reset idle/quiescent");
        apb_read(12'h01C, rd); check(rd == 32'd0, "FAULT_INFO reset");
        apb_read(12'h058, rd); check(rd == 32'd0, "CUR_NODE reset");

        // ---- 2. count clamps
        apb_write(12'h054, 32'd0);   apb_read(12'h054, rd); check(rd[7:0] == 8'd1, "PROG_COUNT 0->1");
        apb_write(12'h054, 32'd255); apb_read(12'h054, rd); check(rd[7:0] == 8'd84, "PROG_COUNT 255->84");
        apb_write(12'h07C, 32'd0);   apb_read(12'h07C, rd); check(rd[7:0] == 8'd1, "PARAM_COUNT 0->1");
        apb_write(12'h07C, 32'd255); apb_read(12'h07C, rd); check(rd[7:0] == 8'd84, "PARAM_COUNT 255->84");
        apb_write(12'h050, 32'h1234_5678); apb_read(12'h050, rd);
        check(rd == 32'h1234_5678, "PROG_BASE readback");
        apb_write(12'h078, 32'h9ABC_DEF0); apb_read(12'h078, rd);
        check(rd == 32'h9ABC_DEF0, "PARAM_BASE readback");
        apb_write(12'h050, 32'h1000_0000); apb_write(12'h078, 32'h1020_0000);

        // ---- 3. CRC engine against independent model (4 vectors)
        for (i = 0; i < 4; i = i + 1) begin
            case (i)
                0: crc_data = 120'd0;
                1: crc_data = {120{1'b1}};
                2: crc_data = 120'h8000_0000_0000_0000_0000_0000_0000;
                default: crc_data = 120'h0123_4567_89AB_CDEF_0011_2233_4455;
            endcase
            crc_exp = crc8_ref(crc_data);
            @(negedge clk); crc_start = 1;
            @(negedge clk); crc_start = 0;
            n = 0; while (!crc_done && n < 200) begin @(posedge clk); n = n + 1; end
            check(n < 200, "CRC finishes <=200 cycles");
            check(crc_value == crc_exp, "CRC matches independent model");
            @(posedge clk);
        end

        // ---- 4. parameter table: 83 of 84 is not all-valid
        p0 = make_param(8'd24, 4'd1, 4'd1, 8'd0, 8'd0, 10'd12, 10'd20,
                        4'd3, 4'd3, 10'd0, 10'd16, 12'd0, 10'd12, 2'd0, 10'd20);
        for (i = 0; i < 83; i = i + 1) load_param(i[6:0], p0);
        @(posedge clk);
        check(param_written[82:0] == {83{1'b1}}, "83 params written");
        check(param_written[83] == 1'b0, "84th param not written");
        check(param_all_valid == 1'b0, "param_all_valid=0 with 83");
        load_param(7'd83, p0);
        @(posedge clk);
        check(param_all_valid == 1'b1, "param_all_valid=1 with 84");
        check(owner_status[4] == 1'b1, "OWNER_STATUS.PARAM_VALID");

        // ---- 5. K-1 expansion and descriptor decode, four K values
        owner_grant = 1;
        for (i = 0; i < 4; i = i + 1) begin
            case (i)
                0: d0 = make_desc(8'd5, 8'd2, 4'd1, 4'd3, 8'hA5, 8'hFF, 8'hFF, 8'd7,
                                  8'd24, 10'd12, 10'd20, 6'd0, 4'd2, 10'd3, 8'hFF);
                1: d0 = make_desc(8'd5, 8'd2, 4'd1, 4'd3, 8'hA5, 8'hFF, 8'hFF, 8'd7,
                                  8'd24, 10'd12, 10'd20, 6'd1, 4'd2, 10'd3, 8'hFF);
                2: d0 = make_desc(8'd5, 8'd2, 4'd1, 4'd3, 8'hA5, 8'hFF, 8'hFF, 8'd7,
                                  8'd24, 10'd12, 10'd20, 6'd31, 4'd2, 10'd3, 8'hFF);
                default: d0 = make_desc(8'd5, 8'd2, 4'd1, 4'd3, 8'hA5, 8'hFF, 8'hFF, 8'd7,
                                        8'd24, 10'd12, 10'd20, 6'd63, 4'd2, 10'd3, 8'hFF);
            endcase
            load_desc(7'd0, d0);
            apb_write(12'h004, 32'h0000_0003); // ENABLE + IRQ_EN
            submit_and_wait(i + 32'h100);
            check(dispatch_count == i + 1, "one dispatch per one-node job");
            check(cap_node == 8'd5 && cap_layer == 8'd2 && cap_op == 4'd1 &&
                  cap_profile == 4'd3 && cap_flags == 8'hA5,
                  "descriptor node/layer/op/profile/flags");
            check(cap_sa == 1'b0 && cap_da == 1'b0 && cap_sb == 1'b0,
                  "descriptor arena bits");
            check(cap_c == 8'd24 && cap_h == 10'd12 && cap_w == 10'd20 &&
                  cap_g == 5'd2 && cap_tile == 10'd3, "descriptor C/H/W/G/tile");
            check(cap_k == (i == 0 ? 7'd1 : i == 1 ? 7'd2 : i == 2 ? 7'd32 : 7'd64),
                  "K-1 expands to 1/2/32/64");
            check(cap_param == 8'd7, "descriptor param_idx");
            check(cap_w0 == p0[31:0] && cap_w1 == p0[63:32] &&
                  cap_w2 == p0[95:64] && cap_w3 == p0[127:96],
                  "dispatch parameter words match table");
            check(score_done[0] == 1'b1, "scoreboard done bit for descriptor 0");
            check(cur_node == 8'd0, "cur_node ends at 0 for next=0xFF");
        end

        // ---- 6. bad CRC -> fault 0x03 and FAULT_INFO encoding
        d0 = make_desc(8'd9, 8'd1, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd0,
                       8'd12, 10'd8, 10'd16, 6'd0, 4'd1, 10'd1, 8'hFF);
        d0[127] = ~d0[127];
        load_desc(7'd0, d0);
        apb_write(12'h014, 32'h0000_0200);
        n = 0; rd = 0;
        while (rd[7:0] != 8'h03 && n < 2000) begin
            repeat (8) @(posedge clk); apb_read(12'h01C, rd); n = n + 1;
        end
        check(rd[7:0] == 8'h03, "bad CRC -> fault 0x03");
        check(rd[9:8] == 2'd2, "FAULT source=2 (CSR/descriptor)");
        check(rd[12:10] == 3'd0, "FAULT slot=current descriptor 0");
        check(rd[14:13] == 2'd0, "FAULT type=descriptor/limit");
        check(irq_fault == 1'b1 && plic_irq[1] == 1'b1, "fault PLIC source 5");
        soft_reset();

        // ---- 7. shape fault 0x02 (C=0)
        d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd0,
                       8'd0, 10'd8, 10'd16, 6'd0, 4'd1, 10'd1, 8'hFF);
        load_desc(7'd0, d0);
        apb_write(12'h014, 32'h0000_0201);
        n = 0; rd = 0;
        while (rd[7:0] != 8'h02 && n < 2000) begin
            repeat (8) @(posedge clk); apb_read(12'h01C, rd); n = n + 1;
        end
        check(rd[7:0] == 8'h02, "C=0 -> fault 0x02");
        soft_reset();

        // ---- 7b. watchdog 0x04 (no owner grant / no progress)
        d0 = make_desc(8'd0, 8'd0, 4'd0, 4'd0, 8'h00, 8'hFF, 8'hFF, 8'd0,
                       8'd12, 10'd8, 10'd16, 6'd0, 4'd1, 10'd1, 8'hFF);
        load_desc(7'd0, d0);
        owner_grant = 0;
        apb_write(12'h06C, 32'd64);
        apb_write(12'h014, 32'h0000_0202);
        n = 0; rd = 0;
        while (rd[7:0] != 8'h04 && n < 2000) begin
            repeat (8) @(posedge clk); apb_read(12'h01C, rd); n = n + 1;
        end
        check(rd[7:0] == 8'h04, "no progress -> watchdog 0x04");
        check(irq_watchdog == 1'b1 && plic_irq[6] == 1'b1,
              "watchdog PLIC source 10 bit6");
        soft_reset();
        owner_grant = 1;
        apb_write(12'h06C, 32'd4096);

        // ---- 8. PLIC map, mask and W1C for external sources
        apb_write(12'h004, 32'h0000_0003);
        dma_done = 1; @(posedge clk); dma_done = 0; @(posedge clk);
        apb_read(12'h00C, rd); check(rd[2] == 1'b1, "DMA_DONE status bit2");
        check(plic_irq[2] == 1'b1, "PLIC source 6 bit2");
        dma_error = 1; @(posedge clk); dma_error = 0; @(posedge clk);
        check(plic_irq[3] == 1'b1, "PLIC source 7 bit3");
        cam_frame = 1; @(posedge clk); cam_frame = 0; @(posedge clk);
        check(plic_irq[4] == 1'b1, "PLIC source 8 bit4");
        vid_shell = 1; @(posedge clk); vid_shell = 0; @(posedge clk);
        check(plic_irq[5] == 1'b1, "PLIC source 9 bit5");
        spool_event = 1; @(posedge clk); spool_event = 0; @(posedge clk);
        check(plic_irq[7] == 1'b1, "PLIC source 11 bit7");
        apb_write(12'h074, 32'h0000_0000);
        check(plic_irq == 8'd0, "mask clears all PLIC sources");
        apb_write(12'h074, 32'h0000_00FF);
        apb_write(12'h00C, 32'h0000_00FC);  // W1C bits 2..7
        apb_read(12'h00C, rd); check(rd[7:2] == 6'd0, "W1C clears bits 2..7");
        check(irq == 1'b0, "irq low after W1C");

        repeat (5) @(posedge clk);
        if (errors == 0) $display("TB_P10_ABI: PASS checks=%0d errors=0", checks);
        else $display("TB_P10_ABI: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #4000000; $display("TB_P10_ABI: FAIL watchdog"); $fatal(1); end
endmodule
