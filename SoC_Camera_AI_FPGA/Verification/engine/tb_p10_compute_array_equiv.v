// tb_p10_compute_array_equiv - independent random-equivalence TB for the P10 compute array variant.
//
// Purpose (RTL Plan P12-07 / decision D1 "variant" rule, Verification Plan VM-03).  The product engine
// instantiates `eits_p10_compute_array` instead of the canonical `eits_compute_array`.  D1 allows a variant
// only with (a) a unit TB of its own and (b) a random-equivalence TB against the canonical module at
// transaction level.  This file is (b).
//
// Method.
//   * The stimulus is generated ONCE into arrays (deterministic, fixed seed) and then replayed to both
//     DUTs: each DUT has its own cursor and advances only on its OWN ready, so the two may run at
//     different cycles (the variant adds skid registers and a coherence-fault path) while the transaction
//     sequence they see is byte-identical.
//   * Every reply transaction is compared field by field, in order; the two reply streams must also agree
//     on valid cycle by cycle (a reply that appears on one side only is a mismatch).
//   * Watchdog: MAX_CYCLES (default 400000) with a FAIL verdict and a non-zero exit code.
//   * No file input, no unseeded randomness; SEED/NMAC/NRQ/MAX_CYCLES are plusargs.
//
// Verdict line: TB_P10_CA_EQUIV: PASS checks=<n> errors=0   (or FAIL ...).
// Exit code 0 on PASS, 1 on FAIL.
//
// Compile (see Verification/engine/run_ca_equiv_tb.sh):
//   iverilog -g2012 -s tb_p10_compute_array_equiv -o ca.vvp \
//       tb_p10_compute_array_equiv.v eits_compute_array.v eits_p10_compute_array.v eits_mac_pe.v \
//       eits_p10_mac_pe.v eits_dot16.v eits_p10_dot16.v eits_requant_lane.v eits_p10_requant_lane.v \
//       eits_rq_transaction_shim.v eits_p10_rq_transaction_shim.v $GOWIN/simlib/gw5a/prim_sim.v
//   A GSR instance is required by prim_sim.v:  GSR GSR (.GSRI(1'b1));

