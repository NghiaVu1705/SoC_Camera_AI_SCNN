`timescale 1ns/1ps
// Self-checking TB for eits_p10_output_drain.
// Ring is parameterised to 8192 B in this TB so the overflow path is reached
// with short payloads; the P10 default is 1 MiB.
module tb_eits_p10_output_drain;
    reg clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;

    integer checks = 0;
    integer errors = 0;
    task check(input cond, input [255:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("FAIL: %0s at t=%0t", msg, $time);
            end
        end
    endtask

    function [31:0] crc32_byte(input [31:0] c, input [7:0] b);
        integer i;
        reg [31:0] x;
        reg [7:0] y;
        begin
            x = c; y = b;
            for (i = 0; i < 8; i = i + 1) begin
                if (x[0] ^ y[0]) x = (x >> 1) ^ 32'hEDB8_8320;
                else             x = x >> 1;
                y = y >> 1;
            end
            crc32_byte = x;
        end
    endfunction

    reg         head_valid;
    wire        head_ready;
    reg  [7:0]  head_model;
    reg  [31:0] head_frame_id;
    reg  [7:0]  head_node_id;
    reg  [7:0]  head_dtype;
    reg  [7:0]  head_flags;
    reg  [15:0] head_c, head_h, head_w;
    reg  [31:0] head_byte_len;

    reg         tile_valid;
    wire        tile_ready;
    reg  [255:0] tile_data;
    reg         tile_last;

    wire        wr_valid;
    reg         wr_ready;
    wire [31:0] wr_addr;
    wire [255:0] wr_data;
    wire        wr_last;
    wire        commit_valid;
    wire [31:0] commit_addr;
    wire [31:0] commit_len;
    wire        fault;
    wire [7:0]  fault_code;
    wire        busy;
    reg         ack_valid;
    reg  [31:0] ack_len;
    wire [31:0] wr_ptr, rd_ptr, free_bytes;

    reg [255:0] mem [0:32767];

    eits_p10_output_drain #(.RING_SIZE(32'd8192)) u_dut (
        .clk(clk), .rst_n(rst_n),
        .ring_base(32'h0000_0000),
        .ack_valid(ack_valid), .ack_len(ack_len),
        .wr_ptr(wr_ptr), .rd_ptr(rd_ptr), .free_bytes(free_bytes),
        .head_valid(head_valid), .head_ready(head_ready),
        .head_model(head_model), .head_frame_id(head_frame_id),
        .head_node_id(head_node_id), .head_dtype(head_dtype),
        .head_flags(head_flags), .head_c(head_c), .head_h(head_h),
        .head_w(head_w), .head_byte_len(head_byte_len),
        .tile_valid(tile_valid), .tile_ready(tile_ready),
        .tile_data(tile_data), .tile_last(tile_last),
        .wr_valid(wr_valid), .wr_ready(wr_ready), .wr_addr(wr_addr),
        .wr_data(wr_data), .wr_last(wr_last),
        .commit_valid(commit_valid), .commit_addr(commit_addr),
        .commit_len(commit_len), .fault(fault), .fault_code(fault_code),
        .busy(busy)
    );

    always @(posedge clk) begin
        if (wr_valid && wr_ready) mem[wr_addr[16:5]] <= wr_data;
    end

    task drain_head(input [7:0] model, input [31:0] frame,
                    input [7:0] node, input [7:0] dtype, input [7:0] flags,
                    input [15:0] c, input [15:0] h, input [15:0] w,
                    input [31:0] blen);
        begin
            @(negedge clk);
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

    task drain_payload(input integer beats, input [255:0] pattern);
        integer i;
        begin
            for (i = 0; i < beats; i = i + 1) begin
                @(negedge clk);
                tile_valid = 1;
                tile_data = pattern ^ i;
                tile_last = (i == beats - 1);
                @(posedge clk);
                while (!tile_ready) @(posedge clk);
                @(negedge clk);
                tile_valid = 0;
            end
        end
    endtask

    task drain_ack(input [31:0] len);
        begin
            @(negedge clk);
            ack_valid = 1; ack_len = len;
            @(negedge clk);
            ack_valid = 0;
        end
    endtask

    task wait_commit(output [31:0] addr, output [31:0] len);
        integer i;
        begin
            i = 0;
            while (!commit_valid && i < 20000) begin
                @(posedge clk);
                i = i + 1;
            end
            check(i < 20000, "commit arrives");
            addr = commit_addr;
            len  = commit_len;
        end
    endtask

    task check_entry(input [31:0] addr, input integer beats,
                     input [255:0] pattern,
                     input [7:0] model, input [31:0] frame,
                     input [7:0] node, input [7:0] dtype, input [7:0] flags,
                     input [15:0] c, input [15:0] h, input [15:0] w);
        integer i, j;
        reg [255:0] hb;
        reg [31:0] crc;
        reg [255:0] exp;
        begin
            hb = mem[addr[16:5]];
            check(hb[31:0] == 32'h4548_4452, "head magic");
            check(hb[39:32] == 8'h01, "head version");
            check(hb[47:40] == model, "head model");
            check(hb[55:48] == dtype, "head dtype");
            check(hb[63:56] == flags, "head flags");
            check(hb[95:64] == frame, "head frame_id");
            check(hb[103:96] == node, "head node_id");
            check(hb[127:112] == c, "head C");
            check(hb[143:128] == h, "head H");
            check(hb[159:144] == w, "head W");
            check(hb[191:160] == (beats*32), "head byte_len");
            check(hb[223:192] == (addr + 32), "head payload address");
            crc = 32'hFFFF_FFFF;
            for (i = 0; i < beats; i = i + 1) begin
                exp = pattern ^ i;
                check(mem[addr[16:5] + 1 + i] == exp, "payload data");
                for (j = 0; j < 32; j = j + 1)
                    crc = crc32_byte(crc, exp[j*8 +: 8]);
            end
            check(hb[255:224] == (32'hFFFF_FFFF ^ crc), "head crc32");
        end
    endtask

    integer i;
    reg [31:0] ca, cl;
    reg [255:0] pat;

    initial begin
        head_valid = 0; head_model = 0; head_frame_id = 0; head_node_id = 0;
        head_dtype = 0; head_flags = 0; head_c = 0; head_h = 0; head_w = 0;
        head_byte_len = 0;
        tile_valid = 0; tile_data = 0; tile_last = 0;
        wr_ready = 1; ack_valid = 0; ack_len = 0;
        for (i = 0; i < 32768; i = i + 1) mem[i] = 256'd0;

        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (5) @(posedge clk);

        // 1. 64-byte payload (2 beats)
        pat = 256'hA5A5_5A5A_0123_4567_89AB_CDEF_0011_2233;
        drain_head(8'd1, 32'd7, 8'd4, 8'd8, 8'h03, 16'd24, 16'd12, 16'd20, 32'd64);
        drain_payload(2, pat);
        wait_commit(ca, cl);
        check(cl == 32'd96, "commit length 64+32");
        check_entry(ca, 2, pat, 8'd1, 32'd7, 8'd4, 8'd8, 8'h03, 16'd24, 16'd12, 16'd20);
        drain_ack(cl);

        // 2. 256-byte payload (8 beats)
        pat = 256'h1122_3344_5566_7788_99AA_BBCC_DDEE_FF00;
        drain_head(8'd2, 32'd8, 8'd5, 8'd9, 8'h00, 16'd48, 16'd24, 16'd40, 32'd256);
        drain_payload(8, pat);
        wait_commit(ca, cl);
        check(cl == 32'd288, "commit length 256+32");
        check_entry(ca, 8, pat, 8'd2, 32'd8, 8'd5, 8'd9, 8'h00, 16'd48, 16'd24, 16'd40);
        drain_ack(cl);

        // 3. 6144-byte payload (192 beats)
        pat = 256'hDEAD_BEEF_CAFE_0123_4567_89AB_0011_2233;
        drain_head(8'd3, 32'd9, 8'd6, 8'd10, 8'h01, 16'd128, 16'd12, 16'd20, 32'd6144);
        drain_payload(192, pat);
        wait_commit(ca, cl);
        check(cl == 32'd6176, "commit length 6144+32");
        // spot-check the first and last payload beats instead of all 192
        check(mem[ca[16:5] + 1] == pat, "payload first beat");
        check(mem[ca[16:5] + 192] == (pat ^ 191), "payload last beat");
        drain_ack(cl);

        // 4. overflow: 6144 then another 2048 without ACK
        pat = 256'h0102_0304_0506_0708_090A_0B0C_0D0E_0F10;
        drain_head(8'd4, 32'd10, 8'd7, 8'd11, 8'h00, 16'd24, 16'd12, 16'd20, 32'd6144);
        drain_payload(192, pat);
        wait_commit(ca, cl);
        // no ack
        drain_head(8'd4, 32'd11, 8'd7, 8'd11, 8'h00, 16'd24, 16'd12, 16'd20, 32'd2048);
        repeat (4) @(posedge clk);
        check(fault == 1'b1, "ring overflow fault");
        check(fault_code == 8'h08, "ring overflow fault code");

        // 5. bad length > 6144
        drain_head(8'd5, 32'd12, 8'd8, 8'd12, 8'h00, 16'd24, 16'd12, 16'd20, 32'd6176);
        repeat (4) @(posedge clk);
        check(fault == 1'b1, "oversize fault");
        check(fault_code == 8'h08, "oversize fault code");

        // 6. zero length
        drain_head(8'd6, 32'd13, 8'd9, 8'd12, 8'h00, 16'd24, 16'd12, 16'd20, 32'd0);
        repeat (4) @(posedge clk);
        check(fault == 1'b1, "zero-length fault");

        repeat (10) @(posedge clk);
        $display("TB_P10_DRAIN: %0s checks=%0d errors=%0d",
                 (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end

    initial begin
        #20_000_000;
        $display("TB_P10_DRAIN: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $finish;
    end
endmodule
