// Self-checking TB for the AR4+NS requant variant eits_requant_lane_ar4_ns.
// STALLS=0: bit-exact RNE model (exact 64-bit accumulator) with out_ready=1.
// STALLS=1: documents the known limitation (no stall network): out_ready is
//           ignored, so a held result is not retained. The TB asserts the
//           documented loss rather than claiming stall safety.
`timescale 1ns/1ps
module tb_eits_requant_ar4_ns;
    parameter STALLS = 0;
    localparam N = 120;
    reg clk = 0, rst_n = 0;
    reg in_valid = 0, out_ready = 1;
    reg signed [31:0] in_acc = 0;
    reg [23:0] in_multiplier = 0;
    reg [5:0] in_shift = 0;
    reg in_relu = 0;
    reg [31:0] in_tag = 0;
    wire in_ready, out_valid, out_error, out_scaled32_error;
    wire signed [7:0] out_value;
    wire [31:0] out_tag;
    wire signed [31:0] out_scaled32;
    integer checks = 0, errors = 0, i, seed = 32'h0bad_f00d;
    reg [7:0] exp_val [0:N-1];
    reg exp_err [0:N-1];
    reg signed [31:0] exp_s32 [0:N-1];
    reg exp_s32e [0:N-1];
    reg [31:0] exp_tag [0:N-1];
    integer got, sent;

    always #5 clk = ~clk;

    function [7:0] ref_value(input signed [31:0] acc, input [23:0] m,
                             input [5:0] sh, input relu);
        reg signed [63:0] p, mag, q, r, h, rounded;
        begin
            p = acc * $signed({1'b0, m});
            if (sh > 55) ref_value = 8'd0;
            else begin
                if (sh == 0) rounded = p;
                else begin
                    mag = (p < 0) ? -p : p;
                    q = mag >> sh;
                    r = mag & ((64'd1 << sh) - 1);
                    h = 64'd1 << (sh - 1);
                    if (r > h || (r == h && q[0])) q = q + 1;
                    rounded = (p < 0) ? -q : q;
                end
                if (relu && rounded < 0) ref_value = 8'd0;
                else if (rounded > 127) ref_value = 8'd127;
                else if (rounded < -128) ref_value = 8'h80;
                else ref_value = rounded[7:0];
            end
        end
    endfunction

    task ref_scaled(input signed [31:0] acc, input [23:0] m, input [5:0] sh,
                    output signed [31:0] s32, output s32e);
        reg signed [63:0] p, mag, q, r, h, rounded;
        begin
            p = acc * $signed({1'b0, m});
            s32 = 0; s32e = 1;
            if (sh <= 55) begin
                if (sh == 0) rounded = p;
                else begin
                    mag = (p < 0) ? -p : p;
                    q = mag >> sh;
                    r = mag & ((64'd1 << sh) - 1);
                    h = 64'd1 << (sh - 1);
                    if (r > h || (r == h && q[0])) q = q + 1;
                    rounded = (p < 0) ? -q : q;
                end
                if (rounded >= -2147483648 && rounded <= 2147483647) begin
                    s32 = rounded[31:0]; s32e = 0;
                end
            end
        end
    endtask

    eits_requant_lane u_dut (
        .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .in_ready(in_ready),
        .in_acc(in_acc), .in_multiplier(in_multiplier), .in_shift(in_shift),
        .in_relu(in_relu), .in_tag(in_tag), .out_valid(out_valid),
        .out_ready(out_ready), .out_value(out_value), .out_error(out_error),
        .out_tag(out_tag), .out_scaled32(out_scaled32),
        .out_scaled32_error(out_scaled32_error)
    );

    task reset_dut;
        begin
            @(negedge clk); rst_n = 0; in_valid = 0; out_ready = 1;
            repeat (2) @(posedge clk);
            @(negedge clk); rst_n = 1;
            repeat (2) @(posedge clk);
        end
    endtask

    task capture_expected;
        reg signed [31:0] s32;
        reg s32e;
        begin
            exp_val[sent] = ref_value(in_acc, in_multiplier, in_shift, in_relu);
            exp_err[sent] = (in_shift > 6'd55);
            ref_scaled(in_acc, in_multiplier, in_shift, s32, s32e);
            exp_s32[sent] = s32; exp_s32e[sent] = s32e;
            exp_tag[sent] = in_tag;
            sent = sent + 1;
        end
    endtask

    task compare_out;
        begin
            checks = checks + 1;
            if (out_valid !== 1'b1) begin errors = errors + 1;
                $display("TB_REQUANT_AR4_NS: MISMATCH missing output got=%0d sent=%0d", got, sent); end
            else begin
                if (out_value !== exp_val[got]) begin errors = errors + 1;
                    $display("TB_REQUANT_AR4_NS: MISMATCH value[%0d]=%0d exp=%0d", got, out_value, exp_val[got]); end
                if (out_error !== exp_err[got]) begin errors = errors + 1;
                    $display("TB_REQUANT_AR4_NS: MISMATCH error[%0d]=%b exp=%b", got, out_error, exp_err[got]); end
                if (out_tag !== exp_tag[got]) begin errors = errors + 1;
                    $display("TB_REQUANT_AR4_NS: MISMATCH tag[%0d]=%h exp=%h", got, out_tag, exp_tag[got]); end
                if (out_scaled32 !== exp_s32[got]) begin errors = errors + 1;
                    $display("TB_REQUANT_AR4_NS: MISMATCH scaled32[%0d]=%0d exp=%0d", got, out_scaled32, exp_s32[got]); end
                if (out_scaled32_error !== exp_s32e[got]) begin errors = errors + 1;
                    $display("TB_REQUANT_AR4_NS: MISMATCH s32err[%0d]=%b exp=%b", got, out_scaled32_error, exp_s32e[got]); end
            end
            got = got + 1;
        end
    endtask

    initial begin
        reset_dut(); got = 0; sent = 0;
        if (STALLS == 0) begin
            // corpus: full shift range incl. error shifts, both signs, ReLU,
            // S32 overflow of the scaled value, ties and near-half cases
            for (i = 0; i < N; i = i + 1) begin
                @(negedge clk);
                in_valid = 1;
                seed = seed * 32'd1103515245 + 32'd12345;
                in_acc = seed;
                seed = seed * 32'd1103515245 + 32'd12345;
                in_multiplier = (i % 7 == 0) ? 24'hffffff : (i % 5 == 0) ? 24'd1 : seed[23:0];
                in_shift = (i < 64) ? i[5:0] : 6'd0;
                in_relu = seed[24];
                in_tag = 32'hC000_0000 + i;
                if (i % 11 == 0) begin
                    // exact ties: acc = 3, mult = 1 << (shift-1), shift >= 1
                    if (in_shift == 0) in_shift = 6'd4;
                    in_acc = 32'sd3; in_multiplier = 24'd1 << (in_shift - 1);
                end
                if (i % 13 == 0) begin
                    // scaled32 overflow: acc*mult rounds above S32
                    in_shift = 6'd4; in_acc = 32'sh7fffffff; in_multiplier = 24'hffffff;
                end
                capture_expected();
                checks = checks + 1;
                if (in_ready !== 1'b1) begin errors = errors + 1;
                    $display("TB_REQUANT_AR4_NS: MISMATCH in_ready=0 at %0d", i); end
                @(posedge clk);
                if (i >= 5) compare_out();
            end
            @(negedge clk); in_valid = 0;
            while (got < sent) begin
                @(posedge clk);
                compare_out();
            end
        end else begin
            // known limitation: out_ready is ignored
            @(negedge clk);
            in_valid = 1; in_acc = 32'sd100; in_multiplier = 24'd2;
            in_shift = 6'd1; in_relu = 0; in_tag = 32'hD000_0001;
            @(posedge clk);                      // edge 0: accept
            @(negedge clk); in_valid = 0;
            repeat (4) @(posedge clk);           // edges 1..4
            @(negedge clk); out_ready = 0;
            @(posedge clk);                      // edge 5: result presented
            checks = checks + 1;
            if (out_valid !== 1'b1) begin errors = errors + 1;
                $display("TB_REQUANT_AR4_NS: MISMATCH expected result at stall"); end
            checks = checks + 1;
            if (out_value !== 8'sd100 || out_tag !== 32'hD000_0001) begin
                errors = errors + 1;
                $display("TB_REQUANT_AR4_NS: MISMATCH presented value=%0d tag=%h", out_value, out_tag);
            end
            checks = checks + 1;
            if (in_ready !== 1'b1) begin errors = errors + 1;
                $display("TB_REQUANT_AR4_NS: MISMATCH known-limit in_ready=%b", in_ready); end
            @(posedge clk);                      // edge 6: no hold, result dropped
            checks = checks + 1;
            if (out_valid !== 1'b0) begin errors = errors + 1;
                $display("TB_REQUANT_AR4_NS: MISMATCH known-limit result retained"); end
            @(negedge clk); out_ready = 1;
            repeat (6) @(posedge clk);
            $display("TB_REQUANT_AR4_NS: KNOWN_LIMIT STALLS=1 variant ignores out_ready; canonical eits_requant_lane holds");
        end

        reset_dut();
        checks = checks + 1;
        if (out_valid !== 1'b0) begin errors = errors + 1;
            $display("TB_REQUANT_AR4_NS: MISMATCH reset out_valid"); end

        if (errors == 0) $display("TB_REQUANT_AR4_NS: PASS checks=%0d errors=0", checks);
        else $display("TB_REQUANT_AR4_NS: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #2000000; $display("TB_REQUANT_AR4_NS: FAIL watchdog"); $fatal(1); end
endmodule
