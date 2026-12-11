// Self-checking unit TB for eits_mac_pe: SIMD16 chains, context, 33-bit add,
// overflow, sequence errors, 65-block limit, tag checks.
`timescale 1ns/1ps
module tb_eits_mac_pe;
    reg clk = 0, rst_n = 0;
    reg ctx_valid = 0;
    wire ctx_ready;
    reg signed [31:0] ctx_bias = 0;
    reg in_valid = 0;
    wire in_ready;
    reg [127:0] in_activation = 0, in_weight = 0;
    reg in_first = 0, in_last = 0;
    reg [31:0] in_tag = 0;
    wire out_valid;
    reg out_ready = 1;
    wire signed [31:0] out_acc;
    wire out_error;
    wire [31:0] out_tag;
    wire busy, input_context_loaded, input_waiting_result_ack;
    integer i, j, l, errors = 0, checks = 0, seed;
    integer exp_acc, dot, total64;
    reg [31:0] e_acc;
    reg e_err;
    reg [31:0] e_tag;

    always #5 clk = ~clk;

    eits_mac_pe u (
        .clk(clk), .rst_n(rst_n), .ctx_valid(ctx_valid), .ctx_ready(ctx_ready),
        .ctx_bias(ctx_bias), .in_valid(in_valid), .in_ready(in_ready),
        .in_activation(in_activation), .in_weight(in_weight), .in_first(in_first),
        .in_last(in_last), .in_tag(in_tag), .out_valid(out_valid), .out_ready(out_ready),
        .out_acc(out_acc), .out_error(out_error), .out_tag(out_tag), .busy(busy),
        .input_context_loaded(input_context_loaded),
        .input_waiting_result_ack(input_waiting_result_ack));

    function integer dot_ref(input [127:0] a, input [127:0] b);
        integer t, q;
        begin
            t = 0;
            for (q = 0; q < 16; q = q + 1)
                t = t + $signed(a[q*8 +: 8]) * $signed(b[q*8 +: 8]);
            dot_ref = t;
        end
    endfunction

    task reset_dut;
        begin
            @(negedge clk); rst_n = 0; ctx_valid = 0; in_valid = 0; out_ready = 1;
            repeat (2) @(posedge clk); @(negedge clk); rst_n = 1; repeat (2) @(posedge clk);
        end
    endtask

    task load_ctx(input signed [31:0] bias);
        begin
            @(negedge clk); ctx_valid = 1; ctx_bias = bias;
            @(posedge clk); while (!ctx_ready) @(posedge clk);
            @(negedge clk); ctx_valid = 0;
            @(posedge clk);
        end
    endtask

    task run_chain(input signed [31:0] bias, input integer nblocks, input integer tagbase,
                   input bad_sequence, input bad_tag);
        integer k;
        reg [127:0] act, wgt;
        reg [31:0] tag;
        begin
            exp_acc = bias; e_err = (nblocks > 64); e_tag = tagbase;
            load_ctx(bias);
            for (k = 0; k < nblocks; k = k + 1) begin
                act = {16{$random(seed)}};
                wgt = {16{$random(seed)}};
                dot = dot_ref(act, wgt);
                if (k == 0) begin
                    total64 = bias + dot;
                    if (bad_sequence) begin e_acc = dot; e_err = 1; end
                    else begin e_acc = total64[31:0]; e_err = ((total64 > 2147483647) || (total64 < -2147483648)) || (nblocks > 64); end
                end else begin
                    total64 = exp_acc + dot;
                    e_acc = total64[31:0];
                    if (total64 > 2147483647 || total64 < -2147483648) e_err = 1;
                    if (nblocks > 64) e_err = 1;
                end
                exp_acc = e_acc;
                if (bad_tag && k == 1) tag = tagbase + 7; else tag = tagbase;
                if (bad_tag && k == 1) e_tag = tagbase + 7;
                @(negedge clk);
                in_valid = 1; in_activation = act; in_weight = wgt;
                in_first = (k == 0); in_last = (k == nblocks - 1);
                in_tag = tag; in_first = (k == 0);
                if (bad_sequence && k == 0) in_first = 1;
                @(posedge clk); while (!in_ready) @(posedge clk);
                @(negedge clk); in_valid = 0;
                if (bad_tag && k == 1) e_err = 1;
            end
            while (!out_valid) @(posedge clk);
            @(negedge clk);
            checks = checks + 1;
            if (out_acc !== e_acc) begin errors = errors + 1;
                $display("TB_MAC: MISMATCH n=%0d acc=%0d exp=%0d", nblocks, out_acc, e_acc); end
            if (out_error !== e_err) begin errors = errors + 1;
                $display("TB_MAC: MISMATCH n=%0d error=%0d exp=%0d", nblocks, out_error, e_err); end
            if (out_tag !== e_tag[31:0]) begin errors = errors + 1;
                $display("TB_MAC: MISMATCH n=%0d tag=%h exp=%h", nblocks, out_tag, e_tag); end
            @(posedge clk);
        end
    endtask

    initial begin
        if (!$value$plusargs("SEED=%d", seed)) seed = 17;
        reset_dut();
        // 1 block, 2 blocks, random chains
        run_chain(32'sd0, 1, 32'h100, 0, 0);
        run_chain(32'sd1000, 2, 32'h101, 0, 0);
        run_chain(-32'sd500, 7, 32'h102, 0, 0);
        for (i = 0; i < 40; i = i + 1)
            run_chain($random(seed), (($random(seed) & 7) + 1), i, 0, 0);
        // overflow: bias max + positive dot
        reset_dut();
        load_ctx(32'sh7fffffff);
        in_activation = 128'h7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f;
        in_weight = 128'h7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f;
        in_first = 1; in_last = 1; in_tag = 32'h201;
        @(negedge clk); in_valid = 1;
        @(posedge clk); while (!in_ready) @(posedge clk);
        @(negedge clk); in_valid = 0;
        while (!out_valid) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        total64 = 32'sh7fffffff + 16 * 127 * 127;
        if (!out_error || out_acc !== total64[31:0]) begin errors = errors + 1;
            $display("TB_MAC: MISMATCH overflow acc=%h err=%0d exp=%h", out_acc, out_error, total64[31:0]); end
        @(posedge clk);
        // sequence: first=0 without an active chain
        reset_dut();
        load_ctx(32'sd0);
        @(negedge clk); in_valid = 1; in_first = 0; in_last = 1;
        in_activation = 128'd0; in_weight = 128'd0; in_tag = 32'h301;
        @(posedge clk); while (!in_ready) @(posedge clk);
        @(negedge clk); in_valid = 0;
        while (!out_valid) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (!out_error) begin errors = errors + 1; $display("TB_MAC: MISMATCH sequence no error"); end
        @(posedge clk);
        // tag mismatch on the second block
        reset_dut();
        run_chain(32'sd0, 2, 32'h400, 0, 1);
        // 65 blocks must flag error on the final output
        reset_dut();
        run_chain(32'sd0, 65, 32'h500, 0, 0);
        // context ready is low while a chain is in flight
        reset_dut();
        load_ctx(32'sd1);
        @(negedge clk); in_valid = 1; in_first = 1; in_last = 0; in_tag = 32'h600;
        in_activation = 128'd0; in_weight = 128'd0;
        @(posedge clk); while (!in_ready) @(posedge clk);
        @(negedge clk); in_valid = 0;
        checks = checks + 1;
        if (ctx_ready !== 0) begin errors = errors + 1;
            $display("TB_MAC: MISMATCH ctx_ready while busy"); end
        repeat (8) @(posedge clk);
        if (errors == 0) $display("TB_MAC: PASS checks=%0d errors=0", checks);
        else $display("TB_MAC: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #20000000; $display("TB_MAC: FAIL watchdog"); $fatal(1); end
endmodule
