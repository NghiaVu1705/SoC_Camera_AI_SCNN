// Self-checking unit TB for eits_source_pool with the pinned Gowin DPB model.
`timescale 1ns/1ps
module tb_eits_source_pool;
    reg clk = 0, rst_n = 0;
    reg [1:0] pool_mode_known = 0, pool_mode_load = 0;
    reg [63:0] port_a_ce = 0;
    reg [639:0] port_a_row = 0;
    reg [127:0] port_a_byte_enable = 0;
    reg [1023:0] port_a_write_data = 0;
    wire [1023:0] port_a_read_data;
    reg [63:0] port_b_ce = 0;
    reg [639:0] port_b_row = 0;
    wire [1023:0] port_b_read_data;
    integer i, errors = 0, checks = 0;

    always #5 clk = ~clk;
    // Gowin primitive models reference a global GSR instance by name.
    GSR GSR (.GSRI(1'b1));

    eits_source_pool u (
        .clk(clk), .rst_n(rst_n), .pool_mode_known(pool_mode_known),
        .pool_mode_load(pool_mode_load), .port_a_ce(port_a_ce), .port_a_row(port_a_row),
        .port_a_byte_enable(port_a_byte_enable), .port_a_write_data(port_a_write_data),
        .port_a_read_data(port_a_read_data), .port_b_ce(port_b_ce),
        .port_b_row(port_b_row), .port_b_read_data(port_b_read_data));

    task write_unit(input integer idx, input [9:0] row, input [1:0] be, input [15:0] data);
        begin
            @(negedge clk);
            port_a_ce = (64'd1 << idx); port_a_row[idx*10 +: 10] = row;
            port_a_byte_enable[idx*2 +: 2] = be;
            port_a_write_data[idx*16 +: 16] = data;
            @(posedge clk);
            @(negedge clk); port_a_ce = 0; port_a_byte_enable = 0;
        end
    endtask

    task read_b(input integer idx, input [9:0] row);
        begin
            @(negedge clk);
            port_b_ce = (64'd1 << idx); port_b_row[idx*10 +: 10] = row;
            @(posedge clk);
            @(negedge clk); port_b_ce = 0;
        end
    endtask

    initial begin
        @(negedge clk); rst_n = 0; repeat (2) @(posedge clk);
        @(negedge clk); rst_n = 1; pool_mode_known = 2'b11; repeat (2) @(posedge clk);
        // arena 0 load mode; write units 0..3, same row, distinct data
        @(negedge clk); pool_mode_load = 2'b01;
        for (i = 0; i < 4; i = i + 1) write_unit(i, 10'd5, 2'b11, 16'h1000 + i);
        // switch to compute and read back through port B
        @(negedge clk); pool_mode_load = 2'b00; repeat (2) @(posedge clk);
        for (i = 0; i < 4; i = i + 1) begin
            read_b(i, 10'd5);
            checks = checks + 1;
            if (port_b_read_data[i*16 +: 16] !== (16'h1000 + i)) begin
                errors = errors + 1;
                $display("TB_POOL: MISMATCH arena0 unit=%0d data=%h exp=%h", i, port_b_read_data[i*16 +: 16], 16'h1000 + i);
            end
        end
        // byte enables: low byte only, high byte only, none (row 6)
        @(negedge clk); pool_mode_load = 2'b01;
        write_unit(8, 10'd6, 2'b01, 16'hABCD);
        write_unit(9, 10'd6, 2'b10, 16'h1234);
        write_unit(10, 10'd6, 2'b00, 16'hFFFF);
        @(negedge clk); pool_mode_load = 2'b00; repeat (2) @(posedge clk);
        read_b(8, 10'd6); checks = checks + 1;
        if (port_b_read_data[8*16 +: 16] !== 16'h00CD) begin
            errors = errors + 1;
            $display("TB_POOL: MISMATCH byte-enable low data=%h", port_b_read_data[8*16 +: 16]);
        end
        read_b(9, 10'd6); checks = checks + 1;
        if (port_b_read_data[9*16 +: 16] !== 16'h1200) begin
            errors = errors + 1;
            $display("TB_POOL: MISMATCH byte-enable high data=%h", port_b_read_data[9*16 +: 16]);
        end
        read_b(10, 10'd6); checks = checks + 1;
        if (port_b_read_data[10*16 +: 16] !== 16'h0000) begin
            errors = errors + 1;
            $display("TB_POOL: MISMATCH byte-enable zero data=%h", port_b_read_data[10*16 +: 16]);
        end
        // arena 1 (index 32) write/read
        @(negedge clk); pool_mode_load = 2'b10;
        write_unit(32, 10'd7, 2'b11, 16'h55AA);
        @(negedge clk); pool_mode_load = 2'b00; repeat (2) @(posedge clk);
        read_b(32, 10'd7); checks = checks + 1;
        if (port_b_read_data[32*16 +: 16] !== 16'h55AA) begin
            errors = errors + 1;
            $display("TB_POOL: MISMATCH arena1 data=%h", port_b_read_data[32*16 +: 16]);
        end
        // unknown pool mode disables both arenas: unit 8 holds 0x00CD
        @(negedge clk); pool_mode_known = 2'b00;
        port_b_ce = (64'd1 << 8); port_b_row[8*10 +: 10] = 10'd5;
        @(posedge clk); @(negedge clk); port_b_ce = 0;
        checks = checks + 1;
        if (port_b_read_data[8*16 +: 16] !== 16'h00CD) begin
            errors = errors + 1;
            $display("TB_POOL: MISMATCH disabled read data=%h", port_b_read_data[8*16 +: 16]);
        end
        if (errors == 0) $display("TB_POOL: PASS checks=%0d errors=0", checks);
        else $display("TB_POOL: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #10000000; $display("TB_POOL: FAIL watchdog"); $fatal(1); end
endmodule
