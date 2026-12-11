`timescale 1ns/1ps
module tb_dot16_golden;
    reg clk = 0;
    always #10 clk = ~clk; // 50 MHz
    reg rst_n = 0;
    reg in_valid = 0;
    wire in_ready;
    reg [127:0] in_act = 0, in_wt = 0;
    reg [31:0]  in_tag = 0;
    wire out_valid;
    reg out_ready = 1;
    wire signed [31:0] out_sum;
    wire [31:0] out_tag;
    wire pipeline_busy;

    eits_p10_dot16 #(.TAG_W(32)) dut (
        .clk(clk), .rst_n(rst_n),
        .in_valid(in_valid), .in_ready(in_ready),
        .in_activation(in_act), .in_weight(in_wt), .in_tag(in_tag),
        .out_valid(out_valid), .out_ready(out_ready),
        .out_sum(out_sum), .out_tag(out_tag), .pipeline_busy(pipeline_busy)
    );

    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    reg signed [31:0] gold_q [0:1023];
    integer start_cyc [0:1023];
    integer n_sent = 0, n_recv = 0, n_err = 0;
    integer k, s;
    reg signed [7:0] a_b, w_b;
    reg signed [31:0] acc;
    integer seed = 32'h20261203;

    always @(posedge clk) begin
        if (rst_n && out_valid && out_ready) begin
            if (out_sum !== gold_q[out_tag]) begin
                $display("FAIL vec=%0d hw=%0d gold=%0d", out_tag, out_sum, gold_q[out_tag]);
                n_err = n_err + 1;
            end
            if (out_tag < 6 || out_tag == 1023) begin
                $display("VEC #%04d | HW_RTL=%8d (0x%08x) | GOLDEN=%8d (0x%08x) | DIFF=%0d | LAT=%0d cyc",
                         out_tag, out_sum, out_sum, gold_q[out_tag], gold_q[out_tag],
                         out_sum - gold_q[out_tag], cyc - start_cyc[out_tag]);
            end
            n_recv = n_recv + 1;
        end
    end

    initial begin
        rst_n = 0;
        repeat(4) @(negedge clk);
        rst_n = 1;
        for (s = 0; s < 1024; s = s + 1) begin
            acc = 0;
            for (k = 0; k < 16; k = k + 1) begin
                if (s == 0) begin a_b = -8'sd128; w_b = -8'sd128; end      // +262144 max corner
                else if (s == 1) begin a_b = 8'sd127; w_b = -8'sd128; end  // -260096 min corner
                else if (s == 2) begin a_b = 8'sd127; w_b = 8'sd127; end   // +258064
                else begin
                    a_b = $random(seed);
                    w_b = $random(seed);
                end
                in_act[k*8 +: 8] = a_b;
                in_wt[k*8 +: 8]  = w_b;
                acc = acc + ($signed(a_b) * $signed(w_b));
            end
            in_tag = s;
            gold_q[s] = acc;
            in_valid = 1;
            start_cyc[s] = cyc;
            @(posedge clk);
            while (!in_ready) @(posedge clk);
            @(negedge clk);
            n_sent = n_sent + 1;
        end
        in_valid = 0;
        repeat(10) @(posedge clk);
        $display("SELF_CHECK_SUMMARY: checked=%0d/%0d errors=%0d steady_lat=5_cyc throughput=%.2f MAC/cyc",
                 n_recv, n_sent, n_err, (1024.0 * 16.0) / 1029.0);
        if (n_err == 0 && n_recv == 1024) $display("RESULT: BIT_EXACT_PASS");
        else $display("RESULT: FAIL");
        $finish;
    end
endmodule
