// Author TB of eits_p10_regs_traf around the REAL eits_p10_traffic core (WP-REGS, contract S5.3 TRAF table, CR-P0-15).
//
// Scaled time (1 s = 200 cycles) for the closed loop: the block converts ms to cycles with the same CLK_MHZ / TIME_DIV as the
// core and closes the req/ack loop (ack = req_valid registered, ACK_LOOP_DIS ties it to 0).  eits_p10_traffic_chk
// (tb_eits_p10_regs_trafchk.v, compile it with this TB) watches the ports between block and core and checks the Q1 rules in
// every cycle.  Covered: reset values (STATUS idle = 0x4400 with both lamps red), the clamps of GREEN_MS / ACK_TIMEOUT_MS with
// wrap-around attempts, YELLOW_MS / ALLRED_MS fixed at 3000 / 1000, read-back of the clamped value, the converted cycle
// outputs (scaled instance and production CLK_MHZ = 50 / 100 with TIME_DIV = 1), CTRL (ENABLE, FAULT_CLEAR pulse reads 0,
// ACK_LOOP_DIS), DEMAND, STATUS fields against the core ports in every state, missing ACK -> FAULT after exactly the
// programmed time, fault_clear, a firmware that stops accessing the block (the controller keeps cycling), the same with a
// firmware that wrote garbage, reset in the middle of operation, writes to STATUS / unmapped offsets.
// Prints  TB_P10_REGS_TRAF: PASS checks=N errors=0  (or FAIL), exit status 0 / 1.
`timescale 1ns/1ps
module tb_eits_p10_regs_traf;
    reg clk = 1'b0;
    always #10 clk = ~clk;
    reg rst_n = 1'b0;

    localparam integer CLK_MHZ  = 50;
    localparam integer TIME_DIV = 250000;                 // 1 s = 200 cycles
    localparam integer CPS   = (CLK_MHZ * 1000000) / TIME_DIV;
    localparam integer G_MIN = 10 * CPS, G_MAX = 30 * CPS, T_Y = 3 * CPS, T_AR = CPS;
    localparam integer A_MIN = (CPS * 50) / 1000, A_MAX = 2 * CPS;

    integer checks = 0, errors = 0;
    task check(input cond, input [8*72-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("FAIL: %0s t=%0t", msg, $time);
            end
        end
    endtask
    task check_eq(input [31:0] got, input [31:0] exp, input [8*72-1:0] msg);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("FAIL: %0s got=%0d (0x%08h) exp=%0d (0x%08h) t=%0t", msg, got, got, exp, exp, $time);
            end
        end
    endtask
    task tick(input integer n);
        begin
            repeat (n) @(posedge clk);
            #1;
        end
    endtask

    // ------------------------------------------------------------ DUT: block + core
    reg         psel = 1'b0, penable = 1'b0, pwrite = 1'b0;
    reg  [5:0]  paddr = 6'd0;
    reg  [31:0] pwdata = 32'd0;
    wire [31:0] prdata;
    wire        pready, pslverr;
    wire        t_enable, t_dvalid, t_dphase, t_fclr, t_ack;
    wire [31:0] t_green, t_yellow, t_allred, t_ackto;
    wire [3:0]  t_state;
    wire        t_fault, t_stale, t_rvalid;
    wire [1:0]  t_rphase;
    wire [2:0]  t_lns, t_lew;

    eits_p10_regs_traf #(.CLK_MHZ(CLK_MHZ), .TIME_DIV(TIME_DIV)) u_regs (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .traf_enable(t_enable), .traf_demand_valid(t_dvalid), .traf_demand_phase(t_dphase),
        .traf_green_cycles(t_green), .traf_yellow_cycles(t_yellow), .traf_allred_cycles(t_allred),
        .traf_ack_timeout_cycles(t_ackto), .traf_fault_clear(t_fclr), .traf_ack(t_ack),
        .traf_state(t_state), .traf_fault(t_fault), .traf_stale(t_stale), .traf_req_valid(t_rvalid),
        .traf_req_phase(t_rphase), .traf_lamp_ns(t_lns), .traf_lamp_ew(t_lew));

    eits_p10_traffic #(.CLK_MHZ(CLK_MHZ), .TIME_DIV(TIME_DIV)) u_core (
        .clk(clk), .rst_n(rst_n), .enable(t_enable), .demand_valid(t_dvalid), .demand_phase(t_dphase),
        .req_valid(t_rvalid), .req_phase(t_rphase), .ack(t_ack),
        .green_cycles(t_green), .yellow_cycles(t_yellow), .allred_cycles(t_allred),
        .ack_timeout_cycles(t_ackto), .fault_clear(t_fclr),
        .lamp_ns(t_lns), .lamp_ew(t_lew), .fault(t_fault), .stale(t_stale), .state(t_state));

    // scoreboard on the block <-> core interface
    wire [31:0] c_checks, c_errors, n_green, n_green_cut, n_yellow, n_allred, n_req, n_fault, mw_ns, mw_ew;
    wire [31:0] last_idle_len, last_green_len, last_req_len;
    reg  [31:0] exp_req = 32'd2;
    eits_p10_traffic_chk #(.CLK_MHZ(CLK_MHZ), .TIME_DIV(TIME_DIV), .TAG("regs")) chk (
        .clk(clk), .arm(rst_n),
        .enable_i(t_enable), .demand_valid_i(t_dvalid), .demand_phase_i(t_dphase), .fault_clear_i(t_fclr),
        .green_cfg_i(t_green), .ackto_cfg_i(t_ackto), .exp_req_len_i(exp_req), .skip_green_exact_i(1'b0),
        .req_valid(t_rvalid), .req_phase(t_rphase), .lamp_ns(t_lns), .lamp_ew(t_lew),
        .fault(t_fault), .stale(t_stale), .state(t_state),
        .checks(c_checks), .errors(c_errors), .n_green(n_green), .n_green_cut(n_green_cut), .n_yellow(n_yellow),
        .n_allred(n_allred), .n_req(n_req), .n_fault(n_fault), .max_wait_ns(mw_ns), .max_wait_ew(mw_ew),
        .last_idle_len(last_idle_len), .last_green_len(last_green_len), .last_req_len(last_req_len));

    // ------------------------------------------------------------ production-scale instances (conversion constants)
    reg         p_psel = 1'b0, p_penable = 1'b0, p_pwrite = 1'b0;
    reg  [5:0]  p_paddr = 6'd0;
    reg  [31:0] p_pwdata = 32'd0;
    wire [31:0] p_prdata, p_green, p_yellow, p_allred, p_ackto;
    eits_p10_regs_traf u_prod (    // defaults: CLK_MHZ = 50, TIME_DIV = 1
        .clk(clk), .rst_n(rst_n),
        .psel(p_psel), .penable(p_penable), .pwrite(p_pwrite), .paddr(p_paddr), .pwdata(p_pwdata),
        .prdata(p_prdata), .pready(), .pslverr(),
        .traf_enable(), .traf_demand_valid(), .traf_demand_phase(),
        .traf_green_cycles(p_green), .traf_yellow_cycles(p_yellow), .traf_allred_cycles(p_allred),
        .traf_ack_timeout_cycles(p_ackto), .traf_fault_clear(), .traf_ack(),
        .traf_state(4'd0), .traf_fault(1'b0), .traf_stale(1'b0), .traf_req_valid(1'b0),
        .traf_req_phase(2'd0), .traf_lamp_ns(3'b100), .traf_lamp_ew(3'b100));
    reg         q_psel = 1'b0, q_penable = 1'b0, q_pwrite = 1'b0;
    reg  [5:0]  q_paddr = 6'd0;
    reg  [31:0] q_pwdata = 32'd0;
    wire [31:0] q_green, q_yellow, q_allred, q_ackto;
    eits_p10_regs_traf #(.CLK_MHZ(100), .TIME_DIV(1)) u_prod100 (
        .clk(clk), .rst_n(rst_n),
        .psel(q_psel), .penable(q_penable), .pwrite(q_pwrite), .paddr(q_paddr), .pwdata(q_pwdata),
        .prdata(), .pready(), .pslverr(),
        .traf_enable(), .traf_demand_valid(), .traf_demand_phase(),
        .traf_green_cycles(q_green), .traf_yellow_cycles(q_yellow), .traf_allred_cycles(q_allred),
        .traf_ack_timeout_cycles(q_ackto), .traf_fault_clear(), .traf_ack(),
        .traf_state(4'd0), .traf_fault(1'b0), .traf_stale(1'b0), .traf_req_valid(1'b0),
        .traf_req_phase(2'd0), .traf_lamp_ns(3'b100), .traf_lamp_ew(3'b100));

    // ------------------------------------------------------------ APB master
    reg [31:0] rd;
    task apb_wr(input [5:0] a, input [31:0] d);
        begin
            @(posedge clk); #1; psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = a; pwdata = d;
            @(posedge clk); #1; penable = 1'b1;
            @(posedge clk); #1; psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
        end
    endtask
    task apb_rd(input [5:0] a);
        begin
            @(posedge clk); #1; psel = 1'b1; penable = 1'b0; pwrite = 1'b0; paddr = a;
            @(posedge clk); #1; penable = 1'b1;
            @(negedge clk); rd = prdata;
            @(posedge clk); #1; psel = 1'b0; penable = 1'b0;
        end
    endtask
    task p_wr(input [5:0] a, input [31:0] d);
        begin
            @(posedge clk); #1; p_psel = 1'b1; p_penable = 1'b0; p_pwrite = 1'b1; p_paddr = a; p_pwdata = d;
            @(posedge clk); #1; p_penable = 1'b1;
            @(posedge clk); #1; p_psel = 1'b0; p_penable = 1'b0; p_pwrite = 1'b0;
        end
    endtask
    task q_wr(input [5:0] a, input [31:0] d);
        begin
            @(posedge clk); #1; q_psel = 1'b1; q_penable = 1'b0; q_pwrite = 1'b1; q_paddr = a; q_pwdata = d;
            @(posedge clk); #1; q_penable = 1'b1;
            @(posedge clk); #1; q_psel = 1'b0; q_penable = 1'b0; q_pwrite = 1'b0;
        end
    endtask

    // register offsets (local)
    localparam [5:0] R_CTRL = 6'h00, R_DEMAND = 6'h04, R_GREEN = 6'h08, R_YELLOW = 6'h0C, R_ALLRED = 6'h10,
                     R_STATUS = 6'h14, R_ACKTO = 6'h18;

    integer guard;
    localparam integer LIMIT = 200 * CPS;
    task wait_state(input [3:0] s);
        begin
            guard = 0;
            while (t_state !== s && guard < LIMIT) begin @(posedge clk); #1; guard = guard + 1; end
            check(guard < LIMIT, "timeout waiting for a state");
        end
    endtask
    task wait_not_state(input [3:0] s);
        begin
            guard = 0;
            while (t_state === s && guard < LIMIT) begin @(posedge clk); #1; guard = guard + 1; end
            check(guard < LIMIT, "timeout leaving a state");
        end
    endtask
    task wait_yellow;
        begin
            guard = 0;
            while (t_state !== 4'd2 && t_state !== 4'd5 && guard < LIMIT) begin @(posedge clk); #1; guard = guard + 1; end
            check(guard < LIMIT, "timeout waiting for a yellow state");
        end
    endtask
    task wait_greens(input integer n);
        integer target;
        begin
            target = n_green + n;
            guard = 0;
            while (n_green < target && guard < LIMIT * 4) begin @(posedge clk); #1; guard = guard + 1; end
            check(guard < LIMIT * 4, "timeout waiting for green runs");
        end
    endtask

    // STATUS image built from the core ports (contract bit positions)
    function [31:0] status_img(input [3:0] st, input f, input sta, input rv, input [2:0] lns, input [2:0] lew,
                               input [1:0] rph);
        begin
            status_img = 32'd0;
            status_img[3:0] = st;
            status_img[4]   = f;
            status_img[5]   = sta;
            status_img[6]   = rv;
            status_img[10:8]  = lns;
            status_img[14:12] = lew;
            status_img[17:16] = rph;
        end
    endfunction

    integer i, n0, c0;
    reg [31:0] v;

    initial begin
        repeat (4) @(posedge clk); #1;
        rst_n = 1'b1;
        tick(4);

        // ====================================================== A. reset values
        apb_rd(R_CTRL);   check_eq(rd, 32'h0, "CTRL reset");
        apb_rd(R_DEMAND); check_eq(rd, 32'h0, "DEMAND reset");
        apb_rd(R_GREEN);  check_eq(rd, 32'd10000, "GREEN_MS reset 10000");
        apb_rd(R_YELLOW); check_eq(rd, 32'd3000, "YELLOW_MS reset 3000");
        apb_rd(R_ALLRED); check_eq(rd, 32'd1000, "ALLRED_MS reset 1000");
        apb_rd(R_STATUS); check_eq(rd, 32'h0000_4400, "STATUS reset: IDLE, both lamps red");
        apb_rd(R_ACKTO);  check_eq(rd, 32'd200, "ACK_TIMEOUT_MS reset 200");
        for (i = 28; i < 64; i = i + 4) begin
            apb_rd(i[5:0]); check_eq(rd, 32'd0, "unmapped offset reads 0");
        end
        check(pready === 1'b1 && pslverr === 1'b0, "pready 1 pslverr 0");
        check(t_enable === 1'b0 && t_dvalid === 1'b0 && t_dphase === 1'b0 && t_ack === 1'b0, "outputs idle after reset");
        check_eq(t_green,  10 * CPS,                "green cycles from the reset value (10 s)");
        check_eq(t_yellow, 3 * CPS,                 "yellow cycles constant (3 s)");
        check_eq(t_allred, 1 * CPS,                 "all-red cycles constant (1 s)");
        check_eq(t_ackto,  (200 * CPS) / 1000,      "ack time-out cycles from the reset value (200 ms)");

        // ====================================================== B. clamps and read-back
        for (i = 0; i < 13; i = i + 1) begin
            case (i)
                0:  v = 32'd0;            1:  v = 32'd1;            2:  v = 32'd9999;       3:  v = 32'd10000;
                4:  v = 32'd10001;        5:  v = 32'd12345;        6:  v = 32'd29999;      7:  v = 32'd30000;
                8:  v = 32'd30001;        9:  v = 32'hFFFF_FFFF;    10: v = 32'h0001_3A98;  // 80536: low 15 bits = 15000
                11: v = 32'h8000_3A98;    default: v = 32'h0000_7FFF;
            endcase
            apb_wr(R_GREEN, v); apb_rd(R_GREEN);
            case (i)
                0:  check_eq(rd, 32'd10000, "GREEN_MS 0 -> 10000");
                1:  check_eq(rd, 32'd10000, "GREEN_MS 1 -> 10000");
                2:  check_eq(rd, 32'd10000, "GREEN_MS 9999 -> 10000");
                3:  check_eq(rd, 32'd10000, "GREEN_MS 10000 kept");
                4:  check_eq(rd, 32'd10001, "GREEN_MS 10001 kept");
                5:  check_eq(rd, 32'd12345, "GREEN_MS 12345 kept");
                6:  check_eq(rd, 32'd29999, "GREEN_MS 29999 kept");
                7:  check_eq(rd, 32'd30000, "GREEN_MS 30000 kept");
                8:  check_eq(rd, 32'd30000, "GREEN_MS 30001 -> 30000");
                9:  check_eq(rd, 32'd30000, "GREEN_MS 0xFFFFFFFF -> 30000");
                10: check_eq(rd, 32'd30000, "GREEN_MS 80536 (low 15 bits 15000) -> 30000");
                11: check_eq(rd, 32'd30000, "GREEN_MS 0x80003A98 -> 30000");
                default: check_eq(rd, 32'd30000, "GREEN_MS 32767 -> 30000");
            endcase
            tick(3);
            check_eq(t_green, (rd * CPS) / 1000, "green cycles follow the clamped GREEN_MS");
        end
        apb_wr(R_GREEN, 32'd15000); tick(3);
        check_eq(t_green, 15 * CPS, "GREEN_MS 15000 -> 15 s in cycles");
        for (i = 0; i < 12; i = i + 1) begin
            case (i)
                0:  v = 32'd0;           1:  v = 32'd1;          2:  v = 32'd49;        3:  v = 32'd50;
                4:  v = 32'd51;          5:  v = 32'd200;        6:  v = 32'd1999;      7:  v = 32'd2000;
                8:  v = 32'd2001;        9:  v = 32'hFFFF_FFFF;  10: v = 32'h0001_0064; default: v = 32'h8000_0064;
            endcase
            apb_wr(R_ACKTO, v); apb_rd(R_ACKTO);
            case (i)
                0:  check_eq(rd, 32'd50,   "ACK_TIMEOUT_MS 0 -> 50");
                1:  check_eq(rd, 32'd50,   "ACK_TIMEOUT_MS 1 -> 50");
                2:  check_eq(rd, 32'd50,   "ACK_TIMEOUT_MS 49 -> 50");
                3:  check_eq(rd, 32'd50,   "ACK_TIMEOUT_MS 50 kept");
                4:  check_eq(rd, 32'd51,   "ACK_TIMEOUT_MS 51 kept");
                5:  check_eq(rd, 32'd200,  "ACK_TIMEOUT_MS 200 kept");
                6:  check_eq(rd, 32'd1999, "ACK_TIMEOUT_MS 1999 kept");
                7:  check_eq(rd, 32'd2000, "ACK_TIMEOUT_MS 2000 kept");
                8:  check_eq(rd, 32'd2000, "ACK_TIMEOUT_MS 2001 -> 2000");
                9:  check_eq(rd, 32'd2000, "ACK_TIMEOUT_MS 0xFFFFFFFF -> 2000");
                10: check_eq(rd, 32'd2000, "ACK_TIMEOUT_MS 65636 (low 11 bits 100) -> 2000");
                default: check_eq(rd, 32'd2000, "ACK_TIMEOUT_MS 0x80000064 -> 2000");
            endcase
            tick(3);
            check_eq(t_ackto, (rd * CPS) / 1000, "ack time-out cycles follow the clamped ACK_TIMEOUT_MS");
        end
        apb_wr(R_ACKTO, 32'd200); tick(3);
        check_eq(t_ackto, (200 * CPS) / 1000, "ACK_TIMEOUT_MS 200 -> 200 ms in cycles");
        // YELLOW_MS / ALLRED_MS are fixed
        for (i = 0; i < 5; i = i + 1) begin
            case (i)
                0: v = 32'd0;  1: v = 32'd1234;  2: v = 32'd3000;  3: v = 32'hFFFF_FFFF; default: v = 32'd1000;
            endcase
            apb_wr(R_YELLOW, v); apb_rd(R_YELLOW); check_eq(rd, 32'd3000, "YELLOW_MS stays 3000");
            apb_wr(R_ALLRED, v); apb_rd(R_ALLRED); check_eq(rd, 32'd1000, "ALLRED_MS stays 1000");
        end
        tick(3);
        check_eq(t_yellow, 3 * CPS, "yellow cycles fixed after writes");
        check_eq(t_allred, 1 * CPS, "all-red cycles fixed after writes");
        apb_wr(R_GREEN, 32'd10000);

        // ====================================================== C. production-scale conversion constants
        p_wr(R_GREEN, 32'd10000); q_wr(R_GREEN, 32'd10000); tick(3);
        check_eq(p_green, 32'd500_000_000, "50 MHz: GREEN_MS 10000 -> 500,000,000 cycles");
        check_eq(q_green, 32'd1_000_000_000, "100 MHz: GREEN_MS 10000 -> 1,000,000,000 cycles");
        p_wr(R_GREEN, 32'd30000); q_wr(R_GREEN, 32'd30000); tick(3);
        check_eq(p_green, 32'd1_500_000_000, "50 MHz: GREEN_MS 30000 -> 1,500,000,000 cycles");
        check_eq(q_green, 32'd3_000_000_000, "100 MHz: GREEN_MS 30000 -> 3,000,000,000 cycles");
        p_wr(R_ACKTO, 32'd50); q_wr(R_ACKTO, 32'd50); tick(3);
        check_eq(p_ackto, 32'd2_500_000, "50 MHz: ACK_TIMEOUT_MS 50 -> 2,500,000 cycles");
        check_eq(q_ackto, 32'd5_000_000, "100 MHz: ACK_TIMEOUT_MS 50 -> 5,000,000 cycles");
        p_wr(R_ACKTO, 32'd2000); q_wr(R_ACKTO, 32'd2000); tick(3);
        check_eq(p_ackto, 32'd100_000_000, "50 MHz: ACK_TIMEOUT_MS 2000 -> 100,000,000 cycles");
        check_eq(q_ackto, 32'd200_000_000, "100 MHz: ACK_TIMEOUT_MS 2000 -> 200,000,000 cycles");
        p_wr(R_ACKTO, 32'd200); tick(3);
        check_eq(p_ackto, 32'd10_000_000, "50 MHz: ACK_TIMEOUT_MS 200 -> 10,000,000 cycles");
        check_eq(p_yellow, 32'd150_000_000, "50 MHz: yellow = 150,000,000 cycles");
        check_eq(p_allred, 32'd50_000_000,  "50 MHz: all-red = 50,000,000 cycles");
        check_eq(q_yellow, 32'd300_000_000, "100 MHz: yellow = 300,000,000 cycles");
        check_eq(q_allred, 32'd100_000_000, "100 MHz: all-red = 100,000,000 cycles");

        // ====================================================== D. CTRL, DEMAND, operation through the registers
        apb_wr(R_CTRL, 32'hFFFF_FFFF); apb_rd(R_CTRL);
        check_eq(rd, 32'h5, "CTRL all-ones reads 0x5 (ENABLE, ACK_LOOP_DIS; FAULT_CLEAR reads 0)");
        check(t_enable === 1'b1, "ENABLE drives the core");
        apb_wr(R_CTRL, 32'h0); apb_rd(R_CTRL); check_eq(rd, 32'h0, "CTRL 0");
        check(t_enable === 1'b0, "ENABLE low");
        apb_wr(R_CTRL, 32'h2); apb_rd(R_CTRL); check_eq(rd, 32'h0, "CTRL FAULT_CLEAR alone reads 0");
        apb_wr(R_CTRL, 32'h4); apb_rd(R_CTRL); check_eq(rd, 32'h4, "CTRL ACK_LOOP_DIS alone");
        apb_wr(R_CTRL, 32'h0);
        apb_wr(R_DEMAND, 32'hFFFF_FFFF); apb_rd(R_DEMAND); check_eq(rd, 32'h3, "DEMAND all-ones reads 0x3");
        check(t_dvalid === 1'b1 && t_dphase === 1'b1, "DEMAND drives valid and phase");
        apb_wr(R_DEMAND, 32'h1); apb_rd(R_DEMAND); check_eq(rd, 32'h1, "DEMAND phase only");
        check(t_dvalid === 1'b0 && t_dphase === 1'b1, "DEMAND phase without valid");
        apb_wr(R_DEMAND, 32'h2); apb_rd(R_DEMAND); check_eq(rd, 32'h2, "DEMAND valid only (NS)");
        check(t_dvalid === 1'b1 && t_dphase === 1'b0, "DEMAND valid for NS");
        apb_wr(R_DEMAND, 32'h0);
        apb_wr(R_STATUS, 32'hFFFF_FFFF); apb_rd(R_STATUS); check_eq(rd, 32'h0000_4400, "STATUS is read-only");

        // operate: green 10 s, ACK 200 ms, prompt loop
        apb_wr(R_GREEN, 32'd10000); apb_wr(R_ACKTO, 32'd200);
        apb_wr(R_CTRL, 32'h1);
        tick(2);
        exp_req = 32'd2;
        // STATUS against the core ports in every state, sampled at random-ish times
        for (i = 0; i < 400; i = i + 1) begin
            tick(1 + ((i * 37) % 53));
            apb_rd(R_STATUS);
            check_eq(rd, status_img(t_state, t_fault, t_stale, t_rvalid, t_lns, t_lew, t_rphase),
                     "STATUS equals the core ports");
        end
        wait_greens(6);
        // read STATUS in each state explicitly (REQ_PHASE keeps the head of the last request, so it is masked here)
        wait_state(4'd1); apb_rd(R_STATUS);
        check_eq(rd & 32'h0000_77FF, 32'h0000_4101, "GREEN_NS: state 1, NS green, EW red (REQ/fault/stale 0)");
        wait_state(4'd2); apb_rd(R_STATUS);
        check_eq(rd & 32'h0000_77FF, 32'h0000_4202, "YELLOW_NS: state 2, NS yellow, EW red");
        wait_state(4'd3); apb_rd(R_STATUS);
        check_eq(rd & 32'h0000_77FF, 32'h0000_4403, "ALL_RED_NS: state 3, both red");
        wait_state(4'd4); apb_rd(R_STATUS);
        check_eq(rd & 32'h0000_77FF, 32'h0000_1404, "GREEN_EW: state 4, NS red, EW green");
        wait_state(4'd5); apb_rd(R_STATUS);
        check_eq(rd & 32'h0000_77FF, 32'h0000_2405, "YELLOW_EW: state 5, NS red, EW yellow");
        wait_state(4'd6); apb_rd(R_STATUS);
        check_eq(rd & 32'h0000_77FF, 32'h0000_4406, "ALL_RED_EW: state 6, both red");

        // the controller follows demand through the DEMAND register (cut after the 10 s minimum)
        wait_yellow;
        apb_wr(R_GREEN, 32'd30000);
        wait_state(4'd1);
        tick(CPS / 2);
        apb_wr(R_DEMAND, 32'h3);                       // EW wants the green
        wait_state(4'd4);
        tick(2);
        check(last_green_len == G_MIN, "DEMAND register: NS green cut at exactly 10 s");
        apb_wr(R_DEMAND, 32'h0);
        wait_yellow; apb_wr(R_GREEN, 32'd10000);

        // ====================================================== E. ACK_LOOP_DIS: missing ACK -> FAULT after exactly the programmed time
        wait_state(4'd1);
        apb_wr(R_CTRL, 32'h5);                         // ENABLE + ACK_LOOP_DIS
        wait_state(4'd8);
        tick(2);
        check_eq(last_req_len, (200 * CPS) / 1000, "no ACK: REQ lasts exactly ACK_TIMEOUT_MS (200 ms)");
        apb_rd(R_STATUS);
        check_eq(rd & 32'h0000_77FF, 32'h0000_4438, "FAULT: state 8, fault, stale, REQ_VALID 0, both red");
        tick(4 * CPS);
        apb_rd(R_STATUS); check_eq(rd & 32'hF, 32'd8, "FAULT persists");
        // fault clear through CTRL[1]; ACK_LOOP_DIS kept: the next first request faults again
        apb_wr(R_CTRL, 32'h7);                         // ENABLE + FAULT_CLEAR + ACK_LOOP_DIS
        tick(2);
        apb_rd(R_STATUS); check_eq(rd & 32'hF, 32'd0, "FAULT_CLEAR: IDLE");
        apb_rd(R_CTRL); check_eq(rd, 32'h5, "CTRL reads ENABLE and ACK_LOOP_DIS, FAULT_CLEAR reads 0");
        wait_state(4'd7);
        apb_rd(R_STATUS);
        check_eq(rd & 32'h0000_77FF, 32'h0000_4447, "REQ: state 7, REQ_VALID, both red, no fault yet");
        wait_state(4'd8); tick(2);
        // time-out programming: 50 ms, 2000 ms
        apb_wr(R_ACKTO, 32'd50);
        apb_wr(R_CTRL, 32'h7); wait_state(4'd7); wait_state(4'd8); tick(2);
        check_eq(last_req_len, A_MIN, "ACK_TIMEOUT_MS 50: REQ lasts 50 ms");
        apb_wr(R_ACKTO, 32'd2000);
        apb_wr(R_CTRL, 32'h7); wait_state(4'd7); wait_state(4'd8); tick(2);
        check_eq(last_req_len, A_MAX, "ACK_TIMEOUT_MS 2000: REQ lasts 2 s");
        apb_wr(R_ACKTO, 32'd0);
        apb_wr(R_CTRL, 32'h7); wait_state(4'd7); wait_state(4'd8); tick(2);
        check_eq(last_req_len, A_MIN, "ACK_TIMEOUT_MS 0 (clamped to 50): REQ lasts 50 ms");
        // switch the loop on again and clear: the controller runs
        apb_wr(R_ACKTO, 32'd200);
        apb_wr(R_CTRL, 32'h3);                         // ENABLE + FAULT_CLEAR, loop closed
        n0 = n_green;
        wait_greens(4);
        check(n_fault == 5, "exactly the five induced faults were seen");

        // ====================================================== F. firmware hang: no register access for several cycles
        apb_wr(R_GREEN, 32'd10000);
        apb_wr(R_DEMAND, 32'h0);
        n0 = n_green; c0 = n_fault;
        tick(3 * 2 * (G_MIN + T_Y + T_AR + 8) + 100);   // three full NS/EW cycles with no APB access at all
        check(n_green >= n0 + 5, "firmware hang: the controller keeps cycling (>= 5 greens)");
        check(n_fault == c0, "firmware hang: no fault");
        apb_rd(R_STATUS);
        check_eq(rd, status_img(t_state, t_fault, t_stale, t_rvalid, t_lns, t_lew, t_rphase), "STATUS readable after the hang");
        // firmware wrote garbage and then hung (the green configuration is changed inside a yellow state: the scoreboard
        // assumes the configuration seen at the start of a green run)
        wait_yellow;
        apb_wr(R_GREEN, 32'hFFFF_FFFF); apb_wr(R_ACKTO, 32'h0); apb_wr(R_YELLOW, 32'd1); apb_wr(R_ALLRED, 32'd1);
        apb_wr(R_DEMAND, 32'h3);
        n0 = n_green; c0 = n_fault;
        tick(3 * 2 * (G_MAX + T_Y + T_AR + 8) + 100);
        check(n_green >= n0 + 3, "garbage configuration + hang: still cycling");
        check(n_fault == c0, "garbage configuration + hang: no fault");
        check(last_green_len >= G_MIN && last_green_len <= G_MAX, "garbage configuration: green inside 10..30 s");
        wait_yellow;
        apb_wr(R_DEMAND, 32'h0); apb_wr(R_GREEN, 32'd10000); apb_wr(R_ACKTO, 32'd200);

        // ====================================================== G. reset in the middle of operation
        wait_yellow;
        apb_wr(R_CTRL, 32'h1); apb_wr(R_DEMAND, 32'h3); apb_wr(R_GREEN, 32'd20000); apb_wr(R_ACKTO, 32'd77);
        wait_state(4'd2);
        @(posedge clk); #1; rst_n = 1'b0;
        chk.first = 1'b1;                              // the scoreboard restarts its run tracking after a reset
        tick(3); rst_n = 1'b1;
        tick(3);
        apb_rd(R_CTRL);   check_eq(rd, 32'h0, "reset: CTRL cleared");
        apb_rd(R_DEMAND); check_eq(rd, 32'h0, "reset: DEMAND cleared");
        apb_rd(R_GREEN);  check_eq(rd, 32'd10000, "reset: GREEN_MS back to 10000");
        apb_rd(R_ACKTO);  check_eq(rd, 32'd200, "reset: ACK_TIMEOUT_MS back to 200");
        apb_rd(R_STATUS); check_eq(rd, 32'h0000_4400, "reset: STATUS idle");
        check_eq(t_green, 10 * CPS, "reset: green cycles back to 10 s");
        check(t_ack === 1'b0 && t_enable === 1'b0, "reset: no ack, disabled");

        // ====================================================== H. unmapped offsets ignore writes
        for (i = 7; i < 16; i = i + 1) begin
            apb_wr(i * 4, 32'hFFFF_FFFF);
            apb_rd(i * 4); check_eq(rd, 32'd0, "unmapped offset reads 0 after a write");
        end
        apb_rd(R_CTRL); check_eq(rd, 32'h0, "writes to unmapped offsets leave CTRL");
        apb_rd(R_GREEN); check_eq(rd, 32'd10000, "writes to unmapped offsets leave GREEN_MS");
        check(t_enable === 1'b0 && t_fclr === 1'b0, "writes to unmapped offsets drive nothing");

        tick(3);
        checks = checks + c_checks;
        errors = errors + c_errors;
        check(c_checks >= 100000, "the scoreboard ran at least 100000 checks");
        check(n_green >= 20, "at least 20 green runs seen");
        check(n_green_cut >= 1, "at least one demand cut seen");
        $display("scoreboard: checks=%0d errors=%0d greens=%0d cut=%0d faults=%0d", c_checks, c_errors, n_green, n_green_cut, n_fault);
        $display("TB_P10_REGS_TRAF: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        if (errors != 0) $fatal(1, "tb_eits_p10_regs_traf failed");
        $finish;
    end

    initial begin
        #1_000_000_000;
        $display("TB_P10_REGS_TRAF: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $fatal(1, "timeout");
    end
endmodule
