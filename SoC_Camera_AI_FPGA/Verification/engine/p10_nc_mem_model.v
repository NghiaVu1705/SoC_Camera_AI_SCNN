// p10_nc_mem_model.v - own engine-master DDR model for the independent testbench of the P10 non-conv
// executor (contract S7.1 "engine-master DDR model"; BLOCK NC, tb_p10_nonconv_exec.v).
//
// Written from the Phase-12 contract S2.1-S2.3 only (no DUT source).  It plays the role of eits_p10_ddr_mux
// plus the SoC glue as seen by ONE read requester (R3: rq_*/rd_*) and ONE write source (W2: wq_*/wr_*):
//   READ   rq_valid/rq_ready/rq_addr/rq_beats (1..16 beats, 32 B aligned beat addresses, consecutive beats);
//          beats return IN REQUEST ORDER through the shared bus rd_data/rd_last/rd_error qualified by rd_valid
//          (valid/ready, payload stable while valid && !rd_ready; with k_junk the shared bus carries random
//          junk - including rd_last/rd_error - while rd_valid = 0, as another requester's beats would);
//          outstanding-request cap RD_CAP = 16 (S2.3 R3); random request-ready, random per-request latency,
//          random gaps between beats, freezes for time-out tests, per-request error injection.
//   WRITE  wq_valid/wq_ready/wq_addr/wq_data/wq_mask (byte enable, 1 = byte written)/wq_last; one wr_done
//          pulse per request (wq_last beat) in request order after a random latency; wr_err together with
//          or ahead of the pulse (failing request injection); WR_CAP outstanding requests (S2.7).
//   ABORT  (S1.3, = soft_reset | node_fault): every outstanding read becomes an orphan (never delivered),
//          write completions are consumed, no request is granted until the orphans are drained.
// Sniffer (the DUT is the one being checked): every read beat must lie in the expected tensor window and be
// requested at most once, request format (1..16 beats, 32 B aligned), write beat alignment / framing /
// <=16 beats / consecutive addresses, written bytes (mask = 1) only inside the expected result window and
// at most once, valid/payload stability while not ready, no X on valid or payload.
// Everything is controlled through hierarchical references from the testbench (the knobs below).
// Memory window: WIN_BEATS beats starting at win_base (relocatable, 32 B multiple); accesses outside are
// counted as errors; a read outside returns a poison pattern.
`timescale 1ns/1ps
module p10_nc_mem_model #(
    parameter integer WIN_BEATS = 65536,   // 2 MiB window
    parameter integer RD_CAP    = 16,      // S2.3: R3 outstanding read requests
    parameter integer WR_CAP    = 32,      // S2.7: >= 32 outstanding write requests
    parameter integer QN        = 64       // queue depth (>= both caps)
) (
    input  wire         clk,
    input  wire         rst_n,             // model reset (power-up only)
    input  wire         abort,             // mux abort level (S1.3)
    input  wire         exempt,            // DUT in reset or faulted: stability rules suspended
    // engine side (the R3 / W2 ports of the DUT)
    input  wire         rq_valid,
    output reg          rq_ready,
    input  wire [31:0]  rq_addr,
    input  wire [7:0]   rq_beats,
    output reg          rd_valid,
    input  wire         rd_ready,
    output reg  [255:0] rd_data,
    output reg          rd_last,
    output reg          rd_error,
    input  wire         wq_valid,
    output reg          wq_ready,
    input  wire [31:0]  wq_addr,
    input  wire [255:0] wq_data,
    input  wire [31:0]  wq_mask,
    input  wire         wq_last,
    output reg          wr_done,
    output reg          wr_err
);
    // ------------------------------------------------------------------ memory
    reg [255:0] mem [0:WIN_BEATS-1];
    reg [31:0]  win_base;

    // ------------------------------------------------------------------ knobs (testbench writes them)
    integer k_rq_pct;          // request-ready probability in 1/256 (256 = always)
    integer k_lat_min;         // request accepted -> first beat available (cycles)
    integer k_lat_max;
    integer k_gap_pct;         // probability (1/256) that a beat slot is skipped
    integer k_wq_pct;          // write-ready probability in 1/256
    integer k_ack_min;         // write accepted -> done pulse (cycles)
    integer k_ack_max;
    reg     k_junk;            // junk on the shared read bus while rd_valid = 0
    reg     k_rd_hold;         // freeze: no beat is presented
    reg     k_rq_hold;         // freeze: rq_ready held low
    reg     k_wq_hold;         // freeze: wq_ready held low
    reg     k_ack_hold;        // freeze: no write completion is delivered
    integer k_err_req;         // read request index (0-based since clr_job) that fails; -1 none
    integer k_err_mode;        // 0 all beats, 1 first beat, 2 last beat, 3 middle beat carry rd_error
    integer k_wrerr_req;       // write request index that fails; -1 none
    integer k_wrerr_mode;      // 0 wr_err with the done pulse, 1 wr_err pulse right after acceptance, 2 one cycle after the done pulse
    integer k_viol;            // 0 none, 1 rd_last one beat early, 2 stray beat, 3 stray done, 4 lone wr_err
    integer k_viol_arg;        // request index (1) / accepted-beat count (2,3,4) at which it fires
    integer k_slow_gap;        // idle cycles inserted after each of the first k_slow_n accepted beats
    integer k_slow_n;
    reg     k_err_garbage;     // beats carrying rd_error return garbage data with bit 7 set in every byte
    reg [31:0] rs;             // xorshift32 state (seed through the testbench)

    // expected windows for the sniffer
    reg        chk_en;
    reg [31:0] exp_rd_base;
    integer    exp_rd_nbeats;
    reg        exp_rd_b_en;
    reg [31:0] exp_rd_b_base;
    integer    exp_rd_b_nbeats;
    reg [31:0] exp_wr_base;
    integer    exp_wr_nbytes;

    // ------------------------------------------------------------------ results (cleared by clr_job)
    integer n_rq, n_rq_beats, n_rd_beats, n_wq_beats, n_wq_req, n_acks, max_rd_out, max_wr_out;
    integer err_rdreq, err_rdcov, err_wrreq, err_wrcov, err_x, err_stab, err_win;
    integer rcov [0:32767];
    integer rcov_b [0:32767];
    integer wcov [0:524287];
    integer n_stray_acc;       // stray beats accepted by the DUT
    integer viol_fired;        // injection fired (1) or not (0)
    integer viol_cyc;          // model cycle of the injection
    integer stray_wait;        // cycles the stray beat was presented
    integer slow_cnt;          // remaining slow-beat gap

    integer cyc;
    integer rd_out, wr_out;
    integer orphan_cnt;
    reg     aborting;

    // read request queue
    reg [31:0] q_addr [0:QN-1];
    integer    q_beats[0:QN-1];
    integer    q_rdy  [0:QN-1];
    integer    q_err  [0:QN-1];
    integer    q_vio  [0:QN-1];
    integer    q_head, q_tail, q_cnt;
    reg        cur_active;
    integer    cur_beat, cur_n;
    reg        stray_on;       // a stray beat is being presented
    // write ack queue
    integer    a_rdy [0:QN-1];
    integer    a_err [0:QN-1];
    integer    a_head, a_tail, a_cnt;
    // write framing
    integer    wr_beat_in_req;
    reg [31:0] wr_prev_addr;
    // stability trackers
    reg        prev_rq_wait, prev_wq_wait;
    reg [31:0] prev_rq_addr, prev_wq_addr, prev_wq_mask;
    reg [7:0]  prev_rq_beats;
    reg [255:0] prev_wq_data;
    reg        prev_wq_last;
    reg        wrerr_pulse_pending;
    reg        wrerr_late_pending;

    function integer rnd256;
        input integer dummy;
        reg [31:0] t;
        begin
            t = rs ^ (rs << 13);
            t = t ^ (t >> 17);
            t = t ^ (t << 5);
            rs = t;
            rnd256 = (t >> 7) & 255;
        end
    endfunction

    function [255:0] rnd_beat;
        input integer dummy;
        integer j;
        reg [31:0] t;
        reg [255:0] v;
        begin
            v = 256'd0;
            for (j = 0; j < 8; j = j + 1) begin
                t = rs ^ (rs << 13);
                t = t ^ (t >> 17);
                t = t ^ (t << 5);
                rs = t;
                v = {v[223:0], t};
            end
            rnd_beat = v;
        end
    endfunction

    task merr;
        input integer cls;       // 0 rdreq 1 rdcov 2 wrreq 3 wrcov 4 x 5 stab 6 win
        input string  msg;
        begin
            case (cls)
                0: err_rdreq = err_rdreq + 1;
                1: err_rdcov = err_rdcov + 1;
                2: err_wrreq = err_wrreq + 1;
                3: err_wrcov = err_wrcov + 1;
                4: err_x     = err_x + 1;
                5: err_stab  = err_stab + 1;
                default: err_win = err_win + 1;
            endcase
            if (err_rdreq + err_rdcov + err_wrreq + err_wrcov + err_x + err_stab + err_win <= 12)
                $display("P10_NC_MEM: ERROR t=%0t cyc=%0d: %0s", $time, cyc, msg);
        end
    endtask

    task clr_job;
        integer i;
        begin
            n_rq = 0; n_rq_beats = 0; n_rd_beats = 0; n_wq_beats = 0; n_wq_req = 0; n_acks = 0;
            max_rd_out = 0; max_wr_out = 0;
            err_rdreq = 0; err_rdcov = 0; err_wrreq = 0; err_wrcov = 0; err_x = 0; err_stab = 0; err_win = 0;
            n_stray_acc = 0; viol_fired = 0; viol_cyc = 0; stray_wait = 0; slow_cnt = 0;
            for (i = 0; i < ((exp_rd_nbeats > 256 && exp_rd_nbeats <= 32768) ? exp_rd_nbeats : 256); i = i + 1) rcov[i] = 0;
            for (i = 0; i < ((exp_rd_b_en && exp_rd_b_nbeats > 0 && exp_rd_b_nbeats <= 32768) ? exp_rd_b_nbeats : 0); i = i + 1) rcov_b[i] = 0;
            for (i = 0; i < ((exp_wr_nbytes > 256 && exp_wr_nbytes <= 524288) ? exp_wr_nbytes : 256); i = i + 1) wcov[i] = 0;
        end
    endtask

    task clr_state;      // flush queues (power-up and DUT reset)
        begin
            q_head = 0; q_tail = 0; q_cnt = 0; cur_active = 0; cur_beat = 0; cur_n = 0;
            a_head = 0; a_tail = 0; a_cnt = 0;
            rd_out = 0; wr_out = 0; wr_beat_in_req = 0;
            prev_rq_wait = 0; prev_wq_wait = 0; stray_on = 0; wrerr_pulse_pending = 0; wrerr_late_pending = 0;
        end
    endtask

    // knob defaults: ideal memory
    task set_ideal;
        begin
            k_rq_pct = 256; k_lat_min = 0; k_lat_max = 0; k_gap_pct = 0; k_wq_pct = 256;
            k_ack_min = 1; k_ack_max = 1; k_junk = 0;
            k_rd_hold = 0; k_rq_hold = 0; k_wq_hold = 0; k_ack_hold = 0;
            k_err_req = -1; k_err_mode = 0; k_wrerr_req = -1; k_wrerr_mode = 0; k_viol = 0; k_viol_arg = 0;
            k_slow_gap = 0; k_slow_n = 0; k_err_garbage = 0;
            exp_rd_b_en = 0; exp_rd_b_base = 32'd0; exp_rd_b_nbeats = 0;
        end
    endtask

    integer init_i;
    initial begin
        win_base = 32'h1000_0000;
        rs = 32'h2545_F491;
        cyc = 0; aborting = 0; orphan_cnt = 0;
        chk_en = 0; exp_rd_base = 0; exp_rd_nbeats = 0; exp_wr_base = 0; exp_wr_nbytes = 0;
        set_ideal;
        clr_job;
        clr_state;
        for (init_i = 0; init_i < QN; init_i = init_i + 1) begin
            q_addr[init_i] = 0; q_beats[init_i] = 0; q_rdy[init_i] = 0; q_err[init_i] = 0; q_vio[init_i] = 0;
            a_rdy[init_i] = 0; a_err[init_i] = 0;
        end
        rq_ready = 0; rd_valid = 0; rd_data = 0; rd_last = 0; rd_error = 0;
        wq_ready = 0; wr_done = 0; wr_err = 0;
        prev_rq_addr = 0; prev_wq_addr = 0; prev_wq_mask = 0; prev_rq_beats = 0; prev_wq_data = 0;
        prev_wq_last = 0; wr_prev_addr = 0;
    end

    // byte-lane expansion of the 32-bit byte enable
    function [255:0] expand_mask;
        input [31:0] m;
        integer b;
        begin
            expand_mask = 256'd0;
            for (b = 0; b < 32; b = b + 1)
                expand_mask[8*b +: 8] = {8{m[b]}};
        end
    endfunction

    // beat index of a byte address inside the window; -1 when outside
    function integer widx;
        input [31:0] a;
        reg [32:0] off;
        begin
            off = {1'b0, a} - {1'b0, win_base};
            if (({1'b0, a} >= {1'b0, win_base}) && (off < WIN_BEATS * 32)) widx = off >> 5;
            else widx = -1;
        end
    endfunction

    function integer remaining_beats;
        input integer dummy;
        integer i, s, k;
        begin
            s = 0;
            for (i = 0; i < q_cnt; i = i + 1) begin
                k = (q_head + i) % QN;
                s = s + q_beats[k];
            end
            if (cur_active) s = s - cur_beat;
            remaining_beats = s;
        end
    endfunction

    // ------------------------------------------------------------------ main model
    always @(posedge clk) begin : model
        reg        acc_rq, acc_rd, acc_wq, svc, junkbit;
        integer    bi, lat, ridx, kk, cb;
        reg [32:0] ea;
        reg [255:0] em;
        reg        errflag, lastflag;
        cyc = cyc + 1;
        if (!rst_n) begin
            rq_ready <= 1'b0; rd_valid <= 1'b0; rd_last <= 1'b0; rd_error <= 1'b0;
            wq_ready <= 1'b0; wr_done <= 1'b0; wr_err <= 1'b0;
            clr_state;
            aborting = 0; orphan_cnt = 0;
        end else begin
            acc_rq = (rq_valid === 1'b1) && rq_ready;
            acc_rd = rd_valid && (rd_ready === 1'b1);
            acc_wq = (wq_valid === 1'b1) && wq_ready;
            // ---------------- X on valid lines
            if (^{rq_valid, wq_valid, rd_ready} === 1'bx) merr(4, "X on rq_valid/wq_valid/rd_ready");
            if (rq_valid === 1'b1 && (^{rq_addr, rq_beats} === 1'bx)) merr(4, "X on rq_addr/rq_beats while valid");
            if (wq_valid === 1'b1 && (^{wq_addr, wq_data, wq_mask, wq_last} === 1'bx))
                merr(4, "X on write payload while valid");
            // ---------------- stability of the DUT payloads while not accepted
            if (prev_rq_wait && !exempt) begin
                if (!(rq_valid === 1'b1 && rq_addr === prev_rq_addr && rq_beats === prev_rq_beats))
                    merr(5, "rq_valid dropped or rq_addr/rq_beats changed while request not accepted");
            end
            if (prev_wq_wait && !exempt) begin
                if (!(wq_valid === 1'b1 && wq_addr === prev_wq_addr && wq_data === prev_wq_data &&
                      wq_mask === prev_wq_mask && wq_last === prev_wq_last))
                    merr(5, "wq_valid dropped or write payload changed while write not accepted");
            end
            prev_rq_wait = (rq_valid === 1'b1) && !rq_ready;
            prev_rq_addr = rq_addr; prev_rq_beats = rq_beats;
            prev_wq_wait = (wq_valid === 1'b1) && !wq_ready;
            prev_wq_addr = wq_addr; prev_wq_data = wq_data; prev_wq_mask = wq_mask; prev_wq_last = wq_last;

            // ---------------- abort bookkeeping
            if (abort) begin
                if (!aborting) orphan_cnt = remaining_beats(0) + 3;
                aborting = 1;
                q_head = 0; q_tail = 0; q_cnt = 0; cur_active = 0; cur_beat = 0;
                a_head = 0; a_tail = 0; a_cnt = 0; rd_out = 0; wr_out = 0; wr_beat_in_req = 0;
                stray_on = 0; wrerr_pulse_pending = 0; wrerr_late_pending = 0;
                prev_rq_wait = 0; prev_wq_wait = 0;
            end else if (aborting) begin
                if (orphan_cnt > 0) orphan_cnt = orphan_cnt - 1;
                else aborting = 0;
            end
            svc = !abort && !aborting;

            // ---------------- write beat acceptance (a beat accepted at the abort edge still lands)
            if (acc_wq) begin
                n_wq_beats = n_wq_beats + 1;
                if (wq_addr[4:0] != 5'd0) merr(2, "write beat address not 32 B aligned");
                if (wr_beat_in_req != 0 && wq_addr !== wr_prev_addr + 32'd32)
                    merr(2, "write beat of a request not at the consecutive address");
                if (wr_beat_in_req >= 16) merr(2, "write request longer than 16 beats");
                wr_prev_addr = wq_addr;
                wr_beat_in_req = wr_beat_in_req + 1;
                bi = widx(wq_addr);
                if (bi < 0) begin
                    if (wq_mask != 32'd0) merr(6, "write outside the memory window");
                end else begin
                    em = expand_mask(wq_mask);
                    mem[bi] = (mem[bi] & ~em) | (wq_data & em);
                end
                for (kk = 0; kk < 32; kk = kk + 1) begin
                    if (wq_mask[kk]) begin
                        ea = {1'b0, wq_addr} + kk;
                        if (chk_en) begin
                            if (ea >= {1'b0, exp_wr_base} && ea < {1'b0, exp_wr_base} + exp_wr_nbytes &&
                                (ea - exp_wr_base) < 524288) begin
                                wcov[ea - exp_wr_base] = wcov[ea - exp_wr_base] + 1;
                                if (wcov[ea - exp_wr_base] > 1) merr(3, "result byte written more than once");
                            end else
                                merr(3, "write byte outside the expected result window");
                        end
                    end
                end
                if (wq_last) begin
                    n_wq_req = n_wq_req + 1;
                    wr_beat_in_req = 0;
                    if (svc) begin
                        lat = k_ack_min + ((k_ack_max > k_ack_min) ? (rnd256(0) * (k_ack_max - k_ack_min + 1)) / 256 : 0);
                        a_rdy[a_tail] = cyc + lat;
                        a_err[a_tail] = (k_wrerr_req >= 0 && (n_wq_req - 1) == k_wrerr_req) ? 1 : 0;
                        if (a_err[a_tail] && k_wrerr_mode == 1) wrerr_pulse_pending = 1;
                        a_tail = (a_tail + 1) % QN; a_cnt = a_cnt + 1; wr_out = wr_out + 1;
                    end
                end
            end

            // ---------------- read request acceptance
            if (acc_rq) begin
                n_rq = n_rq + 1;
                n_rq_beats = n_rq_beats + rq_beats;
                if (rq_beats == 8'd0 || rq_beats > 8'd16) merr(0, "request beats outside 1..16");
                if (rq_addr[4:0] != 5'd0) merr(0, "request address not 32 B aligned");
                for (kk = 0; kk < rq_beats && kk < 64; kk = kk + 1) begin
                    ea = {1'b0, rq_addr} + 32 * kk;
                    if (chk_en) begin
                        if (ea >= {1'b0, exp_rd_base} && ea < {1'b0, exp_rd_base} + 32 * exp_rd_nbeats &&
                            ((ea - exp_rd_base) >> 5) < 32768) begin
                            rcov[(ea - exp_rd_base) >> 5] = rcov[(ea - exp_rd_base) >> 5] + 1;
                            if (rcov[(ea - exp_rd_base) >> 5] > 1) merr(1, "read beat requested more than once");
                        end else if (exp_rd_b_en && ea >= {1'b0, exp_rd_b_base} && ea < {1'b0, exp_rd_b_base} + 32 * exp_rd_b_nbeats &&
                            ((ea - exp_rd_b_base) >> 5) < 32768) begin
                            rcov_b[(ea - exp_rd_b_base) >> 5] = rcov_b[(ea - exp_rd_b_base) >> 5] + 1;
                            if (rcov_b[(ea - exp_rd_b_base) >> 5] > 1) merr(1, "read beat B requested more than once");
                        end else
                            merr(1, "read beat outside the expected tensor window");
                    end
                end
                if (svc && rq_beats != 8'd0 && rq_beats <= 8'd16) begin
                    lat = k_lat_min + ((k_lat_max > k_lat_min) ? (rnd256(0) * (k_lat_max - k_lat_min + 1)) / 256 : 0);
                    q_addr[q_tail]  = rq_addr;
                    q_beats[q_tail] = rq_beats;
                    q_rdy[q_tail]   = cyc + lat;
                    ridx = n_rq - 1;
                    q_err[q_tail] = (k_err_req >= 0 && ridx == k_err_req) ? 1 : 0;
                    q_vio[q_tail] = (k_viol == 1 && ridx == k_viol_arg && rq_beats >= 2) ? 1 : 0;
                    if (q_vio[q_tail]) viol_fired = 1;
                    q_tail = (q_tail + 1) % QN; q_cnt = q_cnt + 1; rd_out = rd_out + 1;
                    if (rd_out > max_rd_out) max_rd_out = rd_out;
                end
            end

            // ---------------- read beat acceptance
            if (acc_rd) begin
                if (stray_on) begin
                    n_stray_acc = n_stray_acc + 1;
                    stray_on = 0;
                end else if (svc && cur_active) begin
                    n_rd_beats = n_rd_beats + 1;
                    if (n_rd_beats <= k_slow_n) slow_cnt = k_slow_gap;
                    if (cur_beat == cur_n - 1) begin
                        q_head = (q_head + 1) % QN; q_cnt = q_cnt - 1; rd_out = rd_out - 1; cur_active = 0;
                    end else
                        cur_beat = cur_beat + 1;
                end
            end

            // ---------------- read beat presentation
            if (!svc) begin
                rd_valid <= 1'b0; rd_last <= 1'b0; rd_error <= 1'b0;
            end else if (stray_on) begin
                // a stray beat is presented and was not accepted: keep it for at most 64 cycles
                stray_wait = stray_wait + 1;
                if (stray_wait > 64) begin stray_on = 0; rd_valid <= 1'b0; rd_last <= 1'b0; end
            end else if (rd_valid && !(rd_ready === 1'b1)) begin
                // regular beat presented and not accepted yet: hold everything
                bi = 0;
            end else begin
                if (slow_cnt > 0) slow_cnt = slow_cnt - 1;
                if (!cur_active && q_cnt > 0 && cyc >= q_rdy[q_head] && !k_rd_hold) begin
                    cur_active = 1; cur_beat = 0; cur_n = q_beats[q_head];
                end
                junkbit = k_junk && (rnd256(0) < 128);
                if (k_viol == 2 && viol_fired == 0 && q_cnt == 0 && !cur_active &&
                    n_rd_beats >= k_viol_arg && n_rq > 0) begin
                    stray_on = 1; viol_fired = 1; viol_cyc = cyc; stray_wait = 0;
                    rd_valid <= 1'b1; rd_data <= rnd_beat(0); rd_last <= 1'b1; rd_error <= 1'b0;
                end else if (cur_active && !k_rd_hold && slow_cnt == 0 && rnd256(0) >= k_gap_pct) begin
                    cb = cur_beat;
                    bi = widx(q_addr[q_head]);
                    if (bi >= 0) bi = bi + cb;
                    rd_valid <= 1'b1;
                    rd_data  <= (bi >= 0 && bi < WIN_BEATS) ? mem[bi] : {8{32'hBAD0_BEEF}};
                    lastflag = (cb == cur_n - 1);
                    if (q_vio[q_head]) begin
                        lastflag = (cb == cur_n - 2);
                        if (cb == cur_n - 2) viol_cyc = cyc;
                    end
                    rd_last  <= lastflag;
                    errflag = 1'b0;
                    if (q_err[q_head]) begin
                        case (k_err_mode)
                            0: errflag = 1'b1;
                            1: errflag = (cb == 0);
                            2: errflag = (cb == cur_n - 1);
                            default: errflag = (cb == cur_n / 2);
                        endcase
                    end
                    rd_error <= errflag;
                    if (errflag && k_err_garbage) rd_data <= rnd_beat(0) | {32{8'h80}};
                end else begin
                    rd_valid <= 1'b0;
                    if (junkbit) begin
                        rd_data  <= rnd_beat(0);
                        rd_last  <= (rnd256(0) < 128);
                        rd_error <= (rnd256(0) < 128);
                    end else begin
                        rd_last  <= 1'b0;
                        rd_error <= 1'b0;
                    end
                end
            end

            // ---------------- request-ready / write-ready for the next cycle
            rq_ready <= svc && !k_rq_hold && (k_rq_pct >= 256 || rnd256(0) < k_rq_pct) &&
                        (rd_out < RD_CAP) && (q_cnt < QN - 2);
            wq_ready <= svc && !k_wq_hold && (k_wq_pct >= 256 || rnd256(0) < k_wq_pct) && (wr_out < WR_CAP) &&
                        (a_cnt < QN - 2);
            if (wr_out > max_wr_out) max_wr_out = wr_out;

            // ---------------- write completions
            wr_done <= 1'b0; wr_err <= 1'b0;
            if (svc) begin
                if (wrerr_pulse_pending) begin
                    wr_err <= 1'b1; wrerr_pulse_pending = 0;
                end
                if (wrerr_late_pending) begin
                    wr_err <= 1'b1; wrerr_late_pending = 0;
                end
                if (a_cnt > 0 && cyc >= a_rdy[a_head] && !k_ack_hold) begin
                    wr_done <= 1'b1;
                    if (a_err[a_head] && k_wrerr_mode == 0) wr_err <= 1'b1;
                    if (a_err[a_head] && k_wrerr_mode == 2) wrerr_late_pending = 1;
                    a_head = (a_head + 1) % QN; a_cnt = a_cnt - 1; wr_out = wr_out - 1; n_acks = n_acks + 1;
                end else if (k_viol == 3 && viol_fired == 0 && n_rq > 0 && n_rd_beats >= k_viol_arg && n_wq_req == 0 &&
                             a_cnt == 0) begin
                    wr_done <= 1'b1; viol_fired = 1; viol_cyc = cyc;   // completion with nothing outstanding
                end else if (k_viol == 4 && viol_fired == 0 && n_rq > 0 && n_rd_beats >= k_viol_arg && n_wq_req == 0 &&
                             a_cnt == 0) begin
                    wr_err <= 1'b1; viol_fired = 1; viol_cyc = cyc;    // lone error, no write in flight
                end
            end
        end
    end
endmodule
