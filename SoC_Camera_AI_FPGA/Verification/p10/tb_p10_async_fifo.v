// Independent async-FIFO TB (DV-owned) - Verification Plan VM-11, lane VA.
//
// Written from INTERFACE.md section 4.20 and CR-P0-02 rev B: a dual-clock Gray-pointer
// FIFO, 512 x 256 bit by default, write side wclk/wrst_n/wr_valid/wr_ready/wr_data, read
// side rclk/rrst_n/rd_valid/rd_ready/rd_data, full/empty from the synchronised pointers
// of the opposite domain.  The checks are black-box (interface level), derived from the
// FIFO contract, not from the RTL:
//   * data integrity and order of every accepted word (scoreboard of accepted writes);
//   * no overflow (a write is never accepted with DEPTH words inside) and no underflow
//     (rd_valid never asserted with no written word) - flags are conservative, so they
//     may lag by the synchroniser latency but never lie;
//   * liveness: after the synchroniser latency (bounded) a word that was written must be
//     visible, a freed slot must be writable (no deadlock, no false-full / false-empty);
//   * capacity == DEPTH exactly (reader stalled), data held stable while rd_valid && !rd_ready;
//   * overflow / underflow attempts by a non-compliant producer / consumer have no effect;
//   * reset of each domain (both pointers restart; nothing written before a reset is readable);
//   * pointer wrap-around over 10^6 words in the camera-path clock pair and over several
//     unrelated / skewed / coincident clock pairs and depths.
// Clock pairs (ps): 129/100, 84/100 (Verification Plan), 100/50, 50/100, 129/50, equal clocks
// with coincident edges and with 90 degree skew, and 100.00/100.02 and 129.00/128.97 MHz pairs whose
// relative phase sweeps through every alignment.
//
// Plusargs: +SCALE=<percent of the word counts, default 100>  +ENVS=<hex mask of the 9 environments>
//           +STOPFAIL (end at the first mismatch) +VERBOSE.   Macro P10_FIFO_MUT=<n> swaps the DUT for a spec-model mutant (TB self-test).
//           Macro P10_FIFO_GRAY adds a white-box check that the DUT's Gray pointers move one bit at a time.
`timescale 1ps/1ps

// ----------------------------------------------------------------------------------------
// Spec model with injectable bugs (used only to prove that the checks fail on a broken FIFO)
// ----------------------------------------------------------------------------------------
module p10_fifo_mut #(
    parameter integer WIDTH = 256,
    parameter integer AW    = 9,
    parameter integer BUG   = 0
) (
    input  wire             wclk,
    input  wire             wrst_n,
    input  wire             wr_valid,
    output wire             wr_ready,
    input  wire [WIDTH-1:0] wr_data,
    input  wire             rclk,
    input  wire             rrst_n,
    output wire             rd_valid,
    input  wire             rd_ready,
    output wire [WIDTH-1:0] rd_data
);
    localparam integer DEPTH = 1 << AW;
    reg [WIDTH-1:0] ram [0:DEPTH-1];
    reg [AW:0] wb, rb, wg, rg, rg_s1, rg_s2, wg_s1, wg_s2;
    reg [WIDTH-1:0] rd_q;
    reg [15:0] nwr;
    function [AW:0] g(input [AW:0] b);
        begin g = b ^ (b >> 1); end
    endfunction
    wire [AW:0] wb_n = wb + 1'b1;
    wire full_exact = (wg == {~rg_s2[AW:AW-1], rg_s2[AW-2:0]});
    wire full_early = (g(wb_n) == {~rg_s2[AW:AW-1], rg_s2[AW-2:0]});
    wire full  = (BUG == 1) ? (full_exact | full_early) : full_exact;
    wire empty = (rg == wg_s2);
    assign wr_ready = !full && !(BUG == 7 && wb >= 1000);
    assign rd_valid = !empty;
    wire do_wr = (BUG == 2) ? wr_valid : (wr_valid && wr_ready);
    wire do_rd = (BUG == 3) ? rd_ready : (rd_valid && rd_ready);
    wire [WIDTH-1:0] wdat = (BUG == 4 && wb[AW-1:0] == DEPTH-1) ? (wr_data ^ {{(WIDTH-1){1'b0}}, 1'b1}) : wr_data;
    always @(posedge wclk) begin
        if (!wrst_n) begin
            wb <= 0; wg <= 0; rg_s1 <= 0; rg_s2 <= 0;
        end else begin
            rg_s1 <= rg; rg_s2 <= rg_s1;
            if (do_wr) begin
                ram[wb[AW-1:0]] <= wdat;
                wb <= wb_n; wg <= g(wb_n);
            end
        end
    end
    always @(posedge rclk) begin
        if (!rrst_n && BUG != 6) begin
            rb <= 0; rg <= 0; wg_s1 <= 0; wg_s2 <= 0;
        end else begin
            wg_s1 <= wg; wg_s2 <= wg_s1;
            if (do_rd) begin rb <= rb + 1'b1; rg <= g(rb + 1'b1); end
        end
        rd_q <= ram[rb[AW-1:0]];
    end
    wire [WIDTH-1:0] rdat = ram[rb[AW-1:0]];
    assign rd_data = (BUG == 5 && !rd_ready) ? (rdat ^ {{(WIDTH-1){1'b0}}, 1'b1}) :
                     (BUG == 8) ? rd_q : rdat;
endmodule

// ----------------------------------------------------------------------------------------
// One environment: DUT + two clocks + producer/consumer + scoreboard + checkers + directed tests
// ----------------------------------------------------------------------------------------
module p10_fifo_env #(
    parameter integer WIDTH  = 256,
    parameter integer AW     = 9,
    parameter integer WHALF  = 3876,
    parameter integer RHALF  = 5000,
    parameter integer WPH    = 0,
    parameter integer RPH    = 0,
    parameter integer NWORDS = 100000,
    parameter integer SEED   = 1,
    parameter integer ID     = 0
) (
    output reg        done,
    output reg [31:0] o_checks,
    output reg [31:0] o_errors,
    output reg [31:0] o_words,
    output reg [31:0] o_full,
    output reg [31:0] o_empty,
    output reg [31:0] o_maxocc
);
    localparam integer DEPTH = 1 << AW;
    localparam integer SB    = 4 * DEPTH + 64;
    localparam integer WPER  = 2 * WHALF;
    localparam integer RPER  = 2 * RHALF;
    localparam integer BOUND_R = 5 * RPER + WPER;     // a written word must be visible within this time
    localparam integer BOUND_W = 5 * WPER + RPER;     // a freed slot must be writable within this time

    reg en = 1'b1;
    integer em;
    initial begin
        if ($value$plusargs("ENVS=%h", em)) en = em[ID];
    end
    reg wclk = 1'b0, rclk = 1'b0;
    initial begin #1; if (en) begin #WPH; forever #WHALF wclk = ~wclk; end end
    initial begin #1; if (en) begin #RPH; forever #RHALF rclk = ~rclk; end end

    reg wrst_n = 1'b0, rrst_n = 1'b0;
    reg wr_valid = 1'b0;
    wire wr_ready;
    reg [WIDTH-1:0] wr_data = {WIDTH{1'b0}};
    reg rd_ready = 1'b0;
    wire rd_valid;
    wire [WIDTH-1:0] rd_data;

`ifdef P10_FIFO_MUT
    p10_fifo_mut #(.WIDTH(WIDTH), .AW(AW), .BUG(`P10_FIFO_MUT)) u_dut (
