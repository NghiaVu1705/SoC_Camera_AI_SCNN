`timescale 1ns/1ps
// Author smoke testbench of eits_p10_cam_ring_writer.
//  * the original directed sequence (u_dut: 2 frames, ring wrap of an exact-multiple ring, full-ring overflow, ACK,
//    packing, back-pressure) is kept unchanged and runs first;
//  * the scenario units (module tb_eits_p10_cam_writer_unit, end of this file) then run on four geometries: an
//    exact-multiple ring (32x8 / 1 KiB), two rings that are NOT a multiple of the frame (32x7 / 1 KiB: 2 slots + 128 B tail,
//    32x28 / 8 KiB: 4 slots + 1 KiB tail, the ratio of the real 1280x720 / 8 MiB ring) and a ring of exactly one frame.
//    They drive a never-stopping camera (VM-12, Spec 7.4 T-08), the ring wrap of Spec ICD D.7, a sink overrun and the
//    frame termination (FIX round VB: VB-F1 pixel loss, VB-F2 frame never ends, VB-F3 straddling frame).
// Verdict line: "TB_P10_CAM: PASS checks=N errors=0" or FAIL (+ $fatal, non-zero exit).
module tb_eits_p10_cam_ring_writer;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    integer checks = 0, errors = 0;
    task check(input cond, input [255:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; $display("FAIL: %0s t=%0t", msg, $time); end
        end
    endtask

    reg vs, de;
    reg [15:0] rgb565;
    reg [31:0] ring_base;
    reg ack_valid;
    reg [31:0] ack_len;
    wire [31:0] wr_ptr, rd_ptr, free_bytes;
    wire frame_start, frame_eof, overflow, wr_valid, wr_last, cam_stall, busy;
    wire [31:0] frame_base, frame_seq;
    wire [255:0] wr_data;
    reg wr_ready;

    eits_p10_cam_ring_writer #(
        .W_ACTIVE(16'd32), .H_ACTIVE(16'd8), .RING_SIZE(32'd1024)
    ) u_dut (
        .clk(clk), .rst_n(rst_n), .vs(vs), .de(de), .rgb565(rgb565),
        .ring_base(ring_base), .ack_valid(ack_valid), .ack_len(ack_len),
        .wr_ptr(wr_ptr), .rd_ptr(rd_ptr), .free_bytes(free_bytes),
        .frame_start(frame_start), .frame_base(frame_base), .frame_seq(frame_seq),
        .frame_eof(frame_eof), .overflow(overflow),
        .wr_valid(wr_valid), .wr_ready(wr_ready), .wr_data(wr_data),
        .wr_last(wr_last), .cam_stall(cam_stall), .busy(busy)
    );

    // ---------------------------------------------------------------- scenario units
    reg         unit_start = 1'b0;
    wire [3:0]  unit_done;
    wire [31:0] u1_checks, u2_checks, u3_checks, u4_checks, u1_errors, u2_errors, u3_errors, u4_errors;
    tb_eits_p10_cam_writer_unit #(.W(32), .H(8),  .RING(1024), .ID(1)) u_s1 (
        .clk(clk), .start(unit_start), .done(unit_done[0]), .n_checks(u1_checks), .n_errors(u1_errors));
    tb_eits_p10_cam_writer_unit #(.W(32), .H(7),  .RING(1024), .ID(2)) u_s2 (
        .clk(clk), .start(unit_start), .done(unit_done[1]), .n_checks(u2_checks), .n_errors(u2_errors));
    tb_eits_p10_cam_writer_unit #(.W(32), .H(28), .RING(8192), .ID(3)) u_s3 (
        .clk(clk), .start(unit_start), .done(unit_done[2]), .n_checks(u3_checks), .n_errors(u3_errors));
    tb_eits_p10_cam_writer_unit #(.W(32), .H(8),  .RING(512),  .ID(4)) u_s4 (
        .clk(clk), .start(unit_start), .done(unit_done[3]), .n_checks(u4_checks), .n_errors(u4_errors));
    // geometries the writer cannot serve: 33 x 3 pixels (198 B, not a multiple of 32 B) and a 1000 B ring (not a power of two)
    wire [1:0]  bad_done;
    wire [31:0] bad1_checks, bad2_checks, bad1_errors, bad2_errors;
    tb_eits_p10_cam_writer_badgeom #(.W(33), .H(3), .RING(1024), .ID(1)) u_bad1 (
        .clk(clk), .start(unit_start), .done(bad_done[0]), .n_checks(bad1_checks), .n_errors(bad1_errors));
    tb_eits_p10_cam_writer_badgeom #(.W(32), .H(8), .RING(1000), .ID(2)) u_bad2 (
        .clk(clk), .start(unit_start), .done(bad_done[1]), .n_checks(bad2_checks), .n_errors(bad2_errors));
    // R-CW-3 short-frame unit: mid-line VS, a zero-length frame, back-to-back short frames and the alignment of the
    // frames that follow (the padded frame must own exactly its ring slot)
    wire        short_done;
    wire [31:0] short_checks, short_errors;
    tb_eits_p10_cam_writer_short #(.ID(5)) u_short (
        .clk(clk), .start(unit_start), .done(short_done), .n_checks(short_checks), .n_errors(short_errors));
    // the real geometry (1280 x 720, 8 MiB ring), reduced scenario: only with +FULL (about 5.5 million clocks)
    reg         full_start = 1'b0;
    wire        full_done;
    wire [31:0] uf_checks, uf_errors;
    tb_eits_p10_cam_writer_unit #(.W(1280), .H(720), .RING(8388608), .ID(5), .REAL(1)) u_full (
        .clk(clk), .start(full_start), .done(full_done), .n_checks(uf_checks), .n_errors(uf_errors));

    task send_vs;
        begin
            @(negedge clk); vs = 1;
            @(negedge clk); vs = 0;
        end
    endtask

    task send_frame(input integer base_pix, input integer nbeats);
        integer k, b;
        reg [255:0] exp;
        begin
            for (k = 0; k < nbeats; k = k + 1) begin
                @(negedge clk); wr_ready = 0;
                for (b = 0; b < 16; b = b + 1) begin
                    @(negedge clk);
                    while (cam_stall) @(negedge clk);
                    de = 1; rgb565 = 16'h1000 + (base_pix + k*16 + b);
                end
                @(negedge clk); de = 0;
                @(posedge clk);
                while (!wr_valid) @(posedge clk);
                exp = 256'd0;
                for (b = 0; b < 16; b = b + 1)
                    exp[b*16 +: 16] = 16'h1000 + (base_pix + k*16 + b);
                check(wr_data == exp, "beat packing");
                check(wr_last == ((k == nbeats-1) ? 1'b1 : 1'b0), "beat last");
                @(negedge clk); wr_ready = 1;
                @(posedge clk);
                @(negedge clk); wr_ready = 0;
            end
            @(negedge clk); wr_ready = 1;
        end
    endtask

    integer i;
    initial begin
        vs = 0; de = 0; rgb565 = 0; ring_base = 32'h2000_0000;
        ack_valid = 0; ack_len = 0; wr_ready = 1;
        repeat (5) @(posedge clk); rst_n = 1; repeat (5) @(posedge clk);

        // frame 1: base 0, seq 1
        send_vs;
        check(frame_start == 1'b1, "frame_start");
        check(frame_base == 32'h2000_0000, "frame1 base");
        check(frame_seq == 32'd1, "frame1 seq");
        check(free_bytes == 32'd512, "frame1 free after reserve");
        send_frame(0, 16);
        repeat (3) @(posedge clk);
        check(frame_eof == 1'b1, "frame1 eof");
        check(busy == 1'b0, "frame1 idle");
        check(wr_ptr == 32'd512, "frame1 wr_ptr");
        check(free_bytes == 32'd512, "frame1 free");

        // frame 2: base 512
        send_vs;
        check(frame_base == 32'h2000_0200, "frame2 base");
        check(frame_seq == 32'd2, "frame2 seq");
        send_frame(256, 16);
        repeat (3) @(posedge clk);
        check(frame_eof == 1'b1, "frame2 eof");
        check(free_bytes == 32'd0, "ring full after frame2");

        // frame 3 without ACK: overflow, no frame_start
        send_vs;
        repeat (2) @(posedge clk);
        check(overflow == 1'b1, "ring full overflow");
        check(frame_start == 1'b0, "no start on full ring");

        // ack frame 1, frame 4 succeeds and wraps to base 0
        @(negedge clk); ack_valid = 1; ack_len = 32'd512;
        @(negedge clk); ack_valid = 0;
        check(rd_ptr == 32'd512, "ack rd_ptr");
        check(free_bytes == 32'd512, "free after ack");
        send_vs;
        check(frame_base == 32'h2000_0000, "wrapped frame base");
        check(frame_seq == 32'd3, "frame4 seq");
        send_frame(768, 16);
        repeat (3) @(posedge clk);
        check(frame_eof == 1'b1, "frame4 eof");

        // backpressure: hold wr_ready low during a beat
        @(negedge clk); ack_valid = 1; ack_len = 32'd512;
        @(negedge clk); ack_valid = 0;
        send_vs;
        @(negedge clk); wr_ready = 0;
        for (i = 0; i < 16; i = i + 1) begin
            @(negedge clk); de = 1; rgb565 = 16'h1000 + i;
        end
        @(negedge clk); de = 0;
        @(posedge clk);
        while (!wr_valid) @(posedge clk);
        repeat (3) @(posedge clk);
        check(cam_stall == 1'b1, "camera stall on backpressure");
        check(wr_valid == 1'b1, "beat held under backpressure");
        @(negedge clk); wr_ready = 1;
        @(posedge clk);
        @(negedge clk);

        repeat (10) @(posedge clk);

        // ---- scenario units (never-stopping camera, ring wrap, overrun, frame termination)
        @(negedge clk); unit_start = 1'b1;
        wait (unit_done == 4'b1111 && bad_done == 2'b11 && short_done === 1'b1);
        repeat (4) @(posedge clk);
        checks = checks + u1_checks + u2_checks + u3_checks + u4_checks + bad1_checks + bad2_checks + short_checks;
        errors = errors + u1_errors + u2_errors + u3_errors + u4_errors + bad1_errors + bad2_errors + short_errors;
        if ($test$plusargs("FULL")) begin
            @(negedge clk); full_start = 1'b1;
            wait (full_done === 1'b1);
            repeat (4) @(posedge clk);
            checks = checks + uf_checks;
            errors = errors + uf_errors;
            $display("TB_P10_CAM: real 1280x720 / 8 MiB scenario done: checks=%0d errors=%0d", uf_checks, uf_errors);
        end
        $display("TB_P10_CAM: %0s checks=%0d errors=%0d",
                 (errors == 0) ? "PASS" : "FAIL", checks, errors);
        if (errors != 0) $fatal(1, "TB_P10_CAM: %0d check(s) failed", errors);
        $finish;
    end
    initial begin
        #2_000_000_000;
        $display("TB_P10_CAM: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $fatal(1, "TB_P10_CAM: global timeout");
    end
endmodule

// ====================================================================================================================
// Scenario unit of the FIX round VB (VM-11 / VM-12 author side): a never-stopping camera, the ring wrap of a ring
// that is not a multiple of the frame, graceful overrun and frame termination, on one geometry.  The expectations
// come from this file's own pixel function and ring model (plain integers, written from Spec ICD D.7 and
// INTERFACE.md 4.19), not from the RTL.
//   * camera: vs / de / rgb565 driven on the falling clock edge; profiles ZERO (de in every clock, no blanking at all),
//     LINES (blanking between lines), HALF (one pixel every 2 clocks), RAND (random gaps), SLOW (one pixel / 3 clocks);
//     the camera never looks at cam_stall unless 'honor' is set; rgb565 / ack_len carry junk while de / ack_valid = 0.
//   * sink: always ready, random 50 %, random bursts of up to 12 clocks, or blocked for a number of clocks.
//   * ring model: slot allocation with wrap to the ring base, the skipped ring tail charged to the wrapped frame,
//     byte-counting ACK (a longer ACK is ignored); ACK lengths are generated in two conventions (V0: firmware driver
//     ack = (target - RD_PTR) mod ring, V1: exact frame, the tail goes with the frame that wraps).
// ====================================================================================================================
module tb_eits_p10_cam_writer_unit #(
    parameter integer W    = 32,
    parameter integer H    = 8,
    parameter integer RING = 1024,
    parameter integer ID   = 1,
    parameter integer REAL = 0            // 1: the reduced scenario of the real 1280 x 720 / 8 MiB geometry (+FULL only)
) (
    input  wire        clk,
    input  wire        start,
    output reg         done,
    output reg  [31:0] n_checks,
    output reg  [31:0] n_errors
);
    localparam integer NPIX    = W * H;
    localparam integer BEATS   = NPIX / 16;
    localparam integer FBYTES  = NPIX * 2;
    localparam integer NSLOT   = RING / FBYTES;
    localparam integer SLOTEND = NSLOT * FBYTES;
    localparam integer TAIL    = RING - SLOTEND;
    localparam [31:0]  RBASE   = 32'h2000_0000;
    localparam integer CAPMAX  = ((REAL != 0) ? 1 : 4) * BEATS + 16;

    // ---------------------------------------------------------------- DUT
    reg         rst_n = 1'b0;
    reg         vs = 1'b0, de = 1'b0;
    reg  [15:0] rgb565 = 16'd0;
    reg         ack_valid = 1'b0;
    reg  [31:0] ack_len = 32'd0;
    reg         wr_ready = 1'b1;
    wire [31:0] wr_ptr, rd_ptr, free_bytes, frame_base, frame_seq;
    wire        frame_start, frame_eof, overflow, wr_valid, wr_last, cam_stall, busy;
    wire [255:0] wr_data;

    eits_p10_cam_ring_writer #(.W_ACTIVE(W), .H_ACTIVE(H), .RING_SIZE(RING)) u_dut (
        .clk(clk), .rst_n(rst_n), .vs(vs), .de(de), .rgb565(rgb565),
        .ring_base(RBASE), .ack_valid(ack_valid), .ack_len(ack_len),
        .wr_ptr(wr_ptr), .rd_ptr(rd_ptr), .free_bytes(free_bytes),
        .frame_start(frame_start), .frame_base(frame_base), .frame_seq(frame_seq),
        .frame_eof(frame_eof), .overflow(overflow),
        .wr_valid(wr_valid), .wr_ready(wr_ready), .wr_data(wr_data),
        .wr_last(wr_last), .cam_stall(cam_stall), .busy(busy)
    );

    // ---------------------------------------------------------------- checks
    initial begin n_checks = 32'd0; n_errors = 32'd0; done = 1'b0; end
    task chk(input c, input [8*104-1:0] m);
        begin
            n_checks = n_checks + 32'd1;
            if (!c) begin
                n_errors = n_errors + 32'd1;
                $display("FAIL: [unit %0d %0dx%0d ring %0d] %0s t=%0t", ID, W, H, RING, m, $time);
            end
        end
    endtask
    task chk_eq(input integer got, input integer exp, input [8*104-1:0] m);
        begin
            n_checks = n_checks + 32'd1;
            if (got !== exp) begin
                n_errors = n_errors + 32'd1;
                $display("FAIL: [unit %0d %0dx%0d ring %0d] %0s got=%0d exp=%0d t=%0t", ID, W, H, RING, m, got, exp, $time);
            end
        end
    endtask

    // ---------------------------------------------------------------- reference pixel stream
    // a bijection of the pixel index inside a 65536 window: a lost, repeated, swapped or misplaced pixel is visible
    function [15:0] pxv(input integer pat, input integer i);
        reg [15:0] x;
        begin
            x = i[15:0] ^ {pat[7:0], pat[7:0]} ^ 16'h3C5A;
            x = (x * 16'h9E37) + 16'h5A5B;
            x = x ^ (x >> 7);
            pxv = x;
        end
    endfunction
    function [255:0] exp_beat(input integer pat, input integer b);
        integer k;
        reg [255:0] v;
        begin
            v = 256'd0;
            for (k = 0; k < 16; k = k + 1) v[16*k +: 16] = pxv(pat, b * 16 + k);
            exp_beat = v;
        end
    endfunction

    // ---------------------------------------------------------------- camera primitives (all on the falling edge)
    reg         ack_now = 1'b0;
    reg  [31:0] ack_now_len = 32'd0;
    reg  [31:0] junk = 32'h1357_9BDF;
    reg         honor = 1'b0;             // the camera waits while cam_stall is high (checked before every pixel)
    integer     cyc_cnt = 0;
    task junk_step;
        begin junk = {junk[30:0], junk[31] ^ junk[21] ^ junk[1] ^ junk[0]}; end
    endtask
    task cyc(input v, input d, input [15:0] p);
        begin
            @(negedge clk);
            cyc_cnt = cyc_cnt + 1;
            junk_step;
            vs = v; de = d;
            rgb565 = d ? p : junk[15:0];
            ack_valid = ack_now;
            ack_len = ack_now ? ack_now_len : (junk[16] ? ({16'd0, junk[15:0]} % (RING + 1)) : (junk ^ 32'h5A5A_A5A5));   // junk, often a plausible length
            ack_now = 1'b0;
        end
    endtask
    task idle(input integer n);
        integer k;
        begin for (k = 0; k < n; k = k + 1) cyc(1'b0, 1'b0, 16'd0); end
    endtask
    task send_px(input [15:0] p);
        begin
            if (honor) begin
                @(negedge clk);
                while (cam_stall) begin
                    cyc_cnt = cyc_cnt + 1;
                    junk_step;
                    vs = 1'b0; de = 1'b0; rgb565 = junk[15:0]; ack_valid = 1'b0; ack_len = {16'd0, junk[15:0]} % (RING + 1);
                    @(negedge clk);
                end
                cyc_cnt = cyc_cnt + 1;
                junk_step;
                vs = 1'b0; de = 1'b1; rgb565 = p; ack_valid = ack_now; ack_len = ack_now ? ack_now_len : ({16'd0, junk[15:0]} % (RING + 1));
                ack_now = 1'b0;
            end else cyc(1'b0, 1'b1, p);
        end
    endtask

    // ---------------------------------------------------------------- sink
    integer sink_mode = 0;                // 0 always ready, 1 random 50 %, 2 random bursts (<= 12 clocks), 3 blocked
    integer blk = 0;                      // clocks the sink is blocked (counts down), whatever the mode
    integer burst_left = 0;
    reg [31:0] srng = 32'hC0FFEE11;
    always @(negedge clk) begin
        srng = {srng[30:0], srng[31] ^ srng[21] ^ srng[1] ^ srng[0]};
        if (blk > 0) begin
            wr_ready = 1'b0;
            blk = blk - 1;
        end else begin
            case (sink_mode)
                0: wr_ready = 1'b1;
                1: wr_ready = srng[7];
                2: begin
                       if (burst_left > 0) begin wr_ready = 1'b0; burst_left = burst_left - 1; end
                       else begin
                           wr_ready = 1'b1;
                           if (srng[10:8] == 3'd0) burst_left = 1 + ({28'd0, srng[14:11]} % 32'd12);
                       end
                   end
                default: wr_ready = 1'b0;
            endcase
        end
    end

    // ---------------------------------------------------------------- monitors (rising edge, before the DUT registers update)
    integer     cap_n = 0;
    reg [255:0] cap [0:CAPMAX-1];
    reg         caplast [0:CAPMAX-1];
    integer     n_eof = 0, n_fs = 0, fs_hi = 0, n_hold = 0, n_stall_viol = 0, n_x = 0, stall_clocks = 0;
    integer     t_eof = 0, t_lastpx = 0, px_seen = 0;
    reg         eof_q = 1'b0, fs_q = 1'b0, hold_pend = 1'b0, hold_l = 1'b0;
    reg [255:0] hold_d = 256'd0;
    always @(posedge clk) begin
        if (rst_n) begin
            if (hold_pend && !(wr_valid === 1'b1 && wr_data === hold_d && wr_last === hold_l)) n_hold = n_hold + 1;
            hold_pend = (wr_valid === 1'b1) && !wr_ready;
            hold_d = wr_data; hold_l = wr_last;
            if (wr_valid === 1'b1 && wr_ready) begin
                if (cap_n < CAPMAX) begin cap[cap_n] = wr_data; caplast[cap_n] = wr_last; end
                cap_n = cap_n + 1;
            end
            if (frame_eof === 1'b1 && !eof_q) begin n_eof = n_eof + 1; t_eof = cyc_cnt; end
            eof_q = (frame_eof === 1'b1);
            if (frame_start === 1'b1) begin fs_hi = fs_hi + 1; if (!fs_q) n_fs = n_fs + 1; end
            fs_q = (frame_start === 1'b1);
            if (wr_valid === 1'b1 && cam_stall !== 1'b1) n_stall_viol = n_stall_viol + 1;
            if (cam_stall === 1'b1) stall_clocks = stall_clocks + 1;
            if (de === 1'b1 && busy === 1'b1) begin px_seen = px_seen + 1; t_lastpx = cyc_cnt; end
            if ((^{wr_valid, frame_start, frame_eof, overflow, cam_stall, busy}) === 1'bx) n_x = n_x + 1;
        end else begin
            hold_pend = 1'b0; eof_q = 1'b0; fs_q = 1'b0;
        end
    end

    // ---------------------------------------------------------------- ring model (plain integers)
    integer m_used, m_rd, m_wr, m_seq, m_acc, o_h, o_t;
    reg     m_ovf;
    integer o_base [0:63];
    integer o_acc  [0:63];
    function integer m_wrap_now(input integer dummy);
        begin m_wrap_now = (TAIL != 0 && m_wr == SLOTEND) ? 1 : 0; end
    endfunction
    function integer m_need(input integer dummy);
        begin m_need = FBYTES + ((TAIL != 0 && m_wr == SLOTEND) ? TAIL : 0); end
    endfunction
    task m_reset;
        begin m_used = 0; m_rd = 0; m_wr = 0; m_seq = 0; m_acc = 0; o_h = 0; o_t = 0; m_ovf = 1'b0; end
    endtask
    integer acc_f, off_f;
    task m_vs;                       // a VS arrives: sets acc_f / off_f
        begin
            if (m_used + m_need(0) <= RING) begin
                acc_f = 1;
                off_f = (m_wrap_now(0) != 0) ? 0 : m_wr;
                m_used = m_used + m_need(0);
                m_wr = (off_f + FBYTES) % RING;
                m_seq = m_seq + 1;
                o_base[o_t % 64] = off_f; o_acc[o_t % 64] = m_acc;
                o_t = o_t + 1; m_acc = m_acc + 1;
            end else begin
                acc_f = 0; off_f = 0; m_ovf = 1'b1;
            end
        end
    endtask
    task m_ack(input integer n);     // a longer ACK than the bytes in use is ignored
        begin
            if (n <= m_used) begin m_used = m_used - n; m_rd = (m_rd + n) % RING; end
        end
    endtask
    function integer ack_len_of(input integer variant);   // bytes that release the oldest outstanding frame
        integer tgt, n;
        begin
            if (variant == 0) begin
                if (o_t - o_h > 1) tgt = o_base[(o_h + 1) % 64];
                else tgt = (o_base[o_h % 64] + FBYTES) % RING;
                n = (tgt - m_rd + RING) % RING;
                if (n == 0) n = RING;
            end else begin
                n = FBYTES + ((TAIL != 0 && o_acc[o_h % 64] >= NSLOT && (o_acc[o_h % 64] % NSLOT) == 0) ? TAIL : 0);
            end
            ack_len_of = n;
        end
    endfunction
    task check_ring(input [8*40-1:0] tag);   // the registered ring state against the model
        begin
            chk_eq(free_bytes, RING - m_used, "free_bytes");
            chk_eq(rd_ptr, m_rd, "rd_ptr");
            chk_eq(wr_ptr, m_wr, "wr_ptr");
            chk(overflow === m_ovf, "overflow flag (sticky)");
        end
    endtask
    task do_ack(input integer n);           // one ACK pulse of n bytes (model applies the same rule as the contract)
        begin
            ack_now = 1'b1; ack_now_len = n;
            cyc(1'b0, 1'b0, 16'd0);
            m_ack(n);
            cyc(1'b0, 1'b0, 16'd0);
            check_ring("after ACK");
        end
    endtask
    task do_ack_oldest(input integer variant);
        integer n;
        begin
            n = ack_len_of(variant);
            o_h = o_h + 1;                  // (the model queue pops; ack_len_of used the head before)
            do_ack_n_pop(n);
        end
    endtask
    task do_ack_n_pop(input integer n);
        begin do_ack(n); end
    endtask
    task do_ack_two(input integer variant);    // two ACK pulses in consecutive clocks (two frames)
        integer n1, n2;
        begin
            n1 = ack_len_of(variant); o_h = o_h + 1;
            ack_now = 1'b1; ack_now_len = n1;
            cyc(1'b0, 1'b0, 16'd0);
            m_ack(n1);
            n2 = ack_len_of(variant); o_h = o_h + 1;
            ack_now = 1'b1; ack_now_len = n2;
            cyc(1'b0, 1'b0, 16'd0);
            m_ack(n2);
            cyc(1'b0, 1'b0, 16'd0);
            cyc(1'b0, 1'b0, 16'd0);
            check_ring("after back-to-back ACKs");
        end
    endtask

    // ---------------------------------------------------------------- frame driver
    integer pat_ctr = 0;
    integer rng2 = 32'h2468_ACE1;
    task drain(input integer limit);
        integer c;
        begin
            c = 0;
            while (c < limit && (busy === 1'b1 || wr_valid === 1'b1)) begin cyc(1'b0, 1'b0, 16'd0); c = c + 1; end
            idle(4);
        end
    endtask
    // prof: 0 ZERO, 1 LINES, 2 HALF, 3 RAND, 4 SLOW (1 pixel / 3 clocks)
    task pixels(input integer pat, input integer prof, input integer first, input integer count);
        integer i;
        begin
            for (i = first; i < first + count; i = i + 1) begin
                case (prof)
                    0: send_px(pxv(pat, i));
                    1: begin send_px(pxv(pat, i)); if ((i % W) == W - 1) idle(5); end
                    2: begin send_px(pxv(pat, i)); idle(1); end
                    3: begin
                           rng2 = {rng2[30:0], rng2[31] ^ rng2[21] ^ rng2[1] ^ rng2[0]};
                           if (rng2[3:0] == 4'd0) idle(1 + {30'd0, rng2[5:4]});
                           send_px(pxv(pat, i));
                       end
                    default: begin send_px(pxv(pat, i)); idle(2); end
                endcase
            end
        end
    endtask
    task begin_frame;                // clears the per-frame monitor counters (the writer must be idle)
        begin cap_n = 0; n_eof = 0; n_fs = 0; fs_hi = 0; px_seen = 0; end
    endtask
    task vs_pulse(input integer len);
        integer g;
        begin for (g = 0; g < len; g = g + 1) cyc(1'b1, 1'b0, 16'd0); cyc(1'b0, 1'b0, 16'd0); end
    endtask
    task check_vs_effect;            // the writer state one clock after a VS pulse against the model (acc_f / off_f set)
        begin
            if (acc_f != 0) begin
                chk_eq(frame_base, RBASE + off_f, "frame_base = ring_base + slot (wrap to the ring base)");
                chk_eq(frame_seq, m_seq, "frame_seq");
                chk(frame_eof === 1'b0, "frame_eof cleared by the accepted VS");
                chk(busy === 1'b1, "busy during the frame");
                chk(frame_base + FBYTES <= RBASE + RING, "frame inside the ring (no straddle)");
            end else begin
                chk(busy === 1'b0, "dropped VS: busy stays low");
            end
            chk_eq(n_fs, acc_f, "frame_start pulses of the VS");
            chk_eq(fs_hi, acc_f, "frame_start is one clock wide");
            check_ring("after VS");
        end
    endtask
    task check_frame_done(input integer pat, input integer accepted, input integer lat_max);
        integer b, bad, lbad;
        begin
            if (accepted != 0) begin
                chk_eq(cap_n, BEATS, "beats of the frame");
                bad = 0; lbad = 0;
                for (b = 0; b < BEATS && b < CAPMAX; b = b + 1) begin
                    if (cap[b] !== exp_beat(pat, b)) bad = bad + 1;
                    if (caplast[b] !== ((b == BEATS - 1) ? 1'b1 : 1'b0)) lbad = lbad + 1;
                end
                chk_eq(bad, 0, "every beat equals the reference packing");
                chk_eq(lbad, 0, "wr_last on the last beat only");
                chk_eq(n_eof, 1, "exactly one frame_eof rising edge");
                chk(frame_eof === 1'b1, "frame_eof level stays until the next VS");
                if (lat_max > 0) chk(t_eof - t_lastpx <= lat_max && t_eof >= t_lastpx, "frame_eof soon after the last pixel");
                chk(busy === 1'b0, "idle after the frame: busy low");
            end else begin
                chk_eq(cap_n, 0, "dropped frame: no beat");
                chk_eq(n_eof, 0, "dropped frame: no frame_eof edge");
            end
            chk(wr_valid === 1'b0 && cam_stall === 1'b0, "idle: no beat pending, cam_stall low");
        end
    endtask
    // R-CW-3: the frame was closed early; it must still own exactly BEATS beats, the first 'good_beats' exact and
    // every padded beat all zero, with wr_last on the last beat only and exactly one frame_eof edge.
    task check_padded_frame(input integer pat, input integer good_beats);
        integer b, bad, lbad;
        begin
            chk_eq(cap_n, BEATS, "short frame: exactly the configured number of beats");
            bad = 0; lbad = 0;
            for (b = 0; b < BEATS && b < CAPMAX; b = b + 1) begin
                if (b < good_beats) begin
                    if (cap[b] !== exp_beat(pat, b)) bad = bad + 1;
                end else begin
                    if (cap[b] !== 256'd0) bad = bad + 1;
                end
                if (caplast[b] !== ((b == BEATS - 1) ? 1'b1 : 1'b0)) lbad = lbad + 1;
            end
            chk_eq(bad, 0, "short frame: received beats exact, padded beats all zero");
            chk_eq(lbad, 0, "short frame: wr_last on the last beat only");
            chk_eq(n_eof, 1, "short frame: exactly one frame_eof edge");
            chk(frame_eof === 1'b1, "short frame: frame_eof level stays until the next VS");
            chk(busy === 1'b0, "short frame: idle after the padding left the writer");
            chk(wr_valid === 1'b0 && cam_stall === 1'b0, "short frame: nothing pending");
        end
    endtask
    // one whole frame: VS, 1 clock back porch, W*H pixels (+ extra), drain, full check
    task run_frame(input integer pat, input integer prof, input integer extra);
        begin
            m_vs;
            begin_frame;
            vs_pulse(2);
            check_vs_effect;
            pixels(pat, prof, 0, NPIX + extra);
            drain(4000);
            check_frame_done(pat, acc_f, (sink_mode == 0 || sink_mode == 1) ? 40 : 200);
        end
    endtask
    // ACK in the same clock as the VS (the ring has room for the new frame either way), and an ACK that rides a pixel clock
    task run_frame_ack_in_vs(input integer pat, input integer prof, input integer variant);
        integer n;
        begin
            n = ack_len_of(variant); o_h = o_h + 1;
            m_vs;
            begin_frame;
            ack_now = 1'b1; ack_now_len = n;
            vs_pulse(2);
            m_ack(n);
            check_vs_effect;
            pixels(pat, prof, 0, NPIX);
            drain(4000);
            check_frame_done(pat, acc_f, 40);
            check_ring("after ACK in the VS clock");
        end
    endtask
    task run_frame_ack_in_pixel(input integer pat, input integer prof, input integer variant);
        integer n;
        begin
            m_vs;
            begin_frame;
            vs_pulse(2);
            check_vs_effect;
            pixels(pat, prof, 0, NPIX / 2);
            n = ack_len_of(variant); o_h = o_h + 1;
            ack_now = 1'b1; ack_now_len = n;
            pixels(pat, prof, NPIX / 2, 1);
            m_ack(n);
            pixels(pat, prof, NPIX / 2 + 1, NPIX - NPIX / 2 - 1);
            drain(4000);
            check_frame_done(pat, acc_f, 40);
            check_ring("after ACK in a pixel clock");
        end
    endtask

    // keep the ring full: release the oldest frame whenever the next one would not fit
    task flow(input integer variant, input integer nframes, input integer pbase);
        integer k;
        begin
            for (k = 0; k < nframes; k = k + 1) begin
                while ((m_used + m_need(0) > RING) && (o_t > o_h)) begin
                    do_ack_oldest(variant);
                end
                run_frame(pat_ctr, (pbase + k) % 4, 0);
                pat_ctr = pat_ctr + 1;
            end
        end
    endtask
    task release_all(input integer variant);
        begin
            while (o_t > o_h) do_ack_oldest(variant);
            check_ring("ring empty");
            chk_eq(free_bytes, RING, "free_bytes = ring size when empty");
            chk(rd_ptr === wr_ptr, "rd_ptr = wr_ptr when empty");
        end
    endtask
    task do_reset(input integer clocks);
        begin
            @(negedge clk);
            rst_n = 1'b0; vs = 1'b0; de = 1'b0; ack_valid = 1'b0;
            repeat (clocks) @(negedge clk);
            rst_n = 1'b1;
            m_reset;
            begin_frame;
            idle(3);
        end
    endtask
    task check_reset_state;
        begin
            chk_eq(free_bytes, RING, "reset: free_bytes = ring size");
            chk_eq(rd_ptr, 0, "reset: rd_ptr 0");
            chk_eq(wr_ptr, 0, "reset: wr_ptr 0");
            chk_eq(frame_seq, 0, "reset: frame_seq 0");
            chk(overflow === 1'b0 && busy === 1'b0 && wr_valid === 1'b0 && frame_eof === 1'b0 && frame_start === 1'b0 &&
                cam_stall === 1'b0, "reset: flags low");
        end
    endtask

    // lossy frame analysis at pixel level: every delivered pixel is a pixel of the frame, in raster order, none twice
    integer inv [0:65535];
    task analyse_lossy(input integer pat, input integer min_lead_beats, input integer want_last, input [8*40-1:0] tag);
        integer j, k, p, prev, foreign, disorder, lead, gaps, pix;
        reg inlead;
        reg [15:0] v;
        begin
            for (j = 0; j < 65536; j = j + 1) inv[j] = -1;
            for (j = 0; j < NPIX; j = j + 1) inv[pxv(pat, j)] = j;
            prev = -1; foreign = 0; disorder = 0; lead = 0; gaps = 0; pix = 0; inlead = 1'b1;
            for (j = 0; j < cap_n && j < CAPMAX; j = j + 1) begin
                for (k = 0; k < 16; k = k + 1) begin
                    v = cap[j][16*k +: 16];
                    p = inv[v];
                    pix = pix + 1;
                    if (p < 0) foreign = foreign + 1;
                    else if (p <= prev) disorder = disorder + 1;
                    else begin
                        if (p != prev + 1) begin gaps = gaps + 1; inlead = 1'b0; end
                        if (inlead) lead = lead + 1;
                        prev = p;
                    end
                end
            end
            chk_eq(foreign, 0, "lossy frame: no foreign pixel");
            chk_eq(disorder, 0, "lossy frame: no pixel twice or out of order");
            chk(lead >= 16 * min_lead_beats, "lossy frame: the leading beats are intact");
            chk(pix < NPIX, "lossy frame: pixels were lost (stall longer than the buffering)");
            chk(stall_clocks > 0, "lossy frame: cam_stall was raised");
            if (want_last != 0) chk(prev == NPIX - 1, "lossy frame: the last pixel arrives after the sink resumes");
            chk_eq(n_eof, 1, "lossy frame: exactly one frame_eof edge");
            chk(busy === 1'b0, "lossy frame: the frame ended (busy low)");
        end
    endtask

    // ---------------------------------------------------------------- scenarios
    integer v, sm, pr, k2, gi;
    initial begin
        wait (start === 1'b1);
        m_reset;
        sink_mode = 0;
        do_reset(4);
        idle(4);

        // ---- SC1 reset state
        check_reset_state;

        if (REAL != 0) begin
            // ---- the real geometry (1280 x 720 RGB565, 1,843,200 B per frame, 8 MiB ring: 4 slots + 1,015,808 B tail): six never-stopping
            //      frames, the ring is kept full; the fifth frame must come back to the ring base and not straddle its end (Spec ICD D.7)
            for (k2 = 0; k2 < 6; k2 = k2 + 1) begin
                while ((m_used + m_need(0) > RING) && (o_t > o_h)) do_ack_oldest(0);
                run_frame(pat_ctr, (k2 == 2) ? 1 : 0, 0);
                pat_ctr = pat_ctr + 1;
            end
            chk_eq(frame_seq, 6, "real geometry: six frames");
            release_all(0);
            chk_eq(n_hold, 0, "valid/ready hold rule (wr_valid, wr_data, wr_last stable while !wr_ready)");
            chk_eq(n_x, 0, "no X/Z on the control outputs");
            done = 1'b1;
        end else begin

        // ---- SC2 fill the ring without ACK, a VS on the full ring is dropped (overflow sticks), recovery, wrap (both ACK conventions)
        for (v = 0; v < 2; v = v + 1) begin
            do_reset(4);
            for (k2 = 0; k2 < NSLOT; k2 = k2 + 1) begin
                run_frame(pat_ctr, 0, 0);
                pat_ctr = pat_ctr + 1;
            end
            chk_eq(n_x, 0, "no X on control outputs");
            run_frame(pat_ctr, 0, 0);                    // ring full: dropped, pixels ignored
            pat_ctr = pat_ctr + 1;
            chk_eq(frame_seq, NSLOT, "dropped VS does not consume a frame number");
            do_ack_oldest(v);                            // frees one slot (the ring tail is not yet in the way)
            run_frame(pat_ctr, 1, 0);                    // the (NSLOT+1)-th frame returns to the ring base
            pat_ctr = pat_ctr + 1;
            chk_eq(frame_base, RBASE, "frame after the last slot restarts at the ring base");
            flow(v, 2 * NSLOT + 2, 0);
            release_all(v);
        end

        // ---- SC2c/d/e ACK in the VS clock, back-to-back ACK pulses, ACK in a pixel clock (ring with at least two slots)
        if (NSLOT >= 2) begin
            for (v = 0; v < 2; v = v + 1) begin
                do_reset(4);
                run_frame(pat_ctr, 0, 0); pat_ctr = pat_ctr + 1;
                run_frame_ack_in_vs(pat_ctr, 0, v); pat_ctr = pat_ctr + 1;
                run_frame(pat_ctr, 0, 0); pat_ctr = pat_ctr + 1;      // (fills / wraps the ring around)
                if (o_t - o_h >= 2) do_ack_two(v);
                run_frame(pat_ctr, 0, 0); pat_ctr = pat_ctr + 1;
                run_frame_ack_in_pixel(pat_ctr, 0, v); pat_ctr = pat_ctr + 1;
                run_frame_ack_in_vs(pat_ctr, 1, v); pat_ctr = pat_ctr + 1;
                release_all(v);
            end
        end

        // ---- SC3 never-stopping camera: every profile x sink behaviour, frames continue around the ring
        for (sm = 0; sm < 3; sm = sm + 1) begin
            sink_mode = sm;
            do_reset(4);
            flow(sm % 2, NSLOT + 3, sm);
            release_all(sm % 2);
        end
        sink_mode = 0;

        // ---- SC3b a camera that honours cam_stall loses nothing either (sink blocked for a while at the frame start)
        do_reset(4);
        honor = 1'b1;
        blk = 3 * 16 + 20;
        run_frame(pat_ctr, 0, 0);
        pat_ctr = pat_ctr + 1;
        honor = 1'b0;
        chk(n_stall_viol == 0, "cam_stall high whenever a beat is pending");
        chk(stall_clocks > 0, "honouring camera was held off");

        // ---- SC4 overrun: the sink is blocked for the whole pixel stream: two beats are kept, the rest is dropped whole,
        //          the frame still ends, the next frame is exact
        do_reset(4);
        m_vs; begin_frame; stall_clocks = 0;
        vs_pulse(2); check_vs_effect;
        blk = NPIX + 14;                                 // the sink resumes 14 clocks after the last pixel; 24 more
        pixels(pat_ctr, 0, 0, NPIX + 24);                //   pixels follow it: they must not form another beat
        drain(2000);
        chk_eq(cap_n, 2, "overrun: the two buffered beats are delivered");
        chk(cap[0] === exp_beat(pat_ctr, 0) && cap[1] === exp_beat(pat_ctr, 1), "overrun: the buffered beats are the first two");
        analyse_lossy(pat_ctr, 2, 0, "overrun frame");
        pat_ctr = pat_ctr + 1;
        do_ack_oldest(0);
        run_frame(pat_ctr, 0, 0);                        // after the loss: exact frame, state fully recovered
        pat_ctr = pat_ctr + 1;
        release_all(0);

        // ---- SC4b slow camera, sink blocked for a while in the middle: pixels are lost (never a frame that cannot end)
        do_reset(4);
        m_vs; begin_frame; stall_clocks = 0;
        vs_pulse(2); check_vs_effect;
        pixels(pat_ctr, 4, 0, 2 * 16);                   // two beats go out, then block
        blk = 3 * NPIX / 2;
        pixels(pat_ctr, 4, 2 * 16, NPIX - 2 * 16);
        drain(6000);
        analyse_lossy(pat_ctr, 2, 1, "slow overrun frame");
        pat_ctr = pat_ctr + 1;
        do_ack_oldest(0);
        run_frame(pat_ctr, 0, 0);
        pat_ctr = pat_ctr + 1;
        release_all(0);

        // ---- SC5a R-CW-3: a second VS in the middle of the pixel stream CLOSES the frame.  The partial frame is
        //          zero padded to the configured geometry, the VS does not start a frame and no overflow is flagged;
        //          the pixels after the VS are ignored and the following frame starts at beat 0 again
        do_reset(4);
        m_vs; begin_frame;
        vs_pulse(2); check_vs_effect;
        pixels(pat_ctr, 0, 0, NPIX / 2);
        cyc(1'b1, 1'b0, 16'd0);                          // stray VS clock between two pixels
        cyc(1'b0, 1'b0, 16'd0);
        chk(overflow === 1'b0, "VS while active: closed as a short frame, no overflow");
        chk_eq(n_fs, 1, "VS while active: no second frame_start");
        pixels(pat_ctr, 0, NPIX / 2, NPIX - NPIX / 2);   // the rest of the frame arrives after the close: dropped
        drain(2000);
        check_padded_frame(pat_ctr, NPIX / 32);
        check_ring("after the short frame");
        pat_ctr = pat_ctr + 1;
        do_ack_oldest(0);
        run_frame(pat_ctr, 0, 0);                        // the following frame starts at beat 0 again
        pat_ctr = pat_ctr + 1;

        // ---- SC5b ACK longer than the bytes in use, ACK of 0 bytes, junk ack_len without ack_valid: no effect
        do_ack(m_used + 1);
        do_ack(0);
        idle(6);
        check_ring("after the ignored ACKs");

        // ---- SC5c pixels after the last one are ignored until the next VS
        do_ack_oldest(0);
        run_frame(pat_ctr, 0, 24);
        pat_ctr = pat_ctr + 1;
        chk_eq(frame_seq, m_seq, "frame_seq after the oversized frame");
        release_all(0);

        // ---- SC5d reset in the middle of a frame, then a clean frame
        m_vs; begin_frame;
        vs_pulse(2);
        pixels(pat_ctr, 0, 0, NPIX / 2 + 3);
        do_reset(3);
        chk(busy === 1'b0 && wr_valid === 1'b0 && cam_stall === 1'b0, "reset in a frame: writer idle");
        check_reset_state;
        pixels(pat_ctr, 0, NPIX / 2 + 3, NPIX - NPIX / 2 - 3);   // the rest of the frame arrives without a VS: ignored
        idle(30);
        chk_eq(cap_n, 0, "pixels without a frame are ignored");
        pat_ctr = pat_ctr + 1;
        run_frame(pat_ctr, 0, 0);
        pat_ctr = pat_ctr + 1;
        release_all(0);

        // ---- SC5e a VS while the last beats are still queued behind a blocked sink is dropped, then everything recovers
        do_reset(4);
        m_vs; begin_frame; stall_clocks = 0;
        vs_pulse(2); check_vs_effect;
        blk = NPIX + 200;
        pixels(pat_ctr, 0, 0, NPIX);
        idle(2);
        chk(busy === 1'b1, "all pixels in, beats still queued: busy stays high");
        vs_pulse(1);                                     // the next VS arrives before the frame has left the writer
        m_ovf = 1'b1;
        chk(overflow === 1'b1, "VS before the frame has drained: dropped, overflow set");
        chk_eq(n_fs, 1, "no frame_start for the dropped VS");
        drain(2000);
        chk_eq(n_eof, 1, "the frame ends after the sink resumes");
        pat_ctr = pat_ctr + 1;
        do_ack_oldest(0);
        run_frame(pat_ctr, 0, 0);
        pat_ctr = pat_ctr + 1;

        chk_eq(n_hold, 0, "valid/ready hold rule (wr_valid, wr_data, wr_last stable while !wr_ready)");
        chk_eq(n_stall_viol, 0, "cam_stall high whenever a beat is pending");
        chk_eq(n_x, 0, "no X/Z on the control outputs");
        done = 1'b1;
        end
    end
endmodule

// A geometry the writer cannot serve (frame not a multiple of 16 pixels, or a ring that is not a power of two): every VS is dropped
// and flagged, nothing is written.
module tb_eits_p10_cam_writer_badgeom #(
    parameter integer W    = 33,
    parameter integer H    = 3,
    parameter integer RING = 1024,
    parameter integer ID   = 1
) (
    input  wire        clk,
    input  wire        start,
    output reg         done,
    output reg  [31:0] n_checks,
    output reg  [31:0] n_errors
);
    reg         rst_n = 1'b0, vs = 1'b0, de = 1'b0;
    reg  [15:0] rgb565 = 16'd0;
    wire [31:0] wr_ptr, rd_ptr, free_bytes, frame_base, frame_seq;
    wire        frame_start, frame_eof, overflow, wr_valid, wr_last, cam_stall, busy;
    wire [255:0] wr_data;
    integer n_fs = 0, n_beat = 0, q;
    eits_p10_cam_ring_writer #(.W_ACTIVE(W), .H_ACTIVE(H), .RING_SIZE(RING)) u_dut (
        .clk(clk), .rst_n(rst_n), .vs(vs), .de(de), .rgb565(rgb565),
        .ring_base(32'h2000_0000), .ack_valid(1'b0), .ack_len(32'd0),
        .wr_ptr(wr_ptr), .rd_ptr(rd_ptr), .free_bytes(free_bytes),
        .frame_start(frame_start), .frame_base(frame_base), .frame_seq(frame_seq),
        .frame_eof(frame_eof), .overflow(overflow),
        .wr_valid(wr_valid), .wr_ready(1'b1), .wr_data(wr_data),
        .wr_last(wr_last), .cam_stall(cam_stall), .busy(busy)
    );
    always @(posedge clk) begin
        if (frame_start === 1'b1) n_fs = n_fs + 1;
        if (wr_valid === 1'b1) n_beat = n_beat + 1;
    end
    initial begin n_checks = 32'd0; n_errors = 32'd0; done = 1'b0; end
    task chk(input c, input [8*104-1:0] m);
        begin
            n_checks = n_checks + 32'd1;
            if (!c) begin
                n_errors = n_errors + 32'd1;
                $display("FAIL: [badgeom %0d %0dx%0d ring %0d] %0s t=%0t", ID, W, H, RING, m, $time);
            end
        end
    endtask
    initial begin
        wait (start === 1'b1);
        repeat (4) @(negedge clk);
        rst_n = 1'b1;
        repeat (4) @(negedge clk);
        for (q = 0; q < 2; q = q + 1) begin           // two VS pulses, each followed by a burst of pixels
            vs = 1'b1; @(negedge clk); @(negedge clk); vs = 1'b0; @(negedge clk);
            repeat (40) begin de = 1'b1; rgb565 = rgb565 + 16'd1; @(negedge clk); end
            de = 1'b0;
            repeat (10) @(negedge clk);
        end
        chk(overflow === 1'b1, "unusable geometry: the VS is dropped, overflow set");
        chk(n_fs == 0 && busy === 1'b0, "unusable geometry: no frame is started");
        chk(n_beat == 0 && wr_valid === 1'b0, "unusable geometry: nothing is written");
        chk(free_bytes === RING[31:0], "unusable geometry: the ring stays free");
        done = 1'b1;
    end
endmodule

// ====================================================================================================================
// R-CW-3 short-frame unit: the writer must close a frame that is cut short by a VS in the middle of the pixel stream,
// zero filling the missing positions of the partial beat and the missing beats of the configured geometry, so the frame
// occupies exactly its reserved ring slot and the following frames start at beat 0.  32 x 8 (16-beat) frames in a
// 4096 B ring: a mid-line close (250 of 256 pixels), a zero-length frame, two back-to-back short frames and a normal
// frame after each, all compared against the reference packing.
// ====================================================================================================================
module tb_eits_p10_cam_writer_short #(
    parameter integer ID = 1
) (
    input  wire        clk,
    input  wire        start,
    output reg         done,
    output reg  [31:0] n_checks,
    output reg  [31:0] n_errors
);
    localparam integer W      = 32;
    localparam integer H      = 8;
    localparam integer NPIX   = W * H;          // 256 pixels
    localparam integer BEATS  = NPIX / 16;      // 16 beats
    localparam integer FBYTES = NPIX * 2;       // 512 B
    localparam integer RING   = 4096;           // eight whole slots, no tail
    localparam [31:0]  RBASE  = 32'h2000_0000;

    reg         rst_n = 1'b0;
    reg         vs = 1'b0, de = 1'b0;
    reg  [15:0] rgb565 = 16'd0;
    wire [31:0] wr_ptr, rd_ptr, free_bytes, frame_base, frame_seq;
    wire        frame_start, frame_eof, overflow, wr_valid, wr_last, cam_stall, busy;
    wire [255:0] wr_data;

    eits_p10_cam_ring_writer #(.W_ACTIVE(W[15:0]), .H_ACTIVE(H[15:0]), .RING_SIZE(RING)) u_dut (
        .clk(clk), .rst_n(rst_n), .vs(vs), .de(de), .rgb565(rgb565),
        .ring_base(RBASE), .ack_valid(1'b0), .ack_len(32'd0),
        .wr_ptr(wr_ptr), .rd_ptr(rd_ptr), .free_bytes(free_bytes),
        .frame_start(frame_start), .frame_base(frame_base), .frame_seq(frame_seq),
        .frame_eof(frame_eof), .overflow(overflow),
        .wr_valid(wr_valid), .wr_ready(1'b1), .wr_data(wr_data),
        .wr_last(wr_last), .cam_stall(cam_stall), .busy(busy)
    );

    // beat monitor (sink always ready)
    integer     nbeat = 0, neof_seen = 0;
    reg [255:0] cap [0:127];
    reg         caplast [0:127];
    reg         eof_q = 1'b0;
    always @(posedge clk) begin
        if (rst_n) begin
            if (wr_valid === 1'b1) begin
                if (nbeat < 128) begin cap[nbeat] = wr_data; caplast[nbeat] = wr_last; end
                nbeat = nbeat + 1;
            end
            if (frame_eof === 1'b1 && eof_q === 1'b0) neof_seen = neof_seen + 1;
            eof_q = (frame_eof === 1'b1);
        end else begin
            eof_q = 1'b0;
        end
    end

    initial begin n_checks = 32'd0; n_errors = 32'd0; done = 1'b0; end
    task chk(input c, input [8*110-1:0] m);
        begin
            n_checks = n_checks + 32'd1;
            if (!c) begin n_errors = n_errors + 32'd1; $display("FAIL: [short unit %0d] %0s t=%0t", ID, m, $time); end
        end
    endtask
    task chk_eq(input integer got, input integer exp, input [8*110-1:0] m);
        begin
            n_checks = n_checks + 32'd1;
            if (got !== exp) begin
                n_errors = n_errors + 32'd1;
                $display("FAIL: [short unit %0d] %0s got=%0d exp=%0d t=%0t", ID, m, got, exp, $time);
            end
        end
    endtask

    // reference packing: pixel i of the frame is 16'h1000 + i, pixel k of beat b sits in bits [16*k +: 16]
    function [255:0] exp_beat(input integer b, input integer npix);
        integer k;
        begin
            exp_beat = 256'd0;
            for (k = 0; k < 16; k = k + 1)
                if (b * 16 + k < npix) exp_beat[16*k +: 16] = 16'h1000 + (b * 16 + k);
        end
    endfunction

    integer pix_i = 0;
    task vs_pulse;
        begin
            @(negedge clk); vs = 1'b1; de = 1'b0;
            @(negedge clk); vs = 1'b0;
        end
    endtask
    task send_px(input integer n);
        integer k;
        begin
            for (k = 0; k < n; k = k + 1) begin
                @(negedge clk); de = 1'b1; rgb565 = 16'h1000 + pix_i[15:0]; pix_i = pix_i + 1;
            end
            @(negedge clk); de = 1'b0;
        end
    endtask
    task drain_frame;
        integer c;
        begin
            c = 0;
            while (c < 400 && (busy === 1'b1 || wr_valid === 1'b1)) begin @(posedge clk); c = c + 1; end
            repeat (2) @(posedge clk);
        end
    endtask

    integer f0 = 0, b, bad, lbad;
    // compare the beats of the frame that just ended (captured from index f0) with the reference
    task check_frame(input integer npix, input integer exp_seq, input integer exp_wr);
        begin
            drain_frame;
            chk_eq(nbeat - f0, BEATS, "short frame occupies exactly the configured number of beats");
            bad = 0; lbad = 0;
            for (b = 0; b < BEATS; b = b + 1) begin
                if (cap[f0 + b] !== exp_beat(b, npix)) begin
                    bad = bad + 1;
                    $display("FAIL: [short unit %0d] beat %0d data=%h exp=%h (npix=%0d) t=%0t",
                             ID, b, cap[f0 + b], exp_beat(b, npix), npix, $time);
                end
                if (caplast[f0 + b] !== ((b == BEATS - 1) ? 1'b1 : 1'b0)) lbad = lbad + 1;
            end
            chk_eq(bad, 0, "received beats exact, padded beats (missing pixels) all zero");
            chk_eq(lbad, 0, "wr_last on the last beat only");
            chk_eq(frame_seq, exp_seq, "frame_seq");
            chk_eq(wr_ptr, exp_wr, "wr_ptr (the padded frame owns its whole slot)");
            chk_eq(free_bytes, RING - exp_seq * FBYTES, "free_bytes");
            chk(overflow === 1'b0, "no overflow for a short frame");
            chk(busy === 1'b0 && wr_valid === 1'b0 && cam_stall === 1'b0, "writer idle after the frame");
            chk_eq(neof_seen, exp_seq, "one frame_eof edge per accepted frame");
            f0 = nbeat;
        end
    endtask

    initial begin
        wait (start === 1'b1);
        @(negedge clk); rst_n = 1'b0; vs = 1'b0; de = 1'b0;
        repeat (4) @(negedge clk); rst_n = 1'b1;
        repeat (3) @(negedge clk);

        // S1 a normal frame: the reference
        pix_i = 0; vs_pulse; send_px(NPIX);
        check_frame(NPIX, 1, FBYTES);

        // S2 a frame cut short in its last line (250 of 256 pixels): 15 exact beats + one beat of 10 pixels
        //    followed by zero pixels; the 6 pixels that arrive after the VS must not be packed
        pix_i = 0; vs_pulse; send_px(NPIX - 6);
        @(negedge clk); vs = 1'b1; @(negedge clk); vs = 1'b0;      // VS in the middle of the last line
        chk_eq(frame_seq, 2, "short frame keeps the sequence number reserved at its VS");
        send_px(6);                                                 // the rest of the line: dropped
        check_frame(NPIX - 6, 2, 2 * FBYTES);

        // S3 a zero-length frame: the VS is immediately followed by the VS of the next frame -> 16 all-zero beats
        pix_i = 0; vs_pulse; @(negedge clk); vs = 1'b1; @(negedge clk); vs = 1'b0;
        check_frame(0, 3, 3 * FBYTES);

        // S4 two back-to-back short frames (5 pixels = a partial beat only, then half a frame), then a normal frame
        pix_i = 0; vs_pulse; send_px(5); vs_pulse;
        check_frame(5, 4, 4 * FBYTES);
        pix_i = 0; vs_pulse; send_px(NPIX / 2); vs_pulse;
        check_frame(NPIX / 2, 5, 5 * FBYTES);
        pix_i = 0; vs_pulse; send_px(NPIX);
        check_frame(NPIX, 6, 6 * FBYTES);

        done = 1'b1;
    end
endmodule
