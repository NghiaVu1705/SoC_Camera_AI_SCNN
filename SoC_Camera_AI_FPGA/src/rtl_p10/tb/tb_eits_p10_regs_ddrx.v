// Author TB of eits_p10_regs_ddrx (WP-REGS, contract S5.3 DDRX table, D-34, D-22, S5.5).
//
// Covered: reset values / DDRX_CTRL outputs, STATUS bit positions against a model written from the contract table (every
// input individually, then random vectors), every STICKY event with its edge semantics (level that stays high sets the bit
// once and cannot re-set it after a W1C; falling edge of x_link_ok; rising edge of the OR of hub_err[3:0]; guard counter
// change including the 8-bit wrap; pre_busy & eng_busy overlap), W1C per bit, an event in the same cycle as the clearing
// write wins, edge references taken at reset, ERR_CNT (counts every cycle of x_errinc, saturation), CTRL (RC_EN, RD_AHEAD,
// reserved bit 1 reads 0, outputs), the interrupt outputs ext_dma_done / ext_dma_error (pre pulses and one 1-cycle pulse per
// sticky event), read-only registers ignore writes, unmapped offsets read 0, reset in the middle of operation.
// Prints  TB_P10_REGS_DDRX: PASS checks=N errors=0  (or FAIL), exit status 0 / 1.
`timescale 1ns/1ps
module tb_eits_p10_regs_ddrx;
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

    // ------------------------------------------------------------ DUT
    reg         psel = 1'b0, penable = 1'b0, pwrite = 1'b0;
    reg  [5:0]  paddr = 6'd0;
    reg  [31:0] pwdata = 32'd0;
    wire [31:0] prdata;
    wire        pready, pslverr;
    reg         x_link_ok = 1'b0, x_flush_rd = 1'b0, x_flush_wr = 1'b0, x_oob = 1'b0, x_drain = 1'b0, x_errinc = 1'b0;
    reg  [6:0]  x_rd_out = 7'd0, x_wr_out = 7'd0;
    reg  [4:0]  hub_busy = 5'd0, hub_err = 5'd0;
    reg         cal_ok = 1'b0;
    reg  [7:0]  win_err_cnt = 8'd0;
    reg         pre_busy = 1'b0, eng_busy = 1'b0, pre_done_pulse = 1'b0, pre_error_pulse = 1'b0;
    wire        rc_en, rd_ahead, ext_dma_done, ext_dma_error;

    eits_p10_regs_ddrx u_dut (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .x_link_ok(x_link_ok), .x_rd_out(x_rd_out), .x_wr_out(x_wr_out), .x_flush_rd(x_flush_rd),
        .x_flush_wr(x_flush_wr), .x_oob(x_oob), .x_drain(x_drain), .x_errinc(x_errinc),
        .hub_busy(hub_busy), .hub_err(hub_err), .cal_ok(cal_ok), .win_err_cnt(win_err_cnt),
        .pre_busy(pre_busy), .eng_busy(eng_busy), .pre_done_pulse(pre_done_pulse), .pre_error_pulse(pre_error_pulse),
        .rc_en(rc_en), .rd_ahead(rd_ahead), .ext_dma_done(ext_dma_done), .ext_dma_error(ext_dma_error));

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

    // STATUS model, written from the contract table
    function [31:0] exp_status(input link, input [6:0] rdo, input [6:0] wro, input fr, input fw, input dr,
                               input [4:0] hb, input cal, input [4:0] he);
        reg [31:0] v;
        begin
            v = 32'd0;
            v[0]  = link;
            v[1]  = fr | fw | dr;
            v[2]  = (rdo != 7'd0);
            v[3]  = (wro != 7'd0);
            v[4]  = (hb != 5'd0);
            v[5]  = cal;
            v[11:8] = he[3:0];
            v[12] = he[4];
            v[22:16] = rdo;
            v[30:24] = wro;
            exp_status = v;
        end
    endfunction

    // interrupt output monitors
    integer n_err_pulse = 0, n_err_cycles = 0, n_done_cycles = 0;
    reg err_d = 1'b0;
    always @(posedge clk) begin
        err_d <= ext_dma_error;
        if (ext_dma_error && !err_d) n_err_pulse <= n_err_pulse + 1;
        if (ext_dma_error) n_err_cycles <= n_err_cycles + 1;
        if (ext_dma_done) n_done_cycles <= n_done_cycles + 1;
    end

    // sticky bit positions
    localparam [31:0] K_LINK = 32'h1, K_FRD = 32'h2, K_FWR = 32'h4, K_OOB = 32'h8, K_ARB = 32'h10, K_VFB = 32'h20,
                      K_WIN = 32'h40, K_DRAIN = 32'h80, K_OVL = 32'h100;

    integer i, j, p0, c0, s;
    reg [31:0] lfsr = 32'hC0DE_1234;
    function [31:0] nxt(input [31:0] v);
        begin nxt = {v[30:0], v[31] ^ v[21] ^ v[1] ^ v[0]}; end
    endfunction
    reg [31:0] v;

    initial begin
        // levels held high while the reset is released must not create events
        x_oob = 1'b1; hub_err = 5'b00010; x_drain = 1'b1; win_err_cnt = 8'd7; pre_busy = 1'b1; eng_busy = 1'b1;
        repeat (4) @(posedge clk); #1;
        rst_n = 1'b1;
        tick(4);

        // ====================================================== A. reset values with levels held at reset
        apb_rd(6'h04); check_eq(rd, 32'h0, "STICKY: no event for levels held at reset");
        check(n_err_pulse == 0, "no ext_dma_error for levels held at reset");
        apb_rd(6'h08); check_eq(rd, 32'h4, "CTRL reset 0x4");
        apb_rd(6'h0C); check_eq(rd, 32'h0, "ERR_CNT reset");
        check(rc_en === 1'b1 && rd_ahead === 1'b0, "rc_en 1, rd_ahead 0 after reset");
        check(pready === 1'b1 && pslverr === 1'b0, "pready 1 pslverr 0");
        apb_rd(6'h00);
        check_eq(rd, exp_status(1'b0, 7'd0, 7'd0, 1'b0, 1'b0, 1'b1, 5'd0, 1'b0, 5'b00010), "STATUS with held levels");
        for (i = 16; i < 64; i = i + 4) begin
            apb_rd(i[5:0]); check_eq(rd, 32'd0, "unmapped offset reads 0");
        end
        // release the held levels: falling edges are not events
        x_oob = 1'b0; hub_err = 5'd0; x_drain = 1'b0; pre_busy = 1'b0; eng_busy = 1'b0; tick(4);
        apb_rd(6'h04); check_eq(rd, 32'h0, "falling edges of the held levels set nothing");

        // ====================================================== B. STATUS positions, every input
        apb_rd(6'h00); check_eq(rd, 32'h0, "STATUS all inputs idle");
        x_link_ok = 1'b1; tick(2); apb_rd(6'h00); check_eq(rd, 32'h1, "LINK_OK bit 0");
        x_link_ok = 1'b0; tick(2);                                     // falling: LINK_DOWN event, cleared below
        apb_wr(6'h04, 32'h1FF); tick(1);
        x_flush_rd = 1'b1; tick(2); apb_rd(6'h00); check_eq(rd, 32'h2, "FLUSH_RD gives bit 1"); x_flush_rd = 1'b0;
        x_flush_wr = 1'b1; tick(2); apb_rd(6'h00); check_eq(rd, 32'h2, "FLUSH_WR gives bit 1"); x_flush_wr = 1'b0;
        x_drain    = 1'b1; tick(2); apb_rd(6'h00); check_eq(rd, 32'h2, "DRAIN gives bit 1");     x_drain = 1'b0;
        for (i = 0; i < 7; i = i + 1) begin
            x_rd_out = 7'd1 << i; tick(2);
            apb_rd(6'h00);
            check_eq(rd, exp_status(1'b0, 7'd1 << i, 7'd0, 1'b0, 1'b0, 1'b0, 5'd0, 1'b0, 5'd0), "RD_OUT field and RD_PEND");
            x_rd_out = 7'd0;
            x_wr_out = 7'd1 << i; tick(2);
            apb_rd(6'h00);
            check_eq(rd, exp_status(1'b0, 7'd0, 7'd1 << i, 1'b0, 1'b0, 1'b0, 5'd0, 1'b0, 5'd0), "WR_OUT field and WR_PEND");
            x_wr_out = 7'd0;
        end
        for (i = 0; i < 5; i = i + 1) begin
            hub_busy = 5'd1 << i; tick(2); apb_rd(6'h00);
            check_eq(rd, 32'h10, "HUB_BUSY bit 4 for any client");
            hub_busy = 5'd0;
        end
        cal_ok = 1'b1; tick(2); apb_rd(6'h00); check_eq(rd, 32'h20, "CAL_OK bit 5"); cal_ok = 1'b0;
        for (i = 0; i < 5; i = i + 1) begin
            hub_err = 5'd1 << i; tick(2); apb_rd(6'h00);
            check_eq(rd, exp_status(1'b0, 7'd0, 7'd0, 1'b0, 1'b0, 1'b0, 5'd0, 1'b0, 5'd1 << i), "hub_err level in STATUS");
            hub_err = 5'd0; tick(2);
            apb_wr(6'h04, 32'h1FF);
        end
        // random vectors against the model
        for (j = 0; j < 80; j = j + 1) begin
            lfsr = nxt(nxt(nxt(lfsr)));
            x_link_ok = lfsr[0]; x_flush_rd = lfsr[1]; x_flush_wr = lfsr[2]; x_drain = lfsr[3];
            hub_busy = lfsr[8:4]; cal_ok = lfsr[9]; hub_err = lfsr[14:10];
            lfsr = nxt(nxt(nxt(lfsr)));
            x_rd_out = lfsr[6:0]; x_wr_out = lfsr[13:7];
            tick(2);
            apb_rd(6'h00);
            check_eq(rd, exp_status(x_link_ok, x_rd_out, x_wr_out, x_flush_rd, x_flush_wr, x_drain, hub_busy, cal_ok,
                                    hub_err), "random STATUS vector");
        end
        x_link_ok = 1'b0; x_flush_rd = 1'b0; x_flush_wr = 1'b0; x_drain = 1'b0; hub_busy = 5'd0; cal_ok = 1'b0;
        hub_err = 5'd0; x_rd_out = 7'd0; x_wr_out = 7'd0; tick(3);
        apb_wr(6'h04, 32'h1FF); apb_rd(6'h04); check_eq(rd, 32'h0, "STICKY cleared before the event tests");

        // ====================================================== C. sticky events
        // LINK_DOWN: falling edge of x_link_ok only
        x_link_ok = 1'b1; tick(3); apb_rd(6'h04); check_eq(rd, 32'h0, "link up sets nothing");
        x_link_ok = 1'b0; tick(3); apb_rd(6'h04); check_eq(rd, K_LINK, "link down sets LINK_DOWN");
        apb_wr(6'h04, K_LINK); apb_rd(6'h04); check_eq(rd, 32'h0, "W1C LINK_DOWN");
        tick(3); apb_rd(6'h04); check_eq(rd, 32'h0, "link low level does not re-set LINK_DOWN");
        // FLUSH_RD / FLUSH_WR / OOB / DRAIN: rising edges of levels
        for (s = 0; s < 4; s = s + 1) begin
            case (s)
                0: begin x_flush_rd = 1'b1; end
                1: begin x_flush_wr = 1'b1; end
                2: begin x_oob = 1'b1; end
                default: begin x_drain = 1'b1; end
            endcase
            tick(3);
            apb_rd(6'h04);
            case (s)
                0: check_eq(rd, K_FRD,   "FLUSH_RD rising edge sets bit 1");
                1: check_eq(rd, K_FWR,   "FLUSH_WR rising edge sets bit 2");
                2: check_eq(rd, K_OOB,   "OOB rising edge sets bit 3");
                default: check_eq(rd, K_DRAIN, "DRAIN rising edge sets bit 7");
            endcase
            apb_wr(6'h04, 32'h1FF); tick(3);
            apb_rd(6'h04); check_eq(rd, 32'h0, "a level that stays high cannot re-set the cleared bit");
            case (s)
                0: x_flush_rd = 1'b0;  1: x_flush_wr = 1'b0;  2: x_oob = 1'b0;  default: x_drain = 1'b0;
            endcase
            tick(3);
            apb_rd(6'h04); check_eq(rd, 32'h0, "falling edge sets nothing");
            case (s)
                0: x_flush_rd = 1'b1;  1: x_flush_wr = 1'b1;  2: x_oob = 1'b1;  default: x_drain = 1'b1;
            endcase
            tick(3);
            apb_rd(6'h04); check(rd != 32'h0, "second rising edge sets the bit again");
            apb_wr(6'h04, 32'h1FF);
            case (s)
                0: x_flush_rd = 1'b0;  1: x_flush_wr = 1'b0;  2: x_oob = 1'b0;  default: x_drain = 1'b0;
            endcase
            tick(3);
        end
        // ARB_ERR: rising edge of |hub_err[3:0]; VFB_BADCMD: rising edge of hub_err[4]
        for (i = 0; i < 4; i = i + 1) begin
            hub_err = 5'd1 << i; tick(3);
            apb_rd(6'h04); check_eq(rd, K_ARB, "hub_err[3:0] rising edge sets ARB_ERR");
            apb_wr(6'h04, 32'h1FF); tick(2);
            apb_rd(6'h04); check_eq(rd, 32'h0, "persisting arbiter error cannot re-set ARB_ERR");
            hub_err = 5'd0; tick(3);
        end
        hub_err = 5'b00001; tick(3); apb_wr(6'h04, 32'h1FF);
        hub_err = 5'b00011; tick(3);
        apb_rd(6'h04); check_eq(rd, 32'h0, "a second arbiter error bit while the OR stays high: first occurrence only");
        hub_err = 5'd0; tick(3);
        hub_err = 5'b10000; tick(3);
        apb_rd(6'h04); check_eq(rd, K_VFB, "hub_err[4] rising edge sets VFB_BADCMD");
        apb_wr(6'h04, 32'h1FF); tick(2);
        apb_rd(6'h04); check_eq(rd, 32'h0, "persisting VFB_BADCMD level cannot re-set");
        hub_err = 5'b10001; tick(3);
        apb_rd(6'h04); check_eq(rd, K_ARB, "ARB_ERR rises while hub_err[4] stays high");
        apb_wr(6'h04, 32'h1FF); hub_err = 5'd0; tick(3);
        // WINDOW_ERR: any change of the guard counter, including the 8-bit wrap
        win_err_cnt = 8'd8; tick(3); apb_rd(6'h04); check_eq(rd, K_WIN, "win_err_cnt change sets WINDOW_ERR");
        apb_wr(6'h04, 32'h1FF); tick(3);
        apb_rd(6'h04); check_eq(rd, 32'h0, "constant win_err_cnt cannot re-set WINDOW_ERR");
        win_err_cnt = 8'd255; tick(3); apb_wr(6'h04, 32'h1FF);
        win_err_cnt = 8'd0; tick(3); apb_rd(6'h04); check_eq(rd, K_WIN, "win_err_cnt wrap 255 -> 0 sets WINDOW_ERR");
        apb_wr(6'h04, 32'h1FF);
        // OVERLAP: rising edge of pre_busy & eng_busy
        pre_busy = 1'b1; tick(3); apb_rd(6'h04); check_eq(rd, 32'h0, "pre_busy alone: no OVERLAP");
        pre_busy = 1'b0; eng_busy = 1'b1; tick(3); apb_rd(6'h04); check_eq(rd, 32'h0, "eng_busy alone: no OVERLAP");
        pre_busy = 1'b1; tick(3); apb_rd(6'h04); check_eq(rd, K_OVL, "pre_busy while the engine is busy sets OVERLAP");
        apb_wr(6'h04, 32'h1FF); tick(3); apb_rd(6'h04); check_eq(rd, 32'h0, "overlap level cannot re-set OVERLAP");
        pre_busy = 1'b0; tick(3);
        eng_busy = 1'b0; tick(3);
        eng_busy = 1'b1; tick(3); apb_rd(6'h04); check_eq(rd, 32'h0, "engine busy alone again: none");
        pre_busy = 1'b1; tick(3); apb_rd(6'h04); check_eq(rd, K_OVL, "engine busy first, then preprocess: OVERLAP");
        apb_wr(6'h04, 32'h1FF); pre_busy = 1'b0; eng_busy = 1'b0; tick(3);

        // all nine bits and W1C bit by bit
        x_link_ok = 1'b1; tick(3); x_link_ok = 1'b0;
        x_flush_rd = 1'b1; x_flush_wr = 1'b1; x_oob = 1'b1; x_drain = 1'b1; hub_err = 5'b10001; win_err_cnt = 8'd77;
        pre_busy = 1'b1; eng_busy = 1'b1;
        tick(4);
        apb_rd(6'h04); check_eq(rd, 32'h1FF, "all nine sticky bits set");
        for (i = 0; i < 9; i = i + 1) begin
            apb_wr(6'h04, 32'd1 << i);
            apb_rd(6'h04);
            check_eq(rd, 32'h1FF & ~((32'd2 << i) - 32'd1), "W1C clears bits in ascending order, one at a time");
        end
        apb_wr(6'h04, 32'hFFFF_FE00); apb_rd(6'h04); check_eq(rd, 32'h0, "bits above 8 do nothing");
        x_flush_rd = 1'b0; x_flush_wr = 1'b0; x_oob = 1'b0; x_drain = 1'b0; hub_err = 5'd0; pre_busy = 1'b0; eng_busy = 1'b0;
        tick(4); apb_wr(6'h04, 32'h1FF);

        // an event in the cycle of the clearing write wins: LINK_DOWN
        x_link_ok = 1'b1; tick(3);
        @(posedge clk); #1; psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = 6'h04; pwdata = 32'h1FF;
        @(posedge clk); #1; penable = 1'b1; x_link_ok = 1'b0;          // the falling edge is seen at the ACCESS edge
        @(posedge clk); #1; psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
        tick(2);
        apb_rd(6'h04);
        // x_link_ok fell during ACCESS: link_q (high) & ~link_ok is true at the edge that executes the write -> event wins
        check_eq(rd, K_LINK, "LINK_DOWN event in the cycle of the clearing write wins");
        apb_wr(6'h04, 32'h1FF);
        // an event one cycle after the write is of course kept
        x_flush_rd = 1'b1; tick(3); apb_wr(6'h04, 32'h1FF); x_flush_rd = 1'b0; tick(2);

        // ====================================================== D. ERR_CNT
        apb_rd(6'h0C); check_eq(rd, 32'd0, "ERR_CNT 0 before counting");
        @(posedge clk); #1; x_errinc = 1'b1; @(posedge clk); #1; x_errinc = 1'b0;
        tick(2); apb_rd(6'h0C); check_eq(rd, 32'd1, "ERR_CNT counts one pulse");
        @(posedge clk); #1; x_errinc = 1'b1; repeat (5) @(posedge clk); #1; x_errinc = 1'b0;
        tick(2); apb_rd(6'h0C); check_eq(rd, 32'd6, "ERR_CNT counts every cycle with x_errinc");
        apb_wr(6'h0C, 32'hFFFF_FFFF); apb_rd(6'h0C); check_eq(rd, 32'd6, "ERR_CNT is read-only");
        @(negedge clk); u_dut.errcnt_r = 32'hFFFF_FFFE;
        @(posedge clk); #1; x_errinc = 1'b1; repeat (5) @(posedge clk); #1; x_errinc = 1'b0;
        tick(2); apb_rd(6'h0C); check_eq(rd, 32'hFFFF_FFFF, "ERR_CNT saturates");
        apb_rd(6'h04); check_eq(rd, 32'h0, "x_errinc sets no sticky bit by itself");

        // ====================================================== E. CTRL
        apb_wr(6'h08, 32'h0); apb_rd(6'h08); check_eq(rd, 32'h0, "CTRL 0");
        check(rc_en === 1'b0 && rd_ahead === 1'b0, "rc_en 0 rd_ahead 0");
        apb_wr(6'h08, 32'hFFFF_FFFF); apb_rd(6'h08); check_eq(rd, 32'h5, "CTRL all-ones reads 0x5 (bit 1 reserved)");
        check(rc_en === 1'b1 && rd_ahead === 1'b1, "rc_en 1 rd_ahead 1");
        apb_wr(6'h08, 32'h2); apb_rd(6'h08); check_eq(rd, 32'h0, "CTRL reserved bit 1 reads 0");
        check(rc_en === 1'b0 && rd_ahead === 1'b0, "reserved bit 1 drives nothing");
        apb_wr(6'h08, 32'h1); apb_rd(6'h08); check_eq(rd, 32'h1, "CTRL RD_AHEAD only");
        check(rc_en === 1'b0 && rd_ahead === 1'b1, "rd_ahead only");
        apb_wr(6'h08, 32'h4); apb_rd(6'h08); check_eq(rd, 32'h4, "CTRL RC_EN only");
        check(rc_en === 1'b1 && rd_ahead === 1'b0, "rc_en only");
        apb_wr(6'h08, 32'hFFFF_FFFC); apb_rd(6'h08); check_eq(rd, 32'h4, "other bits are ignored");
        apb_wr(6'h08, 32'hFFFF_FFFA); apb_rd(6'h08); check_eq(rd, 32'h0, "bit 1 and other bits do not set RC_EN / RD_AHEAD");

        // ====================================================== F. interrupt outputs
        check(ext_dma_done === 1'b0 && ext_dma_error === 1'b0, "interrupt outputs idle");
        c0 = n_done_cycles;
        pre_done_pulse = 1'b1; #2; check(ext_dma_done === 1'b1, "ext_dma_done follows pre_done_pulse");
        tick(1); pre_done_pulse = 1'b0; #2; check(ext_dma_done === 1'b0, "ext_dma_done low again");
        tick(2);
        p0 = n_err_pulse;
        pre_error_pulse = 1'b1; #2; check(ext_dma_error === 1'b1, "ext_dma_error follows pre_error_pulse");
        tick(1); pre_error_pulse = 1'b0; tick(3);
        check(n_err_pulse == p0 + 1, "one ext_dma_error pulse for one pre_error_pulse");
        // every sticky event raises exactly one 1-cycle ext_dma_error pulse
        for (s = 0; s < 9; s = s + 1) begin
            apb_wr(6'h04, 32'h1FF);
            tick(2);
            p0 = n_err_pulse; c0 = n_err_cycles;
            case (s)
                0: begin x_link_ok = 1'b1; tick(3); p0 = n_err_pulse; c0 = n_err_cycles; x_link_ok = 1'b0; end
                1: x_flush_rd = 1'b1;
                2: x_flush_wr = 1'b1;
                3: x_oob = 1'b1;
                4: hub_err = 5'b00100;
                5: hub_err = 5'b10000;
                6: win_err_cnt = win_err_cnt + 8'd1;
                7: x_drain = 1'b1;
                default: begin pre_busy = 1'b1; eng_busy = 1'b1; end
            endcase
            tick(6);
            check(n_err_pulse == p0 + 1 && n_err_cycles == c0 + 1, "sticky event: one 1-cycle ext_dma_error pulse");
            apb_rd(6'h04); check(rd != 32'd0, "the event also set its sticky bit");
            x_flush_rd = 1'b0; x_flush_wr = 1'b0; x_oob = 1'b0; hub_err = 5'd0; x_drain = 1'b0;
            pre_busy = 1'b0; eng_busy = 1'b0;
            tick(4);
        end
        // x_errinc alone is no interrupt source
        apb_wr(6'h04, 32'h1FF); tick(2);
        p0 = n_err_pulse;
        @(posedge clk); #1; x_errinc = 1'b1; @(posedge clk); #1; x_errinc = 1'b0; tick(4);
        check(n_err_pulse == p0, "x_errinc raises no ext_dma_error");
        // cal_ok / hub_busy are not events
        cal_ok = 1'b1; hub_busy = 5'b11111; tick(4); cal_ok = 1'b0; hub_busy = 5'd0; tick(4);
        check(n_err_pulse == p0, "cal_ok / hub_busy changes raise no ext_dma_error");
        apb_rd(6'h04); check_eq(rd, 32'h0, "cal_ok / hub_busy set no sticky bit");

        // ====================================================== G. read-only registers, unmapped offsets
        x_link_ok = 1'b1; x_rd_out = 7'd9; hub_err = 5'b00000; tick(3);
        apb_wr(6'h04, 32'h1FF);
        apb_rd(6'h00); v = rd;
        apb_wr(6'h00, 32'hFFFF_FFFF); apb_rd(6'h00); check_eq(rd, v, "STATUS is read-only");
        for (i = 4; i < 16; i = i + 1) begin
            apb_rd(i * 4); v = rd;
            if (i * 4 != 6'h04 && i * 4 != 6'h08) begin
                apb_wr(i * 4, 32'hFFFF_FFFF); apb_rd(i * 4);
                check_eq(rd, v, "unmapped offset ignores writes");
            end
        end
        x_link_ok = 1'b0; x_rd_out = 7'd0; tick(3); apb_wr(6'h04, 32'h1FF);

        // ====================================================== H. reset in the middle of operation
        apb_wr(6'h08, 32'h1);
        x_flush_rd = 1'b1; x_errinc = 1'b1; tick(3); x_errinc = 1'b0;
        @(posedge clk); #1; rst_n = 1'b0;
        tick(3); rst_n = 1'b1;
        tick(3);
        apb_rd(6'h04); check_eq(rd, 32'h0, "reset: STICKY cleared, flush level held at reset gives no event");
        apb_rd(6'h08); check_eq(rd, 32'h4, "reset: CTRL back to 0x4");
        apb_rd(6'h0C); check_eq(rd, 32'h0, "reset: ERR_CNT cleared");
        check(rc_en === 1'b1 && rd_ahead === 1'b0, "reset: rc_en 1, rd_ahead 0");
        x_flush_rd = 1'b0;

        tick(3);
        $display("TB_P10_REGS_DDRX: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        if (errors != 0) $fatal(1, "tb_eits_p10_regs_ddrx failed");
        $finish;
    end

    initial begin
        #50_000_000;
        $display("TB_P10_REGS_DDRX: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $fatal(1, "timeout");
    end
endmodule
