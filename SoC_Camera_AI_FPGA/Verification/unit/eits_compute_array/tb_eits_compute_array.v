// Self-checking unit TB for eits_compute_array: 12 atomic MAC lanes + 12 RQ lanes.
`timescale 1ns/1ps
module tb_eits_compute_array;
    reg clk = 0, rst_n = 0;
    reg mac_ctx_valid = 0;
    wire mac_ctx_ready;
    reg [383:0] mac_ctx_bias = 0;
    reg mac_in_valid = 0;
    wire mac_in_ready;
    reg [1535:0] mac_in_activation = 0, mac_in_weight = 0;
    reg mac_in_first = 0, mac_in_last = 0;
    reg [31:0] mac_in_tag = 0;
    wire mac_out_valid;
    reg mac_out_ready = 1;
    wire [383:0] mac_out_acc;
    wire [11:0] mac_out_error;
    wire [383:0] mac_out_lane_tag;
    wire [31:0] mac_out_tag;
    wire mac_busy, mac_coherence_fault;
    reg rq_in_valid = 0;
    wire rq_in_ready;
    reg [383:0] rq_in_acc = 0;
    reg [287:0] rq_in_multiplier = 0;
    reg [71:0] rq_in_shift = 0;
    reg [11:0] rq_in_relu = 0;
    reg [31:0] rq_in_tag = 0;
    wire rq_out_valid;
    reg rq_out_ready = 1;
    wire [95:0] rq_out_value;
    wire [11:0] rq_out_error, rq_out_scaled32_error;
    wire [383:0] rq_out_scaled32;
    wire [383:0] rq_out_lane_tag;
    wire [31:0] rq_out_tag;
    wire rq_coherence_fault;
    integer i, l, errors = 0, checks = 0, seed;
    integer dot, total64;
    reg [31:0] e_acc [0:11];
    reg [7:0] e_value [0:11];
    reg e_err [0:11];
    reg [31:0] e_s32 [0:11];
    reg e_s32err [0:11];
    reg [1535:0] act, wgt;
    reg [31:0] bias_v;
    reg signed [63:0] p, q, mag, r, h, rounded;
    reg [63:0] shmask;
    reg [23:0] m;
    reg [5:0] sh;
    reg relu;

    always #5 clk = ~clk;

    eits_compute_array u (
        .clk(clk), .rst_n(rst_n),
        .mac_ctx_valid(mac_ctx_valid), .mac_ctx_ready(mac_ctx_ready),
        .mac_ctx_bias(mac_ctx_bias), .mac_in_valid(mac_in_valid),
        .mac_in_ready(mac_in_ready), .mac_in_activation(mac_in_activation),
        .mac_in_weight(mac_in_weight), .mac_in_first(mac_in_first),
        .mac_in_last(mac_in_last), .mac_in_tag(mac_in_tag),
        .mac_out_valid(mac_out_valid), .mac_out_ready(mac_out_ready),
        .mac_out_acc(mac_out_acc), .mac_out_error(mac_out_error),
        .mac_out_lane_tag(mac_out_lane_tag), .mac_out_tag(mac_out_tag),
        .mac_busy(mac_busy), .mac_coherence_fault(mac_coherence_fault),
        .rq_in_valid(rq_in_valid), .rq_in_ready(rq_in_ready),
        .rq_in_acc(rq_in_acc), .rq_in_multiplier(rq_in_multiplier),
        .rq_in_shift(rq_in_shift), .rq_in_relu(rq_in_relu),
        .rq_in_tag(rq_in_tag), .rq_out_valid(rq_out_valid),
        .rq_out_ready(rq_out_ready), .rq_out_value(rq_out_value),
        .rq_out_error(rq_out_error), .rq_out_scaled32(rq_out_scaled32),
        .rq_out_scaled32_error(rq_out_scaled32_error),
        .rq_out_lane_tag(rq_out_lane_tag), .rq_out_tag(rq_out_tag),
        .rq_coherence_fault(rq_coherence_fault));

    function integer dot_ref(input [127:0] a, input [127:0] b);
        integer t, qq;
        begin
            t = 0;
            for (qq = 0; qq < 16; qq = qq + 1)
                t = t + $signed(a[qq*8 +: 8]) * $signed(b[qq*8 +: 8]);
            dot_ref = t;
        end
    endfunction

    task calc_rq(input signed [31:0] acc, input [23:0] mult, input [5:0] shift,
                 input rl, output [7:0] val, output err, output [31:0] s32,
                 output s32err);
        begin
            p = acc * $signed({1'b0, mult});
            err = (shift > 55);
            rounded = 0;
            if (shift <= 55) begin
                if (shift == 0) rounded = p;
                else begin
                    mag = (p < 0) ? -p : p;
                    q = mag >> shift;
                    shmask = (64'd1 << shift) - 1;
                    r = mag & shmask;
                    h = 64'd1 << (shift - 1);
                    if ((r > h) || ((r == h) && q[0])) q = q + 1;
                    rounded = (p < 0) ? -q : q;
                end
            end
            s32err = err || (rounded > 2147483647) || (rounded < -2147483648);
            s32 = s32err ? 32'd0 : rounded[31:0];
            if (err) val = 0;
            else if (rl && rounded < 0) val = 0;
            else if (rounded > 127) val = 127;
            else if (rounded < -128) val = 8'h80;
            else val = rounded[7:0];
        end
    endtask

    task reset_dut;
        begin
            @(negedge clk); rst_n = 0; mac_ctx_valid = 0; mac_in_valid = 0;
            rq_in_valid = 0; mac_out_ready = 1; rq_out_ready = 1;
            repeat (2) @(posedge clk); @(negedge clk); rst_n = 1; repeat (2) @(posedge clk);
        end
    endtask

    initial begin
        if (!$value$plusargs("SEED=%d", seed)) seed = 23;
        reset_dut();
        // context: 12 random biases
        for (l = 0; l < 12; l = l + 1) mac_ctx_bias[l*32 +: 32] = $random(seed);
        @(negedge clk); mac_ctx_valid = 1;
        @(posedge clk); while (!mac_ctx_ready) @(posedge clk);
        @(negedge clk); mac_ctx_valid = 0;
        repeat (3) @(posedge clk);

        // two-block MAC chain
        act = 0; wgt = 0;
        for (l = 0; l < 12; l = l + 1) begin
            for (i = 0; i < 16; i = i + 1) begin
                act[l*128 + i*8 +: 8] = $random(seed);
                wgt[l*128 + i*8 +: 8] = $random(seed);
            end
            e_acc[l] = mac_ctx_bias[l*32 +: 32] + dot_ref(act[l*128 +: 128], wgt[l*128 +: 128]);
        end
        @(negedge clk); mac_in_valid = 1; mac_in_activation = act; mac_in_weight = wgt;
        mac_in_first = 1; mac_in_last = 0; mac_in_tag = 32'hA0;
        @(posedge clk); while (!mac_in_ready) @(posedge clk);
        @(negedge clk); mac_in_valid = 0;
        act = 0; wgt = 0;
        for (l = 0; l < 12; l = l + 1) begin
            for (i = 0; i < 16; i = i + 1) begin
                act[l*128 + i*8 +: 8] = $random(seed);
                wgt[l*128 + i*8 +: 8] = $random(seed);
            end
            e_acc[l] = e_acc[l] + dot_ref(act[l*128 +: 128], wgt[l*128 +: 128]);
        end
        @(negedge clk); mac_in_valid = 1; mac_in_activation = act; mac_in_weight = wgt;
        mac_in_first = 0; mac_in_last = 1; mac_in_tag = 32'hA0;
        @(posedge clk); while (!mac_in_ready) @(posedge clk);
        @(negedge clk); mac_in_valid = 0;
        while (!mac_out_valid) @(posedge clk);
        @(negedge clk);
        checks = checks + 1;
        for (l = 0; l < 12; l = l + 1) begin
            if (mac_out_acc[l*32 +: 32] !== e_acc[l]) begin errors = errors + 1;
                $display("TB_ARRAY: MISMATCH mac lane=%0d acc=%0d exp=%0d", l, mac_out_acc[l*32 +: 32], e_acc[l]); end
            if (mac_out_lane_tag[l*32 +: 32] !== 32'hA0) begin errors = errors + 1;
                $display("TB_ARRAY: MISMATCH mac lane=%0d tag=%h", l, mac_out_lane_tag[l*32 +: 32]); end
            if (mac_out_error[l]) begin errors = errors + 1;
                $display("TB_ARRAY: MISMATCH mac lane=%0d unexpected error", l); end
        end
        if (mac_out_tag !== 32'hA0) begin errors = errors + 1;
            $display("TB_ARRAY: MISMATCH mac out tag=%h", mac_out_tag); end
        @(posedge clk);

        // RQ directed vector (A6.1 cases across lanes)
        for (l = 0; l < 12; l = l + 1) begin
            case (l)
                0: begin rq_in_acc[l*32 +: 32] = 32'sd5;     rq_in_multiplier[l*24 +: 24] = 24'd1;  rq_in_shift[l*6 +: 6] = 6'd1;  rq_in_relu[l] = 0; end
                1: begin rq_in_acc[l*32 +: 32] = 32'sd3;     rq_in_multiplier[l*24 +: 24] = 24'd1;  rq_in_shift[l*6 +: 6] = 6'd1;  rq_in_relu[l] = 0; end
                2: begin rq_in_acc[l*32 +: 32] = -32'sd5;    rq_in_multiplier[l*24 +: 24] = 24'd1;  rq_in_shift[l*6 +: 6] = 6'd1;  rq_in_relu[l] = 0; end
                3: begin rq_in_acc[l*32 +: 32] = 32'sd2;     rq_in_multiplier[l*24 +: 24] = 24'd1;  rq_in_shift[l*6 +: 6] = 6'd2;  rq_in_relu[l] = 0; end
                4: begin rq_in_acc[l*32 +: 32] = 32'sd6;     rq_in_multiplier[l*24 +: 24] = 24'd1;  rq_in_shift[l*6 +: 6] = 6'd2;  rq_in_relu[l] = 0; end
                5: begin rq_in_acc[l*32 +: 32] = 32'sd1000;  rq_in_multiplier[l*24 +: 24] = 24'd1;  rq_in_shift[l*6 +: 6] = 6'd0;  rq_in_relu[l] = 0; end
                6: begin rq_in_acc[l*32 +: 32] = -32'sd1000; rq_in_multiplier[l*24 +: 24] = 24'd1;  rq_in_shift[l*6 +: 6] = 6'd0;  rq_in_relu[l] = 0; end
                7: begin rq_in_acc[l*32 +: 32] = -32'sd1000; rq_in_multiplier[l*24 +: 24] = 24'd1;  rq_in_shift[l*6 +: 6] = 6'd0;  rq_in_relu[l] = 1; end
                8: begin rq_in_acc[l*32 +: 32] = 32'sd5;     rq_in_multiplier[l*24 +: 24] = 24'd3;  rq_in_shift[l*6 +: 6] = 6'd56; rq_in_relu[l] = 0; end
                9: begin rq_in_acc[l*32 +: 32] = 32'h7fffffff; rq_in_multiplier[l*24 +: 24] = 24'hffffff; rq_in_shift[l*6 +: 6] = 6'd0; rq_in_relu[l] = 0; end
                default: begin rq_in_acc[l*32 +: 32] = $random(seed); rq_in_multiplier[l*24 +: 24] = $random(seed); rq_in_shift[l*6 +: 6] = $random(seed); rq_in_relu[l] = $random(seed); end
            endcase
            calc_rq(rq_in_acc[l*32 +: 32], rq_in_multiplier[l*24 +: 24],
                    rq_in_shift[l*6 +: 6], rq_in_relu[l], e_value[l], e_err[l], e_s32[l], e_s32err[l]);
        end
        rq_in_tag = 32'hB0;
        @(negedge clk); rq_in_valid = 1;
        @(posedge clk); while (!rq_in_ready) @(posedge clk);
        @(negedge clk); rq_in_valid = 0;
        while (!rq_out_valid) @(posedge clk);
        @(negedge clk);
        checks = checks + 1;
        for (l = 0; l < 12; l = l + 1) begin
            if (rq_out_value[l*8 +: 8] !== e_value[l]) begin errors = errors + 1;
                $display("TB_ARRAY: MISMATCH rq lane=%0d value=%0d exp=%0d", l, rq_out_value[l*8 +: 8], e_value[l]); end
            if (rq_out_error[l] !== e_err[l]) begin errors = errors + 1;
                $display("TB_ARRAY: MISMATCH rq lane=%0d error=%0d exp=%0d", l, rq_out_error[l], e_err[l]); end
            if (rq_out_scaled32[l*32 +: 32] !== e_s32[l]) begin errors = errors + 1;
                $display("TB_ARRAY: MISMATCH rq lane=%0d s32=%h exp=%h", l, rq_out_scaled32[l*32 +: 32], e_s32[l]); end
            if (rq_out_scaled32_error[l] !== e_s32err[l]) begin errors = errors + 1;
                $display("TB_ARRAY: MISMATCH rq lane=%0d s32err=%0d exp=%0d", l, rq_out_scaled32_error[l], e_s32err[l]); end
            if (rq_out_lane_tag[l*32 +: 32] !== 32'hB0) begin errors = errors + 1;
                $display("TB_ARRAY: MISMATCH rq lane=%0d tag=%h", l, rq_out_lane_tag[l*32 +: 32]); end
        end
        @(posedge clk);

        // coherence fault injection: force one MAC lane result valid low during a new chain
        reset_dut();
        mac_out_ready = 0;
        for (l = 0; l < 12; l = l + 1) mac_ctx_bias[l*32 +: 32] = 32'd0;
        @(negedge clk); mac_ctx_valid = 1;
        @(posedge clk); while (!mac_ctx_ready) @(posedge clk);
        @(negedge clk); mac_ctx_valid = 0;
        repeat (2) @(posedge clk);
        @(negedge clk); mac_in_valid = 1; mac_in_activation = 0; mac_in_weight = 0;
        mac_in_first = 1; mac_in_last = 1; mac_in_tag = 32'hC0;
        @(posedge clk); while (!mac_in_ready) @(posedge clk);
        @(negedge clk); mac_in_valid = 0;
        repeat (8) @(posedge clk);
        force u.g_mac[1].mac.result_valid = 1'b0;
        #1;
        checks = checks + 1;
        if (!mac_coherence_fault || mac_out_valid) begin errors = errors + 1;
            $display("TB_ARRAY: MISMATCH coherence fault=%0d out_valid=%0d", mac_coherence_fault, mac_out_valid); end
        release u.g_mac[1].mac.result_valid;
        repeat (2) @(posedge clk);
        mac_out_ready = 1;
        reset_dut();
        if (errors == 0) $display("TB_ARRAY: PASS checks=%0d errors=0", checks);
        else $display("TB_ARRAY: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #20000000; $display("TB_ARRAY: FAIL watchdog"); $fatal(1); end
endmodule
