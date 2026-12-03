`timescale 1ns/1ps
// Directed self-checking scaled-time coverage TB for eits_p10_regs_traf + eits_p10_traffic (VW-01/VW-02).
module tb_p10_traffic_cov;
    reg         clk = 1'b0;
    always #10 clk = ~clk;
    reg         rst_n = 1'b0;
    reg         psel = 1'b0, penable = 1'b0, pwrite = 1'b0;
    reg  [5:0]  paddr = 6'd0;
    reg  [31:0] pwdata = 32'd0;
    wire [31:0] prdata;
    wire        pready, pslverr;

    wire        t_en, t_dv, t_dp, t_fc, t_ack, t_rv, t_fault, t_stale;
    wire [31:0] t_g, t_y, t_a, t_to;
    wire [1:0]  t_rp;
    wire [2:0]  t_lns, t_lew;
    wire [3:0]  t_state;

    eits_p10_regs_traf #(.CLK_MHZ(50), .TIME_DIV(100000)) u_regs (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .traf_enable(t_en), .traf_demand_valid(t_dv), .traf_demand_phase(t_dp),
        .traf_green_cycles(t_g), .traf_yellow_cycles(t_y), .traf_allred_cycles(t_a),
        .traf_ack_timeout_cycles(t_to), .traf_fault_clear(t_fc), .traf_ack(t_ack),
        .traf_state(t_state), .traf_fault(t_fault), .traf_stale(t_stale),
        .traf_req_valid(t_rv), .traf_req_phase(t_rp), .traf_lamp_ns(t_lns), .traf_lamp_ew(t_lew)
    );

    eits_p10_traffic #(.CLK_MHZ(50), .TIME_DIV(100000)) u_dut (
        .clk(clk), .rst_n(rst_n),
        .enable(t_en), .demand_valid(t_dv), .demand_phase(t_dp),
        .req_valid(t_rv), .req_phase(t_rp), .ack(t_ack),
        .green_cycles(t_g), .yellow_cycles(t_y), .allred_cycles(t_a),
        .ack_timeout_cycles(t_to), .fault_clear(t_fc),
        .lamp_ns(t_lns), .lamp_ew(t_lew), .fault(t_fault), .stale(t_stale), .state(t_state)
    );

    integer checks = 0, errors = 0;
    task automatic chk(input [8*40-1:0] nm, input ok);
        begin
            checks = checks + 1;
            if (!ok) begin errors = errors + 1; $display("FAIL %0s", nm); end
        end
    endtask

    task automatic apb_wr(input [5:0] a, input [31:0] d);
        begin
            @(posedge clk); psel <= 1'b1; penable <= 1'b0; pwrite <= 1'b1; paddr <= a; pwdata <= d;
            @(posedge clk); penable <= 1'b1;
            @(posedge clk); psel <= 1'b0; penable <= 1'b0; pwrite <= 1'b0;
        end
    endtask

    task automatic apb_rd(input [5:0] a, output [31:0] d);
        begin
            @(posedge clk); psel <= 1'b1; penable <= 1'b0; pwrite <= 1'b0; paddr <= a;
            @(posedge clk); penable <= 1'b1;
            @(posedge clk); d = prdata; psel <= 1'b0; penable <= 1'b0;
        end
    endtask

    initial begin #10_000_000; $display("TB_P10_TRAFFIC_COV: FAIL WATCHDOG"); $finish; end

    reg [15:0] seen_states = 16'd0;
    always @(posedge clk) if (rst_n) seen_states[t_state] <= 1'b1;

    reg [31:0] r;
    integer k;
    initial begin
        repeat (5) @(posedge clk);
        rst_n <= 1'b1;
        apb_wr(6'h08, 32'd10000);
        apb_wr(6'h18, 32'd50);
        apb_wr(6'h04, 32'h0000_0003); // demand EW, valid=1
        apb_wr(6'h00, 32'h0000_0001); // enable=1
        // Wait for full NS -> YELLOW_NS -> ALLRED_NS -> EW -> YELLOW_EW -> ALLRED_EW
        for (k = 0; k < 25000; k = k + 1) @(posedge clk);
        chk("seen_idle_through_allred_ew", seen_states[7:0] == 8'hFF);
        // Trigger ACK timeout fault via ACK_LOOP_DIS=1
        apb_wr(6'h00, 32'h0000_0005);
        k = 0;
        while (!t_fault && k < 20000) begin @(posedge clk); k = k + 1; end
        apb_rd(6'h14, r);
        chk("ack_timeout_fault_set", t_fault && t_stale && r[4] && r[5]);
        // Clear fault and verify return to IDLE
        apb_wr(6'h00, 32'h0000_0002);
        repeat (10) @(posedge clk);
        chk("fault_cleared", !t_fault && t_state == 4'd0);
        apb_rd(6'h08, r); apb_rd(6'h0C, r); apb_rd(6'h10, r); apb_rd(6'h18, r);
        if (errors == 0) $display("TB_P10_TRAFFIC_COV: PASS checks=%0d errors=0", checks);
        else             $display("TB_P10_TRAFFIC_COV: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
endmodule
