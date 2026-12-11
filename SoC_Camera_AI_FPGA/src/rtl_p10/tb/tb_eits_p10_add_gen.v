`timescale 1ns/1ps
module tb_eits_p10_add_gen;
    reg clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;
    integer checks = 0, errors = 0;
    task check(input cond, input [255:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; $display("FAIL: %0s t=%0t", msg, $time); end
        end
    endtask

    reg         in_valid;
    wire        in_ready;
    reg  [383:0] in_a, in_b;
    reg  [23:0] mult_a, mult_b;
    reg  [5:0]  shift_a, shift_b;
    reg  [11:0] lane_mask;
    reg  [31:0] in_tag;
    wire        out_valid;
    reg         out_ready;
    wire [95:0] out_value;
    wire [11:0] out_mask, out_error, out_saturated;
    wire [31:0] out_tag;

    eits_p10_add_gen u_dut (
        .clk(clk), .rst_n(rst_n),
        .in_valid(in_valid), .in_ready(in_ready),
        .in_a(in_a), .in_b(in_b),
        .mult_a(mult_a), .mult_b(mult_b),
        .shift_a(shift_a), .shift_b(shift_b),
        .lane_mask(lane_mask), .in_tag(in_tag),
        .out_valid(out_valid), .out_ready(out_ready),
        .out_value(out_value), .out_mask(out_mask),
        .out_error(out_error), .out_saturated(out_saturated),
        .out_tag(out_tag)
    );

    integer i;
    task run_add(input [383:0] a, input [383:0] b, input [11:0] mask, input [31:0] tag);
        integer w;
        begin
            while (out_valid) @(posedge clk);
            @(negedge clk);
            in_a = a; in_b = b; mult_a = 24'h000001; mult_b = 24'h000001;
            shift_a = 6'd0; shift_b = 6'd0; lane_mask = mask; in_tag = tag;
            in_valid = 1;
            @(posedge clk);
            while (!in_ready) @(posedge clk);
            @(negedge clk);
            in_valid = 0;
            w = 0;
            @(posedge clk);
            while (!out_valid && w < 100) begin @(posedge clk); w = w + 1; end
            check(w < 100, "add output valid");
            check(out_tag == tag, "add tag");
            check(out_mask == mask, "add mask");
        end
    endtask

    initial begin
        in_valid = 0; in_a = 0; in_b = 0; mult_a = 1; mult_b = 1;
        shift_a = 0; shift_b = 0; lane_mask = 12'hFFF; in_tag = 0;
        out_ready = 1;
        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (5) @(posedge clk);

        // 1. normal add, lane values 1..12 and 10..21
        in_a = 0; in_b = 0;
        for (i = 0; i < 12; i = i + 1) begin
            in_a[i*32 +: 32] = i + 1;
            in_b[i*32 +: 32] = 10 + i;
        end
        run_add(in_a, in_b, 12'hFFF, 32'h55);
        for (i = 0; i < 12; i = i + 1)
            check(out_value[i*8 +: 8] == (2*i + 11), "normal lane value");
        check(out_saturated == 12'd0, "no saturation");

        // 2. positive saturation
        for (i = 0; i < 12; i = i + 1) begin
            in_a[i*32 +: 32] = 32'sd100;
            in_b[i*32 +: 32] = 32'sd100;
        end
        run_add(in_a, in_b, 12'hFFF, 32'h56);
        for (i = 0; i < 12; i = i + 1) begin
            check(out_value[i*8 +: 8] == 8'h7F, "positive clamp");
            check(out_saturated[i] == 1'b1, "positive saturated flag");
        end

        // 3. negative saturation
        for (i = 0; i < 12; i = i + 1) begin
            in_a[i*32 +: 32] = -32'sd100;
            in_b[i*32 +: 32] = -32'sd100;
        end
        run_add(in_a, in_b, 12'hFFF, 32'h57);
        for (i = 0; i < 12; i = i + 1) begin
            check(out_value[i*8 +: 8] == 8'h80, "negative clamp");
            check(out_saturated[i] == 1'b1, "negative saturated flag");
        end

        // 4. lane mask
        in_a = 0; in_b = 0;
        for (i = 0; i < 12; i = i + 1) begin
            in_a[i*32 +: 32] = 32'sd5;
            in_b[i*32 +: 32] = 32'sd7;
        end
        run_add(in_a, in_b, 12'hF0F, 32'h58);
        for (i = 0; i < 12; i = i + 1) begin
            if (i == 0 || i == 1 || i == 2 || i == 3 || i == 8 || i == 9 || i == 10 || i == 11)
                check(out_value[i*8 +: 8] == 8'd12, "masked-in lane");
            else
                check(out_value[i*8 +: 8] == 8'd0, "masked-out lane");
        end

        repeat (5) @(posedge clk);
        $display("TB_P10_ADD_GEN: %0s checks=%0d errors=%0d",
                 (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end
    initial begin #1_000_000; $display("TB_P10_ADD_GEN: FAIL timeout"); $finish; end
endmodule
