`timescale 1ns/1ps
// CR-P0-01 APB host-load window TB: 84 descriptors + 84 parameters through
// HOST_IDX/HOST_DATA, readback through the prog_store read port, CRC check,
// index error, flush partial and soft reset.
//
// P8-01b addition (end of the test): HOST_CTRL.irq_en must read back at the bit
// it is written at (bit 1) and the command bits must read 0, so a firmware
// read-modify-write cannot re-trigger flush/soft_reset (Spec D.3 0x08C).
//
// Build against the legacy (pre-P8-01b) RTL with +define+EITS_TB_LEGACY_RTL:
// the new CSR output ports are then not connected (all checks stay active).
// The WP6 ports (disp_dep_a/b, disp_next, wd_limit, perf_*) are tied off here; build
// against the RTL of the campaign wave A with +define+EITS_TB_PRE_WP6 to leave them
// unconnected.
`ifdef EITS_TB_LEGACY_RTL
 `define EITS_TB_NO_WP6
`endif
`ifdef EITS_TB_PRE_WP6
 `define EITS_TB_NO_WP6
`endif
module tb_eits_p10_host_load;
    reg clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;
    integer checks = 0, errors = 0;
    // A check passes only when `cond` is exactly 1 (an X result is a failure).
    task check(input cond, input [1023:0] msg);
        begin
            checks = checks + 1;
            if (cond !== 1'b1) begin errors = errors + 1; $display("FAIL: %0s t=%0t", msg, $time); end
        end
    endtask

    function [7:0] crc8_120(input [119:0] d);
        integer i; reg [7:0] c; reg b;
        begin
            c = 8'hFF;
            for (i = 119; i >= 0; i = i - 1) begin
                b = d[i] ^ c[7]; c = {c[6:0], 1'b0}; if (b) c = c ^ 8'h07;
            end
            crc8_120 = c;
        end
    endfunction

    reg psel, penable, pwrite;
    reg [11:0] paddr;
    reg [31:0] pwdata;
    wire [31:0] prdata;
    wire pready, pslverr;

    wire csr_desc_req, csr_param_req;
    wire [6:0] csr_desc_idx, csr_param_idx;
    reg  tb_desc_req, tb_param_req;
    reg  [6:0] tb_desc_idx, tb_param_idx;
    wire desc_req = tb_desc_req | csr_desc_req;
    wire param_req = tb_param_req | csr_param_req;
    wire [6:0] desc_idx = tb_desc_req ? tb_desc_idx : csr_desc_idx;
    wire [6:0] param_idx = tb_param_req ? tb_param_idx : csr_param_idx;
    wire desc_ready, param_ready;
    wire desc_valid, param_valid;
    wire [127:0] desc_data, param_data;
    wire [83:0] desc_written, param_written;
    wire param_all_valid;

    wire csr_host_valid, csr_host_is_param;
    wire [6:0] csr_host_index;
    wire [127:0] csr_host_wdata;

    wire disp_valid;
    wire [7:0] disp_node, disp_layer, disp_flags, disp_c, disp_param_idx;
    wire [3:0] disp_op, disp_profile;
    wire [9:0] disp_h, disp_w, disp_tile_count;
    wire [6:0] disp_k;
    wire [4:0] disp_g;
    wire disp_src_arena, disp_dst_arena, disp_src_b_arena;
    wire [31:0] disp_param_w0, disp_param_w1, disp_param_w2, disp_param_w3;
    wire irq, irq_done, irq_fault, irq_watchdog;
    wire [7:0] plic_irq;
    wire [14:0] fault_info;
    wire [7:0] cur_node;
    wire [83:0] score_done, score_busy, score_fault;
    wire [31:0] owner_status, prog_base, param_base;
    wire [7:0] prog_count, param_count;
    wire busy;

    eits_p10_prog_store u_store (
        .clk(clk), .rst_n(rst_n),
        .host_valid(csr_host_valid), .host_is_param(csr_host_is_param),
        .host_index(csr_host_index), .host_wdata(csr_host_wdata),
        .desc_written(desc_written), .param_written(param_written),
        .param_all_valid(param_all_valid),
        .desc_req(desc_req), .desc_ready(desc_ready), .desc_idx(desc_idx),
        .desc_valid(desc_valid), .desc_data(desc_data),
        .param_req(param_req), .param_ready(param_ready), .param_idx(param_idx),
        .param_valid(param_valid), .param_data(param_data)
    );

    eits_p10_csr #(.CLK_MHZ(100)) u_csr (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr),
        .pwdata(pwdata), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .desc_req(csr_desc_req), .desc_ready(desc_ready), .desc_idx(csr_desc_idx),
        .desc_valid(desc_valid), .desc_data(desc_data), .desc_written(desc_written),
        .param_req(csr_param_req), .param_ready(param_ready), .param_idx(csr_param_idx),
        .param_valid(param_valid), .param_data(param_data),
        .param_written(param_written), .param_all_valid(param_all_valid),
        .disp_valid(disp_valid), .disp_ready(1'b1), .disp_node(disp_node),
        .disp_layer(disp_layer), .disp_op(disp_op), .disp_profile(disp_profile),
        .disp_flags(disp_flags), .disp_src_arena(disp_src_arena),
        .disp_dst_arena(disp_dst_arena), .disp_src_b_arena(disp_src_b_arena),
        .disp_c(disp_c), .disp_h(disp_h), .disp_w(disp_w), .disp_k(disp_k),
        .disp_g(disp_g), .disp_tile_count(disp_tile_count),
        .disp_param_idx(disp_param_idx), .disp_param_w0(disp_param_w0),
        .disp_param_w1(disp_param_w1), .disp_param_w2(disp_param_w2),
        .disp_param_w3(disp_param_w3),
        .node_done(1'b0), .node_fault(1'b0), .ext_fault_code(8'd0),
        .engine_progress(1'b0), .commit_ready(1'b1),
        .owner_grant(1'b1), .quiescent(1'b1), .weight_valid(1'b1),
        .dma_owner(1'b0), .output_pending(1'b0), .dma_status(32'd0),
        .dma_done(1'b0), .dma_error(1'b0), .cam_frame(1'b0),
        .vid_shell(1'b0), .spool_event(1'b0),
        .irq(irq), .irq_done(irq_done), .irq_fault(irq_fault),
        .irq_watchdog(irq_watchdog), .plic_irq(plic_irq),
        .fault_info(fault_info), .cur_node(cur_node),
        .score_done(score_done), .score_busy(score_busy), .score_fault(score_fault),
        .owner_status(owner_status), .prog_base(prog_base), .param_base(param_base),
        .prog_count(prog_count), .param_count(param_count), .busy(busy),
        .host_valid(csr_host_valid), .host_is_param(csr_host_is_param),
        .host_index(csr_host_index), .host_wdata(csr_host_wdata)
`ifndef EITS_TB_LEGACY_RTL
        ,
        .job_start(), .job_start_node(), .job_model(), .job_frame_id(),
        .job_wrow_base(), .job_wparam_base(), .job_id(), .disp_wrow_abs(),
        .disp_wparam_off(), .ctrl_soft_reset()
