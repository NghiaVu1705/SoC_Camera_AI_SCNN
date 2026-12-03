// tb_p10_ocr_chunk_formatter_equiv.v - equivalence TB: eits_p10_ocr_chunk_formatter vs canonical
// eits_ocr_chunk_formatter (D1 variant rule / VM-03).
//
// The two modules have identical ports.  The stimulus is the load/command/collect sequence of the canonical
// unit TB (Verification/unit/eits_ocr_chunk_formatter/tb_eits_ocr_chunk_formatter.v): 120 pool rows x 8
// units, the edge8 command (8 pixels x 40 k-blocks = 320 replies) and the bad-tag fault path.  The oracle
// comparison of that unit TB is replaced by a DUT-vs-DUT comparison (wait until both DUTs present a reply,
// compare every field and the 128-bit payload, then release both), so a latency difference cannot desynchronise
// the check.
//
// Verdict: TB_P10_OCR_EQ: PASS|FAIL checks=<n> errors=<n>, exit 0 only on PASS.  Watchdog 200 ms.

`timescale 1ns/1ps

module tb_p10_ocr_chunk_formatter_equiv;

    reg clk = 1'b0, rst_n = 1'b0;
    reg [1:0] pool_mode_known = 2'b0, pool_mode_load = 2'b0;
    reg [63:0] load_a_ce = 64'd0;
    reg [639:0] load_a_row = 640'd0;
    reg [127:0] load_a_byte_enable = 128'd0;
    reg [1023:0] load_a_write_data = 1024'd0;
    reg cmd_valid = 1'b0, cmd_pool = 1'b0, cmd_edge8 = 1'b0;
    reg [31:0] cmd_base_tag = 32'd0;
    reg rsp_ready = 1'b0;

    wire        c_cmd_ready, c_rsp_valid, c_rsp_pool, c_rsp_edge8, c_rsp_first, c_rsp_last;
    wire [127:0] c_rsp_activation;
    wire [3:0]  c_rsp_pixel;
    wire [5:0]  c_rsp_k_block;
    wire [31:0] c_rsp_tag;
    wire [1:0]  c_pool_busy;
    wire        c_busy, c_fault;
    wire [1023:0] c_raw_a, c_raw_b;

    wire        v_cmd_ready, v_rsp_valid, v_rsp_pool, v_rsp_edge8, v_rsp_first, v_rsp_last;
    wire [127:0] v_rsp_activation;
    wire [3:0]  v_rsp_pixel;
    wire [5:0]  v_rsp_k_block;
    wire [31:0] v_rsp_tag;
    wire [1:0]  v_pool_busy;
    wire        v_busy, v_fault;
    wire [1023:0] v_raw_a, v_raw_b;

    integer checks = 0, errors = 0, pix, k, j;
    reg [7:0] got_c, got_v;

    always #5 clk = ~clk;
    GSR GSR (.GSRI(1'b1));

    eits_ocr_chunk_formatter u_ref (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
        .load_a_ce(load_a_ce), .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable), .load_a_write_data(load_a_write_data),
        .cmd_valid(cmd_valid), .cmd_ready(c_cmd_ready), .cmd_pool(cmd_pool),
        .cmd_edge8(cmd_edge8), .cmd_base_tag(cmd_base_tag),
        .rsp_valid(c_rsp_valid), .rsp_ready(rsp_ready), .rsp_activation(c_rsp_activation),
        .rsp_pool(c_rsp_pool), .rsp_edge8(c_rsp_edge8), .rsp_pixel(c_rsp_pixel),
        .rsp_k_block(c_rsp_k_block), .rsp_first(c_rsp_first), .rsp_last(c_rsp_last),
        .rsp_tag(c_rsp_tag), .pool_busy(c_pool_busy), .busy(c_busy), .fault(c_fault),
        .raw_native_a_read_data(c_raw_a), .raw_native_b_read_data(c_raw_b)
    );

    eits_p10_ocr_chunk_formatter u_var (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
        .load_a_ce(load_a_ce), .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable), .load_a_write_data(load_a_write_data),
        .cmd_valid(cmd_valid), .cmd_ready(v_cmd_ready), .cmd_pool(cmd_pool),
        .cmd_edge8(cmd_edge8), .cmd_base_tag(cmd_base_tag),
        .rsp_valid(v_rsp_valid), .rsp_ready(rsp_ready), .rsp_activation(v_rsp_activation),
        .rsp_pool(v_rsp_pool), .rsp_edge8(v_rsp_edge8), .rsp_pixel(v_rsp_pixel),
        .rsp_k_block(v_rsp_k_block), .rsp_first(v_rsp_first), .rsp_last(v_rsp_last),
        .rsp_tag(v_rsp_tag), .pool_busy(v_pool_busy), .busy(v_busy), .fault(v_fault),
        .raw_native_a_read_data(v_raw_a), .raw_native_b_read_data(v_raw_b)
    );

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
            $display("TB_P10_OCR_EQ: MISMATCH %0s (t=%0t)", msg, $time);
        end
    endtask

    task reset_both;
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
            cmd_valid = 1; cmd_pool = 1'b0; cmd_edge8 = edge8; cmd_base_tag = base;
            #1;
            if (!exp_ok) begin
                @(posedge clk);
                checks = checks + 1;
                if (c_fault !== 1'b1 || v_fault !== 1'b1) fail_msg("bad command: fault differs");
                @(negedge clk); cmd_valid = 0;
            end else begin
                n = 0;
                while (((c_cmd_ready !== 1'b1) || (v_cmd_ready !== 1'b1)) && (n < 20)) begin
                    @(negedge clk); n = n + 1;
                end
                checks = checks + 1;
                if (c_cmd_ready !== v_cmd_ready) fail_msg("cmd_ready differs");
                if (c_cmd_ready !== 1'b1) fail_msg("cmd_ready timeout");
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
                    while (((c_rsp_valid !== 1'b1) || (v_rsp_valid !== 1'b1)) && (n < 500)) begin
                        @(posedge clk); n = n + 1;
                    end
                    @(negedge clk);
                    checks = checks + 1;
                    if (c_rsp_valid !== 1'b1 || v_rsp_valid !== 1'b1) begin
                        $display("TB_P10_OCR_EQ: timeout pix=%0d k=%0d (c=%b v=%b)",
                                 pix, k, c_rsp_valid, v_rsp_valid);
                        fail_msg("response timeout");
                        pix = 8; k = 40;
                    end else begin
                        if (c_rsp_pool !== v_rsp_pool)      fail_msg("rsp_pool");
                        if (c_rsp_edge8 !== v_rsp_edge8)    fail_msg("rsp_edge8");
                        if (c_rsp_pixel !== v_rsp_pixel)    fail_msg("rsp_pixel");
                        if (c_rsp_k_block !== v_rsp_k_block) fail_msg("rsp_k_block");
                        if (c_rsp_first !== v_rsp_first)    fail_msg("rsp_first");
                        if (c_rsp_last !== v_rsp_last)      fail_msg("rsp_last");
                        if (c_rsp_tag !== v_rsp_tag)        fail_msg("rsp_tag");
                        checks = checks + 7;
                        for (j = 0; j < 16; j = j + 1) begin
                            got_c = c_rsp_activation[j*8 +: 8];
                            got_v = v_rsp_activation[j*8 +: 8];
                            checks = checks + 1;
                            if (got_c !== got_v) begin
                                if (errors < 8)
                                    $display("TB_P10_OCR_EQ: act pix=%0d k=%0d byte=%0d ref=%h var=%h",
                                             pix, k, j, got_c, got_v);
                                fail_msg("activation byte");
                            end
                        end
                        rsp_ready = 1; @(posedge clk); @(negedge clk); rsp_ready = 0;
                        count = count + 1;
                    end
                end
            end
            checks = checks + 1;
            if (count !== 320) fail_msg("response count");
            @(negedge clk);
            checks = checks + 1;
            if (c_busy !== v_busy) fail_msg("busy differs");
        end
    endtask

    initial begin
        $display("TB_P10_OCR_EQ: enter");
        reset_both();
        load_pool();
        checks = checks + 2;
        if (c_fault !== v_fault) fail_msg("fault after load");
        if (c_fault !== 1'b0) fail_msg("fault after load (ref)");
        send_cmd(1'b1, 32'h4000, 1'b1);
        collect();
        reset_both();
        load_pool();
        send_cmd(1'b1, 32'hffff_ffff, 1'b0);
        checks = checks + 1;
        if (c_cmd_ready !== 1'b0 || v_cmd_ready !== 1'b0) fail_msg("fault did not gate cmd_ready");
        reset_both();
        checks = checks + 2;
        if (c_fault !== 1'b0 || v_fault !== 1'b0) fail_msg("reset did not clear fault");
        if (errors == 0) $display("TB_P10_OCR_EQ: PASS checks=%0d errors=0", checks);
        else             $display("TB_P10_OCR_EQ: FAIL checks=%0d errors=%0d", checks, errors);
        $finish_and_return(errors == 0 ? 0 : 1);
    end

    initial begin
        #200000000;
        $display("TB_P10_OCR_EQ: FAIL watchdog");
        $finish_and_return(1);
    end

endmodule
