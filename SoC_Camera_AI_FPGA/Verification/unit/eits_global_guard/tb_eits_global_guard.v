// Self-checking unit TB for eits_global_guard: combinational K, registered F,
// cause priority parent > W > O > sticky, low slot first, diagnostic gating.
`timescale 1ns/1ps
module tb_eits_global_guard;
    reg clk = 0, rst_n = 0;
    reg parent_cause = 0;
    reg [7:0] parent_code = 0;
    reg [1:0] parent_origin = 0;
    reg [4:0] parent_available = 0;
    reg [31:0] parent_txn = 0, parent_ctx = 0, parent_src = 0, parent_dst = 0;
    reg [11:0] parent_lane = 0;
    reg parent_ref_valid = 0;
    reg [6:0] parent_ref_avail = 0;
    reg [511:0] parent_ref_bundle = 0;
    reg [4:0] module_W = 0, module_O = 0, module_sticky = 0;
    reg [39:0] module_code = 0;
    reg [9:0] module_origin = 0;
    reg [24:0] module_avail = 0;
    reg [159:0] module_txn = 0, module_ctx = 0, module_src = 0, module_dst = 0;
    reg [59:0] module_lane = 0;
    reg [4:0] module_ref_valid = 0;
    reg [34:0] module_ref_avail = 0;
    reg [2559:0] module_ref_bundle = 0;
    wire failed, kill;
    wire diagnostic_valid;
    wire [3:0] diagnostic_module;
    wire [1:0] diagnostic_category;
    wire [7:0] diagnostic_code;
    wire [1:0] diagnostic_origin;
    wire [4:0] diagnostic_available;
    wire [31:0] diagnostic_txn, diagnostic_ctx, diagnostic_src, diagnostic_dst;
    wire [11:0] diagnostic_lane;
    wire diagnostic_ref_valid;
    wire [6:0] diagnostic_ref_avail;
    wire [511:0] diagnostic_ref_bundle;
    integer errors = 0, checks = 0;

    always #5 clk = ~clk;

    eits_global_guard u (
        .clk(clk), .rst_n(rst_n), .parent_cause(parent_cause), .parent_code(parent_code),
        .parent_origin(parent_origin), .parent_available(parent_available),
        .parent_transaction_tag(parent_txn), .parent_context_tag(parent_ctx),
        .parent_source_tag(parent_src), .parent_destination_tag(parent_dst),
        .parent_lane_error(parent_lane), .parent_reference_valid(parent_ref_valid),
        .parent_reference_available(parent_ref_avail), .parent_reference_bundle(parent_ref_bundle),
        .module_W(module_W), .module_O(module_O), .module_local_sticky(module_sticky),
        .module_code(module_code), .module_origin(module_origin), .module_available(module_avail),
        .module_transaction_tag(module_txn), .module_context_tag(module_ctx),
        .module_source_tag(module_src), .module_destination_tag(module_dst),
        .module_lane_error(module_lane), .module_reference_valid(module_ref_valid),
        .module_reference_available(module_ref_avail),
        .module_reference_bundle(module_ref_bundle), .failed(failed), .kill(kill),
        .diagnostic_valid(diagnostic_valid), .diagnostic_module(diagnostic_module),
        .diagnostic_category(diagnostic_category), .diagnostic_code(diagnostic_code),
        .diagnostic_origin(diagnostic_origin), .diagnostic_available(diagnostic_available),
        .diagnostic_transaction_tag(diagnostic_txn), .diagnostic_context_tag(diagnostic_ctx),
        .diagnostic_source_tag(diagnostic_src), .diagnostic_destination_tag(diagnostic_dst),
        .diagnostic_lane_error(diagnostic_lane), .diagnostic_reference_valid(diagnostic_ref_valid),
        .diagnostic_reference_available(diagnostic_ref_avail),
        .diagnostic_reference_bundle(diagnostic_ref_bundle));

    task reset_dut;
        begin
            @(negedge clk); rst_n = 0; parent_cause = 0; module_W = 0; module_O = 0;
            module_sticky = 0; parent_available = 0; module_avail = 0;
            module_code = 0; module_origin = 0; module_txn = 0; module_ctx = 0;
            module_src = 0; module_dst = 0; module_lane = 0;
            module_ref_valid = 0; module_ref_avail = 0; module_ref_bundle = 0;
            parent_code = 0; parent_origin = 0; parent_txn = 0; parent_ctx = 0;
            parent_src = 0; parent_dst = 0; parent_lane = 0; parent_ref_valid = 0;
            parent_ref_avail = 0; parent_ref_bundle = 0;
            repeat (2) @(posedge clk); @(negedge clk); rst_n = 1; repeat (2) @(posedge clk);
        end
    endtask

    initial begin
        reset_dut();
        // no cause
        checks = checks + 1;
        if (kill !== 0 || failed !== 0 || diagnostic_valid !== 0) begin errors = errors + 1;
            $display("TB_GUARD: MISMATCH idle kill=%0d failed=%0d", kill, failed); end
        // module W slot 3: combinational K, registered F on the edge
        @(negedge clk);
        module_W = 5'b01000; module_code[3*8 +: 8] = 8'h3A;
        module_origin[3*2 +: 2] = 2'd2; module_avail[3*5 +: 5] = 5'b11111;
        module_txn[3*32 +: 32] = 32'h00A3; module_ctx[3*32 +: 32] = 32'hC3;
        module_src[3*32 +: 32] = 32'h53; module_dst[3*32 +: 32] = 32'hD3;
        module_lane[3*12 +: 12] = 12'h0F0;
        #1;
        checks = checks + 1;
        if (kill !== 1 || failed !== 0) begin errors = errors + 1;
            $display("TB_GUARD: MISMATCH W kill=%0d failed=%0d", kill, failed); end
        @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (failed !== 1 || diagnostic_valid !== 1 || diagnostic_module !== 4'd3 ||
            diagnostic_category !== 2'd1 || diagnostic_code !== 8'h3A ||
            diagnostic_txn !== 32'h00A3 || diagnostic_ctx !== 32'hC3 ||
            diagnostic_src !== 32'h53 || diagnostic_dst !== 32'hD3 ||
            diagnostic_lane !== 12'h0F0) begin
            errors = errors + 1;
            $display("TB_GUARD: MISMATCH W diag mod=%0d cat=%0d code=%h", diagnostic_module, diagnostic_category, diagnostic_code);
        end
        // sticky cause must not overwrite the first diagnostic
        @(negedge clk); module_sticky = 5'b00001; #1;
        checks = checks + 1;
        if (diagnostic_module !== 4'd3 || diagnostic_code !== 8'h3A) begin errors = errors + 1;
            $display("TB_GUARD: MISMATCH overwrite"); end
        @(posedge clk); @(negedge clk); module_sticky = 0;
        // reset clears
        reset_dut();
        // parent wins over module W
        @(negedge clk); parent_cause = 1; parent_code = 8'hB1; parent_origin = 2'd1;
        parent_available = 5'b00001; parent_txn = 32'h00B7; module_W = 5'b00001;
        module_code[0 +: 8] = 8'h11;
        #1;
        checks = checks + 1;
        if (kill !== 1) begin errors = errors + 1; $display("TB_GUARD: MISMATCH parent kill"); end
        @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (diagnostic_module !== 4'd15 || diagnostic_category !== 2'd0 ||
            diagnostic_code !== 8'hB1 || diagnostic_origin !== 2'd1 ||
            diagnostic_txn !== 32'h00B7 || diagnostic_ctx !== 32'd0) begin
            // parent_available bit0 only: transaction tag forwarded, context zero
            errors = errors + 1;
            $display("TB_GUARD: MISMATCH parent diag mod=%0d cat=%0d code=%h txn=%h ctx=%h",
                diagnostic_module, diagnostic_category, diagnostic_code, diagnostic_txn, diagnostic_ctx);
        end
        // W beats O regardless of slot
        reset_dut();
        @(negedge clk); module_W = 5'b00100; module_O = 5'b00001;
        module_code[2*8 +: 8] = 8'h22;
        #1;
        @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (diagnostic_module !== 4'd2 || diagnostic_category !== 2'd1) begin errors = errors + 1;
            $display("TB_GUARD: MISMATCH W>O mod=%0d cat=%0d", diagnostic_module, diagnostic_category); end
        // O low slot first
        reset_dut();
        @(negedge clk); module_O = 5'b10010;
        module_code[1*8 +: 8] = 8'h01; module_code[4*8 +: 8] = 8'h04;
        #1;
        @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (diagnostic_module !== 4'd1 || diagnostic_category !== 2'd2) begin errors = errors + 1;
            $display("TB_GUARD: MISMATCH O priority mod=%0d", diagnostic_module); end
        // sticky only: code 0xff, category 3, no record tags
        reset_dut();
        @(negedge clk); module_sticky = 5'b00100;
        #1;
        @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (diagnostic_module !== 4'd2 || diagnostic_category !== 2'd3 ||
            diagnostic_code !== 8'hff || diagnostic_txn !== 32'd0) begin errors = errors + 1;
            $display("TB_GUARD: MISMATCH sticky mod=%0d cat=%0d code=%h", diagnostic_module, diagnostic_category, diagnostic_code); end
        // available gating and reference masking
        reset_dut();
        @(negedge clk);
        module_W = 5'b00001; module_avail[0*5 +: 5] = 5'b00011;
        module_txn[0*32 +: 32] = 32'hAAAA; module_ctx[0*32 +: 32] = 32'hBBBB;
        module_src[0*32 +: 32] = 32'hCCCC; module_dst[0*32 +: 32] = 32'hDDDD;
        module_ref_valid[0] = 1'b1; module_ref_avail[0*7 +: 7] = 7'b0000011;
        module_ref_bundle[0*512 +: 512] = {32'hFFFFFFFF, 448'hA5};
        #1;
        @(posedge clk); @(negedge clk);
        checks = checks + 1;
        if (diagnostic_txn !== 32'hAAAA || diagnostic_ctx !== 32'hBBBB ||
            diagnostic_src !== 32'd0 || diagnostic_dst !== 32'd0 ||
            diagnostic_ref_bundle[511:480] !== 32'd0) begin
            errors = errors + 1;
            $display("TB_GUARD: MISMATCH gating txn=%h ctx=%h src=%h dst=%h ref=%h",
                diagnostic_txn, diagnostic_ctx, diagnostic_src, diagnostic_dst, diagnostic_ref_bundle[511:480]);
        end
        if (errors == 0) $display("TB_GUARD: PASS checks=%0d errors=0", checks);
        else $display("TB_GUARD: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #10000000; $display("TB_GUARD: FAIL watchdog"); $fatal(1); end
endmodule
