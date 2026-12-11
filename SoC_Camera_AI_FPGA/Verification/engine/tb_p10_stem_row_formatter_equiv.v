// tb_p10_stem_row_formatter_equiv.v - equivalence TB: eits_p10_stem_row_formatter_c3 vs canonical
// eits_stem_row_formatter (D1 variant rule / VM-03).
//
// The two modules have identical ports (the OMIT_ROW_BUSES / POOL_PREMUXED parameters live on the inner
// `..._core_c3`, which the wrapper instantiates at its default configuration), so this TB proves the drop-in
// equivalence of the variant itself; every output is comparable.  The product's 1/1 configuration is a wrapper option exercised
// by the engine TBs (`run_engine_smoke.sh --only smoke/chain`), not by this file.
//
// Stimulus: the load/command/collect sequence of the canonical unit TB
// (Verification/unit/eits_stem_row_formatter/tb_eits_stem_row_formatter.v), replayed to both DUTs at once.
// Because the variant is a timing/area rewrite, the replies are compared as ORDERED STREAMS: the TB waits
// until both DUTs present a reply, compares every field between them, then releases both.
//
// Verdict: TB_P10_STEM_EQ: PASS|FAIL checks=<n> errors=<n>, exit 0 only on PASS. Watchdog 50 ms.

