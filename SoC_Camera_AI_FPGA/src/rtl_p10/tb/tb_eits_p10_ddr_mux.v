`timescale 1ns/1ps
// tb_eits_p10_ddr_mux - author TB of eits_p10_ddr_mux (Phase 12 contract S2, work package WP4).
//
// Self-checking, fixed seeds, no vector files.  Prints "TB_P10_DDRMUX: PASS checks=N errors=0" or "TB_P10_DDRMUX: FAIL ..."
// and ends with $fatal on a failure.  Plusarg +NBEATS=<n> sets the size of the random phases: read beats delivered AND write
// beats taken (default 1000000 each).  Parameters of the DUT can be overridden with -P or -G (variants: R0_FIFO_DEPTH 0/2/4/8/32,
// caps, TAG_DEPTH, WR_CAP, MAX_BEATS >= 4); the TB derives every expectation from its own copy of the parameters.
//
// Everything the DUT is checked against is computed here, from the DUT ports only, by an independent scoreboard:
//   * read data   : the memory content is a pure function pat(beat address); the scoreboard predicts for every requester
//                   (in its own request order) address, data, last and error of every beat it must receive;
//   * order       : grants are logged at the requester ports in grant order; the master request port must show exactly
//                   that sequence and the master data port returns beats in that order (tag routing);
//   * counts      : rd_outstanding / wr_outstanding / idle / r0_idle are compared with TB counters every cycle, the
//                   per-requester caps and the total cap are asserted at every grant;
//   * writes      : every beat taken from a writer is queued; the master write port must show the same (addr, data, mask,
//                   last) sequence; a reference memory updated with the byte enables is compared with the DDR model memory;
//                   completions must reach the owner of the oldest request, once per request, in order, with the error flag;
//   * abort       : after abort no read grant and no write beat until the DUT is drained, orphans are never delivered, a cut
//                   write request is terminated by one mask-0 beat, the R0 FIFO is flushed;
//   * faults      : directed protocol violations raise fault with code 0x0B and the right cause bit, abort clears it.
// Memory model (engine master side, stands in for glue + DDR): random request ready, random return latency, random gaps
// between beats, per-request error injection, random write ready, random completion latency and error.
// Timing discipline: every TB agent is a clocked process that samples at the clock edge and drives with non blocking
// assignments; the phase controller acts on the falling edge, so Icarus and Verilator give identical results.
module tb_eits_p10_ddr_mux;
    parameter integer CAP0 = 1;
    parameter integer CAP1 = 8;
    parameter integer CAP2 = 24;
    parameter integer CAP3 = 16;
    parameter integer CAP4 = 8;
    parameter integer TAG_DEPTH = 32;
    parameter integer R0_FIFO_DEPTH = 16;
    parameter integer MAX_BEATS = 16;
    parameter integer WR_CAP = 32;
    parameter integer NBEATS_DEF = 1000000;

    localparam integer WMEM  = 1024;                         // write window (beats)
    localparam [31:0]  WBASE = 32'h1030_0000;
    localparam integer R0LIM = ((R0_FIFO_DEPTH == 0) || (R0_FIFO_DEPTH > MAX_BEATS)) ? MAX_BEATS : R0_FIFO_DEPTH;

    // ---------------------------------------------------------------- clock / reset
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst_n = 1'b0;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    integer checks = 0;
    integer errors = 0;
    integer maxerr = 1000000;                                 // +MAXERR=n stops the run at the n-th failed check
    initial if (!$value$plusargs("MAXERR=%d", maxerr)) maxerr = 1000000;
    task check(input cond, input [8*72-1:0] msg);
        begin
            checks = checks + 1;
            if (cond !== 1'b1) begin                              // an X in a compared expression is a failure too
                errors = errors + 1;
                if (errors < 40) $display("FAIL: %0s at cyc=%0d", msg, cyc);
                if (errors >= maxerr) begin
                    $display("TB_P10_DDRMUX: FAIL checks=%0d errors=%0d (stopped at MAXERR)", checks, errors);
                    $fatal(1, "TB_P10_DDRMUX: stopped at MAXERR");
                end
            end
        end
    endtask

    // ---------------------------------------------------------------- PRNG / reference functions
    function [31:0] xs(input [31:0] x);
        reg [31:0] y;
        begin
            y = x; y = y ^ (y << 13); y = y ^ (y >> 17); y = y ^ (y << 5); xs = y;
        end
    endfunction
    function [31:0] h32(input [31:0] x);
        reg [31:0] v;
        begin
            v = x * 32'h9E3779B1; v = v ^ (v >> 15); v = v * 32'h85EBCA6B; v = v ^ (v >> 13); h32 = v;
        end
    endfunction
    function [255:0] pat(input [31:0] a);                     // memory content of the beat at byte address a
        integer w;
        reg [255:0] r;
        begin
            for (w = 0; w < 8; w = w + 1) r[32*w +: 32] = h32((a >> 5) * 8 + w + 32'h1357_9BDF);
            pat = r;
        end
    endfunction
    function err_fn(input [31:0] a);                          // the read request starting at a fails (R0 window 1/16, others 1/64)
        begin err_fn = ((h32({5'd0, a[31:5]} ^ 32'h5A5A_1234) & ((a[31:20] == 12'h102) ? 32'h0F : 32'h3F)) == 32'd7); end
    endfunction
    function werr_fn(input [31:0] a);                         // the write request starting at a fails (1/32)
        begin werr_fn = ((h32({5'd0, a[31:5]} ^ 32'hC3C3_9876) & 32'h1F) == 32'd5); end
    endfunction
    function [31:0] rbase(input integer rr);
        begin
            case (rr)
                0: rbase = 32'h1028_0000;
                1: rbase = 32'h1020_0000;
                2: rbase = 32'h1000_0000;
                3: rbase = 32'h1040_0000;
                default: rbase = 32'h1044_0000;
            endcase
        end
    endfunction
    function integer capof(input integer rr);                 // effective outstanding cap (R0 with its FIFO takes one request at a time)
        begin
            case (rr)
                0: capof = (R0_FIFO_DEPTH != 0 && CAP0 > 1) ? 1 : CAP0;
                1: capof = CAP1;
                2: capof = CAP2;
                3: capof = CAP3;
                default: capof = CAP4;
            endcase
        end
    endfunction

    // ---------------------------------------------------------------- DUT and its connections
    reg          t_abort_rnd, t_abort_man;
    wire         abort_w = t_abort_rnd | t_abort_man;
    reg  [4:0]   t_rq_valid;
    reg  [31:0]  t_rq_addr  [0:4];
    reg  [7:0]   t_rq_beats [0:4];
    reg  [4:0]   t_rd_ready;
    reg  [1:0]   t_wr_sel;
    reg  [3:0]   t_wq_valid;
    reg  [31:0]  t_wq_addr [0:3];
    reg  [255:0] t_wq_data [0:3];
    reg  [31:0]  t_wq_mask [0:3];
    reg  [3:0]   t_wq_last;
    reg          t_mem_rd_req_ready;
    reg          t_mrd_valid;
    reg  [255:0] t_mrd_data;
    reg          t_mrd_last, t_mrd_err;
    reg          t_mem_wr_ready, t_mem_wr_rsp_done, t_mem_wr_rsp_error;

    wire [31:0] w_rq_addr_0 = t_rq_addr[0];
    wire [31:0] w_rq_addr_1 = t_rq_addr[1];
    wire [31:0] w_rq_addr_2 = t_rq_addr[2];
    wire [31:0] w_rq_addr_3 = t_rq_addr[3];
    wire [31:0] w_rq_addr_4 = t_rq_addr[4];
    wire [7:0]  w_rq_beats_0 = t_rq_beats[0];
    wire [7:0]  w_rq_beats_1 = t_rq_beats[1];
    wire [7:0]  w_rq_beats_2 = t_rq_beats[2];
    wire [7:0]  w_rq_beats_3 = t_rq_beats[3];
    wire [7:0]  w_rq_beats_4 = t_rq_beats[4];
    wire [31:0]  w_wq_addr_0 = t_wq_addr[0], w_wq_addr_1 = t_wq_addr[1], w_wq_addr_2 = t_wq_addr[2], w_wq_addr_3 = t_wq_addr[3];
    wire [255:0] w_wq_data_0 = t_wq_data[0], w_wq_data_1 = t_wq_data[1], w_wq_data_2 = t_wq_data[2], w_wq_data_3 = t_wq_data[3];
    wire [31:0]  w_wq_mask_0 = t_wq_mask[0], w_wq_mask_1 = t_wq_mask[1], w_wq_mask_2 = t_wq_mask[2], w_wq_mask_3 = t_wq_mask[3];

    wire [4:0]   d_rq_ready;
    wire         d_rd_valid_0, d_rd_valid_1, d_rd_valid_2, d_rd_valid_3, d_rd_valid_4;
    wire [4:0]   d_rd_valid = {d_rd_valid_4, d_rd_valid_3, d_rd_valid_2, d_rd_valid_1, d_rd_valid_0};
    wire [255:0] d_rd_data, d_rd0_data;
    wire         d_rd_last, d_rd_error, d_rd0_last, d_rd0_error;
    wire [3:0]   d_wq_ready, d_wr_done, d_wr_err;
    wire         d_mem_rd_req_valid;
    wire [31:0]  d_mem_rd_req_addr;
    wire [15:0]  d_mem_rd_req_beats;
    wire         d_mem_rd_data_ready;
    wire         d_mem_wr_valid;
    wire [31:0]  d_mem_wr_addr;
    wire [255:0] d_mem_wr_data;
    wire [31:0]  d_mem_wr_mask;
    wire         d_mem_wr_last;
    wire [5:0]   d_rd_outstanding, d_wr_outstanding;
    wire         d_idle, d_r0_idle, d_fault, d_progress;
    wire [7:0]   d_fault_code;

    eits_p10_ddr_mux #(
        .CAP0(CAP0), .CAP1(CAP1), .CAP2(CAP2), .CAP3(CAP3), .CAP4(CAP4), .TAG_DEPTH(TAG_DEPTH),
        .R0_FIFO_DEPTH(R0_FIFO_DEPTH), .MAX_BEATS(MAX_BEATS), .WR_CAP(WR_CAP), .CHECK_PROTO(1)
    ) dut (
        .clk(clk), .rst_n(rst_n), .abort_req(abort_w),
        .rq_valid_0(t_rq_valid[0]), .rq_ready_0(d_rq_ready[0]), .rq_addr_0(w_rq_addr_0), .rq_beats_0(w_rq_beats_0),
        .rq_valid_1(t_rq_valid[1]), .rq_ready_1(d_rq_ready[1]), .rq_addr_1(w_rq_addr_1), .rq_beats_1(w_rq_beats_1),
        .rq_valid_2(t_rq_valid[2]), .rq_ready_2(d_rq_ready[2]), .rq_addr_2(w_rq_addr_2), .rq_beats_2(w_rq_beats_2),
        .rq_valid_3(t_rq_valid[3]), .rq_ready_3(d_rq_ready[3]), .rq_addr_3(w_rq_addr_3), .rq_beats_3(w_rq_beats_3),
        .rq_valid_4(t_rq_valid[4]), .rq_ready_4(d_rq_ready[4]), .rq_addr_4(w_rq_addr_4), .rq_beats_4(w_rq_beats_4),
        .rd_valid_0(d_rd_valid_0), .rd_ready_0(t_rd_ready[0]), .rd0_data(d_rd0_data), .rd0_last(d_rd0_last), .rd0_error(d_rd0_error),
        .rd_data(d_rd_data), .rd_last(d_rd_last), .rd_error(d_rd_error),
        .rd_valid_1(d_rd_valid_1), .rd_ready_1(t_rd_ready[1]),
        .rd_valid_2(d_rd_valid_2), .rd_ready_2(t_rd_ready[2]),
        .rd_valid_3(d_rd_valid_3), .rd_ready_3(t_rd_ready[3]),
        .rd_valid_4(d_rd_valid_4), .rd_ready_4(t_rd_ready[4]),
        .wr_sel(t_wr_sel),
        .wq_valid_0(t_wq_valid[0]), .wq_ready_0(d_wq_ready[0]), .wq_addr_0(w_wq_addr_0), .wq_data_0(w_wq_data_0), .wq_mask_0(w_wq_mask_0), .wq_last_0(t_wq_last[0]), .wr_done_0(d_wr_done[0]), .wr_err_0(d_wr_err[0]),
        .wq_valid_1(t_wq_valid[1]), .wq_ready_1(d_wq_ready[1]), .wq_addr_1(w_wq_addr_1), .wq_data_1(w_wq_data_1), .wq_mask_1(w_wq_mask_1), .wq_last_1(t_wq_last[1]), .wr_done_1(d_wr_done[1]), .wr_err_1(d_wr_err[1]),
        .wq_valid_2(t_wq_valid[2]), .wq_ready_2(d_wq_ready[2]), .wq_addr_2(w_wq_addr_2), .wq_data_2(w_wq_data_2), .wq_mask_2(w_wq_mask_2), .wq_last_2(t_wq_last[2]), .wr_done_2(d_wr_done[2]), .wr_err_2(d_wr_err[2]),
        .wq_valid_3(t_wq_valid[3]), .wq_ready_3(d_wq_ready[3]), .wq_addr_3(w_wq_addr_3), .wq_data_3(w_wq_data_3), .wq_mask_3(w_wq_mask_3), .wq_last_3(t_wq_last[3]), .wr_done_3(d_wr_done[3]), .wr_err_3(d_wr_err[3]),
        .mem_rd_req_valid(d_mem_rd_req_valid), .mem_rd_req_ready(t_mem_rd_req_ready), .mem_rd_req_addr(d_mem_rd_req_addr), .mem_rd_req_beats(d_mem_rd_req_beats),
        .mem_rd_data_ready(d_mem_rd_data_ready), .mem_rd_data_valid(t_mrd_valid), .mem_rd_data(t_mrd_data), .mem_rd_data_last(t_mrd_last), .mem_rd_data_error(t_mrd_err),
        .mem_wr_valid(d_mem_wr_valid), .mem_wr_ready(t_mem_wr_ready), .mem_wr_addr(d_mem_wr_addr), .mem_wr_data(d_mem_wr_data),
        .mem_wr_mask(d_mem_wr_mask), .mem_wr_last(d_mem_wr_last), .mem_wr_rsp_done(t_mem_wr_rsp_done), .mem_wr_rsp_error(t_mem_wr_rsp_error),
        .rd_outstanding(d_rd_outstanding), .wr_outstanding(d_wr_outstanding), .idle(d_idle), .r0_idle(d_r0_idle),
        .fault(d_fault), .fault_code(d_fault_code), .progress(d_progress)
    );

    // ---------------------------------------------------------------- phase configuration (written on the falling edge)
    reg          rq_en    [0:4];
    integer      rq_prob  [0:4];                              // permille chance to offer a request per cycle
    integer      rq_bmin  [0:4];
    integer      rq_bmax  [0:4];
    integer      rq_left  [0:4];                              // requests left to offer (-1 = unlimited)
    integer      rd_prob  [0:4];                              // permille chance that the consumer register is ready
    reg          r0_slow;                                     // R0 consumer: one beat per 33 cycles
    reg          wq_en    [0:3];
    integer      wq_prob  [0:3];
    integer      wq_bmin  [0:3];
    integer      wq_bmax  [0:3];
    integer      wq_left  [0:3];                              // write requests left (-1 = unlimited)
    integer      wq_gap;                                      // permille chance of a gap between the beats of a request
    integer      wsel_mode;                                   // 0 fixed, 1 switch only while the mux is write idle, 2 free
    integer      wsel_fix;
    integer      wsel_per;                                    // free switching period (cycles, random up to)
    integer      maskmode;                                    // 0 full, 1 mixed, 2 random
    reg          unal_en;                                     // random address bits [4:0]
    reg          addr_full;                                   // read addresses over the whole 32-bit space
    reg          waddr_full;                                  // half of the write requests over the whole 32-bit space
    integer      m_prdy, m_lmin, m_lmax, m_pvld;              // read model
    reg          m_hold;                                      // read model holds all data back
    reg          err_en;
    integer      m_pwrdy, m_wlmin, m_wlmax, m_pcdone;         // write model
    reg          werr_en;
    reg          ab_en;                                       // random aborts
    integer      ab_per;                                      // mean cycles between aborts
    integer      ab_lmax;                                     // longest abort level (cycles)
    reg          sb_en;                                       // scoreboard enabled
    reg          chk_fault;                                   // expect fault == 0 every cycle
    reg          force_nonconsec;                             // writers present a non consecutive second beat address
    reg          inj_stray_beat, inj_early_last, inj_missing_last, inj_extra_beat, inj_stray_done, inj_err_alone;
    reg  [4:0]   frc_v;                                       // directed one-shot read requests
    reg  [31:0]  frc_a [0:4];
    reg  [7:0]   frc_b [0:4];
    reg          mrq_seen;                                    // a request was ever shown at the master read port
    reg  [3:0]   err_alone_cap;

    // ---------------------------------------------------------------- read requester / consumer drivers
    reg  [31:0] rq_st [0:4];
    reg  [31:0] cs_st [0:4];
    integer     slow0_cnt;
    reg         abort_react_reset;                             // requesters behave as if reset by the abort
    reg  [31:0] ab_st;
    integer     ab_rem;                                        // remaining cycles of the abort level after the current one
    integer     ab_gap;                                        // cycles until the next abort
    reg  [31:0] n1, n2;
    always @(posedge clk) begin : drv_rd
        integer rr, nb, lim;
        reg     hs;
        if (!rst_n) begin
            t_rq_valid <= 5'd0;
            t_rd_ready <= 5'd0;
            slow0_cnt  <= 0;
        end else begin
            for (rr = 0; rr < 5; rr = rr + 1) begin
                hs = t_rq_valid[rr] & d_rq_ready[rr];
                if (abort_w && abort_react_reset) begin
                    t_rq_valid[rr] <= 1'b0;
                end else if (!t_rq_valid[rr] || hs) begin
                    rq_st[rr] = xs(rq_st[rr]);
                    if (frc_v[rr]) begin
                        t_rq_valid[rr] <= 1'b1;
                        t_rq_addr[rr]  <= frc_a[rr];
                        t_rq_beats[rr] <= frc_b[rr];
                        frc_v[rr] = 1'b0;
                    end else if (rq_en[rr] && (rq_left[rr] != 0) && ((rq_st[rr] >> 8) % 1000 < rq_prob[rr])) begin
                        rq_st[rr] = xs(rq_st[rr]);
                        n1 = rq_st[rr];
                        rq_st[rr] = xs(rq_st[rr]);
                        n2 = rq_st[rr];
                        lim = (rr == 0) ? R0LIM : MAX_BEATS;
                        nb  = rq_bmin[rr] + ((n2 >> 4) % (rq_bmax[rr] - rq_bmin[rr] + 1));
                        if (nb > lim) nb = lim;
                        t_rq_valid[rr] <= 1'b1;
                        t_rq_beats[rr] <= nb;
                        if (addr_full)
                            t_rq_addr[rr] <= {(h32(n1) ^ (h32(n2) << 3)) >> 5, 5'd0} + (unal_en ? (n1 & 32'h1F) : 32'd0);
                        else
                            t_rq_addr[rr] <= rbase(rr) + ((n1 >> 3) % 4096) * 32 + (unal_en ? (n1 & 32'h1F) : 32'd0);
                        if (rq_left[rr] > 0) rq_left[rr] = rq_left[rr] - 1;
                    end else begin
                        t_rq_valid[rr] <= 1'b0;
                    end
                end
                // consumer register (the registered ready of the requester)
                cs_st[rr] = xs(cs_st[rr]);
                if (rr == 0 && r0_slow) begin
                    if (t_rd_ready[0] && d_rd_valid_0) begin
                        t_rd_ready[0] <= 1'b0;
                        slow0_cnt     <= 31;
                    end else if (!t_rd_ready[0]) begin
                        if (slow0_cnt == 0) t_rd_ready[0] <= 1'b1; else slow0_cnt <= slow0_cnt - 1;
                    end
                end else begin
                    t_rd_ready[rr] <= ((cs_st[rr] >> 8) % 1000) < rd_prob[rr];
                end
            end
        end
    end

    // ---------------------------------------------------------------- random abort driver
    always @(posedge clk) begin : drv_abort
        integer ll;
        if (!rst_n) begin
            t_abort_rnd <= 1'b0; ab_rem = 0; ab_gap = 1000;
        end else begin
            if (ab_rem > 0) begin
                ab_rem = ab_rem - 1;
                t_abort_rnd <= 1'b1;
            end else if (ab_en && ab_gap == 0) begin
                ab_st = xs(ab_st);
                ll = 1 + ((ab_st >> 8) % ab_lmax);
                ab_st = xs(ab_st);
                ab_gap = 40 + ((ab_st >> 8) % (2 * ab_per));
                ab_st = xs(ab_st);
                abort_react_reset <= ab_st[20];
                t_abort_rnd <= 1'b1;
                ab_rem = ll - 1;
            end else begin
                t_abort_rnd <= 1'b0;
                if (ab_gap > 0) ab_gap = ab_gap - 1;
            end
        end
    end

    // ---------------------------------------------------------------- write source drivers
    reg  [31:0]  wd_st [0:3];
    reg          w_open  [0:3];
    integer      w_nb    [0:3];
    integer      w_ix    [0:3];
    integer      w_bs    [0:3];
    reg  [31:0]  w_a32   [0:3];                               // first beat address of the request being presented
    integer      sel_cnt;
    reg  [31:0]  sel_st;
    reg          tb_wopen;                                    // scoreboard view: a write request is open
    always @(posedge clk) begin : drv_wr
        integer ww, k;
        reg     hs;
        reg [31:0] a, b;
        reg [255:0] dd;
        reg [31:0]  mm;
        if (!rst_n) begin
            t_wq_valid <= 4'd0;
            t_wq_last  <= 4'd0;
            for (ww = 0; ww < 4; ww = ww + 1) begin w_open[ww] = 1'b0; w_ix[ww] = 0; w_nb[ww] = 1; w_bs[ww] = 0; end
            t_wr_sel <= 2'd0;
            sel_cnt = 0;
        end else begin
            for (ww = 0; ww < 4; ww = ww + 1) begin
                hs = t_wq_valid[ww] & d_wq_ready[ww];
                if (hs) begin
                    if (t_wq_last[ww]) w_open[ww] = 1'b0; else w_ix[ww] = w_ix[ww] + 1;
                end
                if (abort_w && abort_react_reset) begin
                    t_wq_valid[ww] <= 1'b0;
                    w_open[ww] = 1'b0;
                end else if (!t_wq_valid[ww] || hs) begin
                    wd_st[ww] = xs(wd_st[ww]);
                    a = wd_st[ww];
                    if (w_open[ww]) begin
                        t_wq_valid[ww] <= (((a >> 8) % 1000) >= wq_gap);
                    end else if (wq_en[ww] && (wq_left[ww] != 0) && (((a >> 8) % 1000) < wq_prob[ww])) begin
                        wd_st[ww] = xs(wd_st[ww]);
                        b = wd_st[ww];
                        w_open[ww] = 1'b1;
                        w_nb[ww]   = wq_bmin[ww] + ((b >> 8) % (wq_bmax[ww] - wq_bmin[ww] + 1));
                        w_bs[ww]   = (b >> 4) % (WMEM - 24);
                        w_a32[ww]  = WBASE + w_bs[ww] * 32;
                        if (waddr_full && b[1]) begin
                            wd_st[ww] = xs(wd_st[ww]);
                            w_a32[ww] = h32(wd_st[ww] ^ b) & 32'hFFFF_FFE0;   // anywhere in the 4 GiB space
                        end
                        w_ix[ww]   = 0;
                        if (wq_left[ww] > 0) wq_left[ww] = wq_left[ww] - 1;
                        t_wq_valid[ww] <= 1'b1;
                    end else begin
                        t_wq_valid[ww] <= 1'b0;
                    end
                    if (w_open[ww]) begin                      // payload of the beat that may be presented (harmless while valid = 0)
                        wd_st[ww] = xs(wd_st[ww]);
                        b = wd_st[ww];
                        for (k = 0; k < 8; k = k + 1) begin
                            wd_st[ww] = xs(wd_st[ww]);
                            dd[32*k +: 32] = wd_st[ww];
                        end
                        wd_st[ww] = xs(wd_st[ww]);
                        case (maskmode)
                            0: mm = 32'hFFFF_FFFF;
                            1: mm = (b[3:0] < 4'd7) ? 32'hFFFF_FFFF : wd_st[ww];
                            default: mm = wd_st[ww];
                        endcase
                        t_wq_data[ww] <= dd;
                        t_wq_mask[ww] <= mm;
                        t_wq_addr[ww] <= w_a32[ww] + (w_ix[ww] + ((force_nonconsec && w_ix[ww] == 1) ? 1 : 0)) * 32 +
                                         (unal_en ? (b[15:11] & 5'h1F) : 5'd0);
                        t_wq_last[ww] <= (w_ix[ww] == w_nb[ww] - 1);
                    end
                end
            end
            // write source select (node_exec stand-in)
            if (wsel_mode == 0) begin
                t_wr_sel <= wsel_fix[1:0];
            end else if (wsel_mode == 1) begin
                if (!tb_wopen && d_wr_outstanding == 6'd0 && !(|(t_wq_valid & d_wq_ready))) begin
                    sel_st = xs(sel_st);
                    if (sel_cnt > 0) sel_cnt = sel_cnt - 1;
                    else begin t_wr_sel <= sel_st[13:12]; sel_cnt = (sel_st >> 16) % 30; end
                end
            end else begin
                sel_st = xs(sel_st);
                if (sel_cnt > 0) sel_cnt = sel_cnt - 1;
                else begin t_wr_sel <= sel_st[13:12]; sel_cnt = (sel_st >> 16) % (wsel_per + 1); end
            end
        end
    end

    // ---------------------------------------------------------------- engine master model: read side
    localparam integer MQN = 128;
    reg  [31:0]  mq_addr  [0:MQN-1];
    integer      mq_beats [0:MQN-1];
    integer      mq_rdy   [0:MQN-1];
    integer      mq_h, mq_t, mq_n, m_bi;
    reg  [31:0]  mr_st;
    reg          m_force_pop;
    always @(posedge clk) begin : model_rd
        integer lat;
        reg [31:0] ba;
        reg [255:0] dd;
        reg         last_v, err_v;
        if (!rst_n) begin
            t_mem_rd_req_ready <= 1'b0;
            t_mrd_valid <= 1'b0; t_mrd_last <= 1'b0; t_mrd_err <= 1'b0;
            mq_h = 0; mq_t = 0; mq_n = 0; m_bi = 0; m_force_pop = 1'b0;
        end else begin
            // request accepted at the master port
            if (d_mem_rd_req_valid && t_mem_rd_req_ready) begin
                mr_st = xs(mr_st);
                lat = m_lmin + ((mr_st >> 8) % (m_lmax - m_lmin + 1));
                mq_addr[mq_t]  = d_mem_rd_req_addr;
                mq_beats[mq_t] = d_mem_rd_req_beats;
                mq_rdy[mq_t]   = cyc + lat;
                mq_t = (mq_t + 1) % MQN;
                mq_n = mq_n + 1;
            end
            // data beat taken by the DUT
            if (t_mrd_valid && d_mem_rd_data_ready) begin
                if (t_mrd_last || m_force_pop) begin
                    if (mq_n > 0) begin mq_h = (mq_h + 1) % MQN; mq_n = mq_n - 1; end
                    m_bi = 0; m_force_pop = 1'b0;
                end else begin
                    m_bi = m_bi + 1;
                end
            end
            if (!t_mrd_valid || d_mem_rd_data_ready) begin
                mr_st = xs(mr_st);
                if (inj_stray_beat && mq_n == 0 && ((mr_st >> 8) % 4 == 0)) begin
                    t_mrd_valid <= 1'b1; t_mrd_data <= pat(32'hDEAD_0000); t_mrd_last <= 1'b1; t_mrd_err <= 1'b0;
                    inj_stray_beat = 1'b0;
                end else if (mq_n > 0 && !m_hold && cyc >= mq_rdy[mq_h] && ((mr_st >> 8) % 1000 < m_pvld)) begin
                    ba     = {mq_addr[mq_h][31:5], 5'd0} + m_bi * 32;
                    dd     = pat(ba);
                    last_v = (m_bi == mq_beats[mq_h] - 1);
                    err_v  = err_en && err_fn(mq_addr[mq_h]);
                    if (inj_early_last && mq_beats[mq_h] >= 3 && m_bi == 1) begin
                        last_v = 1'b1; inj_early_last = 1'b0;
                    end
                    if (inj_missing_last && last_v && mq_beats[mq_h] >= 2) begin
                        last_v = 1'b0; inj_missing_last = 1'b0; m_force_pop = 1'b1;
                    end
                    if (inj_extra_beat && last_v) begin
                        last_v = 1'b0; inj_extra_beat = 1'b0;
                        mq_beats[mq_h] = mq_beats[mq_h] + 1;
                    end
                    t_mrd_valid <= 1'b1; t_mrd_data <= dd; t_mrd_last <= last_v; t_mrd_err <= err_v;
                end else begin
                    t_mrd_valid <= 1'b0;
                end
            end
            mr_st = xs(mr_st);
            t_mem_rd_req_ready <= (((mr_st >> 8) % 1000) < m_prdy) && (mq_n < MQN - 8);
        end
    end
    always @(posedge clk) if (d_mem_rd_req_valid) mrq_seen = 1'b1;

    // ---------------------------------------------------------------- engine master model: write side
    reg  [255:0] ddr_mem [0:WMEM-1];
    reg  [255:0] ref_mem [0:WMEM-1];
    integer      wc_rdy  [0:127];
    reg          wc_err  [0:127];
    integer      wc_h, wc_t, wc_n;
    reg  [31:0]  mw_st;
    reg          w_in_req;
    reg  [31:0]  wreq_first;
    always @(posedge clk) begin : model_wr
        integer idx, bb, lat;
        if (!rst_n) begin
            t_mem_wr_ready <= 1'b0; t_mem_wr_rsp_done <= 1'b0; t_mem_wr_rsp_error <= 1'b0;
            wc_h = 0; wc_t = 0; wc_n = 0; w_in_req = 1'b0;
        end else begin
            if (d_mem_wr_valid && t_mem_wr_ready) begin
                idx = ((d_mem_wr_addr - WBASE) >> 5);
                if (d_mem_wr_addr >= WBASE && idx < WMEM) begin
                    for (bb = 0; bb < 32; bb = bb + 1)
                        if (d_mem_wr_mask[bb]) ddr_mem[idx][8*bb +: 8] = d_mem_wr_data[8*bb +: 8];
                end
                if (!w_in_req) wreq_first = d_mem_wr_addr;
                if (d_mem_wr_last) begin
                    mw_st = xs(mw_st);
                    lat = m_wlmin + ((mw_st >> 8) % (m_wlmax - m_wlmin + 1));
                    wc_rdy[wc_t] = cyc + lat;
                    wc_err[wc_t] = werr_en && werr_fn(wreq_first);
                    wc_t = (wc_t + 1) % 128;
                    wc_n = wc_n + 1;
                    w_in_req = 1'b0;
                end else begin
                    w_in_req = 1'b1;
                end
            end
            mw_st = xs(mw_st);
            t_mem_wr_rsp_done  <= 1'b0;
            t_mem_wr_rsp_error <= 1'b0;
            if (inj_stray_done && wc_n == 0) begin
                t_mem_wr_rsp_done <= 1'b1;
                inj_stray_done = 1'b0;
            end else if (inj_err_alone && wc_n > 0) begin
                t_mem_wr_rsp_error <= 1'b1;                     // error without a done pulse
                inj_err_alone = 1'b0;
            end else if (wc_n > 0 && cyc >= wc_rdy[wc_h] && (((mw_st >> 8) % 1000) < m_pcdone)) begin
                t_mem_wr_rsp_done  <= 1'b1;
                t_mem_wr_rsp_error <= wc_err[wc_h];
                wc_h = (wc_h + 1) % 128;
                wc_n = wc_n - 1;
            end
            mw_st = xs(mw_st);
            t_mem_wr_ready <= (((mw_st >> 8) % 1000) < m_pwrdy);
        end
    end
    always @(posedge clk) if (t_mem_wr_rsp_error && !t_mem_wr_rsp_done) err_alone_cap <= d_wr_err;

    // ---------------------------------------------------------------- scoreboard / monitor
    localparam integer EXN = 256;
    reg  [31:0]  ex_addr  [0:5*EXN-1];                        // [r*EXN + i]
    integer      ex_beats [0:5*EXN-1];
    integer      ex_h [0:4];
    integer      ex_t [0:4];
    integer      ex_bi[0:4];
    localparam integer GQN = 1024;                            // grant order queue
    reg  [31:0]  gq_addr  [0:GQN-1];
    integer      gq_beats [0:GQN-1];
    integer      gq_id    [0:GQN-1];
    integer      gq_t, gq_rq_h, gq_dt_h;
    integer      out_cnt [0:4];
    integer      out_tot;
    integer      peak    [0:4];
    integer      peak_tot;
    integer      grant_cnt [0:4];
    localparam integer WXN = 4096;
    reg  [31:0]  wx_addr [0:WXN-1];
    reg  [255:0] wx_data [0:WXN-1];
    reg  [31:0]  wx_mask [0:WXN-1];
    reg          wx_last [0:WXN-1];
    reg          wx_term [0:WXN-1];                            // terminator beat: data not compared
    integer      wx_t, wx_h;
    integer      wo_own [0:WXN-1];
    integer      wo_t, wo_h;
    integer      orph_w;
    reg          tb_wopen_q;
    integer      tb_wowner;
    reg  [31:0]  tb_wlast_addr;
    integer      tb_wstarted, tb_wdone;
    reg          blocked;
    integer      rd_beats, wr_beats, rd_reqs, wr_reqs, n_aborts, n_rd_err, n_wr_err, n_term, n_stall_cycles, n_unal;
    integer      n_rderr_r [0:4];                             // error beats delivered per requester
    integer      n_wrerr_w [0:3];                             // error completions delivered per write source
    reg          prev_hold_rd;
    reg  [255:0] prev_rd_data;
    reg          prev_rd_last, prev_rd_err;
    reg  [4:0]   prev_rd_vld;
    reg          prev_hold0;
    reg  [255:0] prev_rd0_data;
    reg          prev_rd0_last, prev_rd0_err;
    reg          prev_mrq_hold;
    reg  [31:0]  prev_mrq_addr;
    reg  [15:0]  prev_mrq_beats;
    reg          prev_mwr_hold;
    reg  [31:0]  prev_mwr_addr, prev_mwr_mask;
    reg  [255:0] prev_mwr_data;
    reg          prev_mwr_last;
    reg          prev_prog;                                   // expected progress pulse (registered one cycle in the DUT)
    integer      wpeak;                                       // peak of started - completed write requests
    integer      idle_watch;
    integer      gnt_seq [0:63];                               // first grants after a phase start (fairness test)
    integer      gnt_seq_n;
    reg          gnt_rec;

    always @(posedge clk) begin : monitor
        integer mr_, ww, bb, id, exp_i;
        reg [31:0]  ba;
        reg [255:0] ed;
        reg         el, ee;
        reg         exp_idle, exp_r0idle, any_ex14;
        reg [3:0]   wacc;
        if (!rst_n) begin
            for (mr_ = 0; mr_ < 5; mr_ = mr_ + 1) begin
                ex_h[mr_] = 0; ex_t[mr_] = 0; ex_bi[mr_] = 0; out_cnt[mr_] = 0;
            end
            out_tot = 0; gq_t = 0; gq_rq_h = 0; gq_dt_h = 0;
            wx_t = 0; wx_h = 0; wo_t = 0; wo_h = 0; orph_w = 0; tb_wopen_q = 1'b0; tb_wopen = 1'b0; tb_wowner = 0;
            tb_wstarted = 0; tb_wdone = 0; blocked = 1'b0;
            prev_hold_rd = 1'b0; prev_rd_vld = 5'd0; prev_hold0 = 1'b0; prev_mrq_hold = 1'b0; prev_mwr_hold = 1'b0;
            prev_prog = 1'b0;
            idle_watch = 0;
        end else if (sb_en) begin
            // ---------------------------------------------------- status of this cycle against the TB state before this edge
            check(d_rd_outstanding === out_tot[5:0], "rd_outstanding equals TB count");
            check(d_wr_outstanding === (tb_wstarted - tb_wdone), "wr_outstanding equals TB count");
            check((tb_wstarted - tb_wdone) <= WR_CAP, "outstanding write requests never exceed WR_CAP");
            if ((tb_wstarted - tb_wdone) > wpeak) wpeak = tb_wstarted - tb_wdone;
            check(d_progress === prev_prog, "progress is the registered OR of the master port events");
            prev_prog = (d_mem_rd_req_valid && t_mem_rd_req_ready) || (t_mrd_valid && d_mem_rd_data_ready) ||
                        (d_mem_wr_valid && t_mem_wr_ready) || t_mem_wr_rsp_done;
            any_ex14 = (ex_h[1] != ex_t[1]) || (ex_h[2] != ex_t[2]) || (ex_h[3] != ex_t[3]) || (ex_h[4] != ex_t[4]);
            exp_idle = !blocked && !any_ex14 && (out_cnt[1] == 0) && (out_cnt[2] == 0) && (out_cnt[3] == 0) && (out_cnt[4] == 0)
                       && (tb_wstarted == tb_wdone);
            exp_r0idle = (out_cnt[0] == 0) && (ex_h[0] == ex_t[0]);
            check(d_idle === exp_idle, "idle equals TB expectation");
            check(d_r0_idle === exp_r0idle, "r0_idle equals TB expectation");
            if (chk_fault) check(d_fault === 1'b0 && d_fault_code === 8'h00, "no fault in a clean phase");
            check((^{d_rq_ready, d_rd_valid, d_wq_ready, d_wr_done, d_wr_err, d_mem_rd_req_valid, d_mem_rd_data_ready,
                     d_mem_wr_valid, d_idle, d_r0_idle, d_fault}) !== 1'bx, "control outputs are not X");
            if (blocked) begin
                check(!(|(t_rq_valid & d_rq_ready)), "no read grant while aborting");
                check(!(|(t_wq_valid & d_wq_ready)), "no write beat while aborting");
            end

            // ---------------------------------------------------- A. read grants
            check($onehot0(d_rq_ready), "at most one grant per cycle");
            for (mr_ = 0; mr_ < 5; mr_ = mr_ + 1) begin
                if (t_rq_valid[mr_] && d_rq_ready[mr_]) begin
                    if (t_rq_beats[mr_] == 0 || t_rq_beats[mr_] > ((mr_ == 0) ? R0LIM : MAX_BEATS)) begin
                        check(1'b0, "illegal request granted in a clean phase");
                    end else begin
                        check(out_cnt[mr_] < capof(mr_), "grant only below the per-requester cap");
                        check(out_tot < TAG_DEPTH, "grant only below the total cap");
                        ex_addr[mr_*EXN + (ex_t[mr_] % EXN)]  = {t_rq_addr[mr_][31:5], 5'd0};
                        ex_beats[mr_*EXN + (ex_t[mr_] % EXN)] = t_rq_beats[mr_];
                        ex_t[mr_] = ex_t[mr_] + 1;
                        gq_addr[gq_t % GQN]  = {t_rq_addr[mr_][31:5], 5'd0};
                        gq_beats[gq_t % GQN] = t_rq_beats[mr_];
                        gq_id[gq_t % GQN]    = mr_;
                        gq_t = gq_t + 1;
                        out_cnt[mr_] = out_cnt[mr_] + 1;
                        out_tot = out_tot + 1;
                        if (out_cnt[mr_] > peak[mr_]) peak[mr_] = out_cnt[mr_];
                        if (out_tot > peak_tot) peak_tot = out_tot;
                        grant_cnt[mr_] = grant_cnt[mr_] + 1;
                        rd_reqs = rd_reqs + 1;
                        if (t_rq_addr[mr_][4:0] != 5'd0) n_unal = n_unal + 1;
                        if (gnt_rec && gnt_seq_n < 64) begin gnt_seq[gnt_seq_n] = mr_; gnt_seq_n = gnt_seq_n + 1; end
                        check(ex_t[mr_] - ex_h[mr_] < EXN - 2, "TB expectation queue not overflowing");
                    end
                end
            end

            // ---------------------------------------------------- B. master request port
            if (d_mem_rd_req_valid) begin
                check(d_mem_rd_req_addr[4:0] == 5'd0, "master read address is beat aligned");
                check(d_mem_rd_req_beats[15:5] == 11'd0 && d_mem_rd_req_beats[4:0] != 5'd0 && d_mem_rd_req_beats <= MAX_BEATS, "master read beats in 1..MAX_BEATS");
            end
            if (prev_mrq_hold) begin
                check(d_mem_rd_req_valid && d_mem_rd_req_addr == prev_mrq_addr && d_mem_rd_req_beats == prev_mrq_beats, "read request held stable until ready");
            end
            prev_mrq_hold = d_mem_rd_req_valid && !t_mem_rd_req_ready;
            prev_mrq_addr = d_mem_rd_req_addr; prev_mrq_beats = d_mem_rd_req_beats;
            if (d_mem_rd_req_valid && t_mem_rd_req_ready) begin
                if (gq_rq_h == gq_t) check(1'b0, "master request without a granted request");
                else begin
                    check(d_mem_rd_req_addr == gq_addr[gq_rq_h % GQN], "master request address in grant order");
                    check(d_mem_rd_req_beats == gq_beats[gq_rq_h % GQN], "master request beats in grant order");
                    gq_rq_h = gq_rq_h + 1;
                end
            end

            // ---------------------------------------------------- C. master data port (tag routing, outstanding counts)
            if (t_mrd_valid && !d_mem_rd_data_ready) n_stall_cycles = n_stall_cycles + 1;
            if (t_mrd_valid && d_mem_rd_data_ready) begin
                if (gq_dt_h == gq_t) begin
                    check(1'b0, "model returned a beat without an outstanding request");
                end else if (t_mrd_last) begin
                    id = gq_id[gq_dt_h % GQN];
                    out_cnt[id] = out_cnt[id] - 1;
                    out_tot = out_tot - 1;
                    gq_dt_h = gq_dt_h + 1;
                end
            end

            // ---------------------------------------------------- D. beats presented to the requesters
            if (prev_hold_rd) begin
                check(d_rd_data === prev_rd_data && d_rd_last === prev_rd_last && d_rd_error === prev_rd_err &&
                      (d_rd_valid[4:1] === prev_rd_vld[4:1]), "shared bus beat held until taken");
            end
            if (prev_hold0) begin
                check(d_rd_valid_0 === 1'b1 && d_rd0_data === prev_rd0_data && d_rd0_last === prev_rd0_last && d_rd0_error === prev_rd0_err,
                      "R0 beat held until taken");
            end
            check($onehot0(d_rd_valid[4:1]), "shared bus: one owner at a time");
            for (mr_ = 0; mr_ < 5; mr_ = mr_ + 1) begin
                if (d_rd_valid[mr_]) begin
                    if (ex_h[mr_] == ex_t[mr_]) begin
                        check(1'b0, "beat presented to a requester without an expectation");
                    end else if (t_rd_ready[mr_]) begin
                        exp_i = mr_*EXN + (ex_h[mr_] % EXN);
                        ba = ex_addr[exp_i] + ex_bi[mr_] * 32;
                        ed = pat(ba);
                        el = (ex_bi[mr_] == ex_beats[exp_i] - 1);
                        ee = err_en && err_fn(ex_addr[exp_i]);
                        if (mr_ == 0) begin
                            check(d_rd0_data === ed, "R0 beat data");
                            check(d_rd0_last === el, "R0 beat last");
                            check(d_rd0_error === ee, "R0 beat error");
                        end else begin
                            check(d_rd_data === ed, "shared bus beat data");
                            check(d_rd_last === el, "shared bus beat last");
                            check(d_rd_error === ee, "shared bus beat error");
                        end
                        rd_beats = rd_beats + 1;
                        if (ee) begin n_rd_err = n_rd_err + 1; n_rderr_r[mr_] = n_rderr_r[mr_] + 1; end
                        if (el) begin ex_h[mr_] = ex_h[mr_] + 1; ex_bi[mr_] = 0; end
                        else ex_bi[mr_] = ex_bi[mr_] + 1;
                    end
                end
            end
            prev_hold_rd = (|d_rd_valid[4:1]) && !(|(d_rd_valid[4:1] & t_rd_ready[4:1])) && !abort_w;
            prev_rd_data = d_rd_data; prev_rd_last = d_rd_last; prev_rd_err = d_rd_error; prev_rd_vld = d_rd_valid;
            prev_hold0 = d_rd_valid_0 && !t_rd_ready[0] && !abort_w;
            prev_rd0_data = d_rd0_data; prev_rd0_last = d_rd0_last; prev_rd0_err = d_rd0_error;

            // ---------------------------------------------------- E. write beats taken from the sources
            wacc = t_wq_valid & d_wq_ready;
            check($onehot0(d_wq_ready), "at most one write source ready");
            for (ww = 0; ww < 4; ww = ww + 1) begin
                if (wacc[ww]) begin
                    if (tb_wopen_q) check(tb_wowner == ww, "an open write request stays with its source");
                    wx_addr[wx_t % WXN] = {t_wq_addr[ww][31:5], 5'd0};
                    wx_data[wx_t % WXN] = t_wq_data[ww];
                    wx_mask[wx_t % WXN] = t_wq_mask[ww];
                    wx_last[wx_t % WXN] = t_wq_last[ww];
                    wx_term[wx_t % WXN] = 1'b0;
                    wx_t = wx_t + 1;
                    if (!tb_wopen_q) begin tb_wstarted = tb_wstarted + 1; tb_wowner = ww; wr_reqs = wr_reqs + 1; end
                    if ((t_wq_addr[ww] >= WBASE) && (((t_wq_addr[ww] - WBASE) >> 5) < WMEM)) begin
                        for (bb = 0; bb < 32; bb = bb + 1)
                            if (t_wq_mask[ww][bb]) ref_mem[(t_wq_addr[ww] - WBASE) >> 5][8*bb +: 8] = t_wq_data[ww][8*bb +: 8];
                    end
                    tb_wlast_addr = {t_wq_addr[ww][31:5], 5'd0};
                    wr_beats = wr_beats + 1;
                    if (t_wq_last[ww]) begin
                        wo_own[wo_t % WXN] = ww; wo_t = wo_t + 1; tb_wopen_q = 1'b0;
                    end else begin
                        tb_wopen_q = 1'b1;
                    end
                end
            end
            tb_wopen = tb_wopen_q;

            // ---------------------------------------------------- F. master write port
            if (d_mem_wr_valid) check(d_mem_wr_addr[4:0] == 5'd0, "master write address is beat aligned");
            if (prev_mwr_hold) begin
                check(d_mem_wr_valid && d_mem_wr_addr == prev_mwr_addr && d_mem_wr_data === prev_mwr_data &&
                      d_mem_wr_mask == prev_mwr_mask && d_mem_wr_last === prev_mwr_last, "write beat held stable until ready");
            end
            prev_mwr_hold = d_mem_wr_valid && !t_mem_wr_ready;
            prev_mwr_addr = d_mem_wr_addr; prev_mwr_data = d_mem_wr_data; prev_mwr_mask = d_mem_wr_mask; prev_mwr_last = d_mem_wr_last;
            if (d_mem_wr_valid && t_mem_wr_ready) begin
                if (wx_h == wx_t) check(1'b0, "master write beat without an accepted source beat");
                else begin
                    check(d_mem_wr_addr == wx_addr[wx_h % WXN], "master write address in source order");
                    check(d_mem_wr_mask == wx_mask[wx_h % WXN], "master write mask unchanged (byte enable)");
                    check(d_mem_wr_last === wx_last[wx_h % WXN], "master write last");
                    if (!wx_term[wx_h % WXN]) check(d_mem_wr_data === wx_data[wx_h % WXN], "master write data in source order");
                    wx_h = wx_h + 1;
                end
            end

            // ---------------------------------------------------- G. write completions
            if (t_mem_wr_rsp_done) begin
                if (orph_w > 0) begin
                    orph_w = orph_w - 1;
                    check(d_wr_done == 4'd0 && d_wr_err == 4'd0, "orphan write completion is consumed, not delivered");
                end else if (wo_h == wo_t) begin
                    check(1'b0, "model completed a write request that is not outstanding");
                end else begin
                    id = wo_own[wo_h % WXN];
                    for (ww = 0; ww < 4; ww = ww + 1) begin
                        check(d_wr_done[ww] === (ww == id), "write completion routed to the owner of the oldest request");
                        check(d_wr_err[ww] === ((ww == id) && t_mem_wr_rsp_error), "write error forwarded with the completion");
                    end
                    if (t_mem_wr_rsp_error) begin n_wr_err = n_wr_err + 1; n_wrerr_w[id] = n_wrerr_w[id] + 1; end
                    wo_h = wo_h + 1;
                end
                tb_wdone = tb_wdone + 1;
            end else begin
                check(d_wr_done == 4'd0, "no completion pulse without a master completion");
                if (!t_mem_wr_rsp_error) check(d_wr_err == 4'd0, "no error pulse without a master error");
            end

            // ---------------------------------------------------- H. abort: cutoff after this edge
            if (abort_w) begin
                n_aborts = n_aborts + 1;
                for (mr_ = 0; mr_ < 5; mr_ = mr_ + 1) begin ex_h[mr_] = ex_t[mr_]; ex_bi[mr_] = 0; end
                prev_hold_rd = 1'b0; prev_hold0 = 1'b0;
                if (tb_wopen_q) begin                          // the DUT terminates the cut request with a mask-0 last beat
                    wx_addr[wx_t % WXN] = tb_wlast_addr + 32'd32;
                    wx_data[wx_t % WXN] = 256'd0;
                    wx_mask[wx_t % WXN] = 32'd0;
                    wx_last[wx_t % WXN] = 1'b1;
                    wx_term[wx_t % WXN] = 1'b1;
                    wx_t = wx_t + 1;
                    wo_own[wo_t % WXN] = tb_wowner; wo_t = wo_t + 1;
                    tb_wopen_q = 1'b0; tb_wopen = 1'b0;
                    n_term = n_term + 1;
                end
                orph_w = orph_w + (wo_t - wo_h);
                wo_h = wo_t;
                blocked = 1'b1;
            end else if (blocked && d_rd_outstanding == 6'd0 && d_wr_outstanding == 6'd0) begin
                blocked = 1'b0;
            end

            // ---------------------------------------------------- watchdog
            if (d_progress || (d_idle && d_r0_idle)) idle_watch = 0; else idle_watch = idle_watch + 1;
            if (idle_watch > 20000) begin
                check(1'b0, "deadlock: no progress for 20000 cycles");
                idle_watch = 0;
            end
        end
    end

    // ---------------------------------------------------------------- phase helpers (falling edge)
    task cfg_defaults;
        integer i2;
        begin
            for (i2 = 0; i2 < 5; i2 = i2 + 1) begin
                rq_en[i2] = 1'b0; rq_prob[i2] = 500; rq_bmin[i2] = 1; rq_bmax[i2] = 4; rq_left[i2] = -1; rd_prob[i2] = 1000;
            end
            for (i2 = 0; i2 < 4; i2 = i2 + 1) begin
                wq_en[i2] = 1'b0; wq_prob[i2] = 500; wq_bmin[i2] = 1; wq_bmax[i2] = 1; wq_left[i2] = -1;
            end
            r0_slow = 1'b0; wq_gap = 0; wsel_mode = 1; wsel_fix = 0; wsel_per = 20; maskmode = 1; unal_en = 1'b0; addr_full = 1'b0; waddr_full = 1'b0;
            m_prdy = 1000; m_lmin = 0; m_lmax = 0; m_pvld = 1000; m_hold = 1'b0; err_en = 1'b0;
            m_pwrdy = 1000; m_wlmin = 0; m_wlmax = 0; m_pcdone = 1000; werr_en = 1'b0;
            ab_en = 1'b0; ab_per = 2000; ab_lmax = 4; chk_fault = 1'b1; force_nonconsec = 1'b0;
            inj_stray_beat = 1'b0; inj_early_last = 1'b0; inj_missing_last = 1'b0; inj_extra_beat = 1'b0;
            inj_stray_done = 1'b0; inj_err_alone = 1'b0;
        end
    endtask
    task wcyc(input integer n);
        begin repeat (n) @(negedge clk); end
    endtask
    task stop_traffic;
        integer i2;
        begin
            for (i2 = 0; i2 < 5; i2 = i2 + 1) rq_en[i2] = 1'b0;
            for (i2 = 0; i2 < 4; i2 = i2 + 1) wq_en[i2] = 1'b0;
            ab_en = 1'b0; m_hold = 1'b0;
        end
    endtask
    // wait until nothing is pending anywhere (all expectations met, DUT idle)
    task drain(input [8*40-1:0] what);
        integer t;
        reg ok;
        begin
            stop_traffic;
            t = 0;
            ok = 1'b0;
            while (!ok && t < 200000) begin
                @(negedge clk);
                t = t + 1;
                ok = d_idle && d_r0_idle && (out_tot == 0) && (tb_wstarted == tb_wdone) && !(|t_rq_valid) && !(|t_wq_valid) &&
                     (ex_h[0] == ex_t[0]) && (ex_h[1] == ex_t[1]) && (ex_h[2] == ex_t[2]) && (ex_h[3] == ex_t[3]) && (ex_h[4] == ex_t[4]) &&
                     (wo_h == wo_t) && (wx_h == wx_t) && (orph_w == 0) && !blocked && !tb_wopen && !d_mem_rd_req_valid && !d_mem_wr_valid;
            end
            check(ok, what);
            wcyc(4);
        end
    endtask
    task check_mem(input [8*40-1:0] what);
        integer i2;
        reg okm;
        begin
            okm = 1'b1;
            for (i2 = 0; i2 < WMEM; i2 = i2 + 1) if (ddr_mem[i2] !== ref_mem[i2]) okm = 1'b0;
            check(okm, what);
        end
    endtask
    task init_mem;
        integer i2;
        begin
            for (i2 = 0; i2 < WMEM; i2 = i2 + 1) begin ddr_mem[i2] = 256'd0; ref_mem[i2] = 256'd0; end
        end
    endtask
    task do_reset(input integer n);
        begin
            @(negedge clk);
            rst_n = 1'b0;
            wcyc(n);
            rst_n = 1'b1;
            wcyc(3);
        end
    endtask
    task pulse_abort(input integer n);
        begin
            @(negedge clk);
            t_abort_man = 1'b1;
            repeat (n) @(negedge clk);
            t_abort_man = 1'b0;
        end
    endtask
    task force_req(input integer rr, input [31:0] a, input integer b);
        begin
            @(negedge clk);
            frc_a[rr] = a; frc_b[rr] = b; frc_v[rr] = 1'b1;
            while (frc_v[rr]) @(negedge clk);
        end
    endtask

    function err_cov_ok(input integer unused_arg);              // every requester saw >= 3 error beats and every source >= 3 error completions
        begin
            err_cov_ok = (n_rderr_r[0] >= 3) && (n_rderr_r[1] >= 3) && (n_rderr_r[2] >= 3) && (n_rderr_r[3] >= 3) && (n_rderr_r[4] >= 3) &&
                         (n_wrerr_w[0] >= 3) && (n_wrerr_w[1] >= 3) && (n_wrerr_w[2] >= 3) && (n_wrerr_w[3] >= 3);
        end
    endfunction

    // regime k: memory behaviour, consumer behaviour and write source behaviour of a random chunk
    task regime(input integer k);
        begin
            case (k % 8)
                0: begin m_prdy = 1000; m_lmin = 0;  m_lmax = 0;  m_pvld = 1000; m_pwrdy = 1000; m_wlmin = 0; m_wlmax = 0;  m_pcdone = 1000; end
                1: begin m_prdy = 700;  m_lmin = 2;  m_lmax = 8;  m_pvld = 800;  m_pwrdy = 700;  m_wlmin = 1; m_wlmax = 6;  m_pcdone = 800;  end
                2: begin m_prdy = 300;  m_lmin = 8;  m_lmax = 24; m_pvld = 400;  m_pwrdy = 300;  m_wlmin = 3; m_wlmax = 40; m_pcdone = 300;  end
                3: begin m_prdy = 1000; m_lmin = 10; m_lmax = 40; m_pvld = 1000; m_pwrdy = 1000; m_wlmin = 20; m_wlmax = 60; m_pcdone = 1000; end
                4: begin m_prdy = 100;  m_lmin = 0;  m_lmax = 4;  m_pvld = 200;  m_pwrdy = 150;  m_wlmin = 0; m_wlmax = 3;  m_pcdone = 150;  end
                5: begin m_prdy = 900;  m_lmin = 0;  m_lmax = 16; m_pvld = 900;  m_pwrdy = 900;  m_wlmin = 0; m_wlmax = 16; m_pcdone = 900;  end
                6: begin m_prdy = 500;  m_lmin = 4;  m_lmax = 12; m_pvld = 600;  m_pwrdy = 500;  m_wlmin = 2; m_wlmax = 10; m_pcdone = 500;  end
                default: begin m_prdy = 800; m_lmin = 12; m_lmax = 16; m_pvld = 1000; m_pwrdy = 800; m_wlmin = 12; m_wlmax = 16; m_pcdone = 700; end
            endcase
            rd_prob[0] = (k % 3 == 0) ? 1000 : ((k % 3 == 1) ? 700 : 150);
            rd_prob[1] = (k % 5 == 0) ? 1000 : 800;
            rd_prob[2] = (k % 4 == 0) ? 1000 : 600;
            rd_prob[3] = (k % 7 == 0) ? 300 : 950;
            rd_prob[4] = (k % 6 == 0) ? 200 : 900;
            r0_slow = (k % 5 == 4);
            wq_gap  = (k % 3 == 2) ? 300 : ((k % 3 == 1) ? 100 : 0);
            wsel_mode = (k % 4 == 3) ? 2 : 1;
            wsel_per  = 5 + (k % 4) * 20;
            maskmode = k % 3;
        end
    endtask
    task rand_traffic_on(input integer k);
        integer i2;
        begin
            for (i2 = 0; i2 < 5; i2 = i2 + 1) begin
                rq_en[i2]   = 1'b1;
                rq_left[i2] = -1;
                rq_prob[i2] = 200 + ((k + 3 * i2) % 5) * 200;
            end
            rq_bmin[0] = 1; rq_bmax[0] = R0LIM;
            rq_bmin[1] = 1; rq_bmax[1] = 8;
            rq_bmin[2] = 1; rq_bmax[2] = (k % 4 == 0) ? 16 : 2;
            rq_bmin[3] = 1; rq_bmax[3] = 16;
            rq_bmin[4] = 1; rq_bmax[4] = (k % 2 == 0) ? 8 : 16;
            for (i2 = 0; i2 < 4; i2 = i2 + 1) begin
                wq_en[i2]   = 1'b1;
                wq_left[i2] = -1;
                wq_prob[i2] = 200 + ((k + i2) % 4) * 250;
                wq_bmin[i2] = 1;
                wq_bmax[i2] = ((k + i2) % 3 == 0) ? 16 : (((k + i2) % 3 == 1) ? 4 : 1);
                if (wq_bmax[i2] > MAX_BEATS) wq_bmax[i2] = MAX_BEATS;
            end
        end
    endtask

    // ---------------------------------------------------------------- main sequence
    integer nb_target;
    integer i, k, gi, tt, rd0, wr0, c0, c1, chunk, nerr0, nwerr0, nab0, nterm0, nstall0, nmem, rotn;
    reg     okk;
    reg [6:0] why_s;
    initial begin : main
        integer nbp;
        if (!$value$plusargs("NBEATS=%d", nbp)) nbp = NBEATS_DEF;
        nb_target = nbp;
        $display("TB_P10_DDRMUX: DUT parameters CAP0..4=%0d,%0d,%0d,%0d,%0d TAG_DEPTH=%0d R0_FIFO_DEPTH=%0d MAX_BEATS=%0d WR_CAP=%0d, NBEATS=%0d",
                 CAP0, CAP1, CAP2, CAP3, CAP4, TAG_DEPTH, R0_FIFO_DEPTH, MAX_BEATS, WR_CAP, nbp);
        for (i = 0; i < 5; i = i + 1) begin rq_st[i] = 32'h1111_0001 + 32'h0101 * i; cs_st[i] = 32'h2222_0003 + 32'h0301 * i; end
        for (i = 0; i < 4; i = i + 1) wd_st[i] = 32'h3333_0005 + 32'h0505 * i;
        mr_st = 32'h4444_0007; mw_st = 32'h5555_0009; sel_st = 32'h6666_000B; ab_st = 32'h7777_000D;
        abort_react_reset = 1'b0;
        rd_beats = 0; wr_beats = 0; rd_reqs = 0; wr_reqs = 0; n_aborts = 0; n_rd_err = 0; n_wr_err = 0;
        n_term = 0; n_stall_cycles = 0; n_unal = 0;
        for (i = 0; i < 5; i = i + 1) begin peak[i] = 0; grant_cnt[i] = 0; frc_a[i] = 32'd0; frc_b[i] = 8'd1; n_rderr_r[i] = 0; end
        for (i = 0; i < 4; i = i + 1) n_wrerr_w[i] = 0;
        frc_v = 5'd0; mrq_seen = 1'b0; err_alone_cap = 4'd0;
        peak_tot = 0; gnt_rec = 1'b0; gnt_seq_n = 0; wpeak = 0;
        t_abort_man = 1'b0;
        init_mem;
        cfg_defaults;
        sb_en = 1'b1;
        rst_n = 1'b0;
        wcyc(6);
        rst_n = 1'b1;
        wcyc(5);

        // ======================================================== T1 smoke: requests of every requester, writes of every source
        for (i = 0; i < 5; i = i + 1) begin
            rq_en[i] = 1'b1; rq_left[i] = 6; rq_prob[i] = 300; rq_bmin[i] = 1; rq_bmax[i] = (i == 0) ? R0LIM : 7;
            rd_prob[i] = 700;
        end
        for (i = 0; i < 4; i = i + 1) begin wq_en[i] = 1'b1; wq_left[i] = 5; wq_prob[i] = 300; wq_bmin[i] = 1; wq_bmax[i] = 3; end
        m_prdy = 500; m_lmin = 1; m_lmax = 6; m_pvld = 700; m_pwrdy = 600; m_wlmin = 1; m_wlmax = 5; m_pcdone = 700;
        c0 = cyc;
        while ((rq_left[0] != 0 || rq_left[1] != 0 || rq_left[2] != 0 || rq_left[3] != 0 || rq_left[4] != 0 ||
                wq_left[0] != 0 || wq_left[1] != 0 || wq_left[2] != 0 || wq_left[3] != 0) && (cyc - c0) < 20000) @(negedge clk);
        drain("T1 drain");
        check(rd_reqs == 30 && wr_reqs == 20, "T1 request counts");
        check_mem("T1 memory image");
        $display("TB_P10_DDRMUX: T1 smoke done (%0d read requests, %0d write requests)", rd_reqs, wr_reqs);

        // ======================================================== T2 throughput with an ideal memory
        cfg_defaults;
        rq_en[2] = 1'b1; rq_prob[2] = 1000; rq_bmin[2] = 1; rq_bmax[2] = 1; rq_left[2] = 20000;
        m_lmin = 2; m_lmax = 2;
        rd0 = rd_beats; c0 = cyc;
        while (rq_left[2] != 0) @(negedge clk);
        drain("T2a drain");
        c1 = cyc;
        $display("TB_P10_DDRMUX: T2a 1-beat requests: %0d beats in %0d cycles", rd_beats - rd0, c1 - c0);
        check((rd_beats - rd0) == 20000, "T2a beat count");
        check((c1 - c0) <= 20000 + 60, "T2a one request and one beat per cycle sustained (1-beat requests)");
        cfg_defaults;
        rq_en[1] = 1'b1; rq_prob[1] = 1000; rq_bmin[1] = 2; rq_bmax[1] = 2; rq_left[1] = 5000; m_lmin = 2; m_lmax = 2;
        rd0 = rd_beats; c0 = cyc;
        while (rq_left[1] != 0) @(negedge clk);
        drain("T2b drain");
        c1 = cyc;
        $display("TB_P10_DDRMUX: T2b 2-beat requests: %0d beats in %0d cycles", rd_beats - rd0, c1 - c0);
        check((rd_beats - rd0) == 10000, "T2b beat count");
        check((c1 - c0) <= 10000 + 60, "T2b one beat per cycle sustained (2-beat requests)");
        cfg_defaults;
        wsel_mode = 0; wsel_fix = 2;
        wq_en[2] = 1'b1; wq_prob[2] = 1000; wq_bmin[2] = 1; wq_bmax[2] = 1; wq_left[2] = 10000; maskmode = 2;
        wr0 = wr_beats; c0 = cyc;
        while (wq_left[2] != 0) @(negedge clk);
        drain("T2c drain");
        c1 = cyc;
        $display("TB_P10_DDRMUX: T2c 1-beat writes: %0d beats in %0d cycles", wr_beats - wr0, c1 - c0);
        check((wr_beats - wr0) == 10000, "T2c beat count");
        if (WR_CAP >= 4) check((c1 - c0) <= 10000 + 60, "T2c one write beat per cycle sustained");
        check_mem("T2 memory image");

        // ======================================================== T3 outstanding caps: one requester at a time with the data held back, then all together
        for (gi = 0; gi < 5; gi = gi + 1) begin
            cfg_defaults;
            rq_en[gi] = 1'b1; rq_prob[gi] = 1000; rq_bmin[gi] = 1; rq_bmax[gi] = 2; rq_left[gi] = -1;
            m_hold = 1'b1;
            for (i = 0; i < 5; i = i + 1) peak[i] = 0;
            wcyc(120);
            check(peak[gi] == ((capof(gi) < TAG_DEPTH) ? capof(gi) : TAG_DEPTH), "T3 per-requester cap reached exactly and not exceeded");
            check(d_rd_outstanding == ((capof(gi) < TAG_DEPTH) ? capof(gi) : TAG_DEPTH), "T3 rd_outstanding at the cap");
            check(!(t_rq_valid[gi] && d_rq_ready[gi]), "T3 request not granted at the cap");
            m_hold = 1'b0;
            rq_en[gi] = 1'b0;
            drain("T3 drain");
        end
        cfg_defaults;
        for (i = 0; i < 5; i = i + 1) begin rq_en[i] = 1'b1; rq_prob[i] = 1000; rq_bmin[i] = 1; rq_bmax[i] = 2; peak[i] = 0; end
        m_hold = 1'b1;
        peak_tot = 0;
        wcyc(150);
        gi = capof(0) + capof(1) + capof(2) + capof(3) + capof(4);
        if (gi > TAG_DEPTH) gi = TAG_DEPTH;
        check(peak_tot == gi, "T3 total outstanding reached exactly min(TAG_DEPTH, sum of the caps)");
        check(d_rd_outstanding == gi, "T3 rd_outstanding at the total limit");
        for (i = 0; i < 5; i = i + 1) check(peak[i] <= capof(i), "T3 caps respected with all requesters");
        m_hold = 1'b0;
        drain("T3 drain total");
        $display("TB_P10_DDRMUX: T3 caps: peak outstanding per requester %0d %0d %0d %0d %0d, total %0d", peak[0], peak[1], peak[2], peak[3], peak[4], peak_tot);

        // write requests: with the completions held back the outstanding writes stop exactly at WR_CAP
        cfg_defaults;
        wsel_mode = 0; wsel_fix = 3;
        wq_en[3] = 1'b1; wq_prob[3] = 1000; wq_bmin[3] = 1; wq_bmax[3] = 1; wq_left[3] = -1;
        m_pcdone = 0;
        wpeak = 0;
        wcyc(WR_CAP * 3 + 40);
        check(wpeak == WR_CAP && d_wr_outstanding == WR_CAP, "T3 outstanding write requests stop exactly at WR_CAP");
        check(!(t_wq_valid[3] && d_wq_ready[3]), "T3 no write request is started at WR_CAP");
        m_pcdone = 1000;
        wq_left[3] = 0;
        drain("T3 drain writes");
        $display("TB_P10_DDRMUX: T3 write cap: peak outstanding write requests %0d", wpeak);

        // ======================================================== T4 round robin
        cfg_defaults;
        m_hold = 1'b1;
        wcyc(3);
        gnt_seq_n = 0; gnt_rec = 1'b1;
        for (i = 1; i < 5; i = i + 1) begin rq_en[i] = 1'b1; rq_prob[i] = 1000; rq_bmin[i] = 1; rq_bmax[i] = 1; rq_left[i] = -1; end
        wcyc(80);
        gnt_rec = 1'b0;
        gi = CAP1;                                    // rotations while R1..R4 are all below their caps and the tag FIFO has room
        if (CAP2 < gi) gi = CAP2;
        if (CAP3 < gi) gi = CAP3;
        if (CAP4 < gi) gi = CAP4;
        if (TAG_DEPTH / 4 < gi) gi = TAG_DEPTH / 4;
        okk = (gnt_seq_n >= 4 * gi) && (gi >= 1);
        for (i = 0; i + 3 < 4 * gi && i + 3 < gnt_seq_n; i = i + 1) begin
            okk = okk && (gnt_seq[i] != gnt_seq[i+1]) && (gnt_seq[i] != gnt_seq[i+2]) && (gnt_seq[i] != gnt_seq[i+3]) &&
                  (gnt_seq[i+1] != gnt_seq[i+2]) && (gnt_seq[i+1] != gnt_seq[i+3]) && (gnt_seq[i+2] != gnt_seq[i+3]);
        end
        check(okk, "T4 round robin: every 4 consecutive grants serve R1..R4 once each");
        m_hold = 1'b0;
        drain("T4 drain");
        // every subset of at least two of R1..R4: while all members are eligible the grants rotate through them (no starvation)
        for (tt = 3; tt < 16; tt = tt + 1) begin
            if ((tt & (tt - 1)) != 0) begin
                cfg_defaults;
                m_hold = 1'b1;
                wcyc(3);
                gnt_seq_n = 0; gnt_rec = 1'b1;
                nmem = 0;
                for (i = 1; i < 5; i = i + 1) begin
                    if (tt[i-1]) begin
                        rq_en[i] = 1'b1; rq_prob[i] = 1000; rq_bmin[i] = 1; rq_bmax[i] = 1; rq_left[i] = -1;
                        nmem = nmem + 1;
                    end
                end
                wcyc(70);
                gnt_rec = 1'b0;
                rotn = TAG_DEPTH / nmem;                   // full rotations while every member is below its cap and the tag FIFO has room
                for (i = 1; i < 5; i = i + 1) if (tt[i-1] && capof(i) < rotn) rotn = capof(i);
                okk = (gnt_seq_n >= nmem * rotn) && (rotn >= 1);
                for (k = 0; k + nmem <= nmem * rotn && k + nmem <= gnt_seq_n; k = k + 1) begin
                    gi = 0;
                    for (i = 0; i < nmem; i = i + 1) gi = gi | (1 << gnt_seq[k + i]);
                    okk = okk && (gi == (tt << 1));      // the window holds every member exactly once
                end
                check(okk, "T4 round robin over every subset of R1..R4 (no starvation)");
                m_hold = 1'b0;
                drain("T4 subset drain");
            end
        end
        cfg_defaults;
        for (i = 0; i < 5; i = i + 1) begin
            rq_en[i] = 1'b1; rq_prob[i] = 1000; rq_bmin[i] = 1; rq_bmax[i] = (i == 0) ? R0LIM : 1; rq_left[i] = 200; grant_cnt[i] = 0;
        end
        m_lmin = 6; m_lmax = 6;
        c0 = cyc;
        while ((rq_left[0] != 0 || rq_left[1] != 0 || rq_left[2] != 0 || rq_left[3] != 0 || rq_left[4] != 0) && (cyc - c0) < 40000) @(negedge clk);
        check(rq_left[0] == 0 && rq_left[1] == 0 && rq_left[2] == 0 && rq_left[3] == 0 && rq_left[4] == 0, "T4 every requester gets all its requests served (no starvation)");
        drain("T4 drain 2");
        check(grant_cnt[0] == 200 && grant_cnt[1] == 200 && grant_cnt[2] == 200 && grant_cnt[3] == 200 && grant_cnt[4] == 200, "T4 200 grants each");
        $display("TB_P10_DDRMUX: T4 fairness: all five requesters served 200 requests each in %0d cycles", cyc - c0);

        // ======================================================== T5 R0 absorb FIFO: a 33 cycles per beat consumer on R0 must not block R1/R2
        cfg_defaults;
        r0_slow = 1'b1;
        rq_en[0] = 1'b1; rq_prob[0] = 1000; rq_bmin[0] = R0LIM; rq_bmax[0] = R0LIM; rq_left[0] = -1;
        rq_en[1] = 1'b1; rq_prob[1] = 1000; rq_bmin[1] = 1; rq_bmax[1] = 4; rq_left[1] = -1;
        rq_en[2] = 1'b1; rq_prob[2] = 1000; rq_bmin[2] = 1; rq_bmax[2] = 2; rq_left[2] = -1;
        m_lmin = 2; m_lmax = 6;
        wcyc(60);
        nstall0 = n_stall_cycles; rd0 = rd_beats; c0 = cyc;
        for (i = 0; i < 3; i = i + 1) grant_cnt[i] = 0;
        wcyc(6000);
        c1 = cyc;
        $display("TB_P10_DDRMUX: T5 slow R0 consumer: %0d beats delivered in %0d cycles, master data stall cycles %0d, grants R0 %0d R1 %0d R2 %0d",
                 rd_beats - rd0, c1 - c0, n_stall_cycles - nstall0, grant_cnt[0], grant_cnt[1], grant_cnt[2]);
        if (R0_FIFO_DEPTH != 0) begin
            check((n_stall_cycles - nstall0) == 0, "T5 a slow R0 consumer never stalls the shared return path");
            check((rd_beats - rd0) > 5000, "T5 R1/R2 keep streaming beside a slow R0 consumer");
            check(grant_cnt[0] >= 6, "T5 R0 keeps being served");
        end else begin
            check((n_stall_cycles - nstall0) > 0, "T5 negative control: without the FIFO a slow R0 consumer stalls the return path");
        end
        drain("T5 drain");

        // ======================================================== T6 random mixed traffic: many regimes, no abort, no error
        cfg_defaults;
        init_mem;
        do_reset(4);
        c0 = cyc; chunk = 0;
        while (chunk < 16 || rd_beats < (nb_target / 10 * 6) || wr_beats < (nb_target / 10 * 6)) begin
            regime(chunk);
            rand_traffic_on(chunk);
            err_en = 1'b0; werr_en = 1'b0; unal_en = (chunk % 3 == 0);
            wcyc(5000 + (chunk % 4) * 1500);
            chunk = chunk + 1;
            if (chunk % 10 == 9) begin drain("T6 periodic drain"); check_mem("T6 periodic memory image"); end
        end
        drain("T6 drain");
        check_mem("T6 memory image");
        $display("TB_P10_DDRMUX: T6 random: %0d read beats, %0d write beats so far, %0d regimes, %0d cycles", rd_beats, wr_beats, chunk, cyc - c0);

        // ======================================================== T7 errors injected into reads and writes
        cfg_defaults;
        nerr0 = n_rd_err; nwerr0 = n_wr_err; chunk = 100;
        err_en = 1'b1; werr_en = 1'b1;
        while (chunk < 108 || rd_beats < (nb_target / 100 * 72) || wr_beats < (nb_target / 100 * 72) || (!err_cov_ok(0) && chunk < 600)) begin
            regime(chunk);
            rand_traffic_on(chunk);
            err_en = 1'b1; werr_en = 1'b1; unal_en = 1'b1;
            wcyc(5000);
            chunk = chunk + 1;
        end
        drain("T7 drain");
        check((n_rd_err - nerr0) > 5 && (n_wr_err - nwerr0) > 5, "T7 errors were injected and seen");
        for (i = 0; i < 5; i = i + 1) check(n_rderr_r[i] >= 3, "T7 error beats reached every requester");
        for (i = 0; i < 4; i = i + 1) check(n_wrerr_w[i] >= 3, "T7 error completions reached every write source");
        check_mem("T7 memory image");
        $display("TB_P10_DDRMUX: T7 errors: %0d read beats with error (per requester %0d %0d %0d %0d %0d), %0d write completions with error (per source %0d %0d %0d %0d)",
                 n_rd_err - nerr0, n_rderr_r[0], n_rderr_r[1], n_rderr_r[2], n_rderr_r[3], n_rderr_r[4], n_wr_err - nwerr0,
                 n_wrerr_w[0], n_wrerr_w[1], n_wrerr_w[2], n_wrerr_w[3]);
        err_en = 1'b0; werr_en = 1'b0;

        // ======================================================== T8 abort / orphan: random aborts under heavy traffic
        cfg_defaults;
        nab0 = n_aborts; nterm0 = n_term; chunk = 200;
        while (rd_beats < nb_target || wr_beats < nb_target || (n_aborts - nab0) < 150 || ((n_term - nterm0) < 8 && chunk < 700)) begin
            regime(chunk);
            rand_traffic_on(chunk);
            err_en = 1'b0; werr_en = 1'b0; unal_en = 1'b0;
            ab_en = 1'b1; ab_per = 150 + (chunk % 5) * 300; ab_lmax = (chunk % 3 == 0) ? 40 : 4;
            wcyc(4000);
            chunk = chunk + 1;
            if (chunk % 8 == 7) begin
                ab_en = 1'b0;
                drain("T8 periodic drain");
                check_mem("T8 periodic memory image");
            end
        end
        ab_en = 1'b0;
        drain("T8 drain");
        check_mem("T8 memory image");
        check((n_aborts - nab0) >= 150, "T8 aborts happened");
        check((n_term - nterm0) >= 8, "T8 cut write requests were terminated");
        $display("TB_P10_DDRMUX: T8 aborts: %0d abort cycles, %0d cut write requests terminated, totals %0d read beats %0d write beats",
                 n_aborts - nab0, n_term - nterm0, rd_beats, wr_beats);

        // ======================================================== T8b directed aborts with a slow side: the abort sequence must wait for BOTH the
        // read returns and the write completions (sources keep presenting during the abort, so every early release is seen)
        nab0 = n_aborts; nterm0 = n_term;
        for (tt = 0; tt < 8; tt = tt + 1) begin
            cfg_defaults;
            abort_react_reset = 1'b0;
            case (tt % 4)
                0: begin                                         // only writes outstanding, slow completions
                    wsel_mode = 0; wsel_fix = 2; wq_en[2] = 1'b1; wq_prob[2] = 1000; wq_bmin[2] = 1; wq_bmax[2] = 1;
                    m_wlmin = 50; m_wlmax = 50;
                end
                1: begin                                         // only multi-beat writes outstanding, slow completions
                    wsel_mode = 0; wsel_fix = 1; wq_en[1] = 1'b1; wq_prob[1] = 1000; wq_bmin[1] = 1; wq_bmax[1] = (MAX_BEATS < 4) ? MAX_BEATS : 4;
                    wq_gap = 200; m_wlmin = 40; m_wlmax = 40;
                end
                2: begin                                         // only reads outstanding, slow returns
                    rq_en[2] = 1'b1; rq_prob[2] = 1000; rq_bmin[2] = 1; rq_bmax[2] = 1; m_lmin = 50; m_lmax = 50;
                end
                default: begin                                   // both, different latencies
                    rq_en[2] = 1'b1; rq_prob[2] = 1000; rq_bmin[2] = 1; rq_bmax[2] = 2; m_lmin = 30; m_lmax = 30;
                    wsel_mode = 0; wsel_fix = 0; wq_en[0] = 1'b1; wq_prob[0] = 1000; wq_bmin[0] = 1; wq_bmax[0] = 1;
                    m_wlmin = 60; m_wlmax = 60;
                end
            endcase
            wcyc(90);
            for (k = 0; k < 6; k = k + 1) begin
                pulse_abort(1 + (k % 2));
                wcyc(40 + 23 * k);
            end
            drain("T8b drain");
            check_mem("T8b memory image");
        end
        check((n_aborts - nab0) >= 48, "T8b aborts happened");
        $display("TB_P10_DDRMUX: T8b directed aborts with slow sides: %0d abort cycles, %0d cut write requests terminated", n_aborts - nab0, n_term - nterm0);
        cfg_defaults;

        // ======================================================== T11 addresses over the whole 32-bit space (stuck or dropped address bits)
        cfg_defaults;
        chunk = 300;
        nerr0 = rd_beats; nwerr0 = wr_beats;
        for (tt = 0; tt < 24; tt = tt + 1) begin
            regime(chunk + tt);
            rand_traffic_on(chunk + tt);
            addr_full = 1'b1; waddr_full = 1'b1; unal_en = (tt % 2 == 0);
            wcyc(3000);
        end
        drain("T11 drain");
        check_mem("T11 memory image");
        $display("TB_P10_DDRMUX: T11 whole address space: %0d read beats, %0d write beats", rd_beats - nerr0, wr_beats - nwerr0);
        cfg_defaults;

        // ======================================================== T9 global reset in the middle of traffic
        for (tt = 0; tt < 6; tt = tt + 1) begin
            cfg_defaults;
            regime(tt);
            rand_traffic_on(tt);
            wcyc(300 + 97 * tt);
            @(negedge clk);
            sb_en = 1'b0;
            stop_traffic;
            rst_n = 1'b0;
            wcyc(2 + tt);
            rst_n = 1'b1;
            wcyc(3);
            sb_en = 1'b1;
            check(d_idle && d_r0_idle && d_rd_outstanding == 0 && d_wr_outstanding == 0 && !d_fault && !(|d_rq_ready) && !d_mem_rd_req_valid && !d_mem_wr_valid,
                  "T9 clean state after a global reset");
            init_mem;
            wcyc(3);
        end
        cfg_defaults;
        rq_en[2] = 1'b1; rq_left[2] = 100; rq_prob[2] = 500; wq_en[0] = 1'b1; wq_left[0] = 50; wq_prob[0] = 500;
        wsel_mode = 0; wsel_fix = 0;
        wcyc(400);
        drain("T9 drain");
        check_mem("T9 memory image");

        // ======================================================== T10 directed protocol violations: fault, code 0x0B, cause bit, recovery by abort
        sb_en = 1'b0;
        // T10a: illegal beat counts
        cfg_defaults; do_reset(3);
        mrq_seen = 1'b0;
        force_req(2, 32'h1000_0000, 0);
        wcyc(8);
        check(d_fault === 1'b1 && d_fault_code === 8'h0B, "T10a a request with 0 beats raises fault 0x0B");
        why_s = dut.why_q;
        check(why_s === 7'b0000001, "T10a cause: illegal request only");
        check(d_rd_outstanding == 0 && !mrq_seen, "T10a the illegal request is not forwarded");
        pulse_abort(1);
        wcyc(6);
        check(d_fault === 1'b0 && d_fault_code === 8'h00 && d_idle, "T10a fault cleared at the end of the abort sequence");
        force_req(1, 32'h1020_0000, MAX_BEATS + 1);
        wcyc(8);
        check(d_fault === 1'b1 && !mrq_seen, "T10a a request with MAX_BEATS+1 beats is illegal and not forwarded");
        pulse_abort(1);
        wcyc(6);
        check(d_fault === 1'b0, "T10a fault cleared again");
        if (MAX_BEATS < 255) begin
            force_req(3, 32'h1040_0000, 255);
            wcyc(8);
            check(d_fault === 1'b1 && !mrq_seen, "T10a a request with 255 beats is illegal and not forwarded");
            pulse_abort(1);
            wcyc(6);
        end
        if (R0_FIFO_DEPTH != 0 && R0_FIFO_DEPTH < MAX_BEATS) begin
            force_req(0, 32'h1028_0000, R0_FIFO_DEPTH + 1);
            wcyc(8);
            check(d_fault === 1'b1 && !mrq_seen, "T10a an R0 request longer than the R0 FIFO is illegal");
            pulse_abort(1);
            wcyc(6);
        end
        // a legal request after the recoveries still works (no scoreboard: look at the master port)
        force_req(2, 32'h1000_0100, (MAX_BEATS >= 3) ? 3 : MAX_BEATS);
        wcyc(20);
        check(mrq_seen && d_fault === 1'b0, "T10a a legal request is served after the recoveries");
        do_reset(3);
        // T10b: read beat without an outstanding request
        wcyc(2);
        inj_stray_beat = 1'b1;
        wcyc(30);
        check(d_fault === 1'b1 && d_fault_code === 8'h0B, "T10b a read beat without a request raises fault 0x0B");
        why_s = dut.why_q;
        check(why_s === 7'b0000010, "T10b cause: stray beat only");
        check(d_rd_valid === 5'd0 && d_rd_outstanding == 0, "T10b the stray beat is dropped, never delivered");
        pulse_abort(1);
        wcyc(6);
        check(d_fault === 1'b0, "T10b fault cleared");
        // T10c: early last, missing last
        do_reset(3); wcyc(2);
        inj_early_last = 1'b1;
        force_req(2, 32'h1000_1000, 4);
        wcyc(30);
        check(d_fault === 1'b1, "T10c an early mem_rd_data_last raises fault");
        why_s = dut.why_q;
        check(why_s === 7'b0000100, "T10c cause: last position only");
        pulse_abort(1);
        wcyc(40);
        do_reset(3); wcyc(2);
        inj_missing_last = 1'b1;
        force_req(2, 32'h1000_1000, 4);
        wcyc(30);
        check(d_fault === 1'b1, "T10c a missing mem_rd_data_last raises fault");
        why_s = dut.why_q;
        check(why_s === 7'b0000100, "T10c cause: last position only (missing last)");
        pulse_abort(1);
        wcyc(40);
        // T10d: write completion without a request
        do_reset(3); wcyc(2);
        inj_stray_done = 1'b1;
        wcyc(10);
        check(d_fault === 1'b1, "T10d a completion without a request raises fault");
        why_s = dut.why_q;
        check(why_s === 7'b0001000, "T10d cause: stray completion only");
        check(d_wr_done == 4'd0, "T10d the stray completion is not delivered");
        pulse_abort(1);
        wcyc(6);
        check(d_fault === 1'b0, "T10d fault cleared");
        // T10e: write request longer than 16 beats; non consecutive addresses
        do_reset(3); wcyc(2);
        cfg_defaults; wsel_mode = 0; wsel_fix = 1;
        wq_en[1] = 1'b1; wq_prob[1] = 1000; wq_bmin[1] = MAX_BEATS + 1; wq_bmax[1] = MAX_BEATS + 1; wq_left[1] = 1;
        wcyc(60 + 2 * MAX_BEATS);
        check(d_fault === 1'b1, "T10e a write request of MAX_BEATS+1 beats raises fault");
        why_s = dut.why_q;
        check(why_s === 7'b0100000, "T10e cause: write request too long only");
        pulse_abort(1);
        wcyc(30);
        do_reset(3); wcyc(2);
        if (MAX_BEATS >= 3) begin
            cfg_defaults; wsel_mode = 0; wsel_fix = 3; force_nonconsec = 1'b1;
            wq_en[3] = 1'b1; wq_prob[3] = 1000; wq_bmin[3] = 3; wq_bmax[3] = 3; wq_left[3] = 1;
            wcyc(60);
            force_nonconsec = 1'b0;
            check(d_fault === 1'b1, "T10e non consecutive beat addresses raise fault");
            why_s = dut.why_q;
            check(why_s === 7'b1000000, "T10e cause: non consecutive addresses only");
            pulse_abort(1);
            wcyc(30);
        end
        // T10f: R0 request answered with an extra beat while the R0 consumer is stalled (R0 FIFO overflow attempt)
        if (R0_FIFO_DEPTH != 0) begin
            do_reset(3); wcyc(2);
            cfg_defaults; rd_prob[0] = 0;
            inj_extra_beat = 1'b1;
            force_req(0, 32'h1028_0000, R0LIM);
            wcyc(R0LIM * 2 + 60);
            check(d_fault === 1'b1, "T10f extra beats on an R0 request raise fault");
            why_s = dut.why_q;
            if (R0_FIFO_DEPTH == R0LIM) check(why_s === 7'b0010100, "T10f causes: last position and R0 FIFO overflow attempt only");
            else                        check(why_s === 7'b0000100, "T10f cause: last position only (the FIFO is deeper than the request)");
            pulse_abort(1);
            wcyc(80);
        end
        // T10g: an error pulse without a done pulse reaches the owner of the oldest outstanding request, no fault
        do_reset(3); wcyc(2);
        cfg_defaults; m_pcdone = 0; wsel_mode = 0; wsel_fix = 2;
        wq_en[2] = 1'b1; wq_prob[2] = 1000; wq_bmin[2] = 1; wq_bmax[2] = 1; wq_left[2] = 1;
        wcyc(20);
        check(d_wr_outstanding == 1, "T10g one write request outstanding");
        err_alone_cap = 4'd0;
        inj_err_alone = 1'b1;
        wcyc(4);
        check(err_alone_cap === 4'b0100, "T10g a lone error pulse is forwarded to the owner of the oldest request only");
        check(d_fault === 1'b0 && d_wr_outstanding == 1, "T10g a lone error pulse is not a fault and completes nothing");
        m_pcdone = 1000;
        wcyc(10);
        check(d_wr_outstanding == 0 && d_idle && d_fault === 1'b0, "T10g the request completes normally afterwards");
        $display("TB_P10_DDRMUX: T10 fault injection done");
        cfg_defaults;
        do_reset(4);
        init_mem;
        sb_en = 1'b1;

        // ======================================================== final state
        rq_en[2] = 1'b1; rq_left[2] = 50; rq_prob[2] = 500;
        wq_en[1] = 1'b1; wq_left[1] = 20; wq_prob[1] = 500; wq_bmin[1] = 1; wq_bmax[1] = (MAX_BEATS < 16) ? MAX_BEATS : 16; wsel_mode = 0; wsel_fix = 1;
        wcyc(300);
        drain("final drain");
        check_mem("final memory image");
        check(d_idle && d_r0_idle && !d_fault, "final state idle and clean");
        $display("TB_P10_DDRMUX: totals read beats %0d (%0d requests), write beats %0d (%0d requests), aborts %0d, terminated %0d, errors seen rd %0d wr %0d, unaligned %0d",
                 rd_beats, rd_reqs, wr_beats, wr_reqs, n_aborts, n_term, n_rd_err, n_wr_err, n_unal);
        $display("TB_P10_DDRMUX: grants per requester %0d %0d %0d %0d %0d, cycles %0d",
                 grant_cnt[0], grant_cnt[1], grant_cnt[2], grant_cnt[3], grant_cnt[4], cyc);
        check(rd_beats >= nb_target && wr_beats >= nb_target, "random volume reached");
        if (errors == 0) begin
            $display("TB_P10_DDRMUX: PASS checks=%0d errors=0", checks);
            $finish;
        end else begin
            $display("TB_P10_DDRMUX: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_DDRMUX: %0d check(s) failed", errors);
        end
    end

    // global timeout
    initial begin
        #8_000_000_000;
        $display("TB_P10_DDRMUX: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $fatal(1, "TB_P10_DDRMUX: global timeout");
    end
endmodule
