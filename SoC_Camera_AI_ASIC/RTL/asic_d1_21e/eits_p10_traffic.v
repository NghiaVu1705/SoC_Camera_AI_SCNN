// eits_p10_traffic - P8-08 / P8-08b two-phase traffic-light safety core (CR-P0-15, Spec Q1).
//
// The only light controller of the P10 image.  It has to keep working when the firmware hangs, so it enforces
// the Q1 timing by itself from whatever reaches its cycle inputs:
//   green      10..30 s   (green_cycles is clamped; the green also ends at 10 s at the earliest when the other
//                          phase has a pending demand)
//   yellow     exactly 3 s  (yellow_cycles is ignored: the value is a constant of CLK_MHZ/TIME_DIV)
//   all-red    exactly 1 s  (allred_cycles is ignored likewise)
//   ACK wait   50..2000 ms  (ack_timeout_cycles is clamped), no ACK in time -> stale + fault + all-red
//   fairness   a demanded phase is served within 40 s: the phases alternate (NS, EW, NS ...), a green never lasts
//              more than 30 s, so the wait of a persistent demand is <= 24 s with prompt ACKs and the red interval of
//              any phase is <= 41 s only if every one of its three REQ waits takes the full 2 s ACK time-out
//   never two phases not red: both lamp outputs are decoded from one state register and every state has at most
//              one non-red lamp (illegal state codes decode to all-red and fall back to IDLE)
//
// FSM (state codes are part of the ICD, Spec CR-P0-15): 0 IDLE, 1 GREEN_NS, 2 YELLOW_NS, 3 ALL_RED_NS, 4 GREEN_EW,
// 5 YELLOW_EW, 6 ALL_RED_EW, 7 REQ (waiting for ACK, lamps all red), 8 FAULT (lamps all red).
//   IDLE -> REQ(first green) -> GREEN_x -> REQ -> YELLOW_x -> ALL_RED_x -> REQ -> GREEN_y -> ...
// Lamp encoding (one-hot): [0] green, [1] yellow, [2] red.
//
// Durations are EXACT cycle counts: a state with a duration of N cycles occupies N clock cycles (timer = 1 in the
// first cycle, the state is left in the cycle in which timer == N).  CYC_PER_S = CLK_MHZ * 1e6 / TIME_DIV.  The
// REQ state is a handshake, not a timed phase: it lasts the ACK latency (2 cycles with the closed loop of
// eits_p10_regs_traf) and is spent with all lamps red, so the all-red clearance seen on the lamps is
// ALL_RED + REQ cycles (never less than 1 s).
//
// Start-up / restart interlock: IDLE (reset, enable low, fault_clear, illegal state) keeps all lamps red and counts
// the all-red time; the first green is requested only when all lamps have been red for 1 s (after reset the count
// starts at the first cycle of IDLE).  While enable is low the count keeps running in IDLE.
//
// Parameters
//   CLK_MHZ   clock of `clk` in MHz (the island passes ENGINE_MHZ)
//   TIME_DIV  simulation time scale (default 1 = real time): 1 s = CLK_MHZ*1e6/TIME_DIV cycles, so a testbench can
//             compress 1 s to a few hundred cycles.  Production uses TIME_DIV = 1.
// Ports are unchanged from the P8-08 as-built core (FP3).  yellow_cycles / allred_cycles are kept for port
// compatibility: their value is clamped to exactly 3 s / 1 s, i.e. ignored.  green_cycles and ack_timeout_cycles are
// clamped into 10..30 s and 50..2000 ms; the clamped values are registered, so a change of an input takes effect
// one cycle later and never inside the REQ/ACK decision of the same cycle.
// Reset is synchronous (rst_n low).  One clock domain.
module eits_p10_traffic #(
    parameter integer CLK_MHZ  = 50,
    parameter integer TIME_DIV = 1
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        enable,
    input  wire        demand_valid,
    input  wire        demand_phase,      // 0 = NS, 1 = EW
    output reg         req_valid,
    output reg  [1:0]  req_phase,
    input  wire        ack,
    input  wire [31:0] green_cycles,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [31:0] yellow_cycles,     // clamped to exactly 3 s: not used
    input  wire [31:0] allred_cycles,     // clamped to exactly 1 s: not used
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire [31:0] ack_timeout_cycles,
    input  wire        fault_clear,
    output reg  [2:0]  lamp_ns,
    output reg  [2:0]  lamp_ew,
    output reg         fault,
    output reg         stale,
    output wire [3:0]  state
);
    localparam [3:0] T_IDLE = 4'd0, T_GREEN_NS = 4'd1, T_YELLOW_NS = 4'd2,
                     T_ALLRED_NS = 4'd3, T_GREEN_EW = 4'd4, T_YELLOW_EW = 4'd5,
                     T_ALLRED_EW = 4'd6, T_REQ = 4'd7, T_FAULT = 4'd8;

    // ---------------------------------------------------------------- Q1 constants in cycles (64-bit arithmetic)
    localparam [63:0] CLK_W   = {32'd0, CLK_MHZ[31:0]};
    localparam [63:0] DIV_W   = {32'd0, TIME_DIV[31:0]};
    localparam [63:0] CPS_W   = (64'd1000000 * CLK_W) / DIV_W;            // cycles per second
    localparam [63:0] GMIN_W  = 64'd10 * CPS_W;
    localparam [63:0] GMAX_W  = 64'd30 * CPS_W;
    localparam [63:0] YEL_W   = 64'd3  * CPS_W;
    localparam [63:0] AMIN_W  = (CPS_W * 64'd50) / 64'd1000;
    localparam [63:0] AMAX_W  = 64'd2  * CPS_W;
    localparam [31:0] G_MIN   = GMIN_W[31:0];                             // 10 s
    localparam [31:0] G_MAX   = GMAX_W[31:0];                             // 30 s
    localparam [31:0] T_YEL   = YEL_W[31:0];                              // 3 s
    localparam [31:0] T_AR    = CPS_W[31:0];                              // 1 s
    localparam [31:0] A_MIN   = (AMIN_W == 64'd0) ? 32'd1 : AMIN_W[31:0]; // 50 ms
    localparam [31:0] A_MAX   = AMAX_W[31:0];                             // 2 s

    reg [3:0]  st;
    reg [3:0]  req_target;
    reg [31:0] timer;                         // cycles spent in the current state, including the current one
    reg [31:0] green_eff, ackto_eff;          // clamped configuration (registered)

    assign state = st;

    wire [2:0] RED = 3'b100;
    wire [2:0] YEL = 3'b010;
    wire [2:0] GRN = 3'b001;

    // ---------------------------------------------------------------- lamps: pure function of the state register
    always @(*) begin
        lamp_ns = RED;
        lamp_ew = RED;
        case (st)
            T_GREEN_NS:  lamp_ns = GRN;
            T_YELLOW_NS: lamp_ns = YEL;
            T_GREEN_EW:  lamp_ew = GRN;
            T_YELLOW_EW: lamp_ew = YEL;
            default: begin
                lamp_ns = RED;
                lamp_ew = RED;
            end
        endcase
    end

    // ---------------------------------------------------------------- configuration clamps (defence in depth)
    always @(posedge clk) begin
        green_eff <= (green_cycles < G_MIN) ? G_MIN : (green_cycles > G_MAX) ? G_MAX : green_cycles;
        ackto_eff <= (ack_timeout_cycles < A_MIN) ? A_MIN :
                     (ack_timeout_cycles > A_MAX) ? A_MAX : ack_timeout_cycles;
    end

    // ---------------------------------------------------------------- demand and timing conditions
    wire dem_ew     = demand_valid &  demand_phase;     // EW wants the green
    wire dem_ns     = demand_valid & ~demand_phase;     // NS wants the green
    wire green_done = (timer >= green_eff);             // configured green time elapsed (<= 30 s)
    wire green_min  = (timer >= G_MIN);                 // 10 s minimum elapsed
    wire yel_done   = (timer >= T_YEL);
    wire ar_done    = (timer >= T_AR);
    wire ack_late   = (timer >= ackto_eff);
    wire [31:0] timer_inc = timer + 32'd1;

    always @(posedge clk) begin
        if (!rst_n) begin
            st         <= T_IDLE;
            req_valid  <= 1'b0;
            req_phase  <= 2'd0;
            req_target <= T_IDLE;
            timer      <= 32'd1;
            fault      <= 1'b0;
            stale      <= 1'b0;
        end else begin
            req_valid <= 1'b0;
            if (!enable) begin
                // disabled: all red, fault and stale cleared; the all-red time keeps counting in IDLE
                st    <= T_IDLE;
                fault <= 1'b0;
                stale <= 1'b0;
                if (st != T_IDLE)       timer <= 32'd1;
                else if (!ar_done)      timer <= timer_inc;
            end else if (fault && !fault_clear) begin
                st <= T_FAULT;
            end else begin
                case (st)
                    T_IDLE: begin
                        if (!ar_done) begin
                            timer <= timer_inc;
                        end else begin
                            // all lamps have been red for 1 s: request the first green (the demanded phase, else NS)
                            req_valid  <= 1'b1;
                            req_phase  <= {1'b0, demand_valid & demand_phase};
                            req_target <= (demand_valid & demand_phase) ? T_GREEN_EW : T_GREEN_NS;
                            st         <= T_REQ;
                            timer      <= 32'd1;
                        end
                    end

                    T_GREEN_NS: begin
                        timer <= timer_inc;
                        if (green_done || (dem_ew && green_min)) begin
                            req_valid  <= 1'b1;
                            req_phase  <= 2'd0;
                            req_target <= T_YELLOW_NS;
                            st         <= T_REQ;
                            timer      <= 32'd1;
                        end
                    end

                    T_YELLOW_NS: begin
                        timer <= timer_inc;
                        if (yel_done) begin
                            st    <= T_ALLRED_NS;
                            timer <= 32'd1;
                        end
                    end

                    T_ALLRED_NS: begin
                        timer <= timer_inc;
                        if (ar_done) begin
                            req_valid  <= 1'b1;
                            req_phase  <= 2'd1;
                            req_target <= T_GREEN_EW;
                            st         <= T_REQ;
                            timer      <= 32'd1;
                        end
                    end

                    T_GREEN_EW: begin
                        timer <= timer_inc;
                        if (green_done || (dem_ns && green_min)) begin
                            req_valid  <= 1'b1;
                            req_phase  <= 2'd1;
                            req_target <= T_YELLOW_EW;
                            st         <= T_REQ;
                            timer      <= 32'd1;
                        end
                    end

                    T_YELLOW_EW: begin
                        timer <= timer_inc;
                        if (yel_done) begin
                            st    <= T_ALLRED_EW;
                            timer <= 32'd1;
                        end
                    end

                    T_ALLRED_EW: begin
                        timer <= timer_inc;
                        if (ar_done) begin
                            req_valid  <= 1'b1;
                            req_phase  <= 2'd0;
                            req_target <= T_GREEN_NS;
                            st         <= T_REQ;
                            timer      <= 32'd1;
                        end
                    end

                    T_REQ: begin
                        timer     <= timer_inc;
                        req_valid <= 1'b1;
                        if (ack) begin
                            st        <= req_target;
                            timer     <= 32'd1;
                            req_valid <= 1'b0;
                        end else if (ack_late) begin
                            stale     <= 1'b1;
                            fault     <= 1'b1;
                            req_valid <= 1'b0;
                            st        <= T_FAULT;
                        end
                    end

                    T_FAULT: begin
                        if (fault_clear) begin
                            fault <= 1'b0;
                            stale <= 1'b0;
                            st    <= T_IDLE;
                            timer <= 32'd1;
                        end
                    end

                    default: begin
                        st    <= T_IDLE;
                        timer <= 32'd1;
                    end
                endcase
            end
        end
    end
endmodule
