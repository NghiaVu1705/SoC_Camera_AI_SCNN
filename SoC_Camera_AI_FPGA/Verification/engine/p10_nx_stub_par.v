// p10_nx_stub_par - reduced parent + tile controller stand-in for the independent node_exec testbench
// (block NX, contract S1.5 W14 and S4.1 EXEC / S4.6 timeline).
//
// Contract W14 (parent handshake as built): setup_valid together with proof_valid = 1 is a ONE-cycle pulse that is only accepted
// while setup_ready && !release_ready (idle); the command is DONE when release_ready is seen (a LEVEL held until release_valid);
// release_valid is a one-cycle pulse issued after release_ready; the next setup may only come after release_ready fell and
// setup_ready is back (measured done -> next accept 4..5 cycles).  A setup pulse into a busy parent or a release pulse without
// release_ready is lost in the real parent: here it is a TESTBENCH ERROR.
//
// The stub also plays the tile controller towards the output store: while a command runs, region os_write_target is being written
// (tc_writing); the last write fills the region (tc_fill_done pulse -> store phase FULL) a few cycles before release_ready rises.
`timescale 1ns/1ps
module p10_nx_stub_par #(parameter [31:0] SEED = 32'h13572468) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         par_setup_valid,
    input  wire         par_proof_valid,
    input  wire [3311:0] par_setup_command,
    output wire         par_setup_ready,
    output wire         par_release_ready,
    input  wire         par_release_valid,
    output wire         par_fault,
    input  wire [1:0]   os_write_target,
    // knobs
    input  wire [15:0]  run_min,
    input  wire [15:0]  run_max,
    input  wire [7:0]   gap_min,
    input  wire [7:0]   gap_max,
    input  wire [3:0]   full_lead_max,
    input  wire         inj_fault,
    // outputs for the store / source loader stubs and the testbench
    output reg          tc_fill_done,
    output reg          tc_fill_region,
    output wire [1:0]   tc_writing,
    output wire         tc_active,
    output wire         tc_running,
    output reg          tc_region,
    output reg          tc_pool,
    output reg          done_rise,
    output reg          rel_pulse,
    output reg          acc_pulse,
    output reg [31:0]   errs,
    output reg [31:0]   checks,
    output reg [31:0]   n_cmd
);
    localparam [1:0] P_IDLE = 2'd0, P_RUN = 2'd1, P_DONE = 2'd2, P_GAP = 2'd3;
    reg [1:0]  ph;
    reg [15:0] run_cnt;
    reg [7:0]  gap_cnt;
    reg [3:0]  lead;
    reg        wr_r0, wr_r1;
    reg        fault_q;
    reg        sv_q;
    reg [31:0] rng;

    assign par_setup_ready   = (ph == P_IDLE);
    assign par_release_ready = (ph == P_DONE);
    assign par_fault         = fault_q;
    assign tc_writing        = {wr_r1, wr_r0};
    assign tc_active         = (ph == P_RUN) || (ph == P_DONE);
    assign tc_running        = (ph == P_RUN);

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
        tc_fill_done <= 1'b0;
        done_rise <= 1'b0;
        rel_pulse <= 1'b0;
        acc_pulse <= 1'b0;
        rng <= xs(rng);
        sv_q <= par_setup_valid;
        if (!rst_n) begin
            ph <= P_IDLE;
            run_cnt <= 16'd0;
            gap_cnt <= 8'd0;
            lead <= 4'd2;
            wr_r0 <= 1'b0;
            wr_r1 <= 1'b0;
            fault_q <= 1'b0;
            tc_region <= 1'b0;
            tc_pool <= 1'b0;
            tc_fill_region <= 1'b0;
            sv_q <= 1'b0;
        end else begin
            if (inj_fault) fault_q <= 1'b1;
            // ---- setup pulse
            if (par_setup_valid) begin
                checks = checks + 1;
                if (ph != P_IDLE) begin
                    errs = errs + 1;
                    $display("TB: ERROR [%m] t=%0t par_setup_valid while the parent is not idle (phase %0d): command would be lost (W14)", $time, ph);
                end else begin
                    if (!par_proof_valid) begin
                        errs = errs + 1;
                        $display("TB: ERROR [%m] t=%0t par_setup_valid without par_proof_valid (the parent would fault)", $time);
                    end
                    if (sv_q) begin
                        errs = errs + 1;
                        $display("TB: ERROR [%m] t=%0t par_setup_valid held for more than one cycle (W14: one-cycle pulse)", $time);
                    end
                    if (os_write_target[1]) begin
                        errs = errs + 1;
                        $display("TB: ERROR [%m] t=%0t os_write_target = %0d at setup (only regions 0/1)", $time, os_write_target);
                    end
                    ph <= P_RUN;
                    n_cmd = n_cmd + 1;
                    acc_pulse <= 1'b1;
                    tc_region <= os_write_target[0];
                    tc_pool <= par_setup_command[1763];
                    if (os_write_target[0]) wr_r1 <= 1'b1; else wr_r0 <= 1'b1;
                    run_cnt <= run_min + ((run_max > run_min) ? (rng[23:8] % (run_max - run_min + 1)) : 16'd0);
                    lead <= 4'd2 + ((full_lead_max > 4'd2) ? (rng[31:28] % (full_lead_max - 4'd1)) : 4'd0);
                end
            end
            // ---- command running
            if (ph == P_RUN) begin
                if (run_cnt != 0) run_cnt <= run_cnt - 16'd1;
                if (run_cnt == {12'd0, lead}) begin
                    tc_fill_done <= 1'b1;
                    tc_fill_region <= tc_region;
                    if (tc_region) wr_r1 <= 1'b0; else wr_r0 <= 1'b0;
                end
                if (run_cnt <= 16'd1) begin
                    ph <= P_DONE;
                    done_rise <= 1'b1;
                    if (wr_r0 || wr_r1) begin
                        // fill pulse must already have happened (lead >= 1)
                        wr_r0 <= 1'b0;
                        wr_r1 <= 1'b0;
                    end
                end
            end
            // ---- release
            if (par_release_valid) begin
                checks = checks + 1;
                if (ph != P_DONE) begin
                    errs = errs + 1;
                    $display("TB: ERROR [%m] t=%0t par_release_valid while release_ready = 0 (phase %0d): pulse would be lost (W14)", $time, ph);
                end else begin
                    rel_pulse <= 1'b1;
                    gap_cnt <= gap_min + ((gap_max > gap_min) ? (rng[7:0] % (gap_max - gap_min + 1)) : 8'd0);
                    // gap 0: idle in the very next cycle, like the reduced parent (P_RET -> P_IDLE on release_valid)
                    if (gap_min == 8'd0 && gap_max == 8'd0) ph <= P_IDLE; else ph <= P_GAP;
                end
            end
            if (ph == P_GAP) begin
                if (gap_cnt <= 8'd1) ph <= P_IDLE;
                else gap_cnt <= gap_cnt - 8'd1;
            end
            // ---- os_write_target must stay stable while the command runs
            if ((ph == P_RUN || ph == P_DONE) && par_setup_valid == 1'b0 && os_write_target[0] != tc_region) begin
                errs = errs + 1;
                $display("TB: ERROR [%m] t=%0t os_write_target changed (%0d -> %0d) while a command is running", $time, tc_region, os_write_target[0]);
            end
        end
    end

    initial begin
        errs = 0; checks = 0; n_cmd = 0;
        rng = SEED;
    end
endmodule
