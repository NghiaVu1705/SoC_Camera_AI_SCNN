// tb_p10_mean_golden - VM-05b: the two P10 mean frontends against the golden data and an independent
// integer reference (Verification plan VM-05b; DUTs eits_p10_mean6x6_frontend = node 58 gap6 /
// MEAN36 with eits_p10_mean_vector and eits_p10_mean2_frontend = node 81 height_mean2 / MEAN2
// with canonical eits_mean_vector).
//
// The TB has no arithmetic of its own: every expected beat comes from vector files written by
// p10_mean_ref.py (golden node_output tensors, an exhaustive and a random integer reference).
// Plusargs: +VECDIR=<dir>   vector files m6_/m2_{runs.txt,stim.hex,exp.hex}   (missing = FAIL)
//           +DUMPDIR=<dir>  every committed output beat of the golden runs -> m6_dump.txt/m2_dump.txt
//           +MUT=<n>        checker-sensitivity mutant (0 = none): the observed DUT outputs are
//                           corrupted in the TB, the TB must then FAIL (see apply_mutant)
//           +MAXERR=<n>     stop after n errors (default 100000)
// Verdict: 'TB_P10_MEAN_GOLDEN: PASS checks=N errors=0' / 'FAIL ...', $fatal on failure.
//
// Feed model (node executor): one start pulse per tensor; per group 12 lanes (S8, lane 0 in the
// least significant byte) x samples, sample-major (MEAN36: 36 raster samples per group, groups
// 0..7; MEAN2: per group and column the two row samples, columns 0..39, groups 0..10, last group
// mask 0x0FF); one constant tag per packet; in_valid held with stable data until in_ready.
// Cycle model: all TB inputs change at negedge clk, DUT outputs are sampled 1 ns later; a
// transfer happens at the following posedge iff valid && ready (no races with the DUT).
//
// Run kinds (vector file column 'kind')
//   0 normal   all beats, all outputs compared; busy/done/fault, beat counts, protocol checked
//              (a2 = extra cycles 'start' is held high: start while busy must be ignored)
//   1 reset    synchronous reset after a0 accepted beats (+a2 cycles): outputs before it are a prefix
//              of the expected ones, afterwards the DUT must be idle (busy/out_valid/fault/done = 0)
//   2 fault    beat a0 is bad: a negative S8 value in an active lane (Spec: negative lane = fault) or a tag /
//              lane-mask change inside the packet (canonical packet-continuation check). The beat is held on
//              the bus (the canonical block never accepts it); 'fault' must rise and stay up until reset, the
//              outputs delivered before it must be a prefix of the expected ones, reset must clear it
// Checks per output beat: 12 lane bytes, mask, error, tag, group, column (17); per accepted input
// beat 1; per stalled output beat 1 (stable payload); per run the completion checks. Protocol checks:
// no beat accepted while busy=0 or beyond the run's beat count, busy high from the first beat to the
// last output, done only after the last output (settled <= 8 cycles later), fault low in fault-free runs,
// out_* payload stable while valid && !ready (INTERFACE.md 5), no X on the control outputs, idle after reset.
// Observation mutants (+MUT=n), each makes the TB fail and is judged by run_p10_mean_golden.sh:
//   1 lane value, 2 group/col label, 3 mask, 4 tag, 5 error bit, 6 valid dropped under backpressure,
//   7 payload changed under backpressure, 8 fault stuck low, 9 spurious fault, 10 done never, 11 busy stuck high,
//   12 in_ready high while idle, 13 ghost duplicate beat, 14 reset not reaching the DUT, 15 group/col stuck,
//   17 tag dropped, 18 mask forced to FFF, 19 masked lanes not zeroed, 20 input stall after 100 beats
`timescale 1ns/1ps

/* verilator lint_off DECLFILENAME */
module p10_mean_agent #(
    parameter integer MODE = 6               // 6 = mean6x6 frontend, 2 = mean2 frontend
) (
    input  wire        clk,
    input  wire [7:0]  mut,
    input  wire [31:0] maxerr,
    input  wire        go,
    output reg         fin,
    output reg  [31:0] checks,
    output reg  [31:0] errors
);
    // ------------------------------------------------------------------ geometry (INTERFACE 4.14/4.15)
    localparam integer NG   = (MODE == 6) ? 8 : 11;
    localparam integer NC   = (MODE == 6) ? 1 : 40;
    localparam integer SPP  = (MODE == 6) ? 36 : 2;
    localparam integer NOUT = NG * NC;                  // 8 / 440 output beats
    localparam integer NIN  = NOUT * SPP;               // 288 / 880 input beats
    localparam integer LGP  = (MODE == 6) ? 36 : 80;    // in_mode 3: long gap before beat idx%LGP==LGQ
    localparam integer LGQ  = (MODE == 6) ? 17 : 1;
    localparam integer NODE = (MODE == 6) ? 58 : 81;
    localparam integer PLW  = 162;                      // payload: data 96, group 4, col 6, mask 12, err 12, tag 32
    localparam integer MAXB = 65536;
    localparam integer MAXR = 512;

    localparam integer PH_INIT = 0, PH_PRE = 1, PH_START = 2, PH_RUN = 3, PH_POST = 4,
                       PH_FWAIT = 5, PH_RST = 6, PH_POSTRST = 7, PH_END = 8;
    localparam integer EM_NONE = 0, EM_IDLE = 1, EM_RUN = 2, EM_POSTRST = 3;

    // ------------------------------------------------------------------------------ DUT and wires
    reg         rst_n_i = 1'b0;
    reg         init_done = 1'b0;
    wire        dut_rst_n = rst_n_i | ((mut == 8'd14) & init_done);   // mutant 14: reset never reaches the DUT
    reg         start = 1'b0;
    reg         in_valid = 1'b0;
    reg  [95:0] in_data = 96'd0;
    reg  [11:0] in_lane_mask = 12'd0;
    reg  [31:0] in_tag = 32'd0;
    reg         out_ready = 1'b0;
    wire        d_in_ready, d_out_valid, d_busy, d_done, d_fault;
    wire [95:0] d_out_data;
    wire [3:0]  d_out_group;
    wire [5:0]  d_out_col;
    wire [11:0] d_out_mask, d_out_error;
    wire [31:0] d_out_tag;

    generate
        if (MODE == 6) begin : g_dut
            wire [2:0] og;
            eits_p10_mean6x6_frontend dut (
                .clk(clk), .rst_n(dut_rst_n), .start(start),
                .in_valid(in_valid), .in_ready(d_in_ready), .in_data(in_data),
                .in_lane_mask(in_lane_mask), .in_tag(in_tag),
                .out_valid(d_out_valid), .out_ready(out_ready), .out_data(d_out_data),
                .out_group(og), .out_mask(d_out_mask), .out_error(d_out_error),
                .out_tag(d_out_tag), .busy(d_busy), .done(d_done), .fault(d_fault));
            assign d_out_group = {1'b0, og};
            assign d_out_col   = 6'd0;
        end else begin : g_dut
            eits_p10_mean2_frontend dut (
                .clk(clk), .rst_n(dut_rst_n), .start(start),
                .in_valid(in_valid), .in_ready(d_in_ready), .in_data(in_data),
                .in_lane_mask(in_lane_mask), .in_tag(in_tag),
                .out_valid(d_out_valid), .out_ready(out_ready), .out_data(d_out_data),
                .out_group(d_out_group), .out_col(d_out_col), .out_mask(d_out_mask),
                .out_error(d_out_error), .out_tag(d_out_tag), .busy(d_busy), .done(d_done),
                .fault(d_fault));
        end
    endgenerate

    // ------------------------------------------------------------------------ vectors and run table
    reg [143:0] stim [0:MAXB-1];       // {tag[31:0], 4'b0, mask[11:0], data[95:0]}
    reg [167:0] expm [0:MAXB-1];       // {6'b0, col[5:0], group[3:0], tag, err[11:0], mask[11:0], data[95:0]}
    reg [8*24-1:0] t_name [0:MAXR-1];
    integer t_kind [0:MAXR-1];
    integer t_inb  [0:MAXR-1];
    integer t_nin  [0:MAXR-1];
    integer t_outb [0:MAXR-1];
    integer t_nout [0:MAXR-1];
    integer t_inm  [0:MAXR-1];
    integer t_inp  [0:MAXR-1];
    integer t_outm [0:MAXR-1];
    integer t_outp [0:MAXR-1];
    integer t_seed [0:MAXR-1];
    integer t_a0   [0:MAXR-1];
    reg [7:0] t_a1 [0:MAXR-1];
    integer t_a2   [0:MAXR-1];
    integer nstim, nexp, nruns;
    string  vecdir, dumpdir, tagstr, pth;
    integer dfd;

    // current run
    reg [8*24-1:0] r_name;
    integer r_kind, r_inb, r_nin, r_outb, r_nout, r_inm, r_inp, r_outm, r_outp;
    integer r_seed, r_a0, r_a2, r_limit;
    reg [7:0] r_a1;

    // ---------------------------------------------------------------------------------- state
    integer ri, cyc, run_t0, run_cyc, run_age, phase, exp_mode;
    integer beat_idx, gap_cnt, n_in_xfer, n_out_xfer, pre_cnt, post_cnt, rst_cnt, rst_delay;
    integer pr_cnt, fw_cnt, fault_age, rst_low, stall_age, t_start, t_last_out, probe_idx, start_hold;
    integer errs0, msgs_left, runs_pass, runs_fail, nmsg_total;
    reg     armed, stream_on, offering, first_xfer_seen, done_seen, rst_armed;
    reg     fault_seen, timed_out, in_xfer, out_xfer, prev_ok, prev_ov, prev_or, stall_bad;
    reg     ghost_arm;
    reg [PLW-1:0] prev_pl, ghost_pl;
    reg [31:0] prng;

    reg         nx_rstn, nx_start, nx_valid, nx_ready;
    reg [95:0]  nx_data;
    reg [11:0]  nx_mask;
    reg [31:0]  nx_tag;
    reg         sv_in_ready, sv_out_valid, sv_busy, sv_done, sv_fault;
    reg [95:0]  sv_data;
    reg [3:0]   sv_group;
    reg [5:0]   sv_col;
    reg [11:0]  sv_mask, sv_err;
    reg [31:0]  sv_tag;

    function [31:0] xs32(input [31:0] x);
        reg [31:0] y;
        begin
            y = x ^ (x << 13);
            y = y ^ (y >> 17);
            y = y ^ (y << 5);
            xs32 = y;
        end
    endfunction

    // ---------------------------------------------------------------------------- error reporting
    task bump;
        begin
            errors = errors + 1;
        end
    endtask

    task err_i(input string msg);
        begin
            bump;
            if (msgs_left > 0 && nmsg_total > 0) begin
                msgs_left = msgs_left - 1;
                nmsg_total = nmsg_total - 1;
                $display("TB_P10_MEAN%0d: ERROR run=%0s cyc=%0d: %0s", MODE, r_name, cyc, msg);
            end
        end
    endtask

    task err_fld(input string what, input [31:0] got, input [31:0] expv);
        begin
            bump;
            if (msgs_left > 0 && nmsg_total > 0) begin
                msgs_left = msgs_left - 1;
                nmsg_total = nmsg_total - 1;
                $display("TB_P10_MEAN%0d: ERROR run=%0s cyc=%0d beat=%0d: %0s got=%h exp=%h",
                         MODE, r_name, cyc, n_out_xfer, what, got, expv);
            end
        end
    endtask

    // first mismatching lane of a beat in the DV discipline format (node, c, y, x, got, exp)
    task err_lane(input integer lane, input [7:0] got, input [7:0] expv, input integer grp,
                  input integer col);
        begin
            bump;
            if (msgs_left > 0 && nmsg_total > 0) begin
                msgs_left = msgs_left - 1;
                nmsg_total = nmsg_total - 1;
                $display("TB_P10_MEAN%0d: ERROR run=%0s cyc=%0d beat=%0d: node=%0d c=%0d y=0 x=%0d got=%0d exp=%0d",
                         MODE, r_name, cyc, n_out_xfer, NODE, 12 * grp + lane, col,
                         $signed(got), $signed(expv));
            end
        end
    endtask

    // -------------------------------------------------------------------------- drive helpers
    task load_beat(input integer idx);
        begin
            nx_valid = 1'b1;
            nx_data  = stim[r_inb + idx][95:0];
            nx_mask  = stim[r_inb + idx][107:96];
            nx_tag   = stim[r_inb + idx][143:112];
        end
    endtask

    task drive_idle;                       // in_valid low, poison on the payload
        begin
            nx_valid = 1'b0;
            nx_data  = {prng, xs32(prng ^ 32'hA5A5A5A5), xs32(prng + 32'h01234567)};
            nx_mask  = prng[27:16];
            nx_tag   = xs32(prng ^ 32'h0F0F0F0F);
        end
    endtask

    task begin_stream;
        begin
            stream_on = 1'b1;
            beat_idx  = 0;
            offering  = 1'b1;
            gap_cnt   = 0;
            load_beat(0);
        end
    endtask

    function integer next_gap(input integer idx);
        begin
            case (r_inm)
                1:       next_gap = (prng[2:1] == 2'd0) ? {28'd0, prng[10:7]} : 0;   // 1/4 of the beats, 0..15 idle cycles
                2:       next_gap = r_inp;
                3:       next_gap = ((idx % LGP) == LGQ) ? r_inp : 0;
                default: next_gap = 0;
            endcase
        end
    endfunction

    task compute_ready;
        begin
            case (r_outm)
                1:       nx_ready = (prng[19:16] < r_outp[3:0]);     // r_outp/16 of the cycles
                2:       nx_ready = (r_outp <= 1) ? 1'b1 : ((run_cyc % r_outp) == 0);
                3:       nx_ready = (run_cyc >= r_outp);             // low for the first r_outp cycles
                4:       nx_ready = (stall_age >= r_outp);           // every beat is held r_outp cycles
                default: nx_ready = 1'b1;
            endcase
        end
    endtask

    task start_reset;
        begin
            stream_on = 1'b0;
            offering  = 1'b0;
            phase     = PH_RST;
            exp_mode  = EM_POSTRST;
            rst_cnt   = 3;
            nx_rstn   = 1'b0;
            probe_idx = (beat_idx < r_nin) ? beat_idx : r_nin - 1;
            if (!(r_a1[6] && r_kind == 1)) drive_idle;
        end
    endtask

    task end_run;
        begin
            phase = PH_END;
        end
    endtask

    // -------------------------------------------------------------------- observation mutants
    task apply_mutant;
        integer l;
        begin
            case (mut)
                8'd1:  if (sv_out_valid && n_out_xfer == 3) sv_data[40] = ~sv_data[40];
                8'd2:  if (sv_out_valid && n_out_xfer == 2) begin
                           if (MODE == 6) sv_group = sv_group ^ 4'd1; else sv_col = sv_col ^ 6'd1;
                       end
                8'd3:  if (sv_out_valid && n_out_xfer == 1) sv_mask = sv_mask ^ 12'h008;
                8'd4:  if (sv_out_valid && n_out_xfer == 1) sv_tag = sv_tag ^ 32'h1;
                8'd5:  if (sv_out_valid && n_out_xfer == 1) sv_err = sv_err | 12'h080;
                8'd6:  if (sv_out_valid && !out_ready && stall_age == 1) sv_out_valid = 1'b0;
                8'd7:  if (sv_out_valid && !out_ready && stall_age == 1) sv_data[0] = ~sv_data[0];
                8'd8:  sv_fault = 1'b0;
                8'd9:  if (run_cyc == 100) sv_fault = 1'b1;
                8'd10: sv_done = 1'b0;
                8'd11: sv_busy = 1'b1;
                8'd12: sv_in_ready = sv_in_ready | ~sv_busy;
                8'd13: if (ghost_arm) begin
                           sv_out_valid = 1'b1;
                           {sv_data, sv_group, sv_col, sv_mask, sv_err, sv_tag} = ghost_pl;
                           ghost_arm = 1'b0;
                       end
                8'd15: begin sv_group = 4'd0; sv_col = 6'd0; end
                8'd17: sv_tag = 32'd0;
                8'd18: sv_mask = 12'hFFF;
                8'd19: for (l = 0; l < 12; l = l + 1) if (!sv_mask[l]) sv_data[8 * l] = 1'b1;
                8'd20: if (n_in_xfer >= 100) sv_in_ready = 1'b0;
                default: ;
            endcase
        end
    endtask

    task sample;
        begin
            sv_in_ready  = d_in_ready;
            sv_out_valid = d_out_valid;
            sv_busy      = d_busy;
            sv_done      = d_done;
            sv_fault     = d_fault;
            sv_data      = d_out_data;
            sv_group     = d_out_group;
            sv_col       = d_out_col;
            sv_mask      = d_out_mask;
            sv_err       = d_out_error;
            sv_tag       = d_out_tag;
            if (mut != 8'd0 && armed) apply_mutant;
        end
    endtask

    // ------------------------------------------------------------------------------- monitors
    task monitor;
        integer l;
        reg [167:0] e;
        reg [PLW-1:0] pl;
        begin
            in_xfer  = in_valid && sv_in_ready && rst_n_i;
            out_xfer = sv_out_valid && out_ready && rst_n_i;
            if (rst_n_i) rst_low = 0; else rst_low = rst_low + 1;
            pl = {sv_data, sv_group, sv_col, sv_mask, sv_err, sv_tag};

            if (armed && (rst_n_i || rst_low >= 2)) begin
                if ((^{sv_in_ready, sv_out_valid, sv_busy, sv_done, sv_fault}) === 1'bx)
                    err_i("a control output (in_ready/out_valid/busy/done/fault) is X or Z");
            end

            case (exp_mode)
                EM_IDLE: if (rst_n_i) begin
                    if (sv_busy)      err_i("busy high while idle (before start)");
                    if (sv_out_valid) err_i("out_valid high while idle (before start)");
                    if (sv_fault)     err_i("fault high while idle (before start)");
                end
                EM_RUN: begin
                    if (sv_fault && !(r_kind == 2 && (phase == PH_FWAIT || (in_valid && beat_idx == r_a0))))
                        err_i("fault asserted");
                    if (phase == PH_RUN && run_age >= 2 && sv_done)
                        err_i("done asserted before the last output beat was accepted");
                    if (phase == PH_RUN && first_xfer_seen && !sv_busy)
                        err_i("busy dropped in the middle of the run");
                end
                EM_POSTRST: if (rst_n_i || rst_low >= 2) begin
                    if (sv_busy)      err_i("busy high after reset");
                    if (sv_out_valid) err_i("out_valid high after reset");
                    if (sv_fault)     err_i("fault high after reset");
                    if (sv_done)      err_i("done high after reset");
                end
                default: ;
            endcase

            // ---- input side
            if (in_xfer) begin
                checks = checks + 1;
                if (!sv_busy) err_i("input beat accepted while busy=0");
                n_in_xfer = n_in_xfer + 1;
                first_xfer_seen = 1'b1;
                if (n_in_xfer > r_nin) err_i("more input beats accepted than the run contains");
            end

            // ---- output side: payload stable while valid && !ready (INTERFACE.md section 5)
            if (rst_n_i && prev_ok && prev_ov && !prev_or) begin
                if (!sv_out_valid) begin
                    err_i("out_valid dropped while out_ready was low");
                    stall_bad = 1'b1;
                end else if (pl !== prev_pl) begin
                    err_i("output payload changed while out_ready was low");
                    stall_bad = 1'b1;
                end
            end
            if (out_xfer) begin
                if (prev_ok && prev_ov && !prev_or && !stall_bad) checks = checks + 1;   // stalled beat kept a stable payload
                if (n_out_xfer < r_nout) begin
                    e = expm[r_outb + n_out_xfer];
                    for (l = 0; l < 12; l = l + 1) begin
                        checks = checks + 1;
                        if (sv_data[8 * l +: 8] !== e[8 * l +: 8]) begin
                            if (msgs_left > 0 && nmsg_total > 0)
                                err_lane(l, sv_data[8 * l +: 8], e[8 * l +: 8], {28'd0, e[155:152]}, {26'd0, e[161:156]});
                            else bump;
                        end
                    end
                    checks = checks + 5;
                    if (sv_mask  !== e[107:96])  err_fld("out_mask",  {20'd0, sv_mask}, {20'd0, e[107:96]});
                    if (sv_err   !== e[119:108]) err_fld("out_error", {20'd0, sv_err},  {20'd0, e[119:108]});
                    if (sv_tag   !== e[151:120]) err_fld("out_tag",   sv_tag,           e[151:120]);
                    if (sv_group !== e[155:152]) err_fld("out_group", {28'd0, sv_group}, {28'd0, e[155:152]});
                    if (sv_col   !== e[161:156]) err_fld("out_col",   {26'd0, sv_col},  {26'd0, e[161:156]});
                    if (r_a1[4] && dfd != 0)
                        $fdisplay(dfd, "OUT %0s %0d %0d %0d %03x %03x %08x %024x", r_name, n_out_xfer,
                                  sv_group, sv_col, sv_mask, sv_err, sv_tag, sv_data);
                end else if (r_kind != 2) begin
                    err_i("unexpected extra output beat");
                end
                if (n_out_xfer == 2) begin
                    ghost_arm = 1'b1;
                    ghost_pl  = pl;
                end
                n_out_xfer = n_out_xfer + 1;
                t_last_out = cyc;
                stall_bad  = 1'b0;
            end
            prev_ok = rst_n_i;
            prev_ov = sv_out_valid;
            prev_or = out_ready;
            prev_pl = pl;
            if (sv_out_valid && !out_xfer) stall_age = stall_age + 1; else stall_age = 0;
        end
    endtask

    // ------------------------------------------------------------------------------ run FSM
    task decide;
        reg probe;
        begin
            nx_start = 1'b0;
            nx_rstn  = 1'b1;
            probe    = 1'b0;
            if (start_hold > 0) begin                           // start held for a few cycles (ignored while busy)
                nx_start   = 1'b1;
                start_hold = start_hold - 1;
            end

            // ---- input stream bookkeeping (a transfer happened at this cycle's posedge)
            if (stream_on) begin
                if (in_xfer) begin
                    beat_idx = beat_idx + 1;
                    offering = 1'b0;
                    gap_cnt  = (beat_idx < r_nin) ? next_gap(beat_idx) : 0;
                end
                if (!offering && beat_idx < r_nin) begin
                    if (gap_cnt == 0) begin
                        offering = 1'b1;
                        load_beat(beat_idx);
                    end else begin
                        gap_cnt = gap_cnt - 1;
                    end
                end
                if (!offering) begin
                    if (beat_idx >= r_nin) stream_on = 1'b0;
                    drive_idle;
                end
            end else begin
                drive_idle;
            end

            case (phase)
                PH_PRE: begin
                    exp_mode = EM_IDLE;
                    if (r_a1[0]) probe = 1'b1;                     // early offer of beat 0 (must not be taken)
                    if (pre_cnt > 0) begin
                        pre_cnt = pre_cnt - 1;
                    end else begin
                        nx_start = 1'b1;
                        start_hold = (r_kind == 0) ? r_a2 : 0;     // a2 of a normal run: extra cycles start stays high
                        phase = PH_START;
                        if (r_a1[5]) begin_stream;                 // offer together with start
                    end
                end
                PH_START: begin
                    exp_mode = EM_RUN;
                    t_start  = cyc;
                    run_age  = 0;
                    phase    = PH_RUN;
                    if (!stream_on && beat_idx == 0 && n_in_xfer == 0 && !r_a1[5]) begin_stream;
                end
                PH_RUN: begin
                    exp_mode = EM_RUN;
                    run_age  = run_age + 1;
                    case (r_kind)
                        0: begin
                            if (beat_idx >= r_nin && r_a1[1]) probe = 1'b1;   // overrun offer
                            if (n_out_xfer >= r_nout) begin
                                phase = PH_POST;
                                post_cnt = 0;
                                done_seen = 1'b0;
                            end
                        end
                        1: begin
                            if (!rst_armed && n_in_xfer >= r_a0) begin
                                rst_armed = 1'b1;
                                rst_delay = r_a2;
                            end
                            if (rst_armed) begin
                                if (rst_delay == 0) start_reset; else rst_delay = rst_delay - 1;
                            end
                        end
                        default: begin                      // negative beat a0 is now presented
                            if (stream_on && offering && beat_idx == r_a0) begin
                                phase = PH_FWAIT;
                                fw_cnt = 0;
                                fault_seen = 1'b0;
                                stream_on = 1'b0;
                                offering = 1'b0;
                                probe_idx = r_a0;
                            end
                        end
                    endcase
                end
                PH_POST: begin
                    exp_mode = EM_RUN;
                    post_cnt = post_cnt + 1;
                    if (r_a1[3]) probe = 1'b1;                     // offer beat 0 after done (must not be taken)
                    if (r_a1[1]) probe = 1'b1;
                    if (sv_done && !sv_busy) done_seen = 1'b1;
                    if (r_a1[2] && done_seen) begin
                        checks = checks + 3;
                        if (sv_out_valid) err_i("out_valid still high after the last output beat");
                        if (n_in_xfer != r_nin) err_i("accepted a wrong number of input beats");
                        end_run;
                    end else if (post_cnt >= 8) begin
                        checks = checks + 3;
                        if (!(sv_done && !sv_busy))
                            err_i("done/busy not settled (done=1, busy=0) 8 cycles after the last output beat");
                        if (sv_out_valid) err_i("out_valid still high after the last output beat");
                        if (n_in_xfer != r_nin) err_i("accepted a wrong number of input beats");
                        end_run;
                    end
                end
                PH_FWAIT: begin
                    exp_mode = EM_RUN;
                    probe = 1'b1;                                  // keep the negative beat on the bus
                    fw_cnt = fw_cnt + 1;
                    if (sv_fault) begin
                        if (!fault_seen) begin
                            fault_seen = 1'b1;
                            fault_age = 0;
                            checks = checks + 1;
                        end else begin
                            fault_age = fault_age + 1;
                        end
                    end else if (fault_seen) begin
                        err_i("fault dropped again before reset (not sticky)");
                        fault_seen = 1'b0;
                        fw_cnt = 24;
                    end
                    if (fault_seen && fault_age >= 24) begin
                        checks = checks + 1;
                        start_reset;
                    end else if (!fault_seen && fw_cnt >= 400 + ((r_outm == 3) ? r_outp : 0)) begin
                        checks = checks + 1;
                        err_i("fault not asserted after a negative lane was presented");
                        start_reset;
                    end
                end
                PH_RST: begin
                    exp_mode = EM_POSTRST;
                    if (r_a1[6] && r_kind == 1) probe = 1'b1;
                    rst_cnt = rst_cnt - 1;
                    if (rst_cnt <= 0) begin
                        nx_rstn = 1'b1;
                        phase = PH_POSTRST;
                        pr_cnt = 0;
                    end else begin
                        nx_rstn = 1'b0;
                    end
                end
                PH_POSTRST: begin
                    exp_mode = EM_POSTRST;
                    pr_cnt = pr_cnt + 1;
                    if (r_a1[6] && r_kind == 1) probe = 1'b1;
                    if (pr_cnt >= 12) begin
                        checks = checks + 4;
                        end_run;
                    end
                end
                default: ;
            endcase

            if (probe) load_beat(probe_idx_sel(phase));

            // ---- watchdog of the run
            if (!timed_out && (phase == PH_RUN || phase == PH_POST || phase == PH_FWAIT) && run_cyc > r_limit) begin
                timed_out = 1'b1;
                err_i("TIMEOUT: the run did not complete");
                start_reset;
            end
            compute_ready;
        end
    endtask

    function integer probe_idx_sel(input integer ph);
        begin
            probe_idx_sel = (ph == PH_RST || ph == PH_POSTRST || ph == PH_FWAIT) ? probe_idx : 0;
        end
    endfunction

    task step;
        begin
            @(negedge clk);
            cyc = cyc + 1;
            run_cyc = cyc - run_t0;
            prng = xs32(prng);
            rst_n_i      = nx_rstn;
            start        = nx_start;
            in_valid     = nx_valid;
            in_data      = nx_data;
            in_lane_mask = nx_mask;
            in_tag       = nx_tag;
            out_ready    = nx_ready;
            #1;
            sample;
            monitor;
            decide;
        end
    endtask

    /* verilator lint_off UNUSEDSIGNAL */
    task begin_run(input integer i);
        begin
            r_name = t_name[i]; r_kind = t_kind[i]; r_inb = t_inb[i];
            r_nin = t_nin[i]; r_outb = t_outb[i]; r_nout = t_nout[i]; r_inm = t_inm[i];
            r_inp = t_inp[i]; r_outm = t_outm[i]; r_outp = t_outp[i]; r_seed = t_seed[i];
            r_a0 = t_a0[i]; r_a1 = t_a1[i]; r_a2 = t_a2[i];
            r_limit = (24 + ((r_inm == 2) ? r_inp : 0)) * r_nin + 40 * r_nout + 3000
                      + ((r_outm == 3) ? r_outp : 0) + ((r_outm == 4) ? 8 * r_outp * r_nout : 0);
            phase = PH_PRE; exp_mode = EM_IDLE;
            pre_cnt = r_a1[2] ? 0 : 1 + (r_seed & 3);
            if (r_a1[0] && pre_cnt < 4) pre_cnt = 4;
            n_in_xfer = 0; n_out_xfer = 0; beat_idx = 0; gap_cnt = 0; stream_on = 1'b0; offering = 1'b0;
            run_t0 = cyc; run_cyc = 0; run_age = 0; first_xfer_seen = 1'b0; done_seen = 1'b0;
            rst_armed = 1'b0; fault_seen = 1'b0; timed_out = 1'b0;
            stall_bad = 1'b0; ghost_arm = 1'b0; stall_age = 0; probe_idx = 0; start_hold = 0;
            prng = r_seed ^ 32'h2545F491;
            if (prng == 32'd0) prng = 32'd1;
            errs0 = errors; msgs_left = 6;
            nx_start = 1'b0; nx_rstn = 1'b1;
            drive_idle;
            compute_ready;
        end
    endtask
    /* verilator lint_on UNUSEDSIGNAL */

    task finish_run;
        integer lat;
        begin
            lat = t_last_out - t_start + 1;
            if (errors == errs0) begin
                runs_pass = runs_pass + 1;
                if (r_a1[7]) $display("RUN %0s PASS in=%0d out=%0d latency=%0d cycles (start..last output)",
                                      r_name, n_in_xfer, n_out_xfer, lat);
                else         $display("RUN %0s PASS in=%0d out=%0d", r_name, n_in_xfer, n_out_xfer);
            end else begin
                runs_fail = runs_fail + 1;
                $display("RUN %0s FAIL in=%0d out=%0d errors=%0d", r_name, n_in_xfer, n_out_xfer, errors - errs0);
            end
        end
    endtask

    // ----------------------------------------------------------------------------- table load
    /* verilator lint_off UNUSEDSIGNAL */
    task load_tables;
        integer fd, nr, i;
        reg [8*24-1:0] nm;
        integer k, nd, ib, ni, ob, no, im, ip, om, op, sd, v0, v1, v2;
        begin
            tagstr = (MODE == 6) ? "m6" : "m2";
            if (!$value$plusargs("VECDIR=%s", vecdir)) begin
                $display("TB_P10_MEAN%0d: FAIL missing +VECDIR plusarg", MODE);
                $fatal(1, "missing +VECDIR");
            end
            dfd = 0;
            if ($value$plusargs("DUMPDIR=%s", dumpdir)) begin
                pth = {dumpdir, "/", tagstr, "_dump.txt"};
                dfd = $fopen(pth, "w");
                if (dfd == 0) begin
                    $display("TB_P10_MEAN%0d: FAIL cannot write %0s", MODE, pth);
                    $fatal(1, "dump");
                end
            end
            pth = {vecdir, "/", tagstr, "_runs.txt"};
            fd = $fopen(pth, "r");
            if (fd == 0) begin
                $display("TB_P10_MEAN%0d: FAIL cannot read %0s", MODE, pth);
                $fatal(1, "runs");
            end
            nr = $fscanf(fd, "%d %d %d\n", nstim, nexp, nruns);
            if (nr != 3 || nstim <= 0 || nstim > MAXB || nexp <= 0 || nexp > MAXB || nruns <= 0 || nruns > MAXR) begin
                $display("TB_P10_MEAN%0d: FAIL bad header in %0s", MODE, pth);
                $fatal(1, "header");
            end
            for (i = 0; i < nruns; i = i + 1) begin
                nr = $fscanf(fd, "%s %d %d %d %d %d %d %d %d %d %d %d %d %d %d\n", nm, k, nd, ib, ni,
                             ob, no, im, ip, om, op, sd, v0, v1, v2);
                if (nr != 15) begin
                    $display("TB_P10_MEAN%0d: FAIL run table line %0d unreadable (%0d fields)", MODE, i + 1, nr);
                    $fatal(1, "table");
                end
                t_name[i] = nm; t_kind[i] = k; t_inb[i] = ib; t_nin[i] = ni;
                t_outb[i] = ob; t_nout[i] = no; t_inm[i] = im; t_inp[i] = ip; t_outm[i] = om;
                t_outp[i] = op; t_seed[i] = sd; t_a0[i] = v0; t_a1[i] = v1[7:0]; t_a2[i] = v2;
                if (nd != NODE || ni < 1 || ni > NIN || no < 0 || no > NOUT || ib + ni > nstim
                    || ob + no > nexp || k < 0 || k > 2) begin
                    $display("TB_P10_MEAN%0d: FAIL run table line %0d is inconsistent with the DUT geometry", MODE, i + 1);
                    $fatal(1, "table");
                end
            end
            $fclose(fd);
            pth = {vecdir, "/", tagstr, "_stim.hex"};
            $readmemh(pth, stim, 0, nstim - 1);
            pth = {vecdir, "/", tagstr, "_exp.hex"};
            $readmemh(pth, expm, 0, nexp - 1);
        end
    endtask
    /* verilator lint_on UNUSEDSIGNAL */

    // -------------------------------------------------------------------------------- main
    integer i0;
    initial begin
        fin = 1'b0; checks = 32'd0; errors = 32'd0;
        cyc = 0; run_t0 = 0; run_cyc = 0; run_age = 0; phase = PH_INIT; exp_mode = EM_NONE;
        armed = 1'b0; stream_on = 1'b0; offering = 1'b0; beat_idx = 0; gap_cnt = 0;
        n_in_xfer = 0; n_out_xfer = 0; rst_low = 0; stall_age = 0; t_start = 0; t_last_out = 0;
        prev_ok = 1'b0; prev_ov = 1'b0; prev_or = 1'b0; prev_pl = 0; ghost_arm = 1'b0; ghost_pl = 0;
        stall_bad = 1'b0; in_xfer = 1'b0; out_xfer = 1'b0; first_xfer_seen = 1'b0;
        r_kind = 0; r_nin = 1; r_nout = 0; r_a0 = 0; r_a1 = 0; r_inm = 0; r_outm = 0;
        r_inp = 0; r_outp = 0; r_inb = 0; r_outb = 0; r_name = "init"; msgs_left = 6; nmsg_total = 60;
        runs_pass = 0; runs_fail = 0; probe_idx = 0; start_hold = 0;
        prng = 32'h1BADB002;
        nx_rstn = 1'b0; nx_start = 1'b0; nx_valid = 1'b0; nx_ready = 1'b1;
        nx_data = 96'd0; nx_mask = 12'd0; nx_tag = 32'd0;
        load_tables;
        wait (go);
        // power-up reset, then the DUT must come out idle
        for (i0 = 0; i0 < 6; i0 = i0 + 1) begin nx_rstn = 1'b0; step; end
        nx_rstn = 1'b1; init_done = 1'b1;
        phase = PH_INIT; exp_mode = EM_POSTRST;
        for (i0 = 0; i0 < 8; i0 = i0 + 1) begin
            nx_rstn = 1'b1;
            step;
            armed = 1'b1;
        end
        for (ri = 0; ri < nruns; ri = ri + 1) begin
            begin_run(ri);
            while (phase != PH_END) step;
            finish_run;
            if (errors >= maxerr) begin
                $display("TB_P10_MEAN%0d: stopping after %0d errors (+MAXERR)", MODE, errors);
                ri = nruns;
            end
        end
        $display("TB_P10_MEAN%0d: runs=%0d pass=%0d fail=%0d checks=%0d errors=%0d cycles=%0d",
                 MODE, runs_pass + runs_fail, runs_pass, runs_fail, checks, errors, cyc);
        if (dfd != 0) $fclose(dfd);
        fin = 1'b1;
    end
endmodule


/* verilator lint_off PROCASSINIT */
module tb_p10_mean_golden;
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg [7:0]  mut = 8'd0;
    reg [31:0] maxerr = 32'd100000;
    reg        go6 = 1'b0, go2 = 1'b0;
    wire       fin6, fin2;
    wire [31:0] ck6, er6, ck2, er2;
    integer    pa;
    reg [31:0] total_checks, total_errors;

    p10_mean_agent #(.MODE(6)) a6 (.clk(clk), .mut(mut), .maxerr(maxerr), .go(go6), .fin(fin6),
                                   .checks(ck6), .errors(er6));
    p10_mean_agent #(.MODE(2)) a2 (.clk(clk), .mut(mut), .maxerr(maxerr), .go(go2), .fin(fin2),
                                   .checks(ck2), .errors(er2));

    initial begin
        if ($value$plusargs("MUT=%d", pa)) mut = pa[7:0];
        if ($value$plusargs("MAXERR=%d", pa)) maxerr = pa[31:0];
        #1 go6 = 1'b1;
        wait (fin6);
        go2 = 1'b1;
        wait (fin2);
        total_checks = ck6 + ck2;
        total_errors = er6 + er2;
        if (total_errors == 32'd0 && total_checks != 32'd0)
            $display("TB_P10_MEAN_GOLDEN: PASS checks=%0d errors=0", total_checks);
        else begin
            $display("TB_P10_MEAN_GOLDEN: FAIL checks=%0d errors=%0d", total_checks, total_errors);
            $fatal(1, "TB_P10_MEAN_GOLDEN failed");
        end
        $finish;
    end

    initial begin
        #2000000000;
        $display("TB_P10_MEAN_GOLDEN: FAIL watchdog");
        $fatal(1, "watchdog");
    end
endmodule
