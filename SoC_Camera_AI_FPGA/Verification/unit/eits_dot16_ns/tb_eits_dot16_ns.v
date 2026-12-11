// Self-checking TB for the no-stall dot16 variant eits_dot16_ns.
// STALLS=0: bit-exact against an independent 16-term signed-product model with
//           out_ready=1 every cycle (the V0 slice contract).
// STALLS=1: documents the known limitation: the variant ignores out_ready, so a
//           result presented while out_ready=0 is not retained; the TB asserts the
//           documented loss instead of pretending the variant is stall-safe.
`timescale 1ns/1ps
module tb_eits_dot16_ns;
    parameter STALLS = 0;
    localparam N = 96;
    reg clk = 0, rst_n = 0;
    reg in_valid = 0, out_ready = 1;
    reg [127:0] in_activation = 0, in_weight = 0;
    reg [31:0] in_tag = 0;
    wire in_ready, out_valid, pipeline_busy;
    wire signed [31:0] out_sum;
    wire [31:0] out_tag;
    integer checks = 0, errors = 0;
    integer i, j, seed = 32'h1357_9bdf;
    reg signed [31:0] exp_sum [0:N-1];
    reg [31:0] exp_tag [0:N-1];
    integer got, sent;

    always #5 clk = ~clk;

    function signed [31:0] model_sum(input [127:0] a, input [127:0] w);
        integer t;
        reg signed [31:0] s;
        begin
            s = 0;
            for (t = 0; t < 16; t = t + 1)
                s = s + $signed(a[t*8 +: 8]) * $signed(w[t*8 +: 8]);
            model_sum = s;
        end
    endfunction

    eits_dot16 u_dut (
        .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .in_ready(in_ready),
        .in_activation(in_activation), .in_weight(in_weight), .in_tag(in_tag),
        .out_valid(out_valid), .out_ready(out_ready), .out_sum(out_sum),
        .out_tag(out_tag), .pipeline_busy(pipeline_busy)
    );

    task reset_dut;
        begin
            @(negedge clk); rst_n = 0; in_valid = 0; out_ready = 1;
            repeat (2) @(posedge clk);
            @(negedge clk); rst_n = 1;
            repeat (2) @(posedge clk);
        end
    endtask

    // compare the presented output against the next model entry
    task compare_out;
        begin
            checks = checks + 1;
            if (out_valid !== 1'b1) begin errors = errors + 1;
                $display("TB_DOT16_NS: MISMATCH missing output got=%0d sent=%0d", got, sent); end
            else begin
                if (out_sum !== exp_sum[got]) begin errors = errors + 1;
                    $display("TB_DOT16_NS: MISMATCH sum[%0d]=%0d exp=%0d", got, out_sum, exp_sum[got]); end
                if (out_tag !== exp_tag[got]) begin errors = errors + 1;
                    $display("TB_DOT16_NS: MISMATCH tag[%0d]=%h exp=%h", got, out_tag, exp_tag[got]); end
            end
            got = got + 1;
        end
    endtask

    initial begin
        // corner: 16 * (-128 * -128) = 262144
        reset_dut(); got = 0; sent = 0;
        @(negedge clk);
        in_valid = 1; in_activation = {16{8'sh80}}; in_weight = {16{8'sh80}};
        in_tag = 32'hA000_0001;
        exp_sum[0] = 32'sd262144; exp_tag[0] = 32'hA000_0001; sent = 1;
        @(posedge clk);
        @(negedge clk); in_valid = 0;
        repeat (5) @(posedge clk);
        compare_out();
        @(posedge clk);

        if (STALLS == 0) begin
            // streaming: one new beat every cycle, out_ready=1; latency 5
            reset_dut(); got = 0; sent = 0;
            for (i = 0; i < N; i = i + 1) begin
                @(negedge clk);
                in_valid = 1;
                for (j = 0; j < 16; j = j + 1) begin
                    seed = seed * 32'd1103515245 + 32'd12345;
                    in_activation[j*8 +: 8] = seed[7:0];
                    seed = seed * 32'd1103515245 + 32'd12345;
                    in_weight[j*8 +: 8] = seed[7:0];
                end
                seed = seed * 32'd1103515245 + 32'd12345;
                in_tag = seed;
                exp_sum[sent] = model_sum(in_activation, in_weight);
                exp_tag[sent] = in_tag;
                sent = sent + 1;
                checks = checks + 1;
                if (in_ready !== 1'b1) begin errors = errors + 1;
                    $display("TB_DOT16_NS: MISMATCH in_ready=0 at %0d", i); end
                @(posedge clk);
                if (i >= 5) compare_out();
            end
            @(negedge clk); in_valid = 0;
            while (got < sent) begin
                @(posedge clk);
                compare_out();
            end
            @(posedge clk);
            checks = checks + 1;
            if (pipeline_busy !== 1'b0) begin errors = errors + 1;
                $display("TB_DOT16_NS: MISMATCH pipeline not drained"); end
        end else begin
            // known limitation: result at out_ready=0 is not retained
            reset_dut();
            @(negedge clk);
            in_valid = 1; in_activation = {16{8'sd3}}; in_weight = {16{8'sd4}};
            in_tag = 32'hB000_0001;
            @(posedge clk);                      // edge 0: accept
            @(negedge clk); in_valid = 0;
            repeat (4) @(posedge clk);           // edges 1..4
            @(negedge clk); out_ready = 0;       // block the receiver
            @(posedge clk);                      // edge 5: result presented
            checks = checks + 1;
            if (out_valid !== 1'b1) begin errors = errors + 1;
                $display("TB_DOT16_NS: MISMATCH expected result at stall, v=%b", out_valid); end
            checks = checks + 1;
            if (out_sum !== 32'sd192 || out_tag !== 32'hB000_0001) begin
                errors = errors + 1;
                $display("TB_DOT16_NS: MISMATCH presented value=%0d tag=%h", out_sum, out_tag);
            end
            checks = checks + 1;
            if (in_ready !== 1'b1) begin errors = errors + 1;
                $display("TB_DOT16_NS: MISMATCH known-limit in_ready=%b", in_ready); end
            @(posedge clk);                      // edge 6: no hold, result dropped
            checks = checks + 1;
            if (out_valid !== 1'b0) begin errors = errors + 1;
                $display("TB_DOT16_NS: MISMATCH known-limit result retained"); end
            @(negedge clk); out_ready = 1;
            repeat (6) @(posedge clk);
            $display("TB_DOT16_NS: KNOWN_LIMIT STALLS=1 variant ignores out_ready; canonical eits_dot16 holds");
        end

        // reset clears validity; data path is free-running by design
        reset_dut();
        checks = checks + 1;
        if (out_valid !== 1'b0 || pipeline_busy !== 1'b0) begin errors = errors + 1;
            $display("TB_DOT16_NS: MISMATCH reset v=%b busy=%b", out_valid, pipeline_busy); end

        if (errors == 0) $display("TB_DOT16_NS: PASS checks=%0d errors=0", checks);
        else $display("TB_DOT16_NS: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #2000000; $display("TB_DOT16_NS: FAIL watchdog"); $fatal(1); end
endmodule
