// Self-checking unit TB for eits_numeric_boundary: four independent channels
// (dot16, mac_pe, requant_lane, lif_lane) at the staged external boundary.
`timescale 1ns/1ps
module tb_eits_numeric_boundary;
    reg clk = 0, rst_n = 0;
    reg dot_in_valid = 0;
    wire dot_in_ready, dot_out_valid;
    reg dot_out_ready = 1;
    reg [127:0] dot_activation = 0, dot_weight = 0;
    reg [31:0] dot_in_tag = 0;
    wire signed [31:0] dot_sum;
    wire [31:0] dot_out_tag;
    reg pe_ctx_valid = 0;
    wire pe_ctx_ready;
    reg signed [31:0] pe_bias = 0;
    reg pe_in_valid = 0, pe_in_first = 0, pe_in_last = 0, pe_out_ready = 1;
    wire pe_in_ready, pe_out_valid, pe_out_error, pe_busy;
    reg [127:0] pe_activation = 0, pe_weight = 0;
    reg [31:0] pe_in_tag = 0;
    wire signed [31:0] pe_acc;
    wire [31:0] pe_out_tag;
    reg rq_in_valid = 0, rq_out_ready = 1, rq_relu = 0;
    wire rq_in_ready, rq_out_valid, rq_out_error;
    reg signed [31:0] rq_acc = 0;
    reg [23:0] rq_multiplier = 0;
    reg [5:0] rq_shift = 0;
    reg [31:0] rq_in_tag = 0;
    wire signed [7:0] rq_value;
    wire [31:0] rq_out_tag;
    wire signed [31:0] rq_scaled32;
    wire rq_scaled32_error;
    reg lif_in_valid = 0, lif_out_ready = 1, lif_state_valid = 0;
    wire lif_in_ready, lif_out_valid, lif_out_error;
    reg signed [15:0] lif_old_state = 0;
    reg signed [31:0] lif_current = 0;
    reg [15:0] lif_threshold = 0;
    reg [31:0] lif_in_tag = 0;
    wire signed [15:0] lif_state;
    wire lif_spike, lif_saturated;
    wire [31:0] lif_out_tag;
    integer i, j, errors = 0, checks = 0;
    integer exp;
    reg [127:0] a, w;

    always #5 clk = ~clk;

    eits_numeric_boundary u (
        .clk(clk), .rst_n(rst_n),
        .dot_in_valid(dot_in_valid), .dot_out_ready(dot_out_ready),
        .dot_in_ready(dot_in_ready), .dot_out_valid(dot_out_valid),
        .dot_activation(dot_activation), .dot_weight(dot_weight),
        .dot_in_tag(dot_in_tag), .dot_sum(dot_sum), .dot_out_tag(dot_out_tag),
        .pe_ctx_valid(pe_ctx_valid), .pe_ctx_ready(pe_ctx_ready), .pe_bias(pe_bias),
        .pe_in_valid(pe_in_valid), .pe_in_first(pe_in_first), .pe_in_last(pe_in_last),
        .pe_out_ready(pe_out_ready), .pe_in_ready(pe_in_ready), .pe_out_valid(pe_out_valid),
        .pe_out_error(pe_out_error), .pe_busy(pe_busy), .pe_activation(pe_activation),
        .pe_weight(pe_weight), .pe_in_tag(pe_in_tag), .pe_acc(pe_acc), .pe_out_tag(pe_out_tag),
        .rq_in_valid(rq_in_valid), .rq_out_ready(rq_out_ready), .rq_relu(rq_relu),
        .rq_in_ready(rq_in_ready), .rq_out_valid(rq_out_valid), .rq_out_error(rq_out_error),
        .rq_acc(rq_acc), .rq_multiplier(rq_multiplier), .rq_shift(rq_shift),
        .rq_in_tag(rq_in_tag), .rq_value(rq_value), .rq_out_tag(rq_out_tag),
        .rq_scaled32(rq_scaled32), .rq_scaled32_error(rq_scaled32_error),
        .lif_in_valid(lif_in_valid), .lif_out_ready(lif_out_ready), .lif_state_valid(lif_state_valid),
        .lif_in_ready(lif_in_ready), .lif_out_valid(lif_out_valid), .lif_out_error(lif_out_error),
        .lif_old_state(lif_old_state), .lif_current(lif_current), .lif_threshold(lif_threshold),
        .lif_in_tag(lif_in_tag), .lif_state(lif_state), .lif_spike(lif_spike),
        .lif_saturated(lif_saturated), .lif_out_tag(lif_out_tag));

    function integer dot_ref(input [127:0] aa, input [127:0] bb);
        integer t, q;
        begin
            t = 0;
            for (q = 0; q < 16; q = q + 1)
                t = t + $signed(aa[q*8 +: 8]) * $signed(bb[q*8 +: 8]);
            dot_ref = t;
        end
    endfunction

    initial begin
        @(negedge clk); rst_n = 0; repeat (2) @(posedge clk);
        @(negedge clk); rst_n = 1; repeat (2) @(posedge clk);
        // dot channel: 5 random vectors
        for (i = 0; i < 5; i = i + 1) begin
            a = {16{$random}}; w = {16{$random}};
            @(negedge clk); dot_in_valid = 1; dot_activation = a; dot_weight = w; dot_in_tag = i;
            @(posedge clk); while (!dot_in_ready) @(posedge clk);
            @(negedge clk); dot_in_valid = 0;
            while (!dot_out_valid) @(posedge clk);
            @(negedge clk); checks = checks + 1;
            exp = dot_ref(a, w);
            if (dot_sum !== exp[31:0]) begin errors = errors + 1;
                $display("TB_NB: MISMATCH dot=%0d exp=%0d", dot_sum, exp); end
            if (dot_out_tag !== i) begin errors = errors + 1;
                $display("TB_NB: MISMATCH dot tag"); end
            @(posedge clk);
        end
        // PE channel: context + 2-block chain
        @(negedge clk); pe_ctx_valid = 1; pe_bias = 32'sd1000;
        @(posedge clk); while (!pe_ctx_ready) @(posedge clk);
        @(negedge clk); pe_ctx_valid = 0; repeat (2) @(posedge clk);
        exp = 1000;
        for (i = 0; i < 2; i = i + 1) begin
            a = {16{$random}}; w = {16{$random}};
            exp = exp + dot_ref(a, w);
            @(negedge clk); pe_in_valid = 1; pe_activation = a; pe_weight = w;
            pe_in_first = (i == 0); pe_in_last = (i == 1); pe_in_tag = 32'h77;
            @(posedge clk); while (!pe_in_ready) @(posedge clk);
            @(negedge clk); pe_in_valid = 0;
        end
        while (!pe_out_valid) @(posedge clk);
        @(negedge clk); checks = checks + 1;
        if (pe_acc !== exp[31:0]) begin errors = errors + 1;
            $display("TB_NB: MISMATCH pe=%0d exp=%0d", pe_acc, exp); end
        if (pe_out_error) begin errors = errors + 1; $display("TB_NB: MISMATCH pe error"); end
        @(posedge clk);
        // RQ channel: directed rerun of A6.1 rows
        for (i = 0; i < 9; i = i + 1) begin
            case (i)
                0: begin rq_acc = 32'sd5; rq_multiplier = 24'd1; rq_shift = 6'd1; rq_relu = 0; end
                1: begin rq_acc = 32'sd3; rq_multiplier = 24'd1; rq_shift = 6'd1; rq_relu = 0; end
                2: begin rq_acc = -32'sd5; rq_multiplier = 24'd1; rq_shift = 6'd1; rq_relu = 0; end
                3: begin rq_acc = 32'sd2; rq_multiplier = 24'd1; rq_shift = 6'd2; rq_relu = 0; end
                4: begin rq_acc = 32'sd6; rq_multiplier = 24'd1; rq_shift = 6'd2; rq_relu = 0; end
                5: begin rq_acc = 32'sd1000; rq_multiplier = 24'd1; rq_shift = 6'd0; rq_relu = 0; end
                6: begin rq_acc = -32'sd1000; rq_multiplier = 24'd1; rq_shift = 6'd0; rq_relu = 0; end
                7: begin rq_acc = -32'sd1000; rq_multiplier = 24'd1; rq_shift = 6'd0; rq_relu = 1; end
                default: begin rq_acc = 32'sd5; rq_multiplier = 24'd3; rq_shift = 6'd56; rq_relu = 0; end
            endcase
            rq_in_tag = 32'h900 + i;
            @(negedge clk); rq_in_valid = 1;
            @(posedge clk); while (!rq_in_ready) @(posedge clk);
            @(negedge clk); rq_in_valid = 0;
            while (!rq_out_valid) @(posedge clk);
            @(negedge clk); checks = checks + 1;
            case (i)
                0: exp = 2; 1: exp = 2; 2: exp = -2; 3: exp = 0; 4: exp = 2;
                5: exp = 127; 6: exp = -128; 7: exp = 0; default: exp = 0;
            endcase
            if ($signed(rq_value) !== exp) begin errors = errors + 1;
                $display("TB_NB: MISMATCH rq i=%0d value=%0d exp=%0d", i, rq_value, exp); end
            if (rq_out_error !== (i == 8)) begin errors = errors + 1;
                $display("TB_NB: MISMATCH rq i=%0d error=%0d", i, rq_out_error); end
            if (rq_out_tag !== 32'h900 + i) begin errors = errors + 1;
                $display("TB_NB: MISMATCH rq tag"); end
            @(posedge clk);
        end
        // LIF channel: directed A6.4 rows
        begin : lif_rows
            integer k;
            for (k = 0; k < 4; k = k + 1) begin
                lif_state_valid = 1;
                case (k)
                    0: begin lif_old_state = 16'sd1000; lif_current = 32'sd0; lif_threshold = 16'd2000; end
                    1: begin lif_old_state = -16'sd2; lif_current = 32'sd0; lif_threshold = 16'd100; end
                    2: begin lif_old_state = 16'sd0; lif_current = 32'sd9000; lif_threshold = 16'd1000; end
                    default: begin lif_old_state = -16'sd32768; lif_current = 32'h80000000; lif_threshold = 16'd1; end
                endcase
                lif_in_tag = 32'hA00 + k;
                @(negedge clk); lif_in_valid = 1;
                @(posedge clk); while (!lif_in_ready) @(posedge clk);
                @(negedge clk); lif_in_valid = 0;
                while (!lif_out_valid) @(posedge clk);
                @(negedge clk); checks = checks + 1;
                case (k)
                    0: exp = 875;
                    1: exp = -1;
                    2: exp = 8000;
                    default: exp = -32768;
                endcase
                if ($signed(lif_state) !== exp) begin errors = errors + 1;
                    $display("TB_NB: MISMATCH lif k=%0d state=%0d exp=%0d", k, lif_state, exp); end
                @(posedge clk);
            end
        end
        if (errors == 0) $display("TB_NB: PASS checks=%0d errors=0", checks);
        else $display("TB_NB: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #20000000; $display("TB_NB: FAIL watchdog"); $fatal(1); end
endmodule