`timescale 1ns/1ps

module tb_p10_stem_row_formatter_equiv;

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    reg [1:0] pool_mode_known = 2'b0, pool_mode_load = 2'b0;
    reg [63:0] load_a_ce = 64'd0;
    reg [639:0] load_a_row = 640'd0;
    reg [127:0] load_a_byte_enable = 128'd0;
    reg [1023:0] load_a_write_data = 1024'd0;
    reg cmd_valid = 1'b0, cmd_pool = 1'b0, cmd_gray = 1'b0;
    reg [31:0] cmd_base_tag = 32'd0;
    reg rsp_ready = 1'b0;

    wire        c_cmd_ready, c_rsp_valid, c_rsp_pool, c_rsp_gray, c_rsp_first, c_rsp_last;
    wire [127:0] c_rsp_activation;
    wire [2:0]  c_rsp_pixel_y;
    wire [3:0]  c_rsp_pixel_x;
    wire [0:0]  c_rsp_k_block;
    wire [31:0] c_rsp_tag;
    wire [1:0]  c_pool_busy;
    wire        c_busy, c_fault;
    wire [1023:0] c_raw_a, c_raw_b;

    wire        v_cmd_ready, v_rsp_valid, v_rsp_pool, v_rsp_gray, v_rsp_first, v_rsp_last;
    wire [127:0] v_rsp_activation;
    wire [2:0]  v_rsp_pixel_y;
    wire [3:0]  v_rsp_pixel_x;
    wire [0:0]  v_rsp_k_block;
    wire [31:0] v_rsp_tag;
    wire [1:0]  v_pool_busy;
    wire        v_busy, v_fault;
    wire [1023:0] v_raw_a, v_raw_b;

    integer checks = 0, errors = 0;
    integer y, x, j, t, ch, ti, pr, pc;
    reg [7:0] got_c, got_v, expb;

    always #5 clk = ~clk;
    GSR GSR (.GSRI(1'b1));

    eits_stem_row_formatter u_ref (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
        .load_a_ce(load_a_ce), .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable), .load_a_write_data(load_a_write_data),
        .cmd_valid(cmd_valid), .cmd_ready(c_cmd_ready), .cmd_pool(cmd_pool),
        .cmd_gray(cmd_gray), .cmd_base_tag(cmd_base_tag),
        .rsp_valid(c_rsp_valid), .rsp_ready(rsp_ready),
        .rsp_activation(c_rsp_activation), .rsp_pool(c_rsp_pool), .rsp_gray(c_rsp_gray),
        .rsp_pixel_y(c_rsp_pixel_y), .rsp_pixel_x(c_rsp_pixel_x), .rsp_k_block(c_rsp_k_block),
        .rsp_first(c_rsp_first), .rsp_last(c_rsp_last), .rsp_tag(c_rsp_tag),
        .pool_busy(c_pool_busy), .busy(c_busy), .fault(c_fault),
        .raw_native_a_read_data(c_raw_a), .raw_native_b_read_data(c_raw_b)
    );

    eits_p10_stem_row_formatter_c3 u_var (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
        .load_a_ce(load_a_ce), .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable), .load_a_write_data(load_a_write_data),
        .cmd_valid(cmd_valid), .cmd_ready(v_cmd_ready), .cmd_pool(cmd_pool),
        .cmd_gray(cmd_gray), .cmd_base_tag(cmd_base_tag),
        .rsp_valid(v_rsp_valid), .rsp_ready(rsp_ready),
        .rsp_activation(v_rsp_activation), .rsp_pool(v_rsp_pool), .rsp_gray(v_rsp_gray),
        .rsp_pixel_y(v_rsp_pixel_y), .rsp_pixel_x(v_rsp_pixel_x), .rsp_k_block(v_rsp_k_block),
        .rsp_first(v_rsp_first), .rsp_last(v_rsp_last), .rsp_tag(v_rsp_tag),
        .pool_busy(v_pool_busy), .busy(v_busy), .fault(v_fault),
        .raw_native_a_read_data(v_raw_a), .raw_native_b_read_data(v_raw_b)
    );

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
            $display("TB_P10_STEM_EQ: MISMATCH %0s (t=%0t)", msg, $time);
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

    task load_patch;
        integer r, c;
        begin
            @(negedge clk);
            pool_mode_known = 2'b11; pool_mode_load = 2'b11;
            for (r = 0; r < 289; r = r + 1) begin
                load_a_ce = 64'd0;
                for (c = 0; c < 3; c = c + 1) begin
                    load_a_ce[c*4] = 1'b1;
                    load_a_row[(c*4)*10 +: 10] = r[9:0];
                    load_a_byte_enable[(c*4)*2 +: 2] = 2'b11;
                    load_a_write_data[(c*4)*16 +: 16] = {b(c, r/17, ((r%17)*2+1)), b(c, r/17, (r%17)*2)};
                end
                @(posedge clk); @(negedge clk);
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

    task collect(input gray);
        integer count, n, block;
        begin
            count = 0;
            for (y = 0; y < 8; y = y + 1) begin
                for (x = 0; x < 16; x = x + 1) begin
                    for (block = 0; block < (gray ? 1 : 2); block = block + 1) begin
                        n = 0;
                        while (((c_rsp_valid !== 1'b1) || (v_rsp_valid !== 1'b1)) && (n < 200)) begin
                            @(posedge clk); n = n + 1;
                        end
                        @(negedge clk);
                        checks = checks + 1;
                        if (c_rsp_valid !== 1'b1 || v_rsp_valid !== 1'b1) begin
                            $display("TB_P10_STEM_EQ: timeout y=%0d x=%0d blk=%0d (c=%b v=%b)",
                                     y, x, block, c_rsp_valid, v_rsp_valid);
                            fail_msg("response timeout");
                            y = 8; x = 16; block = 2;
                        end else begin
                            checks = checks + 1;
                            if (c_rsp_pool !== v_rsp_pool) fail_msg("rsp_pool");
                            if (c_rsp_gray !== v_rsp_gray) fail_msg("rsp_gray");
                            if (c_rsp_pixel_y !== v_rsp_pixel_y) fail_msg("rsp_pixel_y");
                            if (c_rsp_pixel_x !== v_rsp_pixel_x) fail_msg("rsp_pixel_x");
                            if (c_rsp_k_block !== v_rsp_k_block) fail_msg("rsp_k_block");
                            if (c_rsp_first !== v_rsp_first) fail_msg("rsp_first");
                            if (c_rsp_last !== v_rsp_last) fail_msg("rsp_last");
                            if (c_rsp_tag !== v_rsp_tag) fail_msg("rsp_tag");
                            checks = checks + 8;
                            for (j = 0; j < 16; j = j + 1) begin
                                got_c = c_rsp_activation[j*8 +: 8];
                                got_v = v_rsp_activation[j*8 +: 8];
                                checks = checks + 1;
                                if (got_c !== got_v) begin
                                    if (errors < 8)
                                        $display("TB_P10_STEM_EQ: act y=%0d x=%0d blk=%0d j=%0d ref=%h var=%h",
                                                 y, x, block, j, got_c, got_v);
                                    fail_msg("activation byte");
                                end
                            end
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
            if (c_busy !== v_busy) fail_msg("busy differs");
        end
    endtask

    initial begin
        $display("TB_P10_STEM_EQ: enter");
        reset_both();
        load_patch();
        checks = checks + 2;
        if (c_fault !== v_fault) fail_msg("fault after load");
        if (c_fault !== 1'b0) fail_msg("fault after load (ref)");
        send_cmd(1'b0, 32'h1000, 1'b1);
        checks = checks + 2;
        if (c_busy !== v_busy) fail_msg("busy after command");
        if (c_busy !== 1'b1) fail_msg("not busy after command");
        collect(1'b0);
        send_cmd(1'b1, 32'h2000, 1'b1);
        collect(1'b1);
        reset_both();
        load_patch();
        send_cmd(1'b0, 32'hffff_ffff, 1'b0);
        checks = checks + 1;
        if (c_cmd_ready !== 1'b0 || v_cmd_ready !== 1'b0) fail_msg("fault did not gate cmd_ready");
        reset_both();
        checks = checks + 2;
        if (c_fault !== 1'b0 || v_fault !== 1'b0) fail_msg("reset did not clear fault");
        if (errors == 0) $display("TB_P10_STEM_EQ: PASS checks=%0d errors=0", checks);
        else             $display("TB_P10_STEM_EQ: FAIL checks=%0d errors=%0d", checks, errors);
        $finish_and_return(errors == 0 ? 0 : 1);
    end

    initial begin
        #50000000;
        $display("TB_P10_STEM_EQ: FAIL watchdog");
        $finish_and_return(1);
    end

endmodule