`else
    eits_p10_async_fifo #(.WIDTH(WIDTH), .AW(AW), .DEPTH(DEPTH)) u_dut (
`endif
        .wclk(wclk), .wrst_n(wrst_n), .wr_valid(wr_valid), .wr_ready(wr_ready), .wr_data(wr_data),
        .rclk(rclk), .rrst_n(rrst_n), .rd_valid(rd_valid), .rd_ready(rd_ready), .rd_data(rd_data));

    // ------------------------------------------------------------ bookkeeping
    integer checks = 0, errors = 0, printed = 0;
    integer wacc = 0, racc = 0;         // accepted writes / reads since the last reset window
    reg verbose = 1'b0;
    reg stop_fail = 1'b0;
    reg chk_en = 1'b0;
    reg [63:0] t_rel = 64'd0;           // time both resets were released (settle window for the flag checks)
    task chk(input cond, input [8*96-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                if (printed < 40) begin
                    printed = printed + 1;
                    $display("TB_P10_ASYNC_FIFO: MISMATCH [env %0d] %0s (t=%0t wacc=%0d racc=%0d)", ID, msg, $time, wacc, racc);
                end
                if (stop_fail) begin
                    $display("TB_P10_ASYNC_FIFO: FAIL checks=%0d errors=%0d (+STOPFAIL)", checks, errors);
                    $fatal(1);
                end
            end
        end
    endtask

    function [31:0] xs(input [31:0] x0);
        reg [31:0] x;
        begin
            x = x0;
            x = x ^ (x << 13);
            x = x ^ (x >> 17);
            x = x ^ (x << 5);
            xs = x;
        end
    endfunction

    // ------------------------------------------------------------ scoreboard
    reg [WIDTH-1:0] sb_data [0:SB-1];
    reg [63:0] sb_wt [0:SB-1];
    reg [63:0] sb_rt [0:SB-1];
    integer maxocc = 0, n_full = 0, n_empty = 0, tot_written = 0;
    integer wgen_n = 0;                 // words presented by the producer
    integer nwords_lim;                 // soak length in words
    integer cap_lim = 32'h3FFF_FFFF;    // producer stops presenting new words at this count (soak only)
    reg wstall_prev = 1'b0;

    // ------------------------------------------------------------ producer / consumer controls (negedge writers)
    integer wmode = 0, warg = 0, rmode = 0, rarg = 0;
    integer wq = 0;                     // wmode 4: words still to present
    reg w_drive_rst = 1'b0, r_drive_rst = 1'b0;
    reg [31:0] ws0, ws1, ws2, ws3, ws4, ws5, ws6, ws7, rs0;
    integer wb_left = 0, wg_left = 0, rb_left = 0, rg_left = 0;
    reg [255:0] wd;
    reg nv, rnv;
    integer occ;
    reg [63:0] now_t;

    task gen_wd;
        begin
            ws0 = xs(ws0); ws1 = xs(ws1); ws2 = xs(ws2); ws3 = xs(ws3);
            ws4 = xs(ws4); ws5 = xs(ws5); ws6 = xs(ws6); ws7 = xs(ws7);
            wd = {ws7, ws6, ws5, ws4, ws3, ws2, ws1, ws0};
        end
    endtask

    // ---------------- write domain
    always @(posedge wclk) begin : wr_proc
        now_t = $time;
        if (!wrst_n) begin
            gen_wd;
            wr_valid <= w_drive_rst;
            wr_data  <= wd[WIDTH-1:0];
            wb_left = 0; wg_left = 0; wstall_prev = 1'b0;
        end else begin
            // ---- acceptance and overflow check (pre-edge values)
            if (wr_valid && wr_ready) begin
                occ = wacc - racc;
                if (chk_en) chk(occ < DEPTH, "write accepted while DEPTH words are stored (overflow)");
                sb_data[wacc % SB] <= wr_data;
                sb_wt[wacc % SB] <= now_t;
                wacc <= wacc + 1;
                if (occ + 1 > maxocc) maxocc = occ + 1;
                tot_written = tot_written + 1;
            end
            // ---- flag checks (the flag may lag by the synchroniser latency but never lie)
            if (chk_en) begin
                if (^wr_ready === 1'bx) chk(1'b0, "wr_ready is X/Z");
                if ((wacc - racc) >= DEPTH) chk(wr_ready === 1'b0, "wr_ready must be low when DEPTH words are stored");
                else if (wacc < DEPTH || (racc > wacc - DEPTH && (now_t - sb_rt[(wacc - DEPTH) % SB]) > BOUND_W)) begin
                    if (now_t - t_rel > BOUND_W) chk(wr_ready === 1'b1, "wr_ready must be high: space was freed long ago (no false-full / deadlock)");
                end
            end
            if (wr_valid && !wr_ready) begin
                if (!wstall_prev) n_full = n_full + 1;
                wstall_prev = 1'b1;
            end else wstall_prev = 1'b0;
            // ---- producer: choose the next word (a word that was not accepted is held)
            if (wmode == 5) begin
                // non-compliant producer: valid always high, data changes every cycle, ready ignored
                gen_wd;
                wr_valid <= 1'b1; wr_data <= wd[WIDTH-1:0];
            end else if (!(wr_valid && !wr_ready)) begin
                nv = 1'b0;
                case (wmode)
                    1: nv = 1'b1;
                    2: begin ws0 = xs(ws0); nv = ((ws0 % 100) < warg); end
                    3: begin
                        if (wb_left > 0) begin nv = 1'b1; wb_left = wb_left - 1; end
                        else if (wg_left > 0) wg_left = wg_left - 1;
                        else begin
                            ws1 = xs(ws1); wb_left = 1 + (ws1 % warg);
                            ws2 = xs(ws2); wg_left = ws2 % (4 * warg + 1);
                        end
                    end
                    4: if (wq > 0) begin nv = 1'b1; wq = wq - 1; end
                    default: nv = 1'b0;
                endcase
                if (nv && wgen_n >= cap_lim) nv = 1'b0;
                gen_wd;
                wr_valid <= nv;
                wr_data  <= wd[WIDTH-1:0];
                if (nv) wgen_n = wgen_n + 1;
            end
        end
    end

    // ---------------- read domain
    reg rstall_prev = 1'b0;
    reg [WIDTH-1:0] prev_rd_data;
    reg prev_hold = 1'b0;
    always @(posedge rclk) begin : rd_proc
        now_t = $time;
        if (!rrst_n) begin
            rs0 = xs(rs0);
            rd_ready <= r_drive_rst;
            rb_left = 0; rg_left = 0; prev_hold = 1'b0; rstall_prev = 1'b0;
        end else begin
            if (chk_en) begin
                if (^rd_valid === 1'bx) chk(1'b0, "rd_valid is X/Z");
                // data hold: valid and data stay while the consumer stalls
                if (prev_hold) begin
                    chk(rd_valid === 1'b1, "rd_valid dropped while rd_ready was low");
                    chk(rd_data === prev_rd_data, "rd_data changed while rd_valid && !rd_ready");
                end
            end
            prev_hold = (rd_valid === 1'b1) && !rd_ready;
            prev_rd_data = rd_data;
            // ---- acceptance, order and integrity
            if (rd_valid === 1'b1 && rd_ready) begin
                if (chk_en) begin
                    chk(racc < wacc, "read accepted but no written word is stored (underflow)");
                    if (racc < wacc) chk(rd_data === sb_data[racc % SB], "rd_data equals the oldest unread word");
                end
                sb_rt[racc % SB] <= now_t;
                racc <= racc + 1;
            end
            // ---- flag checks
            if (chk_en) begin
                if (racc >= wacc) chk(rd_valid === 1'b0, "rd_valid must be low when no word is stored");
                else if ((now_t - sb_wt[racc % SB]) > BOUND_R && (now_t - t_rel) > BOUND_R)
                    chk(rd_valid === 1'b1, "rd_valid must be high: a word was written long ago (no false-empty / deadlock)");
            end
            if (rd_valid !== 1'b1 && rd_ready) begin
                if (!rstall_prev) n_empty = n_empty + 1;
                rstall_prev = 1'b1;
            end else rstall_prev = 1'b0;
            // ---- consumer
            if (rmode == 6) begin
                // non-compliant consumer: ready always high (also when empty)
                rd_ready <= 1'b1;
            end else begin
                rnv = 1'b0;
                case (rmode)
                    1: rnv = 1'b1;
                    2: begin rs0 = xs(rs0); rnv = ((rs0 % 100) < rarg); end
                    3: begin
                        if (rb_left > 0) begin rnv = 1'b1; rb_left = rb_left - 1; end
                        else if (rg_left > 0) rg_left = rg_left - 1;
                        else begin
                            rs0 = xs(rs0); rb_left = 1 + (rs0 % rarg);
                            rs0 = xs(rs0); rg_left = rs0 % (4 * rarg + 1);
                        end
                    end
                    default: rnv = 1'b0;
                endcase
                rd_ready <= rnv;
            end
        end
    end

`ifdef P10_FIFO_GRAY
    // white-box: the pointers that cross the clock boundary must be Gray coded (one bit per step)
    reg [AW:0] wg_prev, rg_prev;
    reg wg_ok = 1'b0, rg_ok = 1'b0;
    function integer pop(input [AW:0] v);
        integer i;
        begin pop = 0; for (i = 0; i <= AW; i = i + 1) pop = pop + v[i]; end
    endfunction
    always @(posedge wclk) begin
        if (wrst_n && wg_ok && chk_en) chk(pop(u_dut.wgray ^ wg_prev) <= 1, "write Gray pointer changes at most one bit per step");
        wg_prev <= u_dut.wgray; wg_ok <= wrst_n;
    end
    always @(posedge rclk) begin
        if (rrst_n && rg_ok && chk_en) chk(pop(u_dut.rgray ^ rg_prev) <= 1, "read Gray pointer changes at most one bit per step");
        rg_prev <= u_dut.rgray; rg_ok <= rrst_n;
    end
`endif

    // ------------------------------------------------------------ main-thread helpers
    task wcyc(input integer n); begin repeat (n) @(negedge wclk); end endtask
    task rcyc(input integer n); begin repeat (n) @(negedge rclk); end endtask
    task set_w(input integer m, input integer a); begin @(negedge wclk); wmode = m; warg = a; wb_left = 0; wg_left = 0; end endtask
    task set_r(input integer m, input integer a); begin @(negedge rclk); rmode = m; rarg = a; rb_left = 0; rg_left = 0; end endtask

    // wait (bounded) until the read side has consumed everything that was written
    task drain_all;
        integer guard;
        begin
            guard = 0;
            while ((racc < wacc) && guard < 40 * DEPTH + 4000) begin rcyc(1); guard = guard + 1; end
            chk(racc == wacc, "FIFO drains completely (no word lost in the FIFO)");
            rcyc(12); wcyc(12);
        end
    endtask

    // reset both domains (staggered / different lengths); producers and consumers are quiet first
    task reset_window(input integer wlen, input integer rlen, input integer wdelay, input integer rdelay,
                      input integer wdrive, input integer rdrive);
        begin
            chk_en = 1'b0;
            set_w(0, 0); set_r(0, 0);
            wcyc(6); rcyc(6);
            fork
                begin : wt
                    repeat (wdelay) @(negedge wclk);
                    wrst_n = 1'b0; w_drive_rst = wdrive;
                    if (wlen > 1) begin repeat (wlen - 1) @(negedge wclk); end
                    w_drive_rst = 1'b0;
                    @(negedge wclk);
                    wrst_n = 1'b1;
                end
                begin : rt
                    repeat (rdelay) @(negedge rclk);
                    rrst_n = 1'b0; r_drive_rst = rdrive;
                    if (rlen > 1) begin repeat (rlen - 1) @(negedge rclk); end
                    r_drive_rst = 1'b0;
                    @(negedge rclk);
                    rrst_n = 1'b1;
                end
            join
            wacc = 0; racc = 0; wgen_n = wgen_n;     // scoreboard restarts: nothing written before the reset may be read
            wcyc(10); rcyc(10);
            t_rel = $time;
            wcyc(8); rcyc(8);
            chk(rd_valid === 1'b0, "after reset the FIFO is empty (rd_valid low)");
            chk(wr_ready === 1'b1, "after reset the FIFO accepts writes (wr_ready high)");
            chk_en = 1'b1;
        end
    endtask

    // fill with the reader stalled, check the capacity, optionally hammer a full FIFO, then drain
    task fill_test(input integer hammer);
        integer guard, w0, last;
        begin
            w0 = wacc;
            set_r(0, 0);
            set_w(1, 0);
            guard = 0;
            last = wacc;
            while (guard < 3 * DEPTH + 400) begin wcyc(1); guard = guard + 1; end
            chk(wacc - w0 == DEPTH, "capacity: exactly DEPTH words accepted while the reader is stalled");
            chk(wr_ready === 1'b0, "full: wr_ready stays low");
            rcyc(8);
            chk(rd_valid === 1'b1, "non-empty: rd_valid high");
            if (hammer) begin
                set_w(5, 0);                  // non-compliant producer keeps hammering a full FIFO
                wcyc(300);
                chk(wacc - w0 == DEPTH, "overflow attempts: no word is accepted into a full FIFO");
                set_w(0, 0);
                wcyc(4);
            end else begin
                set_w(0, 0);
            end
            // drain: the consumer reads everything and checks every word
            set_r(1, 0);
            drain_all;
            chk(rd_valid === 1'b0, "empty after the drain: rd_valid low");
            chk(wr_ready === 1'b1, "after the drain wr_ready is high again");
        end
    endtask

    task underflow_test;
        integer r0;
        begin
            r0 = racc;
            set_r(6, 0);                      // consumer asserts ready on an empty FIFO
            rcyc(300);
            chk(racc == r0, "underflow attempts: nothing is read from an empty FIFO");
            set_w(4, 1); wq = 1;
            wcyc(2);
            rcyc(40);
            chk(racc == r0 + 1, "a single written word is read exactly once");
            rcyc(300);
            chk(racc == r0 + 1, "no extra read after the single word");
            set_r(0, 0); set_w(0, 0);
        end
    endtask

    task pingpong_test;
        integer i, g;
        begin
            set_r(1, 0);
            for (i = 0; i < 60; i = i + 1) begin
                ws3 = xs(ws3);
                wcyc(ws3 % 7);
                set_w(4, 1); wq = 1;
                wcyc(2);
                g = 0;
                while (racc < wacc && g < 200) begin rcyc(1); g = g + 1; end
                chk(racc == wacc, "single word reaches the reader within the synchroniser latency");
                set_w(0, 0);
                ws3 = xs(ws3);
                rcyc(ws3 % 11);
            end
            set_r(0, 0);
            drain_all;
        end
    endtask

    // random phases: fill-limited, empty-limited, balanced, bursty, saturated
    task soak;
        integer phase, ph;
        begin
            cap_lim = wgen_n + nwords_lim;
            while (wgen_n < cap_lim) begin
                phase = ((wgen_n - (cap_lim - nwords_lim)) / 3000) % 8;
                case (phase)
                    0: begin set_w(1, 0);  set_r(2, 25); end
                    1: begin set_w(2, 25); set_r(1, 0);  end
                    2: begin set_w(2, 50); set_r(2, 50); end
                    3: begin set_w(3, 64); set_r(3, 32); end
                    4: begin set_w(1, 0);  set_r(1, 0);  end
                    5: begin set_w(2, 12); set_r(2, 12); end
                    6: begin set_w(3, 6);  set_r(1, 0);  end
                    default: begin set_w(2, 90); set_r(2, 90); end
                endcase
                wcyc(200);
            end
            set_w(0, 0);
            set_r(1, 0);
            drain_all;
            cap_lim = 32'h3FFF_FFFF;
        end
    endtask

    // Observation only (not counted as a check): the contract of the module does not define the reset of
    // ONE domain.  With Gray pointers that restart at different times the FIFO becomes inconsistent, so the
    // probe records what a reset of a single domain does to an empty FIFO whose pointers are not zero.
    reg [1:0] probe_w, probe_r;
    task single_reset_probe;
        begin
            chk_en = 1'b0;
            set_w(0, 0); set_r(0, 0);
            wcyc(6); rcyc(6);
            @(negedge wclk); wrst_n = 1'b0;
            wcyc(4);
            @(negedge wclk); wrst_n = 1'b1;
            wcyc(12); rcyc(12);
            probe_w = {rd_valid, wr_ready};
            reset_window(3, 3, 0, 0, 0, 0);            // back to a consistent state
            set_w(4, 3); wq = 3; set_r(1, 0); wcyc(30); rcyc(30);
            drain_all;                                 // pointers non-zero again, FIFO empty
            chk_en = 1'b0;                             // the read-only reset below is outside the contract
            set_w(0, 0); set_r(0, 0);
            wcyc(6); rcyc(6);
            @(negedge rclk); rrst_n = 1'b0;
            rcyc(4);
            @(negedge rclk); rrst_n = 1'b1;
            wcyc(12); rcyc(12);
            probe_r = {rd_valid, wr_ready};
            reset_window(3, 3, 0, 0, 0, 0);
            $display("TB_P10_ASYNC_FIFO: INFO env%0d single-domain reset of an empty FIFO with non-zero pointers: write-domain only -> rd_valid=%0d wr_ready=%0d, read-domain only -> rd_valid=%0d wr_ready=%0d (rd_valid=1 would be phantom words; both resets must be applied together)",
                     ID, probe_w[1], probe_w[0], probe_r[1], probe_r[0]);
        end
    endtask

    integer sc;
    initial begin : env_main
        done = 1'b0; o_checks = 0; o_errors = 0; o_words = 0; o_full = 0; o_empty = 0; o_maxocc = 0;
        #2;
        if (!en) begin
            done = 1'b1;
        end else begin : run_env
        ws0 = 32'h1234_5671 + SEED; ws1 = 32'h2345_6782 + 3*SEED; ws2 = 32'h3456_7893 + 5*SEED;
        ws3 = 32'h4567_89A4 + 7*SEED; ws4 = 32'h5678_9AB5 + 11*SEED; ws5 = 32'h6789_ABC6 + 13*SEED;
        ws6 = 32'h789A_BCD7 + 17*SEED; ws7 = 32'h89AB_CDE8 + 19*SEED; rs0 = 32'hCAFE_0001 + 23*SEED;
        if ($test$plusargs("VERBOSE")) verbose = 1'b1;
        if ($test$plusargs("STOPFAIL")) stop_fail = 1'b1;
        sc = 100;
        if ($value$plusargs("SCALE=%d", sc)) ;
        nwords_lim = (NWORDS / 100) * sc;
        if (nwords_lim < 2000) nwords_lim = 2000;
        // power-up reset of both domains (staggered release)
        wrst_n = 1'b0; rrst_n = 1'b0;
        #(10 * WPER + 10 * RPER);
        @(negedge wclk) wrst_n = 1'b1;
        repeat (3) @(negedge rclk);
        @(negedge rclk) rrst_n = 1'b1;
        wcyc(12); rcyc(12);
        t_rel = $time;
        wacc = 0; racc = 0;
        wcyc(8); rcyc(8);
        chk_en = 1'b1;
        chk(rd_valid === 1'b0 && wr_ready === 1'b1, "after power-up reset: empty and writable");
        // ---- directed tests
        fill_test(1);
        underflow_test;
        pingpong_test;
        // ---- reset of each domain in many orders / lengths, with data in the FIFO and with valid/ready driven in reset
        set_w(1, 0); set_r(0, 0); wcyc(60);                           // partially fill ... (full): reset while full
        reset_window(3, 3, 0, 0, 0, 0);
        fill_test(0);
        set_w(2, 50); set_r(2, 30); wcyc(300);                        // data in flight
        reset_window(2, 5, 0, 3, 1, 1);                               // W first, short W reset, valid/ready driven in reset
        fill_test(0);
        set_w(1, 0); set_r(1, 0); wcyc(500);
        reset_window(6, 2, 4, 0, 1, 0);                               // R first
        set_w(4, 7); wq = 7; set_r(1, 0); wcyc(40); rcyc(60);         // 7 words after the reset: all of them and only them
        drain_all;
        chk(wacc == 7 && racc == 7, "after a reset exactly the 7 new words are written and read");
        set_w(2, 70); set_r(2, 70); wcyc(200);
        reset_window(2, 2, 0, 0, 0, 1);                               // simultaneous minimum-length resets
        fill_test(1);
        reset_window(12, 4, 1, 7, 1, 1);                              // long W, staggered R
        underflow_test;
        single_reset_probe;
        // ---- long random run with the pointer wrap-around
        soak;
        // ---- final state
        fill_test(0);
        chk(wacc == racc, "scoreboard balanced at the end");
        // ---- coverage assertions: the run really exercised the corners it claims to
        chk(maxocc == DEPTH, "coverage: the occupancy reached DEPTH");
        chk(n_full >= 20, "coverage: the write side was stalled by a full FIFO many times");
        chk(n_empty >= 20, "coverage: the read side found the FIFO empty many times");
        chk(tot_written >= 6 * DEPTH, "coverage: the pointers wrapped several times");
        o_checks = checks; o_errors = errors; o_words = tot_written; o_full = n_full; o_empty = n_empty; o_maxocc = maxocc;
        done = 1'b1;
        end
    end
endmodule

// ----------------------------------------------------------------------------------------
module tb_p10_async_fifo;
    // environments: width, AW, half periods (ps), phases (ps), words
    wire [8:0] done;
    wire [31:0] c0, c1, c2, c3, c4, c5, c6, c7, c8;
    wire [31:0] e0, e1, e2, e3, e4, e5, e6, e7, e8;
    wire [31:0] w0, w1, w2, w3, w4, w5, w6, w7, w8;
    wire [31:0] f0, f1, f2, f3, f4, f5, f6, f7, f8;
    wire [31:0] y0, y1, y2, y3, y4, y5, y6, y7, y8;
    wire [31:0] m0, m1, m2, m3, m4, m5, m6, m7, m8;
    //                    WIDTH AW  WHALF  RHALF  WPH  RPH  NWORDS   SEED ID
    p10_fifo_env #(256, 9, 3876, 5000,    0, 1337, 1000000, 1, 0) env0 (done[0], c0, e0, w0, f0, y0, m0);  // 129 / 100 MHz (camera path)
    p10_fifo_env #(256, 9, 5952, 5000,    0, 2500,  300000, 2, 1) env1 (done[1], c1, e1, w1, f1, y1, m1);  // 84 / 100 MHz
    p10_fifo_env #(256, 9, 5000, 10000,   0, 3333,  200000, 3, 2) env2 (done[2], c2, e2, w2, f2, y2, m2);  // 100 / 50 MHz
    p10_fifo_env #(256, 9, 10000, 5000, 2500,   0,  200000, 4, 3) env3 (done[3], c3, e3, w3, f3, y3, m3);  // 50 / 100 MHz
    p10_fifo_env #(256, 9, 3876, 10000, 111,    0,  200000, 5, 4) env4 (done[4], c4, e4, w4, f4, y4, m4);  // 129 / 50 MHz
    p10_fifo_env #(64,  4, 5000, 5000,    0,    0,  200000, 6, 5) env5 (done[5], c5, e5, w5, f5, y5, m5);  // equal clocks, coincident edges, depth 16
    p10_fifo_env #(32,  3, 5000, 5000,    0, 2500,  200000, 7, 6) env6 (done[6], c6, e6, w6, f6, y6, m6);  // equal clocks, 90 degrees, depth 8
    p10_fifo_env #(16,  2, 5000, 4999,    0,  777,  300000, 8, 7) env7 (done[7], c7, e7, w7, f7, y7, m7);  // 100.00 / 100.02 MHz drifting phase, depth 4
    p10_fifo_env #(8,   2, 3876, 3877,  100,    0,  200000, 9, 8) env8 (done[8], c8, e8, w8, f8, y8, m8);  // 129.00 / 128.97 MHz drifting phase, depth 4

    reg [31:0] tot_c, tot_e;
    integer wd_cnt = 0;
    integer n_env, i;
    initial begin
        // every environment sets done (a masked-out one immediately)
        wait (&done);
        #1000;
        tot_c = 0; tot_e = 0;
        if (c0 != 0) begin tot_c = tot_c + c0; tot_e = tot_e + e0; $display("TB_P10_ASYNC_FIFO: INFO env0 129/100 MHz 256x512: words=%0d checks=%0d errors=%0d max_occupancy=%0d full_events=%0d empty_events=%0d", w0, c0, e0, m0, f0, y0); end
        if (c1 != 0) begin tot_c = tot_c + c1; tot_e = tot_e + e1; $display("TB_P10_ASYNC_FIFO: INFO env1 84/100 MHz 256x512: words=%0d checks=%0d errors=%0d max_occupancy=%0d full_events=%0d empty_events=%0d", w1, c1, e1, m1, f1, y1); end
        if (c2 != 0) begin tot_c = tot_c + c2; tot_e = tot_e + e2; $display("TB_P10_ASYNC_FIFO: INFO env2 100/50 MHz 256x512: words=%0d checks=%0d errors=%0d max_occupancy=%0d full_events=%0d empty_events=%0d", w2, c2, e2, m2, f2, y2); end
        if (c3 != 0) begin tot_c = tot_c + c3; tot_e = tot_e + e3; $display("TB_P10_ASYNC_FIFO: INFO env3 50/100 MHz 256x512: words=%0d checks=%0d errors=%0d max_occupancy=%0d full_events=%0d empty_events=%0d", w3, c3, e3, m3, f3, y3); end
        if (c4 != 0) begin tot_c = tot_c + c4; tot_e = tot_e + e4; $display("TB_P10_ASYNC_FIFO: INFO env4 129/50 MHz 256x512: words=%0d checks=%0d errors=%0d max_occupancy=%0d full_events=%0d empty_events=%0d", w4, c4, e4, m4, f4, y4); end
        if (c5 != 0) begin tot_c = tot_c + c5; tot_e = tot_e + e5; $display("TB_P10_ASYNC_FIFO: INFO env5 100/100 MHz coincident 64x16: words=%0d checks=%0d errors=%0d max_occupancy=%0d full_events=%0d empty_events=%0d", w5, c5, e5, m5, f5, y5); end
        if (c6 != 0) begin tot_c = tot_c + c6; tot_e = tot_e + e6; $display("TB_P10_ASYNC_FIFO: INFO env6 100/100 MHz 90deg 32x8: words=%0d checks=%0d errors=%0d max_occupancy=%0d full_events=%0d empty_events=%0d", w6, c6, e6, m6, f6, y6); end
        if (c7 != 0) begin tot_c = tot_c + c7; tot_e = tot_e + e7; $display("TB_P10_ASYNC_FIFO: INFO env7 100.00/100.02 MHz 16x4: words=%0d checks=%0d errors=%0d max_occupancy=%0d full_events=%0d empty_events=%0d", w7, c7, e7, m7, f7, y7); end
        if (c8 != 0) begin tot_c = tot_c + c8; tot_e = tot_e + e8; $display("TB_P10_ASYNC_FIFO: INFO env8 129.00/128.97 MHz 8x4: words=%0d checks=%0d errors=%0d max_occupancy=%0d full_events=%0d empty_events=%0d", w8, c8, e8, m8, f8, y8); end
        if (tot_e == 0 && tot_c > 0) begin
            $display("TB_P10_ASYNC_FIFO: PASS checks=%0d errors=0", tot_c);
            $finish;
        end else begin
            $display("TB_P10_ASYNC_FIFO: FAIL checks=%0d errors=%0d", tot_c, tot_e);
            $fatal(1);
        end
    end
    // watchdog: the longest environment needs about 1.2e10 ps; allow ample margin
    initial begin
        #200000000000;
        $display("TB_P10_ASYNC_FIFO: FAIL watchdog (done=%b)", done);
        $fatal(1);
    end
endmodule
