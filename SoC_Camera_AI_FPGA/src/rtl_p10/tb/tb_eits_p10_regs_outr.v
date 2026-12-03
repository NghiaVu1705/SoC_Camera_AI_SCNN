// Author TB of eits_p10_regs_outr (WP-REGS, contract S5.3 OUTR table, Spec D.8, S5.5 head commit).
//
// The engine side is a behavioural head ring with the semantics of eits_p10_head_writer (monotonic 32-bit byte counters,
// used = wr - rd, free = RING_SIZE - used, an ACK pulse larger than the used bytes is ignored).  Covered: reset values and
// parameter reflection, pointer read-through (32-bit), STATUS (EMPTY, FULL, ACK_ERR W1C), ACK pulse (one cycle, length,
// never for a rejected ACK, boundary len == used / used + 1, len 0, 32-bit modular used), COMMITS (one count per ring_wr_ptr change, consecutive-cycle changes, 32-bit wrap, the datapath
// reset that clears both pointers is not a commit, saturation), head_commit_evt, read-only registers ignore writes,
// unmapped offsets read 0, reset.
// Prints  TB_P10_REGS_OUTR: PASS checks=N errors=0  (or FAIL), exit status 0 / 1.
`timescale 1ns/1ps
module tb_eits_p10_regs_outr;
    reg clk = 1'b0;
    always #10 clk = ~clk;
    reg rst_n = 1'b0;

    integer checks = 0, errors = 0;
    task check(input cond, input [8*72-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("FAIL: %0s t=%0t", msg, $time);
            end
        end
    endtask
    task check_eq(input [31:0] got, input [31:0] exp, input [8*72-1:0] msg);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("FAIL: %0s got=%08h exp=%08h t=%0t", msg, got, exp, $time);
            end
        end
    endtask
    task tick(input integer n);
        begin
            repeat (n) @(posedge clk);
            #1;
        end
    endtask

    // ------------------------------------------------------------ DUT + behavioural head ring
    localparam [31:0] RING_SIZE = 32'h0010_0000;
    reg         psel = 1'b0, penable = 1'b0, pwrite = 1'b0;
    reg  [5:0]  paddr = 6'd0;
    reg  [31:0] pwdata = 32'd0;
    wire [31:0] prdata;
    wire        pready, pslverr;
    reg  [31:0] wr_ptr = 32'd0, rd_ptr = 32'd0;
    wire [31:0] free_bytes = RING_SIZE - (wr_ptr - rd_ptr);
    wire        ack_valid;
    wire [31:0] ack_len;
    wire        commit_evt;

    eits_p10_regs_outr u_dut (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .ring_wr_ptr(wr_ptr), .ring_rd_ptr(rd_ptr), .ring_free_bytes(free_bytes),
        .ring_ack_valid(ack_valid), .ring_ack_len(ack_len), .head_commit_evt(commit_evt));

    // parameter reflection
    wire [31:0] prdata2;
    reg  [5:0]  paddr2 = 6'd0;
    eits_p10_regs_outr #(.OUT_RING_BASE(32'h1234_5000), .RING_SIZE(32'h0002_0000)) u_p (
        .clk(clk), .rst_n(rst_n),
        .psel(1'b0), .penable(1'b0), .pwrite(1'b0), .paddr(paddr2), .pwdata(32'd0),
        .prdata(prdata2), .pready(), .pslverr(),
        .ring_wr_ptr(32'd0), .ring_rd_ptr(32'd0), .ring_free_bytes(32'h0002_0000),
        .ring_ack_valid(), .ring_ack_len(), .head_commit_evt());

    // head ring behaviour (head_writer: ack_ok = ack_valid && ack_len <= used)
    always @(posedge clk) begin
        if (ack_valid && (ack_len <= (wr_ptr - rd_ptr))) rd_ptr <= rd_ptr + ack_len;
    end

    // monitors: ack pulses and commit events
    integer n_ack = 0, n_ack_cycles = 0, n_commit_evt = 0;
    reg [31:0] last_ack_len = 32'd0;
    reg ack_d = 1'b0;
    always @(posedge clk) begin
        ack_d <= ack_valid;
        if (ack_valid) begin n_ack_cycles <= n_ack_cycles + 1; last_ack_len <= ack_len; end
        if (ack_valid && !ack_d) n_ack <= n_ack + 1;
        if (commit_evt) n_commit_evt <= n_commit_evt + 1;
    end

    // ------------------------------------------------------------ APB master
    reg [31:0] rd;
    task apb_wr(input [5:0] a, input [31:0] d);
        begin
            @(posedge clk); #1; psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = a; pwdata = d;
            @(posedge clk); #1; penable = 1'b1;
            @(posedge clk); #1; psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
        end
    endtask
    task apb_rd(input [5:0] a);
        begin
            @(posedge clk); #1; psel = 1'b1; penable = 1'b0; pwrite = 1'b0; paddr = a;
            @(posedge clk); #1; penable = 1'b1;
            @(negedge clk); rd = prdata;
            @(posedge clk); #1; psel = 1'b0; penable = 1'b0;
        end
    endtask
    task commit(input [31:0] len);          // the head writer commits a record: wr_ptr += len
        begin
            @(posedge clk); #1; wr_ptr = wr_ptr + len;
        end
    endtask

    integer i, c0, a0, e0;
    reg [31:0] v;

    initial begin
        repeat (4) @(posedge clk); #1;
        rst_n = 1'b1;
        tick(3);

        // ====================================================== A. reset values and parameters
        apb_rd(6'h00); check_eq(rd, 32'h1030_0000, "BASE reset");
        apb_rd(6'h04); check_eq(rd, 32'h0010_0000, "SIZE reset");
        apb_rd(6'h08); check_eq(rd, 32'h0, "ACK reads 0");
        apb_rd(6'h0C); check_eq(rd, 32'h0, "WR_PTR reset");
        apb_rd(6'h10); check_eq(rd, 32'h0, "RD_PTR reset");
        apb_rd(6'h14); check_eq(rd, 32'h0010_0000, "FREE reset");
        apb_rd(6'h18); check_eq(rd, 32'h1, "STATUS reset (EMPTY)");
        apb_rd(6'h1C); check_eq(rd, 32'h0, "COMMITS reset");
        for (i = 32; i < 64; i = i + 4) begin
            apb_rd(i[5:0]); check_eq(rd, 32'd0, "unmapped offset reads 0");
        end
        check(ack_valid === 1'b0, "no ACK pulse after reset");
        check(pready === 1'b1 && pslverr === 1'b0, "pready 1 pslverr 0");
        paddr2 = 6'h00; #1; check_eq(prdata2, 32'h1234_5000, "BASE follows OUT_RING_BASE parameter");
        paddr2 = 6'h04; #1; check_eq(prdata2, 32'h0002_0000, "SIZE follows RING_SIZE parameter");

        // ====================================================== B. pointers, STATUS, commits
        c0 = n_commit_evt;
        commit(32'h0000_0140);                       // one record of 0x140 bytes
        tick(4);
        apb_rd(6'h0C); check_eq(rd, 32'h0000_0140, "WR_PTR follows ring_wr_ptr");
        apb_rd(6'h10); check_eq(rd, 32'h0, "RD_PTR still 0");
        apb_rd(6'h14); check_eq(rd, 32'h0010_0000 - 32'h140, "FREE follows ring_free_bytes");
        apb_rd(6'h18); check_eq(rd, 32'h0, "STATUS: not empty, not full");
        apb_rd(6'h1C); check_eq(rd, 32'h1, "COMMITS 1");
        check(n_commit_evt == c0 + 1, "head_commit_evt pulsed once");
        commit(32'h0000_0060); commit(32'h0000_0200);   // two commits in consecutive cycles
        tick(4);
        apb_rd(6'h1C); check_eq(rd, 32'h3, "COMMITS counts consecutive-cycle changes");
        check(n_commit_evt == c0 + 3, "head_commit_evt pulsed three times");
        apb_rd(6'h0C); check_eq(rd, 32'h0000_03A0, "WR_PTR 0x3A0");

        // ====================================================== C. ACK pulse, boundary, rejection
        a0 = n_ack;
        apb_wr(6'h08, 32'h0000_0140);                // ACK the first record: accepted
        tick(3);
        check(n_ack == a0 + 1 && n_ack_cycles == 1, "ACK 0x140: one 1-cycle ack_valid pulse");
        check_eq(last_ack_len, 32'h0000_0140, "ack_len = written value");
        apb_rd(6'h10); check_eq(rd, 32'h0000_0140, "RD_PTR advanced");
        apb_rd(6'h18); check_eq(rd, 32'h0, "STATUS after a good ACK");
        // used = 0x3A0 - 0x140 = 0x260: len == used accepted, len == used + 1 rejected
        a0 = n_ack;
        apb_wr(6'h08, 32'h0000_0261);
        tick(3);
        check(n_ack == a0, "ACK used+1: no ack_valid pulse (not forwarded)");
        apb_rd(6'h18); check_eq(rd, 32'h4, "ACK_ERR set (bit 2)");
        apb_rd(6'h10); check_eq(rd, 32'h0000_0140, "RD_PTR unchanged by the rejected ACK");
        apb_wr(6'h08, 32'h0000_0260);
        tick(3);
        check(n_ack == a0 + 1, "ACK == used accepted");
        apb_rd(6'h10); check_eq(rd, 32'h0000_03A0, "RD_PTR == WR_PTR after ACK == used");
        apb_rd(6'h18); check_eq(rd, 32'h5, "EMPTY again, ACK_ERR still set");
        // ACK_ERR is W1C: writing 0 / other bits keeps it, writing bit 2 clears it
        apb_wr(6'h18, 32'h0000_0003); apb_rd(6'h18); check_eq(rd, 32'h5, "W1C of bits 0/1 does not clear ACK_ERR");
        apb_wr(6'h18, 32'h0000_0000); apb_rd(6'h18); check_eq(rd, 32'h5, "W1C of 0 keeps ACK_ERR");
        apb_wr(6'h18, 32'h0000_0004); apb_rd(6'h18); check_eq(rd, 32'h1, "W1C bit 2 clears ACK_ERR");
        // a good ACK does not clear ACK_ERR; an ACK on an empty ring is an error
        apb_wr(6'h08, 32'h0000_0020); tick(3);
        apb_rd(6'h18); check_eq(rd, 32'h5, "ACK 0x20 on an empty ring: ACK_ERR");
        check(n_ack == a0 + 1, "no pulse for the ACK on an empty ring");
        apb_wr(6'h18, 32'h4);
        // zero-length ACK: forwarded as a no-op, no error
        a0 = n_ack;
        apb_wr(6'h08, 32'h0); tick(3);
        check(n_ack == a0 + 1 && last_ack_len == 32'd0, "ACK 0 forwarded with len 0");
        apb_rd(6'h18); check_eq(rd, 32'h1, "ACK 0 is not an error");
        // huge ACK values are rejected
        apb_wr(6'h08, 32'hFFFF_FFFF); tick(3);
        apb_rd(6'h18); check_eq(rd, 32'h5, "ACK 0xFFFFFFFF rejected");
        apb_wr(6'h18, 32'h4);
        // error then W1C leaves ACK_ERR clear (a clear and an error cannot share one APB access)
        apb_wr(6'h08, 32'h0000_0100); apb_wr(6'h18, 32'h4); apb_rd(6'h18);
        check_eq(rd, 32'h1, "error then W1C leaves ACK_ERR clear");

        // ====================================================== D. FULL / EMPTY and 32-bit modular pointers
        wr_ptr = 32'h0001_0000; rd_ptr = 32'h0001_0000; tick(2);
        apb_rd(6'h18); check_eq(rd, 32'h1, "wr == rd (non-zero): EMPTY");
        wr_ptr = 32'h0011_0000; tick(2);                                // used = 1 MiB: FULL (free 0)
        apb_rd(6'h14); check_eq(rd, 32'h0, "FREE 0 when the ring is full");
        apb_rd(6'h18); check_eq(rd, 32'h2, "STATUS: FULL");
        // wrap: wr just past 2^32, rd just before: used = 0x20
        rd_ptr = 32'hFFFF_FFF0; wr_ptr = 32'h0000_0010; tick(3);
        apb_rd(6'h0C); check_eq(rd, 32'h0000_0010, "WR_PTR 32-bit");
        apb_rd(6'h10); check_eq(rd, 32'hFFFF_FFF0, "RD_PTR 32-bit");
        a0 = n_ack;
        apb_wr(6'h08, 32'h0000_0021); tick(3);
        check(n_ack == a0, "wrapped pointers: used 0x20, ACK 0x21 rejected");
        apb_wr(6'h08, 32'h0000_0020); tick(3);
        check(n_ack == a0 + 1, "wrapped pointers: ACK 0x20 accepted");
        apb_rd(6'h10); check_eq(rd, 32'h0000_0010, "RD_PTR wrapped to 0x10");
        apb_wr(6'h18, 32'h4);
        // the full 32-bit length path: a ring with a large used count (the block is generic in RING_SIZE) takes a large ACK
        wr_ptr = 32'h0300_0000; rd_ptr = 32'h0000_0000; tick(3);
        a0 = n_ack;
        apb_wr(6'h08, 32'h0123_4560); tick(3);
        check(n_ack == a0 + 1, "large ACK within the used bytes accepted");
        check_eq(last_ack_len, 32'h0123_4560, "ack_len carries all 32 bits");
        apb_rd(6'h10); check_eq(rd, 32'h0123_4560, "RD_PTR advanced by the 32-bit length");
        apb_wr(6'h08, 32'h0300_0000); tick(3);
        check(n_ack == a0 + 1, "ACK beyond the remaining used bytes rejected");
        apb_wr(6'h18, 32'h4);

        // ====================================================== E. COMMITS: wrap, datapath reset, saturation
        wr_ptr = 32'd0; rd_ptr = 32'd0; tick(6);                       // datapath reset (SOFT_RESET): both pointers cleared
        apb_rd(6'h1C); v = rd;
        c0 = n_commit_evt;
        // commit across the 2^32 wrap
        wr_ptr = 32'hFFFF_FFC0; rd_ptr = 32'hFFFF_FF00; tick(4);       // jump (reset to arbitrary): counts as a change
        apb_rd(6'h1C); check_eq(rd, v + 32'd1, "a pointer jump to non-zero counts as a change");
        commit(32'h0000_0080);                                          // 0xFFFFFFC0 + 0x80 = 0x40 (wrapped)
        tick(4);
        apb_rd(6'h1C); check_eq(rd, v + 32'd2, "commit across the 2^32 wrap counts");
        // datapath reset: wr 0x40 -> 0 together with rd -> 0
        rd_ptr = 32'd0; wr_ptr = 32'd0; tick(4);
        apb_rd(6'h1C); check_eq(rd, v + 32'd2, "both pointers cleared together: not a commit");
        check(n_commit_evt == c0 + 2, "no head_commit_evt for the pointer clear");
        // wr -> 0 by a real wrap while rd != 0 is a commit
        wr_ptr = 32'hFFFF_FFE0; rd_ptr = 32'hFFFF_FF00; tick(3);
        c0 = n_commit_evt; apb_rd(6'h1C); v = rd;
        commit(32'h0000_0020);                                          // wr = 0, rd = 0xFFFFFF00
        tick(4);
        apb_rd(6'h1C); check_eq(rd, v + 32'd1, "wr wraps to 0 with rd != 0: counted");
        check(n_commit_evt == c0 + 1, "head_commit_evt for the wrap commit");
        wr_ptr = 32'd0; rd_ptr = 32'd0; tick(4);
        // saturation
        @(negedge clk); u_dut.commits_r = 32'hFFFF_FFFE;
        commit(32'h40); commit(32'h40); commit(32'h40); commit(32'h40);
        tick(5);
        apb_rd(6'h1C); check_eq(rd, 32'hFFFF_FFFF, "COMMITS saturates at 0xFFFFFFFF");
        wr_ptr = 32'd0; rd_ptr = 32'd0; tick(4);

        // ====================================================== F. read-only registers ignore writes, unmapped offsets
        wr_ptr = 32'h0000_1000; rd_ptr = 32'h0000_0400; tick(4);
        for (i = 0; i < 16; i = i + 1) begin
            if (i != 2 && i != 6) begin       // ACK and STATUS are exercised above
                apb_rd(i * 4);
                v = rd;
                apb_wr(i * 4, 32'hFFFF_FFFF);
                apb_rd(i * 4);
                check_eq(rd, v, "read-only / unmapped register ignores writes");
            end
        end
        tick(3);
        apb_rd(6'h08); check_eq(rd, 32'h0, "ACK (WO) reads 0");
        check(ack_valid === 1'b0, "writes to read-only registers raise no ACK pulse");
        wr_ptr = 32'd0; rd_ptr = 32'd0; tick(4);

        // ====================================================== G. reset in the middle of operation
        commit(32'h100); tick(3);
        apb_wr(6'h08, 32'h0000_0200); tick(3);                           // rejected: ACK_ERR set
        apb_rd(6'h18); check((rd & 32'h4) != 0, "ACK_ERR set before the reset");
        @(posedge clk); #1; rst_n = 1'b0;
        tick(3); rst_n = 1'b1;
        tick(3);
        apb_rd(6'h18); check_eq(rd, 32'h0, "reset: ACK_ERR cleared, ring not empty (wr != rd)");
        apb_rd(6'h1C); check_eq(rd, 32'h0, "reset: COMMITS cleared, no event for the pointer level at reset");
        check(ack_valid === 1'b0, "reset: no ACK pulse");

        tick(3);
        $display("TB_P10_REGS_OUTR: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        if (errors != 0) $fatal(1, "tb_eits_p10_regs_outr failed");
        $finish;
    end

    initial begin
        #20_000_000;
        $display("TB_P10_REGS_OUTR: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $fatal(1, "timeout");
    end
endmodule