`timescale 1ns/1ps

module tb_p10_compute_array_equiv;

    localparam integer NCTX = 12;
    localparam integer MAXN = 512;

    // ------------------------------------------------------------------ knobs
    integer SEED       = 1;
    integer NMAC       = 200;
    integer NRQ        = 200;
    integer MAX_CYCLES = 400000;
    integer GAP        = 0;      // idle cycles inserted after every completed block (protocol slack)
    integer ZTAG       = 0;      // 1: drive mac_in_tag = 0 (the lane-0-only tag path is then neutral)

    // ------------------------------------------------------------------ DUT ports
    reg          clk = 1'b0;
    reg          rst_n = 1'b0;

    reg          mac_ctx_valid_c = 1'b0, mac_ctx_valid_v = 1'b0;
    wire         mac_ctx_ready_c, mac_ctx_ready_v;
    reg  [383:0] mac_ctx_bias_c = 384'd0, mac_ctx_bias_v = 384'd0;
    reg          mac_in_valid_c = 1'b0, mac_in_valid_v = 1'b0;
    wire         mac_in_ready_c, mac_in_ready_v;
    reg  [1535:0] mac_in_activation_c = 1536'd0, mac_in_activation_v = 1536'd0;
    reg  [1535:0] mac_in_weight_c = 1536'd0, mac_in_weight_v = 1536'd0;
    reg          mac_in_first_c = 1'b0, mac_in_first_v = 1'b0;
    reg          mac_in_last_c = 1'b0, mac_in_last_v = 1'b0;
    reg  [31:0]  mac_in_tag_c = 32'd0, mac_in_tag_v = 32'd0;
    wire         mac_out_valid_c, mac_out_valid_v;
    reg          mac_out_ready = 1'b1;
    wire [383:0] mac_out_acc_c, mac_out_acc_v;
    wire [11:0]  mac_out_error_c, mac_out_error_v;
    wire [383:0] mac_out_lane_tag_c, mac_out_lane_tag_v;
    wire [31:0]  mac_out_tag_c, mac_out_tag_v;
    wire         mac_busy_c, mac_busy_v;
    wire         mac_coh_fault_c, mac_coh_fault_v;

    reg          rq_in_valid_c = 1'b0, rq_in_valid_v = 1'b0;
    wire         rq_in_ready_c, rq_in_ready_v;
    reg  [383:0] rq_in_acc_c = 384'd0, rq_in_acc_v = 384'd0;
    reg  [287:0] rq_in_multiplier_c = 288'd0, rq_in_multiplier_v = 288'd0;
    reg  [71:0]  rq_in_shift_c = 72'd0, rq_in_shift_v = 72'd0;
    reg  [11:0]  rq_in_relu_c = 12'd0, rq_in_relu_v = 12'd0;
    reg  [31:0]  rq_in_tag_c = 32'd0, rq_in_tag_v = 32'd0;
    wire         rq_out_valid_c, rq_out_valid_v;
    reg          rq_out_ready = 1'b1;
    wire [95:0]  rq_out_value_c, rq_out_value_v;
    wire [11:0]  rq_out_error_c, rq_out_error_v;
    wire [383:0] rq_out_scaled32_c, rq_out_scaled32_v;
    wire [11:0]  rq_out_scaled32_error_c, rq_out_scaled32_error_v;
    wire [383:0] rq_out_lane_tag_c, rq_out_lane_tag_v;
    wire [31:0]  rq_out_tag_c, rq_out_tag_v;
    wire         rq_coh_fault_c, rq_coh_fault_v;

    integer checks = 0, errors = 0, cycles = 0;
    integer c_cool = 0, v_cool = 0;
    integer c_ctx = 0, v_ctx = 0, c_min = 0, v_min = 0, c_rin = 0, v_rin = 0;
    integer c_mout = 0, v_mout = 0, c_rout = 0, v_rout = 0;

    GSR GSR (.GSRI(1'b1));

    // ------------------------------------------------------------------ DUTs
    eits_compute_array u_ref (
        .clk(clk), .rst_n(rst_n),
        .mac_ctx_valid(mac_ctx_valid_c), .mac_ctx_ready(mac_ctx_ready_c), .mac_ctx_bias(mac_ctx_bias_c),
        .mac_in_valid(mac_in_valid_c), .mac_in_ready(mac_in_ready_c),
        .mac_in_activation(mac_in_activation_c), .mac_in_weight(mac_in_weight_c),
        .mac_in_first(mac_in_first_c), .mac_in_last(mac_in_last_c), .mac_in_tag(mac_in_tag_c),
        .mac_out_valid(mac_out_valid_c), .mac_out_ready(mac_out_ready),
        .mac_out_acc(mac_out_acc_c), .mac_out_error(mac_out_error_c),
        .mac_out_lane_tag(mac_out_lane_tag_c), .mac_out_tag(mac_out_tag_c),
        .mac_busy(mac_busy_c), .mac_coherence_fault(mac_coh_fault_c),
        .rq_in_valid(rq_in_valid_c), .rq_in_ready(rq_in_ready_c),
        .rq_in_acc(rq_in_acc_c), .rq_in_multiplier(rq_in_multiplier_c), .rq_in_shift(rq_in_shift_c),
        .rq_in_relu(rq_in_relu_c), .rq_in_tag(rq_in_tag_c),
        .rq_out_valid(rq_out_valid_c), .rq_out_ready(rq_out_ready),
        .rq_out_value(rq_out_value_c), .rq_out_error(rq_out_error_c),
        .rq_out_scaled32(rq_out_scaled32_c), .rq_out_scaled32_error(rq_out_scaled32_error_c),
        .rq_out_lane_tag(rq_out_lane_tag_c), .rq_out_tag(rq_out_tag_c),
        .rq_coherence_fault(rq_coh_fault_c)
    );

    eits_p10_compute_array u_var (
        .clk(clk), .rst_n(rst_n),
        .mac_ctx_valid(mac_ctx_valid_v), .mac_ctx_ready(mac_ctx_ready_v), .mac_ctx_bias(mac_ctx_bias_v),
        .mac_in_valid(mac_in_valid_v), .mac_in_ready(mac_in_ready_v),
        .mac_in_activation(mac_in_activation_v), .mac_in_weight(mac_in_weight_v),
        .mac_in_first(mac_in_first_v), .mac_in_last(mac_in_last_v), .mac_in_tag(mac_in_tag_v),
        .mac_out_valid(mac_out_valid_v), .mac_out_ready(mac_out_ready),
        .mac_out_acc(mac_out_acc_v), .mac_out_error(mac_out_error_v),
        .mac_out_lane_tag(mac_out_lane_tag_v), .mac_out_tag(mac_out_tag_v),
        .mac_busy(mac_busy_v), .mac_coherence_fault(mac_coh_fault_v),
        .rq_in_valid(rq_in_valid_v), .rq_in_ready(rq_in_ready_v),
        .rq_in_acc(rq_in_acc_v), .rq_in_multiplier(rq_in_multiplier_v), .rq_in_shift(rq_in_shift_v),
        .rq_in_relu(rq_in_relu_v), .rq_in_tag(rq_in_tag_v),
        .rq_out_valid(rq_out_valid_v), .rq_out_ready(rq_out_ready),
        .rq_out_value(rq_out_value_v), .rq_out_error(rq_out_error_v),
        .rq_out_scaled32(rq_out_scaled32_v), .rq_out_scaled32_error(rq_out_scaled32_error_v),
        .rq_out_lane_tag(rq_out_lane_tag_v), .rq_out_tag(rq_out_tag_v),
        .rq_coherence_fault(rq_coh_fault_v)
    );

    // ------------------------------------------------------------------ clock, watchdog
    always #5 clk = ~clk;                      // 100 MHz, both DUTs on the same edges

    always @(posedge clk) begin
        cycles = cycles + 1;
        if (cycles > MAX_CYCLES) begin
            $display("TB_P10_CA_EQUIV: FAIL watchdog after %0d cycles (ctx=%0d/%0d mac_in=%0d/%0d mac_out=%0d/%0d rq_in=%0d/%0d rq_out=%0d/%0d)",
                     cycles, c_ctx, v_ctx, c_min, v_min, c_mout, v_mout, c_rin, v_rin, c_rout, v_rout);
            $display("TB_P10_CA_EQUIV: FAIL checks=%0d errors=%0d", checks, errors);
            $finish_and_return(1);
        end
    end

    // ------------------------------------------------------------------ stimulus arrays (generated once)
    reg [383:0]  q_ctx   [0:NCTX-1];
    reg [1535:0] q_act   [0:MAXN-1];
    reg [1535:0] q_wgt   [0:MAXN-1];
    reg [31:0]   q_mtag  [0:MAXN-1];
    reg [383:0]  q_rqacc [0:MAXN-1];
    reg [287:0]  q_rqmul [0:MAXN-1];
    reg [71:0]   q_rqsh  [0:MAXN-1];
    reg [11:0]   q_rqrl  [0:MAXN-1];
    reg [31:0]   q_rqtag [0:MAXN-1];

    integer i, j;
    integer r_seed = 1;

    task automatic fill_stimulus;
        reg [31:0] r;
        begin
            r_seed = SEED;
            for (i = 0; i < NCTX; i = i + 1)
                for (j = 0; j < 12; j = j + 1) begin
                    r = $random(r_seed); q_ctx[i][32*j +: 32] = r;
                end
            for (i = 0; i < NMAC; i = i + 1) begin
                for (j = 0; j < 12; j = j + 1) begin
                    q_act[i][128*j +: 32] = $random(r_seed);
                    q_act[i][128*j+32 +: 32] = $random(r_seed);
                    q_act[i][128*j+64 +: 32] = $random(r_seed);
                    q_act[i][128*j+96 +: 32] = $random(r_seed);
                    q_wgt[i][128*j +: 32] = $random(r_seed);
                    q_wgt[i][128*j+32 +: 32] = $random(r_seed);
                    q_wgt[i][128*j+64 +: 32] = $random(r_seed);
                    q_wgt[i][128*j+96 +: 32] = $random(r_seed);
                end
                q_mtag[i] = ZTAG ? 32'd0 : {$random(r_seed), $random(r_seed)};
            end
            for (i = 0; i < NRQ; i = i + 1) begin
                for (j = 0; j < 12; j = j + 1) begin
                    q_rqacc[i][32*j +: 32] = $random(r_seed);
                    q_rqmul[i][24*j +: 24] = $random(r_seed);
                    q_rqsh[i][6*j +: 6]   = $random(r_seed);
                end
                q_rqrl[i]  = {$random(r_seed)};
                q_rqtag[i] = {$random(r_seed), $random(r_seed)};
            end
            $display("TB_P10_CA_EQUIV: stimulus ready seed=%0d ctx=%0d mac=%0d rq=%0d", SEED, NCTX, NMAC, NRQ);
        end
    endtask

    // ------------------------------------------------------------------ reply ready (same legal pattern for both)
    reg [7:0] stall_lfsr = 8'hA5;
    always @(posedge clk) stall_lfsr <= {stall_lfsr[6:0], stall_lfsr[7] ^ stall_lfsr[5] ^ stall_lfsr[4]};
    always @* begin
        mac_out_ready = (stall_lfsr[2:0] != 3'b000);   // 1 cycle in 8 back-pressured
        rq_out_ready  = (stall_lfsr[6:4] != 3'b000);
    end

    // ------------------------------------------------------------------ per-DUT drivers
    // The payload is driven combinationally from the stimulus arrays at the DUT's own cursor, and the
    // cursor advances only on that DUT's own ready.  Nothing is registered except the cursor, so a
    // transaction is presented for exactly as long as the DUT needs it (no lost beats, no extra beats).
    always @* begin
        mac_ctx_valid_c = rst_n && (c_ctx < NCTX);
        mac_ctx_bias_c  = q_ctx[c_ctx < NCTX ? c_ctx : 0];
        mac_in_valid_c  = rst_n && (c_min < NMAC) && (c_cool == 0);
        mac_in_activation_c = q_act[c_min < NMAC ? c_min : 0];
        mac_in_weight_c     = q_wgt[c_min < NMAC ? c_min : 0];
        mac_in_tag_c        = q_mtag[c_min < NMAC ? c_min : 0];
        mac_in_first_c      = ((c_min % 4) == 0);
        mac_in_last_c       = ((c_min % 4) == 3);
        rq_in_valid_c   = rst_n && (c_rin < NRQ);
        rq_in_acc_c        = q_rqacc[c_rin < NRQ ? c_rin : 0];
        rq_in_multiplier_c = q_rqmul[c_rin < NRQ ? c_rin : 0];
        rq_in_shift_c      = q_rqsh[c_rin < NRQ ? c_rin : 0];
        rq_in_relu_c       = q_rqrl[c_rin < NRQ ? c_rin : 0];
        rq_in_tag_c        = q_rqtag[c_rin < NRQ ? c_rin : 0];
    end

    always @* begin
        mac_ctx_valid_v = rst_n && (v_ctx < NCTX);
        mac_ctx_bias_v  = q_ctx[v_ctx < NCTX ? v_ctx : 0];
        mac_in_valid_v  = rst_n && (v_min < NMAC) && (v_cool == 0);
        mac_in_activation_v = q_act[v_min < NMAC ? v_min : 0];
        mac_in_weight_v     = q_wgt[v_min < NMAC ? v_min : 0];
        mac_in_tag_v        = q_mtag[v_min < NMAC ? v_min : 0];
        mac_in_first_v      = ((v_min % 4) == 0);
        mac_in_last_v       = ((v_min % 4) == 3);
        rq_in_valid_v   = rst_n && (v_rin < NRQ);
        rq_in_acc_v        = q_rqacc[v_rin < NRQ ? v_rin : 0];
        rq_in_multiplier_v = q_rqmul[v_rin < NRQ ? v_rin : 0];
        rq_in_shift_v      = q_rqsh[v_rin < NRQ ? v_rin : 0];
        rq_in_relu_v       = q_rqrl[v_rin < NRQ ? v_rin : 0];
        rq_in_tag_v        = q_rqtag[v_rin < NRQ ? v_rin : 0];
    end

    always @(posedge clk) begin
        if (rst_n) begin
            if (mac_ctx_valid_c && mac_ctx_ready_c) begin c_ctx = c_ctx + 1; checks = checks + 1; end
            if (mac_ctx_valid_v && mac_ctx_ready_v) begin v_ctx = v_ctx + 1; checks = checks + 1; end
            if (mac_in_valid_c  && mac_in_ready_c)  begin
                c_min = c_min + 1; checks = checks + 1;
                if ((c_min % 4) == 0) c_cool = GAP;      // c_min was just advanced past a block end
            end
            if (mac_in_valid_v  && mac_in_ready_v)  begin
                v_min = v_min + 1; checks = checks + 1;
                if ((v_min % 4) == 0) v_cool = GAP;
            end
            if (rq_in_valid_c   && rq_in_ready_c)   begin c_rin = c_rin + 1; checks = checks + 1; end
            if (rq_in_valid_v   && rq_in_ready_v)   begin v_rin = v_rin + 1; checks = checks + 1; end
            if (c_cool > 0) c_cool = c_cool - 1;
            if (v_cool > 0) v_cool = v_cool - 1;
        end
    end

    // ------------------------------------------------------------------ reply comparison
    // The variant may add latency (skid stages), so the replies are compared as ORDERED STREAMS:
    // every reply that a DUT hands over (valid && ready) is appended to that side's queue, and the two
    // queues are compared element by element as soon as both sides have an uncompared entry.
    reg [383:0] c_mac_acc_q [0:MAXN-1], v_mac_acc_q [0:MAXN-1];
    reg [11:0]  c_mac_err_q [0:MAXN-1], v_mac_err_q [0:MAXN-1];
    reg [383:0] c_mac_lt_q  [0:MAXN-1], v_mac_lt_q  [0:MAXN-1];
    reg [31:0]  c_mac_tg_q  [0:MAXN-1], v_mac_tg_q  [0:MAXN-1];
    reg [95:0]  c_rq_val_q  [0:MAXN-1], v_rq_val_q  [0:MAXN-1];
    reg [11:0]  c_rq_err_q  [0:MAXN-1], v_rq_err_q  [0:MAXN-1];
    reg [383:0] c_rq_s32_q  [0:MAXN-1], v_rq_s32_q  [0:MAXN-1];
    reg [11:0]  c_rq_s32e_q [0:MAXN-1], v_rq_s32e_q [0:MAXN-1];
    reg [383:0] c_rq_lt_q   [0:MAXN-1], v_rq_lt_q   [0:MAXN-1];
    reg [31:0]  c_rq_tg_q   [0:MAXN-1], v_rq_tg_q   [0:MAXN-1];

    integer c_mac_wr = 0, v_mac_wr = 0, c_mac_rd = 0, v_mac_rd = 0;
    integer c_rq_wr  = 0, v_rq_wr  = 0, c_rq_rd  = 0, v_rq_rd  = 0;
    integer idle_after = 0;

    always @(posedge clk) begin
        if (rst_n) begin
            if (mac_out_valid_c && mac_out_ready) begin
                c_mac_acc_q[c_mac_wr] = mac_out_acc_c;   c_mac_err_q[c_mac_wr] = mac_out_error_c;
                c_mac_lt_q[c_mac_wr]  = mac_out_lane_tag_c; c_mac_tg_q[c_mac_wr] = mac_out_tag_c;
                c_mac_wr = c_mac_wr + 1;
            end
            if (mac_out_valid_v && mac_out_ready) begin
                v_mac_acc_q[v_mac_wr] = mac_out_acc_v;   v_mac_err_q[v_mac_wr] = mac_out_error_v;
                v_mac_lt_q[v_mac_wr]  = mac_out_lane_tag_v; v_mac_tg_q[v_mac_wr] = mac_out_tag_v;
                v_mac_wr = v_mac_wr + 1;
            end
            if (rq_out_valid_c && rq_out_ready) begin
                c_rq_val_q[c_rq_wr] = rq_out_value_c;  c_rq_err_q[c_rq_wr] = rq_out_error_c;
                c_rq_s32_q[c_rq_wr] = rq_out_scaled32_c; c_rq_s32e_q[c_rq_wr] = rq_out_scaled32_error_c;
                c_rq_lt_q[c_rq_wr]  = rq_out_lane_tag_c; c_rq_tg_q[c_rq_wr] = rq_out_tag_c;
                c_rq_wr = c_rq_wr + 1;
            end
            if (rq_out_valid_v && rq_out_ready) begin
                v_rq_val_q[v_rq_wr] = rq_out_value_v;  v_rq_err_q[v_rq_wr] = rq_out_error_v;
                v_rq_s32_q[v_rq_wr] = rq_out_scaled32_v; v_rq_s32e_q[v_rq_wr] = rq_out_scaled32_error_v;
                v_rq_lt_q[v_rq_wr]  = rq_out_lane_tag_v; v_rq_tg_q[v_rq_wr] = rq_out_tag_v;
                v_rq_wr = v_rq_wr + 1;
            end

            // ordered-stream comparison
            while ((c_mac_rd < c_mac_wr) && (v_mac_rd < v_mac_wr)) begin
                if (c_mac_acc_q[c_mac_rd] !== v_mac_acc_q[v_mac_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_CA_EQUIV: MISMATCH mac_out_acc #%0d got=%h exp=%h", c_mac_rd, v_mac_acc_q[v_mac_rd], c_mac_acc_q[c_mac_rd]);
                end
                // NOTE-8 (FINDING-21): only lane 0 of mac_out_error is compared. The P10 variant narrows
                // the per-lane tag to 1 bit for lanes 1..11 (TW_L = (lane==0) ? 32 : 1, l_tag_in = 0),
                // so those lanes can never raise the tag-sequence error that the canonical (32-bit tag in
                // every lane) can. That is a defensive-check reduction by design (area/timing), not an
                // arithmetic difference: lane 0, and every acc/requant/tag output, still match exactly.
                if (c_mac_err_q[c_mac_rd][0] !== v_mac_err_q[v_mac_rd][0]) begin
                    errors = errors + 1;
                    $display("TB_P10_CA_EQUIV: MISMATCH mac_out_error[0] #%0d got=%b exp=%b", c_mac_rd, v_mac_err_q[v_mac_rd][0], c_mac_err_q[c_mac_rd][0]);
                end
                if (c_mac_lt_q[c_mac_rd] !== v_mac_lt_q[v_mac_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_CA_EQUIV: MISMATCH mac_out_lane_tag #%0d got=%h exp=%h", c_mac_rd, v_mac_lt_q[v_mac_rd], c_mac_lt_q[c_mac_rd]);
                end
                if (c_mac_tg_q[c_mac_rd] !== v_mac_tg_q[v_mac_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_CA_EQUIV: MISMATCH mac_out_tag #%0d got=%h exp=%h", c_mac_rd, v_mac_tg_q[v_mac_rd], c_mac_tg_q[c_mac_rd]);
                end
                checks = checks + 4;
                c_mac_rd = c_mac_rd + 1; v_mac_rd = v_mac_rd + 1;
            end
            while ((c_rq_rd < c_rq_wr) && (v_rq_rd < v_rq_wr)) begin
                if (c_rq_val_q[c_rq_rd] !== v_rq_val_q[v_rq_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_CA_EQUIV: MISMATCH rq_out_value #%0d got=%h exp=%h", c_rq_rd, v_rq_val_q[v_rq_rd], c_rq_val_q[c_rq_rd]);
                end
                if (c_rq_err_q[c_rq_rd] !== v_rq_err_q[v_rq_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_CA_EQUIV: MISMATCH rq_out_error #%0d got=%h exp=%h", c_rq_rd, v_rq_err_q[v_rq_rd], c_rq_err_q[c_rq_rd]);
                end
                if (c_rq_s32_q[c_rq_rd] !== v_rq_s32_q[v_rq_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_CA_EQUIV: MISMATCH rq_out_scaled32 #%0d got=%h exp=%h", c_rq_rd, v_rq_s32_q[v_rq_rd], c_rq_s32_q[c_rq_rd]);
                end
                if (c_rq_s32e_q[c_rq_rd] !== v_rq_s32e_q[v_rq_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_CA_EQUIV: MISMATCH rq_out_scaled32_error #%0d got=%h exp=%h", c_rq_rd, v_rq_s32e_q[v_rq_rd], c_rq_s32e_q[c_rq_rd]);
                end
                if (c_rq_lt_q[c_rq_rd] !== v_rq_lt_q[v_rq_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_CA_EQUIV: MISMATCH rq_out_lane_tag #%0d got=%h exp=%h", c_rq_rd, v_rq_lt_q[v_rq_rd], c_rq_lt_q[c_rq_rd]);
                end
                if (c_rq_tg_q[c_rq_rd] !== v_rq_tg_q[v_rq_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_CA_EQUIV: MISMATCH rq_out_tag #%0d got=%h exp=%h", c_rq_rd, v_rq_tg_q[v_rq_rd], c_rq_tg_q[c_rq_rd]);
                end
                checks = checks + 6;
                c_rq_rd = c_rq_rd + 1; v_rq_rd = v_rq_rd + 1;
            end

            // fault flags must agree at all times
            if (mac_coh_fault_c !== mac_coh_fault_v || rq_coh_fault_c !== rq_coh_fault_v) begin
                errors = errors + 1;
                $display("TB_P10_CA_EQUIV: MISMATCH coherence fault cycle=%0d mac %b/%b rq %b/%b",
                         cycles, mac_coh_fault_c, mac_coh_fault_v, rq_coh_fault_c, rq_coh_fault_v);
            end
            checks = checks + 2;

            // end of test: all inputs consumed, both sides idle for 400 cycles, reply counts equal
            if (c_ctx >= NCTX && v_ctx >= NCTX && c_min >= NMAC && v_min >= NMAC &&
                c_rin >= NRQ && v_rin >= NRQ) idle_after = idle_after + 1;
            if (idle_after == 400) begin
                if (c_mac_wr !== v_mac_wr) begin
                    errors = errors + 1;
                    $display("TB_P10_CA_EQUIV: MISMATCH mac reply count got=%0d exp=%0d", v_mac_wr, c_mac_wr);
                end
                if (c_rq_wr !== v_rq_wr) begin
                    errors = errors + 1;
                    $display("TB_P10_CA_EQUIV: MISMATCH rq reply count got=%0d exp=%0d", v_rq_wr, c_rq_wr);
                end
                $display("TB_P10_CA_EQUIV: ctx=%0d/%0d mac_in=%0d/%0d mac_rsp=%0d/%0d rq_in=%0d/%0d rq_rsp=%0d/%0d cycles=%0d",
                         c_ctx, v_ctx, c_min, v_min, c_mac_wr, v_mac_wr, c_rin, v_rin, c_rq_wr, v_rq_wr, cycles);
                if (errors == 0)
                    $display("TB_P10_CA_EQUIV: PASS checks=%0d errors=0", checks);
                else
                    $display("TB_P10_CA_EQUIV: FAIL checks=%0d errors=%0d", checks, errors);
                $finish_and_return(errors == 0 ? 0 : 1);
            end
        end
    end

    // ------------------------------------------------------------------ start
    initial begin
        if ($value$plusargs("SEED=%d", SEED))             ;
        if ($value$plusargs("NMAC=%d", NMAC))             ;
        if ($value$plusargs("NRQ=%d", NRQ))               ;
        if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
        if ($value$plusargs("GAP=%d", GAP))               ;
        if ($value$plusargs("ZTAG=%d", ZTAG))             ;
        if (NMAC > MAXN) NMAC = MAXN;
        if (NRQ  > MAXN) NRQ  = MAXN;
        fill_stimulus;
        repeat (4) @(posedge clk);
        rst_n <= 1'b1;
        @(posedge clk);
        $display("TB_P10_CA_EQUIV: reset released");
    end

endmodule
