// P10 CR-P0-05 / VC-02b: eits_p10_conv_parent versus the canonical
// eits_conv_parent_adapter on the real record bundle.
//
// Required plusarg:  +VECDIR=<dir>   (the --hex-dir of tools/gen_p10_records.py:
//                                     bundle.hex256, and, when gen_p10_records.py
//                                     was also run with --commands-hex <dir>,
//                                     cmds_{cmd,proof,index}.hex of the 3,939
//                                     tile x group commands)
// Optional plusargs: +SEED=<n> (stall/sweep seed, default 20261111)
//                    +NSWEEP=<n> (random legal DENSE commands, default 256; the
//                                 K/tail coverage check needs n >= 128)
//                    +NOSWEEP (skip the shape/random sweeps)
//                    +NOHS (skip the protocol suite), +HSCYC=<n> (its length in
//                           cycles, default 400000; the coverage thresholds below
//                           200000 are relaxed to "seen once")
//                    +NOREAL (skip the real program commands), +NREAL=<n> (run n
//                           of them, evenly spread), +REQUIRE_REAL (FAIL instead of
//                           a NOTE when cmds_cmd.hex is missing in +VECDIR)
//                    +VERBOSE (one line per case)
//                    +TRACE (first plan records of every pass)
//                    +MAXERR=<n> (stop with FAIL after n errors; default: run all)
// A run with +NOHS, +NOSWEEP, +NOREAL or a short +HSCYC/+NREAL covers less than
// the sign-off run: tools/run_conv_parent_tb.sh runs everything.
//
// Four independent layers (each kills mutants the others cannot):
//   1. protocol suite (HS, runs first): a second DUT under random legal AND
//      illegal stimulus (setup/proof while busy, done/release/ready out of phase,
//      proof or setup alone, held or pulsed valids, resets in every phase, a
//      command bus that changes every cycle, a proof bus of zero/random/X),
//      compared in every cycle with a behavioural model of the documented
//      protocol and with plan records computed from the COMMAND alone;
//   2. node variants: every conv node of the bundle as a template and patched
//      (last tile, last group, S1/edge8 flips), plus exhaustive tile shapes and
//      random legal DENSE commands, DUT versus the canonical parent;
//   3. the real program: the 3,939 commands exactly as the generator wrote them;
//   4. reset aborts at four points of a command.
// The DUT never reads the proof (IF-A S3.3 / S9 A-REL): in layers 2/3 its
// proof_record input rotates over the real proof (scribbled after the latch
// edge), all zero and all X (cases x passes), the canonical parent always gets
// the real proof.  The proof of every legal DENSE command must carry the
// plane_words / words_row the DUT derives from the command (checked per case).
//
// Not covered here (plan rows VC-02b(b) / P6-02b(b), still open): the canonical
// adapter's own rejection matrix (W1..W7, O1, O2 over the 2,549 proof bits,
// T*K <= 1024 negative cases).  Only two controls touch it: the canonical parent
// never rejects any case of this TB, and it does reject one illegal command.
//
// What is driven.  Every command/proof pair is presented to BOTH modules, each
// with its own child model (tb_eits_p10_conv_parent_sink) that behaves like
// eits_conv_tile_controller as seen by the parent: cmd_ready needs the
// registry flag, the child accepts the command, then PLAN records are
// consumed (pixels*K for DENSE, none otherwise), a one-cycle conv_done_valid
// follows and the driver releases the command.  Pass A uses an always-ready
// child, pass B randomized cmd/plan stalls with long bursts (fixed seed) and a
// random delay between the command accept and the first plan ready.
// The child also applies the consumer contract of the real controller to every
// cycle with conv_plan_valid high (eits_conv_tile_controller w3/w4/w5): owner
// fields, index == consumed, s1 == command bit 1898, tail, selector <= 1
// when not S1, certified.
//
// Compared per case and pass, DUT versus canonical (behaviour, not cycles):
//   * conv_cmd_record sampled at the command-accept cycle (and == presented
//     command), number of accepts, dones and releases (exactly one each),
//   * the number of PLAN records (also == pixels*K for DENSE, 0 otherwise),
//   * every PLAN record, field by field: plan_base, job, source_generation,
//     source_lease, index, depth_a, depth_b, row_a, row_b, selector, s1, tail,
//   * both modules against a third model written from RTL Plan 3.12.4,
//   * per-cycle protocol: conv_plan_certified == conv_plan_valid, PLAN/CMD
//     valid and record stable while the child stalls, no PLAN valid outside
//     the accepted command or after the last record, cmd/plan never together,
//     and for the DUT setup_ready == !registry_valid, release_ready only after
//     the command was accepted.
// Excluded on purpose: the cycle of any handshake and the level of
// setup_ready/release_ready/command_accepted (the canonical parent presents
// setup until the child accepts and needs an ARM cycle, the compact parent
// latches a one-cycle setup pulse), conv_cmd_valid in the canonical EMPTY
// cycle (registry still low), conv_plan_record while conv_plan_valid is low
// (canonical drives 0, the compact parent drives the cursor), and every
// canonical-only port (obs_*, observed_*, retained_proof, candidate_*,
// adapter_phase, plan_index, plan_exhausted): they are not part of the compact
// module.  The canonical obs_W/obs_O/sticky must stay 0 for every case, which
// proves each patched case is a legal canonical command.
//
// Record set.  All nodes whose META.cmd_applicable flag is set (70 conv nodes:
// DENSE, DENSE-S1, DW, STEM, OCR, HEAD) are run as templates (group 0, tile 0)
// and as patched variants: last tile (clipped tile_h/tile_w/pixels, origin),
// last channel group (channel_base, lane mask, row base, inactive lanes),
// both, and for DENSE kinds the S1 flag flipped.  Then an exhaustive
// tile_h(1..8) x tile_w(1..16) x S1 sweep and fixed-seed random legal DENSE
// commands (cin 1..128 => K 1..8 and every tail, group, origin).  Section
// offsets, strides and node_count come from the bundle header.
//
// Output: TB_P10_CONV_PARENT: PASS checks=N errors=0   (exit status 0)
//         TB_P10_CONV_PARENT: FAIL ...                  (exit status 1)

