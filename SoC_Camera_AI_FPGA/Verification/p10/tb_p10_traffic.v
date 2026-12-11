// Independent CR-P0-15 traffic-light TB. The production controller's clock
// parameter stays at 50 MHz and TIME_DIV compresses seconds for simulation.
`timescale 1ns/1ps
module tb_p10_traffic;
    localparam integer CYCLES_PER_SECOND = 100;
    localparam integer GREEN_MIN = 10 * CYCLES_PER_SECOND;
    localparam integer GREEN_MAX = 30 * CYCLES_PER_SECOND;
    localparam integer YELLOW = 3 * CYCLES_PER_SECOND;
    localparam integer ALL_RED = CYCLES_PER_SECOND;
    localparam integer ACK_MAX = 2 * CYCLES_PER_SECOND;
    localparam integer FAIRNESS_MAX = 40 * CYCLES_PER_SECOND;
    localparam integer CLOSED_LOOP_ACK = 2;

    localparam T_IDLE = 4'd0, T_GREEN_NS = 4'd1, T_YELLOW_NS = 4'd2,
               T_ALLRED_NS = 4'd3, T_GREEN_EW = 4'd4, T_YELLOW_EW = 4'd5,
               T_ALLRED_EW = 4'd6, T_REQ = 4'd7, T_FAULT = 4'd8;
    localparam RED = 3'b100, YEL = 3'b010, GRN = 3'b001;

    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    reg enable = 0, demand_valid = 0, demand_phase = 0, ack = 0;
    reg fault_clear = 0, block_ack = 0;
    reg [31:0] green_cycles = 32'hffffffff;
    reg [31:0] ack_timeout_cycles = 8;
    wire req_valid;
    wire [1:0] req_phase;
    wire [2:0] lamp_ns, lamp_ew;
    wire fault, stale;
    wire [3:0] state;

    eits_p10_traffic #(.CLK_MHZ(50), .TIME_DIV(500000)) u_dut (
        .clk(clk), .rst_n(rst_n), .enable(enable), .demand_valid(demand_valid),
        .demand_phase(demand_phase), .req_valid(req_valid), .req_phase(req_phase),
        .ack(ack), .green_cycles(green_cycles), .yellow_cycles(32'd2),
        .allred_cycles(32'd1), .ack_timeout_cycles(ack_timeout_cycles),
        .fault_clear(fault_clear), .lamp_ns(lamp_ns), .lamp_ew(lamp_ew),
        .fault(fault), .stale(stale), .state(state));

    // Same registered ACK loop as eits_p10_regs_traf.
    always @(posedge clk) ack <= rst_n && req_valid && !block_ack;

    integer checks = 0, errors = 0, cycle = 0;
    task check(input cond, input [1023:0] msg);
        begin
            checks = checks + 1;
            if (cond !== 1'b1) begin
                errors = errors + 1;
                $display("TB_P10_TRAFFIC: MISMATCH cycle=%0d state=%0d lamps=%b/%b req=%b/%0d %0s",
                         cycle, state, lamp_ns, lamp_ew, req_valid, req_phase, msg);
            end
        end
    endtask

    task tick;
        begin
            @(negedge clk);
            cycle = cycle + 1;
            check((lamp_ns == RED || lamp_ns == YEL || lamp_ns == GRN) &&
                  (lamp_ew == RED || lamp_ew == YEL || lamp_ew == GRN), "one-hot lamps");
            check(lamp_ns == RED || lamp_ew == RED, "no conflicting non-red lamps");
            check(req_valid === (state == T_REQ), "request is held only in REQ");
        end
    endtask

    task expect_state(input [3:0] expected, input [2:0] ns_lamp, ew_lamp);
        begin
            check(state === expected, "phase sequence / exact duration");
            check(lamp_ns === ns_lamp && lamp_ew === ew_lamp, "lamp encoding for expected state");
            check(fault === (expected == T_FAULT) && stale === (expected == T_FAULT),
                  "fault and stale asserted only in FAULT");
        end
    endtask

    task hold_phase(input [3:0] expected, input [2:0] ns_lamp, ew_lamp, input integer duration);
        integer i;
        begin
            for (i = 0; i < duration; i = i + 1) begin
                expect_state(expected, ns_lamp, ew_lamp);
                tick;
            end
        end
    endtask

    task hold_request(input [1:0] phase, input integer duration);
        integer i;
        begin
            for (i = 0; i < duration; i = i + 1) begin
                expect_state(T_REQ, RED, RED);
                check(req_phase === phase, "request phase");
                tick;
            end
        end
    endtask

    integer demand_cycle, demand_wait;
    initial begin
        repeat (4) @(negedge clk);
        rst_n = 1;
        enable = 1;

        // Startup clearance, default NS, no demand. Raw green, yellow and
        // all-red inputs are intentionally outside their legal durations.
        hold_phase(T_IDLE, RED, RED, ALL_RED);
        hold_request(2'd0, CLOSED_LOOP_ACK);
        hold_phase(T_GREEN_NS, GRN, RED, GREEN_MAX);
        hold_request(2'd0, CLOSED_LOOP_ACK);
        hold_phase(T_YELLOW_NS, YEL, RED, YELLOW);
        hold_phase(T_ALLRED_NS, RED, RED, ALL_RED);
        hold_request(2'd1, CLOSED_LOOP_ACK);

        // A persistent opposing demand cannot interrupt minimum green.
        demand_cycle = cycle;
        demand_valid = 1;
        demand_phase = 0;
        hold_phase(T_GREEN_EW, RED, GRN, GREEN_MIN);
        hold_request(2'd1, CLOSED_LOOP_ACK);
        hold_phase(T_YELLOW_EW, RED, YEL, YELLOW);
        hold_phase(T_ALLRED_EW, RED, RED, ALL_RED);
        hold_request(2'd0, CLOSED_LOOP_ACK);
        expect_state(T_GREEN_NS, GRN, RED);
        demand_wait = cycle - demand_cycle;
        check(demand_wait <= FAIRNESS_MAX, "persistent demand served within 40 s");

        // Remove demand and check lower green clamp. Disable ACK before the
        // following request to test timeout and the upper ACK-time clamp.
        demand_valid = 0;
        green_cycles = 0;
        ack_timeout_cycles = 32'hffffffff;
        block_ack = 1;
        hold_phase(T_GREEN_NS, GRN, RED, GREEN_MIN);
        hold_request(2'd0, ACK_MAX);
        hold_phase(T_FAULT, RED, RED, 3);

        fault_clear = 1;
        block_ack = 0;
        tick;
        fault_clear = 0;
        hold_phase(T_IDLE, RED, RED, ALL_RED);
        hold_request(2'd0, CLOSED_LOOP_ACK);
        expect_state(T_GREEN_NS, GRN, RED);

        enable = 0;
        tick;
        hold_phase(T_IDLE, RED, RED, 3);

        $display("TB_P10_TRAFFIC: INFO scale=%0d cycles/s demand_wait=%0d cycles",
                 CYCLES_PER_SECOND, demand_wait);
        if (errors == 0) $display("TB_P10_TRAFFIC: PASS checks=%0d errors=0", checks);
        else $display("TB_P10_TRAFFIC: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #2000000; $display("TB_P10_TRAFFIC: FAIL watchdog"); $fatal(1); end
endmodule
