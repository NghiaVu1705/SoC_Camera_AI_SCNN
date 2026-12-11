`timescale 1ns/1ps
// Unit TB of eits_p10_camring: the camera ring top (camera writer + 512-beat async FIFO + ring DMA) plus the CAMR
// bundle.  It drives the camera tap, models the client-3 DMA (8-beat batches at the sideband address) and checks the
// beats the DMA would write to DDR, the ring accounting snapshot and the event flags.
//
// Three requirements are covered with a positive and a negative case each:
//   R-CW-3  short frame: a VS in the middle of the pixel stream (128 of 256 pixels) must close the frame with zero
//           padding to exactly FRAME_BEATS beats, raise cr_evt_short and cr_evt_pixloss, publish the closed frame in
//           cr_bad_seq, flag no overflow, and the next frame must start at beat 0 with exact packing.  The 16 pixels
//           that arrive after the closing VS must not reach the ring.
//   R-CW-9  front-end only reset (cam_fe_rst_n) in the middle of a frame (100 of 256 pixels): the partial frame is
//           closed exactly like a short frame (zero padded, bad), the writer frame sequence and the FIFO write half are
//           NOT reset (cam_be_rst_n stays high), the DMA keeps draining while cam_fe_rst_n is low and the next frame is
//           exact.  Also checks that only 16 beats are written (no phantom beat from the write half).
//   RING_RESET  cr_reset_epoch change: the partial frame is dropped, frame_seq and the ring pointers restart at 0,
//           cr_evt_restart pulses once per change, an unchanged epoch produces no event, and the next frame is written
//           from the ring base again.
// Verdict line: "TB_P10_CAMRING: PASS checks=N errors=0" or FAIL (+ $fatal, non-zero exit).
module tb_eits_p10_camring;
    reg cmos_pclk = 0;
    always #3.5 cmos_pclk = ~cmos_pclk;    // ~143 MHz camera pixel clock
    reg dclk = 0;
    always #5 dclk = ~dclk;                // 100 MHz DDR / DMA clock
    reg nclk = 0;
    always #4 nclk = ~nclk;                // 125 MHz neural clock

    localparam integer NW = 32;            // CAM_W of the DUT
    localparam integer NH = 8;             // CAM_H of the DUT
    localparam integer NPIX = NW * NH;     // 256 pixels
    localparam integer BEATS = NPIX / 16;  // 16 beats
    localparam integer FBYTES = NPIX * 2;  // 512 B per frame
    localparam [31:0]  BASE = 32'h2000_0000;
    localparam [31:0]  RINGSZ = 32'h0080_0000;
    localparam integer MAXBEAT = 4096;

    integer checks = 0, errors = 0;
    task check(input cond, input [8*128-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; $display("FAIL: %0s t=%0t", msg, $time); end
        end
    endtask
    task chk_eq(input integer got, input integer exp, input [8*128-1:0] what);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("FAIL: %0s got=%0d exp=%0d t=%0t", what, got, exp, $time);
            end
        end
    endtask

    // ---------------------------------------------------------------- resets
    reg cam_fe_rst_n = 0, cam_be_rst_n = 0, drst_n = 0, nrst_n = 0;

    // ---------------------------------------------------------------- camera tap
    reg        tap_fs = 0, tap_pv = 0;
    reg [15:0] tap_px = 0;

    // ---------------------------------------------------------------- CAMR bundle
    reg  [31:5] cr_ring_base = 27'h100_0000;   // 0x2000_0000 >> 5
    reg         cr_enable = 1;
    reg  [7:0]  cr_reset_epoch = 8'd0;
    reg  [23:0] cr_ack_total = 24'd0;
    wire [31:0] cr_frame_seq, cr_bad_seq, cr_done_seq;
    wire [22:0] cr_wr_off, cr_rd_off;
    wire [23:0] cr_free, cr_ack_applied;
    wire [9:0]  cr_flags;
    wire        cr_evt_ovf, cr_evt_short, cr_evt_pixloss, cr_evt_ackdrop, cr_evt_restart;
    wire        cr_rdma_err_evt, cr_rdma_busy;

    // ---------------------------------------------------------------- DMA side (client 3 model)
    wire        cam_req_valid;
    reg         cam_req_ready = 0;
    wire [31:0] cam_req_addr;
    wire [7:0]  cam_req_beats;
    wire        cam_wdata_valid;
    reg         cam_wdata_ready = 0;
    wire [255:0] cam_wdata;
    reg         cam_rsp_done = 0;

    eits_p10_camring #(.CAM_W(NW), .CAM_H(NH)) dut (
        .cmos_pclk(cmos_pclk), .cam_fe_rst_n(cam_fe_rst_n), .cam_be_rst_n(cam_be_rst_n),
        .tap_fs(tap_fs), .tap_pv(tap_pv), .tap_px(tap_px),
        .nclk(nclk), .nrst_n(nrst_n),
        .cr_ring_base(cr_ring_base), .cr_enable(cr_enable), .cr_reset_epoch(cr_reset_epoch),
        .cr_ack_total(cr_ack_total),
        .cr_frame_seq(cr_frame_seq), .cr_wr_off(cr_wr_off), .cr_rd_off(cr_rd_off),
        .cr_free(cr_free), .cr_ack_applied(cr_ack_applied), .cr_flags(cr_flags),
        .cr_bad_seq(cr_bad_seq), .cr_done_seq(cr_done_seq),
        .cr_evt_ovf(cr_evt_ovf), .cr_evt_short(cr_evt_short), .cr_evt_pixloss(cr_evt_pixloss),
        .cr_evt_ackdrop(cr_evt_ackdrop), .cr_evt_restart(cr_evt_restart),
        .cr_rdma_err_evt(cr_rdma_err_evt), .cr_rdma_busy(cr_rdma_busy),
        .dclk(dclk), .drst_n(drst_n),
        .cam_req_valid(cam_req_valid), .cam_req_ready(cam_req_ready),
        .cam_req_addr(cam_req_addr), .cam_req_beats(cam_req_beats),
        .cam_wdata_valid(cam_wdata_valid), .cam_wdata_ready(cam_wdata_ready),
        .cam_wdata(cam_wdata), .cam_rsp_done(cam_rsp_done)
    );

    // event counters in neural_clk (the cr_evt_* pulses are one nclk cycle wide)
    integer n_short = 0, n_pixloss = 0, n_restart = 0, n_ovf = 0, n_dmaerr = 0;
    always @(posedge nclk) begin
        if (!nrst_n) begin
            n_short <= 0; n_pixloss <= 0; n_restart <= 0; n_ovf <= 0; n_dmaerr <= 0;
        end else begin
            if (cr_evt_short)      n_short   <= n_short + 1;
            if (cr_evt_pixloss)    n_pixloss <= n_pixloss + 1;
            if (cr_evt_restart)    n_restart <= n_restart + 1;
            if (cr_evt_ovf)        n_ovf     <= n_ovf + 1;
            if (cr_rdma_err_evt)   n_dmaerr  <= n_dmaerr + 1;
        end
    end

    // DMA model: one outstanding 8-beat batch, rsp_done one dclk after the last beat
    localparam integer DM_IDLE = 0, DM_DATA = 1, DM_WAIT = 2;
    integer     dm_st = DM_IDLE, dm_i = 0;
    reg  [31:0] dm_addr = 0;
    integer     nb = 0, ngrp = 0;
    integer     addr_bad = 0, addr_chk_en = 1;
    reg  [255:0] cap_data [0:MAXBEAT-1];
    reg  [31:0]  cap_addr [0:MAXBEAT-1];
    reg  [31:0]  grp_addr [0:1023];
    always @(posedge dclk) begin
        if (!drst_n) begin
            dm_st <= DM_IDLE;
            cam_req_ready <= 1'b0;
            cam_wdata_ready <= 1'b0;
            cam_rsp_done <= 1'b0;
            dm_i <= 0;
            dm_addr <= 32'd0;
        end else begin
            cam_req_ready   <= 1'b0;
            cam_wdata_ready <= 1'b0;
            cam_rsp_done    <= 1'b0;
            case (dm_st)
                DM_IDLE: begin
                    cam_req_ready <= 1'b1;
                    if (cam_req_valid && cam_req_ready) begin
                        dm_addr <= cam_req_addr;
                        dm_i    <= 0;
                        dm_st   <= DM_DATA;
                        grp_addr[ngrp % 1024] <= cam_req_addr;
                        ngrp <= ngrp + 1;
                        if (addr_chk_en && !address_ok(cam_req_addr)) addr_bad <= addr_bad + 1;
                    end
                end
                DM_DATA: begin
                    cam_wdata_ready <= 1'b1;
                    if (cam_wdata_valid && cam_wdata_ready) begin
                        cap_data[nb % MAXBEAT] <= cam_wdata;
                        cap_addr[nb % MAXBEAT] <= dm_addr + 32 * dm_i;
                        nb <= nb + 1;
                        dm_i <= dm_i + 1;
                        if (dm_i == 7) begin
                            dm_st <= DM_WAIT;
                            cam_wdata_ready <= 1'b0;
                        end
                    end
                end
                DM_WAIT: begin
                    cam_rsp_done <= 1'b1;
                    dm_st <= DM_IDLE;
                end
                default: dm_st <= DM_IDLE;
            endcase
        end
    end
    // every 8-beat group must start at the address of the beat that will be consumed first
    function address_ok(input [31:0] a);
        begin address_ok = (a == (BASE + 32 * nb)); end
    endfunction

    // ---------------------------------------------------------------- camera / check helpers
    integer pix_i = 0;
    task vs_pulse;
        begin
            @(negedge cmos_pclk); tap_fs = 1'b1; tap_pv = 1'b0;
            @(negedge cmos_pclk); tap_fs = 1'b0;
        end
    endtask
    task pixels(input integer n);
        integer k;
        begin
            for (k = 0; k < n; k = k + 1) begin
                @(negedge cmos_pclk);
                tap_pv = 1'b1;
                tap_px = 16'h1000 + pix_i[15:0];
                pix_i  = pix_i + 1;
            end
            @(negedge cmos_pclk); tap_pv = 1'b0;
        end
    endtask

    // reference packing: pixel i of the frame is 16'h1000 + i, pixel k of beat b is in bits [16*k +: 16]
    function [255:0] exp_beat(input integer b, input integer npix);
        integer k;
        begin
            exp_beat = 256'd0;
            for (k = 0; k < 16; k = k + 1)
                if (b * 16 + k < npix) exp_beat[16*k +: 16] = 16'h1000 + (b * 16 + k);
        end
    endfunction

    task wait_beats(input integer n);
        integer c;
        begin
            c = 0;
            while (nb < n && c < 20000) begin @(posedge dclk); c = c + 1; end
        end
    endtask
    task wait_idle;
        integer c;
        begin
            c = 0;
            while (cr_flags[0] !== 1'b0 && c < 20000) begin @(posedge nclk); c = c + 1; end
            repeat (20) @(posedge nclk);
        end
    endtask
    task wait_seq(input integer n);
        integer c;
        begin
            c = 0;
            while (cr_frame_seq !== n && c < 20000) begin @(posedge nclk); c = c + 1; end
        end
    endtask
    task wait_bad(input integer n);
        integer c;
        begin
            c = 0;
            while (cr_bad_seq !== n && c < 20000) begin @(posedge nclk); c = c + 1; end
        end
    endtask
    task wait_short(input integer n);
        integer c;
        begin
            c = 0;
            while (n_short < n && c < 20000) begin @(posedge nclk); c = c + 1; end
        end
    endtask

    // check the beats a frame delivered from index 'f0': exact packing up to 'npix' pixels, zero padding after
    integer f0 = 0, b, bad, lbad;
    task check_frame_beats(input integer npix);
        begin
            chk_eq(nb - f0, BEATS, "frame: exactly FRAME_BEATS beats reached the DMA");
            bad = 0; lbad = 0;
            for (b = 0; b < BEATS; b = b + 1) begin
                if (cap_data[(f0 + b) % MAXBEAT] !== exp_beat(b, npix)) begin
                    bad = bad + 1;
                    if (bad <= 2) $display("       beat %0d data=%h exp=%h (npix=%0d) t=%0t",
                                           b, cap_data[(f0 + b) % MAXBEAT], exp_beat(b, npix), npix, $time);
                end
                if (cap_addr[(f0 + b) % MAXBEAT] !== (BASE + 32 * (f0 + b))) lbad = lbad + 1;
            end
        end
    endtask
    task check_frame(input integer npix, input integer seq, input integer wr_off, input integer frames_done,
                     input [8*40-1:0] tag);
        begin
            check_frame_beats(npix);
            chk_eq(bad, 0, {tag, ": beats (real pixels exact, zero padding in every missing position)"});
            chk_eq(lbad, 0, {tag, ": ring DMA beat addresses contiguous"});
            chk_eq(cr_frame_seq, seq, {tag, ": cr_frame_seq"});
            chk_eq(cr_wr_off, wr_off, {tag, ": cr_wr_off (frame owns exactly its slot)"});
            chk_eq(cr_free, RINGSZ - frames_done * FBYTES, {tag, ": cr_free"});
            f0 = f0 + BEATS;
        end
    endtask

    // ---------------------------------------------------------------- sequence
    integer nb0, ngrp_rst, k;
    reg     find;
    initial begin
        // reset release: backend first, then the camera front end and the neural side
        repeat (6) @(posedge cmos_pclk);
        cam_be_rst_n = 1'b1;
        repeat (3) @(posedge cmos_pclk);
        cam_fe_rst_n = 1'b1;
        drst_n = 1'b1;
        repeat (3) @(posedge nclk); nrst_n = 1'b1;
        repeat (10) @(posedge nclk);
        chk_eq(cr_frame_seq, 0, "reset: cr_frame_seq 0");
        chk_eq(cr_bad_seq, 0, "reset: cr_bad_seq 0");
        chk_eq(cr_wr_off, 0, "reset: cr_wr_off 0");
        chk_eq(cr_free, RINGSZ, "reset: cr_free = ring size");
        chk_eq(addr_bad, 0, "reset: ring DMA addresses");

        // ============================================================ T1 normal frame (reference)
        pix_i = 0; vs_pulse; pixels(NPIX);
        wait_beats(BEATS);
        wait_idle;
        wait_seq(1);
        check_frame(NPIX, 1, FBYTES, 1, "T1 normal");
        chk_eq(n_short, 0, "T1 normal frame: no SHORT_FRAME event");
        chk_eq(n_pixloss, 0, "T1 normal frame: no PIX_LOSS event");
        chk_eq(n_ovf, 0, "T1 normal frame: no OVERFLOW event");
        chk_eq(cr_bad_seq, 0, "T1 normal frame: cr_bad_seq stays 0");

        // ============================================================ T2 R-CW-3 short frame (128 of 256 pixels)
        pix_i = 0; vs_pulse; pixels(NPIX / 2);
        vs_pulse;                                   // VS in the middle of the pixel stream closes the frame
        pixels(16);                                 // the rest of that line arrives after the close: must be dropped
        wait_beats(f0 + BEATS);
        wait_idle;
        wait_seq(2);
        wait_short(1);
        check_frame(NPIX / 2, 2, 2 * FBYTES, 2, "T2 short frame");
        chk_eq(n_short, 1, "T2 short frame: exactly one SHORT_FRAME event");
        check(n_pixloss >= 1, "T2 short frame: PIX_LOSS raised for the missing pixels");
        chk_eq(n_ovf, 0, "T2 short frame: the close is not an OVERFLOW");
        wait_bad(2);
        chk_eq(cr_bad_seq, 2, "T2 short frame: cr_bad_seq = FRAME_SEQ of the closed frame");

        // ============================================================ T3 frame after the short frame: beat alignment
        pix_i = 0; vs_pulse; pixels(NPIX);
        wait_beats(f0 + BEATS);
        wait_idle;
        wait_seq(3);
        check_frame(NPIX, 3, 3 * FBYTES, 3, "T3 after short");
        chk_eq(addr_bad, 0, "T3: ring DMA addresses still contiguous");
        chk_eq(cr_bad_seq, 2, "T3: the good frame does not change cr_bad_seq");

        // ============================================================ T4 R-CW-9 front-end only reset in a frame
        pix_i = 0; vs_pulse; pixels(100);
        nb0 = nb;
        @(negedge cmos_pclk);
        cam_fe_rst_n = 1'b0;                        // camera front-end reset only: cam_be_rst_n stays high
        repeat (40) @(posedge cmos_pclk);           // the writer must close the frame and the padding must drain
        check(cam_be_rst_n === 1'b1, "T4: backend reset stays released during a camera front-end reset");
        check(nb > nb0, "T4: the DMA keeps draining while only the front end is in reset");
        @(negedge cmos_pclk);
        cam_fe_rst_n = 1'b1;
        wait_beats(f0 + BEATS);
        wait_idle;
        wait_seq(4);
        wait_short(2);
        check_frame(100, 4, 4 * FBYTES, 4, "T4 front-end reset");
        chk_eq(n_short, 2, "T4 front-end reset: exactly one more SHORT_FRAME event");
        check(n_pixloss >= 2, "T4 front-end reset: PIX_LOSS raised");
        chk_eq(n_ovf, 0, "T4 front-end reset: no OVERFLOW");
        wait_bad(4);
        chk_eq(cr_bad_seq, 4, "T4 front-end reset: cr_bad_seq = FRAME_SEQ of the closed frame");

        // ============================================================ T5 frame after the front-end reset
        pix_i = 0; vs_pulse; pixels(NPIX);
        wait_beats(f0 + BEATS);
        wait_idle;
        wait_seq(5);
        check_frame(NPIX, 5, 5 * FBYTES, 5, "T5 after front-end reset");
        chk_eq(addr_bad, 0, "T5: ring DMA addresses still contiguous");

        // ============================================================ T6 RING_RESET epoch change in a frame
        pix_i = 0; vs_pulse; pixels(40);
        nb0 = nb; ngrp_rst = ngrp; addr_chk_en = 0;
        @(negedge nclk); cr_reset_epoch = 8'd1;     // CAMR_CTRL.RING_RESET increments the epoch
        repeat (6) @(posedge nclk);
        chk_eq(n_restart, 1, "T6 RING_RESET: cr_evt_restart pulses once for the epoch change");
        wait_seq(0);
        chk_eq(cr_frame_seq, 0, "T6 RING_RESET: frame sequence restarted at 0");
        chk_eq(cr_wr_off, 0, "T6 RING_RESET: wr_off restarted at 0");
        chk_eq(cr_rd_off, 0, "T6 RING_RESET: rd_off restarted at 0");
        chk_eq(cr_free, RINGSZ, "T6 RING_RESET: ring free again");
        chk_eq(cr_bad_seq, 0, "T6 RING_RESET: cr_bad_seq restarted at 0");
        wait_idle;
        @(negedge dclk); nb0 = nb;
        repeat (200) @(posedge cmos_pclk);          // the beats of the dropped frame must be discarded, not written
        chk_eq(nb, nb0, "T6 RING_RESET: no beat of the dropped partial frame reaches the ring DMA");
        check(cr_flags[0] === 1'b0, "T6 RING_RESET: writer idle, the partial frame was dropped");
        // the next frame must be written again from the ring base
        nb0 = nb;
        pix_i = 0; vs_pulse; pixels(NPIX);
        wait_beats(nb0 + BEATS);
        wait_idle;
        wait_seq(1);
        chk_eq(nb - nb0, BEATS, "T6 RING_RESET: the frame after the reset has exactly FRAME_BEATS beats");
        bad = 0;
        for (b = 0; b < BEATS; b = b + 1)
            if (cap_data[(nb0 + b) % MAXBEAT] !== exp_beat(b, NPIX)) bad = bad + 1;
        chk_eq(bad, 0, "T6 RING_RESET: the frame after the reset is packed exactly");
        find = 1'b0;
        for (k = ngrp_rst; k < ngrp && k < 1024; k = k + 1)
            if (grp_addr[k] == BASE) find = 1'b1;
        check(find, "T6 RING_RESET: the stream restarts at the ring base address");
        chk_eq(cr_frame_seq, 1, "T6 RING_RESET: first frame after the restart has sequence 1");
        chk_eq(cr_bad_seq, 0, "T6 RING_RESET: no bad frame after the restart");

        // an epoch value that does not change is not a new RING_RESET
        @(negedge nclk); cr_reset_epoch = 8'd0;
        repeat (10) @(posedge nclk);
        chk_eq(n_restart, 2, "T6 RING_RESET: a second epoch change raises one more restart event");
        repeat (10) @(posedge nclk);
        chk_eq(n_restart, 2, "T6 RING_RESET: the event is a pulse, not a level");
        @(negedge nclk); cr_reset_epoch = 8'd0;     // no change
        repeat (20) @(posedge nclk);
        chk_eq(n_restart, 2, "T6 RING_RESET: an unchanged epoch raises no event");
        chk_eq(cr_frame_seq, 0, "T6 RING_RESET: second restart cleared the frame sequence");

        // ============================================================ T7 finish: one normal frame after the restart
        repeat (50) @(posedge cmos_pclk);
        nb0 = nb;
        pix_i = 0; vs_pulse; pixels(NPIX);
        wait_beats(nb0 + BEATS);
        wait_idle;
        wait_seq(1);
        chk_eq(nb - nb0, BEATS, "T7: one exact frame after the restart");
        bad = 0;
        for (b = 0; b < BEATS; b = b + 1)
            if (cap_data[(nb0 + b) % MAXBEAT] !== exp_beat(b, NPIX)) bad = bad + 1;
        chk_eq(bad, 0, "T7: packing exact after the restart");

        // ============================================================ T8 backend reset in a frame: writer and FIFO write half
        pix_i = 0; vs_pulse; pixels(40);
        @(negedge cmos_pclk); cam_be_rst_n = 1'b0; drst_n = 1'b0;   // one reset event for both async FIFO domains
        repeat (10) @(posedge cmos_pclk);
        @(negedge cmos_pclk); cam_be_rst_n = 1'b1;
        repeat (4) @(posedge dclk);
        @(negedge dclk); drst_n = 1'b1;
        repeat (10) @(posedge cmos_pclk);
        wait_seq(0);
        chk_eq(cr_frame_seq, 0, "T8 backend reset: frame sequence back to 0");
        chk_eq(cr_wr_off, 0, "T8 backend reset: wr_off back to 0");
        chk_eq(cr_free, RINGSZ, "T8 backend reset: ring free again");
        nb0 = nb;
        pix_i = 0; vs_pulse; pixels(NPIX);
        wait_beats(nb0 + BEATS);
        wait_idle;
        wait_seq(1);
        chk_eq(nb - nb0, BEATS, "T8 backend reset: the next frame has exactly FRAME_BEATS beats (no phantom beat)");
        bad = 0;
        for (b = 0; b < BEATS; b = b + 1)
            if (cap_data[(nb0 + b) % MAXBEAT] !== exp_beat(b, NPIX)) bad = bad + 1;
        chk_eq(bad, 0, "T8 backend reset: packing exact after the reset");

        chk_eq(n_dmaerr, 0, "no RING DMA error event during the test");
        $display("TB_P10_CAMRING: %0s checks=%0d errors=%0d",
                 (errors == 0) ? "PASS" : "FAIL", checks, errors);
        if (errors != 0) $fatal(1, "TB_P10_CAMRING: %0d check(s) failed", errors);
        $finish;
    end
    initial begin
        #2_000_000;
        $display("TB_P10_CAMRING: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $fatal(1, "TB_P10_CAMRING: global timeout");
    end
endmodule