`timescale 1ns/1ps

// ----------------------------------------------------------------------------
// child model: behaves like eits_conv_tile_controller towards the parent
// ----------------------------------------------------------------------------
module tb_eits_p10_conv_parent_sink #(
    parameter [8*8-1:0] NAME   = "sink",
    parameter integer   LOGMAX = 2048
) (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          clr,            // clear logs, reseed (idle only)
    input  wire          mode,           // 0 always ready, 1 randomized stalls
    input  wire [31:0]   seed,
    input  wire          cmd_valid,
    input  wire [3311:0] cmd_record,
    input  wire          registry_valid,
    input  wire          plan_valid,
    input  wire [284:0]  plan_record,
    input  wire          plan_certified,
    output wire          cmd_ready,
    output wire          plan_ready,
    output wire          done_valid,
    output wire [148:0]  done_record,
    output wire [3311:0] retained_command,
    output reg  [31:0]   cmd_cnt,
    output reg  [31:0]   plan_cnt,
    output reg  [31:0]   done_cnt,
    output reg  [31:0]   chk_cnt,
    output reg  [31:0]   err_cnt,
    output reg  [3311:0] cmd_seen,
    output reg  [31:0]   stall_cmd,     // cycles with conv_cmd_valid and !cmd_ready
    output reg  [31:0]   stall_plan     // cycles with conv_plan_valid and !plan_ready
);
    localparam [2:0] S_IDLE = 3'd0, S_PRE = 3'd1, S_RUN = 3'd2,
                     S_POST = 3'd3, S_DONE = 3'd4;

    reg [2:0]    st_q;
    reg [3311:0] cmd_q;
    reg [15:0]   issue_q;
    reg [5:0]    sk_q;
    reg [7:0]    delay_q;
    reg [31:0]   rnd_q = 32'hACE11234;
    initial begin stall_cmd = 32'd0; stall_plan = 32'd0; end
    reg [7:0]    burst_q;
    reg [284:0]  plan_log [0:LOGMAX-1];

    wire        is_dense     = (cmd_q[1861:1860] == 2'd0);
    wire [6:0]  kb           = cmd_q[1746:1740];
    wire [7:0]  total_pixels = cmd_q[2444:2437];
    wire [15:0] limit        = {8'd0, total_pixels} * {9'd0, kb};
    wire [15:0] chans        = cmd_q[2308:2293];
    wire [15:0] cbase        = cmd_q[2324:2309];
    wire [15:0] live16       = chans - cbase;
    wire [4:0]  live         = (live16 >= 16'd12) ? 5'd12 : live16[4:0];
    wire [15:0] useful       = ({8'd0, total_pixels} * {11'd0, live}) <<
                               ((cmd_q[2447:2446] == 2'd1) ? 2 : 0);
    wire [15:0] exp_tail     = ({1'b0, sk_q} + 7'd1 == kb) ?
                               cmd_q[1762:1747] : 16'hFFFF;

    wire cmd_ok  = !mode || (rnd_q[0] && (burst_q == 8'd0));
    wire plan_ok = !mode || ((rnd_q[6:4] < 3'd5) && (burst_q == 8'd0));

    assign cmd_ready  = (st_q == S_IDLE) && registry_valid && cmd_ok;
    assign plan_ready = (st_q == S_RUN) && is_dense && plan_ok;
    assign done_valid = (st_q == S_DONE);
    assign done_record = {useful[12:0], total_pixels, limit, limit,
                          cmd_q[95:64], cmd_q[63:0]};
    assign retained_command = cmd_q;

    function [31:0] xs32;
        input [31:0] x;
        reg [31:0] t;
        begin
            t = x ^ (x << 13);
            t = t ^ (t >> 17);
            t = t ^ (t << 5);
            xs32 = t;
        end
    endfunction

    integer e;
    reg [7:0] d0;
    reg [7:0] dp;
    reg       nz;
    always @(posedge clk) begin
        rnd_q <= xs32(rnd_q);
        if (!rst_n) begin
            st_q     <= S_IDLE;
            cmd_q    <= 3312'd0;
            issue_q  <= 16'd0;
            sk_q     <= 6'd0;
            delay_q  <= 8'd0;
            burst_q  <= 8'd0;
            cmd_cnt  <= 32'd0;
            plan_cnt <= 32'd0;
            done_cnt <= 32'd0;
            chk_cnt  <= 32'd0;
            err_cnt  <= 32'd0;
            cmd_seen <= 3312'd0;
        end else begin
            e = 0;
            if (cmd_valid && !cmd_ready)   stall_cmd  <= stall_cmd + 32'd1;
            if (plan_valid && !plan_ready) stall_plan <= stall_plan + 32'd1;
            if (clr) begin
                rnd_q    <= seed | 32'h1;
                cmd_cnt  <= 32'd0;
                plan_cnt <= 32'd0;
                done_cnt <= 32'd0;
                if (st_q != S_IDLE) begin
                    e = e + 1;
                    $display("TB_P10_CONV_PARENT: ERROR [%0s] clr while busy", NAME);
                end
            end
            if (burst_q != 8'd0)
                burst_q <= burst_q - 8'd1;
            else if (mode && rnd_q[15:10] == 6'd0)
                burst_q <= 8'd8 + {3'd0, rnd_q[20:16]};

            // ---- consumer contract on every cycle with plan_valid (w3/w4/w5)
            if (plan_valid) begin
                chk_cnt <= chk_cnt + 32'd10;
                if (st_q != S_PRE && st_q != S_RUN) begin
                    e = e + 1;
                    if (err_cnt < 40)
                        $display("TB_P10_CONV_PARENT: ERROR [%0s] conv_plan_valid outside an accepted command (state %0d, issued %0d)",
                                 NAME, st_q, issue_q);
                end else if (!is_dense) begin
                    e = e + 1;
                    if (err_cnt < 40)
                        $display("TB_P10_CONV_PARENT: ERROR [%0s] conv_plan_valid for a non-DENSE command", NAME);
                end else begin
                    if (plan_record[31:0]    !== cmd_q[95:64])     begin e = e + 1; if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] plan_base != command beat %0d", NAME, issue_q); end
                    if (plan_record[95:32]   !== cmd_q[63:0])      begin e = e + 1; if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] job != command beat %0d", NAME, issue_q); end
                    if (plan_record[159:96]  !== cmd_q[1827:1764]) begin e = e + 1; if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] source_generation != command beat %0d", NAME, issue_q); end
                    if (plan_record[223:160] !== cmd_q[1575:1512]) begin e = e + 1; if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] source_lease != command beat %0d", NAME, issue_q); end
                    if (plan_record[239:224] !== issue_q)          begin e = e + 1; if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] index %0d != consumed %0d", NAME, plan_record[239:224], issue_q); end
                    if (!(plan_record[239:224] < limit))           begin e = e + 1; if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] index %0d >= limit %0d", NAME, plan_record[239:224], limit); end
                    if (plan_record[268]     !== cmd_q[1898])      begin e = e + 1; if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] s1 %b != command bit 1898 %b beat %0d", NAME, plan_record[268], cmd_q[1898], issue_q); end
                    if (plan_record[284:269] !== exp_tail)         begin e = e + 1; if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] tail %h != %h beat %0d", NAME, plan_record[284:269], exp_tail, issue_q); end
                    if (!plan_record[268] && plan_record[267:264] > 4'd1) begin e = e + 1; if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] selector %0d > 1 without S1 beat %0d", NAME, plan_record[267:264], issue_q); end
                    if (plan_certified !== 1'b1)                   begin e = e + 1; if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] conv_plan_certified low with conv_plan_valid", NAME); end
                end
            end

            case (st_q)
                S_IDLE: begin
                    if (cmd_valid && cmd_ready) begin
                        cmd_q    <= cmd_record;
                        cmd_seen <= cmd_record;
                        cmd_cnt  <= cmd_cnt + 32'd1;
                        issue_q  <= 16'd0;
                        sk_q     <= 6'd0;
                        d0 = mode ? {3'd0, rnd_q[27:23]} : 8'd0;
                        nz = (cmd_record[1861:1860] != 2'd0);
                        if (d0 != 8'd0) begin
                            delay_q <= d0;
                            st_q    <= S_PRE;
                        end else if (!nz) begin
                            st_q    <= S_RUN;
                        end else begin
                            // non-DENSE: no plan, done no earlier than 3 cycles
                            delay_q <= 8'd2 + (mode ? {4'd0, rnd_q[11:8]} : 8'd0);
                            st_q    <= S_POST;
                        end
                    end
                end
                S_PRE: begin
                    if (delay_q <= 8'd1) begin
                        if (is_dense) begin
                            st_q <= S_RUN;
                        end else begin
                            delay_q <= 8'd2 + (mode ? {4'd0, rnd_q[11:8]} : 8'd0);
                            st_q    <= S_POST;
                        end
                    end else begin
                        delay_q <= delay_q - 8'd1;
                    end
                end
                S_RUN: begin
                    if (plan_valid && plan_ready) begin
                        if (plan_cnt < LOGMAX) plan_log[plan_cnt] <= plan_record;
                        else begin
                            e = e + 1;
                            $display("TB_P10_CONV_PARENT: ERROR [%0s] plan log overflow", NAME);
                        end
                        plan_cnt <= plan_cnt + 32'd1;
                        issue_q  <= issue_q + 16'd1;
                        if (issue_q + 16'd1 < limit)
                            sk_q <= ({1'b0, sk_q} + 7'd1 == kb) ? 6'd0 : sk_q + 6'd1;
                        if (issue_q + 16'd1 == limit) begin
                            dp = mode ? {4'd0, rnd_q[19:16]} : 8'd0;
                            if (dp == 8'd0) st_q <= S_DONE;
                            else begin
                                delay_q <= dp;
                                st_q    <= S_POST;
                            end
                        end
                    end
                end
                S_POST: begin
                    if (delay_q <= 8'd1) st_q <= S_DONE;
                    else delay_q <= delay_q - 8'd1;
                end
                S_DONE: begin
                    done_cnt <= done_cnt + 32'd1;
                    st_q     <= S_IDLE;
                end
                default: st_q <= S_IDLE;
            endcase
            if (e != 0) err_cnt <= err_cnt + e;
        end
    end
endmodule

// ----------------------------------------------------------------------------
// per-cycle protocol checker on one parent's child-side outputs
// ----------------------------------------------------------------------------
module tb_eits_p10_conv_parent_chk #(
    parameter [8*8-1:0] NAME   = "chk",
    parameter integer   IS_DUT = 0
) (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          en,             // 0 while an expected-reject control runs
    input  wire          cmd_valid,
    input  wire          cmd_ready,
    input  wire [3311:0] cmd_record,
    input  wire          registry_valid,
    input  wire          plan_valid,
    input  wire          plan_ready,
    input  wire [284:0]  plan_record,
    input  wire          plan_certified,
    input  wire [3311:0] exp_cmd,
    input  wire          setup_ready,
    input  wire          release_ready,
    input  wire          command_accepted,
    output reg  [31:0]   chk_cnt,
    output reg  [31:0]   err_cnt
);
    reg          pv_q, pp_q;
    reg [3311:0] pcmd_q;
    reg [284:0]  pplan_q;
    integer e;
    always @(posedge clk) begin
        if (!rst_n) begin
            pv_q <= 1'b0; pp_q <= 1'b0;
            chk_cnt <= 32'd0; err_cnt <= 32'd0;
        end else if (!en) begin
            pv_q <= 1'b0; pp_q <= 1'b0;
        end else begin
            e = 0;
            chk_cnt <= chk_cnt + 32'd6;
            // stability while the child stalls
            if (pv_q && !(cmd_valid && cmd_record === pcmd_q)) begin
                e = e + 1;
                if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] conv_cmd_valid/record changed while stalled", NAME);
            end
            if (pp_q && !(plan_valid && plan_record === pplan_q)) begin
                e = e + 1;
                if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] conv_plan_valid/record changed while stalled", NAME);
            end
            pv_q    <= cmd_valid && !cmd_ready;
            pcmd_q  <= cmd_record;
            pp_q    <= plan_valid && !plan_ready;
            pplan_q <= plan_record;
            if (plan_certified !== plan_valid) begin
                e = e + 1;
                if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] conv_plan_certified != conv_plan_valid", NAME);
            end
            if (plan_valid && !registry_valid) begin
                e = e + 1;
                if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] conv_plan_valid without registry", NAME);
            end
            if (cmd_valid && plan_valid) begin
                e = e + 1;
                if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] conv_cmd_valid together with conv_plan_valid", NAME);
            end
            if (cmd_valid && cmd_record !== exp_cmd) begin
                e = e + 1;
                if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] conv_cmd_record != presented command", NAME);
            end
            if (IS_DUT != 0) begin
                chk_cnt <= chk_cnt + 32'd4;
                if (setup_ready !== !registry_valid) begin
                    e = e + 1;
                    if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] setup_ready != !registry_valid", NAME);
                end
                if (release_ready && (!command_accepted || cmd_valid || plan_valid)) begin
                    e = e + 1;
                    if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] release_ready before the command completed", NAME);
                end
                if (cmd_valid && command_accepted) begin
                    e = e + 1;
                    if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] command_accepted while conv_cmd_valid", NAME);
                end
                if (plan_valid && !command_accepted) begin
                    e = e + 1;
                    if (err_cnt < 40) $display("TB_P10_CONV_PARENT: ERROR [%0s] conv_plan_valid before command_accepted", NAME);
                end
            end
            if (e != 0) err_cnt <= err_cnt + e;
        end
    end
endmodule

// ----------------------------------------------------------------------------
// setup/proof/release driver
//   CANON=1: canonical protocol (setup_valid held until setup_ready, proof
//            held until the release handshake, release when release_ready)
//   CANON=0: compact parent as the engine uses it (one-cycle setup+proof pulse
//            while setup_ready, inputs scribbled right after the latch edge)
// ----------------------------------------------------------------------------
module tb_eits_p10_conv_parent_drv #(
    parameter integer CANON = 0
) (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          start,
    input  wire          hold_release,
    input  wire [3311:0] case_cmd,
    input  wire [2548:0] case_proof,
    input  wire          setup_ready,
    input  wire          release_ready,
    output reg           setup_valid,
    output reg  [3311:0] setup_command,
    output reg           proof_valid,
    output reg  [2548:0] proof_record,
    output reg           release_valid,
    output wire [2586:0] release_record,
    output reg           fin,
    output reg           busy
);
    localparam [2:0] D_IDLE = 3'd0, D_WSETUP = 3'd1, D_SETUP = 3'd2,
                     D_WREL = 3'd3;
    reg [2:0] st_q;

    assign release_record = {6'h3F, 32'd0, case_proof};

    always @(posedge clk) begin
        if (!rst_n) begin
            st_q          <= D_IDLE;
            setup_valid   <= 1'b0;
            proof_valid   <= 1'b0;
            release_valid <= 1'b0;
            setup_command <= 3312'd0;
            proof_record  <= 2549'd0;
            fin           <= 1'b0;
            busy          <= 1'b0;
        end else begin
            case (st_q)
                D_IDLE: begin
                    if (start) begin
                        setup_command <= case_cmd;
                        proof_record  <= case_proof;
                        fin           <= 1'b0;
                        busy          <= 1'b1;
                        st_q          <= D_WSETUP;
                    end
                end
                D_WSETUP: begin
                    if (CANON != 0 || setup_ready) begin
                        setup_valid <= 1'b1;
                        proof_valid <= 1'b1;
                        st_q        <= D_SETUP;
                    end
                end
                D_SETUP: begin
                    if (CANON != 0) begin
                        if (setup_valid && setup_ready) begin
                            setup_valid <= 1'b0;
                            st_q        <= D_WREL;
                        end
                    end else begin
                        setup_valid   <= 1'b0;
                        proof_valid   <= 1'b0;
                        setup_command <= ~case_cmd;
                        proof_record  <= ~case_proof;
                        st_q          <= D_WREL;
                    end
                end
                D_WREL: begin
                    if (release_valid && release_ready) begin
                        release_valid <= 1'b0;
                        proof_valid   <= 1'b0;
                        fin           <= 1'b1;
                        busy          <= 1'b0;
                        st_q          <= D_IDLE;
                    end else if (!hold_release && release_ready && !release_valid) begin
                        release_valid <= 1'b1;
                    end
                end
                default: st_q <= D_IDLE;
            endcase
        end
    end
endmodule

// ----------------------------------------------------------------------------
// top
// ----------------------------------------------------------------------------
module tb_eits_p10_conv_parent;

    localparam integer CW      = 3312;
    localparam integer PW      = 2549;
    localparam integer PAIR_W  = CW + PW;
    localparam integer LOGMAX  = 2048;
    localparam integer MAXNODE = 256;
    localparam integer NCLASS  = 7;   // DENSE, DENSE_S1, DW, STEM, OCR, HEAD, NULL_CONV templates

    reg clk;
    reg rst_n;
    initial clk = 1'b0;
    always #5 clk = ~clk;

    integer checks;
    integer errors;
    integer verbose;
    integer trace;

    // ------------------------------------------------------------------
    // shared stimulus
    // ------------------------------------------------------------------
    reg  [CW-1:0] case_cmd;
    reg  [PW-1:0] case_proof;
    reg           start_can, start_dut;
    reg           hold_rel_can, hold_rel_dut;
    reg           snk_mode;
    reg  [31:0]   snk_seed;
    reg           snk_clr;
    reg           chk_en;

    // ------------------------------------------------------------------
    // dynamic records the top would drive from the stores/hub (canonical only)
    // ------------------------------------------------------------------
    function [135:0] f_pool_status;
        input [CW-1:0] c;
        reg [63:0] gen;
        begin
            gen = c[1827:1764];
            f_pool_status = {gen, gen, 8'hF3};
        end
    endfunction

    function [142:0] f_weight_binding;
        input [CW-1:0] c;
        begin
            f_weight_binding = {c[1639:1576], c[1713:1704], 1'b1, c[1703:1672],
                                c[1671:1640], 1'b1, 3'd3};
        end
    endfunction

    function [532:0] f_output_binding;
        input [CW-1:0] c;
        begin
            f_output_binding = {c[2555:2221], c[2220:2189], c[2188:2157],
                                c[63:0], c[2156:2093], 4'd2, 2'd2};
        end
    endfunction

    // ------------------------------------------------------------------
    // canonical environment
    // ------------------------------------------------------------------
    wire          can_setup_valid, can_proof_valid, can_release_valid;
    wire [CW-1:0] can_setup_command;
    wire [PW-1:0] can_proof_record;
    wire [2586:0] can_release_record;
    wire          can_fin, can_busy;
    wire          can_setup_ready, can_cmd_valid, can_registry, can_plan_valid;
    wire          can_certified, can_release_ready, can_accepted;
    wire [CW-1:0] can_cmd_record;
    wire [284:0]  can_plan_record;
    wire          can_cmd_ready, can_plan_ready, can_done_valid;
    wire [148:0]  can_done_record;
    wire [CW-1:0] can_retained;
    wire          can_obs_W, can_obs_O, can_sticky;
    wire [31:0]   can_cmd_cnt, can_plan_cnt, can_done_cnt, can_chk, can_err;
    wire [CW-1:0] can_cmd_seen;
    wire [31:0]   can_stall_cmd, can_stall_plan;
    wire [31:0]   can_pchk, can_perr;

    tb_eits_p10_conv_parent_drv #(.CANON(1)) u_drv_can (
        .clk(clk), .rst_n(rst_n), .start(start_can),
        .hold_release(hold_rel_can),
        .case_cmd(case_cmd), .case_proof(case_proof),
        .setup_ready(can_setup_ready), .release_ready(can_release_ready),
        .setup_valid(can_setup_valid), .setup_command(can_setup_command),
        .proof_valid(can_proof_valid), .proof_record(can_proof_record),
        .release_valid(can_release_valid), .release_record(can_release_record),
        .fin(can_fin), .busy(can_busy)
    );

    eits_conv_parent_adapter u_can (
        .clk(clk), .rst_n(rst_n),
        .guard_failed(1'b0), .guard_kill(1'b0),
        .setup_valid(can_setup_valid), .setup_command(can_setup_command),
        .proof_valid(can_proof_valid), .proof_record(can_proof_record),
        .conv_cmd_ready(can_cmd_ready), .conv_candidate_cmd_ready(can_cmd_ready),
        .conv_retained_command(can_retained),
        .conv_plan_ready(can_plan_ready), .conv_candidate_plan_ready(can_plan_ready),
        .conv_done_valid(can_done_valid), .conv_candidate_done_valid(can_done_valid),
        .conv_done_ready(1'b1), .conv_done_record(can_done_record),
        .parent_source_status(f_pool_status(can_setup_command)),
        .parent_weight_bind(f_weight_binding(can_setup_command)),
        .parent_output_bind(f_output_binding(can_setup_command)),
        .parent_weight_read_reserved(1'b1), .parent_output_fill_reserved(1'b1),
        .parent_numeric_registry_verified(1'b1), .parent_numeric_quiescent(1'b1),
        .parent_hub_empty_raw(1'b1), .parent_weight_read_idle_raw(1'b1),
        .release_valid(can_release_valid), .release_record(can_release_record),
        .setup_ready(can_setup_ready), .candidate_setup_ready(),
        .conv_cmd_valid(can_cmd_valid), .conv_cmd_record(can_cmd_record),
        .conv_cmd_registry_valid(can_registry),
        .conv_plan_valid(can_plan_valid), .conv_plan_record(can_plan_record),
        .conv_plan_certified(can_certified),
        .release_ready(can_release_ready), .candidate_release_ready(),
        .retained_publication_valid(), .command_accepted(can_accepted),
        .retained_proof(), .adapter_phase(), .plan_exhausted(), .plan_index(),
        .obs_W(can_obs_W), .obs_O(can_obs_O), .obs_local_sticky(can_sticky),
        .obs_current_code(), .obs_record_origin(), .obs_record_available(),
        .obs_transaction_tag(), .obs_context_tag(), .obs_source_tag(),
        .obs_destination_tag(), .obs_lane_error(), .observed_command(),
        .observed_proof(), .observed_release(), .observed_parent_bindings(),
        .observed_done(), .observed_extension_available(),
        .observed_reference_bundle(), .observed_reference_available(),
        .observed_reference_valid()
    );

    tb_eits_p10_conv_parent_sink #(.NAME("canon"), .LOGMAX(LOGMAX)) u_snk_can (
        .clk(clk), .rst_n(rst_n), .clr(snk_clr), .mode(snk_mode), .seed(snk_seed),
        .cmd_valid(can_cmd_valid), .cmd_record(can_cmd_record),
        .registry_valid(can_registry),
        .plan_valid(can_plan_valid), .plan_record(can_plan_record),
        .plan_certified(can_certified),
        .cmd_ready(can_cmd_ready), .plan_ready(can_plan_ready),
        .done_valid(can_done_valid), .done_record(can_done_record),
        .retained_command(can_retained),
        .cmd_cnt(can_cmd_cnt), .plan_cnt(can_plan_cnt), .done_cnt(can_done_cnt),
        .chk_cnt(can_chk), .err_cnt(can_err), .cmd_seen(can_cmd_seen),
        .stall_cmd(can_stall_cmd), .stall_plan(can_stall_plan)
    );

    tb_eits_p10_conv_parent_chk #(.NAME("canon"), .IS_DUT(0)) u_chk_can (
        .clk(clk), .rst_n(rst_n), .en(chk_en),
        .cmd_valid(can_cmd_valid), .cmd_ready(can_cmd_ready),
        .cmd_record(can_cmd_record), .registry_valid(can_registry),
        .plan_valid(can_plan_valid), .plan_ready(can_plan_ready),
        .plan_record(can_plan_record), .plan_certified(can_certified),
        .exp_cmd(case_cmd),
        .setup_ready(can_setup_ready), .release_ready(can_release_ready),
        .command_accepted(can_accepted),
        .chk_cnt(can_pchk), .err_cnt(can_perr)
    );

    // ------------------------------------------------------------------
    // device under test environment
    // ------------------------------------------------------------------
    wire          drv_dut_setup_valid, drv_dut_proof_valid;
    wire [CW-1:0] drv_dut_setup_command;
    wire [PW-1:0] drv_dut_proof_record;
    wire          dut_release_valid;
    wire [2586:0] dut_release_record;
    wire          dut_fin, dut_busy;
    wire          dut_setup_ready, dut_cmd_valid, dut_registry, dut_plan_valid;
    wire          dut_certified, dut_release_ready, dut_accepted, dut_fault;
    wire [CW-1:0] dut_cmd_record;
    wire [284:0]  dut_plan_record;
    wire          dut_cmd_ready, dut_plan_ready, dut_done_valid;
    wire [148:0]  dut_done_record;
    wire [CW-1:0] dut_retained;
    wire [31:0]   dut_cmd_cnt, dut_plan_cnt, dut_done_cnt, dut_chk, dut_err;
    wire [CW-1:0] dut_cmd_seen;
    wire [31:0]   dut_stall_cmd, dut_stall_plan;
    wire [31:0]   dut_pchk, dut_perr;

    // directed-test override of the DUT setup/proof inputs
    reg           dir_en;
    reg           dir_setup_valid, dir_proof_valid;
    wire          dut_setup_valid = dir_en ? dir_setup_valid : drv_dut_setup_valid;
    wire          dut_proof_valid = dir_en ? dir_proof_valid : drv_dut_proof_valid;

    // What the DUT sees on proof_record.  The reduced parent must not read the
    // proof (IF-A S3.3 / S9 A-REL: the engine ties par_proof_valid to 1 and
    // presents no proof), so run_pass rotates the DUT through three modes:
    //   0 the real proof, scribbled after the latch edge by the driver (legacy)
    //   1 all zero          2 all X
    // A DUT that reads any proof bit produces a wrong or unknown plan record.
    reg  [1:0]    proof_mode;
    wire [PW-1:0] dut_proof_in = (proof_mode == 2'd1) ? {PW{1'b0}} :
                                 (proof_mode == 2'd2) ? {PW{1'bx}} :
                                                        drv_dut_proof_record;

    tb_eits_p10_conv_parent_drv #(.CANON(0)) u_drv_dut (
        .clk(clk), .rst_n(rst_n), .start(start_dut),
        .hold_release(hold_rel_dut),
        .case_cmd(case_cmd), .case_proof(case_proof),
        .setup_ready(dut_setup_ready), .release_ready(dut_release_ready),
        .setup_valid(drv_dut_setup_valid), .setup_command(drv_dut_setup_command),
        .proof_valid(drv_dut_proof_valid), .proof_record(drv_dut_proof_record),
        .release_valid(dut_release_valid), .release_record(dut_release_record),
        .fin(dut_fin), .busy(dut_busy)
    );

    eits_p10_conv_parent u_dut (
        .clk(clk), .rst_n(rst_n),
        .setup_valid(dut_setup_valid), .setup_command(drv_dut_setup_command),
        .proof_valid(dut_proof_valid), .proof_record(dut_proof_in),
        .conv_cmd_ready(dut_cmd_ready), .conv_plan_ready(dut_plan_ready),
        .conv_done_valid(dut_done_valid),
        .release_valid(dut_release_valid),
        .setup_ready(dut_setup_ready), .conv_cmd_valid(dut_cmd_valid),
        .conv_cmd_record(dut_cmd_record), .conv_cmd_registry_valid(dut_registry),
        .conv_plan_valid(dut_plan_valid), .conv_plan_record(dut_plan_record),
        .conv_plan_certified(dut_certified),
        .release_ready(dut_release_ready), .command_accepted(dut_accepted),
        .fault(dut_fault)
    );

    tb_eits_p10_conv_parent_sink #(.NAME("dut"), .LOGMAX(LOGMAX)) u_snk_dut (
        .clk(clk), .rst_n(rst_n), .clr(snk_clr), .mode(snk_mode), .seed(snk_seed),
        .cmd_valid(dut_cmd_valid), .cmd_record(dut_cmd_record),
        .registry_valid(dut_registry),
        .plan_valid(dut_plan_valid), .plan_record(dut_plan_record),
        .plan_certified(dut_certified),
        .cmd_ready(dut_cmd_ready), .plan_ready(dut_plan_ready),
        .done_valid(dut_done_valid), .done_record(dut_done_record),
        .retained_command(dut_retained),
        .cmd_cnt(dut_cmd_cnt), .plan_cnt(dut_plan_cnt), .done_cnt(dut_done_cnt),
        .chk_cnt(dut_chk), .err_cnt(dut_err), .cmd_seen(dut_cmd_seen),
        .stall_cmd(dut_stall_cmd), .stall_plan(dut_stall_plan)
    );

    tb_eits_p10_conv_parent_chk #(.NAME("dut"), .IS_DUT(1)) u_chk_dut (
        .clk(clk), .rst_n(rst_n), .en(chk_en),
        .cmd_valid(dut_cmd_valid), .cmd_ready(dut_cmd_ready),
        .cmd_record(dut_cmd_record), .registry_valid(dut_registry),
        .plan_valid(dut_plan_valid), .plan_ready(dut_plan_ready),
        .plan_record(dut_plan_record), .plan_certified(dut_certified),
        .exp_cmd(case_cmd),
        .setup_ready(dut_setup_ready), .release_ready(dut_release_ready),
        .command_accepted(dut_accepted),
        .chk_cnt(dut_pchk), .err_cnt(dut_perr)
    );

    // canonical must never reject a case
    reg can_rejected;
    always @(posedge clk) begin
        if (!rst_n || snk_clr) can_rejected <= 1'b0;
        else if (can_obs_W || can_obs_O || can_sticky) can_rejected <= 1'b1;
    end

    // ------------------------------------------------------------------
    // protocol suite (HS): a second DUT instance under random legal and
    // illegal stimulus, compared in EVERY cycle with a behavioural model of the
    // documented protocol (header of eits_p10_conv_parent, INTERFACE 5.1, RTL
    // Plan F9, IF-A S1.5 W12/W14).  The model knows five phases:
    //   IDLE  setup_valid && proof_valid latches the bus command; setup_valid
    //         without proof_valid raises the sticky fault; proof alone is ignored
    //   CMD   -> PLAN on conv_cmd_ready
    //   PLAN  non-DENSE: DONE in the next cycle; DENSE: pixels*K records, one per
    //         conv_plan_valid && conv_plan_ready, then DONE
    //   DONE  -> RET on conv_done_valid
    //   RET   -> IDLE on release_valid
    // Every other event is ignored without a fault: setup/proof while busy
    // (valid before ready is legal valid/ready behaviour, a held valid is taken
    // when the parent is idle again), done/release/ready out of phase, a reset
    // in any phase.  The fault is cleared only by reset.  The proof_record bus
    // carries zero, random data or X: the parent must ignore it.
    // ------------------------------------------------------------------
    reg           hs_rst_n;
    reg           hs_setup_valid, hs_proof_valid, hs_cmd_ready, hs_plan_ready;
    reg           hs_done_valid, hs_release_valid;
    reg  [CW-1:0] hs_setup_command;
    reg  [PW-1:0] hs_proof_record;
    wire          hs_setup_ready, hs_cmd_valid, hs_registry, hs_plan_valid, hs_certified;
    wire          hs_release_ready, hs_accepted, hs_fault;
    wire [CW-1:0] hs_cmd_record;
    wire [284:0]  hs_plan_record;

    eits_p10_conv_parent u_dut_hs (
        .clk(clk), .rst_n(hs_rst_n),
        .setup_valid(hs_setup_valid), .setup_command(hs_setup_command),
        .proof_valid(hs_proof_valid), .proof_record(hs_proof_record),
        .conv_cmd_ready(hs_cmd_ready), .conv_plan_ready(hs_plan_ready),
        .conv_done_valid(hs_done_valid),
        .release_valid(hs_release_valid),
        .setup_ready(hs_setup_ready), .conv_cmd_valid(hs_cmd_valid),
        .conv_cmd_record(hs_cmd_record), .conv_cmd_registry_valid(hs_registry),
        .conv_plan_valid(hs_plan_valid), .conv_plan_record(hs_plan_record),
        .conv_plan_certified(hs_certified),
        .release_ready(hs_release_ready), .command_accepted(hs_accepted),
        .fault(hs_fault)
    );

    localparam [2:0] M_IDLE = 3'd0, M_CMD = 3'd1, M_PLAN = 3'd2, M_DONE = 3'd3, M_RET = 3'd4;
    // coverage ids of the protocol suite
    localparam integer HC_LATCH = 0, HC_COMPLETE = 1,
                       HC_SV_CMD = 2, HC_SV_PLAN = 3, HC_SV_DONE = 4, HC_SV_RET = 5,
                       HC_DN_IDLE = 6, HC_DN_CMD = 7, HC_DN_PLAND = 8, HC_DN_PLANN = 9, HC_DN_RET = 10,
                       HC_RL_IDLE = 11, HC_RL_CMD = 12, HC_RL_PLAN = 13, HC_RL_DONE = 14,
                       HC_CR_OFF = 15, HC_PR_OFF = 16,
                       HC_RST_IDLE = 17, HC_RST_CMD = 18, HC_RST_PLAN = 19, HC_RST_DONE = 20, HC_RST_RET = 21,
                       HC_FAULT_SET = 22, HC_LATCH_FAULT = 23, HC_SV_NOPV = 24, HC_PV_ONLY = 25,
                       HC_NOND = 26, HC_S1 = 27, HC_K1 = 28,          // HC_K1 .. HC_K1+7: K = 1..8
                       HC_XPROOF = 36, HC_PLAN_REC = 37, HC_BACK2BACK = 38, HC_DN_LAST = 39,
                       HC_SV_RET_REL = 40, HC_DN_RELV = 41, HC_N = 48;
    reg           hs_on, hs_seen_rst;
    reg           hs_proof_is_x;               // the proof bus is driven X this cycle (2-state simulators: 0)
    reg  [2:0]    m_ph;
    reg           m_fault, m_dense;
    reg  [CW-1:0] m_cmd;
    integer       m_idx, m_total;
    integer       hs_checks, hs_errors, hs_cycles;
    integer       hs_cov [0:HC_N-1];
    reg           hs_prev_complete;
    reg [284:0]   hs_exp_rec;
    reg           hs_exp_pv;
    integer       hs_ki;

    task hs_chk;
        input            cond;
        input [8*20-1:0] what;
        begin
            hs_checks = hs_checks + 1;
            if (!cond) begin
                hs_errors = hs_errors + 1;
                if (hs_errors <= 30)
                    $display("TB_P10_CONV_PARENT: ERROR [hs] cycle %0d model phase %0d: %0s",
                             hs_cycles, m_ph, what);
            end
        end
    endtask

    always @(posedge clk) begin
        if (hs_on) begin
            if (hs_seen_rst) begin
                hs_cycles = hs_cycles + 1;
                hs_exp_pv = (m_ph == M_PLAN) && m_dense;
                hs_chk(hs_setup_ready   === (m_ph == M_IDLE),                                   "setup_ready");
                hs_chk(hs_cmd_valid     === (m_ph == M_CMD),                                    "conv_cmd_valid");
                hs_chk(hs_registry      === (m_ph != M_IDLE),                                   "registry_valid");
                hs_chk(hs_plan_valid    === hs_exp_pv,                                          "conv_plan_valid");
                hs_chk(hs_certified     === hs_exp_pv,                                          "conv_plan_certified");
                hs_chk(hs_release_ready === (m_ph == M_RET),                                    "release_ready");
                hs_chk(hs_accepted      === (m_ph == M_PLAN || m_ph == M_DONE || m_ph == M_RET), "command_accepted");
                hs_chk(hs_fault         === m_fault,                                            "fault");
                if (m_ph != M_IDLE)
                    hs_chk(hs_cmd_record === m_cmd,                                             "conv_cmd_record");
                if (hs_exp_pv) begin
                    hs_exp_rec = f_spec_plan_c(m_cmd, m_idx);
                    hs_chk(hs_plan_record === hs_exp_rec,                                       "conv_plan_record");
                    hs_cov[HC_PLAN_REC] = hs_cov[HC_PLAN_REC] + 1;
                end
                // ---- coverage of the stimulus (pre-edge phase)
                if (hs_setup_valid && hs_proof_valid) begin
                    if (m_ph == M_CMD)  hs_cov[HC_SV_CMD]  = hs_cov[HC_SV_CMD] + 1;
                    if (m_ph == M_PLAN) hs_cov[HC_SV_PLAN] = hs_cov[HC_SV_PLAN] + 1;
                    if (m_ph == M_DONE) hs_cov[HC_SV_DONE] = hs_cov[HC_SV_DONE] + 1;
                    if (m_ph == M_RET)  hs_cov[HC_SV_RET]  = hs_cov[HC_SV_RET] + 1;
                    if (m_ph == M_RET && hs_release_valid) hs_cov[HC_SV_RET_REL] = hs_cov[HC_SV_RET_REL] + 1;
                    if (m_ph == M_IDLE && hs_prev_complete) hs_cov[HC_BACK2BACK] = hs_cov[HC_BACK2BACK] + 1;
                end
                if (hs_done_valid) begin
                    if (m_ph == M_IDLE) hs_cov[HC_DN_IDLE] = hs_cov[HC_DN_IDLE] + 1;
                    if (m_ph == M_CMD)  hs_cov[HC_DN_CMD]  = hs_cov[HC_DN_CMD] + 1;
                    if (m_ph == M_PLAN && m_dense)  hs_cov[HC_DN_PLAND] = hs_cov[HC_DN_PLAND] + 1;
                    if (m_ph == M_PLAN && !m_dense) hs_cov[HC_DN_PLANN] = hs_cov[HC_DN_PLANN] + 1;
                    if (m_ph == M_RET)  hs_cov[HC_DN_RET]  = hs_cov[HC_DN_RET] + 1;
                    if (m_ph == M_PLAN && m_dense && hs_plan_ready && (m_idx + 1 == m_total))
                        hs_cov[HC_DN_LAST] = hs_cov[HC_DN_LAST] + 1;
                    if (m_ph == M_DONE && hs_release_valid) hs_cov[HC_DN_RELV] = hs_cov[HC_DN_RELV] + 1;
                end
                if (hs_release_valid) begin
                    if (m_ph == M_IDLE) hs_cov[HC_RL_IDLE] = hs_cov[HC_RL_IDLE] + 1;
                    if (m_ph == M_CMD)  hs_cov[HC_RL_CMD]  = hs_cov[HC_RL_CMD] + 1;
                    if (m_ph == M_PLAN) hs_cov[HC_RL_PLAN] = hs_cov[HC_RL_PLAN] + 1;
                    if (m_ph == M_DONE) hs_cov[HC_RL_DONE] = hs_cov[HC_RL_DONE] + 1;
                end
                if (hs_cmd_ready && m_ph != M_CMD) hs_cov[HC_CR_OFF] = hs_cov[HC_CR_OFF] + 1;
                if (hs_plan_ready && !(m_ph == M_PLAN && m_dense)) hs_cov[HC_PR_OFF] = hs_cov[HC_PR_OFF] + 1;
                if (m_ph == M_IDLE && hs_setup_valid && !hs_proof_valid) hs_cov[HC_SV_NOPV] = hs_cov[HC_SV_NOPV] + 1;
                if (m_ph == M_IDLE && !hs_setup_valid && hs_proof_valid) hs_cov[HC_PV_ONLY] = hs_cov[HC_PV_ONLY] + 1;
                if (hs_proof_is_x) hs_cov[HC_XPROOF] = hs_cov[HC_XPROOF] + 1;
                if (!hs_rst_n) begin
                    if (m_ph == M_IDLE) hs_cov[HC_RST_IDLE] = hs_cov[HC_RST_IDLE] + 1;
                    if (m_ph == M_CMD)  hs_cov[HC_RST_CMD]  = hs_cov[HC_RST_CMD] + 1;
                    if (m_ph == M_PLAN) hs_cov[HC_RST_PLAN] = hs_cov[HC_RST_PLAN] + 1;
                    if (m_ph == M_DONE) hs_cov[HC_RST_DONE] = hs_cov[HC_RST_DONE] + 1;
                    if (m_ph == M_RET)  hs_cov[HC_RST_RET]  = hs_cov[HC_RST_RET] + 1;
                end
            end
            // ---- the model: next state
            hs_prev_complete = 1'b0;
            if (!hs_rst_n) begin
                m_ph = M_IDLE; m_fault = 1'b0; m_dense = 1'b0; m_idx = 0; m_total = 0;
                m_cmd = {CW{1'b0}};
            end else begin
                case (m_ph)
                    M_IDLE: begin
                        if (hs_setup_valid && !hs_proof_valid) begin
                            if (!m_fault) hs_cov[HC_FAULT_SET] = hs_cov[HC_FAULT_SET] + 1;
                            m_fault = 1'b1;
                        end
                        if (hs_setup_valid && hs_proof_valid) begin
                            hs_chk((^hs_setup_command) !== 1'bx, "known command at latch");
                            m_cmd   = hs_setup_command;
                            m_dense = (hs_setup_command[1861:1860] == 2'd0);
                            m_idx   = 0;
                            m_total = m_dense ? (hs_setup_command[2404:2389] * hs_setup_command[2420:2405] *
                                                 hs_setup_command[1746:1740]) : 0;
                            m_ph    = M_CMD;
                            hs_cov[HC_LATCH] = hs_cov[HC_LATCH] + 1;
                            if (m_fault) hs_cov[HC_LATCH_FAULT] = hs_cov[HC_LATCH_FAULT] + 1;
                            if (!m_dense) hs_cov[HC_NOND] = hs_cov[HC_NOND] + 1;
                            else begin
                                if (m_cmd[1898]) hs_cov[HC_S1] = hs_cov[HC_S1] + 1;
                                hs_ki = m_cmd[1746:1740];
                                if (hs_ki >= 1 && hs_ki <= 8) hs_cov[HC_K1 + hs_ki - 1] = hs_cov[HC_K1 + hs_ki - 1] + 1;
                            end
                        end
                    end
                    M_CMD: if (hs_cmd_ready) m_ph = M_PLAN;
                    M_PLAN: begin
                        if (!m_dense) m_ph = M_DONE;
                        else if (hs_plan_ready) begin
                            m_idx = m_idx + 1;
                            if (m_idx == m_total) m_ph = M_DONE;
                        end
                    end
                    M_DONE: if (hs_done_valid) m_ph = M_RET;
                    M_RET: if (hs_release_valid) begin
                        m_ph = M_IDLE;
                        hs_prev_complete = 1'b1;
                        hs_cov[HC_COMPLETE] = hs_cov[HC_COMPLETE] + 1;
                    end
                    default: m_ph = M_IDLE;
                endcase
            end
            if (!hs_rst_n) hs_seen_rst = 1'b1;
        end
    end

    // ------------------------------------------------------------------
    // bundle access (header driven)
    // ------------------------------------------------------------------
    reg [255:0] beats [0:8191];
    reg [8*512-1:0] vecdir;
    reg [8*600-1:0] bundle_path;
    integer nodes;
    integer total_bytes;
    integer sec_off [0:5];
    integer sec_len [0:5];
    integer sec_stride [0:5];

    function [7:0] bbyte;
        input integer addr;
        reg [255:0] w;
        begin
            w = beats[addr >> 5];
            bbyte = w[8*(addr & 31) +: 8];
        end
    endfunction

    function [31:0] bu32;
        input integer addr;
        begin
            bu32 = {bbyte(addr + 3), bbyte(addr + 2), bbyte(addr + 1), bbyte(addr)};
        end
    endfunction

    function [15:0] bu16;
        input integer addr;
        begin
            bu16 = {bbyte(addr + 1), bbyte(addr)};
        end
    endfunction

    function [CW-1:0] f_fetch_cmd;
        input integer node;
        integer i, base;
        reg [CW-1:0] v;
        begin
            base = sec_off[0] + node * sec_stride[0];
            v = {CW{1'b0}};
            for (i = 0; i < CW / 8; i = i + 1)
                v[8*i +: 8] = bbyte(base + i);
            f_fetch_cmd = v;
        end
    endfunction

    function [PW-1:0] f_fetch_proof;
        input integer node;
        integer i, base;
        reg [2551:0] v;
        begin
            base = sec_off[1] + node * sec_stride[1];
            v = 2552'd0;
            for (i = 0; i < 319; i = i + 1)
                v[8*i +: 8] = bbyte(base + i);
            f_fetch_proof = v[PW-1:0];
        end
    endfunction

    // META: magic[31:0], node[39:32], op[63:56], profile[71:64], flags[79:72]
    function [7:0] f_meta_byte;
        input integer node;
        input integer idx;
        begin
            f_meta_byte = bbyte(sec_off[5] + node * sec_stride[5] + idx);
        end
    endfunction

    // ------------------------------------------------------------------
    // record patch model (INTEGRATION_ADDENDUM 2.1 / 11, RTL Plan 3.12.4)
    // pair = {proof, cmd}
    // ------------------------------------------------------------------
    function integer f_groups;
        input integer channels;
        begin
            f_groups = (channels + 11) / 12;
        end
    endfunction

    // tile geometry: descriptor tile_h/tile_w/y/x/pixels and the source patch
    // fields of the proof (patch size, words, plane, source words, origin)
    function [PAIR_W-1:0] f_patch_tile;
        input [PAIR_W-1:0] pair;
        input integer th;
        input integer tw;
        input integer y;
        input integer x;
        reg [CW-1:0] c;
        reg [PW-1:0] p;
        integer lay, kh, kw, sh, sw, pt, pl, mat, ph, pwid, wr, plane, srcw, oy, ox, pix;
        begin
            c = pair[CW-1:0];
            p = pair[PAIR_W-1:CW];
            pix = th * tw;
            c[2404:2389] = th;
            c[2420:2405] = tw;
            c[2372:2357] = y;
            c[2388:2373] = x;
            c[2445:2437] = pix;
            lay = p[1680:1678];
            kh = p[1594:1592];
            kw = p[1597:1595];
            sh = p[1599:1598];
            sw = p[1601:1600];
            pt = p[1604:1602];
            pl = p[1610:1608];
            mat = p[1621:1614];
            ph = (th - 1) * sh + kh;
            pwid = (tw - 1) * sw + kw;
            wr = (lay == 1) ? ((pwid + 15) >> 4) : ((pwid + 1) >> 1);
            plane = ph * wr;
            srcw = mat * plane;
            oy = y * sh - pt;
            ox = x * sw - pl;
            p[1686:1681] = ph;
            p[1692:1687] = pwid;
            p[1697:1693] = wr;
            p[1710:1698] = plane;
            p[1727:1711] = srcw;
            p[1744:1728] = srcw;
            p[1661:1646] = oy;
            p[1677:1662] = ox;
            f_patch_tile = {p, c};
        end
    endfunction

    // channel group g: channel_base, lane mask, row base, inactive lane
    // parameters, DW proof base/live
    function [PAIR_W-1:0] f_patch_group;
        input [PAIR_W-1:0] pair;
        input integer g;
        reg [CW-1:0] c;
        reg [PW-1:0] p;
        integer chans, base, live, kb, kind, l;
        reg [11:0] mask;
        begin
            c = pair[CW-1:0];
            p = pair[PAIR_W-1:CW];
            chans = c[2308:2293];
            kb = c[1746:1740];
            kind = c[1861:1860];
            base = 12 * g;
            live = chans - base;
            mask = (live >= 12) ? 12'hFFF : (12'hFFF >> (12 - live));
            c[2324:2309] = base;
            c[2459:2448] = mask;
            c[1723:1714] = g * kb;
            for (l = 0; l < 12; l = l + 1) begin
                if (l >= live) begin
                    c[2556 + 32*l +: 32] = 32'd0;
                    c[2940 + 24*l +: 24] = 24'd0;
                    c[3228 + 6*l +: 6]   = 6'd0;
                    c[3300 + l]          = 1'b0;
                end
            end
            if (kind == 1) begin
                p[1645:1630] = base;
                p[1629:1622] = (live >= 12) ? 12 : live;
            end
            f_patch_group = {p, c};
        end
    endfunction

    // DENSE input channels: cin, K, tail, rows, weight words, source words
    function [PAIR_W-1:0] f_patch_cin;
        input [PAIR_W-1:0] pair;
        input integer cin;
        reg [CW-1:0] c;
        reg [PW-1:0] p;
        integer kb, r, chans, groups, gi, rows, plane, srcw, ww;
        reg [15:0] tail;
        begin
            c = pair[CW-1:0];
            p = pair[PAIR_W-1:CW];
            kb = (cin + 15) >> 4;
            r = cin & 15;
            tail = (r == 0) ? 16'hFFFF : ((16'd1 << r) - 16'd1);
            chans = c[2308:2293];
            groups = f_groups(chans);
            gi = c[2324:2309] / 12;
            rows = groups * kb;
            c[1739:1724] = cin;
            c[1746:1740] = kb;
            c[1762:1747] = tail;
            c[1713:1704] = rows;
            c[1723:1714] = gi * kb;
            plane = p[1710:1698];
            srcw = cin * plane;
            ww = 48 * rows;
            p[1559:1544] = cin;
            p[1621:1614] = cin;
            p[1629:1622] = cin;
            p[2083:2074] = rows;
            p[2100:2084] = ww;
            p[2117:2101] = ww;
            p[1727:1711] = srcw;
            p[1744:1728] = srcw;
            f_patch_cin = {p, c};
        end
    endfunction

    // DENSE packed-S1 flag (command bit 1898 / proof layout 1); the caller
    // re-applies f_patch_tile to refresh words_row/plane/source words
    function [PAIR_W-1:0] f_patch_s1;
        input [PAIR_W-1:0] pair;
        input s1v;
        reg [CW-1:0] c;
        reg [PW-1:0] p;
        begin
            c = pair[CW-1:0];
            p = pair[PAIR_W-1:CW];
            c[1898] = s1v;
            p[1680:1678] = {2'b00, s1v};
            f_patch_s1 = {p, c};
        end
    endfunction

    // OCR edge8 flag (command bit 1897 / proof layout 6 versus 5); the caller
    // re-applies f_patch_tile with tile_w 8 (edge8) or 16
    function [PAIR_W-1:0] f_patch_ocr_edge8;
        input [PAIR_W-1:0] pair;
        input e8;
        reg [CW-1:0] c;
        reg [PW-1:0] p;
        begin
            c = pair[CW-1:0];
            p = pair[PAIR_W-1:CW];
            c[1897] = e8;
            p[1680:1678] = e8 ? 3'd6 : 3'd5;
            f_patch_ocr_edge8 = {p, c};
        end
    endfunction

    // ------------------------------------------------------------------
    // third model: plan record n of a DENSE command from RTL Plan 3.12.4
    // ------------------------------------------------------------------
    function [284:0] f_spec_plan;
        input [CW-1:0] c;
        input [PW-1:0] p;
        input integer n;
        integer kb, tw, k, pix, px, py, wr, plane, pwd, wa, wb;
        reg [15:0] tail;
        reg s1v;
        reg [3:0] sel;
        reg [15:0] ra, rb;
        begin
            kb = c[1746:1740];
            tw = c[2420:2405];
            s1v = c[1898];
            wr = p[1697:1693];
            plane = p[1710:1698];
            k = n % kb;
            pix = n / kb;
            px = pix % tw;
            py = pix / tw;
            tail = (k == kb - 1) ? c[1762:1747] : 16'hFFFF;
            pwd = py * wr + (s1v ? (px >> 4) : (px >> 1));
            wa = 2 * k * plane + pwd;
            wb = wa + plane;
            sel = s1v ? px[3:0] : {3'd0, px[0]};
            ra = wa;
            rb = wb;
            f_spec_plan = {tail, s1v, sel,
                           (|tail[15:8]) ? rb[9:0] : 10'd0,
                           (|tail[7:0])  ? ra[9:0] : 10'd0,
                           (|tail[15:8]) ? rb[11:10] : 2'd0,
                           (|tail[7:0])  ? ra[11:10] : 2'd0,
                           n[15:0], c[1575:1512], c[1827:1764], c[63:0], c[95:64]};
        end
    endfunction

    // ------------------------------------------------------------------
    // fourth model: plan record n of a DENSE command from the COMMAND alone
    // (the reduced parent never sees the proof): plane_words = tile_h *
    // words_row, words_row = ceil(tile_w/2) (S8) or ceil(tile_w/16) (S1), Spec
    // D.12 / RTL Plan 3.12.4, written with integer arithmetic (no incremental
    // pool word)
    // ------------------------------------------------------------------
    function [284:0] f_spec_plan_c;
        input [CW-1:0] c;
        input integer n;
        integer kb, th, tw, k, pix, px, py, wr, plane, pwd, wa, wb;
        reg [15:0] tail;
        reg s1v;
        reg [3:0] sel;
        reg [15:0] ra, rb;
        begin
            kb  = c[1746:1740];
            th  = c[2404:2389];
            tw  = c[2420:2405];
            s1v = c[1898];
            wr  = s1v ? ((tw + 15) / 16) : ((tw + 1) / 2);
            plane = th * wr;
            k   = n % kb;
            pix = n / kb;
            px  = pix % tw;
            py  = pix / tw;
            tail = (k == kb - 1) ? c[1762:1747] : 16'hFFFF;
            pwd = py * wr + (s1v ? (px >> 4) : (px >> 1));
            wa  = 2 * k * plane + pwd;
            wb  = wa + plane;
            sel = s1v ? px[3:0] : {3'd0, px[0]};
            ra  = wa;
            rb  = wb;
            f_spec_plan_c = {tail, s1v, sel,
                             (|tail[15:8]) ? rb[9:0] : 10'd0,
                             (|tail[7:0])  ? ra[9:0] : 10'd0,
                             (|tail[15:8]) ? rb[11:10] : 2'd0,
                             (|tail[7:0])  ? ra[11:10] : 2'd0,
                             n[15:0], c[1575:1512], c[1827:1764], c[63:0], c[95:64]};
        end
    endfunction

    // ------------------------------------------------------------------
    // check helpers
    // ------------------------------------------------------------------
    task check;
        input cond;
        input [8*64-1:0] msg;
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                if (errors <= 60)
                    $display("TB_P10_CONV_PARENT: ERROR %0s", msg);
            end
        end
    endtask

    // coverage requirement of the protocol suite: event class id seen >= minv times
    task hs_need;
        input integer id;
        input integer minv;
        input [8*40-1:0] name;
        begin
            checks = checks + 1;
            if (hs_cov[id] < minv) begin
                errors = errors + 1;
                $display("TB_P10_CONV_PARENT: ERROR hs coverage %0s: %0d < %0d", name, hs_cov[id], minv);
            end
        end
    endtask

    task cmp_field;
        input [8*10-1:0] tag;
        input [8*10-1:0] fname;
        input integer beat;
        input [63:0] got;
        input [63:0] exp;
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                if (errors <= 60)
                    $display("TB_P10_CONV_PARENT: ERROR %0s beat %0d field %0s got %h exp %h",
                             tag, beat, fname, got, exp);
            end
        end
    endtask

    // field by field comparison of two 285-bit plan records
    task cmp_beat;
        input [8*10-1:0] tag;
        input integer beat;
        input [284:0] a;
        input [284:0] b;
        begin
            if (a === b) begin
                checks = checks + 12;
            end else begin
                cmp_field(tag, "plan_base", beat, a[31:0],    b[31:0]);
                cmp_field(tag, "job",       beat, a[95:32],   b[95:32]);
                cmp_field(tag, "generation",beat, a[159:96],  b[159:96]);
                cmp_field(tag, "lease",     beat, a[223:160], b[223:160]);
                cmp_field(tag, "index",     beat, a[239:224], b[239:224]);
                cmp_field(tag, "depth_a",   beat, a[241:240], b[241:240]);
                cmp_field(tag, "depth_b",   beat, a[243:242], b[243:242]);
                cmp_field(tag, "row_a",     beat, a[253:244], b[253:244]);
                cmp_field(tag, "row_b",     beat, a[263:254], b[263:254]);
                cmp_field(tag, "selector",  beat, a[267:264], b[267:264]);
                cmp_field(tag, "s1",        beat, a[268],     b[268]);
                cmp_field(tag, "tail",      beat, a[284:269], b[284:269]);
            end
        end
    endtask

    // ------------------------------------------------------------------
    // per-class statistics
    // ------------------------------------------------------------------
    integer cls_nodes [0:NCLASS-1];
    integer cls_cases [0:NCLASS-1];
    integer cls_beats [0:NCLASS-1];
    integer total_cases, total_beats, total_aborts;
    integer sw_cases;
    integer cov_k [0:8];        // DENSE cases per K
    integer cov_res [0:15];     // DENSE cases per cin mod 16
    integer cov_s1 [0:1];       // DENSE cases per S1 flag
    integer cov_gate_b;         // cases whose last K block has tail[15:8]==0
    integer cov_odd_tw;         // non-S1 cases with odd tile_w
    integer cov_pmode [0:2];    // passes per DUT proof view (real, zero, X)
    integer cov_pix_diff;       // node variants whose pixel count differs from the template
    integer cov_group_var;      // node variants on a non-zero channel group
    integer tmpl_pix;           // template pixel count of the current node (-1: none)

    // ------------------------------------------------------------------
    // run one pass of the current case on both modules and compare
    // ------------------------------------------------------------------
    integer pass_idx;
    integer cur_cls;
    task run_pass;
        input integer mode;
        input [31:0] seed;
        integer t, maxcyc, nb, i, exp_nb, pix, kb;
        reg [CW-1:0] c;
        reg [PW-1:0] p;
        reg [284:0] sp;
        begin
            c = case_cmd;
            p = case_proof;
            kb = c[1746:1740];
            pix = c[2445:2437];
            exp_nb = (c[1861:1860] == 2'd0) ? pix * kb : 0;
            maxcyc = 3000 + 24 * exp_nb;
            // idle gap, clear, start
            snk_mode = mode[0];
            snk_seed = seed;
            // DUT proof view of this pass: rotate real / zero / X over the cases
            proof_mode = (total_cases + mode) % 3;
            cov_pmode[proof_mode] = cov_pmode[proof_mode] + 1;
            @(negedge clk);
            snk_clr = 1'b1;
            @(negedge clk);
            snk_clr = 1'b0;
            start_can = 1'b1;
            start_dut = 1'b1;
            @(negedge clk);
            start_can = 1'b0;
            start_dut = 1'b0;
            t = 0;
            while (!(can_fin && dut_fin) && t < maxcyc) begin
                @(negedge clk);
                t = t + 1;
            end
            if (t >= maxcyc) begin
                errors = errors + 1;
                $display("TB_P10_CONV_PARENT: ERROR timeout case %0d pass %0d (can_fin=%b dut_fin=%b can_beats=%0d dut_beats=%0d exp=%0d)",
                         total_cases, mode, can_fin, dut_fin, can_plan_cnt, dut_plan_cnt, exp_nb);
                // recover with a reset
                rst_n = 1'b0;
                repeat (4) @(negedge clk);
                rst_n = 1'b1;
                repeat (4) @(negedge clk);
            end else begin
                repeat (6) @(negedge clk);
                // ---- handshake events: exactly one accept/done/release each
                check(can_cmd_cnt == 32'd1,  "canon accepted the command exactly once");
                check(dut_cmd_cnt == 32'd1,  "dut accepted the command exactly once");
                check(can_done_cnt == 32'd1, "canon done exactly once");
                check(dut_done_cnt == 32'd1, "dut done exactly once");
                check(!can_rejected,         "canonical parent rejected the case (obs_W/obs_O)");
                check(dut_fault === 1'b0,    "dut fault low");
                check(dut_setup_ready === 1'b1, "dut idle again (setup_ready)");
                check(dut_registry === 1'b0,    "dut registry low after release");
                check(dut_cmd_valid === 1'b0 && dut_plan_valid === 1'b0, "dut idle valids low");
                // ---- command record
                check(can_cmd_seen === c, "canon conv_cmd_record == presented command");
                check(dut_cmd_seen === c, "dut conv_cmd_record == presented command");
                check(dut_cmd_seen === can_cmd_seen, "dut conv_cmd_record == canon conv_cmd_record");
                // ---- plan stream
                check(can_plan_cnt == exp_nb, "canon plan record count == pixels*K");
                check(dut_plan_cnt == exp_nb, "dut plan record count == pixels*K");
                check(dut_plan_cnt == can_plan_cnt, "dut plan record count == canon");
                nb = (dut_plan_cnt < can_plan_cnt) ? dut_plan_cnt : can_plan_cnt;
                if (nb > LOGMAX) nb = LOGMAX;
                for (i = 0; i < nb; i = i + 1) begin
                    cmp_beat("dut/canon", i, u_snk_dut.plan_log[i], u_snk_can.plan_log[i]);
                    sp = f_spec_plan(c, p, i);
                    cmp_beat("canon/spec", i, u_snk_can.plan_log[i], sp);
                    cmp_beat("dut/spec", i, u_snk_dut.plan_log[i], sp);
                end
                if (trace != 0) begin
                    for (i = 0; i < nb && i < 10; i = i + 1)
                        $display("TRACE case %0d pass %0d beat %0d: tail=%h s1=%b sel=%0d rowb=%0d rowa=%0d depb=%0d depa=%0d idx=%0d | canon==dut %b",
                                 total_cases, mode, i,
                                 u_snk_dut.plan_log[i][284:269], u_snk_dut.plan_log[i][268],
                                 u_snk_dut.plan_log[i][267:264], u_snk_dut.plan_log[i][263:254],
                                 u_snk_dut.plan_log[i][253:244], u_snk_dut.plan_log[i][243:242],
                                 u_snk_dut.plan_log[i][241:240], u_snk_dut.plan_log[i][239:224],
                                 (u_snk_dut.plan_log[i] === u_snk_can.plan_log[i]));
                end
                total_beats = total_beats + nb;
                cls_beats[cur_cls] = cls_beats[cur_cls] + nb;
            end
        end
    endtask

    // checker counters restart at reset, so fold before every reset
    integer acc_chk, acc_err;
    task do_reset;
        input integer cycles;
        begin
            acc_chk = acc_chk + can_chk + dut_chk + can_pchk + dut_pchk;
            acc_err = acc_err + can_err + dut_err + can_perr + dut_perr;
            rst_n = 1'b0;
            repeat (cycles) @(negedge clk);
            rst_n = 1'b1;
            repeat (3) @(negedge clk);
        end
    endtask

    // run both passes of a case (current case_cmd/case_proof)
    reg [31:0] case_seed;
    task run_case;
        input integer cls;
        integer tw_i, th_i, wr_i;
        begin
            cur_cls = cls;
            total_cases = total_cases + 1;
            cls_cases[cls] = cls_cases[cls] + 1;
            // The reduced parent derives plane_words from the command (it never
            // reads the proof): the proof of every legal DENSE command must carry
            // exactly th * words_row, words_row = ceil(tw/2) (S8) or ceil(tw/16)
            // (S1) (Spec D.12), otherwise that derivation would be unsound.
            if (case_cmd[1861:1860] == 2'd0) begin
                tw_i = case_cmd[2420:2405];
                th_i = case_cmd[2404:2389];
                wr_i = case_cmd[1898] ? ((tw_i + 15) / 16) : ((tw_i + 1) / 2);
                check(wr_i == case_proof[1697:1693],
                      "command-derived words_row == proof words_row (Spec D.12)");
                check(th_i * wr_i == case_proof[1710:1698],
                      "command-derived plane_words == proof plane_words (Spec D.12)");
            end
            if (tmpl_pix >= 0 && case_cmd[2445:2437] != tmpl_pix) cov_pix_diff = cov_pix_diff + 1;
            if (tmpl_pix >= 0 && case_cmd[2324:2309] != 16'd0) cov_group_var = cov_group_var + 1;
            if (case_cmd[1861:1860] == 2'd0) begin
                cov_k[case_cmd[1746:1740]] = cov_k[case_cmd[1746:1740]] + 1;
                cov_res[case_cmd[1739:1724] & 15] = cov_res[case_cmd[1739:1724] & 15] + 1;
                cov_s1[case_cmd[1898]] = cov_s1[case_cmd[1898]] + 1;
                if (case_cmd[1762:1755] == 8'd0) cov_gate_b = cov_gate_b + 1;
                if (!case_cmd[1898] && case_cmd[2405]) cov_odd_tw = cov_odd_tw + 1;
            end
            if (verbose != 0)
                $display("TB_P10_CONV_PARENT: case %0d class %0d kind %0d K=%0d th=%0d tw=%0d s1=%b",
                         total_cases, cls, case_cmd[1861:1860], case_cmd[1746:1740],
                         case_cmd[2404:2389], case_cmd[2420:2405], case_cmd[1898]);
            run_pass(0, case_seed + total_cases * 32'd7919);
            run_pass(1, case_seed + total_cases * 32'd104729 + 32'd13);
        end
    endtask

    // ------------------------------------------------------------------
    // random numbers for the sweeps
    // ------------------------------------------------------------------
    reg [31:0] rs;
    task rnd;
        output [31:0] r;
        begin
            rs = rs ^ (rs << 13);
            rs = rs ^ (rs >> 17);
            rs = rs ^ (rs << 5);
            r = rs;
        end
    endtask

    // ------------------------------------------------------------------
    // protocol suite: command pool and stimulus
    // ------------------------------------------------------------------
    reg [31:0]   hs_rs;                         // xorshift state of the suite
    integer      hs_pool_n;
    reg [CW-1:0] hs_pool [0:63];
    integer      hs_rcnt, hs_dnh, hs_rlh;       // reset / done-level / release-level hold counters

    task hs_rnd;
        output [31:0] r;
        begin
            hs_rs = hs_rs ^ (hs_rs << 13);
            hs_rs = hs_rs ^ (hs_rs >> 17);
            hs_rs = hs_rs ^ (hs_rs << 5);
            r = hs_rs;
        end
    endtask

    function integer hs_prob;                   // event probability, threshold out of 256
        input [2:0] sel;
        begin
            case (sel)
                3'd0: hs_prob = 8;
                3'd1: hs_prob = 32;
                3'd2: hs_prob = 96;
                3'd3: hs_prob = 160;
                3'd4: hs_prob = 224;
                default: hs_prob = 256;
            endcase
        end
    endfunction

    // pool: two templates of every non-DENSE kind (DW, STEM, OCR), 40 small
    // DENSE tiles (every K 1..8, both S1 values), 12 medium tiles and the
    // largest legal tile (8 x 16, K = 8, 1024 records)
    task hs_build_pool;
        integer j, nn, ndn, node_h, thh, tww, cinh, kk;
        integer cnt_k [0:3];
        integer dn_list [0:MAXNODE-1];
        reg [PAIR_W-1:0] hp;
        reg [CW-1:0] hc;
        reg [31:0] ra, rb;
        begin
            hs_pool_n = 0;
            ndn = 0;
            for (j = 0; j < 4; j = j + 1) cnt_k[j] = 0;
            for (nn = 0; nn < nodes; nn = nn + 1) begin
                if (f_meta_byte(nn, 9) & 8'h01) begin
                    hc = f_fetch_cmd(nn);
                    kk = hc[1861:1860];
                    if (kk == 0) begin
                        dn_list[ndn] = nn;
                        ndn = ndn + 1;
                    end else if (cnt_k[kk] < 2) begin
                        cnt_k[kk] = cnt_k[kk] + 1;
                        hs_pool[hs_pool_n] = hc;
                        hs_pool_n = hs_pool_n + 1;
                    end
                end
            end
            if (ndn == 0) begin
                $display("TB_P10_CONV_PARENT: FAIL no DENSE node in the bundle (protocol suite)");
                $fatal(1, "TB_P10_CONV_PARENT: no DENSE node");
            end
            for (j = 0; j < 40; j = j + 1) begin
                hs_rnd(ra); hs_rnd(rb);
                node_h = dn_list[ra % ndn];
                hp   = {f_fetch_proof(node_h), f_fetch_cmd(node_h)};
                cinh = 16 * (j % 8) + 1 + rb[3:0];          // K = j % 8 + 1
                thh  = 1 + ra[10:8] % 3;
                tww  = 1 + ra[18:16] % 5;
                hp = f_patch_cin(hp, cinh);
                hp = f_patch_s1(hp, rb[8]);
                hp = f_patch_tile(hp, thh, tww, 0, 0);
                hs_pool[hs_pool_n] = hp[CW-1:0];
                hs_pool_n = hs_pool_n + 1;
            end
            for (j = 0; j < 12; j = j + 1) begin
                hs_rnd(ra); hs_rnd(rb);
                node_h = dn_list[ra % ndn];
                hp   = {f_fetch_proof(node_h), f_fetch_cmd(node_h)};
                cinh = 1 + rb[4:0];                         // K = 1 or 2
                thh  = 4 + ra[10:8] % 5;                    // 4..8
                tww  = 9 + ra[18:16] % 8;                   // 9..16
                hp = f_patch_cin(hp, cinh);
                hp = f_patch_s1(hp, rb[8]);
                hp = f_patch_tile(hp, thh, tww, 0, 0);
                hs_pool[hs_pool_n] = hp[CW-1:0];
                hs_pool_n = hs_pool_n + 1;
            end
            hp = {f_fetch_proof(dn_list[0]), f_fetch_cmd(dn_list[0])};
            hp = f_patch_cin(hp, 128);
            hp = f_patch_s1(hp, 1'b0);
            hp = f_patch_tile(hp, 8, 16, 0, 0);
            hs_pool[hs_pool_n] = hp[CW-1:0];
            hs_pool_n = hs_pool_n + 1;
        end
    endtask

    // ncyc cycles of stimulus.  Epochs of 200..999 cycles pick a style:
    //   0 noise   : every input independently random each cycle
    //   1 engine  : setup+proof pulse only while setup_ready, done/release
    //               pulses only in their phase, ready signals random
    //   2 held    : setup+proof held high through the whole command (the next
    //               command is taken when the parent is idle again), done/release
    //               held for 1..4 cycles in their phase
    // plus resets (also at the start of an epoch), proof_valid tied 1 (the engine
    // contract) or random, stray out-of-phase events, a command bus that changes
    // every cycle (a legal pool command whenever it can be latched, garbage
    // otherwise) and a proof bus of zero / X / random data.
    task hs_run;
        input integer ncyc;
        integer done_cyc, ep_len, j, style, pv_tied, rst_en, stray_en;
        integer psv, ppv, pcr, ppr, pdn, prl;
        reg [31:0] a, b, x1, x2, x3, x4, x5, x6;
        reg latching;
        begin
            done_cyc = 0;
            hs_rcnt = 0; hs_dnh = 0; hs_rlh = 0;
            while (done_cyc < ncyc) begin
                hs_rnd(a); hs_rnd(b);
                style    = a[1:0] % 3;
                pv_tied  = a[2];
                rst_en   = (a[5:3] != 3'd0);
                stray_en = a[6] || (style == 0);
                psv = hs_prob(a[10:8] % 6);
                ppv = hs_prob(b[2:0] % 6);
                pcr = hs_prob(b[6:4] % 6);
                ppr = hs_prob(b[10:8] % 6);
                pdn = hs_prob(b[14:12] % 6);
                prl = hs_prob(b[18:16] % 6);
                if (ppr < 96) ppr = 96;
                if (pdn < 32) pdn = 96;
                if (prl < 32) prl = 96;
                if (psv < 96) psv = 96;
                if (style == 0 && ppv < 96) ppv = 96;
                if (a[11]) hs_rcnt = 1;            // reset at the start of the epoch
                ep_len = 200 + (b[29:20] % 800);
                for (j = 0; j < ep_len && done_cyc < ncyc; j = j + 1) begin
                    @(negedge clk);
                    done_cyc = done_cyc + 1;
                    hs_rnd(x1); hs_rnd(x2); hs_rnd(x3); hs_rnd(x4); hs_rnd(x5); hs_rnd(x6);
                    // ---- reset
                    if (hs_rcnt > 0) begin
                        hs_rst_n = 1'b0;
                        hs_rcnt  = hs_rcnt - 1;
                    end else begin
                        hs_rst_n = 1'b1;
                        // anywhere (1/2048) or, more often, while a command is in flight
                        if (rst_en && (x5[10:0] == 11'd0 || (m_ph != M_IDLE && x5[31:24] == 8'd0))) begin
                            hs_rst_n = 1'b0;
                            hs_rcnt  = x5[12:11] % 3;
                        end
                    end
                    // ---- control inputs
                    case (style)
                        0: begin
                            hs_setup_valid   = (x1[7:0]  < psv);
                            hs_proof_valid   = pv_tied ? 1'b1 : (x1[15:8] < ppv);
                            hs_cmd_ready     = (x2[7:0]  < pcr);
                            hs_plan_ready    = (x2[15:8] < ppr);
                            hs_done_valid    = (x3[7:0]  < pdn);
                            hs_release_valid = (x3[15:8] < prl);
                        end
                        1: begin
                            hs_setup_valid   = (hs_setup_ready === 1'b1) && (x1[7:0] < psv);
                            hs_proof_valid   = pv_tied ? 1'b1 : hs_setup_valid;
                            hs_cmd_ready     = (x2[7:0]  < pcr);
                            hs_plan_ready    = (x2[15:8] < ppr);
                            hs_done_valid    = (m_ph == M_DONE) && (x3[7:0]  < pdn);
                            hs_release_valid = (m_ph == M_RET)  && (x3[15:8] < prl);
                        end
                        default: begin
                            hs_setup_valid   = 1'b1;
                            hs_proof_valid   = 1'b1;
                            hs_cmd_ready     = (x2[7:0]  < pcr);
                            hs_plan_ready    = (x2[15:8] < ppr);
                            if (hs_dnh > 0) begin
                                hs_done_valid = 1'b1;
                                hs_dnh        = hs_dnh - 1;
                            end else if (m_ph == M_DONE && x3[7:0] < pdn) begin
                                hs_done_valid = 1'b1;
                                hs_dnh        = x3[9:8];
                            end else begin
                                hs_done_valid = 1'b0;
                            end
                            if (hs_rlh > 0) begin
                                hs_release_valid = 1'b1;
                                hs_rlh           = hs_rlh - 1;
                            end else if (m_ph == M_RET && x3[23:16] < prl) begin
                                hs_release_valid = 1'b1;
                                hs_rlh           = x3[25:24];
                            end else begin
                                hs_release_valid = 1'b0;
                            end
                        end
                    endcase
                    // ---- stray out-of-phase events
                    if (stray_en && x4[2:0] == 3'd0) begin
                        case (x4[5:3])
                            3'd0: hs_done_valid = 1'b1;
                            3'd1: hs_release_valid = 1'b1;
                            3'd2: hs_cmd_ready = 1'b1;
                            3'd3: hs_plan_ready = 1'b1;
                            3'd4: begin hs_setup_valid = 1'b1; hs_proof_valid = 1'b1; end
                            3'd5: begin
                                if (!pv_tied) begin hs_setup_valid = 1'b1; hs_proof_valid = 1'b0; end
                            end
                            3'd6: hs_proof_valid = 1'b1;
                            default: begin hs_done_valid = 1'b1; hs_release_valid = 1'b1; end
                        endcase
                    end
                    // ---- buses
                    latching = hs_setup_valid && hs_proof_valid && (m_ph == M_IDLE);
                    if (latching || x6[1:0] != 2'd0)
                        hs_setup_command = hs_pool[x6[15:8] % hs_pool_n];
                    else
                        hs_setup_command = {104{x6}};
                    hs_proof_is_x = (x5[17:16] == 2'd1);
                    case (x5[17:16])
                        2'd0:    hs_proof_record = {PW{1'b0}};
                        2'd1:    hs_proof_record = {PW{1'bx}};
                        default: hs_proof_record = {80{x4}};
                    endcase
                end
            end
        end
    endtask

    // ------------------------------------------------------------------
    // main sequence
    // ------------------------------------------------------------------
    integer n, v, i, kind, op, cls, H, W, C, G, th0, tw0, ny, nx, ly, lx, lth, ltw;
    integer ndense;
    integer fd, rd, nbeats;
    reg [255:0] wbeat;
    // the real program: every tile x group command (gen_p10_records.py --commands-hex)
    localparam integer NREALMAX = 4096;
    reg [CW-1:0]    rcmd   [0:NREALMAX-1];
    reg [PW-1:0]    rproof [0:NREALMAX-1];
    reg [127:0]     ridx   [0:NREALMAX-1];
    reg [8*600-1:0] real_path;
    reg [127:0]     idx_tmp;
    integer nreal, nreal_sel, nreal_arg, ri, ncmd_i, nidx_i, fdr, beats_before;
    integer real_cases, real_beats;
    integer hs_cyc_arg;
    reg do_hs;
    integer dense_list [0:MAXNODE-1];
    integer nsweep, seed_arg;
    integer shape_node, th, tw, s1i;
    reg [31:0] r1, r2, r3, r4;
    reg [PAIR_W-1:0] pair0, pair1, pairt;
    reg [CW-1:0] c0;
    reg [PW-1:0] p0;
    reg do_sweep;
    reg reached;
    reg have_lt;
    integer cin_r, g_r, y_r, x_r, node_r, kb_r;
    integer twn, nx2, lx2;
    reg e8n;

    initial begin
        checks = 0;
        errors = 0;
        acc_chk = 0;
        acc_err = 0;
        total_cases = 0;
        total_beats = 0;
        total_aborts = 0;
        sw_cases = 0;
        cov_gate_b = 0;
        cov_odd_tw = 0;
        cov_pix_diff = 0;
        cov_group_var = 0;
        tmpl_pix = -1;
        for (i = 0; i < 9; i = i + 1) cov_k[i] = 0;
        for (i = 0; i < 3; i = i + 1) cov_pmode[i] = 0;
        proof_mode = 2'd0;
        for (i = 0; i < 16; i = i + 1) cov_res[i] = 0;
        cov_s1[0] = 0; cov_s1[1] = 0;
        for (i = 0; i < NCLASS; i = i + 1) begin
            cls_nodes[i] = 0; cls_cases[i] = 0; cls_beats[i] = 0;
        end
        rst_n = 1'b0;
        start_can = 1'b0; start_dut = 1'b0;
        hold_rel_can = 1'b0; hold_rel_dut = 1'b0;
        snk_mode = 1'b0; snk_seed = 32'd1; snk_clr = 1'b0; chk_en = 1'b1;
        dir_en = 1'b0; dir_setup_valid = 1'b0; dir_proof_valid = 1'b0;
        case_cmd = {CW{1'b0}};
        case_proof = {PW{1'b0}};
        hs_on = 1'b0; hs_seen_rst = 1'b0; hs_rst_n = 1'b0; hs_proof_is_x = 1'b0;
        hs_setup_valid = 1'b0; hs_proof_valid = 1'b0; hs_cmd_ready = 1'b0; hs_plan_ready = 1'b0;
        hs_done_valid = 1'b0; hs_release_valid = 1'b0;
        hs_setup_command = {CW{1'b0}}; hs_proof_record = {PW{1'b0}};
        hs_checks = 0; hs_errors = 0; hs_cycles = 0; hs_prev_complete = 1'b0;
        m_ph = M_IDLE; m_fault = 1'b0; m_dense = 1'b0; m_cmd = {CW{1'b0}}; m_idx = 0; m_total = 0;
        for (i = 0; i < HC_N; i = i + 1) hs_cov[i] = 0;
        nreal = 0; nreal_sel = 0; real_cases = 0; real_beats = 0;

        // ---- arguments
        verbose = 0;
        if ($test$plusargs("VERBOSE")) verbose = 1;
        trace = $test$plusargs("TRACE") ? 1 : 0;
        do_sweep = !$test$plusargs("NOSWEEP");
        do_hs = !$test$plusargs("NOHS");
        if (!$value$plusargs("SEED=%d", seed_arg)) seed_arg = 20261111;
        if (!$value$plusargs("NSWEEP=%d", nsweep)) nsweep = 256;
        if (!$value$plusargs("HSCYC=%d", hs_cyc_arg)) hs_cyc_arg = 400000;
        case_seed = seed_arg;
        rs = seed_arg | 32'h1;
        if (!$value$plusargs("VECDIR=%s", vecdir)) begin
            $display("TB_P10_CONV_PARENT: FAIL missing +VECDIR");
            $fatal(1, "TB_P10_CONV_PARENT: missing +VECDIR");
        end
        $sformat(bundle_path, "%0s/bundle.hex256", vecdir);
        for (i = 0; i < 8192; i = i + 1) beats[i] = 256'd0;
        fd = $fopen(bundle_path, "r");
        if (fd == 0) begin
            $display("TB_P10_CONV_PARENT: FAIL cannot open %0s", bundle_path);
            $fatal(1, "TB_P10_CONV_PARENT: cannot open bundle");
        end
        nbeats = 0;
        while (!$feof(fd)) begin
            rd = $fscanf(fd, "%h\n", wbeat);
            if (rd == 1 && nbeats < 8192) begin
                beats[nbeats] = wbeat;
                nbeats = nbeats + 1;
            end
        end
        $fclose(fd);
        if (nbeats < 16) begin
            $display("TB_P10_CONV_PARENT: FAIL bundle.hex256 has only %0d words", nbeats);
            $fatal(1, "TB_P10_CONV_PARENT: short bundle");
        end

        // ---- header
        if (bu32(0) !== 32'h52303150) begin
            $display("TB_P10_CONV_PARENT: FAIL bundle magic %h", bu32(0));
            $fatal(1, "TB_P10_CONV_PARENT: bad bundle magic");
        end
        total_bytes = bu32(8);
        nodes = bu32(12);
        if (nodes < 1 || nodes > MAXNODE || total_bytes > nbeats * 32) begin
            $display("TB_P10_CONV_PARENT: FAIL header nodes=%0d total_bytes=%0d", nodes, total_bytes);
            $fatal(1, "TB_P10_CONV_PARENT: bad header");
        end
        for (i = 0; i < 6; i = i + 1) begin
            sec_off[i]    = bu32(32'h54 + 40 * i);
            sec_len[i]    = bu32(32'h58 + 40 * i);
            sec_stride[i] = bu16(32'h144 + 2 * i);
            if (sec_off[i] + sec_len[i] > total_bytes || sec_len[i] != nodes * sec_stride[i]) begin
                $display("TB_P10_CONV_PARENT: FAIL section %0d off=%0d len=%0d stride=%0d", i, sec_off[i], sec_len[i], sec_stride[i]);
                $fatal(1, "TB_P10_CONV_PARENT: bad section table");
            end
        end
        if (sec_stride[0] < CW / 8 || sec_stride[1] < 319) begin
            $display("TB_P10_CONV_PARENT: FAIL record strides too small");
            $fatal(1, "TB_P10_CONV_PARENT: bad strides");
        end

        // ---- the real program (optional): cmds_{cmd,proof,index}.hex of
        // gen_p10_records.py --commands-hex, looked up in the +VECDIR directory.
        // +NOREAL skips it, +NREAL=<n> samples n commands (evenly spread),
        // +REQUIRE_REAL turns a missing file into a FAIL.
        $sformat(real_path, "%0s/cmds_cmd.hex", vecdir);
        fdr = $fopen(real_path, "r");
        if (fdr != 0 && !$test$plusargs("NOREAL")) begin
            $fclose(fdr);
            // count the commands from cmds_index.hex (one 128-bit line each)
            $sformat(real_path, "%0s/cmds_index.hex", vecdir);
            fdr = $fopen(real_path, "r");
            nidx_i = 0;
            if (fdr != 0) begin
                while (!$feof(fdr)) begin
                    rd = $fscanf(fdr, "%h\n", idx_tmp);
                    if (rd == 1 && nidx_i < NREALMAX) begin
                        ridx[nidx_i] = idx_tmp;
                        nidx_i = nidx_i + 1;
                    end
                end
                $fclose(fdr);
            end
            if (nidx_i == 0 || nidx_i >= NREALMAX) begin
                $display("TB_P10_CONV_PARENT: FAIL cmds_index.hex has %0d lines (limit %0d)", nidx_i, NREALMAX - 1);
                $fatal(1, "TB_P10_CONV_PARENT: bad cmds_index.hex");
            end
            $sformat(real_path, "%0s/cmds_cmd.hex", vecdir);
            $readmemh(real_path, rcmd, 0, nidx_i - 1);
            $sformat(real_path, "%0s/cmds_proof.hex", vecdir);
            $readmemh(real_path, rproof, 0, nidx_i - 1);
            if ((^rcmd[nidx_i - 1]) === 1'bx || (^rproof[nidx_i - 1]) === 1'bx ||
                (^rcmd[0]) === 1'bx || (^rproof[0]) === 1'bx) begin
                $display("TB_P10_CONV_PARENT: FAIL cmds_cmd.hex / cmds_proof.hex shorter than cmds_index.hex (%0d commands)", nidx_i);
                $fatal(1, "TB_P10_CONV_PARENT: bad cmds_*.hex");
            end
            ncmd_i = nidx_i;
            nreal = ncmd_i;
            if (!$value$plusargs("NREAL=%d", nreal_arg)) nreal_arg = nreal;
            nreal_sel = (nreal_arg < nreal) ? nreal_arg : nreal;
        end else if ($test$plusargs("NOREAL")) begin
            if (fdr != 0) $fclose(fdr);
            $display("TB_P10_CONV_PARENT: NOTE real-command set skipped (+NOREAL)");
        end else if ($test$plusargs("REQUIRE_REAL")) begin
            $display("TB_P10_CONV_PARENT: FAIL no cmds_cmd.hex in %0s (+REQUIRE_REAL; run gen_p10_records.py --commands-hex <VECDIR>)", vecdir);
            $fatal(1, "TB_P10_CONV_PARENT: missing cmds_cmd.hex");
        end else begin
            $display("TB_P10_CONV_PARENT: NOTE real-command set skipped (no cmds_cmd.hex in +VECDIR; gen_p10_records.py --commands-hex <VECDIR> provides it)");
        end

        // ---- reset
        repeat (5) @(negedge clk);
        rst_n = 1'b1;
        repeat (4) @(negedge clk);
        check(dut_setup_ready === 1'b1, "dut setup_ready after reset");
        check(dut_fault === 1'b0, "dut fault low after reset");

        // ---------------------------------------------------------------
        // directed: protocol faults of the compact parent
        // ---------------------------------------------------------------
        // proof_valid alone is ignored
        @(negedge clk);
        dir_en = 1'b1; dir_proof_valid = 1'b1; dir_setup_valid = 1'b0;
        repeat (3) @(negedge clk);
        check(dut_fault === 1'b0 && dut_setup_ready === 1'b1 && dut_cmd_valid === 1'b0,
              "proof_valid alone ignored");
        dir_proof_valid = 1'b0;
        // setup without proof raises the sticky fault and is not latched
        @(negedge clk);
        dir_setup_valid = 1'b1; dir_proof_valid = 1'b0;
        @(negedge clk);
        dir_setup_valid = 1'b0;
        repeat (2) @(negedge clk);
        check(dut_fault === 1'b1, "setup without proof raises fault");
        check(dut_setup_ready === 1'b1 && dut_cmd_valid === 1'b0 && dut_registry === 1'b0,
              "setup without proof is not latched");
        repeat (4) @(negedge clk);
        check(dut_fault === 1'b1, "fault is sticky");
        dir_en = 1'b0;
        do_reset(3);
        check(dut_fault === 1'b0, "reset clears fault");

        // ---------------------------------------------------------------
        // protocol suite: random legal and illegal stimulus on a second DUT,
        // model compare in every cycle (first, so that protocol mutants fail fast)
        // ---------------------------------------------------------------
        if (do_hs) begin
            hs_rs = (seed_arg ^ 32'h5EED1234) | 32'h1;
            hs_build_pool;
            for (i = 0; i < hs_pool_n; i = i + 1)
                check((^hs_pool[i]) !== 1'bx, "protocol suite pool entry is fully known");
            hs_on = 1'b1;
            hs_rst_n = 1'b0;
            repeat (4) @(negedge clk);
            hs_run(hs_cyc_arg);
            @(negedge clk);
            hs_setup_valid = 1'b0; hs_proof_valid = 1'b0; hs_cmd_ready = 1'b0; hs_plan_ready = 1'b0;
            hs_done_valid = 1'b0; hs_release_valid = 1'b0; hs_rst_n = 1'b0;
            repeat (3) @(negedge clk);
            hs_rst_n = 1'b1;
            repeat (4) @(negedge clk);
            hs_on = 1'b0;
            checks = checks + hs_checks;
            errors = errors + hs_errors;
            check(hs_cycles > 0 && hs_checks > 0, "protocol suite ran");
            // the suite must not be vacuous: every event class occurred.  The
            // full thresholds apply to the default length (>= 200000 cycles).
            i = (hs_cyc_arg >= 200000) ? 20 : 1;
            hs_need(HC_LATCH,      (hs_cyc_arg >= 200000) ? 1000 : 1, "commands latched");
            hs_need(HC_COMPLETE,   (hs_cyc_arg >= 200000) ? 500  : 1, "commands completed");
            hs_need(HC_BACK2BACK,  i, "setup in the cycle after the release");
            hs_need(HC_SV_CMD,     i, "setup+proof while CMD");
            hs_need(HC_SV_PLAN,    i, "setup+proof while PLAN");
            hs_need(HC_SV_DONE,    i, "setup+proof while DONE");
            hs_need(HC_SV_RET,     i, "setup+proof while RET");
            hs_need(HC_SV_RET_REL, i, "setup+proof with release in RET");
            hs_need(HC_DN_IDLE,    i, "done while IDLE");
            hs_need(HC_DN_CMD,     i, "done while CMD");
            hs_need(HC_DN_PLAND,   i, "done while PLAN (DENSE)");
            hs_need(HC_DN_PLANN,   i, "done while PLAN (non-DENSE)");
            hs_need(HC_DN_RET,     i, "done while RET");
            hs_need(HC_DN_LAST,    i, "done in the last record cycle");
            hs_need(HC_DN_RELV,    i, "done together with release_valid");
            hs_need(HC_RL_IDLE,    i, "release_valid while IDLE");
            hs_need(HC_RL_CMD,     i, "release_valid while CMD");
            hs_need(HC_RL_PLAN,    i, "release_valid while PLAN");
            hs_need(HC_RL_DONE,    i, "release_valid while DONE");
            hs_need(HC_CR_OFF,     i, "cmd_ready outside CMD");
            hs_need(HC_PR_OFF,     i, "plan_ready outside DENSE PLAN");
            hs_need(HC_RST_IDLE,   1, "reset in IDLE");
            hs_need(HC_RST_CMD,    1, "reset in CMD");
            hs_need(HC_RST_PLAN,   1, "reset in PLAN");
            hs_need(HC_RST_DONE,   1, "reset in DONE");
            hs_need(HC_RST_RET,    1, "reset in RET");
            hs_need(HC_FAULT_SET,  i, "fault raised");
            hs_need(HC_LATCH_FAULT, i, "command latched with the fault set");
            hs_need(HC_SV_NOPV,    i, "setup without proof in IDLE");
            hs_need(HC_PV_ONLY,    i, "proof without setup in IDLE");
            hs_need(HC_NOND,       i, "non-DENSE commands");
            hs_need(HC_S1,         i, "DENSE S1 commands");
            for (v = 0; v < 8; v = v + 1)
                hs_need(HC_K1 + v, 1, "DENSE commands per K");
            hs_need(HC_XPROOF,     i, "cycles with an X proof bus");
            hs_need(HC_PLAN_REC,   (hs_cyc_arg >= 200000) ? 10000 : 1, "plan records compared");
        end

        // ---------------------------------------------------------------
        // node scan: classes and dense list
        // ---------------------------------------------------------------
        ndense = 0;
        for (n = 0; n < nodes; n = n + 1) begin
            if (f_meta_byte(n, 0) !== 8'h4D || f_meta_byte(n, 3) !== 8'h41) begin
                $display("TB_P10_CONV_PARENT: FAIL node %0d META magic", n);
                $fatal(1, "TB_P10_CONV_PARENT: bad META");
            end
        end

        // ---------------------------------------------------------------
        // control: the canonical parent must reject an illegal command,
        // otherwise the "canonical never rejects a case" check is vacuous
        // ---------------------------------------------------------------
        for (n = 0; n < nodes && !(f_meta_byte(n, 9) & 8'h01); n = n + 1) begin end
        c0 = f_fetch_cmd(n);
        p0 = f_fetch_proof(n);
        c0[2420:2405] = 16'd17;                 // tile_w > 16
        case_cmd = c0; case_proof = p0;
        chk_en = 1'b0;                          // the reject legitimately drops conv_cmd_valid
        @(negedge clk);
        snk_clr = 1'b1;
        @(negedge clk);
        snk_clr = 1'b0;
        start_can = 1'b1;
        @(negedge clk);
        start_can = 1'b0;
        i = 0;
        while (!can_rejected && i < 40) begin
            @(negedge clk); i = i + 1;
        end
        check(can_rejected, "canonical rejects an illegal command (control)");
        check(can_cmd_cnt == 32'd0 && can_plan_cnt == 32'd0,
              "canonical rejected command is never accepted (control)");
        repeat (3) @(negedge clk);
        do_reset(3);
        chk_en = 1'b1;

        // ---------------------------------------------------------------
        // template and patched variants of every conv node
        // ---------------------------------------------------------------
        for (n = 0; n < nodes; n = n + 1) begin
            if (f_meta_byte(n, 9) & 8'h01) begin
                c0 = f_fetch_cmd(n);
                p0 = f_fetch_proof(n);
                pair0 = {p0, c0};
                kind = c0[1861:1860];
                op = f_meta_byte(n, 7);
                if (kind == 0) cls = (op == 8'd6) ? 5 : (c0[1898] ? 1 : 0);
                else cls = kind + 1;
                cls_nodes[cls] = cls_nodes[cls] + 1;
                if (kind == 0) begin
                    dense_list[ndense] = n;
                    ndense = ndense + 1;
                end
                H = c0[2340:2325];
                W = c0[2356:2341];
                C = c0[2308:2293];
                G = f_groups(C);
                th0 = c0[2404:2389];
                tw0 = c0[2420:2405];
                ny = (H + th0 - 1) / th0;
                nx = (W + tw0 - 1) / tw0;
                ly = (ny - 1) * th0;
                lx = (nx - 1) * tw0;
                lth = H - ly;
                ltw = W - lx;
                // fixed-geometry kinds: the last tile must keep tile_h/tile_w
                tmpl_pix = c0[2445:2437];
                have_lt = ((ly != 0) || (lx != 0));
                if (kind == 2 && !(lth == 8 && ltw == 16)) have_lt = 1'b0;
                if (kind == 3 && !(lth == 1 && ltw == tw0)) have_lt = 1'b0;

                // V0 template (group 0, tile 0)
                case_cmd = pair0[CW-1:0]; case_proof = pair0[PAIR_W-1:CW];
                run_case(cls);
                // V1 last tile
                if (have_lt) begin
                    pair1 = f_patch_tile(pair0, lth, ltw, ly, lx);
                    case_cmd = pair1[CW-1:0]; case_proof = pair1[PAIR_W-1:CW];
                    run_case(cls);
                end
                // V2 last group, V3 last group + last tile
                if (G > 1) begin
                    pair1 = f_patch_group(pair0, G - 1);
                    case_cmd = pair1[CW-1:0]; case_proof = pair1[PAIR_W-1:CW];
                    run_case(cls);
                    if (have_lt) begin
                        pairt = f_patch_tile(pair1, lth, ltw, ly, lx);
                        case_cmd = pairt[CW-1:0]; case_proof = pairt[PAIR_W-1:CW];
                        run_case(cls);
                    end
                end
                // OCR: edge8 flipped at the template position, and the natural
                // edge8 last tile of a 16-wide template
                if (kind == 3) begin
                    e8n = !c0[1897];
                    twn = e8n ? 8 : 16;
                    if (twn <= W) begin
                        pair1 = f_patch_ocr_edge8(pair0, e8n);
                        pair1 = f_patch_tile(pair1, 1, twn, 0, 0);
                        case_cmd = pair1[CW-1:0]; case_proof = pair1[PAIR_W-1:CW];
                        run_case(cls);
                        nx2 = (W + twn - 1) / twn;
                        lx2 = (nx2 - 1) * twn;
                        if (lx2 != 0 && (W - lx2) == twn) begin
                            pairt = f_patch_tile(pair1, 1, twn, 0, lx2);
                            case_cmd = pairt[CW-1:0]; case_proof = pairt[PAIR_W-1:CW];
                            run_case(cls);
                        end
                    end
                    if (tw0 == 16 && ltw == 8 && lx != 0) begin
                        pair1 = f_patch_ocr_edge8(pair0, 1'b1);
                        pair1 = f_patch_tile(pair1, 1, 8, 0, lx);
                        case_cmd = pair1[CW-1:0]; case_proof = pair1[PAIR_W-1:CW];
                        run_case(cls);
                    end
                end
                // V4 S1 flipped, V5 S1 flipped + last tile (DENSE kinds)
                if (kind == 0) begin
                    pair1 = f_patch_s1(pair0, !c0[1898]);
                    pair1 = f_patch_tile(pair1, th0, tw0, 0, 0);
                    case_cmd = pair1[CW-1:0]; case_proof = pair1[PAIR_W-1:CW];
                    run_case(cls);
                    if (have_lt) begin
                        pairt = f_patch_tile(pair1, lth, ltw, ly, lx);
                        case_cmd = pairt[CW-1:0]; case_proof = pairt[PAIR_W-1:CW];
                        run_case(cls);
                    end
                end
            end
        end

        // NULL_CONV templates (META.cmd_applicable = 0): template only; the
        // sequencer never dispatches them but they are legal canonical commands
        tmpl_pix = -1;
        for (n = 0; n < nodes; n = n + 1) begin
            if (!(f_meta_byte(n, 9) & 8'h01)) begin
                c0 = f_fetch_cmd(n);
                p0 = f_fetch_proof(n);
                cls_nodes[6] = cls_nodes[6] + 1;
                case_cmd = c0; case_proof = p0;
                run_case(6);
            end
        end

        // ---------------------------------------------------------------
        // sweeps over legal DENSE commands
        // ---------------------------------------------------------------
        tmpl_pix = -1;
        if (do_sweep && ndense > 0) begin
            // exhaustive tile_h x tile_w x S1 on the first S1-capable node
            shape_node = dense_list[0];
            for (i = 0; i < ndense; i = i + 1) begin
                c0 = f_fetch_cmd(dense_list[i]);
                if (c0[1898]) shape_node = dense_list[i];
            end
            c0 = f_fetch_cmd(shape_node);
            p0 = f_fetch_proof(shape_node);
            H = c0[2340:2325];
            W = c0[2356:2341];
            cls = (c0[1898]) ? 1 : 0;
            for (s1i = 0; s1i < 2; s1i = s1i + 1) begin
                for (th = 1; th <= 8; th = th + 1) begin
                    for (tw = 1; tw <= 16; tw = tw + 1) begin
                        if (th <= H && tw <= W) begin
                            pair1 = f_patch_s1({p0, c0}, s1i[0]);
                            pair1 = f_patch_tile(pair1, th, tw, 0, 0);
                            case_cmd = pair1[CW-1:0]; case_proof = pair1[PAIR_W-1:CW];
                            sw_cases = sw_cases + 1;
                            run_case(cls);
                        end
                    end
                end
            end
            // random legal DENSE commands (cin 1..128 => K, tail; group; origin)
            for (i = 0; i < nsweep; i = i + 1) begin
                rnd(r1); rnd(r2); rnd(r3); rnd(r4);
                node_r = dense_list[r1 % ndense];
                c0 = f_fetch_cmd(node_r);
                p0 = f_fetch_proof(node_r);
                op = f_meta_byte(node_r, 7);
                cls = (op == 8'd6) ? 5 : (c0[1898] ? 1 : 0);
                H = c0[2340:2325];
                W = c0[2356:2341];
                C = c0[2308:2293];
                G = f_groups(C);
                th = 1 + (r2[7:0] % ((H < 8) ? H : 8));
                tw = 1 + (r2[15:8] % ((W < 16) ? W : 16));
                y_r = (H > th) ? (r3[15:0] % (H - th + 1)) : 0;
                x_r = (W > tw) ? (r3[31:16] % (W - tw + 1)) : 0;
                cin_r = 1 + (r4[7:0] % 128);
                g_r = r4[15:8] % G;
                pair1 = f_patch_cin({p0, c0}, cin_r);
                pair1 = f_patch_s1(pair1, r4[16]);
                pair1 = f_patch_group(pair1, g_r);
                pair1 = f_patch_tile(pair1, th, tw, y_r, x_r);
                case_cmd = pair1[CW-1:0]; case_proof = pair1[PAIR_W-1:CW];
                sw_cases = sw_cases + 1;
                run_case(cls);
            end
        end

        // ---------------------------------------------------------------
        // the real program: every tile x group command of every conv node as
        // the generator wrote it (no patch model of this TB involved)
        // ---------------------------------------------------------------
        tmpl_pix = -1;
        beats_before = total_beats;
        for (v = 0; v < nreal_sel; v = v + 1) begin
            ri = (nreal_sel == nreal) ? v : ((v * nreal) / nreal_sel);
            case_cmd   = rcmd[ri];
            case_proof = rproof[ri];
            kind = case_cmd[1861:1860];
            cls  = (kind == 0) ? ((case_cmd[2447:2446] == 2'd1) ? 5 : (case_cmd[1898] ? 1 : 0)) : kind + 1;
            real_cases = real_cases + 1;
            run_case(cls);
        end
        real_beats = total_beats - beats_before;

        // ---------------------------------------------------------------
        // abort by reset at several points, then a clean case
        // ---------------------------------------------------------------
        if (ndense > 0) begin
            c0 = f_fetch_cmd(dense_list[ndense/2]);
            p0 = f_fetch_proof(dense_list[ndense/2]);
            kb_r = c0[1746:1740];
            // (a) while the command is being accepted, (b) mid plan,
            // (c) with the last plan record still pending, (d) between done
            // and release
            for (v = 0; v < 4; v = v + 1) begin
                total_aborts = total_aborts + 1;
                case_cmd = c0; case_proof = p0;
                snk_mode = 1'b1;
                snk_seed = 32'h1234 + v;
                hold_rel_can = (v == 3);
                hold_rel_dut = (v == 3);
                @(negedge clk);
                snk_clr = 1'b1;
                @(negedge clk);
                snk_clr = 1'b0;
                start_can = 1'b1; start_dut = 1'b1;
                @(negedge clk);
                start_can = 1'b0; start_dut = 1'b0;
                reached = 1'b0;
                i = 0;
                case (v)
                    0: begin
                        repeat (2) @(negedge clk);
                        reached = 1'b1;
                    end
                    1: begin
                        while (!reached && i < 6000) begin
                            @(negedge clk); i = i + 1;
                            reached = (can_plan_cnt >= 5 && dut_plan_cnt >= 5);
                        end
                    end
                    2: begin
                        while (!reached && i < 12000) begin
                            @(negedge clk); i = i + 1;
                            reached = (can_plan_cnt + 1 >= c0[2445:2437] * kb_r) &&
                                      (dut_plan_cnt + 1 >= c0[2445:2437] * kb_r);
                        end
                    end
                    default: begin
                        while (!reached && i < 12000) begin
                            @(negedge clk); i = i + 1;
                            reached = (can_done_cnt >= 1 && dut_done_cnt >= 1 &&
                                       can_release_ready && dut_release_ready);
                        end
                    end
                endcase
                check(reached, "abort point reached");
                do_reset(3);
                hold_rel_can = 1'b0;
                hold_rel_dut = 1'b0;
                check(dut_setup_ready === 1'b1 && dut_registry === 1'b0 &&
                      dut_plan_valid === 1'b0 && dut_cmd_valid === 1'b0 &&
                      dut_release_ready === 1'b0 && dut_fault === 1'b0,
                      "dut idle after abort reset");
                // a full clean case afterwards must still match
                case_cmd = c0; case_proof = p0;
                run_case(0);
            end
        end

        // ---------------------------------------------------------------
        // coverage: the run must not be weaker than intended
        // ---------------------------------------------------------------
        for (i = 0; i < 6; i = i + 1)
            check(cls_nodes[i] > 0, "every class DENSE/S1/DW/STEM/OCR/HEAD has a node");
        check(cov_pmode[0] > 0 && cov_pmode[1] > 0 && cov_pmode[2] > 0,
              "DUT proof view real / zero / X all exercised");
        if (nreal > 0) begin
            check(real_cases == nreal_sel && nreal_sel > 0, "real-command set fully run");
            check(real_beats > 0, "real-command set compared plan records");
        end
        check(cov_pix_diff > 0, "coverage: last-tile variants with a different pixel count");
        check(cov_group_var > 0, "coverage: last-group variants");
        check(can_stall_plan > 0 && dut_stall_plan > 0,
              "randomized pass stalled conv_plan_valid (canon and dut)");
        check(can_stall_cmd > 0 && dut_stall_cmd > 0,
              "randomized pass stalled conv_cmd_valid (canon and dut)");
        if (do_sweep && nsweep >= 128) begin   // a short sweep cannot cover every K/tail
            for (i = 1; i <= 8; i = i + 1)
                check(cov_k[i] > 0, "DENSE coverage: every K 1..8");
            for (i = 0; i < 16; i = i + 1)
                check(cov_res[i] > 0, "DENSE coverage: every cin mod 16 (tail)");
            check(cov_s1[0] > 0 && cov_s1[1] > 0, "DENSE coverage: S1 and non-S1");
            check(cov_gate_b > 0, "coverage: partial tail (row_b gating)");
            check(cov_odd_tw > 0, "coverage: odd tile_w without S1");
        end

        // ---------------------------------------------------------------
        // summary
        // ---------------------------------------------------------------
        repeat (4) @(negedge clk);
        acc_chk = acc_chk + can_chk + dut_chk + can_pchk + dut_pchk;
        acc_err = acc_err + can_err + dut_err + can_perr + dut_perr;
        checks = checks + acc_chk;
        errors = errors + acc_err;
        $display("TB_P10_CONV_PARENT: bundle nodes=%0d conv_nodes=%0d",
                 nodes, cls_nodes[0] + cls_nodes[1] + cls_nodes[2] + cls_nodes[3] + cls_nodes[4] + cls_nodes[5]);
        $display("TB_P10_CONV_PARENT: KIND DENSE    nodes=%0d cases=%0d plan_beats=%0d", cls_nodes[0], cls_cases[0], cls_beats[0]);
        $display("TB_P10_CONV_PARENT: KIND DENSE_S1 nodes=%0d cases=%0d plan_beats=%0d", cls_nodes[1], cls_cases[1], cls_beats[1]);
        $display("TB_P10_CONV_PARENT: KIND DW       nodes=%0d cases=%0d plan_beats=%0d", cls_nodes[2], cls_cases[2], cls_beats[2]);
        $display("TB_P10_CONV_PARENT: KIND STEM     nodes=%0d cases=%0d plan_beats=%0d", cls_nodes[3], cls_cases[3], cls_beats[3]);
        $display("TB_P10_CONV_PARENT: KIND OCR      nodes=%0d cases=%0d plan_beats=%0d", cls_nodes[4], cls_cases[4], cls_beats[4]);
        $display("TB_P10_CONV_PARENT: KIND HEAD     nodes=%0d cases=%0d plan_beats=%0d", cls_nodes[5], cls_cases[5], cls_beats[5]);
        $display("TB_P10_CONV_PARENT: KIND NULL_CONV nodes=%0d cases=%0d plan_beats=%0d (template only, not dispatched)", cls_nodes[6], cls_cases[6], cls_beats[6]);
        $display("TB_P10_CONV_PARENT: cases=%0d (sweep %0d) passes=%0d compared_plan_records=%0d reset_aborts=%0d",
                 total_cases, sw_cases, 2 * total_cases, total_beats, total_aborts);
        $display("TB_P10_CONV_PARENT: node variants with a different pixel count than the template: %0d; on a non-zero channel group: %0d",
                 cov_pix_diff, cov_group_var);
        $display("TB_P10_CONV_PARENT: real program commands run=%0d of %0d (plan records compared %0d); DUT proof view passes real/zero/X = %0d/%0d/%0d",
                 real_cases, nreal, real_beats, cov_pmode[0], cov_pmode[1], cov_pmode[2]);
        if (do_hs) begin
            $display("TB_P10_CONV_PARENT: HS protocol suite cycles=%0d checks=%0d latched=%0d completed=%0d plan_records=%0d back2back=%0d faults=%0d latched_with_fault=%0d",
                     hs_cycles, hs_checks, hs_cov[HC_LATCH], hs_cov[HC_COMPLETE], hs_cov[HC_PLAN_REC],
                     hs_cov[HC_BACK2BACK], hs_cov[HC_FAULT_SET], hs_cov[HC_LATCH_FAULT]);
            $display("TB_P10_CONV_PARENT: HS setup+proof while busy CMD/PLAN/DONE/RET=%0d/%0d/%0d/%0d (RET with release %0d); done in IDLE/CMD/PLAN(dense)/PLAN(other)/RET=%0d/%0d/%0d/%0d/%0d (last record %0d, with release %0d)",
                     hs_cov[HC_SV_CMD], hs_cov[HC_SV_PLAN], hs_cov[HC_SV_DONE], hs_cov[HC_SV_RET], hs_cov[HC_SV_RET_REL],
                     hs_cov[HC_DN_IDLE], hs_cov[HC_DN_CMD], hs_cov[HC_DN_PLAND], hs_cov[HC_DN_PLANN], hs_cov[HC_DN_RET],
                     hs_cov[HC_DN_LAST], hs_cov[HC_DN_RELV]);
            $display("TB_P10_CONV_PARENT: HS release_valid in IDLE/CMD/PLAN/DONE=%0d/%0d/%0d/%0d; cmd_ready off-phase=%0d plan_ready off-phase=%0d; resets in IDLE/CMD/PLAN/DONE/RET=%0d/%0d/%0d/%0d/%0d; setup-no-proof=%0d proof-only=%0d X-proof cycles=%0d",
                     hs_cov[HC_RL_IDLE], hs_cov[HC_RL_CMD], hs_cov[HC_RL_PLAN], hs_cov[HC_RL_DONE],
                     hs_cov[HC_CR_OFF], hs_cov[HC_PR_OFF],
                     hs_cov[HC_RST_IDLE], hs_cov[HC_RST_CMD], hs_cov[HC_RST_PLAN], hs_cov[HC_RST_DONE], hs_cov[HC_RST_RET],
                     hs_cov[HC_SV_NOPV], hs_cov[HC_PV_ONLY], hs_cov[HC_XPROOF]);
            $display("TB_P10_CONV_PARENT: HS commands per K 1..8: %0d %0d %0d %0d %0d %0d %0d %0d; non-DENSE=%0d S1=%0d",
                     hs_cov[HC_K1], hs_cov[HC_K1+1], hs_cov[HC_K1+2], hs_cov[HC_K1+3], hs_cov[HC_K1+4],
                     hs_cov[HC_K1+5], hs_cov[HC_K1+6], hs_cov[HC_K1+7], hs_cov[HC_NOND], hs_cov[HC_S1]);
        end
        $display("TB_P10_CONV_PARENT: stalled cycles plan: canon=%0d dut=%0d cmd: canon=%0d dut=%0d",
                 can_stall_plan, dut_stall_plan, can_stall_cmd, dut_stall_cmd);
        $display("TB_P10_CONV_PARENT: DENSE cases per K 1..8: %0d %0d %0d %0d %0d %0d %0d %0d; S1=%0d non-S1=%0d; row_b-gated=%0d odd_tw=%0d",
                 cov_k[1], cov_k[2], cov_k[3], cov_k[4], cov_k[5], cov_k[6], cov_k[7], cov_k[8],
                 cov_s1[1], cov_s1[0], cov_gate_b, cov_odd_tw);
        if (errors == 0 && checks > 0) begin
            $display("TB_P10_CONV_PARENT: PASS checks=%0d errors=%0d", checks, errors);
            $finish;
        end else begin
            $display("TB_P10_CONV_PARENT: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_CONV_PARENT: %0d error(s)", errors);
        end
    end

    // optional early stop (negative controls): FAIL as soon as MAXERR errors
    integer maxerr;
    initial begin
        if (!$value$plusargs("MAXERR=%d", maxerr)) maxerr = 0;
    end
    always @(posedge clk) begin
        if (maxerr > 0 &&
            (errors + acc_err + can_err + dut_err + can_perr + dut_perr + (hs_on ? hs_errors : 0)) >= maxerr) begin
            $display("TB_P10_CONV_PARENT: FAIL checks=%0d errors=%0d (stopped at MAXERR=%0d)",
                     checks + acc_chk, errors + acc_err + can_err + dut_err + can_perr + dut_perr + (hs_on ? hs_errors : 0), maxerr);
            $fatal(1, "TB_P10_CONV_PARENT: MAXERR reached");
        end
    end

    // global timeout: a hung handshake must fail loudly
    initial begin
        #3_000_000_000;
        $display("TB_P10_CONV_PARENT: FAIL global timeout checks=%0d errors=%0d", checks, errors + 1);
        $fatal(1, "TB_P10_CONV_PARENT: global timeout");
    end

endmodule
