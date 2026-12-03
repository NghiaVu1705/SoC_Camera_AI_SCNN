// Self-checking unit TB for eits_requant_lane against scripts/requant_scalar_reference.py.
// Serial drive: one accepted vector per transaction, compare after 5 cycles.
`timescale 1ns/1ps
module tb_eits_requant_lane;
    localparam NMAX = 40000;
    reg clk = 0, rst_n = 0;
    reg in_valid = 0;
    wire in_ready;
    reg signed [31:0] in_acc = 0;
    reg [23:0] in_multiplier = 0;
    reg [5:0] in_shift = 0;
    reg in_relu = 0;
    reg [31:0] in_tag = 0;
    wire out_valid;
    reg out_ready = 1;
    wire signed [7:0] out_value;
    wire out_error;
    wire [31:0] out_tag;
    wire signed [31:0] out_scaled32;
    wire out_scaled32_error;

    reg [31:0] v_acc [0:NMAX-1];
    reg [23:0] v_mult [0:NMAX-1];
    reg [5:0] v_shift [0:NMAX-1];
    reg [0:0] v_relu [0:NMAX-1];
    reg [31:0] v_tag [0:NMAX-1];
    reg [7:0] v_val [0:NMAX-1];
    reg v_err [0:NMAX-1];
    reg [31:0] v_s32 [0:NMAX-1];
    reg v_s32e [0:NMAX-1];
    integer n = 0, i, fd, rc, errors = 0, checks = 0;
    integer seed;

    always #5 clk = ~clk;

    eits_requant_lane u (
        .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .in_ready(in_ready),
        .in_acc(in_acc), .in_multiplier(in_multiplier), .in_shift(in_shift),
        .in_relu(in_relu), .in_tag(in_tag), .out_valid(out_valid), .out_ready(out_ready),
        .out_value(out_value), .out_error(out_error), .out_tag(out_tag),
        .out_scaled32(out_scaled32), .out_scaled32_error(out_scaled32_error));

    initial begin
        if (!$value$plusargs("SEED=%d", seed)) seed = 1;
        fd = $fopen("vectors.hex", "r");
        if (fd == 0) begin $display("TB_REQUANT: FAIL cannot open vectors.hex"); $fatal(1); end
        while (!$feof(fd)) begin
            rc = $fscanf(fd, "%h %h %h %h %h %h %h %h %h\n",
                v_acc[n], v_mult[n], v_shift[n], v_relu[n], v_tag[n],
                v_val[n], v_err[n], v_s32[n], v_s32e[n]);
            if (rc == 9) n = n + 1;
        end
        $fclose(fd);
        if (n < 100) begin $display("TB_REQUANT: FAIL vectors=%0d", n); $fatal(1); end
        repeat (3) @(posedge clk);
        rst_n = 1;
        repeat (2) @(posedge clk);

        for (i = 0; i < n; i = i + 1) begin
            // drive one vector
            @(negedge clk);
            in_valid = 1; in_acc = v_acc[i]; in_multiplier = v_mult[i];
            in_shift = v_shift[i]; in_relu = v_relu[i]; in_tag = v_tag[i];
            @(posedge clk);
            while (!in_ready) @(posedge clk);
            @(negedge clk);
            in_valid = 0;
            // wait for the result (latency 5)
            while (!out_valid) @(posedge clk);
            @(negedge clk);
            checks = checks + 1;
            if (out_value !== v_val[i]) begin
                errors = errors + 1;
                $display("TB_REQUANT: MISMATCH i=%0d acc=%0d m=%0d sh=%0d relu=%0d value=%0d exp=%0d",
                         i, v_acc[i], v_mult[i], v_shift[i], v_relu[i], out_value, v_val[i]);
            end
            if (out_error !== v_err[i]) begin
                errors = errors + 1;
                $display("TB_REQUANT: MISMATCH i=%0d error=%0d exp=%0d", i, out_error, v_err[i]);
            end
            if (out_tag !== v_tag[i]) begin
                errors = errors + 1;
                $display("TB_REQUANT: MISMATCH i=%0d tag=%h exp=%h", i, out_tag, v_tag[i]);
            end
            if (out_scaled32 !== $signed(v_s32[i])) begin
                errors = errors + 1;
                $display("TB_REQUANT: MISMATCH i=%0d scaled32=%0d exp=%0d", i, out_scaled32, $signed(v_s32[i]));
            end
            if (out_scaled32_error !== v_s32e[i]) begin
                errors = errors + 1;
                $display("TB_REQUANT: MISMATCH i=%0d scaled32_error=%0d exp=%0d", i, out_scaled32_error, v_s32e[i]);
            end
            if (errors > 20) begin
                $display("TB_REQUANT: FAIL too many errors"); $fatal(1);
            end
        end
        // backpressure check: reset, then hold out_ready low from the start
        @(negedge clk); rst_n = 0; in_valid = 0; out_ready = 0;
        repeat (2) @(posedge clk); @(negedge clk); rst_n = 1;
        @(negedge clk); in_valid = 1; in_acc = 32'sd1000; in_multiplier = 24'd1;
        in_shift = 6'd0; in_relu = 0; in_tag = 32'hA5A5;
        @(posedge clk); while (!in_ready) @(posedge clk);
        @(negedge clk); in_valid = 0;
        repeat (7) @(posedge clk);
        checks = checks + 1;
        if (!out_valid || out_value !== 8'sd127) begin
            errors = errors + 1;
            $display("TB_REQUANT: MISMATCH backpressure value=%0d valid=%0d", out_value, out_valid);
        end
        @(negedge clk); out_ready = 1;
        @(posedge clk);
        if (errors == 0)
            $display("TB_REQUANT: PASS checks=%0d errors=0", checks);
        else
            $display("TB_REQUANT: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end

    initial begin
        #20000000;
        $display("TB_REQUANT: FAIL watchdog");
        $fatal(1);
    end
endmodule
