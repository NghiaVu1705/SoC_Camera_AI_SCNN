// Independent DV integration testbench of the camera path (Verification Plan VM-12; VM-11 integration):
//   never-stopping camera model -> eits_p10_cam_cdc_bridge (ring writer + 512 x 256 async FIFO) -> DMA / DDR write model
//   with back-pressure -> firmware style consumer that reads the frame back from the DDR model and ACKs it.
// Written from Spec v2.4 (ICD D.7: 4 frames of 1,843,200 B in the 8 MiB ring, the fifth frame comes back to the ring start and
// does not straddle its end; T-05: the camera ring must not exceed the 512 beat FIFO; T-08: the writer must accept a
// source that cannot be stopped), INTERFACE.md 4.19/4.22 and the Verification Plan (VM-12) only.
//
//  * The camera never looks at cam_stall; profiles FAST (de continuous in every line, 720p like: 1650 clocks per line for
//    1280x720), ZERO (no horizontal blanking: de continuous across lines), DVP2, RAND.  1280x720 uses vertical blanking
//    of 30 lines like 720p60.
//  * The DMA model writes every beat of a frame to frame_base + 32*beat (frame_base is taken from the writer when
//    frame_start rises: the firmware programs the ODMA descriptor from it), counts frames, flags any write outside
//    the ring (a straddling frame), and has its own back-pressure (random ready, bursts, forced stall windows scaled to
//    stay below 70 % of the FIFO depth).
//  * The consumer compares the whole frame in the DDR model with beats_<geom>.hex (written by p10_cam_ref.py) at consume
//    time, so a frame that is overwritten by a later one before its ACK is caught, then ACKs FRAME_BYTES.
//  * The script (splan_<geom>.txt) is produced by p10_cam_ref.py: it decides which VS is accepted, the slot of every frame and
//    when the consumer takes the frame (before the next VS, during the next frame, or only at ACKALL).
//  * Reports the largest estimated FIFO occupancy (produced beats minus beats taken by the DMA model).
//
//  * ACK policy at the ring end: the script ACKs whole frames.  The spec leaves open whether the bytes left at the end of the ring are
//    counted as used until an ACK covers them ("wrap gap" design) or not (slot design).  The testbench learns it from free_bytes after the
//    first wrap (model value minus the ring tail = the design counts the gap) and then adds the gap to the ACK of every frame at slot 0 of
//    a later lap; both designs pass, a design that leaks the gap does not.
// Verdict line: "TB_P10_CAM_STREAM[<geom>/<clock tag>]: PASS checks=N errors=0 notes=K" or FAIL (+ non-zero exit).
// Plusargs: +VEC=<dir with splan_<geom>.txt and beats_<geom>.hex>.
// (The RTL bodies were opened only after the first complete runs, to localise failures; the RTL author's testbenches were never read.)
`timescale 1ps/1ps
module tb_p10_camera_stream;
    parameter TAG  = "ga";
    parameter CTAG = "84_100";
    parameter integer W      = 32;
    parameter integer H      = 28;
    parameter integer RING   = 8192;
    parameter integer MAXPAT = 130;
    parameter integer CAM_HALF = 5952;
    parameter integer DMA_HALF = 5000;
    parameter integer CAM_PH   = 0;
    parameter integer DMA_PH   = 3100;
    parameter integer FIFO_AW  = 9;
    parameter integer SINKB    = 64;          // largest random ready-low burst (dma clocks)
    parameter integer MAXCYC   = 2000000000;
    parameter integer SEEDV    = 32'h0BADCAFE;
    parameter [31:0] RING_BASE = 32'h2000_0000;

    localparam integer NPIX   = W * H;
    localparam integer BEATS  = NPIX / 16;
    localparam integer FBYTES = NPIX * 2;
    localparam integer NSLOT  = RING / FBYTES;
    localparam integer DEPTH  = 1 << FIFO_AW;
    localparam integer RBEATS = RING / 32;
    localparam integer TAIL   = RING - NSLOT * FBYTES;
    localparam integer NFR    = 400;

    // ---------------------------------------------------------------- DUT
    reg         cclk = 1'b0, dclk = 1'b0;
    reg         cmos_rst_n = 1'b0, dma_rst_n = 1'b0, dma_rst_req = 1'b0;
    reg         vs = 1'b0, de = 1'b0;
    reg  [15:0] rgb565 = 16'd0;
    reg         ack_valid = 1'b0;
    reg  [31:0] ack_len = 32'd0;
    reg         odma_st_ready = 1'b1;
    wire [31:0] wr_ptr, rd_ptr, free_bytes, frame_base, frame_seq;
    wire        frame_start, frame_eof, overflow, busy, cam_stall, odma_st_valid, fifo_full, fifo_empty;
    wire [255:0] odma_st_data;

    eits_p10_cam_cdc_bridge #(.W_ACTIVE(W), .H_ACTIVE(H), .RING_SIZE(RING), .FIFO_AW(FIFO_AW)) dut (
        .cmos_pclk(cclk), .cmos_rst_n(cmos_rst_n), .vs(vs), .de(de), .rgb565(rgb565),
        .ring_base(RING_BASE), .ack_valid(ack_valid), .ack_len(ack_len),
        .wr_ptr(wr_ptr), .rd_ptr(rd_ptr), .free_bytes(free_bytes),
        .frame_start(frame_start), .frame_eof(frame_eof), .overflow(overflow), .busy(busy),
        .frame_base(frame_base), .frame_seq(frame_seq), .cam_stall(cam_stall),
        .dma_clk(dclk), .dma_rst_n(dma_rst_n), .odma_st_valid(odma_st_valid), .odma_st_ready(odma_st_ready),
        .odma_st_data(odma_st_data), .fifo_full(fifo_full), .fifo_empty(fifo_empty));

    initial begin #(CAM_PH); forever #(CAM_HALF) cclk = ~cclk; end
    initial begin #(DMA_PH); forever #(DMA_HALF) dclk = ~dclk; end
    always @(posedge dclk) begin #1; dma_rst_n = dma_rst_req; end

    // ---------------------------------------------------------------- bookkeeping
    integer checks = 0, errors = 0, notes = 0;
    string pfx;
    integer errlim = 60;      // MISMATCH lines printed (+ALLERR lifts the limit; diagnostics only, never changes a verdict)
    integer cycle = 0, dcycle = 0;
    reg [31:0] rng = SEEDV;
    reg [31:0] rng2 = 32'h13572468;

    function [31:0] xs32(input [31:0] x);
        reg [31:0] t;
        begin
            t = x;
            t = t ^ (t << 13);
            t = t ^ (t >> 17);
            t = t ^ (t << 5);
            xs32 = t;
        end
    endfunction

    function integer d2c(input integer n);
        d2c = (n * DMA_HALF + CAM_HALF - 1) / CAM_HALF;
    endfunction
    function integer c2d(input integer n);
        c2d = (n * CAM_HALF + DMA_HALF - 1) / DMA_HALF;
    endfunction


    // failure histogram: distinct check messages and how often each failed (printed at the end of a failing run)
    reg [8*120-1:0] hist_msg [0:255];
    integer hist_cnt [0:255];
    integer hist_n = 0;
    task hist_add(input [8*120-1:0] hm);
        integer hi;
        reg hfound;
        begin
            hfound = 1'b0;
            for (hi = 0; hi < hist_n && !hfound; hi = hi + 1)
                if (hist_msg[hi] === hm) begin hist_cnt[hi] = hist_cnt[hi] + 1; hfound = 1'b1; end
            if (!hfound && hist_n < 256) begin hist_msg[hist_n] = hm; hist_cnt[hist_n] = 1; hist_n = hist_n + 1; end
        end
    endtask
    task hist_print;
        integer hj;
        begin
            for (hj = 0; hj < hist_n; hj = hj + 1)
                $display("%0s FAILED_CHECK %0d x %0s", pfx, hist_cnt[hj], hist_msg[hj]);
        end
    endtask

    task chk(input c, input [8*120-1:0] m);
        begin
            checks = checks + 1;
            if (!c) begin
                errors = errors + 1; hist_add(m);
                if (errors <= errlim) $display("TB_P10_CAM_STREAM[%0s/%0s] MISMATCH @%0d: %0s", TAG, CTAG, cycle, m);
            end
        end
    endtask
    task chkv(input c, input [8*120-1:0] m, input integer v1, input integer v2);
        begin
            checks = checks + 1;
            if (!c) begin
                errors = errors + 1; hist_add(m);
                if (errors <= errlim) $display("TB_P10_CAM_STREAM[%0s/%0s] MISMATCH @%0d: %0s (got %0d, exp %0d)", TAG, CTAG, cycle, m, v1, v2);
            end
        end
    endtask
    integer note_kind [0:15];
    task note(input integer kind, input [8*120-1:0] m, input integer v1, input integer v2);
        begin
            notes = notes + 1;
            note_kind[kind] = note_kind[kind] + 1;
            if (note_kind[kind] <= 2) $display("TB_P10_CAM_STREAM[%0s/%0s] NOTE%0d @%0d: %0s (%0d, %0d)", TAG, CTAG, kind, cycle, m, v1, v2);
        end
    endtask

    reg [255:0] expmem [0:MAXPAT*BEATS-1];
    reg [255:0] ddr    [0:RBEATS-1];
    localparam [255:0] POISON = 256'hDEADBEEF_FEEDFACE_0BADF00D_C0DEC0DE_DEADBEEF_FEEDFACE_0BADF00D_C0DEC0DE;

    // per frame (camera side)
    integer fr = 0;
    integer fr_pat [0:NFR-1];
    integer fr_acc [0:NFR-1];
    integer fr_off [0:NFR-1];
    integer fr_seqo [0:NFR-1];
    integer fr_cons [0:NFR-1];
    integer fr_vs_t [0:NFR-1];
    integer fr_fs_cnt [0:NFR-1];
    integer fr_fs_t [0:NFR-1];
    integer fr_eof_cnt [0:NFR-1];
    integer fr_eof_t [0:NFR-1];
    integer fr_lastpix_t [0:NFR-1];
    integer fr_pixin [0:NFR-1];
    reg [31:0] fr_base_s [0:NFR-1];
    reg [31:0] fr_free_s [0:NFR-1];
    integer fr_samp_ok [0:NFR-1];
    integer fr_dma_done [0:NFR-1];          // beats written by the DMA model for the frame
    integer fr_wr_off [0:NFR-1];            // ring offset the DMA model used
    integer fr_consumed [0:NFR-1];
    integer fr_aidx [0:NFR-1];              // accepted index (0 based) since reset
    integer prof_frames [0:15];

    // descriptor queue: accepted frames in the order of frame_start (value = frame ordinal)
    integer dq [0:NFR-1];
    integer dq_n = 0;       // pushed
    integer dq_h = 0;       // frame currently written by the DMA model
    integer dma_beat = 0;   // beats of the frame being written
    integer dma_total = 0;
    integer pix_total = 0;
    integer occ_max = 0;
    integer cur_fr = 0;

    integer stall_left = 0, stall_beat = -1, stall_cyc = 0;
    reg     stall_started = 1'b0;
    integer sink_mode = 2, burst_left = 0;
    reg     ack_now = 1'b0;
    reg [31:0] ack_now_len = 32'd0;
    integer rst_cnt = 8, rst_dma_cnt = 8;
    integer drops = 0;
    reg     ovf_exp = 1'b0;
    reg     org_known = 1'b0;
    integer org = 0;
    integer acc_ord = 0;
    integer acc_cnt = 0, rel_cnt = 0;     // accepted frames since reset (counted at the start of the frame), frames released by ACK
    reg     tail_policy = 1'b0;           // learned: the design counts the skipped ring tail as used until an ACK covers it
    integer cur_acc = 0;

    integer pp, hb, vsw, nvbp, nvfp, pre;
    task set_prof(input integer prof);
        integer h0;
        begin
            h0 = (W * 37) / 128;
            if (h0 < 4) h0 = 4;
            nvbp = (H >= 360) ? 25 : 2;
            nvfp = (H >= 360) ? 5 : 1;
            pp = 1; hb = h0; vsw = 4; pre = 8;
            case (prof)
                0: begin pp = 3;  hb = 12;      vsw = 2; nvbp = 1; nvfp = 1; pre = 8;  end
                1: begin pp = 1;  hb = h0;      vsw = 4;                    pre = 8;  end
                2: begin pp = 1;  hb = 0;       vsw = 4; nvbp = 0; nvfp = 0; pre = 24; end
                3: begin pp = 2;  hb = 2 * h0;  vsw = 1;                    pre = 8;  end
                4: begin pp = 1;  hb = h0;      vsw = 1 + ({29'd0, rng[5:3]} % 6);   pre = 8; nvbp = {30'd0, rng[9:8]} % 3; nvfp = 0; end
                5: begin pp = 1;  hb = h0;      vsw = 1; nvbp = 0; nvfp = 0; pre = 20; end
                6: begin pp = 1;  hb = h0;      vsw = 2 * (W + h0); nvbp = 1; nvfp = 1; pre = 8; end
                7: begin pp = 16; hb = 16;      vsw = 2; nvbp = 1; nvfp = 1; pre = 8;  end
                default: begin end
            endcase
        end
    endtask

    task cyc(input v, input d, input [15:0] p);
        begin
            @(posedge cclk);
            #1;
            rng = xs32(rng);
            vs     = v;
            de     = d;
            rgb565 = d ? p : rng[15:0];
            ack_valid = ack_now;
            ack_len   = ack_now ? ack_now_len : {rng[7:0], rng[23:8], rng[31:24]};
            ack_now = 1'b0;
            if (rst_cnt > 0) begin cmos_rst_n = 1'b0; rst_cnt = rst_cnt - 1; end else cmos_rst_n = 1'b1;
            if (rst_dma_cnt > 0) begin dma_rst_req = 1'b0; rst_dma_cnt = rst_dma_cnt - 1; end else dma_rst_req = 1'b1;
        end
    endtask
    task idle(input integer n);
        integer k;
        begin
            for (k = 0; k < n; k = k + 1) cyc(1'b0, 1'b0, 16'd0);
        end
    endtask

    // ---------------------------------------------------------------- camera domain monitor
    reg vs_p = 1'b0, fs_p = 1'b0, eof_p = 1'b0;
    integer samp_cd = -1;
    reg vs_s, de_s, rst_s;
    integer f, occ;
    reg xseen = 1'b0;
    always @(posedge cclk) begin
        cycle = cycle + 1;
        if (cycle > MAXCYC) begin
            $display("TB_P10_CAM_STREAM[%0s/%0s]: FAIL watchdog (cycle %0d)", TAG, CTAG, cycle);
            $fatal(1, "watchdog");
        end
        rst_s = cmos_rst_n;
        vs_s = vs; de_s = de; f = cur_fr;
        if (rst_s) begin
            if (cycle > 40 && !xseen && ((^{frame_start, frame_eof, overflow, cam_stall, busy}) === 1'bx)) begin
                xseen = 1'b1; chk(1'b0, "X/Z on a camera-domain control output after reset");
            end
            if (vs_s && !vs_p && f > 0) fr_vs_t[f] = cycle;
            if (de_s && f > 0) begin
                fr_pixin[f] = fr_pixin[f] + 1;
                if (fr_acc[f] == 1) pix_total = pix_total + 1;      // pixels of a dropped frame never become beats
                if (fr_pixin[f] == NPIX) fr_lastpix_t[f] = cycle;
                occ = (pix_total >> 4) - dma_total;
                if (occ > occ_max) occ_max = occ;
            end
            if (frame_start === 1'b1 && !fs_p && f > 0) begin
                fr_fs_cnt[f] = fr_fs_cnt[f] + 1;
                if (fr_fs_cnt[f] == 1) begin fr_fs_t[f] = cycle; samp_cd = 12; end
            end
            if (frame_eof === 1'b1 && !eof_p && f > 0) begin
                fr_eof_cnt[f] = fr_eof_cnt[f] + 1;
                if (fr_eof_cnt[f] == 1) fr_eof_t[f] = cycle;
            end
            if (samp_cd > 0) samp_cd = samp_cd - 1;
            if (samp_cd == 0 && f > 0) begin
                fr_base_s[f] = frame_base; fr_free_s[f] = free_bytes; fr_samp_ok[f] = 1;
                // learn whether the design counts the skipped ring tail as used (wrap gap policy) from free_bytes after a wrap
                if (cur_acc != 0 && acc_cnt > NSLOT && TAIL != 0) begin
                    if (free_bytes === (RING - (acc_cnt - rel_cnt) * FBYTES - TAIL)) tail_policy = 1'b1;
                    else if (free_bytes === (RING - (acc_cnt - rel_cnt) * FBYTES)) tail_policy = 1'b0;
                end
                // the firmware programs the ODMA descriptor from frame_base
                dq[dq_n] = f; dq_n = dq_n + 1;
                samp_cd = -1;
            end
        end
        vs_p = vs_s; fs_p = (frame_start === 1'b1); eof_p = (frame_eof === 1'b1);
    end

    // ---------------------------------------------------------------- DMA / DDR write model (own, with back-pressure)
    reg nready, hs, hold_pend = 1'b0, xseen_d = 1'b0;
    reg [255:0] hold_data = 256'd0;
    integer woff, fdx, wi;
    reg ff_seen_any = 1'b0;
    always @(posedge dclk) begin
        dcycle = dcycle + 1;
        if (dma_rst_n) begin
            if (dcycle > 40 && !xseen_d && ((^{odma_st_valid, fifo_full, fifo_empty}) === 1'bx)) begin
                xseen_d = 1'b1; chk(1'b0, "X/Z on odma_st_valid / fifo flags after reset");
            end
            if (hold_pend) begin
                chk(odma_st_valid === 1'b1, "odma_st_valid dropped while !odma_st_ready");
                chk(odma_st_data === hold_data, "odma_st_data changed while !odma_st_ready");
            end
            hold_pend = (odma_st_valid === 1'b1) && !odma_st_ready;
            hold_data = odma_st_data;
            if (fifo_full === 1'b1) ff_seen_any = 1'b1;
            hs = (odma_st_valid === 1'b1) && odma_st_ready;
            if (hs) begin
                dma_total = dma_total + 1;
                if (dq_h >= dq_n) begin
                    chk(1'b0, "DMA beat arrived with no frame descriptor (beat of an unreserved frame or before frame_start)");
                end else begin
                    fdx = dq[dq_h];
                    woff = (fr_base_s[fdx] - RING_BASE) + 32 * dma_beat;
                    checks = checks + 1;
                    if (woff < 0 || woff + 32 > RING || (fr_base_s[fdx] & 31) != 0) begin
                        errors = errors + 1; hist_add("DMA write outside the ring or unaligned (per beat)");
                        if (errors <= errlim) $display("TB_P10_CAM_STREAM[%0s/%0s] MISMATCH @%0d: frame %0d beat %0d would be written at ring offset %0d (outside the %0d B ring or unaligned)",
                                                   TAG, CTAG, cycle, fdx, dma_beat, woff, RING);
                    end else begin
                        ddr[woff >> 5] = odma_st_data;
                    end
                    fr_wr_off[fdx] = fr_base_s[fdx] - RING_BASE;
                    dma_beat = dma_beat + 1;
                    if (dma_beat == BEATS) begin
                        fr_dma_done[fdx] = BEATS;
                        dma_beat = 0; dq_h = dq_h + 1;
                    end
                    if (stall_beat > 0 && !stall_started && dma_beat == stall_beat && stall_cyc > 0) begin
                        stall_started = 1'b1; stall_left = stall_cyc;
                    end
                end
            end
        end else begin
            hold_pend = 1'b0;
        end
        rng2 = xs32(rng2);
        if (stall_left > 0) begin
            nready = 1'b0; stall_left = stall_left - 1;
        end else begin
            case (sink_mode)
                0: nready = 1'b1;
                1: nready = rng2[11];
                default: begin
                    if (burst_left > 0) begin nready = 1'b0; burst_left = burst_left - 1; end
                    else begin
                        nready = 1'b1;
                        if (rng2[18:15] == 4'd0 && SINKB > 0) burst_left = 1 + ({19'd0, rng2[31:19]} % SINKB);
                    end
                end
            endcase
        end
        odma_st_ready <= nready;
    end

    // ---------------------------------------------------------------- consumer (firmware model)
    integer cb, cmis, cpat, coff;
    task consume_frame(input integer fx);
        begin
            cpat = fr_pat[fx]; coff = fr_wr_off[fx];
            chkv(fr_dma_done[fx] == BEATS, "consumer: the DMA model finished the whole frame before the ACK", fr_dma_done[fx], BEATS);
            cmis = 0;
            for (cb = 0; cb < BEATS; cb = cb + 1) begin
                checks = checks + 1;
                if (ddr[(coff >> 5) + cb] !== expmem[cpat * BEATS + cb]) begin
                    errors = errors + 1; hist_add("DDR content of a consumed frame differs from the reference (per beat)"); cmis = cmis + 1;
                    if (cmis == 1) $display("TB_P10_CAM_STREAM[%0s/%0s] MISMATCH @%0d: frame %0d (pat %0d, ring offset %0d) beat %0d in DDR %h expected %h",
                                            TAG, CTAG, cycle, fx, cpat, coff, cb, ddr[(coff >> 5) + cb], expmem[cpat * BEATS + cb]);
                end
            end
            if (cmis > 0 && errors > 60) $display("TB_P10_CAM_STREAM[%0s/%0s] frame %0d: %0d of %0d beats differ in the DDR model", TAG, CTAG, fx, cmis, BEATS);
            fr_consumed[fx] = 1;
        end
    endtask

    // outstanding (accepted, consumed-or-not, not yet ACKed) frames in order
    integer out_q [0:NFR-1];
    integer out_h = 0, out_t = 0;
    // ACK bytes of one frame: a design that counts the skipped ring tail as used wants it in the ACK of the frame at slot 0 of a later lap
    function integer ack_bytes_of(input integer fx);
        begin
            ack_bytes_of = FBYTES + ((tail_policy && TAIL != 0 && fr_aidx[fx] >= NSLOT && (fr_aidx[fx] % NSLOT) == 0) ? TAIL : 0);
        end
    endfunction
    task ack_pulse(input integer fx);     // one ACK for frame fx in an idle camera clock
        begin
            ack_now = 1'b1; ack_now_len = ack_bytes_of(fx);
            cyc(1'b0, 1'b0, 16'd0);
        end
    endtask
    task consume_and_ack_oldest(input integer give_pulse);
        integer fx;
        begin
            if (out_h < out_t) begin
                fx = out_q[out_h]; out_h = out_h + 1;
                consume_frame(fx);
                rel_cnt = rel_cnt + 1;
                if (give_pulse != 0) ack_pulse(fx);
                else ack_now_len = ack_now_len + ack_bytes_of(fx);
            end
        end
    endtask

    // ---------------------------------------------------------------- frame step
    integer pend2 = 0;          // frames of consume mode 2 waiting for the next frame
    integer wt;
    task do_frame(input integer pat, input integer prof, input integer accept, input integer base_off, input integer seq_ord,
                  input integer consume, input integer hic_beat, input integer hic_cyc);
        integer x, y, i, k, l, hbx, need_ack;
        reg [15:0] pxv;
        begin
            fr = fr + 1;
            if (fr >= NFR) begin $display("TB_P10_CAM_STREAM[%0s/%0s]: FAIL too many frames", TAG, CTAG); $fatal(1, "nfr"); end
            cur_fr = fr;
            fr_pat[fr] = pat; fr_acc[fr] = accept; fr_off[fr] = base_off; fr_seqo[fr] = seq_ord; fr_cons[fr] = consume;
            fr_vs_t[fr] = 0; fr_fs_cnt[fr] = 0; fr_fs_t[fr] = 0; fr_eof_cnt[fr] = 0; fr_eof_t[fr] = 0; fr_lastpix_t[fr] = 0;
            fr_pixin[fr] = 0; fr_samp_ok[fr] = 0; fr_dma_done[fr] = 0; fr_wr_off[fr] = 0; fr_consumed[fr] = 0;
            fr_aidx[fr] = acc_cnt; cur_acc = accept; if (accept == 1) acc_cnt = acc_cnt + 1;
            if (prof >= 0 && prof < 16) prof_frames[prof] = prof_frames[prof] + 1;
            // DMA hiccup: stalled for at most 70 % of the FIFO depth worth of camera time
            stall_beat = hic_beat; stall_cyc = hic_cyc; stall_started = 1'b0;
            if (stall_cyc > c2d((DEPTH * 7 / 10) * 16)) stall_cyc = c2d((DEPTH * 7 / 10) * 16);
            set_prof(prof);
            idle(pre);
            for (k = 0; k < vsw; k = k + 1) cyc(1'b1, 1'b0, 16'd0);
            for (l = 0; l < nvbp; l = l + 1) idle(W + hb);
            if (nvbp == 0) idle(2);
            i = 0;
            for (y = 0; y < H; y = y + 1) begin
                for (x = 0; x < W; x = x + 1) begin
                    if (prof == 4) begin
                        rng = xs32(rng);
                        if (rng[7:5] == 3'd0) idle(1 + {30'd0, rng[9:8]});
                    end
                    // consumer mode 2: the previous frame is taken and ACKed while this frame is being received
                    if (i == 2 * W && pend2 > 0) begin
                        ack_now = 1'b1; ack_now_len = 0;
                        for (k = 0; k < pend2; k = k + 1) consume_and_ack_oldest(0);
                        pend2 = 0;
                    end
                    pxv = expmem[pat * BEATS + (i >> 4)][((i & 15) * 16) +: 16];
                    cyc(1'b0, 1'b1, pxv);
                    for (k = 1; k < pp; k = k + 1) cyc(1'b0, 1'b0, 16'd0);
                    i = i + 1;
                end
                if (prof == 4) begin rng = xs32(rng); hbx = {25'd0, rng[10:4]} % (W + 1); end else hbx = hb;
                if (hbx > 0 && y != H - 1) idle(hbx);
            end
            for (l = 0; l < nvfp; l = l + 1) idle(W + hb);
            idle(300);
            // wait for the DMA model to take every beat of an accepted frame
            if (accept == 1) begin
                wt = 0;
                while (wt < 12000 + d2c(stall_cyc) && fr_dma_done[fr] != BEATS) begin idle(25); wt = wt + 25; end
            end else idle(200);
            idle(60);
            $display("TB_P10_CAM_STREAM[%0s/%0s] FRAME %0d pat=%0d prof=%0d accept=%0d consume=%0d: pixels in %0d, DMA beats %0d, fs=%0d eof=%0d base_off=%0d seq=%0d, occupancy max %0d",
                     TAG, CTAG, fr, pat, prof, accept, consume, fr_pixin[fr], fr_dma_done[fr], fr_fs_cnt[fr], fr_eof_cnt[fr],
                     ((fr_samp_ok[fr] != 0) ? fr_base_s[fr] - RING_BASE : -1), frame_seq, occ_max);
            // ---- frame level checks
            chkv(fr_pixin[fr] == NPIX, "source delivered the whole frame (tb)", fr_pixin[fr], NPIX);
            if (accept == 1) begin
                acc_ord = acc_ord + 1;
                chkv(fr_fs_cnt[fr] == 1, "exactly one frame_start edge per accepted frame", fr_fs_cnt[fr], 1);
                chkv(fr_eof_cnt[fr] == 1, "exactly one frame_eof rising edge per accepted frame", fr_eof_cnt[fr], 1);
                if (fr_eof_cnt[fr] >= 1) begin
                    chkv(fr_eof_t[fr] >= fr_lastpix_t[fr], "frame_eof not before the last pixel", fr_eof_t[fr] - fr_lastpix_t[fr], 0);
                    chkv(fr_eof_t[fr] - fr_lastpix_t[fr] <= 600, "frame_eof within 600 clocks of the last pixel", fr_eof_t[fr] - fr_lastpix_t[fr], 600);
                end
                chk(fr_samp_ok[fr] == 1, "frame_start sample taken");
                chkv(fr_base_s[fr] === (RING_BASE + base_off), "frame_base = ring_base + slot offset (wrap to ring start, no straddle)",
                     fr_base_s[fr] - RING_BASE, base_off);
                chkv(fr_base_s[fr] + FBYTES <= RING_BASE + RING, "frame lies inside the ring", fr_base_s[fr] - RING_BASE + FBYTES, RING);
                chkv(fr_dma_done[fr] == BEATS, "DMA model received every beat of the frame", fr_dma_done[fr], BEATS);
                if (!org_known) begin
                    org = frame_seq - (seq_ord - 1);
                    org_known = 1'b1;
                    chkv(org == 0 || org == 1, "first frame_seq after reset is 0 or 1", frame_seq, 1);
                end else begin
                    chkv(frame_seq >= org + seq_ord - 1 && frame_seq <= org + seq_ord - 1 + drops,
                         "frame_seq advances by one per accepted frame", frame_seq, org + seq_ord - 1);
                end
                // consumer handling
                out_q[out_t] = fr; out_t = out_t + 1;
                if (consume == 1) begin
                    consume_and_ack_oldest(1);
                    idle(60);
                end else if (consume == 2) pend2 = pend2 + 1;
            end else begin
                drops = drops + 1;
                ovf_exp = 1'b1;
                chkv(fr_dma_done[fr] == 0 && dq_h == dq_n, "dropped frame: no beat reaches the DMA model", fr_dma_done[fr], 0);
                chkv(overflow === 1'b1, "overflow flag set after the VS that found the ring full", {31'd0, overflow}, 1);
            end
            chkv(overflow === ovf_exp, "overflow flag follows the plan (sticky until reset)", {31'd0, overflow}, {31'd0, ovf_exp});
        end
    endtask

    task do_ackall(input integer gap);
        begin
            if (pend2 > 0) pend2 = 0;       // frames of mode 2 are taken here too
            while (out_h < out_t) begin
                consume_and_ack_oldest(1);
                idle(gap);
            end
            idle(100);
            chkv(free_bytes === RING[31:0], "after ACKALL: free_bytes == RING_SIZE", free_bytes, RING);
        end
    endtask

    task do_reset;
        integer rc, ii;
        begin
            rc = 4 + d2c(6);
            rst_cnt = rc; rst_dma_cnt = rc + 3;
            idle(rc + 12 + d2c(10));
            for (ii = 0; ii < RBEATS; ii = ii + 1) ddr[ii] = POISON;
            dq_n = 0; dq_h = 0; dma_beat = 0; out_h = 0; out_t = 0; pend2 = 0; drops = 0; org_known = 1'b0;
            ovf_exp = 1'b0; acc_ord = 0; acc_cnt = 0; rel_cnt = 0;
        end
    endtask

    // ---------------------------------------------------------------- script interpreter
    integer fd, nr, nrow, hdr_w, hdr_h, hdr_ring, hdr_nslot, hdr_npat, hdr_rows, hdr_ver;
    integer o, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15;
    reg [8*16-1:0] hdr_tag;
    string vecdir, planfile, beatfile;
    reg finish_plan;
    integer i0, hic_b, hic_c;
    initial begin
        for (i0 = 0; i0 < 16; i0 = i0 + 1) begin prof_frames[i0] = 0; note_kind[i0] = 0; end
        for (i0 = 0; i0 < NFR; i0 = i0 + 1) begin
            fr_dma_done[i0] = 0; fr_wr_off[i0] = 0; fr_consumed[i0] = 0; fr_base_s[i0] = 32'd0; fr_free_s[i0] = 32'd0;
            fr_fs_cnt[i0] = 0; fr_eof_cnt[i0] = 0; fr_pixin[i0] = 0; fr_samp_ok[i0] = 0; fr_pat[i0] = 0;
        end
        for (i0 = 0; i0 < RBEATS; i0 = i0 + 1) ddr[i0] = POISON;
        pfx = {"TB_P10_CAM_STREAM[", TAG, "/", CTAG, "]"};
        if ($test$plusargs("ALLERR")) errlim = 1000000000;
        if (!$value$plusargs("VEC=%s", vecdir)) begin
            $display("TB_P10_CAM_STREAM[%0s/%0s]: FAIL missing +VEC=<dir>", TAG, CTAG);
            $fatal(1, "no VEC");
        end
        planfile = $sformatf("%0s/splan_%0s.txt", vecdir, TAG);
        beatfile = $sformatf("%0s/beats_%0s.hex", vecdir, TAG);
        fd = $fopen(planfile, "r");
        if (fd == 0) begin
            $display("TB_P10_CAM_STREAM[%0s/%0s]: FAIL cannot open %0s", TAG, CTAG, planfile);
            $fatal(1, "no plan");
        end
        nr = $fscanf(fd, "%s %d %d %d %d %d %d %d\n", hdr_tag, hdr_ver, hdr_w, hdr_h, hdr_ring, hdr_nslot, hdr_npat, hdr_rows);
        if (nr != 8 || hdr_ver != 1 || hdr_w != W || hdr_h != H || hdr_ring != RING || hdr_nslot != NSLOT || hdr_npat > MAXPAT) begin
            $display("TB_P10_CAM_STREAM[%0s/%0s]: FAIL plan header mismatch (nr=%0d ver=%0d W=%0d H=%0d RING=%0d NSLOT=%0d NPAT=%0d)",
                     TAG, CTAG, nr, hdr_ver, hdr_w, hdr_h, hdr_ring, hdr_nslot, hdr_npat);
            $fatal(1, "plan header");
        end
        $readmemh(beatfile, expmem, 0, hdr_npat * BEATS - 1);
        if ((^expmem[0]) === 1'bx || (^expmem[hdr_npat * BEATS - 1]) === 1'bx) begin
            $display("TB_P10_CAM_STREAM[%0s/%0s]: FAIL beat file %0s not loaded", TAG, CTAG, beatfile);
            $fatal(1, "no beats");
        end
        $display("TB_P10_CAM_STREAM[%0s/%0s]: geometry W=%0d H=%0d frame=%0d B beats=%0d ring=%0d nslot=%0d, FIFO depth %0d, cam half period %0d ps, dma half period %0d ps, plan %0d steps, %0d patterns",
                 TAG, CTAG, W, H, FBYTES, BEATS, RING, NSLOT, DEPTH, CAM_HALF, DMA_HALF, hdr_rows, hdr_npat);
        idle(16 + d2c(8));
        finish_plan = 1'b0;
        nrow = 0;
        while (!finish_plan) begin
            nr = $fscanf(fd, "%d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d\n", o, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15);
            if (nr != 16) begin
                $display("TB_P10_CAM_STREAM[%0s/%0s]: FAIL plan row %0d unreadable (nr=%0d)", TAG, CTAG, nrow, nr);
                $fatal(1, "plan row");
            end
            nrow = nrow + 1;
            case (o)
                1: do_frame(a1, a2, a3, a4, a5, a6, a7, a8);
                2: do_ackall(a1);
                3: finish_plan = 1'b1;
                4: do_reset;
                5: $display("TB_P10_CAM_STREAM[%0s/%0s] ---- scenario %0d (checks so far %0d, errors %0d)", TAG, CTAG, a1, checks, errors);
                default: begin $display("TB_P10_CAM_STREAM[%0s/%0s]: FAIL unknown plan op %0d", TAG, CTAG, o); $fatal(1, "op"); end
            endcase
        end
        idle(100);
        chkv(fifo_empty === 1'b1, "end: FIFO empty", {31'd0, fifo_empty}, 1);
        chkv(odma_st_valid === 1'b0, "end: no beat pending", {31'd0, odma_st_valid}, 0);
        // the estimate (camera pixels / 16 minus beats taken by the DMA model) is exact only when no pixel is lost: it is judged
        // only when every frame so far was bit exact; fifo_full (never asserted) is the check that holds in every case
        if (errors == 0) chkv(occ_max <= DEPTH + 8, "estimated FIFO occupancy never above the FIFO depth (T-05)", occ_max, DEPTH);
        chkv(!ff_seen_any, "fifo_full never asserted (camera ring does not exceed the FIFO)", {31'd0, ff_seen_any}, 0);
        $display("TB_P10_CAM_STREAM[%0s/%0s] coverage: frames per profile SLOW3=%0d FAST=%0d ZERO=%0d DVP2=%0d RAND=%0d, frames=%0d, camera pixels %0d, DMA beats %0d, estimated FIFO occupancy max %0d of %0d (valid only without pixel loss: errors=%0d), camera clocks %0d, dma clocks %0d",
                 TAG, CTAG, prof_frames[0], prof_frames[1], prof_frames[2], prof_frames[3], prof_frames[4], fr, pix_total, dma_total, occ_max, DEPTH, errors, cycle, dcycle);
        if (errors == 0) begin
            $display("TB_P10_CAM_STREAM[%0s/%0s]: PASS checks=%0d errors=0 notes=%0d", TAG, CTAG, checks, notes);
            $finish;
        end else begin
            hist_print;
            $display("TB_P10_CAM_STREAM[%0s/%0s]: FAIL checks=%0d errors=%0d notes=%0d", TAG, CTAG, checks, errors, notes);
            $fatal(1, "FAIL");
        end
    end
endmodule
