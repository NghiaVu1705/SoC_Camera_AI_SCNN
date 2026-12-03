// Self-checking unit TB for eits_dot16: signed 16-term dot, latency 5, global stall.
`timescale 1ns/1ps
module tb_eits_dot16;
    reg clk = 0, rst_n = 0;
    reg in_valid = 0;
    wire in_ready;
    reg [127:0] in_activation = 0, in_weight = 0;
    reg [31:0] in_tag = 0;
    wire out_valid;
    reg out_ready = 1;
    wire signed [31:0] out_sum;
    wire [31:0] out_tag;
    wire pipeline_busy;
    integer i, j, k, errors = 0, checks = 0, seed, latency;
    integer exp_sum;
    reg [31:0] exp_tag;
    reg [127:0] act, wgt;
    reg [31:0] hold_sum, hold_tag;

    always #5 clk = ~clk;

    eits_dot16 u (
        .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .in_ready(in_ready),
        .in_activation(in_activation), .in_weight(in_weight), .in_tag(in_tag),
        .out_valid(out_valid), .out_ready(out_ready), .out_sum(out_sum),
        .out_tag(out_tag), .pipeline_busy(pipeline_busy));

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
            @(negedge clk); rst_n = 0; in_valid = 0; out_ready = 1;
            repeat (2) @(posedge clk);
            @(negedge clk); rst_n = 1;
        end
    endtask

    initial begin
        if (!$value$plusargs("SEED=%d", seed)) seed = 7;
        reset_dut();
        // directed patterns
        for (i = 0; i < 8; i = i + 1) begin
            act = 128'd0; wgt = 128'd0;
            for (j = 0; j < 16; j = j + 1) begin
                act[j*8 +: 8] = (i == 0) ? 8'h80 : (i == 1) ? 8'h7f : $random(seed);
                wgt[j*8 +: 8] = (i == 0) ? 8'h80 : (i == 1) ? 8'h7f : $random(seed);
            end
            @(negedge clk); in_valid = 1; in_activation = act; in_weight = wgt; in_tag = i;
            @(posedge clk); while (!in_ready) @(posedge clk);
            @(negedge clk); in_valid = 0;
            latency = 0;
            while (!out_valid) begin @(posedge clk); latency = latency + 1; end
            checks = checks + 1;
            if (latency != 5) begin errors = errors + 1;
                $display("TB_DOT16: MISMATCH latency=%0d exp=5", latency); end
            if (out_sum !== dot_ref(act, wgt)) begin errors = errors + 1;
                $display("TB_DOT16: MISMATCH sum=%0d exp=%0d", out_sum, dot_ref(act, wgt)); end
            if (out_tag !== i) begin errors = errors + 1;
                $display("TB_DOT16: MISMATCH tag=%h exp=%h", out_tag, i); end
            if (out_ready) @(posedge clk);
        end
        // random stream with random stalls
        for (i = 0; i < 5000; i = i + 1) begin
            act = {16{$random(seed)}};
            wgt = {16{$random(seed)}};
            exp_sum = dot_ref(act, wgt);
            exp_tag = i;
            out_ready = 1;
            @(negedge clk); in_valid = 1; in_activation = act; in_weight = wgt; in_tag = exp_tag;
            @(posedge clk);
            while (!in_ready) @(posedge clk);
            @(negedge clk); in_valid = 0;
            while (!out_valid) @(posedge clk);
            checks = checks + 1;
            if (out_sum !== exp_sum) begin errors = errors + 1;
                $display("TB_DOT16: MISMATCH i=%0d sum=%0d exp=%0d", i, out_sum, exp_sum); end
            if (out_tag !== exp_tag) begin errors = errors + 1;
                $display("TB_DOT16: MISMATCH i=%0d tag=%h exp=%h", i, out_tag, exp_tag); end
            @(posedge clk);
            if (errors > 10) begin $display("TB_DOT16: FAIL too many errors"); $fatal(1); end
        end
        // stall holding: reset, then hold out_ready low from the start
        @(negedge clk); rst_n = 0; in_valid = 0; out_ready = 0;
        repeat (2) @(posedge clk); @(negedge clk); rst_n = 1;
        @(negedge clk); in_valid = 1; act = 128'h01010101010101010101010101010101;
        wgt = 128'h01010101010101010101010101010101; in_tag = 32'hDEAD;
        @(posedge clk); while (!in_ready) @(posedge clk);
        @(negedge clk); in_valid = 0;
        repeat (7) @(posedge clk);
        hold_sum = out_sum; hold_tag = out_tag;
        checks = checks + 1;
        if (!out_valid || out_sum !== hold_sum || out_tag !== hold_tag || in_ready !== 0) begin
            errors = errors + 1;
            $display("TB_DOT16: MISMATCH stall valid=%0d in_ready=%0d", out_valid, in_ready);
        end
        @(negedge clk); out_ready = 1;
        @(posedge clk);
        // throughput: 20 back-to-back accepted beats, out_ready=1
        begin : thr
            integer cnt;
            cnt = 0;
            @(negedge clk); in_valid = 1; in_activation = 128'h02020202020202020202020202020202;
            in_weight = 128'h03030303030303030303030303030303; in_tag = 0;
            for (i = 0; i < 30; i = i + 1) begin
                @(posedge clk);
                if (in_ready) begin cnt = cnt + 1; in_tag = cnt; end
            end
            @(negedge clk); in_valid = 0;
            checks = checks + 1;
            if (cnt < 20) begin errors = errors + 1;
                $display("TB_DOT16: MISMATCH throughput accepted=%0d exp>=20", cnt); end
            repeat (6) @(posedge clk);
        end
        if (errors == 0) $display("TB_DOT16: PASS checks=%0d errors=0", checks);
        else $display("TB_DOT16: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #10000000; $display("TB_DOT16: FAIL watchdog"); $fatal(1); end
endmodule
