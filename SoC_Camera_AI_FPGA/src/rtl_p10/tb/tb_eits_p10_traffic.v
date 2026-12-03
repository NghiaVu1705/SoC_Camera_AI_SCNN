// Author TB of eits_p10_traffic after P8-08b (CR-P0-15): the CORE enforces Q1 through its unchanged ports.
//
// Scaled time: the DUT is built with CLK_MHZ = 50 and TIME_DIV chosen so that 1 s = 200 cycles (unit u200, full
// scenario set) and 1 s = 1000 cycles (unit u1000, reduced set); the default parameters (production, TIME_DIV = 1) are
// checked by their derived constants.  eits_p10_traffic_chk (tb_eits_p10_regs_trafchk.v, compile it with this TB) is the
// cycle-accurate scoreboard of the requirement text: exact durations, clamps, lamp safety, sequence, REQ/ACK, fairness.
// Scenarios per unit: reset state; baseline cycle; green_cycles clamps (below 10 s, above 30 s, boundaries, 0, all-ones);
// yellow_cycles / allred_cycles ignored (always exactly 3 s / 1 s); demand cut after the 10 s minimum (demand before the
// minimum, after it, for the running phase, 1-cycle pulses); first phase = demanded phase; restart interlock (IDLE lasts
// 1 s after a disable, fault_clear, reset); ACK latencies, ACK at the last allowed cycle, one cycle too late, never; ACK
// time-out clamps 50..2000 ms; FAULT behaviour, fault_clear, stray ACK; enable low in every state; random demand / ACK
// latency soak with the fairness scoreboard; worst-case fairness wait; illegal state code recovery.
// Prints  TB_P10_TRAFFIC: PASS checks=N errors=0  (or FAIL), exit status 0 / 1.
`timescale 1ns/1ps

module eits_p10_traffic_utb #(
    parameter integer TIME_DIV = 250000,
    parameter integer FULL     = 1,
    parameter [8*8-1:0] TAG    = "u200"
) (
    input  wire        clk,
    input  wire        go,
    output reg         done,
    output wire [31:0] o_checks,
    output wire [31:0] o_errors,
    output wire [31:0] o_green,
    output wire [31:0] o_green_cut,
    output wire [31:0] o_fault,
    output wire [31:0] o_max_wait
);
    localparam integer CLK_MHZ = 50;
    localparam integer CPS   = (CLK_MHZ * 1000000) / TIME_DIV;
    localparam integer G_MIN = 10 * CPS;
    localparam integer G_MAX = 30 * CPS;
    localparam integer T_Y   = 3 * CPS;
    localparam integer T_AR  = CPS;
    localparam integer A_MIN = (CPS * 50) / 1000;
    localparam integer A_MAX = 2 * CPS;
    localparam integer LIMIT = 200 * CPS;
    localparam [3:0] S_IDLE = 4'd0, S_GNS = 4'd1, S_YNS = 4'd2, S_RNS = 4'd3, S_GEW = 4'd4, S_YEW = 4'd5,
                     S_REW = 4'd6, S_REQ = 4'd7, S_FLT = 4'd8;

    reg rst_n = 1'b0, enable = 1'b0, demand_valid = 1'b0, demand_phase = 1'b0, ack = 1'b0, fault_clear = 1'b0;
    reg stray_ack = 1'b0;
    reg [31:0] green_cycles = 32'd0, yellow_cycles = 32'd0, allred_cycles = 32'd0, ack_timeout_cycles = 32'd0;
    wire        req_valid;
    wire [1:0]  req_phase;
    wire [2:0]  lamp_ns, lamp_ew;
    wire        fault, stale;
    wire [3:0]  state;

    eits_p10_traffic #(.CLK_MHZ(CLK_MHZ), .TIME_DIV(TIME_DIV)) dut (
        .clk(clk), .rst_n(rst_n), .enable(enable),
        .demand_valid(demand_valid), .demand_phase(demand_phase),
        .req_valid(req_valid), .req_phase(req_phase), .ack(ack | stray_ack),
        .green_cycles(green_cycles), .yellow_cycles(yellow_cycles), .allred_cycles(allred_cycles),
        .ack_timeout_cycles(ack_timeout_cycles), .fault_clear(fault_clear),
        .lamp_ns(lamp_ns), .lamp_ew(lamp_ew), .fault(fault), .stale(stale), .state(state));

    // ---------------------------------------------------------------- scoreboard
    reg         chk_en = 1'b1;
    reg  [31:0] exp_req = 32'd1 + 32'd1;
    reg         skip_green = 1'b0;
    wire [31:0] c_checks, c_errors, n_green, n_green_cut, n_yellow, n_allred, n_req, n_fault, mw_ns, mw_ew;
    wire [31:0] last_idle_len, last_green_len, last_req_len;
    eits_p10_traffic_chk #(.CLK_MHZ(CLK_MHZ), .TIME_DIV(TIME_DIV), .TAG(TAG)) chk (
        .clk(clk), .arm(rst_n & chk_en),
        .enable_i(enable), .demand_valid_i(demand_valid), .demand_phase_i(demand_phase), .fault_clear_i(fault_clear),
        .green_cfg_i(green_cycles), .ackto_cfg_i(ack_timeout_cycles), .exp_req_len_i(exp_req),
        .skip_green_exact_i(skip_green),
        .req_valid(req_valid), .req_phase(req_phase), .lamp_ns(lamp_ns), .lamp_ew(lamp_ew),
        .fault(fault), .stale(stale), .state(state),
        .checks(c_checks), .errors(c_errors), .n_green(n_green), .n_green_cut(n_green_cut), .n_yellow(n_yellow),
        .n_allred(n_allred), .n_req(n_req), .n_fault(n_fault), .max_wait_ns(mw_ns), .max_wait_ew(mw_ew),
        .last_idle_len(last_idle_len), .last_green_len(last_green_len), .last_req_len(last_req_len));

    integer extra_checks = 0, extra_errors = 0;
    assign o_checks    = c_checks + extra_checks;
    assign o_errors    = c_errors + extra_errors;
    assign o_green     = n_green;
    assign o_green_cut = n_green_cut;
    assign o_fault     = n_fault;
    assign o_max_wait  = (mw_ns > mw_ew) ? mw_ns : mw_ew;

    task tc(input cond, input [8*64-1:0] msg);
        begin
            extra_checks = extra_checks + 1;
            if (!cond) begin
                extra_errors = extra_errors + 1;
                $display("FAIL[%0s]: %0s state=%0d t=%0t", TAG, msg, state, $time);
            end
        end
    endtask

    // ---------------------------------------------------------------- ACK model
    // ack is visible in the REQ cycle number dly + 1 (REQ length dly + 1); dly = 0: never.  ack_rand: random latency that
    // still meets the time-out.
    integer ack_dly = 1;
    reg     ack_rand = 1'b0;
    integer req_age = 0, cur_dly = 1;
    reg [31:0] rnd = 32'h1357_9BDF;
    function [31:0] lfsr_next(input [31:0] v);
        begin lfsr_next = {v[30:0], v[31] ^ v[21] ^ v[1] ^ v[0]}; end
    endfunction
    integer ackto_c;
    always @(posedge clk) begin
        rnd <= lfsr_next(lfsr_next(lfsr_next(rnd)));
        if (req_valid) begin
            req_age <= req_age + 1;
            if (cur_dly > 0 && (req_age + 1) == cur_dly) ack <= 1'b1; else ack <= 1'b0;
        end else begin
            req_age <= 0;
            ack <= 1'b0;
            ackto_c = (ack_timeout_cycles < A_MIN) ? A_MIN : (ack_timeout_cycles > A_MAX) ? A_MAX : ack_timeout_cycles;
            cur_dly <= ack_rand ? (1 + (rnd[15:0] % (ackto_c - 1))) : ack_dly;
        end
    end

    // ---------------------------------------------------------------- helpers
    integer guard;
    task clocks(input integer n);
        begin
            repeat (n) @(posedge clk);
            #1;
        end
    endtask
    task wait_state(input [3:0] s);
        begin
            guard = 0;
            while (state !== s && guard < LIMIT) begin @(posedge clk); #1; guard = guard + 1; end
            tc(guard < LIMIT, "timeout waiting for a state");
        end
    endtask
    task wait_not_state(input [3:0] s);
        begin
            guard = 0;
            while (state === s && guard < LIMIT) begin @(posedge clk); #1; guard = guard + 1; end
            tc(guard < LIMIT, "timeout leaving a state");
        end
    endtask
    task wait_yellow;
        begin
            guard = 0;
            while (state !== S_YNS && state !== S_YEW && guard < LIMIT) begin @(posedge clk); #1; guard = guard + 1; end
            tc(guard < LIMIT, "timeout waiting for a yellow state");
        end
    endtask
    task wait_greens(input integer n);        // n more completed green runs
        integer target;
        begin
            target = n_green + n;
            guard = 0;
            while (n_green < target && guard < LIMIT * 4) begin @(posedge clk); #1; guard = guard + 1; end
            tc(guard < LIMIT * 4, "timeout waiting for green runs");
        end
    endtask
    task set_ack(input integer dly);
        begin
            ack_dly = dly; ack_rand = 1'b0;
            exp_req = (dly > 0) ? (dly + 1) : 32'd0;
        end
    endtask
    task set_ack_rand;
        begin
            ack_rand = 1'b1; exp_req = 32'd0;
        end
    endtask
    task pulse_clear;
        begin
            @(posedge clk); #1; fault_clear = 1'b1;
            @(posedge clk); #1; fault_clear = 1'b0;
        end
    endtask

    integer i, k, n0, c_e, c_r, cyc;
    reg [31:0] r;
    integer segs;
    integer ackto_probe;
    reg [3:0] sv;

    // cycle counter for timing measurements
    always @(posedge clk) cyc <= cyc + 1;
    initial cyc = 0;

    initial begin
        done = 1'b0;
        green_cycles = G_MIN; yellow_cycles = T_Y; allred_cycles = T_AR; ack_timeout_cycles = CPS / 5;
        wait (go);
        // ====================================================== S1. reset state
        clocks(5);
        rst_n = 1'b1;
        clocks(3);
        tc(state === S_IDLE && lamp_ns === 3'b100 && lamp_ew === 3'b100, "after reset: IDLE, all red");
        tc(req_valid === 1'b0 && fault === 1'b0 && stale === 1'b0, "after reset: no request, no fault");
        clocks(2 * T_AR + 5);
        tc(state === S_IDLE, "disabled: stays IDLE");

        // ====================================================== S2. baseline cycle with a prompt ACK
        set_ack(1);
        enable = 1'b1;
        wait_greens(4);
        tc(last_idle_len >= T_AR, "first green came after the 1 s all-red interlock");
        tc(last_green_len == G_MIN, "baseline green = configured 10 s");
        tc(last_req_len == 2, "closed-loop REQ lasts 2 cycles");

        // ====================================================== S3. green_cycles clamps, yellow/allred ignored
        wait_yellow; green_cycles = 32'd1;           wait_greens(2);
        tc(last_green_len == G_MIN, "green_cycles 1 clamped to 10 s");
        wait_yellow; green_cycles = 32'd0;           wait_greens(2);
        tc(last_green_len == G_MIN, "green_cycles 0 clamped to 10 s");
        wait_yellow; green_cycles = G_MIN - 1;       wait_greens(2);
        tc(last_green_len == G_MIN, "green_cycles 10 s - 1 clamped to 10 s");
        wait_yellow; green_cycles = G_MIN + 1;       wait_greens(2);
        tc(last_green_len == G_MIN + 1, "green_cycles 10 s + 1 kept");
        wait_yellow; green_cycles = 15 * CPS;        wait_greens(2);
        tc(last_green_len == 15 * CPS, "green_cycles 15 s kept");
        wait_yellow; green_cycles = G_MAX;           wait_greens(2);
        tc(last_green_len == G_MAX, "green_cycles 30 s kept");
        wait_yellow; green_cycles = G_MAX + 1;       wait_greens(2);
        tc(last_green_len == G_MAX, "green_cycles 30 s + 1 clamped to 30 s");
        wait_yellow; green_cycles = 32'hFFFF_FFFF;   wait_greens(2);
        tc(last_green_len == G_MAX, "green_cycles all-ones clamped to 30 s");
        wait_yellow; green_cycles = 32'h8000_0000;   wait_greens(1);
        tc(last_green_len == G_MAX, "green_cycles 0x80000000 clamped to 30 s");
        wait_yellow; green_cycles = G_MIN;
        yellow_cycles = 32'd1; allred_cycles = 32'd1;           wait_greens(2);
        tc(n_yellow > 0 && n_allred > 0, "yellow / allred runs seen");
        yellow_cycles = 32'd0; allred_cycles = 32'd0;           wait_greens(1);
        yellow_cycles = 10 * CPS; allred_cycles = 5 * CPS;      wait_greens(2);
        yellow_cycles = 32'hFFFF_FFFF; allred_cycles = 32'hFFFF_FFFF; wait_greens(2);
        yellow_cycles = T_Y; allred_cycles = T_AR;

        // ====================================================== S4. demand cut (the checker applies the exact rule)
        wait_yellow; green_cycles = G_MAX;
        // (a) demand of EW during the NS green, before the 10 s minimum: the green ends at 10 s
        wait_state(S_YNS); wait_state(S_GNS);
        clocks(CPS / 2);
        demand_valid = 1'b1; demand_phase = 1'b1;
        wait_state(S_GEW); clocks(2); demand_valid = 1'b0;
        tc(last_green_len == G_MIN, "demand before the minimum: NS green cut at exactly 10 s");
        // (b) demand of NS during the same EW green, a few cycles after the 10 s minimum
        clocks(G_MIN + 5);
        demand_valid = 1'b1; demand_phase = 1'b0;
        wait_state(S_GNS); clocks(2); demand_valid = 1'b0;
        tc(last_green_len > G_MIN && last_green_len < G_MIN + 20, "demand after the minimum: EW green ends right after the demand");
        // (c) demand of the phase that is already green: no effect, green runs to the configured 30 s
        wait_state(S_YNS); wait_state(S_GNS);
        clocks(CPS);
        demand_valid = 1'b1; demand_phase = 1'b0;
        wait_state(S_YNS); demand_valid = 1'b0;
        tc(last_green_len == G_MAX, "demand of the green phase itself does not shorten the green");
        // (d) 1-cycle demand pulses: before the minimum nothing, after it the green ends at once
        wait_state(S_GEW);
        clocks(5);
        demand_valid = 1'b1; demand_phase = 1'b0; clocks(1); demand_valid = 1'b0;
        clocks(G_MIN + 10);
        tc(state === S_GEW, "pulse before the minimum did not end the green");
        demand_valid = 1'b1; demand_phase = 1'b0; clocks(1); demand_valid = 1'b0;
        wait_state(S_YEW);
        tc(last_green_len <= G_MIN + 5 + G_MIN + 10 + 6 && last_green_len >= G_MIN, "pulse after the minimum ends the green");
        // (e) invalid demand (valid = 0) with the phase bit set does nothing
        wait_state(S_GNS);
        demand_valid = 1'b0; demand_phase = 1'b1;
        wait_state(S_YNS);
        tc(last_green_len == G_MAX, "demand_phase without demand_valid is ignored");
        demand_phase = 1'b0;
        wait_yellow; green_cycles = G_MIN;

        // ====================================================== S5. restart interlock and first phase
        wait_state(S_GNS); clocks(100);
        enable = 1'b0; clocks(3); enable = 1'b1;
        wait_state(S_REQ); wait_not_state(S_REQ);
        tc(last_idle_len == T_AR, "brief disable: IDLE lasts exactly 1 s before the next first green");
        wait_state(S_GEW); clocks(10);
        enable = 1'b0; clocks(2 * T_AR + 20);
        tc(state === S_IDLE, "disabled for a long time: IDLE");
        c_e = cyc; enable = 1'b1;
        wait_state(S_REQ); c_r = cyc;
        tc(c_r - c_e <= 3, "disabled longer than 1 s: first request right after enable");
        wait_not_state(S_REQ);
        tc(state === S_GNS, "no demand: first green is NS");
        // first phase = demanded phase
        enable = 1'b0; clocks(2 * T_AR + 20);
        demand_valid = 1'b1; demand_phase = 1'b1;
        enable = 1'b1; wait_state(S_REQ); wait_not_state(S_REQ);
        tc(state === S_GEW, "EW demanded at start: first green is EW");
        demand_valid = 1'b0;
        enable = 1'b0; clocks(2 * T_AR + 20);
        demand_valid = 1'b1; demand_phase = 1'b0;
        enable = 1'b1; wait_state(S_REQ); wait_not_state(S_REQ);
        tc(state === S_GNS, "NS demanded at start: first green is NS");
        demand_valid = 1'b0;
        enable = 1'b0; clocks(2 * T_AR + 20);
        demand_valid = 1'b0; demand_phase = 1'b1;
        enable = 1'b1; wait_state(S_REQ); wait_not_state(S_REQ);
        tc(state === S_GNS, "demand_phase without valid at start: first green is NS");
        demand_phase = 1'b0;
        wait_greens(2);

        // ====================================================== S6. ACK latency, time-out boundary, FAULT
        set_ack(5);                 wait_greens(2);
        tc(last_req_len == 6, "ACK latency 5: REQ lasts 6 cycles");
        set_ack(A_MIN + 1);         wait_greens(1);
        ack_timeout_cycles = CPS / 5;                     // 200 ms
        set_ack(CPS / 5 - 1);       wait_greens(2);       // ACK visible in the last allowed cycle (REQ length = time-out)
        tc(n_fault == 0 && last_req_len == CPS / 5, "ACK in the last allowed cycle is accepted");
        n0 = n_fault;
        set_ack(CPS / 5);           wait_state(S_FLT);    // one cycle too late
        clocks(2);
        tc(n_fault == n0 + 1, "ACK one cycle too late: fault");
        tc(last_req_len == CPS / 5, "REQ ran for exactly the time-out");
        tc(fault === 1'b1 && stale === 1'b1 && req_valid === 1'b0 && lamp_ns === 3'b100 && lamp_ew === 3'b100,
           "FAULT: fault, stale, all red, no request");
        clocks(3 * CPS);
        tc(state === S_FLT && fault === 1'b1, "FAULT persists without fault_clear");
        stray_ack = 1'b1; clocks(10); stray_ack = 1'b0;
        tc(state === S_FLT, "ACK in FAULT is ignored");
        demand_valid = 1'b1; demand_phase = 1'b1; clocks(10); demand_valid = 1'b0;
        tc(state === S_FLT, "demand in FAULT is ignored");
        // fault_clear: back to IDLE, fault / stale cleared, first green after 1 s
        set_ack(1);
        pulse_clear;
        clocks(2);
        tc(state === S_IDLE && fault === 1'b0 && stale === 1'b0, "fault_clear: IDLE with fault and stale cleared");
        wait_state(S_REQ); wait_not_state(S_REQ);
        tc(last_idle_len == T_AR, "after fault_clear IDLE lasts exactly 1 s");
        wait_greens(1);
        // fault_clear and strays while running do nothing
        wait_state(S_GNS); clocks(20);
        pulse_clear; clocks(5);
        tc(state === S_GNS, "fault_clear while not in FAULT does nothing");
        stray_ack = 1'b1; clocks(5); stray_ack = 1'b0;
        tc(state === S_GNS, "ACK outside REQ is ignored");
        wait_state(S_YNS);
        stray_ack = 1'b1; clocks(5); stray_ack = 1'b0;
        wait_greens(1);
        // no ACK at all: time-out lengths with the clamps
        set_ack(0);
        for (i = 0; i < 9; i = i + 1) begin
            wait_state(S_FLT);
            case (i)
                0: ack_timeout_cycles = 32'd0;
                1: ack_timeout_cycles = 32'd1;
                2: ack_timeout_cycles = A_MIN;
                3: ack_timeout_cycles = A_MIN + 1;
                4: ack_timeout_cycles = CPS / 10;
                5: ack_timeout_cycles = A_MAX - 1;
                6: ack_timeout_cycles = A_MAX;
                7: ack_timeout_cycles = A_MAX + 1;
                default: ack_timeout_cycles = 32'hFFFF_FFFF;
            endcase
            clocks(4);
            pulse_clear;
            wait_state(S_REQ); wait_state(S_FLT); clocks(2);
            case (i)
                0: tc(last_req_len == A_MIN, "ack time-out 0 clamped to 50 ms");
                1: tc(last_req_len == A_MIN, "ack time-out 1 clamped to 50 ms");
                2: tc(last_req_len == A_MIN, "ack time-out 50 ms kept");
                3: tc(last_req_len == A_MIN + 1, "ack time-out 50 ms + 1 kept");
                4: tc(last_req_len == CPS / 10, "ack time-out 100 ms kept");
                5: tc(last_req_len == A_MAX - 1, "ack time-out 2 s - 1 kept");
                6: tc(last_req_len == A_MAX, "ack time-out 2 s kept");
                7: tc(last_req_len == A_MAX, "ack time-out 2 s + 1 clamped to 2 s");
                default: tc(last_req_len == A_MAX, "ack time-out all-ones clamped to 2 s");
            endcase
        end
        ack_timeout_cycles = CPS / 5;
        set_ack(1);
        pulse_clear;
        wait_greens(2);

        if (FULL != 0) begin
            // ================================================== S7. enable low in every state
            for (i = 0; i < 8; i = i + 1) begin
                case (i)
                    0: sv = S_GNS;  1: sv = S_YNS;  2: sv = S_RNS;  3: sv = S_REQ;
                    4: sv = S_GEW;  5: sv = S_YEW;  6: sv = S_REW;  default: sv = S_FLT;
                endcase
                if (sv == S_REQ) set_ack(20);
                if (sv == S_FLT) set_ack(0);
                wait_state(sv);
                clocks(5);
                if (sv == S_REQ) tc(state === S_REQ, "REQ in progress when enable drops");
                enable = 1'b0; clocks(2);
                tc(state === S_IDLE && fault === 1'b0 && stale === 1'b0 && req_valid === 1'b0 &&
                   lamp_ns === 3'b100 && lamp_ew === 3'b100, "enable low: IDLE, all red, fault cleared");
                clocks(3);
                set_ack(1);
                enable = 1'b1;
                wait_state(S_REQ); wait_not_state(S_REQ);
            end
            wait_greens(2);

            // ================================================== S8. worst-case fairness wait (slow ACKs, demand just missed)
            wait_yellow; green_cycles = G_MAX; ack_timeout_cycles = A_MAX;
            set_ack(A_MAX - 1);
            for (i = 0; i < 3; i = i + 1) begin
                wait_state(S_YNS); demand_valid = 1'b1; demand_phase = 1'b0;      // NS just ended its green
                wait_state(S_GNS); clocks(5); demand_valid = 1'b0;
                wait_state(S_YEW); demand_valid = 1'b1; demand_phase = 1'b1;      // EW just ended its green
                wait_state(S_GEW); clocks(5); demand_valid = 1'b0;
            end
            tc((mw_ns > mw_ew ? mw_ns : mw_ew) >= 20 * CPS, "worst-case scenario produced a long wait (>= 20 s)");
            tc(mw_ns <= 40 * CPS && mw_ew <= 40 * CPS, "worst-case wait of a persistent demand <= 40 s");
            $display("[%0s] worst demand wait NS=%0d EW=%0d cycles (1 s = %0d cycles, limit %0d)", TAG, mw_ns, mw_ew, CPS, 40 * CPS);
            set_ack(1);

            // ================================================== S9. random demand and ACK latency soak
            ack_timeout_cycles = CPS / 5;
            set_ack_rand;
            segs = 60;
            for (k = 0; k < segs; k = k + 1) begin
                r = rnd;
                demand_valid = r[4] | r[5]; demand_phase = r[6];
                clocks(1 + (r[19:7] % (14 * CPS)));
                if (r[28]) begin
                    // sometimes change the green configuration inside a yellow (safe window for the scoreboard)
                    wait_yellow; green_cycles = G_MIN + (rnd[23:8] % (G_MAX - G_MIN + 1));
                end
            end
            demand_valid = 1'b0;
            set_ack(1);
            wait_greens(2);

            // ================================================== S10. illegal state code recovery (last: suppresses the scoreboard)
            wait_state(S_GNS); clocks(10);
            chk_en = 1'b0;
            @(negedge clk); dut.st = 4'd12;
            #1; tc(lamp_ns === 3'b100 && lamp_ew === 3'b100, "illegal state code: all lamps red");
            @(posedge clk); #1;
            tc(state === S_IDLE, "illegal state code falls back to IDLE");
            tc(lamp_ns === 3'b100 && lamp_ew === 3'b100 && req_valid === 1'b0, "after the fallback: all red, no request");
            @(negedge clk); dut.st = 4'd15;
            #1; tc(lamp_ns === 3'b100 && lamp_ew === 3'b100, "illegal state code 15: all lamps red");
            @(posedge clk); #1;
            tc(state === S_IDLE, "illegal state code 15 falls back to IDLE");
        end
        clocks(5);
        done = 1'b1;
    end
endmodule

module tb_eits_p10_traffic;
    reg clk = 1'b0;
    always #10 clk = ~clk;
    reg go = 1'b0;

    wire done_a, done_b;
    wire [31:0] ck_a, er_a, ck_b, er_b, gr_a, gr_b, gc_a, gc_b, fl_a, fl_b, mw_a, mw_b;
    eits_p10_traffic_utb #(.TIME_DIV(250000), .FULL(1), .TAG("u200")) u200 (
        .clk(clk), .go(go), .done(done_a), .o_checks(ck_a), .o_errors(er_a), .o_green(gr_a), .o_green_cut(gc_a),
        .o_fault(fl_a), .o_max_wait(mw_a));
    eits_p10_traffic_utb #(.TIME_DIV(50000), .FULL(0), .TAG("u1000")) u1000 (
        .clk(clk), .go(go), .done(done_b), .o_checks(ck_b), .o_errors(er_b), .o_green(gr_b), .o_green_cut(gc_b),
        .o_fault(fl_b), .o_max_wait(mw_b));

    // derived constants of the production parameters (TIME_DIV = 1): 50 MHz, 25 MHz fallback, 100 MHz what-if
    eits_p10_traffic #(.CLK_MHZ(50))  p50  (.clk(1'b0), .rst_n(1'b1), .enable(1'b0), .demand_valid(1'b0), .demand_phase(1'b0),
        .req_valid(), .req_phase(), .ack(1'b0), .green_cycles(32'd0), .yellow_cycles(32'd0), .allred_cycles(32'd0),
        .ack_timeout_cycles(32'd0), .fault_clear(1'b0), .lamp_ns(), .lamp_ew(), .fault(), .stale(), .state());
    eits_p10_traffic #(.CLK_MHZ(25))  p25  (.clk(1'b0), .rst_n(1'b1), .enable(1'b0), .demand_valid(1'b0), .demand_phase(1'b0),
        .req_valid(), .req_phase(), .ack(1'b0), .green_cycles(32'd0), .yellow_cycles(32'd0), .allred_cycles(32'd0),
        .ack_timeout_cycles(32'd0), .fault_clear(1'b0), .lamp_ns(), .lamp_ew(), .fault(), .stale(), .state());
    eits_p10_traffic #(.CLK_MHZ(100)) p100 (.clk(1'b0), .rst_n(1'b1), .enable(1'b0), .demand_valid(1'b0), .demand_phase(1'b0),
        .req_valid(), .req_phase(), .ack(1'b0), .green_cycles(32'd0), .yellow_cycles(32'd0), .allred_cycles(32'd0),
        .ack_timeout_cycles(32'd0), .fault_clear(1'b0), .lamp_ns(), .lamp_ew(), .fault(), .stale(), .state());
    // default instance (no parameter override): CLK_MHZ = 50, TIME_DIV = 1
    eits_p10_traffic pdef  (.clk(1'b0), .rst_n(1'b1), .enable(1'b0), .demand_valid(1'b0), .demand_phase(1'b0),
        .req_valid(), .req_phase(), .ack(1'b0), .green_cycles(32'd0), .yellow_cycles(32'd0), .allred_cycles(32'd0),
        .ack_timeout_cycles(32'd0), .fault_clear(1'b0), .lamp_ns(), .lamp_ew(), .fault(), .stale(), .state());

    integer checks = 0, errors = 0;
    task check_eq(input [31:0] got, input [31:0] exp, input [8*64-1:0] msg);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("FAIL: %0s got=%0d exp=%0d", msg, got, exp);
            end
        end
    endtask

    initial begin
        #5;
        // 50 MHz production constants: 10 s, 30 s, 3 s, 1 s, 50 ms, 2 s
        check_eq(p50.G_MIN, 32'd500_000_000,  "50 MHz: green min = 10 s");
        check_eq(p50.G_MAX, 32'd1_500_000_000, "50 MHz: green max = 30 s");
        check_eq(p50.T_YEL, 32'd150_000_000,  "50 MHz: yellow = 3 s");
        check_eq(p50.T_AR,  32'd50_000_000,   "50 MHz: all-red = 1 s");
        check_eq(p50.A_MIN, 32'd2_500_000,    "50 MHz: ACK time-out min = 50 ms");
        check_eq(p50.A_MAX, 32'd100_000_000,  "50 MHz: ACK time-out max = 2 s");
        check_eq(pdef.G_MIN, 32'd500_000_000, "default parameters = 50 MHz, real time (green min)");
        check_eq(pdef.G_MAX, 32'd1_500_000_000, "default parameters (green max)");
        check_eq(pdef.T_YEL, 32'd150_000_000, "default parameters (yellow)");
        check_eq(pdef.T_AR,  32'd50_000_000,  "default parameters (all-red)");
        check_eq(p25.G_MIN, 32'd250_000_000,  "25 MHz: green min = 10 s");
        check_eq(p25.G_MAX, 32'd750_000_000,  "25 MHz: green max = 30 s");
        check_eq(p25.T_YEL, 32'd75_000_000,   "25 MHz: yellow = 3 s");
        check_eq(p25.T_AR,  32'd25_000_000,   "25 MHz: all-red = 1 s");
        check_eq(p25.A_MIN, 32'd1_250_000,    "25 MHz: ACK time-out min = 50 ms");
        check_eq(p25.A_MAX, 32'd50_000_000,   "25 MHz: ACK time-out max = 2 s");
        check_eq(p100.G_MIN, 32'd1_000_000_000, "100 MHz: green min = 10 s");
        check_eq(p100.G_MAX, 32'd3_000_000_000, "100 MHz: green max = 30 s (fits 32 bits)");
        check_eq(p100.T_YEL, 32'd300_000_000, "100 MHz: yellow = 3 s");
        check_eq(p100.T_AR,  32'd100_000_000, "100 MHz: all-red = 1 s");
        check_eq(p100.A_MIN, 32'd5_000_000,   "100 MHz: ACK time-out min = 50 ms");
        check_eq(p100.A_MAX, 32'd200_000_000, "100 MHz: ACK time-out max = 2 s");
        // scaled units
        check_eq(u200.CPS,  32'd200,  "unit u200: 1 s = 200 cycles");
        check_eq(u1000.CPS, 32'd1000, "unit u1000: 1 s = 1000 cycles");
        check_eq(u200.dut.G_MIN, 32'd2000, "unit u200: DUT green min");
        check_eq(u200.dut.A_MIN, 32'd10,   "unit u200: DUT ack min");
        check_eq(u1000.dut.G_MAX, 32'd30000, "unit u1000: DUT green max");
        check_eq(u1000.dut.A_MIN, 32'd50,    "unit u1000: DUT ack min");
        #20;
        go = 1'b1;
        wait (done_a && done_b);
        #100;
        checks = checks + ck_a + ck_b;
        errors = errors + er_a + er_b;
        $display("u200 : checks=%0d errors=%0d greens=%0d cut=%0d faults=%0d max demand wait=%0d cycles", ck_a, er_a, gr_a, gc_a, fl_a, mw_a);
        $display("u1000: checks=%0d errors=%0d greens=%0d cut=%0d faults=%0d max demand wait=%0d cycles", ck_b, er_b, gr_b, gc_b, fl_b, mw_b);
        // the scenario must really have exercised cuts, faults and many greens
        checks = checks + 4;
        if (gr_a < 100) begin errors = errors + 1; $display("FAIL: u200 saw only %0d green runs", gr_a); end
        if (gc_a < 5)   begin errors = errors + 1; $display("FAIL: u200 saw only %0d demand cuts", gc_a); end
        if (fl_a < 10)  begin errors = errors + 1; $display("FAIL: u200 saw only %0d faults", fl_a); end
        if (gr_b < 20)  begin errors = errors + 1; $display("FAIL: u1000 saw only %0d green runs", gr_b); end
        $display("TB_P10_TRAFFIC: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        if (errors != 0) $fatal(1, "tb_eits_p10_traffic failed");
        $finish;
    end

    initial begin
        #2_000_000_000;
        $display("TB_P10_TRAFFIC: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $fatal(1, "timeout");
    end
endmodule
