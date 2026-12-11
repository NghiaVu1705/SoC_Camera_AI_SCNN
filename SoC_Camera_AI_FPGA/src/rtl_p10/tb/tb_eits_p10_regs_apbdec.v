// Author TB of eits_p10_apb_dec (WP-REGS, contract S5.1 / S5.2).
//
// Stub slaves return a marker that identifies the block and the low address bits, so the TB can tell which slave
// answered.  Checks: every 64-byte granule of the 12-bit space (and several word offsets in each) selects exactly the
// slave of the contract table (or none: DMA table 0x200..0x23F absent, 0x380..0xFFF reserved), PSEL gating with
// psel = 0, PSEL valid in SETUP and ACCESS, the registered select (the read data follows the address of the SETUP
// cycle even if paddr moves in the ACCESS cycle), PREADY / PSLVERR multiplexing per slave, unmapped read = 0 with
// PREADY = 1 / PSLVERR = 0, back-to-back transfers of mixed targets, reset of the select register.
// Prints  TB_P10_REGS_APBDEC: PASS checks=N errors=0  (or FAIL), exit status 0 / 1.
`timescale 1ns/1ps
module tb_eits_p10_regs_apbdec;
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

    // ------------------------------------------------------------ DUT
    reg         psel = 1'b0, penable = 1'b0;
    reg  [11:0] paddr = 12'd0;
    wire [31:0] prdata;
    wire        pready, pslverr;
    wire        csr_psel, pre_psel, camr_psel, outr_psel, traf_psel, ddrx_psel, irqx_psel;
    reg  [6:0]  rdy = 7'h7F;              // per-slave PREADY  {irqx,ddrx,traf,outr,camr,pre,csr}
    reg  [6:0]  err = 7'h00;              // per-slave PSLVERR
    // stub data: 0xB<id>000000 | paddr[11:0] (id 0..6 in bits [27:24]) so a wrong slave is visible
    wire [31:0] d_csr  = {4'hB, 4'd0, 4'h0, 8'h00, paddr[11:0] + 12'd0};
    wire [31:0] d_pre  = {4'hB, 4'd1, 4'h0, 8'h00, paddr[11:0] + 12'd0};
    wire [31:0] d_camr = {4'hB, 4'd2, 4'h0, 8'h00, paddr[11:0] + 12'd0};
    wire [31:0] d_outr = {4'hB, 4'd3, 4'h0, 8'h00, paddr[11:0] + 12'd0};
    wire [31:0] d_traf = {4'hB, 4'd4, 4'h0, 8'h00, paddr[11:0] + 12'd0};
    wire [31:0] d_ddrx = {4'hB, 4'd5, 4'h0, 8'h00, paddr[11:0] + 12'd0};
    wire [31:0] d_irqx = {4'hB, 4'd6, 4'h0, 8'h00, paddr[11:0] + 12'd0};

    eits_p10_apb_dec u_dut (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .paddr(paddr),
        .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .csr_psel(csr_psel), .pre_psel(pre_psel), .camr_psel(camr_psel), .outr_psel(outr_psel),
        .traf_psel(traf_psel), .ddrx_psel(ddrx_psel), .irqx_psel(irqx_psel),
        .csr_prdata(d_csr),   .csr_pready(rdy[0]),  .csr_pslverr(err[0]),
        .pre_prdata(d_pre),   .pre_pready(rdy[1]),  .pre_pslverr(err[1]),
        .camr_prdata(d_camr), .camr_pready(rdy[2]), .camr_pslverr(err[2]),
        .outr_prdata(d_outr), .outr_pready(rdy[3]), .outr_pslverr(err[3]),
        .traf_prdata(d_traf), .traf_pready(rdy[4]), .traf_pslverr(err[4]),
        .ddrx_prdata(d_ddrx), .ddrx_pready(rdy[5]), .ddrx_pslverr(err[5]),
        .irqx_prdata(d_irqx), .irqx_pready(rdy[6]), .irqx_pslverr(err[6]));

    wire [6:0] sels = {irqx_psel, ddrx_psel, traf_psel, outr_psel, camr_psel, pre_psel, csr_psel};

    // expected slave (0..6) of an address, -1 = none, from the contract table S5.1 (independent of the RTL)
    function integer exp_slave(input [11:0] a);
        begin
            if (a <= 12'h0FF)                       exp_slave = 0;     // ENGINE CSR
            else if (a <= 12'h1FF)                  exp_slave = 1;     // PRE_*
            else if (a <= 12'h23F)                  exp_slave = -1;    // DMA table: absent
            else if (a <= 12'h27F)                  exp_slave = 2;     // CAMR
            else if (a <= 12'h2BF)                  exp_slave = 3;     // OUTR
            else if (a <= 12'h2FF)                  exp_slave = 4;     // TRAF
            else if (a <= 12'h33F)                  exp_slave = 5;     // DDRX
            else if (a <= 12'h37F)                  exp_slave = 6;     // IRQX
            else                                    exp_slave = -1;    // reserved 0x380..0xFFF
        end
    endfunction

    function [31:0] exp_marker(input integer s, input [11:0] a);
        begin
            exp_marker = (s < 0) ? 32'd0 : {4'hB, s[3:0], 4'h0, 8'h00, a};
        end
    endfunction

    // one-hot value of the expected select
    function [6:0] exp_sel(input [11:0] a);
        integer s;
        begin
            s = exp_slave(a);
            exp_sel = (s < 0) ? 7'd0 : (7'd1 << s);
        end
    endfunction

    // ------------------------------------------------------------ APB master (SETUP, ACCESS like eits_apb_cdc)
    reg [31:0] rd_data;
    reg [6:0]  sel_setup, sel_access;
    reg        rdy_seen, err_seen;
    // read: SETUP cycle (psel=1, penable=0), ACCESS cycle (penable=1), sample before the next edge
    task apb_read(input [11:0] a);
        begin
            @(posedge clk); #1; psel = 1'b1; penable = 1'b0; paddr = a;
            #5; sel_setup = sels;
            @(posedge clk); #1; penable = 1'b1;
            #5; sel_access = sels;
            @(negedge clk);
            rd_data = prdata; rdy_seen = pready; err_seen = pslverr;
            @(posedge clk); #1; psel = 1'b0; penable = 1'b0;
        end
    endtask
    // read where the address moves in the ACCESS cycle (the select must follow the SETUP address)
    task apb_read_moved(input [11:0] a_setup, input [11:0] a_access);
        begin
            @(posedge clk); #1; psel = 1'b1; penable = 1'b0; paddr = a_setup;
            @(posedge clk); #1; penable = 1'b1; paddr = a_access;
            @(negedge clk);
            rd_data = prdata; rdy_seen = pready; err_seen = pslverr;
            @(posedge clk); #1; psel = 1'b0; penable = 1'b0;
        end
    endtask

    integer i, g, o, s_exp;
    reg [11:0] a;
    reg [31:0] lfsr = 32'h1ACE_B00C;
    function [31:0] nxt(input [31:0] v);
        begin nxt = {v[30:0], v[31] ^ v[21] ^ v[1] ^ v[0]}; end
    endfunction

    initial begin
        // reset: the registered select is cleared, PSEL outputs are low, unmapped returns
        repeat (3) @(posedge clk);
        #1;
        check(sels == 7'd0, "no PSEL during reset with psel=0");
        check(prdata == 32'd0, "prdata 0 after reset (no select)");
        check(pready === 1'b1 && pslverr === 1'b0, "pready 1 pslverr 0 after reset");
        rst_n = 1'b1;
        repeat (2) @(posedge clk);

        // --- every granule, several word offsets
        for (g = 0; g < 64; g = g + 1) begin
            for (o = 0; o < 6; o = o + 1) begin
                case (o)
                    0: a = {g[5:0], 6'h00};
                    1: a = {g[5:0], 6'h04};
                    2: a = {g[5:0], 6'h1C};
                    3: a = {g[5:0], 6'h3C};
                    4: a = {g[5:0], 6'h24};
                    default: a = {g[5:0], 6'h08};
                endcase
                apb_read(a);
                check(sel_setup == exp_sel(a),  "PSEL in SETUP matches the table");
                check(sel_access == exp_sel(a), "PSEL in ACCESS matches the table");
                check(rd_data == exp_marker(exp_slave(a), a), "read data from the right slave or 0");
                check(rdy_seen === 1'b1 && err_seen === 1'b0, "ready 1 error 0 with default slaves");
            end
        end

        // --- every 4 KiB offset in the reserved range answers 0 and selects nothing (sampled every 0x24)
        for (i = 12'h380; i < 4096; i = i + 12'h24) begin
            apb_read(i[11:0] & 12'hFFC);
            check(sel_access == 7'd0, "reserved range: no PSEL");
            check(rd_data == 32'd0, "reserved range reads 0");
        end

        // --- DMA table 0x200..0x23F: absent
        for (i = 12'h200; i < 12'h240; i = i + 4) begin
            apb_read(i[11:0]);
            check(sel_access == 7'd0 && rd_data == 32'd0, "DMA table absent: no PSEL, reads 0");
        end

        // --- boundaries of every block (first and last word, one before, one after)
        apb_read(12'h0FC); check(sel_access == 7'b0000001 && rd_data[27:24] == 4'd0, "0x0FC is csr");
        apb_read(12'h100); check(sel_access == 7'b0000010 && rd_data[27:24] == 4'd1, "0x100 is pre");
        apb_read(12'h1FC); check(sel_access == 7'b0000010 && rd_data[27:24] == 4'd1, "0x1FC is pre");
        apb_read(12'h200); check(sel_access == 7'b0000000, "0x200 nothing");
        apb_read(12'h23C); check(sel_access == 7'b0000000, "0x23C nothing");
        apb_read(12'h240); check(sel_access == 7'b0000100 && rd_data[27:24] == 4'd2, "0x240 is camr");
        apb_read(12'h27C); check(sel_access == 7'b0000100 && rd_data[27:24] == 4'd2, "0x27C is camr");
        apb_read(12'h280); check(sel_access == 7'b0001000 && rd_data[27:24] == 4'd3, "0x280 is outr");
        apb_read(12'h2BC); check(sel_access == 7'b0001000 && rd_data[27:24] == 4'd3, "0x2BC is outr");
        apb_read(12'h2C0); check(sel_access == 7'b0010000 && rd_data[27:24] == 4'd4, "0x2C0 is traf");
        apb_read(12'h2FC); check(sel_access == 7'b0010000 && rd_data[27:24] == 4'd4, "0x2FC is traf");
        apb_read(12'h300); check(sel_access == 7'b0100000 && rd_data[27:24] == 4'd5, "0x300 is ddrx");
        apb_read(12'h33C); check(sel_access == 7'b0100000 && rd_data[27:24] == 4'd5, "0x33C is ddrx");
        apb_read(12'h340); check(sel_access == 7'b1000000 && rd_data[27:24] == 4'd6, "0x340 is irqx");
        apb_read(12'h37C); check(sel_access == 7'b1000000 && rd_data[27:24] == 4'd6, "0x37C is irqx");
        apb_read(12'h380); check(sel_access == 7'b0000000 && rd_data == 32'd0, "0x380 reserved");
        apb_read(12'hFFC); check(sel_access == 7'b0000000 && rd_data == 32'd0, "0xFFC reserved");

        // --- psel = 0: no slave select whatever the address says (every slave, penable low and high)
        for (i = 0; i < 7; i = i + 1) begin
            case (i)
                0: a = 12'h010;  1: a = 12'h110;  2: a = 12'h244;  3: a = 12'h284;
                4: a = 12'h2C4;  5: a = 12'h304;  default: a = 12'h344;
            endcase
            paddr = a; psel = 1'b0; penable = 1'b0; #3;
            check(sels == 7'd0, "psel=0 gates every PSEL (penable low)");
            penable = 1'b1; #3;
            check(sels == 7'd0, "psel=0 gates every PSEL (penable high)");
            penable = 1'b0; psel = 1'b1; #3;
            check(sels == exp_sel(a), "psel=1 selects exactly the slave of the address");
            psel = 1'b0; #3;
        end

        // --- registered select: the return follows the SETUP address even when paddr moves
        apb_read_moved(12'h244, 12'h2C4);
        check(rd_data[27:24] == 4'd2, "registered select: camr read although paddr moved to traf");
        apb_read_moved(12'h2C8, 12'h340);
        check(rd_data[27:24] == 4'd4, "registered select: traf read although paddr moved to irqx");
        apb_read_moved(12'h250, 12'h200);
        check(rd_data[27:24] == 4'd2, "registered select: camr read although paddr moved to the DMA table");
        apb_read_moved(12'h200, 12'h250);
        check(rd_data == 32'd0, "registered select: DMA table SETUP gives 0 although paddr moved to camr");
        apb_read_moved(12'hE00, 12'h000);
        check(rd_data == 32'd0, "registered select: reserved SETUP gives 0 although paddr moved to csr");

        // --- PREADY / PSLVERR multiplexing: only the selected slave counts
        for (i = 0; i < 7; i = i + 1) begin
            case (i)
                0: a = 12'h010;  1: a = 12'h110;  2: a = 12'h250;  3: a = 12'h290;
                4: a = 12'h2D4;  5: a = 12'h300;  default: a = 12'h344;
            endcase
            // this slave not ready, the others ready
            rdy = ~(7'd1 << i);
            apb_read(a);
            check(rdy_seen === 1'b0, "selected slave not ready stretches the access");
            // a different, non-selected slave not ready: no effect
            rdy = (7'd1 << i);                 // only the selected slave ready, all others not ready
            apb_read(a);
            check(rdy_seen === 1'b1, "other slaves not ready do not stretch");
            rdy = 7'h7F;
            // error of the selected slave only
            err = (7'd1 << i);
            apb_read(a);
            check(err_seen === 1'b1, "selected slave error is reported");
            err = ~(7'd1 << i);
            apb_read(a);
            check(err_seen === 1'b0, "errors of other slaves are not reported");
            err = 7'h00;
        end
        // unmapped addresses: always ready, never an error, even with every slave stalling / failing
        rdy = 7'h00; err = 7'h7F;
        apb_read(12'h200); check(rdy_seen === 1'b1 && err_seen === 1'b0 && rd_data == 32'd0, "DMA table: ready, no error");
        apb_read(12'h380); check(rdy_seen === 1'b1 && err_seen === 1'b0 && rd_data == 32'd0, "reserved: ready, no error");
        apb_read(12'h800); check(rdy_seen === 1'b1 && err_seen === 1'b0 && rd_data == 32'd0, "0x800: ready, no error");
        rdy = 7'h7F; err = 7'h00;

        // --- write transfers (SETUP + ACCESS with penable): PSEL of the target only, in both cycles
        for (i = 0; i < 48; i = i + 1) begin
            lfsr = nxt(nxt(nxt(lfsr)));
            a = lfsr[11:0] & 12'hFFC;
            @(posedge clk); #1; psel = 1'b1; penable = 1'b0; paddr = a;
            #5; sel_setup = sels;
            @(posedge clk); #1; penable = 1'b1;
            #5; sel_access = sels;
            @(posedge clk); #1; psel = 1'b0; penable = 1'b0;
            check(sel_setup == exp_sel(a) && sel_access == exp_sel(a), "random write transfer selects the table slave");
        end

        // --- back-to-back transfers of mixed targets: no stale select
        for (i = 0; i < 64; i = i + 1) begin
            lfsr = nxt(nxt(nxt(lfsr)));
            a = lfsr[11:0] & 12'hFFC;
            apb_read(a);
            check(rd_data == exp_marker(exp_slave(a), a), "random read returns the table slave marker");
        end

        // --- reset clears the registered select (a stale ACCESS cycle after reset reads 0)
        @(posedge clk); #1; psel = 1'b1; penable = 1'b0; paddr = 12'h250;
        @(posedge clk); #1; penable = 1'b1;
        #1; rst_n = 1'b0;
        @(posedge clk); #1;
        check(prdata == 32'd0, "reset clears the registered select");
        psel = 1'b0; penable = 1'b0; rst_n = 1'b1;
        repeat (2) @(posedge clk);

        $display("TB_P10_REGS_APBDEC: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        if (errors != 0) $fatal(1, "tb_eits_p10_regs_apbdec failed");
        $finish;
    end

    initial begin
        #5_000_000;
        $display("TB_P10_REGS_APBDEC: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $fatal(1, "timeout");
    end
endmodule
