// Independent P8-08 event-spool TB (DV-owned).
// 32 B header (magic/version/type/len/seq/timestamp/site/track/flags/CRC16),
// payload beats, commit/seq, ring ACK/wrap/overflow and fault 0x08.
// RING_SIZE is reduced to 4096 so wrap/overflow are reachable quickly.
`timescale 1ns/1ps
module tb_p10_event;
    localparam RING = 4096;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    integer checks = 0, errors = 0;
    task check(input cond, input [1023:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("TB_P10_EVENT: MISMATCH %0s", msg);
            end
        end
    endtask

    reg [31:0] ring_base = 32'h3000_0000;
    reg event_valid = 0, payload_valid = 0;
    reg [7:0] ev_version = 0, ev_type = 0;
    reg [15:0] ev_len = 0, ev_flags = 0;
    reg [63:0] ev_timestamp = 0;
    reg [31:0] ev_site = 0, ev_track = 0;
    reg [255:0] payload_data = 0;
    reg payload_last = 0;
    wire event_ready, payload_ready;
    reg ack_valid = 0;
    reg [31:0] ack_len = 0;
    wire wr_valid;
    reg wr_ready = 1;
    wire [31:0] wr_addr;
    wire [255:0] wr_data;
    wire wr_last;
    wire commit_valid;
    wire [31:0] commit_addr;
    wire [15:0] commit_len;
    wire [31:0] seq, wr_ptr, rd_ptr, free_bytes;
    wire fault;
    wire [7:0] fault_code;
    wire busy;

    eits_p10_event_spool #(.RING_SIZE(RING)) u_dut (
        .clk(clk), .rst_n(rst_n), .ring_base(ring_base),
        .event_valid(event_valid), .event_ready(event_ready),
        .ev_version(ev_version), .ev_type(ev_type), .ev_len(ev_len),
        .ev_timestamp(ev_timestamp), .ev_site(ev_site), .ev_track(ev_track),
        .ev_flags(ev_flags), .payload_valid(payload_valid),
        .payload_ready(payload_ready), .payload_data(payload_data),
        .payload_last(payload_last), .ack_valid(ack_valid), .ack_len(ack_len),
        .wr_valid(wr_valid), .wr_ready(wr_ready), .wr_addr(wr_addr),
        .wr_data(wr_data), .wr_last(wr_last), .commit_valid(commit_valid),
        .commit_addr(commit_addr), .commit_len(commit_len), .seq(seq),
        .wr_ptr(wr_ptr), .rd_ptr(rd_ptr), .free_bytes(free_bytes),
        .fault(fault), .fault_code(fault_code), .busy(busy));

    // 4096 B ring = 128 x 256-bit words
    reg [255:0] mem [0:127];
    integer i;
    initial for (i = 0; i < 128; i = i + 1) mem[i] = 256'd0;
    always @(posedge clk) if (wr_valid && wr_ready)
        mem[wr_addr[11:5]] <= wr_data;

    function [15:0] crc16_ccitt(input [239:0] h);
        integer k, b;
        reg [15:0] c;
        reg [7:0] bytev;
        begin
            c = 16'hFFFF;
            for (k = 0; k < 30; k = k + 1) begin
                bytev = h[k*8 +: 8];
                for (b = 0; b < 8; b = b + 1) begin
                    if ((c[15] ^ bytev[7]) != 1'b0) c = (c << 1) ^ 16'h1021;
                    else c = c << 1;
                    bytev = bytev << 1;
                end
            end
            crc16_ccitt = c;
        end
    endfunction

    reg auto_ack = 1;
    task send_event(input [15:0] len, input [7:0] ver, input [7:0] typ,
                    input [63:0] ts, input [31:0] site, input [31:0] track,
                    input [15:0] flags, input [255:0] pat);
        integer beats, b;
        reg [239:0] hdr;
        reg [15:0] crc;
        reg [255:0] exp_hdr;
        reg [31:0] ca;
        reg [15:0] cl;
        reg [31:0] seq_before;
        integer n;
        begin
            beats = (len - 1) / 32;
            seq_before = seq;
            hdr = {flags, track, site, ts, seq_before, len, typ, ver, 32'h5354_4945};
            crc = crc16_ccitt(hdr);
            @(negedge clk);
            event_valid = 1; ev_len = len; ev_version = ver; ev_type = typ;
            ev_timestamp = ts; ev_site = site; ev_track = track; ev_flags = flags;
            while (!event_ready) @(negedge clk);
            @(posedge clk);
            @(negedge clk); event_valid = 0;
            for (b = 0; b < beats; b = b + 1) begin
                @(negedge clk);
                payload_valid = 1; payload_data = pat ^ b;
                payload_last = (b == beats - 1);
                while (!payload_ready) @(negedge clk);
                @(posedge clk);
                @(negedge clk); payload_valid = 0;
            end
            n = 0;
            while (!commit_valid && n < 500) begin @(posedge clk); n = n + 1; end
            check(n < 500, "EVENT commit arrives");
            ca = commit_addr; cl = commit_len;
            check(cl == (32 + beats * 32), "EVENT commit length");
            // header beat
            exp_hdr = {crc, flags, track, site, ts, seq_before, len, typ, ver, 32'h5354_4945};
            check(mem[ca[11:5]] == exp_hdr, "EVENT header word");
            check(mem[ca[11:5]][31:0] == 32'h5354_4945, "EVENT magic EITS");
            check(mem[ca[11:5]][39:32] == ver, "EVENT version");
            check(mem[ca[11:5]][47:40] == typ, "EVENT type");
            check(mem[ca[11:5]][63:48] == len, "EVENT length");
            check(mem[ca[11:5]][95:64] == seq_before, "EVENT seq");
            check(mem[ca[11:5]][159:96] == ts, "EVENT timestamp");
            check(mem[ca[11:5]][191:160] == site, "EVENT site");
            check(mem[ca[11:5]][223:192] == track, "EVENT track");
            check(mem[ca[11:5]][239:224] == flags, "EVENT flags");
            check(mem[ca[11:5]][255:240] == crc, "EVENT CRC16");
            for (b = 0; b < beats; b = b + 1)
                check(mem[ca[11:5] + 1 + b] == (pat ^ b), "EVENT payload beat");
            if (auto_ack) begin
                @(negedge clk); ack_valid = 1; ack_len = cl;
                @(negedge clk); ack_valid = 0;
            end
        end
    endtask

    integer n;
    reg [255:0] pat;
    initial begin
        repeat (4) @(posedge clk); rst_n = 1; repeat (4) @(posedge clk);
        check(free_bytes == RING, "EVENT free reset");

        // 1. 32 B, no payload
        pat = 256'h0;
        send_event(16'd32, 8'd2, 8'd1, 64'h1122_3344_5566_7788,
                   32'hA1, 32'hB2, 16'hC3, pat);
        check(seq == 32'd1, "EVENT seq increments");

        // 2. 64 B, one payload beat
        pat = 256'h1111_2222_3333_4444_5555_6666_7777_8888;
        send_event(16'd64, 8'd1, 8'd3, 64'hDEAD_BEEF_CAFE_0123,
                   32'h1234_5678, 32'h9ABC_DEF0, 16'h0005, pat);

        // 3. 512 B, 15 payload beats
        pat = 256'hA5A5_5A5A_0123_4567_89AB_CDEF_0011_2233;
        send_event(16'd512, 8'd1, 8'd4, 64'h0, 0, 0, 16'h0000, pat);

        // 4. 96 B, two payload beats
        pat = 256'hFEDC_BA98_7654_3210_0123_4567_89AB_CDEF;
        send_event(16'd96, 8'd3, 8'd5, 64'hFFFF_FFFF_0000_0000,
                   32'hCAFE_BABE, 32'hDEAD_BEEF, 16'hFFFF, pat);

        // 5. undersize / oversize fault 0x08
        @(negedge clk); event_valid = 1; ev_len = 16'd31;
        @(posedge clk); @(negedge clk); event_valid = 0;
        repeat (3) @(posedge clk);
        check(fault === 1'b1 && fault_code === 8'h08, "EVENT undersize fault");
        @(negedge clk); rst_n = 0; repeat (3) @(posedge clk);
        @(negedge clk); rst_n = 1; repeat (3) @(posedge clk);
        @(negedge clk); event_valid = 1; ev_len = 16'd513;
        @(posedge clk); @(negedge clk); event_valid = 0;
        repeat (3) @(posedge clk);
        check(fault === 1'b1 && fault_code === 8'h08, "EVENT oversize fault");
        @(negedge clk); rst_n = 0; repeat (3) @(posedge clk);
        @(negedge clk); rst_n = 1; repeat (3) @(posedge clk);

        // 6. ring overflow: 512 B event, no ACK, repeat until fault
        auto_ack = 0;
        pat = 256'h0102_0304_0506_0708_090A_0B0C_0D0E_0F10;
        send_event(16'd512, 1, 6, 0, 0, 0, 0, pat);
        // eight 512 B events fill the 4096 B ring exactly
        send_event(16'd512, 1, 6, 0, 0, 0, 0, pat);
        send_event(16'd512, 1, 6, 0, 0, 0, 0, pat);
        send_event(16'd512, 1, 6, 0, 0, 0, 0, pat);
        send_event(16'd512, 1, 6, 0, 0, 0, 0, pat);
        send_event(16'd512, 1, 6, 0, 0, 0, 0, pat);
        send_event(16'd512, 1, 6, 0, 0, 0, 0, pat);
        send_event(16'd512, 1, 6, 0, 0, 0, 0, pat);
        @(negedge clk); event_valid = 1; ev_len = 16'd512;
        @(posedge clk); @(negedge clk); event_valid = 0;
        repeat (3) @(posedge clk);
        check(fault === 1'b1 && fault_code === 8'h08, "EVENT ring overflow fault");
        auto_ack = 1;

        repeat (4) @(posedge clk);
        if (errors == 0) $display("TB_P10_EVENT: PASS checks=%0d errors=0", checks);
        else $display("TB_P10_EVENT: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #4000000; $display("TB_P10_EVENT: FAIL watchdog"); $fatal(1); end
endmodule
