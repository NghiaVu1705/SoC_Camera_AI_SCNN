// p10_nx_stub_nc - non-conv executor (ADD / UP2X / MEAN / LIF) hand-off model for the independent node_exec testbench
// (block NX, contract S1.7 non-conv hand-off: nc_start pulse, busy / done handshake, fault, progress).
//
// nc_start is a pulse; the executor is busy until its done is accepted (nc_done_valid is held until nc_done_ready).  Starting while
// busy is a TESTBENCH ERROR.  The fields of the hand-off are checked by the testbench top against the independent reference.
`timescale 1ns/1ps
module p10_nx_stub_nc #(parameter [31:0] SEED = 32'hC0DEC0DE) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         nc_start,
    output wire         nc_busy,
    output wire         nc_done_valid,
    input  wire         nc_done_ready,
    output wire         nc_fault,
    output wire [7:0]   nc_fault_code,
    output wire         nc_progress,
    // knobs
    input  wire [15:0]  lat_min,
    input  wire [15:0]  lat_max,
    input  wire         hang,
    input  wire         inj_fault,
    input  wire [7:0]   inj_code,
    input  wire         silent,
    // status
    output wire         idle,
    output reg  [31:0]  errs,
    output reg  [31:0]  checks,
    output reg  [31:0]  n_start,
    output reg          pop_pulse
);
    reg [1:0]   st;        // 0 idle, 1 running, 2 done pending
    reg [15:0]  cnt;
    reg         fault_q;
    reg [7:0]   code_q;
    reg         prog_q;
    reg [31:0]  rng;
    reg [3:0]   pcnt;

    assign nc_busy = (st != 2'd0);
    assign nc_done_valid = (st == 2'd2) && !fault_q;
    assign nc_fault = fault_q;
    assign nc_fault_code = code_q;
    assign nc_progress = prog_q;
    assign idle = (st == 2'd0);

    function [31:0] xs;
        input [31:0] s;
        reg [31:0] t;
        begin
            t = s;
            t = t ^ (t << 13);
            t = t ^ (t >> 17);
            t = t ^ (t << 5);
            xs = t;
        end
    endfunction

    always @(posedge clk) begin
        prog_q <= 1'b0;
        pop_pulse <= 1'b0;
        rng <= xs(rng);
        if (!rst_n) begin
            st <= 2'd0;
            cnt <= 16'd0;
            fault_q <= 1'b0;
            code_q <= 8'd0;
            pcnt <= 4'd0;
        end else begin
            if (inj_fault && !fault_q) begin
                fault_q <= 1'b1;
                code_q <= inj_code;
            end
            if (nc_start) begin
                checks = checks + 1;
                n_start = n_start + 1;
                if (st != 2'd0) begin
                    errs = errs + 1;
                    $display("TB: ERROR [%m] t=%0t nc_start while the executor is busy (state %0d)", $time, st);
                end else begin
                    st <= 2'd1;
                    cnt <= lat_min + ((lat_max > lat_min) ? (rng[27:12] % (lat_max - lat_min + 1)) : 16'd0);
                end
            end
            if (st == 2'd1 && !hang) begin
                pcnt <= pcnt + 4'd1;
                if (!silent && pcnt[2:0] == 3'd7) prog_q <= 1'b1;
                if (cnt != 0) cnt <= cnt - 16'd1;
                else st <= 2'd2;
            end
            if (st == 2'd2 && nc_done_valid && nc_done_ready) begin
                st <= 2'd0;
                pop_pulse <= 1'b1;
                if (!silent) prog_q <= 1'b1;
            end
        end
    end

    initial begin
        errs = 0; checks = 0; n_start = 0;
        rng = SEED;
    end
endmodule
