// Self-checking unit TB for eits_lif_vector: 12 lanes, LIF oracle, tag checks,
// error injection, coherence fault via hierarchical force.
`timescale 1ns/1ps
module tb_eits_lif_vector;
    reg clk = 0, rst_n = 0;
    reg in_valid = 0;
    wire in_ready;
    reg in_state_valid = 0;
    reg [191:0] in_old_state = 0;
    reg [383:0] in_current = 0;
    reg [191:0] in_threshold = 0;
    reg [31:0] in_tag = 0;
    wire out_valid;
    reg out_ready = 1;
    wire [191:0] out_state;
    wire [11:0] out_spike, out_saturated, out_error;
    wire [31:0] out_tag;
    wire [383:0] out_lane_tag;
    wire coherence_fault;
    integer i, l, errors = 0, checks = 0, seed;
    reg [191:0] e_state;
    reg [11:0] e_spike, e_sat, e_err;
    reg [191:0] old_s;
    reg [383:0] cur_s;
    reg [191:0] thr_s;
    integer eff, leak, integ;
    reg signed [15:0] clipped;
    reg sat, spike;

    always #5 clk = ~clk;

    eits_lif_vector u (
        .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .in_ready(in_ready),
        .in_state_valid(in_state_valid), .in_old_state(in_old_state),
        .in_current(in_current), .in_threshold(in_threshold), .in_tag(in_tag),
        .out_valid(out_valid), .out_ready(out_ready), .out_state(out_state),
        .out_spike(out_spike), .out_saturated(out_saturated), .out_error(out_error),
        .out_tag(out_tag), .out_lane_tag(out_lane_tag), .coherence_fault(coherence_fault));

    task reset_dut;
        begin
            @(negedge clk); rst_n = 0; in_valid = 0; out_ready = 1;
            repeat (2) @(posedge clk); @(negedge clk); rst_n = 1; repeat (2) @(posedge clk);
        end
    endtask

    task check_one;
        begin
            e_state = 0; e_spike = 0; e_sat = 0; e_err = 0;
            for (l = 0; l < 12; l = l + 1) begin
                eff = in_state_valid ? $signed(old_s[l*16 +: 16]) : 0;
                leak = eff - (eff >>> 3);
                integ = leak + $signed(cur_s[l*32 +: 32]);
                sat = 0; clipped = integ[15:0];
                if (integ > 32767) begin clipped = 16'h7fff; sat = 1; end
                else if (integ < -32768) begin clipped = 16'h8000; sat = 1; end
                spike = 0;
                if ($signed(thr_s[l*16 +: 16]) == 0 || thr_s[l*16+15]) begin
                    e_err[l] = 1;
                end else if (clipped >= $signed(thr_s[l*16 +: 16])) begin
                    spike = 1;
                end
                e_state[l*16 +: 16] = clipped - (spike ? $signed(thr_s[l*16 +: 16]) : 16'sd0);
                e_spike[l] = spike;
                e_sat[l] = sat;
            end
            @(negedge clk); in_valid = 1; in_state_valid = in_state_valid;
            in_old_state = old_s; in_current = cur_s; in_threshold = thr_s; in_tag = in_tag + 1;
            @(posedge clk); while (!in_ready) @(posedge clk);
            @(negedge clk); in_valid = 0;
            while (!out_valid) @(posedge clk);
            @(negedge clk);
            checks = checks + 1;
            if (out_state !== e_state) begin errors = errors + 1;
                $display("TB_LIFV: MISMATCH state=%h exp=%h", out_state, e_state); end
            if (out_spike !== e_spike) begin errors = errors + 1;
                $display("TB_LIFV: MISMATCH spike=%h exp=%h", out_spike, e_spike); end
            if (out_saturated !== e_sat) begin errors = errors + 1;
                $display("TB_LIFV: MISMATCH sat=%h exp=%h", out_saturated, e_sat); end
            if (out_error !== e_err) begin errors = errors + 1;
                $display("TB_LIFV: MISMATCH error=%h exp=%h", out_error, e_err); end
            @(posedge clk);
        end
    endtask

    initial begin
        if (!$value$plusargs("SEED=%d", seed)) seed = 19;
        reset_dut();
        for (i = 0; i < 1200; i = i + 1) begin
            in_state_valid = (i % 3 != 0);
            for (l = 0; l < 12; l = l + 1) begin
                old_s[l*16 +: 16] = $random(seed);
                cur_s[l*32 +: 32] = $random(seed);
                thr_s[l*16 +: 16] = ($random(seed) & 16'h7fff);
                if (thr_s[l*16 +: 16] == 0) thr_s[l*16 +: 16] = 16'd1;
            end
            // directed corner lanes
            if (i < 6) begin
                old_s[15:0] = (i == 0) ? 16'h8000 : (i == 1) ? 16'h7fff : 16'h0000;
                cur_s[31:0] = (i == 2) ? 32'h80000000 : (i == 3) ? 32'h7fffffff : 32'd1000;
                thr_s[15:0] = (i == 4) ? 16'd0 : (i == 5) ? 16'h8000 : 16'd1;
            end
            check_one();
            if (errors > 10) begin $display("TB_LIFV: FAIL too many errors"); $fatal(1); end
        end
        // coherence fault via a hierarchical tag force on lane 1
        reset_dut();
        in_state_valid = 1;
        for (l = 0; l < 12; l = l + 1) begin
            old_s[l*16 +: 16] = 16'd0;
            cur_s[l*32 +: 32] = 32'd100;
            thr_s[l*16 +: 16] = 16'd30000;
        end
        @(negedge clk); in_valid = 1; in_old_state = old_s; in_current = cur_s;
        in_threshold = thr_s; in_tag = 32'hF00D;
        @(posedge clk); while (!in_ready) @(posedge clk);
        @(negedge clk); in_valid = 0;
        out_ready = 0;
        while (!out_valid) @(posedge clk);
        @(negedge clk);
        force u.out_lane_tag[63:32] = 32'hBAD0;
        #1;
        checks = checks + 1;
        if (!coherence_fault || out_valid) begin errors = errors + 1;
            $display("TB_LIFV: MISMATCH coherence fault=%0d out_valid=%0d", coherence_fault, out_valid); end
        release u.out_lane_tag[63:32];
        @(negedge clk); out_ready = 1;
        @(posedge clk);
        reset_dut();
        if (errors == 0) $display("TB_LIFV: PASS checks=%0d errors=0", checks);
        else $display("TB_LIFV: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #20000000; $display("TB_LIFV: FAIL watchdog"); $fatal(1); end
endmodule
