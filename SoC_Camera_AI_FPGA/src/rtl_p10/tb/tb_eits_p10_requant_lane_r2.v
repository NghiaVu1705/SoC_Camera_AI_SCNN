`timescale 1ns/1ps
// CR-P0-03: RQ r2 TB. STALLS=0 (out_ready=1) and STALLS=1 (random out_ready).
module tb_eits_p10_requant_lane_r2;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    integer checks = 0, errors = 0;
    task check(input cond, input [255:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; $display("FAIL: %0s t=%0t", msg, $time); end
        end
    endtask

    reg in_valid;
    wire in_ready;
    reg signed [31:0] in_acc;
    reg [23:0] in_multiplier;
    reg [5:0] in_shift;
    reg in_relu;
    reg [31:0] in_tag;
    wire out_valid;
    reg out_ready;
    wire signed [7:0] out_value;
    wire out_error;
    wire [31:0] out_tag;
    wire signed [31:0] out_scaled32;
    wire out_scaled32_error;

    eits_p10_requant_lane_r2 #(.TAG_W(32)) u_dut (
        .clk(clk), .rst_n(rst_n),
        .in_valid(in_valid), .in_ready(in_ready),
        .in_acc(in_acc), .in_multiplier(in_multiplier),
        .in_shift(in_shift), .in_relu(in_relu), .in_tag(in_tag),
        .out_valid(out_valid), .out_ready(out_ready),
        .out_value(out_value), .out_error(out_error), .out_tag(out_tag),
        .out_scaled32(out_scaled32), .out_scaled32_error(out_scaled32_error)
    );

    reg stalls;
    always @(posedge clk) out_ready <= stalls ? (($random & 1) ? 1'b1 : 1'b0) : 1'b1;

    task golden(input signed [31:0] acc, input [23:0] mult, input [5:0] shift,
                input relu, output [7:0] val, output [31:0] scaled,
                output err, output sc_err);
        reg signed [63:0] p, r;
        reg [55:0] mag, q, rem, half, rm;
        reg sign, round, fits;
        begin
            p = acc * $signed({1'b0, mult});
            sign = (p < 0);
            mag = sign ? -p : p;
            if (shift > 6'd55) begin
                val = 8'd0; scaled = 32'd0; err = 1'b1; sc_err = 1'b1;
            end else begin
                q = mag >> shift;
                rem = mag & ((64'd1 << shift) - 64'd1);
                half = (shift == 0) ? 56'd0 : (64'd1 << (shift - 1));
                round = (shift != 0) && ((rem > half) || ((rem == half) && q[0]));
                rm = q + round;
                r = sign ? -$signed({8'b0, rm}) : $signed({8'b0, rm});
                fits = (r[63:32] == {32{r[31]}});
                err = 1'b0;
                scaled = fits ? r[31:0] : 32'd0;
                sc_err = !fits;
                if (relu && r < 0)       val = 8'd0;
                else if (r > 64'sd127)   val = 8'd127;
                else if (r < -64'sd128)  val = 8'h80;
                else                     val = r[7:0];
            end
        end
    endtask

    integer i, vec;
    reg [7:0] exp_v;
    reg [31:0] exp_s;
    reg exp_e, exp_se;
    reg [31:0] seed;

    task run_vectors(input integer n, input integer use_stalls);
        begin
            stalls = use_stalls;
            seed = 32'h1234_5678;
            for (vec = 0; vec < n; vec = vec + 1) begin
                @(negedge clk);
                seed = seed * 32'd1664525 + 32'd1013904223;
                in_acc = $signed(seed);
                in_multiplier = (seed >> 8) & 24'hFF_FFFF;
                in_shift = (seed >> 4) & 6'h3F;
                in_relu = seed[3];
                in_tag = vec;
                in_valid = 1;
                @(posedge clk);
                while (!in_ready) @(posedge clk);
                @(negedge clk);
                in_valid = 0;
                i = 0;
                while (!out_valid && i < 200) begin @(posedge clk); i = i + 1; end
                check(i < 200, "output valid");
                golden(in_acc, in_multiplier, in_shift, in_relu, exp_v, exp_s, exp_e, exp_se);
                check(out_value == exp_v, "r2 value");
                check(out_scaled32 == exp_s, "r2 scaled32");
                check(out_error == exp_e, "r2 error");
                check(out_scaled32_error == exp_se, "r2 scaled32 error");
                check(out_tag == vec[31:0], "r2 tag");
            end
        end
    endtask

    initial begin
        in_valid = 0; in_acc = 0; in_multiplier = 0; in_shift = 0;
        in_relu = 0; in_tag = 0; out_ready = 1; stalls = 0;
        repeat (5) @(posedge clk); rst_n = 1; repeat (5) @(posedge clk);
        run_vectors(100, 0);
        run_vectors(100, 1);
        // explicit shift error
        @(negedge clk);
        in_acc = 32'sd1; in_multiplier = 24'd1; in_shift = 6'd56; in_relu = 0;
        in_tag = 32'hFFFF_FFFF; in_valid = 1;
        @(posedge clk); while (!in_ready) @(posedge clk);
        @(negedge clk); in_valid = 0;
        i = 0; while (!out_valid && i < 200) begin @(posedge clk); i = i + 1; end
        check(out_error == 1'b1, "shift>55 error");
        check(out_scaled32_error == 1'b1, "shift>55 scaled error");
        repeat (5) @(posedge clk);
        $display("TB_P10_RQ_R2: %0s checks=%0d errors=%0d",
                 (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end
    initial begin #2_000_000; $display("TB_P10_RQ_R2: FAIL timeout checks=%0d errors=%0d", checks, errors+1); $finish; end
endmodule