`endif
`ifndef EITS_TB_NO_WP6
        ,
        .disp_dep_a(), .disp_dep_b(), .disp_next(), .wd_limit(),
        .perf_valid(1'b0), .perf_node(8'd0), .perf_cycles(32'd0)
`endif
    );

    task apb_write(input [11:0] a, input [31:0] d);
        begin
            @(negedge clk);
            psel = 1; penable = 0; pwrite = 1; paddr = a; pwdata = d;
            @(negedge clk); penable = 1;
            @(negedge clk); psel = 0; penable = 0; pwrite = 0;
            @(negedge clk);
        end
    endtask

    task apb_read(input [11:0] a, output [31:0] d);
        begin
            @(negedge clk);
            psel = 1; penable = 0; pwrite = 0; paddr = a;
            @(negedge clk); penable = 1; #1 d = prdata;
            @(negedge clk); psel = 0; penable = 0;
            @(negedge clk);
        end
    endtask

    task write_128(input [127:0] d);
        begin
            apb_write(12'h084, d[31:0]);
            apb_write(12'h084, d[63:32]);
            apb_write(12'h084, d[95:64]);
            apb_write(12'h084, d[127:96]);
        end
    endtask

    task read_desc(input [6:0] idx, output [127:0] d);
        begin
            @(negedge clk); tb_desc_req = 1; tb_desc_idx = idx;
            @(posedge clk); #1 d = desc_data;
            @(negedge clk); tb_desc_req = 0;
            @(negedge clk);
        end
    endtask

    task read_param(input [6:0] idx, output [127:0] d);
        begin
            @(negedge clk); tb_param_req = 1; tb_param_idx = idx;
            @(posedge clk); #1 d = param_data;
            @(negedge clk); tb_param_req = 0;
            @(negedge clk);
        end
    endtask

    function [127:0] make_desc(input [7:0] node, input [7:0] layer, input [7:0] pidx);
        reg [127:0] d;
        begin
            d = {node, layer, 4'd0, 4'd0, 8'h00, 1'b0, 1'b0,
                 8'hFF, 8'hFF, 1'b0, pidx, 5'd0,
                 8'd24, 10'd12, 10'd20, 6'd3, 4'd2, 10'd1, 8'hFF, 8'd0};
            d[7:0] = crc8_120(d[127:8]);
            make_desc = d;
        end
    endfunction

    function [127:0] make_param(input [9:0] wbase);
        begin
            make_param = {{10'd0, 10'd20, 2'd0, 10'd12},
                          {12'd0, 10'd16, wbase},
                          {4'd0, 4'd3, 4'd3, 10'd20, 10'd12},
                          {8'd0, 8'd0, 4'd1, 4'd1, 8'd24}};
        end
    endfunction

    reg [31:0] rd;
    reg [127:0] d, p, exp;
    integer i;

    initial begin
        psel = 0; penable = 0; pwrite = 0; paddr = 0; pwdata = 0;
        tb_desc_req = 0; tb_param_req = 0; tb_desc_idx = 0; tb_param_idx = 0;
        repeat (5) @(posedge clk); rst_n = 1; repeat (5) @(posedge clk);

        // descriptors: reset index, auto-inc
        apb_write(12'h080, 32'h0000_0200);
        apb_write(12'h080, 32'h0000_0100);
        for (i = 0; i < 84; i = i + 1)
            write_128(make_desc(i[7:0], 8'd0, i[7:0]));
        repeat (4) @(posedge clk);
        apb_read(12'h088, rd);
        check(rd[17:10] == 8'd84, "descriptor written_count=84");
        check(rd[6:0] == 7'd0, "descriptor index wraps to 0");
        check(rd[9] == 1'b0, "no host error");
        check(desc_written == {84{1'b1}}, "descriptor bitmap full");

        // parameters: is_param=1, auto-inc
        apb_write(12'h080, 32'h0000_0180);
        for (i = 0; i < 84; i = i + 1)
            write_128(make_param(i[9:0]));
        repeat (4) @(posedge clk);
        apb_read(12'h088, rd);
        check(rd[17:10] == 8'd168, "total written_count=168");
        check(rd[7] == 1'b1, "is_param=1");
        check(rd[6:0] == 7'd0, "param index wraps to 0");
        check(param_all_valid == 1'b1, "param_all_valid");
        check(param_written == {84{1'b1}}, "parameter bitmap full");

        // readback + CRC
        for (i = 0; i < 84; i = i + 1) begin
            read_desc(i[6:0], d);
            exp = make_desc(i[7:0], 8'd0, i[7:0]);
            check(d == exp, "descriptor readback");
            check(crc8_120(d[127:8]) == d[7:0], "descriptor CRC");
            read_param(i[6:0], p);
            check(p == make_param(i[9:0]), "parameter readback");
        end

        // index > 83 -> error, drop write
        apb_write(12'h080, 32'h0000_0054);       // index 84, auto_inc=0
        apb_read(12'h088, rd);
        check(rd[9] == 1'b1, "index>83 error");
        write_128(128'h1);
        apb_read(12'h088, rd);
        check(rd[17:10] == 8'd168, "error write does not count");

        // flush partial
        apb_write(12'h08C, 32'h0000_0001);
        apb_read(12'h088, rd);
        check(rd[9] == 1'b0, "flush clears error");
        apb_write(12'h080, 32'h0000_0000);       // index 0, no auto-inc
        apb_write(12'h084, 32'hAAAA_0001);
        apb_write(12'h084, 32'hBBBB_0002);
        apb_read(12'h088, rd);
        check(rd[8] == 1'b1, "partial write busy");
        apb_write(12'h08C, 32'h0000_0001);
        apb_read(12'h088, rd);
        check(rd[8] == 1'b0, "flush clears busy");
        write_128(128'hCAFE_0000_0000_0000_0000_0000_0000_0001);
        repeat (4) @(posedge clk);
        apb_read(12'h088, rd);
        check(rd[17:10] == 8'd169, "flush then full write counts once");

        // soft reset of host block
        apb_write(12'h08C, 32'h0000_0004);
        apb_read(12'h088, rd);
        check(rd[17:10] == 8'd0, "host soft reset clears count");
        check(rd[6:0] == 7'd0, "host soft reset clears index");

        // P8-01b: HOST_CTRL read-back (Spec D.3 0x08C)
        apb_read(12'h08C, rd);
        check(rd == 32'd0, "HOST_CTRL reads 0 after the host soft reset");
        apb_write(12'h08C, 32'h0000_0002);                  // irq_en = 1
        apb_read(12'h08C, rd);
        check(rd == 32'h0000_0002, "HOST_CTRL irq_en reads back at bit 1");
        apb_write(12'h080, 32'h0000_0187);                  // index 7, is_param, auto_inc
        apb_write(12'h084, 32'h1111_1111);                  // one partial word pending
        apb_read(12'h088, rd);
        check(rd[6:0] == 7'd7 && rd[7] == 1'b1 && rd[8] == 1'b1,
              "host window configured: index 7, parameter table, partial word pending");
        apb_read(12'h08C, rd);
        apb_write(12'h08C, rd | 32'h0000_0002);             // firmware read-modify-write
        apb_read(12'h088, rd);
        check(rd[6:0] == 7'd7 && rd[7] == 1'b1 && rd[8] == 1'b1,
              "HOST_CTRL read-modify-write does not reset the host window");
        apb_read(12'h08C, rd);
        check(rd == 32'h0000_0002, "irq_en survives the read-modify-write");
        apb_write(12'h08C, 32'h0000_0003);                  // flush + irq_en
        apb_read(12'h08C, rd);
        check(rd == 32'h0000_0002, "flush bit reads 0, irq_en kept");
        apb_read(12'h088, rd);
        check(rd[8] == 1'b0, "flush dropped the partial word");
        apb_write(12'h08C, 32'h0000_0000);
        apb_read(12'h08C, rd);
        check(rd == 32'd0, "irq_en cleared by writing 0");
        apb_write(12'h08C, 32'h0000_0006);                  // soft_reset + irq_en: reset wins
        apb_read(12'h08C, rd);
        check(rd == 32'd0, "soft_reset bit reads 0 and clears irq_en");
        apb_read(12'h088, rd);
        check(rd[6:0] == 7'd0 && rd[17:10] == 8'd0, "host soft reset cleared index and count");

        repeat (10) @(posedge clk);
        if (errors == 0) begin
            $display("TB_P10_HOST: PASS checks=%0d errors=%0d", checks, errors);
            $finish;
        end else begin
            $display("TB_P10_HOST: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_HOST failed");
        end
    end

    initial begin
        #5_000_000;
        $display("TB_P10_HOST: FAIL timeout checks=%0d errors=%0d", checks, errors+1);
        $fatal(1, "TB_P10_HOST timeout");
    end
endmodule
