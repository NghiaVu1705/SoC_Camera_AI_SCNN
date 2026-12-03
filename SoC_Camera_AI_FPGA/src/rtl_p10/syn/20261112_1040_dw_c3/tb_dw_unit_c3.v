// Self-checking unit TB for eits_p10_dw_row_formatter_c3 (core + 64-DPB pool).
// Covers A5.13 DW: twelve independent 3x3 windows, OH1/OW2/SW2, 5-byte patch
// rows, 12x128-bit activation packing and tail-invalid lanes.
`timescale 1ns/1ps
module tb_eits_dw_row_formatter;
    reg clk = 0, rst_n = 0;
    reg [1:0] pool_mode_known = 0, pool_mode_load = 0;
    reg [63:0] load_a_ce = 0;
    reg [639:0] load_a_row = 0;
    reg [127:0] load_a_byte_enable = 0;
    reg [1023:0] load_a_write_data = 0;
    reg cmd_valid = 0;
    wire cmd_ready;
    reg cmd_pool = 0;
    reg [3:0] cmd_oh = 0;
    reg [4:0] cmd_ow = 0;
    reg cmd_stride_h2 = 0, cmd_stride_w2 = 0;
    reg [11:0] cmd_tail_valid = 0;
    reg [31:0] cmd_base_tag = 0;
    wire rsp_valid;
    reg rsp_ready = 0;
    wire [1535:0] rsp_activation;
    wire rsp_pool;
    wire [3:0] rsp_pixel_y;
    wire [4:0] rsp_pixel_x;
    wire [11:0] rsp_tail_valid;
    wire [31:0] rsp_tag;
    wire [1:0] pool_busy;
    wire busy, fault;

    integer errors = 0, checks = 0, i, j, w, l, x;
    reg [7:0] expb, got;

    always #5 clk = ~clk;
    GSR GSR (.GSRI(1'b1));

    eits_p10_dw_row_formatter_c3 u_dut (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
        .load_a_ce(load_a_ce), .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable),
        .load_a_write_data(load_a_write_data),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cmd_pool(cmd_pool),
        .cmd_oh(cmd_oh), .cmd_ow(cmd_ow), .cmd_stride_h2(cmd_stride_h2),
        .cmd_stride_w2(cmd_stride_w2), .cmd_tail_valid(cmd_tail_valid),
        .cmd_base_tag(cmd_base_tag),
        .rsp_valid(rsp_valid), .rsp_ready(rsp_ready),
        .rsp_activation(rsp_activation), .rsp_pool(rsp_pool),
        .rsp_pixel_y(rsp_pixel_y), .rsp_pixel_x(rsp_pixel_x),
        .rsp_tail_valid(rsp_tail_valid), .rsp_tag(rsp_tag),
        .pool_busy(pool_busy), .busy(busy), .fault(fault));

    function [7:0] b;
        input integer lane;
        input integer row;
        input integer col;
        begin
            b = (lane*37 + row*11 + col*5 + 8'h5a) & 8'hff;
        end
    endfunction

    task fail_msg(input [1023:0] msg);
        begin
            errors = errors + 1;
            $display("TB_DW: MISMATCH %0s (t=%0t)", msg, $time);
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
        integer ln, r, c;
        begin
            @(negedge clk);
            pool_mode_known = 2'b11; pool_mode_load = 2'b11;
            for (r = 0; r < 6; r = r + 1) begin
                load_a_ce = 64'd0;
                for (ln = 0; ln < 12; ln = ln + 1) begin
                    // even unit: patch rows 0 and 2 at word rows 0..2/3..5
                    load_a_ce[ln*2] = 1'b1;
                    load_a_row[(ln*2)*10 +: 10] = r[9:0];
                    load_a_byte_enable[(ln*2)*2 +: 2] = 2'b11;
                    load_a_write_data[(ln*2)*16 +: 16] =
                        {b(ln, (r < 3) ? 0 : 2, 2*(r%3)+1),
                         b(ln, (r < 3) ? 0 : 2, 2*(r%3))};
                end
                @(posedge clk); @(negedge clk);
            end
            for (r = 0; r < 3; r = r + 1) begin
                load_a_ce = 64'd0;
                for (ln = 0; ln < 12; ln = ln + 1) begin
                    load_a_ce[ln*2+1] = 1'b1;
                    load_a_row[(ln*2+1)*10 +: 10] = r[9:0];
                    load_a_byte_enable[(ln*2+1)*2 +: 2] = 2'b11;
                    load_a_write_data[(ln*2+1)*16 +: 16] =
                        {b(ln, 1, 2*(r%3)+1), b(ln, 1, 2*(r%3))};
                end
                @(posedge clk); @(negedge clk);
            end
            load_a_ce = 64'd0;
            pool_mode_load = 2'b00;
            repeat (2) @(posedge clk);
        end
    endtask

    task send_cmd(input [3:0] oh, input [4:0] ow, input sh2, input sw2,
                  input [11:0] tail, input [31:0] base, input exp_ok);
        integer n;
        begin
            @(negedge clk);
            cmd_valid = 1; cmd_pool = 1'b0; cmd_oh = oh; cmd_ow = ow;
            cmd_stride_h2 = sh2; cmd_stride_w2 = sw2; cmd_tail_valid = tail;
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

    task collect(input integer ow, input [11:0] tail, input [31:0] base);
        integer n, lane, col, row, t;
        begin
            for (x = 0; x < ow; x = x + 1) begin
                n = 0;
                while ((rsp_valid !== 1'b1) && (n < 200)) begin
                    @(posedge clk); n = n + 1;
                end
                @(negedge clk);
                checks = checks + 1;
                if (rsp_valid !== 1'b1) begin
                    fail_msg("response timeout");
                    x = ow;
                end else begin
                    checks = checks + 1;
                    if (rsp_pool !== 1'b0 || rsp_pixel_y !== 4'd0 ||
                        rsp_pixel_x !== x[4:0] || rsp_tail_valid !== tail ||
                        rsp_tag !== (base + x)) fail_msg("response identity");
                    for (lane = 0; lane < 12; lane = lane + 1) begin
                        for (col = 0; col < 9; col = col + 1) begin
                            t = col; // 0..2 top, 3..5 middle, 6..8 bottom
                            row = t/3;
                            got = rsp_activation[lane*128 + col*8 +: 8];
                            if (tail[lane])
                                expb = b(lane, row, 2*x + (t%3));
                            else
                                expb = 8'd0;
                            checks = checks + 1;
                            if (got !== expb) begin
                                if (errors < 8)
                                    $display("TB_DW: lane=%0d x=%0d tap=%0d got=%h exp=%h",
                                             lane, x, col, got, expb);
                                fail_msg("activation byte");
                            end
                        end
                        for (col = 9; col < 16; col = col + 1) begin
                            checks = checks + 1;
                            if (rsp_activation[lane*128 + col*8 +: 8] !== 8'd0)
                                fail_msg("padding not zero");
                        end
                    end
                    repeat ($unsigned($random) % 2) @(negedge clk);
                    rsp_ready = 1; @(posedge clk); @(negedge clk); rsp_ready = 0;
                end
            end
            @(negedge clk);
            checks = checks + 1;
            if (busy !== 1'b0) fail_msg("busy after final response");
        end
    endtask

    initial begin
        $display("TB_DW: enter");
        reset_dut();
        load_patch();
        checks = checks + 1;
        if (fault !== 1'b0) fail_msg("fault after load");
        send_cmd(4'd1, 5'd2, 1'b0, 1'b1, 12'hfff, 32'h3000, 1'b1);
        collect(2, 12'hfff, 32'h3000);
        // tail-invalid lane 11 has zero activation
        send_cmd(4'd1, 5'd2, 1'b0, 1'b1, 12'h7ff, 32'h3100, 1'b1);
        collect(2, 12'h7ff, 32'h3100);
        // malformed geometry
        reset_dut();
        load_patch();
        send_cmd(4'd0, 5'd2, 1'b0, 1'b1, 12'hfff, 32'h3200, 1'b0);
        checks = checks + 1;
        if (cmd_ready !== 1'b0) fail_msg("fault did not gate cmd_ready");
        reset_dut();
        checks = checks + 1;
        if (fault !== 1'b0) fail_msg("reset did not clear fault");
        if (errors == 0) $display("TB_DW: PASS checks=%0d errors=0", checks);
        else $display("TB_DW: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end

    initial begin #50000000; $display("TB_DW: FAIL watchdog"); $fatal(1); end
endmodule
