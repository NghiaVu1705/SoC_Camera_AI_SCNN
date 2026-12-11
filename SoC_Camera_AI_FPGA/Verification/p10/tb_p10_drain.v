// Independent P10 output-drain TB (DV-owned) — P8-05 scope.
// Checks the frozen 32 B head record, payload-first then head, independent
// bitwise CRC-32, ring accounting/ACK, backpressure, and the 6144 B/ring/
// zero-length faults. RING_SIZE is 8192 so the overflow path is reachable.
`timescale 1ns/1ps
module tb_p10_drain;
    localparam RING = 8192;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    integer checks = 0, errors = 0;
    task check(input cond, input [1023:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("TB_P10_DRAIN: MISMATCH %0s", msg);
            end
        end
    endtask

    reg [31:0] ring_base = 32'h1030_0000;
    reg ack_valid = 0;
    reg [31:0] ack_len = 0;
    wire [31:0] wr_ptr, rd_ptr, free_bytes;
    reg head_valid = 0;
    wire head_ready;
    reg [7:0] head_model = 0, head_node_id = 0, head_dtype = 0, head_flags = 0;
    reg [31:0] head_frame_id = 0, head_byte_len = 0;
    reg [15:0] head_c = 0, head_h = 0, head_w = 0;
    reg tile_valid = 0, tile_last = 0;
    reg [255:0] tile_data = 0;
    wire tile_ready;
    wire wr_valid;
    reg wr_ready = 1;
    wire [31:0] wr_addr;
    wire [255:0] wr_data;
    wire wr_last;
    wire commit_valid;
    wire [31:0] commit_addr, commit_len;
    wire fault;
    wire [7:0] fault_code;
    wire busy;

    eits_p10_output_drain #(.RING_SIZE(RING)) u_dut (
        .clk(clk), .rst_n(rst_n), .ring_base(ring_base),
        .ack_valid(ack_valid), .ack_len(ack_len), .wr_ptr(wr_ptr),
        .rd_ptr(rd_ptr), .free_bytes(free_bytes), .head_valid(head_valid),
        .head_ready(head_ready), .head_model(head_model),
        .head_frame_id(head_frame_id), .head_node_id(head_node_id),
        .head_dtype(head_dtype), .head_flags(head_flags), .head_c(head_c),
        .head_h(head_h), .head_w(head_w), .head_byte_len(head_byte_len),
        .tile_valid(tile_valid), .tile_ready(tile_ready),
        .tile_data(tile_data), .tile_last(tile_last), .wr_valid(wr_valid),
        .wr_ready(wr_ready), .wr_addr(wr_addr), .wr_data(wr_data),
        .wr_last(wr_last), .commit_valid(commit_valid),
        .commit_addr(commit_addr), .commit_len(commit_len), .fault(fault),
        .fault_code(fault_code), .busy(busy));

    // DDR word memory, one 256-bit beat per write; collect the write order.
    reg [255:0] mem [0:1023];
    integer nwrites = 0;
    reg [31:0] first_addr = 0, last_addr = 0;
    integer stall_phase = 0;
    always @(posedge clk) begin
        wr_ready <= ((stall_phase % 3) != 0); // 2 of 3 cycles ready
        stall_phase <= stall_phase + 1;
        if (wr_valid && wr_ready) begin
            mem[wr_addr[12:5]] <= wr_data;
            if (nwrites == 0) first_addr <= wr_addr;
            last_addr <= wr_addr;
            nwrites <= nwrites + 1;
        end
    end

    // bitwise Ethernet reflected CRC-32, init all ones, final xor
    function [31:0] crc32_payload(input integer beats, input [255:0] pat);
        integer b, k, z;
        reg [31:0] c;
        reg [7:0] bytev;
        begin
            c = 32'hFFFF_FFFF;
            for (b = 0; b < beats; b = b + 1) begin
                for (k = 0; k < 32; k = k + 1) begin
                    bytev = (pat ^ b) >> (k * 8);
                    c = c ^ {24'd0, bytev};
                    for (z = 0; z < 8; z = z + 1)
                        c = (c >> 1) ^ (32'hEDB8_8320 & {32{c[0]}});
                end
            end
            crc32_payload = ~c;
        end
    endfunction

    task put_head(input [7:0] model, input [31:0] frame, input [7:0] node,
                  input [7:0] dtype, input [7:0] flags, input [15:0] c,
                  input [15:0] h, input [15:0] w, input [31:0] blen);
        begin
            @(negedge clk);
            nwrites = 0; first_addr = 0; last_addr = 0;
            head_model = model; head_frame_id = frame; head_node_id = node;
            head_dtype = dtype; head_flags = flags;
            head_c = c; head_h = h; head_w = w; head_byte_len = blen;
            head_valid = 1;
            @(posedge clk);
            while (!head_ready) @(posedge clk);
            @(negedge clk);
            head_valid = 0;
        end
    endtask

    task put_payload(input integer beats, input [255:0] pat);
        integer i;
        begin
            for (i = 0; i < beats; i = i + 1) begin
                @(negedge clk);
                tile_valid = 1; tile_data = pat ^ i;
                tile_last = (i == beats - 1);
                @(posedge clk);
                while (!tile_ready) @(posedge clk);
                @(negedge clk); tile_valid = 0;
            end
        end
    endtask

    task wait_commit(output [31:0] a, output [31:0] l);
        integer i;
        begin
            i = 0;
            while (!commit_valid && i < 50000) begin @(posedge clk); i = i + 1; end
            check(i < 50000, "commit arrives");
            a = commit_addr; l = commit_len;
        end
    endtask

    task verify_entry(input [31:0] a, input integer beats, input [255:0] pat,
                      input [7:0] model, input [31:0] frame, input [7:0] node,
                      input [7:0] dtype, input [7:0] flags, input [15:0] c,
                      input [15:0] h, input [15:0] w);
        integer i;
        reg [255:0] hb;
        reg [31:0] crc;
        begin
            hb = mem[a[12:5]];
            check(hb[31:0] == 32'h4548_4452, "head magic EHDR");
            check(hb[39:32] == 8'd1, "head version 1");
            check(hb[47:40] == model, "head model");
            check(hb[55:48] == dtype, "head dtype");
            check(hb[63:56] == flags, "head flags");
            check(hb[95:64] == frame, "head frame_id");
            check(hb[103:96] == node, "head node_id");
            check(hb[127:112] == c, "head C");
            check(hb[143:128] == h, "head H");
            check(hb[159:144] == w, "head W");
            check(hb[191:160] == beats * 32, "head byte_len");
            check(hb[223:192] == a + 32, "head payload address = head+32");
            crc = crc32_payload(beats, pat);
            check(hb[255:224] == crc, "head CRC-32 (independent bitwise)");
            for (i = 0; i < beats; i = i + 1)
                check(mem[a[12:5] + 1 + i] == (pat ^ i), "payload beat");
            check(first_addr == a + 32, "payload written before head");
            check(last_addr == a, "head written last");
        end
    endtask

    integer i;
    reg [31:0] ca, cl;
    reg [255:0] pat;
    reg [31:0] free0, wr0, rd0;

    initial begin
        for (i = 0; i < 1024; i = i + 1) mem[i] = 256'd0;
        repeat (4) @(posedge clk); rst_n = 1; repeat (4) @(posedge clk);
        free0 = free_bytes;
        check(free0 == RING, "free_bytes reset = ring size");
        check(busy == 1'b0 && head_ready == 1'b1, "idle accepts head");

        // 1. 32 B payload, backpressure active
        pat = 256'h0123_4567_89AB_CDEF_FEDC_BA98_7654_3210;
        put_head(8'd9, 32'hCAFE_BABE, 8'd42, 8'd3, 8'hC3, 16'd17, 16'd33, 16'd65, 32'd32);
        check(head_ready == 1'b0, "head_ready low while busy");
        put_payload(1, pat);
        wait_commit(ca, cl);
        check(cl == 32'd64, "commit length 32+32");
        verify_entry(ca, 1, pat, 8'd9, 32'hCAFE_BABE, 8'd42, 8'd3, 8'hC3,
                     16'd17, 16'd33, 16'd65);
        check(free_bytes == RING - 64, "free after 64 B");
        @(negedge clk); ack_valid = 1; ack_len = 64;
        @(negedge clk); ack_valid = 0;
        check(free_bytes == RING, "free after ACK 64");

        // 2. 96 B (3 beats), different fields
        pat = 256'hDEAD_BEEF_0011_2233_4455_6677_8899_AABB;
        put_head(8'd4, 32'he000_0001, 8'd7, 8'd2, 8'h5A, 16'd13, 16'd96, 16'd160, 32'd96);
        put_payload(3, pat);
        wait_commit(ca, cl);
        check(cl == 32'd128, "commit length 96+32");
        verify_entry(ca, 3, pat, 8'd4, 32'he000_0001, 8'd7, 8'd2, 8'h5A,
                     16'd13, 16'd96, 16'd160);
        @(negedge clk); ack_valid = 1; ack_len = 128;
        @(negedge clk); ack_valid = 0;

        // 3. 6144 B (192 beats) — maximum payload
        pat = 256'hA5A5_5A5A_FFFF_0000_1357_9BDF_2468_ACE0;
        put_head(8'd6, 32'h1234_5678, 8'd63, 8'd4, 8'h81, 16'd128, 16'd10, 16'd20, 32'd6144);
        put_payload(192, pat);
        wait_commit(ca, cl);
        check(cl == 32'd6176, "commit length 6144+32");
        check(mem[ca[12:5]][255:224] == crc32_payload(192, pat),
              "6144 B CRC-32");
        // spot-check first/middle/last payload beats
        check(mem[ca[12:5] + 1] == pat, "6144 first beat");
        check(mem[ca[12:5] + 96] == (pat ^ 95), "6144 middle beat");
        check(mem[ca[12:5] + 192] == (pat ^ 191), "6144 last beat");

        // 4. ring overflow: keep 6176 B unacked, then another 2080 B
        put_head(8'd6, 32'h1234_5679, 8'd63, 8'd4, 8'h81, 16'd128, 16'd10, 16'd20, 32'd2048);
        repeat (5) @(posedge clk);
        check(fault == 1'b1 && fault_code == 8'h08, "ring overflow fault 0x08");
        // clear the fault by reset and ack the first entry
        @(negedge clk); rst_n = 0; repeat (3) @(posedge clk);
        @(negedge clk); rst_n = 1; repeat (3) @(posedge clk);
        check(fault == 1'b0 && busy == 1'b0, "reset clears drain fault");

        // 5. oversize 6176 B
        put_head(8'd1, 32'd1, 8'd1, 8'd1, 8'h0, 16'd1, 16'd1, 16'd1, 32'd6176);
        repeat (5) @(posedge clk);
        check(fault == 1'b1 && fault_code == 8'h08, "oversize fault 0x08");
        @(negedge clk); rst_n = 0; repeat (3) @(posedge clk);
        @(negedge clk); rst_n = 1; repeat (3) @(posedge clk);

        // 6. zero length
        put_head(8'd1, 32'd1, 8'd1, 8'd1, 8'h0, 16'd1, 16'd1, 16'd1, 32'd0);
        repeat (5) @(posedge clk);
        check(fault == 1'b1, "zero-length fault");
        @(negedge clk); rst_n = 0; repeat (3) @(posedge clk);
        @(negedge clk); rst_n = 1; repeat (3) @(posedge clk);

        // 7. a 64 B entry after recovery still drains correctly
        pat = 256'h1111_2222_3333_4444_5555_6666_7777_8888;
        put_head(8'd2, 32'd99, 8'd1, 8'd2, 8'h0, 16'd3, 16'd4, 16'd5, 32'd64);
        put_payload(2, pat);
        wait_commit(ca, cl);
        check(cl == 32'd96, "recovery commit");
        verify_entry(ca, 2, pat, 8'd2, 32'd99, 8'd1, 8'd2, 8'h0, 16'd3, 16'd4, 16'd5);

        repeat (5) @(posedge clk);
        if (errors == 0) $display("TB_P10_DRAIN: PASS checks=%0d errors=0", checks);
        else $display("TB_P10_DRAIN: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #4000000; $display("TB_P10_DRAIN: FAIL watchdog"); $fatal(1); end
endmodule
