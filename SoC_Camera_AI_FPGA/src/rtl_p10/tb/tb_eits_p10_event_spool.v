`timescale 1ns/1ps
module tb_eits_p10_event_spool;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    integer checks = 0, errors = 0;
    task check(input cond, input [255:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; $display("FAIL: %0s t=%0t", msg, $time); end
        end
    endtask

    function [15:0] crc16_byte(input [15:0] c, input [7:0] b);
        integer i;
        reg [15:0] x;
        reg [7:0] y;
        begin
            x = c; y = b;
            for (i = 0; i < 8; i = i + 1) begin
                if ((x[15] ^ y[7]) != 1'b0) x = (x << 1) ^ 16'h1021;
                else                         x = x << 1;
                y = y << 1;
            end
            crc16_byte = x;
        end
    endfunction

    reg [31:0] ring_base;
    reg event_valid;
    wire event_ready;
    reg [7:0] ev_version, ev_type;
    reg [15:0] ev_len, ev_flags;
    reg [63:0] ev_timestamp;
    reg [31:0] ev_site, ev_track;
    reg payload_valid;
    wire payload_ready;
    reg [255:0] payload_data;
    reg payload_last;
    reg ack_valid;
    reg [31:0] ack_len;
    wire wr_valid;
    reg wr_ready;
    wire [31:0] wr_addr;
    wire [255:0] wr_data;
    wire wr_last;
    wire commit_valid;
    wire [31:0] commit_addr;
    wire [15:0] commit_len;
    wire [31:0] seq;
    wire [31:0] wr_ptr, rd_ptr, free_bytes;
    wire fault;
    wire [7:0] fault_code;
    wire busy;

    reg [255:0] mem [0:255];

    eits_p10_event_spool #(.RING_SIZE(32'd8192)) u_dut (
        .clk(clk), .rst_n(rst_n), .ring_base(ring_base),
        .event_valid(event_valid), .event_ready(event_ready),
        .ev_version(ev_version), .ev_type(ev_type), .ev_len(ev_len),
        .ev_timestamp(ev_timestamp), .ev_site(ev_site), .ev_track(ev_track),
        .ev_flags(ev_flags),
        .payload_valid(payload_valid), .payload_ready(payload_ready),
        .payload_data(payload_data), .payload_last(payload_last),
        .ack_valid(ack_valid), .ack_len(ack_len),
        .wr_valid(wr_valid), .wr_ready(wr_ready), .wr_addr(wr_addr),
        .wr_data(wr_data), .wr_last(wr_last),
        .commit_valid(commit_valid), .commit_addr(commit_addr),
        .commit_len(commit_len), .seq(seq),
        .wr_ptr(wr_ptr), .rd_ptr(rd_ptr), .free_bytes(free_bytes),
        .fault(fault), .fault_code(fault_code), .busy(busy)
    );

    always @(posedge clk) begin
        if (wr_valid && wr_ready) mem[wr_addr[16:5]] <= wr_data;
    end

    task send_event(input [7:0] ver, input [7:0] typ, input [15:0] len,
                    input [63:0] ts, input [31:0] site, input [31:0] track,
                    input [15:0] flags, input integer beats, input [255:0] pat,
                    output [31:0] ca, output [15:0] cl, output [31:0] sq);
        integer i, j;
        reg [239:0] hdr;
        reg [15:0] crc;
        begin
            @(negedge clk);
            ev_version = ver; ev_type = typ; ev_len = len;
            ev_timestamp = ts; ev_site = site; ev_track = track; ev_flags = flags;
            event_valid = 1;
            @(posedge clk);
            while (!event_ready) @(posedge clk);
            @(negedge clk);
            event_valid = 0;
            for (i = 0; i < beats; i = i + 1) begin
                @(negedge clk);
                payload_valid = 1; payload_data = pat + i;
                payload_last = (i == beats-1);
                @(posedge clk);
                while (!payload_ready) @(posedge clk);
                @(negedge clk);
                payload_valid = 0;
            end
            i = 0;
            while (!commit_valid && i < 1000) begin @(posedge clk); i = i + 1; end
            check(i < 1000, "event commit");
            ca = commit_addr; cl = commit_len; sq = seq - 32'd1;
            // check header
            hdr = {flags, track, site, ts, sq, len, typ, ver, 32'h5354_4945};
            crc = 16'hFFFF;
            for (j = 0; j < 30; j = j + 1) crc = crc16_byte(crc, hdr[j*8 +: 8]);
            check(mem[ca[16:5]][31:0] == 32'h5354_4945, "header magic");
            check(mem[ca[16:5]][39:32] == ver, "header version");
            check(mem[ca[16:5]][47:40] == typ, "header type");
            check(mem[ca[16:5]][63:48] == len, "header length");
            check(mem[ca[16:5]][95:64] == sq, "header seq");
            check(mem[ca[16:5]][159:96] == ts, "header timestamp");
            check(mem[ca[16:5]][191:160] == site, "header site");
            check(mem[ca[16:5]][223:192] == track, "header track");
            check(mem[ca[16:5]][239:224] == flags, "header flags");
            check(mem[ca[16:5]][255:240] == crc, "header crc16");
            for (i = 0; i < beats; i = i + 1)
                check(mem[ca[16:5] + 1 + i] == (pat + i), "payload beat");
            check(cl == (32 + beats * 32), "commit length");
        end
    endtask

    task do_ack(input [31:0] len);
        begin
            @(negedge clk); ack_valid = 1; ack_len = len;
            @(negedge clk); ack_valid = 0;
        end
    endtask

    integer i;
    reg [31:0] ca, sq;
    reg [15:0] cl;
    reg [255:0] pat;

    initial begin
        ring_base = 0; event_valid = 0; ev_version = 0; ev_type = 0;
        ev_len = 0; ev_timestamp = 0; ev_site = 0; ev_track = 0; ev_flags = 0;
        payload_valid = 0; payload_data = 0; payload_last = 0;
        ack_valid = 0; ack_len = 0; wr_ready = 1;
        for (i = 0; i < 256; i = i + 1) mem[i] = 0;
        repeat (5) @(posedge clk); rst_n = 1; repeat (5) @(posedge clk);

        pat = 256'h0123_4567_89AB_CDEF_0011_2233_4455_6677;
        send_event(8'd1, 8'd2, 16'd64, 64'h1122_3344_5566_7788,
                   32'hAABB_CCDD, 32'h1234_5678, 16'h0003, 1,
                   256'hA5A5_5A5A_0123_4567_89AB_CDEF_0011_2233,
                   ca, cl, sq);
        check(sq == 32'd0, "seq 0");
        do_ack(cl);

        send_event(8'd1, 8'd1, 16'd32, 64'h99AA_BBCC_DDEE_FF00,
                   32'h0000_0001, 32'h0000_0002, 16'h0000, 0,
                   256'd0, ca, cl, sq);
        check(sq == 32'd1, "seq 1");
        check(cl == 32'd32, "header-only length");
        do_ack(cl);

        // fill the 8192-byte ring with 512-byte events (16 entries, no ACK)
        for (i = 0; i < 16; i = i + 1) begin
            send_event(8'd1, 8'd3+i[7:0], 16'd512, i,
                       32'h10, 32'h20, 16'h1, 15, pat + i, ca, cl, sq);
        end
        // 17th event must fault
        @(negedge clk);
        ev_version = 8'd1; ev_type = 8'd9; ev_len = 16'd512;
        ev_timestamp = 0; ev_site = 0; ev_track = 0; ev_flags = 0;
        event_valid = 1;
        @(posedge clk);
        while (!event_ready) @(posedge clk);
        @(negedge clk); event_valid = 0;
        repeat (4) @(posedge clk);
        check(fault == 1'b1, "ring overflow fault");
        check(fault_code == 8'h08, "ring overflow code");

        // bad length -> fault
        @(negedge clk); ev_len = 16'd16; event_valid = 1;
        @(posedge clk);
        while (!event_ready) @(posedge clk);
        @(negedge clk); event_valid = 0;
        repeat (4) @(posedge clk);
        check(fault == 1'b1, "bad length fault");

        repeat (10) @(posedge clk);
        $display("TB_P10_SPOOL: %0s checks=%0d errors=%0d",
                 (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end
    initial begin #5_000_000; $display("TB_P10_SPOOL: FAIL timeout checks=%0d errors=%0d", checks, errors+1); $finish; end
endmodule
