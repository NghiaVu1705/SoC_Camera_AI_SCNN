// Self-checking unit TB for eits_source_vector_reader (core + 64-DPB pool).
// Covers A4/A5.13 dense transport: S8 selector, S1 packed bit expansion,
// tail-invalid mask, three-response credits, mode faults and sticky fault.
`timescale 1ns/1ps
module tb_p10_source_vector_reader_equiv;
    reg clk = 0, rst_n = 0;
    reg [1:0] pool_mode_known = 0, pool_mode_load = 0;
    reg [63:0] load_a_ce = 0;
    reg [639:0] load_a_row = 0;
    reg [127:0] load_a_byte_enable = 0;
    reg [1023:0] load_a_write_data = 0;
    reg req_valid = 0;
    wire req_ready;
    reg req_pool = 0;
    reg [1:0] req_depth_a = 0, req_depth_b = 0;
    reg [9:0] req_row_a = 0, req_row_b = 0;
    reg [3:0] req_selector = 0;
    reg req_packed_s1 = 0;
    reg [15:0] req_tail_valid = 0;
    reg [31:0] req_tag = 0;
    wire rsp_valid;
    reg rsp_ready = 0;
    wire [127:0] rsp_vector;
    wire rsp_pool;
    wire [15:0] rsp_tail_valid;
    wire [31:0] rsp_tag;
    wire [1:0] pool_busy;
    wire fault;
    // variant outputs
    wire        v_req_ready, v_rsp_valid, v_rsp_pool, v_fault;
    wire [127:0] v_rsp_vector;
    wire [15:0] v_rsp_tail_valid;
    wire [31:0] v_rsp_tag;
    wire [1:0]  v_pool_busy;

    integer errors = 0, checks = 0, i, w, s;
    reg [15:0] mem [0:63][0:7]; // [unit][row]

    always #5 clk = ~clk;
    GSR GSR (.GSRI(1'b1));

    eits_source_vector_reader u_dut (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
        .load_a_ce(load_a_ce), .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable),
        .load_a_write_data(load_a_write_data),
        .req_valid(req_valid), .req_ready(req_ready), .req_pool(req_pool),
        .req_depth_a(req_depth_a), .req_depth_b(req_depth_b),
        .req_row_a(req_row_a), .req_row_b(req_row_b),
        .req_selector(req_selector), .req_packed_s1(req_packed_s1),
        .req_tail_valid(req_tail_valid), .req_tag(req_tag),
        .rsp_valid(rsp_valid), .rsp_ready(rsp_ready), .rsp_vector(rsp_vector),
        .rsp_pool(rsp_pool), .rsp_tail_valid(rsp_tail_valid), .rsp_tag(rsp_tag),
        .pool_busy(pool_busy), .fault(fault));

    eits_p10_source_vector_reader u_var (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
        .load_a_ce(load_a_ce), .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable),
        .load_a_write_data(load_a_write_data),
        .req_valid(req_valid), .req_ready(v_req_ready), .req_pool(req_pool),
        .req_depth_a(req_depth_a), .req_depth_b(req_depth_b),
        .req_row_a(req_row_a), .req_row_b(req_row_b),
        .req_selector(req_selector), .req_packed_s1(req_packed_s1),
        .req_tail_valid(req_tail_valid), .req_tag(req_tag),
        .rsp_valid(v_rsp_valid), .rsp_ready(rsp_ready), .rsp_vector(v_rsp_vector),
        .rsp_pool(v_rsp_pool), .rsp_tail_valid(v_rsp_tail_valid), .rsp_tag(v_rsp_tag),
        .pool_busy(v_pool_busy), .fault(v_fault));

    // DUT-vs-DUT comparison, every cycle (the variant is a timing/area rewrite: it must stay cycle-identical)
    always @(posedge clk) begin
        if (rst_n) begin
            if (req_ready !== v_req_ready) begin
                errors = errors + 1;
                $display("TB_P10_SVR_EQ: MISMATCH req_ready ref=%b var=%b (t=%0t)", req_ready, v_req_ready, $time);
            end
            if (rsp_valid !== v_rsp_valid) begin
                errors = errors + 1;
                $display("TB_P10_SVR_EQ: MISMATCH rsp_valid ref=%b var=%b (t=%0t)", rsp_valid, v_rsp_valid, $time);
            end
            if (rsp_valid && v_rsp_valid) begin
                if (rsp_vector !== v_rsp_vector)      begin errors = errors + 1; $display("TB_P10_SVR_EQ: MISMATCH rsp_vector ref=%h var=%h (t=%0t)", rsp_vector, v_rsp_vector, $time); end
                if (rsp_pool !== v_rsp_pool)          begin errors = errors + 1; $display("TB_P10_SVR_EQ: MISMATCH rsp_pool"); end
                if (rsp_tail_valid !== v_rsp_tail_valid) begin errors = errors + 1; $display("TB_P10_SVR_EQ: MISMATCH rsp_tail_valid ref=%h var=%h", rsp_tail_valid, v_rsp_tail_valid); end
                if (rsp_tag !== v_rsp_tag)            begin errors = errors + 1; $display("TB_P10_SVR_EQ: MISMATCH rsp_tag ref=%h var=%h", rsp_tag, v_rsp_tag); end
                checks = checks + 5;
            end
            if (pool_busy !== v_pool_busy) begin
                errors = errors + 1;
                $display("TB_P10_SVR_EQ: MISMATCH pool_busy ref=%h var=%h", pool_busy, v_pool_busy);
            end
            if (fault !== v_fault) begin
                errors = errors + 1;
                $display("TB_P10_SVR_EQ: MISMATCH fault ref=%b var=%b", fault, v_fault);
            end
            checks = checks + 3;
        end
    end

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
            $display("TB_P10_SVR_EQ: MISMATCH %0s (t=%0t)", msg, $time);
        end
    endtask

    task reset_dut;
        begin
            @(negedge clk); rst_n = 0; req_valid = 0; rsp_ready = 0;
            load_a_ce = 0; pool_mode_known = 0; pool_mode_load = 0;
            repeat (3) @(posedge clk); @(negedge clk); rst_n = 1;
            repeat (2) @(posedge clk);
        end
    endtask

    task load_pool(input integer pool);
        integer u, r;
        begin
            @(negedge clk);
            pool_mode_known = 2'b11; pool_mode_load = 2'b11;
            for (r = 0; r < 8; r = r + 1) begin
                load_a_ce = 64'd0;
                for (u = 0; u < 32; u = u + 1) begin
                    load_a_ce[pool*32 + u] = 1'b1;
                    load_a_row[(pool*32+u)*10 +: 10] = r[9:0];
                    load_a_byte_enable[(pool*32+u)*2 +: 2] = 2'b11;
                    load_a_write_data[(pool*32+u)*16 +: 16] = word(u, r);
                    mem[pool*32+u][r] = word(u, r);
                end
                @(posedge clk);
                @(negedge clk);
            end
            load_a_ce = 64'd0;
            pool_mode_load = 2'b00; // compute both pools
            repeat (2) @(posedge clk);
        end
    endtask

    task issue_read(input [31:0] tag, input [3:0] sel, input s1, input [15:0] tail,
                    input integer row_a, input integer row_b, input integer da,
                    input integer db);
        begin
            @(negedge clk);
            req_valid = 1; req_pool = 1'b0;
            req_depth_a = da[1:0]; req_depth_b = db[1:0];
            req_row_a = row_a[9:0]; req_row_b = row_b[9:0];
            req_selector = sel; req_packed_s1 = s1;
            req_tail_valid = tail; req_tag = tag;
            #1;
            w = 0;
            while ((req_ready !== 1'b1) && (w < 20)) begin @(negedge clk); w = w + 1; end
            checks = checks + 1;
            if (req_ready !== 1'b1) begin $display("TB_P10_SVR_EQ: issue tag=%h fault=%0d busy=%0d", tag, fault, pool_busy); fail_msg("req_ready timeout"); end
            @(posedge clk); @(negedge clk); req_valid = 0;
        end
    endtask

    task check_response(input [31:0] tag, input [3:0] sel, input s1,
                        input [15:0] tail, input integer row_a, input integer row_b,
                        input integer da, input integer db);
        integer lane, u;
        reg [15:0] wa, wb;
        reg [7:0] expa, expb;
        reg [7:0] got;
        begin
            w = 0;
            while ((rsp_valid !== 1'b1) && (w < 20)) begin @(posedge clk); w = w + 1; end
            @(negedge clk);
            checks = checks + 1;
            if (rsp_valid !== 1'b1) begin
                fail_msg("rsp timeout");
            end else begin
                checks = checks + 1;
                if (rsp_tag !== tag || rsp_pool !== 1'b0 || rsp_tail_valid !== tail)
                    fail_msg("rsp identity");
                for (lane = 0; lane < 8; lane = lane + 1) begin
                    u = lane*4 + da;
                    wa = mem[u][row_a];
                    if (s1) begin
                        expa = {7'b0, wa[sel]};
                        got = rsp_vector[lane*8 +: 8];
                    end else begin
                        expa = sel[0] ? wa[15:8] : wa[7:0];
                        got = rsp_vector[lane*8 +: 8];
                    end
                    checks = checks + 1;
                    if (tail[lane] && (got !== expa)) begin
                        $display("TB_P10_SVR_EQ: A lane=%0d got=%h exp=%h", lane, got, expa);
                        fail_msg("A byte");
                    end
                    checks = checks + 1;
                    if (!tail[lane] && (got !== 8'd0)) fail_msg("A tail not zero");
                    u = lane*4 + db;
                    wb = mem[u][row_b];
                    if (s1) expb = {7'b0, wb[sel]};
                    else     expb = sel[0] ? wb[15:8] : wb[7:0];
                    got = rsp_vector[(lane+8)*8 +: 8];
                    checks = checks + 1;
                    if (tail[lane+8] && (got !== expb)) begin
                        $display("TB_P10_SVR_EQ: B lane=%0d got=%h exp=%h", lane, got, expb);
                        fail_msg("B byte");
                    end
                    checks = checks + 1;
                    if (!tail[lane+8] && (got !== 8'd0)) fail_msg("B tail not zero");
                end
                repeat ($unsigned($random) % 2) @(negedge clk);
                rsp_ready = 1; @(posedge clk); @(negedge clk); rsp_ready = 0;
            end
        end
    endtask

    initial begin
        $display("TB_P10_SVR_EQ: enter");
        reset_dut();
        load_pool(0);
        checks = checks + 1;
        if (fault !== 1'b0) fail_msg("fault after load");
        // S8 selector low byte, all lanes live
        issue_read(32'h100, 4'd0, 1'b0, 16'hffff, 5, 6, 0, 1);
        check_response(32'h100, 4'd0, 1'b0, 16'hffff, 5, 6, 0, 1);
        // S8 selector high byte
        issue_read(32'h101, 4'd1, 1'b0, 16'hffff, 5, 7, 2, 3);
        check_response(32'h101, 4'd1, 1'b0, 16'hffff, 5, 7, 2, 3);
        // Half-live tail: B half zero and no B ownership
        issue_read(32'h102, 4'd0, 1'b0, 16'h00ff, 4, 4, 0, 0);
        check_response(32'h102, 4'd0, 1'b0, 16'h00ff, 4, 4, 0, 0);
        // packed S1 bit expansion
        issue_read(32'h103, 4'd3, 1'b1, 16'hffff, 3, 2, 1, 2);
        check_response(32'h103, 4'd3, 1'b1, 16'hffff, 3, 2, 1, 2);
        // Three credits then stall
        issue_read(32'h200, 4'd0, 1'b0, 16'hffff, 0, 1, 0, 0);
        issue_read(32'h201, 4'd0, 1'b0, 16'hffff, 1, 1, 0, 0);
        @(negedge clk);
        req_valid = 1; req_tag = 32'h202; req_depth_a = 0; req_depth_b = 0;
        req_row_a = 2; req_row_b = 1; req_selector = 0;
        req_tail_valid = 16'hffff; req_packed_s1 = 0;
        #1;
        checks = checks + 1;
        if (req_ready !== 1'b1) fail_msg("third credit missing");
        @(posedge clk); @(negedge clk); req_valid = 0;
        @(negedge clk);
        req_valid = 1; req_tag = 32'h203; req_depth_a = 0; req_depth_b = 0;
        req_row_a = 3; req_row_b = 1; req_selector = 0;
        req_tail_valid = 16'hffff; req_packed_s1 = 0;
        #1;
        checks = checks + 1;
        if (req_ready !== 1'b0) fail_msg("fourth credit not stalled");
        @(negedge clk); req_valid = 0;
        check_response(32'h200, 4'd0, 1'b0, 16'hffff, 0, 1, 0, 0);
        check_response(32'h201, 4'd0, 1'b0, 16'hffff, 1, 1, 0, 0);
        check_response(32'h202, 4'd0, 1'b0, 16'hffff, 2, 1, 0, 0);
        // Fault: invalid selector in S8 mode
        reset_dut();
        load_pool(0);
        @(negedge clk);
        req_valid = 1; req_pool = 1'b0; req_depth_a = 0; req_depth_b = 0;
        req_row_a = 0; req_row_b = 1; req_selector = 4'd2;
        req_tail_valid = 16'hffff; req_packed_s1 = 1'b0; req_tag = 32'h300;
        @(posedge clk);
        checks = checks + 1;
        if (fault !== 1'b1) fail_msg("invalid selector no fault");
        @(negedge clk); req_valid = 0;
        checks = checks + 1;
        if (req_ready !== 1'b0) fail_msg("fault did not gate ready");
        // Fault: request while selected pool is in LOAD mode
        reset_dut();
        load_pool(0);
        @(negedge clk); pool_mode_load = 2'b11;
        req_valid = 1; req_pool = 1'b0; req_depth_a = 0; req_depth_b = 0;
        req_row_a = 0; req_row_b = 1; req_selector = 4'd0;
        req_tail_valid = 16'hffff; req_packed_s1 = 1'b0; req_tag = 32'h301;
        @(posedge clk);
        checks = checks + 1;
        if (fault !== 1'b1) fail_msg("load-mode request no fault");
        @(negedge clk); req_valid = 0;
        // Fault: busy mode change while a response is pending
        reset_dut();
        load_pool(0);
        issue_read(32'h302, 4'd0, 1'b0, 16'hffff, 0, 1, 0, 0);
        @(negedge clk); pool_mode_load = 2'b11;
        repeat (2) @(posedge clk);
        checks = checks + 1;
        if (fault !== 1'b1) fail_msg("busy-mode change no fault");
        reset_dut();
        checks = checks + 1;
        if (fault !== 1'b0) fail_msg("reset did not clear fault");
        if (errors == 0) $display("TB_P10_SVR_EQ: PASS checks=%0d errors=0", checks);
        else $display("TB_P10_SVR_EQ: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end

    initial begin #20000000; $display("TB_P10_SVR_EQ: FAIL watchdog"); $fatal(1); end
endmodule
