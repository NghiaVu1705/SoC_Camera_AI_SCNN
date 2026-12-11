// Self-checking unit TB for eits_mean_vector (A6.5): MEAN36/MEAN2, packet errors 1..5,
// credits, candidate/pubic guard separation, final-sample backpressure.
`timescale 1ns/1ps
module tb_eits_mean_vector;
    reg clk = 0, rst_n = 0;
    reg guard_failed = 0, guard_kill = 0;
    reg in_valid = 0;
    wire in_ready;
    reg [1:0] in_kind = 0;
    reg in_first = 0, in_last = 0;
    reg [5:0] in_sample_index = 0;
    reg [95:0] in_value = 0;
    reg [11:0] in_lane_mask = 0, in_source_error = 0;
    reg [31:0] in_tag = 0;
    wire out_valid;
    reg out_ready = 1;
    wire [1:0] out_kind;
    wire [95:0] out_value;
    wire [11:0] out_lane_mask, out_error;
    wire [31:0] out_tag;
    wire [5:0] out_count;
    wire candidate_in_ready, candidate_out_valid;
    wire [1:0] credits_used;
    wire empty, fault, packet_fault_now, local_fault_sticky;
    wire diagnostic_valid;
    wire [7:0] diagnostic_code;
    wire [31:0] diagnostic_tag, diagnostic_expected_tag;
    wire [5:0] diagnostic_sample_index;

    integer i, l, s, errors = 0, checks = 0, seed, nerr;
    reg [95:0] pkt [0:40];
    reg [11:0] pmask, perr;
    reg [1:0] pkind;
    reg [31:0] ptag;
    integer pn;
    reg [95:0] e_val;
    reg [11:0] e_mask, e_err;
    integer sum;
    integer biased, t, mean;

    always #5 clk = ~clk;

    eits_mean_vector u (
        .clk(clk), .rst_n(rst_n), .guard_failed(guard_failed), .guard_kill(guard_kill),
        .in_valid(in_valid), .in_ready(in_ready), .in_kind(in_kind), .in_first(in_first),
        .in_last(in_last), .in_sample_index(in_sample_index), .in_value(in_value),
        .in_lane_mask(in_lane_mask), .in_source_error(in_source_error), .in_tag(in_tag),
        .out_valid(out_valid), .out_ready(out_ready), .out_kind(out_kind),
        .out_value(out_value), .out_lane_mask(out_lane_mask), .out_error(out_error),
        .out_tag(out_tag), .out_count(out_count), .candidate_in_ready(candidate_in_ready),
        .candidate_out_valid(candidate_out_valid), .credits_used(credits_used), .empty(empty),
        .fault(fault), .packet_fault_now(packet_fault_now), .local_fault_sticky(local_fault_sticky),
        .diagnostic_valid(diagnostic_valid), .diagnostic_code(diagnostic_code),
        .diagnostic_tag(diagnostic_tag), .diagnostic_expected_tag(diagnostic_expected_tag),
        .diagnostic_sample_index(diagnostic_sample_index));

    task reset_dut;
        begin
            @(negedge clk); rst_n = 0; in_valid = 0; guard_failed = 0; guard_kill = 0; out_ready = 1;
            repeat (2) @(posedge clk);
            @(negedge clk); rst_n = 1;
            repeat (2) @(posedge clk);
        end
    endtask

    task send_sample(input [1:0] kind, input first, input last, input [5:0] idx,
                     input [95:0] val, input [11:0] mask, input [11:0] serr, input [31:0] tag);
        begin
            @(negedge clk);
            in_valid = 1; in_kind = kind; in_first = first; in_last = last;
            in_sample_index = idx; in_value = val; in_lane_mask = mask;
            in_source_error = serr; in_tag = tag;
            @(posedge clk);
            while (!in_ready) @(posedge clk);
            @(negedge clk); in_valid = 0;
        end
    endtask

    task send_bad_sample(input [1:0] kind, input first, input last, input [5:0] idx,
                         input [95:0] val, input [11:0] mask, input [11:0] serr, input [31:0] tag);
        begin
            @(negedge clk);
            in_valid = 1; in_kind = kind; in_first = first; in_last = last;
            in_sample_index = idx; in_value = val; in_lane_mask = mask;
            in_source_error = serr; in_tag = tag;
            @(posedge clk);
            @(negedge clk); in_valid = 0;
        end
    endtask

    task compute_expected;
        begin
            e_val = 0; e_err = 0;
            for (l = 0; l < 12; l = l + 1) begin
                sum = 0;
                for (s = 0; s < pn; s = s + 1)
                    sum = sum + pkt[s][l*8 +: 8];
                biased = sum + ((pkind == 0) ? 18 : 1);
                if (pkind == 0) begin
                    t = biased >> 2;
                    mean = (t * 1821) >> 14;
                end else begin
                    mean = biased >> 1;
                end
                if (pmask[l]) e_val[l*8 +: 8] = mean[7:0];
            end
            e_mask = pmask;
            for (s = 0; s < pn; s = s + 1)
                e_err = e_err | (perr & pmask);
        end
    endtask

    task run_packet(input [1:0] kind, input [31:0] tag, input [11:0] mask,
                    input [11:0] serr, input integer nsamp);
        begin
            pkind = kind; ptag = tag; pmask = mask; perr = serr; pn = nsamp;
            for (s = 0; s < nsamp; s = s + 1) begin
                for (l = 0; l < 12; l = l + 1) pkt[s][l*8 +: 8] = $random(seed) & 8'h7f;
                send_sample(kind, (s == 0), (s == nsamp - 1), s[5:0], pkt[s], mask, (s == 0 ? serr : 12'd0), tag);
            end
            while (!out_valid) @(posedge clk);
            @(negedge clk);
            compute_expected();
            checks = checks + 1;
            if (out_value !== e_val) begin errors = errors + 1;
                $display("TB_MEAN: MISMATCH tag=%h value=%h exp=%h", tag, out_value, e_val); end
            if (out_lane_mask !== e_mask) begin errors = errors + 1;
                $display("TB_MEAN: MISMATCH mask=%h exp=%h", out_lane_mask, e_mask); end
            if (out_error !== e_err) begin errors = errors + 1;
                $display("TB_MEAN: MISMATCH error=%h exp=%h", out_error, e_err); end
            if (out_kind !== kind) begin errors = errors + 1;
                $display("TB_MEAN: MISMATCH kind=%0d exp=%0d", out_kind, kind); end
            if (out_tag !== tag) begin errors = errors + 1;
                $display("TB_MEAN: MISMATCH tag=%h exp=%h", out_tag, tag); end
            if (out_count !== (kind == 0 ? 6'd36 : 6'd2)) begin errors = errors + 1;
                $display("TB_MEAN: MISMATCH count=%0d exp=%0d", out_count, (kind == 0 ? 36 : 2)); end
            @(posedge clk);
        end
    endtask

    initial begin
        if (!$value$plusargs("SEED=%d", seed)) seed = 13;
        reset_dut();
        // directed examples from A6.5
        pn = 36; pkind = 0; pmask = 12'hFFF; perr = 0;
        for (s = 0; s < 36; s = s + 1) pkt[s] = 96'd0;
        pkt[0][7:0] = 8'd17;
        // sum17 -> 0
        for (s = 0; s < 36; s = s + 1) send_sample(2'd0, s == 0, s == 35, s, pkt[s], 12'hFFF, 0, 32'h100);
        while (!out_valid) @(posedge clk);
        checks = checks + 1;
        if (out_value[7:0] !== 8'd0) begin errors = errors + 1;
            $display("TB_MEAN: MISMATCH sum17=%0d exp=0", out_value[7:0]); end
        @(posedge clk);
        // sum18 -> 1 ; sum53 -> 1 ; sum54 -> 2 ; sum4572 -> 127
        for (i = 0; i < 4; i = i + 1) begin
            for (s = 0; s < 36; s = s + 1) pkt[s] = 96'd0;
            case (i)
                0: pkt[0][7:0] = 8'd18;
                1: begin pkt[0][7:0] = 8'd53; end
                2: begin pkt[0][7:0] = 8'd54; end
                3: begin pkt[0][7:0] = 8'd127; pkt[1][7:0] = 8'd127; end
            endcase
            if (i == 3) begin
                pn = 36;
                for (s = 0; s < 36; s = s + 1) pkt[s] = 96'h7f;
            end
            for (s = 0; s < 36; s = s + 1) send_sample(2'd0, s == 0, s == 35, s, pkt[s], 12'hFFF, 0, 32'h200 + i);
            while (!out_valid) @(posedge clk); @(negedge clk);
            compute_expected();
            checks = checks + 1;
            if (out_value !== e_val) begin errors = errors + 1;
                $display("TB_MEAN: MISMATCH directed i=%0d value=%h exp=%h", i, out_value, e_val); end
            @(posedge clk);
        end
        // random packets
        for (i = 0; i < 120; i = i + 1) begin
            if ((i % 2) == 0) run_packet(2'd0, i, $random(seed), $random(seed), 36);
            else run_packet(2'd1, i, $random(seed), $random(seed), 2);
            if (errors > 10) begin $display("TB_MEAN: FAIL too many errors"); $fatal(1); end
        end
        // error code 1: bad kind
        reset_dut();
        send_bad_sample(2'd2, 1, 0, 0, 96'd0, 12'hFFF, 0, 32'hE1);
        checks = checks + 1;
        if (!local_fault_sticky || diagnostic_code !== 8'd1) begin errors = errors + 1;
            $display("TB_MEAN: MISMATCH code1 sticky=%0d code=%0d", local_fault_sticky, diagnostic_code); end
        // code 2: sequence
        reset_dut();
        send_sample(2'd0, 1, 0, 0, 96'd0, 12'hFFF, 0, 32'hE2);
        send_bad_sample(2'd0, 0, 0, 3, 96'd0, 12'hFFF, 0, 32'hE2);
        checks = checks + 1;
        if (diagnostic_code !== 8'd2) begin errors = errors + 1;
            $display("TB_MEAN: MISMATCH code2 code=%0d", diagnostic_code); end
        // code 3: kind change mid packet
        reset_dut();
        send_sample(2'd0, 1, 0, 0, 96'd0, 12'hFFF, 0, 32'hE3);
        send_bad_sample(2'd1, 0, 0, 1, 96'd0, 12'hFFF, 0, 32'hE3);
        checks = checks + 1;
        if (diagnostic_code !== 8'd3) begin errors = errors + 1;
            $display("TB_MEAN: MISMATCH code3 code=%0d", diagnostic_code); end
        // code 4: duplicate first tag against a retained old record
        reset_dut();
        out_ready = 0;
        send_sample(2'd1, 1, 0, 0, 96'd0, 12'hFFF, 0, 32'hE4);
        send_sample(2'd1, 0, 1, 1, 96'd0, 12'hFFF, 0, 32'hE4);
        repeat (3) @(posedge clk);
        send_bad_sample(2'd1, 1, 0, 0, 96'd0, 12'hFFF, 0, 32'hE4);
        checks = checks + 1;
        if (diagnostic_code !== 8'd4) begin errors = errors + 1;
            $display("TB_MEAN: MISMATCH code4 code=%0d", diagnostic_code); end
        out_ready = 1;
        // code 5: negative lane
        reset_dut();
        send_bad_sample(2'd0, 1, 0, 0, 96'h00000000000000000000000080, 12'hFFF, 0, 32'hE5);
        checks = checks + 1;
        if (diagnostic_code !== 8'd5) begin errors = errors + 1;
            $display("TB_MEAN: MISMATCH code5 code=%0d", diagnostic_code); end
        // guard: F and K block public handshake, candidate capacity stays
        reset_dut();
        guard_failed = 1;
        @(negedge clk); in_valid = 1; in_kind = 0; in_first = 1; in_last = 0;
        in_sample_index = 0; in_value = 0; in_lane_mask = 12'hFFF; in_tag = 32'hF0;
        @(posedge clk);
        checks = checks + 1;
        if (in_ready !== 0 || candidate_in_ready !== 1) begin errors = errors + 1;
            $display("TB_MEAN: MISMATCH guardF in_ready=%0d cand=%0d", in_ready, candidate_in_ready); end
        @(negedge clk); in_valid = 0; guard_failed = 0; guard_kill = 1;
        @(negedge clk); in_valid = 1; @(posedge clk);
        checks = checks + 1;
        if (in_ready !== 0) begin errors = errors + 1;
            $display("TB_MEAN: MISMATCH guardK in_ready=%0d", in_ready); end
        @(negedge clk); in_valid = 0; guard_kill = 0;
        // final-sample backpressure with output held
        reset_dut();
        out_ready = 0;
        for (s = 0; s < 36; s = s + 1) begin
            send_sample(2'd0, s == 0, s == 35, s, 96'd0, 12'hFFF, 0, 32'hB0);
        end
        // wait until output valid and check credits<=3 and empty low
        while (!out_valid) @(posedge clk);
        checks = checks + 1;
        if (credits_used > 3) begin errors = errors + 1;
            $display("TB_MEAN: MISMATCH credits=%0d", credits_used); end
        // start a second packet while output pending: final sample must stall
        for (s = 0; s < 35; s = s + 1)
            send_sample(2'd0, s == 0, 0, s, 96'd0, 12'hFFF, 0, 32'hB1);
        @(negedge clk); in_valid = 1; in_kind = 0; in_first = 0; in_last = 1;
        in_sample_index = 35; in_value = 0; in_lane_mask = 12'hFFF; in_tag = 32'hB1;
        @(posedge clk);
        checks = checks + 1;
        if (in_ready !== 0) begin errors = errors + 1;
            $display("TB_MEAN: MISMATCH final backpressure in_ready=%0d", in_ready); end
        @(negedge clk); in_valid = 0; out_ready = 1;
        repeat (6) @(posedge clk);
        if (errors == 0) $display("TB_MEAN: PASS checks=%0d errors=0", checks);
        else $display("TB_MEAN: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #20000000; $display("TB_MEAN: FAIL watchdog"); $fatal(1); end
endmodule
