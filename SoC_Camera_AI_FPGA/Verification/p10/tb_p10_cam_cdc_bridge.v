// Independent DV testbench of eits_p10_cam_cdc_bridge (camera ring writer + 512 x 256 async FIFO), Verification Plan
// VM-11 (bridge) and VM-12 (never-stopping camera, five frames wrap the ring, FIFO async 84/100 MHz with skewed phases).
// Written from Spec v2.4 (ICD D.7, T-05, T-06, T-08, section 7.4 CDC table), INTERFACE.md 4.20/4.22 and the plan rows only.
//
//  * Two unrelated clocks: cmos_pclk (HALF ps CAM_HALF, first edge delayed CAM_PH) and dma_clk (DMA_HALF, DMA_PH).
//    The runner sweeps 84/100 MHz skewed, equal frequency with several phases, a slow and a fast camera, unrelated
//    (non-rational looking) periods.
//  * Script driven (bplan_<geom>.txt from p10_cam_ref.py): ring policy, expected frame_base/seq/free/overflow come from the
//    Python reference; the camera model (profiles SLOW3 FAST ZERO DVP2 RAND TIGHT LONGVS SLOW16, never looks at
//    cam_stall) and the DMA-side sink (always / 50 % / bursts / forced stall windows) are this file's own.
//  * Beats are compared with beats_<geom>.hex at the DMA side (odma_st_*); the source pixels are unpacked from the same
//    file.  Valid/ready hold rule on odma_st_*; X check on the data; fifo_empty/fifo_full flags after settling; FIFO
//    capacity (>= 2**FIFO_AW beats absorbed with the DMA stalled, fifo_full not early and not late), overrun without
//    corruption/duplication/reorder, recovery on the next frame; resets of both domains with skewed releases.
//  * Single-domain resets are not part of the verdict: INTERFACE.md section 5 only defines one synchronous reset per
//    module; the P10 top releases both domain resets from one asynchronous source (see the V2 line bridge).
//
//  * ACK policy at the ring end: the script ACKs whole frames.  The spec leaves open whether the bytes left at the end of the ring are
//    counted as used until an ACK covers them ("wrap gap" design) or not (slot design).  The testbench learns it from free_bytes after the
//    first wrap (model value minus the ring tail = the design counts the gap) and then adds the gap to the ACK of every frame at slot 0 of
//    a later lap; both designs pass, a design that leaks the gap does not.
// Verdict line: "TB_P10_CAM_CDC[<geom>/<clock tag>]: PASS checks=N errors=0 notes=K" or FAIL (+ non-zero exit).
// Plusargs: +VEC=<dir with bplan_<geom>.txt and beats_<geom>.hex>.  Parameters: TAG CTAG W H RING MAXPAT CAM_HALF DMA_HALF
// CAM_PH DMA_PH FIFO_AW RING_BASE.
// (The RTL bodies were opened only after the first complete runs, to localise failures; the RTL author's testbenches were never read.)
`timescale 1ps/1ps
module tb_p10_cam_cdc_bridge;
    parameter TAG  = "ga";
    parameter CTAG = "84_100";
    parameter integer W      = 32;
    parameter integer H      = 28;
    parameter integer RING   = 8192;
    parameter integer MAXPAT = 130;
    parameter integer CAM_HALF = 5952;     // 84 MHz
    parameter integer DMA_HALF = 5000;     // 100 MHz
    parameter integer CAM_PH   = 0;
    parameter integer DMA_PH   = 3100;
    parameter integer FIFO_AW  = 9;
    parameter integer MAXCYC   = 400000000;
    parameter integer SEEDV    = 32'h5EED1234;
    parameter [31:0] RING_BASE = 32'h2000_0000;

    localparam integer NPIX   = W * H;
    localparam integer BEATS  = NPIX / 16;
    localparam integer FBYTES = NPIX * 2;
    localparam integer NSLOT  = RING / FBYTES;
    localparam integer DEPTH  = 1 << FIFO_AW;
    localparam integer TAIL   = RING - NSLOT * FBYTES;
    localparam integer NFR    = 400;
    localparam integer LZMAX  = 4096;

    // ---------------------------------------------------------------- DUT
    reg         cclk = 1'b0, dclk = 1'b0;
    reg         cmos_rst_n = 1'b0, dma_rst_n = 1'b0;
    reg         dma_rst_req = 1'b0;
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
    // the DMA domain reset changes 1 ps after a dma_clk edge (race free), request set by the stimulus thread
    always @(posedge dclk) begin #1; dma_rst_n = dma_rst_req; end

    // ---------------------------------------------------------------- bookkeeping
    integer checks = 0, errors = 0, notes = 0;
    string pfx;
    integer errlim = 60;      // MISMATCH lines printed (+ALLERR lifts the limit; diagnostics only, never changes a verdict)
    integer cycle = 0;      // camera clocks
    integer dcycle = 0;     // dma clocks
    reg [31:0] rng = SEEDV;
    reg [31:0] rng2 = 32'hC0FFEE11;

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

    reg     tail_policy = 1'b0;     // learned: the design counts the skipped ring tail as used until an ACK covers it
    integer cur_exp_free = -1, cur_exp_alt = -1;
    // ACK length of a script field: a negative field -(nbytes + (k << 24)) marks k released frames at slot 0 of a later lap; a design
    // that counts the skipped tail as used (learned from free_bytes at the first wrap) gets k*TAIL more bytes
    function integer ack_eff(input integer fld);
        integer av, ak, an;
        begin
            if (fld < 0) begin
                av = -fld; ak = av >> 24; an = av & 32'h00FFFFFF;
                ack_eff = an + (tail_policy ? ak * TAIL : 0);
            end else ack_eff = fld;
        end
    endfunction

    task chk(input c, input [8*120-1:0] m);
        begin
            checks = checks + 1;
            if (!c) begin
                errors = errors + 1; hist_add(m);
                if (errors <= errlim) $display("TB_P10_CAM_CDC[%0s/%0s] MISMATCH @%0d: %0s", TAG, CTAG, cycle, m);
            end
        end
    endtask

    task chkv(input c, input [8*120-1:0] m, input integer v1, input integer v2);
        begin
            checks = checks + 1;
            if (!c) begin
                errors = errors + 1; hist_add(m);
                if (errors <= errlim) $display("TB_P10_CAM_CDC[%0s/%0s] MISMATCH @%0d: %0s (got %0d, exp %0d)", TAG, CTAG, cycle, m, v1, v2);
            end
        end
    endtask

    integer note_kind [0:15];
    task note(input integer kind, input [8*120-1:0] m, input integer v1, input integer v2);
        begin
            notes = notes + 1;
            note_kind[kind] = note_kind[kind] + 1;
            if (note_kind[kind] <= 2) $display("TB_P10_CAM_CDC[%0s/%0s] NOTE%0d @%0d: %0s (%0d, %0d)", TAG, CTAG, kind, cycle, m, v1, v2);
        end
    endtask

    reg [255:0] expmem [0:MAXPAT*BEATS-1];

    integer fr = 0, cur_fr = 0;
    integer fr_pat   [0:NFR-1];
    integer fr_mode  [0:NFR-1];
    integer fr_rx    [0:NFR-1];
    integer fr_bad   [0:NFR-1];
    integer fr_firstbad [0:NFR-1];
    integer fr_pixin [0:NFR-1];
    integer fr_vs_cnt [0:NFR-1];
    integer fr_vs_t  [0:NFR-1];
    integer fr_fs_cnt [0:NFR-1];
    integer fr_fs_t  [0:NFR-1];
    integer fr_eof_cnt [0:NFR-1];
    integer fr_eof_t [0:NFR-1];
    integer fr_lastpix_t [0:NFR-1];
    integer fr_busy_seen [0:NFR-1];
    integer fr_samp_ok [0:NFR-1];
    integer fr_ff_seen [0:NFR-1];
    reg [31:0] fr_base_s [0:NFR-1];
    reg [31:0] fr_free_s [0:NFR-1];
    reg        fr_ovf_s [0:NFR-1];
    integer prof_frames [0:15];

    integer cur_stall_beat = -1, cur_stall_cycles = 0;
    integer stall_left = 0;
    reg     stall_started = 1'b0;
    reg     ff_in_stall = 1'b0;
    integer sink_mode = 0, sink_maxb = 0;
    integer burst_left = 0;
    reg     ack_now = 1'b0;
    reg [31:0] ack_now_len = 32'd0;
    integer rst_cnt = 8, rst_dma_cnt = 8;
    integer drops = 0;
    reg     org_known = 1'b0;
    integer org = 0;
    reg [255:0] lz_data [0:LZMAX-1];
    integer lz_n = 0;
    integer ff_probe_cd = -1, ff_probe_kind = 0, ff_probe_early = -1, ff_probe_late = -1;

    // camera monitor state
    reg vs_p = 1'b0, fs_p = 1'b0, eof_p = 1'b0;
    integer samp_cd = -1;
    integer rst_low_c = 0, rst_low_d = 0;
    reg xseen = 1'b0, xseen_d = 1'b0;
    integer eof_hi_cycles = 0;
    reg eof_w_noted = 1'b0;
    // dma monitor state
    reg obs_en = 1'b0;
    integer obs_n = 0, obs_v = 0;
    reg hold_pend = 1'b0;
    reg [255:0] hold_data = 256'd0;

    // ---------------------------------------------------------------- camera timing profiles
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

    // dma clocks -> camera clocks (rounded up)
    function integer d2c(input integer n);
        d2c = (n * DMA_HALF + CAM_HALF - 1) / CAM_HALF;
    endfunction

    // ---------------------------------------------------------------- camera clock primitive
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
    reg vs_s, de_s, rst_s;
    integer f;
    always @(posedge cclk) begin
        cycle = cycle + 1;
        if (cycle > MAXCYC) begin
            $display("TB_P10_CAM_CDC[%0s/%0s]: FAIL watchdog (cycle %0d)", TAG, CTAG, cycle);
            $fatal(1, "watchdog");
        end
        rst_s = cmos_rst_n;
        vs_s  = vs;
        de_s  = de;
        f     = cur_fr;
        if (!rst_s) begin
            rst_low_c = rst_low_c + 1;
            org_known = 1'b0; drops = 0;
            if (rst_low_c >= 3) chk(frame_start === 1'b0, "frame_start must be 0 while the camera domain is in reset");
        end else begin
            rst_low_c = 0;
            if (cycle > 40 && !xseen && ((^{frame_start, frame_eof, overflow, cam_stall, busy}) === 1'bx)) begin
                xseen = 1'b1;
                chk(1'b0, "X/Z on a camera-domain control output after reset");
            end
            if (vs_s && !vs_p && f > 0) begin
                fr_vs_cnt[f] = fr_vs_cnt[f] + 1;
                fr_vs_t[f] = cycle;
                if (fr_mode[f] == 0) samp_cd = 14;
            end
            if (de_s && f > 0) begin
                fr_pixin[f] = fr_pixin[f] + 1;
                if (fr_pixin[f] == NPIX) fr_lastpix_t[f] = cycle;
                // FIFO capacity probes (DMA stalled from the start of the frame): one early, one late sample of fifo_full
                if (cur_stall_beat == 0 && fr_mode[f] == 2 && BEATS >= DEPTH + 24) begin
                    if (fr_pixin[f] == (DEPTH - 48) * 16) begin ff_probe_cd = 40; ff_probe_kind = 1; end
                    if (fr_pixin[f] == (DEPTH + 16) * 16) begin ff_probe_cd = 80; ff_probe_kind = 2; end
                end
            end
            if (ff_probe_cd > 0) ff_probe_cd = ff_probe_cd - 1;
            if (ff_probe_cd == 0) begin
                if (ff_probe_kind == 1) ff_probe_early = (fifo_full === 1'b1) ? 1 : 0;
                if (ff_probe_kind == 2) ff_probe_late  = (fifo_full === 1'b1) ? 1 : 0;
                ff_probe_cd = -1;
            end
            if (frame_start === 1'b1 && !fs_p && f > 0) begin
                fr_fs_cnt[f] = fr_fs_cnt[f] + 1;
                if (fr_fs_cnt[f] == 1) begin fr_fs_t[f] = cycle; samp_cd = 12; end
            end
            if (frame_eof === 1'b1 && !eof_p && f > 0) begin
                fr_eof_cnt[f] = fr_eof_cnt[f] + 1;
                if (fr_eof_cnt[f] == 1) fr_eof_t[f] = cycle;
                eof_hi_cycles = 1;
            end else if (frame_eof === 1'b1 && eof_p) eof_hi_cycles = eof_hi_cycles + 1;
            else if (frame_eof !== 1'b1 && eof_p && !eof_w_noted) begin
                eof_w_noted = 1'b1;
                note(2, "frame_eof high for N camera clocks, then cleared (a level that clears at the next frame_start if N is large)", eof_hi_cycles, 0);
            end
            if (busy === 1'b1 && f > 0) fr_busy_seen[f] = 1;
            if (samp_cd > 0) samp_cd = samp_cd - 1;
            if (samp_cd == 0 && f > 0) begin
                fr_base_s[f] = frame_base; fr_free_s[f] = free_bytes; fr_ovf_s[f] = overflow; fr_samp_ok[f] = 1;
                // learn whether the design counts the skipped ring tail as used (wrap gap policy): after the first wrap the model
                // value and the value minus the tail differ
                if (fr_mode[f] != 0 && cur_exp_alt >= 0 && cur_exp_alt != cur_exp_free) begin
                    if (free_bytes === cur_exp_alt[31:0]) tail_policy = 1'b1;
                    else if (free_bytes === cur_exp_free[31:0]) tail_policy = 1'b0;
                end
                samp_cd = -1;
            end
        end
        vs_p  = vs_s;
        fs_p  = (frame_start === 1'b1);
        eof_p = (frame_eof === 1'b1);
    end

    // ---------------------------------------------------------------- DMA domain monitor + sink
    reg nready, hs, rstd_s;
    integer idx, g;
    always @(posedge dclk) begin
        dcycle = dcycle + 1;
        rstd_s = dma_rst_n;
        g = cur_fr;
        if (!rstd_s) begin
            rst_low_d = rst_low_d + 1;
            hold_pend = 1'b0;
            if (rst_low_d >= 3) chk(odma_st_valid === 1'b0, "odma_st_valid must be 0 while the DMA domain is in reset");
        end else begin
            rst_low_d = 0;
            if (dcycle > 40 && !xseen_d && ((^{odma_st_valid, fifo_full, fifo_empty}) === 1'bx)) begin
                xseen_d = 1'b1;
                chk(1'b0, "X/Z on odma_st_valid / fifo flags after reset");
            end
            if (hold_pend && !obs_en) begin
                chk(odma_st_valid === 1'b1, "odma_st_valid dropped while !odma_st_ready");
                chk(odma_st_data === hold_data, "odma_st_data changed while !odma_st_ready");
            end
            hold_pend = (odma_st_valid === 1'b1) && !odma_st_ready;
            hold_data = odma_st_data;
            if (odma_st_valid === 1'b1 && !obs_en) chk((^odma_st_data) !== 1'bx, "odma_st_data free of X while valid");
            if (g > 0 && fifo_full === 1'b1) begin
                fr_ff_seen[g] = 1;
                if (stall_left > 0) ff_in_stall = 1'b1;
            end
            hs = (odma_st_valid === 1'b1) && odma_st_ready;
            if (obs_en) begin
                if (odma_st_valid === 1'b1) obs_v = obs_v + 1;
                if (hs) obs_n = obs_n + 1;
            end else if (hs && g > 0) begin
                idx = fr_rx[g];
                if (fr_mode[g] == 1) begin
                    if (idx < BEATS) begin
                        checks = checks + 1;
                        if (odma_st_data !== expmem[fr_pat[g] * BEATS + idx]) begin
                            errors = errors + 1; hist_add("beat differs from the reference packing (per beat)");
                            fr_bad[g] = fr_bad[g] + 1;
                            if (fr_firstbad[g] < 0) begin
                                fr_firstbad[g] = idx;
                                $display("TB_P10_CAM_CDC[%0s/%0s] MISMATCH @%0d: frame %0d (pat %0d) beat %0d data %h expected %h",
                                         TAG, CTAG, cycle, g, fr_pat[g], idx, odma_st_data, expmem[fr_pat[g] * BEATS + idx]);
                            end
                        end
                    end else begin
                        checks = checks + 1; errors = errors + 1; hist_add("extra beat beyond the frame (per beat)"); fr_bad[g] = fr_bad[g] + 1;
                        if (errors <= errlim) $display("TB_P10_CAM_CDC[%0s/%0s] MISMATCH @%0d: frame %0d extra beat %0d", TAG, CTAG, cycle, g, idx);
                    end
                end else if (fr_mode[g] == 2) begin
                    if (lz_n < LZMAX) lz_data[lz_n] = odma_st_data;
                    lz_n = lz_n + 1;
                end else if (fr_mode[g] == 0) begin
                    checks = checks + 1; errors = errors + 1; hist_add("beat emitted for a dropped frame (per beat)");
                    if (errors <= errlim) $display("TB_P10_CAM_CDC[%0s/%0s] MISMATCH @%0d: frame %0d was dropped (ring full) but a beat came out", TAG, CTAG, cycle, g);
                end
                fr_rx[g] = idx + 1;
                if (cur_stall_beat > 0 && !stall_started && fr_rx[g] == cur_stall_beat && cur_stall_cycles > 0) begin
                    stall_started = 1'b1; stall_left = cur_stall_cycles;
                end
            end
        end
        rng2 = xs32(rng2);
        if (stall_left > 0) begin
            nready = 1'b0; stall_left = stall_left - 1;
        end else begin
            case (sink_mode)
                0: nready = 1'b1;
                1: nready = rng2[11];
                2: begin
                       if (burst_left > 0) begin nready = 1'b0; burst_left = burst_left - 1; end
                       else begin
                           nready = 1'b1;
                           if (rng2[18:15] == 4'd0 && sink_maxb > 0) burst_left = 1 + ({27'd0, rng2[23:19]} % sink_maxb);
                       end
                   end
                default: nready = 1'b1;
            endcase
        end
        odma_st_ready <= nready;
    end

    // ---------------------------------------------------------------- frame evaluation
    // Lossy frame (the DMA side stalled for longer than the FIFO and the writer can buffer): loss is allowed, the integrity
    // of what is delivered is not.  Judged at pixel level (a design that drops whole beats and one that drops pixels are both
    // accepted): every delivered pixel is a pixel of the frame, in raster order, none twice (an overwritten or replayed FIFO
    // entry shows up as a repeat or a step back), the first min(512, FIFO depth) beats worth of pixels are delivered intact
    // (the FIFO absorbs its depth before any loss), fifo_full was seen when anything is lost, fifo_full rises with
    // DEPTH+16 beats produced and not early.  The frames after it are judged bit exact.
    integer pix_pos [0:65535];
    integer lz_corrupt, lz_disorder, lz_gaps, lz_prefix, lz_pix, prev_p, pp_i, ii, jj, kk, mp;
    reg     in_prefix;
    reg [15:0] lzv;
    task eval_lossy(input integer fx, input integer pat, input integer min_prefix);
        begin
            lz_corrupt = 0; lz_disorder = 0; lz_gaps = 0; lz_prefix = 0; lz_pix = 0; prev_p = -1; in_prefix = 1'b1;
            chk(NPIX <= 65536, "lossy analysis needs unique pixel values (frame <= 65536 pixels)");
            chk(lz_n <= LZMAX, "lossy frame beat store");
            for (ii = 0; ii < 65536; ii = ii + 1) pix_pos[ii] = -1;
            for (ii = 0; ii < NPIX; ii = ii + 1) pix_pos[expmem[pat * BEATS + (ii >> 4)][((ii & 15) * 16) +: 16]] = ii;
            for (jj = 0; jj < lz_n && jj < LZMAX; jj = jj + 1) begin
                for (kk = 0; kk < 16; kk = kk + 1) begin
                    lzv = lz_data[jj][(kk * 16) +: 16];
                    pp_i = pix_pos[lzv];
                    lz_pix = lz_pix + 1;
                    if (pp_i < 0) lz_corrupt = lz_corrupt + 1;
                    else if (pp_i <= prev_p) lz_disorder = lz_disorder + 1;
                    else begin
                        if (pp_i != prev_p + 1) begin lz_gaps = lz_gaps + 1; in_prefix = 1'b0; end
                        if (in_prefix) lz_prefix = lz_prefix + 1;
                        prev_p = pp_i;
                    end
                end
            end
            $display("TB_P10_CAM_CDC[%0s/%0s] LOSSY frame %0d: %0d of %0d beats delivered (%0d of %0d pixels), foreign pixels %0d, repeated/out-of-order pixels %0d, gaps %0d, intact leading pixels %0d (FIFO depth %0d beats), fifo_full seen in stall window %0d, probes early=%0d late=%0d",
                     TAG, CTAG, fx, lz_n, BEATS, lz_pix, NPIX, lz_corrupt, lz_disorder, lz_gaps, lz_prefix, DEPTH, ff_in_stall, ff_probe_early, ff_probe_late);
            chkv(lz_corrupt == 0, "lossy frame: every delivered pixel is a pixel of the frame", lz_corrupt, 0);
            chkv(lz_disorder == 0, "lossy frame: delivered pixels keep their order, none twice", lz_disorder, 0);
            mp = (min_prefix > DEPTH) ? DEPTH : min_prefix;   // the plan carries the documented 512; a smaller FIFO_AW instance owes its own depth
            chkv(lz_prefix >= mp * 16, "lossy frame: the FIFO absorbed at least its depth in beats before any loss", lz_prefix, mp * 16);
            if (lz_pix < NPIX) chk(ff_in_stall, "pixels lost but fifo_full never asserted in the stall window");
            if (ff_probe_early != -1) chkv(ff_probe_early == 0, "fifo_full still low with 48 beats of room (no premature full)", ff_probe_early, 0);
            if (ff_probe_late != -1) chkv(ff_probe_late == 1, "fifo_full asserted after DEPTH+16 beats were produced with the DMA stalled", ff_probe_late, 1);
        end
    endtask

    integer sq_lo, sq_hi, obs_seq;
    task eval_frame(input integer fx, input integer base_off, input integer seq_ord, input integer free_vs,
                    input integer free_alt, input integer ovf_exp, input integer min_prefix);
        integer md;
        begin
            md = fr_mode[fx];
            if (md == 3) begin
                note(4, "interrupted frame: beats of the frame before or after the reset (unspecified, not judged)", fr_rx[fx], 0);
            end else if (md == 0) begin
                chk(fr_samp_ok[fx] == 1, "dropped frame: sample taken");
                chkv(fr_samp_ok[fx] == 1 && fr_ovf_s[fx] === 1'b1, "dropped frame: overflow flag set after the VS", {31'd0, fr_ovf_s[fx]}, 1);
                chkv(fr_samp_ok[fx] == 1 && ((fr_free_s[fx] === free_vs[31:0]) || (free_alt >= 0 && fr_free_s[fx] === free_alt[31:0])), "dropped frame: free_bytes unchanged", fr_free_s[fx], free_vs);
                chkv(fr_rx[fx] == 0, "dropped frame: no beat emitted", fr_rx[fx], 0);
                drops = drops + 1;
            end else begin
                chkv(fr_pixin[fx] == NPIX, "source delivered the whole frame (tb)", fr_pixin[fx], NPIX);
                chkv(fr_fs_cnt[fx] == 1, "exactly one frame_start edge per accepted frame", fr_fs_cnt[fx], 1);
                if (fr_fs_cnt[fx] >= 1) chkv(fr_fs_t[fx] - fr_vs_t[fx] >= 1 && fr_fs_t[fx] - fr_vs_t[fx] <= 12,
                                           "frame_start within 12 clocks of the VS edge", fr_fs_t[fx] - fr_vs_t[fx], 1);
                chkv(fr_eof_cnt[fx] == 1, "exactly one frame_eof rising edge per accepted frame", fr_eof_cnt[fx], 1);
                if (fr_eof_cnt[fx] >= 1) begin
                    chkv(fr_eof_t[fx] >= fr_lastpix_t[fx], "frame_eof not before the last pixel", fr_eof_t[fx] - fr_lastpix_t[fx], 0);
                    if (md == 1) chkv(fr_eof_t[fx] - fr_lastpix_t[fx] <= 600, "frame_eof within 600 clocks of the last pixel", fr_eof_t[fx] - fr_lastpix_t[fx], 600);
                end
                chk(fr_busy_seen[fx] == 1, "busy asserted during the frame");
                chk(fr_samp_ok[fx] == 1, "frame_start sample taken");
                chkv(fr_samp_ok[fx] == 1 && fr_base_s[fx] === (RING_BASE + base_off), "frame_base = ring_base + slot offset (wrap to ring start, no straddle)",
                     fr_base_s[fx] - RING_BASE, base_off);
                chkv(fr_samp_ok[fx] == 1 && fr_base_s[fx] + FBYTES <= RING_BASE + RING, "frame lies inside the ring", fr_base_s[fx] - RING_BASE + FBYTES, RING);
                chkv(fr_samp_ok[fx] == 1 && ((fr_free_s[fx] === free_vs[31:0]) || (free_alt >= 0 && fr_free_s[fx] === free_alt[31:0])),
                     "free_bytes after the reservation", fr_free_s[fx], free_vs);
                chkv(fr_samp_ok[fx] == 1 && fr_ovf_s[fx] === ovf_exp[0], "overflow flag after the VS", {31'd0, fr_ovf_s[fx]}, ovf_exp);
                obs_seq = frame_seq;
                if (!org_known) begin
                    org = obs_seq - (seq_ord - 1);
                    org_known = 1'b1;
                    chkv(org == 0 || org == 1, "first frame_seq after reset is 0 or 1", obs_seq, 1);
                    if (org == 1) note(1, "frame_seq of the first frame after reset is 1 (spec silent: 0 and 1 are both accepted)", 1, 0);
                end else begin
                    sq_lo = org + seq_ord - 1;
                    sq_hi = sq_lo + drops;
                    chkv(obs_seq >= sq_lo && obs_seq <= sq_hi, "frame_seq advances by one per accepted frame", obs_seq, sq_lo);
                end
                if (md == 1) begin
                    chkv(fr_rx[fx] == BEATS, "beat count of the frame", fr_rx[fx], BEATS);
                    chkv(fr_bad[fx] == 0, "beats equal to the reference packing", fr_bad[fx], 0);
                    chkv(fr_rx[fx] * 16 == fr_pixin[fx], "no pixel lost or duplicated (beats*16 == pixels in)", fr_rx[fx] * 16, fr_pixin[fx]);
                    chkv(fr_ff_seen[fx] == 0, "fifo_full never asserted while the DMA keeps up (T-05)", fr_ff_seen[fx], 0);
                end else begin
                    eval_lossy(fx, fr_pat[fx], min_prefix);
                end
            end
        end
    endtask

    // ---------------------------------------------------------------- script steps
    integer wt;
    task do_frame(input integer pat, input integer prof, input integer mode, input integer base_off,
                  input integer seq_ord, input integer free_vs, input integer ack_len_i, input integer ack_anchor,
                  input integer stall_beat, input integer stall_cycles, input integer ovf_exp, input integer rst_at,
                  input integer rst_cycles, input integer min_prefix, input integer free_alt);
        integer x, y, i, k, l, hbx, rc;
        reg [15:0] pxv;
        begin
            fr = fr + 1;
            if (fr >= NFR) begin $display("TB_P10_CAM_CDC[%0s/%0s]: FAIL too many frames", TAG, CTAG); $fatal(1, "nfr"); end
            cur_fr = fr;
            cur_exp_free = free_vs; cur_exp_alt = (mode == 1 || mode == 2) ? free_alt : -1;
            fr_pat[fr] = pat; fr_mode[fr] = mode; fr_rx[fr] = 0; fr_bad[fr] = 0; fr_firstbad[fr] = -1;
            fr_pixin[fr] = 0; fr_vs_cnt[fr] = 0; fr_vs_t[fr] = 0; fr_fs_cnt[fr] = 0; fr_fs_t[fr] = 0;
            fr_eof_cnt[fr] = 0; fr_eof_t[fr] = 0; fr_lastpix_t[fr] = 0;
            fr_busy_seen[fr] = 0; fr_samp_ok[fr] = 0; fr_ff_seen[fr] = 0;
            fr_base_s[fr] = 32'hFFFF_FFFF; fr_free_s[fr] = 32'hFFFF_FFFF; fr_ovf_s[fr] = 1'b0;
            if (prof >= 0 && prof < 16) prof_frames[prof] = prof_frames[prof] + 1;
            lz_n = 0; ff_in_stall = 1'b0; ff_probe_early = -1; ff_probe_late = -1; ff_probe_cd = -1;
            cur_stall_beat = stall_beat; cur_stall_cycles = stall_cycles; stall_started = 1'b0;
            if (stall_beat == 0 && stall_cycles > 0) begin stall_left = stall_cycles; stall_started = 1'b1; end
            rc = rst_cycles;
            if (rc < 2 + d2c(4)) rc = 2 + d2c(4);
            set_prof(prof);
            if (rst_at == -2) begin
                idle(pre - 1);
                rst_cnt = vsw + 3; rst_dma_cnt = vsw + 3 + d2c(2);
                idle(1);
            end else idle(pre);
            for (k = 0; k < vsw; k = k + 1) begin
                if (k == 0 && ack_anchor == -2) begin ack_now = 1'b1; ack_now_len = ack_eff(ack_len_i); end
                cyc(1'b1, 1'b0, 16'd0);
            end
            for (l = 0; l < nvbp; l = l + 1) idle(W + hb);
            if (nvbp == 0) idle(2);
            i = 0;
            for (y = 0; y < H; y = y + 1) begin
                for (x = 0; x < W; x = x + 1) begin
                    if (prof == 4) begin
                        rng = xs32(rng);
                        if (rng[7:5] == 3'd0) idle(1 + {30'd0, rng[9:8]});
                    end
                    if (i == ack_anchor) begin ack_now = 1'b1; ack_now_len = ack_eff(ack_len_i); end
                    if (i == rst_at) begin rst_cnt = rc; rst_dma_cnt = rc; end
                    pxv = expmem[pat * BEATS + (i >> 4)][((i & 15) * 16) +: 16];
                    cyc(1'b0, 1'b1, pxv);
                    for (k = 1; k < pp; k = k + 1) cyc(1'b0, 1'b0, 16'd0);
                    i = i + 1;
                end
                if (prof == 4) begin rng = xs32(rng); hbx = {25'd0, rng[10:4]} % (W + 1); end else hbx = hb;
                if (hbx > 0 && y != H - 1) idle(hbx);
            end
            for (l = 0; l < nvfp; l = l + 1) idle(W + hb);
            // drain: the stall window, the FIFO latency, then until the DMA side took every beat of an unimpaired frame
            idle(300 + ((stall_cycles > 0) ? d2c(stall_cycles) : 0));
            if (mode == 1) begin
                wt = 0;
                while (wt < 6000 && (fr_rx[fr] < BEATS)) begin idle(25); wt = wt + 25; end
                idle(100);
            end else idle(200 + d2c(DEPTH * 4));
            $display("TB_P10_CAM_CDC[%0s/%0s] FRAME %0d pat=%0d prof=%0d mode=%0d: pixels in %0d, beats out %0d, bad %0d, fs=%0d eof=%0d base_off=%0d seq=%0d ff_seen=%0d",
                     TAG, CTAG, fr, pat, prof, mode, fr_pixin[fr], fr_rx[fr], fr_bad[fr], fr_fs_cnt[fr], fr_eof_cnt[fr],
                     ((fr_samp_ok[fr] != 0) ? fr_base_s[fr] - RING_BASE : -1), frame_seq, fr_ff_seen[fr]);
            eval_frame(fr, base_off, seq_ord, free_vs, free_alt, ovf_exp, min_prefix);
        end
    endtask

    task do_ack(input integer len, input integer rep, input integer gap);
        integer k, gg;
        begin
            for (k = 0; k < rep; k = k + 1) begin
                ack_now = 1'b1; ack_now_len = ack_eff(len);
                cyc(1'b0, 1'b0, 16'd0);
                for (gg = 0; gg < gap; gg = gg + 1) cyc(1'b0, 1'b0, 16'd0);
            end
            cyc(1'b0, 1'b0, 16'd0);
        end
    endtask

    task do_check(input integer free_e, input integer ovf_e, input integer busy_e, input integer wt_c, input integer ring_full,
                  input integer fe, input integer ff, input integer free_alt);
        begin
            idle(wt_c + d2c(40));
            chkv((free_bytes === free_e[31:0]) || (free_alt >= 0 && free_bytes === free_alt[31:0]),
                 "idle: free_bytes", free_bytes, free_e);
            chkv(overflow === ovf_e[0], "idle: overflow flag", {31'd0, overflow}, ovf_e);
            if (busy_e >= 0) chkv(busy === busy_e[0], "idle: busy", {31'd0, busy}, busy_e);
            chk(odma_st_valid === 1'b0, "idle: no beat pending at the DMA side");
            chk(frame_start === 1'b0, "idle: frame_start low");
            if (fe >= 0) chkv(fifo_empty === fe[0], "idle: fifo_empty", {31'd0, fifo_empty}, fe);
            if (ff >= 0) chkv(fifo_full === ff[0], "idle: fifo_full", {31'd0, fifo_full}, ff);
            if (ring_full == 0) chk(cam_stall === 1'b0, "idle with free slot: cam_stall low");
            else if (cam_stall !== 1'b1) note(3, "ring cannot hold another frame but cam_stall=0 at idle (module header: raised; INTERFACE.md: when full; spec silent)", free_bytes, 0);
        end
    endtask

    // both domains are reset by one source: asserted together, released `skew` camera clocks apart (skew > 0: DMA later)
    task do_reset(input integer cycles, input integer skew, input integer which);
        integer rc, dc;
        begin
            rc = cycles;
            if (rc < 2 + d2c(4)) rc = 2 + d2c(4);
            dc = rc + skew;
            if (dc < 2 + d2c(4)) dc = 2 + d2c(4);
            if (which == 0) begin
                rst_cnt = rc; rst_dma_cnt = dc;
                idle(((rc > dc) ? rc : dc) + 8 + d2c(8));
            end else begin
                // OBSERVATION ONLY (not part of the verdict): reset one domain of an idle, drained bridge, count what the
                // DMA side then shows, and restore a clean state with a full reset
                obs_n = 0; obs_v = 0; obs_en = 1'b1;
                if (which == 1) rst_cnt = rc; else rst_dma_cnt = rc;
                idle(rc + 8 + d2c(8));
                idle(d2c(DEPTH * 3) + 200);
                note(4 + which, (which == 1) ? "camera-domain-only reset of an idle bridge: beats/valid clocks seen at the DMA side afterwards (unspecified, T-09)" :
                                               "DMA-domain-only reset of an idle bridge: beats/valid clocks seen at the DMA side afterwards (unspecified, T-09)", obs_n, obs_v);
                obs_en = 1'b0;
                rst_cnt = rc; rst_dma_cnt = rc;
                idle(rc + 12 + d2c(16));
                idle(d2c(DEPTH * 3));
            end
            lz_n = 0;
        end
    endtask

    // ---------------------------------------------------------------- script interpreter
    integer fd, nr, nrow, hdr_w, hdr_h, hdr_ring, hdr_nslot, hdr_npat, hdr_rows, hdr_ver;
    integer o, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15;
    reg [8*16-1:0] hdr_tag;
    string vecdir, planfile, beatfile;
    integer ep;
    reg finish_plan;
    integer i0;
    initial begin
        for (i0 = 0; i0 < 16; i0 = i0 + 1) begin prof_frames[i0] = 0; note_kind[i0] = 0; end
        for (i0 = 0; i0 < NFR; i0 = i0 + 1) begin
            fr_mode[i0] = 1; fr_rx[i0] = 0; fr_bad[i0] = 0; fr_firstbad[i0] = -1; fr_pixin[i0] = 0; fr_vs_cnt[i0] = 0;
            fr_fs_cnt[i0] = 0; fr_eof_cnt[i0] = 0; fr_busy_seen[i0] = 0; fr_samp_ok[i0] = 0; fr_pat[i0] = 0; fr_ff_seen[i0] = 0;
        end
        pfx = {"TB_P10_CAM_CDC[", TAG, "/", CTAG, "]"};
        if ($test$plusargs("ALLERR")) errlim = 1000000000;
        if (!$value$plusargs("VEC=%s", vecdir)) begin
            $display("TB_P10_CAM_CDC[%0s/%0s]: FAIL missing +VEC=<dir>", TAG, CTAG);
            $fatal(1, "no VEC");
        end
        planfile = $sformatf("%0s/bplan_%0s.txt", vecdir, TAG);
        beatfile = $sformatf("%0s/beats_%0s.hex", vecdir, TAG);
        fd = $fopen(planfile, "r");
        if (fd == 0) begin
            $display("TB_P10_CAM_CDC[%0s/%0s]: FAIL cannot open %0s", TAG, CTAG, planfile);
            $fatal(1, "no plan");
        end
        nr = $fscanf(fd, "%s %d %d %d %d %d %d %d\n", hdr_tag, hdr_ver, hdr_w, hdr_h, hdr_ring, hdr_nslot, hdr_npat, hdr_rows);
        if (nr != 8 || hdr_ver != 1 || hdr_w != W || hdr_h != H || hdr_ring != RING || hdr_nslot != NSLOT || hdr_npat > MAXPAT) begin
            $display("TB_P10_CAM_CDC[%0s/%0s]: FAIL plan header mismatch (nr=%0d ver=%0d W=%0d H=%0d RING=%0d NSLOT=%0d NPAT=%0d)",
                     TAG, CTAG, nr, hdr_ver, hdr_w, hdr_h, hdr_ring, hdr_nslot, hdr_npat);
            $fatal(1, "plan header");
        end
        $readmemh(beatfile, expmem, 0, hdr_npat * BEATS - 1);
        if ((^expmem[0]) === 1'bx || (^expmem[hdr_npat * BEATS - 1]) === 1'bx) begin
            $display("TB_P10_CAM_CDC[%0s/%0s]: FAIL beat file %0s not loaded", TAG, CTAG, beatfile);
            $fatal(1, "no beats");
        end
        $display("TB_P10_CAM_CDC[%0s/%0s]: geometry W=%0d H=%0d frame=%0d B beats=%0d ring=%0d nslot=%0d, FIFO depth %0d, cam half period %0d ps (+%0d), dma half period %0d ps (+%0d), plan %0d steps, %0d patterns",
                 TAG, CTAG, W, H, FBYTES, BEATS, RING, NSLOT, DEPTH, CAM_HALF, CAM_PH, DMA_HALF, DMA_PH, hdr_rows, hdr_npat);
        idle(16 + d2c(8));
        finish_plan = 1'b0;
        nrow = 0;
        while (!finish_plan) begin
            nr = $fscanf(fd, "%d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d\n", o, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15);
            if (nr != 16) begin
                $display("TB_P10_CAM_CDC[%0s/%0s]: FAIL plan row %0d unreadable (nr=%0d)", TAG, CTAG, nrow, nr);
                $fatal(1, "plan row");
            end
            nrow = nrow + 1;
            case (o)
                0: finish_plan = 1'b1;
                1: do_frame(a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15);
                2: do_ack(a1, a2, a3);
                3: do_check(a1, a2, a3, a4, a5, a6, a7, a8);
                4: idle(a1);
                5: begin sink_mode = a1; sink_maxb = a2; end
                6: do_reset(a1, a2, a3);
                7: begin ep = a1; $display("TB_P10_CAM_CDC[%0s/%0s] ---- episode %0d (checks so far %0d, errors %0d)", TAG, CTAG, ep, checks, errors); end
                default: begin $display("TB_P10_CAM_CDC[%0s/%0s]: FAIL unknown plan op %0d", TAG, CTAG, o); $fatal(1, "op"); end
            endcase
        end
        idle(50);
        $display("TB_P10_CAM_CDC[%0s/%0s] coverage: frames per profile SLOW3=%0d FAST=%0d ZERO=%0d DVP2=%0d RAND=%0d TIGHT=%0d LONGVS=%0d SLOW16=%0d, frames=%0d, plan rows=%0d, camera clocks %0d, dma clocks %0d",
                 TAG, CTAG, prof_frames[0], prof_frames[1], prof_frames[2], prof_frames[3], prof_frames[4], prof_frames[5],
                 prof_frames[6], prof_frames[7], fr, nrow, cycle, dcycle);
        $display("TB_P10_CAM_CDC[%0s/%0s] notes by kind: seq_origin=%0d eof_level=%0d ring_full_cam_stall=%0d interrupted_frame_beats=%0d",
                 TAG, CTAG, note_kind[1], note_kind[2], note_kind[3], note_kind[4]);
        $display("TB_P10_CAM_CDC[%0s/%0s] single-domain reset observations (not judged): camera-only %0d, dma-only %0d", TAG, CTAG, note_kind[5], note_kind[6]);
        if (errors == 0) begin
            $display("TB_P10_CAM_CDC[%0s/%0s]: PASS checks=%0d errors=0 notes=%0d", TAG, CTAG, checks, notes);
            $finish;
        end else begin
            hist_print;
            $display("TB_P10_CAM_CDC[%0s/%0s]: FAIL checks=%0d errors=%0d notes=%0d", TAG, CTAG, checks, errors, notes);
            $fatal(1, "FAIL");
        end
    end
endmodule
