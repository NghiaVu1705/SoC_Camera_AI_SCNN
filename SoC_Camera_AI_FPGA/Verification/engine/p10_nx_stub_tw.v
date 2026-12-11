// p10_nx_stub_tw - tensor writer (+ head writer) job-port model for the independent node_exec testbench
// (block NX, contract S3.4 job port, W16 drain / RETIRE order).
//
// One job at a time.  A job may only be accepted once the store has finished the SEAL of its region (phase DRAIN = 5);
// the stub then "drains" `pixels` pixels at one per cycle (the region is presented to the store: tw_presenting, one tw_progress
// pulse per pixel), reports the end of the drain to the store model (tw_drain_done -> phase WAIT_DDR), waits a write-ack latency
// and then raises tw_done_valid with the certificate useful_bytes = popcount(lane_mask) * pixels * (fmt ? 4 : 1) (contract S3.4).
// tw_done_valid stays high until tw_done_ready.  The job fields are checked by the testbench top against the independent reference.
`timescale 1ns/1ps
module p10_nx_stub_tw #(parameter [31:0] SEED = 32'h0F1E2D3C) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         tw_req_valid,
    output wire         tw_req_ready,
    input  wire         tw_fmt,
    input  wire         tw_region,
    input  wire [8:0]   tw_pixels,
    input  wire [3:0]   tw_th,
    input  wire [4:0]   tw_tw,
    input  wire [11:0]  tw_lane_mask,
    output wire         tw_done_valid,
    input  wire         tw_done_ready,
    output wire [31:0]  tw_done_useful_bytes,
    output wire         tw_done_error,
    output wire         tw_fault,
    output wire [7:0]   tw_fault_code,
    output wire         tw_progress,
    // store model
    input  wire [3:0]   os_phase0,
    input  wire [3:0]   os_phase1,
    output reg          tw_drain_done,
    output reg          tw_drain_region,
    output wire [1:0]   tw_presenting,
    // knobs
    input  wire [15:0]  lat_min,
    input  wire [15:0]  lat_max,
    input  wire         rnd_ready,
    input  wire         hang,
    input  wire         inj_fault,
    input  wire [7:0]   inj_code,
    input  wire         inj_err,
    input  wire         silent,
    // status
    output wire         idle,
    output reg  [31:0]  errs,
    output reg  [31:0]  checks,
    output reg  [31:0]  n_job,
    output reg          accept_pulse,
    output reg          pop_pulse
);
    reg [1:0]   st;        // 0 idle, 1 drain, 2 ack wait, 3 done pending
    reg         reg_q;
    reg         fmt_q;
    reg [8:0]   pix_q;
    reg [11:0]  mask_q;
    reg [8:0]   dcnt;
    reg [15:0]  lat_cnt;
    reg [31:0]  useful_q;
    reg         err_q;
    reg         err_arm;
    reg         fault_q;
    reg [7:0]   code_q;
    reg         prog_q;
    reg [31:0]  rng;

    assign tw_req_ready = (st == 2'd0) && !fault_q && (!rnd_ready || rng[6]);
    assign tw_done_valid = (st == 2'd3) && !fault_q;
    assign tw_done_useful_bytes = useful_q;
    assign tw_done_error = err_q && (st == 2'd3);
    assign tw_fault = fault_q;
    assign tw_fault_code = code_q;
    assign tw_progress = prog_q;
    assign tw_presenting = (st == 2'd1) ? (reg_q ? 2'b10 : 2'b01) : 2'b00;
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

    integer pc, k;
    reg bad;
    always @(posedge clk) begin
        prog_q <= 1'b0;
        tw_drain_done <= 1'b0;
        accept_pulse <= 1'b0;
        pop_pulse <= 1'b0;
        rng <= xs(rng);
        if (!rst_n) begin
            st <= 2'd0;
            reg_q <= 1'b0;
            fmt_q <= 1'b0;
            pix_q <= 9'd0;
            mask_q <= 12'd0;
            dcnt <= 9'd0;
            lat_cnt <= 16'd0;
            useful_q <= 32'd0;
            err_q <= 1'b0;
            err_arm <= 1'b0;
            fault_q <= 1'b0;
            code_q <= 8'd0;
            tw_drain_region <= 1'b0;
        end else begin
            if (inj_err) err_arm <= 1'b1;
            if (inj_fault && !fault_q) begin
                fault_q <= 1'b1;
                code_q <= inj_code;
            end
            if (tw_req_valid && tw_req_ready) begin
                bad = 1'b0;
                checks = checks + 1;
                n_job = n_job + 1;
                accept_pulse <= 1'b1;
                if ((tw_region ? os_phase1 : os_phase0) != 4'd5) begin
                    bad = 1'b1;
                    $display("TB: ERROR [%m] t=%0t writer job for region %0d accepted while the store phase is %0d (SEAL not completed, need DRAIN=5)", $time, tw_region,
                             tw_region ? os_phase1 : os_phase0);
                end
                if (tw_pixels == 0 || tw_pixels != tw_th * tw_tw || tw_th > 8 || tw_tw > 16 || tw_lane_mask == 12'd0) begin
                    bad = 1'b1;
                    $display("TB: ERROR [%m] t=%0t writer job geometry illegal: pixels %0d th %0d tw %0d mask %h", $time, tw_pixels, tw_th, tw_tw, tw_lane_mask);
                end
                pc = 0;
                for (k = 0; k < 12; k = k + 1) pc = pc + tw_lane_mask[k];
                useful_q <= pc * tw_pixels * (tw_fmt ? 4 : 1);
                reg_q <= tw_region;
                fmt_q <= tw_fmt;
                pix_q <= tw_pixels;
                mask_q <= tw_lane_mask;
                dcnt <= tw_pixels;
                lat_cnt <= lat_min + ((lat_max > lat_min) ? (rng[27:12] % (lat_max - lat_min + 1)) : 16'd0);
                st <= 2'd1;
                if (bad) begin
                    errs = errs + 1;
                    fault_q <= 1'b1;
                    code_q <= 8'h0B;
                end
            end
            if (st == 2'd1 && !hang) begin
                if (!silent) prog_q <= 1'b1;
                if (dcnt <= 9'd1) begin
                    st <= 2'd2;
                    tw_drain_done <= 1'b1;
                    tw_drain_region <= reg_q;
                end else dcnt <= dcnt - 9'd1;
            end
            if (st == 2'd2) begin
                if (lat_cnt != 0) lat_cnt <= lat_cnt - 16'd1;
                else begin
                    st <= 2'd3;
                    err_q <= err_arm;
                    err_arm <= 1'b0;
                end
            end
            if (st == 2'd3 && tw_done_valid && tw_done_ready) begin
                st <= 2'd0;
                err_q <= 1'b0;
                pop_pulse <= 1'b1;
                if (!silent) prog_q <= 1'b1;
            end
        end
    end

    initial begin
        errs = 0; checks = 0; n_job = 0;
        rng = SEED;
    end
endmodule
