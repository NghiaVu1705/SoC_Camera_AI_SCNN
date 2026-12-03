// Self-checking unit TB for eits_stem_row_formatter (core + 64-DPB pool).
// Covers A5.13 STEM: OH8/OW16/SH2/SW2, RGB3 (256 responses) and gray1
// (128 responses), patch17x33 streaming, tap packing and flags.
`timescale 1ns/1ps
module tb_eits_stem_row_formatter;
    reg clk = 0, rst_n = 0;
    reg [1:0] pool_mode_known = 0, pool_mode_load = 0;
    reg [63:0] load_a_ce = 0;
    reg [639:0] load_a_row = 0;
    reg [127:0] load_a_byte_enable = 0;
    reg [1023:0] load_a_write_data = 0;
    reg cmd_valid = 0;
    wire cmd_ready;
    reg cmd_pool = 0, cmd_gray = 0;
    reg [31:0] cmd_base_tag = 0;
    wire rsp_valid;
    reg rsp_ready = 0;
    wire [127:0] rsp_activation;
    wire rsp_pool, rsp_gray;
    wire [2:0] rsp_pixel_y;
    wire [3:0] rsp_pixel_x;
    wire rsp_k_block, rsp_first, rsp_last;
    wire [31:0] rsp_tag;
    wire [1:0] pool_busy;
    wire busy, fault;
    wire [1023:0] raw_a, raw_b;

    integer errors = 0, checks = 0, i, j, w, y, x, px;
    reg [7:0] expb;
    reg [7:0] got;
    integer t, ch, ti, pr, pc;

    always #5 clk = ~clk;
    GSR GSR (.GSRI(1'b1));

    eits_stem_row_formatter u_dut (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
        .load_a_ce(load_a_ce), .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable),
        .load_a_write_data(load_a_write_data),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cmd_pool(cmd_pool),
        .cmd_gray(cmd_gray), .cmd_base_tag(cmd_base_tag),
        .rsp_valid(rsp_valid), .rsp_ready(rsp_ready),
        .rsp_activation(rsp_activation), .rsp_pool(rsp_pool),
        .rsp_gray(rsp_gray), .rsp_pixel_y(rsp_pixel_y),
        .rsp_pixel_x(rsp_pixel_x), .rsp_k_block(rsp_k_block),
        .rsp_first(rsp_first), .rsp_last(rsp_last), .rsp_tag(rsp_tag),
        .pool_busy(pool_busy), .busy(busy), .fault(fault),
        .raw_native_a_read_data(raw_a), .raw_native_b_read_data(raw_b));

    function [7:0] b;
        input integer c;
        input integer row;
        input integer col;
        begin
            b = (c*61 + row*7 + col*3 + 8'h11) & 8'hff;
        end
    endfunction

    task fail_msg(input [1023:0] msg);
        begin
            errors = errors + 1;
            $display("TB_STEM: MISMATCH %0s (t=%0t)", msg, $time);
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

    task load_patch;
        integer r, c, wordv;
        begin
            @(negedge clk);
            pool_mode_known = 2'b11; pool_mode_load = 2'b11;
            for (r = 0; r < 289; r = r + 1) begin
                load_a_ce = 64'd0;
                for (c = 0; c < 3; c = c + 1) begin
                    wordv = (r*17 + 0); // overwritten below; keeps tools quiet
                    load_a_ce[c*4] = 1'b1;
                    load_a_row[(c*4)*10 +: 10] = r[9:0];
                    load_a_byte_enable[(c*4)*2 +: 2] = 2'b11;
                    load_a_write_data[(c*4)*16 +: 16] =
                        {b(c, r/17, ((r%17)*2+1)), b(c, r/17, (r%17)*2)};
                end
                @(posedge clk);
                @(negedge clk);
            end
            load_a_ce = 64'd0;
            pool_mode_load = 2'b00;
            repeat (2) @(posedge clk);
        end
    endtask

    task send_cmd(input gray, input [31:0] base, input exp_ok);
        integer n;
        begin
            @(negedge clk);
            cmd_valid = 1; cmd_pool = 1'b0; cmd_gray = gray; cmd_base_tag = base;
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

    task collect(input gray, input [31:0] base);
        integer count, n, block, exp_tag;
        begin
            count = 0;
            for (y = 0; y < 8; y = y + 1) begin
                for (x = 0; x < 16; x = x + 1) begin
                    for (block = 0; block < (gray ? 1 : 2); block = block + 1) begin
                        n = 0;
                        while ((rsp_valid !== 1'b1) && (n < 200)) begin
                            @(posedge clk); n = n + 1;
                        end
                        @(negedge clk);
                        checks = checks + 1;
                        if (rsp_valid !== 1'b1) begin
                            $display("TB_STEM: timeout y=%0d x=%0d blk=%0d", y, x, block);
                            fail_msg("response timeout");
                            y = 8; x = 16; block = 2;
                        end else begin
                            checks = checks + 1;
                            if (rsp_pool !== 1'b0 || rsp_gray !== gray ||
                                rsp_pixel_y !== y[2:0] || rsp_pixel_x !== x[3:0] ||
                                rsp_k_block !== block[0] ||
                                rsp_first !== (block == 0) ||
                                rsp_last !== (gray || block == 1))
                                fail_msg("response flags");
                            checks = checks + 1;
                            exp_tag = base + y*16 + x;
                            if (rsp_tag !== exp_tag) begin
                                $display("TB_STEM: tag=%h exp=%h", rsp_tag, exp_tag);
                                fail_msg("response tag");
                            end
                            for (j = 0; j < 16; j = j + 1) begin
                                if (gray) begin
                                    t = j;
                                    if (t < 9) begin
                                        pr = 2*y + (t/3);
                                        pc = 2*x + (t%3);
                                        expb = b(0, pr, pc);
                                    end else expb = 8'd0;
                                end else begin
                                    t = block ? (16 + j) : j;
                                    if (t < 27) begin
                                        ch = t/9; ti = t%9;
                                        pr = 2*y + (ti/3);
                                        pc = 2*x + (ti%3);
                                        expb = b(ch, pr, pc);
                                    end else expb = 8'd0;
                                end
                                got = rsp_activation[j*8 +: 8];
                                checks = checks + 1;
                                if (got !== expb) begin
                                    if (errors < 8)
                                        $display("TB_STEM: y=%0d x=%0d blk=%0d j=%0d got=%h exp=%h",
                                                 y, x, block, j, got, expb);
                                    fail_msg("payload byte");
                                end
                            end
                            repeat ($unsigned($random) % 2) @(negedge clk);
                            rsp_ready = 1; @(posedge clk); @(negedge clk); rsp_ready = 0;
                            count = count + 1;
                        end
                    end
                end
            end
            checks = checks + 1;
            if (count !== (gray ? 128 : 256)) fail_msg("response count");
            @(negedge clk);
            checks = checks + 1;
            if (busy !== 1'b0) fail_msg("busy after final response");
        end
    endtask

    initial begin
        $display("TB_STEM: enter");
        reset_dut();
        load_patch();
        checks = checks + 1;
        if (fault !== 1'b0) fail_msg("fault after load");
        send_cmd(1'b0, 32'h1000, 1'b1);
        checks = checks + 1;
        if (cmd_ready !== 1'b0 || busy !== 1'b1) fail_msg("not busy after command");
        collect(1'b0, 32'h1000);
        // gray1 single-channel
        send_cmd(1'b1, 32'h2000, 1'b1);
        collect(1'b1, 32'h2000);
        // bad tag faults
        reset_dut();
        load_patch();
        send_cmd(1'b0, 32'hffff_ffff, 1'b0);
        checks = checks + 1;
        if (cmd_ready !== 1'b0) fail_msg("fault did not gate cmd_ready");
        reset_dut();
        checks = checks + 1;
        if (fault !== 1'b0) fail_msg("reset did not clear fault");
        if (errors == 0) $display("TB_STEM: PASS checks=%0d errors=0", checks);
        else $display("TB_STEM: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end

    initial begin #50000000; $display("TB_STEM: FAIL watchdog"); $fatal(1); end
endmodule
