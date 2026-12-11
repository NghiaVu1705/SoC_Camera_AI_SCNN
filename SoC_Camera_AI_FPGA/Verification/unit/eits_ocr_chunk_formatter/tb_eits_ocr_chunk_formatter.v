// Self-checking unit TB for eits_ocr_chunk_formatter (core + 64-DPB pool).
// Covers A5.13 OCR: edge8 command, 8 pixels x 40 k-blocks, chunk/tap packing,
// first/last flags and the first two 128-bit payload slices bit-exactly.
`timescale 1ns/1ps
module tb_eits_ocr_chunk_formatter;
    reg clk = 0, rst_n = 0;
    reg [1:0] pool_mode_known = 0, pool_mode_load = 0;
    reg [63:0] load_a_ce = 0;
    reg [639:0] load_a_row = 0;
    reg [127:0] load_a_byte_enable = 0;
    reg [1023:0] load_a_write_data = 0;
    reg cmd_valid = 0;
    wire cmd_ready;
    reg cmd_pool = 0, cmd_edge8 = 0;
    reg [31:0] cmd_base_tag = 0;
    wire rsp_valid;
    reg rsp_ready = 0;
    wire [127:0] rsp_activation;
    wire rsp_pool, rsp_edge8;
    wire [3:0] rsp_pixel;
    wire [5:0] rsp_k_block;
    wire rsp_first, rsp_last;
    wire [31:0] rsp_tag;
    wire [1:0] pool_busy;
    wire busy, fault;
    wire [1023:0] raw_a, raw_b;

    integer errors = 0, checks = 0, i, j, w, pix, k;
    reg [15:0] r0, r1, r2;
    reg [39:0] ch [0:7];
    reg [39:0] ch3v;
    reg [127:0] expv;

    always #5 clk = ~clk;
    GSR GSR (.GSRI(1'b1));

    eits_ocr_chunk_formatter u_dut (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
        .load_a_ce(load_a_ce), .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable),
        .load_a_write_data(load_a_write_data),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cmd_pool(cmd_pool),
        .cmd_edge8(cmd_edge8), .cmd_base_tag(cmd_base_tag),
        .rsp_valid(rsp_valid), .rsp_ready(rsp_ready),
        .rsp_activation(rsp_activation), .rsp_pool(rsp_pool),
        .rsp_edge8(rsp_edge8), .rsp_pixel(rsp_pixel),
        .rsp_k_block(rsp_k_block), .rsp_first(rsp_first), .rsp_last(rsp_last),
        .rsp_tag(rsp_tag), .pool_busy(pool_busy), .busy(busy), .fault(fault),
        .raw_native_a_read_data(raw_a), .raw_native_b_read_data(raw_b));

    function [15:0] memw;
        input integer unit;
        input integer row;
        begin
            memw = (unit*733 + row*29 + 16'h5100) & 16'hffff;
        end
    endfunction

    task fail_msg(input [1023:0] msg);
        begin
            errors = errors + 1;
            $display("TB_OCR: MISMATCH %0s (t=%0t)", msg, $time);
        end
    endtask

    task reset_dut;
        begin
            @(negedge clk); rst_n = 0; cmd_valid = 0; rsp_ready = 0;
            load_a_ce = 0; pool_mode_known = 0; pool_mode_load = 0;
            repeat (3) @(posedge clk); @(negedge clk); rst_n = 1;
            repeat (2) @(posedge clk);
        end
    endtask

    task load_pool;
        integer r, u;
        begin
            @(negedge clk);
            pool_mode_known = 2'b11; pool_mode_load = 2'b11;
            for (r = 0; r < 120; r = r + 1) begin
                load_a_ce = 64'd0;
                for (u = 0; u < 8; u = u + 1) begin
                    load_a_ce[u*4] = 1'b1;
                    load_a_row[(u*4)*10 +: 10] = r[9:0];
                    load_a_byte_enable[(u*4)*2 +: 2] = 2'b11;
                    load_a_write_data[(u*4)*16 +: 16] = memw(u*4, r);
                end
                @(posedge clk); @(negedge clk);
            end
            load_a_ce = 64'd0;
            pool_mode_load = 2'b00;
            repeat (2) @(posedge clk);
        end
    endtask

    task send_cmd(input edge8, input [31:0] base, input exp_ok);
        integer n;
        begin
            @(negedge clk);
            cmd_valid = 1; cmd_pool = 1'b0; cmd_edge8 = edge8;
            cmd_base_tag = base;
            #1;
            if (!exp_ok) begin
                @(posedge clk);
                checks = checks + 1;
                if (fault !== 1'b1) fail_msg("bad command no fault");
                @(negedge clk); cmd_valid = 0;
            end else begin
                n = 0;
                while ((cmd_ready !== 1'b1) && (n < 20)) begin @(negedge clk); n = n + 1; end
                checks = checks + 1;
                if (cmd_ready !== 1'b1) fail_msg("cmd_ready timeout");
                @(posedge clk); @(negedge clk); cmd_valid = 0;
            end
        end
    endtask

    task collect;
        integer n, count;
        begin
            count = 0;
            for (pix = 0; pix < 8; pix = pix + 1) begin
                for (k = 0; k < 40; k = k + 1) begin
                    n = 0;
                    while ((rsp_valid !== 1'b1) && (n < 500)) begin
                        @(posedge clk); n = n + 1;
                    end
                    @(negedge clk);
                    checks = checks + 1;
                    if (rsp_valid !== 1'b1) begin
                        $display("TB_OCR: timeout pix=%0d k=%0d", pix, k);
                        fail_msg("response timeout");
                        pix = 8; k = 40;
                    end else begin
                        checks = checks + 1;
                        if (rsp_pool !== 1'b0 || rsp_edge8 !== 1'b1 ||
                            rsp_pixel !== pix[3:0] || rsp_k_block !== k[5:0] ||
                            rsp_first !== (k == 0) || rsp_last !== (k == 39) ||
                            rsp_tag !== (32'h4000 + pix))
                            fail_msg("response identity");
                        if ((pix == 0) && (k < 2)) begin
                            for (i = 0; i < 8; i = i + 1) begin
                                r0 = memw(i*4, 0);
                                r1 = memw(i*4, 1);
                                r2 = memw(i*4, 2);
                                ch[i] = {8'd0, r2[7:0], r1, r0};
                            end
                            ch3v = ch[3];
                            if (k == 0) begin
                                expv[39:0]   = ch[0];
                                expv[79:40]  = ch[1];
                                expv[119:80] = ch[2];
                                expv[127:120] = ch3v[7:0];
                            end else begin
                                expv[31:0]   = ch3v[39:8];
                                expv[71:32]  = ch[4];
                                expv[111:72] = ch[5];
                                expv[127:112] = ch[6][15:0];
                            end
                            for (j = 0; j < 16; j = j + 1) begin
                                checks = checks + 1;
                                if (rsp_activation[j*8 +: 8] !== expv[j*8 +: 8]) begin
                                    if (errors < 8)
                                        $display("TB_OCR: pix=%0d k=%0d byte=%0d got=%h exp=%h",
                                                 pix, k, j, rsp_activation[j*8 +: 8],
                                                 expv[j*8 +: 8]);
                                    fail_msg("activation byte");
                                end
                            end
                        end
                        repeat ($unsigned($random) % 2) @(negedge clk);
                        rsp_ready = 1; @(posedge clk); @(negedge clk); rsp_ready = 0;
                        count = count + 1;
                    end
                end
            end
            checks = checks + 1;
            if (count !== 320) fail_msg("response count");
            @(negedge clk);
            checks = checks + 1;
            if (busy !== 1'b0) fail_msg("busy after final response");
        end
    endtask

    initial begin
        $display("TB_OCR: enter");
        reset_dut();
        load_pool();
        checks = checks + 1;
        if (fault !== 1'b0) fail_msg("fault after load");
        send_cmd(1'b1, 32'h4000, 1'b1);
        collect();
        // tag overflow faults
        reset_dut();
        load_pool();
        send_cmd(1'b1, 32'hffff_ffff, 1'b0);
        checks = checks + 1;
        if (cmd_ready !== 1'b0) fail_msg("fault did not gate cmd_ready");
        reset_dut();
        checks = checks + 1;
        if (fault !== 1'b0) fail_msg("reset did not clear fault");
        if (errors == 0) $display("TB_OCR: PASS checks=%0d errors=0", checks);
        else $display("TB_OCR: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end

    initial begin #200000000; $display("TB_OCR: FAIL watchdog"); $fatal(1); end
endmodule
