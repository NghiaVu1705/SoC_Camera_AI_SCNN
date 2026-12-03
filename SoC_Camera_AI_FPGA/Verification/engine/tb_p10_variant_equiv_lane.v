// tb_p10_variant_equiv_lane.v - transaction-level equivalence TBs for the small P10 arithmetic variants.
//
// Two independent testbench tops live in this file (select with iverilog -s):
//
//   tb_p10_requant_lane_equiv : eits_p10_requant_lane (12 instances in the product engine) against the
//                               canonical eits_requant_lane, both with TAG_W = 32.
//   tb_p10_lif_vector_equiv   : eits_p10_lif_vector against the canonical eits_lif_vector.
//
// Both follow the same method as tb_p10_compute_array_equiv.v: the stimulus is generated ONCE into arrays,
// each DUT is driven from its own cursor (so a latency difference cannot lose a beat), replies are compared
// as ORDERED STREAMS field by field, and a watchdog bounds the run.  Exit code 0 only on PASS.
//
// Verdict lines: TB_P10_RL_EQ: PASS|FAIL checks=<n> errors=<n>
//                TB_P10_LV_EQ: PASS|FAIL checks=<n> errors=<n>

`timescale 1ns/1ps

// =====================================================================================================
// requant lane
// =====================================================================================================
module tb_p10_requant_lane_equiv;

    localparam integer MAXN = 1024;
    integer SEED = 1, N = 400, MAX_CYCLES = 200000;
    integer cycles = 0, checks = 0, errors = 0;
    integer c_in = 0, v_in = 0, c_out = 0, v_out = 0;

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #5 clk = ~clk;

    reg  [31:0] q_acc [0:MAXN-1];
    reg  [23:0] q_mul [0:MAXN-1];
    reg  [5:0]  q_sh  [0:MAXN-1];
    reg         q_rl  [0:MAXN-1];
    reg  [31:0] q_tag [0:MAXN-1];

    // canonical
    wire        c_in_ready, c_out_valid;
    wire signed [7:0]  c_out_value;
    wire        c_out_error;
    wire [31:0] c_out_tag;
    wire signed [31:0] c_out_scaled32;
    wire        c_out_scaled32_error;
    // variant
    wire        v_in_ready, v_out_valid;
    wire signed [7:0]  v_out_value;
    wire        v_out_error;
    wire [31:0] v_out_tag;
    wire signed [31:0] v_out_scaled32;
    wire        v_out_scaled32_error;

    reg  c_in_valid = 1'b0, v_in_valid = 1'b0;
    reg  signed [31:0] c_in_acc = 32'd0, v_in_acc = 32'd0;
    reg  [23:0] c_in_mul = 24'd0, v_in_mul = 24'd0;
    reg  [5:0]  c_in_shift = 6'd0, v_in_shift = 6'd0;
    reg         c_in_relu = 1'b0, v_in_relu = 1'b0;
    reg  [31:0] c_in_tag = 32'd0, v_in_tag = 32'd0;
    reg         c_out_ready = 1'b1, v_out_ready = 1'b1;

    eits_requant_lane #(.TAG_W(32)) u_ref (
        .clk(clk), .rst_n(rst_n),
        .in_valid(c_in_valid), .in_ready(c_in_ready), .in_acc(c_in_acc),
        .in_multiplier(c_in_mul), .in_shift(c_in_shift), .in_relu(c_in_relu), .in_tag(c_in_tag),
        .out_valid(c_out_valid), .out_ready(c_out_ready), .out_value(c_out_value),
        .out_error(c_out_error), .out_tag(c_out_tag), .out_scaled32(c_out_scaled32),
        .out_scaled32_error(c_out_scaled32_error)
    );
    eits_p10_requant_lane #(.TAG_W(32)) u_var (
        .clk(clk), .rst_n(rst_n),
        .in_valid(v_in_valid), .in_ready(v_in_ready), .in_acc(v_in_acc),
        .in_multiplier(v_in_mul), .in_shift(v_in_shift), .in_relu(v_in_relu), .in_tag(v_in_tag),
        .out_valid(v_out_valid), .out_ready(v_out_ready), .out_value(v_out_value),
        .out_error(v_out_error), .out_tag(v_out_tag), .out_scaled32(v_out_scaled32),
        .out_scaled32_error(v_out_scaled32_error)
    );

    // ordered reply streams
    reg signed [7:0]  c_q_value [0:MAXN-1];
    reg signed [7:0]  v_q_value [0:MAXN-1];
    reg               c_q_err   [0:MAXN-1], v_q_err   [0:MAXN-1];
    reg        [31:0] c_q_tag   [0:MAXN-1], v_q_tag   [0:MAXN-1];
    reg signed [31:0] c_q_s32   [0:MAXN-1], v_q_s32   [0:MAXN-1];
    reg               c_q_s32e  [0:MAXN-1], v_q_s32e  [0:MAXN-1];
    integer c_wr = 0, v_wr = 0, c_rd = 0, v_rd = 0;

    always @* begin
        c_in_valid = rst_n && (c_in < N);
        c_in_acc   = q_acc[c_in < N ? c_in : 0];
        c_in_mul   = q_mul[c_in < N ? c_in : 0];
        c_in_shift = q_sh [c_in < N ? c_in : 0];
        c_in_relu  = q_rl [c_in < N ? c_in : 0];
        c_in_tag   = q_tag[c_in < N ? c_in : 0];
        v_in_valid = rst_n && (v_in < N);
        v_in_acc   = q_acc[v_in < N ? v_in : 0];
        v_in_mul   = q_mul[v_in < N ? v_in : 0];
        v_in_shift = q_sh [v_in < N ? v_in : 0];
        v_in_relu  = q_rl [v_in < N ? v_in : 0];
        v_in_tag   = q_tag[v_in < N ? v_in : 0];
    end

    reg [3:0] bp = 4'hA;
    always @(posedge clk) bp <= {bp[2:0], bp[3] ^ bp[2]};
    always @* begin
        c_out_ready = (bp[1:0] != 2'b00);
        v_out_ready = (bp[3:2] != 2'b00);
    end

    always @(posedge clk) begin
        if (rst_n) begin
            if (c_in_valid && c_in_ready) begin c_in = c_in + 1; checks = checks + 1; end
            if (v_in_valid && v_in_ready) begin v_in = v_in + 1; checks = checks + 1; end
            if (c_out_valid && c_out_ready) begin
                c_q_value[c_wr] = c_out_value; c_q_err[c_wr] = c_out_error; c_q_tag[c_wr] = c_out_tag;
                c_q_s32[c_wr] = c_out_scaled32; c_q_s32e[c_wr] = c_out_scaled32_error; c_wr = c_wr + 1;
            end
            if (v_out_valid && v_out_ready) begin
                v_q_value[v_wr] = v_out_value; v_q_err[v_wr] = v_out_error; v_q_tag[v_wr] = v_out_tag;
                v_q_s32[v_wr] = v_out_scaled32; v_q_s32e[v_wr] = v_out_scaled32_error; v_wr = v_wr + 1;
            end
            while ((c_rd < c_wr) && (v_rd < v_wr)) begin
                if (c_q_value[c_rd] !== v_q_value[v_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_RL_EQ: MISMATCH value #%0d got=%0d exp=%0d", c_rd, v_q_value[v_rd], c_q_value[c_rd]);
                end
                if (c_q_err[c_rd] !== v_q_err[v_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_RL_EQ: MISMATCH error #%0d got=%0b exp=%0b", c_rd, v_q_err[v_rd], c_q_err[c_rd]);
                end
                if (c_q_tag[c_rd] !== v_q_tag[v_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_RL_EQ: MISMATCH tag #%0d got=%h exp=%h", c_rd, v_q_tag[v_rd], c_q_tag[c_rd]);
                end
                if (c_q_s32[c_rd] !== v_q_s32[v_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_RL_EQ: MISMATCH scaled32 #%0d got=%0d exp=%0d", c_rd, v_q_s32[v_rd], c_q_s32[c_rd]);
                end
                if (c_q_s32e[c_rd] !== v_q_s32e[v_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_RL_EQ: MISMATCH scaled32_error #%0d got=%0b exp=%0b", c_rd, v_q_s32e[v_rd], c_q_s32e[c_rd]);
                end
                checks = checks + 5;
                c_rd = c_rd + 1; v_rd = v_rd + 1;
            end
            if (c_in >= N && v_in >= N && c_wr == v_wr && c_rd == c_wr && v_rd == v_wr && c_wr >= (N - 8) && c_wr > 0) begin
                $display("TB_P10_RL_EQ: in=%0d/%0d out=%0d/%0d cycles=%0d", c_in, v_in, c_wr, v_wr, cycles);
                if (errors == 0) $display("TB_P10_RL_EQ: PASS checks=%0d errors=0", checks);
                else             $display("TB_P10_RL_EQ: FAIL checks=%0d errors=%0d", checks, errors);
                $finish_and_return(errors == 0 ? 0 : 1);
            end
        end
    end

    always @(posedge clk) begin
        cycles = cycles + 1;
        if (cycles > MAX_CYCLES) begin
            $display("TB_P10_RL_EQ: FAIL watchdog cycles=%0d in=%0d/%0d out=%0d/%0d", cycles, c_in, v_in, c_wr, v_wr);
            $display("TB_P10_RL_EQ: FAIL checks=%0d errors=%0d", checks, errors);
            $finish_and_return(1);
        end
    end

    integer i, r_seed;
    initial begin
        if ($value$plusargs("SEED=%d", SEED)) ;
        if ($value$plusargs("N=%d", N))       ;
        if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
        if (N > MAXN) N = MAXN;
        r_seed = SEED;
        for (i = 0; i < N; i = i + 1) begin
            q_acc[i] = $random(r_seed);
            q_mul[i] = $random(r_seed);
            q_sh[i]  = $random(r_seed);
            q_rl[i]  = $random(r_seed);
            q_tag[i] = $random(r_seed);
        end
        // boundary cases that matter for the requantiser
        q_acc[0] = 32'sh8000_0000; q_mul[0] = 24'hFF_FFFF; q_sh[0] = 6'd0;  q_rl[0] = 1'b1;
        q_acc[1] = 32'sh7FFF_FFFF; q_mul[1] = 24'h80_0000; q_sh[1] = 6'd63; q_rl[1] = 1'b0;
        q_acc[2] = 32'sh0000_0000; q_mul[2] = 24'h00_0000; q_sh[2] = 6'd31; q_rl[2] = 1'b1;
        $display("TB_P10_RL_EQ: start seed=%0d n=%0d", SEED, N);
        repeat (4) @(posedge clk);
        rst_n <= 1'b1;
        @(posedge clk);
    end

endmodule

// =====================================================================================================
// LIF vector
// =====================================================================================================
module tb_p10_lif_vector_equiv;

    localparam integer MAXN = 512;
    integer SEED = 1, N = 200, MAX_CYCLES = 200000;
    integer cycles = 0, checks = 0, errors = 0;
    integer c_in = 0, v_in = 0, c_wr = 0, v_wr = 0, c_rd = 0, v_rd = 0;

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #5 clk = ~clk;

    reg         q_sv [0:MAXN-1];
    reg [191:0] q_old [0:MAXN-1];
    reg [383:0] q_cur [0:MAXN-1];
    reg [191:0] q_thr [0:MAXN-1];
    reg [31:0]  q_tag [0:MAXN-1];

    wire         c_in_ready, c_out_valid, c_coherence;
    wire [191:0] c_out_state;
    wire [11:0]  c_out_spike, c_out_sat, c_out_err;
    wire [31:0]  c_out_tag;
    wire [383:0] c_out_lt;
    wire         v_in_ready, v_out_valid, v_coherence;
    wire [191:0] v_out_state;
    wire [11:0]  v_out_spike, v_out_sat, v_out_err;
    wire [31:0]  v_out_tag;
    wire [383:0] v_out_lt;

    reg         c_in_valid = 1'b0, v_in_valid = 1'b0;
    reg         c_sv = 1'b0, v_sv = 1'b0;
    reg [191:0] c_old = 192'd0, v_old = 192'd0;
    reg [383:0] c_cur = 384'd0, v_cur = 384'd0;
    reg [191:0] c_thr = 192'd0, v_thr = 192'd0;
    reg [31:0]  c_tag = 32'd0, v_tag = 32'd0;
    reg         c_out_ready = 1'b1, v_out_ready = 1'b1;

    eits_lif_vector u_ref (
        .clk(clk), .rst_n(rst_n),
        .in_valid(c_in_valid), .in_ready(c_in_ready), .in_state_valid(c_sv),
        .in_old_state(c_old), .in_current(c_cur), .in_threshold(c_thr), .in_tag(c_tag),
        .out_valid(c_out_valid), .out_ready(c_out_ready), .out_state(c_out_state),
        .out_spike(c_out_spike), .out_saturated(c_out_sat), .out_error(c_out_err),
        .out_tag(c_out_tag), .out_lane_tag(c_out_lt), .coherence_fault(c_coherence)
    );
    eits_p10_lif_vector u_var (
        .clk(clk), .rst_n(rst_n),
        .in_valid(v_in_valid), .in_ready(v_in_ready), .in_state_valid(v_sv),
        .in_old_state(v_old), .in_current(v_cur), .in_threshold(v_thr), .in_tag(v_tag),
        .out_valid(v_out_valid), .out_ready(v_out_ready), .out_state(v_out_state),
        .out_spike(v_out_spike), .out_saturated(v_out_sat), .out_error(v_out_err),
        .out_tag(v_out_tag), .out_lane_tag(v_out_lt), .coherence_fault(v_coherence)
    );

    reg [191:0] c_q_state [0:MAXN-1], v_q_state [0:MAXN-1];
    reg [11:0]  c_q_spike [0:MAXN-1], v_q_spike [0:MAXN-1];
    reg [11:0]  c_q_sat   [0:MAXN-1], v_q_sat   [0:MAXN-1];
    reg [11:0]  c_q_err   [0:MAXN-1], v_q_err   [0:MAXN-1];
    reg [31:0]  c_q_tag   [0:MAXN-1], v_q_tag   [0:MAXN-1];
    reg [383:0] c_q_lt    [0:MAXN-1], v_q_lt    [0:MAXN-1];

    always @* begin
        c_in_valid = rst_n && (c_in < N);
        c_sv  = q_sv [c_in < N ? c_in : 0];
        c_old = q_old[c_in < N ? c_in : 0];
        c_cur = q_cur[c_in < N ? c_in : 0];
        c_thr = q_thr[c_in < N ? c_in : 0];
        c_tag = q_tag[c_in < N ? c_in : 0];
        v_in_valid = rst_n && (v_in < N);
        v_sv  = q_sv [v_in < N ? v_in : 0];
        v_old = q_old[v_in < N ? v_in : 0];
        v_cur = q_cur[v_in < N ? v_in : 0];
        v_thr = q_thr[v_in < N ? v_in : 0];
        v_tag = q_tag[v_in < N ? v_in : 0];
    end

    reg [3:0] bp = 4'h5;
    always @(posedge clk) bp <= {bp[2:0], bp[3] ^ bp[2]};
    always @* begin
        c_out_ready = (bp[1:0] != 2'b00);
        v_out_ready = (bp[3:2] != 2'b00);
    end

    always @(posedge clk) begin
        if (rst_n) begin
            if (c_in_valid && c_in_ready) begin c_in = c_in + 1; checks = checks + 1; end
            if (v_in_valid && v_in_ready) begin v_in = v_in + 1; checks = checks + 1; end
            if (c_out_valid && c_out_ready) begin
                c_q_state[c_wr] = c_out_state; c_q_spike[c_wr] = c_out_spike; c_q_sat[c_wr] = c_out_sat;
                c_q_err[c_wr] = c_out_err; c_q_tag[c_wr] = c_out_tag; c_q_lt[c_wr] = c_out_lt;
                c_wr = c_wr + 1;
            end
            if (v_out_valid && v_out_ready) begin
                v_q_state[v_wr] = v_out_state; v_q_spike[v_wr] = v_out_spike; v_q_sat[v_wr] = v_out_sat;
                v_q_err[v_wr] = v_out_err; v_q_tag[v_wr] = v_out_tag; v_q_lt[v_wr] = v_out_lt;
                v_wr = v_wr + 1;
            end
            while ((c_rd < c_wr) && (v_rd < v_wr)) begin
                if (c_q_state[c_rd] !== v_q_state[v_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_LV_EQ: MISMATCH state #%0d got=%h exp=%h", c_rd, v_q_state[v_rd], c_q_state[c_rd]);
                end
                if (c_q_spike[c_rd] !== v_q_spike[v_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_LV_EQ: MISMATCH spike #%0d got=%h exp=%h", c_rd, v_q_spike[v_rd], c_q_spike[c_rd]);
                end
                if (c_q_sat[c_rd] !== v_q_sat[v_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_LV_EQ: MISMATCH saturated #%0d got=%h exp=%h", c_rd, v_q_sat[v_rd], c_q_sat[c_rd]);
                end
                if (c_q_err[c_rd] !== v_q_err[v_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_LV_EQ: MISMATCH error #%0d got=%h exp=%h", c_rd, v_q_err[v_rd], c_q_err[c_rd]);
                end
                if (c_q_tag[c_rd] !== v_q_tag[v_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_LV_EQ: MISMATCH tag #%0d got=%h exp=%h", c_rd, v_q_tag[v_rd], c_q_tag[c_rd]);
                end
                if (c_q_lt[c_rd] !== v_q_lt[v_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_LV_EQ: MISMATCH lane_tag #%0d got=%h exp=%h", c_rd, v_q_lt[v_rd], c_q_lt[c_rd]);
                end
                checks = checks + 6;
                c_rd = c_rd + 1; v_rd = v_rd + 1;
            end
            if (c_coherence !== v_coherence) begin
                errors = errors + 1;
                $display("TB_P10_LV_EQ: MISMATCH coherence got=%0b exp=%0b", v_coherence, c_coherence);
            end
            checks = checks + 1;
            if (c_in >= N && v_in >= N && c_wr == v_wr && c_rd == c_wr && v_rd == v_wr && c_wr >= (N - 8) && c_wr > 0) begin
                $display("TB_P10_LV_EQ: in=%0d/%0d out=%0d/%0d cycles=%0d", c_in, v_in, c_wr, v_wr, cycles);
                if (errors == 0) $display("TB_P10_LV_EQ: PASS checks=%0d errors=0", checks);
                else             $display("TB_P10_LV_EQ: FAIL checks=%0d errors=%0d", checks, errors);
                $finish_and_return(errors == 0 ? 0 : 1);
            end
        end
    end

    always @(posedge clk) begin
        cycles = cycles + 1;
        if (cycles > MAX_CYCLES) begin
            $display("TB_P10_LV_EQ: FAIL watchdog cycles=%0d in=%0d/%0d out=%0d/%0d", cycles, c_in, v_in, c_wr, v_wr);
            $display("TB_P10_LV_EQ: FAIL checks=%0d errors=%0d", checks, errors);
            $finish_and_return(1);
        end
    end

    integer i, r_seed;
    initial begin
        if ($value$plusargs("SEED=%d", SEED)) ;
        if ($value$plusargs("N=%d", N))       ;
        if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
        if (N > MAXN) N = MAXN;
        r_seed = SEED;
        for (i = 0; i < N; i = i + 1) begin
            q_sv[i]  = $random(r_seed);
            q_old[i] = {$random(r_seed), $random(r_seed), $random(r_seed), $random(r_seed), $random(r_seed), $random(r_seed)};
            q_cur[i] = {$random(r_seed), $random(r_seed), $random(r_seed), $random(r_seed),
                        $random(r_seed), $random(r_seed), $random(r_seed), $random(r_seed),
                        $random(r_seed), $random(r_seed), $random(r_seed), $random(r_seed)};
            q_thr[i] = {$random(r_seed), $random(r_seed), $random(r_seed), $random(r_seed), $random(r_seed), $random(r_seed)};
            q_tag[i] = $random(r_seed);
        end
        $display("TB_P10_LV_EQ: start seed=%0d n=%0d", SEED, N);
        repeat (4) @(posedge clk);
        rst_n <= 1'b1;
        @(posedge clk);
    end

endmodule
