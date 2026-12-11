// Author TB of eits_p10_regs_irqx (WP-REGS, contract S5.3 IRQX table, S5.5, D-10, D-11).
//
// Covered: reset values, RAW read-through of plic_irq, FORCE (RW 8 bits, OR into plic_irq_o), CAUSE (HEAD_COMMIT from the
// commit pulse, TRAF_FAULT from the RISING edge of the fault level, sticky, W1C per bit, a level cannot re-set a cleared
// bit, an event in the cycle of the clearing write wins), EN (RW [1:0], upper bits read 0), ext_spool_event = |(CAUSE & EN)
// for all 16 combinations, the 2-FF synchroniser of vid_err_in (latency of exactly two clock edges, level kept), read-only
// register ignores writes, unmapped offsets read 0, reset.
// Prints  TB_P10_REGS_IRQX: PASS checks=N errors=0  (or FAIL), exit status 0 / 1.
`timescale 1ns/1ps
module tb_eits_p10_regs_irqx;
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

    reg         psel = 1'b0, penable = 1'b0, pwrite = 1'b0;
    reg  [5:0]  paddr = 6'd0;
    reg  [31:0] pwdata = 32'd0;
    wire [31:0] prdata;
    wire        pready, pslverr;
    reg  [7:0]  plic_irq = 8'd0;
    wire [7:0]  plic_irq_o;
    reg         head_commit_evt = 1'b0, traf_fault = 1'b0, vid_err_in = 1'b0;
    wire        ext_vid_shell, ext_spool_event;

    eits_p10_regs_irqx u_dut (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .plic_irq(plic_irq), .plic_irq_o(plic_irq_o),
        .head_commit_evt(head_commit_evt), .traf_fault(traf_fault), .vid_err_in(vid_err_in),
        .ext_vid_shell(ext_vid_shell), .ext_spool_event(ext_spool_event));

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
    task commit_pulse;
        begin
            @(posedge clk); #1; head_commit_evt = 1'b1;
            @(posedge clk); #1; head_commit_evt = 1'b0;
        end
    endtask

    integer i, j, c0;
    reg [31:0] v;
    reg [1:0] cs, es;

    initial begin
        traf_fault = 1'b1;                       // the fault level is already high when the reset is released
        repeat (4) @(posedge clk); #1;
        rst_n = 1'b1;
        tick(4);

        // ====================================================== A. reset values
        apb_rd(6'h00); check_eq(rd, 32'h0, "RAW idle");
        apb_rd(6'h04); check_eq(rd, 32'h0, "FORCE reset");
        apb_rd(6'h08); check_eq(rd, 32'h0, "CAUSE reset: a fault level held at reset gives no event");
        apb_rd(6'h0C); check_eq(rd, 32'h0, "EN reset");
        for (i = 16; i < 64; i = i + 4) begin
            apb_rd(i[5:0]); check_eq(rd, 32'd0, "unmapped offset reads 0");
        end
        check(plic_irq_o == 8'd0 && ext_spool_event === 1'b0 && ext_vid_shell === 1'b0, "outputs idle after reset");
        check(pready === 1'b1 && pslverr === 1'b0, "pready 1 pslverr 0");
        traf_fault = 1'b0; tick(3);
        apb_rd(6'h08); check_eq(rd, 32'h0, "falling fault level sets nothing");

        // ====================================================== B. RAW and FORCE
        for (i = 0; i < 8; i = i + 1) begin
            plic_irq = 8'd1 << i; tick(1);
            apb_rd(6'h00); check_eq(rd, 32'd1 << i, "RAW follows plic_irq");
            check(plic_irq_o == (8'd1 << i), "plic_irq_o == plic_irq without FORCE");
        end
        plic_irq = 8'h5A; tick(1);
        apb_wr(6'h04, 32'hFFFF_FFFF); apb_rd(6'h04);
        check_eq(rd, 32'hFF, "FORCE all-ones reads 0xFF (8 bits)");
        check(plic_irq_o == 8'hFF, "FORCE all-ones forces every line");
        apb_rd(6'h00); check_eq(rd, 32'h5A, "RAW is before FORCE");
        apb_wr(6'h04, 32'h0000_00A5); apb_rd(6'h04);
        check_eq(rd, 32'hA5, "FORCE 0xA5");
        check(plic_irq_o == (8'h5A | 8'hA5), "plic_irq_o = plic_irq | FORCE");
        for (i = 0; i < 8; i = i + 1) begin
            apb_wr(6'h04, 32'd1 << i);
            plic_irq = 8'd0; tick(1);
            check(plic_irq_o == (8'd1 << i), "single FORCE bit alone");
        end
        apb_wr(6'h04, 32'h0); plic_irq = 8'd0; tick(2);
        check(plic_irq_o == 8'd0, "FORCE cleared");
        apb_wr(6'h04, 32'hFFFF_FF00); apb_rd(6'h04); check_eq(rd, 32'h0, "FORCE bits above 7 are ignored");
        apb_wr(6'h00, 32'hFFFF_FFFF); apb_rd(6'h00); check_eq(rd, 32'h0, "RAW is read-only");

        // ====================================================== C. CAUSE, EN, ext_spool_event
        c0 = 0;
        commit_pulse; tick(2);
        apb_rd(6'h08); check_eq(rd, 32'h1, "HEAD_COMMIT sets CAUSE[0]");
        traf_fault = 1'b1; tick(3);
        apb_rd(6'h08); check_eq(rd, 32'h3, "rising fault level sets CAUSE[1]");
        apb_wr(6'h08, 32'h1); apb_rd(6'h08); check_eq(rd, 32'h2, "W1C CAUSE[0] only");
        tick(5);
        apb_wr(6'h08, 32'h2); apb_rd(6'h08); check_eq(rd, 32'h0, "W1C CAUSE[1] clears while the level is high");
        tick(5);
        apb_rd(6'h08); check_eq(rd, 32'h0, "a fault level that stays high cannot re-set CAUSE[1]");
        traf_fault = 1'b0; tick(3);
        apb_rd(6'h08); check_eq(rd, 32'h0, "fault falling edge sets nothing");
        traf_fault = 1'b1; tick(3);
        apb_rd(6'h08); check_eq(rd, 32'h2, "a new fault rising edge sets CAUSE[1] again");
        apb_wr(6'h08, 32'hFFFF_FFFF); apb_rd(6'h08); check_eq(rd, 32'h0, "W1C all");
        traf_fault = 1'b0; tick(3);
        // a pulse of head_commit_evt held for several cycles is just a sticky bit
        @(posedge clk); #1; head_commit_evt = 1'b1; tick(4); head_commit_evt = 1'b0;
        apb_rd(6'h08); check_eq(rd, 32'h1, "multi-cycle commit pulse: sticky bit set");
        apb_wr(6'h08, 32'h1); tick(2);
        apb_rd(6'h08); check_eq(rd, 32'h0, "cleared and not re-set after the pulse ended");
        // an event in the cycle of the clearing write wins
        commit_pulse; tick(2);
        @(posedge clk); #1; psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = 6'h08; pwdata = 32'h3;
        @(posedge clk); #1; penable = 1'b1; head_commit_evt = 1'b1;
        @(posedge clk); #1; psel = 1'b0; penable = 1'b0; pwrite = 1'b0; head_commit_evt = 1'b0;
        tick(2);
        apb_rd(6'h08); check_eq(rd, 32'h1, "HEAD_COMMIT event in the cycle of the clearing write wins");
        @(posedge clk); #1; psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = 6'h08; pwdata = 32'h3;
        @(posedge clk); #1; penable = 1'b1; traf_fault = 1'b1;
        @(posedge clk); #1; psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
        tick(2);
        apb_rd(6'h08); check_eq(rd, 32'h2, "TRAF_FAULT event in the cycle of the clearing write wins");
        traf_fault = 1'b0; tick(2);
        apb_wr(6'h08, 32'h3); apb_rd(6'h08); check_eq(rd, 32'h0, "CAUSE cleared");

        // EN: [1:0] RW, ext_spool_event = |(CAUSE & EN) for all 16 combinations
        apb_wr(6'h0C, 32'hFFFF_FFFF); apb_rd(6'h0C); check_eq(rd, 32'h3, "EN all-ones reads 0x3");
        apb_wr(6'h0C, 32'h0000_0000); apb_rd(6'h0C); check_eq(rd, 32'h0, "EN 0");
        for (i = 0; i < 4; i = i + 1) begin
            for (j = 0; j < 4; j = j + 1) begin
                // CAUSE = i, EN = j
                apb_wr(6'h08, 32'h3);
                if (i[0]) commit_pulse;
                if (i[1]) begin traf_fault = 1'b1; tick(3); traf_fault = 1'b0; tick(2); end
                apb_wr(6'h0C, j);
                tick(2);
                apb_rd(6'h08); cs = rd[1:0];
                apb_rd(6'h0C); es = rd[1:0];
                check(cs == i[1:0] && es == j[1:0], "CAUSE / EN as programmed");
                check(ext_spool_event === ((cs & es) != 2'b00), "ext_spool_event = |(CAUSE & EN)");
            end
        end
        // ext_spool_event is a level: it stays while the cause is set and drops with the W1C
        apb_wr(6'h08, 32'h3); apb_wr(6'h0C, 32'h3); commit_pulse; tick(3);
        check(ext_spool_event === 1'b1, "level set by CAUSE & EN");
        tick(10);
        check(ext_spool_event === 1'b1, "level persists");
        apb_wr(6'h08, 32'h1); tick(2);
        check(ext_spool_event === 1'b0, "level drops when the cause is cleared");
        // enabling with a pending cause raises the level
        commit_pulse; apb_wr(6'h0C, 32'h0); tick(2);
        check(ext_spool_event === 1'b0, "EN=0 hides a pending cause");
        apb_wr(6'h0C, 32'h1); tick(2);
        check(ext_spool_event === 1'b1, "EN set with a pending cause raises the level");
        apb_wr(6'h08, 32'h3); apb_wr(6'h0C, 32'h0);

        // ====================================================== D. vid_err_in synchroniser
        check(ext_vid_shell === 1'b0, "ext_vid_shell low");
        @(posedge clk); #1; vid_err_in = 1'b1;
        #2; check(ext_vid_shell === 1'b0, "ext_vid_shell: not before the first edge");
        @(posedge clk); #1; check(ext_vid_shell === 1'b0, "ext_vid_shell: low after one edge");
        @(posedge clk); #1; check(ext_vid_shell === 1'b1, "ext_vid_shell: high after two edges");
        tick(5); check(ext_vid_shell === 1'b1, "ext_vid_shell level kept");
        @(posedge clk); #1; vid_err_in = 1'b0;
        @(posedge clk); #1; check(ext_vid_shell === 1'b1, "ext_vid_shell: still high after one edge");
        @(posedge clk); #1; check(ext_vid_shell === 1'b0, "ext_vid_shell: low after two edges");
        // the synchroniser is independent of the register reset (a level, no event, no sticky bit)
        apb_rd(6'h08); check_eq(rd, 32'h0, "vid_err sets no CAUSE bit");

        // ====================================================== E. reset in the middle of operation
        apb_wr(6'h04, 32'h3C); apb_wr(6'h0C, 32'h3); commit_pulse; tick(2);
        traf_fault = 1'b1; tick(3);
        @(posedge clk); #1; rst_n = 1'b0;
        tick(3); rst_n = 1'b1;
        tick(3);
        apb_rd(6'h04); check_eq(rd, 32'h0, "reset: FORCE cleared");
        apb_rd(6'h08); check_eq(rd, 32'h0, "reset: CAUSE cleared, held fault level gives no event");
        apb_rd(6'h0C); check_eq(rd, 32'h0, "reset: EN cleared");
        check(ext_spool_event === 1'b0 && plic_irq_o == 8'd0, "reset: outputs idle");
        traf_fault = 1'b0;

        tick(3);
        $display("TB_P10_REGS_IRQX: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        if (errors != 0) $fatal(1, "tb_eits_p10_regs_irqx failed");
        $finish;
    end

    initial begin
        #20_000_000;
        $display("TB_P10_REGS_IRQX: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $fatal(1, "timeout");
    end
endmodule
