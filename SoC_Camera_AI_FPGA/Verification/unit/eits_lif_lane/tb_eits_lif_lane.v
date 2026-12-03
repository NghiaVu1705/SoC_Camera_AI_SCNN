// Self-checking unit TB for eits_lif_lane against scripts/lif_scalar_reference.py.
`timescale 1ns/1ps
module tb_eits_lif_lane;
    localparam NMAX = 40000;
    reg clk = 0, rst_n = 0;
    reg in_valid = 0;
    wire in_ready;
    reg in_state_valid = 0;
    reg signed [15:0] in_old_state = 0;
    reg signed [31:0] in_current = 0;
    reg [15:0] in_threshold = 0;
    reg [31:0] in_tag = 0;
    wire out_valid;
    reg out_ready = 1;
    wire signed [15:0] out_state;
    wire out_spike, out_saturated, out_error;
    wire [31:0] out_tag;

    reg [0:0] v_sv [0:NMAX-1];
    reg [15:0] v_old [0:NMAX-1];
    reg [31:0] v_cur [0:NMAX-1];
    reg [15:0] v_thr [0:NMAX-1];
    reg [31:0] v_tag [0:NMAX-1];
    reg [15:0] v_state [0:NMAX-1];
    reg v_spike [0:NMAX-1], v_sat [0:NMAX-1], v_err [0:NMAX-1];
    integer n = 0, i, fd, rc, errors = 0, checks = 0;

    always #5 clk = ~clk;

    eits_lif_lane u (
        .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .in_ready(in_ready),
        .in_state_valid(in_state_valid), .in_old_state(in_old_state),
        .in_current(in_current), .in_threshold(in_threshold), .in_tag(in_tag),
        .out_valid(out_valid), .out_ready(out_ready), .out_state(out_state),
        .out_spike(out_spike), .out_saturated(out_saturated), .out_error(out_error),
        .out_tag(out_tag));

    initial begin
        fd = $fopen("vectors.hex", "r");
        if (fd == 0) begin $display("TB_LIF: FAIL cannot open vectors.hex"); $fatal(1); end
        while (!$feof(fd)) begin
            rc = $fscanf(fd, "%h %h %h %h %h %h %h %h %h\n",
                v_sv[n], v_old[n], v_cur[n], v_thr[n], v_tag[n],
                v_state[n], v_spike[n], v_sat[n], v_err[n]);
            if (rc == 9) n = n + 1;
        end
        $fclose(fd);
        if (n < 100) begin $display("TB_LIF: FAIL vectors=%0d", n); $fatal(1); end
        repeat (3) @(posedge clk);
        rst_n = 1;
        repeat (2) @(posedge clk);

        for (i = 0; i < n; i = i + 1) begin
            @(negedge clk);
            in_valid = 1; in_state_valid = v_sv[i]; in_old_state = v_old[i];
            in_current = v_cur[i]; in_threshold = v_thr[i]; in_tag = v_tag[i];
            @(posedge clk); while (!in_ready) @(posedge clk);
            @(negedge clk); in_valid = 0;
            while (!out_valid) @(posedge clk);
            @(negedge clk);
            checks = checks + 1;
            if (out_state !== $signed(v_state[i])) begin
                errors = errors + 1;
                $display("TB_LIF: MISMATCH i=%0d state=%0d exp=%0d", i, out_state, $signed(v_state[i]));
            end
            if (out_spike !== v_spike[i]) begin errors = errors + 1;
                $display("TB_LIF: MISMATCH i=%0d spike=%0d exp=%0d", i, out_spike, v_spike[i]); end
            if (out_saturated !== v_sat[i]) begin errors = errors + 1;
                $display("TB_LIF: MISMATCH i=%0d sat=%0d exp=%0d", i, out_saturated, v_sat[i]); end
            if (out_error !== v_err[i]) begin errors = errors + 1;
                $display("TB_LIF: MISMATCH i=%0d error=%0d exp=%0d", i, out_error, v_err[i]); end
            if (out_tag !== v_tag[i]) begin errors = errors + 1;
                $display("TB_LIF: MISMATCH i=%0d tag=%h exp=%h", i, out_tag, v_tag[i]); end
            if (errors > 20) begin $display("TB_LIF: FAIL too many errors"); $fatal(1); end
        end
        // backpressure: reset, then hold out_ready low from the start
        @(negedge clk); rst_n = 0; in_valid = 0; out_ready = 0;
        repeat (2) @(posedge clk); @(negedge clk); rst_n = 1;
        @(negedge clk); in_valid = 1; in_state_valid = 1; in_old_state = 15'sd1000;
        in_current = 32'sd0; in_threshold = 16'd2000; in_tag = 32'h5A5A;
        @(posedge clk); while (!in_ready) @(posedge clk);
        @(negedge clk); in_valid = 0;
        repeat (5) @(posedge clk);
        checks = checks + 1;
        if (!out_valid || out_state !== 16'sd875) begin
            errors = errors + 1;
            $display("TB_LIF: MISMATCH backpressure state=%0d valid=%0d", out_state, out_valid);
        end
        @(negedge clk); out_ready = 1; @(posedge clk);
        if (errors == 0) $display("TB_LIF: PASS checks=%0d errors=0", checks);
        else $display("TB_LIF: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #20000000; $display("TB_LIF: FAIL watchdog"); $fatal(1); end
endmodule
