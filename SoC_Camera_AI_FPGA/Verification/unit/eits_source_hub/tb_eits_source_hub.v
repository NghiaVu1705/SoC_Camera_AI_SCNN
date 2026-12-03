// Self-checking unit TB for eits_source_hub (legacy wrapper, ONE 64-DPB pool).
// Covers A5.5: BIND/START/RUN/DRAIN/DONE/RELEASE, dense client, one-pool
// ownership, BIND shape constraints, load/cancel/owner fault codes.
`timescale 1ns/1ps
module tb_eits_source_hub;
    reg clk = 0, rst_n = 0;
    reg [1:0] pool_mode_known = 0, pool_mode_load = 0;
    reg [1:0] pool_lease_active = 0, pool_loaded = 0;
    reg [127:0] pool_generation = 0;
    reg ctl_valid = 0;
    wire ctl_ready;
    reg [1:0] ctl_op = 0;
    reg ctl_pool = 0;
    reg [1:0] ctl_kind = 0;
    reg [63:0] ctl_lease = 0, ctl_job = 0;
    reg [31:0] ctl_corr = 0;
    reg [15:0] ctl_expected_rsp = 0;
    reg [31:0] ctl_base_tag = 0;
    reg [3:0] ctl_dw_oh = 0;
    reg [4:0] ctl_dw_ow = 0;
    reg ctl_dw_sh2 = 0, ctl_dw_sw2 = 0;
    reg [11:0] ctl_dw_tail_valid = 0;
    reg ctl_stem_gray = 0, ctl_ocr_edge8 = 0, ctl_dense_packed_s1 = 0;
    wire ctl_rsp_valid;
    reg ctl_rsp_ready = 0;
    wire [1:0] ctl_rsp_type;
    wire ctl_rsp_pool;
    wire [1:0] ctl_rsp_kind;
    wire [63:0] ctl_rsp_lease, ctl_rsp_job;
    wire [31:0] ctl_rsp_corr;
    reg dense_req_valid = 0;
    wire dense_req_ready;
    reg dense_req_pool = 0;
    reg [63:0] dense_req_lease = 0, dense_req_job = 0;
    reg [1:0] dense_req_depth_a = 0, dense_req_depth_b = 0;
    reg [9:0] dense_req_row_a = 0, dense_req_row_b = 0;
    reg [3:0] dense_req_selector = 0;
    reg dense_req_packed_s1 = 0;
    reg [15:0] dense_req_tail_valid = 0;
    reg [31:0] dense_req_tag = 0;
    wire rsp_valid;
    reg rsp_ready = 0;
    wire [1:0] rsp_kind;
    wire rsp_pool;
    wire [63:0] rsp_lease, rsp_job;
    wire [127:0] rsp_shared;
    wire [1535:0] rsp_dw;
    wire [15:0] rsp_dense_tail_valid;
    wire [11:0] rsp_dw_tail_valid;
    wire [3:0] rsp_y;
    wire [4:0] rsp_x;
    wire [5:0] rsp_k_block;
    wire rsp_first, rsp_last, rsp_gray, rsp_edge8;
    wire [31:0] rsp_tag;
    reg load_valid = 0;
    wire load_ready;
    reg load_pool = 0;
    reg [63:0] load_lease = 0;
    reg [63:0] load_a_ce = 0;
    reg [639:0] load_a_row = 0;
    reg [127:0] load_a_byte_enable = 0;
    reg [1023:0] load_a_write_data = 0;
    reg cancel_valid = 0;
    reg cancel_pool = 0;
    reg [63:0] cancel_lease = 0, cancel_job = 0;
    wire fault;
    wire [3:0] fault_code;
    wire [1023:0] raw_a, raw_b;

    localparam [63:0] GEN0 = 64'h0123_4567_89ab_cdef;
    localparam [63:0] GEN1 = 64'hfedc_ba98_7654_3210;
    localparam [63:0] JOB  = 64'h1111_2222_3333_4444;
    localparam [31:0] CORR = 32'h5555_6666;

    integer errors = 0, checks = 0, i, w, n, u, r;
    reg [15:0] mem [0:31][0:7];

    always #5 clk = ~clk;
    GSR GSR (.GSRI(1'b1));

    eits_source_hub u_dut (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
        .pool_lease_active(pool_lease_active), .pool_loaded(pool_loaded),
        .pool_generation(pool_generation),
        .ctl_valid(ctl_valid), .ctl_ready(ctl_ready), .ctl_op(ctl_op),
        .ctl_pool(ctl_pool), .ctl_kind(ctl_kind), .ctl_lease(ctl_lease),
        .ctl_job(ctl_job), .ctl_corr(ctl_corr),
        .ctl_expected_rsp(ctl_expected_rsp), .ctl_base_tag(ctl_base_tag),
        .ctl_dw_oh(ctl_dw_oh), .ctl_dw_ow(ctl_dw_ow), .ctl_dw_sh2(ctl_dw_sh2),
        .ctl_dw_sw2(ctl_dw_sw2), .ctl_dw_tail_valid(ctl_dw_tail_valid),
        .ctl_stem_gray(ctl_stem_gray), .ctl_ocr_edge8(ctl_ocr_edge8),
        .ctl_dense_packed_s1(ctl_dense_packed_s1),
        .ctl_rsp_valid(ctl_rsp_valid), .ctl_rsp_ready(ctl_rsp_ready),
        .ctl_rsp_type(ctl_rsp_type), .ctl_rsp_pool(ctl_rsp_pool),
        .ctl_rsp_kind(ctl_rsp_kind), .ctl_rsp_lease(ctl_rsp_lease),
        .ctl_rsp_job(ctl_rsp_job), .ctl_rsp_corr(ctl_rsp_corr),
        .dense_req_valid(dense_req_valid), .dense_req_ready(dense_req_ready),
        .dense_req_pool(dense_req_pool), .dense_req_lease(dense_req_lease),
        .dense_req_job(dense_req_job), .dense_req_depth_a(dense_req_depth_a),
        .dense_req_depth_b(dense_req_depth_b), .dense_req_row_a(dense_req_row_a),
        .dense_req_row_b(dense_req_row_b), .dense_req_selector(dense_req_selector),
        .dense_req_packed_s1(dense_req_packed_s1),
        .dense_req_tail_valid(dense_req_tail_valid), .dense_req_tag(dense_req_tag),
        .rsp_valid(rsp_valid), .rsp_ready(rsp_ready), .rsp_kind(rsp_kind),
        .rsp_pool(rsp_pool), .rsp_lease(rsp_lease), .rsp_job(rsp_job),
        .rsp_shared(rsp_shared), .rsp_dw(rsp_dw),
        .rsp_dense_tail_valid(rsp_dense_tail_valid),
        .rsp_dw_tail_valid(rsp_dw_tail_valid), .rsp_y(rsp_y), .rsp_x(rsp_x),
        .rsp_k_block(rsp_k_block), .rsp_first(rsp_first), .rsp_last(rsp_last),
        .rsp_gray(rsp_gray), .rsp_edge8(rsp_edge8), .rsp_tag(rsp_tag),
        .load_valid(load_valid), .load_ready(load_ready), .load_pool(load_pool),
        .load_lease(load_lease), .load_a_ce(load_a_ce), .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable),
        .load_a_write_data(load_a_write_data),
        .cancel_valid(cancel_valid), .cancel_pool(cancel_pool),
        .cancel_lease(cancel_lease), .cancel_job(cancel_job),
        .fault(fault), .fault_code(fault_code),
        .raw_native_a_read_data(raw_a), .raw_native_b_read_data(raw_b));

    function [15:0] word;
        input integer unit;
        input integer row;
        begin
            word = (unit*257 + row*13 + 16'h1234) & 16'hffff;
        end
    endfunction

    task fail_msg(input [1023:0] msg);
        begin
            errors = errors + 1;
            $display("TB_HUB: MISMATCH %0s (t=%0t)", msg, $time);
        end
    endtask

    task reset_dut;
        begin
            @(negedge clk); rst_n = 0;
            ctl_valid = 0; dense_req_valid = 0; load_valid = 0; cancel_valid = 0;
            load_a_ce = 0; load_a_row = 0; load_a_byte_enable = 0;
            load_a_write_data = 0;
            ctl_rsp_ready = 0; rsp_ready = 0;
            pool_mode_known = 0; pool_mode_load = 0; pool_lease_active = 0;
            pool_loaded = 0; pool_generation = {GEN1, GEN0};
            repeat (3) @(posedge clk); @(negedge clk); rst_n = 1;
            repeat (2) @(posedge clk);
        end
    endtask

    task load_pool_rows;
        integer rr, uu;
        begin
            @(negedge clk);
            pool_mode_known = 2'b11; pool_mode_load = 2'b11;
            pool_lease_active = 2'b01; pool_loaded = 2'b00;
            load_pool = 1'b0; load_lease = GEN0;
            for (rr = 0; rr < 8; rr = rr + 1) begin
                load_valid = 1; load_a_ce = 64'd0;
                for (uu = 0; uu < 32; uu = uu + 1) begin
                    load_a_ce[uu] = 1'b1;
                    load_a_row[uu*10 +: 10] = rr[9:0];
                    load_a_byte_enable[uu*2 +: 2] = 2'b11;
                    load_a_write_data[uu*16 +: 16] = word(uu, rr);
                    mem[uu][rr] = word(uu, rr);
                end
                #1;
                w = 0;
                while ((load_ready !== 1'b1) && (w < 20)) begin @(negedge clk); w = w + 1; end
                checks = checks + 1;
                if (load_ready !== 1'b1) fail_msg("load_ready timeout");
                @(posedge clk); @(negedge clk); load_valid = 0; load_a_ce = 0;
            end
            pool_mode_load = 2'b00; pool_loaded = 2'b01;
            repeat (2) @(posedge clk);
        end
    endtask

    task ctl_packet(input [1:0] op, input [1:0] kind, input [31:0] lease_lo,
                    input [31:0] lease_hi, input [31:0] job_lo, input [31:0] job_hi,
                    input [31:0] corr, input [15:0] expected, input [31:0] base,
                    input [2:0] rsp_type, input exp_ok, input [3:0] exp_code);
        integer nn;
        begin
            @(negedge clk);
            ctl_valid = 1; ctl_op = op; ctl_pool = 1'b0; ctl_kind = kind;
            ctl_lease = {lease_hi, lease_lo}; ctl_job = {job_hi, job_lo};
            ctl_corr = corr; ctl_expected_rsp = expected; ctl_base_tag = base;
            #1;
            if (!exp_ok) begin
                @(posedge clk);
                checks = checks + 1;
                if (fault !== 1'b1) fail_msg("bad ctl no fault");
                @(negedge clk); ctl_valid = 0;
                repeat (2) @(posedge clk); @(negedge clk);
                checks = checks + 1;
                if (fault_code !== exp_code) begin
                    $display("TB_HUB: code=%0d exp=%0d", fault_code, exp_code);
                    fail_msg("ctl fault code");
                end
                checks = checks + 1;
                if (ctl_rsp_valid !== 1'b0) fail_msg("bad ctl reply");
            end else begin
                nn = 0;
                while ((ctl_ready !== 1'b1) && (nn < 30)) begin @(negedge clk); nn = nn + 1; end
                checks = checks + 1;
                if (ctl_ready !== 1'b1) fail_msg("ctl_ready timeout");
                @(posedge clk); @(negedge clk); ctl_valid = 0;
                nn = 0;
                while ((ctl_rsp_valid !== 1'b1) && (nn < 30)) begin
                    @(posedge clk); nn = nn + 1;
                end
                @(negedge clk);
                checks = checks + 1;
                if (ctl_rsp_valid !== 1'b1) fail_msg("ctl reply timeout");
                else begin
                    checks = checks + 1;
                    if (ctl_rsp_type !== rsp_type[1:0]) fail_msg("ctl reply type");
                    checks = checks + 1;
                    if (ctl_rsp_pool !== 1'b0 || ctl_rsp_kind !== kind ||
                        ctl_rsp_lease !== {lease_hi, lease_lo} ||
                        ctl_rsp_job !== {job_hi, job_lo} || ctl_rsp_corr !== corr)
                        fail_msg("ctl reply identity");
                    ctl_rsp_ready = 1; @(posedge clk); @(negedge clk);
                    ctl_rsp_ready = 0;
                end
            end
        end
    endtask

    task bind_start;
        begin
            ctl_packet(2'd0, 2'd0, GEN0[31:0], GEN0[63:32], JOB[31:0], JOB[63:32],
                       CORR, 16'd3, 32'h500, 3'd0, 1'b1, 4'd0);
            checks = checks + 1;
            if (pool_lease_active !== 2'b01) fail_msg("pool absent");
            ctl_packet(2'd1, 2'd0, GEN0[31:0], GEN0[63:32], JOB[31:0], JOB[63:32],
                       CORR, 16'd3, 32'h500, 3'd1, 1'b1, 4'd0);
        end
    endtask

    task dense_req(input [31:0] tag, input integer da, input integer db,
                   input integer ra, input integer rb, input [3:0] sel,
                   input [15:0] tail, input exp_ok, input [3:0] exp_code);
        integer nn;
        begin
            @(negedge clk);
            dense_req_valid = 1; dense_req_pool = 1'b0;
            dense_req_lease = GEN0; dense_req_job = JOB;
            dense_req_depth_a = da[1:0]; dense_req_depth_b = db[1:0];
            dense_req_row_a = ra[9:0]; dense_req_row_b = rb[9:0];
            dense_req_selector = sel; dense_req_packed_s1 = 1'b0;
            dense_req_tail_valid = tail; dense_req_tag = tag;
            #1;
            if (!exp_ok) begin
                @(posedge clk);
                checks = checks + 1;
                if (fault !== 1'b1) fail_msg("bad dense no fault");
                @(negedge clk); dense_req_valid = 0;
                repeat (2) @(posedge clk); @(negedge clk);
                checks = checks + 1;
                if (fault_code !== exp_code) fail_msg("dense fault code");
            end else begin
                nn = 0;
                while ((dense_req_ready !== 1'b1) && (nn < 20)) begin @(negedge clk); nn = nn + 1; end
                checks = checks + 1;
                if (dense_req_ready !== 1'b1) fail_msg("dense_ready timeout");
                @(posedge clk); @(negedge clk); dense_req_valid = 0;
            end
        end
    endtask

    task dense_rsp(input [31:0] tag, input [3:0] sel, input [15:0] tail,
                   input integer ra, input integer rb, input integer da, input integer db);
        integer nn, lane, uu;
        reg [15:0] wa, wb;
        reg [7:0] expa, expb;
        begin
            nn = 0;
            while ((rsp_valid !== 1'b1) && (nn < 20)) begin @(posedge clk); nn = nn + 1; end
            @(negedge clk);
            checks = checks + 1;
            if (rsp_valid !== 1'b1) fail_msg("rsp timeout");
            else begin
                checks = checks + 1;
                if (rsp_kind !== 2'd0 || rsp_pool !== 1'b0 || rsp_tag !== tag ||
                    rsp_lease !== GEN0 || rsp_job !== JOB ||
                    rsp_dense_tail_valid !== tail) fail_msg("rsp identity");
                for (lane = 0; lane < 8; lane = lane + 1) begin
                    uu = lane*4 + da; wa = mem[uu][ra];
                    expa = sel[0] ? wa[15:8] : wa[7:0];
                    checks = checks + 1;
                    if (tail[lane] && (rsp_shared[lane*8 +: 8] !== expa)) begin
                        $display("TB_HUB: A lane=%0d got=%h exp=%h", lane,
                                 rsp_shared[lane*8 +: 8], expa);
                        fail_msg("A byte");
                    end
                    uu = lane*4 + db; wb = mem[uu][rb];
                    expb = sel[0] ? wb[15:8] : wb[7:0];
                    checks = checks + 1;
                    if (tail[lane+8] && (rsp_shared[(lane+8)*8 +: 8] !== expb)) begin
                        $display("TB_HUB: B lane=%0d got=%h exp=%h", lane,
                                 rsp_shared[(lane+8)*8 +: 8], expb);
                        fail_msg("B byte");
                    end
                end
                repeat ($unsigned($random) % 2) @(negedge clk);
                rsp_ready = 1; @(posedge clk); @(negedge clk); rsp_ready = 0;
            end
        end
    endtask

    initial begin
        $display("TB_HUB: enter");
        reset_dut();
        load_pool_rows();
        checks = checks + 1;
        if (fault !== 1'b0) fail_msg("fault after load");
        bind_start();
        dense_req(32'h700, 0, 1, 5, 6, 4'd0, 16'hffff, 1'b1, 4'd0);
        dense_req(32'h701, 2, 3, 2, 3, 4'd1, 16'hffff, 1'b1, 4'd0);
        dense_req(32'h702, 1, 0, 7, 0, 4'd0, 16'h00ff, 1'b1, 4'd0);
        dense_rsp(32'h700, 4'd0, 16'hffff, 5, 6, 0, 1);
        dense_rsp(32'h701, 4'd1, 16'hffff, 2, 3, 2, 3);
        dense_rsp(32'h702, 4'd0, 16'h00ff, 7, 0, 1, 0);
        // done reply type 2 then RELEASE type 3
        n = 0;
        while ((ctl_rsp_valid !== 1'b1) && (n < 30)) begin @(posedge clk); n = n + 1; end
        @(negedge clk);
        checks = checks + 1;
        if (ctl_rsp_valid !== 1'b1 || ctl_rsp_type !== 2'd2) fail_msg("done reply");
        ctl_rsp_ready = 1; @(posedge clk); @(negedge clk); ctl_rsp_ready = 0;
        ctl_packet(2'd2, 2'd0, GEN0[31:0], GEN0[63:32], JOB[31:0], JOB[63:32],
                   CORR, 16'd3, 32'h500, 3'd3, 1'b1, 4'd0);
        // A fresh BIND is only eligible in EMPTY with no owner.
        @(negedge clk);
        ctl_valid = 1; ctl_op = 2'd0; ctl_pool = 1'b0; ctl_kind = 2'd0;
        ctl_lease = GEN0; ctl_job = JOB; ctl_corr = CORR;
        ctl_expected_rsp = 16'd3; ctl_base_tag = 32'h600;
        #1;
        checks = checks + 1;
        if (ctl_ready !== 1'b1) fail_msg("not EMPTY after release");
        ctl_valid = 0;
        // ---- error 2: BIND without loaded pool ----
        reset_dut();
        pool_mode_known = 2'b11; pool_mode_load = 2'b00;
        pool_lease_active = 2'b01; pool_loaded = 2'b00;
        ctl_packet(2'd0, 2'd0, GEN0[31:0], GEN0[63:32], JOB[31:0], JOB[63:32],
                   CORR, 16'd3, 32'h500, 3'd0, 1'b0, 4'd2);
        // ---- error 2: STEM BIND with wrong expected count ----
        reset_dut();
        load_pool_rows();
        ctl_packet(2'd0, 2'd2, GEN0[31:0], GEN0[63:32], JOB[31:0], JOB[63:32],
                   CORR, 16'd255, 32'h500, 3'd0, 1'b0, 4'd2);
        // ---- error 3: dense packet outside the bound owner ----
        reset_dut();
        load_pool_rows();
        bind_start();
        @(negedge clk);
        dense_req_valid = 1; dense_req_pool = 1'b1; // wrong pool
        dense_req_lease = GEN0; dense_req_job = JOB;
        dense_req_depth_a = 0; dense_req_depth_b = 1;
        dense_req_row_a = 0; dense_req_row_b = 1; dense_req_selector = 0;
        dense_req_tail_valid = 16'hffff; dense_req_tag = 32'h710;
        @(posedge clk);
        checks = checks + 1;
        if (fault !== 1'b1) fail_msg("bad dense pool no fault");
        @(negedge clk); dense_req_valid = 0;
        repeat (2) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (fault_code !== 4'd3) fail_msg("dense fault code 3");
        // ---- error 4: LOAD into the owned pool ----
        reset_dut();
        load_pool_rows();
        bind_start();
        @(negedge clk);
        load_valid = 1; load_pool = 1'b0; load_lease = GEN0;
        load_a_ce = 64'd0; load_a_ce[0] = 1'b1;
        load_a_row[9:0] = 10'd0; load_a_byte_enable[1:0] = 2'b11;
        load_a_write_data[15:0] = 16'h1234;
        @(posedge clk);
        checks = checks + 1;
        if (fault !== 1'b1) fail_msg("owned-pool load no fault");
        @(negedge clk); load_valid = 0;
        repeat (2) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (fault_code !== 4'd4) fail_msg("load fault code 4");
        // ---- error 5/6: cancel matching and mismatching ----
        reset_dut();
        load_pool_rows();
        bind_start();
        @(negedge clk); cancel_valid = 1; cancel_pool = 1'b0;
        cancel_lease = GEN0; cancel_job = JOB;
        @(posedge clk);
        checks = checks + 1;
        if (fault !== 1'b1) fail_msg("cancel no fault");
        @(negedge clk); cancel_valid = 0;
        repeat (2) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (fault_code !== 4'd5) fail_msg("cancel fault code 5");
        reset_dut();
        load_pool_rows();
        bind_start();
        @(negedge clk); cancel_valid = 1; cancel_pool = 1'b0;
        cancel_lease = GEN0; cancel_job = JOB + 64'd1;
        @(posedge clk);
        checks = checks + 1;
        if (fault !== 1'b1) fail_msg("cancel mismatch no fault");
        @(negedge clk); cancel_valid = 0;
        repeat (2) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (fault_code !== 4'd6) fail_msg("cancel fault code 6");
        // ---- error 1: owner lease deasserted ----
        reset_dut();
        load_pool_rows();
        bind_start();
        @(negedge clk); pool_lease_active = 2'b00;
        repeat (2) @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (fault !== 1'b1) fail_msg("owner lease loss no fault");
        checks = checks + 1;
        if (fault_code !== 4'd1) fail_msg("owner fault code 1");
        reset_dut();
        checks = checks + 1;
        if (fault !== 1'b0) fail_msg("reset did not clear fault");
        if (errors == 0) $display("TB_HUB: PASS checks=%0d errors=0", checks);
        else $display("TB_HUB: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end

    initial begin #50000000; $display("TB_HUB: FAIL watchdog"); $fatal(1); end
endmodule
