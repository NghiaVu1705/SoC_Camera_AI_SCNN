`timescale 1ns/1ps
// Differential testbench: eits_requant_lane (original, renamed eits_requant_lane_ref by run_variant_sim.sh)
// versus the AR4 variant (same module name eits_requant_lane, guard/sticky rounding with registered masks).
// Same stimulus with random valid/ready stalls; every output is compared every cycle.
module tb_requant_ar4;
    parameter NCYC = 600000;
    parameter STALLS = 1;          // 0: out_ready always 1 (contract of the no-stall NS variant)
    reg clk = 1'b0, rst_n = 1'b0;
    always #5 clk = ~clk;

    reg         in_valid = 1'b0, out_ready = 1'b0, in_relu = 1'b0;
    reg  [31:0] in_acc = 32'd0, in_tag = 32'd0;
    reg  [23:0] in_multiplier = 24'd0;
    reg  [5:0]  in_shift = 6'd0;

    wire        r_in_ready, r_out_valid, r_out_error, r_out_s32err;
    wire [7:0]  r_out_value;
    wire [31:0] r_out_tag, r_out_s32;
    wire        d_in_ready, d_out_valid, d_out_error, d_out_s32err;
    wire [7:0]  d_out_value;
    wire [31:0] d_out_tag, d_out_s32;

    eits_requant_lane_ref #(.TAG_W(32)) ref0 (
        .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .in_ready(r_in_ready),
        .in_acc(in_acc), .in_multiplier(in_multiplier), .in_shift(in_shift), .in_relu(in_relu),
        .in_tag(in_tag), .out_valid(r_out_valid), .out_ready(out_ready), .out_value(r_out_value),
        .out_error(r_out_error), .out_tag(r_out_tag), .out_scaled32(r_out_s32),
        .out_scaled32_error(r_out_s32err));
    eits_requant_lane #(.TAG_W(32)) dut0 (
        .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .in_ready(d_in_ready),
        .in_acc(in_acc), .in_multiplier(in_multiplier), .in_shift(in_shift), .in_relu(in_relu),
        .in_tag(in_tag), .out_valid(d_out_valid), .out_ready(out_ready), .out_value(d_out_value),
        .out_error(d_out_error), .out_tag(d_out_tag), .out_scaled32(d_out_s32),
        .out_scaled32_error(d_out_s32err));

    integer seed = 32'h0A4B_7E21;
    integer cyc, mism = 0, n_out = 0, n_ties = 0, n_err = 0;
    reg [31:0] r;
    reg [4:0] mode;
    integer sh, q;
    reg signed [63:0] big;

    task new_input;
        begin
            r = $random(seed);
            mode = r[4:0];
            in_tag = $random(seed);
            in_relu = $random(seed);
            in_multiplier = $random(seed);
            in_acc = $random(seed);
            in_shift = $random(seed);
            case (mode[2:0])
                3'd0: in_shift = {1'b0, mode[4:3], 3'b000} + ($random(seed) & 7);        // small shifts
                3'd1: in_shift = 6'd55 - ($random(seed) & 3);                              // max legal shifts
                3'd2: in_shift = 6'd56 + ($random(seed) & 7);                              // error shifts
                3'd3: begin in_multiplier = 24'hFFFFFF; in_shift = $random(seed) & 6'h3F; end
                3'd4: begin in_acc = ($random(seed) & 1) ? 32'h7FFFFFFF : 32'h80000000; end
                3'd5: begin in_acc = $random(seed) & 32'h000000FF; if ($random(seed) & 1) in_acc = -in_acc; end
                3'd6: begin                                                                // exact ties
                    sh = 1 + (($random(seed) & 32'h7FFFFFFF) % 30);
                    q  = ($random(seed) & 32'h7FFFFFFF) % (1 << (31 - sh));
                    big = ((2 * q + 1) <<< (sh - 1));
                    if ($random(seed) & 1) big = -big;
                    in_acc = big[31:0];
                    in_multiplier = 24'd1;
                    in_shift = sh[5:0];
                    n_ties = n_ties + 1;
                end
                default: ;
            endcase
        end
    endtask

    initial begin
        repeat (6) @(posedge clk);
        #1 rst_n = 1'b1;
        for (cyc = 0; cyc < NCYC; cyc = cyc + 1) begin
            @(negedge clk);
            if (in_valid === 1'b0 || r_in_ready) begin end
            // drive: new data whenever the previous was accepted (or nothing pending)
            if (!in_valid || r_in_ready) begin
                in_valid = (($random(seed) & 7) < 6);          // ~75 % valid
                new_input;
            end
            out_ready = STALLS ? (($random(seed) & 7) < 6) : 1'b1;   // ~75 % ready, or always ready
        end
        $display("TB_REQUANT_AR4: %0s outputs=%0d ties=%0d mismatches=%0d", (mism == 0) ? "PASS" : "FAIL", n_out, n_ties, mism);
        $finish;
    end

    // compare at every posedge (before NBA of the next edge)
    always @(posedge clk) if (rst_n) begin
        if (r_in_ready !== d_in_ready || r_out_valid !== d_out_valid) begin
            mism = mism + 1;
            if (mism < 10) $display("CTRL MISMATCH t=%0t in_ready %b/%b out_valid %b/%b", $time, r_in_ready, d_in_ready, r_out_valid, d_out_valid);
        end else if (r_out_valid) begin
            n_out = n_out + 1;
            if (r_out_error) n_err = n_err + 1;
            if (r_out_value !== d_out_value || r_out_error !== d_out_error || r_out_tag !== d_out_tag ||
                r_out_s32 !== d_out_s32 || r_out_s32err !== d_out_s32err) begin
                mism = mism + 1;
                if (mism < 10) $display("DATA MISMATCH t=%0t value %0d/%0d err %b/%b s32 %0d/%0d s32err %b/%b tag %h/%h",
                    $time, $signed(r_out_value), $signed(d_out_value), r_out_error, d_out_error,
                    $signed(r_out_s32), $signed(d_out_s32), r_out_s32err, d_out_s32err, r_out_tag, d_out_tag);
            end
        end
    end
endmodule
