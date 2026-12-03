// tb_p10_mean_vector_equiv.v - ordered-stream equivalence TB: eits_p10_mean_vector vs canonical eits_mean_vector.
//
// D1 variant rule / VM-03: the product engine instantiates `eits_p10_mean_vector` (the MEAN36 / MEAN2
// accumulator of the non-conv path); a variant is legal only with a random-equivalence TB against the
// canonical module at transaction level.  Both modules have an identical 34-port interface (verified by a
// port diff before this TB was written).
//
// Method (same skeleton as tb_p10_compute_array_equiv.v): the stimulus is generated once into arrays and
// replayed to both DUTs, each from its own cursor, so a latency difference cannot lose a transaction;
// replies are compared as ordered streams field by field; the sticky fault state is compared at the end;
// a watchdog bounds the run.  `guard_failed`/`guard_kill` are tied low (the top ORs the real guards).
//
// Verdict: TB_P10_MV_EQ: PASS|FAIL checks=<n> errors=<n>.  Exit 0 only on PASS.

`timescale 1ns/1ps

module tb_p10_mean_vector_equiv;

    localparam integer MAXN = 512;
    integer SEED = 1, N = 200, MAX_CYCLES = 200000;
    integer cycles = 0, checks = 0, errors = 0;
    integer c_in = 0, v_in = 0, c_wr = 0, v_wr = 0, c_rd = 0, v_rd = 0;

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #5 clk = ~clk;

    reg [1:0]  q_kind  [0:MAXN-1];
    reg        q_first [0:MAXN-1];
    reg        q_last  [0:MAXN-1];
    reg [5:0]  q_idx   [0:MAXN-1];
    reg [95:0] q_val   [0:MAXN-1];
    reg [11:0] q_mask  [0:MAXN-1];
    reg [11:0] q_serr  [0:MAXN-1];
    reg [31:0] q_tag   [0:MAXN-1];

    // canonical
    wire        c_in_ready, c_out_valid;
    wire [1:0]  c_out_kind;
    wire [95:0] c_out_value;
    wire [11:0] c_out_mask, c_out_error;
    wire [31:0] c_out_tag;
    wire [5:0]  c_out_count;
    wire        c_fault, c_pfnow, c_lfault;
    wire [1:0]  c_credits;
    wire        c_empty;
    wire        c_dv;
    wire [7:0]  c_dcode;
    wire [31:0] c_dtag, c_dexp;
    wire [5:0]  c_didx;
    wire        c_cand_ready, c_cand_valid;
    // variant
    wire        v_in_ready, v_out_valid;
    wire [1:0]  v_out_kind;
    wire [95:0] v_out_value;
    wire [11:0] v_out_mask, v_out_error;
    wire [31:0] v_out_tag;
    wire [5:0]  v_out_count;
    wire        v_fault, v_pfnow, v_lfault;
    wire [1:0]  v_credits;
    wire        v_empty;
    wire        v_dv;
    wire [7:0]  v_dcode;
    wire [31:0] v_dtag, v_dexp;
    wire [5:0]  v_didx;
    wire        v_cand_ready, v_cand_valid;

    reg        c_in_valid = 1'b0, v_in_valid = 1'b0;
    reg [1:0]  c_kind = 2'd0, v_kind = 2'd0;
    reg        c_first = 1'b0, v_first = 1'b0, c_last = 1'b0, v_last = 1'b0;
    reg [5:0]  c_idx = 6'd0, v_idx = 6'd0;
    reg [95:0] c_val = 96'd0, v_val = 96'd0;
    reg [11:0] c_mask = 12'd0, v_mask = 12'd0, c_serr = 12'd0, v_serr = 12'd0;
    reg [31:0] c_tag = 32'd0, v_tag = 32'd0;
    reg        c_out_ready = 1'b1, v_out_ready = 1'b1;

    eits_mean_vector u_ref (
        .clk(clk), .rst_n(rst_n), .guard_failed(1'b0), .guard_kill(1'b0),
        .in_valid(c_in_valid), .in_ready(c_in_ready), .in_kind(c_kind),
        .in_first(c_first), .in_last(c_last), .in_sample_index(c_idx),
        .in_value(c_val), .in_lane_mask(c_mask), .in_source_error(c_serr), .in_tag(c_tag),
        .out_valid(c_out_valid), .out_ready(c_out_ready), .out_kind(c_out_kind),
        .out_value(c_out_value), .out_lane_mask(c_out_mask), .out_error(c_out_error),
        .out_tag(c_out_tag), .out_count(c_out_count),
        .candidate_in_ready(c_cand_ready), .candidate_out_valid(c_cand_valid),
        .credits_used(c_credits), .empty(c_empty), .fault(c_fault),
        .packet_fault_now(c_pfnow), .local_fault_sticky(c_lfault),
        .diagnostic_valid(c_dv), .diagnostic_code(c_dcode), .diagnostic_tag(c_dtag),
        .diagnostic_expected_tag(c_dexp), .diagnostic_sample_index(c_didx)
    );
    eits_p10_mean_vector u_var (
        .clk(clk), .rst_n(rst_n), .guard_failed(1'b0), .guard_kill(1'b0),
        .in_valid(v_in_valid), .in_ready(v_in_ready), .in_kind(v_kind),
        .in_first(v_first), .in_last(v_last), .in_sample_index(v_idx),
        .in_value(v_val), .in_lane_mask(v_mask), .in_source_error(v_serr), .in_tag(v_tag),
        .out_valid(v_out_valid), .out_ready(v_out_ready), .out_kind(v_out_kind),
        .out_value(v_out_value), .out_lane_mask(v_out_mask), .out_error(v_out_error),
        .out_tag(v_out_tag), .out_count(v_out_count),
        .candidate_in_ready(v_cand_ready), .candidate_out_valid(v_cand_valid),
        .credits_used(v_credits), .empty(v_empty), .fault(v_fault),
        .packet_fault_now(v_pfnow), .local_fault_sticky(v_lfault),
        .diagnostic_valid(v_dv), .diagnostic_code(v_dcode), .diagnostic_tag(v_dtag),
        .diagnostic_expected_tag(v_dexp), .diagnostic_sample_index(v_didx)
    );

    // ordered reply queues
    reg [1:0]  c_q_kind [0:MAXN-1];
    reg [95:0] c_q_val  [0:MAXN-1];
    reg [11:0] c_q_mask [0:MAXN-1], c_q_err [0:MAXN-1];
    reg [31:0] c_q_tag  [0:MAXN-1];
    reg [5:0]  c_q_cnt  [0:MAXN-1];
    reg [1:0]  v_q_kind [0:MAXN-1];
    reg [95:0] v_q_val  [0:MAXN-1];
    reg [11:0] v_q_mask [0:MAXN-1], v_q_err [0:MAXN-1];
    reg [31:0] v_q_tag  [0:MAXN-1];
    reg [5:0]  v_q_cnt  [0:MAXN-1];

    always @* begin
        c_in_valid = rst_n && (c_in < N);
        c_kind = q_kind[c_in < N ? c_in : 0];  c_first = q_first[c_in < N ? c_in : 0];
        c_last = q_last[c_in < N ? c_in : 0];  c_idx = q_idx[c_in < N ? c_in : 0];
        c_val  = q_val[c_in < N ? c_in : 0];   c_mask = q_mask[c_in < N ? c_in : 0];
        c_serr = q_serr[c_in < N ? c_in : 0];  c_tag = q_tag[c_in < N ? c_in : 0];
        v_in_valid = rst_n && (v_in < N);
        v_kind = q_kind[v_in < N ? v_in : 0];  v_first = q_first[v_in < N ? v_in : 0];
        v_last = q_last[v_in < N ? v_in : 0];  v_idx = q_idx[v_in < N ? v_in : 0];
        v_val  = q_val[v_in < N ? v_in : 0];   v_mask = q_mask[v_in < N ? v_in : 0];
        v_serr = q_serr[v_in < N ? v_in : 0];  v_tag = q_tag[v_in < N ? v_in : 0];
    end

    reg [3:0] bp = 4'h9;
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
                c_q_kind[c_wr] = c_out_kind; c_q_val[c_wr] = c_out_value; c_q_mask[c_wr] = c_out_mask;
                c_q_err[c_wr] = c_out_error; c_q_tag[c_wr] = c_out_tag;  c_q_cnt[c_wr] = c_out_count;
                c_wr = c_wr + 1;
            end
            if (v_out_valid && v_out_ready) begin
                v_q_kind[v_wr] = v_out_kind; v_q_val[v_wr] = v_out_value; v_q_mask[v_wr] = v_out_mask;
                v_q_err[v_wr] = v_out_error; v_q_tag[v_wr] = v_out_tag;  v_q_cnt[v_wr] = v_out_count;
                v_wr = v_wr + 1;
            end
            while ((c_rd < c_wr) && (v_rd < v_wr)) begin
                if (c_q_kind[c_rd] !== v_q_kind[v_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_MV_EQ: MISMATCH kind #%0d got=%0d exp=%0d", c_rd, v_q_kind[v_rd], c_q_kind[c_rd]);
                end
                if (c_q_val[c_rd] !== v_q_val[v_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_MV_EQ: MISMATCH value #%0d got=%h exp=%h", c_rd, v_q_val[v_rd], c_q_val[c_rd]);
                end
                if (c_q_mask[c_rd] !== v_q_mask[v_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_MV_EQ: MISMATCH lane_mask #%0d got=%h exp=%h", c_rd, v_q_mask[v_rd], c_q_mask[c_rd]);
                end
                if (c_q_err[c_rd] !== v_q_err[v_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_MV_EQ: MISMATCH error #%0d got=%h exp=%h", c_rd, v_q_err[v_rd], c_q_err[c_rd]);
                end
                if (c_q_tag[c_rd] !== v_q_tag[v_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_MV_EQ: MISMATCH tag #%0d got=%h exp=%h", c_rd, v_q_tag[v_rd], c_q_tag[c_rd]);
                end
                if (c_q_cnt[c_rd] !== v_q_cnt[v_rd]) begin
                    errors = errors + 1;
                    $display("TB_P10_MV_EQ: MISMATCH count #%0d got=%0d exp=%0d", c_rd, v_q_cnt[v_rd], c_q_cnt[c_rd]);
                end
                checks = checks + 6;
                c_rd = c_rd + 1; v_rd = v_rd + 1;
            end
            // the sticky fault state must agree once both sides are drained
            if (c_in >= N && v_in >= N && c_wr == v_wr && c_rd == c_wr && v_rd == v_wr) begin
                if (c_fault !== v_fault) begin
                    errors = errors + 1;
                    $display("TB_P10_MV_EQ: MISMATCH fault got=%0b exp=%0b", v_fault, c_fault);
                end
                if (c_lfault !== v_lfault) begin
                    errors = errors + 1;
                    $display("TB_P10_MV_EQ: MISMATCH local_fault_sticky got=%0b exp=%0b", v_lfault, c_lfault);
                end
                if (c_empty !== v_empty) begin
                    errors = errors + 1;
                    $display("TB_P10_MV_EQ: MISMATCH empty got=%0b exp=%0b", v_empty, c_empty);
                end
                checks = checks + 3;
                $display("TB_P10_MV_EQ: in=%0d/%0d out=%0d/%0d cycles=%0d", c_in, v_in, c_wr, v_wr, cycles);
                if (errors == 0) $display("TB_P10_MV_EQ: PASS checks=%0d errors=0", checks);
                else             $display("TB_P10_MV_EQ: FAIL checks=%0d errors=%0d", checks, errors);
                $finish_and_return(errors == 0 ? 0 : 1);
            end
        end
    end

    always @(posedge clk) begin
        cycles = cycles + 1;
        if (cycles > MAX_CYCLES) begin
            $display("TB_P10_MV_EQ: FAIL watchdog cycles=%0d in=%0d/%0d out=%0d/%0d", cycles, c_in, v_in, c_wr, v_wr);
            $display("TB_P10_MV_EQ: FAIL checks=%0d errors=%0d", checks, errors);
            $finish_and_return(1);
        end
    end

    integer i, r_seed, pkt, cnt, sidx, kind_p, idx_w;
    reg [11:0] mask_p;
    reg [31:0] tag_p;
    reg [95:0] val_p;
    initial begin
        if ($value$plusargs("SEED=%d", SEED)) ;
        if ($value$plusargs("N=%d", N))       ;
        if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
        if (N > MAXN) N = MAXN;
        r_seed = SEED;
        idx_w  = 0;
        pkt    = 0;
        // protocol-legal stream: MEAN36 packets of 36 samples, MEAN2 packets of 2 samples,
        // in_sample_index counts inside the packet, in_first on the first sample, in_last on the
        // last one, kind/tag/lane_mask constant inside a packet, no negative lane (MSB of a masked
        // byte stays 0) and a fresh tag per packet -- see eits_mean_vector packet_code rules.
        while ((idx_w < N) && (pkt < 400)) begin
            kind_p = $random(r_seed) & 1;
            cnt    = kind_p ? 2 : 36;
            mask_p = $random(r_seed);
            tag_p  = {$random(r_seed)} + pkt;
            for (sidx = 0; sidx < cnt && idx_w < N; sidx = sidx + 1) begin
                val_p = {$random(r_seed), $random(r_seed), $random(r_seed)};
                for (i = 0; i < 12; i = i + 1) if (mask_p[i]) val_p[i*8+7] = 1'b0;
                q_kind[idx_w]  = kind_p;
                q_first[idx_w] = (sidx == 0);
                q_last[idx_w]  = (sidx == (cnt - 1));
                q_idx[idx_w]   = sidx;
                q_val[idx_w]   = val_p;
                q_mask[idx_w]  = mask_p;
                q_serr[idx_w]  = $random(r_seed);
                q_tag[idx_w]   = tag_p;
                idx_w = idx_w + 1;
            end
            pkt = pkt + 1;
        end
        $display("TB_P10_MV_EQ: start seed=%0d n=%0d packets=%0d", SEED, N, pkt);
        repeat (4) @(posedge clk);
        rst_n <= 1'b1;
        @(posedge clk);
    end

endmodule
