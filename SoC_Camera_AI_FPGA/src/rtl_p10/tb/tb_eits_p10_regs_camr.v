// Author TB of eits_p10_regs_camr (WP-REGS, contract S5.3 CAMR table, S6.2 R-CW-6/7, S5.5).
//
// The camring side is a handful of TB registers (the bundle of S1.7 already in neural_clk).  Expected values come from
// the contract tables, not from the RTL.  Covered: reset values / outputs, RING_BASE RW with [4:0] = 0, CTRL (ENABLE reset 1,
// RING_RESET epoch + RESTARTED, CLR, WO pulse bits read 0), STATUS level bits and their positions, sticky bits from the
// event pulses with W1C (event wins over a simultaneous clear, a level never re-sets a cleared bit), OVF_CNT (count,
// CLR, saturation), the cumulative ACK with its pre-check (boundaries, wrap of the 24-bit total, n >= 2^24, stale
// snapshots), FRAME_BASE derivation, DONE_SEQ / event pulses of ext_cam_frame, link_ok falling edge, read-only registers
// ignore writes, unmapped offsets read 0, reset in the middle of operation.
// Prints  TB_P10_REGS_CAMR: PASS checks=N errors=0  (or FAIL), exit status 0 / 1.
`timescale 1ns/1ps
module tb_eits_p10_regs_camr;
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

    // advance n clock edges and move 1 ns past the last one, so that input changes never race with the sampling edge
    task tick(input integer n);
        begin
            repeat (n) @(posedge clk);
            #1;
        end
    endtask

    // ------------------------------------------------------------ DUT and the camring side
    reg         psel = 1'b0, penable = 1'b0, pwrite = 1'b0;
    reg  [5:0]  paddr = 6'd0;
    reg  [31:0] pwdata = 32'd0;
    wire [31:0] prdata;
    wire        pready, pslverr;
    wire [31:5] cr_ring_base;
    wire        cr_enable;
    wire [7:0]  cr_reset_epoch;
    wire [23:0] cr_ack_total;
    reg  [31:0] cr_frame_seq = 32'd0;
    reg  [22:0] cr_wr_off = 23'd0, cr_rd_off = 23'd0;
    reg  [23:0] cr_free = 24'h80_0000, cr_ack_applied = 24'd0;
    reg  [9:0]  cr_flags = 10'h020;
    reg  [31:0] cr_bad_seq = 32'd0, cr_done_seq = 32'd0;
    reg         cr_evt_ovf = 1'b0, cr_evt_short = 1'b0, cr_evt_pixloss = 1'b0, cr_evt_ackdrop = 1'b0;
    reg         cr_evt_restart = 1'b0, cr_rdma_err_evt = 1'b0, cr_rdma_busy = 1'b0;
    reg         link_ok = 1'b0;
    wire        ext_cam_frame;

    eits_p10_regs_camr u_dut (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .cr_ring_base(cr_ring_base), .cr_enable(cr_enable), .cr_reset_epoch(cr_reset_epoch),
        .cr_ack_total(cr_ack_total),
        .cr_frame_seq(cr_frame_seq), .cr_wr_off(cr_wr_off), .cr_rd_off(cr_rd_off), .cr_free(cr_free),
        .cr_ack_applied(cr_ack_applied), .cr_flags(cr_flags), .cr_bad_seq(cr_bad_seq), .cr_done_seq(cr_done_seq),
        .cr_evt_ovf(cr_evt_ovf), .cr_evt_short(cr_evt_short), .cr_evt_pixloss(cr_evt_pixloss),
        .cr_evt_ackdrop(cr_evt_ackdrop), .cr_evt_restart(cr_evt_restart), .cr_rdma_err_evt(cr_rdma_err_evt),
        .cr_rdma_busy(cr_rdma_busy), .link_ok(link_ok), .ext_cam_frame(ext_cam_frame));

    // second instance: small ring / frame geometry (FRAME_BASE derivation with a ring that is not 8 MiB)
    reg  [31:0] s_frame_seq = 32'd0;
    reg  [22:0] s_wr_off = 23'd0;
    wire [31:0] s_prdata;
    reg         s_psel = 1'b0, s_penable = 1'b0, s_pwrite = 1'b0;
    reg  [5:0]  s_paddr = 6'd0;
    reg  [31:0] s_pwdata = 32'd0;
    eits_p10_regs_camr #(.RING_BASE_RESET(32'h4000_0000), .RING_SIZE(32'h0001_0000), .FRAME_BYTES(32'd16384)) u_small (
        .clk(clk), .rst_n(rst_n),
        .psel(s_psel), .penable(s_penable), .pwrite(s_pwrite), .paddr(s_paddr), .pwdata(s_pwdata),
        .prdata(s_prdata), .pready(), .pslverr(),
        .cr_ring_base(), .cr_enable(), .cr_reset_epoch(), .cr_ack_total(),
        .cr_frame_seq(s_frame_seq), .cr_wr_off(s_wr_off), .cr_rd_off(23'd0), .cr_free(24'h01_0000),
        .cr_ack_applied(24'd0), .cr_flags(10'h020), .cr_bad_seq(32'd0), .cr_done_seq(32'd0),
        .cr_evt_ovf(1'b0), .cr_evt_short(1'b0), .cr_evt_pixloss(1'b0), .cr_evt_ackdrop(1'b0),
        .cr_evt_restart(1'b0), .cr_rdma_err_evt(1'b0), .cr_rdma_busy(1'b0), .link_ok(1'b0), .ext_cam_frame());

    // ------------------------------------------------------------ APB master (SETUP, ACCESS like eits_apb_cdc)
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
    task s_rd(input [5:0] a);
        begin
            @(posedge clk); #1; s_psel = 1'b1; s_penable = 1'b0; s_pwrite = 1'b0; s_paddr = a;
            @(posedge clk); #1; s_penable = 1'b1;
            @(negedge clk); rd = s_prdata;
            @(posedge clk); #1; s_psel = 1'b0; s_penable = 1'b0;
        end
    endtask
    // a write whose ACCESS edge coincides with an event pulse (the pulse is high at that very edge)
    task apb_wr_with_pulse(input [5:0] a, input [31:0] d, input integer which);
        begin
            @(posedge clk); #1; psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = a; pwdata = d;
            @(posedge clk); #1; penable = 1'b1;
            case (which)
                0: cr_evt_ovf = 1'b1;      1: cr_evt_short = 1'b1;     2: cr_evt_pixloss = 1'b1;
                3: cr_evt_ackdrop = 1'b1;  4: cr_rdma_err_evt = 1'b1;  default: cr_evt_restart = 1'b1;
            endcase
            @(posedge clk); #1; psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
            cr_evt_ovf = 1'b0; cr_evt_short = 1'b0; cr_evt_pixloss = 1'b0;
            cr_evt_ackdrop = 1'b0; cr_rdma_err_evt = 1'b0; cr_evt_restart = 1'b0;
        end
    endtask
    task pulse(input integer which);        // 1-cycle event pulse
        begin
            @(posedge clk); #1;
            case (which)
                0: cr_evt_ovf = 1'b1;      1: cr_evt_short = 1'b1;     2: cr_evt_pixloss = 1'b1;
                3: cr_evt_ackdrop = 1'b1;  4: cr_rdma_err_evt = 1'b1;  default: cr_evt_restart = 1'b1;
            endcase
            @(posedge clk); #1;
            cr_evt_ovf = 1'b0; cr_evt_short = 1'b0; cr_evt_pixloss = 1'b0;
            cr_evt_ackdrop = 1'b0; cr_rdma_err_evt = 1'b0; cr_evt_restart = 1'b0;
        end
    endtask
    task rd_status;
        begin apb_rd(6'h08); end
    endtask

    // count ext_cam_frame pulses (rising edges) and cycles high
    integer pulses = 0, hi_cycles = 0;
    reg ecf_d = 1'b0;
    always @(posedge clk) begin
        ecf_d <= ext_cam_frame;
        if (ext_cam_frame && !ecf_d) pulses <= pulses + 1;
        if (ext_cam_frame) hi_cycles <= hi_cycles + 1;
    end

    // status bit positions (contract)
    localparam [31:0] S_BUSY = 32'h1, S_EOF = 32'h2, S_OVF = 32'h4, S_STALL = 32'h8, S_FFULL = 32'h10,
                      S_FEMPTY = 32'h20, S_SHORT = 32'h40, S_PIXLOSS = 32'h80, S_ACKDROP = 32'h100,
                      S_RBUSY = 32'h400, S_RERR = 32'h800, S_RESTART = 32'h1000;

    integer i, p0, h0;
    reg [31:0] v;
    reg [31:0] sat_save;

    initial begin
        tick(4);
        rst_n = 1'b1;
        tick(3);

        // ====================================================== A. reset values (idle camring inputs)
        apb_rd(6'h00); check_eq(rd, 32'h2000_0000, "RING_BASE reset");
        apb_rd(6'h04); check_eq(rd, 32'h0000_0000, "ACK reads 0");
        apb_rd(6'h08); check_eq(rd, 32'h0000_0020, "STATUS reset 0x20");
        apb_rd(6'h0C); check_eq(rd, 32'h0000_0000, "FRAME_BASE reset");
        apb_rd(6'h10); check_eq(rd, 32'h0000_0000, "FRAME_SEQ reset");
        apb_rd(6'h14); check_eq(rd, 32'h0000_0000, "WR_PTR reset");
        apb_rd(6'h18); check_eq(rd, 32'h0000_0000, "RD_PTR reset");
        apb_rd(6'h1C); check_eq(rd, 32'h0080_0000, "FREE_BYTES reset");
        apb_rd(6'h20); check_eq(rd, 32'h0000_0000, "DONE_SEQ reset");
        apb_rd(6'h24); check_eq(rd, 32'h0000_0001, "CTRL reset (ENABLE=1)");
        apb_rd(6'h28); check_eq(rd, 32'h0000_0000, "OVF_CNT reset");
        apb_rd(6'h2C); check_eq(rd, 32'h0000_0000, "BAD_SEQ reset");
        for (i = 12'h30; i < 12'h40; i = i + 4) begin
            apb_rd(i[5:0]); check_eq(rd, 32'd0, "unmapped offset reads 0");
        end
        check(cr_ring_base == 27'h100_0000, "cr_ring_base = 0x2000_0000 >> 5");
        check(cr_enable === 1'b1, "cr_enable reset 1");
        check(cr_reset_epoch == 8'd0, "epoch reset 0");
        check(cr_ack_total == 24'd0, "ack_total reset 0");
        check(pready === 1'b1 && pslverr === 1'b0, "pready 1 pslverr 0");
        check(ext_cam_frame === 1'b0, "no cam_frame pulse after reset");

        // ====================================================== B. RING_BASE
        apb_wr(6'h00, 32'hFFFF_FFFF); apb_rd(6'h00);
        check_eq(rd, 32'hFFFF_FFE0, "RING_BASE all-ones reads [4:0]=0");
        check(cr_ring_base == 27'h7FF_FFFF, "cr_ring_base all-ones");
        apb_wr(6'h00, 32'h1234_5678); apb_rd(6'h00);
        check_eq(rd, 32'h1234_5660, "RING_BASE 0x12345678 -> 0x12345660");
        apb_wr(6'h00, 32'h0000_001F); apb_rd(6'h00);
        check_eq(rd, 32'h0000_0000, "RING_BASE low bits ignored");
        apb_wr(6'h00, 32'h3000_0000); apb_rd(6'h00);
        check_eq(rd, 32'h3000_0000, "RING_BASE 0x3000_0000");
        check(cr_ring_base == 27'h180_0000, "cr_ring_base follows");
        apb_wr(6'h00, 32'h2000_0000);

        // ====================================================== C. CTRL
        apb_wr(6'h24, 32'h0); apb_rd(6'h24);
        check_eq(rd, 32'h0, "CTRL ENABLE cleared"); check(cr_enable === 1'b0, "cr_enable 0");
        apb_wr(6'h24, 32'h1); apb_rd(6'h24);
        check_eq(rd, 32'h1, "CTRL ENABLE set"); check(cr_enable === 1'b1, "cr_enable 1");
        apb_rd(6'h08);
        check((rd & S_RESTART) == 0, "RESTARTED clear before RING_RESET");
        p0 = pulses;
        apb_wr(6'h24, 32'h3); apb_rd(6'h24);                       // ENABLE + RING_RESET
        check_eq(rd, 32'h1, "CTRL pulse bits read 0 after RING_RESET");
        check(cr_reset_epoch == 8'd1, "RING_RESET: epoch 1");
        apb_rd(6'h08);
        check((rd & S_RESTART) != 0, "RING_RESET sets RESTARTED");
        tick(3);
        check(pulses == p0 + 1, "RING_RESET raises ext_cam_frame once");
        apb_wr(6'h24, 32'h1);                                       // no pulse bit: epoch holds
        check(cr_reset_epoch == 8'd1, "epoch holds without RING_RESET");
        apb_wr(6'h24, 32'h0);                                       // ENABLE=0, no pulse
        check(cr_reset_epoch == 8'd1 && cr_enable === 1'b0, "ENABLE=0 write leaves epoch");
        apb_wr(6'h24, 32'h2);                                       // RING_RESET with ENABLE=0
        check(cr_reset_epoch == 8'd2 && cr_enable === 1'b0, "RING_RESET with ENABLE=0");
        for (i = 0; i < 254; i = i + 1) apb_wr(6'h24, 32'h2);
        check(cr_reset_epoch == 8'd0, "epoch wraps after 256 RING_RESETs");
        apb_wr(6'h24, 32'h1);
        // CLR clears the sticky bits (RESTARTED is set from above)
        apb_rd(6'h08); check((rd & S_RESTART) != 0, "RESTARTED still set");
        apb_wr(6'h24, 32'h5);                                       // ENABLE + CLR
        apb_rd(6'h08); check_eq(rd, 32'h20, "CLR clears the sticky bits");
        apb_rd(6'h24); check_eq(rd, 32'h1, "CTRL after CLR");

        // ====================================================== D. STATUS level bits and positions
        cr_flags = 10'h021; apb_rd(6'h08); check_eq(rd, 32'h21, "BUSY bit 0");
        cr_flags = 10'h022; apb_rd(6'h08); check_eq(rd, 32'h22, "FRAME_EOF bit 1");
        cr_flags = 10'h028; apb_rd(6'h08); check_eq(rd, 32'h28, "CAM_STALL bit 3");
        cr_flags = 10'h030; apb_rd(6'h08); check_eq(rd, 32'h30, "FIFO_FULL bit 4 (FIFO_EMPTY flag also high)");
        cr_flags = 10'h000; apb_rd(6'h08); check_eq(rd, 32'h00, "FIFO_EMPTY low when the camera flag is low");
        cr_flags = 10'h3C4; apb_rd(6'h08); check_eq(rd, 32'h00, "flag bits 2,6,7,8,9 do not reach STATUS");
        cr_flags = 10'h020;
        cr_frame_seq = 32'd3; cr_done_seq = 32'd2; tick(2);
        apb_rd(6'h08); check_eq(rd, 32'h00, "FIFO_EMPTY low while DONE_SEQ != FRAME_SEQ");
        cr_done_seq = 32'd3; tick(2);
        apb_rd(6'h08); check_eq(rd, 32'h20, "FIFO_EMPTY high when DONE_SEQ == FRAME_SEQ");
        cr_frame_seq = 32'd0; cr_done_seq = 32'd0; tick(2);
        cr_rdma_busy = 1'b1; apb_rd(6'h08); check_eq(rd, 32'h420, "RDMA_BUSY bit 10");
        cr_rdma_busy = 1'b0;
        apb_rd(6'h08); check_eq(rd, 32'h20, "back to idle STATUS");

        // ====================================================== E. sticky bits from the event pulses, W1C
        // order: 0 ovf bit2, 1 short bit6, 2 pixloss bit7, 3 ackdrop bit8, 4 rdma_err bit11, 5 restart bit12
        pulse(0); apb_rd(6'h08); check_eq(rd, 32'h24, "OVERFLOW sticky (bit 2)");
        pulse(1); apb_rd(6'h08); check_eq(rd, 32'h64, "SHORT_FRAME sticky (bit 6)");
        pulse(2); apb_rd(6'h08); check_eq(rd, 32'hE4, "PIX_LOSS sticky (bit 7)");
        pulse(3); apb_rd(6'h08); check_eq(rd, 32'h1E4, "ACK_DROP sticky (bit 8)");
        pulse(4); apb_rd(6'h08); check_eq(rd, 32'h9E4, "RDMA_ERR sticky (bit 11)");
        pulse(5); apb_rd(6'h08); check_eq(rd, 32'h19E4, "RESTARTED sticky (bit 12)");
        // W1C one bit at a time
        apb_wr(6'h08, 32'h0000_0004); apb_rd(6'h08); check_eq(rd, 32'h19E0, "W1C OVERFLOW only");
        apb_wr(6'h08, 32'h0000_0040); apb_rd(6'h08); check_eq(rd, 32'h19A0, "W1C SHORT_FRAME only");
        apb_wr(6'h08, 32'h0000_0080); apb_rd(6'h08); check_eq(rd, 32'h1920, "W1C PIX_LOSS only");
        apb_wr(6'h08, 32'h0000_0100); apb_rd(6'h08); check_eq(rd, 32'h1820, "W1C ACK_DROP only");
        apb_wr(6'h08, 32'h0000_0800); apb_rd(6'h08); check_eq(rd, 32'h1020, "W1C RDMA_ERR only");
        apb_wr(6'h08, 32'h0000_1000); apb_rd(6'h08); check_eq(rd, 32'h0020, "W1C RESTARTED only");
        // writing 0 or the level bits changes nothing; the level bits cannot be cleared
        pulse(0); pulse(5);
        apb_wr(6'h08, 32'h0000_0000); apb_rd(6'h08); check_eq(rd, 32'h1024, "W1C of zero leaves the sticky bits");
        cr_flags = 10'h023;
        apb_wr(6'h08, 32'h0000_0023); apb_rd(6'h08); check_eq(rd, 32'h1027, "W1C of level bits ignored, sticky kept");
        cr_flags = 10'h020;
        apb_wr(6'h08, 32'hFFFF_FFFF); apb_rd(6'h08); check_eq(rd, 32'h0020, "W1C all clears every sticky bit");
        // an event in the very cycle of the clearing write wins
        for (i = 0; i < 6; i = i + 1) begin
            pulse(i);
            apb_wr_with_pulse(6'h08, 32'hFFFF_FFFF, i);
            apb_rd(6'h08);
            case (i)
                0: check_eq(rd & 32'h1DC4, S_OVF,     "event wins over W1C: OVERFLOW");
                1: check_eq(rd & 32'h1DC4, S_SHORT,   "event wins over W1C: SHORT_FRAME");
                2: check_eq(rd & 32'h1DC4, S_PIXLOSS, "event wins over W1C: PIX_LOSS");
                3: check_eq(rd & 32'h1DC4, S_ACKDROP, "event wins over W1C: ACK_DROP");
                4: check_eq(rd & 32'h1DC4, S_RERR,    "event wins over W1C: RDMA_ERR");
                default: check_eq(rd & 32'h1DC4, S_RESTART, "event wins over W1C: RESTARTED");
            endcase
            apb_wr(6'h08, 32'hFFFF_FFFF);
        end
        // a level cannot re-set a cleared bit: hold the OVERFLOW pulse input high for many cycles and clear it
        @(posedge clk); #1; cr_evt_ovf = 1'b1;
        tick(3); cr_evt_ovf = 1'b0;
        apb_wr(6'h08, S_OVF); apb_rd(6'h08);
        check_eq(rd, 32'h20, "sticky cleared after the pulse input went low");

        // ====================================================== F. OVF_CNT
        apb_wr(6'h24, 32'h5);                                       // CLR
        apb_rd(6'h28); check_eq(rd, 32'd0, "OVF_CNT cleared");
        pulse(0); pulse(0); pulse(0);
        apb_rd(6'h28); check_eq(rd, 32'd3, "OVF_CNT counts 3");
        apb_wr(6'h08, S_OVF); apb_rd(6'h28); check_eq(rd, 32'd3, "W1C OVERFLOW leaves OVF_CNT");
        // consecutive-cycle pulses count one each
        @(posedge clk); #1; cr_evt_ovf = 1'b1;
        tick(4); cr_evt_ovf = 1'b0;
        apb_rd(6'h28); check_eq(rd, 32'd7, "OVF_CNT counts every cycle with an event");
        apb_wr(6'h24, 32'h5); apb_rd(6'h28); check_eq(rd, 32'd0, "CLR clears OVF_CNT");
        // saturation: preload the counter just below the maximum
        @(negedge clk); u_dut.ovf_cnt_r = 32'hFFFF_FFFD;
        pulse(0); pulse(0); pulse(0); pulse(0); pulse(0);
        apb_rd(6'h28); check_eq(rd, 32'hFFFF_FFFF, "OVF_CNT saturates at 0xFFFFFFFF");
        // CLR in the same cycle as an event: the event counts
        apb_wr_with_pulse(6'h24, 32'h5, 0);
        apb_rd(6'h28); check_eq(rd, 32'd1, "OVF_CNT: CLR + event in the same cycle leaves 1");
        apb_wr(6'h24, 32'h5);

        // ====================================================== G. cumulative ACK and its pre-check
        // two frames of 0x1C2000 bytes reserved, nothing applied by the writer yet
        cr_free = 24'h80_0000 - 24'h38_4000; cr_ack_applied = 24'd0; tick(3);
        apb_wr(6'h04, 32'h001C_2000);
        check(cr_ack_total == 24'h1C_2000, "ACK #1 accepted: ack_total");
        apb_rd(6'h08); check_eq(rd & S_ACKDROP, 32'd0, "no ACK_DROP for ACK #1");
        apb_wr(6'h04, 32'h001C_2000);
        check(cr_ack_total == 24'h38_4000, "ACK #2 accepted (pending ACK is subtracted from the used bytes)");
        apb_wr(6'h04, 32'h0000_0001);
        check(cr_ack_total == 24'h38_4000, "ACK #3 (1 byte) rejected: ack_total unchanged");
        apb_rd(6'h08); check_eq(rd & S_ACKDROP, S_ACKDROP, "ACK_DROP set by the rejected ACK");
        apb_wr(6'h08, S_ACKDROP);
        // ACK of zero bytes is accepted (n <= used_eff), no effect
        apb_wr(6'h04, 32'h0);
        check(cr_ack_total == 24'h38_4000, "ACK 0 leaves ack_total");
        apb_rd(6'h08); check_eq(rd & S_ACKDROP, 32'd0, "ACK 0 is not a drop");
        // the writer applies the ACKs and the ring becomes free
        cr_ack_applied = 24'h38_4000; cr_free = 24'h80_0000; tick(3);
        apb_wr(6'h04, 32'h0000_0001);
        check(cr_ack_total == 24'h38_4000, "ACK 1 on an empty ring rejected");
        apb_rd(6'h08); check_eq(rd & S_ACKDROP, S_ACKDROP, "ACK_DROP for ACK on an empty ring");
        apb_wr(6'h08, S_ACKDROP);
        // exact boundary: used = 0x1000, ack n == used accepted, n == used + 1 rejected
        cr_free = 24'h80_0000 - 24'h1000; tick(3);
        apb_wr(6'h04, 32'h0000_1001);
        check(cr_ack_total == 24'h38_4000, "ACK used+1 rejected");
        apb_wr(6'h04, 32'h0000_1000);
        check(cr_ack_total == 24'h38_5000, "ACK == used accepted");
        apb_wr(6'h08, S_ACKDROP);
        // n >= 2^24 is rejected even when its low 24 bits fit
        cr_ack_applied = 24'h38_5000; cr_free = 24'h80_0000 - 24'h2000; tick(3);
        apb_wr(6'h04, 32'h0100_0010);
        check(cr_ack_total == 24'h38_5000, "ACK with bit 24 set rejected");
        apb_rd(6'h08); check_eq(rd & S_ACKDROP, S_ACKDROP, "ACK_DROP for n >= 2^24");
        apb_wr(6'h08, S_ACKDROP);
        apb_wr(6'h04, 32'hFFFF_FFFF);
        check(cr_ack_total == 24'h38_5000, "ACK 0xFFFFFFFF rejected");
        apb_wr(6'h08, S_ACKDROP);
        // 24-bit wrap of the cumulative total
        @(negedge clk); u_dut.ack_total_r = 24'hFF_FFF0;
        cr_ack_applied = 24'hFF_FFF0; cr_free = 24'h80_0000 - 24'h0100; tick(3);
        apb_wr(6'h04, 32'h0000_0020);
        check(cr_ack_total == 24'h00_0010, "ack_total wraps modulo 2^24");
        // pending after the wrap: pend = 0x10 - 0xFFFFF0 = 0x20; used 0x100 -> used_eff 0xE0
        apb_wr(6'h04, 32'h0000_00E0);
        check(cr_ack_total == 24'h00_00F0, "ACK == used_eff after the wrap accepted");
        apb_wr(6'h04, 32'h0000_0001);
        check(cr_ack_total == 24'h00_00F0, "ACK beyond used_eff after the wrap rejected");
        apb_wr(6'h08, S_ACKDROP);
        // stale snapshot: free says less is used than pending acks cover -> used_eff saturates at 0
        cr_ack_applied = 24'h00_0000; cr_free = 24'h80_0000; tick(3);
        apb_wr(6'h04, 32'h0000_0001);
        check(cr_ack_total == 24'h00_00F0, "pend > used: used_eff 0, ACK rejected");
        apb_wr(6'h08, S_ACKDROP);
        // free larger than the ring (invalid snapshot): treated as nothing used
        cr_ack_applied = 24'h00_00F0; cr_free = 24'hFF_FFFF; tick(3);
        apb_wr(6'h04, 32'h0000_0001);
        check(cr_ack_total == 24'h00_00F0, "free > ring size: nothing used, ACK rejected");
        apb_wr(6'h08, S_ACKDROP);
        // ACK_DROP also comes from the writer-side event
        pulse(3); apb_rd(6'h08); check_eq(rd & S_ACKDROP, S_ACKDROP, "writer ACK_DROP event");
        apb_wr(6'h24, 32'h5);
        cr_free = 24'h80_0000; cr_ack_applied = 24'h00_00F0;

        // ====================================================== H. FRAME_BASE derivation (8 MiB ring, 1280x720x2 frames)
        apb_wr(6'h00, 32'h2000_0000);
        cr_frame_seq = 32'd1; cr_wr_off = 23'h1C_2000; tick(3);
        apb_rd(6'h0C); check_eq(rd, 32'h2000_0000, "frame 1 base");
        apb_rd(6'h10); check_eq(rd, 32'd1, "FRAME_SEQ 1");
        apb_rd(6'h14); check_eq(rd, 32'h1C_2000, "WR_PTR follows cr_wr_off");
        cr_frame_seq = 32'd2; cr_wr_off = 23'h38_4000; tick(3);
        apb_rd(6'h0C); check_eq(rd, 32'h201C_2000, "frame 2 base");
        cr_frame_seq = 32'd3; cr_wr_off = 23'h54_6000; tick(3);
        apb_rd(6'h0C); check_eq(rd, 32'h2038_4000, "frame 3 base");
        cr_frame_seq = 32'd4; cr_wr_off = 23'h70_8000; tick(3);
        apb_rd(6'h0C); check_eq(rd, 32'h2054_6000, "frame 4 base");
        cr_frame_seq = 32'd5; cr_wr_off = 23'h1C_2000; tick(3);   // the 5th frame skips to offset 0
        apb_rd(6'h0C); check_eq(rd, 32'h2000_0000, "frame 5 wraps to the ring start");
        // wr_off moves without a new frame: FRAME_BASE holds
        cr_wr_off = 23'h12_3400; tick(3);
        apb_rd(6'h0C); check_eq(rd, 32'h2000_0000, "FRAME_BASE holds while FRAME_SEQ is unchanged");
        // a RING_BASE change does not move the already reserved frame
        apb_wr(6'h00, 32'h3000_0000);
        apb_rd(6'h0C); check_eq(rd, 32'h2000_0000, "RING_BASE write leaves FRAME_BASE");
        cr_frame_seq = 32'd6; cr_wr_off = 23'h38_4000; tick(3);
        apb_rd(6'h0C); check_eq(rd, 32'h301C_2000, "next frame uses the new RING_BASE");
        // FRAME_SEQ back to 0 (DDR restart): FRAME_BASE 0
        cr_frame_seq = 32'd0; cr_wr_off = 23'd0; tick(3);
        apb_rd(6'h0C); check_eq(rd, 32'd0, "FRAME_SEQ 0 gives FRAME_BASE 0");
        apb_wr(6'h00, 32'h2000_0000);
        // ring that ends exactly at a frame end (wr_off masked to 0): base is the last frame of the ring
        cr_frame_seq = 32'd7; cr_wr_off = 23'h0; tick(3);
        apb_rd(6'h0C); check_eq(rd, 32'h2000_0000 + (32'h0080_0000 - 32'h001C_2000), "wr_off 0 after a frame at the ring end");
        cr_frame_seq = 32'd0; cr_wr_off = 23'd0; tick(3);
        // small geometry: ring 64 KiB, frames 16 KiB, base 0x4000_0000 (u_small)
        s_frame_seq = 32'd1; s_wr_off = 23'h4000; tick(3);
        s_rd(6'h0C); check_eq(rd, 32'h4000_0000, "small ring: frame 1");
        s_frame_seq = 32'd2; s_wr_off = 23'h8000; tick(3);
        s_rd(6'h0C); check_eq(rd, 32'h4000_4000, "small ring: frame 2");
        s_frame_seq = 32'd3; s_wr_off = 23'hC000; tick(3);
        s_rd(6'h0C); check_eq(rd, 32'h4000_8000, "small ring: frame 3");
        s_frame_seq = 32'd4; s_wr_off = 23'h0000; tick(3);          // frame 4 ends at the ring end
        s_rd(6'h0C); check_eq(rd, 32'h4000_C000, "small ring: frame 4 ends at the ring end");
        s_frame_seq = 32'd5; s_wr_off = 23'h4000; tick(3);
        s_rd(6'h0C); check_eq(rd, 32'h4000_0000, "small ring: frame 5 wraps");
        s_rd(6'h00); check_eq(rd, 32'h4000_0000, "small ring: RING_BASE_RESET parameter");
        s_frame_seq = 32'd0; s_wr_off = 23'd0; tick(2);

        // ====================================================== I. DONE_SEQ, BAD_SEQ, read-through registers, pulses
        cr_rd_off = 23'h12_3456; cr_bad_seq = 32'hDEAD_BEEF; cr_free = 24'h12_3456;
        apb_rd(6'h18); check_eq(rd, 32'h12_3456, "RD_PTR follows cr_rd_off");
        apb_rd(6'h2C); check_eq(rd, 32'hDEAD_BEEF, "BAD_SEQ follows cr_bad_seq");
        apb_rd(6'h1C); check_eq(rd, 32'h12_3456, "FREE_BYTES follows cr_free");
        cr_rd_off = 23'd0; cr_bad_seq = 32'd0; cr_free = 24'h80_0000;
        tick(4);
        p0 = pulses; h0 = hi_cycles;
        @(posedge clk); #1; cr_done_seq = 32'd1;
        tick(6);
        apb_rd(6'h20); check_eq(rd, 32'd1, "DONE_SEQ 1");
        check(pulses == p0 + 1 && hi_cycles == h0 + 1, "DONE_SEQ change: one 1-cycle ext_cam_frame pulse");
        p0 = pulses;
        tick(8);
        check(pulses == p0, "stable DONE_SEQ: no pulse");
        cr_frame_seq = 32'd9; tick(4);
        check(pulses == p0, "FRAME_SEQ change alone: no pulse");
        cr_frame_seq = 32'd0;
        // events that raise ext_cam_frame
        for (i = 0; i < 6; i = i + 1) begin
            p0 = pulses; h0 = hi_cycles;
            pulse(i);
            tick(4);
            case (i)
                0: check(pulses == p0 + 1 && hi_cycles == h0 + 1, "OVERFLOW event raises ext_cam_frame");
                1: check(pulses == p0 + 1 && hi_cycles == h0 + 1, "SHORT_FRAME event raises ext_cam_frame");
                2: check(pulses == p0 + 1 && hi_cycles == h0 + 1, "PIX_LOSS event raises ext_cam_frame");
                3: check(pulses == p0,                           "ACK_DROP event does not raise ext_cam_frame");
                4: check(pulses == p0,                           "RDMA_ERR event does not raise ext_cam_frame");
                default: check(pulses == p0 + 1 && hi_cycles == h0 + 1, "RESTARTED event raises ext_cam_frame");
            endcase
        end
        // a rejected ACK sets ACK_DROP without an interrupt pulse
        apb_wr(6'h24, 32'h5);
        p0 = pulses;
        apb_wr(6'h04, 32'h0000_0001);
        tick(4);
        check(pulses == p0, "locally rejected ACK raises no ext_cam_frame");
        apb_wr(6'h24, 32'h5);

        // ====================================================== J. link_ok: a falling edge is a DDR restart
        link_ok = 1'b0; tick(3);
        apb_rd(6'h08); check_eq(rd & S_RESTART, 32'd0, "link_ok low at start: no RESTARTED");
        p0 = pulses;
        @(posedge clk); #1; link_ok = 1'b1;
        tick(4);
        apb_rd(6'h08); check_eq(rd & S_RESTART, 32'd0, "link_ok rising: no RESTARTED");
        check(pulses == p0, "link_ok rising: no pulse");
        @(posedge clk); #1; link_ok = 1'b0;
        tick(4);
        apb_rd(6'h08); check_eq(rd & S_RESTART, S_RESTART, "link_ok falling sets RESTARTED");
        check(pulses == p0 + 1, "link_ok falling raises ext_cam_frame");
        apb_wr(6'h24, 32'h5);

        // ====================================================== K. read-only registers and unmapped offsets ignore writes
        cr_frame_seq = 32'd5; cr_done_seq = 32'd4; cr_wr_off = 23'h1C_2000; cr_rd_off = 23'h100; cr_free = 24'h7F_0000;
        cr_bad_seq = 32'd2; tick(4);
        for (i = 0; i < 16; i = i + 1) begin
            if (i == 0 || i == 1 || i == 2 || i == 9) begin
                // RING_BASE, ACK, STATUS, CTRL are written elsewhere
            end else begin
                apb_rd(i * 4);
                v = rd;
                apb_wr(i * 4, 32'hFFFF_FFFF);
                apb_rd(i * 4);
                check_eq(rd, v, "read-only / unmapped register ignores writes");
            end
        end
        apb_wr(6'h04, 32'h0); apb_rd(6'h04); check_eq(rd, 32'd0, "ACK (WO) reads 0 after a write");
        cr_frame_seq = 32'd0; cr_done_seq = 32'd0; cr_wr_off = 23'd0; cr_rd_off = 23'd0; cr_free = 24'h80_0000;
        cr_bad_seq = 32'd0; tick(4);

        // ====================================================== L. reset in the middle of operation
        apb_wr(6'h00, 32'h5555_5540); apb_wr(6'h24, 32'h0); pulse(0); pulse(1); pulse(5);
        apb_wr(6'h24, 32'h2); apb_wr(6'h24, 32'h2);
        cr_free = 24'h80_0000 - 24'h1000; tick(3);
        apb_wr(6'h04, 32'h0000_0800);
        cr_frame_seq = 32'd2; cr_wr_off = 23'h38_4000; tick(3);
        @(posedge clk); #1; rst_n = 1'b0;
        tick(3); rst_n = 1'b1;
        tick(3);
        apb_rd(6'h00); check_eq(rd, 32'h2000_0000, "reset: RING_BASE");
        apb_rd(6'h24); check_eq(rd, 32'h1, "reset: CTRL ENABLE 1");
        check(cr_reset_epoch == 8'd0 && cr_ack_total == 24'd0, "reset: epoch and ack_total");
        apb_rd(6'h08); check_eq(rd & 32'h1DC4, 32'd0, "reset: sticky bits cleared");
        apb_rd(6'h28); check_eq(rd, 32'd0, "reset: OVF_CNT");
        apb_rd(6'h0C); check_eq(rd, 32'd0, "reset: FRAME_BASE");
        // the previous input values are the reference after reset: no event for a level that is already there
        p0 = pulses; tick(6);
        check(pulses == p0, "no ext_cam_frame pulse after reset with non-zero inputs");

        tick(3);
        $display("TB_P10_REGS_CAMR: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        if (errors != 0) $fatal(1, "tb_eits_p10_regs_camr failed");
        $finish;
    end

    initial begin
        #20_000_000;
        $display("TB_P10_REGS_CAMR: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $fatal(1, "timeout");
    end
endmodule
