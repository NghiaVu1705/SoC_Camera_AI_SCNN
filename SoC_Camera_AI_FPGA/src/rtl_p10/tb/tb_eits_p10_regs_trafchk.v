// eits_p10_traffic_chk - cycle-accurate scoreboard of the CR-P0-15 / Q1 rules for eits_p10_traffic (TB-only module, used by
// tb_eits_p10_traffic.v and tb_eits_p10_regs_traf.v; compile this file with them).
//
// It watches the ports of the core in every clock cycle and checks, from the requirement text and the documented REQ
// handshake (NOT from the RTL):
//   * lamps one-hot, never two phases not red, lamps equal to the table of the state, req_valid high exactly in REQ,
//     fault == stale == (state == FAULT), state code <= 8
//   * legal state sequence IDLE -> REQ -> GREEN_x -> REQ -> YELLOW_x -> ALL_RED_x -> REQ -> GREEN_y, FAULT only from REQ,
//     FAULT -> IDLE only with fault_clear, any state -> IDLE when enable was low
//   * green: 10..30 s; exactly the clamped configuration, or earlier on demand of the other phase but never before 10 s
//   * yellow exactly 3 s, all-red (state) exactly 1 s, whatever the configuration inputs say
//   * REQ: ends with the ACK (length exp_req_len_i when given) or with the time-out after exactly clamp(50..2000 ms) cycles
//     (FAULT); req_phase = the head that changes
//   * IDLE before the first green lasts at least 1 s (restart interlock); first phase = demanded phase, else NS
//   * fairness: while the controller runs, a persistent demand of a phase is served (its lamp turns green) within 40 s
// Time scale: 1 s = CLK_MHZ * 1e6 / TIME_DIV cycles (same parameters as the DUT).  Counters are outputs so the testbench can
// sum them; max_wait_* report the longest observed fairness waits in cycles.
`timescale 1ns/1ps
module eits_p10_traffic_chk #(
    parameter integer CLK_MHZ  = 50,
    parameter integer TIME_DIV = 250000,
    parameter [8*16-1:0] TAG   = "traf"
) (
    input  wire        clk,
    input  wire        arm,                   // 1 = run the checks (reset released)
    // stimulus as the DUT sees it
    input  wire        enable_i,
    input  wire        demand_valid_i,
    input  wire        demand_phase_i,
    input  wire        fault_clear_i,
    input  wire [31:0] green_cfg_i,           // green_cycles input of the core (unclamped)
    input  wire [31:0] ackto_cfg_i,           // ack_timeout_cycles input of the core (unclamped)
    input  wire [31:0] exp_req_len_i,         // expected length of REQ when it ends with an ACK (0 = bounds only)
    input  wire        skip_green_exact_i,    // 1 = green length only range checked
    // observed outputs of the core
    input  wire        req_valid,
    input  wire [1:0]  req_phase,
    input  wire [2:0]  lamp_ns,
    input  wire [2:0]  lamp_ew,
    input  wire        fault,
    input  wire        stale,
    input  wire [3:0]  state,
    // results
    output reg  [31:0] checks,
    output reg  [31:0] errors,
    output reg  [31:0] n_green,
    output reg  [31:0] n_green_cut,           // green runs shorter than the configured time (demand cut)
    output reg  [31:0] n_yellow,
    output reg  [31:0] n_allred,
    output reg  [31:0] n_req,
    output reg  [31:0] n_fault,
    output reg  [31:0] max_wait_ns,
    output reg  [31:0] max_wait_ew,
    output reg  [31:0] last_idle_len,          // length of the last IDLE run that was left towards REQ
    output reg  [31:0] last_green_len,         // length of the last completed green run
    output reg  [31:0] last_req_len            // length of the last completed REQ run
);
    localparam integer CPS   = (CLK_MHZ * 1000000) / TIME_DIV;
    localparam integer G_MIN = 10 * CPS;
    localparam integer G_MAX = 30 * CPS;
    localparam integer T_Y   = 3 * CPS;
    localparam integer T_AR  = CPS;
    localparam integer A_MIN = (CPS * 50) / 1000;
    localparam integer A_MAX = 2 * CPS;
    localparam integer FAIR  = 40 * CPS;

    localparam [3:0] S_IDLE = 4'd0, S_GNS = 4'd1, S_YNS = 4'd2, S_RNS = 4'd3, S_GEW = 4'd4, S_YEW = 4'd5,
                     S_REW = 4'd6, S_REQ = 4'd7, S_FLT = 4'd8;
    localparam [2:0] RED = 3'b100, YEL = 3'b010, GRN = 3'b001;

    initial begin
        checks = 0; errors = 0; n_green = 0; n_green_cut = 0; n_yellow = 0; n_allred = 0; n_req = 0; n_fault = 0;
        max_wait_ns = 0; max_wait_ew = 0; last_idle_len = 0; last_green_len = 0; last_req_len = 0;
    end

    task chk(input cond, input [8*64-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("FAIL[%0s]: %0s state=%0d lamps=%b/%b t=%0t", TAG, msg, state, lamp_ns, lamp_ew, $time);
            end
        end
    endtask

    function integer clampi(input [31:0] v, input integer lo, input integer hi);
        begin
            if (v < lo) clampi = lo;
            else if (v > hi) clampi = hi;
            else clampi = v;
        end
    endfunction

    // lamp table of a state (ns, ew)
    function [5:0] lamps_of(input [3:0] s);
        begin
            case (s)
                S_GNS:   lamps_of = {GRN, RED};
                S_YNS:   lamps_of = {YEL, RED};
                S_GEW:   lamps_of = {RED, GRN};
                S_YEW:   lamps_of = {RED, YEL};
                default: lamps_of = {RED, RED};
            endcase
        end
    endfunction

    // ---------------------------------------------------------------- run tracking
    integer cyc = 0;
    reg        first = 1'b1;
    reg  [3:0] st_prev = S_IDLE;
    integer    run_len = 0;
    integer    first_vis = 0;                 // first cycle >= G_MIN of the green run with the other phase demanded
    integer    cfg_green = 0;                 // clamped green configuration at the start of the run
    integer    cfg_ackto = 0;
    reg        en_last = 1'b0, dv_last = 1'b0, dp_last = 1'b0, fc_last = 1'b0;
    reg  [3:0] exp_next = S_IDLE;
    reg  [1:0] exp_phase = 2'd0;
    reg  [3:0] req_from = S_IDLE;
    integer    req_exp_len = 0;
    integer    wait_ns = 0, wait_ew = 0;
    reg        dem_other;

    always @(posedge clk) begin
        if (arm) begin
            cyc = cyc + 1;
            // ---------------- per-cycle invariants
            chk(state <= S_FLT, "state code within 0..8");
            chk((lamp_ns == RED || lamp_ns == YEL || lamp_ns == GRN) &&
                (lamp_ew == RED || lamp_ew == YEL || lamp_ew == GRN), "lamps one-hot");
            chk(lamp_ns == RED || lamp_ew == RED, "never two phases not red");
            chk({lamp_ns, lamp_ew} == lamps_of(state), "lamps equal the table of the state");
            chk(req_valid === (state == S_REQ), "req_valid high exactly in REQ");
            chk(fault === (state == S_FLT) && stale === (state == S_FLT), "fault and stale high exactly in FAULT");

            // ---------------- fairness: persistent demand of a phase while the controller runs
            if (state == S_IDLE || state == S_FLT || !enable_i) begin
                wait_ns = 0; wait_ew = 0;
            end else begin
                if (demand_valid_i && !demand_phase_i && lamp_ns != GRN) wait_ns = wait_ns + 1; else wait_ns = 0;
                if (demand_valid_i &&  demand_phase_i && lamp_ew != GRN) wait_ew = wait_ew + 1; else wait_ew = 0;
                if (wait_ns > max_wait_ns) max_wait_ns = wait_ns;
                if (wait_ew > max_wait_ew) max_wait_ew = wait_ew;
                chk(wait_ns <= FAIR, "fairness: NS demand served within 40 s");
                chk(wait_ew <= FAIR, "fairness: EW demand served within 40 s");
            end

            // ---------------- runs
            if (first) begin
                first = 1'b0;
                st_prev = state;
                run_len = 1;
                first_vis = 0;
                cfg_green = clampi(green_cfg_i, G_MIN, G_MAX);
                cfg_ackto = clampi(ackto_cfg_i, A_MIN, A_MAX);
            end else if (state == st_prev) begin
                run_len = run_len + 1;
            end else begin
                // the previous state ran for run_len cycles and was left towards `state`
                if (!en_last) begin
                    chk(state == S_IDLE, "enable low: next state is IDLE");
                end else begin
                    case (st_prev)
                        S_IDLE: begin
                            chk(state == S_REQ, "IDLE is left towards REQ");
                            chk(run_len >= T_AR, "IDLE (all-red interlock) lasts at least 1 s before the first green");
                            last_idle_len = run_len;
                            exp_phase = (dv_last && dp_last) ? 2'd1 : 2'd0;
                            exp_next  = (dv_last && dp_last) ? S_GEW : S_GNS;
                        end
                        S_GNS, S_GEW: begin
                            chk(state == S_REQ, "green is left towards REQ");
                            n_green = n_green + 1;
                            last_green_len = run_len;
                            chk(run_len >= G_MIN, "green >= 10 s");
                            chk(run_len <= G_MAX, "green <= 30 s");
                            if (!skip_green_exact_i) begin
                                if (first_vis != 0 && first_vis < cfg_green) begin
                                    chk(run_len == first_vis, "green ends at the first demand cycle after the 10 s minimum");
                                    n_green_cut = n_green_cut + 1;
                                end else begin
                                    chk(run_len == cfg_green, "green lasts exactly the clamped configuration");
                                end
                            end
                            exp_phase = (st_prev == S_GNS) ? 2'd0 : 2'd1;
                            exp_next  = (st_prev == S_GNS) ? S_YNS : S_YEW;
                        end
                        S_YNS, S_YEW: begin
                            chk(state == ((st_prev == S_YNS) ? S_RNS : S_REW), "yellow is left towards the same phase all-red");
                            n_yellow = n_yellow + 1;
                            chk(run_len == T_Y, "yellow lasts exactly 3 s");
                        end
                        S_RNS, S_REW: begin
                            chk(state == S_REQ, "all-red is left towards REQ");
                            n_allred = n_allred + 1;
                            chk(run_len == T_AR, "all-red lasts exactly 1 s");
                            exp_phase = (st_prev == S_RNS) ? 2'd1 : 2'd0;
                            exp_next  = (st_prev == S_RNS) ? S_GEW : S_GNS;
                        end
                        S_REQ: begin
                            n_req = n_req + 1;
                            last_req_len = run_len;
                            if (state == S_FLT) begin
                                n_fault = n_fault + 1;
                                chk(run_len == cfg_ackto, "no ACK: REQ lasts exactly the clamped ACK time-out");
                            end else begin
                                chk(state == exp_next, "REQ is left towards the requested state");
                                chk(run_len <= cfg_ackto, "ACK within the ACK time-out");
                                if (req_exp_len != 0) chk(run_len == req_exp_len, "REQ lasts the ACK latency");
                            end
                        end
                        S_FLT: begin
                            chk(state == S_IDLE && fc_last, "FAULT is left only by fault_clear, towards IDLE");
                        end
                        default: chk(1'b0, "illegal state code ran");
                    endcase
                end
                st_prev = state;
                run_len = 1;
                first_vis = 0;
                cfg_green = clampi(green_cfg_i, G_MIN, G_MAX);
                cfg_ackto = clampi(ackto_cfg_i, A_MIN, A_MAX);
                req_exp_len = exp_req_len_i;
            end

            // in-run demand tracking of a green run (this cycle's demand input is what the core sees)
            if (st_prev == S_GNS || st_prev == S_GEW) begin
                dem_other = demand_valid_i && (st_prev == S_GNS ? demand_phase_i : !demand_phase_i);
                if (first_vis == 0 && run_len >= G_MIN && dem_other) first_vis = run_len;
            end
            if (state == S_REQ && run_len == 1) req_exp_len = exp_req_len_i;
            // REQ: req_phase names the head that changes (checked in every REQ cycle, after exp_phase is known)
            if (state == S_REQ) chk(req_phase == exp_phase, "req_phase names the changing head");

            en_last = enable_i; dv_last = demand_valid_i; dp_last = demand_phase_i; fc_last = fault_clear_i;
        end
    end
endmodule
