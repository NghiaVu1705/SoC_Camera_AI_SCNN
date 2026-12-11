// p10_nx_stub_os - output-store CONTROL + region/bank phase model for the independent node_exec testbench
// (block NX, contract W12 / W16 / S4.1, canonical eits_output_store_core control semantics).
//
// Written from the contract and the canonical store's published control rules (op codes, phase encodings, per-op
// preconditions: BANK_BIND needs UNBOUND, TILE_CLAIM needs ACTIVE + bank identity + FREE region + a legal descriptor,
// SEAL needs FULL and no write presented, RETIRE needs WAIT_DDR and a matching certificate, RELEASE needs RETIRED and no data
// presented, BANK_RELEASE needs all regions FREE).  One control op is in flight at a time: fire cycle, reply, reply pop.
// An illegal op is a TESTBENCH ERROR (a DUT protocol violation) and also latches `fault`, which the testbench top feeds to the
// DUT as canon_fault (the real store would latch a sticky fault and the top maps it to FAULT_INFO 0x09).
//
// Region phases as visible on os_owner_region_phases (4 bit per region): 0 FREE, 1 CLAIM_WAIT, 2 FILL, 3 FULL, 4 SEAL_WAIT,
// 5 DRAIN, 6 WAIT_DDR, 7 RETIRED, 8 RELEASE_WAIT.  Bank phase: 0 UNBOUND, 1 BIND_WAIT, 2 ACTIVE, 3 RELEASE_WAIT.
`timescale 1ns/1ps
module p10_nx_stub_os #(parameter [31:0] SEED = 32'h0BADF00D) (
    input  wire         clk,
    input  wire         rst_n,
    // DUT side (port group F)
    input  wire         os_ctl_valid,
    output wire         os_ctl_ready,
    input  wire [2:0]   os_ctl_op,
    input  wire [1:0]   os_ctl_target,
    input  wire [334:0] os_ctl_descriptor,
    input  wire [31:0]  os_ctl_descriptor_tag,
    input  wire         os_ctl_backend_done,
    input  wire [31:0]  os_ctl_backend_useful_bytes,
    output wire         os_ctl_rsp_valid,
    input  wire         os_ctl_rsp_ready,
    output wire [2:0]   os_ctl_rsp_op,
    output wire [15:0]  os_owner_region_phases,
    output wire [1:0]   os_owner_bank_phase,
    input  wire [63:0]  os_id_lease,
    input  wire [63:0]  os_id_job,
    input  wire [31:0]  os_id_corr,
    // events from the tile-controller / writer stubs
    input  wire         tc_fill_done,
    input  wire         tc_fill_region,
    input  wire         tw_drain_done,
    input  wire         tw_drain_region,
    input  wire [1:0]   tw_presenting,
    input  wire [1:0]   tc_writing,
    // knobs
    input  wire [7:0]   lat_min,
    input  wire [7:0]   lat_max,
    input  wire         rnd_ready,
    // status
    output reg          fault,
    output reg  [31:0]  errs,
    output reg  [31:0]  checks,
    output wire         idle,
    output reg  [31:0]  n_ops,
    output reg  [2:0]   fire_op,
    output reg          fire_pulse,
    output reg          pop_pulse,
    output reg  [1:0]   fire_target,
    output reg  [63:0]  bank_lease,
    output reg  [63:0]  bank_job,
    output reg  [31:0]  bank_corr,
    output wire [31:0]  rtag0,
    output wire [31:0]  rtag1,
    output wire [334:0] rdesc0,
    output wire [334:0] rdesc1
);
    localparam [2:0] BANK_BIND = 3'd0, TILE_CLAIM = 3'd1, SEAL = 3'd2, RETIRE = 3'd3, RELEASE = 3'd4,
                     RAW_CLAIM = 3'd5, RAW_RELEASE = 3'd6, BANK_RELEASE = 3'd7;
    localparam [3:0] R_FREE = 0, R_CLAIM_WAIT = 1, R_FILL = 2, R_FULL = 3, R_SEAL_WAIT = 4, R_DRAIN = 5,
                     R_WAIT_DDR = 6, R_RETIRED = 7, R_RELEASE_WAIT = 8;

    reg [1:0]   bank_phase;
    reg [3:0]   rphase [0:1];
    reg [31:0]  rtag [0:1];
    reg [334:0] rdesc [0:1];
    reg [15:0]  ruseful [0:1];
    assign rtag0 = rtag[0];
    assign rtag1 = rtag[1];
    assign rdesc0 = rdesc[0];
    assign rdesc1 = rdesc[1];

    reg         busy;
    reg         rsp_v;
    reg [2:0]   rsp_op;
    reg [7:0]   lat_cnt;
    reg [2:0]   cur_op;
    reg [1:0]   cur_tgt;
    reg [31:0]  rng;

    assign os_owner_region_phases = {8'd0, rphase[1], rphase[0]};
    assign os_owner_bank_phase = bank_phase;
    assign os_ctl_rsp_valid = rsp_v;
    assign os_ctl_rsp_op = rsp_op;
    assign os_ctl_ready = !busy && !rsp_v && (!rnd_ready || rng[3]);
    assign idle = !busy && !rsp_v;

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

    function integer popc12;
        input [11:0] m;
        integer i;
        begin
            popc12 = 0;
            for (i = 0; i < 12; i = i + 1) popc12 = popc12 + m[i];
        end
    endfunction

    // geometry legality of a claim descriptor (Addendum section 3 invariants)
    function geometry_bad;
        input [334:0] d;
        reg [15:0] cbase, chans, hh, ww, tx, ty, tw, th, plane;
        reg [11:0] mask, want;
        reg [8:0] pix;
        reg [1:0] fmt;
        integer live;
        begin
            mask = d[238:227]; fmt = d[226:225]; pix = d[224:216]; plane = d[215:200];
            tw = d[199:184]; th = d[183:168]; tx = d[167:152]; ty = d[151:136];
            ww = d[135:120]; hh = d[119:104]; cbase = d[103:88]; chans = d[87:72];
            geometry_bad = 1'b0;
            if (cbase % 12 != 0 || cbase > 120 || cbase >= chans) geometry_bad = 1'b1;
            live = chans - cbase;
            if (live > 12) live = 12;
            want = (live >= 12) ? 12'hFFF : ((12'd1 << live) - 12'd1);
            if (mask != want) geometry_bad = 1'b1;
            if (hh == 0 || ww == 0) geometry_bad = 1'b1;
            if (plane != hh * ww) geometry_bad = 1'b1;
            if (ty >= hh || tx >= ww || ty + th > hh || tx + tw > ww) geometry_bad = 1'b1;
            if (th > 8 || tw > 16 || th == 0 || tw == 0) geometry_bad = 1'b1;
            if (pix != th * tw) geometry_bad = 1'b1;
            if (fmt > 1) geometry_bad = 1'b1;
        end
    endfunction

    reg bad;
    reg [3:0] ph;
    integer tg;

    always @(posedge clk) begin
        fire_pulse <= 1'b0;
        pop_pulse <= 1'b0;
        rng <= xs(rng);
        if (!rst_n) begin
            bank_phase <= 2'd0;
            rphase[0] <= R_FREE;
            rphase[1] <= R_FREE;
            rtag[0] <= 32'd0; rtag[1] <= 32'd0;
            rdesc[0] <= 335'd0; rdesc[1] <= 335'd0;
            ruseful[0] <= 16'd0; ruseful[1] <= 16'd0;
            busy <= 1'b0;
            rsp_v <= 1'b0;
            rsp_op <= 3'd0;
            lat_cnt <= 8'd0;
            cur_op <= 3'd0;
            cur_tgt <= 2'd0;
            fault <= 1'b0;
            bank_lease <= 64'd0; bank_job <= 64'd0; bank_corr <= 32'd0;
            fire_op <= 3'd0; fire_target <= 2'd0;
        end else begin
            // ---- external events
            if (tc_fill_done) begin
                checks = checks + 1;
                if (rphase[tc_fill_region] == R_FILL) rphase[tc_fill_region] <= R_FULL;
                else begin
                    errs = errs + 1;
                    $display("TB: ERROR [%m] t=%0t tile controller finished a region that is in phase %0d (not FILL)", $time, rphase[tc_fill_region]);
                end
            end
            if (tw_drain_done) begin
                checks = checks + 1;
                if (rphase[tw_drain_region] == R_DRAIN) rphase[tw_drain_region] <= R_WAIT_DDR;
                else begin
                    errs = errs + 1;
                    $display("TB: ERROR [%m] t=%0t tensor writer drained region %0d in phase %0d (not DRAIN)", $time, tw_drain_region, rphase[tw_drain_region]);
                end
            end
            // ---- op in flight: latency, reply
            if (busy && lat_cnt != 0) begin
                lat_cnt <= lat_cnt - 8'd1;
            end else if (busy && lat_cnt == 0 && !rsp_v) begin
                rsp_v <= 1'b1;
                rsp_op <= cur_op;
                // final phase of the op
                case (cur_op)
                    BANK_BIND:    bank_phase <= 2'd2;
                    TILE_CLAIM:   rphase[cur_tgt[0]] <= R_FILL;
                    SEAL:         rphase[cur_tgt[0]] <= R_DRAIN;
                    RETIRE:       rphase[cur_tgt[0]] <= R_RETIRED;
                    RELEASE:      rphase[cur_tgt[0]] <= R_FREE;
                    BANK_RELEASE: bank_phase <= 2'd0;
                    default: ;
                endcase
            end
            if (rsp_v && os_ctl_rsp_ready) begin
                rsp_v <= 1'b0;
                busy <= 1'b0;
                pop_pulse <= 1'b1;
            end
            // ---- fire
            if (os_ctl_valid && os_ctl_ready) begin
                bad = 1'b0;
                checks = checks + 1;
                n_ops = n_ops + 1;
                cur_op <= os_ctl_op;
                cur_tgt <= os_ctl_target;
                fire_op <= os_ctl_op;
                fire_target <= os_ctl_target;
                fire_pulse <= 1'b1;
                busy <= 1'b1;
                lat_cnt <= lat_min + ((lat_max > lat_min) ? (rng[15:8] % (lat_max - lat_min + 1)) : 8'd0);
                tg = os_ctl_target;
                if (os_ctl_op != BANK_BIND && os_ctl_op != BANK_RELEASE && os_ctl_target[1]) begin
                    bad = 1'b1;
                    $display("TB: ERROR [%m] t=%0t store op %0d with target %0d (only regions 0/1 exist)", $time, os_ctl_op, os_ctl_target);
                end
                case (os_ctl_op)
                    BANK_BIND: begin
                        if (bank_phase != 2'd0) begin bad = 1'b1; $display("TB: ERROR [%m] t=%0t BANK_BIND with bank phase %0d", $time, bank_phase); end
                        bank_lease <= os_id_lease; bank_job <= os_id_job; bank_corr <= os_id_corr;
                        bank_phase <= 2'd1;
                    end
                    default: begin
                        if (bank_phase != 2'd2 && os_ctl_op != BANK_BIND) begin
                            bad = 1'b1;
                            $display("TB: ERROR [%m] t=%0t store op %0d with bank phase %0d (not ACTIVE)", $time, os_ctl_op, bank_phase);
                        end
                        if (os_id_lease !== bank_lease || os_id_job !== bank_job || os_id_corr !== bank_corr) begin
                            bad = 1'b1;
                            $display("TB: ERROR [%m] t=%0t store op %0d bank identity mismatch lease %h/%h job %h/%h corr %h/%h", $time, os_ctl_op,
                                     os_id_lease, bank_lease, os_id_job, bank_job, os_id_corr, bank_corr);
                        end
                    end
                endcase
                case (os_ctl_op)
                    TILE_CLAIM: begin
                        if (!os_ctl_target[1]) begin
                            if (rphase[os_ctl_target[0]] != R_FREE) begin
                                bad = 1'b1;
                                $display("TB: ERROR [%m] t=%0t TILE_CLAIM region %0d in phase %0d (not FREE)", $time, os_ctl_target[0], rphase[os_ctl_target[0]]);
                            end
                            if (rphase[~os_ctl_target[0]] != R_FREE && rtag[~os_ctl_target[0]] == os_ctl_descriptor_tag) begin
                                bad = 1'b1;
                                $display("TB: ERROR [%m] t=%0t TILE_CLAIM claim tag %h duplicates the live claim of the other region", $time, os_ctl_descriptor_tag);
                            end
                            if (geometry_bad(os_ctl_descriptor)) begin
                                bad = 1'b1;
                                $display("TB: ERROR [%m] t=%0t TILE_CLAIM descriptor geometry illegal: %h", $time, os_ctl_descriptor);
                            end
                            rphase[os_ctl_target[0]] <= R_CLAIM_WAIT;
                            rtag[os_ctl_target[0]] <= os_ctl_descriptor_tag;
                            rdesc[os_ctl_target[0]] <= os_ctl_descriptor;
                            ruseful[os_ctl_target[0]] <= popc12(os_ctl_descriptor[238:227]) * os_ctl_descriptor[224:216] *
                                                         ((os_ctl_descriptor[226:225] == 2'd1) ? 4 : 1);
                        end
                    end
                    SEAL: begin
                        if (!os_ctl_target[1]) begin
                            if (rphase[os_ctl_target[0]] != R_FULL) begin bad = 1'b1; $display("TB: ERROR [%m] t=%0t SEAL region %0d in phase %0d (not FULL)", $time, os_ctl_target[0], rphase[os_ctl_target[0]]); end
                            if (os_ctl_descriptor_tag !== rtag[os_ctl_target[0]]) begin bad = 1'b1; $display("TB: ERROR [%m] t=%0t SEAL claim tag %h != claimed %h", $time, os_ctl_descriptor_tag, rtag[os_ctl_target[0]]); end
                            if (tc_writing[os_ctl_target[0]]) begin bad = 1'b1; $display("TB: ERROR [%m] t=%0t SEAL while a write is presented to region %0d", $time, os_ctl_target[0]); end
                            rphase[os_ctl_target[0]] <= R_SEAL_WAIT;
                        end
                    end
                    RETIRE: begin
                        if (!os_ctl_target[1]) begin
                            if (rphase[os_ctl_target[0]] != R_WAIT_DDR) begin bad = 1'b1; $display("TB: ERROR [%m] t=%0t RETIRE region %0d in phase %0d (not WAIT_DDR)", $time, os_ctl_target[0], rphase[os_ctl_target[0]]); end
                            if (os_ctl_descriptor_tag !== rtag[os_ctl_target[0]]) begin bad = 1'b1; $display("TB: ERROR [%m] t=%0t RETIRE claim tag %h != claimed %h", $time, os_ctl_descriptor_tag, rtag[os_ctl_target[0]]); end
                            if (!os_ctl_backend_done) begin bad = 1'b1; $display("TB: ERROR [%m] t=%0t RETIRE certificate backend_done = 0", $time); end
                            if (os_ctl_backend_useful_bytes !== {16'd0, ruseful[os_ctl_target[0]]}) begin
                                bad = 1'b1;
                                $display("TB: ERROR [%m] t=%0t RETIRE certificate useful_bytes %0d != store %0d", $time, os_ctl_backend_useful_bytes, ruseful[os_ctl_target[0]]);
                            end
                        end
                    end
                    RELEASE: begin
                        if (!os_ctl_target[1]) begin
                            if (rphase[os_ctl_target[0]] != R_RETIRED) begin bad = 1'b1; $display("TB: ERROR [%m] t=%0t RELEASE region %0d in phase %0d (not RETIRED)", $time, os_ctl_target[0], rphase[os_ctl_target[0]]); end
                            if (os_ctl_descriptor_tag !== rtag[os_ctl_target[0]]) begin bad = 1'b1; $display("TB: ERROR [%m] t=%0t RELEASE claim tag %h != claimed %h", $time, os_ctl_descriptor_tag, rtag[os_ctl_target[0]]); end
                            if (tw_presenting[os_ctl_target[0]]) begin bad = 1'b1; $display("TB: ERROR [%m] t=%0t RELEASE while the writer still presents drain data to region %0d", $time, os_ctl_target[0]); end
                            rphase[os_ctl_target[0]] <= R_RELEASE_WAIT;
                        end
                    end
                    BANK_RELEASE: begin
                        if (rphase[0] != R_FREE || rphase[1] != R_FREE) begin bad = 1'b1; $display("TB: ERROR [%m] t=%0t BANK_RELEASE with regions in phase %0d/%0d (not all FREE)", $time, rphase[0], rphase[1]); end
                        if (|tw_presenting || |tc_writing) begin bad = 1'b1; $display("TB: ERROR [%m] t=%0t BANK_RELEASE with data presented", $time); end
                        bank_phase <= 2'd3;
                    end
                    RAW_CLAIM, RAW_RELEASE: begin
                        bad = 1'b1;
                        $display("TB: ERROR [%m] t=%0t unexpected raw op %0d (not used by the engine)", $time, os_ctl_op);
                    end
                    default: ;
                endcase
                if (bad) begin
                    errs = errs + 1;
                    fault <= 1'b1;
                end
            end
        end
    end

    initial begin
        errs = 0; checks = 0; n_ops = 0;
        rng = SEED;
        fault = 1'b0;
    end
endmodule
